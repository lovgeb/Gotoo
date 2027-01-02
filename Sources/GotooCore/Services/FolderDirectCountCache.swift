import Foundation

/// 后台异步统计的本地目录直接子项数量快照（子项数及采样时的目录修改时间）。
public struct FolderDirectCountResult: Sendable, Equatable {
    public let directItemCount: Int
    public let modificationDate: Date?

    public init(directItemCount: Int, modificationDate: Date?) {
        self.directItemCount = directItemCount
        self.modificationDate = modificationDate
    }
}

/// 本地目录直接子项数异步缓存（Actor）：基于 `BoundedScanCacheState` 与 `BlockingIOExecutor` 限制并发扫描，
/// 提供 LRU 缓存、修改时间失效、隐藏文件开关隔离与协作取消，并自动跳过远程、仅云端、符号链接、包目录及归档路径。
public actor FolderDirectCountCache: BoundedScanCaching {
    public typealias Counter = @Sendable (URL, Bool, @escaping @Sendable () -> Bool) -> Int?

    public struct CacheKey: Hashable, Sendable {
        public let path: String
        public let includeHidden: Bool

        public init(path: String, includeHidden: Bool) {
            self.path = path
            self.includeHidden = includeHidden
        }
    }

    public static let shared = FolderDirectCountCache()

    public let maxConcurrentScans: Int
    public let maxCachedEntries: Int

    private let counter: Counter
    var scanState: BoundedScanCacheState<CacheKey, FolderDirectCountResult>

    public init(
        maxConcurrentScans: Int = 4,
        maxCachedEntries: Int = 2048,
        counter: @escaping Counter = { url, includeHidden, isCancelled in
            FolderDirectCountCache.defaultDirectCount(at: url, includeHidden: includeHidden, isCancelled: isCancelled)
        }
    ) {
        let clampedConcurrent = max(1, maxConcurrentScans)
        let clampedCached = max(1, maxCachedEntries)
        self.maxConcurrentScans = clampedConcurrent
        self.maxCachedEntries = clampedCached
        self.counter = counter
        self.scanState = BoundedScanCacheState(
            maxConcurrentScans: clampedConcurrent,
            maxCachedEntries: clampedCached
        )
    }

    public static func defaultDirectCount(
        at url: URL,
        includeHidden: Bool,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> Int? {
        guard !isCancelled() else { return nil }
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        guard
            let children = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: options
            )
        else {
            return nil
        }
        guard !isCancelled() else { return nil }
        return children.count
    }

    private static func cacheKey(for url: URL, includeHidden: Bool) -> CacheKey {
        CacheKey(path: url.standardizedFileURL.path, includeHidden: includeHidden)
    }

    private static func currentModificationDate(for url: URL) -> Date? {
        var freshURL = URL(fileURLWithPath: url.standardizedFileURL.path)
        freshURL.removeCachedResourceValue(forKey: .contentModificationDateKey)
        return try? freshURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func cachedCount(for url: URL, key: CacheKey) -> FolderDirectCountResult? {
        cachedValue(forKey: key) { existing in
            existing.modificationDate == Self.currentModificationDate(for: url)
        }
    }

    /// 读取当前有效缓存（若目录修改时间已变化则自动失效并返回 `nil`）。
    public func cachedCount(for url: URL, includeHidden: Bool) -> FolderDirectCountResult? {
        cachedCount(for: url, key: Self.cacheKey(for: url, includeHidden: includeHidden))
    }

    /// 批量读取当前有效缓存（按标准化路径返回命中项，单次 Actor 跳转完成修改时间校验与 LRU 更新）。
    public func cachedCounts(for urls: [URL], includeHidden: Bool) -> [String: FolderDirectCountResult] {
        var results: [String: FolderDirectCountResult] = [:]
        results.reserveCapacity(urls.count)
        for url in urls {
            let key = Self.cacheKey(for: url, includeHidden: includeHidden)
            guard results[key.path] == nil else { continue }
            if let hit = cachedCount(for: url, key: key) {
                results[key.path] = hit
            }
        }
        return results
    }

    /// 异步获取或统计目录直接子项数量；遵循并发上限、修改时间失效、LRU 缓存与调用方 `Task` 协作取消。
    public func directCount(for url: URL, includeHidden: Bool) async -> FolderDirectCountResult? {
        guard !Task.isCancelled else { return nil }
        let initialProbe: (isEligible: Bool, modificationDate: Date?) = await BlockingIOExecutor.run(qos: .utility) {
            guard DirectorySizeCache.isEligibleDirectory(at: url) else {
                return (false, nil)
            }
            return (true, Self.currentModificationDate(for: url))
        }
        guard !Task.isCancelled, initialProbe.isEligible else { return nil }

        let key = Self.cacheKey(for: url, includeHidden: includeHidden)
        let modDateBefore = initialProbe.modificationDate
        if let hit = cachedValue(forKey: key, isValid: { $0.modificationDate == modDateBefore }) {
            return hit
        }

        let acquired = await acquireSlot()
        guard acquired else { return nil }
        defer { releaseSlot() }

        guard !Task.isCancelled else { return nil }

        let modDateAtStart = await BlockingIOExecutor.run(qos: .utility) {
            Self.currentModificationDate(for: url)
        }
        guard !Task.isCancelled else { return nil }

        if let hit = cachedValue(forKey: key, isValid: { $0.modificationDate == modDateAtStart }) {
            return hit
        }

        let cancelFlag = ScanCancellationFlag()
        let countFn = self.counter
        let scanOutcome: (count: Int?, modDateAfter: Date?) = await withTaskCancellationHandler {
            guard !Task.isCancelled && !cancelFlag.isCancelled else {
                return (nil, nil)
            }
            return await BlockingIOExecutor.run(qos: .utility) {
                guard !cancelFlag.isCancelled else {
                    return (nil, nil)
                }
                let count = countFn(url, includeHidden) { cancelFlag.isCancelled }
                guard !cancelFlag.isCancelled, let count else {
                    return (nil, nil)
                }
                let modDateAfter = Self.currentModificationDate(for: url)
                return (count, modDateAfter)
            }
        } onCancel: {
            cancelFlag.cancel()
        }

        guard !Task.isCancelled, !cancelFlag.isCancelled, let count = scanOutcome.count else {
            return nil
        }

        let result = FolderDirectCountResult(
            directItemCount: count,
            modificationDate: scanOutcome.modDateAfter ?? modDateAtStart
        )
        store(result, forKey: key)
        return result
    }

    public func invalidate(url: URL) {
        let path = url.standardizedFileURL.path
        scanState.removeValue(forKey: CacheKey(path: path, includeHidden: false))
        scanState.removeValue(forKey: CacheKey(path: path, includeHidden: true))
    }

    public func clear() {
        scanState.removeAll()
    }

    public var cachedEntryCount: Int { scanState.count }
}
