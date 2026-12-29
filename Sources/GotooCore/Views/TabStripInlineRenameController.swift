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
    private var onCommit: ((UUID, String) -> Void)?

    override init() {
        super.init()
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
        end(commit: false)
        guard let tabRect, let window = hostView.window else {
            onFallback(tabID)
            return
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
        window.makeFirstResponder(textField)
        textField.currentEditor()?.selectAll(nil)
    }

    func end(commit: Bool) {
        guard !isEndingInlineRename else { return }
        guard let field, let tabID = editingTabID else { return }
        isEndingInlineRename = true
        defer { isEndingInlineRename = false }

        let submittedText = field.stringValue
        let host = hostView
        let commitHandler = onCommit
        self.field = nil
        editingTabID = nil
        hostView = nil
        onCommit = nil
        field.delegate = nil
        field.removeFromSuperview()
        host?.needsDisplay = true

        if commit {
            commitHandler?(tabID, submittedText)
        }
    }

    func cancelIfTabRemoved(remainingIDs: [UUID]) {
        if let editingID = editingTabID, !remainingIDs.contains(editingID) {
            end(commit: false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            end(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            end(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard field != nil else { return }
        end(commit: true)
    }
}
