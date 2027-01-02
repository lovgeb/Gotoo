import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@MainActor
private final class TimelineKeyableTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("Transaction Timeline Feedback Tests", .serialized)
struct TransactionTimelineFeedbackTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let matched = root as? T { return matched }
        for child in root.subviews {
            if let hit = findFirst(ofType: type, in: child) {
                return hit
            }
        }
        return nil
    }

    @MainActor
    @Test("Multi-line rollback failure renders full banner with labeled copy and dismiss actions and clears on success or reload")
    func multiLineRollbackBannerCopyDismissAndClear() throws {
        let dir = try makeTempDir("gotoo-timeline-banner")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 640, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)

        let multiLineError = [
            "目标缺失无法撤回：alpha.pdf",
            "原位置已存在同名项：beta.png",
            "恢复备注失败 gamma.txt：没有权限",
        ].joined(separator: "\n")

        ctrl.applyRollbackFailureForTesting(multiLineError)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        #expect(ctrl.rollbackErrorBannerTextForTesting == multiLineError)
        #expect(!ctrl.inlineStatusTextForTesting.contains("\n"))

        let copyBtn = ctrl.rollbackErrorCopyButtonForTesting
        let dismissBtn = ctrl.rollbackErrorDismissButtonForTesting
        let copyLabel = copyBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dismissLabel = dismissBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!copyLabel.isEmpty)
        #expect(!dismissLabel.isEmpty)

        // Copy button writes full multi-line error to pasteboard
        NSPasteboard.general.clearContents()
        _ = copyBtn.accessibilityPerformPress()
        #expect(NSPasteboard.general.string(forType: .string) == multiLineError)

        // Dismiss button hides banner and clears inline status
        _ = dismissBtn.accessibilityPerformPress()
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)
        #expect(ctrl.rollbackErrorBannerTextForTesting.isEmpty)
        #expect(ctrl.inlineStatusTextForTesting.isEmpty)

        // Success clears an active error banner
        ctrl.applyRollbackFailureForTesting(multiLineError)
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        ctrl.applyRollbackSuccessForTesting("已完整回滚 1 项文件变更")
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)

        // Reload clears an active error banner
        ctrl.applyRollbackFailureForTesting(multiLineError)
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        ctrl.reload()
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)
    }

    @MainActor
    @Test("TimelineOpCell shows rolled-back and pending badges for partial and rolledBack batches")
    func operationCellBadgesAndPartialMeta() throws {
        let dir = try makeTempDir("gotoo-timeline-op-badges")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcA = dir.appendingPathComponent("a.txt")
        let dstA = dir.appendingPathComponent("a_moved.txt")
        let srcB = dir.appendingPathComponent("b.txt")
        let dstB = dir.appendingPathComponent("b_moved.txt")
        try Data("a".utf8).write(to: dstA)
        // dstB intentionally missing so rollback partially succeeds (a restored, b fails)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let partialTx = try journal.recordTransaction(
            origin: "AI",
            title: "Partial batch",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: srcA.path, dstPath: dstA.path),
                TransactionOpRecord(txID: UUID(), seq: 1, kind: .move, srcPath: srcB.path, dstPath: dstB.path),
            ]
        )
        let partialResult = journal.rollback(transactionID: partialTx.id)
        if case .success = partialResult {
            Issue.record("Expected partial rollback failure when dstB is missing")
        }

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        let expectedPartialMeta = String(
            format: GotooL10n.text("timeline.ops.partialMeta", defaultValue: "Rolled back %d/%d items"),
            1,
            2
        )
        #expect(ctrl.opsHeaderMetaTextForTesting.contains(expectedPartialMeta))

        let row0 = try #require(ctrl.opRowStateForTesting(at: 0))
        let row1 = try #require(ctrl.opRowStateForTesting(at: 1))
        let rolledBackBadge = GotooL10n.text("timeline.op.rolledBack", defaultValue: "Rolled Back")
        let pendingBadge = GotooL10n.text("timeline.op.pendingRollback", defaultValue: "Pending")

        #expect(row0.badgeHidden == false)
        #expect(row0.badgeText == rolledBackBadge)
        #expect(row1.badgeHidden == false)
        #expect(row1.badgeText == pendingBadge)

        // Now test a fully rolled-back batch
        let srcC = dir.appendingPathComponent("c.txt")
        let dstC = dir.appendingPathComponent("c_moved.txt")
        try Data("c".utf8).write(to: dstC)
        let fullTx = try journal.recordTransaction(
            origin: "AI",
            title: "Full rollback batch",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: srcC.path, dstPath: dstC.path)
            ]
        )
        if case .failure(let err) = journal.rollback(transactionID: fullTx.id) {
            Issue.record("Expected full rollback success, got: \(err.message)")
        }

        ctrl.reload()
        ctrl.rootView.layoutSubtreeIfNeeded()
        let fullRow = try #require(ctrl.opRowStateForTesting(at: 0))
        #expect(fullRow.badgeHidden == false)
        #expect(fullRow.badgeText == rolledBackBadge)
    }

    @MainActor
    @Test("Journal SQLite read failure shows interactive retry UI, hides empty overlay, and recovers on retry")
    func journalReadFailureShowsRetryAndRecovers() throws {
        let dir = try makeTempDir("gotoo-timeline-read-err")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 320, height: 220)
        ctrl.rootView.layoutSubtreeIfNeeded()

        // Break the transactions table to trigger a real SQLite read error
        _ = try db.execute("DROP TABLE transactions;")
        ctrl.reload()
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isLoadErrorVisibleForTesting == true)
        #expect(!ctrl.loadErrorMessageForTesting.isEmpty)

        let emptyOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: ctrl.rootView))
        #expect(emptyOverlay.isHidden == true)
        #expect(emptyOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let retryBtn = ctrl.loadErrorRetryButtonForTesting
        let retryLabel = retryBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!retryLabel.isEmpty)

        // Restore schema and verify retry button recovers cleanly
        _ = try db.execute(
            """
            CREATE TABLE transactions (
                tx_id TEXT PRIMARY KEY,
                origin TEXT NOT NULL,
                title TEXT NOT NULL,
                created_at REAL NOT NULL,
                status TEXT NOT NULL
            );
            """
        )
        retryBtn.performClick(nil)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isLoadErrorVisibleForTesting == false)
        #expect(emptyOverlay.isHidden == false)
    }

    @MainActor
    @Test("Timeline tables use GotooAccessibleTableView and GotooAccessibleTableRowView with keyboard focus rings")
    func timelineTablesKeyboardFocusRingsAndSelectionBackground() throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let dir = try makeTempDir("gotoo-timeline-focus")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let src = dir.appendingPathComponent("a.txt")
        let dst = dir.appendingPathComponent("b.txt")
        _ = try journal.recordTransaction(
            origin: "AI",
            title: "Focus Ring Batch",
            ops: [TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: src.path, dstPath: dst.path)]
        )

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        let win = TimelineKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 260),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)
        win.contentView = ctrl.rootView
        defer { win.orderOut(nil) }
        ctrl.rootView.layoutSubtreeIfNeeded()

        let txTable = ctrl.txTableForTesting
        let opsTable = ctrl.opsTableForTesting
        #expect(txTable.numberOfRows == 1)
        #expect(opsTable.numberOfRows == 1)

        let tabEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "\t",
                charactersIgnoringModifiers: "\t",
                isARepeat: false,
                keyCode: 48
            )
        )

        // txTable draws both selection background and keyboard focus ring
        txTable.deselectAll(nil)
        GotooKeyboardNavigation.currentEventOverrideForTesting = tabEvent
        #expect(win.makeFirstResponder(txTable))
        #expect(txTable.selectedRow == 0)
        #expect(txTable.showsKeyboardFocusRing)
        #expect(txTable.isKeyboardFocused)
        let txRow = try #require(txTable.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)
        #expect(txRow.drawsSelectionBackground == true)
        #expect(txRow.focusRingInset == NSSize(width: 4, height: 2))
        #expect(txRow.shouldDrawKeyboardFocusRing == true)

        // Ensure opsTable reflects txTable selection before focusing it
        ctrl.rootView.layoutSubtreeIfNeeded()
        #expect(opsTable.numberOfRows == 1)

        // opsTable omits selection background pill while drawing keyboard focus ring on keyboard navigation
        opsTable.deselectAll(nil)
        GotooKeyboardNavigation.currentEventOverrideForTesting = tabEvent
        #expect(win.makeFirstResponder(opsTable))
        #expect(opsTable.selectedRow == 0)
        #expect(opsTable.showsKeyboardFocusRing)
        #expect(opsTable.isKeyboardFocused)
        let opsRow = try #require(opsTable.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)
        #expect(opsRow.drawsSelectionBackground == false)
        #expect(opsRow.focusRingInset == NSSize(width: 4, height: 2))
        #expect(opsRow.shouldDrawKeyboardFocusRing == true)

        // Mouse focus clears keyboard focus ring
        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(win.makeFirstResponder(nil))
        #expect(win.makeFirstResponder(opsTable))
        #expect(opsTable.showsKeyboardFocusRing == false)
        #expect(opsTable.isKeyboardFocused == false)
        #expect(opsRow.shouldDrawKeyboardFocusRing == false)

        // Keyboard navigation while first responder restores focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        let downArrowEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 125
            )
        )
        opsTable.keyDown(with: downArrowEvent)
        #expect(opsTable.showsKeyboardFocusRing == true)
        #expect(opsTable.isKeyboardFocused == true)
        #expect(opsRow.shouldDrawKeyboardFocusRing == true)

        // Resigning first responder clears keyboard focus ring
        #expect(win.makeFirstResponder(nil))
        #expect(opsTable.showsKeyboardFocusRing == false)
        #expect(opsTable.isKeyboardFocused == false)
        #expect(opsRow.shouldDrawKeyboardFocusRing == false)
    }

    @MainActor
    @Test("Timeline scales fonts, headers, table rows, and error banner cleanly at 200% text scale without clipping")
    func timelineScalesTo200PercentWithoutClipping() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir("gotoo-timeline-scale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let src = dir.appendingPathComponent("document-a.pdf")
        let dst = dir.appendingPathComponent("document-b.pdf")
        _ = try journal.recordTransaction(
            origin: "AI",
            title: "A Very Long Batch Title That Should Truncate Cleanly Beside Dates At Two Hundred Percent Scale",
            ops: [TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: src.path, dstPath: dst.path)]
        )

        DesignTokens.configureTextScale(1.0)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 320)
        ctrl.embeddedHeaderAccessoryView.frame = NSRect(x: 0, y: 0, width: 520, height: 48)
        ctrl.applyRollbackFailureForTesting("Error line 1\nError line 2\nError line 3")
        ctrl.rootView.updateConstraintsForSubtreeIfNeeded()
        ctrl.rootView.layoutSubtreeIfNeeded()
        ctrl.embeddedHeaderAccessoryView.updateConstraintsForSubtreeIfNeeded()
        ctrl.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()

        #expect(ctrl.inlineStatusLabelForTesting.isHidden == false)
        #expect(!ctrl.inlineStatusTextForTesting.isEmpty)
        #expect(ctrl.txTableForTesting.selectedRow == 0)
        #expect(ctrl.opsTableForTesting.numberOfRows == 1)
        ctrl.opsTableForTesting.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(ctrl.opsTableForTesting.selectedRow == 0)

        let baseOpsHeaderTitlePt = ctrl.opsHeaderTitleForTesting.font?.pointSize ?? 0
        let baseSummaryPt = ctrl.summaryCountLabelForTesting.font?.pointSize ?? 0
        let baseInlineStatusPt = ctrl.inlineStatusLabelForTesting.font?.pointSize ?? 0
        let baseRollbackBtnPt = ctrl.rollbackButtonForTesting.font?.pointSize ?? 0
        let baseTxCellPt = try #require(ctrl.txRowTitleFontSizeForTesting(at: 0))
        let baseOpCellPt = try #require(ctrl.opRowTitleFontSizeForTesting(at: 0))
        let baseBannerScrollH = ctrl.rollbackErrorBannerScrollHeightForTesting

        DesignTokens.configureTextScale(2.0)
        ctrl.applyTextScale()
        ctrl.rootView.updateConstraintsForSubtreeIfNeeded()
        ctrl.rootView.layoutSubtreeIfNeeded()
        ctrl.embeddedHeaderAccessoryView.updateConstraintsForSubtreeIfNeeded()
        ctrl.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()

        // Preserves table selections and populated operations across text scale reload
        #expect(ctrl.txTableForTesting.selectedRow == 0)
        #expect(ctrl.opsTableForTesting.numberOfRows == 1)
        #expect(ctrl.opsTableForTesting.selectedRow == 0)

        // Fonts refresh in both timelineRoot and embeddedHeaderAccessoryView (including cells)
        #expect((ctrl.opsHeaderTitleForTesting.font?.pointSize ?? 0) > baseOpsHeaderTitlePt)
        #expect((ctrl.summaryCountLabelForTesting.font?.pointSize ?? 0) > baseSummaryPt)
        #expect((ctrl.inlineStatusLabelForTesting.font?.pointSize ?? 0) > baseInlineStatusPt)
        #expect((ctrl.rollbackButtonForTesting.font?.pointSize ?? 0) > baseRollbackBtnPt)
        #expect((ctrl.txRowTitleFontSizeForTesting(at: 0) ?? 0) > baseTxCellPt)
        #expect((ctrl.opRowTitleFontSizeForTesting(at: 0) ?? 0) > baseOpCellPt)

        // Row heights and error banner scroll height scale cleanly
        #expect(ctrl.txTableForTesting.rowHeight == DesignTokens.scaledRowHeight(38))
        #expect(ctrl.opsTableForTesting.rowHeight == DesignTokens.scaledRowHeight(38))
        #expect(ctrl.rollbackErrorBannerScrollHeightForTesting > baseBannerScrollH)

        // Header controls grow beyond fixed 16pt/22pt/24pt bounds without clipping
        let opsPane = try #require(ctrl.opsHeaderTitleForTesting.superview)
        #expect(opsPane.isFlipped == false)
        let opsTitleFrame = ctrl.opsHeaderTitleForTesting.frame
        let opsMetaFrame = ctrl.opsHeaderMetaForTesting.frame
        let opsDividerFrame = ctrl.opsHeaderDividerForTesting.frame
        #expect(opsTitleFrame.height >= ceil(ctrl.opsHeaderTitleForTesting.intrinsicContentSize.height) - 1)
        #expect(opsDividerFrame.maxY <= opsTitleFrame.minY + 0.5)
        #expect(opsDividerFrame.maxY <= opsMetaFrame.minY + 0.5)

        #expect(ctrl.inlineStatusLabelForTesting.isHidden == false)
        #expect(ctrl.summaryCountLabelForTesting.frame.height >= ceil(ctrl.summaryCountLabelForTesting.intrinsicContentSize.height) - 1)
        #expect(ctrl.inlineStatusLabelForTesting.frame.height >= ceil(ctrl.inlineStatusLabelForTesting.intrinsicContentSize.height) - 1)
        #expect(ctrl.rollbackButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
        #expect(ctrl.rollbackButtonForTesting.frame.height >= ceil(ctrl.rollbackButtonForTesting.intrinsicContentSize.height) - 1)
    }

    @MainActor
    @Test("TimelineOpCell rolled-back path meets WCAG 4.5:1 contrast across all five themes in light and dark modes")
    func rolledBackPathMeetsContrastAcrossAllThemes() throws {
        let state = AppState.shared
        let origPreset = state.settings.themePreset
        let origAppearance = state.settings.appearanceMode
        defer {
            state.applyTheme(preset: origPreset, appearance: origAppearance)
        }

        let dir = try makeTempDir("gotoo-timeline-contrast")
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("alpha.txt")
        let dst = dir.appendingPathComponent("alpha_moved.txt")
        try Data("alpha".utf8).write(to: dst)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let tx = try journal.recordTransaction(
            origin: "AI",
            title: "Contrast batch",
            ops: [TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: src.path, dstPath: dst.path)]
        )
        if case .failure(let err) = journal.rollback(transactionID: tx.id) {
            Issue.record("Expected rollback success, got: \(err.message)")
        }

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)

        let expectedBadge = GotooL10n.text("timeline.op.rolledBack", defaultValue: "Rolled Back")
        for preset in ThemePreset.allCases {
            for mode: AppearanceMode in [.light, .dark] {
                state.applyTheme(preset: preset, appearance: mode)
                ctrl.applyTheme()
                ctrl.rootView.layoutSubtreeIfNeeded()

                let theme = state.resolvedTheme
                #expect(ctrl.txTableForTesting.selectedRow == 0)
                #expect(ctrl.opsTableForTesting.numberOfRows == 1)
                let rowState = try #require(ctrl.opRowStateForTesting(at: 0))
                #expect(rowState.badgeHidden == false)
                #expect(rowState.badgeText == expectedBadge)

                let pathColor = try #require(ctrl.opRowPathColorForTesting(at: 0))
                let ratio = pathColor.wcagContrastRatio(over: theme.surfaceBackground)
                #expect(
                    ratio >= 4.5,
                    "Expected rolled-back path contrast >= 4.5 for \(preset.rawValue)/\(mode.rawValue), got \(ratio)"
                )
            }
        }
    }

    @MainActor
    @Test("Rollback requires destructive confirmation showing batch title and operation count (including partial remaining count)")
    func rollbackConfirmationCancelConfirmAndPartialCount() async throws {
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir("gotoo-timeline-confirm")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcA = dir.appendingPathComponent("a.txt")
        let dstA = dir.appendingPathComponent("a_moved.txt")
        let srcB = dir.appendingPathComponent("b.txt")
        let dstB = dir.appendingPathComponent("b_moved.txt")
        try Data("a".utf8).write(to: dstA)
        try Data("b".utf8).write(to: dstB)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let batch = try journal.recordTransaction(
            origin: "AI",
            title: "Organize Invoices",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: srcA.path, dstPath: dstA.path),
                TransactionOpRecord(txID: UUID(), seq: 1, kind: .move, srcPath: srcB.path, dstPath: dstB.path),
            ]
        )

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        var confirmCalls = 0
        var capturedTitle = ""
        var capturedMessage = ""
        var capturedStyle: NSAlert.Style?
        var capturedDestructive: Bool?
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            confirmCalls += 1
            capturedTitle = title
            capturedMessage = message
            capturedStyle = style
            capturedDestructive = isDestructive
            return false
        }

        // 1. Canceling leaves files and journal state untouched
        await ctrl.triggerRollbackForTesting()
        #expect(confirmCalls == 1)
        #expect(capturedStyle == .warning)
        #expect(capturedDestructive == true)
        #expect(capturedTitle.contains("Organize Invoices"))
        #expect(capturedMessage.contains("Organize Invoices"))
        #expect(capturedMessage.contains("2"))
        #expect(FileManager.default.fileExists(atPath: dstA.path))
        #expect(FileManager.default.fileExists(atPath: dstB.path))
        #expect(!FileManager.default.fileExists(atPath: srcA.path))
        #expect(try journal.listTransactions(limit: 5).first(where: { $0.id == batch.id })?.status == .committed)

        // 2. Confirming executes rollback and restores files
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCalls += 1
            return true
        }
        await ctrl.triggerRollbackForTesting()
        for _ in 0..<80 {
            if !ctrl.isRollingBackForTesting { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(confirmCalls == 2)
        #expect(!ctrl.isRollingBackForTesting)
        #expect(FileManager.default.fileExists(atPath: srcA.path))
        #expect(FileManager.default.fileExists(atPath: srcB.path))
        #expect(!FileManager.default.fileExists(atPath: dstA.path))
        #expect(try journal.listTransactions(limit: 5).first(where: { $0.id == batch.id })?.status == .rolledBack)

        // 3. Partial batch confirmation shows remaining unrolled-back operation count
        let pSrc1 = dir.appendingPathComponent("p1.txt")
        let pDst1 = dir.appendingPathComponent("p1_moved.txt")
        let pSrc2 = dir.appendingPathComponent("p2.txt")
        let pDst2 = dir.appendingPathComponent("p2_moved.txt")
        let pSrc3 = dir.appendingPathComponent("p3.txt")
        let pDst3 = dir.appendingPathComponent("p3_moved.txt")
        try Data("p1".utf8).write(to: pDst1)
        // pDst2 and pDst3 intentionally missing so 1 op rolls back and 2 remain pending
        let partialTx = try journal.recordTransaction(
            origin: "AI",
            title: "Partial Cleanup",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: pSrc1.path, dstPath: pDst1.path),
                TransactionOpRecord(txID: UUID(), seq: 1, kind: .move, srcPath: pSrc2.path, dstPath: pDst2.path),
                TransactionOpRecord(txID: UUID(), seq: 2, kind: .move, srcPath: pSrc3.path, dstPath: pDst3.path),
            ]
        )
        _ = journal.rollback(transactionID: partialTx.id)
        ctrl.reload()
        ctrl.rootView.layoutSubtreeIfNeeded()

        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            confirmCalls += 1
            capturedTitle = title
            capturedMessage = message
            capturedStyle = style
            capturedDestructive = isDestructive
            return false
        }
        await ctrl.triggerRollbackForTesting()
        #expect(confirmCalls == 3)
        #expect(capturedStyle == .warning)
        #expect(capturedDestructive == true)
        #expect(capturedTitle.contains("Partial Cleanup"))
        #expect(capturedMessage.contains("2"))
        #expect(!capturedMessage.contains("3"))
    }

    @MainActor
    @Test("Switching txTable rows during an in-flight rollback updates detail view while keeping rollback and refresh buttons disabled")
    func switchingRowsDuringInFlightRollbackLocksControlsUntilCompletion() async throws {
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir("gotoo-timeline-inflight")
        defer { try? FileManager.default.removeItem(at: dir) }

        let src1 = dir.appendingPathComponent("first.txt")
        let dst1 = dir.appendingPathComponent("first_moved.txt")
        let src2 = dir.appendingPathComponent("second.txt")
        let dst2 = dir.appendingPathComponent("second_moved.txt")
        try Data("1".utf8).write(to: dst1)
        try Data("2".utf8).write(to: dst2)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let firstBatch = try journal.recordTransaction(
            origin: "AI",
            title: "First Batch",
            ops: [TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: src1.path, dstPath: dst1.path)]
        )
        try await Task.sleep(for: .milliseconds(20))
        let secondBatch = try journal.recordTransaction(
            origin: "AI",
            title: "Second Batch",
            ops: [TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: src2.path, dstPath: dst2.path)]
        )

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.txTableForTesting.numberOfRows == 2)
        #expect(ctrl.txTableForTesting.selectedRow == 0)
        #expect(ctrl.opsHeaderTitleForTesting.stringValue == secondBatch.title)
        #expect(ctrl.rollbackButtonForTesting.isEnabled == true)
        #expect(ctrl.refreshButtonForTesting.isEnabled == true)

        let releaseRollback = DispatchSemaphore(value: 0)
        defer { releaseRollback.signal() }
        ctrl.rollbackExecutorForTesting = { id in
            releaseRollback.wait()
            return journal.rollback(transactionID: id)
        }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        // Start confirmed rollback on row 0 (Second Batch)
        await ctrl.triggerRollbackForTesting()
        #expect(ctrl.isRollingBackForTesting == true)
        #expect(ctrl.rollbackButtonForTesting.isEnabled == false)
        #expect(ctrl.refreshButtonForTesting.isEnabled == false)

        // Select row 1 (First Batch) while rollback is still in progress
        ctrl.txTableForTesting.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(ctrl.opsHeaderTitleForTesting.stringValue == firstBatch.title)
        #expect(ctrl.rollbackButtonForTesting.isEnabled == false)
        #expect(ctrl.refreshButtonForTesting.isEnabled == false)

        // Allow rollback to complete and verify controls restore cleanly
        releaseRollback.signal()
        for _ in 0..<80 {
            if !ctrl.isRollingBackForTesting { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(ctrl.isRollingBackForTesting == false)
        #expect(ctrl.refreshButtonForTesting.isEnabled == true)
        #expect(FileManager.default.fileExists(atPath: src2.path))
        #expect(!FileManager.default.fileExists(atPath: dst2.path))

        // Selecting the still-committed First Batch now re-enables rollbackBtn
        ctrl.txTableForTesting.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(ctrl.opsHeaderTitleForTesting.stringValue == firstBatch.title)
        #expect(ctrl.rollbackButtonForTesting.isEnabled == true)
    }
}
