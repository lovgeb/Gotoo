import AppKit
import GotooAI

@MainActor
private final class AutoInboxLayoutObserverView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// 自然语言「智能收件箱（Auto-Inbox）」窗口：待审变更收件箱 + 自然语言声明式规则管理器。
@MainActor
public final class AutoInboxRulesWindowController: NSWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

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
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    var confirmAutoTrashMode: ((WatchRule) -> Bool)?

    private enum AutoExecuteConfirmContext {
        case createNew
        case enableExisting
    }

    private var pendingItems: [PendingInboxItem] = []
    private var rules: [WatchRule] = []
    private var editingRule: WatchRule?
    private var activeTabIndex: Int = 0
    private var hasCompiledMessage = false
    private var hasPreviewError = false
    private var inlineStatusIsError = false
    private var isConfirmingDestructiveAction = false
    private var lastScanErrors: [String] = []

    private var announcementElement: Any { window ?? rootView.window ?? rootView }

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded }

    private let tabSeg = GotooSegmentedPill(titles: [
        GotooL10n.text("autoInbox.tab.pending", defaultValue: "Pending"),
        GotooL10n.text("autoInbox.tab.rules", defaultValue: "Rules"),
    ])
    private let scanNowIconBtn = IconToolButton(
        symbol: "arrow.clockwise",
        tooltip: GotooL10n.text(
            "autoInbox.scanNowTooltip",
            defaultValue: "Scan watched folders now using enabled rules"
        )
    )
    private let dismissAllIconBtn = IconToolButton(
        symbol: "trash",
        tooltip: GotooL10n.text(
            "autoInbox.dismissAllTooltip",
            defaultValue: "Clear pending suggestions (original files will not be deleted)"
        )
    )
    private let inlineStatusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5), alignment: .right)
    private let scanErrorsBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.viewErrors", defaultValue: "View Errors"),
        style: .destructive
    )

    // Tab 0: Pending Inbox
    private let pendingContainer = NSView(frame: .zero)
    private let pendingTable = GotooAccessibleTableView(frame: .zero)
    private let emptyPendingBox: PanelEmptyOverlayView
    private let approveAllBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.reviewChanges", defaultValue: "Review Changes"),
        style: .accent
    )

    // Tab 1: Natural Language Rules
    private let rulesContainer = AutoInboxLayoutObserverView(frame: .zero)
    private let rulesInputStrip = BackgroundView(frame: .zero)
    private let rulesInputHairline = HairlineView(frame: .zero)
    private let astPreviewStrip = BackgroundView(frame: .zero)
    private let astPreviewHairline = HairlineView(frame: .zero)
    private let promptField = GotooCapsuleTextField(frame: .zero)
    private let execModePop = GotooPopUpButton(frame: .zero)
    private let cancelEditBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.cancel", defaultValue: "Cancel"),
        style: .ghost
    )
    private let addRuleBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.addRule", defaultValue: "Add Rule"),
        style: .accent
    )
    private let ruleActionStack = NSStackView(frame: .zero)
    private let astPreviewLbl = NSTextField(
        labelWithString: GotooL10n.text(
            "autoInbox.rulePreviewPlaceholder",
            defaultValue: "Describe a rule in plain language to create an automatic filter"
        )
    )
    private let rulesTable = GotooAccessibleTableView(frame: .zero)
    private let emptyRulesBox = NSView(frame: .zero)
    private let emptyRulesIcon = NSImageView()
    private let emptyRulesTitle = NSTextField(
        labelWithString: GotooL10n.text(
            "autoInbox.emptyRulesTitle",
            defaultValue: "No auto-monitoring rules yet"
        )
    )
    private let emptyRulesPresetStack = NSStackView(frame: .zero)
    private let presetInvoiceBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.preset.invoiceTitle", defaultValue: "Archive PDF invoices by year"),
        symbol: "sparkles",
        style: .neutral
    )
    private let presetInstallerBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.preset.installerTitle", defaultValue: "Clean up installers older than 30 days"),
        symbol: "sparkles",
        style: .neutral
    )

    private var embeddedRulesScrollTopToAstConstraint: NSLayoutConstraint?
    private var embeddedRulesScrollTopToInputConstraint: NSLayoutConstraint?
    private var tabSegHeightConstraint: NSLayoutConstraint?
    private var inlineStatusHeightConstraint: NSLayoutConstraint?
    private var scanErrorsBtnHeightConstraint: NSLayoutConstraint?
    private var scanNowWidthConstraint: NSLayoutConstraint?
    private var scanNowHeightConstraint: NSLayoutConstraint?
    private var dismissAllWidthConstraint: NSLayoutConstraint?
    private var dismissAllHeightConstraint: NSLayoutConstraint?
    private var approveAllBtnHeightConstraint: NSLayoutConstraint?
    private var rulesInputStripMinHeightConstraint: NSLayoutConstraint?
    private var promptFieldHeightConstraint: NSLayoutConstraint?
    private var execModePopWidthConstraint: NSLayoutConstraint?
    private var execModePopHeightConstraint: NSLayoutConstraint?
    private var cancelEditBtnHeightConstraint: NSLayoutConstraint?
    private var addRuleBtnHeightConstraint: NSLayoutConstraint?
    private var astPreviewStripMinHeightConstraint: NSLayoutConstraint?
    private var emptyRulesIconWidthConstraint: NSLayoutConstraint?
    private var emptyRulesIconHeightConstraint: NSLayoutConstraint?
    private var presetInvoiceBtnHeightConstraint: NSLayoutConstraint?
    private var presetInstallerBtnHeightConstraint: NSLayoutConstraint?

    public init(engine: AutoInboxEngine, embedded: Bool = true) {
        _ = embedded
        self.engine = engine
        self.isEmbedded = true
        self.emptyPendingBox = PanelEmptyOverlayView(
            symbolName: "tray",
            title: GotooL10n.text("autoInbox.emptyPendingTitle", defaultValue: "No pending suggestions"),
            subtitle: GotooL10n.text(
                "autoInbox.emptyPendingSubtitle",
                defaultValue: "Click the scan icon above, or switch to Rules to create a natural-language rule"
            ),
            symbolPointSize: 18,
            iconBoxSize: 22,
            titleFontSize: 11.5
        )
        super.init(window: nil)
        buildUI()
        registerForThemeUpdates()
        reloadData()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .autoInbox)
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
            GotooSegmentedPill.Item(
                title: GotooL10n.text("autoInbox.tab.pending", defaultValue: "Pending"),
                tooltip: GotooL10n.text(
                    "autoInbox.tab.pendingTooltip",
                    defaultValue: "View auto-matched suggestions awaiting review"
                )
            ),
            GotooSegmentedPill.Item(
                title: GotooL10n.text("autoInbox.tab.rules", defaultValue: "Rules"),
                tooltip: GotooL10n.text(
                    "autoInbox.tab.rulesTooltip",
                    defaultValue: "Manage natural-language auto-monitoring rules"
                )
            ),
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
        let inlineStatusH = inlineStatusLabel.heightAnchor.constraint(equalToConstant: 22)
        inlineStatusHeightConstraint = inlineStatusH
        inlineStatusH.isActive = true

        let minTarget = DesignTokens.minPointerTarget

        scanErrorsBtn.font = DesignTokens.fontMicro(10.5)
        scanErrorsBtn.cornerRadius = DesignTokens.radiusControl
        scanErrorsBtn.horizontalPadding = 7
        scanErrorsBtn.verticalPadding = 2
        scanErrorsBtn.toolTip = GotooL10n.text(
            "autoInbox.viewErrorsTooltip",
            defaultValue: "View failure details from the most recent scan"
        )
        scanErrorsBtn.isHidden = true
        scanErrorsBtn.target = self
        scanErrorsBtn.action = #selector(showScanErrorDetails)
        scanErrorsBtn.translatesAutoresizingMaskIntoConstraints = false
        let scanErrorsH = scanErrorsBtn.heightAnchor.constraint(equalToConstant: minTarget)
        scanErrorsBtnHeightConstraint = scanErrorsH
        scanErrorsH.isActive = true

        scanNowIconBtn.symbolPointSize = 11
        scanNowIconBtn.onClick = { [weak self] in
            self?.scanAllNow()
        }
        scanNowIconBtn.translatesAutoresizingMaskIntoConstraints = false
        let scanNowW = scanNowIconBtn.widthAnchor.constraint(equalToConstant: minTarget)
        let scanNowH = scanNowIconBtn.heightAnchor.constraint(equalToConstant: minTarget)
        scanNowWidthConstraint = scanNowW
        scanNowHeightConstraint = scanNowH
        NSLayoutConstraint.activate([scanNowW, scanNowH])

        dismissAllIconBtn.symbolPointSize = 10.5
        dismissAllIconBtn.isHidden = true
        dismissAllIconBtn.onClick = { [weak self] in
            self?.clearAllPending()
        }
        dismissAllIconBtn.translatesAutoresizingMaskIntoConstraints = false
        let dismissAllW = dismissAllIconBtn.widthAnchor.constraint(equalToConstant: minTarget)
        let dismissAllH = dismissAllIconBtn.heightAnchor.constraint(equalToConstant: minTarget)
        dismissAllWidthConstraint = dismissAllW
        dismissAllHeightConstraint = dismissAllH
        NSLayoutConstraint.activate([dismissAllW, dismissAllH])

        approveAllBtn.title = GotooL10n.text("autoInbox.reviewChanges", defaultValue: "Review Changes")
        approveAllBtn.symbolName = "checkmark.circle"
        approveAllBtn.font = DesignTokens.fontMicro(10.5)
        approveAllBtn.cornerRadius = DesignTokens.radiusControl
        approveAllBtn.horizontalPadding = 7
        approveAllBtn.verticalPadding = 2
        approveAllBtn.symbolPointSize = 10
        approveAllBtn.toolTip = GotooL10n.text(
            "autoInbox.reviewChangesTooltip",
            defaultValue: "Review all pending suggestions together in the change preview window"
        )
        approveAllBtn.isHidden = true
        approveAllBtn.target = self
        approveAllBtn.action = #selector(approveAllPending)
        approveAllBtn.translatesAutoresizingMaskIntoConstraints = false
        let approveAllH = approveAllBtn.heightAnchor.constraint(equalToConstant: minTarget)
        approveAllBtnHeightConstraint = approveAllH
        approveAllH.isActive = true

        let rightStack = NSStackView(views: [inlineStatusLabel, scanErrorsBtn, scanNowIconBtn, dismissAllIconBtn, approveAllBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 4
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let tabSegH = tabSeg.heightAnchor.constraint(equalToConstant: minTarget)
        tabSegHeightConstraint = tabSegH

        embeddedHeaderAccessoryView.addSubview(tabSeg)
        embeddedHeaderAccessoryView.addSubview(rightStack)
        NSLayoutConstraint.activate([
            tabSeg.leadingAnchor.constraint(equalTo: embeddedHeaderAccessoryView.leadingAnchor),
            tabSeg.centerYAnchor.constraint(equalTo: embeddedHeaderAccessoryView.centerYAnchor),
            tabSegH,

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
        GotooAccessibilityHelpers.labelTable(
            pendingTable,
            label: GotooL10n.text(
                "autoInbox.pendingTable.accessibilityLabel",
                defaultValue: "Pending auto-organize suggestions list"
            )
        )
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
        rulesInputStrip.cornerRadius = DesignTokens.radiusNone
        rulesInputStrip.translatesAutoresizingMaskIntoConstraints = false
        rulesInputHairline.translatesAutoresizingMaskIntoConstraints = false
        rulesInputStrip.addSubview(rulesInputHairline)

        promptField.placeholderString = GotooL10n.text(
            "autoInbox.promptField.placeholder",
            defaultValue: "Describe a rule in plain language, press ↵ to add…"
        )
        promptField.setAccessibilityLabel(
            GotooL10n.text("autoInbox.promptField.accessibilityLabel", defaultValue: "Smart Inbox rule description")
        )
        promptField.font = DesignTokens.fontBody(12)
        promptField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        promptField.onTextChanged = { [weak self] _ in self?.promptTextChanged() }
        promptField.onSubmit = { [weak self] _ in self?.addRuleClicked() }

        let execModeLabel = GotooL10n.text(
            "autoInbox.execMode.accessibilityLabel",
            defaultValue: "Action when rule matches"
        )
        execModePop.setCases(RuleExecutionMode.allCases, selected: .reviewFirst, title: \.localizedTitle)
        execModePop.setAccessibilityLabel(execModeLabel)
        execModePop.toolTip = execModeLabel

        cancelEditBtn.font = DesignTokens.fontMicro(10.5)
        cancelEditBtn.cornerRadius = 5
        cancelEditBtn.horizontalPadding = 7
        cancelEditBtn.verticalPadding = 2
        cancelEditBtn.toolTip = GotooL10n.text(
            "autoInbox.cancelEditTooltip",
            defaultValue: "Cancel editing current rule (Esc)"
        )
        cancelEditBtn.target = self
        cancelEditBtn.action = #selector(cancelEditingRuleAction)
        cancelEditBtn.isHidden = true
        cancelEditBtn.translatesAutoresizingMaskIntoConstraints = false

        addRuleBtn.title = GotooL10n.text("autoInbox.addRuleShort", defaultValue: "Add")
        addRuleBtn.symbolName = "plus"
        addRuleBtn.font = DesignTokens.fontMicro(10.5)
        addRuleBtn.cornerRadius = DesignTokens.radiusControl
        addRuleBtn.horizontalPadding = 7
        addRuleBtn.verticalPadding = 2
        addRuleBtn.symbolPointSize = 9.5
        addRuleBtn.toolTip = GotooL10n.text(
            "autoInbox.addRuleTooltip",
            defaultValue: "Create a local monitoring rule from your description (↵)"
        )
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

        astPreviewStrip.cornerRadius = DesignTokens.radiusNone
        astPreviewStrip.isHidden = true
        astPreviewStrip.translatesAutoresizingMaskIntoConstraints = false
        astPreviewHairline.translatesAutoresizingMaskIntoConstraints = false
        astPreviewLbl.font = DesignTokens.fontSmall(10.5)
        astPreviewLbl.maximumNumberOfLines = 0
        astPreviewLbl.lineBreakMode = .byWordWrapping
        astPreviewLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        astPreviewLbl.translatesAutoresizingMaskIntoConstraints = false
        astPreviewStrip.addSubview(astPreviewLbl)
        astPreviewStrip.addSubview(astPreviewHairline)

        configureTable(rulesTable, identifier: "rule", rowHeight: 48)
        GotooAccessibilityHelpers.labelTable(
            rulesTable,
            label: GotooL10n.text("autoInbox.rulesTable.accessibilityLabel", defaultValue: "Auto-organize rules list")
        )
        let rulesScroll = DualHostWindowChrome.makeBorderlessScrollView(documentView: rulesTable)
        configureEmptyRulesBox()

        rulesContainer.onLayout = { [weak self] in
            self?.updateEmptyRulesPresetLayout()
        }

        for v: NSView in [rulesInputStrip, astPreviewStrip, rulesScroll, emptyRulesBox] {
            rulesContainer.addSubview(v)
        }

        let topToAst = rulesScroll.topAnchor.constraint(equalTo: astPreviewStrip.bottomAnchor)
        let topToInput = rulesScroll.topAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor)
        embeddedRulesScrollTopToAstConstraint = topToAst
        embeddedRulesScrollTopToInputConstraint = topToInput
        topToAst.isActive = false
        topToInput.isActive = true

        let rulesInputMinH = rulesInputStrip.heightAnchor.constraint(greaterThanOrEqualToConstant: 34)
        rulesInputStripMinHeightConstraint = rulesInputMinH
        let promptH = promptField.heightAnchor.constraint(equalToConstant: minTarget)
        promptFieldHeightConstraint = promptH
        let execPopW = execModePop.widthAnchor.constraint(equalToConstant: 148)
        execPopW.priority = .defaultHigh
        execModePopWidthConstraint = execPopW
        let execPopH = execModePop.heightAnchor.constraint(equalToConstant: minTarget)
        execModePopHeightConstraint = execPopH
        let cancelH = cancelEditBtn.heightAnchor.constraint(equalToConstant: minTarget)
        cancelEditBtnHeightConstraint = cancelH
        let addH = addRuleBtn.heightAnchor.constraint(equalToConstant: minTarget)
        addRuleBtnHeightConstraint = addH
        let astStripMinH = astPreviewStrip.heightAnchor.constraint(greaterThanOrEqualToConstant: 22)
        astPreviewStripMinHeightConstraint = astStripMinH

        NSLayoutConstraint.activate([
            rulesInputStrip.topAnchor.constraint(equalTo: rulesContainer.topAnchor),
            rulesInputStrip.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            rulesInputStrip.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            rulesInputMinH,

            promptField.leadingAnchor.constraint(equalTo: rulesInputStrip.leadingAnchor, constant: 10),
            promptField.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            promptField.topAnchor.constraint(greaterThanOrEqualTo: rulesInputStrip.topAnchor, constant: 5),
            promptField.bottomAnchor.constraint(lessThanOrEqualTo: rulesInputStrip.bottomAnchor, constant: -5),
            promptField.trailingAnchor.constraint(equalTo: execModePop.leadingAnchor, constant: -6),
            promptH,

            execModePop.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            execModePop.topAnchor.constraint(greaterThanOrEqualTo: rulesInputStrip.topAnchor, constant: 5),
            execModePop.bottomAnchor.constraint(lessThanOrEqualTo: rulesInputStrip.bottomAnchor, constant: -5),
            execModePop.trailingAnchor.constraint(equalTo: ruleActionStack.leadingAnchor, constant: -6),
            execPopW,
            execModePop.widthAnchor.constraint(lessThanOrEqualTo: rulesInputStrip.widthAnchor, multiplier: 0.45),
            execPopH,

            cancelH,
            addH,
            ruleActionStack.centerYAnchor.constraint(equalTo: rulesInputStrip.centerYAnchor),
            ruleActionStack.topAnchor.constraint(greaterThanOrEqualTo: rulesInputStrip.topAnchor, constant: 5),
            ruleActionStack.bottomAnchor.constraint(lessThanOrEqualTo: rulesInputStrip.bottomAnchor, constant: -5),
            ruleActionStack.trailingAnchor.constraint(equalTo: rulesInputStrip.trailingAnchor, constant: -10),

            rulesInputHairline.leadingAnchor.constraint(equalTo: rulesInputStrip.leadingAnchor),
            rulesInputHairline.trailingAnchor.constraint(equalTo: rulesInputStrip.trailingAnchor),
            rulesInputHairline.bottomAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor),
            rulesInputHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            astPreviewStrip.topAnchor.constraint(equalTo: rulesInputStrip.bottomAnchor),
            astPreviewStrip.leadingAnchor.constraint(equalTo: rulesContainer.leadingAnchor),
            astPreviewStrip.trailingAnchor.constraint(equalTo: rulesContainer.trailingAnchor),
            astStripMinH,

            astPreviewLbl.leadingAnchor.constraint(equalTo: astPreviewStrip.leadingAnchor, constant: 10),
            astPreviewLbl.trailingAnchor.constraint(equalTo: astPreviewStrip.trailingAnchor, constant: -10),
            astPreviewLbl.topAnchor.constraint(equalTo: astPreviewStrip.topAnchor, constant: 4),
            astPreviewLbl.bottomAnchor.constraint(equalTo: astPreviewStrip.bottomAnchor, constant: -4),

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
        DesignTokens.configureScaledRowHeight(rowHeight, for: tableView)
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
    }

    private func configureEmptyRulesBox() {
        updateEmptyRulesIconImage()
        emptyRulesIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyRulesTitle.font = DesignTokens.fontMedium(11.5)
        emptyRulesTitle.alignment = .center
        emptyRulesTitle.maximumNumberOfLines = 0
        emptyRulesTitle.lineBreakMode = .byWordWrapping
        emptyRulesTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (btn, sel, tip) in [
            (
                presetInvoiceBtn,
                #selector(applyInvoicePreset),
                GotooL10n.text(
                    "autoInbox.preset.invoiceTooltip",
                    defaultValue: "Fill in an example natural-language archiving rule"
                )
            ),
            (
                presetInstallerBtn,
                #selector(applyInstallerPreset),
                GotooL10n.text(
                    "autoInbox.preset.installerTooltip",
                    defaultValue: "Fill in an example scheduled installer cleanup rule"
                )
            ),
        ] {
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = DesignTokens.radiusControl
            btn.horizontalPadding = 8
            btn.verticalPadding = 3
            btn.symbolPointSize = 10
            btn.toolTip = tip
            btn.target = self
            btn.action = sel
            btn.translatesAutoresizingMaskIntoConstraints = false
        }

        emptyRulesPresetStack.orientation = .horizontal
        emptyRulesPresetStack.alignment = .centerY
        emptyRulesPresetStack.spacing = 6
        emptyRulesPresetStack.setViews([presetInvoiceBtn, presetInstallerBtn], in: .leading)
        emptyRulesPresetStack.translatesAutoresizingMaskIntoConstraints = false

        let presetInvoiceH = presetInvoiceBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget)
        let presetInstallerH = presetInstallerBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget)
        presetInvoiceBtnHeightConstraint = presetInvoiceH
        presetInstallerBtnHeightConstraint = presetInstallerH

        emptyRulesBox.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [emptyRulesIcon, emptyRulesTitle, emptyRulesPresetStack] {
            v.translatesAutoresizingMaskIntoConstraints = false
            emptyRulesBox.addSubview(v)
        }
        let iconSz = DesignTokens.scaledDimension(20)
        let iconW = emptyRulesIcon.widthAnchor.constraint(equalToConstant: iconSz)
        let iconH = emptyRulesIcon.heightAnchor.constraint(equalToConstant: iconSz)
        emptyRulesIconWidthConstraint = iconW
        emptyRulesIconHeightConstraint = iconH
        NSLayoutConstraint.activate([
            emptyRulesIcon.topAnchor.constraint(equalTo: emptyRulesBox.topAnchor),
            emptyRulesIcon.centerXAnchor.constraint(equalTo: emptyRulesBox.centerXAnchor),
            iconW,
            iconH,
            emptyRulesTitle.topAnchor.constraint(equalTo: emptyRulesIcon.bottomAnchor, constant: 3),
            emptyRulesTitle.centerXAnchor.constraint(equalTo: emptyRulesBox.centerXAnchor),
            emptyRulesTitle.leadingAnchor.constraint(greaterThanOrEqualTo: emptyRulesBox.leadingAnchor),
            emptyRulesTitle.trailingAnchor.constraint(lessThanOrEqualTo: emptyRulesBox.trailingAnchor),
            emptyRulesPresetStack.topAnchor.constraint(equalTo: emptyRulesTitle.bottomAnchor, constant: 6),
            emptyRulesPresetStack.centerXAnchor.constraint(equalTo: emptyRulesBox.centerXAnchor),
            emptyRulesPresetStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyRulesBox.leadingAnchor),
            emptyRulesPresetStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyRulesBox.trailingAnchor),
            emptyRulesPresetStack.bottomAnchor.constraint(equalTo: emptyRulesBox.bottomAnchor),
            presetInvoiceH,
            presetInstallerH,
        ])
        updateEmptyRulesPresetLayout()
        rebuildKeyViewLoop()
    }

    private func updateEmptyRulesIconImage() {
        if let img = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: DesignTokens.scaledDimension(18), weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            emptyRulesIcon.image = styled
        }
    }

    private func updateEmptyRulesPresetLayout() {
        let invoiceW = ceil(presetInvoiceBtn.intrinsicContentSize.width)
        let installerW = ceil(presetInstallerBtn.intrinsicContentSize.width)
        let horizontalNeeded = invoiceW + installerW + emptyRulesPresetStack.spacing + 24
        let availableW = rulesContainer.bounds.width
        let shouldStackVertically =
            DesignTokens.activeTextScale > 1.0
            || (availableW > 0 && availableW < horizontalNeeded)
        let targetOrientation: NSUserInterfaceLayoutOrientation = shouldStackVertically ? .vertical : .horizontal
        if emptyRulesPresetStack.orientation != targetOrientation {
            emptyRulesPresetStack.orientation = targetOrientation
            emptyRulesPresetStack.alignment = shouldStackVertically ? .centerX : .centerY
            emptyRulesBox.needsLayout = true
        }
    }

    private func scaledExecModePopWidth() -> CGFloat {
        let font = DesignTokens.fontSmall(12)
        let maxTitleW = RuleExecutionMode.allCases.reduce(CGFloat(0)) { partial, mode in
            let w = (mode.localizedTitle as NSString).size(withAttributes: [.font: font]).width
            return max(partial, ceil(w))
        }
        let baseWidth: CGFloat = 148
        if DesignTokens.activeTextScale <= 1.0 {
            return max(baseWidth, maxTitleW + 34)
        }
        return max(DesignTokens.scaledDimension(baseWidth), maxTitleW + 40)
    }

    public func rebuildKeyViewLoop() {
        DualHostWindowChrome.rebuildKeyViewLoop(
            window: window,
            rootView: rootView,
            isEmbedded: isEmbedded,
            onEmbeddedRebuild: onKeyViewLoopNeedsRebuild
        )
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
        inlineStatusLabel.textColor = inlineStatusIsError ? theme.danger : theme.inkTertiary
        if hasPreviewError {
            astPreviewLbl.textColor = theme.danger
        } else {
            astPreviewLbl.textColor =
                promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasCompiledMessage
                ? theme.inkTertiary
                : theme.accent
        }
        rulesInputStrip.backgroundColor = theme.surfaceBackground
        rulesInputHairline.lineColor = theme.hairline
        astPreviewStrip.backgroundColor = theme.surfaceBackground
        astPreviewHairline.lineColor = theme.hairline
        scanErrorsBtn.needsDisplay = true
        scanNowIconBtn.needsDisplay = true
        dismissAllIconBtn.needsDisplay = true
        emptyPendingBox.applyTheme(theme)
        emptyRulesIcon.contentTintColor = theme.inkTertiary
        emptyRulesTitle.textColor = theme.inkSecondary
        presetInvoiceBtn.needsDisplay = true
        presetInstallerBtn.needsDisplay = true
        tabSeg.applyTheme()
        approveAllBtn.needsDisplay = true
        cancelEditBtn.needsDisplay = true
        addRuleBtn.needsDisplay = true
        execModePop.applyTheme()
        applyTextScale()
    }

    public func applyTextScale() {
        let isScaled = DesignTokens.activeTextScale > 1.0
        let scaledTarget = DesignTokens.scaledDimension(DesignTokens.minPointerTarget)

        tabSeg.applyTextScale()
        tabSegHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(tabSeg.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        let inlineFont = DesignTokens.fontSmall(10.5)
        inlineStatusLabel.font = inlineFont
        let inlineLineH = ceil(inlineFont.ascender - inlineFont.descender)
        inlineStatusHeightConstraint?.constant =
            isScaled
            ? max(DesignTokens.scaledDimension(22), inlineLineH + 6)
            : 22

        scanErrorsBtn.font = DesignTokens.fontMicro(10.5)
        scanErrorsBtn.invalidateIntrinsicContentSize()
        scanErrorsBtnHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(scanErrorsBtn.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        scanNowIconBtn.symbolPointSize = DesignTokens.scaledDimension(11)
        scanNowWidthConstraint?.constant = scaledTarget
        scanNowHeightConstraint?.constant = scaledTarget

        dismissAllIconBtn.symbolPointSize = DesignTokens.scaledDimension(10.5)
        dismissAllWidthConstraint?.constant = scaledTarget
        dismissAllHeightConstraint?.constant = scaledTarget

        approveAllBtn.font = DesignTokens.fontMicro(10.5)
        approveAllBtn.symbolPointSize = DesignTokens.scaledDimension(10)
        approveAllBtn.invalidateIntrinsicContentSize()
        approveAllBtnHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(approveAllBtn.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        rulesInputStripMinHeightConstraint?.constant = DesignTokens.scaledDimension(34)

        promptField.font = DesignTokens.fontBody(12)
        promptField.applyTextScale()
        promptFieldHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(promptField.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        execModePop.applyTextScale()
        execModePopWidthConstraint?.constant = scaledExecModePopWidth()
        execModePopHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(execModePop.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        cancelEditBtn.font = DesignTokens.fontMicro(10.5)
        cancelEditBtn.invalidateIntrinsicContentSize()
        cancelEditBtnHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(cancelEditBtn.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        addRuleBtn.font = DesignTokens.fontMicro(10.5)
        addRuleBtn.symbolPointSize = DesignTokens.scaledDimension(9.5)
        addRuleBtn.invalidateIntrinsicContentSize()
        addRuleBtnHeightConstraint?.constant =
            isScaled
            ? max(scaledTarget, ceil(addRuleBtn.intrinsicContentSize.height))
            : DesignTokens.minPointerTarget

        astPreviewStripMinHeightConstraint?.constant = DesignTokens.scaledDimension(22)
        astPreviewLbl.font = DesignTokens.fontSmall(10.5)

        emptyPendingBox.applyTextScale()

        let emptyIconSize = DesignTokens.scaledDimension(20)
        emptyRulesIconWidthConstraint?.constant = emptyIconSize
        emptyRulesIconHeightConstraint?.constant = emptyIconSize
        updateEmptyRulesIconImage()
        emptyRulesTitle.font = DesignTokens.fontMedium(11.5)
        presetInvoiceBtn.font = DesignTokens.fontMicro(10.5)
        presetInvoiceBtn.symbolPointSize = DesignTokens.scaledDimension(10)
        presetInvoiceBtn.invalidateIntrinsicContentSize()
        presetInvoiceBtnHeightConstraint?.constant = scaledTarget
        presetInstallerBtn.font = DesignTokens.fontMicro(10.5)
        presetInstallerBtn.symbolPointSize = DesignTokens.scaledDimension(10)
        presetInstallerBtn.invalidateIntrinsicContentSize()
        presetInstallerBtnHeightConstraint?.constant = scaledTarget
        updateEmptyRulesPresetLayout()

        pendingTable.rowHeight = DesignTokens.scaledRowHeight(38)
        rulesTable.rowHeight = DesignTokens.scaledRowHeight(48)
        if pendingTable.numberOfRows > 0 {
            pendingTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<pendingTable.numberOfRows))
        }
        if rulesTable.numberOfRows > 0 {
            rulesTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rulesTable.numberOfRows))
        }
        pendingTable.reloadData()
        rulesTable.reloadData()
        embeddedHeaderAccessoryView.needsLayout = true
        rootView.needsLayout = true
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
        reloadData(reportErrors: true)
    }

    private func reloadData(reportErrors: Bool) {
        var loadErrors: [String] = []
        do {
            pendingItems = try engine.listPendingItems()
        } catch {
            loadErrors.append(error.localizedDescription)
        }
        do {
            rules = try engine.listRules()
        } catch {
            loadErrors.append(error.localizedDescription)
        }
        pendingTable.reloadData()
        rulesTable.reloadData()
        emptyPendingBox.isHidden = !pendingItems.isEmpty
        emptyRulesBox.isHidden = !rules.isEmpty
        tabSeg.setTitle(
            pendingItems.isEmpty
                ? GotooL10n.text("autoInbox.tab.pending", defaultValue: "Pending")
                : String(
                    format: GotooL10n.text("autoInbox.tab.pendingCount", defaultValue: "Pending %d"),
                    pendingItems.count
                ),
            at: 0
        )
        tabSeg.setTitle(
            rules.isEmpty
                ? GotooL10n.text("autoInbox.tab.rules", defaultValue: "Rules")
                : String(
                    format: GotooL10n.text("autoInbox.tab.rulesCount", defaultValue: "Rules %d"),
                    rules.count
                ),
            at: 1
        )
        syncEmbeddedHeaderActions()
        if reportErrors, !loadErrors.isEmpty {
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.loadFailed", defaultValue: "Failed to load inbox data: %@"),
                    loadErrors.joined(separator: "; ")
                )
            )
        }
        rebuildKeyViewLoop()
    }

    private func showInlineError(_ message: String) {
        inlineStatusIsError = true
        inlineStatusLabel.textColor = AppState.shared.resolvedTheme.danger
        inlineStatusLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
    }

    private func clearInlineErrorIfNeeded() {
        guard inlineStatusIsError && lastScanErrors.isEmpty else { return }
        inlineStatusIsError = false
        inlineStatusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        inlineStatusLabel.stringValue = ""
        inlineStatusLabel.isHidden = true
    }

    public override func cancelOperation(_ sender: Any?) {
        if editingRule != nil {
            cancelEditingRule()
            return
        }
        announcementService.cancelPending(for: .autoInbox)
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    private func updateEditingButtonState() {
        let isEditing = editingRule != nil
        cancelEditBtn.isHidden = !isEditing
        if isEmbedded {
            addRuleBtn.title =
                isEditing
                ? GotooL10n.text("autoInbox.saveRuleShort", defaultValue: "Save")
                : GotooL10n.text("autoInbox.addRuleShort", defaultValue: "Add")
            addRuleBtn.symbolName = isEditing ? "checkmark" : "plus"
        } else {
            addRuleBtn.title =
                isEditing
                ? GotooL10n.text("autoInbox.saveRuleChanges", defaultValue: "Save Changes")
                : GotooL10n.text("autoInbox.addRule", defaultValue: "Add Rule")
            addRuleBtn.symbolName = nil
        }
        addRuleBtn.toolTip =
            isEditing
            ? GotooL10n.text("autoInbox.saveRuleTooltip", defaultValue: "Save changes to this monitoring rule (↵)")
            : GotooL10n.text(
                "autoInbox.addRuleTooltip",
                defaultValue: "Create a local monitoring rule from your description (↵)"
            )
        addRuleBtn.needsDisplay = true
        cancelEditBtn.needsDisplay = true
    }

    private func beginEditingRule(_ rule: WatchRule) {
        editingRule = rule
        promptField.showsValidationError = false
        promptField.stringValue = rule.naturalPrompt
        execModePop.selectCase(rule.executionMode, in: RuleExecutionMode.allCases)
        updateEditingButtonState()
        promptTextChanged()
        if let activeWindow = DualHostWindowChrome.activeWindow(window: window, rootView: rootView) {
            activeWindow.makeFirstResponder(promptField.textField)
        }
    }

    private func cancelEditingRule() {
        editingRule = nil
        promptField.showsValidationError = false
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

    private func requestAutoExecutionConfirmation(
        for rule: WatchRule,
        context: AutoExecuteConfirmContext,
        onConfirmed: @escaping @MainActor () -> Void
    ) {
        if hasSynchronousConfirmHook(for: rule) {
            guard confirmAutoExecute(for: rule) else { return }
            onConfirmed()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.confirmAutoExecuteViaSheet(for: rule, context: context) else { return }
            onConfirmed()
        }
    }

    private func confirmAutoExecuteViaSheet(for rule: WatchRule, context: AutoExecuteConfirmContext) async -> Bool {
        let title: String
        let message: String
        let confirmTitle: String
        let cancelTitle: String
        if rule.ast.actionKind == .moveToTrash {
            title = GotooL10n.text(
                "autoInbox.confirmAutoTrash.title",
                defaultValue: "Enable auto-execute for Trash rule?"
            )
            message = String(
                format: GotooL10n.text(
                    "autoInbox.confirmAutoTrash.message",
                    defaultValue: "Files matching \"%@\" will automatically move to Trash and be logged in the Activity Timeline (you can undo anytime)."
                ),
                rule.name
            )
            confirmTitle = GotooL10n.text("autoInbox.confirmAutoTrash.confirm", defaultValue: "Enable Auto-Execute")
            cancelTitle = GotooL10n.text("autoInbox.confirmAutoTrash.cancel", defaultValue: "Keep Review First")
        } else {
            title = GotooL10n.text("autoInbox.confirmAutoRule.title", defaultValue: "Enable auto-execute rule?")
            message = String(
                format: GotooL10n.text(
                    "autoInbox.confirmAutoRule.message",
                    defaultValue:
                        "Files matching this rule will skip preview review and run automatically (%@). All completed changes are logged in the Activity Timeline and can be undone with one click."
                ),
                WatchRuleCompiler.describeAST(rule.ast)
            )
            confirmTitle =
                context == .createNew
                ? GotooL10n.text("autoInbox.confirmAutoRule.confirm", defaultValue: "Confirm & Add")
                : GotooL10n.text("autoInbox.confirmAutoTrash.confirm", defaultValue: "Enable Auto-Execute")
            cancelTitle =
                context == .createNew
                ? GotooL10n.text("autoInbox.cancel", defaultValue: "Cancel")
                : GotooL10n.text("autoInbox.confirmAutoTrash.cancel", defaultValue: "Keep Review First")
        }
        return await WindowSheetCoordinator.confirm(
            in: self.rootView.window ?? self.promptField.window ?? self.window,
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            style: .warning
        )
    }

    @objc private func applyInvoicePreset() {
        promptField.stringValue = GotooL10n.text(
            "autoInbox.preset.invoicePrompt",
            defaultValue: "Archive PDF invoices in ~/Downloads by year to ~/Documents/Finance/{YYYY}"
        )
        promptTextChanged()
    }

    @objc private func applyInstallerPreset() {
        promptField.stringValue = GotooL10n.text(
            "autoInbox.preset.installerPrompt",
            defaultValue: "Move dmg/pkg installers in ~/Downloads older than 30 days to Trash"
        )
        promptTextChanged()
    }

    internal func setPromptTextForTesting(_ text: String) {
        promptField.stringValue = text
        promptTextChanged()
    }

    internal func applyScanSummaryForTesting(pending: Int, succeeded: Int, skipped: Int, errors: Int) {
        let summaryText = Self.formatScanSummary(
            pendingCount: pending,
            succeededCount: succeeded,
            skippedCount: skipped,
            errorCount: errors
        )
        let priority: NSAccessibilityPriorityLevel = errors > 0 ? .high : .medium
        inlineStatusLabel.setAccessibleStatus(
            summaryText,
            priority: priority,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
    }

    @objc private func promptTextChanged() {
        let theme = AppState.shared.resolvedTheme
        let p = promptField.stringValue
        hasCompiledMessage = false
        hasPreviewError = false
        promptField.showsValidationError = false
        guard !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            astPreviewLbl.textColor = theme.inkTertiary
            astPreviewLbl.stringValue = GotooL10n.text(
                "autoInbox.rulePreviewPlaceholder",
                defaultValue: "Describe a rule in plain language to create an automatic filter"
            )
            announcementService.cancelPending(for: .autoInbox)
            updateAstPreviewVisibility()
            return
        }
        let compiled = WatchRuleCompiler.compile(prompt: p)
        let previewFormat =
            editingRule != nil
            ? GotooL10n.text("autoInbox.preview.editPrefix", defaultValue: "Edit preview: %@")
            : GotooL10n.text("autoInbox.preview.rulePrefix", defaultValue: "Rule preview: %@")
        astPreviewLbl.textColor = theme.accent
        astPreviewLbl.setAccessibleStatus(
            String(format: previewFormat, WatchRuleCompiler.describeAST(compiled.ast)),
            priority: .low,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        updateAstPreviewVisibility()
    }

    @objc private func addRuleClicked() {
        let prompt = promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            let errorMessage = GotooL10n.text(
                "autoInbox.error.emptyPrompt",
                defaultValue: "Enter a rule description before adding a rule"
            )
            hasPreviewError = true
            hasCompiledMessage = true
            promptField.showsValidationError = true
            astPreviewLbl.textColor = AppState.shared.resolvedTheme.danger
            astPreviewLbl.setAccessibleStatus(
                errorMessage,
                priority: .high,
                channel: .autoInbox,
                service: announcementService,
                element: announcementElement
            )
            updateAstPreviewVisibility()
            if let activeWindow = DualHostWindowChrome.activeWindow(window: window, rootView: rootView) {
                activeWindow.makeFirstResponder(promptField.textField)
            }
            return
        }
        let mode = execModePop.selectedCase(from: RuleExecutionMode.allCases) ?? .reviewFirst
        let fallbackDir = editingRule.map { URL(fileURLWithPath: $0.watchDirectory) } ?? AppState.activeWindowState.activePane?.currentURL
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
            let context: AutoExecuteConfirmContext = wasEditing ? .enableExisting : .createNew
            requestAutoExecutionConfirmation(for: ruleToSave, context: context) { [weak self] in
                self?.commitSavedRule(ruleToSave, wasEditing: wasEditing)
            }
            return
        }
        commitSavedRule(ruleToSave, wasEditing: wasEditing)
    }

    private func commitSavedRule(_ ruleToSave: WatchRule, wasEditing: Bool) {
        do {
            try engine.saveRule(ruleToSave)
        } catch {
            hasPreviewError = true
            hasCompiledMessage = true
            astPreviewLbl.textColor = AppState.shared.resolvedTheme.danger
            astPreviewLbl.setAccessibleStatus(
                String(
                    format: GotooL10n.text("autoInbox.error.saveRuleFailed", defaultValue: "Failed to save rule: %@"),
                    error.localizedDescription
                ),
                priority: .high,
                channel: .autoInbox,
                service: announcementService,
                element: announcementElement
            )
            updateAstPreviewVisibility()
            return
        }
        hasPreviewError = false
        promptField.showsValidationError = false
        editingRule = nil
        promptField.stringValue = ""
        updateEditingButtonState()
        hasCompiledMessage = true
        astPreviewLbl.textColor = AppState.shared.resolvedTheme.accent
        let statusFormat =
            wasEditing
            ? GotooL10n.text("autoInbox.status.ruleUpdated", defaultValue: "Rule updated: %@")
            : GotooL10n.text("autoInbox.status.ruleAdded", defaultValue: "Rule added: %@")
        astPreviewLbl.setAccessibleStatus(
            String(format: statusFormat, WatchRuleCompiler.describeAST(ruleToSave.ast)),
            priority: .medium,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        updateAstPreviewVisibility()
        clearInlineErrorIfNeeded()
        reloadData()
        onRulesChanged?()
    }

    public static func formatScanSummary(
        pendingCount: Int,
        succeededCount: Int,
        skippedCount: Int,
        errorCount: Int
    ) -> String {
        String(
            format: GotooL10n.text(
                "autoInbox.scanSummary",
                defaultValue: "Scan complete: %d pending · %d auto-run · %d skipped · %d failed"
            ),
            pendingCount,
            succeededCount,
            skippedCount,
            errorCount
        )
    }

    @objc private func scanAllNow() {
        scanNowIconBtn.isEnabled = false
        lastScanErrors = []
        scanErrorsBtn.isHidden = true
        inlineStatusIsError = false
        inlineStatusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        inlineStatusLabel.setAccessibleStatus(
            GotooL10n.text("autoInbox.scanning", defaultValue: "Scanning…"),
            priority: .low,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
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
                self.scanNowIconBtn.isEnabled = true
                self.reloadData()
                self.applyScanCompletion(
                    pendingCount: self.pendingItems.count,
                    succeededCount: totalSucceeded,
                    skippedCount: totalSkipped,
                    errors: totalErrors
                )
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

    private func applyScanCompletion(
        pendingCount: Int,
        succeededCount: Int,
        skippedCount: Int,
        errors: [String]
    ) {
        lastScanErrors = errors
        scanErrorsBtn.isHidden = errors.isEmpty
        inlineStatusIsError = !errors.isEmpty
        inlineStatusLabel.textColor =
            errors.isEmpty
            ? AppState.shared.resolvedTheme.inkTertiary
            : AppState.shared.resolvedTheme.danger
        let summaryText = Self.formatScanSummary(
            pendingCount: pendingCount,
            succeededCount: succeededCount,
            skippedCount: skippedCount,
            errorCount: errors.count
        )
        let completionPriority: NSAccessibilityPriorityLevel = errors.isEmpty ? .medium : .high
        inlineStatusLabel.setAccessibleStatus(
            summaryText,
            priority: completionPriority,
            channel: .autoInbox,
            service: announcementService,
            element: announcementElement
        )
        inlineStatusLabel.isHidden = false
        rebuildKeyViewLoop()
    }

    @objc private func showScanErrorDetails() {
        guard !lastScanErrors.isEmpty else { return }
        let numbered = lastScanErrors.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        WindowSheetCoordinator.inform(
            in: self.rootView.window ?? self.window,
            title: String(
                format: GotooL10n.text("autoInbox.scanErrors.title", defaultValue: "Auto-Scan Failures (%d)"),
                lastScanErrors.count
            ),
            message: numbered,
            okTitle: GotooL10n.text("common.ok", defaultValue: "OK"),
            style: .warning
        )
    }

    @objc private func approveAllPending() {
        guard !pendingItems.isEmpty else { return }
        let ops = pendingItems.flatMap { $0.proposedPlan.operations }
        let itemOperationIDs = Dictionary(
            uniqueKeysWithValues: pendingItems.map { ($0.id, $0.proposedPlan.operations.map(\.id)) }
        )
        let combined = AIActionPlan(
            origin: .autoInbox(
                ruleName: GotooL10n.text("autoInbox.batchApproval.origin", defaultValue: "Inbox Batch Review")
            ),
            title: String(
                format: GotooL10n.text(
                    "autoInbox.batchApproval.title",
                    defaultValue: "Smart Inbox Batch Review (%d items)"
                ),
                pendingItems.count
            ),
            summary: GotooL10n.text(
                "autoInbox.batchApproval.summary",
                defaultValue: "Combined file organization suggestions from all matched rules"
            ),
            providerName: GotooL10n.text("autoInbox.batchApproval.provider", defaultValue: "Smart Inbox Engine"),
            operations: ops
        )
        if let onProposePendingPlan {
            onProposePendingPlan(combined, itemOperationIDs)
        } else {
            onProposePlan?(combined)
        }
    }

    private func announceMutationStatus(_ message: String) {
        announcementService.announce(
            message,
            priority: .medium,
            channel: .autoInbox,
            element: announcementElement
        )
    }

    private func isFocusInPendingSection() -> Bool {
        guard let activeWindow = DualHostWindowChrome.activeWindow(window: window, rootView: rootView),
            let responder = activeWindow.firstResponder as? NSView
        else {
            return false
        }
        return responder.isDescendant(of: pendingTable)
            || responder === dismissAllIconBtn
            || responder === approveAllBtn
    }

    @objc private func clearAllPending() {
        guard !pendingItems.isEmpty, !isConfirmingDestructiveAction else { return }
        Task { @MainActor [weak self] in
            await self?.confirmAndClearAllPending()
        }
    }

    private func confirmAndClearAllPending() async {
        guard !pendingItems.isEmpty, !isConfirmingDestructiveAction else { return }
        let pendingCount = pendingItems.count
        let shouldRestoreFocus = isFocusInPendingSection()

        isConfirmingDestructiveAction = true
        let confirmed = await WindowSheetCoordinator.confirm(
            in: rootView.window ?? window,
            title: GotooL10n.text(
                "autoInbox.confirmClearPending.title",
                defaultValue: "Clear all pending suggestions?"
            ),
            message: String(
                format: GotooL10n.text(
                    "autoInbox.confirmClearPending.message",
                    defaultValue: "This will dismiss %d pending suggestion(s). Original files on disk will not be deleted."
                ),
                pendingCount
            ),
            confirmTitle: GotooL10n.text("autoInbox.confirmClearPending.confirm", defaultValue: "Clear All"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        isConfirmingDestructiveAction = false

        guard confirmed, !pendingItems.isEmpty else { return }
        performClearAllPending(shouldRestoreFocus: shouldRestoreFocus)
    }

    private func performClearAllPending(shouldRestoreFocus: Bool) {
        let clearedCount = pendingItems.count
        do {
            try engine.dismissAllPending()
        } catch {
            reloadData(reportErrors: false)
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.clearPendingFailed", defaultValue: "Failed to clear pending items: %@"),
                    error.localizedDescription
                )
            )
            return
        }
        clearInlineErrorIfNeeded()
        reloadData()
        announceMutationStatus(
            String(
                format: GotooL10n.text("autoInbox.status.clearedAllPending", defaultValue: "Cleared %d pending suggestions"),
                clearedCount
            )
        )
        if shouldRestoreFocus {
            DualHostWindowChrome.restoreFallbackFocus(
                in: window,
                rootView: rootView,
                fallbackControls: [scanNowIconBtn, tabSeg, pendingTable]
            )
        }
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
        let fileName = item.matchedURL.lastPathComponent
        let focusSnapshot = DualHostWindowChrome.captureTableFocus(in: pendingTable, window: window, rootView: rootView)
        do {
            try engine.dismissPendingItem(id: item.id)
        } catch {
            reloadData(reportErrors: false)
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.skipPendingFailed", defaultValue: "Failed to skip pending item: %@"),
                    error.localizedDescription
                )
            )
            return
        }
        clearInlineErrorIfNeeded()
        reloadData()
        announceMutationStatus(
            String(
                format: GotooL10n.text("autoInbox.status.skippedPending", defaultValue: "Skipped suggestion for %@"),
                fileName
            )
        )
        DualHostWindowChrome.restoreTableFocus(
            focusSnapshot,
            in: pendingTable,
            window: window,
            rootView: rootView,
            fallbackControls: [scanNowIconBtn, tabSeg, pendingTable]
        )
        onPendingChanged?()
    }

    @objc private func editRuleRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        beginEditingRule(rule)
    }

    @objc private func switchRuleModeRow(_ sender: NSButton) {
        guard let rule = rules[safe: sender.tag] else { return }
        let nextMode: RuleExecutionMode = (rule.executionMode == .reviewFirst) ? .autoWithJournal : .reviewFirst
        if nextMode == .autoWithJournal {
            var previewRule = rule
            previewRule.executionMode = nextMode
            requestAutoExecutionConfirmation(for: previewRule, context: .enableExisting) { [weak self] in
                self?.applySwitchedRuleMode(rule: rule, nextMode: nextMode)
            }
            return
        }
        applySwitchedRuleMode(rule: rule, nextMode: nextMode)
    }

    private func applySwitchedRuleMode(rule: WatchRule, nextMode: RuleExecutionMode) {
        let focusSnapshot = DualHostWindowChrome.captureTableFocus(in: rulesTable, window: window, rootView: rootView)
        var updatedRule = rule
        updatedRule.executionMode = nextMode
        do {
            try engine.saveRule(updatedRule)
        } catch {
            reloadData(reportErrors: false)
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.switchModeFailed", defaultValue: "Failed to switch execution mode: %@"),
                    error.localizedDescription
                )
            )
            return
        }
        if editingRule?.id == updatedRule.id {
            editingRule = updatedRule
            execModePop.selectCase(nextMode, in: RuleExecutionMode.allCases)
        }
        clearInlineErrorIfNeeded()
        reloadData()
        announceMutationStatus(
            String(
                format: GotooL10n.text("autoInbox.status.ruleModeSwitched", defaultValue: "Switched \"%@\" to %@"),
                rule.name,
                nextMode.localizedTitle
            )
        )
        DualHostWindowChrome.restoreTableFocus(
            focusSnapshot,
            in: rulesTable,
            window: window,
            rootView: rootView,
            fallbackControls: [promptField.textField, rulesTable]
        )
        onRulesChanged?()
    }

    @objc private func deleteRuleRow(_ sender: NSButton) {
        let row = sender.tag
        guard !isConfirmingDestructiveAction, rules[safe: row] != nil else { return }
        Task { @MainActor [weak self] in
            await self?.confirmAndDeleteRuleRow(at: row)
        }
    }

    private func confirmAndDeleteRuleRow(at row: Int) async {
        guard !isConfirmingDestructiveAction, let rule = rules[safe: row] else { return }
        let focusSnapshot = DualHostWindowChrome.captureTableFocus(in: rulesTable, window: window, rootView: rootView)

        isConfirmingDestructiveAction = true
        let confirmed = await WindowSheetCoordinator.confirm(
            in: rootView.window ?? window,
            title: String(
                format: GotooL10n.text("autoInbox.confirmDeleteRule.title", defaultValue: "Delete rule \"%@\"?"),
                rule.name
            ),
            message: String(
                format: GotooL10n.text(
                    "autoInbox.confirmDeleteRule.message",
                    defaultValue:
                        "Deleting \"%@\" permanently removes this rule and its pending suggestions. Existing files on disk will not be affected."
                ),
                rule.name
            ),
            confirmTitle: GotooL10n.text("autoInbox.confirmDeleteRule.confirm", defaultValue: "Delete Rule"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        isConfirmingDestructiveAction = false

        guard confirmed, rules.contains(where: { $0.id == rule.id }) else { return }
        performDeleteRule(rule, focusSnapshot: focusSnapshot)
    }

    private func performDeleteRule(_ rule: WatchRule, focusSnapshot: DualHostWindowChrome.TableFocusSnapshot?) {
        do {
            try engine.deleteRule(id: rule.id)
        } catch {
            reloadData(reportErrors: false)
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.deleteRuleFailed", defaultValue: "Failed to delete rule: %@"),
                    error.localizedDescription
                )
            )
            return
        }
        if editingRule?.id == rule.id {
            cancelEditingRule()
        }
        clearInlineErrorIfNeeded()
        reloadData()
        announceMutationStatus(
            String(
                format: GotooL10n.text("autoInbox.status.ruleDeleted", defaultValue: "Deleted rule \"%@\""),
                rule.name
            )
        )
        DualHostWindowChrome.restoreTableFocus(
            focusSnapshot,
            in: rulesTable,
            window: window,
            rootView: rootView,
            fallbackControls: [promptField.textField, rulesTable]
        )
        onPendingChanged?()
        onRulesChanged?()
    }

    @objc private func toggleRuleRow(_ sender: GotooToggleSwitch) {
        guard let rule = rules[safe: sender.tag] else { return }
        let focusSnapshot = DualHostWindowChrome.captureTableFocus(in: rulesTable, window: window, rootView: rootView)
        do {
            try engine.toggleRule(id: rule.id, enabled: sender.isOn)
        } catch {
            reloadData(reportErrors: false)
            showInlineError(
                String(
                    format: GotooL10n.text("autoInbox.error.toggleRuleFailed", defaultValue: "Failed to update rule status: %@"),
                    error.localizedDescription
                )
            )
            return
        }
        if var existing = editingRule, existing.id == rule.id {
            existing.isEnabled = sender.isOn
            editingRule = existing
        }
        clearInlineErrorIfNeeded()
        reloadData()
        let toggleStatusFormat =
            sender.isOn
            ? GotooL10n.text("autoInbox.status.ruleEnabled", defaultValue: "Enabled rule \"%@\"")
            : GotooL10n.text("autoInbox.status.ruleDisabled", defaultValue: "Disabled rule \"%@\"")
        announceMutationStatus(String(format: toggleStatusFormat, rule.name))
        DualHostWindowChrome.restoreTableFocus(
            focusSnapshot,
            in: rulesTable,
            window: window,
            rootView: rootView,
            fallbackControls: [promptField.textField, rulesTable]
        )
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
        guard let rule = rules[safe: row] else { return }
        let focusSnapshot = DualHostWindowChrome.captureTableFocus(in: rulesTable, window: window, rootView: rootView)
        performDeleteRule(rule, focusSnapshot: focusSnapshot)
    }

    internal func triggerDeleteRuleRowForTesting(_ row: Int) async {
        await confirmAndDeleteRuleRow(at: row)
    }

    internal var inlineStatusTextForTesting: String { inlineStatusLabel.stringValue }
    internal var inlineStatusHiddenForTesting: Bool { inlineStatusLabel.isHidden }
    internal var standaloneStatusTextForTesting: String { inlineStatusLabel.stringValue }

    internal func triggerInstallerPresetForTesting() {
        applyInstallerPreset()
    }

    internal var selectedExecutionModeForTesting: RuleExecutionMode? {
        execModePop.selectedCase(from: RuleExecutionMode.allCases)
    }
    internal var selectedExecutionModeTitleForTesting: String? { execModePop.titleOfSelectedItem }

    internal func setPromptAndModeForTesting(prompt: String, mode: RuleExecutionMode) {
        promptField.stringValue = prompt
        execModePop.setCases(RuleExecutionMode.allCases, selected: mode, title: \.localizedTitle)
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

    internal var isEditingRuleForTesting: Bool { editingRule != nil }
    internal var lastScanErrorsForTesting: [String] { lastScanErrors }
    internal var scanErrorDetailsButtonHiddenForTesting: Bool { scanErrorsBtn.isHidden }

    internal func clearAllPendingForTesting() {
        performClearAllPending(shouldRestoreFocus: isFocusInPendingSection())
    }

    internal func triggerClearAllPendingForTesting() async {
        await confirmAndClearAllPending()
    }

    internal func applyScanErrorsForTesting(_ errors: [String], pending: Int = 0, succeeded: Int = 0, skipped: Int = 0) {
        applyScanCompletion(pendingCount: pending, succeededCount: succeeded, skippedCount: skipped, errors: errors)
    }

    internal func triggerShowScanErrorDetailsForTesting() {
        showScanErrorDetails()
    }

    internal var pendingTableForTesting: NSTableView { pendingTable }
    internal var rulesTableForTesting: NSTableView { rulesTable }
    internal var promptFieldForTesting: GotooCapsuleTextField { promptField }
    internal var execModePopForTesting: GotooPopUpButton { execModePop }
    internal var tabSegForTesting: GotooSegmentedPill { tabSeg }
    internal var scanErrorsBtnForTesting: GotooPillButton { scanErrorsBtn }
    internal var scanNowIconBtnForTesting: IconToolButton { scanNowIconBtn }
    internal var dismissAllIconBtnForTesting: IconToolButton { dismissAllIconBtn }
    internal var approveAllBtnForTesting: GotooPillButton { approveAllBtn }
    internal var cancelEditBtnForTesting: GotooPillButton { cancelEditBtn }
    internal var addRuleBtnForTesting: GotooPillButton { addRuleBtn }
    internal var astPreviewStripForTesting: BackgroundView { astPreviewStrip }
    internal var astPreviewLabelForTesting: NSTextField { astPreviewLbl }
    internal var emptyRulesPresetStackForTesting: NSStackView { emptyRulesPresetStack }
}

extension AutoInboxRulesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === pendingTable ? pendingItems.count : rules.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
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
    static let skipControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.pendingCell.skip")
    static let reviewControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.pendingCell.review")

    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private let skipBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.pendingCell.skip", defaultValue: "Skip"),
        style: .ghost,
        tooltip: GotooL10n.text(
            "autoInbox.pendingCell.skipTooltip",
            defaultValue: "Skip this suggestion without changing the original file"
        )
    )
    private let reviewBtn = GotooPillButton(
        title: GotooL10n.text("autoInbox.reviewChanges", defaultValue: "Review Changes"),
        style: .accent
    )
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
        skipBtn.identifier = Self.skipControlIdentifier
        reviewBtn.controlSize = .small
        reviewBtn.font = DesignTokens.fontMicro(10.5)
        reviewBtn.horizontalPadding = 7
        reviewBtn.verticalPadding = 2
        reviewBtn.identifier = Self.reviewControlIdentifier
        for v: NSView in [titleLbl, subLbl, skipBtn, reviewBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let minTarget = DesignTokens.scaledDimension(DesignTokens.minPointerTarget)
        let reviewSize = reviewBtn.intrinsicContentSize
        let reviewW = max(DesignTokens.scaledDimension(74), max(minTarget, ceil(reviewSize.width)))
        let reviewH = min(max(minTarget, h - 4), max(minTarget, ceil(reviewSize.height)))
        reviewBtn.frame = NSRect(x: w - 12 - reviewW, y: floor((h - reviewH) / 2), width: reviewW, height: reviewH)
        let skipSize = skipBtn.intrinsicContentSize
        let skipW = max(DesignTokens.scaledDimension(48), max(minTarget, ceil(skipSize.width)))
        let skipH = min(max(minTarget, h - 4), max(minTarget, ceil(skipSize.height)))
        skipBtn.frame = NSRect(x: reviewBtn.frame.minX - 6 - skipW, y: floor((h - skipH) / 2), width: skipW, height: skipH)
        let textW = max(80, skipBtn.frame.minX - 20)
        let titleH = max(15, ceil(titleLbl.intrinsicContentSize.height))
        let subH = max(14, ceil(subLbl.intrinsicContentSize.height))
        let gap: CGFloat = 2
        let totalTextH = titleH + gap + subH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        subLbl.frame = NSRect(x: 12, y: bottomY, width: textW, height: subH)
        titleLbl.frame = NSRect(x: 12, y: bottomY + subH + gap, width: textW, height: titleH)
        divider.frame = NSRect(x: 12, y: 0, width: max(0, w - 24), height: DesignTokens.strokeHairline)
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
        let fileName = item.matchedURL.lastPathComponent
        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.stringValue = fileName
        titleLbl.textColor = theme.inkPrimary
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.stringValue = String(
            format: GotooL10n.text("autoInbox.pendingCell.subtitle", defaultValue: "Rule \"%@\" · %@"),
            item.ruleName,
            item.proposedPlan.summary
        )
        subLbl.textColor = theme.inkTertiary
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)
        skipBtn.font = DesignTokens.fontMicro(10.5)
        skipBtn.invalidateIntrinsicContentSize()
        skipBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("autoInbox.pendingCell.skipA11y", defaultValue: "Skip suggestion for %@"),
                fileName
            )
        )
        skipBtn.tag = row
        skipBtn.target = target
        skipBtn.action = skipAction
        reviewBtn.font = DesignTokens.fontMicro(10.5)
        reviewBtn.invalidateIntrinsicContentSize()
        reviewBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("autoInbox.pendingCell.reviewA11y", defaultValue: "Review changes for %@"),
                fileName
            )
        )
        reviewBtn.tag = row
        reviewBtn.target = target
        reviewBtn.action = approveAction
        needsLayout = true
    }
}

@MainActor
private final class InboxRuleCell: NSTableCellView {
    static let toggleControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.ruleCell.toggle")
    static let modeControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.ruleCell.mode")
    static let editControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.ruleCell.edit")
    static let deleteControlIdentifier = NSUserInterfaceItemIdentifier("autoInbox.ruleCell.delete")

    private let toggle = GotooToggleSwitch(isOn: false)
    private let titleLbl = NSTextField(labelWithString: "")
    private let modeBtn = GotooPillButton(
        title: "",
        style: .neutral,
        tooltip: GotooL10n.text(
            "autoInbox.ruleCell.modeTooltip",
            defaultValue: "Click to switch execution mode (Review First / Auto-Execute)"
        )
    )
    private let astLbl = NSTextField(labelWithString: "")
    private let editBtn = GotooPillButton(
        title: "",
        symbol: "pencil",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("autoInbox.ruleCell.editTooltip", defaultValue: "Edit rule")
    )
    private let deleteBtn = GotooPillButton(
        title: "",
        symbol: "trash",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("autoInbox.ruleCell.deleteTooltip", defaultValue: "Delete rule")
    )
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toggle.identifier = Self.toggleControlIdentifier
        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.lineBreakMode = .byTruncatingTail
        modeBtn.controlSize = .small
        modeBtn.font = DesignTokens.fontMicro(10)
        modeBtn.cornerRadius = 5
        modeBtn.horizontalPadding = 6
        modeBtn.verticalPadding = 2
        modeBtn.identifier = Self.modeControlIdentifier
        astLbl.font = DesignTokens.fontSmall(10.5)
        astLbl.lineBreakMode = .byTruncatingTail
        editBtn.controlSize = .small
        editBtn.identifier = Self.editControlIdentifier
        deleteBtn.controlSize = .small
        deleteBtn.identifier = Self.deleteControlIdentifier
        for v: NSView in [toggle, titleLbl, modeBtn, astLbl, editBtn, deleteBtn, divider] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let minTarget = DesignTokens.scaledDimension(DesignTokens.minPointerTarget)
        let toggleIntrinsic = toggle.intrinsicContentSize
        let toggleW = max(toggleIntrinsic.width, DesignTokens.scaledDimension(toggleIntrinsic.width))
        let toggleH = max(toggleIntrinsic.height, minTarget)
        toggle.frame = NSRect(x: 12, y: floor((h - toggleH) / 2), width: toggleW, height: toggleH)

        let iconBtnSize = minTarget
        let iconBtnY = floor((h - iconBtnSize) / 2)
        deleteBtn.frame = NSRect(x: w - 12 - iconBtnSize, y: iconBtnY, width: iconBtnSize, height: iconBtnSize)
        editBtn.frame = NSRect(x: deleteBtn.frame.minX - 8 - iconBtnSize, y: iconBtnY, width: iconBtnSize, height: iconBtnSize)

        let textX = toggle.frame.maxX + 8
        let titleH = max(15, ceil(titleLbl.intrinsicContentSize.height))
        let modeSize = modeBtn.intrinsicContentSize
        let badgeW = max(DesignTokens.scaledDimension(72), max(minTarget, ceil(modeSize.width)))
        let modeH = max(minTarget, ceil(modeSize.height))
        let astH = max(14, ceil(astLbl.intrinsicContentSize.height))
        let bottomRowH = max(modeH, astH)
        let gap: CGFloat = 2
        let totalTextH = titleH + gap + bottomRowH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        modeBtn.frame = NSRect(x: textX, y: bottomY + floor((bottomRowH - modeH) / 2), width: badgeW, height: modeH)
        let astX = modeBtn.frame.maxX + 6
        astLbl.frame = NSRect(
            x: astX,
            y: bottomY + floor((bottomRowH - astH) / 2),
            width: max(60, editBtn.frame.minX - astX - 8),
            height: astH
        )
        titleLbl.frame = NSRect(x: textX, y: bottomY + bottomRowH + gap, width: max(80, editBtn.frame.minX - textX - 8), height: titleH)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: DesignTokens.strokeHairline)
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
        let trimmedRuleName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ruleName = trimmedRuleName.isEmpty ? rule.naturalPrompt : trimmedRuleName
        let toggleStateText =
            rule.isEnabled
            ? GotooL10n.text("autoInbox.ruleCell.stateEnabled", defaultValue: "Enabled")
            : GotooL10n.text("autoInbox.ruleCell.stateDisabled", defaultValue: "Disabled")

        toggle.isOn = rule.isEnabled
        toggle.setAccessibilityLabel(
            GotooAccessibilityHelpers.stateAwareLabel(
                baseLabel: String(
                    format: GotooL10n.text("autoInbox.ruleCell.toggleA11y", defaultValue: "Toggle rule %@"),
                    ruleName
                ),
                stateSuffix: toggleStateText
            )
        )
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction

        titleLbl.font = DesignTokens.fontMedium(12)
        titleLbl.stringValue = rule.naturalPrompt
        titleLbl.textColor = rule.isEnabled ? theme.inkPrimary : theme.inkTertiary

        modeBtn.font = DesignTokens.fontMicro(10)
        modeBtn.title = rule.executionMode.localizedTitle
        modeBtn.style = (rule.executionMode == .autoWithJournal) ? .accent : .neutral
        modeBtn.invalidateIntrinsicContentSize()
        modeBtn.setAccessibilityLabel(
            GotooAccessibilityHelpers.stateAwareLabel(
                baseLabel: String(
                    format: GotooL10n.text("autoInbox.ruleCell.modeA11y", defaultValue: "Execution mode for %@"),
                    ruleName
                ),
                stateSuffix: rule.executionMode.localizedTitle
            )
        )
        modeBtn.tag = row
        modeBtn.target = target
        modeBtn.action = modeAction

        astLbl.font = DesignTokens.fontSmall(10.5)
        astLbl.stringValue = astSummary.replacingOccurrences(of: " · →", with: " →")
        astLbl.textColor = theme.inkTertiary

        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.95)

        editBtn.symbolPointSize = DesignTokens.scaledDimension(11.5)
        editBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("autoInbox.ruleCell.editA11y", defaultValue: "Edit rule %@"),
                ruleName
            )
        )
        editBtn.tag = row
        editBtn.target = target
        editBtn.action = editAction

        deleteBtn.symbolPointSize = DesignTokens.scaledDimension(11.5)
        deleteBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("autoInbox.ruleCell.deleteA11y", defaultValue: "Delete rule %@"),
                ruleName
            )
        )
        deleteBtn.tag = row
        deleteBtn.target = target
        deleteBtn.action = deleteAction
        needsLayout = true
    }
}
