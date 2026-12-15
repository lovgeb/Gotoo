import Foundation

/// 监控指定目录（默认 `~/Downloads`）的新增文件与文件夹，
/// 自动过滤隐藏文件与未完成下载临时文件，并在文件大小稳定后回调通知暂存架或安装包服务。
@MainActor
public final class AutoStashService {

    public static let shared = AutoStashService()

    public nonisolated static var defaultWatchDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// 常见浏览器与下载器的未完成/临时文件扩展名（小写）。
    private static let transientExtensions: Set<String> = [
        "download",
        "crdownload",
        "part",
        "tmp",
        "temp",
        "opdownload",
        "filepart",
        "!qb",
        "aria2",
        "partial",
        "downloading",
        "incomplete",
        "!ut",
        "bc!",
        "xltd",
    ]

    private struct StabilitySnapshot: Equatable {
        let isDirectory: Bool
        let fileSize: Int64?
        let modificationTimestamp: TimeInterval?
    }

    private struct PendingCandidate {
        let dirKey: String
        let itemKey: String
        let url: URL
        var snapshot: StabilitySnapshot
        var checkAfter: Date
        var attempts: Int
    }

    /// 新条目就绪（文件存在且大小已稳定）时触发，可直接传给 `AppState.shared.addToStash(_:)`。
    public var onNewEntriesReady: (([FileEntry]) -> Void)?

    /// 新文件/目录 URL 就绪时触发（可用于串联 `.dmg` 自动安装等后续动作）。
    public var onNewURLsDetected: (([URL]) -> Void)?

    /// 稳定性防抖等待时长（秒）。单元测试中可调小（如 `0.05`）以加速验证。
    public var stabilityDelay: TimeInterval

    /// 针对持续写入中的大文件最多连续重检次数（超过后强制放行避免永久滞留）。
    public var maxStabilityChecks: Int

    /// 兜底定时轮询间隔（秒），用于在 TCC 权限刚授予或底层 FSEvents 丢失时自愈补扫。
    public var fallbackPollInterval: TimeInterval?

    public private(set) var isEnabled: Bool = false
    public private(set) var watchedDirectories: [URL] = []
    internal private(set) var ensureWatchersCallCountForTesting: Int = 0

    private var watchersByDirKey: [String: DirectoryWatcher] = [:]
    private var directoryURLByDirKey: [String: URL] = [:]
    private var knownPathsByDirectory: [String: Set<String>] = [:]
    private var emittedPaths: Set<String> = []
    private var pendingCandidates: [String: PendingCandidate] = [:]

    nonisolated(unsafe) private var stabilityTask: Task<Void, Never>?
    nonisolated(unsafe) private var pollTask: Task<Void, Never>?

    public init(
        stabilityDelay: TimeInterval = 0.6,
        maxStabilityChecks: Int = 600,
        fallbackPollInterval: TimeInterval? = 2.0
    ) {
        self.stabilityDelay = max(0, stabilityDelay)
        self.maxStabilityChecks = max(1, maxStabilityChecks)
        self.fallbackPollInterval = fallbackPollInterval
    }

    deinit {
        stabilityTask?.cancel()
        pollTask?.cancel()
    }

    // MARK: - 配置与启停

    /// 按目录 URL 列表配置自动监听。`enabled == true` 且 `directories` 为空时默认监听 `~/Downloads`。
    public func configure(enabled: Bool, directories: [URL] = []) {
        guard enabled else {
            stop()
            return
        }

        let requested = directories.isEmpty ? [Self.defaultWatchDirectory] : directories
        let fm = FileManager.default

        var orderedDirKeys: [String] = []
        var targetDirsByKey: [String: URL] = [:]

        for rawURL in requested where rawURL.isFileURL {
            let standardized = rawURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let dirKey = Self.canonicalDirectoryKey(for: standardized)
            if targetDirsByKey[dirKey] == nil {
                targetDirsByKey[dirKey] = standardized
                orderedDirKeys.append(dirKey)
            }
        }

        isEnabled = true

        // 移除不再需要监听的目录
        let targetKeySet = Set(orderedDirKeys)
        let removedKeys = Array(watchersByDirKey.keys).filter { !targetKeySet.contains($0) }
        for dirKey in removedKeys {
            teardownWatcher(forDirKey: dirKey)
        }

        // 为新增目录建立初始快照并启动 DirectoryWatcher；已监听目录若尚未取得权限快照或监听失效则尝试恢复
        for dirKey in orderedDirKeys {
            guard let dirURL = targetDirsByKey[dirKey] else { continue }
            directoryURLByDirKey[dirKey] = dirURL
            if knownPathsByDirectory[dirKey] == nil {
                snapshotExistingItems(in: dirURL, dirKey: dirKey)
            }
            if watchersByDirKey[dirKey]?.isWatching != true {
                startWatcher(for: dirURL, dirKey: dirKey)
            }
        }

        watchedDirectories = orderedDirKeys.compactMap { directoryURLByDirKey[$0] }
        startPollLoopIfNeeded()
    }

    /// 按路径字符串配置（支持 `~` 展开；空数组或全空白时默认监听 `~/Downloads`）。
    public func configure(enabled: Bool, directoryPaths: [String]) {
        let urls: [URL] =
            directoryPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        configure(enabled: enabled, directories: urls)
    }

    /// 停止所有目录监听与待确认稳定性检查，并清空内存状态。
    public func stop() {
        isEnabled = false
        stabilityTask?.cancel()
        stabilityTask = nil
        pollTask?.cancel()
        pollTask = nil
        for watcher in watchersByDirKey.values {
            watcher.stop()
        }
        watchersByDirKey.removeAll()
        directoryURLByDirKey.removeAll()
        knownPathsByDirectory.removeAll()
        emittedPaths.removeAll()
        pendingCandidates.removeAll()
        watchedDirectories = []
    }

    // MARK: - 变更处理与测试入口

    /// 立即扫描全部已监听目录（用于单元测试确定性触发，不依赖底层文件系统事件延迟）。
    public func scanNowForTesting() {
        guard isEnabled else { return }
        for dirURL in watchedDirectories {
            processChange(in: dirURL)
        }
    }

    /// 检查失效的目录监听器（如用户刚授予 macOS 文件夹访问权限）并主动补扫一次增量变化。
    public func ensureWatchersActiveAndScan() {
        ensureWatchersCallCountForTesting += 1
        guard isEnabled else { return }
        for dirURL in watchedDirectories {
            let dirKey = Self.canonicalDirectoryKey(for: dirURL)
            if knownPathsByDirectory[dirKey] == nil {
                if snapshotExistingItems(in: dirURL, dirKey: dirKey),
                    watchersByDirKey[dirKey]?.isWatching != true
                {
                    startWatcher(for: dirURL, dirKey: dirKey)
                }
                continue
            }
            if watchersByDirKey[dirKey]?.isWatching != true {
                startWatcher(for: dirURL, dirKey: dirKey)
            }
            processChange(in: dirURL)
        }
    }

    /// 扫描指定已监听目录的增量变更。
    public func processChange(in directory: URL) {
        guard isEnabled else { return }
        let dirKey = Self.canonicalDirectoryKey(for: directory)
        guard let watchedURL = directoryURLByDirKey[dirKey] else { return }

        guard let currentItems = listDirectItems(in: watchedURL, dirKey: dirKey) else {
            return
        }
        if knownPathsByDirectory[dirKey] == nil {
            let existingKeys = Set(
                currentItems
                    .filter { !Self.shouldIgnore($0.url) }
                    .map(\.itemKey)
            )
            knownPathsByDirectory[dirKey] = existingKeys
            return
        }
        let allCurrentKeys = Set(currentItems.map(\.itemKey))

        // 清理已从目录中删除或移走的历史记录，以便未来同名新文件可被再次识别
        if var known = knownPathsByDirectory[dirKey] {
            let removed = known.subtracting(allCurrentKeys)
            if !removed.isEmpty {
                known.subtract(removed)
                knownPathsByDirectory[dirKey] = known
                emittedPaths.subtract(removed)
            }
        }

        // 清理已消失或变成被忽略状态的待检候选项
        let validCandidateKeys = Set(
            currentItems
                .filter { !Self.shouldIgnore($0.url) }
                .map(\.itemKey)
        )
        for (itemKey, candidate) in pendingCandidates where candidate.dirKey == dirKey {
            if !validCandidateKeys.contains(itemKey) {
                pendingCandidates.removeValue(forKey: itemKey)
            }
        }

        let knownSet = knownPathsByDirectory[dirKey] ?? []
        let now = Date()
        var addedCandidate = false

        for item in currentItems {
            guard !Self.shouldIgnore(item.url) else { continue }
            guard !Self.hasActiveCompanionTempFile(for: item.url) else { continue }
            guard !knownSet.contains(item.itemKey) else { continue }
            guard !emittedPaths.contains(item.itemKey) else { continue }
            guard pendingCandidates[item.itemKey] == nil else { continue }
            guard let snapshot = Self.captureStabilitySnapshot(for: item.url) else { continue }

            pendingCandidates[item.itemKey] = PendingCandidate(
                dirKey: dirKey,
                itemKey: item.itemKey,
                url: item.url,
                snapshot: snapshot,
                checkAfter: now.addingTimeInterval(stabilityDelay),
                attempts: 0
            )
            addedCandidate = true
        }

        if addedCandidate {
            scheduleNextStabilityCheck()
        }
    }

    // MARK: - 过滤规则

    /// 判断路径是否为隐藏文件或未完成下载的临时文件。
    public static func shouldIgnore(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.isEmpty || name.hasPrefix(".") || name.hasPrefix("~$") || name == "Icon\r" {
            return true
        }

        let lowerName = name.lowercased()
        if lowerName.hasSuffix(".xltd.cfg") {
            return true
        }

        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty && transientExtensions.contains(ext) {
            return true
        }

        let freshURL = URL(fileURLWithPath: url.path)
        if let values = try? freshURL.resourceValues(forKeys: [.isHiddenKey]), values.isHidden == true {
            return true
        }

        return false
    }

    /// 检查同目录是否存在 Firefox `.part` 或 aria2 `.aria2` 等伴生未完成下载控制文件。
    private static func hasActiveCompanionTempFile(for url: URL) -> Bool {
        let fm = FileManager.default
        let basePath = url.path
        return fm.fileExists(atPath: basePath + ".part")
            || fm.fileExists(atPath: basePath + ".aria2")
    }

    // MARK: - 内部实现

    private func startWatcher(for dirURL: URL, dirKey: String) {
        let watcher = DirectoryWatcher()
        watcher.onChange = { [weak self] in
            self?.processChange(in: dirURL)
        }
        watcher.watch(url: dirURL)
        if watcher.isWatching {
            watchersByDirKey[dirKey] = watcher
        } else {
            watchersByDirKey.removeValue(forKey: dirKey)
        }
    }

    private func startPollLoopIfNeeded() {
        pollTask?.cancel()
        pollTask = nil
        guard isEnabled, let interval = fallbackPollInterval, interval > 0 else { return }
        let sleepNanos = UInt64((interval * 1_000_000_000).rounded(.up))
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: sleepNanos)
                guard !Task.isCancelled, let self, self.isEnabled else { break }
                self.ensureWatchersActiveAndScan()
            }
        }
    }

    private func teardownWatcher(forDirKey dirKey: String) {
        watchersByDirKey[dirKey]?.stop()
        watchersByDirKey.removeValue(forKey: dirKey)
        directoryURLByDirKey.removeValue(forKey: dirKey)
        if let known = knownPathsByDirectory.removeValue(forKey: dirKey) {
            emittedPaths.subtract(known)
        }
        pendingCandidates = pendingCandidates.filter { $0.value.dirKey != dirKey }
    }

    @discardableResult
    private func snapshotExistingItems(in dirURL: URL, dirKey: String) -> Bool {
        guard let items = listDirectItems(in: dirURL, dirKey: dirKey) else {
            return false
        }
        // 仅记录当前非临时项为已知文件；若启动时某文件处于 .crdownload 状态，
        // 重命名为最终文件名后将不在 knownPaths 中，从而可正常被自动收入。
        let existingKeys = Set(
            items
                .filter { !Self.shouldIgnore($0.url) }
                .map(\.itemKey)
        )
        knownPathsByDirectory[dirKey] = existingKeys
        return true
    }

    private func listDirectItems(in dirURL: URL, dirKey: String) -> [(itemKey: String, url: URL)]? {
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isHiddenKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return nil
        }
        return urls.map { itemURL in
            let standardized = itemURL.standardizedFileURL
            let key = "\(dirKey)/\(standardized.lastPathComponent)"
            return (itemKey: key, url: standardized)
        }
    }

    private func scheduleNextStabilityCheck() {
        stabilityTask?.cancel()
        stabilityTask = nil

        guard isEnabled, !pendingCandidates.isEmpty else { return }

        let earliest = pendingCandidates.values.map(\.checkAfter).min() ?? Date()
        let waitSeconds = max(0, earliest.timeIntervalSinceNow)
        let sleepNanos = UInt64((waitSeconds * 1_000_000_000).rounded(.up))

        stabilityTask = Task { @MainActor [weak self] in
            if sleepNanos > 0 {
                try? await Task.sleep(nanoseconds: sleepNanos)
            }
            guard !Task.isCancelled else { return }
            self?.evaluatePendingCandidates()
        }
    }

    private func evaluatePendingCandidates() {
        stabilityTask = nil
        guard isEnabled else { return }

        let now = Date()
        let dueKeys =
            pendingCandidates
            .filter { $0.value.checkAfter <= now.addingTimeInterval(0.005) }
            .map(\.key)

        var readyURLs: [URL] = []

        for itemKey in dueKeys {
            guard var candidate = pendingCandidates[itemKey] else { continue }

            // 若目录已停止监听，或文件已被删除/变成临时或隐藏文件，直接丢弃
            guard directoryURLByDirKey[candidate.dirKey] != nil,
                !Self.shouldIgnore(candidate.url),
                let currentSnapshot = Self.captureStabilitySnapshot(for: candidate.url)
            else {
                pendingCandidates.removeValue(forKey: itemKey)
                continue
            }

            // Firefox / aria2 等下载器会同时创建目标占位文件与 `.part` / `.aria2` 伴生文件
            if Self.hasActiveCompanionTempFile(for: candidate.url) {
                candidate.snapshot = currentSnapshot
                candidate.checkAfter = now.addingTimeInterval(max(stabilityDelay, 0.02))
                pendingCandidates[itemKey] = candidate
                continue
            }

            let isStable = (currentSnapshot == candidate.snapshot) || (candidate.attempts >= maxStabilityChecks)
            if isStable {
                pendingCandidates.removeValue(forKey: itemKey)
                let alreadyKnown = knownPathsByDirectory[candidate.dirKey]?.contains(itemKey) ?? false
                if !alreadyKnown && !emittedPaths.contains(itemKey) {
                    knownPathsByDirectory[candidate.dirKey, default: []].insert(itemKey)
                    emittedPaths.insert(itemKey)
                    // 使用全新 URL 实例确保 FileEntry 读取到稳定后的最新元数据
                    readyURLs.append(URL(fileURLWithPath: candidate.url.path))
                }
            } else {
                candidate.snapshot = currentSnapshot
                candidate.attempts += 1
                candidate.checkAfter = now.addingTimeInterval(max(stabilityDelay, 0.02))
                pendingCandidates[itemKey] = candidate
            }
        }

        if !readyURLs.isEmpty {
            readyURLs.sort { lhs, rhs in
                let cmp = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.path < rhs.path
            }
            let entries = readyURLs.map { FileService.makeEntry(for: $0) }
            onNewEntriesReady?(entries)
            onNewURLsDetected?(readyURLs)
        }

        if !pendingCandidates.isEmpty {
            scheduleNextStabilityCheck()
        }
    }

    private static func canonicalDirectoryKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func captureStabilitySnapshot(for url: URL) -> StabilitySnapshot? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }

        let freshURL = URL(fileURLWithPath: url.path)
        let values = try? freshURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .contentModificationDateKey,
        ])

        let isDirectory = values?.isDirectory ?? isDir.boolValue
        let isPackage = values?.isPackage ?? false
        let rawSize = values?.fileSize ?? values?.totalFileSize
        let fileSize: Int64? = (isDirectory && !isPackage) ? nil : rawSize.map { Int64($0) }
        let modTimestamp = values?.contentModificationDate?.timeIntervalSinceReferenceDate

        return StabilitySnapshot(
            isDirectory: isDirectory,
            fileSize: fileSize,
            modificationTimestamp: modTimestamp
        )
    }
}
