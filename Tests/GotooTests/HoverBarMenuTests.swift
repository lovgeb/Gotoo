import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("HoverBarMenuTests")
struct HoverBarMenuTests {

    @MainActor
    private func makeHostWindow(width: CGFloat = 1120, height: CGFloat = 720) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        return win
    }

    @MainActor
    @Test("HoverMenuPanelPlacement honors preferAbove and flips near screen edges")
    func placementDirectionAndEdgeFlip() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 260, height: 220)

        let topAnchor = NSRect(x: 600, y: 820, width: 26, height: 26)
        let topPlacement = HoverMenuPanelPlacement.compute(
            contentSize: size,
            anchorScreenRect: topAnchor,
            visibleScreenFrame: screen,
            preferAbove: false
        )
        #expect(topPlacement.direction == .below)
        #expect(topPlacement.frame.maxY <= topAnchor.minY)

        let bottomAnchor = NSRect(x: 600, y: 40, width: 26, height: 20)
        let bottomPlacement = HoverMenuPanelPlacement.compute(
            contentSize: size,
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen,
            preferAbove: true
        )
        #expect(bottomPlacement.direction == .above)
        #expect(bottomPlacement.frame.minY >= bottomAnchor.maxY)

        // 顶部锚点如果空间不足且上方足够时自动向上翻转
        let tightBottomAnchor = NSRect(x: 600, y: 80, width: 26, height: 26)
        let flippedUp = HoverMenuPanelPlacement.compute(
            contentSize: size,
            anchorScreenRect: tightBottomAnchor,
            visibleScreenFrame: screen,
            preferAbove: false
        )
        #expect(flippedUp.direction == .above)
    }

    @MainActor
    @Test("ToolbarView pure-menu hover opens below, switches horizontally, and preserves dual-mode clicks")
    func toolbarHoverPureAndDualModeBehavior() {
        let win = makeHostWindow(width: 1120, height: 720)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 680, width: 1120, height: 40))
        toolbar.hoverMenusEnabled = true
        toolbar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        win.contentView?.addSubview(toolbar)
        toolbar.layoutSubtreeIfNeeded()
        defer { toolbar.dismissHoverMenus() }

        var darkToggleCount = 0
        var openTerminalCount = 0
        toolbar.onToggleDarkMode = { darkToggleCount += 1 }
        toolbar.onOpenTerminal = { openTerminalCount += 1 }

        // 1. 悬停排序按钮 -> 向下弹出且包含实时快捷键
        toolbar.simulateHoverTriggerForTesting(.sort, hovered: true, immediate: true)
        #expect(toolbar.activeHoverTriggerForTesting == .sort)
        #expect(toolbar.hoverCoordinator.activeDirection == .below)
        let sortItems = toolbar.hoverMenuItemsForTesting()
        #expect(sortItems.contains { $0.id == "sort-reverse" && $0.shortcut == AppState.shared.binding(for: .toggleSortDirection).displayString })

        // 2. 横向滑过布局 -> 外观 -> 终端，无需等待延迟直接切换
        toolbar.simulateHoverTriggerForTesting(.layout, hovered: true, immediate: false)
        #expect(toolbar.activeHoverTriggerForTesting == .layout)
        toolbar.simulateHoverTriggerForTesting(.appearance, hovered: true, immediate: false)
        #expect(toolbar.activeHoverTriggerForTesting == .appearance)

        // 3. 双模按钮左键点击：立即收起菜单并执行主操作（深浅色切换）
        toolbar.clickTriggerForTesting(.appearance)
        #expect(darkToggleCount == 1)
        #expect(toolbar.activeHoverTriggerForTesting == nil)

        // 4. 双模按钮（终端）悬停弹出、左键直接打开默认终端、右键直接钉住菜单
        toolbar.simulateHoverTriggerForTesting(.terminal, hovered: true, immediate: true)
        #expect(toolbar.activeHoverTriggerForTesting == .terminal)
        toolbar.clickTriggerForTesting(.terminal)
        #expect(openTerminalCount == 1)
        #expect(toolbar.activeHoverTriggerForTesting == nil)

        toolbar.rightClickTriggerForTesting(.terminal)
        #expect(toolbar.activeHoverTriggerForTesting == .terminal)
        #expect(toolbar.hoverCoordinator.isPinned == true)
    }

    @MainActor
    @Test("StatusBarView taskButton opens above on hover, keeps left-click window launch, and supports right-click pin")
    func statusBarTaskHoverAndDualMode() {
        let win = makeHostWindow(width: 980, height: 720)
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 980, height: 28))
        statusBar.hoverMenusEnabled = true
        statusBar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        win.contentView?.addSubview(statusBar)
        statusBar.layoutSubtreeIfNeeded()
        defer { statusBar.dismissHoverMenus() }

        var openTasksCount = 0
        statusBar.onOpenTasks = { openTasksCount += 1 }

        statusBar.simulateTaskHoverForTesting(true, immediate: true)
        #expect(statusBar.activeHoverTriggerForTesting == .tasks)
        #expect(statusBar.hoverCoordinator.activeDirection == .above)
        let items = statusBar.hoverMenuItemsForTesting()
        #expect(items.contains { $0.id == "task-open-window" })

        statusBar.clickTaskButtonForTesting()
        #expect(openTasksCount == 1)
        #expect(statusBar.activeHoverTriggerForTesting == nil)

        statusBar.rightClickTaskButtonForTesting()
        #expect(statusBar.activeHoverTriggerForTesting == .tasks)
        #expect(statusBar.hoverCoordinator.isPinned == true)
    }

    @MainActor
    @Test("Click-only buttons never open hover menus on pointer hover")
    func clickOnlyButtonsDoNotTriggerHoverMenus() {
        let win = makeHostWindow(width: 1120, height: 720)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 680, width: 1120, height: 40))
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1120, height: 28))
        toolbar.hoverMenusEnabled = true
        statusBar.hoverMenusEnabled = true
        win.contentView?.addSubview(toolbar)
        win.contentView?.addSubview(statusBar)
        defer {
            toolbar.dismissHoverMenus()
            statusBar.dismissHoverMenus()
        }

        for id in ["back", "forward", "up", "sync", "stash", "preview"] {
            toolbar.clickNonHoverButtonForTesting(id)
            #expect(toolbar.activeHoverTriggerForTesting == nil)
        }
        for id in ["aiOrganize", "aiInbox", "aiDedupe", "aiTimeline"] {
            statusBar.simulateNonHoverButtonHoverForTesting(id)
            #expect(statusBar.activeHoverTriggerForTesting == nil)
        }
    }

    @MainActor
    @Test("Cross-bar mutual exclusion ensures only one hover menu is visible at a time")
    func crossBarMutualExclusion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-hover-mutex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sample = dir.appendingPathComponent("doc.txt")
        try Data("ok".utf8).write(to: sample)

        let win = makeHostWindow(width: 1120, height: 720)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 680, width: 1120, height: 40))
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1120, height: 28))
        let stash = StashShelfView(frame: NSRect(x: 0, y: 32, width: 1120, height: 56))
        toolbar.hoverMenusEnabled = true
        statusBar.hoverMenusEnabled = true
        toolbar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        statusBar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        stash.hoverCoordinator.bypassAppActiveCheckForTesting = true
        stash.setEntries([FileService.makeEntry(for: sample)])
        win.contentView?.addSubview(toolbar)
        win.contentView?.addSubview(statusBar)
        win.contentView?.addSubview(stash)
        defer { HoverMenuPresentationRegistry.shared.dismissAll() }

        toolbar.simulateHoverTriggerForTesting(.sort, hovered: true, immediate: true)
        #expect(toolbar.hoverCoordinator.isPanelVisible == true)

        statusBar.simulateTaskHoverForTesting(true, immediate: true)
        #expect(statusBar.hoverCoordinator.isPanelVisible == true)
        #expect(toolbar.hoverCoordinator.isPanelVisible == false)

        stash.simulateHoverTriggerForTesting(.more, hovered: true, immediate: true)
        #expect(stash.hoverCoordinator.isPanelVisible == true)
        #expect(statusBar.hoverCoordinator.isPanelVisible == false)

        toolbar.simulateHoverTriggerForTesting(.layout, hovered: true, immediate: true)
        #expect(toolbar.hoverCoordinator.isPanelVisible == true)
        #expect(stash.hoverCoordinator.isPanelVisible == false)
    }

    @MainActor
    @Test("WorkspacePopoverController hover preview opens without stealing key focus and promotes to pin on click")
    func workspaceHoverPreviewDoesNotStealFocus() {
        let win = makeHostWindow(width: 1000, height: 640)
        let btn = WorkspaceSwitcherButton(frame: NSRect(x: 90, y: 600, width: 120, height: 26))
        win.contentView?.addSubview(btn)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        defer { popover.closePopover() }

        popover.handleAnchorHoverChanged(isHovered: true, from: btn, immediateForTesting: true)
        #expect(popover.isShown == true)
        #expect(popover.isHoverPreview == true)
        #expect(popover.isPinned == false)
        #expect(popover.panelForTesting?.isKeyWindow == false)

        // 点击在防抖窗内转 Pin，而不立刻关闭
        popover.handleAnchorClicked(from: btn)
        #expect(popover.isShown == true)
        #expect(popover.isPinned == true)
        #expect(popover.isHoverPreview == false)
    }

    @MainActor
    @Test("UserSettings.hoverBarMenusEnabled defaults to true and disabling prevents hover auto-open while keeping click menus")
    func hoverBarMenusSettingPersistenceAndToggle() throws {
        let legacyJSON = Data(#"{"themePreset":"Nordic"}"#.utf8)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decoded.hoverBarMenusEnabled == true)

        let win = makeHostWindow(width: 1120, height: 720)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 680, width: 1120, height: 40))
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1120, height: 28))
        toolbar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        statusBar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        win.contentView?.addSubview(toolbar)
        win.contentView?.addSubview(statusBar)
        defer { HoverMenuPresentationRegistry.shared.dismissAll() }

        toolbar.hoverMenusEnabled = false
        statusBar.hoverMenusEnabled = false
        toolbar.simulateHoverTriggerForTesting(.sort, hovered: true, immediate: true)
        statusBar.simulateTaskHoverForTesting(true, immediate: true)
        #expect(toolbar.activeHoverTriggerForTesting == nil)
        #expect(statusBar.activeHoverTriggerForTesting == nil)

        // 关闭悬停开关后，点击纯菜单按钮仍可正常弹出
        toolbar.clickTriggerForTesting(.sort)
        #expect(toolbar.activeHoverTriggerForTesting == .sort)
        #expect(toolbar.hoverCoordinator.isPinned == true)
    }
}
