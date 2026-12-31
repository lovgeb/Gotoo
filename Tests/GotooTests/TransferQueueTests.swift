import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Transfer Queue, Pause/Retry, ETA & Merge Tests", .serialized)
@MainActor
struct TransferQueueTests {

    private final class AtomicInt: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int
        init(_ initial: Int = 0) { self.value = initial }
        var current: Int { lock.withLock { value } }
        @discardableResult
        func increment() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
    }

    private func makeTempDir(_ prefix: String = "gotoo-transfer-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private nonisolated static func syncWait(
        _ semaphore: DispatchSemaphore,
        timeoutSeconds: Double = 2.0
    ) -> Bool {
        semaphore.wait(timeout: .now() + timeoutSeconds) == .success
    }

    private func waitUntil(
        timeoutSeconds: Double = 4.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting for expected condition")
    }

    // MARK: - 1. Pause, Resume, and Cancel Paused Task Without Deadlock

    @Test("TaskQueue pauses, resumes, and cancels paused tasks while releasing concurrency slots")
    func pauseResumeAndCancelPausedTask() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        queue.maxConcurrent = 1

        let enteredFirstStep = DispatchSemaphore(value: 0)
        let enteredSecondStep = AtomicInt(0)

        let task1 = queue.enqueueRemoteTransfer(kind: .download, title: "Slow Remote", destination: dir) { taskItem, _ in
            enteredFirstStep.signal()
            for _ in 0..<20 {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                    return .failure(FileOpError(message: "任务已取消"))
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            enteredSecondStep.increment()
            return .success(())
        }

        // Wait until task1 is actively running
        let entered = await Task.detached {
            Self.syncWait(enteredFirstStep)
        }.value
        #expect(entered)

        queue.pause(task1)
        if case .paused = task1.state {
            #expect(queue.pausedCount == 1)
            #expect(task1.etaText == "已暂停")
        } else {
            Issue.record("Expected .paused state, got \(task1.stateText)")
        }

        // Enqueue a second task behind task1 (maxConcurrent = 1)
        let task2 = queue.enqueueCustom(kind: .copy, title: "Followup Task", destination: dir) {
            .success(())
        }
        if case .waiting = task2.state {
            #expect(true)
        } else {
            Issue.record("Expected task2 to remain .waiting while task1 holds slot")
        }

        // Cancelling the paused task must immediately wake its gate, transition to .cancelled, and free the slot for task2
        queue.cancel(task1)
        try await waitUntil {
            if case .cancelled = task1.state, case .finished = task2.state {
                return true
            }
            return false
        }
        #expect(enteredSecondStep.current == 0)
        #expect(queue.activeCount == 0)
        #expect(task1.canRetry == true)
    }

    @Test("TaskQueue pauseAll and resumeAll transition active tasks cleanly")
    func pauseAllAndResumeAll() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        queue.maxConcurrent = 2

        let started = DispatchSemaphore(value: 0)
        let task = queue.enqueueRemoteTransfer(kind: .upload, title: "Batch Upload", destination: dir) { taskItem, _ in
            started.signal()
            for _ in 0..<10 {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                    return .failure(FileOpError(message: "任务已取消"))
                }
                Thread.sleep(forTimeInterval: 0.015)
            }
            return .success(())
        }

        _ = await Task.detached { Self.syncWait(started) }.value
        queue.pauseAll()
        #expect(queue.pausedCount == 1)

        queue.resumeAll()
        #expect(queue.pausedCount == 0)
        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }
        #expect(queue.activeCount == 0)
    }

    // MARK: - 2. Local Streaming Copy Cooperative Pause Gate

    @Test("FileService.copyFileStreaming respects cooperative pause gate and cancellation")
    func streamingCopyPauseGate() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("big.bin")
        let dst = dir.appendingPathComponent("big-copy.bin")
        // 1 MB file -> 4 chunks of 256 KB
        try Data(repeating: 0xAB, count: 1024 * 1024).write(to: src)

        let gate = TransferPauseGate()
        let firstChunkDone = DispatchSemaphore(value: 0)
        let chunkCount = AtomicInt(0)

        let copyTask = Task.detached { () -> OpResult in
            FileService.copyFileStreaming(
                from: src,
                to: dst,
                chunkSize: 256 * 1024,
                isCancelled: { false },
                waitIfPaused: { gate.waitIfPaused() },
                onChunk: { _ in
                    if chunkCount.increment() == 1 {
                        gate.pause()
                        firstChunkDone.signal()
                    }
                }
            )
        }

        let pausedAfterFirst = await Task.detached {
            Self.syncWait(firstChunkDone)
        }.value
        #expect(pausedAfterFirst)
        try await Task.sleep(for: .milliseconds(60))
        // Must still be paused after chunk 1
        #expect(chunkCount.current == 1)

        gate.resume()
        let result = await copyTask.value
        if case .failure(let err) = result {
            Issue.record("Expected copy to succeed after resume, got: \(err.message)")
        }
        #expect(chunkCount.current == 4)
        #expect(FileManager.default.fileExists(atPath: dst.path))
    }

    // MARK: - 3. Retry Retained TransferDescriptor & Payload Release

    @Test("TaskQueue retries failed tasks via TransferDescriptor and releases payloads on clearFinished")
    func retryFailedTaskAndReleasePayloads() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        let attempts = AtomicInt(0)

        let task = queue.enqueueCustom(kind: .upload, title: "Flaky Upload", destination: dir) {
            if attempts.increment() == 1 {
                return .failure(FileOpError(message: "网络暂时中断"))
            }
            return .success(())
        }

        try await waitUntil {
            if case .failed = task.state { return true }
            return false
        }
        #expect(task.canRetry == true)
        #expect(task.errorEntries.count == 1)
        #expect(task.errorEntries[0].message == "网络暂时中断")
        #expect(queue.failedCount == 1)

        let retried = queue.retry(task)
        #expect(retried == true)

        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }
        #expect(attempts.current == 2)
        #expect(task.errorEntries.isEmpty)
        #expect(task.transferDescriptor == nil)

        // Verify clearFinished releases descriptor & error payloads on failed tasks
        let failingTask = queue.enqueueCustom(kind: .download, title: "Always Fails", destination: dir) {
            .failure(FileOpError(message: "权限不足"))
        }
        try await waitUntil {
            if case .failed = failingTask.state { return true }
            return false
        }
        #expect(failingTask.transferDescriptor != nil)
        #expect(!failingTask.errorEntries.isEmpty)

        queue.clearFinished()
        #expect(queue.tasks.isEmpty)
        #expect(failingTask.transferDescriptor == nil)
        #expect(failingTask.errorEntries.isEmpty)
    }

    @Test("Retrying a partially failed local copy does not duplicate completed undo records")
    func retryPartialLocalCopyDoesNotDuplicateUndo() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let goodFile = srcDir.appendingPathComponent("good.txt")
        let missingFile = srcDir.appendingPathComponent("later.txt")
        try Data("ok".utf8).write(to: goodFile)

        let queue = TaskQueue()
        var recordedUndoBatches: [[(from: URL, to: URL)]] = []
        queue.onTransferCompleted = { _, pairs in
            recordedUndoBatches.append(pairs)
        }

        let entries = [
            FileService.makeEntry(for: goodFile),
            FileEntry(url: missingFile, name: "later.txt", isDirectory: false),
        ]
        let task = queue.enqueue(entries, kind: .copy, destination: dstDir, conflictPolicy: .overwrite)

        try await waitUntil {
            if case .failed = task.state { return true }
            return false
        }
        #expect(recordedUndoBatches.count == 1)
        #expect(recordedUndoBatches[0].count == 1)
        #expect(recordedUndoBatches[0][0].from.lastPathComponent == "good.txt")
        #expect(task.failedSourceURLs.map(\.lastPathComponent) == ["later.txt"])

        // Create the previously missing file and retry: only later.txt should run and be recorded
        try Data("now-present".utf8).write(to: missingFile)
        #expect(queue.retry(task) == true)

        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }
        #expect(recordedUndoBatches.count == 2)
        #expect(recordedUndoBatches[1].count == 1)
        #expect(recordedUndoBatches[1][0].from.lastPathComponent == "later.txt")
        #expect(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("good.txt").path))
        #expect(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("later.txt").path))
    }

    // MARK: - 4. TransferAccumulator EMA Speed, Pause Exclusion & ETA

    @Test("TransferAccumulator excludes pause duration and computes rolling EMA speed and ETA")
    func transferAccumulatorEMAAndPauseExclusion() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let acc = TaskQueue.TransferAccumulator(startedAt: t0)
        let total: Int64 = 10_000_000  // 10 MB

        // 1s elapsed, 2 MB copied -> 2 MB/s, ETA ~4s
        let s1 = acc.recordProgress(bytesCompleted: 2_000_000, totalBytes: total, now: t0.addingTimeInterval(1.0), forceEmit: true)
        #expect(abs(s1.speed - 2_000_000) < 1_000)
        #expect(s1.etaSeconds != nil)
        #expect(abs((s1.etaSeconds ?? 0) - 4.0) < 0.1)

        // Pause for 10 seconds -> activeElapsed must still be ~1.0s
        acc.beginPause(at: t0.addingTimeInterval(1.0))
        #expect(abs(acc.activeElapsed(at: t0.addingTimeInterval(11.0)) - 1.0) < 0.01)
        acc.endPause(at: t0.addingTimeInterval(11.0))
        #expect(abs(acc.activeElapsed(at: t0.addingTimeInterval(12.0)) - 2.0) < 0.01)

        // 1s after resume (t = 12s), 4 MB total (+2 MB in 1s) -> EMA stays ~2 MB/s, ETA ~3s
        let s2 = acc.recordProgress(bytesCompleted: 4_000_000, totalBytes: total, now: t0.addingTimeInterval(12.0), forceEmit: true)
        #expect(abs(s2.speed - 2_000_000) < 1_000)
        #expect(abs((s2.etaSeconds ?? 0) - 3.0) < 0.1)

        #expect(TaskQueue.TransferAccumulator.formatETA(0.4) == "<1 秒")
        #expect(TaskQueue.TransferAccumulator.formatETA(45) == "45 秒")
        #expect(TaskQueue.TransferAccumulator.formatETA(125) == "2 分 5 秒")
        #expect(TaskQueue.TransferAccumulator.formatETA(3665) == "1 小时 1 分")
    }

    // MARK: - 5. TaskListWindowController ETA Column & Error Drawer

    @Test("TaskListWindowController exposes ETA column and reveals multi-item error drawer with Copy")
    func taskListWindowErrorDrawerAndETAColumn() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.clearFinished()
        defer { q.clearFinished() }

        let failedTask = q.enqueueCustom(kind: .copy, title: "Multi Fail", destination: dir) {
            .failure(FileOpError(message: "a.txt：权限不足\nb.txt：磁盘已满"))
        }
        try await waitUntil {
            if case .failed = failedTask.state { return true }
            return false
        }
        failedTask.errorEntries = [
            TaskQueue.TaskErrorEntry(itemName: "a.txt", sourcePath: "/tmp/a.txt", message: "权限不足"),
            TaskQueue.TaskErrorEntry(itemName: "b.txt", sourcePath: "/tmp/b.txt", message: "磁盘已满"),
        ]

        let ctrl = TaskListWindowController()
        #expect(ctrl.tableColumnIdentifiersForTesting.contains("eta"))
        #expect(ctrl.isErrorDrawerVisibleForTesting == false)

        ctrl.selectAndRevealTask(failedTask.id)
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)
        #expect(ctrl.selectedErrorDrawerTextForTesting.contains("a.txt"))
        #expect(ctrl.selectedErrorDrawerTextForTesting.contains("b.txt"))

        ctrl.copySelectedErrorsToPasteboard()
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        #expect(copied.contains("权限不足"))
        #expect(copied.contains("磁盘已满"))
    }

    // MARK: - 6. StatusBarView Persistent Failed Badge & Hover Menu Actions

    @Test("StatusBarView persists destructive badge for failed tasks and enables retry/inspect in hover menu")
    func statusBarFailedBadgeAndHoverMenuActions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.clearFinished()
        defer { q.clearFinished() }

        let failedTask = q.enqueueCustom(kind: .download, title: "Broken Download", destination: dir) {
            .failure(FileOpError(message: "连接重置"))
        }
        try await waitUntil {
            if case .failed = failedTask.state { return true }
            return false
        }

        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: 28))
        bar.hoverMenusEnabled = true
        bar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        bar.update(pane: nil, statusText: "就绪", activeTasks: q.activeCount, totalTasks: q.tasks.count)

        #expect(bar.failedTaskCountForTesting == 1)
        #expect(bar.taskButtonStyleForTesting == .destructive)

        bar.simulateTaskHoverForTesting(true, immediate: true)
        defer { bar.dismissHoverMenus() }
        let items = bar.hoverMenuItemsForTesting()
        let failedItem = items.first { $0.id == "task-recent-\(failedTask.id.uuidString)" }
        #expect(failedItem != nil)
        #expect(failedItem?.isEnabled == true)
        #expect(items.contains { $0.id == "task-retry-failed" })
    }

    // MARK: - 7. Recursive Folder Merge Conflict Policy

    @Test("Recursive folder merge combines nested folders without deleting unrelated existing target files")
    func recursiveFolderMergePreservesUnrelatedFiles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcRoot = dir.appendingPathComponent("src", isDirectory: true)
        let dstRoot = dir.appendingPathComponent("dst", isDirectory: true)
        let srcFolder = srcRoot.appendingPathComponent("Project", isDirectory: true)
        let dstFolder = dstRoot.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: srcFolder.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstFolder.appendingPathComponent("Sub"), withIntermediateDirectories: true)

        try Data("from-src".utf8).write(to: srcFolder.appendingPathComponent("new.txt"))
        try Data("src-nested".utf8).write(to: srcFolder.appendingPathComponent("Sub/shared.txt"))
        try Data("dst-existing".utf8).write(to: dstFolder.appendingPathComponent("keep-me.txt"))
        try Data("dst-nested".utf8).write(to: dstFolder.appendingPathComponent("Sub/shared.txt"))

        #expect(ConflictPolicyOption.merge.directPolicy == .merge)
        #expect(FileService.resolveTarget(destination: dstRoot, name: "Project", policy: .merge) == dstFolder)

        let queue = TaskQueue()
        let task = queue.enqueue(
            [FileService.makeEntry(for: srcFolder)],
            kind: .copy,
            destination: dstRoot,
            conflictPolicy: .merge
        )
        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }

        // Existing unrelated file in target must remain intact
        #expect(try String(contentsOf: dstFolder.appendingPathComponent("keep-me.txt"), encoding: .utf8) == "dst-existing")
        // New file from source must be copied in
        #expect(try String(contentsOf: dstFolder.appendingPathComponent("new.txt"), encoding: .utf8) == "from-src")
        // Conflicting nested file should be preserved alongside existing under default keepBoth child rule
        #expect(try String(contentsOf: dstFolder.appendingPathComponent("Sub/shared.txt"), encoding: .utf8) == "dst-nested")
        #expect(try String(contentsOf: dstFolder.appendingPathComponent("Sub/shared 1.txt"), encoding: .utf8) == "src-nested")
    }

    // MARK: - 8. Pre-Flight Remote & Cloud Conflict Planner

    @Test("RemoteTransferConflictPlanner applies skip, keepBoth, overwrite, merge, and ask+applyToAll")
    func remoteTransferConflictPlannerPolicies() {
        let localA = FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), name: "a.txt", isDirectory: false)
        let localB = FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), name: "b.txt", isDirectory: false)
        let existingA = FileEntry(url: URL(fileURLWithPath: "/remote/a.txt"), name: "a.txt", isDirectory: false, isRemote: true)
        let existingB = FileEntry(url: URL(fileURLWithPath: "/remote/b.txt"), name: "b.txt", isDirectory: false, isRemote: true)
        let existingMap = ["a.txt": existingA, "b.txt": existingB]

        // keepBoth generates unique non-colliding names
        let keepBothPlan = RemoteTransferConflictPlanner.resolve(
            items: [localA, localB],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .keepBoth
        )
        #expect(keepBothPlan?.map(\.resolvedName) == ["a 1.txt", "b 1.txt"])

        // skip omits colliding entries
        let skipPlan = RemoteTransferConflictPlanner.resolve(
            items: [localA, localB],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .skip
        )
        #expect(skipPlan?.isEmpty == true)

        // ask with applyToAll prompts only once
        var promptCalls = 0
        let askPlan = RemoteTransferConflictPlanner.resolve(
            items: [localA, localB],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask
        ) { _, _, _, _ in
            promptCalls += 1
            return (.overwrite, true)
        }
        #expect(promptCalls == 1)
        #expect(askPlan?.map(\.resolvedName) == ["a.txt", "b.txt"])

        // ask returning .cancel aborts entire batch (nil)
        let cancelledPlan = RemoteTransferConflictPlanner.resolve(
            items: [localA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask
        ) { _, _, _, _ in
            (.cancel, false)
        }
        #expect(cancelledPlan == nil)
    }

    @Test("RemoteTransferConflictPlanner preserves .resume only for file conflicts when allowResume is true")
    func remoteTransferConflictPlannerResumePolicy() {
        let localA = FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), name: "a.txt", isDirectory: false)
        let localB = FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), name: "b.txt", isDirectory: false)
        let localDir = FileEntry(url: URL(fileURLWithPath: "/tmp/Folder"), name: "Folder", isDirectory: true)
        let existingA = FileEntry(url: URL(fileURLWithPath: "/remote/a.txt"), name: "a.txt", isDirectory: false, isRemote: true)
        let existingB = FileEntry(url: URL(fileURLWithPath: "/remote/b.txt"), name: "b.txt", isDirectory: false, isRemote: true)
        let existingDir = FileEntry(url: URL(fileURLWithPath: "/remote/Folder"), name: "Folder", isDirectory: true, isRemote: true)
        let existingMap = ["a.txt": existingA, "b.txt": existingB, "Folder": existingDir]

        // File conflicts with allowResume: true keep .resume and preserve original names
        let resumePlan = RemoteTransferConflictPlanner.resolve(
            items: [localA, localB],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            allowResume: true
        ) { _, _, _, _ in
            (.resume, true)
        }
        #expect(resumePlan?.map(\.resolvedName) == ["a.txt", "b.txt"])
        #expect(resumePlan?.map(\.policy) == [.resume, .resume])

        // File conflicts with allowResume: false fall back to .overwrite
        let disallowedPlan = RemoteTransferConflictPlanner.resolve(
            items: [localA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            allowResume: false
        ) { _, _, _, _ in
            (.resume, false)
        }
        #expect(disallowedPlan?.map(\.resolvedName) == ["a.txt"])
        #expect(disallowedPlan?.map(\.policy) == [.overwrite])

        // Directory conflicts never receive .resume even when allowResume is true
        let dirPlan = RemoteTransferConflictPlanner.resolve(
            items: [localDir],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            allowResume: true
        ) { _, _, _, _ in
            (.resume, false)
        }
        #expect(dirPlan?.map(\.resolvedName) == ["Folder"])
        #expect(dirPlan?.map(\.policy) == [.overwrite])
    }

    @Test("FileService.probeExistingEntries probes only K incoming names off main thread without enumerating 2,000-file directory")
    func probeExistingEntriesTargetsIncomingNamesOffMainThread() async throws {
        let dir = try makeTempDir("gotoo-probe-2000")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        let fm = FileManager.default
        let emptyData = Data()
        for index in 0..<2_000 {
            let url = dir.appendingPathComponent("unrelated-\(index).txt")
            _ = fm.createFile(atPath: url.path, contents: emptyData)
        }
        let alphaData = Data("hello-alpha".utf8)
        let betaData = Data("hello-beta-12345".utf8)
        try alphaData.write(to: dir.appendingPathComponent("alpha.txt"))
        try betaData.write(to: dir.appendingPathComponent("beta.txt"))

        // Clear directory read permission (execute-only) so `contentsOfDirectory` fails with EACCES,
        // proving `probeExistingEntries` only probes the K incoming target names directly.
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0o111], ofItemAtPath: dir.path)
            let enumerationSucceeded = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) != nil
            #expect(!enumerationSucceeded)
        }

        let offMainStarts = AtomicInt(0)
        let onMainStarts = AtomicInt(0)
        let probe = await FileService.probeExistingEntriesForTesting(
            in: dir,
            forNames: [
                "alpha.txt",
                "beta.txt",
                "alpha.txt",
                "missing.txt",
                "../escape.txt",
                "sub/nested.txt",
            ]
        ) {
            if Thread.isMainThread {
                onMainStarts.increment()
            } else {
                offMainStarts.increment()
            }
        }

        #expect(offMainStarts.current == 1)
        #expect(onMainStarts.current == 0)
        #expect(Set(probe.existingByName.keys) == Set(["alpha.txt", "beta.txt"]))
        #expect(probe.existingByName["alpha.txt"]?.name == "alpha.txt")
        #expect(probe.existingByName["alpha.txt"]?.isDirectory == false)
        #expect(probe.existingByName["alpha.txt"]?.fileSize == Int64(alphaData.count))
        #expect(probe.existingByName["alpha.txt"]?.modificationDate != nil)
        #expect(probe.existingByName["beta.txt"]?.fileSize == Int64(betaData.count))

        let alphaExists = await FileService.itemExists(named: "alpha.txt", in: dir)
        let missingExists = await FileService.itemExists(named: "missing.txt", in: dir)
        let traversalExists = await FileService.itemExists(named: "../escape.txt", in: dir)
        #expect(alphaExists)
        #expect(!missingExists)
        #expect(!traversalExists)
    }

    @Test("FileService.probeExistingEntries and itemExists detect broken symlinks inside destination")
    func probeExistingEntriesDetectsBrokenSymlinks() async throws {
        let dir = try makeTempDir("gotoo-probe-broken-symlink")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let brokenLocal = dir.appendingPathComponent("broken-local.txt")
        let brokenLocalSuffixed = dir.appendingPathComponent("broken-local 1.txt")
        let brokenOutside = dir.appendingPathComponent("broken-outside.txt")
        try fm.createSymbolicLink(atPath: brokenLocal.path, withDestinationPath: "missing-relative-target.txt")
        try fm.createSymbolicLink(atPath: brokenLocalSuffixed.path, withDestinationPath: "/nonexistent-gotoo-target/suffixed.txt")
        try fm.createSymbolicLink(atPath: brokenOutside.path, withDestinationPath: "/nonexistent-gotoo-target/outside.txt")

        let probe = await FileService.probeExistingEntries(
            in: dir,
            forNames: ["broken-local.txt", "broken-outside.txt", "absent.txt"]
        )
        #expect(Set(probe.existingByName.keys) == Set(["broken-local.txt", "broken-outside.txt"]))
        #expect(await FileService.itemExists(named: "broken-local.txt", in: dir))
        #expect(await FileService.itemExists(named: "broken-local 1.txt", in: dir))
        #expect(await FileService.itemExists(named: "broken-outside.txt", in: dir))

        let incoming = FileEntry(url: URL(fileURLWithPath: "/remote/broken-local.txt"), name: "broken-local.txt", isDirectory: false, isRemote: true)
        let planned = await RemoteTransferConflictPlanner.resolveAsync(
            items: [incoming],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: probe.existingByName,
            policyOption: .keepBoth,
            caseInsensitiveNames: probe.isCaseInsensitiveVolume,
            nameExists: { name in
                await FileService.itemExists(named: name, in: dir)
            }
        )
        #expect(planned?.map(\.resolvedName) == ["broken-local 2.txt"])
        #expect(planned?.map(\.policy) == [.keepBoth])
    }

    @Test("RemoteTransferConflictPlanner.resolveAsync skips occupied suffixes and handles duplicate and case-variant batches")
    func remoteTransferConflictPlannerResolveAsyncNameExistsAndDuplicates() async {
        let itemA1 = FileEntry(url: URL(fileURLWithPath: "/remote/1/a.txt"), name: "a.txt", isDirectory: false, isRemote: true)
        let itemA2 = FileEntry(url: URL(fileURLWithPath: "/remote/2/a.txt"), name: "a.txt", isDirectory: false, isRemote: true)
        let existingA = FileEntry(url: URL(fileURLWithPath: "/local/a.txt"), name: "a.txt", isDirectory: false)
        let occupiedOnDisk: Set<String> = ["a 1.txt", "a 2.txt", "fresh 1.txt"]

        // Occupied numbered suffixes on disk are skipped, and duplicate incoming names in one batch get distinct suffixes.
        let keepBothPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [itemA1, itemA2],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: ["a.txt": existingA],
            policyOption: .keepBoth,
            nameExists: { candidate in
                occupiedOnDisk.contains(candidate)
            }
        )
        #expect(keepBothPlan?.map(\.resolvedName) == ["a 3.txt", "a 4.txt"])
        #expect(keepBothPlan?.map(\.policy) == [.keepBoth, .keepBoth])

        // Duplicate incoming names that do not exist on disk still avoid clobbering each other and skip occupied suffixes.
        let fresh1 = FileEntry(url: URL(fileURLWithPath: "/remote/1/fresh.txt"), name: "fresh.txt", isDirectory: false, isRemote: true)
        let fresh2 = FileEntry(url: URL(fileURLWithPath: "/remote/2/fresh.txt"), name: "fresh.txt", isDirectory: false, isRemote: true)
        let duplicateFreshPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fresh1, fresh2],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: [:],
            policyOption: .ask,
            nameExists: { candidate in
                occupiedOnDisk.contains(candidate)
            }
        )
        #expect(duplicateFreshPlan?.map(\.resolvedName) == ["fresh.txt", "fresh 2.txt"])
        #expect(duplicateFreshPlan?.map(\.policy) == [.overwrite, .keepBoth])

        // Case-variant incoming names on a case-insensitive volume track reserved names case-insensitively.
        let reportUpper = FileEntry(url: URL(fileURLWithPath: "/remote/Report.txt"), name: "Report.txt", isDirectory: false, isRemote: true)
        let reportLower = FileEntry(url: URL(fileURLWithPath: "/remote/report.txt"), name: "report.txt", isDirectory: false, isRemote: true)
        let existingReport = FileEntry(url: URL(fileURLWithPath: "/local/report.txt"), name: "report.txt", isDirectory: false)
        let caseInsensitiveConflictPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [reportUpper, reportLower],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: ["report.txt": existingReport],
            policyOption: .keepBoth,
            caseInsensitiveNames: true,
            nameExists: { _ in false }
        )
        #expect(caseInsensitiveConflictPlan?.map(\.resolvedName) == ["Report 1.txt", "report 2.txt"])

        let photoUpper = FileEntry(url: URL(fileURLWithPath: "/remote/Photo.png"), name: "Photo.png", isDirectory: false, isRemote: true)
        let photoLower = FileEntry(url: URL(fileURLWithPath: "/remote/photo.png"), name: "photo.png", isDirectory: false, isRemote: true)
        let caseInsensitiveFreshPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [photoUpper, photoLower],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: [:],
            policyOption: .ask,
            caseInsensitiveNames: true,
            nameExists: { _ in false }
        )
        #expect(caseInsensitiveFreshPlan?.map(\.resolvedName) == ["Photo.png", "photo 1.png"])
    }

    @Test("RemoteTransferConflictPlanner.resolveAsync preserves resume, merge, skip, overwrite, cancel, and default nil nameExists")
    func remoteTransferConflictPlannerResolveAsyncPolicies() async {
        let fileA = FileEntry(url: URL(fileURLWithPath: "/remote/a.txt"), name: "a.txt", isDirectory: false, isRemote: true)
        let dirSrc = FileEntry(url: URL(fileURLWithPath: "/remote/Folder"), name: "Folder", isDirectory: true, isRemote: true)
        let existingA = FileEntry(url: URL(fileURLWithPath: "/local/a.txt"), name: "a.txt", isDirectory: false)
        let existingDir = FileEntry(url: URL(fileURLWithPath: "/local/Folder"), name: "Folder", isDirectory: true)
        let existingMap = ["a.txt": existingA, "Folder": existingDir]

        // .resume preserved for file when allowResume == true, falls back to .overwrite for directories or allowResume == false
        let resumePlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fileA, dirSrc],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            allowResume: true,
            nameExists: { _ in false }
        ) { _, _, _, _ in
            (.resume, true)
        }
        #expect(resumePlan?.map(\.resolvedName) == ["a.txt", "Folder"])
        #expect(resumePlan?.map(\.policy) == [.resume, .overwrite])

        // .merge preserves .merge for dir-vs-dir and falls back to .keepBoth with nameExists for file-vs-file
        let mergePlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [dirSrc, fileA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            nameExists: { candidate in
                candidate == "a 1.txt"
            }
        ) { _, _, _, _ in
            (.merge, true)
        }
        #expect(mergePlan?.map(\.resolvedName) == ["Folder", "a 2.txt"])
        #expect(mergePlan?.map(\.policy) == [.merge, .keepBoth])

        // .skip omits conflicting entries without calling nameExists
        var nameExistsCalls = 0
        let skipPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fileA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .skip,
            nameExists: { _ in
                nameExistsCalls += 1
                return true
            }
        )
        #expect(skipPlan?.isEmpty == true)
        #expect(nameExistsCalls == 0)

        // .overwrite preserves original name
        let overwritePlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fileA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .overwrite,
            nameExists: { _ in true }
        )
        #expect(overwritePlan?.map(\.resolvedName) == ["a.txt"])
        #expect(overwritePlan?.map(\.policy) == [.overwrite])

        // .cancel aborts entire batch (nil)
        let cancelledPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fileA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            nameExists: { _ in false }
        ) { _, _, _, _ in
            (.cancel, false)
        }
        #expect(cancelledPlan == nil)

        // Omitting nameExists (default nil) preserves existing behavior
        let defaultPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [fileA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .keepBoth
        )
        #expect(defaultPlan?.map(\.resolvedName) == ["a 1.txt"])
        #expect(defaultPlan?.map(\.policy) == [.keepBoth])
    }

    @Test("TaskQueue clamps negative upload and download bandwidth limits to 0")
    func taskQueueBandwidthLimitClamping() {
        let queue = TaskQueue()
        #expect(queue.uploadBandwidthLimitKBps == 0)
        #expect(queue.downloadBandwidthLimitKBps == 0)

        queue.uploadBandwidthLimitKBps = -50
        queue.downloadBandwidthLimitKBps = -1
        #expect(queue.uploadBandwidthLimitKBps == 0)
        #expect(queue.downloadBandwidthLimitKBps == 0)

        queue.uploadBandwidthLimitKBps = 256
        queue.downloadBandwidthLimitKBps = 1024
        #expect(queue.uploadBandwidthLimitKBps == 256)
        #expect(queue.downloadBandwidthLimitKBps == 1024)
    }

    // MARK: - 9. TaskListWindowController Drawer Dismissal, Empty State, Scaling, L10n & Safety

    @MainActor
    private final class SpyAnnouncementPoster: AccessibilityAnnouncementPosting {
        struct Entry {
            let message: String
            let priority: NSAccessibilityPriorityLevel
        }

        var entries: [Entry] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            entries.append(Entry(message: message, priority: priority))
        }
    }

    @Test("TaskListWindowController keeps dismissed error drawer closed across refreshes and reopens on selectAndRevealTask or retry failure")
    func taskListWindowErrorDrawerDismissalPersistenceAndReReveal() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxAttempts = q.autoRetryMaxAttempts
        q.autoRetryMaxAttempts = 0
        q.cancelAll()
        q.clearFinished()
        defer {
            q.autoRetryMaxAttempts = prevMaxAttempts
            q.cancelAll()
            q.clearFinished()
        }

        let attempts = AtomicInt(0)
        let failedTask = q.enqueueCustom(kind: .copy, title: "Persistent Failure", destination: dir) {
            let attempt = attempts.increment()
            return .failure(FileOpError(message: "Attempt \(attempt) failed"))
        }
        try await waitUntil {
            if case .failed = failedTask.state { return true }
            return false
        }

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }

        ctrl.selectAndRevealTask(failedTask.id)
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)

        ctrl.closeErrorDrawer()
        #expect(ctrl.isErrorDrawerVisibleForTesting == false)

        // Multiple refresh ticks must not reopen the dismissed drawer while the failed row remains selected.
        for _ in 0..<4 {
            ctrl.refresh()
            #expect(ctrl.isErrorDrawerVisibleForTesting == false)
        }

        // Explicit selectAndRevealTask clears dismissal and reopens the drawer.
        ctrl.selectAndRevealTask(failedTask.id)
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)

        // Dismiss again, then retry the task and let it fail again: dismissal clears and drawer reopens.
        ctrl.closeErrorDrawer()
        #expect(ctrl.isErrorDrawerVisibleForTesting == false)

        #expect(q.retry(failedTask) == true)
        try await waitUntil {
            if case .failed = failedTask.state, attempts.current >= 2 { return true }
            return false
        }
        ctrl.refresh()
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)
        #expect(ctrl.selectedErrorDrawerTextForTesting.contains("Attempt 2 failed"))
    }

    @Test("TaskListWindowController shows empty state and disables queue action buttons when empty")
    func taskListWindowEmptyStateAndDisabledActions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.cancelAll()
        q.clearFinished()
        defer {
            q.cancelAll()
            q.clearFinished()
        }

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        ctrl.refresh()

        #expect(ctrl.isEmptyStateVisibleForTesting == true)
        #expect(ctrl.isExportLogsEnabledForTesting == false)
        #expect(ctrl.isPauseAllEnabledForTesting == false)
        #expect(ctrl.isStopAllEnabledForTesting == false)

        let completedTask = q.enqueueCustom(kind: .copy, title: "Quick Copy", destination: dir) {
            .success(())
        }
        try await waitUntil {
            if case .finished = completedTask.state { return true }
            return false
        }
        ctrl.refresh()

        #expect(ctrl.isEmptyStateVisibleForTesting == false)
        #expect(ctrl.isExportLogsEnabledForTesting == true)
        #expect(ctrl.isPauseAllEnabledForTesting == false)
        #expect(ctrl.isStopAllEnabledForTesting == false)
    }

    @Test("TaskListWindowController conforms to TextScaleResponsive and scales table rowHeight")
    func taskListWindowTextScaleResponsiveRowHeight() {
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        #expect((ctrl as AnyObject) is any TextScaleResponsive)

        AppState.shared.applyTextScale(1.0)
        ctrl.applyTextScale()
        let baseRowHeight = ctrl.tableRowHeightForTesting

        AppState.shared.applyTextScale(1.35)
        ctrl.applyTextScale()
        let scaledRowHeight = ctrl.tableRowHeightForTesting

        #expect(baseRowHeight >= 28)
        #expect(scaledRowHeight > baseRowHeight)
    }

    @Test("TaskQueue.Kind preserves rawValue for journal compatibility while localizing TaskListWindowController UI")
    func taskListWindowLocalizationAndKindRawValues() {
        let q = TaskQueue.shared
        q.cancelAll()
        q.clearFinished()

        #expect(TaskQueue.Kind.copy.rawValue == "复制")
        #expect(TaskQueue.Kind.move.rawValue == "移动")
        #expect(TaskQueue.Kind.compress.rawValue == "压缩")
        #expect(TaskQueue.Kind.extract.rawValue == "解压")
        #expect(TaskQueue.Kind.download.rawValue == "下载")
        #expect(TaskQueue.Kind.upload.rawValue == "上传")

        let enTitle = GotooL10n.text("taskQueue.window.title", localeIdentifier: "en")
        let zhTitle = GotooL10n.text("taskQueue.window.title", localeIdentifier: "zh-Hans")
        #expect(enTitle == "Transfer Queue")
        #expect(zhTitle == "任务队列")

        let enCopy = GotooL10n.text("taskQueue.kind.copy", localeIdentifier: "en")
        let zhCopy = GotooL10n.text("taskQueue.kind.copy", localeIdentifier: "zh-Hans")
        #expect(enCopy == "Copy")
        #expect(zhCopy == "复制")

        let enStopAll = GotooL10n.text("taskQueue.button.stopAll", localeIdentifier: "en")
        let zhStopAll = GotooL10n.text("taskQueue.button.stopAll", localeIdentifier: "zh-Hans")
        #expect(enStopAll == "Stop All")
        #expect(zhStopAll == "全部停止")

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        #expect(ctrl.window?.title == GotooL10n.text("taskQueue.window.title", defaultValue: "Transfer Queue"))
        #expect(
            ctrl.tableColumnTitlesForTesting == [
                GotooL10n.text("taskQueue.column.kind", defaultValue: "Type"),
                GotooL10n.text("taskQueue.column.title", defaultValue: "Task"),
                GotooL10n.text("taskQueue.column.progress", defaultValue: "Progress"),
                GotooL10n.text("taskQueue.column.eta", defaultValue: "ETA"),
                GotooL10n.text("taskQueue.column.state", defaultValue: "Status"),
                GotooL10n.text("taskQueue.column.duration", defaultValue: "Duration"),
                GotooL10n.text("taskQueue.column.action", defaultValue: "Actions"),
            ]
        )
        #expect(
            ctrl.footerButtonTitlesForTesting == [
                GotooL10n.text("taskQueue.button.exportLogs", defaultValue: "Export Logs"),
                GotooL10n.text("taskQueue.button.retryAllFailed", defaultValue: "Retry All Failed"),
                GotooL10n.text("taskQueue.button.pauseAll", defaultValue: "Pause All"),
                GotooL10n.text("taskQueue.button.stopAll", defaultValue: "Stop All"),
                GotooL10n.text("taskQueue.button.clearFinished", defaultValue: "Clear Finished"),
            ]
        )
    }

    @Test("TaskListWindowController Stop All requires confirmation before cancelling active transfers")
    func taskListWindowStopAllRequiresConfirmation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.cancelAll()
        q.clearFinished()

        let prevConfirmHandler = WindowSheetCoordinator.confirmHandlerForTesting
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirmHandler
            q.cancelAll()
            q.clearFinished()
        }

        let started = DispatchSemaphore(value: 0)
        let activeTask = q.enqueueRemoteTransfer(kind: .download, title: "Active Transfer", destination: dir) { taskItem, _ in
            started.signal()
            for _ in 0..<200 {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                    return .failure(FileOpError(message: "Cancelled"))
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return .success(())
        }

        let didStart = await Task.detached {
            Self.syncWait(started)
        }.value
        #expect(didStart)

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        ctrl.refresh()
        #expect(ctrl.isStopAllEnabledForTesting == true)

        var confirmPrompts: [(title: String, isDestructive: Bool)] = []
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, isDestructive in
            confirmPrompts.append((title: title, isDestructive: isDestructive))
            return false
        }

        ctrl.triggerStopAllForTesting()
        try await waitUntil { confirmPrompts.count == 1 }
        #expect(confirmPrompts[0].isDestructive == true)
        #expect(activeTask.state.isActive == true)

        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, isDestructive in
            confirmPrompts.append((title: title, isDestructive: isDestructive))
            return true
        }

        ctrl.triggerStopAllForTesting()
        try await waitUntil {
            if case .cancelled = activeTask.state { return true }
            return false
        }
        #expect(confirmPrompts.count == 2)
    }

    @Test("TaskListWindowController Copy Errors displays inline feedback and posts accessibility announcement")
    func taskListWindowCopyErrorsFeedbackAndAnnouncement() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxAttempts = q.autoRetryMaxAttempts
        q.autoRetryMaxAttempts = 0
        q.cancelAll()
        q.clearFinished()
        defer {
            q.autoRetryMaxAttempts = prevMaxAttempts
            q.cancelAll()
            q.clearFinished()
        }

        let failedTask = q.enqueueCustom(kind: .upload, title: "Failed Upload", destination: dir) {
            .failure(FileOpError(message: "Connection timed out"))
        }
        try await waitUntil {
            if case .failed = failedTask.state { return true }
            return false
        }

        let spyPoster = SpyAnnouncementPoster()
        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        ctrl.announcementService = AccessibilityAnnouncementService(poster: spyPoster)

        ctrl.selectAndRevealTask(failedTask.id)
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)
        #expect(ctrl.isCopyFeedbackVisibleForTesting == false)

        ctrl.copySelectedErrorsToPasteboard()

        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        #expect(copied.contains("Connection timed out"))
        #expect(ctrl.isCopyFeedbackVisibleForTesting == true)
        #expect(ctrl.copyFeedbackTextForTesting == GotooL10n.text("taskQueue.copyErrors.copiedFeedback", defaultValue: "Copied"))
        #expect(spyPoster.entries.count == 1)
        #expect(spyPoster.entries[0].priority == .medium)
        #expect(
            spyPoster.entries[0].message
                == GotooL10n.text(
                    "taskQueue.copyErrors.accessibilityAnnouncement",
                    defaultValue: "Error log copied to clipboard"
                )
        )
    }

    // MARK: - 10. Queue Completion Actions & Transfer Queue Footer Picker

    private final class RecordedQueueNotificationDelivery: NotificationDelivering, @unchecked Sendable {
        private let lock = NSLock()
        private var _delivered: [NotificationPayload] = []

        var delivered: [NotificationPayload] {
            lock.withLock { _delivered }
        }

        func requestAuthorizationIfNeeded() async {}

        func deliver(_ payload: NotificationPayload) async {
            lock.withLock { _delivered.append(payload) }
        }
    }

    @Test("TaskQueue executes each CompletionAction on queue drain and ignores .none")
    func completionActionExecutesForEachCaseOnDrain() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for action in TaskQueue.CompletionAction.allCases {
            let queue = TaskQueue()
            queue.autoRetryMaxAttempts = 0
            queue.completionAction = action

            var executed: [(TaskQueue.CompletionAction, Int, Int)] = []
            queue.completionActionExecutor = { firedAction, completedCount, failedCount in
                executed.append((firedAction, completedCount, failedCount))
            }

            let t1 = queue.enqueueCustom(kind: .copy, title: "Copy A", destination: dir) {
                .success(())
            }
            let t2 = queue.enqueueCustom(kind: .copy, title: "Copy B", destination: dir) {
                .failure(FileOpError(message: "Disk full"))
            }

            try await waitUntil {
                let done1: Bool
                if case .finished = t1.state { done1 = true } else { done1 = false }
                let done2: Bool
                if case .failed = t2.state { done2 = true } else { done2 = false }
                return done1 && done2 && queue.activeCount == 0
            }

            if action == .none {
                #expect(executed.isEmpty)
            } else {
                #expect(executed.count == 1)
                #expect(executed[0].0 == action)
                #expect(executed[0].1 == 1)
                #expect(executed[0].2 == 1)
                if action.isOneShot {
                    #expect(queue.completionAction == .none)
                } else {
                    #expect(queue.completionAction == action)
                }
            }
        }
    }

    @Test("TaskQueue .notifyQueueFinished delivers one summary notification with .openTasks activation")
    func completionActionNotifyQueueFinishedDeliversSummaryNotification() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let delivery = RecordedQueueNotificationDelivery()
        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { NotificationSettings(quietHoursEnabled: false) },
            isAppActiveProvider: { true }
        )

        let queue = TaskQueue()
        queue.autoRetryMaxAttempts = 0
        queue.notificationService = service
        queue.completionAction = .notifyQueueFinished

        let t1 = queue.enqueueCustom(kind: .copy, title: "Archive 1", destination: dir) {
            .success(())
        }
        let t2 = queue.enqueueCustom(kind: .copy, title: "Archive 2", destination: dir) {
            .failure(FileOpError(message: "Permission denied"))
        }

        let expectedTitle = GotooL10n.text(
            "taskQueue.notification.queueFinishedTitle",
            defaultValue: "Transfer Queue Completed"
        )

        try await waitUntil {
            let done1: Bool
            if case .finished = t1.state { done1 = true } else { done1 = false }
            let done2: Bool
            if case .failed = t2.state { done2 = true } else { done2 = false }
            let hasSummary = delivery.delivered.contains {
                $0.activationAction == .openTasks && $0.title == expectedTitle
            }
            return done1 && done2 && hasSummary
        }

        let summaryPayloads = delivery.delivered.filter { $0.title == expectedTitle }
        #expect(summaryPayloads.count == 1)
        #expect(summaryPayloads[0].activationAction == .openTasks)
        #expect(
            summaryPayloads[0].body
                == String(
                    format: GotooL10n.text(
                        "taskQueue.notification.queueFinishedMixedBodyFormat",
                        defaultValue: "%lld completed, %lld failed"
                    ),
                    Int64(1),
                    Int64(1)
                )
        )
    }

    @Test("TaskQueue defers completion action while pending auto-retries remain scheduled")
    func completionActionDefersDuringPendingAutoRetry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        queue.autoRetryMaxAttempts = 1
        queue.autoRetryBaseDelaySeconds = 0.15
        queue.completionAction = .playSound

        var executed: [(TaskQueue.CompletionAction, Int, Int)] = []
        queue.completionActionExecutor = { action, completedCount, failedCount in
            executed.append((action, completedCount, failedCount))
        }

        let attempts = AtomicInt(0)
        let task = queue.enqueueRemoteTransfer(kind: .download, title: "Flaky Download", destination: dir) { _, _ in
            if attempts.increment() == 1 {
                return .failure(FileOpError(message: "Connection timed out"))
            }
            return .success(())
        }

        try await waitUntil {
            task.isPendingAutoRetry && attempts.current == 1
        }
        #expect(executed.isEmpty)

        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }

        #expect(attempts.current == 2)
        #expect(executed.count == 1)
        #expect(executed[0].0 == .playSound)
        #expect(executed[0].1 == 1)
        #expect(executed[0].2 == 0)
    }

    @Test("TaskQueue resets one-shot .quitApp and .sleepSystem and syncs journal before execution")
    func oneShotCompletionActionsResetAndPersistJournalBeforeExecution() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for oneShotAction in [TaskQueue.CompletionAction.quitApp, TaskQueue.CompletionAction.sleepSystem] {
            let journalURL = dir.appendingPathComponent("journal-\(oneShotAction.rawValue).json")
            let queue = TaskQueue(journalURL: journalURL)
            queue.completionAction = oneShotAction

            let baselineScans = queue.persistedSpecsScanCountForTesting
            var executed: [(TaskQueue.CompletionAction, TaskQueue.CompletionAction, Int)] = []
            queue.completionActionExecutor = { firedAction, _, _ in
                executed.append((firedAction, queue.completionAction, queue.persistedSpecsScanCountForTesting))
            }

            let first = queue.enqueueCustom(kind: .copy, title: "First Batch", destination: dir) {
                .success(())
            }
            try await waitUntil {
                if case .finished = first.state { return true }
                return false
            }

            #expect(executed.count == 1)
            #expect(executed[0].0 == oneShotAction)
            #expect(executed[0].1 == .none)
            #expect(executed[0].2 > baselineScans)
            #expect(queue.completionAction == .none)

            let second = queue.enqueueCustom(kind: .copy, title: "Second Batch", destination: dir) {
                .success(())
            }
            try await waitUntil {
                if case .finished = second.state { return true }
                return false
            }

            #expect(executed.count == 1)
        }
    }

    @Test("TaskQueue suppresses completion action on cancelAll() and silent auto-save-back tasks")
    func completionActionSuppressedOnCancelAllAndSilentAutoSaveBack() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Suppress on cancelAll() even when an earlier task in the same batch already finished.
        let cancelQueue = TaskQueue()
        cancelQueue.maxConcurrent = 2
        cancelQueue.completionAction = .requestAttention

        var cancelExecuted: [TaskQueue.CompletionAction] = []
        cancelQueue.completionActionExecutor = { action, _, _ in
            cancelExecuted.append(action)
        }

        let started = DispatchSemaphore(value: 0)
        let fastTask = cancelQueue.enqueueCustom(kind: .copy, title: "Fast Copy", destination: dir) {
            .success(())
        }
        let slowTask = cancelQueue.enqueueRemoteTransfer(kind: .upload, title: "Slow Upload", destination: dir) { taskItem, _ in
            started.signal()
            for _ in 0..<200 {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                    return .failure(FileOpError(message: "Cancelled"))
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return .success(())
        }

        let didStart = await Task.detached {
            Self.syncWait(started)
        }.value
        #expect(didStart)
        try await waitUntil {
            if case .finished = fastTask.state { return true }
            return false
        }

        cancelQueue.cancelAll()
        try await waitUntil {
            if case .cancelled = slowTask.state, cancelQueue.activeCount == 0 { return true }
            return false
        }
        #expect(cancelExecuted.isEmpty)

        // 2. Suppress when only isSilentAutoSaveBack tasks run.
        let silentQueue = TaskQueue()
        silentQueue.completionAction = .playSound

        var silentExecuted: [TaskQueue.CompletionAction] = []
        silentQueue.completionActionExecutor = { action, _, _ in
            silentExecuted.append(action)
        }

        let silentTask = silentQueue.enqueueRemoteTransfer(
            kind: .upload,
            title: "Auto Save Back",
            destination: dir,
            isSilentAutoSaveBack: true
        ) { _, _ in
            .success(())
        }
        try await waitUntil {
            if case .finished = silentTask.state { return true }
            return false
        }
        #expect(silentExecuted.isEmpty)
    }

    @Test("TaskQueue individual cancel suppresses completion action on drain and clears stale batch counts")
    func completionActionSuppressedAndBatchCountsClearedOnIndividualCancel() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Repro A: Cancelling the last running task after an earlier task finished must suppress the completion action.
        let runningCancelQueue = TaskQueue()
        runningCancelQueue.maxConcurrent = 2
        runningCancelQueue.completionAction = .sleepSystem

        var runningCancelExecuted: [(TaskQueue.CompletionAction, Int, Int)] = []
        runningCancelQueue.completionActionExecutor = { action, completedCount, failedCount in
            runningCancelExecuted.append((action, completedCount, failedCount))
        }

        let started = DispatchSemaphore(value: 0)
        let fastTask = runningCancelQueue.enqueueCustom(kind: .copy, title: "Fast Copy", destination: dir) {
            .success(())
        }
        let slowTask = runningCancelQueue.enqueueRemoteTransfer(kind: .upload, title: "Slow Upload", destination: dir) { taskItem, _ in
            started.signal()
            for _ in 0..<200 {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled {
                    return .failure(FileOpError(message: "Cancelled"))
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return .success(())
        }

        let didStart = await Task.detached {
            Self.syncWait(started)
        }.value
        #expect(didStart)
        try await waitUntil {
            if case .finished = fastTask.state { return true }
            return false
        }

        runningCancelQueue.cancel(slowTask)
        try await waitUntil {
            if case .cancelled = slowTask.state, runningCancelQueue.activeCount == 0 { return true }
            return false
        }
        #expect(runningCancelExecuted.isEmpty)
        #expect(runningCancelQueue.completionAction == .sleepSystem)

        // Repro B1: Cancelling a paused (no running slot) task clears stale batch counts before the next batch.
        let pausedCancelQueue = TaskQueue()
        pausedCancelQueue.maxConcurrent = 1
        pausedCancelQueue.completionAction = .notifyQueueFinished

        var pausedCancelExecuted: [(TaskQueue.CompletionAction, Int, Int)] = []
        pausedCancelQueue.completionActionExecutor = { action, completedCount, failedCount in
            pausedCancelExecuted.append((action, completedCount, failedCount))
        }

        let releaseFirst = DispatchSemaphore(value: 0)
        let firstTask = pausedCancelQueue.enqueueCustom(kind: .copy, title: "First Copy", destination: dir) {
            _ = Self.syncWait(releaseFirst)
            return .success(())
        }
        let secondTask = pausedCancelQueue.enqueueCustom(kind: .copy, title: "Paused Copy", destination: dir) {
            .success(())
        }
        pausedCancelQueue.pause(secondTask)
        releaseFirst.signal()

        try await waitUntil {
            if case .finished = firstTask.state, case .paused = secondTask.state { return true }
            return false
        }
        #expect(pausedCancelExecuted.isEmpty)

        pausedCancelQueue.cancel(secondTask)
        try await waitUntil {
            if case .cancelled = secondTask.state, pausedCancelQueue.activeCount == 0 { return true }
            return false
        }
        #expect(pausedCancelExecuted.isEmpty)

        let nextBatchTask = pausedCancelQueue.enqueueCustom(kind: .copy, title: "Next Batch", destination: dir) {
            .success(())
        }
        try await waitUntil {
            if case .finished = nextBatchTask.state { return true }
            return false
        }
        #expect(pausedCancelExecuted.count == 1)
        #expect(pausedCancelExecuted[0].0 == .notifyQueueFinished)
        #expect(pausedCancelExecuted[0].1 == 1)
        #expect(pausedCancelExecuted[0].2 == 0)

        // Repro B2: Cancelling a failed task with pending auto-retry clears stale batch counts before the next batch.
        let retryCancelQueue = TaskQueue()
        retryCancelQueue.maxConcurrent = 2
        retryCancelQueue.autoRetryMaxAttempts = 1
        retryCancelQueue.autoRetryBaseDelaySeconds = 5.0
        retryCancelQueue.completionAction = .notifyQueueFinished

        var retryCancelExecuted: [(TaskQueue.CompletionAction, Int, Int)] = []
        retryCancelQueue.completionActionExecutor = { action, completedCount, failedCount in
            retryCancelExecuted.append((action, completedCount, failedCount))
        }

        let okTask = retryCancelQueue.enqueueCustom(kind: .copy, title: "OK Copy", destination: dir) {
            .success(())
        }
        let flakyTask = retryCancelQueue.enqueueRemoteTransfer(kind: .download, title: "Flaky Download", destination: dir) { _, _ in
            .failure(FileOpError(message: "Connection timed out"))
        }

        try await waitUntil {
            if case .finished = okTask.state, flakyTask.isPendingAutoRetry { return true }
            return false
        }
        #expect(retryCancelExecuted.isEmpty)

        retryCancelQueue.cancel(flakyTask)
        try await waitUntil {
            if case .cancelled = flakyTask.state, !flakyTask.isPendingAutoRetry { return true }
            return false
        }
        #expect(retryCancelExecuted.isEmpty)

        let freshTask = retryCancelQueue.enqueueCustom(kind: .copy, title: "Fresh Batch", destination: dir) {
            .success(())
        }
        try await waitUntil {
            if case .finished = freshTask.state { return true }
            return false
        }
        #expect(retryCancelExecuted.count == 1)
        #expect(retryCancelExecuted[0].0 == .notifyQueueFinished)
        #expect(retryCancelExecuted[0].1 == 1)
        #expect(retryCancelExecuted[0].2 == 0)
    }

    @Test("TaskListWindowController wires completion action picker, accessibility, localization, and preserves footer buttons")
    func taskListWindowCompletionActionPickerStateAndLocalization() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevAction = q.completionAction
        let prevExecutor = q.completionActionExecutor
        q.completionAction = .none
        q.completionActionExecutor = nil
        q.cancelAll()
        q.clearFinished()
        defer {
            q.completionAction = prevAction
            q.completionActionExecutor = prevExecutor
            q.cancelAll()
            q.clearFinished()
        }

        #expect(GotooL10n.text("taskQueue.completionAction.label", localeIdentifier: "en") == "After Queue:")
        #expect(GotooL10n.text("taskQueue.completionAction.label", localeIdentifier: "zh-Hans") == "完成后：")
        #expect(GotooL10n.text("taskQueue.completionAction.none", localeIdentifier: "en") == "Do Nothing")
        #expect(GotooL10n.text("taskQueue.completionAction.none", localeIdentifier: "zh-Hans") == "无操作")
        #expect(GotooL10n.text("taskQueue.completionAction.quitApp", localeIdentifier: "en") == "Quit Gotoo (Once)")
        #expect(GotooL10n.text("taskQueue.completionAction.quitApp", localeIdentifier: "zh-Hans") == "退出 Gotoo（仅一次）")
        #expect(GotooL10n.text("taskQueue.completionAction.sleepSystem", localeIdentifier: "en") == "Sleep Mac (Once)")
        #expect(GotooL10n.text("taskQueue.completionAction.sleepSystem", localeIdentifier: "zh-Hans") == "休眠 Mac（仅一次）")
        #expect(
            GotooL10n.text("taskQueue.completionAction.tooltip", localeIdentifier: "en")
                == "Action to run when all queued transfers finish. Quit and Sleep reset to Do Nothing after running once."
        )
        #expect(
            GotooL10n.text("taskQueue.completionAction.tooltip", localeIdentifier: "zh-Hans")
                == "全部传输任务完成后执行的操作。退出和休眠仅执行一次，执行后将自动重置为无操作。"
        )

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }

        #expect(
            ctrl.footerButtonTitlesForTesting == [
                GotooL10n.text("taskQueue.button.exportLogs", defaultValue: "Export Logs"),
                GotooL10n.text("taskQueue.button.retryAllFailed", defaultValue: "Retry All Failed"),
                GotooL10n.text("taskQueue.button.pauseAll", defaultValue: "Pause All"),
                GotooL10n.text("taskQueue.button.stopAll", defaultValue: "Stop All"),
                GotooL10n.text("taskQueue.button.clearFinished", defaultValue: "Clear Finished"),
            ]
        )
        #expect(ctrl.completionActionLabelTextForTesting == GotooL10n.text("taskQueue.completionAction.label", defaultValue: "After Queue:"))
        #expect(ctrl.completionActionTitlesForTesting == TaskQueue.CompletionAction.allCases.map(\.localizedTitle))
        #expect(ctrl.selectedCompletionActionForTesting == .none)

        let picker = ctrl.completionActionPopUpForTesting
        #expect(picker.accessibilityRole() == .popUpButton)
        #expect(picker.accessibilityLabel() == ctrl.completionActionLabelTextForTesting)
        #expect(
            picker.toolTip
                == GotooL10n.text(
                    "taskQueue.completionAction.tooltip",
                    defaultValue: "Action to run when all queued transfers finish. Quit and Sleep reset to Do Nothing after running once."
                )
        )

        ctrl.selectCompletionActionForTesting(.notifyQueueFinished)
        #expect(q.completionAction == .notifyQueueFinished)
        #expect(ctrl.selectedCompletionActionForTesting == .notifyQueueFinished)

        var firedActions: [TaskQueue.CompletionAction] = []
        q.completionActionExecutor = { action, _, _ in
            firedActions.append(action)
        }
        ctrl.selectCompletionActionForTesting(.quitApp)
        #expect(q.completionAction == .quitApp)

        let task = q.enqueueCustom(kind: .copy, title: "Drain Test", destination: dir) {
            .success(())
        }
        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }
        ctrl.refresh()

        #expect(firedActions == [.quitApp])
        #expect(q.completionAction == .none)
        #expect(ctrl.selectedCompletionActionForTesting == .none)
    }
}
