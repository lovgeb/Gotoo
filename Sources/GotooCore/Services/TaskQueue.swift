import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers
import os

/// 协作式暂停门控：供本地流式拷贝与批量远程子任务在块/文件边界安全暂停，取消时立即唤醒避免死锁。
public final class TransferPauseGate: @unchecked Sendable {
    private enum AsyncWaitProbe {
        case immediate(Bool)
        case suspend(UInt64)
    }

    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false
    private var nextWaiterID: UInt64 = 0
    private var asyncWaiters: [UInt64: CheckedContinuation<Bool, Never>] = [:]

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
        let shouldContinue = !cancelled
        let waiters = Array(asyncWaiters.values)
        asyncWaiters.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
        for continuation in waiters {
            continuation.resume(returning: shouldContinue)
        }
    }

    public func cancel() {
        condition.lock()
        cancelled = true
        paused = false
        let waiters = Array(asyncWaiters.values)
        asyncWaiters.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
        for continuation in waiters {
            continuation.resume(returning: false)
        }
    }

    public func reset() {
        condition.lock()
        paused = false
        cancelled = false
        let waiters = Array(asyncWaiters.values)
        asyncWaiters.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
        for continuation in waiters {
            continuation.resume(returning: true)
        }
    }

    private func beginAsyncWait(taskCancelled: Bool) -> AsyncWaitProbe {
        condition.lock()
        defer { condition.unlock() }
        if !paused || cancelled {
            return .immediate(!cancelled)
        }
        if taskCancelled {
            return .immediate(false)
        }
        let waiterID = nextWaiterID
        nextWaiterID &+= 1
        return .suspend(waiterID)
    }

    private func registerAsyncWaiter(
        id: UInt64,
        taskCancelled: Bool,
        continuation: CheckedContinuation<Bool, Never>
    ) -> Bool? {
        condition.lock()
        defer { condition.unlock() }
        if cancelled {
            return false
        }
        if !paused {
            return true
        }
        if taskCancelled {
            return false
        }
        asyncWaiters[id] = continuation
        return nil
    }

    private func cancelAsyncWaiter(id: UInt64) -> CheckedContinuation<Bool, Never>? {
        condition.lock()
        defer { condition.unlock() }
        return asyncWaiters.removeValue(forKey: id)
    }

    /// 异步挂起直至恢复、取消或当前任务被取消，避免在暂停期间阻塞 Swift 并发协作线程池；若已取消返回 `false`。
    @discardableResult
    public func waitIfPausedAsync() async -> Bool {
        let waiterID: UInt64
        switch beginAsyncWait(taskCancelled: Task.isCancelled) {
        case .immediate(let shouldContinue):
            return shouldContinue
        case .suspend(let id):
            waiterID = id
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let immediateResult = registerAsyncWaiter(
                    id: waiterID,
                    taskCancelled: Task.isCancelled,
                    continuation: continuation
                ) {
                    continuation.resume(returning: immediateResult)
                }
            }
        } onCancel: {
            cancelAsyncWaiter(id: waiterID)?.resume(returning: false)
        }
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
        case split = "Split"
        case combine = "Combine"

        public var localizedTitle: String {
            switch self {
            case .copy:
                return GotooL10n.text("taskQueue.kind.copy", defaultValue: "Copy")
            case .move:
                return GotooL10n.text("taskQueue.kind.move", defaultValue: "Move")
            case .compress:
                return GotooL10n.text("taskQueue.kind.compress", defaultValue: "Compress")
            case .extract:
                return GotooL10n.text("taskQueue.kind.extract", defaultValue: "Extract")
            case .download:
                return GotooL10n.text("taskQueue.kind.download", defaultValue: "Download")
            case .upload:
                return GotooL10n.text("taskQueue.kind.upload", defaultValue: "Upload")
            case .split:
                return GotooL10n.text("taskQueue.kind.split", defaultValue: "Split")
            case .combine:
                return GotooL10n.text("taskQueue.kind.combine", defaultValue: "Combine")
            }
        }
    }

    public enum CompletionAction: String, CaseIterable, Sendable, Equatable {
        case none
        case playSound
        case requestAttention
        case notifyQueueFinished
        case quitApp
        case sleepSystem

        public var isOneShot: Bool {
            switch self {
            case .quitApp, .sleepSystem:
                return true
            case .none, .playSound, .requestAttention, .notifyQueueFinished:
                return false
            }
        }

        public var localizedTitle: String {
            switch self {
            case .none:
                return GotooL10n.text("taskQueue.completionAction.none", defaultValue: "Do Nothing")
            case .playSound:
                return GotooL10n.text("taskQueue.completionAction.playSound", defaultValue: "Play Sound")
            case .requestAttention:
                return GotooL10n.text("taskQueue.completionAction.requestAttention", defaultValue: "Bounce Dock Icon")
            case .notifyQueueFinished:
                return GotooL10n.text("taskQueue.completionAction.notifyQueueFinished", defaultValue: "Send Notification")
            case .quitApp:
                return GotooL10n.text("taskQueue.completionAction.quitApp", defaultValue: "Quit Gotoo (Once)")
            case .sleepSystem:
                return GotooL10n.text("taskQueue.completionAction.sleepSystem", defaultValue: "Sleep Mac (Once)")
            }
        }
    }

    public enum State: Equatable, Sendable {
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

        public var isClearableFinished: Bool {
            switch self {
            case .finished, .cancelled: return true
            default: return false
            }
        }

        public var isFailed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    public enum ChecksumVerificationStatus: Equatable, Sendable {
        case none
        case verifying
        case verified(algorithm: ChecksumAlgorithm)
        case unverified(reason: String?)
        case mismatch(algorithm: ChecksumAlgorithm, expected: String, actual: String)

        public var badgeLabel: String? {
            switch self {
            case .none:
                return nil
            case .verifying:
                return GotooL10n.text("taskQueue.checksum.badge.verifying", defaultValue: "Verifying…")
            case .verified(let algorithm):
                return String(
                    format: GotooL10n.text("taskQueue.checksum.badge.verifiedFormat", defaultValue: "Verified · %@"),
                    algorithm.displayName
                )
            case .unverified:
                return GotooL10n.text("taskQueue.checksum.badge.unverified", defaultValue: "Unverified")
            case .mismatch:
                return GotooL10n.text("taskQueue.checksum.badge.mismatch", defaultValue: "Mismatch")
            }
        }

        public var badgeSymbolName: String? {
            switch self {
            case .none:
                return nil
            case .verifying:
                return "checkmark.shield"
            case .verified:
                return "checkmark.shield.fill"
            case .unverified:
                return "shield.slash"
            case .mismatch:
                return "exclamationmark.shield.fill"
            }
        }

        public var badgeTooltip: String? {
            switch self {
            case .none:
                return nil
            case .verifying:
                return GotooL10n.text(
                    "taskQueue.checksum.tooltip.verifying",
                    defaultValue: "Verifying file integrity against remote checksum…"
                )
            case .verified(let algorithm):
                return String(
                    format: GotooL10n.text(
                        "taskQueue.checksum.tooltip.verifiedFormat",
                        defaultValue: "Checksum verified using %@"
                    ),
                    algorithm.displayName
                )
            case .unverified(let reason):
                if let reason, !reason.isEmpty {
                    return reason
                }
                return GotooL10n.text(
                    "taskQueue.checksum.tooltip.unverified",
                    defaultValue: "Server does not expose protocol-native checksums"
                )
            case .mismatch(let algorithm, let expected, let actual):
                return String(
                    format: GotooL10n.text(
                        "taskQueue.checksum.mismatchDetailFormat",
                        defaultValue: "Checksum mismatch (%@) — expected %@, actual %@"
                    ),
                    algorithm.displayName,
                    expected,
                    actual
                )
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
            archiveOptions: ArchiveCreationOptions,
            archiveName: String?,
            excludePatterns: [String]?,
            password: String?,
            extractToSeparateSubfolders: Bool
        )
        case remoteSync(work: @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) -> OpResult)
        case remoteAsync(work: @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)
        case split(options: FileSplitCombineService.SplitOptions)
        case combine(options: FileSplitCombineService.CombineOptions)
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
        public let targetServerID: UUID?
        public let serverMaxConcurrent: Int?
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

        private struct LockedState {
            var isCancelled: Bool = false
            var isPaused: Bool = false
            var activeProcess: Process?
            var subprocessPauseMode: SubprocessPauseMode = .signal
            var cancelHook: (() -> Void)?
            var pauseHook: (() -> Void)?
            var resumeHook: (() -> Void)?
            var completedPairs: [(from: URL, to: URL)] = []
            var replacedTrashPairs: [(original: URL, trashed: URL)] = []
            var failedSourceURLs: [URL] = []
            var stagedErrorEntries: [TaskErrorEntry] = []
            var skippedItemCount: Int = 0
            var transferDescriptor: TransferDescriptor?
            var accumulator: TransferAccumulator?
            var checksumVerificationStatus: ChecksumVerificationStatus = .none
            var disableResumeOnNextRetry: Bool = false
            var onStatusRefreshNeeded: (@Sendable () -> Void)?
        }

        private let lockedState = OSAllocatedUnfairLock(uncheckedState: LockedState())
        fileprivate var hasRunningSlot: Bool = false
        fileprivate var workClosure: (@Sendable (TaskItem) -> OpResult)?
        fileprivate var asyncWorkClosure: (@Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)?

        public var isCancelled: Bool {
            get { lockedState.withLockUnchecked { $0.isCancelled } }
            set { lockedState.withLockUnchecked { $0.isCancelled = newValue } }
        }

        public var isPaused: Bool {
            get { lockedState.withLockUnchecked { $0.isPaused } }
            set { lockedState.withLockUnchecked { $0.isPaused = newValue } }
        }

        public var activeProcess: Process? {
            get { lockedState.withLockUnchecked { $0.activeProcess } }
            set { lockedState.withLockUnchecked { $0.activeProcess = newValue } }
        }

        public var subprocessPauseMode: SubprocessPauseMode {
            get { lockedState.withLockUnchecked { $0.subprocessPauseMode } }
            set { lockedState.withLockUnchecked { $0.subprocessPauseMode = newValue } }
        }

        public var cancelHook: (() -> Void)? {
            get { lockedState.withLockUnchecked { $0.cancelHook } }
            set { lockedState.withLockUnchecked { $0.cancelHook = newValue } }
        }

        public var pauseHook: (() -> Void)? {
            get { lockedState.withLockUnchecked { $0.pauseHook } }
            set { lockedState.withLockUnchecked { $0.pauseHook = newValue } }
        }

        public var resumeHook: (() -> Void)? {
            get { lockedState.withLockUnchecked { $0.resumeHook } }
            set { lockedState.withLockUnchecked { $0.resumeHook = newValue } }
        }

        public var completedPairs: [(from: URL, to: URL)] {
            get { lockedState.withLockUnchecked { $0.completedPairs } }
            set { lockedState.withLockUnchecked { $0.completedPairs = newValue } }
        }

        public var replacedTrashPairs: [(original: URL, trashed: URL)] {
            get { lockedState.withLockUnchecked { $0.replacedTrashPairs } }
            set { lockedState.withLockUnchecked { $0.replacedTrashPairs = newValue } }
        }

        public var skippedItemCount: Int {
            get { lockedState.withLockUnchecked { $0.skippedItemCount } }
            set { lockedState.withLockUnchecked { $0.skippedItemCount = max(0, newValue) } }
        }

        public func incrementSkippedCount(by delta: Int = 1) {
            guard delta > 0 else { return }
            lockedState.withLockUnchecked {
                $0.skippedItemCount += delta
            }
        }

        public var failedSourceURLs: [URL] {
            get { lockedState.withLockUnchecked { $0.failedSourceURLs } }
            set { lockedState.withLockUnchecked { $0.failedSourceURLs = newValue } }
        }

        public var stagedErrorEntries: [TaskErrorEntry] {
            get { lockedState.withLockUnchecked { $0.stagedErrorEntries } }
            set { lockedState.withLockUnchecked { $0.stagedErrorEntries = newValue } }
        }

        public var transferDescriptor: TransferDescriptor? {
            get { lockedState.withLockUnchecked { $0.transferDescriptor } }
            set { lockedState.withLockUnchecked { $0.transferDescriptor = newValue } }
        }

        public var accumulator: TransferAccumulator? {
            get { lockedState.withLockUnchecked { $0.accumulator } }
            set { lockedState.withLockUnchecked { $0.accumulator = newValue } }
        }

        public var checksumVerificationStatus: ChecksumVerificationStatus {
            get { lockedState.withLockUnchecked { $0.checksumVerificationStatus } }
            set { lockedState.withLockUnchecked { $0.checksumVerificationStatus = newValue } }
        }

        public var disableResumeOnNextRetry: Bool {
            get { lockedState.withLockUnchecked { $0.disableResumeOnNextRetry } }
            set { lockedState.withLockUnchecked { $0.disableResumeOnNextRetry = newValue } }
        }

        fileprivate var onStatusRefreshNeeded: (@Sendable () -> Void)? {
            get { lockedState.withLockUnchecked { $0.onStatusRefreshNeeded } }
            set { lockedState.withLockUnchecked { $0.onStatusRefreshNeeded = newValue } }
        }

        public func notifyStatusChanged() {
            let callback = onStatusRefreshNeeded
            callback?()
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
            isSessionOnly: Bool = false,
            targetServerID: UUID? = nil,
            serverMaxConcurrent: Int? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.destination = destination
            self.sourceDirectories = sourceDirectories
            self.isRemoteTransfer = isRemoteTransfer
            self.isSilentAutoSaveBack = isSilentAutoSaveBack
            self.isSessionOnly = isSessionOnly
            self.targetServerID = targetServerID
            self.serverMaxConcurrent = serverMaxConcurrent.flatMap { $0 > 0 ? $0 : nil }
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
            // Release captured objects outside the unfair lock so any deinit cannot re-enter.
            let released: LockedState = lockedState.withLockUnchecked { state in
                let old = state
                state.transferDescriptor = nil
                state.activeProcess = nil
                state.cancelHook = nil
                state.pauseHook = nil
                state.resumeHook = nil
                state.completedPairs = []
                state.replacedTrashPairs = []
                state.failedSourceURLs = []
                state.stagedErrorEntries = []
                state.accumulator = nil
                state.onStatusRefreshNeeded = nil
                return old
            }
            _ = released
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
                if checksumVerificationStatus == .verifying {
                    return GotooL10n.text("taskQueue.checksum.state.verifying", defaultValue: "Verifying checksum…")
                }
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

    public static let bandwidthLimitsDidChangeNotification = Notification.Name("Gotoo.TaskQueue.bandwidthLimitsDidChange")

    public var uploadBandwidthLimitKBps: Int = 0 {
        didSet {
            let clamped = max(0, uploadBandwidthLimitKBps)
            if uploadBandwidthLimitKBps != clamped {
                uploadBandwidthLimitKBps = clamped
            }
            if self === Self.shared {
                Self.sharedBandwidthLimits.setUpload(clamped)
                TransferBandwidthLimiter.shared.notifyLimitsChanged()
                if oldValue != clamped {
                    emitChange()
                    NotificationCenter.default.post(name: Self.bandwidthLimitsDidChangeNotification, object: self)
                }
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
                TransferBandwidthLimiter.shared.notifyLimitsChanged()
                if oldValue != clamped {
                    emitChange()
                    NotificationCenter.default.post(name: Self.bandwidthLimitsDidChangeNotification, object: self)
                }
            }
        }
    }

    public var hasActiveSubprocessTransfer: Bool {
        tasks.contains { $0.state.isActive && $0.activeProcess != nil }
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

    public var completionAction: CompletionAction = .none {
        didSet {
            if completionAction != oldValue {
                emitChange()
            }
        }
    }

    /// Injectable hook for deterministic testing of queue completion actions without quitting or sleeping macOS.
    public var completionActionExecutor: ((CompletionAction, Int, Int) -> Void)?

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
    private var batchCompletedCount = 0
    private var batchFailedCount = 0
    private var batchUpdateDepth = 0
    private var pendingBatchPersistJournal = false
    private var pendingBatchEmitChange = false
    private var pendingBatchPump = false
    private var changeListeners: [UUID: () -> Void] = [:]
    private var pendingRetryTasks: [UUID: Task<Void, Never>] = [:]
    public private(set) var persistedSpecsScanCountForTesting = 0
    public var onDestinationUpdated: ((URL) -> Void)?
    public var onTransferCompleted: ((Kind, [(from: URL, to: URL)]) -> Void)?
    public var onTransferCompletedWithReplacements: ((Kind, [(from: URL, to: URL)], [(original: URL, trashed: URL)]) -> Void)?
    public var onTaskFailed: ((TaskItem, String) -> Void)?
    public var onRemoteTransferFinished: ((TaskItem, Bool) -> Void)?

    public init(journalURL: URL? = nil) {
        self.journalURL = journalURL
    }

    /// Groups multiple queue mutations into a re-entrant transaction, deferring
    /// journal persistence, listener notifications, and queue pumping until the
    /// outermost batch completes.
    public func performBatchUpdates<T>(_ body: () throws -> T) rethrows -> T {
        batchUpdateDepth += 1
        defer {
            if batchUpdateDepth == 1 {
                while pendingBatchPump {
                    pendingBatchPump = false
                    pumpNow()
                }
                batchUpdateDepth = 0
                let shouldPersist = pendingBatchPersistJournal
                let shouldEmit = pendingBatchEmitChange
                pendingBatchPersistJournal = false
                pendingBatchEmitChange = false
                if shouldPersist {
                    persistJournalAsync()
                }
                if shouldEmit {
                    emitChange()
                }
            } else {
                batchUpdateDepth -= 1
            }
        }
        return try body()
    }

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
        if batchUpdateDepth > 0 {
            pendingBatchEmitChange = true
            return
        }
        for listener in changeListeners.values {
            listener()
        }
    }

    internal func emitChangeForTesting() {
        emitChange()
    }

    public struct StatusCounts: Equatable, Sendable {
        public let total: Int
        public let active: Int
        public let paused: Int
        public let failed: Int
        public let retryableFailed: Int
        public let finished: Int
        public let cancelled: Int

        public var clearableFinished: Int { finished + cancelled }

        public init(
            total: Int = 0,
            active: Int = 0,
            paused: Int = 0,
            failed: Int = 0,
            retryableFailed: Int = 0,
            finished: Int = 0,
            cancelled: Int = 0
        ) {
            self.total = total
            self.active = active
            self.paused = paused
            self.failed = failed
            self.retryableFailed = retryableFailed
            self.finished = finished
            self.cancelled = cancelled
        }
    }

    public func statusCountsSnapshot() -> StatusCounts {
        var active = 0
        var paused = 0
        var failed = 0
        var retryableFailed = 0
        var finished = 0
        var cancelled = 0
        for task in tasks {
            switch task.state {
            case .waiting, .running:
                active += 1
            case .paused:
                active += 1
                paused += 1
            case .failed:
                failed += 1
                if task.canRetry {
                    retryableFailed += 1
                }
            case .finished:
                finished += 1
            case .cancelled:
                cancelled += 1
            }
        }
        return StatusCounts(
            total: tasks.count,
            active: active,
            paused: paused,
            failed: failed,
            retryableFailed: retryableFailed,
            finished: finished,
            cancelled: cancelled
        )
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
        archiveOptions: ArchiveCreationOptions? = nil,
        archiveName: String? = nil,
        excludePatterns: [String]? = nil,
        password: String? = nil,
        extractToSeparateSubfolders: Bool = true
    ) -> TaskItem {
        let hasArchivePassword = !(password?.isEmpty ?? true)
        let effectiveOptions: ArchiveCreationOptions
        if let archiveOptions {
            effectiveOptions = archiveOptions
        } else {
            let inferredEncryption: ArchiveEncryptionMethod
            if hasArchivePassword {
                switch archiveFormat {
                case .zip: inferredEncryption = .zipCrypto
                case .sevenZ: inferredEncryption = .aes256
                case .tarGz, .tarBz2, .tarXz: inferredEncryption = .none
                }
            } else {
                inferredEncryption = .none
            }
            effectiveOptions = ArchiveCreationOptions(
                format: archiveFormat,
                compressionLevel: .normal,
                encryptionMethod: inferredEncryption,
                encryptFileNames: false,
                splitVolumeSizeMB: nil
            )
        }
        let isPasswordProtectedArchive = hasArchivePassword || (kind == .compress && effectiveOptions.isEncrypted)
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
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            sourceDirectories: sourceDirs,
            isSessionOnly: isPasswordProtectedArchive
        )
        task.transferDescriptor = .localTransfer(
            items: items,
            kind: kind,
            destination: destination,
            conflictPolicy: conflictPolicy,
            archiveOptions: effectiveOptions,
            archiveName: archiveName,
            excludePatterns: excludePatterns,
            password: password,
            extractToSeparateSubfolders: extractToSeparateSubfolders
        )
        if !isPasswordProtectedArchive {
            task.persistedSpec = PersistedTransferSpec(
                id: task.id,
                kind: PersistedTransferKind(kind: kind),
                title: title,
                sourcePaths: items.map(\.url.path),
                destinationPath: destination.path,
                conflictPolicy: PersistedConflictPolicy(policy: conflictPolicy),
                archiveFormat: kind == .compress ? PersistedArchiveFormat(format: effectiveOptions.format) : nil,
                archiveName: archiveName,
                archiveCompressionLevel: kind == .compress ? effectiveOptions.compressionLevel : nil,
                archiveEncryptionMethod: kind == .compress ? effectiveOptions.encryptionMethod : nil,
                archiveEncryptFileNames: kind == .compress ? effectiveOptions.encryptFileNames : nil,
                archiveSplitVolumeSizeMB: kind == .compress ? effectiveOptions.splitVolumeSizeMB : nil,
                extractToSeparateSubfolders: kind == .extract ? extractToSeparateSubfolders : nil,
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
        targetServerID: UUID? = nil,
        serverMaxConcurrent: Int? = nil,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) -> OpResult
    ) -> TaskItem {
        let resolvedServerID = targetServerID ?? persistedSpec?.remoteServerID
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            isRemoteTransfer: true,
            isSilentAutoSaveBack: isSilentAutoSaveBack,
            isSessionOnly: persistedSpec == nil || isSilentAutoSaveBack,
            targetServerID: resolvedServerID,
            serverMaxConcurrent: serverMaxConcurrent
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
        targetServerID: UUID? = nil,
        serverMaxConcurrent: Int? = nil,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult
    ) -> TaskItem {
        let resolvedServerID = targetServerID ?? persistedSpec?.remoteServerID
        let task = TaskItem(
            kind: kind,
            title: title,
            destination: destination,
            isRemoteTransfer: true,
            isSilentAutoSaveBack: isSilentAutoSaveBack,
            isSessionOnly: persistedSpec == nil || isSilentAutoSaveBack,
            targetServerID: resolvedServerID,
            serverMaxConcurrent: serverMaxConcurrent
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

    /// Enqueues a streaming local file split job with live throughput/ETA and cooperative pause/cancel.
    @discardableResult
    public func enqueueSplit(options: FileSplitCombineService.SplitOptions) -> TaskItem {
        let title = String(
            format: GotooL10n.text("taskQueue.split.titleFormat", defaultValue: "Split %@ → %@"),
            options.sourceURL.lastPathComponent,
            options.destinationDirectory.lastPathComponent
        )
        let sourceDirs = options.sourceURL.isFileURL ? [options.sourceURL.deletingLastPathComponent()] : []
        let task = TaskItem(
            kind: .split,
            title: title,
            destination: options.destinationDirectory,
            sourceDirectories: sourceDirs,
            isSessionOnly: true
        )
        task.transferDescriptor = .split(options: options)
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)
        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    /// Enqueues a streaming local file combine job with optional CRC32 verification and cooperative pause/cancel.
    @discardableResult
    public func enqueueCombine(options: FileSplitCombineService.CombineOptions) -> TaskItem {
        let title = String(
            format: GotooL10n.text("taskQueue.combine.titleFormat", defaultValue: "Combine %lld parts → %@"),
            Int64(options.partURLs.count),
            options.outputFileName
        )
        var seenDirs = Set<String>()
        var sourceDirs: [URL] = []
        for url in options.partURLs where url.isFileURL {
            let parent = url.deletingLastPathComponent()
            if seenDirs.insert(parent.standardizedFileURL.path).inserted {
                sourceDirs.append(parent)
            }
        }
        let task = TaskItem(
            kind: .combine,
            title: title,
            destination: options.destinationDirectory,
            sourceDirectories: sourceDirs,
            isSessionOnly: true
        )
        task.transferDescriptor = .combine(options: options)
        prepareExecutionClosures(for: task, overrideLocalURLs: nil)
        tasks.append(task)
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
            let archiveOptions,
            let archiveName,
            let excludePatterns,
            let password,
            let extractToSeparateSubfolders
        ):
            let urls = (overrideLocalURLs?.isEmpty == false) ? (overrideLocalURLs ?? items.map(\.url)) : items.map(\.url)
            task.asyncWorkClosure = nil
            task.workClosure = { [weak self] taskItem in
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
                    let ext = archiveOptions.format.fileExtension
                    let rawFileName = baseName.hasSuffix(".\(ext)") ? baseName : "\(baseName).\(ext)"
                    let archiveURL = FileService.uniqueTarget(destination, rawFileName)
                    let res = FileService.compress(
                        items,
                        to: archiveURL,
                        options: archiveOptions,
                        excludePatterns: excludePatterns,
                        password: password,
                        processHandler: { proc in
                            taskItem.activeProcess = proc
                            if taskItem.isCancelled {
                                if proc.isRunning {
                                    proc.terminate()
                                }
                            } else if taskItem.isPaused && proc.isRunning && proc.processIdentifier > 0 {
                                _ = kill(proc.processIdentifier, SIGSTOP)
                            }
                        }
                    )
                    if case .success = res {
                        let sourceRef = items.first?.url ?? destination
                        let generated = FileService.generatedArchiveOutputURLs(for: archiveURL, options: archiveOptions)
                        let outputs = generated.isEmpty ? [archiveURL] : generated
                        taskItem.completedPairs = outputs.map { (from: sourceRef, to: $0) }
                    }
                    return res
                case .extract:
                    let archives = items.filter { $0.isArchive && !$0.isRemote && $0.url.isFileURL }
                    guard !archives.isEmpty else { return .success(()) }
                    let totalCount = Double(archives.count)
                    var extractedPairs: [(from: URL, to: URL)] = []
                    var failures: [String] = []
                    var failedEntries: [TaskErrorEntry] = []

                    for (index, archive) in archives.enumerated() {
                        if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                            taskItem.completedPairs = extractedPairs
                            taskItem.stagedErrorEntries = failedEntries
                            return .failure(
                                FileOpError(
                                    message: GotooL10n.text("taskQueue.error.cancelled", defaultValue: "Task cancelled")
                                )
                            )
                        }
                        let startProgress = Double(index) / totalCount
                        let detail = "\(index + 1)/\(archives.count) · \(archive.name)"
                        Task { @MainActor [weak self, weak taskItem] in
                            guard let taskItem, case .running = taskItem.state else { return }
                            taskItem.progress = startProgress
                            taskItem.detailText = detail
                            self?.emitChange()
                        }
                        guard FileManager.default.fileExists(atPath: archive.url.path) else {
                            let msg = String(
                                format: GotooL10n.text("taskQueue.error.missingSourceFile", defaultValue: "Source path no longer exists: %@"),
                                archive.name
                            )
                            failures.append(archives.count == 1 ? msg : "\(archive.name): \(msg)")
                            failedEntries.append(TaskErrorEntry(itemName: archive.name, sourcePath: archive.url.path, message: msg))
                            let doneProgress = Double(index + 1) / totalCount
                            Task { @MainActor [weak self, weak taskItem] in
                                guard let taskItem, case .running = taskItem.state else { return }
                                taskItem.progress = doneProgress
                                self?.emitChange()
                            }
                            continue
                        }
                        let targetDir: URL
                        if extractToSeparateSubfolders {
                            let stem = Self.stripArchiveExtensions(archive.name)
                            targetDir = FileService.uniqueTarget(destination, stem)
                        } else {
                            targetDir = destination
                        }
                        let res = FileService.extract(
                            archive,
                            to: targetDir,
                            password: password,
                            processHandler: { proc in
                                taskItem.activeProcess = proc
                                if taskItem.isCancelled {
                                    if proc.isRunning {
                                        proc.terminate()
                                    }
                                } else if taskItem.isPaused && proc.isRunning && proc.processIdentifier > 0 {
                                    _ = kill(proc.processIdentifier, SIGSTOP)
                                }
                            }
                        )
                        taskItem.activeProcess = nil
                        if taskItem.isCancelled {
                            taskItem.completedPairs = extractedPairs
                            taskItem.stagedErrorEntries = failedEntries
                            return .failure(
                                FileOpError(
                                    message: GotooL10n.text("taskQueue.error.cancelled", defaultValue: "Task cancelled")
                                )
                            )
                        }
                        switch res {
                        case .success:
                            extractedPairs.append((from: archive.url, to: targetDir))
                        case .failure(let err):
                            failures.append(archives.count == 1 ? err.message : "\(archive.name): \(err.message)")
                            failedEntries.append(
                                TaskErrorEntry(itemName: archive.name, sourcePath: archive.url.path, message: err.message)
                            )
                        }
                        let doneProgress = Double(index + 1) / totalCount
                        Task { @MainActor [weak self, weak taskItem] in
                            guard let taskItem, case .running = taskItem.state else { return }
                            taskItem.progress = doneProgress
                            self?.emitChange()
                        }
                    }

                    taskItem.completedPairs = extractedPairs
                    taskItem.stagedErrorEntries = failedEntries
                    return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
                case .download, .upload, .split, .combine:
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
        case .split(let options):
            task.asyncWorkClosure = nil
            task.workClosure = { [weak self] taskItem in
                let report = Self.makeProgressReporter(queue: self, task: taskItem)
                let res = FileSplitCombineService.split(
                    options: options,
                    pauseGate: taskItem.pauseGate,
                    progress: { done, total in
                        let ratio = total > 0 ? min(1.0, Double(done) / Double(total)) : 1.0
                        report(ratio, done, total)
                    }
                )
                switch res {
                case .success(let splitResult):
                    var outputs = splitResult.partURLs
                    if let crcURL = splitResult.crcFileURL {
                        outputs.append(crcURL)
                    }
                    taskItem.completedPairs = outputs.map { (from: options.sourceURL, to: $0) }
                    return .success(())
                case .failure(let err):
                    return .failure(err)
                }
            }
        case .combine(let options):
            task.asyncWorkClosure = nil
            task.workClosure = { [weak self] taskItem in
                let report = Self.makeProgressReporter(queue: self, task: taskItem)
                let res = FileSplitCombineService.combine(
                    options: options,
                    pauseGate: taskItem.pauseGate,
                    progress: { done, total in
                        let ratio = total > 0 ? min(1.0, Double(done) / Double(total)) : 1.0
                        report(ratio, done, total)
                    }
                )
                switch res {
                case .success(let combineResult):
                    let sourceRef = options.partURLs.first ?? options.destinationDirectory
                    taskItem.completedPairs = [(from: sourceRef, to: combineResult.outputURL)]
                    return .success(())
                case .failure(let err):
                    return .failure(err)
                }
            }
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

    private final class LockedSkipCounter: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: 0)

        func increment() {
            value.withLock { $0 += 1 }
        }

        var count: Int {
            value.withLock { $0 }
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
        var sameVolumeFlags: [Bool] = []
        sameVolumeFlags.reserveCapacity(urls.count)
        var precomputedFallbackBytes: Int64 = 0
        var urlsNeedingByteSize: [URL] = []

        for url in urls {
            guard isMove && FileService.areOnSameVolume(url, destination) else {
                sameVolumeFlags.append(false)
                urlsNeedingByteSize.append(url)
                continue
            }
            if conflictPolicy == .merge {
                let candidate = destination.appendingPathComponent(url.lastPathComponent)
                if FileService.isRealDirectory(url) && FileService.isRealDirectory(candidate) {
                    sameVolumeFlags.append(false)
                    urlsNeedingByteSize.append(url)
                    continue
                }
            }
            if !activeSkipRules.isEmpty && FileService.isRealDirectory(url) {
                let inspection = TransferSkipRuleEngine.inspectDirectoryForMove(at: url, rules: activeSkipRules)
                if inspection.containsSkippedItem {
                    sameVolumeFlags.append(false)
                    precomputedFallbackBytes += max(0, inspection.nonSkippedBytes)
                    continue
                }
            }
            sameVolumeFlags.append(true)
        }
        let extraBytes: Int64 = urlsNeedingByteSize.isEmpty ? 0 : max(0, FileService.totalByteSize(of: urlsNeedingByteSize))
        let totalBytes: Int64 = precomputedFallbackBytes + extraBytes
        let totalCount = Double(urls.count)
        let acc = task?.accumulator ?? TransferAccumulator()
        var transferred: [(from: URL, to: URL)] = []
        var replacedTrashPairs: [(original: URL, trashed: URL)] = []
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
                task.replacedTrashPairs = replacedTrashPairs
                return .failure(FileOpError(message: "任务已取消"))
            }
            if let task, task.isCancelled {
                task.completedPairs = transferred
                task.replacedTrashPairs = replacedTrashPairs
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
            let candidate = destination.appendingPathComponent(fileName)
            let effectivePolicy: ConflictPolicy =
                FileService.itemExistsAtPath(candidate.path, fm: fm)
                ? ConditionalConflictEvaluator.resolve(policy: conflictPolicy, sourceURL: src, existingURL: candidate)
                : conflictPolicy
            let target: URL
            var shouldMergeDirectories = false
            if !isMove && isSameParent {
                target = FileService.uniqueCopyName(destination, fileName, fm)
            } else if effectivePolicy == .merge {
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
            } else if let resolved = FileService.resolveTarget(
                destination: destination,
                name: fileName,
                policy: effectivePolicy,
                source: src,
                fm: fm
            ) {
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
                    } else if (effectivePolicy == .overwrite || effectivePolicy == .resume) && FileService.itemExistsAtPath(target.path, fm: fm) {
                        let trashedPair = try FileService.performTrashBackedOverwrite(
                            at: target,
                            fm: fm,
                            rollbackStaged: { staged in
                                try? fm.moveItem(at: staged, to: src)
                            },
                            stageItem: { tempURL in
                                try fm.moveItem(at: src, to: tempURL)
                            }
                        )
                        if let trashedPair {
                            replacedTrashPairs.append(trashedPair)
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
                let itemReplacedCollector = OSAllocatedUnfairLock<[(original: URL, trashed: URL)]>(initialState: [])
                let onReplacedTarget: @Sendable ((original: URL, trashed: URL)) -> Void = { pair in
                    itemReplacedCollector.withLock { $0.append(pair) }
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
                        onReplacedTarget: onReplacedTarget,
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
                        onReplacedTarget: onReplacedTarget,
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
                    let itemReplaced = itemReplacedCollector.withLock { $0 }
                    if !itemReplaced.isEmpty {
                        replacedTrashPairs.append(contentsOf: itemReplaced)
                    }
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
        task?.replacedTrashPairs = replacedTrashPairs
        task?.stagedErrorEntries = failedEntries
        task?.failedSourceURLs = failedURLs
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    /// 核心调度泵：空位存在时自动启动队列里的下一个 `.waiting` 任务。
    public func pump() {
        if batchUpdateDepth > 0 {
            pendingBatchPump = true
            return
        }
        pumpNow()
    }

    private func activeCount(forServerID serverID: UUID) -> Int {
        tasks.reduce(0) { count, item in
            guard item.hasRunningSlot, item.targetServerID == serverID else { return count }
            return count + 1
        }
    }

    private func canStart(_ task: TaskItem) -> Bool {
        guard case .waiting = task.state else { return false }
        guard let serverID = task.targetServerID else { return true }
        let active = activeCount(forServerID: serverID)
        var effectiveCap = task.serverMaxConcurrent
        for running in tasks where running.hasRunningSlot && running.targetServerID == serverID {
            if let cap = running.serverMaxConcurrent {
                effectiveCap = effectiveCap.map { min($0, cap) } ?? cap
            }
        }
        if let cap = effectiveCap, cap > 0 {
            return active < cap
        }
        return true
    }

    private func pumpNow() {
        while runningCount < maxConcurrent,
            let next = tasks.first(where: { canStart($0) })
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
        task.onStatusRefreshNeeded = { [weak self] in
            Task { @MainActor [weak self] in
                self?.emitChange()
            }
        }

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
        task.onStatusRefreshNeeded = nil
        task.isPaused = false
        task.etaSeconds = nil
        task.finishedAt = now

        if task.isCancelled {
            cancelPendingAutoRetry(for: task.id)
            task.checksumVerificationStatus = .none
            task.state = .cancelled
            task.detailText = "已取消"
        } else {
            switch result {
            case .success:
                cancelPendingAutoRetry(for: task.id)
                task.disableResumeOnNextRetry = false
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
                let replacedTrash = task.replacedTrashPairs
                task.completedPairs = []
                task.replacedTrashPairs = []
                if !pairs.isEmpty
                    && (task.kind == .move || task.kind == .copy || task.kind == .compress || task.kind == .extract
                        || task.kind == .split || task.kind == .combine)
                {
                    onTransferCompleted?(task.kind, pairs)
                    onTransferCompletedWithReplacements?(task.kind, pairs, replacedTrash)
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
                if !task.isSilentAutoSaveBack {
                    batchCompletedCount += 1
                }
            case .failure(let err):
                let pairs = task.completedPairs
                let replacedTrash = task.replacedTrashPairs
                task.completedPairs = []
                task.replacedTrashPairs = []
                if !pairs.isEmpty && (task.kind == .move || task.kind == .copy || task.kind == .extract) {
                    onTransferCompleted?(task.kind, pairs)
                    onTransferCompletedWithReplacements?(task.kind, pairs, replacedTrash)
                }
                let staged = task.stagedErrorEntries
                if !staged.isEmpty {
                    task.errorEntries = staged
                } else {
                    task.errorEntries = [TaskErrorEntry(itemName: task.title, sourcePath: nil, message: err.message, timestamp: now)]
                }
                task.stagedErrorEntries = []
                if task.disableResumeOnNextRetry {
                    task.persistedSpec?.resumeExisting = false
                }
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
                    if !task.isSilentAutoSaveBack {
                        batchFailedCount += 1
                    }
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
        if activeCount == 0 && pendingRetryTasks.isEmpty {
            let completedCount = batchCompletedCount
            let failedCount = batchFailedCount
            batchCompletedCount = 0
            batchFailedCount = 0
            if !task.isCancelled && completedCount + failedCount > 0 {
                handleQueueDrained(completedCount: completedCount, failedCount: failedCount)
            }
        }
    }

    private func handleQueueDrained(completedCount: Int, failedCount: Int) {
        let action = completionAction
        guard action != .none else { return }
        if action.isOneShot {
            completionAction = .none
            persistJournalSync()
        }
        if let executor = completionActionExecutor {
            executor(action, completedCount, failedCount)
            return
        }
        executeDefaultCompletionAction(action, completedCount: completedCount, failedCount: failedCount)
    }

    private func executeDefaultCompletionAction(_ action: CompletionAction, completedCount: Int, failedCount: Int) {
        switch action {
        case .none:
            break
        case .playSound:
            if let sound = NSSound(named: NSSound.Name("Glass")) {
                sound.play()
            } else {
                NSSound.beep()
            }
        case .requestAttention:
            NSApp?.requestUserAttention(.informationalRequest)
        case .notifyQueueFinished:
            notificationService.notifyQueueDrained(completedCount: completedCount, failedCount: failedCount)
        case .quitApp:
            NSApp?.terminate(nil)
        case .sleepSystem:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["sleepnow"]
            try? process.run()
        }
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
        persistedSpecsScanCountForTesting += 1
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
        if batchUpdateDepth > 0 {
            pendingBatchPersistJournal = true
            return
        }
        let specs = currentPersistedSpecs()
        TransferJournalStore.saveAsync(specs, to: journalURL)
    }

    @discardableResult
    public func persistJournalSync() -> Bool {
        pendingBatchPersistJournal = false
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
                archiveOptions: spec.resolvedArchiveCreationOptions,
                archiveName: spec.archiveName,
                excludePatterns: spec.excludePatterns,
                password: nil,
                extractToSeparateSubfolders: spec.extractToSeparateSubfolders ?? true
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
                return await Self.executeRehydratedServerTransfer(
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
                    let backend = await MainActor.run { cloudService.backend(for: account.provider) }
                    return await backend.downloadFile(
                        account: account,
                        fileID: fileID,
                        filename: filename,
                        mimeType: spec.remoteMimeType,
                        to: destination,
                        onProgress: report,
                        onTaskCreated: onTask
                    )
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
                    let backend = await MainActor.run { cloudService.backend(for: account.provider) }
                    let res = await backend.uploadFile(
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

    private nonisolated static func executeRehydratedServerTransfer(
        spec: PersistedTransferSpec,
        targetKind: PersistedRemoteTargetKind,
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskItem,
        report: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        if targetKind == .serverDownload {
            guard let remotePath = spec.remoteSourcePaths.first, !remotePath.isEmpty else {
                return .failure(FileOpError(message: GotooL10n.text("taskQueue.error.missingRemoteSource", defaultValue: "Remote source path is missing.")))
            }
            let localDest = URL(fileURLWithPath: spec.destinationPath)
            let effectiveResume = spec.resumeExisting && !spec.isRemoteDirectory && !taskItem.disableResumeOnNextRetry
            let downloadResult: OpResult
            switch config.kind {
            case .webdav:
                downloadResult = await NetworkService.downloadWebDAVStreamingAsync(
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
                downloadResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.downloadSFTP(
                        config: config,
                        remotePath: remotePath,
                        to: localDest,
                        isDirectory: spec.isRemoteDirectory,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        resumeExisting: effectiveResume,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: report,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
            case .ftp:
                if spec.isRemoteDirectory {
                    downloadResult = await NetworkService.downloadFTPDirectory(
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
                } else {
                    downloadResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                        NetworkService.downloadFTP(
                            config: config,
                            remotePath: remotePath,
                            to: localDest,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            resumeExisting: effectiveResume,
                            isCancelled: { taskItem.isCancelled },
                            isPaused: { taskItem.isPaused },
                            waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                            onProgress: report,
                            onProcessCreated: { proc in
                                taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                            }
                        )
                    }
                }
            case .s3:
                return await NetworkService.downloadS3(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: localDest,
                    onProgress: report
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
            guard case .success = downloadResult else {
                return downloadResult
            }
            let verifyItems = await BlockingIOExecutor.run(qos: .userInitiated) {
                TransferChecksumVerifier.collectVerificationItems(localURL: localDest, remotePath: remotePath)
            }
            return await TransferChecksumVerifier.verify(
                items: verifyItems,
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                direction: .download,
                taskItem: taskItem,
                cancellationMessage: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
            )
        }

        // Server upload
        let localURLs = spec.sourcePaths.map { URL(fileURLWithPath: $0) }
        guard !localURLs.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("taskQueue.error.missingSourcePaths", defaultValue: "Source file paths are missing.")))
        }
        let remoteParent = spec.remoteDestinationPath ?? config.basePath
        let effectiveUploadResume = spec.resumeExisting && !taskItem.disableResumeOnNextRetry
        var failures: [String] = []
        var entries: [TaskErrorEntry] = []
        var uploadedPairs: [(localURL: URL, remotePath: String)] = []
        for (idx, localURL) in localURLs.enumerated() {
            if !(await taskItem.pauseGate.waitIfPausedAsync()) || taskItem.isCancelled {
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
                res = await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.uploadSFTP(
                        localURL: localURL,
                        config: config,
                        remotePath: targetRemotePath,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        resumeExisting: effectiveUploadResume,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: report,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
            case .webdav:
                res = await NetworkService.uploadWebDAVStreamingAsync(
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
                res = await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.uploadFTP(
                        localURL: localURL,
                        config: config,
                        remotePath: targetRemotePath,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        resumeExisting: effectiveUploadResume,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: report,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
            case .s3:
                res = await NetworkService.uploadS3(
                    localURL: localURL,
                    config: config,
                    remotePath: targetRemotePath,
                    password: password,
                    onProgress: report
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
            } else {
                uploadedPairs.append((localURL: localURL, remotePath: targetRemotePath))
            }
        }
        taskItem.stagedErrorEntries = entries
        guard failures.isEmpty else {
            return .failure(FileOpError(message: failures.joined(separator: "\n")))
        }
        if TransferChecksumVerifier.shouldVerify(config: config), !uploadedPairs.isEmpty {
            let pairsSnapshot = uploadedPairs
            let verifyItems = await BlockingIOExecutor.run(qos: .userInitiated) {
                pairsSnapshot.flatMap {
                    TransferChecksumVerifier.collectVerificationItems(localURL: $0.localURL, remotePath: $0.remotePath)
                }
            }
            return await TransferChecksumVerifier.verify(
                items: verifyItems,
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                direction: .upload,
                taskItem: taskItem,
                cancellationMessage: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
            )
        }
        return .success(())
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
            "checksum mismatch",
            // Localized transient network / integrity keywords (timeout, reset, disconnect,
            // network, temporary, retry, unreachable, rate limit, checksum mismatch)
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
            "\u{6821}\u{9A8C}\u{548C}\u{4E0D}\u{5339}\u{914D}",
        ]
        return transientIndicators.contains(where: { lower.contains($0) })
    }

    @discardableResult
    private func scheduleAutoRetryIfEligible(for task: TaskItem, errorMessage: String) -> Bool {
        cancelPendingAutoRetry(for: task.id)
        guard task.isRemoteTransfer || task.kind == .download || task.kind == .upload else { return false }
        guard task.canRetry, !task.isCancelled else { return false }
        guard autoRetryMaxAttempts > 0, task.retryCount < autoRetryMaxAttempts else { return false }
        let isChecksumMismatch: Bool
        if case .mismatch = task.checksumVerificationStatus {
            isChecksumMismatch = true
        } else {
            isChecksumMismatch = false
        }
        guard isChecksumMismatch || Self.isTransientRemoteError(errorMessage) else { return false }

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
        performBatchUpdates {
            for task in tasks {
                switch task.state {
                case .running, .waiting:
                    pause(task)
                default:
                    break
                }
            }
        }
    }

    public func resumeAll() {
        performBatchUpdates {
            for task in tasks {
                if case .paused = task.state {
                    resume(task)
                }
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
        task.replacedTrashPairs = []
        task.failedSourceURLs = []
        task.checksumVerificationStatus = .none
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
        performBatchUpdates {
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
        if activeCount == 0 && pendingRetryTasks.isEmpty {
            batchCompletedCount = 0
            batchFailedCount = 0
        }
    }

    public func cancelAll() {
        batchCompletedCount = 0
        batchFailedCount = 0
        performBatchUpdates {
            for task in tasks where task.state.isActive || pendingRetryTasks[task.id] != nil {
                cancel(task)
            }
        }
    }

    public func clearFinished() {
        var didRemove = false
        for task in tasks where task.state.isClearableFinished {
            didRemove = true
            cancelPendingAutoRetry(for: task.id)
            task.releaseRetainedPayloads()
        }
        guard didRemove else { return }
        tasks.removeAll { $0.state.isClearableFinished }
        persistJournalAsync()
        emitChange()
    }

    @discardableResult
    public func clearFailed() -> Int {
        var removedCount = 0
        for task in tasks where task.state.isFailed {
            removedCount += 1
            cancelPendingAutoRetry(for: task.id)
            task.releaseRetainedPayloads()
        }
        guard removedCount > 0 else { return 0 }
        tasks.removeAll { $0.state.isFailed }
        if activeCount == 0 && pendingRetryTasks.isEmpty {
            batchCompletedCount = 0
            batchFailedCount = 0
        }
        persistJournalAsync()
        emitChange()
        return removedCount
    }

    @discardableResult
    public func confirmAndClearFailed(in hostWindow: NSWindow?) async -> Bool {
        let failedTasks = tasks.filter { $0.state.isFailed }
        let failedCount = failedTasks.count
        guard failedCount > 0 else { return false }

        let pendingAutoRetryCount = failedTasks.reduce(0) { count, task in
            count + ((task.isPendingAutoRetry || pendingRetryTasks[task.id] != nil) ? 1 : 0)
        }
        let title = GotooL10n.text(
            "taskQueue.clearFailed.confirmTitle",
            defaultValue: "Clear Failed Transfers?"
        )
        let message: String
        if pendingAutoRetryCount > 0 {
            message = String(
                format: GotooL10n.text(
                    "taskQueue.clearFailed.confirmMessageWithRetryFormat",
                    defaultValue: "This will remove %lld failed transfer(s), discard their error logs, and cancel %lld pending auto-retry(s)."
                ),
                Int64(failedCount),
                Int64(pendingAutoRetryCount)
            )
        } else {
            message = String(
                format: GotooL10n.text(
                    "taskQueue.clearFailed.confirmMessageFormat",
                    defaultValue: "This will remove %lld failed transfer(s) and discard their error logs and retry state."
                ),
                Int64(failedCount)
            )
        }
        let confirmTitle = GotooL10n.text(
            "taskQueue.clearFailed.confirmButton",
            defaultValue: "Clear Failed"
        )
        let cancelTitle = GotooL10n.text("common.cancel", defaultValue: "Cancel")

        let confirmed = await WindowSheetCoordinator.confirm(
            in: hostWindow,
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            style: .warning,
            isDestructive: true
        )
        guard confirmed else { return false }
        return clearFailed() > 0
    }
}

/// 任务列表窗口（带进度条、ETA、暂停/继续/重试/取消操作与可折叠错误详情抽屉）。
@MainActor
public final class TaskListWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            speedLimitPopoverPresenter.announcementService = announcementService
        }
    }

    private let queue: TaskQueue
    private let listCard = GotooCardView(frame: .zero)
    private let listScrollView = NSScrollView(frame: .zero)
    private let table = GotooAccessibleTableView(frame: .zero)
    private let emptyStateView = NSView(frame: .zero)
    private let emptyIconView = NSImageView(frame: .zero)
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let errorDrawerCard = GotooCardView(frame: .zero)
    private let errorHeaderLabel = NSTextField(labelWithString: "")
    private let copyFeedbackLabel = NSTextField(labelWithString: "")
    private let copyErrorsButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.copyErrors", defaultValue: "Copy Errors"),
        style: .neutral
    )
    private let closeDrawerButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.closeDrawer", defaultValue: "Hide"),
        style: .ghost
    )
    private let errorScrollView = NSScrollView(frame: .zero)
    private let errorTextView = NSTextView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let completionActionLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let completionActionPopUp = GotooPopUpButton(frame: .zero)
    private lazy var footerButtonsContainer = FooterButtonWrapContainerView(
        buttons: [speedLimitButton, exportLogsButton, retryFailedButton, pauseAllButton, stopAllButton, clearFailedButton, clearButton]
    )
    private let speedLimitButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.speedLimit.buttonUnlimited", defaultValue: "Speed"),
        symbol: "speedometer",
        style: .neutral
    )
    private let speedLimitPopoverPresenter = TransferSpeedLimitPopoverPresenter()
    private let exportLogsButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.exportLogs", defaultValue: "Export Logs"),
        style: .neutral
    )
    private let retryFailedButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.retryAllFailed", defaultValue: "Retry All Failed"),
        style: .neutral
    )
    private let pauseAllButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.pauseAll", defaultValue: "Pause All"),
        style: .neutral
    )
    private let stopAllButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.stopAll", defaultValue: "Stop All"),
        style: .destructive
    )
    private let clearFailedButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.clearFailed", defaultValue: "Clear Failed"),
        style: .destructive
    )
    private let clearButton = GotooPillButton(
        title: GotooL10n.text("taskQueue.button.clearFinished", defaultValue: "Clear Finished"),
        style: .neutral
    )
    private struct RowRenderSnapshot: Equatable {
        let id: UUID
        let kind: TaskQueue.Kind
        let title: String
        let progress: Double
        let etaText: String
        let stateText: String
        let durationText: String
        let state: TaskQueue.State
        let canRetry: Bool
        let isPendingAutoRetry: Bool
        let checksumVerificationStatus: TaskQueue.ChecksumVerificationStatus

        init(task: TaskQueue.TaskItem) {
            self.id = task.id
            self.kind = task.kind
            self.title = task.title
            self.progress = task.progress
            self.etaText = task.etaText
            self.stateText = task.stateText
            self.durationText = task.durationText
            self.state = task.state
            self.canRetry = task.canRetry
            self.isPendingAutoRetry = task.isPendingAutoRetry
            self.checksumVerificationStatus = task.checksumVerificationStatus
        }

        private var textColorGroup: Int {
            switch state {
            case .failed: return 0
            case .finished: return 1
            case .cancelled, .paused: return 2
            case .waiting, .running: return 3
            }
        }

        private var isRunningState: Bool {
            if case .running = state { return true }
            return false
        }

        func changedColumnIdentifiers(comparedTo other: RowRenderSnapshot) -> Set<String> {
            guard self != other else { return [] }
            var changed: Set<String> = []
            let colorChanged = textColorGroup != other.textColorGroup
            if kind != other.kind || colorChanged {
                changed.insert("kind")
            }
            if title != other.title || colorChanged {
                changed.insert("title")
            }
            if progress != other.progress || isRunningState != other.isRunningState {
                changed.insert("progress")
            }
            if etaText != other.etaText || colorChanged {
                changed.insert("eta")
            }
            if stateText != other.stateText || colorChanged || checksumVerificationStatus != other.checksumVerificationStatus {
                changed.insert("state")
            }
            if durationText != other.durationText || colorChanged {
                changed.insert("time")
            }
            if state != other.state || canRetry != other.canRetry || isPendingAutoRetry != other.isPendingAutoRetry {
                changed.insert("action")
            }
            return changed
        }
    }

    private struct FooterRenderSnapshot: Equatable {
        let counts: TaskQueue.StatusCounts
        let maxConcurrent: Int
        let completionAction: TaskQueue.CompletionAction
        let uploadBandwidthLimitKBps: Int
        let downloadBandwidthLimitKBps: Int
        let hasActiveSubprocessTransfer: Bool
    }

    private let minimumRefreshInterval: Duration
    private var activeExportPanel: NSSavePanel?
    private var selectedExportFormat: TransferLogExportFormat = .log
    private var listenerID: UUID?
    private var isErrorDrawerVisible = false
    private var selectedTaskID: UUID?
    private var dismissedErrorTaskID: UUID?
    private var lastRenderedTaskIDs: [UUID] = []
    private var lastRenderedRowSnapshots: [RowRenderSnapshot] = []
    private var lastRenderedFooterSnapshot: FooterRenderSnapshot?
    private var isRestoringSelection = false
    private var needsRefresh = false
    private var pendingRefreshTask: Task<Void, Never>?
    private var lastRefreshTime: ContinuousClock.Instant?
    private var copyFeedbackResetWork: AccessibilityScheduledWork?
    private var footerButtonHeightConstraints: [NSLayoutConstraint] = []
    private var footerButtonsHeightConstraint: NSLayoutConstraint?
    private var completionActionPopUpWidthConstraint: NSLayoutConstraint?
    private var drawerButtonHeightConstraints: [NSLayoutConstraint] = []

    public init(queue: TaskQueue = .shared, minimumRefreshInterval: Duration = .milliseconds(150)) {
        self.queue = queue
        self.minimumRefreshInterval = max(.zero, minimumRefreshInterval)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 440),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = GotooL10n.text("taskQueue.window.title", defaultValue: "Transfer Queue")
        window.isReleasedWhenClosed = false
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        window.minSize = NSSize(width: 740, height: 300)
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
        rebuildKeyViewLoop()
        listenerID = queue.addChangeListener { [weak self] in
            self?.scheduleRefresh()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        pendingRefreshTask?.cancel()
        if let id = listenerID {
            let queue = self.queue
            Task { @MainActor in
                queue.removeChangeListener(id)
            }
        }
    }

    public private(set) var refreshCountForTesting = 0
    public private(set) var partialTableReloadCountForTesting = 0
    public private(set) var fullTableReloadCountForTesting = 0
    public private(set) var footerUpdateCountForTesting = 0
    public private(set) var lastReloadedRowIndexesForTesting = IndexSet()
    public private(set) var lastReloadedColumnIndexesForTesting = IndexSet()

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if needsRefresh {
            refresh()
        }
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        if needsRefresh {
            refresh()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        cancelPendingRefresh()
        lastRefreshTime = nil
    }

    public func windowDidResize(_ notification: Notification) {
        layoutPanels()
    }

    private func cancelPendingRefresh() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
    }

    private func scheduleRefresh() {
        needsRefresh = true
        guard window?.isVisible == true else {
            cancelPendingRefresh()
            return
        }
        guard pendingRefreshTask == nil else { return }

        let delay: Duration
        if let lastRefreshTime {
            let elapsed = lastRefreshTime.duration(to: ContinuousClock.now)
            delay = elapsed < minimumRefreshInterval ? (minimumRefreshInterval - elapsed) : .zero
        } else {
            delay = .zero
        }

        pendingRefreshTask = Task { @MainActor [weak self] in
            if delay > .zero {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
            }
            guard let self else { return }
            self.pendingRefreshTask = nil
            guard !Task.isCancelled, self.window?.isVisible == true, self.needsRefresh else { return }
            self.refresh()
        }
    }

    private func flushScheduledRefreshIfNeeded() {
        if needsRefresh || pendingRefreshTask != nil {
            refresh()
        }
    }

    public var isErrorDrawerVisibleForTesting: Bool { isErrorDrawerVisible }
    public var selectedErrorDrawerTextForTesting: String { errorTextView.string }
    public var tableColumnIdentifiersForTesting: [String] { table.tableColumns.map(\.identifier.rawValue) }
    public var isRetryAllFailedEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return retryFailedButton.isEnabled
    }
    public var isExportLogsEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return exportLogsButton.isEnabled
    }
    public var isEmptyStateVisibleForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return !emptyStateView.isHidden
    }
    public var isPauseAllEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return pauseAllButton.isEnabled
    }
    public var isStopAllEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return stopAllButton.isEnabled
    }
    public var isClearFinishedEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return clearButton.isEnabled
    }
    public var isClearFailedVisibleForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return !clearFailedButton.isHidden
    }
    public var isClearFailedEnabledForTesting: Bool {
        flushScheduledRefreshIfNeeded()
        return clearFailedButton.isEnabled
    }
    public var tableRowHeightForTesting: CGFloat { table.rowHeight }
    public var isCopyFeedbackVisibleForTesting: Bool { !copyFeedbackLabel.isHidden }
    public var copyFeedbackTextForTesting: String { copyFeedbackLabel.stringValue }
    public func stateBadgeTextForTesting(atRow row: Int) -> String? {
        flushScheduledRefreshIfNeeded()
        guard let colIdx = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "state" }),
            let cell = tableView(table, viewFor: table.tableColumns[colIdx], row: row) as? TaskStateCellView
        else {
            return nil
        }
        return cell.verificationBadgeTextForTesting
    }
    public var tableColumnTitlesForTesting: [String] { table.tableColumns.map(\.title) }
    public var footerButtonTitlesForTesting: [String] {
        [exportLogsButton, retryFailedButton, pauseAllButton, stopAllButton, clearFailedButton, clearButton]
            .filter { !$0.isHidden }
            .map(\.title)
    }
    public var completionActionLabelTextForTesting: String { completionActionLabel.stringValue }
    public var completionActionTitlesForTesting: [String] { completionActionPopUp.items }
    public var selectedCompletionActionForTesting: TaskQueue.CompletionAction? {
        flushScheduledRefreshIfNeeded()
        return completionActionPopUp.selectedCase(from: TaskQueue.CompletionAction.allCases)
    }
    public var completionActionPopUpForTesting: GotooPopUpButton { completionActionPopUp }

    public func selectCompletionActionForTesting(_ action: TaskQueue.CompletionAction) {
        guard let idx = TaskQueue.CompletionAction.allCases.firstIndex(of: action) else { return }
        completionActionPopUp.selectItem(at: idx)
        completionActionPopUp.onSelect?(idx, action.localizedTitle)
    }
    public var speedLimitButtonTitleForTesting: String {
        flushScheduledRefreshIfNeeded()
        return speedLimitButton.title
    }
    public var speedLimitPopoverPresenterForTesting: TransferSpeedLimitPopoverPresenter { speedLimitPopoverPresenter }
    internal var footerButtonsForTesting: [GotooPillButton] {
        [speedLimitButton, exportLogsButton, retryFailedButton, pauseAllButton, stopAllButton, clearFailedButton, clearButton]
            .filter { !$0.isHidden }
    }
    internal var listCardFrameForTesting: NSRect { listCard.frame }

    internal func layoutPanelsForTesting() {
        layoutPanels()
    }

    public func openSpeedLimitPopoverForTesting() {
        speedLimitPopoverPresenter.animatesForTesting = false
        speedLimitClicked()
    }

    public func triggerRetryAllFailedForTesting() {
        retryAllFailedClicked()
    }

    public func triggerStopAllForTesting() {
        stopAll()
    }

    public func triggerClearFinishedForTesting() {
        clear()
    }

    public func triggerClearFailedForTesting() {
        clearFailedClicked()
    }

    public func exportQueueLogs(to url: URL, format: TransferLogExportFormat) throws {
        let records = TransferLogExporter.makeRecords(from: queue.tasks)
        try TransferLogExporter.export(records: records, to: url, format: format)
    }

    public func selectAndRevealTask(_ taskID: UUID) {
        dismissedErrorTaskID = nil
        selectedTaskID = taskID
        if let idx = queue.tasks.firstIndex(where: { $0.id == taskID }) {
            isRestoringSelection = true
            table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            isRestoringSelection = false
            table.scrollRowToVisible(idx)
            updateErrorDrawer(for: queue.tasks[idx])
        }
    }

    public func copySelectedErrorsToPasteboard() {
        let text = errorTextView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showCopyErrorsFeedback()
    }

    private func showCopyErrorsFeedback() {
        copyFeedbackResetWork?.cancel()
        copyFeedbackLabel.stringValue = GotooL10n.text(
            "taskQueue.copyErrors.copiedFeedback",
            defaultValue: "Copied"
        )
        copyFeedbackLabel.isHidden = false
        let announcement = GotooL10n.text(
            "taskQueue.copyErrors.accessibilityAnnouncement",
            defaultValue: "Error log copied to clipboard"
        )
        announcementService.announce(
            announcement,
            priority: .medium,
            channel: .tasks,
            element: window
        )
        copyFeedbackResetWork = announcementService.schedule(after: 2.0) { [weak self] in
            self?.copyFeedbackLabel.isHidden = true
            self?.copyFeedbackResetWork = nil
        }
    }

    private func clearCopyErrorsFeedback() {
        copyFeedbackResetWork?.cancel()
        copyFeedbackResetWork = nil
        copyFeedbackLabel.isHidden = true
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        table.headerView = NSTableHeaderView()
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text("taskQueue.table.accessibilityLabel", defaultValue: "Transfer Queue List")
        )

        let cols: [(String, String, CGFloat)] = [
            ("kind", GotooL10n.text("taskQueue.column.kind", defaultValue: "Type"), 52),
            ("title", GotooL10n.text("taskQueue.column.title", defaultValue: "Task"), 206),
            ("progress", GotooL10n.text("taskQueue.column.progress", defaultValue: "Progress"), 104),
            ("eta", GotooL10n.text("taskQueue.column.eta", defaultValue: "ETA"), 76),
            ("state", GotooL10n.text("taskQueue.column.state", defaultValue: "Status"), 156),
            ("time", GotooL10n.text("taskQueue.column.duration", defaultValue: "Duration"), 60),
            ("action", GotooL10n.text("taskQueue.column.action", defaultValue: "Actions"), 76),
        ]
        for (id, title, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            table.addTableColumn(col)
        }

        listCard.autoresizingMask = [.width, .height]
        content.addSubview(listCard)

        listScrollView.frame = listCard.contentContainer.bounds.insetBy(dx: 2, dy: 4)
        listScrollView.documentView = table
        listScrollView.hasVerticalScroller = true
        listScrollView.drawsBackground = false
        listScrollView.borderType = .noBorder
        listScrollView.autoresizingMask = [.width, .height]
        listCard.contentContainer.addSubview(listScrollView)

        buildEmptyStateOverlay(theme: theme)

        // 可折叠错误详情抽屉
        errorDrawerCard.isHidden = true
        errorDrawerCard.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(errorDrawerCard)

        buildErrorDrawerContents(theme: theme)
        buildFooter(in: content, theme: theme)

        applyLocalizedStrings()
        applyTextScale()
        refresh()
    }

    private func buildEmptyStateOverlay(theme: ResolvedTheme) {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        listCard.contentContainer.addSubview(emptyStateView)

        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.image = NSImage(systemSymbolName: "tray", accessibilityDescription: nil)
        emptyIconView.contentTintColor = theme.inkTertiary
        emptyIconView.setAccessibilityElement(false)

        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyTitleLabel.font = DesignTokens.fontMedium(13)
        emptyTitleLabel.textColor = theme.inkSecondary
        emptyTitleLabel.alignment = .center

        emptySubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptySubtitleLabel.font = DesignTokens.fontSmall()
        emptySubtitleLabel.textColor = theme.inkTertiary
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.maximumNumberOfLines = 2
        emptySubtitleLabel.preferredMaxLayoutWidth = 360

        let stack = NSStackView(views: [emptyIconView, emptyTitleLabel, emptySubtitleLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)

        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: listCard.contentContainer.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: listCard.contentContainer.trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: listCard.contentContainer.topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: listCard.contentContainer.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateView.trailingAnchor, constant: -24),
        ])
    }

    private func buildErrorDrawerContents(theme: ResolvedTheme) {
        let container = errorDrawerCard.contentContainer

        errorHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        errorHeaderLabel.font = DesignTokens.fontMedium(11.5)
        errorHeaderLabel.textColor = theme.danger
        errorHeaderLabel.lineBreakMode = .byTruncatingTail
        errorHeaderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        copyFeedbackLabel.translatesAutoresizingMaskIntoConstraints = false
        copyFeedbackLabel.font = DesignTokens.fontSmall()
        copyFeedbackLabel.textColor = theme.success
        copyFeedbackLabel.isHidden = true
        copyFeedbackLabel.setContentHuggingPriority(.required, for: .horizontal)
        copyFeedbackLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        copyErrorsButton.translatesAutoresizingMaskIntoConstraints = false
        copyErrorsButton.target = self
        copyErrorsButton.action = #selector(copyErrors)
        copyErrorsButton.setContentHuggingPriority(.required, for: .horizontal)
        copyErrorsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        closeDrawerButton.translatesAutoresizingMaskIntoConstraints = false
        closeDrawerButton.target = self
        closeDrawerButton.action = #selector(closeErrorDrawer)
        closeDrawerButton.setContentHuggingPriority(.required, for: .horizontal)
        closeDrawerButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let drawerBtnHeight = DesignTokens.scaledDimension(22)
        let copyHeightConstraint = copyErrorsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: drawerBtnHeight)
        let closeHeightConstraint = closeDrawerButton.heightAnchor.constraint(greaterThanOrEqualToConstant: drawerBtnHeight)
        drawerButtonHeightConstraints = [copyHeightConstraint, closeHeightConstraint]

        let headerStack = NSStackView(views: [errorHeaderLabel, copyFeedbackLabel, copyErrorsButton, closeDrawerButton])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(headerStack)

        errorTextView.isEditable = false
        errorTextView.isSelectable = true
        errorTextView.drawsBackground = false
        errorTextView.font = DesignTokens.fontMonoDigits(11)
        errorTextView.textColor = theme.inkPrimary
        errorTextView.textContainerInset = NSSize(width: 6, height: 4)
        errorTextView.autoresizingMask = [.width]

        errorScrollView.translatesAutoresizingMaskIntoConstraints = false
        errorScrollView.documentView = errorTextView
        errorScrollView.hasVerticalScroller = true
        errorScrollView.drawsBackground = false
        errorScrollView.borderType = .noBorder
        container.addSubview(errorScrollView)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            headerStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            headerStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            copyHeightConstraint,
            closeHeightConstraint,
            errorScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            errorScrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            errorScrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 4),
            errorScrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
    }

    private func buildFooter(in content: NSView, theme: ResolvedTheme) {
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = DesignTokens.fontSmall()
        summaryLabel.textColor = theme.inkSecondary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content.addSubview(summaryLabel)

        completionActionLabel.translatesAutoresizingMaskIntoConstraints = false
        completionActionLabel.font = DesignTokens.fontSmall()
        completionActionLabel.textColor = theme.inkSecondary
        completionActionLabel.setContentHuggingPriority(.required, for: .horizontal)
        completionActionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(completionActionLabel)

        completionActionPopUp.translatesAutoresizingMaskIntoConstraints = false
        completionActionPopUp.setContentHuggingPriority(.required, for: .horizontal)
        completionActionPopUp.setContentCompressionResistancePriority(.required, for: .horizontal)
        completionActionPopUp.onSelect = { [weak self] index, _ in
            guard let self,
                let action = TaskQueue.CompletionAction.allCases[safe: index]
            else { return }
            self.queue.completionAction = action
        }
        content.addSubview(completionActionPopUp)

        speedLimitButton.target = self
        speedLimitButton.action = #selector(speedLimitClicked)

        exportLogsButton.target = self
        exportLogsButton.action = #selector(exportLogsClicked)

        retryFailedButton.target = self
        retryFailedButton.action = #selector(retryAllFailedClicked)

        pauseAllButton.target = self
        pauseAllButton.action = #selector(togglePauseAll)

        stopAllButton.target = self
        stopAllButton.action = #selector(stopAll)

        clearFailedButton.target = self
        clearFailedButton.action = #selector(clearFailedClicked)
        clearFailedButton.isHidden = true

        clearButton.target = self
        clearButton.action = #selector(clear)

        let footerBtnHeight = max(DesignTokens.minPointerTarget, ceil(DesignTokens.scaledDimension(26)))
        footerButtonHeightConstraints = []

        let popUpHeightConstraint = completionActionPopUp.heightAnchor.constraint(greaterThanOrEqualToConstant: footerBtnHeight)
        footerButtonHeightConstraints.append(popUpHeightConstraint)
        let popUpWidthConstraint = completionActionPopUp.widthAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(180))
        completionActionPopUpWidthConstraint = popUpWidthConstraint

        footerButtonsContainer.translatesAutoresizingMaskIntoConstraints = false
        let buttonsHeightConstraint = footerButtonsContainer.heightAnchor.constraint(equalToConstant: footerBtnHeight)
        footerButtonsHeightConstraint = buttonsHeightConstraint
        content.addSubview(footerButtonsContainer)

        NSLayoutConstraint.activate(
            footerButtonHeightConstraints + [
                popUpWidthConstraint,
                buttonsHeightConstraint,
                footerButtonsContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
                footerButtonsContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
                footerButtonsContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -11),
                completionActionPopUp.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
                completionActionPopUp.bottomAnchor.constraint(equalTo: footerButtonsContainer.topAnchor, constant: -8),
                completionActionLabel.trailingAnchor.constraint(equalTo: completionActionPopUp.leadingAnchor, constant: -6),
                completionActionLabel.centerYAnchor.constraint(equalTo: completionActionPopUp.centerYAnchor),
                completionActionLabel.heightAnchor.constraint(equalTo: completionActionPopUp.heightAnchor),
                summaryLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
                summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: completionActionLabel.leadingAnchor, constant: -12),
                summaryLabel.centerYAnchor.constraint(equalTo: completionActionPopUp.centerYAnchor),
            ]
        )
    }

    private func applyLocalizedStrings() {
        window?.title = GotooL10n.text("taskQueue.window.title", defaultValue: "Transfer Queue")
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text("taskQueue.table.accessibilityLabel", defaultValue: "Transfer Queue List")
        )
        let columnTitles: [String: String] = [
            "kind": GotooL10n.text("taskQueue.column.kind", defaultValue: "Type"),
            "title": GotooL10n.text("taskQueue.column.title", defaultValue: "Task"),
            "progress": GotooL10n.text("taskQueue.column.progress", defaultValue: "Progress"),
            "eta": GotooL10n.text("taskQueue.column.eta", defaultValue: "ETA"),
            "state": GotooL10n.text("taskQueue.column.state", defaultValue: "Status"),
            "time": GotooL10n.text("taskQueue.column.duration", defaultValue: "Duration"),
            "action": GotooL10n.text("taskQueue.column.action", defaultValue: "Actions"),
        ]
        for col in table.tableColumns {
            if let title = columnTitles[col.identifier.rawValue] {
                col.title = title
            }
        }
        emptyTitleLabel.stringValue = GotooL10n.text(
            "taskQueue.emptyState.title",
            defaultValue: "No Background Transfers"
        )
        emptySubtitleLabel.stringValue = GotooL10n.text(
            "taskQueue.emptyState.subtitle",
            defaultValue: "Copy, move, archive, and remote transfers will appear here."
        )
        if !isErrorDrawerVisible {
            errorHeaderLabel.stringValue = GotooL10n.text("taskQueue.errorDrawer.title", defaultValue: "Error Details")
        }
        completionActionLabel.stringValue = GotooL10n.text(
            "taskQueue.completionAction.label",
            defaultValue: "After Queue:"
        )
        completionActionPopUp.setCases(
            TaskQueue.CompletionAction.allCases,
            selected: queue.completionAction,
            title: \.localizedTitle
        )
        completionActionPopUp.toolTip = GotooL10n.text(
            "taskQueue.completionAction.tooltip",
            defaultValue: "Action to run when all queued transfers finish. Quit and Sleep reset to Do Nothing after running once."
        )
        GotooAccessibilityHelpers.associateLabel(completionActionLabel, with: completionActionPopUp)
        copyErrorsButton.title = GotooL10n.text("taskQueue.button.copyErrors", defaultValue: "Copy Errors")
        closeDrawerButton.title = GotooL10n.text("taskQueue.button.closeDrawer", defaultValue: "Hide")
        exportLogsButton.title = GotooL10n.text("taskQueue.button.exportLogs", defaultValue: "Export Logs")
        retryFailedButton.title = GotooL10n.text("taskQueue.button.retryAllFailed", defaultValue: "Retry All Failed")
        stopAllButton.title = GotooL10n.text("taskQueue.button.stopAll", defaultValue: "Stop All")
        clearFailedButton.title = GotooL10n.text("taskQueue.button.clearFailed", defaultValue: "Clear Failed")
        clearButton.title = GotooL10n.text("taskQueue.button.clearFinished", defaultValue: "Clear Finished")
        lastRenderedFooterSnapshot = nil
        updateSpeedLimitControls()
    }

    private func layoutPanels() {
        guard let content = window?.contentView else { return }
        let w = content.bounds.width
        let h = content.bounds.height
        let availableFooterWidth = max(120, w - 28)
        let wrappedButtonsH = footerButtonsContainer.layoutButtons(forWidth: availableFooterWidth)
        footerButtonsHeightConstraint?.constant = wrappedButtonsH
        let popUpH = max(DesignTokens.minPointerTarget, ceil(DesignTokens.scaledDimension(26)))
        let footerH = max(84, ceil(11 + wrappedButtonsH + 8 + popUpH + 13))
        let drawerH: CGFloat = isErrorDrawerVisible ? max(128, DesignTokens.scaledDimension(128)) : 0
        let drawerGap: CGFloat = isErrorDrawerVisible ? 8 : 0

        listCard.frame = NSRect(
            x: 14,
            y: footerH + drawerH + drawerGap,
            width: w - 28,
            height: max(120, h - footerH - 12 - drawerH - drawerGap)
        )
        errorDrawerCard.isHidden = !isErrorDrawerVisible
        if isErrorDrawerVisible {
            errorDrawerCard.frame = NSRect(x: 14, y: footerH, width: w - 28, height: drawerH)
        }
        content.layoutSubtreeIfNeeded()
    }

    private func updateErrorDrawer(for task: TaskQueue.TaskItem?) {
        guard let task, case .failed = task.state else {
            if let task, dismissedErrorTaskID == task.id {
                dismissedErrorTaskID = nil
            }
            if isErrorDrawerVisible {
                isErrorDrawerVisible = false
                errorTextView.string = ""
                clearCopyErrorsFeedback()
                layoutPanels()
                rebuildKeyViewLoop()
            }
            return
        }
        if dismissedErrorTaskID == task.id {
            if isErrorDrawerVisible {
                isErrorDrawerVisible = false
                clearCopyErrorsFeedback()
                layoutPanels()
                rebuildKeyViewLoop()
            }
            return
        }
        let log = task.formattedErrorLog
        let count = max(1, task.errorEntries.count)
        errorHeaderLabel.stringValue = String(
            format: GotooL10n.text("taskQueue.errorDrawer.headerFormat", defaultValue: "Error Details (%lld) · %@"),
            Int64(count),
            task.title
        )
        errorTextView.string = log
        if !isErrorDrawerVisible {
            isErrorDrawerVisible = true
            layoutPanels()
            rebuildKeyViewLoop()
        }
    }

    public func refresh() {
        cancelPendingRefresh()
        needsRefresh = false
        if window?.isVisible == true {
            lastRefreshTime = ContinuousClock.now
        }
        refreshCountForTesting += 1
        if let dismissedID = dismissedErrorTaskID {
            if let dismissedTask = queue.tasks.first(where: { $0.id == dismissedID }) {
                if case .failed = dismissedTask.state {
                    // Keep dismissal active while the task remains in failed state.
                } else {
                    dismissedErrorTaskID = nil
                }
            } else {
                dismissedErrorTaskID = nil
            }
        }

        let currentTasks = queue.tasks
        let currentTaskIDs = currentTasks.map(\.id)
        let currentSnapshots = currentTasks.map(RowRenderSnapshot.init(task:))
        let prevSelectedID = selectedTaskID
        if currentTaskIDs == lastRenderedTaskIDs {
            if !currentTaskIDs.isEmpty {
                if lastRenderedRowSnapshots.count == currentSnapshots.count {
                    var changedRows = IndexSet()
                    var changedColumnIDs: Set<String> = []
                    for idx in currentSnapshots.indices {
                        let diffCols = lastRenderedRowSnapshots[idx].changedColumnIdentifiers(comparedTo: currentSnapshots[idx])
                        if !diffCols.isEmpty {
                            changedRows.insert(idx)
                            changedColumnIDs.formUnion(diffCols)
                        }
                    }
                    lastRenderedRowSnapshots = currentSnapshots
                    var changedCols = IndexSet()
                    for (colIndex, col) in table.tableColumns.enumerated() where changedColumnIDs.contains(col.identifier.rawValue) {
                        changedCols.insert(colIndex)
                    }
                    lastReloadedRowIndexesForTesting = changedRows
                    lastReloadedColumnIndexesForTesting = changedCols
                    if !changedRows.isEmpty && !changedCols.isEmpty {
                        partialTableReloadCountForTesting += 1
                        table.reloadData(forRowIndexes: changedRows, columnIndexes: changedCols)
                    }
                } else {
                    lastRenderedRowSnapshots = currentSnapshots
                    let rows = IndexSet(integersIn: 0..<currentTaskIDs.count)
                    let cols = IndexSet(integersIn: 0..<table.numberOfColumns)
                    lastReloadedRowIndexesForTesting = rows
                    lastReloadedColumnIndexesForTesting = cols
                    partialTableReloadCountForTesting += 1
                    table.reloadData(forRowIndexes: rows, columnIndexes: cols)
                }
            } else {
                lastRenderedRowSnapshots = []
                lastReloadedRowIndexesForTesting = IndexSet()
                lastReloadedColumnIndexesForTesting = IndexSet()
            }
        } else {
            lastRenderedTaskIDs = currentTaskIDs
            lastRenderedRowSnapshots = currentSnapshots
            lastReloadedRowIndexesForTesting = IndexSet()
            lastReloadedColumnIndexesForTesting = IndexSet()
            fullTableReloadCountForTesting += 1
            isRestoringSelection = true
            table.reloadData()
            if let prevSelectedID, let idx = currentTasks.firstIndex(where: { $0.id == prevSelectedID }) {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            } else if prevSelectedID != nil {
                selectedTaskID = nil
            }
            isRestoringSelection = false
        }

        if let activeSelectedID = selectedTaskID,
            let idx = currentTasks.firstIndex(where: { $0.id == activeSelectedID })
        {
            updateErrorDrawer(for: currentTasks[idx])
        } else if isErrorDrawerVisible {
            updateErrorDrawer(for: nil)
        }

        let isEmpty = currentTasks.isEmpty
        let emptyStateVisibilityChanged = (emptyStateView.isHidden == isEmpty)
        emptyStateView.isHidden = !isEmpty
        listScrollView.isHidden = isEmpty

        let counts = queue.statusCountsSnapshot()
        let footerSnapshot = FooterRenderSnapshot(
            counts: counts,
            maxConcurrent: queue.maxConcurrent,
            completionAction: queue.completionAction,
            uploadBandwidthLimitKBps: queue.uploadBandwidthLimitKBps,
            downloadBandwidthLimitKBps: queue.downloadBandwidthLimitKBps,
            hasActiveSubprocessTransfer: queue.hasActiveSubprocessTransfer
        )
        var clearFailedVisibilityChanged = false
        if footerSnapshot != lastRenderedFooterSnapshot {
            lastRenderedFooterSnapshot = footerSnapshot
            footerUpdateCountForTesting += 1
            let active = counts.active
            let paused = counts.paused
            let failed = counts.failed
            var parts = [
                String(
                    format: GotooL10n.text("taskQueue.summary.totalFormat", defaultValue: "%lld tasks"),
                    Int64(counts.total)
                ),
                String(
                    format: GotooL10n.text("taskQueue.summary.activeFormat", defaultValue: "%lld active/waiting"),
                    Int64(active)
                ),
            ]
            if paused > 0 {
                parts.append(
                    String(
                        format: GotooL10n.text("taskQueue.summary.pausedFormat", defaultValue: "%lld paused"),
                        Int64(paused)
                    )
                )
            }
            if failed > 0 {
                parts.append(
                    String(
                        format: GotooL10n.text("taskQueue.summary.failedFormat", defaultValue: "%lld failed"),
                        Int64(failed)
                    )
                )
            }
            parts.append(
                String(
                    format: GotooL10n.text("taskQueue.summary.maxConcurrentFormat", defaultValue: "Max concurrent %lld"),
                    Int64(queue.maxConcurrent)
                )
            )
            summaryLabel.stringValue = parts.joined(separator: " · ")

            let allActivePaused = active > 0 && paused == active
            pauseAllButton.title =
                allActivePaused
                ? GotooL10n.text("taskQueue.button.resumeAll", defaultValue: "Resume All")
                : GotooL10n.text("taskQueue.button.pauseAll", defaultValue: "Pause All")
            pauseAllButton.isEnabled = !isEmpty && active > 0
            stopAllButton.isEnabled = !isEmpty && active > 0
            retryFailedButton.isEnabled = counts.retryableFailed > 0
            exportLogsButton.isEnabled = !isEmpty
            clearButton.isEnabled = counts.clearableFinished > 0
            let shouldShowClearFailed = counts.failed > 0
            clearFailedVisibilityChanged = clearFailedButton.isHidden == shouldShowClearFailed
            clearFailedButton.isHidden = !shouldShowClearFailed
            clearFailedButton.isEnabled = shouldShowClearFailed
            if completionActionPopUp.selectedCase(from: TaskQueue.CompletionAction.allCases) != queue.completionAction {
                completionActionPopUp.selectCase(queue.completionAction, in: TaskQueue.CompletionAction.allCases)
            }
            updateSpeedLimitControls()
        }

        if emptyStateVisibilityChanged || clearFailedVisibilityChanged {
            rebuildKeyViewLoop()
        }
    }

    public func applyTextScale() {
        let smallFont = DesignTokens.fontSmall()
        let lineHeight = ceil(smallFont.ascender - smallFont.descender + smallFont.leading)
        let computedRowHeight = max(28, ceil(lineHeight + 16))
        table.rowHeight = computedRowHeight

        if let content = window?.contentView {
            DesignTokens.refreshFonts(in: content)
        }
        summaryLabel.font = smallFont
        completionActionLabel.font = smallFont
        errorHeaderLabel.font = DesignTokens.fontMedium(11.5)
        copyFeedbackLabel.font = smallFont
        errorTextView.font = DesignTokens.fontMonoDigits(11)
        emptyTitleLabel.font = DesignTokens.fontMedium(13)
        emptySubtitleLabel.font = smallFont

        let iconPointSize = max(24, ceil(DesignTokens.scaledDimension(26)))
        emptyIconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .light)

        let footerBtnHeight = max(DesignTokens.minPointerTarget, ceil(DesignTokens.scaledDimension(26)))
        for constraint in footerButtonHeightConstraints {
            constraint.constant = footerBtnHeight
        }
        completionActionPopUpWidthConstraint?.constant = DesignTokens.scaledDimension(180)
        completionActionPopUp.applyTextScale()
        let drawerBtnHeight = DesignTokens.scaledDimension(22)
        for constraint in drawerButtonHeightConstraints {
            constraint.constant = drawerBtnHeight
        }

        let scalableButtons = [
            speedLimitButton,
            exportLogsButton,
            retryFailedButton,
            pauseAllButton,
            stopAllButton,
            clearFailedButton,
            clearButton,
            copyErrorsButton,
            closeDrawerButton,
        ]
        for button in scalableButtons {
            button.invalidateIntrinsicContentSize()
        }
        speedLimitPopoverPresenter.activeController?.applyTextScale()

        layoutPanels()
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
            let rows = IndexSet(integersIn: 0..<table.numberOfRows)
            let cols = IndexSet(integersIn: 0..<table.numberOfColumns)
            table.reloadData(forRowIndexes: rows, columnIndexes: cols)
        }
        window?.contentView?.needsLayout = true
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        listCard.applyTheme()
        emptyIconView.contentTintColor = theme.inkTertiary
        emptyTitleLabel.textColor = theme.inkSecondary
        emptySubtitleLabel.textColor = theme.inkTertiary
        errorDrawerCard.applyTheme()
        errorHeaderLabel.textColor = theme.danger
        copyFeedbackLabel.textColor = theme.success
        errorTextView.textColor = theme.inkPrimary
        copyErrorsButton.applyTheme()
        closeDrawerButton.applyTheme()
        summaryLabel.textColor = theme.inkSecondary
        completionActionLabel.textColor = theme.inkSecondary
        completionActionPopUp.applyTheme()
        speedLimitButton.applyTheme()
        speedLimitPopoverPresenter.activeController?.applyTheme()
        exportLogsButton.applyTheme()
        retryFailedButton.applyTheme()
        pauseAllButton.applyTheme()
        stopAllButton.applyTheme()
        clearFailedButton.applyTheme()
        clearButton.applyTheme()
        applyTextScale()
    }

    @objc private func clear() { queue.clearFinished() }

    @objc private func clearFailedClicked() {
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.queue.confirmAndClearFailed(in: hostWindow)
        }
    }

    private func updateSpeedLimitControls() {
        let upload = queue.uploadBandwidthLimitKBps
        let download = queue.downloadBandwidthLimitKBps
        speedLimitButton.title = TransferSpeedLimitFormatter.compactButtonLabel(uploadKBps: upload, downloadKBps: download)
        speedLimitButton.style = (upload > 0 || download > 0) ? .accent : .neutral
        let tooltip = TransferSpeedLimitFormatter.tooltipText(uploadKBps: upload, downloadKBps: download)
        speedLimitButton.toolTip = tooltip
        speedLimitButton.setAccessibilityLabel(tooltip)
        speedLimitPopoverPresenter.update(
            uploadKBps: upload,
            downloadKBps: download,
            hasActiveSubprocessTransfers: queue.hasActiveSubprocessTransfer
        )
        layoutPanels()
    }

    @objc private func speedLimitClicked() {
        speedLimitPopoverPresenter.announcementService = announcementService
        speedLimitPopoverPresenter.toggle(
            uploadKBps: queue.uploadBandwidthLimitKBps,
            downloadKBps: queue.downloadBandwidthLimitKBps,
            hasActiveSubprocessTransfers: queue.hasActiveSubprocessTransfer,
            relativeTo: speedLimitButton,
            preferredEdge: .minY
        ) { [weak self] newUpload, newDownload in
            guard let self else { return }
            let clampedUpload = max(0, newUpload)
            let clampedDownload = max(0, newDownload)
            AppState.shared.updateSettings {
                $0.uploadBandwidthLimitKBps = clampedUpload
                $0.downloadBandwidthLimitKBps = clampedDownload
            }
            self.queue.uploadBandwidthLimitKBps = clampedUpload
            self.queue.downloadBandwidthLimitKBps = clampedDownload
            self.updateSpeedLimitControls()
        }
    }

    @objc private func stopAll() {
        let activeCount = queue.activeCount
        guard activeCount > 0 else { return }
        let hostWindow = window
        let title = GotooL10n.text(
            "taskQueue.stopAll.confirmTitle",
            defaultValue: "Stop All Active Transfers?"
        )
        let message = String(
            format: GotooL10n.text(
                "taskQueue.stopAll.confirmMessageFormat",
                defaultValue: "This will cancel %lld active transfer(s). In-progress operations cannot be automatically resumed."
            ),
            Int64(activeCount)
        )
        let confirmTitle = GotooL10n.text(
            "taskQueue.stopAll.confirmButton",
            defaultValue: "Stop All"
        )
        let cancelTitle = GotooL10n.text("common.cancel", defaultValue: "Cancel")
        Task { @MainActor [weak self] in
            let confirmed = await WindowSheetCoordinator.confirm(
                in: hostWindow,
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                cancelTitle: cancelTitle,
                style: .warning,
                isDestructive: true
            )
            guard confirmed, let self else { return }
            self.queue.cancelAll()
        }
    }

    @objc private func retryAllFailedClicked() {
        dismissedErrorTaskID = nil
        _ = queue.retryAllFailed()
    }

    @objc private func copyErrors() { copySelectedErrorsToPasteboard() }

    @objc public func closeErrorDrawer() {
        dismissedErrorTaskID = selectedTaskID
        isErrorDrawerVisible = false
        clearCopyErrorsFeedback()
        layoutPanels()
        rebuildKeyViewLoop()
    }

    internal func makeExportLogsAccessoryView() -> (form: GotooAccessoryFormView, popup: NSPopUpButton) {
        let accessory = GotooAccessoryFormView(
            baseWidth: 280,
            maxWidth: 440,
            baseLabelWidth: 64,
            baseMinControlWidth: 180,
            baseControlHeight: 26,
            baseRowSpacing: 8,
            baseColumnGap: 6,
            baseHorizontalPadding: 8,
            baseVerticalPadding: 6,
            baseFontSize: 11,
            labelAlignment: .right
        )
        let popup = accessory.addLabeledPopUp(
            labelText: GotooL10n.text("taskQueue.exportLogs.formatLabel", defaultValue: "Format:"),
            titles: [
                GotooL10n.text("taskQueue.exportLogs.formatLog", defaultValue: "Plain Text (.log)"),
                GotooL10n.text("taskQueue.exportLogs.formatJSON", defaultValue: "Structured JSON (.json)"),
            ],
            selectedIndex: 0,
            target: self,
            action: #selector(exportFormatChanged(_:))
        )
        return (accessory, popup)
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

        let (accessory, _) = makeExportLogsAccessoryView()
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
            if dismissedErrorTaskID == task.id {
                dismissedErrorTaskID = nil
            }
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
        guard !isRestoringSelection else { return }
        let row = table.selectedRow
        guard let task = queue.tasks[safe: row] else {
            selectedTaskID = nil
            dismissedErrorTaskID = nil
            updateErrorDrawer(for: nil)
            return
        }
        if task.id != dismissedErrorTaskID {
            dismissedErrorTaskID = nil
        }
        selectedTaskID = task.id
        updateErrorDrawer(for: task)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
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
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 104, height: table.rowHeight))
                cell.identifier = cellID
                bar = NSProgressIndicator(frame: .zero)
                bar.translatesAutoresizingMaskIntoConstraints = false
                bar.style = .bar
                bar.minValue = 0
                bar.maxValue = 1
                cell.addSubview(bar)
                NSLayoutConstraint.activate([
                    bar.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    bar.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    bar.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    bar.heightAnchor.constraint(equalToConstant: 14),
                ])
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
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 76, height: table.rowHeight))
                cell.identifier = cellID
                primaryBtn = NSButton(
                    image: NSImage(
                        systemSymbolName: "pause.circle.fill",
                        accessibilityDescription: GotooL10n.text("taskQueue.rowAction.pause", defaultValue: "Pause")
                    ) ?? NSImage(),
                    target: self,
                    action: #selector(primaryActionRow(_:))
                )
                primaryBtn.translatesAutoresizingMaskIntoConstraints = false
                primaryBtn.isBordered = false
                cell.addSubview(primaryBtn)

                cancelBtn = NSButton(
                    image: NSImage(
                        systemSymbolName: "xmark.circle.fill",
                        accessibilityDescription: GotooL10n.text("taskQueue.rowAction.cancel", defaultValue: "Cancel")
                    ) ?? NSImage(),
                    target: self,
                    action: #selector(cancelRow(_:))
                )
                cancelBtn.translatesAutoresizingMaskIntoConstraints = false
                cancelBtn.isBordered = false
                cancelBtn.toolTip = GotooL10n.text("taskQueue.rowAction.cancelTooltip", defaultValue: "Cancel task")
                cell.addSubview(cancelBtn)

                NSLayoutConstraint.activate([
                    primaryBtn.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                    primaryBtn.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    primaryBtn.widthAnchor.constraint(equalToConstant: 24),
                    primaryBtn.heightAnchor.constraint(equalToConstant: 20),
                    cancelBtn.leadingAnchor.constraint(equalTo: primaryBtn.trailingAnchor, constant: 6),
                    cancelBtn.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    cancelBtn.widthAnchor.constraint(equalToConstant: 24),
                    cancelBtn.heightAnchor.constraint(equalToConstant: 20),
                ])
            }

            primaryBtn.tag = row
            cancelBtn.tag = row
            cancelBtn.toolTip = GotooL10n.text("taskQueue.rowAction.cancelTooltip", defaultValue: "Cancel task")

            switch task.state {
            case .running, .waiting:
                primaryBtn.image = NSImage(
                    systemSymbolName: "pause.circle.fill",
                    accessibilityDescription: GotooL10n.text("taskQueue.rowAction.pause", defaultValue: "Pause")
                )
                primaryBtn.toolTip = GotooL10n.text("taskQueue.rowAction.pauseTooltip", defaultValue: "Pause task")
                primaryBtn.isHidden = false
                cancelBtn.isHidden = false
            case .paused:
                primaryBtn.image = NSImage(
                    systemSymbolName: "play.circle.fill",
                    accessibilityDescription: GotooL10n.text("taskQueue.rowAction.resume", defaultValue: "Resume")
                )
                primaryBtn.toolTip = GotooL10n.text("taskQueue.rowAction.resumeTooltip", defaultValue: "Resume task")
                primaryBtn.isHidden = false
                cancelBtn.isHidden = false
            case .failed, .cancelled:
                primaryBtn.image = NSImage(
                    systemSymbolName: "arrow.clockwise.circle.fill",
                    accessibilityDescription: GotooL10n.text("taskQueue.rowAction.retry", defaultValue: "Retry")
                )
                primaryBtn.toolTip = GotooL10n.text("taskQueue.rowAction.retryTooltip", defaultValue: "Retry task")
                primaryBtn.isHidden = !task.canRetry
                cancelBtn.isHidden = !task.isPendingAutoRetry
            case .finished:
                primaryBtn.isHidden = true
                cancelBtn.isHidden = true
            }
            return cell
        }

        if colID == "state" {
            let cellID = NSUserInterfaceItemIdentifier("task-state")
            let cell: TaskStateCellView
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil) as? TaskStateCellView {
                cell = reused
            } else {
                cell = TaskStateCellView(frame: .zero)
                cell.identifier = cellID
            }
            let textColor: NSColor
            switch task.state {
            case .failed: textColor = theme.danger
            case .finished: textColor = theme.inkTertiary
            case .cancelled, .paused: textColor = theme.warning
            default: textColor = theme.inkPrimary
            }
            cell.configure(
                stateText: task.stateText,
                textColor: textColor,
                taskState: task.state,
                verificationStatus: task.checksumVerificationStatus,
                theme: theme
            )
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
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        cell.textField?.font = DesignTokens.fontSmall()

        switch colID {
        case "kind": cell.textField?.stringValue = task.kind.localizedTitle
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

private final class FooterButtonWrapContainerView: NSView {
    private let buttons: [GotooPillButton]
    private let horizontalSpacing: CGFloat = 8
    private let verticalSpacing: CGFloat = 8

    init(buttons: [GotooPillButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        for button in buttons {
            button.translatesAutoresizingMaskIntoConstraints = true
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        if bounds.width > 0 {
            layoutButtons(forWidth: bounds.width)
        }
    }

    @discardableResult
    func layoutButtons(forWidth availableWidth: CGFloat) -> CGFloat {
        let maxRowWidth = max(1, floor(availableWidth))
        let minButtonHeight = max(DesignTokens.minPointerTarget, ceil(DesignTokens.scaledDimension(26)))

        var rows: [[(button: GotooPillButton, width: CGFloat, height: CGFloat)]] = []
        var currentRow: [(button: GotooPillButton, width: CGFloat, height: CGFloat)] = []
        var currentRowWidth: CGFloat = 0

        for button in buttons where !button.isHidden {
            let intrinsic = button.intrinsicContentSize
            let buttonWidth = min(maxRowWidth, max(DesignTokens.minPointerTarget, ceil(intrinsic.width)))
            let buttonHeight = max(minButtonHeight, ceil(intrinsic.height))
            let neededWidth = currentRow.isEmpty ? buttonWidth : currentRowWidth + horizontalSpacing + buttonWidth

            if !currentRow.isEmpty && neededWidth > maxRowWidth {
                rows.append(currentRow)
                currentRow = [(button, buttonWidth, buttonHeight)]
                currentRowWidth = buttonWidth
            } else {
                currentRow.append((button, buttonWidth, buttonHeight))
                currentRowWidth = neededWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        var y: CGFloat = 0
        for (rowIndex, row) in rows.enumerated() {
            let rowHeight = row.map(\.height).max() ?? minButtonHeight
            let totalRowWidth =
                row.reduce(CGFloat(0)) { $0 + $1.width }
                + horizontalSpacing * CGFloat(max(0, row.count - 1))
            var x = max(0, floor(maxRowWidth - totalRowWidth))
            for item in row {
                let itemY = y + floor((rowHeight - item.height) / 2)
                item.button.frame = NSRect(x: x, y: itemY, width: item.width, height: item.height)
                x += item.width + horizontalSpacing
            }
            y += rowHeight
            if rowIndex + 1 < rows.count {
                y += verticalSpacing
            }
        }
        return max(minButtonHeight, y)
    }
}

private final class LockedBandwidthLimits: Sendable {
    private struct State: Sendable {
        var uploadKBps = 0
        var downloadKBps = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var uploadLimitKBps: Int {
        state.withLock { $0.uploadKBps }
    }

    var downloadLimitKBps: Int {
        state.withLock { $0.downloadKBps }
    }

    func setUpload(_ value: Int) {
        state.withLock { $0.uploadKBps = max(0, value) }
    }

    func setDownload(_ value: Int) {
        state.withLock { $0.downloadKBps = max(0, value) }
    }
}

private final class ChecksumStatusBadgeView: NSView {
    private let iconView: GotooCenteredSymbolView
    private let label: NSTextField
    private let contentStack: NSStackView
    private var heightConstraint: NSLayoutConstraint?

    var badgeText: String {
        label.stringValue
    }

    override init(frame frameRect: NSRect) {
        iconView = GotooCenteredSymbolView(
            symbol: "checkmark.shield",
            pointSize: 10,
            weight: .semibold,
            tintColor: .secondaryLabelColor
        )
        label = NSTextField.gotooOpticallyCenteredLabel(
            "",
            font: DesignTokens.fontMicro(10),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        contentStack = NSStackView(views: [iconView, label])
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 4
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        let badgeHeight = max(18, ceil(DesignTokens.scaledDimension(18)))
        let hConstraint = heightAnchor.constraint(equalToConstant: badgeHeight)
        heightConstraint = hConstraint

        NSLayoutConstraint.activate([
            hConstraint,
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalTo: heightAnchor),
            label.heightAnchor.constraint(equalTo: heightAnchor),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            contentStack.topAnchor.constraint(equalTo: topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(status: TaskQueue.ChecksumVerificationStatus, theme: ResolvedTheme) {
        guard let title = status.badgeLabel, let symbol = status.badgeSymbolName else {
            isHidden = true
            label.stringValue = ""
            toolTip = nil
            return
        }

        isHidden = false
        let badgeHeight = max(18, ceil(DesignTokens.scaledDimension(18)))
        heightConstraint?.constant = badgeHeight
        label.font = DesignTokens.fontMicro(10)
        label.stringValue = title
        iconView.symbolName = symbol
        iconView.pointSize = max(9.5, DesignTokens.scaledDimension(10))
        toolTip = status.badgeTooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)

        let fillColor: NSColor
        let foregroundColor: NSColor
        let borderColor: NSColor
        switch status {
        case .none:
            return
        case .verifying:
            fillColor = theme.accentSoft
            foregroundColor = theme.accent
            borderColor = theme.accent.withAlphaComponent(theme.isIncreasedContrast ? 0.65 : 0.25)
        case .verified:
            fillColor = theme.success.withAlphaComponent(theme.isDark ? 0.18 : 0.13)
            foregroundColor = theme.success
            borderColor = theme.success.withAlphaComponent(theme.isIncreasedContrast ? 0.65 : 0.25)
        case .unverified:
            fillColor = theme.controlBg
            foregroundColor = theme.inkSecondary
            borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder
        case .mismatch:
            fillColor = theme.danger.withAlphaComponent(theme.isDark ? 0.18 : 0.13)
            foregroundColor = theme.danger
            borderColor = theme.danger.withAlphaComponent(theme.isIncreasedContrast ? 0.7 : 0.3)
        }

        iconView.tintColor = foregroundColor
        label.textColor = foregroundColor
        layer?.backgroundColor = fillColor.cgColor
        layer?.cornerRadius = badgeHeight / 2
        layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        layer?.borderColor = borderColor.cgColor
    }
}

private final class TaskStateCellView: NSTableCellView {
    private let statusLabel: NSTextField
    private let badgeView = ChecksumStatusBadgeView(frame: .zero)
    private let stackView: NSStackView

    var verificationBadgeTextForTesting: String? {
        badgeView.isHidden ? nil : badgeView.badgeText
    }

    override init(frame frameRect: NSRect) {
        statusLabel = NSTextField.gotooOpticallyCenteredLabel(
            "",
            font: DesignTokens.fontSmall(),
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        stackView = NSStackView(views: [statusLabel, badgeView])
        super.init(frame: frameRect)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        badgeView.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeView.setContentHuggingPriority(.required, for: .horizontal)

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 6
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)
        textField = statusLabel

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor),
            statusLabel.heightAnchor.constraint(equalTo: heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        stateText: String,
        textColor: NSColor,
        taskState: TaskQueue.State,
        verificationStatus: TaskQueue.ChecksumVerificationStatus,
        theme: ResolvedTheme
    ) {
        statusLabel.font = DesignTokens.fontSmall()
        statusLabel.stringValue = stateText
        statusLabel.textColor = textColor
        badgeView.configure(status: verificationStatus, theme: theme)

        let showOnlyBadge: Bool
        if case .running = taskState, verificationStatus == .verifying {
            showOnlyBadge = true
        } else {
            showOnlyBadge = false
        }
        statusLabel.isHidden = showOnlyBadge
    }
}
