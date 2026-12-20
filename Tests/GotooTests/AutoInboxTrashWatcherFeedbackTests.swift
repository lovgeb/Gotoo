import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("AutoInboxTrashWatcherFeedbackTests")
struct AutoInboxTrashWatcherFeedbackTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-autoinbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("Installer preset shows Trash AST preview and autoWithJournal confirmation gates saving")
    func installerPresetAndAutoConfirmation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-ui.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)

        ctrl.triggerInstallerPresetForTesting()
        #expect(ctrl.astPreviewTextForTesting.contains("→ 废纸篓"))

        var rulesChangedCalls = 0
        ctrl.onRulesChanged = { rulesChangedCalls += 1 }

        // Canceling autoWithJournal confirmation must not save the rule
        var confirmCalls = 0
        ctrl.confirmAutoExecution = { _ in
            confirmCalls += 1
            return false
        }
        ctrl.setPromptAndModeForTesting(
            prompt: "监控 \(dir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓",
            mode: .autoWithJournal
        )
        ctrl.triggerAddRuleForTesting()
        #expect(confirmCalls == 1)
        #expect(try engine.listRules().isEmpty)
        #expect(rulesChangedCalls == 0)

        // Confirming autoWithJournal saves the rule and invokes onRulesChanged
        ctrl.confirmAutoExecution = { _ in
            confirmCalls += 1
            return true
        }
        ctrl.triggerAddRuleForTesting()
        #expect(confirmCalls == 2)
        let saved = try engine.listRules()
        #expect(saved.count == 1)
        #expect(saved.first?.ast.actionKind == .moveToTrash)
        #expect(saved.first?.executionMode == .autoWithJournal)
        #expect(rulesChangedCalls == 1)

        // Toggling the rule off invokes onRulesChanged immediately
        ctrl.triggerToggleRuleForTesting(row: 0, isOn: false)
        #expect(rulesChangedCalls == 2)
        #expect(try engine.listRules().first?.isEnabled == false)
    }

    @MainActor
    @Test("Adding and toggling rules refreshes AIWorkspaceCoordinator inbox watchers immediately")
    func watcherRefreshesOnAddAndToggle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("WatchMe", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("coord-watch.sqlite"))
        let engine = try #require(coordinator.inboxEngine)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        ctrl.onRulesChanged = {
            coordinator.refreshAutoInboxWatchers(settings: AISettings())
        }

        #expect(coordinator.activeInboxWatcherCount == 0)

        ctrl.setPromptAndModeForTesting(
            prompt: "监控 \(watchDir.path) 中超过 30 天的 dmg 安装包移入废纸篓",
            mode: .reviewFirst
        )
        ctrl.triggerAddRuleForTesting()
        #expect(coordinator.activeInboxWatcherCount == 1)

        ctrl.triggerToggleRuleForTesting(row: 0, isOn: false)
        #expect(coordinator.activeInboxWatcherCount == 0)

        ctrl.triggerToggleRuleForTesting(row: 0, isOn: true)
        #expect(coordinator.activeInboxWatcherCount == 1)
    }

    @MainActor
    @Test("Manual scanAllNow executes Trash rule with rollback support and keeps inline/standalone status summaries")
    func manualScanShowsSummaryAndTrashIsReversible() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let oldDMG = watchDir.appendingPathComponent("OldInstaller-\(UUID().uuidString).dmg")
        try Data("dmg-bytes".utf8).write(to: oldDMG)
        let oldDate = Date().addingTimeInterval(-40 * 86400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldDMG.path)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("scan.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let journal = TransactionJournal(database: db)

        let rule = WatchRuleCompiler.compile(
            prompt: "监控 \(watchDir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓",
            executionMode: .autoWithJournal
        )
        try engine.saveRule(rule)

        let embeddedCtrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        embeddedCtrl.journal = journal

        var completedSummary: AIWorkspaceCoordinator.AutoExecutionSummary?
        embeddedCtrl.onAutoExecutionCompleted = { summary in
            completedSummary = summary
        }

        embeddedCtrl.triggerScanAllNowForTesting()

        for _ in 0..<50 {
            if completedSummary != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let summary = try #require(completedSummary)
        #expect(summary.succeededCount == 1)
        #expect(summary.errors.isEmpty)
        #expect(embeddedCtrl.inlineStatusHiddenForTesting == false)
        let expectedEmbeddedSummary = String(
            format: GotooL10n.text("autoInbox.scanSummary", defaultValue: "Scan complete: %d pending · %d auto-run · %d skipped · %d failed"),
            0, 1, 0, 0
        )
        #expect(embeddedCtrl.inlineStatusTextForTesting == expectedEmbeddedSummary)
        #expect(!FileManager.default.fileExists(atPath: oldDMG.path))

        // Verify TransactionJournal rollback restores the trashed file
        let txs = try journal.listTransactions(limit: 5)
        let tx = try #require(txs.first)
        if case .failure(let err) = journal.rollback(transactionID: tx.id) {
            Issue.record("Expected rollback to succeed, got \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: oldDMG.path))

        // Standalone mode also displays non-empty summary in statusLabel
        let standaloneCtrl = AutoInboxRulesWindowController(engine: engine, embedded: false)
        standaloneCtrl.journal = journal
        var standaloneDone = false
        standaloneCtrl.onPendingChanged = { standaloneDone = true }
        standaloneCtrl.triggerScanAllNowForTesting()

        for _ in 0..<50 {
            if standaloneDone { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let expectedStandaloneSummary = String(
            format: GotooL10n.text("autoInbox.scanSummary", defaultValue: "Scan complete: %d pending · %d auto-run · %d skipped · %d failed"),
            0, 1, 0, 0
        )
        #expect(standaloneCtrl.standaloneStatusTextForTesting == expectedStandaloneSummary)

        if let secondTx = try journal.listTransactions(limit: 1).first {
            _ = journal.rollback(transactionID: secondTx.id)
        }
    }

    @MainActor
    @Test("AIWorkspaceCoordinator.evaluateEnabledRules aggregates ExecutionReport and notifies onAutoExecutionCompleted")
    func coordinatorBackgroundAutoExecutionNotifiesSummary() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("InboxWatch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let oldPKG = watchDir.appendingPathComponent("OldPackage-\(UUID().uuidString).pkg")
        try Data("pkg-bytes".utf8).write(to: oldPKG)
        let oldDate = Date().addingTimeInterval(-35 * 86400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldPKG.path)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("coord-exec.sqlite"))
        let engine = try #require(coordinator.inboxEngine)
        let journal = try #require(coordinator.journal)

        let rule = WatchRuleCompiler.compile(
            prompt: "监控 \(watchDir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓",
            executionMode: .autoWithJournal
        )
        try engine.saveRule(rule)

        var receivedSummary: AIWorkspaceCoordinator.AutoExecutionSummary?
        coordinator.onAutoExecutionCompleted = { summary in
            receivedSummary = summary
        }

        coordinator.evaluateEnabledRules(settings: AISettings())

        for _ in 0..<50 {
            if receivedSummary != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let summary = try #require(receivedSummary)
        #expect(summary.succeededCount == 1)
        #expect(summary.skippedCount == 0)
        #expect(summary.errors.isEmpty)
        #expect(summary.pendingCount == 0)
        #expect(!FileManager.default.fileExists(atPath: oldPKG.path))

        // Clean up trashed test file by rolling back
        if let tx = try journal.listTransactions(limit: 1).first {
            _ = journal.rollback(transactionID: tx.id)
        }
    }

    @MainActor
    @Test("Editing and switching rule execution mode keeps execModePop synced by typed case and localized title")
    func editingAndSwitchingRuleSyncsExecModePopByCase() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("edit-mode-pop.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        ctrl.confirmAutoExecution = { _ in true }

        ctrl.setPromptAndModeForTesting(
            prompt: "监控 \(dir.path) 中超过 30 天的 dmg 安装包移入废纸篓",
            mode: .autoWithJournal
        )
        #expect(ctrl.selectedExecutionModeForTesting == .autoWithJournal)
        #expect(ctrl.selectedExecutionModeTitleForTesting == RuleExecutionMode.autoWithJournal.localizedTitle)
        #expect(ctrl.selectedExecutionModeTitleForTesting != RuleExecutionMode.autoWithJournal.rawValue)

        ctrl.triggerAddRuleForTesting()
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)

        // Reset popup to .reviewFirst, then begin editing the .autoWithJournal rule
        ctrl.setPromptAndModeForTesting(prompt: "", mode: .reviewFirst)
        #expect(ctrl.selectedExecutionModeForTesting == .reviewFirst)

        ctrl.editRuleRowForTesting(0)
        #expect(ctrl.selectedExecutionModeForTesting == .autoWithJournal)
        #expect(ctrl.selectedExecutionModeTitleForTesting == RuleExecutionMode.autoWithJournal.localizedTitle)

        // Saving the edit without manually changing execModePop preserves .autoWithJournal
        ctrl.promptTextForTesting = "监控 \(dir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓"
        ctrl.submitPromptForTesting()
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)

        // Switching the rule's mode while editing keeps execModePop synchronized
        ctrl.editRuleRowForTesting(0)
        #expect(ctrl.selectedExecutionModeForTesting == .autoWithJournal)

        ctrl.switchRuleModeRowForTesting(0)
        #expect(try engine.listRules().first?.executionMode == .reviewFirst)
        #expect(ctrl.selectedExecutionModeForTesting == .reviewFirst)
        #expect(ctrl.selectedExecutionModeTitleForTesting == RuleExecutionMode.reviewFirst.localizedTitle)

        ctrl.switchRuleModeRowForTesting(0)
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)
        #expect(ctrl.selectedExecutionModeForTesting == .autoWithJournal)
        #expect(ctrl.selectedExecutionModeTitleForTesting == RuleExecutionMode.autoWithJournal.localizedTitle)
    }
}
