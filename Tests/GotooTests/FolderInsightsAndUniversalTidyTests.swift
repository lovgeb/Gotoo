import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Folder Insights and Universal Tidy Folder Tests", .serialized)
struct FolderInsightsAndUniversalTidyTests {

    private func makeTempDir(prefix: String = "gotoo-folder-insights") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FolderInsightsService builds immediate and enriched snapshots with breakdown and installed-installer suggestions")
    func folderInsightsImmediateAndEnrichedSnapshots() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let subFile = subDir.appendingPathComponent("payload.bin")
        try Data(repeating: 0xAB, count: 4096).write(to: subFile)

        let dmgURL = dir.appendingPathComponent("Firefox-128.0-arm64.dmg")
        let screenshotURL = dir.appendingPathComponent("Screenshot 2026-01-01 at 12.00.00.png")
        let docURL = dir.appendingPathComponent("notes.pdf")
        let looseURL = dir.appendingPathComponent("draft.txt")
        try Data(repeating: 0x01, count: 2048).write(to: dmgURL)
        try Data(repeating: 0x02, count: 1024).write(to: screenshotURL)
        try Data(repeating: 0x03, count: 512).write(to: docURL)
        try Data(repeating: 0x04, count: 256).write(to: looseURL)

        let entries = [
            FileService.makeEntry(for: subDir),
            FileService.makeEntry(for: dmgURL),
            FileService.makeEntry(for: screenshotURL),
            FileService.makeEntry(for: docURL),
            FileService.makeEntry(for: looseURL),
        ]
        let context = FolderInsightsContext(
            folderURL: dir,
            displayName: dir.lastPathComponent,
            isLocalFolder: true,
            entries: entries
        )

        let immediate = FolderInsightsService.buildImmediateSnapshot(for: context)
        #expect(immediate.isCalculatingSize == true)
        #expect(immediate.totalItemCount == 5)
        #expect(immediate.folderCount == 1)
        #expect(immediate.fileCount == 4)
        #expect(immediate.hasLooseFiles == true)
        #expect(immediate.hasScreenshots == true)
        #expect(!immediate.breakdown.isEmpty)

        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 64)
        let enriched = await FolderInsightsService.computeEnrichedSnapshot(
            for: context,
            sizeCache: cache,
            installedAppsOverride: [InstalledAppDescriptor(normalized: "firefox", displayName: "Firefox")]
        )
        let snapshot = try #require(enriched)
        #expect(snapshot.isCalculatingSize == false)
        #expect((snapshot.recursiveTotalBytes ?? 0) >= 4096 + 2048 + 1024 + 512 + 256)
        #expect(snapshot.hasInstalledInstallers == true)

        let hasSubfolderRow = snapshot.breakdown.contains { item in
            if case .subfolder(_, let name) = item.kind {
                return name == "Assets"
            }
            return false
        }
        #expect(hasSubfolderRow)

        let hasInstallerSuggestion = snapshot.suggestions.contains { suggestion in
            if case .installedInstallers(let count, _, let apps) = suggestion.kind {
                return count == 1 && apps == ["Firefox"]
            }
            return false
        }
        #expect(hasInstallerSuggestion)
    }

    @Test("FolderInsightsService skips recursive local scans for remote and archive folders")
    func nonLocalFoldersSkipRecursiveScans() async {
        let remoteURL = URL(string: "sftp://example.local/srv/project")!
        let entry = FileEntry(
            url: remoteURL.appendingPathComponent("readme.md"),
            name: "readme.md",
            isDirectory: false,
            fileSize: 512,
            isRemote: true
        )
        let context = FolderInsightsContext(
            folderURL: remoteURL,
            displayName: "project",
            isLocalFolder: false,
            isArchive: false,
            isRemote: true,
            entries: [entry]
        )

        let immediate = FolderInsightsService.buildImmediateSnapshot(for: context)
        #expect(immediate.isCalculatingSize == false)
        #expect(immediate.recursiveTotalBytes == nil)
        #expect(immediate.suggestions.isEmpty)

        let enriched = await FolderInsightsService.computeEnrichedSnapshot(for: context)
        #expect(enriched == immediate)
    }

    @Test("FolderInsightsService returns nil when task is cancelled cooperatively")
    func cooperativeCancellationReturnsNil() async throws {
        let dir = try makeTempDir(prefix: "gotoo-insights-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = FolderInsightsContext(
            folderURL: dir,
            displayName: dir.lastPathComponent,
            isLocalFolder: true,
            entries: []
        )

        let task = Task<FolderInsightsSnapshot?, Never> {
            await FolderInsightsService.computeEnrichedSnapshot(for: context)
        }
        task.cancel()
        let result = await task.value
        #expect(result == nil)
    }

    @MainActor
    @Test("PreviewPanelView shows FolderInsightsView on empty selection, cancels on item selection, and adapts below 246pt")
    func previewPanelZeroSelectionInsightsAndCompactAdaptation() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-preview-insights")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("photo.png")
        let fileB = dir.appendingPathComponent("report.pdf")
        try Data(repeating: 0x11, count: 2048).write(to: fileA)
        try Data(repeating: 0x22, count: 1024).write(to: fileB)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)
        let context = FolderInsightsContext(
            folderURL: dir,
            displayName: "Workspace",
            isLocalFolder: true,
            entries: [entryA, entryB]
        )

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        // 1. Empty selection with folder context replaces emptyPreviewBox with FolderInsightsView
        preview.setEntries([], folderContext: context)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isFolderInsightsVisibleForTesting == true)
        #expect(preview.isEmptyPreviewBoxVisibleForTesting == false)
        #expect(preview.folderInsightsTaskSpawnCountForTesting == 1)
        #expect(preview.folderInsightsViewForTesting.displayedFolderNameForTesting == "Workspace")
        #expect(preview.folderInsightsViewForTesting.breakdownRowCountForTesting == 2)
        #expect(preview.folderInsightsViewForTesting.folderNameLabelForTesting.cell is OpticallyCenteredTextFieldCell)

        // Default contrast mode guardrail: 0.5pt hairline borders on insight cards
        let theme = AppState.shared.resolvedTheme
        let expectedBorder = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        #expect(preview.folderInsightsViewForTesting.breakdownCardBorderWidthForTesting == expectedBorder)
        if !theme.isIncreasedContrast {
            #expect(preview.folderInsightsViewForTesting.breakdownCardBorderWidthForTesting == 0.5)
        }

        // 2. Clicking a breakdown row invokes onSelectInsightURLs with matching files
        var selectedFromBreakdown: Set<URL> = []
        preview.onSelectInsightURLs = { selectedFromBreakdown = $0 }
        preview.folderInsightsViewForTesting.triggerBreakdownClickForTesting(at: 0)
        #expect(selectedFromBreakdown == [fileA])

        // 3. Below 246pt compact width, Tidy Folder button switches to icon-only with tooltip
        preview.frame = NSRect(x: 0, y: 0, width: 220, height: 560)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCompactInspectorMode == true)
        #expect(preview.folderInsightsViewForTesting.tidyButtonForTesting.compactIconOnly == true)
        let tidyTooltip = preview.folderInsightsViewForTesting.tidyButtonForTesting.toolTip ?? ""
        #expect(!tidyTooltip.isEmpty)

        // 4. Selecting any item immediately cancels pending folder-insights work and switches to item preview
        preview.setEntries([entryA], folderContext: context)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isFolderInsightsVisibleForTesting == false)
        #expect(preview.isHeaderVisible == true)
        #expect(preview.titleTextForTesting == "photo.png")
    }

    @MainActor
    @Test("MainWindowController resolves Tidy target to active local folder and falls back to Downloads for non-local panes")
    func universalTidyTargetResolution() async throws {
        _ = NSApplication.shared
        let localDir = try makeTempDir(prefix: "gotoo-universal-tidy")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        let tab = state.addTab(url: localDir, layout: .single, activate: true)
        state.selectTab(id: tab.id)
        await controller.waitForPendingDirectoryLoads()

        // Active eligible local folder is targeted directly
        let resolvedLocal = controller.resolveTidyTargetDirectory(explicit: nil)
        #expect(resolvedLocal.standardizedFileURL == localDir.standardizedFileURL)

        // Non-local (virtual Home) pane falls back to ~/Downloads
        if let paneID = state.activePane?.id {
            state.updatePane(id: paneID) { $0.currentURL = HomeLocationURL.startURL }
        }
        let resolvedFallback = controller.resolveTidyTargetDirectory(explicit: nil)
        #expect(FileBrowserView.isDownloadsDirectory(resolvedFallback))
    }
}
