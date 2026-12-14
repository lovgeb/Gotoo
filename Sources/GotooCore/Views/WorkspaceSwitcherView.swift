import AppKit

/// 顶部交通灯右侧「工作区」切换按钮：
/// 默认无边框幽灵态与三颗交通灯和谐共存，悬停/展开时浮现柔和胶囊底色，展示图标 + 名称 + 变动圆点 + 下拉箭头。
@MainActor
public final class WorkspaceSwitcherButton: NSView {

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

    public private(set) var workspaceTitle: String = "工作区"
    public private(set) var iconName: String = SavedWorkspace.defaultIconName
    public private(set) var isNamedWorkspace: Bool = false
    public private(set) var isModified: Bool = false

    private let iconView = GotooCenteredSymbolView(
        symbol: SavedWorkspace.defaultIconName,
        pointSize: 13,
        weight: .medium,
        accessibilityLabel: "工作区"
    )
    private let titleLabel = NSTextField(labelWithString: "工作区")
    private let chevronView = GotooCenteredSymbolView(
        symbol: "chevron.down",
        pointSize: 8.5,
        weight: .semibold,
        accessibilityLabel: "切换工作区"
    )

    private var hovered = false
    private var pressed = false
    private var showsKeyboardFocusRing = false
    private var customTooltipText: String?
    public private(set) var typographyTier: TypographyTier = .standard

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

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        let titleCell = OpticallyCenteredTextFieldCell(textCell: "工作区")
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
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "工作区" : title
        let resolvedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SavedWorkspace.defaultIconName : iconName

        self.workspaceTitle = resolvedTitle
        self.iconName = resolvedIcon
        self.isNamedWorkspace = isNamedWorkspace
        self.isModified = isModified

        iconView.symbolName = resolvedIcon
        titleLabel.stringValue = resolvedTitle

        if isNamedWorkspace {
            let status = isModified ? (changeHint ?? "已变动") : "已同步"
            self.toolTip = "\(resolvedTitle) · \(status)"
        } else {
            let status = isModified ? (changeHint ?? "已变动") : "未保存"
            self.toolTip = "工作区 · \(status)"
        }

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

    public var displayedTitleFrame: NSRect {
        titleLabel.isHidden ? .zero : titleLabel.frame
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
        addTrackingArea(NSTrackingArea(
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
        showsKeyboardFocusRing = false
        GotooTooltipController.shared.hide(for: self)
        pressed = true
        needsDisplay = true
    }

    public override var acceptsFirstResponder: Bool {
        !isCurrentEventMouseClick()
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        let isKeyboardFocus = !isCurrentEventMouseClick()
        showsKeyboardFocusRing = isKeyboardFocus
        needsDisplay = true
        if isKeyboardFocus && !suppressesHoverTooltip {
            GotooTooltipController.shared.showForFocus(text: customTooltipText, for: self, anchorRect: bounds)
        }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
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
    public override func accessibilityLabel() -> String? { "工作区：\(workspaceTitle)" }
    public override func accessibilityHelp() -> String? { customTooltipText }
    public override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6.5, yRadius: 6.5)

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

        if showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5.5, yRadius: 5.5)
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}

// MARK: - 工作区下拉管理浮层（主题一致的无边框悬浮面板：搜索 / 保存 / 恢复变动 / 切换 / 编辑）

@MainActor
public final class WorkspacePopoverController: NSViewController, NSWindowDelegate, NSTextFieldDelegate {

    public var onActivateWorkspace: ((UUID) -> Void)?
    public var onSaveNewWorkspace: ((String, String) -> Void)?
    public var onUpdateActiveWorkspace: (() -> Void)?
    public var onRestoreChanges: (() -> Void)?
    public var onRenameWorkspace: ((UUID, String, String) -> Void)?
    public var onDeleteWorkspace: ((UUID) -> Void)?
    public var onLayoutSummaryRequested: (() -> String)?
    public var onChangeSummaryRequested: (() -> WorkspaceChangeSummary)?
    public var onPopoverOpened: (() -> Void)?
    public var onPopoverClosed: (() -> Void)?
    public var onFallbackFocusRestore: ((NSWindow) -> Bool)?

    public private(set) var visibleWorkspaceIDs: [UUID] = []
    public private(set) var isPinned: Bool = false
    public private(set) var isHoverPreview: Bool = false
    public var openDelay: TimeInterval = 0.09
    public var closeDelay: TimeInterval = 0.22
    public var clickAfterHoverDebounce: TimeInterval = 0.30
    public var bypassAppActiveCheckForTesting: Bool = false
    public var panelForTesting: NSPanel? { panel }
    public var searchFieldForTesting: NSTextField { searchField }
    public var nameFieldForTesting: NSTextField { nameField }
    public var isFormVisibleForTesting: Bool { isFormVisible }
    public var highlightedIndexForTesting: Int? { highlightedIndex }
    public func openCreateFormForTesting() { openCreateForm() }
    public func closeFormForTesting() { closeForm() }
    public func submitFormForTesting() { submitForm() }

    public var isShown: Bool {
        panel?.isVisible == true
    }

    public var shouldSuppressImmediateReopen: Bool {
        ProcessInfo.processInfo.systemUptime - lastDismissUptime < 0.22
    }

    private let panelWidth: CGFloat = 304
    private var panel: WorkspaceDropdownPanel?
    private weak var anchorView: NSView?
    private var lastDismissUptime: TimeInterval = 0
    private var hoverOpenedUptime: TimeInterval = 0
    private var isContextMenuOpen = false
    private var isAnchorHovered = false
    private var isPointerInsidePanel = false
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    nonisolated(unsafe) private var localEventMonitor: Any?

    deinit {
        openTask?.cancel()
        closeTask?.cancel()
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            HoverMenuPresentationRegistry.shared.didDismiss(id: id)
        }
    }

    // 1. 顶部一体化搜索栏
    let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 12, weight: .medium, accessibilityLabel: "搜索工作区")
    let searchField = NSTextField(frame: .zero)
    private let searchClearBtn = IconToolButton(symbol: "xmark.circle.fill", tooltip: "清除搜索")
    private let searchDivider = HairlineView(frame: .zero)

    // 2. 当前工作区状态与保存/恢复卡片
    private let activeCard = BackgroundView(frame: .zero)
    private let activeIconBg = BackgroundView(frame: .zero)
    private let activeIconView = GotooCenteredSymbolView(symbol: SavedWorkspace.defaultIconName, pointSize: 13, weight: .medium)
    private let activeTitleLabel = NSTextField(labelWithString: "")
    private let activeSubtitleLabel = NSTextField(labelWithString: "")
    private let statusBadgeBg = BackgroundView(frame: .zero)
    private let statusBadgeLabel = NSTextField(labelWithString: "")
    private let savePrimaryBtn = GotooPillButton(title: "保存工作区", symbol: "square.and.arrow.down", style: .accent)
    private let restoreBtn = GotooPillButton(title: "恢复变动", symbol: "arrow.uturn.backward", style: .neutral)

    // 3. 内联保存 / 编辑表单（支持选图标 + 命名）
    private let formCard = BackgroundView(frame: .zero)
    private let formHeaderLabel = NSTextField(labelWithString: "保存当前工作区")
    private let formHintLabel = NSTextField(labelWithString: "")
    private var iconChoiceButtons: [WorkspaceIconChoiceButton] = []
    let nameFieldBg = BackgroundView(frame: .zero)
    let nameField = NSTextField(frame: .zero)
    private let formConfirmBtn = GotooPillButton(title: "保存", style: .accent)
    private let formCancelBtn = GotooPillButton(title: "取消", style: .ghost)

    // 4. 已保存工作区列表
    private let listSectionLabel = NSTextField(labelWithString: "已保存")
    private let listCountLabel = NSTextField(labelWithString: "0")
    private let listScrollView = NSScrollView(frame: .zero)
    private let listDocumentView = FlippedWorkspaceListDocView(frame: .zero)
    private var rowViews: [WorkspaceRowView] = []
    private let emptyLabel = NSTextField(labelWithString: "")

    // 5. 条件底部操作栏 + 键盘快捷键提示条
    private let footerDivider = HairlineView(frame: .zero)
    private let saveAsNewBtn = GotooPillButton(title: "另存为新工作区", symbol: "plus", style: .ghost, tooltip: "另存为新工作区 (⇧⌘S)")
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
        let root = WorkspacePopupSurfaceView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 220))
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

        searchField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        searchField.isEditable = true
        searchField.isSelectable = true
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.lineBreakMode = .byTruncatingTail
        searchField.font = DesignTokens.fontBody(12.5)
        searchField.placeholderString = "搜索工作区…"
        searchField.delegate = self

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
        activeCard.cornerRadius = 8.5
        activeCard.borderWidth = DesignTokens.strokeHairline
        activeIconBg.cornerRadius = 6.5
        activeTitleLabel.font = DesignTokens.fontTitle(12.5)
        activeTitleLabel.lineBreakMode = .byTruncatingTail
        activeTitleLabel.maximumNumberOfLines = 1
        activeSubtitleLabel.font = DesignTokens.fontSmall(10.5)
        activeSubtitleLabel.lineBreakMode = .byTruncatingTail
        activeSubtitleLabel.maximumNumberOfLines = 1

        statusBadgeBg.cornerRadius = 9
        statusBadgeLabel.font = DesignTokens.fontMicro(10)
        statusBadgeLabel.alignment = .center
        statusBadgeBg.addSubview(statusBadgeLabel)

        savePrimaryBtn.font = DesignTokens.fontMedium(11)
        savePrimaryBtn.symbolPointSize = 10.5
        savePrimaryBtn.cornerRadius = 6.5
        savePrimaryBtn.horizontalPadding = 8
        savePrimaryBtn.verticalPadding = 3
        savePrimaryBtn.target = self
        savePrimaryBtn.action = #selector(savePrimaryClicked)

        restoreBtn.font = DesignTokens.fontMedium(11)
        restoreBtn.symbolPointSize = 10.5
        restoreBtn.cornerRadius = 6.5
        restoreBtn.horizontalPadding = 8
        restoreBtn.verticalPadding = 3
        restoreBtn.target = self
        restoreBtn.action = #selector(restoreClicked)

        activeIconBg.addSubview(activeIconView)
        for v: NSView in [activeIconBg, activeTitleLabel, activeSubtitleLabel, statusBadgeBg, savePrimaryBtn, restoreBtn] {
            activeCard.addSubview(v)
        }

        // 3. 内联保存 / 编辑表单
        formCard.cornerRadius = 8.5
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

        nameFieldBg.cornerRadius = 6.5
        nameFieldBg.borderWidth = DesignTokens.strokeHairline
        nameField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.cell?.usesSingleLineMode = true
        nameField.cell?.lineBreakMode = .byTruncatingTail
        nameField.font = DesignTokens.fontSmall(12)
        nameField.placeholderString = "输入工作区名称…"
        nameField.delegate = self
        nameFieldBg.addSubview(nameField)

        formConfirmBtn.font = DesignTokens.fontMedium(11)
        formConfirmBtn.cornerRadius = 6.5
        formConfirmBtn.horizontalPadding = 8
        formConfirmBtn.verticalPadding = 3
        formConfirmBtn.target = self
        formConfirmBtn.action = #selector(confirmFormClicked)

        formCancelBtn.font = DesignTokens.fontMedium(11)
        formCancelBtn.cornerRadius = 6.5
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
        saveAsNewBtn.cornerRadius = 6.5
        saveAsNewBtn.horizontalPadding = 8
        saveAsNewBtn.verticalPadding = 3
        saveAsNewBtn.toolTip = "另存为新工作区 (⇧⌘S)"
        saveAsNewBtn.target = self
        saveAsNewBtn.action = #selector(openCreateFormClicked)

        saveAsNewShortcutLabel.font = DesignTokens.fontMonoDigits(10.5)
        saveAsNewShortcutLabel.alignment = .right
        saveAsNewShortcutLabel.isHidden = true

        keyboardHintsLabel.font = DesignTokens.fontSmall(10.5)
        keyboardHintsLabel.lineBreakMode = .byTruncatingTail
        keyboardHintsLabel.maximumNumberOfLines = 1
        keyboardHintsLabel.stringValue = "↑↓ 选择  ·  ↵ 切换  ·  ⌘S 保存  ·  Esc 关闭"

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

    private func ensurePanel() -> WorkspaceDropdownPanel {
        if let panel { return panel }
        let p = WorkspaceDropdownPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self
        p.contentView = view
        p.onCancelOperation = { [weak self] in
            self?.handleEscapeKey()
        }
        p.onFallbackFocusRestore = { [weak self] hostWindow in
            self?.onFallbackFocusRestore?(hostWindow) ?? false
        }
        p.onArrowMove = { [weak self] delta in
            guard let self, !self.isFormVisible else { return false }
            self.moveHighlight(delta: delta)
            return true
        }
        p.onConfirmSelection = { [weak self] in
            guard let self, !self.isFormVisible else { return false }
            return self.activateHighlightedWorkspace()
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
            return false
        }
        panel = p
        return p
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
            let delayNs = UInt64(max(0.01, openDelay) * 1_000_000_000)
            openTask = Task { @MainActor [weak self, weak anchor] in
                try? await Task.sleep(nanoseconds: delayNs)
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
            closePopover(restoreFocus: isPinned)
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
        if let panel {
            if !wasPinned {
                panel.captureHostFocus(from: anchorView?.window)
            }
            panel.hidesOnDeactivate = true
            panel.makeKeyAndOrderFront(nil)
            if !isFormVisible {
                panel.makeFirstResponder(searchField)
            }
        }
    }

    public func present(from positioningView: NSView) {
        present(from: positioningView, stealFocus: true)
    }

    public func present(from positioningView: NSView, stealFocus: Bool) {
        if isShown {
            closePopover()
            return
        }
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil

        GotooTooltipController.shared.hide(for: positioningView)
        HoverMenuPresentationRegistry.shared.willPresent(id: ObjectIdentifier(self)) { [weak self] in
            self?.closePopover()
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
        positionPanel(p, relativeTo: positioningView, size: preferredContentSize)

        if stealFocus {
            p.captureHostFocus(from: positioningView.window)
            isPinned = true
            isHoverPreview = false
            p.makeKeyAndOrderFront(nil)
            p.makeFirstResponder(searchField)
        } else {
            p.clearSavedHostFocus()
            isPinned = false
            isHoverPreview = true
            hoverOpenedUptime = ProcessInfo.processInfo.systemUptime
            p.orderFront(nil)
        }
        installLocalEventMonitorIfNeeded()
        onPopoverOpened?()
    }

    public func closePopover(restoreFocus: Bool = false) {
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil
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
        removeLocalEventMonitor()
        HoverMenuPresentationRegistry.shared.didDismiss(id: ObjectIdentifier(self))
        guard let panel, panel.isVisible else {
            panel?.clearSavedHostFocus()
            return
        }
        lastDismissUptime = ProcessInfo.processInfo.systemUptime
        if restoreFocus && wasPinned {
            panel.dismissRestoringFocus()
        } else {
            panel.clearSavedHostFocus()
            panel.orderOut(nil)
        }
        onPopoverClosed?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard !isContextMenuOpen, isPinned else { return }
        closePopover(restoreFocus: false)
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
              hostWin.alphaValue > 0.05 else {
            return false
        }
        let topWinNum = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return topWinNum == hostWin.windowNumber || topWinNum == panel?.windowNumber
    }

    private func scheduleHoverCloseIfNeeded() {
        guard isShown, isHoverPreview, !isPinned, !isContextMenuOpen else { return }
        closeTask?.cancel()
        let delayNs = UInt64(max(0.02, closeDelay) * 1_000_000_000)
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            self.evaluateHoverCloseAfterGraceDelay()
        }
    }

    private func evaluateHoverCloseAfterGraceDelay() {
        guard isShown, isHoverPreview, !isPinned, !isContextMenuOpen else { return }
        if isAnchorHovered || isPointerInsidePanel { return }

        if let panel, let anchor = anchorView, let hostWin = anchor.window {
            let anchorScreen = hostWin.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let panelFrame = panel.frame
            let mousePt = NSEvent.mouseLocation
            if panelFrame.insetBy(dx: -2, dy: -2).contains(mousePt)
                || anchorScreen.insetBy(dx: -2, dy: -2).contains(mousePt) {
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
        closePopover()
    }

    private func installLocalEventMonitorIfNeeded() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isShown else { return event }
            switch event.type {
            case .leftMouseDown, .rightMouseDown:
                if event.window === self.panel {
                    self.pinAndFocusIfNeeded()
                    return event
                }
                if let anchor = self.anchorView,
                   event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                if !self.isContextMenuOpen {
                    self.closePopover()
                }
                return event
            case .keyDown:
                if event.keyCode == 53, !self.isPinned {
                    self.closePopover()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func positionPanel(_ panel: NSPanel, relativeTo anchor: NSView, size: NSSize) {
        guard let hostWin = anchor.window else {
            panel.setContentSize(size)
            panel.center()
            return
        }
        let anchorInWin = anchor.convert(anchor.bounds, to: nil)
        let anchorOnScreen = hostWin.convertToScreen(anchorInWin)
        var x = anchorOnScreen.minX
        var y = anchorOnScreen.minY - 4 - size.height

        if let visible = (hostWin.screen ?? NSScreen.main)?.visibleFrame {
            x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
            if y < visible.minY + 8 {
                y = min(visible.maxY - size.height - 8, anchorOnScreen.maxY + 4)
            }
        }
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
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
        panel?.appearance = theme.appearance
        (view as? WorkspacePopupSurfaceView)?.needsDisplay = true

        searchIcon.tintColor = theme.inkTertiary
        searchField.textColor = theme.inkPrimary
        searchField.placeholderAttributedString = NSAttributedString(
            string: "搜索工作区…",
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
            string: "输入工作区名称…",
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

    public func reloadData() {
        if !isViewLoaded { _ = view }
        let state = AppState.shared
        let summary = onChangeSummaryRequested?() ?? WorkspaceChangeSummary()
        let activeWS = state.activeWorkspace

        if let activeWS {
            activeIconView.symbolName = activeWS.iconName
            activeTitleLabel.stringValue = activeWS.name
            activeSubtitleLabel.stringValue = activeWS.layoutSummaryText
            if summary.hasChanges {
                savePrimaryBtn.title = "保存变动"
                savePrimaryBtn.symbolName = "checkmark.circle"
                savePrimaryBtn.style = .accent
                savePrimaryBtn.toolTip = "覆盖保存「\(activeWS.name)」 (⌘S)"
            } else {
                savePrimaryBtn.title = "另存为…"
                savePrimaryBtn.symbolName = "plus"
                savePrimaryBtn.style = .neutral
                savePrimaryBtn.toolTip = "另存为新工作区 (⌘S)"
            }
            restoreBtn.isEnabled = summary.hasChanges
            restoreBtn.toolTip = summary.hasChanges
                ? "恢复「\(activeWS.name)」布局"
                : "与已保存布局一致"
            statusBadgeLabel.stringValue = summary.shortDescription
            showFooterRow = summary.hasChanges
        } else {
            activeIconView.symbolName = SavedWorkspace.defaultIconName
            activeTitleLabel.stringValue = "未命名工作区"
            activeSubtitleLabel.stringValue = onLayoutSummaryRequested?() ?? "\(max(1, state.tabs.count)) 标签"
            savePrimaryBtn.title = "保存工作区"
            savePrimaryBtn.symbolName = "square.and.arrow.down"
            savePrimaryBtn.style = .accent
            savePrimaryBtn.toolTip = "保存当前布局 (⌘S)"
            restoreBtn.isEnabled = summary.hasChanges
            restoreBtn.toolTip = summary.hasChanges
                ? "恢复初始布局"
                : "暂无变动"
            statusBadgeLabel.stringValue = summary.hasChanges ? summary.shortDescription : "未保存"
            showFooterRow = false
        }

        updateActiveCardAppearance(hasChanges: summary.hasChanges, hasNamedWorkspace: activeWS != nil)
        applySearchQuery(currentSearchQuery, updateSize: false)
        layoutContent(resizePanel: true)
    }

    public func applySearchQuery(_ query: String) {
        applySearchQuery(query, updateSize: true)
    }

    private func applySearchQuery(_ query: String, updateSize: Bool) {
        if !isViewLoaded { _ = view }
        currentSearchQuery = query
        searchClearBtn.isHidden = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let state = AppState.shared
        filteredWorkspaces = state.searchWorkspaces(query: query)
        visibleWorkspaceIDs = filteredWorkspaces.map(\.id)
        if filteredWorkspaces.isEmpty {
            highlightedIndex = nil
        } else if let idx = highlightedIndex, idx >= filteredWorkspaces.count {
            highlightedIndex = filteredWorkspaces.count - 1
        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            highlightedIndex = 0
        }

        rebuildListRows()
        listCountLabel.stringValue = "\(state.settings.workspaces.count)"
        if updateSize {
            layoutContent(resizePanel: true)
        }
    }

    private func updateActiveCardAppearance(hasChanges: Bool? = nil, hasNamedWorkspace: Bool? = nil) {
        let theme = AppState.shared.resolvedTheme
        let summary = hasChanges ?? (onChangeSummaryRequested?().hasChanges ?? false)
        let named = hasNamedWorkspace ?? (AppState.shared.activeWorkspace != nil)
        activeIconBg.backgroundColor = named ? theme.accentSoft : theme.controlBg
        activeIconView.tintColor = named ? theme.accent : theme.inkSecondary
        if summary {
            statusBadgeBg.backgroundColor = theme.accentSoft
            statusBadgeLabel.textColor = theme.accent
        } else {
            statusBadgeBg.backgroundColor = theme.controlBg
            statusBadgeLabel.textColor = theme.inkTertiary
        }
    }

    private func rebuildListRows() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()

        let activeID = AppState.shared.activeWorkspaceID
        let trimmed = currentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if filteredWorkspaces.isEmpty {
            emptyLabel.isHidden = false
            emptyLabel.stringValue = trimmed.isEmpty
                ? "暂无工作区"
                : "未找到「\(trimmed)」"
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
                self?.onDeleteWorkspace?(ws.id)
                self?.reloadData()
            }
            row.onMenuTracking = { [weak self] tracking in
                self?.isContextMenuOpen = tracking
            }
            listDocumentView.addSubview(row)
            rowViews.append(row)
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
        formHeaderLabel.stringValue = "保存当前工作区"
        formHintLabel.stringValue = "将记住 \(onLayoutSummaryRequested?() ?? "当前窗口布局")"
        formConfirmBtn.title = "保存"
        selectedIconName = AppState.shared.activeWorkspace?.iconName ?? SavedWorkspace.defaultIconName
        nameField.stringValue = AppState.shared.activeWorkspace?.name ?? suggestedWorkspaceName()
        syncIconSelection()
        updateFooterHintsText()
        layoutContent(resizePanel: true)
        view.window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    private func openEditForm(for ws: SavedWorkspace) {
        pinAndFocusIfNeeded()
        editingWorkspaceID = ws.id
        isFormVisible = true
        formCard.isHidden = false
        formHeaderLabel.stringValue = "编辑工作区"
        formHintLabel.stringValue = ws.layoutSummaryText
        formConfirmBtn.title = "更新"
        selectedIconName = ws.iconName
        nameField.stringValue = ws.name
        syncIconSelection()
        updateFooterHintsText()
        layoutContent(resizePanel: true)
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
        restoreFocusToSearchField()
    }

    private func restoreFocusToSearchField() {
        guard let panel, panel.isVisible, isPinned else { return }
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
        closePopover(restoreFocus: true)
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

    private func updateFooterHintsText() {
        keyboardHintsLabel.stringValue = isFormVisible
            ? "↵ 保存工作区  ·  Esc 取消编辑"
            : (showFooterRow
                ? "↑↓ 选择  ·  ↵ 切换  ·  ⌘S 更新  ·  ⇧⌘S 另存"
                : "↑↓ 选择  ·  ↵ 切换  ·  ⌘S 保存  ·  Esc 关闭")
    }

    private func suggestedWorkspaceName() -> String {
        let activeName = AppState.shared.activePane?.currentURL.lastPathComponent ?? ""
        let existing = Set(AppState.shared.settings.workspaces.map(\.name))
        if !activeName.isEmpty && activeName != "/" && !existing.contains(activeName) {
            return activeName
        }
        var n = AppState.shared.settings.workspaces.count + 1
        while existing.contains("工作区 \(n)") {
            n += 1
        }
        return "工作区 \(n)"
    }

    private func submitForm() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            NSSound.beep()
            return
        }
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
    }

    private func activateAndClose(id: UUID) {
        onActivateWorkspace?(id)
        closePopover()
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

    private func layoutContent(resizePanel: Bool) {
        guard isViewLoaded else { return }
        let w = panelWidth
        let pad: CGFloat = 12
        let innerW = w - pad * 2

        let searchH: CGFloat = 38
        let activeCardH: CGFloat = 76
        let formCardH: CGFloat = isFormVisible ? 112 : 0
        let listHeaderH: CGFloat = 18
        let rowH: CGFloat = 42
        let rowGap: CGFloat = 2
        let contentListH: CGFloat = filteredWorkspaces.isEmpty
            ? 38
            : CGFloat(filteredWorkspaces.count) * rowH + CGFloat(max(0, filteredWorkspaces.count - 1)) * rowGap
        let scrollH: CGFloat = min(210, max(38, contentListH))
        let footerH: CGFloat = showFooterRow ? 62 : 28
        let footerBlockH: CGFloat = 8 + footerH

        let totalH = searchH
            + 12 + activeCardH
            + (isFormVisible ? (10 + formCardH) : 0)
            + 12 + listHeaderH
            + 4 + scrollH
            + footerBlockH

        let newSize = NSSize(width: w, height: totalH)
        preferredContentSize = newSize

        if resizePanel {
            if let p = panel, p.isVisible {
                if let anchor = anchorView, let hostWin = anchor.window {
                    let anchorOnScreen = hostWin.convertToScreen(anchor.convert(anchor.bounds, to: nil))
                    var frame = p.frame
                    frame.size = newSize
                    frame.origin.y = anchorOnScreen.minY - 4 - newSize.height
                    if let visible = (hostWin.screen ?? NSScreen.main)?.visibleFrame {
                        frame.origin.x = max(visible.minX + 8, min(frame.origin.x, visible.maxX - newSize.width - 8))
                        if frame.origin.y < visible.minY + 8 {
                            frame.origin.y = min(visible.maxY - newSize.height - 8, anchorOnScreen.maxY + 4)
                        }
                    }
                    p.setFrame(frame, display: true)
                } else {
                    p.setContentSize(newSize)
                }
            } else {
                view.frame = NSRect(origin: .zero, size: newSize)
            }
        }

        let boundsH = view.bounds.height > 0 ? view.bounds.height : totalH
        var y = boundsH

        // 1. 顶部一体化搜索栏
        y -= searchH
        let searchBoxH: CGFloat = 28
        let searchBoxY = y + floor((searchH - searchBoxH) / 2)
        searchContainer.frame = NSRect(x: pad, y: searchBoxY, width: innerW, height: searchBoxH)
        let scW = searchContainer.frame.width
        searchIcon.frame = NSRect(x: 8, y: 0, width: 14, height: searchBoxH)
        searchClearBtn.frame = NSRect(x: scW - 24, y: floor((searchBoxH - 20) / 2), width: 20, height: 20)
        let fieldMaxX = searchClearBtn.isHidden ? (scW - 8) : (scW - 28)
        searchField.frame = NSRect(x: 28, y: 0, width: max(40, fieldMaxX - 28), height: searchBoxH)
        searchDivider.frame = NSRect(x: 0, y: y, width: w, height: DesignTokens.strokeHairline)

        // 2. 当前工作区卡片
        y -= 12 + activeCardH
        activeCard.frame = NSRect(x: pad, y: y, width: innerW, height: activeCardH)
        activeIconBg.frame = NSRect(x: 10, y: activeCardH - 36, width: 26, height: 26)
        activeIconView.frame = activeIconBg.bounds

        let badgeW = min(118, max(48, ceil(statusBadgeLabel.intrinsicContentSize.width) + 14))
        statusBadgeBg.frame = NSRect(x: innerW - 10 - badgeW, y: activeCardH - 32, width: badgeW, height: 18)
        statusBadgeLabel.frame = NSRect(x: 6, y: 1.5, width: badgeW - 12, height: 15)

        let titleX: CGFloat = 44
        let titleMaxW = max(60, statusBadgeBg.frame.minX - titleX - 8)
        activeTitleLabel.frame = NSRect(x: titleX, y: activeCardH - 25, width: titleMaxW, height: 16)
        activeSubtitleLabel.frame = NSRect(x: titleX, y: activeCardH - 40, width: innerW - titleX - 10, height: 14)

        let btnW = floor((innerW - 20 - 8) / 2)
        savePrimaryBtn.frame = NSRect(x: 10, y: 8, width: btnW, height: 26)
        restoreBtn.frame = NSRect(x: 10 + btnW + 8, y: 8, width: btnW, height: 26)

        // 3. 内联保存/编辑表单
        if isFormVisible {
            y -= 10 + formCardH
            formCard.frame = NSRect(x: pad, y: y, width: innerW, height: formCardH)
            formHeaderLabel.frame = NSRect(x: 10, y: formCardH - 23, width: innerW - 20, height: 15)
            formHintLabel.frame = NSRect(x: 10, y: formCardH - 38, width: innerW - 20, height: 13)

            let iconSize: CGFloat = 24
            let iconGap: CGFloat = 2
            let totalIconsW = CGFloat(iconChoiceButtons.count) * iconSize + CGFloat(max(0, iconChoiceButtons.count - 1)) * iconGap
            var ix = floor((innerW - totalIconsW) / 2)
            let iy = formCardH - 68
            for btn in iconChoiceButtons {
                btn.frame = NSRect(x: ix, y: iy, width: iconSize, height: iconSize)
                ix += iconSize + iconGap
            }

            let confirmW: CGFloat = 50
            let cancelW: CGFloat = 46
            let fieldW = max(90, innerW - 20 - confirmW - cancelW - 10)
            nameFieldBg.frame = NSRect(x: 10, y: 9, width: fieldW, height: 26)
            nameField.frame = NSRect(x: 8, y: 0, width: max(40, fieldW - 16), height: 26)
            formConfirmBtn.frame = NSRect(x: nameFieldBg.frame.maxX + 6, y: 10, width: confirmW, height: 24)
            formCancelBtn.frame = NSRect(x: formConfirmBtn.frame.maxX + 4, y: 10, width: cancelW, height: 24)
        }

        // 4. 已保存工作区列表
        y -= 12 + listHeaderH
        listSectionLabel.frame = NSRect(x: pad + 2, y: y + 1, width: innerW - 56, height: 16)
        listCountLabel.frame = NSRect(x: w - pad - 50, y: y + 1, width: 48, height: 16)

        y -= 4 + scrollH
        listScrollView.frame = NSRect(x: pad, y: y, width: innerW, height: scrollH)
        let docH = max(scrollH, contentListH)
        listDocumentView.frame = NSRect(x: 0, y: 0, width: innerW, height: docH)

        var ry: CGFloat = 0
        for row in rowViews {
            row.frame = NSRect(x: 0, y: ry, width: innerW, height: rowH)
            ry += rowH + rowGap
        }
        emptyLabel.frame = NSRect(x: pad + 8, y: y + floor((scrollH - 16) / 2), width: innerW - 16, height: 16)

        // 5. 底部快捷键提示条 + 条件「另存为新工作区」操作行
        footerDivider.isHidden = false
        keyboardHintsLabel.isHidden = false
        updateFooterHintsText()
        saveAsNewBtn.isHidden = !showFooterRow
        saveAsNewShortcutLabel.isHidden = !showFooterRow
        footerDivider.frame = NSRect(x: 0, y: footerH, width: w, height: DesignTokens.strokeHairline)
        if showFooterRow {
            let scW: CGFloat = 46
            saveAsNewShortcutLabel.frame = NSRect(x: w - pad - scW, y: 36, width: scW, height: 14)
            let newBtnW = max(140, ceil(saveAsNewBtn.intrinsicContentSize.width))
            saveAsNewBtn.frame = NSRect(x: pad, y: 31, width: min(innerW - scW - 6, newBtnW), height: 24)
            keyboardHintsLabel.frame = NSRect(x: pad + 2, y: 7, width: innerW - 4, height: 14)
        } else {
            keyboardHintsLabel.frame = NSRect(x: pad + 2, y: 7, width: innerW - 4, height: 14)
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
            isSearchFocused = false
            updateFieldFocusAppearances()
        } else if field === nameField {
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
    }

    // MARK: - 按钮动作

    @objc private func savePrimaryClicked() {
        if let activeWS = AppState.shared.activeWorkspace {
            let summary = onChangeSummaryRequested?() ?? WorkspaceChangeSummary()
            if summary.hasChanges {
                onUpdateActiveWorkspace?()
                reloadData()
            } else {
                openCreateForm()
                _ = activeWS
            }
        } else {
            openCreateForm()
        }
    }

    @objc private func restoreClicked() {
        onRestoreChanges?()
        reloadData()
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
private final class WorkspaceDropdownPanel: AccessibleFloatingPanel {
    var onCommandShortcut: ((String, NSEvent.ModifierFlags) -> Bool)?
    var onArrowMove: ((Int) -> Bool)?
    var onConfirmSelection: (() -> Bool)?

    override func moveDown(_ sender: Any?) {
        if onArrowMove?(1) != true {
            super.moveDown(sender)
        }
    }

    override func moveUp(_ sender: Any?) {
        if onArrowMove?(-1) != true {
            super.moveUp(sender)
        }
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.isEmpty {
            if event.keyCode == 125, onArrowMove?(1) == true {
                return
            }
            if event.keyCode == 126, onArrowMove?(-1) == true {
                return
            }
            if (event.keyCode == 36 || event.keyCode == 76), onConfirmSelection?() == true {
                return
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if !chars.isEmpty && flags.contains(.command) {
            if onCommandShortcut?(chars, flags) == true {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class WorkspacePopupSurfaceView: NSView {
    var onDidLayout: (() -> Void)?
    var onPointerHoverChanged: ((Bool) -> Void)?
    private var isPointerInside = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusCard
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        onPointerHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        onPointerHoverChanged?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            onPointerHoverChanged?(false)
        }
    }

    override func layout() {
        super.layout()
        onDidLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusCard

        let outerRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: radius, yRadius: radius)
        theme.surfaceRaised.setFill()
        outerPath.fill()

        outerPath.lineWidth = DesignTokens.strokeHairline
        theme.sheetOuterStroke.setStroke()
        outerPath.stroke()

        if theme.isDark {
            let innerRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            innerPath.lineWidth = 1.0
            theme.sheetInnerStroke.setStroke()
            innerPath.stroke()
        }
    }
}

@MainActor
private final class FlippedWorkspaceListDocView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class WorkspaceIconChoiceButton: NSView {
    let symbolName: String
    var onSelect: ((String) -> Void)?
    var isSelected: Bool = false {
        didSet { needsDisplay = true }
    }

    private var hovered = false

    init(symbol: String) {
        self.symbolName = symbol
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)
        if isSelected {
            theme.accentSoft.setFill()
            path.fill()
            theme.accent.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1
            path.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            path.fill()
        }
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: 12,
            weight: .medium,
            tint: isSelected ? theme.accent : theme.inkSecondary,
            in: bounds,
            accessibilityDescription: symbolName,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )
    }
}

@MainActor
private final class WorkspaceRowView: NSView {
    var onSelect: (() -> Void)?
    var onUpdateHere: (() -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    var onMenuTracking: ((Bool) -> Void)?

    private var workspace: SavedWorkspace?
    private var isActiveWorkspace = false
    private var isKeyboardHighlighted = false
    private var isHovered = false

    private let iconBg = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(symbol: SavedWorkspace.defaultIconName, pointSize: 13, weight: .medium)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let activeBadge = GotooCenteredSymbolView(symbol: "checkmark.circle.fill", pointSize: 12, weight: .medium, accessibilityLabel: "当前工作区")
    private let returnHintLabel = NSTextField(labelWithString: "↵")
    private let editBtn = IconToolButton(symbol: "pencil", tooltip: "编辑")
    private let deleteBtn = IconToolButton(symbol: "trash", tooltip: "删除")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        iconBg.cornerRadius = 6.5
        titleLabel.font = DesignTokens.fontMedium(12.5)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        editBtn.symbolPointSize = 11
        editBtn.isHidden = true
        editBtn.onClick = { [weak self] in self?.onEdit?() }

        deleteBtn.symbolPointSize = 11
        deleteBtn.isHidden = true
        deleteBtn.onClick = { [weak self] in self?.onDelete?() }

        let hintCell = OpticallyCenteredTextFieldCell(textCell: "↵")
        hintCell.alignment = .center
        returnHintLabel.cell = hintCell
        returnHintLabel.font = DesignTokens.fontMonoDigits(11, weight: .medium)
        returnHintLabel.alignment = .center
        returnHintLabel.isHidden = true

        iconBg.addSubview(iconView)
        for v: NSView in [iconBg, titleLabel, subtitleLabel, activeBadge, returnHintLabel, editBtn, deleteBtn] {
            addSubview(v)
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
        applyTheme()
        needsLayout = true
        needsDisplay = true
    }

    func setKeyboardHighlighted(_ highlighted: Bool) {
        guard isKeyboardHighlighted != highlighted else { return }
        isKeyboardHighlighted = highlighted
        needsLayout = true
        needsDisplay = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconBg.backgroundColor = isActiveWorkspace ? theme.accentSoft : theme.controlBg
        iconView.tintColor = isActiveWorkspace ? theme.accent : theme.inkSecondary
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkTertiary
        activeBadge.tintColor = theme.accent
        returnHintLabel.textColor = theme.inkSecondary
        editBtn.needsDisplay = true
        deleteBtn.needsDisplay = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        iconBg.frame = NSRect(x: 8, y: floor((h - 26) / 2), width: 26, height: 26)
        iconView.frame = iconBg.bounds

        var rightX = w - 6
        if isHovered {
            deleteBtn.isHidden = false
            editBtn.isHidden = false
            rightX -= 22
            deleteBtn.frame = NSRect(x: rightX, y: floor((h - 22) / 2), width: 22, height: 22)
            rightX -= 22
            editBtn.frame = NSRect(x: rightX, y: floor((h - 22) / 2), width: 22, height: 22)
            rightX -= 4
        } else {
            deleteBtn.isHidden = true
            editBtn.isHidden = true
        }

        if isActiveWorkspace {
            rightX -= 18
            activeBadge.frame = NSRect(x: rightX, y: 0, width: 14, height: h)
            rightX -= 4
        }

        if isKeyboardHighlighted && !isHovered {
            returnHintLabel.isHidden = false
            rightX -= 18
            returnHintLabel.frame = NSRect(x: rightX, y: 0, width: 16, height: h)
            rightX -= 4
        } else {
            returnHintLabel.isHidden = true
        }

        let textX: CGFloat = 42
        let textW = max(40, rightX - textX)
        titleLabel.frame = NSRect(x: textX, y: h - 19, width: textW, height: 15)
        subtitleLabel.frame = NSRect(x: textX, y: 5, width: textW, height: 13)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsLayout = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsLayout = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        if !editBtn.isHidden && editBtn.frame.contains(pt) { return }
        if !deleteBtn.isHidden && deleteBtn.frame.contains(pt) { return }
        onSelect?()
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let switchItem = NSMenuItem(title: "切换至此工作区", action: #selector(menuSwitch), keyEquivalent: "")
        switchItem.target = self
        menu.addItem(switchItem)

        let updateItem = NSMenuItem(title: "用当前窗口布局更新", action: #selector(menuUpdateHere), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let editItem = NSMenuItem(title: "重命名与更换图标…", action: #selector(menuEdit), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)

        menu.addItem(.separator())
        let deleteItem = NSMenuItem(title: "删除工作区", action: #selector(menuDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        onMenuTracking?(true)
        defer { onMenuTracking?(false) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func menuSwitch() { onSelect?() }
    @objc private func menuUpdateHere() { onUpdateHere?() }
    @objc private func menuEdit() { onEdit?() }
    @objc private func menuDelete() { onDelete?() }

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
    }
}
