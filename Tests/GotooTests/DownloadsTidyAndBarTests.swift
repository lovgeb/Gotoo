import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Downloads Tidy Bar, Undo Bridge, and Shortcuts", .serialized)
struct DownloadsTidyAndBarTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-downloads-bar-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("UndoService journalTransaction rolls back TransactionJournal batch without duplicating entries")
    func undoServiceJournalTransactionRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("undo-bridge.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let journal = TransactionJournal(database: db)
        let undoService = UndoService(journal: journal)

        let workDir = dir.appendingPathComponent("DownloadsSample", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let oldDate = Date().addingTimeInterval(-300)
        let fileURL = workDir.appendingPathComponent("snapshot.png")
        try Data("png-bytes".utf8).write(to: fileURL)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: fileURL.path)

        let planResult = DownloadsTidyPlanner.buildPlan(in: workDir, now: Date().addingTimeInterval(300))
        #expect(planResult.plan.operations.count == 2)

        let report = AIPlanExecutor.execute(
            plan: planResult.plan,
            journal: journal,
            allowedRoot: workDir
        )
        let txID = try #require(report.transactionID)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 2)

        let imagesFolder = workDir.appendingPathComponent(DownloadsTidyCategory.images.localizedFolderName, isDirectory: true)
        let movedFile = imagesFolder.appendingPathComponent("snapshot.png")
        #expect(FileManager.default.fileExists(atPath: movedFile.path))
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        let txCountBeforeBridge = try journal.listTransactions(limit: 20).count
        undoService.record(.journalTransaction(id: txID, label: planResult.plan.title))
        let txCountAfterBridge = try journal.listTransactions(limit: 20).count
        #expect(txCountAfterBridge == txCountBeforeBridge)
        #expect(undoService.canUndo)

        let undoResult = undoService.undo()
        if case .failure(let err) = undoResult {
            Issue.record("Expected journal rollback to succeed, failed with: \(err.message)")
        }

        // File must be restored and empty newly created kind folder must be removed
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: movedFile.path))
        #expect(!FileManager.default.fileExists(atPath: imagesFolder.path))
        #expect(!undoService.canUndo)

        let txsAfterRollback = try journal.listTransactions(limit: 20)
        #expect(txsAfterRollback.count == txCountBeforeBridge)
        #expect(txsAfterRollback.first(where: { $0.id == txID })?.status == .rolledBack)
    }

    @MainActor
    @Test("DownloadsTidyBarView uses 0.5pt hairline border in default contrast mode and collapses summary before truncating controls")
    func downloadsTidyBarStylingAndResponsiveLayout() {
        _ = NSApplication.shared
        let bar = DownloadsTidyBarView(frame: NSRect(x: 0, y: 0, width: 640, height: DownloadsTidyBarView.barHeight))
        bar.update(groupBy: .kind, looseFileCount: 5, skippedProtectedCount: 2)
        bar.layoutSubtreeIfNeeded()

        // Default contrast mode guardrail: 0.5pt hairline divider
        let theme = AppState.shared.resolvedTheme
        let expectedDividerH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        #expect(bar.bottomDividerHeightForTesting == expectedDividerH)
        if !theme.isIncreasedContrast {
            #expect(bar.bottomDividerHeightForTesting == 0.5)
        }

        // Optically centered cell on summary label
        #expect(bar.summaryLabelForTesting.cell is OpticallyCenteredTextFieldCell)

        // Wide layout shows summary without overlapping controls
        #expect(!bar.summaryLabelForTesting.isHidden)
        #expect(bar.groupPillForTesting.frame.maxX <= bar.summaryLabelForTesting.frame.minX)
        #expect(bar.summaryLabelForTesting.frame.maxX <= bar.tidyButtonForTesting.frame.minX)
        #expect(bar.tidyButtonForTesting.frame.maxX <= bar.dismissButtonForTesting.frame.minX)

        // Narrow split-pane layout collapses summary before truncating pill or Tidy button
        bar.frame = NSRect(x: 0, y: 0, width: 340, height: DownloadsTidyBarView.barHeight)
        bar.layoutSubtreeIfNeeded()
        #expect(bar.summaryLabelForTesting.isHidden)
        #expect(bar.groupPillForTesting.frame.width >= 136)
        #expect(bar.tidyButtonForTesting.frame.maxX <= bar.dismissButtonForTesting.frame.minX)

        // Segmented pill selection triggers callback with matching GroupByKey
        var selectedGroup: GroupByKey?
        bar.onGroupBySelected = { selectedGroup = $0 }
        bar.groupPillForTesting.onSelect?(2)
        #expect(selectedGroup == .dateAdded)
        bar.groupPillForTesting.onSelect?(0)
        #expect(selectedGroup == GroupByKey.none)
    }

    @MainActor
    @Test("FileBrowserView shows DownloadsTidyBarView only in ~/Downloads and respects session dismiss")
    func fileBrowserViewContextualDownloadsBarVisibility() {
        _ = NSApplication.shared
        let downloadsURL =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let otherURL = FileManager.default.temporaryDirectory

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))

        // Non-Downloads folder hides the bar
        let otherPane = PaneState(currentURL: otherURL)
        browser.update(pane: otherPane)
        browser.layoutSubtreeIfNeeded()
        #expect(browser.downloadsTidyBar.isHidden)

        // ~/Downloads shows the bar and syncs GroupByKey
        var downloadsPane = PaneState(currentURL: downloadsURL)
        downloadsPane.groupBy = .dateAdded
        browser.update(pane: downloadsPane)
        browser.layoutSubtreeIfNeeded()
        #expect(!browser.downloadsTidyBar.isHidden)
        #expect(browser.downloadsTidyBar.currentGroupBy == .dateAdded)
        #expect(browser.downloadsTidyBar.groupPillForTesting.selectedIndex == 2)

        // Session dismiss hides the bar
        browser.isDownloadsTidyBarDismissed = true
        browser.layoutSubtreeIfNeeded()
        #expect(browser.downloadsTidyBar.isHidden)
    }

    @Test("ShortcutRegistry registers Downloads Tidy and quick grouping shortcuts without colliding with existing bindings")
    func downloadsShortcutsHaveZeroConflicts() {
        let newActions: [ShortcutActionID] = [.tidyDownloads, .groupByNone, .groupByKind, .groupByDateAdded]
        let existingProtected: [ShortcutActionID] = [.resetTextSize, .toggleGroupByKind, .aiTimeline]

        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)

        for preset in ShortcutPreset.allCases {
            for action in newActions {
                let binding = ShortcutRegistry.defaultBinding(for: action, preset: preset)
                #expect(!binding.keyEquivalent.isEmpty)
                #expect(ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: [:]) == nil)
                for protected in existingProtected {
                    let protectedBinding = ShortcutRegistry.defaultBinding(for: protected, preset: preset)
                    #expect(binding != protectedBinding)
                }
            }
        }
    }
}
