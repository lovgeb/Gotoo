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

    @Test("PaneHeaderBar shows new-pane-tab trigger in multi-pane and maximized modes and hides in single-pane")
    func paneHeaderBarNewPaneTabButtonVisibilityAndTrigger() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: DesignTokens.paneHeaderHeight))
        let bar = PaneHeaderBar(frame: host.bounds)
        host.addSubview(bar)

        var newTabClicks = 0
        bar.onNewPaneTab = { newTabClicks += 1 }

        // Multi-pane (not maximized)
        bar.configure(
            url: URL(fileURLWithPath: "/tmp"),
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()
        #expect(!bar.newPaneTabButtonForTesting.isHidden)
        #expect(!bar.splitLayoutButtonForTesting.isHidden)
        let btnFrame = bar.newPaneTabButtonFrameForTesting
        #expect(btnFrame.width >= 24 && btnFrame.height >= 24)
        #expect(bar.hitTest(NSPoint(x: btnFrame.midX, y: btnFrame.midY)) === bar.newPaneTabButtonForTesting)
        #expect(bar.newPaneTabButtonForTesting.toolTip?.contains(AppState.shared.binding(for: .newPaneTab).displayString) == true)
        #expect(bar.newPaneTabButtonForTesting.accessibilityPerformPress() == true)
        #expect(newTabClicks == 1)

        // Maximized pane: splitLayoutBtn hides, but newPaneTabBtn remains visible
        bar.configure(
            url: URL(fileURLWithPath: "/tmp"),
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: true,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.splitLayoutButtonForTesting.isHidden)
        #expect(!bar.newPaneTabButtonForTesting.isHidden)
        #expect(bar.newPaneTabButtonFrameForTesting.width >= 24)

        // Single-pane: newPaneTabBtn hides
        bar.configure(
            url: URL(fileURLWithPath: "/tmp"),
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.newPaneTabButtonForTesting.isHidden)
        #expect(bar.newPaneTabButtonFrameForTesting == .zero)
    }

    @Test("PaneTabStripView keeps active tab visible on overflow, exposes overflow menu, and uses GotooL10n")
    func paneTabStripOverflowAndLocalization() throws {
        let tabs = (1...6).map { idx in
            PaneTabItem(currentURL: URL(fileURLWithPath: "/tmp/folder-\(idx)"), customTitle: "Folder \(idx)")
        }
        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 200, height: PaneTabStripView.preferredHeight))
        var selectedID: UUID?
        strip.onSelectPaneTab = { selectedID = $0 }

        // Activate the last tab (index 5) in a narrow strip
        strip.update(tabs: tabs, activeID: tabs[5].id)
        strip.layoutSubtreeIfNeeded()

        let visibleRects = strip.tabRectsForTesting
        let overflowRect = strip.overflowRectForTesting
        let plusRect = strip.plusRectForTesting

        #expect(!visibleRects.isEmpty)
        #expect(visibleRects.contains(where: { $0.id == tabs[5].id }))
        #expect(!overflowRect.isEmpty)
        #expect(strip.hiddenTabCountForTesting == tabs.count - visibleRects.count)
        #expect(strip.hiddenTabCountForTesting > 0)
        if let lastVisible = visibleRects.last {
            #expect(lastVisible.rect.maxX <= overflowRect.minX)
        }
        #expect(overflowRect.maxX <= plusRect.minX)

        // Overflow menu lists all 6 tabs with active checkmark and switching works
        let menu = strip.overflowMenuForTesting()
        #expect(menu.items.count == 6)
        #expect(menu.items[5].state == .on)
        #expect(menu.items[0].state == .off)
        let firstItem = try #require(menu.items.first)
        if let action = firstItem.action, let target = firstItem.target as? NSObject {
            target.perform(action, with: firstItem)
        }
        #expect(selectedID == tabs[0].id)

        // Switching active tab back to index 0 shifts visible window so tab 0 is visible
        strip.update(tabs: tabs, activeID: tabs[0].id)
        #expect(strip.tabRectsForTesting.contains(where: { $0.id == tabs[0].id }))

        // Accessibility label uses GotooL10n
        #expect(strip.accessibilityLabel() == GotooL10n.text("paneTab.strip.accessibility", defaultValue: "Pane Tab Bar"))
    }

    @Test("ShortcutRegistry registers per-pane tab shortcuts without conflicts across presets")
    func paneTabShortcutsRegisteredWithoutConflicts() {
        for preset in ShortcutPreset.allCases {
            for action in [ShortcutActionID.newPaneTab, .nextPaneTab, .previousPaneTab] {
                let binding = ShortcutRegistry.defaultBinding(for: action, preset: preset)
                #expect(!binding.keyEquivalent.isEmpty)
                #expect(ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: [:]) == nil)
            }
        }
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
    }

    @Test("AppState unifies chronological closed-tab recovery for pane tabs and window tabs and cycles pane tabs")
    func unifiedClosedTabRecoveryAndPaneTabCycling() throws {
        let state = makeIsolatedState(name: "pane-tab-recovery-cycle")
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let dirD = URL(fileURLWithPath: "/Library")

        let winTab1 = state.addTab(url: dirA, activate: true)
        state.setActiveTabLayout(.vertical)
        let leftPaneID = try #require(state.activeTab?.visiblePanes[0].id)
        let rightPaneID = try #require(state.activeTab?.visiblePanes[1].id)

        let paneTab2 = try #require(state.addPaneTab(inPane: rightPaneID, url: dirB, activate: true))
        let paneTab3 = try #require(state.addPaneTab(inPane: rightPaneID, url: dirC, activate: true))
        state.updatePane(id: rightPaneID) { pane in
            pane.backStack = [dirA]
            pane.forwardStack = [dirD]
        }

        // Cycle forward and backward across all 3 tabs in rightPane
        let rightTabsBefore = try #require(state.activeTab?.visiblePanes[1].paneTabs)
        #expect(rightTabsBefore.count == 3)
        #expect(state.activeTab?.visiblePanes[1].activePaneTabID == paneTab3.id)
        #expect(state.selectNextPaneTab(inPane: rightPaneID) == true)
        #expect(state.activeTab?.visiblePanes[1].activePaneTabID == rightTabsBefore[0].id)
        #expect(state.selectPreviousPaneTab(inPane: rightPaneID) == true)
        #expect(state.activeTab?.visiblePanes[1].activePaneTabID == paneTab3.id)

        // Close a window tab first, then close paneTab3 in rightPane
        let winTab2 = state.addTab(url: dirD, activate: true)
        state.closeTab(id: winTab2.id)
        state.selectTab(id: winTab1.id)
        #expect(state.closePaneTab(id: paneTab3.id, inPane: rightPaneID) == true)
        #expect(state.hasClosedTabsToReopen == true)

        // First reopen restores paneTab3 (closed most recently) with URL & history intact
        let firstReopen = state.reopenLastClosedTab()
        #expect(firstReopen != nil)
        let restoredRightPane = try #require(state.activeTab?.panes.first(where: { $0.id == rightPaneID }))
        #expect(restoredRightPane.paneTabs.count == 3)
        #expect(restoredRightPane.currentURL == dirC)
        #expect(restoredRightPane.backStack == [dirA])
        #expect(restoredRightPane.forwardStack == [dirD])

        // Second reopen restores winTab2 (closed earlier)
        let secondReopen = state.reopenLastClosedTab()
        #expect(secondReopen != nil)
        #expect(state.activeTab?.panes.first?.currentURL == dirD)
        #expect(state.hasClosedTabsToReopen == false)

        // Fallback when original pane was closed: restores pane tab into active pane
        state.selectTab(id: winTab1.id)
        #expect(state.closePaneTab(id: paneTab2.id, inPane: rightPaneID) == true)
        #expect(state.closePane(id: rightPaneID, inTab: winTab1.id) == true)
        #expect(state.reopenLastClosedTab() != nil)
        let fallbackPane = try #require(state.activeTab?.panes.first(where: { $0.id == leftPaneID }))
        #expect(fallbackPane.paneTabs.contains(where: { $0.currentURL == dirB }))
        #expect(fallbackPane.currentURL == dirB)
    }

    @Test("FileContextMenu exposes localized Open in New Pane Tab for directories")
    func fileContextMenuExposesOpenInNewPaneTab() {
        let dirEntry = FileService.makeEntry(for: URL(fileURLWithPath: "/tmp"))
        let contextMenu = FileContextMenu()
        var triggered: FileContextMenu.ContextAction?
        contextMenu.onAction = { triggered = $0 }

        let menu = contextMenu.buildMenu(
            for: [dirEntry],
            directory: URL(fileURLWithPath: "/"),
            hasClipboard: false,
            hasOtherPane: true
        )
        let expectedTitle = GotooL10n.text("contextMenu.openInNewPaneTab", defaultValue: "Open in New Pane Tab")
        let item = menu.items.first(where: { $0.title == expectedTitle })
        #expect(item != nil)
        if let item, let action = item.action, let target = item.target as? NSObject {
            target.perform(action, with: item)
        }
        if case .openInNewPaneTab = triggered {
            #expect(true)
        } else {
            Issue.record("Expected .openInNewPaneTab action to fire")
        }
    }
}
