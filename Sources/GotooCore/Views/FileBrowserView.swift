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
    public var onSaveSmartFolderRequested: (() -> Void)?
    public var onRetryRemoteLoad: (() -> Void)?
    public var onReconnectRemote: (() -> Void)?

    public let listView = FileListView(frame: .zero)
    public let iconsView = FileIconsView(frame: .zero)
    public let galleryView = FileGalleryView(frame: .zero)
    public let columnsView = FileColumnsView(frame: .zero)
    public let spatialView = SpatialCanvasView(frame: .zero)
    public let errorOverlayView = DirectoryErrorOverlayView(frame: .zero)
    public var cutPaths: Set<String> = [] {
        didSet {
            listView.cutPaths = cutPaths
            iconsView.cutPaths = cutPaths
            galleryView.cutPaths = cutPaths
            columnsView.cutPaths = cutPaths
        }
    }
    public let folderBriefBar = FolderBriefBarView(frame: .zero)
    public let searchFilterBar = SearchFilterBarView(frame: .zero)

    private let quickFilterBar = BackgroundView(frame: .zero)
    private let quickFilterIcon = GotooCenteredSymbolView(symbol: "line.3.horizontal.decrease.circle", pointSize: 13, weight: .medium, accessibilityLabel: "筛选")
    private let quickFilterField = NSTextField(frame: .zero)
    private let quickFilterCount = NSTextField(labelWithString: "")
    private let quickFilterCloseBtn = GotooHoverButton(title: "", target: nil, action: nil)

    private let remoteErrorBanner = BackgroundView(frame: .zero)
    private let remoteErrorIcon = GotooCenteredSymbolView(symbol: "exclamationmark.triangle.fill", pointSize: 13, weight: .medium, accessibilityLabel: "连接错误")
    private let remoteErrorLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12), alignment: .left)
    private let remoteRetryBtn = GotooPillButton(title: "重试", symbol: "arrow.clockwise", style: .neutral)
    private let remoteReconnectBtn = GotooPillButton(title: "重新授权", symbol: "person.badge.key", style: .accent)
    private var isRemoteErrorCloud = false
    private var activeErrorMessage: String?

    public var isRemoteErrorBannerVisible: Bool { !remoteErrorBanner.isHidden }
    public var displayedRemoteErrorMessage: String? { activeErrorMessage }
    public var remoteReconnectButtonTitle: String { remoteReconnectBtn.title }

    private var currentMode: ViewMode = .list
    private var lastPane: PaneState?
    private var lastDirectoryPath: String = ""
    private var unfilteredEntries: [FileEntry] = []
    private var filterText: String = ""
    private var isQuickFilterOpen = false
    private var isQuickFilterFocused = false
    private var currentBrief: FolderBrief?
    private var briefDismissedForDir = false
    private var isActivePane = true
    private var isMultiPane = false
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        quickFilterField.font = scale.controlFont
        quickFilterCount.font = scale.listMetaFont
        remoteErrorLabel.font = scale.controlFont
        applyQuickFilterTheme()
        applyRemoteErrorBannerTheme()
        listView.setTypographyTier(tier)
        columnsView.setTypographyTier(tier)
        iconsView.setTypographyTier(tier)
        galleryView.setTypographyTier(tier)
        folderBriefBar.setTypographyTier(tier)
        errorOverlayView.setTypographyTier(tier)
        searchFilterBar.setTypographyTier(tier)
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        clipsToBounds = true
        for v: NSView in [listView, iconsView, galleryView, columnsView, spatialView] {
            v.isHidden = true
            addSubview(v)
        }
        errorOverlayView.isHidden = true
        errorOverlayView.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        errorOverlayView.onRetry = { [weak self] in
            self?.onRetryLoad?()
        }
        addSubview(errorOverlayView)

        // 行内快速筛选条
        quickFilterBar.cornerRadius = 0
        quickFilterBar.isHidden = true

        quickFilterField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        quickFilterField.isEditable = true
        quickFilterField.isSelectable = true
        quickFilterField.isBordered = false
        quickFilterField.drawsBackground = false
        quickFilterField.focusRingType = .none
        quickFilterField.font = DesignTokens.fontSmall(12)
        quickFilterField.cell?.lineBreakMode = .byTruncatingTail
        quickFilterField.placeholderString = "快速筛选当前目录 (Esc 清除)…"
        quickFilterField.delegate = self

        let countCell = OpticallyCenteredTextFieldCell(textCell: "")
        countCell.alignment = .right
        quickFilterCount.cell = countCell
        quickFilterCount.font = DesignTokens.fontMonoDigits(10.5)
        quickFilterCount.alignment = .right

        quickFilterCloseBtn.isBordered = false
        quickFilterCloseBtn.title = ""
        if let closeImg = GotooSymbolMetrics.configuredImage(
            "xmark.circle.fill",
            pointSize: 12,
            weight: .medium,
            accessibilityDescription: "关闭筛选"
        ) {
            closeImg.isTemplate = true
            quickFilterCloseBtn.image = closeImg
        }
        quickFilterCloseBtn.toolTip = "关闭筛选 (Esc)"
        quickFilterCloseBtn.setAccessibilityLabel("关闭筛选")
        quickFilterCloseBtn.target = self
        quickFilterCloseBtn.action = #selector(closeQuickFilter)

        for v: NSView in [quickFilterIcon, quickFilterField, quickFilterCount, quickFilterCloseBtn] {
            quickFilterBar.addSubview(v)
        }
        addSubview(quickFilterBar)

        folderBriefBar.isHidden = true
        folderBriefBar.onOrganizeClicked = { [weak self] in self?.onOrganizeFolder?() }
        folderBriefBar.onDedupeClicked = { [weak self] in self?.onDedupeFolder?() }
        folderBriefBar.onDismissClicked = { [weak self] in
            self?.briefDismissedForDir = true
            self?.needsLayout = true
        }
        addSubview(folderBriefBar)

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
        addSubview(searchFilterBar)

        remoteErrorBanner.cornerRadius = 0
        remoteErrorBanner.isHidden = true
        remoteErrorBanner.setAccessibilityRole(.group)
        remoteErrorBanner.setAccessibilityLabel("远程连接错误提示")
        remoteErrorLabel.lineBreakMode = .byTruncatingTail
        remoteRetryBtn.controlSize = .small
        remoteRetryBtn.toolTip = "重试加载当前远程目录"
        remoteRetryBtn.setAccessibilityLabel("重试加载")
        remoteRetryBtn.target = self
        remoteRetryBtn.action = #selector(handleRetryRemoteLoad)
        remoteReconnectBtn.controlSize = .small
        remoteReconnectBtn.toolTip = "重新授权或重新连接账号"
        remoteReconnectBtn.setAccessibilityLabel("重新授权")
        remoteReconnectBtn.target = self
        remoteReconnectBtn.action = #selector(handleReconnectRemote)
        for v: NSView in [remoteErrorIcon, remoteErrorLabel, remoteRetryBtn, remoteReconnectBtn] {
            remoteErrorBanner.addSubview(v)
        }
        addSubview(remoteErrorBanner)
        applyRemoteErrorBannerTheme()

        listView.onOpen = { [weak self] e in self?.onOpen?(e) }
        listView.onOpenSelectedEntries = { [weak self] ents in self?.onOpenSelectedEntries?(ents) }
        listView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        listView.onSortChanged = { [weak self] k in self?.onSortChanged?(k) }
        listView.onInlineRename = { [weak self] e, n in self?.onInlineRename?(e, n) }
        listView.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        listView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        listView.onGoUp = { [weak self] in self?.onGoUp?() }
        listView.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        listView.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        listView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        listView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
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
        iconsView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        iconsView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        iconsView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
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
        columnsView.onRequestQuickFilter = { [weak self] in self?.openQuickFilter() }
        columnsView.onContextMenuRequested = { [weak self] targets in self?.onContextMenuRequested?(targets) ?? NSMenu() }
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

        spatialView.onOpen = { [weak self] e in self?.onOpen?(e) }
        spatialView.onSelectionChanged = { [weak self] s in self?.onSelectionChanged?(s) }
        spatialView.onQuickLook = { [weak self] in self?.onQuickLook?() }
        spatialView.onFocused = { [weak self] in self?.onFocused?() }
        spatialView.onDropURLs = { [weak self] u, d, c in self?.onDropURLs?(u, d, c) }
        spatialView.onStashEntries = { [weak self] ents in self?.onStashEntries?(ents) }
        spatialView.onMaterializeCluster = { [weak self] cl, dir in self?.onMaterializeCluster?(cl, dir) }
        spatialView.onRequestRelations = { [weak self] entry, dir in self?.onRequestSpatialRelations?(entry, dir) }
        spatialView.onNavigateToSidebar = { [weak self] in self?.onNavigateToSidebar?() ?? false }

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
        let hasErrorBanner = (activeErrorMessage != nil)
        let bannerH: CGFloat = hasErrorBanner ? 38 : 0
        folderBriefBar.isHidden = true
        folderBriefBar.frame = .zero

        searchFilterBar.isHidden = !showSearchBar
        if showSearchBar {
            searchFilterBar.frame = NSRect(x: 0, y: max(barH, bounds.height - searchBarH), width: bounds.width, height: searchBarH)
        } else {
            searchFilterBar.frame = .zero
        }

        remoteErrorBanner.isHidden = !hasErrorBanner
        remoteErrorBanner.frame = NSRect(
            x: 0,
            y: max(barH, bounds.height - searchBarH - bannerH),
            width: bounds.width,
            height: bannerH
        )
        if hasErrorBanner {
            let btnH: CGFloat = 24
            let btnY = floor((bannerH - btnH) / 2)
            let reconnectW = max(84, ceil(remoteReconnectBtn.intrinsicContentSize.width))
            let retryW = max(64, ceil(remoteRetryBtn.intrinsicContentSize.width))
            let reconnectX = max(12, bounds.width - reconnectW - 10)
            let retryX = max(12, reconnectX - retryW - 6)
            remoteReconnectBtn.frame = NSRect(x: reconnectX, y: btnY, width: reconnectW, height: btnH)
            remoteRetryBtn.frame = NSRect(x: retryX, y: btnY, width: retryW, height: btnH)
            remoteErrorIcon.frame = NSRect(x: 10, y: 0, width: 16, height: bannerH)
            let labelX: CGFloat = 32
            let labelW = max(40, retryX - labelX - 8)
            remoteErrorLabel.frame = NSRect(x: labelX, y: 0, width: labelW, height: bannerH)
        }

        quickFilterBar.isHidden = !isQuickFilterOpen
        quickFilterBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barH)
        if isQuickFilterOpen {
            let closeSide = DesignTokens.minPointerTarget
            quickFilterIcon.frame = NSRect(x: 10, y: 0, width: 16, height: barH)
            quickFilterCloseBtn.frame = NSRect(x: bounds.width - closeSide - 4, y: floor((barH - closeSide) / 2), width: closeSide, height: closeSide)
            let showCount = bounds.width >= 180
            quickFilterCount.isHidden = !showCount
            if showCount {
                quickFilterCount.frame = NSRect(x: quickFilterCloseBtn.frame.minX - 6 - 66, y: 0, width: 66, height: barH)
                quickFilterField.frame = NSRect(x: 32, y: 0, width: max(60, quickFilterCount.frame.minX - 38), height: barH)
            } else {
                quickFilterField.frame = NSRect(x: 32, y: 0, width: max(40, quickFilterCloseBtn.frame.minX - 38), height: barH)
            }
        }
        let contentFrame = NSRect(x: 0, y: barH, width: bounds.width, height: max(0, bounds.height - barH - searchBarH - bannerH))
        for v: NSView in [listView, iconsView, galleryView, columnsView, spatialView, errorOverlayView] {
            v.frame = contentFrame
        }
    }

    public func updateFolderBrief(_ brief: FolderBrief?) {
        currentBrief = (brief?.totalCount ?? 0) > 0 ? brief : nil
        folderBriefBar.update(brief: currentBrief)
        needsLayout = true
    }

    public func showMode(_ mode: ViewMode, pushEntries: Bool = true) {
        let modeChanged = (currentMode != mode)
        currentMode = mode
        listView.isHidden = (mode != .list)
        iconsView.isHidden = (mode != .icons)
        galleryView.isHidden = (mode != .gallery)
        columnsView.isHidden = (mode != .columns)
        spatialView.isHidden = (mode != .spatial)
        if pushEntries && modeChanged {
            pushEntriesToActiveView()
        }
    }

    public func update(pane: PaneState) {
        let newPath = pane.currentURL.isFileURL ? pane.currentURL.path : pane.currentURL.absoluteString
        if newPath != lastDirectoryPath {
            briefDismissedForDir = false
            currentBrief = nil
            folderBriefBar.update(brief: nil)
        }
        if newPath != lastDirectoryPath && isQuickFilterOpen {
            lastDirectoryPath = newPath
            filterText = ""
            quickFilterField.stringValue = ""
            isQuickFilterOpen = false
        } else {
            lastDirectoryPath = newPath
        }
        lastPane = pane
        unfilteredEntries = pane.entries
        updateRemoteErrorBanner(for: pane)
        listView.currentDirectory = pane.currentURL
        iconsView.currentDirectory = pane.currentURL
        galleryView.currentDirectory = pane.currentURL
        columnsView.currentDirectory = pane.currentURL
        let isSearchOrSmart = pane.isSearching || pane.activeSmartFolderID != nil
        listView.setSearchResultsMode(isSearchOrSmart)
        let isReadOnlySF = pane.activeRawSpotlightPredicate != nil
        searchFilterBar.update(
            queryText: pane.searchQuery,
            scope: pane.activeServerID != nil ? .remote : pane.searchScope,
            matchContent: pane.searchMatchContent,
            isRemotePane: pane.activeServerID != nil,
            isReadOnlySmartFolder: isReadOnlySF
        )
        columnsView.currentArchiveAllEntries = pane.archiveAllEntries
        showMode(pane.viewMode, pushEntries: false)
        pushEntriesToActiveView()
        errorOverlayView.configure(error: pane.localLoadError)
        needsLayout = true
    }

    private func pushEntriesToActiveView() {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayed: [FileEntry]
        let emptyHint: String?
        if q.isEmpty {
            displayed = unfilteredEntries
            emptyHint = nil
        } else {
            displayed = unfilteredEntries.filter { $0.name.localizedCaseInsensitiveContains(q) }
            emptyHint = "没有匹配「\(q)」的项目"
        }
        quickFilterCount.stringValue = q.isEmpty ? "\(unfilteredEntries.count) 项" : "\(displayed.count)/\(unfilteredEntries.count)"

        let settings = AppState.shared.settings
        let sortKey = lastPane?.sortKey ?? settings.defaultSortKey
        let asc = lastPane?.sortAscending ?? settings.defaultSortAscending
        let groupBy = lastPane?.groupBy ?? settings.defaultGroupBy
        let placement = settings.folderPlacement

        switch currentMode {
        case .list:
            listView.setEntries(displayed, sortKey: sortKey, ascending: asc, groupBy: groupBy, folderPlacement: placement, emptyMessage: emptyHint)
        case .icons:
            iconsView.setEntries(displayed, sortKey: sortKey, ascending: asc, groupBy: groupBy, folderPlacement: placement, emptyMessage: emptyHint)
        case .gallery:
            galleryView.setEntries(displayed, emptyMessage: emptyHint)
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
                contextKey: contextKey
            )
        case .spatial:
            let dir = lastPane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            spatialView.setEntries(displayed, directory: dir)
        }
    }

    public func openQuickFilter() {
        onFocused?()
        isQuickFilterOpen = true
        applyQuickFilterTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(quickFilterField)
        quickFilterField.selectText(nil)
        pushEntriesToActiveView()
    }

    @objc public func closeQuickFilter() {
        isQuickFilterOpen = false
        filterText = ""
        quickFilterField.stringValue = ""
        pushEntriesToActiveView()
        needsLayout = true
        focusContentView()
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === quickFilterField {
            isQuickFilterFocused = true
            applyQuickFilterTheme()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === quickFilterField {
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
    public func startInlineRename() -> Bool {
        switch currentMode {
        case .list:
            listView.startInlineRename()
            return true
        case .icons:
            return iconsView.startInlineRename()
        case .columns:
            return columnsView.startInlineRename()
        case .gallery:
            return galleryView.startInlineRename()
        case .spatial:
            return false
        }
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
    }

    public func applyTheme() {
        listView.applyTheme()
        iconsView.applyTheme()
        galleryView.applyTheme()
        columnsView.applyTheme()
        spatialView.applyTheme()
        folderBriefBar.applyTheme()
        errorOverlayView.applyTheme()
        searchFilterBar.applyTheme()
        applyQuickFilterTheme()
        applyRemoteErrorBannerTheme()
    }

    private func updateRemoteErrorBanner(for pane: PaneState) {
        let trimmedCloud = pane.cloudErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRemote = pane.remoteErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let msg = trimmedCloud, !msg.isEmpty {
            activeErrorMessage = msg
            isRemoteErrorCloud = true
            remoteErrorLabel.stringValue = msg
            remoteErrorLabel.toolTip = msg
            remoteReconnectBtn.title = "重新授权"
            remoteReconnectBtn.symbolName = "person.badge.key"
            remoteReconnectBtn.toolTip = "打开云盘授权窗口并重新登录"
            remoteReconnectBtn.setAccessibilityLabel("重新授权云盘账号")
            remoteErrorBanner.isHidden = false
            applyRemoteErrorBannerTheme()
        } else if let msg = trimmedRemote, !msg.isEmpty {
            activeErrorMessage = msg
            isRemoteErrorCloud = false
            remoteErrorLabel.stringValue = msg
            remoteErrorLabel.toolTip = msg
            remoteReconnectBtn.title = "重新连接"
            remoteReconnectBtn.symbolName = "arrow.triangle.2.circlepath"
            remoteReconnectBtn.toolTip = "打开连接服务器窗口并重新连接"
            remoteReconnectBtn.setAccessibilityLabel("重新连接服务器")
            remoteErrorBanner.isHidden = false
            applyRemoteErrorBannerTheme()
        } else {
            activeErrorMessage = nil
            remoteErrorLabel.stringValue = ""
            remoteErrorLabel.toolTip = nil
            remoteErrorBanner.isHidden = true
        }
    }

    private func applyRemoteErrorBannerTheme() {
        let theme = AppState.shared.resolvedTheme
        remoteErrorBanner.backgroundColor = theme.danger.withAlphaComponent(theme.isDark ? 0.16 : 0.10)
        remoteErrorBanner.borderColor = theme.danger.withAlphaComponent(0.35)
        remoteErrorBanner.borderWidth = DesignTokens.strokeHairline
        remoteErrorIcon.tintColor = theme.danger
        remoteErrorLabel.textColor = theme.inkPrimary
        remoteRetryBtn.applyTheme()
        remoteReconnectBtn.applyTheme()
    }

    @objc private func handleRetryRemoteLoad() {
        onRetryRemoteLoad?()
    }

    @objc private func handleReconnectRemote() {
        onReconnectRemote?()
    }

    public func triggerRemoteErrorRetryForTesting() {
        handleRetryRemoteLoad()
    }

    public func triggerRemoteErrorReconnectForTesting() {
        handleReconnectRemote()
    }

    private func applyQuickFilterTheme() {
        let theme = AppState.shared.resolvedTheme
        quickFilterBar.backgroundColor = theme.toolbarBackground
        quickFilterBar.borderColor = isQuickFilterFocused ? theme.accent.withAlphaComponent(0.75) : theme.hairline
        quickFilterBar.borderWidth = isQuickFilterFocused ? 1.0 : DesignTokens.strokeHairline
        quickFilterIcon.tintColor = theme.accent
        quickFilterField.textColor = theme.inkPrimary
        quickFilterField.placeholderAttributedString = NSAttributedString(
            string: "快速筛选当前目录 (Esc 清除)…",
            attributes: [
                .font: DesignTokens.typography(for: typographyTier).controlFont,
                .foregroundColor: theme.inkTertiary,
            ]
        )
        quickFilterCount.textColor = theme.inkSecondary
        quickFilterCloseBtn.contentTintColor = theme.inkSecondary
    }
}
