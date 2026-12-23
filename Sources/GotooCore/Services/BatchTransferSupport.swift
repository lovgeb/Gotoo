import Foundation

internal final class BatchTransferProgressAggregator: @unchecked Sendable {
    private let lock = NSLock()
    private let itemSizes: [Int64]
    private let totalBytes: Int64
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private var perItemCompleted: [Int64]
    private var completedIndices = Set<Int>()
    private var highWaterBytes: Int64 = 0
    private var highWaterRatio: Double = 0

    init(
        itemSizes: [Int64],
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        self.itemSizes = itemSizes.map { max(0, $0) }
        self.totalBytes = self.itemSizes.reduce(0, +)
        self.onProgress = onProgress
        self.perItemCompleted = Array(repeating: 0, count: itemSizes.count)
    }

    func update(index: Int, bytesSent: Int64, expectedBytes: Int64) {
        let sample: (Double, Int64, Int64)? = lock.withLock {
            guard index >= 0 && index < perItemCompleted.count else { return nil }
            let cap = max(itemSizes[index], max(0, expectedBytes))
            let clamped = cap > 0 ? min(cap, max(0, bytesSent)) : max(0, bytesSent)
            if clamped > perItemCompleted[index] {
                perItemCompleted[index] = clamped
            }
            return buildSampleLocked()
        }
        if let (ratio, done, total) = sample {
            onProgress?(ratio, done, total)
        }
    }

    func markCompleted(index: Int) {
        let sample: (Double, Int64, Int64)? = lock.withLock {
            guard index >= 0 && index < perItemCompleted.count else { return nil }
            completedIndices.insert(index)
            if itemSizes[index] > perItemCompleted[index] {
                perItemCompleted[index] = itemSizes[index]
            }
            return buildSampleLocked()
        }
        if let (ratio, done, total) = sample {
            onProgress?(ratio, done, total)
        }
    }

    func finishAll() {
        let total = lock.withLock {
            highWaterBytes = totalBytes
            highWaterRatio = 1.0
            return totalBytes
        }
        onProgress?(1.0, total, total)
    }

    private func buildSampleLocked() -> (Double, Int64, Int64)? {
        let sum = perItemCompleted.reduce(0, +)
        let targetTotal = max(totalBytes, sum)
        let nextBytes = max(highWaterBytes, min(targetTotal, sum))
        let rawRatio: Double
        if targetTotal > 0 {
            rawRatio = min(0.99, Double(nextBytes) / Double(targetTotal))
        } else {
            rawRatio = min(0.99, Double(completedIndices.count) / Double(max(1, itemSizes.count)))
        }
        let nextRatio = max(highWaterRatio, rawRatio)
        if nextBytes == highWaterBytes && nextRatio == highWaterRatio {
            return nil
        }
        highWaterBytes = nextBytes
        highWaterRatio = nextRatio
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
