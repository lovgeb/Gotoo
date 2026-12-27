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

/// 本地目录体积异步缓存（Actor）：限制并发扫描数量（默认最多 2 个），提供 LRU 缓存、修改时间失效与协作取消，
/// 并自动跳过远程、仅云端、符号链接、包目录及归档虚拟路径。
public actor DirectorySizeCache: BoundedScanCaching {
    public typealias Calculator = @Sendable (URL, @escaping @Sendable () -> Bool) -> (bytes: Int64, itemCount: Int)

    public static let shared = DirectorySizeCache()

    public let maxConcurrentScans: Int
    public let maxCachedEntries: Int

    private let calculator: Calculator
    var scanState: BoundedScanCacheState<String, DirectorySizeResult>

    public init(
        maxConcurrentScans: Int = 2,
        maxCachedEntries: Int = 1024,
        calculator: @escaping Calculator = { url, isCancelled in
            FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }
    ) {
        let clampedConcurrent = max(1, maxConcurrentScans)
        let clampedCached = max(1, maxCachedEntries)
        self.maxConcurrentScans = clampedConcurrent
        self.maxCachedEntries = clampedCached
        self.calculator = calculator
        self.scanState = BoundedScanCacheState(
            maxConcurrentScans: clampedConcurrent,
            maxCachedEntries: clampedCached
        )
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

    /// 仅基于 `FileEntry` 内存字段判断是否适合进行后台目录体积计算（不触发磁盘元数据 I/O）。
    public static func isEligibleInMemory(entry: FileEntry) -> Bool {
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
        return true
    }

    /// 判断 `FileEntry` 是否适合进行后台目录体积计算。
    public static func isEligible(entry: FileEntry) -> Bool {
        guard isEligibleInMemory(entry: entry) else {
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
        cachedValue(forKey: key) { existing in
            existing.modificationDate == Self.currentModificationDate(for: url)
        }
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
        scanState.removeValue(forKey: Self.cacheKey(for: url))
    }

    public func clear() {
        scanState.removeAll()
    }

    public var cachedCount: Int { scanState.count }
}
