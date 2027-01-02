import AppKit
import GotooAI

/// 统一文件浏览视图容器：承载 列表 / 图标 / 画廊 / 分栏 视图 + Living Folder Brief 摘要条 + 零磁盘 I/O 行内快速筛选条 (`/`)。
@MainActor
public final class FileBrowserView: NSView, NSTextFieldDelegate {

    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onSortChanged: ((SortKey) -> Void)?
    public var onInlineRename: ((FileEntry, String) -> Void)?
    public var onInlineRenameInColumn: ((FileEntry, String, Int) -> Void)?
    public var onRenameRequested: (() -> Void)?
    public var onRequestBatchRename: (() -> Void)?
    public var onCancelOrClearSelection: (() -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onInspectEntry: ((FileEntry) -> Void)?
    public var onQuickActionsBarRequested: ((NSRect) -> Void)?
    public var onFocused: (() -> Void)?
    public var onOrganizeFolder: (() -> Void)?
    public var onDedupeFolder: (() -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var onRetryLoad: (() -> Void)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onSearchFilterQueryChanged: ((String) -> Void)?
    public var onSearchFilterScopeChanged: ((SearchScope) -> Void)?
    public var onSearchFilterMatchContentChanged: ((Bool) -> Void)?
    public var onSearchFilterMenuDidClose: (() -> Void)?
    public var onSaveSmartFolderRequested: (() -> Void)?
    public var onEditSearchCriteriaRequested: (() -> Void)?
    public var onRetryRemoteLoad: (() -> Void)?
    public var onReconnectRemote: (() -> Void)?
    public var onLoadStateAction: ((PaneLoadAction) -> Void)?
    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var onDownloadsGroupBySelected: ((GroupByKey) -> Void)?
    public var onDownloadsTidyRequested: (() -> Void)?
    public var onDownloadsTidyBarDismissed: (() -> Void)?
    public var onExitFlatViewRequested: (() -> Void)?
    public var onOpenHubItem: ((ProjectHubItem) -> Void)?
    public var onSelectHubItem: ((ProjectHubItem?) -> Void)?
    public var onDropURLsToHub: ((UUID, [URL]) -> Void)?
    public var onRemoveHubItem: ((UUID, UUID) -> Void)?
    public var onToggleHubItemStar: ((UUID, UUID) -> Void)?
    public var onLocateHubItem: ((UUID, UUID) -> Void)?
    public var onSetHubItemPinnedSlot: ((UUID, UUID, Int?) -> Void)?
    public var onPinHubItemToNextSlot: ((UUID, UUID) -> Void)?
    public var onRevealHubActivityItem: ((ProjectHubActivityItem) -> Void)?
    public var onAddItemsToHub: ((UUID) -> Void)?
    public var onPasteLinkToHub: ((UUID) -> Void)?
    public var onPerformHubItemAction: ((ProjectHubItem, ProjectHubItemAction) -> Void)?
    public var onHomeNavigateURL: ((URL) -> Void)?
    public var onHomeQuickLookEntry: ((FileEntry) -> Void)?
    public var onHomeTrashEntry: ((FileEntry) -> Void)?
    public var onHomePerformSearch: ((String) -> Void)?
    public var onOpenSmartClean: (() -> Void)?
    public var onAboutMacRefreshRequested: (() -> Void)?
    public var onAboutMacCopiedText: ((String) -> Void)?
    public var onAboutMacCopiedPicture: ((Data) -> Void)?
    public var onAboutMacSavedPNG: ((URL) -> Void)?
    public var onAboutMacSavePNGFailed: ((String) -> Void)?
    public var onAboutMacLayoutModeChanged: ((AboutMacLayoutMode) -> Void)?
    public var onHomeCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
    public var onHomeCustomBackgroundSampleChanged: ((HomeBackdropColorSample?) -> Void)?
    public var onBookmarksCreateCollection: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            loadStateOverlay.announcementService = announcementService
            galleryView.announcementService = announcementService
        }
    }

    public let listView = FileListView(frame: .zero)
    public let iconsView = FileIconsView(frame: .zero)
    public let galleryView = FileGalleryView(frame: .zero)
    public let columnsView = FileColumnsView(frame: .zero)
    public let spatialView = SpatialCanvasView(frame: .zero)
    public let projectHubView = ProjectHubView(frame: .zero)
    public let homeStartView = HomeStartView(frame: .zero)
    public let aboutThisMacView = AboutThisMacView(frame: .zero)
    public let bookmarksView = BookmarksView(frame: .zero)
    public var disableLiveQuickLookView: Bool = false {
        didSet {
            galleryView.disableLiveQuickLookView = disableLiveQuickLookView
            columnsView.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }
    public var cutPaths: Set<String> = [] {
        didSet {
            listView.cutPaths = cutPaths
            iconsView.cutPaths = cutPaths
            galleryView.cutPaths = cutPaths
            columnsView.cutPaths = cutPaths
        }
    }
    public let searchFilterBar = SearchFilterBarView(frame: .zero)
    public let downloadsTidyBar = DownloadsTidyBarView(frame: .zero)
    public let flatViewBar = FlatViewBarView(frame: .zero)
    public let loadStateOverlay = PaneLoadStateOverlayView(frame: .zero)
    public var isDownloadsTidyBarDismissed: Bool = false {
        didSet {
            guard isDownloadsTidyBarDismissed != oldValue else { return }
            if let pane = lastPane {
                updateDownloadsTidyBar(for: pane)
            } else {
                downloadsTidyBar.isHidden = true
            }
            needsLayout = true
        }
    }

    private let quickFilterBar = BackgroundView(frame: .zero)
    private let quickFilterIcon = GotooCenteredSymbolView(
        symbol: "line.3.horizontal.decrease.circle",
        pointSize: 13,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("browser.quickFilter.iconA11y", defaultValue: "Filter")
    )
    private let quickFilterField = GotooFocusAwareTextField(frame: .zero)
    private let quickFilterCount = NSTextField(labelWithString: "")
    private let quickFilterCaseBtn = GotooPillButton(
        title: "Aa",
        style: .ghost,
        isToggleable: true
    )
    private let quickFilterStickyBtn = GotooPillButton(
        title: "",
        symbol: "pin",
        style: .ghost,
        compactIconOnly: true,
        isToggleable: true
    )
    private let quickFilterCloseBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let inlineFormatBar = InlineNewFileFormatBar(frame: .zero)
    private weak var inlineFormatAnchorView: NSView?
    private var inlineFormatApplyPreset: ((NewFileFormatPreset) -> Void)?

    public var isRemoteErrorBannerVisible: Bool {
        !loadStateOverlay.isHidden && loadStateOverlay.loadState.isFailed
    }
    public var displayedRemoteErrorMessage: String? {
        loadStateOverlay.loadState.errorMessage
    }
    public var remoteReconnectButtonTitle: String {
        guard case .failed(let source, _, _, _) = loadStateOverlay.loadState else { return "" }
        switch source {
        case .localDirectory, .localFlatView, .archiveDirectory, .archiveSearch:
            return ""
        case .cloudDirectory, .cloudSearch:
            return GotooL10n.text("browser.remote.reauthorize", defaultValue: "Reauthorize")
        case .webdav, .sftp, .ftp, .s3, .remoteSearch:
            return GotooL10n.text("browser.remote.reconnect", defaultValue: "Reconnect")
        }
    }

    private var currentMode: ViewMode = .list
    private var lastPane: PaneState?
    private var lastDirectoryPath: String = ""
    private var unfilteredEntries: [FileEntry] = []
    private var filterText: String = ""
    private var isQuickFilterOpen = false
    private var isQuickFilterFocused = false
    private var isQuickFilterCaseSensitive = false
    private var isQuickFilterSticky = false
    private var isQuickFilterPatternInvalid = false
    private var isActivePane = true
    private var isMultiPane = false
    private var isUpdatingPane = false
    private var pendingKeyViewLoopRebuild = false
    private var needsEntriesPushOnReveal = false
    public private(set) var typographyTier: TypographyTier = .standard

    public func selectedItemScreenRect() -> NSRect? {
        switch currentMode {
        case .list:
            return listView.selectedItemScreenRect()
        case .icons:
            return iconsView.selectedItemScreenRect()
        case .columns:
            return columnsView.selectedItemScreenRect()
        case .gallery, .spatial:
            return nil
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        quickFilterField.font = scale.controlFont
        quickFilterCount.font = scale.listMetaFont
        quickFilterCaseBtn.font = scale.listMetaFont
        applyQuickFilterTheme()
        listView.setTypographyTier(tier)
        columnsView.setTypographyTier(tier)
        iconsView.setTypographyTier(tier)
        galleryView.setTypographyTier(tier)
        projectHubView.setTypographyTier(tier)
        searchFilterBar.setTypographyTier(tier)
        downloadsTidyBar.setTypographyTier(tier)
        flatViewBar.setTypographyTier(tier)
        loadStateOverlay.setTypographyTier(tier)
        homeStartView.setTypographyTier(tier)
        aboutThisMacView.setTypographyTier(tier)
        inlineFormatBar.setTypographyTier(tier)
        bookmarksView.setTypographyTier(tier)
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        clipsToBounds = true
        for v: NSView in [listView, iconsView, galleryView, columnsView, spatialView, projectHubView, homeStartView, aboutThisMacView, bookmarksView] {
            v.isHidden = true
            addSubview(v)
        }

        // 行内快速筛选条
        quickFilterBar.cornerRadius = DesignTokens.radiusNone
        quickFilterBar.isHidden = true

        quickFilterField.font = DesignTokens.fontSmall(12)
        quickFilterField.cell?.lineBreakMode = .byTruncatingTail
        quickFilterField.placeholderString = GotooL10n.text(
            "browser.quickFilter.placeholder",
            defaultValue: "Quick filter (*, ?, /regex/, !exclude)…"
        )
        quickFilterField.delegate = self
        quickFilterField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isQuickFilterFocused = focused
            self.applyQuickFilterTheme()
        }

        let countCell = OpticallyCenteredTextFieldCell(textCell: "")
        countCell.alignment = .right
        quickFilterCount.cell = countCell
        quickFilterCount.font = DesignTokens.fontMonoDigits(10.5)
        quickFilterCount.alignment = .right

        quickFilterCaseBtn.font = DesignTokens.fontMedium(10.5)
        quickFilterCaseBtn.cornerRadius = 5
        quickFilterCaseBtn.visualHeight = 22
        quickFilterCaseBtn.horizontalPadding = 5
        quickFilterCaseBtn.verticalPadding = 2
        quickFilterCaseBtn.toolTip = GotooL10n.text(
            "browser.quickFilter.caseSensitiveTooltip",
            defaultValue: "Match Case"
        )
        quickFilterCaseBtn.setAccessibilityLabel(
            GotooL10n.text("browser.quickFilter.caseSensitiveA11y", defaultValue: "Match Case")
        )
        quickFilterCaseBtn.target = self
        quickFilterCaseBtn.action = #selector(toggleQuickFilterCaseSensitive)

        quickFilterStickyBtn.symbolPointSize = 11
        quickFilterStickyBtn.cornerRadius = 5
        quickFilterStickyBtn.visualHeight = 22
        quickFilterStickyBtn.horizontalPadding = 4
        quickFilterStickyBtn.verticalPadding = 2
        quickFilterStickyBtn.toolTip = GotooL10n.text(
            "browser.quickFilter.stickyTooltip",
            defaultValue: "Keep Filter Across Folders"
        )
        quickFilterStickyBtn.setAccessibilityLabel(
            GotooL10n.text("browser.quickFilter.stickyA11y", defaultValue: "Keep Filter Across Folders")
        )
        quickFilterStickyBtn.target = self
        quickFilterStickyBtn.action = #selector(toggleQuickFilterSticky)

        quickFilterCloseBtn.isBordered = false
        quickFilterCloseBtn.title = ""
        if let closeImg = GotooSymbolMetrics.configuredImage(
            "xmark.circle.fill",
            pointSize: 12,
            weight: .medium,
            accessibilityDescription: GotooL10n.text("browser.quickFilter.closeA11y", defaultValue: "Close Filter")
        ) {
            closeImg.isTemplate = true
            quickFilterCloseBtn.image = closeImg
        }
        quickFilterCloseBtn.toolTip = GotooL10n.text("browser.quickFilter.closeTooltip", defaultValue: "Close Filter (Esc)")
        quickFilterCloseBtn.setAccessibilityLabel(GotooL10n.text("browser.quickFilter.closeA11y", defaultValue: "Close Filter"))
        quickFilterCloseBtn.target = self
        quickFilterCloseBtn.action = #selector(closeQuickFilter)

        for v: NSView in [quickFilterIcon, quickFilterField, quickFilterCount, quickFilterCaseBtn, quickFilterStickyBtn, quickFilterCloseBtn] {
            quickFilterBar.addSubview(v)
        }
        addSubview(quickFilterBar)

        searchFilterBar.isHidden = true
        searchFilterBar.onQueryChanged = { [weak self] q in
            self?.onSearchFilterQueryChanged?(q)
        }
        searchFilterBar.onScopeChanged = { [weak self] scope in
            self?.onSearchFilterScopeChanged?(scope)
        }
        searchFilterBar.onMatchContentChanged = { [weak self] matchContent in
            self?.onSearchFilterMatchContentChanged?(matchContent)
        }
        searchFilterBar.onSaveSmartFolder = { [weak self] in
            self?.onSaveSmartFolderRequested?()
        }
        searchFilterBar.onEditCriteria = { [weak self] in
            self?.onEditSearchCriteriaRequested?()
        }
        searchFilterBar.onKeyViewLoopNeedsRebuild = { [weak self] in
            guard let self, !self.searchFilterBar.isHidden else { return }
            self.notifyKeyViewLoopNeedsRebuild()
        }
        searchFilterBar.onAddFilterMenuDidClose = { [weak self] in
            self?.onSearchFilterMenuDidClose?()
        }
        addSubview(searchFilterBar)

        downloadsTidyBar.isHidden = true
        downloadsTidyBar.onGroupBySelected = { [weak self] groupBy in
            self?.onDownloadsGroupBySelected?(groupBy)
        }
        downloadsTidyBar.onTidyRequested = { [weak self] in
            self?.onDownloadsTidyRequested?()
        }
        downloadsTidyBar.onDismissRequested = { [weak self] in
            guard let self else { return }
            self.isDownloadsTidyBarDismissed = true
            self.onDownloadsTidyBarDismissed?()
        }
        addSubview(downloadsTidyBar)

        flatViewBar.isHidden = true
        flatViewBar.onExitRequested = { [weak self] in
            self?.onExitFlatViewRequested?()
        }
        addSubview(flatViewBar)

        loadStateOverlay.onAction = { [weak self] action in
            guard let self else { return }
            if let onLoadStateAction = self.onLoadStateAction {
                onLoadStateAction(action)
                return
            }
            switch action {
            case .retry:
                if case .failed(let source, _, _, _) = self.loadStateOverlay.loadState,
                    case .localDirectory = source
                {
                    self.onRetryLoad?()
                } else {
                    self.onRetryRemoteLoad?()
                }
            case .reconnectCloud, .editServer:
                self.onReconnectRemote?()
            case .recoverSSHHostKey:
                self.onRetryRemoteLoad?()
            case .viewProtocolTranscript:
                NotificationCenter.default.post(name: .gotooOpenProtocolTranscript, object: nil)
            case .openSystemSettings:
                if let handler = self.onOpenSystemSettings {
                    handler()
                } else {
                    FileService.openFullDiskAccessSettings()
                }
            case .goUp:
                self.onGoUp?()
            case .clearSearch, .goBack:
                break
            }
        }
        loadStateOverlay.onFocused = { [weak self] in self?.onFocused?() }
        loadStateOverlay.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }
        addSubview(loadStateOverlay)
        listView.onOpen = { [weak self] e in self?.onOpen?(e) }
        listView.onOpenSelectedEntries = { [weak self] ents in self?.onOpenSelectedEntries?(ents) }
        listView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        listView.onSortChanged = { [weak self] k in self?.onSortChanged?(k) }
        listView.onInlineRename = { [weak self] e, n in self?.onInlineRename?(e, n) }
        listView.onInlineRenameFormatBarStart = { [weak self] anchor, initialName, applyPreset in
            self?.presentInlineFormatBar(anchoredTo: anchor, initialName: initialName, applyPreset: applyPreset)
        }
        listView.onInlineRenameFormatCycle = { [weak self] delta in
            self?.cycleInlineFormatPreset(delta: delta) ?? false
        }
        listView.onInlineRenameTextChanged = { [weak self] text in
            self?.syncInlineFormatBarSelection(for: text)
        }
        listView.onInlineRenameEnded = { [weak self] in
            self?.dismissInlineFormatBar()
        }
        listView.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        listView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        listView.onGoUp = { [weak self] in self?.onGoUp?() }
        listView.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        listView.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        listView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        listView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
        listView.onQuickActionsBarRequested = { [weak self] rect in self?.onQuickActionsBarRequested?(rect) }
        listView.onFocused = { [weak self] in self?.onFocused?() }
        listView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        listView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }

        iconsView.onOpen = { [weak self] e in self?.onOpen?(e) }
        iconsView.onOpenSelectedEntries = { [weak self] ents in self?.onOpenSelectedEntries?(ents) }
        iconsView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        iconsView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        iconsView.onGoUp = { [weak self] in self?.onGoUp?() }
        iconsView.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        iconsView.onRenameRequested = { [weak self] in self?.onRenameRequested?() }
        iconsView.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        iconsView.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        iconsView.onInlineRename = { [weak self] e, n in self?.onInlineRename?(e, n) }
        iconsView.onInlineRenameFormatBarStart = { [weak self] anchor, initialName, applyPreset in
            self?.presentInlineFormatBar(anchoredTo: anchor, initialName: initialName, applyPreset: applyPreset)
        }
        iconsView.onInlineRenameFormatCycle = { [weak self] delta in
            self?.cycleInlineFormatPreset(delta: delta) ?? false
        }
        iconsView.onInlineRenameTextChanged = { [weak self] text in
            self?.syncInlineFormatBarSelection(for: text)
        }
        iconsView.onInlineRenameEnded = { [weak self] in
            self?.dismissInlineFormatBar()
        }
        iconsView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        iconsView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        iconsView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
        iconsView.onInspectEntry = { [weak self] entry in self?.onInspectEntry?(entry) }
        iconsView.onQuickActionsBarRequested = { [weak self] rect in self?.onQuickActionsBarRequested?(rect) }
        iconsView.onFocused = { [weak self] in self?.onFocused?() }
        iconsView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }

        galleryView.onOpen = { [weak self] e in self?.onOpen?(e) }
        galleryView.onOpenSelectedEntries = { [weak self] ents in self?.onOpenSelectedEntries?(ents) }
        galleryView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        galleryView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        galleryView.onGoUp = { [weak self] in self?.onGoUp?() }
        galleryView.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        galleryView.onRenameRequested = { [weak self] in self?.onRenameRequested?() }
        galleryView.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        galleryView.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        galleryView.onInlineRename = { [weak self] e, n in self?.onInlineRename?(e, n) }
        galleryView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        galleryView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
        galleryView.onFocused = { [weak self] in self?.onFocused?() }
        galleryView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        galleryView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }

        columnsView.onOpen = { [weak self] e in self?.onOpen?(e) }
        columnsView.onOpenSelectedEntries = { [weak self] ents in self?.onOpenSelectedEntries?(ents) }
        columnsView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        columnsView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        columnsView.onGoUp = { [weak self] in self?.onGoUp?() }
        columnsView.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        columnsView.onRenameRequested = { [weak self] in self?.onRenameRequested?() }
        columnsView.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        columnsView.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        columnsView.onInlineRename = { [weak self] e, n, depth in
            if let handler = self?.onInlineRenameInColumn {
                handler(e, n, depth)
            } else {
                self?.onInlineRename?(e, n)
            }
        }
        columnsView.onInlineRenameFormatBarStart = { [weak self] anchor, initialName, applyPreset in
            self?.presentInlineFormatBar(anchoredTo: anchor, initialName: initialName, applyPreset: applyPreset)
        }
        columnsView.onInlineRenameFormatCycle = { [weak self] delta in
            self?.cycleInlineFormatPreset(delta: delta) ?? false
        }
        columnsView.onInlineRenameTextChanged = { [weak self] text in
            self?.syncInlineFormatBarSelection(for: text)
        }
        columnsView.onInlineRenameEnded = { [weak self] in
            self?.dismissInlineFormatBar()
        }
        columnsView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        columnsView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
        columnsView.onQuickActionsBarRequested = { [weak self] rect in self?.onQuickActionsBarRequested?(rect) }
        columnsView.onFocused = { [weak self] in self?.onFocused?() }
        columnsView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        columnsView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }
        columnsView.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        columnsView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }

        spatialView.onOpen = { [weak self] e in self?.onOpen?(e) }
        spatialView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        spatialView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        spatialView.onFocused = { [weak self] in self?.onFocused?() }
        spatialView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        spatialView.onStashEntries = { [weak self] ents in self?.onStashEntries?(ents) }
        spatialView.onMaterializeCluster = { [weak self] cl, dir in self?.onMaterializeCluster?(cl, dir) }
        spatialView.onRequestRelations = { [weak self] entry, dir in self?.onRequestSpatialRelations?(entry, dir) }
        spatialView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }

        projectHubView.onOpenItem = { [weak self] item in self?.onOpenHubItem?(item) }
        projectHubView.onSelectItem = { [weak self] item in self?.onSelectHubItem?(item) }
        projectHubView.onDropURLs = { [weak self] hubID, urls in self?.onDropURLsToHub?(hubID, urls) }
        projectHubView.onRemoveItem = { [weak self] itemID, hubID in self?.onRemoveHubItem?(hubID, itemID) }
        projectHubView.onToggleStar = { [weak self] itemID, hubID in self?.onToggleHubItemStar?(hubID, itemID) }
        projectHubView.onLocateItem = { [weak self] itemID, hubID in self?.onLocateHubItem?(hubID, itemID) }
        projectHubView.onSetPinnedSlot = { [weak self] itemID, hubID, slot in self?.onSetHubItemPinnedSlot?(hubID, itemID, slot) }
        projectHubView.onPinItemToNextSlot = { [weak self] itemID, hubID in self?.onPinHubItemToNextSlot?(hubID, itemID) }
        projectHubView.onRevealActivityItem = { [weak self] item in self?.onRevealHubActivityItem?(item) }
        projectHubView.onAddItemsRequested = { [weak self] hubID in self?.onAddItemsToHub?(hubID) }
        projectHubView.onPasteLinkRequested = { [weak self] hubID in self?.onPasteLinkToHub?(hubID) }
        projectHubView.onPerformItemAction = { [weak self] item, action in self?.onPerformHubItemAction?(item, action) }
        projectHubView.onFocused = { [weak self] in self?.onFocused?() }
        projectHubView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }

        homeStartView.onNavigateURL = { [weak self] url in self?.onHomeNavigateURL?(url) }
        homeStartView.onOpenEntry = { [weak self] entry in self?.onOpen?(entry) }
        homeStartView.onQuickLookEntry = { [weak self] entry in self?.onHomeQuickLookEntry?(entry) }
        homeStartView.onStashEntry = { [weak self] entry in self?.onStashEntries?([entry]) }
        homeStartView.onTrashEntry = { [weak self] entry in self?.onHomeTrashEntry?(entry) }
        homeStartView.onPerformSearch = { [weak self] query in self?.onHomePerformSearch?(query) }
        homeStartView.onCustomizationChanged = { [weak self] settings in self?.onHomeCustomizationChanged?(settings) }
        homeStartView.onCustomBackgroundSampleChanged = { [weak self] sample in
            self?.onHomeCustomBackgroundSampleChanged?(sample)
        }
        homeStartView.onFocused = { [weak self] in self?.onFocused?() }
        homeStartView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }

        aboutThisMacView.onOpenSmartClean = { [weak self] in self?.onOpenSmartClean?() }
        aboutThisMacView.onRefreshRequested = { [weak self] in self?.onAboutMacRefreshRequested?() }
        aboutThisMacView.onCopiedText = { [weak self] text in self?.onAboutMacCopiedText?(text) }
        aboutThisMacView.onCopiedPicture = { [weak self] data in self?.onAboutMacCopiedPicture?(data) }
        aboutThisMacView.onSavedPNG = { [weak self] url in self?.onAboutMacSavedPNG?(url) }
        aboutThisMacView.onSavePNGFailed = { [weak self] message in self?.onAboutMacSavePNGFailed?(message) }
        aboutThisMacView.onLayoutModeChanged = { [weak self] mode in self?.onAboutMacLayoutModeChanged?(mode) }
        aboutThisMacView.onFocused = { [weak self] in self?.onFocused?() }

        bookmarksView.onOpenURL = { url in
            NSWorkspace.shared.open(url)
        }
        bookmarksView.onToggleStar = { [weak self] id in
            AppState.shared.toggleBookmarkStar(id: id)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onEditTitle = { [weak self] id, title in
            AppState.shared.renameBookmark(id: id, title: title)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onEditTags = { [weak self] id, tags in
            AppState.shared.setBookmarkTags(id: id, tags: tags)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onAssignCollection = { [weak self] id, colID in
            AppState.shared.assignBookmark(id: id, toCollection: colID)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onToggleCollection = { [weak self] id, colID in
            _ = AppState.shared.toggleBookmarkCollection(id: id, collectionID: colID)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onPinToProjectHub = { [weak self] url, hubID in
            _ = AppState.shared.pinURLs([url], toHub: hubID)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onAddLink = { [weak self] url, colID in
            _ = AppState.shared.captureWebBookmark(url: url, collectionID: colID)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onRemoveBookmark = { [weak self] id in
            AppState.shared.removeBookmark(id: id)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onUndoRemoveRequested = { [weak self] in
            guard AppState.shared.undoLastBookmarkRemoval() != nil else { return false }
            self?.refreshBookmarksViewIfVisible()
            return true
        }
        bookmarksView.onEnableGlobalCaptureRequested = { [weak self] in
            _ = AppState.shared.setGlobalBookmarkCaptureEnabled(true)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onPasteURLRequested = { [weak self] colID in
            _ = AppState.shared.captureBookmarkFromClipboard(collectionID: colID)
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onDropWebURLs = { [weak self] urls, colID in
            for url in urls {
                _ = AppState.shared.captureWebBookmark(url: url, collectionID: colID)
            }
            self?.refreshBookmarksViewIfVisible()
        }
        bookmarksView.onLayoutModeChanged = { mode in
            AppState.shared.setBookmarksLayoutMode(mode)
        }
        bookmarksView.onSortOrderChanged = { order in
            AppState.shared.setBookmarksSortOrder(order)
        }
        bookmarksView.onCreateCollectionRequested = { [weak self] in
            self?.onBookmarksCreateCollection?()
        }
        bookmarksView.onFocused = { [weak self] in self?.onFocused?() }
        bookmarksView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }

        let handleEmptyStateAction: (PaneEmptyAction) -> Void = { [weak self] action in
            guard let self else { return }
            if action == .clearFilter {
                self.closeQuickFilter()
            }
            self.onEmptyStateAction?(action)
        }
        listView.onEmptyStateAction = handleEmptyStateAction
        iconsView.onEmptyStateAction = handleEmptyStateAction
        galleryView.onEmptyStateAction = handleEmptyStateAction
        columnsView.onEmptyStateAction = handleEmptyStateAction
        spatialView.onEmptyStateAction = handleEmptyStateAction

        inlineFormatBar.isHidden = true
        inlineFormatBar.onSelectPreset = { [weak self] preset in
            self?.inlineFormatApplyPreset?(preset)
        }
        addSubview(inlineFormatBar)

        showMode(.list)
    }

    public func setActivePane(_ active: Bool) {
        guard isActivePane != active else { return }
        isActivePane = active
        needsLayout = true
    }

    public func setMultiPane(_ multiPane: Bool) {
        guard isMultiPane != multiPane else { return }
        isMultiPane = multiPane
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let barH: CGFloat = isQuickFilterOpen ? 30 : 0
        let showSearchBar =
            (lastPane?.isSearchFilterBarVisible == true)
            || (lastPane?.isSearching == true)
            || (lastPane?.activeSmartFolderID != nil)
        let searchBarH: CGFloat = showSearchBar ? SearchFilterBarView.barHeight : 0

        let wasSearchBarHidden = searchFilterBar.isHidden
        searchFilterBar.isHidden = !showSearchBar
        if wasSearchBarHidden != searchFilterBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        if showSearchBar {
            searchFilterBar.frame = NSRect(x: 0, y: max(barH, bounds.height - searchBarH), width: bounds.width, height: searchBarH)
        } else {
            searchFilterBar.frame = .zero
        }

        let showDownloadsBar = shouldShowDownloadsTidyBar(for: lastPane)
        let downloadsBarH: CGFloat = showDownloadsBar ? DownloadsTidyBarView.barHeight : 0
        let wasDownloadsBarHidden = downloadsTidyBar.isHidden
        downloadsTidyBar.isHidden = !showDownloadsBar
        if wasDownloadsBarHidden != downloadsTidyBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        if showDownloadsBar {
            let downloadsY = max(barH, bounds.height - searchBarH - downloadsBarH)
            downloadsTidyBar.frame = NSRect(x: 0, y: downloadsY, width: bounds.width, height: downloadsBarH)
        } else {
            downloadsTidyBar.frame = .zero
        }

        let showFlatViewBar = shouldShowFlatViewBar(for: lastPane)
        let flatViewBarH: CGFloat = showFlatViewBar ? FlatViewBarView.barHeight : 0
        let wasFlatViewBarHidden = flatViewBar.isHidden
        flatViewBar.isHidden = !showFlatViewBar
        if wasFlatViewBarHidden != flatViewBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        if showFlatViewBar {
            let flatViewY = max(barH, bounds.height - searchBarH - downloadsBarH - flatViewBarH)
            flatViewBar.frame = NSRect(x: 0, y: flatViewY, width: bounds.width, height: flatViewBarH)
        } else {
            flatViewBar.frame = .zero
        }

        quickFilterBar.isHidden = !isQuickFilterOpen
        quickFilterBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barH)
        if isQuickFilterOpen {
            let btnSide = DesignTokens.minPointerTarget
            let btnY = floor((barH - btnSide) / 2)
            let btnGap: CGFloat = 2
            quickFilterIcon.frame = NSRect(x: 10, y: 0, width: 16, height: barH)
            quickFilterCloseBtn.frame = NSRect(x: bounds.width - btnSide - 4, y: btnY, width: btnSide, height: btnSide)
            quickFilterStickyBtn.frame = NSRect(
                x: quickFilterCloseBtn.frame.minX - btnGap - btnSide,
                y: btnY,
                width: btnSide,
                height: btnSide
            )
            let caseBtnW = max(btnSide, ceil(quickFilterCaseBtn.intrinsicContentSize.width))
            quickFilterCaseBtn.frame = NSRect(
                x: quickFilterStickyBtn.frame.minX - btnGap - caseBtnW,
                y: btnY,
                width: caseBtnW,
                height: btnSide
            )
            let countW: CGFloat = 78
            let fieldX: CGFloat = 32
            let showCount = (quickFilterCaseBtn.frame.minX - 6 - countW - 6 - fieldX) >= 60
            quickFilterCount.isHidden = !showCount
            if showCount {
                quickFilterCount.frame = NSRect(x: quickFilterCaseBtn.frame.minX - 6 - countW, y: 0, width: countW, height: barH)
                quickFilterField.frame = NSRect(x: fieldX, y: 0, width: max(60, quickFilterCount.frame.minX - fieldX - 6), height: barH)
            } else {
                quickFilterField.frame = NSRect(x: fieldX, y: 0, width: max(40, quickFilterCaseBtn.frame.minX - fieldX - 6), height: barH)
            }
        }
        let contentFrame = NSRect(x: 0, y: barH, width: bounds.width, height: max(0, bounds.height - barH - searchBarH - downloadsBarH - flatViewBarH))
        let preferredBannerH = loadStateOverlay.preferredTopBannerHeight(forWidth: contentFrame.width)
        let bannerH = min(contentFrame.height, max(0, preferredBannerH))
        if bannerH > 0 {
            let fileViewsFrame = NSRect(
                x: contentFrame.minX,
                y: contentFrame.minY,
                width: contentFrame.width,
                height: max(0, contentFrame.height - bannerH)
            )
            let bannerFrame = NSRect(
                x: contentFrame.minX,
                y: contentFrame.maxY - bannerH,
                width: contentFrame.width,
                height: bannerH
            )
            for v in fileViews {
                v.frame = fileViewsFrame
            }
            loadStateOverlay.frame = bannerFrame
        } else {
            for v in fileViews {
                v.frame = contentFrame
            }
            loadStateOverlay.frame = contentFrame
        }
        if !inlineFormatBar.isHidden {
            repositionInlineFormatBar()
        }
    }

    private var fileViews: [NSView] {
        [listView, iconsView, galleryView, columnsView, spatialView, projectHubView, homeStartView, aboutThisMacView, bookmarksView]
    }

    public var isShowingProjectHubView: Bool {
        lastPane.map { ProjectHubLocationURL.isHubURL($0.currentURL) } == true
            && lastPane?.isSearching != true
            && lastPane?.activeSmartFolderID == nil
    }

    public var isShowingHomeStartView: Bool {
        lastPane?.isShowingHome == true
            && lastPane?.isSearching != true
            && lastPane?.activeSmartFolderID == nil
    }

    public var isShowingAboutThisMacView: Bool {
        lastPane?.isShowingAboutMac == true
            && lastPane?.isSearching != true
            && lastPane?.activeSmartFolderID == nil
    }

    public var isShowingBookmarksView: Bool {
        lastPane?.isShowingBookmarks == true
            && lastPane?.isSearching != true
            && lastPane?.activeSmartFolderID == nil
    }

    public func refreshBookmarksViewIfVisible() {
        guard let pane = lastPane, let target = BookmarksLocationURL.parse(pane.currentURL) else { return }
        let settings = AppState.shared.settings
        bookmarksView.update(
            target: target,
            bookmarks: settings.bookmarks,
            collections: settings.bookmarkCollections,
            projectHubs: settings.projectHubs.filter { !$0.isArchived },
            layoutMode: settings.bookmarksLayoutMode,
            sortOrder: settings.bookmarksSortOrder
        )
    }

    private func isResponderInsideFileViews(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        return fileViews.contains { fileView in
            view === fileView || view.isDescendant(of: fileView)
        }
    }

    public func showMode(_ mode: ViewMode, pushEntries: Bool = true) {
        let modeChanged = (currentMode != mode)
        currentMode = mode
        let isHub = isShowingProjectHubView
        let hasLocalError = (lastPane?.localLoadError != nil)
        let isCovered = hasLocalError || loadStateOverlay.isFullPaneOverlay
        let showingHome = isShowingHomeStartView
        let showingAboutMac = isShowingAboutThisMacView
        let showingBookmarks = isShowingBookmarksView
        let showingSpecial = isHub || showingHome || showingAboutMac || showingBookmarks
        let hideHub = isCovered || !isHub
        projectHubView.isHidden = hideHub
        if hideHub {
            projectHubView.stopActivityMonitoring()
        }
        homeStartView.isHidden = isCovered || isHub || !showingHome
        aboutThisMacView.isHidden = isCovered || isHub || showingHome || !showingAboutMac
        if !aboutThisMacView.isHidden {
            aboutThisMacView.setLayoutMode(AppState.shared.settings.aboutMacLayoutMode)
        }
        bookmarksView.isHidden = isCovered || isHub || showingHome || showingAboutMac || !showingBookmarks
        listView.isHidden = isCovered || showingSpecial || (mode != .list)
        iconsView.isHidden = isCovered || showingSpecial || (mode != .icons)
        galleryView.isHidden = isCovered || showingSpecial || (mode != .gallery)
        columnsView.isHidden = isCovered || showingSpecial || (mode != .columns)
        spatialView.isHidden = isCovered || showingSpecial || (mode != .spatial)
        if modeChanged || isCovered || showingSpecial {
            dismissInlineFormatBar()
        }
        if !isCovered && !showingSpecial && pushEntries && (modeChanged || needsEntriesPushOnReveal) {
            needsEntriesPushOnReveal = false
            pushEntriesToActiveView()
        }
    }

    private func notifyKeyViewLoopNeedsRebuild() {
        if isUpdatingPane {
            pendingKeyViewLoopRebuild = true
            return
        }
        onKeyViewLoopNeedsRebuild?()
    }

    public func update(pane: PaneState) {
        let wasFullPaneOverlay = loadStateOverlay.isFullPaneOverlay
        let previousDisplayedActions = loadStateOverlay.displayedActions
        let hadFocusInLoadStateOverlay: Bool = {
            guard wasFullPaneOverlay, let responder = window?.firstResponder as? NSView else { return false }
            return responder === loadStateOverlay || responder.isDescendant(of: loadStateOverlay)
        }()
        let wasResponderInFileView = isResponderInsideFileViews(window?.firstResponder)
        let wasResponderOnLoadStateOverlay = (window?.firstResponder as? NSView) === loadStateOverlay
        isUpdatingPane = true
        pendingKeyViewLoopRebuild = false
        defer { isUpdatingPane = false }

        let newPath = pane.currentURL.isFileURL ? pane.currentURL.path : pane.currentURL.absoluteString
        let shouldResetQuickFilter =
            isQuickFilterOpen
            && (pane.localLoadError != nil || (newPath != lastDirectoryPath && !isQuickFilterSticky))
        if shouldResetQuickFilter {
            lastDirectoryPath = newPath
            filterText = ""
            quickFilterField.stringValue = ""
            isQuickFilterOpen = false
            announcementService.cancelPending(for: .quickFilter)
        } else {
            if newPath != lastDirectoryPath {
                announcementService.cancelPending(for: .quickFilter)
            }
            lastDirectoryPath = newPath
        }
        lastPane = pane
        unfilteredEntries = pane.entries
        let isSearchOrSmart = pane.isSearching || pane.activeSmartFolderID != nil
        listView.setSearchResultsMode(isSearchOrSmart)
        listView.setFlatViewMode(pane.isFlatViewActive)
        iconsView.isSearchResultsMode = isSearchOrSmart
        listView.currentDirectory = pane.currentURL
        iconsView.currentDirectory = pane.currentURL
        iconsView.syncIconScaleFromSettings(for: pane.currentURL)
        galleryView.currentDirectory = pane.currentURL
        columnsView.currentDirectory = pane.currentURL
        let isReadOnlySF = pane.activeRawSpotlightPredicate != nil
        let searchBackend = pane.searchBackend
        let wasSearchBarHidden = searchFilterBar.isHidden
        let showSearchBar = pane.isSearchFilterBarVisible || pane.isSearching || (pane.activeSmartFolderID != nil)
        searchFilterBar.isHidden = !showSearchBar
        if wasSearchBarHidden != searchFilterBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        searchFilterBar.update(
            queryText: pane.searchQuery,
            scope: searchBackend.normalizedScope(pane.searchScope),
            matchContent: pane.searchMatchContent,
            searchBackend: searchBackend,
            isReadOnlySmartFolder: isReadOnlySF,
            ruleGroup: pane.activeSearchRuleGroup
        )
        updateDownloadsTidyBar(for: pane)
        updateFlatViewBar(for: pane)
        columnsView.currentArchiveAllEntries = pane.archiveAllEntries
        loadStateOverlay.update(state: pane.loadState, hasEntries: !pane.entries.isEmpty)
        if let hubID = ProjectHubLocationURL.parse(pane.currentURL) {
            projectHubView.update(hub: AppState.shared.projectHub(id: hubID))
        }
        if let bookmarksTarget = BookmarksLocationURL.parse(pane.currentURL) {
            let settings = AppState.shared.settings
            bookmarksView.update(
                target: bookmarksTarget,
                bookmarks: settings.bookmarks,
                collections: settings.bookmarkCollections,
                projectHubs: settings.projectHubs.filter { !$0.isArchived },
                layoutMode: settings.bookmarksLayoutMode,
                sortOrder: settings.bookmarksSortOrder
            )
        }
        showMode(pane.viewMode, pushEntries: false)
        if isShowingProjectHubView || isShowingBookmarksView {
            needsEntriesPushOnReveal = false
        } else if pane.localLoadError == nil && !loadStateOverlay.isFullPaneOverlay {
            needsEntriesPushOnReveal = false
            pushEntriesToActiveView()
        } else {
            needsEntriesPushOnReveal = true
        }
        let overlayFocusStateChanged =
            (wasFullPaneOverlay != loadStateOverlay.isFullPaneOverlay)
            || (previousDisplayedActions != loadStateOverlay.displayedActions)
        if overlayFocusStateChanged {
            notifyKeyViewLoopNeedsRebuild()
        }
        if loadStateOverlay.isFullPaneOverlay {
            if wasResponderInFileView
                || isResponderInsideFileViews(window?.firstResponder)
                || (wasResponderOnLoadStateOverlay && !loadStateOverlay.visibleActionButtons.isEmpty)
            {
                loadStateOverlay.focusPrimaryAction()
            }
        }
        needsLayout = true
        isUpdatingPane = false
        let needsRebuild = pendingKeyViewLoopRebuild
        pendingKeyViewLoopRebuild = false
        if needsRebuild {
            onKeyViewLoopNeedsRebuild?()
        }
        if hadFocusInLoadStateOverlay && !loadStateOverlay.isFullPaneOverlay {
            focusContentView()
        }
    }

    private func pushEntriesToActiveView() {
        let theme = AppState.shared.resolvedTheme
        let matcher = QuickFilterMatcher(query: filterText, caseSensitive: isQuickFilterCaseSensitive)
        isQuickFilterPatternInvalid = matcher.isInvalid

        let displayed: [FileEntry]
        let emptyHint: String?
        let emptyStateQuery: String
        let countText: String

        if !matcher.isActive {
            displayed = unfilteredEntries
            emptyHint = nil
            emptyStateQuery = ""
            countText = String(
                format: GotooL10n.text("browser.quickFilter.totalCountFormat", defaultValue: "%lld items"),
                Int64(unfilteredEntries.count)
            )
            quickFilterCount.textColor = theme.inkSecondary
            quickFilterCount.stringValue = countText
            announcementService.cancelPending(for: .quickFilter)
        } else if matcher.isInvalid {
            displayed = unfilteredEntries
            emptyHint = nil
            emptyStateQuery = ""
            countText = GotooL10n.text("browser.quickFilter.invalidRegex", defaultValue: "Invalid regex")
            quickFilterCount.textColor = theme.danger
            if isQuickFilterOpen {
                quickFilterCount.setAccessibleStatus(
                    countText,
                    priority: .low,
                    channel: .quickFilter,
                    service: announcementService,
                    element: window ?? self,
                    announcementMessage: countText
                )
            } else {
                quickFilterCount.stringValue = countText
                announcementService.cancelPending(for: .quickFilter)
            }
        } else {
            displayed = unfilteredEntries.filter { matcher.matches($0.name) }
            emptyStateQuery = matcher.normalizedQuery
            emptyHint = String(
                format: GotooL10n.text("browser.quickFilter.noMatchFormat", defaultValue: "No items matching \"%@\""),
                matcher.normalizedQuery
            )
            countText = "\(displayed.count)/\(unfilteredEntries.count)"
            quickFilterCount.textColor = theme.inkSecondary
            if isQuickFilterOpen {
                let announcementText =
                    displayed.isEmpty
                    ? (emptyHint ?? GotooL10n.text("browser.quickFilter.noMatch", defaultValue: "No matching items"))
                    : String(
                        format: GotooL10n.text("browser.quickFilter.filteredCountFormat", defaultValue: "Filtered %lld / %lld items"),
                        Int64(displayed.count),
                        Int64(unfilteredEntries.count)
                    )
                quickFilterCount.setAccessibleStatus(
                    countText,
                    priority: .low,
                    channel: .quickFilter,
                    service: announcementService,
                    element: window ?? self,
                    announcementMessage: announcementText
                )
            } else {
                quickFilterCount.stringValue = countText
                announcementService.cancelPending(for: .quickFilter)
            }
        }

        let settings = AppState.shared.settings
        let sortKey = lastPane?.sortKey ?? settings.defaultSortKey
        let asc = lastPane?.sortAscending ?? settings.defaultSortAscending
        let groupBy = lastPane?.groupBy ?? settings.defaultGroupBy
        let placement = settings.folderPlacement
        let emptyState = resolveEmptyState(quickFilterQuery: emptyStateQuery)
        let snippets = lastPane?.searchSnippets ?? [:]

        switch currentMode {
        case .list:
            listView.setEntries(
                displayed,
                sortKey: sortKey,
                ascending: asc,
                groupBy: groupBy,
                folderPlacement: placement,
                emptyMessage: emptyHint,
                emptyState: emptyState,
                contentSnippets: snippets
            )
        case .icons:
            iconsView.setEntries(
                displayed,
                sortKey: sortKey,
                ascending: asc,
                groupBy: groupBy,
                folderPlacement: placement,
                emptyMessage: emptyHint,
                emptyState: emptyState
            )
        case .gallery:
            galleryView.setEntries(displayed, emptyMessage: emptyHint, emptyState: emptyState)
        case .columns:
            let contextKey: String?
            if let pane = lastPane {
                let baseKey =
                    pane.currentURL.isFileURL
                    ? pane.currentURL.standardizedFileURL.path
                    : pane.currentURL.absoluteString
                contextKey = pane.isSearching ? "search:\(pane.searchQuery)|\(baseKey)" : baseKey
            } else {
                contextKey = nil
            }
            columnsView.setEntries(
                displayed,
                sortKey: sortKey,
                ascending: asc,
                groupBy: groupBy,
                folderPlacement: placement,
                contextKey: contextKey,
                emptyState: emptyState
            )
        case .spatial:
            let dir = lastPane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            spatialView.setEntries(displayed, directory: dir, emptyState: emptyState)
        }
    }

    private func resolveEmptyState(quickFilterQuery: String) -> PaneEmptyState {
        let pane = lastPane
        let searchBackend = pane?.searchBackend ?? .local
        let isLocalDirect =
            pane.map {
                $0.activeCloudAccountID == nil
                    && $0.activeServerID == nil
                    && $0.activeArchiveURL == nil
                    && $0.currentURL.isFileURL
            } ?? false
        let isTrash = isLocalDirect && pane.map { FileService.isTrashDirectory($0.currentURL) } == true
        let isReadOnly: Bool = {
            guard let pane else { return false }
            if pane.activeArchiveURL != nil {
                return true
            }
            if isLocalDirect && !isTrash && !pane.isSearching {
                return !FileManager.default.isWritableFile(atPath: pane.currentURL.path)
            }
            return false
        }()
        let canPaste = !isReadOnly && !isTrash && AppState.shared.clipboardService.hasPasteableContent
        return PaneEmptyState.resolve(
            quickFilterQuery: quickFilterQuery,
            isSearching: pane?.isSearching ?? false,
            searchQuery: pane?.searchQuery ?? "",
            searchScope: pane.map { searchBackend.normalizedScope($0.searchScope) } ?? .currentFolder,
            searchMatchContent: pane?.searchMatchContent ?? false,
            allowsMatchContent: searchBackend.allowsMatchContent,
            allowsSpotlightScope: searchBackend.availableScopes.contains(.spotlight),
            isTrashDirectory: isTrash,
            hiddenItemCount: pane?.hiddenItemCount ?? 0,
            showHiddenFiles: AppState.shared.settings.showHiddenFiles,
            isReadOnly: isReadOnly,
            canPaste: canPaste
        )
    }

    public func openQuickFilter() {
        onFocused?()
        isQuickFilterOpen = true
        applyQuickFilterTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(quickFilterField)
        if let editor = quickFilterField.currentEditor() {
            editor.selectAll(nil)
        } else {
            quickFilterField.selectText(nil)
        }
        pushEntriesToActiveView()
    }

    @objc public func closeQuickFilter() {
        isQuickFilterOpen = false
        filterText = ""
        quickFilterField.stringValue = ""
        announcementService.cancelPending(for: .quickFilter)
        pushEntriesToActiveView()
        needsLayout = true
        focusContentView()
    }

    @objc private func toggleQuickFilterCaseSensitive() {
        isQuickFilterCaseSensitive.toggle()
        quickFilterCaseBtn.isToggledOn = isQuickFilterCaseSensitive
        pushEntriesToActiveView()
    }

    @objc private func toggleQuickFilterSticky() {
        isQuickFilterSticky.toggle()
        quickFilterStickyBtn.isToggledOn = isQuickFilterSticky
        quickFilterStickyBtn.symbolName = isQuickFilterSticky ? "pin.fill" : "pin"
    }

    internal func setQuickFilterQueryForTesting(_ query: String) {
        quickFilterField.stringValue = query
        filterText = query
        pushEntriesToActiveView()
    }

    internal func setQuickFilterCaseSensitiveForTesting(_ enabled: Bool) {
        isQuickFilterCaseSensitive = enabled
        quickFilterCaseBtn.isToggledOn = enabled
        pushEntriesToActiveView()
    }

    internal func setQuickFilterStickyForTesting(_ enabled: Bool) {
        isQuickFilterSticky = enabled
        quickFilterStickyBtn.isToggledOn = enabled
        quickFilterStickyBtn.symbolName = enabled ? "pin.fill" : "pin"
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === quickFilterField {
            isQuickFilterFocused = true
            applyQuickFilterTheme()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === quickFilterField {
            if quickFilterField.isUpdatingPlaceholder { return }
            isQuickFilterFocused = false
            applyQuickFilterTheme()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === quickFilterField {
            filterText = quickFilterField.stringValue
            pushEntriesToActiveView()
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closeQuickFilter()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            focusContentView()
            return true
        }
        return false
    }

    public func selectURLs(_ urls: Set<URL>) {
        switch currentMode {
        case .list: listView.selectURLs(urls)
        case .icons: iconsView.selectURLs(urls)
        case .gallery: galleryView.selectURLs(urls)
        case .columns: columnsView.selectURLs(urls)
        case .spatial: spatialView.selectURLs(urls)
        }
    }

    public var selectedEntries: [FileEntry] {
        switch currentMode {
        case .list: return listView.selectedEntries
        case .icons: return iconsView.selectedEntries
        case .gallery: return galleryView.selectedEntries
        case .columns: return columnsView.selectedEntries
        case .spatial: return spatialView.selectedEntries
        }
    }

    @discardableResult
    public func startInlineRename(showFormatPicker: Bool = false) -> Bool {
        dismissInlineFormatBar()
        switch currentMode {
        case .list:
            return listView.startInlineRename(showFormatPicker: showFormatPicker)
        case .icons:
            return iconsView.startInlineRename(showFormatPicker: showFormatPicker)
        case .columns:
            return columnsView.startInlineRename(showFormatPicker: showFormatPicker)
        case .gallery:
            return galleryView.startInlineRename()
        case .spatial:
            return false
        }
    }

    public func dismissInlineFormatBar() {
        inlineFormatAnchorView = nil
        inlineFormatApplyPreset = nil
        inlineFormatBar.isHidden = true
    }

    private func presentInlineFormatBar(
        anchoredTo anchorView: NSView,
        initialName: String,
        applyPreset: @escaping (NewFileFormatPreset) -> Void
    ) {
        inlineFormatAnchorView = anchorView
        inlineFormatApplyPreset = applyPreset
        inlineFormatBar.selectedPreset = NewFileFormatPreset.matching(fileName: initialName)
        inlineFormatBar.isHidden = false
        repositionInlineFormatBar()
        inlineFormatBar.layoutSubtreeIfNeeded()
    }

    private func syncInlineFormatBarSelection(for fileName: String) {
        guard !inlineFormatBar.isHidden else { return }
        inlineFormatBar.selectedPreset = NewFileFormatPreset.matching(fileName: fileName)
    }

    private func cycleInlineFormatPreset(delta: Int) -> Bool {
        guard !inlineFormatBar.isHidden else { return false }
        inlineFormatBar.stepPreset(delta: delta)
        return true
    }

    private func repositionInlineFormatBar() {
        guard let anchorView = inlineFormatAnchorView,
            !anchorView.isHiddenOrHasHiddenAncestor,
            anchorView.isDescendant(of: self)
        else {
            dismissInlineFormatBar()
            return
        }
        let anchorRect = convert(anchorView.bounds, from: anchorView)
        inlineFormatBar.frame = InlineNewFileFormatBar.resolvedFrame(
            anchorRect: anchorRect,
            containerBounds: bounds,
            barSize: inlineFormatBar.preferredSize
        )
    }

    public func selectAllEntries() {
        switch currentMode {
        case .list: listView.selectAllEntries()
        case .icons: iconsView.selectAllEntries()
        case .gallery: galleryView.selectAllEntries()
        case .columns: columnsView.selectAllEntries()
        case .spatial: spatialView.selectAllEntries()
        }
    }

    public func deselectAllEntries() {
        switch currentMode {
        case .list: listView.deselectAllEntries()
        case .icons: iconsView.deselectAllEntries()
        case .gallery: galleryView.deselectAllEntries()
        case .columns: columnsView.deselectAllEntries()
        case .spatial: spatialView.deselectAllEntries()
        }
    }

    public func invertSelection() {
        switch currentMode {
        case .list: listView.invertSelection()
        case .icons: iconsView.invertSelection()
        case .gallery: galleryView.invertSelection()
        case .columns: columnsView.invertSelection()
        case .spatial: spatialView.invertSelection()
        }
    }

    public func selectSameType() {
        switch currentMode {
        case .list: listView.selectSameType()
        case .icons: iconsView.selectSameType()
        case .gallery: galleryView.selectSameType()
        case .columns: columnsView.selectSameType()
        case .spatial: spatialView.selectSameType()
        }
    }

    public func focusContentView(selectFirstIfEmpty: Bool = false) {
        if loadStateOverlay.isFullPaneOverlay {
            loadStateOverlay.focusPrimaryAction()
            return
        }
        if isShowingHomeStartView {
            homeStartView.focusSearchField()
            return
        }
        if isShowingAboutThisMacView {
            window?.makeFirstResponder(aboutThisMacView)
            return
        }
        if isShowingBookmarksView {
            window?.makeFirstResponder(bookmarksView)
            return
        }
        switch currentMode {
        case .list: listView.focusTable(selectFirstIfEmpty: selectFirstIfEmpty)
        case .icons: iconsView.focusCollection(selectFirstIfEmpty: selectFirstIfEmpty)
        case .gallery: galleryView.focusStrip(selectFirstIfEmpty: selectFirstIfEmpty)
        case .columns: columnsView.focusActiveColumn(selectFirstIfEmpty: selectFirstIfEmpty)
        case .spatial: spatialView.focusCanvas(selectFirstIfEmpty: selectFirstIfEmpty)
        }
    }

    @discardableResult
    public func forwardQuickLookArrowKey(_ event: NSEvent) -> Bool {
        switch currentMode {
        case .list:
            listView.forwardKeyDown(event)
            return true
        case .icons:
            iconsView.forwardKeyDown(event)
            return true
        case .gallery:
            galleryView.forwardKeyDown(event)
            return true
        case .columns:
            return columnsView.forwardKeyDown(event)
        case .spatial:
            spatialView.forwardKeyDown(event)
            return true
        }
    }

    @discardableResult
    public func zoomInIcons() -> Bool {
        iconsView.zoomIn()
    }

    @discardableResult
    public func zoomOutIcons() -> Bool {
        iconsView.zoomOut()
    }

    public func resetIconZoom() {
        iconsView.resetZoom()
    }

    public func refreshWindowFocusState() {
        listView.refreshWindowFocusState()
        loadStateOverlay.refreshWindowFocusState()
    }

    public func applyTheme() {
        listView.applyTheme()
        iconsView.applyTheme()
        galleryView.applyTheme()
        columnsView.applyTheme()
        spatialView.applyTheme()
        searchFilterBar.applyTheme()
        downloadsTidyBar.applyTheme()
        flatViewBar.applyTheme()
        loadStateOverlay.applyTheme()
        homeStartView.applyTheme()
        aboutThisMacView.applyTheme()
        inlineFormatBar.applyTheme()
        bookmarksView.applyTheme()
        applyQuickFilterTheme()
    }

    public func triggerRemoteErrorRetryForTesting() {
        loadStateOverlay.triggerActionForTesting(.retry)
    }

    public func triggerRemoteErrorReconnectForTesting() {
        if let action = loadStateOverlay.displayedActions.first(where: {
            if case .reconnectCloud = $0 { return true }
            if case .editServer = $0 { return true }
            return false
        }) {
            loadStateOverlay.triggerActionForTesting(action)
        }
    }

    internal var quickFilterFieldForTesting: GotooFocusAwareTextField { quickFilterField }
    internal var quickFilterBarForTesting: BackgroundView { quickFilterBar }
    internal var quickFilterCaseBtnForTesting: GotooPillButton { quickFilterCaseBtn }
    internal var quickFilterStickyBtnForTesting: GotooPillButton { quickFilterStickyBtn }
    internal var quickFilterCountForTesting: NSTextField { quickFilterCount }
    internal var isQuickFilterOpenForTesting: Bool { isQuickFilterOpen }
    internal var isQuickFilterCaseSensitiveForTesting: Bool { isQuickFilterCaseSensitive }
    internal var isQuickFilterStickyForTesting: Bool { isQuickFilterSticky }
    internal var inlineFormatBarForTesting: InlineNewFileFormatBar { inlineFormatBar }

    private func applyQuickFilterTheme() {
        let theme = AppState.shared.resolvedTheme
        quickFilterBar.backgroundColor = theme.toolbarBackground
        quickFilterBar.borderColor = isQuickFilterFocused ? theme.accent.withAlphaComponent(0.75) : theme.hairline
        quickFilterBar.borderWidth = isQuickFilterFocused ? 1.0 : DesignTokens.strokeHairline
        quickFilterIcon.tintColor = theme.accent
        quickFilterField.textColor = theme.inkPrimary
        quickFilterField.placeholderAttributedString = NSAttributedString(
            string: GotooL10n.text(
                "browser.quickFilter.placeholder",
                defaultValue: "Quick filter (*, ?, /regex/, !exclude)…"
            ),
            attributes: [
                .font: DesignTokens.typography(for: typographyTier).controlFont,
                .foregroundColor: theme.inkTertiary,
            ]
        )
        quickFilterCount.textColor = isQuickFilterPatternInvalid ? theme.danger : theme.inkSecondary
        quickFilterCaseBtn.applyTheme()
        quickFilterStickyBtn.applyTheme()
        quickFilterCloseBtn.contentTintColor = theme.inkSecondary
    }

    public static func isDownloadsDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let downloadsURL =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let candidateStd = url.standardizedFileURL.path.lowercased()
        let candidateRes = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let downloadsStd = downloadsURL.standardizedFileURL.path.lowercased()
        let downloadsRes = downloadsURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return candidateStd == downloadsStd || candidateRes == downloadsRes
    }

    private func shouldShowDownloadsTidyBar(for pane: PaneState?) -> Bool {
        guard let pane,
            !isDownloadsTidyBarDismissed,
            pane.localLoadError == nil,
            !pane.isSearching,
            !pane.isFlatViewActive,
            pane.activeSmartFolderID == nil,
            !pane.isBrowsingArchive,
            Self.isDownloadsDirectory(pane.currentURL)
        else {
            return false
        }
        return true
    }

    private func shouldShowFlatViewBar(for pane: PaneState?) -> Bool {
        guard let pane,
            pane.localLoadError == nil,
            pane.isFlatViewActive
        else {
            return false
        }
        return true
    }

    private func updateFlatViewBar(for pane: PaneState) {
        let wasHidden = flatViewBar.isHidden
        let showBar = shouldShowFlatViewBar(for: pane)
        flatViewBar.isHidden = !showBar
        if wasHidden != flatViewBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        guard showBar, let flatState = pane.flatViewState else { return }
        flatViewBar.update(
            scope: flatState.scope,
            rootFolderName: pane.currentURL.lastPathComponent,
            itemCount: pane.entries.count,
            isTruncated: flatState.truncationReason != nil
        )
    }

    private func updateDownloadsTidyBar(for pane: PaneState) {
        let wasHidden = downloadsTidyBar.isHidden
        let showBar = shouldShowDownloadsTidyBar(for: pane)
        downloadsTidyBar.isHidden = !showBar
        if wasHidden != downloadsTidyBar.isHidden {
            notifyKeyViewLoopNeedsRebuild()
        }
        guard showBar else { return }

        let now = Date()
        var looseCount = 0
        var protectedCount = 0
        for entry in pane.entries {
            if entry.isHidden || entry.name.hasPrefix(".") || entry.isDirectory || entry.isPackage {
                continue
            }
            if DownloadsTidyPlanner.isTransientDownload(url: entry.url)
                || DownloadsTidyPlanner.isWithinRecencyGuard(
                    addedDate: entry.addedDate,
                    modificationDate: entry.modificationDate,
                    now: now
                )
            {
                protectedCount += 1
            } else {
                looseCount += 1
            }
        }
        downloadsTidyBar.update(
            groupBy: pane.groupBy,
            looseFileCount: looseCount,
            skippedProtectedCount: protectedCount
        )
    }
}
