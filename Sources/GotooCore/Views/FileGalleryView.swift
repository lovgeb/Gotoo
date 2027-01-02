import AppKit

/// 画廊视图：上方大图预览区 + 底部横向胶片条。
@MainActor
public final class FileGalleryView: NSView, TextScaleResponsive {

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
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onFocused: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public var currentDirectory: URL? {
        didSet {
            let nextScopeKey = Self.directoryCacheScopeKey(for: currentDirectory)
            if nextScopeKey != cachedDirectoryScopeKey {
                clearFolderCountCache()
                announcementService.cancelPending(for: .fileGallery)
                cachedDirectoryScopeKey = nextScopeKey
            }
            updateDraggingSourceOperationMasks()
        }
    }
    private func updateDraggingSourceOperationMasks() {
        if FileDragDrop.isRemoteOrArchiveDirectory(currentDirectory) {
            stripCollection.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: true)
            stripCollection.setDraggingSourceOperationMask(FileDragDrop.remoteSourceOperationMask, forLocal: false)
        } else {
            stripCollection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
            stripCollection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)
        }
    }
    public var cutPaths: Set<String> = [] {
        didSet {
            if cutPaths != oldValue {
                refreshVisibleSelections()
            }
        }
    }
    private let typeAheadMatcher = TypeAheadMatcher()

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            heroSurface.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }

    private let heroContainer = BackgroundView(frame: .zero)
    private let heroSurface = InlineQuickLookSurface(frame: .zero)
    private let heroTitleLabel = NSTextField(
        labelWithString: GotooL10n.text("gallery.defaultTitle", defaultValue: "Gallery View")
    )
    private let heroMetaLabel = NSTextField(labelWithString: "")

    private let stripScroll = GotooScrollView(frame: .zero)
    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    internal var emptyStateViewForTesting: EmptyFolderView { emptyView }
    private let stripCollection = GalleryFilmstripCollectionView(frame: .zero)
    private let stripTopHairline = HairlineView(frame: .zero)
    private let stripTrailingFade = GalleryTrailingFadeView(frame: .zero)
    private let emptyView = EmptyFolderView(frame: .zero)

    private struct FolderCountCacheKey: Hashable, Sendable {
        let standardizedPath: String
        let modificationDate: Date?
        let showHiddenFiles: Bool
    }

    private static let maxFolderCountCacheEntries = 128

    private var entries: [FileEntry] = []
    private var hasLoadedOnce: Bool = false
    private var currentEmptyMessage: String?
    private var currentEmptyState: PaneEmptyState?
    private var activeIndex: Int?
    private var dropHighlightIndexPath: IndexPath?
    private var activeStripMenuController: FileContextMenu.QuickActionsMenuStripController?
    private var dropHighlightHero: Bool = false
    private weak var activeRenameField: InlineRenameOverlayField?
    nonisolated(unsafe) private var folderCountTask: Task<Void, Never>?
    private var folderCountToken = UUID()
    private var folderCountCache: [FolderCountCacheKey: Int] = [:]
    private var folderCountCacheOrder: [FolderCountCacheKey] = []
    private var cachedDirectoryScopeKey: String?
    private var cachedEntriesParentPath: String?
    public private(set) var typographyTier: TypographyTier = .standard
    private var effectiveGalleryTier: TypographyTier = .standard
    private var isUpdatingHeroSynchronously: Bool = false
    internal var heroTitleTextForTesting: String { heroTitleLabel.stringValue }
    internal var heroMetaTextForTesting: String { heroMetaLabel.stringValue }
    internal var folderCountCacheSizeForTesting: Int { folderCountCache.count }
    internal var activeRenameFieldForTesting: InlineRenameOverlayField? { activeRenameField }
    internal var heroSurfaceForTesting: InlineQuickLookSurface { heroSurface }
    internal var heroDisplayModeForTesting: InlineQuickLookSurface.DisplayMode { heroSurface.displayMode }
    internal var stripCollectionForTesting: NSCollectionView { stripCollection }
    internal var heroContainerForTesting: BackgroundView { heroContainer }
    internal var heroTitleLabelForTesting: NSTextField { heroTitleLabel }
    internal var heroMetaLabelForTesting: NSTextField { heroMetaLabel }
    internal var stripTopHairlineForTesting: HairlineView { stripTopHairline }
    internal var stripTrailingFadeForTesting: NSView { stripTrailingFade }
    internal var stripScrollForTesting: GotooScrollView { stripScroll }
    internal var stripFlowLayoutForTesting: NSCollectionViewFlowLayout? {
        stripCollection.collectionViewLayout as? NSCollectionViewFlowLayout
    }

    internal func waitForPendingFolderCountForTesting() async {
        if let task = folderCountTask {
            await task.value
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyAdaptiveTypography(height: bounds.height)
        let prevSel = stripCollection.selectionIndexPaths
        stripCollection.reloadData()
        if !prevSel.isEmpty {
            stripCollection.selectionIndexPaths = prevSel
            refreshVisibleSelections()
        }
        needsLayout = true
    }

    private func resolvedGalleryTier(for height: CGFloat) -> TypographyTier {
        if height > 20 && height < 280 {
            return .tight
        }
        return typographyTier
    }

    private func applyAdaptiveTypography(height: CGFloat) {
        let target = resolvedGalleryTier(for: height)
        effectiveGalleryTier = target
        let scale = DesignTokens.typography(for: target)
        heroTitleLabel.font = scale.heroTitleFont
        heroMetaLabel.font = scale.listMetaFont
        heroSurface.codeFont =
            (target == .standard)
            ? DesignTokens.fontMonospace(11.5)
            : scale.codeFont
    }

    private static func singleLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private func resolvedStripNameFont() -> NSFont {
        DesignTokens.fontSmall(effectiveGalleryTier == .standard ? 10.5 : 10.0)
    }

    private func resolvedStripItemSize(maxHeight: CGFloat? = nil) -> NSSize {
        let nameFont = resolvedStripNameFont()
        let nameLineH = max(DesignTokens.scaledDimension(16), Self.singleLineHeight(for: nameFont) + 4)
        let desiredH = max(86, 6 + 48 + 4 + nameLineH + 6)
        let itemH = maxHeight.map { min(desiredH, max(72, $0)) } ?? desiredH
        let itemW = DesignTokens.scaledDimension(82)
        return NSSize(width: itemW, height: itemH)
    }

    public func applyTextScale() {
        applyAdaptiveTypography(height: bounds.height)
        heroSurface.applyTextScale()
        if let flow = stripCollection.collectionViewLayout as? NSCollectionViewFlowLayout {
            let nextSize = resolvedStripItemSize()
            if flow.itemSize != nextSize {
                flow.itemSize = nextSize
            }
            flow.invalidateLayout()
        }
        let prevSel = stripCollection.selectionIndexPaths
        stripCollection.reloadData()
        if !prevSel.isEmpty {
            stripCollection.selectionIndexPaths = prevSel
            refreshVisibleSelections()
        }
        needsLayout = true
        if bounds.width > 0 && bounds.height > 0 {
            layoutSubtreeIfNeeded()
        }
    }

    public var selectedEntries: [FileEntry] {
        stripCollection.selectionIndexPaths.compactMap { entries[safe: $0.item] }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        folderCountTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel(GotooL10n.text("gallery.a11y.container", defaultValue: "Gallery View"))

        heroContainer.cornerRadius = DesignTokens.radiusPanel
        heroContainer.borderWidth = 0
        heroContainer.setAccessibilityElement(false)
        heroContainer.setAccessibilityRole(.group)
        heroContainer.setAccessibilityLabel(GotooL10n.text("gallery.a11y.heroPreview", defaultValue: "Gallery Preview"))
        heroSurface.prefersHighResolutionThumbnailSize = 320
        heroSurface.showsCodeHeader = false
        heroSurface.codeFont = DesignTokens.fontMonospace(11.5)
        heroSurface.onNavigationKeyDown = { [weak self] event in
            self?.forwardKeyDown(event)
            return true
        }
        heroSurface.onDisplayModeChanged = { [weak self] mode in
            guard let self, !self.isUpdatingHeroSynchronously else { return }
            self.announcePreviewModeUpdate(mode)
        }

        heroTitleLabel.font = DesignTokens.fontTitle(15)
        heroTitleLabel.alignment = .center
        heroTitleLabel.lineBreakMode = .byTruncatingMiddle
        heroMetaLabel.font = DesignTokens.fontMonoDigits(11.5)
        heroMetaLabel.alignment = .center

        for v: NSView in [heroSurface, heroTitleLabel, heroMetaLabel] {
            heroContainer.addSubview(v)
        }

        let flow = NSCollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.itemSize = resolvedStripItemSize()
        flow.minimumLineSpacing = 8
        flow.minimumInteritemSpacing = 8
        flow.sectionInset = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)

        stripCollection.collectionViewLayout = flow
        stripCollection.dataSource = self
        stripCollection.delegate = self
        stripCollection.isSelectable = true
        stripCollection.allowsEmptySelection = true
        stripCollection.allowsMultipleSelection = true
        stripCollection.backgroundColors = [.clear]
        stripCollection.setAccessibilityRole(.list)
        stripCollection.setAccessibilityLabel(GotooL10n.text("gallery.a11y.filmstrip", defaultValue: "Gallery Filmstrip"))
        stripCollection.register(GalleryStripItem.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("GalleryStripItem"))
        stripCollection.registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)

        stripTopHairline.setAccessibilityElement(false)
        stripTrailingFade.setAccessibilityElement(false)

        stripCollection.onDoubleClickItem = { [weak self] ip in
            guard let self, let entry = self.entries[safe: ip.item] else { return }
            self.onOpen?(entry)
        }
        stripCollection.onStep = { [weak self] delta, extending in
            self?.stepSelection(delta: delta, extending: extending)
        }
        stripCollection.onQuickLook = { [weak self] in self?.onQuickLook?() }
        stripCollection.onOpenSelected = { [weak self] in
            guard let self else { return }
            let sel = self.selectedEntries
            guard !sel.isEmpty else { return }
            if let handler = self.onOpenSelectedEntries {
                handler(sel)
            } else if let first = sel.first {
                self.onOpen?(first)
            }
        }
        stripCollection.onRenameSelected = { [weak self] in
            guard let self else { return }
            let sel = self.selectedEntries
            if sel.count > 1 {
                self.onRequestBatchRename?()
            } else if sel.count == 1 {
                self.onRenameRequested?()
            }
        }
        stripCollection.onEscapePressed = { [weak self] in
            guard let self else { return }
            if AppState.shared.clipboardService.cancelCut() {
                self.onCancelOrClearSelection?()
            } else if !self.selectedEntries.isEmpty {
                self.deselectAllEntries()
                self.onCancelOrClearSelection?()
            }
        }
        stripCollection.onJumpBoundary = { [weak self] toEnd in
            guard let self, !self.entries.isEmpty else { return }
            let targetIdx = toEnd ? (self.entries.count - 1) : 0
            let ip = IndexPath(item: targetIdx, section: 0)
            self.stripCollection.selectionIndexPaths = [ip]
            self.stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
            self.updateHero(index: targetIdx)
            self.refreshVisibleSelections()
            self.onSelectionChanged?(self.selectedEntries)
        }
        stripCollection.onTypeAhead = { [weak self] event in
            guard let self else { return false }
            guard let idx = self.typeAheadMatcher.feed(event: event, entries: self.entries, currentIndex: self.activeIndex) else {
                return false
            }
            let ip = IndexPath(item: idx, section: 0)
            self.stripCollection.selectionIndexPaths = [ip]
            self.stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
            self.updateHero(index: idx)
            self.refreshVisibleSelections()
            self.onSelectionChanged?(self.selectedEntries)
            return true
        }
        stripCollection.onGoUp = { [weak self] in self?.onGoUp?() }
        stripCollection.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        stripCollection.onRequestQuickFilter = { [weak self] in self?.onRequestQuickFilter?() }
        stripCollection.onFocused = { [weak self] in self?.onFocused?() }
        stripCollection.onSelectionDidChangeAfterMouse = { [weak self] in
            guard let self else { return }
            self.refreshVisibleSelections()
            self.onSelectionChanged?(self.selectedEntries)
        }
        stripCollection.onDropEnded = { [weak self] in self?.clearDropHighlights() }
        stripCollection.onEmptyDropValidate = { [weak self] info in
            self?.validateContainerDrop(info) ?? []
        }
        stripCollection.onEmptyDropPerform = { [weak self] info in
            self?.performContainerDrop(info) ?? false
        }

        let menu = NSMenu()
        menu.delegate = self
        stripCollection.menu = menu

        stripScroll.documentView = stripCollection
        stripScroll.hasHorizontalScroller = true
        stripScroll.hasVerticalScroller = false
        stripScroll.drawsBackground = false
        stripScroll.borderType = .noBorder

        addSubview(heroContainer)
        addSubview(stripScroll)
        addSubview(stripTopHairline)
        addSubview(stripTrailingFade)
        emptyView.isHidden = true
        emptyView.onAction = { [weak self] action in
            self?.onEmptyStateAction?(action)
        }
        addSubview(emptyView)
        applyTheme()
    }

    public override func layout() {
        super.layout()
        let nextTier = resolvedGalleryTier(for: bounds.height)
        if nextTier != effectiveGalleryTier {
            applyAdaptiveTypography(height: bounds.height)
        }
        let pad: CGFloat = 14
        let unClampedItemSize = resolvedStripItemSize()
        let desiredStripH = unClampedItemSize.height + 18
        let maxStripH = max(86, floor(min(bounds.height * 0.42, bounds.height - 120 - pad * 2)))
        let stripH = bounds.height > 0 ? min(desiredStripH, maxStripH) : desiredStripH
        stripScroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: stripH)
        stripTopHairline.frame = NSRect(x: 0, y: stripH, width: bounds.width, height: DesignTokens.strokeHairline)
        let fadeW: CGFloat = 36
        stripTrailingFade.frame = NSRect(x: max(0, bounds.width - fadeW), y: 0, width: min(fadeW, bounds.width), height: stripH)
        let heroH = max(120, bounds.height - stripH - pad * 2)
        heroContainer.frame = NSRect(x: pad, y: stripH + pad, width: max(120, bounds.width - pad * 2), height: heroH)
        emptyView.frame = bounds

        let hw = heroContainer.bounds.width
        let hh = heroContainer.bounds.height
        let metaFont = heroMetaLabel.font ?? DesignTokens.typography(for: effectiveGalleryTier).listMetaFont
        let titleFont = heroTitleLabel.font ?? DesignTokens.typography(for: effectiveGalleryTier).heroTitleFont
        let metaH = max(
            DesignTokens.scaledDimension(16),
            ceil(heroMetaLabel.fittingSize.height),
            Self.singleLineHeight(for: metaFont) + 2
        )
        let titleH = max(
            DesignTokens.scaledDimension(20),
            ceil(heroTitleLabel.fittingSize.height),
            Self.singleLineHeight(for: titleFont) + 2
        )
        let metaY: CGFloat = 12
        let titleY = metaY + metaH + 2
        let contentY = titleY + titleH + 8
        heroMetaLabel.frame = NSRect(x: 16, y: metaY, width: max(0, hw - 32), height: metaH)
        heroTitleLabel.frame = NSRect(x: 16, y: titleY, width: max(0, hw - 32), height: titleH)
        let heroContentFrame = NSRect(x: 20, y: contentY, width: max(40, hw - 40), height: max(40, hh - contentY - 16))
        heroSurface.frame = heroContentFrame

        if let flow = stripCollection.collectionViewLayout as? NSCollectionViewFlowLayout {
            let targetItemSize = resolvedStripItemSize(maxHeight: stripH - 16)
            if abs(flow.itemSize.width - targetItemSize.width) > 0.5 || abs(flow.itemSize.height - targetItemSize.height) > 0.5 {
                flow.itemSize = targetItemSize
                flow.invalidateLayout()
            }
            let contentW = max(stripScroll.contentSize.width, flow.collectionViewContentSize.width)
            let contentH = max(stripH, stripScroll.contentSize.height)
            if abs(stripCollection.frame.width - contentW) > 0.5 || abs(stripCollection.frame.height - contentH) > 0.5 {
                stripCollection.frame = NSRect(x: 0, y: 0, width: contentW, height: contentH)
                flow.invalidateLayout()
            }
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        heroContainer.backgroundColor = theme.canvasBackground
        heroContainer.borderColor = .clear
        heroSurface.codeCardBackgroundColor = theme.canvasBackground
        heroSurface.applyTheme()
        stripTopHairline.lineColor = theme.hairline
        stripTrailingFade.baseColor = theme.canvasBackground
        heroTitleLabel.textColor = theme.inkPrimary
        heroMetaLabel.textColor = theme.inkSecondary
        stripScroll.applyThemeToScrollers()
        emptyView.applyTheme()
        stripCollection.reloadData()
    }

    public func focusStrip(selectFirstIfEmpty: Bool = false) {
        window?.makeFirstResponder(stripCollection)
        if selectFirstIfEmpty && stripCollection.selectionIndexPaths.isEmpty && !entries.isEmpty {
            let ip = IndexPath(item: 0, section: 0)
            stripCollection.selectionIndexPaths = [ip]
            stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
            updateHero(index: 0)
            refreshVisibleSelections()
            onSelectionChanged?(selectedEntries)
        }
    }

    internal func forwardKeyDown(_ event: NSEvent) {
        stripCollection.keyDown(with: event)
    }

    @discardableResult
    public func startInlineRename() -> Bool {
        activeRenameField?.removeFromSuperview()
        activeRenameField = nil
        heroTitleLabel.isHidden = false

        let selected = selectedEntries
        guard selected.count == 1,
            let entry = selected.first,
            !entry.isRemote
        else {
            return false
        }

        layoutSubtreeIfNeeded()
        let labelFrame = heroTitleLabel.frame
        let font = heroTitleLabel.font ?? DesignTokens.typography(for: effectiveGalleryTier).heroTitleFont
        let maxW = max(120, heroContainer.bounds.width - 24)
        let width = min(max(180, labelFrame.width), maxW)
        let height = max(
            DesignTokens.scaledDimension(26),
            ceil(labelFrame.height) + 6,
            Self.singleLineHeight(for: font) + 8
        )
        let overlayX = max(12, min(heroContainer.bounds.width - width - 12, labelFrame.midX - width / 2))
        let overlayY = max(4, min(heroContainer.bounds.height - height - 4, labelFrame.midY - height / 2))
        let field = InlineRenameOverlayField(frame: NSRect(x: overlayX, y: overlayY, width: width, height: height))
        heroTitleLabel.isHidden = true
        heroContainer.addSubview(field)
        activeRenameField = field
        field.begin(entry: entry, multiLineCentered: true, font: font) { [weak self, weak field] newName in
            field?.removeFromSuperview()
            self?.heroTitleLabel.isHidden = false
            if self?.activeRenameField === field {
                self?.activeRenameField = nil
            }
            self?.window?.makeFirstResponder(self?.stripCollection)
            if let newName {
                self?.onInlineRename?(entry, newName)
            }
        }
        return true
    }

    public func setEntries(_ newEntries: [FileEntry], emptyMessage: String? = nil, emptyState: PaneEmptyState? = nil) {
        if hasLoadedOnce && FileEntry.listContentEquals(newEntries, entries) && currentEmptyMessage == emptyMessage
            && currentEmptyState == emptyState
        {
            return
        }
        let nextScopeKey = Self.directoryCacheScopeKey(for: currentDirectory)
        let nextEntriesParentPath = Self.inferredEntriesParentPath(for: newEntries)
        if nextScopeKey != cachedDirectoryScopeKey
            || (nextEntriesParentPath != nil && cachedEntriesParentPath != nil && nextEntriesParentPath != cachedEntriesParentPath)
        {
            clearFolderCountCache()
        }
        cachedDirectoryScopeKey = nextScopeKey
        if let nextEntriesParentPath {
            cachedEntriesParentPath = nextEntriesParentPath
        } else if nextScopeKey == nil {
            cachedEntriesParentPath = nil
        }
        hasLoadedOnce = true
        currentEmptyMessage = emptyMessage
        currentEmptyState = emptyState
        entries = newEntries
        stripCollection.reloadData()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !entries.isEmpty {
            emptyView.isHidden = true
            heroContainer.isHidden = false
            stripScroll.isHidden = false
            stripTopHairline.isHidden = false
            stripTrailingFade.isHidden = false
            let ip = IndexPath(item: 0, section: 0)
            stripCollection.selectionIndexPaths = [ip]
            updateHero(index: 0)
            refreshVisibleSelections()
            onSelectionChanged?(selectedEntries)
        } else {
            cancelFolderCountTask()
            announcementService.cancelPending(for: .fileGallery)
            activeRenameField?.removeFromSuperview()
            activeRenameField = nil
            heroTitleLabel.isHidden = false
            activeIndex = nil
            heroSurface.showPlaceholderSymbol("photo.on.rectangle.angled")
            heroTitleLabel.stringValue =
                emptyState?.title
                ?? emptyMessage
                ?? GotooL10n.text("emptyState.emptyFolder.title", defaultValue: "This Folder Is Empty")
            heroMetaLabel.stringValue = ""
            heroContainer.isHidden = true
            stripScroll.isHidden = true
            stripTopHairline.isHidden = true
            stripTrailingFade.isHidden = true
            emptyView.isHidden = false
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
            onSelectionChanged?([])
        }
    }

    public func selectURLs(_ urls: Set<URL>) {
        let keys = Set(urls.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
        var paths = Set<IndexPath>()
        for (idx, entry) in entries.enumerated() {
            let key = entry.url.isFileURL ? entry.url.standardizedFileURL.path : entry.url.absoluteString
            if keys.contains(key) {
                paths.insert(IndexPath(item: idx, section: 0))
            }
        }
        guard !paths.isEmpty else { return }
        stripCollection.selectionIndexPaths = paths
        if let first = paths.sorted().first {
            stripCollection.scrollToItems(at: [first], scrollPosition: .centeredHorizontally)
            updateHero(index: first.item)
        }
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func selectAllEntries() {
        stripCollection.selectAll(nil)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func deselectAllEntries() {
        stripCollection.deselectAll(nil)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func invertSelection() {
        let cur = stripCollection.selectionIndexPaths
        var next = Set<IndexPath>()
        for i in 0..<entries.count {
            let ip = IndexPath(item: i, section: 0)
            if !cur.contains(ip) {
                next.insert(ip)
            }
        }
        stripCollection.selectionIndexPaths = next
        if let first = next.sorted().first {
            updateHero(index: first.item)
        }
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func selectSameType() {
        let sel = selectedEntries
        guard !sel.isEmpty else { return }
        let wantDirs = sel.contains(where: \.isDirectory)
        let targetExts = Set(sel.filter { !$0.isDirectory }.map(\.fileExtension))
        var next = Set<IndexPath>()
        for (i, e) in entries.enumerated() {
            if (e.isDirectory && wantDirs) || (!e.isDirectory && targetExts.contains(e.fileExtension)) {
                next.insert(IndexPath(item: i, section: 0))
            }
        }
        stripCollection.selectionIndexPaths = next
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    private func stepSelection(delta: Int, extending: Bool = false) {
        if delta < 0 && !extending && (entries.isEmpty || activeIndex == nil || activeIndex == 0) {
            if onNavigateToSidebar?() == true {
                return
            }
        }
        guard !entries.isEmpty else { return }
        let current = activeIndex ?? 0
        let next = max(0, min(entries.count - 1, current + delta))
        let ip = IndexPath(item: next, section: 0)
        if extending {
            var paths = stripCollection.selectionIndexPaths
            paths.insert(ip)
            stripCollection.selectionIndexPaths = paths
        } else {
            stripCollection.selectionIndexPaths = [ip]
        }
        stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        updateHero(index: next)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    private func refreshVisibleSelections() {
        let sel = stripCollection.selectionIndexPaths
        for ip in stripCollection.indexPathsForVisibleItems() {
            if let cell = stripCollection.item(at: ip) as? GalleryStripItem, let e = entries[safe: ip.item] {
                cell.setCutState(cutPaths.contains(e.url.standardizedFileURL.path), entry: e)
                cell.updateSelected(sel.contains(ip), entry: e)
            }
        }
    }

    private func refreshDropHighlights() {
        let theme = AppState.shared.resolvedTheme
        let sel = stripCollection.selectionIndexPaths
        for ip in stripCollection.indexPathsForVisibleItems() {
            if let cell = stripCollection.item(at: ip) as? GalleryStripItem, let e = entries[safe: ip.item] {
                cell.setDropTarget(dropHighlightIndexPath == ip, selected: sel.contains(ip), entry: e)
            }
        }
        if dropHighlightHero {
            heroContainer.borderColor = theme.accent
            heroContainer.borderWidth = 2.0
        } else {
            heroContainer.borderColor = theme.hairline
            heroContainer.borderWidth = 0.5
        }
    }

    private func clearDropHighlights() {
        if dropHighlightIndexPath != nil || dropHighlightHero {
            dropHighlightIndexPath = nil
            dropHighlightHero = false
            refreshDropHighlights()
        }
    }

    // MARK: - 视图容器拖放（大图预览区与空文件夹）

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateContainerDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateContainerDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearDropHighlights()
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        clearDropHighlights()
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        clearDropHighlights()
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        performContainerDrop(sender)
    }

    private func validateContainerDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        let result = FileDragDrop.validateDrop(info: info, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false)
        guard !result.operation.isEmpty else {
            clearDropHighlights()
            return []
        }
        dropHighlightIndexPath = nil
        dropHighlightHero = true
        refreshDropHighlights()
        return result.operation
    }

    private func performContainerDrop(_ info: NSDraggingInfo) -> Bool {
        defer { clearDropHighlights() }
        return FileDragDrop.acceptDrop(info: info, hoveredEntry: nil, fallbackDirectory: currentDirectory, allowPromises: false, onDropURLs: onDropURLs)
    }

    private static func directoryCacheScopeKey(for url: URL?) -> String? {
        guard let url else { return nil }
        return url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }

    private static func inferredEntriesParentPath(for entries: [FileEntry]) -> String? {
        guard let first = entries.first,
            first.url.isFileURL,
            !first.isRemote,
            !first.isArchiveMember
        else {
            return nil
        }
        return first.url.standardizedFileURL.deletingLastPathComponent().path
    }

    private func cancelFolderCountTask() {
        folderCountTask?.cancel()
        folderCountTask = nil
        folderCountToken = UUID()
    }

    private func clearFolderCountCache() {
        folderCountCache.removeAll()
        folderCountCacheOrder.removeAll()
    }

    private func storeFolderCount(_ count: Int, for key: FolderCountCacheKey) {
        if folderCountCache[key] != nil {
            folderCountCache[key] = count
            return
        }
        while folderCountCache.count >= Self.maxFolderCountCacheEntries, !folderCountCacheOrder.isEmpty {
            let oldestKey = folderCountCacheOrder.removeFirst()
            folderCountCache.removeValue(forKey: oldestKey)
        }
        folderCountCache[key] = count
        folderCountCacheOrder.append(key)
    }

    private func heroMetaString(for entry: FileEntry, sizeOrCountText: String) -> String {
        "\(entry.localizedKind) · \(sizeOrCountText) · \(entry.formattedDate)"
    }

    private func formattedFolderCount(_ count: Int) -> String {
        String(
            format: GotooL10n.text("gallery.folderItemCountFormat", defaultValue: "%lld items"),
            Int64(count)
        )
    }

    private func isEligibleForLocalFolderCount(_ entry: FileEntry) -> Bool {
        entry.isDirectory
            && !entry.isRemote
            && !entry.isArchiveMember
            && entry.cloudSyncState != .cloudOnly
            && entry.url.isFileURL
    }

    private func updateHero(index: Int) {
        cancelFolderCountTask()
        activeIndex = index
        guard let entry = entries[safe: index] else { return }
        heroTitleLabel.stringValue = entry.name
        heroMetaLabel.stringValue = heroMetaString(for: entry, sizeOrCountText: entry.formattedSize)
        isUpdatingHeroSynchronously = true
        heroSurface.disableLiveQuickLookView = disableLiveQuickLookView
        heroSurface.display(entry: entry)
        isUpdatingHeroSynchronously = false
        announceActiveItem(entry, index: index)

        guard isEligibleForLocalFolderCount(entry) else { return }

        let showHiddenFiles = AppState.shared.settings.showHiddenFiles
        let standardizedPath = entry.url.standardizedFileURL.path
        let cacheKey = FolderCountCacheKey(
            standardizedPath: standardizedPath,
            modificationDate: entry.modificationDate,
            showHiddenFiles: showHiddenFiles
        )
        if let cachedCount = folderCountCache[cacheKey] {
            heroMetaLabel.stringValue = heroMetaString(for: entry, sizeOrCountText: formattedFolderCount(cachedCount))
            return
        }

        let token = UUID()
        folderCountToken = token
        let folderURL = entry.url
        let entryID = entry.id
        folderCountTask = Task { @MainActor [weak self] in
            let count = await Task.detached(priority: .userInitiated) { () -> Int? in
                guard !Task.isCancelled else { return nil }
                let options: FileManager.DirectoryEnumerationOptions = showHiddenFiles ? [] : [.skipsHiddenFiles]
                let children = try? FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: nil,
                    options: options
                )
                return children?.count
            }.value
            guard let self,
                !Task.isCancelled,
                self.folderCountToken == token,
                self.entries[safe: self.activeIndex ?? -1]?.id == entryID
            else {
                return
            }
            self.folderCountTask = nil
            if let count {
                self.storeFolderCount(count, for: cacheKey)
                self.heroMetaLabel.stringValue = self.heroMetaString(for: entry, sizeOrCountText: self.formattedFolderCount(count))
                self.announceFolderCount(count, for: entry)
            }
        }
    }

    private func announceActiveItem(_ entry: FileEntry, index: Int) {
        let kind = entry.localizedKind.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String
        if kind.isEmpty {
            message = String(
                format: GotooL10n.text("gallery.a11y.announce.activeItemNameOnly", defaultValue: "%@, item %lld of %lld"),
                entry.name,
                Int64(index + 1),
                Int64(entries.count)
            )
        } else {
            message = String(
                format: GotooL10n.text("gallery.a11y.announce.activeItem", defaultValue: "%@, %@, item %lld of %lld"),
                entry.name,
                kind,
                Int64(index + 1),
                Int64(entries.count)
            )
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fileGallery,
            element: window ?? self
        )
    }

    private func announceFolderCount(_ count: Int, for entry: FileEntry) {
        let format =
            count == 1
            ? GotooL10n.text("gallery.a11y.announce.folderCount.one", defaultValue: "%@, 1 item")
            : GotooL10n.text("gallery.a11y.announce.folderCount.other", defaultValue: "%@, %lld items")
        let message = count == 1 ? String(format: format, entry.name) : String(format: format, entry.name, Int64(count))
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fileGallery,
            element: window ?? self
        )
    }

    private func announcePreviewModeUpdate(_ mode: InlineQuickLookSurface.DisplayMode) {
        guard let index = activeIndex, let entry = entries[safe: index] else { return }
        let message: String
        switch mode {
        case .textSnippet:
            message = String(
                format: GotooL10n.text("gallery.a11y.announce.textPreview", defaultValue: "Text preview ready for %@"),
                entry.name
            )
        case .liveQuickLook:
            message = String(
                format: GotooL10n.text("gallery.a11y.announce.livePreview", defaultValue: "Quick Look preview ready for %@"),
                entry.name
            )
        case .hex:
            message = String(
                format: GotooL10n.text("hex.a11y.previewNamed", defaultValue: "Hex preview of %@"),
                entry.name
            )
        case .thumbnail, .empty:
            return
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fileGallery,
            element: window ?? self
        )
    }
}

extension FileGalleryView: NSMenuDelegate {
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

extension FileGalleryView: NSCollectionViewDataSource, NSCollectionViewDelegate {
    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        entries.count
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("GalleryStripItem"), for: indexPath)
        guard let stripItem = item as? GalleryStripItem, let entry = entries[safe: indexPath.item] else { return item }
        let selected = collectionView.selectionIndexPaths.contains(indexPath)
        let isCut = cutPaths.contains(entry.url.standardizedFileURL.path)
        stripItem.configure(entry: entry, selected: selected, isCut: isCut, typographyTier: effectiveGalleryTier)
        stripItem.setDropTarget(dropHighlightIndexPath == indexPath, selected: selected, entry: entry)
        return stripItem
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let first = indexPaths.sorted().first {
            updateHero(index: first.item)
        }
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        if let first = collectionView.selectionIndexPaths.sorted().first {
            updateHero(index: first.item)
        }
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    public func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.contains { entries[safe: $0.item]?.isRemote == false }
    }

    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let entry = entries[safe: indexPath.item] else { return nil }
        return FileDragDrop.pasteboardWriter(for: entry)
    }

    public func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let ip = proposedIndexPath.pointee as IndexPath
        let hovered = (dropOperation.pointee == .on) ? entries[safe: ip.item] : nil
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
        dropHighlightHero = !result.targetsHoveredEntry
        refreshDropHighlights()
        return result.operation
    }

    public func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        defer { clearDropHighlights() }
        let hovered = (dropOperation == .on) ? entries[safe: indexPath.item] : nil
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
}

private final class GalleryFilmstripCollectionView: FileBrowserCollectionView {
    var onStep: ((Int, Bool) -> Void)?
    var onQuickLook: (() -> Void)?
    var onOpenSelected: (() -> Void)?
    var onRenameSelected: (() -> Void)?
    var onEscapePressed: (() -> Void)?
    var onJumpBoundary: ((Bool) -> Void)?
    var onTypeAhead: ((NSEvent) -> Bool)?
    var onGoUp: (() -> Void)?
    var onDeleteRequested: (() -> Void)?
    var onRequestQuickFilter: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let charsLower = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch event.keyCode {
        case 123 where mods.isEmpty: onStep?(-1, false)
        case 124 where mods.isEmpty: onStep?(1, false)
        case 123 where mods == .shift: onStep?(-1, true)
        case 124 where mods == .shift: onStep?(1, true)
        case 49 where mods.isEmpty: onQuickLook?()
        case 36 where mods.isEmpty: onRenameSelected?()
        case 53 where mods.isEmpty: onEscapePressed?()
        case 115 where mods.isEmpty: onJumpBoundary?(false)
        case 119 where mods.isEmpty: onJumpBoundary?(true)
        case 125 where mods.contains(.command): onOpenSelected?()
        case 126 where mods.contains(.command): onGoUp?()
        case 51 where mods.contains(.command):
            if mods.contains(.option) {
                NSApp.sendAction(NSSelectorFromString("deleteDirectly"), to: nil, from: nil)
            } else {
                onDeleteRequested?()
            }
        case 44 where mods.isEmpty: onRequestQuickFilter?()
        default:
            if mods == .command && charsLower == "o" {
                onOpenSelected?()
                return
            }
            if onTypeAhead?(event) == true {
                return
            }
            super.keyDown(with: event)
        }
    }
}

@MainActor
public final class GalleryStripItem: NSCollectionViewItem {
    private let card = BackgroundView(frame: .zero)
    private let thumb = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var currentEntryID = ""
    private var currentEntry: FileEntry?
    private var isCutState = false
    private var isDropHighlighted = false

    internal var thumbViewForTesting: NSImageView { thumb }
    internal var nameLabelForTesting: NSTextField { nameLabel }

    public override var isSelected: Bool {
        didSet {
            if isSelected != oldValue {
                applySelectionAppearance()
            }
        }
    }

    public override func loadView() {
        view = card
        card.cornerRadius = DesignTokens.radiusControl
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.cell)
        card.setAccessibilityHelp(
            GotooL10n.text(
                "gallery.a11y.stripItemHelp",
                defaultValue: "Use Left and Right Arrow keys to browse, Space for Quick Look, Return to rename, or Command-Down Arrow to open."
            )
        )

        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.setAccessibilityElement(false)
        nameLabel.font = DesignTokens.fontSmall(10.5)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setAccessibilityElement(false)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        thumb.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumb)
        view.addSubview(nameLabel)

        let thumbWidth = thumb.widthAnchor.constraint(equalToConstant: 48)
        thumbWidth.priority = .defaultHigh
        let thumbHeight = thumb.heightAnchor.constraint(equalToConstant: 48)
        thumbHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            thumb.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            thumbWidth,
            thumbHeight,
            thumb.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            thumb.widthAnchor.constraint(equalTo: thumb.heightAnchor),
            nameLabel.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -4),
        ])
    }

    public func configure(entry: FileEntry, selected: Bool, isCut: Bool = false, typographyTier: TypographyTier = .standard) {
        currentEntryID = entry.id
        currentEntry = entry
        let targetID = entry.id
        nameLabel.font = DesignTokens.fontSmall(typographyTier == .standard ? 10.5 : 10.0)
        thumb.image = ThumbnailService.shared.immediateIcon(for: entry, size: 48)
        ThumbnailService.shared.thumbnail(for: entry, size: 80) { [weak self] img in
            guard let self, self.currentEntryID == targetID else { return }
            self.thumb.image = img
        }
        nameLabel.stringValue = entry.name
        nameLabel.textColor = AppState.shared.resolvedTheme.inkPrimary
        setCutState(isCut, entry: entry)
        updateSelected(selected, entry: entry)
    }

    public func setCutState(_ isCut: Bool, entry: FileEntry) {
        currentEntry = entry
        isCutState = isCut
        view.alphaValue = isCut ? 0.42 : (entry.isHidden ? 0.54 : 1.0)
        updateAccessibilitySemantics()
    }

    private func applySelectionAppearance() {
        let theme = AppState.shared.resolvedTheme
        if isDropHighlighted {
            card.backgroundColor = theme.accent.withAlphaComponent(0.14)
            card.borderWidth = 1.8
            card.borderColor = theme.accent
        } else {
            card.backgroundColor = isSelected ? theme.rowSelected : .clear
            card.borderWidth = isSelected ? 0.75 : 0
            card.borderColor = isSelected ? theme.accent.withAlphaComponent(0.45) : .clear
        }
        card.setAccessibilitySelected(isSelected)
    }

    private func updateAccessibilitySemantics() {
        guard let entry = currentEntry else {
            card.setAccessibilityLabel(nil)
            card.setAccessibilitySelected(isSelected)
            return
        }
        var parts: [String] = [entry.name]
        let kind = entry.localizedKind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kind.isEmpty {
            parts.append(kind)
        }
        if isCutState {
            parts.append(GotooL10n.text("gallery.a11y.status.cut", defaultValue: "Cut"))
        }
        if entry.isHidden {
            parts.append(GotooL10n.text("gallery.a11y.status.hidden", defaultValue: "Hidden"))
        }
        card.setAccessibilityLabel(parts.joined(separator: ", "))
        card.setAccessibilitySelected(isSelected)
    }

    public func updateSelected(_ selected: Bool, entry: FileEntry) {
        currentEntry = entry
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
        updateAccessibilitySemantics()
    }

    public func setDropTarget(_ highlighted: Bool, selected: Bool, entry: FileEntry) {
        currentEntry = entry
        isDropHighlighted = highlighted
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
        updateAccessibilitySemantics()
    }
}

@MainActor
private final class GalleryTrailingFadeView: NSView {
    private let gradientLayer = CAGradientLayer()

    var baseColor: NSColor = .windowBackgroundColor {
        didSet { updateGradient() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.zPosition = 50
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.locations = [0.0, 0.55, 1.0]
        layer?.addSublayer(gradientLayer)
        updateGradient()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = bounds
        CATransaction.commit()
    }

    private func updateGradient() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.colors = [
            baseColor.withAlphaComponent(0.0).cgColor,
            baseColor.withAlphaComponent(0.72).cgColor,
            baseColor.withAlphaComponent(1.0).cgColor,
        ]
        CATransaction.commit()
    }
}
