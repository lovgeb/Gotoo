import AppKit

/// 列表视图（默认主视图，支持 Key/Unfocused 选中层次与等宽数字列对齐）。
@MainActor
public final class FileListView: NSView {

    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onSortChanged: ((SortKey) -> Void)?
    public var onInlineRename: ((FileEntry, String) -> Void)?
    public var onRequestBatchRename: (() -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onCancelOrClearSelection: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onFocused: (() -> Void)?
    public var onRequestQuickFilter: (() -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?

    public var currentDirectory: URL? {
        didSet {
            updateDraggingSourceOperationMasks()
        }
    }
    private func updateDraggingSourceOperationMasks() {
        if FileDragDrop.isRemoteOrArchiveDirectory(currentDirectory) {
            table.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: true)
            table.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: false)
        } else {
            table.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
            table.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)
        }
    }
    public var cutPaths: Set<String> = [] {
        didSet {
            if cutPaths != oldValue {
                refreshRowStates()
            }
        }
    }

    private enum DisplayRow {
        case groupHeader(title: String, count: Int, groupID: String)
        case entry(FileEntry)
    }

    private let scrollView = GotooScrollView(frame: .zero)
    private let table = FileTableView(frame: .zero)
    private let bottomFadeScrim = BottomFadeScrimView(frame: .zero)
    private let headerMenu = NSMenu()
    private let emptyView = EmptyFolderView(frame: .zero)
    private var entries: [FileEntry] = []
    private var displayRows: [DisplayRow] = []
    private var entryRowIndices: [Int] = []
    private var rowToEntryIndex: [Int?] = []
    private var sortKey: SortKey = .name
    private var sortAscending: Bool = true
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: tier)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        table.reloadData()
        syncColumnsAndLayout()
        bottomFadeScrim.refreshVisibility()
    }
    private var groupBy: GroupByKey = .none
    private var folderPlacement: FolderPlacement = .top
    private var lastInputEntries: [FileEntry] = []
    private var lastEmptyMessage: String?
    private var hasLoadedOnce: Bool = false
    private var finderCommentCache: [String: String] = [:]
    internal var cachedFinderCommentCountForTesting: Int { finderCommentCache.count }
    private var dropHighlightRow: Int?
    private var dropHighlightAll: Bool = false
    private let typeAheadMatcher = TypeAheadMatcher()
    public private(set) var isSearchResultsMode: Bool = false

    public func setSearchResultsMode(_ active: Bool) {
        guard isSearchResultsMode != active else { return }
        isSearchResultsMode = active
        syncColumnsAndLayout()
        table.reloadData()
    }

    public var selectedEntries: [FileEntry] {
        table.selectedRowIndexes.compactMap { entryAtRow($0) }
    }

    public var visibleGroupTitles: [String] {
        displayRows.compactMap { row in
            if case .groupHeader(let title, _, _) = row { return title }
            return nil
        }
    }

    private func cachedFinderComment(for entry: FileEntry) -> String {
        guard !entry.isRemote && !entry.isArchiveMember && entry.url.isFileURL else {
            return ""
        }
        if let cached = finderCommentCache[entry.id] {
            return cached
        }
        let comment = FileService.readFinderComment(for: entry.url)
        finderCommentCache[entry.id] = comment
        return comment
    }

    private func entryAtRow(_ row: Int) -> FileEntry? {
        guard case .entry(let entry) = displayRows[safe: row] else { return nil }
        return entry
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

        let cols: [(String, String, CGFloat, CGFloat)] = [
            ("name", "名称", 290, 120),
            ("location", "位置", 190, 110),
            ("size", "大小", 84, 66),
            ("kind", "类型", 156, 108),
            ("date", "修改时间", 142, 108),
            ("created", "创建时间", 142, 108),
            ("dateAdded", "添加时间", 142, 108),
            ("availability", "可用性", 104, 76),
            ("sizeOnDisk", "占用空间", 88, 66),
            ("tags", "标签", 132, 84),
            ("comments", "备注", 180, 100),
        ]
        for (id, title, width, minW) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.headerCell = GotooTableHeaderCell(textCell: title)
            col.title = title
            col.width = width
            col.minWidth = minW
            col.resizingMask = .autoresizingMask
            if id == "size" || id == "sizeOnDisk" {
                col.headerCell.alignment = .right
            }
            table.addTableColumn(col)
        }

        let headerView = GotooTableHeaderView()
        headerMenu.delegate = self
        headerView.menu = headerMenu
        table.headerView = headerView
        table.style = .plain
        table.floatsGroupRows = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(handleDoubleClick)
        table.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
        table.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)
        table.registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)

        table.onKeyAction = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }
        table.onBecameFirstResponder = { [weak self] in
            self?.onFocused?()
            self?.refreshRowStates(focusedOverride: true)
        }
        table.onResignFirstResponder = { [weak self] in
            self?.refreshRowStates(focusedOverride: false)
        }
        table.onDropEnded = { [weak self] in
            self?.dropHighlightRow = nil
            self?.dropHighlightAll = false
            self?.refreshRowStates()
        }
        table.isBlankRowPoint = { [weak self] row, pt in
            guard let self else { return false }
            let col = self.table.column(at: pt)
            if col != 0 {
                return true
            }
            if let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileNameCellView {
                let ptInCell = cell.convert(pt, from: self.table)
                return cell.isPointInBlankArea(ptInCell)
            }
            return false
        }

        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        addSubview(scrollView)

        bottomFadeScrim.isHidden = true
        bottomFadeScrim.attach(to: scrollView) { [weak self] in
            guard let self, self.emptyView.isHidden, self.table.numberOfRows > 0 else { return nil }
            return self.table.rect(ofRow: self.table.numberOfRows - 1).maxY
        }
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
        bottomFadeScrim.frame = NSRect(x: 0, y: bottomSafeInset, width: bounds.width, height: min(16, scrollView.frame.height))
        emptyView.frame = bounds
        syncColumnsAndLayout()
        bottomFadeScrim.refreshVisibility()
    }

    public func syncColumnsFromSettings() {
        syncColumnsAndLayout()
        updateHeaderTitles()
    }

    private func syncColumnsAndLayout() {
        let settings = AppState.shared.settings
        var allowed = Set(settings.visibleListColumns)
        allowed.insert("name")
        if isSearchResultsMode {
            allowed.insert("location")
        }

        let preferredWidths: [String: CGFloat] = [
            "location": 190,
            "size": 84,
            "kind": 156,
            "date": 142,
            "created": 142,
            "dateAdded": 142,
            "availability": 104,
            "sizeOnDisk": 88,
            "tags": 132,
            "comments": 180,
        ]

        let availW = floor(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        guard availW > 40 else { return }
        var visibleIDs = allowed

        if availW > 120 && settings.autoCloseListColumns {
            let activeSortColID = sortKey.listColumnID ?? "name"

            var hideOrder = ["comments", "tags", "sizeOnDisk", "availability", "dateAdded", "created", "kind", "date", "size", "location"].filter {
                $0 != activeSortColID
            }
            if activeSortColID != "name" {
                hideOrder.append(activeSortColID)
            }

            let minNameWidth: CGFloat = availW >= 320 ? 220 : 110
            func optionalWidthSum() -> CGFloat {
                visibleIDs.reduce(0) { acc, id in
                    acc + (preferredWidths[id] ?? 0)
                }
            }

            for candidate in hideOrder {
                if optionalWidthSum() + minNameWidth <= availW {
                    break
                }
                visibleIDs.remove(candidate)
            }
        }

        let visibleOptionals = table.tableColumns.filter {
            let id = $0.identifier.rawValue
            return id != "name" && visibleIDs.contains(id)
        }
        let desiredOptSum = visibleOptionals.reduce(CGFloat(0)) { acc, col in
            acc + (preferredWidths[col.identifier.rawValue] ?? col.width)
        }
        let minNameW = min(max(60, floor(availW * 0.35)), 110)
        let optScale: CGFloat =
            (desiredOptSum > 0 && desiredOptSum + minNameW > availW)
            ? max(0, (availW - minNameW) / desiredOptSum)
            : 1.0

        var usedOptionalW: CGFloat = 0
        for col in table.tableColumns {
            let id = col.identifier.rawValue
            let shouldShow = (id == "name") || visibleIDs.contains(id)
            col.isHidden = !shouldShow
            if shouldShow && id != "name" {
                let pref = preferredWidths[id] ?? col.width
                let w = optScale < 1.0 ? max(32, floor(pref * optScale)) : pref
                col.minWidth = min(32, w)
                col.width = w
                usedOptionalW += w
            }
        }

        if let nameCol = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) {
            nameCol.minWidth = 40
            nameCol.width = max(40, availW - usedOptionalW)
        }

        var visibleCols = table.tableColumns.filter { !$0.isHidden }
        var totalW = visibleCols.reduce(CGFloat(0)) { $0 + $1.width }
        if totalW > availW {
            var excess = totalW - availW
            visibleCols.sort { $0.width > $1.width }
            for col in visibleCols where excess > 0 {
                let floorW: CGFloat = 24
                let reducible = max(0, col.width - floorW)
                let cut = min(reducible, excess)
                if cut > 0 {
                    col.minWidth = min(col.minWidth, col.width - cut)
                    col.width -= cut
                    excess -= cut
                }
            }
            totalW = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
        }

        let targetW = max(availW, 40)
        table.setFrameSize(NSSize(width: min(targetW, max(availW, totalW)), height: max(table.frame.height, scrollView.contentSize.height)))
        table.headerView?.needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        bottomFadeScrim.baseColor = theme.canvasBackground
        scrollView.applyThemeToScrollers()
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        syncColumnsAndLayout()
        table.reloadData()
        updateHeaderTitles()
        emptyView.applyTheme()
        bottomFadeScrim.refreshVisibility()
    }

    public func refreshWindowFocusState() {
        refreshRowStates()
    }

    public func setEntries(
        _ newEntries: [FileEntry],
        sortKey: SortKey,
        ascending: Bool,
        groupBy: GroupByKey = .none,
        folderPlacement: FolderPlacement = AppState.shared.settings.folderPlacement,
        emptyMessage: String? = nil
    ) {
        if hasLoadedOnce,
            FileEntry.listContentEquals(newEntries, lastInputEntries),
            self.sortKey == sortKey,
            self.sortAscending == ascending,
            self.groupBy == groupBy,
            self.folderPlacement == folderPlacement,
            self.lastEmptyMessage == emptyMessage
        {
            return
        }
        hasLoadedOnce = true
        lastInputEntries = newEntries
        lastEmptyMessage = emptyMessage
        finderCommentCache.removeAll()

        let prevSelectedIDs = Set(selectedEntries.map(\.id))
        self.sortKey = sortKey
        self.sortAscending = ascending
        self.groupBy = groupBy
        self.folderPlacement = folderPlacement

        if groupBy == .none {
            self.entries = newEntries
            self.displayRows = newEntries.map { .entry($0) }
            self.entryRowIndices = Array(newEntries.indices)
            self.rowToEntryIndex = newEntries.indices.map(Optional.some)
        } else {
            let groups = FileService.groupEntries(
                newEntries,
                by: groupBy,
                sortKey: sortKey,
                ascending: ascending,
                folderPlacement: folderPlacement
            )
            var flatEntries: [FileEntry] = []
            var rows: [DisplayRow] = []
            var entryRows: [Int] = []
            var rowMap: [Int?] = []
            flatEntries.reserveCapacity(newEntries.count)
            rows.reserveCapacity(newEntries.count + groups.count)
            entryRows.reserveCapacity(newEntries.count)
            rowMap.reserveCapacity(newEntries.count + groups.count)
            for grp in groups {
                rows.append(.groupHeader(title: grp.title, count: grp.entries.count, groupID: grp.id))
                rowMap.append(nil)
                for item in grp.entries {
                    let entryIdx = flatEntries.count
                    let rowIdx = rows.count
                    flatEntries.append(item)
                    rows.append(.entry(item))
                    entryRows.append(rowIdx)
                    rowMap.append(entryIdx)
                }
            }
            self.entries = flatEntries
            self.displayRows = rows
            self.entryRowIndices = entryRows
            self.rowToEntryIndex = rowMap
        }

        syncColumnsAndLayout()
        table.reloadData()
        updateHeaderTitles()
        emptyView.isHidden = !newEntries.isEmpty
        if newEntries.isEmpty {
            if let emptyMessage {
                emptyView.setTitle(emptyMessage, subtitle: "尝试修改筛选关键词或新建文件/文件夹")
            } else {
                emptyView.setTitle("此文件夹为空", subtitle: "按 ⇧⌘N 新建文件夹，或按 / 进行当前目录快速筛选")
            }
        }

        if !prevSelectedIDs.isEmpty {
            var idxSet = IndexSet()
            for (row, item) in displayRows.enumerated() {
                if case .entry(let e) = item, prevSelectedIDs.contains(e.id) {
                    idxSet.insert(row)
                }
            }
            if !idxSet.isEmpty {
                table.selectRowIndexes(idxSet, byExtendingSelection: false)
            }
        }
        refreshRowStates()
        bottomFadeScrim.refreshVisibility()
    }

    public func selectURLs(_ urls: Set<URL>) {
        var idxSet = IndexSet()
        let keys = Set(urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
        for (row, item) in displayRows.enumerated() {
            guard case .entry(let e) = item else { continue }
            let key = e.url.isFileURL ? e.url.standardizedFileURL.path : e.url.absoluteString
            if keys.contains(key) {
                idxSet.insert(row)
            }
        }
        table.selectRowIndexes(idxSet, byExtendingSelection: false)
        if let first = idxSet.first {
            table.scrollRowToVisible(first)
        }
        refreshRowStates()
    }

    public func selectAllEntries() {
        var idxSet = IndexSet()
        for (row, item) in displayRows.enumerated() {
            if case .entry = item {
                idxSet.insert(row)
            }
        }
        table.selectRowIndexes(idxSet, byExtendingSelection: false)
        refreshRowStates()
    }

    public func deselectAllEntries() {
        table.deselectAll(nil)
    }

    public func invertSelection() {
        let current = table.selectedRowIndexes
        var next = IndexSet()
        for (row, item) in displayRows.enumerated() {
            if case .entry = item, !current.contains(row) {
                next.insert(row)
            }
        }
        table.selectRowIndexes(next, byExtendingSelection: false)
        refreshRowStates()
    }

    public func selectSameType() {
        let sel = selectedEntries
        guard !sel.isEmpty else { return }
        let wantDirs = sel.contains(where: \.isDirectory)
        let targetExts = Set(sel.filter { !$0.isDirectory }.map(\.fileExtension))
        var next = IndexSet()
        for (row, item) in displayRows.enumerated() {
            guard case .entry(let e) = item else { continue }
            if e.isDirectory && wantDirs {
                next.insert(row)
            } else if !e.isDirectory && targetExts.contains(e.fileExtension) {
                next.insert(row)
            }
        }
        table.selectRowIndexes(next, byExtendingSelection: false)
        refreshRowStates()
    }

    public func focusTable(selectFirstIfEmpty: Bool = false) {
        window?.makeFirstResponder(table)
        if selectFirstIfEmpty && table.selectedRowIndexes.isEmpty,
            let firstIdx = displayRows.firstIndex(where: {
                if case .entry = $0 { return true }; return false
            })
        {
            table.selectRowIndexes(IndexSet(integer: firstIdx), byExtendingSelection: false)
            table.scrollRowToVisible(firstIdx)
            table.marqueeController.noteSingleRowSelection(firstIdx)
        }
        refreshRowStates(focusedOverride: window?.firstResponder === table)
    }

    internal func forwardKeyDown(_ event: NSEvent) {
        table.keyDown(with: event)
    }

    internal func handleKeyEventForTesting(_ event: NSEvent) -> Bool {
        handleKeyEvent(event)
    }

    public func simulateClickSelection(row: Int, modifiers: NSEvent.ModifierFlags) {
        table.marqueeController.applyClickSelection(in: table, row: row, modifiers: modifiers)
    }

    public func simulateMarqueeSelection(from startPoint: NSPoint, to currentPoint: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        table.marqueeController.applyMarqueeSelection(
            in: table,
            from: startPoint,
            to: currentPoint,
            baseSelection: table.selectedRowIndexes,
            modifiers: modifiers
        )
    }

    @discardableResult
    public func startInlineRename() -> Bool {
        let row = table.selectedRow
        guard row >= 0, let entry = entryAtRow(row) else { return false }
        table.scrollRowToVisible(row)
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileNameCellView {
            cell.beginRename(entry: entry) { [weak self] newName in
                self?.onInlineRename?(entry, newName)
            }
            return true
        }
        return false
    }

    private func updateHeaderTitles() {
        let arrow = sortAscending ? " ↑" : " ↓"
        let map: [String: (SortKey, String)] = [
            "name": (.name, "名称"),
            "size": (.size, "大小"),
            "kind": (.kind, "类型"),
            "date": (.date, "修改时间"),
            "created": (.created, "创建时间"),
            "dateAdded": (.dateAdded, "添加时间"),
            "sizeOnDisk": (.sizeOnDisk, "占用空间"),
            "tags": (.tag, "标签"),
        ]
        let nonSortableMap: [String: String] = [
            "availability": "可用性",
            "comments": "备注",
        ]
        for col in table.tableColumns {
            let id = col.identifier.rawValue
            if let (k, label) = map[id] {
                col.title = (k == sortKey) ? (label + arrow) : label
            } else if let label = nonSortableMap[id] {
                col.title = label
            }
        }
    }

    private func refreshRowStates(focusedOverride: Bool? = nil) {
        let isWindowKey: Bool = {
            guard let w = window else { return true }
            return w.isVisible ? w.isKeyWindow : true
        }()
        let isFocused = isWindowKey && (focusedOverride ?? (window?.firstResponder === table))
        let visibleRange = table.rows(in: scrollView.contentView.bounds)
        let startRow = max(0, visibleRange.location)
        let endRow = min(table.numberOfRows, visibleRange.location + visibleRange.length)
        for row in startRow..<endRow {
            guard case .entry = displayRows[safe: row] else { continue }
            if let rv = table.rowView(atRow: row, makeIfNecessary: false) as? FileListRowView {
                rv.isRowFocused = isFocused
                rv.isDropTarget = (dropHighlightRow == row)
                rv.isHovered = (row == table.hoveredRow)
                rv.needsDisplay = true
            }
            let selected = table.isRowSelected(row)
            let isCut = entryAtRow(row).map { cutPaths.contains($0.url.standardizedFileURL.path) } ?? false
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileNameCellView,
                let entry = entryAtRow(row)
            {
                cell.updateSelected(selected, entry: entry, isCut: isCut)
            }
            let isHidden = entryAtRow(row)?.isHidden ?? false
            for col in 1..<table.numberOfColumns {
                if let meta = table.view(atColumn: col, row: row, makeIfNecessary: false) as? FileMetaCellView {
                    meta.updateSelected(selected, isHiddenFile: isHidden, isCut: isCut)
                } else if let tagsCell = table.view(atColumn: col, row: row, makeIfNecessary: false) as? FileTagsCellView {
                    tagsCell.updateSelected(selected, isHiddenFile: isHidden, isCut: isCut)
                }
            }
        }
        if dropHighlightAll {
            layer?.borderWidth = 2
            layer?.borderColor = AppState.shared.resolvedTheme.accent.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }

    @objc private func handleDoubleClick() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, let entry = entryAtRow(row) else { return }
        onOpen?(entry)
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let charsLower = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch event.keyCode {
        case 123 where mods.isEmpty:  // Left arrow -> 已接入左栏时切回左栏（左栏隐藏时保持当前目录不变）；独立列表视图未接入左栏时退回上一级目录
            if let onNavigateToSidebar {
                return onNavigateToSidebar()
            }
            onGoUp?()
            return true
        case 49 where flags.isEmpty:  // Space
            onQuickLook?()
            return true
        case 36 where flags.isEmpty:  // Return -> 行内重命名 / 多选批量重命名
            let selCount = selectedEntries.count
            if selCount > 1 {
                onRequestBatchRename?()
                return true
            } else if selCount == 1, table.selectedRow >= 0 {
                startInlineRename()
                return true
            }
        case 53 where flags.isEmpty:  // Esc -> 取消剪切或清空选中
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
            if let firstIdx = displayRows.firstIndex(where: {
                if case .entry = $0 { return true }; return false
            }) {
                table.selectRowIndexes(IndexSet(integer: firstIdx), byExtendingSelection: false)
                table.scrollRowToVisible(firstIdx)
                refreshRowStates()
                return true
            }
        case 119 where flags.isEmpty:  // End
            if let lastIdx = displayRows.lastIndex(where: {
                if case .entry = $0 { return true }; return false
            }) {
                table.selectRowIndexes(IndexSet(integer: lastIdx), byExtendingSelection: false)
                table.scrollRowToVisible(lastIdx)
                refreshRowStates()
                return true
            }
        case 125 where flags.contains(.command):  // ⌘↓ 打开所选
            let sel = selectedEntries
            if !sel.isEmpty {
                if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onOpen?(first) }
                return true
            }
        case 126 where flags.contains(.command):  // ⌘↑ 上一级
            onGoUp?()
            return true
        case 51 where flags.contains(.command):  // ⌘⌫ 废纸篓
            if flags.contains(.option) {
                NSApp.sendAction(NSSelectorFromString("deleteDirectly"), to: nil, from: nil)
            } else {
                onDeleteRequested?()
            }
            return true
        case 44 where flags.isEmpty:  // '/' 打开行内快速筛选
            onRequestQuickFilter?()
            return true
        default:
            if flags == .command && charsLower == "o" {
                let sel = selectedEntries
                if !sel.isEmpty {
                    if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onOpen?(first) }
                    return true
                }
            }
        }

        // 无修饰键或仅 Shift 的可打印字符触发 Type-Ahead 快速跳转
        guard let character = TypeAheadMatcher.extractCharacter(from: event) else {
            return false
        }
        let selectedRow = table.selectedRow
        let currentEntryIdx: Int? =
            selectedRow >= 0 && selectedRow < rowToEntryIndex.count
            ? rowToEntryIndex[selectedRow]
            : nil
        if let matchedIdx = typeAheadMatcher.feed(character: character, entries: entries, currentIndex: currentEntryIdx),
            let rowIdx = entryRowIndices[safe: matchedIdx]
        {
            table.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            table.scrollRowToVisible(rowIdx)
            refreshRowStates()
            return true
        }
        return false
    }
}

extension FileListView: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === headerMenu {
            menu.removeAllItems()
            menu.autoenablesItems = false
            let settings = AppState.shared.settings
            let visible = Set(settings.visibleListColumns)
            let toggleable: [(id: String, title: String)] = [
                ("location", "位置"),
                ("size", "大小"),
                ("kind", "类型"),
                ("date", "修改时间"),
                ("created", "创建时间"),
                ("dateAdded", "添加时间"),
                ("availability", "可用性"),
                ("sizeOnDisk", "占用空间"),
                ("tags", "标签"),
                ("comments", "备注"),
            ]
            for col in toggleable {
                let item = NSMenuItem(title: col.title, action: #selector(toggleColumnVisibility(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = col.id
                item.state = visible.contains(col.id) ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let autoItem = NSMenuItem(title: "自动隐藏窄列", action: #selector(toggleAutoHideColumns), keyEquivalent: "")
            autoItem.target = self
            autoItem.state = settings.autoCloseListColumns ? .on : .off
            menu.addItem(autoItem)
            return
        }

        onFocused?()
        let clicked = table.clickedRow
        if clicked >= 0 && entryAtRow(clicked) != nil {
            if !table.selectedRowIndexes.contains(clicked) {
                table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
        } else {
            table.deselectAll(nil)
        }
        let targets = selectedEntries
        menu.removeAllItems()
        if let built = onContextMenuRequested?(targets) {
            menu.autoenablesItems = built.autoenablesItems
            let items = built.items
            built.removeAllItems()
            for item in items {
                menu.addItem(item)
            }
        }
    }

    @objc private func toggleColumnVisibility(_ sender: NSMenuItem) {
        guard let colID = sender.representedObject as? String, colID != "name" else { return }
        AppState.shared.updateSettings { s in
            var cols = s.visibleListColumns
            if !cols.contains("name") {
                cols.insert("name", at: 0)
            }
            if let idx = cols.firstIndex(of: colID) {
                cols.remove(at: idx)
            } else {
                cols.append(colID)
            }
            s.visibleListColumns = cols
        }
        if colID == "comments" {
            finderCommentCache.removeAll()
        }
        syncColumnsAndLayout()
        table.reloadData()
    }

    @objc private func toggleAutoHideColumns() {
        AppState.shared.updateSettings { s in
            s.autoCloseListColumns.toggle()
        }
        syncColumnsAndLayout()
        table.reloadData()
    }
}

extension FileListView: NSTableViewDataSource, NSTableViewDelegate {

    public func numberOfRows(in tableView: NSTableView) -> Int { displayRows.count }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .groupHeader = displayRows[safe: row] { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .groupHeader = displayRows[safe: row] { return false }
        return true
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .groupHeader = displayRows[safe: row] {
            let base: CGFloat = typographyTier == .standard ? 26 : 24
            let s = DesignTokens.activeTextScale
            return s <= 1.0 ? base : ceil(base * s)
        }
        return AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .groupHeader = displayRows[safe: row] {
            return Reuse.row(tableView, FileListGroupRowView.self)
        }
        let rv = Reuse.row(tableView, FileListRowView.self)
        rv.isRowFocused = (window?.firstResponder === tableView)
        rv.isDropTarget = (dropHighlightRow == row)
        rv.isHovered = (row == table.hoveredRow)
        let settings = AppState.shared.settings
        if let entry = entryAtRow(row) {
            let colors = FileColoringService.resolveColors(
                for: entry,
                rules: settings.fileColorRules,
                enabled: settings.fileColoringEnabled
            )
            rv.customBackgroundColor = colors.backgroundColor
            rv.ignoreCustomColorWhenSelected = settings.fileColoringIgnoreSelected
        } else {
            rv.customBackgroundColor = nil
        }
        return rv
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .groupHeader(let title, let count, _) = displayRows[safe: row] {
            let cell = Reuse.cell(tableView, FileGroupHeaderView.self)
            cell.configure(title: title, count: count, typographyTier: typographyTier, horizontalInsets: .list)
            return cell
        }
        guard let entry = entryAtRow(row) else { return nil }
        let colID = tableColumn?.identifier.rawValue ?? "name"
        let selected = tableView.isRowSelected(row)
        let isCut = cutPaths.contains(entry.url.standardizedFileURL.path)

        if colID == "name" {
            let cell = Reuse.cell(tableView, FileNameCellView.self)
            cell.configure(
                entry: entry, selected: selected, showExtension: AppState.shared.settings.showFileExtensions, isCut: isCut, typographyTier: typographyTier)
            return cell
        }

        if colID == "tags" {
            let cell = Reuse.cell(tableView, FileTagsCellView.self)
            cell.configure(entry: entry, selected: selected, isCut: isCut, typographyTier: typographyTier)
            return cell
        }

        let cell = Reuse.cell(tableView, FileMetaCellView.self)
        let text: String
        let alignment: NSTextAlignment
        switch colID {
        case "location":
            text = entry.formattedLocation
            alignment = .left
        case "size":
            text = entry.formattedSize
            alignment = .right
        case "kind":
            text = entry.localizedKind
            alignment = .left
        case "date":
            text = entry.formattedDate
            alignment = .left
        case "created":
            text = entry.formattedCreatedDate
            alignment = .left
        case "dateAdded":
            text = entry.formattedAddedDate
            alignment = .left
        case "availability":
            text = entry.availabilityText
            alignment = .left
        case "sizeOnDisk":
            text = entry.formattedSizeOnDisk
            alignment = .right
        case "comments":
            text = (tableColumn?.isHidden == false) ? cachedFinderComment(for: entry) : ""
            alignment = .left
        default:
            text = ""
            alignment = .left
        }
        cell.configure(text: text, alignment: alignment, isHiddenFile: entry.isHidden, selected: selected, isCut: isCut, typographyTier: typographyTier)
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        refreshRowStates()
        onSelectionChanged?(selectedEntries)
    }

    public func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        let map: [String: SortKey] = [
            "name": .name,
            "size": .size,
            "kind": .kind,
            "date": .date,
            "created": .created,
            "dateAdded": .dateAdded,
            "sizeOnDisk": .sizeOnDisk,
            "tags": .tag,
        ]
        if let key = map[tableColumn.identifier.rawValue] {
            onSortChanged?(key)
        }
    }

    // MARK: - Drag & Drop

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let entry = entryAtRow(row) else { return nil }
        return FileDragDrop.pasteboardWriter(for: entry)
    }

    public func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: info)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: info) : []
        guard !urls.isEmpty || !promises.isEmpty else {
            clearDropHighlights()
            return []
        }

        let targetDir: URL?
        let highlightRow: Int?
        let highlightAll: Bool
        if dropOperation == .on, let target = entryAtRow(row), target.isDirectory && !target.isRemote && !target.isArchiveMember {
            targetDir = target.url
            highlightRow = row
            highlightAll = false
        } else {
            tableView.setDropRow(-1, dropOperation: .on)
            targetDir = currentDirectory
            highlightRow = nil
            highlightAll = true
        }

        guard let dest = targetDir else {
            clearDropHighlights()
            return []
        }

        let op: NSDragOperation
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: info)
            op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        } else {
            op = (dest.isFileURL && !ArchiveLocationURL.isArchiveURL(dest)) ? .copy : []
        }
        if op.isEmpty {
            clearDropHighlights()
            return []
        }

        dropHighlightRow = highlightRow
        dropHighlightAll = highlightAll
        refreshRowStates()
        return op
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        defer { clearDropHighlights() }
        let urls = FileDragDrop.fileURLs(from: info)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: info) : []
        guard !urls.isEmpty || !promises.isEmpty else { return false }

        let targetDir: URL?
        if dropOperation == .on, let entry = entryAtRow(row), entry.isDirectory && !entry.isRemote && !entry.isArchiveMember {
            targetDir = entry.url
        } else {
            targetDir = currentDirectory
        }
        guard let dest = targetDir else { return false }
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: info)
            guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
                return false
            }
            onDropURLs?(urls, dest, isCopy)
            return true
        }
        return FileDragDrop.receiveFilePromises(promises, to: dest)
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        clearDropHighlights()
    }

    private func clearDropHighlights() {
        if dropHighlightRow != nil || dropHighlightAll {
            dropHighlightRow = nil
            dropHighlightAll = false
            refreshRowStates()
        }
    }
}

private final class FileTableView: NSTableView {
    var onKeyAction: ((NSEvent) -> Bool)?
    var onBecameFirstResponder: (() -> Void)?
    var onDropEnded: (() -> Void)?
    var onResignFirstResponder: (() -> Void)?
    var isBlankRowPoint: ((Int, NSPoint) -> Bool)?
    let marqueeController = TableMarqueeSelectionController()
    private(set) var hoveredRow: Int = -1
    private var hoverTrackingArea: NSTrackingArea?
    private weak var observedWindow: NSWindow?
    private weak var observedClipView: NSClipView?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let oldClip = observedClipView {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: oldClip)
            observedClipView = nil
        }
        if let clip = superview as? NSClipView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleHoverInvalidation(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )
            observedClipView = clip
        }
        clearHover()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let oldWin = observedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: oldWin)
            observedWindow = nil
        }
        if let newWindow {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleHoverInvalidation(_:)),
                name: NSWindow.didResignKeyNotification,
                object: newWindow
            )
            observedWindow = newWindow
        }
        clearHover()
    }

    override func reloadData() {
        clearHover()
        super.reloadData()
        if selectedRowIndexes.isEmpty {
            marqueeController.resetAnchor()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(with: event)
        super.mouseEntered(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(with: event)
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        super.mouseExited(with: event)
    }

    @objc private func handleHoverInvalidation(_ notification: Notification) {
        clearHover()
    }

    private func updateHover(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let candidate = row(at: pt)
        if candidate >= 0,
            rowView(atRow: candidate, makeIfNecessary: false) is FileListRowView
        {
            setHoveredRow(candidate)
        } else {
            setHoveredRow(-1)
        }
    }

    func setHoveredRow(_ newRow: Int) {
        guard hoveredRow != newRow else { return }
        let oldRow = hoveredRow
        hoveredRow = newRow
        if oldRow >= 0, oldRow < numberOfRows,
            let oldRV = rowView(atRow: oldRow, makeIfNecessary: false) as? FileListRowView
        {
            oldRV.isHovered = false
        }
        if newRow >= 0, newRow < numberOfRows,
            let newRV = rowView(atRow: newRow, makeIfNecessary: false) as? FileListRowView
        {
            newRV.isHovered = true
        }
    }

    func clearHover() {
        setHoveredRow(-1)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onBecameFirstResponder?() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onResignFirstResponder?() }
        return ok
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
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        onBecameFirstResponder?()
        if marqueeController.handleMouseDown(
            in: self, event: event,
            isBlankRowPoint: { [weak self] row, pt in
                self?.isBlankRowPoint?(row, pt) ?? false
            })
        {
            return
        }
        super.mouseDown(with: event)
        if selectedRowIndexes.count == 1, let single = selectedRowIndexes.first {
            marqueeController.noteSingleRowSelection(single)
        } else if selectedRowIndexes.isEmpty {
            marqueeController.resetAnchor()
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKeyAction?(event) == true { return }
        super.keyDown(with: event)
    }
}

public final class FileListRowView: NSTableRowView {
    public var isRowFocused: Bool = true
    public var isDropTarget: Bool = false
    public var customBackgroundColor: NSColor?
    public var ignoreCustomColorWhenSelected: Bool = true
    public var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
            }
        }
    }

    public override var isSelected: Bool { didSet { needsDisplay = true } }

    public override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isDropTarget = false
        customBackgroundColor = nil
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: DesignTokens.listPillInset, dy: 1)
        let path = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        if let customBG = customBackgroundColor, (!isSelected || !ignoreCustomColorWhenSelected) {
            customBG.withAlphaComponent(theme.isDark ? 0.14 : 0.075).setFill()
            path.fill()
        }
        if isSelected {
            let fill = isRowFocused ? theme.rowSelected : theme.rowSelectedUnfocused
            fill.setFill()
            path.fill()
        } else if isHovered {
            theme.rowHover.setFill()
            path.fill()
        }
        if isDropTarget {
            theme.accent.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}

@MainActor
final class FileNameCellView: NSTableCellView, NSTextFieldDelegate {
    private let iconView = NSImageView()
    private let symlinkBadge = NSImageView()
    let nameField = NSTextField(frame: .zero)
    private let cloudBadgeView = NSImageView()
    private let transferSpinner = NSProgressIndicator(frame: .zero)
    private let transferLabel = NSTextField(labelWithString: "")
    private let tagStack = NSStackView()
    private var renameCommit: ((String) -> Void)?
    private var originalName = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        symlinkBadge.imageScaling = .scaleProportionallyUpOrDown
        symlinkBadge.image = NSImage(systemSymbolName: "arrow.uturn.forward.circle.fill", accessibilityDescription: "替身")
        symlinkBadge.isHidden = true

        cloudBadgeView.imageScaling = .scaleProportionallyUpOrDown
        cloudBadgeView.isHidden = true

        transferSpinner.style = .spinning
        transferSpinner.controlSize = .mini
        transferSpinner.isDisplayedWhenStopped = false
        transferSpinner.isHidden = true

        let transferCell = OpticallyCenteredTextFieldCell(textCell: "")
        transferCell.alignment = .right
        transferLabel.cell = transferCell
        transferLabel.font = DesignTokens.fontMicro(10)
        transferLabel.alignment = .right
        transferLabel.isHidden = true

        let nameCell = OpticallyCenteredTextFieldCell(textCell: "")
        nameCell.lineBreakMode = .byTruncatingMiddle
        nameField.cell = nameCell
        nameField.isBordered = false
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.delegate = self

        tagStack.orientation = .horizontal
        tagStack.alignment = .centerY
        tagStack.spacing = 4

        for v: NSView in [iconView, symlinkBadge, nameField, cloudBadgeView, transferSpinner, transferLabel, tagStack] {
            addSubview(v)
        }
    }

    private var computedTagsWidth: CGFloat = 0
    private var typographyTier: TypographyTier = .standard

    override func layout() {
        super.layout()
        let h = bounds.height
        let iconSz = AppState.shared.settings.density.effectiveIconSize(for: typographyTier)
        let rail = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        let iconY = round(((h - iconSz) / 2) * 2) / 2
        iconView.frame = NSRect(x: rail, y: iconY, width: iconSz, height: iconSz)
        symlinkBadge.frame = NSRect(x: rail + iconSz - 8, y: iconY, width: 9, height: 9)

        var rightX = bounds.width - 12
        let tagsW = computedTagsWidth
        if tagsW > 0 {
            tagStack.frame = NSRect(x: rightX - tagsW, y: (h - 16) / 2, width: tagsW, height: 16)
            rightX -= (tagsW + 6)
        } else {
            tagStack.frame = .zero
        }

        if !cloudBadgeView.isHidden {
            let badgeW: CGFloat = 14
            cloudBadgeView.frame = NSRect(x: rightX - badgeW, y: round(((h - badgeW) / 2) * 2) / 2, width: badgeW, height: badgeW)
            rightX -= (badgeW + 4)
        }

        if !transferLabel.isHidden {
            let lblW = min(40, max(24, ceil(transferLabel.intrinsicContentSize.width) + 2))
            transferLabel.frame = NSRect(x: rightX - lblW, y: 0, width: lblW, height: h)
            rightX -= (lblW + 4)
        }

        if !transferSpinner.isHidden {
            let spSz: CGFloat = 12
            transferSpinner.frame = NSRect(x: rightX - spSz, y: round(((h - spSz) / 2) * 2) / 2, width: spSz, height: spSz)
            rightX -= (spSz + 4)
        }

        let textX = rail + iconSz + 8
        let fieldH = max(16, h - 4)
        nameField.frame = NSRect(x: textX, y: (h - fieldH) / 2, width: max(30, rightX - textX - 4), height: fieldH)
    }

    func configure(entry: FileEntry, selected: Bool, showExtension: Bool, isCut: Bool = false, typographyTier: TypographyTier = .standard) {
        self.typographyTier = typographyTier
        let theme = AppState.shared.resolvedTheme
        let density = AppState.shared.settings.density
        let scale = DesignTokens.typography(for: typographyTier)
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: density.effectiveIconSize(for: typographyTier))
        transferLabel.font = scale.microFont
        symlinkBadge.isHidden = !entry.isSymlink

        if let syncState = entry.cloudSyncState, syncState != .local, let sym = syncState.symbolName {
            if let img = NSImage(systemSymbolName: sym, accessibilityDescription: syncState.displayLabel) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let styled = img.withSymbolConfiguration(cfg) ?? img
                styled.isTemplate = true
                cloudBadgeView.image = styled
            }
            cloudBadgeView.toolTip = syncState.tooltipText
            cloudBadgeView.isHidden = false

            switch syncState {
            case .cloudOnly:
                cloudBadgeView.contentTintColor = theme.inkSecondary
                transferSpinner.stopAnimation(nil)
                transferSpinner.isHidden = true
                transferLabel.isHidden = true
            case .materialized:
                cloudBadgeView.contentTintColor = theme.success
                transferSpinner.stopAnimation(nil)
                transferSpinner.isHidden = true
                transferLabel.isHidden = true
            case .downloading(let progress), .uploading(let progress):
                cloudBadgeView.contentTintColor = theme.accent
                if let progress {
                    let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
                    transferLabel.stringValue = "\(pct)%"
                    transferLabel.textColor = theme.accent
                    transferLabel.isHidden = false
                    transferSpinner.stopAnimation(nil)
                    transferSpinner.isHidden = true
                } else {
                    transferLabel.isHidden = true
                    transferSpinner.isHidden = false
                    transferSpinner.startAnimation(nil)
                }
            case .conflict:
                cloudBadgeView.contentTintColor = theme.warning
                transferSpinner.stopAnimation(nil)
                transferSpinner.isHidden = true
                transferLabel.isHidden = true
            case .error:
                cloudBadgeView.contentTintColor = theme.danger
                transferSpinner.stopAnimation(nil)
                transferSpinner.isHidden = true
                transferLabel.isHidden = true
            case .local:
                break
            }
        } else {
            cloudBadgeView.isHidden = true
            cloudBadgeView.toolTip = nil
            transferSpinner.stopAnimation(nil)
            transferSpinner.isHidden = true
            transferLabel.isHidden = true
        }

        renameCommit = nil
        originalName = entry.name
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.drawsBackground = false
        nameField.layer?.borderWidth = 0
        nameField.layer?.borderColor = nil
        nameField.font = DesignTokens.fontBody(density.effectiveListFontSize(for: typographyTier))
        nameField.stringValue = entry.displayName(showExtension: showExtension)
        nameField.textColor = resolvedNameColor(selected: selected, entry: entry, theme: theme)
        alphaValue = isCut ? 0.42 : (entry.isHidden ? 0.54 : 1.0)

        tagStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var totalTagWidth: CGFloat = 0
        var visibleCount = 0
        for tagName in entry.tagNames.prefix(3) {
            let color = FileService.finderTagColor(for: tagName, in: entry)
            let a11yLabel = FileService.finderTagAccessibilityLabel(for: tagName)
            if FileService.isStandardColorOnlyTag(tagName) && !theme.differentiateWithoutColor {
                let symbolName = FileService.finderTagSymbolName(for: tagName)
                let iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
                if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: a11yLabel) {
                    let cfg = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .medium)
                    let configured = img.withSymbolConfiguration(cfg) ?? img
                    configured.isTemplate = true
                    iconView.image = configured
                }
                iconView.imageScaling = .scaleProportionallyDown
                iconView.contentTintColor = color
                iconView.toolTip = tagName
                iconView.setAccessibilityElement(true)
                iconView.setAccessibilityLabel(a11yLabel)
                iconView.identifier = NSUserInterfaceItemIdentifier("tag-symbol-\(symbolName)")
                iconView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    iconView.widthAnchor.constraint(equalToConstant: 9),
                    iconView.heightAnchor.constraint(equalToConstant: 9),
                ])
                tagStack.addArrangedSubview(iconView)
                totalTagWidth += 9
            } else {
                let badge = GotooStatusBadge(frame: .zero)
                badge.configure(text: tagName, tint: color)
                badge.toolTip = tagName
                badge.setAccessibilityElement(true)
                badge.setAccessibilityLabel(a11yLabel)
                badge.translatesAutoresizingMaskIntoConstraints = false
                let textW = (tagName as NSString).size(withAttributes: [.font: DesignTokens.fontMicro(10)]).width
                let badgeW = min(68, max(28, ceil(textW) + 10))
                NSLayoutConstraint.activate([
                    badge.widthAnchor.constraint(equalToConstant: badgeW),
                    badge.heightAnchor.constraint(equalToConstant: 16),
                ])
                tagStack.addArrangedSubview(badge)
                totalTagWidth += badgeW
            }
            visibleCount += 1
        }
        if visibleCount > 1 {
            totalTagWidth += CGFloat(visibleCount - 1) * tagStack.spacing
        }
        computedTagsWidth = totalTagWidth
        needsLayout = true
    }

    func updateSelected(_ selected: Bool, entry: FileEntry, isCut: Bool = false) {
        nameField.textColor = resolvedNameColor(selected: selected, entry: entry, theme: AppState.shared.resolvedTheme)
        alphaValue = isCut ? 0.42 : (entry.isHidden ? 0.54 : 1.0)
    }

    func isPointInBlankArea(_ pointInCell: NSPoint) -> Bool {
        let fitW = ceil(nameField.sizeThatFits(NSSize(width: 10_000, height: 24)).width)
        let contentMaxX = min(nameField.frame.maxX, nameField.frame.minX + min(nameField.frame.width, fitW) + 8)
        return pointInCell.x < iconView.frame.minX || pointInCell.x > contentMaxX
    }

    private func resolvedNameColor(selected: Bool, entry: FileEntry, theme: ResolvedTheme) -> NSColor {
        let settings = AppState.shared.settings
        if selected && settings.fileColoringIgnoreSelected {
            return theme.inkPrimary
        }
        let colors = FileColoringService.resolveColors(
            for: entry,
            rules: settings.fileColorRules,
            enabled: settings.fileColoringEnabled
        )
        guard let textColor = colors.textColor else {
            return theme.inkPrimary
        }
        let effectiveBG: NSColor
        if selected {
            effectiveBG = theme.rowSelected.composited(over: theme.canvasBackground)
        } else if let bg = colors.backgroundColor {
            effectiveBG = bg.withAlphaComponent(theme.isDark ? 0.14 : 0.075).composited(over: theme.canvasBackground)
        } else {
            effectiveBG = theme.canvasBackground
        }
        return textColor.blendedToEnsureContrast(over: effectiveBG, minimumRatio: 5.0, target: theme.inkPrimary)
    }

    func beginRename(entry: FileEntry, onCommit: @escaping (String) -> Void) {
        renameCommit = onCommit
        originalName = entry.name
        nameField.stringValue = entry.name
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.drawsBackground = true
        let theme = AppState.shared.resolvedTheme
        nameField.backgroundColor = theme.surfaceRaised
        nameField.wantsLayer = true
        nameField.layer?.cornerRadius = DesignTokens.radiusMicro
        nameField.layer?.borderWidth = 1.5
        nameField.layer?.borderColor = theme.accent.cgColor
        window?.makeFirstResponder(nameField)
        if let editor = nameField.currentEditor() {
            let ext = (entry.name as NSString).pathExtension
            if !entry.isDirectory && !ext.isEmpty {
                let stemLen = (entry.name as NSString).deletingPathExtension.utf16.count
                editor.selectedRange = NSRange(location: 0, length: max(0, stemLen))
            } else {
                editor.selectAll(nil)
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finishRename(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishRename(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if nameField.isEditable {
            finishRename(commit: true)
        }
    }

    private func finishRename(commit: Bool) {
        let newName = nameField.stringValue
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.drawsBackground = false
        nameField.layer?.borderWidth = 0
        nameField.layer?.borderColor = nil
        let handler = renameCommit
        renameCommit = nil
        var v: NSView? = superview
        while let cur = v {
            if let tv = cur as? NSTableView {
                window?.makeFirstResponder(tv)
                break
            }
            v = cur.superview
        }
        if commit && newName != originalName && !newName.isEmpty {
            handler?(newName)
        } else {
            nameField.stringValue = originalName
        }
    }
}

@MainActor
private final class FileMetaCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let cell = OpticallyCenteredTextFieldCell(textCell: "")
        cell.lineBreakMode = .byTruncatingTail
        label.cell = cell
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: 0, width: max(10, bounds.width - 20), height: bounds.height)
    }

    func configure(
        text: String, alignment: NSTextAlignment, isHiddenFile: Bool, selected: Bool, isCut: Bool = false, typographyTier: TypographyTier = .standard
    ) {
        label.stringValue = text
        label.alignment = alignment
        label.font = DesignTokens.typography(for: typographyTier).listMetaFont
        updateSelected(selected, isHiddenFile: isHiddenFile, isCut: isCut)
    }

    func updateSelected(_ selected: Bool, isHiddenFile: Bool, isCut: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        label.textColor = selected ? theme.inkPrimary : theme.inkSecondary
        alphaValue = isCut ? 0.42 : (isHiddenFile ? 0.54 : 1.0)
    }
}

@MainActor
private final class FileTagsCellView: NSTableCellView {
    private var dotViews: [NSView] = []
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let cell = OpticallyCenteredTextFieldCell(textCell: "")
        cell.lineBreakMode = .byTruncatingTail
        label.cell = cell
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        let dotSize: CGFloat = 7
        var x: CGFloat = 10
        let dotY = floor((h - dotSize) / 2)
        for dot in dotViews {
            dot.frame = NSRect(x: x, y: dotY, width: dotSize, height: dotSize)
            x += dotSize + 3
        }
        if !dotViews.isEmpty {
            x += 3
        }
        label.frame = NSRect(x: x, y: 0, width: max(10, bounds.width - x - 10), height: h)
    }

    func configure(entry: FileEntry, selected: Bool, isCut: Bool = false, typographyTier: TypographyTier = .standard) {
        dotViews.forEach { $0.removeFromSuperview() }
        dotViews.removeAll()

        for tagName in entry.tagNames.prefix(3) {
            let dot = NSView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.layer?.backgroundColor = FileService.finderTagColor(for: tagName, in: entry).cgColor
            addSubview(dot)
            dotViews.append(dot)
        }

        label.stringValue = entry.tagNames.isEmpty ? "—" : entry.tagNames.joined(separator: ", ")
        label.alignment = .left
        label.font = DesignTokens.typography(for: typographyTier).listMetaFont
        toolTip = entry.tagNames.isEmpty ? nil : entry.tagNames.joined(separator: ", ")
        updateSelected(selected, isHiddenFile: entry.isHidden, isCut: isCut)
        needsLayout = true
    }

    func updateSelected(_ selected: Bool, isHiddenFile: Bool, isCut: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        label.textColor = selected ? theme.inkPrimary : theme.inkSecondary
        alphaValue = isCut ? 0.42 : (isHiddenFile ? 0.54 : 1.0)
    }
}

@MainActor
private final class FileListGroupRowView: NSTableRowView {
    override var isSelected: Bool {
        get { false }
        set {}
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        theme.canvasBackground.setFill()
        bounds.fill()
    }
}
