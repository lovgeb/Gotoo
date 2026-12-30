import AppKit

@MainActor
internal class KeyboardFocusTableView: NSTableView {
    private(set) var showsKeyboardFocusRing: Bool = false

    var isKeyboardFocused: Bool {
        showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didBecomeKeyNotification,
                object: win
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didResignKeyNotification,
                object: win
            )
        } else {
            showsKeyboardFocusRing = false
        }
        invalidateVisibleRowFocusRings()
    }

    @objc private func handleWindowKeyStateChanged() {
        invalidateVisibleRowFocusRings()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            invalidateVisibleRowFocusRings()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !showsKeyboardFocusRing && window?.firstResponder === self {
            showsKeyboardFocusRing = true
            invalidateVisibleRowFocusRings()
        }
        if handleKeyboardKeyDown(event) {
            return
        }
        super.keyDown(with: event)
    }

    func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        false
    }

    func setKeyboardFocusRingForRestoration(_ show: Bool) {
        showsKeyboardFocusRing = show
        invalidateVisibleRowFocusRings()
    }

    func invalidateVisibleRowFocusRings() {
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }
}

@MainActor
internal class KeyboardFocusTableRowView: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }

    var shouldDrawKeyboardFocusRing: Bool {
        guard isSelected, let tableView = superview as? KeyboardFocusTableView else { return false }
        return tableView.isKeyboardFocused
    }

    func pillFillColor(for theme: ResolvedTheme) -> NSColor? {
        shouldDrawKeyboardFocusRing ? theme.rowSelected : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let fillColor = pillFillColor(for: theme)
        let drawFocusRing = shouldDrawKeyboardFocusRing
        guard fillColor != nil || drawFocusRing else { return }

        let rect = bounds.insetBy(dx: 4, dy: 2)
        if let fillColor {
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
            fillColor.setFill()
            path.fill()
        }
        if drawFocusRing {
            GotooFocusableView.drawFocusRing(in: rect, cornerRadius: DesignTokens.radiusRow, lineWidth: 1.5)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}
