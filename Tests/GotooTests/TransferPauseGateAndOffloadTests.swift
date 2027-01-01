import Foundation
import Testing
import os
@testable import GotooCore

@Suite("TransferPauseGate Async & BlockingIO Offload")
struct TransferPauseGateAndOffloadTests {

    @Test("waitIfPausedAsync returns true immediately when unpaused")
    func waitIfPausedAsyncReturnsImmediatelyWhenUnpaused() async {
        let gate = TransferPauseGate()
        let start = ContinuousClock.now
        let shouldContinue = await gate.waitIfPausedAsync()
        let elapsed = ContinuousClock.now - start

        #expect(shouldContinue)
        #expect(elapsed < .milliseconds(100))
    }

    @Test("waitIfPausedAsync returns false immediately when already cancelled")
    func waitIfPausedAsyncReturnsFalseImmediatelyWhenAlreadyCancelled() async {
        let gate = TransferPauseGate()
        gate.cancel()
        let shouldContinue = await gate.waitIfPausedAsync()

        #expect(!shouldContinue)
    }

    @Test("waitIfPausedAsync suspends while paused and returns true on resume")
    func waitIfPausedAsyncResumesOnResume() async {
        let gate = TransferPauseGate()
        gate.pause()

        let waiter = Task {
            await gate.waitIfPausedAsync()
        }

        try? await Task.sleep(for: .milliseconds(30))
        gate.resume()

        let shouldContinue = await waiter.value
        #expect(shouldContinue)
    }

    @Test("waitIfPausedAsync suspends while paused and returns false on cancel")
    func waitIfPausedAsyncReturnsFalseOnCancel() async {
        let gate = TransferPauseGate()
        gate.pause()

        let waiter = Task {
            await gate.waitIfPausedAsync()
        }

        try? await Task.sleep(for: .milliseconds(30))
        gate.cancel()

        let shouldContinue = await waiter.value
        #expect(!shouldContinue)
    }

    @Test("waitIfPausedAsync suspends while paused and returns true on reset")
    func waitIfPausedAsyncReturnsTrueOnReset() async {
        let gate = TransferPauseGate()
        gate.pause()

        let waiter = Task {
            await gate.waitIfPausedAsync()
        }

        try? await Task.sleep(for: .milliseconds(30))
        gate.reset()

        let shouldContinue = await waiter.value
        #expect(shouldContinue)
    }

    @Test("waitIfPausedAsync wakes promptly with false on Swift Task cancellation without double-resumption")
    func waitIfPausedAsyncHandlesTaskCancellationSafely() async {
        let gate = TransferPauseGate()
        gate.pause()

        let waiter = Task {
            await gate.waitIfPausedAsync()
        }

        try? await Task.sleep(for: .milliseconds(30))
        let cancelStart = ContinuousClock.now
        waiter.cancel()

        let shouldContinue = await waiter.value
        let cancelElapsed = ContinuousClock.now - cancelStart

        #expect(!shouldContinue)
        #expect(cancelElapsed < .milliseconds(500))

        // Subsequent gate transitions must not crash or double-resume the removed waiter.
        gate.resume()
        gate.cancel()
        gate.reset()
        #expect(await gate.waitIfPausedAsync())
    }

    @Test("waitIfPausedAsync guards against races between Task.cancel and gate resume/cancel/reset")
    func waitIfPausedAsyncTaskCancellationRaceSafety() async {
        for iteration in 0..<40 {
            let gate = TransferPauseGate()
            gate.pause()

            let waiter = Task {
                await gate.waitIfPausedAsync()
            }

            let transition: @Sendable () -> Void = {
                switch iteration % 3 {
                case 0:
                    gate.resume()
                case 1:
                    gate.cancel()
                default:
                    gate.reset()
                }
            }

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    waiter.cancel()
                }
                group.addTask {
                    transition()
                }
                await group.waitForAll()
            }

            _ = await waiter.value
        }
    }

    @Test("Concurrent paused waitIfPausedAsync waiters exceeding cooperative pool width do not stall independent Tasks")
    func concurrentPausedWaitersDoNotStarveCooperativePool() async {
        let waiterCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let gate = TransferPauseGate()
        gate.pause()

        let startedCount = OSAllocatedUnfairLock(initialState: 0)

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<waiterCount {
                group.addTask {
                    startedCount.withLock { $0 += 1 }
                    return await gate.waitIfPausedAsync()
                }
            }

            let waitStart = ContinuousClock.now
            while startedCount.withLock({ $0 }) < waiterCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let started = startedCount.withLock { $0 }
            #expect(started == waiterCount)

            // Allow waiters to suspend on the gate before probing cooperative scheduling latency.
            try? await Task.sleep(for: .milliseconds(30))

            var maxProbeLatency: Duration = .zero
            for _ in 0..<20 {
                let start = ContinuousClock.now
                let result = await Task { 1 + 1 }.value
                let latency = ContinuousClock.now - start
                #expect(result == 2)
                if latency > maxProbeLatency {
                    maxProbeLatency = latency
                }
            }

            gate.resume()

            var resumedCount = 0
            for await shouldContinue in group {
                #expect(shouldContinue)
                resumedCount += 1
            }

            #expect(resumedCount == waiterCount)
            #expect(maxProbeLatency < .milliseconds(250))
        }
    }

    @Test("Benchmark: cooperative pool scheduling latency remains low during concurrent blocking transfers on BlockingIOExecutor")
    func benchmarkCooperativePoolSchedulingLatencyDuringBlockingTransfers() async {
        let workerCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let blockDurationSeconds: TimeInterval = 0.35
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    await BlockingIOExecutor.run(qos: .userInitiated) {
                        enteredCount.withLock { $0 += 1 }
                        Thread.sleep(forTimeInterval: blockDurationSeconds)
                    }
                }
            }

            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < workerCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let entered = enteredCount.withLock { $0 }
            #expect(entered == workerCount)

            var maxProbeLatency: Duration = .zero
            for _ in 0..<20 {
                let start = ContinuousClock.now
                _ = await Task { 1 + 1 }.value
                let latency = ContinuousClock.now - start
                if latency > maxProbeLatency {
                    maxProbeLatency = latency
                }
            }

            await group.waitForAll()

            // If blocking transfers ran on cooperative threads, probes would stall behind the 350ms sleep.
            #expect(maxProbeLatency < .milliseconds(250))
        }
    }
}
