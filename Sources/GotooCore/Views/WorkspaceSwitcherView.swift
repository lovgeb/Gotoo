import AppKit

/// 顶部交通灯右侧「工作区」切换按钮：
/// 默认无边框幽灵态与三颗交通灯和谐共存，悬停/展开时浮现柔和胶囊底色，展示图标 + 名称 + 变动圆点 + 下拉箭头。
@MainActor
public final class WorkspaceSwitcherButton: GotooFocusableView {

    public var onClick: (() -> Void)?
    public var onHoverChanged: ((Bool) -> Void)?
    public var suppressesHoverTooltip: Bool = false {
        didSet {
            if suppressesHoverTooltip {
                GotooTooltipController.shared.hide(for: self)
            }
        }
    }
    public var tracksHoverWhenInactive: Bool = true {
        didSet {
            if tracksHoverWhenInactive != oldValue {
                updateTrackingAreas()
            }
        }
    }

    public var isPopoverOpen: Bool = false {
        didSet {
            if isPopoverOpen != oldValue {
                applyTheme()
            }
        }
    }

    public private(set) var workspaceTitle: String = GotooL10n.text("workspace.switcher.defaultTitle", defaultValue: "Workspace")
    public private(set) var iconName: String = SavedWorkspace.defaultIconName
    public private(set) var isNamedWorkspace: Bool = false
    public private(set) var isModified: Bool = false

    private let iconView = GotooCenteredSymbolView(
        symbol: SavedWorkspace.defaultIconName,
        pointSize: 13,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("workspace.switcher.defaultTitle", defaultValue: "Workspace")
    )
    private let titleLabel = NSTextField(
        labelWithString: GotooL10n.text("workspace.switcher.defaultTitle", defaultValue: "Workspace")
    )
    private let chevronView = GotooCenteredSymbolView(
        symbol: "chevron.down",
        pointSize: 8.5,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text("workspace.switcher.switchAccessibility", defaultValue: "Switch Workspace")
    )

    private var hovered = false
    private var pressed = false
    private var customTooltipText: String?
    public private(set) var typographyTier: TypographyTier = .standard
    internal private(set) var configureApplyCountForTesting: Int = 0

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        titleLabel.font = DesignTokens.fontMedium(DesignTokens.typography(for: tier).sidebarItemSize)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: customTooltipText, for: self)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var focusRingCornerRadius: CGFloat { 6.5 }

    public override func handleKeyboardPrimaryAction() -> Bool {
        onClick?()
        return true
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        onClick?()
        return true
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        let titleCell = OpticallyCenteredTextFieldCell(
            textCell: GotooL10n.text("workspace.switcher.defaultTitle", defaultValue: "Workspace")
        )
        titleCell.lineBreakMode = .byTruncatingTail
        titleLabel.cell = titleCell
        titleLabel.font = DesignTokens.fontMedium(12.5)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(chevronView)
        applyTheme()
    }

    public func configure(
        title: String,
        iconName: String,
        isNamedWorkspace: Bool,
        isModified: Bool,
        changeHint: String?
    ) {
        let defaultTitle = GotooL10n.text("workspace.switcher.defaultTitle", defaultValue: "Workspace")
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultTitle : title
        let resolvedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SavedWorkspace.defaultIconName : iconName
        let resolvedTooltip: String
        if isNamedWorkspace {
            let status =
                isModified
                ? (changeHint ?? GotooL10n.text("workspace.switcher.status.modified", defaultValue: "Modified"))
                : GotooL10n.text("workspace.switcher.status.synced", defaultValue: "Synced")
            resolvedTooltip = "\(resolvedTitle) · \(status)"
        } else {
            let status =
                isModified
                ? (changeHint ?? GotooL10n.text("workspace.switcher.status.modified", defaultValue: "Modified"))
                : GotooL10n.text("workspace.switcher.status.unsaved", defaultValue: "Unsaved")
            resolvedTooltip = "\(defaultTitle) · \(status)"
        }

        if self.workspaceTitle == resolvedTitle,
            self.iconName == resolvedIcon,
            self.isNamedWorkspace == isNamedWorkspace,
            self.isModified == isModified,
            self.customTooltipText == resolvedTooltip
        {
            return
        }

        configureApplyCountForTesting += 1
        self.workspaceTitle = resolvedTitle
        self.iconName = resolvedIcon
        self.isNamedWorkspace = isNamedWorkspace
        self.isModified = isModified

        iconView.symbolName = resolvedIcon
        titleLabel.stringValue = resolvedTitle
        self.toolTip = resolvedTooltip

        applyTheme()
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        titleLabel.textColor = theme.inkPrimary
        if isPopoverOpen {
            iconView.tintColor = theme.accent
            chevronView.tintColor = theme.accent
        } else if isNamedWorkspace {
            iconView.tintColor = theme.accent
            chevronView.tintColor = theme.inkTertiary
        } else {
            iconView.tintColor = theme.inkSecondary
            chevronView.tintColor = theme.inkTertiary
        }
        needsDisplay = true
    }

    private var measuredTitleWidth: CGFloat {
        let font = titleLabel.font ?? DesignTokens.fontMedium(DesignTokens.typography(for: typographyTier).sidebarItemSize)
        return ceil((workspaceTitle as NSString).size(withAttributes: [.font: font]).width)
    }

    private var fittingTitleWidth: CGFloat {
        let cellW = ceil(titleLabel.sizeThatFits(NSSize(width: 10_000, height: 26)).width)
        return max(measuredTitleWidth, cellW)
    }

    public var isTitleFullyVisible: Bool {
        !titleLabel.isHidden && titleLabel.frame.width + 0.5 >= fittingTitleWidth
    }

    public override var intrinsicContentSize: NSSize {
        let textW = fittingTitleWidth
        let dotW: CGFloat = (isNamedWorkspace && isModified) ? 9 : 0
        // 5(left) + 15(icon) + 5 + textW + dotW + 4 + 9(chevron) + 5(right)
        let total = 5 + 15 + 5 + textW + dotW + 4 + 9 + 5
        return NSSize(width: max(68, total), height: 26)
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let leftPad: CGFloat = 5
        let iconSize: CGFloat = 15
        let chevronW: CGFloat = 9
        let rightPad: CGFloat = 5
        let chevronX = max(leftPad + iconSize + 6, w - rightPad - chevronW)

        iconView.frame = NSRect(x: leftPad, y: 0, width: iconSize, height: h)
        chevronView.frame = NSRect(x: chevronX, y: 0, width: chevronW, height: h)

        let titleX = leftPad + iconSize + 5
        let dotReserve: CGFloat = (isNamedWorkspace && isModified) ? 9 : 0
        let rawTitleW = chevronX - 4 - dotReserve - titleX
        if rawTitleW < 24 {
            titleLabel.isHidden = true
            titleLabel.frame = .zero
        } else {
            titleLabel.isHidden = false
            titleLabel.frame = NSRect(x: titleX, y: 0, width: rawTitleW, height: h)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let activeOption: NSTrackingArea.Options = tracksHoverWhenInactive ? .activeAlways : .activeInKeyWindow
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, activeOption, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        onHoverChanged?(true)
        if !suppressesHoverTooltip {
            GotooTooltipController.shared.schedule(text: customTooltipText, for: self, anchorRect: bounds)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        needsDisplay = true
        onHoverChanged?(false)
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        pressed = true
        needsDisplay = true
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        if showsKeyboardFocusRing && !suppressesHoverTooltip {
            GotooTooltipController.shared.showForFocus(text: customTooltipText, for: self, anchorRect: bounds)
        }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        GotooTooltipController.shared.hideForFocus(for: self)
        return super.resignFirstResponder()
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            GotooTooltipController.shared.hide(for: self)
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if inside {
            onClick?()
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        // 阻止右键事件冒泡到系统 NSToolbarView 默认的「自定工具栏…」菜单
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            if hovered {
                hovered = false
                needsDisplay = true
                onHoverChanged?(false)
            }
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    public override func accessibilityLabel() -> String? {
        GotooL10n.format("workspace.switcher.a11yLabel", defaultValue: "Workspace: %@", workspaceTitle)
    }
    public override func accessibilityHelp() -> String? { customTooltipText }
    public override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        if isPopoverOpen {
            theme.accentSoft.setFill()
            path.fill()
            theme.accent.withAlphaComponent(0.32).setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        } else if pressed {
            theme.controlPressed.setFill()
            path.fill()
        } else if hovered {
            theme.controlHover.setFill()
            path.fill()
        }

        if isNamedWorkspace && isModified {
            let dotSize: CGFloat = 5
            let renderedTextW = min(measuredTitleWidth + 2, titleLabel.frame.width)
            let dotX = min(chevronView.frame.minX - 4 - dotSize, titleLabel.frame.minX + renderedTextW + 3)
            if dotX >= titleLabel.frame.minX + 6 {
                let dotRect = NSRect(x: dotX, y: round(((bounds.height - dotSize) / 2) * 2) / 2, width: dotSize, height: dotSize)
                theme.accent.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
        }

        drawKeyboardFocusRingIfNeeded()
    }
}

// MARK: - 工作区下拉管理浮层（主题一致的无边框悬浮面板：搜索 / 保存 / 恢复变动 / 切换 / 编辑）

@MainActor
public final class WorkspacePopoverController: NSViewController, NSWindowDelegate, NSTextFieldDelegate, TextScaleResponsive {

    public var onActivateWorkspace: ((UUID) -> Void)?
    public var onSaveNewWorkspace: ((String, String) -> Void)?
    public var onUpdateActiveWorkspace: (() -> Void)?
    public var onRestoreChanges: (() -> Void)?
    public var onRenameWorkspace: ((UUID, String, String) -> Void)?
    public var onDeleteWorkspace: ((UUID) -> Void)?
    public var onOpenLinkedHub: ((UUID) -> Void)?
    public var onLayoutSummaryRequested: (() -> String)?
    public var onChangeSummaryRequested: (() -> WorkspaceChangeSummary)?
    public var onPopoverOpened: (() -> Void)?
    public var onPopoverClosed: (() -> Void)?
    public var onFallbackFocusRestore: ((NSWindow) -> Bool)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var visibleWorkspaceIDs: [UUID] = []
    public private(set) var isPinned: Bool = false
    public private(set) var isHoverPreview: Bool = false
    public var openDelay: TimeInterval = 0.09
    public var closeDelay: TimeInterval = 0.22
    public var clickAfterHoverDebounce: TimeInterval = 0.30
    public var bypassAppActiveCheckForTesting: Bool = false
    public var panelForTesting: NSPanel? { panelHost.panel }
    public var searchFieldForTesting: NSTextField { searchField }
    public var nameFieldForTesting: NSTextField { nameField }
    public var isFormVisibleForTesting: Bool { isFormVisible }
    public var highlightedIndexForTesting: Int? { highlightedIndex }
    public func openCreateFormForTesting() { openCreateForm() }
    public func submitFormForTesting() { submitForm() }
    internal var searchClearButtonForTesting: IconToolButton { searchClearBtn }
    internal var iconChoiceButtonsForTesting: [WorkspaceIconChoiceButton] { iconChoiceButtons }
    internal var rowViewsForTesting: [WorkspaceRowView] { rowViews }
    internal var activeTitleLabelForTesting: NSTextField { activeTitleLabel }
    internal var activeSubtitleLabelForTesting: NSTextField { activeSubtitleLabel }
    internal var formHeaderLabelForTesting: NSTextField { formHeaderLabel }
    internal var formHintLabelForTesting: NSTextField { formHintLabel }
    internal var keyboardHintsLabelForTesting: NSTextField { keyboardHintsLabel }
    internal var emptyLabelForTesting: NSTextField { emptyLabel }
    internal var formCardForTesting: NSView { formCard }
    internal func rebuildKeyViewLoopForTesting() -> [NSView] { rebuildKeyViewLoop() }
    internal func triggerRestoreForTesting() { restoreClicked() }
    internal private(set) var reloadDataCountForTesting: Int = 0

    public var isShown: Bool {
        panelHost.isShown
    }

    public var shouldSuppressImmediateReopen: Bool {
        panelHost.recentlyDismissed(within: 0.22)
    }

    private let basePanelWidth: CGFloat = 304
    private var panelWidth: CGFloat { effectivePanelWidth() }
    private let panelHost = FloatingPopoverPanelHost()
    private weak var anchorView: NSView?
    private var hoverOpenedUptime: TimeInterval = 0
    private var isContextMenuOpen = false
    private var isAnchorHovered = false
    private var isPointerInsidePanel = false
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?

    deinit {
        openTask?.cancel()
        closeTask?.cancel()
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            HoverMenuPresentationRegistry.shared.didDismiss(id: id)
        }
    }

    // 1. 顶部一体化搜索栏
    let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("workspace.switcher.search.accessibility", defaultValue: "Search Workspaces")
    )
    let searchField = GotooFocusAwareTextField(frame: .zero)
    private let searchClearBtn = IconToolButton(
        symbol: "xmark.circle.fill",
        tooltip: GotooL10n.text("workspace.switcher.search.clear", defaultValue: "Clear Search")
    )
    private let searchDivider = HairlineView(frame: .zero)

    // 2. 当前工作区状态与保存/恢复卡片
    private let activeCard = BackgroundView(frame: .zero)
    private let activeIconBg = BackgroundView(frame: .zero)
    private let activeIconView = GotooCenteredSymbolView(symbol: SavedWorkspace.defaultIconName, pointSize: 13, weight: .medium)
    private let activeTitleLabel = NSTextField(labelWithString: "")
    private let activeSubtitleLabel = NSTextField(labelWithString: "")
    private let statusBadge = GotooStatusBadge(frame: .zero)
    private var statusBadgeText: String = ""
    private let savePrimaryBtn = GotooPillButton(
        title: GotooL10n.text("workspace.switcher.saveWorkspace", defaultValue: "Save Workspace"),
        symbol: "square.and.arrow.down",
        style: .accent
    )
    private let restoreBtn = GotooPillButton(
        title: GotooL10n.text("workspace.switcher.restoreChanges", defaultValue: "Revert Changes"),
        symbol: "arrow.uturn.backward",
        style: .neutral
    )

    // 3. 内联保存 / 编辑表单（支持选图标 + 命名）
    private let formCard = BackgroundView(frame: .zero)
    private let formHeaderLabel = NSTextField(
        labelWithString: GotooL10n.text("workspace.switcher.form.saveCurrent", defaultValue: "Save Current Workspace")
    )
    private let formHintLabel = NSTextField(labelWithString: "")
    private var iconChoiceButtons: [WorkspaceIconChoiceButton] = []
    let nameFieldBg = BackgroundView(frame: .zero)
    let nameField = GotooFocusAwareTextField(frame: .zero)
    private let formConfirmBtn = GotooPillButton(
        title: GotooL10n.text("common.save", defaultValue: "Save"),
        style: .accent
    )
    private let formCancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .ghost
    )

    // 4. 已保存工作区列表
    private let listSectionLabel = NSTextField(
        labelWithString: GotooL10n.text("workspace.switcher.section.saved", defaultValue: "Saved")
    )
    private let listCountLabel = NSTextField(labelWithString: "0")
    private let listScrollView = NSScrollView(frame: .zero)
    private let listDocumentView = FlippedView(frame: .zero)
    private var rowViews: [WorkspaceRowView] = []
    private let emptyLabel = NSTextField(labelWithString: "")

    // 5. 条件底部操作栏 + 键盘快捷键提示条
    private let footerDivider = HairlineView(frame: .zero)
    private let saveAsNewBtn = GotooPillButton(
        title: GotooL10n.text("workspace.switcher.saveAsNew", defaultValue: "Save as New Workspace"),
        symbol: "plus",
        style: .ghost,
        tooltip: GotooL10n.text("workspace.switcher.saveAsNew.tooltipShiftCmdS", defaultValue: "Save as New Workspace (⇧⌘S)")
    )
    private let saveAsNewShortcutLabel = NSTextField(labelWithString: "⇧⌘S")
    private let keyboardHintsLabel = NSTextField(labelWithString: "")

    public var keyboardHintText: String { keyboardHintsLabel.stringValue }
    public var hasFooterHintsVisible: Bool { !keyboardHintsLabel.isHidden }

    private var filteredWorkspaces: [SavedWorkspace] = []
    private var highlightedIndex: Int?
    private var isFormVisible = false
    private var editingWorkspaceID: UUID?
    private var selectedIconName: String = SavedWorkspace.defaultIconName
    private var currentSearchQuery: String = ""
    private var showFooterRow = false
    private var isSearchFocused = false
    private var isNameFieldFocused = false

    public override func loadView() {
        let root = FloatingPopoverSurfaceView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 220))
        root.onDidLayout = { [weak self] in
            self?.layoutContent(resizePanel: false)
        }
        root.onPointerHoverChanged = { [weak self] inside in
            guard let self else { return }
            self.isPointerInsidePanel = inside
            if inside {
                self.closeTask?.cancel()
                self.closeTask = nil
            } else {
                self.scheduleHoverCloseIfNeeded()
            }
        }
        self.view = root
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        reloadData()
    }

    private func setupViews() {
        let root = view
        root.wantsLayer = true

        // 1. 顶部搜索栏
        searchContainer.cornerRadius = DesignTokens.radiusControl
        searchContainer.borderWidth = DesignTokens.strokeHairline

        searchField.cell?.lineBreakMode = .byTruncatingTail
        searchField.font = DesignTokens.fontBody(12.5)
        searchField.placeholderString = GotooL10n.text(
            "workspace.switcher.search.placeholder",
            defaultValue: "Search workspaces…"
        )
        searchField.delegate = self
        searchField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isSearchFocused = focused
            self.updateFieldFocusAppearances()
        }

        searchClearBtn.symbolPointSize = 11.5
        searchClearBtn.isHidden = true
        searchClearBtn.onClick = { [weak self] in
            guard let self else { return }
            self.searchField.stringValue = ""
            self.applySearchQuery("")
        }

        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(searchClearBtn)

        // 2. 当前工作区卡片
        activeCard.cornerRadius = DesignTokens.radiusPanel
        activeCard.borderWidth = DesignTokens.strokeHairline
        activeIconBg.cornerRadius = DesignTokens.radiusControl
        activeTitleLabel.font = DesignTokens.fontTitle(12.5)
        activeTitleLabel.lineBreakMode = .byTruncatingTail
        activeTitleLabel.maximumNumberOfLines = 1
        activeSubtitleLabel.font = DesignTokens.fontSmall(10.5)
        activeSubtitleLabel.lineBreakMode = .byTruncatingTail
        activeSubtitleLabel.maximumNumberOfLines = 1

        statusBadge.cornerRadiusOverride = DesignTokens.radiusPanel

        savePrimaryBtn.font = DesignTokens.fontMedium(11)
        savePrimaryBtn.symbolPointSize = 10.5
        savePrimaryBtn.cornerRadius = DesignTokens.radiusControl
        savePrimaryBtn.horizontalPadding = 8
        savePrimaryBtn.verticalPadding = 3
        savePrimaryBtn.target = self
        savePrimaryBtn.action = #selector(savePrimaryClicked)

        restoreBtn.font = DesignTokens.fontMedium(11)
        restoreBtn.symbolPointSize = 10.5
        restoreBtn.cornerRadius = DesignTokens.radiusControl
        restoreBtn.horizontalPadding = 8
        restoreBtn.verticalPadding = 3
        restoreBtn.target = self
        restoreBtn.action = #selector(restoreClicked)

        activeIconBg.addSubview(activeIconView)
        for v: NSView in [activeIconBg, activeTitleLabel, activeSubtitleLabel, statusBadge, savePrimaryBtn, restoreBtn] {
            activeCard.addSubview(v)
        }

        // 3. 内联保存 / 编辑表单
        formCard.cornerRadius = DesignTokens.radiusPanel
        formCard.borderWidth = DesignTokens.strokeHairline
        formCard.isHidden = true

        formHeaderLabel.font = DesignTokens.fontMedium(11.5)
        formHintLabel.font = DesignTokens.fontSmall(10.5)
        formHintLabel.lineBreakMode = .byTruncatingTail
        formHintLabel.maximumNumberOfLines = 1

        iconChoiceButtons = SavedWorkspace.iconChoices.map { symbol in
            let btn = WorkspaceIconChoiceButton(symbol: symbol)
            btn.onSelect = { [weak self] chosen in
                self?.selectedIconName = chosen
                self?.syncIconSelection()
            }
            return btn
        }

        nameFieldBg.cornerRadius = DesignTokens.radiusControl
        nameFieldBg.borderWidth = DesignTokens.strokeHairline
        nameField.cell?.lineBreakMode = .byTruncatingTail
        nameField.font = DesignTokens.fontSmall(12)
        nameField.placeholderString = GotooL10n.text(
            "workspace.switcher.form.namePlaceholder",
            defaultValue: "Enter workspace name…"
        )
        nameField.delegate = self
        nameField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isNameFieldFocused = focused
            self.updateFieldFocusAppearances()
        }
        nameFieldBg.addSubview(nameField)

        formConfirmBtn.font = DesignTokens.fontMedium(11)
        formConfirmBtn.cornerRadius = DesignTokens.radiusControl
        formConfirmBtn.horizontalPadding = 8
        formConfirmBtn.verticalPadding = 3
        formConfirmBtn.target = self
        formConfirmBtn.action = #selector(confirmFormClicked)

        formCancelBtn.font = DesignTokens.fontMedium(11)
        formCancelBtn.cornerRadius = DesignTokens.radiusControl
        formCancelBtn.horizontalPadding = 8
        formCancelBtn.verticalPadding = 3
        formCancelBtn.target = self
        formCancelBtn.action = #selector(cancelFormClicked)

        for v: NSView in [formHeaderLabel, formHintLabel, nameFieldBg, formConfirmBtn, formCancelBtn] {
            formCard.addSubview(v)
        }
        for btn in iconChoiceButtons {
            formCard.addSubview(btn)
        }

        // 4. 列表区
        listSectionLabel.font = DesignTokens.fontSection(10)
        listCountLabel.font = DesignTokens.fontMonoDigits(10, weight: .medium)
        listCountLabel.alignment = .right

        listScrollView.hasVerticalScroller = true
        listScrollView.hasHorizontalScroller = false
        listScrollView.drawsBackground = false
        listScrollView.borderType = .noBorder
        listScrollView.documentView = listDocumentView

        emptyLabel.font = DesignTokens.fontSmall(11)
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byTruncatingTail
        emptyLabel.isHidden = true

        // 5. 条件底部栏 + 快捷键提示
        saveAsNewBtn.font = DesignTokens.fontMedium(11)
        saveAsNewBtn.symbolPointSize = 10.5
        saveAsNewBtn.cornerRadius = DesignTokens.radiusControl
        saveAsNewBtn.horizontalPadding = 8
        saveAsNewBtn.verticalPadding = 3
        saveAsNewBtn.toolTip = GotooL10n.text(
            "workspace.switcher.saveAsNew.tooltipShiftCmdS",
            defaultValue: "Save as New Workspace (⇧⌘S)"
        )
        saveAsNewBtn.target = self
        saveAsNewBtn.action = #selector(openCreateFormClicked)

        saveAsNewShortcutLabel.font = DesignTokens.fontMonoDigits(10.5)
        saveAsNewShortcutLabel.alignment = .right
        saveAsNewShortcutLabel.isHidden = true

        keyboardHintsLabel.font = DesignTokens.fontSmall(10.5)
        keyboardHintsLabel.lineBreakMode = .byTruncatingTail
        keyboardHintsLabel.maximumNumberOfLines = 1
        keyboardHintsLabel.stringValue = GotooL10n.text(
            "workspace.switcher.hints.default",
            defaultValue: "↑↓ Select  ·  ↵ Switch  ·  ⌘S Save  ·  Esc Close"
        )

        for v: NSView in [
            searchContainer,
            searchDivider,
            activeCard,
            formCard,
            listSectionLabel,
            listCountLabel,
            listScrollView,
            emptyLabel,
            footerDivider,
            saveAsNewBtn,
            saveAsNewShortcutLabel,
            keyboardHintsLabel,
        ] {
            root.addSubview(v)
        }

        applyTheme()
    }

    private func ensurePanel() -> FloatingPopoverPanel {
        panelHost.ensurePanel(
            initialSize: NSSize(width: panelWidth, height: 220),
            contentView: view,
            delegate: self
        ) { [weak self] p in
            guard let self else { return }
            p.contentViewController = self
            p.onCancelOperation = { [weak self] in
                self?.handleEscapeKey()
            }
            p.onFallbackFocusRestore = { [weak self] hostWindow in
                self?.onFallbackFocusRestore?(hostWindow) ?? false
            }
            p.onMoveDown = { [weak self] in
                guard let self, !self.isFormVisible else { return false }
                self.moveHighlight(delta: 1)
                return true
            }
            p.onMoveUp = { [weak self] in
                guard let self, !self.isFormVisible else { return false }
                self.moveHighlight(delta: -1)
                return true
            }
            p.onKeyDownEvent = { [weak self] event in
                guard let self, !self.isFormVisible else { return false }
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard mods.isEmpty else { return false }
                if event.keyCode == 125 {
                    self.moveHighlight(delta: 1)
                    return true
                }
                if event.keyCode == 126 {
                    self.moveHighlight(delta: -1)
                    return true
                }
                if event.keyCode == 36 || event.keyCode == 76 {
                    return self.activateHighlightedWorkspace()
                }
                return false
            }
            p.onCommandShortcut = { [weak self] key, mods in
                guard let self else { return false }
                if key == "s" && mods == .command {
                    self.savePrimaryClicked()
                    return true
                }
                if key == "s" && mods == [.command, .shift] {
                    self.openCreateFormClicked()
                    return true
                }
                if !self.isFormVisible {
                    if key == "e" && mods == .command {
                        return self.editHighlightedWorkspace()
                    }
                    if (key == "\u{7f}" || key == "\u{08}") && mods == .command {
                        return self.deleteHighlightedWorkspace()
                    }
                }
                return false
            }
        }
    }

    @discardableResult
    private func rebuildKeyViewLoop() -> [NSView] {
        guard isViewLoaded else { return [] }
        var orderedRoots: [NSView] = [searchContainer, activeCard]
        if isFormVisible {
            orderedRoots.append(formCard)
        }
        orderedRoots.append(listDocumentView)
        if showFooterRow {
            orderedRoots.append(saveAsNewBtn)
        }
        let preferred: NSView = isFormVisible ? nameField : searchField
        return GotooKeyViewLoop.rebuild(
            in: panelHost.panel,
            orderedRoots: orderedRoots,
            preferredInitialFirstResponder: preferred
        )
    }

    public func handleAnchorHoverChanged(
        isHovered: Bool,
        from anchor: NSView,
        immediateForTesting: Bool = false
    ) {
        isAnchorHovered = isHovered
        anchorView = anchor
        if isHovered {
            closeTask?.cancel()
            closeTask = nil
            guard canAutoOpenHover(for: anchor) else { return }
            if isShown { return }
            if immediateForTesting || openDelay <= 0 {
                openTask?.cancel()
                openTask = nil
                present(from: anchor, stealFocus: false)
                return
            }
            if openTask != nil { return }
            let delay = Duration.seconds(max(0.01, openDelay))
            openTask = Task { @MainActor [weak self, weak anchor] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, let anchor else { return }
                guard self.isAnchorHovered, !self.isShown else { return }
                guard self.canAutoOpenHover(for: anchor) else { return }
                self.openTask = nil
                self.present(from: anchor, stealFocus: false)
            }
        } else {
            openTask?.cancel()
            openTask = nil
            scheduleHoverCloseIfNeeded()
        }
    }

    public func handleAnchorClicked(from anchor: NSView) {
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil

        if isShown {
            let elapsed = ProcessInfo.processInfo.systemUptime - hoverOpenedUptime
            if !isPinned && isHoverPreview && elapsed < clickAfterHoverDebounce {
                pinAndFocusIfNeeded()
                return
            }
            closePopover(reason: isPinned ? .userKeyboard : .outsideClick)
            return
        }
        if shouldSuppressImmediateReopen {
            onPopoverClosed?()
            return
        }
        present(from: anchor, stealFocus: true)
    }

    public func pinAndFocusIfNeeded() {
        guard isShown else { return }
        let wasPinned = isPinned
        closeTask?.cancel()
        closeTask = nil
        isPinned = true
        isHoverPreview = false
        if let panel = panelHost.panel {
            panel.hidesOnDeactivate = true
            if !wasPinned {
                panelHost.present(
                    from: anchorView?.window,
                    stealFocus: true,
                    initialFirstResponder: isFormVisible ? nil : searchField
                )
            } else {
                panel.makeKeyAndOrderFront(nil)
                if !isFormVisible {
                    panel.makeFirstResponder(searchField)
                }
            }
        }
    }

    public func present(from positioningView: NSView) {
        present(from: positioningView, stealFocus: true)
    }

    public func present(from positioningView: NSView, stealFocus: Bool) {
        if isShown {
            closePopover(reason: .hostWindowEvent)
            return
        }
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil

        GotooTooltipController.shared.hide(for: positioningView)
        HoverMenuPresentationRegistry.shared.willPresent(id: ObjectIdentifier(self)) { [weak self] in
            self?.closePopover(reason: .hostWindowEvent)
        }

        anchorView = positioningView
        isFormVisible = false
        editingWorkspaceID = nil
        formCard.isHidden = true
        currentSearchQuery = ""
        searchField.stringValue = ""
        reloadData()

        let p = ensurePanel()
        p.appearance = AppState.shared.resolvedTheme.appearance
        p.hidesOnDeactivate = stealFocus
        applyTheme()
        rebuildKeyViewLoop()
        panelHost.positionBelowAnchor(positioningView, size: preferredContentSize, alignment: .leading)

        if stealFocus {
            isPinned = true
            isHoverPreview = false
            panelHost.present(
                from: positioningView.window,
                stealFocus: true,
                initialFirstResponder: searchField
            )
        } else {
            isPinned = false
            isHoverPreview = true
            hoverOpenedUptime = ProcessInfo.processInfo.systemUptime
            panelHost.present(from: positioningView.window, stealFocus: false)
        }
        installLocalEventMonitorIfNeeded()
        onPopoverOpened?()
    }

    public func closePopover(restoreFocus: Bool = false) {
        closePopover(reason: restoreFocus ? .userKeyboard : .outsideClick)
    }

    internal func closePopover(reason: FloatingPopoverPanelHost.DismissReason) {
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil
        announcementService.cancelPending(for: .workspaceSwitcher)
        let wasPinned = isPinned
        isPointerInsidePanel = false
        isAnchorHovered = false
        isPinned = false
        isHoverPreview = false
        isSearchFocused = false
        isNameFieldFocused = false
        if isViewLoaded {
            updateFieldFocusAppearances()
        }
        panelHost.removeLocalEventMonitor()
        HoverMenuPresentationRegistry.shared.didDismiss(id: ObjectIdentifier(self))
        let effectiveReason: FloatingPopoverPanelHost.DismissReason =
            (reason.shouldRestoreFocus && !wasPinned) ? .outsideClick : reason
        guard
            panelHost.dismiss(
                reason: effectiveReason,
                recordDismissal: true
            )
        else {
            return
        }
        onPopoverClosed?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard !isContextMenuOpen, isPinned else { return }
        closePopover(reason: .outsideClick)
    }

    private func canAutoOpenHover(for anchor: NSView) -> Bool {
        if bypassAppActiveCheckForTesting {
            return true
        }
        if NSApp?.isActive ?? true {
            return true
        }
        guard let hostWin = anchor.window,
            hostWin.isVisible,
            !hostWin.isMiniaturized,
            hostWin.alphaValue > 0.05
        else {
            return false
        }
        let topWinNum = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return topWinNum == hostWin.windowNumber || topWinNum == panelHost.panel?.windowNumber
    }

    private func scheduleHoverCloseIfNeeded() {
        guard isShown, isHoverPreview, !isPinned, !isContextMenuOpen else { return }
        closeTask?.cancel()
        let delay = Duration.seconds(max(0.02, closeDelay))
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.evaluateHoverCloseAfterGraceDelay()
        }
    }

    private func evaluateHoverCloseAfterGraceDelay() {
        guard isShown, isHoverPreview, !isPinned, !isContextMenuOpen else { return }
        if isAnchorHovered || isPointerInsidePanel { return }

        if let panel = panelHost.panel, let anchor = anchorView, let hostWin = anchor.window {
            let anchorScreen = hostWin.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let panelFrame = panel.frame
            let mousePt = NSEvent.mouseLocation
            if panelFrame.insetBy(dx: -2, dy: -2).contains(mousePt)
                || anchorScreen.insetBy(dx: -2, dy: -2).contains(mousePt)
            {
                scheduleHoverCloseIfNeeded()
                return
            }
            let minGapY = min(anchorScreen.maxY, panelFrame.maxY) - 2
            let maxGapY = max(anchorScreen.minY, panelFrame.minY) + 2
            let minGapX = min(anchorScreen.minX, panelFrame.minX)
            let maxGapX = max(anchorScreen.maxX, panelFrame.maxX)
            let corridor = NSRect(x: minGapX, y: minGapY, width: max(0, maxGapX - minGapX), height: max(0, maxGapY - minGapY))
            if corridor.contains(mousePt) {
                scheduleHoverCloseIfNeeded()
                return
            }
        }
        closePopover(reason: .outsideClick)
    }

    private func installLocalEventMonitorIfNeeded() {
        panelHost.installLocalEventMonitorIfNeeded(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isShown else { return event }
            switch event.type {
            case .leftMouseDown, .rightMouseDown:
                if event.window === self.panelHost.panel {
                    self.pinAndFocusIfNeeded()
                    return event
                }
                if let anchor = self.anchorView,
                    event.window === anchor.window,
                    anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
                {
                    return event
                }
                if !self.isContextMenuOpen {
                    self.closePopover(reason: .outsideClick)
                }
                return event
            case .keyDown:
                if event.keyCode == 53, !self.isPinned {
                    self.closePopover(reason: .outsideClick)
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func updateFieldFocusAppearances(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isSearchFocused {
            searchContainer.backgroundColor = theme.surfaceRaised
            searchContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            searchContainer.borderWidth = 1.5
        } else {
            searchContainer.backgroundColor = theme.controlBg
            searchContainer.borderColor = theme.hairline
            searchContainer.borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        }

        if isNameFieldFocused {
            nameFieldBg.backgroundColor = theme.surfaceRaised
            nameFieldBg.borderColor = theme.accent.withAlphaComponent(0.85)
            nameFieldBg.borderWidth = 1.5
        } else {
            nameFieldBg.backgroundColor = theme.surfaceRaised
            nameFieldBg.borderColor = theme.hairline
            nameFieldBg.borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        }
    }

    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        panelHost.applyTheme(theme, surfaceView: view)

        searchIcon.tintColor = theme.inkTertiary
        searchField.textColor = theme.inkPrimary
        searchField.placeholderAttributedString = NSAttributedString(
            string: GotooL10n.text("workspace.switcher.search.placeholder", defaultValue: "Search workspaces…"),
            attributes: [.font: DesignTokens.fontBody(12.5), .foregroundColor: theme.inkTertiary]
        )
        searchClearBtn.needsDisplay = true
        searchDivider.lineColor = theme.hairline

        activeCard.backgroundColor = theme.surfaceBackground
        activeCard.borderColor = theme.hairline
        activeTitleLabel.textColor = theme.inkPrimary
        activeSubtitleLabel.textColor = theme.inkSecondary
        savePrimaryBtn.applyTheme()
        restoreBtn.applyTheme()

        formCard.backgroundColor = theme.surfaceBackground
        formCard.borderColor = theme.accent.withAlphaComponent(0.35)
        formHeaderLabel.textColor = theme.inkPrimary
        formHintLabel.textColor = theme.inkSecondary
        updateFieldFocusAppearances(theme: theme)
        nameField.textColor = theme.inkPrimary
        nameField.placeholderAttributedString = NSAttributedString(
            string: GotooL10n.text("workspace.switcher.form.namePlaceholder", defaultValue: "Enter workspace name…"),
            attributes: [.font: DesignTokens.fontSmall(12), .foregroundColor: theme.inkTertiary]
        )
        formConfirmBtn.applyTheme()
        formCancelBtn.applyTheme()
        syncIconSelection()

        listSectionLabel.textColor = theme.sidebarSectionTitle
        listCountLabel.textColor = theme.inkTertiary
        emptyLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline
        saveAsNewBtn.applyTheme()
        saveAsNewShortcutLabel.textColor = theme.inkTertiary
        keyboardHintsLabel.textColor = theme.inkTertiary

        for row in rowViews {
            row.applyTheme()
        }
        updateActiveCardAppearance()
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme

        searchField.font = DesignTokens.fontBody(12.5)
        searchField.placeholderAttributedString = NSAttributedString(
            string: searchField.placeholderString ?? "",
            attributes: [.font: DesignTokens.fontBody(12.5), .foregroundColor: theme.inkTertiary]
        )
        searchIcon.pointSize = DesignTokens.scaledDimension(12)
        searchClearBtn.symbolPointSize = DesignTokens.scaledDimension(11.5)

        activeIconView.pointSize = DesignTokens.scaledDimension(13)
        activeTitleLabel.font = DesignTokens.fontTitle(12.5)
        activeSubtitleLabel.font = DesignTokens.fontSmall(10.5)
        statusBadge.applyTextScale()
        savePrimaryBtn.font = DesignTokens.fontMedium(11)
        savePrimaryBtn.symbolPointSize = DesignTokens.scaledDimension(10.5)
        restoreBtn.font = DesignTokens.fontMedium(11)
        restoreBtn.symbolPointSize = DesignTokens.scaledDimension(10.5)

        formHeaderLabel.font = DesignTokens.fontMedium(11.5)
        formHintLabel.font = DesignTokens.fontSmall(10.5)
        nameField.font = DesignTokens.fontSmall(12)
        nameField.placeholderAttributedString = NSAttributedString(
            string: nameField.placeholderString ?? "",
            attributes: [.font: DesignTokens.fontSmall(12), .foregroundColor: theme.inkTertiary]
        )
        formConfirmBtn.font = DesignTokens.fontMedium(11)
        formCancelBtn.font = DesignTokens.fontMedium(11)
        for btn in iconChoiceButtons {
            btn.needsDisplay = true
        }

        listSectionLabel.font = DesignTokens.fontSection(10)
        listCountLabel.font = DesignTokens.fontMonoDigits(10, weight: .medium)
        emptyLabel.font = DesignTokens.fontSmall(11)
        for row in rowViews {
            row.applyTextScale()
        }

        saveAsNewBtn.font = DesignTokens.fontMedium(11)
        saveAsNewBtn.symbolPointSize = DesignTokens.scaledDimension(10.5)
        saveAsNewShortcutLabel.font = DesignTokens.fontMonoDigits(10.5)
        keyboardHintsLabel.font = DesignTokens.fontSmall(10.5)

        layoutContent(resizePanel: true)
    }

    public func reloadData() {
        reloadDataCountForTesting += 1
        if !isViewLoaded { _ = view }
        let state = AppState.shared
        let summary = onChangeSummaryRequested?() ?? WorkspaceChangeSummary()
        let activeWS = state.activeWorkspace

        if let activeWS {
            activeIconView.symbolName = activeWS.iconName
            activeTitleLabel.stringValue = activeWS.name
            activeSubtitleLabel.stringValue = activeWS.layoutSummaryText
            if summary.hasChanges {
                savePrimaryBtn.title = GotooL10n.text("workspace.switcher.saveChanges", defaultValue: "Save Changes")
                savePrimaryBtn.symbolName = "checkmark.circle"
                savePrimaryBtn.style = .accent
                savePrimaryBtn.toolTip = GotooL10n.format(
                    "workspace.switcher.overwriteTooltip",
                    defaultValue: "Overwrite “%@” (⌘S)",
                    activeWS.name
                )
            } else {
                savePrimaryBtn.title = GotooL10n.text("workspace.switcher.saveAsEllipsis", defaultValue: "Save As…")
                savePrimaryBtn.symbolName = "plus"
                savePrimaryBtn.style = .neutral
                savePrimaryBtn.toolTip = GotooL10n.text(
                    "workspace.switcher.saveAsNew.tooltipCmdS",
                    defaultValue: "Save as New Workspace (⌘S)"
                )
            }
            restoreBtn.isEnabled = summary.hasChanges
            restoreBtn.toolTip =
                summary.hasChanges
                ? GotooL10n.format(
                    "workspace.switcher.restoreNamedTooltip",
                    defaultValue: "Restore “%@” Layout",
                    activeWS.name
                )
                : GotooL10n.text("workspace.switcher.matchesSavedLayout", defaultValue: "Matches saved layout")
            statusBadgeText = summary.shortDescription
            showFooterRow = summary.hasChanges
        } else {
            activeIconView.symbolName = SavedWorkspace.defaultIconName
            activeTitleLabel.stringValue = GotooL10n.text(
                "workspace.switcher.unnamedWorkspace",
                defaultValue: "Untitled Workspace"
            )
            activeSubtitleLabel.stringValue =
                onLayoutSummaryRequested?()
                ?? GotooL10n.format("workspace.switcher.tabCount", defaultValue: "%lld Tabs", max(1, state.tabs.count))
            savePrimaryBtn.title = GotooL10n.text("workspace.switcher.saveWorkspace", defaultValue: "Save Workspace")
            savePrimaryBtn.symbolName = "square.and.arrow.down"
            savePrimaryBtn.style = .accent
            savePrimaryBtn.toolTip = GotooL10n.text(
                "workspace.switcher.saveCurrentLayoutTooltip",
                defaultValue: "Save Current Layout (⌘S)"
            )
            restoreBtn.isEnabled = summary.hasChanges
            restoreBtn.toolTip =
                summary.hasChanges
                ? GotooL10n.text("workspace.switcher.restoreInitialLayout", defaultValue: "Restore Initial Layout")
                : GotooL10n.text("workspace.switcher.noChanges", defaultValue: "No changes")
            statusBadgeText =
                summary.hasChanges
                ? summary.shortDescription
                : GotooL10n.text("workspace.switcher.status.unsaved", defaultValue: "Unsaved")
            showFooterRow = false
        }

        updateActiveCardAppearance(hasChanges: summary.hasChanges, hasNamedWorkspace: activeWS != nil)
        applySearchQuery(currentSearchQuery, updateSize: false, announceResults: false)
        layoutContent(resizePanel: true)
        rebuildKeyViewLoop()
    }

    public func applySearchQuery(_ query: String) {
        applySearchQuery(query, updateSize: true, announceResults: true)
    }

    private func applySearchQuery(_ query: String, updateSize: Bool, announceResults: Bool) {
        if !isViewLoaded { _ = view }
        currentSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchClearBtn.isHidden = trimmed.isEmpty

        let state = AppState.shared
        filteredWorkspaces = state.searchWorkspaces(query: query)
        visibleWorkspaceIDs = filteredWorkspaces.map(\.id)
        if filteredWorkspaces.isEmpty {
            highlightedIndex = nil
        } else if let idx = highlightedIndex, idx >= filteredWorkspaces.count {
            highlightedIndex = filteredWorkspaces.count - 1
        } else if !trimmed.isEmpty {
            highlightedIndex = 0
        }

        rebuildListRows()
        listCountLabel.stringValue = "\(state.settings.workspaces.count)"
        if updateSize {
            layoutContent(resizePanel: true)
        }
        rebuildKeyViewLoop()
        if announceResults {
            announceSearchResults(trimmedQuery: trimmed)
        }
    }

    private func announceSearchResults(trimmedQuery: String) {
        guard isPinned && !isHoverPreview else { return }
        let message: String
        if filteredWorkspaces.isEmpty {
            if trimmedQuery.isEmpty {
                message = GotooL10n.text("workspace.switcher.announce.noWorkspaces", defaultValue: "No saved workspaces")
            } else {
                let format = GotooL10n.text(
                    "workspace.switcher.announce.noMatchFormat",
                    defaultValue: "No workspaces found matching \"%@\""
                )
                message = String(format: format, trimmedQuery)
            }
        } else if filteredWorkspaces.count == 1 {
            message = GotooL10n.text("workspace.switcher.announce.singleResult", defaultValue: "1 workspace found")
        } else {
            let format = GotooL10n.text(
                "workspace.switcher.announce.resultsCountFormat",
                defaultValue: "%d workspaces found"
            )
            message = String(format: format, filteredWorkspaces.count)
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .workspaceSwitcher,
            element: panelHost.panel ?? view
        )
    }

    private func updateActiveCardAppearance(hasChanges: Bool? = nil, hasNamedWorkspace: Bool? = nil) {
        let theme = AppState.shared.resolvedTheme
        let summary = hasChanges ?? (onChangeSummaryRequested?().hasChanges ?? false)
        let named = hasNamedWorkspace ?? (AppState.shared.activeWorkspace != nil)
        activeIconBg.backgroundColor = named ? theme.accentSoft : theme.controlBg
        activeIconView.tintColor = named ? theme.accent : theme.inkSecondary
        statusBadge.configure(
            text: statusBadgeText,
            tone: summary ? .accent : .neutralSecondary,
            surface: .surfaceBackground,
            style: .micro,
            showsDefaultHairline: false,
            cornerRadius: DesignTokens.radiusPanel
        )
    }

    private func rebuildListRows() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()

        let activeID = AppState.shared.activeWorkspaceID
        let trimmed = currentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if filteredWorkspaces.isEmpty {
            emptyLabel.isHidden = false
            emptyLabel.stringValue =
                trimmed.isEmpty
                ? GotooL10n.text("workspace.switcher.empty", defaultValue: "No workspaces yet")
                : GotooL10n.format("workspace.switcher.emptySearch", defaultValue: "No match for “%@”", trimmed)
            return
        }

        emptyLabel.isHidden = true
        for (idx, ws) in filteredWorkspaces.enumerated() {
            let row = WorkspaceRowView(frame: .zero)
            row.configure(
                workspace: ws,
                isActive: ws.id == activeID,
                isKeyboardHighlighted: highlightedIndex == idx
            )
            row.onSelect = { [weak self] in
                self?.activateAndClose(id: ws.id)
            }
            row.onUpdateHere = { [weak self] in
                self?.activateAndUpdate(id: ws.id)
            }
            row.onEdit = { [weak self] in
                self?.openEditForm(for: ws)
            }
            row.onDelete = { [weak self] in
                self?.deleteWorkspace(ws)
            }
            row.onOpenLinkedHub = { [weak self] hubID in
                self?.closePopover()
                self?.onOpenLinkedHub?(hubID)
            }
            row.onMenuTracking = { [weak self] tracking in
                self?.isContextMenuOpen = tracking
            }
            row.onActionButtonsVisibilityChanged = { [weak self] in
                self?.rebuildKeyViewLoop()
            }
            listDocumentView.addSubview(row)
            rowViews.append(row)
        }
    }

    private func deleteWorkspace(_ ws: SavedWorkspace) {
        let panel = panelHost.panel
        let hadFocusInRow: Bool = {
            guard let responderView = panel?.firstResponder as? NSView else { return false }
            return rowViews.contains { responderView === $0 || responderView.isDescendant(of: $0) }
        }()
        onDeleteWorkspace?(ws.id)
        let format = GotooL10n.text(
            "workspace.status.deletedFormat",
            defaultValue: "Deleted workspace \"%@\""
        )
        announcementService.announce(
            String(format: format, ws.name),
            priority: .medium,
            channel: .workspaceSwitcher,
            element: panel ?? view
        )
        reloadData()
        if hadFocusInRow, let panel, panel.isVisible, isPinned {
            if let idx = highlightedIndex, let nextRow = rowViews[safe: idx] {
                panel.makeFirstResponder(nextRow)
            } else {
                restoreFocusToSearchField()
            }
        }
    }

    private func syncIconSelection() {
        for btn in iconChoiceButtons {
            btn.isSelected = (btn.symbolName == selectedIconName)
        }
    }

    private func openCreateForm() {
        pinAndFocusIfNeeded()
        editingWorkspaceID = nil
        isFormVisible = true
        formCard.isHidden = false
        formHeaderLabel.stringValue = GotooL10n.text(
            "workspace.switcher.form.saveCurrent",
            defaultValue: "Save Current Workspace"
        )
        let layoutSummary =
            onLayoutSummaryRequested?()
            ?? GotooL10n.text("workspace.switcher.currentWindowLayout", defaultValue: "current window layout")
        formHintLabel.stringValue = GotooL10n.format(
            "workspace.switcher.form.willRemember",
            defaultValue: "Will save %@",
            layoutSummary
        )
        formConfirmBtn.title = GotooL10n.text("common.save", defaultValue: "Save")
        selectedIconName = AppState.shared.activeWorkspace?.iconName ?? SavedWorkspace.defaultIconName
        nameField.stringValue = AppState.shared.activeWorkspace?.name ?? suggestedWorkspaceName()
        syncIconSelection()
        updateFooterHintsText()
        layoutContent(resizePanel: true)
        rebuildKeyViewLoop()
        view.window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    private func openEditForm(for ws: SavedWorkspace) {
        pinAndFocusIfNeeded()
        editingWorkspaceID = ws.id
        isFormVisible = true
        formCard.isHidden = false
        formHeaderLabel.stringValue = GotooL10n.text(
            "workspace.switcher.form.editTitle",
            defaultValue: "Edit Workspace"
        )
        formHintLabel.stringValue = ws.layoutSummaryText
        formConfirmBtn.title = GotooL10n.text("workspace.switcher.form.update", defaultValue: "Update")
        selectedIconName = ws.iconName
        nameField.stringValue = ws.name
        syncIconSelection()
        updateFooterHintsText()
        layoutContent(resizePanel: true)
        rebuildKeyViewLoop()
        view.window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    private func closeForm() {
        isFormVisible = false
        editingWorkspaceID = nil
        isNameFieldFocused = false
        updateFieldFocusAppearances()
        formCard.isHidden = true
        updateFooterHintsText()
        layoutContent(resizePanel: true)
        rebuildKeyViewLoop()
        restoreFocusToSearchField()
    }

    private func restoreFocusToSearchField() {
        guard let panel = panelHost.panel, panel.isVisible, isPinned else { return }
        panel.makeFirstResponder(searchField)
    }

    @discardableResult
    public func handleEscapeKey() -> Bool {
        if isFormVisible {
            closeForm()
            return true
        }
        if !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
            applySearchQuery("")
            restoreFocusToSearchField()
            return true
        }
        closePopover(reason: .userKeyboard)
        return true
    }

    private func moveHighlight(delta: Int) {
        guard !filteredWorkspaces.isEmpty else { return }
        let next: Int
        if delta >= 0 {
            next = min(filteredWorkspaces.count - 1, (highlightedIndex ?? -1) + delta)
        } else {
            next = max(0, (highlightedIndex ?? 0) + delta)
        }
        highlightedIndex = next
        updateRowHighlights()
    }

    @discardableResult
    private func activateHighlightedWorkspace() -> Bool {
        if let idx = highlightedIndex, let ws = filteredWorkspaces[safe: idx] {
            activateAndClose(id: ws.id)
            return true
        }
        if let first = filteredWorkspaces.first {
            activateAndClose(id: first.id)
            return true
        }
        return false
    }

    private func targetWorkspaceForRowShortcut() -> SavedWorkspace? {
        if let idx = highlightedIndex, let ws = filteredWorkspaces[safe: idx] {
            return ws
        }
        if let responderView = panelHost.panel?.firstResponder as? NSView,
            let rowIdx = rowViews.firstIndex(where: { responderView === $0 || responderView.isDescendant(of: $0) }),
            let ws = filteredWorkspaces[safe: rowIdx]
        {
            return ws
        }
        return nil
    }

    @discardableResult
    private func editHighlightedWorkspace() -> Bool {
        guard let ws = targetWorkspaceForRowShortcut() else { return false }
        openEditForm(for: ws)
        return true
    }

    @discardableResult
    private func deleteHighlightedWorkspace() -> Bool {
        guard let ws = targetWorkspaceForRowShortcut() else { return false }
        deleteWorkspace(ws)
        return true
    }

    private func updateFooterHintsText() {
        keyboardHintsLabel.stringValue =
            isFormVisible
            ? GotooL10n.text("workspace.switcher.hints.form", defaultValue: "↵ Save Workspace  ·  Esc Cancel")
            : (showFooterRow
                ? GotooL10n.text(
                    "workspace.switcher.hints.update",
                    defaultValue: "↑↓ Select  ·  ↵ Switch  ·  ⌘S Update  ·  ⇧⌘S Save As"
                )
                : GotooL10n.text(
                    "workspace.switcher.hints.default",
                    defaultValue: "↑↓ Select  ·  ↵ Switch  ·  ⌘S Save  ·  Esc Close"
                ))
    }

    private func suggestedWorkspaceName() -> String {
        let activeName = AppState.activeWindowState.activePane?.currentURL.lastPathComponent ?? ""
        let existing = Set(AppState.shared.settings.workspaces.map(\.name))
        if !activeName.isEmpty && activeName != "/" && !existing.contains(activeName) {
            return activeName
        }
        var n = AppState.shared.settings.workspaces.count + 1
        while existing.contains(
            GotooL10n.format("workspace.switcher.numberedName", defaultValue: "Workspace %lld", n)
        ) {
            n += 1
        }
        return GotooL10n.format("workspace.switcher.numberedName", defaultValue: "Workspace %lld", n)
    }

    private func submitForm() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            NSSound.beep()
            announcementService.announce(
                GotooL10n.text("workspace.switcher.announce.emptyName", defaultValue: "Workspace name cannot be empty"),
                priority: .high,
                channel: .workspaceSwitcher,
                element: panelHost.panel ?? view
            )
            return
        }
        let isRename = editingWorkspaceID != nil
        if let editID = editingWorkspaceID {
            onRenameWorkspace?(editID, name, selectedIconName)
        } else {
            onSaveNewWorkspace?(name, selectedIconName)
        }
        isFormVisible = false
        editingWorkspaceID = nil
        isNameFieldFocused = false
        updateFieldFocusAppearances()
        formCard.isHidden = true
        reloadData()
        restoreFocusToSearchField()
        let announcement: String
        if isRename {
            let format = GotooL10n.text(
                "workspace.switcher.announce.renamedFormat",
                defaultValue: "Renamed workspace \"%@\""
            )
            announcement = String(format: format, name)
        } else {
            let format = GotooL10n.text(
                "workspace.switcher.announce.savedFormat",
                defaultValue: "Saved workspace \"%@\""
            )
            announcement = String(format: format, name)
        }
        announcementService.announce(
            announcement,
            priority: .medium,
            channel: .workspaceSwitcher,
            element: panelHost.panel ?? view
        )
    }

    private func activateAndClose(id: UUID) {
        onActivateWorkspace?(id)
        closePopover(reason: .selectionMovedFocus)
    }

    private func activateAndUpdate(id: UUID) {
        if AppState.shared.activeWorkspaceID == id {
            onUpdateActiveWorkspace?()
            reloadData()
        } else if let existing = AppState.shared.settings.workspaces.first(where: { $0.id == id }) {
            onSaveNewWorkspace?(existing.name, existing.iconName)
            reloadData()
        }
    }

    private func availableVisibleScreenFrame() -> NSRect? {
        if let anchorWin = anchorView?.window {
            return (anchorWin.screen ?? NSScreen.main)?.visibleFrame
        }
        return (panelHost.panel?.screen ?? NSScreen.main)?.visibleFrame
    }

    private func effectivePanelWidth() -> CGFloat {
        let scaled = DesignTokens.scaledDimension(basePanelWidth)
        guard let visibleFrame = availableVisibleScreenFrame() else {
            return scaled
        }
        let maxW = max(basePanelWidth, floor(visibleFrame.width - 16))
        return min(scaled, maxW)
    }

    private func maxAllowedPopoverHeight() -> CGFloat? {
        guard let visibleFrame = availableVisibleScreenFrame() else { return nil }
        let fullVisibleMax = max(220, floor(visibleFrame.height - 16))
        guard let anchor = anchorView, let hostWin = anchor.window else {
            return fullVisibleMax
        }
        let anchorOnScreen = hostWin.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let spaceBelow = floor(anchorOnScreen.minY - 4 - (visibleFrame.minY + 8))
        let spaceAbove = floor((visibleFrame.maxY - 8) - (anchorOnScreen.maxY + 4))
        let bestVerticalSpace = max(spaceBelow, spaceAbove)
        guard bestVerticalSpace >= 220 else { return fullVisibleMax }
        return min(fullVisibleMax, bestVerticalSpace)
    }

    private func layoutContent(resizePanel: Bool) {
        guard isViewLoaded else { return }
        let w = panelWidth
        let pad: CGFloat = 12
        let innerW = w - pad * 2
        let textScale = DesignTokens.activeTextScale

        // 1. Search bar metrics
        let clearSize = max(DesignTokens.minPointerTargetSize, min(32, DesignTokens.scaledDimension(DesignTokens.minPointerTargetSize)))
        let searchFieldH = ceil(searchField.intrinsicContentSize.height)
        let searchBoxH = max(DesignTokens.scaledDimension(28), max(clearSize + 4, searchFieldH + 6))
        let searchH = searchBoxH + 10

        // 2. Active workspace card metrics
        let activeIconSize = max(26, min(40, DesignTokens.scaledDimension(26)))
        let activeTitleH = max(16, ceil(activeTitleLabel.intrinsicContentSize.height))
        let activeSubH = max(14, ceil(activeSubtitleLabel.intrinsicContentSize.height))
        let actionBtnH = max(26, ceil(max(savePrimaryBtn.intrinsicContentSize.height, restoreBtn.intrinsicContentSize.height)))
        let badgeIntrinsic = statusBadge.intrinsicContentSize
        let badgeH = max(18, ceil(badgeIntrinsic.height))
        let activeTopBlockH = max(activeIconSize, activeTitleH + 2 + activeSubH)
        let activeCardH = max(DesignTokens.scaledDimension(76), 9 + activeTopBlockH + 8 + actionBtnH + 8)

        // 3. Inline form card metrics
        let formHeaderH = max(15, ceil(formHeaderLabel.intrinsicContentSize.height))
        let formHintH = max(13, ceil(formHintLabel.intrinsicContentSize.height))
        let iconSize = max(DesignTokens.minPointerTargetSize, min(32, DesignTokens.scaledDimension(24)))
        let iconGap: CGFloat = textScale > 1.0 ? DesignTokens.compactControlGap : 2
        let iconRowGap: CGFloat = DesignTokens.compactControlGap
        let iconCount = iconChoiceButtons.count
        let availableIconW = max(iconSize, innerW - 16)
        let singleRowIconsW = CGFloat(iconCount) * iconSize + CGFloat(max(0, iconCount - 1)) * iconGap
        let iconRowCount: Int
        let iconsPerRow: Int
        if iconCount == 0 || singleRowIconsW <= availableIconW {
            iconRowCount = iconCount == 0 ? 0 : 1
            iconsPerRow = max(1, iconCount)
        } else {
            let maxPerRow = max(1, Int(floor((availableIconW + iconGap) / (iconSize + iconGap))))
            iconRowCount = max(2, Int(ceil(Double(iconCount) / Double(maxPerRow))))
            iconsPerRow = Int(ceil(Double(iconCount) / Double(iconRowCount)))
        }
        let iconsBlockH: CGFloat =
            iconRowCount == 0
            ? 0
            : CGFloat(iconRowCount) * iconSize + CGFloat(max(0, iconRowCount - 1)) * iconRowGap

        let confirmW = max(50, ceil(formConfirmBtn.intrinsicContentSize.width))
        let cancelW = max(46, ceil(formCancelBtn.intrinsicContentSize.width))
        let formBtnH = max(
            DesignTokens.minPointerTargetSize,
            ceil(max(formConfirmBtn.intrinsicContentSize.height, formCancelBtn.intrinsicContentSize.height))
        )
        let nameFieldH = max(DesignTokens.scaledDimension(26), max(formBtnH, ceil(nameField.intrinsicContentSize.height) + 6))
        let formBottomH = max(nameFieldH, formBtnH)
        let formCardH: CGFloat =
            isFormVisible
            ? max(DesignTokens.scaledDimension(112), 8 + formHeaderH + 2 + formHintH + 6 + iconsBlockH + 8 + formBottomH + 9)
            : 0

        // 4. List & footer metrics
        let listSectionH = max(16, ceil(listSectionLabel.intrinsicContentSize.height))
        let listCountH = max(16, ceil(listCountLabel.intrinsicContentSize.height))
        let listHeaderH = max(18, max(listSectionH, listCountH) + 2)
        let rowH = WorkspaceRowView.preferredRowHeight()
        let rowGap: CGFloat = 2
        let emptyLabelH = max(16, ceil(emptyLabel.intrinsicContentSize.height))
        let minListH = max(38, emptyLabelH + 16)
        let contentListH: CGFloat =
            filteredWorkspaces.isEmpty
            ? minListH
            : CGFloat(filteredWorkspaces.count) * rowH + CGFloat(max(0, filteredWorkspaces.count - 1)) * rowGap
        let desiredScrollH: CGFloat = min(DesignTokens.scaledDimension(210), max(minListH, contentListH))

        let hintsH = max(14, ceil(keyboardHintsLabel.intrinsicContentSize.height))
        let saveAsNewBtnH = max(DesignTokens.minPointerTargetSize, ceil(saveAsNewBtn.intrinsicContentSize.height))
        let saveAsNewShortcutH = max(14, ceil(saveAsNewShortcutLabel.intrinsicContentSize.height))
        let footerH: CGFloat =
            showFooterRow
            ? max(DesignTokens.scaledDimension(62), 7 + hintsH + 6 + max(saveAsNewBtnH, saveAsNewShortcutH) + 7)
            : max(DesignTokens.scaledDimension(28), 7 + hintsH + 7)
        let footerBlockH: CGFloat = 8 + footerH

        let nonScrollH =
            searchH
            + 12 + activeCardH
            + (isFormVisible ? (10 + formCardH) : 0)
            + 12 + listHeaderH
            + 4
            + footerBlockH

        let scrollH: CGFloat
        if let maxAllowedH = maxAllowedPopoverHeight() {
            let remaining = floor(maxAllowedH - nonScrollH)
            scrollH = min(desiredScrollH, max(min(minListH, desiredScrollH), remaining))
        } else {
            scrollH = desiredScrollH
        }

        let totalH = nonScrollH + scrollH
        let newSize = NSSize(width: w, height: totalH)
        preferredContentSize = newSize

        if resizePanel {
            if panelHost.isShown {
                panelHost.resizeBelowAnchor(anchorView, newSize: newSize)
            } else {
                view.frame = NSRect(origin: .zero, size: newSize)
            }
        }

        let boundsH = view.bounds.height > 0 ? view.bounds.height : totalH
        var y = boundsH

        // 1. 顶部一体化搜索栏
        y -= searchH
        let searchBoxY = y + floor((searchH - searchBoxH) / 2)
        searchContainer.frame = NSRect(x: pad, y: searchBoxY, width: innerW, height: searchBoxH)
        let scW = searchContainer.frame.width
        let searchIconW = max(14, DesignTokens.scaledDimension(14))
        searchIcon.frame = NSRect(x: 8, y: 0, width: searchIconW, height: searchBoxH)
        searchClearBtn.frame = NSRect(
            x: scW - clearSize - 2,
            y: floor((searchBoxH - clearSize) / 2),
            width: clearSize,
            height: clearSize
        )
        let fieldX = 8 + searchIconW + 6
        let fieldMaxX = searchClearBtn.isHidden ? (scW - 8) : (searchClearBtn.frame.minX - DesignTokens.compactControlGap)
        searchField.frame = NSRect(x: fieldX, y: 0, width: max(40, fieldMaxX - fieldX), height: searchBoxH)
        searchDivider.frame = NSRect(x: 0, y: y, width: w, height: DesignTokens.strokeHairline)

        // 2. 当前工作区卡片
        y -= 12 + activeCardH
        activeCard.frame = NSRect(x: pad, y: y, width: innerW, height: activeCardH)
        activeIconBg.frame = NSRect(x: 10, y: activeCardH - 10 - activeIconSize, width: activeIconSize, height: activeIconSize)
        activeIconView.frame = activeIconBg.bounds

        let badgeW = min(max(118, floor(innerW * 0.36)), max(48, ceil(badgeIntrinsic.width)))
        let titleX = 10 + activeIconSize + 8
        let activeTitleY = activeCardH - 9 - activeTitleH
        let activeSubY = activeTitleY - 2 - activeSubH
        let badgeY = min(activeCardH - 6 - badgeH, max(8 + actionBtnH + 4, activeTitleY + floor((activeTitleH - badgeH) / 2)))
        statusBadge.frame = NSRect(x: innerW - 10 - badgeW, y: badgeY, width: badgeW, height: badgeH)

        let titleMaxW = max(60, statusBadge.frame.minX - titleX - 8)
        activeTitleLabel.frame = NSRect(x: titleX, y: activeTitleY, width: titleMaxW, height: activeTitleH)
        activeSubtitleLabel.frame = NSRect(x: titleX, y: activeSubY, width: innerW - titleX - 10, height: activeSubH)

        let btnW = floor((innerW - 20 - 8) / 2)
        savePrimaryBtn.frame = NSRect(x: 10, y: 8, width: btnW, height: actionBtnH)
        restoreBtn.frame = NSRect(x: 10 + btnW + 8, y: 8, width: btnW, height: actionBtnH)

        // 3. 内联保存/编辑表单
        if isFormVisible {
            y -= 10 + formCardH
            formCard.frame = NSRect(x: pad, y: y, width: innerW, height: formCardH)
            let headerY = formCardH - 8 - formHeaderH
            let hintY = headerY - 2 - formHintH
            formHeaderLabel.frame = NSRect(x: 10, y: headerY, width: innerW - 20, height: formHeaderH)
            formHintLabel.frame = NSRect(x: 10, y: hintY, width: innerW - 20, height: formHintH)

            var currentRowTopY = hintY - 6
            for rowIndex in 0..<iconRowCount {
                let start = rowIndex * iconsPerRow
                let end = min(iconCount, start + iconsPerRow)
                let countInRow = end - start
                let rowIconsW = CGFloat(countInRow) * iconSize + CGFloat(max(0, countInRow - 1)) * iconGap
                var ix = floor((innerW - rowIconsW) / 2)
                let iy = currentRowTopY - iconSize
                for idx in start..<end {
                    iconChoiceButtons[idx].frame = NSRect(x: ix, y: iy, width: iconSize, height: iconSize)
                    ix += iconSize + iconGap
                }
                currentRowTopY = iy - iconRowGap
            }

            let controlGap = DesignTokens.compactControlGap
            let fieldW = max(90, innerW - 20 - confirmW - cancelW - 6 - controlGap)
            nameFieldBg.frame = NSRect(x: 10, y: 9, width: fieldW, height: nameFieldH)
            nameField.frame = NSRect(x: 8, y: 0, width: max(40, fieldW - 16), height: nameFieldH)
            let formBtnY = 9 + floor((nameFieldH - formBtnH) / 2)
            formConfirmBtn.frame = NSRect(x: nameFieldBg.frame.maxX + 6, y: formBtnY, width: confirmW, height: formBtnH)
            formCancelBtn.frame = NSRect(x: formConfirmBtn.frame.maxX + controlGap, y: formBtnY, width: cancelW, height: formBtnH)
        }

        // 4. 已保存工作区列表
        y -= 12 + listHeaderH
        let countW = max(48, ceil(listCountLabel.intrinsicContentSize.width) + 4)
        listSectionLabel.frame = NSRect(x: pad + 2, y: y + floor((listHeaderH - listSectionH) / 2), width: innerW - countW - 8, height: listSectionH)
        listCountLabel.frame = NSRect(x: w - pad - countW, y: y + floor((listHeaderH - listCountH) / 2), width: countW, height: listCountH)

        y -= 4 + scrollH
        listScrollView.frame = NSRect(x: pad, y: y, width: innerW, height: scrollH)
        let docH = max(scrollH, contentListH)
        listDocumentView.frame = NSRect(x: 0, y: 0, width: innerW, height: docH)

        var ry: CGFloat = 0
        for row in rowViews {
            row.frame = NSRect(x: 0, y: ry, width: innerW, height: rowH)
            ry += rowH + rowGap
        }
        emptyLabel.frame = NSRect(x: pad + 8, y: y + floor((scrollH - emptyLabelH) / 2), width: innerW - 16, height: emptyLabelH)

        // 5. 底部快捷键提示条 + 条件「另存为新工作区」操作行
        footerDivider.isHidden = false
        keyboardHintsLabel.isHidden = false
        updateFooterHintsText()
        saveAsNewBtn.isHidden = !showFooterRow
        saveAsNewShortcutLabel.isHidden = !showFooterRow
        footerDivider.frame = NSRect(x: 0, y: footerH, width: w, height: DesignTokens.strokeHairline)
        keyboardHintsLabel.frame = NSRect(x: pad + 2, y: 7, width: innerW - 4, height: hintsH)
        if showFooterRow {
            let scW = max(46, ceil(saveAsNewShortcutLabel.intrinsicContentSize.width) + 4)
            let actionRowY = 7 + hintsH + 6
            let newBtnW = max(140, ceil(saveAsNewBtn.intrinsicContentSize.width))
            saveAsNewBtn.frame = NSRect(x: pad, y: actionRowY, width: min(innerW - scW - 6, newBtnW), height: saveAsNewBtnH)
            saveAsNewShortcutLabel.frame = NSRect(
                x: w - pad - scW,
                y: actionRowY + floor((saveAsNewBtnH - saveAsNewShortcutH) / 2),
                width: scW,
                height: saveAsNewShortcutH
            )
        }
    }

    // MARK: - 文本与键盘交互

    public func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField {
            isSearchFocused = true
            updateFieldFocusAppearances()
        } else if field === nameField {
            isNameFieldFocused = true
            updateFieldFocusAppearances()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField {
            if searchField.isUpdatingPlaceholder { return }
            isSearchFocused = false
            updateFieldFocusAppearances()
        } else if field === nameField {
            if nameField.isUpdatingPlaceholder { return }
            isNameFieldFocused = false
            updateFieldFocusAppearances()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === searchField else { return }
        applySearchQuery(searchField.stringValue)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === searchField {
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                moveHighlight(delta: 1)
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                moveHighlight(delta: -1)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                _ = activateHighlightedWorkspace()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                handleEscapeKey()
                return true
            }
        } else if control === nameField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                submitForm()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                closeForm()
                return true
            }
        }
        return false
    }

    private func updateRowHighlights() {
        for (idx, row) in rowViews.enumerated() {
            row.setKeyboardHighlighted(highlightedIndex == idx)
        }
        if let idx = highlightedIndex, let row = rowViews[safe: idx] {
            listDocumentView.scrollToVisible(row.frame)
        }
        rebuildKeyViewLoop()
    }

    // MARK: - 按钮动作

    @objc private func savePrimaryClicked() {
        if let activeWS = AppState.shared.activeWorkspace {
            let summary = onChangeSummaryRequested?() ?? WorkspaceChangeSummary()
            if summary.hasChanges {
                onUpdateActiveWorkspace?()
                reloadData()
                let format = GotooL10n.text(
                    "workspace.switcher.announce.savedFormat",
                    defaultValue: "Saved workspace \"%@\""
                )
                announcementService.announce(
                    String(format: format, activeWS.name),
                    priority: .medium,
                    channel: .workspaceSwitcher,
                    element: panelHost.panel ?? view
                )
            } else {
                openCreateForm()
            }
        } else {
            openCreateForm()
        }
    }

    @objc private func restoreClicked() {
        let activeName = AppState.shared.activeWorkspace?.name
        onRestoreChanges?()
        reloadData()
        let message: String
        if let activeName {
            let format = GotooL10n.text(
                "workspace.status.restoredSavedFormat",
                defaultValue: "Restored workspace \"%@\" to saved layout"
            )
            message = String(format: format, activeName)
        } else {
            message = GotooL10n.text(
                "workspace.status.restoredBaseline",
                defaultValue: "Restored initial window layout"
            )
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .workspaceSwitcher,
            element: panelHost.panel ?? view
        )
    }

    @objc private func openCreateFormClicked() {
        openCreateForm()
    }

    @objc private func confirmFormClicked() {
        submitForm()
    }

    @objc private func cancelFormClicked() {
        closeForm()
    }
}

// MARK: - 辅助视图

@MainActor
internal final class WorkspaceIconChoiceButton: GotooFocusableView {
    let symbolName: String
    var onSelect: ((String) -> Void)?
    var isSelected: Bool = false {
        didSet {
            guard isSelected != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    private var hovered = false

    init(symbol: String) {
        self.symbolName = symbol
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(symbolName)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(symbolName)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { Self.localizedLabel(for: symbolName) }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isSelected }

    static func localizedLabel(for symbolName: String) -> String {
        switch symbolName {
        case "square.stack.3d.up":
            return GotooL10n.text("workspace.switcher.icon.stack", defaultValue: "Workspace stack icon")
        case "folder.fill":
            return GotooL10n.text("workspace.switcher.icon.folder", defaultValue: "Folder icon")
        case "hammer.fill":
            return GotooL10n.text("workspace.switcher.icon.hammer", defaultValue: "Tools icon")
        case "terminal.fill":
            return GotooL10n.text("workspace.switcher.icon.terminal", defaultValue: "Terminal icon")
        case "doc.text.fill":
            return GotooL10n.text("workspace.switcher.icon.document", defaultValue: "Document icon")
        case "photo.on.rectangle.angled":
            return GotooL10n.text("workspace.switcher.icon.photos", defaultValue: "Photos icon")
        case "globe":
            return GotooL10n.text("workspace.switcher.icon.globe", defaultValue: "Globe icon")
        case "sparkles":
            return GotooL10n.text("workspace.switcher.icon.sparkles", defaultValue: "Sparkles icon")
        case "archivebox.fill":
            return GotooL10n.text("workspace.switcher.icon.archive", defaultValue: "Archive icon")
        case "briefcase.fill":
            return GotooL10n.text("workspace.switcher.icon.briefcase", defaultValue: "Briefcase icon")
        default:
            return symbolName
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        if isSelected {
            theme.accentSoft.setFill()
            path.fill()
            theme.accent.withAlphaComponent(0.7).setStroke()
            path.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            path.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            path.fill()
        }
        let symbolPointSize = min(max(12, bounds.height - 10), DesignTokens.scaledDimension(12))
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: symbolPointSize,
            weight: .medium,
            tint: isSelected ? theme.accent : theme.inkSecondary,
            in: bounds,
            accessibilityDescription: Self.localizedLabel(for: symbolName),
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )
        drawKeyboardFocusRingIfNeeded()
    }
}

@MainActor
internal final class WorkspaceRowView: GotooFocusableView, TextScaleResponsive {
    var onSelect: (() -> Void)?
    var onUpdateHere: (() -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    var onOpenLinkedHub: ((UUID) -> Void)?
    var onMenuTracking: ((Bool) -> Void)?
    var onActionButtonsVisibilityChanged: (() -> Void)?

    private var workspace: SavedWorkspace?
    private var isActiveWorkspace = false
    private var isKeyboardHighlighted = false
    private var isHovered = false
    private var lastActionsVisible = false

    private let iconBg = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(symbol: SavedWorkspace.defaultIconName, pointSize: 13, weight: .medium)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let activeBadge = GotooCenteredSymbolView(
        symbol: "checkmark.circle.fill",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("workspace.switcher.row.activeState", defaultValue: "Current Workspace")
    )
    private let returnHintLabel = NSTextField(labelWithString: "↵")
    private let hubBtn = IconToolButton(
        symbol: ProjectHub.defaultIconName,
        tooltip: GotooL10n.text("workspace.hub.openLinked", defaultValue: "Open Linked Project Hub")
    )
    private let editBtn = IconToolButton(
        symbol: "pencil",
        tooltip: GotooL10n.text("workspace.switcher.action.edit", defaultValue: "Edit")
    )
    private let deleteBtn = IconToolButton(
        symbol: "trash",
        tooltip: GotooL10n.text("workspace.switcher.action.delete", defaultValue: "Delete")
    )

    internal var hubButtonForTesting: IconToolButton { hubBtn }
    internal var editButtonForTesting: IconToolButton { editBtn }
    internal var deleteButtonForTesting: IconToolButton { deleteBtn }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }

    static func preferredRowHeight() -> CGFloat {
        let titleFont = DesignTokens.fontMedium(12.5)
        let subtitleFont = DesignTokens.fontSmall(10.5)
        let titleH = max(15, ceil(titleFont.ascender - titleFont.descender + titleFont.leading + 1))
        let subtitleH = max(13, ceil(subtitleFont.ascender - subtitleFont.descender + subtitleFont.leading + 1))
        let minContentH = 6 + titleH + 2 + subtitleH + 5
        return max(DesignTokens.scaledRowHeight(42), max(DesignTokens.minPointerTargetSize + 8, minContentH))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 2, dy: 1) }

    private var hasLinkedHub: Bool {
        workspace?.linkedHubID.flatMap { AppState.shared.projectHub(id: $0) } != nil
    }

    private var isActionChildFocused: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === hubBtn || responder === editBtn || responder === deleteBtn
    }

    private var shouldShowActionButtons: Bool {
        isHovered || isKeyboardHighlighted || isKeyboardFocused || isActionChildFocused
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?()
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        let menu = buildContextMenu()
        onMenuTracking?(true)
        defer { onMenuTracking?(false) }
        menu.popUp(positioning: nil, at: NSPoint(x: min(max(12, bounds.width - 12), 24), y: bounds.midY), in: self)
        return true
    }

    private func setup() {
        wantsLayer = true
        iconBg.cornerRadius = DesignTokens.radiusControl
        titleLabel.font = DesignTokens.fontMedium(12.5)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        hubBtn.symbolPointSize = 11
        hubBtn.isHidden = true
        hubBtn.onClick = { [weak self] in
            guard let hubID = self?.workspace?.linkedHubID else { return }
            self?.onOpenLinkedHub?(hubID)
        }
        hubBtn.onFocusChanged = { [weak self] _ in
            self?.syncActionButtonVisibility()
        }

        editBtn.symbolPointSize = 11
        editBtn.isHidden = true
        editBtn.onClick = { [weak self] in self?.onEdit?() }
        editBtn.onFocusChanged = { [weak self] _ in
            self?.syncActionButtonVisibility()
        }

        deleteBtn.symbolPointSize = 11
        deleteBtn.isHidden = true
        deleteBtn.onClick = { [weak self] in self?.onDelete?() }
        deleteBtn.onFocusChanged = { [weak self] _ in
            self?.syncActionButtonVisibility()
        }

        onFocusChanged = { [weak self] _ in
            self?.syncActionButtonVisibility()
        }

        let hintCell = OpticallyCenteredTextFieldCell(textCell: "↵")
        hintCell.alignment = .center
        returnHintLabel.cell = hintCell
        returnHintLabel.font = DesignTokens.fontMonoDigits(11, weight: .medium)
        returnHintLabel.alignment = .center
        returnHintLabel.isHidden = true

        iconBg.addSubview(iconView)
        for v: NSView in [iconBg, titleLabel, subtitleLabel, activeBadge, returnHintLabel, hubBtn, editBtn, deleteBtn] {
            addSubview(v)
        }
    }

    private func syncActionButtonVisibility() {
        let visible = shouldShowActionButtons
        editBtn.isHidden = !visible
        deleteBtn.isHidden = !visible
        hubBtn.isHidden = !hasLinkedHub
        needsLayout = true
        needsDisplay = true
        if visible != lastActionsVisible {
            lastActionsVisible = visible
            onActionButtonsVisibilityChanged?()
        }
    }

    func configure(workspace: SavedWorkspace, isActive: Bool, isKeyboardHighlighted: Bool) {
        self.workspace = workspace
        self.isActiveWorkspace = isActive
        self.isKeyboardHighlighted = isKeyboardHighlighted

        iconView.symbolName = workspace.iconName
        titleLabel.stringValue = workspace.name
        subtitleLabel.stringValue = workspace.layoutSummaryText
        activeBadge.isHidden = !isActive
        let actionsVisible = shouldShowActionButtons
        editBtn.isHidden = !actionsVisible
        deleteBtn.isHidden = !actionsVisible
        hubBtn.isHidden = !hasLinkedHub
        lastActionsVisible = actionsVisible
        applyTheme()
        applyTextScale()
        needsLayout = true
        needsDisplay = true
    }

    func setKeyboardHighlighted(_ highlighted: Bool) {
        guard isKeyboardHighlighted != highlighted else { return }
        isKeyboardHighlighted = highlighted
        syncActionButtonVisibility()
    }

    func applyTextScale() {
        titleLabel.font = DesignTokens.fontMedium(12.5)
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        returnHintLabel.font = DesignTokens.fontMonoDigits(11, weight: .medium)
        iconView.pointSize = DesignTokens.scaledDimension(13)
        activeBadge.pointSize = DesignTokens.scaledDimension(12)
        let actionIconSize = min(16, DesignTokens.scaledDimension(11))
        hubBtn.symbolPointSize = actionIconSize
        editBtn.symbolPointSize = actionIconSize
        deleteBtn.symbolPointSize = actionIconSize
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconBg.backgroundColor = isActiveWorkspace ? theme.accentSoft : theme.controlBg
        iconView.tintColor = isActiveWorkspace ? theme.accent : theme.inkSecondary
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkTertiary
        activeBadge.tintColor = theme.accent
        returnHintLabel.textColor = theme.inkSecondary
        hubBtn.needsDisplay = true
        editBtn.needsDisplay = true
        deleteBtn.needsDisplay = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let iconSize = max(26, min(36, DesignTokens.scaledDimension(26)))
        iconBg.frame = NSRect(x: 8, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)
        iconView.frame = iconBg.bounds

        var rightX = w - 6
        let btnSize = DesignTokens.minPointerTargetSize
        let btnGap = DesignTokens.compactControlGap
        let actionsVisible = shouldShowActionButtons
        if actionsVisible {
            deleteBtn.isHidden = false
            editBtn.isHidden = false
            rightX -= btnSize
            deleteBtn.frame = NSRect(x: rightX, y: floor((h - btnSize) / 2), width: btnSize, height: btnSize)
            rightX -= btnGap + btnSize
            editBtn.frame = NSRect(x: rightX, y: floor((h - btnSize) / 2), width: btnSize, height: btnSize)
            if hasLinkedHub {
                hubBtn.isHidden = false
                rightX -= btnGap + btnSize
                hubBtn.frame = NSRect(x: rightX, y: floor((h - btnSize) / 2), width: btnSize, height: btnSize)
            } else {
                hubBtn.isHidden = true
            }
            rightX -= btnGap
        } else {
            deleteBtn.isHidden = true
            editBtn.isHidden = true
            if hasLinkedHub {
                hubBtn.isHidden = false
                rightX -= btnSize
                hubBtn.frame = NSRect(x: rightX, y: floor((h - btnSize) / 2), width: btnSize, height: btnSize)
                rightX -= btnGap
            } else {
                hubBtn.isHidden = true
            }
        }
        lastActionsVisible = actionsVisible

        if isActiveWorkspace {
            let badgeW = max(14, min(20, DesignTokens.scaledDimension(14)))
            rightX -= badgeW + 2
            activeBadge.frame = NSRect(x: rightX, y: 0, width: badgeW, height: h)
            rightX -= 4
        }

        if isKeyboardHighlighted && !isHovered && !actionsVisible {
            returnHintLabel.isHidden = false
            rightX -= 18
            returnHintLabel.frame = NSRect(x: rightX, y: 0, width: 16, height: h)
            rightX -= 4
        } else {
            returnHintLabel.isHidden = true
        }

        let textX = 8 + iconSize + 8
        let textW = max(40, rightX - textX)
        let titleH = max(15, ceil(titleLabel.intrinsicContentSize.height))
        let subtitleH = max(13, ceil(subtitleLabel.intrinsicContentSize.height))
        let textGap: CGFloat = 2
        let blockH = titleH + textGap + subtitleH
        let bottomY = max(2, floor((h - blockH) / 2))
        subtitleLabel.frame = NSRect(x: textX, y: bottomY, width: textW, height: subtitleH)
        titleLabel.frame = NSRect(x: textX, y: bottomY + subtitleH + textGap, width: textW, height: titleH)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        syncActionButtonVisibility()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        syncActionButtonVisibility()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        if !hubBtn.isHidden && hubBtn.frame.contains(pt) { return }
        if !editBtn.isHidden && editBtn.frame.contains(pt) { return }
        if !deleteBtn.isHidden && deleteBtn.frame.contains(pt) { return }
        onSelect?()
    }

    internal func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let switchItem = NSMenuItem(
            title: GotooL10n.text("workspace.switcher.menu.switch", defaultValue: "Switch to This Workspace"),
            action: #selector(menuSwitch),
            keyEquivalent: ""
        )
        switchItem.target = self
        menu.addItem(switchItem)

        let updateItem = NSMenuItem(
            title: GotooL10n.text(
                "workspace.switcher.menu.updateWithCurrentLayout",
                defaultValue: "Update with Current Window Layout"
            ),
            action: #selector(menuUpdateHere),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)

        let editItem = NSMenuItem(
            title: GotooL10n.text("workspace.switcher.menu.renameAndIcon", defaultValue: "Rename & Change Icon…"),
            action: #selector(menuEdit),
            keyEquivalent: ""
        )
        editItem.target = self
        menu.addItem(editItem)

        menu.addItem(.separator())
        let deleteItem = NSMenuItem(
            title: GotooL10n.text("workspace.switcher.menu.delete", defaultValue: "Delete Workspace"),
            action: #selector(menuDelete),
            keyEquivalent: ""
        )
        deleteItem.target = self
        menu.addItem(deleteItem)
        return menu
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = buildContextMenu()
        onMenuTracking?(true)
        defer { onMenuTracking?(false) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func menuSwitch() { onSelect?() }
    @objc private func menuUpdateHere() { onUpdateHere?() }
    @objc private func menuEdit() { onEdit?() }
    @objc private func menuDelete() { onDelete?() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        guard let workspace else { return titleLabel.stringValue }
        let subtitle = workspace.layoutSummaryText
        if isActiveWorkspace {
            let activeText = GotooL10n.text("workspace.switcher.row.activeState", defaultValue: "Active")
            return "\(workspace.name), \(activeText), \(subtitle)"
        }
        return "\(workspace.name), \(subtitle)"
    }

    override func accessibilityValue() -> Any? {
        isActiveWorkspace
            ? GotooL10n.text("workspace.switcher.row.activeState", defaultValue: "Active")
            : nil
    }

    override func isAccessibilitySelected() -> Bool {
        isActiveWorkspace || isKeyboardHighlighted
    }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        if !hubBtn.isHidden { children.append(hubBtn) }
        if !editBtn.isHidden { children.append(editBtn) }
        if !deleteBtn.isHidden { children.append(deleteBtn) }
        return children
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        let switchTitle = GotooL10n.text("workspace.switcher.action.switch", defaultValue: "Switch to Workspace")
        actions.append(
            NSAccessibilityCustomAction(name: switchTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onSelect = self.onSelect else { return false }
                    onSelect()
                    return true
                }
            }
        )
        let updateTitle = GotooL10n.text("workspace.switcher.action.update", defaultValue: "Update with Current Layout")
        actions.append(
            NSAccessibilityCustomAction(name: updateTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onUpdateHere = self.onUpdateHere else { return false }
                    onUpdateHere()
                    return true
                }
            }
        )
        let editTitle = GotooL10n.text("workspace.switcher.action.edit", defaultValue: "Rename and Change Icon")
        actions.append(
            NSAccessibilityCustomAction(name: editTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onEdit = self.onEdit else { return false }
                    onEdit()
                    return true
                }
            }
        )
        if hasLinkedHub {
            let hubTitle = GotooL10n.text("workspace.hub.openLinked", defaultValue: "Open Linked Project Hub")
            actions.append(
                NSAccessibilityCustomAction(name: hubTitle) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let hubID = self.workspace?.linkedHubID, let onOpenLinkedHub = self.onOpenLinkedHub else {
                            return false
                        }
                        onOpenLinkedHub(hubID)
                        return true
                    }
                }
            )
        }
        let deleteTitle = GotooL10n.text("workspace.switcher.action.delete", defaultValue: "Delete Workspace")
        actions.append(
            NSAccessibilityCustomAction(name: deleteTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onDelete = self.onDelete else { return false }
                    onDelete()
                    return true
                }
            }
        )
        return actions
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 2, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        if isKeyboardHighlighted {
            theme.accentSoft.setFill()
            path.fill()
        } else if isHovered {
            theme.rowHover.setFill()
            path.fill()
        } else if isActiveWorkspace {
            theme.controlBg.setFill()
            path.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}
