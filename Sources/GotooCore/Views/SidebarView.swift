import AppKit

/// 左侧边栏（全高 SourceList 分组导航、过滤与拖拽支持）。
@MainActor
public final class SidebarView: NSView, NSTextFieldDelegate {

    public weak var stateOverride: AppState? {
        didSet {
            syncCollapsedSectionsFromSettings(force: true)
        }
    }
    private var windowState: AppState { stateOverride ?? AppState.activeWindowState }

    public var onSelectNode: ((SidebarNode) -> Void)?
    public var onSaveWorkspace: (() -> Void)?
    public var onDeleteWorkspace: ((UUID) -> Void)?
    public var onRunSynclet: ((UUID) -> Void)?
    public var onEditSynclet: ((UUID) -> Void)?
    public var onToggleSyncletSchedulePaused: ((UUID) -> Void)?
    public var onCancelSynclet: ((UUID) -> Void)?
    public var onDeleteSynclet: ((UUID) -> Void)?
    public var onCreateProjectHub: (() -> Void)?
    public var onRenameProjectHub: ((UUID) -> Void)?
    public var onArchiveProjectHub: ((UUID) -> Void)?
    public var onRestoreProjectHub: ((UUID) -> Void)?
    public var onDeleteProjectHub: ((UUID) -> Void)?
    public var onDropToProjectHub: ((UUID, [URL]) -> Void)?
    public var onRemoveBookmark: ((UUID) -> Void)?
    public var onLocateBookmark: ((UUID) -> Void)?
    public var onToggleBookmarkStar: ((UUID) -> Void)?
    public var onAddBookmarkPath: ((URL) -> Void)?
    public var onAddBookmarkPathAtIndex: ((URL, Int?) -> Void)?
    public var onReorderFavorite: ((String, Int) -> Void)?
    public var onSetSectionCollapsed: ((String, Bool) -> Void)?
    public var onSelectHoverPreviewItem: ((URL, Bool) -> Void)?
    public var onCreateBookmarkCollection: (() -> Void)?
    public var onRenameBookmarkCollection: ((UUID) -> Void)?
    public var onDeleteBookmarkCollection: ((UUID) -> Void)?
    public var onAssignBookmarkToCollection: ((UUID, UUID?) -> Void)?
    public var onDropWebURLsToBookmarkCollection: (([URL], UUID?) -> Void)?
    public var onRenameSmartFolder: ((UUID) -> Void)?
    public var onEditSmartFolder: ((UUID) -> Void)?
    public var onDuplicateSmartFolder: ((SmartFolder) -> Void)?
    public var onDeleteSmartFolder: ((UUID) -> Void)?
    public var onConnectServer: ((UUID) -> Void)?
    public var onConnectServerSFTP: ((UUID) -> Void)?
    public var onConnectServerSSH: ((UUID) -> Void)?
    public var onOpenExternalSSHForServer: ((UUID) -> Void)?
    public var onExportServerDroplet: ((UUID) -> Void)?
    public var onConnectSSHConfigHost: ((SSHConfigHostEntry) -> Void)?
    public var onOpenSFTPForSSHConfigHost: ((SSHConfigHostEntry) -> Void)?
    public var onConnectTailscaleNode: ((TailscaleNode, Bool, Bool) -> Void)?
    public var onOpenLocalForTailscaleNode: ((TailscaleNode) -> Void)?
    public var onForceSSHTailscaleNode: ((TailscaleNode, Bool) -> Void)?
    public var onConnectTailscaleSMB: ((TailscaleNode) -> Void)?
    public var onSaveTailscaleAsServer: ((TailscaleNode) -> Void)?
    public var onRefreshTailscale: (() -> Void)?
    public var onOpenTailscaleApp: (() -> Void)?
    public var onOpenTailscaleSettings: (() -> Void)?
    public var onAddServer: (() -> Void)?
    public var onDeleteServer: ((UUID) -> Void)?
    public var onDropFiles: (([URL], SidebarNode, Bool) -> Void)?

    public var onAddCloudDrive: (() -> Void)?
    public var onSelectCloudAccount: ((UUID) -> Void)?
    public var onRefreshCloudQuota: ((UUID) -> Void)?
    public var onReconnectCloudAccount: ((UUID) -> Void)?
    public var onSignOutCloudAccount: ((UUID) -> Void)?
    public var onEjectVolume: ((URL) -> Void)?
    public var onEjectAllAppDiskImages: (() -> Void)?
    public var onSetLocationColor: ((String, String?) -> Void)?
    public var onDropToCloudAccount: ((UUID, [URL]) -> Void)?
    public var onOpenInNewTab: ((SidebarNode) -> Void)?
    public var onShowVolumeInfo: ((URL) -> Void)?
    public var onEmptyTrash: (() -> Void)?
    public var onNavigateRight: (() -> Void)?
    public var onSearch: ((String, SearchScope) -> Void)?
    public var onExitSearch: (() -> Void)?
    public var onSearchFocusChanged: ((Bool) -> Void)?
    public var onSearchScopeChanged: ((SearchScope) -> Void)?
    public var onSearchMatchContentChanged: ((Bool) -> Void)?
    public var onOpenAboutThisMac: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var isResponderInCompositeSearchRegion: ((NSResponder?) -> Bool)?

    public var outlineView: NSOutlineView { outline }
    public private(set) var isOutlineFocused: Bool = false

    private let searchTriggerBtn = GotooPillButton(
        title: "",
        symbol: "magnifyingglass",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("sidebar.search.tooltip", defaultValue: "Search Files"),
        isToggleable: true
    )
    private let addIntegrationBtn = GotooPillButton(
        title: "",
        symbol: "plus",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("sidebar.addIntegration.tooltip", defaultValue: "Add Workspace, Cloud Drive, or Remote Connection")
    )
    private let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 10.5, weight: .medium)
    private let searchField = GotooFocusAwareTextField(frame: .zero)
    private let searchClearBtn = SidebarSearchClearButton(
        symbol: "xmark",
        pointSize: 9.5,
        weight: .semibold,
        tooltip: GotooL10n.text("sidebar.search.closeTooltip", defaultValue: "Close Search (Esc)")
    )
    private let compactSearchClearBtn = SidebarSearchClearButton(
        symbol: "xmark.circle.fill",
        pointSize: 10.5,
        weight: .medium,
        tooltip: GotooL10n.text("sidebar.search.clear", defaultValue: "Clear Search")
    )
    private lazy var compactSearchHost = CompactSearchPopoverHost(
        configuration: CompactSearchPopoverHost.Configuration(
            placement: { [weak self] in
                let sidebarFrameInWindow = self.map { $0.convert($0.bounds, to: nil) } ?? .zero
                return .beside(sidebarFrameInWindow: sidebarFrameInWindow)
            },
            shouldForwardFocus: { [weak self] in
                self?.isCompactRail == true
            },
            prepareQueryForPresentation: { [weak self] in
                guard let self else { return "" }
                let query = self.activeSearchQuery
                if self.searchField.stringValue != query {
                    self.isUpdatingSearchFieldProgrammatically = true
                    self.searchField.isSuppressingResignFocus = true
                    self.searchField.stringValue = query
                    self.searchField.isSuppressingResignFocus = false
                    self.isUpdatingSearchFieldProgrammatically = false
                }
                return query
            },
            onApplyQueryText: { [weak self] query, scope in
                self?.setSearchQueryText(query, scope: scope)
            },
            onSearch: { [weak self] query, scope in
                self?.onSearch?(query, scope)
            },
            onExitSearch: { [weak self] in
                self?.exitSearchFromSidebar()
            },
            onScopeChanged: { [weak self] scope in
                self?.onSearchScopeChanged?(scope)
            },
            onMatchContentChanged: { [weak self] matchContent in
                self?.onSearchMatchContentChanged?(matchContent)
            },
            onFocusChanged: { [weak self] focused in
                self?.onSearchFocusChanged?(focused)
            },
            onRefreshUI: { [weak self] in
                guard let self else { return }
                self.refreshSearchUIState()
                self.needsLayout = true
            }
        )
    )
    private let backdropVisualEffectView = NSVisualEffectView(frame: .zero)
    private let backdropTintView = BackgroundView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let outline = SidebarOutlineView(frame: .zero)
    private let bottomFadeScrim = BottomFadeScrimView(frame: .zero)
    private let macStatusRow = SidebarMacRowView(frame: .zero)

    public private(set) var backdropStyle: SidebarBackdropStyle?
    public private(set) var colorfulSidebarIcons: Bool = false

    private var effectiveSidebarTheme: ResolvedTheme {
        if let style = backdropStyle, style.isMatched {
            return style.surfaceTheme
        }
        return AppState.shared.resolvedTheme
    }

    private var nodes: [SidebarNode] = []
    private var selectedPath: String?
    private var isSuppressingSelectionCallback = false
    private var isApplyingExpandState = false
    private var hasTemporaryFocusSelection = false
    private var isSearchExpanded = false
    public private(set) var isSearchFocused = false
    private var pendingSearchCollapseCheck = false
    public var isInlineSearchExpanded: Bool {
        !usesCompactSearchChrome && !searchContainer.isHidden
    }
    public var hasActiveSearchMarkedText: Bool {
        (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }
    private var isUpdatingSearchFieldProgrammatically = false
    private var lastPlaceholderText: String?
    private var lastPlaceholderFont: NSFont?
    private var lastPlaceholderColor: NSColor?
    private var collapsedSectionIDs: Set<String> = Set(UserSettings.defaultCollapsedSidebarSectionIDs)
    private var lastSyncedCollapsedSectionIDs: [String]?
    private var hoverExpandedSectionID: String?
    private var pendingHoverExpandSectionID: String?
    private var hoverExpandTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private lazy var springLoadingBridge = SpringLoadingBridge<String>(
        resolveTarget: { [weak self] info in
            self?.springLoadingTargetNode(for: info)?.id
        },
        onRefresh: { [weak self] in
            self?.updateSpringLoadingRowHighlights()
        },
        onActivate: { [weak self] targetID in
            guard let self else { return }
            for row in 0..<self.outline.numberOfRows {
                guard let node = self.outline.item(atRow: row) as? SidebarNode, node.id == targetID else { continue }
                if node.kind == .section {
                    self.collapsedSectionIDs.remove(node.id)
                    self.outline.expandItem(node)
                } else {
                    self.activateNode(node)
                }
                break
            }
        }
    )
    private let searchDebouncer = SearchQueryDebouncer()
    internal var searchDebounceInterval: TimeInterval {
        get { searchDebouncer.interval }
        set {
            searchDebouncer.interval = newValue
            compactSearchHost.searchDebounceInterval = newValue
        }
    }
    private var isContextMenuOpen = false
    private var pendingContextMenuRow: Int?
    public private(set) var isCompactRail: Bool = false
    public var activeHoverExpandedSectionID: String? { hoverExpandedSectionID }
    public private(set) var isWindowActive: Bool = true
    private struct PreferredFullWidthCacheKey: Equatable {
        let typographyTier: TypographyTier
        let volumeSpaceDisplay: VolumeSpaceDisplayMode
    }

    private var cachedPreferredFullWidth: (key: PreferredFullWidthCacheKey, width: CGFloat)?
    internal private(set) var preferredFullWidthRecomputeCountForTesting: Int = 0

    public private(set) var typographyTier: TypographyTier = .standard

    // MARK: - Testing Accessors
    internal var isSearchExpandedForTesting: Bool { isSearchExpanded }
    internal var isSearchFocusedForTesting: Bool { isSearchFocused }
    internal var searchContainerForTesting: BackgroundView { searchContainer }
    internal var searchFieldForTesting: GotooFocusAwareTextField { searchField }
    internal var searchIconForTesting: NSView { searchIcon }
    internal var searchClearButtonForTesting: SidebarSearchClearButton { searchClearBtn }
    internal var searchTriggerButtonForTesting: GotooPillButton { searchTriggerBtn }
    internal var macStatusRowForTesting: SidebarMacRowView { macStatusRow }
    internal var scrollViewForTesting: GotooScrollView { scrollView }
    internal var backdropVisualEffectViewForTesting: NSVisualEffectView { backdropVisualEffectView }
    internal var backdropTintViewForTesting: BackgroundView { backdropTintView }
    internal var bottomFadeScrimForTesting: BottomFadeScrimView { bottomFadeScrim }
    internal var effectiveThemeForTesting: ResolvedTheme { effectiveSidebarTheme }
    internal var addIntegrationButtonForTesting: NSView { addIntegrationBtn }
    internal var compactSearchClearButtonForTesting: SidebarSearchClearButton { compactSearchClearBtn }
    internal var compactSearchPopoverForTesting: CompactSearchPopoverController? { compactSearchHost.popover }
    internal var isCompactSearchPopoverShownForTesting: Bool { compactSearchHost.isShown }

    internal func openSearchFromTriggerForTesting() {
        searchTriggerClicked()
    }

    internal func triggerSearchExitForTesting() {
        exitSearchFromSidebar()
    }

    internal func buildAddIntegrationMenuForTesting() -> NSMenu {
        buildAddIntegrationMenu()
    }

    internal func activateFooterIntegration(_ kind: SidebarIntegrationKind, in state: AppState = .shared) {
        state.activateSidebarIntegration(kind)
        switch kind {
        case .workspace:
            onSaveWorkspace?()
        case .cloudDrive:
            onAddCloudDrive?()
        case .remoteServer:
            onAddServer?()
        case .tailscale:
            onOpenTailscaleSettings?()
        }
    }

    private func invalidatePreferredFullWidthCache() {
        cachedPreferredFullWidth = nil
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        invalidatePreferredFullWidthCache()
        let scale = DesignTokens.typography(for: tier)
        searchTriggerBtn.font = DesignTokens.fontMicro(tier == .standard ? 10.5 : scale.sectionSize)
        searchTriggerBtn.needsDisplay = true
        addIntegrationBtn.font = DesignTokens.fontMicro(tier == .standard ? 10.5 : scale.sectionSize)
        addIntegrationBtn.needsDisplay = true
        searchField.font = scale.controlFont
        compactSearchHost.setTypographyTier(tier)
        applyTheme()
    }

    private var displayedNodes: [SidebarNode] {
        isCompactRail ? nodes.filter { !$0.children.isEmpty } : nodes
    }

    private var hasActiveSearch: Bool {
        compactSearchHost.state.hasActiveSearch(effectiveQuery: activeSearchQuery)
    }

    private var hasActiveSidebarFilter: Bool {
        !windowState.sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func syncCollapsedSectionsFromSettings(force: Bool = false) {
        let persisted = windowState.settings.collapsedSidebarSectionIDs
        if force || lastSyncedCollapsedSectionIDs != persisted {
            lastSyncedCollapsedSectionIDs = persisted
            collapsedSectionIDs = Set(persisted)
        }
    }

    private func isReorderableFavoriteNode(_ node: SidebarNode) -> Bool {
        guard AppState.isReorderableFavoriteNode(node),
            let favSection = nodes.first(where: { $0.id == "sec-fav" })
        else {
            return false
        }
        return favSection.children.contains(where: { $0.id == node.id })
    }

    private func clampedFavoriteDropIndex(_ proposedIndex: Int, in favSection: SidebarNode) -> Int {
        let leadingPinnedCount = favSection.children.prefix(while: { AppState.isLeadingPinnedFavoriteNode($0) }).count
        let trailingPinnedCount = favSection.children.reversed().prefix(while: { AppState.isTrailingPinnedFavoriteNode($0) }).count
        let maxInsertIndex = max(leadingPinnedCount, favSection.children.count - trailingPinnedCount)
        if proposedIndex == NSOutlineViewDropOnItemIndex {
            return maxInsertIndex
        }
        return max(leadingPinnedCount, min(maxInsertIndex, proposedIndex))
    }

    private func isSectionCollapsedInCompactRail(_ node: SidebarNode) -> Bool {
        isCompactRail
            && node.kind == .section
            && collapsedSectionIDs.contains(node.id)
            && hoverExpandedSectionID != node.id
    }
    public var headerHeight: CGFloat = DesignTokens.titleToolbarHeight {
        didSet {
            if oldValue != headerHeight {
                needsLayout = true
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        searchTriggerBtn.font = DesignTokens.fontMicro(10.5)
        searchTriggerBtn.compactIconOnly = true
        searchTriggerBtn.symbolPointSize = 10.5
        searchTriggerBtn.cornerRadius = DesignTokens.radiusControl
        searchTriggerBtn.horizontalPadding = 5
        searchTriggerBtn.verticalPadding = 2
        searchTriggerBtn.setAccessibilityLabel(
            GotooL10n.text("sidebar.search.accessibilityLabel", defaultValue: "Search Files")
        )
        searchTriggerBtn.target = self
        searchTriggerBtn.action = #selector(searchTriggerClicked)

        addIntegrationBtn.font = DesignTokens.fontMicro(10.5)
        addIntegrationBtn.compactIconOnly = true
        addIntegrationBtn.symbolPointSize = 10.5
        addIntegrationBtn.cornerRadius = 5
        addIntegrationBtn.horizontalPadding = 5
        addIntegrationBtn.verticalPadding = 2
        addIntegrationBtn.setAccessibilityLabel(
            GotooL10n.text("sidebar.addIntegration.title", defaultValue: "Add Sidebar Integration")
        )
        addIntegrationBtn.target = self
        addIntegrationBtn.action = #selector(addIntegrationClicked)

        searchContainer.cornerRadius = DesignTokens.radiusControl
        searchContainer.borderWidth = DesignTokens.strokeHairline
        searchContainer.isHidden = true

        searchField.font = DesignTokens.typography(for: typographyTier).controlFont
        searchField.delegate = self
        searchField.setAccessibilityLabel(
            GotooL10n.text("sidebar.search.accessibilityLabel", defaultValue: "Search Files")
        )
        searchField.onFocusChanged = { [weak self] focused in
            self?.handleSearchFieldFocusChanged(focused)
        }
        searchDebouncer.onFire = { [weak self] query, scope in
            self?.onSearch?(query, scope)
        }

        searchClearBtn.onClick = { [weak self] in
            self?.exitSearchFromSidebar()
        }
        for v: NSView in [searchIcon, searchField, searchClearBtn] {
            searchContainer.addSubview(v)
        }

        compactSearchClearBtn.isHidden = true
        compactSearchClearBtn.onClick = { [weak self] in
            self?.exitSearchFromSidebar()
        }

        outline.style = .plain
        outline.backgroundColor = .clear
        outline.headerView = nil
        outline.selectionHighlightStyle = .none
        outline.allowsEmptySelection = true
        outline.allowsMultipleSelection = false
        outline.indentationPerLevel = 0
        outline.intercellSpacing = NSSize(width: 0, height: 1)
        outline.floatsGroupRows = false
        outline.isCompactRail = isCompactRail
        outline.dataSource = self
        outline.delegate = self
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.onToggleSection = { [weak self] node in
            self?.toggleSectionExpansion(node)
        }
        outline.onCompactCollapsedSectionClick = { [weak self] node in
            self?.expandSectionForHover(node)
        }
        outline.onHoverRowChanged = { [weak self] row in
            self?.handleCompactHoverRow(row)
        }
        outline.onHoverExited = { [weak self] in
            self?.handleCompactHoverExited()
        }
        outline.onReselectNode = { [weak self] node in
            self?.activateNode(node)
        }
        outline.onActivateEmptySection = { [weak self] node in
            guard let self else { return }
            switch node.id {
            case "sec-ws":
                self.onSaveWorkspace?()
            case "sec-cloud":
                self.onAddCloudDrive?()
            case "sec-srv", "sec-loc":
                self.onAddServer?()
            default:
                break
            }
        }
        outline.onNavigateRight = { [weak self] in
            guard let self else { return }
            self.clearTemporaryFocusSelectionIfNeeded()
            self.onNavigateRight?()
        }
        outline.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isOutlineFocused = focused
            if !focused {
                self.clearTemporaryFocusSelectionIfNeeded()
                self.hideCompactRailFocusTooltip()
            } else if !isCurrentEventMouseClick() {
                self.updateCompactRailFocusTooltip()
            }
            self.refreshRowSelectionAppearance()
        }
        outline.onActivateSelected = { [weak self] in
            guard let self else { return }
            let row = self.outline.selectedRow
            guard row >= 0,
                let node = self.outline.item(atRow: row) as? SidebarNode,
                node.isSelectable
            else { return }
            self.activateNode(node)
        }
        syncCollapsedSectionsFromSettings(force: true)
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.registerForDraggedTypes(FileDragDrop.acceptedBookmarkAndHubDraggedTypes)
        outline.springLoadingDestination = springLoadingBridge
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.onPrepareContextMenuForRow = { [weak self] targetRow in
            guard let self else { return }
            self.pendingContextMenuRow = targetRow
            if let menu = self.outline.menu {
                let node = targetRow >= 0 ? (self.outline.item(atRow: targetRow) as? SidebarNode) : nil
                self.populateContextMenu(menu, for: node)
            }
        }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 40
        column.maxWidth = 10_000
        column.width = DesignTokens.sidebarDefaultWidth
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        scrollView.contentView = clipView
        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        scrollView.configureCompactVerticalScroller(isCompactRail)

        bottomFadeScrim.isHidden = true
        bottomFadeScrim.attach(to: scrollView) { [weak self] in
            guard let self, self.outline.numberOfRows > 0 else { return nil }
            return self.outline.rect(ofRow: self.outline.numberOfRows - 1).maxY + 12
        }
        macStatusRow.onOpenAboutThisMac = { [weak self] in
            self?.onOpenAboutThisMac?()
        }
        backdropVisualEffectView.blendingMode = .withinWindow
        backdropVisualEffectView.state = .active
        backdropVisualEffectView.material = .sidebar
        backdropVisualEffectView.isHidden = true
        backdropTintView.isHidden = true
        backdropTintView.backgroundColor = .clear

        for v: NSView in [
            backdropVisualEffectView,
            backdropTintView,
            scrollView,
            bottomFadeScrim,
            macStatusRow,
            searchTriggerBtn,
            addIntegrationBtn,
            compactSearchClearBtn,
            searchContainer,
        ] {
            addSubview(v)
        }
        applyTheme()
    }

    private let hoverPreviewController = SidebarFavoriteHoverPreviewController()

    public func dismissHoverPreview() {
        hoverPreviewController.dismissImmediately()
    }

    @objc private func handleScrollBoundsChanged(_ notification: Notification) {
        dismissHoverPreview()
    }

    private func activateNode(_ node: SidebarNode) {
        guard node.isSelectable else { return }
        dismissHoverPreview()
        hasTemporaryFocusSelection = false
        selectedPath = node.path
        if let onSelectNode {
            onSelectNode(node)
        } else if node.kind == .cloudAccount, let accID = node.cloudAccountID {
            onSelectCloudAccount?(accID)
        }
    }

    private var activeSearchQuery: String {
        if searchField.currentEditor() != nil {
            return searchField.stringValue
        }
        return compactSearchHost.state.query
    }

    private var usesCompactSearchChrome: Bool {
        isCompactRail || (bounds.width > 0 && bounds.width < DesignTokens.sidebarCompactRailSwitchThreshold)
    }

    @objc private func searchTriggerClicked() {
        if usesCompactSearchChrome {
            compactSearchHost.handleTriggerClick(from: searchTriggerBtn)
        } else {
            focusSearch()
        }
    }

    @objc private func addIntegrationClicked() {
        let menu = buildAddIntegrationMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: addIntegrationBtn.bounds.height + 4), in: addIntegrationBtn)
    }

    private func buildAddIntegrationMenu() -> NSMenu {
        let menu = NSMenu(title: GotooL10n.text("sidebar.addIntegration.title", defaultValue: "Add Sidebar Integration"))
        let entries: [(title: String, symbol: String, action: Selector)] = [
            (
                GotooL10n.text("sidebar.addIntegration.newWorkspace", defaultValue: "New Workspace…"),
                "square.stack.3d.up",
                #selector(footerAddWorkspace)
            ),
            (
                GotooL10n.text("sidebar.addIntegration.addCloudDrive", defaultValue: "Add Cloud Storage…"),
                "icloud.and.arrow.up",
                #selector(footerAddCloudDrive)
            ),
            (
                GotooL10n.text("sidebar.addIntegration.connectServer", defaultValue: "Connect Remote Server…"),
                "server.rack",
                #selector(footerAddRemoteServer)
            ),
            (
                GotooL10n.text("sidebar.addIntegration.configureTailscale", defaultValue: "Configure Tailscale…"),
                "bolt.horizontal.circle",
                #selector(footerAddTailscale)
            ),
        ]
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: "")
            item.target = self
            if let img = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.title) {
                img.isTemplate = true
                item.image = img
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func footerAddWorkspace() {
        activateFooterIntegration(.workspace)
    }

    @objc private func footerAddCloudDrive() {
        activateFooterIntegration(.cloudDrive)
    }

    @objc private func footerAddRemoteServer() {
        activateFooterIntegration(.remoteServer)
    }

    @objc private func footerAddTailscale() {
        activateFooterIntegration(.tailscale)
    }

    public func syncSearchState(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        let previousHubName = compactSearchHost.state.activeProjectHubName
        compactSearchHost.syncSearchState(
            query: query,
            scope: scope,
            isSearching: isSearching,
            matchContent: matchContent,
            hasActiveSmartFolder: hasActiveSmartFolder,
            searchBackend: searchBackend,
            activeProjectHubName: activeProjectHubName
        )

        if searchField.currentEditor() == nil && searchField.stringValue != query {
            isUpdatingSearchFieldProgrammatically = true
            searchField.isSuppressingResignFocus = true
            searchField.stringValue = query
            searchField.isSuppressingResignFocus = false
            isUpdatingSearchFieldProgrammatically = false
        }

        if !usesCompactSearchChrome {
            if hasActiveSearch {
                isSearchExpanded = true
            } else if !isSearchFocused && !isWithinCompositeSearchRegion(window?.firstResponder) {
                isSearchExpanded = false
            }
        }

        syncSearchContainerVisibility()
        if previousHubName != compactSearchHost.state.activeProjectHubName {
            updateSearchPlaceholder(forFieldWidth: searchField.bounds.width, force: true)
        }
        refreshSearchUIState()
        needsLayout = true
    }

    public func syncSearchState(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        isRemotePane: Bool
    ) {
        syncSearchState(
            query: query,
            scope: scope,
            isSearching: isSearching,
            matchContent: matchContent,
            hasActiveSmartFolder: hasActiveSmartFolder,
            searchBackend: isRemotePane ? .remote : .local
        )
    }

    public func setSearchQueryText(_ text: String, scope: SearchScope? = nil) {
        searchDebouncer.cancel()
        compactSearchHost.setSearchQueryText(text, scope: scope)
        isUpdatingSearchFieldProgrammatically = true
        searchField.isSuppressingResignFocus = true
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        searchField.isSuppressingResignFocus = false
        isUpdatingSearchFieldProgrammatically = false

        if !usesCompactSearchChrome && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isSearchExpanded = true
        }
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
    }

    public func isResponderInsideSearchContainer(_ responder: NSResponder?) -> Bool {
        guard !usesCompactSearchChrome, !searchContainer.isHidden else { return false }
        if responder === searchField || responder === searchField.currentEditor() {
            return true
        }
        guard let view = responder as? NSView else { return false }
        return view === searchContainer || view.isDescendant(of: searchContainer)
    }

    private func isWithinCompositeSearchRegion(_ responder: NSResponder?) -> Bool {
        if isResponderInsideSearchContainer(responder) {
            return true
        }
        return isResponderInCompositeSearchRegion?(responder) ?? false
    }

    private func syncSearchContainerVisibility(notifyIfChanged: Bool = true) {
        let wasContainerHidden = searchContainer.isHidden
        let wasTriggerHidden = searchTriggerBtn.isHidden
        if usesCompactSearchChrome {
            searchContainer.isHidden = true
            searchIcon.isHidden = true
            searchTriggerBtn.isHidden = false
        } else {
            let showSearch = isSearchExpanded || isSearchFocused || hasActiveSearch
            searchTriggerBtn.isHidden = showSearch
            addIntegrationBtn.isHidden = showSearch
            searchContainer.isHidden = !showSearch
            searchIcon.isHidden = !showSearch
        }
        if notifyIfChanged && (wasContainerHidden != searchContainer.isHidden || wasTriggerHidden != searchTriggerBtn.isHidden) {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    public func collapseEmptyInlineSearchIfNeeded() {
        pendingSearchCollapseCheck = false
        guard !usesCompactSearchChrome else { return }
        guard isSearchExpanded, !hasActiveSearch else { return }
        if isSearchFocused || isWithinCompositeSearchRegion(window?.firstResponder) {
            return
        }
        isSearchExpanded = false
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
    }

    public func focusSearch() {
        guard !usesCompactSearchChrome else {
            compactSearchHost.present(from: searchTriggerBtn)
            return
        }
        pendingSearchCollapseCheck = false
        isSearchExpanded = true
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let win = window {
            if win.firstResponder === searchField || win.firstResponder === searchField.currentEditor() {
                if !searchField.stringValue.isEmpty {
                    searchField.currentEditor()?.selectAll(nil)
                }
                handleSearchFieldFocusChanged(true)
            } else if win.makeFirstResponder(searchField) {
                if !searchField.stringValue.isEmpty {
                    searchField.currentEditor()?.selectAll(nil)
                }
                handleSearchFieldFocusChanged(true)
            }
        }
        searchField.recenterEditorIfNeeded()
    }

    public func resignSearchFocusIfNeeded() {
        compactSearchHost.dismissIfShown(reason: .hostWindowEvent)
        let responderInSearchContainer = isResponderInsideSearchContainer(window?.firstResponder)
        let shouldCollapseEmpty = !usesCompactSearchChrome && isSearchExpanded && !hasActiveSearch
        guard isSearchFocused || responderInSearchContainer || shouldCollapseEmpty else { return }
        searchDebouncer.cancel()
        pendingSearchCollapseCheck = false
        isSearchFocused = false
        if !hasActiveSearch {
            isSearchExpanded = false
        }
        if let win = window, responderInSearchContainer {
            win.makeFirstResponder(nil)
        }
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
    }

    public func dismissCompactSearchPopoverIfNeeded() {
        compactSearchHost.dismissIfShown(reason: .hostWindowEvent)
    }

    private func exitSearchFromSidebar() {
        searchDebouncer.cancel()
        isUpdatingSearchFieldProgrammatically = true
        searchField.isSuppressingResignFocus = true
        searchField.stringValue = ""
        searchField.isSuppressingResignFocus = false
        isUpdatingSearchFieldProgrammatically = false
        pendingSearchCollapseCheck = false
        isSearchExpanded = false
        isSearchFocused = false
        compactSearchHost.clearForExit()
        if let win = window, isResponderInsideSearchContainer(win.firstResponder) {
            win.makeFirstResponder(nil)
        }
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
        if let onExitSearch {
            onExitSearch()
        } else {
            onSearch?("", compactSearchHost.state.scope)
        }
    }

    private func handleSearchFieldFocusChanged(_ focused: Bool) {
        if !focused {
            searchDebouncer.flush()
        } else {
            pendingSearchCollapseCheck = false
        }
        let didChange = (isSearchFocused != focused)
        isSearchFocused = focused
        if !focused && !usesCompactSearchChrome && isSearchExpanded && !hasActiveSearch {
            pendingSearchCollapseCheck = true
            DispatchQueue.main.async { [weak self] in
                self?.collapseEmptyInlineSearchIfNeeded()
            }
        }
        refreshSearchUIState()
        needsLayout = true
        if didChange {
            onSearchFocusChanged?(focused)
        }
    }

    private func refreshSearchUIState() {
        let theme = AppState.shared.resolvedTheme
        let query = activeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = hasActiveSearch

        searchIcon.tintColor = active ? theme.accent : theme.inkTertiary

        let focusSC = AppState.shared.binding(for: .focusSearch).displayString
        let syntaxBase = GotooL10n.text("sidebar.search.syntaxTooltip", defaultValue: "Supports ext: kind: -exclude")
        searchField.toolTip = focusSC.isEmpty ? syntaxBase : "\(syntaxBase) (\(focusSC))"

        if active {
            searchClearBtn.symbolName = "xmark.circle.fill"
            searchClearBtn.symbolPointSize = 11
            searchClearBtn.symbolWeight = .medium
            searchClearBtn.toolTip = GotooL10n.text("sidebar.search.clearTooltip", defaultValue: "Clear Search (Esc)")
        } else {
            searchClearBtn.symbolName = "xmark"
            searchClearBtn.symbolPointSize = 9.5
            searchClearBtn.symbolWeight = .semibold
            searchClearBtn.toolTip = GotooL10n.text("sidebar.search.closeTooltip", defaultValue: "Close Search (Esc)")
        }
        searchClearBtn.needsDisplay = true

        let baseTooltip: String
        if let hubName = compactSearchHost.state.activeProjectHubName, !hubName.isEmpty {
            baseTooltip = String(
                format: GotooL10n.text("sidebar.search.tooltipInHubFormat", defaultValue: "Search in %@"),
                hubName
            )
        } else {
            baseTooltip = GotooL10n.text("sidebar.search.tooltip", defaultValue: "Search Files")
        }
        if usesCompactSearchChrome {
            searchTriggerBtn.isToggledOn = active || compactSearchHost.isShown
            if !query.isEmpty {
                let activeFmt = GotooL10n.text("sidebar.search.activeTooltip", defaultValue: "Searching: \"%@\" · Click to edit")
                searchTriggerBtn.toolTip = String(format: activeFmt, query)
            } else {
                searchTriggerBtn.toolTip = GotooTooltipController.tooltipText(baseTooltip, action: .focusSearch)
            }
            compactSearchClearBtn.isHidden = !active
            compactSearchClearBtn.needsDisplay = true
        } else {
            searchTriggerBtn.isToggledOn = active
            searchTriggerBtn.toolTip = GotooTooltipController.tooltipText(baseTooltip, action: .focusSearch)
            compactSearchClearBtn.isHidden = true
        }
        searchTriggerBtn.needsDisplay = true
        updateSearchContainerAppearance(theme: theme)
    }

    private func updateSearchPlaceholder(forFieldWidth fieldW: CGFloat, force: Bool = false) {
        if !force && searchField.currentEditor() != nil && lastPlaceholderText != nil {
            return
        }
        let theme = AppState.shared.resolvedTheme
        let searchFont = DesignTokens.typography(for: typographyTier).controlFont
        let text: String
        if let hubName = compactSearchHost.state.activeProjectHubName, !hubName.isEmpty {
            text = String(
                format: GotooL10n.text("sidebar.search.placeholderInHubFormat", defaultValue: "Search in %@…"),
                hubName
            )
        } else {
            text =
                fieldW >= 132
                ? GotooL10n.text("sidebar.search.placeholderLong", defaultValue: "Search files… (ext: kind: -exclude)")
                : GotooL10n.text("sidebar.search.placeholderShort", defaultValue: "Search files…")
        }
        let color = theme.inkTertiary
        if !force,
            lastPlaceholderText == text,
            lastPlaceholderFont == searchFont,
            lastPlaceholderColor == color
        {
            return
        }
        lastPlaceholderText = text
        lastPlaceholderFont = searchFont
        lastPlaceholderColor = color
        searchField.isSuppressingResignFocus = true
        searchField.setTruncatedPlaceholder(text, font: searchFont, color: color)
        searchField.isSuppressingResignFocus = false
    }

    public func setWindowActive(_ active: Bool) {
        guard isWindowActive != active else { return }
        isWindowActive = active
        if let matchedStyle = backdropStyle, matchedStyle.isMatched {
            backdropVisualEffectView.state = active ? .active : .inactive
            layer?.backgroundColor = NSColor.clear.cgColor
            bottomFadeScrim.baseColor = matchedStyle.bottomFadeScrimColor
        } else {
            let theme = AppState.shared.resolvedTheme
            let bg = active ? theme.sidebarBackground : theme.sidebarBackgroundInactive
            layer?.backgroundColor = bg.cgColor
            bottomFadeScrim.baseColor = bg
        }
        refreshRowSelectionAppearance()
    }

    @discardableResult
    public func focusOutline() -> Bool {
        guard !isHidden, let win = window else { return false }
        if win.firstResponder !== outline {
            win.makeFirstResponder(outline)
        }
        guard win.firstResponder === outline else { return false }
        isOutlineFocused = true
        if outline.selectedRow < 0, let anchorRow = bestAnchorSelectableRow() {
            isSuppressingSelectionCallback = true
            outline.selectRowIndexes(IndexSet(integer: anchorRow), byExtendingSelection: false)
            isSuppressingSelectionCallback = false
            hasTemporaryFocusSelection = true
            outline.scrollRowToVisible(anchorRow)
        } else if outline.selectedRow >= 0 {
            outline.scrollRowToVisible(outline.selectedRow)
        }
        refreshRowSelectionAppearance()
        return true
    }

    public func refreshFocusAppearance() {
        refreshRowSelectionAppearance()
    }

    public func refreshShortcutTooltips() {
        isSuppressingSelectionCallback = true
        outline.reloadData()
        expandAllSections()
        if let selectedPath {
            highlightMatching(path: selectedPath)
        }
        isSuppressingSelectionCallback = false
        refreshSearchUIState()
    }

    private func clearTemporaryFocusSelectionIfNeeded() {
        guard hasTemporaryFocusSelection else { return }
        hasTemporaryFocusSelection = false
        if let selectedPath {
            highlightMatching(path: selectedPath)
        } else {
            isSuppressingSelectionCallback = true
            if outline.selectedRow >= 0 {
                outline.deselectAll(nil)
            }
            isSuppressingSelectionCallback = false
            refreshRowSelectionAppearance()
        }
    }

    private func bestAnchorSelectableRow() -> Int? {
        if let selectedPath {
            let isVirtual =
                selectedPath.hasPrefix("\(CloudLocationURL.scheme)://")
                || selectedPath.hasPrefix("\(BookmarksLocationURL.scheme)://")
            let target = isVirtual ? selectedPath : URL(fileURLWithPath: selectedPath).standardizedFileURL.path
            var bestRow: Int?
            var bestLen = -1
            for row in 0..<outline.numberOfRows {
                guard let node = outline.item(atRow: row) as? SidebarNode,
                    node.isSelectable,
                    let p = node.path
                else { continue }
                let candidate =
                    (p.hasPrefix("\(CloudLocationURL.scheme)://") || p.hasPrefix("\(BookmarksLocationURL.scheme)://"))
                    ? p
                    : URL(fileURLWithPath: p).standardizedFileURL.path
                let matchesExact = (candidate == target)
                let matchesPrefix =
                    candidate == "/"
                    ? target.hasPrefix("/")
                    : target.hasPrefix(candidate + "/")
                if (matchesExact || matchesPrefix), candidate.count > bestLen {
                    bestLen = candidate.count
                    bestRow = row
                }
            }
            if let bestRow {
                return bestRow
            }
        }
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode, node.isSelectable {
                return row
            }
        }
        return nil
    }

    public func applyBackdropStyle(_ style: SidebarBackdropStyle?, colorfulIcons: Bool? = nil) {
        backdropStyle = style
        if let colorfulIcons {
            colorfulSidebarIcons = colorfulIcons
        }
        applyTheme()
    }

    public func setColorfulSidebarIcons(_ enabled: Bool) {
        guard colorfulSidebarIcons != enabled else { return }
        colorfulSidebarIcons = enabled
        applyTheme()
    }

    public func applyTheme() {
        let baseTheme = AppState.shared.resolvedTheme
        let matchedStyle = (backdropStyle?.isMatched == true) ? backdropStyle : nil
        let theme = matchedStyle?.surfaceTheme ?? baseTheme

        if let matchedStyle {
            backdropVisualEffectView.isHidden = false
            backdropVisualEffectView.material = matchedStyle.visualEffectMaterial
            backdropVisualEffectView.appearance = NSAppearance(named: matchedStyle.visualEffectAppearanceName)
            backdropVisualEffectView.state = isWindowActive ? .active : .inactive
            backdropTintView.isHidden = false
            backdropTintView.backgroundColor = matchedStyle.tintColor
            layer?.backgroundColor = NSColor.clear.cgColor
            bottomFadeScrim.baseColor = matchedStyle.bottomFadeScrimColor
        } else {
            backdropVisualEffectView.isHidden = true
            backdropTintView.isHidden = true
            backdropTintView.backgroundColor = .clear
            let bg = isWindowActive ? baseTheme.sidebarBackground : baseTheme.sidebarBackgroundInactive
            layer?.backgroundColor = bg.cgColor
            bottomFadeScrim.baseColor = bg
        }

        let scale = DesignTokens.typography(for: typographyTier)
        searchField.font = scale.controlFont
        searchField.textColor = theme.inkPrimary
        searchField.recenterEditorIfNeeded()
        updateSearchPlaceholder(forFieldWidth: max(80, searchField.bounds.width), force: true)
        searchTriggerBtn.applyTheme(theme)
        addIntegrationBtn.applyTheme(theme)
        hoverPreviewController.applyTheme(theme)
        macStatusRow.typographyTier = typographyTier
        macStatusRow.applyTheme(theme)
        compactSearchHost.applyThemeAndRefreshFonts()
        refreshSearchUIState()
        scrollView.applyThemeToScrollers()
        outline.rowHeight = AppState.shared.settings.density.scaledSidebarRowHeight(for: typographyTier)
        if outline.numberOfRows > 0 {
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
        }
        outline.reloadData()
        expandAllSections()
        bottomFadeScrim.refreshVisibility()
        needsLayout = true
        needsDisplay = true
    }

    private func updateSearchContainerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isSearchFocused {
            searchContainer.backgroundColor = theme.surfaceRaised
            searchContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            searchContainer.borderWidth = 1.5
        } else if hasActiveSearch {
            searchContainer.backgroundColor = theme.controlBg
            searchContainer.borderColor = theme.accent.withAlphaComponent(0.35)
            searchContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        } else {
            searchContainer.backgroundColor = theme.controlBg
            searchContainer.borderColor = theme.hairline
            searchContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).y >= bounds.height - headerHeight {
            return
        }
        super.rightMouseDown(with: event)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        if pt.y >= bounds.height - headerHeight {
            return nil
        }
        if scrollView.frame.contains(pt), let menu = outline.menu {
            let outlinePt = outline.convert(event.locationInWindow, from: nil)
            let targetRow = outline.bounds.contains(outlinePt) ? outline.row(at: outlinePt) : -1
            pendingContextMenuRow = targetRow
            let node = targetRow >= 0 ? (outline.item(atRow: targetRow) as? SidebarNode) : nil
            populateContextMenu(menu, for: node)
            return menu
        }
        return super.menu(for: event)
    }

    public func setCompactRail(_ compact: Bool) {
        guard isCompactRail != compact else { return }
        let wasPopoverOpen = compactSearchHost.isShown
        let wasInlineFocused = isResponderInsideSearchContainer(window?.firstResponder)

        isCompactRail = compact
        outline.isCompactRail = compact
        dismissHoverPreview()
        cancelHoverTimers()
        hoverExpandedSectionID = nil
        pendingHoverExpandSectionID = nil
        scrollView.configureCompactVerticalScroller(compact)

        if compact {
            if wasInlineFocused {
                window?.makeFirstResponder(outline)
            }
            pendingSearchCollapseCheck = false
            isSearchExpanded = false
            isSearchFocused = false
        } else {
            hideCompactRailFocusTooltip()
            if wasPopoverOpen {
                compactSearchHost.closePopover()
            }
            let currentQuery = compactSearchHost.state.query
            if searchField.currentEditor() == nil && searchField.stringValue != currentQuery {
                isUpdatingSearchFieldProgrammatically = true
                searchField.isSuppressingResignFocus = true
                searchField.stringValue = currentQuery
                searchField.isSuppressingResignFocus = false
                isUpdatingSearchFieldProgrammatically = false
            }
            if wasPopoverOpen || hasActiveSearch {
                isSearchExpanded = true
            }
        }

        isSuppressingSelectionCallback = true
        outline.reloadData()
        expandAllSections()
        isSuppressingSelectionCallback = false
        if let selectedPath {
            highlightMatching(path: selectedPath)
        }
        syncSearchContainerVisibility()
        refreshSearchUIState()
        needsLayout = true
        layoutSubtreeIfNeeded()

        if !compact && wasPopoverOpen {
            window?.makeFirstResponder(searchField)
            if !searchField.stringValue.isEmpty, let editor = searchField.currentEditor() as? NSTextView {
                editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
            }
            searchField.recenterEditorIfNeeded()
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        compactSearchHost.handleViewWillMove(toWindow: newWindow)
        if newWindow == nil {
            macStatusRow.dismissSummaryPopover()
            cancelHoverTimers()
            pendingHoverExpandSectionID = nil
            if hoverExpandedSectionID != nil {
                collapseHoverExpandedSection()
            }
        }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        compactSearchHost.handleViewDidHide()
        macStatusRow.dismissSummaryPopover()
    }

    public func updateMacSummary(_ summary: SidebarMacSummary) {
        macStatusRow.applySummary(summary)
    }

    public func setAboutMacSelected(_ selected: Bool) {
        macStatusRow.isSelectedLocation = selected
    }

    public override func layout() {
        super.layout()
        backdropVisualEffectView.frame = bounds
        backdropTintView.frame = bounds
        let h = bounds.height
        let w = bounds.width
        let headerH = headerHeight
        let footerH = DesignTokens.scaledStatusBarHeight + 2
        let target = max(DesignTokens.minPointerTarget, min(footerH - 4, ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale)))
        let btnY = floor((footerH - target) / 2)

        if pendingSearchCollapseCheck && isResponderInCompositeSearchRegion == nil {
            collapseEmptyInlineSearchIfNeeded()
        }

        if usesCompactSearchChrome {
            searchContainer.isHidden = true
            let active = hasActiveSearch
            let trigW = target
            searchTriggerBtn.isHidden = false
            searchTriggerBtn.compactIconOnly = true
            searchTriggerBtn.horizontalPadding = 5
            searchTriggerBtn.isToggledOn = active || compactSearchHost.isShown

            if active {
                let clearW = target
                let gap: CGFloat = 4
                let totalW = trigW + gap + clearW
                let startX = floor((w - totalW) / 2)
                searchTriggerBtn.frame = NSRect(x: startX, y: btnY, width: trigW, height: target)
                compactSearchClearBtn.isHidden = false
                compactSearchClearBtn.frame = NSRect(x: startX + trigW + gap, y: btnY, width: clearW, height: target)
                addIntegrationBtn.isHidden = true
                addIntegrationBtn.frame = .zero
            } else {
                compactSearchClearBtn.isHidden = true
                compactSearchClearBtn.frame = .zero
                let gap: CGFloat = 4
                if w >= trigW + gap + target + 4 {
                    let totalW = trigW + gap + target
                    let startX = floor((w - totalW) / 2)
                    searchTriggerBtn.frame = NSRect(x: startX, y: btnY, width: trigW, height: target)
                    addIntegrationBtn.isHidden = false
                    addIntegrationBtn.frame = NSRect(x: startX + trigW + gap, y: btnY, width: target, height: target)
                } else {
                    searchTriggerBtn.frame = NSRect(x: floor((w - trigW) / 2), y: btnY, width: trigW, height: target)
                    addIntegrationBtn.isHidden = true
                    addIntegrationBtn.frame = .zero
                }
            }
        } else {
            compactSearchClearBtn.isHidden = true
            compactSearchClearBtn.frame = .zero

            let showSearch = isSearchExpanded || isSearchFocused || hasActiveSearch
            syncSearchContainerVisibility()

            if showSearch {
                addIntegrationBtn.frame = .zero
                let pad = DesignTokens.sidebarPillInset
                let boxH = target
                let by: CGFloat = floor((footerH - boxH) / 2)
                let boxW = max(80, w - pad * 2)
                searchContainer.cornerRadius = DesignTokens.radiusControl
                searchContainer.frame = NSRect(x: pad, y: by, width: boxW, height: boxH)
                searchIcon.frame = NSRect(x: 7, y: 0, width: 13, height: boxH)
                searchClearBtn.frame = NSRect(x: boxW - target, y: floor((boxH - target) / 2), width: target, height: target)

                let fieldRight = searchClearBtn.frame.minX - 3
                let fieldW = max(36, fieldRight - 24)
                let targetFieldFrame = NSRect(x: 24, y: 0, width: fieldW, height: boxH)
                if searchField.frame != targetFieldFrame {
                    searchField.frame = targetFieldFrame
                }
                updateSearchPlaceholder(forFieldWidth: fieldW)
                searchField.recenterEditorIfNeeded()
            } else {
                searchTriggerBtn.compactIconOnly = true
                searchTriggerBtn.horizontalPadding = 5
                searchTriggerBtn.isToggledOn = false
                let pad = DesignTokens.sidebarPillInset
                searchTriggerBtn.frame = NSRect(x: pad, y: btnY, width: target, height: target)
                addIntegrationBtn.compactIconOnly = true
                addIntegrationBtn.horizontalPadding = 5
                addIntegrationBtn.frame = NSRect(x: max(pad + target + 4, w - pad - target), y: btnY, width: target, height: target)
            }
        }

        let macRowCompact = usesCompactSearchChrome
        macStatusRow.isCompactMode = macRowCompact
        let macRowH = macStatusRow.preferredHeight
        let macRowY = footerH + 2
        let macRowPadX: CGFloat = macRowCompact ? 4 : DesignTokens.sidebarPillInset
        macStatusRow.frame = NSRect(
            x: macRowPadX,
            y: macRowY,
            width: max(24, w - macRowPadX * 2),
            height: macRowH
        )
        macStatusRow.needsLayout = true
        macStatusRow.layoutSubtreeIfNeeded()

        let scrollBottom = macRowY + macRowH + 4
        let scrollFrame = NSRect(x: 0, y: scrollBottom, width: w, height: max(40, h - headerH - scrollBottom))
        scrollView.frame = scrollFrame
        scrollView.layoutSubtreeIfNeeded()
        bottomFadeScrim.frame = NSRect(x: 0, y: scrollBottom, width: w, height: min(24, scrollView.frame.height))

        let contentW = max(isCompactRail ? 44 : 80, floor(scrollView.contentSize.width))
        if let col = outline.tableColumns.first {
            col.minWidth = 40
            col.maxWidth = 10_000
            col.width = contentW
        }
        outline.setFrameSize(NSSize(width: contentW, height: max(outline.frame.height, scrollView.contentSize.height)))
        for row in 0..<outline.numberOfRows {
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                if abs(cell.frame.width - contentW) > 0.5 || cell.frame.origin.x != 0 {
                    cell.frame = NSRect(x: 0, y: cell.frame.origin.y, width: contentW, height: cell.frame.height)
                }
                cell.needsLayout = true
                cell.layoutSubtreeIfNeeded()
            }
            if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                rv.isCompactRail = isCompactRail
                rv.needsDisplay = true
            }
        }
        bottomFadeScrim.refreshVisibility()
    }

    public func toggleSectionExpansion(_ node: SidebarNode) {
        guard node.kind == .section || (node.kind == .serverGroup && !node.children.isEmpty) else { return }
        if outline.isItemExpanded(node) {
            outline.collapseItem(node)
        } else {
            outline.expandItem(node)
        }
    }

    private func cancelHoverTimers() {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
    }

    private func sectionNode(forRow row: Int) -> SidebarNode? {
        guard row >= 0, row < outline.numberOfRows,
            var node = outline.item(atRow: row) as? SidebarNode
        else {
            return nil
        }
        while node.kind != .section {
            guard let parent = outline.parent(forItem: node) as? SidebarNode else {
                return nil
            }
            node = parent
        }
        return node
    }

    public func handleCompactHoverRow(_ row: Int, immediate: Bool = false) {
        guard isCompactRail else { return }
        guard row >= 0,
            row < outline.numberOfRows,
            let node = outline.item(atRow: row) as? SidebarNode
        else {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            pendingHoverExpandSectionID = nil
            if hoverExpandedSectionID != nil {
                scheduleHoverCollapse(immediate: immediate)
            }
            return
        }

        if let activeID = hoverExpandedSectionID,
            sectionNode(forRow: row)?.id == activeID
        {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            pendingHoverExpandSectionID = nil
            return
        }

        if node.kind == .section,
            !node.children.isEmpty,
            !outline.isItemExpanded(node)
        {
            if hoverExpandedSectionID != nil {
                scheduleHoverCollapse(immediate: immediate)
            }
            scheduleHoverExpand(for: node, immediate: immediate)
            return
        }

        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        pendingHoverExpandSectionID = nil
        if hoverExpandedSectionID != nil {
            scheduleHoverCollapse(immediate: immediate)
        }
    }

    public func handleCompactHoverExited(immediate: Bool = false) {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        pendingHoverExpandSectionID = nil
        guard isCompactRail, hoverExpandedSectionID != nil else { return }
        scheduleHoverCollapse(immediate: immediate)
    }

    private func scheduleHoverExpand(for section: SidebarNode, immediate: Bool) {
        if immediate || AppState.shared.settings.motionSpeed == .off {
            expandSectionForHover(section)
            return
        }
        if pendingHoverExpandSectionID == section.id, hoverExpandTask != nil {
            return
        }
        hoverExpandTask?.cancel()
        pendingHoverExpandSectionID = section.id
        hoverExpandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            self.hoverExpandTask = nil
            guard self.isCompactRail, self.pendingHoverExpandSectionID == section.id else { return }
            self.pendingHoverExpandSectionID = nil
            self.expandSectionForHover(section)
        }
    }

    private func scheduleHoverCollapse(immediate: Bool) {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        guard hoverExpandedSectionID != nil else { return }
        if immediate || AppState.shared.settings.motionSpeed == .off {
            if !isContextMenuOpen {
                collapseHoverExpandedSection()
            }
            return
        }
        hoverCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.hoverCollapseTask = nil
            guard self.isCompactRail, !self.isContextMenuOpen, let expandedID = self.hoverExpandedSectionID else { return }
            if let win = self.window {
                let ptInOutline = self.outline.convert(win.mouseLocationOutsideOfEventStream, from: nil)
                if self.outline.bounds.contains(ptInOutline) {
                    let r = self.outline.row(at: ptInOutline)
                    if r >= 0, self.sectionNode(forRow: r)?.id == expandedID {
                        return
                    }
                }
            }
            self.collapseHoverExpandedSection()
        }
    }

    private func expandSectionForHover(_ section: SidebarNode) {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        pendingHoverExpandSectionID = nil

        guard isCompactRail, section.kind == .section, !section.children.isEmpty else { return }

        if let prevID = hoverExpandedSectionID, prevID != section.id {
            collapseHoverExpandedSection()
        }

        GotooTooltipController.shared.hide(immediately: true)
        hoverExpandedSectionID = section.id
        let row = outline.row(forItem: section)
        guard row >= 0 else { return }

        if outline.hoveredRow == row {
            outline.clearHover()
        }

        isApplyingExpandState = true
        outline.beginUpdates()
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        outline.expandItem(section)
        outline.endUpdates()
        isApplyingExpandState = false

        let isFirst = (displayedNodes.first?.id == section.id)
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
            cell.configure(
                node: section,
                selected: outline.isRowSelected(row),
                isFirstSection: isFirst,
                isExpanded: true,
                isCompactRail: isCompactRail,
                colorfulIcons: colorfulSidebarIcons,
                themeOverride: effectiveSidebarTheme
            )
        }
        if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
            rv.isCompactRail = isCompactRail
            rv.isFirstSectionRow = isFirst
            rv.isSectionExpanded = true
            rv.hasSectionChildren = !section.children.isEmpty
            rv.isActionableEmptySection = false
            rv.isHovered = false
            rv.needsDisplay = true
        }
        bottomFadeScrim.refreshVisibility()
    }

    private func collapseHoverExpandedSection() {
        guard let expandedID = hoverExpandedSectionID else { return }
        hoverExpandedSectionID = nil
        guard let section = displayedNodes.first(where: { $0.id == expandedID }) else { return }
        let row = outline.row(forItem: section)
        guard row >= 0 else { return }

        isApplyingExpandState = true
        outline.beginUpdates()
        outline.collapseItem(section)
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        outline.endUpdates()
        isApplyingExpandState = false

        let isFirst = (displayedNodes.first?.id == section.id)
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
            cell.configure(
                node: section,
                selected: outline.isRowSelected(row),
                isFirstSection: isFirst,
                isExpanded: false,
                isCompactRail: isCompactRail,
                colorfulIcons: colorfulSidebarIcons,
                themeOverride: effectiveSidebarTheme
            )
        }
        if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
            rv.isCompactRail = isCompactRail
            rv.isFirstSectionRow = isFirst
            rv.isSectionExpanded = false
            rv.hasSectionChildren = !section.children.isEmpty
            rv.isActionableEmptySection = false
            rv.isHovered = false
            rv.needsDisplay = true
        }
        bottomFadeScrim.refreshVisibility()
    }

    public func setNodes(_ newNodes: [SidebarNode]) {
        setNodesCallCountForTesting += 1
        isSuppressingSelectionCallback = true
        defer { isSuppressingSelectionCallback = false }
        nodes = newNodes
        syncCollapsedSectionsFromSettings()
        invalidatePreferredFullWidthCache()
        if let hoverID = hoverExpandedSectionID,
            !newNodes.contains(where: { $0.id == hoverID && !$0.children.isEmpty })
        {
            hoverExpandedSectionID = nil
        }
        if let pendingID = pendingHoverExpandSectionID,
            !newNodes.contains(where: { $0.id == pendingID && !$0.children.isEmpty })
        {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            pendingHoverExpandSectionID = nil
        }
        outline.reloadData()
        expandAllSections()
        if let selectedPath {
            highlightMatching(path: selectedPath)
        }
        refreshSearchUIState()
        bottomFadeScrim.refreshVisibility()
        needsLayout = true
    }

    internal private(set) var setNodesCallCountForTesting: Int = 0
    internal private(set) var syncletProgressUpdateCountForTesting: Int = 0

    /// Updates the progress subtitle of matching Synclet row(s) in place without calling `outline.reloadData()`
    /// or invalidating `cachedPreferredFullWidth`.
    public func updateSyncletProgress(presetID: UUID, text: String?) {
        syncletProgressUpdateCountForTesting += 1
        let resolvedText = text ?? GotooL10n.text("synclet.status.syncing", defaultValue: "Syncing…")
        func updateMatchingNodes(in list: [SidebarNode]) {
            for node in list {
                if node.kind == .synclet && node.syncPresetID == presetID {
                    node.subtitle = resolvedText
                }
                if !node.children.isEmpty {
                    updateMatchingNodes(in: node.children)
                }
            }
        }
        updateMatchingNodes(in: nodes)

        let rowCount = outline.numberOfRows
        guard rowCount > 0 else { return }
        for row in 0..<rowCount {
            guard let node = outline.item(atRow: row) as? SidebarNode,
                node.kind == .synclet,
                node.syncPresetID == presetID
            else { continue }
            node.subtitle = resolvedText
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                cell.updateSubtitleText(resolvedText)
            }
        }
    }

    public func preferredFullWidth() -> CGFloat {
        guard !nodes.isEmpty else {
            return DesignTokens.sidebarDefaultWidth
        }
        let state = windowState
        let spaceMode = state.settings.volumeSpaceDisplay
        let cacheKey = PreferredFullWidthCacheKey(
            typographyTier: typographyTier,
            volumeSpaceDisplay: spaceMode
        )
        if let cached = cachedPreferredFullWidth, cached.key == cacheKey {
            return cached.width
        }
        preferredFullWidthRecomputeCountForTesting += 1
        let rail = DesignTokens.sidebarPillInset + DesignTokens.sidebarInnerPadding
        let scale = DesignTokens.typography(for: typographyTier)
        let sectionFont = scale.sectionFont
        let bodyFont = scale.sidebarItemFont
        let subFont = scale.microMonoFont
        var requiredWidth = DesignTokens.sidebarOptimalMinWidth

        for section in nodes {
            let sectionTitleW = ceil((section.title as NSString).size(withAttributes: [.font: sectionFont]).width)
            let hasAdd = (section.id == "sec-ws" || section.id == "sec-cloud" || section.id == "sec-srv" || section.id == "sec-loc")
            let hasDisclosure = !section.children.isEmpty
            let trailingControlsW: CGFloat = (hasDisclosure ? 17 : 0) + (hasAdd ? 24 : 0)
            requiredWidth = max(requiredWidth, rail * 2 + sectionTitleW + trailingControlsW)

            guard !collapsedSectionIDs.contains(section.id) else { continue }
            guard section.id != "sec-recent" else { continue }
            func measureChildren(_ children: [SidebarNode], depth: Int) {
                let extraIndent = CGFloat(min(4, max(0, depth))) * 14
                for child in children {
                    guard child.kind != .recent else { continue }
                    let titleW = ceil((child.title as NSString).size(withAttributes: [.font: bodyFont]).width)
                    let iconAndGapW: CGFloat = 15 + 8
                    let ejectW: CGFloat = (child.kind == .volume && child.isEjectable) ? 20 : 0
                    let disclosureW: CGFloat = (child.kind == .serverGroup && !child.children.isEmpty) ? 16 : 0
                    let rowW: CGFloat
                    if child.usesStackedSubtitleLayout {
                        let rawStackedSubW = (child.subtitle.map { ceil(($0 as NSString).size(withAttributes: [.font: subFont]).width) + 2 }) ?? 0
                        rowW = rail * 2 + extraIndent + iconAndGapW + max(titleW, min(140, rawStackedSubW)) + ejectW + disclosureW + 4
                    } else {
                        let isCapacity = (child.kind == .volume || child.kind == .cloudAccount)
                        let showSub = !isCapacity || spaceMode != .off
                        let subTextW: CGFloat
                        if showSub, let sub = child.subtitle, !sub.isEmpty {
                            let rawSubW = ceil((sub as NSString).size(withAttributes: [.font: subFont]).width) + 6
                            subTextW = min(110, max(40, rawSubW)) + 6
                        } else {
                            subTextW = 0
                        }
                        rowW = rail * 2 + extraIndent + iconAndGapW + titleW + subTextW + ejectW + disclosureW + 4
                    }
                    requiredWidth = max(requiredWidth, rowW)
                    if child.kind == .serverGroup && !collapsedSectionIDs.contains(child.id) {
                        measureChildren(child.children, depth: depth + 1)
                    }
                }
            }
            measureChildren(section.children, depth: 0)
        }

        let width = min(DesignTokens.sidebarMaxWidth, max(DesignTokens.sidebarOptimalMinWidth, ceil(requiredWidth)))
        cachedPreferredFullWidth = (key: cacheKey, width: width)
        return width
    }

    public func highlightMatching(path: String) {
        hasTemporaryFocusSelection = false
        selectedPath = path
        let isVirtual =
            path.hasPrefix("\(CloudLocationURL.scheme)://")
            || path.hasPrefix("\(HomeLocationURL.scheme)://")
            || path.hasPrefix("\(BookmarksLocationURL.scheme)://")
        let normalizedTarget = isVirtual ? path : URL(fileURLWithPath: path).standardizedFileURL.path
        isSuppressingSelectionCallback = true
        defer { isSuppressingSelectionCallback = false }
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode,
                node.kind != .section,
                let p = node.path
            {
                let isCandidateVirtual =
                    p.hasPrefix("\(CloudLocationURL.scheme)://")
                    || p.hasPrefix("\(HomeLocationURL.scheme)://")
                    || p.hasPrefix("\(BookmarksLocationURL.scheme)://")
                let candidate =
                    isCandidateVirtual
                    ? p
                    : URL(fileURLWithPath: p).standardizedFileURL.path
                if candidate == normalizedTarget {
                    if outline.selectedRow != row {
                        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    }
                    refreshRowSelectionAppearance()
                    return
                }
            }
        }
        if outline.selectedRow >= 0 {
            outline.deselectAll(nil)
        }
        refreshRowSelectionAppearance()
    }

    private func expandAllSections() {
        isApplyingExpandState = true
        defer { isApplyingExpandState = false }
        let visibleSections = displayedNodes

        func applyExpandStateRecursively(_ nodes: [SidebarNode]) {
            for node in nodes {
                if node.kind == .section {
                    let shouldExpand =
                        hasActiveSidebarFilter
                        || !collapsedSectionIDs.contains(node.id)
                        || (isCompactRail && hoverExpandedSectionID == node.id)
                    if shouldExpand {
                        outline.expandItem(node)
                        applyExpandStateRecursively(node.children)
                    } else {
                        outline.collapseItem(node)
                    }
                } else if node.kind == .serverGroup && !node.children.isEmpty {
                    let shouldExpand = hasActiveSidebarFilter || !collapsedSectionIDs.contains(node.id)
                    if shouldExpand {
                        outline.expandItem(node)
                        applyExpandStateRecursively(node.children)
                    } else {
                        outline.collapseItem(node)
                    }
                }
            }
        }

        applyExpandStateRecursively(visibleSections)

        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode,
                node.kind == .section || node.kind == .serverGroup
            {
                let expanded = outline.isItemExpanded(node)
                let isFirst = (visibleSections.first?.id == node.id)
                if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                    cell.configure(
                        node: node,
                        selected: outline.isRowSelected(row),
                        isFirstSection: isFirst,
                        isExpanded: expanded,
                        isCompactRail: isCompactRail,
                        typographyTier: typographyTier,
                        indentLevel: outline.level(forItem: node),
                        colorfulIcons: colorfulSidebarIcons,
                        themeOverride: effectiveSidebarTheme
                    )
                }
                if node.kind == .section, let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                    rv.isCompactRail = isCompactRail
                    rv.isFirstSectionRow = isFirst
                    rv.isSectionExpanded = expanded
                    rv.hasSectionChildren = !node.children.isEmpty
                    rv.isActionableEmptySection = !isCompactRail && node.children.isEmpty && SidebarCellView.isActionableSectionID(node.id)
                }
            }
        }
    }

    private func refreshRowSelectionAppearance() {
        let focused = isWindowActive && (isOutlineFocused || window?.firstResponder === outline)
        let firstSectionID = displayedNodes.first?.id
        for row in 0..<outline.numberOfRows {
            let node = outline.item(atRow: row) as? SidebarNode
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView,
                let node
            {
                cell.updateSelected(outline.isRowSelected(row), node: node, isCompactRail: isCompactRail)
            }
            if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                rv.isCompactRail = isCompactRail
                rv.isSidebarFocused = focused
                rv.isHovered = (row == outline.hoveredRow)
                if let node, node.kind == .section {
                    rv.isSectionRow = true
                    rv.isFirstSectionRow = (firstSectionID == node.id)
                    rv.isSectionExpanded = outline.isItemExpanded(node)
                    rv.hasSectionChildren = !node.children.isEmpty
                    rv.isActionableEmptySection = !isCompactRail && node.children.isEmpty && SidebarCellView.isActionableSectionID(node.id)
                }
                rv.needsDisplay = true
            }
        }
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            handleSearchFieldFocusChanged(true)
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            if searchField.isUpdatingPlaceholder || searchField.isSuppressingResignFocus { return }
            handleSearchFieldFocusChanged(false)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingSearchFieldProgrammatically else { return }
        let txt = searchField.stringValue
        compactSearchHost.state.query = txt
        if txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchDebouncer.cancel()
            onSearch?("", compactSearchHost.state.scope)
            refreshSearchUIState()
            needsLayout = true
            return
        }
        if searchDebouncer.schedule(query: txt, scope: compactSearchHost.state.scope) {
            refreshSearchUIState()
            needsLayout = true
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            searchDebouncer.cancel()
            compactSearchHost.state.query = searchField.stringValue
            onSearch?(compactSearchHost.state.query, compactSearchHost.state.scope)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            exitSearchFromSidebar()
            return true
        }
        return false
    }
}

extension SidebarView: NSOutlineViewDataSource, NSOutlineViewDelegate {

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return displayedNodes.count }
        return node.children.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else {
            return displayedNodes[safe: index] ?? SidebarNode(id: "empty", kind: .section, title: "")
        }
        return node.children[safe: index] ?? SidebarNode(id: "empty", kind: .section, title: "")
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.kind == .section || (node.kind == .serverGroup && !node.children.isEmpty)
    }

    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        false
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.isSelectable
    }

    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let s = DesignTokens.activeTextScale
        if let node = item as? SidebarNode {
            let isFirst = (displayedNodes.first?.id == node.id)
            if isCompactRail {
                if node.kind == .section {
                    if isSectionCollapsedInCompactRail(node) {
                        return isFirst ? 28 : 41
                    }
                    return isFirst ? 1 : 13
                }
                return 28
            }
            if node.kind == .section {
                let base: CGFloat = isFirst ? 24 : 34
                return s <= 1.0 ? base : ceil(base * s)
            }
            if (node.kind == .volume || node.kind == .cloudAccount),
                AppState.shared.settings.volumeSpaceDisplay == .usageBar,
                node.usageFraction != nil
            {
                let base = max(36, AppState.shared.settings.density.effectiveSidebarRowHeight(for: typographyTier) + 10)
                return s <= 1.0 ? base : ceil(base * s)
            }
            if node.usesStackedSubtitleLayout {
                let base = max(38, AppState.shared.settings.density.effectiveSidebarRowHeight(for: typographyTier) + 12)
                return s <= 1.0 ? base : ceil(base * s)
            }
        }
        return AppState.shared.settings.density.scaledSidebarRowHeight(for: typographyTier)
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode {
            if !isApplyingExpandState {
                collapsedSectionIDs.remove(node.id)
                onSetSectionCollapsed?(node.id, false)
                lastSyncedCollapsedSectionIDs = windowState.settings.collapsedSidebarSectionIDs
                invalidatePreferredFullWidthCache()
                if hoverExpandedSectionID == node.id {
                    hoverExpandedSectionID = nil
                }
            }
            let row = outline.row(forItem: node)
            if row >= 0 {
                let isFirst = (displayedNodes.first?.id == node.id)
                if !isApplyingExpandState && isCompactRail {
                    outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
                }
                if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                    if isCompactRail {
                        cell.configure(
                            node: node, selected: outline.isRowSelected(row), isFirstSection: isFirst, isExpanded: true, isCompactRail: true,
                            typographyTier: typographyTier, colorfulIcons: colorfulSidebarIcons, themeOverride: effectiveSidebarTheme)
                    } else {
                        cell.setExpanded(true)
                    }
                }
                if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                    rv.isSectionExpanded = true
                    if isCompactRail {
                        rv.isHovered = false
                    }
                }
            }
        }
        bottomFadeScrim.refreshVisibility()
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode {
            if !isApplyingExpandState {
                collapsedSectionIDs.insert(node.id)
                onSetSectionCollapsed?(node.id, true)
                lastSyncedCollapsedSectionIDs = windowState.settings.collapsedSidebarSectionIDs
                invalidatePreferredFullWidthCache()
            }
            let row = outline.row(forItem: node)
            if row >= 0 {
                let isFirst = (displayedNodes.first?.id == node.id)
                if !isApplyingExpandState && isCompactRail {
                    outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
                }
                if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                    if isCompactRail {
                        cell.configure(
                            node: node, selected: outline.isRowSelected(row), isFirstSection: isFirst, isExpanded: false, isCompactRail: true,
                            typographyTier: typographyTier, colorfulIcons: colorfulSidebarIcons, themeOverride: effectiveSidebarTheme)
                    } else {
                        cell.setExpanded(false)
                    }
                }
                if let rv = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                    rv.isSectionExpanded = false
                }
            }
        }
        bottomFadeScrim.refreshVisibility()
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rv = Reuse.row(outlineView, SidebarRowView.self)
        let row = outlineView.row(forItem: item)
        rv.isCompactRail = isCompactRail
        rv.isSidebarFocused = isWindowActive && (isOutlineFocused || window?.firstResponder === outline)
        rv.isHovered = (row >= 0 && row == outline.hoveredRow)
        if let node = item as? SidebarNode {
            rv.isSectionRow = (node.kind == .section)
            rv.isFirstSectionRow = (displayedNodes.first?.id == node.id)
            rv.isSectionExpanded = (node.kind == .section) ? outlineView.isItemExpanded(node) : true
            rv.hasSectionChildren = !node.children.isEmpty
            rv.isActionableEmptySection = !isCompactRail && (node.kind == .section) && node.children.isEmpty && SidebarCellView.isActionableSectionID(node.id)
        } else {
            rv.isSectionRow = false
            rv.isFirstSectionRow = false
            rv.isSectionExpanded = true
            rv.hasSectionChildren = true
            rv.isActionableEmptySection = false
        }
        return rv
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = Reuse.cell(outlineView, SidebarCellView.self)
        let row = outlineView.row(forItem: node)
        cell.configure(
            node: node,
            selected: row >= 0 && outlineView.isRowSelected(row),
            isFirstSection: displayedNodes.first?.id == node.id,
            isExpanded: (node.kind == .section || node.kind == .serverGroup) ? outlineView.isItemExpanded(node) : true,
            isCompactRail: isCompactRail,
            typographyTier: typographyTier,
            indentLevel: outlineView.level(forItem: node),
            colorfulIcons: colorfulSidebarIcons,
            themeOverride: effectiveSidebarTheme
        )
        cell.onSectionAction = { [weak self] sectionNode in
            switch sectionNode.id {
            case "sec-ws":
                self?.onSaveWorkspace?()
            case "sec-cloud":
                self?.onAddCloudDrive?()
            case "sec-srv", "sec-loc":
                self?.onAddServer?()
            case "sec-tailscale":
                self?.onRefreshTailscale?()
            case "sec-vol":
                self?.onEjectAllAppDiskImages?()
            default:
                break
            }
        }
        cell.onEjectVolume = { [weak self] url in
            self?.onEjectVolume?(url)
        }
        cell.onHoverPreviewEnter = { [weak self] hoveredNode, anchorCell in
            guard let self, !self.isCompactRail, !self.isContextMenuOpen else { return }
            self.hoverPreviewController.schedulePreview(
                for: hoveredNode,
                anchorView: anchorCell
            ) { [weak self] url, isDirectory in
                self?.onSelectHoverPreviewItem?(url, isDirectory)
            }
        }
        cell.onHoverPreviewExit = { [weak self] anchorCell in
            self?.hoverPreviewController.scheduleHide(for: anchorCell)
        }
        cell.onHoverPreviewDismiss = { [weak self] in
            self?.dismissHoverPreview()
        }
        return cell
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        refreshRowSelectionAppearance()
        if isCompactRail && isOutlineFocused && !isCurrentEventMouseClick() {
            updateCompactRailFocusTooltip()
        }
        guard !isSuppressingSelectionCallback else { return }
        let row = outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode, node.isSelectable else { return }
        activateNode(node)
    }

    private func updateCompactRailFocusTooltip() {
        guard isCompactRail, isOutlineFocused else {
            hideCompactRailFocusTooltip()
            return
        }
        let row = outline.selectedRow
        guard row >= 0,
            let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView
        else {
            hideCompactRailFocusTooltip()
            return
        }
        cell.showCompactFocusTooltipIfNeeded()
    }

    private func hideCompactRailFocusTooltip() {
        if let owner = GotooTooltipController.shared.currentOwnerView, owner is SidebarCellView {
            GotooTooltipController.shared.hideForFocus(for: owner)
        }
    }

    private func springLoadingTargetNode(for draggingInfo: NSDraggingInfo) -> SidebarNode? {
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        guard !urls.isEmpty else { return nil }
        let pt = outline.convert(draggingInfo.draggingLocation, from: nil)
        let row = outline.row(at: pt)
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode else { return nil }
        switch node.kind {
        case .section:
            guard !node.children.isEmpty, !outline.isItemExpanded(node) else { return nil }
            return node
        case .location, .bookmark, .volume, .cloud:
            guard !node.isUnavailable, let path = node.path else { return nil }
            let dest = URL(fileURLWithPath: path)
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
                return nil
            }
            return node
        case .cloudAccount:
            guard !node.isUnavailable, urls.contains(where: \.isFileURL) else { return nil }
            return node
        default:
            return nil
        }
    }

    private func updateSpringLoadingRowHighlights() {
        let targetID = springLoadingBridge.target
        let highlight = springLoadingBridge.highlight
        let rowCount = outline.numberOfRows
        guard rowCount > 0 else { return }
        for row in 0..<rowCount {
            guard let rowView = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView else {
                continue
            }
            if let targetID,
                let node = outline.item(atRow: row) as? SidebarNode,
                node.id == targetID
            {
                rowView.springLoadingHighlight = highlight
            } else if rowView.springLoadingHighlight != .none {
                rowView.springLoadingHighlight = .none
            }
        }
    }

    // MARK: - 拖放接收（拖拽文件到目录/废纸篓/云端账号，或拖拽文件夹添加到个人收藏/重排个人收藏）

    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard !hasActiveSidebarFilter,
            let node = item as? SidebarNode,
            isReorderableFavoriteNode(node)
        else {
            return nil
        }
        let pbItem = NSPasteboardItem()
        pbItem.setString(node.id, forType: FileDragDrop.sidebarFavoriteNodeIDPasteboardType)
        return pbItem
    }

    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int)
        -> NSDragOperation
    {
        dismissHoverPreview()
        guard let node = item as? SidebarNode else {
            return []
        }
        if let draggedNodeID = FileDragDrop.draggedSidebarFavoriteNodeID(from: info) {
            guard !hasActiveSidebarFilter,
                let favSection = nodes.first(where: { $0.id == "sec-fav" }),
                favSection.children.contains(where: { $0.id == draggedNodeID && AppState.isReorderableFavoriteNode($0) })
            else {
                return []
            }
            if node.id == "sec-fav" {
                let clamped = clampedFavoriteDropIndex(index, in: node)
                if clamped != index {
                    outlineView.setDropItem(node, dropChildIndex: clamped)
                }
                return .move
            }
            if let childIdx = favSection.children.firstIndex(where: { $0.id == node.id }) {
                let clamped = clampedFavoriteDropIndex(childIdx, in: favSection)
                outlineView.setDropItem(favSection, dropChildIndex: clamped)
                return .move
            }
            return []
        }
        if node.kind == .bookmarkCollection || node.id == "bm-scope-all" || node.id == "sec-bookmarks" {
            if FileDragDrop.draggedBookmarkID(from: info) != nil {
                if index != NSOutlineViewDropOnItemIndex {
                    outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                }
                return .move
            }
            let droppedWeb = FileDragDrop.droppedURLsIncludingWeb(from: info).filter {
                LinkMetadataService.isSupportedWebURL($0)
            }
            guard !droppedWeb.isEmpty else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .link
        }
        if node.kind == .projectHub {
            let dropped = FileDragDrop.droppedURLsIncludingWeb(from: info)
            guard !dropped.isEmpty else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .link
        }
        if node.id == "sec-fav" {
            let dropped = FileDragDrop.droppedURLsIncludingWeb(from: info)
            let hasAcceptable = dropped.contains { url in
                if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    return true
                }
                return url.isFileURL && FileManager.default.fileExists(atPath: url.path)
            }
            guard hasAcceptable else { return [] }
            let hasLocalFile = dropped.contains { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
            if !hasActiveSidebarFilter && hasLocalFile && index != NSOutlineViewDropOnItemIndex {
                let clamped = clampedFavoriteDropIndex(index, in: node)
                if clamped != index {
                    outlineView.setDropItem(node, dropChildIndex: clamped)
                }
            } else if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .link
        }
        let urls = FileDragDrop.fileURLs(from: info)
        guard !urls.isEmpty else {
            return []
        }
        if node.kind == .cloudAccount {
            guard !node.isUnavailable, urls.contains(where: \.isFileURL) else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .copy
        }
        if node.kind == .tag {
            guard urls.contains(where: \.isFileURL) else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .copy
        }
        if node.kind == .trash {
            guard urls.contains(where: \.isFileURL) else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .move
        }
        if node.kind == .location || node.kind == .bookmark || node.kind == .volume || node.kind == .cloud {
            guard let path = node.path else { return [] }
            let dest = URL(fileURLWithPath: path)
            let isCopy = FileDragDrop.isCopyForced(info: info)
            let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
            if !op.isEmpty && index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return op
        }
        return []
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let node = item as? SidebarNode else {
            return false
        }
        if node.kind == .bookmarkCollection || node.id == "bm-scope-all" || node.id == "sec-bookmarks" {
            let targetCollectionID: UUID? = (node.kind == .bookmarkCollection) ? node.bookmarkCollectionID : nil
            if let bookmarkID = FileDragDrop.draggedBookmarkID(from: info) {
                onAssignBookmarkToCollection?(bookmarkID, targetCollectionID)
                return true
            }
            let droppedWeb = FileDragDrop.droppedURLsIncludingWeb(from: info).filter {
                LinkMetadataService.isSupportedWebURL($0)
            }
            guard !droppedWeb.isEmpty else { return false }
            onDropWebURLsToBookmarkCollection?(droppedWeb, targetCollectionID)
            return true
        }
        if node.kind == .projectHub, let hubID = node.projectHubID {
            let dropped = FileDragDrop.droppedURLsIncludingWeb(from: info)
            guard !dropped.isEmpty else { return false }
            onDropToProjectHub?(hubID, dropped)
            return true
        }
        if let draggedNodeID = FileDragDrop.draggedSidebarFavoriteNodeID(from: info) {
            guard !hasActiveSidebarFilter,
                node.id == "sec-fav",
                node.children.contains(where: { $0.id == draggedNodeID && AppState.isReorderableFavoriteNode($0) })
            else {
                return false
            }
            let targetIndex = clampedFavoriteDropIndex(index, in: node)
            onReorderFavorite?(draggedNodeID, targetIndex)
            return true
        }
        if node.id == "sec-fav" {
            let dropped = FileDragDrop.droppedURLsIncludingWeb(from: info)
            guard !dropped.isEmpty else { return false }
            var nextInsertIndex: Int? =
                (!hasActiveSidebarFilter && index != NSOutlineViewDropOnItemIndex)
                ? clampedFavoriteDropIndex(index, in: node)
                : nil
            var handled = false
            for u in dropped {
                if let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    if let onAddBookmarkPathAtIndex {
                        onAddBookmarkPathAtIndex(u, nil)
                    } else {
                        onAddBookmarkPath?(u)
                    }
                    handled = true
                } else if u.isFileURL, FileManager.default.fileExists(atPath: u.path) {
                    if let onAddBookmarkPathAtIndex {
                        onAddBookmarkPathAtIndex(u, nextInsertIndex)
                    } else {
                        onAddBookmarkPath?(u)
                    }
                    if let current = nextInsertIndex {
                        nextInsertIndex = current + 1
                    }
                    handled = true
                }
            }
            return handled
        }
        let urls = FileDragDrop.fileURLs(from: info)
        guard !urls.isEmpty else {
            return false
        }
        if node.kind == .tag {
            guard urls.contains(where: \.isFileURL) else { return false }
            onDropFiles?(urls, node, true)
            return true
        }
        if node.kind == .cloudAccount, let accountID = node.cloudAccountID {
            onDropToCloudAccount?(accountID, urls)
            return true
        }
        let isCopy = FileDragDrop.isCopyForced(info: info)
        onDropFiles?(urls, node, isCopy)
        return true
    }
}

extension SidebarView: NSMenuDelegate {
    public func menuWillOpen(_ menu: NSMenu) {
        isContextMenuOpen = true
        dismissHoverPreview()
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        isContextMenuOpen = false
        pendingContextMenuRow = nil
        guard isCompactRail, let expandedID = hoverExpandedSectionID else { return }
        if let win = window {
            let ptInOutline = outline.convert(win.mouseLocationOutsideOfEventStream, from: nil)
            if outline.bounds.contains(ptInOutline) {
                let r = outline.row(at: ptInOutline)
                if r >= 0, sectionNode(forRow: r)?.id == expandedID {
                    return
                }
            }
        }
        scheduleHoverCollapse(immediate: false)
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let row = pendingContextMenuRow ?? outline.clickedRow
        let node = row >= 0 ? (outline.item(atRow: row) as? SidebarNode) : nil
        populateContextMenu(menu, for: node)
    }

    internal func populateContextMenu(_ menu: NSMenu, for node: SidebarNode?) {
        menu.removeAllItems()
        guard let node else {
            let addCloud = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.connectCloud", defaultValue: "Connect Cloud Drive…"),
                action: #selector(ctxAddCloudDrive),
                keyEquivalent: ""
            )
            addCloud.target = self
            addCloud.applyShortcut(.connectCloudDrive)
            menu.addItem(addCloud)
            let addSrv = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.connectServerEllipsis", defaultValue: "Connect Server…"),
                action: #selector(ctxAddServer),
                keyEquivalent: ""
            )
            addSrv.target = self
            addSrv.applyShortcut(.connectServer)
            menu.addItem(addSrv)
            let saveWs = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.saveWorkspaceEllipsis", defaultValue: "Save Current Workspace…"),
                action: #selector(ctxSaveWorkspace),
                keyEquivalent: ""
            )
            saveWs.target = self
            menu.addItem(saveWs)
            let newHub = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.newProjectHubEllipsis", defaultValue: "New Project Hub…"),
                action: #selector(ctxCreateProjectHub),
                keyEquivalent: ""
            )
            newHub.target = self
            menu.addItem(newHub)
            menu.addItem(.separator())
            menu.addItem(makeShowHiddenItemsMenuItem())
            if let restoreAll = makeUnhideAllMenuItem() {
                menu.addItem(restoreAll)
            }
            menu.addItem(makeSidebarSectionsSubmenu())
            return
        }

        switch node.kind {
        case .bookmark:
            if let bid = node.bookmarkID {
                if node.isUnavailable && node.bookmark?.isWebLink != true {
                    let locateItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.locateBookmark", defaultValue: "Locate…"),
                        action: #selector(ctxLocateBookmark(_:)),
                        keyEquivalent: ""
                    )
                    locateItem.target = self
                    locateItem.representedObject = bid
                    menu.addItem(locateItem)
                    menu.addItem(.separator())
                }
                let starTitle =
                    (node.bookmark?.isStarred == true)
                    ? GotooL10n.text("sidebar.menu.unstarBookmark", defaultValue: "Remove Star")
                    : GotooL10n.text("sidebar.menu.starBookmark", defaultValue: "Star Bookmark")
                let starItem = NSMenuItem(
                    title: starTitle,
                    action: #selector(ctxToggleBookmarkStar(_:)),
                    keyEquivalent: ""
                )
                starItem.target = self
                starItem.representedObject = bid
                menu.addItem(starItem)

                let rm = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.removeBookmark", defaultValue: "Remove Bookmark"),
                    action: #selector(ctxRemoveBookmark(_:)),
                    keyEquivalent: ""
                )
                rm.target = self
                rm.representedObject = bid
                menu.addItem(rm)
            }
            if node.bookmark?.isWebLink != true, !node.isUnavailable, let path = node.path {
                let reveal = NSMenuItem(
                    title: GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Reveal in Finder"),
                    action: #selector(ctxRevealPath(_:)),
                    keyEquivalent: ""
                )
                reveal.target = self
                reveal.representedObject = path
                menu.addItem(reveal)
            }
        case .bookmarkCollection:
            if let colID = node.bookmarkCollectionID {
                let createItem = NSMenuItem(
                    title: GotooL10n.text("bookmarks.collection.newEllipsis", defaultValue: "New Collection…"),
                    action: #selector(ctxCreateBookmarkCollection),
                    keyEquivalent: ""
                )
                createItem.target = self
                menu.addItem(createItem)

                let renameItem = NSMenuItem(
                    title: GotooL10n.text("contextMenu.renameEllipsis", defaultValue: "Rename…"),
                    action: #selector(ctxRenameBookmarkCollection(_:)),
                    keyEquivalent: ""
                )
                renameItem.target = self
                renameItem.representedObject = colID
                menu.addItem(renameItem)

                menu.addItem(.separator())

                let delItem = NSMenuItem(
                    title: GotooL10n.text("bookmarks.collection.delete", defaultValue: "Delete Collection"),
                    action: #selector(ctxDeleteBookmarkCollection(_:)),
                    keyEquivalent: ""
                )
                delItem.target = self
                delItem.representedObject = colID
                menu.addItem(delItem)
            }
        case .projectHub:
            if let hubID = node.projectHubID {
                let isArchived = windowState.projectHub(id: hubID)?.isArchived ?? false
                let rename = NSMenuItem(
                    title: GotooL10n.text("contextMenu.renameEllipsis", defaultValue: "Rename…"),
                    action: #selector(ctxRenameProjectHub(_:)),
                    keyEquivalent: ""
                )
                rename.target = self
                rename.representedObject = hubID
                menu.addItem(rename)

                if isArchived {
                    let restore = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.restoreProjectHub", defaultValue: "Restore Project Hub"),
                        action: #selector(ctxRestoreProjectHub(_:)),
                        keyEquivalent: ""
                    )
                    restore.target = self
                    restore.representedObject = hubID
                    menu.addItem(restore)
                } else {
                    let archive = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.archiveProjectHub", defaultValue: "Archive Project Hub"),
                        action: #selector(ctxArchiveProjectHub(_:)),
                        keyEquivalent: ""
                    )
                    archive.target = self
                    archive.representedObject = hubID
                    menu.addItem(archive)
                }

                menu.addItem(.separator())

                let del = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.deleteProjectHub", defaultValue: "Delete Project Hub"),
                    action: #selector(ctxDeleteProjectHub(_:)),
                    keyEquivalent: ""
                )
                del.target = self
                del.representedObject = hubID
                menu.addItem(del)
            }
        case .workspace:
            if let wid = node.workspaceID {
                let del = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.deleteWorkspace", defaultValue: "Delete Workspace"),
                    action: #selector(ctxDeleteWorkspace(_:)),
                    keyEquivalent: ""
                )
                del.target = self
                del.representedObject = wid
                menu.addItem(del)
            }
        case .synclet:
            if let presetID = node.syncPresetID {
                let isRunning = SyncletService.shared.isRunning(presetID: presetID)
                if isRunning {
                    let cancelItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.cancelSynclet", defaultValue: "Cancel Run"),
                        action: #selector(ctxCancelSynclet(_:)),
                        keyEquivalent: ""
                    )
                    cancelItem.target = self
                    cancelItem.representedObject = presetID
                    menu.addItem(cancelItem)
                } else {
                    let runItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.runSynclet", defaultValue: "Run Now"),
                        action: #selector(ctxRunSynclet(_:)),
                        keyEquivalent: ""
                    )
                    runItem.target = self
                    runItem.representedObject = presetID
                    menu.addItem(runItem)
                }

                let editItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.editSynclet", defaultValue: "Edit in Folder Sync Studio…"),
                    action: #selector(ctxEditSynclet(_:)),
                    keyEquivalent: ""
                )
                editItem.target = self
                editItem.representedObject = presetID
                menu.addItem(editItem)

                if let preset = node.syncPreset, preset.schedule.isAutomatic {
                    let pauseTitle =
                        preset.isSchedulePaused
                        ? GotooL10n.text("sidebar.menu.resumeSyncletSchedule", defaultValue: "Resume Schedule")
                        : GotooL10n.text("sidebar.menu.pauseSyncletSchedule", defaultValue: "Pause Schedule")
                    let togglePauseItem = NSMenuItem(
                        title: pauseTitle,
                        action: #selector(ctxToggleSyncletSchedulePaused(_:)),
                        keyEquivalent: ""
                    )
                    togglePauseItem.target = self
                    togglePauseItem.representedObject = presetID
                    menu.addItem(togglePauseItem)
                }

                menu.addItem(.separator())
                let deleteItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.deleteSynclet", defaultValue: "Delete Synclet"),
                    action: #selector(ctxDeleteSynclet(_:)),
                    keyEquivalent: ""
                )
                deleteItem.target = self
                deleteItem.representedObject = presetID
                menu.addItem(deleteItem)
            }
        case .smartFolder:
            let openItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
                action: #selector(ctxOpenNode(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"),
                action: #selector(ctxOpenInNewTab(_:)),
                keyEquivalent: ""
            )
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            menu.addItem(.separator())
            if let sf = node.smartFolder {
                if sf.isReadOnly {
                    let dup = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.duplicateAsGotooSmartFolder", defaultValue: "Duplicate as Gotoo Smart Folder"),
                        action: #selector(ctxDuplicateSmartFolder(_:)),
                        keyEquivalent: ""
                    )
                    dup.target = self
                    dup.representedObject = sf
                    menu.addItem(dup)
                    if let sourcePath = sf.sourceFilePath ?? node.path {
                        let reveal = NSMenuItem(
                            title: GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Reveal in Finder"),
                            action: #selector(ctxRevealPath(_:)),
                            keyEquivalent: ""
                        )
                        reveal.target = self
                        reveal.representedObject = sourcePath
                        menu.addItem(reveal)
                    }
                } else {
                    let rename = NSMenuItem(
                        title: GotooL10n.text("contextMenu.renameEllipsis", defaultValue: "Rename…"),
                        action: #selector(ctxRenameSmartFolder(_:)),
                        keyEquivalent: ""
                    )
                    rename.target = self
                    rename.representedObject = sf.id
                    menu.addItem(rename)

                    let edit = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.editSearchCriteria", defaultValue: "Edit Search Criteria…"),
                        action: #selector(ctxEditSmartFolder(_:)),
                        keyEquivalent: ""
                    )
                    edit.target = self
                    edit.representedObject = sf.id
                    menu.addItem(edit)

                    let dup = NSMenuItem(
                        title: GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate"),
                        action: #selector(ctxDuplicateSmartFolder(_:)),
                        keyEquivalent: ""
                    )
                    dup.target = self
                    dup.representedObject = sf
                    menu.addItem(dup)

                    menu.addItem(.separator())
                    let del = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.deleteSmartFolder", defaultValue: "Delete Smart Folder"),
                        action: #selector(ctxDeleteSmartFolder(_:)),
                        keyEquivalent: ""
                    )
                    del.target = self
                    del.representedObject = sf.id
                    menu.addItem(del)
                }
            }
        case .volume:
            let openItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
                action: #selector(ctxOpenNode(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"),
                action: #selector(ctxOpenInNewTab(_:)),
                keyEquivalent: ""
            )
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            if node.isEjectable, let volURL = node.volumeInfo?.url ?? node.path.map({ URL(fileURLWithPath: $0) }) {
                let ejectItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.eject", defaultValue: "Eject"),
                    action: #selector(ctxEjectVolume(_:)),
                    keyEquivalent: ""
                )
                ejectItem.target = self
                ejectItem.representedObject = volURL
                menu.addItem(ejectItem)
            }

            let ejectAllItem = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.ejectTempDisks", defaultValue: "Eject Temporary Disks"),
                action: #selector(ctxEjectAllAppDiskImages),
                keyEquivalent: ""
            )
            ejectAllItem.target = self
            ejectAllItem.applyShortcut(.ejectAllAppDiskImages)
            menu.addItem(ejectAllItem)

            if let locKey = node.locationKey {
                menu.addItem(.separator())
                menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))
            }

            if let volURL = node.volumeInfo?.url ?? node.path.map({ URL(fileURLWithPath: $0) }) {
                menu.addItem(.separator())
                let infoItem = NSMenuItem(
                    title: GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info"),
                    action: #selector(ctxShowVolumeInfo(_:)),
                    keyEquivalent: ""
                )
                infoItem.target = self
                infoItem.applyShortcut(.showInfo)
                infoItem.representedObject = volURL
                menu.addItem(infoItem)
            }
            menu.addItem(.separator())
            if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(toggleItem)
            }
            menu.addItem(makeHideSectionMenuItem(.volumes))
            menu.addItem(makeSidebarSectionsSubmenu())

        case .cloudAccount:
            guard let accID = node.cloudAccountID else { break }
            let openItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
                action: #selector(ctxOpenCloudAccount(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"),
                action: #selector(ctxOpenInNewTab(_:)),
                keyEquivalent: ""
            )
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            menu.addItem(.separator())

            let quotaItem = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.refreshQuota", defaultValue: "Refresh Quota"),
                action: #selector(ctxRefreshCloudQuota(_:)),
                keyEquivalent: ""
            )
            quotaItem.target = self
            quotaItem.representedObject = accID
            menu.addItem(quotaItem)

            let reconnectItem = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.reconnect", defaultValue: "Reconnect…"),
                action: #selector(ctxReconnectCloudAccount(_:)),
                keyEquivalent: ""
            )
            reconnectItem.target = self
            reconnectItem.representedObject = accID
            menu.addItem(reconnectItem)

            let locKey = node.locationKey ?? "cloud:\(accID.uuidString)"
            menu.addItem(.separator())
            menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))

            menu.addItem(.separator())
            let signOutItem = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.signOutAndRemove", defaultValue: "Sign Out & Remove"),
                action: #selector(ctxSignOutCloudAccount(_:)),
                keyEquivalent: ""
            )
            signOutItem.target = self
            signOutItem.representedObject = accID
            menu.addItem(signOutItem)

            menu.addItem(.separator())
            if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(toggleItem)
            }
            menu.addItem(makeHideSectionMenuItem(.cloud))
            menu.addItem(makeSidebarSectionsSubmenu())

        case .server:
            if let sid = node.serverID {
                let srv = AppState.shared.settings.savedServers.first(where: { $0.id == sid })
                if srv?.kind == .ssh {
                    let sshItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.sshInEmbeddedTerminal", defaultValue: "Connect SSH in Built-in Terminal"),
                        action: #selector(ctxConnectServerSSH(_:)),
                        keyEquivalent: ""
                    )
                    sshItem.target = self
                    sshItem.representedObject = sid
                    menu.addItem(sshItem)

                    let extItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.sshInExternalTerminal", defaultValue: "Connect SSH in External Terminal"),
                        action: #selector(ctxOpenExternalSSHForServer(_:)),
                        keyEquivalent: ""
                    )
                    extItem.target = self
                    extItem.representedObject = sid
                    menu.addItem(extItem)

                    let sftpItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.browseSFTP", defaultValue: "Browse Files via SFTP"),
                        action: #selector(ctxConnectServerSFTP(_:)),
                        keyEquivalent: ""
                    )
                    sftpItem.target = self
                    sftpItem.representedObject = sid
                    menu.addItem(sftpItem)
                } else {
                    let conn = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.connectServer", defaultValue: "Connect Server"),
                        action: #selector(ctxConnectServer(_:)),
                        keyEquivalent: ""
                    )
                    conn.target = self
                    conn.representedObject = sid
                    menu.addItem(conn)

                    if srv?.kind == .sftp {
                        let sshItem = NSMenuItem(
                            title: GotooL10n.text("sidebar.menu.sshInEmbeddedTerminal", defaultValue: "Connect SSH in Built-in Terminal"),
                            action: #selector(ctxConnectServerSSH(_:)),
                            keyEquivalent: ""
                        )
                        sshItem.target = self
                        sshItem.representedObject = sid
                        menu.addItem(sshItem)

                        let extItem = NSMenuItem(
                            title: GotooL10n.text("sidebar.menu.sshInExternalTerminal", defaultValue: "Connect SSH in External Terminal"),
                            action: #selector(ctxOpenExternalSSHForServer(_:)),
                            keyEquivalent: ""
                        )
                        extItem.target = self
                        extItem.representedObject = sid
                        menu.addItem(extItem)
                    }
                }

                let locKey = node.locationKey ?? "server:\(sid.uuidString)"
                menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))

                menu.addItem(.separator())
                let dropletSupported = srv.map { DropletExportService.isSupportedProtocol($0.kind) } ?? false
                let dropletItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.saveAsDroplet", defaultValue: "Save as Droplet…"),
                    action: dropletSupported ? #selector(ctxExportServerDroplet(_:)) : nil,
                    keyEquivalent: ""
                )
                dropletItem.target = self
                dropletItem.representedObject = sid
                dropletItem.isEnabled = dropletSupported
                if !dropletSupported, let kind = srv?.kind {
                    dropletItem.toolTip = DropletExportService.unsupportedReason(for: kind)
                } else {
                    dropletItem.toolTip = GotooL10n.text(
                        "connectServer.saveAsDropletTip",
                        defaultValue: "Export a standalone macOS upload droplet app for Desktop or Dock"
                    )
                }
                menu.addItem(dropletItem)

                menu.addItem(.separator())
                let del = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.deleteServer", defaultValue: "Delete Server Configuration"),
                    action: #selector(ctxDeleteServer(_:)),
                    keyEquivalent: ""
                )
                del.target = self
                del.representedObject = sid
                menu.addItem(del)
            }
            menu.addItem(.separator())
            if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(toggleItem)
            }
            menu.addItem(makeHideSectionMenuItem(.remoteServers))
            menu.addItem(makeSidebarSectionsSubmenu())
        case .sshConfigHost:
            if let alias = node.sshConfigAlias {
                let sshItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.sshInEmbeddedTerminal", defaultValue: "Connect SSH in Built-in Terminal"),
                    action: #selector(ctxConnectSSHConfig(_:)),
                    keyEquivalent: ""
                )
                sshItem.target = self
                sshItem.representedObject = alias
                menu.addItem(sshItem)

                let sftpItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.browseSFTP", defaultValue: "Browse Files via SFTP"),
                    action: #selector(ctxOpenSFTPForSSHConfig(_:)),
                    keyEquivalent: ""
                )
                sftpItem.target = self
                sftpItem.representedObject = alias
                menu.addItem(sftpItem)

                menu.addItem(.separator())
                let copyItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.copyHostAlias", defaultValue: "Copy Host Alias"),
                    action: #selector(ctxCopyString(_:)),
                    keyEquivalent: ""
                )
                copyItem.target = self
                copyItem.representedObject = alias
                menu.addItem(copyItem)
            }
            menu.addItem(.separator())
            if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(toggleItem)
            }
            menu.addItem(makeHideSectionMenuItem(.remoteServers))
            menu.addItem(makeSidebarSectionsSubmenu())
        case .tailscaleNode:
            if let tid = node.tailscaleNodeID,
                let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
            {
                if node.isLocalMachine {
                    let openHome = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.openLocalHome", defaultValue: "Open Local Home Folder"),
                        action: #selector(ctxOpenLocalForTailscaleNode(_:)),
                        keyEquivalent: ""
                    )
                    openHome.target = self
                    openHome.representedObject = tid
                    menu.addItem(openHome)

                    let openTerm = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.openLocalTerminal", defaultValue: "Open Local Terminal"),
                        action: #selector(ctxConnectTailscalePrimary(_:)),
                        keyEquivalent: ""
                    )
                    openTerm.target = self
                    openTerm.representedObject = tid
                    menu.addItem(openTerm)

                    let forceSSH = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.forceSSHLocal", defaultValue: "Still Connect via SSH to Local Machine (Debug)"),
                        action: #selector(ctxForceSSHTailscaleNode(_:)),
                        keyEquivalent: ""
                    )
                    forceSSH.target = self
                    forceSSH.representedObject = tid
                    forceSSH.isEnabled = tsNode.isOnline
                    menu.addItem(forceSSH)
                } else {
                    let primaryTitle =
                        tsNode.supportsTailscaleSSH
                        ? GotooL10n.text("sidebar.menu.tailscaleSSH", defaultValue: "Connect via Tailscale SSH Terminal")
                        : GotooL10n.text("sidebar.menu.sshInEmbeddedTerminal", defaultValue: "Connect SSH in Built-in Terminal")
                    let primaryItem = NSMenuItem(title: primaryTitle, action: #selector(ctxConnectTailscalePrimary(_:)), keyEquivalent: "")
                    primaryItem.target = self
                    primaryItem.representedObject = tid
                    primaryItem.isEnabled = tsNode.isOnline
                    menu.addItem(primaryItem)

                    if tsNode.supportsTailscaleSSH {
                        let stdSSH = NSMenuItem(
                            title: GotooL10n.text("sidebar.menu.standardOpenSSH", defaultValue: "Connect via Standard OpenSSH"),
                            action: #selector(ctxConnectTailscaleOpenSSH(_:)),
                            keyEquivalent: ""
                        )
                        stdSSH.target = self
                        stdSSH.representedObject = tid
                        stdSSH.isEnabled = tsNode.isOnline
                        menu.addItem(stdSSH)
                    }

                    let sftpItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.browseSFTP", defaultValue: "Browse Files via SFTP"),
                        action: #selector(ctxConnectTailscaleSFTP(_:)),
                        keyEquivalent: ""
                    )
                    sftpItem.target = self
                    sftpItem.representedObject = tid
                    sftpItem.isEnabled = tsNode.isOnline
                    menu.addItem(sftpItem)

                    let osLower = tsNode.os.lowercased()
                    if osLower.contains("mac") || osLower.contains("darwin") || osLower.contains("windows") {
                        let smbItem = NSMenuItem(
                            title: GotooL10n.text("sidebar.menu.mountSMB", defaultValue: "Mount Share via SMB"),
                            action: #selector(ctxConnectTailscaleSMB(_:)),
                            keyEquivalent: ""
                        )
                        smbItem.target = self
                        smbItem.representedObject = tid
                        smbItem.isEnabled = tsNode.isOnline
                        menu.addItem(smbItem)
                    }
                }

                if let locKey = node.locationKey {
                    menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))
                }

                menu.addItem(.separator())
                if let ip = tsNode.ipv4, !ip.isEmpty {
                    let copyIP = NSMenuItem(
                        title: String(format: GotooL10n.text("sidebar.menu.copyTailscaleIP", defaultValue: "Copy Tailscale IP (%@)"), ip),
                        action: #selector(ctxCopyString(_:)),
                        keyEquivalent: ""
                    )
                    copyIP.target = self
                    copyIP.representedObject = ip
                    menu.addItem(copyIP)
                }
                if !tsNode.dnsName.isEmpty {
                    let copyDNS = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.copyMagicDNS", defaultValue: "Copy MagicDNS Domain"),
                        action: #selector(ctxCopyString(_:)),
                        keyEquivalent: ""
                    )
                    copyDNS.target = self
                    copyDNS.representedObject = tsNode.dnsName
                    menu.addItem(copyDNS)
                }
                if !node.isLocalMachine {
                    let saveItem = NSMenuItem(
                        title: GotooL10n.text("sidebar.menu.saveAsServer", defaultValue: "Save as Server Configuration…"),
                        action: #selector(ctxSaveTailscaleAsServer(_:)),
                        keyEquivalent: ""
                    )
                    saveItem.target = self
                    saveItem.representedObject = tid
                    menu.addItem(saveItem)
                }
            }
            menu.addItem(.separator())
            if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(toggleItem)
            }
            menu.addItem(makeHideSectionMenuItem(.tailscale))
            menu.addItem(makeSidebarSectionsSubmenu())
        case .tailscaleStatus:
            let cfgTS = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.tailscaleSettings", defaultValue: "Tailscale Settings…"),
                action: #selector(ctxOpenTailscaleSettings),
                keyEquivalent: ""
            )
            cfgTS.target = self
            menu.addItem(cfgTS)
            let refreshTS = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.refreshTailscaleStatus", defaultValue: "Refresh Tailscale Status"),
                action: #selector(ctxRefreshTailscale),
                keyEquivalent: ""
            )
            refreshTS.target = self
            menu.addItem(refreshTS)
            if TailscaleService.discoverCLIPath(
                customPath: AppState.shared.settings.customTailscaleCLIPath.isEmpty ? nil : AppState.shared.settings.customTailscaleCLIPath) != nil
            {
                let openTS = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.openSystemTailscale", defaultValue: "Open System Tailscale App"),
                    action: #selector(ctxOpenTailscaleApp),
                    keyEquivalent: ""
                )
                openTS.target = self
                menu.addItem(openTS)
            }
            menu.addItem(.separator())
            menu.addItem(makeShowHiddenItemsMenuItem(in: .tailscale))
            if let restoreAll = makeUnhideAllMenuItem() {
                menu.addItem(restoreAll)
            }
            menu.addItem(makeHideSectionMenuItem(.tailscale))
            menu.addItem(makeSidebarSectionsSubmenu())
        case .trash:
            let openItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
                action: #selector(ctxOpenNode(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"),
                action: #selector(ctxOpenInNewTab(_:)),
                keyEquivalent: ""
            )
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            menu.addItem(.separator())
            let emptyItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…"),
                action: #selector(ctxEmptyTrash),
                keyEquivalent: ""
            )
            emptyItem.target = self
            emptyItem.applyShortcut(.emptyTrash)
            emptyItem.isEnabled = FileService.hasTrashItems()
            menu.addItem(emptyItem)

        case .smartClean:
            let openItem = NSMenuItem(
                title: GotooL10n.text("sidebar.menu.openSmartClean", defaultValue: "Open Smart Clean…"),
                action: #selector(ctxOpenNode(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            openItem.representedObject = node
            openItem.applyShortcut(.smartClean)
            menu.addItem(openItem)

        case .location, .cloud, .recent:
            if node.kind == .location && node.isUnavailable && node.id.hasPrefix("finder-fav-") {
                let locateItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.locateBookmark", defaultValue: "Locate…"),
                    action: #selector(ctxOpenNode(_:)),
                    keyEquivalent: ""
                )
                locateItem.target = self
                locateItem.representedObject = node
                menu.addItem(locateItem)
            } else {
                if node.kind == .location {
                    let openItem = NSMenuItem(
                        title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
                        action: #selector(ctxOpenNode(_:)),
                        keyEquivalent: ""
                    )
                    openItem.target = self
                    openItem.representedObject = node
                    menu.addItem(openItem)

                    let openTabItem = NSMenuItem(
                        title: GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"),
                        action: #selector(ctxOpenInNewTab(_:)),
                        keyEquivalent: ""
                    )
                    openTabItem.target = self
                    openTabItem.representedObject = node
                    menu.addItem(openTabItem)

                    menu.addItem(.separator())
                }
                if !node.isUnavailable, let path = node.path {
                    if path.hasPrefix("\(BookmarksLocationURL.scheme)://") {
                        let createItem = NSMenuItem(
                            title: GotooL10n.text("bookmarks.collection.newEllipsis", defaultValue: "New Collection…"),
                            action: #selector(ctxCreateBookmarkCollection),
                            keyEquivalent: ""
                        )
                        createItem.target = self
                        menu.addItem(createItem)
                    } else {
                        let reveal = NSMenuItem(
                            title: GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Reveal in Finder"),
                            action: #selector(ctxRevealPath(_:)),
                            keyEquivalent: ""
                        )
                        reveal.target = self
                        reveal.representedObject = path
                        menu.addItem(reveal)
                    }
                }
            }
            if node.kind == .location, let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                menu.addItem(.separator())
                menu.addItem(toggleItem)
                menu.addItem(makeShowHiddenItemsMenuItem())
                if let restoreAll = makeUnhideAllMenuItem() {
                    menu.addItem(restoreAll)
                }
            }
            if node.kind == .cloud {
                menu.addItem(.separator())
                if let toggleItem = makeHideOrUnhideItemMenuItem(for: node) {
                    menu.addItem(toggleItem)
                }
                menu.addItem(makeHideSectionMenuItem(.cloud))
                menu.addItem(makeSidebarSectionsSubmenu())
            }
        case .section:
            switch node.id {
            case "sec-bookmarks":
                let createItem = NSMenuItem(
                    title: GotooL10n.text("bookmarks.collection.newEllipsis", defaultValue: "New Collection…"),
                    action: #selector(ctxCreateBookmarkCollection),
                    keyEquivalent: ""
                )
                createItem.target = self
                menu.addItem(createItem)
            case "sec-cloud":
                let addCloud = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.connectCloud", defaultValue: "Connect Cloud Drive…"),
                    action: #selector(ctxAddCloudDrive),
                    keyEquivalent: ""
                )
                addCloud.target = self
                addCloud.applyShortcut(.connectCloudDrive)
                menu.addItem(addCloud)
                menu.addItem(.separator())
                menu.addItem(makeShowHiddenItemsMenuItem(in: .cloud))
                if let restoreAll = makeUnhideAllMenuItem() { menu.addItem(restoreAll) }
                menu.addItem(makeHideSectionMenuItem(.cloud))
            case "sec-vol":
                let ejectAllItem = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.ejectTempDisks", defaultValue: "Eject Temporary Disks"),
                    action: #selector(ctxEjectAllAppDiskImages),
                    keyEquivalent: ""
                )
                ejectAllItem.target = self
                ejectAllItem.applyShortcut(.ejectAllAppDiskImages)
                menu.addItem(ejectAllItem)
                menu.addItem(.separator())
                menu.addItem(makeShowHiddenItemsMenuItem(in: .volumes))
                if let restoreAll = makeUnhideAllMenuItem() { menu.addItem(restoreAll) }
                menu.addItem(makeHideSectionMenuItem(.volumes))
            case "sec-srv", "sec-loc":
                let addSrv = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.connectServerEllipsis", defaultValue: "Connect Server…"),
                    action: #selector(ctxAddServer),
                    keyEquivalent: ""
                )
                addSrv.target = self
                addSrv.applyShortcut(.connectServer)
                menu.addItem(addSrv)
                menu.addItem(.separator())
                menu.addItem(makeShowHiddenItemsMenuItem(in: .remoteServers))
                if let restoreAll = makeUnhideAllMenuItem() { menu.addItem(restoreAll) }
                menu.addItem(makeHideSectionMenuItem(.remoteServers))
            case "sec-tailscale":
                let cfgTS = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.tailscaleSettings", defaultValue: "Tailscale Settings…"),
                    action: #selector(ctxOpenTailscaleSettings),
                    keyEquivalent: ""
                )
                cfgTS.target = self
                menu.addItem(cfgTS)
                let refreshTS = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.refreshTailscaleNodes", defaultValue: "Refresh Tailscale Nodes"),
                    action: #selector(ctxRefreshTailscale),
                    keyEquivalent: ""
                )
                refreshTS.target = self
                menu.addItem(refreshTS)
                let openTS = NSMenuItem(
                    title: GotooL10n.text("sidebar.menu.openSystemTailscale", defaultValue: "Open System Tailscale App"),
                    action: #selector(ctxOpenTailscaleApp),
                    keyEquivalent: ""
                )
                openTS.target = self
                menu.addItem(openTS)
                menu.addItem(.separator())
                menu.addItem(makeShowHiddenItemsMenuItem(in: .tailscale))
                if let restoreAll = makeUnhideAllMenuItem() { menu.addItem(restoreAll) }
                menu.addItem(makeHideSectionMenuItem(.tailscale))
            default:
                menu.addItem(makeShowHiddenItemsMenuItem())
                if let restoreAll = makeUnhideAllMenuItem() { menu.addItem(restoreAll) }
            }
            menu.addItem(makeSidebarSectionsSubmenu())
        default:
            break
        }
    }

    private func makeHideOrUnhideItemMenuItem(for node: SidebarNode) -> NSMenuItem? {
        guard let key = node.hideableItemKey else { return nil }
        let payload = SidebarHideItemPayload(key: key, title: node.title)
        let isHidden = node.isHiddenItem || AppState.shared.isSidebarItemHidden(key: key)
        let item = NSMenuItem(
            title: isHidden
                ? String(format: GotooL10n.text("sidebar.menu.unhideItem", defaultValue: "Unhide \"%@\""), node.title)
                : String(format: GotooL10n.text("sidebar.menu.hideItem", defaultValue: "Hide \"%@\""), node.title),
            action: isHidden ? #selector(ctxUnhideSidebarItem(_:)) : #selector(ctxHideSidebarItem(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = payload
        return item
    }

    private func makeShowHiddenItemsMenuItem(in section: SidebarToggleableSection? = nil) -> NSMenuItem {
        let count = AppState.shared.hiddenSidebarItemCount(in: section)
        let title =
            count > 0
            ? String(format: GotooL10n.text("sidebar.menu.showHiddenItemsCount", defaultValue: "Show Hidden Items (%lld)"), Int64(count))
            : GotooL10n.text("sidebar.menu.showHiddenItems", defaultValue: "Show Hidden Items")
        let item = NSMenuItem(
            title: title,
            action: #selector(ctxToggleShowHiddenSidebarItems),
            keyEquivalent: ""
        )
        item.target = self
        item.state = AppState.shared.settings.showHiddenSidebarItems ? .on : .off
        return item
    }

    private func makeUnhideAllMenuItem() -> NSMenuItem? {
        let total = AppState.shared.settings.hiddenSidebarItemIDs.count
        guard total > 0 else { return nil }
        let item = NSMenuItem(
            title: String(format: GotooL10n.text("sidebar.menu.restoreAllHidden", defaultValue: "Restore All Hidden Items (%lld)"), Int64(total)),
            action: #selector(ctxUnhideAllSidebarItems),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }

    private func makeHideSectionMenuItem(_ section: SidebarToggleableSection) -> NSMenuItem {
        let item = NSMenuItem(
            title: String(format: GotooL10n.text("sidebar.menu.hideSection", defaultValue: "Hide \"%@\" Section"), section.displayTitle),
            action: #selector(ctxHideSidebarSection(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = section.rawValue
        return item
    }

    private func makeSidebarSectionsSubmenu() -> NSMenuItem {
        let sectionsTitle = GotooL10n.text("sidebar.menu.sections", defaultValue: "Sidebar Sections")
        let root = NSMenuItem(title: sectionsTitle, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: sectionsTitle)
        for sec in SidebarToggleableSection.allCases {
            let item = NSMenuItem(
                title: sec.displayTitle,
                action: #selector(ctxToggleSidebarSection(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = sec.rawValue
            item.state = AppState.shared.isSidebarSectionVisible(sec) ? .on : .off
            sub.addItem(item)
        }
        sub.addItem(.separator())
        sub.addItem(makeShowHiddenItemsMenuItem())
        if let restoreAll = makeUnhideAllMenuItem() {
            sub.addItem(restoreAll)
        }
        root.submenu = sub
        return root
    }

    private func makeLocationColorMenuItem(locationKey: String, currentHex: String?) -> NSMenuItem {
        let colorTitle = GotooL10n.text("sidebar.menu.locationColor", defaultValue: "Location Color")
        let root = NSMenuItem(title: colorTitle, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: colorTitle)
        for opt in LocationColorPalette.options {
            let item = NSMenuItem(title: opt.name, action: #selector(ctxPickLocationColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LocationColorPayload(locationKey: locationKey, hex: opt.hex)
            if let color = LocationColorPalette.nsColor(fromHex: opt.hex) {
                item.image = makeColorSwatchImage(color: color)
            }
            if currentHex?.caseInsensitiveCompare(opt.hex) == .orderedSame {
                item.state = .on
            }
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let clearItem = NSMenuItem(
            title: GotooL10n.text("sidebar.menu.defaultClearColor", defaultValue: "Default / Clear"),
            action: #selector(ctxPickLocationColor(_:)),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.representedObject = LocationColorPayload(locationKey: locationKey, hex: nil)
        if currentHex == nil {
            clearItem.state = .on
        }
        sub.addItem(clearItem)
        root.submenu = sub
        return root
    }

    private func makeColorSwatchImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    @objc private func ctxAddCloudDrive() { onAddCloudDrive?() }
    @objc private func ctxAddServer() { onAddServer?() }
    @objc private func ctxSaveWorkspace() { onSaveWorkspace?() }
    @objc private func ctxCreateProjectHub() { onCreateProjectHub?() }
    @objc private func ctxRenameProjectHub(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRenameProjectHub?(id) } }
    @objc private func ctxArchiveProjectHub(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onArchiveProjectHub?(id) } }
    @objc private func ctxRestoreProjectHub(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRestoreProjectHub?(id) } }
    @objc private func ctxDeleteProjectHub(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteProjectHub?(id) } }
    @objc private func ctxToggleBookmarkStar(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onToggleBookmarkStar?(id) } }
    @objc private func ctxLocateBookmark(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onLocateBookmark?(id) } }
    @objc private func ctxRemoveBookmark(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRemoveBookmark?(id) } }
    @objc private func ctxCreateBookmarkCollection() { onCreateBookmarkCollection?() }
    @objc private func ctxRenameBookmarkCollection(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID { onRenameBookmarkCollection?(id) }
    }
    @objc private func ctxDeleteBookmarkCollection(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID { onDeleteBookmarkCollection?(id) }
    }
    @objc private func ctxDeleteWorkspace(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteWorkspace?(id) } }
    @objc private func ctxRunSynclet(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRunSynclet?(id) } }
    @objc private func ctxEditSynclet(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onEditSynclet?(id) } }
    @objc private func ctxToggleSyncletSchedulePaused(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID { onToggleSyncletSchedulePaused?(id) }
    }
    @objc private func ctxCancelSynclet(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCancelSynclet?(id) } }
    @objc private func ctxDeleteSynclet(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteSynclet?(id) } }
    @objc private func ctxRenameSmartFolder(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRenameSmartFolder?(id) } }
    @objc private func ctxEditSmartFolder(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onEditSmartFolder?(id) } }
    @objc private func ctxDuplicateSmartFolder(_ s: NSMenuItem) {
        if let sf = s.representedObject as? SmartFolder { onDuplicateSmartFolder?(sf) }
    }
    @objc private func ctxDeleteSmartFolder(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteSmartFolder?(id) } }
    @objc private func ctxConnectServer(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onConnectServer?(id) } }
    @objc private func ctxConnectServerSFTP(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onConnectServerSFTP?(id) } }
    @objc private func ctxConnectServerSSH(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onConnectServerSSH?(id) } }
    @objc private func ctxOpenExternalSSHForServer(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onOpenExternalSSHForServer?(id) } }
    @objc private func ctxExportServerDroplet(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onExportServerDroplet?(id) } }
    @objc private func ctxDeleteServer(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteServer?(id) } }

    @objc private func ctxConnectSSHConfig(_ s: NSMenuItem) {
        if let alias = s.representedObject as? String,
            let entry = AppState.shared.sshConfigHosts.first(where: { $0.alias == alias })
        {
            onConnectSSHConfigHost?(entry)
        }
    }

    @objc private func ctxOpenSFTPForSSHConfig(_ s: NSMenuItem) {
        if let alias = s.representedObject as? String,
            let entry = AppState.shared.sshConfigHosts.first(where: { $0.alias == alias })
        {
            onOpenSFTPForSSHConfigHost?(entry)
        }
    }

    @objc private func ctxConnectTailscalePrimary(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onConnectTailscaleNode?(tsNode, tsNode.supportsTailscaleSSH, false)
        }
    }

    @objc private func ctxConnectTailscaleOpenSSH(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onConnectTailscaleNode?(tsNode, false, false)
        }
    }

    @objc private func ctxConnectTailscaleSFTP(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onConnectTailscaleNode?(tsNode, false, true)
        }
    }

    @objc private func ctxOpenLocalForTailscaleNode(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onOpenLocalForTailscaleNode?(tsNode)
        }
    }

    @objc private func ctxForceSSHTailscaleNode(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onForceSSHTailscaleNode?(tsNode, tsNode.supportsTailscaleSSH)
        }
    }

    @objc private func ctxConnectTailscaleSMB(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onConnectTailscaleSMB?(tsNode)
        }
    }

    @objc private func ctxSaveTailscaleAsServer(_ s: NSMenuItem) {
        if let tid = s.representedObject as? String,
            let tsNode = AppState.shared.tailscaleStatus.peers.first(where: { $0.id == tid })
        {
            onSaveTailscaleAsServer?(tsNode)
        }
    }

    @objc private func ctxRefreshTailscale() { onRefreshTailscale?() }
    @objc private func ctxOpenTailscaleApp() { onOpenTailscaleApp?() }
    @objc private func ctxOpenTailscaleSettings() { onOpenTailscaleSettings?() }

    @objc private func ctxCopyString(_ s: NSMenuItem) {
        if let text = s.representedObject as? String, !text.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    @objc private func ctxOpenNode(_ s: NSMenuItem) {
        if let node = s.representedObject as? SidebarNode {
            onSelectNode?(node)
        }
    }

    @objc private func ctxOpenCloudAccount(_ s: NSMenuItem) {
        guard let node = s.representedObject as? SidebarNode else { return }
        if let accID = node.cloudAccountID, let onSelectCloudAccount {
            onSelectCloudAccount(accID)
        } else {
            onSelectNode?(node)
        }
    }

    @objc private func ctxOpenInNewTab(_ s: NSMenuItem) {
        guard let node = s.representedObject as? SidebarNode else { return }
        if let onOpenInNewTab {
            onOpenInNewTab(node)
        } else if node.kind == .volume, let path = node.path {
            windowState.addTab(url: URL(fileURLWithPath: path))
        } else if node.kind == .cloudAccount, let accID = node.cloudAccountID {
            onSelectCloudAccount?(accID)
        }
    }

    @objc private func ctxEjectVolume(_ s: NSMenuItem) {
        if let url = s.representedObject as? URL {
            onEjectVolume?(url)
        }
    }

    @objc private func ctxEjectAllAppDiskImages() {
        onEjectAllAppDiskImages?()
    }

    @objc private func ctxEmptyTrash() {
        onEmptyTrash?()
    }

    @objc private func ctxShowVolumeInfo(_ s: NSMenuItem) {
        guard let url = s.representedObject as? URL else { return }
        if let onShowVolumeInfo {
            onShowVolumeInfo(url)
        } else {
            DefaultFileManagerService.shared.revealInFinder([url])
        }
    }

    @objc private func ctxRefreshCloudQuota(_ s: NSMenuItem) {
        guard let id = s.representedObject as? UUID else { return }
        if let onRefreshCloudQuota {
            onRefreshCloudQuota(id)
        } else {
            AppState.shared.refreshCloudQuota(for: id)
        }
    }

    @objc private func ctxReconnectCloudAccount(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID {
            onReconnectCloudAccount?(id)
        }
    }

    @objc private func ctxSignOutCloudAccount(_ s: NSMenuItem) {
        guard let id = s.representedObject as? UUID else { return }
        if let onSignOutCloudAccount {
            onSignOutCloudAccount(id)
        } else {
            AppState.shared.deleteCloudAccount(id: id)
        }
    }

    @objc private func ctxPickLocationColor(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? LocationColorPayload else { return }
        if let onSetLocationColor {
            onSetLocationColor(payload.locationKey, payload.hex)
        } else {
            AppState.shared.setLocationColor(payload.hex, forLocationKey: payload.locationKey)
        }
    }

    @objc private func ctxRevealPath(_ s: NSMenuItem) {
        if let p = s.representedObject as? String {
            DefaultFileManagerService.shared.revealInFinder([URL(fileURLWithPath: p)])
        }
    }

    @objc private func ctxHideSidebarSection(_ s: NSMenuItem) {
        guard let raw = s.representedObject as? String,
            let section = SidebarToggleableSection(rawValue: raw)
        else { return }
        AppState.shared.setSidebarSectionVisible(section, visible: false)
        AppState.shared.setStatus(
            String(
                format: GotooL10n.text(
                    "sidebar.status.sectionHiddenHint",
                    defaultValue: "Hidden sidebar section \"%@\" (re-enable via View › Sidebar Sections or sidebar context menu)"
                ),
                section.displayTitle
            ),
            severity: .info
        )
    }

    @objc private func ctxToggleSidebarSection(_ s: NSMenuItem) {
        guard let raw = s.representedObject as? String,
            let section = SidebarToggleableSection(rawValue: raw)
        else { return }
        let visible = AppState.shared.toggleSidebarSection(section)
        let message =
            visible
            ? String(format: GotooL10n.text("sidebar.status.sectionShown", defaultValue: "Shown sidebar section \"%@\""), section.displayTitle)
            : String(format: GotooL10n.text("sidebar.status.sectionHidden", defaultValue: "Hidden sidebar section \"%@\""), section.displayTitle)
        AppState.shared.setStatus(message, severity: .info)
    }

    @objc private func ctxHideSidebarItem(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? SidebarHideItemPayload else { return }
        AppState.shared.hideSidebarItem(key: payload.key, title: payload.title)
    }

    @objc private func ctxUnhideSidebarItem(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? SidebarHideItemPayload else { return }
        AppState.shared.unhideSidebarItem(key: payload.key, title: payload.title)
    }

    @objc private func ctxToggleShowHiddenSidebarItems() {
        AppState.shared.toggleShowHiddenSidebarItems()
    }

    @objc private func ctxUnhideAllSidebarItems() {
        AppState.shared.unhideAllSidebarItems()
    }
}

private final class SidebarHideItemPayload: NSObject {
    let key: String
    let title: String
    init(key: String, title: String) {
        self.key = key
        self.title = title
    }
}

private final class LocationColorPayload: NSObject {
    let locationKey: String
    let hex: String?
    init(locationKey: String, hex: String?) {
        self.locationKey = locationKey
        self.hex = hex
    }
}

// MARK: - 行与单元格

public final class SidebarRowView: NSTableRowView {
    public var isSectionRow: Bool = false { didSet { if isSectionRow != oldValue { needsDisplay = true } } }
    public var isFirstSectionRow: Bool = false { didSet { if isFirstSectionRow != oldValue { needsDisplay = true } } }
    public var isCompactRail: Bool = false { didSet { if isCompactRail != oldValue { needsDisplay = true } } }
    public var isSidebarFocused: Bool = false { didSet { if isSidebarFocused != oldValue { needsDisplay = true } } }
    public var isSectionExpanded: Bool = true { didSet { if isSectionExpanded != oldValue { needsDisplay = true } } }
    public var hasSectionChildren: Bool = true { didSet { if hasSectionChildren != oldValue { needsDisplay = true } } }
    public var isActionableEmptySection: Bool = false { didSet { if isActionableEmptySection != oldValue { needsDisplay = true } } }
    public var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
            }
        }
    }
    public var springLoadingHighlight: NSSpringLoadingHighlight = .none {
        didSet {
            if springLoadingHighlight != oldValue {
                needsDisplay = true
            }
        }
    }

    public override var isSelected: Bool { didSet { needsDisplay = true } }

    public override func menu(for event: NSEvent) -> NSMenu? {
        (superview as? NSOutlineView)?.menu(for: event) ?? super.menu(for: event)
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        springLoadingHighlight = .none
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isSectionRow {
            if isCompactRail {
                if !isFirstSectionRow {
                    let lineW = min(28, max(16, bounds.width - 30))
                    let lineRect = NSRect(x: floor((bounds.width - lineW) / 2), y: 6, width: lineW, height: 1.0)
                    theme.strokeStrong.scalingAlpha(by: 0.44).setFill()
                    NSBezierPath(roundedRect: lineRect, xRadius: lineRect.height / 2, yRadius: lineRect.height / 2).fill()
                }
                if hasSectionChildren && !isSectionExpanded && isHovered {
                    let side = min(36, max(26, bounds.width - 14))
                    let slotTop: CGFloat = isFirstSectionRow ? 0 : 13
                    let pill = NSRect(
                        x: floor((bounds.width - side) / 2),
                        y: slotTop + 1.5,
                        width: side,
                        height: 25
                    )
                    theme.rowHover.setFill()
                    NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
                }
                return
            }

            guard isHovered || springLoadingHighlight != .none else { return }
            let pill =
                isFirstSectionRow
                ? bounds.insetBy(dx: DesignTokens.sidebarPillInset, dy: 1)
                : NSRect(
                    x: DesignTokens.sidebarPillInset,
                    y: max(0, bounds.height - 23),
                    width: max(20, bounds.width - DesignTokens.sidebarPillInset * 2),
                    height: min(22, bounds.height)
                )
            let sectionPath = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
            if springLoadingHighlight != .none {
                let alpha: CGFloat = springLoadingHighlight == .emphasized ? 0.24 : 0.14
                theme.accent.withAlphaComponent(alpha).setFill()
                sectionPath.fill()
                theme.accent.setStroke()
                sectionPath.lineWidth = springLoadingHighlight == .emphasized ? 1.5 : 1.0
                sectionPath.stroke()
            } else {
                theme.rowHover.scalingAlpha(by: 0.65).setFill()
                sectionPath.fill()
            }
            return
        }

        let pill: NSRect
        if isCompactRail {
            let side = min(36, max(26, bounds.width - 14))
            pill = NSRect(
                x: floor((bounds.width - side) / 2),
                y: 1.5,
                width: side,
                height: max(20, bounds.height - 3)
            )
        } else {
            pill = bounds.insetBy(dx: DesignTokens.sidebarPillInset, dy: 1.5)
        }
        let path = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        if springLoadingHighlight != .none {
            let alpha: CGFloat = springLoadingHighlight == .emphasized ? 0.24 : 0.14
            theme.accent.withAlphaComponent(alpha).setFill()
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = springLoadingHighlight == .emphasized ? 1.5 : 1.0
            path.stroke()
        } else if isSelected {
            if isSidebarFocused {
                theme.rowSelected.setFill()
                path.fill()
            } else {
                theme.sidebarSelected.setFill()
                path.fill()
                theme.tabActiveBorder.scalingAlpha(by: 0.7).setStroke()
                path.lineWidth = DesignTokens.strokeHairline
                path.stroke()
            }
        } else if isHovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}

@MainActor
public final class SidebarCellView: NSTableCellView {

    public var onSectionAction: ((SidebarNode) -> Void)?
    public var onEjectVolume: ((URL) -> Void)?
    internal var onHoverPreviewEnter: ((SidebarNode, SidebarCellView) -> Void)?
    internal var onHoverPreviewExit: ((SidebarCellView) -> Void)?
    internal var onHoverPreviewDismiss: (() -> Void)?
    private var currentNode: SidebarNode?
    private var usesUsageBarLayout = false
    private var usesStackedSubtitleLayout = false
    private var isFirstSection = false
    private var isSectionExpanded = true
    private var isCompactRail = false
    private var indentLevel: Int = 0
    private var typographyTier: TypographyTier = .standard

    internal var titleFrameForTesting: NSRect { titleLabel.frame }
    internal var subtitleFrameForTesting: NSRect { subLabel.frame }
    internal var subtitleTextForTesting: String { subLabel.stringValue }
    internal var subtitleAlignmentForTesting: NSTextAlignment { subLabel.alignment }
    internal var usesStackedSubtitleLayoutForTesting: Bool { usesStackedSubtitleLayout }
    internal var actionButtonFrameForTesting: NSRect { actionBtn.frame }
    internal var ejectButtonFrameForTesting: NSRect { ejectBtn.frame }
    internal var statusIndicatorHiddenForTesting: Bool { statusIndicatorView.isHidden }
    internal var statusIndicatorTextForTesting: String { statusIndicatorView.badgeText }
    internal var statusIndicatorToneForTesting: GotooIndicatorTone { statusIndicatorView.tone }
    internal var statusIndicatorSymbolNameForTesting: String? { statusIndicatorView.symbolName }
    internal func compactTooltipTextForTesting(for node: SidebarNode) -> String { compactTooltipText(for: node) }
    internal var iconContentTintColorForTesting: NSColor? { iconView.contentTintColor }

    private let iconView = SidebarNonInteractiveImageView()
    private let titleLabel = SidebarNonInteractiveTextField(labelWithString: "")
    private let subLabel = SidebarNonInteractiveTextField(labelWithString: "")
    private let actionBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let disclosureView = SidebarNonInteractiveImageView()
    private let ejectBtn = GotooHoverButton(frame: .zero)
    private let statusIndicatorView = SidebarIndicatorBadgeView(frame: .zero)
    private let usageTrackView = NSView(frame: .zero)
    private let usageFillView = NSView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        let titleCell = OpticallyCenteredTextFieldCell(textCell: "")
        titleCell.isEditable = false
        titleCell.isSelectable = false
        titleCell.isBezeled = false
        titleCell.drawsBackground = false
        titleCell.isScrollable = false
        titleCell.usesSingleLineMode = true
        titleCell.lineBreakMode = .byTruncatingTail
        titleLabel.cell = titleCell
        titleLabel.lineBreakMode = .byTruncatingTail
        let subCell = OpticallyCenteredTextFieldCell(textCell: "")
        subCell.alignment = .right
        subCell.lineBreakMode = .byTruncatingTail
        subLabel.cell = subCell
        subLabel.font = DesignTokens.fontMonoDigits(10)
        subLabel.alignment = .right
        subLabel.lineBreakMode = .byTruncatingTail

        actionBtn.isBordered = false
        actionBtn.title = ""
        if let plusImg = NSImage(
            systemSymbolName: "plus",
            accessibilityDescription: GotooL10n.text("sidebar.action.add", defaultValue: "Add")
        ) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let styled = plusImg.withSymbolConfiguration(cfg) ?? plusImg
            styled.isTemplate = true
            actionBtn.image = styled
        }
        actionBtn.target = self
        actionBtn.action = #selector(sectionAddTapped)
        actionBtn.isHidden = true

        disclosureView.imageScaling = .scaleNone
        disclosureView.imageAlignment = .alignCenter
        disclosureView.isHidden = true

        ejectBtn.isBordered = false
        ejectBtn.target = self
        ejectBtn.action = #selector(ejectTapped)
        let ejectTitle = GotooL10n.text("sidebar.menu.eject", defaultValue: "Eject")
        ejectBtn.toolTip = ejectTitle
        ejectBtn.isHidden = true
        if let img = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: ejectTitle) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            ejectBtn.image = styled
        }

        usageTrackView.wantsLayer = true
        usageTrackView.layer?.cornerRadius = DesignTokens.radiusMicro / 2
        usageTrackView.isHidden = true

        usageFillView.wantsLayer = true
        usageFillView.layer?.cornerRadius = DesignTokens.radiusMicro / 2
        usageTrackView.addSubview(usageFillView)

        for v: NSView in [iconView, titleLabel, subLabel, actionBtn, disclosureView, ejectBtn, statusIndicatorView, usageTrackView] {
            addSubview(v)
        }
    }

    public static func isActionableSectionID(_ id: String) -> Bool {
        id == "sec-ws" || id == "sec-cloud" || id == "sec-srv" || id == "sec-loc" || id == "sec-tailscale"
    }

    public var compactSectionTooltip: String? {
        guard let node = currentNode else { return nil }
        if isCompactRail && node.kind == .section && isSectionExpanded {
            return nil
        }
        return compactTooltipText(for: node)
    }

    private func compactCollapsedSectionIconName(for node: SidebarNode) -> String {
        switch node.id {
        case "sec-tag": return "tag.fill"
        case "sec-fav": return "star.fill"
        case "sec-bookmarks": return "bookmark.fill"
        case "sec-hub": return "square.grid.2x2.fill"
        case "sec-hub-archived": return "archivebox.fill"
        case "sec-ws": return "square.stack.3d.up.fill"
        case "sec-cloud": return "icloud.fill"
        case "sec-vol": return "internaldrive.fill"
        case "sec-srv", "sec-loc": return "server.rack"
        case "sec-tailscale": return "bolt.horizontal.circle.fill"
        case "sec-recent": return "clock.arrow.circlepath"
        default: return node.children.first?.iconName ?? "folder.fill"
        }
    }

    public func setExpanded(_ expanded: Bool) {
        isSectionExpanded = expanded
        if isCompactRail, let node = currentNode, node.kind == .section {
            configure(node: node, selected: false, isFirstSection: isFirstSection, isExpanded: expanded, isCompactRail: true)
            return
        }
        let symbol = expanded ? "chevron.down" : "chevron.right"
        disclosureView.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
            symbol,
            pointSize: 9.5,
            weight: .semibold,
            canvasSize: NSSize(width: 11, height: 11),
            accessibilityDescription: expanded
                ? GotooL10n.text("sidebar.section.collapse", defaultValue: "Collapse Section")
                : GotooL10n.text("sidebar.section.expand", defaultValue: "Expand Section")
        )
        disclosureView.contentTintColor = AppState.shared.resolvedTheme.inkTertiary
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard let node = currentNode else { return }
        if isCompactRail {
            if node.kind == .section && isSectionExpanded {
                return
            }
            let tip = compactTooltipText(for: node)
            GotooTooltipController.shared.schedule(
                text: tip,
                for: self,
                anchorRect: compactTooltipAnchorRect(for: node),
                preferredSide: .trailing
            )
            return
        }
        onHoverPreviewEnter?(node, self)
    }

    public func showCompactFocusTooltipIfNeeded() {
        guard isCompactRail, let node = currentNode else { return }
        if node.kind == .section && isSectionExpanded {
            return
        }
        let tip = compactTooltipText(for: node)
        GotooTooltipController.shared.showForFocus(
            text: tip,
            for: self,
            anchorRect: compactTooltipAnchorRect(for: node),
            preferredSide: .trailing
        )
    }

    private func compactTooltipAnchorRect(for node: SidebarNode) -> NSRect {
        let side = min(36, max(26, bounds.width - 14))
        if node.kind == .section {
            return NSRect(x: floor((bounds.width - side) / 2), y: 1.5, width: side, height: 25)
        } else {
            return NSRect(x: floor((bounds.width - side) / 2), y: 1.5, width: side, height: max(20, bounds.height - 3))
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if isCompactRail {
            GotooTooltipController.shared.scheduleHoverHide(for: self)
        } else {
            onHoverPreviewExit?(self)
        }
        super.mouseExited(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        onHoverPreviewDismiss?()
        super.mouseDown(with: event)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        superview?.menu(for: event) ?? super.menu(for: event)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
            onHoverPreviewDismiss?()
        }
    }

    private func compactTooltipText(for node: SidebarNode) -> String {
        if node.kind == .section {
            return String(
                format: GotooL10n.text("sidebar.section.compactTooltip", defaultValue: "%@ · %lld items"),
                node.title,
                Int64(node.children.count)
            )
        }
        if node.kind == .tag {
            return FileService.finderTagAccessibilityLabel(for: node.title)
        }
        let base: String
        if let sub = node.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            base = "\(node.title) · \(sub)"
        } else {
            base = node.title
        }
        if node.isUnavailable && node.kind != .tailscaleNode {
            let missingSuffix =
                node.statusTooltip?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? GotooL10n.text("sidebar.favorite.missingShort", defaultValue: "Not Found")
            if !missingSuffix.isEmpty {
                return "\(base) · \(missingSuffix)"
            }
        }
        return base
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let rail = DesignTokens.sidebarPillInset + DesignTokens.sidebarInnerPadding
        let isSec = (currentNode?.kind == .section)

        if isCompactRail {
            if isSec {
                if !iconView.isHidden {
                    let iconSz: CGFloat = 16
                    iconView.frame = NSRect(
                        x: floor((w - iconSz) / 2),
                        y: floor((28 - iconSz) / 2),
                        width: iconSz,
                        height: iconSz
                    )
                }
                return
            }
            let iconSz: CGFloat = currentNode?.kind == .tag ? 12 : 16
            iconView.frame = NSRect(x: floor((w - iconSz) / 2), y: floor((h - iconSz) / 2), width: iconSz, height: iconSz)
            return
        }

        if isSec {
            let labelY: CGFloat = isFirstSection ? 4 : 5
            let titleY = labelY - 1
            let titleH: CGFloat = max(16, ceil(16 * DesignTokens.activeTextScale))
            let titleMidY = titleY + titleH / 2
            let hasDisclosure = !disclosureView.isHidden
            let hasAction = !actionBtn.isHidden
            if hasDisclosure {
                let discY = round((titleMidY - 5.5) * 2) / 2
                disclosureView.frame = NSRect(x: w - rail - 11, y: discY, width: 11, height: 11)
            }
            if hasAction {
                let target = DesignTokens.minPointerTarget
                let ax = hasDisclosure ? (disclosureView.frame.minX - 4 - target) : (w - rail - target)
                let actY = max(0, min(max(0, h - target), round((titleMidY - target / 2) * 2) / 2))
                actionBtn.frame = NSRect(x: ax, y: actY, width: target, height: target)
            }
            let rightAnchorX: CGFloat
            if hasAction {
                rightAnchorX = actionBtn.frame.minX - 6
            } else if hasDisclosure {
                rightAnchorX = disclosureView.frame.minX - 6
            } else {
                rightAnchorX = w - rail
            }
            let trailingLimit: CGFloat
            if !statusIndicatorView.isHidden {
                let indSize = statusIndicatorView.intrinsicContentSize
                let indW = max(18, indSize.width)
                let indH = max(14, indSize.height)
                let indX = max(rail + 44, rightAnchorX - indW)
                let indY = max(0, min(max(0, h - indH), round((titleMidY - indH / 2) * 2) / 2))
                statusIndicatorView.frame = NSRect(x: indX, y: indY, width: indW, height: indH)
                trailingLimit = indX - 5
            } else {
                statusIndicatorView.frame = .zero
                trailingLimit = rightAnchorX
            }
            titleLabel.frame = NSRect(x: rail, y: titleY, width: max(40, trailingLimit - rail), height: titleH)
            return
        }

        let extraIndent: CGFloat = CGFloat(min(4, max(0, indentLevel - 1))) * 14
        let iconSz: CGFloat = currentNode?.kind == .tag ? 11 : 15
        iconView.frame = NSRect(x: rail + extraIndent + (15 - iconSz) / 2, y: round(((h - iconSz) / 2) * 2) / 2, width: iconSz, height: iconSz)
        let textX: CGFloat = rail + extraIndent + 15 + 8

        let isServerGroup = (currentNode?.kind == .serverGroup)
        let ejectTarget = DesignTokens.minPointerTarget
        let ejectW: CGFloat = ejectBtn.isHidden ? 0 : ejectTarget
        let rightEdge = w - rail
        let ejectX = rightEdge - ejectW
        if !ejectBtn.isHidden {
            let ejectY =
                usesUsageBarLayout
                ? max(0, min(max(0, h - ejectTarget), round((h - 19 + 7.5 - ejectTarget / 2) * 2) / 2))
                : round(((h - ejectTarget) / 2) * 2) / 2
            ejectBtn.frame = NSRect(x: ejectX, y: ejectY, width: ejectTarget, height: ejectTarget)
        }
        let groupDisclosureW: CGFloat = (isServerGroup && !disclosureView.isHidden) ? 15 : 0
        if isServerGroup && !disclosureView.isHidden {
            let discY = round(((h - 11) / 2) * 2) / 2
            disclosureView.frame = NSRect(x: rightEdge - 11, y: discY, width: 11, height: 11)
        }

        let baseSubAvailableRight = ejectBtn.isHidden ? (rightEdge - groupDisclosureW) : (ejectX - 4)
        let subAvailableRight: CGFloat
        if !statusIndicatorView.isHidden {
            let indSize = statusIndicatorView.intrinsicContentSize
            let indW = max(8, indSize.width)
            let indH = max(8, indSize.height)
            let indX = baseSubAvailableRight - indW
            let indY: CGFloat
            if usesUsageBarLayout {
                let s = DesignTokens.activeTextScale
                let titleH = max(15, ceil(15 * s))
                let topY = max(14, h - titleH - 4)
                indY = round((topY + titleH / 2 - indH / 2) * 2) / 2
            } else if usesStackedSubtitleLayout && !subLabel.isHidden {
                let s = DesignTokens.activeTextScale
                let titleH: CGFloat = max(16, ceil(16 * s))
                let subH: CGFloat = max(13, ceil(13 * s))
                let blockH = titleH + 1 + subH
                let blockBottom = round(((h - blockH) / 2) * 2) / 2
                let titleMid = blockBottom + subH + 1 + titleH / 2
                indY = round((titleMid - indH / 2) * 2) / 2
            } else {
                indY = round(((h - indH) / 2) * 2) / 2
            }
            statusIndicatorView.frame = NSRect(x: indX, y: indY, width: indW, height: indH)
            subAvailableRight = indX - 5
        } else {
            statusIndicatorView.frame = .zero
            subAvailableRight = baseSubAvailableRight
        }
        let maxSubForTitle = max(0, subAvailableRight - textX - 72 - 4)
        let rawSubW = ceil(subLabel.intrinsicContentSize.width) + 6
        let subW: CGFloat = subLabel.isHidden ? 0 : min(min(110, max(40, rawSubW)), maxSubForTitle)

        if usesUsageBarLayout {
            let s = DesignTokens.activeTextScale
            let titleH = max(15, ceil(15 * s))
            let subH = max(13, ceil(13 * s))
            let topY = max(14, h - titleH - 4)
            let titleW = max(36, subAvailableRight - textX - (subW > 0 ? subW + 6 : 0))
            titleLabel.frame = NSRect(x: textX, y: topY, width: titleW, height: titleH)
            if !subLabel.isHidden {
                subLabel.frame =
                    subW > 0
                    ? NSRect(x: subAvailableRight - subW, y: topY + max(1, floor((titleH - subH) / 2)), width: subW, height: subH)
                    : .zero
            }
            let trackW = max(24, rightEdge - textX)
            usageTrackView.frame = NSRect(x: textX, y: 8, width: trackW, height: 3)
            let frac = min(1.0, max(0.04, currentNode?.usageFraction ?? 0))
            usageFillView.frame = NSRect(x: 0, y: 0, width: max(3, trackW * CGFloat(frac)), height: 3)
        } else if usesStackedSubtitleLayout && !subLabel.isHidden {
            let s = DesignTokens.activeTextScale
            let fullTextW = max(36, subAvailableRight - textX)
            let titleH: CGFloat = max(16, ceil(16 * s))
            let subH: CGFloat = max(13, ceil(13 * s))
            let lineGap: CGFloat = 1
            let blockH = titleH + lineGap + subH
            let blockBottom = round(((h - blockH) / 2) * 2) / 2
            subLabel.frame = NSRect(x: textX, y: blockBottom, width: fullTextW, height: subH)
            titleLabel.frame = NSRect(x: textX, y: blockBottom + subH + lineGap, width: fullTextW, height: titleH)
        } else {
            let titleW: CGFloat = max(36, subAvailableRight - textX - (subW > 0 ? subW + 6 : 0))
            titleLabel.frame = NSRect(x: textX, y: 0, width: titleW, height: h)
            if !subLabel.isHidden {
                subLabel.frame =
                    subW > 0
                    ? NSRect(x: subAvailableRight - subW, y: 0, width: subW, height: h)
                    : .zero
            }
        }
    }

    public func configure(
        node: SidebarNode,
        selected: Bool,
        isFirstSection: Bool = false,
        isExpanded: Bool = true,
        isCompactRail: Bool = false,
        typographyTier: TypographyTier = .standard,
        indentLevel: Int = 0,
        colorfulIcons: Bool = false,
        themeOverride: ResolvedTheme? = nil
    ) {
        currentNode = node
        self.isFirstSection = isFirstSection
        self.isCompactRail = isCompactRail
        self.typographyTier = typographyTier
        self.indentLevel = indentLevel
        subLabel.font = DesignTokens.typography(for: typographyTier).microMonoFont
        let state = AppState.shared
        let theme = themeOverride ?? state.resolvedTheme
        let isTailscaleRow = (node.kind == .tailscaleNode)
        alphaValue = (node.isHiddenItem || (!isTailscaleRow && node.isUnavailable)) ? 0.50 : 1.0

        if isCompactRail {
            usesUsageBarLayout = false
            usesStackedSubtitleLayout = false
            toolTip = nil
            subLabel.isHidden = true
            ejectBtn.isHidden = true
            statusIndicatorView.isHidden = true
            usageTrackView.isHidden = true
            actionBtn.isHidden = true
            disclosureView.isHidden = true
            titleLabel.isHidden = true
            if node.kind == .section {
                isSectionExpanded = isExpanded
                if isExpanded {
                    iconView.isHidden = true
                    iconView.image = nil
                    GotooTooltipController.shared.hide(for: self)
                } else {
                    iconView.isHidden = false
                    let iconName = compactCollapsedSectionIconName(for: node)
                    if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: node.title) {
                        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                        let configured = img.withSymbolConfiguration(cfg) ?? img
                        configured.isTemplate = true
                        iconView.image = configured
                    }
                    iconView.contentTintColor = theme.inkSecondary
                }
            } else {
                iconView.isHidden = false
                let resolvedIconName = (node.kind == .tag) ? FileService.finderTagSymbolName(for: node.title) : node.iconName
                let baseLabel = (node.kind == .tag) ? FileService.finderTagAccessibilityLabel(for: node.title) : node.title
                let a11yLabel = GotooAccessibilityHelpers.sidebarItemLabel(
                    baseTitle: baseLabel,
                    isHiddenItem: node.isHiddenItem,
                    isUnavailable: node.isUnavailable,
                    isTailscaleRow: isTailscaleRow
                )
                if let img = NSImage(systemSymbolName: resolvedIconName, accessibilityDescription: a11yLabel) {
                    let cfg = NSImage.SymbolConfiguration(pointSize: node.kind == .tag ? 11 : 14, weight: .medium)
                    let configured = img.withSymbolConfiguration(cfg) ?? img
                    configured.isTemplate = true
                    iconView.image = configured
                }
                iconView.setAccessibilityElement(true)
                iconView.setAccessibilityLabel(a11yLabel)
                setAccessibilityLabel(a11yLabel)
                iconView.contentTintColor = SidebarIconColorResolver.resolveIconColor(
                    for: node,
                    colorfulIcons: colorfulIcons,
                    selected: selected,
                    theme: theme
                )
            }
            needsLayout = true
            return
        }

        titleLabel.isHidden = false
        titleLabel.alignment = .left
        if node.kind == .section {
            usesUsageBarLayout = false
            usesStackedSubtitleLayout = false
            toolTip = nil
            iconView.isHidden = true
            subLabel.isHidden = true
            ejectBtn.isHidden = true
            usageTrackView.isHidden = true
            titleLabel.stringValue = node.title
            titleLabel.font = DesignTokens.typography(for: typographyTier).sectionFont
            titleLabel.textColor = theme.sidebarSectionTitle
            let showAction =
                (node.id == "sec-ws" || node.id == "sec-cloud" || node.id == "sec-srv" || node.id == "sec-loc" || node.id == "sec-vol"
                    || node.id == "sec-tailscale")
            actionBtn.isHidden = !showAction
            actionBtn.contentTintColor = theme.inkTertiary
            switch node.id {
            case "sec-ws":
                let saveWsTitle = GotooL10n.text("sidebar.action.saveWorkspace", defaultValue: "Save Workspace")
                actionBtn.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
                    "plus",
                    pointSize: 10.5,
                    weight: .semibold,
                    canvasSize: NSSize(width: 14, height: 14),
                    accessibilityDescription: saveWsTitle
                )
                actionBtn.toolTip = saveWsTitle
            case "sec-cloud":
                let addCloudTitle = GotooL10n.text("sidebar.action.addCloudDrive", defaultValue: "Add Cloud Drive")
                actionBtn.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
                    "plus",
                    pointSize: 10.5,
                    weight: .semibold,
                    canvasSize: NSSize(width: 14, height: 14),
                    accessibilityDescription: addCloudTitle
                )
                actionBtn.toolTip = GotooTooltipController.tooltipText(addCloudTitle, action: .connectCloudDrive)
            case "sec-vol":
                let ejectDisksTitle = GotooL10n.text("sidebar.menu.ejectTempDisks", defaultValue: "Eject Temporary Disks")
                actionBtn.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
                    "eject.circle",
                    pointSize: 11.0,
                    weight: .medium,
                    canvasSize: NSSize(width: 14, height: 14),
                    accessibilityDescription: ejectDisksTitle
                )
                actionBtn.toolTip = GotooTooltipController.tooltipText(ejectDisksTitle, action: .ejectAllAppDiskImages)
            case "sec-tailscale":
                let refreshNodesTitle = GotooL10n.text("sidebar.menu.refreshTailscaleNodes", defaultValue: "Refresh Tailscale Nodes")
                actionBtn.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
                    "arrow.clockwise",
                    pointSize: 10.0,
                    weight: .medium,
                    canvasSize: NSSize(width: 14, height: 14),
                    accessibilityDescription: refreshNodesTitle
                )
                actionBtn.toolTip = refreshNodesTitle
            default:
                let connectSrvTitle = GotooL10n.text("sidebar.menu.connectServer", defaultValue: "Connect Server")
                actionBtn.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
                    "plus",
                    pointSize: 10.5,
                    weight: .semibold,
                    canvasSize: NSSize(width: 14, height: 14),
                    accessibilityDescription: connectSrvTitle
                )
                actionBtn.toolTip = GotooTooltipController.tooltipText(connectSrvTitle, action: .connectServer)
            }
            let showDisclosure = !node.children.isEmpty
            disclosureView.isHidden = !showDisclosure
            if showDisclosure {
                setExpanded(isExpanded)
            }
            statusIndicatorView.configure(
                text: node.statusBadgeText,
                tone: node.statusIndicatorTone,
                symbolName: node.statusSymbolName,
                isSection: true,
                tooltip: node.statusTooltip
            )
        } else {
            iconView.isHidden = false
            actionBtn.isHidden = true
            let showGroupDisclosure = (node.kind == .serverGroup && !node.children.isEmpty)
            disclosureView.isHidden = !showGroupDisclosure
            if showGroupDisclosure {
                setExpanded(isExpanded)
            }
            let resolvedIconName = (node.kind == .tag) ? FileService.finderTagSymbolName(for: node.title) : node.iconName
            let baseLabel = (node.kind == .tag) ? FileService.finderTagAccessibilityLabel(for: node.title) : node.title
            let a11yLabel = GotooAccessibilityHelpers.sidebarItemLabel(
                baseTitle: baseLabel,
                isHiddenItem: node.isHiddenItem,
                isUnavailable: node.isUnavailable,
                isTailscaleRow: isTailscaleRow
            )
            if let img = NSImage(systemSymbolName: resolvedIconName, accessibilityDescription: a11yLabel) {
                let cfg = NSImage.SymbolConfiguration(pointSize: node.kind == .tag ? 10 : 13, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                iconView.image = configured
            }
            iconView.setAccessibilityLabel(a11yLabel)
            setAccessibilityLabel(a11yLabel)

            iconView.contentTintColor = SidebarIconColorResolver.resolveIconColor(
                for: node,
                colorfulIcons: colorfulIcons,
                selected: selected,
                theme: theme
            )

            titleLabel.stringValue = node.title
            titleLabel.font = DesignTokens.typography(for: typographyTier).sidebarItemFont
            titleLabel.textColor =
                (node.kind == .tailscaleNode && node.isOnline == false)
                ? (theme.isDark ? theme.inkSecondary.withAlphaComponent(0.82) : theme.inkSecondary)
                : theme.inkPrimary

            let isEject = (node.kind == .volume && node.isEjectable)
            ejectBtn.isHidden = !isEject
            ejectBtn.contentTintColor = theme.inkSecondary
            statusIndicatorView.configure(
                text: node.statusBadgeText,
                tone: node.statusIndicatorTone,
                symbolName: node.statusSymbolName,
                isSection: false,
                tooltip: node.statusTooltip
            )

            let isCapacityNode = (node.kind == .volume || node.kind == .cloudAccount)
            let spaceMode = state.settings.volumeSpaceDisplay
            if isCapacityNode {
                usesStackedSubtitleLayout = false
                subLabel.alignment = .right
                (subLabel.cell as? NSTextFieldCell)?.alignment = .right
                subLabel.lineBreakMode = .byTruncatingTail
                (subLabel.cell as? NSTextFieldCell)?.lineBreakMode = .byTruncatingTail
                toolTip = nil
                switch spaceMode {
                case .off:
                    usesUsageBarLayout = false
                    subLabel.isHidden = true
                    usageTrackView.isHidden = true
                case .inline:
                    usesUsageBarLayout = false
                    usageTrackView.isHidden = true
                    if let sub = node.subtitle, !sub.isEmpty {
                        subLabel.isHidden = false
                        subLabel.stringValue = sub
                        subLabel.textColor = theme.inkTertiary
                    } else {
                        subLabel.isHidden = true
                    }
                case .usageBar:
                    if let frac = node.usageFraction {
                        usesUsageBarLayout = true
                        usageTrackView.isHidden = false
                        usageTrackView.layer?.backgroundColor = theme.inkPrimary.withAlphaComponent(0.08).cgColor
                        let locationColor = node.locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
                        let fillColor: NSColor
                        if let locationColor {
                            fillColor = locationColor.withAlphaComponent(0.88)
                        } else if frac > 0.90 {
                            fillColor = theme.warning
                        } else {
                            fillColor = theme.accent
                        }
                        usageFillView.layer?.backgroundColor = fillColor.cgColor
                    } else {
                        usesUsageBarLayout = false
                        usageTrackView.isHidden = true
                    }
                    if let sub = node.subtitle, !sub.isEmpty {
                        subLabel.isHidden = false
                        subLabel.stringValue = sub
                        subLabel.textColor = theme.inkTertiary
                    } else {
                        subLabel.isHidden = true
                    }
                }
            } else {
                usesUsageBarLayout = false
                usageTrackView.isHidden = true
                let stacked = node.usesStackedSubtitleLayout
                usesStackedSubtitleLayout = stacked
                subLabel.alignment = stacked ? .left : .right
                (subLabel.cell as? NSTextFieldCell)?.alignment = stacked ? .left : .right
                subLabel.lineBreakMode = stacked ? .byTruncatingMiddle : .byTruncatingTail
                (subLabel.cell as? NSTextFieldCell)?.lineBreakMode = stacked ? .byTruncatingMiddle : .byTruncatingTail
                if let sub = node.subtitle, !sub.isEmpty {
                    subLabel.isHidden = false
                    subLabel.stringValue = sub
                    subLabel.textColor = theme.inkTertiary
                    toolTip = stacked ? "\(node.title)\n\(sub)" : (node.isUnavailable ? node.statusTooltip : nil)
                } else {
                    subLabel.isHidden = true
                    toolTip = node.isUnavailable ? node.statusTooltip : nil
                }
            }
        }
        needsLayout = true
    }

    public func updateSubtitleText(_ subtitle: String?) {
        guard !isCompactRail, let node = currentNode, node.kind != .section else { return }
        let theme = AppState.shared.resolvedTheme
        let isCapacityNode = (node.kind == .volume || node.kind == .cloudAccount)
        let stacked = !isCapacityNode && node.usesStackedSubtitleLayout
        usesStackedSubtitleLayout = stacked
        if let sub = subtitle, !sub.isEmpty {
            subLabel.isHidden = false
            subLabel.stringValue = sub
            subLabel.textColor = theme.inkTertiary
            subLabel.setAccessibilityLabel(sub)
            toolTip = stacked ? "\(node.title)\n\(sub)" : nil
            setAccessibilityValue(sub)
        } else {
            subLabel.isHidden = true
            subLabel.stringValue = ""
            subLabel.setAccessibilityLabel(nil)
            toolTip = nil
            setAccessibilityValue(nil)
        }
        needsLayout = true
    }

    public func updateSelected(_ selected: Bool, node: SidebarNode, isCompactRail: Bool = false) {
        configure(
            node: node, selected: selected, isFirstSection: isFirstSection, isExpanded: isSectionExpanded, isCompactRail: isCompactRail,
            typographyTier: typographyTier, indentLevel: indentLevel)
    }

    @objc private func sectionAddTapped() {
        guard let currentNode else { return }
        onSectionAction?(currentNode)
    }

    @objc private func ejectTapped() {
        guard let currentNode else { return }
        if let url = currentNode.volumeInfo?.url ?? currentNode.path.map({ URL(fileURLWithPath: $0) }) {
            onEjectVolume?(url)
        }
    }
}

@MainActor
private final class SidebarIndicatorBadgeView: NSView {
    private(set) var badgeText: String = ""
    private(set) var tone: GotooIndicatorTone = .none
    private(set) var symbolName: String?
    private var showsPillBackground: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String?, tone: GotooIndicatorTone?, symbolName: String?, isSection: Bool, tooltip: String?) {
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTone = tone ?? .none
        let hasVisual = resolvedTone != .none && (!cleanText.isEmpty || symbolName != nil)
        self.badgeText = cleanText
        self.tone = resolvedTone
        self.symbolName = symbolName
        self.showsPillBackground = isSection && !cleanText.isEmpty
        self.isHidden = !hasVisual
        self.toolTip = tooltip
        setAccessibilityElement(hasVisual)
        setAccessibilityLabel(tooltip ?? (cleanText.isEmpty ? nil : cleanText))
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        guard !isHidden else { return .zero }
        if showsPillBackground {
            let font = DesignTokens.fontMonoDigits(9.5, weight: .semibold)
            let textW = ceil((badgeText as NSString).size(withAttributes: [.font: font]).width)
            let leadW: CGFloat = (symbolName != nil) ? 12 : 0
            let h: CGFloat = max(16, ceil(16 * DesignTokens.activeTextScale))
            return NSSize(width: max(22, ceil(12 + leadW + textW)), height: h)
        }
        if let symbolName, symbolName != "circle.fill" {
            return NSSize(width: 14, height: 14)
        }
        return NSSize(width: 8, height: 8)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, tone != .none else { return }
        let theme = AppState.shared.resolvedTheme
        let tint = theme.indicatorColor(for: tone)
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

        if showsPillBackground {
            let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
            let rawBg = tint.withAlphaComponent(theme.isDark ? 0.22 : 0.14)
            rawBg.setFill()
            path.fill()

            let effectiveSurface = rawBg.composited(over: theme.sidebarBackground)
            let fg = tint.blendedToEnsureContrast(over: effectiveSurface, minimumRatio: 4.5, target: theme.inkPrimary)
            let font = DesignTokens.fontMonoDigits(9.5, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            let resolvedSymbolSize: CGFloat = (symbolName == "circle.fill") ? 5.5 : 9.0
            GotooTextMetrics.drawOpticallyCenteredIconAndText(
                symbolName: symbolName,
                symbolPointSize: resolvedSymbolSize,
                symbolWeight: .semibold,
                title: badgeText,
                attributes: attrs,
                tint: (symbolName == "circle.fill") ? tint : fg,
                in: bounds,
                horizontalInset: 4,
                spacing: 3,
                accessibilityDescription: toolTip,
                isFlipped: false,
                backingScale: scale
            )
            return
        }

        if let symbolName, symbolName != "circle.fill" {
            GotooSymbolMetrics.drawCenteredSymbol(
                symbolName,
                pointSize: 10.5,
                weight: .semibold,
                tint: tint,
                in: bounds,
                accessibilityDescription: toolTip,
                backingScale: scale,
                isFlipped: false
            )
        } else {
            let dotSize: CGFloat = 6.0
            let dotRect = NSRect(
                x: floor((bounds.width - dotSize) / 2),
                y: floor((bounds.height - dotSize) / 2),
                width: dotSize,
                height: dotSize
            )
            tint.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}

extension SidebarRowView: HoverableRowView {}

@MainActor
private final class SidebarOutlineView: NSOutlineView, NSSpringLoadingDestination {
    var isCompactRail: Bool = false
    var onToggleSection: ((SidebarNode) -> Void)?
    var onActivateEmptySection: ((SidebarNode) -> Void)?
    var onCompactCollapsedSectionClick: ((SidebarNode) -> Void)?
    var onReselectNode: ((SidebarNode) -> Void)?
    var onNavigateRight: (() -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onActivateSelected: (() -> Void)?
    var onPrepareContextMenuForRow: ((Int) -> Void)?
    weak var springLoadingDestination: (any NSSpringLoadingDestination)?

    private lazy var hoverController: TableRowHoverController = {
        let controller = TableRowHoverController(tableView: self)
        controller.resolveHover = { [weak self] tableView, candidate, pt in
            guard let self,
                candidate >= 0,
                let rv = tableView.rowView(atRow: candidate, makeIfNecessary: false) as? SidebarRowView
            else {
                return .none
            }
            if self.isCompactRail && rv.isSectionRow {
                if rv.isSectionExpanded {
                    return TableRowHoverResolution(hoveredRow: -1, notifiedRow: candidate)
                }
                if !rv.isFirstSectionRow {
                    let rowRect = tableView.rect(ofRow: candidate)
                    if pt.y < rowRect.minY + 11 {
                        return .none
                    }
                }
            }
            return TableRowHoverResolution(hoveredRow: candidate)
        }
        return controller
    }()

    var onHoverRowChanged: ((Int) -> Void)? {
        get { hoverController.onHoverRowChanged }
        set { hoverController.onHoverRowChanged = newValue }
    }

    var onHoverExited: (() -> Void)? {
        get { hoverController.onHoverExited }
        set { hoverController.onHoverExited = newValue }
    }

    var hoveredRow: Int { hoverController.hoveredRow }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        springLoadingDestination?.springLoadingEntered?(draggingInfo) ?? []
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        springLoadingDestination?.springLoadingUpdated?(draggingInfo) ?? []
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingHighlightChanged(draggingInfo)
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingActivated(activated, draggingInfo: draggingInfo)
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingExited?(draggingInfo)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverController.updateTrackingAreas()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        hoverController.handleSuperviewChanged()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hoverController.handleWindowWillChange(to: newWindow)
    }

    override func reloadData() {
        hoverController.clearHover()
        super.reloadData()
    }

    override func mouseEntered(with event: NSEvent) {
        hoverController.handleMouseEvent(event)
        super.mouseEntered(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        hoverController.handleMouseEvent(event)
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hoverController.handleMouseExited()
        super.mouseExited(with: event)
    }

    func clearHover() {
        hoverController.clearHover()
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        .zero
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let r = super.frameOfCell(atColumn: column, row: row)
        return NSRect(x: 0, y: r.origin.y, width: bounds.width, height: r.size.height)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChanged?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChanged?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 124 where mods.isEmpty:  // Right arrow -> 切入中栏
            onNavigateRight?()
            return
        case 123 where mods.isEmpty:  // Left arrow -> 消费避免误折叠分组
            return
        case 36 where mods.isEmpty, 76 where mods.isEmpty:  // Return / Enter
            onActivateSelected?()
            return
        case 125 where mods.isEmpty && selectedRow < 0:  // Down arrow when no row selected
            if let first = (0..<numberOfRows).first(where: { (item(atRow: $0) as? SidebarNode)?.isSelectable == true }) {
                selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
                scrollRowToVisible(first)
            }
            return
        case 126 where mods.isEmpty && selectedRow < 0:  // Up arrow when no row selected
            if let last = (0..<numberOfRows).reversed().first(where: { (item(atRow: $0) as? SidebarNode)?.isSelectable == true }) {
                selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
                scrollRowToVisible(last)
            }
            return
        default:
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let targetRow = row(at: pt)
        onPrepareContextMenuForRow?(targetRow)
        return self.menu
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: pt)
        if let hitPt = superview?.convert(event.locationInWindow, from: nil) {
            var v = hitTest(hitPt)
            while let cur = v, cur !== self {
                if cur is NSButton || cur is IconToolButton {
                    super.mouseDown(with: event)
                    return
                }
                v = cur.superview
            }
        }
        if clickedRow >= 0,
            let node = item(atRow: clickedRow) as? SidebarNode,
            node.kind == .section || node.kind == .serverGroup
        {
            if node.kind == .serverGroup {
                if !node.children.isEmpty {
                    onToggleSection?(node)
                }
                return
            }
            if isCompactRail {
                if !isItemExpanded(node) && !node.children.isEmpty {
                    onCompactCollapsedSectionClick?(node)
                }
                return
            }
            if !node.children.isEmpty {
                onToggleSection?(node)
            } else {
                onActivateEmptySection?(node)
            }
            return
        }
        let wasAlreadySelected =
            (event.clickCount == 1
                && !event.modifierFlags.contains(.control)
                && clickedRow >= 0
                && clickedRow == selectedRow)
        super.mouseDown(with: event)
        if wasAlreadySelected,
            selectedRow == clickedRow,
            let node = item(atRow: clickedRow) as? SidebarNode,
            node.isSelectable
        {
            onReselectNode?(node)
        }
    }
}

private final class SidebarNonInteractiveTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private final class SidebarNonInteractiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

// MARK: - Favorite Hover Preview Popover

public struct SidebarFavoritePreviewItem: Sendable, Equatable {
    public let url: URL
    public let name: String
    public let modifiedAt: Date?
    public let isDirectory: Bool
    public let symbolName: String

    public init(
        url: URL,
        name: String,
        modifiedAt: Date?,
        isDirectory: Bool,
        symbolName: String
    ) {
        self.url = url
        self.name = name
        self.modifiedAt = modifiedAt
        self.isDirectory = isDirectory
        self.symbolName = symbolName
    }
}

@MainActor
public final class SidebarFavoriteHoverPreviewController: NSObject, NSPopoverDelegate {

    internal var dwellDurationForTesting: Duration = .milliseconds(400)
    internal var animatesForTesting: Bool = true
    internal var fetchItemsOverrideForTesting: ((String, Int) async -> [SidebarFavoritePreviewItem])?

    internal var isPopoverShownForTesting: Bool { popover?.isShown == true }
    internal var displayedItemsForTesting: [SidebarFavoritePreviewItem] { contentController?.items ?? [] }
    internal var hasPendingScheduleForTesting: Bool { hoverShowTask != nil }

    private var popover: NSPopover?
    private var contentController: SidebarFavoritePreviewViewController?
    private weak var activeAnchorView: NSView?
    private var activeNodeID: String?
    private var isPointerInsidePopover = false
    private var hoverShowTask: Task<Void, Never>?
    private var hoverHideTask: Task<Void, Never>?

    public static func isEligibleForHoverPreview(_ node: SidebarNode) -> Bool {
        guard !node.isUnavailable else { return false }
        guard let rawPath = node.path?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawPath.isEmpty,
            !rawPath.contains("://")
        else {
            return false
        }
        switch node.kind {
        case .bookmark:
            if let bm = node.bookmark {
                return !bm.isWebLink && bm.kind != .localFile
            }
            return true
        case .location:
            return true
        default:
            return false
        }
    }

    nonisolated public static func fetchNewestItems(
        atPath path: String,
        maxCount: Int = 5
    ) async -> [SidebarFavoritePreviewItem] {
        guard maxCount > 0, !Task.isCancelled else { return [] }
        let items = await BlockingIOExecutor.run(qos: .utility) { () -> [SidebarFavoritePreviewItem] in
            let dirURL = URL(fileURLWithPath: path)
            let dirKeys: Set<URLResourceKey> = [
                .isDirectoryKey,
                .isReadableKey,
                .volumeIsLocalKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey,
            ]
            guard let dirValues = try? dirURL.resourceValues(forKeys: dirKeys),
                dirValues.isDirectory == true,
                dirValues.isReadable != false
            else {
                return []
            }
            if dirValues.volumeIsLocal == false {
                return []
            }
            if dirValues.isUbiquitousItem == true,
                dirValues.ubiquitousItemDownloadingStatus == .notDownloaded
            {
                return []
            }

            let entryKeys: [URLResourceKey] = [
                .contentModificationDateKey,
                .isDirectoryKey,
                .isHiddenKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey,
                .localizedNameKey,
            ]
            guard
                let contents = try? FileManager.default.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: entryKeys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
            else {
                return []
            }

            var candidates: [SidebarFavoritePreviewItem] = []
            candidates.reserveCapacity(contents.count)
            for itemURL in contents {
                if itemURL.lastPathComponent.hasSuffix(".icloud") {
                    continue
                }
                let values = try? itemURL.resourceValues(forKeys: Set(entryKeys))
                if values?.isHidden == true {
                    continue
                }
                if values?.isUbiquitousItem == true,
                    values?.ubiquitousItemDownloadingStatus == .notDownloaded
                {
                    continue
                }
                let isDir = values?.isDirectory ?? false
                let displayName = values?.localizedName ?? itemURL.lastPathComponent
                let modifiedAt = values?.contentModificationDate
                candidates.append(
                    SidebarFavoritePreviewItem(
                        url: itemURL.standardizedFileURL,
                        name: displayName,
                        modifiedAt: modifiedAt,
                        isDirectory: isDir,
                        symbolName: isDir ? "folder.fill" : "doc"
                    )
                )
            }

            candidates.sort { lhs, rhs in
                let leftDate = lhs.modifiedAt ?? .distantPast
                let rightDate = rhs.modifiedAt ?? .distantPast
                if leftDate != rightDate {
                    return leftDate > rightDate
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            if candidates.count > maxCount {
                return Array(candidates.prefix(maxCount))
            }
            return candidates
        }
        guard !Task.isCancelled else { return [] }
        return items
    }

    public func schedulePreview(
        for node: SidebarNode,
        anchorView: NSView,
        onSelectItem: @escaping (URL, Bool) -> Void
    ) {
        guard Self.isEligibleForHoverPreview(node), let path = node.path else {
            dismissImmediately()
            return
        }
        hoverHideTask?.cancel()
        hoverHideTask = nil

        if activeNodeID == node.id, activeAnchorView === anchorView, popover?.isShown == true {
            return
        }

        hoverShowTask?.cancel()
        hoverShowTask = nil

        if activeNodeID != node.id, popover?.isShown == true {
            popover?.close()
        }

        let targetNodeID = node.id
        let targetTitle = node.title
        let dwell = dwellDurationForTesting
        let fetchOverride = fetchItemsOverrideForTesting
        activeAnchorView = anchorView
        activeNodeID = targetNodeID

        hoverShowTask = Task { @MainActor [weak self, weak anchorView] in
            do {
                try await Task.sleep(for: dwell)
            } catch {
                return
            }
            guard let self,
                !Task.isCancelled,
                let anchorView,
                self.activeAnchorView === anchorView,
                self.activeNodeID == targetNodeID,
                anchorView.window != nil,
                !anchorView.isHiddenOrHasHiddenAncestor
            else {
                return
            }

            let items: [SidebarFavoritePreviewItem]
            if let fetchOverride {
                items = await fetchOverride(path, 5)
            } else {
                items = await Self.fetchNewestItems(atPath: path, maxCount: 5)
            }

            guard !Task.isCancelled,
                self.activeAnchorView === anchorView,
                self.activeNodeID == targetNodeID,
                anchorView.window != nil,
                !anchorView.isHiddenOrHasHiddenAncestor
            else {
                return
            }
            self.hoverShowTask = nil
            self.presentPopover(
                title: targetTitle,
                items: items,
                anchorView: anchorView,
                onSelectItem: onSelectItem
            )
        }
    }

    public func scheduleHide(for anchorView: NSView) {
        if activeAnchorView === anchorView {
            hoverShowTask?.cancel()
            hoverShowTask = nil
        }
        guard popover?.isShown == true else { return }
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isPointerInsidePopover else { return }
            self.dismissImmediately()
        }
    }

    public func dismissImmediately() {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = nil
        isPointerInsidePopover = false
        activeAnchorView = nil
        activeNodeID = nil
        if let popover, popover.isShown {
            popover.close()
        }
    }

    public func applyTheme(_ theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        contentController?.applyTheme(theme)
        if let popover, let contentController {
            popover.contentSize = contentController.preferredContentSize
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        isPointerInsidePopover = false
    }

    private func handlePopoverPointerPresenceChanged(_ inside: Bool) {
        isPointerInsidePopover = inside
        if inside {
            hoverHideTask?.cancel()
            hoverHideTask = nil
        } else if let anchor = activeAnchorView {
            scheduleHide(for: anchor)
        } else {
            dismissImmediately()
        }
    }

    private func presentPopover(
        title: String,
        items: [SidebarFavoritePreviewItem],
        anchorView: NSView,
        onSelectItem: @escaping (URL, Bool) -> Void
    ) {
        guard anchorView.window != nil,
            !anchorView.isHiddenOrHasHiddenAncestor,
            anchorView.bounds.width > 4,
            anchorView.bounds.height > 4
        else {
            return
        }

        let controller: SidebarFavoritePreviewViewController
        if let existing = contentController {
            controller = existing
        } else {
            controller = SidebarFavoritePreviewViewController()
            controller.onPointerPresenceChanged = { [weak self] inside in
                self?.handlePopoverPointerPresenceChanged(inside)
            }
            controller.onDismissByEscape = { [weak self] in
                self?.dismissImmediately()
            }
            contentController = controller
        }

        controller.onSelectItem = { [weak self] url, isDirectory in
            self?.dismissImmediately()
            onSelectItem(url, isDirectory)
        }
        controller.update(folderTitle: title, items: items)
        controller.applyTheme(AppState.shared.resolvedTheme)

        let pop: NSPopover
        if let existing = popover {
            pop = existing
        } else {
            pop = NSPopover()
            pop.behavior = .applicationDefined
            pop.delegate = self
            pop.contentViewController = controller
            popover = pop
        }
        pop.animates = animatesForTesting
        pop.contentSize = controller.preferredContentSize
        if !pop.isShown {
            pop.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxX)
        }
    }
}

@MainActor
private final class SidebarFavoritePreviewRootView: NSView {
    var onPointerPresenceChanged: ((Bool) -> Void)?
    var onDismissByEscape: (() -> Void)?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerPresenceChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerPresenceChanged?(false)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 53 {
            onDismissByEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissByEscape?()
    }
}

@MainActor
private final class SidebarFavoritePreviewItemRowView: NSView {
    private let item: SidebarFavoritePreviewItem
    private let onClick: () -> Void
    private let iconView: GotooCenteredSymbolView
    private let nameLabel: NSTextField
    private let dateLabel: NSTextField
    private var isHovered = false
    private var currentTheme: ResolvedTheme = AppState.shared.resolvedTheme

    init(item: SidebarFavoritePreviewItem, dateText: String, onClick: @escaping () -> Void) {
        self.item = item
        self.onClick = onClick
        self.iconView = GotooCenteredSymbolView(
            symbol: item.symbolName,
            pointSize: 12,
            weight: .medium,
            tintColor: AppState.shared.resolvedTheme.inkSecondary,
            accessibilityLabel: item.name
        )
        self.nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.name,
            font: DesignTokens.fontMedium(12),
            textColor: AppState.shared.resolvedTheme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        self.dateLabel = NSTextField.gotooOpticallyCenteredLabel(
            dateText,
            font: DesignTokens.fontMonoDigits(10.5),
            textColor: AppState.shared.resolvedTheme.inkTertiary,
            alignment: .right,
            lineBreakMode: .byTruncatingTail
        )
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(dateLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(dateText.isEmpty ? item.name : "\(item.name), \(dateText)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        iconView.tintColor = item.isDirectory ? theme.accent : theme.inkSecondary
        nameLabel.textColor = theme.inkPrimary
        dateLabel.textColor = theme.inkTertiary
        updateHoverBackground()
    }

    private func updateHoverBackground() {
        if isHovered {
            layer?.backgroundColor = currentTheme.inkPrimary.withAlphaComponent(currentTheme.isDark ? 0.10 : 0.06).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateHoverBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let padX: CGFloat = 8
        let iconW: CGFloat = 16
        iconView.frame = NSRect(x: padX, y: 0, width: iconW, height: h)

        let dateW: CGFloat = dateLabel.stringValue.isEmpty ? 0 : min(72, ceil(dateLabel.intrinsicContentSize.width) + 6)
        let dateX = w - padX - dateW
        dateLabel.frame = dateW > 0 ? NSRect(x: dateX, y: 0, width: dateW, height: h) : .zero

        let nameX = padX + iconW + 6
        let nameRight = dateW > 0 ? (dateX - 6) : (w - padX)
        nameLabel.frame = NSRect(x: nameX, y: 0, width: max(40, nameRight - nameX), height: h)
    }
}

@MainActor
private final class SidebarFavoritePreviewViewController: NSViewController {

    var onPointerPresenceChanged: ((Bool) -> Void)?
    var onDismissByEscape: (() -> Void)?
    var onSelectItem: ((URL, Bool) -> Void)?

    private(set) var items: [SidebarFavoritePreviewItem] = []
    private var folderTitle: String = ""

    private let rootView = SidebarFavoritePreviewRootView(frame: .zero)
    private let headerIcon = GotooCenteredSymbolView(
        symbol: "folder.fill",
        pointSize: 12,
        weight: .medium
    )
    private let headerLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(12)
    )
    private let divider = BackgroundView(frame: .zero)
    private let emptyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("sidebar.favorite.preview.empty", defaultValue: "No visible items"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .center
    )
    private var rowViews: [SidebarFavoritePreviewItemRowView] = []

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    override func loadView() {
        rootView.onPointerPresenceChanged = { [weak self] inside in
            self?.onPointerPresenceChanged?(inside)
        }
        rootView.onDismissByEscape = { [weak self] in
            self?.onDismissByEscape?()
        }
        rootView.addSubview(headerIcon)
        rootView.addSubview(headerLabel)
        rootView.addSubview(divider)
        rootView.addSubview(emptyLabel)
        view = rootView
    }

    func update(folderTitle: String, items: [SidebarFavoritePreviewItem]) {
        _ = self.view
        self.folderTitle = folderTitle
        self.items = items
        headerLabel.stringValue = folderTitle

        for row in rowViews {
            row.removeFromSuperview()
        }
        rowViews.removeAll()

        let now = Date()
        for item in items {
            let dateText: String
            if let modifiedAt = item.modifiedAt {
                dateText = Self.relativeDateFormatter.localizedString(for: modifiedAt, relativeTo: now)
            } else {
                dateText = ""
            }
            let row = SidebarFavoritePreviewItemRowView(item: item, dateText: dateText) { [weak self] in
                self?.onSelectItem?(item.url, item.isDirectory)
            }
            rowViews.append(row)
            rootView.addSubview(row)
        }

        emptyLabel.isHidden = !items.isEmpty
        layoutContent()
    }

    func applyTheme(_ theme: ResolvedTheme) {
        _ = self.view
        headerIcon.tintColor = theme.accent
        headerLabel.textColor = theme.inkPrimary
        emptyLabel.textColor = theme.inkTertiary
        divider.backgroundColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        for row in rowViews {
            row.applyTheme(theme)
        }
        layoutContent()
    }

    private func layoutContent() {
        let width: CGFloat = 256
        let padX: CGFloat = 10
        let headerH: CGFloat = 28
        let dividerH: CGFloat = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let rowH: CGFloat = 26
        let bodyPadY: CGFloat = 6

        headerIcon.frame = NSRect(x: padX, y: 4, width: 16, height: headerH)
        headerLabel.frame = NSRect(x: padX + 22, y: 4, width: width - padX * 2 - 22, height: headerH)
        let dividerY = 4 + headerH + 2
        divider.frame = NSRect(x: padX, y: dividerY, width: width - padX * 2, height: dividerH)

        var y = dividerY + dividerH + bodyPadY
        if rowViews.isEmpty {
            emptyLabel.frame = NSRect(x: padX, y: y, width: width - padX * 2, height: rowH)
            y += rowH + bodyPadY
        } else {
            emptyLabel.frame = .zero
            for row in rowViews {
                row.frame = NSRect(x: 4, y: y, width: width - 8, height: rowH)
                y += rowH
            }
            y += bodyPadY
        }

        preferredContentSize = NSSize(width: width, height: ceil(y))
        rootView.frame = NSRect(origin: .zero, size: preferredContentSize)
    }
}
