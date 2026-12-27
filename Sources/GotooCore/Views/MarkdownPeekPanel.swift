import AppKit

@MainActor
private final class MarkdownPeekPanel: NSPanel {
    var onDismissKey: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 53 {
            onDismissKey?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissKey?()
    }
}

/// Lightweight floating Spacebar Peek panel for formatted Markdown previews with a `</>` source toggle.
@MainActor
public final class MarkdownPeekPanelController:
    GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable
{
    public let fileURL: URL
    public var onOpenInEditor: ((URL) -> Void)?

    public private(set) var isShowingSource: Bool = false
    public private(set) var isTruncatedLargeFile: Bool = false
    public private(set) var fileSizeBytes: Int64 = 0
    public private(set) var loadErrorMessage: String?

    private var rawText: String = ""

    private let mainCard = GotooCardView(frame: .zero)
    private let headerBar = NSView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(13.0),
        lineBreakMode: .byTruncatingMiddle
    )
    private let sourceToggleBtn = GotooPillButton(
        title: "</>",
        symbol: "chevron.left.forwardslash.chevron.right",
        style: .neutral,
        tooltip: GotooL10n.text("markdown.peek.tooltip.toggleSource", defaultValue: "Toggle Markdown Source"),
        isToggleable: true
    )
    private let openEditorBtn = GotooPillButton(
        title: GotooL10n.text("markdown.inspector.action.edit", defaultValue: "Edit"),
        symbol: "square.and.pencil",
        style: .accent,
        tooltip: GotooL10n.text("markdown.inspector.tooltip.openEditor", defaultValue: "Open in Markdown Editor")
    )
    private let headerDivider = HairlineView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let textView = NSTextView(frame: .zero)
    private let previewLinkDelegate = MarkdownPreviewLinkDelegate()
    private let loadErrorContainer = BackgroundView(frame: .zero)
    private let loadErrorCard = BackgroundView(frame: .zero)
    private let loadErrorIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 22,
        weight: .medium
    )
    private let loadErrorTitleLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "markdown.error.loadTitle",
            defaultValue: "Unable to Load Markdown File"
        )
    )
    private let loadErrorDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let loadErrorRetryBtn = GotooPillButton(
        title: GotooL10n.text("markdown.error.action.retry", defaultValue: "Retry"),
        symbol: "arrow.clockwise",
        style: .accent,
        tooltip: GotooL10n.text("markdown.error.tooltip.retry", defaultValue: "Retry loading file from disk")
    )

    public var displayedAttributedStringForTesting: NSAttributedString { textView.attributedString() }
    public var displayedStringForTesting: String { textView.string }
    public var isLoadErrorViewVisible: Bool { !loadErrorContainer.isHidden }
    public var isOpenEditorEnabledForTesting: Bool { openEditorBtn.isEnabled }
    public var isSourceToggleEnabledForTesting: Bool { sourceToggleBtn.isEnabled }
    internal var textViewForTesting: NSTextView { textView }
    internal var previewLinkDelegateForTesting: MarkdownPreviewLinkDelegate { previewLinkDelegate }

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL

        let panel = MarkdownPeekPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = fileURL.lastPathComponent
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 440, height: 340)
        super.init(window: panel)

        panel.delegate = self
        panel.onDismissKey = { [weak self] in
            self?.close()
        }

        buildUI()
        registerForThemeUpdates()
        loadDocument()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        mainCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(mainCard)

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = fileURL.lastPathComponent
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sourceToggleBtn.horizontalPadding = 8
        sourceToggleBtn.verticalPadding = 3
        sourceToggleBtn.target = self
        sourceToggleBtn.action = #selector(actToggleSource)
        sourceToggleBtn.translatesAutoresizingMaskIntoConstraints = false

        openEditorBtn.horizontalPadding = 9
        openEditorBtn.verticalPadding = 3
        openEditorBtn.target = self
        openEditorBtn.action = #selector(actOpenEditor)
        openEditorBtn.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(sourceToggleBtn)
        headerBar.addSubview(openEditorBtn)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 18, height: 14)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 660, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = previewLinkDelegate

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder

        loadErrorContainer.isHidden = true
        loadErrorContainer.translatesAutoresizingMaskIntoConstraints = false

        loadErrorCard.cornerRadius = DesignTokens.radiusCard
        loadErrorCard.borderWidth = DesignTokens.strokeRegular
        loadErrorCard.translatesAutoresizingMaskIntoConstraints = false

        loadErrorIconView.translatesAutoresizingMaskIntoConstraints = false
        loadErrorIconView.accessibilityLabel = GotooL10n.text(
            "markdown.error.loadTitle",
            defaultValue: "Unable to Load Markdown File"
        )

        loadErrorTitleLabel.font = DesignTokens.fontTitle(13.0)
        loadErrorTitleLabel.alignment = .center
        loadErrorTitleLabel.lineBreakMode = .byWordWrapping
        loadErrorTitleLabel.maximumNumberOfLines = 0
        loadErrorTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        loadErrorDetailLabel.font = DesignTokens.fontSmall(11.5)
        loadErrorDetailLabel.alignment = .center
        loadErrorDetailLabel.lineBreakMode = .byWordWrapping
        loadErrorDetailLabel.maximumNumberOfLines = 0
        loadErrorDetailLabel.isSelectable = true
        loadErrorDetailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        loadErrorRetryBtn.horizontalPadding = 12
        loadErrorRetryBtn.verticalPadding = 4
        loadErrorRetryBtn.target = self
        loadErrorRetryBtn.action = #selector(actRetryLoad)
        loadErrorRetryBtn.translatesAutoresizingMaskIntoConstraints = false

        let loadErrorStack = NSStackView(views: [
            loadErrorIconView,
            loadErrorTitleLabel,
            loadErrorDetailLabel,
            loadErrorRetryBtn,
        ])
        loadErrorStack.orientation = .vertical
        loadErrorStack.alignment = .centerX
        loadErrorStack.spacing = 8
        loadErrorStack.setCustomSpacing(12, after: loadErrorDetailLabel)
        loadErrorStack.translatesAutoresizingMaskIntoConstraints = false

        loadErrorCard.addSubview(loadErrorStack)
        loadErrorContainer.addSubview(loadErrorCard)

        let card = mainCard.contentContainer
        card.addSubview(headerBar)
        card.addSubview(headerDivider)
        card.addSubview(scrollView)
        card.addSubview(loadErrorContainer)

        NSLayoutConstraint.activate([
            mainCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            mainCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            mainCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            mainCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),

            headerBar.topAnchor.constraint(equalTo: card.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 40),

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sourceToggleBtn.leadingAnchor, constant: -10),

            openEditorBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -12),
            openEditorBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            openEditorBtn.heightAnchor.constraint(equalToConstant: 24),

            sourceToggleBtn.trailingAnchor.constraint(equalTo: openEditorBtn.leadingAnchor, constant: -6),
            sourceToggleBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            sourceToggleBtn.heightAnchor.constraint(equalToConstant: 24),

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            loadErrorContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            loadErrorContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            loadErrorContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            loadErrorContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            loadErrorCard.centerXAnchor.constraint(equalTo: loadErrorContainer.centerXAnchor),
            loadErrorCard.centerYAnchor.constraint(equalTo: loadErrorContainer.centerYAnchor, constant: -6),
            loadErrorCard.leadingAnchor.constraint(greaterThanOrEqualTo: loadErrorContainer.leadingAnchor, constant: 20),
            loadErrorCard.trailingAnchor.constraint(lessThanOrEqualTo: loadErrorContainer.trailingAnchor, constant: -20),
            loadErrorCard.widthAnchor.constraint(lessThanOrEqualToConstant: 380),

            loadErrorIconView.widthAnchor.constraint(equalToConstant: 28),
            loadErrorIconView.heightAnchor.constraint(equalToConstant: 28),

            loadErrorRetryBtn.heightAnchor.constraint(equalToConstant: 26),

            loadErrorStack.topAnchor.constraint(equalTo: loadErrorCard.topAnchor, constant: 18),
            loadErrorStack.leadingAnchor.constraint(equalTo: loadErrorCard.leadingAnchor, constant: 18),
            loadErrorStack.trailingAnchor.constraint(equalTo: loadErrorCard.trailingAnchor, constant: -18),
            loadErrorStack.bottomAnchor.constraint(equalTo: loadErrorCard.bottomAnchor, constant: -18),
        ])
    }

    public func reloadFromDisk() {
        loadDocument()
    }

    public func triggerLoadErrorRetryForTesting() {
        actRetryLoad()
    }

    @objc
    private func actRetryLoad() {
        loadDocument()
    }

    private func loadDocument() {
        let hadLoadError = (loadErrorMessage != nil)
        do {
            let loaded = try MarkdownDocumentService.loadDocument(from: fileURL)
            loadErrorMessage = nil
            rawText = loaded.text
            isTruncatedLargeFile = loaded.isTruncatedLargeFile
            fileSizeBytes = loaded.fileSizeBytes
            scrollView.isHidden = false
            loadErrorContainer.isHidden = true
            openEditorBtn.isEnabled = true
            sourceToggleBtn.isEnabled = true
            sourceToggleBtn.isToggledOn = isShowingSource
            applyTheme()
            if hadLoadError {
                rebuildKeyViewLoop()
            }
        } catch {
            let message = error.localizedDescription
            loadErrorMessage = message
            rawText = ""
            isTruncatedLargeFile = false
            fileSizeBytes = 0
            textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
            loadErrorDetailLabel.stringValue = message
            scrollView.isHidden = true
            loadErrorContainer.isHidden = false
            openEditorBtn.isEnabled = false
            sourceToggleBtn.isEnabled = false
            sourceToggleBtn.isToggledOn = false
            applyLoadErrorTheme()
            if !hadLoadError {
                rebuildKeyViewLoop()
            }
        }
    }

    public func toggleSourceMode() {
        guard loadErrorMessage == nil else { return }
        setShowingSource(!isShowingSource)
    }

    public func setShowingSource(_ showSource: Bool) {
        guard loadErrorMessage == nil else { return }
        isShowingSource = showSource
        sourceToggleBtn.isToggledOn = showSource
        renderContent()
    }

    @objc
    private func actToggleSource() {
        toggleSourceMode()
    }

    @objc
    private func actOpenEditor() {
        guard loadErrorMessage == nil else { return }
        let url = fileURL
        close()
        onOpenInEditor?(url)
    }

    private func renderContent() {
        let theme = AppState.shared.resolvedTheme
        if isShowingSource {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.5
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMonospace(12.0),
                .foregroundColor: theme.inkPrimary,
                .paragraphStyle: style,
            ]
            textView.textStorage?.setAttributedString(NSAttributedString(string: rawText, attributes: attrs))
        } else {
            let notice = isTruncatedLargeFile ? MarkdownDocumentService.largeFileNotice(fileSizeBytes: fileSizeBytes) : nil
            let rendered = MarkdownDocumentService.render(
                rawText,
                theme: theme,
                baseFontSize: 13.0,
                largeFileNotice: notice
            )
            textView.textStorage?.setAttributedString(rendered.attributedString)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        mainCard.applyTheme()
        headerDivider.lineColor = theme.hairline
        titleLabel.textColor = theme.inkPrimary
        scrollView.backgroundColor = theme.surfaceBackground
        scrollView.applyThemeToScrollers()
        textView.linkTextAttributes = [
            .foregroundColor: theme.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        sourceToggleBtn.applyTheme()
        openEditorBtn.applyTheme()
        applyLoadErrorTheme()
        if loadErrorMessage == nil {
            renderContent()
        }
    }

    private func applyLoadErrorTheme() {
        let theme = AppState.shared.resolvedTheme
        loadErrorContainer.backgroundColor = theme.surfaceBackground
        loadErrorCard.backgroundColor = theme.surfaceRaised
        loadErrorCard.borderColor = theme.danger.withAlphaComponent(theme.isDark ? 0.45 : 0.35)
        loadErrorIconView.tintColor = theme.danger
        loadErrorTitleLabel.textColor = theme.inkPrimary
        loadErrorDetailLabel.textColor = theme.inkSecondary
        loadErrorRetryBtn.applyTheme()
    }
}
