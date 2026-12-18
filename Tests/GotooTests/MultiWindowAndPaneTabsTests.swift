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
}
