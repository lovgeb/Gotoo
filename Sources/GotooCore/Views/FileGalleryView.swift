import AppKit

/// 画廊视图：上方大图预览区 + 底部横向胶片条。
@MainActor
public final class FileGalleryView: NSView {

    public var onOpen: ((FileEntry) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onDeleteRequested: (() -> Void)?
    public var onRequestQuickFilter: (() -> Void)?
    public var onContextMenuRequested: (([FileEntry]) -> NSMenu)?
    public var onFocused: (() -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?

    public var currentDirectory: URL?

    private let heroContainer = BackgroundView(frame: .zero)
    private let heroImageView = NSImageView()
    private let heroTitleLabel = NSTextField(labelWithString: "画廊视图")
    private let heroMetaLabel = NSTextField(labelWithString: "")

    private let stripScroll = NSScrollView(frame: .zero)
    private let stripCollection = GalleryFilmstripCollectionView(frame: .zero)

    private var entries: [FileEntry] = []
    private var hasLoadedOnce: Bool = false
    private var activeIndex: Int?
    private var dropHighlightIndexPath: IndexPath?
    private var dropHighlightHero: Bool = false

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
        registerForDraggedTypes([.fileURL])

        heroContainer.cornerRadius = DesignTokens.radiusPanel
        heroContainer.borderWidth = 0.5
        heroImageView.imageScaling = .scaleProportionallyUpOrDown
        heroTitleLabel.font = DesignTokens.fontTitle(15)
        heroTitleLabel.alignment = .center
        heroTitleLabel.lineBreakMode = .byTruncatingMiddle
        heroMetaLabel.font = DesignTokens.fontMonoDigits(11.5)
        heroMetaLabel.alignment = .center

        for v: NSView in [heroImageView, heroTitleLabel, heroMetaLabel] {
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
        stripCollection.allowsEmptySelection = false
        stripCollection.allowsMultipleSelection = false
        stripCollection.backgroundColors = [.clear]
        stripCollection.register(GalleryStripItem.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("GalleryStripItem"))
        stripCollection.registerForDraggedTypes([.fileURL])
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.localSourceOperationMask, forLocal: true)
        stripCollection.setDraggingSourceOperationMask(FileDragDrop.externalSourceOperationMask, forLocal: false)

        stripCollection.onDoubleClickItem = { [weak self] ip in
            guard let self, let entry = self.entries[safe: ip.item] else { return }
            self.onOpen?(entry)
        }
        stripCollection.onStep = { [weak self] delta in
            self?.stepSelection(delta: delta)
        }
        stripCollection.onQuickLook = { [weak self] in self?.onQuickLook?() }
        stripCollection.onOpenSelected = { [weak self] in
            if let first = self?.selectedEntries.first { self?.onOpen?(first) }
        }
        stripCollection.onGoUp = { [weak self] in self?.onGoUp?() }
        stripCollection.onDeleteRequested = { [weak self] in self?.onDeleteRequested?() }
        stripCollection.onRequestQuickFilter = { [weak self] in self?.onRequestQuickFilter?() }
        stripCollection.onFocused = { [weak self] in self?.onFocused?() }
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
        applyTheme()
    }

    public override func layout() {
        super.layout()
        let stripH: CGFloat = 104
        let pad: CGFloat = 14
        stripScroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: stripH)
        let heroH = max(120, bounds.height - stripH - pad * 2)
        heroContainer.frame = NSRect(x: pad, y: stripH + pad, width: max(120, bounds.width - pad * 2), height: heroH)

        let hw = heroContainer.bounds.width
        let hh = heroContainer.bounds.height
        heroMetaLabel.frame = NSRect(x: 16, y: 12, width: hw - 32, height: 16)
        heroTitleLabel.frame = NSRect(x: 16, y: 30, width: hw - 32, height: 20)
        heroImageView.frame = NSRect(x: 20, y: 58, width: max(40, hw - 40), height: max(40, hh - 74))

        if let flow = stripCollection.collectionViewLayout as? NSCollectionViewFlowLayout {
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
        heroContainer.backgroundColor = theme.surfaceBackground
        heroContainer.borderColor = theme.hairline
        heroTitleLabel.textColor = theme.inkPrimary
        heroMetaLabel.textColor = theme.inkSecondary
        stripCollection.reloadData()
    }

    public func focusStrip() {
        window?.makeFirstResponder(stripCollection)
    }

    public func setEntries(_ newEntries: [FileEntry]) {
        if hasLoadedOnce && newEntries == entries {
            return
        }
        hasLoadedOnce = true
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
            activeIndex = nil
            heroImageView.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
            heroTitleLabel.stringValue = "空目录"
            heroMetaLabel.stringValue = ""
            onSelectionChanged?([])
        }
    }

    public func selectURLs(_ urls: Set<URL>) {
        guard let first = urls.first,
              let idx = entries.firstIndex(where: { $0.url.standardizedFileURL.path == first.standardizedFileURL.path }) else {
            return
        }
        let ip = IndexPath(item: idx, section: 0)
        stripCollection.selectionIndexPaths = [ip]
        stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        updateHero(index: idx)
        refreshVisibleSelections()
    }

    private func stepSelection(delta: Int) {
        guard !entries.isEmpty else { return }
        let current = activeIndex ?? 0
        let next = max(0, min(entries.count - 1, current + delta))
        let ip = IndexPath(item: next, section: 0)
        stripCollection.selectionIndexPaths = [ip]
        stripCollection.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        updateHero(index: next)
        refreshVisibleSelections()
        onSelectionChanged?(selectedEntries)
    }

    private func refreshVisibleSelections() {
        let sel = stripCollection.selectionIndexPaths
        for ip in stripCollection.indexPathsForVisibleItems() {
            if let cell = stripCollection.item(at: ip) as? GalleryStripItem, let e = entries[safe: ip.item] {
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
        heroMetaLabel.stringValue = "\(entry.localizedKind) · \(entry.formattedSize) · \(entry.formattedDate)"
        let targetID = entry.id
        heroImageView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 128)
        ThumbnailService.shared.thumbnail(for: entry, size: 320) { [weak self] img in
            guard let self, let idx = self.activeIndex, self.entries[safe: idx]?.id == targetID else { return }
            self.heroImageView.image = img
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
        stripItem.configure(entry: entry, selected: selected)
        stripItem.setDropTarget(dropHighlightIndexPath == indexPath, selected: selected, entry: entry)
        return stripItem
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let first = indexPaths.first {
            updateHero(index: first.item)
        }
        for ip in collectionView.indexPathsForVisibleItems() {
            if let cell = collectionView.item(at: ip) as? GalleryStripItem, let e = entries[safe: ip.item] {
                cell.updateSelected(collectionView.selectionIndexPaths.contains(ip), entry: e)
            }
        }
        onSelectionChanged?(selectedEntries)
    }

    public func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.contains { entries[safe: $0.item]?.isRemote == false }
    }

    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let entry = entries[safe: indexPath.item], !entry.isRemote else { return nil }
        return entry.url as NSURL
    }

    public func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        guard !urls.isEmpty else {
            clearDropHighlights()
            return []
        }

        let ip = proposedIndexPath.pointee as IndexPath
        let targetDir: URL?
        let highlightIP: IndexPath?
        let highlightHero: Bool
        if dropOperation.pointee == .on, let entry = entries[safe: ip.item], entry.isDirectory && !entry.isRemote {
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

        let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        if op.isEmpty {
            clearDropHighlights()
            return []
        }

        dropHighlightIndexPath = highlightIP
        dropHighlightHero = highlightHero
        refreshDropHighlights()
        return op
    }

    public func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        defer { clearDropHighlights() }
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        guard !urls.isEmpty else { return false }

        let target: URL?
        if dropOperation == .on, let entry = entries[safe: indexPath.item], entry.isDirectory && !entry.isRemote {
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

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        clearDropHighlights()
    }
}

private final class GalleryFilmstripCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onStep: ((Int) -> Void)?
    var onQuickLook: (() -> Void)?
    var onOpenSelected: (() -> Void)?
    var onGoUp: (() -> Void)?
    var onDeleteRequested: (() -> Void)?
    var onRequestQuickFilter: (() -> Void)?
    var onFocused: (() -> Void)?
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
        super.draggingExited(sender)
        onDropEnded?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        onDropEnded?()
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        super.concludeDragOperation(sender)
        onDropEnded?()
    }

    override func mouseDown(with event: NSEvent) {
        onFocused?()
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let pt = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: pt) { onDoubleClickItem?(ip) }
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 123 where flags.isEmpty: onStep?(-1)
        case 124 where flags.isEmpty: onStep?(1)
        case 49 where flags.isEmpty: onQuickLook?()
        case 36 where flags.isEmpty, 125 where flags.contains(.command): onOpenSelected?()
        case 126 where flags.contains(.command): onGoUp?()
        case 51 where flags.contains(.command): onDeleteRequested?()
        case 44 where flags.isEmpty: onRequestQuickFilter?()
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
public final class GalleryStripItem: NSCollectionViewItem {
    private let card = BackgroundView(frame: .zero)
    private let thumb = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var currentEntryID = ""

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

    public func configure(entry: FileEntry, selected: Bool) {
        currentEntryID = entry.id
        let targetID = entry.id
        thumb.image = ThumbnailService.shared.immediateIcon(for: entry, size: 48)
        ThumbnailService.shared.thumbnail(for: entry, size: 80) { [weak self] img in
            guard let self, self.currentEntryID == targetID else { return }
            self.thumb.image = img
        }
        nameLabel.stringValue = entry.name
        nameLabel.textColor = AppState.shared.resolvedTheme.inkPrimary
        updateSelected(selected, entry: entry)
    }

    public func updateSelected(_ selected: Bool, entry: FileEntry) {
        let theme = AppState.shared.resolvedTheme
        card.backgroundColor = selected ? theme.rowSelected : .clear
        card.borderWidth = selected ? 1.5 : 0
        card.borderColor = selected ? theme.accent : .clear
    }

    public func setDropTarget(_ highlighted: Bool, selected: Bool, entry: FileEntry) {
        if highlighted {
            let theme = AppState.shared.resolvedTheme
            card.backgroundColor = theme.accent.withAlphaComponent(0.14)
            card.borderWidth = 1.8
            card.borderColor = theme.accent
        } else {
            updateSelected(selected, entry: entry)
        }
    }
}
