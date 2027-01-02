import AppKit

/// 列表视图（默认主视图，支持 Key/Unfocused 选中层次与等宽数字列对齐）。
@MainActor
public final class FileListView: NSView {

    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onSortChanged: ((SortKey) -> Void)?
    public var onInlineRename: ((FileEntry, String) -> Void)?
    public var onInlineRenameFormatBarStart: ((NSView, String, @escaping (NewFileFormatPreset) -> Void) -> Void)?
    public var onInlineRenameFormatCycle: ((Int) -> Bool)?
    public var onInlineRenameTextChanged: ((String) -> Void)?
    public var onInlineRenameEnded: (() -> Void)?
    public var onRequestBatchRename: (() -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onCancelOrClearSelection: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onQuickActionsBarRequested: ((NSRect) -> Void)?
    public var onFocused: (() -> Void)?
    public var onRequestQuickFilter: (() -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?

    public static let maxExpansionDepth: Int = 8
    public static let maxExpandedRows: Int = 5_000
    private static let defaultMaxConcurrentFolderLoads: Int = 6
    public var announcementService: AccessibilityAnnouncementService = .shared
    internal typealias FolderEntriesLoader =
        @Sendable (
            URL,
            Bool,
            SortKey,
            Bool,
            FolderPlacement,
            [String]
        ) async -> Result<[FileEntry], DirectoryLoadError>
    internal var maxExpansionDepthForTesting: Int?
    internal var maxExpandedRowsForTesting: Int?
    internal var maxConcurrentFolderLoadsForTesting: Int?
    internal var folderEntriesLoaderForTesting: FolderEntriesLoader?
    internal private(set) var postedRowAccessibilityNotificationsForTesting: [NSAccessibility.Notification] = []

    private var effectiveMaxExpansionDepth: Int {
        maxExpansionDepthForTesting ?? Self.maxExpansionDepth
    }

    private var effectiveMaxExpandedRows: Int {
        maxExpandedRowsForTesting ?? Self.maxExpandedRows
    }

    private var effectiveMaxConcurrentFolderLoads: Int {
        max(1, maxConcurrentFolderLoadsForTesting ?? Self.defaultMaxConcurrentFolderLoads)
    }

    private var currentDirectoryKey: String? {
        currentDirectory.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString }
    }

    public var currentDirectory: URL? {
        didSet {
            updateDraggingSourceOperationMasks()
            let oldKey = oldValue.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString }
            let newKey = currentDirectory.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString }
            if oldKey != newKey {
                resetExpansionState()
                cancelFolderSizeCalculations()
                cachedFolderSizes.removeAll()
                resetFinderCommentState()
            }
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
        case entry(FileEntry, depth: Int, parentID: String?, isExpanded: Bool, isLoading: Bool)
    }

    private let scrollView = GotooScrollView(frame: .zero)
    private let table = FileTableView(frame: .zero)
    private let bottomFadeScrim = BottomFadeScrimView(frame: .zero)
    private let headerMenu = NSMenu()
    private var activeStripMenuController: FileContextMenu.QuickActionsMenuStripController?
    private let emptyView = EmptyFolderView(frame: .zero)
    private var entries: [FileEntry] = []
    private var displayRows: [DisplayRow] = []
    private var entryRowIndices: [Int] = []
    private var rowToEntryIndex: [Int?] = []
    private var rowIndicesByPath: [String: IndexSet] = [:]
    private var rowIndexByEntryID: [String: Int] = [:]
    private var childRowIndicesByParentID: [String: [Int]] = [:]
    private var sortKey: SortKey = .name
    private var sortAscending: Bool = true
    private var expandedFolderIDs: Set<String> = []
    private var loadingFolderIDs: Set<String> = []
    private var expandedChildrenByParentID: [String: [FileEntry]] = [:]
    nonisolated(unsafe) private var childLoadTasks: [String: Task<Void, Never>] = [:]
    private var childLoadTaskTokens: [String: UUID] = [:]
    nonisolated(unsafe) private var expandedReloadTask: Task<Void, Never>?
    private var expandedReloadToken: UUID = UUID()
    private var cachedFolderSizes: [String: Int64] = [:]
    nonisolated(unsafe) private var folderSizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var folderSizeFlushTask: Task<Void, Never>?
    private var pendingFolderSizePaths: Set<String> = []
    internal var folderSizeCacheForTesting: DirectorySizeCache?
    internal var folderSizeFlushIntervalNanosecondsForTesting: UInt64 = 75_000_000
    internal private(set) var rebuildDisplayRowsCountForTesting: Int = 0
    internal private(set) var sizeColumnReloadCountForTesting: Int = 0
    private lazy var springLoadingBridge = SpringLoadingBridge<Int>(
        refreshOnEnter: false,
        refreshOnEmptyExit: false,
        exitBeforeActivate: true,
        resolveTarget: { [weak self] info in
            self?.springLoadingTargetRow(for: info)
        },
        onRefresh: { [weak self] in
            self?.refreshRowStates()
        },
        onActivate: { [weak self] row in
            guard let self,
                case .entry(let entry, let depth, _, _, _) = self.displayRows[safe: row]
            else {
                return
            }
            self.expandFolder(entry, depth: depth, recursive: false)
        }
    )
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        clearActiveRenameState(notifyTable: false)
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: tier)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        table.reloadData()
        syncColumnsAndLayout()
        bottomFadeScrim.refreshVisibility()
    }
    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    internal var emptyStateViewForTesting: EmptyFolderView { emptyView }
    private var groupBy: GroupByKey = .none
    private var folderPlacement: FolderPlacement = .top
    private var lastInputEntries: [FileEntry] = []
    private var lastEmptyMessage: String?
    private var lastEmptyState: PaneEmptyState?
    private var contentSnippetsByPath: [String: SearchContentSnippet] = [:]
    private var hasLoadedOnce: Bool = false
    private var finderCommentCache: [String: String] = [:]
    nonisolated(unsafe) private var finderCommentTasks: [String: Task<Void, Never>] = [:]
    private var finderCommentGeneration: UInt64 = 0
    internal var cachedFinderCommentCountForTesting: Int { finderCommentCache.count }
    internal private(set) var commentsColumnReloadCountForTesting: Int = 0
    internal var finderCommentReaderForTesting: (@Sendable (URL) -> String)?
    private var dropHighlightRow: Int?
    private var dropHighlightAll: Bool = false
    private let typeAheadMatcher = TypeAheadMatcher()
    private var manualColumnWidths: [String: CGFloat] = [:]
    private var autoFittedColumnWidths: [String: CGFloat] = [:]
    private var isUpdatingColumnsProgrammatically: Bool = false
    private var activeRenameEntryID: String?
    private var activeRenameRowHeight: CGFloat?
    private static let maxAutoFitSampleRows: Int = 200
    public private(set) var isSearchResultsMode: Bool = false
    public private(set) var isFlatViewMode: Bool = false

    private static func columnTitle(for id: String) -> String {
        switch id {
        case "name":
            return GotooL10n.text("list.column.name", defaultValue: "Name")
        case "location":
            return GotooL10n.text("list.column.location", defaultValue: "Location")
        case "size":
            return GotooL10n.text("list.column.size", defaultValue: "Size")
        case "kind":
            return GotooL10n.text("list.column.kind", defaultValue: "Kind")
        case "date":
            return GotooL10n.text("list.column.modified", defaultValue: "Modified")
        case "created":
            return GotooL10n.text("list.column.created", defaultValue: "Created")
        case "dateAdded":
            return GotooL10n.text("list.column.dateAdded", defaultValue: "Added")
        case "availability":
            return GotooL10n.text("list.column.availability", defaultValue: "Availability")
        case "sizeOnDisk":
            return GotooL10n.text("list.column.sizeOnDisk", defaultValue: "On Disk")
        case "tags":
            return GotooL10n.text("list.column.tags", defaultValue: "Tags")
        case "comments":
            return GotooL10n.text("list.column.comments", defaultValue: "Comments")
        default:
            return id
        }
    }

    private static var columnSpecs: [String: (title: String, width: CGFloat, minWidth: CGFloat)] {
        [
            "name": (columnTitle(for: "name"), 290, 120),
            "location": (columnTitle(for: "location"), 190, 110),
            "size": (columnTitle(for: "size"), 84, 66),
            "kind": (columnTitle(for: "kind"), 156, 108),
            "date": (columnTitle(for: "date"), 142, 108),
            "created": (columnTitle(for: "created"), 142, 108),
            "dateAdded": (columnTitle(for: "dateAdded"), 142, 108),
            "availability": (columnTitle(for: "availability"), 104, 76),
            "sizeOnDisk": (columnTitle(for: "sizeOnDisk"), 88, 66),
            "tags": (columnTitle(for: "tags"), 132, 84),
            "comments": (columnTitle(for: "comments"), 180, 100),
        ]
    }

    private static func columnMinWidth(for id: String) -> CGFloat {
        columnSpecs[id]?.minWidth ?? 66
    }

    private var nameColumnIndex: Int {
        table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
    }

    private func storedWidth(for columnID: String) -> CGFloat? {
        manualColumnWidths[columnID] ?? autoFittedColumnWidths[columnID]
    }

    public func setSearchResultsMode(_ active: Bool) {
        guard isSearchResultsMode != active else { return }
        isSearchResultsMode = active
        syncColumnsAndLayout()
        table.reloadData()
    }

    public func setFlatViewMode(_ active: Bool) {
        guard isFlatViewMode != active else { return }
        isFlatViewMode = active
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

    private func resetFinderCommentState() {
        finderCommentGeneration &+= 1
        for task in finderCommentTasks.values {
            task.cancel()
        }
        finderCommentTasks.removeAll()
        finderCommentCache.removeAll()
    }

    private func cachedFinderComment(for entry: FileEntry) -> String {
        guard !entry.isRemote && !entry.isArchiveMember && entry.url.isFileURL else {
            return ""
        }
        let entryID = entry.id
        if let cached = finderCommentCache[entryID] {
            return cached
        }
        if finderCommentTasks[entryID] == nil {
            let url = entry.url
            let generation = finderCommentGeneration
            let reader = finderCommentReaderForTesting
            finderCommentTasks[entryID] = Task { @MainActor [weak self] in
                let comment = await BlockingIOExecutor.run(qos: .utility) {
                    if let reader {
                        return reader(url)
                    }
                    return FileService.readFinderComment(for: url)
                }
                guard let self, !Task.isCancelled, self.finderCommentGeneration == generation else {
                    return
                }
                self.finderCommentTasks.removeValue(forKey: entryID)
                self.finderCommentCache[entryID] = comment
                if !comment.isEmpty {
                    self.reloadCommentsColumn(forPath: entryID)
                }
            }
        }
        return ""
    }

    private func entryAtRow(_ row: Int) -> FileEntry? {
        guard case .entry(let entry, _, _, _, _) = displayRows[safe: row] else { return nil }
        return entry
    }

    public static func isExpandableDirectory(_ entry: FileEntry) -> Bool {
        entry.isDirectory
            && !entry.isPackage
            && !entry.isRemote
            && !entry.isArchiveMember
            && !entry.isSymlink
            && entry.url.isFileURL
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        for task in childLoadTasks.values {
            task.cancel()
        }
        expandedReloadTask?.cancel()
        folderSizeTask?.cancel()
        folderSizeFlushTask?.cancel()
        for task in finderCommentTasks.values {
            task.cancel()
        }
    }

    private func setup() {
        wantsLayer = true

        isUpdatingColumnsProgrammatically = true
        let orderedIDs = UserSettings.normalizeListColumnOrder(AppState.shared.settings.listColumnOrder)
        for id in orderedIDs {
            guard let spec = Self.columnSpecs[id] else { continue }
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.headerCell = GotooTableHeaderCell(textCell: spec.title)
            col.title = spec.title
            col.width = spec.width
            col.minWidth = spec.minWidth
            col.resizingMask = [.autoresizingMask, .userResizingMask]
            if id == "size" || id == "sizeOnDisk" {
                col.headerCell.alignment = .right
            }
            table.addTableColumn(col)
        }
        isUpdatingColumnsProgrammatically = false

        let headerView = GotooTableHeaderView()
        headerMenu.delegate = self
        headerView.menu = headerMenu
        headerView.onDividerDoubleClick = { [weak self] colIndex in
            self?.autoFitColumn(at: colIndex)
        }
        table.headerView = headerView
        table.style = .plain
        table.floatsGroupRows = false
        table.allowsColumnReordering = true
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
            self?.clearDropHighlights()
        }
        table.springLoadingDestination = springLoadingBridge
        table.isBlankRowPoint = { [weak self] row, pt in
            guard let self else { return false }
            let nameCol = self.nameColumnIndex
            guard nameCol >= 0 else { return true }
            let col = self.table.column(at: pt)
            if col != nameCol {
                return true
            }
            if let cell = self.table.view(atColumn: nameCol, row: row, makeIfNecessary: false) as? FileNameCellView {
                let ptInCell = cell.convert(pt, from: self.table)
                return cell.isPointInBlankArea(ptInCell)
            }
            return false
        }
        table.onPressAndHoldRow = { [weak self] row, screenRect in
            guard let self, self.entryAtRow(row) != nil else { return }
            self.onSelectionChanged?(self.selectedEntries)
            self.onQuickActionsBarRequested?(screenRect)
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
        emptyView.onAction = { [weak self] action in
            self?.onEmptyStateAction?(action)
        }
        addSubview(emptyView)

        applyTheme()
    }

    public func selectedItemScreenRect() -> NSRect? {
        guard let row = table.selectedRowIndexes.first(where: { entryAtRow($0) != nil }),
            row >= 0, row < table.numberOfRows,
            let win = window
        else { return nil }
        let rowRect = table.rect(ofRow: row)
        let visibleRect = rowRect.intersection(table.visibleRect)
        let targetRect = visibleRect.isEmpty ? rowRect : visibleRect
        let winRect = table.convert(targetRect, to: nil)
        return win.convertToScreen(winRect)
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

    private var effectiveVisibleListColumns: [String] {
        let settings = AppState.shared.settings
        if isSearchResultsMode {
            var cols = settings.resolvedVisibleListColumns(for: nil)
            if !cols.contains("location") {
                cols.append("location")
            }
            return cols
        }
        var cols = settings.resolvedVisibleListColumns(for: currentDirectory)
        if isFlatViewMode && !cols.contains("location") {
            cols.append("location")
        }
        return cols
    }

    private var effectiveCalculateAllFolderSizes: Bool {
        let settings = AppState.shared.settings
        if isSearchResultsMode {
            return settings.calculateAllFolderSizes
        }
        return settings.resolvedCalculateAllFolderSizes(for: currentDirectory)
    }

    public func syncColumnsFromSettings() {
        syncColumnsAndLayout()
        updateHeaderTitles()
    }

    public func refreshViewPreferencesFromSettings() {
        syncColumnsAndLayout()
        updateHeaderTitles()
        syncFolderSizeCalculationsWithSettings()
        if !effectiveCalculateAllFolderSizes && (sortKey == .size || sortKey == .sizeOnDisk) {
            rebuildDisplayRows(preserveSelection: true)
        } else {
            table.reloadData()
        }
    }

    private func applyPersistedColumnOrderIfNeeded() {
        let desiredOrder = UserSettings.normalizeListColumnOrder(AppState.shared.settings.listColumnOrder)
        let currentOrder = table.tableColumns.map(\.identifier.rawValue)
        guard currentOrder != desiredOrder else { return }
        for (targetIndex, id) in desiredOrder.enumerated() {
            let currentIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
            if currentIndex >= 0 && currentIndex != targetIndex && targetIndex < table.numberOfColumns {
                table.moveColumn(currentIndex, toColumn: targetIndex)
            }
        }
    }

    private func syncColumnsAndLayout() {
        guard !isUpdatingColumnsProgrammatically else { return }
        isUpdatingColumnsProgrammatically = true
        defer { isUpdatingColumnsProgrammatically = false }

        applyPersistedColumnOrderIfNeeded()

        let settings = AppState.shared.settings
        var allowed = Set(effectiveVisibleListColumns)
        allowed.insert("name")
        if isSearchResultsMode || isFlatViewMode {
            allowed.insert("location")
        }

        let availW = floor(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        guard availW > 40 else { return }
        var visibleIDs = allowed

        func desiredWidth(for id: String, fallback: CGFloat) -> CGFloat {
            storedWidth(for: id) ?? Self.columnSpecs[id]?.width ?? fallback
        }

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
                    guard id != "name" else { return acc }
                    return acc + desiredWidth(for: id, fallback: 0)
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
            acc + desiredWidth(for: col.identifier.rawValue, fallback: col.width)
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
                let pref = desiredWidth(for: id, fallback: col.width)
                let w = optScale < 1.0 ? max(32, floor(pref * optScale)) : pref
                col.minWidth = min(32, w)
                col.width = w
                usedOptionalW += w
            }
        }

        if let nameCol = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) {
            let maxNameW = max(40, availW - usedOptionalW)
            if let storedNameW = storedWidth(for: "name") {
                let minNameFloor = min(Self.columnMinWidth(for: "name"), maxNameW)
                nameCol.minWidth = min(40, minNameFloor)
                nameCol.width = min(maxNameW, max(minNameFloor, storedNameW))
            } else {
                nameCol.minWidth = 40
                nameCol.width = maxNameW
            }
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

    private func sampledEntryRows(maxCount: Int = FileListView.maxAutoFitSampleRows) -> [(entry: FileEntry, depth: Int)] {
        guard !displayRows.isEmpty, maxCount > 0 else { return [] }
        var sampled: [(entry: FileEntry, depth: Int)] = []
        sampled.reserveCapacity(min(maxCount, displayRows.count))
        var seenRows: Set<Int> = []

        let visibleRange = table.rows(in: scrollView.contentView.bounds)
        if visibleRange.length > 0 {
            let start = max(0, visibleRange.location)
            let end = min(displayRows.count, visibleRange.location + visibleRange.length)
            if start < end {
                for row in start..<end where sampled.count < maxCount {
                    guard case .entry(let entry, let depth, _, _, _) = displayRows[safe: row] else { continue }
                    if seenRows.insert(row).inserted {
                        sampled.append((entry, depth))
                    }
                }
            }
        }

        if sampled.count < maxCount {
            for row in 0..<displayRows.count where sampled.count < maxCount {
                guard case .entry(let entry, let depth, _, _, _) = displayRows[safe: row] else { continue }
                if seenRows.insert(row).inserted {
                    sampled.append((entry, depth))
                }
            }
        }
        return sampled
    }

    private func measuredContentWidth(for column: NSTableColumn) -> CGFloat {
        let colID = column.identifier.rawValue
        let minW = Self.columnMinWidth(for: colID)
        let headerFont = DesignTokens.fontMicro(11)
        let headerWidth = ceil((column.title as NSString).size(withAttributes: [.font: headerFont]).width) + 28
        let samples = sampledEntryRows()
        guard !samples.isEmpty else {
            return max(minW, headerWidth)
        }

        let settings = AppState.shared.settings
        let density = settings.density
        let nameFont = DesignTokens.fontBody(density.effectiveListFontSize(for: typographyTier))
        let metaFont = DesignTokens.typography(for: typographyTier).listMetaFont
        let iconSz = density.effectiveIconSize(for: typographyTier)
        let showExt = settings.showFileExtensions

        var maxRowWidth: CGFloat = 0
        for sample in samples {
            let rowWidth: CGFloat
            if colID == "name" {
                let text = sample.entry.displayName(showExtension: showExt)
                let textW = ceil((text as NSString).size(withAttributes: [.font: nameFont]).width)
                let depthIndent = CGFloat(sample.depth) * 16
                let leadingChrome = DesignTokens.listPillInset + depthIndent + DesignTokens.minPointerTarget + 2 + iconSz + 8
                var trailingChrome: CGFloat = 20
                if let syncState = sample.entry.cloudSyncState, syncState != .local {
                    trailingChrome += 18
                }
                if !sample.entry.tagNames.isEmpty {
                    trailingChrome += CGFloat(min(3, sample.entry.tagNames.count)) * 13 + 6
                }
                rowWidth = leadingChrome + textW + trailingChrome
            } else if colID == "tags" {
                let text = sample.entry.tagNames.isEmpty ? "—" : sample.entry.tagNames.joined(separator: ", ")
                let textW = ceil((text as NSString).size(withAttributes: [.font: metaFont]).width)
                let dotCount = min(3, sample.entry.tagNames.count)
                let dotWidth: CGFloat = dotCount > 0 ? CGFloat(dotCount) * 10 + 3 : 0
                rowWidth = 20 + dotWidth + textW + 4
            } else {
                let (text, _) = metaCellText(for: sample.entry, columnID: colID, isColumnVisible: !column.isHidden)
                let textW = ceil((text as NSString).size(withAttributes: [.font: metaFont]).width)
                rowWidth = 24 + textW
            }
            if rowWidth > maxRowWidth {
                maxRowWidth = rowWidth
            }
        }
        return max(minW, headerWidth, maxRowWidth)
    }

    public func autoFitColumn(at colIndex: Int) {
        guard colIndex >= 0, colIndex < table.tableColumns.count else { return }
        let column = table.tableColumns[colIndex]
        let colID = column.identifier.rawValue
        let minW = Self.columnMinWidth(for: colID)
        let measured = measuredContentWidth(for: column)
        let availW = floor(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)

        let fitted: CGFloat
        if availW > 40 {
            if colID == "name" {
                let otherOptionalW = table.tableColumns
                    .filter { !$0.isHidden && $0.identifier.rawValue != "name" }
                    .reduce(CGFloat(0)) { $0 + $1.width }
                let maxAllowed = max(40, availW - otherOptionalW)
                fitted = min(maxAllowed, max(min(minW, maxAllowed), measured))
            } else {
                let otherOptionalW = table.tableColumns
                    .filter { !$0.isHidden && $0.identifier.rawValue != "name" && $0.identifier.rawValue != colID }
                    .reduce(CGFloat(0)) { $0 + $1.width }
                let minNameW = min(max(60, floor(availW * 0.35)), 110)
                let maxAllowed = max(32, availW - minNameW - otherOptionalW)
                fitted = min(maxAllowed, max(min(minW, maxAllowed), measured))
            }
        } else {
            fitted = max(minW, measured)
        }

        manualColumnWidths.removeValue(forKey: colID)
        autoFittedColumnWidths[colID] = fitted
        syncColumnsAndLayout()
    }

    private func autoFitNameColumnIfEnabled() {
        guard AppState.shared.settings.autoFitNameColumnOnOpen else { return }
        guard manualColumnWidths["name"] == nil else { return }
        guard !entries.isEmpty else {
            autoFittedColumnWidths.removeValue(forKey: "name")
            return
        }
        guard let nameCol = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return }
        let minW = Self.columnMinWidth(for: "name")
        let measured = measuredContentWidth(for: nameCol)
        autoFittedColumnWidths["name"] = max(minW, measured)
    }

    private func metaCellText(for entry: FileEntry, columnID: String, isColumnVisible: Bool) -> (text: String, alignment: NSTextAlignment) {
        let cachedSize: Int64? =
            effectiveCalculateAllFolderSizes
            ? cachedFolderSizes[entry.url.standardizedFileURL.path]
            : nil
        switch columnID {
        case "location":
            if isFlatViewMode,
                let rel = FileService.relativeLocationString(for: entry.url, relativeTo: currentDirectory)
            {
                return (rel, .left)
            }
            return (entry.formattedLocation, .left)
        case "size":
            return (entry.formattedSize(cachedDirectorySize: cachedSize), .right)
        case "kind":
            return (entry.localizedKind, .left)
        case "date":
            return (entry.formattedDate, .left)
        case "created":
            return (entry.formattedCreatedDate, .left)
        case "dateAdded":
            return (entry.formattedAddedDate, .left)
        case "availability":
            return (entry.availabilityText, .left)
        case "sizeOnDisk":
            return (entry.formattedSizeOnDisk(cachedDirectorySize: cachedSize), .right)
        case "comments":
            return (isColumnVisible ? cachedFinderComment(for: entry) : "", .left)
        default:
            return ("", .left)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        bottomFadeScrim.baseColor = theme.canvasBackground
        scrollView.applyThemeToScrollers()
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        clearActiveRenameState(notifyTable: false)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        syncColumnsAndLayout()
        table.reloadData()
        updateHeaderTitles()
        emptyView.applyTheme()
        bottomFadeScrim.refreshVisibility()
        syncFolderSizeCalculationsWithSettings()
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
        emptyMessage: String? = nil,
        emptyState: PaneEmptyState? = nil,
        contentSnippets: [URL: SearchContentSnippet] = [:]
    ) {
        let normalizedSnippets = Dictionary(
            contentSnippets.map { ($0.key.standardizedFileURL.path, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let contentUnchanged =
            hasLoadedOnce
            && FileEntry.listContentEquals(newEntries, lastInputEntries)
            && self.sortKey == sortKey
            && self.sortAscending == ascending
            && self.groupBy == groupBy
            && self.folderPlacement == folderPlacement
            && self.lastEmptyMessage == emptyMessage
            && self.lastEmptyState == emptyState

        if contentUnchanged {
            if self.contentSnippetsByPath == normalizedSnippets {
                return
            }
            let previousSnippets = self.contentSnippetsByPath
            let clipBounds = scrollView.contentView.bounds
            let visibleRows = table.rows(in: clipBounds)
            let anchorRow = visibleRows.length > 0 ? visibleRows.location : NSNotFound
            let anchorOffsetInRow: CGFloat =
                anchorRow != NSNotFound && anchorRow < table.numberOfRows
                ? clipBounds.origin.y - table.rect(ofRow: anchorRow).origin.y
                : 0

            self.contentSnippetsByPath = normalizedSnippets

            var changedRows = IndexSet()
            for (row, item) in displayRows.enumerated() {
                if case .entry(let entry, _, _, _, _) = item {
                    let path = entry.url.standardizedFileURL.path
                    if previousSnippets[path] != normalizedSnippets[path] {
                        changedRows.insert(row)
                    }
                }
            }
            if !changedRows.isEmpty && table.numberOfRows > 0 {
                let validChangedRows = changedRows.filteredIndexSet { $0 < table.numberOfRows }
                if !validChangedRows.isEmpty {
                    table.noteHeightOfRows(withIndexesChanged: validChangedRows)
                    if let nameColIdx = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) {
                        table.reloadData(forRowIndexes: validChangedRows, columnIndexes: IndexSet(integer: nameColIdx))
                    } else if table.numberOfColumns > 0 {
                        table.reloadData(
                            forRowIndexes: validChangedRows,
                            columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)
                        )
                    }
                    if anchorRow != NSNotFound && anchorRow < table.numberOfRows && clipBounds.origin.y > 0 {
                        let newAnchorY = max(0, table.rect(ofRow: anchorRow).origin.y + anchorOffsetInRow)
                        if abs(newAnchorY - scrollView.contentView.bounds.origin.y) > 0.5 {
                            scrollView.contentView.scroll(to: NSPoint(x: clipBounds.origin.x, y: newAnchorY))
                            scrollView.reflectScrolledClipView(scrollView.contentView)
                        }
                    }
                }
            }
            bottomFadeScrim.refreshVisibility()
            return
        }
        let hadSnippets = !contentSnippetsByPath.isEmpty
        hasLoadedOnce = true
        lastInputEntries = newEntries
        lastEmptyMessage = emptyMessage
        lastEmptyState = emptyState
        contentSnippetsByPath = normalizedSnippets
        resetFinderCommentState()
        pruneUnreachableExpansionState()

        let prevSelectedIDs = Set(selectedEntries.map(\.id))
        self.sortKey = sortKey
        self.sortAscending = ascending
        self.groupBy = groupBy
        self.folderPlacement = folderPlacement

        rebuildDisplayRows(preserveSelection: false, explicitSelectionIDs: prevSelectedIDs)
        if (hadSnippets || !normalizedSnippets.isEmpty) && table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        autoFitNameColumnIfEnabled()
        syncColumnsAndLayout()
        updateHeaderTitles()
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
        bottomFadeScrim.refreshVisibility()
        syncFolderSizeCalculationsWithSettings()
    }

    private func activeCachedDirectorySizes() -> [String: Int64] {
        effectiveCalculateAllFolderSizes ? cachedFolderSizes : [:]
    }

    private func rebuildDisplayRows(preserveSelection: Bool, explicitSelectionIDs: Set<String>? = nil) {
        rebuildDisplayRowsCountForTesting += 1
        folderSizeFlushTask?.cancel()
        folderSizeFlushTask = nil
        pendingFolderSizePaths.removeAll()
        let prevSelectedIDs = explicitSelectionIDs ?? (preserveSelection ? Set(selectedEntries.map(\.id)) : [])
        let sizeMap = activeCachedDirectorySizes()
        let shouldResortsRoots = !sizeMap.isEmpty && (sortKey == .size || sortKey == .sizeOnDisk)
        let rootEntries: [FileEntry] =
            shouldResortsRoots
            ? FileService.sortEntries(
                lastInputEntries,
                by: sortKey,
                ascending: sortAscending,
                folderPlacement: folderPlacement,
                cachedDirectorySizes: sizeMap
            )
            : lastInputEntries

        var flatEntries: [FileEntry] = []
        var rows: [DisplayRow] = []
        var entryRows: [Int] = []
        var rowMap: [Int?] = []
        var pathToRows: [String: IndexSet] = [:]
        var rowByEntryID: [String: Int] = [:]
        var childrenByParent: [String: [Int]] = [:]
        var expandedRowCount = 0
        let depthCap = effectiveMaxExpansionDepth
        let rowCap = effectiveMaxExpandedRows

        func appendEntryTree(_ entry: FileEntry, depth: Int, parentID: String?) {
            let canExpand = Self.isExpandableDirectory(entry) && depth < depthCap
            let isExpanded = canExpand && expandedFolderIDs.contains(entry.id)
            let isLoading = canExpand && loadingFolderIDs.contains(entry.id)

            let entryIdx = flatEntries.count
            let rowIdx = rows.count
            flatEntries.append(entry)
            rows.append(.entry(entry, depth: depth, parentID: parentID, isExpanded: isExpanded, isLoading: isLoading))
            entryRows.append(rowIdx)
            rowMap.append(entryIdx)
            if !entry.isRemote && entry.url.isFileURL {
                pathToRows[entry.id, default: IndexSet()].insert(rowIdx)
            }
            rowByEntryID[entry.id] = rowIdx
            if let parentID {
                childrenByParent[parentID, default: []].append(rowIdx)
            }

            guard isExpanded, expandedRowCount < rowCap,
                let rawChildren = expandedChildrenByParentID[entry.id]
            else {
                return
            }
            let sortedChildren = FileService.sortEntries(
                rawChildren,
                by: sortKey,
                ascending: sortAscending,
                folderPlacement: folderPlacement,
                cachedDirectorySizes: sizeMap
            )
            for child in sortedChildren {
                guard expandedRowCount < rowCap else { break }
                expandedRowCount += 1
                appendEntryTree(child, depth: depth + 1, parentID: entry.id)
            }
        }

        if groupBy == .none {
            flatEntries.reserveCapacity(rootEntries.count)
            rows.reserveCapacity(rootEntries.count)
            entryRows.reserveCapacity(rootEntries.count)
            rowMap.reserveCapacity(rootEntries.count)
            pathToRows.reserveCapacity(rootEntries.count)
            for item in rootEntries {
                appendEntryTree(item, depth: 0, parentID: nil)
            }
        } else {
            let groups = FileService.groupEntries(
                rootEntries,
                by: groupBy,
                sortKey: sortKey,
                ascending: sortAscending,
                folderPlacement: folderPlacement,
                cachedDirectorySizes: sizeMap
            )
            flatEntries.reserveCapacity(rootEntries.count)
            rows.reserveCapacity(rootEntries.count + groups.count)
            entryRows.reserveCapacity(rootEntries.count)
            rowMap.reserveCapacity(rootEntries.count + groups.count)
            pathToRows.reserveCapacity(rootEntries.count)
            for grp in groups {
                rows.append(.groupHeader(title: grp.title, count: grp.entries.count, groupID: grp.id))
                rowMap.append(nil)
                for item in grp.entries {
                    appendEntryTree(item, depth: 0, parentID: nil)
                }
            }
        }

        self.entries = flatEntries
        self.displayRows = rows
        self.entryRowIndices = entryRows
        self.rowToEntryIndex = rowMap
        self.rowIndicesByPath = pathToRows
        self.rowIndexByEntryID = rowByEntryID
        self.childRowIndicesByParentID = childrenByParent

        clearActiveRenameState(notifyTable: false)
        table.reloadData()

        if !prevSelectedIDs.isEmpty {
            var idxSet = IndexSet()
            for (row, item) in displayRows.enumerated() {
                if case .entry(let e, _, _, _, _) = item, prevSelectedIDs.contains(e.id) {
                    idxSet.insert(row)
                }
            }
            if !idxSet.isEmpty {
                table.selectRowIndexes(idxSet, byExtendingSelection: false)
            }
        }
        refreshRowStates()
    }

    private func resetExpansionState() {
        expandedReloadToken = UUID()
        expandedReloadTask?.cancel()
        expandedReloadTask = nil
        announcementService.cancelPending(for: .fileList)
        for task in childLoadTasks.values {
            task.cancel()
        }
        childLoadTasks.removeAll()
        childLoadTaskTokens.removeAll()
        expandedFolderIDs.removeAll()
        loadingFolderIDs.removeAll()
        expandedChildrenByParentID.removeAll()
    }

    private func pruneUnreachableExpansionState() {
        guard !expandedFolderIDs.isEmpty || !expandedChildrenByParentID.isEmpty || !loadingFolderIDs.isEmpty || !childLoadTasks.isEmpty else {
            return
        }
        var reachableIDs: Set<String> = []
        var stack: [(entry: FileEntry, depth: Int)] = []
        for root in lastInputEntries where Self.isExpandableDirectory(root) {
            stack.append((root, 0))
        }
        while let current = stack.popLast() {
            guard current.depth < effectiveMaxExpansionDepth, expandedFolderIDs.contains(current.entry.id) else {
                continue
            }
            guard reachableIDs.insert(current.entry.id).inserted else { continue }
            if let children = expandedChildrenByParentID[current.entry.id] {
                for child in children where Self.isExpandableDirectory(child) {
                    stack.append((child, current.depth + 1))
                }
            }
        }

        expandedFolderIDs = expandedFolderIDs.intersection(reachableIDs)
        loadingFolderIDs = loadingFolderIDs.intersection(reachableIDs)
        for id in Array(expandedChildrenByParentID.keys) where !reachableIDs.contains(id) {
            expandedChildrenByParentID.removeValue(forKey: id)
        }
        for id in Array(childLoadTasks.keys) where !reachableIDs.contains(id) {
            childLoadTasks[id]?.cancel()
            childLoadTasks.removeValue(forKey: id)
            childLoadTaskTokens.removeValue(forKey: id)
        }
    }

    private struct FolderTraversalNode: Sendable {
        let entry: FileEntry
        let depth: Int
    }

    private enum FolderLevelStepAction {
        case continueTraversal(nextChildren: [FolderTraversalNode])
        case stopTraversal
    }

    private func makeFolderDirectoryLoader(
        showHidden: Bool,
        sortKey: SortKey,
        ascending: Bool,
        folderPlacement: FolderPlacement,
        customHiddenPatterns: [String]
    ) -> @Sendable (URL) async -> Result<[FileEntry], DirectoryLoadError> {
        if let customLoader = folderEntriesLoaderForTesting {
            return { url in
                await customLoader(
                    url,
                    showHidden,
                    sortKey,
                    ascending,
                    folderPlacement,
                    customHiddenPatterns
                )
            }
        }
        return { url in
            await FileService.loadEntriesResultAsync(
                at: url,
                showHidden: showHidden,
                sortKey: sortKey,
                ascending: ascending,
                folderPlacement: folderPlacement,
                customHiddenPatterns: customHiddenPatterns
            )
        }
    }

    private func loadFolderLevelsBreadthFirst(
        initialFrontier: [FolderTraversalNode],
        maxConcurrentLoads: Int,
        shouldContinue: () -> Bool,
        filterNodeBeforeLoad: (FolderTraversalNode) -> Bool,
        loadDirectory: @escaping @Sendable (URL) async -> Result<[FileEntry], DirectoryLoadError>,
        handleResult: (FolderTraversalNode, Result<[FileEntry], DirectoryLoadError>) -> FolderLevelStepAction
    ) async -> (completed: Bool, remainingFrontier: [FolderTraversalNode]) {
        var currentLevel = initialFrontier
        let boundedLimit = max(1, maxConcurrentLoads)

        while !currentLevel.isEmpty {
            guard !Task.isCancelled, shouldContinue() else {
                return (false, currentLevel)
            }

            let eligibleNodes = currentLevel.filter(filterNodeBeforeLoad)
            guard !eligibleNodes.isEmpty else {
                currentLevel.removeAll()
                break
            }

            let levelResults: [Result<[FileEntry], DirectoryLoadError>?] = await withTaskGroup(
                of: (Int, Result<[FileEntry], DirectoryLoadError>).self
            ) { group in
                var results = Array<Result<[FileEntry], DirectoryLoadError>?>(
                    repeating: nil,
                    count: eligibleNodes.count
                )
                var nextIndex = 0
                let initialBatch = min(boundedLimit, eligibleNodes.count)

                while nextIndex < initialBatch {
                    let index = nextIndex
                    let url = eligibleNodes[index].entry.url
                    nextIndex += 1
                    group.addTask {
                        let result = await loadDirectory(url)
                        return (index, result)
                    }
                }

                for await (index, result) in group {
                    guard !Task.isCancelled, shouldContinue() else {
                        group.cancelAll()
                        return results
                    }
                    results[index] = result
                    if nextIndex < eligibleNodes.count {
                        let indexToLoad = nextIndex
                        let url = eligibleNodes[indexToLoad].entry.url
                        nextIndex += 1
                        group.addTask {
                            let nextResult = await loadDirectory(url)
                            return (indexToLoad, nextResult)
                        }
                    }
                }

                return results
            }

            guard !Task.isCancelled, shouldContinue() else {
                return (false, currentLevel)
            }

            var nextLevel: [FolderTraversalNode] = []
            for (index, node) in eligibleNodes.enumerated() {
                guard !Task.isCancelled, shouldContinue() else {
                    let remaining = Array(eligibleNodes[index...]) + nextLevel
                    return (false, remaining)
                }
                guard let result = levelResults[index] else {
                    continue
                }
                switch handleResult(node, result) {
                case .continueTraversal(let nextChildren):
                    nextLevel.append(contentsOf: nextChildren)
                case .stopTraversal:
                    let trailingNodes = index + 1 < eligibleNodes.count ? Array(eligibleNodes[(index + 1)...]) : []
                    return (true, trailingNodes + nextLevel)
                }
            }

            currentLevel = nextLevel
        }

        return (true, [])
    }

    public func reloadExpandedFolders() {
        expandedReloadToken = UUID()
        let reloadToken = expandedReloadToken
        expandedReloadTask?.cancel()
        expandedReloadTask = nil

        for task in childLoadTasks.values {
            task.cancel()
        }
        childLoadTasks.removeAll()
        childLoadTaskTokens.removeAll()
        loadingFolderIDs.removeAll()

        guard !expandedFolderIDs.isEmpty else {
            expandedChildrenByParentID.removeAll()
            return
        }

        let expectedDirectoryKey = currentDirectoryKey
        let initialExpandedIDs = expandedFolderIDs
        let settings = AppState.shared.settings
        let showHidden = settings.showHiddenFiles
        let customPatterns = settings.customHiddenPatterns
        let currentSortKey = sortKey
        let currentSortAsc = sortAscending
        let currentPlacement = folderPlacement
        let depthCap = effectiveMaxExpansionDepth
        let rowCap = effectiveMaxExpandedRows
        let maxConcurrentLoads = effectiveMaxConcurrentFolderLoads
        let directoryLoader = makeFolderDirectoryLoader(
            showHidden: showHidden,
            sortKey: currentSortKey,
            ascending: currentSortAsc,
            folderPlacement: currentPlacement,
            customHiddenPatterns: customPatterns
        )

        expandedReloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.expandedReloadToken == reloadToken {
                    self.expandedReloadTask = nil
                }
            }

            var initialFrontier: [FolderTraversalNode] = []
            var visitedPaths: Set<String> = []
            for root in self.lastInputEntries where Self.isExpandableDirectory(root) && self.expandedFolderIDs.contains(root.id) {
                let stdPath = root.url.standardizedFileURL.path
                if visitedPaths.insert(stdPath).inserted {
                    initialFrontier.append(FolderTraversalNode(entry: root, depth: 0))
                }
            }

            var updatedChildrenByParentID: [String: [FileEntry]] = [:]
            var survivingExpandedIDs: Set<String> = []
            var totalExpandedRows = 0

            let completed: Bool
            if totalExpandedRows < rowCap {
                let traversal = await self.loadFolderLevelsBreadthFirst(
                    initialFrontier: initialFrontier,
                    maxConcurrentLoads: maxConcurrentLoads,
                    shouldContinue: {
                        self.expandedReloadToken == reloadToken
                            && self.currentDirectoryKey == expectedDirectoryKey
                    },
                    filterNodeBeforeLoad: { node in
                        node.depth < depthCap && self.expandedFolderIDs.contains(node.entry.id)
                    },
                    loadDirectory: directoryLoader,
                    handleResult: { current, result in
                        guard self.expandedFolderIDs.contains(current.entry.id) else {
                            return .continueTraversal(nextChildren: [])
                        }

                        switch result {
                        case .success(let loaded):
                            survivingExpandedIDs.insert(current.entry.id)
                            updatedChildrenByParentID[current.entry.id] = loaded
                            let remainingBudget = max(0, rowCap - totalExpandedRows)
                            totalExpandedRows += min(loaded.count, remainingBudget)

                            guard totalExpandedRows < rowCap else {
                                return .stopTraversal
                            }

                            var nextChildren: [FolderTraversalNode] = []
                            if current.depth + 1 < depthCap {
                                for child in loaded where Self.isExpandableDirectory(child) && self.expandedFolderIDs.contains(child.id) {
                                    let stdPath = child.url.standardizedFileURL.path
                                    if visitedPaths.insert(stdPath).inserted {
                                        nextChildren.append(FolderTraversalNode(entry: child, depth: current.depth + 1))
                                    }
                                }
                            }
                            return .continueTraversal(nextChildren: nextChildren)
                        case .failure:
                            return .continueTraversal(nextChildren: [])
                        }
                    }
                )
                completed = traversal.completed
            } else {
                completed = true
            }

            guard completed,
                !Task.isCancelled,
                self.expandedReloadToken == reloadToken,
                self.currentDirectoryKey == expectedDirectoryKey
            else {
                return
            }

            for staleID in initialExpandedIDs where !survivingExpandedIDs.contains(staleID) {
                self.expandedFolderIDs.remove(staleID)
                self.expandedChildrenByParentID.removeValue(forKey: staleID)
            }
            for (parentID, children) in updatedChildrenByParentID where self.expandedFolderIDs.contains(parentID) {
                self.expandedChildrenByParentID[parentID] = children
            }
            self.pruneUnreachableExpansionState()
            self.rebuildDisplayRows(preserveSelection: true)
            self.syncFolderSizeCalculationsWithSettings()
        }
    }

    private func announceFileList(_ message: String, priority: NSAccessibilityPriorityLevel) {
        announcementService.announce(
            message,
            priority: priority,
            channel: .fileList,
            element: window ?? table
        )
    }

    private func postRowAccessibilityNotification(_ notification: NSAccessibility.Notification) {
        postedRowAccessibilityNotificationsForTesting.append(notification)
        NSAccessibility.post(element: table, notification: notification)
    }

    private func expandedDescendantCount(for rootID: String) -> Int {
        guard let rootRow = rowIndexByEntryID[rootID],
            case .entry(_, let rootDepth, _, _, _) = displayRows[safe: rootRow]
        else {
            return 0
        }
        var count = 0
        var idx = rootRow + 1
        while idx < displayRows.count {
            guard case .entry(_, let depth, _, _, _) = displayRows[idx], depth > rootDepth else {
                break
            }
            count += 1
            idx += 1
        }
        return count
    }

    private func announceNonRecursiveExpansion(for entry: FileEntry, loadedCount: Int, visibleChildrenCount: Int, rowCap: Int) {
        if loadedCount == 0 {
            let msg = String(
                format: GotooL10n.text("list.announcement.expandedEmpty", defaultValue: "Expanded %@, empty folder"),
                entry.name
            )
            announceFileList(msg, priority: .medium)
        } else if visibleChildrenCount < loadedCount {
            let msg = String(
                format: GotooL10n.text(
                    "list.announcement.expandedRowCap",
                    defaultValue: "Expanded %@, %d items shown (maximum of %d expanded rows reached)"
                ),
                entry.name,
                visibleChildrenCount,
                rowCap
            )
            announceFileList(msg, priority: .medium)
        } else if loadedCount == 1 {
            let msg = String(
                format: GotooL10n.text("list.announcement.expandedOne", defaultValue: "Expanded %@, 1 item"),
                entry.name
            )
            announceFileList(msg, priority: .medium)
        } else {
            let msg = String(
                format: GotooL10n.text("list.announcement.expandedCount", defaultValue: "Expanded %@, %d items"),
                entry.name,
                loadedCount
            )
            announceFileList(msg, priority: .medium)
        }
    }

    private func currentExpandedRowCount() -> Int {
        displayRows.reduce(into: 0) { count, row in
            if case .entry(_, let depth, _, _, _) = row, depth > 0 {
                count += 1
            }
        }
    }

    private func toggleFolderExpansion(for entry: FileEntry, depth: Int, recursive: Bool) {
        guard Self.isExpandableDirectory(entry) else { return }
        if expandedFolderIDs.contains(entry.id) {
            collapseFolder(entry, recursive: recursive)
        } else {
            expandFolder(entry, depth: depth, recursive: recursive)
        }
    }

    private func collapseFolder(_ entry: FileEntry, recursive: Bool) {
        let wasExpandedOrLoading = expandedFolderIDs.contains(entry.id) || loadingFolderIDs.contains(entry.id)
        announcementService.cancelPending(for: .fileList)
        var stack: [String] = [entry.id]
        var visitedIDs: Set<String> = []
        while let id = stack.popLast() {
            guard visitedIDs.insert(id).inserted else { continue }
            if recursive || id == entry.id {
                expandedFolderIDs.remove(id)
            }
            loadingFolderIDs.remove(id)
            childLoadTasks[id]?.cancel()
            childLoadTasks.removeValue(forKey: id)
            childLoadTaskTokens.removeValue(forKey: id)
            if let children = expandedChildrenByParentID.removeValue(forKey: id) {
                for child in children where Self.isExpandableDirectory(child) {
                    stack.append(child.id)
                }
            }
        }
        rebuildDisplayRows(preserveSelection: true)
        guard wasExpandedOrLoading else { return }
        postRowAccessibilityNotification(.rowCollapsed)
        let msg = String(
            format: GotooL10n.text("list.announcement.collapsedFolder", defaultValue: "Collapsed %@"),
            entry.name
        )
        announceFileList(msg, priority: .medium)
    }

    private func expandFolder(_ entry: FileEntry, depth: Int, recursive: Bool) {
        guard Self.isExpandableDirectory(entry) else { return }
        let depthCap = effectiveMaxExpansionDepth
        guard depth < depthCap else {
            let msg = String(
                format: GotooL10n.text(
                    "list.announcement.maxDepthReached",
                    defaultValue: "Cannot expand %@: maximum nesting depth of %d reached"
                ),
                entry.name,
                depthCap
            )
            announceFileList(msg, priority: .medium)
            return
        }
        let rowCap = effectiveMaxExpandedRows
        guard currentExpandedRowCount() < rowCap else {
            let msg = String(
                format: GotooL10n.text(
                    "list.announcement.maxRowsReached",
                    defaultValue: "Cannot expand %@: maximum of %d expanded rows reached"
                ),
                entry.name,
                rowCap
            )
            announceFileList(msg, priority: .medium)
            return
        }

        let targetID = entry.id
        expandedFolderIDs.insert(targetID)

        if !recursive, let cached = expandedChildrenByParentID[targetID] {
            loadingFolderIDs.remove(targetID)
            rebuildDisplayRows(preserveSelection: true)
            postRowAccessibilityNotification(.rowExpanded)
            let visibleChildren = childRowIndicesByParentID[targetID]?.count ?? 0
            announceNonRecursiveExpansion(
                for: entry,
                loadedCount: cached.count,
                visibleChildrenCount: visibleChildren,
                rowCap: rowCap
            )
            syncFolderSizeCalculationsWithSettings()
            return
        }
        let expectedDirectoryKey = currentDirectoryKey
        let settings = AppState.shared.settings
        let showHidden = settings.showHiddenFiles
        let customPatterns = settings.customHiddenPatterns
        let currentSortKey = sortKey
        let currentSortAsc = sortAscending
        let currentPlacement = folderPlacement
        let maxConcurrentLoads = effectiveMaxConcurrentFolderLoads
        let directoryLoader = makeFolderDirectoryLoader(
            showHidden: showHidden,
            sortKey: currentSortKey,
            ascending: currentSortAsc,
            folderPlacement: currentPlacement,
            customHiddenPatterns: customPatterns
        )

        loadingFolderIDs.insert(targetID)
        rebuildDisplayRows(preserveSelection: true)
        let loadingMsg = String(
            format: GotooL10n.text("list.announcement.loadingFolder", defaultValue: "Loading %@…"),
            entry.name
        )
        announceFileList(loadingMsg, priority: .low)

        childLoadTasks[targetID]?.cancel()
        let loadToken = UUID()
        childLoadTaskTokens[targetID] = loadToken
        childLoadTasks[targetID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.childLoadTaskTokens[targetID] == loadToken {
                    self.loadingFolderIDs.remove(targetID)
                    self.childLoadTasks.removeValue(forKey: targetID)
                    self.childLoadTaskTokens.removeValue(forKey: targetID)
                }
            }

            var totalInserted = self.currentExpandedRowCount()
            var visitedPaths: Set<String> = [entry.url.standardizedFileURL.path]
            var hitDepthCap = false
            var hitRowCap = false
            var rootFailed = false

            let traversal = await self.loadFolderLevelsBreadthFirst(
                initialFrontier: [FolderTraversalNode(entry: entry, depth: depth)],
                maxConcurrentLoads: maxConcurrentLoads,
                shouldContinue: {
                    self.childLoadTaskTokens[targetID] == loadToken
                        && self.currentDirectoryKey == expectedDirectoryKey
                        && self.expandedFolderIDs.contains(targetID)
                },
                filterNodeBeforeLoad: { node in
                    guard node.depth < depthCap else {
                        if recursive {
                            hitDepthCap = true
                        }
                        return false
                    }
                    return true
                },
                loadDirectory: directoryLoader,
                handleResult: { current, result in
                    switch result {
                    case .success(let loaded):
                        guard self.expandedFolderIDs.contains(targetID) else {
                            return .stopTraversal
                        }
                        self.expandedChildrenByParentID[current.entry.id] = loaded

                        let remainingBudget = max(0, rowCap - totalInserted)
                        let counted = min(loaded.count, remainingBudget)
                        if loaded.count > remainingBudget {
                            hitRowCap = true
                        }
                        totalInserted += counted

                        let expandableChildren = loaded.filter { child in
                            Self.isExpandableDirectory(child) && (recursive || self.expandedFolderIDs.contains(child.id))
                        }
                        var nextChildren: [FolderTraversalNode] = []
                        if current.depth + 1 >= depthCap {
                            if recursive && !expandableChildren.isEmpty {
                                hitDepthCap = true
                            }
                        } else if totalInserted >= rowCap {
                            if !expandableChildren.isEmpty {
                                hitRowCap = true
                            }
                        } else {
                            for child in expandableChildren {
                                let stdPath = child.url.standardizedFileURL.path
                                if visitedPaths.insert(stdPath).inserted {
                                    if recursive {
                                        self.expandedFolderIDs.insert(child.id)
                                    }
                                    nextChildren.append(FolderTraversalNode(entry: child, depth: current.depth + 1))
                                }
                            }
                        }

                        if totalInserted >= rowCap {
                            return .stopTraversal
                        }
                        return .continueTraversal(nextChildren: nextChildren)
                    case .failure:
                        self.expandedFolderIDs.remove(current.entry.id)
                        self.expandedChildrenByParentID.removeValue(forKey: current.entry.id)
                        if current.entry.id == targetID {
                            rootFailed = true
                            return .stopTraversal
                        }
                        return .continueTraversal(nextChildren: [])
                    }
                }
            )

            if rootFailed {
                guard !Task.isCancelled,
                    self.childLoadTaskTokens[targetID] == loadToken,
                    self.currentDirectoryKey == expectedDirectoryKey
                else {
                    return
                }
                self.loadingFolderIDs.remove(targetID)
                self.rebuildDisplayRows(preserveSelection: true)
                self.syncFolderSizeCalculationsWithSettings()
                return
            }

            if !traversal.remainingFrontier.isEmpty, totalInserted >= rowCap {
                hitRowCap = true
            }

            guard traversal.completed,
                !Task.isCancelled,
                self.childLoadTaskTokens[targetID] == loadToken,
                self.currentDirectoryKey == expectedDirectoryKey,
                self.expandedFolderIDs.contains(targetID)
            else {
                return
            }
            self.loadingFolderIDs.remove(targetID)
            self.rebuildDisplayRows(preserveSelection: true)
            self.postRowAccessibilityNotification(.rowExpanded)
            if !recursive {
                let loadedCount = self.expandedChildrenByParentID[targetID]?.count ?? 0
                let visibleChildren = self.childRowIndicesByParentID[targetID]?.count ?? 0
                self.announceNonRecursiveExpansion(
                    for: entry,
                    loadedCount: loadedCount,
                    visibleChildrenCount: visibleChildren,
                    rowCap: rowCap
                )
            } else {
                let descendantCount = self.expandedDescendantCount(for: targetID)
                if descendantCount == 0 {
                    let msg = String(
                        format: GotooL10n.text("list.announcement.expandedEmpty", defaultValue: "Expanded %@, empty folder"),
                        entry.name
                    )
                    self.announceFileList(msg, priority: .medium)
                } else if hitRowCap {
                    let msg = String(
                        format: GotooL10n.text(
                            "list.announcement.expandedRecursiveRowCap",
                            defaultValue: "Expanded %@ and subfolders, %d items shown (maximum of %d expanded rows reached)"
                        ),
                        entry.name,
                        descendantCount,
                        rowCap
                    )
                    self.announceFileList(msg, priority: .medium)
                } else if hitDepthCap {
                    let msg = String(
                        format: GotooL10n.text(
                            "list.announcement.expandedRecursiveDepthCap",
                            defaultValue: "Expanded %@ and subfolders, %d items (maximum nesting depth of %d reached)"
                        ),
                        entry.name,
                        descendantCount,
                        depthCap
                    )
                    self.announceFileList(msg, priority: .medium)
                } else {
                    let msg = String(
                        format: GotooL10n.text(
                            "list.announcement.expandedRecursive",
                            defaultValue: "Expanded %@ and subfolders, %d items"
                        ),
                        entry.name,
                        descendantCount
                    )
                    self.announceFileList(msg, priority: .medium)
                }
            }
            self.syncFolderSizeCalculationsWithSettings()
        }
    }

    private func cancelFolderSizeCalculations() {
        folderSizeTask?.cancel()
        folderSizeTask = nil
        folderSizeFlushTask?.cancel()
        folderSizeFlushTask = nil
        pendingFolderSizePaths.removeAll()
    }

    private func syncFolderSizeCalculationsWithSettings() {
        guard effectiveCalculateAllFolderSizes else {
            cancelFolderSizeCalculations()
            reloadSizeColumnsForVisibleRows()
            return
        }
        scheduleFolderSizeCalculations()
    }

    private func enqueuePendingFolderSizeUpdate(forPath path: String) {
        let wasEmpty = pendingFolderSizePaths.isEmpty
        pendingFolderSizePaths.insert(path)
        guard wasEmpty, folderSizeFlushTask == nil else { return }
        let flushInterval = folderSizeFlushIntervalNanosecondsForTesting
        folderSizeFlushTask = Task { @MainActor [weak self] in
            if flushInterval > 0 {
                try? await Task.sleep(for: .nanoseconds(flushInterval))
            }
            guard let self, !Task.isCancelled else { return }
            self.flushPendingFolderSizeUpdates()
        }
    }

    private func flushPendingFolderSizeUpdates() {
        folderSizeFlushTask?.cancel()
        folderSizeFlushTask = nil
        guard !pendingFolderSizePaths.isEmpty else { return }
        let paths = pendingFolderSizePaths
        pendingFolderSizePaths.removeAll()
        guard effectiveCalculateAllFolderSizes else { return }
        if sortKey == .size || sortKey == .sizeOnDisk {
            rebuildDisplayRows(preserveSelection: true)
        } else {
            reloadSizeColumns(forPaths: paths)
        }
    }

    private func scheduleFolderSizeCalculations() {
        var pendingEntries: [(path: String, url: URL)] = []
        var seenPaths: Set<String> = []
        for row in displayRows {
            guard case .entry(let entry, _, _, _, _) = row,
                DirectorySizeCache.isEligibleInMemory(entry: entry)
            else {
                continue
            }
            let path = (!entry.isRemote && entry.url.isFileURL) ? entry.id : entry.url.standardizedFileURL.path
            guard cachedFolderSizes[path] == nil, seenPaths.insert(path).inserted else { continue }
            pendingEntries.append((path: path, url: entry.url))
        }
        guard !pendingEntries.isEmpty else { return }

        let sizeCache = folderSizeCacheForTesting ?? DirectorySizeCache.shared
        let expectedDirectoryKey = currentDirectory.map {
            $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString
        }

        folderSizeTask?.cancel()
        folderSizeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let warmHits = await sizeCache.cachedSizes(for: pendingEntries.map(\.url))
            guard !Task.isCancelled, self.effectiveCalculateAllFolderSizes else { return }
            let currentDirectoryKey = self.currentDirectory.map {
                $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString
            }
            guard currentDirectoryKey == expectedDirectoryKey else { return }

            var uncachedEntries: [(path: String, url: URL)] = []
            var hitPaths: [String] = []
            uncachedEntries.reserveCapacity(pendingEntries.count)
            hitPaths.reserveCapacity(warmHits.count)

            for item in pendingEntries {
                if let hit = warmHits[item.path] {
                    self.cachedFolderSizes[item.path] = hit.bytes
                    hitPaths.append(item.path)
                } else {
                    uncachedEntries.append(item)
                }
            }

            if !hitPaths.isEmpty {
                if self.sortKey == .size || self.sortKey == .sizeOnDisk {
                    self.rebuildDisplayRows(preserveSelection: true)
                } else {
                    self.reloadSizeColumns(forPaths: hitPaths)
                }
            }

            guard !uncachedEntries.isEmpty else { return }

            await withTaskGroup(of: (String, DirectorySizeResult?).self) { group in
                var iterator = uncachedEntries.makeIterator()
                let maxInFlight = 2

                for _ in 0..<maxInFlight {
                    guard let nextItem = iterator.next() else { break }
                    group.addTask {
                        let result = await sizeCache.size(for: nextItem.url)
                        return (nextItem.path, result)
                    }
                }

                for await (path, result) in group {
                    let activeDirectoryKey = self.currentDirectory.map {
                        $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString
                    }
                    guard !Task.isCancelled,
                        self.effectiveCalculateAllFolderSizes,
                        activeDirectoryKey == expectedDirectoryKey
                    else {
                        group.cancelAll()
                        break
                    }
                    if let result {
                        self.cachedFolderSizes[path] = result.bytes
                        self.enqueuePendingFolderSizeUpdate(forPath: path)
                    }
                    if let nextItem = iterator.next() {
                        group.addTask {
                            let res = await sizeCache.size(for: nextItem.url)
                            return (nextItem.path, res)
                        }
                    }
                }
            }

            let finalDirectoryKey = self.currentDirectory.map {
                $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString
            }
            guard !Task.isCancelled,
                self.effectiveCalculateAllFolderSizes,
                finalDirectoryKey == expectedDirectoryKey
            else {
                return
            }
            self.flushPendingFolderSizeUpdates()
        }
    }

    private func sizeColumnIndexSet() -> IndexSet {
        var cols = IndexSet()
        for (idx, col) in table.tableColumns.enumerated() {
            let id = col.identifier.rawValue
            if id == "size" || id == "sizeOnDisk" {
                cols.insert(idx)
            }
        }
        return cols
    }

    private func reloadSizeColumns(forPaths paths: some Collection<String>) {
        let cols = sizeColumnIndexSet()
        guard !cols.isEmpty else { return }
        var rows = IndexSet()
        for path in paths {
            if let indexedRows = rowIndicesByPath[path] {
                rows.formUnion(indexedRows)
            }
        }
        if !rows.isEmpty {
            sizeColumnReloadCountForTesting += 1
            table.reloadData(forRowIndexes: rows, columnIndexes: cols)
        }
    }

    private func reloadSizeColumnsForVisibleRows() {
        let cols = sizeColumnIndexSet()
        guard !cols.isEmpty, table.numberOfRows > 0 else { return }
        let rows = IndexSet(integersIn: 0..<table.numberOfRows)
        table.reloadData(forRowIndexes: rows, columnIndexes: cols)
    }

    private func commentsColumnIndexSet() -> IndexSet {
        var cols = IndexSet()
        for (idx, col) in table.tableColumns.enumerated() where col.identifier.rawValue == "comments" && !col.isHidden {
            cols.insert(idx)
        }
        return cols
    }

    private func reloadCommentsColumn(forPath path: String) {
        let cols = commentsColumnIndexSet()
        guard !cols.isEmpty, let rows = rowIndicesByPath[path], !rows.isEmpty else { return }
        commentsColumnReloadCountForTesting += 1
        table.reloadData(forRowIndexes: rows, columnIndexes: cols)
    }

    internal func toggleFolderExpansionForTesting(at row: Int, recursive: Bool = false) {
        guard case .entry(let entry, let depth, _, _, _) = displayRows[safe: row] else { return }
        toggleFolderExpansion(for: entry, depth: depth, recursive: recursive)
    }

    internal func waitForPendingExpansionsForTesting() async {
        while !childLoadTasks.isEmpty || expandedReloadTask != nil {
            let tasks = Array(childLoadTasks.values)
            let reloadTask = expandedReloadTask
            for t in tasks {
                await t.value
            }
            if let reloadTask {
                await reloadTask.value
            }
        }
    }

    internal func waitForPendingFolderSizesForTesting() async {
        if let task = folderSizeTask {
            await task.value
        }
        if let flushTask = folderSizeFlushTask {
            await flushTask.value
        }
    }

    internal func waitForPendingFinderCommentsForTesting() async {
        while !finderCommentTasks.isEmpty {
            let tasks = Array(finderCommentTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    internal func resetFolderSizeMetricsForTesting() {
        rebuildDisplayRowsCountForTesting = 0
        sizeColumnReloadCountForTesting = 0
    }

    internal var displayRowCountForTesting: Int { displayRows.count }

    internal func displayRowMetadataForTesting(at row: Int) -> (entry: FileEntry, depth: Int, parentID: String?, isExpanded: Bool, isLoading: Bool)? {
        guard case .entry(let entry, let depth, let parentID, let isExpanded, let isLoading) = displayRows[safe: row] else {
            return nil
        }
        return (entry, depth, parentID, isExpanded, isLoading)
    }

    internal func formattedSizeTextForTesting(at row: Int) -> String? {
        guard let entry = entryAtRow(row) else { return nil }
        let cached = effectiveCalculateAllFolderSizes ? cachedFolderSizes[entry.url.standardizedFileURL.path] : nil
        return entry.formattedSize(cachedDirectorySize: cached)
    }

    internal func rowViewForTesting(at row: Int, makeIfNecessary: Bool = true) -> FileListRowView? {
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.rowView(atRow: row, makeIfNecessary: makeIfNecessary) as? FileListRowView
    }

    internal func nameCellForTesting(at row: Int, makeIfNecessary: Bool = true) -> FileNameCellView? {
        let nameCol = nameColumnIndex
        guard row >= 0, row < table.numberOfRows, nameCol >= 0 else { return nil }
        return table.view(atColumn: nameCol, row: row, makeIfNecessary: makeIfNecessary) as? FileNameCellView
    }

    internal func isBlankRowPointForTesting(row: Int, point: NSPoint) -> Bool {
        table.isBlankRowPoint?(row, point) ?? false
    }

    internal var tableViewForTesting: NSTableView { table }

    internal func clearPostedRowAccessibilityNotificationsForTesting() {
        postedRowAccessibilityNotificationsForTesting.removeAll()
    }

    public func selectURLs(_ urls: Set<URL>) {
        var idxSet = IndexSet()
        let keys = Set(urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
        for (row, item) in displayRows.enumerated() {
            guard case .entry(let e, _, _, _, _) = item else { continue }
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
            guard case .entry(let e, _, _, _, _) = item else { continue }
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
    public func startInlineRename(showFormatPicker: Bool = false) -> Bool {
        let row = table.selectedRow
        let nameCol = nameColumnIndex
        guard row >= 0, nameCol >= 0, let entry = entryAtRow(row) else { return false }
        clearActiveRenameState(notifyTable: true)
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        if let cell = table.view(atColumn: nameCol, row: row, makeIfNecessary: true) as? FileNameCellView {
            cell.layoutSubtreeIfNeeded()
            let entryID = entry.id
            activeRenameEntryID = entryID
            activeRenameRowHeight = nil
            let columnWidth = table.tableColumns[safe: nameCol]?.width
            cell.beginRename(
                entry: entry,
                initialCellWidth: columnWidth,
                onHeightChange: { [weak self] height in
                    self?.updateActiveRenameHeight(height, forEntryID: entryID)
                },
                onTextChanged: { [weak self] text in
                    self?.onInlineRenameTextChanged?(text)
                },
                onEnd: { [weak self] in
                    self?.clearActiveRenameState(forEntryID: entryID, notifyTable: true)
                    self?.onInlineRenameEnded?()
                }
            ) { [weak self] newName in
                self?.onInlineRename?(entry, newName)
            }
            if showFormatPicker && !entry.isDirectory {
                cell.onFormatCycle = { [weak self] delta in
                    self?.onInlineRenameFormatCycle?(delta) ?? false
                }
                onInlineRenameFormatBarStart?(cell.nameField, entry.name) { [weak cell] preset in
                    cell?.applyFormatPreset(preset)
                }
            }
            return true
        }
        return false
    }

    private func updateActiveRenameHeight(_ height: CGFloat, forEntryID entryID: String) {
        guard activeRenameEntryID == entryID else { return }
        let previous = activeRenameRowHeight
        activeRenameRowHeight = height
        if let previous, abs(previous - height) < 0.5 {
            return
        }
        guard let row = rowIndexByEntryID[entryID], row >= 0, row < table.numberOfRows else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }
        table.scrollRowToVisible(row)
    }

    private func clearActiveRenameState(forEntryID entryID: String? = nil, notifyTable: Bool) {
        if let entryID, activeRenameEntryID != entryID {
            return
        }
        guard let prevEntryID = activeRenameEntryID else {
            activeRenameRowHeight = nil
            return
        }
        activeRenameEntryID = nil
        activeRenameRowHeight = nil
        guard notifyTable,
            let row = rowIndexByEntryID[prevEntryID],
            row >= 0,
            row < table.numberOfRows
        else {
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }
    }

    private func recalculateActiveRenameHeightIfNeeded() {
        guard let entryID = activeRenameEntryID,
            let row = rowIndexByEntryID[entryID],
            row >= 0,
            row < table.numberOfRows
        else {
            return
        }
        let nameCol = nameColumnIndex
        guard nameCol >= 0,
            let cell = table.view(atColumn: nameCol, row: row, makeIfNecessary: false) as? FileNameCellView
        else {
            return
        }
        let columnWidth = table.tableColumns[safe: nameCol]?.width
        cell.recalculateRenameHeight(forCellWidth: columnWidth)
    }

    private func updateHeaderTitles() {
        let arrow = sortAscending ? " ↑" : " ↓"
        let map: [String: (SortKey, String)] = [
            "name": (.name, Self.columnTitle(for: "name")),
            "size": (.size, Self.columnTitle(for: "size")),
            "kind": (.kind, Self.columnTitle(for: "kind")),
            "date": (.date, Self.columnTitle(for: "date")),
            "created": (.created, Self.columnTitle(for: "created")),
            "dateAdded": (.dateAdded, Self.columnTitle(for: "dateAdded")),
            "sizeOnDisk": (.sizeOnDisk, Self.columnTitle(for: "sizeOnDisk")),
            "tags": (.tag, Self.columnTitle(for: "tags")),
        ]
        let nonSortableMap: [String: String] = [
            "availability": Self.columnTitle(for: "availability"),
            "comments": Self.columnTitle(for: "comments"),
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
        let nameCol = nameColumnIndex
        let visibleRange = table.rows(in: scrollView.contentView.bounds)
        let startRow = max(0, visibleRange.location)
        let endRow = min(table.numberOfRows, visibleRange.location + visibleRange.length)
        for row in startRow..<endRow {
            guard case .entry = displayRows[safe: row] else { continue }
            if let rv = table.rowView(atRow: row, makeIfNecessary: false) as? FileListRowView {
                rv.isRowFocused = isFocused
                rv.isDropTarget = (dropHighlightRow == row)
                rv.springLoadingHighlight = (springLoadingBridge.target == row) ? springLoadingBridge.highlight : .none
                rv.isHovered = (row == table.hoveredRow)
                rv.needsDisplay = true
            }
            let selected = table.isRowSelected(row)
            let entry = entryAtRow(row)
            let isCut = entry.map { cutPaths.contains($0.url.standardizedFileURL.path) } ?? false
            if nameCol >= 0,
                let cell = table.view(atColumn: nameCol, row: row, makeIfNecessary: false) as? FileNameCellView,
                let entry
            {
                cell.updateSelected(selected, entry: entry, isCut: isCut)
            }
            let isHidden = entry?.isHidden ?? false
            for col in 0..<table.numberOfColumns where col != nameCol {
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
        case 124 where mods.isEmpty || mods == .option:  // Right arrow -> 展开文件夹或进入首项
            let row = table.selectedRow
            if row >= 0,
                case .entry(let entry, let depth, _, let isExpanded, _) = displayRows[safe: row],
                Self.isExpandableDirectory(entry)
            {
                let recursive = mods == .option
                if !isExpanded || recursive {
                    expandFolder(entry, depth: depth, recursive: recursive)
                    return true
                }
                let nextRow = row + 1
                if case .entry(_, let nextDepth, _, _, _) = displayRows[safe: nextRow], nextDepth > depth {
                    table.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
                    table.scrollRowToVisible(nextRow)
                    refreshRowStates()
                    return true
                }
            }
        case 123 where mods.isEmpty || mods == .option:  // Left arrow -> 折叠文件夹、跳回父目录行或按根层策略切回左栏/上一级
            let row = table.selectedRow
            if row >= 0,
                case .entry(let entry, let depth, let parentID, let isExpanded, _) = displayRows[safe: row]
            {
                if isExpanded {
                    collapseFolder(entry, recursive: mods == .option)
                    return true
                }
                if depth > 0, let parentID,
                    let parentRow = displayRows.firstIndex(where: { item in
                        if case .entry(let candidate, _, _, _, _) = item {
                            return candidate.id == parentID
                        }
                        return false
                    })
                {
                    table.selectRowIndexes(IndexSet(integer: parentRow), byExtendingSelection: false)
                    table.scrollRowToVisible(parentRow)
                    refreshRowStates()
                    return true
                }
            }
            guard mods.isEmpty else { return false }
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
            let visible = Set(effectiveVisibleListColumns)
            let toggleable: [(id: String, title: String)] = [
                ("location", Self.columnTitle(for: "location")),
                ("size", Self.columnTitle(for: "size")),
                ("kind", Self.columnTitle(for: "kind")),
                ("date", Self.columnTitle(for: "date")),
                ("created", Self.columnTitle(for: "created")),
                ("dateAdded", Self.columnTitle(for: "dateAdded")),
                ("availability", Self.columnTitle(for: "availability")),
                ("sizeOnDisk", Self.columnTitle(for: "sizeOnDisk")),
                ("tags", Self.columnTitle(for: "tags")),
                ("comments", Self.columnTitle(for: "comments")),
            ]
            for col in toggleable {
                let item = NSMenuItem(title: col.title, action: #selector(toggleColumnVisibility(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = col.id
                item.state = visible.contains(col.id) ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let autoItem = NSMenuItem(
                title: GotooL10n.text("list.headerMenu.autoHideNarrowColumns", defaultValue: "Auto-Hide Narrow Columns"),
                action: #selector(toggleAutoHideColumns),
                keyEquivalent: ""
            )
            autoItem.target = self
            autoItem.state = settings.autoCloseListColumns ? .on : .off
            menu.addItem(autoItem)

            let calcSizesTitle = GotooL10n.text("list.headerMenu.calculateAllFolderSizes", defaultValue: "Calculate All Sizes")
            let calcSizesItem = NSMenuItem(title: calcSizesTitle, action: #selector(toggleCalculateAllFolderSizes), keyEquivalent: "")
            calcSizesItem.target = self
            calcSizesItem.state = effectiveCalculateAllFolderSizes ? .on : .off
            menu.addItem(calcSizesItem)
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
        activeStripMenuController = nil
        if let built = onContextMenuRequested?(targets) {
            activeStripMenuController = FileContextMenu.transferItems(from: built, to: menu)
        }
    }

    public func menuWillOpen(_ menu: NSMenu) {
        guard menu !== headerMenu else { return }
        activeStripMenuController?.menuWillOpen(menu)
    }

    public func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard menu !== headerMenu else { return }
        activeStripMenuController?.menu(menu, willHighlight: item)
    }

    public func menuDidClose(_ menu: NSMenu) {
        guard menu !== headerMenu else { return }
        activeStripMenuController?.menuDidClose(menu)
        activeStripMenuController = nil
    }

    @objc private func toggleColumnVisibility(_ sender: NSMenuItem) {
        guard let colID = sender.representedObject as? String, colID != "name" else { return }
        if !isSearchResultsMode, let dir = currentDirectory, AppState.shared.settings.rememberFolderSort {
            AppState.shared.updateSettings { s in
                var cols = s.resolvedVisibleListColumns(for: dir)
                if !cols.contains("name") {
                    cols.insert("name", at: 0)
                }
                if let idx = cols.firstIndex(of: colID) {
                    cols.remove(at: idx)
                } else {
                    cols.append(colID)
                }
                s.updateFolderPreference(for: dir) { pref in
                    pref.visibleListColumns = cols
                }
            }
        } else {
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
        }
        if colID == "comments" {
            resetFinderCommentState()
        }
        clearActiveRenameState(notifyTable: false)
        syncColumnsAndLayout()
        table.reloadData()
    }

    @objc private func toggleAutoHideColumns() {
        AppState.shared.updateSettings { s in
            s.autoCloseListColumns.toggle()
        }
        clearActiveRenameState(notifyTable: false)
        syncColumnsAndLayout()
        table.reloadData()
    }

    @objc private func toggleCalculateAllFolderSizes() {
        if !isSearchResultsMode, let dir = currentDirectory, AppState.shared.settings.rememberFolderSort {
            let nextValue = !effectiveCalculateAllFolderSizes
            AppState.shared.updateSettings { s in
                s.updateFolderPreference(for: dir) { pref in
                    pref.calculateAllFolderSizes = nextValue
                }
            }
        } else {
            AppState.shared.updateSettings { s in
                s.calculateAllFolderSizes.toggle()
            }
        }
        syncFolderSizeCalculationsWithSettings()
        if !effectiveCalculateAllFolderSizes {
            if sortKey == .size || sortKey == .sizeOnDisk {
                rebuildDisplayRows(preserveSelection: true)
            }
        }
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
        let baseHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        var rowHeight = baseHeight
        if case .entry(let entry, _, _, _, _) = displayRows[safe: row] {
            if contentSnippetsByPath[entry.url.standardizedFileURL.path] != nil {
                let s = DesignTokens.activeTextScale
                let extra: CGFloat = s <= 1.0 ? 16 : ceil(16 * s)
                rowHeight += extra
            }
            if entry.id == activeRenameEntryID, let renameHeight = activeRenameRowHeight {
                rowHeight = max(rowHeight, renameHeight)
            }
        }
        return rowHeight
    }

    internal func rowHeightForTesting(at row: Int) -> CGFloat {
        tableView(table, heightOfRow: row)
    }

    internal func nameCellViewForTesting(at row: Int) -> FileNameCellView? {
        guard let col = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return nil }
        return tableView(table, viewFor: col, row: row) as? FileNameCellView
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .groupHeader = displayRows[safe: row] {
            return Reuse.row(tableView, FileListGroupRowView.self)
        }
        let rv = Reuse.row(tableView, FileListRowView.self)
        rv.isRowFocused = (window?.firstResponder === tableView)
        rv.isDropTarget = (dropHighlightRow == row)
        rv.springLoadingHighlight = (springLoadingBridge.target == row) ? springLoadingBridge.highlight : .none
        rv.isHovered = (row == table.hoveredRow)
        let settings = AppState.shared.settings
        if case .entry(let entry, let depth, let parentID, let isExpanded, _) = displayRows[safe: row] {
            let colors = FileColoringService.resolveColors(
                for: entry,
                rules: settings.fileColorRules,
                enabled: settings.fileColoringEnabled
            )
            rv.customBackgroundColor = colors.backgroundColor
            rv.ignoreCustomColorWhenSelected = settings.fileColoringIgnoreSelected
            let entryID = entry.id
            rv.configureTreeAccessibility(
                depth: depth,
                isExpanded: isExpanded,
                disclosedRowsProvider: { [weak self] in
                    guard let self, self.expandedFolderIDs.contains(entryID),
                        let childRows = self.childRowIndicesByParentID[entryID]
                    else {
                        return []
                    }
                    return childRows.compactMap { childRow in
                        guard childRow >= 0, childRow < self.table.numberOfRows else { return nil }
                        return self.table.rowView(atRow: childRow, makeIfNecessary: false)
                    }
                },
                disclosedByRowProvider: { [weak self] in
                    guard let self, let parentID,
                        let parentRow = self.rowIndexByEntryID[parentID],
                        parentRow >= 0, parentRow < self.table.numberOfRows
                    else {
                        return nil
                    }
                    return self.table.rowView(atRow: parentRow, makeIfNecessary: false)
                }
            )
        } else {
            rv.customBackgroundColor = nil
            rv.resetTreeAccessibility()
        }
        return rv
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .groupHeader(let title, let count, _) = displayRows[safe: row] {
            let cell = Reuse.cell(tableView, FileGroupHeaderView.self)
            cell.configure(title: title, count: count, typographyTier: typographyTier, horizontalInsets: .list)
            return cell
        }
        guard case .entry(let entry, let depth, _, let isExpanded, let isLoading) = displayRows[safe: row] else { return nil }
        let colID = tableColumn?.identifier.rawValue ?? "name"
        let selected = tableView.isRowSelected(row)
        let isCut = cutPaths.contains(entry.url.standardizedFileURL.path)

        if colID == "name" {
            let cell = Reuse.cell(tableView, FileNameCellView.self)
            let canExpand = Self.isExpandableDirectory(entry) && depth < effectiveMaxExpansionDepth
            let snippet = contentSnippetsByPath[entry.url.standardizedFileURL.path]
            cell.configure(
                entry: entry,
                selected: selected,
                showExtension: AppState.shared.settings.showFileExtensions,
                isCut: isCut,
                typographyTier: typographyTier,
                depth: depth,
                canExpand: canExpand,
                isExpanded: isExpanded,
                isLoading: isLoading,
                snippet: snippet
            )
            cell.onToggleDisclosure = { [weak self] optionPressed in
                self?.toggleFolderExpansion(for: entry, depth: depth, recursive: optionPressed)
            }
            return cell
        }

        if colID == "tags" {
            let cell = Reuse.cell(tableView, FileTagsCellView.self)
            cell.configure(entry: entry, selected: selected, isCut: isCut, typographyTier: typographyTier)
            return cell
        }

        let cell = Reuse.cell(tableView, FileMetaCellView.self)
        let (text, alignment) = metaCellText(for: entry, columnID: colID, isColumnVisible: tableColumn?.isHidden == false)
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

    public func tableViewColumnDidMove(_ notification: Notification) {
        guard !isUpdatingColumnsProgrammatically else { return }
        let newOrder = UserSettings.normalizeListColumnOrder(table.tableColumns.map(\.identifier.rawValue))
        if AppState.shared.settings.listColumnOrder != newOrder {
            AppState.shared.updateSettings { s in
                s.listColumnOrder = newOrder
            }
        }
    }

    public func tableViewColumnDidResize(_ notification: Notification) {
        guard !isUpdatingColumnsProgrammatically else { return }
        guard let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
        let colID = column.identifier.rawValue
        let minW = Self.columnMinWidth(for: colID)
        let availW = floor(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        let requestedW = max(minW, ceil(column.width))
        let clampedW = availW > 40 ? min(availW, requestedW) : requestedW
        manualColumnWidths[colID] = clampedW
        autoFittedColumnWidths.removeValue(forKey: colID)
        syncColumnsAndLayout()
        recalculateActiveRenameHeightIfNeeded()
    }

    // MARK: - Drag & Drop

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let entry = entryAtRow(row) else { return nil }
        return FileDragDrop.pasteboardWriter(for: entry)
    }

    public func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        let hovered = (dropOperation == .on) ? entryAtRow(row) : nil
        let result = FileDragDrop.validateDrop(
            info: info,
            hoveredEntry: hovered,
            fallbackDirectory: currentDirectory,
            allowPromises: true,
            allowWritableArchive: true
        )
        guard !result.operation.isEmpty else {
            clearDropHighlights()
            return []
        }
        if !result.targetsHoveredEntry { tableView.setDropRow(-1, dropOperation: .on) }
        dropHighlightRow = result.targetsHoveredEntry ? row : nil
        dropHighlightAll = !result.targetsHoveredEntry
        refreshRowStates()
        return result.operation
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        defer { clearDropHighlights() }
        let hovered = (dropOperation == .on) ? entryAtRow(row) : nil
        return FileDragDrop.acceptDrop(
            info: info,
            hoveredEntry: hovered,
            fallbackDirectory: currentDirectory,
            allowPromises: true,
            allowWritableArchive: true,
            onDropURLs: onDropURLs
        )
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        clearDropHighlights()
    }

    private func clearDropHighlights() {
        let hadSpring = springLoadingBridge.exit()
        if dropHighlightRow != nil || dropHighlightAll || hadSpring {
            dropHighlightRow = nil
            dropHighlightAll = false
            refreshRowStates()
        }
    }

    private func springLoadingTargetRow(for draggingInfo: any NSDraggingInfo) -> Int? {
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: draggingInfo) : []
        guard !urls.isEmpty || !promises.isEmpty else { return nil }

        let pt = table.convert(draggingInfo.draggingLocation, from: nil)
        let row = table.row(at: pt)
        guard row >= 0,
            case .entry(let entry, let depth, _, let isExpanded, _) = displayRows[safe: row],
            Self.isExpandableDirectory(entry),
            !isExpanded,
            depth < effectiveMaxExpansionDepth
        else {
            return nil
        }
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            guard !FileDragDrop.resolveDropOperation(urls: urls, destination: entry.url, forceCopy: isCopy).isEmpty else {
                return nil
            }
        }
        return row
    }
}

private final class FileTableView: FileBrowserTableView {
    private lazy var hoverController = TableRowHoverController(tableView: self)

    var hoveredRow: Int { hoverController.hoveredRow }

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
}

extension FileListRowView: HoverableRowView {}

public final class FileListRowView: NSTableRowView {
    public var isRowFocused: Bool = true
    public var isDropTarget: Bool = false
    public var springLoadingHighlight: NSSpringLoadingHighlight = .none
    public var customBackgroundColor: NSColor?
    public var ignoreCustomColorWhenSelected: Bool = true
    public var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Opt-in outline row accessibility metadata. Left `nil` by default so shared callers
    /// (`CommandPaletteView`, `FileColumnsView`) retain standard `NSTableRowView` semantics.
    public var accessibilityTreeDepth: Int?
    public var accessibilityTreeExpanded: Bool?
    public var accessibilityDisclosedRowsProvider: (() -> [NSTableRowView])?
    public var accessibilityDisclosedByRowProvider: (() -> NSTableRowView?)?

    public func configureTreeAccessibility(
        depth: Int,
        isExpanded: Bool,
        disclosedRowsProvider: (() -> [NSTableRowView])? = nil,
        disclosedByRowProvider: (() -> NSTableRowView?)? = nil
    ) {
        accessibilityTreeDepth = max(0, depth)
        accessibilityTreeExpanded = isExpanded
        accessibilityDisclosedRowsProvider = disclosedRowsProvider
        accessibilityDisclosedByRowProvider = disclosedByRowProvider
    }

    public func resetTreeAccessibility() {
        accessibilityTreeDepth = nil
        accessibilityTreeExpanded = nil
        accessibilityDisclosedRowsProvider = nil
        accessibilityDisclosedByRowProvider = nil
    }

    public override var isSelected: Bool { didSet { needsDisplay = true } }

    public override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isDropTarget = false
        springLoadingHighlight = .none
        customBackgroundColor = nil
        resetTreeAccessibility()
    }

    public override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        guard accessibilityTreeDepth != nil else { return super.accessibilitySubrole() }
        return .outlineRow
    }

    public override func accessibilityDisclosureLevel() -> Int {
        guard let depth = accessibilityTreeDepth else { return super.accessibilityDisclosureLevel() }
        return depth
    }

    public override func isAccessibilityExpanded() -> Bool {
        guard accessibilityTreeDepth != nil else { return super.isAccessibilityExpanded() }
        return accessibilityTreeExpanded ?? false
    }

    public override func accessibilityDisclosedRows() -> Any? {
        guard accessibilityTreeDepth != nil else { return super.accessibilityDisclosedRows() }
        guard accessibilityTreeExpanded == true else { return [NSTableRowView]() }
        return accessibilityDisclosedRowsProvider?() ?? [NSTableRowView]()
    }

    public override func accessibilityDisclosedByRow() -> Any? {
        guard accessibilityTreeDepth != nil else { return super.accessibilityDisclosedByRow() }
        return accessibilityDisclosedByRowProvider?()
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
        if springLoadingHighlight != .none {
            let alpha: CGFloat = (springLoadingHighlight == .emphasized) ? 0.24 : 0.14
            theme.accent.withAlphaComponent(alpha).setFill()
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = (springLoadingHighlight == .emphasized) ? 2.0 : 1.5
            path.stroke()
        } else if isDropTarget {
            theme.accent.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}

@MainActor
private final class DisclosureTriangleButton: NSButton {
    var isDisclosed: Bool = false {
        didSet {
            if isDisclosed != oldValue {
                setAccessibilityValue(isDisclosed)
            }
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .disclosureTriangle
    }

    override func accessibilityValue() -> Any? {
        isDisclosed
    }
}

@MainActor
final class FileNameCellView: NSTableCellView, NSTextFieldDelegate {
    private let disclosureButton = DisclosureTriangleButton(frame: .zero)
    private let expansionSpinner = NSProgressIndicator(frame: .zero)
    private let iconView = NSImageView()
    private let symlinkBadge = NSImageView()
    let nameField = NSTextField(frame: .zero)
    private let folderNoteBadgeView = GotooCenteredSymbolView(
        symbol: "note.text",
        pointSize: 9.5,
        weight: .medium
    )
    private let cloudBadgeView = NSImageView()
    private let transferSpinner = NSProgressIndicator(frame: .zero)
    private let transferLabel = NSTextField(labelWithString: "")
    private let tagStack = NSStackView()
    private var renameCommit: ((String) -> Void)?
    private var renameHeightChanged: ((CGFloat) -> Void)?
    private var renameTextChanged: ((String) -> Void)?
    private var renameEnded: (() -> Void)?
    var onFormatCycle: ((Int) -> Bool)?
    private var lastReportedRenameHeight: CGFloat?
    private var originalName = ""
    static let maxRenameLines: Int = 5
    var onToggleDisclosure: ((Bool) -> Void)?
    private var treeDepth: Int = 0
    private let snippetField = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private var hasSnippet: Bool = false
    private var currentEntryID: String = ""
    private var folderAppearanceTask: Task<Void, Never>?
    private var folderNoteTask: Task<Void, Never>?

    private var isShowingBrokenSymlinkBadge = false

    var isShowingFolderNoteBadgeForTesting: Bool {
        !folderNoteBadgeView.isHidden
    }

    var isShowingSymlinkBadgeForTesting: Bool {
        !symlinkBadge.isHidden
    }

    var isShowingBrokenSymlinkBadgeForTesting: Bool {
        !symlinkBadge.isHidden && isShowingBrokenSymlinkBadge
    }

    var symlinkBadgeTooltipForTesting: String? {
        symlinkBadge.toolTip
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        let endHandler = renameEnded
        renameCommit = nil
        renameTextChanged = nil
        renameEnded = nil
        onFormatCycle = nil
        resetInlineRenamePresentation()
        endHandler?()
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeView.isHidden = true
        folderNoteBadgeView.toolTip = nil
        symlinkBadge.isHidden = true
        symlinkBadge.toolTip = nil
        symlinkBadge.contentTintColor = nil
        isShowingBrokenSymlinkBadge = false
        currentEntryID = ""
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        disclosureButton.isBordered = false
        disclosureButton.setButtonType(.momentaryChange)
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.title = ""
        disclosureButton.setAccessibilityRole(.disclosureTriangle)
        disclosureButton.setAccessibilityValue(false)
        disclosureButton.target = self
        disclosureButton.action = #selector(handleDisclosureClick)
        disclosureButton.isHidden = true

        expansionSpinner.style = .spinning
        expansionSpinner.controlSize = .mini
        expansionSpinner.isDisplayedWhenStopped = false
        expansionSpinner.setAccessibilityElement(true)
        expansionSpinner.setAccessibilityLabel(
            GotooL10n.text("list.expansion.loading", defaultValue: "Loading folder")
        )
        expansionSpinner.isHidden = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        symlinkBadge.imageScaling = .scaleProportionallyUpOrDown
        symlinkBadge.image = NSImage(
            systemSymbolName: "arrow.uturn.forward.circle.fill",
            accessibilityDescription: GotooL10n.text("list.badge.aliasA11y", defaultValue: "Alias")
        )
        symlinkBadge.isHidden = true

        cloudBadgeView.imageScaling = .scaleProportionallyUpOrDown
        cloudBadgeView.isHidden = true

        transferSpinner.style = .spinning
        transferSpinner.controlSize = .mini
        transferSpinner.isDisplayedWhenStopped = false
        transferSpinner.setAccessibilityElement(true)
        transferSpinner.setAccessibilityLabel(
            GotooL10n.text("list.transfer.syncing", defaultValue: "Syncing")
        )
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
        nameField.maximumNumberOfLines = 1
        nameField.delegate = self

        snippetField.isBordered = false
        snippetField.isEditable = false
        snippetField.isSelectable = false
        snippetField.drawsBackground = false
        snippetField.focusRingType = .none
        snippetField.isHidden = true

        let noteBadgeA11y = GotooL10n.text("folderNote.badge.a11y", defaultValue: "Has folder note")
        folderNoteBadgeView.accessibilityLabel = noteBadgeA11y
        folderNoteBadgeView.setAccessibilityElement(true)
        folderNoteBadgeView.setAccessibilityRole(.image)
        folderNoteBadgeView.setAccessibilityLabel(noteBadgeA11y)
        folderNoteBadgeView.isHidden = true

        tagStack.orientation = .horizontal
        tagStack.alignment = .centerY
        tagStack.spacing = 4

        let subviews: [NSView] = [
            disclosureButton,
            expansionSpinner,
            iconView,
            symlinkBadge,
            nameField,
            folderNoteBadgeView,
            snippetField,
            cloudBadgeView,
            transferSpinner,
            transferLabel,
            tagStack,
        ]
        for v in subviews {
            addSubview(v)
        }
    }

    @objc private func handleDisclosureClick() {
        let optionPressed = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        onToggleDisclosure?(optionPressed)
    }

    private var computedTagsWidth: CGFloat = 0
    private var typographyTier: TypographyTier = .standard

    override func layout() {
        super.layout()
        let h = bounds.height
        let baseRowH = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        let isInlineEditing = nameField.isEditable
        let anchorBandH = isInlineEditing ? min(h, baseRowH) : h
        let anchorBandOriginY = isInlineEditing ? (h - anchorBandH) : 0

        let iconSz = AppState.shared.settings.density.effectiveIconSize(for: typographyTier)
        let depthIndent = CGFloat(treeDepth) * 16
        let disclosureW = DesignTokens.minPointerTarget
        let disclosureX = DesignTokens.listPillInset + depthIndent
        let disclosureH = max(anchorBandH, DesignTokens.minPointerTarget)
        let disclosureY = anchorBandOriginY + round(((anchorBandH - disclosureH) / 2) * 2) / 2
        disclosureButton.frame = NSRect(x: disclosureX, y: disclosureY, width: disclosureW, height: disclosureH)
        let spinSz: CGFloat = 10
        let spinX = round((disclosureX + (disclosureW - spinSz) / 2) * 2) / 2
        expansionSpinner.frame = NSRect(
            x: spinX,
            y: anchorBandOriginY + round(((anchorBandH - spinSz) / 2) * 2) / 2,
            width: spinSz,
            height: spinSz
        )
        let rail = disclosureX + disclosureW + 2
        let iconY = anchorBandOriginY + round(((anchorBandH - iconSz) / 2) * 2) / 2
        iconView.frame = NSRect(x: rail, y: iconY, width: iconSz, height: iconSz)
        symlinkBadge.frame = NSRect(x: rail + iconSz - 8, y: iconY, width: 9, height: 9)

        var rightX = bounds.width - 12
        let tagsW = computedTagsWidth
        if tagsW > 0 {
            let desiredTagH = tagStack.arrangedSubviews.reduce(CGFloat(0)) { maxH, subview in
                max(maxH, subview.intrinsicContentSize.height)
            }
            let tagH = min(anchorBandH, max(16, desiredTagH))
            let tagY = anchorBandOriginY + round(((anchorBandH - tagH) / 2) * 2) / 2
            tagStack.frame = NSRect(x: rightX - tagsW, y: tagY, width: tagsW, height: tagH)
            rightX -= (tagsW + 6)
        } else {
            tagStack.frame = .zero
        }

        if !cloudBadgeView.isHidden {
            let badgeW: CGFloat = 14
            cloudBadgeView.frame = NSRect(
                x: rightX - badgeW,
                y: anchorBandOriginY + round(((anchorBandH - badgeW) / 2) * 2) / 2,
                width: badgeW,
                height: badgeW
            )
            rightX -= (badgeW + 4)
        }

        if !transferLabel.isHidden {
            let lblW = min(40, max(24, ceil(transferLabel.intrinsicContentSize.width) + 2))
            transferLabel.frame = NSRect(x: rightX - lblW, y: anchorBandOriginY, width: lblW, height: anchorBandH)
            rightX -= (lblW + 4)
        }

        if !transferSpinner.isHidden {
            let spSz: CGFloat = 12
            transferSpinner.frame = NSRect(
                x: rightX - spSz,
                y: anchorBandOriginY + round(((anchorBandH - spSz) / 2) * 2) / 2,
                width: spSz,
                height: spSz
            )
            rightX -= (spSz + 4)
        }

        let textX = rail + iconSz + 8
        let textW = max(30, rightX - textX - 4)
        let showNoteBadge = !folderNoteBadgeView.isHidden && !nameField.isEditable
        let noteW: CGFloat = 12
        let noteGap: CGFloat = 4
        if hasSnippet {
            let s = DesignTokens.activeTextScale
            let snippetH: CGFloat = s <= 1.0 ? 15 : ceil(15 * s)
            let topH = max(16, h - snippetH - 4)
            let topY = snippetH + 2
            if showNoteBadge {
                let maxNameW = max(24, textW - noteW - noteGap)
                let fittedW = ceil(nameField.sizeThatFits(NSSize(width: 10_000, height: topH)).width)
                let clampedW = min(maxNameW, max(24, fittedW))
                nameField.frame = NSRect(x: textX, y: topY, width: clampedW, height: topH)
                folderNoteBadgeView.frame = NSRect(x: textX + clampedW + noteGap, y: topY, width: noteW, height: topH)
            } else {
                nameField.frame = NSRect(x: textX, y: topY, width: textW, height: topH)
                folderNoteBadgeView.frame = .zero
            }
            snippetField.frame = NSRect(x: textX, y: 2, width: textW, height: snippetH)
        } else {
            let fieldH = max(16, h - 4)
            let fieldY = (h - fieldH) / 2
            if showNoteBadge {
                let maxNameW = max(24, textW - noteW - noteGap)
                let fittedW = ceil(nameField.sizeThatFits(NSSize(width: 10_000, height: fieldH)).width)
                let clampedW = min(maxNameW, max(24, fittedW))
                nameField.frame = NSRect(x: textX, y: fieldY, width: clampedW, height: fieldH)
                folderNoteBadgeView.frame = NSRect(x: textX + clampedW + noteGap, y: fieldY, width: noteW, height: fieldH)
            } else {
                nameField.frame = NSRect(x: textX, y: fieldY, width: textW, height: fieldH)
                folderNoteBadgeView.frame = .zero
            }
            snippetField.frame = .zero
        }
    }

    private func applyFolderNoteBadge(_ badge: FolderNoteBadgeState, theme: ResolvedTheme) {
        if badge.hasNote {
            folderNoteBadgeView.tintColor = badge.color?.dotColor(for: theme) ?? theme.inkTertiary
            folderNoteBadgeView.toolTip = GotooL10n.text("folderNote.badge.tooltip", defaultValue: "Folder has a note")
            folderNoteBadgeView.isHidden = false
        } else {
            folderNoteBadgeView.isHidden = true
            folderNoteBadgeView.toolTip = nil
        }
        needsLayout = true
    }

    func configure(
        entry: FileEntry,
        selected: Bool,
        showExtension: Bool,
        isCut: Bool = false,
        typographyTier: TypographyTier = .standard,
        depth: Int = 0,
        canExpand: Bool = false,
        isExpanded: Bool = false,
        isLoading: Bool = false,
        snippet: SearchContentSnippet? = nil
    ) {
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeView.isHidden = true
        folderNoteBadgeView.toolTip = nil
        currentEntryID = entry.id
        let targetID = entry.id
        self.typographyTier = typographyTier
        self.treeDepth = max(0, depth)
        let theme = AppState.shared.resolvedTheme
        let density = AppState.shared.settings.density
        let scale = DesignTokens.typography(for: typographyTier)
        let iconSize = density.effectiveIconSize(for: typographyTier)
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: iconSize)
        if FolderAppearanceService.isLocalFolderCandidate(entry) {
            let automaticEnabled = AppState.shared.settings.automaticFolderSymbolsEnabled
            folderAppearanceTask = Task { @MainActor [weak self] in
                guard let appearance = await FolderAppearanceService.shared.appearance(for: entry, automaticEnabled: automaticEnabled) else {
                    return
                }
                guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                self.iconView.image = ThumbnailService.shared.folderIcon(for: entry, size: iconSize, appearance: appearance)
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
        transferLabel.font = scale.microFont
        if entry.isSymlink {
            symlinkBadge.isHidden = false
            if entry.isBrokenSymlink {
                isShowingBrokenSymlinkBadge = true
                let brokenA11y = GotooL10n.text("list.badge.brokenSymlinkA11y", defaultValue: "Broken Symlink")
                let img = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: brokenA11y)
                img?.isTemplate = true
                symlinkBadge.image = img
                symlinkBadge.contentTintColor = theme.danger
                if let target = entry.symlinkTarget, !target.isEmpty {
                    symlinkBadge.toolTip = String(
                        format: GotooL10n.text("list.badge.brokenSymlinkTooltip", defaultValue: "Broken symlink — target not found: %@"),
                        target
                    )
                } else {
                    symlinkBadge.toolTip = GotooL10n.text("list.badge.brokenSymlinkTooltipUnknown", defaultValue: "Broken symlink — target not found")
                }
            } else {
                isShowingBrokenSymlinkBadge = false
                let validA11y = GotooL10n.text("list.badge.aliasA11y", defaultValue: "Alias")
                let img = NSImage(systemSymbolName: "arrow.uturn.forward.circle.fill", accessibilityDescription: validA11y)
                img?.isTemplate = true
                symlinkBadge.image = img
                symlinkBadge.contentTintColor = theme.inkSecondary
                if let target = entry.symlinkTarget, !target.isEmpty {
                    symlinkBadge.toolTip = String(
                        format: GotooL10n.text("list.badge.symlinkTooltip", defaultValue: "Symlink → %@"),
                        target
                    )
                } else {
                    symlinkBadge.toolTip = nil
                }
            }
        } else {
            isShowingBrokenSymlinkBadge = false
            symlinkBadge.isHidden = true
            symlinkBadge.toolTip = nil
        }

        let displayName = entry.displayName(showExtension: showExtension)

        if canExpand {
            if isLoading {
                disclosureButton.isDisclosed = isExpanded
                disclosureButton.isHidden = true
                expansionSpinner.setAccessibilityLabel(
                    String(
                        format: GotooL10n.text("list.expansion.loadingFolder", defaultValue: "Loading folder %@"),
                        displayName
                    )
                )
                expansionSpinner.isHidden = false
                expansionSpinner.startAnimation(nil)
            } else {
                expansionSpinner.stopAnimation(nil)
                expansionSpinner.isHidden = true
                disclosureButton.isHidden = false
                disclosureButton.isDisclosed = isExpanded
                let a11yLabel =
                    isExpanded
                    ? String(
                        format: GotooL10n.text("list.disclosure.collapseFolder", defaultValue: "Collapse folder %@"),
                        displayName
                    )
                    : String(
                        format: GotooL10n.text("list.disclosure.expandFolder", defaultValue: "Expand folder %@"),
                        displayName
                    )
                if let chevron = GotooSymbolMetrics.configuredImage(
                    isExpanded ? "chevron.down" : "chevron.right",
                    pointSize: 8.5,
                    weight: .semibold,
                    accessibilityDescription: a11yLabel
                ) {
                    chevron.isTemplate = true
                    disclosureButton.image = chevron
                }
                disclosureButton.contentTintColor = selected ? theme.inkSecondary : theme.inkTertiary
                disclosureButton.setAccessibilityLabel(a11yLabel)
            }
        } else {
            disclosureButton.isDisclosed = false
            disclosureButton.isHidden = true
            expansionSpinner.stopAnimation(nil)
            expansionSpinner.isHidden = true
            onToggleDisclosure = nil
        }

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
                    let transferA11yLabel: String
                    if case .uploading = syncState {
                        transferA11yLabel = String(
                            format: GotooL10n.text("list.transfer.uploadingFile", defaultValue: "Uploading %@"),
                            displayName
                        )
                    } else {
                        transferA11yLabel = String(
                            format: GotooL10n.text("list.transfer.downloadingFile", defaultValue: "Downloading %@"),
                            displayName
                        )
                    }
                    transferSpinner.setAccessibilityLabel(transferA11yLabel)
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
        renameEnded = nil
        originalName = entry.name
        resetInlineRenamePresentation()
        nameField.font = DesignTokens.fontBody(density.effectiveListFontSize(for: typographyTier))
        nameField.stringValue = entry.displayName(showExtension: showExtension)
        nameField.textColor = resolvedNameColor(selected: selected, entry: entry, theme: theme)
        configureSnippet(snippet, selected: selected, theme: theme)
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
                badge.setContentHuggingPriority(.required, for: .vertical)
                badge.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
                let intrinsic = badge.intrinsicContentSize
                let maxBadgeW = DesignTokens.scaledDimension(80)
                let badgeW = min(maxBadgeW, intrinsic.width)
                tagStack.addArrangedSubview(badge)
                NSLayoutConstraint.activate([
                    badge.widthAnchor.constraint(equalToConstant: badgeW),
                    badge.heightAnchor.constraint(lessThanOrEqualTo: tagStack.heightAnchor),
                ])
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
        if !disclosureButton.isHidden && disclosureButton.frame.contains(pointInCell) {
            return false
        }
        let contentMinX = disclosureButton.isHidden ? iconView.frame.minX : min(disclosureButton.frame.minX, iconView.frame.minX)
        let fitW = ceil(nameField.sizeThatFits(NSSize(width: 10_000, height: 24)).width)
        let contentMaxX = min(nameField.frame.maxX, nameField.frame.minX + min(nameField.frame.width, fitW) + 8)
        return pointInCell.x < contentMinX || pointInCell.x > contentMaxX
    }

    internal var disclosureButtonFrameForTesting: NSRect { disclosureButton.frame }
    internal var isSnippetVisibleForTesting: Bool { !snippetField.isHidden }
    internal var snippetTextForTesting: String { snippetField.stringValue }
    internal var disclosureButtonForTesting: NSButton { disclosureButton }
    internal var iconViewFrameForTesting: NSRect { iconView.frame }
    internal var expansionSpinnerForTesting: NSProgressIndicator { expansionSpinner }
    internal var transferSpinnerForTesting: NSProgressIndicator { transferSpinner }
    internal var tagStackFrameForTesting: NSRect { tagStack.frame }
    internal var tagBadgesForTesting: [GotooStatusBadge] {
        tagStack.arrangedSubviews.compactMap { $0 as? GotooStatusBadge }
    }

    private func configureSnippet(_ snippet: SearchContentSnippet?, selected: Bool, theme: ResolvedTheme) {
        guard let snippet, !snippet.text.isEmpty else {
            hasSnippet = false
            snippetField.isHidden = true
            snippetField.stringValue = ""
            snippetField.toolTip = nil
            return
        }
        hasSnippet = true
        snippetField.isHidden = false
        let baseFont = DesignTokens.fontSmall(11)
        let highlightFont = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold)
        let baseColor = selected ? theme.inkSecondary : theme.inkTertiary
        let attributed = NSMutableAttributedString(
            string: snippet.text,
            attributes: [
                .font: baseFont,
                .foregroundColor: baseColor,
            ]
        )
        let totalLen = (snippet.text as NSString).length
        let range = snippet.matchRange
        if range.location >= 0 && range.length > 0 && range.location + range.length <= totalLen {
            let highlightBG = theme.accent.withAlphaComponent(theme.isDark ? 0.28 : 0.18)
            attributed.addAttributes(
                [
                    .font: highlightFont,
                    .foregroundColor: theme.inkPrimary,
                    .backgroundColor: highlightBG,
                ],
                range: range
            )
        }
        snippetField.attributedStringValue = attributed
        snippetField.toolTip = snippet.text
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

    static func measuredWrappedTextHeight(
        for text: String,
        font: NSFont,
        width: CGFloat,
        maxLines: Int = maxRenameLines
    ) -> CGFloat {
        let effectiveWidth = max(20, width - 4)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        let sample = text.isEmpty ? " " : text
        let storage = NSTextStorage(
            string: sample,
            attributes: [
                .font: font,
                .paragraphStyle: paragraph,
            ]
        )
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: effectiveWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        container.maximumNumberOfLines = max(1, maxLines)
        container.lineBreakMode = .byCharWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let usedHeight = ceil(layoutManager.usedRect(for: container).height)
        let singleLineHeight = ceil(layoutManager.defaultLineHeight(for: font))
        let maxHeight = singleLineHeight * CGFloat(max(1, maxLines))
        return min(maxHeight, max(singleLineHeight, usedHeight))
    }

    private func availableNameTextWidth(forCellWidth cellWidth: CGFloat) -> CGFloat {
        let iconSz = AppState.shared.settings.density.effectiveIconSize(for: typographyTier)
        let depthIndent = CGFloat(treeDepth) * 16
        let disclosureW = DesignTokens.minPointerTarget
        let disclosureX = DesignTokens.listPillInset + depthIndent
        let rail = disclosureX + disclosureW + 2

        var rightX = cellWidth - 12
        let tagsW = computedTagsWidth
        if tagsW > 0 {
            rightX -= (tagsW + 6)
        }
        if !cloudBadgeView.isHidden {
            let badgeW: CGFloat = 14
            rightX -= (badgeW + 4)
        }
        if !transferLabel.isHidden {
            let lblW = min(40, max(24, ceil(transferLabel.intrinsicContentSize.width) + 2))
            rightX -= (lblW + 4)
        }
        if !transferSpinner.isHidden {
            let spSz: CGFloat = 12
            rightX -= (spSz + 4)
        }

        let textX = rail + iconSz + 8
        return max(30, rightX - textX - 4)
    }

    internal func measuredRenameRowHeight(for text: String, cellWidth: CGFloat? = nil) -> CGFloat {
        let resolvedCellWidth: CGFloat
        if let cellWidth, cellWidth > 0 {
            resolvedCellWidth = cellWidth
        } else if bounds.width > 0 {
            resolvedCellWidth = bounds.width
        } else {
            resolvedCellWidth = 240
        }
        let fieldWidth = availableNameTextWidth(forCellWidth: resolvedCellWidth)
        let font =
            nameField.font
            ?? DesignTokens.fontBody(AppState.shared.settings.density.effectiveListFontSize(for: typographyTier))
        let wrappedTextH = Self.measuredWrappedTextHeight(for: text, font: font, width: fieldWidth)
        let baseRowHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        let editorPadding: CGFloat = 6
        if hasSnippet {
            let s = DesignTokens.activeTextScale
            let snippetExtra: CGFloat = s <= 1.0 ? 16 : ceil(16 * s)
            let snippetH: CGFloat = s <= 1.0 ? 15 : ceil(15 * s)
            return max(baseRowHeight + snippetExtra, wrappedTextH + editorPadding + snippetH + 4)
        }
        return max(baseRowHeight, wrappedTextH + editorPadding + 4)
    }

    private func updateRenameHeight(for text: String, cellWidth: CGFloat? = nil) {
        let targetHeight = measuredRenameRowHeight(for: text, cellWidth: cellWidth)
        if let last = lastReportedRenameHeight, abs(last - targetHeight) < 0.5 {
            return
        }
        lastReportedRenameHeight = targetHeight
        needsLayout = true
        renameHeightChanged?(targetHeight)
    }

    func recalculateRenameHeight(forCellWidth cellWidth: CGFloat? = nil) {
        guard nameField.isEditable else { return }
        let liveText = nameField.currentEditor()?.string ?? nameField.stringValue
        updateRenameHeight(for: liveText, cellWidth: cellWidth)
    }

    private func resetInlineRenamePresentation() {
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.drawsBackground = false
        nameField.layer?.borderWidth = 0
        nameField.layer?.borderColor = nil
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.maximumNumberOfLines = 1
        if let nameCell = nameField.cell as? OpticallyCenteredTextFieldCell {
            nameCell.wraps = false
            nameCell.isScrollable = false
            nameCell.lineBreakMode = .byTruncatingMiddle
        } else {
            nameField.cell?.wraps = false
            nameField.cell?.isScrollable = false
            nameField.cell?.lineBreakMode = .byTruncatingMiddle
        }
        renameHeightChanged = nil
        lastReportedRenameHeight = nil
        needsLayout = true
    }

    func beginRename(
        entry: FileEntry,
        initialCellWidth: CGFloat? = nil,
        onHeightChange: ((CGFloat) -> Void)? = nil,
        onTextChanged: ((String) -> Void)? = nil,
        onEnd: (() -> Void)? = nil,
        onCommit: @escaping (String) -> Void
    ) {
        renameCommit = onCommit
        renameHeightChanged = onHeightChange
        renameTextChanged = onTextChanged
        renameEnded = onEnd
        onFormatCycle = nil
        lastReportedRenameHeight = nil
        originalName = entry.name
        nameField.stringValue = entry.name
        if let nameCell = nameField.cell as? OpticallyCenteredTextFieldCell {
            nameCell.wraps = true
            nameCell.isScrollable = false
            nameCell.lineBreakMode = .byCharWrapping
        } else {
            nameField.cell?.wraps = true
            nameField.cell?.isScrollable = false
            nameField.cell?.lineBreakMode = .byCharWrapping
        }
        nameField.lineBreakMode = .byCharWrapping
        nameField.maximumNumberOfLines = 0
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.drawsBackground = true
        let theme = AppState.shared.resolvedTheme
        nameField.backgroundColor = theme.surfaceRaised
        nameField.wantsLayer = true
        nameField.layer?.cornerRadius = DesignTokens.radiusMicro
        nameField.layer?.borderWidth = 1.5
        nameField.layer?.borderColor = theme.accent.cgColor
        updateRenameHeight(for: entry.name, cellWidth: initialCellWidth)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(nameField)
        if let editor = nameField.currentEditor() {
            if let textView = editor as? NSTextView {
                textView.isVerticallyResizable = true
                textView.isHorizontallyResizable = false
                textView.textContainer?.widthTracksTextView = true
                textView.textContainer?.lineBreakMode = .byCharWrapping
            }
            editor.selectedRange = InlineRenameOverlayField.stemSelectionRange(
                for: entry.name,
                isDirectory: entry.isDirectory
            )
        }
    }

    func applyFormatPreset(_ preset: NewFileFormatPreset) {
        guard nameField.isEditable else { return }
        let currentText = (nameField.currentEditor() as? NSTextView)?.string ?? nameField.stringValue
        let (updated, stemRange) = NewFileFormatPreset.applying(preset, to: currentText)
        if let editor = nameField.currentEditor() as? NSTextView {
            editor.string = updated
            editor.selectedRange = stemRange
        } else {
            nameField.stringValue = updated
        }
        updateRenameHeight(for: updated)
        renameTextChanged?(updated)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard nameField.isEditable else { return }
        let liveText =
            (obj.userInfo?["NSFieldEditor"] as? NSText)?.string
            ?? nameField.currentEditor()?.string
            ?? nameField.stringValue
        updateRenameHeight(for: liveText)
        renameTextChanged?(liveText)
        if let editor = nameField.currentEditor() {
            editor.scrollRangeToVisible(editor.selectedRange)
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
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if onFormatCycle?(1) == true {
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            if onFormatCycle?(-1) == true {
                return true
            }
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if nameField.isEditable {
            finishRename(commit: true)
        }
    }

    private func finishRename(commit: Bool) {
        let newName = nameField.currentEditor()?.string ?? nameField.stringValue
        let handler = renameCommit
        let endHandler = renameEnded
        renameCommit = nil
        renameTextChanged = nil
        renameEnded = nil
        onFormatCycle = nil
        resetInlineRenamePresentation()
        var v: NSView? = superview
        while let cur = v {
            if let tv = cur as? NSTableView {
                window?.makeFirstResponder(tv)
                break
            }
            v = cur.superview
        }
        endHandler?()
        nameField.stringValue = originalName
        if commit && newName != originalName && !newName.isEmpty {
            handler?(newName)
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
