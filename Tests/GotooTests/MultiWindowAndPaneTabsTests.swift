import AppKit
import Foundation
import Testing

@testable import GotooCore

@MainActor
private final class PaneTabTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("Multi-Window Lifecycle, Per-Pane Tabs, and Persistence", .serialized)
@MainActor
struct MultiWindowAndPaneTabsTests {

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    private func makeTestWindow(contentView: NSView) -> NSWindow {
        let win = PaneTabTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = contentView
        return win
    }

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

    @Test("PaneTabStripView hides with one tab and scales height with activeTextScale for multiple tabs")
    func paneTabStripHidesForSingleTabAndShowsForMultiple() {
        let prevScale = DesignTokens.activeTextScale
        DesignTokens.configureTextScale(1.0)
        defer { DesignTokens.configureTextScale(prevScale) }

        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let tabA = PaneTabItem(currentURL: dirA)
        let tabB = PaneTabItem(currentURL: dirB)

        let singlePane = PaneState(currentURL: dirA, paneTabs: [tabA], activePaneTabID: tabA.id)
        let paneView = PaneView(paneID: singlePane.id)
        var keyViewLoopRebuildCount = 0
        paneView.onKeyViewLoopNeedsRebuild = { keyViewLoopRebuildCount += 1 }
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        paneView.configure(pane: singlePane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()

        #expect(paneView.paneTabStrip.isHidden == true)
        #expect(paneView.paneTabStrip.frame.height == 0)
        #expect(keyViewLoopRebuildCount == 0)

        let multiPane = PaneState(currentURL: dirA, paneTabs: [tabA, tabB], activePaneTabID: tabB.id)
        paneView.configure(pane: multiPane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        paneView.layoutSubtreeIfNeeded()

        #expect(keyViewLoopRebuildCount == 1)
        #expect(paneView.paneTabStrip.isHidden == false)
        #expect(PaneTabStripView.scaledPreferredHeight == 28)
        #expect(paneView.paneTabStrip.frame.height == PaneTabStripView.scaledPreferredHeight)
        #expect(paneView.paneTabStrip.renderedTabIDsForTesting == [tabA.id, tabB.id])
        #expect(paneView.paneTabStrip.renderedActiveTabIDForTesting == tabB.id)
        #expect(paneView.browserView.frame.maxY <= paneView.paneTabStrip.frame.minY + 0.5)

        // 200% text scale expands strip height without clipping
        DesignTokens.configureTextScale(2.0)
        paneView.needsLayout = true
        paneView.layoutSubtreeIfNeeded()

        #expect(PaneTabStripView.scaledPreferredHeight == 56)
        #expect(paneView.paneTabStrip.frame.height == PaneTabStripView.scaledPreferredHeight)
        #expect(paneView.browserView.frame.maxY <= paneView.paneTabStrip.frame.minY + 0.5)

        // Collapsing back to 1 tab rebuilds key-view loop again
        paneView.configure(pane: singlePane, isActive: true, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        #expect(keyViewLoopRebuildCount == 2)
    }

    @Test("PaneTabStripView supports keyboard focus, roving arrows, Return/Space, Delete, context menu, and focus clamping")
    func paneTabStripKeyboardFocusAndNavigation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let tabA = PaneTabItem(currentURL: dirA, customTitle: "Alpha")
        let tabB = PaneTabItem(currentURL: dirB, customTitle: "Beta")
        let tabC = PaneTabItem(currentURL: dirC, customTitle: "Gamma")

        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        let win = makeTestWindow(contentView: strip)

        strip.update(tabs: [tabA], activeID: tabA.id)
        #expect(strip.isKeyboardFocusable == false)
        #expect(strip.canBecomeKeyView == false)

        strip.update(tabs: [tabA, tabB, tabC], activeID: tabA.id)
        #expect(strip.isKeyboardFocusable == true)
        #expect(strip.canBecomeKeyView == true)
        #expect(win.makeFirstResponder(strip))
        #expect(strip.isKeyboardFocused == true)
        #expect(strip.focusedSlotIndex == 0)

        var selectedID: UUID?
        var closedID: UUID?
        var newTabCount = 0
        var openedMenus: [NSMenu] = []
        strip.onSelectPaneTab = { selectedID = $0 }
        strip.onClosePaneTab = { closedID = $0 }
        strip.onNewPaneTab = { newTabCount += 1 }
        strip.onMenuPopUpForTesting = { menu, _ in openedMenus.append(menu) }

        // Right arrow moves from tab 0 -> tab 1; Return selects tab 1
        strip.keyDown(with: try makeKeyEvent(keyCode: 124))
        #expect(strip.focusedSlotIndex == 1)
        strip.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(selectedID == tabB.id)

        // Delete closes focused tab 1
        strip.keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(closedID == tabB.id)

        // Down arrow and Shift+F10 open context menu
        strip.keyDown(with: try makeKeyEvent(keyCode: 125))
        strip.keyDown(with: try makeKeyEvent(keyCode: 109, modifiers: [.shift]))
        #expect(openedMenus.count == 2)
        let moveLeftTitle = GotooL10n.text("paneTabStrip.moveLeft", defaultValue: "Move Tab Left")
        #expect(openedMenus[0].items.contains(where: { $0.title == moveLeftTitle }))

        // Move right to tab 2, then '+' slot (index 3), press Space to create a new tab
        strip.keyDown(with: try makeKeyEvent(keyCode: 124))
        strip.keyDown(with: try makeKeyEvent(keyCode: 124))
        #expect(strip.focusedSlotIndex == 3)
        strip.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(newTabCount == 1)

        // Left arrow wraps from 0 to '+' slot (3) and back
        strip.keyDown(with: try makeKeyEvent(keyCode: 124))
        #expect(strip.focusedSlotIndex == 0)
        strip.keyDown(with: try makeKeyEvent(keyCode: 123))
        #expect(strip.focusedSlotIndex == 3)

        // Removing a tab clamps focusedSlotIndex to new valid upper bound (tabs.count)
        strip.update(tabs: [tabA, tabC], activeID: tabA.id)
        #expect(strip.focusedSlotIndex == 2)

        // Hiding strip clears focusedSlotIndex
        strip.update(tabs: [tabA], activeID: tabA.id)
        #expect(strip.focusedSlotIndex == nil)
    }

    @Test("PaneTabStripView exposes accessibilityTabs and accessibilityChildren proxies with press handlers")
    func paneTabStripAccessibilityProxies() throws {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let tabA = PaneTabItem(currentURL: dirA, customTitle: "窗格一")
        let tabB = PaneTabItem(currentURL: dirB, customTitle: "窗格二")

        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        var selectedID: UUID?
        var closedID: UUID?
        var newTabTriggered = false
        strip.onSelectPaneTab = { selectedID = $0 }
        strip.onClosePaneTab = { closedID = $0 }
        strip.onNewPaneTab = { newTabTriggered = true }
        strip.update(tabs: [tabA, tabB], activeID: tabA.id)

        #expect(strip.isAccessibilityElement())
        #expect(strip.accessibilityRole() == .tabGroup)

        let axTabs = (strip.accessibilityTabs() as? [GotooAccessibilityProxyElement]) ?? []
        #expect(axTabs.count == 2)
        #expect(axTabs[0].accessibilityRole() == .radioButton)
        #expect(axTabs[0].accessibilitySubrole() == NSAccessibility.Subrole(rawValue: "AXTabButton"))
        #expect(axTabs[0].accessibilityLabel() == "窗格一")
        #expect((axTabs[0].accessibilityValue() as? Int) == 1)
        #expect(axTabs[0].isAccessibilitySelected() == true)
        #expect((axTabs[1].accessibilityValue() as? Int) == 0)
        #expect(axTabs[1].isAccessibilitySelected() == false)

        let children = (strip.accessibilityChildren() as? [GotooAccessibilityProxyElement]) ?? []
        let radios = children.filter { $0.accessibilityRole() == .radioButton }
        let buttons = children.filter { $0.accessibilityRole() == .button }
        #expect(radios.count == 2)
        #expect(buttons.count == 3)

        #expect(radios[1].accessibilityPerformPress() == true)
        #expect(selectedID == tabB.id)

        let expectedCloseLabel = String(
            format: GotooL10n.text("paneTabStrip.a11y.closeTabFormat", defaultValue: "Close Pane Tab: %@"),
            "窗格二"
        )
        let closeTabB = try #require(buttons.first { $0.accessibilityLabel() == expectedCloseLabel })
        #expect(closeTabB.accessibilityPerformPress() == true)
        #expect(closedID == tabB.id)

        let expectedNewLabel = GotooL10n.text("paneTabStrip.a11y.newTab", defaultValue: "New Tab in This Pane")
        let plusBtn = try #require(buttons.first { $0.accessibilityLabel() == expectedNewLabel })
        #expect(plusBtn.accessibilityPerformPress() == true)
        #expect(newTabTriggered == true)
    }

    @Test("PaneTabStripView context menu provides single-pointer reorder items with boundary enforcement")
    func paneTabStripContextMenuReordering() throws {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let tabA = PaneTabItem(currentURL: dirA, customTitle: "A")
        let tabB = PaneTabItem(currentURL: dirB, customTitle: "B")
        let tabC = PaneTabItem(currentURL: dirC, customTitle: "C")

        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.preferredHeight))
        strip.update(tabs: [tabA, tabB, tabC], activeID: tabB.id)

        let firstMenu = strip.reorderMenu(forTabAt: 0)
        #expect(firstMenu.items.count == 4)
        #expect(firstMenu.items[0].isEnabled == false)
        #expect(firstMenu.items[1].isEnabled == true)
        #expect(firstMenu.items[2].isEnabled == false)
        #expect(firstMenu.items[3].isEnabled == true)

        let midMenu = strip.reorderMenu(forTabAt: 1)
        #expect(midMenu.items.allSatisfy { $0.isEnabled })

        let lastMenu = strip.reorderMenu(forTabAt: 2)
        #expect(lastMenu.items[0].isEnabled == true)
        #expect(lastMenu.items[1].isEnabled == false)
        #expect(lastMenu.items[2].isEnabled == true)
        #expect(lastMenu.items[3].isEnabled == false)

        var moves: [(Int, Int)] = []
        strip.onMovePaneTab = { from, to in moves.append((from, to)) }

        let moveRight = firstMenu.items[1]
        let action1 = try #require(moveRight.action)
        let target1 = try #require(moveRight.target as? NSObject)
        _ = target1.perform(action1, with: moveRight)

        let moveToFirst = lastMenu.items[2]
        let action2 = try #require(moveToFirst.action)
        let target2 = try #require(moveToFirst.target as? NSObject)
        _ = target2.perform(action2, with: moveToFirst)

        #expect(moves.count == 2)
        #expect(moves[0].0 == 0 && moves[0].1 == 1)
        #expect(moves[1].0 == 2 && moves[1].1 == 0)
    }

    @Test("PaneTabStripView enforces 24pt minimum pointer targets and clamps cleanly in narrow panes")
    func paneTabStripPointerTargetsAndNarrowClamping() throws {
        let prevScale = DesignTokens.activeTextScale
        DesignTokens.configureTextScale(1.0)
        defer { DesignTokens.configureTextScale(prevScale) }

        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let tabs = [
            PaneTabItem(currentURL: dirA, customTitle: "One"),
            PaneTabItem(currentURL: dirB, customTitle: "Two"),
        ]

        let strip = PaneTabStripView(frame: NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.scaledPreferredHeight))
        strip.update(tabs: tabs, activeID: tabs[0].id)
        strip.layoutSubtreeIfNeeded()

        let rects1x = strip.tabRectsForTesting
        #expect(rects1x.count == 2)
        for (idx, item) in rects1x.enumerated() {
            #expect(item.rect.width >= DesignTokens.minPointerTarget)
            #expect(item.rect.height >= DesignTokens.minPointerTarget)
            let closeHit = try #require(strip.closeHitRectForTesting(at: idx))
            #expect(closeHit.width >= DesignTokens.minPointerTarget)
            #expect(closeHit.height >= DesignTokens.minPointerTarget)
            #expect(closeHit.minX >= item.rect.minX)
            #expect(closeHit.maxX <= item.rect.maxX)
        }
        #expect(rects1x[0].rect.maxX <= rects1x[1].rect.minX)
        let plus1x = strip.plusRectForTesting
        #expect(plus1x.width >= DesignTokens.minPointerTarget)
        #expect(plus1x.height >= DesignTokens.minPointerTarget)
        #expect(rects1x[1].rect.maxX <= plus1x.minX)

        // 200% text scale scales targets proportionally
        DesignTokens.configureTextScale(2.0)
        strip.frame = NSRect(x: 0, y: 0, width: 420, height: PaneTabStripView.scaledPreferredHeight)
        strip.layoutSubtreeIfNeeded()

        let plus2x = strip.plusRectForTesting
        #expect(plus2x.width > DesignTokens.minPointerTarget)
        #expect(plus2x.height > DesignTokens.minPointerTarget)
        let close2x = try #require(strip.closeHitRectForTesting(at: 0))
        #expect(close2x.width > DesignTokens.minPointerTarget)
        #expect(close2x.height > DesignTokens.minPointerTarget)

        // Narrow split pane with many tabs clamps close hit inside tab rect and avoids overlapping '+'
        DesignTokens.configureTextScale(1.0)
        let manyTabs = (0..<5).map { PaneTabItem(currentURL: dirA, customTitle: "Tab \($0)") }
        strip.frame = NSRect(x: 0, y: 0, width: 120, height: PaneTabStripView.scaledPreferredHeight)
        strip.update(tabs: manyTabs, activeID: manyTabs[0].id)
        strip.layoutSubtreeIfNeeded()

        let narrowRects = strip.tabRectsForTesting
        #expect(!narrowRects.isEmpty)
        let narrowPlus = strip.plusRectForTesting
        #expect(narrowPlus.width >= DesignTokens.minPointerTarget)
        #expect(narrowPlus.height >= DesignTokens.minPointerTarget)
        if let lastRect = narrowRects.last?.rect {
            #expect(lastRect.maxX <= narrowPlus.minX)
        }
        for (idx, item) in narrowRects.enumerated() {
            let closeHit = try #require(strip.closeHitRectForTesting(at: idx))
            #expect(closeHit.minX >= item.rect.minX)
            #expect(closeHit.maxX <= item.rect.maxX)
        }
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
