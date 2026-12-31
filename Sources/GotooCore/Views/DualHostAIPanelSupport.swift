import AppKit

/// Shared internal chrome, close-routing, key-view-loop, and scroll-view helpers
/// for dual-host AI panel controllers (`AutoInboxRulesWindowController`,
/// `DedupeStudioWindowController`, and `TransactionTimelineWindowController`).
@MainActor
internal enum DualHostWindowChrome {

    static func makeStandaloneWindow(
        title: String,
        contentRect: NSRect,
        minSize: NSSize,
        contentView: NSView,
        delegate: NSWindowDelegate? = nil
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.minSize = minSize
        window.contentView = contentView
        if let delegate {
            window.delegate = delegate
        }
        return window
    }

    static func configureInitialChrome(
        window: NSWindow?,
        rootView: NSView,
        isEmbedded: Bool,
        theme: ResolvedTheme
    ) {
        if let window {
            window.appearance = theme.appearance
            window.titlebarAppearsTransparent = true
            window.backgroundColor = theme.windowBackground
        }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor
    }

    static func applyTheme(
        window: NSWindow?,
        rootView: NSView,
        footerDivider: HairlineView? = nil,
        isEmbedded: Bool,
        theme: ResolvedTheme
    ) {
        if let window {
            window.appearance = theme.appearance
            window.backgroundColor = theme.windowBackground
        }
        rootView.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor
        footerDivider?.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
    }

    static func performClose(
        for controller: NSWindowController,
        isEmbedded: Bool,
        onRequestClose: (() -> Void)?
    ) {
        if isEmbedded {
            onRequestClose?()
        } else {
            controller.close()
        }
    }

    struct TableFocusSnapshot {
        let row: Int
        let controlIdentifier: NSUserInterfaceItemIdentifier?
        let controlIndex: Int?
        let wasTableItself: Bool
    }

    static func activeWindow(window: NSWindow?, rootView: NSView) -> NSWindow? {
        window ?? rootView.window
    }

    @discardableResult
    static func rebuildKeyViewLoop(
        window: NSWindow?,
        rootView: NSView,
        isEmbedded: Bool,
        onEmbeddedRebuild: (() -> Void)? = nil
    ) -> [NSView] {
        if isEmbedded {
            if let onEmbeddedRebuild {
                onEmbeddedRebuild()
                return []
            }
            guard let activeWindow = activeWindow(window: window, rootView: rootView) else { return [] }
            let hostRoot = enclosingBottomPanel(for: rootView) ?? activeWindow.contentView ?? rootView
            return GotooKeyViewLoop.rebuild(in: activeWindow, orderedRoots: [hostRoot])
        }
        guard let activeWindow = activeWindow(window: window, rootView: rootView) else { return [] }
        return GotooKeyViewLoop.rebuild(in: activeWindow, orderedRoots: [rootView])
    }

    private static func enclosingBottomPanel(for view: NSView) -> BottomAIPanelView? {
        var current: NSView? = view.superview
        while let candidate = current {
            if let panel = candidate as? BottomAIPanelView {
                return panel
            }
            current = candidate.superview
        }
        return nil
    }

    static func captureTableFocus(
        in tableView: NSTableView,
        window: NSWindow?,
        rootView: NSView
    ) -> TableFocusSnapshot? {
        guard let activeWindow = activeWindow(window: window, rootView: rootView),
            let focusedView = resolvedFocusedView(in: activeWindow)
        else {
            return nil
        }
        if focusedView === tableView {
            return TableFocusSnapshot(
                row: max(0, tableView.selectedRow),
                controlIdentifier: nil,
                controlIndex: nil,
                wasTableItself: true
            )
        }
        guard focusedView.isDescendant(of: tableView) else { return nil }
        let row = tableView.row(for: focusedView)
        guard row >= 0 else { return nil }

        let rowContainer: NSView? =
            tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
            ?? tableView.rowView(atRow: row, makeIfNecessary: false)
        let focusableIndex: Int?
        if let rowContainer {
            let controls = GotooKeyViewLoop.focusableViews(in: rowContainer)
            focusableIndex = controls.firstIndex(where: { $0 === focusedView })
        } else {
            focusableIndex = nil
        }
        let identifier =
            focusedView.identifier.flatMap { $0.rawValue.isEmpty ? nil : $0 }
        return TableFocusSnapshot(
            row: row,
            controlIdentifier: identifier,
            controlIndex: focusableIndex,
            wasTableItself: false
        )
    }

    @discardableResult
    static func restoreTableFocus(
        _ snapshot: TableFocusSnapshot?,
        in tableView: NSTableView,
        window: NSWindow?,
        rootView: NSView,
        fallbackControls: [NSView] = []
    ) -> NSView? {
        guard let snapshot,
            let activeWindow = activeWindow(window: window, rootView: rootView)
        else {
            return nil
        }
        return restoreFocus(
            snapshot: snapshot,
            in: tableView,
            activeWindow: activeWindow,
            fallbackControls: fallbackControls
        )
    }

    @discardableResult
    static func restoreFallbackFocus(
        in window: NSWindow?,
        rootView: NSView,
        fallbackControls: [NSView]
    ) -> NSView? {
        guard let activeWindow = activeWindow(window: window, rootView: rootView) else { return nil }
        for control in fallbackControls {
            if let focused = tryFocus(control, in: activeWindow) {
                return focused
            }
        }
        return nil
    }

    private static func restoreFocus(
        snapshot: TableFocusSnapshot,
        in tableView: NSTableView,
        activeWindow: NSWindow,
        fallbackControls: [NSView]
    ) -> NSView? {
        let rowCount = tableView.numberOfRows
        if rowCount > 0 {
            let targetRow = min(max(0, snapshot.row), rowCount - 1)
            if !snapshot.wasTableItself {
                tableView.layoutSubtreeIfNeeded()
                let rowContainer: NSView? =
                    tableView.view(atColumn: 0, row: targetRow, makeIfNecessary: true)
                    ?? tableView.rowView(atRow: targetRow, makeIfNecessary: true)
                if let rowContainer {
                    if let identifier = snapshot.controlIdentifier,
                        let matched = findSubview(withIdentifier: identifier, in: rowContainer),
                        let focused = tryFocus(matched, in: activeWindow)
                    {
                        return focused
                    }
                    let controls = GotooKeyViewLoop.focusableViews(in: rowContainer)
                    if let idx = snapshot.controlIndex,
                        let indexed = controls[safe: idx],
                        let focused = tryFocus(indexed, in: activeWindow)
                    {
                        return focused
                    }
                    for candidate in controls {
                        if let focused = tryFocus(candidate, in: activeWindow) {
                            return focused
                        }
                    }
                }
            }
            if let focusedTable = tryFocus(tableView, in: activeWindow) {
                return focusedTable
            }
        }

        for fallback in fallbackControls {
            if let focused = tryFocus(fallback, in: activeWindow) {
                return focused
            }
        }
        return tryFocus(tableView, in: activeWindow)
    }

    private static func resolvedFocusedView(in window: NSWindow) -> NSView? {
        if let textView = window.firstResponder as? NSTextView,
            let delegateView = textView.delegate as? NSView
        {
            return delegateView
        }
        return window.firstResponder as? NSView
    }

    private static func findSubview(withIdentifier identifier: NSUserInterfaceItemIdentifier, in root: NSView) -> NSView? {
        if root.identifier == identifier {
            return root
        }
        for subview in root.subviews {
            if let found = findSubview(withIdentifier: identifier, in: subview) {
                return found
            }
        }
        return nil
    }

    private static func tryFocus(_ view: NSView, in window: NSWindow) -> NSView? {
        let target: NSView = (view as? GotooCapsuleTextField)?.textField ?? view
        guard !target.isHidden, !target.isHiddenOrHasHiddenAncestor, target.alphaValue > 0.01 else {
            return nil
        }
        if let control = target as? NSControl, !control.isEnabled {
            return nil
        }
        if let textField = target as? NSTextField {
            guard textField.isEditable, textField.acceptsFirstResponder else { return nil }
            return window.makeFirstResponder(textField) ? textField : nil
        }
        if target is NSTableView {
            guard target.acceptsFirstResponder else { return nil }
            return window.makeFirstResponder(target) ? target : nil
        }
        guard target.acceptsFirstResponder, target.canBecomeKeyView else {
            return nil
        }
        return window.makeFirstResponder(target) ? target : nil
    }

    static func makeBorderlessScrollView(documentView: NSView) -> GotooScrollView {
        let scroll = GotooScrollView(frame: .zero)
        scroll.documentView = documentView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return scroll
    }
}

/// Pass-through compact empty-state overlay shared across dual-host AI panels.
@MainActor
internal final class PanelEmptyOverlayView: NSView, TextScaleResponsive {
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let symbolPointSize: CGFloat
    private let iconBoxSize: CGFloat
    private let titleFontSize: CGFloat
    private let subtitleFontSize: CGFloat = 10.5
    private let iconWidthConstraint: NSLayoutConstraint
    private let iconHeightConstraint: NSLayoutConstraint
    private var currentSymbolName: String = ""

    internal var iconViewForTesting: NSImageView { iconView }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var currentSymbolNameForTesting: String { currentSymbolName }

    init(
        symbolName: String,
        title: String,
        subtitle: String,
        symbolPointSize: CGFloat,
        iconBoxSize: CGFloat,
        titleFontSize: CGFloat
    ) {
        self.titleLabel = NSTextField(labelWithString: title)
        self.subtitleLabel = NSTextField(labelWithString: subtitle)
        self.symbolPointSize = symbolPointSize
        self.iconBoxSize = iconBoxSize
        self.titleFontSize = titleFontSize
        let scaledIconBox = DesignTokens.scaledDimension(iconBoxSize)
        self.iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: scaledIconBox)
        self.iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: scaledIconBox)
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.font = DesignTokens.fontMedium(titleFontSize)
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = DesignTokens.fontSmall(subtitleFontSize)
        subtitleLabel.alignment = .center
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configure(symbolName: symbolName, title: title, subtitle: subtitle)

        for view: NSView in [iconView, titleLabel, subtitleLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconWidthConstraint,
            iconHeightConstraint,
            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbolName: String, title: String, subtitle: String) {
        currentSymbolName = symbolName
        updateSymbolImage()
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        needsLayout = true
    }

    func applyTextScale() {
        let scaledIconBox = DesignTokens.scaledDimension(iconBoxSize)
        iconWidthConstraint.constant = scaledIconBox
        iconHeightConstraint.constant = scaledIconBox
        titleLabel.font = DesignTokens.fontMedium(titleFontSize)
        subtitleLabel.font = DesignTokens.fontSmall(subtitleFontSize)
        updateSymbolImage()
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private func updateSymbolImage() {
        if let img = NSImage(systemSymbolName: currentSymbolName, accessibilityDescription: nil) {
            let scaledPointSize = DesignTokens.scaledDimension(symbolPointSize)
            let cfg = NSImage.SymbolConfiguration(pointSize: scaledPointSize, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        } else {
            iconView.image = nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func applyTheme(_ theme: ResolvedTheme) {
        iconView.contentTintColor = theme.inkTertiary
        titleLabel.textColor = theme.inkSecondary
        subtitleLabel.textColor = theme.inkTertiary
    }
}
