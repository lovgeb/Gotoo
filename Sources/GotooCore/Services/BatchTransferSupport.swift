import Foundation
import os

internal final class BatchTransferProgressAggregator: Sendable {
    private struct State: Sendable {
        var perItemCompleted: [Int64]
        var completedIndices = Set<Int>()
        var highWaterBytes: Int64 = 0
        var highWaterRatio: Double = 0
    }

    private struct DeliveryState: Sendable {
        var emittedBytes: Int64 = -1
        var emittedRatio: Double = -1
    }

    private let deliveryLock = NSLock()
    private let itemSizes: [Int64]
    private let totalBytes: Int64
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let state: OSAllocatedUnfairLock<State>
    private let deliveryState = OSAllocatedUnfairLock(initialState: DeliveryState())

    init(
        itemSizes: [Int64],
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        self.itemSizes = itemSizes.map { max(0, $0) }
        self.totalBytes = self.itemSizes.reduce(0, +)
        self.onProgress = onProgress
        self.state = OSAllocatedUnfairLock(
            initialState: State(perItemCompleted: Array(repeating: 0, count: itemSizes.count))
        )
    }

    func update(index: Int, bytesSent: Int64, expectedBytes: Int64) {
        let sample = state.withLock { state -> (Double, Int64, Int64)? in
            guard index >= 0 && index < state.perItemCompleted.count else { return nil }
            let cap = max(itemSizes[index], max(0, expectedBytes))
            let clamped = cap > 0 ? min(cap, max(0, bytesSent)) : max(0, bytesSent)
            if clamped > state.perItemCompleted[index] {
                state.perItemCompleted[index] = clamped
            }
            return buildSampleLocked(&state)
        }
        if let sample {
            deliver(sample)
        }
    }

    func markCompleted(index: Int) {
        let sample = state.withLock { state -> (Double, Int64, Int64)? in
            guard index >= 0 && index < state.perItemCompleted.count else { return nil }
            state.completedIndices.insert(index)
            if itemSizes[index] > state.perItemCompleted[index] {
                state.perItemCompleted[index] = itemSizes[index]
            }
            return buildSampleLocked(&state)
        }
        if let sample {
            deliver(sample)
        }
    }

    func finishAll() {
        let total = state.withLock { state -> Int64 in
            state.highWaterBytes = totalBytes
            state.highWaterRatio = 1.0
            return totalBytes
        }
        deliver((1.0, total, total), force: true)
    }

    private func deliver(_ sample: (Double, Int64, Int64), force: Bool = false) {
        guard let onProgress else { return }
        deliveryLock.withLock {
            let payload: (Double, Int64, Int64)? = deliveryState.withLock { ds in
                let nextRatio = max(ds.emittedRatio, sample.0)
                let nextBytes = max(ds.emittedBytes, sample.1)
                let nextTotal = max(nextBytes, sample.2)
                if !force && nextRatio == ds.emittedRatio && nextBytes == ds.emittedBytes {
                    return nil
                }
                ds.emittedRatio = nextRatio
                ds.emittedBytes = nextBytes
                return (nextRatio, nextBytes, nextTotal)
            }
            if let (nextRatio, nextBytes, nextTotal) = payload {
                onProgress(nextRatio, nextBytes, nextTotal)
            }
        }
    }

    private func buildSampleLocked(_ state: inout State) -> (Double, Int64, Int64)? {
        let sum = state.perItemCompleted.reduce(0, +)
        let targetTotal = max(totalBytes, sum)
        let nextBytes = max(state.highWaterBytes, min(targetTotal, sum))
        let rawRatio: Double
        if targetTotal > 0 {
            rawRatio = min(0.99, Double(nextBytes) / Double(targetTotal))
        } else {
            rawRatio = min(0.99, Double(state.completedIndices.count) / Double(max(1, itemSizes.count)))
        }
        let nextRatio = max(state.highWaterRatio, rawRatio)
        if nextBytes == state.highWaterBytes && nextRatio == state.highWaterRatio {
            return nil
        }
        state.highWaterBytes = nextBytes
        state.highWaterRatio = nextRatio
        return (nextRatio, nextBytes, targetTotal)
    }
}

internal final class ActiveTransferRegistry<Key: Hashable, Handle>: @unchecked Sendable {
    private enum RegisterAction {
        case none
        case cancel
        case pause
    }

    private let lock = NSLock()
    private let retainOnPause: Bool
    private let onCancel: @Sendable (Handle) -> Void
    private let onPause: @Sendable (Handle) -> Void
    private let onResume: (@Sendable (Handle) -> Void)?
    private var handles: [Key: Handle] = [:]
    private var cancelled = false
    private var paused = false

    init(
        retainOnPause: Bool,
        onCancel: @escaping @Sendable (Handle) -> Void,
        onPause: @escaping @Sendable (Handle) -> Void,
        onResume: (@Sendable (Handle) -> Void)? = nil
    ) {
        self.retainOnPause = retainOnPause
        self.onCancel = onCancel
        self.onPause = onPause
        self.onResume = onResume
    }

    func bind(to taskItem: TaskQueue.TaskItem) {
        let previousCancel = taskItem.cancelHook
        taskItem.cancelHook = {
            self.cancelAll()
            previousCancel?()
        }
        let previousPause = taskItem.pauseHook
        taskItem.pauseHook = {
            self.pauseAll()
            previousPause?()
        }
        let previousResume = taskItem.resumeHook
        taskItem.resumeHook = {
            self.resumeAll()
            previousResume?()
        }
        if taskItem.isCancelled {
            cancelAll()
        } else if taskItem.isPaused {
            pauseAll()
        }
    }

    func register(_ handle: Handle, key: Key) {
        let action: RegisterAction = lock.withLock {
            if cancelled {
                return .cancel
            }
            if paused {
                if retainOnPause {
                    handles[key] = handle
                }
                return .pause
            }
            handles[key] = handle
            return .none
        }
        switch action {
        case .none:
            break
        case .cancel:
            onCancel(handle)
        case .pause:
            onPause(handle)
        }
    }

    func unregister(key: Key) {
        _ = lock.withLock {
            handles.removeValue(forKey: key)
        }
    }

    func cancelAll() {
        let active: [Handle] = lock.withLock {
            cancelled = true
            let list = Array(handles.values)
            handles.removeAll()
            return list
        }
        for handle in active {
            onCancel(handle)
        }
    }

    func pauseAll() {
        let active: [Handle] = lock.withLock {
            guard !cancelled else { return [] }
            paused = true
            let list = Array(handles.values)
            if !retainOnPause {
                handles.removeAll()
            }
            return list
        }
        for handle in active {
            onPause(handle)
        }
    }

    func resumeAll() {
        let active: [Handle] = lock.withLock {
            guard !cancelled else { return [] }
            paused = false
            return onResume != nil ? Array(handles.values) : []
        }
        guard let onResume else { return }
        for handle in active {
            onResume(handle)
        }
    }
}

extension ActiveTransferRegistry where Key == Int, Handle == URLSessionTask {
    static func makeURLSessionTaskRegistry() -> ActiveTransferRegistry<Int, URLSessionTask> {
        ActiveTransferRegistry<Int, URLSessionTask>(
            retainOnPause: true,
            onCancel: { $0.cancel() },
            onPause: { $0.suspend() },
            onResume: { $0.resume() }
        )
    }
}

extension ActiveTransferRegistry where Key == ObjectIdentifier, Handle == Process {
    static func makeSubprocessRegistry() -> ActiveTransferRegistry<ObjectIdentifier, Process> {
        ActiveTransferRegistry<ObjectIdentifier, Process>(
            retainOnPause: false,
            onCancel: { process in
                if process.isRunning {
                    process.terminate()
                }
            },
            onPause: { process in
                if process.isRunning {
                    process.terminate()
                }
            }
        )
    }
}

internal final class ConcurrentRatioProgressAggregator: @unchecked Sendable {
    private let lock = NSLock()
    private let deliveryLock = NSLock()
    private let itemCount: Int
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private var perItemRatio: [Double]
    private var perItemDoneBytes: [Int64]
    private var perItemTotalBytes: [Int64]
    private var highWaterRatio: Double = 0
    private var highWaterBytes: Int64 = 0
    private var emittedRatio: Double = -1
    private var emittedBytes: Int64 = -1

    init(
        itemCount: Int,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        let count = max(0, itemCount)
        self.itemCount = count
        self.onProgress = onProgress
        self.perItemRatio = Array(repeating: 0, count: count)
        self.perItemDoneBytes = Array(repeating: 0, count: count)
        self.perItemTotalBytes = Array(repeating: 0, count: count)
    }

    func update(index: Int, ratio: Double, bytesCompleted: Int64 = 0, bytesTotal: Int64 = 0) {
        let sample: (Double, Int64, Int64)? = lock.withLock {
            guard index >= 0 && index < perItemRatio.count else { return nil }
            let clampedRatio = min(1.0, max(0.0, ratio))
            if clampedRatio > perItemRatio[index] {
                perItemRatio[index] = clampedRatio
            }
            let safeDone = max(0, bytesCompleted)
            let safeTotal = max(safeDone, max(0, bytesTotal))
            if safeDone > perItemDoneBytes[index] {
                perItemDoneBytes[index] = safeDone
            }
            if safeTotal > perItemTotalBytes[index] {
                perItemTotalBytes[index] = safeTotal
            }
            return buildSampleLocked()
        }
        if let sample {
            deliver(sample)
        }
    }

    func markCompleted(index: Int) {
        let sample: (Double, Int64, Int64)? = lock.withLock {
            guard index >= 0 && index < perItemRatio.count else { return nil }
            perItemRatio[index] = 1.0
            if perItemTotalBytes[index] > perItemDoneBytes[index] {
                perItemDoneBytes[index] = perItemTotalBytes[index]
            }
            return buildSampleLocked()
        }
        if let sample {
            deliver(sample)
        }
    }

    func finishAll() {
        let finalSample: (Int64, Int64) = lock.withLock {
            highWaterRatio = 1.0
            let sumDone = perItemDoneBytes.reduce(0, +)
            let sumTotal = perItemTotalBytes.reduce(0, +)
            let finalTotal = max(max(sumTotal, sumDone), highWaterBytes)
            if finalTotal > 0 {
                highWaterBytes = finalTotal
                return (finalTotal, finalTotal)
            }
            let count64 = Int64(itemCount)
            highWaterBytes = count64
            return (count64, count64)
        }
        deliver((1.0, finalSample.0, finalSample.1), force: true)
    }

    private func deliver(_ sample: (Double, Int64, Int64), force: Bool = false) {
        guard let onProgress else { return }
        deliveryLock.withLock {
            let nextRatio = max(emittedRatio, sample.0)
            let nextBytes = max(emittedBytes, sample.1)
            let nextTotal = max(nextBytes, sample.2)
            if !force && nextRatio == emittedRatio && nextBytes == emittedBytes {
                return
            }
            emittedRatio = nextRatio
            emittedBytes = nextBytes
            onProgress(nextRatio, nextBytes, nextTotal)
        }
    }

    private func buildSampleLocked() -> (Double, Int64, Int64)? {
        let ratioSum = perItemRatio.reduce(0, +)
        let rawRatio = min(0.99, ratioSum / Double(max(1, itemCount)))
        let nextRatio = max(highWaterRatio, rawRatio)
        let doneSum = perItemDoneBytes.reduce(0, +)
        let totalSum = perItemTotalBytes.reduce(0, +)
        let nextBytes = max(highWaterBytes, doneSum)
        let targetTotal = max(nextBytes, totalSum)
        if nextRatio == highWaterRatio && nextBytes == highWaterBytes {
            return nil
        }
        highWaterRatio = nextRatio
        highWaterBytes = nextBytes
        return (nextRatio, nextBytes, targetTotal)
    }
}
