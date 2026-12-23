import Foundation
import Testing
@testable import GotooCore

@Suite("SessionDiskLRUCache Tests")
struct SessionDiskLRUCacheTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(at url: URL, byteCount: Int, fill: UInt8 = 0x41) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: byteCount).write(to: url)
    }

    @Test("Clamps maxCacheBytes to configured minCacheBytes boundaries")
    func sizeClampingBoundaries() throws {
        let tempRoot = try makeTempDir("gotoo-lru-clamp")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let oneKiBCache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot.appendingPathComponent("kib", isDirectory: true),
            maxCacheBytes: 128,
            minCacheBytes: 1024
        )
        #expect(oneKiBCache.maxCacheBytes == 1024)

        let oneMiBCache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot.appendingPathComponent("mib", isDirectory: true),
            maxCacheBytes: 512 * 1024,
            minCacheBytes: 1024 * 1024
        )
        #expect(oneMiBCache.maxCacheBytes == 1024 * 1024)

        let aboveMinCache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot.appendingPathComponent("above", isDirectory: true),
            maxCacheBytes: 8192,
            minCacheBytes: 1024
        )
        #expect(aboveMinCache.maxCacheBytes == 8192)

        let archiveFacade = ArchivePreviewCache(rootDirectory: tempRoot.appendingPathComponent("archive", isDirectory: true), maxCacheBytes: 64)
        #expect(archiveFacade.maxCacheBytes == 1024 * 1024)

        let remoteFacade = RemotePreviewCache(rootDirectory: tempRoot.appendingPathComponent("remote", isDirectory: true), maxCacheBytes: 64)
        #expect(remoteFacade.maxCacheBytes == 1024)
    }

    @Test("Evicts least-recently-used entry after cachedFileURL refreshes access time")
    func lruOrderingTouchesOnLookup() throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-lru-order")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot,
            maxCacheBytes: 4096,
            minCacheBytes: 1024,
            evictedFileCleanup: .removeFileOnly
        )
        let sessionID = UUID()
        let sessionDir = tempRoot.appendingPathComponent(sessionID.uuidString, isDirectory: true)

        let urlA = sessionDir.appendingPathComponent("item-a/a.bin")
        let urlB = sessionDir.appendingPathComponent("item-b/b.bin")
        let urlC = sessionDir.appendingPathComponent("item-c/c.bin")

        try writeFile(at: urlA, byteCount: 2000, fill: 0x41)
        cache.insert(key: "a", fileURL: urlA, sessionID: sessionID, byteSize: 2000)
        Thread.sleep(forTimeInterval: 0.01)

        try writeFile(at: urlB, byteCount: 2000, fill: 0x42)
        cache.insert(key: "b", fileURL: urlB, sessionID: sessionID, byteSize: 2000)
        Thread.sleep(forTimeInterval: 0.01)

        // Touch "a" so "b" becomes the least-recently-used entry.
        #expect(cache.cachedFileURL(for: "a") == urlA)
        Thread.sleep(forTimeInterval: 0.01)

        try writeFile(at: urlC, byteCount: 2000, fill: 0x43)
        cache.insert(key: "c", fileURL: urlC, sessionID: sessionID, byteSize: 2000)

        #expect(cache.cachedFileURL(for: "a") == urlA)
        #expect(cache.cachedFileURL(for: "b") == nil)
        #expect(!fm.fileExists(atPath: urlB.path))
        #expect(cache.cachedFileURL(for: "c") == urlC)
        #expect(cache.currentTotalBytes == 4000)
    }

    @Test("EvictedFileCleanup distinguishes direct removal from empty-parent pruning without deleting root")
    func evictionCleanupBoundaries() throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-lru-cleanup")
        defer { try? fm.removeItem(at: tempRoot) }

        let sessionID = UUID()

        // 1. removeFileOnly deletes the file but leaves its empty parent directory in place.
        let fileOnlyRoot = tempRoot.appendingPathComponent("file-only", isDirectory: true)
        let fileOnlyCache = SessionDiskLRUCache<String>(
            rootDirectory: fileOnlyRoot,
            maxCacheBytes: 1024,
            minCacheBytes: 1024,
            evictedFileCleanup: .removeFileOnly
        )
        let foDirA = fileOnlyRoot.appendingPathComponent("\(sessionID.uuidString)/dir-a", isDirectory: true)
        let foFileA = foDirA.appendingPathComponent("a.bin")
        let foFileB = fileOnlyRoot.appendingPathComponent("\(sessionID.uuidString)/dir-b/b.bin")
        try writeFile(at: foFileA, byteCount: 800)
        fileOnlyCache.insert(key: "a", fileURL: foFileA, sessionID: sessionID, byteSize: 800)
        Thread.sleep(forTimeInterval: 0.01)
        try writeFile(at: foFileB, byteCount: 800)
        fileOnlyCache.insert(key: "b", fileURL: foFileB, sessionID: sessionID, byteSize: 800)

        #expect(!fm.fileExists(atPath: foFileA.path))
        #expect(fm.fileExists(atPath: foDirA.path))

        // 2. removeFileAndEmptyParent deletes both the evicted file and its now-empty parent directory,
        //    but never deletes rootDirectory itself when a file sits directly under rootDirectory.
        let pruneRoot = tempRoot.appendingPathComponent("prune-parent", isDirectory: true)
        let pruneCache = SessionDiskLRUCache<String>(
            rootDirectory: pruneRoot,
            maxCacheBytes: 1024,
            minCacheBytes: 1024,
            evictedFileCleanup: .removeFileAndEmptyParent
        )
        let prDirA = pruneRoot.appendingPathComponent("\(sessionID.uuidString)/dir-a", isDirectory: true)
        let prFileA = prDirA.appendingPathComponent("a.bin")
        let prFileB = pruneRoot.appendingPathComponent("\(sessionID.uuidString)/dir-b/b.bin")
        try writeFile(at: prFileA, byteCount: 800)
        pruneCache.insert(key: "a", fileURL: prFileA, sessionID: sessionID, byteSize: 800)
        Thread.sleep(forTimeInterval: 0.01)
        try writeFile(at: prFileB, byteCount: 800)
        pruneCache.insert(key: "b", fileURL: prFileB, sessionID: sessionID, byteSize: 800)

        #expect(!fm.fileExists(atPath: prFileA.path))
        #expect(!fm.fileExists(atPath: prDirA.path))

        let directChild = pruneRoot.appendingPathComponent("direct.bin")
        try writeFile(at: directChild, byteCount: 16)
        pruneCache.removeFile(at: directChild)
        #expect(!fm.fileExists(atPath: directChild.path))
        #expect(fm.fileExists(atPath: pruneRoot.path))
    }

    @Test("Pinned entries survive LRU eviction and defer session eviction until unpinned")
    func pinningAndDeferredSessionEviction() throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-lru-pin")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot,
            maxCacheBytes: 2048,
            minCacheBytes: 1024,
            evictedFileCleanup: .removeFileAndEmptyParent
        )
        let sessionID = UUID()
        let sessionDir = tempRoot.appendingPathComponent(sessionID.uuidString, isDirectory: true)

        let pinnedURL = sessionDir.appendingPathComponent("item-1/pinned.txt").standardizedFileURL
        let unpinnedURL = sessionDir.appendingPathComponent("item-2/unpinned.txt").standardizedFileURL

        try writeFile(at: pinnedURL, byteCount: 1500)
        cache.insert(key: "pinned", fileURL: pinnedURL, sessionID: sessionID, byteSize: 1500)
        cache.pin(fileURL: pinnedURL)
        #expect(cache.isPinned(fileURL: pinnedURL))

        try writeFile(at: unpinnedURL, byteCount: 1500)
        cache.insert(key: "unpinned", fileURL: unpinnedURL, sessionID: sessionID, byteSize: 1500)
        #expect(cache.cachedFileURL(for: "pinned") == pinnedURL)
        #expect(cache.cachedFileURL(for: "unpinned") == unpinnedURL)

        cache.evictSession(sessionID)
        #expect(cache.cachedFileURL(for: "unpinned") == nil)
        #expect(!fm.fileExists(atPath: unpinnedURL.path))
        #expect(cache.cachedFileURL(for: "pinned") == pinnedURL)
        #expect(cache.trackedSessionIDs.contains(sessionID))

        cache.unpin(fileURL: pinnedURL)
        #expect(!cache.isPinned(fileURL: pinnedURL))
        #expect(!fm.fileExists(atPath: pinnedURL.path))
        #expect(!fm.fileExists(atPath: sessionDir.path))
        #expect(!cache.trackedSessionIDs.contains(sessionID))
        #expect(cache.currentTotalBytes == 0)
    }

    @Test("cachedFileURL prunes stale records when backing file disappears externally")
    func staleRecordPruning() throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-lru-stale")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = SessionDiskLRUCache<String>(
            rootDirectory: tempRoot,
            maxCacheBytes: 2048,
            minCacheBytes: 1024
        )
        let sessionID = UUID()
        let fileURL = tempRoot.appendingPathComponent("\(sessionID.uuidString)/stale.txt")
        try writeFile(at: fileURL, byteCount: 512)
        cache.insert(key: "stale", fileURL: fileURL, sessionID: sessionID, byteSize: 512)
        #expect(cache.currentTotalBytes == 512)

        try fm.removeItem(at: fileURL)
        #expect(cache.cachedFileURL(for: "stale") == nil)
        #expect(cache.currentTotalBytes == 0)
    }
}
