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
    public var onRequestQuickFilter: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onFocused: (() -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?

    public var currentDirectory: URL?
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
    private var hasLoadedOnce: Bool = false
    private var dropHighlightIndexPath: IndexPath?
    private var dropHighlightAll: Bool = false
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

    @discardableResult
    public func zoomIn() -> Bool {
        setIconScaleLevel(iconScaleLevel + 1)
    }

    @discardableResult
    public func zoomOut() -> Bool {
        setIconScaleLevel(iconScaleLevel - 1)
    }

    public func resetZoom() {
        _ = setIconScaleLevel(0)
    }

    @discardableResult
    public func setIconScaleLevel(_ level: Int) -> Bool {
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
            FileIconGroupHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: NSUserInterfaceItemIdentifier("FileIconGroupHeaderView")
        )
        collection.registerForDraggedTypes([.fileURL])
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
        collection.onDropEnded = { [weak self] in self?.clearDropHighlights() }
        collection.onEmptyDropValidate = { [weak self] info in
            self?.validateEmptyDrop(info) ?? []
        }
        collection.onEmptyDropPerform = { [weak self] info in
            self?.performEmptyDrop(info) ?? false
        }

        let menu = NSMenu()
        menu.delegate = self
        collection.menu = menu

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        clipView.postsBoundsChangedNotifications = true
        scrollView.contentView = clipView
        scrollView.documentView = collection
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        bottomFadeScrim.isHidden = true
        addSubview(bottomFadeScrim)
        emptyView.isHidden = true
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
        updateBottomFadeVisibility()
    }

    @objc private func handleScrollBoundsChanged(_ notification: Notification) {
        updateBottomFadeVisibility()
    }

    private func updateBottomFadeVisibility() {
        guard emptyView.isHidden, !entries.isEmpty, scrollView.frame.height > 20 else {
            bottomFadeScrim.isHidden = true
            return
        }
        let contentMaxY = collection.collectionViewLayout?.collectionViewContentSize.height ?? collection.frame.height
        let visibleMaxY = scrollView.contentView.bounds.maxY
        bottomFadeScrim.isHidden = (contentMaxY - visibleMaxY) <= 1.0
    }

    public func applyTheme() {
        let bg = AppState.shared.resolvedTheme.canvasBackground
        layer?.backgroundColor = bg.cgColor
        bottomFadeScrim.baseColor = bg
        scrollView.applyThemeToScrollers()
        needsLayout = true
        collection.reloadData()
        emptyView.applyTheme()
        updateBottomFadeVisibility()
    }

    public func setEntries(
        _ newEntries: [FileEntry],
        sortKey: SortKey = .name,
        ascending: Bool = true,
        groupBy: GroupByKey = .none,
        folderPlacement: FolderPlacement = AppState.shared.settings.folderPlacement,
        emptyMessage: String? = nil
    ) {
        if hasLoadedOnce,
            FileEntry.listContentEquals(newEntries, lastInputEntries),
            lastSortKey == sortKey,
            lastSortAscending == ascending,
            lastGroupBy == groupBy,
            lastFolderPlacement == folderPlacement,
            lastEmptyMessage == emptyMessage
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
            if let emptyMessage {
                emptyView.setTitle(emptyMessage, subtitle: "尝试修改筛选关键词或新建文件/文件夹")
            } else {
                emptyView.setTitle("此文件夹为空", subtitle: "按 ⇧⌘N 新建文件夹，或按 / 进行当前目录快速筛选")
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

    @discardableResult
    public func startInlineRename() -> Bool {
        activeRenameField?.removeFromSuperview()
        activeRenameField = nil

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
        field.begin(entry: entry, multiLineCentered: true, font: DesignTokens.fontSmall(11.5)) { [weak self, weak field, weak gridItem] newName in
            field?.removeFromSuperview()
            gridItem?.setTitleHiddenForRename(false)
            if self?.activeRenameField === field {
                self?.activeRenameField = nil
            }
            self?.window?.makeFirstResponder(self?.collection)
            if let newName {
                self?.onInlineRename?(entry, newName)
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
        var flatIndexPaths: [IndexPath] = []
        var flatEntries: [FileEntry] = []
        for (sec, grp) in groups.enumerated() {
            for (idx, e) in grp.entries.enumerated() {
                flatIndexPaths.append(IndexPath(item: idx, section: sec))
                flatEntries.append(e)
            }
        }
        let curIdx = collection.selectionIndexPaths.first.flatMap { flatIndexPaths.firstIndex(of: $0) }
        if let matched = typeAheadMatcher.feed(event: event, entries: flatEntries, currentIndex: curIdx),
            let ip = flatIndexPaths[safe: matched]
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
        if let built = onContextMenuRequested?(selectedEntries) {
            menu.autoenablesItems = built.autoenablesItems
            let items = built.items
            built.removeAllItems()
            for item in items {
                menu.addItem(item)
            }
        }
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
            withIdentifier: NSUserInterfaceItemIdentifier("FileIconGroupHeaderView"),
            for: indexPath
        )
        if let header = view as? FileIconGroupHeaderView, let grp = groups[safe: indexPath.section] {
            header.configure(title: grp.title, count: grp.entries.count, typographyTier: typographyTier)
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
        guard let entry = entry(at: indexPath), !entry.isRemote else { return nil }
        return entry.url as NSURL
    }

    public func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        guard !urls.isEmpty else {
            clearDropHighlights()
            return []
        }

        let ip = proposedIndexPath.pointee as IndexPath
        let targetDir: URL?
        let highlightIP: IndexPath?
        let highlightAll: Bool
        if dropOperation.pointee == .on, let entry = entry(at: ip), entry.isDirectory && !entry.isRemote {
            targetDir = entry.url
            highlightIP = ip
            highlightAll = false
        } else {
            targetDir = currentDirectory
            highlightIP = nil
            highlightAll = true
        }

        guard let dest = targetDir else {
            clearDropHighlights()
            return []
        }

        let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        if op.isEmpty {
            clearDropHighlights()
            return []
        }

        dropHighlightIndexPath = highlightIP
        dropHighlightAll = highlightAll
        refreshDropHighlights()
        return op
    }

    public func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        defer { clearDropHighlights() }
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        guard !urls.isEmpty else { return false }

        let target: URL?
        if dropOperation == .on, let entry = entry(at: indexPath), entry.isDirectory && !entry.isRemote {
            target = entry.url
        } else {
            target = currentDirectory
        }
        guard let dest = target else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
        guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
            return false
        }
        onDropURLs?(urls, dest, isCopy)
        return true
    }

    public func collectionView(
        _ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation
    ) {
        clearDropHighlights()
    }

    private func validateEmptyDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: info)
        guard let dest = currentDirectory, !urls.isEmpty else {
            clearDropHighlights()
            return []
        }
        let isCopy = FileDragDrop.isCopyForced(info: info)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        if op.isEmpty {
            clearDropHighlights()
            return []
        }
        dropHighlightIndexPath = nil
        dropHighlightAll = true
        refreshDropHighlights()
        return op
    }

    private func performEmptyDrop(_ info: NSDraggingInfo) -> Bool {
        defer { clearDropHighlights() }
        let urls = FileDragDrop.fileURLs(from: info)
        guard let dest = currentDirectory, !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: info)
        guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
            return false
        }
        onDropURLs?(urls, dest, isCopy)
        return true
    }

    private func refreshDropHighlights() {
        let sel = collection.selectionIndexPaths
        for ip in collection.indexPathsForVisibleItems() {
            if let item = collection.item(at: ip) as? FileIconGridItem, let entry = entry(at: ip) {
                item.setDropTarget(dropHighlightIndexPath == ip, selected: sel.contains(ip), entry: entry)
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
        if dropHighlightIndexPath != nil || dropHighlightAll {
            dropHighlightIndexPath = nil
            dropHighlightAll = false
            refreshDropHighlights()
        }
    }
}

private final class FileIconCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onKeyAction: ((NSEvent) -> Bool)?
    var onFocused: (() -> Void)?
    var onSelectionDidChangeAfterMouse: (() -> Void)?
    var onDropEnded: (() -> Void)?
    var onEmptyDropValidate: ((NSDraggingInfo) -> NSDragOperation)?
    var onEmptyDropPerform: ((NSDraggingInfo) -> Bool)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if numberOfSections == 0 {
            return onEmptyDropValidate?(sender) ?? []
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if numberOfSections == 0 {
            return onEmptyDropValidate?(sender) ?? []
        }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if numberOfSections == 0 {
            return onEmptyDropPerform?(sender) ?? false
        }
        return super.performDragOperation(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if (Self.superclass() as? NSObject.Type)?.instancesRespond(to: #selector(NSDraggingDestination.draggingExited(_:))) == true {
            super.draggingExited(sender)
        }
        onDropEnded?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if (Self.superclass() as? NSObject.Type)?.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) == true {
            super.draggingEnded(sender)
        }
        onDropEnded?()
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if (Self.superclass() as? NSObject.Type)?.instancesRespond(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) == true {
            super.concludeDragOperation(sender)
        }
        onDropEnded?()
    }

    override func mouseDown(with event: NSEvent) {
        onFocused?()
        let before = selectionIndexPaths
        super.mouseDown(with: event)
        if selectionIndexPaths != before {
            onSelectionDidChangeAfterMouse?()
        }
        if event.clickCount == 2 {
            let pt = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: pt) {
                onDoubleClickItem?(ip)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onFocused?()
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt) {
            if !selectionIndexPaths.contains(ip) {
                selectionIndexPaths = [ip]
                delegate?.collectionView?(self, didSelectItemsAt: [ip])
            }
        } else {
            deselectAll(nil)
            delegate?.collectionView?(self, didDeselectItemsAt: selectionIndexPaths)
        }
        return super.menu(for: event)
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
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var currentEntryID: String = ""
    private var isDropHighlighted = false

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

        cloudBadgeBg.cornerRadius = 9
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

        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 2
        subLabel.alignment = .center
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.font = DesignTokens.fontMonoDigits(10)

        for v: NSView in [iconView, cloudBadgeBg, titleLabel, subLabel] {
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

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            subLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
        ])
    }

    public func configure(
        entry: FileEntry,
        selected: Bool,
        showExtension: Bool,
        isCut: Bool = false,
        iconExtent: CGFloat = 52,
        typographyTier: TypographyTier = .standard
    ) {
        currentEntryID = entry.id
        let theme = AppState.shared.resolvedTheme
        let targetID = entry.id

        iconWidthConstraint?.constant = iconExtent
        iconHeightConstraint?.constant = iconExtent
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: iconExtent)
        let thumbTarget = max(96, iconExtent * 2)
        ThumbnailService.shared.thumbnail(for: entry, size: thumbTarget) { [weak self] img in
            guard let self, self.currentEntryID == targetID else { return }
            self.iconView.image = img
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
        subLabel.stringValue = entry.isDirectory ? "文件夹" : entry.formattedSize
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
        if isDropHighlighted {
            cardView.backgroundColor = theme.accent.withAlphaComponent(0.14)
            cardView.borderWidth = 1.5
            cardView.borderColor = theme.accent
        } else {
            cardView.cornerRadius = 8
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

    public func setDropTarget(_ highlighted: Bool, selected: Bool, entry: FileEntry) {
        isDropHighlighted = highlighted
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
    }
}

@MainActor
private final class FileIconGroupHeaderView: NSView, NSCollectionViewElement {
    private let titleLabel = NSTextField(labelWithString: "")
    private let countBadge = BackgroundView(frame: .zero)
    private let countLabel = NSTextField(labelWithString: "")
    private let line = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let titleCell = OpticallyCenteredTextFieldCell(textCell: "")
        titleCell.lineBreakMode = .byTruncatingTail
        titleLabel.cell = titleCell
        titleLabel.font = DesignTokens.fontSection(12)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = true
        titleLabel.maximumNumberOfLines = 1

        countBadge.cornerRadius = 6.5
        let countCell = OpticallyCenteredTextFieldCell(textCell: "")
        countCell.alignment = .center
        countLabel.cell = countCell
        countLabel.font = DesignTokens.fontMonoDigits(10, weight: .medium)
        countLabel.alignment = .center
        countBadge.addSubview(countLabel)

        addSubview(titleLabel)
        addSubview(countBadge)
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.stringValue = ""
        titleLabel.toolTip = nil
        countLabel.stringValue = ""
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let h = bounds.height
        guard h > 0, bounds.width > 0 else { return }
        let left: CGFloat = 14
        let rightMargin: CGFloat = 14

        let rawCountW =
            countLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 200, height: 15)).width
            ?? countLabel.intrinsicContentSize.width
        let cntW = max(22, ceil(rawCountW) + 10)

        let maxTitleW = max(24, bounds.width - left - cntW - rightMargin - 14)
        let measuredTitleSize =
            titleLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24))
            ?? NSSize(width: titleLabel.intrinsicContentSize.width + 6, height: 16)
        let titleW = min(max(20, ceil(measuredTitleSize.width) + 4), maxTitleW)
        titleLabel.frame = NSRect(x: left, y: 0, width: titleW, height: h)

        let badgeX = left + titleW + 6
        let badgeY = round(((h - 15) / 2) * 2) / 2
        countBadge.frame = NSRect(x: badgeX, y: badgeY, width: cntW, height: 15)
        countLabel.frame = NSRect(x: 0, y: 0, width: cntW, height: 15)

        let lineX = badgeX + cntW + 10
        let lineW = max(0, bounds.width - lineX - rightMargin)
        line.isHidden = lineW < 8
        line.frame = NSRect(x: lineX, y: round(((h - 0.5) / 2) * 2) / 2, width: lineW, height: 0.5)
    }

    func configure(title: String, count: Int, typographyTier: TypographyTier = .standard) {
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = DesignTokens.fontSection(typographyTier == .standard ? 12 : 11)
        countLabel.font = scale.microMonoFont
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        titleLabel.textColor = theme.inkPrimary
        countLabel.stringValue = "\(count)"
        countLabel.textColor = theme.inkSecondary
        countBadge.backgroundColor = theme.controlBg
        line.lineColor = theme.hairline
        needsLayout = true
        if bounds.width > 0 {
            layoutContent()
        }
    }
}
