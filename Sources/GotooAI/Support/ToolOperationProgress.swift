import Foundation

/// Thread-safe cooperative cancellation token shared across synchronous and async background tool work.
public final class ToolOperationCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelHandlers: [UUID: @Sendable () -> Void] = [:]

    public init() {}

    public var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    public func cancel() {
        let handlers: [@Sendable () -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            let pending = Array(cancelHandlers.values)
            cancelHandlers.removeAll()
            return pending
        }
        for handler in handlers {
            handler()
        }
    }

    /// Registers a callback invoked immediately if already cancelled, or once when `cancel()` is called.
    @discardableResult
    public func registerCancelHandler(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let shouldInvokeImmediately: Bool = lock.withLock {
            if cancelled {
                return true
            }
            cancelHandlers[id] = handler
            return false
        }
        if shouldInvokeImmediately {
            handler()
        }
        return id
    }

    /// Removes a previously registered cancel handler if cancellation has not yet occurred.
    public func unregisterCancelHandler(_ id: UUID) {
        lock.withLock {
            _ = cancelHandlers.removeValue(forKey: id)
        }
    }

    public var isCancelledClosure: @Sendable () -> Bool {
        { [self] in self.isCancelled }
    }
}

/// Snapshot of progress reported from a long-running background tool operation.
public struct ToolOperationProgress: Sendable, Equatable {
    /// Completion fraction in `0.0...1.0` for determinate operations, or `nil` for indeterminate operations.
    public let fraction: Double?
    public let completed: Int64
    public let total: Int64
    public let message: String

    public init(fraction: Double?, completed: Int64 = 0, total: Int64 = 0, message: String) {
        if let fraction {
            self.fraction = min(1.0, max(0.0, fraction))
        } else {
            self.fraction = nil
        }
        self.completed = max(0, completed)
        self.total = max(0, total)
        self.message = message
    }

    public static func indeterminate(_ message: String) -> ToolOperationProgress {
        ToolOperationProgress(fraction: nil, completed: 0, total: 0, message: message)
    }

    public static func determinate(completed: Int64, total: Int64, message: String) -> ToolOperationProgress {
        let clampedCompleted = max(0, completed)
        let clampedTotal = max(0, total)
        let fraction: Double = clampedTotal > 0 ? Double(clampedCompleted) / Double(clampedTotal) : 0.0
        return ToolOperationProgress(
            fraction: fraction,
            completed: clampedCompleted,
            total: clampedTotal,
            message: message
        )
    }
}

/// Thread-safe throttler limiting background progress callbacks forwarded to `@MainActor` UI.
public final class ToolOperationProgressThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private let minIntervalNanos: UInt64
    private var lastEmitNanos: UInt64 = 0

    /// Creates a throttler with a minimum interval between emissions (defaults to 50 ms).
    public init(minInterval: TimeInterval = 0.05) {
        let clamped = max(0, minInterval)
        self.minIntervalNanos = UInt64((clamped * 1_000_000_000.0).rounded())
    }

    /// Returns `true` when enough time has elapsed since the previous emission (or when `force` is `true`).
    public func shouldEmit(force: Bool = false) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        return lock.withLock {
            if force || lastEmitNanos == 0 || now &- lastEmitNanos >= minIntervalNanos {
                lastEmitNanos = now
                return true
            }
            return false
        }
    }

    /// Dispatches `progress` to `@MainActor` at most once per `minInterval`, always allowing final or forced updates.
    public func emit(
        _ progress: ToolOperationProgress,
        force: Bool = false,
        handler: @escaping @MainActor @Sendable (ToolOperationProgress) -> Void
    ) {
        let isFinal = progress.total > 0 && progress.completed >= progress.total
        guard shouldEmit(force: force || isFinal) else { return }
        Task { @MainActor in
            handler(progress)
        }
    }
}
