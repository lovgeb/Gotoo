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
    func fileContextMenuExposesOpenInNewPaneTab() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-ctx-panetab-\(UUID().uuidString)")
        let realDir = root.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dirEntry = FileService.makeEntry(for: realDir)
        let contextMenu = FileContextMenu()
        var triggered: FileContextMenu.ContextAction?
        contextMenu.onAction = { triggered = $0 }

        let menu = contextMenu.buildMenu(
            for: [dirEntry],
            directory: root,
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
            GotooL10n.text("paneTab.menu.new", defaultValue: "New Tab in This Pane"),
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
            originalIndex: 1,
            inPaneID: leftPaneID,
            inTabID: winTab.id,
            sourceViewMode: .list,
            tabTitle: leftSecondTab.displayTitle,
            tabSymbolName: "folder.fill",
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
            originalIndex: 1,
            inPaneID: leftPaneID,
            inTabID: winTab.id,
            sourceViewMode: .list,
            tabTitle: leftSecondTab.displayTitle,
            tabSymbolName: "folder.fill",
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
            originalIndex: 2,
            inPaneID: rightPaneID,
            inTabID: winTab.id,
            sourceViewMode: .list,
            tabTitle: leftSecondTab.displayTitle,
            tabSymbolName: "folder.fill",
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
        #expect(state.activeTab?.activePane?.currentURL == dirC)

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
            originalIndex: max(0, rightPaneAgain.paneTabs.count - 1),
            inPaneID: rightPaneID,
            inTabID: winTab.id,
            sourceViewMode: .list,
            tabTitle: tearOffTab.displayTitle,
            tabSymbolName: "folder.fill",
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

        state.revertToWorkspaceSnapshot(tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir2.path])], activeTabIndex: 0)
        let ws2 = try #require(state.saveCurrentWorkspace(name: "WS Two"))

        state.revertToWorkspaceSnapshot(tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir3.path])], activeTabIndex: 0)
        let ws3 = try #require(state.saveCurrentWorkspace(name: "WS Three"))

        let controller = MainWindowController(state: state)
        defer {
            controller.window?.orderOut(nil)
            controller.window?.close()
        }

        // Direct slot switching (0-based index)
        controller.switchToWorkspace(atIndex: 0)
        #expect(state.settings.activeWorkspaceID == ws1.id)
        #expect(state.activeTab?.activePane?.currentURL == dir1)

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

    @Test("Bulk window tab closing records removed unpinned tabs in closedTabHistory for reopen")
    func bulkCloseWindowTabsRecordsClosedTabHistoryForReopen() throws {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let dirD = URL(fileURLWithPath: "/Library")

        // 1. closeOtherTabs(keeping:) records removed unpinned tabs while preserving pinned tabs
        let otherState = makeIsolatedState(name: "bulk-close-other-window-tabs")
        _ = otherState.addTab(url: dirA, activate: true)
        let tabB = otherState.addTab(url: dirB, activate: false)
        let tabC = otherState.addTab(url: dirC, activate: false)
        _ = otherState.addTab(url: dirD, activate: false)
        otherState.togglePinTab(id: tabB.id)

        otherState.closeOtherTabs(keeping: tabC.id)
        #expect(otherState.tabs.map(\.id) == [tabB.id, tabC.id])
        #expect(otherState.closedTabHistory.count == 2)
        #expect(otherState.hasClosedTabsToReopen == true)

        let reopenedOther1 = try #require(otherState.reopenLastClosedTab())
        #expect(reopenedOther1.panes.first?.currentURL == dirD)
        let reopenedOther2 = try #require(otherState.reopenLastClosedTab())
        #expect(reopenedOther2.panes.first?.currentURL == dirA)
        #expect(otherState.hasClosedTabsToReopen == false)

        // 2. closeTabsToRight(of:) records removed unpinned tabs while preserving pinned tabs
        let rightState = makeIsolatedState(name: "bulk-close-right-window-tabs")
        let rightA = rightState.addTab(url: dirA, activate: true)
        _ = rightState.addTab(url: dirB, activate: false)
        let rightC = rightState.addTab(url: dirC, activate: false)
        _ = rightState.addTab(url: dirD, activate: false)
        rightState.togglePinTab(id: rightC.id)

        rightState.closeTabsToRight(of: rightA.id)
        #expect(rightState.tabs.map(\.id) == [rightA.id, rightC.id])
        #expect(rightState.closedTabHistory.count == 2)
        #expect(rightState.hasClosedTabsToReopen == true)

        let reopenedRight1 = try #require(rightState.reopenLastClosedTab())
        #expect(reopenedRight1.panes.first?.currentURL == dirD)
        let reopenedRight2 = try #require(rightState.reopenLastClosedTab())
        #expect(reopenedRight2.panes.first?.currentURL == dirB)
        #expect(rightState.hasClosedTabsToReopen == false)
    }

    @Test("Bulk pane tab closing records removed unprotected pane tabs with original indices for reopen")
    func bulkClosePaneTabsRecordsClosedTabHistoryForReopen() throws {
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")
        let dirC = URL(fileURLWithPath: "/Applications")
        let dirD = URL(fileURLWithPath: "/Library")

        // 1. closeOtherPaneTabs(keeping:inPane:) records removed unprotected tabs
        let otherState = makeIsolatedState(name: "bulk-close-other-pane-tabs")
        otherState.addTab(url: dirA, activate: true)
        let otherPaneID = try #require(otherState.activeTab?.visiblePanes.first?.id)
        let otherTabB = try #require(otherState.addPaneTab(inPane: otherPaneID, url: dirB, activate: false))
        let otherTabC = try #require(otherState.addPaneTab(inPane: otherPaneID, url: dirC, activate: true))
        _ = try #require(otherState.addPaneTab(inPane: otherPaneID, url: dirD, activate: false))
        #expect(otherState.toggleLockPaneTab(id: otherTabB.id, inPane: otherPaneID) == true)

        #expect(otherState.closeOtherPaneTabs(keeping: otherTabC.id, inPane: otherPaneID) == true)
        #expect(otherState.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [otherTabB.id, otherTabC.id])
        #expect(otherState.closedTabHistory.count == 2)

        #expect(otherState.reopenLastClosedTab() != nil)
        #expect(otherState.activeTab?.visiblePanes.first?.currentURL == dirD)
        #expect(otherState.reopenLastClosedTab() != nil)
        let restoredOtherPane = try #require(otherState.activeTab?.visiblePanes.first)
        #expect(restoredOtherPane.currentURL == dirA)
        #expect(restoredOtherPane.paneTabs.first?.currentURL == dirA)
        #expect(restoredOtherPane.paneTabs.count == 4)
        #expect(otherState.hasClosedTabsToReopen == false)

        // 2. closePaneTabsToRight(of:inPane:) records removed unprotected tabs
        let rightState = makeIsolatedState(name: "bulk-close-right-pane-tabs")
        rightState.addTab(url: dirA, activate: true)
        let rightPaneID = try #require(rightState.activeTab?.visiblePanes.first?.id)
        let rightTabA = try #require(rightState.activeTab?.visiblePanes.first?.paneTabs.first?.id)
        _ = try #require(rightState.addPaneTab(inPane: rightPaneID, url: dirB, activate: false))
        let rightTabC = try #require(rightState.addPaneTab(inPane: rightPaneID, url: dirC, activate: false))
        _ = try #require(rightState.addPaneTab(inPane: rightPaneID, url: dirD, activate: false))
        #expect(rightState.toggleLockPaneTab(id: rightTabC.id, inPane: rightPaneID) == true)

        #expect(rightState.closePaneTabsToRight(of: rightTabA, inPane: rightPaneID) == true)
        #expect(rightState.activeTab?.visiblePanes.first?.paneTabs.map(\.id) == [rightTabA, rightTabC.id])
        #expect(rightState.closedTabHistory.count == 2)

        #expect(rightState.reopenLastClosedTab() != nil)
        #expect(rightState.activeTab?.visiblePanes.first?.currentURL == dirD)
        #expect(rightState.reopenLastClosedTab() != nil)
        let restoredRightPane = try #require(rightState.activeTab?.visiblePanes.first)
        #expect(restoredRightPane.currentURL == dirB)
        #expect(restoredRightPane.paneTabs.count == 4)
        #expect(restoredRightPane.paneTabs[1].currentURL == dirB)
        #expect(rightState.hasClosedTabsToReopen == false)
    }

    @Test("Bulk closing more than 20 window or pane tabs preserves the 20-entry closedTabHistory cap")
    func bulkCloseRespectsTwentyEntryClosedTabHistoryCap() throws {
        let windowState = makeIsolatedState(name: "bulk-close-window-cap")
        let keptTab = windowState.addTab(url: URL(fileURLWithPath: "/tmp/keep"), activate: true)
        for idx in 1...25 {
            _ = windowState.addTab(url: URL(fileURLWithPath: "/tmp/win-tab-\(idx)"), activate: false)
        }

        windowState.closeOtherTabs(keeping: keptTab.id)
        #expect(windowState.tabs.count == 1)
        #expect(windowState.closedTabHistory.count == 20)

        let mostRecentWindow = try #require(windowState.reopenLastClosedTab())
        #expect(mostRecentWindow.panes.first?.currentURL.lastPathComponent == "win-tab-25")
        for _ in 0..<19 {
            #expect(windowState.reopenLastClosedTab() != nil)
        }
        #expect(windowState.hasClosedTabsToReopen == false)

        let paneState = makeIsolatedState(name: "bulk-close-pane-cap")
        paneState.addTab(url: URL(fileURLWithPath: "/tmp/keep-pane"), activate: true)
        let paneID = try #require(paneState.activeTab?.visiblePanes.first?.id)
        let anchorPaneTabID = try #require(paneState.activeTab?.visiblePanes.first?.paneTabs.first?.id)
        for idx in 1...25 {
            _ = try #require(paneState.addPaneTab(inPane: paneID, url: URL(fileURLWithPath: "/tmp/pane-tab-\(idx)"), activate: false))
        }

        #expect(paneState.closePaneTabsToRight(of: anchorPaneTabID, inPane: paneID) == true)
        #expect(paneState.activeTab?.visiblePanes.first?.paneTabs.count == 1)
        #expect(paneState.closedTabHistory.count == 20)

        #expect(paneState.reopenLastClosedTab() != nil)
        #expect(paneState.activeTab?.visiblePanes.first?.currentURL.lastPathComponent == "pane-tab-25")
        for _ in 0..<19 {
            #expect(paneState.reopenLastClosedTab() != nil)
        }
        #expect(paneState.hasClosedTabsToReopen == false)
    }

    @Test("Timed double Command-W closes pinned window tab and clears pending state on expiry, tab switch, or pin toggle")
    func doubleCommandWClosesPinnedWindowTabWithinTimeoutAndResetsOnExpirySwitchOrPinToggle() throws {
        let state = makeIsolatedState(name: "pinned-tab-double-cmd-w")
        let dirA = URL(fileURLWithPath: "/tmp")
        let dirB = URL(fileURLWithPath: "/var")

        let pinnedTab = state.addTab(url: dirA, activate: true)
        let otherTab = state.addTab(url: dirB, activate: false)
        state.togglePinTab(id: pinnedTab.id)
        state.selectTab(id: pinnedTab.id)

        let controller = MainWindowController(state: state)
        defer {
            controller.window?.orderOut(nil)
            controller.window?.close()
            GotooWindowManager.shared.unregister(controller)
        }

        var now = Date(timeIntervalSince1970: 1_000_000)
        controller.pinnedTabCloseNowProviderForTesting = { now }

        // First Cmd+W prompts and keeps the pinned tab open
        controller.closeCurrentPaneOrTab()
        #expect(state.tabs.map(\.id) == [pinnedTab.id, otherTab.id])
        #expect(state.activeTabID == pinnedTab.id)
        #expect(state.statusMessage.contains("⌘W"))

        // Pressing Cmd+W again after the 3-second timeout expires starts a fresh confirmation instead of closing
        now = now.addingTimeInterval(3.1)
        controller.closeCurrentPaneOrTab()
        #expect(state.tabs.map(\.id) == [pinnedTab.id, otherTab.id])

        // Switching tabs away and back clears the pending confirmation
        now = now.addingTimeInterval(0.5)
        state.selectTab(id: otherTab.id)
        state.selectTab(id: pinnedTab.id)
        controller.closeCurrentTab()
        #expect(state.tabs.map(\.id) == [pinnedTab.id, otherTab.id])

        // Unpinning and re-pinning clears the pending confirmation
        now = now.addingTimeInterval(0.5)
        state.togglePinTab(id: pinnedTab.id)
        state.togglePinTab(id: pinnedTab.id)
        controller.closeCurrentTab()
        #expect(state.tabs.map(\.id) == [pinnedTab.id, otherTab.id])

        // Pressing Cmd+W a second time within 3 seconds force-closes the pinned tab and records it in closedTabHistory
        now = now.addingTimeInterval(2.0)
        controller.closeCurrentPaneOrTab()
        #expect(state.tabs.map(\.id) == [otherTab.id])
        #expect(state.closedTabHistory.count == 1)
    }
}
