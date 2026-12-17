import AppKit

/// 画廊视图：上方大图预览区 + 底部横向胶片条。
@MainActor
public final class FileGalleryView: NSView {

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

    public var currentDirectory: URL? {
        didSet {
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

    private let heroContainer = BackgroundView(frame: .zero)
    private let heroImageView = NSImageView()
    private let heroCodeScroll = GotooScrollView(frame: .zero)
    private let heroCodeDocView = FlippedView(frame: .zero)
    private let heroCodeLabel = NSTextField(wrappingLabelWithString: "")
    private let heroTitleLabel = NSTextField(labelWithString: "画廊视图")
    private let heroMetaLabel = NSTextField(labelWithString: "")

    private let stripScroll = GotooScrollView(frame: .zero)
    private let stripCollection = GalleryFilmstripCollectionView(frame: .zero)
    private let stripTopHairline = HairlineView(frame: .zero)
    private let stripTrailingFade = GalleryTrailingFadeView(frame: .zero)

    private var entries: [FileEntry] = []
    private var hasLoadedOnce: Bool = false
    private var currentEmptyMessage: String?
    private var activeIndex: Int?
    private var textPreviewToken = UUID()
    private var dropHighlightIndexPath: IndexPath?
    private var dropHighlightHero: Bool = false
    private weak var activeRenameField: InlineRenameOverlayField?
    public private(set) var typographyTier: TypographyTier = .standard
    private var effectiveGalleryTier: TypographyTier = .standard
    internal var heroTitleTextForTesting: String { heroTitleLabel.stringValue }
    internal var activeRenameFieldForTesting: InlineRenameOverlayField? { activeRenameField }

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
        heroCodeLabel.font =
            (target == .standard)
            ? DesignTokens.fontMonospace(11.5)
            : scale.codeFont
    }

    public var selectedEntries: [FileEntry] {
        stripCollection.selectionIndexPaths.compactMap { entries[safe: $0.item] }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)

        heroContainer.cornerRadius = DesignTokens.radiusPanel
        heroContainer.borderWidth = 0
        heroImageView.imageScaling = .scaleProportionallyUpOrDown
        heroCodeLabel.isEditable = false
        heroCodeLabel.isSelectable = true
        heroCodeLabel.font = DesignTokens.fontMonospace(11.5)
        heroCodeLabel.lineBreakMode = .byWordWrapping
        heroCodeDocView.addSubview(heroCodeLabel)
        heroCodeScroll.documentView = heroCodeDocView
        heroCodeScroll.hasVerticalScroller = true
        heroCodeScroll.drawsBackground = false
        heroCodeScroll.borderType = .noBorder
        heroCodeScroll.isHidden = true

        heroTitleLabel.font = DesignTokens.fontTitle(15)
        heroTitleLabel.alignment = .center
        heroTitleLabel.lineBreakMode = .byTruncatingMiddle
        heroMetaLabel.font = DesignTokens.fontMonoDigits(11.5)
        heroMetaLabel.alignment = .center

        for v: NSView in [heroImageView, heroCodeScroll, heroTitleLabel, heroMetaLabel] {
            heroContainer.addSubview(v)
        }

        let flow = NSCollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.itemSize = NSSize(width: 82, height: 86)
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
        stripCollection.register(GalleryStripItem.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("GalleryStripItem"))
        stripCollection.registerForDraggedTypes(FileDragDrop.acceptedDraggedTypes)
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)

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
        applyTheme()
    }

    public override func layout() {
        super.layout()
        let nextTier = resolvedGalleryTier(for: bounds.height)
        if nextTier != effectiveGalleryTier {
            applyAdaptiveTypography(height: bounds.height)
        }
        let stripH: CGFloat = 104
        let pad: CGFloat = 14
        stripScroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: stripH)
        stripTopHairline.frame = NSRect(x: 0, y: stripH, width: bounds.width, height: DesignTokens.strokeHairline)
        let fadeW: CGFloat = 36
        stripTrailingFade.frame = NSRect(x: max(0, bounds.width - fadeW), y: 0, width: min(fadeW, bounds.width), height: stripH)
        let heroH = max(120, bounds.height - stripH - pad * 2)
        heroContainer.frame = NSRect(x: pad, y: stripH + pad, width: max(120, bounds.width - pad * 2), height: heroH)

        let hw = heroContainer.bounds.width
        let hh = heroContainer.bounds.height
        heroMetaLabel.frame = NSRect(x: 16, y: 12, width: hw - 32, height: 16)
        heroTitleLabel.frame = NSRect(x: 16, y: 30, width: hw - 32, height: 20)
        let heroContentFrame = NSRect(x: 20, y: 58, width: max(40, hw - 40), height: max(40, hh - 74))
        heroImageView.frame = heroContentFrame
        heroCodeScroll.frame = heroContentFrame
        syncHeroCodeDocumentSize()

        if let flow = stripCollection.collectionViewLayout as? NSCollectionViewFlowLayout {
            let contentW = max(stripScroll.contentSize.width, flow.collectionViewContentSize.width)
            let contentH = max(stripH, stripScroll.contentSize.height)
            if abs(stripCollection.frame.width - contentW) > 0.5 || abs(stripCollection.frame.height - contentH) > 0.5 {
                stripCollection.frame = NSRect(x: 0, y: 0, width: contentW, height: contentH)
                flow.invalidateLayout()
            }
        }
    }

    private func syncHeroCodeDocumentSize() {
        let w = max(160, heroCodeScroll.contentSize.width > 20 ? heroCodeScroll.contentSize.width : heroCodeScroll.bounds.width)
        heroCodeLabel.preferredMaxLayoutWidth = max(120, w - 20)
        heroCodeLabel.sizeToFit()
        let fitting = heroCodeLabel.fittingSize
        let docH = max(heroCodeScroll.contentSize.height, fitting.height + 16)
        heroCodeDocView.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        heroCodeLabel.frame = NSRect(x: 10, y: 8, width: max(120, w - 20), height: fitting.height)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        heroContainer.backgroundColor = theme.canvasBackground
        heroContainer.borderColor = .clear
        stripTopHairline.lineColor = theme.hairline
        stripTrailingFade.baseColor = theme.canvasBackground
        heroTitleLabel.textColor = theme.inkPrimary
        heroMetaLabel.textColor = theme.inkSecondary
        heroCodeLabel.textColor = theme.inkPrimary
        heroCodeScroll.applyThemeToScrollers()
        stripScroll.applyThemeToScrollers()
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
        let maxW = max(120, heroContainer.bounds.width - 24)
        let width = min(max(180, labelFrame.width), maxW)
        let height: CGFloat = 26
        let overlayX = max(12, min(heroContainer.bounds.width - width - 12, labelFrame.midX - width / 2))
        let overlayY = max(4, min(heroContainer.bounds.height - height - 4, labelFrame.midY - height / 2))
        let field = InlineRenameOverlayField(frame: NSRect(x: overlayX, y: overlayY, width: width, height: height))
        heroTitleLabel.isHidden = true
        heroContainer.addSubview(field)
        activeRenameField = field
        let font = heroTitleLabel.font ?? DesignTokens.typography(for: effectiveGalleryTier).heroTitleFont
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

    public func setEntries(_ newEntries: [FileEntry], emptyMessage: String? = nil) {
        if hasLoadedOnce && FileEntry.listContentEquals(newEntries, entries) && currentEmptyMessage == emptyMessage {
            return
        }
        hasLoadedOnce = true
        currentEmptyMessage = emptyMessage
        entries = newEntries
        stripCollection.reloadData()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !entries.isEmpty {
            let ip = IndexPath(item: 0, section: 0)
            stripCollection.selectionIndexPaths = [ip]
            updateHero(index: 0)
            refreshVisibleSelections()
            onSelectionChanged?(selectedEntries)
        } else {
            activeRenameField?.removeFromSuperview()
            activeRenameField = nil
            heroTitleLabel.isHidden = false
            activeIndex = nil
            textPreviewToken = UUID()
            heroCodeScroll.isHidden = true
            heroImageView.isHidden = false
            heroImageView.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
            heroTitleLabel.stringValue = emptyMessage ?? "空目录"
            heroMetaLabel.stringValue = ""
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
        dropHighlightHero = true
        refreshDropHighlights()
        return op
    }

    private func performContainerDrop(_ info: NSDraggingInfo) -> Bool {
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

    private func updateHero(index: Int) {
        activeIndex = index
        guard let entry = entries[safe: index] else { return }
        heroTitleLabel.stringValue = entry.name
        let sizeOrCountText: String
        if entry.isDirectory {
            let options: FileManager.DirectoryEnumerationOptions = AppState.shared.settings.showHiddenFiles ? [] : [.skipsHiddenFiles]
            if let children = try? FileManager.default.contentsOfDirectory(at: entry.url, includingPropertiesForKeys: nil, options: options) {
                sizeOrCountText = "\(children.count) 项"
            } else {
                sizeOrCountText = entry.formattedSize
            }
        } else {
            sizeOrCountText = entry.formattedSize
        }
        heroMetaLabel.stringValue = "\(entry.localizedKind) · \(sizeOrCountText) · \(entry.formattedDate)"
        let targetID = entry.id
        let previewToken = UUID()
        textPreviewToken = previewToken
        heroCodeScroll.isHidden = true
        heroImageView.isHidden = false
        heroImageView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 128)
        ThumbnailService.shared.thumbnail(for: entry, size: 320) { [weak self] img in
            guard let self, let idx = self.activeIndex, self.entries[safe: idx]?.id == targetID else { return }
            self.heroImageView.image = img
        }
        if !entry.isDirectory && !entry.isRemote && FileService.isLikelyTextPreview(for: entry.url) {
            let fileURL = entry.url
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let snippet = FileService.readTextSnippet(for: fileURL, maxBytes: 16 * 1024, maxLines: 120)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.textPreviewToken == previewToken, let snippet else { return }
                    self.heroCodeLabel.stringValue = snippet.text
                    self.heroCodeLabel.textColor = AppState.shared.resolvedTheme.inkPrimary
                    self.heroCodeScroll.isHidden = false
                    self.heroImageView.isHidden = true
                    self.syncHeroCodeDocumentSize()
                }
            }
        }
    }
}

extension FileGalleryView: NSMenuDelegate {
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
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: draggingInfo) : []
        guard !urls.isEmpty || !promises.isEmpty else {
            clearDropHighlights()
            return []
        }

        let ip = proposedIndexPath.pointee as IndexPath
        let targetDir: URL?
        let highlightIP: IndexPath?
        let highlightHero: Bool
        if dropOperation.pointee == .on,
            let entry = entries[safe: ip.item],
            entry.isDirectory && !entry.isRemote
                && (!entry.isArchiveMember || FileDragDrop.isWritableArchiveDestination(entry.url))
        {
            targetDir = entry.url
            highlightIP = ip
            highlightHero = false
        } else {
            targetDir = currentDirectory
            highlightIP = nil
            highlightHero = true
        }

        guard let dest = targetDir else {
            clearDropHighlights()
            return []
        }

        let op: NSDragOperation
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        } else {
            let canReceivePromise =
                (dest.isFileURL && !ArchiveLocationURL.isArchiveURL(dest))
                || FileDragDrop.isWritableArchiveDestination(dest)
            op = canReceivePromise ? .copy : []
        }
        if op.isEmpty {
            clearDropHighlights()
            return []
        }

        dropHighlightIndexPath = highlightIP
        dropHighlightHero = highlightHero
        refreshDropHighlights()
        return op
    }

    public func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        defer { clearDropHighlights() }
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: draggingInfo) : []
        guard !urls.isEmpty || !promises.isEmpty else { return false }

        let target: URL?
        if dropOperation == .on,
            let entry = entries[safe: indexPath.item],
            entry.isDirectory && !entry.isRemote
                && (!entry.isArchiveMember || FileDragDrop.isWritableArchiveDestination(entry.url))
        {
            target = entry.url
        } else {
            target = currentDirectory
        }
        guard let dest = target else { return false }
        if !urls.isEmpty {
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
                return false
            }
            onDropURLs?(urls, dest, isCopy)
            return true
        }
        return FileDragDrop.receiveFilePromises(promises, to: dest)
    }

    public func collectionView(
        _ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation
    ) {
        clearDropHighlights()
    }
}

private final class GalleryFilmstripCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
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
            if let ip = indexPathForItem(at: pt) { onDoubleClickItem?(ip) }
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
            let prev = selectionIndexPaths
            deselectAll(nil)
            if !prev.isEmpty {
                delegate?.collectionView?(self, didDeselectItemsAt: prev)
            }
        }
        return super.menu(for: event)
    }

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
    private var isDropHighlighted = false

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
        thumb.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = DesignTokens.fontSmall(10.5)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle

        thumb.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumb)
        view.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            thumb.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 48),
            thumb.heightAnchor.constraint(equalToConstant: 48),
            nameLabel.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
        ])
    }

    public func configure(entry: FileEntry, selected: Bool, isCut: Bool = false, typographyTier: TypographyTier = .standard) {
        currentEntryID = entry.id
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
        view.alphaValue = isCut ? 0.42 : (entry.isHidden ? 0.54 : 1.0)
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
