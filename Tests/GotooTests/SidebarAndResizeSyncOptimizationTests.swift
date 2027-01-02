import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Sidebar Width Cache and Resize/Split Sync Deduplication")
struct SidebarAndResizeSyncOptimizationTests {

    @MainActor
    @Test("SidebarView.preferredFullWidth caches width and invalidates on nodes, collapse, typographyTier, and volumeSpaceDisplay changes")
    func sidebarPreferredFullWidthCacheAndInvalidation() {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.updateSettings { $0 = origSettings }
        }

        state.updateSettings {
            $0.volumeSpaceDisplay = .inline
        }

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 520))

        // Empty nodes returns default width without running row measurement.
        #expect(sidebar.preferredFullWidth() == DesignTokens.sidebarDefaultWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 0)

        let volumeChild = SidebarNode(
            id: "vol-main",
            kind: .volume,
            title: "Macintosh HD",
            iconName: "internaldrive",
            subtitle: "128.4 GB / 512.0 GB"
        )
        let stackedServerChild = SidebarNode(
            id: "srv-prod",
            kind: .server,
            title: "prod",
            iconName: "server.rack",
            subtitle: "deploy@prod-cluster.internal.example"
        )
        #expect(stackedServerChild.usesStackedSubtitleLayout == true)

        let locationSection = SidebarNode(
            id: "sec-loc",
            kind: .section,
            title: "Locations",
            children: [volumeChild, stackedServerChild]
        )
        sidebar.setNodes([locationSection])

        // First call computes; repeated calls hit cache.
        let initialWidth = sidebar.preferredFullWidth()
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 1)
        for _ in 0..<25 {
            #expect(sidebar.preferredFullWidth() == initialWidth)
        }
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 1)

        // Changing volumeSpaceDisplay invalidates via cache key without extra callback.
        state.updateSettings {
            $0.volumeSpaceDisplay = .off
        }
        let widthWithoutCapacitySub = sidebar.preferredFullWidth()
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 2)
        #expect(widthWithoutCapacitySub <= initialWidth)
        #expect(sidebar.preferredFullWidth() == widthWithoutCapacitySub)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 2)

        // Restoring volumeSpaceDisplay recomputes back to the original width.
        state.updateSettings {
            $0.volumeSpaceDisplay = .inline
        }
        #expect(sidebar.preferredFullWidth() == initialWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 3)

        // Changing typographyTier invalidates cache.
        sidebar.setTypographyTier(.compact)
        let compactWidth = sidebar.preferredFullWidth()
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 4)
        #expect(sidebar.preferredFullWidth() == compactWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 4)

        sidebar.setTypographyTier(.standard)
        #expect(sidebar.preferredFullWidth() == initialWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 5)

        // Collapsing and expanding a section invalidates cache.
        sidebar.outlineViewItemDidCollapse(
            Notification(
                name: NSOutlineView.itemDidCollapseNotification,
                object: nil,
                userInfo: ["NSObject": locationSection]
            )
        )
        let collapsedWidth = sidebar.preferredFullWidth()
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 6)
        #expect(collapsedWidth <= initialWidth)
        #expect(sidebar.preferredFullWidth() == collapsedWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 6)

        sidebar.outlineViewItemDidExpand(
            Notification(
                name: NSOutlineView.itemDidExpandNotification,
                object: nil,
                userInfo: ["NSObject": locationSection]
            )
        )
        #expect(sidebar.preferredFullWidth() == initialWidth)
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 7)

        // Updating nodes invalidates cache.
        let widerChild = SidebarNode(
            id: "loc-wide",
            kind: .location,
            title: "VeryLongWorkspaceDirectoryNameForWidthCheck",
            iconName: "folder.fill",
            path: "/tmp"
        )
        let updatedSection = SidebarNode(
            id: "sec-loc",
            kind: .section,
            title: "Locations",
            children: [volumeChild, stackedServerChild, widerChild]
        )
        sidebar.setNodes([updatedSection])
        let expandedWidth = sidebar.preferredFullWidth()
        #expect(sidebar.preferredFullWidthRecomputeCountForTesting == 8)
        #expect(expandedWidth >= initialWidth)
    }

    @MainActor
    @Test("WorkspaceSwitcherButton.configure skips redundant layout and display invalidation on identical state")
    func workspaceSwitcherButtonConfigureNoOpGuard() {
        let button = WorkspaceSwitcherButton(frame: NSRect(x: 0, y: 0, width: 150, height: 26))

        // First configure always applies (initial customTooltipText is nil).
        button.configure(
            title: "Design",
            iconName: "sparkles",
            isNamedWorkspace: true,
            isModified: false,
            changeHint: nil
        )
        #expect(button.configureApplyCountForTesting == 1)
        #expect(button.workspaceTitle == "Design")
        #expect(button.iconName == "sparkles")
        #expect(button.isNamedWorkspace == true)
        #expect(button.isModified == false)
        #expect(button.toolTip == "Design · \(GotooL10n.text("workspace.switcher.status.synced", defaultValue: "Synced"))")

        // Clear dirty flags and re-apply identical inputs -> must be a no-op.
        button.layoutSubtreeIfNeeded()
        button.layer?.displayIfNeeded()
        #expect(button.needsLayout == false)
        #expect(button.layer?.needsDisplay() == false)
        button.configure(
            title: "Design",
            iconName: "sparkles",
            isNamedWorkspace: true,
            isModified: false,
            changeHint: nil
        )
        #expect(button.configureApplyCountForTesting == 1)
        #expect(button.needsLayout == false)
        #expect(button.layer?.needsDisplay() == false)

        // Changing isModified / changeHint triggers update.
        button.configure(
            title: "Design",
            iconName: "sparkles",
            isNamedWorkspace: true,
            isModified: true,
            changeHint: "1 项变动"
        )
        #expect(button.configureApplyCountForTesting == 2)
        #expect(button.toolTip == "Design · 1 项变动")
        #expect(button.needsLayout == true)
        #expect(button.layer?.needsDisplay() == true)

        // Changing only changeHint (tooltip) triggers update.
        button.layoutSubtreeIfNeeded()
        button.layer?.displayIfNeeded()
        button.configure(
            title: "Design",
            iconName: "sparkles",
            isNamedWorkspace: true,
            isModified: true,
            changeHint: "2 项变动"
        )
        #expect(button.configureApplyCountForTesting == 3)
        #expect(button.toolTip == "Design · 2 项变动")

        // Identical call with same changeHint is a no-op again.
        button.layoutSubtreeIfNeeded()
        button.layer?.displayIfNeeded()
        #expect(button.needsLayout == false)
        #expect(button.layer?.needsDisplay() == false)
        button.configure(
            title: "Design",
            iconName: "sparkles",
            isNamedWorkspace: true,
            isModified: true,
            changeHint: "2 项变动"
        )
        #expect(button.configureApplyCountForTesting == 3)
        #expect(button.needsLayout == false)
        #expect(button.layer?.needsDisplay() == false)

        // Changing iconName triggers update.
        button.configure(
            title: "Design",
            iconName: "folder.fill",
            isNamedWorkspace: true,
            isModified: true,
            changeHint: "2 项变动"
        )
        #expect(button.configureApplyCountForTesting == 4)
        #expect(button.iconName == "folder.fill")
    }

    @MainActor
    @Test("MainWindowController deduplicates split zoom sync, debounces resize/move switcher sync, and skips hidden popover reloads")
    func mainWindowControllerResizeAndSplitDeduplication() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()

        // 1. mainSplitView resize calls layoutWorkspaceSwitcher() and syncSidebarZoomButton() once each.
        let layoutBeforeMain = controller.layoutWorkspaceSwitcherCountForTesting
        let zoomBeforeMain = controller.sidebarZoomSyncCountForTesting
        controller.splitViewDidResizeSubviews(
            Notification(name: NSSplitView.didResizeSubviewsNotification, object: controller.mainSplitView)
        )
        #expect(controller.layoutWorkspaceSwitcherCountForTesting - layoutBeforeMain == 1)
        #expect(controller.sidebarZoomSyncCountForTesting - zoomBeforeMain == 1)

        // 2. contentSplitView resize does not re-run layoutWorkspaceSwitcher() or syncSidebarZoomButton().
        let layoutBeforeContent = controller.layoutWorkspaceSwitcherCountForTesting
        let zoomBeforeContent = controller.sidebarZoomSyncCountForTesting
        controller.splitViewDidResizeSubviews(
            Notification(name: NSSplitView.didResizeSubviewsNotification, object: controller.contentSplitView)
        )
        #expect(controller.layoutWorkspaceSwitcherCountForTesting == layoutBeforeContent)
        #expect(controller.sidebarZoomSyncCountForTesting == zoomBeforeContent)

        // 3. Hidden workspacePopover is not reloaded by syncWorkspaceSwitcher().
        let popover = controller.ensureWorkspacePopoverForTesting()
        #expect(popover.isShown == false)
        let reloadsBefore = popover.reloadDataCountForTesting
        controller.syncWorkspaceSwitcher()
        #expect(popover.reloadDataCountForTesting == reloadsBefore)

        // 4. windowDidResize and windowDidMove debounce syncWorkspaceSwitcher(), and windowDidEndLiveResize flushes it once.
        let syncBefore = controller.workspaceSwitcherSyncCountForTesting
        for _ in 0..<12 {
            controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
            controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        }
        #expect(controller.workspaceSwitcherSyncCountForTesting == syncBefore)
        #expect(controller.hasPendingWorkspaceSwitcherSyncForTesting == true)

        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        #expect(controller.hasPendingWorkspaceSwitcherSyncForTesting == false)
        #expect(controller.workspaceSwitcherSyncCountForTesting == syncBefore + 1)

        // 5. windowWillClose cancels any pending debounced switcher sync.
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        #expect(controller.hasPendingWorkspaceSwitcherSyncForTesting == true)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        #expect(controller.hasPendingWorkspaceSwitcherSyncForTesting == false)
    }

    @MainActor
    @Test("Benchmark: cached preferredFullWidth and deduplicated split/resize sync avoid redundant per-frame work")
    func resizeAndSplitDragLatencyBenchmark() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()

        let rows: [SidebarNode] = (0..<24).map { idx in
            if idx % 3 == 0 {
                return SidebarNode(
                    id: "bench-srv-\(idx)",
                    kind: .server,
                    title: "server-\(idx)",
                    iconName: "server.rack",
                    subtitle: "ops@node-\(idx).internal.example"
                )
            }
            return SidebarNode(
                id: "bench-vol-\(idx)",
                kind: .volume,
                title: "Volume \(idx)",
                iconName: "externaldrive",
                subtitle: "64.2 GB / 256.0 GB",
                isEjectable: true
            )
        }
        let section = SidebarNode(id: "sec-bench", kind: .section, title: "Benchmark", children: rows)
        controller.sidebarView.setNodes([section])

        let recomputesBefore = controller.sidebarView.preferredFullWidthRecomputeCountForTesting
        let zoomBefore = controller.sidebarZoomSyncCountForTesting
        let switcherSyncBefore = controller.workspaceSwitcherSyncCountForTesting

        let start = CFAbsoluteTimeGetCurrent()
        let frameCount = 60
        for _ in 0..<frameCount {
            controller.splitViewDidResizeSubviews(
                Notification(name: NSSplitView.didResizeSubviewsNotification, object: controller.mainSplitView)
            )
            controller.splitViewDidResizeSubviews(
                Notification(name: NSSplitView.didResizeSubviewsNotification, object: controller.contentSplitView)
            )
            controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
            controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        }
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        // Sidebar width should compute at most once across all 60 frames.
        #expect(controller.sidebarView.preferredFullWidthRecomputeCountForTesting - recomputesBefore == 1)
        // Only one debounced workspace switcher sync runs on flush at end of live resize.
        #expect(controller.workspaceSwitcherSyncCountForTesting - switcherSyncBefore == 1)
        // No double zoom sync on mainSplitView and no zoom sync on contentSplitView.
        #expect(controller.sidebarZoomSyncCountForTesting - zoomBefore == frameCount * 2 + 1)
        #expect(elapsed < 2.0)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
    }

    @MainActor
    @Test("SidebarView.preferredFullWidth excludes sec-recent and .recent children")
    func sidebarPreferredFullWidthExcludesRecentItems() {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 520))

        let favSection = SidebarNode(
            id: "sec-fav",
            kind: .section,
            title: "个人收藏",
            children: [
                SidebarNode(id: "fav-home", kind: .location, title: "主目录", iconName: "house.fill", path: "/Users/test"),
                SidebarNode(id: "fav-docs", kind: .location, title: "文稿", iconName: "doc.fill", path: "/Users/test/Documents"),
            ]
        )
        let volSection = SidebarNode(
            id: "sec-vol",
            kind: .section,
            title: "磁盘卷",
            children: [
                SidebarNode(id: "vol-root", kind: .volume, title: "Macintosh HD", iconName: "internaldrive", subtitle: "可用 135 GB")
            ]
        )

        sidebar.setNodes([favSection, volSection])
        let baseWidth = sidebar.preferredFullWidth()
        #expect(baseWidth < DesignTokens.sidebarMaxWidth)

        let recentSection = SidebarNode(
            id: "sec-recent",
            kind: .section,
            title: "最近访问",
            children: [
                SidebarNode(
                    id: "recent-1",
                    kind: .recent,
                    title: "gotoo-test-151599FD-91E1-47F8-B872-0D07898015CE",
                    iconName: "clock.arrow.circlepath",
                    path: "/tmp/gotoo-test-151599FD-91E1-47F8-B872-0D07898015CE"
                ),
                SidebarNode(
                    id: "recent-2",
                    kind: .recent,
                    title: "gotoo-test-61CC91D4-CF8D-47EB-9EC5-863B0A6C6A98",
                    iconName: "clock.arrow.circlepath",
                    path: "/tmp/gotoo-test-61CC91D4-CF8D-47EB-9EC5-863B0A6C6A98"
                ),
            ]
        )
        sidebar.setNodes([favSection, volSection, recentSection])
        #expect(sidebar.preferredFullWidth() == baseWidth)

        // Any .recent node in another section is also excluded.
        let mixedSection = SidebarNode(
            id: "sec-custom",
            kind: .section,
            title: "个人收藏",
            children: [
                SidebarNode(id: "fav-home-2", kind: .location, title: "主目录", iconName: "house.fill", path: "/Users/test"),
                SidebarNode(
                    id: "recent-inline",
                    kind: .recent,
                    title: "VeryLongRecentDirectoryName-151599FD-91E1-47F8-B872-0D07898015CE",
                    iconName: "clock.arrow.circlepath",
                    path: "/tmp/VeryLongRecentDirectoryName-151599FD-91E1-47F8-B872-0D07898015CE"
                ),
            ]
        )
        sidebar.setNodes([mixedSection, volSection])
        #expect(sidebar.preferredFullWidth() == baseWidth)
    }

    @MainActor
    @Test("MainWindowController launches at optimal sidebar width, auto-syncs, ignores recent items, and preserves manual overrides")
    func mainWindowControllerStartsAtOptimalWidthAndAutoSyncsWithoutOverride() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sidebar-opt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var initialSettings = UserSettings()
        initialSettings.showSidebar = true
        initialSettings.sidebarWidth = Double(DesignTokens.sidebarMaxWidth)
        initialSettings.sidebarCompactRail = false
        initialSettings.showPreview = true
        initialSettings.previewWidth = Double(DesignTokens.previewDefaultWidth)
        initialSettings.motionSpeed = .off
        initialSettings.recentLocations = [
            "/tmp/gotoo-test-151599FD-91E1-47F8-B872-0D07898015CE",
            "/tmp/gotoo-test-61CC91D4-CF8D-47EB-9EC5-863B0A6C6A98",
        ]

        let isolatedState = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            initialSettings: initialSettings,
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let controller = MainWindowController(state: isolatedState)
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        defer { controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window)) }

        let initialOptimalW = controller.sidebarView.preferredFullWidth()
        #expect(initialOptimalW < DesignTokens.sidebarMaxWidth)
        #expect(abs(controller.sidebarView.frame.width - initialOptimalW) <= 1.5)
        #expect(controller.sidebarZoomButton.toolTip?.hasPrefix("收起侧栏") == true)

        // Adding another long recent location must not widen the sidebar.
        isolatedState.updateSettings {
            $0.recentLocations.insert("/tmp/gotoo-test-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", at: 0)
        }
        isolatedState.rebuildSidebarNodes()
        #expect(abs(controller.sidebarView.frame.width - initialOptimalW) <= 1.5)

        // Adding a wider non-recent item auto-syncs the sidebar to the new optimal width.
        let longBookmarkDir = tempDir.appendingPathComponent("ExtremelyLongBookmarkFolderForOptimalWidthCheck", isDirectory: true)
        try FileManager.default.createDirectory(at: longBookmarkDir, withIntermediateDirectories: true)
        isolatedState.addBookmark(url: longBookmarkDir)
        let expandedOptimalW = controller.sidebarView.preferredFullWidth()
        #expect(expandedOptimalW > initialOptimalW + 4)
        #expect(abs(controller.sidebarView.frame.width - expandedOptimalW) <= 1.5)

        // Explicit manual split step sets override so subsequent sidebar node updates preserve manual width.
        controller.stepSidebarSplit(delta: -24)
        let manualW = controller.sidebarView.frame.width
        #expect(abs(manualW - (expandedOptimalW - 24)) <= 2.0)

        let longerBookmarkDir = tempDir.appendingPathComponent("EvenLongerBookmarkFolderTitleThatExceedsPreviousWidth", isDirectory: true)
        try FileManager.default.createDirectory(at: longerBookmarkDir, withIntermediateDirectories: true)
        isolatedState.addBookmark(url: longerBookmarkDir)
        #expect(abs(controller.sidebarView.frame.width - manualW) <= 2.0)
    }
}
