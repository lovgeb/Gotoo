import Foundation

/// 内部共享的会话级磁盘 LRU 缓存核心：封装 `NSLock` 并发同步、字节配额裁剪、
/// 会话级清理以及可选的活跃编辑路径固定与延迟淘汰。
internal final class SessionDiskLRUCache<Key: Hashable & Sendable>: @unchecked Sendable {
    internal enum EvictedFileCleanup: Sendable {
        case removeFileOnly
        case removeFileAndEmptyParent
    }

    private struct CacheRecord {
        let fileURL: URL
        let sessionID: UUID
        let byteSize: Int64
        var lastAccess: Date
    }

    private let lock = NSLock()
    internal let rootDirectory: URL
    internal let maxCacheBytes: Int64
    private let evictedFileCleanup: EvictedFileCleanup
    private var records: [Key: CacheRecord] = [:]
    private var pinnedPaths: Set<String> = []
    private var deferredEvictionSessionIDs: Set<UUID> = []

    internal init(
        rootDirectory: URL,
        maxCacheBytes: Int64,
        minCacheBytes: Int64,
        evictedFileCleanup: EvictedFileCleanup = .removeFileOnly
    ) {
        self.rootDirectory = rootDirectory
        self.maxCacheBytes = max(max(0, minCacheBytes), maxCacheBytes)
        self.evictedFileCleanup = evictedFileCleanup
    }

    internal var currentTotalBytes: Int64 {
        lock.withLock {
            records.values.reduce(0) { $0 + $1.byteSize }
        }
    }

    internal var trackedSessionIDs: Set<UUID> {
        lock.withLock {
            Set(records.values.map(\.sessionID)).union(deferredEvictionSessionIDs)
        }
    }

    internal func cachedFileURL(for key: Key) -> URL? {
        lock.withLock {
            guard var rec = records[key] else { return nil }
            if FileManager.default.fileExists(atPath: rec.fileURL.path) {
                rec.lastAccess = Date()
                records[key] = rec
                return rec.fileURL
            }
            records.removeValue(forKey: key)
            return nil
        }
    }

    internal func insert(
        key: Key,
        fileURL: URL,
        sessionID: UUID,
        byteSize: Int64
    ) {
        let evictedURLs: [URL] = lock.withLock {
            records[key] = CacheRecord(
                fileURL: fileURL,
                sessionID: sessionID,
                byteSize: max(0, byteSize),
                lastAccess: Date()
            )
            return enforceCapLocked(preserving: key)
        }
        for oldURL in evictedURLs {
            removeFile(at: oldURL)
        }
    }

    internal func pin(fileURL: URL) {
        let path = fileURL.standardizedFileURL.path
        _ = lock.withLock {
            pinnedPaths.insert(path)
        }
    }

    internal func unpin(fileURL: URL) {
        let stdURL = fileURL.standardizedFileURL
        let path = stdURL.path
        let (urlsToRemove, dirsToRemove): ([URL], [URL]) = lock.withLock {
            pinnedPaths.remove(path)
            var removeFiles: [URL] = []
            var removeDirs: [URL] = []

            let matchingDeferredKeys = records.compactMap { entry -> Key? in
                guard entry.value.fileURL.standardizedFileURL.path == path,
                    deferredEvictionSessionIDs.contains(entry.value.sessionID)
                else {
                    return nil
                }
                return entry.key
            }
            var affectedSessions: Set<UUID> = []
            for key in matchingDeferredKeys {
                if let removed = records.removeValue(forKey: key) {
                    removeFiles.append(removed.fileURL)
                    affectedSessions.insert(removed.sessionID)
                }
            }
            for sessionID in affectedSessions {
                let stillHasRecords = records.values.contains { $0.sessionID == sessionID }
                if !stillHasRecords {
                    deferredEvictionSessionIDs.remove(sessionID)
                    removeDirs.append(rootDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true))
                }
            }

            removeFiles.append(contentsOf: enforceCapLocked(preserving: nil))
            return (removeFiles, removeDirs)
        }
        for url in urlsToRemove {
            removeFile(at: url)
        }
        for dir in dirsToRemove {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    internal func isPinned(fileURL: URL) -> Bool {
        let path = fileURL.standardizedFileURL.path
        return lock.withLock { pinnedPaths.contains(path) }
    }

    internal func evictSession(_ sessionID: UUID) {
        let sessionDir = rootDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        let (evictedURLs, canRemoveSessionDir): ([URL], Bool) = lock.withLock {
            var toRemove: [URL] = []
            var hasPinned = false
            var remaining: [Key: CacheRecord] = [:]
            remaining.reserveCapacity(records.count)
            for (key, rec) in records {
                if rec.sessionID == sessionID {
                    if !pinnedPaths.isEmpty, pinnedPaths.contains(rec.fileURL.standardizedFileURL.path) {
                        hasPinned = true
                        remaining[key] = rec
                    } else {
                        toRemove.append(rec.fileURL)
                    }
                } else {
                    remaining[key] = rec
                }
            }
            records = remaining
            if hasPinned {
                deferredEvictionSessionIDs.insert(sessionID)
            } else {
                deferredEvictionSessionIDs.remove(sessionID)
            }
            return (toRemove, !hasPinned)
        }
        if canRemoveSessionDir {
            try? FileManager.default.removeItem(at: sessionDir)
        } else {
            for url in evictedURLs {
                removeFile(at: url)
            }
        }
    }

    internal func clearAll() {
        lock.withLock {
            records.removeAll()
            pinnedPaths.removeAll()
            deferredEvictionSessionIDs.removeAll()
        }
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    internal func removeFile(at fileURL: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        guard case .removeFileAndEmptyParent = evictedFileCleanup else { return }
        let parent = fileURL.deletingLastPathComponent()
        if parent.standardizedFileURL.path != rootDirectory.standardizedFileURL.path,
            let contents = try? fm.contentsOfDirectory(atPath: parent.path),
            contents.isEmpty
        {
            try? fm.removeItem(at: parent)
        }
    }

    private func enforceCapLocked(preserving keepKey: Key?) -> [URL] {
        var total = records.values.reduce(Int64(0)) { $0 + $1.byteSize }
        guard total > maxCacheBytes else { return [] }
        let sortedKeys =
            records
            .filter { entry in
                if let keepKey, entry.key == keepKey {
                    return false
                }
                if !pinnedPaths.isEmpty, pinnedPaths.contains(entry.value.fileURL.standardizedFileURL.path) {
                    return false
                }
                return true
            }
            .sorted { $0.value.lastAccess < $1.value.lastAccess }
            .map(\.key)
        var evicted: [URL] = []
        for k in sortedKeys {
            guard total > maxCacheBytes else { break }
            if let removed = records.removeValue(forKey: k) {
                total -= removed.byteSize
                evicted.append(removed.fileURL)
            }
        }
        return evicted
    }
}
