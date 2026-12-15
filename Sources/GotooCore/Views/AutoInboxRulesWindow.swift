import AppKit
import GotooAI

/// 自然语言「智能收件箱（Auto-Inbox）」窗口：待审变更收件箱 + 自然语言声明式规则管理器。
@MainActor
public final class AutoInboxRulesWindowController: NSWindowController, NSWindowDelegate {

    private let engine: AutoInboxEngine
    public let isEmbedded: Bool
    public let rootView = NSView(frame: .zero)
    public let embeddedHeaderAccessoryView = NSView(frame: .zero)
    public var onProposePlan: ((AIActionPlan) -> Void)?
    public var onProposePendingPlan: ((AIActionPlan, [UUID]) -> Void)?
    public var onPendingChanged: (() -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var onRequestClose: (() -> Void)?
    private var pendingItems: [PendingInboxItem] = []
    private var rules: [WatchRule] = []
    private var activeTabIndex: Int = 0
    private var hasCompiledMessage = false

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded }

    private let tabSeg = GotooSegmentedPill(titles: ["待审", "规则"])
    private let scanNowIconBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "立即按已启用的 AST 规则扫描监听目录")
    private let dismissAllIconBtn = IconToolButton(symbol: "trash", tooltip: "清空待审建议（不会删除原文件）")
    private let inlineStatusLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontSmall(10.5), alignment: .right)

    // Tab 0: Pending Inbox
    private let pendingContainer = NSView(frame: .zero)
    private let pendingTable = NSTableView(frame: .zero)
    private let emptyPendingBox: PanelEmptyOverlayView
    private let approveAllBtn = GotooPillButton(title: "审阅 Diff", style: .accent)

    // Tab 1: Natural Language Rules
    private let rulesContainer = NSView(frame: .zero)
    private let rulesInputStrip = BackgroundView(frame: .zero)
    private let rulesInputHairline = HairlineView(frame: .zero)
    private let astPreviewStrip = BackgroundView(frame: .zero)
    private let astPreviewHairline = HairlineView(frame: .zero)
    private let promptField = GotooCapsuleTextField(frame: .zero)
    private let execModePop = GotooPopUpButton(frame: .zero)
    private let addRuleBtn = GotooPillButton(title: "编译并添加", style: .accent)
    private let astPreviewLbl = NSTextField(labelWithString: "输入一句自然语言即可编译为低功耗确定性过滤规则")
    private let rulesTable = NSTableView(frame: .zero)
    private let emptyRulesBox = NSView(frame: .zero)
    private let emptyRulesIcon = NSImageView()
    private let emptyRulesTitle = NSTextField(labelWithString: "尚未添加自动监控规则")
    private let presetInvoiceBtn = GotooPillButton(title: "PDF 发票按年份归档", symbol: "sparkles", style: .neutral)
    private let presetInstallerBtn = GotooPillButton(title: "清理 30 天前安装包", symbol: "sparkles", style: .neutral)

    private var embeddedRulesScrollTopToAstConstraint: NSLayoutConstraint?
    private var embeddedRulesScrollTopToInputConstraint: NSLayoutConstraint?

    public init(engine: AutoInboxEngine, embedded: Bool = true) {
        _ = embedded
        self.engine = engine
        self.isEmbedded = true
        self.emptyPendingBox = PanelEmptyOverlayView(
            symbolName: "tray",
            title: "暂无待审归档建议",
            subtitle: "点击顶部扫描图标，或切到「规则」新建自然语言规则",
            symbolPointSize: 18,
            iconBoxSize: 22,
            titleFontSize: 11.5
        )
        super.init(window: nil)
        buildUI()
        reloadData()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.configureInitialChrome(
            window: window,
            rootView: rootView,
            isEmbedded: isEmbedded,
            theme: theme
        )

        tabSeg.selectedIndex = 0
        tabSeg.onSelect = { [weak self] idx in
            self?.switchTab(idx)
        }

        buildEmbeddedUI(theme: theme)
        applyTheme()
    }

    private func buildEmbeddedUI(theme: ResolvedTheme) {
        // 1. Unified single-header accessory bar
        tabSeg.configure(items: [
            GotooSegmentedPill.Item(title: "待审", tooltip: "查看自动匹配待审建议"),
            GotooSegmentedPill.Item(title: "规则", tooltip: "管理自然语言自动监控规则"),
        ])
        tabSeg.setContentHuggingPriority(.required, for: .horizontal)
        tabSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        tabSeg.translatesAutoresizingMaskIntoConstraints = false

        inlineStatusLabel.font = DesignTokens.fontSmall(10.5)
        inlineStatusLabel.textColor = theme.inkTertiary
        inlineStatusLabel.lineBreakMode = .byTruncatingTail
        inlineStatusLabel.isHidden = true
        inlineStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inlineStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        inlineStatusLabel.heightAnchor.constraint(equalToConstant: 22).isActive = true

        scanNowIconBtn.symbolPointSize = 11
        scanNowIconBtn.onClick = { [weak self] in
            self?.scanAllNow()
        }
        scanNowIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scanNowIconBtn.widthAnchor.constraint(equalToConstant: 22),
            scanNowIconBtn.heightAnchor.constraint(equalToConstant: 22),
        ])

        dismissAllIconBtn.symbolPointSize = 10.5
        dismissAllIconBtn.isHidden = true
        dismissAllIconBtn.onClick = { [weak self] in
            self?.clearAllPending()
        }
        dismissAllIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dismissAllIconBtn.widthAnchor.constraint(equalToConstant: 22),
            dismissAllIconBtn.heightAnchor.constraint(equalToConstant: 22),
        ])

        approveAllBtn.title = "审阅 Diff"
        approveAllBtn.symbolName = "checkmark.circle"
        approveAllBtn.font = DesignTokens.fontMicro(10.5)
        approveAllBtn.cornerRadius = 5
        approveAllBtn.horizontalPadding = 7
        approveAllBtn.verticalPadding = 2
        approveAllBtn.symbolPointSize = 10
        approveAllBtn.toolTip = "将所有待审建议汇总送入 Ghost-Diff 预览确认"
        approveAllBtn.isHidden = true
        approveAllBtn.target = self
        approveAllBtn.action = #selector(approveAllPending)
        approveAllBtn.translatesAutoresizingMaskIntoConstraints = false
        approveAllBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let rightStack = NSStackView(views: [inlineStatusLabel, scanNowIconBtn, dismissAllIconBtn, approveAllBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 4
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        embeddedHeaderAccessoryView.addSubview(tabSeg)
        embeddedHeaderAccessoryView.addSubview(rightStack)
        NSLayoutConstraint.activate([
            tabSeg.leadingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.leadingAnchor),
            tabSeg.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            tabSeg.heightAnchor.constraint(equalToConstant: 22),

            rightStack.trailingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: tabSeg.trailingAnchor, constant: 6),
        ])

        // 2. Edge-to-edge body containers
        for v: NSView in [pendingContainer, rulesContainer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(v)
        }
        rulesContainer.isHidden = true

        NSLayoutConstraint.activate([
            pendingContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            pendingContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            pendingContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            pendingContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            rulesContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            rulesContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            rulesContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            rulesContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        // Pending edge-to-edge list + empty state
        configureTable(pendingTable, identifier: "pending", rowHeight: 38)
        let pendingScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: pendingTable)
        pendingContainer.addSubview(pendingScroll)
        pendingContainer.addSubview(emptyPendingBox)
        NSLayoutConstraint.activate([
            pendingScroll.topAnchor.constraint(equalTo: pendingContainer.topAnchor),
            pendingScroll.leadingAnchor.constraint(equalTo: pendingContainer.leadingAnchor),
            pendingScroll.trailingAnchor.constraint(equalTo: pendingContainer.trailingAnchor),
            pendingScroll.bottomAnchor.constraint(equalTo: pendingContainer.bottomAnchor),

            emptyPendingBox.centerXAnchor.constraint(equalTo: pendingContainer.centerXAnchor),
            emptyPendingBox.centerYAnchor.constraint(equalTo: pendingContainer.centerYAnchor),
            emptyPendingBox.leadingAnchor.constraint(greaterThanOrEqualTo: pendingContainer.leadingAnchor, constant: 16),
            emptyPendingBox.trailingAnchor.constraint(lessThanOrEqualTo: pendingContainer.trailingAnchor, constant: -16),
        ])

        // Rules inline input strip + dynamic AST strip + edge-to-edge list
        rulesInputStrip.cornerRadius = 0
        rulesInputStrip.translatesAutoresizingMaskIntoConstraints = false
        rulesInputHairline.translatesAutoresizingMaskIntoConstraints = false
        rulesInputStrip.addSubview(rulesInputHairline)

        promptField.placeholderString = "输入自然语言规则，按 ↵ 添加…"
        promptField.font = DesignTokens.fontBody(12)
        promptField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        promptField.onTextChanged = { [weak self] _ in self?.promptTextChanged() }
        promptField.onSubmit = { [weak self] _ in self?.addRuleClicked() }

        execModePop.setItems(RuleExecutionMode.allCases.map(\.rawValue), selectedIndex: 0)
        execModePop.toolTip = "规则命中后的处理方式"

        addRuleBtn.title = "添加"
        addRuleBtn.symbolName = "plus"
        addRuleBtn.font = DesignTokens.fontMicro(10.5)
        addRuleBtn.cornerRadius = 5
        addRuleBtn.horizontalPadding = 7
        addRuleBtn.verticalPadding = 2
        addRuleBtn.symbolPointSize = 9.5
        addRuleBtn.toolTip = "将自然语言编译为本地监控规则 (↵)"
        addRuleBtn.target = self
        addRuleBtn.action = #selector(addRuleClicked)

        for v: NSView in [promptField, execModePop, addRuleBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rulesInputStrip.addSubview(v)
        }

        astPreviewStrip.cornerRadius = 0
        astPreviewStrip.isHidden = true
        astPreviewStrip.translatesAutoresizingMaskIntoConstraints = false
        astPreviewHairline.translatesAutoresizingMaskIntoConstraints = false
        astPreviewLbl.font = DesignTokens.fontSmall(10.5)
        astPreviewLbl.lineBreakMode = .byTruncatingTail
        astPreviewLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        astPreviewLbl.translatesAutoresizingMaskIntoConstraints = false
        astPreviewStrip.addSubview(astPreviewLbl)
        astPreviewStrip.addSubview(astPreviewHairline)

        configureTable(rulesTable, identifier: "rule", rowHeight: 40)
        let rulesScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: rulesTable)
        configureEmptyRulesBox()

        for v: NSView in [rulesInputStrip, astPreviewStrip, rulesScroll, emptyRulesBox] {
            rulesContainer.addSubview(v)
        }

        let topToAst = rulesScroll.topAnchor.constraint(equalTo: astPreviewStrip.bottomAnchor)
        let topToInput = rulesScroll.topAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor)
        embeddedRulesScrollTopToAstConstraint = topToAst
        embeddedRulesScrollTopToInputConstraint = topToInput
        topToAst.isActive = false
        topToInput.isActive = true

        NSLayoutConstraint.activate([
            rulesInputStrip.topAnchor.constraint(equalTo: rulesContainer.topAnchor),
            rulesInputStrip.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            rulesInputStrip.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesInputStrip.heightAnchor.constraint(equalToConstant: 34),

            promptField.leadingAnchor.constraint(equalTo: rulesInputStrip.leadingAnchor, constant: 10),
            promptField.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            promptField.trailingAnchor.constraint(equalTo: execModePop.leadingAnchor, constant: -6),
            promptField.heightAnchor.constraint(equalToConstant: 24),

            execModePop.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            execModePop.trailingAnchor.constraint(equalTo: addRuleBtn.leadingAnchor, constant: -6),
            execModePop.widthAnchor.constraint(equalToConstant: 104),
            execModePop.heightAnchor.constraint(equalToConstant: 22),

            addRuleBtn.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            addRuleBtn.trailingAnchor.constraint(equalTo: rulesInputStrip.trailingAnchor, constant: -10),
            addRuleBtn.heightAnchor.constraint(equalToConstant: 22),

            rulesInputHairline.leadingAnchor.constraint(equalTo: rulesInputStrip.leadingAnchor),
            rulesInputHairline.trailingAnchor.constraint(equalTo: rulesInputStrip.trailingAnchor),
            rulesInputHairline.bottomAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor),
            rulesInputHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            astPreviewStrip.topAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor),
            astPreviewStrip.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            astPreviewStrip.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            astPreviewStrip.heightAnchor.constraint(equalToConstant: 22),

            astPreviewLbl.leadingAnchor.constraint(equalTo: astPreviewStrip.leadingAnchor, constant: 10),
            astPreviewLbl.trailingAnchor.constraint(equalTo: astPreviewStrip.trailingAnchor, constant: -10),
            astPreviewLbl.centerYAnchor.constraint(equalTo: astPreviewStrip.centerYAnchor),

            astPreviewHairline.leadingAnchor.constraint(equalTo: astPreviewStrip.leadingAnchor),
            astPreviewHairline.trailingAnchor.constraint(equalTo: astPreviewStrip.trailingAnchor),
            astPreviewHairline.bottomAnchor.constraint(equalTo: astPreviewStrip.bottomAnchor),
            astPreviewHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            rulesScroll.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            rulesScroll.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesScroll.bottomAnchor.constraint(equalTo: rulesContainer.bottomAnchor),

            emptyRulesBox.centerXAnchor.constraint(equalTo: rulesScroll.centerXAnchor),
            emptyRulesBox.centerYAnchor.constraint(equalTo: rulesScroll.centerYAnchor),
            emptyRulesBox.leadingAnchor.constraint(greaterThanOrEqualTo: rulesContainer.leadingAnchor, constant: 12),
            emptyRulesBox.trailingAnchor.constraint(lessThanOrEqualTo: rulesContainer.trailingAnchor, constant: -12),
        ])
    }

    private func configureTable(_ tableView: NSTableView, identifier: String, rowHeight: CGFloat) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        col.width = 710
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = rowHeight
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
    }

    private func configureEmptyRulesBox() {
        if let img = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 18, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            emptyRulesIcon.image = styled
        }
        emptyRulesIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyRulesTitle.font = DesignTokens.fontMedium(11.5)
        emptyRulesTitle.alignment = .center

        for (btn, sel, tip) in [
            (presetInvoiceBtn, #selector(applyInvoicePreset), "点击填入自然语言归档规则示例"),
            (presetInstallerBtn, #selector(applyInstallerPreset), "点击填入安装包定时清理规则示例"),
        ] {
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = 5
            btn.horizontalPadding = 8
            btn.verticalPadding = 3
            btn.symbolPointSize = 10
            btn.toolTip = tip
            btn.target = self
            btn.action = sel
        }

        emptyRulesBox.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [emptyRulesIcon, emptyRulesTitle, presetInvoiceBtn, presetInstallerBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            emptyRulesBox.addSubview(v)
        }
        let iconSz: CGFloat = 20
        NSLayoutConstraint.activate([
            emptyRulesIcon.topAnchor.constraint(equalTo: emptyRulesBox.topAnchor),
            emptyRulesIcon.centerXAnchor.constraint(equalTo: emptyRulesBox.centerXAnchor),
            emptyRulesIcon.widthAnchor.constraint(equalToConstant: iconSz),
            emptyRulesIcon.heightAnchor.constraint(equalToConstant: iconSz),
            emptyRulesTitle.topAnchor.constraint(equalTo: emptyRulesIcon.bottomAnchor, constant: 3),
            emptyRulesTitle.centerXAnchor.constraint(equalTo: emptyRulesBox.centerXAnchor),
            presetInvoiceBtn.topAnchor.constraint(equalTo: emptyRulesTitle.bottomAnchor, constant: 6),
            presetInvoiceBtn.leadingAnchor.constraint(equalTo: emptyRulesBox.leadingAnchor),
            presetInvoiceBtn.bottomAnchor.constraint(equalTo: emptyRulesBox.bottomAnchor),
            presetInstallerBtn.centerYAnchor.constraint(equalTo: presetInvoiceBtn.centerYAnchor),
            presetInstallerBtn.leadingAnchor.constraint(equalTo: presetInvoiceBtn.trailingAnchor, constant: 6),
            presetInstallerBtn.trailingAnchor.constraint(equalTo: emptyRulesBox.trailingAnchor),
        ])
        rebuildKeyViewLoop()
    }

    public func rebuildKeyViewLoop() {
        DualHostWindowChrome.rebuildKeyViewLoop(window: window, rootView: rootView, isEmbedded: isEmbedded)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: rootView,
            footerDivider: nil,
            isEmbedded: isEmbedded,
            theme: theme
        )
        inlineStatusLabel.textColor = theme.inkTertiary
        astPreviewLbl.textColor =
            promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasCompiledMessage
            ? theme.inkTertiary
            : theme.accent
        rulesInputStrip.backgroundColor = theme.surfaceBackground
        rulesInputHairline.lineColor = theme.hairline
        astPreviewStrip.backgroundColor = theme.surfaceBackground
        astPreviewHairline.lineColor = theme.hairline
        scanNowIconBtn.needsDisplay = true
        dismissAllIconBtn.needsDisplay = true
        emptyPendingBox.applyTheme(theme)
        emptyRulesIcon.contentTintColor = theme.inkTertiary
        emptyRulesTitle.textColor = theme.inkSecondary
        presetInvoiceBtn.needsDisplay = true
        presetInstallerBtn.needsDisplay = true
        tabSeg.needsDisplay = true
        approveAllBtn.needsDisplay = true
        addRuleBtn.needsDisplay = true
        execModePop.needsDisplay = true
        pendingTable.reloadData()
        rulesTable.reloadData()
    }

    private func updateAstPreviewVisibility() {
        let hasText = !promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldShow = hasText || hasCompiledMessage
        astPreviewStrip.isHidden = !shouldShow
        embeddedRulesScrollTopToAstConstraint?.isActive = shouldShow
        embeddedRulesScrollTopToInputConstraint?.isActive = !shouldShow
    }

    private func syncEmbeddedHeaderActions() {
        let showPendingActions = (activeTabIndex == 0) && !pendingItems.isEmpty
        dismissAllIconBtn.isHidden = !showPendingActions
        approveAllBtn.isHidden = !showPendingActions
    }

    public func switchTab(_ idx: Int) {
        activeTabIndex = idx
        tabSeg.selectedIndex = idx
        pendingContainer.isHidden = (idx != 0)
        rulesContainer.isHidden = (idx != 1)
        syncEmbeddedHeaderActions()
        rebuildKeyViewLoop()
    }

    public func reloadData() {
        pendingItems = (try? engine.listPendingItems()) ?? []
        rules = (try? engine.listRules()) ?? []
        pendingTable.reloadData()
        rulesTable.reloadData()
        emptyPendingBox.isHidden = !pendingItems.isEmpty
        emptyRulesBox.isHidden = !rules.isEmpty
        tabSeg.setTitle(pendingItems.isEmpty ? "待审" : "待审 \(pendingItems.count)", at: 0)
        tabSeg.setTitle(rules.isEmpty ? "规则" : "规则 \(rules.count)", at: 1)
        syncEmbeddedHeaderActions()
        rebuildKeyViewLoop()
    }

    public override func cancelOperation(_ sender: Any?) {
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    @objc private func applyInvoicePreset() {
        promptField.stringValue = "下载目录出现 PDF 发票时按年份归档到 ~/Documents/Finance/{YYYY}"
        promptTextChanged()
    }

    @objc private func applyInstallerPreset() {
        promptField.stringValue = "把 ~/Downloads 中超过 30 天的 dmg/pkg 安装包移入废纸篓"
        promptTextChanged()
    }

    @objc private func promptTextChanged() {
        let theme = AppState.shared.resolvedTheme
        let p = promptField.stringValue
        hasCompiledMessage = false
        guard !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            astPreviewLbl.textColor = theme.inkTertiary
            astPreviewLbl.stringValue = "输入一句自然语言即可编译为低功耗确定性过滤规则"
            updateAstPreviewVisibility()
            return
        }
        let compiled = WatchRuleCompiler.compile(prompt: p)
        astPreviewLbl.textColor = theme.accent
        astPreviewLbl.stringValue = "AST 预览：" + WatchRuleCompiler.describeAST(compiled.ast)
        updateAstPreviewVisibility()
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
        hasCompiledMessage = true
        astPreviewLbl.textColor = AppState.shared.resolvedTheme.accent
        astPreviewLbl.stringValue = "已编译规则：\(WatchRuleCompiler.describeAST(rule.ast))"
        updateAstPreviewVisibility()
        reloadData()
    }

    @objc private func scanAllNow() {
        scanNowIconBtn.isEnabled = false
        inlineStatusLabel.stringValue = "扫描中…"
        inlineStatusLabel.isHidden = false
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
                self.scanNowIconBtn.isEnabled = true
                self.inlineStatusLabel.stringValue = ""
                self.inlineStatusLabel.isHidden = true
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
            cell.configure(
                item: item, row: row, isLastRow: row == pendingItems.count - 1, target: self, approveAction: #selector(approveSinglePending(_:)), theme: theme)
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
        titleLbl.font = DesignTokens.fontMedium(12)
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
        let h = bounds.height
        reviewBtn.frame = NSRect(x: w - 86, y: floor((h - 22) / 2), width: 74, height: 22)
        titleLbl.frame = NSRect(x: 12, y: floor(h * 0.5), width: max(80, w - 106), height: 15)
        subLbl.frame = NSRect(x: 12, y: 3, width: max(80, w - 106), height: 14)
        divider.frame = NSRect(x: 12, y: 0, width: max(0, w - 24), height: 0.5)
    }

    func configure(item: PendingInboxItem, row: Int, isLastRow: Bool, target: AnyObject?, approveAction: Selector, theme: ResolvedTheme) {
        titleLbl.stringValue = item.matchedURL.lastPathComponent
        titleLbl.textColor = theme.inkPrimary
        subLbl.stringValue = "规则「\(item.ruleName)」· \(item.proposedPlan.summary)"
        subLbl.textColor = theme.inkTertiary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)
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
    private let deleteBtn = GotooPillButton(title: "", symbol: "trash", style: .ghost, compactIconOnly: true, tooltip: "删除规则")
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12)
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
        let h = bounds.height
        toggle.frame = NSRect(x: 12, y: floor((h - 19) / 2), width: 34, height: 19)
        deleteBtn.frame = NSRect(x: w - 36, y: floor((h - 24) / 2), width: 24, height: 24)
        titleLbl.frame = NSRect(x: 54, y: floor(h * 0.5), width: max(80, w - 98), height: 15)
        let badgeW = max(54, modeBadge.intrinsicContentSize.width)
        modeBadge.frame = NSRect(x: 54, y: 3, width: badgeW, height: 16)
        let astX = modeBadge.frame.maxX + 6
        astLbl.frame = NSRect(x: astX, y: 4, width: max(60, deleteBtn.frame.minX - astX - 8), height: 14)
        divider.frame = NSRect(x: 54, y: 0, width: max(0, w - 66), height: 0.5)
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
        astLbl.textColor = theme.inkTertiary

        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)

        deleteBtn.tag = row
        deleteBtn.target = target
        deleteBtn.action = deleteAction
        needsLayout = true
    }
}
