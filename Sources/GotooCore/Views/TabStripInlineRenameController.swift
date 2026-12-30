import AppKit

/// Shared inline tab rename controller used by `TabBarView` and `PaneTabStripView`.
/// Owns the active borderless `NSTextField`, tracks the tab ID being edited, and
/// guards against re-entrant commit/cancel transitions.
@MainActor
final class TabStripInlineRenameController: NSObject, NSTextFieldDelegate {

    private(set) var field: NSTextField?
    private(set) var editingTabID: UUID?
    private var isEndingInlineRename = false
    private weak var hostView: NSView?
    private weak var previousFirstResponder: NSResponder?
    private var onCommit: ((UUID, String) -> Void)?

    var activeRenameTarget: (tabID: UUID, field: NSTextField)? {
        guard let editingTabID, let field else { return nil }
        return (editingTabID, field)
    }

    override init() {
        super.init()
    }

    func activeFocusRingRect(in tabRects: [(id: UUID, rect: NSRect)]) -> NSRect? {
        guard let editingTabID,
            let tabRect = tabRects.first(where: { $0.id == editingTabID })?.rect
        else {
            return nil
        }
        return tabRect.insetBy(dx: 0.5, dy: 0.5)
    }

    @discardableResult
    func drawFocusRingIfEditing(in tabRects: [(id: UUID, rect: NSRect)], cornerRadius: CGFloat) -> Bool {
        guard let ringRect = activeFocusRingRect(in: tabRects) else { return false }
        GotooFocusableView.drawFocusRing(in: ringRect, cornerRadius: cornerRadius)
        return true
    }

    func begin(
        in hostView: NSView,
        tabID: UUID,
        tabRect: NSRect?,
        horizontalInset: CGFloat,
        typographyTier: TypographyTier,
        initialTitle: String,
        onCommit: @escaping (UUID, String) -> Void,
        onFallback: (UUID) -> Void
    ) {
        end(commit: false, restoreFocus: false)
        guard let tabRect, let window = hostView.window else {
            onFallback(tabID)
            return
        }

        let currentFirstResponder = window.firstResponder
        if let textView = currentFirstResponder as? NSTextView,
            textView.isFieldEditor,
            let delegateResponder = textView.delegate as? NSResponder
        {
            previousFirstResponder = delegateResponder
        } else {
            previousFirstResponder = currentFirstResponder
        }

        let textField = NSTextField(frame: tabRect.insetBy(dx: horizontalInset, dy: 1))
        textField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = DesignTokens.typography(for: typographyTier).chromeTabMediumFont
        textField.textColor = AppState.shared.resolvedTheme.inkPrimary
        textField.stringValue = initialTitle
        textField.delegate = self
        textField.setAccessibilityLabel(GotooL10n.text("tabBar.inlineRename.a11y", defaultValue: "Rename Tab"))

        hostView.addSubview(textField)
        self.field = textField
        self.editingTabID = tabID
        self.hostView = hostView
        self.onCommit = onCommit
        hostView.needsDisplay = true
        NSAccessibility.post(element: hostView, notification: .layoutChanged)
        window.makeFirstResponder(textField)
        textField.currentEditor()?.selectAll(nil)
    }

    func end(commit: Bool, restoreFocus: Bool? = nil) {
        guard !isEndingInlineRename else { return }
        guard let field, let tabID = editingTabID else { return }
        isEndingInlineRename = true
        defer { isEndingInlineRename = false }

        let submittedText = field.stringValue
        let host = hostView
        let priorResponder = previousFirstResponder
        let commitHandler = onCommit
        let window = host?.window ?? field.window
        let shouldRestoreFocus = restoreFocus ?? (window.map { fieldCurrentlyHoldsFocus(field: field, in: $0) } ?? false)

        self.field = nil
        editingTabID = nil
        hostView = nil
        previousFirstResponder = nil
        onCommit = nil
        field.delegate = nil
        field.removeFromSuperview()
        host?.needsDisplay = true
        if let host {
            NSAccessibility.post(element: host, notification: .layoutChanged)
        }

        if commit {
            commitHandler?(tabID, submittedText)
        }

        if shouldRestoreFocus, let window, let host {
            restoreFirstResponder(
                in: window,
                hostView: host,
                previousResponder: priorResponder,
                excluding: field
            )
        }
    }

    func cancelIfTabRemoved(remainingIDs: [UUID]) {
        if let editingID = editingTabID, !remainingIDs.contains(editingID) {
            end(commit: false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            end(commit: true, restoreFocus: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            end(commit: false, restoreFocus: true)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard field != nil else { return }
        end(commit: true, restoreFocus: false)
    }

    private func fieldCurrentlyHoldsFocus(field: NSTextField, in window: NSWindow) -> Bool {
        guard let firstResponder = window.firstResponder else { return false }
        if firstResponder === field {
            return true
        }
        if let editor = field.currentEditor(), firstResponder === editor {
            return true
        }
        if let responderView = firstResponder as? NSView, responderView.isDescendant(of: field) {
            return true
        }
        return false
    }

    private func restoreFirstResponder(
        in window: NSWindow,
        hostView: NSView,
        previousResponder: NSResponder?,
        excluding field: NSTextField
    ) {
        if hostView.window === window, hostView.acceptsFirstResponder, window.makeFirstResponder(hostView) {
            return
        }
        if let priorView = previousResponder as? NSView,
            priorView.window === window,
            priorView !== field,
            !priorView.isDescendant(of: field),
            priorView.acceptsFirstResponder
        {
            _ = window.makeFirstResponder(priorView)
        } else if let previousResponder,
            !(previousResponder is NSView),
            previousResponder !== window,
            previousResponder.acceptsFirstResponder
        {
            _ = window.makeFirstResponder(previousResponder)
        }
    }
}
