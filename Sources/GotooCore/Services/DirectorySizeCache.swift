import Foundation

/// 后台异步计算的目录体积快照（字节数、子项目数及采样时的目录修改时间）。
public struct DirectorySizeResult: Sendable, Equatable {
    public let bytes: Int64
    public let itemCount: Int
    public let modificationDate: Date?

    public init(bytes: Int64, itemCount: Int, modificationDate: Date?) {
        self.bytes = bytes
        self.itemCount = itemCount
        self.modificationDate = modificationDate
    }
}

private final class DirectoryScanCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

/// 本地目录体积异步缓存（Actor）：限制并发扫描数量（默认最多 2 个），提供 LRU 缓存、修改时间失效与协作取消，
/// 并自动跳过远程、仅云端、符号链接、包目录及归档虚拟路径。
public actor DirectorySizeCache {
    public typealias Calculator = @Sendable (URL, @escaping @Sendable () -> Bool) -> (bytes: Int64, itemCount: Int)

    public static let shared = DirectorySizeCache()

    public let maxConcurrentScans: Int
    public let maxCachedEntries: Int

    private struct CacheEntry {
        var result: DirectorySizeResult
        var accessOrder: UInt64
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let calculator: Calculator
    private var cache: [String: CacheEntry] = [:]
    private var accessCounter: UInt64 = 0
    private var activeScans: Int = 0
    private var waiters: [Waiter] = []

    public init(
        maxConcurrentScans: Int = 2,
        maxCachedEntries: Int = 1024,
        calculator: @escaping Calculator = { url, isCancelled in
            FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }
    ) {
        self.maxConcurrentScans = max(1, maxConcurrentScans)
        self.maxCachedEntries = max(1, maxCachedEntries)
        self.calculator = calculator
    }

    /// 判断本地目录 URL 是否适合进行后台体积遍历（跳过远程、云端占位、符号链接、包目录及归档路径）。
    public static func isEligibleDirectory(at url: URL, allowPackageRoot: Bool = false) -> Bool {
        guard url.isFileURL else { return false }
        if ArchiveLocationURL.isArchiveURL(url)
            || RemoteLocationURL.parse(url) != nil
            || CloudLocationURL.parse(url) != nil
        {
            return false
        }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return false
        }
        guard values.isDirectory == true,
            (allowPackageRoot || values.isPackage != true),
            values.isSymbolicLink != true
        else {
            return false
        }
        if values.isUbiquitousItem == true,
            values.ubiquitousItemDownloadingStatus == .notDownloaded
        {
            return false
        }
        return true
    }

    /// 判断 `FileEntry` 是否适合进行后台目录体积计算。
    public static func isEligible(entry: FileEntry) -> Bool {
        guard entry.isDirectory,
            !entry.isPackage,
            !entry.isRemote,
            !entry.isArchiveMember,
            !entry.isSymlink,
            entry.url.isFileURL
        else {
            return false
        }
        if case .cloudOnly = entry.cloudSyncState {
            return false
        }
        return isEligibleDirectory(at: entry.url)
    }

    private static func cacheKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    private static func currentModificationDate(for url: URL) -> Date? {
        var freshURL = URL(fileURLWithPath: url.standardizedFileURL.path)
        freshURL.removeCachedResourceValue(forKey: .contentModificationDateKey)
        return try? freshURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func cachedSize(for url: URL, key: String) -> DirectorySizeResult? {
        guard var entry = cache[key] else { return nil }
        let modDate = Self.currentModificationDate(for: url)
        guard entry.result.modificationDate == modDate else {
            cache.removeValue(forKey: key)
            return nil
        }
        accessCounter &+= 1
        entry.accessOrder = accessCounter
        cache[key] = entry
        return entry.result
    }

    /// 读取当前有效缓存（若目录修改时间已变化则自动失效并返回 `nil`）。
    public func cachedSize(for url: URL) -> DirectorySizeResult? {
        cachedSize(for: url, key: Self.cacheKey(for: url))
    }

    /// 批量读取当前有效缓存（在单次 Actor 跳转内复用修改时间校验与 LRU 访问顺序更新）。
    public func cachedSizes(for urls: [URL]) -> [String: DirectorySizeResult] {
        var results: [String: DirectorySizeResult] = [:]
        results.reserveCapacity(urls.count)
        for url in urls {
            let key = Self.cacheKey(for: url)
            guard results[key] == nil else { continue }
            if let hit = cachedSize(for: url, key: key) {
                results[key] = hit
            }
        }
        return results
    }

    /// 异步获取或计算目录体积；遵循并发上限、修改时间失效、LRU 缓存与调用方 `Task` 协作取消。
    public func size(for url: URL, allowPackageRoot: Bool = false) async -> DirectorySizeResult? {
        guard !Task.isCancelled else { return nil }
        let initialProbe: (isEligible: Bool, modificationDate: Date?) = await BlockingIOExecutor.run(qos: .utility) {
            guard Self.isEligibleDirectory(at: url, allowPackageRoot: allowPackageRoot) else {
                return (false, nil)
            }
            return (true, Self.currentModificationDate(for: url))
        }
        guard !Task.isCancelled, initialProbe.isEligible else { return nil }

        let key = Self.cacheKey(for: url)
        let modDateBefore = initialProbe.modificationDate
        if var existing = cache[key] {
            if existing.result.modificationDate == modDateBefore {
                accessCounter &+= 1
                existing.accessOrder = accessCounter
                cache[key] = existing
                return existing.result
            }
            cache.removeValue(forKey: key)
        }

        let acquired = await acquireSlot()
        guard acquired else { return nil }
        defer { releaseSlot() }

        if Task.isCancelled {
            return nil
        }

        let modDateAtStart = await BlockingIOExecutor.run(qos: .utility) {
            Self.currentModificationDate(for: url)
        }
        if Task.isCancelled {
            return nil
        }
        if var existing = cache[key], existing.result.modificationDate == modDateAtStart {
            accessCounter &+= 1
            existing.accessOrder = accessCounter
            cache[key] = existing
            return existing.result
        }

        let cancelFlag = DirectoryScanCancellationFlag()
        let calc = self.calculator
        let scanOutcome: (bytes: Int64, itemCount: Int, modDateAfter: Date?) = await withTaskCancellationHandler {
            guard !Task.isCancelled && !cancelFlag.isCancelled else {
                return (0, 0, nil)
            }
            return await BlockingIOExecutor.run(qos: .utility) {
                guard !cancelFlag.isCancelled else {
                    return (0, 0, nil)
                }
                let stats = calc(url) { cancelFlag.isCancelled }
                guard !cancelFlag.isCancelled else {
                    return (stats.bytes, stats.itemCount, nil)
                }
                let modDateAfter = Self.currentModificationDate(for: url)
                return (stats.bytes, stats.itemCount, modDateAfter)
            }
        } onCancel: {
            cancelFlag.cancel()
        }

        guard !Task.isCancelled && !cancelFlag.isCancelled else {
            return nil
        }

        let result = DirectorySizeResult(
            bytes: scanOutcome.bytes,
            itemCount: scanOutcome.itemCount,
            modificationDate: scanOutcome.modDateAfter ?? modDateAtStart
        )
        store(result, forKey: key)
        return result
    }

    public func invalidate(url: URL) {
        cache.removeValue(forKey: Self.cacheKey(for: url))
    }

    public func clear() {
        cache.removeAll()
    }

    public var cachedCount: Int { cache.count }

    private func store(_ result: DirectorySizeResult, forKey key: String) {
        accessCounter &+= 1
        cache[key] = CacheEntry(result: result, accessOrder: accessCounter)
        while cache.count > maxCachedEntries {
            if let oldestKey = cache.min(by: { $0.value.accessOrder < $1.value.accessOrder })?.key {
                cache.removeValue(forKey: oldestKey)
            } else {
                break
            }
        }
    }

    private func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeScans < maxConcurrentScans {
            activeScans += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeScans < maxConcurrentScans {
                    activeScans += 1
                    continuation.resume(returning: true)
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeScans = max(0, activeScans - 1)
    }
}
