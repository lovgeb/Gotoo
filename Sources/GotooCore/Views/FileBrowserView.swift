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
    public var onRetryLocalLoad: (() -> Void)?
    public var onOpenPrivacySettings: (() -> Void)?

    public let listView = FileListView(frame: .zero)
    public let iconsView = FileIconsView(frame: .zero)
    public let galleryView = FileGalleryView(frame: .zero)
    public let columnsView = FileColumnsView(frame: .zero)
    public let spatialView = SpatialCanvasView(frame: .zero)
    public var cutPaths: Set<String> = [] {
        didSet {
            listView.cutPaths = cutPaths
            iconsView.cutPaths = cutPaths
            galleryView.cutPaths = cutPaths
            columnsView.cutPaths = cutPaths
        }
    }
    public let folderBriefBar = FolderBriefBarView(frame: .zero)
    public let errorOverlayView = DirectoryErrorStateView(frame: .zero)

    private let quickFilterBar = BackgroundView(frame: .zero)
    private let quickFilterIcon = GotooCenteredSymbolView(symbol: "line.3.horizontal.decrease.circle", pointSize: 13, weight: .medium, accessibilityLabel: "筛选")
    private let quickFilterField = NSTextField(frame: .zero)
    private let quickFilterCount = NSTextField(labelWithString: "")
    private let quickFilterCloseBtn = GotooHoverButton(title: "", target: nil, action: nil)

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
        applyQuickFilterTheme()
        listView.setTypographyTier(tier)
        columnsView.setTypographyTier(tier)
        iconsView.setTypographyTier(tier)
        galleryView.setTypographyTier(tier)
        folderBriefBar.setTypographyTier(tier)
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

        errorOverlayView.isHidden = true
        errorOverlayView.onRetry = { [weak self] in
            self?.onFocused?()
            self?.onRetryLocalLoad?()
        }
        errorOverlayView.onOpenPrivacySettings = { [weak self] in
            self?.onFocused?()
            self?.onOpenPrivacySettings?()
        }
        errorOverlayView.onGoUp = { [weak self] in
            self?.onFocused?()
            self?.onGoUp?()
        }
        addSubview(errorOverlayView)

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
        folderBriefBar.isHidden = true
        folderBriefBar.frame = .zero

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
        let contentFrame = NSRect(x: 0, y: barH, width: bounds.width, height: max(0, bounds.height - barH))
        for v: NSView in [listView, iconsView, galleryView, columnsView, spatialView] {
            v.frame = contentFrame
        }
        errorOverlayView.frame = contentFrame
    }

    public func updateFolderBrief(_ brief: FolderBrief?) {
        currentBrief = (brief?.totalCount ?? 0) > 0 ? brief : nil
        folderBriefBar.update(brief: currentBrief)
        needsLayout = true
    }

    public func showMode(_ mode: ViewMode, pushEntries: Bool = true) {
        let modeChanged = (currentMode != mode)
        currentMode = mode
        let hasLocalError = (lastPane?.localReadError != nil)
        listView.isHidden = hasLocalError || (mode != .list)
        iconsView.isHidden = hasLocalError || (mode != .icons)
        galleryView.isHidden = hasLocalError || (mode != .gallery)
        columnsView.isHidden = hasLocalError || (mode != .columns)
        spatialView.isHidden = hasLocalError || (mode != .spatial)
        if !hasLocalError && pushEntries && modeChanged {
            pushEntriesToActiveView()
        }
    }

    public func update(pane: PaneState) {
        let newPath = pane.currentURL.path
        if newPath != lastDirectoryPath {
            briefDismissedForDir = false
            currentBrief = nil
            folderBriefBar.update(brief: nil)
        }
        if (newPath != lastDirectoryPath || pane.localReadError != nil) && isQuickFilterOpen {
            lastDirectoryPath = newPath
            filterText = ""
            quickFilterField.stringValue = ""
            isQuickFilterOpen = false
        } else {
            lastDirectoryPath = newPath
        }
        lastPane = pane
        unfilteredEntries = pane.entries
        listView.currentDirectory = pane.currentURL
        iconsView.currentDirectory = pane.currentURL
        galleryView.currentDirectory = pane.currentURL
        columnsView.currentDirectory = pane.currentURL
        let canGoUp = pane.currentURL.isFileURL && pane.currentURL.deletingLastPathComponent().path != pane.currentURL.path
        errorOverlayView.configure(error: pane.localReadError, canGoUp: canGoUp)
        showMode(pane.viewMode, pushEntries: false)
        if pane.localReadError == nil {
            pushEntriesToActiveView()
        }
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
            galleryView.setEntries(displayed)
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
        case .gallery, .spatial:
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
        if !errorOverlayView.isHidden {
            errorOverlayView.focusPrimaryAction()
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
        applyQuickFilterTheme()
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

/// 本地目录读取失败时的交互式恢复浮层（覆盖五种浏览视图，支持键盘导航与 VoiceOver）。
@MainActor
public final class DirectoryErrorStateView: NSView {
    public var onRetry: (() -> Void)?
    public var onOpenPrivacySettings: (() -> Void)?
    public var onGoUp: (() -> Void)?

    public private(set) var currentError: DirectoryReadError?

    public let retryButton: GotooPillButton
    public let openPrivacySettingsButton: GotooPillButton
    public let goUpButton: GotooPillButton

    private let iconBadge = NSView(frame: .zero)
    private let iconView = NSImageView(frame: .zero)
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let buttonStack = NSStackView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        retryButton = GotooPillButton(
            title: "重试",
            symbol: "arrow.clockwise",
            style: .accent,
            tooltip: "重试读取此文件夹 (⌘R)"
        )
        openPrivacySettingsButton = GotooPillButton(
            title: "打开系统设置",
            symbol: "gearshape",
            style: .neutral,
            tooltip: "打开“系统设置 › 隐私与安全性”授予磁盘访问权限"
        )
        goUpButton = GotooPillButton(
            title: "返回上一级",
            symbol: "arrow.up",
            style: .neutral,
            tooltip: "返回上一级文件夹 (⌘↑)"
        )
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("目录读取错误")

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 26
        iconBadge.layer?.masksToBounds = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        iconBadge.addSubview(iconView)

        titleLabel.font = DesignTokens.fontTitle(14.5)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.isSelectable = false

        detailLabel.font = DesignTokens.fontSmall(12)
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.isSelectable = false

        pathLabel.font = DesignTokens.fontMonoDigits(10.5)
        pathLabel.alignment = .center
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.maximumNumberOfLines = 1
        pathLabel.isSelectable = false

        retryButton.horizontalPadding = 12
        retryButton.verticalPadding = 5
        retryButton.font = DesignTokens.fontMedium(12)
        retryButton.target = self
        retryButton.action = #selector(actRetry)
        retryButton.setAccessibilityRole(.button)
        retryButton.setAccessibilityLabel("重试读取此文件夹")

        openPrivacySettingsButton.horizontalPadding = 12
        openPrivacySettingsButton.verticalPadding = 5
        openPrivacySettingsButton.font = DesignTokens.fontMedium(12)
        openPrivacySettingsButton.target = self
        openPrivacySettingsButton.action = #selector(actOpenPrivacySettings)
        openPrivacySettingsButton.setAccessibilityRole(.button)
        openPrivacySettingsButton.setAccessibilityLabel("打开系统设置中的隐私与安全性")

        goUpButton.horizontalPadding = 12
        goUpButton.verticalPadding = 5
        goUpButton.font = DesignTokens.fontMedium(12)
        goUpButton.target = self
        goUpButton.action = #selector(actGoUp)
        goUpButton.setAccessibilityRole(.button)
        goUpButton.setAccessibilityLabel("返回上一级文件夹")

        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 8
        buttonStack.detachesHiddenViews = true
        for btn in [retryButton, openPrivacySettingsButton, goUpButton] {
            buttonStack.addArrangedSubview(btn)
        }

        for v: NSView in [iconBadge, titleLabel, detailLabel, pathLabel, buttonStack] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            iconBadge.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconBadge.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -56),
            iconBadge.widthAnchor.constraint(equalToConstant: 52),
            iconBadge.heightAnchor.constraint(equalToConstant: 52),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),

            titleLabel.topAnchor.constraint(equalTo: iconBadge.bottomAnchor, constant: 14),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            detailLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            pathLabel.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 6),
            pathLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            pathLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            pathLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            buttonStack.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 16),
            buttonStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            buttonStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])

        applyTheme()
    }

    public func configure(error: DirectoryReadError?, canGoUp: Bool) {
        currentError = error
        guard let error else {
            isHidden = true
            return
        }
        if let img = GotooSymbolMetrics.configuredImage(
            error.symbolName,
            pointSize: 24,
            weight: .medium,
            accessibilityDescription: error.title
        ) {
            img.isTemplate = true
            iconView.image = img
        }
        titleLabel.stringValue = error.title
        detailLabel.stringValue = error.detailMessage
        pathLabel.stringValue = error.url.path
        openPrivacySettingsButton.isHidden = !error.showsPrivacySettingsAction
        goUpButton.isHidden = !canGoUp
        isHidden = false
        updateKeyViewChain()
        applyTheme()
    }

    public func focusPrimaryAction() {
        window?.makeFirstResponder(retryButton)
    }

    public var visibleActionButtons: [GotooPillButton] {
        [retryButton, openPrivacySettingsButton, goUpButton].filter { !$0.isHidden }
    }

    private func updateKeyViewChain() {
        let buttons = visibleActionButtons
        for idx in buttons.indices {
            let next = idx + 1 < buttons.count ? buttons[idx + 1] : buttons.first
            buttons[idx].nextKeyView = next
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        let accentTint: NSColor
        switch currentError {
        case .permissionDenied, .volumeUnavailable:
            accentTint = theme.warning
        case .notFound, .notADirectory, .ioFailure:
            accentTint = theme.danger
        case .none:
            accentTint = theme.inkSecondary
        }
        iconBadge.layer?.backgroundColor = accentTint.withAlphaComponent(theme.isDark ? 0.18 : 0.12).cgColor
        iconView.contentTintColor = accentTint
        titleLabel.textColor = theme.inkPrimary
        detailLabel.textColor = theme.inkSecondary
        pathLabel.textColor = theme.inkTertiary
        retryButton.applyTheme()
        openPrivacySettingsButton.applyTheme()
        goUpButton.applyTheme()
    }

    @objc private func actRetry() {
        onRetry?()
    }

    @objc private func actOpenPrivacySettings() {
        onOpenPrivacySettings?()
    }

    @objc private func actGoUp() {
        onGoUp?()
    }
}
