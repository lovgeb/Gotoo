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
    public var announcementService: AccessibilityAnnouncementService = .shared
    private var records: [TransactionRecord] = []
    private var hasInitializedSplitPosition = false
    private var announcementElement: Any { window ?? rootView.window ?? rootView }
    private var selectedRecord: TransactionRecord? {
        let row = txTable.selectedRow
        return records[safe: row]
    }

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded }
    internal var splitViewForTesting: GotooCanvasSplitView { splitView }
    internal var splitLayoutButtonForTesting: IconToolButton { splitLayoutBtn }
    public func splitLayoutMenuForTesting() -> NSMenu { splitView.dividerActionMenu(forDividerAt: 0) }

    private let splitView: GotooCanvasSplitView
    private let txPane = NSView(frame: .zero)
    private let opsPane = NSView(frame: .zero)
    private let splitHairline = HairlineView(frame: .zero)
    private let txTable = NSTableView(frame: .zero)
    private let opsTable = NSTableView(frame: .zero)
    private let emptyTxBox: PanelEmptyOverlayView
    private let opsHeaderTitle = NSTextField(labelWithString: "选择一个事务批次")
    private let opsHeaderMeta = NSTextField(labelWithString: "")
    private let opsHeaderDivider = HairlineView(frame: .zero)
    private let summaryCountLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let inlineStatusLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let splitLayoutBtn = IconToolButton(symbol: "rectangle.split.2x1", tooltip: "调整分栏比例")
    private let refreshIconBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "重新加载持久化事务日志")
    private let rollbackBtn = GotooPillButton(title: "回滚", symbol: "arrow.uturn.backward", style: .destructive)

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
            title: "暂无事务记录",
            subtitle: "AI 整理或批量文件操作将自动记录于此",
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
        GotooAccessibilityHelpers.labelTable(txTable, label: "文件变更批次列表")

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
        GotooAccessibilityHelpers.labelTable(opsTable, label: "批次操作明细列表")

        let rightScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: opsTable)

        opsHeaderTitle.font = DesignTokens.fontTitle(11.5)
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderTitle.lineBreakMode = .byTruncatingTail
        opsHeaderTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        opsHeaderTitle.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderMeta.font = DesignTokens.fontSmall(10.5)
        opsHeaderMeta.textColor = theme.inkTertiary
        opsHeaderMeta.lineBreakMode = .byTruncatingTail
        opsHeaderMeta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        opsHeaderMeta.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        opsHeaderDivider.translatesAutoresizingMaskIntoConstraints = false

        rollbackBtn.toolTip = "按逆序安全撤销选中批次中的所有文件变更"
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
        inlineStatusLabel.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let btnSize = DesignTokens.minPointerTargetSize

        splitLayoutBtn.acceptsKeyboardFocus = true
        splitLayoutBtn.symbolPointSize = 11.5
        splitLayoutBtn.setAccessibilityLabel("调整分栏比例")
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
        refreshIconBtn.onClick = { [weak self] in
            self?.reload()
        }
        refreshIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            refreshIconBtn.widthAnchor.constraint(equalToConstant: btnSize),
            refreshIconBtn.heightAnchor.constraint(equalToConstant: btnSize),
        ])

        rollbackBtn.title = "回滚"
        rollbackBtn.font = DesignTokens.fontMicro(10.5)
        rollbackBtn.cornerRadius = DesignTokens.radiusControl
        rollbackBtn.horizontalPadding = 7
        rollbackBtn.verticalPadding = 2
        rollbackBtn.symbolPointSize = 9.5
        rollbackBtn.isHidden = true
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false
        rollbackBtn.heightAnchor.constraint(equalToConstant: btnSize).isActive = true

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
            summaryCountLabel.heightAnchor.constraint(equalToConstant: 22),

            rightStack.trailingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: summaryCountLabel.trailingAnchor, constant: 6),
        ])

        // 2. Edge-to-edge split panes
        txPane.translatesAutoresizingMaskIntoConstraints = false
        txPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 144).isActive = true
        txPane.addSubview(leftScroll)
        txPane.addSubview(emptyTxBox)
        NSLayoutConstraint.activate([
            leftScroll.topAnchor.constraint(equalTo: txPane.topAnchor),
            leftScroll.leadingAnchor.constraint(equalTo: txPane.leadingAnchor),
            leftScroll.trailingAnchor.constraint(equalTo: txPane.trailingAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: txPane.bottomAnchor),

            emptyTxBox.centerXAnchor.constraint(equalTo: txPane.centerXAnchor),
            emptyTxBox.centerYAnchor.constraint(equalTo: txPane.centerYAnchor),
            emptyTxBox.leadingAnchor.constraint(greaterThanOrEqualTo: txPane.leadingAnchor, constant: 10),
            emptyTxBox.trailingAnchor.constraint(lessThanOrEqualTo: txPane.trailingAnchor, constant: -10),
        ])

        opsPane.translatesAutoresizingMaskIntoConstraints = false
        opsPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 172).isActive = true
        splitHairline.translatesAutoresizingMaskIntoConstraints = false
        opsHeaderMeta.alignment = .right
        for v: NSView in [splitHairline, opsHeaderTitle, opsHeaderMeta, opsHeaderDivider, rightScroll] {
            opsPane.addSubview(v)
        }
        NSLayoutConstraint.activate([
            splitHairline.topAnchor.constraint(equalTo: opsPane.topAnchor),
            splitHairline.bottomAnchor.constraint(equalTo: opsPane.bottomAnchor),
            splitHairline.leadingAnchor.constraint(equalTo: opsPane.leadingAnchor),
            splitHairline.widthAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            opsHeaderTitle.topAnchor.constraint(equalTo: opsPane.topAnchor, constant: 5),
            opsHeaderTitle.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor, constant: 10),
            opsHeaderTitle.heightAnchor.constraint(equalToConstant: 16),

            opsHeaderMeta.centerYAnchor.constraint(equalTo: opsHeaderTitle.centerYAnchor),
            opsHeaderMeta.leadingAnchor.constraint(greaterThanOrEqualTo: opsHeaderTitle.trailingAnchor, constant: 8),
            opsHeaderMeta.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor, constant: -10),

            opsHeaderDivider.topAnchor.constraint(equalTo: opsPane.topAnchor, constant: 26),
            opsHeaderDivider.leadingAnchor.constraint(equalTo: splitHairline.trailingAnchor),
            opsHeaderDivider.trailingAnchor.constraint(equalTo: opsPane.trailingAnchor),
            opsHeaderDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            rightScroll.topAnchor.constraint(equalTo: opsHeaderDivider.bottomAnchor),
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
        DualHostWindowChrome.rebuildKeyViewLoop(window: window, rootView: timelineRoot, isEmbedded: isEmbedded)
    }

    public func applyTextScale() {
        txTable.rowHeight = DesignTokens.scaledRowHeight(38)
        opsTable.rowHeight = DesignTokens.scaledRowHeight(38)
        if txTable.numberOfRows > 0 {
            txTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<txTable.numberOfRows))
        }
        if opsTable.numberOfRows > 0 {
            opsTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<opsTable.numberOfRows))
        }
        txTable.reloadData()
        opsTable.reloadData()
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
        reloadSelecting(id: nil)
    }

    private func reloadSelecting(id: UUID?) {
        records = (try? journal.listTransactions(limit: 80)) ?? []
        emptyTxBox.isHidden = !records.isEmpty
        summaryCountLabel.stringValue = records.isEmpty ? "暂无记录" : "\(records.count) 批次"
        rollbackBtn.isHidden = records.isEmpty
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
            opsHeaderMeta.stringValue = "\(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(sel.operations.count) 项"
            rollbackBtn.isEnabled = (sel.status == .committed || sel.status == .partial) && !sel.operations.isEmpty
        } else {
            opsHeaderTitle.stringValue = records.isEmpty ? "暂无已持久化事务记录" : "选择一个事务批次"
            opsHeaderMeta.stringValue = records.isEmpty ? "操作后自动记录" : "点击左侧查看明细"
            rollbackBtn.isEnabled = false
        }
        opsTable.reloadData()
    }

    @objc private func performRollback() {
        guard let sel = selectedRecord else { return }
        let targetID = sel.id
        let journalRef = self.journal
        rollbackBtn.isEnabled = false
        refreshIconBtn.isEnabled = false
        inlineStatusLabel.setAccessibleStatus(
            "正在回滚…",
            priority: .low,
            channel: .transactionTimeline,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = journalRef.rollback(transactionID: targetID)
            DispatchQueue.main.async {
                guard let self else { return }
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
        inlineStatusLabel.setAccessibleStatus(
            "回滚异常：\(errorMessage)",
            priority: .high,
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
}

extension TransactionTimelineWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === txTable ? records.count : (selectedRecord?.operations.count ?? 0)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        TimelineRowView()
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
        guard let ops = selectedRecord?.operations, let op = ops[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, TimelineOpCell.self)
        cell.configure(op: op, isLastRow: row == ops.count - 1, theme: theme)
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
private final class TimelineTxCell: NSTableCellView {
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private let statusBadge = GotooStatusBadge(frame: .zero)
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(11.5)
        titleLbl.lineBreakMode = .byTruncatingTail
        subLbl.font = DesignTokens.fontSmall(10)
        subLbl.lineBreakMode = .byTruncatingTail
        for v: NSView in [titleLbl, subLbl, statusBadge, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
private final class TimelineOpCell: NSTableCellView {
    private let kindBadge = GotooStatusBadge(frame: .zero)
    private let titleLbl = NSTextField(labelWithString: "")
    private let pathLbl = NSTextField(labelWithString: "")
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(11.5)
        titleLbl.lineBreakMode = .byTruncatingMiddle
        pathLbl.font = DesignTokens.fontSmall(10)
        pathLbl.lineBreakMode = .byTruncatingMiddle
        for v: NSView in [kindBadge, titleLbl, pathLbl, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let badgeSize = kindBadge.intrinsicContentSize
        let badgeW = max(52, ceil(badgeSize.width))
        let badgeH = max(17, ceil(badgeSize.height))
        kindBadge.frame = NSRect(x: 10, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let textX = kindBadge.frame.maxX + 8
        let textW = max(72, w - textX - 10)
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

    func configure(op: TransactionOpRecord, isLastRow: Bool, theme: ResolvedTheme) {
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
            pathLbl.stringValue = op.srcPath.map(Self.shortenPath) ?? "已移入废纸篓"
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
        titleLbl.textColor = theme.inkPrimary
        pathLbl.textColor = theme.inkTertiary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        needsLayout = true
    }
}

@MainActor
private final class TimelineRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 4, dy: 2)
        theme.rowSelected.setFill()
        let path = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        path.fill()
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
