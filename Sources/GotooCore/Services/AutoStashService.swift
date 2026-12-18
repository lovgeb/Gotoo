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
    private nonisolated static let transientExtensions: Set<String> = [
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
    internal private(set) var fallbackPollTickCountForTesting: Int = 0
    internal var backgroundWorkDelayNanosForTesting: UInt64 = 0
    internal var onBackgroundWorkThreadCheckForTesting: (@Sendable (Bool) -> Void)?

    internal var isFallbackPollLoopActiveForTesting: Bool {
        pollTask != nil
    }

    private let scanner = AutoStashScanActor()
    private var generation: UInt64 = 0
    private var watchersByDirKey: [String: DirectoryWatcher] = [:]
    private var directoryURLByDirKey: [String: URL] = [:]
    private var baselineReadyDirKeys: Set<String> = []
    private var initialBaselineCutoffByDirKey: [String: Date] = [:]
    private var scheduledStabilityCheckDate: Date?
    private var isEvaluatingStability: Bool = false
    private var pendingRescheduleAfterEvaluation: Date?
    private var activePollInterval: TimeInterval?

    nonisolated(unsafe) private var stabilityTask: Task<Void, Never>?
    nonisolated(unsafe) private var pollTask: Task<Void, Never>?
    nonisolated(unsafe) private var coordinatorTasks: [UUID: Task<Void, Never>] = [:]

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
        for task in coordinatorTasks.values {
            task.cancel()
        }
    }

    // MARK: - 配置与启停

    /// 按目录 URL 列表配置自动监听。`enabled == true` 且 `directories` 为空时默认监听 `~/Downloads`。
    public func configure(enabled: Bool, directories: [URL] = []) {
        guard enabled else {
            stop()
            return
        }

        let wasEnabled = isEnabled
        if !wasEnabled {
            generation &+= 1
        }
        let currentGeneration = generation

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
        let removedKeys = Array(directoryURLByDirKey.keys).filter { !targetKeySet.contains($0) }
        for dirKey in removedKeys {
            teardownWatcher(forDirKey: dirKey)
        }
        if !removedKeys.isEmpty {
            let removedSet = Set(removedKeys)
            spawnCoordinatorTask { [weak self] in
                guard let self else { return }
                await self.scanner.teardownDirectories(removedSet, generation: currentGeneration)
            }
        }

        // 启动 DirectoryWatcher；新增或尚未建立基线的目录通过后台 actor 异步采集基线快照
        var dirsNeedingBaseline: [(dirKey: String, url: URL)] = []
        for dirKey in orderedDirKeys {
            guard let dirURL = targetDirsByKey[dirKey] else { continue }
            directoryURLByDirKey[dirKey] = dirURL
            if watchersByDirKey[dirKey]?.isWatching != true {
                startWatcher(for: dirURL, dirKey: dirKey)
            }
            if !baselineReadyDirKeys.contains(dirKey) {
                dirsNeedingBaseline.append((dirKey: dirKey, url: dirURL))
            }
        }

        watchedDirectories = orderedDirKeys.compactMap { directoryURLByDirKey[$0] }

        // 在完成 watcher 挂载后记录基线截止时间：此前已存在的文件归入基线，之后新写入的文件将被正常识别
        let baselineCutoff = Date()
        for item in dirsNeedingBaseline {
            initialBaselineCutoffByDirKey[item.dirKey] = baselineCutoff
            scheduleBackgroundScan(
                dirURL: item.url,
                dirKey: item.dirKey,
                generation: currentGeneration,
                baselineCutoff: baselineCutoff
            )
        }

        updatePollLoopForWatcherHealth()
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
        generation &+= 1
        let stoppedGeneration = generation

        stabilityTask?.cancel()
        stabilityTask = nil
        scheduledStabilityCheckDate = nil
        isEvaluatingStability = false
        pendingRescheduleAfterEvaluation = nil
        pollTask?.cancel()
        pollTask = nil
        activePollInterval = nil

        for task in coordinatorTasks.values {
            task.cancel()
        }
        coordinatorTasks.removeAll()

        for watcher in watchersByDirKey.values {
            watcher.stop()
        }
        watchersByDirKey.removeAll()
        directoryURLByDirKey.removeAll()
        baselineReadyDirKeys.removeAll()
        initialBaselineCutoffByDirKey.removeAll()
        watchedDirectories = []

        let scannerRef = scanner
        Task {
            await scannerRef.reset(generation: stoppedGeneration)
        }
    }

    // MARK: - 变更处理与测试入口

    /// 立即扫描全部已监听目录（用于单元测试确定性触发，不依赖底层文件系统事件延迟）。
    public func scanNowForTesting() {
        guard isEnabled else { return }
        for dirURL in watchedDirectories {
            processChange(in: dirURL)
        }
    }

    /// 检查失效的目录监听器（如用户刚授予 macOS 文件夹访问权限）并在后台触发恢复补扫。
    public func ensureWatchersActiveAndScan() {
        ensureWatchersCallCountForTesting += 1
        guard isEnabled else { return }

        let currentGeneration = generation
        for dirURL in watchedDirectories {
            let dirKey = Self.canonicalDirectoryKey(for: dirURL)
            let wasWatching = watchersByDirKey[dirKey]?.isWatching == true
            if !wasWatching {
                startWatcher(for: dirURL, dirKey: dirKey)
            }
            let cutoff = baselineReadyDirKeys.contains(dirKey) ? nil : initialBaselineCutoffByDirKey[dirKey]
            scheduleBackgroundScan(
                dirURL: dirURL,
                dirKey: dirKey,
                generation: currentGeneration,
                baselineCutoff: cutoff
            )
        }

        updatePollLoopForWatcherHealth()
    }

    /// 扫描指定已监听目录的增量变更（在后台 actor 执行并按目录合并并发事件）。
    public func processChange(in directory: URL) {
        guard isEnabled else { return }
        let dirKey = Self.canonicalDirectoryKey(for: directory)
        guard let watchedURL = directoryURLByDirKey[dirKey] else { return }

        let cutoff = baselineReadyDirKeys.contains(dirKey) ? nil : initialBaselineCutoffByDirKey[dirKey]
        scheduleBackgroundScan(
            dirURL: watchedURL,
            dirKey: dirKey,
            generation: generation,
            baselineCutoff: cutoff
        )
    }

    internal func isDirectoryHealthyForTesting(_ directory: URL) -> Bool {
        let dirKey = Self.canonicalDirectoryKey(for: directory)
        return baselineReadyDirKeys.contains(dirKey) && watchersByDirKey[dirKey]?.isWatching == true
    }

    internal func waitForPendingScansForTesting() async {
        let tasks = Array(coordinatorTasks.values)
        for task in tasks {
            await task.value
        }
    }

    // MARK: - 过滤规则

    /// 判断路径是否为隐藏文件或未完成下载的临时文件。
    public nonisolated static func shouldIgnore(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if shouldIgnoreByName(name: name, pathExtension: url.pathExtension) {
            return true
        }

        let freshURL = URL(fileURLWithPath: url.path)
        if let values = try? freshURL.resourceValues(forKeys: [.isHiddenKey]), values.isHidden == true {
            return true
        }

        return false
    }

    internal nonisolated static func shouldIgnoreByName(name: String, pathExtension: String) -> Bool {
        if name.isEmpty || name.hasPrefix(".") || name.hasPrefix("~$") || name == "Icon\r" {
            return true
        }

        let lowerName = name.lowercased()
        if lowerName.hasSuffix(".xltd.cfg") {
            return true
        }

        let ext = pathExtension.lowercased()
        if !ext.isEmpty && transientExtensions.contains(ext) {
            return true
        }

        return false
    }

    // MARK: - 内部实现

    private var hasUnhealthyDirectories: Bool {
        guard isEnabled, !watchedDirectories.isEmpty else { return false }
        for dirURL in watchedDirectories {
            let dirKey = Self.canonicalDirectoryKey(for: dirURL)
            if !baselineReadyDirKeys.contains(dirKey) || watchersByDirKey[dirKey]?.isWatching != true {
                return true
            }
        }
        return false
    }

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

    private func updatePollLoopForWatcherHealth() {
        if hasUnhealthyDirectories {
            startPollLoopIfNeeded()
        } else {
            pollTask?.cancel()
            pollTask = nil
            activePollInterval = nil
        }
    }

    private func startPollLoopIfNeeded() {
        guard isEnabled, hasUnhealthyDirectories, let interval = fallbackPollInterval, interval > 0 else {
            pollTask?.cancel()
            pollTask = nil
            activePollInterval = nil
            return
        }

        if pollTask != nil, activePollInterval == interval {
            return
        }

        pollTask?.cancel()
        pollTask = nil
        activePollInterval = interval
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isEnabled else { break }
                guard self.hasUnhealthyDirectories else {
                    self.pollTask = nil
                    self.activePollInterval = nil
                    break
                }
                self.fallbackPollTickCountForTesting += 1
                self.pollUnhealthyDirectories()
            }
        }
    }

    private func pollUnhealthyDirectories() {
        guard isEnabled else { return }
        let currentGeneration = generation

        for dirURL in watchedDirectories {
            let dirKey = Self.canonicalDirectoryKey(for: dirURL)
            let hasBaseline = baselineReadyDirKeys.contains(dirKey)
            let isWatching = watchersByDirKey[dirKey]?.isWatching == true

            guard !hasBaseline || !isWatching else { continue }

            if !isWatching {
                startWatcher(for: dirURL, dirKey: dirKey)
            }

            // 权限恢复后首次补采基线不使用初始 cutoff，避免淹没未授权期间已存在的旧文件
            scheduleBackgroundScan(
                dirURL: dirURL,
                dirKey: dirKey,
                generation: currentGeneration,
                baselineCutoff: nil
            )
        }

        updatePollLoopForWatcherHealth()
    }

    private func teardownWatcher(forDirKey dirKey: String) {
        watchersByDirKey[dirKey]?.stop()
        watchersByDirKey.removeValue(forKey: dirKey)
        directoryURLByDirKey.removeValue(forKey: dirKey)
        baselineReadyDirKeys.remove(dirKey)
        initialBaselineCutoffByDirKey.removeValue(forKey: dirKey)
    }

    private func scheduleBackgroundScan(
        dirURL: URL,
        dirKey: String,
        generation expectedGeneration: UInt64,
        baselineCutoff: Date?
    ) {
        let request = AutoStashScanRequest(
            generation: expectedGeneration,
            dirKey: dirKey,
            dirURL: dirURL,
            stabilityDelay: stabilityDelay,
            baselineCutoff: baselineCutoff,
            testingDelayNanos: backgroundWorkDelayNanosForTesting,
            threadCheckObserver: onBackgroundWorkThreadCheckForTesting
        )

        spawnCoordinatorTask { [weak self] in
            guard let self else { return }
            guard let outcome = await self.scanner.runCoalescedScan(request) else { return }
            guard !Task.isCancelled else { return }
            self.applyScanOutcome(outcome)
        }
    }

    private func applyScanOutcome(_ outcome: AutoStashScanOutcome) {
        guard isEnabled, outcome.generation == generation else { return }
        guard directoryURLByDirKey[outcome.dirKey] != nil else { return }

        if outcome.baselineCaptured {
            baselineReadyDirKeys.insert(outcome.dirKey)
            initialBaselineCutoffByDirKey.removeValue(forKey: outcome.dirKey)
        } else if !outcome.listingSucceeded {
            // 首次基线采集失败（例如尚未授予 TCC 权限）后清空初始 cutoff，确保恢复时不会误报既有文件
            initialBaselineCutoffByDirKey.removeValue(forKey: outcome.dirKey)
        }

        updatePollLoopForWatcherHealth()

        if let nextCheckDate = outcome.nextStabilityCheckDate {
            scheduleNextStabilityCheck(for: nextCheckDate)
        }
    }

    private func scheduleNextStabilityCheck(for checkDate: Date) {
        guard isEnabled else { return }

        if isEvaluatingStability {
            if let existing = pendingRescheduleAfterEvaluation {
                pendingRescheduleAfterEvaluation = min(existing, checkDate)
            } else {
                pendingRescheduleAfterEvaluation = checkDate
            }
            return
        }

        if stabilityTask != nil,
            let scheduled = scheduledStabilityCheckDate,
            scheduled <= checkDate.addingTimeInterval(0.002)
        {
            return
        }

        stabilityTask?.cancel()
        stabilityTask = nil
        scheduledStabilityCheckDate = checkDate

        let waitSeconds = max(0, checkDate.timeIntervalSinceNow)
        let expectedGeneration = generation

        stabilityTask = Task { @MainActor [weak self] in
            if waitSeconds > 0 {
                try? await Task.sleep(for: .seconds(waitSeconds))
            }
            guard !Task.isCancelled, let self else { return }
            await self.evaluatePendingCandidates(expectedGeneration: expectedGeneration)
        }
    }

    private func evaluatePendingCandidates(expectedGeneration: UInt64) async {
        stabilityTask = nil
        scheduledStabilityCheckDate = nil
        guard isEnabled, expectedGeneration == generation else { return }
        guard !isEvaluatingStability else { return }

        isEvaluatingStability = true
        pendingRescheduleAfterEvaluation = nil
        var evaluationCompletedNormally = false
        defer {
            if !evaluationCompletedNormally {
                isEvaluatingStability = false
                pendingRescheduleAfterEvaluation = nil
            }
        }

        let activeDirKeys = Set(directoryURLByDirKey.keys)
        let delay = stabilityDelay
        let maxChecks = maxStabilityChecks
        let testingDelay = backgroundWorkDelayNanosForTesting
        let threadObserver = onBackgroundWorkThreadCheckForTesting

        let result = await scanner.evaluatePendingCandidates(
            generation: expectedGeneration,
            activeDirKeys: activeDirKeys,
            stabilityDelay: delay,
            maxStabilityChecks: maxChecks,
            testingDelayNanos: testingDelay,
            threadCheckObserver: threadObserver
        )

        let deferredDate = pendingRescheduleAfterEvaluation
        pendingRescheduleAfterEvaluation = nil
        isEvaluatingStability = false
        evaluationCompletedNormally = true

        guard !Task.isCancelled, isEnabled, result.generation == generation else { return }

        if !result.urls.isEmpty {
            onNewEntriesReady?(result.entries)
            onNewURLsDetected?(result.urls)
        }

        if let nextCheckDate = [result.nextStabilityCheckDate, deferredDate].compactMap({ $0 }).min() {
            scheduleNextStabilityCheck(for: nextCheckDate)
        }
    }

    private func spawnCoordinatorTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            await operation()
            self?.coordinatorTasks.removeValue(forKey: taskID)
        }
        coordinatorTasks[taskID] = task
    }

    private nonisolated static func canonicalDirectoryKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

// MARK: - 后台扫描 Actor 与值类型

private struct AutoStashFileIdentity: Equatable, Sendable {
    let device: Int64
    let inode: UInt64
}

private struct AutoStashStabilitySnapshot: Equatable, Sendable {
    let isDirectory: Bool
    let fileSize: Int64?
    let modificationTimestamp: TimeInterval?
}

private struct AutoStashPendingCandidate: Sendable {
    let dirKey: String
    let itemKey: String
    let url: URL
    var snapshot: AutoStashStabilitySnapshot
    var checkAfter: Date
    var attempts: Int
}

private struct AutoStashListedItem: Sendable {
    let itemKey: String
    let name: String
    let url: URL
    let isIgnored: Bool
    let baselineTimestamp: Date?
}

private struct AutoStashScanRequest: Sendable {
    let generation: UInt64
    let dirKey: String
    let dirURL: URL
    let stabilityDelay: TimeInterval
    let baselineCutoff: Date?
    let testingDelayNanos: UInt64
    let threadCheckObserver: (@Sendable (Bool) -> Void)?
}

private struct AutoStashScanOutcome: Sendable {
    let generation: UInt64
    let dirKey: String
    let listingSucceeded: Bool
    let baselineCaptured: Bool
    let nextStabilityCheckDate: Date?
}

private struct AutoStashStabilityResult: Sendable {
    let generation: UInt64
    let entries: [FileEntry]
    let urls: [URL]
    let nextStabilityCheckDate: Date?
}

private struct AutoStashDiskScanPayload: Sendable {
    let items: [AutoStashListedItem]
    let recreatedEmittedKeys: Set<String>
    let newCandidates: [AutoStashPendingCandidate]
}

private struct AutoStashReadyItem: Sendable {
    let dirKey: String
    let itemKey: String
    let identity: AutoStashFileIdentity?
    let url: URL
    let entry: FileEntry
}

private struct AutoStashStabilityWorkOutcome: Sendable {
    let removedKeys: Set<String>
    let updatedCandidates: [String: AutoStashPendingCandidate]
    let readyItems: [AutoStashReadyItem]
}

private actor AutoStashScanActor {

    private var currentGeneration: UInt64 = 0
    private var knownPathsByDirectory: [String: Set<String>] = [:]
    private var emittedPaths: Set<String> = []
    private var emittedIdentityByItemKey: [String: AutoStashFileIdentity] = [:]
    private var pendingCandidates: [String: AutoStashPendingCandidate] = [:]
    private var inFlightGenerationByDirKey: [String: UInt64] = [:]
    private var pendingRequestsByDirKey: [String: AutoStashScanRequest] = [:]
    private var evaluatingPendingGeneration: UInt64?

    func reset(generation: UInt64) {
        guard generation >= currentGeneration else { return }
        resetState(forGeneration: generation)
    }

    func teardownDirectories(_ dirKeys: Set<String>, generation: UInt64) {
        guard generation >= currentGeneration else { return }
        if generation > currentGeneration {
            resetState(forGeneration: generation)
            return
        }
        for dirKey in dirKeys {
            if let known = knownPathsByDirectory.removeValue(forKey: dirKey) {
                emittedPaths.subtract(known)
                for key in known {
                    emittedIdentityByItemKey.removeValue(forKey: key)
                }
            }
            pendingCandidates = pendingCandidates.filter { $0.value.dirKey != dirKey }
            pendingRequestsByDirKey.removeValue(forKey: dirKey)
        }
    }

    func runCoalescedScan(_ initialRequest: AutoStashScanRequest) async -> AutoStashScanOutcome? {
        guard initialRequest.generation >= currentGeneration else { return nil }
        if initialRequest.generation > currentGeneration {
            resetState(forGeneration: initialRequest.generation)
        }

        let dirKey = initialRequest.dirKey
        let scanGeneration = initialRequest.generation
        if inFlightGenerationByDirKey[dirKey] == scanGeneration {
            pendingRequestsByDirKey[dirKey] = initialRequest
            return nil
        }

        inFlightGenerationByDirKey[dirKey] = scanGeneration
        defer {
            if inFlightGenerationByDirKey[dirKey] == scanGeneration {
                inFlightGenerationByDirKey.removeValue(forKey: dirKey)
            }
        }

        var request = initialRequest
        var lastOutcome = AutoStashScanOutcome(
            generation: request.generation,
            dirKey: dirKey,
            listingSucceeded: false,
            baselineCaptured: knownPathsByDirectory[dirKey] != nil,
            nextStabilityCheckDate: earliestStabilityCheckDate()
        )

        while true {
            guard request.generation == currentGeneration else { return nil }

            let hasBaseline = knownPathsByDirectory[dirKey] != nil
            let knownSet = knownPathsByDirectory[dirKey] ?? []
            let emittedSet = emittedPaths
            let emittedIdentities = emittedIdentityByItemKey
            let existingPendingKeys = Set(
                pendingCandidates
                    .filter { $0.value.dirKey == dirKey }
                    .map(\.key)
            )
            let capturedRequest = request

            let payload: AutoStashDiskScanPayload? = await Task.detached(priority: .utility) {
                if capturedRequest.testingDelayNanos > 0 {
                    try? await Task.sleep(nanoseconds: capturedRequest.testingDelayNanos)
                }
                return Self.performDiskScan(
                    request: capturedRequest,
                    hasBaseline: hasBaseline,
                    knownSet: knownSet,
                    emittedSet: emittedSet,
                    emittedIdentities: emittedIdentities,
                    existingPendingKeys: existingPendingKeys
                )
            }.value

            guard request.generation == currentGeneration else { return nil }

            if let payload {
                applyDiskScanPayload(
                    payload,
                    dirKey: dirKey,
                    hadBaseline: hasBaseline,
                    baselineCutoff: request.baselineCutoff
                )
                lastOutcome = AutoStashScanOutcome(
                    generation: request.generation,
                    dirKey: dirKey,
                    listingSucceeded: true,
                    baselineCaptured: knownPathsByDirectory[dirKey] != nil,
                    nextStabilityCheckDate: earliestStabilityCheckDate()
                )
            } else {
                lastOutcome = AutoStashScanOutcome(
                    generation: request.generation,
                    dirKey: dirKey,
                    listingSucceeded: false,
                    baselineCaptured: knownPathsByDirectory[dirKey] != nil,
                    nextStabilityCheckDate: earliestStabilityCheckDate()
                )
            }

            if let coalesced = pendingRequestsByDirKey.removeValue(forKey: dirKey),
                coalesced.generation == currentGeneration
            {
                request = coalesced
                continue
            }
            break
        }

        return lastOutcome
    }

    func evaluatePendingCandidates(
        generation: UInt64,
        activeDirKeys: Set<String>,
        stabilityDelay: TimeInterval,
        maxStabilityChecks: Int,
        testingDelayNanos: UInt64,
        threadCheckObserver: (@Sendable (Bool) -> Void)?
    ) async -> AutoStashStabilityResult {
        guard generation == currentGeneration, evaluatingPendingGeneration != generation else {
            return AutoStashStabilityResult(
                generation: generation,
                entries: [],
                urls: [],
                nextStabilityCheckDate: nil
            )
        }
        evaluatingPendingGeneration = generation
        defer {
            if evaluatingPendingGeneration == generation {
                evaluatingPendingGeneration = nil
            }
        }

        let now = Date()
        let dueCandidates: [AutoStashPendingCandidate] = pendingCandidates.values.filter {
            $0.checkAfter <= now.addingTimeInterval(0.005)
        }
        guard !dueCandidates.isEmpty else {
            return AutoStashStabilityResult(
                generation: generation,
                entries: [],
                urls: [],
                nextStabilityCheckDate: earliestStabilityCheckDate()
            )
        }

        let knownSnapshot = knownPathsByDirectory
        let emittedSnapshot = emittedPaths

        let workOutcome: AutoStashStabilityWorkOutcome = await Task.detached(priority: .utility) {
            if testingDelayNanos > 0 {
                try? await Task.sleep(nanoseconds: testingDelayNanos)
            }
            return Self.performStabilityEvaluation(
                dueCandidates: dueCandidates,
                activeDirKeys: activeDirKeys,
                knownByDirectory: knownSnapshot,
                emittedPaths: emittedSnapshot,
                now: now,
                stabilityDelay: stabilityDelay,
                maxStabilityChecks: maxStabilityChecks,
                threadCheckObserver: threadCheckObserver
            )
        }.value

        guard generation == currentGeneration else {
            return AutoStashStabilityResult(
                generation: generation,
                entries: [],
                urls: [],
                nextStabilityCheckDate: nil
            )
        }

        for key in workOutcome.removedKeys {
            pendingCandidates.removeValue(forKey: key)
        }
        for (key, updated) in workOutcome.updatedCandidates {
            if pendingCandidates[key] != nil {
                pendingCandidates[key] = updated
            }
        }
        var committedEntries: [FileEntry] = []
        var committedURLs: [URL] = []
        for ready in workOutcome.readyItems {
            guard pendingCandidates.removeValue(forKey: ready.itemKey) != nil else { continue }
            guard !emittedPaths.contains(ready.itemKey) else { continue }
            knownPathsByDirectory[ready.dirKey, default: []].insert(ready.itemKey)
            emittedPaths.insert(ready.itemKey)
            if let identity = ready.identity {
                emittedIdentityByItemKey[ready.itemKey] = identity
            }
            committedEntries.append(ready.entry)
            committedURLs.append(ready.url)
        }

        return AutoStashStabilityResult(
            generation: generation,
            entries: committedEntries,
            urls: committedURLs,
            nextStabilityCheckDate: earliestStabilityCheckDate()
        )
    }

    // MARK: - 同步状态变更

    private func resetState(forGeneration generation: UInt64) {
        currentGeneration = generation
        knownPathsByDirectory.removeAll()
        emittedPaths.removeAll()
        emittedIdentityByItemKey.removeAll()
        pendingCandidates.removeAll()
        inFlightGenerationByDirKey.removeAll()
        pendingRequestsByDirKey.removeAll()
        evaluatingPendingGeneration = nil
    }

    private func earliestStabilityCheckDate() -> Date? {
        pendingCandidates.values.map(\.checkAfter).min()
    }

    private func applyDiskScanPayload(
        _ payload: AutoStashDiskScanPayload,
        dirKey: String,
        hadBaseline: Bool,
        baselineCutoff: Date?
    ) {
        if !hadBaseline {
            var baselineKeys: Set<String> = []
            for item in payload.items where !item.isIgnored {
                if let cutoff = baselineCutoff, let ts = item.baselineTimestamp, ts > cutoff {
                    continue
                }
                baselineKeys.insert(item.itemKey)
            }
            knownPathsByDirectory[dirKey] = baselineKeys

            for candidate in payload.newCandidates where !baselineKeys.contains(candidate.itemKey) {
                if pendingCandidates[candidate.itemKey] == nil {
                    pendingCandidates[candidate.itemKey] = candidate
                }
            }
            return
        }

        let allCurrentKeys = Set(payload.items.map(\.itemKey))

        // 清理已从目录中删除、移走或同路径被删除后重建的历史记录
        if var known = knownPathsByDirectory[dirKey] {
            var removed = known.subtracting(allCurrentKeys)
            if !payload.recreatedEmittedKeys.isEmpty {
                removed.formUnion(payload.recreatedEmittedKeys)
            }
            if !removed.isEmpty {
                known.subtract(removed)
                knownPathsByDirectory[dirKey] = known
                emittedPaths.subtract(removed)
                for key in removed {
                    emittedIdentityByItemKey.removeValue(forKey: key)
                }
            }
        }

        // 清理已消失或变成被忽略状态的待检候选项（复用预取的 isIgnored 结果，避免二次 stat）
        let validCandidateKeys = Set(
            payload.items
                .filter { !$0.isIgnored }
                .map(\.itemKey)
        )
        for (itemKey, candidate) in pendingCandidates where candidate.dirKey == dirKey {
            if !validCandidateKeys.contains(itemKey) {
                pendingCandidates.removeValue(forKey: itemKey)
            }
        }

        let latestKnown = knownPathsByDirectory[dirKey] ?? []
        for candidate in payload.newCandidates {
            guard !latestKnown.contains(candidate.itemKey) else { continue }
            guard !emittedPaths.contains(candidate.itemKey) else { continue }
            guard pendingCandidates[candidate.itemKey] == nil else { continue }
            pendingCandidates[candidate.itemKey] = candidate
        }
    }

    // MARK: - 后台磁盘操作（非主线程）

    private nonisolated static func performDiskScan(
        request: AutoStashScanRequest,
        hasBaseline: Bool,
        knownSet: Set<String>,
        emittedSet: Set<String>,
        emittedIdentities: [String: AutoStashFileIdentity],
        existingPendingKeys: Set<String>
    ) -> AutoStashDiskScanPayload? {
        request.threadCheckObserver?(Thread.isMainThread)

        let includeBaselineTimestamps = !hasBaseline && request.baselineCutoff != nil
        guard
            let items = listDirectItems(
                in: request.dirURL,
                dirKey: request.dirKey,
                includeBaselineTimestamps: includeBaselineTimestamps
            )
        else {
            return nil
        }

        let presentFileNames = Set(items.map(\.name))

        var recreatedEmittedKeys: Set<String> = []
        if hasBaseline && !emittedIdentities.isEmpty {
            for item in items {
                guard let previousIdentity = emittedIdentities[item.itemKey] else { continue }
                if let currentIdentity = captureFileIdentity(for: item.url), currentIdentity != previousIdentity {
                    recreatedEmittedKeys.insert(item.itemKey)
                }
            }
        }

        let effectiveKnownSet: Set<String>
        if !hasBaseline {
            var baselineKeys: Set<String> = []
            for item in items where !item.isIgnored {
                if let cutoff = request.baselineCutoff, let ts = item.baselineTimestamp, ts > cutoff {
                    continue
                }
                baselineKeys.insert(item.itemKey)
            }
            effectiveKnownSet = baselineKeys
        } else if recreatedEmittedKeys.isEmpty {
            effectiveKnownSet = knownSet
        } else {
            effectiveKnownSet = knownSet.subtracting(recreatedEmittedKeys)
        }

        let effectiveEmittedSet = recreatedEmittedKeys.isEmpty ? emittedSet : emittedSet.subtracting(recreatedEmittedKeys)

        let now = Date()
        var newCandidates: [AutoStashPendingCandidate] = []

        for item in items {
            // 先跳过已知项、已发射项和待检项，避免无谓的伴生文件检查与快照采集
            guard !effectiveKnownSet.contains(item.itemKey) else { continue }
            guard !effectiveEmittedSet.contains(item.itemKey) else { continue }
            guard !existingPendingKeys.contains(item.itemKey) else { continue }
            guard !item.isIgnored else { continue }
            guard !hasActiveCompanionTempFile(fileName: item.name, in: presentFileNames) else { continue }
            guard let snapshot = captureStabilitySnapshot(for: item.url) else { continue }

            newCandidates.append(
                AutoStashPendingCandidate(
                    dirKey: request.dirKey,
                    itemKey: item.itemKey,
                    url: item.url,
                    snapshot: snapshot,
                    checkAfter: now.addingTimeInterval(request.stabilityDelay),
                    attempts: 0
                )
            )
        }

        return AutoStashDiskScanPayload(
            items: items,
            recreatedEmittedKeys: recreatedEmittedKeys,
            newCandidates: newCandidates
        )
    }

    private nonisolated static func performStabilityEvaluation(
        dueCandidates: [AutoStashPendingCandidate],
        activeDirKeys: Set<String>,
        knownByDirectory: [String: Set<String>],
        emittedPaths: Set<String>,
        now: Date,
        stabilityDelay: TimeInterval,
        maxStabilityChecks: Int,
        threadCheckObserver: (@Sendable (Bool) -> Void)?
    ) -> AutoStashStabilityWorkOutcome {
        threadCheckObserver?(Thread.isMainThread)

        var removedKeys: Set<String> = []
        var updatedCandidates: [String: AutoStashPendingCandidate] = [:]
        var readyRaw: [(dirKey: String, itemKey: String, identity: AutoStashFileIdentity?, url: URL)] = []

        for var candidate in dueCandidates {
            let itemKey = candidate.itemKey

            // 若目录已停止监听，或文件已被删除/变成临时或隐藏文件，直接丢弃
            guard activeDirKeys.contains(candidate.dirKey),
                !AutoStashService.shouldIgnore(candidate.url),
                let currentSnapshot = captureStabilitySnapshot(for: candidate.url)
            else {
                removedKeys.insert(itemKey)
                continue
            }

            // Firefox / aria2 等下载器会同时创建目标占位文件与 `.part` / `.aria2` 伴生文件
            if hasActiveCompanionTempFileOnDisk(for: candidate.url) {
                candidate.snapshot = currentSnapshot
                candidate.checkAfter = now.addingTimeInterval(max(stabilityDelay, 0.02))
                updatedCandidates[itemKey] = candidate
                continue
            }

            let isStable = (currentSnapshot == candidate.snapshot) || (candidate.attempts >= maxStabilityChecks)
            if isStable {
                let alreadyKnown = knownByDirectory[candidate.dirKey]?.contains(itemKey) ?? false
                if !alreadyKnown && !emittedPaths.contains(itemKey) {
                    let freshURL = URL(fileURLWithPath: candidate.url.path)
                    let identity = captureFileIdentity(for: freshURL)
                    readyRaw.append((dirKey: candidate.dirKey, itemKey: itemKey, identity: identity, url: freshURL))
                } else {
                    removedKeys.insert(itemKey)
                }
            } else {
                candidate.snapshot = currentSnapshot
                candidate.attempts += 1
                candidate.checkAfter = now.addingTimeInterval(max(stabilityDelay, 0.02))
                updatedCandidates[itemKey] = candidate
            }
        }

        readyRaw.sort { lhs, rhs in
            let cmp = lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }
        let readyItems = readyRaw.map {
            AutoStashReadyItem(
                dirKey: $0.dirKey,
                itemKey: $0.itemKey,
                identity: $0.identity,
                url: $0.url,
                entry: FileService.makeEntry(for: $0.url)
            )
        }

        return AutoStashStabilityWorkOutcome(
            removedKeys: removedKeys,
            updatedCandidates: updatedCandidates,
            readyItems: readyItems
        )
    }

    private nonisolated static func listDirectItems(
        in dirURL: URL,
        dirKey: String,
        includeBaselineTimestamps: Bool
    ) -> [AutoStashListedItem]? {
        var keys: [URLResourceKey] = [.isHiddenKey]
        if includeBaselineTimestamps {
            keys.append(contentsOf: [
                .addedToDirectoryDateKey,
                .contentModificationDateKey,
                .creationDateKey,
            ])
        }

        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
        else {
            return nil
        }

        let keySet = Set(keys)
        return urls.map { itemURL in
            // 复用 contentsOfDirectory 预取的 URLResourceValues，避免逐项重新 stat
            let values = try? itemURL.resourceValues(forKeys: keySet)
            let isHidden = values?.isHidden ?? false
            let standardized = itemURL.standardizedFileURL
            let name = standardized.lastPathComponent
            let isIgnored = isHidden || AutoStashService.shouldIgnoreByName(name: name, pathExtension: standardized.pathExtension)
            let baselineTimestamp: Date?
            if includeBaselineTimestamps {
                baselineTimestamp = [
                    values?.addedToDirectoryDate,
                    values?.contentModificationDate,
                    values?.creationDate,
                ]
                .compactMap { $0 }
                .max()
            } else {
                baselineTimestamp = nil
            }
            return AutoStashListedItem(
                itemKey: "\(dirKey)/\(name)",
                name: name,
                url: standardized,
                isIgnored: isIgnored,
                baselineTimestamp: baselineTimestamp
            )
        }
    }

    /// 基于内存目录列表集合检查是否存在 `.part` / `.aria2` 伴生未完成下载控制文件（零额外 stat）。
    private nonisolated static func hasActiveCompanionTempFile(fileName: String, in presentFileNames: Set<String>) -> Bool {
        presentFileNames.contains(fileName + ".part") || presentFileNames.contains(fileName + ".aria2")
    }

    /// 稳定性复检阶段（仅针对单个待检候选项，运行在后台线程）检查伴生控制文件是否存在。
    private nonisolated static func hasActiveCompanionTempFileOnDisk(for url: URL) -> Bool {
        let fm = FileManager.default
        let basePath = url.path
        return fm.fileExists(atPath: basePath + ".part")
            || fm.fileExists(atPath: basePath + ".aria2")
    }

    private nonisolated static func captureFileIdentity(for url: URL) -> AutoStashFileIdentity? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return AutoStashFileIdentity(device: Int64(st.st_dev), inode: UInt64(st.st_ino))
    }

    private nonisolated static func captureStabilitySnapshot(for url: URL) -> AutoStashStabilitySnapshot? {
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

        return AutoStashStabilitySnapshot(
            isDirectory: isDirectory,
            fileSize: fileSize,
            modificationTimestamp: modTimestamp
        )
    }
}
