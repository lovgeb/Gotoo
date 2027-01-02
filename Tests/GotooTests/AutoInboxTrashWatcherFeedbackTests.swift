import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("AutoInboxTrashWatcherFeedbackTests", .serialized)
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
            try await Task.sleep(for: .milliseconds(50))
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
            try await Task.sleep(for: .milliseconds(50))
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
            try await Task.sleep(for: .milliseconds(50))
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

    @MainActor
    @Test("AIWorkspaceCoordinator scopes watcher callbacks to changed directories and coalesces concurrent folder events")
    func coordinatorScopesWatcherCallbacksAndCoalescesDirectoryUnion() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDirA = dir.appendingPathComponent("WatchA", isDirectory: true)
        let watchDirB = dir.appendingPathComponent("WatchB", isDirectory: true)
        let watchDirC = dir.appendingPathComponent("WatchC", isDirectory: true)
        let sortedDir = dir.appendingPathComponent("Sorted", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchDirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchDirC, withIntermediateDirectories: true)

        let fileA1 = watchDirA.appendingPathComponent("a1.pdf")
        let fileB1 = watchDirB.appendingPathComponent("b1.pdf")
        let fileC1 = watchDirC.appendingPathComponent("c1.pdf")
        try Data("a1".utf8).write(to: fileA1)
        try Data("b1".utf8).write(to: fileB1)
        try Data("c1".utf8).write(to: fileC1)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("coord-scoped-watchers.sqlite"))
        let engine = try #require(coordinator.inboxEngine)
        let settings = AISettings()

        let ruleA = WatchRule(
            name: "Rule A",
            naturalPrompt: "watch A",
            watchDirectory: watchDirA.path,
            ast: WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: sortedDir.path),
            executionMode: .reviewFirst
        )
        let ruleB = WatchRule(
            name: "Rule B",
            naturalPrompt: "watch B",
            watchDirectory: watchDirB.path,
            ast: WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: sortedDir.path),
            executionMode: .reviewFirst
        )
        let ruleC = WatchRule(
            name: "Rule C",
            naturalPrompt: "watch C",
            watchDirectory: watchDirC.path,
            ast: WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: sortedDir.path),
            executionMode: .reviewFirst
        )
        try engine.saveRule(ruleA)
        try engine.saveRule(ruleB)
        try engine.saveRule(ruleC)

        // 1. Newly created watcher callback evaluates only WatchA, leaving WatchB and WatchC untouched
        coordinator.refreshAutoInboxWatchers(settings: settings)
        coordinator.simulateInboxWatcherChangeForTesting(directory: watchDirA.path)
        for _ in 0..<60 {
            if !coordinator.hasActiveInboxEvaluationForTesting { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!coordinator.hasActiveInboxEvaluationForTesting)
        let pendingAfterNewWatcher = try engine.listPendingItems()
        #expect(pendingAfterNewWatcher.count == 1)
        #expect(pendingAfterNewWatcher.first?.ruleID == ruleA.id)

        // 2. Updated existing watcher callback still evaluates only WatchA
        coordinator.refreshAutoInboxWatchers(settings: settings)
        let fileA2 = watchDirA.appendingPathComponent("a2.pdf")
        try Data("a2".utf8).write(to: fileA2)
        coordinator.simulateInboxWatcherChangeForTesting(directory: watchDirA.path)
        for _ in 0..<60 {
            if !coordinator.hasActiveInboxEvaluationForTesting { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!coordinator.hasActiveInboxEvaluationForTesting)
        let pendingAfterUpdatedWatcher = try engine.listPendingItems()
        #expect(pendingAfterUpdatedWatcher.count == 2)
        let allInRuleA = pendingAfterUpdatedWatcher.allSatisfy { $0.ruleID == ruleA.id }
        #expect(allInRuleA)

        // 3. Multiple watcher events arriving during an active pass coalesce into [WatchA, WatchB] without scanning WatchC
        let fileA3 = watchDirA.appendingPathComponent("a3.pdf")
        try Data("a3".utf8).write(to: fileA3)
        coordinator.simulateInboxWatcherChangeForTesting(directory: watchDirA.path)
        coordinator.simulateInboxWatcherChangeForTesting(directory: watchDirB.path)
        coordinator.simulateInboxWatcherChangeForTesting(directory: watchDirA.path)
        for _ in 0..<80 {
            if !coordinator.hasActiveInboxEvaluationForTesting { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!coordinator.hasActiveInboxEvaluationForTesting)

        let pendingAfterCoalesced = try engine.listPendingItems()
        let pendingRuleIDs = Set(pendingAfterCoalesced.map(\.ruleID))
        #expect(pendingAfterCoalesced.count == 4)
        #expect(pendingRuleIDs == [ruleA.id, ruleB.id])
        #expect(!pendingRuleIDs.contains(ruleC.id))
    }

    @MainActor
    @Test("Deleting an Auto-Inbox rule requires destructive confirmation and rule row keeps 8pt gap between edit and delete")
    func deleteRuleConfirmationAndButtonGap() async throws {
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Invoices", isDirectory: true)
        let archiveDir = dir.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let pdfFile = watchDir.appendingPathComponent("receipt.pdf")
        try Data("pdf".utf8).write(to: pdfFile)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("delete-confirm.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let rule = WatchRule(
            name: "Archive Invoices",
            naturalPrompt: "Archive PDF invoices",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: archiveDir.path),
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)
        _ = await engine.evaluateRule(rule)
        #expect(engine.pendingCount() == 1)

        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
        ctrl.rootView.layoutSubtreeIfNeeded()
        ctrl.switchTab(1)
        ctrl.rootView.layoutSubtreeIfNeeded()

        // Verify 8pt horizontal gap between editBtn and deleteBtn in RuleRowCellView
        let cell = try #require(ctrl.rulesTableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true))
        cell.frame = NSRect(x: 0, y: 0, width: 520, height: 52)
        cell.layoutSubtreeIfNeeded()
        let editBtn = try #require(
            cell.subviews.first(where: { $0.identifier == NSUserInterfaceItemIdentifier("autoInbox.ruleCell.edit") })
        )
        let deleteBtn = try #require(
            cell.subviews.first(where: { $0.identifier == NSUserInterfaceItemIdentifier("autoInbox.ruleCell.delete") })
        )
        #expect(deleteBtn.frame.minX - editBtn.frame.maxX == 8)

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

        // Canceling preserves the rule and its pending suggestions
        await ctrl.triggerDeleteRuleRowForTesting(0)
        #expect(confirmCalls == 1)
        #expect(capturedStyle == .warning)
        #expect(capturedDestructive == true)
        #expect(capturedTitle.contains("Archive Invoices"))
        #expect(capturedMessage.contains("Archive Invoices"))
        #expect(try engine.listRules().count == 1)
        #expect(engine.pendingCount() == 1)

        // Confirming deletes the rule and its pending suggestions while preserving files on disk
        var rulesChangedCalls = 0
        var pendingChangedCalls = 0
        ctrl.onRulesChanged = { rulesChangedCalls += 1 }
        ctrl.onPendingChanged = { pendingChangedCalls += 1 }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCalls += 1
            return true
        }
        await ctrl.triggerDeleteRuleRowForTesting(0)
        #expect(confirmCalls == 2)
        #expect(try engine.listRules().isEmpty)
        #expect(engine.pendingCount() == 0)
        #expect(rulesChangedCalls == 1)
        #expect(pendingChangedCalls == 1)
        #expect(FileManager.default.fileExists(atPath: pdfFile.path))
    }

    @MainActor
    @Test("Clearing all pending suggestions requires destructive confirmation when non-empty and leaves disk files intact")
    func clearAllPendingConfirmationCancelConfirmAndEmptyGuard() async throws {
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        let sortedDir = dir.appendingPathComponent("Sorted", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("clear-pending-confirm.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)

        var confirmCalls = 0
        var capturedMessage = ""
        var capturedStyle: NSAlert.Style?
        var capturedDestructive: Bool?
        WindowSheetCoordinator.confirmHandlerForTesting = { _, message, _, _, style, isDestructive in
            confirmCalls += 1
            capturedMessage = message
            capturedStyle = style
            capturedDestructive = isDestructive
            return false
        }

        // Empty pending list does not present a confirmation sheet
        await ctrl.triggerClearAllPendingForTesting()
        #expect(confirmCalls == 0)

        let file1 = watchDir.appendingPathComponent("doc1.pdf")
        let file2 = watchDir.appendingPathComponent("doc2.pdf")
        try Data("1".utf8).write(to: file1)
        try Data("2".utf8).write(to: file2)

        let rule = WatchRule(
            name: "PDF Sorter",
            naturalPrompt: "Sort PDFs",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: sortedDir.path),
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)
        _ = await engine.evaluateRule(rule)
        ctrl.reloadData()
        #expect(engine.pendingCount() == 2)

        // Canceling preserves all pending suggestions
        await ctrl.triggerClearAllPendingForTesting()
        #expect(confirmCalls == 1)
        #expect(capturedStyle == .warning)
        #expect(capturedDestructive == true)
        #expect(capturedMessage.contains("2"))
        #expect(engine.pendingCount() == 2)

        // Confirming clears pending items while leaving original files on disk untouched
        var pendingChangedCalls = 0
        ctrl.onPendingChanged = { pendingChangedCalls += 1 }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCalls += 1
            return true
        }
        await ctrl.triggerClearAllPendingForTesting()
        #expect(confirmCalls == 2)
        #expect(engine.pendingCount() == 0)
        #expect(pendingChangedCalls == 1)
        #expect(FileManager.default.fileExists(atPath: file1.path))
        #expect(FileManager.default.fileExists(atPath: file2.path))
    }
}
