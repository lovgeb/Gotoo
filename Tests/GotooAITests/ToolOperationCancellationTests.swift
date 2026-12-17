import Foundation
import Testing
@testable import GotooAI

private final class LockedArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.withLock { storage.append(element) }
    }

    var values: [Element] {
        lock.withLock { storage }
    }
}

@Suite("Tool Operation Cancellation & DedupeAnalyzer Tests")
struct ToolOperationCancellationTests {

    @Test("ToolOperationCancelToken transitions thread-safely and exposes closure")
    func cancelTokenLifecycle() {
        let token = ToolOperationCancelToken()
        let check = token.isCancelledClosure
        #expect(!token.isCancelled)
        #expect(!check())
        token.cancel()
        #expect(token.isCancelled)
        #expect(check())
    }

    @Test("ToolOperationProgress clamps determinate fractions and models indeterminate state")
    func progressClamping() {
        let ind = ToolOperationProgress.indeterminate("Scanning")
        #expect(ind.fraction == nil)
        #expect(ind.message == "Scanning")

        let det = ToolOperationProgress.determinate(completed: 5, total: 10, message: "5/10")
        #expect(det.fraction == 0.5)
        #expect(det.completed == 5)
        #expect(det.total == 10)

        let overflow = ToolOperationProgress.determinate(completed: 15, total: 10, message: "done")
        #expect(overflow.fraction == 1.0)

        let zeroTotal = ToolOperationProgress.determinate(completed: 0, total: 0, message: "empty")
        #expect(zeroTotal.fraction == 0.0)
    }

    @Test("ToolOperationProgressThrottler enforces 50 ms throttle and permits forced updates")
    func progressThrottlerInterval() {
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        #expect(throttler.shouldEmit())
        #expect(!throttler.shouldEmit())
        #expect(throttler.shouldEmit(force: true))
    }

    @Test("DedupeAnalyzer.analyze stops promptly when cancelled and emits progress when running")
    func dedupeAnalyzerCooperativeCancellation() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-dedupe-cancel-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        try payload.write(to: tempDir.appendingPathComponent("dup1.bin"))
        try payload.write(to: tempDir.appendingPathComponent("dup2.bin"))
        try payload.write(to: tempDir.appendingPathComponent("dup3.bin"))

        // 1. Pre-cancelled returns empty immediately
        let preCancelled = ToolOperationCancelToken()
        preCancelled.cancel()
        let emptyResult = DedupeAnalyzer.analyze(
            directory: tempDir,
            recursive: false,
            isCancelled: preCancelled.isCancelledClosure
        )
        #expect(emptyResult.isEmpty)

        // 2. Mid-scan cancellation triggered on first progress callback stops promptly
        let midToken = ToolOperationCancelToken()
        let seenSnapshots = LockedArray<ToolOperationProgress>()
        let cancelledMid = DedupeAnalyzer.analyze(
            directory: tempDir,
            recursive: false,
            isCancelled: midToken.isCancelledClosure,
            onProgress: { snapshot in
                seenSnapshots.append(snapshot)
                midToken.cancel()
            }
        )
        #expect(cancelledMid.isEmpty)
        #expect(!seenSnapshots.values.isEmpty)

        // 3. Uncancelled scan emits progress and discovers exact duplicates
        let fullSnapshots = LockedArray<ToolOperationProgress>()
        let found = DedupeAnalyzer.analyze(
            directory: tempDir,
            recursive: false,
            onProgress: { snapshot in
                fullSnapshots.append(snapshot)
            }
        )
        #expect(found.count == 1)
        #expect(found[0].items.count == 3)
        #expect(fullSnapshots.values.contains { $0.fraction != nil })
    }
}
