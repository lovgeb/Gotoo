import AppKit
import Foundation
@testable import GotooCore
import Testing

@Suite("Tab Drag, Multi-Window & Free Split Layout", .serialized)
@MainActor
struct TabDragAndFreeLayoutTests {

    private func makeIsolatedState(name: String) -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-tabdrag-test-\(name)-\(UUID().uuidString)", isDirectory: true)
        var settings = UserSettings()
        settings.themePreset = .classic
        settings.appearanceMode = .light
        return AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
    }

    private func makePane(path: String) -> PaneState {
        PaneState(currentURL: URL(fileURLWithPath: path))
    }

    @Test("PaneSplitNode supports all 8 presets, 4-edge insertions, outer wraps, collapse, and remapping")
    func paneSplitNodePresetRoundTripsAndOperations() throws {
        let p0 = UUID()
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()
        let p4 = UUID()

        for layout in PaneLayout.allCases {
            let ids = Array([p0, p1, p2, p3].prefix(layout.paneCount))
            let tree = try #require(PaneSplitNode.fromPreset(layout, paneIDs: ids))
            #expect(tree.leafPaneIDs == ids)
            #expect(tree.leafCount == layout.paneCount)
            #expect(tree.matchingPresetLayout() == layout)
        }

        let twoCols = try #require(PaneSplitNode.fromPreset(.vertical, paneIDs: [p0, p1]))
        let threeCols = try #require(twoCols.inserting(subtree: .leaf(p2), relativeTo: p1, edge: .right))
        #expect(threeCols.leafPaneIDs == [p0, p1, p2])
        #expect(threeCols.matchingPresetLayout() == nil)

        let wrappedTop = twoCols.wrappingRoot(with: .leaf(p2), edge: .top)
        #expect(wrappedTop.leafPaneIDs == [p2, p0, p1])
        #expect(wrappedTop.matchingPresetLayout() == .topOneBottomTwo)

        let wrappedLeft = twoCols.wrappingRoot(with: .leaf(p2), edge: .left)
        #expect(wrappedLeft.leafPaneIDs == [p2, p0, p1])
        #expect(wrappedLeft.matchingPresetLayout() == nil)

        let collapsed = try #require(threeCols.removing(paneID: p2))
        #expect(collapsed.matchingPresetLayout() == .vertical)
        #expect(collapsed.leafPaneIDs == [p0, p1])

        let remapped = threeCols.remappingPaneIDs([p0: p3, p1: p4])
        #expect(remapped.leafPaneIDs == [p3, p4, p2])
    }

    @Test("WindowTab computes visiblePanes and effectiveSplitTree cleanly with invalid-leaf fallback")
    func windowTabEffectiveTreeAndVisiblePanes() {
        let p0 = makePane(path: "/tmp")
        let p1 = makePane(path: "/Applications")
        let p2 = makePane(path: "/Users")
        let customTree = PaneSplitNode.split(
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(p2.id),
            second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(p0.id), second: .leaf(p1.id))
        )

        let customTab = WindowTab(
            layout: .leftOneRightTwo,
            panes: [p0, p1, p2],
            activePaneID: p0.id,
            customSplitTree: customTree
        )
        #expect(customTab.isMultiPane)
        #expect(customTab.visiblePaneCount == 3)
        #expect(customTab.visiblePanes.map(\.id) == [p2.id, p0.id, p1.id])
        #expect(customTab.effectiveSplitTree == customTree)

        let staleTree = PaneSplitNode.split(
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(p0.id),
            second: .leaf(UUID())
        )
        let staleTab = WindowTab(
            layout: .vertical,
            panes: [p0, p1],
            activePaneID: p0.id,
            customSplitTree: staleTree
        )
        #expect(staleTab.effectiveSplitTree == PaneSplitNode.fromPreset(.vertical, paneIDs: [p0.id, p1.id]))
    }

    @Test("AppState combines tabs freely up to 6 panes, cycles panes, detaches panes, and collapses on close")
    func appStateCombineExtractDetachAndClosePane() throws {
        let state = makeIsolatedState(name: "free-layout")
        defer { state.detachFromSharedParent() }

        let dir1 = URL(fileURLWithPath: "/tmp")
        let dir2 = URL(fileURLWithPath: "/Applications")
        let dir3 = URL(fileURLWithPath: "/System")

        let tab1 = state.addTab(url: dir1, activate: true)
        let tab2 = state.addTab(url: dir2, activate: false)
        let tab3 = state.addTab(url: dir3, activate: false)

        let pane1ID = try #require(tab1.panes.first?.id)
        let pane2ID = try #require(tab2.panes.first?.id)
        let pane3ID = try #require(tab3.panes.first?.id)

        // Merge tab2 onto right of tab1 -> normalized preset .vertical
        #expect(state.combineTab(sourceTabID: tab2.id, into: tab1.id, targetPaneID: pane1ID, edge: .right))
        #expect(state.tabs.count == 2)
        let afterTwo = try #require(state.activeTab)
        #expect(afterTwo.layout == .vertical)
        #expect(afterTwo.customSplitTree == nil)
        #expect(afterTwo.visiblePanes.map(\.id) == [pane1ID, pane2ID])

        // Merge tab3 onto right of pane2 -> custom 3-column tree
        #expect(state.combineTab(sourceTabID: tab3.id, into: tab1.id, targetPaneID: pane2ID, edge: .right))
        #expect(state.tabs.count == 1)
        let afterThree = try #require(state.activeTab)
        #expect(afterThree.visiblePaneCount == 3)
        #expect(afterThree.customSplitTree != nil)
        #expect(afterThree.visiblePanes.map(\.id) == [pane1ID, pane2ID, pane3ID])

        // Cycle through all 3 visible panes
        state.setActivePane(id: pane1ID)
        state.cycleActivePane()
        #expect(state.activePane?.id == pane2ID)
        state.cycleActivePane()
        #expect(state.activePane?.id == pane3ID)
        state.cycleActivePane()
        #expect(state.activePane?.id == pane1ID)

        // Duplicate preserves 3-pane custom split tree with fresh pane IDs
        state.duplicateTab(id: tab1.id)
        #expect(state.tabs.count == 2)
        let dupTab = state.tabs[1]
        #expect(dupTab.visiblePaneCount == 3)
        #expect(dupTab.customSplitTree != nil)
        #expect(Set(dupTab.visiblePanes.map(\.id)).isDisjoint(with: [pane1ID, pane2ID, pane3ID]))

        // Re-select original tab and detach pane2 to its own tab
        state.selectTab(id: tab1.id)
        let detachedTab = try #require(state.detachPaneToNewTab(id: pane2ID, inTab: tab1.id, activate: false))
        #expect(detachedTab.visiblePanes.first?.id == pane2ID)
        let shrunkTab1 = try #require(state.tabs.first(where: { $0.id == tab1.id }))
        #expect(shrunkTab1.visiblePaneCount == 2)
        #expect(shrunkTab1.layout == .vertical)
        #expect(shrunkTab1.customSplitTree == nil)

        // Enforce 6-pane maxFreeLayoutPaneCount
        state.selectTab(id: tab1.id)
        for idx in 2..<WindowTab.maxFreeLayoutPaneCount {
            let extra = state.addTab(url: URL(fileURLWithPath: "/tmp"), activate: false)
            let targetPane = try #require(state.tabs.first(where: { $0.id == tab1.id })?.visiblePanes.last?.id)
            let merged = state.combineTab(
                sourceTabID: extra.id,
                into: tab1.id,
                targetPaneID: targetPane,
                edge: idx.isMultiple(of: 2) ? .bottom : .right
            )
            #expect(merged)
        }
        let fullTab = try #require(state.tabs.first(where: { $0.id == tab1.id }))
        #expect(fullTab.visiblePaneCount == WindowTab.maxFreeLayoutPaneCount)
        let seventh = state.addTab(url: URL(fileURLWithPath: "/tmp"), activate: false)
        #expect(!state.combineTab(sourceTabID: seventh.id, into: tab1.id, targetPaneID: pane1ID, edge: .right))
        #expect(state.tabs.contains(where: { $0.id == seventh.id }))

        // Close a pane reduces back down to 5
        #expect(state.closePane(id: pane3ID, inTab: tab1.id))
        let fiveTab = try #require(state.tabs.first(where: { $0.id == tab1.id }))
        #expect(fiveTab.visiblePaneCount == 5)
    }

    @Test("Window-scoped AppState propagates shared settings/theme and transfers tabs across windows")
    func appStateWindowScopedDelegationAndCrossWindowTransfers() throws {
        let parent = makeIsolatedState(name: "multiwin-parent")
        let pTab1 = parent.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let pTab2 = parent.addTab(url: URL(fileURLWithPath: "/Applications"), activate: false)

        let extracted = try #require(parent.extractTab(id: pTab2.id))
        #expect(parent.tabs.count == 1)

        let child = AppState.makeWindowScoped(parent: parent, initialTabs: [extracted], activeTabID: extracted.id)
        defer { child.detachFromSharedParent() }

        #expect(child.sharedParent === parent)
        #expect(child.tabs.map(\.id) == [extracted.id])
        #expect(child.aiCoordinator === parent.aiCoordinator)

        parent.applyTheme(preset: .nordic, appearance: .dark)
        #expect(child.settings.themePreset == .nordic)
        #expect(child.resolvedTheme.isDark)

        child.applyTheme(appearance: .light)
        #expect(!parent.resolvedTheme.isDark)
        #expect(!child.resolvedTheme.isDark)

        // Move tab back into parent using combineExternalTab
        let extractedBack = try #require(child.extractTab(id: extracted.id))
        #expect(child.tabs.isEmpty)
        #expect(
            parent.combineExternalTab(
                extractedBack,
                into: pTab1.id,
                targetPaneID: pTab1.panes.first?.id,
                edge: .bottom
            ))
        let combined = try #require(parent.activeTab)
        #expect(combined.layout == .horizontal)
        #expect(combined.visiblePaneCount == 2)

        // Detach stops further parent sync
        child.detachFromSharedParent()
        parent.applyTheme(appearance: .dark)
        #expect(!child.resolvedTheme.isDark)
    }

    @Test("TabDragGeometry maps all 4 edges, flips vertical preview rects, and detects multi-pane outer rims")
    func tabDragGeometryAllEdgesAndOuterWrap() throws {
        let paneID1 = UUID()
        let paneID2 = UUID()
        let paneRect = NSRect(x: 0, y: 0, width: 400, height: 300)

        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 20, y: 150), in: paneRect, isFlipped: false) == .left)
        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 380, y: 150), in: paneRect, isFlipped: false) == .right)
        // Non-flipped AppKit coordinates: maxY = top, minY = bottom
        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 200, y: 280), in: paneRect, isFlipped: false) == .top)
        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 200, y: 20), in: paneRect, isFlipped: false) == .bottom)
        // Flipped coordinates: minY = top, maxY = bottom
        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 200, y: 20), in: paneRect, isFlipped: true) == .top)
        #expect(TabDragGeometry.paneDropEdge(at: NSPoint(x: 200, y: 280), in: paneRect, isFlipped: true) == .bottom)

        let topPreviewUnflipped = TabDragGeometry.previewRect(forPaneRect: paneRect, edge: .top, isFlipped: false)
        #expect(topPreviewUnflipped == NSRect(x: 0, y: 150, width: 400, height: 150))
        let topPreviewFlipped = TabDragGeometry.previewRect(forPaneRect: paneRect, edge: .top, isFlipped: true)
        #expect(topPreviewFlipped == NSRect(x: 0, y: 0, width: 400, height: 150))

        let workspaceBounds = NSRect(x: 0, y: 0, width: 800, height: 500)
        // Single-pane workspace never returns outer wrap edge
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 6, y: 250), in: workspaceBounds, multiPane: false, isFlipped: false) == nil)
        // Multi-pane workspace detects outer wrap rim on all 4 sides and leaves center for per-pane docking
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 8, y: 250), in: workspaceBounds, multiPane: true, isFlipped: false) == .left)
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 792, y: 250), in: workspaceBounds, multiPane: true, isFlipped: false) == .right)
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 400, y: 492), in: workspaceBounds, multiPane: true, isFlipped: false) == .top)
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 400, y: 8), in: workspaceBounds, multiPane: true, isFlipped: false) == .bottom)
        #expect(TabDragGeometry.outerWrapEdge(at: NSPoint(x: 400, y: 250), in: workspaceBounds, multiPane: true, isFlipped: false) == nil)

        let rects = [
            (paneID: paneID1, rect: NSRect(x: 0, y: 0, width: 396, height: 500)),
            (paneID: paneID2, rect: NSRect(x: 404, y: 0, width: 396, height: 500)),
        ]
        let outerTarget = try #require(
            TabDragGeometry.dockTarget(
                at: NSPoint(x: 400, y: 492),
                inWorkspaceBounds: workspaceBounds,
                paneRects: rects,
                isFlipped: false
            ))
        #expect(outerTarget.wrapRoot)
        #expect(outerTarget.edge == .top)
        #expect(outerTarget.paneID == nil)

        let paneTarget = try #require(
            TabDragGeometry.dockTarget(
                at: NSPoint(x: 740, y: 250),
                inWorkspaceBounds: workspaceBounds,
                paneRects: rects,
                isFlipped: false
            ))
        #expect(!paneTarget.wrapRoot)
        #expect(paneTarget.paneID == paneID2)
        #expect(paneTarget.edge == .right)
    }

    @Test("GotooWindowManager tracks multiple window controllers and closes empty child windows")
    func gotooWindowManagerMultiWindowLifecycle() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let parent = makeIsolatedState(name: "wm-parent")
        parent.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let tab2 = parent.addTab(url: URL(fileURLWithPath: "/Applications"), activate: false)

        var createdControllers: [MainWindowController] = []
        manager.windowControllerFactoryForTesting = { state in
            let wc = MainWindowController(state: state)
            createdControllers.append(wc)
            return wc
        }
        defer {
            for wc in createdControllers {
                wc.window?.close()
                manager.unregister(wc)
                if wc.state !== parent {
                    wc.state.detachFromSharedParent()
                }
            }
        }

        let primary = MainWindowController(state: parent)
        createdControllers.append(primary)
        manager.register(primary)

        let extracted = try #require(parent.extractTab(id: tab2.id))
        let secondary = manager.createWindow(
            withExtractedTab: extracted,
            nearScreenPoint: NSPoint(x: 420, y: 420),
            parent: parent
        )
        #expect(manager.allControllers.count == 2)
        #expect(manager.controller(for: parent) === primary)
        #expect(manager.controller(for: secondary.state) === secondary)

        _ = secondary.state.extractTab(id: extracted.id)
        manager.closeEmptyWindowIfNeeded(secondary)
        #expect(manager.controller(for: secondary.state) == nil)
    }

    @Test("GotooWindowManager retains newly created window controllers and preserves sidebar and toolbar layout")
    func gotooWindowManagerRetainsNewWindowAndMaintainsInitialSplitLayout() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let parent = makeIsolatedState(name: "wm-retain-layout")
        parent.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = false
        }
        parent.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let tab2 = parent.addTab(url: URL(fileURLWithPath: "/Applications"), activate: false)
        let extracted = try #require(parent.extractTab(id: tab2.id))

        weak var weakSecondary: MainWindowController?
        do {
            let secondary = manager.createWindow(
                withExtractedTab: extracted,
                nearScreenPoint: NSPoint(x: 240, y: 500),
                sourceFrame: NSRect(x: 100, y: 100, width: 1024, height: 644),
                parent: parent
            )
            weakSecondary = secondary
        }

        // Strongly retained by GotooWindowManager even after local variable dropped
        let retained = try #require(weakSecondary)
        defer {
            retained.window?.orderOut(nil)
            retained.window?.close()
            manager.unregister(retained)
            retained.state.detachFromSharedParent()
        }

        #expect(manager.allControllers.count == 1)
        let win = try #require(retained.window)
        #expect(abs(win.frame.width - 1024) <= 1.0)
        #expect(abs(win.frame.height - 644) <= 1.0)
        #expect(!retained.sidebarView.isHidden)
        #expect(retained.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)

        let navBackFrame = try #require(retained.toolbarView.navButtonFramesForTesting.first)
        let navInWin = retained.toolbarView.convert(navBackFrame, to: nil)
        let switcherInWin = retained.workspaceSwitcher.convert(retained.workspaceSwitcher.bounds, to: nil)
        #expect(navInWin.minX >= switcherInWin.maxX + 4)

        win.close()
        #expect(manager.controller(for: retained.state) == nil)
    }

    @Test("TabDragCoordinator previews sibling tab and live split dock zone when dragging active tab into workspace")
    func tabDragCoordinatorActiveTabDockPreviewAndCancelRestore() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let state = makeIsolatedState(name: "drag-active-preview")
        let tab1 = state.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let tab2 = state.addTab(url: URL(fileURLWithPath: "/Applications"), activate: false)
        let siblingPaneID = try #require(tab2.panes.first?.id)

        let controller = MainWindowController(state: state)
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 1000, height: 660), display: false)
        controller.applyInitialSplitPositions()
        controller.tabBarView.setTabs(state.tabs, activeID: state.activeTabID)
        controller.workspaceGrid.sync(tab: tab1, alwaysShowHeaders: true, hasSidebar: true, hasPreview: false)
        window.layoutIfNeeded()
        window.orderBack(nil)
        manager.register(controller)

        defer {
            TabDragCoordinator.shared.cancelDrag()
            window.orderOut(nil)
            window.close()
            manager.unregister(controller)
        }

        let tab1Rect = try #require(controller.tabBarView.tabRectsForTesting.first)
        let tab1WinRect = controller.tabBarView.convert(tab1Rect, to: nil)
        let startWinPt = NSPoint(x: tab1WinRect.midX, y: tab1WinRect.midY)
        let startScreenPt = window.convertPoint(toScreen: startWinPt)

        TabDragCoordinator.shared.beginDrag(
            tab: tab1,
            originalIndex: 0,
            tabTitle: tab1.displayTitle,
            tabSymbolName: "folder.fill",
            sourceTabBar: controller.tabBarView,
            sourceState: state,
            tabRectInWindow: tab1WinRect,
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        #expect(TabDragCoordinator.shared.isDragging)

        // Move drag into right side of workspace grid -> switches underlying tab to sibling tab2 and shows .right dock preview
        let gridBounds = controller.workspaceGrid.contentDropBounds()
        let gridWinPt = controller.workspaceGrid.convert(
            NSPoint(x: gridBounds.maxX - 36, y: gridBounds.midY),
            to: nil
        )
        let gridScreenPt = window.convertPoint(toScreen: gridWinPt)
        TabDragCoordinator.shared.updateDrag(atScreenPoint: gridScreenPt)

        #expect(state.activeTabID == tab2.id)
        #expect(TabDragCoordinator.shared.isPreviewingSiblingForDockForTesting)
        if case .splitPane(_, let targetPaneID, let edge, _) = TabDragCoordinator.shared.currentDestinationForTesting {
            #expect(targetPaneID == siblingPaneID)
            #expect(edge == .right)
        } else {
            Issue.record("Expected .splitPane destination while dragging active tab over workspace grid")
        }
        #expect(controller.workspaceGrid.dockOverlayViewForTesting.edge == .right)

        // Cancelling drag restores original active tab and clears overlay preview
        TabDragCoordinator.shared.cancelDrag()
        #expect(!TabDragCoordinator.shared.isDragging)
        #expect(state.activeTabID == tab1.id)
        #expect(controller.workspaceGrid.dockOverlayViewForTesting.edge == nil)
    }

    @Test("WorkspaceGridView renders 3-column customSplitTree and keeps dockOverlayView topmost with hitTest == nil")
    func workspaceGridViewThreeColumnCustomTreeAndDockOverlay() throws {
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        let p0 = makePane(path: "/tmp")
        let p1 = makePane(path: "/Applications")
        let p2 = makePane(path: "/Users")
        let threeCols = PaneSplitNode.split(
            axis: .horizontal,
            ratio: 0.34,
            first: .leaf(p0.id),
            second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(p1.id), second: .leaf(p2.id))
        )
        let tab = WindowTab(
            layout: .leftOneRightTwo,
            panes: [p0, p1, p2],
            activePaneID: p0.id,
            customSplitTree: threeCols
        )

        grid.sync(tab: tab, alwaysShowHeaders: true, hasSidebar: false, hasPreview: false)
        grid.layoutSubtreeIfNeeded()

        let rects = grid.visiblePaneRectsInGrid()
        #expect(rects.count == 3)
        #expect(rects.map(\.paneID) == [p0.id, p1.id, p2.id])
        #expect(rects.allSatisfy { $0.rect.width > 120 && $0.rect.height > 200 })

        let overlay = grid.dockOverlayViewForTesting
        #expect(grid.subviews.last === overlay)
        #expect(overlay.hitTest(NSPoint(x: 200, y: 200)) == nil)

        grid.updateDockPreview(
            rect: rects[1].rect,
            edge: .bottom,
            isOuterWrap: false,
            theme: AppState.shared.resolvedTheme
        )
        #expect(grid.subviews.last === overlay)
        #expect(overlay.edge == .bottom)
        #expect(overlay.badgeTitle == "下方分屏")

        let menu = grid.splitLayoutMenu(for: p0.id)
        let titles = menu.items.map(\.title)
        #expect(titles.contains(GotooL10n.text("contextMenu.detachPaneToTab", defaultValue: "Move Pane to New Tab")))
        #expect(titles.contains(GotooL10n.text("contextMenu.detachPaneToNewWindow", defaultValue: "Move to New Window")))
        #expect(titles.contains(GotooL10n.text("contextMenu.closePane", defaultValue: "Close This Pane")))
    }

    @Test("TabBarView preserves empty subviews, defers inactive click selection until mouseUp, and exposes drag/dock menu items")
    func tabBarViewDragDeferralFeedbackAndContextMenus() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 520, height: DesignTokens.tabBarHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 520, height: DesignTokens.tabBarHeight))
        window.contentView = tabBar

        let tab1 = WindowTab(panes: [makePane(path: "/tmp")])
        let tab2 = WindowTab(panes: [makePane(path: "/Applications")])
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)
        tabBar.layoutSubtreeIfNeeded()

        var selectedIDs: [UUID] = []
        tabBar.onSelectTab = { selectedIDs.append($0) }

        #expect(tabBar.subviews.isEmpty)
        tabBar.setTabDragFeedback(draggingTabID: tab2.id, insertionIndex: 1)
        #expect(tabBar.subviews.isEmpty)
        tabBar.clearTabDragFeedback()
        #expect(tabBar.subviews.isEmpty)

        // Click inside left half of tab 2 pill (avoiding close button): mouseDown must NOT fire onSelectTab immediately
        let tab2Rect = try #require(tabBar.tabRectsForTesting[safe: 1])
        let tab2Center = NSPoint(x: tab2Rect.minX + 36, y: tab2Rect.midY)
        let downEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: tab2Center,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            ))
        tabBar.mouseDown(with: downEvent)
        #expect(selectedIDs.isEmpty)

        let upEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: tab2Center,
                modifierFlags: [],
                timestamp: 0.05,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            ))
        tabBar.mouseUp(with: upEvent)
        #expect(selectedIDs == [tab2.id])

        // Context menu on tab 2 (while tab 1 is active) exposes "移至新窗口" and "与当前窗格分屏组合"
        let menuEvent = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: tab2Center,
                modifierFlags: [],
                timestamp: 0.1,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1.0
            ))
        let ctxMenu = try #require(tabBar.menu(for: menuEvent))
        let detachItem = try #require(
            ctxMenu.items.first { $0.title == GotooL10n.text("tabBar.contextMenu.moveToNewWindow", defaultValue: "Move to New Window") }
        )
        #expect(detachItem.isEnabled)
        let combineItem = try #require(
            ctxMenu.items.first {
                $0.title == GotooL10n.text("tabBar.contextMenu.combineWithActivePane", defaultValue: "Combine in Split View")
            }
        )
        let subTitles = combineItem.submenu?.items.map(\.title) ?? []
        #expect(subTitles == ["左侧分屏", "右侧分屏", "上方分屏", "下方分屏"])
    }

    @Test("ShortcutRegistry default bindings include Cmd+N New Window with zero conflicts")
    func shortcutRegistryAndLocalizerNewWindow() {
        let binding = ShortcutRegistry.defaultBinding(for: .newWindow)
        #expect(binding == KeyBinding(key: "n", modifiers: [.command]))
        #expect(ShortcutRegistry.findConflict(for: binding, excluding: .newWindow, custom: [:]) == nil)
    }

    private func render2x(_ view: NSView, bgColor: NSColor) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(size.width * 2)),
                pixelsHigh: Int(ceil(size.height * 2)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        let cg = ctx.cgContext
        if view.isFlipped {
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
        bgColor.setFill()
        view.bounds.fill()
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func measureIconAndTextInk2x(
        in rep: NSBitmapImageRep,
        viewRectPt: NSRect,
        isFlipped: Bool,
        totalHeightPt: CGFloat,
        bgSamplePt: NSPoint,
        xInsetPt: CGFloat = 2.0,
        yInsetPt: CGFloat = 2.5
    ) throws -> (iconMidY: Double, textMidY: Double, leftMarginPx: Int, rightMarginPx: Int) {
        let data = try #require(rep.bitmapData)
        let bpr = rep.bytesPerRow
        let spp = rep.samplesPerPixel

        func topDownY(from viewY: CGFloat) -> CGFloat {
            isFlipped ? viewY : (totalHeightPt - viewY)
        }

        let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgSamplePt.x * 2))))
        let by = min(rep.pixelsHigh - 1, max(0, Int(round(topDownY(from: bgSamplePt.y) * 2))))
        let bgOff = by * bpr + bx * spp
        let bgR = Int(data[bgOff])
        let bgG = Int(data[bgOff + 1])
        let bgB = Int(data[bgOff + 2])

        let xLeftPx = Int(round((viewRectPt.minX + xInsetPt) * 2))
        let xRightPx = Int(round((viewRectPt.maxX - xInsetPt) * 2))
        let pillLeftPx = Int(round(viewRectPt.minX * 2))
        let pillRightPx = Int(round(viewRectPt.maxX * 2))

        let tdTop = min(topDownY(from: viewRectPt.minY), topDownY(from: viewRectPt.maxY)) + yInsetPt
        let tdBot = max(topDownY(from: viewRectPt.minY), topDownY(from: viewRectPt.maxY)) - yInsetPt
        let yTopPx = max(0, Int(round(tdTop * 2)))
        let yBotPx = min(rep.pixelsHigh - 1, Int(round(tdBot * 2)))

        var colHasInk = Array(repeating: false, count: max(0, xRightPx - xLeftPx + 1))
        var minYPerCol = Array(repeating: Int.max, count: colHasInk.count)
        var maxYPerCol = Array(repeating: Int.min, count: colHasInk.count)

        for x in xLeftPx...xRightPx {
            let colIdx = x - xLeftPx
            for y in yTopPx...yBotPx {
                let off = y * bpr + x * spp
                let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                if diff > 80 && data[off + 3] > 60 {
                    colHasInk[colIdx] = true
                    minYPerCol[colIdx] = min(minYPerCol[colIdx], y)
                    maxYPerCol[colIdx] = max(maxYPerCol[colIdx], y)
                }
            }
        }

        let firstInkCol = try #require(colHasInk.firstIndex(of: true))
        let lastInkCol = try #require(colHasInk.lastIndex(of: true))

        var gapStart: Int?
        var gapEnd: Int?
        var runStart: Int?
        for idx in firstInkCol...lastInkCol {
            if !colHasInk[idx] {
                if runStart == nil { runStart = idx }
            } else if let start = runStart {
                if idx - start >= 4 {
                    gapStart = start
                    gapEnd = idx - 1
                    break
                }
                runStart = nil
            }
        }
        let iconEnd = try #require(gapStart) - 1
        let textStart = try #require(gapEnd) + 1

        var iconMinY = Int.max
        var iconMaxY = Int.min
        for idx in firstInkCol...iconEnd where colHasInk[idx] {
            iconMinY = min(iconMinY, minYPerCol[idx])
            iconMaxY = max(iconMaxY, maxYPerCol[idx])
        }
        var textMinY = Int.max
        var textMaxY = Int.min
        for idx in textStart...lastInkCol where colHasInk[idx] {
            textMinY = min(textMinY, minYPerCol[idx])
            textMaxY = max(textMaxY, maxYPerCol[idx])
        }

        #expect(iconMinY <= iconMaxY)
        #expect(textMinY <= textMaxY)
        let iconMidY = Double(iconMinY + iconMaxY) / 2.0
        let textMidY = Double(textMinY + textMaxY) / 2.0
        let leftMarginPx = (xLeftPx + firstInkCol) - pillLeftPx
        let rightMarginPx = pillRightPx - (xLeftPx + lastInkCol)
        return (iconMidY, textMidY, leftMarginPx, rightMarginPx)
    }

    @Test("Retina 2x offscreen rasterization enforces icon-text and horizontal optical centering in drag ghost and dock overlay")
    func tabDragGhostAndDockOverlayRetina2xOpticalAlignment() throws {
        let theme = AppState.shared.resolvedTheme

        // 1. TabDragGhostView @2x (primary title row + action badge row)
        let ghost = TabDragGhostView(frame: NSRect(x: 0, y: 0, width: 256, height: 80))
        ghost.configure(
            title: "Downloads",
            symbolName: "folder.fill",
            actionLabel: "松开 · 右侧分屏",
            actionSymbolName: "rectangle.trailinghalf.inset.filled",
            theme: theme
        )
        let ghostRep = try render2x(ghost, bgColor: .clear)

        let primaryRow = ghost.primaryRowRect
        let primaryMetrics = try measureIconAndTextInk2x(
            in: ghostRep,
            viewRectPt: primaryRow,
            isFlipped: ghost.isFlipped,
            totalHeightPt: ghost.bounds.height,
            bgSamplePt: NSPoint(x: primaryRow.minX + 4, y: primaryRow.midY),
            xInsetPt: 3.0,
            yInsetPt: 2.0
        )
        #expect(abs(primaryMetrics.iconMidY - primaryMetrics.textMidY) <= 0.5)
        #expect(abs(primaryMetrics.leftMarginPx - primaryMetrics.rightMarginPx) <= 2)

        let actionRow = try #require(ghost.actionRowRect)
        let actionMetrics = try measureIconAndTextInk2x(
            in: ghostRep,
            viewRectPt: actionRow,
            isFlipped: ghost.isFlipped,
            totalHeightPt: ghost.bounds.height,
            bgSamplePt: NSPoint(x: actionRow.minX + 8, y: actionRow.midY),
            xInsetPt: 7.0,
            yInsetPt: 2.5
        )
        #expect(abs(actionMetrics.iconMidY - actionMetrics.textMidY) <= 0.5)
        #expect(abs(actionMetrics.leftMarginPx - actionMetrics.rightMarginPx) <= 2)

        // 1b. TabDragGhostView @2x with live snapshot preview (224x164 card)
        let snapshotImg = NSImage(size: NSSize(width: 240, height: 160), flipped: false) { rect in
            theme.windowBackground.setFill()
            rect.fill()
            return true
        }

        let previewGhost = TabDragGhostView(frame: NSRect(x: 0, y: 0, width: 224, height: 164))
        previewGhost.configure(
            title: "Downloads",
            symbolName: "folder.fill",
            actionLabel: "松开 · 右侧分屏",
            actionSymbolName: "rectangle.trailinghalf.inset.filled",
            previewImage: snapshotImg,
            theme: theme
        )
        let previewGhostRep = try render2x(previewGhost, bgColor: .clear)

        let pRow = previewGhost.primaryRowRect
        let pRowMetrics = try measureIconAndTextInk2x(
            in: previewGhostRep,
            viewRectPt: pRow,
            isFlipped: previewGhost.isFlipped,
            totalHeightPt: previewGhost.bounds.height,
            bgSamplePt: NSPoint(x: pRow.minX + 4, y: pRow.midY),
            xInsetPt: 3.0,
            yInsetPt: 2.0
        )
        #expect(abs(pRowMetrics.iconMidY - pRowMetrics.textMidY) <= 0.5)
        #expect(abs(pRowMetrics.leftMarginPx - pRowMetrics.rightMarginPx) <= 2)

        let pActionRow = try #require(previewGhost.actionRowRect)
        let pActionMetrics = try measureIconAndTextInk2x(
            in: previewGhostRep,
            viewRectPt: pActionRow,
            isFlipped: previewGhost.isFlipped,
            totalHeightPt: previewGhost.bounds.height,
            bgSamplePt: NSPoint(x: pActionRow.minX + 8, y: pActionRow.midY),
            xInsetPt: 7.0,
            yInsetPt: 2.5
        )
        #expect(abs(pActionMetrics.iconMidY - pActionMetrics.textMidY) <= 0.5)
        #expect(abs(pActionMetrics.leftMarginPx - pActionMetrics.rightMarginPx) <= 2)

        // 2. WorkspaceDockOverlayView @2x centered dock badge pill
        let overlay = WorkspaceDockOverlayView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let previewRect = NSRect(x: 20, y: 20, width: 380, height: 280)
        overlay.setPreview(rect: previewRect, edge: .right, isOuterWrap: false, theme: theme)
        let overlayRep = try render2x(overlay, bgColor: theme.canvasBackground)
        let highlightRect = previewRect.insetBy(dx: 4, dy: 4)
        let pillRect = overlay.pillFrame(for: highlightRect, backingScale: 2.0)

        let overlayMetrics = try measureIconAndTextInk2x(
            in: overlayRep,
            viewRectPt: pillRect,
            isFlipped: overlay.isFlipped,
            totalHeightPt: overlay.bounds.height,
            bgSamplePt: NSPoint(x: pillRect.minX + 10, y: pillRect.midY),
            xInsetPt: 9.0,
            yInsetPt: 2.5
        )
        #expect(abs(overlayMetrics.iconMidY - overlayMetrics.textMidY) <= 0.5)
        #expect(abs(overlayMetrics.leftMarginPx - overlayMetrics.rightMarginPx) <= 2)
    }

    @Test("AppState.movePane reorders 2-pane splits, switches orientation, wraps 3-pane root, and ignores self/no-op moves")
    func movePaneReordersAndReorientsTwoAndThreePaneLayouts() throws {
        let state = makeIsolatedState(name: "move-pane")
        defer { state.detachFromSharedParent() }

        let tab = state.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        state.setActiveTabLayout(.vertical)
        let twoPane = try #require(state.activeTab)
        let paneA = twoPane.visiblePanes[0].id
        let paneB = twoPane.visiblePanes[1].id

        // Self-target and no-op moves are rejected
        #expect(!state.movePane(paneID: paneB, inTab: tab.id, targetPaneID: paneB, edge: .left))
        #expect(!state.movePane(paneID: paneB, inTab: tab.id, targetPaneID: paneA, edge: .right))

        // Drag B onto A's left -> swaps to [B | A] (.vertical)
        #expect(state.movePane(paneID: paneB, inTab: tab.id, targetPaneID: paneA, edge: .left))
        let swapped = try #require(state.activeTab)
        #expect(swapped.layout == .vertical)
        #expect(swapped.customSplitTree == nil)
        #expect(swapped.visiblePanes.map(\.id) == [paneB, paneA])
        #expect(swapped.activePaneID == paneB)

        // Drag B onto A's top -> reorients to [B / A] (.horizontal)
        #expect(state.movePane(paneID: paneB, inTab: tab.id, targetPaneID: paneA, edge: .top))
        let stacked = try #require(state.activeTab)
        #expect(stacked.layout == .horizontal)
        #expect(stacked.customSplitTree == nil)
        #expect(stacked.visiblePanes.map(\.id) == [paneB, paneA])

        // 3-pane .leftOneRightTwo: move C onto A's bottom -> .leftTwoRightOne, then wrapRoot .top -> .topOneBottomTwo
        state.setActiveTabLayout(.leftOneRightTwo)
        let threePane = try #require(state.activeTab)
        let pA = threePane.visiblePanes[0].id
        let pB = threePane.visiblePanes[1].id
        let pC = threePane.visiblePanes[2].id

        #expect(state.movePane(paneID: pC, inTab: tab.id, targetPaneID: pA, edge: .bottom))
        let leftTwo = try #require(state.activeTab)
        #expect(leftTwo.layout == .leftTwoRightOne)
        #expect(leftTwo.visiblePanes.map(\.id) == [pA, pC, pB])

        #expect(state.movePane(paneID: pC, inTab: tab.id, targetPaneID: nil, edge: .top, wrapRoot: true))
        let topOne = try #require(state.activeTab)
        #expect(topOne.layout == .topOneBottomTwo)
        #expect(topOne.visiblePanes.map(\.id) == [pC, pA, pB])
    }

    @Test("PaneTopDragHandleView reveals on top hover, widens on direct hover, and avoids blocking header edges")
    func paneTopDragHandleVisibilityExpansionAndNonBlockingHitTest() {
        let pane = makePane(path: "/tmp")
        let paneView = PaneView(paneID: pane.id)
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)

        // Single-pane mode hides drag handle and lets all top clicks pass through
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(!paneView.topDragHandle.isEnabled)
        #expect(paneView.topDragHandle.isHidden)
        let topCenterInHandle = paneView.topDragHandle.convert(
            NSPoint(x: paneView.topDragHandle.bounds.midX, y: paneView.topDragHandle.bounds.maxY - 6),
            to: paneView.topDragHandle.superview
        )
        #expect(paneView.topDragHandle.hitTest(topCenterInHandle) == nil)

        // Multi-pane mode enables handle but pill remains hidden when not hovered
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(paneView.topDragHandle.isEnabled)
        #expect(!paneView.topDragHandle.isHidden)
        #expect(!paneView.topDragHandle.isPillVisibleForTesting)

        // Top-band hover reveals compact pill (~28pt); direct handle hover expands pill (~52pt)
        paneView.topDragHandle.setPaneTopHoveredForTesting(true)
        #expect(paneView.topDragHandle.isPillVisibleForTesting)
        #expect(!paneView.topDragHandle.isPillExpandedForTesting)
        #expect(abs(paneView.topDragHandle.pillRectForTesting.width - PaneTopDragHandleView.compactPillSize.width) <= 0.5)

        paneView.topDragHandle.setHandleHoveredForTesting(true)
        #expect(paneView.topDragHandle.isPillVisibleForTesting)
        #expect(paneView.topDragHandle.isPillExpandedForTesting)
        #expect(abs(paneView.topDragHandle.pillRectForTesting.width - PaneTopDragHandleView.expandedPillSize.width) <= 0.5)

        // Center pill accepts hits, whereas far left/right outside handleHitRect pass through
        #expect(paneView.topDragHandle.hitTest(topCenterInHandle) === paneView.topDragHandle)
        let farLeft = NSPoint(x: paneView.topDragHandle.frame.minX - 24, y: topCenterInHandle.y)
        let farRight = NSPoint(x: paneView.topDragHandle.frame.maxX + 24, y: topCenterInHandle.y)
        #expect(paneView.topDragHandle.hitTest(farLeft) == nil)
        #expect(paneView.topDragHandle.hitTest(farRight) == nil)

        // Maximizing a split pane disables and hides the handle again
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: true,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(!paneView.topDragHandle.isEnabled)
        #expect(!paneView.topDragHandle.isPillVisibleForTesting)
    }

    @Test("TabDragCoordinator supports pane drag preview over sibling, Esc cancel restore, move drop, and new-window detach")
    func paneDragCoordinatorLiveDockPreviewMoveCancelAndDetach() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        defer { manager.resetForTesting() }

        let state = makeIsolatedState(name: "pane-drag-flow")
        defer { state.detachFromSharedParent() }

        let tab = state.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        state.setActiveTabLayout(.vertical)
        let initialTab = try #require(state.activeTab)
        let paneAID = initialTab.visiblePanes[0].id
        let paneB = initialTab.visiblePanes[1]
        let paneBID = paneB.id

        let controller = MainWindowController(state: state)
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 640), display: false)
        controller.applyInitialSplitPositions()
        controller.tabBarView.isHidden = true
        controller.workspaceGrid.sync(tab: initialTab, alwaysShowHeaders: true, hasSidebar: true, hasPreview: false)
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

        let paneBView = try #require(controller.workspaceGrid.paneView(for: paneBID))
        let paneRects = controller.workspaceGrid.visiblePaneRectsInGrid()
        let rectA = try #require(paneRects.first(where: { $0.paneID == paneAID })?.rect)
        let rectB = try #require(paneRects.first(where: { $0.paneID == paneBID })?.rect)

        let paneBWinRect = paneBView.convert(paneBView.bounds, to: nil)
        let startWinPt = NSPoint(x: paneBWinRect.midX, y: paneBWinRect.maxY - 6)
        let startScreenPt = window.convertPoint(toScreen: startWinPt)

        TabDragCoordinator.shared.beginPaneDrag(
            pane: paneB,
            inTabID: tab.id,
            paneTitle: WindowTab(layout: .single, panes: [paneB], activePaneID: paneBID).displayTitle,
            paneSymbolName: "folder.fill",
            sourcePaneView: paneBView,
            sourceState: state,
            paneRectInWindow: paneBWinRect,
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        #expect(TabDragCoordinator.shared.isDragging)
        #expect(paneBView.isDragSourceDimmedForTesting)

        // Hover inside B's own rect yields .none and no dock overlay
        let insideBWinPt = controller.workspaceGrid.convert(NSPoint(x: rectB.midX, y: rectB.midY), to: nil)
        TabDragCoordinator.shared.updateDrag(atScreenPoint: window.convertPoint(toScreen: insideBWinPt))
        #expect(TabDragCoordinator.shared.currentDestinationForTesting == TabDragDestination.none)
        #expect(controller.workspaceGrid.dockOverlayViewForTesting.previewRect == nil)

        // Hover top edge of A previews .splitPane(.top)
        let topOfAGridPt = NSPoint(x: rectA.midX, y: rectA.maxY - 24)
        let topOfAScreenPt = window.convertPoint(toScreen: controller.workspaceGrid.convert(topOfAGridPt, to: nil))
        TabDragCoordinator.shared.updateDrag(atScreenPoint: topOfAScreenPt)
        if case .splitPane(_, let targetPane, let edge, _) = TabDragCoordinator.shared.currentDestinationForTesting {
            #expect(targetPane == paneAID)
            #expect(edge == .top)
        } else {
            Issue.record("Expected .splitPane(.top) over sibling pane A")
        }
        #expect(controller.workspaceGrid.dockOverlayViewForTesting.edge == .top)

        // Cancel drag restores untouched .vertical layout and clears dim & overlay
        TabDragCoordinator.shared.cancelDrag()
        #expect(!TabDragCoordinator.shared.isDragging)
        #expect(!paneBView.isDragSourceDimmedForTesting)
        #expect(controller.workspaceGrid.dockOverlayViewForTesting.previewRect == nil)
        #expect(state.activeTab?.layout == .vertical)

        // Begin pane drag again and drop onto A's top edge -> converts tab to .horizontal [B / A]
        TabDragCoordinator.shared.beginPaneDrag(
            pane: paneB,
            inTabID: tab.id,
            paneTitle: "Pane B",
            paneSymbolName: "folder.fill",
            sourcePaneView: paneBView,
            sourceState: state,
            paneRectInWindow: paneBWinRect,
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        TabDragCoordinator.shared.endDrag(atScreenPoint: topOfAScreenPt)
        let reoriented = try #require(state.activeTab)
        #expect(reoriented.layout == .horizontal)
        #expect(reoriented.visiblePanes.map(\.id) == [paneBID, paneAID])

        // Re-sync grid and drag B outside window frame -> detaches B into a second window
        controller.workspaceGrid.sync(tab: reoriented, alwaysShowHeaders: true, hasSidebar: true, hasPreview: false)
        window.layoutIfNeeded()
        let updatedPaneBView = try #require(controller.workspaceGrid.paneView(for: paneBID))
        let outsideScreenPt = NSPoint(x: window.frame.maxX + 120, y: window.frame.midY)
        TabDragCoordinator.shared.beginPaneDrag(
            pane: paneB,
            inTabID: tab.id,
            paneTitle: "Pane B",
            paneSymbolName: "folder.fill",
            sourcePaneView: updatedPaneBView,
            sourceState: state,
            paneRectInWindow: updatedPaneBView.convert(updatedPaneBView.bounds, to: nil),
            windowPoint: startWinPt,
            screenPoint: startScreenPt,
            sourceController: controller
        )
        TabDragCoordinator.shared.updateDrag(atScreenPoint: outsideScreenPt)
        if case .newWindow = TabDragCoordinator.shared.currentDestinationForTesting {
            // ok
        } else {
            Issue.record("Expected .newWindow when dragging pane outside window frame")
        }
        TabDragCoordinator.shared.endDrag(atScreenPoint: outsideScreenPt)
        #expect(manager.allControllers.count == 2)
        #expect(state.activeTab?.visiblePanes.map(\.id) == [paneAID])
    }

    @Test("Cmd+W closes active split pane first, then closes tab, and closes detached 1-tab secondary window")
    func cmdWClosesActivePaneFirstThenTabAndSecondaryWindow() throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        var terminateCount = 0
        MainWindowController.terminateAppHandlerForTesting = { terminateCount += 1 }
        defer {
            MainWindowController.terminateAppHandlerForTesting = nil
            manager.resetForTesting()
        }

        let parent = makeIsolatedState(name: "cmdw-smart-close")
        defer { parent.detachFromSharedParent() }

        let tab1 = parent.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        parent.setActiveTabLayout(.vertical)
        let tab2 = parent.addTab(url: URL(fileURLWithPath: "/Applications"), activate: false)
        parent.selectTab(id: tab1.id)

        let splitTab = try #require(parent.activeTab)
        let paneAID = splitTab.visiblePanes[0].id
        let paneBID = splitTab.visiblePanes[1].id
        parent.setActivePane(id: paneBID)

        let primary = MainWindowController(state: parent)
        let primaryWindow = try #require(primary.window)
        primaryWindow.setFrame(NSRect(x: 100, y: 100, width: 920, height: 620), display: false)
        manager.register(primary)
        defer {
            primaryWindow.orderOut(nil)
            primaryWindow.close()
            manager.unregister(primary)
        }

        // First Cmd+W on 2-pane tab closes active pane B, keeps tab 1 & tab 2
        primary.closeCurrentPaneOrTab()
        let afterPaneClose = try #require(parent.activeTab)
        #expect(afterPaneClose.id == tab1.id)
        #expect(!afterPaneClose.isMultiPane)
        #expect(afterPaneClose.visiblePanes.map(\.id) == [paneAID])
        #expect(parent.tabs.count == 2)

        // Closing pane on single-pane tab is a no-op returning false
        #expect(!primary.closePane())

        // Second Cmd+W on now single-pane tab 1 closes tab 1 and activates tab 2
        primary.closeCurrentPaneOrTab()
        #expect(parent.tabs.count == 1)
        #expect(parent.activeTabID == tab2.id)

        // Detached 1-tab secondary window closes completely on Cmd+W
        let extraTab = parent.addTab(url: URL(fileURLWithPath: "/Users"), activate: false)
        let extracted = try #require(parent.extractTab(id: extraTab.id))
        let secondary = manager.createWindow(
            withExtractedTab: extracted,
            nearScreenPoint: NSPoint(x: 300, y: 300),
            parent: parent
        )
        defer {
            secondary.window?.orderOut(nil)
            secondary.window?.close()
            manager.unregister(secondary)
            secondary.state.detachFromSharedParent()
        }
        #expect(manager.allControllers.count == 2)

        secondary.closeCurrentPaneOrTab()
        #expect(manager.controller(for: secondary.state) == nil)
        #expect(manager.allControllers.count == 1)
        #expect(terminateCount == 0)
    }

    @Test("Pane close controls fix header hitTest, keep only top drag handle, and expose blank context menu options")
    func paneCloseControlsHitTestTopQuickActionsAndBlankContextMenu() throws {
        // 1. PaneHeaderBar hitTest accepts both splitLayoutBtn and closeBtn, and hides closeBtn in single-pane
        let barHostView = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: DesignTokens.paneHeaderHeight))
        let bar = PaneHeaderBar(frame: barHostView.bounds)
        barHostView.addSubview(bar)
        var headerCloseCount = 0
        bar.onClosePane = { headerCloseCount += 1 }
        bar.configure(
            url: FileManager.default.homeDirectoryForCurrentUser,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()

        let splitF = bar.splitLayoutButtonForTesting.frame
        let closeF = bar.closeButtonFrameForTesting
        let maxF = bar.maxButtonFrameForTesting
        #expect(!bar.splitLayoutButtonForTesting.isHidden)
        #expect(!bar.closeButtonForTesting.isHidden)
        #expect(closeF.width >= 24 && closeF.height >= 24)
        #expect(closeF.minX - maxF.maxX >= 2)
        #expect(bar.closeButtonForTesting.toolTip?.contains("⌘W") == true)

        let splitHit = bar.hitTest(NSPoint(x: splitF.midX, y: splitF.midY))
        #expect(splitHit === bar.splitLayoutButtonForTesting)
        let closeHit = bar.hitTest(NSPoint(x: closeF.midX, y: closeF.midY))
        #expect(closeHit === bar.closeButtonForTesting)
        #expect(bar.closeButtonForTesting.accessibilityPerformPress() == true)
        #expect(headerCloseCount == 1)

        bar.configure(
            url: FileManager.default.homeDirectoryForCurrentUser,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.closeButtonForTesting.isHidden)
        #expect(bar.closeButtonFrameForTesting == .zero)

        // 2. Multi-pane top hover reveals only centered drag handle; top-right passes through and bottom header handles max/close
        let pane = makePane(path: "/tmp")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let paneView = PaneView(paneID: pane.id)
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        window.contentView = paneView

        var closedPaneIDs: [UUID] = []
        var toggledMaxIDs: [UUID] = []
        paneView.onClosePane = { closedPaneIDs.append($0) }
        paneView.onToggleMaximize = { toggledMaxIDs.append($0) }

        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(paneView.topDragHandle.isHidden)
        #expect(!paneView.topDragHandle.isPillVisibleForTesting)

        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(!paneView.topDragHandle.isHidden)
        #expect(!paneView.topDragHandle.isPillVisibleForTesting)

        paneView.topDragHandle.setPaneTopHoveredForTesting(true)
        #expect(paneView.topDragHandle.isPillVisibleForTesting)
        let topRightHit = paneView.hitTest(NSPoint(x: paneView.bounds.width - 16, y: paneView.bounds.height - 12))
        #expect(topRightHit !== paneView.topDragHandle)
        #expect(topRightHit?.isDescendant(of: paneView.browserView) == true || topRightHit === paneView.browserView)

        #expect(paneView.header.maxButtonForTesting.accessibilityPerformPress() == true)
        #expect(toggledMaxIDs == [pane.id])
        #expect(paneView.header.closeButtonForTesting.accessibilityPerformPress() == true)
        #expect(closedPaneIDs == [pane.id])

        // 3. WorkspaceGridView.splitLayoutMenu marks "关闭此窗格" with Cmd+W
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let secondPane = makePane(path: "/Applications")
        let twoPaneTab = WindowTab(layout: .vertical, panes: [pane, secondPane], activePaneID: pane.id)
        grid.sync(tab: twoPaneTab, alwaysShowHeaders: true, hasSidebar: false, hasPreview: false)
        let splitMenu = grid.splitLayoutMenu(for: pane.id)
        let splitCloseItem = try #require(
            splitMenu.items.first { $0.title == GotooL10n.text("contextMenu.closePane", defaultValue: "Close This Pane") }
        )
        #expect(splitCloseItem.keyEquivalent == "w")
        #expect(splitCloseItem.keyEquivalentModifierMask == [.command])

        // 4. FileContextMenu blank-area menu exposes detach/close only when hasOtherPane == true
        let ctxMenuHelper = FileContextMenu()
        var triggeredActions: [FileContextMenu.ContextAction] = []
        ctxMenuHelper.onAction = { triggeredActions.append($0) }

        let multiBlankMenu = ctxMenuHelper.buildMenu(
            for: [],
            directory: URL(fileURLWithPath: "/tmp"),
            hasClipboard: false,
            hasOtherPane: true,
            pane: pane
        )
        let detachTabTitle = GotooL10n.text("contextMenu.detachPaneToTab", defaultValue: "Split into Standalone Tab")
        let detachWindowTitle = GotooL10n.text("contextMenu.detachPaneToNewWindow", defaultValue: "Move to New Window")
        let closePaneTitle = GotooL10n.text("contextMenu.closePane", defaultValue: "Close Current Pane")
        #expect(GotooL10n.text("contextMenu.detachPaneToTab", localeIdentifier: "zh-Hans") == "拆分为独立标签页")
        #expect(GotooL10n.text("contextMenu.detachPaneToNewWindow", localeIdentifier: "zh-Hans") == "移至新窗口")
        #expect(GotooL10n.text("contextMenu.closePane", localeIdentifier: "zh-Hans") == "关闭当前窗格")

        let multiTitles = multiBlankMenu.items.map(\.title)
        #expect(multiTitles.contains(detachTabTitle))
        #expect(multiTitles.contains(detachWindowTitle))
        let blankCloseItem = try #require(multiBlankMenu.items.first { $0.title == closePaneTitle })
        #expect(blankCloseItem.keyEquivalent == "w")
        #expect(blankCloseItem.keyEquivalentModifierMask == [.command])

        let closeItemIdx = try #require(multiBlankMenu.items.firstIndex(where: { $0 === blankCloseItem }))
        multiBlankMenu.performActionForItem(at: closeItemIdx)
        #expect(
            triggeredActions.contains {
                if case .closePane = $0 { return true }; return false
            })

        let singleBlankMenu = ctxMenuHelper.buildMenu(
            for: [],
            directory: URL(fileURLWithPath: "/tmp"),
            hasClipboard: false,
            hasOtherPane: false,
            pane: pane
        )
        let singleTitles = singleBlankMenu.items.map(\.title)
        #expect(!singleTitles.contains(closePaneTitle))
        #expect(!singleTitles.contains(detachTabTitle))
        #expect(!singleTitles.contains(detachWindowTitle))
    }

    @Test("Cmd+W on last pane closes window without quitting app, or prompts confirmation when terminal has running tasks")
    func cmdWOnLastPaneQuitsAppOrConfirmsWhenTerminalHasRunningTasks() async throws {
        let manager = GotooWindowManager.shared
        manager.resetForTesting()
        var terminateCount = 0
        MainWindowController.terminateAppHandlerForTesting = { terminateCount += 1 }
        WindowSheetCoordinator.confirmHandlerForTesting = nil
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            MainWindowController.terminateAppHandlerForTesting = nil
            manager.resetForTesting()
        }

        // Case A: Last remaining window + 1 tab + 1 pane + NO running terminal tasks -> closes window, app keeps running
        let stateA = makeIsolatedState(name: "cmdw-quit-idle")
        defer { stateA.detachFromSharedParent() }
        stateA.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let ctrlA = MainWindowController(state: stateA)
        let winA = try #require(ctrlA.window)
        manager.register(ctrlA)
        defer {
            winA.orderOut(nil)
            winA.close()
            ctrlA.terminalPanel.terminateSession()
            manager.unregister(ctrlA)
        }

        #expect(!ctrlA.terminalPanel.hasRunningTasks)
        var confirmPrompts: [(title: String, message: String)] = []
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, _, _ in
            confirmPrompts.append((title, message))
            return false
        }

        ctrlA.closeCurrentPaneOrTab()
        #expect(confirmPrompts.isEmpty)
        #expect(manager.controller(for: stateA) == nil)
        #expect(terminateCount == 0)

        // Case B: Running terminal tasks + user cancels -> confirms, keeps window open, does NOT quit
        let stateB = makeIsolatedState(name: "cmdw-quit-confirm")
        defer { stateB.detachFromSharedParent() }
        stateB.addTab(url: URL(fileURLWithPath: "/tmp"), activate: true)
        let ctrlB = MainWindowController(state: stateB)
        let winB = try #require(ctrlB.window)
        manager.register(ctrlB)
        defer {
            ctrlB.pendingCloseConfirmationTaskForTesting?.cancel()
            winB.orderOut(nil)
            winB.close()
            ctrlB.terminalPanel.terminateSession()
            manager.unregister(ctrlB)
        }

        ctrlB.terminalPanel.runningTaskDescriptionsForTestingOverride = ["Gotoo（swift build）"]
        #expect(ctrlB.terminalPanel.hasRunningTasks)
        // windowShouldClose rejects direct red-button close and initiates confirmation
        #expect(ctrlB.windowShouldClose(winB) == false)
        await ctrlB.pendingCloseConfirmationTaskForTesting?.value

        #expect(confirmPrompts.count == 1)
        #expect(confirmPrompts[0].title.contains("终端仍有任务"))
        #expect(confirmPrompts[0].message.contains("swift build"))
        #expect(manager.controller(for: stateB) === ctrlB)
        #expect(terminateCount == 0)

        // Case C: Running terminal tasks + user confirms -> closes window while app stays running
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, _, _ in
            confirmPrompts.append((title, message))
            return true
        }
        ctrlB.closeCurrentPaneOrTab()
        await ctrlB.pendingCloseConfirmationTaskForTesting?.value

        #expect(confirmPrompts.count == 2)
        #expect(manager.controller(for: stateB) == nil)
        #expect(terminateCount == 0)
    }

    @Test("PaneTopDragHandleView meets 24pt target height, preserves edge pass-through, and opens layout menu on click")
    func paneTopDragHandleTargetSizePassThroughAndClickMenu() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 420, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let pane = makePane(path: "/tmp")
        let paneView = PaneView(paneID: pane.id)
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        window.contentView = paneView

        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()

        let handle = paneView.topDragHandle
        #expect(handle.isEnabled)
        #expect(!handle.isHidden)
        #expect(handle.frame.height >= DesignTokens.minPointerTarget)
        #expect(handle.handleHitRect.height >= DesignTokens.minPointerTarget)
        #expect(handle.onOpenLayoutMenu != nil)

        let centerInHandle = NSPoint(x: handle.handleHitRect.midX, y: handle.handleHitRect.midY)
        let centerInSuperview = handle.convert(centerInHandle, to: handle.superview)
        #expect(handle.hitTest(centerInSuperview) === handle)

        let leftOutside = NSPoint(x: handle.frame.minX - 24, y: centerInSuperview.y)
        let rightOutside = NSPoint(x: handle.frame.maxX + 24, y: centerInSuperview.y)
        #expect(handle.hitTest(leftOutside) == nil)
        #expect(handle.hitTest(rightOutside) == nil)

        var openMenuCount = 0
        var beginDragCount = 0
        var endDragCount = 0
        handle.onOpenLayoutMenu = { openMenuCount += 1 }
        handle.onBeginDrag = { _, _ in beginDragCount += 1 }
        handle.onEndDrag = { _ in endDragCount += 1 }

        let centerInWindow = handle.convert(centerInHandle, to: nil)
        let clickDown = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let clickUp = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: 0.05,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )
        )
        handle.mouseDown(with: clickDown)
        handle.mouseUp(with: clickUp)
        #expect(openMenuCount == 1)
        #expect(beginDragCount == 0)
        #expect(endDragCount == 0)

        // Dragging past dragThreshold triggers drag callbacks instead of opening the menu
        let dragPoint = NSPoint(x: centerInWindow.x + TabDragGeometry.dragThreshold + 12, y: centerInWindow.y)
        let dragDown = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: 0.1,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let dragMove = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: dragPoint,
                modifierFlags: [],
                timestamp: 0.15,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let dragUp = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: dragPoint,
                modifierFlags: [],
                timestamp: 0.2,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1.0
            )
        )
        handle.mouseDown(with: dragDown)
        handle.mouseDragged(with: dragMove)
        handle.mouseUp(with: dragUp)
        #expect(beginDragCount == 1)
        #expect(endDragCount == 1)
        #expect(openMenuCount == 1)
    }

    @Test("PaneTopDragHandleView visible pill states meet 3:1 WCAG contrast across all light and dark themes without static borders")
    func paneTopDragHandlePillContrastAndSplitMenuAlternatives() throws {
        let visibleStates: [PaneTopDragHandleView.PillVisualState] = [.compact, .expanded, .focused, .dragging]
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: false)
                for state in visibleStates {
                    let color = PaneTopDragHandleView.pillColor(for: state, theme: theme)
                    let ratio = color.wcagContrastRatio(over: theme.canvasBackground)
                    #expect(ratio >= 3.0, "Pill state \(state) contrast \(ratio) < 3.0 for \(preset) isDark=\(isDark)")
                }
            }
        }

        let paneA = makePane(path: "/tmp")
        let paneB = makePane(path: "/tmp")
        let tab = WindowTab(layout: .vertical, panes: [paneA, paneB], activePaneID: paneA.id)
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        grid.sync(tab: tab, alwaysShowHeaders: true, hasSidebar: false, hasPreview: false)
        grid.layoutSubtreeIfNeeded()

        let paneViewA = try #require(grid.paneViews[paneA.id])
        #expect(paneViewA.topDragHandle.pillBorderWidthForTesting == 0)

        let menu = grid.splitLayoutMenu(for: paneA.id)
        let titles = menu.items.map(\.title)
        let hasResizeAction = titles.contains(where: { $0.contains("40pt") })
        let hasRatioPreset = titles.contains(where: { $0.contains("50%") })
        let hasBalanceAction = titles.contains(GotooL10n.text("workspace.splitMenu.balanceAll", defaultValue: "Balance All Panes"))
        let moveItem = menu.items.first(where: { $0.submenu != nil })
        let hasRepositionSubmenu = (moveItem?.submenu?.items.isEmpty == false)
        #expect(hasResizeAction)
        #expect(hasRatioPreset)
        #expect(hasBalanceAction)
        #expect(hasRepositionSubmenu)
    }
}
