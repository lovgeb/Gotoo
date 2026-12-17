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

    @MainActor
    @Test("Window width <= half-screen auto-compacts left sidebar without overwriting persisted desktop settings")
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
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        let window = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            window.orderOut(nil)
        }

        let cases: [(screenWidth: CGFloat, half: CGFloat, over: CGFloat)] = [
            (1512, 756, 780),
            (1728, 864, 900),
            (1920, 960, 1000),
            (2560, 1280, 1320),
        ]

        for c in cases {
            controller.screenVisibleWidthOverrideForTesting = c.screenWidth
            #expect(controller.autoCompactSidebarWidthThreshold() == c.half)

            window.setContentSize(NSSize(width: c.over, height: 760))
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactSidebarMode == false)
            #expect(controller.sidebarView.isCompactRail == false)
            #expect(controller.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)

            window.setContentSize(NSSize(width: c.half, height: 760))
            window.layoutIfNeeded()
            controller.layoutWindowSubtree()
            #expect(controller.isAutoCompactSidebarMode == true)
            #expect(controller.sidebarView.isCompactRail == true)
            #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
        }

        // Moving or switching to a wider monitor changes threshold immediately without losing persisted desktop width
        controller.screenVisibleWidthOverrideForTesting = 1728
        window.setContentSize(NSSize(width: 900, height: 760))
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == false)
        #expect(controller.sidebarView.isCompactRail == false)

        controller.screenVisibleWidthOverrideForTesting = 1920
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == true)
        #expect(controller.sidebarView.isCompactRail == true)

        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.windowDidChangeScreen(Notification(name: NSWindow.didChangeScreenNotification, object: window))
        #expect(controller.isAutoCompactSidebarMode == false)
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(state.settings.sidebarCompactRail == false)
        #expect(state.settings.sidebarWidth == 224)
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
