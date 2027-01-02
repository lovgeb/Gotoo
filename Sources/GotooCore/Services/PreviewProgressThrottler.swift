import Foundation

/// Lock-protected progress throttler that coalesces rapid preview download callbacks
/// to at most once every `minInterval` or `minDelta` progress change, while always
/// delivering the first update and the final `1.0` completion update.
internal final class PreviewProgressThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: Duration
    private let minDelta: Double
    private let now: @Sendable () -> ContinuousClock.Instant

    private var hasEmitted = false
    private var hasEmittedFinal = false
    private var lastEmitTime: ContinuousClock.Instant?
    private var lastEmittedProgress: Double?

    internal init(
        minInterval: Duration = .milliseconds(50),
        minDelta: Double = 0.01,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.minInterval = minInterval
        self.minDelta = minDelta
        self.now = now
    }

    internal func shouldEmit(progress: Double?) -> Bool {
        lock.withLock {
            let currentTime = now()

            if !hasEmitted {
                hasEmitted = true
                lastEmitTime = currentTime
                lastEmittedProgress = progress
                if progress == 1.0 {
                    hasEmittedFinal = true
                }
                return true
            }

            if progress == 1.0 {
                guard !hasEmittedFinal else { return false }
                hasEmittedFinal = true
                lastEmitTime = currentTime
                lastEmittedProgress = 1.0
                return true
            }

            let elapsedPassed: Bool
            if let lastEmitTime {
                elapsedPassed = lastEmitTime.duration(to: currentTime) >= minInterval
            } else {
                elapsedPassed = true
            }

            let deltaPassed: Bool
            switch (progress, lastEmittedProgress) {
            case (let current?, let previous?):
                deltaPassed = abs(current - previous) >= minDelta
            case (nil, nil):
                deltaPassed = false
            case (.some, nil), (nil, .some):
                deltaPassed = true
            }

            guard elapsedPassed || deltaPassed else { return false }

            lastEmitTime = currentTime
            lastEmittedProgress = progress
            return true
        }
    }
}
