import AppKit
import Foundation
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
}
