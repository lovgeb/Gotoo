import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Saved AI Commands, Template Expansion & Prompt History Tests", .serialized)
struct CustomAICommandsAndPromptHistoryTests {

    private func makeTempDir(prefix: String = "gotoo-custom-ai-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeLocalEntry(url: URL, isDirectory: Bool = false) -> FileEntry {
        FileEntry(
            url: url,
            name: url.lastPathComponent,
            isDirectory: isDirectory
        )
    }

    @Test("AIPromptTemplateExpander expands $folder, $file, $files, $name, $stash_items, {date}, and {clipboard} without shell escaping")
    func promptTemplateExpansion() {
        let folder = URL(fileURLWithPath: "/tmp/My Invoices", isDirectory: true)
        let fileA = folder.appendingPathComponent("ACME Invoice 01.pdf")
        let fileB = folder.appendingPathComponent("Beta Receipt.pdf")
        let stashItem = URL(fileURLWithPath: "/tmp/Stash/Note 1.txt")

        let selection = [makeLocalEntry(url: fileA), makeLocalEntry(url: fileB)]
        let stash = [makeLocalEntry(url: stashItem)]
        let fixedDate = Date(timeIntervalSince1970: 1_735_689_600)  // 2025-01-01 00:00:00 UTC

        let template = "Folder=$folder | File=$file | Name=$name | Files=$files | Stash=$stash_items | Date={date} | Clip={clipboard}"
        let expanded = AIPromptTemplateExpander.expand(
            template,
            folder: folder,
            selection: selection,
            stash: stash,
            now: fixedDate,
            clipboardText: "Vendor: ACME Corp"
        )

        #expect(expanded.contains("Folder=/tmp/My Invoices"))
        #expect(!expanded.contains("'/tmp/My Invoices'"))
        #expect(expanded.contains("File=/tmp/My Invoices/ACME Invoice 01.pdf"))
        #expect(expanded.contains("Name=ACME Invoice 01.pdf"))
        #expect(expanded.contains("Files=/tmp/My Invoices/ACME Invoice 01.pdf /tmp/My Invoices/Beta Receipt.pdf"))
        #expect(expanded.contains("Stash=/tmp/Stash/Note 1.txt"))
        #expect(expanded.contains("Clip=Vendor: ACME Corp"))
        #expect(!expanded.contains("{date}"))
        #expect(!expanded.contains("{clipboard}"))
    }

    @MainActor
    @Test("MainWindowController.runAIIntent records raw prompt history without clipboard content and expands variables before planning")
    func mainWindowRunAIIntentRecordsHistoryAndExpandsVariables() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let previousAI = AppState.shared.settings.ai
        defer { AppState.shared.updateSettings { $0.ai = previousAI } }
        AppState.shared.updateSettings { $0.ai.promptHistory = [] }

        let controller = MainWindowController()
        AppState.shared.addTab(url: dir)

        var capturedIntent: String?
        controller.aiIntentPlannerOverrideForTesting = { intent, _, _ in
            capturedIntent = intent
            return AIActionPlan(
                origin: .intentOmnibar,
                title: intent,
                summary: "Test plan",
                providerName: "Test",
                operations: []
            )
        }

        let rawTemplate = "Organize $folder for {date}"
        controller.runAIIntent(rawTemplate)
        try await Task.sleep(for: .milliseconds(80))

        // History must store only the raw prompt template and target folder metadata
        #expect(AppState.shared.settings.ai.promptHistory.count == 1)
        #expect(AppState.shared.settings.ai.promptHistory[0].prompt == rawTemplate)
        #expect(AppState.shared.settings.ai.promptHistory[0].targetFolderPath == dir.standardizedFileURL.path)

        // Planner must receive the expanded prompt
        let resolved = try #require(capturedIntent)
        #expect(resolved.contains(dir.standardizedFileURL.path))
        #expect(!resolved.contains("$folder"))
        #expect(!resolved.contains("{date}"))
    }

    @MainActor
    @Test("CommandPaletteView surfaces enabled custom AI commands in root and > mode, supports history recall, save, pin, and delete")
    func commandPaletteCustomAICommandsAndHistoryFlow() {
        _ = NSApplication.shared
        let previousAI = AppState.shared.settings.ai
        defer { AppState.shared.updateSettings { $0.ai = previousAI } }

        let enabledCmd = CustomAICommand(
            title: "Invoice Vendor Sorter",
            promptTemplate: "Group invoices in $folder by vendor",
            iconName: "doc.text.magnifyingglass",
            isEnabled: true
        )
        let disabledCmd = CustomAICommand(
            title: "Hidden Disabled Command",
            promptTemplate: "Should not appear",
            isEnabled: false
        )
        AppState.shared.updateSettings { s in
            s.ai.customAICommands = [enabledCmd, disabledCmd]
            s.ai.promptHistory = []
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            s.ai.recordPromptHistory("Older archive prompt", targetFolder: nil, now: t0)
            s.ai.recordPromptHistory("Newest invoice prompt", targetFolder: nil, now: t0.addingTimeInterval(60))
        }

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "", activeDirectory: nil)

        // 1. Root search includes enabled custom AI command and excludes disabled one
        palette.applyFilter(query: "Invoice Vendor")
        #expect(palette.filteredTitlesForTesting.contains("Invoice Vendor Sorter"))
        palette.applyFilter(query: "Hidden Disabled")
        #expect(!palette.filteredTitlesForTesting.contains("Hidden Disabled Command"))

        // 2. > mode lists enabled custom AI commands above built-in presets, plus prompt history
        palette.searchFieldForTesting.stringValue = "> "
        palette.applyFilter()
        let aiTitles = palette.filteredTitlesForTesting
        #expect(aiTitles.first == "Invoice Vendor Sorter")
        #expect(aiTitles.contains("Newest invoice prompt"))
        #expect(aiTitles.contains("Older archive prompt"))

        // 3. Up arrow on empty > query recalls newest prompt; Cmd+[ cycles older; Cmd+] cycles back to draft
        #expect(palette.handleUpArrowForTesting() == true)
        #expect(palette.searchFieldForTesting.stringValue == "> Newest invoice prompt")

        #expect(palette.recallPreviousPromptForTesting() == true)
        #expect(palette.searchFieldForTesting.stringValue == "> Older archive prompt")

        #expect(palette.recallNextPromptForTesting() == true)
        #expect(palette.searchFieldForTesting.stringValue == "> Newest invoice prompt")

        #expect(palette.recallNextPromptForTesting() == true)
        #expect(palette.searchFieldForTesting.stringValue == "> ")

        // 4. Save current > query as a new custom AI command
        palette.searchFieldForTesting.stringValue = "> Sort receipts by quarter"
        palette.applyFilter()
        let saved = palette.saveCurrentPromptAsCustomCommandForTesting(title: "Quarterly Receipts")
        #expect(saved?.title == "Quarterly Receipts")
        #expect(saved?.promptTemplate == "Sort receipts by quarter")
        #expect(AppState.shared.settings.ai.customAICommands.contains { $0.title == "Quarterly Receipts" })

        // 5. Pin and delete a history entry from > mode
        palette.searchFieldForTesting.stringValue = "> "
        palette.applyFilter()
        if let histRow = palette.filteredTitlesForTesting.firstIndex(of: "Older archive prompt") {
            palette.tableForTesting.selectRowIndexes(IndexSet(integer: histRow), byExtendingSelection: false)
            #expect(palette.togglePinSelectedHistoryForTesting() == true)
            #expect(AppState.shared.settings.ai.orderedPromptHistory.first?.prompt == "Older archive prompt")

            // Now select pinned entry and delete it
            if let pinnedRow = palette.filteredTitlesForTesting.firstIndex(of: "Older archive prompt") {
                palette.tableForTesting.selectRowIndexes(IndexSet(integer: pinnedRow), byExtendingSelection: false)
                #expect(palette.deleteSelectedHistoryForTesting() == true)
                #expect(!AppState.shared.settings.ai.promptHistory.contains { $0.prompt == "Older archive prompt" })
            }
        }
        palette.dismiss(restoreFocus: false)
    }

    @Test("SettingsStore.sensitiveImportDescriptions reports custom AI commands and JSON export/import round-trips")
    func settingsStoreCustomAICommandsAuditAndJSONRoundTrip() throws {
        // Default UserSettings has no sensitive import warnings
        #expect(SettingsStore.sensitiveImportDescriptions(for: UserSettings()).isEmpty)

        let cmd = CustomAICommand(
            title: "Vendor Sort",
            promptTemplate: "Organize $folder invoices by vendor",
            iconName: "folder",
            preferredProvider: .cloudBYOK,
            preferredModel: "gpt-4o-mini"
        )
        var settings = UserSettings()
        settings.ai.customAICommands = [cmd]

        let warnings = SettingsStore.sensitiveImportDescriptions(for: settings)
        #expect(warnings.contains { $0.contains("Vendor Sort") && $0.contains("Organize $folder invoices by vendor") })

        // Round-trip standalone JSON export/import
        let dir = try makeTempDir(prefix: "gotoo-aicmd-json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("commands.json")

        let exportResult = SettingsStore.exportCustomAICommandsJSON([cmd], to: fileURL)
        if case .failure(let err) = exportResult {
            Issue.record("Export failed: \(err.message)")
        }

        let importResult = SettingsStore.importCustomAICommandsJSON(from: fileURL)
        switch importResult {
        case .success(let imported):
            #expect(imported.count == 1)
            #expect(imported[0].title == "Vendor Sort")
            #expect(imported[0].promptTemplate == "Organize $folder invoices by vendor")
            #expect(imported[0].preferredProvider == .cloudBYOK)
            #expect(imported[0].preferredModel == "gpt-4o-mini")
        case .failure(let err):
            Issue.record("Import failed: \(err.message)")
        }
    }
}
