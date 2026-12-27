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

    static func rebuildKeyViewLoop(
        window: NSWindow?,
        rootView: NSView,
        isEmbedded: Bool
    ) {
        guard !isEmbedded, let window else { return }
        GotooKeyViewLoop.rebuild(in: window, orderedRoots: [rootView])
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
internal final class PanelEmptyOverlayView: NSView {
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let symbolPointSize: CGFloat

    internal var iconViewForTesting: NSImageView { iconView }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal private(set) var currentSymbolNameForTesting: String = ""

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
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.font = DesignTokens.fontMedium(titleFontSize)
        titleLabel.alignment = .center

        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail

        configure(symbolName: symbolName, title: title, subtitle: subtitle)

        for view: NSView in [iconView, titleLabel, subtitleLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: iconBoxSize),
            iconView.heightAnchor.constraint(equalToConstant: iconBoxSize),
            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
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
        currentSymbolNameForTesting = symbolName
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        } else {
            iconView.image = nil
        }
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        needsLayout = true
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
