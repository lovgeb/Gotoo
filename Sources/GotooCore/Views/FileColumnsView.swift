import AppKit

/// 真正的 Miller 分栏视图：第 0 列展示当前目录，点击子文件夹向右逐级展开新列，点击文件在末列显示摘要卡片。
/// 支持完整键盘导航（←/→ 跨列切换、↑/↓ 选行、Return 重命名、⌘↓ 打开、⌘↑ 上一级、空格 QuickLook）与祖先列持久高亮。
@MainActor
public final class FileColumnsView: NSView {

    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onQuickActionsBarRequested: ((NSRect) -> Void)?
    public var onFocused: (() -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onRenameRequested: (() -> Void)?
    public var onRequestBatchRename: (() -> Void)?
    public var onCancelOrClearSelection: (() -> Void)?
    public var onInlineRename: ((FileEntry, String, Int) -> Void)?
    public var onInlineRenameFormatBarStart: ((NSView, String, @escaping (NewFileFormatPreset) -> Void) -> Void)?
    public var onInlineRenameFormatCycle: ((Int) -> Bool)?
    public var onInlineRenameTextChanged: ((String) -> Void)?
    public var onInlineRenameEnded: (() -> Void)?
    public var onRequestQuickFilter: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public func selectedItemScreenRect() -> NSRect? {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.selectedItemScreenRect()
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 123 && mods.isEmpty && onNavigateToSidebar?() == true {
            return
        }
        super.keyDown(with: event)
    }

    public static let minColumnWidth: CGFloat = 140
    public static let maxColumnWidth: CGFloat = 4000

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            previewColumnView?.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }

    public var currentDirectory: URL?
    public var currentArchiveAllEntries: [ArchiveEntry] = []
    public var cutPaths: Set<String> = [] {
        didSet {
            if cutPaths != oldValue {
                for col in columnViews {
                    col.cutPaths = cutPaths
                }
            }
        }
    }
    public var activeColumnDirectoryURL: URL? {
        columnViews[safe: activeColumnDepth]?.directoryURL ?? currentDirectory
    }

    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    internal var emptyStateViewForTesting: EmptyFolderView { emptyView }
    private let scrollView = ColumnsHorizontalScrollView(frame: .zero)
    private let columnsContainer = FlippedView(frame: .zero)
    private let emptyView = EmptyFolderView(frame: .zero)
    private var lastEmptyState: PaneEmptyState?
    private var isDropHighlighted = false

    private var rootEntries: [FileEntry] = []
    private var displayedRootKey: String?
    private var columnViews: [MillerColumnView] = []
    private var previewColumnView: MillerPreviewColumnView?
    private var uniformCustomColumnWidth: CGFloat?
    private var activeResizeStartWidth: CGFloat?
    private var columnWatchers: [Int: DirectoryWatcher] = [:]
    private var loadToken: UInt64 = 0
    private var selectionLoadTask: Task<Void, Never>?
    private var columnReloadTasks: [Int: (id: UUID, task: Task<Void, Never>)] = [:]
    private var sortKey: SortKey = .name
    private var sortAscending: Bool = true
    private var groupBy: GroupByKey = .none
    private var folderPlacement: FolderPlacement = .top
    public private(set) var selectedEntries: [FileEntry] = []
    public private(set) var activeColumnDepth: Int = 0
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        for col in columnViews {
            col.setTypographyTier(tier)
        }
        previewColumnView?.setTypographyTier(tier)
        layoutColumns()
    }

    public var columnWidths: [CGFloat] {
        columnViews.map(\.frame.width)
    }

    public var isPreviewColumnVisible: Bool {
        previewColumnView != nil
    }

    public var previewColumnForTesting: MillerPreviewColumnView? {
        previewColumnView
    }

    public var columnEntryNames: [[String]] {
        columnViews.map(\.entryNames)
    }

    public var columnGroupTitles: [[String]] {
        columnViews.map(\.groupTitles)
    }

    internal func triggerColumnRetryForTesting(at depth: Int) {
        columnViews[safe: depth]?.triggerRetryForTesting()
    }

    internal func columnErrorOverlayForTesting(at depth: Int) -> DirectoryErrorOverlayView? {
        columnViews[safe: depth]?.errorOverlayForTesting
    }

    internal func columnTableForTesting(at depth: Int) -> NSTableView? {
        columnViews[safe: depth]?.tableForTesting
    }

    internal func columnResizeHandleFrameForTesting(at depth: Int) -> NSRect? {
        columnViews[safe: depth]?.resizeHandleFrameForTesting
    }

    internal func columnResizeHandleForTesting(at depth: Int) -> MillerColumnResizeHandleView? {
        columnViews[safe: depth]?.resizeHandleForTesting
    }

    internal func columnScrollViewForTesting(at depth: Int) -> NSScrollView? {
        columnViews[safe: depth]?.scrollViewForTesting
    }

    internal func setColumnPreferredScrollerStyleProviderForTesting(
        at depth: Int,
        provider: @escaping () -> NSScroller.Style
    ) {
        columnViews[safe: depth]?.preferredScrollerStyleProvider = provider
    }

    internal func columnRightHairlineFrameForTesting(at depth: Int) -> NSRect? {
        columnViews[safe: depth]?.rightHairlineFrameForTesting
    }

    internal func simulateColumnDividerDragForTesting(at depth: Int, deltaX: CGFloat, optionPressed: Bool = false) {
        handleColumnResizeBegan(at: depth)
        handleColumnResizeChanged(at: depth, deltaX: deltaX, optionPressed: optionPressed)
        activeResizeStartWidth = nil
        layoutSubtreeIfNeeded()
    }

    internal func simulateColumnDividerDoubleClickForTesting(at depth: Int, optionPressed: Bool = false) {
        handleColumnResizeDoubleClick(at: depth, optionPressed: optionPressed)
        layoutSubtreeIfNeeded()
    }

    public var horizontalScrollOffset: CGFloat {
        scrollView.contentView.bounds.origin.x
    }

    public var horizontalContentWidth: CGFloat {
        columnsContainer.frame.width
    }

    public var displayedColumnContainerSubviewCount: Int {
        columnsContainer.subviews.count
    }

    public func scrollHorizontally(to x: CGFloat) {
        layoutSubtreeIfNeeded()
        let visibleW = scrollView.contentSize.width
        let maxX = max(0, columnsContainer.frame.width - visibleW)
        let clampedX = min(maxX, max(0, x))
        scrollView.contentView.scroll(to: NSPoint(x: clampedX, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        columnsContainer.wantsLayer = true
        registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)

        scrollView.documentView = columnsContainer
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)
        addSubview(scrollView)

        emptyView.isHidden = true
        emptyView.onAction = { [weak self] action in
            self?.onEmptyStateAction?(action)
        }
        addSubview(emptyView)
        applyTheme()
    }

    public override func layout() {
        super.layout()
        scrollView.frame = bounds
        scrollView.layoutSubtreeIfNeeded()
        emptyView.frame = bounds
        layoutColumns()
    }

    private static func clampColumnWidth(_ width: CGFloat) -> CGFloat {
        min(maxColumnWidth, max(minColumnWidth, round(width)))
    }

    private func handleColumnResizeBegan(at depth: Int) {
        activeResizeStartWidth = columnViews[safe: depth]?.effectiveWidth
    }

    private func handleColumnResizeChanged(at depth: Int, deltaX: CGFloat, optionPressed: Bool) {
        guard let col = columnViews[safe: depth] else { return }
        let startW = activeResizeStartWidth ?? col.effectiveWidth
        let clamped = Self.clampColumnWidth(startW + deltaX)
        var changedColumns: [MillerColumnView] = []
        if optionPressed {
            uniformCustomColumnWidth = clamped
            for c in columnViews {
                if c.effectiveWidth != clamped {
                    changedColumns.append(c)
                }
                c.customWidth = clamped
            }
        } else {
            uniformCustomColumnWidth = nil
            if col.effectiveWidth != clamped {
                changedColumns.append(col)
            }
            col.customWidth = clamped
        }
        layoutColumns()
        for changed in changedColumns {
            changed.notifyResizeHandleValueChanged()
        }
    }

    private func handleColumnResizeStep(at depth: Int, delta: CGFloat, optionPressed: Bool, announce: Bool) {
        guard let col = columnViews[safe: depth] else { return }
        let previousWidth = col.effectiveWidth
        let nextWidth = Self.clampColumnWidth(previousWidth + delta)
        if optionPressed {
            let changedColumns = columnViews.filter { $0.effectiveWidth != nextWidth }
            uniformCustomColumnWidth = nextWidth
            for c in columnViews {
                c.customWidth = nextWidth
            }
            guard !changedColumns.isEmpty else { return }
            layoutColumns()
            for changed in changedColumns {
                changed.notifyResizeHandleValueChanged()
            }
            if announce {
                let message = String(
                    format: GotooL10n.text(
                        "columns.resizeHandle.announcedAllWidth",
                        defaultValue: "All columns width %d pt"
                    ),
                    Int(nextWidth.rounded())
                )
                announcementService.announce(
                    message,
                    priority: .medium,
                    channel: .fileList,
                    element: window ?? self
                )
            }
        } else {
            uniformCustomColumnWidth = nil
            guard nextWidth != previousWidth else { return }
            col.customWidth = nextWidth
            layoutColumns()
            col.notifyResizeHandleValueChanged()
            if announce {
                let message = String(
                    format: GotooL10n.text(
                        "columns.resizeHandle.announcedWidth",
                        defaultValue: "Column width %d pt"
                    ),
                    Int(nextWidth.rounded())
                )
                announcementService.announce(
                    message,
                    priority: .medium,
                    channel: .fileList,
                    element: window ?? self
                )
            }
        }
    }

    private func handleColumnAutoFit(at depth: Int, allColumns: Bool, announce: Bool) {
        uniformCustomColumnWidth = nil
        activeResizeStartWidth = nil
        let previousWidths = columnViews.map(\.effectiveWidth)
        if allColumns {
            for c in columnViews {
                c.customWidth = nil
            }
        } else {
            columnViews[safe: depth]?.customWidth = nil
        }
        layoutColumns()
        var changedColumns: [MillerColumnView] = []
        for (idx, col) in columnViews.enumerated() where idx < previousWidths.count {
            if col.effectiveWidth != previousWidths[idx] {
                changedColumns.append(col)
                col.notifyResizeHandleValueChanged()
            }
        }
        guard announce, !changedColumns.isEmpty else { return }
        if allColumns {
            announcementService.announce(
                GotooL10n.text(
                    "columns.resizeHandle.announcedAutoFitAll",
                    defaultValue: "All columns auto-fit"
                ),
                priority: .medium,
                channel: .fileList,
                element: window ?? self
            )
        } else if let col = columnViews[safe: depth] {
            let message = String(
                format: GotooL10n.text(
                    "columns.resizeHandle.announcedAutoFit",
                    defaultValue: "Column auto-fit to %d pt"
                ),
                Int(col.effectiveWidth.rounded())
            )
            announcementService.announce(
                message,
                priority: .medium,
                channel: .fileList,
                element: window ?? self
            )
        }
    }

    private func handleColumnResizeDoubleClick(at depth: Int, optionPressed: Bool) {
        handleColumnAutoFit(at: depth, allColumns: optionPressed, announce: false)
    }

    private func layoutColumns() {
        let contentH = max(120, scrollView.contentSize.height)
        var x: CGFloat = 0
        for col in columnViews {
            let w = col.effectiveWidth
            col.frame = NSRect(x: x, y: 0, width: w, height: contentH)
            col.needsLayout = true
            x += w
        }
        if let preview = previewColumnView {
            let pw = MillerPreviewColumnView.defaultWidth
            preview.frame = NSRect(x: x, y: 0, width: pw, height: contentH)
            preview.needsLayout = true
            x += pw
        }
        columnsContainer.frame = NSRect(x: 0, y: 0, width: max(bounds.width, x), height: contentH)
        let visibleW = scrollView.contentSize.width
        if visibleW > 0 {
            let maxX = max(0, columnsContainer.frame.width - visibleW)
            let curX = scrollView.contentView.bounds.origin.x
            let clampedX = min(maxX, max(0, curX))
            if abs(clampedX - curX) > 0.5 {
                scrollView.contentView.scroll(to: NSPoint(x: clampedX, y: 0))
            }
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func scrollToRevealColumn(at depth: Int) {
        guard let col = columnViews[safe: depth] else { return }
        let visibleW = scrollView.contentSize.width
        guard visibleW > 0 else { return }
        let maxX = max(0, columnsContainer.frame.width - visibleW)
        let currentX = scrollView.contentView.bounds.origin.x
        let targetX: CGFloat
        if col.frame.width >= visibleW {
            targetX = col.frame.minX
        } else if col.frame.maxX > currentX + visibleW {
            targetX = col.frame.maxX - visibleW
        } else if col.frame.minX < currentX {
            targetX = col.frame.minX
        } else {
            return
        }
        let clampedX = min(maxX, max(0, targetX))
        scrollView.contentView.scroll(to: NSPoint(x: clampedX, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    public func applyTheme() {
        layer?.backgroundColor = AppState.shared.resolvedTheme.canvasBackground.cgColor
        scrollView.applyThemeToScrollers()
        for col in columnViews { col.applyTheme() }
        previewColumnView?.applyTheme()
        emptyView.applyTheme()
        layoutColumns()
    }

    private static func directoryKey(for url: URL?) -> String? {
        guard let url else { return nil }
        return url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }

    public func resetNavigationState() {
        loadToken &+= 1
        selectionLoadTask?.cancel()
        selectionLoadTask = nil
        displayedRootKey = nil
        rootEntries = []
        activeColumnDepth = 0
        selectedEntries = []
        uniformCustomColumnWidth = nil
        activeResizeStartWidth = nil
        clearColumns(from: 0)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    public func waitForPendingColumnLoads() async {
        while true {
            let selTask = selectionLoadTask
            let reloadTasks = columnReloadTasks.values.map(\.task)
            if selTask == nil && reloadTasks.isEmpty {
                break
            }
            if let selTask {
                await selTask.value
            }
            for task in reloadTasks {
                await task.value
            }
        }
    }

    public func setEntries(
        _ newEntries: [FileEntry],
        sortKey: SortKey = .name,
        ascending: Bool = true,
        groupBy: GroupByKey = .none,
        folderPlacement: FolderPlacement = AppState.shared.settings.folderPlacement,
        contextKey: String? = nil,
        emptyState: PaneEmptyState? = nil
    ) {
        let configChanged =
            (self.sortKey != sortKey
                || self.sortAscending != ascending
                || self.groupBy != groupBy
                || self.folderPlacement != folderPlacement)
        self.sortKey = sortKey
        self.sortAscending = ascending
        self.groupBy = groupBy
        self.folderPlacement = folderPlacement
        let emptyStateChanged = (lastEmptyState != emptyState)
        lastEmptyState = emptyState

        let incomingRootDir = currentDirectory ?? newEntries.first?.url.deletingLastPathComponent()
        let incomingRootKey = contextKey ?? Self.directoryKey(for: incomingRootDir)
        let sameRoot = (displayedRootKey != nil && incomingRootKey != nil && displayedRootKey == incomingRootKey)

        if !columnViews.isEmpty && sameRoot && FileEntry.listContentEquals(newEntries, rootEntries) && !configChanged && !emptyStateChanged {
            emptyView.isHidden = !newEntries.isEmpty
            if newEntries.isEmpty {
                emptyView.configure(state: emptyState ?? .emptyFolder(canPaste: false))
            }
            return
        }
        if !columnViews.isEmpty && !newEntries.isEmpty && sameRoot {
            rootEntries = newEntries
            columnViews[0].directoryURL = incomingRootDir
            let sel0 = columnViews[0].selectedEntry?.url
            let multi0 = Set(columnViews[0].selectedEntries.map(\.url))
            columnViews[0].replaceEntries(
                newEntries,
                selecting: sel0,
                sortKey: sortKey,
                ascending: ascending,
                groupBy: groupBy,
                folderPlacement: folderPlacement,
                scrollToSelection: false
            )
            if multi0.count > 1 {
                columnViews[0].select(urls: multi0, scrollToSelection: false)
            }
            if configChanged {
                for col in columnViews.dropFirst() {
                    col.resortAndRegroup(by: sortKey, ascending: ascending, groupBy: groupBy, folderPlacement: folderPlacement)
                }
            }
            pruneInvalidSubcolumns(from: 0, notifySelectionChange: false)
            updateActiveColumnFlags()
            emptyView.isHidden = !newEntries.isEmpty
            layoutColumns()
            return
        }
        loadToken &+= 1
        selectionLoadTask?.cancel()
        selectionLoadTask = nil
        rootEntries = newEntries
        displayedRootKey = incomingRootKey
        activeColumnDepth = 0
        selectedEntries = []
        clearColumns(from: 0)
        emptyView.isHidden = !newEntries.isEmpty
        if newEntries.isEmpty {
            emptyView.configure(state: emptyState ?? .emptyFolder(canPaste: false))
        }
        if !newEntries.isEmpty {
            appendColumn(
                entries: newEntries,
                title: GotooL10n.text("enum.searchScope.currentFolder", defaultValue: "Current Folder"),
                depth: 0,
                directoryURL: incomingRootDir
            )
            updateActiveColumnFlags()
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layoutColumns()
    }

    public func selectURLs(_ urls: Set<URL>) {
        layoutSubtreeIfNeeded()
        guard !urls.isEmpty, let col0 = columnViews.first else { return }
        col0.select(urls: urls)
    }

    public func selectAllEntries() {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.selectAllEntries()
    }

    public func deselectAllEntries() {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.deselectAllEntries()
    }

    public func invertSelection() {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.invertSelection()
    }

    public func selectSameType() {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.selectSameType()
    }

    public func simulateClickSelection(inColumn depth: Int = 0, row: Int, modifiers: NSEvent.ModifierFlags) {
        columnViews[safe: depth]?.simulateClickSelection(row: row, modifiers: modifiers)
    }

    public func simulateMarqueeSelection(inColumn depth: Int = 0, from startPoint: NSPoint, to currentPoint: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        columnViews[safe: depth]?.simulateMarqueeSelection(from: startPoint, to: currentPoint, modifiers: modifiers)
    }

    public func focusActiveColumn(selectFirstIfEmpty: Bool = false) {
        if let col = columnViews[safe: activeColumnDepth] ?? columnViews.first {
            col.focusTable()
            if selectFirstIfEmpty && col.selectedEntries.isEmpty, let first = col.firstEntry {
                col.select(url: first.url)
            }
        } else {
            window?.makeFirstResponder(self)
        }
    }

    internal func forwardKeyDown(_ event: NSEvent) -> Bool {
        if let col = columnViews[safe: activeColumnDepth] ?? columnViews.first {
            col.forwardKeyDown(event)
            return true
        }
        keyDown(with: event)
        return true
    }

    internal func handleKeyEventForTesting(_ event: NSEvent) -> Bool {
        (columnViews[safe: activeColumnDepth] ?? columnViews.first)?.handleKeyEvent(event) ?? false
    }

    internal var activeRenameFieldForTesting: InlineRenameOverlayField? {
        columnViews[safe: activeColumnDepth]?.activeRenameFieldForTesting
    }

    @discardableResult
    public func startInlineRename(showFormatPicker: Bool = false) -> Bool {
        let depth = activeColumnDepth
        guard let col = columnViews[safe: depth] else { return false }
        return col.startInlineRename(
            showFormatPicker: showFormatPicker,
            onFormatBarStart: { [weak self] anchor, initialName, applyPreset in
                self?.onInlineRenameFormatBarStart?(anchor, initialName, applyPreset)
            },
            onFormatCycle: { [weak self] delta in
                self?.onInlineRenameFormatCycle?(delta) ?? false
            },
            onTextChanged: { [weak self] text in
                self?.onInlineRenameTextChanged?(text)
            },
            onEnded: { [weak self] in
                self?.onInlineRenameEnded?()
            }
        ) { [weak self] entry, newName in
            self?.onInlineRename?(entry, newName, depth)
        }
    }

    public func reloadColumn(at depth: Int, directory: URL, selecting url: URL?) {
        guard columnViews[safe: depth] != nil else { return }
        loadToken &+= 1
        let token = loadToken
        selectionLoadTask?.cancel()
        selectionLoadTask = nil
        columnReloadTasks[depth]?.task.cancel()
        let taskID = UUID()

        let settings = AppState.shared.settings
        let showHidden = settings.showHiddenFiles
        let customHidden = settings.customHiddenPatterns
        let currentSortKey = sortKey
        let currentAscending = sortAscending
        let currentPlacement = folderPlacement
        let expectedPath = directory.standardizedFileURL.path

        let task = Task { @MainActor [weak self] in
            let loadResult = await FileService.loadEntriesResultAsync(
                at: directory,
                showHidden: showHidden,
                sortKey: currentSortKey,
                ascending: currentAscending,
                folderPlacement: currentPlacement,
                customHiddenPatterns: customHidden
            )
            guard let self else { return }
            defer {
                if self.columnReloadTasks[depth]?.id == taskID {
                    self.columnReloadTasks.removeValue(forKey: depth)
                }
            }
            guard !Task.isCancelled, self.loadToken == token else { return }
            guard let col = self.columnViews[safe: depth],
                col.directoryURL == nil || col.directoryURL?.standardizedFileURL.path == expectedPath
            else {
                return
            }

            switch loadResult {
            case .success(let updated):
                let finalUpdated: [FileEntry]
                if self.sortKey != currentSortKey || self.sortAscending != currentAscending || self.folderPlacement != currentPlacement {
                    finalUpdated = FileService.sortEntries(
                        updated,
                        by: self.sortKey,
                        ascending: self.sortAscending,
                        folderPlacement: self.folderPlacement
                    )
                } else {
                    finalUpdated = updated
                }

                if depth == 0 {
                    self.rootEntries = finalUpdated
                }
                col.setLoadError(nil)
                col.replaceEntries(
                    finalUpdated,
                    selecting: url,
                    sortKey: self.sortKey,
                    ascending: self.sortAscending,
                    groupBy: self.groupBy,
                    folderPlacement: self.folderPlacement
                )
                self.layoutColumns()
                self.updateActiveColumnFlags()
                if let selected = col.selectedEntry {
                    self.selectedEntries = [selected]
                    self.onSelectionChanged?(self.selectedEntries)
                    if selected.isDirectory && !selected.isRemote {
                        // 若下一栏曾显示重命名前的子目录，重新按新路径刷新下一栏而不折叠前置列
                        if self.columnViews.count > depth + 1 {
                            self.clearColumns(from: depth + 1)
                            self.handleSelection([selected], atDepth: depth)
                        }
                    } else {
                        self.clearColumns(from: depth + 1)
                        if !selected.isDirectory {
                            self.showPreviewColumn(for: selected)
                        } else {
                            self.layoutColumns()
                        }
                    }
                } else {
                    self.selectedEntries = []
                    self.onSelectionChanged?([])
                    if self.columnViews.count > depth + 1 {
                        self.clearColumns(from: depth + 1)
                        self.layoutColumns()
                    }
                }

            case .failure(let error):
                if depth == 0 {
                    self.rootEntries = []
                }
                col.replaceEntries(
                    [],
                    selecting: nil,
                    sortKey: self.sortKey,
                    ascending: self.sortAscending,
                    groupBy: self.groupBy,
                    folderPlacement: self.folderPlacement,
                    clearLoadError: false
                )
                self.clearColumns(from: depth + 1)
                col.setLoadError(error)
                self.selectedEntries = []
                self.onSelectionChanged?([])
                self.layoutColumns()
                self.updateActiveColumnFlags()
            }
        }
        columnReloadTasks[depth] = (id: taskID, task: task)
    }

    public func reloadSubcolumns(includeRoot: Bool = false) {
        let startDepth = includeRoot ? 0 : 1
        var depth = startDepth
        while depth < columnViews.count {
            if let dir = columnViews[depth].directoryURL, dir.isFileURL {
                reloadColumnQuietly(at: depth, directory: dir)
            }
            depth += 1
        }
    }

    public func reloadSubcolumnsWithPermissionErrors() {
        for (depth, col) in columnViews.enumerated() where depth >= 1 {
            if col.loadError?.isPermissionDenied == true, let dir = col.directoryURL, dir.isFileURL {
                reloadColumnQuietly(at: depth, directory: dir)
            }
        }
    }

    private func reloadColumnQuietly(at depth: Int, directory: URL) {
        let expectedPath = directory.standardizedFileURL.path
        guard let col = columnViews[safe: depth],
            col.directoryURL?.standardizedFileURL.path == expectedPath
        else {
            return
        }
        let expectedToken = loadToken
        let settings = AppState.shared.settings
        let showHidden = settings.showHiddenFiles
        let customHidden = settings.customHiddenPatterns
        let currentSortKey = sortKey
        let currentAscending = sortAscending
        let currentPlacement = folderPlacement

        columnReloadTasks[depth]?.task.cancel()
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            let loadResult = await FileService.loadEntriesResultAsync(
                at: directory,
                showHidden: showHidden,
                sortKey: currentSortKey,
                ascending: currentAscending,
                folderPlacement: currentPlacement,
                customHiddenPatterns: customHidden
            )
            guard let self else { return }
            defer {
                if self.columnReloadTasks[depth]?.id == taskID {
                    self.columnReloadTasks.removeValue(forKey: depth)
                }
            }
            guard !Task.isCancelled, self.loadToken == expectedToken else { return }
            guard let col = self.columnViews[safe: depth],
                col.directoryURL?.standardizedFileURL.path == expectedPath
            else {
                return
            }

            switch loadResult {
            case .success(let updated):
                let finalUpdated: [FileEntry]
                if self.sortKey != currentSortKey || self.sortAscending != currentAscending || self.folderPlacement != currentPlacement {
                    finalUpdated = FileService.sortEntries(
                        updated,
                        by: self.sortKey,
                        ascending: self.sortAscending,
                        folderPlacement: self.folderPlacement
                    )
                } else {
                    finalUpdated = updated
                }
                guard col.loadError != nil || !FileEntry.listContentEquals(finalUpdated, col.entries) else { return }

                if depth == 0 {
                    self.rootEntries = finalUpdated
                }
                col.setLoadError(nil)
                let prevSelected = col.selectedEntry?.url
                let prevMulti = Set(col.selectedEntries.map(\.url))
                col.replaceEntries(
                    finalUpdated,
                    selecting: prevSelected,
                    sortKey: self.sortKey,
                    ascending: self.sortAscending,
                    groupBy: self.groupBy,
                    folderPlacement: self.folderPlacement,
                    scrollToSelection: false
                )
                if prevMulti.count > 1 {
                    col.select(urls: prevMulti, scrollToSelection: false)
                }
                self.pruneInvalidSubcolumns(from: depth, notifySelectionChange: true)
                if depth == self.activeColumnDepth {
                    self.selectedEntries = col.selectedEntries
                    self.onSelectionChanged?(self.selectedEntries)
                    if self.selectedEntries.count == 1, let single = self.selectedEntries.first, !single.isDirectory {
                        self.showPreviewColumn(for: single)
                    } else {
                        self.removePreviewColumn()
                    }
                }
                self.layoutColumns()
                self.updateActiveColumnFlags()

            case .failure(let error):
                guard col.loadError != error || !col.entries.isEmpty else { return }
                if depth == 0 {
                    self.rootEntries = []
                }
                col.replaceEntries(
                    [],
                    selecting: nil,
                    sortKey: self.sortKey,
                    ascending: self.sortAscending,
                    groupBy: self.groupBy,
                    folderPlacement: self.folderPlacement,
                    scrollToSelection: false,
                    clearLoadError: false
                )
                self.clearColumns(from: depth + 1)
                col.setLoadError(error)
                if depth == self.activeColumnDepth {
                    self.selectedEntries = []
                    self.onSelectionChanged?([])
                }
                self.layoutColumns()
                self.updateActiveColumnFlags()
            }
        }
        columnReloadTasks[depth] = (id: taskID, task: task)
    }

    private func pruneInvalidSubcolumns(from parentDepth: Int, notifySelectionChange: Bool) {
        guard columnViews.count > parentDepth + 1,
            let parentCol = columnViews[safe: parentDepth],
            let nextDir = columnViews[safe: parentDepth + 1]?.directoryURL
        else {
            return
        }
        let parentSelected = parentCol.selectedEntries
        let expectedDir =
            (parentSelected.count == 1 && parentSelected[0].isDirectory && !parentSelected[0].isRemote)
            ? parentSelected[0].url
            : nil
        let matchesParent = (expectedDir != nil && Self.directoryKey(for: expectedDir) == Self.directoryKey(for: nextDir))
        let stillExists = !nextDir.isFileURL || FileManager.default.fileExists(atPath: nextDir.path)
        if !matchesParent || !stillExists {
            clearColumns(from: parentDepth + 1)
            if activeColumnDepth >= columnViews.count {
                activeColumnDepth = max(0, columnViews.count - 1)
                selectedEntries = columnViews[safe: activeColumnDepth]?.selectedEntries ?? []
                if notifySelectionChange {
                    onSelectionChanged?(selectedEntries)
                }
            }
        }
    }

    public func reloadColumnsMatching(url: URL) {
        let targetPath = url.standardizedFileURL.path
        let targets: [(depth: Int, dir: URL, selecting: URL?)] = columnViews.compactMap { col in
            guard let dir = col.directoryURL, dir.standardizedFileURL.path == targetPath else { return nil }
            return (col.columnDepth, dir, col.selectedEntry?.url)
        }
        for target in targets {
            reloadColumn(at: target.depth, directory: target.dir, selecting: target.selecting)
        }
    }

    /// 供测试检查各列选中与活跃状态。
    public var columnSelectionCounts: [Int] {
        columnViews.map { $0.selectedEntries.count }
    }

    var idealWidthComputationCountsForTesting: [Int] {
        columnViews.map(\.idealWidthComputeCount)
    }

    var highlightRefreshCountsForTesting: [Int] {
        columnViews.map(\.highlightRefreshCount)
    }

    var lastRefreshedRowCountsForTesting: [Int] {
        columnViews.map(\.lastRefreshedRowCount)
    }

    var columnActiveFlagsForTesting: [Bool] {
        columnViews.map(\.isActiveColumn)
    }

    var columnLoadErrorsForTesting: [DirectoryLoadError?] {
        columnViews.map(\.loadError)
    }

    func selectURLsForTesting(_ urls: Set<URL>, inColumn depth: Int) {
        layoutSubtreeIfNeeded()
        guard !urls.isEmpty, let col = columnViews[safe: depth] else { return }
        col.select(urls: urls)
    }

    func columnCellHighlightSnapshotForTesting(column depth: Int, row: Int) -> (backgroundColor: NSColor, borderWidth: CGFloat)? {
        columnViews[safe: depth]?.cellHighlightSnapshotForTesting(at: row)
    }

    func columnDropBorderWidthForTesting(column depth: Int) -> CGFloat {
        columnViews[safe: depth]?.layer?.borderWidth ?? 0
    }

    func validateColumnDropForTesting(
        column depth: Int,
        info: NSDraggingInfo,
        row: Int,
        operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        columnViews[safe: depth]?.validateDropForTesting(info: info, row: row, operation: operation) ?? []
    }

    func clearColumnDropHighlightsForTesting(column depth: Int) {
        columnViews[safe: depth]?.clearDropHighlightsForTesting()
    }

    private func showPreviewColumn(for entry: FileEntry) {
        let preview: MillerPreviewColumnView
        if let existing = previewColumnView {
            preview = existing
        } else {
            let created = MillerPreviewColumnView(frame: .zero)
            created.disableLiveQuickLookView = disableLiveQuickLookView
            created.setTypographyTier(typographyTier)
            created.onNavigationKeyDown = { [weak self] event in
                self?.forwardKeyDown(event) ?? false
            }
            columnsContainer.addSubview(created)
            previewColumnView = created
            preview = created
        }
        preview.disableLiveQuickLookView = disableLiveQuickLookView
        preview.display(entry: entry)
        layoutColumns()
    }

    private func removePreviewColumn() {
        guard let preview = previewColumnView else { return }
        preview.clear()
        preview.removeFromSuperview()
        previewColumnView = nil
    }

    private func clearColumns(from depth: Int) {
        removePreviewColumn()
        for (taskDepth, entry) in columnReloadTasks where taskDepth >= depth {
            entry.task.cancel()
            columnReloadTasks.removeValue(forKey: taskDepth)
        }
        for (watchedDepth, watcher) in columnWatchers where watchedDepth >= depth {
            watcher.stop()
            columnWatchers.removeValue(forKey: watchedDepth)
        }
        var removedColumn = false
        while columnViews.count > depth {
            let removed = columnViews.removeLast()
            removedColumn = true
            removed.removeFromSuperview()
        }
        if removedColumn {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    private func appendColumn(entries: [FileEntry], title: String, depth: Int, directoryURL: URL?, loadError: DirectoryLoadError? = nil) {
        let col = MillerColumnView(
            entries: entries,
            depth: depth,
            directoryURL: directoryURL,
            sortKey: sortKey,
            ascending: sortAscending,
            groupBy: groupBy,
            folderPlacement: folderPlacement,
            loadError: loadError
        )
        col.isActiveColumn = (depth == activeColumnDepth)
        col.cutPaths = cutPaths
        col.customWidth = uniformCustomColumnWidth
        col.setTypographyTier(typographyTier)
        col.onResizeBegan = { [weak self] colDepth in
            self?.handleColumnResizeBegan(at: colDepth)
        }
        col.onResizeChanged = { [weak self] colDepth, deltaX, optionPressed in
            self?.handleColumnResizeChanged(at: colDepth, deltaX: deltaX, optionPressed: optionPressed)
        }
        col.onResizeEnded = { [weak self] in
            self?.activeResizeStartWidth = nil
        }
        col.onResizeDoubleClick = { [weak self] colDepth, optionPressed in
            self?.handleColumnResizeDoubleClick(at: colDepth, optionPressed: optionPressed)
        }
        col.onResizeStep = { [weak self] colDepth, delta, optionPressed in
            self?.handleColumnResizeStep(at: colDepth, delta: delta, optionPressed: optionPressed, announce: true)
        }
        col.onResizeAccessibilityStep = { [weak self] colDepth, delta in
            self?.handleColumnResizeStep(at: colDepth, delta: delta, optionPressed: false, announce: true)
        }
        col.onResizeAutoFit = { [weak self] colDepth, allColumns in
            self?.handleColumnAutoFit(at: colDepth, allColumns: allColumns, announce: true)
        }
        col.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        col.onRetryColumn = { [weak self] colDepth, dir in
            self?.reloadColumn(at: colDepth, directory: dir, selecting: nil)
        }
        col.onSelectionChanged = { [weak self] entries, colDepth in
            self?.handleSelection(entries, atDepth: colDepth)
        }
        col.onDoubleClick = { [weak self] entry in
            self?.onOpen?(entry)
        }
        col.onOpenSelectedEntries = { [weak self] entries in
            if let handler = self?.onOpenSelectedEntries {
                handler(entries)
            } else if let first = entries.first {
                self?.onOpen?(first)
            }
        }
        col.onContextMenuRequested = { [weak self] targets in
            self?.onContextMenuRequested?(targets)
        }
        col.onQuickActionsBarRequested = { [weak self] colDepth, screenRect in
            self?.setActiveColumn(depth: colDepth)
            self?.onQuickActionsBarRequested?(screenRect)
        }
        col.onFocused = { [weak self] colDepth in
            self?.setActiveColumn(depth: colDepth)
            self?.onFocused?()
        }
        col.onStepRight = { [weak self] colDepth in
            self?.stepRight(from: colDepth)
        }
        col.onStepLeft = { [weak self] colDepth in
            self?.stepLeft(from: colDepth)
        }
        col.onQuickLook = { [weak self] in self?.onQuickLook?() }
        col.onGoUp = { [weak self] in self?.onGoUp?() }
        col.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        col.onRenameRequested = { [weak self] in self?.onRenameRequested?() }
        col.onRequestBatchRename = { [weak self] in self?.onRequestBatchRename?() }
        col.onCancelOrClearSelection = { [weak self] in self?.onCancelOrClearSelection?() }
        col.onRequestQuickFilter = { [weak self] in self?.onRequestQuickFilter?() }
        col.onDropURLs = { [weak self] urls, dest, isCopy in
            self?.onDropURLs?(urls, dest, isCopy)
        }
        col.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.onKeyViewLoopNeedsRebuild?()
        }

        columnViews.append(col)
        columnsContainer.addSubview(col)
        if depth >= 1, let dir = directoryURL, dir.isFileURL {
            let watcher = DirectoryWatcher()
            watcher.onChange = { [weak self] in
                self?.reloadColumnQuietly(at: depth, directory: dir)
            }
            watcher.watch(url: dir)
            columnWatchers[depth] = watcher
        }
        layoutColumns()
        onKeyViewLoopNeedsRebuild?()
    }

    private func setActiveColumn(depth: Int) {
        activeColumnDepth = max(0, min(columnViews.count - 1, depth))
        updateActiveColumnFlags()
    }

    private func updateActiveColumnFlags() {
        for (idx, col) in columnViews.enumerated() {
            col.isActiveColumn = (idx == activeColumnDepth)
        }
    }

    private func stepRight(from depth: Int) {
        let nextDepth = depth + 1
        guard let nextCol = columnViews[safe: nextDepth], let first = nextCol.firstEntry else {
            return
        }
        setActiveColumn(depth: nextDepth)
        nextCol.focusTable()
        nextCol.select(url: first.url)
    }

    private func stepLeft(from depth: Int) {
        guard depth > 0, let prevCol = columnViews[safe: depth - 1] else {
            if onNavigateToSidebar?() == true {
                return
            }
            onGoUp?()
            return
        }
        setActiveColumn(depth: depth - 1)
        removePreviewColumn()
        layoutColumns()
        prevCol.focusTable()
        scrollToRevealColumn(at: depth - 1)
        selectedEntries = prevCol.selectedEntries
        onSelectionChanged?(selectedEntries)
    }

    private func handleSelection(_ entries: [FileEntry], atDepth depth: Int) {
        activeColumnDepth = depth
        selectedEntries = entries
        onSelectionChanged?(entries)
        clearColumns(from: depth + 1)

        if entries.count == 1, let entry = entries.first, entry.isDirectory && !entry.isRemote {
            if let parsedArchive = ArchiveLocationURL.parse(entry.url) {
                loadToken &+= 1
                selectionLoadTask?.cancel()
                selectionLoadTask = nil
                let rawChildren = ArchiveBrowseService.children(of: parsedArchive.internalPath, in: currentArchiveAllEntries)
                let mapped = rawChildren.map { FileEntry.fromArchiveEntry($0, in: parsedArchive.archiveURL) }
                let sorted = FileService.sortEntries(
                    mapped,
                    by: sortKey,
                    ascending: sortAscending,
                    folderPlacement: folderPlacement
                )
                appendColumn(entries: sorted, title: entry.name, depth: depth + 1, directoryURL: entry.url)
                updateActiveColumnFlags()
                for col in columnViews { col.refreshRowHighlights() }
                scrollToRevealColumn(at: depth + 1)
                return
            }
            loadToken &+= 1
            let token = loadToken
            selectionLoadTask?.cancel()
            let targetURL = entry.url
            let targetName = entry.name
            let showHidden = AppState.shared.settings.showHiddenFiles
            let currentSortKey = sortKey
            let currentAscending = sortAscending
            let currentPlacement = folderPlacement
            let customHidden = AppState.shared.settings.customHiddenPatterns

            updateActiveColumnFlags()
            for col in columnViews { col.refreshRowHighlights() }

            selectionLoadTask = Task { @MainActor [weak self] in
                let loadResult = await FileService.loadEntriesResultAsync(
                    at: targetURL,
                    showHidden: showHidden,
                    sortKey: currentSortKey,
                    ascending: currentAscending,
                    folderPlacement: currentPlacement,
                    customHiddenPatterns: customHidden
                )
                guard let self else { return }
                defer {
                    if self.loadToken == token {
                        self.selectionLoadTask = nil
                    }
                }
                guard !Task.isCancelled, self.loadToken == token else { return }
                switch loadResult {
                case .success(let children):
                    let latestSortKey = self.sortKey
                    let latestAscending = self.sortAscending
                    let latestPlacement = self.folderPlacement
                    let finalChildren: [FileEntry]
                    if latestSortKey != currentSortKey || latestAscending != currentAscending || latestPlacement != currentPlacement {
                        finalChildren = FileService.sortEntries(
                            children,
                            by: latestSortKey,
                            ascending: latestAscending,
                            folderPlacement: latestPlacement
                        )
                    } else {
                        finalChildren = children
                    }
                    self.appendColumn(entries: finalChildren, title: targetName, depth: depth + 1, directoryURL: targetURL, loadError: nil)
                case .failure(let error):
                    self.appendColumn(entries: [], title: targetName, depth: depth + 1, directoryURL: targetURL, loadError: error)
                }
                self.updateActiveColumnFlags()
                for col in self.columnViews { col.refreshRowHighlights() }
                self.scrollToRevealColumn(at: depth + 1)
            }
        } else if entries.count == 1, let entry = entries.first, !entry.isDirectory {
            loadToken &+= 1
            selectionLoadTask?.cancel()
            selectionLoadTask = nil
            showPreviewColumn(for: entry)
            updateActiveColumnFlags()
        } else {
            loadToken &+= 1
            selectionLoadTask?.cancel()
            selectionLoadTask = nil
            layoutColumns()
            updateActiveColumnFlags()
        }
    }

    // MARK: - 空目录 / 空白区拖放接收

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateContainerDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateContainerDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setContainerDropHighlight(false)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        setContainerDropHighlight(false)
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        setContainerDropHighlight(false)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { setContainerDropHighlight(false) }
        return FileDragDrop.acceptDrop(info: sender, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false, onDropURLs: onDropURLs)
    }

    private func validateContainerDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let result = FileDragDrop.validateDrop(info: sender, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false)
        setContainerDropHighlight(!result.operation.isEmpty)
        return result.operation
    }

    private func setContainerDropHighlight(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        if highlighted {
            layer?.borderWidth = 2
            layer?.borderColor = AppState.shared.resolvedTheme.accent.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }
}

@MainActor
private final class ColumnsHorizontalScrollView: GotooScrollView {
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.shift),
            event.scrollingDeltaX == 0,
            event.scrollingDeltaY != 0,
            let doc = documentView
        {
            let step: CGFloat = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 24)
            let maxX = max(0, doc.frame.width - contentSize.width)
            let nextX = min(maxX, max(0, contentView.bounds.origin.x - step))
            contentView.scroll(to: NSPoint(x: nextX, y: 0))
            reflectScrolledClipView(contentView)
            return
        }
        super.scrollWheel(with: event)
    }
}

@MainActor
private final class VerticalPassthroughScrollView: GotooScrollView {
    private var forwardingHorizontalGesture = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin {
            forwardingHorizontalGesture = false
        }
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        let isShiftWheel = event.modifierFlags.contains(.shift) && dy > 0
        if isShiftWheel || (dx > 0 && dx >= dy) {
            forwardingHorizontalGesture = true
            enclosingScrollView?.scrollWheel(with: event)
            return
        }
        if forwardingHorizontalGesture && (event.phase == .ended || event.phase == .cancelled || !event.momentumPhase.isEmpty) {
            enclosingScrollView?.scrollWheel(with: event)
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled || event.phase == .cancelled {
                forwardingHorizontalGesture = false
            }
            return
        }
        super.scrollWheel(with: event)
    }
}

@MainActor
private final class MillerColumnView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var onSelectionChanged: (([FileEntry], Int) -> Void)?
    var onDoubleClick: ((FileEntry) -> Void)?
    var onOpenSelectedEntries: (([FileEntry]) -> Void)?
    var onContextMenuRequested: (([FileEntry]) -> NSMenu?)?
    var onQuickActionsBarRequested: ((Int, NSRect) -> Void)?
    var onFocused: ((Int) -> Void)?
    var onStepRight: ((Int) -> Void)?
    var onStepLeft: ((Int) -> Void)?
    var onQuickLook: (() -> Void)?
    var onGoUp: (() -> Void)?
    var onDeleteRequested: (() -> Void)?
    var onRenameRequested: (() -> Void)?
    var onRequestBatchRename: (() -> Void)?
    var onCancelOrClearSelection: (() -> Void)?
    var onRequestQuickFilter: (() -> Void)?
    var onDropURLs: (([URL], URL, Bool) -> Void)?
    var onOpenSystemSettings: (() -> Void)?
    var onRetryColumn: ((Int, URL) -> Void)?
    var onKeyViewLoopNeedsRebuild: (() -> Void)?
    var onResizeBegan: ((Int) -> Void)?
    var onResizeChanged: ((Int, CGFloat, Bool) -> Void)?
    var onResizeEnded: (() -> Void)?
    var onResizeDoubleClick: ((Int, Bool) -> Void)?
    var onResizeStep: ((Int, CGFloat, Bool) -> Void)?
    var onResizeAccessibilityStep: ((Int, CGFloat) -> Void)?
    var onResizeAutoFit: ((Int, Bool) -> Void)?
    var customWidth: CGFloat?
    var effectiveWidth: CGFloat { customWidth ?? idealWidth }
    var directoryURL: URL? {
        didSet {
            updateDraggingSourceOperationMasks()
        }
    }
    private func updateDraggingSourceOperationMasks() {
        if FileDragDrop.isRemoteOrArchiveDirectory(directoryURL) {
            table.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: true)
            table.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: false)
        } else {
            table.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
            table.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)
        }
    }
    private(set) var loadError: DirectoryLoadError?
    private var activeStripMenuController: FileContextMenu.QuickActionsMenuStripController?
    var columnDepth: Int { depth }
    var cutPaths: Set<String> = [] {
        didSet {
            if cutPaths != oldValue {
                refreshRowHighlights()
            }
        }
    }
    private let typeAheadMatcher = TypeAheadMatcher()

    var isActiveColumn: Bool = true {
        didSet {
            guard isActiveColumn != oldValue else { return }
            refreshRowHighlights()
        }
    }
    var typographyTier: TypographyTier = .standard

    func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        invalidateIdealWidthCache()
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: tier)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        table.reloadData()
        refreshRowHighlights()
        errorOverlay.setTypographyTier(tier)
    }

    private enum DisplayRow {
        case groupHeader(title: String, count: Int, groupID: String)
        case entry(FileEntry)
    }

    private let depth: Int
    private(set) var entries: [FileEntry]
    private var displayRows: [DisplayRow] = []
    private var entryRowIndices: [Int] = []
    private var rowToEntryIndex: [Int?] = []
    private var sortKey: SortKey
    private var sortAscending: Bool
    private var groupBy: GroupByKey
    private var folderPlacement: FolderPlacement
    private let scrollView = VerticalPassthroughScrollView()
    private let table = FileBrowserTableView()
    private let bottomFadeScrim = BottomFadeScrimView(frame: .zero)
    private let rightHairline = HairlineView(frame: .zero)
    private let resizeHandle = MillerColumnResizeHandleView(frame: .zero)
    private let errorOverlay = DirectoryErrorOverlayView(frame: .zero, compact: true)
    private var isUpdatingLoadError = false
    private var pendingKeyViewLoopRebuild = false
    private var isSuppressingSelectCallback = false
    private var dropHighlightRow: Int?
    private var dropHighlightColumn: Bool = false
    private lazy var springLoadingBridge = SpringLoadingBridge<Int>(
        resolveTarget: { [weak self] info in
            self?.springLoadingTargetRow(for: info)
        },
        onRefresh: { [weak self] in
            self?.refreshRowHighlights()
        },
        onActivate: { [weak self] row in
            guard let self, row >= 0, row < self.displayRows.count, self.entryAtRow(row) != nil else {
                return
            }
            let idxSet = IndexSet(integer: row)
            if self.table.selectedRowIndexes != idxSet {
                self.table.selectRowIndexes(idxSet, byExtendingSelection: false)
                self.table.scrollRowToVisible(row)
            }
        }
    )
    private var lastHighlightedSpringLoadingRow: Int?
    private weak var activeRenameField: InlineRenameOverlayField?
    private var cachedIdealWidth: CGFloat?
    private var cachedShowFileExtensions: Bool?
    private var cachedTypographyTier: TypographyTier?
    private var lastHighlightedSelectedRows = IndexSet()
    private var lastHighlightedDropRow: Int?
    private var lastBorderDropHighlightColumn: Bool = false
    private(set) var idealWidthComputeCount: Int = 0
    private(set) var highlightRefreshCount: Int = 0
    private(set) var lastRefreshedRowCount: Int = 0

    var entryNames: [String] { entries.map(\.name) }
    var groupTitles: [String] {
        displayRows.compactMap { row in
            if case .groupHeader(let title, _, _) = row { return title }
            return nil
        }
    }

    func selectedItemScreenRect() -> NSRect? {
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

    private func entryAtRow(_ row: Int) -> FileEntry? {
        guard case .entry(let entry) = displayRows[safe: row] else { return nil }
        return entry
    }

    var firstEntry: FileEntry? { entries.first }
    var selectedEntries: [FileEntry] {
        table.selectedRowIndexes.compactMap { entryAtRow($0) }
    }
    var selectedEntry: FileEntry? {
        selectedEntries.first
    }

    private func invalidateIdealWidthCache() {
        cachedIdealWidth = nil
        cachedShowFileExtensions = nil
        cachedTypographyTier = nil
    }

    var idealWidth: CGFloat {
        let showExt = AppState.shared.settings.showFileExtensions
        if let cached = cachedIdealWidth,
            cachedShowFileExtensions == showExt,
            cachedTypographyTier == typographyTier
        {
            return cached
        }
        idealWidthComputeCount += 1
        let rail = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        let scale = DesignTokens.typography(for: typographyTier)
        let itemFont = DesignTokens.fontMedium(scale.sidebarItemSize)
        let headerFont = scale.groupHeaderFont
        let countFont = scale.microMonoFont
        var maxW: CGFloat = 230
        for row in displayRows {
            switch row {
            case .entry(let e):
                let text = e.displayName(showExtension: showExt)
                let textW = ceil((text as NSString).size(withAttributes: [.font: itemFont]).width)
                let firstTextTag = e.tagNames.first(where: { !FileService.isStandardColorOnlyTag($0) })
                let tagW: CGFloat =
                    firstTextTag.map { tag in
                        let tw = (tag as NSString).size(withAttributes: [.font: DesignTokens.fontMicro(10)]).width
                        return min(68, max(28, ceil(tw) + 10)) + 6
                    } ?? 0
                let chevW: CGFloat = e.isDirectory ? 20 : 4
                let needed = rail + 22 + textW + tagW + 10 + chevW + rail + 14
                if needed > maxW { maxW = needed }
            case .groupHeader(let title, let count, _):
                let titleW = ceil((title as NSString).size(withAttributes: [.font: headerFont]).width)
                let cntW = ceil(("\(count)" as NSString).size(withAttributes: [.font: countFont]).width) + 12
                let needed = rail + titleW + 6 + cntW + 12 + rail + 14
                if needed > maxW { maxW = needed }
            }
        }
        let width = min(4000, max(230, maxW))
        cachedIdealWidth = width
        cachedShowFileExtensions = showExt
        cachedTypographyTier = typographyTier
        return width
    }

    init(
        entries: [FileEntry],
        depth: Int,
        directoryURL: URL?,
        sortKey: SortKey,
        ascending: Bool,
        groupBy: GroupByKey,
        folderPlacement: FolderPlacement,
        loadError: DirectoryLoadError? = nil
    ) {
        self.entries = entries
        self.depth = depth
        self.directoryURL = directoryURL
        self.sortKey = sortKey
        self.sortAscending = ascending
        self.groupBy = groupBy
        self.folderPlacement = folderPlacement
        self.loadError = loadError
        super.init(frame: .zero)
        rebuildDisplayRows(with: entries)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func rebuildDisplayRows(with newEntries: [FileEntry]) {
        invalidateIdealWidthCache()
        lastHighlightedSelectedRows.removeAll()
        if groupBy == .none {
            entries = newEntries
            displayRows = newEntries.map { .entry($0) }
            entryRowIndices = Array(newEntries.indices)
            rowToEntryIndex = newEntries.indices.map(Optional.some)
        } else {
            let groups = FileService.groupEntries(
                newEntries,
                by: groupBy,
                sortKey: sortKey,
                ascending: sortAscending,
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
            entries = flatEntries
            displayRows = rows
            entryRowIndices = entryRows
            rowToEntryIndex = rowMap
        }
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col"))
        col.width = 228
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.floatsGroupRows = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(actDouble)
        table.registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)
        updateDraggingSourceOperationMasks()
        table.onKeyAction = { [weak self] ev in
            self?.handleKeyEvent(ev) ?? false
        }
        table.onBecameFirstResponder = { [weak self] in
            guard let self else { return }
            self.onFocused?(self.depth)
        }
        table.onDropEnded = { [weak self] in
            self?.clearDropHighlights()
        }
        table.springLoadingDestination = springLoadingBridge
        table.isBlankRowPoint = { [weak self] row, pt in
            guard let self,
                let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? MillerCellView
            else {
                return false
            }
            let ptInCell = cell.convert(pt, from: self.table)
            return cell.isPointInBlankArea(ptInCell)
        }
        table.onPressAndHoldRow = { [weak self] row, screenRect in
            guard let self, self.entryAtRow(row) != nil else { return }
            self.onSelectionChanged?(self.selectedEntries, self.depth)
            self.onQuickActionsBarRequested?(self.depth, screenRect)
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
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)
        addSubview(scrollView)
        bottomFadeScrim.isHidden = true
        bottomFadeScrim.attach(to: scrollView) { [weak self] in
            guard let self, self.table.numberOfRows > 0 else { return nil }
            return self.table.rect(ofRow: self.table.numberOfRows - 1).maxY
        }
        addSubview(bottomFadeScrim)
        errorOverlay.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        errorOverlay.onRetry = { [weak self] in
            guard let self, let dir = self.directoryURL else { return }
            self.onRetryColumn?(self.depth, dir)
        }
        errorOverlay.configure(error: loadError)
        errorOverlay.isHidden = (loadError == nil)
        scrollView.isHidden = (loadError != nil)
        errorOverlay.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.notifyKeyViewLoopNeedsRebuild()
        }
        addSubview(errorOverlay)
        addSubview(rightHairline)
        resizeHandle.currentWidthProvider = { [weak self] in
            self?.effectiveWidth ?? FileColumnsView.minColumnWidth
        }
        resizeHandle.onDragBegan = { [weak self] in
            guard let self else { return }
            self.onResizeBegan?(self.depth)
        }
        resizeHandle.onDragChanged = { [weak self] deltaX, optionPressed in
            guard let self else { return }
            self.onResizeChanged?(self.depth, deltaX, optionPressed)
        }
        resizeHandle.onDragEnded = { [weak self] in
            self?.onResizeEnded?()
        }
        resizeHandle.onDoubleClick = { [weak self] optionPressed in
            guard let self else { return }
            self.onResizeDoubleClick?(self.depth, optionPressed)
        }
        resizeHandle.onStepResize = { [weak self] delta, optionPressed in
            guard let self else { return }
            self.onResizeStep?(self.depth, delta, optionPressed)
        }
        resizeHandle.onAccessibilityStep = { [weak self] delta in
            guard let self else { return }
            self.onResizeAccessibilityStep?(self.depth, delta)
        }
        resizeHandle.onAutoFit = { [weak self] allColumns in
            guard let self else { return }
            self.onResizeAutoFit?(self.depth, allColumns)
        }
        addSubview(resizeHandle)

        applyTheme()
        table.reloadData()
        bottomFadeScrim.refreshVisibility()
    }

    private func notifyKeyViewLoopNeedsRebuild() {
        if isUpdatingLoadError {
            pendingKeyViewLoopRebuild = true
            return
        }
        onKeyViewLoopNeedsRebuild?()
    }

    private func isWindowFirstResponderInErrorOverlay() -> Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === errorOverlay || responder.isDescendant(of: errorOverlay)
    }

    func setLoadError(_ error: DirectoryLoadError?) {
        let wasOverlayVisible = !errorOverlay.isHidden
        let hadFocusInOverlay = wasOverlayVisible && isWindowFirstResponderInErrorOverlay()
        isUpdatingLoadError = true
        pendingKeyViewLoopRebuild = false
        defer { isUpdatingLoadError = false }

        loadError = error
        errorOverlay.configure(error: error)
        scrollView.isHidden = (error != nil)
        if error != nil {
            bottomFadeScrim.isHidden = true
        } else {
            bottomFadeScrim.refreshVisibility()
        }
        needsLayout = true
        isUpdatingLoadError = false
        let needsRebuild = pendingKeyViewLoopRebuild
        pendingKeyViewLoopRebuild = false
        if needsRebuild {
            onKeyViewLoopNeedsRebuild?()
        }
        if hadFocusInOverlay && errorOverlay.isHidden {
            focusTable()
        }
    }

    var errorOverlayForTesting: DirectoryErrorOverlayView { errorOverlay }
    var tableForTesting: NSTableView { table }
    var scrollViewForTesting: NSScrollView { scrollView }
    var resizeHandleForTesting: MillerColumnResizeHandleView { resizeHandle }
    var resizeHandleFrameForTesting: NSRect { resizeHandle.frame }
    var rightHairlineFrameForTesting: NSRect { rightHairline.frame }

    func notifyResizeHandleValueChanged() {
        NSAccessibility.post(element: resizeHandle, notification: .valueChanged)
    }

    var preferredScrollerStyleProvider: () -> NSScroller.Style = {
        NSScroller.preferredScrollerStyle
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if !scrollView.isHidden,
            (scrollView.scrollerStyle == .legacy || preferredScrollerStyleProvider() == .legacy),
            let scroller = scrollView.verticalScroller,
            !scroller.isHidden,
            scroller.alphaValue > 0.01
        {
            let localPoint = convert(point, from: superview)
            let scrollerRect = convert(scroller.bounds, from: scroller)
            if scrollerRect.contains(localPoint) {
                return scroller
            }
        }
        return super.hitTest(point)
    }

    func triggerRetryForTesting() {
        errorOverlay.retryButton.performClick(nil)
    }

    override func layout() {
        super.layout()
        let bottomSafeInset: CGFloat = 6
        let scrollW = max(10, bounds.width - 1)
        scrollView.frame = NSRect(x: 0, y: bottomSafeInset, width: scrollW, height: max(0, bounds.height - bottomSafeInset))
        scrollView.layoutSubtreeIfNeeded()
        bottomFadeScrim.frame = NSRect(x: 0, y: bottomSafeInset, width: scrollW, height: min(12, scrollView.frame.height))
        errorOverlay.frame = NSRect(x: 0, y: 0, width: scrollW, height: bounds.height)
        rightHairline.frame = NSRect(x: bounds.width - 0.5, y: 0, width: 0.5, height: bounds.height)
        let hitW = min(MillerColumnResizeHandleView.hitWidth, bounds.width)
        resizeHandle.frame = NSRect(x: max(0, bounds.width - hitW), y: 0, width: hitW, height: bounds.height)
        let colW = max(80, floor(scrollView.contentSize.width))
        if let col = table.tableColumns.first {
            col.minWidth = 40
            col.width = colW
        }
        table.setFrameSize(NSSize(width: colW, height: max(table.frame.height, scrollView.contentSize.height)))
        bottomFadeScrim.refreshVisibility()
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        bottomFadeScrim.baseColor = theme.canvasBackground
        scrollView.applyThemeToScrollers()
        rightHairline.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.1 : 0.75)
        resizeHandle.needsDisplay = true
        invalidateIdealWidthCache()
        table.rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        table.reloadData()
        refreshRowHighlights()
        updateColumnDropBorder(force: true)
        bottomFadeScrim.refreshVisibility()
        errorOverlay.applyTheme()
    }

    func focusTable() {
        if !errorOverlay.isHidden {
            errorOverlay.focusPrimaryAction()
            return
        }
        window?.makeFirstResponder(table)
        refreshRowHighlights()
    }

    func forwardKeyDown(_ event: NSEvent) {
        table.keyDown(with: event)
    }

    func replaceEntries(
        _ newEntries: [FileEntry],
        selecting url: URL?,
        sortKey: SortKey,
        ascending: Bool,
        groupBy: GroupByKey,
        folderPlacement: FolderPlacement,
        scrollToSelection: Bool = true,
        clearLoadError: Bool = true
    ) {
        if clearLoadError && (loadError != nil || !errorOverlay.isHidden) {
            setLoadError(nil)
        } else if clearLoadError {
            loadError = nil
            scrollView.isHidden = false
        }
        self.sortKey = sortKey
        self.sortAscending = ascending
        self.groupBy = groupBy
        self.folderPlacement = folderPlacement
        rebuildDisplayRows(with: newEntries)
        isSuppressingSelectCallback = true
        table.reloadData()
        if let url {
            let targetPath = url.standardizedFileURL.path
            if let idx = displayRows.firstIndex(where: { row in
                guard case .entry(let e) = row else { return false }
                return e.url.standardizedFileURL.path == targetPath
            }) {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                if scrollToSelection {
                    table.scrollRowToVisible(idx)
                }
            }
        }
        isSuppressingSelectCallback = false
        refreshRowHighlights()
    }

    func resortAndRegroup(
        by sortKey: SortKey,
        ascending: Bool,
        groupBy: GroupByKey,
        folderPlacement: FolderPlacement
    ) {
        let selURL = selectedEntry?.url
        let sorted = FileService.sortEntries(entries, by: sortKey, ascending: ascending, folderPlacement: folderPlacement)
        replaceEntries(
            sorted,
            selecting: selURL,
            sortKey: sortKey,
            ascending: ascending,
            groupBy: groupBy,
            folderPlacement: folderPlacement
        )
    }

    var activeRenameFieldForTesting: InlineRenameOverlayField? { activeRenameField }

    func startInlineRename(
        showFormatPicker: Bool = false,
        onFormatBarStart: ((NSView, String, @escaping (NewFileFormatPreset) -> Void) -> Void)? = nil,
        onFormatCycle: ((Int) -> Bool)? = nil,
        onTextChanged: ((String) -> Void)? = nil,
        onEnded: (() -> Void)? = nil,
        onCommit: @escaping (FileEntry, String) -> Void
    ) -> Bool {
        if activeRenameField != nil {
            activeRenameField?.removeFromSuperview()
            activeRenameField = nil
            onEnded?()
        }
        let row = table.selectedRow
        guard row >= 0, let entry = entryAtRow(row), !entry.isRemote else { return false }
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        let rowRect = table.rect(ofRow: row)
        let fieldRect = NSRect(
            x: 30,
            y: rowRect.minY + 2,
            width: max(60, rowRect.width - 38),
            height: max(19, rowRect.height - 4)
        )
        let field = InlineRenameOverlayField(frame: fieldRect)
        table.addSubview(field)
        activeRenameField = field
        field.onTextChanged = { text in
            onTextChanged?(text)
        }
        field.begin(entry: entry, multiLineCentered: false, font: DesignTokens.fontBody(12.5)) { [weak self, weak field] newName in
            field?.removeFromSuperview()
            if self?.activeRenameField === field {
                self?.activeRenameField = nil
            }
            onEnded?()
            if let tv = self?.table {
                self?.window?.makeFirstResponder(tv)
            }
            if let newName {
                onCommit(entry, newName)
            }
        }
        if showFormatPicker && !entry.isDirectory {
            field.onFormatCycle = { delta in
                onFormatCycle?(delta) ?? false
            }
            onFormatBarStart?(field, entry.name) { [weak field] preset in
                field?.applyFormatPreset(preset)
            }
        }
        return true
    }

    func select(url: URL) {
        select(urls: [url])
    }

    func select(urls: Set<URL>, scrollToSelection: Bool = true) {
        layoutSubtreeIfNeeded()
        let keys = Set(urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
        var idxSet = IndexSet()
        for (idx, row) in displayRows.enumerated() {
            guard case .entry(let e) = row else { continue }
            let key = e.url.isFileURL ? e.url.standardizedFileURL.path : e.url.absoluteString
            if keys.contains(key) {
                idxSet.insert(idx)
            }
        }
        guard !idxSet.isEmpty else { return }
        let alreadyExact = (table.selectedRowIndexes == idxSet)
        let refreshCountBefore = highlightRefreshCount
        table.selectRowIndexes(idxSet, byExtendingSelection: false)
        if let first = idxSet.first {
            if scrollToSelection {
                table.scrollRowToVisible(first)
            }
            if idxSet.count == 1 {
                table.marqueeController.noteSingleRowSelection(first)
            }
        }
        if alreadyExact {
            onSelectionChanged?(selectedEntries, depth)
        }
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
    }

    func selectAllEntries() {
        var idxSet = IndexSet()
        for (row, item) in displayRows.enumerated() {
            if case .entry = item { idxSet.insert(row) }
        }
        let refreshCountBefore = highlightRefreshCount
        table.selectRowIndexes(idxSet, byExtendingSelection: false)
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
    }

    func deselectAllEntries() {
        let wasEmpty = table.selectedRowIndexes.isEmpty
        let refreshCountBefore = highlightRefreshCount
        table.deselectAll(nil)
        table.marqueeController.resetAnchor()
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
        if wasEmpty {
            onSelectionChanged?([], depth)
        }
    }

    func invertSelection() {
        let current = table.selectedRowIndexes
        var next = IndexSet()
        for (row, item) in displayRows.enumerated() {
            if case .entry = item, !current.contains(row) {
                next.insert(row)
            }
        }
        let refreshCountBefore = highlightRefreshCount
        table.selectRowIndexes(next, byExtendingSelection: false)
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
    }

    func selectSameType() {
        let sel = selectedEntries
        guard !sel.isEmpty else { return }
        let wantDirs = sel.contains(where: \.isDirectory)
        let targetExts = Set(sel.filter { !$0.isDirectory }.map(\.fileExtension))
        var next = IndexSet()
        for (row, item) in displayRows.enumerated() {
            guard case .entry(let e) = item else { continue }
            if (e.isDirectory && wantDirs) || (!e.isDirectory && targetExts.contains(e.fileExtension)) {
                next.insert(row)
            }
        }
        let refreshCountBefore = highlightRefreshCount
        table.selectRowIndexes(next, byExtendingSelection: false)
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
    }

    func simulateClickSelection(row: Int, modifiers: NSEvent.ModifierFlags) {
        table.marqueeController.applyClickSelection(in: table, row: row, modifiers: modifiers)
    }

    func simulateMarqueeSelection(from startPoint: NSPoint, to currentPoint: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        table.marqueeController.applyMarqueeSelection(
            in: table,
            from: startPoint,
            to: currentPoint,
            baseSelection: table.selectedRowIndexes,
            modifiers: modifiers
        )
    }

    private func updateColumnDropBorder(force: Bool = false) {
        guard force || dropHighlightColumn != lastBorderDropHighlightColumn else { return }
        lastBorderDropHighlightColumn = dropHighlightColumn
        if dropHighlightColumn {
            layer?.borderWidth = 2
            layer?.borderColor = AppState.shared.resolvedTheme.accent.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }

    func refreshRowHighlights() {
        highlightRefreshCount += 1
        let rowCount = table.numberOfRows
        let currentSelectedRows = table.selectedRowIndexes
        var rowsToRefresh = IndexSet()
        if rowCount > 0 {
            let visibleRange = table.rows(in: table.visibleRect)
            let startRow = max(0, visibleRange.location)
            let endRow = min(rowCount, visibleRange.location + visibleRange.length)
            if startRow < endRow {
                rowsToRefresh.insert(integersIn: startRow..<endRow)
            }
        }
        rowsToRefresh.formUnion(lastHighlightedSelectedRows)
        rowsToRefresh.formUnion(currentSelectedRows)
        if let prevDrop = lastHighlightedDropRow {
            rowsToRefresh.insert(prevDrop)
        }
        if let curDrop = dropHighlightRow {
            rowsToRefresh.insert(curDrop)
        }
        if let prevSpring = lastHighlightedSpringLoadingRow {
            rowsToRefresh.insert(prevSpring)
        }
        if let curSpring = springLoadingBridge.target {
            rowsToRefresh.insert(curSpring)
        }

        let hasCutPaths = !cutPaths.isEmpty
        var refreshedCount = 0
        for r in rowsToRefresh {
            guard r >= 0, r < rowCount, case .entry(let entry) = displayRows[safe: r] else { continue }
            refreshedCount += 1
            let selected = currentSelectedRows.contains(r)
            let springHighlight: NSSpringLoadingHighlight =
                (springLoadingBridge.target == r) ? springLoadingBridge.highlight : .none
            if let rv = table.rowView(atRow: r, makeIfNecessary: false) as? FileListRowView {
                // 活跃列使用强高亮，祖先选中列使用次级持久胶囊高亮
                rv.isRowFocused = isActiveColumn
                rv.isSelected = selected
                rv.springLoadingHighlight = springHighlight
                rv.needsDisplay = true
            }
            if let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? MillerCellView {
                let isCut = hasCutPaths && cutPaths.contains(entry.url.standardizedFileURL.path)
                cell.updateHighlightState(
                    selected: selected,
                    isActiveColumn: isActiveColumn,
                    isDropTarget: dropHighlightRow == r || springHighlight != .none,
                    isSpringLoadingEmphasized: springHighlight == .emphasized,
                    isCut: isCut
                )
            }
        }
        lastHighlightedSelectedRows = currentSelectedRows
        lastHighlightedDropRow = dropHighlightRow
        lastHighlightedSpringLoadingRow = springLoadingBridge.target
        lastRefreshedRowCount = refreshedCount
        updateColumnDropBorder()
    }

    func cellHighlightSnapshotForTesting(at row: Int) -> (backgroundColor: NSColor, borderWidth: CGFloat)? {
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? MillerCellView else {
            return nil
        }
        return cell.highlightSnapshot
    }

    func validateDropForTesting(
        info: NSDraggingInfo,
        row: Int,
        operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        tableView(table, validateDrop: info, proposedRow: row, proposedDropOperation: operation)
    }

    func clearDropHighlightsForTesting() {
        clearDropHighlights()
    }

    private func clearDropHighlights() {
        let hadSpring = springLoadingBridge.target != nil || springLoadingBridge.highlight != .none
        springLoadingBridge.exit()
        if dropHighlightRow != nil || dropHighlightColumn || hadSpring {
            dropHighlightRow = nil
            dropHighlightColumn = false
            refreshRowHighlights()
        }
    }

    private func springLoadingTargetRow(for draggingInfo: NSDraggingInfo) -> Int? {
        let pt = table.convert(draggingInfo.draggingLocation, from: nil)
        let row = table.row(at: pt)
        guard row >= 0,
            let entry = entryAtRow(row),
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
            return row
        }
        let promises = FileDragDrop.filePromiseReceivers(from: draggingInfo)
        return promises.isEmpty ? nil : row
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let charsLower = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch event.keyCode {
        case 124 where mods.isEmpty:  // Right arrow
            onStepRight?(depth)
            return true
        case 123 where mods.isEmpty:  // Left arrow
            onStepLeft?(depth)
            return true
        case 49 where mods.isEmpty:  // Space
            onQuickLook?()
            return true
        case 36 where mods.isEmpty:  // Return
            let selCount = selectedEntries.count
            if selCount > 1 {
                onRequestBatchRename?()
                return true
            } else if selCount == 1 {
                onRenameRequested?()
                return true
            }
        case 53 where mods.isEmpty:  // Esc
            if AppState.shared.clipboardService.cancelCut() {
                onCancelOrClearSelection?()
                return true
            }
            if !selectedEntries.isEmpty {
                deselectAllEntries()
                onCancelOrClearSelection?()
                return true
            }
        case 115 where mods.isEmpty:  // Home
            if let firstRow = displayRows.firstIndex(where: {
                if case .entry = $0 { return true }; return false
            }) {
                table.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
                table.scrollRowToVisible(firstRow)
                refreshRowHighlights()
                return true
            }
        case 119 where mods.isEmpty:  // End
            if let lastRow = displayRows.lastIndex(where: {
                if case .entry = $0 { return true }; return false
            }) {
                table.selectRowIndexes(IndexSet(integer: lastRow), byExtendingSelection: false)
                table.scrollRowToVisible(lastRow)
                refreshRowHighlights()
                return true
            }
        case 125 where mods.contains(.command):  // Cmd+Down
            let sel = selectedEntries
            if !sel.isEmpty {
                if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onDoubleClick?(first) }
                return true
            }
        case 126 where mods.contains(.command):  // Cmd+Up
            onGoUp?()
            return true
        case 51 where mods.contains(.command):  // Cmd+Delete
            if mods.contains(.option) {
                NSApp.sendAction(NSSelectorFromString("deleteDirectly"), to: nil, from: nil)
            } else {
                onDeleteRequested?()
            }
            return true
        case 44 where mods.isEmpty:  // '/'
            onRequestQuickFilter?()
            return true
        default:
            if mods == .command && charsLower == "o" {
                let sel = selectedEntries
                if !sel.isEmpty {
                    if let handler = onOpenSelectedEntries { handler(sel) } else if let first = sel.first { onDoubleClick?(first) }
                    return true
                }
            }
        }
        guard let character = TypeAheadMatcher.extractCharacter(from: event) else {
            return false
        }
        let selectedRow = table.selectedRow
        let curIdx: Int? =
            selectedRow >= 0 && selectedRow < rowToEntryIndex.count
            ? rowToEntryIndex[selectedRow]
            : nil
        if let matched = typeAheadMatcher.feed(character: character, entries: entries, currentIndex: curIdx),
            let rowIdx = entryRowIndices[safe: matched]
        {
            table.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            table.scrollRowToVisible(rowIdx)
            refreshRowHighlights()
            return true
        }
        return false
    }

    @objc private func actDouble() {
        if let entry = selectedEntry {
            onDoubleClick?(entry)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { displayRows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .groupHeader = displayRows[safe: row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .groupHeader = displayRows[safe: row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .groupHeader = displayRows[safe: row] {
            let base: CGFloat = typographyTier == .standard ? 24 : 22
            let s = DesignTokens.activeTextScale
            return s <= 1.0 ? base : ceil(base * s)
        }
        return AppState.shared.settings.density.scaledListRowHeight(for: typographyTier)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .groupHeader = displayRows[safe: row] {
            return Reuse.row(tableView, MillerGroupRowView.self)
        }
        return nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .groupHeader(let title, let count, _) = displayRows[safe: row] {
            let cell = Reuse.cell(tableView, FileGroupHeaderView.self)
            cell.configure(title: title, count: count, typographyTier: typographyTier, horizontalInsets: .list)
            return cell
        }
        guard let entry = entryAtRow(row) else { return nil }
        let cell = Reuse.cell(tableView, MillerCellView.self)
        let isCut = !cutPaths.isEmpty && cutPaths.contains(entry.url.standardizedFileURL.path)
        cell.configure(
            entry: entry, selected: tableView.isRowSelected(row), isActiveColumn: isActiveColumn, isDropTarget: dropHighlightRow == row, isCut: isCut,
            typographyTier: typographyTier)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let refreshCountBefore = highlightRefreshCount
        onFocused?(depth)
        if highlightRefreshCount == refreshCountBefore {
            refreshRowHighlights()
        }
        guard !isSuppressingSelectCallback else { return }
        onSelectionChanged?(selectedEntries, depth)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let entry = entryAtRow(row) else { return nil }
        return FileDragDrop.pasteboardWriter(for: entry)
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        let hovered = (dropOperation == .on) ? entryAtRow(row) : nil
        let result = FileDragDrop.validateDrop(
            info: info,
            hoveredEntry: hovered,
            fallbackDirectory: directoryURL,
            allowPromises: true,
            allowWritableArchive: true
        )
        guard !result.operation.isEmpty else {
            clearDropHighlights()
            return []
        }
        if !result.targetsHoveredEntry { tableView.setDropRow(-1, dropOperation: .on) }
        let highlightRow: Int? = result.targetsHoveredEntry ? row : nil
        let highlightCol = !result.targetsHoveredEntry
        if dropHighlightRow != highlightRow || dropHighlightColumn != highlightCol {
            dropHighlightRow = highlightRow
            dropHighlightColumn = highlightCol
            refreshRowHighlights()
        }
        return result.operation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        defer { clearDropHighlights() }
        let hovered = (dropOperation == .on) ? entryAtRow(row) : nil
        return FileDragDrop.acceptDrop(
            info: info,
            hoveredEntry: hovered,
            fallbackDirectory: directoryURL,
            allowPromises: true,
            allowWritableArchive: true,
            onDropURLs: onDropURLs
        )
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        clearDropHighlights()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        onFocused?(depth)
        let clicked = table.clickedRow
        if clicked >= 0 && entryAtRow(clicked) != nil {
            if !table.selectedRowIndexes.contains(clicked) {
                isSuppressingSelectCallback = true
                table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                isSuppressingSelectCallback = false
                refreshRowHighlights()
            }
        } else {
            isSuppressingSelectCallback = true
            table.deselectAll(nil)
            isSuppressingSelectCallback = false
            refreshRowHighlights()
        }
        let targets = selectedEntries
        menu.removeAllItems()
        activeStripMenuController = nil
        if let built = onContextMenuRequested?(targets) {
            activeStripMenuController = FileContextMenu.transferItems(from: built, to: menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        activeStripMenuController?.menuWillOpen(menu)
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        activeStripMenuController?.menu(menu, willHighlight: item)
    }

    func menuDidClose(_ menu: NSMenu) {
        activeStripMenuController?.menuDidClose(menu)
        activeStripMenuController = nil
    }
}

@MainActor
final class MillerCellView: NSTableCellView {
    private let pillBg = BackgroundView(frame: .zero)
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let folderNoteBadgeView = GotooCenteredSymbolView(
        symbol: "note.text",
        pointSize: 9.5,
        weight: .medium
    )
    private let tagBadge = GotooStatusBadge(frame: .zero)
    private let chevronView = NSImageView()
    private var tagBadgeWidth: CGFloat = 0
    private var isHiddenEntry: Bool = false
    private var currentTypographyTier: TypographyTier = .standard
    private var currentEntryID: String = ""
    private var folderAppearanceTask: Task<Void, Never>?
    private var folderNoteTask: Task<Void, Never>?

    var isShowingFolderNoteBadgeForTesting: Bool {
        !folderNoteBadgeView.isHidden
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeView.isHidden = true
        folderNoteBadgeView.toolTip = nil
        currentEntryID = ""
    }

    var highlightSnapshot: (backgroundColor: NSColor, borderWidth: CGFloat) {
        (pillBg.backgroundColor, pillBg.borderWidth)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pillBg.cornerRadius = DesignTokens.radiusControl
        icon.imageScaling = .scaleProportionallyUpOrDown
        let titleCell = OpticallyCenteredTextFieldCell(textCell: "")
        titleCell.lineBreakMode = .byTruncatingMiddle
        titleLabel.cell = titleCell
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.usesSingleLineMode = true
        titleLabel.maximumNumberOfLines = 1
        let noteBadgeA11y = GotooL10n.text("folderNote.badge.a11y", defaultValue: "Has folder note")
        folderNoteBadgeView.accessibilityLabel = noteBadgeA11y
        folderNoteBadgeView.setAccessibilityElement(true)
        folderNoteBadgeView.setAccessibilityRole(.image)
        folderNoteBadgeView.setAccessibilityLabel(noteBadgeA11y)
        folderNoteBadgeView.isHidden = true
        tagBadge.isHidden = true
        if let sym = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            let styled = sym.withSymbolConfiguration(cfg) ?? sym
            styled.isTemplate = true
            chevronView.image = styled
        }
        chevronView.imageScaling = .scaleProportionallyUpOrDown
        for v: NSView in [pillBg, icon, titleLabel, folderNoteBadgeView, tagBadge, chevronView] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        let rail = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        pillBg.frame = bounds.insetBy(dx: DesignTokens.listPillInset, dy: 1)
        icon.frame = NSRect(x: rail, y: round(((h - 15) / 2) * 2) / 2, width: 15, height: 15)
        let chevReserve: CGFloat = chevronView.isHidden ? 0 : 18
        chevronView.frame = NSRect(x: bounds.width - rail - 9, y: round(((h - 11) / 2) * 2) / 2, width: 9, height: 11)
        let tagReserve: CGFloat
        if !tagBadge.isHidden && tagBadgeWidth > 0 {
            let tagX = bounds.width - rail - chevReserve - tagBadgeWidth
            tagBadge.frame = NSRect(x: tagX, y: round(((h - 16) / 2) * 2) / 2, width: tagBadgeWidth, height: 16)
            tagReserve = tagBadgeWidth + 6
        } else {
            tagBadge.frame = .zero
            tagReserve = 0
        }
        let textX = rail + 22
        let textW = max(20, bounds.width - textX - rail - chevReserve - tagReserve)
        if !folderNoteBadgeView.isHidden {
            let noteW: CGFloat = 12
            let noteGap: CGFloat = 4
            let maxTitleW = max(20, textW - noteW - noteGap)
            let fittedW = ceil(titleLabel.sizeThatFits(NSSize(width: 10_000, height: h)).width)
            let clampedW = min(maxTitleW, max(20, fittedW))
            titleLabel.frame = NSRect(x: textX, y: 0, width: clampedW, height: h)
            folderNoteBadgeView.frame = NSRect(x: textX + clampedW + noteGap, y: 0, width: noteW, height: h)
        } else {
            titleLabel.frame = NSRect(x: textX, y: 0, width: textW, height: h)
            folderNoteBadgeView.frame = .zero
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
        entry: FileEntry, selected: Bool, isActiveColumn: Bool, isDropTarget: Bool = false, isCut: Bool = false, typographyTier: TypographyTier = .standard
    ) {
        folderAppearanceTask?.cancel()
        folderAppearanceTask = nil
        folderNoteTask?.cancel()
        folderNoteTask = nil
        folderNoteBadgeView.isHidden = true
        folderNoteBadgeView.toolTip = nil
        currentEntryID = entry.id
        let targetID = entry.id
        currentTypographyTier = typographyTier
        isHiddenEntry = entry.isHidden
        icon.image = ThumbnailService.shared.immediateIcon(for: entry, size: 15)
        if FolderAppearanceService.isLocalFolderCandidate(entry) {
            let automaticEnabled = AppState.shared.settings.automaticFolderSymbolsEnabled
            folderAppearanceTask = Task { @MainActor [weak self] in
                guard let appearance = await FolderAppearanceService.shared.appearance(for: entry, automaticEnabled: automaticEnabled) else {
                    return
                }
                guard !Task.isCancelled, let self, self.currentEntryID == targetID else { return }
                self.icon.image = ThumbnailService.shared.folderIcon(for: entry, size: 15, appearance: appearance)
            }
        }
        if FolderNoteBadgeCache.isEligible(entry: entry) {
            let theme = AppState.shared.resolvedTheme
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
        let displayName = entry.displayName(showExtension: AppState.shared.settings.showFileExtensions)
        titleLabel.stringValue = displayName
        titleLabel.toolTip = displayName
        if let shortTag = entry.tagNames.first(where: { !FileService.isStandardColorOnlyTag($0) }) {
            let tint = FileService.finderTagColor(for: shortTag, in: entry)
            tagBadge.configure(text: shortTag, tint: tint)
            let tw = (shortTag as NSString).size(withAttributes: [.font: DesignTokens.fontMicro(10)]).width
            tagBadgeWidth = min(68, max(28, ceil(tw) + 10))
            tagBadge.isHidden = false
        } else {
            tagBadge.configure(text: "", tint: .secondaryLabelColor)
            tagBadgeWidth = 0
            tagBadge.isHidden = true
        }
        chevronView.isHidden = !entry.isDirectory
        updateHighlightState(selected: selected, isActiveColumn: isActiveColumn, isDropTarget: isDropTarget, isCut: isCut)
        needsLayout = true
    }

    func updateHighlightState(
        selected: Bool,
        isActiveColumn: Bool,
        isDropTarget: Bool = false,
        isSpringLoadingEmphasized: Bool = false,
        isCut: Bool = false
    ) {
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: currentTypographyTier)
        if isSpringLoadingEmphasized {
            pillBg.backgroundColor = theme.accent.withAlphaComponent(0.26)
            pillBg.borderWidth = 2.0
            pillBg.borderColor = theme.accent
        } else if isDropTarget {
            pillBg.backgroundColor = theme.accent.withAlphaComponent(0.14)
            pillBg.borderWidth = 1.5
            pillBg.borderColor = theme.accent
        } else {
            pillBg.backgroundColor = selected ? (isActiveColumn ? theme.rowSelected : theme.rowSelectedUnfocused) : .clear
            pillBg.borderWidth = 0
            pillBg.borderColor = .clear
        }
        titleLabel.font = selected ? DesignTokens.fontMedium(scale.sidebarItemSize) : scale.sidebarItemFont
        titleLabel.textColor = theme.inkPrimary
        chevronView.contentTintColor = selected ? theme.accent : theme.inkTertiary
        alphaValue = isCut ? 0.42 : (isHiddenEntry ? 0.54 : 1.0)
    }

    func isPointInBlankArea(_ pointInCell: NSPoint) -> Bool {
        let fitW = ceil(titleLabel.sizeThatFits(NSSize(width: 10_000, height: 24)).width)
        let titleMaxX = min(titleLabel.frame.maxX, titleLabel.frame.minX + min(titleLabel.frame.width, fitW) + 8)
        let contentMaxX = folderNoteBadgeView.isHidden ? titleMaxX : max(titleMaxX, folderNoteBadgeView.frame.maxX + 4)
        return pointInCell.x < icon.frame.minX || pointInCell.x > contentMaxX
    }
}

@MainActor
private final class MillerGroupRowView: NSTableRowView {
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

@MainActor
internal final class MillerColumnResizeHandleView: GotooFocusableView {
    private enum ResizeMenuAction {
        case step(CGFloat)
        case autoFitColumn
        case autoFitAllColumns
    }

    static let hitWidth: CGFloat = DesignTokens.minPointerTarget
    static let keyboardStepWidth: CGFloat = 24
    static let keyboardShiftStepWidth: CGFloat = 48
    static let accessibilityStepWidth: CGFloat = 24
    static let dragActivationThreshold: CGFloat = 3

    var currentWidthProvider: (() -> CGFloat)?
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((CGFloat, Bool) -> Void)?
    var onDragEnded: (() -> Void)?
    var onDoubleClick: ((Bool) -> Void)?
    var onStepResize: ((CGFloat, Bool) -> Void)?
    var onAccessibilityStep: ((CGFloat) -> Void)?
    var onAutoFit: ((Bool) -> Void)?
    var onMenuPresentationRequested: ((NSMenu, NSPoint) -> Void)?
    var singleClickMenuDelay: TimeInterval = min(0.35, max(0.15, NSEvent.doubleClickInterval))

    private var trackingArea: NSTrackingArea?
    private var isDragging = false
    private var didExceedDragThreshold = false
    private var mouseDownClickCount = 0
    private var dragStartWindowPoint: NSPoint = .zero
    private var pendingSingleClickMenuTask: Task<Void, Never>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityOrientation(.vertical)
        setAccessibilityLabel(
            GotooL10n.text("columns.resizeHandle.accessibilityLabel", defaultValue: "Resize column")
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            pendingSingleClickMenuTask?.cancel()
            pendingSingleClickMenuTask = nil
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? {
        GotooL10n.text("columns.resizeHandle.accessibilityLabel", defaultValue: "Resize column")
    }
    override func accessibilityHelp() -> String? {
        GotooL10n.text(
            "columns.resizeHandle.accessibilityHelp",
            defaultValue: "Use Left or Right Arrow to resize column, Return or Space to auto-fit, or Down Arrow for resize options"
        )
    }
    override func accessibilityValue() -> Any? {
        let width = currentWidthProvider?() ?? superview?.bounds.width ?? FileColumnsView.minColumnWidth
        return Int(width.rounded())
    }
    override func accessibilityMinValue() -> Any? {
        Int(FileColumnsView.minColumnWidth.rounded())
    }
    override func accessibilityMaxValue() -> Any? {
        Int(FileColumnsView.maxColumnWidth.rounded())
    }

    override func accessibilityPerformIncrement() -> Bool {
        onAccessibilityStep?(Self.accessibilityStepWidth)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        onAccessibilityStep?(-Self.accessibilityStepWidth)
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        onAutoFit?(false)
        return true
    }

    func resizeActionMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let currentWidth = currentWidthProvider?() ?? superview?.bounds.width ?? FileColumnsView.minColumnWidth

        let widenItem = NSMenuItem(
            title: GotooL10n.text("columns.resizeHandle.menu.widen", defaultValue: "Widen Column (+24 pt)"),
            action: #selector(handleResizeMenuAction(_:)),
            keyEquivalent: ""
        )
        widenItem.target = self
        widenItem.representedObject = ResizeMenuAction.step(Self.keyboardStepWidth)
        widenItem.toolTip = GotooL10n.text(
            "columns.resizeHandle.menu.widenTooltip",
            defaultValue: "Increase column width by 24 pt (→)"
        )
        widenItem.isEnabled = currentWidth < FileColumnsView.maxColumnWidth
        menu.addItem(widenItem)

        let narrowItem = NSMenuItem(
            title: GotooL10n.text("columns.resizeHandle.menu.narrow", defaultValue: "Narrow Column (-24 pt)"),
            action: #selector(handleResizeMenuAction(_:)),
            keyEquivalent: ""
        )
        narrowItem.target = self
        narrowItem.representedObject = ResizeMenuAction.step(-Self.keyboardStepWidth)
        narrowItem.toolTip = GotooL10n.text(
            "columns.resizeHandle.menu.narrowTooltip",
            defaultValue: "Decrease column width by 24 pt (←)"
        )
        narrowItem.isEnabled = currentWidth > FileColumnsView.minColumnWidth
        menu.addItem(narrowItem)

        menu.addItem(.separator())

        let autoFitItem = NSMenuItem(
            title: GotooL10n.text("columns.resizeHandle.menu.autoFitColumn", defaultValue: "Auto-Fit Column"),
            action: #selector(handleResizeMenuAction(_:)),
            keyEquivalent: ""
        )
        autoFitItem.target = self
        autoFitItem.representedObject = ResizeMenuAction.autoFitColumn
        autoFitItem.toolTip = GotooL10n.text(
            "columns.resizeHandle.menu.autoFitColumnTooltip",
            defaultValue: "Reset this column to its ideal width (Return / Space)"
        )
        menu.addItem(autoFitItem)

        let autoFitAllItem = NSMenuItem(
            title: GotooL10n.text("columns.resizeHandle.menu.autoFitAll", defaultValue: "Auto-Fit All Columns"),
            action: #selector(handleResizeMenuAction(_:)),
            keyEquivalent: ""
        )
        autoFitAllItem.target = self
        autoFitAllItem.representedObject = ResizeMenuAction.autoFitAllColumns
        autoFitAllItem.toolTip = GotooL10n.text(
            "columns.resizeHandle.menu.autoFitAllTooltip",
            defaultValue: "Reset all columns to their ideal widths"
        )
        menu.addItem(autoFitAllItem)

        return menu
    }

    @objc private func handleResizeMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? ResizeMenuAction else { return }
        switch action {
        case .step(let delta):
            onStepResize?(delta, false)
        case .autoFitColumn:
            onAutoFit?(false)
        case .autoFitAllColumns:
            onAutoFit?(true)
        }
    }

    private func presentResizeMenu(at point: NSPoint) {
        let menu = resizeActionMenu()
        if let onMenuPresentationRequested {
            onMenuPresentationRequested(menu, point)
        } else {
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pendingSingleClickMenuTask?.cancel()
        pendingSingleClickMenuTask = nil
        return resizeActionMenu()
    }

    override func keyDown(with event: NSEvent) {
        let disallowed = event.modifierFlags.intersection([.command, .control])
        if disallowed.isEmpty && (event.keyCode == 123 || event.keyCode == 124) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? Self.keyboardShiftStepWidth : Self.keyboardStepWidth
            let delta: CGFloat = (event.keyCode == 124) ? step : -step
            let optionPressed = event.modifierFlags.contains(.option)
            onStepResize?(delta, optionPressed)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onAutoFit?(false)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        presentResizeMenu(at: NSPoint(x: bounds.midX, y: bounds.midY))
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if bounds.width > 0, bounds.height > 0 {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        NSCursor.resizeLeftRight.set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if !isDragging {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        pendingSingleClickMenuTask?.cancel()
        pendingSingleClickMenuTask = nil
        if event.clickCount >= 2 {
            isDragging = false
            didExceedDragThreshold = false
            mouseDownClickCount = 0
            onDoubleClick?(event.modifierFlags.contains(.option))
            return
        }
        isDragging = true
        didExceedDragThreshold = false
        mouseDownClickCount = event.clickCount
        dragStartWindowPoint = event.locationInWindow
        NSCursor.resizeLeftRight.set()
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        NSCursor.resizeLeftRight.set()
        let deltaX = event.locationInWindow.x - dragStartWindowPoint.x
        let deltaY = event.locationInWindow.y - dragStartWindowPoint.y
        if hypot(deltaX, deltaY) >= Self.dragActivationThreshold {
            didExceedDragThreshold = true
            pendingSingleClickMenuTask?.cancel()
            pendingSingleClickMenuTask = nil
        }
        if didExceedDragThreshold {
            onDragChanged?(deltaX, event.modifierFlags.contains(.option))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        onDragEnded?()
        let distance = hypot(
            event.locationInWindow.x - dragStartWindowPoint.x,
            event.locationInWindow.y - dragStartWindowPoint.y
        )
        let shouldShowMenu =
            mouseDownClickCount == 1
            && event.clickCount == 1
            && !didExceedDragThreshold
            && distance < Self.dragActivationThreshold
        didExceedDragThreshold = false
        mouseDownClickCount = 0
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            NSCursor.resizeLeftRight.set()
            if shouldShowMenu {
                let delay = singleClickMenuDelay
                if delay <= 0 {
                    presentResizeMenu(at: local)
                } else {
                    pendingSingleClickMenuTask?.cancel()
                    pendingSingleClickMenuTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(delay))
                        guard !Task.isCancelled, let self, self.window != nil else { return }
                        self.pendingSingleClickMenuTask = nil
                        self.presentResizeMenu(at: local)
                    }
                }
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isKeyboardFocused else { return }
        let theme = AppState.shared.resolvedTheme
        let indicatorWidth: CGFloat = 1.5
        let indicatorRect = NSRect(
            x: max(0, bounds.maxX - indicatorWidth),
            y: 1,
            width: indicatorWidth,
            height: max(0, bounds.height - 2)
        )
        guard indicatorRect.height > 1 else { return }
        let path = NSBezierPath(
            roundedRect: indicatorRect,
            xRadius: indicatorWidth / 2,
            yRadius: indicatorWidth / 2
        )
        theme.accent.setFill()
        path.fill()
    }
}

/// Inline end-column preview card rendered in `FileColumnsView` when a single file is selected.
@MainActor
public final class MillerPreviewColumnView: NSView {
    public static let defaultWidth: CGFloat = 280

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            previewSurface.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }

    public var onNavigationKeyDown: ((NSEvent) -> Bool)? {
        didSet {
            previewSurface.onNavigationKeyDown = onNavigationKeyDown
        }
    }

    public private(set) var currentEntry: FileEntry?

    internal var previewSurfaceForTesting: InlineQuickLookSurface { previewSurface }
    internal var displayedFilenameForTesting: String { titleLabel.stringValue }
    internal var displayedKindForTesting: String { kindValueLabel.stringValue }
    internal var displayedSizeForTesting: String { sizeValueLabel.stringValue }
    internal var displayedModifiedForTesting: String { modifiedValueLabel.stringValue }
    internal var displayedDimensionsForTesting: String? { dimsKeyLabel.isHidden ? nil : dimsValueLabel.stringValue }

    private let previewContainer = BackgroundView(frame: .zero)
    private let previewSurface = InlineQuickLookSurface(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let divider = HairlineView(frame: .zero)

    private let kindKeyLabel = NSTextField(
        labelWithString: GotooL10n.text("columns.preview.meta.kind", defaultValue: "Kind")
    )
    private let kindValueLabel = NSTextField(labelWithString: "—")
    private let sizeKeyLabel = NSTextField(
        labelWithString: GotooL10n.text("columns.preview.meta.size", defaultValue: "Size")
    )
    private let sizeValueLabel = NSTextField(labelWithString: "—")
    private let modifiedKeyLabel = NSTextField(
        labelWithString: GotooL10n.text("columns.preview.meta.modified", defaultValue: "Modified")
    )
    private let modifiedValueLabel = NSTextField(labelWithString: "—")
    private let dimsKeyLabel = NSTextField(
        labelWithString: GotooL10n.text("columns.preview.meta.dimensions", defaultValue: "Dimensions")
    )
    private let dimsValueLabel = NSTextField(labelWithString: "—")

    private var typographyTier: TypographyTier = .standard
    private var metadataToken = UUID()
    nonisolated(unsafe) private var metadataTask: Task<Void, Never>?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        metadataTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        previewContainer.cornerRadius = DesignTokens.radiusPanel
        previewContainer.borderWidth = 0
        previewSurface.prefersHighResolutionThumbnailSize = 280
        previewSurface.showsCodeHeader = false
        previewContainer.addSubview(previewSurface)
        addSubview(previewContainer)

        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)
        addSubview(divider)

        for keyLabel in [kindKeyLabel, sizeKeyLabel, modifiedKeyLabel, dimsKeyLabel] {
            keyLabel.alignment = .left
            keyLabel.lineBreakMode = .byTruncatingTail
            addSubview(keyLabel)
        }
        for valLabel in [kindValueLabel, sizeValueLabel, modifiedValueLabel, dimsValueLabel] {
            valLabel.alignment = .right
            valLabel.lineBreakMode = .byTruncatingMiddle
            addSubview(valLabel)
        }
        dimsKeyLabel.isHidden = true
        dimsValueLabel.isHidden = true

        applyTypography()
        applyTheme()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTypography()
        needsLayout = true
    }

    private func applyTypography() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.panelTitleFont
        previewSurface.codeFont = scale.codeFont
        for keyLabel in [kindKeyLabel, sizeKeyLabel, modifiedKeyLabel, dimsKeyLabel] {
            keyLabel.font = scale.metaFont
        }
        for valLabel in [kindValueLabel, sizeValueLabel, modifiedValueLabel, dimsValueLabel] {
            valLabel.font = DesignTokens.fontMonoDigits(scale.metaFont.pointSize)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        previewContainer.backgroundColor = theme.surfaceBackground
        previewContainer.borderColor = .clear
        previewSurface.codeCardBackgroundColor = theme.surfaceBackground
        previewSurface.applyTheme()
        titleLabel.textColor = theme.inkPrimary
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        for keyLabel in [kindKeyLabel, sizeKeyLabel, modifiedKeyLabel, dimsKeyLabel] {
            keyLabel.textColor = theme.inkSecondary
        }
        for valLabel in [kindValueLabel, sizeValueLabel, modifiedValueLabel, dimsValueLabel] {
            valLabel.textColor = theme.inkPrimary
        }
    }

    public func display(entry: FileEntry) {
        metadataTask?.cancel()
        metadataTask = nil
        let token = UUID()
        metadataToken = token
        currentEntry = entry

        titleLabel.stringValue = entry.name
        titleLabel.toolTip = entry.name
        kindValueLabel.stringValue = entry.localizedKind
        sizeValueLabel.stringValue = entry.formattedSize
        modifiedValueLabel.stringValue = entry.formattedDate
        dimsKeyLabel.isHidden = true
        dimsValueLabel.isHidden = true
        dimsValueLabel.stringValue = "—"

        previewSurface.disableLiveQuickLookView = disableLiveQuickLookView
        previewSurface.display(entry: entry)
        needsLayout = true

        if entry.isImage, let localURL = InlineQuickLookSurface.resolvedLocalMaterializedURL(for: entry) {
            let entryID = entry.id
            metadataTask = Task { @MainActor [weak self] in
                let imgMeta = await Task.detached(priority: .userInitiated) {
                    ImageToolsService.metadata(for: localURL)
                }.value
                guard let self, !Task.isCancelled, self.metadataToken == token, self.currentEntry?.id == entryID else {
                    return
                }
                self.metadataTask = nil
                if let imgMeta {
                    self.dimsValueLabel.stringValue = imgMeta.formattedSummary
                    self.dimsKeyLabel.isHidden = false
                    self.dimsValueLabel.isHidden = false
                    self.needsLayout = true
                }
            }
        }
    }

    public func clear() {
        metadataTask?.cancel()
        metadataTask = nil
        metadataToken = UUID()
        currentEntry = nil
        previewSurface.clear()
        titleLabel.stringValue = ""
        titleLabel.toolTip = nil
        kindValueLabel.stringValue = "—"
        sizeValueLabel.stringValue = "—"
        modifiedValueLabel.stringValue = "—"
        dimsKeyLabel.isHidden = true
        dimsValueLabel.isHidden = true
    }

    internal func waitForPendingMetadataForTesting() async {
        if let task = metadataTask {
            await task.value
        }
    }

    public override func layout() {
        super.layout()
        let padX: CGFloat = 14
        let padTop: CGFloat = 12
        let padBottom: CGFloat = 12
        let contentW = max(60, bounds.width - padX * 2)

        let visibleRows: [(NSTextField, NSTextField)] =
            dimsKeyLabel.isHidden
            ? [
                (kindKeyLabel, kindValueLabel),
                (sizeKeyLabel, sizeValueLabel),
                (modifiedKeyLabel, modifiedValueLabel),
            ]
            : [
                (kindKeyLabel, kindValueLabel),
                (sizeKeyLabel, sizeValueLabel),
                (modifiedKeyLabel, modifiedValueLabel),
                (dimsKeyLabel, dimsValueLabel),
            ]

        let rowH: CGFloat = 18
        let rowSpacing: CGFloat = 5
        let titleH: CGFloat = 20
        let metaBlockH =
            titleH + 8 + 1 + 8 + CGFloat(visibleRows.count) * rowH + CGFloat(max(0, visibleRows.count - 1)) * rowSpacing

        let previewH = max(96, min(bounds.height - padTop - padBottom - metaBlockH - 12, floor(bounds.height * 0.56)))
        previewContainer.frame = NSRect(x: padX, y: padTop, width: contentW, height: previewH)
        previewSurface.frame = previewContainer.bounds

        var y = previewContainer.frame.maxY + 12
        titleLabel.frame = NSRect(x: padX, y: y, width: contentW, height: titleH)
        y += titleH + 8

        divider.frame = NSRect(x: padX, y: y, width: contentW, height: 0.5)
        y += 8.5

        let keyW: CGFloat = min(78, floor(contentW * 0.36))
        let valX = padX + keyW + 8
        let valW = max(40, contentW - keyW - 8)
        for (keyLbl, valLbl) in visibleRows {
            keyLbl.frame = NSRect(x: padX, y: y, width: keyW, height: rowH)
            valLbl.frame = NSRect(x: valX, y: y, width: valW, height: rowH)
            y += rowH + rowSpacing
        }
    }
}
