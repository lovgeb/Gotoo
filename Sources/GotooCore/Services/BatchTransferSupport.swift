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

internal final class ActiveTransferRegistry<Key: Hashable, Handle>: Sendable {
    private enum RegisterAction {
        case none
        case cancel
        case pause
    }

    private struct State {
        var handles: [Key: Handle] = [:]
        var cancelled = false
        var paused = false
    }

    private let retainOnPause: Bool
    private let onCancel: @Sendable (Handle) -> Void
    private let onPause: @Sendable (Handle) -> Void
    private let onResume: (@Sendable (Handle) -> Void)?
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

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
        let action: RegisterAction = state.withLockUnchecked { state in
            if state.cancelled {
                return .cancel
            }
            if state.paused {
                if retainOnPause {
                    state.handles[key] = handle
                }
                return .pause
            }
            state.handles[key] = handle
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
        _ = state.withLockUnchecked {
            $0.handles.removeValue(forKey: key)
        }
    }

    func cancelAll() {
        let active: [Handle] = state.withLockUnchecked { state in
            state.cancelled = true
            let list = Array(state.handles.values)
            state.handles.removeAll()
            return list
        }
        for handle in active {
            onCancel(handle)
        }
    }

    func pauseAll() {
        let active: [Handle] = state.withLockUnchecked { state in
            guard !state.cancelled else { return [] }
            state.paused = true
            let list = Array(state.handles.values)
            if !retainOnPause {
                state.handles.removeAll()
            }
            return list
        }
        for handle in active {
            onPause(handle)
        }
    }

    func resumeAll() {
        let active: [Handle] = state.withLockUnchecked { state in
            guard !state.cancelled else { return [] }
            state.paused = false
            return onResume != nil ? Array(state.handles.values) : []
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
    private struct State: Sendable {
        var perItemRatio: [Double]
        var perItemDoneBytes: [Int64]
        var perItemTotalBytes: [Int64]
        var highWaterRatio: Double = 0
        var highWaterBytes: Int64 = 0
    }

    private let deliveryLock = NSLock()
    private let itemCount: Int
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let state: OSAllocatedUnfairLock<State>
    private var emittedRatio: Double = -1
    private var emittedBytes: Int64 = -1

    init(
        itemCount: Int,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        let count = max(0, itemCount)
        self.itemCount = count
        self.onProgress = onProgress
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                perItemRatio: Array(repeating: 0, count: count),
                perItemDoneBytes: Array(repeating: 0, count: count),
                perItemTotalBytes: Array(repeating: 0, count: count)
            )
        )
    }

    func update(index: Int, ratio: Double, bytesCompleted: Int64 = 0, bytesTotal: Int64 = 0) {
        let sample = state.withLock { state -> (Double, Int64, Int64)? in
            guard index >= 0 && index < state.perItemRatio.count else { return nil }
            let clampedRatio = min(1.0, max(0.0, ratio))
            if clampedRatio > state.perItemRatio[index] {
                state.perItemRatio[index] = clampedRatio
            }
            let safeDone = max(0, bytesCompleted)
            let safeTotal = max(safeDone, max(0, bytesTotal))
            if safeDone > state.perItemDoneBytes[index] {
                state.perItemDoneBytes[index] = safeDone
            }
            if safeTotal > state.perItemTotalBytes[index] {
                state.perItemTotalBytes[index] = safeTotal
            }
            return buildSampleLocked(&state)
        }
        if let sample {
            deliver(sample)
        }
    }

    func markCompleted(index: Int) {
        let sample = state.withLock { state -> (Double, Int64, Int64)? in
            guard index >= 0 && index < state.perItemRatio.count else { return nil }
            state.perItemRatio[index] = 1.0
            if state.perItemTotalBytes[index] > state.perItemDoneBytes[index] {
                state.perItemDoneBytes[index] = state.perItemTotalBytes[index]
            }
            return buildSampleLocked(&state)
        }
        if let sample {
            deliver(sample)
        }
    }

    func finishAll() {
        let finalSample = state.withLock { state -> (Int64, Int64) in
            state.highWaterRatio = 1.0
            let sumDone = state.perItemDoneBytes.reduce(0, +)
            let sumTotal = state.perItemTotalBytes.reduce(0, +)
            let finalTotal = max(max(sumTotal, sumDone), state.highWaterBytes)
            if finalTotal > 0 {
                state.highWaterBytes = finalTotal
                return (finalTotal, finalTotal)
            }
            let count64 = Int64(itemCount)
            state.highWaterBytes = count64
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

    private func buildSampleLocked(_ state: inout State) -> (Double, Int64, Int64)? {
        let ratioSum = state.perItemRatio.reduce(0, +)
        let rawRatio = min(0.99, ratioSum / Double(max(1, itemCount)))
        let nextRatio = max(state.highWaterRatio, rawRatio)
        let doneSum = state.perItemDoneBytes.reduce(0, +)
        let totalSum = state.perItemTotalBytes.reduce(0, +)
        let nextBytes = max(state.highWaterBytes, doneSum)
        let targetTotal = max(nextBytes, totalSum)
        if nextRatio == state.highWaterRatio && nextBytes == state.highWaterBytes {
            return nil
        }
        state.highWaterRatio = nextRatio
        state.highWaterBytes = nextBytes
        return (nextRatio, nextBytes, targetTotal)
    }
}
