import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("SinglePointerControlsTests")
struct SinglePointerControlsTests {

    @MainActor
    private final class FixedBoundsSplitDelegate: NSObject, NSSplitViewDelegate {
        let minCoord: CGFloat
        let maxCoord: CGFloat

        init(minCoord: CGFloat, maxCoord: CGFloat) {
            self.minCoord = minCoord
            self.maxCoord = maxCoord
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            minCoord
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            maxCoord
        }
    }

    @MainActor
    @Test("GotooCanvasSplitView stepDivider, setDividerRatio, and equalizeDividers clamp via NSSplitViewDelegate")
    func canvasSplitViewClampingAndControls() {
        let split = GotooCanvasSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 400), dividerThickness: 6)
        split.isVertical = true
        let delegate = FixedBoundsSplitDelegate(minCoord: 120, maxCoord: 520)
        split.delegate = delegate

        let left = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let right = NSView(frame: NSRect(x: 306, y: 0, width: 494, height: 400))
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        split.layoutSubtreeIfNeeded()

        var changeEvents: [Int] = []
        split.onProgrammaticDividerDidChange = { idx in changeEvents.append(idx) }

        let steppedUp = split.stepDivider(at: 0, delta: 40)
        #expect(steppedUp == 340)
        #expect(changeEvents.count == 1)

        // Stepping beyond maxCoord clamps to 520
        let clampedMax = split.stepDivider(at: 0, delta: 500)
        #expect(clampedMax == 520)

        // Stepping below minCoord clamps to 120
        let clampedMin = split.stepDivider(at: 0, delta: -600)
        #expect(clampedMin == 120)

        // Ratio preset respects bounds
        let ratioPos = split.setDividerRatio(0.5, at: 0)
        #expect(ratioPos != nil)
        if let ratioPos {
            #expect(ratioPos >= 120 && ratioPos <= 520)
        }

        split.equalizeDividers()
        if let eqPos = split.dividerPosition(at: 0) {
            #expect(abs(eqPos - 397) <= 2)
        }

        let menu = split.dividerActionMenu(forDividerAt: 0)
        #expect(menu.autoenablesItems == false)
        #expect(menu.items.count >= 8)
        #expect(split.subviews.count == 2)
    }

    @MainActor
    @Test("WorkspaceGridView exposes balanceSplitDividers, 160pt clamping, and PaneHeaderBar split layout button")
    func workspaceGridSplitControlsAndClamping() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let p1 = PaneState(currentURL: home)
        let p2 = PaneState(currentURL: home)
        let tab = WindowTab(layout: .vertical, panes: [p1, p2], activePaneID: p1.id)

        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        grid.sync(tab: tab, alwaysShowHeaders: true, hasSidebar: false, hasPreview: false)
        grid.layoutSubtreeIfNeeded()

        guard let paneView = grid.paneView(for: p1.id) else {
            Issue.record("Expected paneView for pane 1")
            return
        }
        let splitBtn = paneView.header.splitLayoutButtonForTesting
        #expect(splitBtn.isHidden == false)
        #expect(splitBtn.acceptsKeyboardFocus == true)
        #expect(splitBtn.accessibilityLabel() == "调整分栏比例")

        let menu = grid.splitLayoutMenu(for: p1.id)
        #expect(menu.items.contains { $0.title == "均分所有窗格" })

        let clampedMin = grid.stepSplit(for: p1.id, vertical: true, delta: -2000)
        #expect(clampedMin != nil)
        if let clampedMin {
            #expect(clampedMin >= 160)
        }

        let clampedMax = grid.stepSplit(for: p1.id, vertical: true, delta: 2000)
        #expect(clampedMax != nil)
        if let clampedMax, let rootSplit = grid.rootSplitForTesting {
            #expect(clampedMax <= rootSplit.bounds.width - 160)
        }

        grid.balanceSplitDividers()
        if let rootSplit = grid.rootSplitForTesting, let pos = rootSplit.dividerPosition(at: 0) {
            let expected = floor((rootSplit.bounds.width - rootSplit.dividerThickness) / 2)
            #expect(abs(pos - expected) <= 2)
        }
    }

    @MainActor
    @Test("TransactionTimelineWindowController clamps split divider to 144pt/172pt embedded bounds")
    func timelineSplitDelegateClamping() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-timeline-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("tx.sqlite"))
        let journal = TransactionJournal(database: db)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 780, height: 240)
        ctrl.rootView.layoutSubtreeIfNeeded()

        let split = ctrl.splitViewForTesting
        #expect(split.delegate === ctrl)
        let total = split.bounds.width
        #expect(total >= 700)

        let minClamped = split.clampedDividerPosition(10, at: 0)
        #expect(minClamped == 144)

        let maxClamped = split.clampedDividerPosition(total, at: 0)
        let expectedMax = total - split.dividerThickness - 172
        #expect(maxClamped == expectedMax)
    }

    @MainActor
    @Test("SpatialCanvasView single-pointer zoom and pan buttons clamp to 0.6x...1.8x and reset cleanly")
    func spatialCanvasZoomAndPanControls() {
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()

        #expect(canvas.zoomOutButtonForTesting.isHidden == false)
        #expect(canvas.zoomResetButtonForTesting.isHidden == false)
        #expect(canvas.zoomInButtonForTesting.isHidden == false)
        #expect(canvas.zoomResetButtonForTesting.title == "100%")
        #expect(canvas.zoomOutButtonForTesting.acceptsKeyboardFocus == true)
        #expect(canvas.panUpButtonForTesting.acceptsKeyboardFocus == true)

        // Zoom in up to 1.8x ceiling
        for _ in 0..<10 {
            _ = canvas.zoomInButtonForTesting.accessibilityPerformPress()
        }
        #expect(abs(canvas.relationZoomForTesting - 1.8) < 0.001)
        #expect(canvas.zoomResetButtonForTesting.title == "180%")
        #expect(canvas.zoomInButtonForTesting.isEnabled == false)

        // Zoom out down to 0.6x floor
        for _ in 0..<15 {
            _ = canvas.zoomOutButtonForTesting.accessibilityPerformPress()
        }
        #expect(abs(canvas.relationZoomForTesting - 0.6) < 0.001)
        #expect(canvas.zoomResetButtonForTesting.title == "60%")
        #expect(canvas.zoomOutButtonForTesting.isEnabled == false)

        // Directional panning
        _ = canvas.panUpButtonForTesting.accessibilityPerformPress()
        let afterUp = canvas.relationPanOffsetForTesting
        #expect(afterUp.y < 0)

        _ = canvas.panRightButtonForTesting.accessibilityPerformPress()
        let afterRight = canvas.relationPanOffsetForTesting
        #expect(afterRight.x < 0)

        _ = canvas.panLeftButtonForTesting.accessibilityPerformPress()
        #expect(canvas.relationPanOffsetForTesting.x == 0)

        _ = canvas.panDownButtonForTesting.accessibilityPerformPress()
        #expect(canvas.relationPanOffsetForTesting.y == 0)

        // Center button resets both zoom and pan
        _ = canvas.panRightButtonForTesting.accessibilityPerformPress()
        _ = canvas.panCenterButtonForTesting.accessibilityPerformPress()
        #expect(abs(canvas.relationZoomForTesting - 1.0) < 0.001)
        #expect(canvas.relationPanOffsetForTesting == .zero)
        #expect(canvas.zoomResetButtonForTesting.title == "100%")
    }

    @MainActor
    @Test("TabBarView reorder menu and AppState.moveTab enforce index 0, last index, and pinned boundaries")
    func tabBarReorderBoundsAndActions() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let p0 = WindowTab(customTitle: "P0", isPinned: true, layout: .single, panes: [PaneState(currentURL: home)])
        let p1 = WindowTab(customTitle: "P1", isPinned: true, layout: .single, panes: [PaneState(currentURL: home)])
        let u0 = WindowTab(customTitle: "U0", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        let u1 = WindowTab(customTitle: "U1", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        let u2 = WindowTab(customTitle: "U2", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        let allTabs = [p0, p1, u0, u1, u2]

        #expect(TabBarView.allowedMoveRange(forIndex: 0, in: allTabs) == 0...1)
        #expect(TabBarView.allowedMoveRange(forIndex: 1, in: allTabs) == 0...1)
        #expect(TabBarView.allowedMoveRange(forIndex: 2, in: allTabs) == 2...4)
        #expect(TabBarView.allowedMoveRange(forIndex: 4, in: allTabs) == 2...4)

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 620, height: DesignTokens.tabBarHeight))
        tabBar.setTabs(allTabs, activeID: u0.id)
        tabBar.layoutSubtreeIfNeeded()
        #expect(tabBar.subviews.isEmpty)

        // Index 0 (first pinned): Left & Start disabled; Right & End enabled
        let p0Menu = tabBar.reorderMenu(forTabAt: 0)
        #expect(p0Menu.items[0].isEnabled == false)
        #expect(p0Menu.items[1].isEnabled == true)
        #expect(p0Menu.items[2].isEnabled == false)
        #expect(p0Menu.items[3].isEnabled == true)

        // Index 1 (last pinned): Left & Start enabled; Right & End disabled (pinned boundary)
        let p1Menu = tabBar.reorderMenu(forTabAt: 1)
        #expect(p1Menu.items[0].isEnabled == true)
        #expect(p1Menu.items[1].isEnabled == false)
        #expect(p1Menu.items[2].isEnabled == true)
        #expect(p1Menu.items[3].isEnabled == false)

        // Index 2 (first unpinned): Left & Start disabled (pinned boundary); Right & End enabled
        let u0Menu = tabBar.reorderMenu(forTabAt: 2)
        #expect(u0Menu.items[0].isEnabled == false)
        #expect(u0Menu.items[1].isEnabled == true)
        #expect(u0Menu.items[2].isEnabled == false)
        #expect(u0Menu.items[3].isEnabled == true)

        // Index 4 (last unpinned): Left & Start enabled; Right & End disabled
        let u2Menu = tabBar.reorderMenu(forTabAt: 4)
        #expect(u2Menu.items[0].isEnabled == true)
        #expect(u2Menu.items[1].isEnabled == false)
        #expect(u2Menu.items[2].isEnabled == true)
        #expect(u2Menu.items[3].isEnabled == false)

        // Verify onMoveTab fires when triggering menu item
        var capturedMove: (Int, Int)?
        tabBar.onMoveTab = { from, to in capturedMove = (from, to) }
        if let action = u0Menu.items[1].action, let target = u0Menu.items[1].target as? NSObject {
            _ = target.perform(action, with: u0Menu.items[1])
        }
        #expect(capturedMove?.0 == 2)
        #expect(capturedMove?.1 == 3)
    }

    @MainActor
    @Test("AppState.moveTab moves within pinned/unpinned groups and blocks cross-boundary moves")
    func appStateMoveTabRespectsPinnedBoundaries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-tab-move-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let p0 = WindowTab(customTitle: "P0", isPinned: true, layout: .single, panes: [PaneState(currentURL: home)])
        let p1 = WindowTab(customTitle: "P1", isPinned: true, layout: .single, panes: [PaneState(currentURL: home)])
        let u0 = WindowTab(customTitle: "U0", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        let u1 = WindowTab(customTitle: "U1", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        state.setTabsForTesting([p0, p1, u0, u1], activeID: u0.id)

        // Cross-boundary move (pinned -> unpinned) is rejected
        state.moveTab(from: 1, to: 2)
        #expect(state.tabs.map(\.id) == [p0.id, p1.id, u0.id, u1.id])

        // Move within pinned group succeeds
        state.moveTab(from: 0, to: 1)
        #expect(state.tabs.map(\.id) == [p1.id, p0.id, u0.id, u1.id])

        // Move within unpinned group succeeds
        state.moveTab(from: 2, to: 3)
        #expect(state.tabs.map(\.id) == [p1.id, p0.id, u1.id, u0.id])
    }

    @MainActor
    @Test("SpatialCanvasView RelationMapCanvasView scales node typography and spacing without overlap when zoomed out")
    func spatialCanvasRelationNodeTypographyDoesNotOverlapWhenZoomedOut() {
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()

        for zoom in [CGFloat(0.6), CGFloat(0.8), CGFloat(1.0), CGFloat(1.4), CGFloat(1.8)] {
            for isFocus in [true, false] {
                let layout = canvas.relationNodeTextLayoutForTesting(atZoom: zoom, isFocus: isFocus)
                #expect(layout.titleRect.minY >= layout.subtitleRect.maxY + 2.0)
                #expect(layout.subtitleRect.minY >= layout.cardRect.minY + 3.0)
                #expect(layout.titleRect.maxY <= layout.cardRect.maxY - 3.0)
                #expect(layout.titleFontSize > layout.subtitleFontSize)
            }
        }

        let zoomedOutNeighbor = canvas.relationNodeTextLayoutForTesting(atZoom: 0.6, isFocus: false)
        let standardNeighbor = canvas.relationNodeTextLayoutForTesting(atZoom: 1.0, isFocus: false)
        #expect(zoomedOutNeighbor.titleFontSize < standardNeighbor.titleFontSize)
    }
}
