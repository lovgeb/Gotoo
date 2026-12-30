import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Async UndoService Offloading and Serialization Tests")
struct AsyncUndoRedoTests {

    private final class ThreadCheckRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var mainThreadFlags: [Bool] = []

        func recordCurrentThread() {
            let isMain = Thread.isMainThread
            lock.withLock {
                mainThreadFlags.append(isMain)
            }
        }

        var callCount: Int {
            lock.withLock { mainThreadFlags.count }
        }

        var anyRanOnMainThread: Bool {
            lock.withLock { mainThreadFlags.contains(true) }
        }
    }

    private final class StepGate: @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        private let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var gated = false

        func waitOnceIfFirst() {
            let shouldWait: Bool = lock.withLock {
                if !gated {
                    gated = true
                    return true
                }
                return false
            }
            guard shouldWait else { return }
            entered.signal()
            release.wait()
        }

        func waitUntilEntered(timeout: DispatchTime = .now() + .seconds(5)) -> Bool {
            entered.wait(timeout: timeout) == .success
        }

        func open() {
            release.signal()
        }
    }

    private func makeTempDir(_ prefix: String = "gotoo-async-undo") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Off-Main-Thread Execution Regression

    @MainActor
    @Test("UndoService.undoAsync and redoAsync execute applyInverse off the main thread")
    func undoAsyncAndRedoAsyncRunOffMainThread() async throws {
        let dir = try makeTempDir("gotoo-off-main-actions")
        defer { try? FileManager.default.removeItem(at: dir) }

        let orig = dir.appendingPathComponent("before.txt")
        let renamed = dir.appendingPathComponent("after.txt")
        try Data("hello".utf8).write(to: renamed)

        let recorder = ThreadCheckRecorder()
        let undoService = UndoService()
        undoService.onBeforeExecuteIO = {
            recorder.recordCurrentThread()
        }
        undoService.record(.renames([(from: orig, to: renamed)], label: "Rename before.txt"))

        let undoResult = await undoService.undoAsync()
        if case .failure(let err) = undoResult {
            Issue.record("undoAsync failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: orig.path))
        #expect(!FileManager.default.fileExists(atPath: renamed.path))
        #expect(undoService.canRedo)

        let redoResult = await undoService.redoAsync()
        if case .failure(let err) = redoResult {
            Issue.record("redoAsync failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: renamed.path))
        #expect(!FileManager.default.fileExists(atPath: orig.path))
        #expect(recorder.callCount == 2)
        #expect(recorder.anyRanOnMainThread == false)
    }

    @MainActor
    @Test("UndoService.undoAsync executes TransactionJournal.rollback off the main thread")
    func undoAsyncJournalRollbackRunsOffMainThread() async throws {
        let dir = try makeTempDir("gotoo-off-main-journal")
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("orig.txt")
        let dst = dir.appendingPathComponent("moved.txt")
        try Data("payload".utf8).write(to: dst)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal.sqlite"))
        let journal = TransactionJournal(database: db)
        let txID = UUID()
        _ = try journal.recordTransaction(
            id: txID,
            origin: "ai-plan",
            title: "AI Organize",
            ops: [
                TransactionOpRecord(
                    txID: txID,
                    seq: 0,
                    kind: .move,
                    srcPath: src.path,
                    dstPath: dst.path
                )
            ]
        )

        let recorder = ThreadCheckRecorder()
        let undoService = UndoService(journal: journal)
        undoService.onBeforeExecuteIO = {
            recorder.recordCurrentThread()
        }
        undoService.record(.journalTransaction(id: txID, label: "AI Organize"))

        let result = await undoService.undoAsync()
        if case .failure(let err) = result {
            Issue.record("Journal undoAsync failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: dst.path))
        #expect(undoService.canUndo == false)
        #expect(recorder.callCount == 1)
        #expect(recorder.anyRanOnMainThread == false)
    }

    // MARK: - 2. 500-Item Batch Main-Thread Responsiveness

    @MainActor
    @Test("MainWindowController.undoLastFileOp and redoLastFileOp on a 500-item batch return immediately on MainActor")
    func mainWindowControllerBatch500UndoRedoStaysResponsive() async throws {
        let dir = try makeTempDir("gotoo-batch-500-undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        var pairs: [(from: URL, to: URL)] = []
        pairs.reserveCapacity(500)
        for index in 0..<500 {
            let fromURL = srcDir.appendingPathComponent("item-\(index).txt")
            let toURL = dstDir.appendingPathComponent("item-\(index).txt")
            try Data("file-\(index)".utf8).write(to: toURL)
            pairs.append((from: fromURL, to: toURL))
        }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let recorder = ThreadCheckRecorder()
        state.undoService.onBeforeExecuteIO = {
            recorder.recordCurrentThread()
        }
        state.undoService.record(.moves(pairs, label: "Move 500 items"))

        let undoStart = ContinuousClock.now
        let undoTask = controller.undoLastFileOp()
        let undoReturnElapsed = undoStart.duration(to: .now)
        #expect(undoTask != nil)
        #expect(undoReturnElapsed < .milliseconds(16))
        #expect(state.statusSeverity == .info)

        // Rapid duplicate trigger while task is active is ignored cleanly.
        #expect(controller.undoLastFileOp() == nil)
        #expect(controller.redoLastFileOp() == nil)

        await undoTask?.value
        #expect(state.statusSeverity == .success)
        #expect(FileManager.default.fileExists(atPath: pairs[0].from.path))
        #expect(FileManager.default.fileExists(atPath: pairs[499].from.path))
        #expect(!FileManager.default.fileExists(atPath: pairs[0].to.path))
        #expect(state.undoService.canRedo)

        let redoStart = ContinuousClock.now
        let redoTask = controller.redoLastFileOp()
        let redoReturnElapsed = redoStart.duration(to: .now)
        #expect(redoTask != nil)
        #expect(redoReturnElapsed < .milliseconds(16))
        #expect(state.statusSeverity == .info)

        await redoTask?.value
        #expect(state.statusSeverity == .success)
        #expect(FileManager.default.fileExists(atPath: pairs[0].to.path))
        #expect(FileManager.default.fileExists(atPath: pairs[499].to.path))
        #expect(!FileManager.default.fileExists(atPath: pairs[0].from.path))
        #expect(recorder.callCount == 2)
        #expect(recorder.anyRanOnMainThread == false)
    }

    // MARK: - 3. Concurrent Serialization & Pending Record Preservation

    @MainActor
    @Test("Concurrent undoAsync, redoAsync, and record serialize without duplicating inverse ops or popping the wrong entry")
    func concurrentUndoAndRecordPreserveStackIntegrity() async throws {
        let dir = try makeTempDir("gotoo-concurrent-undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let aOrig = dir.appendingPathComponent("a-orig.txt")
        let aCur = dir.appendingPathComponent("a-cur.txt")
        let bOrig = dir.appendingPathComponent("b-orig.txt")
        let bCur = dir.appendingPathComponent("b-cur.txt")
        let cOrig = dir.appendingPathComponent("c-orig.txt")
        let cCur = dir.appendingPathComponent("c-cur.txt")

        try Data("A".utf8).write(to: aCur)
        try Data("B".utf8).write(to: bCur)
        try Data("C".utf8).write(to: cCur)

        let gate = StepGate()
        let recorder = ThreadCheckRecorder()
        let undoService = UndoService()
        undoService.onBeforeExecuteIO = {
            recorder.recordCurrentThread()
            gate.waitOnceIfFirst()
        }

        undoService.record(.renames([(from: aOrig, to: aCur)], label: "Action A"))
        undoService.record(.renames([(from: bOrig, to: bCur)], label: "Action B"))

        // Start undo #1 (Action B) and pause it on BlockingIOExecutor.
        let firstUndo = Task {
            await undoService.undoAsync()
        }
        let entered = await BlockingIOExecutor.run(qos: .userInitiated) {
            gate.waitUntilEntered()
        }
        try #require(entered)

        // While undo #1 is in-flight, state reports busy and sync undo/redo reject overlapping access.
        #expect(undoService.isOperationInFlight == true)
        #expect(undoService.inFlightOperation == .undo)
        #expect(undoService.canUndo == false)
        #expect(undoService.canRedo == false)
        if case .success = undoService.undo() {
            Issue.record("Synchronous undo() must fail while an async undo is in flight")
        }

        // Queue undo #2 and record Action C while undo #1 is still in flight.
        let secondUndo = Task {
            await undoService.undoAsync()
        }
        try await Task.sleep(for: .milliseconds(20))
        undoService.record(.renames([(from: cOrig, to: cCur)], label: "Action C"))

        // Unblock undo #1; it must pop Action B (not Action C), flush Action C, and then undo #2 undoes Action C.
        gate.open()

        let r1 = await firstUndo.value
        let r2 = await secondUndo.value
        if case .failure(let err) = r1 {
            Issue.record("First undoAsync failed: \(err.message)")
        }
        if case .failure(let err) = r2 {
            Issue.record("Second undoAsync failed: \(err.message)")
        }

        #expect(FileManager.default.fileExists(atPath: bOrig.path))
        #expect(FileManager.default.fileExists(atPath: cOrig.path))
        // Action A was never popped because Action C was flushed onto the stack before undo #2 ran.
        #expect(FileManager.default.fileExists(atPath: aCur.path))
        #expect(!FileManager.default.fileExists(atPath: aOrig.path))
        #expect(undoService.nextUndoTitle == "Action A")
        #expect(undoService.isOperationInFlight == false)
        #expect(undoService.inFlightOperation == nil)
        #expect(recorder.callCount == 2)
        #expect(recorder.anyRanOnMainThread == false)
    }

    // MARK: - 4. Menu Validation During In-Flight Undo/Redo

    @MainActor
    @Test("AppDelegate.validateMenuItem disables Undo and Redo with busy titles while async undo or redo is in flight")
    func appDelegateMenuValidationReflectsInFlightState() async throws {
        let dir = try makeTempDir("gotoo-menu-inflight")
        defer { try? FileManager.default.removeItem(at: dir) }

        let orig = dir.appendingPathComponent("menu-orig.txt")
        let renamed = dir.appendingPathComponent("menu-renamed.txt")
        try Data("menu".utf8).write(to: renamed)

        let appDelegate = AppDelegate()
        let mainMenu = appDelegate.buildMainMenuForTesting()
        let editMenu = mainMenu.items[safe: 2]?.submenu
        let undoItem = try #require(editMenu?.items.first { $0.action == NSSelectorFromString("smartUndo") })
        let redoItem = try #require(editMenu?.items.first { $0.action == NSSelectorFromString("smartRedo") })

        let undoService = AppState.shared.undoService
        let undoGate = StepGate()
        undoService.onBeforeExecuteIO = {
            undoGate.waitOnceIfFirst()
        }
        defer {
            undoService.onBeforeExecuteIO = nil
        }

        undoService.record(.renames([(from: orig, to: renamed)], label: "Menu Rename"))

        let undoTask = Task {
            await undoService.undoAsync()
        }
        let undoEntered = await BlockingIOExecutor.run(qos: .userInitiated) {
            undoGate.waitUntilEntered()
        }
        try #require(undoEntered)

        #expect(appDelegate.validateMenuItem(undoItem) == false)
        #expect(undoItem.title == GotooL10n.text("menu.edit.undoing", defaultValue: "Undoing…"))
        #expect(appDelegate.validateMenuItem(redoItem) == false)

        undoGate.open()
        _ = await undoTask.value

        #expect(appDelegate.validateMenuItem(redoItem) == true)

        let redoGate = StepGate()
        undoService.onBeforeExecuteIO = {
            redoGate.waitOnceIfFirst()
        }
        let redoTask = Task {
            await undoService.redoAsync()
        }
        let redoEntered = await BlockingIOExecutor.run(qos: .userInitiated) {
            redoGate.waitUntilEntered()
        }
        try #require(redoEntered)

        #expect(appDelegate.validateMenuItem(redoItem) == false)
        #expect(redoItem.title == GotooL10n.text("menu.edit.redoing", defaultValue: "Redoing…"))
        #expect(appDelegate.validateMenuItem(undoItem) == false)

        redoGate.open()
        _ = await redoTask.value

        #expect(appDelegate.validateMenuItem(undoItem) == true)
        // Clean up the test entry from shared undo stack.
        undoService.onBeforeExecuteIO = nil
        _ = await undoService.undoAsync()
    }

    // MARK: - 5. Atomic Partial-Failure Rollback Parity

    @MainActor
    @Test("UndoService.undoAsync preserves atomic partial-failure rollback for composite actions")
    func undoAsyncCompositeAtomicRollbackParity() async throws {
        let dir = try makeTempDir("gotoo-async-atomic")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.txt")
        let movedA = dir.appendingPathComponent("moved-a.txt")
        try Data("A".utf8).write(to: movedA)

        let missingCurrent = dir.appendingPathComponent("does-not-exist.txt")
        let missingOrig = dir.appendingPathComponent("orig-missing.txt")

        let undoService = UndoService()
        undoService.record(
            .composite(
                [
                    .moves([(from: missingOrig, to: missingCurrent)], label: "missing"),
                    .moves([(from: fileA, to: movedA)], label: "valid"),
                ],
                label: "atomic async test"
            )
        )

        let result = await undoService.undoAsync()
        if case .success = result {
            Issue.record("Expected undoAsync composite to fail when a sub-step fails")
            return
        }
        #expect(FileManager.default.fileExists(atPath: movedA.path))
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(undoService.canUndo == true)
        #expect(undoService.canRedo == false)
    }
}
