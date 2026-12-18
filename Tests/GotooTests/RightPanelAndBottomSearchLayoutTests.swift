import AppKit
import Foundation
import Testing
import WebKit
@testable import GotooCore

@Suite("RightPanel and Bottom Search Layout Optimization Tests", .serialized)
struct RightPanelAndBottomSearchLayoutTests {

    @MainActor
    private final class MockCalcHostContext: PluginHostContext {
        var activeDir: URL?
        var selectedEntries: [FileEntry] = []

        func activeLocalDirectory() -> URL? { activeDir }
        func activeSelectedEntries() -> [FileEntry] { selectedEntries }
        func chooseFolder(defaultDirectory: URL?, title: String?) async -> URL? { nil }
        func revealFileInMiddlePane(at fileURL: URL) {}
        func showStatus(message: String, severity: StatusSeverity) {}
        func writeClipboardText(_ text: String) {}
        func notifyPluginReminder(
            pluginID: String,
            pluginName: String,
            title: String,
            body: String,
            revealURL: URL?,
            urgent: Bool
        ) -> PluginReminderDeliveryResult {
            PluginReminderDeliveryResult(delivered: false, reason: "test")
        }
        func pluginReminderPolicy() -> PluginReminderPolicySnapshot {
            PluginReminderPolicySnapshot(allowPluginReminders: true, style: .bubbleAndSystem, inQuietHours: false)
        }
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Unit tests isolate SettingsStore.defaultDirectory from real user Application Support")
    func unitTestsIsolateSettingsStoreDefaultDirectoryFromRealUserHome() {
        #expect(SettingsStore.isRunningUnitTests == true)
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let defaultDirPath = SettingsStore.defaultDirectory.standardizedFileURL.path
        let defaultFilePath = SettingsStore.defaultFileURL.standardizedFileURL.path
        #expect(defaultDirPath.hasPrefix(tempRoot))
        #expect(!defaultFilePath.contains("/Library/Application Support/Gotoo/"))
    }

    @MainActor
    @Test("Fresh launch expands left, center, and right columns cleanly across Mac and external screens")
    func defaultFreshLaunchExpandsAllThreeColumnsAcrossMacScreens() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let fresh = UserSettings()
        #expect(fresh.showSidebar == true)
        #expect(fresh.sidebarCompactRail == false)
        #expect(fresh.showPreview == true)
        #expect(fresh.previewCompactWidth == false)

        state.updateSettings { $0 = fresh }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        controller.bootstrap()
        CFRunLoopRunInMode(.defaultMode, 0.35, false)

        #expect(controller.sidebarView.isHidden == false)
        #expect(!controller.mainSplitView.isSubviewCollapsed(controller.sidebarView))
        #expect(controller.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)
        #expect(controller.rightPanelContainer.isHidden == false)
        #expect(state.settings.showSidebar == true)
        #expect(state.settings.showPreview == true)

        for screenW in [CGFloat(1512), CGFloat(1728), CGFloat(2560)] {
            controller.screenVisibleSizeOverrideForTesting = NSSize(width: screenW, height: 982)
            window.setContentSize(DesignTokens.defaultWindowSize)
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()

            #expect(controller.sidebarView.isHidden == false)
            #expect(controller.sidebarView.isCompactRail == false)
            #expect(controller.rightPanelContainer.isHidden == false)
            #expect(controller.isRightPanelVisible == true)
            #expect(controller.currentSidebarColumnState == .optimal)
            #expect(controller.currentRightPanelColumnState == .optimal)
            #expect(controller.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)
            #expect(controller.rightPanelContainer.frame.width >= DesignTokens.previewDefaultWidth - 0.5)
            let centerView = try #require(controller.contentSplitView.arrangedSubviews.first)
            #expect(centerView.frame.width >= DesignTokens.centerMinWidth - 0.5)
        }
    }

    @MainActor
    @Test("Half-screen split auto-compacts both side columns without overwriting desktop settings")
    func halfScreenAutoCompactSidebarAcrossScreenWidthsAndRestoration() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 260
            $0.previewCompactWidth = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }

        let macCases: [(screenWidth: CGFloat, threshold: CGFloat, half: CGFloat, over: CGFloat)] = [
            (1440, 756, 720, 900),
            (1512, 756, 756, 780),
            (1710, 855, 855, 890),
            (1728, 864, 864, 900),
            (1800, 900, 900, 940),
            (1920, 960, 960, 1000),
            (2056, 1028, 1028, 1080),
        ]

        for c in macCases {
            controller.screenVisibleWidthOverrideForTesting = c.screenWidth
            #expect(controller.autoCompactSidebarWidthThreshold() == c.threshold)

            window.setContentSize(NSSize(width: c.over, height: 760))
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactSidebarMode == false)
            #expect(controller.isAutoCompactRightPanelMode == false)
            #expect(controller.currentSidebarColumnState == .optimal)
            #expect(controller.currentRightPanelColumnState == .optimal)
            #expect(controller.sidebarView.isCompactRail == false)
            #expect(controller.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)
            #expect(controller.rightPanelContainer.frame.width >= DesignTokens.previewOptimalMinWidth)

            window.setContentSize(NSSize(width: c.half, height: 760))
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactSidebarMode == true)
            #expect(controller.isAutoCompactRightPanelMode == true)
            #expect(controller.currentSidebarColumnState == .compactMin)
            #expect(controller.currentRightPanelColumnState == .compactMin)
            #expect(controller.sidebarView.isCompactRail == true)
            #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
            let expectedMinRightW =
                c.half < DesignTokens.compactWindowWidthThreshold
                ? DesignTokens.previewCompactMinWidth
                : DesignTokens.previewMinWidth
            #expect(abs(controller.rightPanelContainer.frame.width - expectedMinRightW) <= 2)
            let centerW = try #require(controller.contentSplitView.arrangedSubviews.first).frame.width
            let expectedCenterW =
                c.half
                - controller.sidebarView.frame.width
                - controller.mainSplitView.dividerThickness
                - controller.rightPanelContainer.frame.width
                - controller.contentSplitView.dividerThickness
            #expect(abs(centerW - expectedCenterW) <= 2)
            #expect(centerW >= DesignTokens.centerCompactMinWidth - 0.5)
        }

        // Large external monitors (2560 / 3440): cap threshold at 1040pt so default 1240pt stays expanded,
        // while narrow 1/3 split (<= 1040pt) auto-compacts both side columns.
        for largeScreenW in [CGFloat(2560), CGFloat(3440)] {
            controller.screenVisibleWidthOverrideForTesting = largeScreenW
            #expect(controller.autoCompactColumnsWidthThreshold() == DesignTokens.splitScreenAutoCompactMaxWidth)

            window.setContentSize(DesignTokens.defaultWindowSize)
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactColumnsMode == false)
            #expect(controller.currentSidebarColumnState == .optimal)
            #expect(controller.currentRightPanelColumnState == .optimal)

            window.setContentSize(NSSize(width: 853, height: 760))
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactColumnsMode == true)
            #expect(controller.currentSidebarColumnState == .compactMin)
            #expect(controller.currentRightPanelColumnState == .compactMin)
        }

        // Moving or switching to a wider monitor changes threshold immediately without losing persisted desktop widths
        controller.screenVisibleWidthOverrideForTesting = 1728
        window.setContentSize(NSSize(width: 900, height: 760))
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == false)
        #expect(controller.currentSidebarColumnState == .optimal)
        #expect(controller.currentRightPanelColumnState == .optimal)

        controller.screenVisibleWidthOverrideForTesting = 1920
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == true)
        #expect(controller.currentSidebarColumnState == .compactMin)
        #expect(controller.currentRightPanelColumnState == .compactMin)

        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == false)
        #expect(controller.currentSidebarColumnState == .optimal)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(state.settings.sidebarCompactRail == false)
        #expect(state.settings.sidebarWidth == 224)
        #expect(state.settings.previewCompactWidth == false)
        #expect(state.settings.previewWidth == 260)
    }

    @MainActor
    @Test("MacBook quarter-screen and top-bottom half-screen classify and adapt columns appropriately")
    func macBookQuarterSplitAndTopBottomSplitBehavior() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
            $0.previewCompactWidth = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.screenVisibleSizeOverrideForTesting = NSSize(width: 1728, height: 1050)
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }

        // 1/4 corner split on 1728x1050 MacBook screen (864x505)
        window.setContentSize(NSSize(width: 864, height: 505))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.currentWindowSplitClassification == .quarterTile)
        #expect(controller.currentTypographyTier == .compact)
        #expect(controller.currentSidebarColumnState == .compactMin)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewCompactMinWidth) <= 2)
        let quarterCenterW = try #require(controller.contentSplitView.arrangedSubviews.first).frame.width
        #expect(quarterCenterW >= 570)

        // Top/bottom 1/2 split (1728x505): full horizontal space, stays .optimal horizontally
        window.setContentSize(NSSize(width: 1728, height: 505))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.currentWindowSplitClassification == .topBottomHalf)
        #expect(controller.currentTypographyTier == .compact)
        #expect(controller.currentSidebarColumnState == .optimal)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(controller.rightPanelContainer.frame.width >= 278)

        // Restore standard desktop window
        window.setContentSize(DesignTokens.defaultWindowSize)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.currentWindowSplitClassification == .standard)
        #expect(controller.currentTypographyTier == .standard)
        #expect(controller.currentSidebarColumnState == .optimal)
        #expect(controller.currentRightPanelColumnState == .optimal)
    }

    @MainActor
    @Test("Right panel supports three-state transitions, drag snapping, divider double-click, and desktop width preservation")
    func rightPanelThreeStateTransitionsDragDoubleClickAndPersistence() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 300
            $0.previewCompactWidth = false
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.screenVisibleSizeOverrideForTesting = NSSize(width: 1728, height: 1050)
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }
        window.setContentSize(DesignTokens.defaultWindowSize)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(abs(controller.rightPanelContainer.frame.width - 300) <= 2)

        // Optimal -> CompactMin preserves saved optimal previewWidth = 300
        controller.setRightPanelColumnState(.compactMin)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewMinWidth) <= 2)
        #expect(state.settings.previewCompactWidth == true)
        #expect(state.settings.previewWidth == 300)

        // Double-click content divider toggles CompactMin -> Optimal -> CompactMin
        controller.contentSplitView.onDividerDoubleClick?(0)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(abs(controller.rightPanelContainer.frame.width - 300) <= 2)
        #expect(state.settings.previewCompactWidth == false)

        controller.contentSplitView.onDividerDoubleClick?(0)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewMinWidth) <= 2)

        // Optimal -> Hidden -> CompactMin directly from hidden
        controller.setRightPanelColumnState(.optimal)
        controller.setRightPanelColumnState(.hidden)
        #expect(controller.isRightPanelVisible == false)
        #expect(controller.currentRightPanelColumnState == .hidden)
        #expect(state.settings.showPreview == false)

        controller.setRightPanelColumnState(.compactMin)
        #expect(controller.isRightPanelVisible == true)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewMinWidth) <= 2)

        // Interactive drag < 246pt snaps cleanly to 220pt without overwriting previewWidth
        let splitW = controller.contentSplitView.bounds.width
        let divT = controller.contentSplitView.dividerThickness
        controller.contentSplitView.onInteractiveDragDidBegin?(0)
        controller.contentSplitView.setPosition(splitW - divT - 232, ofDividerAt: 0)
        controller.contentSplitView.layoutSubtreeIfNeeded()
        controller.contentSplitView.onInteractiveDragDidEnd?(0)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewMinWidth) <= 2)
        #expect(state.settings.previewCompactWidth == true)
        #expect(state.settings.previewWidth == 300)

        // Interactive drag to 340pt saves new optimal width
        controller.contentSplitView.onInteractiveDragDidBegin?(0)
        controller.contentSplitView.setPosition(splitW - divT - 340, ofDividerAt: 0)
        controller.contentSplitView.layoutSubtreeIfNeeded()
        controller.contentSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(abs(controller.rightPanelContainer.frame.width - 340) <= 2)
        #expect(state.settings.previewCompactWidth == false)
        #expect(abs(state.settings.previewWidth - 340) <= 2)

        // Interactive drag to collapse sets hidden state
        controller.contentSplitView.onInteractiveDragDidBegin?(0)
        controller.contentSplitView.setPosition(splitW, ofDividerAt: 0)
        controller.contentSplitView.layoutSubtreeIfNeeded()
        controller.contentSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.isRightPanelVisible == false)
        #expect(controller.currentRightPanelColumnState == .hidden)
        #expect(state.settings.showPreview == false)
    }

    @MainActor
    @Test("Split-screen preserves hidden side columns and opens newly shown right panels at minimum width")
    func splitScreenPreservesHiddenColumnsAndOpensRightPanelsInCompactMin() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.updateSettings { $0 = origSettings }
            PluginManager.shared.reloadAll()
        }

        state.updateSettings {
            $0.showSidebar = false
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = false
            $0.previewWidth = 280
            $0.previewCompactWidth = false
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
        }
        PluginManager.shared.reloadAll()

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.screenVisibleSizeOverrideForTesting = NSSize(width: 1728, height: 1050)
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }
        controller.bootstrap()

        // Enter half-screen split while both side columns are hidden: both stay hidden
        window.setContentSize(NSSize(width: 864, height: 760))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.isAutoCompactColumnsMode == true)
        #expect(controller.currentSidebarColumnState == .hidden)
        #expect(controller.currentRightPanelColumnState == .hidden)

        // Opening Inspector inside half-screen uses compactMin (208pt)
        controller.togglePreview()
        #expect(controller.isRightPanelVisible == true)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewCompactMinWidth) <= 2)

        // Opening Calculator plugin inside half-screen keeps compactMin (208pt)
        if let calc = PluginManager.shared.plugin(id: "com.gotoo.calculator") {
            controller.openRightPanelPlugin(id: calc.id)
            #expect(controller.isRightPanelVisible == true)
            #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewCompactMinWidth) <= 2)
        }

        // Opening Embedded Terminal inside half-screen uses compactMin (208pt), not 340pt
        controller.openEmbeddedTerminal(in: FileManager.default.homeDirectoryForCurrentUser, toggleIfAlreadyActive: false)
        #expect(controller.isRightPanelVisible == true)
        #expect(controller.currentRightPanelColumnState == .compactMin)
        #expect(abs(controller.rightPanelContainer.frame.width - DesignTokens.previewCompactMinWidth) <= 2)

        // Exiting half-screen restores optimal desktop width without overwriting previewWidth
        window.setContentSize(DesignTokens.defaultWindowSize)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.isAutoCompactColumnsMode == false)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(abs(controller.rightPanelContainer.frame.width - 280) <= 2)
        #expect(state.settings.previewWidth == 280)
    }

    @MainActor
    @Test("EmbeddedTerminalPanelView switches header to compact icon mode at 208pt/220pt with zero overlap and restores at 340pt")
    func embeddedTerminalPanelNarrowHeaderAdaptation() throws {
        _ = NSApplication.shared
        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 480))
        panel.layoutSubtreeIfNeeded()

        #expect(panel.isCompactHeaderModeForTesting == true)
        #expect(panel.isStatusStateLabelVisibleForTesting == false)
        let frames208 = panel.headerInteractiveFramesForTesting
        #expect(frames208.count >= 5)
        for i in 0..<frames208.count {
            #expect(frames208[i].width >= 24)
            for j in (i + 1)..<frames208.count {
                #expect(!frames208[i].intersects(frames208[j]))
            }
        }

        panel.frame = NSRect(x: 0, y: 0, width: DesignTokens.previewMinWidth, height: 480)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isCompactHeaderModeForTesting == true)

        panel.frame = NSRect(x: 0, y: 0, width: 340, height: 480)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isCompactHeaderModeForTesting == false)
    }

    @MainActor
    @Test("Right panel enforces hard minimum width, has no internal segmented switcher, and toolbar stays overlap-free")
    func rightPanelHardMinimumWidthAndZeroToolbarOverlap() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.updateSettings { $0 = origSettings }
            PluginManager.shared.reloadAll()
        }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 260
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
        }
        PluginManager.shared.reloadAll()

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.screenVisibleWidthOverrideForTesting = 1728
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }
        controller.bootstrap()

        func containsSegmentedPill(in view: NSView) -> Bool {
            if view is GotooSegmentedPill { return true }
            return view.subviews.contains { containsSegmentedPill(in: $0) }
        }

        // 1. Standard window enforces >= previewMinWidth (220pt) even on extreme divider shrinks
        window.setContentSize(NSSize(width: 1040, height: 720))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.setInspectorSplitRatio(0.95)
        controller.layoutWindowSubtree()
        #expect(controller.rightPanelContainer.frame.width >= DesignTokens.previewMinWidth - 0.5)

        // 2. Compact window enforces >= previewCompactMinWidth (208pt)
        window.setContentSize(NSSize(width: 720, height: 450))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.setInspectorSplitRatio(0.95)
        controller.layoutWindowSubtree()
        #expect(controller.rightPanelContainer.frame.width >= DesignTokens.previewCompactMinWidth - 0.5)

        // 3. Top-right toolbar contains no search field and right-panel buttons do not overlap each other
        controller.toolbarView.layoutSubtreeIfNeeded()
        #expect(!controller.toolbarView.subviews.contains(where: { $0 is NSTextField }))
        let previewFrame = controller.toolbarView.previewButtonForTesting.frame
        let terminalFrame = controller.toolbarView.terminalButtonForTesting.frame
        let pluginBtn = controller.toolbarView.pluginButtonForTesting
        #expect(previewFrame.width >= 24 && terminalFrame.width >= 24)
        #expect(!previewFrame.intersects(terminalFrame))
        if !pluginBtn.isHidden {
            #expect(pluginBtn.frame.width >= 24)
            #expect(!pluginBtn.frame.intersects(terminalFrame))
            #expect(!pluginBtn.frame.intersects(previewFrame))
        }

        // 4. RightPanelContainerView contains zero internal tab bar / GotooSegmentedPill across modes and occupies 100% height
        let container = controller.rightPanelContainer
        #expect(!containsSegmentedPill(in: container))
        if let calcPlugin = PluginManager.shared.plugin(id: "com.gotoo.calculator") {
            _ = container.showPlugin(id: calcPlugin.id, notify: false)
            container.layoutSubtreeIfNeeded()
            #expect(!containsSegmentedPill(in: container))
            #expect(container.activePluginWebViewHost?.frame.height == container.bounds.height)
        }
        container.setMode(.preview, notify: false)
        container.layoutSubtreeIfNeeded()
        #expect(!containsSegmentedPill(in: container))
        #expect(controller.previewPanel.frame.height == container.bounds.height)
    }

    @MainActor
    @Test("PreviewPanelView switches action, clearTag, and download buttons to icon-only at narrow widths and restores at 320pt")
    func previewPanelNarrowIconOnlyAndFullTextRestore() {
        _ = NSApplication.shared
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 520))
        preview.disableLiveQuickLookView = true
        preview.layoutSubtreeIfNeeded()

        #expect(preview.isCompactInspectorMode == true)
        #expect(preview.isActionBarCompactIconOnly == true)
        #expect(preview.isDownloadButtonCompactIconOnlyForTesting == true)
        #expect(preview.isClearTagButtonCompactIconOnlyForTesting == true)

        preview.frame = NSRect(x: 0, y: 0, width: DesignTokens.previewMinWidth, height: 520)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCompactInspectorMode == true)
        #expect(preview.isActionBarCompactIconOnly == true)
        #expect(preview.isDownloadButtonCompactIconOnlyForTesting == true)
        #expect(preview.isClearTagButtonCompactIconOnlyForTesting == true)

        preview.frame = NSRect(x: 0, y: 0, width: 320, height: 520)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCompactInspectorMode == false)
        #expect(preview.isActionBarCompactIconOnly == false)
        #expect(preview.isDownloadButtonCompactIconOnlyForTesting == false)
        #expect(preview.isClearTagButtonCompactIconOnlyForTesting == false)
    }

    @MainActor
    @Test("Built-in calculator WKWebView enables icon-only tier at 208pt/220pt and restores full labels at 340pt")
    func builtInCalculatorRealWebViewNarrowIconOnlyAdaptation() async throws {
        _ = NSApplication.shared

        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        let workspace = try makeTempDir(prefix: "gotoo-calc-narrow")
        defer {
            state.updateSettings { $0.pluginSystem = origPluginSettings }
            PluginManager.shared.reloadAll()
            try? FileManager.default.removeItem(at: workspace)
        }

        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
        }
        PluginManager.shared.reloadAll()

        let calcPlugin = try #require(PluginManager.shared.plugin(id: "com.gotoo.calculator"))
        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("data/com.gotoo.calculator", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let calcFile = docsDir.appendingPathComponent("budget.calc.md")
        let md = """
            # Budget

            <!-- gotoo-calculator-raw
            236
            -198
            -->
            """
        try Data(md.utf8).write(to: calcFile)

        let hostContext = MockCalcHostContext()
        hostContext.activeDir = docsDir
        let host = PluginWebViewHost(
            plugin: calcPlugin,
            hostContext: hostContext,
            pluginDataDirectory: dataDir,
            theme: ResolvedTheme.resolve(preset: .classic, isDark: false),
            settings: state.settings,
            frame: NSRect(x: 0, y: 0, width: 340, height: 540)
        )
        let window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 340, height: 540),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        defer {
            host.teardown()
            window.orderOut(nil)
        }

        #expect(host.deliverOpenedFile(at: calcFile) == true)

        @MainActor
        func pumpRunLoop(_ seconds: TimeInterval) {
            CFRunLoopRunInMode(.defaultMode, seconds, false)
        }

        func pumpUntil(timeout: TimeInterval = 12, check: () async -> Bool) async throws -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                pumpRunLoop(0.02)
                if await check() {
                    return true
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            return await check()
        }

        func snapshotLayoutMetrics() async -> [String: Any]? {
            let script = """
                (function() {
                  var app = document.getElementById("app");
                  var saveLabel = document.querySelector("#btn-save span");
                  var totalLabel = document.getElementById("total-mode-label");
                  var totalSymbol = document.getElementById("total-mode-symbol");
                  if (!app || !saveLabel || !totalLabel || !totalSymbol) { return null; }
                  return {
                    innerWidth: window.innerWidth,
                    hasIconOnly: app.classList.contains("tier-icon-only"),
                    saveLabelDisplay: getComputedStyle(saveLabel).display,
                    totalLabelDisplay: getComputedStyle(totalLabel).display,
                    totalSymbolDisplay: getComputedStyle(totalSymbol).display,
                    scrollWidth: document.documentElement.scrollWidth,
                    clientWidth: document.documentElement.clientWidth
                  };
                })();
                """
            return try? await host.webView.evaluateJavaScript(script) as? [String: Any]
        }

        let wideReady = try await pumpUntil {
            guard let m = await snapshotLayoutMetrics() else { return false }
            return (m["hasIconOnly"] as? Bool) == false && (m["totalLabelDisplay"] as? String) != "none"
        }
        #expect(wideReady)

        let margin = Double(DesignTokens.windowEdgeMargin)

        // Resize to 208pt (compact min width -> 200pt webView) -> .tier-icon-only hides text labels while preserving symbol & zero overflow
        window.setContentSize(NSSize(width: 208, height: 540))
        host.frame = NSRect(x: 0, y: 0, width: 208, height: 540)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        _ = try? await host.webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));")
        let narrow208 = try await pumpUntil {
            guard let m = await snapshotLayoutMetrics() else { return false }
            let iw = (m["innerWidth"] as? NSNumber)?.doubleValue ?? -1
            let sw = (m["scrollWidth"] as? NSNumber)?.intValue ?? 999
            let cw = (m["clientWidth"] as? NSNumber)?.intValue ?? 0
            return abs(iw - (208 - margin)) <= 1.0
                && (m["hasIconOnly"] as? Bool) == true
                && (m["saveLabelDisplay"] as? String) == "none"
                && (m["totalLabelDisplay"] as? String) == "none"
                && (m["totalSymbolDisplay"] as? String) != "none"
                && sw <= cw
        }
        #expect(narrow208)

        // Resize to 220pt (standard min width -> 212pt webView) -> stays icon-only without horizontal overflow
        window.setContentSize(NSSize(width: 220, height: 540))
        host.frame = NSRect(x: 0, y: 0, width: 220, height: 540)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        _ = try? await host.webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));")
        let narrow220 = try await pumpUntil {
            guard let m = await snapshotLayoutMetrics() else { return false }
            let iw = (m["innerWidth"] as? NSNumber)?.doubleValue ?? -1
            let sw = (m["scrollWidth"] as? NSNumber)?.intValue ?? 999
            let cw = (m["clientWidth"] as? NSNumber)?.intValue ?? 0
            return abs(iw - (220 - margin)) <= 1.0
                && (m["hasIconOnly"] as? Bool) == true
                && sw <= cw
        }
        #expect(narrow220)

        // Restore to 340pt (332pt webView) -> exits .tier-icon-only and restores text labels
        window.setContentSize(NSSize(width: 340, height: 540))
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 540)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        _ = try? await host.webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));")
        let restored = try await pumpUntil {
            guard let m = await snapshotLayoutMetrics() else { return false }
            let iw = (m["innerWidth"] as? NSNumber)?.doubleValue ?? -1
            return abs(iw - (340 - margin)) <= 1.0
                && (m["hasIconOnly"] as? Bool) == false
                && (m["totalLabelDisplay"] as? String) != "none"
        }
        #expect(restored)
    }

    @MainActor
    @Test("Hidden sidebar falls back bottom-left search to StatusBarView popover opening above anchor")
    func hiddenSidebarBottomLeftSearchInStatusBar() throws {
        let dir = try makeTempDir(prefix: "gotoo-hidden-search")
        try Data("hello world".utf8).write(to: dir.appendingPathComponent("hello-note.txt"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            controller.statusBar.resignSearchFocusIfNeeded()
            window.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dir, recordHistory: false)

        if !controller.sidebarView.isHidden {
            controller.toggleSidebar()
        }
        window.setContentSize(NSSize(width: 980, height: 640))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()

        #expect(controller.sidebarView.isHidden == true)
        #expect(controller.statusBar.searchTriggerButtonForTesting.isHidden == false)
        #expect(controller.statusBar.searchTriggerButtonForTesting.frame.width >= 24)
        #expect((controller.statusBar.searchTriggerButtonForTesting.toolTip ?? "").contains("⌘F"))

        controller.focusSearchField()
        #expect(controller.statusBar.isCompactSearchPopoverShownForTesting == true)
        let popover = try #require(controller.statusBar.compactSearchPopoverForTesting)
        defer { popover.closePopover(reason: .hostWindowEvent) }

        let triggerInWin = controller.statusBar.searchTriggerButtonForTesting.convert(
            controller.statusBar.searchTriggerButtonForTesting.bounds,
            to: nil
        )
        let triggerOnScreen = window.convertToScreen(triggerInWin)
        #expect(popover.panelFrame.minY >= triggerOnScreen.maxY - 2)

        if let editor = popover.searchFieldForTesting.currentEditor() as? NSTextView {
            editor.insertText("hello", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        controller.layoutWindowSubtree()
        #expect(state.activePane?.isSearching == true)
        #expect(state.activePane?.searchQuery == "hello")
        #expect(controller.statusBar.searchTriggerButtonForTesting.isToggledOn == true)

        _ = controller.statusBar.searchClearButtonForTesting.accessibilityPerformPress()
        controller.layoutWindowSubtree()
        #expect(state.activePane?.isSearching == false)
        #expect(state.activePane?.searchQuery.isEmpty == true)
    }
}
