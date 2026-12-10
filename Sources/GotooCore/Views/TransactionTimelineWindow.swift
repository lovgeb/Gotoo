import AppKit
import GotooAI

/// 工作区操作时间轴（Transaction Journal）：跨会话持久记录每次 AI / 手动文件变更批次，支持整批时间旅行撤回。
@MainActor
public final class TransactionTimelineWindowController: NSWindowController {

    private let journal: TransactionJournal
    public var onRolledBack: ((String) -> Void)?

    private var records: [TransactionRecord] = []
    private var selectedRecord: TransactionRecord? {
        let row = txTable.selectedRow
        return records[safe: row]
    }

    private let splitView = GotooCanvasSplitView(frame: .zero, dividerThickness: 8)
    private let txCard = GotooCardView(frame: .zero)
    private let opsCard = GotooCardView(frame: .zero)
    private let txTable = NSTableView(frame: .zero)
    private let opsTable = NSTableView(frame: .zero)
    private let opsHeaderTitle = NSTextField(labelWithString: "选择一个事务批次查看变更明细")
    private let opsHeaderMeta = NSTextField(labelWithString: "")
    private let opsHeaderDivider = HairlineView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")
    private let refreshBtn = GotooPillButton(title: "刷新", symbol: "arrow.clockwise", style: .neutral)
    private let rollbackBtn = GotooPillButton(title: "回滚此批次", symbol: "arrow.uturn.backward", style: .destructive)

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    public init(journal: TransactionJournal) {
        self.journal = journal
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "操作时间轴（时间旅行撤销）"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 380)
        super.init(window: window)
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.windowBackground.cgColor

        splitView.isVertical = true
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let leftCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tx"))
        leftCol.width = 300
        leftCol.resizingMask = .autoresizingMask
        txTable.addTableColumn(leftCol)
        txTable.style = .plain
        txTable.intercellSpacing = .zero
        txTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        txTable.headerView = nil
        txTable.backgroundColor = .clear
        txTable.rowHeight = 46
        txTable.dataSource = self
        txTable.delegate = self

        let leftScroll = GotooScrollView(frame: .zero)
        leftScroll.documentView = txTable
        leftScroll.hasVerticalScroller = true
        leftScroll.drawsBackground = false
        leftScroll.borderType = .noBorder
        leftScroll.translatesAutoresizingMaskIntoConstraints = false

        txCard.translatesAutoresizingMaskIntoConstraints = false
        txCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        txCard.contentContainer.addSubview(leftScroll)
        NSLayoutConstraint.activate([
            leftScroll.topAnchor.constraint(equalTo: txCard.contentContainer.topAnchor, constant: 4),
            leftScroll.leadingAnchor.constraint(equalTo: txCard.contentContainer.leadingAnchor, constant: 2),
            leftScroll.trailingAnchor.constraint(equalTo: txCard.contentContainer.trailingAnchor, constant: -2),
            leftScroll.bottomAnchor.constraint(equalTo: txCard.contentContainer.bottomAnchor, constant: -4),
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
        opsTable.rowHeight = 46
        opsTable.selectionHighlightStyle = .none
        opsTable.dataSource = self
        opsTable.delegate = self

        let rightScroll = GotooScrollView(frame: .zero)
        rightScroll.documentView = opsTable
        rightScroll.hasVerticalScroller = true
        rightScroll.drawsBackground = false
        rightScroll.borderType = .noBorder
        rightScroll.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderTitle.font = DesignTokens.fontTitle(13.5)
        opsHeaderTitle.textColor = theme.inkPrimary
        opsHeaderTitle.lineBreakMode = .byTruncatingTail
        opsHeaderTitle.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderMeta.font = DesignTokens.fontSmall(11)
        opsHeaderMeta.textColor = theme.inkSecondary
        opsHeaderMeta.lineBreakMode = .byTruncatingTail
        opsHeaderMeta.translatesAutoresizingMaskIntoConstraints = false

        opsHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        opsHeaderDivider.translatesAutoresizingMaskIntoConstraints = false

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
        statusLabel.textColor = theme.inkSecondary
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        refreshBtn.target = self
        refreshBtn.action = #selector(reload)
        refreshBtn.translatesAutoresizingMaskIntoConstraints = false

        rollbackBtn.target = self
        rollbackBtn.action = #selector(performRollback)
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [splitView, statusLabel, refreshBtn, rollbackBtn] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            splitView.bottomAnchor.constraint(equalTo: rollbackBtn.topAnchor, constant: -12),

            statusLabel.centerYAnchor.constraint(equalTo: rollbackBtn.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),

            rollbackBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            rollbackBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            refreshBtn.centerYAnchor.constraint(equalTo: rollbackBtn.centerYAnchor),
            refreshBtn.trailingAnchor.constraint(equalTo: rollbackBtn.leadingAnchor, constant: -8),
        ])

        root.layoutSubtreeIfNeeded()
        splitView.setPosition(280, ofDividerAt: 0)
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.contentView?.layoutSubtreeIfNeeded()
        splitView.setPosition(280, ofDividerAt: 0)
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    @objc public func reload() {
        reloadSelecting(id: nil)
    }

    private func reloadSelecting(id: UUID?) {
        records = (try? journal.listTransactions(limit: 80)) ?? []
        txTable.reloadData()
        if !records.isEmpty {
            let targetIdx = id.flatMap { tid in records.firstIndex(where: { $0.id == tid }) } ?? 0
            txTable.selectRowIndexes(IndexSet(integer: targetIdx), byExtendingSelection: false)
        }
        updateDetail()
    }

    private func updateDetail() {
        if let sel = selectedRecord {
            opsHeaderTitle.stringValue = sel.title
            opsHeaderMeta.stringValue = "\(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(sel.status.displayName) · \(sel.operations.count) 项变更"
            rollbackBtn.isEnabled = (sel.status == .committed || sel.status == .partial) && !sel.operations.isEmpty
            statusLabel.stringValue = "该批次包含 \(sel.operations.count) 条文件级记录"
        } else {
            opsHeaderTitle.stringValue = records.isEmpty ? "暂无已持久化事务记录" : "选择一个事务批次"
            opsHeaderMeta.stringValue = records.isEmpty ? "AI 整理或手动批操作后自动记录" : "在左侧点击批次查看每条操作明细"
            rollbackBtn.isEnabled = false
            statusLabel.stringValue = ""
        }
        opsTable.reloadData()
    }

    @objc private func performRollback() {
        guard let sel = selectedRecord else { return }
        let targetID = sel.id
        let journalRef = self.journal
        rollbackBtn.isEnabled = false
        refreshBtn.isEnabled = false
        statusLabel.stringValue = "正在按事务日志回滚文件…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = journalRef.rollback(transactionID: targetID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshBtn.isEnabled = true
                self.reloadSelecting(id: targetID)
                switch result {
                case .success(let msg):
                    self.statusLabel.stringValue = msg
                    self.onRolledBack?(msg)
                case .failure(let err):
                    self.statusLabel.stringValue = "回滚遇到异常：\(err.message)"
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
            cell.configure(record: rec, dateText: dateFormatter.string(from: rec.createdAt), isLastRow: row == records.count - 1, theme: theme)
            return cell
        }
        guard let ops = selectedRecord?.operations, let op = ops[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, TimelineOpCell.self)
        cell.configure(op: op, isLastRow: row == ops.count - 1, theme: theme)
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === txTable {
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
        titleLbl.font = DesignTokens.fontMedium(12.5)
        titleLbl.lineBreakMode = .byTruncatingTail
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.lineBreakMode = .byTruncatingTail
        for v: NSView in [titleLbl, subLbl, statusBadge, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let badgeW = max(46, statusBadge.intrinsicContentSize.width)
        statusBadge.frame = NSRect(x: w - 14 - badgeW, y: 21, width: badgeW, height: 18)
        let titleW = max(60, statusBadge.frame.minX - 22)
        titleLbl.frame = NSRect(x: 14, y: 23, width: titleW, height: 16)
        subLbl.frame = NSRect(x: 14, y: 5, width: max(60, w - 28), height: 14)
        divider.frame = NSRect(x: 14, y: 0, width: max(0, w - 28), height: 0.5)
    }

    func configure(record: TransactionRecord, dateText: String, isLastRow: Bool, theme: ResolvedTheme) {
        titleLbl.stringValue = record.title
        titleLbl.textColor = record.status == .rolledBack ? theme.inkTertiary : theme.inkPrimary
        subLbl.stringValue = "\(record.origin) · \(dateText)"
        subLbl.textColor = record.status == .rolledBack ? theme.inkTertiary : theme.inkSecondary
        let tint: NSColor
        switch record.status {
        case .committed: tint = theme.success
        case .rolledBack: tint = theme.inkSecondary
        case .partial: tint = theme.warning
        }
        statusBadge.configure(text: record.status.displayName, tint: tint)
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
        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.lineBreakMode = .byTruncatingMiddle
        pathLbl.font = DesignTokens.fontSmall(10.5)
        pathLbl.lineBreakMode = .byTruncatingMiddle
        for v: NSView in [kindBadge, titleLbl, pathLbl, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let badgeW = max(56, kindBadge.intrinsicContentSize.width)
        kindBadge.frame = NSRect(x: 12, y: 14, width: badgeW, height: 18)
        let textX = kindBadge.frame.maxX + 10
        let textW = max(80, w - textX - 12)
        titleLbl.frame = NSRect(x: textX, y: 23, width: textW, height: 16)
        pathLbl.frame = NSRect(x: textX, y: 6, width: textW, height: 14)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: 0.5)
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
        pathLbl.textColor = theme.inkSecondary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        needsLayout = true
    }
}

@MainActor
private final class TimelineRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 6, dy: 2)
        theme.rowSelected.setFill()
        let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
        path.fill()
    }
}
