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
public final class ToolbarView: NSView {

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
    public var onSetSidebarColumnState: ((ColumnDisplayState) -> Void)?
    public var onStepInspectorWidth: ((CGFloat) -> Void)?
    public var onSetInspectorRatio: ((CGFloat) -> Void)?
    public var onEqualizeContentSplit: (() -> Void)?
    public var onSetRightPanelColumnState: ((ColumnDisplayState) -> Void)?
    public var onToggleSyncBrowsing: (() -> Void)?
    public var onToggleStash: (() -> Void)?
    public var onShare: ((NSView) -> Void)?
    public var onAirDrop: (() -> Void)?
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
    public var onNewFolder: (() -> Void)?
    public var onMoveToTrash: (() -> Void)?
    public var onRename: (() -> Void)?
    public var onCompress: (() -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGetInfo: (() -> Void)?
    public var onConnectServer: (() -> Void)?
    public var onToggleHiddenFiles: (() -> Void)?
    public var onNewTab: (() -> Void)?
    public var onToggleFlatView: (() -> Void)?
    public var onCustomizeToolbar: ((NSView?) -> Void)?
    public var onResetToolbarToDefault: (() -> Void)?

    private let navGroupBg = BackgroundView(frame: .zero)
    private let backBtn = IconToolButton(
        symbol: "chevron.left",
        tooltip: GotooL10n.text("toolbar.backInitialTooltip", defaultValue: "Back (⌘[)")
    )
    private let forwardBtn = IconToolButton(
        symbol: "chevron.right",
        tooltip: GotooL10n.text("toolbar.forwardInitialTooltip", defaultValue: "Forward (⌘])")
    )
    private let upBtn = IconToolButton(
        symbol: "arrow.up",
        tooltip: GotooL10n.text("toolbar.upInitialTooltip", defaultValue: "Enclosing Folder (⌘↑)")
    )
    private let navSep1 = HairlineView(frame: .zero)
    private let navSep2 = HairlineView(frame: .zero)

    private let viewModeSeg = GotooSegmentedPill(frame: .zero)
    private let viewModeCompactBtn = IconToolButton(
        symbol: "list.bullet",
        tooltip: GotooL10n.text("toolbar.view", defaultValue: "View")
    )

    private let sortBtn = IconToolButton(
        symbol: "arrow.up.arrow.down",
        tooltip: GotooL10n.text("toolbar.sort", defaultValue: "Sort")
    )
    private let groupSep1 = HairlineView(frame: .zero)
    private let layoutBtn = IconToolButton(
        symbol: PaneLayout.vertical.symbol,
        tooltip: GotooL10n.text("toolbar.layoutInitialTooltip", defaultValue: "Pane Layout (⌘D)")
    )
    private let syncBtn = IconToolButton(
        symbol: "arrow.left.arrow.right",
        tooltip: GotooL10n.text("toolbar.syncBrowsingInitialTooltip", defaultValue: "Sync Browsing (⌥⌘D)")
    )
    private let stashBtn = IconToolButton(
        symbol: "tray.and.arrow.down",
        tooltip: GotooL10n.text("toolbar.stashInitialTooltip", defaultValue: "File Stash (⇧⌘S)")
    )
    private let shareBtn = IconToolButton(
        symbol: "square.and.arrow.up",
        tooltip: GotooL10n.text("toolbar.share", defaultValue: "Share")
    )
    private let airDropBtn = IconToolButton(
        symbol: ToolbarActionID.airDrop.symbolName,
        tooltip: ToolbarActionID.airDrop.localizedTitle
    )
    private let appearanceBtn = IconToolButton(
        symbol: "moon",
        tooltip: GotooL10n.text("toolbar.darkMode", defaultValue: "Dark Mode")
    )
    private let newFolderBtn = IconToolButton(
        symbol: ToolbarActionID.newFolder.symbolName,
        tooltip: ToolbarActionID.newFolder.localizedTitle
    )
    private let moveToTrashBtn = IconToolButton(
        symbol: ToolbarActionID.moveToTrash.symbolName,
        tooltip: ToolbarActionID.moveToTrash.localizedTitle
    )
    private let renameBtn = IconToolButton(
        symbol: ToolbarActionID.rename.symbolName,
        tooltip: ToolbarActionID.rename.localizedTitle
    )
    private let compressBtn = IconToolButton(
        symbol: ToolbarActionID.compress.symbolName,
        tooltip: ToolbarActionID.compress.localizedTitle
    )
    private let quickLookBtn = IconToolButton(
        symbol: ToolbarActionID.quickLook.symbolName,
        tooltip: ToolbarActionID.quickLook.localizedTitle
    )
    private let getInfoBtn = IconToolButton(
        symbol: ToolbarActionID.getInfo.symbolName,
        tooltip: ToolbarActionID.getInfo.localizedTitle
    )
    private let connectServerBtn = IconToolButton(
        symbol: ToolbarActionID.connectServer.symbolName,
        tooltip: ToolbarActionID.connectServer.localizedTitle
    )
    private let showHiddenFilesBtn = IconToolButton(
        symbol: ToolbarActionID.showHiddenFiles.symbolName,
        tooltip: ToolbarActionID.showHiddenFiles.localizedTitle
    )
    private let newTabBtn = IconToolButton(
        symbol: ToolbarActionID.newTab.symbolName,
        tooltip: ToolbarActionID.newTab.localizedTitle
    )
    private let flatViewBtn = IconToolButton(
        symbol: ToolbarActionID.flatView.symbolName,
        tooltip: ToolbarActionID.flatView.localizedTitle
    )
    private let overflowBtn = IconToolButton(
        symbol: "ellipsis",
        tooltip: GotooL10n.text("toolbar.moreTools", defaultValue: "More Tools")
    )
    private let groupSep2 = HairlineView(frame: .zero)
    private let pluginBtn = IconToolButton(
        symbol: "puzzlepiece.extension",
        tooltip: GotooL10n.text("toolbar.rightPluginInitialTooltip", defaultValue: "Right Panel Plugin (⌥⌘P)")
    )
    private let terminalBtn = IconToolButton(
        symbol: "terminal",
        tooltip: GotooL10n.text("toolbar.embeddedTerminalInitialTooltip", defaultValue: "Built-in Terminal (⌃`)")
    )
    private let previewBtn = IconToolButton(
        symbol: "sidebar.right",
        tooltip: GotooL10n.text("toolbar.inspectorInitialTooltip", defaultValue: "Inspector (⇧⌘P)")
    )

    private let neuralPulse = NeuralHairlinePulseView(frame: .zero)
    public private(set) var configuredActionIDs: [ToolbarActionID] = AppState.shared.settings.toolbarActionIDs
    private var currentVisibleActionIDs: [ToolbarActionID] = []
    private var currentOverflowActionIDs: [ToolbarActionID] = []
    private var currentSelectionState = ToolbarSelectionState()
    private var currentViewMode: ViewMode = .list
    private var isSidebarVisible: Bool = true
    private var isSyncButtonVisible: Bool = false
    private var currentPreviewVisible: Bool = false
    private var currentRightPanelMode: RightPanelMode = .preview
    private var enabledRightPanelPlugins: [LoadedPlugin] = []
    private var activeRightPanelPluginID: String?
    private var isPluginButtonVisible: Bool { !enabledRightPanelPlugins.isEmpty }
    private var currentStashVisible: Bool = false
    private var currentStashCount: Int = 0
    private var canShareSelection: Bool = false
    private var currentSyncBrowsing: Bool = false
    private var lastSortSummary: String = GotooL10n.text("toolbar.defaultSortSummary", defaultValue: "Name ↑")
    private var customLeadingInset: CGFloat?
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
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
        shareBtn.isEnabled = false
        shareBtn.onClick = { [weak self] in
            guard let self else { return }
            self.onShare?(self.shareBtn)
        }
        airDropBtn.isEnabled = false
        airDropBtn.onClick = { [weak self] in self?.onAirDrop?() }
        newFolderBtn.onClick = { [weak self] in self?.onNewFolder?() }
        moveToTrashBtn.onClick = { [weak self] in self?.onMoveToTrash?() }
        renameBtn.onClick = { [weak self] in self?.onRename?() }
        compressBtn.onClick = { [weak self] in self?.onCompress?() }
        quickLookBtn.onClick = { [weak self] in self?.onQuickLook?() }
        getInfoBtn.onClick = { [weak self] in self?.onGetInfo?() }
        connectServerBtn.onClick = { [weak self] in self?.onConnectServer?() }
        showHiddenFilesBtn.onClick = { [weak self] in self?.onToggleHiddenFiles?() }
        newTabBtn.onClick = { [weak self] in self?.onNewTab?() }
        flatViewBtn.onClick = { [weak self] in self?.onToggleFlatView?() }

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

        for v: NSView in [
            navGroupBg, backBtn, navSep1, forwardBtn, navSep2, upBtn,
            viewModeSeg, viewModeCompactBtn, sortBtn, groupSep1,
            layoutBtn, syncBtn, stashBtn, shareBtn, airDropBtn, appearanceBtn,
            newFolderBtn, moveToTrashBtn, renameBtn, compressBtn,
            quickLookBtn, getInfoBtn, connectServerBtn, showHiddenFilesBtn, newTabBtn, flatViewBtn,
            overflowBtn, groupSep2,
            pluginBtn, terminalBtn, previewBtn,
            neuralPulse,
        ] {
            addSubview(v)
        }
        applySelectionState()
        refreshShortcutTooltips()
        applyTheme()
    }

    private func actionButton(for action: ToolbarActionID) -> IconToolButton {
        switch action {
        case .layout: return layoutBtn
        case .syncBrowsing: return syncBtn
        case .stash: return stashBtn
        case .share: return shareBtn
        case .airDrop: return airDropBtn
        case .appearance: return appearanceBtn
        case .newFolder: return newFolderBtn
        case .moveToTrash: return moveToTrashBtn
        case .rename: return renameBtn
        case .compress: return compressBtn
        case .quickLook: return quickLookBtn
        case .getInfo: return getInfoBtn
        case .connectServer: return connectServerBtn
        case .showHiddenFiles: return showHiddenFilesBtn
        case .newTab: return newTabBtn
        case .flatView: return flatViewBtn
        }
    }

    public func setConfiguredActionIDs(_ ids: [ToolbarActionID]) {
        let normalized = ToolbarActionID.deduplicated(ids)
        guard configuredActionIDs != normalized else { return }
        configuredActionIDs = normalized
        if let active = hoverCoordinator.activeTrigger {
            if (active == .layout && !configuredActionIDs.contains(.layout))
                || (active == .appearance && !configuredActionIDs.contains(.appearance))
            {
                hoverCoordinator.dismiss()
            }
        }
        applySelectionState()
        needsLayout = true
    }

    private func tooltipText(for action: ToolbarActionID) -> String {
        if let shortcut = action.shortcutActionID {
            return GotooTooltipController.tooltipText(action.localizedTitle, action: shortcut)
        }
        return action.localizedTitle
    }

    public func refreshShortcutTooltips() {
        backBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.back", defaultValue: "Back"),
            action: .goBack
        )
        forwardBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.forward", defaultValue: "Forward"),
            action: .goForward
        )
        upBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.up", defaultValue: "Enclosing Folder"),
            action: .goUp
        )
        viewModeSeg.configure(
            items: ViewMode.allCases.map {
                GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.liveToolTip())
            })
        viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: currentViewMode) ?? 0
        viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText(
            String(
                format: GotooL10n.text("toolbar.viewFormat", defaultValue: "View: %@"),
                currentViewMode.localizedTitle
            ),
            action: currentViewMode.shortcutActionID
        )
        sortBtn.toolTip = GotooTooltipController.tooltipText(
            String(
                format: GotooL10n.text("toolbar.sortFormat", defaultValue: "Sort: %@"),
                lastSortSummary
            ),
            action: .toggleSortDirection
        )
        layoutBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.layout", defaultValue: "Pane Layout"),
            action: .cycleLayout
        )
        syncBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.syncBrowsing", defaultValue: "Sync Browsing"),
            action: .toggleSyncBrowsing
        )
        stashBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.stash", defaultValue: "File Stash"),
            action: .toggleStash
        )
        shareBtn.toolTip = GotooL10n.text("toolbar.share", defaultValue: "Share")
        for action in ToolbarActionID.allCases where !action.isWorkspaceTool {
            actionButton(for: action).toolTip = tooltipText(for: action)
        }
        previewBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("toolbar.inspector", defaultValue: "Inspector"),
            action: .togglePreview
        )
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
                ? (summary.map { "\(primary.localizedName) · \($0)" }
                    ?? String(
                        format: GotooL10n.text(
                            "toolbar.rightPluginUnreadFormat",
                            defaultValue: "%@ (%d unread reminders)"
                        ),
                        primary.localizedName,
                        unreadCount
                    ))
                : primary.localizedName
            pluginBtn.toolTip = GotooTooltipController.tooltipText(label, action: .toggleRightPlugin)
        } else {
            pluginBtn.symbolName = PluginManifest.defaultSymbolName
            let defaultTitle = GotooL10n.text("toolbar.rightPlugin", defaultValue: "Right Panel Plugin")
            let label =
                unreadCount > 0
                ? String(
                    format: GotooL10n.text(
                        "toolbar.rightPluginUnreadFormat",
                        defaultValue: "%@ (%d unread reminders)"
                    ),
                    defaultTitle,
                    unreadCount
                )
                : defaultTitle
            pluginBtn.toolTip = GotooTooltipController.tooltipText(label, action: .toggleRightPlugin)
        }
    }

    private func updateTerminalTooltip() {
        let settings = AppState.shared.settings
        let state = windowState
        let baseLabel: String
        switch settings.terminalLaunchMode {
        case .embedded:
            let embeddedTitle = GotooL10n.text("toolbar.embeddedTerminal", defaultValue: "Built-in Terminal")
            if state.unreadSSHAlertCount > 0, let alert = state.latestSSHAlertSummary, !alert.isEmpty {
                baseLabel = "\(embeddedTitle) · \(alert)"
            } else if state.activeSSHSessionCount > 0 {
                baseLabel = String(
                    format: GotooL10n.text(
                        "toolbar.embeddedTerminalActiveSSH",
                        defaultValue: "Built-in Terminal (%d active SSH sessions)"
                    ),
                    state.activeSSHSessionCount
                )
            } else {
                baseLabel = embeddedTitle
            }
        case .externalApp:
            baseLabel = TerminalService.displayNameForApp(at: settings.customTerminalApp)
        case .customCommand:
            baseLabel = GotooL10n.text("toolbar.customTerminal", defaultValue: "Custom Terminal")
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
        hoverCoordinator.dismiss()
        GotooTooltipController.shared.hide()
        let menu = makeToolbarContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func makeToolbarContextMenu() -> NSMenu {
        let menu = NSMenu(title: GotooL10n.text("toolbar.context.menuTitle", defaultValue: "Toolbar"))
        menu.autoenablesItems = false

        let customizeItem = NSMenuItem(
            title: GotooL10n.text("toolbar.context.customize", defaultValue: "Customize Toolbar…"),
            action: #selector(customizeToolbarMenuItemClicked),
            keyEquivalent: ""
        )
        customizeItem.target = self
        customizeItem.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(customizeItem)

        let resetItem = NSMenuItem(
            title: GotooL10n.text("toolbar.context.resetDefault", defaultValue: "Reset Default Toolbar"),
            action: #selector(resetToolbarMenuItemClicked),
            keyEquivalent: ""
        )
        resetItem.target = self
        resetItem.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        resetItem.isEnabled = configuredActionIDs != ToolbarActionID.defaultOrder
        menu.addItem(resetItem)

        return menu
    }

    @objc private func customizeToolbarMenuItemClicked() {
        onCustomizeToolbar?(self)
    }

    @objc private func resetToolbarMenuItemClicked() {
        onResetToolbarToDefault?()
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
        for sep in [groupSep1, groupSep2] {
            sep.lineColor = theme.hairline
        }
        viewModeSeg.needsDisplay = true
        updateAppearanceButton()
        for b in [
            backBtn, forwardBtn, upBtn, viewModeCompactBtn, sortBtn, layoutBtn, syncBtn, stashBtn, shareBtn, airDropBtn, appearanceBtn,
            newFolderBtn, moveToTrashBtn, renameBtn, compressBtn, quickLookBtn, getInfoBtn, connectServerBtn, showHiddenFilesBtn, newTabBtn, flatViewBtn,
            overflowBtn, pluginBtn,
            terminalBtn,
            previewBtn,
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
        case "share": shareBtn.onHoverChanged?(true)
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

    public override func layout() {
        super.layout()
        let h = bounds.height
        neuralPulse.frame = NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: 1.5)
        let midY = floor((h - 26) / 2)

        let segW = viewModeSeg.intrinsicContentSize.width
        let sepWidth: CGFloat = 13  // 6 + 1 + 6
        let eligibleActionIDs = configuredActionIDs.filter { action in
            action != .syncBrowsing || isSyncButtonVisible
        }

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMaxX = m.rightMaxX {
            // 三栏严格分区模式：中栏排布导航/视图/排序/工作区，右栏仅排布右对齐的右侧栏功能按钮，预留顶部按钮空间避免拥挤重叠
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
            let plan = ToolbarActionLayoutPlan.compute(
                availableWidth: centerAvail,
                eligibleActionIDs: eligibleActionIDs,
                viewModeSegWidth: segW,
                separatorWidth: sepWidth,
                rightClusterReservedWidth: 0
            )
            applyActionLayoutPlan(plan)

            // 8pt 窗格间隙已自然隔开中栏与右栏，隐藏中栏右侧冗余分割线
            groupSep2.isHidden = true
            groupSep2.frame = .zero

            var rx = centerEndX
            layoutGroupBAndGroupA(plan: plan, rightEdgeX: &rx, midY: midY, segWidth: segW)

            // 右栏区域：仅右对齐放置插件 / 终端 / 检查器按钮（永久锁定，不可移除）
            let rightEndX = floor(rightMaxX)
            previewBtn.frame = NSRect(x: rightEndX - 26, y: midY, width: 26, height: 26)
            terminalBtn.frame = NSRect(x: previewBtn.frame.minX - 3 - 26, y: midY, width: 26, height: 26)
            if isPluginButtonVisible {
                pluginBtn.isHidden = false
                pluginBtn.frame = NSRect(x: terminalBtn.frame.minX - 3 - 26, y: midY, width: 26, height: 26)
            } else {
                pluginBtn.isHidden = true
                pluginBtn.frame = .zero
            }
            return
        }

        // 双栏或独立模式：完整保留四档响应式布局（无顶部搜索框，右上角留出右栏按钮空间）
        groupSep2.isHidden = false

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

        let avail = rightEdge - trailingStartMinX
        let plan = ToolbarActionLayoutPlan.compute(
            availableWidth: avail,
            eligibleActionIDs: eligibleActionIDs,
            viewModeSegWidth: segW,
            separatorWidth: sepWidth,
            rightClusterReservedWidth: groupCWidth + sepWidth
        )
        applyActionLayoutPlan(plan)

        var rx = rightEdge

        // Group C: 右侧栏控制（紧邻右侧检查器/终端/插件上方，永久锁定）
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

        // groupSep2
        rx -= 6 + 1
        groupSep2.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
        rx -= 6

        layoutGroupBAndGroupA(plan: plan, rightEdgeX: &rx, midY: midY, segWidth: segW)
    }

    private func applyActionLayoutPlan(_ plan: ToolbarActionLayoutPlan) {
        currentVisibleActionIDs = plan.visibleActionIDs
        currentOverflowActionIDs = plan.overflowActionIDs

        viewModeSeg.isHidden = plan.usesCompactViewMode
        viewModeCompactBtn.isHidden = !plan.usesCompactViewMode

        let visibleSet = Set(plan.visibleActionIDs)
        for action in ToolbarActionID.allCases {
            let btn = actionButton(for: action)
            let isVisible = visibleSet.contains(action)
            btn.isHidden = !isVisible
            if !isVisible {
                btn.frame = .zero
            }
        }
        overflowBtn.isHidden = !plan.showsOverflowButton
        if !plan.showsOverflowButton {
            overflowBtn.frame = .zero
        }
        overflowBtn.badgeCount = plan.overflowActionIDs.contains(.stash) ? currentStashCount : 0
    }

    private func layoutGroupBAndGroupA(
        plan: ToolbarActionLayoutPlan,
        rightEdgeX rx: inout CGFloat,
        midY: CGFloat,
        segWidth: CGFloat
    ) {
        if plan.hasGroupBContent {
            var groupBButtons: [IconToolButton] = []
            if plan.showsOverflowButton {
                groupBButtons.append(overflowBtn)
            }
            for action in plan.visibleActionIDs.reversed() {
                groupBButtons.append(actionButton(for: action))
            }
            for (idx, btn) in groupBButtons.enumerated() {
                rx -= 26
                btn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
                if idx < groupBButtons.count - 1 {
                    rx -= 3
                }
            }

            groupSep1.isHidden = false
            rx -= 6 + 1
            groupSep1.frame = NSRect(x: rx, y: midY + 6, width: 1, height: 14)
            rx -= 6
        } else {
            groupSep1.isHidden = true
            groupSep1.frame = .zero
        }

        // Group A: 视图模式与排序
        rx -= 26
        sortBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        rx -= 4
        if !plan.usesCompactViewMode {
            rx -= segWidth
            viewModeSeg.frame = NSRect(x: rx, y: midY, width: segWidth, height: 26)
        } else {
            rx -= 26
            viewModeCompactBtn.frame = NSRect(x: rx, y: midY, width: 26, height: 26)
        }
    }

    internal var navGroupBgForTesting: BackgroundView { navGroupBg }
    internal var navButtonFramesForTesting: [NSRect] { [backBtn.frame, forwardBtn.frame, upBtn.frame] }
    internal var pluginButtonForTesting: IconToolButton { pluginBtn }
    internal var terminalButtonForTesting: IconToolButton { terminalBtn }
    internal var previewButtonForTesting: IconToolButton { previewBtn }
    internal var stashButtonForTesting: IconToolButton { stashBtn }
    internal var shareButtonForTesting: IconToolButton { shareBtn }
    internal var airDropButtonForTesting: IconToolButton { airDropBtn }
    internal var overflowButtonForTesting: IconToolButton { overflowBtn }
    internal var sortButtonForTesting: IconToolButton { sortBtn }
    internal var viewModeSegForTesting: GotooSegmentedPill { viewModeSeg }
    internal var viewModeCompactButtonForTesting: IconToolButton { viewModeCompactBtn }
    internal var visibleActionIDsForTesting: [ToolbarActionID] { currentVisibleActionIDs }
    internal var overflowActionIDsForTesting: [ToolbarActionID] { currentOverflowActionIDs }
    internal func buttonForTesting(_ action: ToolbarActionID) -> IconToolButton { actionButton(for: action) }
    internal func makeContextMenuForTesting() -> NSMenu { makeToolbarContextMenu() }

    // MARK: - 状态同步

    public var isUpButtonEnabled: Bool { upBtn.isEnabled }

    public func setCanShareSelection(_ canShare: Bool) {
        canShareSelection = canShare
        currentSelectionState.canShareSelection = canShare
        shareBtn.isEnabled = canShare
    }

    public func setSelectionState(_ selectionState: ToolbarSelectionState) {
        currentSelectionState = selectionState
        canShareSelection = selectionState.canShareSelection
        applySelectionState()
    }

    private func applySelectionState() {
        shareBtn.isEnabled = currentSelectionState.canShareSelection
        airDropBtn.isEnabled = currentSelectionState.canAirDropSelection
        newFolderBtn.isEnabled = currentSelectionState.canCreateFolder
        moveToTrashBtn.isEnabled = currentSelectionState.canTrashSelection
        renameBtn.isEnabled = currentSelectionState.canRenameSelection
        compressBtn.isEnabled = currentSelectionState.canCompressSelection
        quickLookBtn.isEnabled = currentSelectionState.canQuickLookSelection
        getInfoBtn.isEnabled = currentSelectionState.canGetInfoSelection
        connectServerBtn.isEnabled = true
        showHiddenFilesBtn.isEnabled = true
        showHiddenFilesBtn.isToggledOn = currentSelectionState.showHiddenFiles
        showHiddenFilesBtn.symbolName = currentSelectionState.showHiddenFiles ? "eye" : "eye.slash"
        newTabBtn.isEnabled = true
        flatViewBtn.isEnabled = currentSelectionState.canToggleFlatView
        flatViewBtn.isToggledOn = currentSelectionState.isFlatViewActive
    }

    public func sync(
        pane: PaneState?, tab: WindowTab?, sidebarVisible: Bool, previewVisible: Bool, stashVisible: Bool, stashCount: Int,
        rightPanelMode: RightPanelMode = .preview,
        rightPanelPlugins: [LoadedPlugin] = [],
        activeRightPanelPluginID: String? = nil,
        canShareSelection: Bool = false,
        selectionState: ToolbarSelectionState? = nil
    ) {
        if let pane {
            viewModeSeg.selectedIndex = ViewMode.allCases.firstIndex(of: pane.viewMode) ?? 0
            currentViewMode = pane.viewMode
            viewModeCompactBtn.symbolName = pane.viewMode.symbol
            viewModeCompactBtn.toolTip = GotooTooltipController.tooltipText(
                String(
                    format: GotooL10n.text("toolbar.viewFormat", defaultValue: "View: %@"),
                    pane.viewMode.localizedTitle
                ),
                action: pane.viewMode.shortcutActionID
            )
            backBtn.isEnabled = pane.canGoBack
            forwardBtn.isEnabled = pane.canGoForward
            if pane.activeCloudAccountID != nil {
                upBtn.isEnabled = pane.cloudBreadcrumbs.count > 1
            } else if pane.activeServerID != nil {
                upBtn.isEnabled = (pane.remotePath ?? "/") != "/"
            } else if pane.isBrowsingArchive {
                upBtn.isEnabled = true
            } else if pane.isShowingHome {
                upBtn.isEnabled = false
            } else {
                upBtn.isEnabled = pane.currentURL.path != "/"
            }
            let dirArrow = pane.sortAscending ? "↑" : "↓"
            let grpHint = pane.groupBy == .none ? "" : " · \(pane.groupBy.localizedTitle)"
            lastSortSummary = "\(pane.sortKey.localizedTitle) \(dirArrow)\(grpHint)"
            sortBtn.toolTip = GotooTooltipController.tooltipText(
                String(
                    format: GotooL10n.text("toolbar.sortFormat", defaultValue: "Sort: %@"),
                    lastSortSummary
                ),
                action: .toggleSortDirection
            )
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
        if let selectionState {
            currentSelectionState = selectionState
            self.canShareSelection = selectionState.canShareSelection
        } else {
            self.canShareSelection = canShareSelection
            currentSelectionState.canShareSelection = canShareSelection
        }
        applySelectionState()
        stashBtn.isToggledOn = stashVisible
        stashBtn.badgeCount = stashCount
        overflowBtn.badgeCount = currentOverflowActionIDs.contains(.stash) ? stashCount : 0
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

    // MARK: - 菜单与事件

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
                title: GotooL10n.text("toolbar.sort.reverseDirection", defaultValue: "Reverse Sort Direction"),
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
                title: GotooL10n.text("toolbar.sort.rememberFolder", defaultValue: "Remember Sort per Folder"),
                symbol: "folder.badge.gearshape",
                isToggledOn: settings.rememberFolderSort,
                showsCheckmark: true
            ) { [weak self] in
                self?.onToggleRememberFolderSort?()
            },
            HoverMenuActionItem(
                id: "sort-save-default",
                title: GotooL10n.text("toolbar.sort.saveAsDefault", defaultValue: "Use Current Sort as Default"),
                symbol: "square.and.arrow.down"
            ) { [weak self] in
                self?.onSaveCurrentSortAsDefault?()
            },
            HoverMenuActionItem(
                id: "sort-reset-folder",
                title: GotooL10n.text("toolbar.sort.resetFolder", defaultValue: "Reset Folder to Default Sort"),
                symbol: "arrow.uturn.backward",
                isEnabled: canResetFolderSort
            ) { [weak self] in
                self?.onResetFolderSortToDefault?()
            },
        ]

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.sort.section.sortBy", defaultValue: "Sort By"),
                    items: sortItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.sort.section.direction", defaultValue: "Sort Direction"),
                    items: dirItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.sort.section.groupBy", defaultValue: "Group By"),
                    items: groupItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.sort.section.folderPlacement", defaultValue: "Folder Placement"),
                    items: placeItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.sort.section.folderRules", defaultValue: "Folder Rules"),
                    items: ruleItems
                ),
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
                title: GotooL10n.text("toolbar.layout.cycleNext", defaultValue: "Cycle Next Pane Layout"),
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
                title: GotooL10n.text("toolbar.layout.narrowSidebar", defaultValue: "Narrow Sidebar (-40pt)"),
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onStepSidebarWidth?(-40)
            },
            HoverMenuActionItem(
                id: "sidebar-width-widen",
                title: GotooL10n.text("toolbar.layout.widenSidebar", defaultValue: "Widen Sidebar (+40pt)"),
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onStepSidebarWidth?(40)
            },
        ]
        for (code, label, ratio) in ratioPresets {
            sidebarWidthItems.append(
                HoverMenuActionItem(
                    id: "sidebar-ratio-\(code)",
                    title: String(
                        format: GotooL10n.text("toolbar.layout.sidebarRatio", defaultValue: "Sidebar Ratio %@"),
                        label
                    ),
                    symbol: ""
                ) { [weak self] in
                    self?.onSetSidebarRatio?(ratio)
                }
            )
        }
        sidebarWidthItems.append(
            HoverMenuActionItem(
                id: "sidebar-equalize",
                title: GotooL10n.text("toolbar.layout.equalizeMain", defaultValue: "Reset Main Split"),
                symbol: "rectangle.split.2x1"
            ) { [weak self] in
                self?.onEqualizeMainSplit?()
            }
        )
        sidebarWidthItems.append(
            HoverMenuActionItem(
                id: "sidebar-state-min",
                title: GotooL10n.text(
                    "menu.view.sidebarCompactMin", defaultValue: "Minimum Width (Compact Rail)",
                    comment: "Set sidebar to compact minimum rail width menu item"),
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onSetSidebarColumnState?(.compactMin)
            }
        )
        sidebarWidthItems.append(
            HoverMenuActionItem(
                id: "sidebar-state-optimal",
                title: GotooL10n.text(
                    "menu.view.sidebarOptimalWidth", defaultValue: "Optimal Width",
                    comment: "Set sidebar to optimal width menu item"),
                symbol: "sidebar.left"
            ) { [weak self] in
                self?.onSetSidebarColumnState?(.optimal)
            }
        )

        var inspectorWidthItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "inspector-width-narrow",
                title: GotooL10n.text("toolbar.layout.narrowInspector", defaultValue: "Narrow Right Panel (-40pt)"),
                symbol: "sidebar.right",
                isEnabled: currentPreviewVisible
            ) { [weak self] in
                self?.onStepInspectorWidth?(-40)
            },
            HoverMenuActionItem(
                id: "inspector-width-widen",
                title: GotooL10n.text("toolbar.layout.widenInspector", defaultValue: "Widen Right Panel (+40pt)"),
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
                    title: String(
                        format: GotooL10n.text("toolbar.layout.inspectorRatio", defaultValue: "Right Panel Ratio %@"),
                        label
                    ),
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
                title: GotooL10n.text("toolbar.layout.equalizeRight", defaultValue: "Reset Right Panel Split"),
                symbol: "rectangle.split.2x1",
                isEnabled: currentPreviewVisible
            ) { [weak self] in
                self?.onEqualizeContentSplit?()
            }
        )
        inspectorWidthItems.append(
            HoverMenuActionItem(
                id: "inspector-state-min",
                title: GotooL10n.text(
                    "menu.view.inspectorCompactMin", defaultValue: "Minimum Width",
                    comment: "Set right inspector to minimum width menu item"),
                symbol: "sidebar.right"
            ) { [weak self] in
                self?.onSetRightPanelColumnState?(.compactMin)
            }
        )
        inspectorWidthItems.append(
            HoverMenuActionItem(
                id: "inspector-state-optimal",
                title: GotooL10n.text(
                    "menu.view.inspectorOptimalWidth", defaultValue: "Optimal Width",
                    comment: "Set right inspector to optimal width menu item"),
                symbol: "sidebar.right"
            ) { [weak self] in
                self?.onSetRightPanelColumnState?(.optimal)
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.layout", defaultValue: "Pane Layout"),
                    items: primaryLayouts
                ),
                HoverMenuActionSection(items: asymmetricLayouts),
                HoverMenuActionSection(items: cycleSection),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.layout.section.sidebarWidth", defaultValue: "Sidebar Width"),
                    items: sidebarWidthItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.layout.section.rightWidth", defaultValue: "Right Panel Width"),
                    items: inspectorWidthItems
                ),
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
        appearanceBtn.toolTip = GotooTooltipController.tooltipText(
            isDark
                ? GotooL10n.text("toolbar.appearance.switchToLight", defaultValue: "Switch to Light Mode")
                : GotooL10n.text("toolbar.appearance.switchToDark", defaultValue: "Switch to Dark Mode"),
            action: .toggleDarkMode
        )
    }

    private func makeAppearanceMenuController() -> HoverActionMenuController {
        let isDark = AppState.shared.resolvedTheme.isDark
        let settings = AppState.shared.settings
        let quickToggle = [
            HoverMenuActionItem(
                id: "appearance-toggle-dark",
                title: isDark
                    ? GotooL10n.text("toolbar.appearance.switchToLight", defaultValue: "Switch to Light Mode")
                    : GotooL10n.text("toolbar.appearance.switchToDark", defaultValue: "Switch to Dark Mode"),
                symbol: isDark ? "sun.max" : "moon",
                shortcut: shortcutDisplay(.toggleDarkMode)
            ) { [weak self] in
                self?.onToggleDarkMode?()
            }
        ]
        let modeItems = AppearanceMode.allCases.map { mode in
            HoverMenuActionItem(
                id: "appearance-mode-\(mode.rawValue)",
                title: String(
                    format: GotooL10n.text("toolbar.appearance.modeFormat", defaultValue: "Appearance: %@"),
                    mode.localizedTitle
                ),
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
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.appearance.section.mode", defaultValue: "Appearance Mode"),
                    items: modeItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.appearance.section.presets", defaultValue: "Theme Presets"),
                    items: presetItems
                ),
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
                title: plugin.localizedName,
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
                    title: GotooL10n.text("toolbar.plugin.empty", defaultValue: "No enabled right-panel plugins"),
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
                    title: GotooL10n.text("toolbar.plugin.reloadAll", defaultValue: "Reload All Plugins"),
                    symbol: "arrow.clockwise"
                ) { [weak self] in
                    self?.onReloadPlugins?()
                }
            )
        }
        manageItems.append(
            HoverMenuActionItem(
                id: "plugin-manage",
                title: GotooL10n.text("toolbar.plugin.manage", defaultValue: "Manage Plugins…"),
                symbol: "puzzlepiece.extension",
                shortcut: shortcutDisplay(.openPreferences)
            ) { [weak self] in
                self?.onOpenPluginPreferences?()
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.rightPlugin", defaultValue: "Right Panel Plugin"),
                    items: pluginItems
                ),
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
                title: GotooL10n.text("toolbar.terminal.openEmbedded", defaultValue: "Open in Right-Panel Terminal"),
                symbol: "terminal.fill",
                shortcut: shortcutDisplay(.toggleRightTerminal)
            ) { [weak self] in
                self?.onOpenEmbeddedTerminal?()
            },
            HoverMenuActionItem(
                id: "terminal-external",
                title: String(
                    format: GotooL10n.text(
                        "toolbar.terminal.openExternal",
                        defaultValue: "Open in External Terminal (%@)"
                    ),
                    extName
                ),
                symbol: "arrow.up.forward.app",
                shortcut: shortcutDisplay(.openTerminal)
            ) { [weak self] in
                self?.onOpenExternalTerminal?(nil)
            },
            HoverMenuActionItem(
                id: "terminal-ssh-quick",
                title: GotooL10n.text("toolbar.terminal.sshQuickConnect", defaultValue: "SSH Quick Connect…"),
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
                            badgeText: node.supportsTailscaleSSH
                                ? "TS-SSH"
                                : (node.ipv4 ?? GotooL10n.text("toolbar.terminal.tsOnlineBadge", defaultValue: "Online"))
                        ) { [weak self] in
                            self?.onConnectTailscaleNode?(node)
                        }
                    )
                }
            } else {
                tsItems.append(
                    HoverMenuActionItem(
                        id: "ts-empty",
                        title: GotooL10n.text(
                            "toolbar.terminal.tsNoRemotePeers",
                            defaultValue: "Tailscale Connected · No Online Remote Devices"
                        ),
                        symbol: "bolt.horizontal.circle",
                        isEnabled: false
                    ) {}
                )
            }
        } else {
            tsItems.append(
                HoverMenuActionItem(
                    id: "ts-config",
                    title: String(
                        format: GotooL10n.text("toolbar.terminal.tsConfigure", defaultValue: "%@ · Configure Tailscale"),
                        tsStatus.state.statusDescription
                    ),
                    symbol: "exclamationmark.triangle"
                ) { [weak self] in
                    self?.terminalOpenTailscaleClicked()
                }
            )
            tsItems.append(
                HoverMenuActionItem(
                    id: "ts-refresh",
                    title: GotooL10n.text("toolbar.terminal.tsRefresh", defaultValue: "Refresh Tailscale Status"),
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
                title: GotooL10n.text("toolbar.terminal.browseApp", defaultValue: "Choose Another Terminal App (.app)…"),
                symbol: "folder"
            ) { [weak self] in
                self?.onBrowseCustomTerminalApp?()
            }
        )
        extAppItems.append(
            HoverMenuActionItem(
                id: "terminal-prefs",
                title: GotooL10n.text("toolbar.terminal.preferences", defaultValue: "Terminal Preferences…"),
                symbol: "gearshape"
            ) { [weak self] in
                self?.onOpenTerminalPreferences?()
            }
        )

        return HoverActionMenuController(
            sections: [
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.terminal.section.open", defaultValue: "Open Terminal"),
                    items: launchItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.terminal.section.tailscale", defaultValue: "Tailscale Online Servers"),
                    items: tsItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.terminal.section.launchMode", defaultValue: "Default Launch Mode"),
                    items: modeItems
                ),
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.terminal.section.externalApps", defaultValue: "External Terminal Apps"),
                    items: extAppItems
                ),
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
            sections: [
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.viewMode.section", defaultValue: "View Mode"),
                    items: items
                )
            ],
            width: 236,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func makeOverflowMenuController() -> HoverActionMenuController {
        var sections: [HoverMenuActionSection] = []
        let overflowIDs = currentOverflowActionIDs

        if overflowIDs.contains(.layout) {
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
                    title: GotooL10n.text("toolbar.layout.cycleNext", defaultValue: "Cycle Next Pane Layout"),
                    symbol: "arrow.triangle.2.circlepath",
                    shortcut: shortcutDisplay(.cycleLayout)
                ) { [weak self] in
                    self?.layoutCycleClicked()
                }
            )
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.layout", defaultValue: "Pane Layout"),
                    items: layoutItems
                )
            )
        }

        var toolItems: [HoverMenuActionItem] = []
        for action in overflowIDs {
            switch action {
            case .layout, .appearance:
                continue
            case .syncBrowsing:
                if isSyncButtonVisible {
                    toolItems.append(
                        HoverMenuActionItem(
                            id: "overflow-sync",
                            title: GotooL10n.text("toolbar.overflow.syncBrowsing", defaultValue: "Dual-Pane Sync Browsing"),
                            symbol: "arrow.left.arrow.right",
                            shortcut: shortcutDisplay(.toggleSyncBrowsing),
                            isToggledOn: currentSyncBrowsing,
                            showsCheckmark: true
                        ) { [weak self] in
                            self?.onToggleSyncBrowsing?()
                        }
                    )
                }
            case .stash:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-stash",
                        title: GotooL10n.text("toolbar.stash", defaultValue: "File Stash"),
                        symbol: "tray.and.arrow.down",
                        shortcut: currentStashCount > 0 ? nil : shortcutDisplay(.toggleStash),
                        badgeText: currentStashCount > 0 ? "\(currentStashCount)" : nil,
                        isToggledOn: currentStashVisible,
                        showsCheckmark: currentStashVisible
                    ) { [weak self] in
                        self?.onToggleStash?()
                    }
                )
            case .share:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-share",
                        title: GotooL10n.text("toolbar.shareEllipsis", defaultValue: "Share…"),
                        symbol: "square.and.arrow.up",
                        isEnabled: canShareSelection
                    ) { [weak self] in
                        guard let self else { return }
                        self.onShare?(self.overflowBtn)
                    }
                )
            case .airDrop:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-airDrop",
                        title: GotooL10n.text("toolbar.airDropEllipsis", defaultValue: "AirDrop…"),
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.airDrop),
                        isEnabled: currentSelectionState.canAirDropSelection
                    ) { [weak self] in
                        self?.onAirDrop?()
                    }
                )
            case .newFolder:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-newFolder",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.newFolder),
                        isEnabled: currentSelectionState.canCreateFolder
                    ) { [weak self] in
                        self?.onNewFolder?()
                    }
                )
            case .moveToTrash:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-moveToTrash",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.moveToTrash),
                        isEnabled: currentSelectionState.canTrashSelection
                    ) { [weak self] in
                        self?.onMoveToTrash?()
                    }
                )
            case .rename:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-rename",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.rename),
                        isEnabled: currentSelectionState.canRenameSelection
                    ) { [weak self] in
                        self?.onRename?()
                    }
                )
            case .compress:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-compress",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        isEnabled: currentSelectionState.canCompressSelection
                    ) { [weak self] in
                        self?.onCompress?()
                    }
                )
            case .quickLook:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-quickLook",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.quickLook),
                        isEnabled: currentSelectionState.canQuickLookSelection
                    ) { [weak self] in
                        self?.onQuickLook?()
                    }
                )
            case .getInfo:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-getInfo",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.showInfo),
                        isEnabled: currentSelectionState.canGetInfoSelection
                    ) { [weak self] in
                        self?.onGetInfo?()
                    }
                )
            case .connectServer:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-connectServer",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.connectServer)
                    ) { [weak self] in
                        self?.onConnectServer?()
                    }
                )
            case .showHiddenFiles:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-showHiddenFiles",
                        title: action.localizedTitle,
                        symbol: currentSelectionState.showHiddenFiles ? "eye" : "eye.slash",
                        shortcut: shortcutDisplay(.toggleHidden),
                        isToggledOn: currentSelectionState.showHiddenFiles,
                        showsCheckmark: true
                    ) { [weak self] in
                        self?.onToggleHiddenFiles?()
                    }
                )
            case .newTab:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-newTab",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.newTab)
                    ) { [weak self] in
                        self?.onNewTab?()
                    }
                )
            case .flatView:
                toolItems.append(
                    HoverMenuActionItem(
                        id: "overflow-flatView",
                        title: action.localizedTitle,
                        symbol: action.symbolName,
                        shortcut: shortcutDisplay(.toggleFlatView),
                        isToggledOn: currentSelectionState.isFlatViewActive,
                        isEnabled: currentSelectionState.canToggleFlatView,
                        showsCheckmark: true
                    ) { [weak self] in
                        self?.onToggleFlatView?()
                    }
                )
            }
        }
        if !toolItems.isEmpty {
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.overflow.section.tools", defaultValue: "Tools & Panels"),
                    items: toolItems
                )
            )
        }

        if overflowIDs.contains(.appearance) {
            let isDark = AppState.shared.resolvedTheme.isDark
            let settings = AppState.shared.settings
            var themeItems: [HoverMenuActionItem] = [
                HoverMenuActionItem(
                    id: "overflow-toggle-dark",
                    title: isDark
                        ? GotooL10n.text("toolbar.appearance.switchToLight", defaultValue: "Switch to Light Mode")
                        : GotooL10n.text("toolbar.appearance.switchToDark", defaultValue: "Switch to Dark Mode"),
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
                        title: String(
                            format: GotooL10n.text("toolbar.appearance.modeFormat", defaultValue: "Appearance: %@"),
                            mode.localizedTitle
                        ),
                        symbol: "",
                        isToggledOn: settings.appearanceMode == mode,
                        showsCheckmark: true
                    ) { [weak self] in
                        self?.onSelectAppearance?(mode)
                    }
                )
            }
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.appearance.section.mode", defaultValue: "Appearance Mode"),
                    items: themeItems
                )
            )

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
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("toolbar.appearance.section.presets", defaultValue: "Theme Presets"),
                    items: presetItems
                )
            )
        }

        sections.append(
            HoverMenuActionSection(
                items: [
                    HoverMenuActionItem(
                        id: "overflow-customize-toolbar",
                        title: GotooL10n.text("toolbar.context.customize", defaultValue: "Customize Toolbar…"),
                        symbol: "slider.horizontal.3"
                    ) { [weak self] in
                        guard let self else { return }
                        self.onCustomizeToolbar?(self.overflowBtn)
                    }
                ]
            )
        )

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
        didSet {
            guard badgeCount != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var badgeTone: GotooIndicatorTone = .accent {
        didSet {
            guard badgeTone != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var showsIndicatorDot: Bool = false {
        didSet {
            guard showsIndicatorDot != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var indicatorDotTone: GotooIndicatorTone = .success {
        didSet {
            guard indicatorDotTone != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    internal var onAccessibilityNotificationPostedForTesting: ((NSAccessibility.Notification) -> Void)?

    private func notifyBadgeStateChanged() {
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .titleChanged)
        onAccessibilityNotificationPostedForTesting?(.titleChanged)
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
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            GotooTooltipController.shared.hideForFocus(for: self)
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
        let baseLabel =
            GotooAccessibilityHelpers.resolvedLabel(
                title: title ?? "",
                tooltip: customTooltipText,
                explicitLabel: super.accessibilityLabel()
            ) ?? symbolName
        return GotooButtonBadgePresenter.accessibilityLabel(
            baseLabel: baseLabel,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }
    public override func accessibilityHelp() -> String? {
        let baseHelp = GotooAccessibilityHelpers.resolvedHelp(
            tooltip: customTooltipText,
            fallback: super.accessibilityHelp()
        )
        return GotooButtonBadgePresenter.accessibilityHelp(
            baseHelp: baseHelp,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }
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
            GotooButtonBadgePresenter.drawBadge(
                count: badgeCount,
                tone: badgeTone,
                in: bounds,
                baseFont: DesignTokens.fontMicro(9),
                theme: theme,
                haloColor: theme.toolbarBackground.withAlphaComponent(0.90),
                maxDisplayCount: 99,
                minHeight: 13,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: false,
                backingScale: window?.backingScaleFactor ?? 2.0
            )
        } else if showsIndicatorDot && indicatorDotTone != .none {
            GotooButtonBadgePresenter.drawIndicatorDot(
                tone: indicatorDotTone,
                in: bounds,
                theme: theme,
                haloColor: theme.toolbarBackground.withAlphaComponent(0.90),
                baseSize: 7.0,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: false
            )
        }

        drawKeyboardFocusRingIfNeeded()
    }
}
