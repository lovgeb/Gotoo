import AppKit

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
    public var onQuickActionsBarRequested: ((NSRect) -> Void)?
    public var onFocused: (() -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var onIconScaleLevelChanged: ((Int) -> Void)?

    public var isSearchResultsMode: Bool = false
    private var activeStripMenuController: FileContextMenu.QuickActionsMenuStripController?

    public var currentDirectory: URL? {
        didSet {
            updateDraggingSourceOperationMasks()
            if currentDirectory != oldValue, let dir = currentDirectory {
                syncIconScaleFromSettings(for: dir)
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
        gridItem.configure(
            entry: entry, selected: selected, showExtension: AppState.shared.settings.showFileExtensions, isCut: isCut, iconExtent: iconExtent,
            typographyTier: typographyTier)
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

@MainActor
public final class FileIconGridItem: NSCollectionViewItem {
    private let cardView = BackgroundView(frame: .zero)
    private let iconView = NSImageView()
    private let cloudBadgeBg = BackgroundView(frame: .zero)
    private let cloudBadgeIcon = NSImageView()
    private let folderNoteBadgeBg = BackgroundView(frame: .zero)
    private let folderNoteBadgeIcon = GotooCenteredSymbolView(
        symbol: "note.text",
        pointSize: 8.5,
        weight: .medium
    )
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var currentEntryID: String = ""
    private var folderAppearanceTask: Task<Void, Never>?
    private var folderNoteTask: Task<Void, Never>?
    private var isDropHighlighted = false
    private var springLoadingHighlight: NSSpringLoadingHighlight = .none

    public var isShowingFolderNoteBadgeForTesting: Bool {
        !folderNoteBadgeBg.isHidden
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

        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 2
        subLabel.alignment = .center
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.font = DesignTokens.fontMonoDigits(10)

        for v: NSView in [iconView, cloudBadgeBg, folderNoteBadgeBg, titleLabel, subLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let iconW = iconView.widthAnchor.constraint(equalToConstant: 52)
        let iconH = iconView.heightAnchor.constraint(equalToConstant: 52)
        iconWidthConstraint = iconW
        iconHeightConstraint = iconH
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

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            subLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
        ])
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeBg.isHidden = true
        folderNoteBadgeBg.toolTip = nil
        currentEntryID = ""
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

    public func configure(
        entry: FileEntry,
        selected: Bool,
        showExtension: Bool,
        isCut: Bool = false,
        iconExtent: CGFloat = 52,
        typographyTier: TypographyTier = .standard
    ) {
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeBg.isHidden = true
        folderNoteBadgeBg.toolTip = nil
        folderNoteBadgeIcon.toolTip = nil
        currentEntryID = entry.id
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

        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.stringValue = entry.displayName(showExtension: showExtension)
        titleLabel.font = scale.chromeTabRegularFont
        titleLabel.textColor = theme.inkPrimary
        subLabel.font = scale.microMonoFont
        subLabel.stringValue =
            entry.isDirectory
            ? GotooL10n.text("common.folder", defaultValue: "Folder")
            : entry.formattedSize
        subLabel.textColor = theme.inkTertiary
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
