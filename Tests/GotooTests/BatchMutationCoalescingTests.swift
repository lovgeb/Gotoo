import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Batch Mutation Transactions & Coalesced Journal/UI Updates", .serialized)
@MainActor
struct BatchMutationCoalescingTests {

    private func makeTempDir(_ prefix: String = "gotoo-batch-coalesce") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePersistedSpec(index: Int, destinationDir: URL) -> PersistedTransferSpec {
        PersistedTransferSpec(
            kind: .download,
            title: "Cloud File \(index)",
            destinationPath: destinationDir.appendingPathComponent("file-\(index).bin").path,
            cloudAccountID: UUID(),
            remoteTargetKind: .cloudDownload,
            remoteSourcePaths: ["remote-id-\(index)"],
            remoteFilename: "file-\(index).bin"
        )
    }

    @Test("Batching 500 persisted enqueues triggers 1 specs scan, 1 journal write, 1 listener call, and scales linearly")
    func batchEnqueue500TasksCoalescesJournalAndNotifications() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("transfer-queue.json")
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)

        let queue = TaskQueue(journalURL: journalURL)
        queue.maxConcurrent = 2
        defer {
            queue.cancelAll()
            TransferJournalStore.flushPendingWrites()
            TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        }

        var listenerCalls = 0
        let listenerID = queue.addChangeListener {
            listenerCalls += 1
        }
        defer { queue.removeChangeListener(listenerID) }

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            queue.performBatchUpdates {
                for idx in 0..<500 {
                    let spec = makePersistedSpec(index: idx, destinationDir: dir)
                    queue.enqueueAsyncRemoteTransfer(
                        kind: .download,
                        title: spec.title,
                        destination: dir.appendingPathComponent("file-\(idx).bin"),
                        persistedSpec: spec
                    ) { _, _ in
                        do {
                            try await Task.sleep(for: .seconds(30))
                            return .success(())
                        } catch {
                            return .failure(FileOpError(message: "Cancelled"))
                        }
                    }
                }
            }
        }

        TransferJournalStore.flushPendingWrites()

        #expect(queue.tasks.count == 500)
        #expect(listenerCalls == 1)
        #expect(queue.persistedSpecsScanCountForTesting == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
        #expect(elapsed < .seconds(2))

        let loaded = TransferJournalStore.loadWithStatus(from: journalURL)
        #expect(loaded.didFailDecode == false)
        #expect(loaded.entries.count == 500)
    }

    @Test("Nested performBatchUpdates only flushes once when the outermost batch completes")
    func nestedPerformBatchUpdatesFlushesOnce() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("nested-journal.json")
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)

        let queue = TaskQueue(journalURL: journalURL)
        queue.maxConcurrent = 0
        defer {
            queue.cancelAll()
            TransferJournalStore.flushPendingWrites()
            TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        }

        var listenerCalls = 0
        let listenerID = queue.addChangeListener {
            listenerCalls += 1
        }
        defer { queue.removeChangeListener(listenerID) }

        queue.performBatchUpdates {
            for idx in 0..<5 {
                let spec = makePersistedSpec(index: idx, destinationDir: dir)
                queue.enqueueAsyncRemoteTransfer(
                    kind: .download,
                    title: spec.title,
                    destination: dir.appendingPathComponent("outer-\(idx).bin"),
                    persistedSpec: spec
                ) { _, _ in .success(()) }
            }
            #expect(listenerCalls == 0)
            #expect(queue.persistedSpecsScanCountForTesting == 0)

            queue.performBatchUpdates {
                for idx in 5..<10 {
                    let spec = makePersistedSpec(index: idx, destinationDir: dir)
                    queue.enqueueAsyncRemoteTransfer(
                        kind: .download,
                        title: spec.title,
                        destination: dir.appendingPathComponent("inner-\(idx).bin"),
                        persistedSpec: spec
                    ) { _, _ in .success(()) }
                }
            }
            #expect(listenerCalls == 0)
            #expect(queue.persistedSpecsScanCountForTesting == 0)
        }

        TransferJournalStore.flushPendingWrites()
        #expect(queue.tasks.count == 10)
        #expect(listenerCalls == 1)
        #expect(queue.persistedSpecsScanCountForTesting == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
    }

    @Test("Bulk controls pauseAll, resumeAll, retryAllFailed, and cancelAll emit 1 notification and 1 journal write each")
    func bulkControlsCoalesceJournalAndNotifications() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("bulk-controls.json")
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)

        let queue = TaskQueue(journalURL: journalURL)
        queue.maxConcurrent = 0
        queue.autoRetryMaxAttempts = 0
        defer {
            queue.cancelAll()
            TransferJournalStore.flushPendingWrites()
            TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        }

        queue.performBatchUpdates {
            for idx in 0..<25 {
                let spec = makePersistedSpec(index: idx, destinationDir: dir)
                queue.enqueueAsyncRemoteTransfer(
                    kind: .download,
                    title: spec.title,
                    destination: dir.appendingPathComponent("bulk-\(idx).bin"),
                    persistedSpec: spec
                ) { _, _ in
                    .failure(FileOpError(message: "Simulated failure"))
                }
            }
        }
        TransferJournalStore.flushPendingWrites()

        var listenerCalls = 0
        let listenerID = queue.addChangeListener {
            listenerCalls += 1
        }
        defer { queue.removeChangeListener(listenerID) }

        // 1. pauseAll()
        listenerCalls = 0
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        queue.pauseAll()
        TransferJournalStore.flushPendingWrites()
        #expect(listenerCalls == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
        #expect(queue.pausedCount == 25)

        // 2. resumeAll()
        listenerCalls = 0
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        queue.resumeAll()
        TransferJournalStore.flushPendingWrites()
        #expect(listenerCalls == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
        #expect(queue.pausedCount == 0)
        #expect(queue.activeCount == 25)

        // 3. cancelAll()
        listenerCalls = 0
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        queue.cancelAll()
        TransferJournalStore.flushPendingWrites()
        #expect(listenerCalls == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
        #expect(queue.activeCount == 0)

        // 4. retryAllFailed() on a separate batch of failed tasks
        let retryQueue = TaskQueue(journalURL: journalURL)
        retryQueue.autoRetryMaxAttempts = 0
        retryQueue.maxConcurrent = 4
        defer {
            retryQueue.cancelAll()
            TransferJournalStore.flushPendingWrites()
        }

        retryQueue.performBatchUpdates {
            for idx in 0..<12 {
                let spec = makePersistedSpec(index: idx, destinationDir: dir)
                retryQueue.enqueueAsyncRemoteTransfer(
                    kind: .download,
                    title: spec.title,
                    destination: dir.appendingPathComponent("retry-\(idx).bin"),
                    persistedSpec: spec
                ) { _, _ in
                    .failure(FileOpError(message: "Temporary error"))
                }
            }
        }

        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline && retryQueue.failedCount < 12 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(retryQueue.retryableFailedCount == 12)

        retryQueue.maxConcurrent = 0
        TransferJournalStore.flushPendingWrites()
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        var retryListenerCalls = 0
        let retryListenerID = retryQueue.addChangeListener {
            retryListenerCalls += 1
        }
        defer { retryQueue.removeChangeListener(retryListenerID) }

        let retried = retryQueue.retryAllFailed()
        TransferJournalStore.flushPendingWrites()
        #expect(retried == 12)
        #expect(retryListenerCalls == 1)
        #expect(TransferJournalStore.diskWriteCountForTesting(for: journalURL) == 1)
    }

    @Test("TransferJournalStore.saveAsync coalesces rapid bursts and saveSync supersedes pending async snapshots")
    func transferJournalStoreCoalescesAsyncSavesAndSyncSupersedes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("coalesced-journal.json")
        TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        defer {
            TransferJournalStore.flushPendingWrites()
            TransferJournalStore.resetDiskWriteCountForTesting(for: journalURL)
        }

        var accumulated: [PersistedTransferSpec] = []
        accumulated.reserveCapacity(150)
        for idx in 1...150 {
            accumulated.append(makePersistedSpec(index: idx, destinationDir: dir))
            TransferJournalStore.saveAsync(accumulated, to: journalURL)
        }

        TransferJournalStore.flushPendingWrites()

        let writeCount = TransferJournalStore.diskWriteCountForTesting(for: journalURL)
        #expect(writeCount >= 1)
        #expect(writeCount < 150)

        let loaded = TransferJournalStore.loadWithStatus(from: journalURL)
        #expect(loaded.didFailDecode == false)
        #expect(loaded.entries.count == 150)

        // Verify saveSync supersedes pending async writes and persists the exact latest snapshot
        let staleSpecs = [makePersistedSpec(index: 999, destinationDir: dir)]
        let finalSpecs = [
            makePersistedSpec(index: 1001, destinationDir: dir),
            makePersistedSpec(index: 1002, destinationDir: dir),
        ]
        TransferJournalStore.saveAsync(staleSpecs, to: journalURL)
        let saved = TransferJournalStore.saveSync(finalSpecs, to: journalURL)
        TransferJournalStore.flushPendingWrites()

        #expect(saved == true)
        let syncedLoaded = TransferJournalStore.loadWithStatus(from: journalURL)
        #expect(syncedLoaded.didFailDecode == false)
        #expect(syncedLoaded.entries.count == 2)
        let hasFinalFirst = syncedLoaded.entries.contains { $0.id == finalSpecs[0].id }
        let hasFinalSecond = syncedLoaded.entries.contains { $0.id == finalSpecs[1].id }
        #expect(hasFinalFirst)
        #expect(hasFinalSecond)
    }

    @Test("Single-pass statusCountsSnapshot matches individual count getters and TaskListWindowController coalesces rapid refreshes")
    func statusCountsSnapshotAndWindowRefreshCoalescing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxConcurrent = q.maxConcurrent
        let prevAutoRetry = q.autoRetryMaxAttempts
        q.cancelAll()
        q.clearFinished()
        q.clearFailed()
        q.maxConcurrent = 0
        q.autoRetryMaxAttempts = 0
        defer {
            q.maxConcurrent = prevMaxConcurrent
            q.autoRetryMaxAttempts = prevAutoRetry
            q.cancelAll()
            q.clearFinished()
            q.clearFailed()
        }

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        ctrl.showWindow(nil)

        let baselineRefreshes = ctrl.refreshCountForTesting

        // Enqueue 25 tasks outside a batch (25 emitChange calls) -> coalesced to 1 refresh on next run-loop turn
        for idx in 0..<25 {
            q.enqueueCustom(kind: .copy, title: "Rapid \(idx)", destination: dir) {
                .success(())
            }
        }
        #expect(ctrl.refreshCountForTesting == baselineRefreshes)

        try await Task.sleep(for: .milliseconds(50))
        #expect(ctrl.refreshCountForTesting == baselineRefreshes + 1)

        // Direct refresh() remains synchronously callable
        ctrl.refresh()
        #expect(ctrl.refreshCountForTesting == baselineRefreshes + 2)

        // Pause 5 tasks and cancel 3 tasks, then verify statusCountsSnapshot matches individual getters
        for task in q.tasks.prefix(5) {
            q.pause(task)
        }
        for task in q.tasks.dropFirst(5).prefix(3) {
            q.cancel(task)
        }

        let counts = q.statusCountsSnapshot()
        #expect(counts.total == q.tasks.count)
        #expect(counts.active == q.activeCount)
        #expect(counts.paused == q.pausedCount)
        #expect(counts.failed == q.failedCount)
        #expect(counts.retryableFailed == q.retryableFailedCount)
        #expect(counts.total == 25)
        #expect(counts.paused == 5)
        #expect(counts.active == 22)
        #expect(counts.finished == 0)
        #expect(counts.cancelled == 3)
        #expect(counts.clearableFinished == 3)

        // Mark 2 waiting tasks as finished and 1 as failed to verify finished/cancelled/clearableFinished/failed counts.
        let remainingWaiting = q.tasks.filter { $0.state == .waiting }
        remainingWaiting[0].state = .finished
        remainingWaiting[1].state = .finished
        remainingWaiting[2].state = .failed("Simulated error")

        let updatedCounts = q.statusCountsSnapshot()
        #expect(updatedCounts.finished == 2)
        #expect(updatedCounts.cancelled == 3)
        #expect(updatedCounts.clearableFinished == 5)
        #expect(updatedCounts.failed == 1)
        #expect(updatedCounts.active == 19)
    }

    @Test("TaskListWindowController skips refreshes while hidden or closed and flushes once on showWindow or windowDidBecomeKey")
    func hiddenAndClosedWindowSkipsRefreshesUntilShownOrActivated() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxConcurrent = q.maxConcurrent
        let prevAutoRetry = q.autoRetryMaxAttempts
        q.cancelAll()
        q.clearFinished()
        q.maxConcurrent = 0
        q.autoRetryMaxAttempts = 0
        defer {
            q.maxConcurrent = prevMaxConcurrent
            q.autoRetryMaxAttempts = prevAutoRetry
            q.cancelAll()
            q.clearFinished()
        }

        let ctrl = TaskListWindowController(minimumRefreshInterval: .milliseconds(50))
        defer { ctrl.close() }

        let baselineRefreshes = ctrl.refreshCountForTesting

        // Hidden window: enqueuing and progress emissions must produce zero refreshes.
        let task = q.enqueueCustom(kind: .copy, title: "Hidden Transfer", destination: dir) {
            .success(())
        }
        for tick in 1...20 {
            task.progress = Double(tick) / 20.0
            q.emitChangeForTesting()
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(ctrl.refreshCountForTesting == baselineRefreshes)

        // Showing the window flushes pending state exactly once.
        ctrl.showWindow(nil)
        #expect(ctrl.refreshCountForTesting == baselineRefreshes + 1)

        // Closing the window cancels/gates subsequent updates.
        ctrl.close()
        let closedBaseline = ctrl.refreshCountForTesting
        for tick in 1...20 {
            task.progress = Double(tick) / 40.0
            q.emitChangeForTesting()
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(ctrl.refreshCountForTesting == closedBaseline)

        // Activating the window flushes pending state once.
        if let win = ctrl.window {
            ctrl.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: win))
        }
        #expect(ctrl.refreshCountForTesting == closedBaseline + 1)
    }

    @Test("TaskListWindowController throttles visible progress bursts and delivers trailing failure state to drawer and buttons")
    func visibleProgressBurstIsThrottledAndDeliversTrailingTerminalState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxConcurrent = q.maxConcurrent
        let prevAutoRetry = q.autoRetryMaxAttempts
        q.cancelAll()
        q.clearFinished()
        q.clearFailed()
        q.maxConcurrent = 0
        q.autoRetryMaxAttempts = 0
        defer {
            q.maxConcurrent = prevMaxConcurrent
            q.autoRetryMaxAttempts = prevAutoRetry
            q.cancelAll()
            q.clearFinished()
            q.clearFailed()
        }

        let ctrl = TaskListWindowController(minimumRefreshInterval: .milliseconds(80))
        defer { ctrl.close() }
        ctrl.showWindow(nil)

        let task = q.enqueueCustom(kind: .upload, title: "Throttled Upload", destination: dir) {
            .success(())
        }
        ctrl.refresh()
        ctrl.selectAndRevealTask(task.id)

        let beforeBurstRefreshes = ctrl.refreshCountForTesting
        task.state = .running
        task.bytesTotal = 10_000

        // Emit 15 rapid progress ticks inside a single throttle window, ending in a .failed transition.
        for tick in 1...14 {
            task.bytesCompleted = Int64(tick * 500)
            task.progress = Double(tick) / 20.0
            q.emitChangeForTesting()
            try await Task.sleep(for: .milliseconds(3))
        }
        task.state = .failed("Disk full")
        task.errorEntries = [TaskQueue.TaskErrorEntry(itemName: "archive.zip", message: "Disk full")]
        q.emitChangeForTesting()

        // Wait for the trailing throttled refresh to fire.
        try await Task.sleep(for: .milliseconds(130))

        let burstRefreshes = ctrl.refreshCountForTesting - beforeBurstRefreshes
        #expect(burstRefreshes >= 1)
        #expect(burstRefreshes <= 3)
        #expect(ctrl.isErrorDrawerVisibleForTesting == true)
        let drawerHasDiskFull = ctrl.selectedErrorDrawerTextForTesting.contains("Disk full")
        #expect(drawerHasDiskFull == true)
        #expect(ctrl.isRetryAllFailedEnabledForTesting == true)
    }

    @Test("TaskListWindowController diffs rows and columns on progress ticks and skips unchanged table and footer writes")
    func partialRowAndColumnDiffSkipsUnchangedRowsAndFooterWrites() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxConcurrent = q.maxConcurrent
        let prevAutoRetry = q.autoRetryMaxAttempts
        q.cancelAll()
        q.clearFinished()
        q.maxConcurrent = 0
        q.autoRetryMaxAttempts = 0
        defer {
            q.maxConcurrent = prevMaxConcurrent
            q.autoRetryMaxAttempts = prevAutoRetry
            q.cancelAll()
            q.clearFinished()
        }

        let ctrl = TaskListWindowController()
        defer { ctrl.close() }
        ctrl.showWindow(nil)

        var tasks: [TaskQueue.TaskItem] = []
        q.performBatchUpdates {
            for idx in 0..<10 {
                let item = q.enqueueCustom(kind: .copy, title: "Row \(idx)", destination: dir) {
                    .success(())
                }
                tasks.append(item)
            }
        }
        tasks[3].state = .running
        tasks[3].bytesTotal = 1000
        tasks[3].bytesCompleted = 250
        tasks[3].progress = 0.25
        tasks[3].etaSeconds = 8
        tasks[3].activeDurationSeconds = 1.0
        ctrl.refresh()

        // No-op refresh: no row changed and no footer count/setting changed.
        let partialBeforeNoOp = ctrl.partialTableReloadCountForTesting
        let footerBeforeNoOp = ctrl.footerUpdateCountForTesting
        ctrl.refresh()
        #expect(ctrl.partialTableReloadCountForTesting == partialBeforeNoOp)
        #expect(ctrl.lastReloadedRowIndexesForTesting.isEmpty)
        #expect(ctrl.lastReloadedColumnIndexesForTesting.isEmpty)
        #expect(ctrl.footerUpdateCountForTesting == footerBeforeNoOp)

        // Progress tick on row 3 only (staying .running): only row 3 and progress/eta/state/time columns reload.
        tasks[3].bytesCompleted = 600
        tasks[3].progress = 0.60
        tasks[3].etaSeconds = 4
        tasks[3].activeDurationSeconds = 2.0
        ctrl.refresh()

        #expect(ctrl.partialTableReloadCountForTesting == partialBeforeNoOp + 1)
        #expect(ctrl.lastReloadedRowIndexesForTesting == IndexSet(integer: 3))
        let columnIDs = ctrl.tableColumnIdentifiersForTesting
        let reloadedColumnIDs = Set(ctrl.lastReloadedColumnIndexesForTesting.map { columnIDs[$0] })
        #expect(reloadedColumnIDs == Set(["progress", "eta", "state", "time"]))
        #expect(ctrl.footerUpdateCountForTesting == footerBeforeNoOp)
    }

    @Test("500 progress ticks across 200 tasks incur zero hidden refreshes and bounded partial visible reloads")
    func highVolumeProgressTicksAcross200Tasks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxConcurrent = q.maxConcurrent
        let prevAutoRetry = q.autoRetryMaxAttempts
        q.cancelAll()
        q.clearFinished()
        q.maxConcurrent = 0
        q.autoRetryMaxAttempts = 0
        defer {
            q.maxConcurrent = prevMaxConcurrent
            q.autoRetryMaxAttempts = prevAutoRetry
            q.cancelAll()
            q.clearFinished()
        }

        let ctrl = TaskListWindowController(minimumRefreshInterval: .milliseconds(150))
        defer { ctrl.close() }

        q.performBatchUpdates {
            for idx in 0..<200 {
                _ = q.enqueueCustom(kind: .copy, title: "Bulk Task \(idx)", destination: dir) {
                    .success(())
                }
            }
        }
        let activeTask = try #require(q.tasks.first)
        activeTask.state = .running
        activeTask.bytesTotal = 500_000
        activeTask.activeDurationSeconds = 0.5
        ctrl.refresh()

        // 500 progress ticks while hidden -> 0 refreshes.
        let hiddenBaseline = ctrl.refreshCountForTesting
        for tick in 1...500 {
            activeTask.bytesCompleted = Int64(tick * 500)
            activeTask.progress = Double(tick) / 1000.0
            activeTask.etaSeconds = Double(500 - tick) / 10.0
            activeTask.activeDurationSeconds = Double(tick) * 0.1
            q.emitChangeForTesting()
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(ctrl.refreshCountForTesting == hiddenBaseline)

        // Show window -> 1 catch-up refresh.
        ctrl.showWindow(nil)
        #expect(ctrl.refreshCountForTesting == hiddenBaseline + 1)

        // 500 rapid progress ticks while visible -> coalesced/throttled to at most 1 trailing refresh, touching only row 0.
        let visibleBaseline = ctrl.refreshCountForTesting
        for tick in 501...1000 {
            activeTask.bytesCompleted = Int64(tick * 500)
            activeTask.progress = Double(tick) / 1000.0
            activeTask.etaSeconds = Double(1000 - tick) / 10.0
            activeTask.activeDurationSeconds = Double(tick) * 0.1
            q.emitChangeForTesting()
        }
        try await Task.sleep(for: .milliseconds(200))

        let visibleRefreshes = ctrl.refreshCountForTesting - visibleBaseline
        #expect(visibleRefreshes == 1)
        #expect(ctrl.lastReloadedRowIndexesForTesting == IndexSet(integer: 0))
    }
}
