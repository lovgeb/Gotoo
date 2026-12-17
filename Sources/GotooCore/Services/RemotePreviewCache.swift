import Foundation

/// 会话级远程文件临时预览与编辑缓存：供 SFTP / WebDAV Quick Look 与外部编辑按需下载，
/// 支持容量上限、LRU 淘汰、活跃编辑会话防淘汰保护以及窗格/应用退出清理。
public final class RemotePreviewCache: @unchecked Sendable {
    public static let shared = RemotePreviewCache()

    public static let defaultMaxCacheBytes: Int64 = 256 * 1024 * 1024
    public static let defaultMaxAutoDownloadBytes: Int64 = 25 * 1024 * 1024

    public struct CacheKey: Hashable, Sendable {
        public let sourceID: String
        public let remotePath: String
        public let modificationTimestampMs: Int64
        public let fileSize: Int64

        public init(
            sourceID: String,
            remotePath: String,
            modificationTimestampMs: Int64 = 0,
            fileSize: Int64 = -1
        ) {
            self.sourceID = sourceID
            self.remotePath = remotePath
            self.modificationTimestampMs = modificationTimestampMs
            self.fileSize = fileSize
        }

        public var stableDirectoryHash: String {
            let material = "\(sourceID)\u{0}\(remotePath)\u{0}\(modificationTimestampMs)\u{0}\(fileSize)"
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in material.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
            return String(hash, radix: 16, uppercase: false)
        }
    }

    private struct CacheRecord {
        let fileURL: URL
        let sessionID: UUID
        let byteSize: Int64
        var lastAccess: Date
    }

    private let lock = NSLock()
    public let rootDirectory: URL
    public let maxCacheBytes: Int64
    private var records: [CacheKey: CacheRecord] = [:]
    private var pinnedPaths: Set<String> = []
    private var deferredEvictionSessionIDs: Set<UUID> = []

    public init(
        rootDirectory: URL? = nil,
        maxCacheBytes: Int64 = RemotePreviewCache.defaultMaxCacheBytes
    ) {
        self.rootDirectory =
            rootDirectory
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-preview-cache-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        self.maxCacheBytes = max(1024, maxCacheBytes)
    }

    public var currentTotalBytes: Int64 {
        lock.withLock {
            records.values.reduce(0) { $0 + $1.byteSize }
        }
    }

    public var trackedSessionIDs: Set<UUID> {
        lock.withLock {
            Set(records.values.map(\.sessionID)).union(deferredEvictionSessionIDs)
        }
    }

    public static func sanitizeFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped =
            trimmed
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        if stripped.isEmpty || stripped == "." || stripped == ".." {
            return "remote-file"
        }
        return stripped
    }

    public func cachedFileURL(key: CacheKey) -> URL? {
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

    public func allocateDestinationURL(
        for key: CacheKey,
        filename: String,
        sessionID: UUID
    ) -> URL {
        let safeName = Self.sanitizeFilename(filename)
        let itemDir =
            rootDirectory
            .appendingPathComponent(sessionID.uuidString, isDirectory: true)
            .appendingPathComponent(key.stableDirectoryHash, isDirectory: true)
        return itemDir.appendingPathComponent(safeName, isDirectory: false)
    }

    @discardableResult
    public func commitMaterializedFile(
        key: CacheKey,
        fileURL: URL,
        sessionID: UUID
    ) -> URL {
        let stdURL = fileURL.standardizedFileURL
        let size = Int64((try? stdURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let evictedURLs: [URL] = lock.withLock {
            records[key] = CacheRecord(
                fileURL: stdURL,
                sessionID: sessionID,
                byteSize: max(0, size),
                lastAccess: Date()
            )
            return enforceCapLocked(preserving: key)
        }
        for oldURL in evictedURLs {
            removeFileAndEmptyParent(at: oldURL)
        }
        return stdURL
    }

    public func cleanupPartialFile(at url: URL) {
        let stdURL = url.standardizedFileURL
        let isPinnedPath = lock.withLock { pinnedPaths.contains(stdURL.path) }
        guard !isPinnedPath else { return }
        removeFileAndEmptyParent(at: stdURL)
    }

    public func pinForEditSession(fileURL: URL) {
        let path = fileURL.standardizedFileURL.path
        _ = lock.withLock {
            pinnedPaths.insert(path)
        }
    }

    public func unpinEditSession(fileURL: URL) {
        let stdURL = fileURL.standardizedFileURL
        let path = stdURL.path
        let (urlsToRemove, dirsToRemove): ([URL], [URL]) = lock.withLock {
            pinnedPaths.remove(path)
            var removeFiles: [URL] = []
            var removeDirs: [URL] = []

            let matchingDeferredKeys = records.compactMap { entry -> CacheKey? in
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
            removeFileAndEmptyParent(at: url)
        }
        for dir in dirsToRemove {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    public func isPinned(fileURL: URL) -> Bool {
        let path = fileURL.standardizedFileURL.path
        return lock.withLock { pinnedPaths.contains(path) }
    }

    public func evictSession(_ sessionID: UUID) {
        let sessionDir = rootDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        let (evictedURLs, canRemoveSessionDir): ([URL], Bool) = lock.withLock {
            var toRemove: [URL] = []
            var hasPinned = false
            var remaining: [CacheKey: CacheRecord] = [:]
            remaining.reserveCapacity(records.count)
            for (key, rec) in records {
                if rec.sessionID == sessionID {
                    if pinnedPaths.contains(rec.fileURL.standardizedFileURL.path) {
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
                removeFileAndEmptyParent(at: url)
            }
        }
    }

    public func clearAll() {
        lock.withLock {
            records.removeAll()
            pinnedPaths.removeAll()
            deferredEvictionSessionIDs.removeAll()
        }
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    private func enforceCapLocked(preserving keepKey: CacheKey?) -> [URL] {
        var total = records.values.reduce(Int64(0)) { $0 + $1.byteSize }
        guard total > maxCacheBytes else { return [] }
        let sortedKeys =
            records
            .filter { entry in
                if let keepKey, entry.key == keepKey {
                    return false
                }
                return !pinnedPaths.contains(entry.value.fileURL.standardizedFileURL.path)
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

    private func removeFileAndEmptyParent(at fileURL: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        let parent = fileURL.deletingLastPathComponent()
        if parent.standardizedFileURL.path != rootDirectory.standardizedFileURL.path,
            let contents = try? fm.contentsOfDirectory(atPath: parent.path),
            contents.isEmpty
        {
            try? fm.removeItem(at: parent)
        }
    }
}
