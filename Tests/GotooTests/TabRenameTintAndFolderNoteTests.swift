import AppKit
import Foundation
import GotooAI
import Testing

@testable import GotooCore

@Suite("Tab Rename, Subtle Tinting, and Folder Note Chip Tests")
@MainActor
struct TabRenameTintAndFolderNoteTests {

    private func makeIsolatedState(name: String = "tab-tint-note") -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var settings = UserSettings()
        settings.themePreset = .classic
        settings.appearanceMode = .light
        return AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
    }

    @Test("SavedWorkspaceTab and SavedPaneTab decode legacy JSON without tintColor and round-trip tintColor")
    func savedTabBackwardCompatibleTintDecodingAndRoundTrip() throws {
        let legacyJSON = """
            {
              "layout": "vertical",
              "panePaths": ["/tmp", "/var"],
              "customTitle": "Legacy Tab",
              "viewModes": ["list", "icons"],
              "isPinned": false,
              "syncBrowsing": false,
              "activePaneIndex": 0,
              "paneTabs": [
                [{"path": "/tmp", "customTitle": "First"}]
              ],
              "activePaneTabIndices": [0]
            }
            """
        let decodedLegacy = try JSONDecoder().decode(SavedWorkspaceTab.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.tintColor == nil)
        #expect(decodedLegacy.paneTabs?[0][0].tintColor == nil)

        let tinted = SavedWorkspaceTab(
            layout: .vertical,
            panePaths: ["/tmp", "/var"],
            customTitle: "Release",
            tintColor: .blue,
            viewModes: [.list, .icons],
            isPinned: false,
            syncBrowsing: false,
            activePaneIndex: 0,
            paneTabs: [
                [
                    SavedPaneTab(path: "/tmp", customTitle: "API", tintColor: .green),
                    SavedPaneTab(path: "/var", customTitle: "Logs", tintColor: .orange),
                ]
            ],
            activePaneTabIndices: [1]
        )
        let encoded = try JSONEncoder().encode(tinted)
        let roundTripped = try JSONDecoder().decode(SavedWorkspaceTab.self, from: encoded)
        #expect(roundTripped == tinted)
        #expect(roundTripped.tintColor == .blue)
        #expect(roundTripped.paneTabs?[0][0].tintColor == .green)
        #expect(roundTripped.paneTabs?[0][1].tintColor == .orange)
    }

    @Test("AppState renameTab, setTabTint, renamePaneTab, and setPaneTabTint persist across clone, reopen, and tab groups")
    func appStateTabAndPaneTabRenameTintPersistence() throws {
        let state = makeIsolatedState()
        _ = state.addTab(url: URL(fileURLWithPath: "/tmp"), layout: .single, activate: true)
        let firstTab = try #require(state.activeTab)
        let firstPane = try #require(firstTab.activePane)

        state.renameTab(id: firstTab.id, title: "  Core Src  ")
        state.setTabTint(id: firstTab.id, tintColor: .purple)

        let addedPaneTab = try #require(state.addPaneTab(inPane: firstPane.id, url: URL(fileURLWithPath: "/var"), activate: true))
        #expect(state.renamePaneTab(id: addedPaneTab.id, inPane: firstPane.id, title: "Var Subtab") == true)
        #expect(state.setPaneTabTint(id: addedPaneTab.id, inPane: firstPane.id, tintColor: .red) == true)

        let updatedTab = try #require(state.activeTab)
        #expect(updatedTab.customTitle == "Core Src")
        #expect(updatedTab.displayTitle == "Core Src")
        #expect(updatedTab.tintColor == .purple)
        let updatedPaneTab = try #require(updatedTab.activePane?.paneTabs.first(where: { $0.id == addedPaneTab.id }))
        #expect(updatedPaneTab.customTitle == "Var Subtab")
        #expect(updatedPaneTab.tintColor == .red)

        // Duplicate preserves customTitle and tintColor for both window tab and pane tabs
        state.duplicateTab(id: updatedTab.id)
        #expect(state.tabs.count == 2)
        let dupTab = try #require(state.activeTab)
        #expect(dupTab.id != updatedTab.id)
        #expect(dupTab.customTitle == "Core Src")
        #expect(dupTab.tintColor == .purple)
        #expect(dupTab.activePane?.paneTabs.last?.customTitle == "Var Subtab")
        #expect(dupTab.activePane?.paneTabs.last?.tintColor == .red)

        // Save and restore tab group preserves customTitle and tintColor
        state.saveTabGroup(name: "Sprint")
        let groupID = try #require(state.settings.tabGroups.first(where: { $0.name == "Sprint" })?.id)

        // Close duplicated tab and reopen preserves tintColor and customTitle
        state.closeTab(id: dupTab.id)
        #expect(state.tabs.count == 1)
        let reopened = try #require(state.reopenLastClosedTab())
        #expect(reopened.customTitle == "Core Src")
        #expect(reopened.tintColor == .purple)
        #expect(reopened.activePane?.paneTabs.last?.customTitle == "Var Subtab")
        #expect(reopened.activePane?.paneTabs.last?.tintColor == .red)

        // Reset title and tint, then restore tab group
        state.renameTab(id: reopened.id, title: "   ")
        state.setTabTint(id: reopened.id, tintColor: nil)
        let cleared = try #require(state.tabs.first(where: { $0.id == reopened.id }))
        #expect(cleared.customTitle == nil)
        #expect(cleared.tintColor == nil)

        state.restoreTabGroup(id: groupID)
        let restoredFirst = try #require(state.tabs.first)
        #expect(restoredFirst.customTitle == "Core Src")
        #expect(restoredFirst.tintColor == .purple)
        #expect(restoredFirst.activePane?.paneTabs.last?.customTitle == "Var Subtab")
        #expect(restoredFirst.activePane?.paneTabs.last?.tintColor == .red)
    }

    @Test("TabBarView and PaneTabStripView expose Rename, conditional Reset, and Tab Color submenu while keeping subviews empty at rest")
    func tabBarAndPaneTabStripContextMenus() throws {
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 520, height: DesignTokens.tabBarHeight))
        let plainTab = WindowTab(panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let namedTab = WindowTab(
            customTitle: "Backend",
            tintColor: .green,
            panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))]
        )
        tabBar.setTabs([plainTab, namedTab], activeID: namedTab.id)
        #expect(tabBar.subviews.isEmpty)

        let renameTitle = GotooL10n.text("tabBar.contextMenu.renameTab", defaultValue: "Rename Tab…")
        let resetTitle = GotooL10n.text("tabBar.contextMenu.resetTabName", defaultValue: "Reset Tab Name")
        let colorTitle = GotooL10n.text("tabBar.contextMenu.tabColor", defaultValue: "Tab Color")

        let plainMenu = tabBar.contextMenuForTesting(for: plainTab)
        #expect(plainMenu.items.contains(where: { $0.title == renameTitle }))
        #expect(!plainMenu.items.contains(where: { $0.title == resetTitle }))
        let plainColorSub = try #require(plainMenu.items.first(where: { $0.title == colorTitle })?.submenu)
        #expect(plainColorSub.items.count == TabTintColor.allCases.count + 2)

        let namedMenu = tabBar.contextMenuForTesting(for: namedTab)
        #expect(namedMenu.items.contains(where: { $0.title == renameTitle }))
        #expect(namedMenu.items.contains(where: { $0.title == resetTitle }))

        // PaneTabStripView parity
        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        let pTab1 = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"))
        let pTab2 = PaneTabItem(currentURL: URL(fileURLWithPath: "/var"), customTitle: "Logs", tintColor: .orange)
        strip.update(tabs: [pTab1, pTab2], activeID: pTab2.id)
        #expect(strip.subviews.isEmpty)

        let pMenu1 = strip.buildContextMenu(for: pTab1)
        #expect(pMenu1.items.contains(where: { $0.title == renameTitle }))
        #expect(!pMenu1.items.contains(where: { $0.title == resetTitle }))

        let pMenu2 = strip.buildContextMenu(for: pTab2)
        #expect(pMenu2.items.contains(where: { $0.title == renameTitle }))
        #expect(pMenu2.items.contains(where: { $0.title == resetTitle }))
        let pColorSub = try #require(pMenu2.items.first(where: { $0.title == colorTitle })?.submenu)
        #expect(pColorSub.items.count == TabTintColor.allCases.count + 2)
    }

    @Test("FolderNote xattr persists Finder comment + color metadata and survives local folder rename/move")
    func folderNoteXattrRoundTripAndSurvivesRenameMove() throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory.appendingPathComponent("gotoo-folder-note-\(UUID().uuidString)", isDirectory: true)
        let originalFolder = baseDir.appendingPathComponent("release-v1", isDirectory: true)
        let movedFolder = baseDir.appendingPathComponent("release-v1-moved", isDirectory: true)
        try fm.createDirectory(at: originalFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: baseDir) }

        #expect(FileService.readFolderNote(for: originalFolder) == nil)

        let note = FolderNote(text: "Ship checklist\nVerify signing", color: .blue)
        #expect(note.firstLine == "Ship checklist")
        switch FileService.writeFolderNote(note, for: originalFolder) {
        case .success:
            break
        case .failure(let err):
            Issue.record("Unexpected writeFolderNote failure: \(err.message)")
        }

        // Finder comment xattr must stay in sync
        #expect(FileService.readFinderComment(for: originalFolder) == "Ship checklist\nVerify signing")
        let readBack = FileService.readFolderNote(for: originalFolder)
        #expect(readBack == note)

        // Rename / move folder on local volume preserves inode xattrs
        try fm.moveItem(at: originalFolder, to: movedFolder)
        let afterMove = FileService.readFolderNote(for: movedFolder)
        #expect(afterMove == note)

        // Clearing removes both Finder comment and color metadata
        switch FileService.writeFolderNote(nil, for: movedFolder) {
        case .success:
            break
        case .failure(let err):
            Issue.record("Unexpected clear writeFolderNote failure: \(err.message)")
        }
        #expect(FileService.readFolderNote(for: movedFolder) == nil)
        #expect(FileService.readFinderComment(for: movedFolder).isEmpty)
    }

    @Test("StatusBarView and PathBarView show folder note chip for local folders and hide when editing, narrow, or non-local")
    func statusBarAndPathBarFolderNoteChipVisibility() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gotoo-note-chip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let note = FolderNote(text: "Release notes\nSecond line", color: .green)
        _ = FileService.writeFolderNote(note, for: dir)

        // StatusBarView wide layout shows chip beside pathBarView
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.statusBarHeight))
        let localPane = PaneState(currentURL: dir)
        statusBar.update(pane: localPane, statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(!statusBar.folderNoteChipForTesting.isHidden)
        #expect(statusBar.folderNoteChipForTesting.displayFirstLine == "Release notes")
        #expect(statusBar.visibleFolderNoteChipFrame.minX >= statusBar.visiblePathBarFrame.maxX)

        // Editing path hides chip
        statusBar.beginPathEditing()
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.folderNoteChipForTesting.isHidden)
        statusBar.endPathEditing(restoreBrowserFocus: false)
        statusBar.layoutSubtreeIfNeeded()
        #expect(!statusBar.folderNoteChipForTesting.isHidden)

        // Narrow width hides chip gracefully
        statusBar.frame = NSRect(x: 0, y: 0, width: 220, height: DesignTokens.statusBarHeight)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.folderNoteChipForTesting.isHidden)

        // Remote / archive pane hides chip
        statusBar.frame = NSRect(x: 0, y: 0, width: 960, height: DesignTokens.statusBarHeight)
        let remotePane = PaneState(currentURL: URL(string: "sftp://example.com/data")!, activeServerID: UUID(), remotePath: "/data")
        statusBar.update(pane: remotePane, statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.folderNoteChipForTesting.isHidden)

        // PathBarView parity
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        pathBar.setURL(dir)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.isShowingFolderNoteChip)
        #expect(pathBar.folderNoteChipForTesting.displayFirstLine == "Release notes")

        pathBar.beginEditing()
        #expect(!pathBar.isShowingFolderNoteChip)
        pathBar.endEditing()
        #expect(pathBar.isShowingFolderNoteChip)

        pathBar.frame = NSRect(x: 0, y: 0, width: 160, height: 28)
        pathBar.layoutSubtreeIfNeeded()
        #expect(!pathBar.isShowingFolderNoteChip)
    }

    @Test("FileContextMenu exposes Folder Note action for local directories")
    func fileContextMenuExposesFolderNoteForLocalDirectory() {
        let menuBuilder = FileContextMenu()
        let folderNoteTitle = GotooL10n.text("contextMenu.folderNote", defaultValue: "Folder Note…")
        let localMenu = menuBuilder.buildMenu(
            for: [],
            directory: URL(fileURLWithPath: "/tmp"),
            hasClipboard: false,
            hasOtherPane: false
        )
        let moreActionsTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")
        let moreSub = localMenu.items.first(where: { $0.title == moreActionsTitle })?.submenu
        let localItem = moreSub?.items.first(where: { $0.title == folderNoteTitle })
        #expect(localItem != nil)
        #expect(localItem?.isEnabled == true)
    }

    @Test("FolderNote checklist xattr round-trips, supports checklist-only Finder fallback, and decodes legacy color-only xattr")
    func folderNoteChecklistXattrRoundTripAndLegacyDecoding() throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory.appendingPathComponent("gotoo-note-checklist-\(UUID().uuidString)", isDirectory: true)
        let folder = baseDir.appendingPathComponent("sprint-plan", isDirectory: true)
        let legacyFolder = baseDir.appendingPathComponent("legacy-note", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: baseDir) }

        // 1. Legacy FolderNote JSON without checklist key decodes cleanly
        let legacyModelJSON = #"{"text":"Legacy body","color":"orange"}"#
        let decodedModel = try JSONDecoder().decode(FolderNote.self, from: Data(legacyModelJSON.utf8))
        #expect(decodedModel.text == "Legacy body")
        #expect(decodedModel.color == .orange)
        #expect(decodedModel.checklist.isEmpty)
        #expect(decodedModel.progressBadgeText == nil)

        // 2. Legacy color-only com.gotoo.folderNote.v1 xattr + Finder comment decodes cleanly
        _ = FileService.writeFinderComment("Legacy Finder comment", for: legacyFolder)
        let legacyXattrData = Data(#"{"color":"purple"}"#.utf8)
        if case .failure(let err) = POSIXExtendedAttributes.write(legacyXattrData, named: FileService.folderNoteAttr, atPath: legacyFolder.path) {
            Issue.record("Failed to seed legacy folderNote xattr: \(err.description)")
        }
        let decodedLegacy = try #require(FileService.readFolderNote(for: legacyFolder))
        #expect(decodedLegacy.text == "Legacy Finder comment")
        #expect(decodedLegacy.color == .purple)
        #expect(decodedLegacy.checklist.isEmpty)

        // 3. Checklist-only note is not empty, falls back firstLine to first unchecked item, and writes Finder comment fallback
        let item1 = FolderNoteChecklistItem(text: "Sign DMG", isDone: true)
        let item2 = FolderNoteChecklistItem(text: "Upload release notes", isDone: false)
        let checklistOnly = FolderNote(text: "", color: .blue, checklist: [item1, item2])
        #expect(!checklistOnly.isEmpty)
        #expect(checklistOnly.completedCount == 1)
        #expect(checklistOnly.totalCount == 2)
        #expect(checklistOnly.progressBadgeText == "1/2")
        #expect(checklistOnly.firstLine == "Upload release notes")

        switch FileService.writeFolderNote(checklistOnly, for: folder) {
        case .success:
            break
        case .failure(let err):
            Issue.record("Unexpected checklist-only writeFolderNote failure: \(err.message)")
        }
        let finderFallback = FileService.readFinderComment(for: folder)
        #expect(finderFallback.contains("[x] Sign DMG"))
        #expect(finderFallback.contains("[ ] Upload release notes"))
        let readChecklistOnly = FileService.readFolderNote(for: folder)
        #expect(readChecklistOnly == checklistOnly)

        // 4. Combined text + checklist round-trip
        let combined = FolderNote(text: "Release v2.1\nChecksums verified", color: .green, checklist: [item1, item2])
        #expect(combined.firstLine == "Release v2.1")
        _ = FileService.writeFolderNote(combined, for: folder)
        #expect(FileService.readFolderNote(for: folder) == combined)
        #expect(FileService.readFinderComment(for: folder) == "Release v2.1\nChecksums verified")

        // 5. Clearing removes both xattrs
        _ = FileService.writeFolderNote(nil, for: folder)
        #expect(FileService.readFolderNote(for: folder) == nil)
        #expect(FileService.readFinderComment(for: folder).isEmpty)
    }

    @Test("FolderNoteChipButton displays done/total progress pill and FolderNotePopoverController edits checklists")
    func folderNoteChipProgressPillAndPopoverChecklistEditing() throws {
        let items = [
            FolderNoteChecklistItem(text: "Draft changelog", isDone: true),
            FolderNoteChecklistItem(text: "Run notarization", isDone: false),
            FolderNoteChecklistItem(text: "Publish tag", isDone: false),
        ]
        let note = FolderNote(text: "VeryLongFolderNoteTitleThatShouldTruncateBeforeClippingPill", color: .green, checklist: items)

        let chip = FolderNoteChipButton(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        chip.configure(note: note)
        #expect(chip.displayProgressText == "1/3")
        #expect(chip.idealWidth(maxWidth: 260) > 100)
        #expect(chip.accessibilityLabel()?.contains("1") == true)
        #expect(chip.accessibilityLabel()?.contains("3") == true)
        #expect(chip.toolTip?.contains("1/3") == true)

        // Narrow width keeps progress pill inside bounds without clipping
        let narrowFrame = NSRect(x: 0, y: 0, width: 96, height: 22)
        let pillFrame = chip.progressPillFrame(in: narrowFrame)
        #expect(pillFrame.width > 16)
        #expect(pillFrame.minX >= narrowFrame.minX + 18)
        #expect(pillFrame.maxX <= narrowFrame.maxX)

        // Popover opens in Checklist mode for checklist-only notes and persists edits
        let checklistOnly = FolderNote(text: "", color: nil, checklist: [items[1]])
        let popover = FolderNotePopoverController(folderURL: URL(fileURLWithPath: "/tmp"), note: checklistOnly)
        _ = popover.view
        #expect(popover.activeModeIndexForTesting == 1)
        #expect(popover.checklistItemsForTesting.count == 1)

        var savedNote: FolderNote?
        popover.onSave = { savedNote = $0 }
        popover.addChecklistItemForTesting("Verify checksums")
        popover.toggleChecklistItemForTesting(at: 0)
        #expect(popover.checklistItemsForTesting.count == 2)
        #expect(popover.checklistItemsForTesting[0].isDone == true)

        popover.removeChecklistItemForTesting(at: 1)
        popover.commitSaveForTesting()
        let result = try #require(savedNote)
        #expect(result.totalCount == 1)
        #expect(result.completedCount == 1)
        #expect(result.firstLine == "Run notarization")
    }

    @Test("FolderNoteBadgeCache invalidates on writeFolderNote and List, Icon, and Column cells render folder note indicators")
    func folderNoteBadgeCacheAndViewIndicators() async throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory.appendingPathComponent("gotoo-note-badge-\(UUID().uuidString)", isDirectory: true)
        let notedFolder = baseDir.appendingPathComponent("Annotated", isDirectory: true)
        let plainFolder = baseDir.appendingPathComponent("Plain", isDirectory: true)
        let symlinkFolder = baseDir.appendingPathComponent("LinkToAnnotated", isDirectory: true)
        try fm.createDirectory(at: notedFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkFolder, withDestinationURL: notedFolder)
        defer {
            FolderNoteBadgeCache.shared.invalidate(urls: [notedFolder, plainFolder, symlinkFolder])
            try? fm.removeItem(at: baseDir)
        }

        FolderNoteBadgeCache.shared.invalidate(urls: [notedFolder, plainFolder, symlinkFolder])

        let notedEntry = FileEntry(url: notedFolder, isDirectory: true)
        let plainEntry = FileEntry(url: plainFolder, isDirectory: true)
        let symlinkEntry = FileEntry(url: symlinkFolder, isDirectory: true, isSymlink: true)
        let packageEntry = FileEntry(url: notedFolder, isDirectory: true, isPackage: true)
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/folder")!, isDirectory: true, isRemote: true)

        #expect(FolderNoteBadgeCache.isEligible(entry: notedEntry))
        #expect(!FolderNoteBadgeCache.isEligible(entry: symlinkEntry))
        #expect(!FolderNoteBadgeCache.isEligible(entry: packageEntry))
        #expect(!FolderNoteBadgeCache.isEligible(entry: remoteEntry))

        let before = await FolderNoteBadgeCache.shared.badgeState(for: notedEntry)
        #expect(!before.hasNote)

        // Writing a note synchronously updates/invalidates cache
        let note = FolderNote(text: "", color: .purple, checklist: [FolderNoteChecklistItem(text: "Review PR")])
        _ = FileService.writeFolderNote(note, for: notedFolder)
        let cachedAfterWrite = FolderNoteBadgeCache.shared.cachedBadgeState(for: notedFolder)
        #expect(cachedAfterWrite == FolderNoteBadgeState(hasNote: true, color: .purple))

        // List cell renders badge for annotated folder and hides for plain / ineligible folder
        let listCell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        listCell.configure(entry: notedEntry, selected: false, showExtension: true)
        listCell.layoutSubtreeIfNeeded()
        #expect(listCell.isShowingFolderNoteBadgeForTesting)

        listCell.configure(entry: plainEntry, selected: false, showExtension: true)
        #expect(!listCell.isShowingFolderNoteBadgeForTesting)

        listCell.configure(entry: symlinkEntry, selected: false, showExtension: true)
        #expect(!listCell.isShowingFolderNoteBadgeForTesting)

        // Icon item renders badge for annotated folder and hides for plain folder
        let iconItem = FileIconGridItem()
        _ = iconItem.view
        iconItem.view.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        iconItem.configure(entry: notedEntry, selected: false, showExtension: true)
        #expect(iconItem.isShowingFolderNoteBadgeForTesting)
        iconItem.configure(entry: plainEntry, selected: false, showExtension: true)
        #expect(!iconItem.isShowingFolderNoteBadgeForTesting)

        // Column cell renders badge for annotated folder and hides for plain folder
        let colCell = MillerCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        colCell.configure(entry: notedEntry, selected: false, isActiveColumn: true)
        colCell.layoutSubtreeIfNeeded()
        #expect(colCell.isShowingFolderNoteBadgeForTesting)
        colCell.configure(entry: plainEntry, selected: false, isActiveColumn: true)
        #expect(!colCell.isShowingFolderNoteBadgeForTesting)

        // Clearing note updates cache to .none
        _ = FileService.writeFolderNote(nil, for: notedFolder)
        let afterClear = await FolderNoteBadgeCache.shared.badgeState(for: notedEntry)
        #expect(!afterClear.hasNote)
    }

    @Test("TabBarView and PaneTabStripView inline rename falls back without a window, commits or cancels, and cancels when edited tab is removed")
    func tabStripInlineRenameLifecycleAndTabRemovalCancellation() throws {
        // 1. TabBarView without a window triggers fallback sheet callback
        let detachedTabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.tabBarHeight))
        let t1 = WindowTab(customTitle: "Alpha", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let t2 = WindowTab(customTitle: "Beta", panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))])
        detachedTabBar.setTabs([t1, t2], activeID: t1.id)
        var fallbackTabID: UUID?
        detachedTabBar.onRequestRenameTab = { fallbackTabID = $0 }
        detachedTabBar.beginInlineRename(for: t1.id)
        #expect(fallbackTabID == t1.id)
        #expect(detachedTabBar.subviews.isEmpty)

        // 2. TabBarView attached to window creates inline field, commits on endInlineRename(commit: true), and cancels on tab removal
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.tabBarHeight))
        window.contentView?.addSubview(tabBar)
        tabBar.setTabs([t1, t2], activeID: t1.id)

        var renamedTab: (UUID, String?)?
        tabBar.onRenameTab = { id, title in renamedTab = (id, title) }
        tabBar.beginInlineRename(for: t1.id)
        let tabField = try #require(tabBar.subviews.first as? NSTextField)
        #expect(tabField.stringValue == "Alpha")
        tabField.stringValue = "Renamed Alpha"
        tabBar.endInlineRename(commit: true)
        #expect(tabBar.subviews.isEmpty)
        #expect(renamedTab?.0 == t1.id)
        #expect(renamedTab?.1 == "Renamed Alpha")

        // Removing the tab currently being edited cancels inline rename without committing
        renamedTab = nil
        tabBar.beginInlineRename(for: t2.id)
        #expect(tabBar.subviews.count == 1)
        tabBar.setTabs([t1], activeID: t1.id)
        #expect(tabBar.subviews.isEmpty)
        #expect(renamedTab == nil)

        // 3. PaneTabStripView parity: fallback without window + commit + cancel on tab removal
        let detachedStrip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        let p1 = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"), customTitle: "One")
        let p2 = PaneTabItem(currentURL: URL(fileURLWithPath: "/var"), customTitle: "Two")
        detachedStrip.update(tabs: [p1, p2], activeID: p1.id)
        var fallbackPaneTabID: UUID?
        detachedStrip.onRequestRenamePaneTab = { fallbackPaneTabID = $0 }
        detachedStrip.beginInlineRename(for: p1.id)
        #expect(fallbackPaneTabID == p1.id)
        #expect(detachedStrip.subviews.isEmpty)

        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        window.contentView?.addSubview(strip)
        strip.update(tabs: [p1, p2], activeID: p1.id)

        var renamedPaneTab: (UUID, String?)?
        strip.onRenamePaneTab = { id, title in renamedPaneTab = (id, title) }
        strip.beginInlineRename(for: p1.id)
        let paneField = try #require(strip.subviews.first as? NSTextField)
        #expect(paneField.stringValue == "One")
        paneField.stringValue = "Renamed One"
        strip.endInlineRename(commit: true)
        #expect(strip.subviews.isEmpty)
        #expect(renamedPaneTab?.0 == p1.id)
        #expect(renamedPaneTab?.1 == "Renamed One")

        renamedPaneTab = nil
        strip.beginInlineRename(for: p2.id)
        #expect(strip.subviews.count == 1)
        strip.update(tabs: [p1], activeID: p1.id)
        #expect(strip.subviews.isEmpty)
        #expect(renamedPaneTab == nil)
    }

    @Test("PaneTabStripView VoiceOver actions activate pane before tab callbacks and TabBarView exposes localized accessibilityTabs and reorder titles")
    func tabStripSharedAccessibilityAndLocalizedReorderMenu() throws {
        // 1. PaneTabStripView VoiceOver activation ordering
        let p1 = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"), customTitle: "Pane A")
        let p2 = PaneTabItem(currentURL: URL(fileURLWithPath: "/var"), customTitle: "Pane B")
        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        var events: [String] = []
        strip.onActivatePane = { events.append("activate") }
        strip.onSelectPaneTab = { _ in events.append("select") }
        strip.onClosePaneTab = { _ in events.append("close") }
        strip.onNewPaneTab = { events.append("new") }
        strip.update(tabs: [p1, p2], activeID: p1.id)

        let stripChildren = try #require(strip.accessibilityChildren() as? [GotooAccessibilityProxyElement])
        let stripRadios = stripChildren.filter { $0.accessibilityRole() == .radioButton }
        let stripButtons = stripChildren.filter { $0.accessibilityRole() == .button }

        #expect(stripRadios[1].accessibilityPerformPress() == true)
        #expect(events == ["activate", "select"])

        events.removeAll()
        let closePaneLabel = String(
            format: GotooL10n.text("paneTabStrip.a11y.closeTabFormat", defaultValue: "Close Pane Tab: %@"),
            "Pane B"
        )
        let closePaneBtn = try #require(stripButtons.first { $0.accessibilityLabel() == closePaneLabel })
        #expect(closePaneBtn.accessibilityPerformPress() == true)
        #expect(events == ["activate", "close"])

        events.removeAll()
        let newPaneLabel = GotooL10n.text("paneTabStrip.a11y.newTab", defaultValue: "New Tab in This Pane")
        let newPaneBtn = try #require(stripButtons.first { $0.accessibilityLabel() == newPaneLabel })
        #expect(newPaneBtn.accessibilityPerformPress() == true)
        #expect(events == ["activate", "new"])

        // 2. TabBarView localized accessibility label, accessibilityTabs, and localized reorder menu titles
        let t1 = WindowTab(customTitle: "Tab A", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let t2 = WindowTab(customTitle: "Tab B", panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))])
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.tabBarHeight))
        tabBar.setTabs([t1, t2], activeID: t1.id)

        #expect(tabBar.accessibilityLabel() == GotooL10n.text("tabBar.a11y.barLabel", defaultValue: "Tab Bar"))
        let axTabs = try #require(tabBar.accessibilityTabs() as? [GotooAccessibilityProxyElement])
        #expect(axTabs.count == 2)
        #expect(axTabs[0].accessibilityRole() == .radioButton)
        #expect(axTabs[0].accessibilitySubrole() == NSAccessibility.Subrole(rawValue: "AXTabButton"))
        #expect(axTabs[0].accessibilityLabel() == "Tab A")
        #expect(axTabs[1].accessibilityLabel() == "Tab B")

        let reorderMenu = tabBar.reorderMenu(forTabAt: 0)
        #expect(reorderMenu.items.count == 4)
        #expect(reorderMenu.items[0].title == GotooL10n.text("paneTabStrip.moveLeft", defaultValue: "Move Tab Left"))
        #expect(reorderMenu.items[1].title == GotooL10n.text("paneTabStrip.moveRight", defaultValue: "Move Tab Right"))
        #expect(reorderMenu.items[2].title == GotooL10n.text("paneTabStrip.moveToFirst", defaultValue: "Move to First"))
        #expect(reorderMenu.items[3].title == GotooL10n.text("paneTabStrip.moveToLast", defaultValue: "Move to Last"))
    }

    @Test("TabBarView and PaneTabStripView expose active inline rename field in accessibilityChildren and draw focus ring while editing")
    func inlineRenameAccessibilityChildrenAndFocusRing() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let expectedRenameLabel = GotooL10n.text("tabBar.inlineRename.a11y", defaultValue: "Rename Tab")

        // 1. TabBarView
        let t1 = WindowTab(customTitle: "Alpha", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let t2 = WindowTab(customTitle: "Beta", panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))])
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 60, width: 420, height: DesignTokens.tabBarHeight))
        window.contentView?.addSubview(tabBar)
        tabBar.setTabs([t1, t2], activeID: t1.id)

        #expect(tabBar.inlineRenameFocusRingRectForTesting == nil)
        tabBar.beginInlineRename(for: t1.id)

        let tabField = try #require(tabBar.subviews.first as? NSTextField)
        #expect(tabField.accessibilityLabel() == expectedRenameLabel)
        #expect(!tabBar.isKeyboardFocused)
        let expectedTabRing = try #require(tabBar.tabRectsForTesting.first).insetBy(dx: 0.5, dy: 0.5)
        #expect(tabBar.inlineRenameFocusRingRectForTesting == expectedTabRing)

        let tabChildren = try #require(tabBar.accessibilityChildren())
        let tab1ProxyIndex = try #require(
            tabChildren.firstIndex(where: {
                guard let proxy = $0 as? GotooAccessibilityProxyElement else { return false }
                return proxy.accessibilityRole() == .radioButton && proxy.accessibilityLabel() == "Alpha"
            })
        )
        let fieldIndex = try #require(tabChildren.firstIndex(where: { ($0 as? NSTextField) === tabField }))
        #expect(fieldIndex == tab1ProxyIndex + 1)

        tabBar.endInlineRename(commit: false)
        #expect(tabBar.inlineRenameFocusRingRectForTesting == nil)
        let tabChildrenAfter = try #require(tabBar.accessibilityChildren())
        let hasTextFieldAfterTabEnd = tabChildrenAfter.contains(where: { $0 is NSTextField })
        #expect(!hasTextFieldAfterTabEnd)

        // 2. PaneTabStripView
        let p1 = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"), customTitle: "Pane One")
        let p2 = PaneTabItem(currentURL: URL(fileURLWithPath: "/var"), customTitle: "Pane Two")
        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 10, width: 420, height: PaneTabStripView.preferredHeight))
        window.contentView?.addSubview(strip)
        strip.update(tabs: [p1, p2], activeID: p1.id)

        #expect(strip.inlineRenameFocusRingRectForTesting == nil)
        strip.beginInlineRename(for: p2.id)

        let paneField = try #require(strip.subviews.first as? NSTextField)
        #expect(paneField.accessibilityLabel() == expectedRenameLabel)
        #expect(!strip.isKeyboardFocused)
        let expectedPaneRing = try #require(strip.tabRectsForTesting.first(where: { $0.id == p2.id })?.rect).insetBy(dx: 0.5, dy: 0.5)
        #expect(strip.inlineRenameFocusRingRectForTesting == expectedPaneRing)

        let stripChildren = try #require(strip.accessibilityChildren())
        let pane2ProxyIndex = try #require(
            stripChildren.firstIndex(where: {
                guard let proxy = $0 as? GotooAccessibilityProxyElement else { return false }
                return proxy.accessibilityRole() == .radioButton && proxy.accessibilityLabel() == "Pane Two"
            })
        )
        let paneFieldIndex = try #require(stripChildren.firstIndex(where: { ($0 as? NSTextField) === paneField }))
        #expect(paneFieldIndex == pane2ProxyIndex + 1)

        strip.endInlineRename(commit: false)
        #expect(strip.inlineRenameFocusRingRectForTesting == nil)
        let stripChildrenAfter = try #require(strip.accessibilityChildren())
        let hasTextFieldAfterStripEnd = stripChildrenAfter.contains(where: { $0 is NSTextField })
        #expect(!hasTextFieldAfterStripEnd)
    }

    @Test("Inline rename restores first responder on commit and cancel, falls back to prior responder, and does not steal focus on blur")
    func inlineRenameFocusRestorationAndBlurBehavior() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let priorView = GotooFocusableView(frame: NSRect(x: 0, y: 120, width: 120, height: 28))
        let otherView = GotooFocusableView(frame: NSRect(x: 140, y: 120, width: 120, height: 28))
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 60, width: 420, height: DesignTokens.tabBarHeight))
        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 10, width: 420, height: PaneTabStripView.preferredHeight))
        window.contentView?.addSubview(priorView)
        window.contentView?.addSubview(otherView)
        window.contentView?.addSubview(tabBar)
        window.contentView?.addSubview(strip)

        let t1 = WindowTab(customTitle: "Alpha", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let t2 = WindowTab(customTitle: "Beta", panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))])
        tabBar.setTabs([t1, t2], activeID: t1.id)

        // 1. Return commits and restores focus to TabBarView
        var committedTab: (UUID, String?)?
        tabBar.onRenameTab = { id, title in committedTab = (id, title) }
        tabBar.beginInlineRename(for: t1.id)
        let tabField1 = try #require(tabBar.subviews.first as? NSTextField)
        tabField1.stringValue = "Committed Alpha"
        let editor1 = try #require(tabField1.currentEditor() as? NSTextView)
        let returnHandled = tabField1.delegate?.control?(
            tabField1,
            textView: editor1,
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        #expect(returnHandled == true)
        #expect(committedTab?.0 == t1.id)
        #expect(committedTab?.1 == "Committed Alpha")
        #expect(window.firstResponder === tabBar)

        // 2. Escape cancels and restores focus to TabBarView
        committedTab = nil
        tabBar.beginInlineRename(for: t2.id)
        let tabField2 = try #require(tabBar.subviews.first as? NSTextField)
        tabField2.stringValue = "Discarded Beta"
        let editor2 = try #require(tabField2.currentEditor() as? NSTextView)
        let escapeHandled = tabField2.delegate?.control?(
            tabField2,
            textView: editor2,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(escapeHandled == true)
        #expect(committedTab == nil)
        #expect(window.firstResponder === tabBar)

        // 3. Focusing another view during TabBarView inline rename commits without stealing focus
        committedTab = nil
        tabBar.beginInlineRename(for: t1.id)
        let tabField3 = try #require(tabBar.subviews.first as? NSTextField)
        tabField3.stringValue = "Blurred Alpha"
        #expect(window.makeFirstResponder(otherView))
        #expect(tabBar.subviews.isEmpty)
        #expect(committedTab?.0 == t1.id)
        #expect(committedTab?.1 == "Blurred Alpha")
        #expect(window.firstResponder === otherView)

        // 4. PaneTabStripView with 2 tabs restores focus to strip on Escape and does not steal focus on blur
        let p1 = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"), customTitle: "One")
        let p2 = PaneTabItem(currentURL: URL(fileURLWithPath: "/var"), customTitle: "Two")
        strip.update(tabs: [p1, p2], activeID: p1.id)

        var committedPaneTab: (UUID, String?)?
        strip.onRenamePaneTab = { id, title in committedPaneTab = (id, title) }
        strip.beginInlineRename(for: p1.id)
        let paneField1 = try #require(strip.subviews.first as? NSTextField)
        let paneEditor1 = try #require(paneField1.currentEditor() as? NSTextView)
        let paneEscapeHandled = paneField1.delegate?.control?(
            paneField1,
            textView: paneEditor1,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(paneEscapeHandled == true)
        #expect(committedPaneTab == nil)
        #expect(window.firstResponder === strip)

        strip.beginInlineRename(for: p1.id)
        let paneField2 = try #require(strip.subviews.first as? NSTextField)
        paneField2.stringValue = "Blurred One"
        #expect(window.makeFirstResponder(otherView))
        #expect(strip.subviews.isEmpty)
        #expect(committedPaneTab?.0 == p1.id)
        #expect(committedPaneTab?.1 == "Blurred One")
        #expect(window.firstResponder === otherView)

        // 5. Single pinned pane tab (strip not keyboard-focusable) falls back to captured prior responder
        let singlePinned = PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp"), customTitle: "Pinned", isPinned: true)
        strip.update(tabs: [singlePinned], activeID: singlePinned.id)
        #expect(!strip.isKeyboardFocusable)
        #expect(window.makeFirstResponder(priorView))
        strip.beginInlineRename(for: singlePinned.id)
        let pinnedField = try #require(strip.subviews.first as? NSTextField)
        let pinnedEditor = try #require(pinnedField.currentEditor() as? NSTextView)
        let pinnedEscapeHandled = pinnedField.delegate?.control?(
            pinnedField,
            textView: pinnedEditor,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(pinnedEscapeHandled == true)
        #expect(window.firstResponder === priorView)
    }

    @Test("TabBarView close button accessibility proxies report 24x24 pt hit rect matching closeHitRect(for:)")
    func tabBarCloseButtonAccessibilityFrameMatchesHitRect() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let t1 = WindowTab(customTitle: "Tab A", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let t2 = WindowTab(customTitle: "Tab B", panes: [PaneState(currentURL: URL(fileURLWithPath: "/var"))])
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 20, width: 420, height: DesignTokens.tabBarHeight))
        window.contentView?.addSubview(tabBar)
        tabBar.setTabs([t1, t2], activeID: t1.id)

        let children = try #require(tabBar.accessibilityChildren())
        let proxies = children.compactMap { $0 as? GotooAccessibilityProxyElement }
        let expectedLabels = [
            String(format: GotooL10n.text("tabBar.a11y.closeTabFormat", defaultValue: "Close Tab: %@"), "Tab A"),
            String(format: GotooL10n.text("tabBar.a11y.closeTabFormat", defaultValue: "Close Tab: %@"), "Tab B"),
        ]

        for (index, label) in expectedLabels.enumerated() {
            let closeProxy = try #require(proxies.first(where: { $0.accessibilityLabel() == label }))
            let expectedHitRect = try #require(tabBar.closeHitRectForTesting(at: index))
            #expect(closeProxy.localFrameProvider() == expectedHitRect)
            #expect(closeProxy.accessibilityFrame().size == NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget))
        }
    }

    @MainActor
    private final class RecordingAnnouncementPoster: AccessibilityAnnouncementPosting {
        var delivered: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            delivered.append((message, priority))
        }
    }

    @MainActor
    private final class ImmediateAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class NoOpWork: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return NoOpWork()
        }
    }

    @Test("Folder note controls enforce 24x24 pt minimum targets, visible focus rings, and hairline unfocused borders")
    func folderNotePointerTargetsFocusRingsAndHairlineBorders() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gotoo-note-a11y-targets-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let note = FolderNote(
            text: "Release readiness",
            color: .blue,
            checklist: [FolderNoteChecklistItem(text: "Sign app", isDone: false)]
        )
        _ = FileService.writeFolderNote(note, for: dir)

        // 1. PathBarView sizes folderNoteChip to at least 24 pt when bar height permits
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        pathBar.setURL(dir)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.isShowingFolderNoteChip)
        #expect(pathBar.folderNoteChipForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(pathBar.folderNoteChipForTesting.frame.width >= DesignTokens.minPointerTarget)

        // 2. StatusBarView preserves at least 24 pt height for folderNoteChip
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.statusBarHeight))
        statusBar.update(pane: PaneState(currentURL: dir), statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(!statusBar.folderNoteChipForTesting.isHidden)
        #expect(statusBar.visibleFolderNoteChipFrame.height >= DesignTokens.minPointerTarget)
        #expect(statusBar.visibleFolderNoteChipFrame.width >= DesignTokens.minPointerTarget)

        // 3. Popover removeButton and addItemButton enforce 24x24 pt targets and visible focus rings
        let controller = FolderNotePopoverController(folderURL: dir, note: note)
        _ = controller.view
        controller.selectModeForTesting(1)
        controller.view.layoutSubtreeIfNeeded()

        let addBtn = controller.addItemButtonForTesting
        #expect(addBtn.minimumTargetSize == NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget))
        #expect(addBtn.frame.width >= DesignTokens.minPointerTarget)
        #expect(addBtn.frame.height >= DesignTokens.minPointerTarget)
        #expect(controller.addItemFieldForTesting.focusRingType == .default)

        let row = try #require(controller.checklistRowControlsForTesting.first)
        #expect(row.removeButton.minimumTargetSize == NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget))
        #expect(row.removeButton.frame.width >= DesignTokens.minPointerTarget)
        #expect(row.removeButton.frame.height >= DesignTokens.minPointerTarget)
        #expect(row.textField.focusRingType == .default)

        // 4. Unfocused borders keep hairline stroke in default contrast mode (Guardrail #5)
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(controller.scrollViewForTesting.layer?.borderWidth == DesignTokens.strokeHairline)
            #expect(controller.checklistContainerForTesting.layer?.borderWidth == DesignTokens.strokeHairline)
        }
    }

    @Test("FolderNotePopoverController rebuilds key-view loop, hands off focus on row delete, and restores focus on popover close")
    func folderNoteKeyViewLoopRowDeleteFocusAndPopoverCloseRestoration() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let note = FolderNote(
            text: "",
            color: .green,
            checklist: [
                FolderNoteChecklistItem(text: "First task", isDone: false),
                FolderNoteChecklistItem(text: "Second task", isDone: false),
                FolderNoteChecklistItem(text: "Third task", isDone: false),
            ]
        )
        let controller = FolderNotePopoverController(folderURL: URL(fileURLWithPath: "/tmp"), note: note)
        window.contentView?.addSubview(controller.view)
        controller.view.layoutSubtreeIfNeeded()

        // Checklist mode key-view loop includes checklist controls and addItemField in order
        let checklistLoop = controller.rebuildKeyViewLoopForTesting()
        #expect(!checklistLoop.isEmpty)
        let initialRows = controller.checklistRowControlsForTesting
        #expect(initialRows.count == 3)
        let firstCheckIdx = try #require(checklistLoop.firstIndex(where: { $0 === initialRows[0].checkBox }))
        let firstFieldIdx = try #require(checklistLoop.firstIndex(where: { $0 === initialRows[0].textField }))
        let firstRemoveIdx = try #require(checklistLoop.firstIndex(where: { $0 === initialRows[0].removeButton }))
        let addFieldIdx = try #require(checklistLoop.firstIndex(where: { $0 === controller.addItemFieldForTesting }))
        #expect(firstCheckIdx < firstFieldIdx)
        #expect(firstFieldIdx < firstRemoveIdx)
        #expect(firstRemoveIdx < addFieldIdx)

        // Deleting first row moves first responder to the next row (now index 0: "Second task")
        controller.removeChecklistItemWithFocusForTesting(at: 0)
        let afterFirstDelete = controller.checklistRowControlsForTesting
        #expect(afterFirstDelete.count == 2)
        #expect(window.firstResponder === afterFirstDelete[0].checkBox)

        // Deleting last remaining item at tail moves first responder to previous row
        controller.removeChecklistItemWithFocusForTesting(at: 1)
        let afterTailDelete = controller.checklistRowControlsForTesting
        #expect(afterTailDelete.count == 1)
        #expect(window.firstResponder === afterTailDelete[0].checkBox)

        // Deleting final row moves first responder to addItemField (or its active field editor)
        controller.removeChecklistItemWithFocusForTesting(at: 0)
        #expect(controller.checklistRowControlsForTesting.isEmpty)
        let focusedAddField =
            (window.firstResponder === controller.addItemFieldForTesting)
            || ((window.firstResponder as? NSTextView)?.delegate as? NSTextField === controller.addItemFieldForTesting)
        #expect(focusedAddField)

        // Switching to Note mode rebuilds loop and excludes hidden checklist controls
        controller.selectModeForTesting(0)
        let noteLoop = controller.rebuildKeyViewLoopForTesting()
        let containsAddField = noteLoop.contains(where: { $0 === controller.addItemFieldForTesting })
        #expect(!containsAddField)

        // MainWindowController popover close focus restoration (visible anchor vs hidden/detached fallback)
        let wc = MainWindowController()
        let mainWin = try #require(wc.window)
        let visibleAnchor = FolderNoteChipButton(frame: NSRect(x: 10, y: 10, width: 120, height: 24))
        visibleAnchor.configure(note: note)
        mainWin.contentView?.addSubview(visibleAnchor)
        let otherView = GotooFocusableView(frame: NSRect(x: 150, y: 10, width: 80, height: 24))
        mainWin.contentView?.addSubview(otherView)
        #expect(mainWin.makeFirstResponder(otherView))

        wc.restoreFocusAfterFolderNotePopoverClose(anchorView: visibleAnchor)
        #expect(mainWin.firstResponder === visibleAnchor)

        // Hidden anchor falls back away from hidden view
        visibleAnchor.isHidden = true
        #expect(mainWin.makeFirstResponder(otherView))
        wc.restoreFocusAfterFolderNotePopoverClose(anchorView: visibleAnchor)
        #expect(mainWin.firstResponder !== visibleAnchor)

        // Detached anchor falls back cleanly without crashing
        let detachedAnchor = FolderNoteChipButton(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        detachedAnchor.configure(note: note)
        wc.restoreFocusAfterFolderNotePopoverClose(anchorView: detachedAnchor)
        #expect(mainWin.firstResponder !== detachedAnchor)
    }

    @Test("FolderNotePopoverController exposes swatch accessibilityValue, non-color indicator, dynamic row labels, and status announcements")
    func folderNoteSwatchesDynamicRowLabelsAndAnnouncements() throws {
        let poster = RecordingAnnouncementPoster()
        let scheduler = ImmediateAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        let note = FolderNote(
            text: "Deploy steps",
            color: .purple,
            checklist: [FolderNoteChecklistItem(text: "Run smoke suite", isDone: false)]
        )
        let controller = FolderNotePopoverController(folderURL: URL(fileURLWithPath: "/tmp"), note: note)
        controller.announcementService = service
        _ = controller.view

        // 1. Tint swatches expose localized accessibilityValue and distinct selected image
        let selectedValue = GotooL10n.text("folderNote.popover.swatchSelected", defaultValue: "Selected")
        let unselectedValue = GotooL10n.text("folderNote.popover.swatchUnselected", defaultValue: "Not selected")
        let swatches = controller.colorButtonsForTesting
        #expect(swatches.count == TabTintColor.allCases.count + 1)
        for swatch in swatches {
            if swatch.color == .purple {
                #expect(swatch.button.tagSelectionState == .on)
                #expect(swatch.button.accessibilityValue() as? String == selectedValue)
                #expect(swatch.button.image != nil)
            } else {
                #expect(swatch.button.tagSelectionState == .off)
                #expect(swatch.button.accessibilityValue() as? String == unselectedValue)
            }
        }

        // 2. Checklist row checkBox and removeButton include item text and update dynamically on edit (with empty fallback)
        controller.selectModeForTesting(1)
        let row = try #require(controller.checklistRowControlsForTesting.first)
        #expect(row.checkBox.accessibilityLabel()?.contains("Run smoke suite") == true)
        #expect(row.removeButton.accessibilityLabel()?.contains("Run smoke suite") == true)

        controller.editChecklistItemTextForTesting(at: 0, text: "Verify notarization")
        #expect(row.checkBox.accessibilityLabel()?.contains("Verify notarization") == true)
        #expect(row.removeButton.accessibilityLabel()?.contains("Verify notarization") == true)

        controller.editChecklistItemTextForTesting(at: 0, text: "   ")
        #expect(row.checkBox.accessibilityLabel() == GotooL10n.text("folderNote.popover.itemCheckEmptyA11y", defaultValue: "Toggle checklist item"))
        #expect(row.removeButton.accessibilityLabel() == GotooL10n.text("folderNote.popover.removeItemA11y", defaultValue: "Remove checklist item"))

        // 3. Status announcements fire with .medium priority on mode switch, add, toggle, remove, save, and clear
        poster.delivered.removeAll()
        controller.addChecklistItemForTesting("Tag release")
        controller.toggleChecklistItemForTesting(at: 1)
        controller.removeChecklistItemForTesting(at: 1)
        controller.selectModeForTesting(0)
        controller.commitSaveForTesting()
        controller.clearNoteForTesting()

        #expect(poster.delivered.count == 6)
        let allMedium = poster.delivered.allSatisfy { $0.priority == .medium }
        #expect(allMedium)
        #expect(poster.delivered[0].message.contains("Tag release"))
        #expect(poster.delivered[1].message.contains("Tag release"))
        #expect(poster.delivered[2].message.contains("Tag release"))
        #expect(poster.delivered[3].message == GotooL10n.text("folderNote.popover.announceModeNote", defaultValue: "Switched to Note mode"))
        #expect(poster.delivered[4].message == GotooL10n.text("folderNote.popover.announceSaved", defaultValue: "Folder note saved"))
        #expect(poster.delivered[5].message == GotooL10n.text("folderNote.popover.announceCleared", defaultValue: "Folder note cleared"))
    }

    @Test("FolderNoteChipButton progress pill meets WCAG 4.5:1 (standard) and 7.0:1 (increased contrast) across all tints and themes")
    func folderNoteChipProgressPillWCAGContrast() {
        let chip = FolderNoteChipButton(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        let colors: [TabTintColor?] = [nil] + TabTintColor.allCases.map { Optional($0) }

        for color in colors {
            for allDone in [false, true] {
                let item = FolderNoteChecklistItem(text: "Ship", isDone: allDone)
                chip.configure(note: FolderNote(text: "Release", color: color, checklist: [item]))

                for isDark in [false, true] {
                    let stdTheme = ResolvedTheme.resolve(preset: .classic, isDark: isDark, increasedContrast: false)
                    let stdColors = chip.resolvedProgressPillColors(for: stdTheme)
                    let stdBg = stdColors.background.composited(over: stdTheme.surfaceRaised)
                    #expect(
                        stdColors.foreground.wcagContrastRatio(over: stdBg) >= 4.5,
                        "Standard contrast < 4.5 (color=\(String(describing: color)), allDone=\(allDone), dark=\(isDark))"
                    )

                    let hcTheme = ResolvedTheme.resolve(preset: .classic, isDark: isDark, increasedContrast: true)
                    let hcColors = chip.resolvedProgressPillColors(for: hcTheme)
                    let hcBg = hcColors.background.composited(over: hcTheme.surfaceRaised)
                    #expect(
                        hcColors.foreground.wcagContrastRatio(over: hcBg) >= 7.0,
                        "Increased contrast < 7.0 (color=\(String(describing: color)), allDone=\(allDone), dark=\(isDark))"
                    )
                }
            }
        }
    }

    @Test("FolderNoteChipButton and FolderNotePopoverController conform to TextScaleResponsive and scale to 200% with screen clamping")
    func folderNote200PercentTextScalingAndCompactScreenClamping() {
        let prevScale = DesignTokens.activeTextScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let note = FolderNote(
            text: "Release checklist",
            color: .orange,
            checklist: [FolderNoteChecklistItem(text: "Verify signatures", isDone: false)]
        )

        AppState.shared.applyTextScale(1.0)
        let chip = FolderNoteChipButton(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        chip.configure(note: note)
        let pill1x = chip.progressPillFrame(in: NSRect(x: 0, y: 0, width: 240, height: 48))

        let popover = FolderNotePopoverController(folderURL: URL(fileURLWithPath: "/tmp"), note: note)
        popover.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 1440, height: 900)
        _ = popover.view
        let size1x = popover.preferredContentSize

        AppState.shared.applyTextScale(2.0)
        chip.applyTextScale()
        popover.applyTextScale()

        let pill2x = chip.progressPillFrame(in: NSRect(x: 0, y: 0, width: 320, height: 48))
        #expect(pill2x.height > pill1x.height)
        #expect(pill2x.width > pill1x.width)

        let size2x = popover.preferredContentSize
        #expect(size2x.width > size1x.width)
        #expect(size2x.height > size1x.height)

        // Compact screen clamps preferredContentSize and keeps footer Save button inside bounds without clipping
        let compactFrame = NSRect(x: 0, y: 0, width: 420, height: 360)
        popover.screenVisibleFrameOverrideForTesting = compactFrame
        popover.applyTextScale()
        #expect(popover.preferredContentSize.width <= compactFrame.width - 24)
        #expect(popover.preferredContentSize.height <= compactFrame.height - 24)
        popover.view.layoutSubtreeIfNeeded()
        #expect(popover.saveButtonForTesting.frame.minY >= 0)
        #expect(popover.saveButtonForTesting.frame.maxY <= popover.view.bounds.maxY)
        #expect(popover.saveButtonForTesting.frame.maxX <= popover.view.bounds.maxX)
    }
}
