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

    // MARK: - View Options Accessibility, Focus Loop, and Text Scaling Regression Tests

    @MainActor
    private final class RecordedViewOptionsAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    @MainActor
    private final class MockViewOptionsAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedViewOptionsAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedViewOptionsAnnouncement(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class ManualViewOptionsScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(action: action)
            entries.append(entry)
            return entry
        }

        func flush() {
            let pending = entries
            entries.removeAll()
            for entry in pending where !entry.isCancelled {
                entry.action()
            }
        }
    }

    @MainActor
    @Test("ViewOptionsPanel associates labels with all dropdowns and slider and exposes readable slider value descriptions")
    func viewOptionsAccessibilityLabelsAndSliderValueDescriptions() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("a11y-labels")
        defer { try? FileManager.default.removeItem(at: dir) }

        let panelCtrl = ViewOptionsPanelController()
        defer { panelCtrl.close(restoreFocus: false) }

        #expect((panelCtrl.viewModePopUpForTesting.accessibilityTitleUIElement() as? NSObject) === panelCtrl.viewModeLabelForTesting)
        #expect(panelCtrl.viewModePopUpForTesting.accessibilityLabel() == panelCtrl.viewModeLabelForTesting.stringValue)

        #expect((panelCtrl.groupByPopUpForTesting.accessibilityTitleUIElement() as? NSObject) === panelCtrl.groupByLabelForTesting)
        #expect(panelCtrl.groupByPopUpForTesting.accessibilityLabel() == panelCtrl.groupByLabelForTesting.stringValue)

        #expect((panelCtrl.sortKeyPopUpForTesting.accessibilityTitleUIElement() as? NSObject) === panelCtrl.sortKeyLabelForTesting)
        #expect(panelCtrl.sortKeyPopUpForTesting.accessibilityLabel() == panelCtrl.sortKeyLabelForTesting.stringValue)

        #expect((panelCtrl.sortOrderPopUpForTesting.accessibilityTitleUIElement() as? NSObject) === panelCtrl.sortOrderLabelForTesting)
        #expect(panelCtrl.sortOrderPopUpForTesting.accessibilityLabel() == panelCtrl.sortOrderLabelForTesting.stringValue)

        let slider = panelCtrl.iconSizeSliderForTesting
        #expect((slider.accessibilityTitleUIElement() as? NSObject) === panelCtrl.iconSizeLabelForTesting)
        #expect(slider.accessibilityLabel() == panelCtrl.iconSizeLabelForTesting.stringValue)
        #expect(slider.accessibilityValueDescription() == "52 pt")

        var settings = UserSettings()
        settings.rememberFolderSort = true
        settings.updateFolderPreference(for: dir) { pref in
            pref.iconScaleLevel = 3
        }
        let pane = PaneState(currentURL: dir, viewMode: .icons)
        panelCtrl.sync(pane: pane, settings: settings)
        #expect(slider.accessibilityValueDescription() == "106 pt")

        // Changing slider value updates accessibilityValueDescription immediately
        var reportedLevel: Int?
        panelCtrl.onIconScaleLevelChanged = { reportedLevel = $0 }
        slider.integerValue = 4
        let action = try #require(slider.action)
        _ = NSApp.sendAction(action, to: slider.target, from: slider)
        #expect(reportedLevel == 4)
        #expect(slider.accessibilityValueDescription() == "128 pt")

        slider.integerValue = -2
        _ = NSApp.sendAction(action, to: slider.target, from: slider)
        #expect(reportedLevel == -2)
        #expect(slider.accessibilityValueDescription() == "40 pt")
    }

    @MainActor
    @Test("ViewOptionsPanel builds deterministic visual key-view loop with column checkboxes before footer buttons")
    func viewOptionsKeyViewLoopVisualOrder() throws {
        _ = NSApplication.shared
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }

        let dir = try makeTempDir("a11y-tab-order")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = UserSettings()
        settings.rememberFolderSort = true
        settings.updateFolderPreference(for: dir) { pref in
            pref.sortKey = .date
        }
        let pane = PaneState(currentURL: dir, viewMode: .list)

        let panelCtrl = ViewOptionsPanelController()
        defer { panelCtrl.close(restoreFocus: false) }
        panelCtrl.sync(pane: pane, settings: settings)

        let panel = panelCtrl.panelForTesting
        #expect(panel.autorecalculatesKeyViewLoop == false)
        #expect(panel.initialFirstResponder === panelCtrl.alwaysOpenCheckBoxForTesting)

        let focusable = GotooKeyViewLoop.focusableViews(in: panelCtrl.rootChromeViewForTesting)
        let sliderIdx = try #require(focusable.firstIndex(where: { $0 === panelCtrl.iconSizeSliderForTesting }))
        let calcSizesIdx = try #require(focusable.firstIndex(where: { $0 === panelCtrl.calculateAllSizesCheckBoxForTesting }))
        let resetIdx = try #require(focusable.firstIndex(where: { $0 === panelCtrl.resetFolderButtonForTesting }))
        let defaultsIdx = try #require(focusable.firstIndex(where: { $0 === panelCtrl.useAsDefaultsButtonForTesting }))

        let columnBoxes = panelCtrl.orderedColumnCheckBoxesForTesting
        #expect(columnBoxes.count == 10)
        for colBox in columnBoxes {
            let colIdx = try #require(focusable.firstIndex(where: { $0 === colBox }))
            #expect(colIdx > sliderIdx)
            #expect(colIdx < calcSizesIdx)
        }
        #expect(calcSizesIdx < resetIdx)
        #expect(resetIdx < defaultsIdx)

        // Verify nextKeyView chain closes cleanly into a loop
        for idx in focusable.indices {
            let expectedNext = focusable[(idx + 1) % focusable.count]
            #expect(focusable[idx].nextKeyView === expectedNext)
        }
    }

    @MainActor
    @Test("ViewOptionsPanel restores host focus on windowWillClose and skips restore after passive close")
    func viewOptionsWindowWillCloseFocusRestoration() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("a11y-focus-restore")
        defer { try? FileManager.default.removeItem(at: dir) }

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        let hostTextField = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        hostWindow.contentView?.addSubview(hostTextField)
        hostWindow.orderFront(nil)
        #expect(hostWindow.makeFirstResponder(hostTextField))
        defer { hostWindow.close() }

        let pane = PaneState(currentURL: dir, viewMode: .list)
        let settings = UserSettings()
        let panelCtrl = ViewOptionsPanelController()
        defer { panelCtrl.close(restoreFocus: false) }

        var visibilityEvents: [Bool] = []
        panelCtrl.onVisibilityChanged = { visibilityEvents.append($0) }

        panelCtrl.show(relativeTo: hostWindow, pane: pane, settings: settings)
        let accessiblePanel = try #require(panelCtrl.panelForTesting as? AccessibleFloatingPanel)
        #expect(accessiblePanel.savedHostWindowForTesting === hostWindow)

        // Move host firstResponder elsewhere before simulating titlebar close
        hostWindow.makeFirstResponder(nil)
        panelCtrl.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: accessiblePanel))
        #expect(accessiblePanel.savedHostWindowForTesting == nil)
        #expect(hostWindow.firstResponder === hostTextField || hostWindow.firstResponder === hostTextField.currentEditor())
        #expect(visibilityEvents.last == false)

        // Passive close(restoreFocus: false) clears saved host focus so windowWillClose does not restore
        panelCtrl.show(relativeTo: hostWindow, pane: pane, settings: settings)
        hostWindow.makeFirstResponder(nil)
        panelCtrl.close(restoreFocus: false)
        #expect(accessiblePanel.savedHostWindowForTesting == nil)
        panelCtrl.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: accessiblePanel))
        #expect(hostWindow.firstResponder !== hostTextField)
    }

    @MainActor
    @Test("ViewOptionsPanel enforces >= 24pt slider height, custom focus ring guard, resizability, and 200% text-scale layout")
    func viewOptionsSliderTargetSizeAndTextScaleLayout() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let dir = try makeTempDir("a11y-scale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let panelCtrl = ViewOptionsPanelController()
        defer { panelCtrl.close(restoreFocus: false) }

        let pane = PaneState(currentURL: dir, viewMode: .list)
        panelCtrl.sync(pane: pane, settings: UserSettings())

        let panel = panelCtrl.panelForTesting
        let slider = panelCtrl.iconSizeSliderForTesting
        #expect(panel.styleMask.contains(.resizable))
        #expect(slider.frame.height >= DesignTokens.minPointerTarget)
        #expect(slider.focusRingType == .none)
        #expect(panelCtrl.sliderDrawsFocusRingForTesting == false)

        let width100 = panel.frame.width
        let height100 = panel.frame.height
        let popupHeight100 = panelCtrl.viewModePopUpForTesting.frame.height
        let sliderHeight100 = slider.frame.height

        // Switch to 200% text scale and verify live scaling via GotooThemeRegistry / applyTextScale
        AppState.shared.applyTextScale(2.0)
        panelCtrl.applyTextScale()

        #expect(panel.frame.width > width100)
        #expect(panel.frame.height > height100)
        #expect(panelCtrl.viewModePopUpForTesting.frame.height > popupHeight100)
        #expect(slider.frame.height >= DesignTokens.minPointerTarget)
        #expect(slider.frame.height > sliderHeight100)
        #expect(panel.contentMinSize.width >= 312)
        #expect(panel.contentMinSize.height >= 518)

        // Verify panel stays within visibleFrame when a screen is available
        if let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            #expect(panel.frame.width <= visible.width + 1)
            #expect(panel.frame.height <= visible.height + 1)
        }

        // Verify controls remain horizontally contained and non-overlapping when not screen-clamped
        let rootBounds = panelCtrl.rootChromeViewForTesting.bounds
        #expect(panelCtrl.viewModePopUpForTesting.frame.maxX <= rootBounds.maxX)
        #expect(panelCtrl.useAsDefaultsButtonForTesting.frame.maxX <= rootBounds.maxX)
        #expect(panelCtrl.viewModePopUpForTesting.frame.maxY <= panelCtrl.alwaysOpenCheckBoxForTesting.frame.minY)
        #expect(panelCtrl.resetFolderButtonForTesting.frame.maxX <= panelCtrl.useAsDefaultsButtonForTesting.frame.minX)
    }

    @MainActor
    @Test("ViewOptionsPanel announces search read-only notice once when entering search mode while visible")
    func viewOptionsSearchModeAnnouncementEmission() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("a11y-search-announce")
        defer { try? FileManager.default.removeItem(at: dir) }

        let poster = MockViewOptionsAnnouncementPoster()
        let scheduler = ManualViewOptionsScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        let panelCtrl = ViewOptionsPanelController()
        panelCtrl.announcementService = service
        defer { panelCtrl.close(restoreFocus: false) }

        let settings = UserSettings()
        let normalPane = PaneState(currentURL: dir, viewMode: .list)
        var searchPane = PaneState(currentURL: dir, viewMode: .list)
        searchPane.isSearching = true

        // Syncing into search mode while panel is hidden must NOT announce
        panelCtrl.sync(pane: normalPane, settings: settings)
        panelCtrl.sync(pane: searchPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.isEmpty)

        // Show panel in normal mode, then transition into search mode -> announces at .medium priority
        panelCtrl.show(relativeTo: nil, pane: normalPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isVisible == true)
        #expect(poster.posted.isEmpty)

        panelCtrl.sync(pane: searchPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.count == 1)
        #expect(poster.posted.first?.message == panelCtrl.searchNoticeLabelForTesting.stringValue)
        #expect(poster.posted.first?.priority == .medium)

        // Repeated sync while already in search mode must NOT post duplicates
        panelCtrl.sync(pane: searchPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.count == 1)

        // Leaving search mode and re-entering while visible announces again
        panelCtrl.sync(pane: normalPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.count == 1)
        panelCtrl.sync(pane: searchPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.count == 2)
    }

    @Test("PaneState classifies custom virtual screens separately from browsable folder locations")
    func paneStateVirtualScreenAndFolderViewOptionsSupport() {
        let localPane = PaneState(currentURL: URL(fileURLWithPath: "/tmp/local-folder", isDirectory: true), viewMode: .list)
        #expect(localPane.isCustomVirtualScreen == false)
        #expect(localPane.supportsFolderViewOptions == true)

        var searchPane = localPane
        searchPane.isSearching = true
        #expect(searchPane.isCustomVirtualScreen == false)
        #expect(searchPane.supportsFolderViewOptions == false)

        var smartFolderPane = localPane
        smartFolderPane.activeSmartFolderID = UUID()
        #expect(smartFolderPane.isCustomVirtualScreen == false)
        #expect(smartFolderPane.supportsFolderViewOptions == false)

        let homePane = PaneState(currentURL: HomeLocationURL.startURL, viewMode: .list)
        #expect(homePane.isCustomVirtualScreen == true)
        #expect(homePane.supportsFolderViewOptions == false)

        let aboutMacPane = PaneState(currentURL: AboutMacLocationURL.overviewURL, viewMode: .list)
        #expect(aboutMacPane.isCustomVirtualScreen == true)
        #expect(aboutMacPane.supportsFolderViewOptions == false)

        let bookmarksPane = PaneState(currentURL: BookmarksLocationURL.allURL, viewMode: .list)
        #expect(bookmarksPane.isCustomVirtualScreen == true)
        #expect(bookmarksPane.supportsFolderViewOptions == false)

        let hubPane = PaneState(currentURL: ProjectHubLocationURL.make(hubID: UUID()), viewMode: .list)
        #expect(hubPane.isCustomVirtualScreen == true)
        #expect(hubPane.supportsFolderViewOptions == false)

        // Browsable non-file folder locations must continue supporting View Options
        let cloudPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root"),
            viewMode: .list
        )
        #expect(cloudPane.isCustomVirtualScreen == false)
        #expect(cloudPane.supportsFolderViewOptions == true)

        let archivePane = PaneState(
            currentURL: ArchiveLocationURL.make(archiveURL: URL(fileURLWithPath: "/tmp/sample.zip")),
            viewMode: .list
        )
        #expect(archivePane.isCustomVirtualScreen == false)
        #expect(archivePane.supportsFolderViewOptions == true)

        let remotePane = PaneState(
            currentURL: RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv/data"),
            viewMode: .list
        )
        #expect(remotePane.isCustomVirtualScreen == false)
        #expect(remotePane.supportsFolderViewOptions == true)
    }

    @MainActor
    @Test("ViewOptionsPanel renders localized titles, disabled controls, and read-only notices on virtual screens")
    func viewOptionsVirtualScreensReadOnlyAndAnnouncements() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("virtual-screen-panel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let poster = MockViewOptionsAnnouncementPoster()
        let scheduler = ManualViewOptionsScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        let panelCtrl = ViewOptionsPanelController()
        panelCtrl.announcementService = service
        defer { panelCtrl.close(restoreFocus: false) }

        let expectedHeader = GotooL10n.text("viewOptions.virtualScreenHeader", defaultValue: "Virtual Screen (Read-Only)")
        let expectedHint = GotooL10n.text(
            "viewOptions.virtualScreenReadOnlyHint",
            defaultValue: "Per-folder view options are unavailable on this screen."
        )
        let expectedSearchHint = GotooL10n.text(
            "viewOptions.searchReadOnlyHint",
            defaultValue: "Per-folder overrides are disabled while viewing search results."
        )

        var settings = UserSettings()
        settings.rememberFolderSort = true
        let normalPane = PaneState(currentURL: dir, viewMode: .list)
        let homePane = PaneState(currentURL: HomeLocationURL.startURL, viewMode: .list)
        let aboutMacPane = PaneState(currentURL: AboutMacLocationURL.overviewURL, viewMode: .list)
        let bookmarksPane = PaneState(currentURL: BookmarksLocationURL.allURL, viewMode: .list)
        let defaultHubPane = PaneState(currentURL: ProjectHubLocationURL.make(hubID: UUID()), viewMode: .list)
        var namedHubPane = PaneState(currentURL: ProjectHubLocationURL.make(hubID: UUID()), viewMode: .list)
        var customTab = namedHubPane.activePaneTab
        customTab.customTitle = "Release Workspace"
        namedHubPane.activePaneTab = customTab

        var searchPane = PaneState(currentURL: dir, viewMode: .list)
        searchPane.isSearching = true

        panelCtrl.show(relativeTo: nil, pane: normalPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isReadOnlyMode == false)
        #expect(poster.posted.isEmpty)

        // Transitioning from a normal folder to Home disables all controls and announces once
        panelCtrl.sync(pane: homePane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isSearchMode == false)
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.panelForTesting.title == HomeLocationURL.localizedTitle)
        #expect(panelCtrl.folderBadgeLabelForTesting.stringValue == expectedHeader)
        #expect(panelCtrl.searchNoticeLabelForTesting.isHidden == false)
        #expect(panelCtrl.searchNoticeLabelForTesting.stringValue == expectedHint)
        #expect(panelCtrl.alwaysOpenCheckBoxForTesting.isEnabled == false)
        #expect(panelCtrl.viewModePopUpForTesting.isEnabled == false)
        #expect(panelCtrl.groupByPopUpForTesting.isEnabled == false)
        #expect(panelCtrl.sortKeyPopUpForTesting.isEnabled == false)
        #expect(panelCtrl.sortOrderPopUpForTesting.isEnabled == false)
        #expect(panelCtrl.iconSizeSliderForTesting.isEnabled == false)
        #expect(panelCtrl.calculateAllSizesCheckBoxForTesting.isEnabled == false)
        #expect(panelCtrl.resetFolderButtonForTesting.isEnabled == false)
        #expect(panelCtrl.useAsDefaultsButtonForTesting.isEnabled == false)
        for colBox in panelCtrl.orderedColumnCheckBoxesForTesting {
            #expect(colBox.isEnabled == false)
        }
        #expect(poster.posted.count == 1)
        #expect(poster.posted.first?.message == expectedHint)
        #expect(poster.posted.first?.priority == .medium)

        // Switching to About This Mac updates title without emitting a duplicate announcement
        panelCtrl.sync(pane: aboutMacPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.panelForTesting.title == AboutMacLocationURL.localizedTitle)
        #expect(panelCtrl.folderBadgeLabelForTesting.stringValue == expectedHeader)
        #expect(panelCtrl.searchNoticeLabelForTesting.stringValue == expectedHint)
        #expect(poster.posted.count == 1)

        // Switching to Bookmarks uses localized Bookmarks title without duplicate announcements
        panelCtrl.sync(pane: bookmarksPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.panelForTesting.title == BookmarksLocationURL.localizedTitle)
        #expect(panelCtrl.folderBadgeLabelForTesting.stringValue == expectedHeader)
        #expect(poster.posted.count == 1)

        // Switching to Project Hub uses default localized title or custom hub title
        panelCtrl.sync(pane: defaultHubPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.panelForTesting.title == GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub"))
        #expect(panelCtrl.folderBadgeLabelForTesting.stringValue == expectedHeader)
        #expect(poster.posted.count == 1)

        panelCtrl.sync(pane: namedHubPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.panelForTesting.title == "Release Workspace")
        #expect(poster.posted.count == 1)

        // Switching directly between a virtual screen and search results updates notice copy without duplicate announcements
        panelCtrl.sync(pane: searchPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isSearchMode == true)
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.searchNoticeLabelForTesting.stringValue == expectedSearchHint)
        #expect(poster.posted.count == 1)

        panelCtrl.sync(pane: homePane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isSearchMode == false)
        #expect(panelCtrl.isReadOnlyMode == true)
        #expect(panelCtrl.searchNoticeLabelForTesting.stringValue == expectedHint)
        #expect(poster.posted.count == 1)

        // Leaving read-only mode to a normal folder and returning to a virtual screen announces again
        panelCtrl.sync(pane: normalPane, settings: settings)
        scheduler.flush()
        #expect(panelCtrl.isReadOnlyMode == false)
        #expect(panelCtrl.searchNoticeLabelForTesting.isHidden == true)

        panelCtrl.sync(pane: aboutMacPane, settings: settings)
        scheduler.flush()
        #expect(poster.posted.count == 2)
        #expect(poster.posted.last?.message == expectedHint)
    }

    @MainActor
    @Test("MainWindowController blocks View Options and sort preference mutations on custom virtual screens")
    func mainWindowControllerBlocksVirtualScreenViewOptionMutations() throws {
        _ = NSApplication.shared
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

        let virtualURLs: [URL] = [
            HomeLocationURL.startURL,
            AboutMacLocationURL.overviewURL,
            BookmarksLocationURL.allURL,
            ProjectHubLocationURL.make(hubID: UUID()),
        ]

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.hideViewOptionsPanel(restoreFocus: false)
            controller.terminalPanel.terminateSession()
            controller.close()
        }
        controller.bootstrap()

        let activePaneID = try #require(state.activePane?.id)

        for virtualURL in virtualURLs {
            state.updateSettings { s in
                s.rememberFolderSort = true
                s.defaultViewMode = .list
                s.defaultSortKey = .name
                s.defaultSortAscending = true
                s.defaultGroupBy = .none
                s.defaultIconScaleLevel = 0
                s.visibleListColumns = ["name", "size", "kind", "date"]
                s.calculateAllFolderSizes = false
                s.clearFolderSortPreference(for: virtualURL)
            }

            state.updatePane(id: activePaneID) { pane in
                pane.resetSearchState()
                pane.currentURL = virtualURL
                pane.viewMode = .icons
                pane.sortKey = .size
                pane.sortAscending = false
                pane.groupBy = .kind
            }

            controller.setAlwaysOpenInViewMode(true, paneID: activePaneID)
            controller.setFolderIconScaleLevel(3, paneID: activePaneID)
            controller.setFolderListColumnVisible("created", visible: true, paneID: activePaneID)
            controller.setFolderCalculateAllSizes(true, paneID: activePaneID)
            controller.sortBy(.date, paneID: activePaneID)
            controller.setGroupBy(.date, paneID: activePaneID)
            controller.applyActiveFolderViewOptionsAsDefaults()
            controller.resetFolderSortToDefault(paneID: activePaneID)

            #expect(state.settings.hasCustomSortPreference(for: virtualURL) == false)
            #expect(state.settings.defaultViewMode == .list)
            #expect(state.settings.defaultSortKey == .name)
            #expect(state.settings.defaultSortAscending == true)
            #expect(state.settings.defaultGroupBy == .none)
            #expect(state.settings.defaultIconScaleLevel == 0)
            #expect(state.settings.visibleListColumns == ["name", "size", "kind", "date"])
            #expect(state.settings.calculateAllFolderSizes == false)
            #expect(state.activePane?.viewMode == .icons)

            // Also verify global defaults are not overwritten when rememberFolderSort is disabled
            state.updateSettings { $0.rememberFolderSort = false }
            controller.setFolderIconScaleLevel(4, paneID: activePaneID)
            controller.setFolderListColumnVisible("tags", visible: true, paneID: activePaneID)
            controller.setFolderCalculateAllSizes(true, paneID: activePaneID)
            #expect(state.settings.defaultIconScaleLevel == 0)
            #expect(state.settings.visibleListColumns == ["name", "size", "kind", "date"])
            #expect(state.settings.calculateAllFolderSizes == false)
        }
    }
}
