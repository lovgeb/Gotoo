import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("FloatingPopoverHostTests")
struct FloatingPopoverHostTests {

    @MainActor
    private final class DummyWindowDelegate: NSObject, NSWindowDelegate {}

    @MainActor
    private func makeHostWindow(width: CGFloat = 960, height: CGFloat = 640) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        win.orderFront(nil)
        return win
    }

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    // MARK: - 1. FloatingPopoverPlacement: Below-Anchor Leading & Trailing

    @Test("FloatingPopoverPlacement.frameBelowAnchor aligns leading and trailing below anchor within visible frame")
    func placementBelowAnchorLeadingAndTrailing() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = NSRect(x: 500, y: 700, width: 120, height: 26)
        let size = NSSize(width: 304, height: 240)

        let leading = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: anchor,
            size: size,
            visibleFrame: visible,
            alignment: .leading
        )
        #expect(leading == NSRect(x: 500, y: 456, width: 304, height: 240))

        let trailing = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: anchor,
            size: size,
            visibleFrame: visible,
            alignment: .trailing
        )
        // anchor.maxX (620) - 304 = 316
        #expect(trailing == NSRect(x: 316, y: 456, width: 304, height: 240))
    }

    @Test("FloatingPopoverPlacement.frameBelowAnchor clamps horizontal edges and flips above anchor on bottom overflow")
    func placementBelowAnchorClampingAndFlipAbove() {
        let visible = NSRect(x: 100, y: 40, width: 1000, height: 700)
        let size = NSSize(width: 320, height: 300)

        // Near right edge with leading alignment -> clamped to visible.maxX - width - 8 = 1100 - 320 - 8 = 772
        let rightEdgeAnchor = NSRect(x: 980, y: 600, width: 80, height: 24)
        let clampedRight = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: rightEdgeAnchor,
            size: size,
            visibleFrame: visible,
            alignment: .leading
        )
        #expect(clampedRight.origin.x == 772)
        #expect(clampedRight.origin.y == 296)

        // Near left edge with trailing alignment -> clamped to visible.minX + 8 = 108
        let leftEdgeAnchor = NSRect(x: 110, y: 600, width: 80, height: 24)
        let clampedLeft = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: leftEdgeAnchor,
            size: size,
            visibleFrame: visible,
            alignment: .trailing
        )
        #expect(clampedLeft.origin.x == 108)
        #expect(clampedLeft.origin.y == 296)

        // Near bottom edge -> flips above anchor (anchor.maxY + 4 = 124)
        let bottomAnchor = NSRect(x: 400, y: 96, width: 100, height: 24)
        let flippedAbove = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: bottomAnchor,
            size: size,
            visibleFrame: visible,
            alignment: .leading
        )
        #expect(flippedAbove.origin.x == 400)
        #expect(flippedAbove.origin.y == 124)

        // Near bottom edge in short screen -> flipped above is clamped to visible.maxY - height - 8
        let shortVisible = NSRect(x: 0, y: 0, width: 800, height: 340)
        let tallSize = NSSize(width: 300, height: 300)
        let tightAnchor = NSRect(x: 200, y: 60, width: 80, height: 24)
        let clampedTop = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: tightAnchor,
            size: tallSize,
            visibleFrame: shortVisible,
            alignment: .leading
        )
        #expect(clampedTop.origin.y == 32)  // 340 - 300 - 8
    }

    @Test("FloatingPopoverPlacement.resizedFrameBelowAnchor preserves x within margins and flips above on growth")
    func placementResizedBelowAnchor() {
        let visible = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let anchor = NSRect(x: 400, y: 300, width: 120, height: 26)
        let current = NSRect(x: 400, y: 96, width: 304, height: 200)

        // Growing to 280 fits below (300 - 4 - 280 = 16 >= 8)
        let fitsBelow = FloatingPopoverPlacement.resizedFrameBelowAnchor(
            currentFrame: current,
            anchorOnScreen: anchor,
            newSize: NSSize(width: 304, height: 280),
            visibleFrame: visible
        )
        #expect(fitsBelow == NSRect(x: 400, y: 16, width: 304, height: 280))

        // Growing to 320 overflows bottom (300 - 4 - 320 = -24 < 8) -> flips above (326 + 4 = 330)
        let flipped = FloatingPopoverPlacement.resizedFrameBelowAnchor(
            currentFrame: current,
            anchorOnScreen: anchor,
            newSize: NSSize(width: 304, height: 320),
            visibleFrame: visible
        )
        #expect(flipped == NSRect(x: 400, y: 330, width: 304, height: 320))
    }

    // MARK: - 2. FloatingPopoverPlacement: Beside-Anchor & Top-Edge-Preserving Resize

    @Test("FloatingPopoverPlacement.frameBesideAnchor places right, falls back left, or clamps inside screen")
    func placementBesideAnchorModes() {
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let width: CGFloat = 256

        // Fits on the right side (anchor.maxX + 6 = 166)
        let leftSidebar = NSRect(x: 100, y: 120, width: 60, height: 500)
        let rightPlaced = FloatingPopoverPlacement.frameBesideAnchor(
            anchorOnScreen: leftSidebar,
            width: width,
            preferredHeight: 220,
            visibleFrame: visible
        )
        #expect(rightPlaced == NSRect(x: 166, y: 124, width: 256, height: 220))

        // Right side overflows -> falls back to left side (anchor.minX - 6 - 256 = 538)
        let rightSidebar = NSRect(x: 800, y: 120, width: 60, height: 500)
        let leftPlaced = FloatingPopoverPlacement.frameBesideAnchor(
            anchorOnScreen: rightSidebar,
            width: width,
            preferredHeight: 220,
            visibleFrame: visible
        )
        #expect(leftPlaced == NSRect(x: 538, y: 124, width: 256, height: 220))

        // Neither side fits -> clamps to visible.maxX - width - 8 = 300 - 256 - 8 = 36
        let narrowVisible = NSRect(x: 0, y: 0, width: 300, height: 200)
        let wideAnchor = NSRect(x: 40, y: 20, width: 220, height: 120)
        let clamped = FloatingPopoverPlacement.frameBesideAnchor(
            anchorOnScreen: wideAnchor,
            width: width,
            preferredHeight: 260,
            visibleFrame: narrowVisible
        )
        #expect(clamped.origin.x == 36)
        #expect(clamped.height == 184)  // visible.height - 16
        #expect(clamped.origin.y == 8)
    }

    @Test("FloatingPopoverPlacement.resizedFramePreservingTopEdge keeps maxY stable and clamps bottom margin")
    func placementResizedPreservingTopEdge() {
        let visible = NSRect(x: 0, y: 20, width: 1200, height: 800)
        let current = NSRect(x: 166, y: 200, width: 256, height: 220)  // maxY = 420

        // Shrink height -> top edge stays at 420, origin.y rises to 280
        let shrunk = FloatingPopoverPlacement.resizedFramePreservingTopEdge(
            currentFrame: current,
            width: 256,
            preferredHeight: 140,
            visibleFrame: visible
        )
        #expect(shrunk == NSRect(x: 166, y: 280, width: 256, height: 140))
        #expect(shrunk.maxY == 420)

        // Grow beyond bottom margin (visible.minY + 8 = 28 -> max height below 420 is 392)
        let clamped = FloatingPopoverPlacement.resizedFramePreservingTopEdge(
            currentFrame: current,
            width: 256,
            preferredHeight: 500,
            visibleFrame: visible
        )
        #expect(clamped == NSRect(x: 166, y: 28, width: 256, height: 392))
        #expect(clamped.maxY == 420)
    }

    // MARK: - 3. FloatingPopoverSurfaceView Tracking Areas

    @MainActor
    @Test("FloatingPopoverSurfaceView only installs tracking areas when onPointerHoverChanged is configured")
    func surfaceViewConditionalTrackingAreas() {
        let surface = FloatingPopoverSurfaceView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        surface.updateTrackingAreas()
        #expect(surface.trackingAreas.isEmpty)

        surface.onPointerHoverChanged = { _ in }
        #expect(surface.trackingAreas.count == 1)

        surface.onPointerHoverChanged = nil
        #expect(surface.trackingAreas.isEmpty)
    }

    // MARK: - 4. FloatingPopoverPanelHost Lifecycle, Dismissal, and Panel Hooks

    @MainActor
    @Test("FloatingPopoverPanelHost lazily creates configured FloatingPopoverPanel, tracks dismissal, and restores focus")
    func panelHostLifecycleAndDismissal() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorField = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        let otherField = NSTextField(frame: NSRect(x: 20, y: 60, width: 200, height: 24))
        hostWindow.contentView?.addSubview(priorField)
        hostWindow.contentView?.addSubview(otherField)
        hostWindow.makeFirstResponder(priorField)

        let host = FloatingPopoverPanelHost()
        let delegate = DummyWindowDelegate()
        let contentView = FloatingPopoverSurfaceView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))

        #expect(host.isShown == false)
        #expect(host.panelFrame == .zero)
        #expect(host.recentlyDismissed(within: 0.22, now: 10.0) == false)

        let panel = host.ensurePanel(
            initialSize: NSSize(width: 320, height: 240),
            contentView: contentView,
            delegate: delegate
        )
        defer { host.dismiss(reason: .hostWindowEvent, recordDismissal: false) }

        // Reuse same panel instance
        let second = host.ensurePanel(
            initialSize: NSSize(width: 320, height: 240),
            contentView: contentView,
            delegate: delegate
        )
        #expect(panel === second)

        // Verify panel configuration flags
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.isFloatingPanel == true)
        #expect(panel.level == .floating)
        #expect(panel.isOpaque == false)
        #expect(panel.backgroundColor == .clear)
        #expect(panel.hasShadow == true)
        #expect(panel.hidesOnDeactivate == true)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.canBecomeKey == true)
        #expect(panel.canBecomeMain == false)

        // Verify keyboard closures
        var keyDownHandled = false
        var commandHandled = false
        var cancelHandled = false
        panel.onKeyDownEvent = { event in
            keyDownHandled = (event.keyCode == 125)
            return keyDownHandled
        }
        panel.onCommandShortcut = { key, mods in
            commandHandled = (key == "s" && mods == .command)
            return commandHandled
        }
        panel.onCancelOperation = {
            cancelHandled = true
        }

        let downEvent = try makeKeyEvent(keyCode: 125, characters: "\u{F701}")
        panel.keyDown(with: downEvent)
        #expect(keyDownHandled == true)

        let cmdSEvent = try makeKeyEvent(keyCode: 1, characters: "s", modifiers: [.command])
        #expect(panel.performKeyEquivalent(with: cmdSEvent) == true)
        #expect(commandHandled == true)

        panel.cancelOperation(nil)
        #expect(cancelHandled == true)

        // Present with stealFocus: true, move host focus away, then dismiss via .userKeyboard
        host.present(from: hostWindow, stealFocus: true)
        #expect(panel.savedHostWindowForTesting === hostWindow)
        #expect(panel.savedFirstResponderForTesting === priorField)
        hostWindow.makeFirstResponder(otherField)
        #expect(host.isShown == true)

        let wasVisible = host.dismiss(reason: .userKeyboard, recordDismissal: true, uptime: 500.0)
        #expect(wasVisible == true)
        #expect(host.isShown == false)
        #expect(host.lastDismissUptime == 500.0)
        #expect(host.recentlyDismissed(within: 0.22, now: 500.10) == true)
        #expect(host.recentlyDismissed(within: 0.22, now: 500.30) == false)

        let restoredPrior =
            (hostWindow.firstResponder === priorField)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorField)
        #expect(restoredPrior == true)

        // Calling dismiss when already hidden returns false and does not overwrite lastDismissUptime
        let secondDismiss = host.dismiss(reason: .outsideClick, recordDismissal: true, uptime: 600.0)
        #expect(secondDismiss == false)
        #expect(host.lastDismissUptime == 500.0)

        // Passive dismissal (.outsideClick) clears saved focus without restoring prior responder
        hostWindow.makeFirstResponder(priorField)
        host.present(from: hostWindow, stealFocus: true)
        hostWindow.makeFirstResponder(otherField)
        let passiveDismissed = host.dismiss(reason: .outsideClick, recordDismissal: false)
        #expect(passiveDismissed == true)
        #expect(panel.savedHostWindowForTesting == nil)
        let keptOther =
            (hostWindow.firstResponder === otherField)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === otherField)
        #expect(keptOther == true)

        // Hover presentation (stealFocus: false) does not capture host focus
        host.present(from: hostWindow, stealFocus: false)
        #expect(panel.savedHostWindowForTesting == nil)
        #expect(host.dismiss(reason: .hostWindowEvent) == true)
    }

    @MainActor
    private final class ObserverCounter {
        var hits = 0
    }

    @MainActor
    @Test("FloatingPopoverPanelHost parent-window observers fire on move and detach cleanly on remove")
    func panelHostParentWindowObservers() {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let host = FloatingPopoverPanelHost()
        let counter = ObserverCounter()
        host.attachParentWindowObservers(to: hostWindow) {
            counter.hits += 1
        }
        #expect(host.observedParentWindow === hostWindow)

        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: hostWindow)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        #expect(counter.hits == 1)

        host.removeParentWindowObservers()
        #expect(host.observedParentWindow == nil)

        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: hostWindow)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        #expect(counter.hits == 1)
    }
}
