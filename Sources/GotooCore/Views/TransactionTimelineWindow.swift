import AppKit
import GotooAI

@MainActor
private final class TimelineRootView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// 工作区操作时间轴（Transaction Journal）：跨会话持久记录每次 AI / 手动文件变更批次，支持整批时间旅行撤回。
@MainActor
public final class TransactionTimelineWindowController: NSWindowController, GotooThemeable, TextScaleResponsive {

    private let journal: TransactionJournal
    public let isEmbedded: Bool
    private let timelineRoot = TimelineRootView(frame: .zero)
    public var rootView: NSView { timelineRoot }
    public let embeddedHeaderAccessoryView = NSView(frame: .zero)
    public var onRolledBack: ((String) -> Void)?
    public var onRequestClose: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    private var records: [TransactionRecord] = []
    private var loadError: UserFacingError?
    private var hasInitializedSplitPosition = false
    private var isRollingBack = false
    private var isConfirmingRollback = false
    private var announcementElement: Any { window ?? rootView.window ?? rootView }
    private var selectedRecord: TransactionRecord? {
        let row = txTable.selectedRow
        return records[safe: row]
    }

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded }
    internal var splitViewForTesting: GotooCanvasSplitView { splitView }
    internal var splitLayoutButtonForTesting: IconToolButton { splitLayoutBtn }
    public func splitLayoutMenuForTesting() -> NSMenu { splitView.dividerActionMenu(forDividerAt: 0) }
    internal var isRollbackErrorBannerVisibleForTesting: Bool { !rollbackErrorBanner.isHidden }
    internal var rollbackErrorBannerTextForTesting: String { rollbackErrorBanner.errorText }
    internal var rollbackErrorCopyButtonForTesting: IconToolButton { rollbackErrorBanner.copyButton }
    internal var rollbackErrorDismissButtonForTesting: IconToolButton { rollbackErrorBanner.dismissButton }
    internal var isLoadErrorVisibleForTesting: Bool { !loadErrorView.isHidden }
    internal var loadErrorMessageForTesting: String { loadErrorView.detailText }
    internal var loadErrorRetryButtonForTesting: GotooPillButton { loadErrorView.retryButton }
    internal var opsHeaderMetaTextForTesting: String { opsHeaderMeta.stringValue }
    internal var inlineStatusTextForTesting: String { inlineStatusLabel.stringValue }
    internal var txTableForTesting: GotooAccessibleTableView { txTable }
    internal var opsTableForTesting: GotooAccessibleTableView { opsTable }
    internal var opsHeaderTitleForTesting: NSTextField { opsHeaderTitle }
    internal var opsHeaderMetaForTesting: NSTextField { opsHeaderMeta }
    internal var opsHeaderDividerForTesting: NSView { opsHeaderDivider }
    internal var summaryCountLabelForTesting: NSTextField { summaryCountLabel }
    internal var inlineStatusLabelForTesting: NSTextField { inlineStatusLabel }
    internal var rollbackButtonForTesting: GotooPillButton { rollbackBtn }
    internal var refreshButtonForTesting: IconToolButton { refreshIconBtn }
    internal var isRollingBackForTesting: Bool { isRollingBack }
    internal var rollbackExecutorForTesting: (@Sendable (UUID) -> Result<String, TransactionJournal.JournalError>)?
    internal var rollbackErrorBannerScrollHeightForTesting: CGFloat { rollbackErrorBanner.scrollHeightForTesting }

    internal func opRowStateForTesting(at row: Int) -> (badgeText: String, badgeHidden: Bool, titleColor: NSColor?)? {
        guard let cell = opsTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TimelineOpCell else {
            return nil
        }
        return (
            badgeText: cell.stateBadgeTextForTesting,
            badgeHidden: cell.isStateBadgeHiddenForTesting,
            titleColor: cell.titleColorForTesting
        )
    }

    internal func opRowPathColorForTesting(at row: Int) -> NSColor? {
        guard let cell = opsTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TimelineOpCell else {
            return nil
        }
        return cell.pathColorForTesting
    }

    internal func txRowTitleFontSizeForTesting(at row: Int) -> CGFloat? {
        guard let cell = txTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TimelineTxCell else {
            return nil
        }
        return cell.titleFontSizeForTesting
    }

    internal func opRowTitleFontSizeForTesting(at row: Int) -> CGFloat? {
        guard let cell = opsTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TimelineOpCell else {
            return nil
        }
        return cell.titleFontSizeForTesting
    }

    private let splitView: GotooCanvasSplitView
    private let txPane = NSView(frame: .zero)
    private let opsPane = NSView(frame: .zero)
    private let splitHairline = HairlineView(frame: .zero)
    private let txTable = GotooAccessibleTableView(frame: .zero)
    private let opsTable = GotooAccessibleTableView(frame: .zero)
    private let emptyTxBox: PanelEmptyOverlayView
    private let loadErrorView = TimelineLoadErrorView(frame: .zero)
    private let rollbackErrorBanner = TimelineErrorBannerView(frame: .zero)
    private var rightScrollTopToDividerConstraint: NSLayoutConstraint?
    private var rightScrollTopToBannerConstraint: NSLayoutConstraint?
    private let opsHeaderTitle = NSTextField(
        labelWithString: GotooL10n.text("timeline.selectBatch", defaultValue: "Select a history batch")
    )
    private let opsHeaderMeta = NSTextField(labelWithString: "")
    private let opsHeaderDivider = HairlineView(frame: .zero)
    private let summaryCountLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let inlineStatusLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let splitLayoutBtn = IconToolButton(
        symbol: "rectangle.split.2x1",
        tooltip: GotooL10n.text("timeline.splitLayout.tooltip", defaultValue: "Adjust split ratio")
    )
    private let refreshIconBtn = IconToolButton(
        symbol: "arrow.clockwise",
        tooltip: GotooL10n.text("timeline.refresh.tooltip", defaultValue: "Reload operation history")
    )
    private let rollbackBtn = GotooPillButton(
        title: GotooL10n.text("timeline.rollback.button", defaultValue: "Rollback"),
        symbol: "arrow.uturn.backward",
        style: .destructive
    )

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    public init(journal: TransactionJournal, embedded: Bool = true) {
        _ = embedded
        self.journal = journal
        self.isEmbedded = true
        self.splitView = GotooCanvasSplitView(frame: .zero, dividerThickness: 1)
        self.emptyTxBox = PanelEmptyOverlayView(
            symbolName: "clock.arrow.2.circlepath",
            title: GotooL10n.text("timeline.empty.title", defaultValue: "No history yet"),
            subtitle: GotooL10n.text("timeline.empty.subtitle", defaultValue: "AI organize and batch file operations are recorded here automatically"),
            symbolPointSize: 18,
            iconBoxSize: 20,
            titleFontSize: 11.5
        )
        super.init(window: nil)
        timelineRoot.onLayout = { [weak self] in
            self?.ensureInitialSplitPosition()
        }
        buildUI()
        registerForThemeUpdates()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func ensureInitialSplitPosition() {
        let w = splitView.bounds.width
        guard !hasInitializedSplitPosition, w > 340 else { return }
        hasInitializedSplitPosition = true
        let target = min(260, max(156, round(w * 0.35)))
        splitView.setPosition(target, ofDividerAt: 0)
    }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.configureInitialChrome(
            window: window,
            rootView: timelineRoot,
            isEmbedded: isEmbedded,
            theme: theme
        )
        splitView.isVertical = true
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let leftCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tx"))
        leftCol.width = 260
        leftCol.resizingMask = .autoresizingMask
        txTable.addTableColumn(leftCol)
        txTable.style = .plain
        txTable.intercellSpacing = .zero
        txTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        txTable.headerView = nil
        txTable.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(38, for: txTable)
        txTable.dataSource = self
        txTable.delegate = self
        GotooAccessibilityHelpers.labelTable(
            txTable,
            label: GotooL10n.text("timeline.txTable.a11y", defaultValue: "File change batches list")
        )

        let leftScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: txTable)
        emptyTxBox.isHidden = true

        let rightCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("op"))
        rightCol.width = 430
        rightCol.resizingMask = .autoresizingMask
        opsTable.addTableColumn(rightCol)
        opsTable.style = .plain
        opsTable.intercellSpacing = .zero
        opsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        opsTable.headerView = nil
        opsTable.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(38, for: opsTable)
        opsTable.selectionHighlightStyle = .none
        opsTable.dataSource = self
        opsTable.delegate = self
        GotooAccessibilityHelpers.labelTable(
            opsTable,
            label: GotooL10n.text("timeline.opsTable.a11y", defaultValue: "Batch operation details list")
        )

        let rightScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: opsTable)

        opsHeaderTitle.font = DesignTokens.fontTitle(11.5)
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderTitle.lineBreakMode = .byTruncatingTail
        opsHeaderTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        opsHeaderTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        opsHeaderTitle.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderMeta.font = DesignTokens.fontSmall(10.5)
        opsHeaderMeta.textColor = theme.inkTertiary
        opsHeaderMeta.lineBreakMode = .byTruncatingTail
        opsHeaderMeta.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(260), for: .horizontal)
        opsHeaderMeta.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        opsHeaderMeta.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        opsHeaderDivider.translatesAutoresizingMaskIntoConstraints = false

        rollbackBtn.toolTip = GotooL10n.text(
            "timeline.rollback.tooltip",
            defaultValue: "Safely revert all file changes in the selected batch in reverse order"
        )
        rollbackBtn.target = self
        rollbackBtn.action = #selector(performRollback)

        buildEmbeddedUI(leftScroll: leftScroll, rightScroll: rightScroll, theme: theme)

        timelineRoot.layoutSubtreeIfNeeded()
        ensureInitialSplitPosition()
        applyTheme()
    }

    private func buildEmbeddedUI(leftScroll: GotooScrollView, rightScroll: GotooScrollView, theme: ResolvedTheme) {
        // 1. Unified single-header accessory bar
        summaryCountLabel.font = DesignTokens.fontMonoDigits(10.5)
        summaryCountLabel.textColor = theme.inkSecondary
        summaryCountLabel.translatesAutoresizingMaskIntoConstraints = false

        inlineStatusLabel.font = DesignTokens.fontSmall(10.5)
        inlineStatusLabel.textColor = theme.inkSecondary
        inlineStatusLabel.lineBreakMode = .byTruncatingTail
        inlineStatusLabel.isHidden = true
        inlineStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inlineStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        inlineStatusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true

        let btnSize = DesignTokens.minPointerTargetSize

        splitLayoutBtn.acceptsKeyboardFocus = true
        splitLayoutBtn.symbolPointSize = 11.5
        splitLayoutBtn.setAccessibilityLabel(
            GotooL10n.text("timeline.splitLayout.tooltip", defaultValue: "Adjust split ratio")
        )
        splitLayoutBtn.onClick = { [weak self] in
            self?.presentSplitLayoutMenu()
        }
        splitLayoutBtn.onKeyboardOpenMenu = { [weak self] in
            self?.presentSplitLayoutMenu()
        }
        splitLayoutBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            splitLayoutBtn.widthAnchor.constraint(equalToConstant: btnSize),
            splitLayoutBtn.heightAnchor.constraint(equalToConstant: btnSize),
        ])

        refreshIconBtn.symbolPointSize = 11
        refreshIconBtn.setAccessibilityLabel(
            GotooL10n.text("timeline.refresh.tooltip", defaultValue: "Reload operation history")
        )
        refreshIconBtn.onClick = { [weak self] in
            self?.reload()
        }
        refreshIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            refreshIconBtn.widthAnchor.constraint(equalToConstant: btnSize),
            refreshIconBtn.heightAnchor.constraint(equalToConstant: btnSize),
        ])

        rollbackBtn.title = GotooL10n.text("timeline.rollback.button", defaultValue: "Rollback")
        rollbackBtn.font = DesignTokens.fontMicro(10.5)
        rollbackBtn.cornerRadius = DesignTokens.radiusControl
        rollbackBtn.horizontalPadding = 7
        rollbackBtn.verticalPadding = 2
        rollbackBtn.symbolPointSize = 9.5
        rollbackBtn.isHidden = true
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false
        rollbackBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: btnSize).isActive = true

        let rightStack = NSStackView(views: [inlineStatusLabel, splitLayoutBtn, refreshIconBtn, rollbackBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = DesignTokens.compactControlGap
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        embeddedHeaderAccessoryView.addSubview(summaryCountLabel)
        embeddedHeaderAccessoryView.addSubview(rightStack)
        NSLayoutConstraint.activate([
            summaryCountLabel.leadingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.leadingAnchor),
            summaryCountLabel.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            summaryCountLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),

            rightStack.trailingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: summaryCountLabel.trailingAnchor, constant: 6),
        ])

        // 2. Edge-to-edge split panes
        txPane.translatesAutoresizingMaskIntoConstraints = false
        txPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 144).isActive = true
        loadErrorView.translatesAutoresizingMaskIntoConstraints = false
        loadErrorView.isHidden = true
        loadErrorView.onRetry = { [weak self] in
            self?.reload()
        }
        txPane.addSubview(leftScroll)
        txPane.addSubview(emptyTxBox)
        txPane.addSubview(loadErrorView)
        NSLayoutConstraint.activate([
            leftScroll.topAnchor.constraint(equalTo: txPane.topAnchor),
            leftScroll.leadingAnchor.constraint(equalTo: txPane.leadingAnchor),
            leftScroll.trailingAnchor.constraint(equalTo: txPane.trailingAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: txPane.bottomAnchor),

            emptyTxBox.centerXAnchor.constraint(equalTo: txPane.centerXAnchor),
            emptyTxBox.centerYAnchor.constraint(equalTo: txPane.centerYAnchor),
            emptyTxBox.leadingAnchor.constraint(greaterThanOrEqualTo: txPane.leadingAnchor, constant: 10),
            emptyTxBox.trailingAnchor.constraint(lessThanOrEqualTo: txPane.trailingAnchor, constant: -10),

            loadErrorView.centerXAnchor.constraint(equalTo: txPane.centerXAnchor),
            loadErrorView.centerYAnchor.constraint(equalTo: txPane.centerYAnchor),
            loadErrorView.leadingAnchor.constraint(greaterThanOrEqualTo: txPane.leadingAnchor, constant: 8),
            loadErrorView.trailingAnchor.constraint(lessThanOrEqualTo: txPane.trailingAnchor, constant: -8),
        ])

        opsPane.translatesAutoresizingMaskIntoConstraints = false
        opsPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 172).isActive = true
        splitHairline.translatesAutoresizingMaskIntoConstraints = false
        opsHeaderMeta.alignment = .right
        rollbackErrorBanner.translatesAutoresizingMaskIntoConstraints = false
        rollbackErrorBanner.isHidden = true
        rollbackErrorBanner.onCopy = { [weak self] text in
            self?.copyRollbackError(text)
        }
        rollbackErrorBanner.onDismiss = { [weak self] in
            self?.dismissRollbackErrorBanner(clearInlineStatus: true)
        }
        for v: NSView in [splitHairline, opsHeaderTitle, opsHeaderMeta, opsHeaderDivider, rollbackErrorBanner, rightScroll] {
            opsPane.addSubview(v)
        }
        let topToDivider = rightScroll.topAnchor.constraint(equalTo: opsHeaderDivider.bottomAnchor)
        let topToBanner = rightScroll.topAnchor.constraint(equalTo: rollbackErrorBanner.bottomAnchor, constant: 6)
        rightScrollTopToDividerConstraint = topToDivider
        rightScrollTopToBannerConstraint = topToBanner

        let opsDividerPreferredTop = opsHeaderDivider.topAnchor.constraint(equalTo: opsHeaderTitle.bottomAnchor, constant: 5)
        opsDividerPreferredTop.priority = .defaultHigh

        NSLayoutConstraint.activate([
            splitHairline.topAnchor.constraint(equalTo: opsPane.topAnchor),
            splitHairline.bottomAnchor.constraint(equalTo: opsPane.bottomAnchor),
            splitHairline.leadingAnchor.constraint(equalTo: opsPane.leadingAnchor),
            splitHairline.widthAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            opsHeaderTitle.topAnchor.constraint(equalTo: opsPane.topAnchor, constant: 5),
            opsHeaderTitle.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor, constant: 10),

            opsHeaderMeta.centerYAnchor.constraint(equalTo: opsHeaderTitle.centerYAnchor),
            opsHeaderMeta.topAnchor.constraint(greaterThanOrEqualTo: opsPane.topAnchor, constant: 5),
            opsHeaderMeta.leadingAnchor.constraint(greaterThanOrEqualTo: opsHeaderTitle.trailingAnchor, constant: 8),
            opsHeaderMeta.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor, constant: -10),

            opsHeaderDivider.topAnchor.constraint(greaterThanOrEqualTo: opsHeaderTitle.bottomAnchor, constant: 5),
            opsHeaderDivider.topAnchor.constraint(greaterThanOrEqualTo: opsHeaderMeta.bottomAnchor, constant: 5),
            opsHeaderDivider.topAnchor.constraint(greaterThanOrEqualTo: opsPane.topAnchor, constant: 26),
            opsDividerPreferredTop,
            opsHeaderDivider.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor),
            opsHeaderDivider.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor),
            opsHeaderDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            rollbackErrorBanner.topAnchor.constraint(equalTo: opsHeaderDivider.bottomAnchor, constant: 6),
            rollbackErrorBanner.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor, constant: 8),
            rollbackErrorBanner.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor, constant: -8),

            topToDivider,
            rightScroll.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor),
            rightScroll.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: opsPane.bottomAnchor),
        ])

        splitView.addArrangedSubview(txPane)
        splitView.addArrangedSubview(opsPane)
        timelineRoot.addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: timelineRoot.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: timelineRoot.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: timelineRoot.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: timelineRoot.bottomAnchor),
        ])
    }

    private func presentSplitLayoutMenu() {
        let menu = splitView.dividerActionMenu(forDividerAt: 0)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: splitLayoutBtn.bounds.height + 2), in: splitLayoutBtn)
    }

    public func rebuildKeyViewLoop() {
        DualHostWindowChrome.rebuildKeyViewLoop(
            window: window,
            rootView: timelineRoot,
            isEmbedded: isEmbedded,
            onEmbeddedRebuild: onKeyViewLoopNeedsRebuild
        )
    }

    public func applyTextScale() {
        DesignTokens.refreshFonts(in: timelineRoot)
        DesignTokens.refreshFonts(in: embeddedHeaderAccessoryView)
        if inlineStatusLabel.superview == nil {
            DesignTokens.refreshFonts(in: inlineStatusLabel)
        }
        if rollbackBtn.superview == nil {
            DesignTokens.refreshFonts(in: rollbackBtn)
        }
        txTable.rowHeight = DesignTokens.scaledRowHeight(38)
        opsTable.rowHeight = DesignTokens.scaledRowHeight(38)
        reloadTablesPreservingSelection()
        if txTable.numberOfRows > 0 {
            txTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<txTable.numberOfRows))
        }
        if opsTable.numberOfRows > 0 {
            opsTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<opsTable.numberOfRows))
        }
        timelineRoot.needsLayout = true
        embeddedHeaderAccessoryView.needsUpdateConstraints = true
        embeddedHeaderAccessoryView.needsLayout = true
    }

    private func reloadTablesPreservingSelection() {
        let selectedTxID = selectedRecord?.id
        let selectedTxRow = txTable.selectedRow
        let selectedOpsRow = opsTable.selectedRow

        txTable.reloadData()

        let restoredTxRow: Int?
        if let selectedTxID, let idx = records.firstIndex(where: { $0.id == selectedTxID }) {
            restoredTxRow = idx
        } else if selectedTxRow >= 0 && selectedTxRow < records.count {
            restoredTxRow = selectedTxRow
        } else {
            restoredTxRow = nil
        }

        if let restoredTxRow {
            txTable.selectRowIndexes(IndexSet(integer: restoredTxRow), byExtendingSelection: false)
        }

        updateDetail()

        if selectedOpsRow >= 0 && selectedOpsRow < opsTable.numberOfRows {
            opsTable.selectRowIndexes(IndexSet(integer: selectedOpsRow), byExtendingSelection: false)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: timelineRoot,
            footerDivider: nil,
            isEmbedded: isEmbedded,
            theme: theme
        )
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderMeta.textColor = theme.inkTertiary
        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        summaryCountLabel.textColor = theme.inkSecondary
        inlineStatusLabel.textColor = theme.inkSecondary
        emptyTxBox.applyTheme(theme)
        loadErrorView.applyTheme(theme)
        rollbackErrorBanner.applyTheme(theme)
        splitHairline.lineColor = theme.hairline
        splitLayoutBtn.needsDisplay = true
        refreshIconBtn.needsDisplay = true
        rollbackBtn.needsDisplay = true
        applyTextScale()
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.contentView?.layoutSubtreeIfNeeded()
        ensureInitialSplitPosition()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .transactionTimeline)
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .transactionTimeline)
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    @objc public func reload() {
        inlineStatusLabel.stringValue = ""
        inlineStatusLabel.isHidden = true
        dismissRollbackErrorBanner(clearInlineStatus: false)
        reloadSelecting(id: nil)
    }

    private func reloadSelecting(id: UUID?) {
        let theme = AppState.shared.resolvedTheme
        do {
            records = try journal.listTransactions(limit: 80)
            loadError = nil
        } catch {
            records = []
            loadError = UserFacingErrorCore.map(
                error,
                action: GotooL10n.text("timeline.loadError.action", defaultValue: "load operation history")
            )
        }

        if let loadError {
            emptyTxBox.isHidden = true
            loadErrorView.configure(error: loadError, theme: theme)
            loadErrorView.isHidden = false
            summaryCountLabel.stringValue = GotooL10n.text("timeline.loadError.summary", defaultValue: "Load failed")
            rollbackBtn.isHidden = true
            let loadErrorTitle = GotooL10n.text("timeline.loadError.title", defaultValue: "Unable to load history")
            let detail = loadError.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let announcementMessage = detail.isEmpty ? loadErrorTitle : "\(loadErrorTitle)：\(detail)"
            announcementService.announce(
                announcementMessage,
                priority: .high,
                channel: .transactionTimeline,
                element: announcementElement
            )
        } else {
            loadErrorView.isHidden = true
            emptyTxBox.isHidden = !records.isEmpty
            summaryCountLabel.stringValue =
                records.isEmpty
                ? GotooL10n.text("timeline.summary.empty", defaultValue: "No records")
                : GotooL10n.format("timeline.summary.batchesFormat", defaultValue: "%lld batches", Int64(records.count))
            rollbackBtn.isHidden = records.isEmpty
        }

        txTable.reloadData()
        if !records.isEmpty {
            let targetIdx = id.flatMap { tid in records.firstIndex(where: { $0.id == tid }) } ?? 0
            txTable.selectRowIndexes(IndexSet(integer: targetIdx), byExtendingSelection: false)
        }
        updateDetail()
        rebuildKeyViewLoop()
    }

    private func updateDetail() {
        if let sel = selectedRecord {
            opsHeaderTitle.stringValue = sel.title
            let countText: String
            if sel.status == .partial {
                let rolledBackCount = sel.operations.filter(\.rolledBack).count
                countText = String(
                    format: GotooL10n.text("timeline.ops.partialMeta", defaultValue: "Rolled back %d/%d items"),
                    rolledBackCount,
                    sel.operations.count
                )
            } else {
                countText = GotooL10n.format("timeline.ops.countFormat", defaultValue: "%lld items", Int64(sel.operations.count))
            }
            opsHeaderMeta.stringValue = "\(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(countText)"
            rollbackBtn.isEnabled = !isRollingBack && (sel.status == .committed || sel.status == .partial) && !sel.operations.isEmpty
        } else if let loadError {
            opsHeaderTitle.stringValue = GotooL10n.text("timeline.loadError.title", defaultValue: "Unable to load history")
            opsHeaderMeta.stringValue = loadError.message
            rollbackBtn.isEnabled = false
        } else {
            opsHeaderTitle.stringValue =
                records.isEmpty
                ? GotooL10n.text("timeline.empty.detailTitle", defaultValue: "No operation history yet")
                : GotooL10n.text("timeline.selectBatch", defaultValue: "Select a history batch")
            opsHeaderMeta.stringValue =
                records.isEmpty
                ? GotooL10n.text("timeline.empty.autoRecordHint", defaultValue: "Recorded automatically after actions")
                : GotooL10n.text("timeline.detail.selectLeftHint", defaultValue: "Select a batch on the left for details")
            rollbackBtn.isEnabled = false
        }
        opsTable.reloadData()
    }

    @objc private func performRollback() {
        guard !isRollingBack, !isConfirmingRollback, let sel = selectedRecord else { return }
        guard (sel.status == .committed || sel.status == .partial), !sel.operations.isEmpty else { return }
        Task { @MainActor [weak self] in
            await self?.confirmAndPerformRollback()
        }
    }

    private func confirmAndPerformRollback() async {
        guard !isRollingBack, !isConfirmingRollback, let sel = selectedRecord else { return }
        guard (sel.status == .committed || sel.status == .partial), !sel.operations.isEmpty else { return }

        let targetID = sel.id
        let isPartial = sel.status == .partial
        let remainingCount = sel.operations.filter { !$0.rolledBack }.count
        let operationCount = (isPartial && remainingCount > 0) ? remainingCount : sel.operations.count

        let title = String(
            format: GotooL10n.text("timeline.rollback.confirm.title", defaultValue: "Roll back \"%@\"?"),
            sel.title
        )
        let message: String
        if isPartial {
            message = String(
                format: GotooL10n.text(
                    "timeline.rollback.confirm.partialMessage",
                    defaultValue: "This will reverse %d remaining file operation(s) in \"%@\". Existing changes on disk may be moved back or overwritten."
                ),
                operationCount,
                sel.title
            )
        } else {
            message = String(
                format: GotooL10n.text(
                    "timeline.rollback.confirm.message",
                    defaultValue: "This will reverse %d file operation(s) in \"%@\". Existing changes on disk may be moved back or overwritten."
                ),
                operationCount,
                sel.title
            )
        }

        isConfirmingRollback = true
        let confirmed = await WindowSheetCoordinator.confirm(
            in: rootView.window ?? window,
            title: title,
            message: message,
            confirmTitle: GotooL10n.text("timeline.rollback.confirm.action", defaultValue: "Roll Back"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        isConfirmingRollback = false

        guard confirmed, !isRollingBack, records.contains(where: { $0.id == targetID }) else { return }
        executeRollback(for: targetID)
    }

    private func executeRollback(for targetID: UUID) {
        let journalRef = self.journal
        let customExecutor = self.rollbackExecutorForTesting
        isRollingBack = true
        rollbackBtn.isEnabled = false
        refreshIconBtn.isEnabled = false
        inlineStatusLabel.setAccessibleStatus(
            GotooL10n.text("timeline.rollback.inProgress", defaultValue: "Rolling back…"),
            priority: .low,
            channel: .transactionTimeline,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = customExecutor?(targetID) ?? journalRef.rollback(transactionID: targetID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRollingBack = false
                self.refreshIconBtn.isEnabled = true
                self.reloadSelecting(id: targetID)
                switch result {
                case .success(let msg):
                    self.applyRollbackSuccess(msg)
                case .failure(let err):
                    self.applyRollbackFailure(err.message)
                }
            }
        }
    }

    private func applyRollbackSuccess(_ message: String) {
        dismissRollbackErrorBanner(clearInlineStatus: false)
        inlineStatusLabel.setAccessibleStatus(
            message,
            priority: .medium,
            channel: .transactionTimeline,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
        onRolledBack?(message)
    }

    private func applyRollbackFailure(_ errorMessage: String) {
        let lines =
            errorMessage
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let conciseStatus: String
        if lines.count > 1 {
            conciseStatus = String(
                format: GotooL10n.text("timeline.rollback.failedCount", defaultValue: "Rollback failed (%d items)"),
                lines.count
            )
        } else {
            conciseStatus = String(
                format: GotooL10n.text("timeline.rollback.failedSingle", defaultValue: "Rollback failed: %@"),
                lines.first ?? errorMessage
            )
        }
        showRollbackErrorBanner(errorMessage: errorMessage, errorCount: max(1, lines.count))
        inlineStatusLabel.setAccessibleStatus(
            conciseStatus,
            priority: .high,
            channel: .transactionTimeline,
            service: announcementService,
            element: announcementElement,
            announcementMessage: GotooL10n.format("timeline.rollback.failedSingle", defaultValue: "Rollback failed: %@", errorMessage)
        )
        inlineStatusLabel.isHidden = false
    }

    private func showRollbackErrorBanner(errorMessage: String, errorCount: Int) {
        let theme = AppState.shared.resolvedTheme
        rollbackErrorBanner.configure(errorMessage: errorMessage, errorCount: errorCount, theme: theme)
        rollbackErrorBanner.isHidden = false
        rightScrollTopToDividerConstraint?.isActive = false
        rightScrollTopToBannerConstraint?.isActive = true
        opsPane.needsLayout = true
        rebuildKeyViewLoop()
    }

    private func dismissRollbackErrorBanner(clearInlineStatus: Bool) {
        if !rollbackErrorBanner.isHidden {
            rollbackErrorBanner.clear()
            rollbackErrorBanner.isHidden = true
            rightScrollTopToBannerConstraint?.isActive = false
            rightScrollTopToDividerConstraint?.isActive = true
            opsPane.needsLayout = true
            rebuildKeyViewLoop()
        }
        if clearInlineStatus {
            inlineStatusLabel.stringValue = ""
            inlineStatusLabel.isHidden = true
        }
    }

    private func copyRollbackError(_ text: String) {
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        inlineStatusLabel.setAccessibleStatus(
            GotooL10n.text("timeline.rollback.copied", defaultValue: "Copied rollback error details"),
            priority: .medium,
            channel: .transactionTimeline,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
    }

    internal func applyRollbackSuccessForTesting(_ message: String) {
        applyRollbackSuccess(message)
    }

    internal func applyRollbackFailureForTesting(_ errorMessage: String) {
        applyRollbackFailure(errorMessage)
    }

    internal func triggerRollbackForTesting() async {
        await confirmAndPerformRollback()
    }
}

extension TransactionTimelineWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === txTable ? records.count : (selectedRecord?.operations.count ?? 0)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = (tableView === txTable)
        rowView.focusRingInset = NSSize(width: 4, height: 2)
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        if tableView === txTable {
            guard let rec = records[safe: row] else { return nil }
            let cell = Reuse.cell(tableView, TimelineTxCell.self)
            cell.configure(
                record: rec,
                dateText: dateFormatter.string(from: rec.createdAt),
                isSelected: tableView.isRowSelected(row),
                isLastRow: row == records.count - 1,
                theme: theme
            )
            return cell
        }
        guard let sel = selectedRecord, let op = sel.operations[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, TimelineOpCell.self)
        cell.configure(
            op: op,
            transactionStatus: sel.status,
            isLastRow: row == sel.operations.count - 1,
            theme: theme
        )
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === txTable {
            let theme = AppState.shared.resolvedTheme
            txTable.enumerateAvailableRowViews { rowView, rowIdx in
                if let cell = rowView.view(atColumn: 0) as? TimelineTxCell,
                    let rec = records[safe: rowIdx]
                {
                    cell.configure(
                        record: rec,
                        dateText: dateFormatter.string(from: rec.createdAt),
                        isSelected: txTable.isRowSelected(rowIdx),
                        isLastRow: rowIdx == records.count - 1,
                        theme: theme
                    )
                }
            }
            updateDetail()
        }
    }
}

@MainActor
private final class TimelineTxCell: NSTableCellView, TextScaleResponsive {
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private let statusBadge = GotooStatusBadge(frame: .zero)
    private let divider = HairlineView(frame: .zero)

    var titleFontSizeForTesting: CGFloat? { titleLbl.font?.pointSize }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(11.5)
        titleLbl.lineBreakMode = .byTruncatingTail
        subLbl.font = DesignTokens.fontSmall(10)
        subLbl.lineBreakMode = .byTruncatingTail
        for v: NSView in [titleLbl, subLbl, statusBadge, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTextScale() {
        titleLbl.font = DesignTokens.fontMedium(11.5)
        subLbl.font = DesignTokens.fontSmall(10)
        statusBadge.applyTextScale()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let badgeSize = statusBadge.intrinsicContentSize
        let badgeW = max(44, ceil(badgeSize.width))
        let badgeH = max(17, ceil(badgeSize.height))
        statusBadge.frame = NSRect(x: w - 10 - badgeW, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let titleW = max(56, statusBadge.frame.minX - 18)
        let titleH = max(15, ceil(titleLbl.intrinsicContentSize.height))
        let subH = max(13, ceil(subLbl.intrinsicContentSize.height))
        let gap: CGFloat = 2
        let totalTextH = titleH + gap + subH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        subLbl.frame = NSRect(x: 10, y: bottomY, width: titleW, height: subH)
        titleLbl.frame = NSRect(x: 10, y: bottomY + subH + gap, width: titleW, height: titleH)
        divider.frame = NSRect(x: 10, y: 0, width: max(0, w - 20), height: 0.5)
    }

    func configure(record: TransactionRecord, dateText: String, isSelected: Bool, isLastRow: Bool, theme: ResolvedTheme) {
        applyTextScale()
        titleLbl.stringValue = record.title
        titleLbl.textColor = record.status == .rolledBack ? (isSelected ? theme.inkSecondary : theme.inkTertiary) : theme.inkPrimary
        subLbl.stringValue = "\(record.origin) · \(dateText)"
        subLbl.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        let tint: NSColor
        switch record.status {
        case .committed: tint = theme.success
        case .rolledBack: tint = theme.inkSecondary
        case .partial: tint = theme.warning
        }
        statusBadge.configure(text: record.status.displayName, tint: tint, opaqueSurface: isSelected)
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        needsLayout = true
    }
}

@MainActor
private final class TimelineOpCell: NSTableCellView, TextScaleResponsive {
    private let kindBadge = GotooStatusBadge(frame: .zero)
    private let stateBadge = GotooStatusBadge(frame: .zero)
    private let titleLbl = NSTextField(labelWithString: "")
    private let pathLbl = NSTextField(labelWithString: "")
    private let divider = HairlineView(frame: .zero)

    var stateBadgeTextForTesting: String { stateBadge.text }
    var isStateBadgeHiddenForTesting: Bool { stateBadge.isHidden }
    var titleColorForTesting: NSColor? { titleLbl.textColor }
    var pathColorForTesting: NSColor? { pathLbl.textColor }
    var titleFontSizeForTesting: CGFloat? { titleLbl.font?.pointSize }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(11.5)
        titleLbl.lineBreakMode = .byTruncatingMiddle
        pathLbl.font = DesignTokens.fontSmall(10)
        pathLbl.lineBreakMode = .byTruncatingMiddle
        stateBadge.isHidden = true
        for v: NSView in [kindBadge, titleLbl, pathLbl, stateBadge, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTextScale() {
        titleLbl.font = DesignTokens.fontMedium(11.5)
        pathLbl.font = DesignTokens.fontSmall(10)
        kindBadge.applyTextScale()
        stateBadge.applyTextScale()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let badgeSize = kindBadge.intrinsicContentSize
        let badgeW = max(52, ceil(badgeSize.width))
        let badgeH = max(17, ceil(badgeSize.height))
        kindBadge.frame = NSRect(x: 10, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let textX = kindBadge.frame.maxX + 8
        let textW: CGFloat
        if !stateBadge.isHidden {
            let stateSize = stateBadge.intrinsicContentSize
            let stateW = max(44, ceil(stateSize.width))
            let stateH = max(17, ceil(stateSize.height))
            stateBadge.frame = NSRect(x: w - 10 - stateW, y: floor((h - stateH) / 2), width: stateW, height: stateH)
            textW = max(56, stateBadge.frame.minX - textX - 8)
        } else {
            stateBadge.frame = .zero
            textW = max(72, w - textX - 10)
        }
        let titleH = max(15, ceil(titleLbl.intrinsicContentSize.height))
        let pathH = max(13, ceil(pathLbl.intrinsicContentSize.height))
        let gap: CGFloat = 2
        let totalTextH = titleH + gap + pathH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        pathLbl.frame = NSRect(x: textX, y: bottomY, width: textW, height: pathH)
        titleLbl.frame = NSRect(x: textX, y: bottomY + pathH + gap, width: textW, height: titleH)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 10), height: 0.5)
    }

    private static func shortenPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? ("~" + String(path.dropFirst(home.count))) : path
    }

    func configure(op: TransactionOpRecord, transactionStatus: TransactionStatus, isLastRow: Bool, theme: ResolvedTheme) {
        applyTextScale()
        let srcURL = op.srcPath.map { URL(fileURLWithPath: $0) }
        let dstURL = op.dstPath.map { URL(fileURLWithPath: $0) }
        let src = srcURL?.lastPathComponent ?? ""
        let dst = dstURL?.lastPathComponent ?? ""
        let tint: NSColor
        switch op.kind {
        case .createDirectory:
            tint = theme.success
            titleLbl.stringValue = dst
            pathLbl.stringValue = op.dstPath.map(Self.shortenPath) ?? ""
        case .moveToTrash:
            tint = theme.danger
            titleLbl.stringValue = src
            pathLbl.stringValue =
                op.srcPath.map(Self.shortenPath)
                ?? GotooL10n.text("timeline.op.movedToTrash", defaultValue: "Moved to Trash")
        case .rename, .move:
            tint = theme.accent
            titleLbl.stringValue = (src == dst || dst.isEmpty) ? src : "\(src) → \(dst)"
            pathLbl.stringValue = op.dstPath.map { Self.shortenPath(URL(fileURLWithPath: $0).deletingLastPathComponent().path) } ?? ""
        case .updateFinderTags, .updateFinderComment:
            tint = theme.inkSecondary
            titleLbl.stringValue = src
            pathLbl.stringValue = op.srcPath.map(Self.shortenPath) ?? ""
        }
        kindBadge.configure(text: op.kind.displayName, tint: tint)

        if op.rolledBack {
            stateBadge.configure(
                text: GotooL10n.text("timeline.op.rolledBack", defaultValue: "Rolled Back"),
                tint: theme.inkSecondary
            )
            titleLbl.textColor = theme.inkTertiary
            pathLbl.textColor = theme.inkTertiary.blendedToEnsureContrast(
                over: theme.surfaceBackground,
                minimumRatio: 4.5,
                target: theme.inkPrimary
            )
        } else if transactionStatus == .partial {
            stateBadge.configure(
                text: GotooL10n.text("timeline.op.pendingRollback", defaultValue: "Pending"),
                tint: theme.warning
            )
            titleLbl.textColor = theme.inkPrimary
            pathLbl.textColor = theme.inkTertiary
        } else {
            stateBadge.configure(text: "", tint: theme.inkSecondary)
            titleLbl.textColor = theme.inkPrimary
            pathLbl.textColor = theme.inkTertiary
        }

        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        needsLayout = true
    }
}

@MainActor
private final class TimelineErrorBannerView: NSView, TextScaleResponsive {
    var onCopy: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    private(set) var errorText: String = ""
    var scrollHeightForTesting: CGFloat { scrollHeightConstraint?.constant ?? 0 }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    let copyButton: IconToolButton
    let dismissButton: IconToolButton
    private let headerDivider = HairlineView(frame: .zero)
    private let errorTextView = NSTextView(frame: .zero)
    private let textScrollView: GotooScrollView
    private var scrollHeightConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        self.copyButton = IconToolButton(
            symbol: "doc.on.doc",
            tooltip: GotooL10n.text("timeline.rollback.copyTooltip", defaultValue: "Copy rollback error details")
        )
        self.dismissButton = IconToolButton(
            symbol: "xmark",
            tooltip: GotooL10n.text("timeline.rollback.dismissTooltip", defaultValue: "Dismiss rollback error banner")
        )
        self.textScrollView = DualHostWindowChrome.makeBorderlessScrollView(documentView: errorTextView)
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusControl
        layer?.borderWidth = DesignTokens.strokeRegular

        if let img = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = DesignTokens.fontMedium(11)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let btnSize = DesignTokens.minPointerTargetSize
        copyButton.acceptsKeyboardFocus = true
        copyButton.symbolPointSize = 10.5
        copyButton.setAccessibilityLabel(
            GotooL10n.text("timeline.rollback.copyAccessibility", defaultValue: "Copy rollback errors")
        )
        copyButton.onClick = { [weak self] in
            guard let self else { return }
            self.onCopy?(self.errorText)
        }
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        dismissButton.acceptsKeyboardFocus = true
        dismissButton.symbolPointSize = 10.5
        dismissButton.setAccessibilityLabel(
            GotooL10n.text("timeline.rollback.dismissAccessibility", defaultValue: "Dismiss rollback errors")
        )
        dismissButton.onClick = { [weak self] in
            self?.onDismiss?()
        }
        dismissButton.translatesAutoresizingMaskIntoConstraints = false

        headerDivider.translatesAutoresizingMaskIntoConstraints = false

        errorTextView.isEditable = false
        errorTextView.isSelectable = true
        errorTextView.drawsBackground = false
        errorTextView.font = DesignTokens.fontMonoDigits(10.5)
        errorTextView.textContainerInset = NSSize(width: 4, height: 4)
        errorTextView.isHorizontallyResizable = false
        errorTextView.isVerticallyResizable = true
        errorTextView.autoresizingMask = [.width]
        errorTextView.textContainer?.widthTracksTextView = true
        errorTextView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        errorTextView.setAccessibilityLabel(
            GotooL10n.text("timeline.rollback.errorDetailAccessibility", defaultValue: "Rollback error details")
        )

        for v: NSView in [iconView, titleLabel, copyButton, dismissButton, headerDivider, textScrollView] {
            addSubview(v)
        }

        let heightConstraint = textScrollView.heightAnchor.constraint(equalToConstant: 28)
        scrollHeightConstraint = heightConstraint
        let copyButtonPreferredTop = copyButton.topAnchor.constraint(equalTo: topAnchor, constant: 2)
        copyButtonPreferredTop.priority = .defaultHigh
        let headerDividerPreferredTop = headerDivider.topAnchor.constraint(equalTo: dismissButton.bottomAnchor, constant: 2)
        headerDividerPreferredTop.priority = .defaultHigh

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 3),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -6),

            copyButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 2),
            copyButtonPreferredTop,
            copyButton.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -2),
            copyButton.widthAnchor.constraint(equalToConstant: btnSize),
            copyButton.heightAnchor.constraint(equalToConstant: btnSize),

            dismissButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            dismissButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 2),
            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            dismissButton.widthAnchor.constraint(equalToConstant: btnSize),
            dismissButton.heightAnchor.constraint(equalToConstant: btnSize),

            headerDivider.topAnchor.constraint(greaterThanOrEqualTo: dismissButton.bottomAnchor, constant: 2),
            headerDivider.topAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor, constant: 3),
            headerDividerPreferredTop,
            headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            textScrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: 2),
            textScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            textScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            textScrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            heightConstraint,
        ])
    }

    func applyTextScale() {
        titleLabel.font = DesignTokens.fontMedium(11)
        errorTextView.font = DesignTokens.fontMonoDigits(10.5)
        updateScrollHeight()
        needsLayout = true
    }

    private func updateScrollHeight() {
        let font = errorTextView.font ?? DesignTokens.fontMonoDigits(10.5)
        let lineHeight = GotooScaledSheetLayout.singleLineHeight(for: font, minimum: 16, extraPadding: 2)
        let minHeight = DesignTokens.scaledDimension(24)
        let maxHeight = DesignTokens.scaledDimension(68)
        let verticalPadding = DesignTokens.scaledDimension(8)
        let lineCount = max(1, errorText.components(separatedBy: .newlines).count)
        let targetHeight = min(maxHeight, max(minHeight, CGFloat(lineCount) * lineHeight + verticalPadding))
        scrollHeightConstraint?.constant = targetHeight
    }

    func configure(errorMessage: String, errorCount: Int, theme: ResolvedTheme) {
        errorText = errorMessage
        if errorCount > 1 {
            titleLabel.stringValue = String(
                format: GotooL10n.text("timeline.rollback.bannerTitleCount", defaultValue: "Rollback failed (%d items)"),
                errorCount
            )
        } else {
            titleLabel.stringValue = GotooL10n.text("timeline.rollback.bannerTitle", defaultValue: "Rollback failed")
        }
        errorTextView.string = errorMessage
        applyTextScale()
        applyTheme(theme)
        needsLayout = true
    }

    func clear() {
        errorText = ""
        errorTextView.string = ""
        titleLabel.stringValue = ""
    }

    func applyTheme(_ theme: ResolvedTheme) {
        let tintBg = theme.danger.scalingAlpha(by: theme.isDark ? 0.18 : 0.10)
        let titleInk = theme.danger.blendedToEnsureContrast(
            over: tintBg.composited(over: theme.surfaceRaised),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        layer?.backgroundColor = tintBg.cgColor
        layer?.borderColor = theme.danger.scalingAlpha(by: theme.isIncreasedContrast ? 0.65 : 0.35).cgColor
        iconView.contentTintColor = theme.danger
        titleLabel.textColor = titleInk
        headerDivider.lineColor = theme.danger.scalingAlpha(by: 0.22)
        errorTextView.textColor = theme.inkPrimary
        copyButton.needsDisplay = true
        dismissButton.needsDisplay = true
    }
}

@MainActor
private final class TimelineLoadErrorView: NSView, TextScaleResponsive {
    var onRetry: (() -> Void)?
    private(set) var detailText: String = ""

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    let retryButton: GotooPillButton

    override init(frame frameRect: NSRect) {
        self.retryButton = GotooPillButton(
            title: GotooL10n.text("timeline.loadError.retry", defaultValue: "Retry"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text("timeline.loadError.retryTooltip", defaultValue: "Reload operation history")
        )
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        if let img = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 18, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = DesignTokens.fontMedium(11.5)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = DesignTokens.fontSmall(10.5)
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        retryButton.font = DesignTokens.fontMicro(10.5)
        retryButton.cornerRadius = DesignTokens.radiusControl
        retryButton.horizontalPadding = 8
        retryButton.verticalPadding = 3
        retryButton.symbolPointSize = 9.5
        retryButton.target = self
        retryButton.action = #selector(handleRetry)
        retryButton.setAccessibilityRole(.button)
        retryButton.setAccessibilityLabel(
            GotooL10n.text("timeline.loadError.retryAccessibility", defaultValue: "Retry loading operation history")
        )
        retryButton.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [iconView, titleLabel, detailLabel, retryButton] {
            addSubview(v)
        }

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor),

            retryButton.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 8),
            retryButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTargetSize),
            retryButton.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func applyTextScale() {
        titleLabel.font = DesignTokens.fontMedium(11.5)
        detailLabel.font = DesignTokens.fontSmall(10.5)
        retryButton.font = DesignTokens.fontMicro(10.5)
        retryButton.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func configure(error: UserFacingError, theme: ResolvedTheme) {
        titleLabel.stringValue = GotooL10n.text("timeline.loadError.title", defaultValue: "Unable to load history")
        detailText = error.message
        detailLabel.stringValue = error.message
        applyTextScale()
        applyTheme(theme)
        needsLayout = true
    }

    func applyTheme(_ theme: ResolvedTheme) {
        iconView.contentTintColor = theme.danger
        titleLabel.textColor = theme.inkPrimary
        detailLabel.textColor = theme.inkSecondary
        retryButton.needsDisplay = true
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}

extension TransactionTimelineWindowController: NSSplitViewDelegate {
    private var minLeftPaneWidth: CGFloat { 144 }
    private var minRightPaneWidth: CGFloat { 172 }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        minLeftPaneWidth
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.bounds.width
        let maxLeft = total - splitView.dividerThickness - minRightPaneWidth
        return max(minLeftPaneWidth, maxLeft)
    }
}
