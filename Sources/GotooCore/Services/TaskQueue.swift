import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// 协作式暂停门控：供本地流式拷贝与批量远程子任务在块/文件边界安全暂停，取消时立即唤醒避免死锁。
public final class TransferPauseGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false

    public init() {}

    public func pause() {
        condition.lock()
        if !cancelled {
            paused = true
        }
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func cancel() {
        condition.lock()
        cancelled = true
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func reset() {
        condition.lock()
        paused = false
        cancelled = false
        condition.broadcast()
        condition.unlock()
    }

    /// 阻塞后台工作线程直至恢复或取消；若已取消返回 `false`。
    @discardableResult
    public func waitIfPaused() -> Bool {
        condition.lock()
        while paused && !cancelled {
            condition.wait()
        }
        let shouldContinue = !cancelled
        condition.unlock()
        return shouldContinue
    }
}

/// 后台任务队列（复制 / 移动 / 压缩 / 解压 / 远程下载与上传）。
/// 完整实现 FIFO 调度、并发限制（maxConcurrent）、暂停/继续、失败重试、滚动 EMA 速率与 ETA 及错误抽屉。
@MainActor
public final class TaskQueue {

    public static let shared = TaskQueue(journalURL: TransferJournalStore.defaultFileURL)

    public enum Kind: String, Sendable {
        case copy = "复制"
        case move = "移动"
        case compress = "压缩"
        case extract = "解压"
        case download = "下载"
        case upload = "上传"
    }

    public enum State: Sendable {
        case waiting
        case running
        case paused
        case finished
        case cancelled
        case failed(String)

        public var isActive: Bool {
            switch self {
            case .waiting, .running, .paused: return true
            default: return false
            }
        }
    }

    public struct TaskErrorEntry: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let itemName: String
        public let sourcePath: String?
        public let message: String
        public let timestamp: Date

        public init(
            id: UUID = UUID(),
            itemName: String,
            sourcePath: String? = nil,
            message: String,
            timestamp: Date = Date()
        ) {
            self.id = id
            self.itemName = itemName
            self.sourcePath = sourcePath
            self.message = message
            self.timestamp = timestamp
        }
    }

    public enum TransferDescriptor: Sendable {
        case localTransfer(
            items: [FileEntry],
            kind: Kind,
            destination: URL,
            conflictPolicy: ConflictPolicy,
            archiveFormat: ArchiveFormat,
            archiveName: String?,
            excludePatterns: [String]?,
            password: String?
        )
        case remoteSync(work: @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) -> OpResult)
        case remoteAsync(work: @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)
        case custom(work: @Sendable () -> OpResult)
    }

    /// 传输速率与 ETA 统计器：在任务实际开始时初始化，扣除暂停耗时，采用滚动 EMA 平滑吞吐量。
    public final class TransferAccumulator: @unchecked Sendable {
        public let lock = NSLock()
        public private(set) var startedAt: Date
        public private(set) var copied: Int64 = 0
        public private(set) var lastEmit = Date(timeIntervalSince1970: 0)
        private var lastSampleAt: Date
        private var lastSampleBytes: Int64 = 0
        private var emaBytesPerSecond: Double = 0
        private var pauseStartedAt: Date?
        private var accumulatedPausedDuration: TimeInterval = 0
        private let emaAlpha: Double = 0.25

        public init(startedAt: Date = Date()) {
            self.startedAt = startedAt
            self.lastSampleAt = startedAt
        }

        public func beginPause(at now: Date = Date()) {
            lock.withLock {
                if pauseStartedAt == nil {
                    pauseStartedAt = now
                }
            }
        }

        public func endPause(at now: Date = Date()) {
            lock.withLock {
                if let start = pauseStartedAt {
                    accumulatedPausedDuration += max(0, now.timeIntervalSince(start))
                    pauseStartedAt = nil
                    lastSampleAt = now
                }
            }
        }

        public func activeElapsed(at now: Date = Date()) -> TimeInterval {
            lock.withLock {
                activeElapsedLocked(at: now)
            }
        }

        public func recordProgress(
            bytesCompleted: Int64,
            totalBytes: Int64,
            now: Date = Date(),
            throttleInterval: TimeInterval = 0.08,
            forceEmit: Bool = false
        ) -> (shouldEmit: Bool, speed: Double, etaSeconds: TimeInterval?) {
            lock.withLock {
                copied = max(0, bytesCompleted)
                let speed = updateSpeedLocked(bytesCompleted: copied, now: now)
                let eta = computeETALocked(bytesCompleted: copied, totalBytes: totalBytes, speed: speed)
                let shouldEmit = forceEmit || now.timeIntervalSince(lastEmit) >= throttleInterval
                if shouldEmit {
                    lastEmit = now
                }
                return (shouldEmit, speed, eta)
            }
        }

        public func recordDelta(
            _ delta: Int64,
            totalBytes: Int64,
            now: Date = Date(),
            throttleInterval: TimeInterval = 0.06
        ) -> (bytesCompleted: Int64, shouldEmit: Bool, speed: Double, etaSeconds: TimeInterval?) {
            lock.withLock {
                copied += max(0, delta)
                let speed = updateSpeedLocked(bytesCompleted: copied, now: now)
                let eta = computeETALocked(bytesCompleted: copied, totalBytes: totalBytes, speed: speed)
                if now.timeIntervalSince(lastEmit) >= throttleInterval {
                    lastEmit = now
                    return (copied, true, speed, eta)
                }
                return (copied, false, speed, eta)
            }
        }

        public func snapshot(totalBytes: Int64, now: Date = Date()) -> (bytesCompleted: Int64, speed: Double, etaSeconds: TimeInterval?) {
            lock.withLock {
                let speed = updateSpeedLocked(bytesCompleted: copied, now: now)
                let eta = computeETALocked(bytesCompleted: copied, totalBytes: totalBytes, speed: speed)
                return (copied, speed, eta)
            }
        }

        private func activeElapsedLocked(at now: Date) -> TimeInterval {
            let currentPause = pauseStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
            return max(0, now.timeIntervalSince(startedAt) - accumulatedPausedDuration - currentPause)
        }

        private func updateSpeedLocked(bytesCompleted: Int64, now: Date) -> Double {
            let dt = now.timeIntervalSince(lastSampleAt)
            let deltaBytes = bytesCompleted - lastSampleBytes
            if pauseStartedAt == nil && dt >= 0.05 && deltaBytes > 0 {
                let instant = Double(deltaBytes) / dt
                emaBytesPerSecond = emaBytesPerSecond <= 0 ? instant : (emaAlpha * instant + (1 - emaAlpha) * emaBytesPerSecond)
                lastSampleAt = now
                lastSampleBytes = bytesCompleted
            }
            if emaBytesPerSecond > 0 {
                return emaBytesPerSecond
            }
            let elapsed = activeElapsedLocked(at: now)
            return (elapsed >= 0.05 && bytesCompleted > 0) ? Double(bytesCompleted) / elapsed : 0
        }

        private func computeETALocked(bytesCompleted: Int64, totalBytes: Int64, speed: Double) -> TimeInterval? {
            guard totalBytes > 0, bytesCompleted < totalBytes, speed > 1.0 else {
                return nil
            }
            return Double(totalBytes - bytesCompleted) / speed
        }

        public static func formatETA(_ seconds: TimeInterval?) -> String {
            guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
            if seconds < 1 {
                return "<1 秒"
            }
            let total = Int(ceil(seconds))
            if total < 60 {
                return "\(total) 秒"
            }
            let hours = total / 3600
            let mins = (total % 3600) / 60
            let secs = total % 60
            if hours > 0 {
                return "\(hours) 小时 \(mins) 分"
            }
            return secs > 0 ? "\(mins) 分 \(secs) 秒" : "\(mins) 分"
        }
    }

    public final class TaskItem: Identifiable, @unchecked Sendable {
        public let id: UUID
        public let kind: Kind
        public let title: String
        public let destination: URL
        public let sourceDirectories: [URL]
        public let isRemoteTransfer: Bool
        public let isSilentAutoSaveBack: Bool
        public let isSessionOnly: Bool
        public var state: State = .waiting
        public var progress: Double = 0
        public var detailText: String = "等待队列"
        public var bytesCompleted: Int64 = 0
        public var bytesTotal: Int64 = 0
        public var bytesPerSecond: Double = 0
        public var etaSeconds: TimeInterval?
        public var activeDurationSeconds: TimeInterval?
        public var startedAt: Date?
        public var finishedAt: Date?
        public var retryCount: Int = 0
        public var isPendingAutoRetry: Bool = false
        public var persistedSpec: PersistedTransferSpec?
        public var errorEntries: [TaskErrorEntry] = []
        public let pauseGate = TransferPauseGate()

        public enum SubprocessPauseMode: Sendable {
            case signal
            case cancelAndResume
        }

        private let lock = NSLock()
        private var _isCancelled: Bool = false
        private var _isPaused: Bool = false
        private var _activeProcess: Process?
        private var _subprocessPauseMode: SubprocessPauseMode = .signal
        private var _cancelHook: (() -> Void)?
        private var _pauseHook: (() -> Void)?
        private var _resumeHook: (() -> Void)?
        private var _completedPairs: [(from: URL, to: URL)] = []
        private var _failedSourceURLs: [URL] = []
        private var _stagedErrorEntries: [TaskErrorEntry] = []
        private var _skippedItemCount: Int = 0
        private var _transferDescriptor: TransferDescriptor?
        private var _accumulator: TransferAccumulator?
        fileprivate var hasRunningSlot: Bool = false
        fileprivate var workClosure: (@Sendable (TaskItem) -> OpResult)?
        fileprivate var asyncWorkClosure: (@Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)?

        public var isCancelled: Bool {
            get { lock.withLock { _isCancelled } }
            set { lock.withLock { _isCancelled = newValue } }
        }

        public var isPaused: Bool {
            get { lock.withLock { _isPaused } }
            set { lock.withLock { _isPaused = newValue } }
        }

        public var activeProcess: Process? {
            get { lock.withLock { _activeProcess } }
            set { lock.withLock { _activeProcess = newValue } }
        }

        public var subprocessPauseMode: SubprocessPauseMode {
            get { lock.withLock { _subprocessPauseMode } }
            set { lock.withLock { _subprocessPauseMode = newValue } }
        }

        public var cancelHook: (() -> Void)? {
            get { lock.withLock { _cancelHook } }
            set { lock.withLock { _cancelHook = newValue } }
        }

        public var pauseHook: (() -> Void)? {
            get { lock.withLock { _pauseHook } }
            set { lock.withLock { _pauseHook = newValue } }
        }

        public var resumeHook: (() -> Void)? {
            get { lock.withLock { _resumeHook } }
            set { lock.withLock { _resumeHook = newValue } }
        }

        public var completedPairs: [(from: URL, to: URL)] {
            get { lock.withLock { _completedPairs } }
            set { lock.withLock { _completedPairs = newValue } }
        }

        public var skippedItemCount: Int {
            get { lock.withLock { _skippedItemCount } }
            set { lock.withLock { _skippedItemCount = max(0, newValue) } }
        }

        public func incrementSkippedCount(by delta: Int = 1) {
            guard delta > 0 else { return }
            lock.withLock {
                _skippedItemCount += delta
            }
        }

        public var failedSourceURLs: [URL] {
            get { lock.withLock { _failedSourceURLs } }
            set { lock.withLock { _failedSourceURLs = newValue } }
        }

        public var stagedErrorEntries: [TaskErrorEntry] {
            get { lock.withLock { _stagedErrorEntries } }
            set { lock.withLock { _stagedErrorEntries = newValue } }
        }

        public var transferDescriptor: TransferDescriptor? {
            get { lock.withLock { _transferDescriptor } }
            set { lock.withLock { _transferDescriptor = newValue } }
        }

        public var accumulator: TransferAccumulator? {
            get { lock.withLock { _accumulator } }
            set { lock.withLock { _accumulator = newValue } }
        }

        public var canRetry: Bool {
            guard transferDescriptor != nil else { return false }
            switch state {
            case .failed, .cancelled:
                return true
            default:
                return false
            }
        }

        public init(
            id: UUID = UUID(),
            kind: Kind,
            title: String,
            destination: URL,
            sourceDirectories: [URL] = [],
            isRemoteTransfer: Bool = false,
            isSilentAutoSaveBack: Bool = false,
            isSessionOnly: Bool = false
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.destination = destination
            self.sourceDirectories = sourceDirectories
            self.isRemoteTransfer = isRemoteTransfer
            self.isSilentAutoSaveBack = isSilentAutoSaveBack
            self.isSessionOnly = isSessionOnly
        }

        /// 将 `URLSessionTask` 的暂停、继续与取消生命周期安全绑定到当前任务项。
        public func bindURLSessionTask(_ sessionTask: URLSessionTask) {
            let previousCancel = cancelHook
            cancelHook = {
                sessionTask.cancel()
                previousCancel?()
            }
            let previousPause = pauseHook
            pauseHook = {
                sessionTask.suspend()
                previousPause?()
            }
            let previousResume = resumeHook
            resumeHook = {
                sessionTask.resume()
                previousResume?()
            }
            if isCancelled {
                sessionTask.cancel()
            } else if isPaused {
                sessionTask.suspend()
            }
        }

        /// 将外部子进程（如 sftp / curl / zip）绑定到当前任务项，自动同步已取消或已暂停状态。
        public func bindSubprocess(_ process: Process, pauseMode: SubprocessPauseMode = .signal) {
            activeProcess = process
            subprocessPauseMode = pauseMode
            if isCancelled {
                if process.isRunning {
                    process.terminate()
                }
            } else if isPaused && process.isRunning && process.processIdentifier > 0 {
                switch pauseMode {
                case .signal:
                    _ = kill(process.processIdentifier, SIGSTOP)
                case .cancelAndResume:
                    process.terminate()
                }
            }
        }

        public func releaseRetainedPayloads() {
            workClosure = nil
            asyncWorkClosure = nil
            errorEntries = []
            lock.withLock {
                _transferDescriptor = nil
                _activeProcess = nil
                _cancelHook = nil
                _pauseHook = nil
                _resumeHook = nil
                _completedPairs = []
                _failedSourceURLs = []
                _stagedErrorEntries = []
                _accumulator = nil
            }
        }

        public var etaText: String {
            switch state {
            case .paused:
                return "已暂停"
            case .running:
                if let etaSeconds {
                    return TransferAccumulator.formatETA(etaSeconds)
                }
                return bytesTotal > 0 ? "计算中…" : "—"
            default:
                return "—"
            }
        }

        public var transferSummary: String {
            guard bytesTotal > 0 else { return detailText }
            let doneStr = FileSizeFormatter.formatSystem(bytesCompleted)
            let totalStr = FileSizeFormatter.formatSystem(bytesTotal)
            if bytesPerSecond > 1024 {
                let speedStr = FileSizeFormatter.formatSystem(Int64(bytesPerSecond))
                if let etaSeconds {
                    let eta = TransferAccumulator.formatETA(etaSeconds)
                    return "\(doneStr) / \(totalStr) · \(speedStr)/s · 剩余 \(eta)"
                }
                return "\(doneStr) / \(totalStr) · \(speedStr)/s"
            }
            return "\(doneStr) / \(totalStr)"
        }

        public var stateText: String {
            switch state {
            case .waiting: return "等待中"
            case .running:
                return bytesTotal > 0 ? transferSummary : detailText
            case .paused:
                return bytesTotal > 0 ? "已暂停 · \(transferSummary)" : "已暂停"
            case .finished: return "已完成"
            case .cancelled: return "已取消"
            case .failed(let message): return "失败：\(message)"
            }
        }

        public var durationText: String {
            if let activeDurationSeconds {
                return String(format: "%.1f 秒", activeDurationSeconds)
            }
            if let acc = accumulator {
                return String(format: "%.1f 秒", acc.activeElapsed())
            }
            guard let startedAt else { return "—" }
            let end = finishedAt ?? Date()
            return String(format: "%.1f 秒", max(0, end.timeIntervalSince(startedAt)))
        }

        public var formattedErrorLog: String {
            if !errorEntries.isEmpty {
                return errorEntries.map { entry in
                    if let path = entry.sourcePath, !path.isEmpty {
                        return "• [\(entry.itemName)] \(entry.message)\n  路径：\(path)"
                    }
                    return "• [\(entry.itemName)] \(entry.message)"
                }.joined(separator: "\n")
            }
            if case .failed(let message) = state {
                return "• [\(title)] \(message)"
            }
            return ""
        }
    }

    public private(set) var tasks: [TaskItem] = []
    public var notificationService: NotificationService = .shared
    public var maxConcurrent: Int = 2 {
        didSet { pump() }
    }

    public var uploadBandwidthLimitKBps: Int = 0 {
        didSet {
            let clamped = max(0, uploadBandwidthLimitKBps)
            if uploadBandwidthLimitKBps != clamped {
                uploadBandwidthLimitKBps = clamped
            }
            if self === Self.shared {
                Self.sharedBandwidthLimits.setUpload(clamped)
            }
        }
    }

    public var downloadBandwidthLimitKBps: Int = 0 {
        didSet {
            let clamped = max(0, downloadBandwidthLimitKBps)
            if downloadBandwidthLimitKBps != clamped {
                downloadBandwidthLimitKBps = clamped
            }
            if self === Self.shared {
                Self.sharedBandwidthLimits.setDownload(clamped)
            }
        }
    }

    public var autoRetryMaxAttempts: Int = 3 {
        didSet {
            let clamped = max(0, min(10, autoRetryMaxAttempts))
            if autoRetryMaxAttempts != clamped {
                autoRetryMaxAttempts = clamped
            }
        }
    }

    public var autoRetryBaseDelaySeconds: Double = 2.0 {
        didSet {
            let clamped = min(60.0, max(0.1, autoRetryBaseDelaySeconds.isFinite ? autoRetryBaseDelaySeconds : 2.0))
            if autoRetryBaseDelaySeconds != clamped {
                autoRetryBaseDelaySeconds = clamped
            }
        }
    }

    public let journalURL: URL?

    public var serverLookup: ((UUID) -> ServerConnectionConfig?)?
    public var cloudAccountLookup: ((UUID) -> CloudDriveAccount?)?
    public var passwordLookup: (@Sendable (String) -> String?)?
    public var cloudServiceLookup: (() -> CloudDriveService)?
    public var tailscaleStatusLookup: (() -> TailscaleStatusSnapshot)?

    nonisolated private static let sharedBandwidthLimits = LockedBandwidthLimits()

    nonisolated public static var currentUploadBandwidthLimitKBps: Int {
        sharedBandwidthLimits.uploadLimitKBps
    }

    nonisolated public static var currentDownloadBandwidthLimitKBps: Int {
        sharedBandwidthLimits.downloadLimitKBps
    }

    private var runningCount = 0
    private var changeListeners: [UUID: () -> Void] = [:]
    private var pendingRetryTasks: [UUID: Task<Void, Never>] = [:]
    public var onDestinationUpdated: ((URL) -> Void)?
    public var onTransferCompleted: ((Kind, [(from: URL, to: URL)]) -> Void)?
    public var onTaskFailed: ((TaskItem, String) -> Void)?
    public var onRemoteTransferFinished: ((TaskItem, Bool) -> Void)?

    public init(journalURL: URL? = nil) {
        self.journalURL = journalURL
    }

    public var hasPendingAutoRetryForTesting: Bool { !pendingRetryTasks.isEmpty }

    public func hasPendingAutoRetry(for taskID: UUID) -> Bool {
        pendingRetryTasks[taskID] != nil
    }

    @discardableResult
    public func addChangeListener(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        changeListeners[id] = listener
        return id
    }

    public func removeChangeListener(_ id: UUID) {
        changeListeners[id] = nil
    }

    private func emitChange() {
        for listener in changeListeners.values {
            listener()
        }
    }

    public var activeCount: Int {
        tasks.filter { $0.state.isActive }.count
    }

    public var pausedCount: Int {
        tasks.filter {
            if case .paused = $0.state { return true }
            return false
        }.count
    }

    public var failedCount: Int {
        tasks.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
    }

    public var retryableFailedCount: Int {
        tasks.filter {
            if case .failed = $0.state, $0.canRetry { return true }
            return false
        }.count
    }

    // MARK: - 入队

    @discardableResult
    public func enqueue(
        _ items: [FileEntry],
        kind: Kind,
        destination: URL,
        conflictPolicy: ConflictPolicy = .keepBoth,
        archiveFormat: ArchiveFormat = .zip,
        archiveName: String? = nil,
        excludePatterns: [String]? = nil,
        password: String? = nil
    ) -> TaskItem {
        let title = "\(kind.rawValue) \(items.count) 项 → \(destination.lastPathComponent)"
        let urls = items.map(\.url)
        var seenDirs = Set<String>()
        var sourceDirs: [URL] = []
        for u in urls where u.isFileURL {
            let parent = u.deletingLastPathComponent()
            let key = parent.standardizedFileURL.path
            if seenDirs.insert(key).inserted {
                sourceDirs.append(parent)
            }
        }
        let hasArchivePassword = !(password?.isEmpty ?? true)
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            sourceDirectories: sourceDirs,
            isSessionOnly: hasArchivePassword
        )
        task.transferDescriptor = .localTransfer(
            items: items,
            kind: kind,
            destination: destination,
            conflictPolicy: conflictPolicy,
            archiveFormat: archiveFormat,
            archiveName: archiveName,
            excludePatterns: excludePatterns,
            password: password
        )
        if !hasArchivePassword {
            task.persistedSpec = PersistedTransferSpec(
                id: task.id,
                kind: PersistedTransferKind(kind: kind),
                title: title,
                sourcePaths: items.map(\.url.path),
                destinationPath: destination.path,
                conflictPolicy: PersistedConflictPolicy(policy: conflictPolicy),
                archiveFormat: kind == .compress ? PersistedArchiveFormat(format: archiveFormat) : nil,
                archiveName: archiveName,
                excludePatterns: excludePatterns ?? [],
                state: .waiting
            )
        }
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)

        tasks.append(task)
        persistJournalAsync()
        emitChange()
        pump()
        return task
    }

    /// 将远程下载/上传任务加入统一并发任务队列，支持流式字节进度汇报、暂停/继续与重试。
    @discardableResult
    public func enqueueRemoteTransfer(
        kind: Kind,
        title: String,
        destination: URL,
        isSilentAutoSaveBack: Bool = false,
        persistedSpec: PersistedTransferSpec? = nil,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) -> OpResult
    ) -> TaskItem {
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            isRemoteTransfer: true,
            isSilentAutoSaveBack: isSilentAutoSaveBack,
            isSessionOnly: persistedSpec == nil || isSilentAutoSaveBack
        )
        if var spec = persistedSpec, !isSilentAutoSaveBack {
            spec.id = task.id
            spec.kind = PersistedTransferKind(kind: kind)
            spec.title = title
            spec.state = .waiting
            task.persistedSpec = spec
        }
        task.transferDescriptor = .remoteSync(work: work)
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)
        tasks.append(task)
        persistJournalAsync()
        emitChange()
        pump()
        return task
    }

    /// 将异步远程云盘传输任务加入统一并发队列（使用 Swift Task 挂起而不阻塞 GCD 工作线程）。
    @discardableResult
    public func enqueueAsyncRemoteTransfer(
        kind: Kind,
        title: String,
        destination: URL,
        isSilentAutoSaveBack: Bool = false,
        persistedSpec: PersistedTransferSpec? = nil,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult
    ) -> TaskItem {
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            isRemoteTransfer: true,
            isSilentAutoSaveBack: isSilentAutoSaveBack,
            isSessionOnly: persistedSpec == nil || isSilentAutoSaveBack
        )
        if var spec = persistedSpec, !isSilentAutoSaveBack {
            spec.id = task.id
            spec.kind = PersistedTransferKind(kind: kind)
            spec.title = title
            spec.state = .waiting
            task.persistedSpec = spec
        }
        task.transferDescriptor = .remoteAsync(work: work)
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)
        tasks.append(task)
        persistJournalAsync()
        emitChange()
        pump()
        return task
    }

    /// 供测试或自定义后台步骤直接入队。
    @discardableResult
    public func enqueueCustom(
        kind: Kind,
        title: String,
        destination: URL,
        work: @escaping @Sendable () -> OpResult
    ) -> TaskItem {
        let task = TaskItem(kind: kind, title: title, destination: destination, isSessionOnly: true)
        task.transferDescriptor = .custom(work: work)
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)
        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    private func prepareExecutionClosures(for task: TaskItem, overrideLocalURLs: [URL]?) {
        guard let descriptor = task.transferDescriptor else { return }
        switch descriptor {
        case .localTransfer(
            let items,
            let kind,
            let destination,
            let conflictPolicy,
            let archiveFormat,
            let archiveName,
            let excludePatterns,
            let password
        ):
            let urls = (overrideLocalURLs?.isEmpty == false) ? (overrideLocalURLs ?? items.map(\.url)) : items.map(\.url)
            task.asyncWorkClosure = nil
            task.workClosure = { taskItem in
                switch kind {
                case .copy:
                    return Self.runPerItemTransfer(urls: urls, destination: destination, isMove: false, conflictPolicy: conflictPolicy, task: taskItem)
                case .move:
                    return Self.runPerItemTransfer(urls: urls, destination: destination, isMove: true, conflictPolicy: conflictPolicy, task: taskItem)
                case .compress:
                    let missingItems = items.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
                    if !missingItems.isEmpty {
                        let names = missingItems.map(\.name).joined(separator: ", ")
                        let msg = String(
                            format: GotooL10n.text("taskQueue.error.missingSourceFile", defaultValue: "Source path no longer exists: %@"),
                            names
                        )
                        return .failure(FileOpError(message: msg))
                    }
                    let baseName = archiveName ?? (items.count == 1 ? items[0].name : "GotooArchive")
                    let ext = archiveFormat.fileExtension
                    let rawFileName = baseName.hasSuffix(".\(ext)") ? baseName : "\(baseName).\(ext)"
                    let archiveURL = FileService.uniqueTarget(destination, rawFileName)
                    let res = FileService.compress(
                        items,
                        to: archiveURL,
                        format: archiveFormat,
                        excludePatterns: excludePatterns,
                        password: password,
                        processHandler: { proc in
                            taskItem.activeProcess = proc
                            if taskItem.isCancelled {
                                proc.terminate()
                            } else if taskItem.isPaused && proc.isRunning && proc.processIdentifier > 0 {
                                _ = kill(proc.processIdentifier, SIGSTOP)
                            }
                        }
                    )
                    if case .success = res {
                        let sourceRef = items.first?.url ?? destination
                        taskItem.completedPairs = [(from: sourceRef, to: archiveURL)]
                    }
                    return res
                case .extract:
                    guard let first = items.first else { return .success(()) }
                    guard FileManager.default.fileExists(atPath: first.url.path) else {
                        let msg = String(
                            format: GotooL10n.text("taskQueue.error.missingSourceFile", defaultValue: "Source path no longer exists: %@"),
                            first.name
                        )
                        return .failure(FileOpError(message: msg))
                    }
                    let stem = Self.stripArchiveExtensions(first.name)
                    let targetDir = FileService.uniqueTarget(destination, stem)
                    let res = FileService.extract(
                        first,
                        to: targetDir,
                        password: password,
                        processHandler: { proc in
                            taskItem.activeProcess = proc
                            if taskItem.isCancelled {
                                proc.terminate()
                            } else if taskItem.isPaused && proc.isRunning && proc.processIdentifier > 0 {
                                _ = kill(proc.processIdentifier, SIGSTOP)
                            }
                        }
                    )
                    if case .success = res {
                        taskItem.completedPairs = [(from: first.url, to: targetDir)]
                    }
                    return res
                case .download, .upload:
                    return .success(())
                }
            }
        case .remoteSync(let work):
            task.asyncWorkClosure = nil
            task.workClosure = { [weak self] taskItem in
                let report = Self.makeProgressReporter(queue: self, task: taskItem)
                return work(taskItem, report)
            }
        case .remoteAsync(let work):
            task.workClosure = nil
            task.asyncWorkClosure = work
        case .custom(let work):
            task.asyncWorkClosure = nil
            task.workClosure = { _ in work() }
        }
    }

    private nonisolated static func makeProgressReporter(
        queue: TaskQueue?,
        task: TaskItem
    ) -> @Sendable (Double, Int64, Int64) -> Void {
        return { [weak queue, weak task] ratio, done, total in
            guard let task else { return }
            let accumulator = task.accumulator ?? TransferAccumulator()
            let sample = accumulator.recordProgress(
                bytesCompleted: done,
                totalBytes: total,
                forceEmit: ratio >= 1.0
            )
            guard sample.shouldEmit else { return }
            Task { @MainActor [weak queue, weak task] in
                guard let task, case .running = task.state else { return }
                task.progress = ratio
                task.bytesCompleted = done
                task.bytesTotal = total
                task.bytesPerSecond = sample.speed
                task.etaSeconds = sample.etaSeconds
                queue?.emitChange()
            }
        }
    }

    private nonisolated static func stripArchiveExtensions(_ name: String) -> String {
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz"] where lower.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        return (name as NSString).deletingPathExtension
    }

    private final class LockedSkipCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        func increment() {
            lock.withLock { value += 1 }
        }

        var count: Int {
            lock.withLock { value }
        }
    }

    internal nonisolated static func runPerItemTransfer(
        urls: [URL],
        destination: URL,
        isMove: Bool,
        conflictPolicy: ConflictPolicy,
        task: TaskItem?,
        skipRules: [TransferSkipRule]? = nil
    ) -> OpResult {
        guard !urls.isEmpty else { return .success(()) }
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            return .failure(FileOpError(message: "目标目录不存在：\(destination.path)"))
        }

        let activeSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules()
        let sameVolumeFlags = urls.map { url -> Bool in
            guard isMove && FileService.areOnSameVolume(url, destination) else { return false }
            if conflictPolicy == .merge {
                let candidate = destination.appendingPathComponent(url.lastPathComponent)
                if FileService.isRealDirectory(url) && FileService.isRealDirectory(candidate) {
                    return false
                }
            }
            if !activeSkipRules.isEmpty && FileService.isRealDirectory(url)
                && TransferSkipRuleEngine.directoryContainsSkippedItem(at: url, rules: activeSkipRules)
            {
                return false
            }
            return true
        }
        let allSameVolumeMoves = sameVolumeFlags.allSatisfy { $0 }
        let totalBytes: Int64 = allSameVolumeMoves ? 0 : max(0, FileService.totalByteSize(of: urls))
        let totalCount = Double(urls.count)
        let acc = task?.accumulator ?? TransferAccumulator()
        var transferred: [(from: URL, to: URL)] = []
        var failures: [String] = []
        var failedEntries: [TaskErrorEntry] = []
        var failedURLs: [URL] = []

        if totalBytes > 0 {
            DispatchQueue.main.async {
                guard let task, case .running = task.state else { return }
                task.bytesTotal = totalBytes
                TaskQueue.shared.emitChange()
            }
        }

        for (index, src) in urls.enumerated() {
            if let task, !task.pauseGate.waitIfPaused() {
                task.completedPairs = transferred
                return .failure(FileOpError(message: "任务已取消"))
            }
            if let task, task.isCancelled {
                task.completedPairs = transferred
                return .failure(FileOpError(message: "任务已取消"))
            }
            let fileName = src.lastPathComponent
            if !activeSkipRules.isEmpty {
                let candidate = TransferSkipCandidate(localURL: src, relativePath: fileName)
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: activeSkipRules) {
                    task?.incrementSkippedCount()
                    let prog = Double(index + 1) / totalCount
                    let skippedTotal = task?.skippedItemCount ?? 1
                    DispatchQueue.main.async {
                        guard let task, case .running = task.state else { return }
                        task.progress = prog
                        let skippedLabel = String(
                            format: GotooL10n.text("taskQueue.skippedCountFormat", defaultValue: "Skipped %lld"),
                            Int64(skippedTotal)
                        )
                        task.detailText = "\(index + 1)/\(urls.count) · \(skippedLabel)"
                        TaskQueue.shared.emitChange()
                    }
                    continue
                }
            }
            if FileService.isSelfOrDescendant(source: src, destination: destination) {
                let msg = "不能将文件夹\(isMove ? "移动" : "复制")到自身或子目录内"
                failures.append("\(fileName)：\(msg)")
                failedEntries.append(TaskErrorEntry(itemName: fileName, sourcePath: src.path, message: msg))
                failedURLs.append(src)
                continue
            }
            let isSameParent = FileDragDrop.isSameParentDirectory(src, destination: destination)
            if isMove && isSameParent {
                continue
            }
            let target: URL
            var shouldMergeDirectories = false
            if !isMove && isSameParent {
                target = FileService.uniqueCopyName(destination, fileName, fm)
            } else if conflictPolicy == .merge {
                let candidate = destination.appendingPathComponent(fileName)
                if FileService.itemExistsAtPath(candidate.path, fm: fm) {
                    if FileService.isRealDirectory(src) && FileService.isRealDirectory(candidate) {
                        target = candidate
                        shouldMergeDirectories = true
                    } else {
                        target = FileService.uniqueTarget(destination, fileName, fm)
                    }
                } else {
                    target = candidate
                }
            } else if let resolved = FileService.resolveTarget(destination: destination, name: fileName, policy: conflictPolicy, fm: fm) {
                target = resolved
            } else {
                continue
            }

            let sameVolume = sameVolumeFlags[index]

            if sameVolume {
                do {
                    if FileService.isSameFile(src, target) {
                        if src.path != target.path {
                            let tmp = target.deletingLastPathComponent().appendingPathComponent(".gotoo-tmp-\(UUID().uuidString)")
                            try fm.moveItem(at: src, to: tmp)
                            try fm.moveItem(at: tmp, to: target)
                        }
                    } else if conflictPolicy == .overwrite && FileService.itemExistsAtPath(target.path, fm: fm) {
                        let backup = target.deletingLastPathComponent().appendingPathComponent(".gotoo-tmp-\(UUID().uuidString)")
                        try fm.moveItem(at: target, to: backup)
                        do {
                            try fm.moveItem(at: src, to: target)
                            try? fm.removeItem(at: backup)
                        } catch {
                            try? fm.moveItem(at: backup, to: target)
                            throw error
                        }
                    } else {
                        try fm.moveItem(at: src, to: target)
                    }
                    transferred.append((from: src, to: target))
                    let prog = Double(index + 1) / totalCount
                    DispatchQueue.main.async {
                        guard let task, case .running = task.state else { return }
                        task.progress = prog
                        task.detailText = "\(index + 1)/\(urls.count) · \(fileName)"
                        TaskQueue.shared.emitChange()
                    }
                } catch {
                    let friendly = UserFacingErrorMapper.map(error).message
                    failures.append("\(fileName)：\(friendly)")
                    failedEntries.append(TaskErrorEntry(itemName: fileName, sourcePath: src.path, message: friendly))
                    failedURLs.append(src)
                }
            } else {
                if FileService.isSameFile(src, target) {
                    continue
                }
                let onBytesCopied: @Sendable (Int64) -> Void = { delta in
                    let sample = acc.recordDelta(delta, totalBytes: totalBytes)
                    if sample.shouldEmit && totalBytes > 0 {
                        let prog = min(1.0, Double(sample.bytesCompleted) / Double(totalBytes))
                        DispatchQueue.main.async {
                            guard let task, case .running = task.state else { return }
                            task.bytesCompleted = sample.bytesCompleted
                            task.bytesPerSecond = sample.speed
                            task.etaSeconds = sample.etaSeconds
                            task.progress = prog
                            task.detailText = fileName
                            TaskQueue.shared.emitChange()
                        }
                    }
                }
                let itemSkipCounter = LockedSkipCounter()
                let onItemSkipped: @Sendable () -> Void = {
                    itemSkipCounter.increment()
                    task?.incrementSkippedCount()
                }
                let copyRes: OpResult
                if shouldMergeDirectories {
                    copyRes = FileService.mergeDirectoryStreaming(
                        from: src,
                        to: target,
                        fileConflictPolicy: .keepBoth,
                        isCancelled: { task?.isCancelled ?? false },
                        waitIfPaused: { task?.pauseGate.waitIfPaused() ?? true },
                        skipRules: activeSkipRules,
                        onItemSkipped: onItemSkipped,
                        onBytesCopied: onBytesCopied
                    )
                } else {
                    copyRes = FileService.copyItemWithProgress(
                        from: src,
                        to: target,
                        isCancelled: { task?.isCancelled ?? false },
                        waitIfPaused: { task?.pauseGate.waitIfPaused() ?? true },
                        skipRules: activeSkipRules,
                        onItemSkipped: onItemSkipped,
                        onBytesCopied: onBytesCopied
                    )
                }
                switch copyRes {
                case .success:
                    if isMove {
                        do {
                            if itemSkipCounter.count > 0 && FileService.isRealDirectory(src) {
                                _ = try FileService.removeNonSkippedItems(in: src, skipRules: activeSkipRules)
                            } else {
                                try fm.removeItem(at: src)
                            }
                        } catch {
                            let msg = "无法移除源文件：\(UserFacingErrorMapper.map(error).message)"
                            failures.append("\(fileName) \(msg)")
                            failedEntries.append(TaskErrorEntry(itemName: fileName, sourcePath: src.path, message: msg))
                            failedURLs.append(src)
                            continue
                        }
                    }
                    transferred.append((from: src, to: target))
                    let snap = acc.snapshot(totalBytes: totalBytes)
                    let prog = totalBytes > 0 ? min(1.0, Double(snap.bytesCompleted) / Double(totalBytes)) : Double(index + 1) / totalCount
                    let skippedTotal = task?.skippedItemCount ?? 0
                    let skippedSuffix =
                        skippedTotal > 0
                        ? " (\(String(format: GotooL10n.text("taskQueue.skippedCountFormat", defaultValue: "Skipped %lld"), Int64(skippedTotal))))"
                        : ""
                    let progressDetail = "\(index + 1)/\(urls.count) · \(fileName)\(skippedSuffix)"
                    DispatchQueue.main.async {
                        guard let task, case .running = task.state else { return }
                        task.bytesCompleted = snap.bytesCompleted
                        task.bytesPerSecond = snap.speed
                        task.etaSeconds = snap.etaSeconds
                        task.progress = prog
                        task.detailText = progressDetail
                        TaskQueue.shared.emitChange()
                    }
                case .failure(let err):
                    failures.append("\(fileName)：\(err.message)")
                    failedEntries.append(TaskErrorEntry(itemName: fileName, sourcePath: src.path, message: err.message))
                    failedURLs.append(src)
                }
            }
        }
        task?.completedPairs = transferred
        task?.stagedErrorEntries = failedEntries
        task?.failedSourceURLs = failedURLs
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    /// 核心调度泵：空位存在时自动启动队列里的下一个 `.waiting` 任务。
    public func pump() {
        while runningCount < maxConcurrent,
            let next = tasks.first(where: {
                if case .waiting = $0.state { return true }
                return false
            })
        {
            start(next)
        }
    }

    private func start(_ task: TaskItem) {
        let now = Date()
        let accumulator = TransferAccumulator(startedAt: now)
        task.accumulator = accumulator
        task.activeDurationSeconds = nil
        task.etaSeconds = nil

        if let asyncClosure = task.asyncWorkClosure {
            runningCount += 1
            task.hasRunningSlot = true
            task.state = .running
            task.startedAt = now
            task.detailText = "执行中…"
            persistJournalAsync()
            emitChange()

            let report = Self.makeProgressReporter(queue: self, task: task)
            let asyncTask = Task { [weak self] in
                let result = await asyncClosure(task, report)
                await MainActor.run { [weak self] in
                    self?.completeTask(task, result: result)
                }
            }
            let existingCancel = task.cancelHook
            task.cancelHook = {
                asyncTask.cancel()
                existingCancel?()
            }
            if task.isCancelled {
                asyncTask.cancel()
            }
            return
        }

        guard let closure = task.workClosure else {
            task.state = .finished
            task.progress = 1
            task.finishedAt = now
            task.releaseRetainedPayloads()
            emitChange()
            return
        }
        runningCount += 1
        task.hasRunningSlot = true
        task.state = .running
        task.startedAt = now
        task.detailText = "执行中…"
        persistJournalAsync()
        emitChange()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = closure(task)
            DispatchQueue.main.async { [weak self] in
                self?.completeTask(task, result: result)
            }
        }
    }

    private func completeTask(_ task: TaskItem, result: OpResult) {
        let now = Date()
        if let acc = task.accumulator {
            task.activeDurationSeconds = acc.activeElapsed(at: now)
        }
        task.workClosure = nil
        task.asyncWorkClosure = nil
        task.activeProcess = nil
        task.subprocessPauseMode = .signal
        task.cancelHook = nil
        task.pauseHook = nil
        task.resumeHook = nil
        task.accumulator = nil
        task.isPaused = false
        task.etaSeconds = nil
        task.finishedAt = now

        if task.isCancelled {
            cancelPendingAutoRetry(for: task.id)
            task.state = .cancelled
            task.detailText = "已取消"
        } else {
            switch result {
            case .success:
                cancelPendingAutoRetry(for: task.id)
                task.progress = 1
                task.state = .finished
                let skipped = task.skippedItemCount
                if skipped > 0 {
                    task.detailText = String(
                        format: GotooL10n.text("taskQueue.completedWithSkippedFormat", defaultValue: "Completed · Skipped %lld"),
                        Int64(skipped)
                    )
                } else {
                    task.detailText = "已完成"
                }
                let pairs = task.completedPairs
                task.completedPairs = []
                if !pairs.isEmpty && (task.kind == .move || task.kind == .copy || task.kind == .compress || task.kind == .extract) {
                    onTransferCompleted?(task.kind, pairs)
                }
                task.transferDescriptor = nil
                task.persistedSpec = nil
                let elapsed = task.activeDurationSeconds ?? task.startedAt.map { max(0, now.timeIntervalSince($0)) }
                if task.isRemoteTransfer || task.kind == .download || task.kind == .upload {
                    onRemoteTransferFinished?(task, true)
                }
                notificationService.notifyTaskFinished(
                    kind: task.kind,
                    title: task.title,
                    destination: task.destination,
                    errorMessage: nil,
                    isRemoteTransfer: task.isRemoteTransfer,
                    isSilentAutoSaveBack: task.isSilentAutoSaveBack,
                    durationSeconds: elapsed
                )
            case .failure(let err):
                let pairs = task.completedPairs
                task.completedPairs = []
                if !pairs.isEmpty && (task.kind == .move || task.kind == .copy) {
                    onTransferCompleted?(task.kind, pairs)
                }
                let staged = task.stagedErrorEntries
                if !staged.isEmpty {
                    task.errorEntries = staged
                } else {
                    task.errorEntries = [TaskErrorEntry(itemName: task.title, sourcePath: nil, message: err.message, timestamp: now)]
                }
                task.stagedErrorEntries = []
                task.state = .failed(err.message)
                task.detailText = err.message
                let scheduledAutoRetry = scheduleAutoRetryIfEligible(for: task, errorMessage: err.message)
                onTaskFailed?(task, err.message)
                let elapsed = task.activeDurationSeconds ?? task.startedAt.map { max(0, now.timeIntervalSince($0)) }
                if !scheduledAutoRetry {
                    if task.isRemoteTransfer || task.kind == .download || task.kind == .upload {
                        onRemoteTransferFinished?(task, false)
                    }
                    notificationService.notifyTaskFinished(
                        kind: task.kind,
                        title: task.title,
                        destination: task.destination,
                        errorMessage: err.message,
                        isRemoteTransfer: task.isRemoteTransfer,
                        isSilentAutoSaveBack: task.isSilentAutoSaveBack,
                        durationSeconds: elapsed
                    )
                }
            }
        }
        if task.hasRunningSlot {
            task.hasRunningSlot = false
            runningCount = max(0, runningCount - 1)
        }
        pruneCompletedIfNeeded()
        persistJournalAsync()
        emitChange()
        onDestinationUpdated?(task.destination)
        if task.kind == .move {
            let destPath = task.destination.standardizedFileURL.path
            for srcDir in task.sourceDirectories where srcDir.standardizedFileURL.path != destPath {
                onDestinationUpdated?(srcDir)
            }
        }
        pump()
    }

    private func pruneCompletedIfNeeded() {
        let finishedIndices = tasks.indices.filter { !tasks[$0].state.isActive }
        if finishedIndices.count > 100 {
            let excess = finishedIndices.count - 100
            let toRemove = Set(finishedIndices.prefix(excess))
            for idx in toRemove {
                tasks[idx].releaseRetainedPayloads()
            }
            tasks = tasks.enumerated().compactMap { toRemove.contains($0.offset) ? nil : $0.element }
        }
    }

    // MARK: - Journal Persistence, Restoration & Auto-Retry

    public func currentPersistedSpecs(now: Date = Date()) -> [PersistedTransferSpec] {
        var specs: [PersistedTransferSpec] = []
        for task in tasks where !task.isSessionOnly {
            guard var spec = task.persistedSpec else { continue }
            switch task.state {
            case .waiting:
                spec.state = .waiting
                spec.failureMessage = nil
            case .running:
                spec.state = .running
                spec.failureMessage = nil
            case .paused:
                spec.state = .paused
                spec.failureMessage = nil
            case .failed(let message):
                spec.state = .failed
                spec.failureMessage = message
                let failedURLs = task.failedSourceURLs
                if !spec.isRemote && !failedURLs.isEmpty {
                    spec.sourcePaths = failedURLs.map(\.path)
                }
            case .finished, .cancelled:
                continue
            }
            spec.retryCount = task.retryCount
            spec.errorEntries = task.errorEntries
            spec.bytesCompleted = task.bytesCompleted
            spec.bytesTotal = task.bytesTotal
            spec.updatedAt = now
            specs.append(spec)
        }
        return specs
    }

    public func persistJournalAsync() {
        guard let journalURL else { return }
        let specs = currentPersistedSpecs()
        TransferJournalStore.saveAsync(specs, to: journalURL)
    }

    @discardableResult
    public func persistJournalSync() -> Bool {
        guard let journalURL else { return true }
        let specs = currentPersistedSpecs()
        return TransferJournalStore.saveSync(specs, to: journalURL)
    }

    @discardableResult
    public func restoreFromJournal(from url: URL? = nil, now: Date = Date()) -> TransferJournalLoadResult {
        guard let targetURL = url ?? journalURL else {
            return TransferJournalLoadResult(entries: [])
        }
        let loadResult = TransferJournalStore.loadWithStatus(from: targetURL, now: now)
        guard !loadResult.entries.isEmpty else {
            return loadResult
        }
        let existingIDs = Set(tasks.map(\.id))
        var addedAny = false
        for spec in loadResult.entries where !existingIDs.contains(spec.id) {
            let destURL: URL
            if spec.destinationPath.contains("://"), let parsed = URL(string: spec.destinationPath) {
                destURL = parsed
            } else {
                destURL = URL(fileURLWithPath: spec.destinationPath)
            }
            var seenDirs = Set<String>()
            var sourceDirs: [URL] = []
            for path in spec.sourcePaths where !path.isEmpty {
                let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
                let key = parent.standardizedFileURL.path
                if seenDirs.insert(key).inserted {
                    sourceDirs.append(parent)
                }
            }
            let task = TaskItem(
                id: spec.id,
                kind: spec.kind.taskKind,
                title: spec.title,
                destination: destURL,
                sourceDirectories: sourceDirs,
                isRemoteTransfer: spec.isRemote,
                isSilentAutoSaveBack: false,
                isSessionOnly: false
            )
            task.persistedSpec = spec
            task.retryCount = spec.retryCount
            task.bytesCompleted = spec.bytesCompleted
            task.bytesTotal = spec.bytesTotal
            task.errorEntries = spec.errorEntries
            if spec.bytesTotal > 0 {
                task.progress = min(1.0, max(0, Double(spec.bytesCompleted) / Double(spec.bytesTotal)))
            }
            if spec.state == .failed {
                let message =
                    spec.failureMessage
                    ?? spec.errorEntries.first?.message
                    ?? GotooL10n.text("taskQueue.error.transferFailed", defaultValue: "Transfer failed")
                task.state = .failed(message)
                task.detailText = message
            } else {
                // Restored unfinished transfers always start paused so nothing runs without user consent.
                task.state = .paused
                task.isPaused = true
                task.pauseGate.pause()
                task.detailText = GotooL10n.text("taskQueue.state.restoredPaused", defaultValue: "Paused (Restored)")
            }
            task.transferDescriptor = rehydrateDescriptor(for: spec)
            prepareExecutionClosures(for: task, overrideLocalURLs: nil)
            tasks.append(task)
            addedAny = true
        }
        if addedAny {
            emitChange()
        }
        return loadResult
    }

    private func resolveServerConfig(id: UUID) -> ServerConnectionConfig? {
        if let serverLookup {
            return serverLookup(id)
        }
        return AppState.shared.settings.savedServers.first { $0.id == id }
    }

    private func resolveCloudAccount(id: UUID) -> CloudDriveAccount? {
        if let cloudAccountLookup {
            return cloudAccountLookup(id)
        }
        return AppState.shared.settings.cloudAccounts.first { $0.id == id }
    }

    private func resolveCloudService() -> CloudDriveService {
        if let cloudServiceLookup {
            return cloudServiceLookup()
        }
        return AppState.shared.cloudDriveService
    }

    private func resolveTailscaleStatus() -> TailscaleStatusSnapshot {
        if let tailscaleStatusLookup {
            return tailscaleStatusLookup()
        }
        return AppState.shared.tailscaleStatus
    }

    private func rehydrateDescriptor(for spec: PersistedTransferSpec) -> TransferDescriptor {
        if !spec.isRemote {
            let entries: [FileEntry] = spec.sourcePaths.map { path in
                let url = URL(fileURLWithPath: path)
                if FileManager.default.fileExists(atPath: path) {
                    return FileService.makeEntry(for: url)
                }
                return FileEntry(url: url, name: url.lastPathComponent, isDirectory: false)
            }
            return .localTransfer(
                items: entries,
                kind: spec.kind.taskKind,
                destination: URL(fileURLWithPath: spec.destinationPath),
                conflictPolicy: spec.conflictPolicy.conflictPolicy,
                archiveFormat: spec.archiveFormat?.archiveFormat ?? .zip,
                archiveName: spec.archiveName,
                excludePatterns: spec.excludePatterns,
                password: nil
            )
        }

        let passwordResolver: @Sendable (String) -> String? =
            passwordLookup ?? { account in
                KeychainHelper.loadPassword(account: account)
            }
        return .remoteAsync { [weak self] taskItem, report in
            guard let self else {
                return .failure(
                    FileOpError(message: GotooL10n.text("taskQueue.error.queueUnavailable", defaultValue: "Transfer queue is no longer available.")))
            }
            guard let targetKind = spec.remoteTargetKind else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("taskQueue.error.unsupportedRestoredRemote", defaultValue: "Unsupported persisted remote transfer metadata.")))
            }

            switch targetKind {
            case .serverDownload, .serverUpload:
                guard let serverID = spec.remoteServerID else {
                    return .failure(
                        FileOpError(message: GotooL10n.text("taskQueue.error.missingServerConfig", defaultValue: "Saved server configuration was not found.")))
                }
                let resolvedServer: (config: ServerConnectionConfig?, tailscale: TailscaleStatusSnapshot) = await MainActor.run {
                    (self.resolveServerConfig(id: serverID), self.resolveTailscaleStatus())
                }
                guard let config = resolvedServer.config else {
                    return .failure(
                        FileOpError(message: GotooL10n.text("taskQueue.error.missingServerConfig", defaultValue: "Saved server configuration was not found.")))
                }
                let password = passwordResolver(config.id.uuidString)
                if spec.requiresKeychainPassword && password == nil {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text(
                                "taskQueue.error.missingKeychainCredentials",
                                defaultValue: "Server credentials are unavailable in Keychain."
                            )))
                }
                let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: resolvedServer.tailscale)
                return Self.executeRehydratedServerTransfer(
                    spec: spec,
                    targetKind: targetKind,
                    config: config,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    taskItem: taskItem,
                    report: report
                )

            case .cloudDownload, .cloudUpload:
                guard let accountID = spec.cloudAccountID else {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("taskQueue.error.missingCloudAccount", defaultValue: "Cloud drive account was not found or is disabled.")))
                }
                let resolvedCloud: (account: CloudDriveAccount?, service: CloudDriveService) = await MainActor.run {
                    (self.resolveCloudAccount(id: accountID), self.resolveCloudService())
                }
                guard let account = resolvedCloud.account, account.isEnabled else {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("taskQueue.error.missingCloudAccount", defaultValue: "Cloud drive account was not found or is disabled.")))
                }
                let cloudService = resolvedCloud.service
                if targetKind == .cloudDownload {
                    guard let fileID = spec.remoteSourcePaths.first, !fileID.isEmpty else {
                        return .failure(
                            FileOpError(message: GotooL10n.text("taskQueue.error.missingRemoteSource", defaultValue: "Remote source path is missing.")))
                    }
                    let destination = URL(fileURLWithPath: spec.destinationPath)
                    let filename = spec.remoteFilename ?? destination.lastPathComponent
                    let onTask: @Sendable (URLSessionTask) -> Void = { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                    switch account.provider {
                    case .googleDrive:
                        return await cloudService.googleClient.downloadFile(
                            account: account,
                            fileID: fileID,
                            filename: filename,
                            mimeType: spec.remoteMimeType,
                            to: destination,
                            onProgress: report,
                            onTaskCreated: onTask
                        )
                    case .cloud123:
                        return await cloudService.pan123Client.downloadFile(
                            account: account,
                            fileID: fileID,
                            filename: filename,
                            to: destination,
                            onProgress: report,
                            onTaskCreated: onTask
                        )
                    }
                } else {
                    guard let localPath = spec.sourcePaths.first, !localPath.isEmpty else {
                        return .failure(
                            FileOpError(message: GotooL10n.text("taskQueue.error.missingSourcePaths", defaultValue: "Source file paths are missing.")))
                    }
                    let localURL = URL(fileURLWithPath: localPath)
                    guard FileManager.default.fileExists(atPath: localURL.path) else {
                        let msg = String(
                            format: GotooL10n.text("taskQueue.error.missingSourceFile", defaultValue: "Source path no longer exists: %@"),
                            localURL.lastPathComponent
                        )
                        return .failure(FileOpError(message: msg))
                    }
                    let parentFolderID = spec.remoteDestinationPath ?? account.rootFolderID
                    let onTask: @Sendable (URLSessionTask) -> Void = { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                    switch account.provider {
                    case .googleDrive:
                        let res = await cloudService.googleClient.uploadFile(
                            account: account,
                            localURL: localURL,
                            parentFolderID: parentFolderID,
                            filename: spec.remoteFilename,
                            onProgress: report,
                            onTaskCreated: onTask
                        )
                        return res.map { _ in () }
                    case .cloud123:
                        let res = await cloudService.pan123Client.uploadFile(
                            account: account,
                            localURL: localURL,
                            parentFolderID: parentFolderID,
                            filename: spec.remoteFilename,
                            onProgress: report,
                            onTaskCreated: onTask
                        )
                        return res.map { _ in () }
                    }
                }
            }
        }
    }

    private nonisolated static func executeRehydratedServerTransfer(
        spec: PersistedTransferSpec,
        targetKind: PersistedRemoteTargetKind,
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskItem,
        report: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) -> OpResult {
        if targetKind == .serverDownload {
            guard let remotePath = spec.remoteSourcePaths.first, !remotePath.isEmpty else {
                return .failure(FileOpError(message: GotooL10n.text("taskQueue.error.missingRemoteSource", defaultValue: "Remote source path is missing.")))
            }
            let localDest = URL(fileURLWithPath: spec.destinationPath)
            switch config.kind {
            case .webdav:
                return NetworkService.downloadWebDAVStreaming(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: localDest,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: report,
                    onTaskCreated: { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                )
            case .sftp:
                return NetworkService.downloadSFTP(
                    config: config,
                    remotePath: remotePath,
                    to: localDest,
                    isDirectory: spec.isRemoteDirectory,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: spec.resumeExisting && !spec.isRemoteDirectory,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: report,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            case .ftp:
                if spec.isRemoteDirectory {
                    return NetworkService.downloadFTPDirectory(
                        config: config,
                        remotePath: remotePath,
                        to: localDest,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: report,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
                return NetworkService.downloadFTP(
                    config: config,
                    remotePath: remotePath,
                    to: localDest,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: spec.resumeExisting,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: report,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            case .smb:
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "taskQueue.error.smbRehydrationUnsupported",
                            defaultValue: "SMB mount must be reconnected manually before resuming."
                        )))
            case .ssh:
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "paste.error.remoteDownloadUnsupported",
                            defaultValue: "Remote download is not supported for this protocol"
                        )))
            }
        }

        // Server upload
        let localURLs = spec.sourcePaths.map { URL(fileURLWithPath: $0) }
        guard !localURLs.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("taskQueue.error.missingSourcePaths", defaultValue: "Source file paths are missing.")))
        }
        let remoteParent = spec.remoteDestinationPath ?? config.basePath
        var failures: [String] = []
        var entries: [TaskErrorEntry] = []
        for (idx, localURL) in localURLs.enumerated() {
            if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                return .failure(FileOpError(message: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")))
            }
            guard FileManager.default.fileExists(atPath: localURL.path) else {
                let msg = String(
                    format: GotooL10n.text("taskQueue.error.missingSourceFile", defaultValue: "Source path no longer exists: %@"),
                    localURL.lastPathComponent
                )
                failures.append(msg)
                entries.append(TaskErrorEntry(itemName: localURL.lastPathComponent, sourcePath: localURL.path, message: msg))
                continue
            }
            let targetRemotePath: String
            if idx < spec.remoteSourcePaths.count, !spec.remoteSourcePaths[idx].isEmpty {
                targetRemotePath = spec.remoteSourcePaths[idx]
            } else {
                let trimmedParent = remoteParent.hasSuffix("/") ? String(remoteParent.dropLast()) : remoteParent
                targetRemotePath = "\(trimmedParent)/\(localURL.lastPathComponent)"
            }
            let res: OpResult
            switch config.kind {
            case .sftp:
                res = NetworkService.uploadSFTP(
                    localURL: localURL,
                    config: config,
                    remotePath: targetRemotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: spec.resumeExisting,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: report,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            case .webdav:
                res = NetworkService.uploadWebDAVStreaming(
                    localURL: localURL,
                    config: config,
                    remotePath: targetRemotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: report,
                    onTaskCreated: { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                )
            case .ftp:
                res = NetworkService.uploadFTP(
                    localURL: localURL,
                    config: config,
                    remotePath: targetRemotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: spec.resumeExisting,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: report,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            case .smb:
                res = .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "taskQueue.error.smbRehydrationUnsupported",
                            defaultValue: "SMB mount must be reconnected manually before resuming."
                        )))
            case .ssh:
                res = .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "paste.error.remoteUploadUnsupported",
                            defaultValue: "Remote upload is not supported for this protocol"
                        )))
            }
            if case .failure(let err) = res {
                failures.append("\(localURL.lastPathComponent): \(err.message)")
                entries.append(TaskErrorEntry(itemName: localURL.lastPathComponent, sourcePath: localURL.path, message: err.message))
            }
        }
        taskItem.stagedErrorEntries = entries
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public nonisolated static func retryDelay(attempt: Int, baseDelaySeconds: Double) -> TimeInterval {
        let clampedBase = min(60.0, max(0.1, baseDelaySeconds.isFinite ? baseDelaySeconds : 2.0))
        let exponent = max(0, min(10, attempt - 1))
        return min(300.0, clampedBase * pow(2.0, Double(exponent)))
    }

    public nonisolated static func isTransientRemoteError(_ message: String) -> Bool {
        let lower = message.lowercased()
        let nonTransientIndicators = [
            "permission denied",
            "authentication failed",
            "unauthorized",
            "forbidden",
            "401",
            "403",
            "404",
            "no such file",
            "not found",
            "disk full",
            "no space left",
            "cancelled",
            "canceled",
            "keychain",
            // Localized non-transient keywords (permission, auth, password, disk full, missing, cancelled)
            "\u{6743}\u{9650}\u{4E0D}\u{8DB3}",
            "\u{8BA4}\u{8BC1}\u{5931}\u{8D25}",
            "\u{5BC6}\u{7801}\u{9519}\u{8BEF}",
            "\u{78C1}\u{76D8}\u{5DF2}\u{6EE1}",
            "\u{4E0D}\u{5B58}\u{5728}",
            "\u{4EFB}\u{52A1}\u{5DF2}\u{53D6}\u{6D88}",
        ]
        if nonTransientIndicators.contains(where: { lower.contains($0) }) {
            return false
        }
        let transientIndicators = [
            "timed out",
            "timeout",
            "connection reset",
            "connection refused",
            "connection closed",
            "broken pipe",
            "network is unreachable",
            "network connection was lost",
            "temporarily unavailable",
            "temporary failure",
            "try again",
            "could not connect",
            "host unreachable",
            "eof",
            "502",
            "503",
            "504",
            "429",
            "too many requests",
            "rate limit",
            "ssl handshake",
            "transport endpoint",
            "socket",
            // Localized transient network keywords (timeout, reset, disconnect, network, temporary, retry, unreachable, rate limit)
            "\u{8D85}\u{65F6}",
            "\u{8FDE}\u{63A5}\u{91CD}\u{7F6E}",
            "\u{8FDE}\u{63A5}\u{4E2D}\u{65AD}",
            "\u{8FDE}\u{63A5}\u{65AD}\u{5F00}",
            "\u{7F51}\u{7EDC}",
            "\u{6682}\u{65F6}",
            "\u{7A0D}\u{540E}\u{91CD}\u{8BD5}",
            "\u{65E0}\u{6CD5}\u{8FDE}\u{63A5}",
            "\u{4E0D}\u{53EF}\u{8FBE}",
            "\u{9650}\u{6D41}",
            "\u{9891}\u{7387}\u{9650}\u{5236}",
        ]
        return transientIndicators.contains(where: { lower.contains($0) })
    }

    @discardableResult
    private func scheduleAutoRetryIfEligible(for task: TaskItem, errorMessage: String) -> Bool {
        cancelPendingAutoRetry(for: task.id)
        guard task.isRemoteTransfer || task.kind == .download || task.kind == .upload else { return false }
        guard task.canRetry, !task.isCancelled else { return false }
        guard autoRetryMaxAttempts > 0, task.retryCount < autoRetryMaxAttempts else { return false }
        guard Self.isTransientRemoteError(errorMessage) else { return false }

        let nextAttempt = task.retryCount + 1
        let maxAttempts = autoRetryMaxAttempts
        let delay = Self.retryDelay(attempt: nextAttempt, baseDelaySeconds: autoRetryBaseDelaySeconds)
        task.isPendingAutoRetry = true
        task.detailText = String(
            format: GotooL10n.text(
                "taskQueue.state.autoRetryScheduled",
                defaultValue: "Retrying in %.1fs (%lld/%lld)…"
            ),
            delay,
            Int64(nextAttempt),
            Int64(maxAttempts)
        )

        let retryTask = Task { @MainActor [weak self, weak task] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let task else { return }
            guard self.pendingRetryTasks[task.id] != nil else { return }
            self.pendingRetryTasks.removeValue(forKey: task.id)
            task.isPendingAutoRetry = false
            guard !task.isCancelled, case .failed = task.state, task.canRetry else { return }
            task.retryCount += 1
            _ = self.retry(task, resetRetryCount: false)
        }
        pendingRetryTasks[task.id] = retryTask
        return true
    }

    private func cancelPendingAutoRetry(for taskID: UUID) {
        if let existing = pendingRetryTasks.removeValue(forKey: taskID) {
            existing.cancel()
        }
        if let task = tasks.first(where: { $0.id == taskID }) {
            task.isPendingAutoRetry = false
        }
    }

    // MARK: - 暂停 / 继续 / 重试 / 取消

    public func pause(_ task: TaskItem) {
        cancelPendingAutoRetry(for: task.id)
        switch task.state {
        case .running:
            task.isPaused = true
            task.pauseGate.pause()
            task.accumulator?.beginPause()
            task.state = .paused
            task.detailText = "已暂停"
            task.pauseHook?()
            if let proc = task.activeProcess, proc.isRunning, proc.processIdentifier > 0 {
                switch task.subprocessPauseMode {
                case .signal:
                    _ = kill(proc.processIdentifier, SIGSTOP)
                case .cancelAndResume:
                    proc.terminate()
                }
            }
            persistJournalAsync()
            emitChange()
        case .waiting:
            task.isPaused = true
            task.pauseGate.pause()
            task.state = .paused
            task.detailText = "已暂停"
            persistJournalAsync()
            emitChange()
        default:
            break
        }
    }

    public func resume(_ task: TaskItem) {
        guard case .paused = task.state, !task.isCancelled else { return }
        task.isPaused = false
        task.pauseGate.resume()
        if task.hasRunningSlot {
            task.accumulator?.endPause()
            task.state = .running
            task.detailText = "执行中…"
            if let proc = task.activeProcess, proc.isRunning, proc.processIdentifier > 0, task.subprocessPauseMode == .signal {
                _ = kill(proc.processIdentifier, SIGCONT)
            }
            task.resumeHook?()
            persistJournalAsync()
            emitChange()
        } else {
            task.state = .waiting
            task.detailText = "等待队列"
            persistJournalAsync()
            emitChange()
            pump()
        }
    }

    public func pauseAll() {
        for task in tasks {
            switch task.state {
            case .running, .waiting:
                pause(task)
            default:
                break
            }
        }
    }

    public func resumeAll() {
        for task in tasks {
            if case .paused = task.state {
                resume(task)
            }
        }
    }

    @discardableResult
    public func retry(_ task: TaskItem) -> Bool {
        retry(task, resetRetryCount: true)
    }

    @discardableResult
    private func retry(_ task: TaskItem, resetRetryCount: Bool) -> Bool {
        guard task.canRetry else { return false }
        cancelPendingAutoRetry(for: task.id)
        if resetRetryCount {
            task.retryCount = 0
        }
        let retryURLs = task.failedSourceURLs
        task.isCancelled = false
        task.isPaused = false
        task.pauseGate.reset()
        task.progress = 0
        task.bytesCompleted = 0
        task.bytesPerSecond = 0
        task.etaSeconds = nil
        task.activeDurationSeconds = nil
        task.startedAt = nil
        task.finishedAt = nil
        task.errorEntries = []
        task.stagedErrorEntries = []
        task.completedPairs = []
        task.failedSourceURLs = []
        task.detailText = "等待重试"
        task.state = .waiting
        prepareExecutionClosures(for: task, overrideLocalURLs: retryURLs.isEmpty ? nil : retryURLs)
        persistJournalAsync()
        emitChange()
        pump()
        return true
    }

    @discardableResult
    public func retryAllFailed() -> Int {
        let targets = tasks.filter {
            if case .failed = $0.state, $0.canRetry { return true }
            return false
        }
        var retriedCount = 0
        for task in targets {
            if retry(task, resetRetryCount: true) {
                retriedCount += 1
            }
        }
        return retriedCount
    }

    public func cancel(_ task: TaskItem) {
        let hadPendingAutoRetry = pendingRetryTasks[task.id] != nil
        cancelPendingAutoRetry(for: task.id)
        task.isCancelled = true
        task.isPaused = false
        task.pauseGate.cancel()
        switch task.state {
        case .waiting:
            task.state = .cancelled
            task.finishedAt = Date()
            task.detailText = "已取消"
            persistJournalAsync()
            emitChange()
            pump()
        case .paused:
            if task.hasRunningSlot {
                if let proc = task.activeProcess, proc.isRunning, proc.processIdentifier > 0 {
                    if task.subprocessPauseMode == .signal {
                        _ = kill(proc.processIdentifier, SIGCONT)
                    }
                    proc.terminate()
                }
                task.cancelHook?()
                task.detailText = "正在取消…"
                persistJournalAsync()
                emitChange()
            } else {
                task.state = .cancelled
                task.finishedAt = Date()
                task.detailText = "已取消"
                persistJournalAsync()
                emitChange()
                pump()
            }
        case .running:
            if let proc = task.activeProcess, proc.isRunning, proc.processIdentifier > 0 {
                if task.subprocessPauseMode == .signal {
                    _ = kill(proc.processIdentifier, SIGCONT)
                }
                proc.terminate()
            }
            task.cancelHook?()
            task.detailText = "正在取消…"
            persistJournalAsync()
            emitChange()
        case .failed:
            if hadPendingAutoRetry {
                task.state = .cancelled
                task.finishedAt = Date()
                task.detailText = GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
                persistJournalAsync()
                emitChange()
            }
        default:
            break
        }
    }

    public func cancelAll() {
        for task in tasks where task.state.isActive || pendingRetryTasks[task.id] != nil {
            cancel(task)
        }
    }

    public func clearFinished() {
        for task in tasks where !task.state.isActive {
            cancelPendingAutoRetry(for: task.id)
            task.releaseRetainedPayloads()
        }
        tasks.removeAll { !$0.state.isActive }
        persistJournalAsync()
        emitChange()
    }
}

/// 任务列表窗口（带进度条、ETA、暂停/继续/重试/取消操作与可折叠错误详情抽屉）。
@MainActor
public final class TaskListWindowController: GotooAccessibleWindowController, GotooThemeable {

    private let queue = TaskQueue.shared
    private let listCard = GotooCardView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let errorDrawerCard = GotooCardView(frame: .zero)
    private let errorHeaderLabel = NSTextField(labelWithString: "错误详情")
    private let copyErrorsButton = GotooPillButton(title: "复制错误", style: .neutral)
    private let closeDrawerButton = GotooPillButton(title: "收起", style: .ghost)
    private let errorScrollView = NSScrollView(frame: .zero)
    private let errorTextView = NSTextView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let exportLogsButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.exportLogs", defaultValue: "Export Logs"),
        style: .neutral
    )
    private let retryFailedButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.retryAllFailed", defaultValue: "Retry All Failed"),
        style: .neutral
    )
    private let pauseAllButton = GotooPillButton(title: "全部暂停", style: .neutral)
    private let stopAllButton = GotooPillButton(title: "全部停止", style: .destructive)
    private let clearButton = GotooPillButton(title: "清除已完成", style: .neutral)
    private var activeExportPanel: NSSavePanel?
    private var selectedExportFormat: TransferLogExportFormat = .log
    private var listenerID: UUID?
    private var isErrorDrawerVisible = false
    private var selectedTaskID: UUID?

    public init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 440),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "任务队列"
        window.isReleasedWhenClosed = false
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        window.minSize = NSSize(width: 740, height: 300)
        super.init(window: window)
        buildUI()
        registerForThemeUpdates()
        rebuildKeyViewLoop()
        listenerID = queue.addChangeListener { [weak self] in
            self?.refresh()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let id = listenerID {
            Task { @MainActor in
                TaskQueue.shared.removeChangeListener(id)
            }
        }
    }

    public var isErrorDrawerVisibleForTesting: Bool { isErrorDrawerVisible }
    public var selectedErrorDrawerTextForTesting: String { errorTextView.string }
    public var tableColumnIdentifiersForTesting: [String] { table.tableColumns.map(\.identifier.rawValue) }
    public var isRetryAllFailedEnabledForTesting: Bool { retryFailedButton.isEnabled }
    public var isExportLogsEnabledForTesting: Bool { exportLogsButton.isEnabled }

    public func triggerRetryAllFailedForTesting() {
        retryAllFailedClicked()
    }

    public func exportQueueLogs(to url: URL, format: TransferLogExportFormat) throws {
        let records = TransferLogExporter.makeRecords(from: queue.tasks)
        try TransferLogExporter.export(records: records, to: url, format: format)
    }

    public func selectAndRevealTask(_ taskID: UUID) {
        selectedTaskID = taskID
        if let idx = queue.tasks.firstIndex(where: { $0.id == taskID }) {
            table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            table.scrollRowToVisible(idx)
            updateErrorDrawer(for: queue.tasks[idx])
        }
    }

    public func copySelectedErrorsToPasteboard() {
        let text = errorTextView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        table.headerView = NSTableHeaderView()
        table.backgroundColor = .clear
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        GotooAccessibilityHelpers.labelTable(table, label: "任务队列列表")

        let cols: [(String, String, CGFloat)] = [
            ("kind", "类型", 52),
            ("title", "任务", 206),
            ("progress", "进度", 104),
            ("eta", "剩余时间", 76),
            ("state", "状态", 138),
            ("time", "耗时", 60),
            ("action", "操作", 76),
        ]
        for (id, title, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            table.addTableColumn(col)
        }

        listCard.autoresizingMask = [.width, .height]
        content.addSubview(listCard)

        let scroll = NSScrollView(frame: listCard.contentContainer.bounds.insetBy(dx: 2, dy: 4))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        listCard.contentContainer.addSubview(scroll)

        // 可折叠错误详情抽屉
        errorDrawerCard.isHidden = true
        errorDrawerCard.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(errorDrawerCard)

        errorHeaderLabel.font = DesignTokens.fontMedium(11.5)
        errorHeaderLabel.textColor = theme.danger
        errorHeaderLabel.autoresizingMask = [.width, .minYMargin]
        errorDrawerCard.contentContainer.addSubview(errorHeaderLabel)

        copyErrorsButton.target = self
        copyErrorsButton.action = #selector(copyErrors)
        copyErrorsButton.autoresizingMask = [.minXMargin, .minYMargin]
        errorDrawerCard.contentContainer.addSubview(copyErrorsButton)

        closeDrawerButton.target = self
        closeDrawerButton.action = #selector(closeErrorDrawer)
        closeDrawerButton.autoresizingMask = [.minXMargin, .minYMargin]
        errorDrawerCard.contentContainer.addSubview(closeDrawerButton)

        errorTextView.isEditable = false
        errorTextView.isSelectable = true
        errorTextView.drawsBackground = false
        errorTextView.font = DesignTokens.fontMonoDigits(11)
        errorTextView.textColor = theme.inkPrimary
        errorTextView.textContainerInset = NSSize(width: 6, height: 4)
        errorTextView.autoresizingMask = [.width]

        errorScrollView.documentView = errorTextView
        errorScrollView.hasVerticalScroller = true
        errorScrollView.drawsBackground = false
        errorScrollView.borderType = .noBorder
        errorScrollView.autoresizingMask = [.width, .height]
        errorDrawerCard.contentContainer.addSubview(errorScrollView)

        summaryLabel.font = DesignTokens.fontSmall()
        summaryLabel.textColor = theme.inkSecondary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.frame = NSRect(x: 16, y: 17, width: max(140, content.bounds.width - 530), height: 16)
        summaryLabel.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(summaryLabel)

        exportLogsButton.target = self
        exportLogsButton.action = #selector(exportLogsClicked)
        exportLogsButton.frame = NSRect(x: content.bounds.width - 516, y: 11, width: 88, height: 26)
        exportLogsButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(exportLogsButton)

        retryFailedButton.target = self
        retryFailedButton.action = #selector(retryAllFailedClicked)
        retryFailedButton.frame = NSRect(x: content.bounds.width - 420, y: 11, width: 100, height: 26)
        retryFailedButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(retryFailedButton)

        pauseAllButton.target = self
        pauseAllButton.action = #selector(togglePauseAll)
        pauseAllButton.frame = NSRect(x: content.bounds.width - 312, y: 11, width: 88, height: 26)
        pauseAllButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(pauseAllButton)

        stopAllButton.target = self
        stopAllButton.action = #selector(stopAll)
        stopAllButton.frame = NSRect(x: content.bounds.width - 216, y: 11, width: 88, height: 26)
        stopAllButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(stopAllButton)

        clearButton.target = self
        clearButton.action = #selector(clear)
        clearButton.frame = NSRect(x: content.bounds.width - 120, y: 11, width: 106, height: 26)
        clearButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(clearButton)

        layoutPanels()
        refresh()
    }

    private func layoutPanels() {
        guard let content = window?.contentView else { return }
        let w = content.bounds.width
        let h = content.bounds.height
        let drawerH: CGFloat = isErrorDrawerVisible ? 128 : 0
        let drawerGap: CGFloat = isErrorDrawerVisible ? 8 : 0

        listCard.frame = NSRect(
            x: 14,
            y: 50 + drawerH + drawerGap,
            width: w - 28,
            height: max(120, h - 62 - drawerH - drawerGap)
        )
        errorDrawerCard.isHidden = !isErrorDrawerVisible
        if isErrorDrawerVisible {
            errorDrawerCard.frame = NSRect(x: 14, y: 50, width: w - 28, height: drawerH)
            let inner = errorDrawerCard.contentContainer.bounds
            errorHeaderLabel.frame = NSRect(x: 10, y: inner.height - 26, width: max(120, inner.width - 170), height: 18)
            copyErrorsButton.frame = NSRect(x: inner.width - 150, y: inner.height - 28, width: 78, height: 22)
            closeDrawerButton.frame = NSRect(x: inner.width - 66, y: inner.height - 28, width: 56, height: 22)
            errorScrollView.frame = NSRect(x: 4, y: 6, width: inner.width - 8, height: max(40, inner.height - 36))
            errorTextView.frame = NSRect(x: 0, y: 0, width: errorScrollView.contentSize.width, height: max(40, inner.height - 36))
        }
    }

    private func updateErrorDrawer(for task: TaskQueue.TaskItem?) {
        guard let task, case .failed = task.state else {
            if isErrorDrawerVisible {
                isErrorDrawerVisible = false
                errorTextView.string = ""
                layoutPanels()
                rebuildKeyViewLoop()
            }
            return
        }
        let log = task.formattedErrorLog
        let count = max(1, task.errorEntries.count)
        errorHeaderLabel.stringValue = "错误详情（\(count) 项）· \(task.title)"
        errorTextView.string = log
        if !isErrorDrawerVisible {
            isErrorDrawerVisible = true
            layoutPanels()
            rebuildKeyViewLoop()
        }
    }

    public func refresh() {
        let prevSelectedID = selectedTaskID
        table.reloadData()
        if let prevSelectedID, let idx = queue.tasks.firstIndex(where: { $0.id == prevSelectedID }) {
            table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            updateErrorDrawer(for: queue.tasks[idx])
        } else if isErrorDrawerVisible {
            updateErrorDrawer(for: nil)
        }

        let active = queue.activeCount
        let paused = queue.pausedCount
        let failed = queue.failedCount
        var parts = ["共 \(queue.tasks.count) 个任务", "\(active) 个进行/等待中"]
        if paused > 0 { parts.append("\(paused) 个已暂停") }
        if failed > 0 { parts.append("\(failed) 个失败") }
        parts.append("最大并发 \(queue.maxConcurrent)")
        summaryLabel.stringValue = parts.joined(separator: " · ")

        let allActivePaused = active > 0 && paused == active
        pauseAllButton.title = allActivePaused ? "全部继续" : "全部暂停"
        pauseAllButton.isEnabled = active > 0
        stopAllButton.isEnabled = active > 0
        retryFailedButton.isEnabled = queue.retryableFailedCount > 0
        exportLogsButton.isEnabled = !queue.tasks.isEmpty
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        listCard.applyTheme()
        errorDrawerCard.applyTheme()
        errorHeaderLabel.textColor = theme.danger
        errorTextView.textColor = theme.inkPrimary
        copyErrorsButton.applyTheme()
        closeDrawerButton.applyTheme()
        summaryLabel.textColor = theme.inkSecondary
        exportLogsButton.applyTheme()
        retryFailedButton.applyTheme()
        pauseAllButton.applyTheme()
        stopAllButton.applyTheme()
        clearButton.applyTheme()
        table.reloadData()
    }

    @objc private func clear() { queue.clearFinished() }
    @objc private func stopAll() { queue.cancelAll() }
    @objc private func retryAllFailedClicked() { _ = queue.retryAllFailed() }
    @objc private func copyErrors() { copySelectedErrorsToPasteboard() }
    @objc private func closeErrorDrawer() {
        isErrorDrawerVisible = false
        layoutPanels()
        rebuildKeyViewLoop()
    }

    @objc private func exportLogsClicked() {
        guard !queue.tasks.isEmpty else { return }
        selectedExportFormat = .log
        let panel = NSSavePanel()
        panel.title = GotooL10n.text("taskQueue.exportLogs.panelTitle", defaultValue: "Export Transfer Logs")
        panel.nameFieldStringValue = TransferLogExporter.defaultFilename(format: selectedExportFormat)
        panel.canCreateDirectories = true
        if let logType = UTType(filenameExtension: "log") {
            panel.allowedContentTypes = [logType, .plainText]
        } else {
            panel.allowedContentTypes = [.plainText]
        }

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 34))
        let formatLabel = NSTextField(labelWithString: GotooL10n.text("taskQueue.exportLogs.formatLabel", defaultValue: "Format:"))
        formatLabel.font = DesignTokens.fontSmall()
        formatLabel.frame = NSRect(x: 8, y: 8, width: 64, height: 18)
        accessory.addSubview(formatLabel)

        let popup = NSPopUpButton(frame: NSRect(x: 74, y: 4, width: 196, height: 26), pullsDown: false)
        popup.addItems(withTitles: [
            GotooL10n.text("taskQueue.exportLogs.formatLog", defaultValue: "Plain Text (.log)"),
            GotooL10n.text("taskQueue.exportLogs.formatJSON", defaultValue: "Structured JSON (.json)"),
        ])
        popup.selectItem(at: 0)
        popup.target = self
        popup.action = #selector(exportFormatChanged(_:))
        accessory.addSubview(popup)
        panel.accessoryView = accessory
        activeExportPanel = panel

        let hostWindow = window
        let records = TransferLogExporter.makeRecords(from: queue.tasks)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let destinationURL = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow)
            let chosenFormat = self.selectedExportFormat
            self.activeExportPanel = nil
            guard let destinationURL else { return }
            do {
                try TransferLogExporter.export(records: records, to: destinationURL, format: chosenFormat)
                AppState.shared.setStatus(
                    String(
                        format: GotooL10n.text("taskQueue.exportLogs.successStatus", defaultValue: "Exported transfer logs: %@"),
                        destinationURL.lastPathComponent
                    ),
                    severity: .success
                )
            } catch {
                let mapped = UserFacingErrorMapper.map(
                    error,
                    action: GotooL10n.text("taskQueue.exportLogs.actionName", defaultValue: "Export transfer logs")
                )
                AppState.shared.setStatus(mapped.inlineSummary, severity: .error)
            }
        }
    }

    @objc private func exportFormatChanged(_ sender: NSPopUpButton) {
        let format: TransferLogExportFormat = sender.indexOfSelectedItem == 1 ? .json : .log
        selectedExportFormat = format
        guard let panel = activeExportPanel else { return }
        switch format {
        case .log:
            if let logType = UTType(filenameExtension: "log") {
                panel.allowedContentTypes = [logType, .plainText]
            } else {
                panel.allowedContentTypes = [.plainText]
            }
        case .json:
            panel.allowedContentTypes = [.json]
        }
        let currentName = panel.nameFieldStringValue
        let stem = (currentName as NSString).deletingPathExtension
        let base = stem.isEmpty ? "gotoo-transfer-log" : stem
        panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
    }

    @objc private func togglePauseAll() {
        if queue.activeCount > 0 && queue.pausedCount == queue.activeCount {
            queue.resumeAll()
        } else {
            queue.pauseAll()
        }
    }

    @objc private func primaryActionRow(_ sender: NSButton) {
        guard let task = queue.tasks[safe: sender.tag] else { return }
        switch task.state {
        case .running, .waiting:
            queue.pause(task)
        case .paused:
            queue.resume(task)
        case .failed, .cancelled:
            _ = queue.retry(task)
        case .finished:
            break
        }
    }

    @objc private func cancelRow(_ sender: NSButton) {
        guard let task = queue.tasks[safe: sender.tag] else { return }
        queue.cancel(task)
    }
}

extension TaskListWindowController: NSTableViewDataSource, NSTableViewDelegate {

    public func numberOfRows(in tableView: NSTableView) -> Int { queue.tasks.count }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard let task = queue.tasks[safe: row] else {
            selectedTaskID = nil
            updateErrorDrawer(for: nil)
            return
        }
        selectedTaskID = task.id
        updateErrorDrawer(for: task)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let task = queue.tasks[safe: row] else { return nil }
        let theme = AppState.shared.resolvedTheme
        let colID = tableColumn?.identifier.rawValue ?? "title"

        if colID == "progress" {
            let cellID = NSUserInterfaceItemIdentifier("task-progress")
            let cell: NSView
            let bar: NSProgressIndicator
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil),
                let existingBar = reused.subviews.first as? NSProgressIndicator
            {
                cell = reused
                bar = existingBar
            } else {
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 104, height: 30))
                cell.identifier = cellID
                bar = NSProgressIndicator(frame: NSRect(x: 6, y: 8, width: 92, height: 14))
                bar.style = .bar
                bar.minValue = 0
                bar.maxValue = 1
                bar.autoresizingMask = [.width]
                cell.addSubview(bar)
            }
            if case .running = task.state, task.progress <= 0.01 {
                bar.isIndeterminate = true
                bar.startAnimation(nil)
            } else {
                bar.stopAnimation(nil)
                bar.isIndeterminate = false
                bar.doubleValue = task.progress
            }
            return cell
        }

        if colID == "action" {
            let cellID = NSUserInterfaceItemIdentifier("task-action-v2")
            let cell: NSView
            let primaryBtn: NSButton
            let cancelBtn: NSButton
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil),
                reused.subviews.count >= 2,
                let p = reused.subviews[0] as? NSButton,
                let c = reused.subviews[1] as? NSButton
            {
                cell = reused
                primaryBtn = p
                cancelBtn = c
            } else {
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 76, height: 30))
                cell.identifier = cellID
                primaryBtn = NSButton(
                    image: NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: "暂停") ?? NSImage(),
                    target: self,
                    action: #selector(primaryActionRow(_:))
                )
                primaryBtn.isBordered = false
                primaryBtn.frame = NSRect(x: 8, y: 5, width: 24, height: 20)
                cell.addSubview(primaryBtn)

                cancelBtn = NSButton(
                    image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "取消") ?? NSImage(),
                    target: self,
                    action: #selector(cancelRow(_:))
                )
                cancelBtn.isBordered = false
                cancelBtn.toolTip = "取消任务"
                cancelBtn.frame = NSRect(x: 38, y: 5, width: 24, height: 20)
                cell.addSubview(cancelBtn)
            }

            primaryBtn.tag = row
            cancelBtn.tag = row

            switch task.state {
            case .running, .waiting:
                primaryBtn.image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: "暂停")
                primaryBtn.toolTip = "暂停任务"
                primaryBtn.isHidden = false
                cancelBtn.isHidden = false
            case .paused:
                primaryBtn.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "继续")
                primaryBtn.toolTip = "继续任务"
                primaryBtn.isHidden = false
                cancelBtn.isHidden = false
            case .failed, .cancelled:
                primaryBtn.image = NSImage(systemSymbolName: "arrow.clockwise.circle.fill", accessibilityDescription: "重试")
                primaryBtn.toolTip = "重试任务"
                primaryBtn.isHidden = !task.canRetry
                cancelBtn.isHidden = !task.isPendingAutoRetry
            case .finished:
                primaryBtn.isHidden = true
                cancelBtn.isHidden = true
            }
            return cell
        }

        let cellID = NSUserInterfaceItemIdentifier("task-\(colID)")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView(frame: .zero)
            cell.identifier = cellID
            let label = NSTextField(labelWithString: "")
            label.isBordered = false
            label.isEditable = false
            label.drawsBackground = false
            label.isBezeled = false
            label.font = DesignTokens.fontSmall()
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 6, y: 7, width: 260, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
            cell.textField = label
        }

        switch colID {
        case "kind": cell.textField?.stringValue = task.kind.rawValue
        case "eta": cell.textField?.stringValue = task.etaText
        case "state": cell.textField?.stringValue = task.stateText
        case "time": cell.textField?.stringValue = task.durationText
        default: cell.textField?.stringValue = task.title
        }

        switch task.state {
        case .failed: cell.textField?.textColor = theme.danger
        case .finished: cell.textField?.textColor = theme.inkTertiary
        case .cancelled, .paused: cell.textField?.textColor = theme.warning
        default: cell.textField?.textColor = theme.inkPrimary
        }
        return cell
    }
}

private final class LockedBandwidthLimits: @unchecked Sendable {
    private let lock = NSLock()
    private var uploadKBps = 0
    private var downloadKBps = 0

    var uploadLimitKBps: Int {
        lock.withLock { uploadKBps }
    }

    var downloadLimitKBps: Int {
        lock.withLock { downloadKBps }
    }

    func setUpload(_ value: Int) {
        lock.withLock { uploadKBps = max(0, value) }
    }

    func setDownload(_ value: Int) {
        lock.withLock { downloadKBps = max(0, value) }
    }
}
