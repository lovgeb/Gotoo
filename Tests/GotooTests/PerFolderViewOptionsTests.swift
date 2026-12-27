import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Per-Folder View Preferences & Command-J View Options Inspector Tests", .serialized)
struct PerFolderViewOptionsTests {

    private func makeTempDir(_ prefix: String = "gotoo-view-opts") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Legacy folderSortPreferences JSON decodes cleanly with nil new view fields")
    func legacyFolderSortPreferencesDecodeCleanly() throws {
        let legacyJSON = """
            {
                "rememberFolderSort": true,
                "folderSortPreferences": {
                    "/tmp/LegacyFolder": {
                        "sortKey": "name",
                        "sortAscending": true,
                        "groupBy": "kind"
                    }
                }
            }
            """
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        let url = URL(fileURLWithPath: "/tmp/LegacyFolder")
        let pref = decoded.resolvedSortPreference(for: url)
        #expect(pref.sortKey == .name)
        #expect(pref.sortAscending == true)
        #expect(pref.groupBy == .kind)
        #expect(pref.viewMode == nil)
        #expect(pref.alwaysOpenInViewMode == nil)
        #expect(pref.iconScaleLevel == nil)
        #expect(pref.visibleListColumns == nil)
        #expect(pref.calculateAllFolderSizes == nil)

        // Falls back to global settings until overridden
        #expect(decoded.resolvedViewMode(for: url) == decoded.defaultViewMode)
        #expect(decoded.resolvedIconScaleLevel(for: url) == decoded.defaultIconScaleLevel)
        #expect(decoded.resolvedVisibleListColumns(for: url) == decoded.visibleListColumns)
        #expect(decoded.resolvedCalculateAllFolderSizes(for: url) == decoded.calculateAllFolderSizes)
    }

    @Test("Extended FolderSortPreference fields round-trip through Codable and resolve per folder")
    func extendedFolderPreferenceRoundTripAndResolution() throws {
        var settings = UserSettings()
        settings.rememberFolderSort = true
        settings.defaultViewMode = .list
        settings.defaultIconScaleLevel = 0
        settings.visibleListColumns = ["name", "size", "kind", "date"]
        settings.calculateAllFolderSizes = false

        let pictures = URL(fileURLWithPath: "/tmp/TestPictures", isDirectory: true)
        let developer = URL(fileURLWithPath: "/tmp/TestDeveloper", isDirectory: true)

        let picPref = FolderSortPreference(
            sortKey: .date,
            sortAscending: false,
            groupBy: .none,
            viewMode: .icons,
            alwaysOpenInViewMode: true,
            iconScaleLevel: 3,
            visibleListColumns: ["name", "size"],
            calculateAllFolderSizes: false
        )
        let devPref = FolderSortPreference(
            sortKey: .name,
            sortAscending: true,
            groupBy: .kind,
            viewMode: .list,
            alwaysOpenInViewMode: true,
            iconScaleLevel: -1,
            visibleListColumns: ["name", "size", "date", "created", "dateAdded"],
            calculateAllFolderSizes: true
        )

        settings.setFolderSortPreference(picPref, for: pictures)
        settings.setFolderSortPreference(devPref, for: developer)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: data)

        #expect(decoded.resolvedSortPreference(for: pictures) == picPref)
        #expect(decoded.resolvedViewMode(for: pictures) == .icons)
        #expect(decoded.resolvedIconScaleLevel(for: pictures) == 3)
        #expect(decoded.resolvedVisibleListColumns(for: pictures) == ["name", "size"])
        #expect(decoded.resolvedCalculateAllFolderSizes(for: pictures) == false)

        #expect(decoded.resolvedSortPreference(for: developer) == devPref)
        #expect(decoded.resolvedViewMode(for: developer) == .list)
        #expect(decoded.resolvedIconScaleLevel(for: developer) == -1)
        #expect(decoded.resolvedVisibleListColumns(for: developer) == ["name", "size", "date", "created", "dateAdded"])
        #expect(decoded.resolvedCalculateAllFolderSizes(for: developer) == true)

        // When alwaysOpenInViewMode is explicitly false, resolvedViewMode falls back to global default
        var toggled = decoded
        toggled.updateFolderPreference(for: pictures) { pref in
            pref.alwaysOpenInViewMode = false
        }
        #expect(toggled.resolvedViewMode(for: pictures) == toggled.defaultViewMode)
        #expect(toggled.resolvedViewMode(for: pictures, fallback: .columns) == .columns)
    }

    @Test("SettingsStore enforces bounded LRU eviction and retains recently accessed folders")
    func boundedLRUEvictionRetainsRecentlyUsedFolders() {
        var settings = UserSettings()
        let folderA = URL(fileURLWithPath: "/tmp/lru-a", isDirectory: true)
        let folderB = URL(fileURLWithPath: "/tmp/lru-b", isDirectory: true)
        let folderC = URL(fileURLWithPath: "/tmp/lru-c", isDirectory: true)
        let folderD = URL(fileURLWithPath: "/tmp/lru-d", isDirectory: true)

        settings.setFolderSortPreference(FolderSortPreference(sortKey: .name), for: folderA, maxCount: 3)
        settings.setFolderSortPreference(FolderSortPreference(sortKey: .size), for: folderB, maxCount: 3)
        settings.setFolderSortPreference(FolderSortPreference(sortKey: .date), for: folderC, maxCount: 3)

        // Touch folderA so folderB becomes the least recently used entry
        settings.touchFolderPreferenceAccess(for: folderA)

        // Inserting folderD with maxCount 3 must evict folderB (not folderA)
        settings.setFolderSortPreference(FolderSortPreference(sortKey: .kind), for: folderD, maxCount: 3)

        #expect(settings.folderSortPreferences.count == 3)
        #expect(settings.hasCustomSortPreference(for: folderA) == true)
        #expect(settings.hasCustomSortPreference(for: folderB) == false)
        #expect(settings.hasCustomSortPreference(for: folderC) == true)
        #expect(settings.hasCustomSortPreference(for: folderD) == true)

        settings.clearAllFolderPreferences()
        #expect(settings.folderSortPreferences.isEmpty)
        #expect(settings.folderPreferenceLRUOrder.isEmpty)
    }

    @Test("ShortcutRegistry binds showViewOptions to Command-J in both presets with zero conflicts")
    func shortcutRegistryCommandJBinding() {
        let expected = KeyBinding(key: "j", modifiers: [.command])
        for preset in ShortcutPreset.allCases {
            let binding = ShortcutRegistry.defaultBinding(for: .showViewOptions, preset: preset)
            #expect(binding == expected)
            let conflict = ShortcutRegistry.findConflict(for: binding, excluding: .showViewOptions, preset: preset, custom: [:])
            #expect(conflict == nil)
        }
    }

    @MainActor
    @Test("FileIconsView syncs and persists per-folder iconScaleLevel and ignores search mode")
    func fileIconsViewPerFolderScalePersistence() throws {
        _ = NSApplication.shared
        let dirA = try makeTempDir("icons-a")
        let dirB = try makeTempDir("icons-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.rememberFolderSort = true
            s.defaultIconScaleLevel = 0
            s.clearFolderSortPreference(for: dirA)
            s.clearFolderSortPreference(for: dirB)
        }

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        iconsView.currentDirectory = dirA
        #expect(iconsView.iconScaleLevel == 0)

        #expect(iconsView.setIconScaleLevel(3) == true)
        #expect(state.settings.resolvedIconScaleLevel(for: dirA) == 3)

        // Switching to dirB resets to dirB's default (0)
        iconsView.currentDirectory = dirB
        #expect(iconsView.iconScaleLevel == 0)

        // Zooming in search results mode must NOT overwrite dirB's saved preference
        iconsView.isSearchResultsMode = true
        _ = iconsView.setIconScaleLevel(2)
        #expect(state.settings.hasCustomSortPreference(for: dirB) == false)

        // Switching back to dirA restores 3
        iconsView.isSearchResultsMode = false
        iconsView.currentDirectory = dirA
        #expect(iconsView.iconScaleLevel == 3)
    }

    @MainActor
    @Test("FileListView reads per-folder columns & folder sizes and keeps location visible in search results")
    func fileListViewPerFolderColumnsAndSearchGuardrail() throws {
        _ = NSApplication.shared
        let dirA = try makeTempDir("list-a")
        let dirB = try makeTempDir("list-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.rememberFolderSort = true
            s.autoCloseListColumns = false
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.calculateAllFolderSizes = false
            s.updateFolderPreference(for: dirA) { pref in
                pref.visibleListColumns = ["name", "size", "created", "tags"]
                pref.calculateAllFolderSizes = true
            }
            s.clearFolderSortPreference(for: dirB)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 960, height: 320))
        listView.currentDirectory = dirA
        listView.setSearchResultsMode(false)
        listView.refreshViewPreferencesFromSettings()

        let table = try #require(listView.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSTableView)
        let visibleIDsA = Set(table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue))
        #expect(visibleIDsA.contains("name"))
        #expect(visibleIDsA.contains("created"))
        #expect(visibleIDsA.contains("tags"))
        #expect(!visibleIDsA.contains("kind"))

        // Switch to uncustomized dirB -> falls back to global columns
        listView.currentDirectory = dirB
        listView.refreshViewPreferencesFromSettings()
        let visibleIDsB = Set(table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue))
        #expect(visibleIDsB.contains("name"))
        #expect(visibleIDsB.contains("kind"))
        #expect(!visibleIDsB.contains("tags"))

        // Search results mode forces "location" visible without overwriting dirB's preference
        listView.setSearchResultsMode(true)
        listView.refreshViewPreferencesFromSettings()
        let visibleIDsSearch = Set(table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue))
        #expect(visibleIDsSearch.contains("location"))
        #expect(state.settings.hasCustomSortPreference(for: dirB) == false)
    }

    @MainActor
    @Test("Navigating between customized folders and driving floating View Options panel updates live")
    func navigationAndViewOptionsPanelLiveFlow() throws {
        _ = NSApplication.shared
        let dirPics = try makeTempDir("pics")
        let dirDev = try makeTempDir("dev")
        defer {
            try? FileManager.default.removeItem(at: dirPics)
            try? FileManager.default.removeItem(at: dirDev)
        }

        let state = AppState.shared
        let prevSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = prevSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        state.updateSettings { s in
            s.rememberFolderSort = true
            s.defaultViewMode = .list
            s.defaultIconScaleLevel = 0
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.calculateAllFolderSizes = false
            s.clearFolderSortPreference(for: dirPics)
            s.clearFolderSortPreference(for: dirDev)
        }

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.hideViewOptionsPanel(restoreFocus: false)
            controller.terminalPanel.terminateSession()
            controller.close()
        }
        controller.bootstrap()

        // Navigate to dirPics and open View Options via Command-J action
        controller.navigateActivePane(to: dirPics)
        controller.toggleViewOptionsPanel()
        #expect(controller.isViewOptionsPanelVisible == true)

        let panelCtrl = try #require(controller.viewOptionsPanelForTesting)
        #expect(panelCtrl.trackedDirectoryURL?.standardizedFileURL == dirPics.standardizedFileURL)

        // Default contrast mode uses 0.5pt hairline borders on floating panel chrome and internal dividers
        if !state.resolvedTheme.isIncreasedContrast {
            #expect(panelCtrl.rootChromeViewForTesting.borderWidth == DesignTokens.strokeHairline)
            for divider in panelCtrl.dividersForTesting {
                #expect(divider.frame.height == DesignTokens.strokeHairline)
            }
        }

        // Customize dirPics: Icon view, Always open in Icon view, icon size 3
        controller.setViewMode(.icons)
        controller.setAlwaysOpenInViewMode(true)
        controller.setFolderIconScaleLevel(3)

        #expect(state.activePane?.viewMode == .icons)
        #expect(state.settings.resolvedViewMode(for: dirPics) == .icons)
        #expect(state.settings.resolvedIconScaleLevel(for: dirPics) == 3)
        #expect(panelCtrl.alwaysOpenCheckBoxForTesting.isChecked == true)
        #expect(panelCtrl.iconSizeSliderForTesting.integerValue == 3)

        // Navigate to uncustomized dirDev -> preserves active pane viewMode and updates panel title & controls live
        controller.navigateActivePane(to: dirDev)
        #expect(state.activePane?.viewMode == .icons)
        #expect(panelCtrl.trackedDirectoryURL?.standardizedFileURL == dirDev.standardizedFileURL)
        #expect(panelCtrl.panelForTesting.title == dirDev.lastPathComponent)

        // Switching to Columns and navigating to an uncustomized folder preserves Columns (no forced reset to defaultViewMode)
        controller.setViewMode(.columns)
        let dirNeutral = try makeTempDir("neutral")
        defer { try? FileManager.default.removeItem(at: dirNeutral) }
        controller.navigateActivePane(to: dirNeutral)
        #expect(state.activePane?.viewMode == .columns)

        // Navigate back to dirDev, switch to List view, and customize columns & folder sizes
        controller.navigateActivePane(to: dirDev)
        controller.setViewMode(.list)
        controller.setFolderListColumnVisible("created", visible: true)
        controller.setFolderCalculateAllSizes(true)
        #expect(state.settings.resolvedVisibleListColumns(for: dirDev).contains("created"))
        #expect(state.settings.resolvedCalculateAllFolderSizes(for: dirDev) == true)

        // Navigate back to dirPics -> restores Icon view & scale 3
        controller.navigateActivePane(to: dirPics)
        #expect(state.activePane?.viewMode == .icons)
        #expect(state.settings.resolvedIconScaleLevel(for: dirPics) == 3)

        // Reset dirPics to defaults removes its custom entry and restores global default viewMode
        controller.resetFolderSortToDefault()
        #expect(state.settings.hasCustomSortPreference(for: dirPics) == false)
        #expect(state.activePane?.viewMode == .list)

        // Navigate to dirDev and click "Use as Defaults" -> promotes dirDev settings to global defaults
        controller.navigateActivePane(to: dirDev)
        controller.applyActiveFolderViewOptionsAsDefaults()
        #expect(state.settings.visibleListColumns.contains("created"))
        #expect(state.settings.calculateAllFolderSizes == true)

        // Pressing Command-J again closes the panel
        controller.toggleViewOptionsPanel()
        #expect(controller.isViewOptionsPanelVisible == false)
    }

    @MainActor
    @Test("Background context menu keeps top level curated and exposes Show View Options in Sort By submenu")
    func backgroundContextMenuExposesShowViewOptionsInSortSubmenu() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("bg-menu")
        defer { try? FileManager.default.removeItem(at: dir) }

        let menuBuilder = FileContextMenu()
        var triggeredShowViewOptions = false
        menuBuilder.onAction = { action in
            if case .showViewOptions = action {
                triggeredShowViewOptions = true
            }
        }

        let bgMenu = menuBuilder.buildMenu(for: [], directory: dir, hasClipboard: false, hasOtherPane: false)
        let bgNonSep = bgMenu.items.filter { !$0.isSeparatorItem }
        #expect(bgNonSep.count <= 10)

        let showViewOptionsTitle = GotooL10n.text("contextMenu.showViewOptions", defaultValue: "Show View Options")
        #expect(!bgNonSep.map(\.title).contains(showViewOptionsTitle))

        let sortSub = try #require(
            bgMenu.items.first { $0.title == GotooL10n.text("contextMenu.sortBy", defaultValue: "Sort By") }?.submenu
        )
        let viewOptionsItem = try #require(sortSub.items.first { $0.title == showViewOptionsTitle })
        #expect(viewOptionsItem.isEnabled == true)
        #expect(viewOptionsItem.keyEquivalent == "j")
        #expect(viewOptionsItem.keyEquivalentModifierMask == [.command])

        let action = try #require(viewOptionsItem.action)
        _ = menuBuilder.perform(action, with: viewOptionsItem)
        #expect(triggeredShowViewOptions == true)
    }
}
