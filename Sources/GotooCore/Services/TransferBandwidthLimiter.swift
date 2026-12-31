import Foundation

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

    private struct BucketState {
        var tokens: Double = 0
        var lastRefill: ContinuousClock.Instant?
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    }

    private let lock = NSLock()
    private let limitProvider: @Sendable (TransferDirection) -> Int
    private let clock = ContinuousClock()
    private let minBurstBytes: Double
    private let maxBurstBytes: Double
    private let burstWindowSeconds: Double
    private let maxWaitSliceSeconds: Double

    // Guarded by `lock`.
    private nonisolated(unsafe) var uploadBucket = BucketState()
    private nonisolated(unsafe) var downloadBucket = BucketState()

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

        return lock.withLock {
            var bucket = bucketFor(direction)
            refill(&bucket, now: now, bytesPerSecond: bytesPerSecond, capacity: capacity)

            let requested = Double(bytes)
            if bucket.tokens >= requested {
                bucket.tokens -= requested
                setBucket(bucket, for: direction)
                return 0
            }

            let consumed = floor(max(0, bucket.tokens))
            if consumed > 0 {
                bucket.tokens -= consumed
            }
            setBucket(bucket, for: direction)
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

            let stepOutcome: (consumed: Int, waitSeconds: Double) = lock.withLock {
                var bucket = bucketFor(direction)
                refill(&bucket, now: now, bytesPerSecond: bytesPerSecond, capacity: capacity)

                let step = min(remaining, max(1, Int(capacity)))
                let stepDouble = Double(step)
                if bucket.tokens >= stepDouble {
                    bucket.tokens -= stepDouble
                    setBucket(bucket, for: direction)
                    return (step, 0)
                }

                let available = floor(max(0, bucket.tokens))
                if available >= 1 {
                    bucket.tokens -= available
                    setBucket(bucket, for: direction)
                    return (Int(available), 0)
                }

                let deficit = max(1.0, stepDouble - bucket.tokens)
                let wait = min(deficit / bytesPerSecond, maxWaitSliceSeconds)
                setBucket(bucket, for: direction)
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
        let pendingWaiters: [CheckedContinuation<Void, any Error>] = lock.withLock {
            let up = Array(uploadBucket.waiters.values)
            let down = Array(downloadBucket.waiters.values)
            uploadBucket.waiters.removeAll()
            downloadBucket.waiters.removeAll()
            return up + down
        }
        for continuation in pendingWaiters {
            continuation.resume()
        }
    }

    /// Number of active waiting continuations (exposed for deterministic unit tests).
    internal var activeWaiterCountForTesting: Int {
        lock.withLock { uploadBucket.waiters.count + downloadBucket.waiters.count }
    }

    private func bucketCapacity(bytesPerSecond: Double) -> Double {
        min(maxBurstBytes, max(minBurstBytes, bytesPerSecond * burstWindowSeconds))
    }

    private func bucketFor(_ direction: TransferDirection) -> BucketState {
        switch direction {
        case .upload:
            return uploadBucket
        case .download:
            return downloadBucket
        }
    }

    private func setBucket(_ bucket: BucketState, for direction: TransferDirection) {
        switch direction {
        case .upload:
            uploadBucket = bucket
        case .download:
            downloadBucket = bucket
        }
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

        let timerTask = Task<Void, Never> { [weak self] in
            do {
                try await Task.sleep(for: .nanoseconds(sleepNanos))
            } catch {
                return
            }
            self?.resumeWaiter(id: waiterID, direction: direction, with: .success(()))
        }
        defer { timerTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let shouldResumeCancelled: Bool = lock.withLock {
                    if Task.isCancelled {
                        return true
                    }
                    switch direction {
                    case .upload:
                        uploadBucket.waiters[waiterID] = continuation
                    case .download:
                        downloadBucket.waiters[waiterID] = continuation
                    }
                    return false
                }
                if shouldResumeCancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: { [weak self] in
            timerTask.cancel()
            self?.resumeWaiter(id: waiterID, direction: direction, with: .failure(CancellationError()))
        }
    }

    private func resumeWaiter(
        id: UUID,
        direction: TransferDirection,
        with result: Result<Void, any Error>
    ) {
        let continuation: CheckedContinuation<Void, any Error>? = lock.withLock {
            switch direction {
            case .upload:
                return uploadBucket.waiters.removeValue(forKey: id)
            case .download:
                return downloadBucket.waiters.removeValue(forKey: id)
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

/// Wraps a source file or in-memory `Data` payload in a native Foundation bound `InputStream`
/// whose producer task acquires upload tokens from `TransferBandwidthLimiter` before yielding each chunk.
internal final class ThrottledUploadStream: @unchecked Sendable {

    enum Source: Sendable {
        case file(URL)
        case data(Data)
    }

    let inputStream: InputStream

    private let lock = NSLock()
    private let outputStream: OutputStream
    private var producerTask: Task<Void, Never>?
    private var isClosed = false

    init?(
        source: Source,
        chunkSize: Int = 32 * 1024,
        bufferSize: Int = 64 * 1024,
        limiter: TransferBandwidthLimiter = .shared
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
        self.inputStream = boundInput
        self.outputStream = boundOutput

        let effectiveChunkSize = max(4 * 1024, chunkSize)
        boundOutput.open()

        self.producerTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.pump(source: source, chunkSize: effectiveChunkSize, limiter: limiter)
        }
    }

    deinit {
        cancel()
    }

    func cancel() {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            let task = producerTask
            producerTask = nil
            if !isClosed {
                isClosed = true
                outputStream.close()
            }
            return task
        }
        taskToCancel?.cancel()
    }

    private func closeOutputStreamIfNeeded() {
        lock.withLock {
            if !isClosed {
                isClosed = true
                outputStream.close()
            }
        }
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
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
            defer { try? handle.close() }
            while true {
                if Task.isCancelled || isStreamClosedOrErrored() { return }
                guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                    return
                }
                do {
                    try await limiter.acquire(bytes: chunk.count, direction: .upload)
                } catch {
                    return
                }
                if !(await writeAll(chunk)) {
                    return
                }
            }
        }
    }

    private func isStreamClosedOrErrored() -> Bool {
        lock.withLock {
            if isClosed { return true }
            let status = outputStream.streamStatus
            return status == .closed || status == .error
        }
    }

    private func writeAll(_ bytes: Data) async -> Bool {
        var offset = 0
        var backoffMs: Int64 = 1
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
                    let status = outputStream.streamStatus
                    if status == .closed || status == .error { return -1 }
                    guard outputStream.hasSpaceAvailable else { return nil }
                    return outputStream.write(basePtr.advanced(by: offset), maxLength: total - offset)
                }
            }
            if let written = writeResult {
                if written <= 0 {
                    return false
                }
                offset += written
                backoffMs = 1
            } else {
                do {
                    try await Task.sleep(for: .milliseconds(backoffMs))
                } catch {
                    return false
                }
                backoffMs = min(5, backoffMs + 1)
            }
        }
        return true
    }
}

/// Manages balanced 1-to-1 `suspend()` / `resume()` TCP backpressure pacing for a streamed
/// `URLSessionDataTask` download.
internal final class DownloadThrottleController: @unchecked Sendable {

    private let lock = NSLock()
    private let limiter: TransferBandwidthLimiter
    private weak var task: URLSessionTask?
    private var isSuspendedForThrottle = false
    private var isFinished = false
    private var pendingDeficitBytes = 0
    private var activeWaitTask: Task<Void, Never>?

    init(limiter: TransferBandwidthLimiter = .shared) {
        self.limiter = limiter
    }

    deinit {
        cancel()
    }

    func pace(receivedBytes: Int, for sessionTask: URLSessionTask) {
        guard receivedBytes > 0 else { return }
        if limiter.currentLimitKBps(for: .download) <= 0 {
            return
        }

        let deficit = limiter.tryConsumeImmediately(bytes: receivedBytes, direction: .download)
        guard deficit > 0 else { return }

        let shouldStartWaiter: Bool = lock.withLock {
            if isFinished { return false }
            task = sessionTask
            pendingDeficitBytes += deficit
            if isSuspendedForThrottle {
                return false
            }
            isSuspendedForThrottle = true
            return true
        }

        guard shouldStartWaiter else { return }
        sessionTask.suspend()

        // Ordering invariant: `cancel()` only resumes `task` once `activeWaitTask` is published.
        // If `cancel()` raced with `sessionTask.suspend()` before we publish `activeWaitTask`,
        // we observe `isFinished == true` here and balance the suspend with an immediate `resume()`.
        let shouldSpawnWaiter: Bool = lock.withLock {
            guard !isFinished else {
                isSuspendedForThrottle = false
                task = nil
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
        let shouldResumeAfterFinish: Bool = lock.withLock {
            guard !isFinished else {
                isSuspendedForThrottle = false
                task = nil
                waitTask.cancel()
                return true
            }
            activeWaitTask = waitTask
            return false
        }
        if shouldResumeAfterFinish {
            sessionTask.resume()
        }
    }

    func cancel() {
        let cleanup: (waitTask: Task<Void, Never>?, taskToResume: URLSessionTask?) = lock.withLock {
            isFinished = true
            pendingDeficitBytes = 0
            let currentWait = activeWaitTask
            activeWaitTask = nil
            // Only resume when `activeWaitTask` was already published (meaning `sessionTask.suspend()`
            // has completed and `pace()` will not handle the post-suspend `isFinished` fallback).
            let suspendedTask = (currentWait != nil && isSuspendedForThrottle) ? task : nil
            isSuspendedForThrottle = false
            task = nil
            return (currentWait, suspendedTask)
        }
        cleanup.waitTask?.cancel()
        cleanup.taskToResume?.resume()
    }

    private func drainDeficitAndResume() async {
        while true {
            let step: (deficit: Int, taskToResume: URLSessionTask?) = lock.withLock {
                if isFinished {
                    activeWaitTask = nil
                    return (0, nil)
                }
                if pendingDeficitBytes > 0 {
                    let amount = pendingDeficitBytes
                    pendingDeficitBytes = 0
                    return (amount, nil)
                }
                activeWaitTask = nil
                guard isSuspendedForThrottle else { return (0, nil) }
                isSuspendedForThrottle = false
                return (0, task)
            }
            if step.deficit > 0 {
                do {
                    try await limiter.acquire(bytes: step.deficit, direction: .download)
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
