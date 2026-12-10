import AppKit
import GotooAI

/// 自然语言「智能收件箱（Auto-Inbox）」窗口：待审变更收件箱 + 自然语言声明式规则管理器。
@MainActor
public final class AutoInboxRulesWindowController: NSWindowController, NSWindowDelegate {

    private let engine: AutoInboxEngine
    public var onProposePlan: ((AIActionPlan) -> Void)?
    public var onProposePendingPlan: ((AIActionPlan, [UUID]) -> Void)?
    public var onPendingChanged: (() -> Void)?
    public var onUserDidMove: (() -> Void)?

    private var pendingItems: [PendingInboxItem] = []
    private var rules: [WatchRule] = []
    private var activeTabIndex: Int = 0

    private let tabSeg = GotooSegmentedPill(titles: ["待审收件箱", "自动监控规则"])
    private let scanNowBtn = GotooPillButton(title: "立即扫描规则", symbol: "magnifyingglass", style: .neutral)
    private let statusLabel = NSTextField(labelWithString: "")

    // Tab 0: Pending Inbox
    private let pendingContainer = NSView(frame: .zero)
    private let pendingCard = GotooCardView(frame: .zero)
    private let pendingTable = NSTableView(frame: .zero)
    private let approveAllBtn = GotooPillButton(title: "全部送入 Ghost-Diff 审批", style: .accent)
    private let dismissAllBtn = GotooPillButton(title: "清空待审", style: .neutral)

    // Tab 1: Natural Language Rules
    private let rulesContainer = NSView(frame: .zero)
    private let rulesCard = GotooCardView(frame: .zero)
    private let promptField = GotooCapsuleTextField(frame: .zero)
    private let execModePop = GotooPopUpButton(frame: .zero)
    private let addRuleBtn = GotooPillButton(title: "编译并添加", style: .accent)
    private let astPreviewLbl = NSTextField(labelWithString: "输入一句自然语言即可编译为低功耗确定性过滤规则")
    private let rulesTable = NSTableView(frame: .zero)

    public init(engine: AutoInboxEngine) {
        self.engine = engine
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 510),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "AI 智能收件箱与自动规则 (Auto-Inbox)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 400)
        super.init(window: window)
        window.delegate = self
        buildUI()
        reloadData()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.windowBackground.cgColor

        tabSeg.selectedIndex = 0
        tabSeg.onSelect = { [weak self] idx in
            self?.switchTab(idx)
        }

        scanNowBtn.controlSize = .small
        scanNowBtn.target = self
        scanNowBtn.action = #selector(scanAllNow)

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkSecondary

        for v: NSView in [tabSeg, scanNowBtn, pendingContainer, rulesContainer, statusLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        buildPendingTab(theme: theme)
        buildRulesTab(theme: theme)
        rulesContainer.isHidden = true

        NSLayoutConstraint.activate([
            tabSeg.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabSeg.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

            scanNowBtn.centerYAnchor.constraint(equalTo: tabSeg.centerYAnchor),
            scanNowBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            pendingContainer.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            pendingContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            pendingContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            pendingContainer.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -10),

            rulesContainer.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            rulesContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            rulesContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            rulesContainer.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -10),

            statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
    }

    private func buildPendingTab(theme: ResolvedTheme) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pending"))
        col.width = 710
        col.resizingMask = .autoresizingMask
        pendingTable.addTableColumn(col)
        pendingTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        pendingTable.headerView = nil
        pendingTable.backgroundColor = .clear
        pendingTable.rowHeight = 46
        pendingTable.selectionHighlightStyle = .none
        pendingTable.dataSource = self
        pendingTable.delegate = self

        let scroll = GotooScrollView(frame: .zero)
        scroll.documentView = pendingTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pendingCard.contentContainer.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: pendingCard.contentContainer.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: pendingCard.contentContainer.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: pendingCard.contentContainer.trailingAnchor, constant: -2),
            scroll.bottomAnchor.constraint(equalTo: pendingCard.contentContainer.bottomAnchor, constant: -4),
        ])

        approveAllBtn.target = self
        approveAllBtn.action = #selector(approveAllPending)

        dismissAllBtn.target = self
        dismissAllBtn.action = #selector(clearAllPending)

        for v: NSView in [pendingCard, approveAllBtn, dismissAllBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pendingContainer.addSubview(v)
        }
        NSLayoutConstraint.activate([
            pendingCard.topAnchor.constraint(equalTo: pendingContainer.topAnchor),
            pendingCard.leadingAnchor.constraint(equalTo: pendingContainer.leadingAnchor),
            pendingCard.trailingAnchor.constraint(equalTo: pendingContainer.trailingAnchor),
            pendingCard.bottomAnchor.constraint(equalTo: approveAllBtn.topAnchor, constant: -10),

            approveAllBtn.bottomAnchor.constraint(equalTo: pendingContainer.bottomAnchor),
            approveAllBtn.trailingAnchor.constraint(equalTo: pendingContainer.trailingAnchor),
            dismissAllBtn.centerYAnchor.constraint(equalTo: approveAllBtn.centerYAnchor),
            dismissAllBtn.trailingAnchor.constraint(equalTo: approveAllBtn.leadingAnchor, constant: -8),
        ])
    }

    private func buildRulesTab(theme: ResolvedTheme) {
        promptField.placeholderString = "例：下载目录出现 PDF 发票时按年份归档到 ~/Documents/Finance/{YYYY}"
        promptField.font = DesignTokens.fontBody(12.5)
        promptField.onTextChanged = { [weak self] _ in
            self?.promptTextChanged()
        }

        execModePop.setItems(RuleExecutionMode.allCases.map(\.rawValue), selectedIndex: 0)

        addRuleBtn.controlSize = .small
        addRuleBtn.target = self
        addRuleBtn.action = #selector(addRuleClicked)

        astPreviewLbl.font = DesignTokens.fontSmall(11)
        astPreviewLbl.textColor = theme.inkTertiary

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rule"))
        col.width = 710
        col.resizingMask = .autoresizingMask
        rulesTable.addTableColumn(col)
        rulesTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        rulesTable.headerView = nil
        rulesTable.backgroundColor = .clear
        rulesTable.rowHeight = 52
        rulesTable.selectionHighlightStyle = .none
        rulesTable.dataSource = self
        rulesTable.delegate = self

        let scroll = GotooScrollView(frame: .zero)
        scroll.documentView = rulesTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        rulesCard.contentContainer.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: rulesCard.contentContainer.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: rulesCard.contentContainer.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: rulesCard.contentContainer.trailingAnchor, constant: -2),
            scroll.bottomAnchor.constraint(equalTo: rulesCard.contentContainer.bottomAnchor, constant: -4),
        ])

        for v: NSView in [promptField, execModePop, addRuleBtn, astPreviewLbl, rulesCard] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rulesContainer.addSubview(v)
        }

        NSLayoutConstraint.activate([
            promptField.topAnchor.constraint(equalTo: rulesContainer.topAnchor),
            promptField.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            promptField.trailingAnchor.constraint(equalTo: execModePop.leadingAnchor, constant: -8),
            promptField.heightAnchor.constraint(equalToConstant: 28),

            execModePop.centerYAnchor.constraint(equalTo: promptField.centerYAnchor),
            execModePop.trailingAnchor.constraint(equalTo: addRuleBtn.leadingAnchor, constant: -8),
            execModePop.widthAnchor.constraint(equalToConstant: 145),
            execModePop.heightAnchor.constraint(equalToConstant: 26),

            addRuleBtn.centerYAnchor.constraint(equalTo: promptField.centerYAnchor),
            addRuleBtn.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),

            astPreviewLbl.topAnchor.constraint(equalTo: promptField.bottomAnchor, constant: 6),
            astPreviewLbl.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            astPreviewLbl.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),

            rulesCard.topAnchor.constraint(equalTo: astPreviewLbl.bottomAnchor, constant: 8),
            rulesCard.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            rulesCard.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesCard.bottomAnchor.constraint(equalTo: rulesContainer.bottomAnchor),
        ])
    }

    public func switchTab(_ idx: Int) {
        activeTabIndex = idx
        tabSeg.selectedIndex = idx
        pendingContainer.isHidden = (idx != 0)
        rulesContainer.isHidden = (idx != 1)
    }

    public func reloadData() {
        pendingItems = (try? engine.listPendingItems()) ?? []
        rules = (try? engine.listRules()) ?? []
        pendingTable.reloadData()
        rulesTable.reloadData()
        tabSeg.setTitle("待审收件箱 (\(pendingItems.count))", at: 0)
        approveAllBtn.isEnabled = !pendingItems.isEmpty
        dismissAllBtn.isEnabled = !pendingItems.isEmpty
        statusLabel.stringValue = "共 \(rules.count) 条监控规则 · \(pendingItems.count) 项待审批"
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    @objc private func promptTextChanged() {
        let theme = AppState.shared.resolvedTheme
        let p = promptField.stringValue
        guard !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            astPreviewLbl.textColor = theme.inkTertiary
            astPreviewLbl.stringValue = "输入一句自然语言即可编译为低功耗确定性过滤规则"
            return
        }
        let compiled = WatchRuleCompiler.compile(prompt: p)
        astPreviewLbl.textColor = theme.accent
        astPreviewLbl.stringValue = "AST 预览：" + WatchRuleCompiler.describeAST(compiled.ast)
    }

    @objc private func addRuleClicked() {
        let prompt = promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        let mode = RuleExecutionMode(rawValue: execModePop.titleOfSelectedItem ?? "") ?? .reviewFirst
        let rule = WatchRuleCompiler.compile(
            prompt: prompt,
            defaultWatchDirectory: AppState.shared.activePane?.currentURL,
            executionMode: mode
        )
        _ = try? engine.saveRule(rule)
        promptField.stringValue = ""
        astPreviewLbl.textColor = AppState.shared.resolvedTheme.accent
        astPreviewLbl.stringValue = "已编译规则：\(WatchRuleCompiler.describeAST(rule.ast))"
        reloadData()
    }

    @objc private func scanAllNow() {
        scanNowBtn.isEnabled = false
        statusLabel.stringValue = "正在按 AST 确定性规则扫描监听目录…"
        Task { [weak self] in
            guard let self else { return }
            let enabledRules = self.rules.filter(\.isEnabled)
            for rule in enabledRules {
                let res = await self.engine.evaluateRule(rule)
                for autoPlan in res.autoPlans {
                    _ = AIPlanExecutor.execute(
                        plan: autoPlan,
                        journal: AppState.shared.aiCoordinator.journal,
                        settings: AppState.shared.settings.ai
                    )
                }
            }
            await MainActor.run {
                self.scanNowBtn.isEnabled = true
                self.reloadData()
                self.onPendingChanged?()
            }
        }
    }

    @objc private func approveAllPending() {
        guard !pendingItems.isEmpty else { return }
        let ops = pendingItems.flatMap { $0.proposedPlan.operations }
        let itemIDs = pendingItems.map(\.id)
        let combined = AIActionPlan(
            origin: .autoInbox(ruleName: "收件箱批量审批"),
            title: "智能收件箱批量审批（\(pendingItems.count) 项）",
            summary: "汇总所有命中待审规则的文件归档建议",
            providerName: "AutoInbox 引擎",
            operations: ops
        )
        close()
        if let onProposePendingPlan {
            onProposePendingPlan(combined, itemIDs)
        } else {
            onProposePlan?(combined)
        }
    }

    @objc private func clearAllPending() {
        try? engine.dismissAllPending()
        reloadData()
        onPendingChanged?()
    }

    @objc private func approveSinglePending(_ sender: NSButton) {
        guard let item = pendingItems[safe: sender.tag] else { return }
        if let onProposePendingPlan {
            onProposePendingPlan(item.proposedPlan, [item.id])
        } else {
            onProposePlan?(item.proposedPlan)
        }
    }

    @objc private func deleteRuleRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        try? engine.deleteRule(id: rule.id)
        reloadData()
        onPendingChanged?()
    }

    @objc private func toggleRuleRow(_ sender: GotooToggleSwitch) {
        guard let rule = rules[safe: sender.tag] else { return }
        try? engine.toggleRule(id: rule.id, enabled: sender.isOn)
        reloadData()
    }
}

extension AutoInboxRulesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === pendingTable ? pendingItems.count : rules.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        if tableView === pendingTable {
            guard let item = pendingItems[safe: row] else { return nil }
            let cell = Reuse.cell(tableView, InboxPendingCell.self)
            cell.configure(item: item, row: row, isLastRow: row == pendingItems.count - 1, target: self, approveAction: #selector(approveSinglePending(_:)), theme: theme)
            return cell
        }
        guard let rule = rules[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, InboxRuleCell.self)
        cell.configure(
            rule: rule,
            astSummary: WatchRuleCompiler.describeAST(rule.ast),
            row: row,
            isLastRow: row == rules.count - 1,
            target: self,
            toggleAction: #selector(toggleRuleRow(_:)),
            deleteAction: #selector(deleteRuleRow(_:)),
            theme: theme
        )
        return cell
    }
}

@MainActor
private final class InboxPendingCell: NSTableCellView {
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private let reviewBtn = GotooPillButton(title: "审阅 Diff", style: .accent)
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12.5)
        titleLbl.lineBreakMode = .byTruncatingMiddle
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.lineBreakMode = .byTruncatingTail
        reviewBtn.controlSize = .small
        for v: NSView in [titleLbl, subLbl, reviewBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        reviewBtn.frame = NSRect(x: w - 88, y: 12, width: 74, height: 22)
        titleLbl.frame = NSRect(x: 14, y: 24, width: max(80, w - 110), height: 17)
        subLbl.frame = NSRect(x: 14, y: 5, width: max(80, w - 110), height: 15)
        divider.frame = NSRect(x: 14, y: 0, width: max(0, w - 28), height: 0.5)
    }

    func configure(item: PendingInboxItem, row: Int, isLastRow: Bool, target: AnyObject?, approveAction: Selector, theme: ResolvedTheme) {
        titleLbl.stringValue = item.matchedURL.lastPathComponent
        titleLbl.textColor = theme.inkPrimary
        subLbl.stringValue = "规则「\(item.ruleName)」· \(item.proposedPlan.summary)"
        subLbl.textColor = theme.inkSecondary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        reviewBtn.tag = row
        reviewBtn.target = target
        reviewBtn.action = approveAction
        needsLayout = true
    }
}

@MainActor
private final class InboxRuleCell: NSTableCellView {
    private let toggle = GotooToggleSwitch(isOn: false)
    private let titleLbl = NSTextField(labelWithString: "")
    private let modeBadge = GotooStatusBadge(frame: .zero)
    private let astLbl = NSTextField(labelWithString: "")
    private let deleteBtn = GotooPillButton(title: "删除", style: .destructive)
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12.5)
        titleLbl.lineBreakMode = .byTruncatingTail
        astLbl.font = DesignTokens.fontSmall(10.5)
        astLbl.lineBreakMode = .byTruncatingTail
        deleteBtn.controlSize = .small
        for v: NSView in [toggle, titleLbl, modeBadge, astLbl, deleteBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        toggle.frame = NSRect(x: 14, y: 16, width: 34, height: 19)
        deleteBtn.frame = NSRect(x: w - 70, y: 15, width: 56, height: 22)
        titleLbl.frame = NSRect(x: 56, y: 27, width: max(80, w - 134), height: 17)
        let badgeW = max(56, modeBadge.intrinsicContentSize.width)
        modeBadge.frame = NSRect(x: 56, y: 5, width: badgeW, height: 17)
        let astX = modeBadge.frame.maxX + 6
        astLbl.frame = NSRect(x: astX, y: 6, width: max(60, deleteBtn.frame.minX - astX - 8), height: 15)
        divider.frame = NSRect(x: 56, y: 0, width: max(0, w - 70), height: 0.5)
    }

    func configure(
        rule: WatchRule,
        astSummary: String,
        row: Int,
        isLastRow: Bool,
        target: AnyObject?,
        toggleAction: Selector,
        deleteAction: Selector,
        theme: ResolvedTheme
    ) {
        toggle.isOn = rule.isEnabled
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction

        titleLbl.stringValue = rule.naturalPrompt
        titleLbl.textColor = rule.isEnabled ? theme.inkPrimary : theme.inkTertiary

        let modeTint = (rule.executionMode == .reviewFirst) ? theme.warning : theme.accent
        modeBadge.configure(text: rule.executionMode.rawValue, tint: modeTint)
        astLbl.stringValue = astSummary.replacingOccurrences(of: " · →", with: " →")
        astLbl.textColor = theme.inkSecondary

        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)

        deleteBtn.tag = row
        deleteBtn.target = target
        deleteBtn.action = deleteAction
        needsLayout = true
    }
}
