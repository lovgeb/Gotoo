import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("ArchiveInspectorWindowController State Machine, Recovery & Gating Tests", .serialized)
@MainActor
struct ArchiveInspectorStateAndRecoveryTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeZipArchive(in dir: URL, name: String = "fixture.zip", files: [(String, String)]) throws -> URL {
        let srcDir = dir.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        var fileEntries: [FileEntry] = []
        for (fileName, content) in files {
            let fileURL = srcDir.appendingPathComponent(fileName)
            try Data(content.utf8).write(to: fileURL)
            fileEntries.append(FileService.makeEntry(for: fileURL))
        }
        let zipURL = dir.appendingPathComponent(name)
        let result = FileService.compress(fileEntries, to: zipURL, format: .zip)
        guard case .success = result else {
            Issue.record("Failed to create zip fixture: \(result)")
            throw CancellationError()
        }
        return zipURL
    }

    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 512) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder else {
            return ([], false)
        }
        var visited: [NSView] = [start]
        var cursor: NSView? = start.nextKeyView
        var steps = 0
        while let current = cursor, steps < limit {
            if current === start {
                return (visited, true)
            }
            let alreadyVisited = visited.contains(where: { $0 === current })
            if alreadyVisited {
                return (visited, false)
            }
            visited.append(current)
            cursor = current.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @Test("Load failure shows inline Retry card, gates actions, and recovers when Retry is clicked")
    func loadFailureRecoveryAndActionGating() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-arc-fail-retry")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveURL = dir.appendingPathComponent("recoverable.zip")
        let controller = ArchiveInspectorWindowController(archiveURL: archiveURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        // 1. Failed load enters .failed state and shows inline recovery card with Retry button.
        let isFailedState: Bool
        if case .failed = controller.loadStateForTesting {
            isFailedState = true
        } else {
            isFailedState = false
        }
        #expect(isFailedState)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.inlineStateContainerForTesting.isHidden == false)
        #expect(controller.retryLoadButtonForTesting.isHidden == false)
        #expect(controller.retryLoadButtonForTesting.isEnabled == true)
        #expect(
            controller.retryLoadButtonForTesting.title
                == GotooL10n.text("archiveInspector.action.retry", defaultValue: "Retry")
        )
        #expect(!controller.inlineStateMessageLabelForTesting.stringValue.isEmpty)
        #expect(controller.statsTextForTesting == controller.inlineStateMessageLabelForTesting.stringValue)
        #expect(controller.previewTextForTesting == controller.inlineStateMessageLabelForTesting.stringValue)

        // 2. Action buttons remain disabled and programmatic calls do not start tasks or enqueue extractions.
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == false)
        #expect(controller.extractToButtonForTesting.isEnabled == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == false)

        var extractedCallbackCalled = false
        controller.onExtracted = { _ in extractedCallbackCalled = true }
        controller.triggerTestIntegrityForTesting()
        controller.extractAllHereForTesting()
        controller.performSelectiveExtractForTesting(to: dir)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.hasActiveTestTaskForTesting == false)
        #expect(controller.hasActiveExtractTaskForTesting == false)
        #expect(extractedCallbackCalled == false)

        // 3. Once the archive exists, clicking Retry invokes loadArchive() and recovers cleanly.
        _ = try makeZipArchive(in: dir, name: "recoverable.zip", files: [("hello.txt", "recovered-body")])
        controller.retryLoadButtonForTesting.performClick(nil)
        #expect(controller.loadStateForTesting == .loading)
        #expect(controller.activeOperationForTesting == .loading)
        await controller.waitForLoadForTesting()

        #expect(controller.loadStateForTesting == .loaded)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.inlineStateContainerForTesting.isHidden == true)
        #expect(controller.retryLoadButtonForTesting.isHidden == true)
        #expect(controller.displayedEntryNamesForTesting == ["hello.txt"])
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == true)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == true)
    }

    @Test("Cancelling an active load shows inline Reload card, disables actions, and reloads cleanly")
    func cancelledLoadShowsInlineReloadAndRecovers() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-arc-cancel-reload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeZipArchive(in: dir, name: "cancelable.zip", files: [("doc.txt", "payload")])
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }

        #expect(controller.loadStateForTesting == .loading)
        #expect(controller.activeOperationForTesting == .loading)
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == false)
        #expect(controller.extractToButtonForTesting.isEnabled == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == false)

        // Cancel active load via unified cancelActiveOperation().
        controller.cancelActiveOperation()

        let isCancelledState: Bool
        if case .cancelled = controller.loadStateForTesting {
            isCancelledState = true
        } else {
            isCancelledState = false
        }
        #expect(isCancelledState)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.hasActiveLoadTaskForTesting == false)
        #expect(controller.operationBarForTesting.isRunning == false)
        #expect(controller.inlineStateContainerForTesting.isHidden == false)
        #expect(controller.retryLoadButtonForTesting.isHidden == false)
        #expect(
            controller.retryLoadButtonForTesting.title
                == GotooL10n.text("archiveInspector.action.reload", defaultValue: "Reload")
        )
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == false)
        #expect(controller.extractToButtonForTesting.isEnabled == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == false)

        let expectedCancel = GotooL10n.text("archiveInspector.status.loadCancelled", defaultValue: "Archive loading was cancelled")
        #expect(controller.statsTextForTesting == expectedCancel)
        #expect(controller.previewTextForTesting == expectedCancel)

        // Clicking Reload restarts loadArchive() and succeeds without stale task overlap.
        controller.retryLoadButtonForTesting.performClick(nil)
        #expect(controller.loadStateForTesting == .loading)
        #expect(controller.activeOperationForTesting == .loading)
        await controller.waitForLoadForTesting()

        #expect(controller.loadStateForTesting == .loaded)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.inlineStateContainerForTesting.isHidden == true)
        #expect(controller.displayedEntryNamesForTesting == ["doc.txt"])
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == true)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == true)
    }

    @Test("Empty valid archive shows empty-archive state instead of failure and disables Extract All")
    func emptyValidArchiveShowsEmptyState() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-arc-empty")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Two 512-byte zero blocks form a valid empty POSIX tar archive.
        let emptyTarURL = dir.appendingPathComponent("empty.tar")
        try Data(repeating: 0, count: 1024).write(to: emptyTarURL)

        let controller = ArchiveInspectorWindowController(archiveURL: emptyTarURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        #expect(controller.loadStateForTesting == .loaded)
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.displayedEntryNamesForTesting.isEmpty)
        #expect(controller.inlineStateContainerForTesting.isHidden == false)
        #expect(controller.retryLoadButtonForTesting.isHidden == true)
        #expect(
            controller.inlineStateTitleLabelForTesting.stringValue
                == GotooL10n.text("archiveInspector.state.emptyTitle", defaultValue: "Archive is Empty")
        )
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == false)
        #expect(controller.extractToButtonForTesting.isEnabled == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == true)

        var extractedCallbackCalled = false
        controller.onExtracted = { _ in extractedCallbackCalled = true }
        controller.extractAllHereForTesting()
        #expect(extractedCallbackCalled == false)
    }

    @Test("Single foreground operation exclusivity blocks concurrent test and extraction during load and testing")
    func singleForegroundOperationExclusivity() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-arc-exclusivity")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeZipArchive(in: dir, name: "exclusive.zip", files: [("item.txt", "content")])
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }

        // While initial load is active, testIntegrityClicked, performSelectiveExtract, and extractAllHere must be no-ops.
        #expect(controller.isLoadingForTesting == true)
        #expect(controller.activeOperationForTesting == .loading)
        var extractedCalledDuringLoad = false
        controller.onExtracted = { _ in extractedCalledDuringLoad = true }
        controller.triggerTestIntegrityForTesting()
        controller.performSelectiveExtractForTesting(to: dir)
        controller.extractAllHereForTesting()
        #expect(controller.activeOperationForTesting == .loading)
        #expect(controller.isTestingForTesting == false)
        #expect(controller.hasActiveTestTaskForTesting == false)
        #expect(controller.isExtractingForTesting == false)
        #expect(controller.hasActiveExtractTaskForTesting == false)
        #expect(extractedCalledDuringLoad == false)

        await controller.waitForLoadForTesting()
        #expect(controller.loadStateForTesting == .loaded)
        #expect(controller.activeOperationForTesting == .none)

        // While testIntegrity is active, selective extract, extractAll, and loadArchive are blocked,
        // and cancelActiveOperation cancels only the active test cleanly.
        #expect(controller.selectEntry(named: "item.txt") == true)
        controller.triggerTestIntegrityForTesting()
        #expect(controller.activeOperationForTesting == .testing)
        #expect(controller.isTestingForTesting == true)
        #expect(controller.extractPrimaryButtonForTesting.isEnabled == false)
        #expect(controller.extractToButtonForTesting.isEnabled == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == false)

        controller.performSelectiveExtractForTesting(to: dir)
        controller.extractAllHereForTesting()
        controller.loadArchive()
        #expect(controller.activeOperationForTesting == .testing)
        #expect(controller.hasActiveExtractTaskForTesting == false)
        #expect(controller.hasActiveLoadTaskForTesting == false)

        controller.cancelActiveOperation()
        #expect(controller.activeOperationForTesting == .none)
        #expect(controller.isTestingForTesting == false)
        #expect(controller.hasActiveTestTaskForTesting == false)
        #expect(controller.operationBarForTesting.isRunning == false)
        #expect(controller.testIntegrityButtonForTesting.isEnabled == true)
    }

    @Test("Footer, header, and recovery controls render through GotooL10n without mixed CJK in default English locale")
    func localizationConsistencyInDefaultLocale() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-arc-l10n")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeZipArchive(in: dir, name: "l10n.zip", files: [("readme.txt", "hello")])
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        #expect(controller.upButtonForTesting.title == GotooL10n.text("archiveInspector.up", defaultValue: "Up"))
        #expect(controller.extractPrimaryButtonForTesting.title == GotooL10n.text("archiveInspector.extractAll", defaultValue: "Extract All"))
        #expect(controller.extractToButtonForTesting.title == GotooL10n.text("archiveInspector.extractTo", defaultValue: "Extract To…"))
        #expect(controller.testIntegrityButtonForTesting.title == GotooL10n.text("archiveInspector.testIntegrity", defaultValue: "Test Integrity"))
        #expect(
            controller.selectionSummaryLabelForTesting.stringValue
                == GotooL10n.format("archiveInspector.selectionSummary.directoryCountFormat", defaultValue: "%lld items in current folder", Int64(1))
        )

        #expect(controller.selectEntry(named: "readme.txt") == true)
        #expect(
            controller.extractPrimaryButtonForTesting.title
                == GotooL10n.format("archiveInspector.extractSelectedFormat", defaultValue: "Extract Selected (%lld)", Int64(1))
        )
        #expect(
            controller.selectionSummaryLabelForTesting.stringValue
                == GotooL10n.format(
                    "archiveInspector.selectionSummary.selectedFormat",
                    defaultValue: "%lld selected · %lld total",
                    Int64(1),
                    Int64(1)
                )
        )
    }

    @Test("Inline recovery card stays keyboard-focusable, hairline-bordered, and unclipped at 200% text scale and 700x440")
    func inlineRecoveryLayoutKeyLoopAndContrastAt200Percent() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(2.0)

        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = try makeTempDir(prefix: "gotoo-arc-recovery-200")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingURL = dir.appendingPathComponent("missing.zip")
        let controller = ArchiveInspectorWindowController(archiveURL: missingURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 700, height: 440))
        controller.applyTheme()
        let contentView = try #require(window.contentView)
        contentView.layoutSubtreeIfNeeded()

        // 1. Hairline 0.5pt border in default contrast mode (stitch-ui-guardrails.md §5).
        let cardLayer = try #require(controller.inlineStateCardForTesting.layer)
        let expectedBorderWidth = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        #expect(cardLayer.borderWidth == expectedBorderWidth)

        // 2. Retry button is visible, unclipped inside inlineStateContainer, and present in closed key-view loop.
        let containerBounds = controller.inlineStateContainerForTesting.bounds
        let cardFrame = controller.inlineStateCardForTesting.frame
        let retryInContainer = controller.inlineStateContainerForTesting.convert(
            controller.retryLoadButtonForTesting.bounds,
            from: controller.retryLoadButtonForTesting
        )
        #expect(cardFrame.width > 0)
        #expect(cardFrame.height > 0)
        #expect(cardFrame.minX >= containerBounds.minX)
        #expect(cardFrame.maxX <= containerBounds.maxX)
        #expect(cardFrame.minY >= containerBounds.minY)
        #expect(cardFrame.maxY <= containerBounds.maxY)
        #expect(retryInContainer.width >= 40)
        #expect(retryInContainer.height >= 24)
        #expect(retryInContainer.minY >= containerBounds.minY)
        #expect(retryInContainer.maxY <= containerBounds.maxY)

        let loop = walkKeyViewLoop(in: window)
        #expect(loop.closed == true)
        let retryInLoop = loop.visited.contains(where: { $0 === controller.retryLoadButtonForTesting })
        #expect(retryInLoop == true)
        let cancelInLoop = loop.visited.contains(where: { $0 === controller.operationBarForTesting.cancelButton })
        #expect(cancelInLoop == false)
        #expect(loop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
    }
}
