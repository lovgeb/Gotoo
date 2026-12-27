import Foundation

/// Lock-guarded cooperative cancellation flag shared across detached background directory scans.
final class ScanCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

/// Actor-owned LRU cache and FIFO bounded-concurrency slot queue state for background directory scans.
struct BoundedScanCacheState<Key: Hashable & Sendable, Value: Sendable> {
    struct CacheEntry {
        var value: Value
        var accessOrder: UInt64
    }

    struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    let maxConcurrentScans: Int
    let maxCachedEntries: Int

    var cache: [Key: CacheEntry] = [:]
    var accessCounter: UInt64 = 0
    var activeScans: Int = 0
    var waiters: [Waiter] = []

    init(maxConcurrentScans: Int, maxCachedEntries: Int) {
        self.maxConcurrentScans = max(1, maxConcurrentScans)
        self.maxCachedEntries = max(1, maxCachedEntries)
    }

    var count: Int { cache.count }

    mutating func removeValue(forKey key: Key) {
        cache.removeValue(forKey: key)
    }

    mutating func removeAll() {
        cache.removeAll()
    }
}

/// Shared actor protocol providing LRU caching, FIFO bounded-concurrency slot queuing,
/// and double-checked detached scan execution without introducing extra actor hops.
protocol BoundedScanCaching: Actor {
    associatedtype ScanKey: Hashable & Sendable
    associatedtype ScanValue: Sendable

    var scanState: BoundedScanCacheState<ScanKey, ScanValue> { get set }
}

extension BoundedScanCaching {
    func cachedValue(
        forKey key: ScanKey,
        isValid: (ScanValue) -> Bool
    ) -> ScanValue? {
        guard var entry = scanState.cache[key] else { return nil }
        guard isValid(entry.value) else {
            scanState.cache.removeValue(forKey: key)
            return nil
        }
        scanState.accessCounter &+= 1
        entry.accessOrder = scanState.accessCounter
        scanState.cache[key] = entry
        return entry.value
    }

    func store(_ value: ScanValue, forKey key: ScanKey) {
        scanState.accessCounter &+= 1
        scanState.cache[key] = BoundedScanCacheState<ScanKey, ScanValue>.CacheEntry(
            value: value,
            accessOrder: scanState.accessCounter
        )
        while scanState.cache.count > scanState.maxCachedEntries {
            if let oldestKey = scanState.cache.min(by: { $0.value.accessOrder < $1.value.accessOrder })?.key {
                scanState.cache.removeValue(forKey: oldestKey)
            } else {
                break
            }
        }
    }

    func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if scanState.activeScans < scanState.maxConcurrentScans {
            scanState.activeScans += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if scanState.activeScans < scanState.maxConcurrentScans {
                    scanState.activeScans += 1
                    continuation.resume(returning: true)
                    return
                }
                scanState.waiters.append(
                    BoundedScanCacheState<ScanKey, ScanValue>.Waiter(
                        id: waiterID,
                        continuation: continuation
                    )
                )
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    func cancelWaiter(id: UUID) {
        if let idx = scanState.waiters.firstIndex(where: { $0.id == id }) {
            let waiter = scanState.waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    func releaseSlot() {
        if !scanState.waiters.isEmpty {
            let next = scanState.waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        scanState.activeScans = max(0, scanState.activeScans - 1)
    }

    func runBoundedScan<RawResult: Sendable>(
        forKey key: ScanKey,
        isValid: (ScanValue) -> Bool,
        scan: @escaping @Sendable (@escaping @Sendable () -> Bool) -> RawResult,
        finalize: (RawResult) -> ScanValue
    ) async -> ScanValue? {
        guard !Task.isCancelled else { return nil }
        if let hit = cachedValue(forKey: key, isValid: isValid) {
            return hit
        }

        let acquired = await acquireSlot()
        guard acquired else { return nil }
        defer { releaseSlot() }

        guard !Task.isCancelled else { return nil }
        if let hit = cachedValue(forKey: key, isValid: isValid) {
            return hit
        }

        let cancelFlag = ScanCancellationFlag()
        let workTask = Task.detached(priority: .utility) { () -> RawResult in
            scan { cancelFlag.isCancelled }
        }
        let rawResult = await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            cancelFlag.cancel()
            workTask.cancel()
        }

        guard !Task.isCancelled && !cancelFlag.isCancelled else {
            return nil
        }

        let finalValue = finalize(rawResult)
        store(finalValue, forKey: key)
        return finalValue
    }
}
