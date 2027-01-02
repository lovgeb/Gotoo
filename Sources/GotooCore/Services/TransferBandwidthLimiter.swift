import Foundation
import os

/// Direction of a remote file transfer subject to global bandwidth caps.
public enum TransferDirection: Sendable, Hashable {
    case upload
    case download
}

/// Shared token-bucket bandwidth limiter for HTTP-based transfers (WebDAV, Google Drive, 123 Cloud).
///
/// Reads live KB/s caps from `TaskQueue` (or an injected provider in tests) on every chunk so
/// changes in Preferences or the Transfer Queue popover take effect immediately without restarting
/// active transfers.
public final class TransferBandwidthLimiter: Sendable {

    public static let shared = TransferBandwidthLimiter { direction in
        switch direction {
        case .upload:
            return TaskQueue.currentUploadBandwidthLimitKBps
        case .download:
            return TaskQueue.currentDownloadBandwidthLimitKBps
        }
    }

    private struct WaiterEntry {
        let deadline: DispatchTime
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct BucketState {
        var tokens: Double = 0
        var lastRefill: ContinuousClock.Instant?
        var waiters: [UUID: WaiterEntry] = [:]
        var timer: DispatchSourceTimer?
        var timerCreationCount: Int = 0
    }

    private struct State {
        var uploadBucket = BucketState()
        var downloadBucket = BucketState()

        func bucket(for direction: TransferDirection) -> BucketState {
            switch direction {
            case .upload:
                return uploadBucket
            case .download:
                return downloadBucket
            }
        }

        mutating func setBucket(_ bucket: BucketState, for direction: TransferDirection) {
            switch direction {
            case .upload:
                uploadBucket = bucket
            case .download:
                downloadBucket = bucket
            }
        }
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let timerQueue = DispatchQueue(label: "com.gotoo.transfer-bandwidth-limiter.timer", qos: .utility)
    private let limitProvider: @Sendable (TransferDirection) -> Int
    private let clock = ContinuousClock()
    private let minBurstBytes: Double
    private let maxBurstBytes: Double
    private let burstWindowSeconds: Double
    private let maxWaitSliceSeconds: Double

    public init(
        minBurstBytes: Int = 4096,
        maxBurstBytes: Int = 256 * 1024,
        burstWindowSeconds: Double = 0.10,
        maxWaitSliceSeconds: Double = 0.20,
        limitProvider: @escaping @Sendable (TransferDirection) -> Int
    ) {
        self.minBurstBytes = Double(max(1024, minBurstBytes))
        self.maxBurstBytes = Double(max(max(1024, minBurstBytes), maxBurstBytes))
        self.burstWindowSeconds = max(0.01, burstWindowSeconds)
        self.maxWaitSliceSeconds = max(0.02, maxWaitSliceSeconds)
        self.limitProvider = limitProvider
    }

    deinit {
        typealias DeinitSnapshot = (DispatchSourceTimer?, DispatchSourceTimer?, [CheckedContinuation<Void, any Error>])
        let (uploadTimer, downloadTimer, pendingWaiters): DeinitSnapshot = state.withLockUnchecked { state in
            let upTimer = state.uploadBucket.timer
            let downTimer = state.downloadBucket.timer
            state.uploadBucket.timer = nil
            state.downloadBucket.timer = nil
            let up = state.uploadBucket.waiters.values.map(\.continuation)
            let down = state.downloadBucket.waiters.values.map(\.continuation)
            state.uploadBucket.waiters.removeAll()
            state.downloadBucket.waiters.removeAll()
            return (upTimer, downTimer, up + down)
        }
        uploadTimer?.cancel()
        downloadTimer?.cancel()
        for continuation in pendingWaiters {
            continuation.resume(throwing: CancellationError())
        }
    }

    /// Returns the live cap in KB/s (`0` means unlimited).
    public func currentLimitKBps(for direction: TransferDirection) -> Int {
        max(0, limitProvider(direction))
    }

    /// Attempts to consume `bytes` immediately without sleeping.
    ///
    /// Returns `0` if unlimited or if enough tokens were immediately available; otherwise returns
    /// the remaining deficit bytes that must be awaited via `acquire(bytes:direction:)`.
    public func tryConsumeImmediately(bytes: Int, direction: TransferDirection) -> Int {
        guard bytes > 0 else { return 0 }
        let limitKBps = currentLimitKBps(for: direction)
        guard limitKBps > 0 else { return 0 }

        let now = clock.now
        let bytesPerSecond = Double(limitKBps) * 1024.0
        let capacity = bucketCapacity(bytesPerSecond: bytesPerSecond)

        return state.withLockUnchecked { state in
            var bucket = state.bucket(for: direction)
            refill(&bucket, now: now, bytesPerSecond: bytesPerSecond, capacity: capacity)

            let requested = Double(bytes)
            if bucket.tokens >= requested {
                bucket.tokens -= requested
                state.setBucket(bucket, for: direction)
                return 0
            }

            let consumed = floor(max(0, bucket.tokens))
            if consumed > 0 {
                bucket.tokens -= consumed
            }
            state.setBucket(bucket, for: direction)
            return max(0, bytes - Int(consumed))
        }
    }

    /// Acquires `bytes` worth of tokens for `direction`, suspending cooperatively when over cap.
    ///
    /// - Returns immediately with zero pacing overhead when the live limit is `0` (unlimited).
    /// - Wakes immediately when `notifyLimitsChanged()` is called or the current `Task` is cancelled.
    public func acquire(bytes: Int, direction: TransferDirection) async throws {
        guard bytes > 0 else { return }
        if currentLimitKBps(for: direction) <= 0 {
            return
        }

        var remaining = bytes
        while remaining > 0 {
            try Task.checkCancellation()

            let limitKBps = currentLimitKBps(for: direction)
            if limitKBps <= 0 {
                return
            }

            let bytesPerSecond = Double(limitKBps) * 1024.0
            let capacity = bucketCapacity(bytesPerSecond: bytesPerSecond)
            let now = clock.now

            let stepOutcome: (consumed: Int, waitSeconds: Double) = state.withLockUnchecked { state in
                var bucket = state.bucket(for: direction)
                refill(&bucket, now: now, bytesPerSecond: bytesPerSecond, capacity: capacity)

                let step = min(remaining, max(1, Int(capacity)))
                let stepDouble = Double(step)
                if bucket.tokens >= stepDouble {
                    bucket.tokens -= stepDouble
                    state.setBucket(bucket, for: direction)
                    return (step, 0)
                }

                let available = floor(max(0, bucket.tokens))
                if available >= 1 {
                    bucket.tokens -= available
                    state.setBucket(bucket, for: direction)
                    return (Int(available), 0)
                }

                let deficit = max(1.0, stepDouble - bucket.tokens)
                let wait = min(deficit / bytesPerSecond, maxWaitSliceSeconds)
                state.setBucket(bucket, for: direction)
                return (0, max(0.001, wait))
            }

            if stepOutcome.consumed > 0 {
                remaining -= stepOutcome.consumed
                continue
            }

            try await waitForRefillOrSignal(direction: direction, seconds: stepOutcome.waitSeconds)
        }
    }

    /// Wakes all tasks currently waiting for tokens so updated speed limits take effect immediately.
    public func notifyLimitsChanged() {
        let pendingWaiters: [CheckedContinuation<Void, any Error>] = state.withLockUnchecked { state in
            let up = state.uploadBucket.waiters.values.map(\.continuation)
            let down = state.downloadBucket.waiters.values.map(\.continuation)
            state.uploadBucket.waiters.removeAll()
            state.downloadBucket.waiters.removeAll()
            rescheduleBucketTimerLocked(&state.uploadBucket, direction: .upload)
            rescheduleBucketTimerLocked(&state.downloadBucket, direction: .download)
            return up + down
        }
        for continuation in pendingWaiters {
            continuation.resume()
        }
    }

    /// Number of active waiting continuations (exposed for deterministic unit tests).
    internal var activeWaiterCountForTesting: Int {
        state.withLockUnchecked { $0.uploadBucket.waiters.count + $0.downloadBucket.waiters.count }
    }

    /// Number of `DispatchSourceTimer` instances created for `direction` (exposed for unit tests).
    internal func timerCreationCountForTesting(for direction: TransferDirection) -> Int {
        state.withLockUnchecked { state in
            switch direction {
            case .upload:
                return state.uploadBucket.timerCreationCount
            case .download:
                return state.downloadBucket.timerCreationCount
            }
        }
    }

    private func bucketCapacity(bytesPerSecond: Double) -> Double {
        min(maxBurstBytes, max(minBurstBytes, bytesPerSecond * burstWindowSeconds))
    }

    private func refill(
        _ bucket: inout BucketState,
        now: ContinuousClock.Instant,
        bytesPerSecond: Double,
        capacity: Double
    ) {
        guard let lastRefill = bucket.lastRefill else {
            bucket.lastRefill = now
            bucket.tokens = min(bucket.tokens, capacity)
            return
        }
        let elapsed = lastRefill.duration(to: now)
        let components = elapsed.components
        let elapsedSeconds = max(0, Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000.0)
        bucket.tokens = min(capacity, bucket.tokens + elapsedSeconds * bytesPerSecond)
        bucket.lastRefill = now
    }

    private func waitForRefillOrSignal(direction: TransferDirection, seconds: Double) async throws {
        let waiterID = UUID()
        let sleepNanos = max(1_000_000, Int64(seconds * 1_000_000_000.0))
        let clampedNanos = Int(min(sleepNanos, Int64(Int.max)))
        let deadline = DispatchTime.now() + .nanoseconds(clampedNanos)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let shouldResumeCancelled: Bool = state.withLockUnchecked { state in
                    if Task.isCancelled {
                        return true
                    }
                    let entry = WaiterEntry(deadline: deadline, continuation: continuation)
                    switch direction {
                    case .upload:
                        state.uploadBucket.waiters[waiterID] = entry
                        rescheduleBucketTimerLocked(&state.uploadBucket, direction: .upload)
                    case .download:
                        state.downloadBucket.waiters[waiterID] = entry
                        rescheduleBucketTimerLocked(&state.downloadBucket, direction: .download)
                    }
                    return false
                }
                if shouldResumeCancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: { [weak self] in
            self?.resumeWaiter(id: waiterID, direction: direction, with: .failure(CancellationError()))
        }
    }

    private func rescheduleBucketTimerLocked(_ bucket: inout BucketState, direction: TransferDirection) {
        guard let earliest = bucket.waiters.values.map(\.deadline).min() else {
            bucket.timer?.schedule(deadline: .distantFuture)
            return
        }
        let timer: DispatchSourceTimer
        if let existing = bucket.timer {
            timer = existing
        } else {
            let newTimer = DispatchSource.makeTimerSource(queue: timerQueue)
            newTimer.setEventHandler { [weak self] in
                self?.handleTimerFired(for: direction)
            }
            newTimer.resume()
            bucket.timer = newTimer
            bucket.timerCreationCount += 1
            timer = newTimer
        }
        timer.schedule(deadline: earliest, repeating: .never, leeway: .milliseconds(1))
    }

    private func handleTimerFired(for direction: TransferDirection) {
        let now = DispatchTime.now()
        let dueContinuations: [CheckedContinuation<Void, any Error>] = state.withLockUnchecked { state in
            switch direction {
            case .upload:
                return takeDueWaitersLocked(&state.uploadBucket, direction: .upload, now: now)
            case .download:
                return takeDueWaitersLocked(&state.downloadBucket, direction: .download, now: now)
            }
        }
        for continuation in dueContinuations {
            continuation.resume()
        }
    }

    private func takeDueWaitersLocked(
        _ bucket: inout BucketState,
        direction: TransferDirection,
        now: DispatchTime
    ) -> [CheckedContinuation<Void, any Error>] {
        var dueIDs: [UUID] = []
        var dueContinuations: [CheckedContinuation<Void, any Error>] = []
        for (id, entry) in bucket.waiters where entry.deadline <= now {
            dueIDs.append(id)
            dueContinuations.append(entry.continuation)
        }
        for id in dueIDs {
            bucket.waiters.removeValue(forKey: id)
        }
        rescheduleBucketTimerLocked(&bucket, direction: direction)
        return dueContinuations
    }

    private func resumeWaiter(
        id: UUID,
        direction: TransferDirection,
        with result: Result<Void, any Error>
    ) {
        let continuation: CheckedContinuation<Void, any Error>? = state.withLockUnchecked { state in
            switch direction {
            case .upload:
                let removed = state.uploadBucket.waiters.removeValue(forKey: id)
                if removed != nil {
                    rescheduleBucketTimerLocked(&state.uploadBucket, direction: .upload)
                }
                return removed?.continuation
            case .download:
                let removed = state.downloadBucket.waiters.removeValue(forKey: id)
                if removed != nil {
                    rescheduleBucketTimerLocked(&state.downloadBucket, direction: .download)
                }
                return removed?.continuation
            }
        }
        guard let continuation else { return }
        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

/// Shared lightweight background `RunLoop` thread used to receive event-driven `StreamDelegate`
/// callbacks for `ThrottledUploadStream` without idle CPU or timer wakeups.
private final class StreamRunLoopThread: Sendable {
    static let shared = StreamRunLoopThread()

    private struct State {
        var cfRunLoop: CFRunLoop?
        var thread: Thread?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let readySemaphore = DispatchSemaphore(value: 0)

    private init() {
        let worker = Thread { [weak self] in
            guard let self else { return }
            let runLoop = CFRunLoopGetCurrent()
            self.state.withLockUnchecked { state in
                state.cfRunLoop = runLoop
            }
            RunLoop.current.add(NSMachPort(), forMode: .default)
            self.readySemaphore.signal()
            CFRunLoopRun()
        }
        worker.name = "com.gotoo.throttled-upload-stream-runloop"
        worker.qualityOfService = .utility
        state.withLockUnchecked { state in
            state.thread = worker
        }
        worker.start()
        readySemaphore.wait()
    }

    func perform(_ work: @escaping @Sendable () -> Void) {
        let runLoop = state.withLockUnchecked { $0.cfRunLoop }
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            work()
        }
        CFRunLoopWakeUp(runLoop)
    }

    func performSync(_ work: @escaping @Sendable () -> Void) {
        let currentThread = Thread.current
        let isSameThread = state.withLockUnchecked { $0.thread === currentThread }
        if isSameThread {
            work()
            return
        }
        let semaphore = DispatchSemaphore(value: 0)
        perform {
            work()
            semaphore.signal()
        }
        semaphore.wait()
    }
}

/// Lock-free sequential wrapper for passing a `FileHandle` across `BlockingIOExecutor.run` hops
/// within a single `ThrottledUploadStream.pumpFile` task.
private final class SequentialFileHandleBox: @unchecked Sendable {
    let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
    }
}

/// Transfers an `OutputStream` reference across `@Sendable` RunLoop setup/teardown closures.
private struct SendableOutputStreamBox: @unchecked Sendable {
    let stream: OutputStream
}

/// Wraps a source file or in-memory `Data` payload in a native Foundation bound `InputStream`
/// whose producer task acquires upload tokens from `TransferBandwidthLimiter` before yielding each chunk.
internal final class ThrottledUploadStream: @unchecked Sendable {

    enum Source: Sendable {
        case file(URL)
        case data(Data)
    }

    private final class WriteStreamEventBridge: NSObject, StreamDelegate, @unchecked Sendable {
        private weak var owner: ThrottledUploadStream?

        func attach(to owner: ThrottledUploadStream) {
            self.owner = owner
        }

        func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
            guard let owner else { return }
            if eventCode.contains(.errorOccurred) || eventCode.contains(.endEncountered) {
                owner.handleStreamEvent(canWrite: false)
            } else if eventCode.contains(.hasSpaceAvailable) {
                owner.handleStreamEvent(canWrite: true)
            }
        }
    }

    private static let allocationCounter = OSAllocatedUnfairLock(initialState: 0)

    internal static var allocationCountForTesting: Int {
        allocationCounter.withLock { $0 }
    }

    let inputStream: InputStream

    private let lock = NSLock()
    private let outputStreamBox: SendableOutputStreamBox
    private let streamBridge: WriteStreamEventBridge
    private let onFileReadForTesting: (@Sendable () -> Void)?
    private var producerTask: Task<Void, Never>?
    private var spaceContinuation: CheckedContinuation<Bool, Never>?
    private var backpressureWaitCount = 0
    private var isClosed = false

    internal var backpressureWaitCountForTesting: Int {
        lock.withLock { backpressureWaitCount }
    }

    internal var pollSleepCountForTesting: Int {
        0
    }

    init?(
        source: Source,
        chunkSize: Int = 32 * 1024,
        bufferSize: Int = 64 * 1024,
        limiter: TransferBandwidthLimiter = .shared,
        onFileReadForTesting: (@Sendable () -> Void)? = nil
    ) {
        var readStream: InputStream?
        var writeStream: OutputStream?
        Stream.getBoundStreams(
            withBufferSize: max(8 * 1024, bufferSize),
            inputStream: &readStream,
            outputStream: &writeStream
        )
        guard let boundInput = readStream, let boundOutput = writeStream else {
            return nil
        }

        Self.allocationCounter.withLock { $0 += 1 }

        let streamBox = SendableOutputStreamBox(stream: boundOutput)
        let bridge = WriteStreamEventBridge()
        self.inputStream = boundInput
        self.outputStreamBox = streamBox
        self.streamBridge = bridge
        self.onFileReadForTesting = onFileReadForTesting

        bridge.attach(to: self)
        StreamRunLoopThread.shared.performSync {
            streamBox.stream.delegate = bridge
            streamBox.stream.schedule(in: RunLoop.current, forMode: .default)
            streamBox.stream.open()
        }

        let effectiveChunkSize = max(4 * 1024, chunkSize)
        self.producerTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.pump(source: source, chunkSize: effectiveChunkSize, limiter: limiter)
        }
    }

    deinit {
        cancel()
    }

    func cancel() {
        let cleanup: (task: Task<Void, Never>?, continuation: CheckedContinuation<Bool, Never>?, shouldClose: Bool) = lock.withLock {
            let task = producerTask
            producerTask = nil
            let pending = spaceContinuation
            spaceContinuation = nil
            let shouldClose = !isClosed
            if shouldClose {
                isClosed = true
            }
            return (task, pending, shouldClose)
        }
        cleanup.task?.cancel()
        cleanup.continuation?.resume(returning: false)
        if cleanup.shouldClose {
            scheduleStreamTeardown()
        }
    }

    private func closeOutputStreamIfNeeded() {
        let cleanup: (continuation: CheckedContinuation<Bool, Never>?, shouldClose: Bool) = lock.withLock {
            let pending = spaceContinuation
            spaceContinuation = nil
            let shouldClose = !isClosed
            if shouldClose {
                isClosed = true
            }
            return (pending, shouldClose)
        }
        cleanup.continuation?.resume(returning: false)
        if cleanup.shouldClose {
            scheduleStreamTeardown()
        }
    }

    private func scheduleStreamTeardown() {
        let streamBox = self.outputStreamBox
        let bridge = self.streamBridge
        let streamLock = self.lock
        StreamRunLoopThread.shared.perform {
            streamLock.withLock {
                streamBox.stream.delegate = nil
                streamBox.stream.remove(from: RunLoop.current, forMode: .default)
                streamBox.stream.close()
            }
            _ = bridge
        }
    }

    private func handleStreamEvent(canWrite: Bool) {
        let outcome: (continuation: CheckedContinuation<Bool, Never>?, result: Bool) = lock.withLock {
            let pending = spaceContinuation
            spaceContinuation = nil
            if isClosed {
                return (pending, false)
            }
            let status = outputStreamBox.stream.streamStatus
            let alive = status != .closed && status != .error
            return (pending, canWrite && alive)
        }
        outcome.continuation?.resume(returning: outcome.result)
    }

    private func pump(source: Source, chunkSize: Int, limiter: TransferBandwidthLimiter) async {
        defer { closeOutputStreamIfNeeded() }

        switch source {
        case .data(let payload):
            var offset = 0
            let total = payload.count
            while offset < total {
                if Task.isCancelled || isStreamClosedOrErrored() { return }
                let end = min(total, offset + chunkSize)
                let slice = payload[offset..<end]
                do {
                    try await limiter.acquire(bytes: slice.count, direction: .upload)
                } catch {
                    return
                }
                if !(await writeAll(slice)) {
                    return
                }
                offset = end
            }

        case .file(let fileURL):
            await pumpFile(fileURL: fileURL, chunkSize: chunkSize, limiter: limiter)
        }
    }

    private func pumpFile(fileURL: URL, chunkSize: Int, limiter: TransferBandwidthLimiter) async {
        let handleBox = await BlockingIOExecutor.run(qos: .utility) {
            (try? FileHandle(forReadingFrom: fileURL)).map(SequentialFileHandleBox.init)
        }
        guard let handleBox else {
            return
        }

        let onFileRead = self.onFileReadForTesting
        while !Task.isCancelled && !isStreamClosedOrErrored() {
            let chunk = await BlockingIOExecutor.run(qos: .utility) {
                onFileRead?()
                return try? handleBox.handle.read(upToCount: chunkSize)
            }
            guard let chunk, !chunk.isEmpty else {
                break
            }
            do {
                try await limiter.acquire(bytes: chunk.count, direction: .upload)
            } catch {
                break
            }
            if !(await writeAll(chunk)) {
                break
            }
        }

        await BlockingIOExecutor.run(qos: .utility) {
            try? handleBox.handle.close()
        }
    }

    private func isStreamClosedOrErrored() -> Bool {
        lock.withLock {
            if isClosed { return true }
            let status = outputStreamBox.stream.streamStatus
            return status == .closed || status == .error
        }
    }

    private func writeAll(_ bytes: Data) async -> Bool {
        var offset = 0
        let total = bytes.count
        while offset < total {
            if Task.isCancelled || isStreamClosedOrErrored() {
                return false
            }
            let writeResult: Int? = bytes.withUnsafeBytes { rawBuffer in
                guard let basePtr = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return total - offset
                }
                return lock.withLock {
                    if isClosed { return -1 }
                    let status = outputStreamBox.stream.streamStatus
                    if status == .closed || status == .error { return -1 }
                    guard outputStreamBox.stream.hasSpaceAvailable else { return nil }
                    return outputStreamBox.stream.write(basePtr.advanced(by: offset), maxLength: total - offset)
                }
            }
            if let written = writeResult {
                if written <= 0 {
                    return false
                }
                offset += written
            } else {
                let canContinue = await waitForSpaceAvailable()
                if !canContinue {
                    return false
                }
            }
        }
        return true
    }

    private func waitForSpaceAvailable() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let immediateResult: Bool? = lock.withLock {
                    if isClosed || Task.isCancelled {
                        return false
                    }
                    let status = outputStreamBox.stream.streamStatus
                    if status == .closed || status == .error {
                        return false
                    }
                    if outputStreamBox.stream.hasSpaceAvailable {
                        return true
                    }
                    backpressureWaitCount += 1
                    spaceContinuation = continuation
                    return nil
                }
                if let immediateResult {
                    continuation.resume(returning: immediateResult)
                }
            }
        } onCancel: { [weak self] in
            guard let self else { return }
            let pending: CheckedContinuation<Bool, Never>? = self.lock.withLock {
                let current = self.spaceContinuation
                self.spaceContinuation = nil
                return current
            }
            pending?.resume(returning: false)
        }
    }
}

internal typealias DownloadThrottleController = TransferThrottleController

/// Manages balanced 1-to-1 `suspend()` / `resume()` TCP backpressure pacing for streamed
/// `URLSessionTask` downloads and native `URLSessionUploadTask` uploads when limits are enabled.
internal final class TransferThrottleController: Sendable {

    private struct State {
        weak var task: URLSessionTask?
        var isSuspendedForThrottle = false
        var isFinished = false
        var pendingDeficitBytes = 0
        var activeWaitTask: Task<Void, Never>?
    }

    private let direction: TransferDirection
    private let limiter: TransferBandwidthLimiter
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(direction: TransferDirection = .download, limiter: TransferBandwidthLimiter = .shared) {
        self.direction = direction
        self.limiter = limiter
    }

    deinit {
        cancel()
    }

    func pace(receivedBytes: Int, for sessionTask: URLSessionTask) {
        pace(bytes: receivedBytes, for: sessionTask)
    }

    func pace(bytes: Int, for sessionTask: URLSessionTask) {
        guard bytes > 0 else { return }
        if limiter.currentLimitKBps(for: direction) <= 0 {
            return
        }

        let deficit = limiter.tryConsumeImmediately(bytes: bytes, direction: direction)
        guard deficit > 0 else { return }

        let shouldStartWaiter: Bool = state.withLockUnchecked { state in
            if state.isFinished { return false }
            state.task = sessionTask
            state.pendingDeficitBytes += deficit
            if state.isSuspendedForThrottle {
                return false
            }
            state.isSuspendedForThrottle = true
            return true
        }

        guard shouldStartWaiter else { return }
        sessionTask.suspend()

        // Ordering invariant: `cancel()` only resumes `task` once `activeWaitTask` is published.
        // If `cancel()` raced with `sessionTask.suspend()` before we publish `activeWaitTask`,
        // we observe `isFinished == true` here and balance the suspend with an immediate `resume()`.
        let shouldSpawnWaiter: Bool = state.withLockUnchecked { state in
            guard !state.isFinished else {
                state.isSuspendedForThrottle = false
                state.task = nil
                return false
            }
            return true
        }
        guard shouldSpawnWaiter else {
            sessionTask.resume()
            return
        }

        let waitTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.drainDeficitAndResume()
        }
        let shouldResumeAfterFinish: Bool = state.withLockUnchecked { state in
            guard !state.isFinished else {
                state.isSuspendedForThrottle = false
                state.task = nil
                waitTask.cancel()
                return true
            }
            state.activeWaitTask = waitTask
            return false
        }
        if shouldResumeAfterFinish {
            sessionTask.resume()
        }
    }

    func cancel() {
        let cleanup: (waitTask: Task<Void, Never>?, taskToResume: URLSessionTask?) = state.withLockUnchecked { state in
            state.isFinished = true
            state.pendingDeficitBytes = 0
            let currentWait = state.activeWaitTask
            state.activeWaitTask = nil
            // Only resume when `activeWaitTask` was already published (meaning `sessionTask.suspend()`
            // has completed and `pace()` will not handle the post-suspend `isFinished` fallback).
            let suspendedTask = (currentWait != nil && state.isSuspendedForThrottle) ? state.task : nil
            state.isSuspendedForThrottle = false
            state.task = nil
            return (currentWait, suspendedTask)
        }
        cleanup.waitTask?.cancel()
        cleanup.taskToResume?.resume()
    }

    private func drainDeficitAndResume() async {
        while true {
            let step: (deficit: Int, taskToResume: URLSessionTask?) = state.withLockUnchecked { state in
                if state.isFinished {
                    state.activeWaitTask = nil
                    return (0, nil)
                }
                if state.pendingDeficitBytes > 0 {
                    let amount = state.pendingDeficitBytes
                    state.pendingDeficitBytes = 0
                    return (amount, nil)
                }
                state.activeWaitTask = nil
                guard state.isSuspendedForThrottle else { return (0, nil) }
                state.isSuspendedForThrottle = false
                return (0, state.task)
            }
            if step.deficit > 0 {
                do {
                    try await limiter.acquire(bytes: step.deficit, direction: direction)
                } catch {
                    return
                }
                continue
            }
            step.taskToResume?.resume()
            return
        }
    }
}
