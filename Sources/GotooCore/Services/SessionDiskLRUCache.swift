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
        let generation: UInt64
    }

    private let lock = NSLock()
    private let cleanupQueue = DispatchQueue(
        label: "com.gotoo.session-disk-lru-cache.cleanup",
        qos: .utility
    )
    internal let rootDirectory: URL
    internal let maxCacheBytes: Int64
    private let evictedFileCleanup: EvictedFileCleanup
    private let fileExistsCheck: @Sendable (String) -> Bool
    private var records: [Key: CacheRecord] = [:]
    private var pinnedPaths: Set<String> = []
    private var deferredEvictionSessionIDs: Set<UUID> = []
    private var nextGeneration: UInt64 = 0

    internal init(
        rootDirectory: URL,
        maxCacheBytes: Int64,
        minCacheBytes: Int64,
        evictedFileCleanup: EvictedFileCleanup = .removeFileOnly,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.rootDirectory = rootDirectory
        self.maxCacheBytes = max(max(0, minCacheBytes), maxCacheBytes)
        self.evictedFileCleanup = evictedFileCleanup
        self.fileExistsCheck = fileExists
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
        let candidate: (url: URL, generation: UInt64)? = lock.withLock {
            guard let rec = records[key] else { return nil }
            return (rec.fileURL, rec.generation)
        }
        guard let candidate else {
            return nil
        }

        let exists = fileExistsCheck(candidate.url.path)

        return lock.withLock {
            guard var rec = records[key],
                rec.fileURL == candidate.url,
                rec.generation == candidate.generation
            else {
                return nil
            }
            if exists {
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
            nextGeneration &+= 1
            records[key] = CacheRecord(
                fileURL: fileURL,
                sessionID: sessionID,
                byteSize: max(0, byteSize),
                lastAccess: Date(),
                generation: nextGeneration
            )
            return enforceCapLocked(preserving: key)
        }
        scheduleCleanup(fileURLs: evictedURLs, sessionIDsToRemoveDirs: [])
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
        let (urlsToRemove, sessionIDsToRemoveDirs): ([URL], [UUID]) = lock.withLock {
            pinnedPaths.remove(path)
            var removeFiles: [URL] = []
            var removeSessionDirs: [UUID] = []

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
                    removeSessionDirs.append(sessionID)
                }
            }

            removeFiles.append(contentsOf: enforceCapLocked(preserving: nil))
            return (removeFiles, removeSessionDirs)
        }
        scheduleCleanup(fileURLs: urlsToRemove, sessionIDsToRemoveDirs: sessionIDsToRemoveDirs)
    }

    internal func isPinned(fileURL: URL) -> Bool {
        let path = fileURL.standardizedFileURL.path
        return lock.withLock { pinnedPaths.contains(path) }
    }

    internal func evictSession(_ sessionID: UUID) {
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
            scheduleCleanup(fileURLs: [], sessionIDsToRemoveDirs: [sessionID])
        } else {
            scheduleCleanup(fileURLs: evictedURLs, sessionIDsToRemoveDirs: [])
        }
    }

    internal func waitForPendingCleanups() {
        cleanupQueue.sync {}
    }

    internal func enqueueCleanupTaskForTesting(_ work: @escaping @Sendable () -> Void) {
        cleanupQueue.async(execute: work)
    }

    private func scheduleCleanup(fileURLs: [URL], sessionIDsToRemoveDirs: [UUID]) {
        guard !fileURLs.isEmpty || !sessionIDsToRemoveDirs.isEmpty else { return }
        cleanupQueue.async { [weak self] in
            guard let self else { return }
            for url in fileURLs {
                let stdPath = url.standardizedFileURL.path
                let shouldSkip: Bool = self.lock.withLock {
                    if self.pinnedPaths.contains(stdPath) {
                        return true
                    }
                    return self.records.values.contains { $0.fileURL.standardizedFileURL.path == stdPath }
                }
                guard !shouldSkip else { continue }
                self.removeFile(at: url)
            }
            for sessionID in sessionIDsToRemoveDirs {
                let sessionDir = self.rootDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
                let dirPrefix = sessionDir.standardizedFileURL.path + "/"
                let shouldSkip: Bool = self.lock.withLock {
                    if self.deferredEvictionSessionIDs.contains(sessionID) {
                        return true
                    }
                    if self.records.values.contains(where: { $0.sessionID == sessionID }) {
                        return true
                    }
                    return self.pinnedPaths.contains { $0.hasPrefix(dirPrefix) }
                }
                guard !shouldSkip else { continue }
                try? FileManager.default.removeItem(at: sessionDir)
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
