import AppKit

@MainActor
private final class MarkdownEditorWindow: NSWindow {
    var onSaveShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command],
            event.charactersIgnoringModifiers?.lowercased() == "s"
        {
            onSaveShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Dedicated native AppKit Markdown editor window with Preview, Edit, live Split modes,
/// collapsible "On this page" heading outline, Cmd+S atomic saving, and unsaved-edit protection.
@MainActor
public final class MarkdownEditorWindowController:
    GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive,
    NSTextViewDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSSplitViewDelegate
{
    public enum ViewMode: Int, CaseIterable, Sendable {
        case preview = 0
        case edit = 1
        case split = 2
    }

    public enum UnsavedChangesDecision: Equatable, Sendable {
        case save
        case discard
        case cancel
    }

    public enum ExternalConflictDecision: Equatable, Sendable {
        case overwrite
        case reloadFromDisk
        case cancel
    }

    public let fileURL: URL
    public var onDidSave: ((URL) -> Void)?
    public var announcementService: AccessibilityAnnouncementService

    public private(set) var viewMode: ViewMode = .split
    public private(set) var isOutlineVisible: Bool = true
    public private(set) var isDirty: Bool = false
    public private(set) var isReadOnly: Bool = false
    public private(set) var isTruncatedLargeFile: Bool = false
    public private(set) var fileSizeBytes: Int64 = 0
    public private(set) var headings: [MarkdownHeadingItem] = []
    public private(set) var loadErrorMessage: String?
    public private(set) var lastSaveErrorMessage: String?

    public var unsavedChangesDecisionForTesting: (() -> UnsavedChangesDecision)?
    public var externalConflictDecisionForTesting: (() -> ExternalConflictDecision)?
    public var saveErrorHandlerForTesting: ((String) -> Void)?

    private var savedText: String = ""
    private var lastKnownModificationDate: Date?
    private var liveRenderTask: Task<Void, Never>?
    private var suppressTextChangeHandling = false
    private var allowCloseWithoutPrompt = false
    private var isConfirmingClose = false
    internal var pendingCloseConfirmationTaskForTesting: Task<Void, Never>?

    private let mainCard = GotooCardView(frame: .zero)
    private let headerBar = NSView(frame: .zero)
    private let outlineToggleBtn = GotooPillButton(
        title: "",
        symbol: "sidebar.left",
        style: .neutral,
        compactIconOnly: true,
        tooltip: GotooL10n.text("markdown.editor.tooltip.toggleOutline", defaultValue: "Toggle Outline"),
        isToggleable: true
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(13.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingTail
    )
    private let modeSegmented = GotooSegmentedPill(frame: .zero)
    private let saveBtn = GotooPillButton(
        title: GotooL10n.text("markdown.editor.action.save", defaultValue: "Save"),
        symbol: "square.and.arrow.down",
        style: .accent,
        tooltip: GotooL10n.text("markdown.editor.tooltip.save", defaultValue: "Save (⌘S)")
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let outerSplitView = NSSplitView(frame: .zero)
    private let outlineContainer = BackgroundView(frame: .zero)
    private let outlineHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("markdown.outline.title", defaultValue: "On this page"),
        font: DesignTokens.fontSection(11.0),
        lineBreakMode: .byTruncatingTail
    )
    private let outlineEmptyLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text("markdown.outline.empty", defaultValue: "No headings")
    )
    private let outlineScroll = GotooScrollView(frame: .zero)
    private let outlineTableView = NSTableView(frame: .zero)

    private let workspaceContainer = NSView(frame: .zero)
    private let editorSplitView = NSSplitView(frame: .zero)
    private let editorScroll = GotooScrollView(frame: .zero)
    private let editorTextView = NSTextView(frame: .zero)
    private let previewScroll = GotooScrollView(frame: .zero)
    private let previewTextView = NSTextView(frame: .zero)
    private let previewLinkDelegate = MarkdownPreviewLinkDelegate()
    private let loadErrorContainer = BackgroundView(frame: .zero)
    private let loadErrorCard = BackgroundView(frame: .zero)
    private let loadErrorIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 24,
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

    private var headerBarHeightConstraint: NSLayoutConstraint?
    private var outlineToggleBtnHeightConstraint: NSLayoutConstraint?
    private var modeSegmentedHeightConstraint: NSLayoutConstraint?
    private var saveBtnHeightConstraint: NSLayoutConstraint?
    private var outlineHeaderHeightConstraint: NSLayoutConstraint?
    private var loadErrorRetryBtnHeightConstraint: NSLayoutConstraint?

    public var currentEditorText: String { editorTextView.string }
    public var currentPreviewAttributedString: NSAttributedString { previewTextView.attributedString() }
    internal var modeSegmentedForTesting: GotooSegmentedPill { modeSegmented }
    internal var outlineTableViewForTesting: NSTableView { outlineTableView }
    internal var editorTextViewForTesting: NSTextView { editorTextView }
    internal var previewTextViewForTesting: NSTextView { previewTextView }
    internal var outlineHeaderLabelForTesting: NSTextField { outlineHeaderLabel }
    internal var headerBarForTesting: NSView { headerBar }
    internal var outlineHeaderHeightConstraintForTesting: NSLayoutConstraint? { outlineHeaderHeightConstraint }
    internal var previewLinkDelegateForTesting: MarkdownPreviewLinkDelegate { previewLinkDelegate }
    public var isEditorPaneVisible: Bool { !editorScroll.isHidden }
    public var isPreviewPaneVisible: Bool { !previewScroll.isHidden }
    public var isOutlineSidebarVisible: Bool { !outlineContainer.isHidden }
    public var isLoadErrorViewVisible: Bool { !loadErrorContainer.isHidden }
    public var statusTextForTesting: String { statusLabel.stringValue }
    public var statusToolTipForTesting: String? { statusLabel.toolTip }
    public var isModeSegmentedEnabledForTesting: Bool { modeSegmented.isEnabled }
    public var isSaveButtonEnabledForTesting: Bool { saveBtn.isEnabled }

    public init(
        fileURL: URL,
        initialMode: ViewMode = .split,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.fileURL = fileURL.standardizedFileURL
        self.viewMode = initialMode
        self.announcementService = announcementService

        let window = MarkdownEditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = fileURL.lastPathComponent
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 680, height: 460)
        super.init(window: window)

        window.delegate = self
        window.onSaveShortcut = { [weak self] in
            self?.saveDocument(nil)
        }

        buildUI()
        registerForThemeUpdates()
        loadDocumentFromDisk()
        applyTheme()
        applyViewMode(animated: false)
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func close() {
        pendingCloseConfirmationTaskForTesting?.cancel()
        pendingCloseConfirmationTaskForTesting = nil
        isConfirmingClose = false
        liveRenderTask?.cancel()
        liveRenderTask = nil
        super.close()
    }

    public func windowWillClose(_ notification: Notification) {
        pendingCloseConfirmationTaskForTesting?.cancel()
        pendingCloseConfirmationTaskForTesting = nil
        isConfirmingClose = false
        liveRenderTask?.cancel()
        liveRenderTask = nil
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowCloseWithoutPrompt || !isDirty || isReadOnly {
            return true
        }
        if let hook = unsavedChangesDecisionForTesting {
            switch hook() {
            case .save:
                return saveChangesSynchronouslyForTesting()
            case .discard:
                lastSaveErrorMessage = nil
                isDirty = false
                window?.isDocumentEdited = false
                updateHeaderState()
                return true
            case .cancel:
                return false
            }
        }
        requestConfirmedClose()
        return false
    }

    private func requestConfirmedClose() {
        guard !isConfirmingClose else { return }
        isConfirmingClose = true
        pendingCloseConfirmationTaskForTesting = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isConfirmingClose = false
                self.pendingCloseConfirmationTaskForTesting = nil
            }
            let decision = await self.resolveUnsavedChangesDecision()
            guard !Task.isCancelled else { return }
            switch decision {
            case .save:
                let saved = await self.saveChanges()
                guard !Task.isCancelled && saved else { return }
                self.performConfirmedClose()
            case .discard:
                self.isDirty = false
                self.window?.isDocumentEdited = false
                self.updateHeaderState()
                self.performConfirmedClose()
            case .cancel:
                return
            }
        }
    }

    private func performConfirmedClose() {
        allowCloseWithoutPrompt = true
        window?.close()
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        mainCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(mainCard)

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        outerSplitView.translatesAutoresizingMaskIntoConstraints = false

        let card = mainCard.contentContainer
        card.addSubview(headerBar)
        card.addSubview(headerDivider)
        card.addSubview(outerSplitView)

        outlineToggleBtn.isToggledOn = isOutlineVisible
        outlineToggleBtn.horizontalPadding = 6
        outlineToggleBtn.verticalPadding = 4
        outlineToggleBtn.target = self
        outlineToggleBtn.action = #selector(actToggleOutline)
        outlineToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        outlineToggleBtn.setAccessibilityLabel(
            GotooL10n.text("markdown.editor.tooltip.toggleOutline", defaultValue: "Toggle Outline")
        )

        titleLabel.stringValue = fileURL.lastPathComponent
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        modeSegmented.configure(items: [
            GotooSegmentedPill.Item(
                title: GotooL10n.text("markdown.mode.preview", defaultValue: "Preview"),
                symbol: "doc.richtext",
                tooltip: GotooL10n.text("markdown.mode.preview", defaultValue: "Preview")
            ),
            GotooSegmentedPill.Item(
                title: GotooL10n.text("markdown.mode.edit", defaultValue: "Edit"),
                symbol: "pencil",
                tooltip: GotooL10n.text("markdown.mode.edit", defaultValue: "Edit")
            ),
            GotooSegmentedPill.Item(
                title: GotooL10n.text("markdown.mode.split", defaultValue: "Split"),
                symbol: "rectangle.split.2x1",
                tooltip: GotooL10n.text("markdown.mode.split", defaultValue: "Split")
            ),
        ])
        modeSegmented.selectedIndex = viewMode.rawValue
        modeSegmented.onSelect = { [weak self] idx in
            guard let self, let mode = ViewMode(rawValue: idx) else { return }
            self.setViewMode(mode)
        }
        modeSegmented.translatesAutoresizingMaskIntoConstraints = false
        modeSegmented.setAccessibilityLabel(
            GotooL10n.text("markdown.editor.a11y.viewMode", defaultValue: "View Mode")
        )

        saveBtn.horizontalPadding = 10
        saveBtn.verticalPadding = 4
        saveBtn.keyEquivalent = "s"
        saveBtn.keyEquivalentModifierMask = [.command]
        saveBtn.target = self
        saveBtn.action = #selector(saveDocument(_:))
        saveBtn.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(outlineToggleBtn)
        headerBar.addSubview(titleLabel)
        headerBar.addSubview(statusLabel)
        headerBar.addSubview(modeSegmented)
        headerBar.addSubview(saveBtn)

        // Outline sidebar
        outlineContainer.cornerRadius = DesignTokens.radiusNone
        outlineContainer.borderWidth = 0

        outlineHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        outlineEmptyLabel.font = DesignTokens.fontSmall(11.5)
        outlineEmptyLabel.alignment = .center
        outlineEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let headingCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading"))
        headingCol.resizingMask = .autoresizingMask
        outlineTableView.addTableColumn(headingCol)
        outlineTableView.headerView = nil
        outlineTableView.rowHeight = DesignTokens.scaledRowHeight(26)
        outlineTableView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineTableView.backgroundColor = .clear
        outlineTableView.selectionHighlightStyle = .regular
        outlineTableView.dataSource = self
        outlineTableView.delegate = self
        GotooAccessibilityHelpers.labelTable(
            outlineTableView,
            label: GotooL10n.text("markdown.editor.a11y.outline", defaultValue: "Document Outline"),
            help: GotooL10n.text(
                "markdown.editor.a11y.outlineHelp",
                defaultValue: "Select a heading to jump to its section"
            )
        )

        outlineScroll.documentView = outlineTableView
        outlineScroll.hasVerticalScroller = true
        outlineScroll.hasHorizontalScroller = false
        outlineScroll.drawsBackground = false
        outlineScroll.borderType = .noBorder
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false

        outlineContainer.addSubview(outlineHeaderLabel)
        outlineContainer.addSubview(outlineScroll)
        outlineContainer.addSubview(outlineEmptyLabel)

        // Editor & Preview split
        editorTextView.isEditable = true
        editorTextView.isSelectable = true
        editorTextView.isRichText = false
        editorTextView.allowsUndo = true
        editorTextView.isAutomaticQuoteSubstitutionEnabled = false
        editorTextView.isAutomaticDashSubstitutionEnabled = false
        editorTextView.isAutomaticTextReplacementEnabled = false
        editorTextView.isAutomaticSpellingCorrectionEnabled = false
        editorTextView.isVerticallyResizable = true
        editorTextView.isHorizontallyResizable = false
        editorTextView.autoresizingMask = [.width]
        editorTextView.textContainerInset = NSSize(width: 14, height: 14)
        editorTextView.textContainer?.widthTracksTextView = true
        editorTextView.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        editorTextView.delegate = self
        editorTextView.setAccessibilityLabel(
            GotooL10n.text("markdown.editor.a11y.editor", defaultValue: "Markdown Source Editor")
        )

        editorScroll.documentView = editorTextView
        editorScroll.hasVerticalScroller = true
        editorScroll.hasHorizontalScroller = false
        editorScroll.drawsBackground = true
        editorScroll.borderType = .noBorder

        previewTextView.isEditable = false
        previewTextView.isSelectable = true
        previewTextView.isRichText = true
        previewTextView.drawsBackground = false
        previewTextView.isVerticallyResizable = true
        previewTextView.isHorizontallyResizable = false
        previewTextView.autoresizingMask = [.width]
        previewTextView.textContainerInset = NSSize(width: 18, height: 16)
        previewTextView.textContainer?.widthTracksTextView = true
        previewTextView.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        previewTextView.delegate = previewLinkDelegate
        previewTextView.setAccessibilityLabel(
            GotooL10n.text("markdown.editor.a11y.preview", defaultValue: "Markdown Preview")
        )

        previewScroll.documentView = previewTextView
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = false
        previewScroll.drawsBackground = true
        previewScroll.borderType = .noBorder

        editorSplitView.isVertical = true
        editorSplitView.dividerStyle = .thin
        editorSplitView.delegate = self
        editorSplitView.translatesAutoresizingMaskIntoConstraints = false
        editorSplitView.addArrangedSubview(editorScroll)
        editorSplitView.addArrangedSubview(previewScroll)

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

        loadErrorTitleLabel.font = DesignTokens.fontTitle(13.5)
        loadErrorTitleLabel.alignment = .center
        loadErrorTitleLabel.lineBreakMode = .byWordWrapping
        loadErrorTitleLabel.maximumNumberOfLines = 0
        loadErrorTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        loadErrorDetailLabel.font = DesignTokens.fontSmall(12.0)
        loadErrorDetailLabel.alignment = .center
        loadErrorDetailLabel.lineBreakMode = .byWordWrapping
        loadErrorDetailLabel.maximumNumberOfLines = 0
        loadErrorDetailLabel.isSelectable = true
        loadErrorDetailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        loadErrorRetryBtn.horizontalPadding = 12
        loadErrorRetryBtn.verticalPadding = 5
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
        loadErrorStack.setCustomSpacing(14, after: loadErrorDetailLabel)
        loadErrorStack.translatesAutoresizingMaskIntoConstraints = false

        loadErrorCard.addSubview(loadErrorStack)
        loadErrorContainer.addSubview(loadErrorCard)

        workspaceContainer.addSubview(editorSplitView)
        workspaceContainer.addSubview(loadErrorContainer)

        outerSplitView.isVertical = true
        outerSplitView.dividerStyle = .thin
        outerSplitView.delegate = self
        outerSplitView.addArrangedSubview(outlineContainer)
        outerSplitView.addArrangedSubview(workspaceContainer)

        let headerBarHeight = headerBar.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(44))
        headerBarHeightConstraint = headerBarHeight
        let outlineToggleBtnHeight = outlineToggleBtn.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(26))
        outlineToggleBtnHeightConstraint = outlineToggleBtnHeight
        let modeSegmentedHeight = modeSegmented.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(28))
        modeSegmentedHeightConstraint = modeSegmentedHeight
        let saveBtnHeight = saveBtn.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(26))
        saveBtnHeightConstraint = saveBtnHeight
        let outlineHeaderHeight = outlineHeaderLabel.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(18))
        outlineHeaderHeightConstraint = outlineHeaderHeight
        let loadErrorRetryBtnHeight = loadErrorRetryBtn.heightAnchor.constraint(equalToConstant: DesignTokens.scaledDimension(28))
        loadErrorRetryBtnHeightConstraint = loadErrorRetryBtnHeight

        NSLayoutConstraint.activate([
            mainCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            mainCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            mainCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            mainCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            headerBar.topAnchor.constraint(equalTo: card.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerBarHeight,

            outlineToggleBtn.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            outlineToggleBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            outlineToggleBtnHeight,

            titleLabel.leadingAnchor.constraint(equalTo: outlineToggleBtn.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: modeSegmented.leadingAnchor, constant: -12),

            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            statusLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: modeSegmented.leadingAnchor, constant: -12),

            modeSegmented.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor),
            modeSegmented.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            modeSegmentedHeight,

            saveBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -12),
            saveBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            saveBtnHeight,

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            outerSplitView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            outerSplitView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            outerSplitView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            outerSplitView.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            outlineHeaderLabel.topAnchor.constraint(equalTo: outlineContainer.topAnchor, constant: 10),
            outlineHeaderLabel.leadingAnchor.constraint(equalTo: outlineContainer.leadingAnchor, constant: 12),
            outlineHeaderLabel.trailingAnchor.constraint(equalTo: outlineContainer.trailingAnchor, constant: -12),
            outlineHeaderHeight,

            outlineScroll.topAnchor.constraint(equalTo: outlineHeaderLabel.bottomAnchor, constant: 6),
            outlineScroll.leadingAnchor.constraint(equalTo: outlineContainer.leadingAnchor),
            outlineScroll.trailingAnchor.constraint(equalTo: outlineContainer.trailingAnchor),
            outlineScroll.bottomAnchor.constraint(equalTo: outlineContainer.bottomAnchor, constant: -6),

            outlineEmptyLabel.centerXAnchor.constraint(equalTo: outlineContainer.centerXAnchor),
            outlineEmptyLabel.centerYAnchor.constraint(equalTo: outlineContainer.centerYAnchor),
            outlineEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: outlineContainer.leadingAnchor, constant: 12),
            outlineEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: outlineContainer.trailingAnchor, constant: -12),

            editorSplitView.topAnchor.constraint(equalTo: workspaceContainer.topAnchor),
            editorSplitView.leadingAnchor.constraint(equalTo: workspaceContainer.leadingAnchor),
            editorSplitView.trailingAnchor.constraint(equalTo: workspaceContainer.trailingAnchor),
            editorSplitView.bottomAnchor.constraint(equalTo: workspaceContainer.bottomAnchor),

            loadErrorContainer.topAnchor.constraint(equalTo: workspaceContainer.topAnchor),
            loadErrorContainer.leadingAnchor.constraint(equalTo: workspaceContainer.leadingAnchor),
            loadErrorContainer.trailingAnchor.constraint(equalTo: workspaceContainer.trailingAnchor),
            loadErrorContainer.bottomAnchor.constraint(equalTo: workspaceContainer.bottomAnchor),

            loadErrorCard.centerXAnchor.constraint(equalTo: loadErrorContainer.centerXAnchor),
            loadErrorCard.centerYAnchor.constraint(equalTo: loadErrorContainer.centerYAnchor, constant: -8),
            loadErrorCard.leadingAnchor.constraint(greaterThanOrEqualTo: loadErrorContainer.leadingAnchor, constant: 24),
            loadErrorCard.trailingAnchor.constraint(lessThanOrEqualTo: loadErrorContainer.trailingAnchor, constant: -24),
            loadErrorCard.widthAnchor.constraint(lessThanOrEqualToConstant: 420),

            loadErrorIconView.widthAnchor.constraint(equalToConstant: 32),
            loadErrorIconView.heightAnchor.constraint(equalToConstant: 32),

            loadErrorRetryBtnHeight,

            loadErrorStack.topAnchor.constraint(equalTo: loadErrorCard.topAnchor, constant: 20),
            loadErrorStack.leadingAnchor.constraint(equalTo: loadErrorCard.leadingAnchor, constant: 20),
            loadErrorStack.trailingAnchor.constraint(equalTo: loadErrorCard.trailingAnchor, constant: -20),
            loadErrorStack.bottomAnchor.constraint(equalTo: loadErrorCard.bottomAnchor, constant: -20),
        ])

        outerSplitView.setPosition(210, ofDividerAt: 0)
    }

    // MARK: - Document Loading & Saving

    public func reloadFromDisk() {
        loadDocumentFromDisk()
    }

    public func triggerLoadErrorRetryForTesting() {
        actRetryLoad()
    }

    @objc
    private func actRetryLoad() {
        reloadFromDisk()
    }

    private func loadDocumentFromDisk() {
        let hadLoadError = (loadErrorMessage != nil)
        do {
            let loaded = try MarkdownDocumentService.loadDocument(from: fileURL)
            loadErrorMessage = nil
            lastSaveErrorMessage = nil
            savedText = loaded.text
            lastKnownModificationDate = loaded.modificationDate
            isTruncatedLargeFile = loaded.isTruncatedLargeFile
            isReadOnly = loaded.isReadOnly
            fileSizeBytes = loaded.fileSizeBytes
            isDirty = false
            window?.isDocumentEdited = false

            suppressTextChangeHandling = true
            editorTextView.string = loaded.text
            editorTextView.isEditable = !loaded.isReadOnly
            suppressTextChangeHandling = false

            editorSplitView.isHidden = false
            loadErrorContainer.isHidden = true

            if loaded.isReadOnly && viewMode == .edit {
                viewMode = .preview
                modeSegmented.selectedIndex = ViewMode.preview.rawValue
            }
            applyViewMode(animated: false)

            updateHeaderState(announceStatus: loaded.isReadOnly || loaded.isTruncatedLargeFile)
            applyTheme()
            if hadLoadError {
                rebuildKeyViewLoop()
            }
        } catch {
            let message = error.localizedDescription
            loadErrorMessage = message
            lastSaveErrorMessage = nil
            savedText = ""
            lastKnownModificationDate = nil
            isTruncatedLargeFile = false
            fileSizeBytes = 0
            isReadOnly = true
            isDirty = false
            window?.isDocumentEdited = false

            suppressTextChangeHandling = true
            editorTextView.string = ""
            editorTextView.isEditable = false
            suppressTextChangeHandling = false

            headings = []
            outlineEmptyLabel.isHidden = false
            outlineTableView.reloadData()

            loadErrorDetailLabel.stringValue = message
            editorSplitView.isHidden = true
            loadErrorContainer.isHidden = false

            updateHeaderState(announceStatus: true)
            applyLoadErrorTheme()
            if !hadLoadError {
                rebuildKeyViewLoop()
            }
        }
    }

    @objc
    public func saveDocument(_ sender: Any?) {
        Task { @MainActor [weak self] in
            _ = await self?.saveChanges()
        }
    }

    @discardableResult
    public func saveChanges(forceOverwrite: Bool = false) async -> Bool {
        guard loadErrorMessage == nil else {
            return false
        }
        guard !isReadOnly else {
            let message = MarkdownDocumentError.readOnlyDocument.localizedDescription
            statusLabel.setAccessibleStatus(
                message,
                priority: .high,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel
            )
            statusLabel.toolTip = message
            return false
        }
        let textToSave = editorTextView.string
        do {
            let updatedDate = try MarkdownDocumentService.saveDocument(
                textToSave,
                to: fileURL,
                expectedModificationDate: lastKnownModificationDate,
                forceOverwrite: forceOverwrite
            )
            completeSuccessfulSave(textToSave: textToSave, updatedDate: updatedDate)
            return true
        } catch MarkdownDocumentError.externalModificationDetected {
            let decision = await resolveExternalConflictDecision()
            switch decision {
            case .overwrite:
                return await saveChanges(forceOverwrite: true)
            case .reloadFromDisk:
                loadDocumentFromDisk()
                return false
            case .cancel:
                return false
            }
        } catch {
            let message = error.localizedDescription
            lastSaveErrorMessage = message
            updateHeaderState(announceStatus: true)
            await presentSaveErrorAlert(message: message)
            return false
        }
    }

    private func saveChangesSynchronouslyForTesting(forceOverwrite: Bool = false) -> Bool {
        guard loadErrorMessage == nil else {
            return false
        }
        guard !isReadOnly else {
            let message = MarkdownDocumentError.readOnlyDocument.localizedDescription
            statusLabel.setAccessibleStatus(
                message,
                priority: .high,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel
            )
            statusLabel.toolTip = message
            return false
        }
        let textToSave = editorTextView.string
        do {
            let updatedDate = try MarkdownDocumentService.saveDocument(
                textToSave,
                to: fileURL,
                expectedModificationDate: lastKnownModificationDate,
                forceOverwrite: forceOverwrite
            )
            completeSuccessfulSave(textToSave: textToSave, updatedDate: updatedDate)
            return true
        } catch MarkdownDocumentError.externalModificationDetected {
            guard let hook = externalConflictDecisionForTesting else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let saved = await self.saveChanges()
                    if saved {
                        self.performConfirmedClose()
                    }
                }
                return false
            }
            switch hook() {
            case .overwrite:
                return saveChangesSynchronouslyForTesting(forceOverwrite: true)
            case .reloadFromDisk:
                loadDocumentFromDisk()
                return false
            case .cancel:
                return false
            }
        } catch {
            let message = error.localizedDescription
            lastSaveErrorMessage = message
            updateHeaderState(announceStatus: true)
            if let handler = saveErrorHandlerForTesting {
                handler(message)
            } else {
                Task { @MainActor [weak self] in
                    await self?.presentSaveErrorAlert(message: message)
                }
            }
            return false
        }
    }

    private func completeSuccessfulSave(textToSave: String, updatedDate: Date?) {
        lastSaveErrorMessage = nil
        savedText = textToSave
        lastKnownModificationDate = updatedDate ?? MarkdownDocumentService.modificationDate(for: fileURL)
        isDirty = false
        window?.isDocumentEdited = false
        let savedTextLabel = GotooL10n.text("markdown.editor.status.saved", defaultValue: "Saved")
        statusLabel.setAccessibleStatus(
            savedTextLabel,
            priority: .medium,
            channel: .markdownEditor,
            service: announcementService,
            element: window ?? statusLabel
        )
        statusLabel.toolTip = savedTextLabel
        updateHeaderState()
        onDidSave?(fileURL)
    }

    // MARK: - Mode, Outline & Live Preview

    public func setViewMode(_ mode: ViewMode) {
        viewMode = mode
        if modeSegmented.selectedIndex != mode.rawValue {
            modeSegmented.selectedIndex = mode.rawValue
        }
        applyViewMode(animated: false)
        if mode == .preview || mode == .split {
            renderPreviewNow()
        }
        rebuildKeyViewLoop()
    }

    public func setOutlineVisible(_ visible: Bool) {
        guard isOutlineVisible != visible else { return }
        isOutlineVisible = visible
        outlineToggleBtn.isToggledOn = visible
        outlineContainer.isHidden = !visible
        outerSplitView.adjustSubviews()
        rebuildKeyViewLoop()
        let announcement =
            visible
            ? GotooL10n.text("markdown.editor.a11y.outlineShown", defaultValue: "Outline shown")
            : GotooL10n.text("markdown.editor.a11y.outlineHidden", defaultValue: "Outline hidden")
        announcementService.announce(
            announcement,
            priority: .medium,
            channel: .markdownEditor,
            element: window ?? outlineToggleBtn
        )
    }

    public func toggleOutlineSidebar() {
        setOutlineVisible(!isOutlineVisible)
    }

    @objc
    private func actToggleOutline() {
        toggleOutlineSidebar()
    }

    private func applyViewMode(animated: Bool) {
        _ = animated
        switch viewMode {
        case .preview:
            editorScroll.isHidden = true
            previewScroll.isHidden = false
        case .edit:
            editorScroll.isHidden = false
            previewScroll.isHidden = true
        case .split:
            editorScroll.isHidden = false
            previewScroll.isHidden = false
            let half = max(240, floor(workspaceContainer.bounds.width * 0.5))
            editorSplitView.setPosition(half, ofDividerAt: 0)
        }
        editorSplitView.adjustSubviews()
    }

    public func setEditorTextForTesting(_ text: String) {
        suppressTextChangeHandling = true
        editorTextView.string = text
        suppressTextChangeHandling = false
        handleEditorTextChanged(immediate: true)
    }

    public func textDidChange(_ notification: Notification) {
        guard !suppressTextChangeHandling else { return }
        handleEditorTextChanged(immediate: false)
    }

    private func handleEditorTextChanged(immediate: Bool) {
        lastSaveErrorMessage = nil
        let dirtyNow = (editorTextView.string != savedText)
        if isDirty != dirtyNow {
            isDirty = dirtyNow
            window?.isDocumentEdited = dirtyNow
        }
        updateHeaderState()

        liveRenderTask?.cancel()
        if immediate {
            renderPreviewNow()
        } else {
            liveRenderTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.renderPreviewNow()
            }
        }
    }

    private func renderPreviewNow() {
        let theme = AppState.shared.resolvedTheme
        let notice = isTruncatedLargeFile ? MarkdownDocumentService.largeFileNotice(fileSizeBytes: fileSizeBytes) : nil
        let rendered = MarkdownDocumentService.render(
            editorTextView.string,
            theme: theme,
            baseFontSize: 13.0,
            largeFileNotice: notice
        )
        previewTextView.textStorage?.setAttributedString(rendered.attributedString)
        headings = rendered.headings
        outlineEmptyLabel.isHidden = !headings.isEmpty
        outlineTableView.reloadData()
    }

    public func jumpToHeading(at index: Int) {
        guard index >= 0 && index < headings.count else { return }
        let item = headings[index]

        let previewLen = (previewTextView.string as NSString).length
        if previewLen > 0 {
            let loc = min(item.renderedRange.location, max(0, previewLen - 1))
            let len = min(item.renderedRange.length, max(0, previewLen - loc))
            let safePreviewRange = NSRange(location: loc, length: len)
            previewTextView.scrollRangeToVisible(safePreviewRange)
            if window?.isVisible == true && !previewScroll.isHidden {
                previewTextView.showFindIndicator(for: safePreviewRange)
            }
        }

        let sourceLen = (editorTextView.string as NSString).length
        if sourceLen > 0 {
            let loc = min(item.sourceRange.location, max(0, sourceLen - 1))
            let len = min(item.sourceRange.length, max(0, sourceLen - loc))
            let safeSourceRange = NSRange(location: loc, length: len)
            editorTextView.setSelectedRange(safeSourceRange)
            editorTextView.scrollRangeToVisible(safeSourceRange)
        }
    }

    private func updateHeaderState(announceStatus: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        let name = fileURL.lastPathComponent
        let hasLoadError = (loadErrorMessage != nil)
        window?.title = isDirty ? "\(name) — \(GotooL10n.text("markdown.editor.status.edited", defaultValue: "Edited"))" : name
        titleLabel.stringValue = name
        modeSegmented.isEnabled = !hasLoadError
        saveBtn.isEnabled = !hasLoadError && isDirty && !isReadOnly
        saveBtn.showsIndicatorDot = !hasLoadError && isDirty && !isReadOnly
        saveBtn.indicatorDotTone = .warning

        if let loadErrorMessage {
            statusLabel.setAccessibleStatus(
                loadErrorMessage,
                priority: .high,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel,
                announce: announceStatus
            )
            statusLabel.toolTip = loadErrorMessage
        } else if let lastSaveErrorMessage {
            statusLabel.setAccessibleStatus(
                lastSaveErrorMessage,
                priority: .high,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel,
                announce: announceStatus
            )
            statusLabel.toolTip = lastSaveErrorMessage
        } else if isTruncatedLargeFile {
            let text = GotooL10n.text("markdown.editor.badge.readOnlyLarge", defaultValue: "Read-only (> 5 MB)")
            statusLabel.setAccessibleStatus(
                text,
                priority: .medium,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel,
                announce: announceStatus
            )
            statusLabel.toolTip = text
        } else if isReadOnly {
            let text = GotooL10n.text("markdown.editor.badge.readOnly", defaultValue: "Read-only")
            statusLabel.setAccessibleStatus(
                text,
                priority: .medium,
                channel: .markdownEditor,
                service: announcementService,
                element: window ?? statusLabel,
                announce: announceStatus
            )
            statusLabel.toolTip = text
        } else if isDirty {
            let text = GotooL10n.text("markdown.editor.status.unsaved", defaultValue: "Unsaved changes")
            statusLabel.stringValue = text
            statusLabel.toolTip = text
        } else if statusLabel.stringValue == GotooL10n.text("markdown.editor.status.saved", defaultValue: "Saved") {
            statusLabel.toolTip = statusLabel.stringValue
        } else {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
        }
        statusLabel.textColor = resolvedStatusLabelColor(for: theme)
    }

    private func resolvedStatusLabelColor(for theme: ResolvedTheme) -> NSColor {
        if loadErrorMessage != nil || lastSaveErrorMessage != nil {
            return theme.danger
        }
        if isTruncatedLargeFile {
            return theme.warning
        }
        return theme.inkTertiary
    }

    private func presentSaveErrorAlert(message: String) async {
        if let handler = saveErrorHandlerForTesting {
            handler(message)
            return
        }
        let title = String(
            format: GotooL10n.text(
                "markdown.editor.alert.saveFailedTitle",
                defaultValue: "Unable to save \"%@\"."
            ),
            fileURL.lastPathComponent
        )
        _ = await WindowSheetCoordinator.presentAlert(
            in: window,
            title: title,
            message: message,
            buttons: [GotooL10n.text("markdown.editor.action.ok", defaultValue: "OK")],
            style: .critical
        )
    }

    // MARK: - Alerts

    private func resolveUnsavedChangesDecision() async -> UnsavedChangesDecision {
        if let hook = unsavedChangesDecisionForTesting {
            return hook()
        }
        let title = String(
            format: GotooL10n.text(
                "markdown.editor.alert.unsavedTitle",
                defaultValue: "Do you want to save the changes made to \"%@\"?"
            ),
            fileURL.lastPathComponent
        )
        let message = GotooL10n.text(
            "markdown.editor.alert.unsavedMessage",
            defaultValue: "Your changes will be lost if you don't save them."
        )
        let buttons = [
            GotooL10n.text("markdown.editor.action.save", defaultValue: "Save"),
            GotooL10n.text("markdown.editor.action.discard", defaultValue: "Discard"),
            GotooL10n.text("markdown.editor.action.cancel", defaultValue: "Cancel"),
        ]
        let response = await WindowSheetCoordinator.presentAlert(
            in: window,
            title: title,
            message: message,
            buttons: buttons,
            style: .warning
        )
        switch response {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    private func resolveExternalConflictDecision() async -> ExternalConflictDecision {
        if let hook = externalConflictDecisionForTesting {
            return hook()
        }
        let title = String(
            format: GotooL10n.text(
                "markdown.editor.alert.conflictTitle",
                defaultValue: "\"%@\" was modified on disk."
            ),
            fileURL.lastPathComponent
        )
        let message = GotooL10n.text(
            "markdown.editor.alert.conflictMessage",
            defaultValue: "Another app updated this file after you opened it. Choose whether to overwrite it or reload the latest version from disk."
        )
        let buttons = [
            GotooL10n.text("markdown.editor.action.overwrite", defaultValue: "Overwrite"),
            GotooL10n.text("markdown.editor.action.reload", defaultValue: "Reload from Disk"),
            GotooL10n.text("markdown.editor.action.cancel", defaultValue: "Cancel"),
        ]
        let response = await WindowSheetCoordinator.presentAlert(
            in: window,
            title: title,
            message: message,
            buttons: buttons,
            style: .warning
        )
        switch response {
        case .alertFirstButtonReturn: return .overwrite
        case .alertSecondButtonReturn: return .reloadFromDisk
        default: return .cancel
        }
    }

    // MARK: - Theme & Text Scale

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        mainCard.applyTheme()
        headerDivider.lineColor = theme.hairline
        titleLabel.textColor = theme.inkPrimary
        statusLabel.textColor = resolvedStatusLabelColor(for: theme)

        outlineContainer.backgroundColor = theme.sidebarBackground
        outlineHeaderLabel.textColor = theme.sidebarSectionTitle
        outlineEmptyLabel.textColor = theme.inkTertiary
        outlineScroll.applyThemeToScrollers()

        editorScroll.backgroundColor = theme.inputBackground
        editorScroll.applyThemeToScrollers()
        editorTextView.backgroundColor = theme.inputBackground
        editorTextView.textColor = theme.inkPrimary
        editorTextView.insertionPointColor = theme.accent
        editorTextView.font = DesignTokens.fontMonospace(12.5)

        previewScroll.backgroundColor = theme.surfaceBackground
        previewScroll.applyThemeToScrollers()
        previewTextView.linkTextAttributes = [
            .foregroundColor: theme.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]

        applyLoadErrorTheme()

        outlineToggleBtn.applyTheme()
        saveBtn.applyTheme()
        modeSegmented.needsDisplay = true
        applyTextScale()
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

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(13.5)
        statusLabel.font = DesignTokens.fontMicro(10.5)
        outlineHeaderLabel.font = DesignTokens.fontSection(11.0)
        outlineEmptyLabel.font = DesignTokens.fontSmall(11.5)
        editorTextView.font = DesignTokens.fontMonospace(12.5)
        loadErrorTitleLabel.font = DesignTokens.fontTitle(13.5)
        loadErrorDetailLabel.font = DesignTokens.fontSmall(12.0)

        headerBarHeightConstraint?.constant = DesignTokens.scaledDimension(44)
        outlineToggleBtnHeightConstraint?.constant = DesignTokens.scaledDimension(26)
        modeSegmentedHeightConstraint?.constant = DesignTokens.scaledDimension(28)
        saveBtnHeightConstraint?.constant = DesignTokens.scaledDimension(26)
        outlineHeaderHeightConstraint?.constant = DesignTokens.scaledDimension(18)
        loadErrorRetryBtnHeightConstraint?.constant = DesignTokens.scaledDimension(28)

        outlineTableView.rowHeight = DesignTokens.scaledRowHeight(26)
        if outlineTableView.numberOfRows > 0 {
            outlineTableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outlineTableView.numberOfRows))
        }

        modeSegmented.applyTextScale()
        if loadErrorMessage == nil {
            renderPreviewNow()
        } else {
            outlineTableView.reloadData()
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate (Outline)

    public func numberOfRows(in tableView: NSTableView) -> Int {
        headings.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < headings.count else { return nil }
        let heading = headings[row]
        let cell = Reuse.cell(tableView, MarkdownOutlineRowCell.self)
        cell.configure(heading: heading)
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = outlineTableView.selectedRow
        guard row >= 0 && row < headings.count else { return }
        jumpToHeading(at: row)
    }

    // MARK: - NSSplitViewDelegate

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === outerSplitView {
            return 160
        }
        return 220
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === outerSplitView {
            return min(340, splitView.bounds.width * 0.4)
        }
        return max(220, splitView.bounds.width - 220)
    }
}

@MainActor
private final class MarkdownOutlineRowCell: NSTableCellView {
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        lineBreakMode: .byTruncatingTail
    )
    private var leadingIndent: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        titleLabel.frame = NSRect(
            x: leadingIndent,
            y: 0,
            width: max(40, bounds.width - leadingIndent - 10),
            height: bounds.height
        )
    }

    func configure(heading: MarkdownHeadingItem) {
        let theme = AppState.shared.resolvedTheme
        leadingIndent = 12 + CGFloat(max(0, heading.level - 1)) * 10
        titleLabel.stringValue = heading.title
        titleLabel.toolTip = heading.title
        titleLabel.font = heading.level <= 2 ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.0)
        titleLabel.textColor = heading.level <= 2 ? theme.inkPrimary : theme.inkSecondary
        needsLayout = true
    }
}
