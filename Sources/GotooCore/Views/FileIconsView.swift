import AppKit

/// Formats localized folder and file subtitles for `FileIconsView` tiles across zoom tiers.
public enum FileIconTileSubtitleFormatter: Sendable {
    public static func folderSubtitle(
        entry: FileEntry,
        directItemCount: Int?,
        byteSize: Int64?,
        iconScaleLevel: Int
    ) -> String {
        let fallback = GotooL10n.text("common.folder", defaultValue: "Folder")
        guard DirectorySizeCache.isEligibleInMemory(entry: entry) else {
            return fallback
        }
        let countText: String? = directItemCount.map { count in
            if count <= 0 {
                return GotooL10n.text("fileIcons.folder.empty", defaultValue: "Empty")
            }
            if count == 1 {
                return GotooL10n.format("fileIcons.folder.itemCount.singular", defaultValue: "%lld item", Int64(1))
            }
            return GotooL10n.format("fileIcons.folder.itemCount.plural", defaultValue: "%lld items", Int64(count))
        }
        if iconScaleLevel <= -1 {
            return countText ?? fallback
        }
        let sizeText = byteSize.map { FileSizeFormatter.formatCompact($0) }
        if let countText, let sizeText {
            return GotooL10n.format("fileIcons.folder.countAndSize", defaultValue: "%@ · %@", countText, sizeText)
        }
        return countText ?? sizeText ?? fallback
    }

    public static func fileSubtitle(
        entry: FileEntry,
        iconScaleLevel: Int
    ) -> String {
        let size = entry.formattedSize.trimmingCharacters(in: .whitespacesAndNewlines)
        if iconScaleLevel <= -1 {
            return entry.formattedSize
        }
        let kind = entry.localizedKind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kind.isEmpty && !size.isEmpty {
            return GotooL10n.format("fileIcons.file.kindAndSize", defaultValue: "%@ · %@", kind, size)
        }
        return !size.isEmpty ? size : kind
    }

    public static func subtitle(
        for entry: FileEntry,
        directItemCount: Int?,
        byteSize: Int64?,
        iconScaleLevel: Int
    ) -> String {
        entry.isDirectory
            ? folderSubtitle(
                entry: entry,
                directItemCount: directItemCount,
                byteSize: byteSize,
                iconScaleLevel: iconScaleLevel
            )
            : fileSubtitle(entry: entry, iconScaleLevel: iconScaleLevel)
    }
}

/// 图标网格视图（修复了旧版无 documentView 无法滚动的问题，支持缩略图与拖放）。
@MainActor
public final class FileIconsView: NSView {

    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onRenameRequested: (() -> Void)?
    public var onRequestBatchRename: (() -> Void)?
    public var onCancelOrClearSelection: (() -> Void)?
    public var onInlineRename: ((FileEntry, String) -> Void)?
    public var onInlineRenameFormatBarStart: ((NSView, String, @escaping (NewFileFormatPreset) -> Void) -> Void)?
    public var onInlineRenameFormatCycle: ((Int) -> Bool)?
    public var onInlineRenameTextChanged: ((String) -> Void)?
    public var onInlineRenameEnded: (() -> Void)?
    public var onRequestQuickFilter: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onInspectEntry: ((FileEntry) -> Void)?
    public var onQuickActionsBarRequested: ((NSRect) -> Void)?
    public var onFocused: (() -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var onIconScaleLevelChanged: ((Int) -> Void)?

    public var isSearchResultsMode: Bool = false
    private var activeStripMenuController: FileContextMenu.QuickActionsMenuStripController?

    public var currentDirectory: URL? {
        didSet {
            updateDraggingSourceOperationMasks()
            if currentDirectory != oldValue {
                visibleMetricsTask?.cancel()
                visibleMetricsTask = nil
                cachedFolderDirectCounts.removeAll()
                cachedFolderSizes.removeAll()
                lastMetricsDirectoryKey = currentDirectoryKey
                if let dir = currentDirectory {
                    syncIconScaleFromSettings(for: dir)
                }
            }
        }
    }
    private func updateDraggingSourceOperationMasks() {
        if FileDragDrop.isRemoteOrArchiveDirectory(currentDirectory) {
            collection.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: true)
            collection.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: false)
        } else {
            collection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
            collection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)
        }
    }
    public var cutPaths: Set<String> = [] {
        didSet {
            if cutPaths != oldValue {
                refreshVisibleItemsAppearance()
            }
        }
    }
    public private(set) var iconScaleLevel: Int = 0
    public var currentItemSize: NSSize { Self.metrics(forScaleLevel: iconScaleLevel).itemSize }
    public private(set) var typographyTier: TypographyTier = .standard

    public func selectedItemScreenRect() -> NSRect? {
        guard let ip = collection.selectionIndexPaths.sorted().first,
            entry(at: ip) != nil,
            let win = window
        else { return nil }
        let itemRect = collection.layoutAttributesForItem(at: ip)?.frame ?? collection.item(at: ip)?.view.frame ?? .zero
        guard !itemRect.isEmpty else { return nil }
        let visibleRect = itemRect.intersection(collection.visibleRect)
        let targetRect = visibleRect.isEmpty ? itemRect : visibleRect
        let winRect = collection.convert(targetRect, to: nil)
        return win.convertToScreen(winRect)
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let prevSel = collection.selectionIndexPaths
        collection.reloadData()
        if !prevSel.isEmpty {
            collection.selectionIndexPaths = prevSel
            refreshVisibleSelections()
        }
    }

    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    internal var emptyStateViewForTesting: EmptyFolderView { emptyView }
    internal var folderDirectCountCacheForTesting: FolderDirectCountCache?
    internal var folderSizeCacheForTesting: DirectorySizeCache?
    internal var onContextMenuPresentedForTesting: ((NSMenu, NSView) -> Void)?
    internal var collectionViewForTesting: NSCollectionView { collection }
    private let scrollView = GotooScrollView(frame: .zero)
    private let collection = FileIconCollectionView(frame: .zero)
    private let bottomFadeScrim = BottomFadeScrimView(frame: .zero)
    private let emptyView = EmptyFolderView(frame: .zero)
    private var entries: [FileEntry] = []
    private var groups: [FileEntryGroup] = []
    private var isGrouped: Bool = false
    private var lastInputEntries: [FileEntry] = []
    private var lastSortKey: SortKey = .name
    private var lastSortAscending: Bool = true
    private var lastGroupBy: GroupByKey = .none
    private var lastFolderPlacement: FolderPlacement = .top
    private var lastEmptyMessage: String?
    private var lastEmptyState: PaneEmptyState?
    private var hasLoadedOnce: Bool = false
    private var cachedFolderDirectCounts: [String: Int] = [:]
    private var cachedFolderSizes: [String: Int64] = [:]
    private var lastMetricsDirectoryKey: String?
    nonisolated(unsafe) private var visibleMetricsTask: Task<Void, Never>?
    private var dropHighlightIndexPath: IndexPath?
    private var dropHighlightAll: Bool = false
    private lazy var springLoadingBridge = SpringLoadingBridge<IndexPath>(
        resolveTarget: { [weak self] info in
            self?.springLoadingTargetIndexPath(for: info)
        },
        onRefresh: { [weak self] in
            self?.refreshDropHighlights()
        },
        onActivate: { [weak self] ip in
            guard let self, let entry = self.entry(at: ip) else { return }
            self.onOpen?(entry)
        }
    )
    private weak var activeRenameField: InlineRenameOverlayField?
    private let typeAheadMatcher = TypeAheadMatcher()

    private static func metrics(forScaleLevel level: Int) -> (itemSize: NSSize, iconExtent: CGFloat) {
        switch max(-2, min(4, level)) {
        case -2: return (NSSize(width: 74, height: 86), 40)
        case -1: return (NSSize(width: 88, height: 98), 46)
        case 0: return (NSSize(width: 102, height: 108), 52)
        case 1: return (NSSize(width: 122, height: 128), 68)
        case 2: return (NSSize(width: 144, height: 150), 86)
        case 3: return (NSSize(width: 168, height: 174), 106)
        default: return (NSSize(width: 196, height: 202), 128)
        }
    }

    public func syncIconScaleFromSettings(for url: URL? = nil) {
        let settings = AppState.shared.settings
        let targetLevel: Int
        if isSearchResultsMode {
            targetLevel = settings.defaultIconScaleLevel
        } else if let dir = url ?? currentDirectory {
            targetLevel = settings.resolvedIconScaleLevel(for: dir)
        } else {
            targetLevel = settings.defaultIconScaleLevel
        }
        _ = setIconScaleLevel(targetLevel, persist: false)
    }

    @discardableResult
    public func zoomIn() -> Bool {
        setIconScaleLevel(iconScaleLevel + 1, persist: true)
    }

    @discardableResult
    public func zoomOut() -> Bool {
        setIconScaleLevel(iconScaleLevel - 1, persist: true)
    }

    public func resetZoom() {
        _ = setIconScaleLevel(0, persist: true)
    }

    @discardableResult
    public func setIconScaleLevel(_ level: Int, persist: Bool = true) -> Bool {
        let clamped = max(-2, min(4, level))
        guard clamped != iconScaleLevel else { return false }
        iconScaleLevel = clamped
        let m = Self.metrics(forScaleLevel: clamped)
        if let flow = collection.collectionViewLayout as? NSCollectionViewFlowLayout {
            flow.itemSize = m.itemSize
            flow.invalidateLayout()
        }
        let prevSel = collection.selectionIndexPaths
        collection.reloadData()
        if !prevSel.isEmpty {
            collection.selectionIndexPaths = prevSel
            refreshVisibleSelections()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        scheduleVisibleFolderMetricsRefresh()
        if persist, !isSearchResultsMode, let dir = currentDirectory, AppState.shared.settings.rememberFolderSort {
            AppState.shared.updateSettings { s in
                s.updateFolderPreference(for: dir) { pref in
                    pref.iconScaleLevel = clamped
                }
            }
        }
        onIconScaleLevelChanged?(clamped)
        return true
    }

    public var selectedEntries: [FileEntry] {
        collection.selectionIndexPaths.compactMap { entry(at: $0) }
    }

    public var visibleGroupTitles: [String] {
        isGrouped ? groups.map(\.title) : []
    }

    private func entry(at indexPath: IndexPath) -> FileEntry? {
        groups[safe: indexPath.section]?.entries[safe: indexPath.item]
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        visibleMetricsTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 102, height: 108)
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 16, left: 14, bottom: 14, right: 14)

        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsEmptySelection = true
        collection.allowsMultipleSelection = true
        collection.autoresizingMask = [.width]
        collection.backgroundColors = [.clear]
        collection.register(FileIconGridItem.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("FileIconGridItem"))
        collection.register(
            FileGroupHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: FileGroupHeaderView.supplementaryReuseIdentifier
        )
        collection.registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)
        collection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
        collection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)

        collection.onDoubleClickItem = { [weak self] indexPath in
            guard let self, let entry = self.entry(at: indexPath) else { return }
            self.onOpen?(entry)
        }
        collection.onKeyAction = { [weak self] event in
            self?.handleKey(event) ?? false
        }
        collection.onFocused = { [weak self] in self?.onFocused?() }
        collection.onSelectionDidChangeAfterMouse = { [weak self] in
            guard let self else { return }
            self.refreshVisibleSelections()
            self.onSelectionChanged?(self.selectedEntries)
        }
        collection.onPressAndHoldItem = { [weak self] indexPath, screenRect in
            guard let self, self.entry(at: indexPath) != nil else { return }
            self.refreshVisibleSelections()
            self.onSelectionChanged?(self.selectedEntries)
            self.onQuickActionsBarRequested?(screenRect)
        }
        collection.onDropEnded = { [weak self] in self?.clearDropHighlights() }
        collection.onEmptyDropValidate = { [weak self] info in
            self?.validateEmptyDrop(info) ?? []
        }
        collection.onEmptyDropPerform = { [weak self] info in
            self?.performEmptyDrop(info) ?? false
        }
        collection.springLoadingDestination = springLoadingBridge

        let menu = NSMenu()
        menu.delegate = self
        collection.menu = menu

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
        scrollView.documentView = collection
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)
        bottomFadeScrim.isHidden = true
        bottomFadeScrim.attach(to: scrollView) { [weak self] in
            guard let self, self.emptyView.isHidden, !self.entries.isEmpty else { return nil }
            return self.collection.collectionViewLayout?.collectionViewContentSize.height ?? self.collection.frame.height
        }
        addSubview(bottomFadeScrim)
        emptyView.isHidden = true
        emptyView.onAction = { [weak self] action in
            self?.onEmptyStateAction?(action)
        }
        addSubview(emptyView)
        applyTheme()
    }

    public override func layout() {
        super.layout()
        let bottomSafeInset: CGFloat = 6
        scrollView.frame = NSRect(x: 0, y: bottomSafeInset, width: bounds.width, height: max(0, bounds.height - bottomSafeInset))
        scrollView.layoutSubtreeIfNeeded()
        bottomFadeScrim.frame = NSRect(x: 0, y: bottomSafeInset, width: bounds.width, height: min(12, scrollView.frame.height))
        emptyView.frame = bounds
        let contentW = max(120, floor(scrollView.contentSize.width))
        let flow = collection.collectionViewLayout as? NSCollectionViewFlowLayout
        let contentH = max(scrollView.contentSize.height, flow?.collectionViewContentSize.height ?? scrollView.contentSize.height)
        if abs(collection.frame.width - contentW) > 0.5 || abs(collection.frame.height - contentH) > 0.5 {
            collection.frame = NSRect(x: 0, y: 0, width: contentW, height: contentH)
            flow?.invalidateLayout()
        }
        bottomFadeScrim.refreshVisibility()
    }

    public func applyTheme() {
        let bg = AppState.shared.resolvedTheme.canvasBackground
        layer?.backgroundColor = bg.cgColor
        bottomFadeScrim.baseColor = bg
        scrollView.applyThemeToScrollers()
        needsLayout = true
        collection.reloadData()
        emptyView.applyTheme()
        bottomFadeScrim.refreshVisibility()
    }

    public func setEntries(
        _ newEntries: [FileEntry],
        sortKey: SortKey = .name,
        ascending: Bool = true,
        groupBy: GroupByKey = .none,
        folderPlacement: FolderPlacement = AppState.shared.settings.folderPlacement,
        emptyMessage: String? = nil,
        emptyState: PaneEmptyState? = nil
    ) {
        if hasLoadedOnce,
            FileEntry.listContentEquals(newEntries, lastInputEntries),
            lastSortKey == sortKey,
            lastSortAscending == ascending,
            lastGroupBy == groupBy,
            lastFolderPlacement == folderPlacement,
            lastEmptyMessage == emptyMessage,
            lastEmptyState == emptyState
        {
            return
        }
        hasLoadedOnce = true
        lastInputEntries = newEntries
        lastSortKey = sortKey
        lastSortAscending = ascending
        lastGroupBy = groupBy
        lastFolderPlacement = folderPlacement
        lastEmptyMessage = emptyMessage
        lastEmptyState = emptyState

        let prevSelectedIDs = Set(selectedEntries.map(\.id))
        if groupBy == .none {
            isGrouped = false
            entries = newEntries
            groups = newEntries.isEmpty ? [] : [FileEntryGroup(id: "all", title: "", entries: newEntries)]
        } else {
            isGrouped = true
            let built = FileService.groupEntries(
                newEntries,
                by: groupBy,
                sortKey: sortKey,
                ascending: ascending,
                folderPlacement: folderPlacement
            )
            groups = built
            entries = built.flatMap(\.entries)
        }
        collection.collectionViewLayout?.invalidateLayout()
        collection.reloadData()
        if !prevSelectedIDs.isEmpty {
            var paths = Set<IndexPath>()
            for (sec, grp) in groups.enumerated() {
                for (idx, e) in grp.entries.enumerated() where prevSelectedIDs.contains(e.id) {
                    paths.insert(IndexPath(item: idx, section: sec))
                }
            }
            if !paths.isEmpty {
                collection.selectionIndexPaths = paths
                refreshVisibleSelections()
            }
        }
        emptyView.isHidden = !newEntries.isEmpty
        if newEntries.isEmpty {
            if let emptyState {
                emptyView.configure(state: emptyState)
            } else if let emptyMessage {
                emptyView.setTitle(
                    emptyMessage,
                    subtitle: GotooL10n.text(
                        "emptyState.quickFilterNoMatch.subtitle",
                        defaultValue: "Clear the quick filter or try a different keyword."
                    )
                )
            } else {
                emptyView.configure(state: .emptyFolder(canPaste: false))
            }
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        scheduleVisibleFolderMetricsRefresh()
    }

    private var currentDirectoryKey: String? {
        currentDirectory.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString }
    }

    private var effectiveCalculateAllFolderSizes: Bool {
        let settings = AppState.shared.settings
        return isSearchResultsMode
            ? settings.calculateAllFolderSizes
            : settings.resolvedCalculateAllFolderSizes(for: currentDirectory)
    }

    @objc private func handleScrollBoundsChanged(_ notification: Notification) {
        scheduleVisibleFolderMetricsRefresh()
    }

    private func indexPath(forEntryID entryID: String) -> IndexPath? {
        for (section, grp) in groups.enumerated() {
            if let item = grp.entries.firstIndex(where: { $0.id == entryID }) {
                return IndexPath(item: item, section: section)
            }
        }
        return nil
    }

    private func presentContextMenu(anchoredTo anchorView: NSView) {
        guard let menu = collection.menu else { return }
        if let onPresented = onContextMenuPresentedForTesting {
            menuNeedsUpdate(menu)
            onPresented(menu, anchorView)
            return
        }
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: anchorView.bounds.height + 4),
            in: anchorView
        )
    }

    internal func refreshVisibleFolderMetricsForTesting() {
        scheduleVisibleFolderMetricsRefresh()
    }

    internal func waitForVisibleFolderMetricsForTesting() async {
        await visibleMetricsTask?.value
    }

    private func visibleEligibleFoldersForMetrics() -> [(path: String, url: URL)] {
        let visiblePaths = collection.indexPathsForVisibleItems().sorted()
        var candidates: [FileEntry] = []
        if !visiblePaths.isEmpty {
            candidates.reserveCapacity(visiblePaths.count)
            for ip in visiblePaths {
                if let entry = entry(at: ip) {
                    candidates.append(entry)
                }
            }
        } else if !entries.isEmpty {
            candidates = Array(entries.prefix(48))
        }
        var seen: Set<String> = []
        var result: [(path: String, url: URL)] = []
        for entry in candidates where DirectorySizeCache.isEligibleInMemory(entry: entry) {
            let path = entry.url.standardizedFileURL.path
            if seen.insert(path).inserted {
                result.append((path: path, url: entry.url))
            }
        }
        return result
    }

    private func applyCachedMetricsToVisibleItems(forPaths paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for ip in collection.indexPathsForVisibleItems() {
            guard let item = collection.item(at: ip) as? FileIconGridItem,
                let entry = entry(at: ip),
                entry.isDirectory
            else {
                continue
            }
            let path = entry.url.standardizedFileURL.path
            guard paths.contains(path) else { continue }
            item.updateFolderMetrics(
                entry: entry,
                directItemCount: cachedFolderDirectCounts[path],
                byteSize: cachedFolderSizes[path],
                iconScaleLevel: iconScaleLevel
            )
        }
    }

    private func scheduleVisibleFolderMetricsRefresh() {
        visibleMetricsTask?.cancel()
        visibleMetricsTask = nil

        let dirKey = currentDirectoryKey
        if dirKey != lastMetricsDirectoryKey {
            cachedFolderDirectCounts.removeAll()
            cachedFolderSizes.removeAll()
            lastMetricsDirectoryKey = dirKey
        }

        let visibleFolders = visibleEligibleFoldersForMetrics()
        guard !visibleFolders.isEmpty else { return }

        let countCache = folderDirectCountCacheForTesting ?? FolderDirectCountCache.shared
        let sizeCache = folderSizeCacheForTesting ?? DirectorySizeCache.shared
        let includeHidden = AppState.shared.settings.showHiddenFiles
        let shouldScanSizes = effectiveCalculateAllFolderSizes && iconScaleLevel >= 0
        let expectedDirectoryKey = dirKey
        let expectedScaleLevel = iconScaleLevel

        let pendingCounts = visibleFolders.filter { cachedFolderDirectCounts[$0.path] == nil }
        let pendingSizes = visibleFolders.filter { cachedFolderSizes[$0.path] == nil }
        guard !pendingCounts.isEmpty || !pendingSizes.isEmpty else { return }

        visibleMetricsTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let warmCounts: [String: FolderDirectCountResult] =
                pendingCounts.isEmpty
                ? [:]
                : await countCache.cachedCounts(for: pendingCounts.map(\.url), includeHidden: includeHidden)
            let warmSizes: [String: DirectorySizeResult] =
                pendingSizes.isEmpty
                ? [:]
                : await sizeCache.cachedSizes(for: pendingSizes.map(\.url))

            guard !Task.isCancelled, self.currentDirectoryKey == expectedDirectoryKey else { return }

            var updatedPaths: Set<String> = []
            var uncachedCounts: [(path: String, url: URL)] = []
            for item in pendingCounts {
                if let hit = warmCounts[item.path] {
                    self.cachedFolderDirectCounts[item.path] = hit.directItemCount
                    updatedPaths.insert(item.path)
                } else {
                    uncachedCounts.append(item)
                }
            }

            var uncachedSizes: [(path: String, url: URL)] = []
            for item in pendingSizes {
                if let hit = warmSizes[item.path] {
                    self.cachedFolderSizes[item.path] = hit.bytes
                    updatedPaths.insert(item.path)
                } else if shouldScanSizes {
                    uncachedSizes.append(item)
                }
            }

            if !updatedPaths.isEmpty {
                self.applyCachedMetricsToVisibleItems(forPaths: updatedPaths)
            }

            if !uncachedCounts.isEmpty {
                await withTaskGroup(of: (String, FolderDirectCountResult?).self) { group in
                    var iterator = uncachedCounts.makeIterator()
                    let maxInFlight = 4
                    for _ in 0..<maxInFlight {
                        guard let nextItem = iterator.next() else { break }
                        group.addTask {
                            let res = await countCache.directCount(for: nextItem.url, includeHidden: includeHidden)
                            return (nextItem.path, res)
                        }
                    }
                    for await (path, result) in group {
                        guard !Task.isCancelled, self.currentDirectoryKey == expectedDirectoryKey else {
                            group.cancelAll()
                            break
                        }
                        if let result {
                            self.cachedFolderDirectCounts[path] = result.directItemCount
                            self.applyCachedMetricsToVisibleItems(forPaths: [path])
                        }
                        if let nextItem = iterator.next() {
                            group.addTask {
                                let res = await countCache.directCount(for: nextItem.url, includeHidden: includeHidden)
                                return (nextItem.path, res)
                            }
                        }
                    }
                }
            }

            guard !Task.isCancelled,
                shouldScanSizes,
                self.effectiveCalculateAllFolderSizes,
                self.iconScaleLevel == expectedScaleLevel,
                self.currentDirectoryKey == expectedDirectoryKey,
                !uncachedSizes.isEmpty
            else {
                return
            }

            await withTaskGroup(of: (String, DirectorySizeResult?).self) { group in
                var iterator = uncachedSizes.makeIterator()
                let maxInFlight = 2
                for _ in 0..<maxInFlight {
                    guard let nextItem = iterator.next() else { break }
                    group.addTask {
                        let res = await sizeCache.size(for: nextItem.url)
                        return (nextItem.path, res)
                    }
                }
                for await (path, result) in group {
                    guard !Task.isCancelled,
                        self.effectiveCalculateAllFolderSizes,
                        self.currentDirectoryKey == expectedDirectoryKey
                    else {
                        group.cancelAll()
                        break
                    }
                    if let result {
                        self.cachedFolderSizes[path] = result.bytes
                        self.applyCachedMetricsToVisibleItems(forPaths: [path])
                    }
                    if let nextItem = iterator.next() {
                        group.addTask {
                            let res = await sizeCache.size(for: nextItem.url)
                            return (nextItem.path, res)
                        }
                    }
                }
            }
        }
    }

    public func selectURLs(_ urls: Set<URL>) {
        let keys = Set(urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
        var pathsToSelect = Set<IndexPath>()
        for (sec, grp) in groups.enumerated() {
            for (idx, e) in grp.entries.enumerated() {
                let key = e.url.isFileURL ? e.url.standardizedFileURL.path : e.url.absoluteString
                if keys.contains(key) {
                    pathsToSelect.insert(IndexPath(item: idx, section: sec))
                }
            }
        }
        collection.deselectAll(nil)
        collection.selectItems(at: pathsToSelect, scrollPosition: [])
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func selectAllEntries() {
        collection.selectAll(nil)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func deselectAllEntries() {
        collection.deselectAll(nil)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func invertSelection() {
        let cur = collection.selectionIndexPaths
        var next = Set<IndexPath>()
        for (sec, grp) in groups.enumerated() {
            for i in 0..<grp.entries.count {
                let ip = IndexPath(item: i, section: sec)
                if !cur.contains(ip) { next.insert(ip) }
            }
        }
        collection.selectionIndexPaths = next
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func selectSameType() {
        let sel = selectedEntries
        guard !sel.isEmpty else { return }
        let wantDirs = sel.contains(where: \.isDirectory)
        let targetExts = Set(sel.filter { !$0.isDirectory }.map(\.fileExtension))
        var next = Set<IndexPath>()
        for (sec, grp) in groups.enumerated() {
            for (i, e) in grp.entries.enumerated() {
                if (e.isDirectory && wantDirs) || (!e.isDirectory && targetExts.contains(e.fileExtension)) {
                    next.insert(IndexPath(item: i, section: sec))
                }
            }
        }
        collection.selectionIndexPaths = next
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func focusCollection(selectFirstIfEmpty: Bool = false) {
        window?.makeFirstResponder(collection)
        if selectFirstIfEmpty && collection.selectionIndexPaths.isEmpty,
            let firstGrp = groups.firstIndex(where: { !$0.entries.isEmpty })
        {
            let ip = IndexPath(item: 0, section: firstGrp)
            collection.selectionIndexPaths = [ip]
            collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
            refreshVisibleSelections()
            onSelectionChanged?(selectedEntries)
        }
    }

    internal func forwardKeyDown(_ event: NSEvent) {
        collection.keyDown(with: event)
    }

    internal func handleKeyEventForTesting(_ event: NSEvent) -> Bool {
        handleKey(event)
    }

    private func flatEntryIndex(for indexPath: IndexPath) -> Int? {
        guard indexPath.section >= 0, indexPath.section < groups.count else { return nil }
        let group = groups[indexPath.section]
        guard indexPath.item >= 0, indexPath.item < group.entries.count else { return nil }
        var offset = 0
        for section in 0..<indexPath.section {
            offset += groups[section].entries.count
        }
        return offset + indexPath.item
    }

    private func indexPath(forFlatEntryIndex flatIndex: Int) -> IndexPath? {
        guard flatIndex >= 0 else { return nil }
        var remaining = flatIndex
        for (section, grp) in groups.enumerated() {
            let count = grp.entries.count
            if remaining < count {
                return IndexPath(item: remaining, section: section)
            }
            remaining -= count
        }
        return nil
    }

    private func isSelectionAtLeadingEdge() -> Bool {
        if collection.selectionIndexPaths.isEmpty {
            return true
        }
        guard let primary = collection.selectionIndexPaths.sorted().first else {
            return true
        }
        if let frame = collection.collectionViewLayout?.layoutAttributesForItem(at: primary)?.frame,
            frame.width > 0
        {
            let leadingInset = (collection.collectionViewLayout as? NSCollectionViewFlowLayout)?.sectionInset.left ?? 14
            return frame.minX <= leadingInset + 2
        }
        return primary.item == 0
    }

    internal var activeRenameFieldForTesting: InlineRenameOverlayField? { activeRenameField }

    @discardableResult
    public func startInlineRename(showFormatPicker: Bool = false) -> Bool {
        if activeRenameField != nil {
            activeRenameField?.removeFromSuperview()
            activeRenameField = nil
            onInlineRenameEnded?()
        }

        guard let ip = collection.selectionIndexPaths.first,
            let entry = entry(at: ip),
            !entry.isRemote
        else {
            return false
        }
        collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        collection.layoutSubtreeIfNeeded()
        guard let gridItem = collection.item(at: ip) as? FileIconGridItem else { return false }

        let anchorInCollection = collection.convert(gridItem.renameAnchorFrameInItem, from: gridItem.view)
        let cardInCollection = collection.convert(gridItem.view.bounds, from: gridItem.view)
        let width = max(92, cardInCollection.width - 4)
        let height: CGFloat = 34
        let overlayX = max(2, min(collection.bounds.width - width - 2, cardInCollection.midX - width / 2))
        let overlayY = max(2, min(collection.bounds.height - height - 2, anchorInCollection.midY - height / 2))
        let field = InlineRenameOverlayField(frame: NSRect(x: overlayX, y: overlayY, width: width, height: height))
        gridItem.setTitleHiddenForRename(true)
        collection.addSubview(field)
        activeRenameField = field
        field.onTextChanged = { [weak self] text in
            self?.onInlineRenameTextChanged?(text)
        }
        field.begin(entry: entry, multiLineCentered: true, font: DesignTokens.fontSmall(11.5)) { [weak self, weak field, weak gridItem] newName in
            field?.removeFromSuperview()
            gridItem?.setTitleHiddenForRename(false)
            if self?.activeRenameField === field {
                self?.activeRenameField = nil
            }
            self?.onInlineRenameEnded?()
            self?.window?.makeFirstResponder(self?.collection)
            if let newName {
                self?.onInlineRename?(entry, newName)
            }
        }
        if showFormatPicker && !entry.isDirectory {
            field.onFormatCycle = { [weak self] delta in
                self?.onInlineRenameFormatCycle?(delta) ?? false
            }
            onInlineRenameFormatBarStart?(field, entry.name) { [weak field] preset in
                field?.applyFormatPreset(preset)
            }
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let charsLower = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch event.keyCode {
        case 123 where mods.isEmpty:
            if isSelectionAtLeadingEdge(), onNavigateToSidebar?() == true {
                return true
            }
        case 49 where flags.isEmpty:
            onQuickLook?()
            return true
        case 36 where flags.isEmpty:
            let selCount = selectedEntries.count
            if selCount > 1 {
                onRequestBatchRename?()
                return true
            } else if selCount == 1 {
                onRenameRequested?()
                return true
            }
        case 53 where flags.isEmpty:
            if AppState.shared.clipboardService.cancelCut() {
                onCancelOrClearSelection?()
                return true
            }
            if !selectedEntries.isEmpty {
                deselectAllEntries()
                onCancelOrClearSelection?()
                return true
            }
        case 115 where flags.isEmpty:  // Home
            if let firstGrp = groups.firstIndex(where: { !$0.entries.isEmpty }) {
                let ip = IndexPath(item: 0, section: firstGrp)
                collection.selectionIndexPaths = [ip]
                collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
                refreshVisibleSelections()
                onSelectionChanged?(selectedEntries)
                return true
            }
        case 119 where flags.isEmpty:  // End
            if let lastGrp = groups.lastIndex(where: { !$0.entries.isEmpty }) {
                let ip = IndexPath(item: groups[lastGrp].entries.count - 1, section: lastGrp)
                collection.selectionIndexPaths = [ip]
                collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
                refreshVisibleSelections()
                onSelectionChanged?(selectedEntries)
                return true
            }
        case 125 where flags.contains(.command):
            let sel = selectedEntries
            if !sel.isEmpty {
                if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onOpen?(first) }
                return true
            }
        case 126 where flags.contains(.command):
            onGoUp?(); return true
        case 51 where flags.contains(.command):
            if flags.contains(.option) {
                NSApp.sendAction(NSSelectorFromString("deleteDirectly"), to: nil, from: nil)
            } else {
                onDeleteRequested?()
            }
            return true
        case 44 where flags.isEmpty:
            onRequestQuickFilter?(); return true
        default:
            if flags == .command && charsLower == "o" {
                let sel = selectedEntries
                if !sel.isEmpty {
                    if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onOpen?(first) }
                    return true
                }
            }
        }
        guard let character = TypeAheadMatcher.extractCharacter(from: event) else {
            return false
        }
        let curIdx = collection.selectionIndexPaths.first.flatMap { flatEntryIndex(for: $0) }
        if let matched = typeAheadMatcher.feed(character: character, entries: entries, currentIndex: curIdx),
            let ip = indexPath(forFlatEntryIndex: matched)
        {
            collection.selectionIndexPaths = [ip]
            collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
            refreshVisibleSelections()
            onSelectionChanged?(selectedEntries)
            return true
        }
        return false
    }
}

extension FileIconsView: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        onFocused?()
        menu.removeAllItems()
        activeStripMenuController = nil
        if let built = onContextMenuRequested?(selectedEntries) {
            activeStripMenuController = FileContextMenu.transferItems(from: built, to: menu)
        }
    }

    public func menuWillOpen(_ menu: NSMenu) {
        activeStripMenuController?.menuWillOpen(menu)
    }

    public func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        activeStripMenuController?.menu(menu, willHighlight: item)
    }

    public func menuDidClose(_ menu: NSMenu) {
        activeStripMenuController?.menuDidClose(menu)
        activeStripMenuController = nil
    }
}

extension FileIconsView: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    public func numberOfSections(in collectionView: NSCollectionView) -> Int {
        groups.count
    }

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        groups[safe: section]?.entries.count ?? 0
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("FileIconGridItem"), for: indexPath)
        guard let gridItem = item as? FileIconGridItem, let entry = entry(at: indexPath) else {
            return item
        }
        let selected = collectionView.selectionIndexPaths.contains(indexPath)
        let isCut = cutPaths.contains(entry.url.standardizedFileURL.path)
        let iconExtent = Self.metrics(forScaleLevel: iconScaleLevel).iconExtent
        let folderPath = entry.url.standardizedFileURL.path
        let cachedDirectCount = entry.isDirectory ? cachedFolderDirectCounts[folderPath] : nil
        let cachedByteSize = entry.isDirectory ? cachedFolderSizes[folderPath] : nil
        let entryID = entry.id
        gridItem.configure(
            entry: entry,
            selected: selected,
            showExtension: AppState.shared.settings.showFileExtensions,
            isCut: isCut,
            iconExtent: iconExtent,
            typographyTier: typographyTier,
            iconScaleLevel: iconScaleLevel,
            directItemCount: cachedDirectCount,
            byteSize: cachedByteSize,
            shouldFetchMetricsDirectly: false
        )
        gridItem.onInspectRequested = { [weak self] in
            guard let self else { return }
            self.onFocused?()
            guard let resolvedIP = self.indexPath(forEntryID: entryID),
                let resolvedEntry = self.entry(at: resolvedIP)
            else {
                return
            }
            if self.collection.selectionIndexPaths != [resolvedIP] {
                self.collection.selectionIndexPaths = [resolvedIP]
                self.refreshVisibleSelections()
                self.onSelectionChanged?(self.selectedEntries)
            }
            self.onInspectEntry?(resolvedEntry)
        }
        gridItem.onContextMenuRequested = { [weak self] anchorButton in
            guard let self else { return }
            self.onFocused?()
            guard let resolvedIP = self.indexPath(forEntryID: entryID) else { return }
            if !self.collection.selectionIndexPaths.contains(resolvedIP) {
                self.collection.selectionIndexPaths = [resolvedIP]
                self.refreshVisibleSelections()
                self.onSelectionChanged?(self.selectedEntries)
            }
            self.presentContextMenu(anchoredTo: anchorButton)
        }
        gridItem.setDropTarget(dropHighlightIndexPath == indexPath, selected: selected, entry: entry)
        return gridItem
    }

    public func collectionView(
        _ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSView {
        guard kind == NSCollectionView.elementKindSectionHeader else { return NSView() }
        let view = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: FileGroupHeaderView.supplementaryReuseIdentifier,
            for: indexPath
        )
        if let header = view as? FileGroupHeaderView, let grp = groups[safe: indexPath.section] {
            header.configure(title: grp.title, count: grp.entries.count, typographyTier: typographyTier, horizontalInsets: .icons)
        }
        return view
    }

    public func collectionView(
        _ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int
    ) -> NSSize {
        guard isGrouped else { return .zero }
        return NSSize(width: max(120, collectionView.bounds.width), height: 30)
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int)
        -> NSEdgeInsets
    {
        isGrouped
            ? NSEdgeInsets(top: 6, left: 14, bottom: 14, right: 14)
            : NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    private func refreshVisibleSelections() {
        let sel = collection.selectionIndexPaths
        for ip in collection.indexPathsForVisibleItems() {
            if let item = collection.item(at: ip) as? FileIconGridItem, let entry = entry(at: ip) {
                item.updateSelected(sel.contains(ip), entry: entry)
            }
        }
    }

    private func refreshVisibleItemsAppearance() {
        let sel = collection.selectionIndexPaths
        for ip in collection.indexPathsForVisibleItems() {
            if let item = collection.item(at: ip) as? FileIconGridItem, let entry = entry(at: ip) {
                item.setCutState(cutPaths.contains(entry.url.standardizedFileURL.path), entry: entry)
                item.updateSelected(sel.contains(ip), entry: entry)
            }
        }
    }

    public func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.contains { entry(at: $0)?.isRemote == false }
    }

    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let entry = entry(at: indexPath) else { return nil }
        return FileDragDrop.pasteboardWriter(for: entry)
    }

    public func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let ip = proposedIndexPath.pointee as IndexPath
        let hovered = (dropOperation.pointee == .on) ? entry(at: ip) : nil
        let result = FileDragDrop.validateDrop(
            info: draggingInfo,
            hoveredEntry: hovered,
            fallbackDirectory: currentDirectory,
            allowPromises: true,
            allowWritableArchive: true
        )
        guard !result.operation.isEmpty else {
            clearDropHighlights()
            return []
        }
        dropHighlightIndexPath = result.targetsHoveredEntry ? ip : nil
        dropHighlightAll = !result.targetsHoveredEntry
        refreshDropHighlights()
        return result.operation
    }

    public func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        defer { clearDropHighlights() }
        let hovered = (dropOperation == .on) ? entry(at: indexPath) : nil
        return FileDragDrop.acceptDrop(
            info: draggingInfo,
            hoveredEntry: hovered,
            fallbackDirectory: currentDirectory,
            allowPromises: true,
            allowWritableArchive: true,
            onDropURLs: onDropURLs
        )
    }

    public func collectionView(
        _ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation
    ) {
        clearDropHighlights()
    }

    private func validateEmptyDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        let result = FileDragDrop.validateDrop(info: info, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false)
        guard !result.operation.isEmpty else {
            clearDropHighlights()
            return []
        }
        dropHighlightIndexPath = nil
        dropHighlightAll = true
        refreshDropHighlights()
        return result.operation
    }

    private func performEmptyDrop(_ info: NSDraggingInfo) -> Bool {
        defer { clearDropHighlights() }
        return FileDragDrop.acceptDrop(info: info, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false, onDropURLs: onDropURLs)
    }

    private func refreshDropHighlights() {
        let sel = collection.selectionIndexPaths
        for ip in collection.indexPathsForVisibleItems() {
            if let item = collection.item(at: ip) as? FileIconGridItem, let entry = entry(at: ip) {
                let springHighlight: NSSpringLoadingHighlight =
                    (springLoadingBridge.target == ip) ? springLoadingBridge.highlight : .none
                item.setDropTarget(
                    dropHighlightIndexPath == ip,
                    selected: sel.contains(ip),
                    entry: entry,
                    springLoadingHighlight: springHighlight
                )
            }
        }
        if dropHighlightAll {
            layer?.borderWidth = 2
            layer?.borderColor = AppState.shared.resolvedTheme.accent.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }

    private func clearDropHighlights() {
        let hadSpring = springLoadingBridge.target != nil || springLoadingBridge.highlight != .none
        springLoadingBridge.exit()
        if dropHighlightIndexPath != nil || dropHighlightAll || hadSpring {
            dropHighlightIndexPath = nil
            dropHighlightAll = false
            refreshDropHighlights()
        }
    }

    private func springLoadingTargetIndexPath(for draggingInfo: NSDraggingInfo) -> IndexPath? {
        let pt = collection.convert(draggingInfo.draggingLocation, from: nil)
        guard let ip = collection.indexPathForItem(at: pt),
            let entry = entry(at: ip),
            entry.isDirectory,
            !entry.isRemote,
            !entry.isArchiveMember,
            entry.url.isFileURL,
            !NSWorkspace.shared.isFilePackage(atPath: entry.url.path)
        else {
            return nil
        }
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            guard !FileDragDrop.resolveDropOperation(urls: urls, destination: entry.url, forceCopy: isCopy).isEmpty else {
                return nil
            }
            return ip
        }
        let promises = FileDragDrop.filePromiseReceivers(from: draggingInfo)
        return promises.isEmpty ? nil : ip
    }
}

private final class FileIconCollectionView: FileBrowserCollectionView, NSSpringLoadingDestination {
    var onKeyAction: ((NSEvent) -> Bool)?
    weak var springLoadingDestination: (any NSSpringLoadingDestination)?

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

    override func keyDown(with event: NSEvent) {
        if onKeyAction?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// Optically centered hairline hover action button (`24×24pt`) for `FileIconGridItem` tiles.
@MainActor
internal final class FileIconTileActionButton: NSControl {
    internal let symbolName: String
    internal let pointSize: CGFloat
    internal let weight: NSFont.Weight
    internal var onAction: ((FileIconTileActionButton) -> Void)?

    private var isPointerHovered = false
    private var isPressed = false
    private var hoverTrackingArea: NSTrackingArea?

    internal var currentStrokeWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }

    internal init(
        symbolName: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .medium,
        accessibilityLabel: String
    ) {
        self.symbolName = symbolName
        self.pointSize = pointSize
        self.weight = weight
        super.init(frame: NSRect(x: 0, y: 0, width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerHovered = false
        isPressed = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isHidden else { return }
        isPressed = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, !isHidden else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if isPressed != inside {
            isPressed = inside
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, !isHidden else { return }
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        let pt = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(pt) {
            onAction?(self)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHidden else { return false }
        onAction?(self)
        return true
    }

    internal func triggerActionForTesting() {
        onAction?(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let inset = strokeW / 2.0
        let circleRect = bounds.insetBy(dx: inset, dy: inset)
        guard circleRect.width > 0, circleRect.height > 0 else { return }

        let pillPath = NSBezierPath(ovalIn: circleRect)
        let fillColor: NSColor
        if isPressed {
            fillColor = theme.controlPressed
        } else if isPointerHovered {
            fillColor = theme.controlHover
        } else {
            fillColor = theme.surfaceRaised
        }
        fillColor.setFill()
        pillPath.fill()

        let strokeColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        strokeColor.setStroke()
        pillPath.lineWidth = strokeW
        pillPath.stroke()

        let symbolTint = (isPointerHovered || isPressed) ? theme.inkPrimary : theme.inkSecondary
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: pointSize,
            weight: weight,
            tint: symbolTint,
            in: bounds,
            accessibilityDescription: accessibilityLabel(),
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: isFlipped
        )
    }
}

@MainActor
private final class FileIconCardView: BackgroundView {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

@MainActor
public final class FileIconGridItem: NSCollectionViewItem {
    public var onInspectRequested: (() -> Void)?
    public var onContextMenuRequested: ((NSView) -> Void)?
    internal var folderDirectCountCacheForTesting: FolderDirectCountCache?
    internal var folderSizeCacheForTesting: DirectorySizeCache?

    private let cardView = FileIconCardView(frame: .zero)
    private let iconView = NSImageView()
    private let cloudBadgeBg = BackgroundView(frame: .zero)
    private let cloudBadgeIcon = NSImageView()
    private let folderNoteBadgeBg = BackgroundView(frame: .zero)
    private let folderNoteBadgeIcon = GotooCenteredSymbolView(
        symbol: "note.text",
        pointSize: 8.5,
        weight: .medium
    )
    private let infoButton = FileIconTileActionButton(
        symbolName: "info.circle",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text(
            "fileIcons.hover.inspectFolder.a11y",
            defaultValue: "Preview folder in Inspector"
        )
    )
    private let moreButton = FileIconTileActionButton(
        symbolName: "ellipsis",
        pointSize: 11.5,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text(
            "fileIcons.hover.moreActions.a11y",
            defaultValue: "Show actions menu"
        )
    )
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var moreTrailingConstraint: NSLayoutConstraint?
    private var moreLeadingConstraint: NSLayoutConstraint?
    private var moreTopConstraint: NSLayoutConstraint?
    private var currentEntryID: String = ""
    private var currentEntryIsDirectory: Bool = false
    private var currentIconScaleLevel: Int = 0
    private var isCardHovered: Bool = false
    private var folderAppearanceTask: Task<Void, Never>?
    private var folderNoteTask: Task<Void, Never>?
    private var folderMetricsTask: Task<Void, Never>?
    private var isDropHighlighted = false
    private var springLoadingHighlight: NSSpringLoadingHighlight = .none

    public var isShowingFolderNoteBadgeForTesting: Bool {
        !folderNoteBadgeBg.isHidden
    }

    internal var subtitleTextForTesting: String {
        subLabel.stringValue
    }

    internal var infoButtonForTesting: FileIconTileActionButton {
        infoButton
    }

    internal var moreButtonForTesting: FileIconTileActionButton {
        moreButton
    }

    internal var cloudBadgeFrameForTesting: NSRect {
        cloudBadgeBg.frame
    }

    internal var folderNoteBadgeFrameForTesting: NSRect {
        folderNoteBadgeBg.frame
    }

    internal func setHoveredForTesting(_ hovered: Bool) {
        setCardHovered(hovered)
    }

    internal func triggerInfoButtonForTesting() {
        infoButton.triggerActionForTesting()
    }

    internal func triggerMoreButtonForTesting() {
        moreButton.triggerActionForTesting()
    }

    internal func waitForFolderMetricsTaskForTesting() async {
        await folderMetricsTask?.value
    }

    public override var isSelected: Bool {
        didSet {
            if isSelected != oldValue {
                applySelectionAppearance()
            }
        }
    }

    public override func loadView() {
        view = cardView
        cardView.cornerRadius = DesignTokens.radiusPanel
        setup()
    }

    private func setup() {
        iconView.imageScaling = .scaleProportionallyUpOrDown

        cloudBadgeBg.cornerRadius = DesignTokens.radiusPanel
        cloudBadgeBg.borderWidth = 0.5
        cloudBadgeBg.isHidden = true
        cloudBadgeIcon.imageScaling = .scaleProportionallyUpOrDown
        cloudBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        cloudBadgeBg.addSubview(cloudBadgeIcon)
        NSLayoutConstraint.activate([
            cloudBadgeIcon.centerXAnchor.constraint(equalTo: cloudBadgeBg.centerXAnchor),
            cloudBadgeIcon.centerYAnchor.constraint(equalTo: cloudBadgeBg.centerYAnchor),
            cloudBadgeIcon.widthAnchor.constraint(equalToConstant: 11),
            cloudBadgeIcon.heightAnchor.constraint(equalToConstant: 11),
        ])

        let noteBadgeA11y = GotooL10n.text("folderNote.badge.a11y", defaultValue: "Has folder note")
        folderNoteBadgeBg.cornerRadius = 8
        folderNoteBadgeBg.borderWidth = DesignTokens.strokeHairline
        folderNoteBadgeBg.isHidden = true
        folderNoteBadgeBg.setAccessibilityElement(true)
        folderNoteBadgeBg.setAccessibilityRole(.image)
        folderNoteBadgeBg.setAccessibilityLabel(noteBadgeA11y)
        folderNoteBadgeIcon.accessibilityLabel = noteBadgeA11y
        folderNoteBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        folderNoteBadgeBg.addSubview(folderNoteBadgeIcon)
        NSLayoutConstraint.activate([
            folderNoteBadgeIcon.leadingAnchor.constraint(equalTo: folderNoteBadgeBg.leadingAnchor),
            folderNoteBadgeIcon.trailingAnchor.constraint(equalTo: folderNoteBadgeBg.trailingAnchor),
            folderNoteBadgeIcon.topAnchor.constraint(equalTo: folderNoteBadgeBg.topAnchor),
            folderNoteBadgeIcon.bottomAnchor.constraint(equalTo: folderNoteBadgeBg.bottomAnchor),
        ])

        infoButton.isHidden = true
        infoButton.onAction = { [weak self] _ in
            self?.onInspectRequested?()
        }
        moreButton.isHidden = true
        moreButton.onAction = { [weak self] button in
            self?.onContextMenuRequested?(button)
        }
        refreshHoverButtonTooltips()

        cardView.onHoverChanged = { [weak self] hovered in
            self?.setCardHovered(hovered)
        }

        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        subLabel.alignment = .center
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.maximumNumberOfLines = 1
        subLabel.cell?.truncatesLastVisibleLine = true
        subLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        subLabel.font = DesignTokens.fontMonoDigits(10)

        for v: NSView in [iconView, cloudBadgeBg, folderNoteBadgeBg, titleLabel, subLabel, infoButton, moreButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let iconW = iconView.widthAnchor.constraint(equalToConstant: 52)
        let iconH = iconView.heightAnchor.constraint(equalToConstant: 52)
        iconWidthConstraint = iconW
        iconHeightConstraint = iconH

        let trailingMore = moreButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4)
        let leadingMore = moreButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4)
        let topMore = moreButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 4)
        moreTrailingConstraint = trailingMore
        moreLeadingConstraint = leadingMore
        moreTopConstraint = topMore
        leadingMore.isActive = false

        let buttonSide = DesignTokens.minPointerTarget
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconW,
            iconH,

            cloudBadgeBg.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -2),
            cloudBadgeBg.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            cloudBadgeBg.widthAnchor.constraint(equalToConstant: 18),
            cloudBadgeBg.heightAnchor.constraint(equalToConstant: 18),

            folderNoteBadgeBg.bottomAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 2),
            folderNoteBadgeBg.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            folderNoteBadgeBg.widthAnchor.constraint(equalToConstant: 16),
            folderNoteBadgeBg.heightAnchor.constraint(equalToConstant: 16),

            infoButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            infoButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            infoButton.widthAnchor.constraint(equalToConstant: buttonSide),
            infoButton.heightAnchor.constraint(equalToConstant: buttonSide),

            trailingMore,
            topMore,
            moreButton.widthAnchor.constraint(equalToConstant: buttonSide),
            moreButton.heightAnchor.constraint(equalToConstant: buttonSide),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            subLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
        ])
    }

    private func refreshHoverButtonTooltips() {
        infoButton.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("fileIcons.hover.inspectFolder", defaultValue: "Preview in Inspector"),
            action: .togglePreview
        )
        moreButton.toolTip = GotooL10n.text("fileIcons.hover.moreActions", defaultValue: "More Actions")
    }

    private func setCardHovered(_ hovered: Bool) {
        isCardHovered = hovered
        updateHoverButtonsVisibility()
    }

    private func updateHoverButtonsVisibility() {
        infoButton.isHidden = !(isCardHovered && currentEntryIsDirectory)
        moreButton.isHidden = !(isCardHovered && currentIconScaleLevel >= 0)
        if !infoButton.isHidden {
            infoButton.needsDisplay = true
        }
        if !moreButton.isHidden {
            moreButton.needsDisplay = true
        }
    }

    private func updateMoreButtonPlacement() {
        let avoidCloudBadge = !cloudBadgeBg.isHidden
        moreTrailingConstraint?.isActive = !avoidCloudBadge
        moreLeadingConstraint?.isActive = avoidCloudBadge
        moreTopConstraint?.constant = (avoidCloudBadge && currentEntryIsDirectory) ? 32 : 4
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderMetricsTask?.cancel()
        folderMetricsTask = nil
        folderNoteBadgeBg.isHidden = true
        folderNoteBadgeBg.toolTip = nil
        folderNoteBadgeIcon.toolTip = nil
        isCardHovered = false
        infoButton.isHidden = true
        moreButton.isHidden = true
        onInspectRequested = nil
        onContextMenuRequested = nil
        currentEntryID = ""
        currentEntryIsDirectory = false
    }

    private func applyFolderNoteBadge(_ badge: FolderNoteBadgeState, theme: ResolvedTheme) {
        if badge.hasNote {
            let tip = GotooL10n.text("folderNote.badge.tooltip", defaultValue: "Folder has a note")
            folderNoteBadgeBg.backgroundColor = theme.surfaceRaised
            folderNoteBadgeBg.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            folderNoteBadgeBg.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
            folderNoteBadgeBg.toolTip = tip
            folderNoteBadgeIcon.tintColor = badge.color?.dotColor(for: theme) ?? theme.inkSecondary
            folderNoteBadgeIcon.toolTip = tip
            folderNoteBadgeBg.isHidden = false
        } else {
            folderNoteBadgeBg.isHidden = true
            folderNoteBadgeBg.toolTip = nil
            folderNoteBadgeIcon.toolTip = nil
        }
    }

    public func updateFolderMetrics(
        entry: FileEntry,
        directItemCount: Int?,
        byteSize: Int64?,
        iconScaleLevel: Int
    ) {
        guard currentEntryID == entry.id else { return }
        subLabel.stringValue = FileIconTileSubtitleFormatter.folderSubtitle(
            entry: entry,
            directItemCount: directItemCount,
            byteSize: byteSize,
            iconScaleLevel: iconScaleLevel
        )
    }

    public func configure(
        entry: FileEntry,
        selected: Bool,
        showExtension: Bool,
        isCut: Bool = false,
        iconExtent: CGFloat = 52,
        typographyTier: TypographyTier = .standard,
        iconScaleLevel: Int = 0,
        directItemCount: Int? = nil,
        byteSize: Int64? = nil,
        shouldFetchMetricsDirectly: Bool = true
    ) {
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderMetricsTask?.cancel()
        folderMetricsTask = nil
        folderNoteBadgeBg.isHidden = true
        folderNoteBadgeBg.toolTip = nil
        folderNoteBadgeIcon.toolTip = nil
        isCardHovered = false
        currentEntryID = entry.id
        currentEntryIsDirectory = entry.isDirectory
        currentIconScaleLevel = iconScaleLevel
        let theme = AppState.shared.resolvedTheme
        let targetID = entry.id

        iconWidthConstraint?.constant = iconExtent
        iconHeightConstraint?.constant = iconExtent
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: iconExtent)
        if FolderAppearanceService.isLocalFolderCandidate(entry) {
            let automaticEnabled = AppState.shared.settings.automaticFolderSymbolsEnabled
            let targetSize = iconExtent
            folderAppearanceTask = Task { @MainActor [weak self] in
                guard let appearance = await FolderAppearanceService.shared.appearance(for: entry, automaticEnabled: automaticEnabled) else {
                    return
                }
                guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                self.iconView.image = ThumbnailService.shared.folderIcon(for: entry, size: targetSize, appearance: appearance)
            }
        } else {
            let thumbTarget = max(96, iconExtent * 2)
            ThumbnailService.shared.thumbnail(for: entry, size: thumbTarget) { [weak self] img in
                guard let self, self.currentEntryID == targetID else { return }
                self.iconView.image = img
            }
        }
        if FolderNoteBadgeCache.isEligible(entry: entry) {
            if let cachedBadge = FolderNoteBadgeCache.shared.cachedBadgeState(for: entry.url) {
                applyFolderNoteBadge(cachedBadge, theme: theme)
            } else {
                folderNoteTask = Task { @MainActor [weak self] in
                    let badge = await FolderNoteBadgeCache.shared.badgeState(for: entry)
                    guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                    self.applyFolderNoteBadge(badge, theme: AppState.shared.resolvedTheme)
                }
            }
        }

        if let syncState = entry.cloudSyncState, syncState != .local, let sym = syncState.symbolName {
            if let img = NSImage(systemSymbolName: sym, accessibilityDescription: syncState.displayLabel) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                let styled = img.withSymbolConfiguration(cfg) ?? img
                styled.isTemplate = true
                cloudBadgeIcon.image = styled
            }
            cloudBadgeBg.backgroundColor = theme.surfaceRaised
            cloudBadgeBg.borderColor = theme.hairline
            cloudBadgeBg.toolTip = syncState.tooltipText
            cloudBadgeIcon.toolTip = syncState.tooltipText
            switch syncState {
            case .cloudOnly:
                cloudBadgeIcon.contentTintColor = theme.inkSecondary
            case .materialized:
                cloudBadgeIcon.contentTintColor = theme.success
            case .downloading, .uploading:
                cloudBadgeIcon.contentTintColor = theme.accent
            case .conflict:
                cloudBadgeIcon.contentTintColor = theme.warning
            case .error:
                cloudBadgeIcon.contentTintColor = theme.danger
            case .local:
                break
            }
            cloudBadgeBg.isHidden = false
        } else {
            cloudBadgeBg.isHidden = true
            cloudBadgeBg.toolTip = nil
            cloudBadgeIcon.toolTip = nil
        }

        updateMoreButtonPlacement()
        refreshHoverButtonTooltips()
        updateHoverButtonsVisibility()

        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.stringValue = entry.displayName(showExtension: showExtension)
        titleLabel.font = scale.chromeTabRegularFont
        titleLabel.textColor = theme.inkPrimary
        subLabel.font = scale.microMonoFont
        subLabel.stringValue = FileIconTileSubtitleFormatter.subtitle(
            for: entry,
            directItemCount: directItemCount,
            byteSize: byteSize,
            iconScaleLevel: iconScaleLevel
        )
        subLabel.textColor = theme.inkTertiary

        if shouldFetchMetricsDirectly,
            entry.isDirectory,
            DirectorySizeCache.isEligibleInMemory(entry: entry),
            directItemCount == nil || (byteSize == nil && iconScaleLevel >= 0)
        {
            let countCache = folderDirectCountCacheForTesting ?? FolderDirectCountCache.shared
            let sizeCache = folderSizeCacheForTesting ?? DirectorySizeCache.shared
            let includeHidden = AppState.shared.settings.showHiddenFiles
            let calculateSizes = AppState.shared.settings.resolvedCalculateAllFolderSizes(for: entry.url.deletingLastPathComponent())
            let targetURL = entry.url
            folderMetricsTask = Task { @MainActor [weak self] in
                var resolvedCount = directItemCount
                var resolvedBytes = byteSize
                if resolvedCount == nil {
                    let countResult = await countCache.directCount(for: targetURL, includeHidden: includeHidden)
                    guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                    resolvedCount = countResult?.directItemCount
                    if resolvedCount != nil {
                        self.updateFolderMetrics(
                            entry: entry,
                            directItemCount: resolvedCount,
                            byteSize: resolvedBytes,
                            iconScaleLevel: iconScaleLevel
                        )
                    }
                }
                if resolvedBytes == nil && iconScaleLevel >= 0 {
                    if let warm = await sizeCache.cachedSize(for: targetURL) {
                        guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                        resolvedBytes = warm.bytes
                        self.updateFolderMetrics(
                            entry: entry,
                            directItemCount: resolvedCount,
                            byteSize: resolvedBytes,
                            iconScaleLevel: iconScaleLevel
                        )
                    } else if calculateSizes {
                        let computed = await sizeCache.size(for: targetURL)
                        guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                        resolvedBytes = computed?.bytes
                        if resolvedBytes != nil {
                            self.updateFolderMetrics(
                                entry: entry,
                                directItemCount: resolvedCount,
                                byteSize: resolvedBytes,
                                iconScaleLevel: iconScaleLevel
                            )
                        }
                    }
                }
            }
        }

        setCutState(isCut, entry: entry)
        updateSelected(selected, entry: entry)
    }

    public func setCutState(_ isCut: Bool, entry: FileEntry) {
        view.alphaValue = isCut ? 0.42 : (entry.isHidden ? 0.54 : 1.0)
    }

    public var renameAnchorFrameInItem: NSRect { titleLabel.frame }

    public func setTitleHiddenForRename(_ hidden: Bool) {
        titleLabel.isHidden = hidden
    }

    private func applySelectionAppearance() {
        let theme = AppState.shared.resolvedTheme
        if springLoadingHighlight == .emphasized {
            cardView.backgroundColor = theme.accent.withAlphaComponent(0.26)
            cardView.borderWidth = 2.0
            cardView.borderColor = theme.accent
        } else if isDropHighlighted || springLoadingHighlight != .none {
            cardView.backgroundColor = theme.accent.withAlphaComponent(0.14)
            cardView.borderWidth = 1.5
            cardView.borderColor = theme.accent
        } else {
            cardView.cornerRadius = DesignTokens.radiusPanel
            cardView.backgroundColor = isSelected ? theme.rowSelected : .clear
            cardView.borderWidth = 0
            cardView.borderColor = .clear
        }
    }

    public func updateSelected(_ selected: Bool, entry: FileEntry) {
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
    }

    public func setDropTarget(
        _ highlighted: Bool,
        selected: Bool,
        entry: FileEntry,
        springLoadingHighlight: NSSpringLoadingHighlight = .none
    ) {
        isDropHighlighted = highlighted
        self.springLoadingHighlight = springLoadingHighlight
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
    }
}
