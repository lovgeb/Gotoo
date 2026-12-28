import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("AutoInboxHardeningTests", .serialized)
struct AutoInboxHardeningTests {

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message: message, priority: priority))
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-autoinbox-harden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func collectUserFacingStrings(in root: NSView) -> [String] {
        var strings: [String] = []
        if let field = root as? NSTextField {
            strings.append(field.stringValue)
            if let placeholder = field.placeholderString {
                strings.append(placeholder)
            }
        }
        if let button = root as? NSButton {
            strings.append(button.title)
        }
        if let tip = root.toolTip {
            strings.append(tip)
        }
        for subview in root.subviews {
            strings.append(contentsOf: collectUserFacingStrings(in: subview))
        }
        return strings.filter { !$0.isEmpty }
    }

    @MainActor
    @Test("Failing saveRule preserves draft text, editing state, mode, skips onRulesChanged, and announces error at high priority")
    func saveRuleFailurePreservesDraftAndAnnouncesHighPriority() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("save-fail.sqlite"))
        let engine = AutoInboxEngine(database: db)

        let existingPrompt = "把 \(dir.path) 中的 PDF 发票按年份归档到 \(dir.path)/Finance/{YYYY}"
        let existingRule = WatchRuleCompiler.compile(prompt: existingPrompt, executionMode: .reviewFirst)
        try engine.saveRule(existingRule)

        let poster = MockAnnouncementPoster()
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        ctrl.announcementService = AccessibilityAnnouncementService(poster: poster)

        var rulesChangedCalls = 0
        ctrl.onRulesChanged = { rulesChangedCalls += 1 }

        // Begin editing the existing rule, then block inserts/replaces on watch_rules
        ctrl.editRuleRowForTesting(0)
        #expect(ctrl.isEditingRuleForTesting == true)

        let editedPrompt = "把 \(dir.path) 中的 PDF 合同按年份归档到 \(dir.path)/Contracts/{YYYY}"
        ctrl.setPromptAndModeForTesting(prompt: editedPrompt, mode: .reviewFirst)
        _ = try db.execute(
            """
            CREATE TRIGGER block_watch_rules_insert
            BEFORE INSERT ON watch_rules
            BEGIN
                SELECT RAISE(ABORT, 'disk full');
            END;
            """
        )

        ctrl.triggerAddRuleForTesting()

        #expect(ctrl.promptTextForTesting == editedPrompt)
        #expect(ctrl.isEditingRuleForTesting == true)
        #expect(ctrl.selectedExecutionModeForTesting == .reviewFirst)
        #expect(rulesChangedCalls == 0)
        let saveErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.saveRuleFailed", defaultValue: "Failed to save rule: %@"),
            ""
        )
        #expect(ctrl.astPreviewTextForTesting.contains(saveErrorPrefix))
        let lastAnnouncement = try #require(poster.posted.last)
        #expect(lastAnnouncement.priority == .high)
        #expect(lastAnnouncement.message.contains(saveErrorPrefix))
    }

    @MainActor
    @Test("Failing reload, toggle, mode switch, delete, and dismiss calls surface inline errors instead of failing silently")
    func failingRuleAndPendingOperationsShowInlineErrors() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Watch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let pdfFile = watchDir.appendingPathComponent("invoice.pdf")
        try Data("pdf".utf8).write(to: pdfFile)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("ops-fail.sqlite"))
        let engine = AutoInboxEngine(database: db)

        let rule = WatchRuleCompiler.compile(
            prompt: "把 \(watchDir.path) 中的 PDF 发票按年份归档到 \(dir.path)/Archive/{YYYY}",
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)
        _ = await engine.evaluateRule(rule)

        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        var rulesChangedCalls = 0
        var pendingChangedCalls = 0
        ctrl.onRulesChanged = { rulesChangedCalls += 1 }
        ctrl.onPendingChanged = { pendingChangedCalls += 1 }

        // 1. Failing toggleRule
        _ = try db.execute(
            """
            CREATE TRIGGER block_watch_rules_update
            BEFORE UPDATE ON watch_rules
            BEGIN
                SELECT RAISE(ABORT, 'update blocked');
            END;
            """
        )
        ctrl.toggleRuleRowForTesting(0, enabled: false)
        #expect(rulesChangedCalls == 0)
        #expect(try engine.listRules().first?.isEnabled == true)
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let toggleErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.toggleRuleFailed", defaultValue: "Failed to update rule status: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(toggleErrorPrefix))
        _ = try db.execute("DROP TRIGGER block_watch_rules_update;")

        // 2. Failing mode switch (autoWithJournal -> reviewFirst)
        var autoRule = rule
        autoRule.executionMode = .autoWithJournal
        try engine.saveRule(autoRule)
        ctrl.reloadData()
        _ = try db.execute(
            """
            CREATE TRIGGER block_watch_rules_mode_insert
            BEFORE INSERT ON watch_rules
            BEGIN
                SELECT RAISE(ABORT, 'mode switch blocked');
            END;
            """
        )
        ctrl.switchRuleModeRowForTesting(0)
        #expect(rulesChangedCalls == 0)
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let switchErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.switchModeFailed", defaultValue: "Failed to switch execution mode: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(switchErrorPrefix))
        _ = try db.execute("DROP TRIGGER block_watch_rules_mode_insert;")

        // 3. Failing deleteRule preserves editing state and rule row
        ctrl.editRuleRowForTesting(0)
        #expect(ctrl.isEditingRuleForTesting == true)
        _ = try db.execute(
            """
            CREATE TRIGGER block_watch_rules_delete
            BEFORE DELETE ON watch_rules
            BEGIN
                SELECT RAISE(ABORT, 'delete blocked');
            END;
            """
        )
        ctrl.deleteRuleRowForTesting(0)
        #expect(rulesChangedCalls == 0)
        #expect(pendingChangedCalls == 0)
        #expect(ctrl.isEditingRuleForTesting == true)
        #expect(try engine.listRules().count == 1)
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let deleteErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.deleteRuleFailed", defaultValue: "Failed to delete rule: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(deleteErrorPrefix))
        _ = try db.execute("DROP TRIGGER block_watch_rules_delete;")

        // 4. Failing dismissPendingItem and dismissAllPending
        _ = try db.execute(
            """
            CREATE TRIGGER block_pending_delete
            BEFORE DELETE ON pending_inbox_items
            BEGIN
                SELECT RAISE(ABORT, 'dismiss blocked');
            END;
            """
        )
        ctrl.skipPendingRowForTesting(0)
        #expect(pendingChangedCalls == 0)
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let skipErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.skipPendingFailed", defaultValue: "Failed to skip pending item: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(skipErrorPrefix))

        ctrl.clearAllPendingForTesting()
        #expect(pendingChangedCalls == 0)
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let clearErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.clearPendingFailed", defaultValue: "Failed to clear pending items: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(clearErrorPrefix))
        _ = try db.execute("DROP TRIGGER block_pending_delete;")

        // 5. Failing reloadData
        _ = try db.execute("DROP TABLE watch_rules;")
        ctrl.reloadData()
        #expect(ctrl.inlineStatusHiddenForTesting == false)
        let loadErrorPrefix = String(
            format: GotooL10n.text("autoInbox.error.loadFailed", defaultValue: "Failed to load inbox data: %@"),
            ""
        )
        #expect(ctrl.inlineStatusTextForTesting.contains(loadErrorPrefix))
    }

    @MainActor
    @Test("Switching a non-trash rule to autoWithJournal confirms via sheet when confirmAutoExecution is nil")
    func nonTrashInlineModeSwitchRequiresConfirmationWhenHookIsNil() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("confirm-non-trash.sqlite"))
        let engine = AutoInboxEngine(database: db)

        let rule = WatchRuleCompiler.compile(
            prompt: "把 \(dir.path) 中的 PDF 发票按年份归档到 \(dir.path)/Finance/{YYYY}",
            executionMode: .reviewFirst
        )
        #expect(rule.ast.actionKind != .moveToTrash)
        try engine.saveRule(rule)

        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        #expect(ctrl.confirmAutoExecution == nil)
        #expect(ctrl.confirmAutoTrashMode == nil)

        var rulesChangedCalls = 0
        ctrl.onRulesChanged = { rulesChangedCalls += 1 }

        let previousConfirmHandler = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = previousConfirmHandler }

        var capturedTitles: [String] = []
        var capturedMessages: [String] = []
        var capturedConfirmButtons: [String] = []
        var shouldConfirm = false

        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, confirmTitle, _, _, _ in
            capturedTitles.append(title)
            capturedMessages.append(message)
            capturedConfirmButtons.append(confirmTitle)
            return shouldConfirm
        }

        // Canceling keeps rule in .reviewFirst
        ctrl.switchRuleModeRowForTesting(0)
        for _ in 0..<20 {
            if !capturedTitles.isEmpty { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedTitles.count == 1)
        #expect(
            capturedConfirmButtons.first
                == GotooL10n.text("autoInbox.confirmAutoTrash.confirm", defaultValue: "Enable Auto-Execute")
        )
        let firstMessage = try #require(capturedMessages.first)
        #expect(!firstMessage.contains("Ghost-Diff"))
        #expect(!firstMessage.contains("Diff"))
        #expect(try engine.listRules().first?.executionMode == .reviewFirst)
        #expect(rulesChangedCalls == 0)

        // Confirming switches rule to .autoWithJournal
        shouldConfirm = true
        ctrl.switchRuleModeRowForTesting(0)
        for _ in 0..<20 {
            if rulesChangedCalls == 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedTitles.count == 2)
        #expect(rulesChangedCalls == 1)
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)
    }

    @MainActor
    @Test("Scan errors expose details sheet listing every error and MainWindowController status includes first error reason")
    func scanErrorsExposeDetailsSheetAndMainWindowStatus() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("scan-errors.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)

        #expect(ctrl.scanErrorDetailsButtonHiddenForTesting == true)
        #expect(ctrl.lastScanErrorsForTesting.isEmpty)

        let errors = [
            "invoice-2025.pdf: 权限不足，无法移动到目标目录",
            "receipt-2025.pdf: 目标路径已存在同名文件",
        ]
        ctrl.applyScanErrorsForTesting(errors, pending: 1, succeeded: 2, skipped: 0)

        #expect(ctrl.lastScanErrorsForTesting == errors)
        #expect(ctrl.scanErrorDetailsButtonHiddenForTesting == false)
        let expectedSummary = String(
            format: GotooL10n.text(
                "autoInbox.scanSummary",
                defaultValue: "Scan complete: %d pending · %d auto-run · %d skipped · %d failed"
            ),
            1,
            2,
            0,
            2
        )
        #expect(ctrl.inlineStatusTextForTesting == expectedSummary)

        let previousInformHandler = WindowSheetCoordinator.informHandlerForTesting
        defer { WindowSheetCoordinator.informHandlerForTesting = previousInformHandler }

        var shownTitle: String?
        var shownMessage: String?
        WindowSheetCoordinator.informHandlerForTesting = { title, message, _ in
            shownTitle = title
            shownMessage = message
        }

        ctrl.triggerShowScanErrorDetailsForTesting()
        let title = try #require(shownTitle)
        let message = try #require(shownMessage)
        #expect(title.contains("2"))
        for err in errors {
            #expect(message.contains(err))
        }

        // MainWindowController status message formatting
        let multiSummary = AIWorkspaceCoordinator.AutoExecutionSummary(
            succeededCount: 2,
            skippedCount: 1,
            errors: errors,
            pendingCount: 0
        )
        let multiStatus = MainWindowController.formatAutoExecutionStatusMessage(multiSummary)
        #expect(multiStatus.contains(errors[0]))
        #expect(multiStatus.contains("另 1 项"))

        let singleSummary = AIWorkspaceCoordinator.AutoExecutionSummary(
            succeededCount: 0,
            skippedCount: 0,
            errors: [errors[0]],
            pendingCount: 0
        )
        let singleStatus = MainWindowController.formatAutoExecutionStatusMessage(singleSummary)
        #expect(singleStatus.contains(errors[0]))

        let cleanSummary = AIWorkspaceCoordinator.AutoExecutionSummary(
            succeededCount: 3,
            skippedCount: 0,
            errors: [],
            pendingCount: 0
        )
        let cleanStatus = MainWindowController.formatAutoExecutionStatusMessage(cleanSummary)
        #expect(cleanStatus == "自动收件箱已执行：成功 3 项 · 跳过 0 项 · 失败 0 项")
    }

    @MainActor
    @Test("AutoInboxRulesWindowController exposes no AST, compiler, or Diff jargon in user-facing copy")
    func autoInboxCopyContainsNoInternalJargon() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("jargon.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)

        ctrl.setPromptTextForTesting("把 \(dir.path) 中的 PDF 发票按年份归档到 \(dir.path)/Finance/{YYYY}")

        var texts = collectUserFacingStrings(in: ctrl.rootView)
        texts.append(contentsOf: collectUserFacingStrings(in: ctrl.embeddedHeaderAccessoryView))
        texts.append(ctrl.astPreviewTextForTesting)

        let forbidden = ["AST", "编译", "Diff", "Ghost-Diff"]
        for text in texts {
            for term in forbidden {
                let containsForbidden = text.contains(term)
                #expect(!containsForbidden, "Unexpected internal jargon '\(term)' in UI text: \(text)")
            }
        }
    }
}
