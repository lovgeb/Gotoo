import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Multi-Window Lifecycle, Per-Pane Tabs, and Persistence", .serialized)
@MainActor
struct MultiWindowAndPaneTabsTests {

    private func makeIsolatedState(name: String) -> AppState {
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

    @Test("AppDelegate keeps app running after last window closes and reopens a fresh window on Dock click")
    func lastWindowCloseKeepsAppRunningAndDockReopenCreatesWindow() {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let delegate = AppDelegate()
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)

        let reopened = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        #expect(reopened == true)
        #expect(!manager.allControllers.isEmpty)

        for ctrl in manager.allControllers {
            ctrl.window?.orderOut(nil)
            ctrl.window?.close()
            manager.unregister(ctrl)
        }
    }

    @Test("ShortcutRegistry registers closeWindow on Cmd+Shift+W with zero conflicts")
    func closeWindowShortcutRegisteredWithoutConflicts() {
        let binding = ShortcutRegistry.defaultBinding(for: .closeWindow)
        #expect(binding.keyEquivalent == "w")
        #expect(binding.modifierFlags == [.command, .shift])
        #expect(ShortcutRegistry.findConflict(for: binding, excluding: .closeWindow, custom: [:]) == nil)
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
    }

    @Test("Per-pane tabs isolate URL and history per pane without mutating sibling panes")
    func perPaneTabsIsolateSiblingPanes() throws {
        let state = makeIsolatedState(name: "pane-tabs-isolation")
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")

        state.addTab(url: dirA, activate: true)
        state.setActiveTabLayout(.vertical)

        let tab = try #require(state.activeTab)
        #expect(tab.visiblePanes.count == 2)
        let leftPaneID = tab.visiblePanes[0].id
        let rightPaneID = tab.visiblePanes[1].id

        state.updatePane(id: leftPaneID) { $0.currentURL = dirA }
        state.updatePane(id: rightPaneID) { $0.currentURL = dirB }

        let firstRightTabID = try #require(state.activeTab?.visiblePanes[1].activePaneTabID)
        let addedRightTab = try #require(state.addPaneTab(inPane: rightPaneID, url: dirC, activate: true))

        let afterAdd = try #require(state.activeTab)
        #expect(afterAdd.visiblePanes[0].currentURL == dirA)
        #expect(afterAdd.visiblePanes[0].paneTabs.count == 1)
        #expect(afterAdd.visiblePanes[1].currentURL == dirC)
        #expect(afterAdd.visiblePanes[1].paneTabs.count == 2)
        #expect(afterAdd.visiblePanes[1].activePaneTabID == addedRightTab.id)

        // Switching back to the first tab in the right pane leaves the left pane untouched
        #expect(state.selectPaneTab(id: firstRightTabID, inPane: rightPaneID) == true)
        let afterSwitch = try #require(state.activeTab)
        #expect(afterSwitch.visiblePanes[0].currentURL == dirA)
        #expect(afterSwitch.visiblePanes[1].currentURL == dirB)
        #expect(afterSwitch.visiblePanes[1].activePaneTabID == firstRightTabID)

        // Reordering tabs in the right pane
        #expect(state.movePaneTab(from: 0, to: 1, inPane: rightPaneID) == true)
        let afterMove = try #require(state.activeTab)
        #expect(afterMove.visiblePanes[1].paneTabs.map(\.id) == [addedRightTab.id, firstRightTabID])

        // Closing one tab in the right pane leaves 1 tab
        #expect(state.closePaneTab(id: addedRightTab.id, inPane: rightPaneID) == true)
        let afterClose = try #require(state.activeTab)
        #expect(afterClose.visiblePanes[1].paneTabs.count == 1)
        #expect(afterClose.visiblePanes[1].activePaneTabID == firstRightTabID)
        #expect(state.closePaneTab(id: firstRightTabID, inPane: rightPaneID) == false)
    }

    @Test("PaneTabStripView hides with one tab and appears above browserView with multiple tabs")
    func paneTabStripHidesForSingleTabAndShowsForMultiple() {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let tabA = PaneTabItem(currentURL: dirA)
        let tabB = PaneTabItem(currentURL: dirB)

        let singlePane = PaneState(currentURL: dirA, paneTabs: [tabA], activePaneTabID: tabA.id)
        let paneView = PaneView(paneID: singlePane.id)
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        paneView.configure(pane: singlePane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()

        #expect(paneView.paneTabStrip.isHidden == true)
        #expect(paneView.paneTabStrip.frame.height == 0)

        let multiPane = PaneState(currentURL: dirA, paneTabs: [tabA, tabB], activePaneTabID: tabB.id)
        paneView.configure(pane: multiPane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()

        #expect(paneView.paneTabStrip.isHidden == false)
        #expect(paneView.paneTabStrip.frame.height == PaneTabStripView.preferredHeight)
        #expect(paneView.paneTabStrip.renderedTabIDsForTesting == [tabA.id, tabB.id])
        #expect(paneView.paneTabStrip.renderedActiveTabIDForTesting == tabB.id)
        #expect(paneView.browserView.frame.maxY <= paneView.paneTabStrip.frame.minY + 0.5)
    }

    @Test("SavedWorkspaceTab decodes legacy JSON without paneTabs and round-trips per-pane tabs")
    func savedWorkspaceTabBackwardCompatibleDecodingAndRoundTrip() throws {
        let legacyJSON = """
            {
              "layout": "vertical",
              "panePaths": ["/tmp", "/var"],
              "customTitle": "Legacy Tab",
              "viewModes": ["list", "icons"],
              "isPinned": true,
              "syncBrowsing": false,
              "activePaneIndex": 1
            }
            """
        let decodedLegacy = try JSONDecoder().decode(SavedWorkspaceTab.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.layout == .vertical)
        #expect(decodedLegacy.panePaths == ["/tmp", "/var"])
        #expect(decodedLegacy.paneTabs == nil)
        #expect(decodedLegacy.activePaneTabIndices == nil)

        let withPaneTabs = SavedWorkspaceTab(
            layout: .vertical,
            panePaths: ["/tmp", "/Applications"],
            customTitle: "Dual Pane",
            viewModes: [.list, .columns],
            isPinned: false,
            syncBrowsing: false,
            activePaneIndex: 1,
            paneTabs: [
                [SavedPaneTab(path: "/tmp")],
                [SavedPaneTab(path: "/var"), SavedPaneTab(path: "/Applications", customTitle: "Apps")],
            ],
            activePaneTabIndices: [0, 1]
        )
        let encoded = try JSONEncoder().encode(withPaneTabs)
        let decodedModern = try JSONDecoder().decode(SavedWorkspaceTab.self, from: encoded)
        #expect(decodedModern == withPaneTabs)
        #expect(decodedModern.paneTabs?[1].count == 2)
        #expect(decodedModern.activePaneTabIndices == [0, 1])
    }

    @Test("SavedPaneTab decodes legacy JSON without isPinned/isLocked and workspace round-trips single-tab pinned/locked panes")
    func savedPaneTabPinLockDecodingAndWorkspaceRoundTrip() throws {
        let legacyPaneTabJSON = """
            {
              "path": "/tmp",
              "customTitle": "Temp"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(SavedPaneTab.self, from: Data(legacyPaneTabJSON.utf8))
        #expect(decodedLegacy.path == "/tmp")
        #expect(decodedLegacy.customTitle == "Temp")
        #expect(decodedLegacy.isPinned == false)
        #expect(decodedLegacy.isLocked == false)

        let state = makeIsolatedState(name: "pane-tab-pin-lock-roundtrip")
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        state.addTab(url: dirA, activate: true)
        state.setActiveTabLayout(.vertical)

        let tab = try #require(state.activeTab)
        let leftPaneID = tab.visiblePanes[0].id
        let rightPaneID = tab.visiblePanes[1].id
        state.updatePane(id: rightPaneID) { $0.currentURL = dirB }

        let leftTabID = try #require(state.activeTab?.visiblePanes[0].activePaneTabID)
        let rightTabID = try #require(state.activeTab?.visiblePanes[1].activePaneTabID)

        // Single-tab panes: pin left, lock right
        #expect(state.togglePinPaneTab(id: leftTabID, inPane: leftPaneID) == true)
        #expect(state.toggleLockPaneTab(id: rightTabID, inPane: rightPaneID) == true)

        let snapshot = state.currentWorkspaceTabsSnapshot()
        let savedTab = try #require(snapshot.first)
        let savedPaneTabs = try #require(savedTab.paneTabs)
        #expect(savedPaneTabs.count == 2)
        #expect(savedPaneTabs[0].count == 1)
        #expect(savedPaneTabs[0][0].isPinned == true)
        #expect(savedPaneTabs[0][0].isLocked == false)
        #expect(savedPaneTabs[1].count == 1)
        #expect(savedPaneTabs[1][0].isPinned == false)
        #expect(savedPaneTabs[1][0].isLocked == true)

        let savedWorkspace = try #require(state.saveCurrentWorkspace(name: "PinnedLockedWS"))
        // Mutate current state to a different tab and then restore the workspace
        state.addTab(url: URL(fileURLWithPath: "/Applications"), activate: true)
        let restored = state.activateWorkspace(id: savedWorkspace.id)
        #expect(restored != nil)

        let restoredTab = try #require(state.activeTab)
        #expect(restoredTab.visiblePanes.count == 2)
        #expect(restoredTab.visiblePanes[0].paneTabs.count == 1)
        #expect(restoredTab.visiblePanes[0].paneTabs[0].isPinned == true)
        #expect(restoredTab.visiblePanes[0].paneTabs[0].isLocked == false)
        #expect(restoredTab.visiblePanes[1].paneTabs.count == 1)
        #expect(restoredTab.visiblePanes[1].paneTabs[0].isPinned == false)
        #expect(restoredTab.visiblePanes[1].paneTabs[0].isLocked == true)
    }

    @Test("Pin grouping, boundary reorder guard, duplicate, and close protection work across single and bulk pane-tab actions")
    func paneTabPinLockGroupingBoundaryAndCloseProtection() throws {
        let state = makeIsolatedState(name: "pane-tab-pin-lock-protection")
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let dirD = URL(fileURLWithPath: "/Library")

        state.addTab(url: dirA, activate: true)
        let paneID = try #require(state.activeTab?.visiblePanes.first?.id)
        let tabA = try #require(state.activeTab?.visiblePanes.first?.paneTabs.first?.id)
        let tabB = try #require(state.addPaneTab(inPane: paneID, url: dirB, activate: true)).id
        let tabC = try #require(state.addPaneTab(inPane: paneID, url: dirC, activate: true)).id
        let tabD = try #require(state.addPaneTab(inPane: paneID, url: dirD, activate: true)).id

        // Pin tabC -> moves to index 0 (leftmost pinned cluster)
        #expect(state.togglePinPaneTab(id: tabC, inPane: paneID) == true)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, tabA, tabB, tabD])

        // Lock tabB (remains unpinned at index 2)
        #expect(state.toggleLockPaneTab(id: tabB, inPane: paneID) == true)

        // Cannot reorder across pinned/unpinned boundary
        #expect(state.movePaneTab(from: 0, to: 1, inPane: paneID) == false)
        #expect(state.movePaneTab(from: 1, to: 0, inPane: paneID) == false)
        // Can reorder within unpinned cluster
        #expect(state.movePaneTab(from: 1, to: 2, inPane: paneID) == true)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, tabB, tabA, tabD])

        // Single close refuses pinned and locked tabs
        #expect(state.closePaneTab(id: tabC, inPane: paneID) == false)
        #expect(state.closePaneTab(id: tabB, inPane: paneID) == false)

        // Duplicate pinned tab creates an unlocked, unpinned copy after the pinned cluster
        let dupOfC = try #require(state.duplicatePaneTab(id: tabC, inPane: paneID, activate: false))
        #expect(dupOfC.isPinned == false)
        #expect(dupOfC.isLocked == false)
        #expect(dupOfC.currentURL == dirC)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, dupOfC.id, tabB, tabA, tabD])

        // Close tabs to right of tabC closes dupOfC, tabA, tabD while preserving locked tabB
        #expect(state.closePaneTabsToRight(of: tabC, inPane: paneID) == true)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, tabB])

        // Close others from tabC also preserves locked tabB
        #expect(state.closeOtherPaneTabs(keeping: tabC, inPane: paneID) == false)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, tabB])

        // MainWindowController.closeCurrentPaneOrTab() refuses to close protected active pane tab
        let controller = MainWindowController(state: state)
        defer {
            controller.window?.orderOut(nil)
            controller.window?.close()
        }
        #expect(state.selectPaneTab(id: tabC, inPane: paneID) == true)
        controller.closeCurrentPaneOrTab()
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabC, tabB])

        // Unpin tabC -> moves after pinned group (index 0 since no other pinned tabs), now closable
        #expect(state.togglePinPaneTab(id: tabC, inPane: paneID) == true)
        #expect(state.closePaneTab(id: tabC, inPane: paneID) == true)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabB])

        // With only locked tabB left, Cmd+W must not close the pane/tab
        controller.closeCurrentPaneOrTab()
        #expect(state.tabs.count == 1)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [tabB])
    }

    @Test("Navigating a locked pane tab opens the target directory in a new unlocked tab while keeping the anchor unchanged")
    func lockedPaneTabNavigationSpawnsNewUnlockedTab() throws {
        let state = makeIsolatedState(name: "locked-pane-tab-nav")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gotoo-locked-nav-\(UUID().uuidString)", isDirectory: true)
        let dirA = root.appendingPathComponent("Alpha", isDirectory: true)
        let dirB = root.appendingPathComponent("Beta", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        state.addTab(url: dirA, activate: true)
        let paneID = try #require(state.activeTab?.visiblePanes.first?.id)
        let lockedTabID = try #require(state.activeTab?.visiblePanes.first?.activePaneTabID)
        #expect(state.toggleLockPaneTab(id: lockedTabID, inPane: paneID) == true)

        let controller = MainWindowController(state: state)
        defer {
            controller.window?.orderOut(nil)
            controller.window?.close()
        }

        // Navigating to the same anchor URL does not spawn an extra tab
        controller.navigatePane(paneID, to: dirA, recordHistory: false)
        #expect(state.activeTab?.visiblePanes.first?.paneTabs.count == 1)
        #expect(state.activeTab?.visiblePanes.first?.activePaneTabID == lockedTabID)

        // Navigating to a different directory spawns a new unlocked tab while keeping lockedTabID at dirA
        controller.navigatePane(paneID, to: dirB, recordHistory: true)
        let pane = try #require(state.activeTab?.visiblePanes.first)
        #expect(pane.paneTabs.count == 2)
        let anchorTab = try #require(pane.paneTabs.first(where: { $0.id == lockedTabID }))
        #expect(anchorTab.isLocked == true)
        #expect(anchorTab.currentURL.standardizedFileURL.path == dirA.standardizedFileURL.path)

        let spawnedTab = pane.activePaneTab
        #expect(spawnedTab.id != lockedTabID)
        #expect(spawnedTab.isLocked == false)
        #expect(spawnedTab.isPinned == false)
        #expect(spawnedTab.currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)
    }

    @Test("PaneTabStripView stays visible for a single pinned or locked tab and builds parity context menu items")
    func paneTabStripVisibilityAndContextMenuParity() throws {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")

        let pinnedTab = PaneTabItem(currentURL: dirA, isPinned: true)
        let lockedTab = PaneTabItem(currentURL: dirA, isLocked: true)
        let plainTab = PaneTabItem(currentURL: dirB)

        let paneView = PaneView(paneID: UUID())
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)

        // Single pinned tab shows strip
        let singlePinnedPane = PaneState(currentURL: dirA, paneTabs: [pinnedTab], activePaneTabID: pinnedTab.id)
        paneView.configure(pane: singlePinnedPane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()
        #expect(paneView.paneTabStrip.isHidden == false)
        #expect(paneView.paneTabStrip.frame.height == PaneTabStripView.preferredHeight)

        // Single locked tab shows strip
        let singleLockedPane = PaneState(currentURL: dirA, paneTabs: [lockedTab], activePaneTabID: lockedTab.id)
        paneView.configure(pane: singleLockedPane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()
        #expect(paneView.paneTabStrip.isHidden == false)
        #expect(paneView.paneTabStrip.frame.height == PaneTabStripView.preferredHeight)

        // Context menu parity for a pinned tab alongside a plain tab
        let multiPane = PaneState(currentURL: dirA, paneTabs: [pinnedTab, plainTab], activePaneTabID: pinnedTab.id)
        paneView.configure(pane: multiPane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        let menu = paneView.paneTabStrip.buildContextMenu(for: pinnedTab)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        let expectedTitles = [
            GotooL10n.text("paneTab.menu.newTab", defaultValue: "New Tab in Pane", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.duplicate", defaultValue: "Duplicate Tab", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.unpin", defaultValue: "Unpin Tab", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.lock", defaultValue: "Lock Tab", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.detachToNewWindow", defaultValue: "Detach to New Window", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.close", defaultValue: "Close Tab", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.closeOthers", defaultValue: "Close Other Tabs", comment: "Context menu item"),
            GotooL10n.text("paneTab.menu.closeToRight", defaultValue: "Close Tabs to the Right", comment: "Context menu item"),
        ]
        for title in expectedTitles {
            #expect(titles.contains(title))
        }

        // Protected tab disables Close Tab, while Close Others and Close Tabs to Right remain enabled for plainTab
        let closeTitle = GotooL10n.text("paneTab.menu.close", defaultValue: "Close Tab", comment: "Context menu item")
        let closeOthersTitle = GotooL10n.text("paneTab.menu.closeOthers", defaultValue: "Close Other Tabs", comment: "Context menu item")
        let closeToRightTitle = GotooL10n.text("paneTab.menu.closeToRight", defaultValue: "Close Tabs to the Right", comment: "Context menu item")
        #expect(menu.items.first(where: { $0.title == closeTitle })?.isEnabled == false)
        #expect(menu.items.first(where: { $0.title == closeOthersTitle })?.isEnabled == true)
        #expect(menu.items.first(where: { $0.title == closeToRightTitle })?.isEnabled == true)
    }

    @Test("TabDragCoordinator supports pane-tab drag across sibling strips, split edge, window tab promotion, new window tear-off, and cancel")
    func paneTabDragCoordinatorTransferSplitPromoteDetachAndCancel() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let state = makeIsolatedState(name: "pane-tab-drag-coordinator")
        defer { state.detachFromSharedParent() }

        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let dirD = URL(fileURLWithPath: "/Library")

        let winTab = state.addTab(url: dirA, activate: true)
        _ = state.addTab(url: dirA, activate: false)
        state.setActiveTabLayout(.vertical)
        let initialTab = try #require(state.activeTab)
        let leftPaneID = initialTab.visiblePanes[0].id
        let rightPaneID = initialTab.visiblePanes[1].id

        state.updatePane(id: rightPaneID) { $0.currentURL = dirB }
        let leftSecondTab = try #require(state.addPaneTab(inPane: leftPaneID, url: dirC, activate: true))
        _ = try #require(state.addPaneTab(inPane: rightPaneID, url: dirD, activate: true))

        let controller = MainWindowController(state: state)
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 640), display: false)
        controller.applyInitialSplitPositions()
        let syncedTab = try #require(state.activeTab)
        controller.workspaceGrid.sync(tab: syncedTab, alwaysShowHeaders: true, hasSidebar: true, hasPreview: false)
        window.layoutIfNeeded()
        window.orderBack(nil)
        manager.register(controller)

        defer {
            TabDragCoordinator.shared.cancelDrag()
            for wc in manager.allControllers where wc !== controller {
                wc.window?.orderOut(nil)
                wc.window?.close()
                manager.unregister(wc)
                wc.state.detachFromSharedParent()
            }
            window.orderOut(nil)
            window.close()
            manager.unregister(controller)
        }

        let leftPaneView = try #require(controller.workspaceGrid.paneView(for: leftPaneID))
        let rightPaneView = try #require(controller.workspaceGrid.paneView(for: rightPaneID))
        let leftStripRectInWin = leftPaneView.paneTabStrip.convert(leftPaneView.paneTabStrip.bounds, to: nil)
        let startWinPt = NSPoint(x: leftStripRectInWin.midX, y: leftStripRectInWin.midY)
        let startScreenPt = window.convertPoint(toScreen: startWinPt)

        // 1. Hover sibling right strip -> resolves .paneTabStrip, then cancelDrag restores untouched state
        TabDragCoordinator.shared.beginPaneTabDrag(
            paneTab: leftSecondTab,
            paneID: leftPaneID,
            windowTabID: winTab.id,
            sourceStrip: leftPaneView.paneTabStrip,
            sourceState: state,
            tabRectInWindow: leftStripRectInWin,
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        #expect(TabDragCoordinator.shared.isDragging)

        let rightStripWinPt = rightPaneView.paneTabStrip.convert(
            NSPoint(x: rightPaneView.paneTabStrip.bounds.midX, y: rightPaneView.paneTabStrip.bounds.midY),
            to: nil
        )
        let rightStripScreenPt = window.convertPoint(toScreen: rightStripWinPt)
        TabDragCoordinator.shared.updateDrag(atScreenPoint: rightStripScreenPt)
        if case .paneTabStrip(_, let targetPaneID, _) = TabDragCoordinator.shared.currentDestinationForTesting {
            #expect(targetPaneID == rightPaneID)
        } else {
            Issue.record("Expected .paneTabStrip over sibling pane tab strip")
        }

        TabDragCoordinator.shared.cancelDrag()
        #expect(!TabDragCoordinator.shared.isDragging)
        #expect(state.activeTab?.visiblePanes[0].paneTabs.count == 2)
        #expect(state.activeTab?.visiblePanes[1].paneTabs.count == 2)

        // 2. Drop onto sibling right strip -> transfers pane tab from left to right
        TabDragCoordinator.shared.beginPaneTabDrag(
            paneTab: leftSecondTab,
            paneID: leftPaneID,
            windowTabID: winTab.id,
            sourceStrip: leftPaneView.paneTabStrip,
            sourceState: state,
            tabRectInWindow: leftStripRectInWin,
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        TabDragCoordinator.shared.endDrag(atScreenPoint: rightStripScreenPt)
        #expect(state.activeTab?.visiblePanes[0].paneTabs.count == 1)
        #expect(state.activeTab?.visiblePanes[1].paneTabs.count == 3)
        #expect(state.activeTab?.visiblePanes[1].paneTabs.contains(where: { $0.id == leftSecondTab.id }) == true)

        // 3. Promote a pane tab from right pane to TabBarView -> creates a new window tab
        let updatedRightPaneView = try #require(controller.workspaceGrid.paneView(for: rightPaneID))
        let rightStripWinRect = updatedRightPaneView.paneTabStrip.convert(updatedRightPaneView.paneTabStrip.bounds, to: nil)
        let tabBarWinPt = controller.tabBarView.convert(
            NSPoint(x: controller.tabBarView.bounds.midX, y: controller.tabBarView.bounds.midY),
            to: nil
        )
        let tabBarScreenPt = window.convertPoint(toScreen: tabBarWinPt)
        TabDragCoordinator.shared.beginPaneTabDrag(
            paneTab: leftSecondTab,
            paneID: rightPaneID,
            windowTabID: winTab.id,
            sourceStrip: updatedRightPaneView.paneTabStrip,
            sourceState: state,
            tabRectInWindow: rightStripWinRect,
            windowPoint: rightStripWinPt,
            screenPoint: rightStripScreenPt,
            sourceController: controller
        )
        TabDragCoordinator.shared.updateDrag(atScreenPoint: tabBarScreenPt)
        if case .tabBar = TabDragCoordinator.shared.currentDestinationForTesting {
            // ok
        } else {
            Issue.record("Expected .tabBar when dragging pane tab over TabBarView")
        }
        TabDragCoordinator.shared.endDrag(atScreenPoint: tabBarScreenPt)
        #expect(state.tabs.count == 3)
        #expect(state.activeTab?.currentURL == dirC)

        // Switch back to original tab and tear off a pane tab outside window frame -> opens second window
        state.selectTab(id: winTab.id)
        let tabAfterReturn = try #require(state.activeTab)
        controller.workspaceGrid.sync(tab: tabAfterReturn, alwaysShowHeaders: true, hasSidebar: true, hasPreview: false)
        window.layoutIfNeeded()
        let rightPaneAgain = try #require(state.activeTab?.visiblePanes.first(where: { $0.id == rightPaneID }))
        let tearOffTab = try #require(rightPaneAgain.paneTabs.last)
        let rightPaneViewAgain = try #require(controller.workspaceGrid.paneView(for: rightPaneID))
        let outsideScreenPt = NSPoint(x: window.frame.maxX + 120, y: window.frame.midY)

        TabDragCoordinator.shared.beginPaneTabDrag(
            paneTab: tearOffTab,
            paneID: rightPaneID,
            windowTabID: winTab.id,
            sourceStrip: rightPaneViewAgain.paneTabStrip,
            sourceState: state,
            tabRectInWindow: rightPaneViewAgain.paneTabStrip.convert(rightPaneViewAgain.paneTabStrip.bounds, to: nil),
            windowPoint: rightStripWinPt,
            screenPoint: rightStripScreenPt,
            sourceController: controller
        )
        TabDragCoordinator.shared.updateDrag(atScreenPoint: outsideScreenPt)
        if case .newWindow = TabDragCoordinator.shared.currentDestinationForTesting {
            // ok
        } else {
            Issue.record("Expected .newWindow when dragging pane tab outside window frame")
        }
        TabDragCoordinator.shared.endDrag(atScreenPoint: outsideScreenPt)
        #expect(manager.allControllers.count == 2)
        #expect(state.tabs.first(where: { $0.id == winTab.id })?.visiblePanes.first(where: { $0.id == rightPaneID })?.paneTabs.count == 1)
    }

    @Test("ShortcutRegistry registers pane-tab and workspace shortcuts without conflicts and MainWindowController switches workspaces")
    func shortcutRegistryAndWorkspaceShortcutsIntegration() throws {
        let newActions: [ShortcutActionID] = [
            .togglePinPaneTab,
            .toggleLockPaneTab,
            .duplicatePaneTab,
            .previousWorkspace,
            .nextWorkspace,
            .switchWorkspace1,
            .switchWorkspace2,
            .switchWorkspace3,
            .switchWorkspace4,
            .switchWorkspace5,
            .switchWorkspace6,
            .switchWorkspace7,
            .switchWorkspace8,
            .switchWorkspace9,
        ]
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
        for preset in ShortcutPreset.allCases {
            for action in newActions {
                let binding = ShortcutRegistry.effectiveBinding(for: action, preset: preset, custom: [:])
                #expect(!binding.keyEquivalent.isEmpty)
                #expect(ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: [:]) == nil)
            }
        }

        let state = makeIsolatedState(name: "workspace-shortcuts-integration")
        let dir1 = URL(fileURLWithPath: "/tmp")
        let dir2 = URL(fileURLWithPath: "/var")
        let dir3 = URL(fileURLWithPath: "/Applications")

        state.addTab(url: dir1, activate: true)
        let ws1 = try #require(state.saveCurrentWorkspace(name: "WS One"))

        state.tabs.removeAll()
        state.addTab(url: dir2, activate: true)
        let ws2 = try #require(state.saveCurrentWorkspace(name: "WS Two"))

        state.tabs.removeAll()
        state.addTab(url: dir3, activate: true)
        let ws3 = try #require(state.saveCurrentWorkspace(name: "WS Three"))

        let controller = MainWindowController(state: state)
        defer {
            controller.window?.orderOut(nil)
            controller.window?.close()
        }

        // Direct slot switching (0-based index)
        controller.switchToWorkspace(atIndex: 0)
        #expect(state.settings.activeWorkspaceID == ws1.id)
        #expect(state.activeTab?.currentURL == dir1)

        // Next workspace cycles 1 -> 2 -> 3 -> 1
        controller.switchToNextWorkspace()
        #expect(state.settings.activeWorkspaceID == ws2.id)
        controller.switchToNextWorkspace()
        #expect(state.settings.activeWorkspaceID == ws3.id)
        controller.switchToNextWorkspace()
        #expect(state.settings.activeWorkspaceID == ws1.id)

        // Previous workspace cycles 1 -> 3
        controller.switchToPreviousWorkspace()
        #expect(state.settings.activeWorkspaceID == ws3.id)

        // Out-of-bounds slot index is a safe no-op
        controller.switchToWorkspace(atIndex: 8)
        #expect(state.settings.activeWorkspaceID == ws3.id)

        // Active pane tab shortcuts work through MainWindowController
        controller.togglePinActivePaneTab()
        #expect(state.activeTab?.activePane?.activePaneTab.isPinned == true)
        controller.toggleLockActivePaneTab()
        #expect(state.activeTab?.activePane?.activePaneTab.isLocked == true)
        controller.duplicateActivePaneTab()
        #expect(state.activeTab?.activePane?.paneTabs.count == 2)
        #expect(state.activeTab?.activePane?.activePaneTab.isPinned == false)
        #expect(state.activeTab?.activePane?.activePaneTab.isLocked == false)
    }
}
