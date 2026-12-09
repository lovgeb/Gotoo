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
    private let detailHeader = NSTextField(labelWithString: "选择一个事务批次查看变更明细")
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
        txTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        txTable.headerView = nil
        txTable.backgroundColor = .clear
        txTable.rowHeight = 46
        txTable.dataSource = self
        txTable.delegate = self

        let leftScroll = NSScrollView(frame: .zero)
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
        opsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        opsTable.headerView = nil
        opsTable.backgroundColor = .clear
        opsTable.rowHeight = 36
        opsTable.selectionHighlightStyle = .none
        opsTable.dataSource = self
        opsTable.delegate = self

        let rightScroll = NSScrollView(frame: .zero)
        rightScroll.documentView = opsTable
        rightScroll.hasVerticalScroller = true
        rightScroll.drawsBackground = false
        rightScroll.borderType = .noBorder
        rightScroll.translatesAutoresizingMaskIntoConstraints = false

        opsCard.translatesAutoresizingMaskIntoConstraints = false
        opsCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        opsCard.contentContainer.addSubview(rightScroll)
        NSLayoutConstraint.activate([
            rightScroll.topAnchor.constraint(equalTo: opsCard.contentContainer.topAnchor, constant: 4),
            rightScroll.leadingAnchor.constraint(equalTo: opsCard.contentContainer.leadingAnchor, constant: 2),
            rightScroll.trailingAnchor.constraint(equalTo: opsCard.contentContainer.trailingAnchor, constant: -2),
            rightScroll.bottomAnchor.constraint(equalTo: opsCard.contentContainer.bottomAnchor, constant: -4),
        ])

        splitView.addArrangedSubview(txCard)
        splitView.addArrangedSubview(opsCard)

        detailHeader.font = DesignTokens.fontMedium(13)
        detailHeader.textColor = theme.inkPrimary
        detailHeader.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkSecondary
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        refreshBtn.target = self
        refreshBtn.action = #selector(reload)
        refreshBtn.translatesAutoresizingMaskIntoConstraints = false

        rollbackBtn.target = self
        rollbackBtn.action = #selector(performRollback)
        rollbackBtn.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [detailHeader, splitView, statusLabel, refreshBtn, rollbackBtn] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            detailHeader.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            detailHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            detailHeader.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            splitView.topAnchor.constraint(equalTo: detailHeader.bottomAnchor, constant: 8),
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
            detailHeader.stringValue = "\(sel.title) · \(sel.origin) · \(dateFormatter.string(from: sel.createdAt)) · \(sel.status.displayName)"
            rollbackBtn.isEnabled = (sel.status == .committed || sel.status == .partial) && !sel.operations.isEmpty
            statusLabel.stringValue = "该批次包含 \(sel.operations.count) 条文件级记录"
        } else {
            detailHeader.stringValue = records.isEmpty ? "暂无已持久化事务记录（AI 整理或手动批操作后自动记录）" : "选择一个事务批次"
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
            cell.configure(record: rec, dateText: dateFormatter.string(from: rec.createdAt), theme: theme)
            return cell
        }
        guard let op = selectedRecord?.operations[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, TimelineOpCell.self)
        cell.configure(op: op, theme: theme)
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

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12.5)
        titleLbl.lineBreakMode = .byTruncatingTail
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.lineBreakMode = .byTruncatingTail
        addSubview(titleLbl)
        addSubview(subLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        titleLbl.frame = NSRect(x: 10, y: 23, width: max(60, bounds.width - 20), height: 16)
        subLbl.frame = NSRect(x: 10, y: 5, width: max(60, bounds.width - 20), height: 14)
    }

    func configure(record: TransactionRecord, dateText: String, theme: ResolvedTheme) {
        titleLbl.stringValue = record.title
        titleLbl.textColor = record.status == .rolledBack ? theme.inkTertiary : theme.inkPrimary
        subLbl.stringValue = "\(record.status.displayName) · \(record.origin) · \(dateText)"
        subLbl.textColor = record.status == .rolledBack ? theme.inkTertiary : theme.inkSecondary
        needsLayout = true
    }
}

@MainActor
private final class TimelineOpCell: NSTableCellView {
    private let lineLbl = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        lineLbl.font = DesignTokens.fontSmall(11.5)
        lineLbl.lineBreakMode = .byTruncatingMiddle
        addSubview(lineLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        lineLbl.frame = NSRect(x: 10, y: 9, width: max(60, bounds.width - 20), height: 18)
    }

    func configure(op: TransactionOpRecord, theme: ResolvedTheme) {
        let src = op.srcPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let dst = op.dstPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        switch op.kind {
        case .createDirectory:
            lineLbl.stringValue = "[新建目录] \(dst)"
        case .moveToTrash:
            lineLbl.stringValue = "[废纸篓] \(src)"
        case .rename, .move:
            lineLbl.stringValue = "[\(op.kind.displayName)] \(src) → \(dst)"
        case .updateFinderTags, .updateFinderComment:
            lineLbl.stringValue = "[\(op.kind.displayName)] \(src)"
        }
        lineLbl.textColor = theme.inkPrimary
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
