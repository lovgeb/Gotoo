import AppKit

/// 顶部统一标题工具栏（40pt 高，对齐 macOS unifiedCompact 交通灯轴线；侧栏隐藏时左侧动态避让交通灯）。
/// 集合三档响应式分组控件、全圆角搜索框与低 alpha 胶囊视觉。
@MainActor
public final class ToolbarView: NSView, NSTextFieldDelegate {

    public var onBack: (() -> Void)?
    public var onForward: (() -> Void)?
    public var onUp: (() -> Void)?
    public var onNavigate: ((URL) -> Void)?
    public var onSelectCloudFolder: ((UUID, String) -> Void)?
    public var onDropURLsToDirectory: (([URL], URL, Bool) -> Void)?
    public var onViewModeChanged: ((ViewMode) -> Void)?
    public var onSortChanged: ((SortKey) -> Void)?
    public var onSortDirectionChanged: ((Bool) -> Void)?
    public var onGroupByChanged: ((GroupByKey) -> Void)?
    public var onFolderPlacementChanged: ((FolderPlacement) -> Void)?
    public var onToggleRememberFolderSort: (() -> Void)?
    public var onSaveCurrentSortAsDefault: (() -> Void)?
    public var onResetFolderSortToDefault: (() -> Void)?
    public var onLayoutSelected: ((PaneLayout) -> Void)?
    public var onToggleSyncBrowsing: (() -> Void)?
    public var onToggleStash: (() -> Void)?
    public var onTogglePreview: (() -> Void)?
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

    private let navGroupBg = BackgroundView(frame: .zero)
    private let backBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
    private let forwardBtn = IconToolButton(symbol: "chevron.right", tooltip: "前进 (⌘])")
    private let upBtn = IconToolButton(symbol: "arrow.up", tooltip: "上一级 (⌘↑)")
    private let navSep1 = HairlineView(frame: .zero)
    private let navSep2 = HairlineView(frame: .zero)

    public let pathBar = PathBarView(frame: .zero)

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
    private let terminalBtn = IconToolButton(symbol: "terminal", tooltip: "内置终端 (⌃`)")
    private let previewBtn = IconToolButton(symbol: "sidebar.right", tooltip: "检查器 (⇧⌘P)")

    private let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 10.5, weight: .medium, accessibilityLabel: "搜索")
    private let searchScopeBtn = GotooPillButton(title: "当前", style: .neutral, tooltip: "搜索范围：当前")
    private let searchField = NSTextField(frame: .zero)
    private let searchClearBtn = IconToolButton(symbol: "xmark.circle.fill", tooltip: "清除")
    private let neuralPulse = NeuralHairlinePulseView(frame: .zero)
    private var currentScope: SearchScope = .currentFolder
    private var currentViewMode: ViewMode = .list
    private var currentLayoutTier: Int = 1
    private var isSidebarVisible: Bool = true
    private var isSyncButtonVisible: Bool = false
    private var currentStashVisible: Bool = false
    private var currentStashCount: Int = 0
    private var currentSyncBrowsing: Bool = false
    private var lastSortSummary: String = "名称 ↑"
    private var customLeadingInset: CGFloat?
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    private var isSearchFocused: Bool = false
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        searchField.font = scale.controlFont
        searchScopeBtn.font = scale.microFont
        searchScopeBtn.needsDisplay = true
        pathBar.setTypographyTier(tier)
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

        backBtn.cornerRadius = 5.5
        forwardBtn.cornerRadius = 5.5
        upBtn.cornerRadius = 5.5
        backBtn.onClick = { [weak self] in self?.onBack?() }
        forwardBtn.onClick = { [weak self] in self?.onForward?() }
        upBtn.onClick = { [weak self] in self?.onUp?() }
        pathBar.onNavigate = { [weak self] url in self?.onNavigate?(url) }
        pathBar.onSelectCloudFolder = { [weak self] accountID, folderID in
            self?.onSelectCloudFolder?(accountID, folderID)
        }
        pathBar.onDropURLsToDirectory = { [weak self] urls, dest, isCopy in
            self?.onDropURLsToDirectory?(urls, dest, isCopy)
        }

        viewModeSeg.iconItemWidth = 26
        viewModeSeg.configure(items: ViewMode.allCases.map {
            GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.liveToolTip())
        })
        viewModeSeg.onSelect = { [weak self] idx in
            guard let mode = ViewMode.allCases[safe: idx] else { return }
            self?.onViewModeChanged?(mode)
        }
        viewModeCompactBtn.isHidden = true
        viewModeCompactBtn.onClick = { [weak self] in self?.showViewModeMenu() }

        navGroupBg.cornerRadius = 7.5
        navGroupBg.borderWidth = DesignTokens.strokeHairline

        sortBtn.onClick = { [weak self] in self?.showSortMenu() }
        layoutBtn.onClick = { [weak self] in self?.showLayoutMenu() }
        syncBtn.onClick = { [weak self] in self?.onToggleSyncBrowsing?() }
        syncBtn.isHidden = true
        stashBtn.onClick = { [weak self] in self?.onToggleStash?() }
        terminalBtn.onClick = { [weak self] in self?.onOpenTerminal?() }
        terminalBtn.onRightClick = { [weak self] _ in self?.showTerminalMenu() }
        appearanceBtn.onClick = { [weak self] in self?.onToggleDarkMode?() }
        appearanceBtn.onRightClick = { [weak self] _ in self?.showAppearanceMenu() }
        overflowBtn.isHidden = true
        overflowBtn.onClick = { [weak self] in self?.showOverflowMenu() }
        previewBtn.onClick = { [weak self] in self?.onTogglePreview?() }

        // 全圆角搜索框 + 低 alpha 胶囊范围标签
        searchContainer.cornerRadius = 13
        searchContainer.borderWidth = 0.5

        searchScopeBtn.font = DesignTokens.fontMicro(10)
        searchScopeBtn.cornerRadius = 9
        searchScopeBtn.horizontalPadding = 6
        searchScopeBtn.verticalPadding = 2
        searchScopeBtn.target = self
        searchScopeBtn.action = #selector(toggleSearchScope)
        searchScopeBtn.setAccessibilityLabel("切换搜索范围")

        searchField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        searchField.isEditable = true
        searchField.isSelectable = true
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.cell?.lineBreakMode = .byTruncatingTail
        searchField.font = DesignTokens.fontSmall(12)
        searchField.placeholderString = "搜索…"
        searchField.toolTip = "支持 ext: kind: -排除"
        searchField.delegate = self
        searchField.setAccessibilityLabel("搜索文件")

        searchClearBtn.isHidden = true
        searchClearBtn.onClick = { [weak self] in
            guard let self else { return }
            self.searchField.stringValue = ""
            self.searchClearBtn.isHidden = true
            self.needsLayout = true
            self.onSearch?("", self.currentScope)
        }

        for v: NSView in [searchIcon, searchScopeBtn, searchField, searchClearBtn] {
            searchContainer.addSubview(v)
        }

        for v: NSView in [
            navGroupBg, backBtn, navSep1, forwardBtn, navSep2, upBtn,
            pathBar,
            viewModeSeg, viewModeCompactBtn, sortBtn, groupSep1,
            layoutBtn, syncBtn, stashBtn, appearanceBtn, overflowBtn, groupSep2,
            searchContainer, groupSep3,
            terminalBtn, previewBtn,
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
        pathBar.toolTip = GotooTooltipController.tooltipText("编辑路径", action: .focusPath)
        viewModeSeg.configure(items: ViewMode.allCases.map {
            GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.liveToolTip())
        })
        viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: currentViewMode) ?? 0
        viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText("视图：\(currentViewMode.rawValue)", action: currentViewMode.shortcutActionID)
        sortBtn.toolTip = GotooTooltipController.tooltipText("排序：\(lastSortSummary)", action: .toggleSortDirection)
        layoutBtn.toolTip = GotooTooltipController.tooltipText("窗格布局", action: .cycleLayout)
        syncBtn.toolTip = GotooTooltipController.tooltipText("同步浏览", action: .toggleSyncBrowsing)
        stashBtn.toolTip = GotooTooltipController.tooltipText("暂存架", action: .toggleStash)
        previewBtn.toolTip = GotooTooltipController.tooltipText("检查器", action: .togglePreview)
        let focusSC = AppState.shared.binding(for: .focusSearch).displayString
        searchField.toolTip = focusSC.isEmpty ? "支持 ext: kind: -排除" : "支持 ext: kind: -排除 (\(focusSC))"
        searchClearBtn.toolTip = "清除搜索 (Esc)"
        updateAppearanceButton()
        updateTerminalTooltip()
    }

    private func updateTerminalTooltip() {
        let settings = AppState.shared.settings
        switch settings.terminalLaunchMode {
        case .embedded:
            terminalBtn.toolTip = GotooTooltipController.tooltipText("内置终端", action: .openTerminal)
        case .externalApp:
            let appName = TerminalService.displayNameForApp(at: settings.customTerminalApp)
            terminalBtn.toolTip = GotooTooltipController.tooltipText(appName, action: .openTerminal)
        case .customCommand:
            terminalBtn.toolTip = GotooTooltipController.tooltipText("自定义终端", action: .openTerminal)
        }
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
        searchField.placeholderAttributedString = NSAttributedString(
            string: "搜索…",
            attributes: [
                .font: searchFont,
                .foregroundColor: theme.inkTertiary,
            ]
        )
        searchScopeBtn.needsDisplay = true
        viewModeSeg.needsDisplay = true
        updateAppearanceButton()
        for b in [backBtn, forwardBtn, upBtn, viewModeCompactBtn, sortBtn, layoutBtn, syncBtn, stashBtn, appearanceBtn, overflowBtn, terminalBtn, previewBtn, searchClearBtn] {
            b.needsDisplay = true
        }
        pathBar.needsDisplay = true
        needsDisplay = true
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
        let sepWidth: CGFloat = 13    // 6 + 1 + 6
        let fullGroupBCount = isSyncButtonVisible ? 4 : 3
        let fullGroupBWidth = CGFloat(fullGroupBCount) * 26 + CGFloat(fullGroupBCount - 1) * 3

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMinX = m.rightMinX, let rightMaxX = m.rightMaxX {
            // 三栏严格分区模式：中栏只排布导航/路径/视图/排序/工作区，右栏只排布搜索/终端/检查器
            let centerStartX = floor(max(m.centerMinX, customLeadingInset ?? m.centerMinX))
            let centerEndX = floor(m.centerMaxX)

            navGroupBg.frame = NSRect(x: centerStartX, y: midY, width: 80, height: 26)
            backBtn.frame = NSRect(x: centerStartX + 2, y: midY + 2, width: 24, height: 22)
            navSep1.frame = NSRect(x: centerStartX + 27, y: midY + 7, width: 0.5, height: 12)
            forwardBtn.frame = NSRect(x: centerStartX + 28, y: midY + 2, width: 24, height: 22)
            navSep2.frame = NSRect(x: centerStartX + 53, y: midY + 7, width: 0.5, height: 12)
            upBtn.frame = NSRect(x: centerStartX + 54, y: midY + 2, width: 24, height: 22)
            let pathStartX = navGroupBg.frame.maxX + 8

            let centerAvail = centerEndX - pathStartX - 8
            let tier1CenterTrailing = fullGroupBWidth + sepWidth + (segW + 4 + 26)
            let tier2CenterTrailing = fullGroupBWidth + sepWidth + (26 + 4 + 26)
            let tier3CenterTrailing = (26 + 3 + 26) + sepWidth + (26 + 4 + 26)

            let tier: Int
            if centerAvail - tier1CenterTrailing >= 120 {
                tier = 1
            } else if centerAvail - tier2CenterTrailing >= 100 {
                tier = 2
            } else if centerAvail - tier3CenterTrailing >= 72 {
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

            let pathW = max(48, rx - pathStartX - 8)
            pathBar.frame = NSRect(x: pathStartX, y: midY, width: pathW, height: 26)

            // 右栏区域：搜索框左端对齐右栏，终端/检查器右端对齐右栏
            let rightStartX = floor(rightMinX)
            let rightEndX = floor(rightMaxX)
            let rightW = max(80, rightEndX - rightStartX)

            previewBtn.frame = NSRect(x: rightEndX - 26, y: midY, width: 26, height: 26)
            terminalBtn.frame = NSRect(x: previewBtn.frame.minX - 3 - 26, y: midY, width: 26, height: 26)

            groupSep3.isHidden = false
            let sepMargin: CGFloat = rightW >= 200 ? 6 : 4
            let sepX = terminalBtn.frame.minX - sepMargin - 1
            groupSep3.frame = NSRect(x: sepX, y: midY + 6, width: 1, height: 14)

            let searchW = max(72, (sepX - sepMargin) - rightStartX)
            searchContainer.frame = NSRect(x: rightStartX, y: midY, width: searchW, height: 26)
            searchScopeBtn.isHidden = (searchW < 132)
            layoutSearchContainerSubviews(searchW: searchW)
            return
        }

        // 双栏或独立模式：完整保留四档响应式布局
        groupSep2.isHidden = false
        groupSep3.isHidden = false

        let startX = floor(customLeadingInset ?? (isSidebarVisible ? 4 : DesignTokens.trafficLightsClearance))

        // 1. 左侧导航胶囊：< | > | ↑
        navGroupBg.frame = NSRect(x: startX, y: midY, width: 80, height: 26)
        backBtn.frame = NSRect(x: startX + 2, y: midY + 2, width: 24, height: 22)
        navSep1.frame = NSRect(x: startX + 27, y: midY + 7, width: 0.5, height: 12)
        forwardBtn.frame = NSRect(x: startX + 28, y: midY + 2, width: 24, height: 22)
        navSep2.frame = NSRect(x: startX + 53, y: midY + 7, width: 0.5, height: 12)
        upBtn.frame = NSRect(x: startX + 54, y: midY + 2, width: 24, height: 22)
        let pathStartX = navGroupBg.frame.maxX + 8

        let rightEdge = floor(columnSplitMetrics?.centerMaxX ?? (bounds.width - DesignTokens.windowEdgeMargin))
        let groupCWidth: CGFloat = 55 // terminalBtn(26) + 3 + previewBtn(26)

        let searchW1: CGFloat = min(210, max(148, floor(bounds.width * 0.19)))
        let searchW2: CGFloat = min(168, max(128, floor(bounds.width * 0.18)))
        let searchW3: CGFloat = min(136, max(106, floor(bounds.width * 0.18)))
        let searchW4: CGFloat = 84

        let tier1Trailing = groupCWidth + sepWidth + searchW1 + sepWidth + fullGroupBWidth + sepWidth + (segW + 4 + 26)
        let tier2Trailing = groupCWidth + sepWidth + searchW2 + sepWidth + fullGroupBWidth + sepWidth + (26 + 4 + 26)
        let tier3Trailing = groupCWidth + sepWidth + searchW3 + sepWidth + (26 + 3 + 26) + sepWidth + (26 + 4 + 26)

        let tier: Int
        let searchW: CGFloat
        if (rightEdge - tier1Trailing) - pathStartX - 8 >= 148 {
            tier = 1
            searchW = searchW1
        } else if (rightEdge - tier2Trailing) - pathStartX - 8 >= 120 {
            tier = 2
            searchW = searchW2
        } else if (rightEdge - tier3Trailing) - pathStartX - 8 >= 88 {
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
        searchScopeBtn.isHidden = (tier == 4)

        var rx = rightEdge

        // Group C: 右侧栏控制（紧邻右侧检查器/终端上方）
        rx -= 26
        previewBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        rx -= 3 + 26
        terminalBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)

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

        let pathW = max(60, rx - pathStartX - 8)
        pathBar.frame = NSRect(x: pathStartX, y: midY, width: pathW, height: 26)
    }

    private func layoutSearchContainerSubviews(searchW: CGFloat) {
        searchIcon.frame = NSRect(x: 9, y: 0, width: 14, height: 26)
        if searchScopeBtn.isHidden {
            searchClearBtn.frame = NSRect(x: searchW - 22, y: 3, width: 20, height: 20)
            let fieldEnd = searchClearBtn.isHidden ? (searchW - 8) : (searchW - 24)
            searchField.frame = NSRect(x: 26, y: 0, width: max(32, fieldEnd - 26), height: 26)
        } else {
            searchScopeBtn.frame = NSRect(x: searchW - 40, y: 3, width: 36, height: 20)
            searchClearBtn.frame = NSRect(x: searchW - 60, y: 3, width: 20, height: 20)
            let fieldEnd = searchClearBtn.isHidden ? (searchW - 44) : (searchW - 62)
            searchField.frame = NSRect(x: 27, y: 0, width: max(40, fieldEnd - 27), height: 26)
        }
    }

    // MARK: - 状态同步

    public var isUpButtonEnabled: Bool { upBtn.isEnabled }

    public func sync(pane: PaneState?, tab: WindowTab?, sidebarVisible: Bool, previewVisible: Bool, stashVisible: Bool, stashCount: Int, rightPanelMode: RightPanelMode = .preview) {
        if let pane {
            let cloudProvider = pane.activeCloudAccountID.flatMap { AppState.shared.cloudAccount(id: $0)?.provider }
            pathBar.setLocation(
                url: pane.currentURL,
                cloudAccountID: pane.activeCloudAccountID,
                cloudProvider: cloudProvider,
                cloudBreadcrumbs: pane.cloudBreadcrumbs
            )
            viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: pane.viewMode) ?? 0
            currentViewMode = pane.viewMode
            viewModeCompactBtn.symbolName = pane.viewMode.symbol
            viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText("视图：\(pane.viewMode.rawValue)", action: pane.viewMode.shortcutActionID)
            backBtn.isEnabled = pane.canGoBack
            forwardBtn.isEnabled = pane.canGoForward
            if pane.activeCloudAccountID != nil {
                upBtn.isEnabled = pane.cloudBreadcrumbs.count > 1
            } else if pane.activeServerID != nil {
                upBtn.isEnabled = (pane.remotePath ?? "/") != "/"
            } else {
                upBtn.isEnabled = pane.currentURL.path != "/"
            }
            if searchField.stringValue != pane.searchQuery && window?.firstResponder != searchField.currentEditor() {
                searchField.stringValue = pane.searchQuery
            }
            searchClearBtn.isHidden = pane.searchQuery.isEmpty
            currentScope = pane.searchScope
            searchScopeBtn.title = currentScope.shortLabel
            searchScopeBtn.toolTip = "搜索范围：\(currentScope.shortLabel)"
            let dirArrow = pane.sortAscending ? "↑" : "↓"
            let grpHint = pane.groupBy == .none ? "" : " · \(pane.groupBy.rawValue)"
            lastSortSummary = "\(pane.sortKey.rawValue) \(dirArrow)\(grpHint)"
            sortBtn.toolTip = GotooTooltipController.tooltipText("排序：\(lastSortSummary)", action: .toggleSortDirection)
            sortBtn.isToggledOn = (pane.groupBy != .none)
        }
        isSidebarVisible = sidebarVisible
        previewBtn.isToggledOn = previewVisible && (rightPanelMode == .preview)
        terminalBtn.isToggledOn = previewVisible && (rightPanelMode == .terminal)
        updateTerminalTooltip()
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
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    public func focusPathEditor() {
        pathBar.beginEditing()
    }

    // MARK: - 事件

    @objc private func toggleSearchScope() {
        let all = SearchScope.allCases
        let nextIdx = ((all.firstIndex(of: currentScope) ?? 0) + 1) % all.count
        currentScope = all[nextIdx]
        searchScopeBtn.title = currentScope.shortLabel
        searchScopeBtn.toolTip = "搜索范围：\(currentScope.shortLabel)"
        if !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onSearch?(searchField.stringValue, currentScope)
        }
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            isSearchFocused = true
            updateSearchContainerAppearance()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            isSearchFocused = false
            updateSearchContainerAppearance()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        let txt = searchField.stringValue
        let shouldHide = txt.isEmpty
        if searchClearBtn.isHidden != shouldHide {
            searchClearBtn.isHidden = shouldHide
            needsLayout = true
        }
        if txt.isEmpty {
            onSearch?("", currentScope)
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSearch?(searchField.stringValue, currentScope)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            searchField.stringValue = ""
            searchClearBtn.isHidden = true
            needsLayout = true
            onSearch?("", currentScope)
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    private func showSortMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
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
        for key in SortKey.allCases {
            let item = NSMenuItem(title: key.rawValue, action: #selector(sortItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.image = NSImage(systemSymbolName: key.symbolName, accessibilityDescription: key.rawValue)
            if let aid = sortShortcutMap[key] { item.applyShortcut(aid) }
            if currentSort == key {
                item.state = .on
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let ascItem = NSMenuItem(title: currentSort.ascendingLabel, action: #selector(sortDirectionClicked(_:)), keyEquivalent: "")
        ascItem.target = self
        ascItem.tag = 1
        ascItem.state = currentAsc ? .on : .off
        menu.addItem(ascItem)

        let descItem = NSMenuItem(title: currentSort.descendingLabel, action: #selector(sortDirectionClicked(_:)), keyEquivalent: "")
        descItem.target = self
        descItem.tag = 0
        descItem.state = !currentAsc ? .on : .off
        menu.addItem(descItem)

        let reverseDirItem = NSMenuItem(title: "反转排序方向", action: #selector(sortReverseDirectionClicked), keyEquivalent: "")
        reverseDirItem.target = self
        reverseDirItem.tag = currentAsc ? 0 : 1
        reverseDirItem.applyShortcut(.toggleSortDirection)
        menu.addItem(reverseDirItem)

        menu.addItem(.separator())
        let groupItem = NSMenuItem(title: "分组显示", action: nil, keyEquivalent: "")
        let groupSub = NSMenu()
        for g in GroupByKey.allCases {
            let gi = NSMenuItem(title: g.rawValue, action: #selector(groupByClicked(_:)), keyEquivalent: "")
            gi.target = self
            gi.representedObject = g.rawValue
            gi.image = NSImage(systemSymbolName: g.symbolName, accessibilityDescription: g.rawValue)
            if g == .kind { gi.applyShortcut(.toggleGroupByKind) }
            if currentGroup == g { gi.state = .on }
            groupSub.addItem(gi)
        }
        groupItem.submenu = groupSub
        menu.addItem(groupItem)

        let placeItem = NSMenuItem(title: "文件夹位置", action: nil, keyEquivalent: "")
        let placeSub = NSMenu()
        for fp in FolderPlacement.allCases {
            let fi = NSMenuItem(title: fp.rawValue, action: #selector(folderPlacementClicked(_:)), keyEquivalent: "")
            fi.target = self
            fi.representedObject = fp.rawValue
            if settings.folderPlacement == fp { fi.state = .on }
            placeSub.addItem(fi)
        }
        placeItem.submenu = placeSub
        menu.addItem(placeItem)

        menu.addItem(.separator())
        let rememberItem = NSMenuItem(title: "按文件夹记住排序", action: #selector(toggleRememberFolderSortClicked), keyEquivalent: "")
        rememberItem.target = self
        rememberItem.state = settings.rememberFolderSort ? .on : .off
        menu.addItem(rememberItem)

        let saveDefItem = NSMenuItem(title: "将当前排序设为全局默认", action: #selector(saveSortAsDefaultClicked), keyEquivalent: "")
        saveDefItem.target = self
        menu.addItem(saveDefItem)

        let resetItem = NSMenuItem(title: "恢复此目录为默认排序", action: #selector(resetFolderSortClicked), keyEquivalent: "")
        resetItem.target = self
        if let pane = activePane {
            resetItem.isEnabled = settings.hasCustomSortPreference(for: pane.currentURL)
        } else {
            resetItem.isEnabled = false
        }
        menu.addItem(resetItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sortBtn)
    }

    @objc private func sortItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) else { return }
        onSortChanged?(key)
    }

    @objc private func sortDirectionClicked(_ sender: NSMenuItem) {
        onSortDirectionChanged?(sender.tag == 1)
    }

    @objc private func sortReverseDirectionClicked(_ sender: NSMenuItem) {
        onSortDirectionChanged?(sender.tag == 1)
    }

    @objc private func groupByClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let group = GroupByKey(rawValue: raw) else { return }
        onGroupByChanged?(group)
    }

    @objc private func folderPlacementClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let fp = FolderPlacement(rawValue: raw) else { return }
        onFolderPlacementChanged?(fp)
    }

    @objc private func toggleRememberFolderSortClicked() {
        onToggleRememberFolderSort?()
    }

    @objc private func saveSortAsDefaultClicked() {
        onSaveCurrentSortAsDefault?()
    }

    @objc private func resetFolderSortClicked() {
        onResetFolderSortToDefault?()
    }

    private func showLayoutMenu() {
        let menu = NSMenu()
        let current = AppState.shared.activeTab?.layout
        for layout in PaneLayout.allCases {
            if layout == .leftOneRightTwo {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(title: layout.displayName, action: #selector(layoutItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = layout.rawValue
            if let img = GotooSymbolMetrics.configuredImage(
                layout.symbol,
                pointSize: 13,
                weight: .medium,
                accessibilityDescription: layout.rawValue
            ) {
                img.isTemplate = true
                item.image = img
            }
            if current == layout { item.state = .on }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let cycleItem = NSMenuItem(title: "切换下一窗格布局", action: #selector(layoutCycleClicked), keyEquivalent: "")
        cycleItem.target = self
        cycleItem.applyShortcut(.cycleLayout)
        menu.addItem(cycleItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: layoutBtn)
    }

    @objc private func layoutItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let layout = PaneLayout(rawValue: raw) else { return }
        onLayoutSelected?(layout)
    }

    @objc private func layoutCycleClicked() {
        let all = PaneLayout.allCases
        let current = AppState.shared.activeTab?.layout ?? .single
        let next = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
        onLayoutSelected?(next)
    }

    private func updateAppearanceButton() {
        let isDark = AppState.shared.resolvedTheme.isDark
        appearanceBtn.symbolName = isDark ? "sun.max" : "moon"
        appearanceBtn.toolTip = GotooTooltipController.tooltipText(isDark ? "切换为浅色模式" : "切换为深色模式", action: .toggleDarkMode)
    }

    private func showAppearanceMenu() {
        let menu = NSMenu()
        let isDark = AppState.shared.resolvedTheme.isDark
        let toggleItem = NSMenuItem(
            title: isDark ? "切换为浅色模式" : "切换为深色模式",
            action: #selector(overflowToggleDarkModeClicked),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.applyShortcut(.toggleDarkMode)
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        let settings = AppState.shared.settings
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: "外观：\(mode.rawValue)", action: #selector(appearanceItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if settings.appearanceMode == mode { item.state = .on }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for preset in ThemePreset.allCases {
            let item = NSMenuItem(title: preset.rawValue, action: #selector(themePresetItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            if settings.themePreset == preset { item.state = .on }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: appearanceBtn)
    }

    @objc private func appearanceItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) else { return }
        onSelectAppearance?(mode)
    }

    @objc private func themePresetItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = ThemePreset(rawValue: raw) else { return }
        onSelectThemePreset?(preset)
    }

    private func showTerminalMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let settings = AppState.shared.settings

        let openEmbItem = NSMenuItem(title: "在右栏内置终端打开", action: #selector(terminalOpenEmbeddedClicked), keyEquivalent: "")
        openEmbItem.target = self
        openEmbItem.applyShortcut(.toggleRightTerminal)
        openEmbItem.image = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)
        menu.addItem(openEmbItem)

        let extName = TerminalService.displayNameForApp(at: settings.customTerminalApp)
        let openExtItem = NSMenuItem(title: "在外部终端中打开 (\(extName))", action: #selector(terminalOpenExternalClicked(_:)), keyEquivalent: "")
        openExtItem.target = self
        openExtItem.applyShortcut(.openTerminal)
        openExtItem.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        menu.addItem(openExtItem)

        let sshQuickItem = NSMenuItem(title: "SSH 快速连接…", action: #selector(terminalSSHQuickConnectClicked), keyEquivalent: "")
        sshQuickItem.target = self
        sshQuickItem.applyShortcut(.sshQuickConnect)
        sshQuickItem.image = NSImage(systemSymbolName: "bolt.shield", accessibilityDescription: nil)
        menu.addItem(sshQuickItem)

        let tsStatus = AppState.shared.tailscaleStatus
        if tsStatus.state.isRunning {
            let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
            let remoteOnlinePeers = tsStatus.onlinePeers.filter { !localIdentity.classify(tailscaleNode: $0).isLocal }
            if !remoteOnlinePeers.isEmpty {
                let tsRoot = NSMenuItem(title: "Tailscale 在线服务器", action: nil, keyEquivalent: "")
                tsRoot.image = NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil)
                let tsSub = NSMenu()
                tsSub.autoenablesItems = false
                for node in remoteOnlinePeers.prefix(12) {
                    let title = "\(node.hostName)  (\(node.supportsTailscaleSSH ? "TS-SSH" : (node.ipv4 ?? "在线")))"
                    let item = NSMenuItem(title: title, action: #selector(terminalTailscaleNodeClicked(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = node.id
                    item.image = NSImage(systemSymbolName: node.symbolName, accessibilityDescription: nil)
                    tsSub.addItem(item)
                }
                tsRoot.submenu = tsSub
                menu.addItem(tsRoot)
            } else {
                let emptyTS = NSMenuItem(title: "Tailscale 已连接 · 暂无在线远程设备", action: nil, keyEquivalent: "")
                emptyTS.isEnabled = false
                emptyTS.image = NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil)
                menu.addItem(emptyTS)
            }
        } else {
            let diagTitle = "\(tsStatus.state.statusDescription) · 配置 Tailscale"
            let diagItem = NSMenuItem(title: diagTitle, action: #selector(terminalOpenTailscaleClicked), keyEquivalent: "")
            diagItem.target = self
            diagItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(diagItem)

            let refreshTSItem = NSMenuItem(title: "刷新 Tailscale 状态", action: #selector(terminalRefreshTailscaleClicked), keyEquivalent: "")
            refreshTSItem.target = self
            refreshTSItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            menu.addItem(refreshTSItem)
        }

        menu.addItem(.separator())
        let modeHeader = NSMenuItem(title: "默认调用方式", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)
        for mode in TerminalLaunchMode.allCases {
            let item = NSMenuItem(title: mode.rawValue, action: #selector(terminalModeClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if settings.terminalLaunchMode == mode { item.state = .on }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let extSubRoot = NSMenuItem(title: "切换外部终端应用", action: nil, keyEquivalent: "")
        let extSub = NSMenu()
        extSub.autoenablesItems = false
        for choice in TerminalService.installedTerminalApps(including: settings.customTerminalApp) {
            let ci = NSMenuItem(title: choice.name, action: #selector(terminalAppChoiceClicked(_:)), keyEquivalent: "")
            ci.target = self
            ci.representedObject = choice.path
            if choice.path == settings.customTerminalApp { ci.state = .on }
            let icon = NSWorkspace.shared.icon(forFile: choice.path)
            icon.size = NSSize(width: 15, height: 15)
            ci.image = icon
            extSub.addItem(ci)
        }
        extSub.addItem(.separator())
        let browseItem = NSMenuItem(title: "选择其他终端应用 (.app)…", action: #selector(terminalBrowseAppClicked), keyEquivalent: "")
        browseItem.target = self
        extSub.addItem(browseItem)
        extSubRoot.submenu = extSub
        menu.addItem(extSubRoot)

        menu.addItem(.separator())
        let prefsItem = NSMenuItem(title: "终端自定义设置…", action: #selector(terminalPrefsClicked), keyEquivalent: "")
        prefsItem.target = self
        prefsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(prefsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: terminalBtn)
    }

    @objc private func terminalOpenEmbeddedClicked() {
        onOpenEmbeddedTerminal?()
    }

    @objc private func terminalOpenExternalClicked(_ sender: NSMenuItem) {
        onOpenExternalTerminal?(sender.representedObject as? String)
    }

    @objc private func terminalSSHQuickConnectClicked() {
        onSSHQuickConnect?()
    }

    @objc private func terminalTailscaleNodeClicked(_ sender: NSMenuItem) {
        guard let tid = sender.representedObject as? String,
              let node = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid }) else { return }
        onConnectTailscaleNode?(node)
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

    @objc private func terminalModeClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = TerminalLaunchMode(rawValue: raw) else { return }
        onSelectTerminalLaunchMode?(mode)
    }

    @objc private func terminalAppChoiceClicked(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onSelectExternalTerminalApp?(path)
    }

    @objc private func terminalBrowseAppClicked() {
        onBrowseCustomTerminalApp?()
    }

    @objc private func terminalPrefsClicked() {
        onOpenTerminalPreferences?()
    }

    private func showViewModeMenu() {
        let menu = NSMenu()
        for mode in ViewMode.allCases {
            let item = NSMenuItem(title: mode.rawValue, action: #selector(viewModeItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.applyShortcut(mode.shortcutActionID)
            item.representedObject = mode.rawValue
            if let img = GotooSymbolMetrics.configuredImage(
                mode.symbol,
                pointSize: 13,
                weight: .medium,
                accessibilityDescription: mode.rawValue
            ) {
                img.isTemplate = true
                item.image = img
            }
            if currentViewMode == mode { item.state = .on }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: viewModeCompactBtn)
    }

    @objc private func viewModeItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ViewMode(rawValue: raw) else { return }
        onViewModeChanged?(mode)
    }

    private func showOverflowMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if currentLayoutTier == 4 {
            let layoutRoot = NSMenuItem(title: "窗格布局", action: nil, keyEquivalent: "")
            let layoutSub = NSMenu()
            let currentLayout = AppState.shared.activeTab?.layout
            for layout in PaneLayout.allCases {
                if layout == .leftOneRightTwo {
                    layoutSub.addItem(.separator())
                }
                let item = NSMenuItem(title: layout.displayName, action: #selector(layoutItemClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = layout.rawValue
                if let img = GotooSymbolMetrics.configuredImage(
                    layout.symbol,
                    pointSize: 13,
                    weight: .medium,
                    accessibilityDescription: layout.rawValue
                ) {
                    img.isTemplate = true
                    item.image = img
                }
                if currentLayout == layout { item.state = .on }
                layoutSub.addItem(item)
            }
            layoutRoot.submenu = layoutSub
            let cycleLayoutItem = NSMenuItem(title: "切换下一窗格布局", action: #selector(layoutCycleClicked), keyEquivalent: "")
            cycleLayoutItem.target = self
            cycleLayoutItem.applyShortcut(.cycleLayout)
            layoutSub.addItem(.separator())
            layoutSub.addItem(cycleLayoutItem)
            menu.addItem(layoutRoot)
            menu.addItem(.separator())
        }

        if isSyncButtonVisible {
            let syncItem = NSMenuItem(title: "双窗格同步浏览", action: #selector(overflowToggleSyncClicked), keyEquivalent: "")
            syncItem.target = self
            syncItem.applyShortcut(.toggleSyncBrowsing)
            syncItem.state = currentSyncBrowsing ? .on : .off
            if let img = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil) {
                img.isTemplate = true
                syncItem.image = img
            }
            menu.addItem(syncItem)
            menu.addItem(.separator())
        }

        let stashTitle = currentStashCount > 0 ? "暂存架 (\(currentStashCount))" : "暂存架"
        let stashItem = NSMenuItem(title: stashTitle, action: #selector(overflowToggleStashClicked), keyEquivalent: "")
        stashItem.target = self
        stashItem.applyShortcut(.toggleStash)
        stashItem.state = currentStashVisible ? .on : .off
        if let img = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil) {
            img.isTemplate = true
            stashItem.image = img
        }
        menu.addItem(stashItem)
        menu.addItem(.separator())

        let isDark = AppState.shared.resolvedTheme.isDark
        let darkItem = NSMenuItem(title: isDark ? "切换浅色模式" : "切换深色模式", action: #selector(overflowToggleDarkModeClicked), keyEquivalent: "")
        darkItem.target = self
        darkItem.applyShortcut(.toggleDarkMode)
        if let img = NSImage(systemSymbolName: isDark ? "sun.max" : "moon", accessibilityDescription: nil) {
            img.isTemplate = true
            darkItem.image = img
        }
        menu.addItem(darkItem)

        let themeRoot = NSMenuItem(title: "外观与主题", action: nil, keyEquivalent: "")
        let themeSub = NSMenu()
        let settings = AppState.shared.settings
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: "外观：\(mode.rawValue)", action: #selector(appearanceItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if settings.appearanceMode == mode { item.state = .on }
            themeSub.addItem(item)
        }
        themeSub.addItem(.separator())
        for preset in ThemePreset.allCases {
            let item = NSMenuItem(title: preset.rawValue, action: #selector(themePresetItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            if settings.themePreset == preset { item.state = .on }
            themeSub.addItem(item)
        }
        themeRoot.submenu = themeSub
        menu.addItem(themeRoot)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: overflowBtn)
    }

    @objc private func overflowToggleSyncClicked() {
        onToggleSyncBrowsing?()
    }

    @objc private func overflowToggleStashClicked() {
        onToggleStash?()
    }

    @objc private func overflowToggleDarkModeClicked() {
        onToggleDarkMode?()
    }
}

/// 极简图标工具栏按钮（悬停/按下/激活态严格遵循前景色低 alpha 规则）。
@MainActor
public final class IconToolButton: NSView {
    public var onClick: (() -> Void)?
    public var onRightClick: ((NSEvent) -> Void)?
    public var symbolName: String {
        didSet { needsDisplay = true }
    }
    public var symbolPointSize: CGFloat = 13 {
        didSet { needsDisplay = true }
    }
    public var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }
    public var isToggledOn: Bool = false {
        didSet { needsDisplay = true }
    }
    public var badgeCount: Int = 0 {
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

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityLabel() -> String? {
        if let custom = customTooltipText {
            let parsed = GotooTooltipController.parseTooltipLine(custom).label
            if !parsed.isEmpty { return parsed }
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
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    public override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        GotooTooltipController.shared.schedule(text: customTooltipText, for: self, anchorRect: bounds)
    }

    public override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        needsDisplay = true
        GotooTooltipController.shared.hide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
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
        } else if hovered && isEnabled {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }

        let tint: NSColor = !isEnabled
            ? theme.inkTertiary
            : (isToggledOn ? theme.accent : theme.inkPrimary)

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

        if badgeCount > 0 {
            let badgeText = "\(min(99, badgeCount))" as NSString
            let bSize: CGFloat = 15
            let bRect = NSRect(x: bounds.width - bSize, y: bounds.height - bSize, width: bSize, height: bSize)
            theme.accent.setFill()
            NSBezierPath(ovalIn: bRect).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMicro(10),
                .foregroundColor: theme.accentForeground,
            ]
            let ts = badgeText.size(withAttributes: attrs)
            badgeText.draw(at: NSPoint(x: bRect.midX - ts.width / 2, y: bRect.midY - ts.height / 2), withAttributes: attrs)
        }
    }
}
