import Dispatch
import Foundation
import Testing
import os
@testable import GotooCore

private actor TestBoundedScanCache: BoundedScanCaching {
    struct EntryValue: Sendable, Equatable {
        let payload: String
        let generation: Int
    }

    var scanState: BoundedScanCacheState<String, EntryValue>

    init(maxConcurrentScans: Int = 2, maxCachedEntries: Int = 16) {
        self.scanState = BoundedScanCacheState(
            maxConcurrentScans: maxConcurrentScans,
            maxCachedEntries: maxCachedEntries
        )
    }

    func lookup(_ key: String, expectedGeneration: Int) -> EntryValue? {
        cachedValue(forKey: key) { $0.generation == expectedGeneration }
    }

    func insert(_ value: EntryValue, forKey key: String) {
        store(value, forKey: key)
    }

    func scan(
        key: String,
        expectedGeneration: Int,
        work: @escaping @Sendable (@escaping @Sendable () -> Bool) -> String
    ) async -> EntryValue? {
        await runBoundedScan(
            forKey: key,
            isValid: { $0.generation == expectedGeneration },
            scan: work,
            finalize: { payload in
                EntryValue(payload: payload, generation: expectedGeneration)
            }
        )
    }

    var cachedCount: Int { scanState.count }
    var activeScans: Int { scanState.activeScans }
    var waiterCount: Int { scanState.waiters.count }
}

private final class LockedRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    private var order: [String] = []
    private var scanCount = 0

    func recordStart(_ label: String) {
        lock.lock()
        active += 1
        if active > peak {
            peak = active
        }
        order.append(label)
        scanCount += 1
        lock.unlock()
    }

    func recordEnd() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    var startOrder: [String] {
        lock.lock()
        defer { lock.unlock() }
        return order
    }

    var peakConcurrency: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    var totalScans: Int {
        lock.lock()
        defer { lock.unlock() }
        return scanCount
    }
}

@Suite("BoundedScanCache Tests")
struct BoundedScanCacheTests {

    @Test("Clamps maxConcurrentScans and maxCachedEntries to at least 1")
    func clampsMinimumBounds() {
        let state = BoundedScanCacheState<String, Int>(maxConcurrentScans: 0, maxCachedEntries: -5)
        #expect(state.maxConcurrentScans == 1)
        #expect(state.maxCachedEntries == 1)
    }

    @Test("LRU eviction respects access order refreshed by cachedValue")
    func lruEvictionOrder() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 2, maxCachedEntries: 2)
        await cache.insert(.init(payload: "A", generation: 1), forKey: "a")
        await cache.insert(.init(payload: "B", generation: 1), forKey: "b")

        // Refresh "a" so "b" becomes the least-recently-used entry.
        let hitA = await cache.lookup("a", expectedGeneration: 1)
        #expect(hitA == .init(payload: "A", generation: 1))

        await cache.insert(.init(payload: "C", generation: 1), forKey: "c")

        #expect(await cache.cachedCount == 2)
        #expect(await cache.lookup("a", expectedGeneration: 1) == .init(payload: "A", generation: 1))
        #expect(await cache.lookup("b", expectedGeneration: 1) == nil)
        #expect(await cache.lookup("c", expectedGeneration: 1) == .init(payload: "C", generation: 1))
    }

    @Test("Stale entries are evicted on validation mismatch and re-scanned")
    func staleEntryInvalidation() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 2, maxCachedEntries: 4)
        await cache.insert(.init(payload: "old", generation: 1), forKey: "dir")

        // Validation mismatch removes the stale entry and returns nil.
        #expect(await cache.lookup("dir", expectedGeneration: 2) == nil)
        #expect(await cache.cachedCount == 0)

        // Re-populate with stale generation and verify runBoundedScan replaces it.
        await cache.insert(.init(payload: "old", generation: 1), forKey: "dir")
        let recorder = LockedRecorder()
        let refreshed = await cache.scan(key: "dir", expectedGeneration: 2) { _ in
            recorder.recordStart("dir")
            defer { recorder.recordEnd() }
            return "new"
        }

        #expect(refreshed == .init(payload: "new", generation: 2))
        #expect(recorder.totalScans == 1)
        #expect(await cache.lookup("dir", expectedGeneration: 2) == .init(payload: "new", generation: 2))
    }

    @Test("Queued waiters acquire slots in FIFO order within maxConcurrentScans")
    func fifoSlotOrdering() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 1, maxCachedEntries: 16)
        let recorder = LockedRecorder()
        let holderStarted = OSAllocatedUnfairLock(initialState: false)
        let releaseHolder = DispatchSemaphore(value: 0)

        let holderTask = Task {
            await cache.scan(key: "holder", expectedGeneration: 1) { _ in
                recorder.recordStart("holder")
                holderStarted.withLock { $0 = true }
                releaseHolder.wait()
                recorder.recordEnd()
                return "holder"
            }
        }

        // Wait until holder occupies the single slot.
        while !holderStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }

        var waiterTasks: [Task<TestBoundedScanCache.EntryValue?, Never>] = []
        let labels = ["w1", "w2", "w3"]
        for (idx, label) in labels.enumerated() {
            let task = Task {
                await cache.scan(key: label, expectedGeneration: 1) { _ in
                    recorder.recordStart(label)
                    defer { recorder.recordEnd() }
                    return label
                }
            }
            waiterTasks.append(task)

            // Wait until this waiter is enqueued before spawning the next one to guarantee enqueue order.
            let expectedWaiters = idx + 1
            while await cache.waiterCount < expectedWaiters {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        releaseHolder.signal()

        let holderResult = await holderTask.value
        #expect(holderResult?.payload == "holder")
        for (label, task) in zip(labels, waiterTasks) {
            let value = await task.value
            #expect(value?.payload == label)
        }

        #expect(recorder.peakConcurrency == 1)
        #expect(recorder.startOrder == ["holder", "w1", "w2", "w3"])
        #expect(await cache.activeScans == 0)
        #expect(await cache.waiterCount == 0)
    }

    @Test("Cancelling a queued waiter returns nil without running scan and preserves remaining waiters")
    func waiterCancellationDuringQueueWait() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 1, maxCachedEntries: 16)
        let recorder = LockedRecorder()
        let holderStarted = OSAllocatedUnfairLock(initialState: false)
        let releaseHolder = DispatchSemaphore(value: 0)

        let holderTask = Task {
            await cache.scan(key: "holder", expectedGeneration: 1) { _ in
                recorder.recordStart("holder")
                holderStarted.withLock { $0 = true }
                releaseHolder.wait()
                recorder.recordEnd()
                return "holder"
            }
        }

        while !holderStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let cancelledWaiter = Task {
            await cache.scan(key: "cancelled", expectedGeneration: 1) { _ in
                recorder.recordStart("cancelled")
                defer { recorder.recordEnd() }
                return "cancelled"
            }
        }
        while await cache.waiterCount < 1 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let survivingWaiter = Task {
            await cache.scan(key: "survivor", expectedGeneration: 1) { _ in
                recorder.recordStart("survivor")
                defer { recorder.recordEnd() }
                return "survivor"
            }
        }
        while await cache.waiterCount < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        cancelledWaiter.cancel()
        let cancelledResult = await cancelledWaiter.value
        #expect(cancelledResult == nil)
        #expect(await cache.waiterCount == 1)

        releaseHolder.signal()

        let holderResult = await holderTask.value
        let survivorResult = await survivingWaiter.value
        #expect(holderResult?.payload == "holder")
        #expect(survivorResult?.payload == "survivor")
        #expect(recorder.startOrder == ["holder", "survivor"])
        #expect(await cache.lookup("cancelled", expectedGeneration: 1) == nil)
        #expect(await cache.activeScans == 0)
    }

    @Test("Double-checked cache lookup skips redundant scan when populated while waiting")
    func doubleCheckedCacheHitAfterSlotAcquisition() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 1, maxCachedEntries: 16)
        let recorder = LockedRecorder()
        let holderStarted = OSAllocatedUnfairLock(initialState: false)
        let releaseHolder = DispatchSemaphore(value: 0)

        let firstTask = Task {
            await cache.scan(key: "shared-key", expectedGeneration: 1) { _ in
                recorder.recordStart("first")
                holderStarted.withLock { $0 = true }
                releaseHolder.wait()
                recorder.recordEnd()
                return "computed-once"
            }
        }

        while !holderStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let secondTask = Task {
            await cache.scan(key: "shared-key", expectedGeneration: 1) { _ in
                recorder.recordStart("second")
                defer { recorder.recordEnd() }
                return "should-not-run"
            }
        }
        while await cache.waiterCount < 1 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        releaseHolder.signal()

        let firstResult = await firstTask.value
        let secondResult = await secondTask.value
        #expect(firstResult == .init(payload: "computed-once", generation: 1))
        #expect(secondResult == .init(payload: "computed-once", generation: 1))
        #expect(recorder.totalScans == 1)
    }

    @Test("Cancelling an active detached scan signals ScanCancellationFlag and does not cache")
    func inFlightScanCancellation() async {
        let cache = TestBoundedScanCache(maxConcurrentScans: 1, maxCachedEntries: 16)
        let started = OSAllocatedUnfairLock(initialState: false)
        let observedCancel = ScanCancellationFlag()

        let scanTask = Task {
            await cache.scan(key: "slow", expectedGeneration: 1) { isCancelled in
                started.withLock { $0 = true }
                while !isCancelled() {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                observedCancel.cancel()
                return "partial"
            }
        }

        while !started.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }

        scanTask.cancel()
        let result = await scanTask.value
        #expect(result == nil)
        #expect(observedCancel.isCancelled)
        #expect(await cache.lookup("slow", expectedGeneration: 1) == nil)
        #expect(await cache.activeScans == 0)
    }
}
