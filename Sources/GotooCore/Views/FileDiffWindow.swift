import AppKit
import Foundation

@MainActor
private final class FileDiffWindow: NSWindow {
    var onPreviousChangeShortcut: (() -> Void)?
    var onNextChangeShortcut: (() -> Void)?
    var onSelectSideBySideShortcut: (() -> Void)?
    var onSelectUnifiedShortcut: (() -> Void)?
    var onToggleIgnoreWhitespaceShortcut: (() -> Void)?
    var onCloseShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags == [.command] {
            switch key {
            case "[":
                onPreviousChangeShortcut?()
                return true
            case "]":
                onNextChangeShortcut?()
                return true
            case "1":
                onSelectSideBySideShortcut?()
                return true
            case "2":
                onSelectUnifiedShortcut?()
                return true
            case "w":
                onCloseShortcut?()
                return true
            default:
                break
            }
        }

        if flags == [.option] {
            switch event.keyCode {
            case 126:  // Up arrow
                onPreviousChangeShortcut?()
                return true
            case 125:  // Down arrow
                onNextChangeShortcut?()
                return true
            default:
                if key == "w" {
                    onToggleIgnoreWhitespaceShortcut?()
                    return true
                }
            }
        }

        if flags.isEmpty, event.keyCode == 53, attachedSheet == nil {  // Escape
            onCloseShortcut?()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}

/// Native AppKit read-only file diff viewer window with Side-by-Side and Unified modes,
/// virtualized NSTableView rendering, hunk navigation, and binary/oversized file comparison summaries.
@MainActor
public final class FileDiffWindowController:
    GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    public enum ViewMode: Int, CaseIterable, Sendable {
        case sideBySide = 0
        case unified = 1
    }

    public typealias ExternalToolLauncher = @MainActor (DiffToolInvocation) -> Result<String, DiffToolError>

    public let leftURL: URL
    public let rightURL: URL
    public let leftDisplayName: String
    public let rightDisplayName: String
    public var onWindowWillClose: (() -> Void)?
    public var onExternalToolLaunched: ((String) -> Void)?
    public var onOpenInHexViewer: ((URL) -> Void)?
    public var announcementService: AccessibilityAnnouncementService

    public private(set) var viewMode: ViewMode = .sideBySide
    public private(set) var ignoreWhitespace: Bool = false
    public private(set) var diffResult: FileDiffService.DiffResult?
    public private(set) var currentHunkIndex: Int = 0
    public private(set) var loadErrorMessage: String?

    private let diffOptions: FileDiffService.Options
    private let externalInvocation: DiffToolInvocation?
    private let externalToolLauncher: ExternalToolLauncher
    private var diffTask: Task<Void, Never>?
    private var binaryExcerptTask: Task<Void, Never>?
    private var binaryExcerptToken: UInt64 = 0
    private var didFireCloseCallback = false
    private var intraLineSpanCache: [Int: (left: [FileDiffService.IntraLineSpan], right: [FileDiffService.IntraLineSpan])] = [:]

    private let mainCard = GotooCardView(frame: .zero)
    private let headerBar = NSView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(13.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let statsLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingTail
    )
    private let modeSegmented = GotooSegmentedPill(frame: .zero)
    private let ignoreWhitespaceBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.action.ignoreWhitespace", defaultValue: "Ignore Space"),
        symbol: "text.alignleft",
        style: .neutral,
        tooltip: GotooL10n.text("fileDiff.tooltip.ignoreWhitespace", defaultValue: "Ignore Whitespace (⌥W)"),
        isToggleable: true
    )
    private let prevHunkBtn = GotooPillButton(
        title: "",
        symbol: "chevron.up",
        style: .neutral,
        compactIconOnly: true,
        tooltip: GotooL10n.text("fileDiff.tooltip.previousChange", defaultValue: "Previous Change (⌘[)")
    )
    private let hunkIndexLabel = NSTextField.gotooOpticallyCenteredLabel(
        "0 / 0",
        font: DesignTokens.fontMonoDigits(11.0),
        lineBreakMode: .byTruncatingTail
    )
    private let nextHunkBtn = GotooPillButton(
        title: "",
        symbol: "chevron.down",
        style: .neutral,
        compactIconOnly: true,
        tooltip: GotooL10n.text("fileDiff.tooltip.nextChange", defaultValue: "Next Change (⌘])")
    )
    private let externalToolBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.action.openExternal", defaultValue: "Open External"),
        symbol: "arrow.up.forward.app",
        style: .neutral,
        tooltip: GotooL10n.text("fileDiff.tooltip.openExternal", defaultValue: "Open in External Diff Tool")
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let externalToolErrorBanner = BackgroundView(frame: .zero)
    private let externalToolErrorIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 14,
        weight: .medium
    )
    private let externalToolErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let externalToolErrorDismissBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.action.dismiss", defaultValue: "Dismiss"),
        symbol: "xmark",
        style: .neutral,
        tooltip: GotooL10n.text("fileDiff.tooltip.dismissError", defaultValue: "Dismiss error banner")
    )

    private let pathHeaderBar = BackgroundView(frame: .zero)
    private let leftPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.0),
        lineBreakMode: .byTruncatingMiddle
    )
    private let pathCenterDivider = HairlineView(frame: .zero)
    private let rightPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.0),
        lineBreakMode: .byTruncatingMiddle
    )
    private let unifiedPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.0),
        lineBreakMode: .byTruncatingMiddle
    )
    private let pathHeaderDivider = HairlineView(frame: .zero)

    private let contentContainer = NSView(frame: .zero)
    private let diffScroll = GotooScrollView(frame: .zero)
    private let diffTableView = GotooAccessibleTableView(frame: .zero)
    private var diffColumn: NSTableColumn?

    private let loadingContainer = BackgroundView(frame: .zero)
    private let loadingIndicator = NSProgressIndicator(frame: .zero)
    private let loadingLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileDiff.status.loading", defaultValue: "Comparing files…"),
        font: DesignTokens.fontSmall(12.0),
        lineBreakMode: .byTruncatingTail
    )

    private let binarySummaryContainer = BackgroundView(frame: .zero)
    private let binarySummaryScroll = GotooScrollView(frame: .zero)
    private let binarySummaryDocView = FlippedView(frame: .zero)
    private let binarySummaryCard = BackgroundView(frame: .zero)
    private let binaryIconView = GotooCenteredSymbolView(symbol: "doc.zipper", pointSize: 24, weight: .medium)
    private let binaryTitleLabel = NSTextField(wrappingLabelWithString: "")
    private let binaryReasonLabel = NSTextField(wrappingLabelWithString: "")
    private let binaryOffsetLabel = NSTextField(wrappingLabelWithString: "")
    private let binaryLeftHeading = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let binaryRightHeading = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let binaryLeftDetail = NSTextField(wrappingLabelWithString: "")
    private let binaryRightDetail = NSTextField(wrappingLabelWithString: "")
    private let binaryCardDivider = HairlineView(frame: .zero)
    private let binaryHexExcerptCard = BackgroundView(frame: .zero)
    private let binaryHexExcerptTitle = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileDiff.binary.hexExcerptTitle", defaultValue: "Hex Excerpt Around First Difference"),
        font: DesignTokens.fontSection(11.5),
        lineBreakMode: .byTruncatingTail
    )
    private let binaryHexLeftHeading = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let binaryHexRightHeading = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let binaryHexLeftField = NSTextField(wrappingLabelWithString: "")
    private let binaryHexRightField = NSTextField(wrappingLabelWithString: "")
    private let binaryOpenLeftHexBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.binary.openLeftHex", defaultValue: "Open Left in Hex"),
        symbol: "number.square",
        style: .neutral,
        tooltip: GotooL10n.text("fileDiff.binary.openLeftHexTooltip", defaultValue: "Inspect left file in Peek Hex mode")
    )
    private let binaryOpenRightHexBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.binary.openRightHex", defaultValue: "Open Right in Hex"),
        symbol: "number.square",
        style: .neutral,
        tooltip: GotooL10n.text("fileDiff.binary.openRightHexTooltip", defaultValue: "Inspect right file in Peek Hex mode")
    )
    private var currentBinaryHexExcerpt: HexInspectionService.BinaryDiffExcerpt?

    private let errorContainer = BackgroundView(frame: .zero)
    private let errorScroll = GotooScrollView(frame: .zero)
    private let errorDocView = FlippedView(frame: .zero)
    private let errorCard = BackgroundView(frame: .zero)
    private let errorIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 24,
        weight: .medium
    )
    private let errorTitleLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text("fileDiff.error.loadTitle", defaultValue: "Unable to Compare Files")
    )
    private let errorDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let errorRetryBtn = GotooPillButton(
        title: GotooL10n.text("fileDiff.action.retry", defaultValue: "Retry"),
        symbol: "arrow.clockwise",
        style: .accent,
        tooltip: GotooL10n.text("fileDiff.tooltip.retry", defaultValue: "Retry comparing files")
    )

    private var headerBarHeightConstraint: NSLayoutConstraint?
    private var pathHeaderHeightConstraint: NSLayoutConstraint?
    private var modeSegmentedHeightConstraint: NSLayoutConstraint?
    private var ignoreWhitespaceHeightConstraint: NSLayoutConstraint?
    private var prevHunkHeightConstraint: NSLayoutConstraint?
    private var nextHunkHeightConstraint: NSLayoutConstraint?
    private var externalToolHeightConstraint: NSLayoutConstraint?
    private var errorRetryHeightConstraint: NSLayoutConstraint?
    private var externalToolErrorDismissHeightConstraint: NSLayoutConstraint?
    private var hunkIndexWidthConstraint: NSLayoutConstraint?
    private var pathHeaderTopToHeaderDividerConstraint: NSLayoutConstraint?
    private var pathHeaderTopToBannerConstraint: NSLayoutConstraint?

    public var isTextDiffVisibleForTesting: Bool { !diffScroll.isHidden }
    public var isBinarySummaryVisibleForTesting: Bool { !binarySummaryContainer.isHidden }
    public var isExternalToolButtonVisibleForTesting: Bool { !externalToolBtn.isHidden }
    public var isExternalToolErrorBannerVisibleForTesting: Bool { !externalToolErrorBanner.isHidden }
    public var externalToolErrorTextForTesting: String { externalToolErrorLabel.stringValue }
    public var binaryHexExcerptForTesting: HexInspectionService.BinaryDiffExcerpt? { currentBinaryHexExcerpt }
    public var isBinaryHexExcerptVisibleForTesting: Bool { !binaryHexExcerptCard.isHidden }
    public var binaryHexLeftAttributedStringForTesting: NSAttributedString { binaryHexLeftField.attributedStringValue }
    public var binaryHexRightAttributedStringForTesting: NSAttributedString { binaryHexRightField.attributedStringValue }
    public var tableRowCountForTesting: Int { diffTableView.numberOfRows }
    public var statsTextForTesting: String { statsLabel.stringValue }
    public var hunkIndexTextForTesting: String { hunkIndexLabel.stringValue }
    public var hunkIndexAccessibilityLabelForTesting: String? { hunkIndexLabel.accessibilityLabel() }
    public var binaryOffsetTextForTesting: String { binaryOffsetLabel.stringValue }

    internal var diffTableViewForTesting: GotooAccessibleTableView { diffTableView }
    internal var diffScrollForTesting: GotooScrollView { diffScroll }
    internal var ignoreWhitespaceButtonForTesting: GotooPillButton { ignoreWhitespaceBtn }
    internal var prevHunkButtonForTesting: GotooPillButton { prevHunkBtn }
    internal var nextHunkButtonForTesting: GotooPillButton { nextHunkBtn }
    internal var errorRetryButtonForTesting: GotooPillButton { errorRetryBtn }
    internal var modeSegmentedForTesting: GotooSegmentedPill { modeSegmented }
    internal var binarySummaryContainerForTesting: NSView { binarySummaryContainer }
    internal var errorContainerForTesting: NSView { errorContainer }
    internal var externalToolErrorDismissButtonForTesting: GotooPillButton { externalToolErrorDismissBtn }
    internal var intraLineSpanCacheCountForTesting: Int { intraLineSpanCache.count }

    internal func waitForDiffLoadForTesting() async {
        await diffTask?.value
        await binaryExcerptTask?.value
    }

    public init(
        leftURL: URL,
        rightURL: URL,
        leftDisplayName: String? = nil,
        rightDisplayName: String? = nil,
        initialMode: ViewMode = .sideBySide,
        options: FileDiffService.Options = FileDiffService.Options(),
        externalInvocation: DiffToolInvocation? = nil,
        externalToolLauncher: @escaping ExternalToolLauncher = { DiffToolService.launchExternal($0) },
        announcementService: AccessibilityAnnouncementService = .shared,
        autoLoad: Bool = true
    ) {
        self.leftURL = leftURL.standardizedFileURL
        self.rightURL = rightURL.standardizedFileURL
        self.leftDisplayName = leftDisplayName ?? leftURL.lastPathComponent
        self.rightDisplayName = rightDisplayName ?? rightURL.lastPathComponent
        self.viewMode = initialMode
        self.ignoreWhitespace = options.ignoreWhitespace
        self.diffOptions = options
        self.externalInvocation = externalInvocation
        self.externalToolLauncher = externalToolLauncher
        self.announcementService = announcementService

        let window = FileDiffWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(
            format: GotooL10n.text("fileDiff.window.title", defaultValue: "Compare: %@ ↔ %@"),
            self.leftDisplayName,
            self.rightDisplayName
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 460)
        super.init(window: window)

        window.delegate = self
        window.onPreviousChangeShortcut = { [weak self] in
            self?.jumpToPreviousHunk()
        }
        window.onNextChangeShortcut = { [weak self] in
            self?.jumpToNextHunk()
        }
        window.onSelectSideBySideShortcut = { [weak self] in
            self?.setViewMode(.sideBySide)
        }
        window.onSelectUnifiedShortcut = { [weak self] in
            self?.setViewMode(.unified)
        }
        window.onToggleIgnoreWhitespaceShortcut = { [weak self] in
            self?.toggleIgnoreWhitespace()
        }
        window.onCloseShortcut = { [weak self] in
            self?.window?.performClose(nil)
        }

        buildUI()
        registerForThemeUpdates()
        applyTheme()
        updatePathHeaderVisibility()
        rebuildKeyViewLoop()

        if autoLoad {
            reloadDiff()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func close() {
        diffTask?.cancel()
        diffTask = nil
        cancelBinaryExcerptTask()
        announcementService.cancelPending(for: .fileDiff)
        fireCloseCallbackIfNeeded()
        super.close()
    }

    public func windowWillClose(_ notification: Notification) {
        diffTask?.cancel()
        diffTask = nil
        cancelBinaryExcerptTask()
        announcementService.cancelPending(for: .fileDiff)
        fireCloseCallbackIfNeeded()
    }

    public func windowDidResize(_ notification: Notification) {
        updateDiffColumnWidth()
    }

    public override func keyViewLoopRoots() -> [NSView] {
        [headerBar, externalToolErrorBanner, contentContainer]
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        if !errorContainer.isHidden, errorRetryBtn.isEnabled {
            return errorRetryBtn
        }
        if !diffScroll.isHidden, diffTableView.isEnabled {
            return diffTableView
        }
        if !externalToolErrorBanner.isHidden, externalToolErrorDismissBtn.isEnabled {
            return externalToolErrorDismissBtn
        }
        if modeSegmented.isEnabled {
            return modeSegmented
        }
        if !externalToolBtn.isHidden, externalToolBtn.isEnabled {
            return externalToolBtn
        }
        return nil
    }

    private func fireCloseCallbackIfNeeded() {
        guard !didFireCloseCallback else { return }
        didFireCloseCallback = true
        onWindowWillClose?()
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        mainCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(mainCard)

        let card = mainCard.contentContainer
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        externalToolErrorBanner.translatesAutoresizingMaskIntoConstraints = false
        pathHeaderBar.translatesAutoresizingMaskIntoConstraints = false
        pathHeaderDivider.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(headerBar)
        card.addSubview(headerDivider)
        card.addSubview(externalToolErrorBanner)
        card.addSubview(pathHeaderBar)
        card.addSubview(pathHeaderDivider)
        card.addSubview(contentContainer)

        titleLabel.stringValue = "\(leftDisplayName) ↔ \(rightDisplayName)"
        titleLabel.toolTip = "\(leftURL.path)\n\(rightURL.path)"
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        modeSegmented.configure(items: [
            GotooSegmentedPill.Item(
                title: GotooL10n.text("fileDiff.mode.sideBySide", defaultValue: "Side-by-Side"),
                symbol: "rectangle.split.2x1",
                tooltip: GotooL10n.text("fileDiff.tooltip.sideBySide", defaultValue: "Side-by-Side (⌘1)")
            ),
            GotooSegmentedPill.Item(
                title: GotooL10n.text("fileDiff.mode.unified", defaultValue: "Unified"),
                symbol: "list.bullet.rectangle",
                tooltip: GotooL10n.text("fileDiff.tooltip.unified", defaultValue: "Unified (⌘2)")
            ),
        ])
        modeSegmented.selectedIndex = viewMode.rawValue
        modeSegmented.onSelect = { [weak self] idx in
            guard let self, let mode = ViewMode(rawValue: idx) else { return }
            self.setViewMode(mode)
        }
        modeSegmented.translatesAutoresizingMaskIntoConstraints = false
        modeSegmented.setAccessibilityLabel(
            GotooL10n.text("fileDiff.a11y.viewMode", defaultValue: "Diff View Mode")
        )

        ignoreWhitespaceBtn.isToggledOn = ignoreWhitespace
        ignoreWhitespaceBtn.horizontalPadding = 8
        ignoreWhitespaceBtn.verticalPadding = 4
        ignoreWhitespaceBtn.target = self
        ignoreWhitespaceBtn.action = #selector(actToggleIgnoreWhitespace)
        ignoreWhitespaceBtn.translatesAutoresizingMaskIntoConstraints = false
        ignoreWhitespaceBtn.setAccessibilityLabel(ignoreWhitespaceBtn.title)
        ignoreWhitespaceBtn.setAccessibilityHelp(
            GotooL10n.text("fileDiff.tooltip.ignoreWhitespace", defaultValue: "Ignore Whitespace (⌥W)")
        )

        prevHunkBtn.horizontalPadding = 6
        prevHunkBtn.verticalPadding = 4
        prevHunkBtn.target = self
        prevHunkBtn.action = #selector(actPreviousHunk)
        prevHunkBtn.translatesAutoresizingMaskIntoConstraints = false
        prevHunkBtn.setAccessibilityLabel(
            GotooL10n.text("fileDiff.tooltip.previousChange", defaultValue: "Previous Change (⌘[)")
        )

        hunkIndexLabel.alignment = .center
        hunkIndexLabel.translatesAutoresizingMaskIntoConstraints = false
        hunkIndexLabel.setAccessibilityLabel(
            GotooAccessibilityHelpers.diffHunkPositionLabel(currentIndex: 0, totalCount: 0)
        )

        nextHunkBtn.horizontalPadding = 6
        nextHunkBtn.verticalPadding = 4
        nextHunkBtn.target = self
        nextHunkBtn.action = #selector(actNextHunk)
        nextHunkBtn.translatesAutoresizingMaskIntoConstraints = false
        nextHunkBtn.setAccessibilityLabel(
            GotooL10n.text("fileDiff.tooltip.nextChange", defaultValue: "Next Change (⌘])")
        )

        if let invocation = externalInvocation {
            externalToolBtn.title = String(
                format: GotooL10n.text("fileDiff.action.openInTool", defaultValue: "Open in %@"),
                invocation.toolName
            )
            externalToolBtn.toolTip = externalToolBtn.title
            externalToolBtn.isHidden = false
        } else {
            externalToolBtn.isHidden = true
        }
        externalToolBtn.horizontalPadding = 8
        externalToolBtn.verticalPadding = 4
        externalToolBtn.target = self
        externalToolBtn.action = #selector(actOpenInExternalTool)
        externalToolBtn.translatesAutoresizingMaskIntoConstraints = false

        let rightControls = NSStackView(views: [
            ignoreWhitespaceBtn,
            prevHunkBtn,
            hunkIndexLabel,
            nextHunkBtn,
            externalToolBtn,
        ])
        rightControls.orientation = .horizontal
        rightControls.alignment = .centerY
        rightControls.spacing = 6
        rightControls.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(statsLabel)
        headerBar.addSubview(modeSegmented)
        headerBar.addSubview(rightControls)

        // Dismissible inline external tool launch error banner (WCAG 2.2 SC 3.3.1)
        externalToolErrorBanner.isHidden = true
        externalToolErrorBanner.cornerRadius = DesignTokens.radiusControl
        externalToolErrorBanner.borderWidth = DesignTokens.strokeRegular
        externalToolErrorIcon.translatesAutoresizingMaskIntoConstraints = false
        externalToolErrorIcon.setAccessibilityElement(false)
        externalToolErrorLabel.font = DesignTokens.fontSmall(11.5)
        externalToolErrorLabel.isSelectable = true
        externalToolErrorLabel.maximumNumberOfLines = 0
        externalToolErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        externalToolErrorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        externalToolErrorDismissBtn.horizontalPadding = 8
        externalToolErrorDismissBtn.verticalPadding = 3
        externalToolErrorDismissBtn.target = self
        externalToolErrorDismissBtn.action = #selector(actDismissExternalToolError)
        externalToolErrorDismissBtn.translatesAutoresizingMaskIntoConstraints = false
        externalToolErrorDismissBtn.setAccessibilityLabel(externalToolErrorDismissBtn.title)
        externalToolErrorBanner.addSubview(externalToolErrorIcon)
        externalToolErrorBanner.addSubview(externalToolErrorLabel)
        externalToolErrorBanner.addSubview(externalToolErrorDismissBtn)

        // Path header bar
        pathHeaderBar.cornerRadius = DesignTokens.radiusNone
        pathHeaderBar.borderWidth = 0
        leftPathLabel.stringValue = leftURL.path
        leftPathLabel.toolTip = leftURL.path
        leftPathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathCenterDivider.translatesAutoresizingMaskIntoConstraints = false
        rightPathLabel.stringValue = rightURL.path
        rightPathLabel.toolTip = rightURL.path
        rightPathLabel.translatesAutoresizingMaskIntoConstraints = false
        unifiedPathLabel.stringValue = "\(leftDisplayName)  →  \(rightDisplayName)"
        unifiedPathLabel.toolTip = "\(leftURL.path) → \(rightURL.path)"
        unifiedPathLabel.translatesAutoresizingMaskIntoConstraints = false

        pathHeaderBar.addSubview(leftPathLabel)
        pathHeaderBar.addSubview(pathCenterDivider)
        pathHeaderBar.addSubview(rightPathLabel)
        pathHeaderBar.addSubview(unifiedPathLabel)

        // Virtualized diff table
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diffRow"))
        column.resizingMask = .userResizingMask
        diffColumn = column
        diffTableView.addTableColumn(column)
        diffTableView.columnAutoresizingStyle = .noColumnAutoresizing
        diffTableView.headerView = nil
        diffTableView.rowHeight = DesignTokens.scaledRowHeight(20)
        diffTableView.intercellSpacing = NSSize(width: 0, height: 0)
        diffTableView.backgroundColor = .clear
        diffTableView.selectionHighlightStyle = .none
        diffTableView.usesAlternatingRowBackgroundColors = false
        diffTableView.dataSource = self
        diffTableView.delegate = self
        GotooAccessibilityHelpers.labelTable(
            diffTableView,
            label: GotooL10n.text("fileDiff.a11y.tableLabel", defaultValue: "File Differences"),
            help: GotooL10n.text(
                "fileDiff.a11y.tableHelp",
                defaultValue: "Use Command-Right-Bracket and Command-Left-Bracket to jump between changes"
            )
        )

        diffScroll.documentView = diffTableView
        diffScroll.hasVerticalScroller = true
        diffScroll.hasHorizontalScroller = true
        diffScroll.autohidesScrollers = true
        diffScroll.drawsBackground = true
        diffScroll.borderType = .noBorder
        diffScroll.translatesAutoresizingMaskIntoConstraints = false

        // Loading container
        loadingContainer.isHidden = true
        loadingContainer.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.style = .spinning
        loadingIndicator.controlSize = .regular
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false

        let loadingStack = NSStackView(views: [loadingIndicator, loadingLabel])
        loadingStack.orientation = .vertical
        loadingStack.alignment = .centerX
        loadingStack.spacing = 10
        loadingStack.translatesAutoresizingMaskIntoConstraints = false
        loadingContainer.addSubview(loadingStack)

        // Binary / large-file summary card
        binarySummaryContainer.isHidden = true
        binarySummaryContainer.translatesAutoresizingMaskIntoConstraints = false
        binarySummaryCard.cornerRadius = DesignTokens.radiusCard
        binarySummaryCard.borderWidth = DesignTokens.strokeHairline
        binarySummaryCard.translatesAutoresizingMaskIntoConstraints = false

        binaryIconView.translatesAutoresizingMaskIntoConstraints = false
        binaryTitleLabel.font = DesignTokens.fontTitle(14.0)
        binaryTitleLabel.alignment = .center
        binaryTitleLabel.maximumNumberOfLines = 0
        binaryReasonLabel.font = DesignTokens.fontSmall(12.0)
        binaryReasonLabel.alignment = .center
        binaryReasonLabel.maximumNumberOfLines = 0
        binaryOffsetLabel.font = DesignTokens.fontMonoDigits(12.0)
        binaryOffsetLabel.alignment = .center
        binaryOffsetLabel.isSelectable = true
        binaryOffsetLabel.maximumNumberOfLines = 0

        binaryLeftDetail.font = DesignTokens.fontMonospace(11.0)
        binaryLeftDetail.isSelectable = true
        binaryLeftDetail.maximumNumberOfLines = 0
        binaryRightDetail.font = DesignTokens.fontMonospace(11.0)
        binaryRightDetail.isSelectable = true
        binaryRightDetail.maximumNumberOfLines = 0

        let leftColStack = NSStackView(views: [binaryLeftHeading, binaryLeftDetail])
        leftColStack.orientation = .vertical
        leftColStack.alignment = .leading
        leftColStack.spacing = 6

        let rightColStack = NSStackView(views: [binaryRightHeading, binaryRightDetail])
        rightColStack.orientation = .vertical
        rightColStack.alignment = .leading
        rightColStack.spacing = 6

        let columnsStack = NSStackView(views: [leftColStack, rightColStack])
        columnsStack.orientation = .horizontal
        columnsStack.alignment = .top
        columnsStack.distribution = .fillEqually
        columnsStack.spacing = 20

        binaryHexExcerptCard.cornerRadius = DesignTokens.radiusPanel
        binaryHexExcerptCard.borderWidth = DesignTokens.strokeHairline
        binaryHexExcerptCard.isHidden = true
        binaryHexExcerptCard.translatesAutoresizingMaskIntoConstraints = false

        binaryHexLeftField.font = DesignTokens.fontMonospace(10.5)
        binaryHexLeftField.isSelectable = true
        binaryHexLeftField.maximumNumberOfLines = 0
        binaryHexRightField.font = DesignTokens.fontMonospace(10.5)
        binaryHexRightField.isSelectable = true
        binaryHexRightField.maximumNumberOfLines = 0

        let hexLeftStack = NSStackView(views: [binaryHexLeftHeading, binaryHexLeftField])
        hexLeftStack.orientation = .vertical
        hexLeftStack.alignment = .leading
        hexLeftStack.spacing = 4

        let hexRightStack = NSStackView(views: [binaryHexRightHeading, binaryHexRightField])
        hexRightStack.orientation = .vertical
        hexRightStack.alignment = .leading
        hexRightStack.spacing = 4

        let hexExcerptStack = NSStackView(views: [binaryHexExcerptTitle, hexLeftStack, hexRightStack])
        hexExcerptStack.orientation = .vertical
        hexExcerptStack.alignment = .leading
        hexExcerptStack.spacing = 8
        hexExcerptStack.translatesAutoresizingMaskIntoConstraints = false
        binaryHexExcerptCard.addSubview(hexExcerptStack)

        for (btn, sel) in [
            (binaryOpenLeftHexBtn, #selector(actOpenLeftInHex)),
            (binaryOpenRightHexBtn, #selector(actOpenRightInHex)),
        ] {
            btn.font = DesignTokens.fontSmall(11.5)
            btn.horizontalPadding = 10
            btn.verticalPadding = 4
            btn.symbolPointSize = 11.5
            btn.target = self
            btn.action = sel
            btn.translatesAutoresizingMaskIntoConstraints = false
        }

        let hexActionsStack = NSStackView(views: [binaryOpenLeftHexBtn, binaryOpenRightHexBtn])
        hexActionsStack.orientation = .horizontal
        hexActionsStack.alignment = .centerY
        hexActionsStack.spacing = 10

        let binaryStack = NSStackView(views: [
            binaryIconView,
            binaryTitleLabel,
            binaryReasonLabel,
            binaryOffsetLabel,
            binaryCardDivider,
            columnsStack,
            binaryHexExcerptCard,
            hexActionsStack,
        ])
        binaryStack.orientation = .vertical
        binaryStack.alignment = .centerX
        binaryStack.spacing = 8
        binaryStack.setCustomSpacing(14, after: binaryOffsetLabel)
        binaryStack.setCustomSpacing(14, after: binaryCardDivider)
        binaryStack.setCustomSpacing(12, after: columnsStack)
        binaryStack.setCustomSpacing(12, after: binaryHexExcerptCard)
        binaryStack.translatesAutoresizingMaskIntoConstraints = false
        binarySummaryCard.addSubview(binaryStack)

        binarySummaryDocView.translatesAutoresizingMaskIntoConstraints = false
        binarySummaryDocView.addSubview(binarySummaryCard)
        binarySummaryScroll.documentView = binarySummaryDocView
        binarySummaryScroll.hasVerticalScroller = true
        binarySummaryScroll.hasHorizontalScroller = false
        binarySummaryScroll.autohidesScrollers = true
        binarySummaryScroll.drawsBackground = true
        binarySummaryScroll.borderType = .noBorder
        binarySummaryScroll.translatesAutoresizingMaskIntoConstraints = false
        binarySummaryContainer.addSubview(binarySummaryScroll)

        // Error container
        errorContainer.isHidden = true
        errorContainer.translatesAutoresizingMaskIntoConstraints = false
        errorCard.cornerRadius = DesignTokens.radiusCard
        errorCard.borderWidth = DesignTokens.strokeRegular
        errorCard.translatesAutoresizingMaskIntoConstraints = false

        errorIconView.translatesAutoresizingMaskIntoConstraints = false
        errorTitleLabel.font = DesignTokens.fontTitle(13.5)
        errorTitleLabel.alignment = .center
        errorTitleLabel.maximumNumberOfLines = 0
        errorDetailLabel.font = DesignTokens.fontSmall(12.0)
        errorDetailLabel.alignment = .center
        errorDetailLabel.isSelectable = true
        errorDetailLabel.maximumNumberOfLines = 0

        errorRetryBtn.horizontalPadding = 12
        errorRetryBtn.verticalPadding = 5
        errorRetryBtn.target = self
        errorRetryBtn.action = #selector(actRetry)
        errorRetryBtn.translatesAutoresizingMaskIntoConstraints = false

        let errorStack = NSStackView(views: [errorIconView, errorTitleLabel, errorDetailLabel, errorRetryBtn])
        errorStack.orientation = .vertical
        errorStack.alignment = .centerX
        errorStack.spacing = 8
        errorStack.setCustomSpacing(14, after: errorDetailLabel)
        errorStack.translatesAutoresizingMaskIntoConstraints = false
        errorCard.addSubview(errorStack)

        errorDocView.translatesAutoresizingMaskIntoConstraints = false
        errorDocView.addSubview(errorCard)
        errorScroll.documentView = errorDocView
        errorScroll.hasVerticalScroller = true
        errorScroll.hasHorizontalScroller = false
        errorScroll.autohidesScrollers = true
        errorScroll.drawsBackground = true
        errorScroll.borderType = .noBorder
        errorScroll.translatesAutoresizingMaskIntoConstraints = false
        errorContainer.addSubview(errorScroll)

        contentContainer.addSubview(diffScroll)
        contentContainer.addSubview(loadingContainer)
        contentContainer.addSubview(binarySummaryContainer)
        contentContainer.addSubview(errorContainer)

        let headerH = headerBar.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(44))
        headerBarHeightConstraint = headerH
        let pathH = pathHeaderBar.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.textHeight(26))
        pathHeaderHeightConstraint = pathH
        let modeH = modeSegmented.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(28))
        modeSegmentedHeightConstraint = modeH
        let ignoreH = ignoreWhitespaceBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(26))
        ignoreWhitespaceHeightConstraint = ignoreH
        let prevH = prevHunkBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(26))
        prevHunkHeightConstraint = prevH
        let nextH = nextHunkBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(26))
        nextHunkHeightConstraint = nextH
        let extH = externalToolBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(26))
        externalToolHeightConstraint = extH
        let retryH = errorRetryBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(28))
        errorRetryHeightConstraint = retryH
        let dismissH = externalToolErrorDismissBtn.heightAnchor.constraint(equalToConstant: GotooScaledSheetLayout.controlHeight(24))
        externalToolErrorDismissHeightConstraint = dismissH
        let hunkW = hunkIndexLabel.widthAnchor.constraint(
            greaterThanOrEqualToConstant: GotooScaledSheetLayout.labelWidth(for: [hunkIndexLabel], minimum: 42)
        )
        hunkIndexWidthConstraint = hunkW

        let modeCenterX = modeSegmented.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor)
        modeCenterX.priority = .defaultLow

        let pathTopToHeader = pathHeaderBar.topAnchor.constraint(equalTo: headerDivider.bottomAnchor)
        pathHeaderTopToHeaderDividerConstraint = pathTopToHeader
        let pathTopToBanner = pathHeaderBar.topAnchor.constraint(equalTo: externalToolErrorBanner.bottomAnchor, constant: 6)
        pathHeaderTopToBannerConstraint = pathTopToBanner

        let binaryMinWidth = binarySummaryCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 520)
        binaryMinWidth.priority = .defaultHigh
        let binaryCenterY = binarySummaryCard.centerYAnchor.constraint(equalTo: binarySummaryDocView.centerYAnchor)
        binaryCenterY.priority = .defaultLow
        let errorCenterY = errorCard.centerYAnchor.constraint(equalTo: errorDocView.centerYAnchor, constant: -8)
        errorCenterY.priority = .defaultLow

        NSLayoutConstraint.activate([
            mainCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            mainCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            mainCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            mainCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            headerBar.topAnchor.constraint(equalTo: card.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerH,

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: modeSegmented.leadingAnchor, constant: -12),

            statsLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            statsLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: modeSegmented.leadingAnchor, constant: -10),

            modeCenterX,
            modeSegmented.leadingAnchor.constraint(greaterThanOrEqualTo: headerBar.leadingAnchor, constant: 12),
            modeSegmented.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            modeH,

            rightControls.leadingAnchor.constraint(greaterThanOrEqualTo: modeSegmented.trailingAnchor, constant: 10),
            rightControls.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -12),
            rightControls.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            ignoreH,
            prevH,
            nextH,
            extH,
            hunkW,

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            externalToolErrorBanner.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: 6),
            externalToolErrorBanner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            externalToolErrorBanner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            externalToolErrorIcon.leadingAnchor.constraint(equalTo: externalToolErrorBanner.leadingAnchor, constant: 10),
            externalToolErrorIcon.centerYAnchor.constraint(equalTo: externalToolErrorBanner.centerYAnchor),
            externalToolErrorIcon.widthAnchor.constraint(equalToConstant: 18),
            externalToolErrorIcon.heightAnchor.constraint(equalToConstant: 18),

            externalToolErrorLabel.leadingAnchor.constraint(equalTo: externalToolErrorIcon.trailingAnchor, constant: 8),
            externalToolErrorLabel.topAnchor.constraint(equalTo: externalToolErrorBanner.topAnchor, constant: 8),
            externalToolErrorLabel.bottomAnchor.constraint(equalTo: externalToolErrorBanner.bottomAnchor, constant: -8),
            externalToolErrorLabel.trailingAnchor.constraint(lessThanOrEqualTo: externalToolErrorDismissBtn.leadingAnchor, constant: -10),

            externalToolErrorDismissBtn.trailingAnchor.constraint(equalTo: externalToolErrorBanner.trailingAnchor, constant: -10),
            externalToolErrorDismissBtn.centerYAnchor.constraint(equalTo: externalToolErrorBanner.centerYAnchor),
            dismissH,

            pathTopToHeader,
            pathHeaderBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pathHeaderBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            pathH,

            pathCenterDivider.centerXAnchor.constraint(equalTo: pathHeaderBar.centerXAnchor),
            pathCenterDivider.topAnchor.constraint(equalTo: pathHeaderBar.topAnchor),
            pathCenterDivider.bottomAnchor.constraint(equalTo: pathHeaderBar.bottomAnchor),
            pathCenterDivider.widthAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            leftPathLabel.leadingAnchor.constraint(equalTo: pathHeaderBar.leadingAnchor, constant: 12),
            leftPathLabel.trailingAnchor.constraint(equalTo: pathCenterDivider.leadingAnchor, constant: -10),
            leftPathLabel.topAnchor.constraint(equalTo: pathHeaderBar.topAnchor),
            leftPathLabel.bottomAnchor.constraint(equalTo: pathHeaderBar.bottomAnchor),

            rightPathLabel.leadingAnchor.constraint(equalTo: pathCenterDivider.trailingAnchor, constant: 10),
            rightPathLabel.trailingAnchor.constraint(equalTo: pathHeaderBar.trailingAnchor, constant: -12),
            rightPathLabel.topAnchor.constraint(equalTo: pathHeaderBar.topAnchor),
            rightPathLabel.bottomAnchor.constraint(equalTo: pathHeaderBar.bottomAnchor),

            unifiedPathLabel.leadingAnchor.constraint(equalTo: pathHeaderBar.leadingAnchor, constant: 12),
            unifiedPathLabel.trailingAnchor.constraint(equalTo: pathHeaderBar.trailingAnchor, constant: -12),
            unifiedPathLabel.topAnchor.constraint(equalTo: pathHeaderBar.topAnchor),
            unifiedPathLabel.bottomAnchor.constraint(equalTo: pathHeaderBar.bottomAnchor),

            pathHeaderDivider.topAnchor.constraint(equalTo: pathHeaderBar.bottomAnchor),
            pathHeaderDivider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pathHeaderDivider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            pathHeaderDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            contentContainer.topAnchor.constraint(equalTo: pathHeaderDivider.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            diffScroll.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            diffScroll.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            diffScroll.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            diffScroll.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            loadingContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            loadingContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            loadingContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            loadingContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            loadingStack.centerXAnchor.constraint(equalTo: loadingContainer.centerXAnchor),
            loadingStack.centerYAnchor.constraint(equalTo: loadingContainer.centerYAnchor),

            binarySummaryContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            binarySummaryContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            binarySummaryContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            binarySummaryContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            binarySummaryScroll.topAnchor.constraint(equalTo: binarySummaryContainer.topAnchor),
            binarySummaryScroll.leadingAnchor.constraint(equalTo: binarySummaryContainer.leadingAnchor),
            binarySummaryScroll.trailingAnchor.constraint(equalTo: binarySummaryContainer.trailingAnchor),
            binarySummaryScroll.bottomAnchor.constraint(equalTo: binarySummaryContainer.bottomAnchor),

            binarySummaryDocView.topAnchor.constraint(equalTo: binarySummaryScroll.contentView.topAnchor),
            binarySummaryDocView.leadingAnchor.constraint(equalTo: binarySummaryScroll.contentView.leadingAnchor),
            binarySummaryDocView.trailingAnchor.constraint(equalTo: binarySummaryScroll.contentView.trailingAnchor),
            binarySummaryDocView.heightAnchor.constraint(greaterThanOrEqualTo: binarySummaryScroll.contentView.heightAnchor),

            binarySummaryCard.centerXAnchor.constraint(equalTo: binarySummaryDocView.centerXAnchor),
            binaryCenterY,
            binarySummaryCard.topAnchor.constraint(greaterThanOrEqualTo: binarySummaryDocView.topAnchor, constant: 20),
            binarySummaryCard.bottomAnchor.constraint(lessThanOrEqualTo: binarySummaryDocView.bottomAnchor, constant: -20),
            binarySummaryCard.leadingAnchor.constraint(greaterThanOrEqualTo: binarySummaryDocView.leadingAnchor, constant: 24),
            binarySummaryCard.trailingAnchor.constraint(lessThanOrEqualTo: binarySummaryDocView.trailingAnchor, constant: -24),
            binarySummaryCard.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            binaryMinWidth,

            binaryIconView.widthAnchor.constraint(equalToConstant: 32),
            binaryIconView.heightAnchor.constraint(equalToConstant: 32),
            binaryCardDivider.widthAnchor.constraint(equalTo: binaryStack.widthAnchor),
            binaryCardDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),
            columnsStack.widthAnchor.constraint(equalTo: binaryStack.widthAnchor),
            binaryHexExcerptCard.widthAnchor.constraint(equalTo: binaryStack.widthAnchor),
            hexExcerptStack.topAnchor.constraint(equalTo: binaryHexExcerptCard.topAnchor, constant: 12),
            hexExcerptStack.leadingAnchor.constraint(equalTo: binaryHexExcerptCard.leadingAnchor, constant: 12),
            hexExcerptStack.trailingAnchor.constraint(equalTo: binaryHexExcerptCard.trailingAnchor, constant: -12),
            hexExcerptStack.bottomAnchor.constraint(equalTo: binaryHexExcerptCard.bottomAnchor, constant: -12),
            binaryOpenLeftHexBtn.heightAnchor.constraint(equalToConstant: 26),
            binaryOpenRightHexBtn.heightAnchor.constraint(equalToConstant: 26),

            binaryStack.topAnchor.constraint(equalTo: binarySummaryCard.topAnchor, constant: 22),
            binaryStack.leadingAnchor.constraint(equalTo: binarySummaryCard.leadingAnchor, constant: 22),
            binaryStack.trailingAnchor.constraint(equalTo: binarySummaryCard.trailingAnchor, constant: -22),
            binaryStack.bottomAnchor.constraint(equalTo: binarySummaryCard.bottomAnchor, constant: -22),

            errorContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            errorContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            errorContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            errorContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            errorScroll.topAnchor.constraint(equalTo: errorContainer.topAnchor),
            errorScroll.leadingAnchor.constraint(equalTo: errorContainer.leadingAnchor),
            errorScroll.trailingAnchor.constraint(equalTo: errorContainer.trailingAnchor),
            errorScroll.bottomAnchor.constraint(equalTo: errorContainer.bottomAnchor),

            errorDocView.topAnchor.constraint(equalTo: errorScroll.contentView.topAnchor),
            errorDocView.leadingAnchor.constraint(equalTo: errorScroll.contentView.leadingAnchor),
            errorDocView.trailingAnchor.constraint(equalTo: errorScroll.contentView.trailingAnchor),
            errorDocView.heightAnchor.constraint(greaterThanOrEqualTo: errorScroll.contentView.heightAnchor),

            errorCard.centerXAnchor.constraint(equalTo: errorDocView.centerXAnchor),
            errorCenterY,
            errorCard.topAnchor.constraint(greaterThanOrEqualTo: errorDocView.topAnchor, constant: 20),
            errorCard.bottomAnchor.constraint(lessThanOrEqualTo: errorDocView.bottomAnchor, constant: -20),
            errorCard.leadingAnchor.constraint(greaterThanOrEqualTo: errorDocView.leadingAnchor, constant: 24),
            errorCard.trailingAnchor.constraint(lessThanOrEqualTo: errorDocView.trailingAnchor, constant: -24),
            errorCard.widthAnchor.constraint(lessThanOrEqualToConstant: 440),

            errorIconView.widthAnchor.constraint(equalToConstant: 32),
            errorIconView.heightAnchor.constraint(equalToConstant: 32),
            retryH,

            errorStack.topAnchor.constraint(equalTo: errorCard.topAnchor, constant: 20),
            errorStack.leadingAnchor.constraint(equalTo: errorCard.leadingAnchor, constant: 20),
            errorStack.trailingAnchor.constraint(equalTo: errorCard.trailingAnchor, constant: -20),
            errorStack.bottomAnchor.constraint(equalTo: errorCard.bottomAnchor, constant: -20),
        ])
    }

    // MARK: - Loading & State

    public func reloadDiff() {
        diffTask?.cancel()
        cancelBinaryExcerptTask()
        intraLineSpanCache.removeAll()
        loadErrorMessage = nil
        showLoadingState()

        var opts = diffOptions
        opts.ignoreWhitespace = ignoreWhitespace
        opts.includeIntraLineHighlights = false
        let left = leftURL
        let right = rightURL

        diffTask = Task { @MainActor [weak self] in
            do {
                let result = try await FileDiffService.computeDiff(leftURL: left, rightURL: right, options: opts)
                guard let self, !Task.isCancelled else { return }
                self.applyDiffResult(result, announce: true)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.showErrorState(error.localizedDescription)
            }
        }
    }

    public func applyDiffResult(_ result: FileDiffService.DiffResult, announce: Bool = false) {
        cancelBinaryExcerptTask()
        intraLineSpanCache.removeAll()
        diffResult = result
        loadErrorMessage = nil
        currentHunkIndex = 0
        loadingIndicator.stopAnimation(nil)
        loadingContainer.isHidden = true
        errorContainer.isHidden = true

        switch result {
        case .text(let document):
            binarySummaryContainer.isHidden = true
            diffScroll.isHidden = false
            modeSegmented.isEnabled = true
            ignoreWhitespaceBtn.isEnabled = true
            updateDiffColumnWidth()
            diffTableView.reloadData()
            updateHunkNavigationControls()
            updateStatsHeader(for: document)
            if !document.hunks.isEmpty {
                scrollToHunk(at: 0, announce: false)
            }
            if announce {
                announceTextDiffSummary(document)
            }

        case .binary(let summary):
            diffScroll.isHidden = true
            binarySummaryContainer.isHidden = false
            modeSegmented.isEnabled = false
            ignoreWhitespaceBtn.isEnabled = false
            updateHunkNavigationControls()
            populateBinarySummary(summary)
            if announce {
                announceBinaryDiffSummary(summary)
            }
        }
        applyTheme()
        rebuildKeyViewLoop()
    }

    internal func showLoadingState() {
        diffScroll.isHidden = true
        binarySummaryContainer.isHidden = true
        errorContainer.isHidden = true
        loadingContainer.isHidden = false
        loadingIndicator.startAnimation(nil)
        prevHunkBtn.isEnabled = false
        nextHunkBtn.isEnabled = false
        hunkIndexLabel.stringValue = "0 / 0"
        hunkIndexLabel.setAccessibilityLabel(
            GotooAccessibilityHelpers.diffHunkPositionLabel(currentIndex: 0, totalCount: 0)
        )
        statsLabel.stringValue = GotooL10n.text("fileDiff.status.loading", defaultValue: "Comparing files…")
        rebuildKeyViewLoop()
    }

    internal func showErrorState(_ message: String) {
        intraLineSpanCache.removeAll()
        diffResult = nil
        loadErrorMessage = message
        loadingIndicator.stopAnimation(nil)
        loadingContainer.isHidden = true
        diffScroll.isHidden = true
        binarySummaryContainer.isHidden = true
        errorContainer.isHidden = false
        errorDetailLabel.stringValue = message
        statsLabel.stringValue = GotooL10n.text("fileDiff.status.error", defaultValue: "Comparison failed")
        updateHunkNavigationControls()
        announcementService.announce(
            message,
            priority: .high,
            channel: .fileDiff,
            element: window
        )
        rebuildKeyViewLoop()
    }

    // MARK: - Actions & Navigation

    public func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        viewMode = mode
        modeSegmented.selectedIndex = mode.rawValue
        updatePathHeaderVisibility()
        updateDiffColumnWidth()
        diffTableView.reloadData()
        if case .text(let doc) = diffResult, !doc.hunks.isEmpty {
            scrollToHunk(at: min(currentHunkIndex, doc.hunks.count - 1), announce: false)
        }
        let modeName =
            mode == .sideBySide
            ? GotooL10n.text("fileDiff.mode.sideBySide", defaultValue: "Side-by-Side")
            : GotooL10n.text("fileDiff.mode.unified", defaultValue: "Unified")
        announcementService.announce(
            String(
                format: GotooL10n.text("fileDiff.a11y.modeChanged", defaultValue: "Switched to %@ view"),
                modeName
            ),
            priority: .low,
            channel: .fileDiff,
            element: window
        )
        rebuildKeyViewLoop()
    }

    public func toggleIgnoreWhitespace() {
        ignoreWhitespace.toggle()
        ignoreWhitespaceBtn.isToggledOn = ignoreWhitespace
        let statusMessage =
            ignoreWhitespace
            ? GotooL10n.text("fileDiff.a11y.ignoreWhitespaceOn", defaultValue: "Ignore whitespace enabled")
            : GotooL10n.text("fileDiff.a11y.ignoreWhitespaceOff", defaultValue: "Ignore whitespace disabled")
        announcementService.announce(
            statusMessage,
            priority: .low,
            channel: .fileDiff,
            element: window
        )
        reloadDiff()
    }

    public func jumpToNextHunk() {
        guard case .text(let doc) = diffResult, !doc.hunks.isEmpty else { return }
        let nextIndex = (currentHunkIndex + 1) % doc.hunks.count
        scrollToHunk(at: nextIndex, announce: true)
    }

    public func jumpToPreviousHunk() {
        guard case .text(let doc) = diffResult, !doc.hunks.isEmpty else { return }
        let prevIndex = (currentHunkIndex - 1 + doc.hunks.count) % doc.hunks.count
        scrollToHunk(at: prevIndex, announce: true)
    }

    private func scrollToHunk(at index: Int, announce: Bool) {
        guard case .text(let doc) = diffResult, doc.hunks.indices.contains(index) else { return }
        currentHunkIndex = index
        let hunk = doc.hunks[index]
        let targetRow = viewMode == .sideBySide ? hunk.sideBySideRowRange.lowerBound : hunk.unifiedRowRange.lowerBound
        updateHunkNavigationControls()
        diffTableView.reloadData()
        if targetRow >= 0 && targetRow < diffTableView.numberOfRows {
            diffTableView.scrollRowToVisible(targetRow)
        }
        if announce {
            announcementService.announce(
                String(
                    format: GotooL10n.text("fileDiff.a11y.hunkPosition", defaultValue: "Change %d of %d"),
                    index + 1,
                    doc.hunks.count
                ),
                priority: .medium,
                channel: .fileDiff,
                element: window
            )
        }
    }

    @objc
    private func actToggleIgnoreWhitespace() {
        toggleIgnoreWhitespace()
    }

    @objc
    private func actPreviousHunk() {
        jumpToPreviousHunk()
    }

    @objc
    private func actNextHunk() {
        jumpToNextHunk()
    }

    @objc
    private func actRetry() {
        reloadDiff()
    }

    @objc
    private func actOpenInExternalTool() {
        openInExternalTool()
    }

    @objc
    private func actDismissExternalToolError() {
        hideExternalToolErrorBanner()
    }

    public func openInExternalTool() {
        guard let invocation = externalInvocation else { return }
        switch externalToolLauncher(invocation) {
        case .success(let toolName):
            hideExternalToolErrorBanner()
            onExternalToolLaunched?(toolName)
            announcementService.announce(
                String(
                    format: GotooL10n.text("diffTool.status.launched", defaultValue: "Opened comparison in %@"),
                    toolName
                ),
                priority: .medium,
                channel: .fileDiff,
                element: window
            )
        case .failure(let error):
            showExternalToolErrorBanner(error.localizedDescription)
            announcementService.announce(
                error.localizedDescription,
                priority: .high,
                channel: .fileDiff,
                element: window
            )
        }
    }

    private func showExternalToolErrorBanner(_ message: String) {
        externalToolErrorLabel.stringValue = message
        externalToolErrorBanner.isHidden = false
        pathHeaderTopToHeaderDividerConstraint?.isActive = false
        pathHeaderTopToBannerConstraint?.isActive = true
        mainCard.contentContainer.needsLayout = true
        rebuildKeyViewLoop()
    }

    public func hideExternalToolErrorBanner() {
        guard !externalToolErrorBanner.isHidden else { return }
        externalToolErrorBanner.isHidden = true
        externalToolErrorLabel.stringValue = ""
        pathHeaderTopToBannerConstraint?.isActive = false
        pathHeaderTopToHeaderDividerConstraint?.isActive = true
        mainCard.contentContainer.needsLayout = true
        rebuildKeyViewLoop()
    }

    // MARK: - Formatting & Helpers

    private func updateDiffColumnWidth() {
        guard let diffColumn else { return }
        let fallbackWidth = max(400, (window?.contentView?.bounds.width ?? 1080) - 20)
        let visibleWidth = diffScroll.contentSize.width > 0 ? diffScroll.contentSize.width : fallbackWidth
        var requiredWidth = visibleWidth

        if case .text(let document) = diffResult {
            let codeFont = DesignTokens.fontMonospace(11.5)
            let charAdvance = max(6, ceil(("W" as NSString).size(withAttributes: [.font: codeFont]).width))
            if viewMode == .sideBySide {
                let maxSideChars = document.sideBySideRows.reduce(0) { partial, row in
                    max(partial, max(row.leftText?.count ?? 0, row.rightText?.count ?? 0))
                }
                let gutterW = SideBySideDiffRowCell.scaledGutterWidth()
                let markerW = SideBySideDiffRowCell.scaledMarkerWidth()
                let sideWidth = gutterW + markerW + 20 + ceil(CGFloat(maxSideChars) * charAdvance)
                requiredWidth = max(visibleWidth, sideWidth * 2 + DesignTokens.strokeHairline)
            } else {
                let maxChars = document.unifiedRows.reduce(0) { partial, row in
                    max(partial, row.text.count)
                }
                let gutterW = UnifiedDiffRowCell.scaledGutterWidth()
                let markerW = UnifiedDiffRowCell.scaledMarkerWidth()
                requiredWidth = max(visibleWidth, gutterW * 2 + markerW + 28 + ceil(CGFloat(maxChars) * charAdvance))
            }
        }

        diffColumn.width = requiredWidth
        if abs(diffTableView.frame.width - requiredWidth) > 0.5 {
            diffTableView.setFrameSize(NSSize(width: requiredWidth, height: diffTableView.frame.height))
        }
    }

    private func updatePathHeaderVisibility() {
        let isSideBySide = (viewMode == .sideBySide)
        leftPathLabel.isHidden = !isSideBySide
        pathCenterDivider.isHidden = !isSideBySide
        rightPathLabel.isHidden = !isSideBySide
        unifiedPathLabel.isHidden = isSideBySide
    }

    private func updateHunkNavigationControls() {
        guard case .text(let doc) = diffResult, !doc.hunks.isEmpty else {
            prevHunkBtn.isEnabled = false
            nextHunkBtn.isEnabled = false
            hunkIndexLabel.stringValue = "0 / 0"
            hunkIndexLabel.setAccessibilityLabel(
                GotooAccessibilityHelpers.diffHunkPositionLabel(currentIndex: 0, totalCount: 0)
            )
            hunkIndexWidthConstraint?.constant = GotooScaledSheetLayout.labelWidth(for: [hunkIndexLabel], minimum: 42)
            return
        }
        prevHunkBtn.isEnabled = true
        nextHunkBtn.isEnabled = true
        hunkIndexLabel.stringValue = "\(currentHunkIndex + 1) / \(doc.hunks.count)"
        hunkIndexLabel.setAccessibilityLabel(
            GotooAccessibilityHelpers.diffHunkPositionLabel(
                currentIndex: currentHunkIndex,
                totalCount: doc.hunks.count
            )
        )
        hunkIndexWidthConstraint?.constant = GotooScaledSheetLayout.labelWidth(for: [hunkIndexLabel], minimum: 42)
    }

    private func updateStatsHeader(for document: FileDiffService.TextDiffDocument) {
        if document.isIdentical {
            statsLabel.stringValue = GotooL10n.text("fileDiff.status.identical", defaultValue: "Files are identical")
        } else {
            statsLabel.stringValue = String(
                format: GotooL10n.text("fileDiff.status.summary", defaultValue: "+%d  -%d  •  %d changes"),
                document.stats.addedLines,
                document.stats.removedLines,
                document.stats.hunkCount
            )
        }
    }

    private func populateBinarySummary(_ summary: FileDiffService.BinaryDiffSummary) {
        let byteFormatter = ByteCountFormatter()
        byteFormatter.countStyle = .file

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .medium

        if summary.areIdentical {
            binaryIconView.symbolName = "checkmark.circle.fill"
            binaryTitleLabel.stringValue = GotooL10n.text(
                "fileDiff.binary.identicalTitle",
                defaultValue: "Files Are Byte-for-Byte Identical"
            )
            statsLabel.stringValue = GotooL10n.text("fileDiff.status.identical", defaultValue: "Files are identical")
            binaryOffsetLabel.stringValue = GotooL10n.text(
                "fileDiff.binary.noDifference",
                defaultValue: "SHA-256 digests match and no differing bytes were found."
            )
        } else {
            binaryIconView.symbolName = "doc.zipper"
            binaryTitleLabel.stringValue = GotooL10n.text(
                "fileDiff.binary.differTitle",
                defaultValue: "Binary / Large File Comparison"
            )
            statsLabel.stringValue = GotooL10n.text("fileDiff.status.binaryDiffer", defaultValue: "Files differ")
            if let offset = summary.firstDifferingByteOffset {
                binaryOffsetLabel.stringValue = String(
                    format: GotooL10n.text(
                        "fileDiff.binary.firstDiffOffset",
                        defaultValue: "First differing byte at offset %lld (0x%llX)"
                    ),
                    offset,
                    offset
                )
            } else {
                binaryOffsetLabel.stringValue = ""
            }
        }

        switch summary.reason {
        case .binaryContent:
            binaryReasonLabel.stringValue = GotooL10n.text(
                "fileDiff.binary.reason.binaryContent",
                defaultValue: "Binary payload detected. Showing file metadata and SHA-256 digests."
            )
        case .nonUTF8Encoding:
            binaryReasonLabel.stringValue = GotooL10n.text(
                "fileDiff.binary.reason.nonUTF8",
                defaultValue: "Non-UTF-8 encoding detected. Showing file metadata and SHA-256 digests."
            )
        case .fileTooLarge(let limitBytes):
            binaryReasonLabel.stringValue = String(
                format: GotooL10n.text(
                    "fileDiff.binary.reason.fileTooLarge",
                    defaultValue: "File exceeds the %@ inline text diff limit. Showing metadata and SHA-256 summary."
                ),
                byteFormatter.string(fromByteCount: Int64(limitBytes))
            )
        case .tooManyLines(let limitLines):
            binaryReasonLabel.stringValue = String(
                format: GotooL10n.text(
                    "fileDiff.binary.reason.tooManyLines",
                    defaultValue: "File exceeds the %d line inline diff limit. Showing metadata and SHA-256 summary."
                ),
                limitLines
            )
        }

        binaryLeftHeading.stringValue = leftDisplayName
        binaryRightHeading.stringValue = rightDisplayName

        let unknownDate = GotooL10n.text("fileDiff.binary.unknownDate", defaultValue: "Unknown")
        let leftDateStr = summary.left.modificationDate.map { dateFormatter.string(from: $0) } ?? unknownDate
        let rightDateStr = summary.right.modificationDate.map { dateFormatter.string(from: $0) } ?? unknownDate

        let metadataFormat = GotooL10n.text(
            "fileDiff.binary.metadataDetail",
            defaultValue: "Size: %@\nModified: %@\nSHA-256:\n%@"
        )
        binaryLeftDetail.stringValue = String(
            format: metadataFormat,
            byteFormatter.string(fromByteCount: summary.left.fileSizeBytes),
            leftDateStr,
            summary.left.sha256
        )
        binaryRightDetail.stringValue = String(
            format: metadataFormat,
            byteFormatter.string(fromByteCount: summary.right.fileSizeBytes),
            rightDateStr,
            summary.right.sha256
        )

        binaryHexLeftHeading.stringValue = leftDisplayName
        binaryHexRightHeading.stringValue = rightDisplayName
        cancelBinaryExcerptTask()
        currentBinaryHexExcerpt = nil
        binaryHexExcerptCard.isHidden = true
        binaryHexLeftField.stringValue = ""
        binaryHexRightField.stringValue = ""

        if !summary.areIdentical, let diffOffset = summary.firstDifferingByteOffset {
            let token = binaryExcerptToken
            let left = leftURL
            let right = rightURL
            binaryExcerptTask = Task { @MainActor [weak self] in
                let excerpt = await HexInspectionService.loadBinaryDiffExcerptAsync(
                    leftURL: left,
                    rightURL: right,
                    around: diffOffset,
                    contextRowsBefore: 2,
                    totalRows: 6,
                    bytesPerRow: 16
                )
                guard let self, !Task.isCancelled, self.binaryExcerptToken == token else { return }
                self.binaryExcerptTask = nil
                if let excerpt {
                    self.currentBinaryHexExcerpt = excerpt
                    self.binaryHexExcerptCard.isHidden = false
                    self.renderBinaryHexExcerptIfNeeded()
                } else {
                    self.currentBinaryHexExcerpt = nil
                    self.binaryHexExcerptCard.isHidden = true
                    self.binaryHexLeftField.stringValue = ""
                    self.binaryHexRightField.stringValue = ""
                }
            }
        }
    }

    private func cancelBinaryExcerptTask() {
        binaryExcerptToken &+= 1
        binaryExcerptTask?.cancel()
        binaryExcerptTask = nil
    }

    private func renderBinaryHexExcerptIfNeeded() {
        guard let excerpt = currentBinaryHexExcerpt else { return }
        let theme = AppState.shared.resolvedTheme
        binaryHexLeftField.attributedStringValue = buildBinaryExcerptAttributedString(
            excerpt: excerpt,
            isLeft: true,
            theme: theme
        )
        binaryHexRightField.attributedStringValue = buildBinaryExcerptAttributedString(
            excerpt: excerpt,
            isLeft: false,
            theme: theme
        )
    }

    private func buildBinaryExcerptAttributedString(
        excerpt: HexInspectionService.BinaryDiffExcerpt,
        isLeft: Bool,
        theme: ResolvedTheme
    ) -> NSAttributedString {
        let font = DesignTokens.fontMonospace(10.5)
        let offsetAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkTertiary,
        ]
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkPrimary,
        ]
        let diffBg = isLeft ? theme.diffColors.removedHighlight : theme.diffColors.addedHighlight
        let diffAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkPrimary,
            .backgroundColor: diffBg,
        ]

        let result = NSMutableAttributedString()
        for (rowIdx, row) in excerpt.rows.enumerated() {
            if rowIdx > 0 {
                result.append(NSAttributedString(string: "\n", attributes: normalAttrs))
            }
            let bytes = isLeft ? row.leftBytes : row.rightBytes
            let offsetStr = String(format: "%08llX  ", row.offset)
            result.append(NSAttributedString(string: offsetStr, attributes: offsetAttrs))

            for idx in 0..<excerpt.bytesPerRow {
                if idx > 0 {
                    let sep = (excerpt.bytesPerRow == 16 && idx == 8) ? "  " : " "
                    result.append(NSAttributedString(string: sep, attributes: normalAttrs))
                }
                let isDiff = row.differingByteIndices.contains(idx)
                let token: String
                if idx < bytes.count {
                    token = String(format: "%02X", bytes[idx])
                } else {
                    token = "--"
                }
                result.append(NSAttributedString(string: token, attributes: isDiff ? diffAttrs : normalAttrs))
            }

            result.append(NSAttributedString(string: "  |", attributes: offsetAttrs))
            for idx in 0..<bytes.count {
                let b = bytes[idx]
                let ch = (b >= 0x20 && b <= 0x7E) ? String(UnicodeScalar(b)) : "."
                let isDiff = row.differingByteIndices.contains(idx)
                result.append(NSAttributedString(string: ch, attributes: isDiff ? diffAttrs : normalAttrs))
            }
            result.append(NSAttributedString(string: "|", attributes: offsetAttrs))
        }
        return result
    }

    @objc private func actOpenLeftInHex() {
        onOpenInHexViewer?(leftURL)
    }

    @objc private func actOpenRightInHex() {
        onOpenInHexViewer?(rightURL)
    }

    private func announceTextDiffSummary(_ document: FileDiffService.TextDiffDocument) {
        let message: String
        if document.isIdentical {
            message = GotooL10n.text("fileDiff.status.identical", defaultValue: "Files are identical")
        } else {
            message = String(
                format: GotooL10n.text(
                    "fileDiff.a11y.readySummary",
                    defaultValue: "Comparison ready: %d changes, %d added, %d removed"
                ),
                document.stats.hunkCount,
                document.stats.addedLines,
                document.stats.removedLines
            )
        }
        announcementService.announce(message, priority: .medium, channel: .fileDiff, element: window)
    }

    private func announceBinaryDiffSummary(_ summary: FileDiffService.BinaryDiffSummary) {
        let message: String
        if summary.areIdentical {
            message = GotooL10n.text(
                "fileDiff.binary.identicalTitle",
                defaultValue: "Files Are Byte-for-Byte Identical"
            )
        } else if let offset = summary.firstDifferingByteOffset {
            message = String(
                format: GotooL10n.text(
                    "fileDiff.binary.firstDiffOffset",
                    defaultValue: "First differing byte at offset %lld (0x%llX)"
                ),
                offset,
                offset
            )
        } else {
            message = GotooL10n.text("fileDiff.status.binaryDiffer", defaultValue: "Files differ")
        }
        announcementService.announce(message, priority: .medium, channel: .fileDiff, element: window)
    }

    // MARK: - Theme & Text Scale

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        mainCard.applyTheme()
        headerDivider.lineColor = theme.hairline
        pathHeaderDivider.lineColor = theme.hairline
        pathCenterDivider.lineColor = theme.hairline
        binaryCardDivider.lineColor = theme.hairline

        titleLabel.textColor = theme.inkPrimary
        statsLabel.textColor = theme.inkSecondary
        hunkIndexLabel.textColor = theme.inkSecondary

        externalToolErrorBanner.backgroundColor = theme.danger.withAlphaComponent(theme.isDark ? 0.16 : 0.10)
        externalToolErrorBanner.borderWidth = DesignTokens.strokeRegular
        externalToolErrorBanner.borderColor = theme.danger.withAlphaComponent(theme.isDark ? 0.55 : 0.45)
        externalToolErrorIcon.tintColor = theme.danger
        externalToolErrorLabel.textColor = theme.inkPrimary
        externalToolErrorDismissBtn.applyTheme()

        pathHeaderBar.backgroundColor = theme.sidebarBackground
        leftPathLabel.textColor = theme.inkSecondary
        rightPathLabel.textColor = theme.inkSecondary
        unifiedPathLabel.textColor = theme.inkSecondary

        diffScroll.backgroundColor = theme.surfaceBackground
        diffScroll.applyThemeToScrollers()

        loadingContainer.backgroundColor = theme.surfaceBackground
        loadingLabel.textColor = theme.inkSecondary

        binarySummaryContainer.backgroundColor = theme.surfaceBackground
        binarySummaryScroll.backgroundColor = theme.surfaceBackground
        binarySummaryScroll.applyThemeToScrollers()
        binarySummaryCard.backgroundColor = theme.surfaceRaised
        binarySummaryCard.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        binarySummaryCard.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        if case .binary(let summary) = diffResult, summary.areIdentical {
            binaryIconView.tintColor = theme.success
        } else {
            binaryIconView.tintColor = theme.accent
        }
        binaryTitleLabel.textColor = theme.inkPrimary
        binaryReasonLabel.textColor = theme.inkSecondary
        binaryOffsetLabel.textColor = theme.inkPrimary
        binaryLeftHeading.textColor = theme.inkPrimary
        binaryRightHeading.textColor = theme.inkPrimary
        binaryLeftDetail.textColor = theme.inkSecondary
        binaryRightDetail.textColor = theme.inkSecondary
        binaryHexExcerptCard.backgroundColor = theme.surfaceBackground
        binaryHexExcerptCard.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        binaryHexExcerptCard.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        binaryHexExcerptTitle.textColor = theme.inkPrimary
        binaryHexLeftHeading.textColor = theme.inkSecondary
        binaryHexRightHeading.textColor = theme.inkSecondary
        binaryOpenLeftHexBtn.applyTheme()
        binaryOpenRightHexBtn.applyTheme()
        renderBinaryHexExcerptIfNeeded()

        errorContainer.backgroundColor = theme.surfaceBackground
        errorScroll.backgroundColor = theme.surfaceBackground
        errorScroll.applyThemeToScrollers()
        errorCard.backgroundColor = theme.surfaceRaised
        errorCard.borderColor = theme.danger.withAlphaComponent(theme.isDark ? 0.45 : 0.35)
        errorIconView.tintColor = theme.danger
        errorTitleLabel.textColor = theme.inkPrimary
        errorDetailLabel.textColor = theme.inkSecondary

        ignoreWhitespaceBtn.applyTheme()
        prevHunkBtn.applyTheme()
        nextHunkBtn.applyTheme()
        externalToolBtn.applyTheme()
        errorRetryBtn.applyTheme()
        modeSegmented.needsDisplay = true

        applyTextScale()
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(13.5)
        statsLabel.font = DesignTokens.fontMicro(10.5)
        hunkIndexLabel.font = DesignTokens.fontMonoDigits(11.0)
        externalToolErrorLabel.font = DesignTokens.fontSmall(11.5)
        leftPathLabel.font = DesignTokens.fontSmall(11.0)
        rightPathLabel.font = DesignTokens.fontSmall(11.0)
        unifiedPathLabel.font = DesignTokens.fontSmall(11.0)
        loadingLabel.font = DesignTokens.fontSmall(12.0)
        binaryTitleLabel.font = DesignTokens.fontTitle(14.0)
        binaryReasonLabel.font = DesignTokens.fontSmall(12.0)
        binaryOffsetLabel.font = DesignTokens.fontMonoDigits(12.0)
        binaryLeftHeading.font = DesignTokens.fontSection(11.5)
        binaryRightHeading.font = DesignTokens.fontSection(11.5)
        binaryLeftDetail.font = DesignTokens.fontMonospace(11.0)
        binaryRightDetail.font = DesignTokens.fontMonospace(11.0)
        binaryHexExcerptTitle.font = DesignTokens.fontSection(11.5)
        binaryHexLeftHeading.font = DesignTokens.fontMicro(10.5)
        binaryHexRightHeading.font = DesignTokens.fontMicro(10.5)
        binaryOpenLeftHexBtn.font = DesignTokens.fontSmall(11.5)
        binaryOpenRightHexBtn.font = DesignTokens.fontSmall(11.5)
        renderBinaryHexExcerptIfNeeded()
        errorTitleLabel.font = DesignTokens.fontTitle(13.5)
        errorDetailLabel.font = DesignTokens.fontSmall(12.0)

        headerBarHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(44)
        pathHeaderHeightConstraint?.constant = GotooScaledSheetLayout.textHeight(26)
        modeSegmentedHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(28)
        ignoreWhitespaceHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(26)
        prevHunkHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(26)
        nextHunkHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(26)
        externalToolHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(26)
        errorRetryHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(28)
        externalToolErrorDismissHeightConstraint?.constant = GotooScaledSheetLayout.controlHeight(24)
        hunkIndexWidthConstraint?.constant = GotooScaledSheetLayout.labelWidth(for: [hunkIndexLabel], minimum: 42)

        diffTableView.rowHeight = DesignTokens.scaledRowHeight(20)
        modeSegmented.applyTextScale()
        updateDiffColumnWidth()
        diffTableView.reloadData()
    }

    private func resolvedSideBySideHighlights(
        for item: FileDiffService.SideBySideRow
    ) -> (left: [FileDiffService.IntraLineSpan], right: [FileDiffService.IntraLineSpan]) {
        if !item.leftHighlights.isEmpty || !item.rightHighlights.isEmpty {
            return (item.leftHighlights, item.rightHighlights)
        }
        guard item.kind == .modified, let leftText = item.leftText, let rightText = item.rightText else {
            return ([], [])
        }
        if let cached = intraLineSpanCache[item.id] {
            return cached
        }
        let computed = FileDiffService.computeIntraLineSpans(
            left: leftText,
            right: rightText,
            maxLength: diffOptions.maxIntraLineLength
        )
        intraLineSpanCache[item.id] = computed
        return computed
    }

    private func resolvedUnifiedHighlights(
        for item: FileDiffService.UnifiedDiffRow,
        at rowIndex: Int,
        in document: FileDiffService.TextDiffDocument
    ) -> [FileDiffService.IntraLineSpan] {
        if !item.highlights.isEmpty {
            return item.highlights
        }
        guard item.kind != .context,
            let hunkIndex = item.hunkIndex,
            let hunk = document.hunks[safe: hunkIndex],
            hunk.unifiedRowRange.contains(rowIndex)
        else {
            return []
        }
        let pairedCount = min(hunk.removedCount, hunk.addedCount)
        guard pairedCount > 0 else { return [] }

        let pairOffset: Int
        let isLeftSide: Bool
        switch item.kind {
        case .removed:
            pairOffset = rowIndex - hunk.unifiedRowRange.lowerBound
            isLeftSide = true
        case .added:
            pairOffset = rowIndex - hunk.unifiedRowRange.lowerBound - hunk.removedCount
            isLeftSide = false
        case .context:
            return []
        }

        guard pairOffset >= 0 && pairOffset < pairedCount else { return [] }
        let sideBySideIndex = hunk.sideBySideRowRange.lowerBound + pairOffset
        guard let pairedRow = document.sideBySideRows[safe: sideBySideIndex], pairedRow.kind == .modified else {
            return []
        }
        let spans = resolvedSideBySideHighlights(for: pairedRow)
        return isLeftSide ? spans.left : spans.right
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        guard case .text(let document) = diffResult else { return 0 }
        return viewMode == .sideBySide ? document.sideBySideRows.count : document.unifiedRows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, GotooAccessibleTableRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard case .text(let document) = diffResult else { return nil }
        let theme = AppState.shared.resolvedTheme

        if viewMode == .sideBySide {
            guard let item = document.sideBySideRows[safe: row] else { return nil }
            let cell = Reuse.cell(tableView, SideBySideDiffRowCell.self)
            let isActiveHunk = (item.hunkIndex == currentHunkIndex && !document.hunks.isEmpty)
            let spans = resolvedSideBySideHighlights(for: item)
            cell.configure(
                row: item,
                leftHighlights: spans.left,
                rightHighlights: spans.right,
                isActiveHunk: isActiveHunk,
                theme: theme
            )
            return cell
        } else {
            guard let item = document.unifiedRows[safe: row] else { return nil }
            let cell = Reuse.cell(tableView, UnifiedDiffRowCell.self)
            let isActiveHunk = (item.hunkIndex == currentHunkIndex && !document.hunks.isEmpty)
            let highlights = resolvedUnifiedHighlights(for: item, at: row, in: document)
            cell.configure(
                row: item,
                highlights: highlights,
                isActiveHunk: isActiveHunk,
                theme: theme
            )
            return cell
        }
    }
}

@MainActor
internal enum DiffAttributedTextBuilder {
    static func build(
        text: String,
        highlights: [FileDiffService.IntraLineSpan],
        baseColor: NSColor,
        highlightColor: NSColor,
        differentiateWithoutColor: Bool
    ) -> NSAttributedString {
        let font = DesignTokens.fontMonospace(11.5)
        let attr = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: baseColor,
            ]
        )
        let utf16Count = (text as NSString).length
        let underlineStyle =
            differentiateWithoutColor
            ? NSUnderlineStyle.thick.rawValue
            : NSUnderlineStyle.single.rawValue
        let underlineColor =
            differentiateWithoutColor
            ? baseColor
            : baseColor.withAlphaComponent(0.55)
        for span in highlights {
            let range = span.nsRange
            guard range.location >= 0, range.location + range.length <= utf16Count, range.length > 0 else {
                continue
            }
            attr.addAttribute(.backgroundColor, value: highlightColor, range: range)
            attr.addAttribute(.underlineStyle, value: underlineStyle, range: range)
            attr.addAttribute(.underlineColor, value: underlineColor, range: range)
        }
        return attr
    }
}

@MainActor
internal final class SideBySideDiffRowCell: NSTableCellView {
    static func scaledGutterWidth(textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(44, for: scale)
    }

    static func scaledMarkerWidth(textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(18, for: scale)
    }

    private let activeHunkBar = BackgroundView(frame: .zero)
    private let leftBg = BackgroundView(frame: .zero)
    private let rightBg = BackgroundView(frame: .zero)
    private let centerDivider = HairlineView(frame: .zero)

    private let leftLineLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5), lineBreakMode: .byTruncatingTail)
    private let leftMarkerLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.0), lineBreakMode: .byTruncatingTail)
    private let leftCodeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.5), lineBreakMode: .byTruncatingTail)

    private let rightLineLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5), lineBreakMode: .byTruncatingTail)
    private let rightMarkerLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.0), lineBreakMode: .byTruncatingTail)
    private let rightCodeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.5), lineBreakMode: .byTruncatingTail)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        leftLineLabel.alignment = .right
        rightLineLabel.alignment = .right
        leftMarkerLabel.alignment = .center
        rightMarkerLabel.alignment = .center

        let subviewsToAdd: [NSView] = [
            leftBg,
            rightBg,
            activeHunkBar,
            centerDivider,
            leftLineLabel,
            leftMarkerLabel,
            leftCodeLabel,
            rightLineLabel,
            rightMarkerLabel,
            rightCodeLabel,
        ]
        for subview in subviewsToAdd {
            subview.setAccessibilityElement(false)
            addSubview(subview)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .cell }

    override func layout() {
        super.layout()
        let h = bounds.height
        let halfW = floor(bounds.width / 2)
        let dividerW = DesignTokens.strokeHairline
        let rightStart = halfW + dividerW
        let rightW = max(0, bounds.width - rightStart)
        let gutterW = Self.scaledGutterWidth()
        let markerW = Self.scaledMarkerWidth()

        leftBg.frame = NSRect(x: 0, y: 0, width: halfW, height: h)
        centerDivider.frame = NSRect(x: halfW, y: 0, width: dividerW, height: h)
        rightBg.frame = NSRect(x: rightStart, y: 0, width: rightW, height: h)
        activeHunkBar.frame = NSRect(x: 0, y: 0, width: 2.5, height: h)

        leftLineLabel.frame = NSRect(x: 4, y: 0, width: gutterW - 4, height: h)
        leftMarkerLabel.frame = NSRect(x: gutterW + 2, y: 0, width: markerW, height: h)
        let leftCodeX = gutterW + markerW + 4
        leftCodeLabel.frame = NSRect(x: leftCodeX, y: 0, width: max(10, halfW - leftCodeX - 8), height: h)

        rightLineLabel.frame = NSRect(x: rightStart + 4, y: 0, width: gutterW - 4, height: h)
        rightMarkerLabel.frame = NSRect(x: rightStart + gutterW + 2, y: 0, width: markerW, height: h)
        let rightCodeX = rightStart + gutterW + markerW + 4
        rightCodeLabel.frame = NSRect(x: rightCodeX, y: 0, width: max(10, bounds.width - rightCodeX - 8), height: h)
    }

    internal var leftCodeAttributedStringForTesting: NSAttributedString { leftCodeLabel.attributedStringValue }
    internal var rightCodeAttributedStringForTesting: NSAttributedString { rightCodeLabel.attributedStringValue }

    func configure(
        row: FileDiffService.SideBySideRow,
        leftHighlights: [FileDiffService.IntraLineSpan]? = nil,
        rightHighlights: [FileDiffService.IntraLineSpan]? = nil,
        isActiveHunk: Bool,
        theme: ResolvedTheme
    ) {
        let diffPalette = theme.diffColors
        centerDivider.lineColor = theme.hairline
        activeHunkBar.backgroundColor = isActiveHunk ? theme.accent : .clear
        activeHunkBar.isHidden = !isActiveHunk

        leftLineLabel.font = DesignTokens.fontMonoDigits(10.5)
        rightLineLabel.font = DesignTokens.fontMonoDigits(10.5)
        leftMarkerLabel.font = DesignTokens.fontMonospace(11.0)
        rightMarkerLabel.font = DesignTokens.fontMonospace(11.0)

        leftLineLabel.stringValue = row.leftLineNumber.map(String.init) ?? ""
        rightLineLabel.stringValue = row.rightLineNumber.map(String.init) ?? ""

        let markerColorLeft: NSColor
        let markerColorRight: NSColor
        let markerTextLeft: String
        let markerTextRight: String

        switch row.kind {
        case .unchanged:
            leftBg.backgroundColor = .clear
            rightBg.backgroundColor = .clear
            leftLineLabel.textColor = diffPalette.lineNumber
            rightLineLabel.textColor = diffPalette.lineNumber
            markerTextLeft = ""
            markerTextRight = ""
            markerColorLeft = diffPalette.unchangedMarker
            markerColorRight = diffPalette.unchangedMarker
        case .removed:
            leftBg.backgroundColor = diffPalette.removedBackground
            rightBg.backgroundColor = diffPalette.emptyBackground
            leftLineLabel.textColor = diffPalette.lineNumberOnRemoved
            rightLineLabel.textColor = diffPalette.lineNumber
            markerTextLeft = "-"
            markerTextRight = ""
            markerColorLeft = diffPalette.removedMarker
            markerColorRight = diffPalette.unchangedMarker
        case .added:
            leftBg.backgroundColor = diffPalette.emptyBackground
            rightBg.backgroundColor = diffPalette.addedBackground
            leftLineLabel.textColor = diffPalette.lineNumber
            rightLineLabel.textColor = diffPalette.lineNumberOnAdded
            markerTextLeft = ""
            markerTextRight = "+"
            markerColorLeft = diffPalette.unchangedMarker
            markerColorRight = diffPalette.addedMarker
        case .modified:
            leftBg.backgroundColor = diffPalette.removedBackground
            rightBg.backgroundColor = diffPalette.addedBackground
            leftLineLabel.textColor = diffPalette.lineNumberOnRemoved
            rightLineLabel.textColor = diffPalette.lineNumberOnAdded
            markerTextLeft = "~"
            markerTextRight = "~"
            markerColorLeft = diffPalette.removedMarker
            markerColorRight = diffPalette.addedMarker
        }

        leftMarkerLabel.stringValue = markerTextLeft
        rightMarkerLabel.stringValue = markerTextRight
        leftMarkerLabel.textColor = markerColorLeft
        rightMarkerLabel.textColor = markerColorRight

        if let leftText = row.leftText {
            leftCodeLabel.attributedStringValue = DiffAttributedTextBuilder.build(
                text: leftText,
                highlights: leftHighlights ?? row.leftHighlights,
                baseColor: theme.inkPrimary,
                highlightColor: diffPalette.removedHighlight,
                differentiateWithoutColor: theme.differentiateWithoutColor
            )
        } else {
            leftCodeLabel.stringValue = ""
        }

        if let rightText = row.rightText {
            rightCodeLabel.attributedStringValue = DiffAttributedTextBuilder.build(
                text: rightText,
                highlights: rightHighlights ?? row.rightHighlights,
                baseColor: theme.inkPrimary,
                highlightColor: diffPalette.addedHighlight,
                differentiateWithoutColor: theme.differentiateWithoutColor
            )
        } else {
            rightCodeLabel.stringValue = ""
        }

        setAccessibilityLabel(
            GotooAccessibilityHelpers.diffSideBySideRowLabel(
                kind: row.kind,
                leftLineNumber: row.leftLineNumber,
                rightLineNumber: row.rightLineNumber,
                leftText: row.leftText,
                rightText: row.rightText,
                isActiveHunk: isActiveHunk
            )
        )

        needsLayout = true
    }
}

@MainActor
internal final class UnifiedDiffRowCell: NSTableCellView {
    static func scaledGutterWidth(textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(44, for: scale)
    }

    static func scaledMarkerWidth(textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(20, for: scale)
    }

    private let rowBg = BackgroundView(frame: .zero)
    private let activeHunkBar = BackgroundView(frame: .zero)
    private let leftLineLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5), lineBreakMode: .byTruncatingTail)
    private let rightLineLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5), lineBreakMode: .byTruncatingTail)
    private let markerLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.0), lineBreakMode: .byTruncatingTail)
    private let codeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonospace(11.5), lineBreakMode: .byTruncatingTail)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        leftLineLabel.alignment = .right
        rightLineLabel.alignment = .right
        markerLabel.alignment = .center

        let subviewsToAdd: [NSView] = [
            rowBg,
            activeHunkBar,
            leftLineLabel,
            rightLineLabel,
            markerLabel,
            codeLabel,
        ]
        for subview in subviewsToAdd {
            subview.setAccessibilityElement(false)
            addSubview(subview)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .cell }

    override func layout() {
        super.layout()
        let h = bounds.height
        let gutterW = Self.scaledGutterWidth()
        let markerW = Self.scaledMarkerWidth()

        rowBg.frame = bounds
        activeHunkBar.frame = NSRect(x: 0, y: 0, width: 2.5, height: h)
        leftLineLabel.frame = NSRect(x: 4, y: 0, width: gutterW - 4, height: h)
        rightLineLabel.frame = NSRect(x: gutterW + 4, y: 0, width: gutterW - 4, height: h)
        markerLabel.frame = NSRect(x: gutterW * 2 + 4, y: 0, width: markerW, height: h)
        let codeX = gutterW * 2 + markerW + 8
        codeLabel.frame = NSRect(x: codeX, y: 0, width: max(10, bounds.width - codeX - 10), height: h)
    }

    internal var codeAttributedStringForTesting: NSAttributedString { codeLabel.attributedStringValue }

    func configure(
        row: FileDiffService.UnifiedDiffRow,
        highlights: [FileDiffService.IntraLineSpan]? = nil,
        isActiveHunk: Bool,
        theme: ResolvedTheme
    ) {
        let diffPalette = theme.diffColors
        activeHunkBar.backgroundColor = isActiveHunk ? theme.accent : .clear
        activeHunkBar.isHidden = !isActiveHunk

        leftLineLabel.font = DesignTokens.fontMonoDigits(10.5)
        rightLineLabel.font = DesignTokens.fontMonoDigits(10.5)
        markerLabel.font = DesignTokens.fontMonospace(11.0)
        leftLineLabel.stringValue = row.leftLineNumber.map(String.init) ?? ""
        rightLineLabel.stringValue = row.rightLineNumber.map(String.init) ?? ""

        let highlightColor: NSColor
        switch row.kind {
        case .context:
            rowBg.backgroundColor = .clear
            leftLineLabel.textColor = diffPalette.lineNumber
            rightLineLabel.textColor = diffPalette.lineNumber
            markerLabel.stringValue = " "
            markerLabel.textColor = diffPalette.unchangedMarker
            highlightColor = .clear
        case .removed:
            rowBg.backgroundColor = diffPalette.removedBackground
            leftLineLabel.textColor = diffPalette.lineNumberOnRemoved
            rightLineLabel.textColor = diffPalette.lineNumberOnRemoved
            markerLabel.stringValue = "-"
            markerLabel.textColor = diffPalette.removedMarker
            highlightColor = diffPalette.removedHighlight
        case .added:
            rowBg.backgroundColor = diffPalette.addedBackground
            leftLineLabel.textColor = diffPalette.lineNumberOnAdded
            rightLineLabel.textColor = diffPalette.lineNumberOnAdded
            markerLabel.stringValue = "+"
            markerLabel.textColor = diffPalette.addedMarker
            highlightColor = diffPalette.addedHighlight
        }

        codeLabel.attributedStringValue = DiffAttributedTextBuilder.build(
            text: row.text,
            highlights: highlights ?? row.highlights,
            baseColor: theme.inkPrimary,
            highlightColor: highlightColor,
            differentiateWithoutColor: theme.differentiateWithoutColor
        )
        setAccessibilityLabel(
            GotooAccessibilityHelpers.diffUnifiedRowLabel(
                kind: row.kind,
                leftLineNumber: row.leftLineNumber,
                rightLineNumber: row.rightLineNumber,
                text: row.text,
                isActiveHunk: isActiveHunk
            )
        )
        needsLayout = true
    }
}
