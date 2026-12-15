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
    public var onProposePendingPlan: ((AIActionPlan, [UUID: [UUID]]) -> Void)?
    public var onPendingChanged: (() -> Void)?
    public var onRulesChanged: (() -> Void)?
    public var onAutoExecutionCompleted: ((AIWorkspaceCoordinator.AutoExecutionSummary) -> Void)?
    public var confirmAutoExecution: ((WatchRule) -> Bool)?
    public var journal: TransactionJournal?
    public var onUserDidMove: (() -> Void)?
    public var onRequestClose: (() -> Void)?
    var confirmAutoTrashMode: ((WatchRule) -> Bool)?
    private var pendingItems: [PendingInboxItem] = []
    private var rules: [WatchRule] = []
    private var editingRule: WatchRule?
    private var activeTabIndex: Int = 0
    private var hasCompiledMessage = false

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded && pendingCard.superview == nil }

    private let tabSeg = GotooSegmentedPill(titles: ["待审", "规则"])
    private let scanNowBtn = GotooPillButton(title: "立即扫描规则", symbol: "arrow.clockwise", style: .neutral)
    private let scanNowIconBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "立即按已启用的 AST 规则扫描监听目录")
    private let dismissAllIconBtn = IconToolButton(symbol: "trash", tooltip: "清空待审建议（不会删除原文件）")
    private let inlineStatusLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontSmall(10.5), alignment: .right)
    private let footerDivider = HairlineView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")

    // Tab 0: Pending Inbox
    private let pendingContainer = NSView(frame: .zero)
    private let pendingCard = GotooCardView(frame: .zero)
    private let pendingTable = NSTableView(frame: .zero)
    private let emptyPendingBox: PanelEmptyOverlayView
    private let approveAllBtn = GotooPillButton(title: "全部送入 Ghost-Diff 审批", style: .accent)
    private let dismissAllBtn = GotooPillButton(title: "清空待审", style: .neutral)

    // Tab 1: Natural Language Rules
    private let rulesContainer = NSView(frame: .zero)
    private let rulesCard = GotooCardView(frame: .zero)
    private let rulesInputStrip = BackgroundView(frame: .zero)
    private let rulesInputHairline = HairlineView(frame: .zero)
    private let astPreviewStrip = BackgroundView(frame: .zero)
    private let astPreviewHairline = HairlineView(frame: .zero)
    private let promptField = GotooCapsuleTextField(frame: .zero)
    private let execModePop = GotooPopUpButton(frame: .zero)
    private let cancelEditBtn = GotooPillButton(title: "取消", style: .ghost)
    private let addRuleBtn = GotooPillButton(title: "编译并添加", style: .accent)
    private let ruleActionStack = NSStackView(frame: .zero)
    private let astPreviewLbl = NSTextField(labelWithString: "输入一句自然语言即可编译为低功耗确定性过滤规则")
    private let rulesTable = NSTableView(frame: .zero)
    private let emptyRulesBox = NSView(frame: .zero)
    private let emptyRulesIcon = NSImageView()
    private let emptyRulesTitle = NSTextField(labelWithString: "尚未添加自动监控规则")
    private let presetInvoiceBtn = GotooPillButton(title: "PDF 发票按年份归档", symbol: "sparkles", style: .neutral)
    private let presetInstallerBtn = GotooPillButton(title: "清理 30 天前安装包", symbol: "sparkles", style: .neutral)

    private var statusTrailingPendingConstraint: NSLayoutConstraint?
    private var statusTrailingRulesConstraint: NSLayoutConstraint?
    private var rulesCardTopToAstConstraint: NSLayoutConstraint?
    private var rulesCardTopToPromptConstraint: NSLayoutConstraint?
    private var embeddedRulesScrollTopToAstConstraint: NSLayoutConstraint?
    private var embeddedRulesScrollTopToInputConstraint: NSLayoutConstraint?

    public init(engine: AutoInboxEngine, embedded: Bool = false) {
        self.engine = engine
        self.isEmbedded = embedded
        self.emptyPendingBox = PanelEmptyOverlayView(
            symbolName: "tray",
            title: "暂无待审归档建议",
            subtitle: "点击顶部扫描图标，或切到「规则」新建自然语言规则",
            symbolPointSize: embedded ? 18 : 22,
            iconBoxSize: embedded ? 22 : 26,
            titleFontSize: embedded ? 11.5 : 12
        )
        if embedded {
            super.init(window: nil)
        } else {
            let window = DualHostWindowChrome.makeStandaloneWindow(
                title: "AI 智能收件箱与自动规则 (Auto-Inbox)",
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 510),
                minSize: NSSize(width: 640, height: 400),
                contentView: rootView
            )
            super.init(window: window)
            window.delegate = self
        }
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

        if isEmbedded {
            buildEmbeddedUI(theme: theme)
        } else {
            buildStandaloneUI(theme: theme)
        }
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

        cancelEditBtn.font = DesignTokens.fontMicro(10.5)
        cancelEditBtn.cornerRadius = 5
        cancelEditBtn.horizontalPadding = 7
        cancelEditBtn.verticalPadding = 2
        cancelEditBtn.toolTip = "取消编辑当前规则 (Esc)"
        cancelEditBtn.target = self
        cancelEditBtn.action = #selector(cancelEditingRuleAction)
        cancelEditBtn.isHidden = true
        cancelEditBtn.translatesAutoresizingMaskIntoConstraints = false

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
        addRuleBtn.translatesAutoresizingMaskIntoConstraints = false

        ruleActionStack.orientation = .horizontal
        ruleActionStack.alignment = .centerY
        ruleActionStack.spacing = 4
        ruleActionStack.setViews([cancelEditBtn, addRuleBtn], in: .leading)

        for v: NSView in [promptField, execModePop, ruleActionStack] {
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
            execModePop.trailingAnchor.constraint(equalTo: ruleActionStack.leadingAnchor, constant: -6),
            execModePop.widthAnchor.constraint(equalToConstant: 104),
            execModePop.heightAnchor.constraint(equalToConstant: 22),

            cancelEditBtn.heightAnchor.constraint(equalToConstant: 22),
            addRuleBtn.heightAnchor.constraint(equalToConstant: 22),
            ruleActionStack.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            ruleActionStack.trailingAnchor.constraint(equalTo: rulesInputStrip.trailingAnchor, constant: -10),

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

    private func buildStandaloneUI(theme: ResolvedTheme) {
        tabSeg.configure(titles: ["待审收件箱", "自动监控规则"])
        scanNowBtn.controlSize = .small
        scanNowBtn.toolTip = "立即按已启用的 AST 规则扫描监听目录"
        scanNowBtn.target = self
        scanNowBtn.action = #selector(scanAllNow)

        statusLabel.font = DesignTokens.fontSmall(11)
        statusLabel.textColor = theme.inkTertiary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for v: NSView in [tabSeg, scanNowBtn, pendingContainer, rulesContainer, footerDivider, statusLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(v)
        }

        // Pending tab
        pendingCard.showsShadow = false
        configureTable(pendingTable, identifier: "pending", rowHeight: 46)
        let pendingScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: pendingTable)
        pendingCard.contentContainer.addSubview(pendingScroll)
        pendingCard.contentContainer.addSubview(emptyPendingBox)
        NSLayoutConstraint.activate([
            pendingScroll.topAnchor.constraint(equalTo: pendingCard.contentContainer.topAnchor, constant: 4),
            pendingScroll.leadingAnchor.constraint(equalTo: pendingCard.contentContainer.leadingAnchor, constant: 2),
            pendingScroll.trailingAnchor.constraint(equalTo: pendingCard.contentContainer.trailingAnchor, constant: -2),
            pendingScroll.bottomAnchor.constraint(equalTo: pendingCard.contentContainer.bottomAnchor, constant: -4),

            emptyPendingBox.centerXAnchor.constraint(equalTo: pendingCard.contentContainer.centerXAnchor),
            emptyPendingBox.centerYAnchor.constraint(equalTo: pendingCard.contentContainer.centerYAnchor),
            emptyPendingBox.leadingAnchor.constraint(greaterThanOrEqualTo: pendingCard.contentContainer.leadingAnchor, constant: 16),
            emptyPendingBox.trailingAnchor.constraint(lessThanOrEqualTo: pendingCard.contentContainer.trailingAnchor, constant: -16),
        ])

        approveAllBtn.toolTip = "将所有待审建议汇总送入 Ghost-Diff 预览确认"
        approveAllBtn.target = self
        approveAllBtn.action = #selector(approveAllPending)
        dismissAllBtn.toolTip = "清空当前待审建议（不会删除原文件）"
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
            pendingCard.bottomAnchor.constraint(equalTo: approveAllBtn.topAnchor, constant: -24),
            approveAllBtn.bottomAnchor.constraint(equalTo: pendingContainer.bottomAnchor, constant: -2),
            approveAllBtn.trailingAnchor.constraint(equalTo: pendingContainer.trailingAnchor),
            dismissAllBtn.centerYAnchor.constraint(equalTo: approveAllBtn.centerYAnchor),
            dismissAllBtn.trailingAnchor.constraint(equalTo: approveAllBtn.leadingAnchor, constant: -8),
        ])

        // Rules tab
        promptField.placeholderString = "例：下载目录出现 PDF 发票时按年份归档到 ~/Documents/Finance/{YYYY}"
        promptField.font = DesignTokens.fontBody(12.5)
        promptField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        promptField.onTextChanged = { [weak self] _ in self?.promptTextChanged() }
        promptField.onSubmit = { [weak self] _ in self?.addRuleClicked() }
        execModePop.setItems(RuleExecutionMode.allCases.map(\.rawValue), selectedIndex: 0)
        cancelEditBtn.controlSize = .small
        cancelEditBtn.toolTip = "取消编辑当前规则 (Esc)"
        cancelEditBtn.target = self
        cancelEditBtn.action = #selector(cancelEditingRuleAction)
        cancelEditBtn.isHidden = true
        cancelEditBtn.translatesAutoresizingMaskIntoConstraints = false

        addRuleBtn.controlSize = .small
        addRuleBtn.toolTip = "将自然语言编译为本地监控规则 (↵)"
        addRuleBtn.target = self
        addRuleBtn.action = #selector(addRuleClicked)
        addRuleBtn.translatesAutoresizingMaskIntoConstraints = false

        ruleActionStack.orientation = .horizontal
        ruleActionStack.alignment = .centerY
        ruleActionStack.spacing = 6
        ruleActionStack.setViews([cancelEditBtn, addRuleBtn], in: .leading)
        astPreviewLbl.font = DesignTokens.fontSmall(11)
        astPreviewLbl.textColor = theme.inkTertiary
        astPreviewLbl.lineBreakMode = .byTruncatingTail

        rulesCard.showsShadow = false
        configureTable(rulesTable, identifier: "rule", rowHeight: 52)
        let rulesScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: rulesTable)
        rulesCard.contentContainer.addSubview(rulesScroll)
        configureEmptyRulesBox()
        rulesCard.contentContainer.addSubview(emptyRulesBox)
        NSLayoutConstraint.activate([
            rulesScroll.topAnchor.constraint(equalTo: rulesCard.contentContainer.topAnchor, constant: 4),
            rulesScroll.leadingAnchor.constraint(equalTo: rulesCard.contentContainer.leadingAnchor, constant: 2),
            rulesScroll.trailingAnchor.constraint(equalTo: rulesCard.contentContainer.trailingAnchor, constant: -2),
            rulesScroll.bottomAnchor.constraint(equalTo: rulesCard.contentContainer.bottomAnchor, constant: -4),

            emptyRulesBox.centerXAnchor.constraint(equalTo: rulesCard.contentContainer.centerXAnchor),
            emptyRulesBox.centerYAnchor.constraint(equalTo: rulesCard.contentContainer.centerYAnchor),
            emptyRulesBox.leadingAnchor.constraint(greaterThanOrEqualTo: rulesCard.contentContainer.leadingAnchor, constant: 12),
            emptyRulesBox.trailingAnchor.constraint(lessThanOrEqualTo: rulesCard.contentContainer.trailingAnchor, constant: -12),
        ])

        for v: NSView in [promptField, execModePop, ruleActionStack, astPreviewLbl, rulesCard] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rulesContainer.addSubview(v)
        }
        let topToAst = rulesCard.topAnchor.constraint(equalTo: astPreviewLbl.bottomAnchor, constant: 8)
        let topToPrompt = rulesCard.topAnchor.constraint(equalTo: promptField.bottomAnchor, constant: 6)
        rulesCardTopToAstConstraint = topToAst
        rulesCardTopToPromptConstraint = topToPrompt
        topToAst.isActive = true
        topToPrompt.isActive = false
        NSLayoutConstraint.activate([
            promptField.topAnchor.constraint(equalTo: rulesContainer.topAnchor),
            promptField.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            promptField.trailingAnchor.constraint(equalTo: execModePop.leadingAnchor, constant: -8),
            promptField.heightAnchor.constraint(equalToConstant: 28),
            execModePop.centerYAnchor.constraint(equalTo: promptField.centerYAnchor),
            execModePop.trailingAnchor.constraint(equalTo: ruleActionStack.leadingAnchor, constant: -8),
            execModePop.widthAnchor.constraint(equalToConstant: 145),
            execModePop.heightAnchor.constraint(equalToConstant: 28),
            cancelEditBtn.heightAnchor.constraint(equalToConstant: 28),
            addRuleBtn.heightAnchor.constraint(equalToConstant: 28),
            ruleActionStack.centerYAnchor.constraint(equalTo: promptField.centerYAnchor),
            ruleActionStack.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            astPreviewLbl.topAnchor.constraint(equalTo: promptField.bottomAnchor, constant: 6),
            astPreviewLbl.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            astPreviewLbl.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesCard.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            rulesCard.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesCard.bottomAnchor.constraint(equalTo: rulesContainer.bottomAnchor),
        ])

        rulesContainer.isHidden = true
        let pendingTrail = statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: dismissAllBtn.leadingAnchor, constant: -8)
        let rulesTrail = statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: rootView.trailingAnchor, constant: -16)
        statusTrailingPendingConstraint = pendingTrail
        statusTrailingRulesConstraint = rulesTrail
        pendingTrail.isActive = true
        rulesTrail.isActive = false

        NSLayoutConstraint.activate([
            tabSeg.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 12),
            tabSeg.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            scanNowBtn.centerYAnchor.constraint(equalTo: tabSeg.centerYAnchor),
            scanNowBtn.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),
            pendingContainer.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            pendingContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            pendingContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),
            pendingContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -12),
            rulesContainer.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            rulesContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            rulesContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),
            rulesContainer.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),
            footerDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: approveAllBtn.topAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),
            statusLabel.centerYAnchor.constraint(equalTo: approveAllBtn.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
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
            let cfg = NSImage.SymbolConfiguration(pointSize: isEmbedded ? 18 : 20, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            emptyRulesIcon.image = styled
        }
        emptyRulesIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyRulesTitle.font = DesignTokens.fontMedium(isEmbedded ? 11.5 : 12)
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
        let iconSz: CGFloat = isEmbedded ? 20 : 24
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
            footerDivider: footerDivider,
            isEmbedded: isEmbedded,
            theme: theme
        )
        statusLabel.textColor = theme.inkTertiary
        inlineStatusLabel.textColor = theme.inkTertiary
        astPreviewLbl.textColor =
            promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasCompiledMessage
            ? theme.inkTertiary
            : theme.accent
        if isEmbedded {
            rulesInputStrip.backgroundColor = theme.surfaceBackground
            rulesInputHairline.lineColor = theme.hairline
            astPreviewStrip.backgroundColor = theme.surfaceBackground
            astPreviewHairline.lineColor = theme.hairline
            scanNowIconBtn.needsDisplay = true
            dismissAllIconBtn.needsDisplay = true
        } else {
            pendingCard.applyTheme()
            rulesCard.applyTheme()
            scanNowBtn.needsDisplay = true
            dismissAllBtn.needsDisplay = true
        }
        emptyPendingBox.applyTheme(theme)
        emptyRulesIcon.contentTintColor = theme.inkTertiary
        emptyRulesTitle.textColor = theme.inkSecondary
        presetInvoiceBtn.needsDisplay = true
        presetInstallerBtn.needsDisplay = true
        tabSeg.needsDisplay = true
        approveAllBtn.needsDisplay = true
        cancelEditBtn.needsDisplay = true
        addRuleBtn.needsDisplay = true
        execModePop.needsDisplay = true
        pendingTable.reloadData()
        rulesTable.reloadData()
    }

    private func updateAstPreviewVisibility() {
        let hasText = !promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldShow = !isEmbedded || hasText || hasCompiledMessage
        if isEmbedded {
            astPreviewStrip.isHidden = !shouldShow
            embeddedRulesScrollTopToAstConstraint?.isActive = shouldShow
            embeddedRulesScrollTopToInputConstraint?.isActive = !shouldShow
        } else {
            astPreviewLbl.isHidden = false
            rulesCardTopToAstConstraint?.isActive = true
            rulesCardTopToPromptConstraint?.isActive = false
        }
    }

    private func syncEmbeddedHeaderActions() {
        guard isEmbedded else { return }
        let showPendingActions = (activeTabIndex == 0) && !pendingItems.isEmpty
        dismissAllIconBtn.isHidden = !showPendingActions
        approveAllBtn.isHidden = !showPendingActions
    }

    public func switchTab(_ idx: Int) {
        activeTabIndex = idx
        tabSeg.selectedIndex = idx
        pendingContainer.isHidden = (idx != 0)
        rulesContainer.isHidden = (idx != 1)
        statusTrailingPendingConstraint?.isActive = (idx == 0)
        statusTrailingRulesConstraint?.isActive = (idx != 0)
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
        if isEmbedded {
            tabSeg.setTitle(pendingItems.isEmpty ? "待审" : "待审 \(pendingItems.count)", at: 0)
            tabSeg.setTitle(rules.isEmpty ? "规则" : "规则 \(rules.count)", at: 1)
            syncEmbeddedHeaderActions()
        } else {
            tabSeg.setTitle("待审收件箱 (\(pendingItems.count))", at: 0)
            approveAllBtn.isEnabled = !pendingItems.isEmpty
            dismissAllBtn.isEnabled = !pendingItems.isEmpty
            statusLabel.stringValue = "共 \(rules.count) 条监控规则 · \(pendingItems.count) 项待审批"
        }
        rebuildKeyViewLoop()
    }

    public override func cancelOperation(_ sender: Any?) {
        if editingRule != nil {
            cancelEditingRule()
            return
        }
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    private func updateEditingButtonState() {
        let isEditing = editingRule != nil
        cancelEditBtn.isHidden = !isEditing
        if isEmbedded {
            addRuleBtn.title = isEditing ? "保存" : "添加"
            addRuleBtn.symbolName = isEditing ? "checkmark" : "plus"
        } else {
            addRuleBtn.title = isEditing ? "保存修改" : "编译并添加"
            addRuleBtn.symbolName = nil
        }
        addRuleBtn.toolTip = isEditing ? "保存对当前监控规则的修改 (↵)" : "将自然语言编译为本地监控规则 (↵)"
        addRuleBtn.needsDisplay = true
        cancelEditBtn.needsDisplay = true
    }

    private func beginEditingRule(_ rule: WatchRule) {
        editingRule = rule
        promptField.stringValue = rule.naturalPrompt
        execModePop.selectItem(withTitle: rule.executionMode.rawValue)
        updateEditingButtonState()
        promptTextChanged()
        window?.makeFirstResponder(promptField)
    }

    private func cancelEditingRule() {
        editingRule = nil
        promptField.stringValue = ""
        execModePop.selectItem(at: 0)
        updateEditingButtonState()
        promptTextChanged()
    }

    @objc private func cancelEditingRuleAction() {
        cancelEditingRule()
    }

    private func hasSynchronousConfirmHook(for rule: WatchRule) -> Bool {
        if confirmAutoExecution != nil { return true }
        return rule.ast.actionKind == .moveToTrash && confirmAutoTrashMode != nil
    }

    private func confirmAutoExecute(for rule: WatchRule) -> Bool {
        if let confirmAutoExecution {
            return confirmAutoExecution(rule)
        }
        if rule.ast.actionKind == .moveToTrash, let confirmAutoTrashMode {
            return confirmAutoTrashMode(rule)
        }
        return false
    }

    private func confirmAutoExecuteViaSheet(for rule: WatchRule) async -> Bool {
        let title: String
        let message: String
        let confirmTitle: String
        let cancelTitle: String
        if rule.ast.actionKind == .moveToTrash {
            title = "确认开启废纸篓规则自动执行？"
            message = "规则「\(rule.name)」匹配的文件将自动移入废纸篓并记入事务时间轴（可随时在时间轴中回滚）。"
            confirmTitle = "开启自动执行"
            cancelTitle = "保持先审后行"
        } else {
            title = "确认启用自动执行规则？"
            message =
                "命中该规则的文件将跳过 Ghost-Diff 审阅并自动执行（\(WatchRuleCompiler.describeAST(rule.ast))）。所有已执行变更均会记录在操作时间轴中，随时可一键撤销。"
            confirmTitle = "确认添加"
            cancelTitle = "取消"
        }
        return await WindowSheetCoordinator.confirm(
            in: self.promptField.window ?? self.window,
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            style: .warning
        )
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
        let prefix = editingRule != nil ? "编辑预览：" : "AST 预览："
        astPreviewLbl.textColor = theme.accent
        astPreviewLbl.stringValue = prefix + WatchRuleCompiler.describeAST(compiled.ast)
        updateAstPreviewVisibility()
    }

    @objc private func addRuleClicked() {
        let prompt = promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        let mode = RuleExecutionMode(rawValue: execModePop.titleOfSelectedItem ?? "") ?? .reviewFirst
        let fallbackDir = editingRule.map { URL(fileURLWithPath: $0.watchDirectory) } ?? AppState.shared.activePane?.currentURL
        let compiled = WatchRuleCompiler.compile(
            prompt: prompt,
            defaultWatchDirectory: fallbackDir,
            executionMode: mode
        )
        let wasEditing = editingRule != nil
        let ruleToSave: WatchRule
        if let existing = editingRule {
            ruleToSave = WatchRule(
                id: existing.id,
                name: compiled.name,
                naturalPrompt: compiled.naturalPrompt,
                watchDirectory: compiled.watchDirectory,
                ast: compiled.ast,
                executionMode: mode,
                isEnabled: existing.isEnabled,
                createdAt: existing.createdAt
            )
        } else {
            ruleToSave = compiled
        }
        if mode == .autoWithJournal && editingRule?.executionMode != .autoWithJournal {
            if hasSynchronousConfirmHook(for: ruleToSave) {
                guard confirmAutoExecute(for: ruleToSave) else { return }
                commitSavedRule(ruleToSave, wasEditing: wasEditing)
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard await self.confirmAutoExecuteViaSheet(for: ruleToSave) else { return }
                    self.commitSavedRule(ruleToSave, wasEditing: wasEditing)
                }
            }
            return
        }
        commitSavedRule(ruleToSave, wasEditing: wasEditing)
    }

    private func commitSavedRule(_ ruleToSave: WatchRule, wasEditing: Bool) {
        _ = try? engine.saveRule(ruleToSave)
        editingRule = nil
        promptField.stringValue = ""
        updateEditingButtonState()
        hasCompiledMessage = true
        astPreviewLbl.textColor = AppState.shared.resolvedTheme.accent
        astPreviewLbl.stringValue = "\(wasEditing ? "已更新规则" : "已编译规则")：\(WatchRuleCompiler.describeAST(ruleToSave.ast))"
        updateAstPreviewVisibility()
        reloadData()
        onRulesChanged?()
    }

    public static func formatScanSummary(
        pendingCount: Int,
        succeededCount: Int,
        skippedCount: Int,
        errorCount: Int
    ) -> String {
        "扫描完成：待审 \(pendingCount) · 自动执行 \(succeededCount) · 跳过 \(skippedCount) · 失败 \(errorCount)"
    }

    @objc private func scanAllNow() {
        scanNowBtn.isEnabled = false
        scanNowIconBtn.isEnabled = false
        if isEmbedded {
            inlineStatusLabel.stringValue = "扫描中…"
            inlineStatusLabel.isHidden = false
        } else {
            statusLabel.stringValue = "正在按 AST 确定性规则扫描监听目录…"
        }
        let settings = AppState.shared.settings.ai
        let effectiveJournal = self.journal ?? AppState.shared.aiCoordinator.journal
        Task { [weak self] in
            guard let self else { return }
            let enabledRules = self.rules.filter(\.isEnabled)
            var totalSucceeded = 0
            var totalSkipped = 0
            var totalErrors: [String] = []
            for rule in enabledRules {
                let res = await self.engine.evaluateRule(rule, settings: settings)
                for autoPlan in res.autoPlans {
                    let report = AIPlanExecutor.execute(
                        plan: autoPlan,
                        journal: effectiveJournal,
                        settings: settings
                    )
                    totalSucceeded += report.succeededCount
                    totalSkipped += report.skippedCount
                    totalErrors.append(contentsOf: report.errors)
                }
            }
            await MainActor.run {
                self.scanNowBtn.isEnabled = true
                self.scanNowIconBtn.isEnabled = true
                self.reloadData()
                let summaryText = Self.formatScanSummary(
                    pendingCount: self.pendingItems.count,
                    succeededCount: totalSucceeded,
                    skippedCount: totalSkipped,
                    errorCount: totalErrors.count
                )
                if self.isEmbedded {
                    self.inlineStatusLabel.stringValue = summaryText
                    self.inlineStatusLabel.isHidden = false
                } else {
                    self.statusLabel.stringValue = summaryText
                }
                self.onPendingChanged?()
                let execSummary = AIWorkspaceCoordinator.AutoExecutionSummary(
                    succeededCount: totalSucceeded,
                    skippedCount: totalSkipped,
                    errors: totalErrors,
                    pendingCount: self.pendingItems.count
                )
                if execSummary.hasActivity {
                    self.onAutoExecutionCompleted?(execSummary)
                }
            }
        }
    }

    @objc private func approveAllPending() {
        guard !pendingItems.isEmpty else { return }
        let ops = pendingItems.flatMap { $0.proposedPlan.operations }
        let itemOperationIDs = Dictionary(
            uniqueKeysWithValues: pendingItems.map { ($0.id, $0.proposedPlan.operations.map(\.id)) }
        )
        let combined = AIActionPlan(
            origin: .autoInbox(ruleName: "收件箱批量审批"),
            title: "智能收件箱批量审批（\(pendingItems.count) 项）",
            summary: "汇总所有命中待审规则的文件归档建议",
            providerName: "AutoInbox 引擎",
            operations: ops
        )
        if !isEmbedded { close() }
        if let onProposePendingPlan {
            onProposePendingPlan(combined, itemOperationIDs)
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
            onProposePendingPlan(item.proposedPlan, [item.id: item.proposedPlan.operations.map(\.id)])
        } else {
            onProposePlan?(item.proposedPlan)
        }
    }

    @objc private func skipSinglePending(_ sender: NSButton) {
        guard let item = pendingItems[safe: sender.tag] else { return }
        try? engine.dismissPendingItem(id: item.id)
        reloadData()
        onPendingChanged?()
    }

    @objc private func editRuleRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        beginEditingRule(rule)
    }

    @objc private func switchRuleModeRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        let nextMode: RuleExecutionMode = (rule.executionMode == .reviewFirst) ? .autoWithJournal : .reviewFirst
        if nextMode == .autoWithJournal && (rule.ast.actionKind == .moveToTrash || confirmAutoExecution != nil) {
            var previewRule = rule
            previewRule.executionMode = nextMode
            if hasSynchronousConfirmHook(for: previewRule) {
                guard confirmAutoExecute(for: previewRule) else { return }
                applySwitchedRuleMode(rule: rule, nextMode: nextMode)
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard await self.confirmAutoExecuteViaSheet(for: previewRule) else { return }
                    self.applySwitchedRuleMode(rule: rule, nextMode: nextMode)
                }
            }
            return
        }
        applySwitchedRuleMode(rule: rule, nextMode: nextMode)
    }

    private func applySwitchedRuleMode(rule: WatchRule, nextMode: RuleExecutionMode) {
        var updatedRule = rule
        updatedRule.executionMode = nextMode
        try? engine.saveRule(updatedRule)
        if editingRule?.id == updatedRule.id {
            editingRule = updatedRule
            execModePop.selectItem(withTitle: nextMode.rawValue)
        }
        reloadData()
        onRulesChanged?()
    }

    @objc private func deleteRuleRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        if editingRule?.id == rule.id {
            cancelEditingRule()
        }
        try? engine.deleteRule(id: rule.id)
        reloadData()
        onPendingChanged?()
        onRulesChanged?()
    }

    @objc private func toggleRuleRow(_ sender: GotooToggleSwitch) {
        guard let rule = rules[safe: sender.tag] else { return }
        try? engine.toggleRule(id: rule.id, enabled: sender.isOn)
        if var existing = editingRule, existing.id == rule.id {
            existing.isEnabled = sender.isOn
            editingRule = existing
        }
        reloadData()
        onRulesChanged?()
    }

    var astPreviewTextForTesting: String { astPreviewLbl.stringValue }
    var promptTextForTesting: String {
        get { promptField.stringValue }
        set {
            promptField.stringValue = newValue
            promptTextChanged()
        }
    }

    func applyInstallerPresetForTesting() {
        applyInstallerPreset()
    }

    func submitPromptForTesting() {
        addRuleClicked()
    }

    func skipPendingRowForTesting(_ row: Int) {
        let btn = NSButton()
        btn.tag = row
        skipSinglePending(btn)
    }

    func editRuleRowForTesting(_ row: Int) {
        let btn = NSButton()
        btn.tag = row
        editRuleRow(btn)
    }

    func switchRuleModeRowForTesting(_ row: Int) {
        let btn = NSButton()
        btn.tag = row
        switchRuleModeRow(btn)
    }

    func toggleRuleRowForTesting(_ row: Int, enabled: Bool) {
        let sw = GotooToggleSwitch(isOn: enabled)
        sw.tag = row
        toggleRuleRow(sw)
    }

    func deleteRuleRowForTesting(_ row: Int) {
        let btn = NSButton()
        btn.tag = row
        deleteRuleRow(btn)
    }

    internal var inlineStatusTextForTesting: String { inlineStatusLabel.stringValue }
    internal var inlineStatusHiddenForTesting: Bool { inlineStatusLabel.isHidden }
    internal var standaloneStatusTextForTesting: String { statusLabel.stringValue }

    internal func triggerInstallerPresetForTesting() {
        applyInstallerPreset()
    }

    internal func setPromptAndModeForTesting(prompt: String, mode: RuleExecutionMode) {
        promptField.stringValue = prompt
        let idx = RuleExecutionMode.allCases.firstIndex(of: mode) ?? 0
        execModePop.setItems(RuleExecutionMode.allCases.map(\.rawValue), selectedIndex: idx)
        promptTextChanged()
    }

    internal func triggerAddRuleForTesting() {
        addRuleClicked()
    }

    internal func triggerToggleRuleForTesting(row: Int, isOn: Bool) {
        let toggle = GotooToggleSwitch(isOn: isOn)
        toggle.tag = row
        toggleRuleRow(toggle)
    }

    internal func triggerScanAllNowForTesting() {
        scanAllNow()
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
                item: item,
                row: row,
                isLastRow: row == pendingItems.count - 1,
                target: self,
                skipAction: #selector(skipSinglePending(_:)),
                approveAction: #selector(approveSinglePending(_:)),
                theme: theme
            )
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
            modeAction: #selector(switchRuleModeRow(_:)),
            editAction: #selector(editRuleRow(_:)),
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
    private let skipBtn = GotooPillButton(title: "跳过", style: .ghost, tooltip: "跳过此条建议（不改动原文件）")
    private let reviewBtn = GotooPillButton(title: "审阅 Diff", style: .accent)
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.lineBreakMode = .byTruncatingMiddle
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.lineBreakMode = .byTruncatingTail
        skipBtn.controlSize = .small
        skipBtn.font = DesignTokens.fontMicro(10.5)
        skipBtn.horizontalPadding = 7
        skipBtn.verticalPadding = 2
        reviewBtn.controlSize = .small
        for v: NSView in [titleLbl, subLbl, skipBtn, reviewBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let btnY = floor((h - 22) / 2)
        reviewBtn.frame = NSRect(x: w - 86, y: btnY, width: 74, height: 22)
        skipBtn.frame = NSRect(x: reviewBtn.frame.minX - 54, y: btnY, width: 48, height: 22)
        let textW = max(80, skipBtn.frame.minX - 20)
        titleLbl.frame = NSRect(x: 12, y: floor(h * 0.5), width: textW, height: 15)
        subLbl.frame = NSRect(x: 12, y: 3, width: textW, height: 14)
        divider.frame = NSRect(x: 12, y: 0, width: max(0, w - 24), height: 0.5)
    }

    func configure(
        item: PendingInboxItem,
        row: Int,
        isLastRow: Bool,
        target: AnyObject?,
        skipAction: Selector,
        approveAction: Selector,
        theme: ResolvedTheme
    ) {
        titleLbl.stringValue = item.matchedURL.lastPathComponent
        titleLbl.textColor = theme.inkPrimary
        subLbl.stringValue = "规则「\(item.ruleName)」· \(item.proposedPlan.summary)"
        subLbl.textColor = theme.inkTertiary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)
        skipBtn.tag = row
        skipBtn.target = target
        skipBtn.action = skipAction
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
    private let modeBtn = GotooPillButton(title: "", style: .neutral, tooltip: "点击切换执行模式（先审后行 / 自动执行并记账）")
    private let astLbl = NSTextField(labelWithString: "")
    private let editBtn = GotooPillButton(title: "", symbol: "pencil", style: .ghost, compactIconOnly: true, tooltip: "编辑规则")
    private let deleteBtn = GotooPillButton(title: "", symbol: "trash", style: .ghost, compactIconOnly: true, tooltip: "删除规则")
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.lineBreakMode = .byTruncatingTail
        modeBtn.controlSize = .small
        modeBtn.font = DesignTokens.fontMicro(10)
        modeBtn.cornerRadius = 5
        modeBtn.horizontalPadding = 6
        modeBtn.verticalPadding = 1
        astLbl.font = DesignTokens.fontSmall(10.5)
        astLbl.lineBreakMode = .byTruncatingTail
        editBtn.controlSize = .small
        deleteBtn.controlSize = .small
        for v: NSView in [toggle, titleLbl, modeBtn, astLbl, editBtn, deleteBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let iconBtnY = floor((h - 24) / 2)
        toggle.frame = NSRect(x: 12, y: floor((h - 19) / 2), width: 34, height: 19)
        deleteBtn.frame = NSRect(x: w - 36, y: iconBtnY, width: 24, height: 24)
        editBtn.frame = NSRect(x: deleteBtn.frame.minX - 28, y: iconBtnY, width: 24, height: 24)
        titleLbl.frame = NSRect(x: 54, y: floor(h * 0.5), width: max(80, editBtn.frame.minX - 62), height: 15)
        let badgeW = max(72, ceil(modeBtn.intrinsicContentSize.width))
        modeBtn.frame = NSRect(x: 54, y: 2, width: badgeW, height: 18)
        let astX = modeBtn.frame.maxX + 6
        astLbl.frame = NSRect(x: astX, y: 4, width: max(60, editBtn.frame.minX - astX - 8), height: 14)
        divider.frame = NSRect(x: 54, y: 0, width: max(0, w - 66), height: 0.5)
    }

    func configure(
        rule: WatchRule,
        astSummary: String,
        row: Int,
        isLastRow: Bool,
        target: AnyObject?,
        toggleAction: Selector,
        modeAction: Selector,
        editAction: Selector,
        deleteAction: Selector,
        theme: ResolvedTheme
    ) {
        toggle.isOn = rule.isEnabled
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction

        titleLbl.stringValue = rule.naturalPrompt
        titleLbl.textColor = rule.isEnabled ? theme.inkPrimary : theme.inkTertiary

        modeBtn.title = rule.executionMode.rawValue
        modeBtn.style = (rule.executionMode == .autoWithJournal) ? .accent : .neutral
        modeBtn.tag = row
        modeBtn.target = target
        modeBtn.action = modeAction

        astLbl.stringValue = astSummary.replacingOccurrences(of: " · →", with: " →")
        astLbl.textColor = theme.inkTertiary

        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)

        editBtn.tag = row
        editBtn.target = target
        editBtn.action = editAction

        deleteBtn.tag = row
        deleteBtn.target = target
        deleteBtn.action = deleteAction
        needsLayout = true
    }
}
