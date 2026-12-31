import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("DualHostAIPanelSupportTests")
struct DualHostAIPanelSupportTests {

    @MainActor
    private final class DummyWindowDelegate: NSObject, NSWindowDelegate {}

    @MainActor
    private func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = findFirst(ofType: type, in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    @Test("PanelEmptyOverlayView returns nil from hitTest and applies light/dark theme colors")
    func panelEmptyOverlayHitTestAndTheme() {
        let overlay = PanelEmptyOverlayView(
            symbolName: "tray",
            title: "暂无待审归档建议",
            subtitle: "点击顶部扫描图标，或切到「规则」新建自然语言规则",
            symbolPointSize: 22,
            iconBoxSize: 26,
            titleFontSize: 12
        )
        overlay.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        overlay.layoutSubtreeIfNeeded()

        #expect(overlay.hitTest(NSPoint(x: 160, y: 60)) == nil)
        #expect(overlay.hitTest(.zero) == nil)
        #expect(overlay.titleLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(overlay.titleLabelForTesting.maximumNumberOfLines == 0)
        #expect(overlay.subtitleLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(overlay.subtitleLabelForTesting.maximumNumberOfLines == 0)
        #expect(overlay.iconViewForTesting.constraints.contains { $0.firstAttribute == .width && $0.constant == 26 })
        #expect(overlay.iconViewForTesting.constraints.contains { $0.firstAttribute == .height && $0.constant == 26 })

        let lightTheme = ResolvedTheme.resolve(preset: .classic, isDark: false)
        overlay.applyTheme(lightTheme)
        #expect(overlay.iconViewForTesting.contentTintColor == lightTheme.inkTertiary)
        #expect(overlay.titleLabelForTesting.textColor == lightTheme.inkSecondary)
        #expect(overlay.subtitleLabelForTesting.textColor == lightTheme.inkTertiary)

        let darkTheme = ResolvedTheme.resolve(preset: .classic, isDark: true)
        overlay.applyTheme(darkTheme)
        #expect(overlay.iconViewForTesting.contentTintColor == darkTheme.inkTertiary)
        #expect(overlay.titleLabelForTesting.textColor == darkTheme.inkSecondary)
        #expect(overlay.subtitleLabelForTesting.textColor == darkTheme.inkTertiary)

        overlay.configure(
            symbolName: "exclamationmark.triangle",
            title: "Unable to Scan Folder",
            subtitle: "Permission denied"
        )
        #expect(overlay.currentSymbolNameForTesting == "exclamationmark.triangle")
        #expect(overlay.titleLabelForTesting.stringValue == "Unable to Scan Folder")
        #expect(overlay.subtitleLabelForTesting.stringValue == "Permission denied")
        #expect(overlay.iconViewForTesting.image != nil)
    }

    @MainActor
    @Test("DualHostWindowChrome configures standalone window, chrome, divider alpha, and borderless scroll view")
    func dualHostWindowChromeHelpers() {
        let rootView = NSView(frame: .zero)
        let delegate = DummyWindowDelegate()
        let window = DualHostWindowChrome.makeStandaloneWindow(
            title: "Test Panel",
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 510),
            minSize: NSSize(width: 640, height: 400),
            contentView: rootView,
            delegate: delegate
        )

        #expect(window.title == "Test Panel")
        #expect(window.isReleasedWhenClosed == false)
        #expect(window.styleMask.contains([.titled, .closable, .resizable]))
        #expect(window.minSize == NSSize(width: 640, height: 400))
        #expect(window.contentView === rootView)
        #expect(window.delegate === delegate)

        let lightTheme = ResolvedTheme.resolve(preset: .classic, isDark: false)
        DualHostWindowChrome.configureInitialChrome(
            window: window,
            rootView: rootView,
            isEmbedded: false,
            theme: lightTheme
        )
        #expect(window.titlebarAppearsTransparent == true)
        #expect(window.backgroundColor == lightTheme.windowBackground)
        #expect(rootView.wantsLayer == true)
        #expect(rootView.layer?.backgroundColor == lightTheme.windowBackground.cgColor)

        let footerDivider = HairlineView(frame: .zero)
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: rootView,
            footerDivider: footerDivider,
            isEmbedded: false,
            theme: lightTheme
        )
        #expect(footerDivider.lineColor == lightTheme.hairline.scalingAlpha(by: 0.75))

        let darkTheme = ResolvedTheme.resolve(preset: .classic, isDark: true)
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: rootView,
            footerDivider: footerDivider,
            isEmbedded: true,
            theme: darkTheme
        )
        #expect(rootView.layer?.backgroundColor == NSColor.clear.cgColor)
        #expect(footerDivider.lineColor == darkTheme.hairline.scalingAlpha(by: 1.05))

        let docView = NSView(frame: .zero)
        let scroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: docView)
        #expect(scroll.documentView === docView)
        #expect(scroll.hasVerticalScroller == true)
        #expect(scroll.drawsBackground == false)
        #expect(scroll.borderType == .noBorder)
        #expect(scroll.translatesAutoresizingMaskIntoConstraints == false)
    }

    @MainActor
    @Test("All three dual-host AI controllers route cancelOperation and use pass-through PanelEmptyOverlayView")
    func dualHostControllersCancelOperationAndOverlays() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-dualhost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let journal = TransactionJournal(database: db)

        // 1. Embedded mode: cancelOperation invokes onRequestClose and window is nil
        let embeddedInbox = AutoInboxRulesWindowController(engine: engine, embedded: true)
        var inboxCloseCount = 0
        embeddedInbox.onRequestClose = { inboxCloseCount += 1 }
        embeddedInbox.cancelOperation(nil)
        #expect(embeddedInbox.window == nil)
        #expect(inboxCloseCount == 1)
        let embeddedInboxOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: embeddedInbox.rootView))
        #expect(embeddedInboxOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let embeddedDedupe = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        var dedupeCloseCount = 0
        embeddedDedupe.onRequestClose = { dedupeCloseCount += 1 }
        embeddedDedupe.cancelOperation(nil)
        #expect(embeddedDedupe.window == nil)
        #expect(dedupeCloseCount == 1)
        let embeddedDedupeOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: embeddedDedupe.rootView))
        #expect(embeddedDedupeOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let embeddedTimeline = TransactionTimelineWindowController(journal: journal, embedded: true)
        var timelineCloseCount = 0
        embeddedTimeline.onRequestClose = { timelineCloseCount += 1 }
        embeddedTimeline.cancelOperation(nil)
        #expect(embeddedTimeline.window == nil)
        #expect(timelineCloseCount == 1)
        let embeddedTimelineOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: embeddedTimeline.rootView))
        #expect(embeddedTimelineOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    @MainActor
    @Test("PanelEmptyOverlayView conforms to TextScaleResponsive and scales icon and wrapping fonts at 200%")
    func panelEmptyOverlayScalesTo200Percent() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let overlay = PanelEmptyOverlayView(
            symbolName: "tray",
            title: "No pending suggestions",
            subtitle: "Click the scan icon above, or switch to Rules to create a natural-language rule",
            symbolPointSize: 18,
            iconBoxSize: 22,
            titleFontSize: 11.5
        )
        #expect(overlay is any TextScaleResponsive)
        let baseTitlePt = overlay.titleLabelForTesting.font?.pointSize ?? 0
        let baseSubPt = overlay.subtitleLabelForTesting.font?.pointSize ?? 0

        DesignTokens.configureTextScale(2.0)
        overlay.applyTextScale()
        overlay.frame = NSRect(x: 0, y: 0, width: 260, height: 180)
        overlay.layoutSubtreeIfNeeded()

        #expect(overlay.iconViewForTesting.constraints.contains { $0.firstAttribute == .width && $0.constant == DesignTokens.scaledDimension(22) })
        #expect(overlay.iconViewForTesting.constraints.contains { $0.firstAttribute == .height && $0.constant == DesignTokens.scaledDimension(22) })
        #expect((overlay.titleLabelForTesting.font?.pointSize ?? 0) > baseTitlePt)
        #expect((overlay.subtitleLabelForTesting.font?.pointSize ?? 0) > baseSubPt)
        #expect(overlay.subtitleLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(overlay.subtitleLabelForTesting.maximumNumberOfLines == 0)
    }

    @MainActor
    @Test("DualHostWindowChrome rebuilds embedded key-view loop via callback or enclosing host window")
    func dualHostChromeEmbeddedKeyViewLoopRebuild() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-dualhost-kvl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWin.contentView = panel

        let inbox = AutoInboxRulesWindowController(engine: AutoInboxEngine(database: db), embedded: true)
        panel.setMode(.inbox)
        panel.mountContentView(inbox.rootView, for: .inbox)
        panel.mountHeaderAccessory(inbox.embeddedHeaderAccessoryView, for: .inbox)
        panel.layoutSubtreeIfNeeded()

        #expect(DualHostWindowChrome.activeWindow(window: inbox.window, rootView: inbox.rootView) === hostWin)

        // Without callback: rebuilds via enclosing BottomAIPanelView
        let rebuilt = DualHostWindowChrome.rebuildKeyViewLoop(
            window: inbox.window,
            rootView: inbox.rootView,
            isEmbedded: true
        )
        #expect(!rebuilt.isEmpty)

        // With callback: routes rebuild request to host controller
        var callbackCount = 0
        inbox.onKeyViewLoopNeedsRebuild = { callbackCount += 1 }
        inbox.switchTab(1)
        #expect(callbackCount >= 1)
    }
}
