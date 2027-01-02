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

    private let storage: SessionDiskLRUCache<CacheKey>

    public var rootDirectory: URL { storage.rootDirectory }
    public var maxCacheBytes: Int64 { storage.maxCacheBytes }

    public init(
        rootDirectory: URL? = nil,
        maxCacheBytes: Int64 = RemotePreviewCache.defaultMaxCacheBytes
    ) {
        let resolvedRoot =
            rootDirectory
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-preview-cache-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        self.storage = SessionDiskLRUCache(
            rootDirectory: resolvedRoot,
            maxCacheBytes: maxCacheBytes,
            minCacheBytes: 1024,
            evictedFileCleanup: .removeFileAndEmptyParent
        )
    }

    public var currentTotalBytes: Int64 { storage.currentTotalBytes }

    public var trackedSessionIDs: Set<UUID> { storage.trackedSessionIDs }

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
        storage.cachedFileURL(for: key)
    }

    public func cachedFileURLAsync(key: CacheKey) async -> URL? {
        await BlockingIOExecutor.run {
            self.cachedFileURL(key: key)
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

    public func prepareDestinationDirectoryAsync(for fileURL: URL) async {
        let parentDir = fileURL.deletingLastPathComponent()
        await BlockingIOExecutor.run {
            try? FileManager.default.createDirectory(
                at: parentDir,
                withIntermediateDirectories: true
            )
        }
    }

    @discardableResult
    public func commitMaterializedFile(
        key: CacheKey,
        fileURL: URL,
        sessionID: UUID
    ) -> URL {
        let stdURL = fileURL.standardizedFileURL
        let size = Int64((try? stdURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        storage.insert(key: key, fileURL: stdURL, sessionID: sessionID, byteSize: size)
        return stdURL
    }

    @discardableResult
    public func commitMaterializedFileAsync(
        key: CacheKey,
        fileURL: URL,
        sessionID: UUID
    ) async -> URL {
        await BlockingIOExecutor.run {
            self.commitMaterializedFile(key: key, fileURL: fileURL, sessionID: sessionID)
        }
    }

    public func cleanupPartialFile(at url: URL) {
        let stdURL = url.standardizedFileURL
        guard !storage.isPinned(fileURL: stdURL) else { return }
        storage.removeFile(at: stdURL)
    }

    public func cleanupPartialFileAsync(at url: URL) async {
        await BlockingIOExecutor.run {
            self.cleanupPartialFile(at: url)
        }
    }

    public func pinForEditSession(fileURL: URL) {
        storage.pin(fileURL: fileURL)
    }

    public func unpinEditSession(fileURL: URL) {
        storage.unpin(fileURL: fileURL)
    }

    public func isPinned(fileURL: URL) -> Bool {
        storage.isPinned(fileURL: fileURL)
    }

    public func evictSession(_ sessionID: UUID) {
        storage.evictSession(sessionID)
    }

    public func clearAll() {
        storage.clearAll()
    }

    internal func waitForPendingCleanups() {
        storage.waitForPendingCleanups()
    }
}
