import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

private final class LockedTestArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.withLock { storage.append(element) }
    }

    var values: [Element] {
        lock.withLock { storage }
    }
}

@Suite("ToolOperationBar and Cooperative Cancellation Tests", .serialized)
@MainActor
struct ToolOperationBarAndCancellationTests {

    @MainActor
    private final class RecordedBarAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    @MainActor
    private final class MockBarAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedBarAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedBarAnnouncement(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class BarVirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    @MainActor
    private final class BarManualScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: BarVirtualClock
        private var entries: [Entry] = []

        init(clock: BarVirtualClock) {
            self.clock = clock
        }

        var pendingCount: Int {
            entries.filter { !$0.isCancelled }.count
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    private func makeAnnouncementHarness(
        lowPriorityEnabled: Bool = true
    ) -> (
        service: AccessibilityAnnouncementService,
        poster: MockBarAnnouncementPoster,
        scheduler: BarManualScheduler,
        clock: BarVirtualClock
    ) {
        let clock = BarVirtualClock()
        let poster = MockBarAnnouncementPoster()
        let scheduler = BarManualScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { lowPriorityEnabled }
        )
        return (service, poster, scheduler, clock)
    }

    @Test("ToolOperationBar manages determinate/indeterminate states, cancel callback, and theme updates")
    func toolOperationBarLifecycle() {
        let bar = ToolOperationBar(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        #expect(bar.isHidden)
        #expect(!bar.isRunning)

        var cancelCount = 0
        bar.onCancel = { cancelCount += 1 }

        bar.startIndeterminate(status: "Scanning…")
        #expect(!bar.isHidden)
        #expect(bar.isRunning)
        #expect(bar.progressIndicator.isIndeterminate)
        #expect(bar.statusLabel.stringValue == "Scanning…")
        #expect(bar.cancelButton.isEnabled)

        bar.update(progress: .determinate(completed: 2, total: 4, message: "2 / 4"))
        #expect(!bar.progressIndicator.isIndeterminate)
        #expect(bar.progressIndicator.doubleValue == 0.5)
        #expect(bar.statusLabel.stringValue == "2 / 4")

        bar.applyTheme()
        bar.cancelButton.performClick(nil)
        #expect(cancelCount == 1)

        bar.stop(hide: true)
        #expect(bar.isHidden)
        #expect(!bar.isRunning)
        #expect(!bar.cancelButton.isEnabled)

        let expectedBase = GotooL10n.text("toolOperation.cancel.accessibilityLabel", defaultValue: "Cancel operation")
        #expect(bar.cancelButton.toolTip == expectedBase)

        bar.cancelButton.keyEquivalent = "\u{1b}"
        bar.refreshCancelTooltip()
        #expect(bar.cancelButton.toolTip == "\(expectedBase) Esc")

        bar.cancelShortcutLabel = "⌘."
        #expect(bar.cancelButton.toolTip == "\(expectedBase) ⌘.")
    }

    @Test("FileService.computeHashes stops within one 256 KB chunk when cancelled and emits byte progress")
    func fileServiceComputeHashesCancellation() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-hash-cancel-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("payload.bin")
        let totalSize = 1024 * 1024
        try Data(repeating: 0x3C, count: totalSize).write(to: fileURL)

        // 1. Pre-cancelled stops immediately
        let preToken = ToolOperationCancelToken()
        preToken.cancel()
        if case .success = FileService.computeHashes(for: fileURL, isCancelled: preToken.isCancelledClosure) {
            Issue.record("Expected pre-cancelled computeHashes to fail")
        }

        // 2. Cancelling after first 256 KB chunk stops before reading the rest of the file
        let chunkToken = ToolOperationCancelToken()
        let recordedBytes = LockedTestArray<Int64>()
        let cancelledRes = FileService.computeHashes(
            for: fileURL,
            isCancelled: chunkToken.isCancelledClosure,
            onProgress: { bytesRead, _ in
                recordedBytes.append(bytesRead)
                chunkToken.cancel()
            }
        )
        if case .success = cancelledRes {
            Issue.record("Expected mid-stream cancelled computeHashes to fail")
        }
        #expect(recordedBytes.values.count == 1)
        #expect(recordedBytes.values.first == Int64(256 * 1024))

        // 3. Full run emits monotonically increasing progress and computes valid hashes
        let fullProgress = LockedTestArray<Int64>()
        let fullTotals = LockedTestArray<Int64>()
        let fullRes = FileService.computeHashes(
            for: fileURL,
            onProgress: { read, total in
                fullProgress.append(read)
                fullTotals.append(total)
            }
        )
        guard case .success(let hashes) = fullRes else {
            Issue.record("Expected full computeHashes to succeed")
            return
        }
        #expect(hashes.byteCount == Int64(totalSize))
        #expect(fullProgress.values.count == 4)
        #expect(fullProgress.values.last == Int64(totalSize))
        #expect(fullTotals.values.last == Int64(totalSize))
    }

    @Test("FolderSyncService.execute reports per-item progress and stops cleanly on cancellation")
    func folderSyncExecuteProgressAndCancellation() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-sync-cancel-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        var syncItems: [FolderSyncItem] = []
        for idx in 1...4 {
            let name = "file\(idx).txt"
            try Data("hello \(idx)".utf8).write(to: leftDir.appendingPathComponent(name))
            syncItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: 8,
                    rightSize: nil,
                    leftModified: Date(),
                    rightModified: nil
                )
            )
        }

        // 1. Cancel after first item completes
        let token = ToolOperationCancelToken()
        let progressCompleted = LockedTestArray<Int>()
        let progressTotals = LockedTestArray<Int>()
        let cancelledResult = FolderSyncService.execute(
            items: syncItems,
            leftRoot: leftDir,
            rightRoot: rightDir,
            isCancelled: token.isCancelledClosure,
            onProgress: { completed, total in
                progressCompleted.append(completed)
                progressTotals.append(total)
                if completed >= 1 {
                    token.cancel()
                }
            }
        )
        #expect(cancelledResult.cancelled)
        #expect(cancelledResult.succeeded == 1)
        #expect(progressCompleted.values.contains(0))
        #expect(progressCompleted.values.contains(1))
        #expect(progressTotals.values.allSatisfy { $0 == 4 })

        // 2. Async endpoint overload forwards progress to completion
        let asyncCompleted = LockedTestArray<Int>()
        let asyncTotals = LockedTestArray<Int>()
        let fullResult = await FolderSyncService.execute(
            items: syncItems,
            left: LocalSyncEndpoint(rootURL: leftDir),
            right: LocalSyncEndpoint(rootURL: rightDir),
            onProgress: { completed, total in
                asyncCompleted.append(completed)
                asyncTotals.append(total)
            }
        )
        #expect(!fullResult.cancelled)
        #expect(fullResult.succeeded == 4)
        #expect(asyncCompleted.values.last == 4)
        #expect(asyncTotals.values.last == 4)
    }

    @Test("ArchiveInspectorWindowController cancels loadTask and extractTask on close and Cancel button")
    func archiveInspectorCloseCancelsExtractTask() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-arc-cancel-\(UUID().uuidString)", isDirectory: true)
        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let outDir = tempRoot.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try Data("archive payload".utf8).write(to: srcDir.appendingPathComponent("note.txt"))
        let zipURL = tempRoot.appendingPathComponent("sample.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "note.txt"]
        try zipProc.run()
        zipProc.waitUntilExit()
        try #require(zipProc.terminationStatus == 0)

        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        await controller.waitForLoadForTesting()
        #expect(!controller.operationBarForTesting.isRunning)

        #expect(controller.selectEntry(named: "note.txt"))
        controller.performSelectiveExtractForTesting(to: outDir)
        #expect(controller.isExtractingForTesting)
        #expect(controller.hasActiveExtractTaskForTesting)
        #expect(controller.operationBarForTesting.isRunning)

        // Cancel button must cancel extractTask and stop ToolOperationBar immediately,
        // while closing the window cancels read-only loadTask without aborting in-flight extractions.
        controller.cancelActiveOperation()
        #expect(!controller.isExtractingForTesting)
        #expect(!controller.hasActiveExtractTaskForTesting)
        #expect(!controller.operationBarForTesting.isRunning)

        controller.loadArchive()
        #expect(controller.hasActiveLoadTaskForTesting)
        controller.close()
        #expect(!controller.hasActiveLoadTaskForTesting)
        #expect(!controller.operationBarForTesting.isRunning)
    }

    @Test("Tool windows wire ToolOperationBar and cancel cleanly without leaking state")
    func toolWindowsCancelControls() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-tool-bars-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("data.bin")
        try Data(repeating: 0x11, count: 1024).write(to: sampleFile)

        // FileHashWindowController
        let hashWC = FileHashWindowController(url: sampleFile)
        hashWC.cancelHashing()
        #expect(!hashWC.hasActiveHashTaskForTesting)
        #expect(!hashWC.operationBarForTesting.isRunning)
        hashWC.window?.close()

        // ConvertImageWindowController
        let convertWC = ConvertImageWindowController(entries: [])
        #expect(convertWC.operationBarForTesting.isHidden)
        convertWC.window?.close()

        // DedupeStudioWindowController
        let dedupeWC = DedupeStudioWindowController(directory: tempDir, precomputedGroups: [], embedded: true)
        dedupeWC.cancelActiveScan()
        #expect(!dedupeWC.isScanningForTesting)
        #expect(!dedupeWC.operationBarForTesting.isRunning)

        // FolderSyncWindowController cancels in place without closing window
        let syncWC = FolderSyncWindowController(leftURL: tempDir, rightURL: tempDir)
        syncWC.cancelActiveOperation()
        #expect(!syncWC.hasActiveScanForTesting)
        #expect(!syncWC.operationBarForTesting.isRunning)
        syncWC.window?.close()
    }

    @Test("ToolOperationBar throttles determinate milestones, posts valueChanged notifications, and cleans up on stop")
    func toolOperationBarAnnouncementsAndThrottling() {
        let h = makeAnnouncementHarness()
        let bar = ToolOperationBar(
            frame: NSRect(x: 0, y: 0, width: 320, height: 28),
            announcementService: h.service,
            announcementChannel: .fileTools
        )

        var recordedDescriptions: [String?] = []
        bar.onProgressValueChangedForTesting = { desc in
            recordedDescriptions.append(desc)
        }

        bar.startDeterminate(status: "Hashing…", fraction: 0.0)
        #expect(bar.progressIndicator.accessibilityValueDescription() == "0% · Hashing…")
        #expect(bar.valueChangedNotificationCountForTesting == 1)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].message == "Hashing…")
        #expect(h.poster.posted[0].priority == .low)

        // Sub-milestone update within 2 seconds updates value description without spamming VoiceOver
        bar.update(progress: .determinate(completed: 10, total: 100, message: "10 KB / 100 KB"))
        #expect(bar.progressIndicator.accessibilityValueDescription() == "10% · 10 KB / 100 KB")
        #expect(bar.valueChangedNotificationCountForTesting == 2)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 1)

        // Crossing 25% milestone announces immediately after channel debounce
        bar.update(progress: .determinate(completed: 25, total: 100, message: "25 KB / 100 KB"))
        #expect(bar.progressIndicator.accessibilityValueDescription() == "25% · 25 KB / 100 KB")
        #expect(bar.valueChangedNotificationCountForTesting == 3)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "25 KB / 100 KB (25%)")
        #expect(h.poster.posted[1].priority == .low)

        // Update within same 25% bucket before 2 seconds is suppressed
        bar.update(progress: .determinate(completed: 30, total: 100, message: "30 KB / 100 KB"))
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 2)

        // After 2 seconds elapse, next changed determinate progress announces
        h.scheduler.advance(by: 2.0)
        bar.update(progress: .determinate(completed: 35, total: 100, message: "35 KB / 100 KB"))
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].message == "35 KB / 100 KB (35%)")

        // Pending progress announcement is cancelled by stop(hide: true)
        bar.update(progress: .determinate(completed: 50, total: 100, message: "50 KB / 100 KB"))
        #expect(h.scheduler.pendingCount == 1)
        bar.stop(hide: true)
        #expect(h.scheduler.pendingCount == 0)
        #expect(bar.progressIndicator.accessibilityValueDescription() == nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
        #expect(recordedDescriptions.count == bar.valueChangedNotificationCountForTesting)

        // stop(hide:finalStatus:priority:) announces completion cleanly even when low-priority is disabled
        let quietHarness = makeAnnouncementHarness(lowPriorityEnabled: false)
        let quietBar = ToolOperationBar(
            frame: NSRect(x: 0, y: 0, width: 320, height: 28),
            announcementService: quietHarness.service,
            announcementChannel: .fileTools
        )
        quietBar.startIndeterminate(status: "Extracting…")
        quietHarness.scheduler.advance(by: 0.30)
        #expect(quietHarness.poster.posted.isEmpty)

        quietBar.stop(hide: true, finalStatus: "Extracted 3 items", priority: .medium)
        quietHarness.scheduler.advance(by: 0.30)
        #expect(quietHarness.poster.posted.count == 1)
        #expect(quietHarness.poster.posted[0].message == "Extracted 3 items")
        #expect(quietHarness.poster.posted[0].priority == .medium)
    }

    @Test("ToolOperationBar announces indeterminate status changes without duplicate no-op notifications")
    func toolOperationBarIndeterminateStatusUpdates() {
        let h = makeAnnouncementHarness()
        let bar = ToolOperationBar(
            frame: NSRect(x: 0, y: 0, width: 320, height: 28),
            announcementService: h.service,
            announcementChannel: .dedupeStudio
        )

        bar.startIndeterminate(status: "Scanning…")
        #expect(bar.progressIndicator.accessibilityValueDescription() == "Scanning…")
        #expect(bar.valueChangedNotificationCountForTesting == 1)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].message == "Scanning…")

        // Identical indeterminate status is a no-op
        bar.updateIndeterminate(status: "Scanning…")
        #expect(bar.valueChangedNotificationCountForTesting == 1)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 1)

        // Distinct indeterminate status posts .valueChanged and announces
        bar.updateIndeterminate(status: "Comparing hashes…")
        #expect(bar.progressIndicator.accessibilityValueDescription() == "Comparing hashes…")
        #expect(bar.valueChangedNotificationCountForTesting == 2)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "Comparing hashes…")
    }

    @Test("ToolOperationBar conforms to TextScaleResponsive and expands cleanly from 100% to 200%")
    func toolOperationBarTextScaling() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let regularBar = ToolOperationBar(frame: NSRect(x: 0, y: 0, width: 320, height: 28), compact: false)
        let compactBar = ToolOperationBar(frame: NSRect(x: 0, y: 0, width: 260, height: 24), compact: true)
        #expect((regularBar as NSView) is any TextScaleResponsive)
        #expect(regularBar.preferredHeight(for: 1.0) == 28)
        #expect(compactBar.preferredHeight(for: 1.0) == DesignTokens.minPointerTarget)
        #expect(regularBar.intrinsicContentSize.height == 28)
        #expect(compactBar.intrinsicContentSize.height == 24)
        let baseStatusFontSize = regularBar.statusLabel.font?.pointSize ?? 0
        let baseCancelFontSize = regularBar.cancelButton.font?.pointSize ?? 0

        DesignTokens.configureTextScale(1.5)
        regularBar.applyTextScale()
        compactBar.applyTextScale()
        #expect(regularBar.preferredHeight(for: 1.5) == 42)
        #expect(compactBar.preferredHeight(for: 1.5) == 36)
        #expect(regularBar.intrinsicContentSize.height == 42)
        #expect(compactBar.intrinsicContentSize.height == 36)

        DesignTokens.configureTextScale(2.0)
        regularBar.applyTextScale()
        compactBar.applyTextScale()
        #expect(regularBar.preferredHeight(for: 2.0) == 56)
        #expect(compactBar.preferredHeight(for: 2.0) == 48)
        #expect(regularBar.intrinsicContentSize.height == 56)
        #expect(compactBar.intrinsicContentSize.height == 48)
        #expect((regularBar.statusLabel.font?.pointSize ?? 0) > baseStatusFontSize)
        #expect((regularBar.cancelButton.font?.pointSize ?? 0) > baseCancelFontSize)
    }

    @Test("All five non-SmartClean host controllers wire channels and scale operationBar cleanly at 200% text scale")
    func hostToolWindowsScalingAndChannelWiring() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-tool-scale-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("data.bin")
        try Data(repeating: 0x22, count: 1024).write(to: sampleFile)

        DesignTokens.configureTextScale(1.0)
        let h = makeAnnouncementHarness()

        let hashWC = FileHashWindowController(url: sampleFile)
        hashWC.announcementService = h.service
        defer { hashWC.window?.close() }
        #expect((hashWC as NSWindowController) is any TextScaleResponsive)
        #expect(hashWC.operationBarForTesting.announcementChannel == .fileTools)
        #expect(hashWC.operationBarForTesting.announcementService === h.service)

        let convertWC = ConvertImageWindowController(entries: [])
        convertWC.announcementService = h.service
        defer { convertWC.window?.close() }
        #expect((convertWC as NSWindowController) is any TextScaleResponsive)
        #expect(convertWC.operationBarForTesting.announcementChannel == .fileTools)
        #expect(convertWC.operationBarForTesting.announcementService === h.service)

        let dedupeWC = DedupeStudioWindowController(directory: tempDir, precomputedGroups: [], embedded: true)
        dedupeWC.announcementService = h.service
        #expect(dedupeWC.operationBarForTesting.announcementChannel == .dedupeStudio)
        #expect(dedupeWC.operationBarForTesting.announcementService === h.service)

        let syncWC = FolderSyncWindowController(leftURL: tempDir, rightURL: tempDir)
        syncWC.announcementService = h.service
        defer { syncWC.window?.close() }
        #expect(syncWC.operationBarForTesting.announcementChannel == .folderSync)
        #expect(syncWC.operationBarForTesting.announcementService === h.service)

        let archiveWC = ArchiveInspectorWindowController(archiveURL: sampleFile)
        archiveWC.announcementService = h.service
        defer { archiveWC.close() }
        #expect(archiveWC.operationBarForTesting.announcementChannel == .fileTools)
        #expect(archiveWC.operationBarForTesting.announcementService === h.service)

        // Scale to 200% and verify every host controller expands its operationBar
        DesignTokens.configureTextScale(2.0)
        hashWC.applyTextScale()
        convertWC.applyTextScale()
        dedupeWC.applyTextScale()
        syncWC.applyTextScale()
        archiveWC.applyTextScale()

        syncWC.window?.layoutIfNeeded()
        archiveWC.window?.layoutIfNeeded()
        dedupeWC.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()

        #expect(hashWC.operationBarForTesting.frame.height >= 56)
        #expect(convertWC.operationBarForTesting.frame.height >= 56)
        #expect(syncWC.operationBarForTesting.frame.height >= 56)
        #expect(archiveWC.operationBarForTesting.frame.height >= 56)
        #expect(dedupeWC.operationBarForTesting.intrinsicContentSize.height == 48)
    }
}
