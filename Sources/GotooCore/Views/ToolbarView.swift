import AppKit

public enum ToolbarHoverTrigger: Equatable, Hashable, Sendable {
    case viewModeCompact
    case sort
    case layout
    case appearance
    case overflow
    case plugin
    case terminal
}

/// 顶部统一标题工具栏（40pt 高，对齐 macOS unifiedCompact 交通灯轴线；侧栏隐藏时左侧动态避让交通灯）。
/// 集合三档响应式分组控件、全圆角搜索框与低 alpha 胶囊视觉。
@MainActor
public final class ToolbarView: NSView, NSTextFieldDelegate {

    public static let pureMenuOpenDelay: TimeInterval = 0.09
    public static let dualModeOpenDelay: TimeInterval = 0.18

    public weak var stateOverride: AppState?
    private var windowState: AppState { stateOverride ?? AppState.activeWindowState }

    public let hoverCoordinator = HoverMenuCoordinator<ToolbarHoverTrigger>(preferAbove: false)

    public var hoverMenusEnabled: Bool = AppState.shared.settings.hoverBarMenusEnabled {
        didSet {
            syncHoverMenuMode()
        }
    }

    public var onBack: (() -> Void)?
    public var onForward: (() -> Void)?
    public var onUp: (() -> Void)?
    public var onViewModeChanged: ((ViewMode) -> Void)?
    public var onSortChanged: ((SortKey) -> Void)?
    public var onSortDirectionChanged: ((Bool) -> Void)?
    public var onGroupByChanged: ((GroupByKey) -> Void)?
    public var onFolderPlacementChanged: ((FolderPlacement) -> Void)?
    public var onToggleRememberFolderSort: (() -> Void)?
    public var onSaveCurrentSortAsDefault: (() -> Void)?
    public var onResetFolderSortToDefault: (() -> Void)?
    public var onLayoutSelected: ((PaneLayout) -> Void)?
    public var onStepSidebarWidth: ((CGFloat) -> Void)?
    public var onSetSidebarRatio: ((CGFloat) -> Void)?
    public var onEqualizeMainSplit: (() -> Void)?
    public var onStepInspectorWidth: ((CGFloat) -> Void)?
    public var onSetInspectorRatio: ((CGFloat) -> Void)?
    public var onEqualizeContentSplit: (() -> Void)?
    public var onToggleSyncBrowsing: (() -> Void)?
    public var onToggleStash: (() -> Void)?
    public var onTogglePreview: (() -> Void)?
    public var onToggleRightPlugin: (() -> Void)?
    public var onSelectRightPlugin: ((String) -> Void)?
    public var onOpenPluginPreferences: (() -> Void)?
    public var onReloadPlugins: (() -> Void)?
    public var onOpenTerminal: (() -> Void)?
    public var onOpenEmbeddedTerminal: (() -> Void)?
    public var onOpenExternalTerminal: ((String?) -> Void)?
    public var onSelectTerminalLaunchMode: ((TerminalLaunchMode) -> Void)?
    public var onSelectExternalTerminalApp: ((String) -> Void)?
    public var onBrowseCustomTerminalApp: (() -> Void)?
    public var onOpenTerminalPreferences: (() -> Void)?
    public var onSSHQuickConnect: (() -> Void)?
    public var onConnectTailscaleNode: ((TailscaleNode) -> Void)?
    public var onOpenTailscaleApp: (() -> Void)?
    public var onRefreshTailscale: (() -> Void)?
    public var onToggleDarkMode: (() -> Void)?
    public var onSelectAppearance: ((AppearanceMode) -> Void)?
    public var onSelectThemePreset: ((ThemePreset) -> Void)?
    public var onSearch: ((String, SearchScope) -> Void)?
    public var onExitSearch: (() -> Void)?
    public var onSearchFocusChanged: ((Bool) -> Void)?

    private let navGroupBg = BackgroundView(frame: .zero)
    private let backBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
    private let forwardBtn = IconToolButton(symbol: "chevron.right", tooltip: "前进 (⌘])")
    private let upBtn = IconToolButton(symbol: "arrow.up", tooltip: "上一级 (⌘↑)")
    private let navSep1 = HairlineView(frame: .zero)
    private let navSep2 = HairlineView(frame: .zero)

    private let viewModeSeg = GotooSegmentedPill(frame: .zero)
    private let viewModeCompactBtn = IconToolButton(symbol: "list.bullet", tooltip: "视图")

    private let sortBtn = IconToolButton(symbol: "arrow.up.arrow.down", tooltip: "排序")
    private let groupSep1 = HairlineView(frame: .zero)
    private let layoutBtn = IconToolButton(symbol: PaneLayout.vertical.symbol, tooltip: "窗格布局 (⌘D)")
    private let syncBtn = IconToolButton(symbol: "arrow.left.arrow.right", tooltip: "同步浏览 (⌥⌘D)")
    private let stashBtn = IconToolButton(symbol: "tray.and.arrow.down", tooltip: "暂存架 (⇧⌘S)")
    private let appearanceBtn = IconToolButton(symbol: "moon", tooltip: "深色模式")
    private let overflowBtn = IconToolButton(symbol: "ellipsis", tooltip: "更多工具")
    private let groupSep2 = HairlineView(frame: .zero)
    private let groupSep3 = HairlineView(frame: .zero)
    private let pluginBtn = IconToolButton(symbol: "puzzlepiece.extension", tooltip: "右栏插件 (⌥⌘P)")
    private let terminalBtn = IconToolButton(symbol: "terminal", tooltip: "内置终端 (⌃`)")
    private let previewBtn = IconToolButton(symbol: "sidebar.right", tooltip: "检查器 (⇧⌘P)")

    private let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 10.5, weight: .medium, accessibilityLabel: "搜索")
    private let searchField = GotooFocusAwareTextField(frame: .zero)
    private let searchClearBtn = IconToolButton(symbol: "xmark.circle.fill", tooltip: "清除")
    private let neuralPulse = NeuralHairlinePulseView(frame: .zero)
    private var currentScope: SearchScope = .currentFolder
    private var currentViewMode: ViewMode = .list
    private var currentLayoutTier: Int = 1
    private var isSidebarVisible: Bool = true
    private var isSyncButtonVisible: Bool = false
    private var currentPreviewVisible: Bool = false
    private var currentRightPanelMode: RightPanelMode = .preview
    private var enabledRightPanelPlugins: [LoadedPlugin] = []
    private var activeRightPanelPluginID: String?
    private var isPluginButtonVisible: Bool { !enabledRightPanelPlugins.isEmpty }
    private var currentStashVisible: Bool = false
    private var currentStashCount: Int = 0
    private var currentSyncBrowsing: Bool = false
    private var lastSortSummary: String = "名称 ↑"
    private var customLeadingInset: CGFloat?
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    public private(set) var isSearchFocused: Bool = false
    private var searchDebounceWorkItem: DispatchWorkItem?
    private var isUpdatingSearchFieldProgrammatically: Bool = false
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        searchField.font = scale.controlFont
        applyTheme()
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        backBtn.cornerRadius = DesignTokens.radiusControl
        forwardBtn.cornerRadius = DesignTokens.radiusControl
        upBtn.cornerRadius = DesignTokens.radiusControl
        backBtn.onClick = { [weak self] in self?.onBack?() }
        forwardBtn.onClick = { [weak self] in self?.onForward?() }
        upBtn.onClick = { [weak self] in self?.onUp?() }

        viewModeSeg.iconItemWidth = 26
        viewModeSeg.configure(
            items: ViewMode.allCases.map {
                GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.liveToolTip())
            })
        viewModeSeg.onSelect = { [weak self] idx in
            guard let mode = ViewMode.allCases[safe: idx] else { return }
            self?.onViewModeChanged?(mode)
        }
        viewModeCompactBtn.isHidden = true
        viewModeCompactBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleTriggerClicked(
                trigger: .viewModeCompact,
                anchor: self.viewModeCompactBtn,
                alignment: .center
            ) { [weak self] in
                self?.makeViewModeMenuController()
            }
        }
        viewModeCompactBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .viewModeCompact,
                anchor: self.viewModeCompactBtn,
                alignment: .center,
                isHovered: hovered,
                customOpenDelay: Self.pureMenuOpenDelay
            ) { [weak self] in
                self?.makeViewModeMenuController()
            }
        }

        navGroupBg.cornerRadius = DesignTokens.radiusPanel
        navGroupBg.borderWidth = DesignTokens.strokeHairline

        sortBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleTriggerClicked(
                trigger: .sort,
                anchor: self.sortBtn,
                alignment: .center
            ) { [weak self] in
                self?.makeSortMenuController()
            }
        }
        sortBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .sort,
                anchor: self.sortBtn,
                alignment: .center,
                isHovered: hovered,
                customOpenDelay: Self.pureMenuOpenDelay
            ) { [weak self] in
                self?.makeSortMenuController()
            }
        }

        layoutBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleTriggerClicked(
                trigger: .layout,
                anchor: self.layoutBtn,
                alignment: .center
            ) { [weak self] in
                self?.makeLayoutMenuController()
            }
        }
        layoutBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .layout,
                anchor: self.layoutBtn,
                alignment: .center,
                isHovered: hovered,
                customOpenDelay: Self.pureMenuOpenDelay
            ) { [weak self] in
                self?.makeLayoutMenuController()
            }
        }

        syncBtn.onClick = { [weak self] in self?.onToggleSyncBrowsing?() }
        syncBtn.isHidden = true
        stashBtn.onClick = { [weak self] in self?.onToggleStash?() }

        pluginBtn.isHidden = true
        pluginBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleDualModePrimaryClick { [weak self] in
                self?.onToggleRightPlugin?()
            }
        }
        pluginBtn.onRightClick = { [weak self] _ in
            guard let self else { return }
            let vc = self.makePluginMenuController()
            self.hoverCoordinator.presentPinned(vc, for: .plugin, anchor: self.pluginBtn, alignment: .trailing)
        }
        pluginBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled, self.isPluginButtonVisible else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .plugin,
                anchor: self.pluginBtn,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.dualModeOpenDelay
            ) { [weak self] in
                self?.makePluginMenuController()
            }
        }

        terminalBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleDualModePrimaryClick { [weak self] in
                self?.onOpenTerminal?()
            }
        }
        terminalBtn.onRightClick = { [weak self] _ in
            guard let self else { return }
            let vc = self.makeTerminalMenuController()
            self.hoverCoordinator.presentPinned(vc, for: .terminal, anchor: self.terminalBtn, alignment: .trailing)
        }
        terminalBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .terminal,
                anchor: self.terminalBtn,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.dualModeOpenDelay
            ) { [weak self] in
                self?.makeTerminalMenuController()
            }
        }

        appearanceBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleDualModePrimaryClick { [weak self] in
                self?.onToggleDarkMode?()
            }
        }
        appearanceBtn.onRightClick = { [weak self] _ in
            guard let self else { return }
            let vc = self.makeAppearanceMenuController()
            self.hoverCoordinator.presentPinned(vc, for: .appearance, anchor: self.appearanceBtn, alignment: .trailing)
        }
        appearanceBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .appearance,
                anchor: self.appearanceBtn,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.dualModeOpenDelay
            ) { [weak self] in
                self?.makeAppearanceMenuController()
            }
        }

        overflowBtn.isHidden = true
        overflowBtn.onClick = { [weak self] in
            guard let self else { return }
            self.hoverCoordinator.handleTriggerClicked(
                trigger: .overflow,
                anchor: self.overflowBtn,
                alignment: .trailing
            ) { [weak self] in
                self?.makeOverflowMenuController()
            }
        }
        overflowBtn.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .overflow,
                anchor: self.overflowBtn,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.pureMenuOpenDelay
            ) { [weak self] in
                self?.makeOverflowMenuController()
            }
        }

        previewBtn.onClick = { [weak self] in self?.onTogglePreview?() }

        for btn in [viewModeCompactBtn, sortBtn, layoutBtn, overflowBtn] {
            btn.onKeyboardOpenMenu = { [weak btn] in
                btn?.onClick?()
            }
        }
        for btn in [viewModeCompactBtn, sortBtn, layoutBtn, appearanceBtn, overflowBtn, pluginBtn, terminalBtn] {
            btn.tracksHoverWhenInactive = true
            hoverCoordinator.registerTriggerView(btn)
        }
        hoverCoordinator.openDelay = Self.pureMenuOpenDelay
        hoverCoordinator.closeDelay = 0.22
        hoverCoordinator.onActiveTriggerChanged = { [weak self] active in
            guard let self else { return }
            self.viewModeCompactBtn.isHoverMenuOpen = (active == .viewModeCompact)
            self.sortBtn.isHoverMenuOpen = (active == .sort)
            self.layoutBtn.isHoverMenuOpen = (active == .layout)
            self.appearanceBtn.isHoverMenuOpen = (active == .appearance)
            self.overflowBtn.isHoverMenuOpen = (active == .overflow)
            self.pluginBtn.isHoverMenuOpen = (active == .plugin)
            self.terminalBtn.isHoverMenuOpen = (active == .terminal)
        }
        syncHoverMenuMode()

        // 全圆角搜索框
        searchContainer.cornerRadius = 13
        searchContainer.borderWidth = 0.5

        searchField.cell?.lineBreakMode = .byTruncatingTail
        searchField.font = DesignTokens.fontSmall(12)
        searchField.placeholderString = "搜索…"
        searchField.toolTip = "支持 ext: kind: -排除"
        searchField.delegate = self
        searchField.onFocusChanged = { [weak self] focused in
            self?.setSearchFocused(focused)
        }
        searchField.setAccessibilityLabel("搜索文件")

        searchClearBtn.isHidden = true
        searchClearBtn.cornerRadius = DesignTokens.minPointerTarget / 2
        searchClearBtn.onClick = { [weak self] in
            self?.exitSearchFromToolbar()
        }

        for v: NSView in [searchIcon, searchField, searchClearBtn] {
            searchContainer.addSubview(v)
        }

        for v: NSView in [
            navGroupBg, backBtn, navSep1, forwardBtn, navSep2, upBtn,
            viewModeSeg, viewModeCompactBtn, sortBtn, groupSep1,
            layoutBtn, syncBtn, stashBtn, appearanceBtn, overflowBtn, groupSep2,
            searchContainer, groupSep3,
            pluginBtn, terminalBtn, previewBtn,
            neuralPulse,
        ] {
            addSubview(v)
        }
        refreshShortcutTooltips()
        applyTheme()
    }

    public func refreshShortcutTooltips() {
        backBtn.toolTip = GotooTooltipController.tooltipText("后退", action: .goBack)
        forwardBtn.toolTip = GotooTooltipController.tooltipText("前进", action: .goForward)
        upBtn.toolTip = GotooTooltipController.tooltipText("上一级", action: .goUp)
        viewModeSeg.configure(
            items: ViewMode.allCases.map {
                GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.liveToolTip())
            })
        viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: currentViewMode) ?? 0
        viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText("视图：\(currentViewMode.localizedTitle)", action: currentViewMode.shortcutActionID)
        sortBtn.toolTip = GotooTooltipController.tooltipText("排序：\(lastSortSummary)", action: .toggleSortDirection)
        layoutBtn.toolTip = GotooTooltipController.tooltipText("窗格布局", action: .cycleLayout)
        syncBtn.toolTip = GotooTooltipController.tooltipText("同步浏览", action: .toggleSyncBrowsing)
        stashBtn.toolTip = GotooTooltipController.tooltipText("暂存架", action: .toggleStash)
        previewBtn.toolTip = GotooTooltipController.tooltipText("检查器", action: .togglePreview)
        let focusSC = AppState.shared.binding(for: .focusSearch).displayString
        searchField.toolTip = focusSC.isEmpty ? "支持 ext: kind: -排除" : "支持 ext: kind: -排除 (\(focusSC))"
        searchClearBtn.toolTip = "清除搜索 (Esc)"
        updateAppearanceButton()
        updatePluginButtonPresentation()
        updateTerminalTooltip()
    }

    private func updatePluginButtonPresentation() {
        let primary =
            enabledRightPanelPlugins.first(where: { $0.id == activeRightPanelPluginID })
            ?? enabledRightPanelPlugins.first
        let unreadCount = windowState.unreadPluginReminderCount
        let summary = windowState.latestPluginReminderSummary
        if let primary {
            pluginBtn.symbolName = primary.resolvedSymbolName
            let label =
                unreadCount > 0
                ? (summary.map { "\(primary.manifest.name) · \($0)" } ?? "\(primary.manifest.name)（\(unreadCount) 条未读提醒）")
                : primary.manifest.name
            pluginBtn.toolTip = GotooTooltipController.tooltipText(label, action: .toggleRightPlugin)
            pluginBtn.setAccessibilityLabel(primary.manifest.name)
        } else {
            pluginBtn.symbolName = PluginManifest.defaultSymbolName
            let label = unreadCount > 0 ? "右栏插件（\(unreadCount) 条未读提醒）" : "右栏插件"
            pluginBtn.toolTip = GotooTooltipController.tooltipText(label, action: .toggleRightPlugin)
            pluginBtn.setAccessibilityLabel("右栏插件")
        }
    }

    private func updateTerminalTooltip() {
        let settings = AppState.shared.settings
        let state = windowState
        let baseLabel: String
        switch settings.terminalLaunchMode {
        case .embedded:
            if state.unreadSSHAlertCount > 0, let alert = state.latestSSHAlertSummary, !alert.isEmpty {
                baseLabel = "内置终端 · \(alert)"
            } else if state.activeSSHSessionCount > 0 {
                baseLabel = "内置终端（\(state.activeSSHSessionCount) 个 SSH 会话活跃）"
            } else {
                baseLabel = "内置终端"
            }
        case .externalApp:
            baseLabel = TerminalService.displayNameForApp(at: settings.customTerminalApp)
        case .customCommand:
            baseLabel = "自定义终端"
        }
        terminalBtn.toolTip = GotooTooltipController.tooltipText(baseLabel, action: .openTerminal)
    }

    public func syncNotificationIndicators() {
        let state = windowState
        if state.unreadSSHAlertCount > 0 {
            terminalBtn.badgeCount = state.unreadSSHAlertCount
            terminalBtn.badgeTone = .danger
            terminalBtn.showsIndicatorDot = false
        } else if state.activeSSHSessionCount > 0 {
            terminalBtn.badgeCount = state.activeSSHSessionCount
            terminalBtn.badgeTone = .success
            terminalBtn.showsIndicatorDot = false
        } else {
            terminalBtn.badgeCount = 0
            terminalBtn.badgeTone = .accent
            terminalBtn.showsIndicatorDot = false
        }
        pluginBtn.badgeCount = state.unreadPluginReminderCount
        pluginBtn.badgeTone = .accent
        pluginBtn.showsIndicatorDot = false
        updatePluginButtonPresentation()
        updateTerminalTooltip()
    }

    public func setSidebarVisible(_ visible: Bool) {
        guard isSidebarVisible != visible else { return }
        isSidebarVisible = visible
        needsLayout = true
    }

    public func setTrafficLightsLeadingInset(_ inset: CGFloat?) {
        guard customLeadingInset != inset else { return }
        customLeadingInset = inset
        needsLayout = true
    }

    public func setColumnSplitMetrics(_ metrics: ColumnBarSplitMetrics?) {
        guard columnSplitMetrics != metrics else { return }
        columnSplitMetrics = metrics
        needsLayout = true
    }

    public override func rightMouseDown(with event: NSEvent) {
        // 阻止空白工具栏区域的右键事件冒泡到系统 NSToolbarView 默认的「自定工具栏…」菜单
    }

    public func setAIActivity(_ active: Bool) {
        let state = AppState.shared
        neuralPulse.configure(active: active, theme: state.resolvedTheme, motionSpeed: state.settings.motionSpeed)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        navGroupBg.backgroundColor = theme.controlBg
        navGroupBg.borderColor = theme.hairline.scalingAlpha(by: 0.55)
        let navSepColor = theme.hairline.scalingAlpha(by: 0.75)
        navSep1.lineColor = navSepColor
        navSep2.lineColor = navSepColor
        for sep in [groupSep1, groupSep2, groupSep3] {
            sep.lineColor = theme.hairline
        }
        updateSearchContainerAppearance(theme: theme)
        searchIcon.tintColor = theme.inkTertiary
        let searchFont = DesignTokens.typography(for: typographyTier).controlFont
        searchField.font = searchFont
        searchField.textColor = theme.inkPrimary
        searchField.isSuppressingResignFocus = true
        searchField.placeholderAttributedString = NSAttributedString(
            string: "搜索…",
            attributes: [
                .font: searchFont,
                .foregroundColor: theme.inkTertiary,
            ]
        )
        searchField.isSuppressingResignFocus = false
        viewModeSeg.needsDisplay = true
        updateAppearanceButton()
        for b in [
            backBtn, forwardBtn, upBtn, viewModeCompactBtn, sortBtn, layoutBtn, syncBtn, stashBtn, appearanceBtn, overflowBtn, pluginBtn, terminalBtn,
            previewBtn, searchClearBtn,
        ] {
            b.needsDisplay = true
        }
        hoverCoordinator.applyTheme()
        needsDisplay = true
    }

    public func dismissHoverMenus() {
        hoverCoordinator.dismiss()
    }

    private func syncHoverMenuMode() {
        for btn in [viewModeCompactBtn, sortBtn, layoutBtn, overflowBtn] {
            btn.suppressesHoverTooltip = hoverMenusEnabled
        }
        if !hoverMenusEnabled {
            hoverCoordinator.dismiss()
        }
    }

    private func shortcutDisplay(_ action: ShortcutActionID) -> String? {
        let s = AppState.shared.binding(for: action).displayString
        return s.isEmpty ? nil : s
    }

    // MARK: - 悬停测试钩子

    public var activeHoverTriggerForTesting: ToolbarHoverTrigger? {
        hoverCoordinator.activeTrigger
    }

    public func simulateHoverTriggerForTesting(
        _ trigger: ToolbarHoverTrigger,
        hovered: Bool,
        immediate: Bool = true
    ) {
        guard hoverMenusEnabled || !hovered else { return }
        let (anchor, align, delay) = triggerConfig(for: trigger)
        hoverCoordinator.handleTriggerHoverChanged(
            trigger: trigger,
            anchor: anchor,
            alignment: align,
            isHovered: hovered,
            customOpenDelay: delay,
            immediateForTesting: immediate
        ) { [weak self] in
            self?.buildMenuController(for: trigger)
        }
    }

    public func clickTriggerForTesting(_ trigger: ToolbarHoverTrigger) {
        triggerButton(for: trigger).onClick?()
    }

    public func rightClickTriggerForTesting(_ trigger: ToolbarHoverTrigger) {
        let btn = triggerButton(for: trigger)
        if let onRightClick = btn.onRightClick {
            onRightClick(NSEvent())
        } else {
            btn.onClick?()
        }
    }

    public func hoverMenuItemsForTesting() -> [HoverMenuActionItem] {
        (hoverCoordinator.activeContentControllerForTesting as? HoverActionMenuController)?.menuItemsForTesting ?? []
    }

    public func clickNonHoverButtonForTesting(_ id: String) {
        switch id {
        case "back": backBtn.onHoverChanged?(true)
        case "forward": forwardBtn.onHoverChanged?(true)
        case "up": upBtn.onHoverChanged?(true)
        case "sync": syncBtn.onHoverChanged?(true)
        case "stash": stashBtn.onHoverChanged?(true)
        case "preview": previewBtn.onHoverChanged?(true)
        default: break
        }
    }

    private func triggerButton(for trigger: ToolbarHoverTrigger) -> IconToolButton {
        switch trigger {
        case .viewModeCompact: return viewModeCompactBtn
        case .sort: return sortBtn
        case .layout: return layoutBtn
        case .appearance: return appearanceBtn
        case .overflow: return overflowBtn
        case .plugin: return pluginBtn
        case .terminal: return terminalBtn
        }
    }

    private func triggerConfig(for trigger: ToolbarHoverTrigger) -> (IconToolButton, HoverMenuHorizontalAlignment, TimeInterval) {
        switch trigger {
        case .viewModeCompact: return (viewModeCompactBtn, .center, Self.pureMenuOpenDelay)
        case .sort: return (sortBtn, .center, Self.pureMenuOpenDelay)
        case .layout: return (layoutBtn, .center, Self.pureMenuOpenDelay)
        case .appearance: return (appearanceBtn, .trailing, Self.dualModeOpenDelay)
        case .overflow: return (overflowBtn, .trailing, Self.pureMenuOpenDelay)
        case .plugin: return (pluginBtn, .trailing, Self.dualModeOpenDelay)
        case .terminal: return (terminalBtn, .trailing, Self.dualModeOpenDelay)
        }
    }

    private func buildMenuController(for trigger: ToolbarHoverTrigger) -> HoverActionMenuController? {
        switch trigger {
        case .viewModeCompact: return makeViewModeMenuController()
        case .sort: return makeSortMenuController()
        case .layout: return makeLayoutMenuController()
        case .appearance: return makeAppearanceMenuController()
        case .overflow: return makeOverflowMenuController()
        case .plugin: return makePluginMenuController()
        case .terminal: return makeTerminalMenuController()
        }
    }

    private func updateSearchContainerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isSearchFocused {
            searchContainer.backgroundColor = theme.surfaceRaised
            searchContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            searchContainer.borderWidth = 1.5
        } else {
            searchContainer.backgroundColor = theme.controlBg
            searchContainer.borderColor = theme.hairline
            searchContainer.borderWidth = theme.isIncreasedContrast ? 1.0 : 0.5
        }
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        neuralPulse.frame = NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: 1.5)
        let midY = floor((h - 26) / 2)

        let segW = viewModeSeg.intrinsicContentSize.width
        let sepWidth: CGFloat = 13  // 6 + 1 + 6
        let fullGroupBCount = isSyncButtonVisible ? 4 : 3
        let fullGroupBWidth = CGFloat(fullGroupBCount) * 26 + CGFloat(fullGroupBCount - 1) * 3

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMinX = m.rightMinX, let rightMaxX = m.rightMaxX {
            // 三栏严格分区模式：中栏只排布导航/路径/视图/排序/工作区，右栏只排布搜索/终端/检查器
            let centerStartX = floor(max(m.centerMinX, customLeadingInset ?? m.centerMinX))
            let centerEndX = floor(m.centerMaxX)

            navGroupBg.frame = NSRect(x: centerStartX, y: midY, width: 80, height: 26)
            backBtn.frame = NSRect(x: centerStartX + 2, y: midY + 1, width: 24, height: 24)
            navSep1.frame = NSRect(x: centerStartX + 27, y: midY + 7, width: 0.5, height: 12)
            forwardBtn.frame = NSRect(x: centerStartX + 28, y: midY + 1, width: 24, height: 24)
            navSep2.frame = NSRect(x: centerStartX + 53, y: midY + 7, width: 0.5, height: 12)
            upBtn.frame = NSRect(x: centerStartX + 54, y: midY + 1, width: 24, height: 24)
            let trailingStartMinX = navGroupBg.frame.maxX + 8

            let centerAvail = centerEndX - trailingStartMinX
            let tier1CenterTrailing = fullGroupBWidth + sepWidth + (segW + 4 + 26)
            let tier2CenterTrailing = fullGroupBWidth + sepWidth + (26 + 4 + 26)
            let tier3CenterTrailing = (26 + 3 + 26) + sepWidth + (26 + 4 + 26)

            let tier: Int
            if centerAvail >= tier1CenterTrailing {
                tier = 1
            } else if centerAvail >= tier2CenterTrailing {
                tier = 2
            } else if centerAvail >= tier3CenterTrailing {
                tier = 3
            } else {
                tier = 4
            }
            currentLayoutTier = tier

            viewModeSeg.isHidden = (tier != 1)
            viewModeCompactBtn.isHidden = (tier == 1)
            let showFullGroupB = (tier <= 2)
            layoutBtn.isHidden = (tier == 4)
            syncBtn.isHidden = !(showFullGroupB && isSyncButtonVisible)
            stashBtn.isHidden = !showFullGroupB
            appearanceBtn.isHidden = !showFullGroupB
            overflowBtn.isHidden = showFullGroupB

            // 8pt 窗格间隙已自然隔开中栏与右栏，隐藏中栏右侧冗余分割线
            groupSep2.isHidden = true
            groupSep2.frame = .zero

            var rx = centerEndX
            let groupBButtons: [IconToolButton]
            if tier == 4 {
                groupBButtons = [overflowBtn]
            } else if tier == 3 {
                groupBButtons = [overflowBtn, layoutBtn]
            } else if isSyncButtonVisible {
                groupBButtons = [appearanceBtn, stashBtn, syncBtn, layoutBtn]
            } else {
                groupBButtons = [appearanceBtn, stashBtn, layoutBtn]
            }
            for (idx, btn) in groupBButtons.enumerated() {
                rx -= 26
                btn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
                if idx < groupBButtons.count - 1 {
                    rx -= 3
                }
            }

            rx -= 6 + 1
            groupSep1.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
            rx -= 6

            rx -= 26
            sortBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
            rx -= 4
            if tier == 1 {
                rx -= segW
                viewModeSeg.frame = NSRect(x: rx, y: midY, width: segW, height: 26)
            } else {
                rx -= 26
                viewModeCompactBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
            }

            // 右栏区域：搜索框左端对齐右栏，终端/检查器右端对齐右栏
            let rightStartX = floor(rightMinX)
            let rightEndX = floor(rightMaxX)
            let rightW = max(80, rightEndX - rightStartX)

            previewBtn.frame = NSRect(x: rightEndX - 26, y: midY, width: 26, height: 26)
            terminalBtn.frame = NSRect(x: previewBtn.frame.minX - 3 - 26, y: midY, width: 26, height: 26)
            let rightGroupLeadingX: CGFloat
            if isPluginButtonVisible {
                pluginBtn.isHidden = false
                pluginBtn.frame = NSRect(x: terminalBtn.frame.minX - 3 - 26, y: midY, width: 26, height: 26)
                rightGroupLeadingX = pluginBtn.frame.minX
            } else {
                pluginBtn.isHidden = true
                pluginBtn.frame = .zero
                rightGroupLeadingX = terminalBtn.frame.minX
            }

            groupSep3.isHidden = false
            let sepMargin: CGFloat = rightW >= 200 ? 6 : 4
            let sepX = rightGroupLeadingX - sepMargin - 1
            groupSep3.frame = NSRect(x: sepX, y: midY + 6, width: 1, height: 14)

            let searchW = max(72, (sepX - sepMargin) - rightStartX)
            searchContainer.frame = NSRect(x: rightStartX, y: midY, width: searchW, height: 26)
            layoutSearchContainerSubviews(searchW: searchW)
            return
        }

        // 双栏或独立模式：完整保留四档响应式布局
        groupSep2.isHidden = false
        groupSep3.isHidden = false

        let startX = floor(customLeadingInset ?? (isSidebarVisible ? 4 : DesignTokens.trafficLightsClearance))

        // 1. 左侧导航胶囊：< | > | ↑
        navGroupBg.frame = NSRect(x: startX, y: midY, width: 80, height: 26)
        backBtn.frame = NSRect(x: startX + 2, y: midY + 1, width: 24, height: 24)
        navSep1.frame = NSRect(x: startX + 27, y: midY + 7, width: 0.5, height: 12)
        forwardBtn.frame = NSRect(x: startX + 28, y: midY + 1, width: 24, height: 24)
        navSep2.frame = NSRect(x: startX + 53, y: midY + 7, width: 0.5, height: 12)
        upBtn.frame = NSRect(x: startX + 54, y: midY + 1, width: 24, height: 24)
        let trailingStartMinX = navGroupBg.frame.maxX + 8

        let rightEdge = floor(columnSplitMetrics?.centerMaxX ?? (bounds.width - DesignTokens.windowEdgeMargin))
        let groupCWidth: CGFloat = isPluginButtonVisible ? 84 : 55  // [pluginBtn(26) + 3 +] terminalBtn(26) + 3 + previewBtn(26)

        let searchW1: CGFloat = min(210, max(148, floor(bounds.width * 0.19)))
        let searchW2: CGFloat = min(168, max(128, floor(bounds.width * 0.18)))
        let searchW3: CGFloat = min(136, max(106, floor(bounds.width * 0.18)))
        let searchW4: CGFloat = 84

        let tier1Trailing = groupCWidth + sepWidth + searchW1 + sepWidth + fullGroupBWidth + sepWidth + (segW + 4 + 26)
        let tier2Trailing = groupCWidth + sepWidth + searchW2 + sepWidth + fullGroupBWidth + sepWidth + (26 + 4 + 26)
        let tier3Trailing = groupCWidth + sepWidth + searchW3 + sepWidth + (26 + 3 + 26) + sepWidth + (26 + 4 + 26)

        let avail = rightEdge - trailingStartMinX
        let tier: Int
        let searchW: CGFloat
        if avail >= tier1Trailing {
            tier = 1
            searchW = searchW1
        } else if avail >= tier2Trailing {
            tier = 2
            searchW = searchW2
        } else if avail >= tier3Trailing {
            tier = 3
            searchW = searchW3
        } else {
            tier = 4
            searchW = searchW4
        }
        currentLayoutTier = tier

        viewModeSeg.isHidden = (tier != 1)
        viewModeCompactBtn.isHidden = (tier == 1)
        let showFullGroupB = (tier <= 2)
        layoutBtn.isHidden = (tier == 4)
        syncBtn.isHidden = !(showFullGroupB && isSyncButtonVisible)
        stashBtn.isHidden = !showFullGroupB
        appearanceBtn.isHidden = !showFullGroupB
        overflowBtn.isHidden = showFullGroupB

        var rx = rightEdge

        // Group C: 右侧栏控制（紧邻右侧检查器/终端/插件上方）
        rx -= 26
        previewBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        rx -= 3 + 26
        terminalBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        if isPluginButtonVisible {
            pluginBtn.isHidden = false
            rx -= 3 + 26
            pluginBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        } else {
            pluginBtn.isHidden = true
            pluginBtn.frame = .zero
        }

        // groupSep3
        rx -= 6 + 1
        groupSep3.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
        rx -= 6

        // 搜索框
        rx -= searchW
        searchContainer.frame = NSRect(x: rx, y: midY, width: searchW, height: 26)
        layoutSearchContainerSubviews(searchW: searchW)

        // groupSep2
        rx -= 6 + 1
        groupSep2.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
        rx -= 6

        // Group B: 工作区与工具组
        let groupBButtons: [IconToolButton]
        if tier == 4 {
            groupBButtons = [overflowBtn]
        } else if tier == 3 {
            groupBButtons = [overflowBtn, layoutBtn]
        } else if isSyncButtonVisible {
            groupBButtons = [appearanceBtn, stashBtn, syncBtn, layoutBtn]
        } else {
            groupBButtons = [appearanceBtn, stashBtn, layoutBtn]
        }
        for (idx, btn) in groupBButtons.enumerated() {
            rx -= 26
            btn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
            if idx < groupBButtons.count - 1 {
                rx -= 3
            }
        }

        // groupSep1
        rx -= 6 + 1
        groupSep1.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
        rx -= 6

        // Group A: 视图模式与排序
        rx -= 26
        sortBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        rx -= 4
        if tier == 1 {
            rx -= segW
            viewModeSeg.frame = NSRect(x: rx, y: midY, width: segW, height: 26)
        } else {
            rx -= 26
            viewModeCompactBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        }
    }

    internal var searchClearButtonForTesting: IconToolButton { searchClearBtn }
    internal var searchClearButtonFrameForTesting: NSRect { searchClearBtn.frame }
    internal var searchFieldFrameForTesting: NSRect { searchField.frame }
    internal var searchFieldForTesting: GotooFocusAwareTextField { searchField }
    internal var searchContainerForTesting: BackgroundView { searchContainer }
    internal var navGroupBgForTesting: BackgroundView { navGroupBg }
    internal var navButtonFramesForTesting: [NSRect] { [backBtn.frame, forwardBtn.frame, upBtn.frame] }
    internal var pluginButtonForTesting: IconToolButton { pluginBtn }
    internal var terminalButtonForTesting: IconToolButton { terminalBtn }

    internal func triggerSearchExitForTesting() {
        exitSearchFromToolbar()
    }

    private func layoutSearchContainerSubviews(searchW: CGFloat) {
        let target = DesignTokens.minPointerTarget
        searchIcon.frame = NSRect(x: 9, y: 0, width: 14, height: 26)
        searchClearBtn.frame = NSRect(x: searchW - target - 2, y: 1, width: target, height: target)
        let fieldEnd = searchClearBtn.isHidden ? (searchW - 10) : (searchClearBtn.frame.minX - 2)
        searchField.frame = NSRect(x: 27, y: 0, width: max(16, fieldEnd - 27), height: 26)
    }

    // MARK: - 状态同步

    public var isUpButtonEnabled: Bool { upBtn.isEnabled }

    public func sync(
        pane: PaneState?, tab: WindowTab?, sidebarVisible: Bool, previewVisible: Bool, stashVisible: Bool, stashCount: Int,
        rightPanelMode: RightPanelMode = .preview,
        rightPanelPlugins: [LoadedPlugin] = [],
        activeRightPanelPluginID: String? = nil
    ) {
        if let pane {
            viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: pane.viewMode) ?? 0
            currentViewMode = pane.viewMode
            viewModeCompactBtn.symbolName = pane.viewMode.symbol
            viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText("视图：\(pane.viewMode.localizedTitle)", action: pane.viewMode.shortcutActionID)
            backBtn.isEnabled = pane.canGoBack
            forwardBtn.isEnabled = pane.canGoForward
            if pane.activeCloudAccountID != nil {
                upBtn.isEnabled = pane.cloudBreadcrumbs.count > 1
            } else if pane.activeServerID != nil {
                upBtn.isEnabled = (pane.remotePath ?? "/") != "/"
            } else if pane.isBrowsingArchive {
                upBtn.isEnabled = true
            } else {
                upBtn.isEnabled = pane.currentURL.path != "/"
            }
            if searchField.stringValue != pane.searchQuery && window?.firstResponder != searchField.currentEditor() {
                searchField.stringValue = pane.searchQuery
            }
            searchClearBtn.isHidden = pane.searchQuery.isEmpty && !pane.isSearching && pane.activeSmartFolderID == nil
            currentScope = pane.searchScope
            let dirArrow = pane.sortAscending ? "↑" : "↓"
            let grpHint = pane.groupBy == .none ? "" : " · \(pane.groupBy.localizedTitle)"
            lastSortSummary = "\(pane.sortKey.localizedTitle) \(dirArrow)\(grpHint)"
            sortBtn.toolTip = GotooTooltipController.tooltipText("排序：\(lastSortSummary)", action: .toggleSortDirection)
            sortBtn.isToggledOn = (pane.groupBy != .none)
        }
        isSidebarVisible = sidebarVisible
        currentPreviewVisible = previewVisible
        currentRightPanelMode = rightPanelMode
        enabledRightPanelPlugins = rightPanelPlugins
        self.activeRightPanelPluginID = activeRightPanelPluginID
        previewBtn.isToggledOn = previewVisible && (rightPanelMode == .preview)
        pluginBtn.isToggledOn = previewVisible && (rightPanelMode == .plugin)
        pluginBtn.isHidden = !isPluginButtonVisible
        terminalBtn.isToggledOn = previewVisible && (rightPanelMode == .terminal)
        syncNotificationIndicators()
        currentStashVisible = stashVisible
        currentStashCount = stashCount
        stashBtn.isToggledOn = stashVisible
        stashBtn.badgeCount = stashCount
        overflowBtn.badgeCount = stashCount
        updateAppearanceButton()
        if let tab {
            layoutBtn.symbolName = tab.layout.symbol
            let canSync = tab.layout.paneCount > 1
            isSyncButtonVisible = canSync
            currentSyncBrowsing = tab.syncBrowsing
            syncBtn.isEnabled = canSync
            syncBtn.isToggledOn = tab.syncBrowsing
        } else {
            isSyncButtonVisible = false
            currentSyncBrowsing = false
        }
        needsLayout = true
    }

    public func focusSearch() {
        guard let win = window else { return }
        if win.firstResponder === searchField || win.firstResponder === searchField.currentEditor() {
            searchField.currentEditor()?.selectAll(nil)
            setSearchFocused(true)
            return
        }
        if win.makeFirstResponder(searchField) {
            searchField.currentEditor()?.selectAll(nil)
            setSearchFocused(true)
        }
    }

    public func resignSearchFocusIfNeeded() {
        guard
            isSearchFocused
                || window?.firstResponder === searchField
                || window?.firstResponder === searchField.currentEditor()
        else { return }
        isSearchFocused = false
        updateSearchContainerAppearance()
        if let win = window,
            win.firstResponder === searchField || win.firstResponder === searchField.currentEditor()
        {
            win.makeFirstResponder(nil)
        }
    }

    public func setSearchQueryText(_ text: String, scope: SearchScope? = nil) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        isUpdatingSearchFieldProgrammatically = true
        searchField.isSuppressingResignFocus = true
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        searchField.isSuppressingResignFocus = false
        let shouldHide = text.isEmpty
        if searchClearBtn.isHidden != shouldHide {
            searchClearBtn.isHidden = shouldHide
            needsLayout = true
        }
        if let scope {
            currentScope = scope
        }
        isUpdatingSearchFieldProgrammatically = false
    }

    // MARK: - 事件

    private func setSearchFocused(_ focused: Bool) {
        guard isSearchFocused != focused else { return }
        isSearchFocused = focused
        updateSearchContainerAppearance()
        onSearchFocusChanged?(focused)
    }

    private func exitSearchFromToolbar() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        isUpdatingSearchFieldProgrammatically = true
        searchField.stringValue = ""
        isUpdatingSearchFieldProgrammatically = false
        if !searchClearBtn.isHidden {
            searchClearBtn.isHidden = true
            needsLayout = true
        }
        isSearchFocused = false
        updateSearchContainerAppearance()
        if let win = window,
            win.firstResponder === searchField || win.firstResponder === searchField.currentEditor()
        {
            win.makeFirstResponder(nil)
        }
        if let onExitSearch {
            onExitSearch()
        } else {
            onSearch?("", currentScope)
        }
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            setSearchFocused(true)
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            if searchField.isUpdatingPlaceholder || searchField.isSuppressingResignFocus { return }
            setSearchFocused(false)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingSearchFieldProgrammatically else { return }
        let txt = searchField.stringValue
        let shouldHide = txt.isEmpty
        if searchClearBtn.isHidden != shouldHide {
            searchClearBtn.isHidden = shouldHide
            needsLayout = true
        }
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        if txt.isEmpty {
            onSearch?("", currentScope)
            return
        }
        let scope = currentScope
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searchDebounceWorkItem = nil
            self.onSearch?(txt, scope)
        }
        searchDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            searchDebounceWorkItem?.cancel()
            searchDebounceWorkItem = nil
            onSearch?(searchField.stringValue, currentScope)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            exitSearchFromToolbar()
            return true
        }
        return false
    }

    private func makeSortMenuController() -> HoverActionMenuController {
        let state = AppState.shared
        let settings = state.settings
        let activePane = state.activePane
        let currentSort = activePane?.sortKey ?? settings.defaultSortKey
        let currentAsc = activePane?.sortAscending ?? settings.defaultSortAscending
        let currentGroup = activePane?.groupBy ?? settings.defaultGroupBy

        let sortShortcutMap: [SortKey: ShortcutActionID] = [
            .name: .sortByName,
            .kind: .sortByKind,
            .date: .sortByDate,
            .size: .sortBySize,
        ]
        let sortItems = SortKey.allCases.map { key in
            HoverMenuActionItem(
                id: "sort-\(key.rawValue)",
                title: key.localizedTitle,
                symbol: key.symbolName,
                shortcut: sortShortcutMap[key].flatMap { shortcutDisplay($0) },
                isToggledOn: currentSort == key,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSortChanged?(key)
            }
        }

        let dirItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "sort-asc",
                title: currentSort.ascendingLabel,
                symbol: "arrow.up",
                isToggledOn: currentAsc,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSortDirectionChanged?(true)
            },
            HoverMenuActionItem(
                id: "sort-desc",
                title: currentSort.descendingLabel,
                symbol: "arrow.down",
                isToggledOn: !currentAsc,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSortDirectionChanged?(false)
            },
            HoverMenuActionItem(
                id: "sort-reverse",
                title: "反转排序方向",
                symbol: "arrow.up.arrow.down",
                shortcut: shortcutDisplay(.toggleSortDirection)
            ) { [weak self] in
                self?.onSortDirectionChanged?(!currentAsc)
            },
        ]

        let groupItems = GroupByKey.allCases.map { g in
            HoverMenuActionItem(
                id: "group-\(g.rawValue)",
                title: g.localizedTitle,
                symbol: g.symbolName,
                shortcut: g == .kind ? shortcutDisplay(.toggleGroupByKind) : nil,
                isToggledOn: currentGroup == g,
                showsCheckmark: true
            ) { [weak self] in
                self?.onGroupByChanged?(g)
            }
        }

        let placeItems = FolderPlacement.allCases.map { fp in
            HoverMenuActionItem(
                id: "place-\(fp.rawValue)",
                title: fp.localizedTitle,
                symbol: "",
                isToggledOn: settings.folderPlacement == fp,
                showsCheckmark: true
            ) { [weak self] in
                self?.onFolderPlacementChanged?(fp)
            }
        }

        let canResetFolderSort = activePane.map { settings.hasCustomSortPreference(for: $0.currentURL) } ?? false
        let ruleItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "sort-remember-folder",
                title: "按文件夹记住排序",
                symbol: "folder.badge.gearshape",
                isToggledOn: settings.rememberFolderSort,
                showsCheckmark: true
            ) { [weak self] in
                self?.onToggleRememberFolderSort?()
            },
            HoverMenuActionItem(
                id: "sort-save-default",
                title: "将当前排序设为全局默认",
                symbol: "square.and.arrow.down"
            ) { [weak self] in
                self?.onSaveCurrentSortAsDefault?()
            },
            HoverMenuActionItem(
                id: "sort-reset-folder",
                title: "恢复此目录为默认排序",
                symbol: "arrow.uturn.backward",
                isEnabled: canResetFolderSort
            ) { [weak self] in
                self?.onResetFolderSortToDefault?()
            },
        ]

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(title: "排序依据", items: sortItems),
                HoverMenuActionSection(title: "排序方向", items: dirItems),
                HoverMenuActionSection(title: "分组显示", items: groupItems),
                HoverMenuActionSection(title: "文件夹位置", items: placeItems),
                HoverMenuActionSection(title: "目录规则", items: ruleItems),
            ],
            width: 274,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func makeLayoutMenuController() -> HoverActionMenuController {
        let activeTab = windowState.activeTab
        let current = activeTab?.customSplitTree == nil ? activeTab?.layout : nil
        let primaryLayouts = PaneLayout.allCases.prefix(while: { $0 != .leftOneRightTwo }).map { layout in
            HoverMenuActionItem(
                id: "layout-\(layout.rawValue)",
                title: layout.displayName,
                symbol: layout.symbol,
                isToggledOn: current == layout,
                showsCheckmark: true
            ) { [weak self] in
                self?.onLayoutSelected?(layout)
            }
        }
        let asymmetricLayouts = PaneLayout.allCases.drop(while: { $0 != .leftOneRightTwo }).map { layout in
            HoverMenuActionItem(
                id: "layout-\(layout.rawValue)",
                title: layout.displayName,
                symbol: layout.symbol,
                isToggledOn: current == layout,
                showsCheckmark: true
            ) { [weak self] in
                self?.onLayoutSelected?(layout)
            }
        }
        let cycleSection = [
            HoverMenuActionItem(
                id: "layout-cycle",
                title: "切换下一窗格布局",
                symbol: "arrow.triangle.2.circlepath",
                shortcut: shortcutDisplay(.cycleLayout)
            ) { [weak self] in
                self?.layoutCycleClicked()
            }
        ]
        let ratioPresets: [(String, String, CGFloat)] = [
            ("25", "25% / 75%", 0.25),
            ("33", "33% / 67%", 1.0 / 3.0),
            ("50", "50% / 50%", 0.5),
            ("67", "67% / 33%", 2.0 / 3.0),
            ("75", "75% / 25%", 0.75),
        ]
        var sidebarWidthItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "sidebar-width-narrow",
                title: "收窄侧栏 (-40pt)",
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onStepSidebarWidth?(-40)
            },
            HoverMenuActionItem(
                id: "sidebar-width-widen",
                title: "加宽侧栏 (+40pt)",
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onStepSidebarWidth?(40)
            },
        ]
        for (code, label, ratio) in ratioPresets {
            sidebarWidthItems.append(
                HoverMenuActionItem(
                    id: "sidebar-ratio-\(code)",
                    title: "侧栏比例 \(label)",
                    symbol: ""
                ) { [weak self] in
                    self?.onSetSidebarRatio?(ratio)
                }
            )
        }
        sidebarWidthItems.append(
            HoverMenuActionItem(
                id: "sidebar-equalize",
                title: "重置主分栏均分",
                symbol: "rectangle.split.2x1"
            ) { [weak self] in
                self?.onEqualizeMainSplit?()
            }
        )

        var inspectorWidthItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "inspector-width-narrow",
                title: "收窄右栏 (-40pt)",
                symbol: "sidebar.right",
                isEnabled: currentPreviewVisible
            ) { [weak self] in
                self?.onStepInspectorWidth?(-40)
            },
            HoverMenuActionItem(
                id: "inspector-width-widen",
                title: "加宽右栏 (+40pt)",
                symbol: "sidebar.right",
                isEnabled: currentPreviewVisible
            ) { [weak self] in
                self?.onStepInspectorWidth?(40)
            },
        ]
        for (code, label, ratio) in ratioPresets {
            inspectorWidthItems.append(
                HoverMenuActionItem(
                    id: "inspector-ratio-\(code)",
                    title: "右栏比例 \(label)",
                    symbol: "",
                    isEnabled: currentPreviewVisible
                ) { [weak self] in
                    self?.onSetInspectorRatio?(ratio)
                }
            )
        }
        inspectorWidthItems.append(
            HoverMenuActionItem(
                id: "inspector-equalize",
                title: "重置右栏均分",
                symbol: "rectangle.split.2x1",
                isEnabled: currentPreviewVisible
            ) { [weak self] in
                self?.onEqualizeContentSplit?()
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(title: "窗格布局", items: primaryLayouts),
                HoverMenuActionSection(items: asymmetricLayouts),
                HoverMenuActionSection(items: cycleSection),
                HoverMenuActionSection(title: "侧栏宽度", items: sidebarWidthItems),
                HoverMenuActionSection(title: "右栏宽度", items: inspectorWidthItems),
            ],
            width: 256,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    @objc private func layoutCycleClicked() {
        let all = PaneLayout.allCases
        let current = windowState.activeTab?.layout ?? .single
        let next = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
        onLayoutSelected?(next)
    }

    private func updateAppearanceButton() {
        let isDark = AppState.shared.resolvedTheme.isDark
        appearanceBtn.symbolName = isDark ? "sun.max" : "moon"
        appearanceBtn.toolTip = GotooTooltipController.tooltipText(isDark ? "切换为浅色模式" : "切换为深色模式", action: .toggleDarkMode)
    }

    private func makeAppearanceMenuController() -> HoverActionMenuController {
        let isDark = AppState.shared.resolvedTheme.isDark
        let settings = AppState.shared.settings
        let quickToggle = [
            HoverMenuActionItem(
                id: "appearance-toggle-dark",
                title: isDark ? "切换为浅色模式" : "切换为深色模式",
                symbol: isDark ? "sun.max" : "moon",
                shortcut: shortcutDisplay(.toggleDarkMode)
            ) { [weak self] in
                self?.onToggleDarkMode?()
            }
        ]
        let modeItems = AppearanceMode.allCases.map { mode in
            HoverMenuActionItem(
                id: "appearance-mode-\(mode.rawValue)",
                title: "外观：\(mode.localizedTitle)",
                symbol: "",
                isToggledOn: settings.appearanceMode == mode,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectAppearance?(mode)
            }
        }
        let presetItems = ThemePreset.allCases.map { preset in
            HoverMenuActionItem(
                id: "theme-preset-\(preset.rawValue)",
                title: preset.localizedTitle,
                symbol: "",
                isToggledOn: settings.themePreset == preset,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectThemePreset?(preset)
            }
        }
        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(items: quickToggle),
                HoverMenuActionSection(title: "外观模式", items: modeItems),
                HoverMenuActionSection(title: "主题预设", items: presetItems),
            ],
            width: 248,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func makePluginMenuController() -> HoverActionMenuController {
        let primaryID =
            enabledRightPanelPlugins.first(where: { $0.id == activeRightPanelPluginID })?.id
            ?? enabledRightPanelPlugins.first?.id
        let toggleShortcut = shortcutDisplay(.toggleRightPlugin)

        var pluginItems: [HoverMenuActionItem] = enabledRightPanelPlugins.map { plugin in
            let isSelected = currentPreviewVisible && currentRightPanelMode == .plugin && plugin.id == primaryID
            return HoverMenuActionItem(
                id: "plugin-\(plugin.id)",
                title: plugin.manifest.name,
                symbol: plugin.resolvedSymbolName,
                shortcut: plugin.id == primaryID ? toggleShortcut : nil,
                isToggledOn: isSelected,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectRightPlugin?(plugin.id)
            }
        }
        if pluginItems.isEmpty {
            pluginItems.append(
                HoverMenuActionItem(
                    id: "plugin-empty",
                    title: "暂无已启用的右栏插件",
                    symbol: PluginManifest.defaultSymbolName,
                    isEnabled: false
                ) {}
            )
        }

        var manageItems: [HoverMenuActionItem] = []
        if AppState.shared.settings.pluginSystem.developerModeEnabled {
            manageItems.append(
                HoverMenuActionItem(
                    id: "plugin-reload",
                    title: "重载全部插件",
                    symbol: "arrow.clockwise"
                ) { [weak self] in
                    self?.onReloadPlugins?()
                }
            )
        }
        manageItems.append(
            HoverMenuActionItem(
                id: "plugin-manage",
                title: "管理插件…",
                symbol: "puzzlepiece.extension",
                shortcut: shortcutDisplay(.openPreferences)
            ) { [weak self] in
                self?.onOpenPluginPreferences?()
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(title: "右栏插件", items: pluginItems),
                HoverMenuActionSection(items: manageItems),
            ],
            width: 248,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func makeTerminalMenuController() -> HoverActionMenuController {
        let settings = AppState.shared.settings
        let extName = TerminalService.displayNameForApp(at: settings.customTerminalApp)

        let launchItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "terminal-embedded",
                title: "在右栏内置终端打开",
                symbol: "terminal.fill",
                shortcut: shortcutDisplay(.toggleRightTerminal)
            ) { [weak self] in
                self?.onOpenEmbeddedTerminal?()
            },
            HoverMenuActionItem(
                id: "terminal-external",
                title: "在外部终端中打开 (\(extName))",
                symbol: "arrow.up.forward.app",
                shortcut: shortcutDisplay(.openTerminal)
            ) { [weak self] in
                self?.onOpenExternalTerminal?(nil)
            },
            HoverMenuActionItem(
                id: "terminal-ssh-quick",
                title: "SSH 快速连接…",
                symbol: "bolt.shield",
                shortcut: shortcutDisplay(.sshQuickConnect)
            ) { [weak self] in
                self?.onSSHQuickConnect?()
            },
        ]

        var tsItems: [HoverMenuActionItem] = []
        let tsStatus = AppState.shared.tailscaleStatus
        if tsStatus.state.isRunning {
            let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
            let remoteOnlinePeers = tsStatus.onlinePeers.filter { !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0) }
            if !remoteOnlinePeers.isEmpty {
                for node in remoteOnlinePeers.prefix(10) {
                    tsItems.append(
                        HoverMenuActionItem(
                            id: "ts-\(node.id)",
                            title: node.hostName,
                            symbol: node.symbolName,
                            badgeText: node.supportsTailscaleSSH ? "TS-SSH" : (node.ipv4 ?? "在线")
                        ) { [weak self] in
                            self?.onConnectTailscaleNode?(node)
                        }
                    )
                }
            } else {
                tsItems.append(
                    HoverMenuActionItem(
                        id: "ts-empty",
                        title: "Tailscale 已连接 · 暂无在线远程设备",
                        symbol: "bolt.horizontal.circle",
                        isEnabled: false
                    ) {}
                )
            }
        } else {
            tsItems.append(
                HoverMenuActionItem(
                    id: "ts-config",
                    title: "\(tsStatus.state.statusDescription) · 配置 Tailscale",
                    symbol: "exclamationmark.triangle"
                ) { [weak self] in
                    self?.terminalOpenTailscaleClicked()
                }
            )
            tsItems.append(
                HoverMenuActionItem(
                    id: "ts-refresh",
                    title: "刷新 Tailscale 状态",
                    symbol: "arrow.clockwise",
                    keepsOpenOnTrigger: true
                ) { [weak self] in
                    guard let self else { return }
                    self.terminalRefreshTailscaleClicked()
                    if self.hoverCoordinator.activeTrigger == .terminal {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTerminalMenuController(), for: .terminal)
                    }
                }
            )
        }

        let modeItems = TerminalLaunchMode.allCases.map { mode in
            HoverMenuActionItem(
                id: "terminal-mode-\(mode.rawValue)",
                title: mode.localizedTitle,
                symbol: "",
                isToggledOn: settings.terminalLaunchMode == mode,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectTerminalLaunchMode?(mode)
            }
        }

        var extAppItems = TerminalService.installedTerminalApps(including: settings.customTerminalApp).map { choice in
            let appIcon = NSWorkspace.shared.icon(forFile: choice.path)
            appIcon.size = NSSize(width: 15, height: 15)
            return HoverMenuActionItem(
                id: "terminal-app-\(choice.path)",
                title: choice.name,
                symbol: "terminal",
                isToggledOn: choice.path == settings.customTerminalApp,
                iconImage: appIcon,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectExternalTerminalApp?(choice.path)
            }
        }
        extAppItems.append(
            HoverMenuActionItem(
                id: "terminal-browse-app",
                title: "选择其他终端应用 (.app)…",
                symbol: "folder"
            ) { [weak self] in
                self?.onBrowseCustomTerminalApp?()
            }
        )
        extAppItems.append(
            HoverMenuActionItem(
                id: "terminal-prefs",
                title: "终端自定义设置…",
                symbol: "gearshape"
            ) { [weak self] in
                self?.onOpenTerminalPreferences?()
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(title: "打开终端", items: launchItems),
                HoverMenuActionSection(title: "Tailscale 在线服务器", items: tsItems),
                HoverMenuActionSection(title: "默认调用方式", items: modeItems),
                HoverMenuActionSection(title: "外部终端应用", items: extAppItems),
            ],
            width: 286,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    @objc private func terminalOpenTailscaleClicked() {
        if let onOpenTailscaleApp {
            onOpenTailscaleApp()
        } else {
            _ = TailscaleService.openTailscaleApp()
        }
    }

    @objc private func terminalRefreshTailscaleClicked() {
        if let onRefreshTailscale {
            onRefreshTailscale()
        } else {
            AppState.shared.refreshTailscaleAndSSHAsync(force: true)
        }
    }

    private func makeViewModeMenuController() -> HoverActionMenuController {
        let items = ViewMode.allCases.map { mode in
            HoverMenuActionItem(
                id: "viewmode-\(mode.rawValue)",
                title: mode.localizedTitle,
                symbol: mode.symbol,
                shortcut: shortcutDisplay(mode.shortcutActionID),
                isToggledOn: currentViewMode == mode,
                showsCheckmark: true
            ) { [weak self] in
                self?.onViewModeChanged?(mode)
            }
        }
        return HoverActionMenuController(
            sections: [HoverMenuActionSection(title: "视图模式", items: items)],
            width: 236,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func makeOverflowMenuController() -> HoverActionMenuController {
        var sections: [HoverMenuActionSection] = []

        if currentLayoutTier == 4 {
            let activeTab = windowState.activeTab
            let currentLayout = activeTab?.customSplitTree == nil ? activeTab?.layout : nil
            var layoutItems = PaneLayout.allCases.map { layout in
                HoverMenuActionItem(
                    id: "overflow-layout-\(layout.rawValue)",
                    title: layout.displayName,
                    symbol: layout.symbol,
                    isToggledOn: currentLayout == layout,
                    showsCheckmark: true
                ) { [weak self] in
                    self?.onLayoutSelected?(layout)
                }
            }
            layoutItems.append(
                HoverMenuActionItem(
                    id: "overflow-layout-cycle",
                    title: "切换下一窗格布局",
                    symbol: "arrow.triangle.2.circlepath",
                    shortcut: shortcutDisplay(.cycleLayout)
                ) { [weak self] in
                    self?.layoutCycleClicked()
                }
            )
            sections.append(HoverMenuActionSection(title: "窗格布局", items: layoutItems))
        }

        var toolItems: [HoverMenuActionItem] = []
        if isSyncButtonVisible {
            toolItems.append(
                HoverMenuActionItem(
                    id: "overflow-sync",
                    title: "双窗格同步浏览",
                    symbol: "arrow.left.arrow.right",
                    shortcut: shortcutDisplay(.toggleSyncBrowsing),
                    isToggledOn: currentSyncBrowsing,
                    showsCheckmark: true
                ) { [weak self] in
                    self?.onToggleSyncBrowsing?()
                }
            )
        }
        toolItems.append(
            HoverMenuActionItem(
                id: "overflow-stash",
                title: "暂存架",
                symbol: "tray.and.arrow.down",
                shortcut: currentStashCount > 0 ? nil : shortcutDisplay(.toggleStash),
                badgeText: currentStashCount > 0 ? "\(currentStashCount)" : nil,
                isToggledOn: currentStashVisible,
                showsCheckmark: currentStashVisible
            ) { [weak self] in
                self?.onToggleStash?()
            }
        )
        sections.append(HoverMenuActionSection(title: "工具与面板", items: toolItems))

        let isDark = AppState.shared.resolvedTheme.isDark
        let settings = AppState.shared.settings
        var themeItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "overflow-toggle-dark",
                title: isDark ? "切换浅色模式" : "切换深色模式",
                symbol: isDark ? "sun.max" : "moon",
                shortcut: shortcutDisplay(.toggleDarkMode)
            ) { [weak self] in
                self?.onToggleDarkMode?()
            }
        ]
        for mode in AppearanceMode.allCases {
            themeItems.append(
                HoverMenuActionItem(
                    id: "overflow-appearance-\(mode.rawValue)",
                    title: "外观：\(mode.localizedTitle)",
                    symbol: "",
                    isToggledOn: settings.appearanceMode == mode,
                    showsCheckmark: true
                ) { [weak self] in
                    self?.onSelectAppearance?(mode)
                }
            )
        }
        sections.append(HoverMenuActionSection(title: "外观模式", items: themeItems))

        let presetItems = ThemePreset.allCases.map { preset in
            HoverMenuActionItem(
                id: "overflow-preset-\(preset.rawValue)",
                title: preset.localizedTitle,
                symbol: "",
                isToggledOn: settings.themePreset == preset,
                showsCheckmark: true
            ) { [weak self] in
                self?.onSelectThemePreset?(preset)
            }
        }
        sections.append(HoverMenuActionSection(title: "主题预设", items: presetItems))

        return HoverActionMenuController(
            sections: sections,
            width: 268,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }
}

/// 极简图标工具栏按钮（悬停/按下/激活态严格遵循前景色低 alpha 规则）。
@MainActor
public final class IconToolButton: GotooFocusableView {
    public var onClick: (() -> Void)?
    public var onRightClick: ((NSEvent) -> Void)?
    public var onKeyboardOpenMenu: (() -> Void)?
    public var onHoverChanged: ((Bool) -> Void)?
    public var onFocusChanged: ((Bool) -> Void)?
    public var suppressesHoverTooltip: Bool = false
    public var acceptsKeyboardFocus: Bool = true
    public var tracksHoverWhenInactive: Bool = false {
        didSet {
            if tracksHoverWhenInactive != oldValue {
                updateTrackingAreas()
            }
        }
    }
    public var symbolName: String {
        didSet { needsDisplay = true }
    }
    public var symbolPointSize: CGFloat = 13 {
        didSet { needsDisplay = true }
    }
    public var title: String? = nil {
        didSet { needsDisplay = true }
    }
    public var titleFont: NSFont? = nil {
        didSet { needsDisplay = true }
    }
    public var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }
    public var isToggledOn: Bool = false {
        didSet { needsDisplay = true }
    }
    public var isHoverMenuOpen: Bool = false {
        didSet {
            if isHoverMenuOpen != oldValue {
                needsDisplay = true
            }
        }
    }
    public var badgeCount: Int = 0 {
        didSet { needsDisplay = true }
    }
    public var badgeTone: GotooIndicatorTone = .accent {
        didSet { needsDisplay = true }
    }
    public var showsIndicatorDot: Bool = false {
        didSet { needsDisplay = true }
    }
    public var indicatorDotTone: GotooIndicatorTone = .success {
        didSet { needsDisplay = true }
    }
    public var cornerRadius: CGFloat = DesignTokens.radiusControl {
        didSet { needsDisplay = true }
    }

    private var hovered = false
    private var pressed = false
    private var customTooltipText: String?

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: customTooltipText, for: self)
        }
    }

    public init(symbol: String, tooltip: String) {
        self.symbolName = symbol
        super.init(frame: .zero)
        self.toolTip = tooltip
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var isKeyboardFocusable: Bool { acceptsKeyboardFocus && isEnabled }
    public override var focusRingCornerRadius: CGFloat { cornerRadius }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        guard isEnabled else { return false }
        if let onKeyboardOpenMenu {
            onKeyboardOpenMenu()
            return true
        }
        if let onRightClick {
            onRightClick(event)
            return true
        }
        return false
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            if showsKeyboardFocusRing && !suppressesHoverTooltip {
                GotooTooltipController.shared.showForFocus(text: customTooltipText, for: self, anchorRect: bounds)
            }
            onFocusChanged?(true)
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            GotooTooltipController.shared.hideForFocus(for: self)
            onFocusChanged?(false)
        }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        if isEnabled && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            GotooTooltipController.shared.hide(for: self)
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityLabel() -> String? {
        if let explicit = super.accessibilityLabel(), !explicit.isEmpty {
            return explicit
        }
        if let custom = customTooltipText {
            let parsed = GotooTooltipController.parseTooltipLine(custom).label
            if !parsed.isEmpty { return parsed }
        }
        if let title, !title.isEmpty {
            return title
        }
        return symbolName
    }
    public override func accessibilityHelp() -> String? { customTooltipText }
    public override func accessibilityValue() -> Any? { isToggledOn ? 1 : 0 }
    public override func isAccessibilityEnabled() -> Bool { isEnabled }
    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let activeOption: NSTrackingArea.Options = tracksHoverWhenInactive ? .activeAlways : .activeInKeyWindow
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, activeOption, .inVisibleRect], owner: self, userInfo: nil))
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
        guard isEnabled else { return }
        pressed = true
        needsDisplay = true
    }

    public override func rightMouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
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

    public override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if isEnabled && inside {
            onClick?()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isToggledOn {
            theme.accentSoft.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        } else if pressed && isEnabled {
            theme.controlPressed.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        } else if isHoverMenuOpen && isEnabled {
            theme.accentSoft.withAlphaComponent(theme.isDark ? 0.45 : 0.35).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        } else if hovered && isEnabled {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }

        let tint: NSColor =
            !isEnabled
            ? theme.inkTertiary
            : ((isToggledOn || isHoverMenuOpen) ? theme.accent : theme.inkPrimary)

        if let title, !title.isEmpty, symbolName.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: titleFont ?? DesignTokens.fontMonoDigits(10.5),
                .foregroundColor: tint,
            ]
            let nsTitle = title as NSString
            let size = nsTitle.size(withAttributes: attrs)
            let origin = NSPoint(
                x: round((bounds.width - size.width) / 2),
                y: round((bounds.height - size.height) / 2)
            )
            nsTitle.draw(at: origin, withAttributes: attrs)
        } else if !symbolName.isEmpty {
            GotooSymbolMetrics.drawCenteredSymbol(
                symbolName,
                pointSize: symbolPointSize,
                weight: .medium,
                tint: tint,
                in: bounds,
                accessibilityDescription: toolTip,
                backingScale: window?.backingScaleFactor ?? 2.0,
                isFlipped: false
            )
        }

        if badgeCount > 0 {
            let badgeText = badgeCount > 99 ? "99+" : "\(badgeCount)"
            let bH: CGFloat = 13
            let bW: CGFloat = badgeCount > 9 ? 16 : 13
            let bRect = NSRect(x: bounds.width - bW - 1.5, y: bounds.height - bH - 1.5, width: bW, height: bH)
            theme.indicatorColor(for: badgeTone).setFill()
            NSBezierPath(roundedRect: bRect, xRadius: bH / 2, yRadius: bH / 2).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMicro(9),
                .foregroundColor: theme.indicatorForegroundColor(for: badgeTone),
            ]
            GotooTextMetrics.drawOpticallyCenteredText(
                badgeText,
                attributes: attrs,
                in: bRect,
                alignment: .center,
                isFlipped: false,
                backingScale: window?.backingScaleFactor ?? 2.0
            )
        } else if showsIndicatorDot && indicatorDotTone != .none {
            let dotSize: CGFloat = 6
            let dotRect = NSRect(x: bounds.width - 8, y: bounds.height - 8, width: dotSize, height: dotSize)
            theme.indicatorColor(for: indicatorDotTone).setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }

        drawKeyboardFocusRingIfNeeded()
    }
}
