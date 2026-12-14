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

@MainActor
private final class TimelineEmptyOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 工作区操作时间轴（Transaction Journal）：跨会话持久记录每次 AI / 手动文件变更批次，支持整批时间旅行撤回。
@MainActor
public final class TransactionTimelineWindowController: NSWindowController {

    private let journal: TransactionJournal
    public let isEmbedded: Bool
    private let timelineRoot = TimelineRootView(frame: .zero)
    public var rootView: NSView { timelineRoot }
    public let embeddedHeaderAccessoryView = NSView(frame: .zero)
    public var onRolledBack: ((String) -> Void)?
    public var onRequestClose: (() -> Void)?
    private var records: [TransactionRecord] = []
    private var hasInitializedSplitPosition = false
    private var selectedRecord: TransactionRecord? {
        let row = txTable.selectedRow
        return records[safe: row]
    }

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded && txCard.superview == nil }
    internal var splitViewForTesting: GotooCanvasSplitView { splitView }

    private let splitView: GotooCanvasSplitView
    private let txPane = NSView(frame: .zero)
    private let opsPane = NSView(frame: .zero)
    private let splitHairline = HairlineView(frame: .zero)
    private let txCard = GotooCardView(frame: .zero)
    private let opsCard = GotooCardView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    private let txTable = NSTableView(frame: .zero)
    private let opsTable = NSTableView(frame: .zero)
    private let emptyTxBox = TimelineEmptyOverlayView(frame: .zero)
    private let emptyTxIcon = NSImageView()
    private let emptyTxTitle = NSTextField(labelWithString: "暂无事务记录")
    private let emptyTxSub = NSTextField(labelWithString: "AI 整理或批量文件操作将自动记录于此")
    private let opsHeaderTitle = NSTextField(labelWithString: "选择一个事务批次")
    private let opsHeaderMeta = NSTextField(labelWithString: "")
    private let opsHeaderDivider = HairlineView(frame: .zero)
    private let summaryCountLabel = GotooCenteredLabel(string: "")
    private let inlineStatusLabel = GotooCenteredLabel(string: "", alignment: .right)
    private let statusLabel = NSTextField(labelWithString: "")
    private let refreshBtn = GotooPillButton(title: "刷新", symbol: "arrow.clockwise", style: .neutral)
    private let refreshIconBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "重新加载持久化事务日志")
    private let rollbackBtn = GotooPillButton(title: "回滚此批次", symbol: "arrow.uturn.backward", style: .destructive)

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    public init(journal: TransactionJournal, embedded: Bool = false) {
        self.journal = journal
        self.isEmbedded = embedded
        self.splitView = GotooCanvasSplitView(frame: .zero, dividerThickness: embedded ? 1 : 8)
        if embedded {
            super.init(window: nil)
        } else {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 500),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "操作时间轴（时间旅行撤销）"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 640, height: 380)
            window.contentView = timelineRoot
            super.init(window: window)
        }
        timelineRoot.onLayout = { [weak self] in
            self?.ensureInitialSplitPosition()
        }
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func ensureInitialSplitPosition() {
        let w = splitView.bounds.width
        guard !hasInitializedSplitPosition, w > 340 else { return }
        hasInitializedSplitPosition = true
        let target =
            isEmbedded
            ? min(260, max(156, round(w * 0.35)))
            : 280
        splitView.setPosition(target, ofDividerAt: 0)
    }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        if let window {
            window.appearance = theme.appearance
            window.titlebarAppearsTransparent = true
            window.backgroundColor = theme.windowBackground
        }
        timelineRoot.wantsLayer = true
        timelineRoot.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor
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
        txTable.rowHeight = isEmbedded ? 38 : 50
        txTable.dataSource = self
        txTable.delegate = self

        let leftScroll = GotooScrollView(frame: .zero)
        leftScroll.documentView = txTable
        leftScroll.hasVerticalScroller = true
        leftScroll.drawsBackground = false
        leftScroll.borderType = .noBorder
        leftScroll.translatesAutoresizingMaskIntoConstraints = false

        if let img = NSImage(systemSymbolName: "clock.arrow.2.circlepath", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: isEmbedded ? 18 : 20, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            emptyTxIcon.image = styled
        }
        emptyTxIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyTxTitle.font = DesignTokens.fontMedium(isEmbedded ? 11.5 : 12)
        emptyTxTitle.alignment = .center
        emptyTxSub.font = DesignTokens.fontSmall(10.5)
        emptyTxSub.alignment = .center
        emptyTxSub.lineBreakMode = .byTruncatingTail
        emptyTxBox.isHidden = true
        emptyTxBox.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [emptyTxIcon, emptyTxTitle, emptyTxSub] {
            v.translatesAutoresizingMaskIntoConstraints = false
            emptyTxBox.addSubview(v)
        }
        let iconSz: CGFloat = isEmbedded ? 20 : 24
        NSLayoutConstraint.activate([
            emptyTxIcon.topAnchor.constraint(equalTo: emptyTxBox.topAnchor),
            emptyTxIcon.centerXAnchor.constraint(equalTo: emptyTxBox.centerXAnchor),
            emptyTxIcon.widthAnchor.constraint(equalToConstant: iconSz),
            emptyTxIcon.heightAnchor.constraint(equalToConstant: iconSz),
            emptyTxTitle.topAnchor.constraint(equalTo: emptyTxIcon.bottomAnchor, constant: 4),
            emptyTxTitle.centerXAnchor.constraint(equalTo: emptyTxBox.centerXAnchor),
            emptyTxSub.topAnchor.constraint(equalTo: emptyTxTitle.bottomAnchor, constant: 2),
            emptyTxSub.leadingAnchor.constraint(equalTo: emptyTxBox.leadingAnchor),
            emptyTxSub.trailingAnchor.constraint(equalTo: emptyTxBox.trailingAnchor),
            emptyTxSub.bottomAnchor.constraint(equalTo: emptyTxBox.bottomAnchor),
        ])

        let rightCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("op"))
        rightCol.width = 430
        rightCol.resizingMask = .autoresizingMask
        opsTable.addTableColumn(rightCol)
        opsTable.style = .plain
        opsTable.intercellSpacing = .zero
        opsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        opsTable.headerView = nil
        opsTable.backgroundColor = .clear
        opsTable.rowHeight = isEmbedded ? 38 : 50
        opsTable.selectionHighlightStyle = .none
        opsTable.dataSource = self
        opsTable.delegate = self

        let rightScroll = GotooScrollView(frame: .zero)
        rightScroll.documentView = opsTable
        rightScroll.hasVerticalScroller = true
        rightScroll.drawsBackground = false
        rightScroll.borderType = .noBorder
        rightScroll.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderTitle.font = DesignTokens.fontTitle(isEmbedded ? 11.5 : 13.5)
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderTitle.lineBreakMode = .byTruncatingTail
        opsHeaderTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        opsHeaderTitle.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderMeta.font = DesignTokens.fontSmall(10.5)
        opsHeaderMeta.textColor = isEmbedded ? theme.inkTertiary : theme.inkSecondary
        opsHeaderMeta.lineBreakMode = .byTruncatingTail
        opsHeaderMeta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        opsHeaderMeta.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        opsHeaderDivider.translatesAutoresizingMaskIntoConstraints = false

        rollbackBtn.toolTip = "按逆序安全撤销选中批次中的所有文件变更"
        rollbackBtn.target = self
        rollbackBtn.action = #selector(performRollback)

        if isEmbedded {
            buildEmbeddedUI(leftScroll: leftScroll, rightScroll: rightScroll, theme: theme)
        } else {
            buildStandaloneUI(leftScroll: leftScroll, rightScroll: rightScroll, theme: theme)
        }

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

        refreshIconBtn.symbolPointSize = 11
        refreshIconBtn.onClick = { [weak self] in
            self?.reload()
        }
        refreshIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            refreshIconBtn.widthAnchor.constraint(equalToConstant: 22),
            refreshIconBtn.heightAnchor.constraint(equalToConstant: 22),
        ])

        rollbackBtn.title = "回滚"
        rollbackBtn.font = DesignTokens.fontMicro(10.5)
        rollbackBtn.cornerRadius = 5
        rollbackBtn.horizontalPadding = 7
        rollbackBtn.verticalPadding = 2
        rollbackBtn.symbolPointSize = 9.5
        rollbackBtn.isHidden = true
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false
        rollbackBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let rightStack = NSStackView(views: [inlineStatusLabel, refreshIconBtn, rollbackBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 4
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

    private func buildStandaloneUI(leftScroll: GotooScrollView, rightScroll: GotooScrollView, theme: ResolvedTheme) {
        txCard.showsShadow = false
        txCard.translatesAutoresizingMaskIntoConstraints = false
        txCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        txCard.contentContainer.addSubview(leftScroll)
        txCard.contentContainer.addSubview(emptyTxBox)
        NSLayoutConstraint.activate([
            leftScroll.topAnchor.constraint(equalTo: txCard.contentContainer.topAnchor, constant: 4),
            leftScroll.leadingAnchor.constraint(equalTo: txCard.contentContainer.leadingAnchor, constant: 2),
            leftScroll.trailingAnchor.constraint(equalTo: txCard.contentContainer.trailingAnchor, constant: -2),
            leftScroll.bottomAnchor.constraint(equalTo: txCard.contentContainer.bottomAnchor, constant: -4),

            emptyTxBox.centerXAnchor.constraint(equalTo: txCard.contentContainer.centerXAnchor),
            emptyTxBox.centerYAnchor.constraint(equalTo: txCard.contentContainer.centerYAnchor),
            emptyTxBox.leadingAnchor.constraint(greaterThanOrEqualTo: txCard.contentContainer.leadingAnchor, constant: 10),
            emptyTxBox.trailingAnchor.constraint(lessThanOrEqualTo: txCard.contentContainer.trailingAnchor, constant: -10),
        ])

        opsCard.showsShadow = false
        opsCard.translatesAutoresizingMaskIntoConstraints = false
        opsCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        let oc = opsCard.contentContainer
        for v: NSView in [opsHeaderTitle, opsHeaderMeta, opsHeaderDivider, rightScroll] {
            oc.addSubview(v)
        }
        NSLayoutConstraint.activate([
            opsHeaderTitle.topAnchor.constraint(equalTo: oc.topAnchor, constant: 12),
            opsHeaderTitle.leadingAnchor.constraint(equalTo: oc.leadingAnchor, constant: 14),
            opsHeaderTitle.trailingAnchor.constraint(equalTo: oc.trailingAnchor, constant: -14),

            opsHeaderMeta.topAnchor.constraint(equalTo: opsHeaderTitle.bottomAnchor, constant: 2),
            opsHeaderMeta.leadingAnchor.constraint(equalTo: oc.leadingAnchor, constant: 14),
            opsHeaderMeta.trailingAnchor.constraint(equalTo: oc.trailingAnchor, constant: -14),

            opsHeaderDivider.topAnchor.constraint(equalTo: opsHeaderMeta.bottomAnchor, constant: 10),
            opsHeaderDivider.leadingAnchor.constraint(equalTo: oc.leadingAnchor),
            opsHeaderDivider.trailingAnchor.constraint(equalTo: oc.trailingAnchor),
            opsHeaderDivider.heightAnchor.constraint(equalToConstant: 0.5),

            rightScroll.topAnchor.constraint(equalTo: opsHeaderDivider.bottomAnchor, constant: 4),
            rightScroll.leadingAnchor.constraint(equalTo: oc.leadingAnchor, constant: 2),
            rightScroll.trailingAnchor.constraint(equalTo: oc.trailingAnchor, constant: -2),
            rightScroll.bottomAnchor.constraint(equalTo: oc.bottomAnchor, constant: -4),
        ])

        splitView.addArrangedSubview(txCard)
        splitView.addArrangedSubview(opsCard)

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkTertiary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        refreshBtn.toolTip = "重新加载持久化事务日志"
        refreshBtn.target = self
        refreshBtn.action = #selector(reload)
        refreshBtn.translatesAutoresizingMaskIntoConstraints = false
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [splitView, footerDivider, statusLabel, refreshBtn, rollbackBtn] {
            timelineRoot.addSubview(v)
        }

        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: timelineRoot.topAnchor, constant: 14),
            splitView.leadingAnchor.constraint(equalTo: timelineRoot.leadingAnchor, constant: 14),
            splitView.trailingAnchor.constraint(equalTo: timelineRoot.trailingAnchor, constant: -14),
            splitView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            footerDivider.leadingAnchor.constraint(equalTo: timelineRoot.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: timelineRoot.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: rollbackBtn.topAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            statusLabel.centerYAnchor.constraint(equalTo: rollbackBtn.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: timelineRoot.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshBtn.leadingAnchor, constant: -8),

            rollbackBtn.bottomAnchor.constraint(equalTo: timelineRoot.bottomAnchor, constant: -14),
            rollbackBtn.trailingAnchor.constraint(equalTo: timelineRoot.trailingAnchor, constant: -14),
            refreshBtn.centerYAnchor.constraint(equalTo: rollbackBtn.centerYAnchor),
            refreshBtn.trailingAnchor.constraint(equalTo: rollbackBtn.leadingAnchor, constant: -8),
        ])
        rebuildKeyViewLoop()
    }

    public func rebuildKeyViewLoop() {
        guard !isEmbedded, let window else { return }
        GotooKeyViewLoop.rebuild(in: window, orderedRoots: [timelineRoot])
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        if let window {
            window.appearance = theme.appearance
            window.backgroundColor = theme.windowBackground
        }
        timelineRoot.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderMeta.textColor = theme.inkTertiary
        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        statusLabel.textColor = theme.inkTertiary
        summaryCountLabel.textColor = theme.inkSecondary
        inlineStatusLabel.textColor = theme.inkSecondary
        emptyTxIcon.contentTintColor = theme.inkTertiary
        emptyTxTitle.textColor = theme.inkSecondary
        emptyTxSub.textColor = theme.inkTertiary
        if isEmbedded {
            splitHairline.lineColor = theme.hairline
            refreshIconBtn.needsDisplay = true
        } else {
            txCard.applyTheme()
            opsCard.applyTheme()
            refreshBtn.needsDisplay = true
        }
        rollbackBtn.needsDisplay = true
        txTable.reloadData()
        opsTable.reloadData()
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.contentView?.layoutSubtreeIfNeeded()
        ensureInitialSplitPosition()
    }

    public override func cancelOperation(_ sender: Any?) {
        if isEmbedded {
            onRequestClose?()
        } else {
            close()
        }
    }

    @objc public func reload() {
        inlineStatusLabel.stringValue = ""
        inlineStatusLabel.isHidden = true
        reloadSelecting(id: nil)
    }

    private func reloadSelecting(id: UUID?) {
        records = (try? journal.listTransactions(limit: 80)) ?? []
        emptyTxBox.isHidden = !records.isEmpty
        if isEmbedded {
            summaryCountLabel.stringValue = records.isEmpty ? "暂无记录" : "\(records.count) 批次"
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
            if isEmbedded {
                opsHeaderMeta.stringValue = "\(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(sel.operations.count) 项"
            } else {
                opsHeaderMeta.stringValue =
                    "\(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(sel.status.displayName) · \(sel.operations.count) 项变更"
                statusLabel.stringValue = "该批次包含 \(sel.operations.count) 条文件级记录"
            }
            rollbackBtn.isEnabled = (sel.status == .committed || sel.status == .partial) && !sel.operations.isEmpty
        } else {
            opsHeaderTitle.stringValue = records.isEmpty ? "暂无已持久化事务记录" : "选择一个事务批次"
            opsHeaderMeta.stringValue = records.isEmpty ? "操作后自动记录" : "点击左侧查看明细"
            rollbackBtn.isEnabled = false
            statusLabel.stringValue = records.isEmpty ? "尚无事务日志" : ""
        }
        opsTable.reloadData()
    }

    @objc private func performRollback() {
        guard let sel = selectedRecord else { return }
        let targetID = sel.id
        let journalRef = self.journal
        rollbackBtn.isEnabled = false
        refreshBtn.isEnabled = false
        refreshIconBtn.isEnabled = false
        if isEmbedded {
            inlineStatusLabel.stringValue = "正在回滚…"
            inlineStatusLabel.isHidden = false
        } else {
            statusLabel.stringValue = "正在按事务日志回滚文件…"
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = journalRef.rollback(transactionID: targetID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshBtn.isEnabled = true
                self.refreshIconBtn.isEnabled = true
                self.reloadSelecting(id: targetID)
                switch result {
                case .success(let msg):
                    if self.isEmbedded {
                        self.inlineStatusLabel.stringValue = msg
                        self.inlineStatusLabel.isHidden = false
                    } else {
                        self.statusLabel.stringValue = msg
                    }
                    self.onRolledBack?(msg)
                case .failure(let err):
                    if self.isEmbedded {
                        self.inlineStatusLabel.stringValue = "回滚异常：\(err.message)"
                        self.inlineStatusLabel.isHidden = false
                    } else {
                        self.statusLabel.stringValue = "回滚遇到异常：\(err.message)"
                    }
                }
            }
        }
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
        let badgeW = max(44, statusBadge.intrinsicContentSize.width)
        statusBadge.frame = NSRect(x: w - 10 - badgeW, y: floor((h - 17) / 2), width: badgeW, height: 17)
        let titleW = max(56, statusBadge.frame.minX - 18)
        titleLbl.frame = NSRect(x: 10, y: floor(h * 0.52), width: titleW, height: 15)
        subLbl.frame = NSRect(x: 10, y: 5, width: titleW, height: 13)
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
        let badgeW = max(52, kindBadge.intrinsicContentSize.width)
        kindBadge.frame = NSRect(x: 10, y: floor((h - 17) / 2), width: badgeW, height: 17)
        let textX = kindBadge.frame.maxX + 8
        let textW = max(72, w - textX - 10)
        titleLbl.frame = NSRect(x: textX, y: floor(h * 0.52), width: textW, height: 15)
        pathLbl.frame = NSRect(x: textX, y: 5, width: textW, height: 13)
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
        let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
        path.fill()
    }
}

extension TransactionTimelineWindowController: NSSplitViewDelegate {
    private var minLeftPaneWidth: CGFloat { isEmbedded ? 144 : 240 }
    private var minRightPaneWidth: CGFloat { isEmbedded ? 172 : 360 }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        minLeftPaneWidth
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.bounds.width
        let maxLeft = total - splitView.dividerThickness - minRightPaneWidth
        return max(minLeftPaneWidth, maxLeft)
    }
}
