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
        #expect(overlay.subtitleLabelForTesting.lineBreakMode == .byTruncatingTail)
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

        // 2. Standalone mode: window geometry/delegate match and cancelOperation closes without calling onRequestClose
        let standaloneInbox = AutoInboxRulesWindowController(engine: engine, embedded: false)
        let inboxWin = try #require(standaloneInbox.window)
        #expect(inboxWin.title == "AI 智能收件箱与自动规则 (Auto-Inbox)")
        #expect(inboxWin.minSize == NSSize(width: 640, height: 400))
        #expect(inboxWin.isReleasedWhenClosed == false)
        #expect(inboxWin.titlebarAppearsTransparent == true)
        #expect(inboxWin.delegate === standaloneInbox)
        var standaloneInboxCloseCalled = false
        standaloneInbox.onRequestClose = { standaloneInboxCloseCalled = true }
        var movedCalled = false
        standaloneInbox.onUserDidMove = { movedCalled = true }
        standaloneInbox.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: inboxWin))
        #expect(movedCalled == true)
        standaloneInbox.cancelOperation(nil)
        #expect(standaloneInboxCloseCalled == false)
        #expect(inboxWin.isVisible == false)
        let standaloneInboxOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: standaloneInbox.rootView))
        #expect(standaloneInboxOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let standaloneDedupe = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: false)
        let dedupeWin = try #require(standaloneDedupe.window)
        #expect(dedupeWin.title == "视觉与字节去重工作室 — \(dir.lastPathComponent)")
        #expect(dedupeWin.minSize == NSSize(width: 620, height: 400))
        #expect(dedupeWin.isReleasedWhenClosed == false)
        #expect(dedupeWin.titlebarAppearsTransparent == true)
        var standaloneDedupeCloseCalled = false
        standaloneDedupe.onRequestClose = { standaloneDedupeCloseCalled = true }
        standaloneDedupe.cancelOperation(nil)
        #expect(standaloneDedupeCloseCalled == false)
        #expect(dedupeWin.isVisible == false)
        let standaloneDedupeOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: standaloneDedupe.rootView))
        #expect(standaloneDedupeOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let standaloneTimeline = TransactionTimelineWindowController(journal: journal, embedded: false)
        let timelineWin = try #require(standaloneTimeline.window)
        #expect(timelineWin.title == "操作时间轴（时间旅行撤销）")
        #expect(timelineWin.minSize == NSSize(width: 640, height: 380))
        #expect(timelineWin.isReleasedWhenClosed == false)
        #expect(timelineWin.titlebarAppearsTransparent == true)
        var standaloneTimelineCloseCalled = false
        standaloneTimeline.onRequestClose = { standaloneTimelineCloseCalled = true }
        standaloneTimeline.cancelOperation(nil)
        #expect(standaloneTimelineCloseCalled == false)
        #expect(timelineWin.isVisible == false)
        let standaloneTimelineOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: standaloneTimeline.rootView))
        #expect(standaloneTimelineOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }
}
