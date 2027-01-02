import AppKit
import Foundation
import ImageIO

/// Native AppKit Bookmarks workspace hosted inside `FileBrowserView` for `gotoo-bookmarks://` locations.
/// Supports Grid, Headlines, Masonry, and List layouts, content-type and tag filtering,
/// sorting, `Cmd+V` clipboard URL paste, inline tag editing, and drag-to-collection.
@MainActor
public final class BookmarksView: GotooFocusableView, NSTextFieldDelegate, GotooThemeable, TextScaleResponsive {
    public var onOpenURL: ((URL) -> Void)?
    public var onToggleStar: ((UUID) -> Void)?
    public var onEditTitle: ((UUID, String) -> Void)?
    public var onEditTags: ((UUID, [String]) -> Void)?
    public var onAssignCollection: ((UUID, UUID?) -> Void)?
    public var onToggleCollection: ((UUID, UUID) -> Void)?
    public var onPinToProjectHub: ((URL, UUID) -> Void)?
    public var onAddLink: ((URL, UUID?) -> Void)?
    public var onRemoveBookmark: ((UUID) -> Void)?
    public var onUndoRemoveRequested: (() -> Bool)?
    public var onEnableGlobalCaptureRequested: (() -> Void)?
    public var isGlobalCaptureActiveProvider: () -> Bool = {
        AppState.shared.settings.enableGlobalBookmarkCapture && GlobalBookmarkCaptureService.shared.isRegistered
    }
    public var clipboardURLProvider: () -> URL? = {
        GlobalBookmarkCaptureService.extractWebURL()
    }
    public var onPasteURLRequested: ((UUID?) -> Void)?
    public var onDropWebURLs: (([URL], UUID?) -> Void)?
    public var onLayoutModeChanged: ((BookmarkLayoutMode) -> Void)?
    public var onSortOrderChanged: ((BookmarkSortOrder) -> Void)?
    public var onCreateCollectionRequested: (() -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var currentTarget: BookmarksLocationURL.Target = .all
    public private(set) var activeFilter: BookmarkFilterKind = .all
    public private(set) var activeTagFilter: String?
    public private(set) var inlineQuery: String = ""
    public private(set) var layoutMode: BookmarkLayoutMode = .grid
    public private(set) var sortOrder: BookmarkSortOrder = .dateAdded
    public private(set) var selectedBookmarkID: UUID?
    public private(set) var typographyTier: TypographyTier = .standard

    public var displayedBookmarksForTesting: [SavedBookmark] { displayedBookmarks }
    internal var cardViewsForTesting: [BookmarkItemCardView] {
        mountedCardsByIndex.keys.sorted().compactMap { mountedCardsByIndex[$0] }
    }
    internal var cardFramesForTesting: [NSRect] { cardFrames }
    internal var mountedCardCountForTesting: Int { mountedCardsByIndex.count }
    internal var reusablePoolCountForTesting: Int { reusableCardPool.count }
    internal private(set) var cardReloadCountForTesting: Int = 0
    internal private(set) var cardCreationCountForTesting: Int = 0
    internal var filterDebounceDurationForTesting: Duration = .milliseconds(120)
    internal var previewLoaderForTesting: BookmarkPreviewImageLoader {
        get { previewLoader }
        set { previewLoader = newValue }
    }
    internal var headerContainerForTesting: NSView { headerContainer }
    internal var filterContainerForTesting: NSView { filterContainer }
    internal var filterFieldForTesting: GotooFocusAwareTextField { filterField }
    internal var sortButtonForTesting: GotooPillButton { sortBtn }
    internal var tagButtonsForTesting: [(tag: String, button: GotooPillButton)] { tagButtons }
    internal var tagOverflowButtonForTesting: GotooPillButton? { tagOverflowButton }
    internal var overflowTagsForTesting: [String] { overflowTags }
    internal var clearFiltersButtonForTesting: GotooPillButton { clearFiltersBtn }
    internal var enableGlobalCaptureButtonForTesting: GotooPillButton { enableGlobalCaptureBtn }
    internal var addLinkButtonForTesting: GotooPillButton { addLinkBtn }
    internal var isAddLinkBarVisibleForTesting: Bool { isAddLinkBarVisible }
    internal var addLinkFieldForTesting: GotooFocusAwareTextField { addLinkField }
    internal var addLinkCollectionPopupForTesting: GotooPopUpButton { addLinkCollectionPopup }
    internal var addLinkErrorTextForTesting: String { addLinkErrorLabel.stringValue }
    internal var emptyHintTextForTesting: String { emptyHintLabel.stringValue }
    internal var emptyTitleLabelForTesting: NSTextField { emptyTitleLabel }
    internal var emptyHintLabelForTesting: NSTextField { emptyHintLabel }
    internal var emptyStateBoxForTesting: NSView { emptyStateBox }
    internal var pasteButtonForTesting: GotooPillButton { pasteBtn }
    internal var layoutButtonsForTesting: [(mode: BookmarkLayoutMode, button: GotooPillButton)] { layoutButtons }
    internal var filterButtonsForTesting: [(filter: BookmarkFilterKind, button: GotooPillButton)] { filterButtons }
    internal var pasteboardForTesting: NSPasteboard?
    internal var onContextMenuPopUpForTesting: ((NSMenu, BookmarkItemCardView) -> Void)?
    internal private(set) var lastScrolledRectForTesting: NSRect?
    internal var cardBorderWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }

    private struct UpdateSnapshot: Equatable {
        let target: BookmarksLocationURL.Target
        let webBookmarks: [SavedBookmark]
        let collections: [BookmarkCollection]
        let projectHubs: [ProjectHub]
        let layoutMode: BookmarkLayoutMode
        let sortOrder: BookmarkSortOrder
    }

    private struct TagButtonsSnapshot: Equatable {
        let availableTags: [String]
        let overflowTags: [String]
        let activeTagFilterLowercased: String?
    }

    private var lastUpdateSnapshot: UpdateSnapshot?
    private var lastTagButtonsSnapshot: TagButtonsSnapshot?
    private var allWebBookmarks: [SavedBookmark] = []
    private var collections: [BookmarkCollection] = []
    private var projectHubs: [ProjectHub] = []
    private var displayedBookmarks: [SavedBookmark] = []
    private var availableTags: [String] = []
    private var overflowTags: [String] = []
    private var isFilterFocused = false
    private var isAddLinkFieldFocused = false
    private var isAddLinkBarVisible = false
    private var addLinkSelectedCollectionID: UUID?
    private var isDropTargeted = false
    private var filterDebounceTask: Task<Void, Never>?
    private var previewLoader: BookmarkPreviewImageLoader = .shared

    private let headerContainer = BackgroundView(frame: .zero)
    private let scopeIconView = GotooCenteredSymbolView(symbol: "bookmark.fill", pointSize: 16, weight: .semibold)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(15))
    private let countBadgeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .center)

    private let filterContainer = BackgroundView(frame: .zero)
    private let filterIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 11.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("bookmarks.filter.accessibility", defaultValue: "Filter bookmarks")
    )
    private let filterField = GotooFocusAwareTextField(frame: .zero)

    private let addLinkBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.action.addLink", defaultValue: "Add Link"),
        symbol: "plus",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.action.addLink.tooltip", defaultValue: "Add a web link inline (⇧⌘L)")
    )
    private let pasteBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.action.pasteURL", defaultValue: "Paste URL"),
        symbol: "link.badge.plus",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.action.pasteURL.tooltip", defaultValue: "Paste web URL from clipboard (⌘V)")
    )
    private let sortBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.sort.dateAdded", defaultValue: "Date Added"),
        symbol: "arrow.up.arrow.down",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.sort.tooltip", defaultValue: "Sort bookmarks")
    )
    private var layoutButtons: [(mode: BookmarkLayoutMode, button: GotooPillButton)] = []

    private let addLinkBar = BackgroundView(frame: .zero)
    private let addLinkFieldContainer = BackgroundView(frame: .zero)
    private let addLinkIcon = GotooCenteredSymbolView(
        symbol: "link",
        pointSize: 11.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("bookmarks.addLink.urlAccessibility", defaultValue: "Web link URL")
    )
    private let addLinkField = GotooFocusAwareTextField(frame: .zero)
    private let addLinkClipboardBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.addLink.fromClipboard", defaultValue: "Clipboard"),
        symbol: "doc.on.clipboard",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.addLink.fromClipboardTooltip", defaultValue: "Fill URL from clipboard")
    )
    private let addLinkCollectionPopup = GotooPopUpButton(frame: .zero)
    private let addLinkSaveBtn = GotooPillButton(
        title: GotooL10n.text("common.save", defaultValue: "Save"),
        symbol: "checkmark",
        style: .accent,
        tooltip: GotooL10n.text("bookmarks.addLink.saveTooltip", defaultValue: "Save web link to bookmarks (↵)")
    )
    private let addLinkCloseBtn = GotooPillButton(
        title: "",
        symbol: "xmark",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("bookmarks.addLink.closeTooltip", defaultValue: "Close Add Link bar (Esc)")
    )
    private let addLinkErrorLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11))

    private let filterBar = NSView(frame: .zero)
    private var filterButtons: [(filter: BookmarkFilterKind, button: GotooPillButton)] = []
    private let tagStrip = NSView(frame: .zero)
    private var tagButtons: [(tag: String, button: GotooPillButton)] = []
    private var tagOverflowButton: GotooPillButton?
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private var cardFrames: [NSRect] = []
    private var mountedCardsByIndex: [Int: BookmarkItemCardView] = [:]
    private var reusableCardPool: [BookmarkItemCardView] = []
    private var needsReconfigureMountedCards = false
    private static let maxReusableCardPoolCount = 64

    private let emptyStateBox = NSView(frame: .zero)
    private let emptyIconView = GotooCenteredSymbolView(symbol: "bookmark", pointSize: 28, weight: .regular)
    private let emptyTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(14), alignment: .center)
    private let emptyHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12), alignment: .center)
    private let clearFiltersBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.action.clearFilters", defaultValue: "Clear Filters"),
        symbol: "line.3.horizontal.decrease.circle",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.action.clearFilters.tooltip", defaultValue: "Reset search query and active filters (Esc)")
    )
    private let enableGlobalCaptureBtn = GotooPillButton(
        title: GotooL10n.text("bookmarks.action.enableGlobalCapture", defaultValue: "Enable Global Capture"),
        symbol: "keyboard",
        style: .neutral,
        tooltip: GotooL10n.text("bookmarks.action.enableGlobalCapture.tooltip", defaultValue: "Enable global bookmark shortcut ⌃⌥⌘B")
    )

    public override var isFlipped: Bool { true }
    public override var requiresFullKeyboardAccess: Bool { false }
    public override var acceptsFirstResponder: Bool {
        isKeyboardFocusable && !isHiddenOrHasHiddenAncestor
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            announcementService.cancelPending(for: .bookmarks)
        }
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes(FileDragDrop.acceptedBookmarkAndHubDraggedTypes)

        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel(BookmarksLocationURL.localizedTitle)

        headerContainer.cornerRadius = DesignTokens.radiusNone
        addSubview(headerContainer)

        headerContainer.addSubview(scopeIconView)
        headerContainer.addSubview(titleLabel)
        headerContainer.addSubview(countBadgeLabel)

        filterContainer.cornerRadius = DesignTokens.radiusPill
        filterContainer.addSubview(filterIcon)
        filterField.font = DesignTokens.fontSmall(12)
        filterField.placeholderString = GotooL10n.text("bookmarks.filter.placeholder", defaultValue: "Filter by keyword or #tag…")
        filterField.setAccessibilityLabel(GotooL10n.text("bookmarks.filter.accessibility", defaultValue: "Filter bookmarks"))
        filterField.delegate = self
        filterField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isFilterFocused = focused
            self.applyFilterContainerTheme()
        }
        filterContainer.addSubview(filterField)
        headerContainer.addSubview(filterContainer)

        addLinkBtn.target = self
        addLinkBtn.action = #selector(handleAddLinkButtonClicked)
        addLinkBtn.setAccessibilityLabel(GotooL10n.text("bookmarks.action.addLink", defaultValue: "Add Link"))
        headerContainer.addSubview(addLinkBtn)

        pasteBtn.target = self
        pasteBtn.action = #selector(handlePasteClicked)
        pasteBtn.setAccessibilityLabel(GotooL10n.text("bookmarks.action.pasteURL", defaultValue: "Paste URL"))
        headerContainer.addSubview(pasteBtn)

        sortBtn.target = self
        sortBtn.action = #selector(handleSortClicked)
        sortBtn.setAccessibilityLabel(GotooL10n.text("bookmarks.sort.tooltip", defaultValue: "Sort bookmarks"))
        headerContainer.addSubview(sortBtn)

        for (index, mode) in BookmarkLayoutMode.allCases.enumerated() {
            let label = Self.localizedTitle(for: mode)
            let isActive = (mode == layoutMode)
            let btn = GotooPillButton(
                title: label,
                symbol: Self.symbolName(for: mode),
                style: isActive ? .accent : .neutral,
                tooltip: label,
                isToggleable: true
            )
            btn.isToggledOn = isActive
            btn.tag = index
            btn.target = self
            btn.action = #selector(handleLayoutClicked(_:))
            btn.setAccessibilityLabel(label)
            headerContainer.addSubview(btn)
            layoutButtons.append((mode, btn))
        }

        addLinkBar.cornerRadius = DesignTokens.radiusControl
        addLinkBar.isHidden = true
        addLinkFieldContainer.cornerRadius = DesignTokens.radiusPill
        addLinkFieldContainer.addSubview(addLinkIcon)
        addLinkField.font = DesignTokens.fontSmall(12)
        addLinkField.placeholderString = GotooL10n.text("bookmarks.addLink.placeholder", defaultValue: "https://example.com")
        addLinkField.setAccessibilityLabel(GotooL10n.text("bookmarks.addLink.urlAccessibility", defaultValue: "Web link URL"))
        addLinkField.delegate = self
        addLinkField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isAddLinkFieldFocused = focused
            self.applyAddLinkBarTheme()
        }
        addLinkFieldContainer.addSubview(addLinkField)
        addLinkBar.addSubview(addLinkFieldContainer)

        addLinkClipboardBtn.target = self
        addLinkClipboardBtn.action = #selector(handlePrefillFromClipboardClicked)
        addLinkClipboardBtn.setAccessibilityLabel(
            GotooL10n.text("bookmarks.addLink.fromClipboardTooltip", defaultValue: "Fill URL from clipboard")
        )
        addLinkBar.addSubview(addLinkClipboardBtn)

        addLinkCollectionPopup.setAccessibilityLabel(
            GotooL10n.text("bookmarks.addLink.collectionAccessibility", defaultValue: "Destination collection")
        )
        addLinkCollectionPopup.onSelect = { [weak self] idx, _ in
            guard let self else { return }
            if idx <= 0 {
                self.addLinkSelectedCollectionID = nil
            } else {
                let colIdx = idx - 1
                self.addLinkSelectedCollectionID = self.collections.indices.contains(colIdx) ? self.collections[colIdx].id : nil
            }
        }
        addLinkBar.addSubview(addLinkCollectionPopup)

        addLinkSaveBtn.target = self
        addLinkSaveBtn.action = #selector(handleSubmitAddLinkClicked)
        addLinkSaveBtn.setAccessibilityLabel(GotooL10n.text("common.save", defaultValue: "Save"))
        addLinkBar.addSubview(addLinkSaveBtn)

        addLinkCloseBtn.target = self
        addLinkCloseBtn.action = #selector(handleCloseAddLinkClicked)
        addLinkCloseBtn.setAccessibilityLabel(GotooL10n.text("common.cancel", defaultValue: "Cancel"))
        addLinkBar.addSubview(addLinkCloseBtn)

        addLinkErrorLabel.lineBreakMode = .byTruncatingTail
        addLinkErrorLabel.isHidden = true
        addLinkBar.addSubview(addLinkErrorLabel)
        addSubview(addLinkBar)

        addSubview(filterBar)
        for (index, filter) in BookmarkFilterKind.allCases.enumerated() {
            let label = Self.localizedTitle(for: filter)
            let isActive = (filter == activeFilter)
            let btn = GotooPillButton(
                title: label,
                symbol: Self.symbolName(for: filter),
                style: isActive ? .accent : .neutral,
                tooltip: label,
                isToggleable: true
            )
            btn.isToggledOn = isActive
            btn.tag = index
            btn.target = self
            btn.action = #selector(handleFilterClicked(_:))
            btn.setAccessibilityLabel(label)
            filterBar.addSubview(btn)
            filterButtons.append((filter, btn))
        }

        tagStrip.isHidden = true
        addSubview(tagStrip)
        addSubview(headerDivider)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        addSubview(scrollView)

        emptyTitleLabel.maximumNumberOfLines = 0
        emptyTitleLabel.lineBreakMode = .byWordWrapping
        emptyHintLabel.maximumNumberOfLines = 0
        emptyHintLabel.lineBreakMode = .byWordWrapping
        clearFiltersBtn.target = self
        clearFiltersBtn.action = #selector(handleClearFiltersClicked)
        clearFiltersBtn.setAccessibilityLabel(GotooL10n.text("bookmarks.action.clearFilters", defaultValue: "Clear Filters"))
        clearFiltersBtn.isHidden = true
        enableGlobalCaptureBtn.target = self
        enableGlobalCaptureBtn.action = #selector(handleEnableGlobalCaptureClicked)
        enableGlobalCaptureBtn.setAccessibilityLabel(
            GotooL10n.text("bookmarks.action.enableGlobalCapture", defaultValue: "Enable Global Capture")
        )
        enableGlobalCaptureBtn.isHidden = true
        emptyStateBox.addSubview(emptyIconView)
        emptyStateBox.addSubview(emptyTitleLabel)
        emptyStateBox.addSubview(emptyHintLabel)
        emptyStateBox.addSubview(clearFiltersBtn)
        emptyStateBox.addSubview(enableGlobalCaptureBtn)
        addSubview(emptyStateBox)

        applyTheme()
    }

    // MARK: - Public Update API

    public func update(
        target: BookmarksLocationURL.Target,
        bookmarks: [SavedBookmark],
        collections: [BookmarkCollection],
        projectHubs: [ProjectHub] = [],
        layoutMode: BookmarkLayoutMode,
        sortOrder: BookmarkSortOrder
    ) {
        let webBookmarks = bookmarks.filter(\.isWebLink)
        let snapshot = UpdateSnapshot(
            target: target,
            webBookmarks: webBookmarks,
            collections: collections,
            projectHubs: projectHubs,
            layoutMode: layoutMode,
            sortOrder: sortOrder
        )
        if snapshot == lastUpdateSnapshot {
            return
        }
        lastUpdateSnapshot = snapshot

        let targetChanged = (currentTarget != target)
        currentTarget = target
        allWebBookmarks = webBookmarks
        self.collections = collections
        self.projectHubs = projectHubs
        self.layoutMode = layoutMode
        self.sortOrder = sortOrder

        if targetChanged {
            announcementService.cancelPending(for: .bookmarks)
            if target == .favourites {
                activeFilter = .favourites
            } else if activeFilter == .favourites {
                activeFilter = .all
            }
            activeTagFilter = nil
            if !isAddLinkBarVisible {
                addLinkSelectedCollectionID = activeCollectionID
            }
        }
        if let selectedCol = addLinkSelectedCollectionID,
            !collections.contains(where: { $0.id == selectedCol })
        {
            addLinkSelectedCollectionID = activeCollectionID
        }

        syncHeaderChrome()
        syncAddLinkCollectionPopup()
        syncLayoutButtons()
        syncFilterButtons()
        rebuildTagButtons()
        reloadDisplayedBookmarks(announce: false)
    }

    private func syncLastUpdateSnapshotDisplayPreferences() {
        guard let previous = lastUpdateSnapshot else { return }
        lastUpdateSnapshot = UpdateSnapshot(
            target: previous.target,
            webBookmarks: previous.webBookmarks,
            collections: previous.collections,
            projectHubs: previous.projectHubs,
            layoutMode: layoutMode,
            sortOrder: sortOrder
        )
    }

    public func openAddLinkBar(prefillFromClipboardIfEmpty: Bool = false) {
        if !isAddLinkBarVisible {
            isAddLinkBarVisible = true
            addLinkSelectedCollectionID = activeCollectionID
            addLinkErrorLabel.stringValue = ""
            addLinkErrorLabel.isHidden = true
            addLinkBar.isHidden = false
            syncAddLinkCollectionPopup()
        }
        if prefillFromClipboardIfEmpty,
            addLinkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let url = clipboardURLProvider()
        {
            addLinkField.stringValue = url.absoluteString
        }
        addLinkBtn.style = .accent
        needsLayout = true
        window?.makeFirstResponder(addLinkField)
    }

    public func closeAddLinkBar() {
        guard isAddLinkBarVisible else { return }
        isAddLinkBarVisible = false
        addLinkBar.isHidden = true
        addLinkField.stringValue = ""
        addLinkErrorLabel.stringValue = ""
        addLinkErrorLabel.isHidden = true
        addLinkBtn.style = .neutral
        needsLayout = true
        window?.makeFirstResponder(self)
    }

    internal func setAddLinkSelectedCollectionForTesting(_ collectionID: UUID?) {
        addLinkSelectedCollectionID = collectionID
        syncAddLinkCollectionPopup()
    }

    @discardableResult
    internal func prefillAddLinkFromClipboardForTesting() -> Bool {
        prefillAddLinkFromClipboard()
    }

    @discardableResult
    internal func submitAddLinkForTesting() -> Bool {
        submitAddLink()
    }

    public func focusSearchField() {
        window?.makeFirstResponder(filterField)
    }

    public func selectFilterForTesting(_ filter: BookmarkFilterKind) {
        activeFilter = filter
        syncFilterButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    public func selectLayoutForTesting(_ mode: BookmarkLayoutMode) {
        layoutMode = mode
        syncLastUpdateSnapshotDisplayPreferences()
        syncLayoutButtons()
        reloadDisplayedBookmarks(announce: false)
    }

    public func selectSortForTesting(_ order: BookmarkSortOrder) {
        sortOrder = order
        syncLastUpdateSnapshotDisplayPreferences()
        syncHeaderChrome()
        reloadDisplayedBookmarks(announce: false)
    }

    public func setInlineQueryForTesting(_ query: String) {
        filterDebounceTask?.cancel()
        filterDebounceTask = nil
        inlineQuery = query
        filterField.stringValue = query
        reloadDisplayedBookmarks(announce: true)
    }

    public func selectTagForTesting(_ tag: String?) {
        activeTagFilter = tag
        rebuildTagButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    internal func makeTagEditorInputForTesting(for bookmark: SavedBookmark) -> NSTextField {
        makeTagEditorInput(for: bookmark)
    }

    internal func buildOverflowTagsMenuForTesting() -> NSMenu {
        buildOverflowTagsMenu()
    }

    internal func scrollToOffsetForTesting(_ y: CGFloat) {
        let maxY = max(0, documentView.frame.height - scrollView.contentView.bounds.height)
        let clampedY = min(max(0, y), maxY)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        syncVisibleCards()
    }

    public var activeCollectionID: UUID? {
        if case .collection(let id) = currentTarget {
            return id
        }
        return nil
    }

    // MARK: - Actions

    @objc private func handleAddLinkButtonClicked() {
        onFocused?()
        if isAddLinkBarVisible {
            closeAddLinkBar()
        } else {
            openAddLinkBar()
        }
    }

    @objc private func handlePrefillFromClipboardClicked() {
        onFocused?()
        _ = prefillAddLinkFromClipboard()
    }

    @objc private func handleSubmitAddLinkClicked() {
        onFocused?()
        _ = submitAddLink()
    }

    @objc private func handleCloseAddLinkClicked() {
        onFocused?()
        closeAddLinkBar()
    }

    @discardableResult
    private func prefillAddLinkFromClipboard() -> Bool {
        guard let url = clipboardURLProvider() else {
            addLinkErrorLabel.stringValue = GotooL10n.text(
                "bookmarks.status.noClipboardURL",
                defaultValue: "No valid http/https URL found on clipboard"
            )
            addLinkErrorLabel.isHidden = false
            needsLayout = true
            return false
        }
        addLinkField.stringValue = url.absoluteString
        addLinkErrorLabel.stringValue = ""
        addLinkErrorLabel.isHidden = true
        needsLayout = true
        window?.makeFirstResponder(addLinkField)
        return true
    }

    @discardableResult
    private func submitAddLink() -> Bool {
        let raw = addLinkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = GlobalBookmarkCaptureService.parseWebURL(from: raw) else {
            addLinkErrorLabel.stringValue = GotooL10n.text(
                "bookmarks.addLink.invalidURL",
                defaultValue: "Enter a valid http:// or https:// URL"
            )
            addLinkErrorLabel.isHidden = false
            needsLayout = true
            return false
        }
        let targetCollectionID = addLinkSelectedCollectionID
        addLinkErrorLabel.stringValue = ""
        addLinkErrorLabel.isHidden = true
        onAddLink?(url, targetCollectionID)
        closeAddLinkBar()
        return true
    }

    private func syncAddLinkCollectionPopup() {
        let noCollectionTitle = GotooL10n.text("bookmarks.menu.unassigned", defaultValue: "No Collection")
        let titles = [noCollectionTitle] + collections.map(\.name)
        var selectedIdx = 0
        if let targetID = addLinkSelectedCollectionID,
            let colIdx = collections.firstIndex(where: { $0.id == targetID })
        {
            selectedIdx = colIdx + 1
        }
        addLinkCollectionPopup.setItems(titles, selectedIndex: selectedIdx)
    }

    @objc private func handlePasteClicked() {
        onFocused?()
        onPasteURLRequested?(activeCollectionID)
    }

    @objc private func handleSortClicked() {
        onFocused?()
        let menu = NSMenu(title: GotooL10n.text("bookmarks.sort.tooltip", defaultValue: "Sort bookmarks"))
        for order in BookmarkSortOrder.allCases {
            let item = NSMenuItem(
                title: Self.localizedTitle(for: order),
                action: #selector(handleSortMenuItemSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = order.rawValue
            item.state = (order == sortOrder) ? .on : .off
            menu.addItem(item)
        }
        let pt = NSPoint(x: 0, y: sortBtn.bounds.height + 4)
        menu.popUp(positioning: nil, at: pt, in: sortBtn)
    }

    @objc private func handleSortMenuItemSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let order = BookmarkSortOrder(rawValue: raw)
        else { return }
        sortOrder = order
        syncLastUpdateSnapshotDisplayPreferences()
        syncHeaderChrome()
        reloadDisplayedBookmarks()
        onSortOrderChanged?(order)
    }

    @objc private func handleLayoutClicked(_ sender: GotooPillButton) {
        onFocused?()
        let modes = BookmarkLayoutMode.allCases
        guard sender.tag >= 0, sender.tag < modes.count else { return }
        let selected = modes[sender.tag]
        guard layoutMode != selected else { return }
        layoutMode = selected
        syncLastUpdateSnapshotDisplayPreferences()
        syncLayoutButtons()
        reloadDisplayedBookmarks()
        onLayoutModeChanged?(selected)
    }

    @objc private func handleFilterClicked(_ sender: GotooPillButton) {
        onFocused?()
        let filters = BookmarkFilterKind.allCases
        guard sender.tag >= 0, sender.tag < filters.count else { return }
        activeFilter = filters[sender.tag]
        syncFilterButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    @objc private func handleTagChipClicked(_ sender: GotooPillButton) {
        onFocused?()
        guard sender.tag >= 0, sender.tag < tagButtons.count else { return }
        let tapped = tagButtons[sender.tag].tag
        if activeTagFilter?.caseInsensitiveCompare(tapped) == .orderedSame {
            activeTagFilter = nil
        } else {
            activeTagFilter = tapped
        }
        rebuildTagButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    @objc private func handleTagOverflowClicked(_ sender: GotooPillButton) {
        onFocused?()
        let menu = buildOverflowTagsMenu()
        let pt = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: pt, in: sender)
    }

    private func buildOverflowTagsMenu() -> NSMenu {
        let menu = NSMenu(title: GotooL10n.text("bookmarks.tags.moreTooltip", defaultValue: "Show more tags"))
        for tag in overflowTags {
            let item = NSMenuItem(
                title: "#\(tag)",
                action: #selector(handleOverflowTagSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = tag
            item.state = activeTagFilter?.caseInsensitiveCompare(tag) == .orderedSame ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func handleOverflowTagSelected(_ sender: NSMenuItem) {
        onFocused?()
        guard let selected = sender.representedObject as? String else { return }
        if activeTagFilter?.caseInsensitiveCompare(selected) == .orderedSame {
            activeTagFilter = nil
        } else {
            activeTagFilter = selected
        }
        rebuildTagButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    @objc private func handleClearFiltersClicked() {
        onFocused?()
        clearAllFilters()
    }

    @objc private func handleEnableGlobalCaptureClicked() {
        onFocused?()
        onEnableGlobalCaptureRequested?()
        updateEmptyState()
        needsLayout = true
    }

    public func clearAllFilters() {
        filterDebounceTask?.cancel()
        filterDebounceTask = nil
        inlineQuery = ""
        filterField.stringValue = ""
        activeTagFilter = nil
        activeFilter = defaultFilterForCurrentTarget
        syncFilterButtons()
        rebuildTagButtons()
        reloadDisplayedBookmarks(announce: true)
    }

    private var defaultFilterForCurrentTarget: BookmarkFilterKind {
        currentTarget == .favourites ? .favourites : .all
    }

    private var hasActiveFilters: Bool {
        !inlineQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || activeFilter != defaultFilterForCurrentTarget
            || activeTagFilter != nil
    }

    private var isFilterFieldFocused: Bool {
        isTextFieldFocused(filterField)
    }

    private var isAddLinkInputFocused: Bool {
        isTextFieldFocused(addLinkField)
    }

    private var isAnyTextFieldFocused: Bool {
        isFilterFieldFocused || isAddLinkInputFocused
    }

    private func isTextFieldFocused(_ field: NSTextField) -> Bool {
        if window?.firstResponder === field {
            return true
        }
        if let fieldEditor = window?.firstResponder as? NSTextView,
            fieldEditor.delegate as? NSTextField === field
        {
            return true
        }
        return false
    }

    public func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === filterField {
            let nextQuery = filterField.stringValue
            filterDebounceTask?.cancel()
            filterDebounceTask = nil
            if nextQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inlineQuery = nextQuery
                reloadDisplayedBookmarks(announce: true)
                return
            }
            let delay = filterDebounceDurationForTesting
            filterDebounceTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.filterDebounceTask = nil
                self.inlineQuery = nextQuery
                self.reloadDisplayedBookmarks(announce: true)
            }
            return
        }
        if (obj.object as? NSTextField) === addLinkField {
            if !addLinkErrorLabel.isHidden {
                addLinkErrorLabel.stringValue = ""
                addLinkErrorLabel.isHidden = true
                needsLayout = true
            }
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === filterField {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if hasActiveFilters {
                    clearAllFilters()
                }
                window?.makeFirstResponder(self)
                return true
            }
            return false
        }
        if control === addLinkField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                _ = submitAddLink()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                closeAddLinkBar()
                return true
            }
            return false
        }
        return false
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == [.command, .shift] && chars == "l" {
            onFocused?()
            openAddLinkBar()
            return true
        }
        if mods == .command && chars == "f" {
            onFocused?()
            focusSearchField()
            return true
        }
        if mods == .command && chars == "c" {
            if isAnyTextFieldFocused {
                return super.performKeyEquivalent(with: event)
            }
            if copySelectedBookmarkURL() {
                onFocused?()
                return true
            }
        }
        if mods == .command && chars == "v" {
            // Do not intercept Cmd+V if the user is typing inside an inline text field.
            if isAnyTextFieldFocused {
                return super.performKeyEquivalent(with: event)
            }
            onFocused?()
            onPasteURLRequested?(activeCollectionID)
            return true
        }
        if mods == .command && chars == "z" {
            if isAnyTextFieldFocused {
                return super.performKeyEquivalent(with: event)
            }
            if onUndoRemoveRequested?() == true {
                onFocused?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123:  // Left arrow
            onFocused?()
            moveSelection(.left)
        case 124:  // Right arrow
            onFocused?()
            moveSelection(.right)
        case 125:  // Down arrow
            onFocused?()
            moveSelection(.down)
        case 126:  // Up arrow
            onFocused?()
            moveSelection(.up)
        case 36, 76:  // Return / Enter
            openSelectedBookmark()
        case 51, 117:  // Backspace / Forward Delete
            removeSelectedBookmark()
        case 53:  // Escape
            cancelOperation(nil)
        case 109 where event.modifierFlags.contains(.shift):  // Shift+F10
            if !isAnyTextFieldFocused, presentContextMenuForSelectedCard(event: event) {
                return
            }
            super.keyDown(with: event)
        default:
            super.keyDown(with: event)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        if isAddLinkBarVisible {
            closeAddLinkBar()
            return
        }
        if isFilterFieldFocused {
            if hasActiveFilters {
                clearAllFilters()
            }
            window?.makeFirstResponder(self)
            return
        }
        if hasActiveFilters {
            clearAllFilters()
            return
        }
        super.cancelOperation(sender)
    }

    private enum NavigationDirection {
        case left
        case right
        case up
        case down
    }

    private func moveSelection(_ direction: NavigationDirection) {
        let count = displayedBookmarks.count
        guard count > 0 else { return }

        guard let currentID = selectedBookmarkID,
            let currentIndex = displayedBookmarks.firstIndex(where: { $0.id == currentID })
        else {
            selectBookmark(at: 0)
            return
        }

        let nextIndex: Int
        switch layoutMode {
        case .list, .headlines:
            switch direction {
            case .up, .left:
                nextIndex = max(0, currentIndex - 1)
            case .down, .right:
                nextIndex = min(count - 1, currentIndex + 1)
            }
        case .grid:
            let cols = gridColumnCount(minCardWidth: 220)
            switch direction {
            case .left:
                nextIndex = max(0, currentIndex - 1)
            case .right:
                nextIndex = min(count - 1, currentIndex + 1)
            case .up:
                nextIndex = currentIndex >= cols ? currentIndex - cols : currentIndex
            case .down:
                nextIndex = currentIndex + cols < count ? currentIndex + cols : currentIndex
            }
        case .masonry:
            nextIndex = nextMasonryIndex(from: currentIndex, direction: direction)
        }
        selectBookmark(at: nextIndex)
    }

    private func gridColumnCount(minCardWidth: CGFloat) -> Int {
        let pad: CGFloat = 16
        let viewportW = scrollView.frame.width > 0 ? scrollView.frame.width : bounds.width
        let usableW = max(180, viewportW - pad * 2)
        let gap: CGFloat = 12
        return max(1, min(4, Int(floor((usableW + gap) / (minCardWidth + gap)))))
    }

    private func nextMasonryIndex(from currentIndex: Int, direction: NavigationDirection) -> Int {
        let count = displayedBookmarks.count
        guard cardFrames.count == count,
            cardFrames.allSatisfy({ $0.width > 0 && $0.height > 0 })
        else {
            let cols = gridColumnCount(minCardWidth: 210)
            switch direction {
            case .left: return max(0, currentIndex - 1)
            case .right: return min(count - 1, currentIndex + 1)
            case .up: return currentIndex >= cols ? currentIndex - cols : currentIndex
            case .down: return currentIndex + cols < count ? currentIndex + cols : currentIndex
            }
        }

        let currentFrame = cardFrames[currentIndex]
        switch direction {
        case .up:
            let above = cardFrames.enumerated().filter { idx, frame in
                idx != currentIndex
                    && abs(frame.midX - currentFrame.midX) < 4
                    && frame.minY < currentFrame.minY
            }
            return above.max(by: { $0.element.minY < $1.element.minY })?.offset ?? currentIndex
        case .down:
            let below = cardFrames.enumerated().filter { idx, frame in
                idx != currentIndex
                    && abs(frame.midX - currentFrame.midX) < 4
                    && frame.minY > currentFrame.minY
            }
            return below.min(by: { $0.element.minY < $1.element.minY })?.offset ?? currentIndex
        case .left:
            let leftCards = cardFrames.enumerated().filter { idx, frame in
                idx != currentIndex && frame.midX < currentFrame.midX - 4
            }
            guard let nearestColX = leftCards.map(\.element.midX).max() else {
                return max(0, currentIndex - 1)
            }
            let columnCandidates = leftCards.filter { abs($0.element.midX - nearestColX) < 4 }
            return columnCandidates.min {
                abs($0.element.midY - currentFrame.midY) < abs($1.element.midY - currentFrame.midY)
            }?.offset ?? currentIndex
        case .right:
            let rightCards = cardFrames.enumerated().filter { idx, frame in
                idx != currentIndex && frame.midX > currentFrame.midX + 4
            }
            guard let nearestColX = rightCards.map(\.element.midX).min() else {
                return min(count - 1, currentIndex + 1)
            }
            let columnCandidates = rightCards.filter { abs($0.element.midX - nearestColX) < 4 }
            return columnCandidates.min {
                abs($0.element.midY - currentFrame.midY) < abs($1.element.midY - currentFrame.midY)
            }?.offset ?? currentIndex
        }
    }

    private func selectBookmark(at index: Int) {
        guard index >= 0, index < displayedBookmarks.count else { return }
        selectedBookmarkID = displayedBookmarks[index].id
        syncCardSelection()
        scrollCardIntoView(at: index)
    }

    private func syncCardSelection() {
        for existing in mountedCardsByIndex.values {
            existing.setSelected(existing.bookmark.id == selectedBookmarkID)
        }
    }

    private func scrollCardIntoView(at index: Int) {
        guard index >= 0, index < cardFrames.count else { return }
        let cardFrame = cardFrames[index]
        let padded = cardFrame.insetBy(dx: 0, dy: -12)
        let targetRect = documentView.bounds.isEmpty ? cardFrame : padded.intersection(documentView.bounds)
        let scrollRect = targetRect.isEmpty ? cardFrame : targetRect
        lastScrolledRectForTesting = scrollRect
        documentView.scrollToVisible(scrollRect)
        syncVisibleCards()
    }

    private func openSelectedBookmark() {
        guard let selectedID = selectedBookmarkID,
            let bookmark = displayedBookmarks.first(where: { $0.id == selectedID }),
            let url = bookmark.resolvedWebURL
        else { return }
        onFocused?()
        onOpenURL?(url)
    }

    private func removeSelectedBookmark() {
        guard let selectedID = selectedBookmarkID,
            displayedBookmarks.contains(where: { $0.id == selectedID })
        else { return }
        onFocused?()
        onRemoveBookmark?(selectedID)
    }

    private func resolvedActiveCard() -> BookmarkItemCardView? {
        if let selectedID = selectedBookmarkID,
            let card = mountedCardsByIndex.values.first(where: { $0.bookmark.id == selectedID })
        {
            return card
        }
        if let focusedCard = window?.firstResponder as? BookmarkItemCardView,
            mountedCardsByIndex.values.contains(where: { $0 === focusedCard })
        {
            return focusedCard
        }
        return nil
    }

    private func copySelectedBookmarkURL() -> Bool {
        guard let card = resolvedActiveCard() else { return false }
        return card.copyURL(to: pasteboardForTesting ?? .general)
    }

    private func presentContextMenuForSelectedCard(event: NSEvent) -> Bool {
        guard let card = resolvedActiveCard() else { return false }
        onFocused?()
        return card.presentContextMenu(event: event)
    }

    // MARK: - Drag & Drop Reception

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let webURLs = extractWebURLs(from: sender)
        guard !webURLs.isEmpty else { return [] }
        isDropTargeted = true
        applyTheme()
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargeted = false
        applyTheme()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTargeted = false
        applyTheme()
        let webURLs = extractWebURLs(from: sender)
        guard !webURLs.isEmpty else { return false }
        onDropWebURLs?(webURLs, activeCollectionID)
        return true
    }

    private func extractWebURLs(from info: NSDraggingInfo) -> [URL] {
        FileDragDrop.droppedURLsIncludingWeb(from: info).filter { LinkMetadataService.isSupportedWebURL($0) }
    }

    // MARK: - Filtering & Sorting

    public static func filterAndSort(
        bookmarks: [SavedBookmark],
        target: BookmarksLocationURL.Target,
        filter: BookmarkFilterKind,
        tagFilter: String?,
        query: String,
        sortOrder: BookmarkSortOrder
    ) -> [SavedBookmark] {
        let scoped = bookmarks.filter { bm in
            guard bm.isWebLink else { return false }
            switch target {
            case .all:
                return true
            case .favourites:
                return bm.isStarred
            case .collection(let colID):
                return bm.belongsToCollection(colID)
            }
        }

        let contentFiltered = scoped.filter { bm in
            switch filter {
            case .all:
                return true
            case .articles:
                return bm.effectiveContentType == .article
            case .videos:
                return bm.effectiveContentType == .video
            case .images:
                return bm.effectiveContentType == .image
            case .files:
                return bm.effectiveContentType == .file
            case .favourites:
                return bm.isStarred
            }
        }

        let tagFiltered: [SavedBookmark]
        if let activeTag = tagFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !activeTag.isEmpty {
            tagFiltered = contentFiltered.filter { bm in
                bm.tags.contains { $0.caseInsensitiveCompare(activeTag) == .orderedSame }
            }
        } else {
            tagFiltered = contentFiltered
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryFiltered: [SavedBookmark]
        if trimmedQuery.isEmpty {
            queryFiltered = tagFiltered
        } else if trimmedQuery.hasPrefix("#") {
            let tagNeedle = String(trimmedQuery.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            queryFiltered =
                tagNeedle.isEmpty
                ? tagFiltered
                : tagFiltered.filter { bm in
                    bm.tags.contains { $0.localizedCaseInsensitiveContains(tagNeedle) }
                }
        } else {
            queryFiltered = tagFiltered.filter { bm in
                bm.displayTitle.localizedCaseInsensitiveContains(trimmedQuery)
                    || (bm.displaySubtitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || (bm.webURL?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || (bm.linkMetadata?.descriptionText?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || bm.tags.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
            }
        }

        return queryFiltered.sorted { lhs, rhs in
            switch sortOrder {
            case .dateAdded:
                if lhs.effectiveCreatedAt != rhs.effectiveCreatedAt {
                    return lhs.effectiveCreatedAt > rhs.effectiveCreatedAt
                }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            case .title:
                let cmp = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            case .domain:
                let d1 = lhs.linkMetadata?.displayDomain ?? lhs.resolvedWebURL?.host ?? ""
                let d2 = rhs.linkMetadata?.displayDomain ?? rhs.resolvedWebURL?.host ?? ""
                let cmp = d1.localizedStandardCompare(d2)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            }
        }
    }

    private func reloadDisplayedBookmarks(announce: Bool = false) {
        displayedBookmarks = Self.filterAndSort(
            bookmarks: allWebBookmarks,
            target: currentTarget,
            filter: activeFilter,
            tagFilter: activeTagFilter,
            query: inlineQuery,
            sortOrder: sortOrder
        )
        if let selectedID = selectedBookmarkID,
            !displayedBookmarks.contains(where: { $0.id == selectedID })
        {
            selectedBookmarkID = nil
        }
        countBadgeLabel.stringValue = "\(displayedBookmarks.count)"
        rebuildCards()
        updateEmptyState()
        if announce {
            announceFilterResults()
        }
        needsLayout = true
    }

    private func announceFilterResults() {
        let message: String
        if displayedBookmarks.isEmpty {
            message =
                hasActiveFilters
                ? GotooL10n.text("bookmarks.empty.filteredTitle", defaultValue: "No Matching Bookmarks")
                : GotooL10n.text("bookmarks.empty.title", defaultValue: "No Saved Bookmarks Yet")
        } else if displayedBookmarks.count == 1 {
            message = GotooL10n.text("bookmarks.filter.announce.singleResult", defaultValue: "1 matching bookmark")
        } else {
            let format = GotooL10n.text(
                "bookmarks.filter.announce.resultsCountFormat",
                defaultValue: "%d matching bookmarks"
            )
            message = String(format: format, displayedBookmarks.count)
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .bookmarks,
            element: window ?? self
        )
    }

    private func rebuildTagButtons() {
        let scoped = allWebBookmarks.filter { bm in
            switch currentTarget {
            case .all: return true
            case .favourites: return bm.isStarred
            case .collection(let id): return bm.belongsToCollection(id)
            }
        }
        var seen = Set<String>()
        var tags: [String] = []
        for bm in scoped {
            for tag in bm.tags {
                let key = tag.lowercased()
                if seen.insert(key).inserted {
                    tags.append(tag)
                }
            }
        }
        tags.sort { $0.localizedStandardCompare($1) == .orderedAscending }

        let newAvailableTags: [String]
        let newOverflowTags: [String]
        let maxVisibleTags = 12
        if tags.count <= maxVisibleTags {
            newAvailableTags = tags
            newOverflowTags = []
        } else {
            var visible = Array(tags.prefix(maxVisibleTags))
            if let active = activeTagFilter,
                let activeIdx = tags.firstIndex(where: { $0.caseInsensitiveCompare(active) == .orderedSame }),
                activeIdx >= maxVisibleTags
            {
                visible[maxVisibleTags - 1] = tags[activeIdx]
            }
            newAvailableTags = visible
            let visibleLower = Set(visible.map { $0.lowercased() })
            newOverflowTags = tags.filter { !visibleLower.contains($0.lowercased()) }
        }

        let snapshot = TagButtonsSnapshot(
            availableTags: newAvailableTags,
            overflowTags: newOverflowTags,
            activeTagFilterLowercased: activeTagFilter?.lowercased()
        )
        if snapshot == lastTagButtonsSnapshot {
            return
        }
        lastTagButtonsSnapshot = snapshot
        availableTags = newAvailableTags
        overflowTags = newOverflowTags

        for entry in tagButtons {
            entry.button.removeFromSuperview()
        }
        tagButtons.removeAll()
        tagOverflowButton?.removeFromSuperview()
        tagOverflowButton = nil

        for (index, tag) in availableTags.enumerated() {
            let isActive = activeTagFilter?.caseInsensitiveCompare(tag) == .orderedSame
            let btn = GotooPillButton(
                title: "#\(tag)",
                symbol: nil,
                style: isActive ? .accent : .neutral,
                tooltip: String(
                    format: GotooL10n.text("bookmarks.tag.filterTooltip", defaultValue: "Filter by tag #%@"),
                    tag
                ),
                isToggleable: true
            )
            btn.isToggledOn = isActive
            btn.tag = index
            btn.target = self
            btn.action = #selector(handleTagChipClicked(_:))
            tagStrip.addSubview(btn)
            tagButtons.append((tag, btn))
        }

        if !overflowTags.isEmpty {
            let moreTitle = String(
                format: GotooL10n.text("bookmarks.tags.moreFormat", defaultValue: "+%d more"),
                overflowTags.count
            )
            let moreBtn = GotooPillButton(
                title: moreTitle,
                symbol: "chevron.down",
                style: .neutral,
                tooltip: GotooL10n.text("bookmarks.tags.moreTooltip", defaultValue: "Show more tags")
            )
            moreBtn.symbolPosition = .trailing
            moreBtn.target = self
            moreBtn.action = #selector(handleTagOverflowClicked(_:))
            moreBtn.setAccessibilityLabel(moreTitle)
            tagStrip.addSubview(moreBtn)
            tagOverflowButton = moreBtn
        }

        tagStrip.isHidden = tagButtons.isEmpty && tagOverflowButton == nil
        onKeyViewLoopNeedsRebuild?()
    }

    private func rebuildCards() {
        cardReloadCountForTesting += 1
        needsReconfigureMountedCards = true

        if displayedBookmarks.isEmpty {
            cardFrames.removeAll(keepingCapacity: true)
            recycleAllMountedCards()
            return
        }

        if scrollView.frame.width > 0 && scrollView.frame.height > 0 {
            layoutCards(viewportWidth: scrollView.frame.width, minHeight: scrollView.frame.height)
        } else {
            cardFrames.removeAll(keepingCapacity: true)
            recycleAllMountedCards()
        }
    }

    @objc private func handleScrollBoundsChanged(_ notification: Notification) {
        syncVisibleCards()
    }

    private func recycleAllMountedCards() {
        for card in mountedCardsByIndex.values {
            recycleCard(card)
        }
        mountedCardsByIndex.removeAll(keepingCapacity: true)
    }

    private func recycleCard(_ card: BookmarkItemCardView) {
        card.prepareForReuse()
        card.removeFromSuperview()
        if reusableCardPool.count < Self.maxReusableCardPoolCount {
            reusableCardPool.append(card)
        }
    }

    private func dequeueOrCreateCard(
        bookmark: SavedBookmark,
        isSelected: Bool
    ) -> BookmarkItemCardView {
        if let reused = reusableCardPool.popLast() {
            reused.previewLoader = previewLoader
            reused.setTypographyTier(typographyTier)
            reused.configure(
                bookmark: bookmark,
                layoutMode: layoutMode,
                collections: collections,
                projectHubs: projectHubs,
                isSelected: isSelected
            )
            return reused
        }

        cardCreationCountForTesting += 1
        let card = BookmarkItemCardView(
            bookmark: bookmark,
            layoutMode: layoutMode,
            collections: collections,
            projectHubs: projectHubs,
            isSelected: isSelected,
            previewLoader: previewLoader
        )
        card.setTypographyTier(typographyTier)
        card.pasteboardProvider = { [weak self] in
            self?.pasteboardForTesting ?? .general
        }
        card.onMenuPopUpForTesting = { [weak self, weak card] menu, _ in
            guard let self, let card, let handler = self.onContextMenuPopUpForTesting else { return false }
            handler(menu, card)
            return true
        }
        card.onSelect = { [weak self] id in
            guard let self else { return }
            self.onFocused?()
            self.window?.makeFirstResponder(self)
            self.selectedBookmarkID = id
            self.syncCardSelection()
        }
        card.onOpen = { [weak self] bm in
            self?.onFocused?()
            if let url = bm.resolvedWebURL {
                self?.onOpenURL?(url)
            }
        }
        card.onToggleStar = { [weak self] id in
            self?.onFocused?()
            self?.onToggleStar?(id)
        }
        card.onEditTitleRequested = { [weak self] bm in
            self?.presentTitleEditor(for: bm)
        }
        card.onEditTagsRequested = { [weak self] bm in
            self?.presentTagEditor(for: bm)
        }
        card.onAssignCollection = { [weak self] id, colID in
            self?.onAssignCollection?(id, colID)
        }
        card.onToggleCollection = { [weak self] id, colID in
            self?.onToggleCollection?(id, colID)
        }
        card.onPinToProjectHub = { [weak self] url, hubID in
            self?.onPinToProjectHub?(url, hubID)
        }
        card.onRemove = { [weak self] id in
            self?.onRemoveBookmark?(id)
        }
        card.onPreviewBecameMissing = { [weak self] _ in
            guard let self, self.layoutMode == .masonry else { return }
            self.needsLayout = true
        }
        return card
    }

    private func syncVisibleCards(viewportHeight: CGFloat? = nil) {
        let count = min(displayedBookmarks.count, cardFrames.count)
        guard count > 0 else {
            let hadMountedCards = !mountedCardsByIndex.isEmpty
            recycleAllMountedCards()
            needsReconfigureMountedCards = false
            if hadMountedCards {
                onKeyViewLoopNeedsRebuild?()
            }
            return
        }

        let clipBounds = scrollView.contentView.bounds
        let resolvedViewportHeight: CGFloat
        if clipBounds.height > 0 {
            resolvedViewportHeight = clipBounds.height
        } else if let viewportHeight, viewportHeight > 0 {
            resolvedViewportHeight = viewportHeight
        } else {
            resolvedViewportHeight = scrollView.bounds.height
        }
        guard resolvedViewportHeight > 0 else { return }

        let overscan = resolvedViewportHeight
        let mountMinY = max(0, clipBounds.origin.y - overscan)
        let mountMaxY = clipBounds.origin.y + resolvedViewportHeight + overscan

        var targetIndices = Set<Int>()
        for idx in 0..<count {
            let frame = cardFrames[idx]
            if frame.maxY >= mountMinY && frame.minY <= mountMaxY {
                targetIndices.insert(idx)
            }
        }

        let forceReconfigure = needsReconfigureMountedCards
        needsReconfigureMountedCards = false

        var didChangeMountedCards = false
        for (idx, card) in mountedCardsByIndex where !targetIndices.contains(idx) {
            recycleCard(card)
            mountedCardsByIndex.removeValue(forKey: idx)
            didChangeMountedCards = true
        }

        for idx in targetIndices.sorted() {
            let bookmark = displayedBookmarks[idx]
            let frame = cardFrames[idx]
            let isSelected = (bookmark.id == selectedBookmarkID)

            if let existing = mountedCardsByIndex[idx] {
                if forceReconfigure
                    || existing.bookmark != bookmark
                    || existing.layoutMode != layoutMode
                    || existing.isSelectedForReuse != isSelected
                {
                    existing.previewLoader = previewLoader
                    existing.configure(
                        bookmark: bookmark,
                        layoutMode: layoutMode,
                        collections: collections,
                        projectHubs: projectHubs,
                        isSelected: isSelected
                    )
                }
                if existing.frame != frame {
                    existing.frame = frame
                }
            } else {
                let card = dequeueOrCreateCard(bookmark: bookmark, isSelected: isSelected)
                card.frame = frame
                documentView.addSubview(card)
                mountedCardsByIndex[idx] = card
                didChangeMountedCards = true
            }
        }
        if didChangeMountedCards {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    private func makeTagEditorInput(for bookmark: SavedBookmark) -> NSTextField {
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = bookmark.tags.joined(separator: ", ")
        input.setAccessibilityLabel(
            GotooL10n.text("bookmarks.tags.inputAccessibility", defaultValue: "Bookmark tags")
        )
        return input
    }

    private func presentTitleEditor(for bookmark: SavedBookmark) {
        let alert = NSAlert()
        alert.messageText = GotooL10n.text("bookmarks.title.editTitle", defaultValue: "Edit Bookmark Title")
        alert.informativeText = GotooL10n.text(
            "bookmarks.title.editPrompt",
            defaultValue: "Enter a custom title for this bookmark:"
        )
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = bookmark.displayTitle
        alert.accessoryView = input
        alert.addButton(withTitle: GotooL10n.text("common.save", defaultValue: "Save"))
        alert.addButton(withTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"))
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                Task { @MainActor in
                    self?.onEditTitle?(bookmark.id, trimmed)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                onEditTitle?(bookmark.id, trimmed)
            }
        }
    }

    private func presentTagEditor(for bookmark: SavedBookmark) {
        let alert = NSAlert()
        alert.messageText = GotooL10n.text("bookmarks.tags.editTitle", defaultValue: "Edit Bookmark Tags")
        alert.informativeText = GotooL10n.text(
            "bookmarks.tags.editPrompt",
            defaultValue: "Enter comma-separated tags for this bookmark:"
        )
        let input = makeTagEditorInput(for: bookmark)
        alert.accessoryView = input
        alert.addButton(withTitle: GotooL10n.text("common.save", defaultValue: "Save"))
        alert.addButton(withTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"))
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                let parsed = input.stringValue
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                Task { @MainActor in
                    self?.onEditTags?(bookmark.id, parsed)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            let parsed = input.stringValue
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            onEditTags?(bookmark.id, parsed)
        }
    }

    private func syncHeaderChrome() {
        switch currentTarget {
        case .all:
            scopeIconView.symbolName = "bookmark.fill"
            titleLabel.stringValue = GotooL10n.text("bookmarks.scope.all", defaultValue: "All Bookmarks")
        case .favourites:
            scopeIconView.symbolName = "star.fill"
            titleLabel.stringValue = GotooL10n.text("bookmarks.scope.favourites", defaultValue: "Favourites")
        case .collection(let colID):
            let col = collections.first(where: { $0.id == colID })
            scopeIconView.symbolName = col?.iconName ?? BookmarkCollection.defaultIconName
            titleLabel.stringValue = col?.name ?? BookmarksLocationURL.localizedTitle
        }
        sortBtn.title = Self.localizedTitle(for: sortOrder)
    }

    private func syncLayoutButtons() {
        for entry in layoutButtons {
            let active = entry.mode == layoutMode
            entry.button.isToggledOn = active
            entry.button.style = active ? .accent : .neutral
        }
    }

    private func syncFilterButtons() {
        for entry in filterButtons {
            let active = entry.filter == activeFilter
            entry.button.isToggledOn = active
            entry.button.style = active ? .accent : .neutral
        }
    }

    private func updateEmptyState() {
        let previousEmptyHidden = emptyStateBox.isHidden
        let previousClearHidden = clearFiltersBtn.isHidden
        let previousCaptureHidden = enableGlobalCaptureBtn.isHidden

        let isEmpty = displayedBookmarks.isEmpty
        emptyStateBox.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
        if !isEmpty {
            clearFiltersBtn.isHidden = true
            enableGlobalCaptureBtn.isHidden = true
        } else if hasActiveFilters {
            emptyIconView.symbolName = "magnifyingglass"
            emptyTitleLabel.stringValue = GotooL10n.text("bookmarks.empty.filteredTitle", defaultValue: "No Matching Bookmarks")
            emptyHintLabel.stringValue = GotooL10n.text(
                "bookmarks.empty.filteredHint",
                defaultValue: "Try clearing the filter or switching content types."
            )
            clearFiltersBtn.isHidden = false
            enableGlobalCaptureBtn.isHidden = true
        } else {
            emptyIconView.symbolName = "bookmark"
            emptyTitleLabel.stringValue = GotooL10n.text("bookmarks.empty.title", defaultValue: "No Saved Bookmarks Yet")
            clearFiltersBtn.isHidden = true
            if isGlobalCaptureActiveProvider() {
                emptyHintLabel.stringValue = GotooL10n.text(
                    "bookmarks.empty.hint",
                    defaultValue: "Press ⌘V to paste a web URL here, drag links onto this view, or use ⌃⌥⌘B from any app."
                )
                enableGlobalCaptureBtn.isHidden = true
            } else {
                emptyHintLabel.stringValue = GotooL10n.text(
                    "bookmarks.empty.hintCaptureDisabled",
                    defaultValue: "Press ⌘V to paste a web URL here, drag links onto this view, or enable Global Bookmark Capture below."
                )
                enableGlobalCaptureBtn.isHidden = false
            }
        }

        if emptyStateBox.isHidden != previousEmptyHidden
            || clearFiltersBtn.isHidden != previousClearHidden
            || enableGlobalCaptureBtn.isHidden != previousCaptureHidden
        {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    // MARK: - Layout

    private static func measuredWrappedHeight(for label: NSTextField, width: CGFloat, minimum: CGFloat) -> CGFloat {
        let font = label.font ?? DesignTokens.fontSmall(12)
        let singleLine = ceil(font.ascender - font.descender + font.leading) + 4
        let constrained = NSRect(x: 0, y: 0, width: max(40, width), height: .greatestFiniteMagnitude)
        let measured = ceil(label.cell?.cellSize(forBounds: constrained).height ?? singleLine) + 4
        return max(minimum, max(singleLine, measured))
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let padX: CGFloat = 16
        let isCompactHeader = w < 660
        let controlH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(26))
        let titleFont = titleLabel.font ?? DesignTokens.fontTitle(15)
        let titleLineH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading) + 6
        let topRowH = max(DesignTokens.scaledDimension(42), max(controlH + 12, titleLineH + 10))

        // Compact icon-only mode for layout buttons when pane is narrow.
        let useIconOnlyLayouts = w < 780
        for entry in layoutButtons {
            entry.button.compactIconOnly = useIconOnlyLayouts
        }
        addLinkBtn.compactIconOnly = w < 620
        pasteBtn.compactIconOnly = w < 620
        sortBtn.compactIconOnly = w < 540

        var y: CGFloat = 0
        let headerH: CGFloat = isCompactHeader ? (topRowH + controlH + 10) : topRowH
        headerContainer.frame = NSRect(x: 0, y: y, width: w, height: headerH)

        // Row 1: icon + title + count on left, layout + sort + paste + addLink on right
        let row1Y = floor((topRowH - controlH) / 2)
        let scopeIconW = max(20, DesignTokens.scaledDimension(20))
        scopeIconView.frame = NSRect(x: padX, y: 0, width: scopeIconW, height: topRowH)

        var rightX = w - padX
        // Layout buttons (right-most)
        for entry in layoutButtons.reversed() {
            let bw = max(28, ceil(entry.button.fittingSize.width))
            rightX -= bw
            entry.button.frame = NSRect(x: rightX, y: row1Y, width: bw, height: controlH)
            rightX -= 4
        }
        rightX -= 4

        let sortW = max(28, ceil(sortBtn.fittingSize.width))
        rightX -= sortW
        sortBtn.frame = NSRect(x: rightX, y: row1Y, width: sortW, height: controlH)
        rightX -= 6

        let pasteW = max(28, ceil(pasteBtn.fittingSize.width))
        rightX -= pasteW
        pasteBtn.frame = NSRect(x: rightX, y: row1Y, width: pasteW, height: controlH)
        rightX -= 6

        let addLinkW = max(28, ceil(addLinkBtn.fittingSize.width))
        rightX -= addLinkW
        addLinkBtn.frame = NSRect(x: rightX, y: row1Y, width: addLinkW, height: controlH)
        rightX -= 8

        if !isCompactHeader {
            let filterW = min(210, max(120, rightX - (padX + 180)))
            if filterW >= 120 {
                rightX -= filterW
                filterContainer.frame = NSRect(x: rightX, y: row1Y, width: filterW, height: controlH)
                layoutFilterContainer()
                rightX -= 10
            }
        } else {
            let row2Y = topRowH + 2
            filterContainer.frame = NSRect(x: padX, y: row2Y, width: max(100, w - padX * 2), height: controlH)
            layoutFilterContainer()
        }

        let badgeW: CGFloat = max(24, ceil(countBadgeLabel.intrinsicContentSize.width) + 12)
        let titleStartX = padX + scopeIconW + 6
        let maxTitleW = max(40, rightX - titleStartX - badgeW - 8)
        let naturalTitleW = min(maxTitleW, ceil(titleLabel.intrinsicContentSize.width) + 4)
        titleLabel.frame = NSRect(x: titleStartX, y: 0, width: naturalTitleW, height: topRowH)
        countBadgeLabel.frame = NSRect(x: titleStartX + naturalTitleW + 6, y: 0, width: badgeW, height: topRowH)

        y += headerH

        if isAddLinkBarVisible {
            let barInnerPad: CGFloat = 8
            let barW = max(200, w - padX * 2)
            let showError = !addLinkErrorLabel.isHidden && !addLinkErrorLabel.stringValue.isEmpty
            let isCompactBar = barW < 540
            let rowH: CGFloat = 26
            let barH: CGFloat = (isCompactBar ? (rowH * 2 + 22) : (rowH + 16)) + (showError ? 18 : 0)
            addLinkBar.frame = NSRect(x: padX, y: y + 4, width: barW, height: barH)

            let closeW: CGFloat = 26
            let saveW = max(58, ceil(addLinkSaveBtn.fittingSize.width))
            let clipW = max(32, ceil(addLinkClipboardBtn.fittingSize.width))
            let popupW = min(150, max(108, floor(barW * 0.25)))

            if isCompactBar {
                let row1Y: CGFloat = 8
                let closeX = barW - barInnerPad - closeW
                addLinkCloseBtn.frame = NSRect(x: closeX, y: row1Y, width: closeW, height: rowH)
                addLinkFieldContainer.frame = NSRect(x: barInnerPad, y: row1Y, width: max(80, closeX - barInnerPad - 6), height: rowH)
                layoutAddLinkFieldContainer()

                let row2Y = row1Y + rowH + 6
                addLinkClipboardBtn.compactIconOnly = barW < 340
                let actualClipW = max(28, ceil(addLinkClipboardBtn.fittingSize.width))
                addLinkClipboardBtn.frame = NSRect(x: barInnerPad, y: row2Y, width: actualClipW, height: rowH)
                let saveX = barW - barInnerPad - saveW
                addLinkSaveBtn.frame = NSRect(x: saveX, y: row2Y, width: saveW, height: rowH)
                let popupX = barInnerPad + actualClipW + 6
                addLinkCollectionPopup.frame = NSRect(x: popupX, y: row2Y, width: max(60, saveX - popupX - 6), height: rowH)
                if showError {
                    addLinkErrorLabel.frame = NSRect(x: barInnerPad, y: row2Y + rowH + 2, width: barW - barInnerPad * 2, height: 16)
                }
            } else {
                addLinkClipboardBtn.compactIconOnly = false
                let row1Y: CGFloat = 8
                var rx = barW - barInnerPad
                rx -= closeW
                addLinkCloseBtn.frame = NSRect(x: rx, y: row1Y, width: closeW, height: rowH)
                rx -= 6
                rx -= saveW
                addLinkSaveBtn.frame = NSRect(x: rx, y: row1Y, width: saveW, height: rowH)
                rx -= 6
                rx -= popupW
                addLinkCollectionPopup.frame = NSRect(x: rx, y: row1Y, width: popupW, height: rowH)
                rx -= 6
                rx -= clipW
                addLinkClipboardBtn.frame = NSRect(x: rx, y: row1Y, width: clipW, height: rowH)
                rx -= 6
                addLinkFieldContainer.frame = NSRect(x: barInnerPad, y: row1Y, width: max(100, rx - barInnerPad), height: rowH)
                layoutAddLinkFieldContainer()
                if showError {
                    addLinkErrorLabel.frame = NSRect(x: barInnerPad, y: row1Y + rowH + 2, width: barW - barInnerPad * 2, height: 16)
                }
            }
            y += barH + 8
        } else {
            addLinkBar.frame = .zero
        }

        // Filter bar (auto-wraps pills onto multiple rows if narrow so nothing clips or overlaps)
        let pillH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        let pillGapX: CGFloat = 6
        let pillGapY: CGFloat = 6
        var fx = padX
        var fy: CGFloat = 6
        for entry in filterButtons {
            let bw = max(44, ceil(entry.button.fittingSize.width))
            if fx > padX && fx + bw > w - padX {
                fx = padX
                fy += pillH + pillGapY
            }
            entry.button.frame = NSRect(x: fx, y: fy, width: bw, height: pillH)
            fx += bw + pillGapX
        }
        let filterBarH = fy + pillH + 6
        filterBar.frame = NSRect(x: 0, y: y, width: w, height: filterBarH)
        y += filterBarH

        if !tagStrip.isHidden {
            var tx = padX
            var ty: CGFloat = 2
            for entry in tagButtons {
                let bw = max(36, ceil(entry.button.fittingSize.width))
                if tx > padX && tx + bw > w - padX {
                    tx = padX
                    ty += pillH + pillGapY
                }
                entry.button.frame = NSRect(x: tx, y: ty, width: bw, height: pillH)
                tx += bw + pillGapX
            }
            if let moreBtn = tagOverflowButton {
                let bw = max(60, ceil(moreBtn.fittingSize.width))
                if tx > padX && tx + bw > w - padX {
                    tx = padX
                    ty += pillH + pillGapY
                }
                moreBtn.frame = NSRect(x: tx, y: ty, width: bw, height: pillH)
            }
            let tagStripH = ty + pillH + 6
            tagStrip.frame = NSRect(x: 0, y: y, width: w, height: tagStripH)
            y += tagStripH
        } else {
            tagStrip.frame = .zero
        }

        headerDivider.frame = NSRect(x: 0, y: y, width: w, height: DesignTokens.strokeHairline)
        y += DesignTokens.strokeHairline

        let contentRect = NSRect(x: 0, y: y, width: w, height: max(0, h - y))
        scrollView.frame = contentRect
        layoutCards(viewportWidth: contentRect.width, minHeight: contentRect.height)

        let emptyW = min(420, max(200, contentRect.width - 40))
        let visibleActionBtn: GotooPillButton? =
            !clearFiltersBtn.isHidden ? clearFiltersBtn : (!enableGlobalCaptureBtn.isHidden ? enableGlobalCaptureBtn : nil)
        let emptyIconSide = min(48, DesignTokens.scaledDimension(36))
        let emptyTitleH = Self.measuredWrappedHeight(
            for: emptyTitleLabel,
            width: emptyW,
            minimum: DesignTokens.scaledDimension(24)
        )
        let emptyHintH = Self.measuredWrappedHeight(
            for: emptyHintLabel,
            width: emptyW,
            minimum: DesignTokens.scaledDimension(48)
        )
        let actionBtnH = controlH
        let emptyH = emptyIconSide + 8 + emptyTitleH + 6 + emptyHintH + (visibleActionBtn != nil ? (10 + actionBtnH) : 0)
        emptyStateBox.frame = NSRect(
            x: floor((contentRect.width - emptyW) / 2),
            y: y + floor(max(16, (contentRect.height - emptyH) / 2)),
            width: emptyW,
            height: emptyH
        )
        emptyIconView.frame = NSRect(x: floor((emptyW - emptyIconSide) / 2), y: 0, width: emptyIconSide, height: emptyIconSide)
        let emptyTitleY = emptyIconSide + 8
        emptyTitleLabel.frame = NSRect(x: 0, y: emptyTitleY, width: emptyW, height: emptyTitleH)
        let emptyHintY = emptyTitleY + emptyTitleH + 6
        emptyHintLabel.frame = NSRect(x: 0, y: emptyHintY, width: emptyW, height: emptyHintH)
        if let actionBtn = visibleActionBtn {
            let btnW = min(emptyW, max(120, ceil(actionBtn.fittingSize.width)))
            let actionY = emptyHintY + emptyHintH + 10
            actionBtn.frame = NSRect(x: floor((emptyW - btnW) / 2), y: actionY, width: btnW, height: actionBtnH)
        }
    }

    private func layoutFilterContainer() {
        let h = filterContainer.bounds.height
        let w = filterContainer.bounds.width
        filterIcon.frame = NSRect(x: 8, y: 0, width: 14, height: h)
        filterField.frame = NSRect(x: 26, y: 0, width: max(20, w - 34), height: h)
    }

    private func layoutAddLinkFieldContainer() {
        let h = addLinkFieldContainer.bounds.height
        let w = addLinkFieldContainer.bounds.width
        addLinkIcon.frame = NSRect(x: 8, y: 0, width: 14, height: h)
        addLinkField.frame = NSRect(x: 26, y: 0, width: max(20, w - 34), height: h)
    }

    private func layoutCards(viewportWidth: CGFloat, minHeight: CGFloat) {
        let pad: CGFloat = 16
        let usableW = max(180, viewportWidth - pad * 2)
        let totalH: CGFloat
        var newFrames: [NSRect] = []
        newFrames.reserveCapacity(displayedBookmarks.count)

        switch layoutMode {
        case .grid:
            let gap: CGFloat = 12
            let cols = max(1, min(4, Int(floor((usableW + gap) / (220 + gap)))))
            let cardW = floor((usableW - CGFloat(cols - 1) * gap) / CGFloat(cols))
            let cardH = BookmarkItemCardView.preferredGridHeight(typographyTier: typographyTier)
            for idx in 0..<displayedBookmarks.count {
                let col = idx % cols
                let row = idx / cols
                let x = pad + CGFloat(col) * (cardW + gap)
                let y = pad + CGFloat(row) * (cardH + gap)
                newFrames.append(NSRect(x: x, y: y, width: cardW, height: cardH))
            }
            let rows = displayedBookmarks.isEmpty ? 0 : ((displayedBookmarks.count + cols - 1) / cols)
            totalH = pad * 2 + CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap

        case .headlines:
            let gap: CGFloat = 10
            var y = pad
            for bookmark in displayedBookmarks {
                let cardH = BookmarkItemCardView.preferredHeadlinesHeight(
                    for: bookmark,
                    typographyTier: typographyTier
                )
                newFrames.append(NSRect(x: pad, y: y, width: usableW, height: cardH))
                y += cardH + gap
            }
            totalH = y + pad

        case .masonry:
            let gap: CGFloat = 12
            let cols = max(1, min(4, Int(floor((usableW + gap) / (210 + gap)))))
            let cardW = floor((usableW - CGFloat(cols - 1) * gap) / CGFloat(cols))
            var colHeights = Array(repeating: pad, count: cols)
            for bookmark in displayedBookmarks {
                let shortestCol = colHeights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
                let cardH = BookmarkItemCardView.preferredMasonryHeight(
                    for: bookmark,
                    width: cardW,
                    typographyTier: typographyTier,
                    previewLoader: previewLoader
                )
                let x = pad + CGFloat(shortestCol) * (cardW + gap)
                let y = colHeights[shortestCol]
                newFrames.append(NSRect(x: x, y: y, width: cardW, height: cardH))
                colHeights[shortestCol] = y + cardH + gap
            }
            totalH = (colHeights.max() ?? pad) + pad

        case .list:
            let gap: CGFloat = 4
            let rowH = BookmarkItemCardView.preferredListRowHeight(typographyTier: typographyTier)
            var y = pad
            for _ in displayedBookmarks {
                newFrames.append(NSRect(x: pad, y: y, width: usableW, height: rowH))
                y += rowH + gap
            }
            totalH = y + pad
        }

        cardFrames = newFrames
        documentView.frame = NSRect(x: 0, y: 0, width: viewportWidth, height: max(minHeight, totalH))
        syncVisibleCards(viewportHeight: minHeight)
    }

    // MARK: - Theming & Typography

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        headerContainer.backgroundColor = theme.canvasBackground
        scopeIconView.tintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        countBadgeLabel.textColor = theme.inkSecondary
        headerDivider.lineColor = theme.hairline

        applyFilterContainerTheme()
        applyAddLinkBarTheme()
        addLinkBtn.needsDisplay = true
        pasteBtn.needsDisplay = true
        sortBtn.needsDisplay = true
        for entry in layoutButtons { entry.button.needsDisplay = true }
        for entry in filterButtons { entry.button.needsDisplay = true }
        for entry in tagButtons { entry.button.needsDisplay = true }
        tagOverflowButton?.needsDisplay = true
        for card in mountedCardsByIndex.values { card.applyTheme() }

        emptyIconView.tintColor = theme.inkTertiary
        emptyTitleLabel.textColor = theme.inkPrimary
        emptyHintLabel.textColor = theme.inkSecondary
        clearFiltersBtn.needsDisplay = true
        enableGlobalCaptureBtn.needsDisplay = true

        if isDropTargeted {
            layer?.borderColor = theme.accent.cgColor
            layer?.borderWidth = 1.5
        } else {
            layer?.borderColor = nil
            layer?.borderWidth = 0
        }
    }

    private func applyFilterContainerTheme() {
        let theme = AppState.shared.resolvedTheme
        filterContainer.backgroundColor = theme.controlBg
        if isFilterFocused {
            filterContainer.borderColor = theme.accent
            filterContainer.borderWidth = 1.5
        } else {
            filterContainer.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
            filterContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
        filterIcon.tintColor = isFilterFocused ? theme.accent : theme.inkSecondary
        filterField.textColor = theme.inkPrimary
    }

    private func applyAddLinkBarTheme() {
        let theme = AppState.shared.resolvedTheme
        addLinkBar.backgroundColor = theme.surfaceRaised
        addLinkBar.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        addLinkBar.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        addLinkFieldContainer.backgroundColor = theme.controlBg
        if isAddLinkFieldFocused {
            addLinkFieldContainer.borderColor = theme.accent
            addLinkFieldContainer.borderWidth = 1.5
        } else {
            addLinkFieldContainer.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
            addLinkFieldContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
        addLinkIcon.tintColor = isAddLinkFieldFocused ? theme.accent : theme.inkSecondary
        addLinkField.textColor = theme.inkPrimary
        addLinkErrorLabel.textColor = theme.danger
        addLinkClipboardBtn.needsDisplay = true
        addLinkCollectionPopup.needsDisplay = true
        addLinkSaveBtn.needsDisplay = true
        addLinkCloseBtn.needsDisplay = true
    }

    public func applyTextScale() {
        setTypographyTier(typographyTier)
        let metrics = DesignTokens.typography(for: typographyTier)
        emptyTitleLabel.font = DesignTokens.fontTitle(14)
        emptyHintLabel.font = metrics.listMetaFont
        let pillFont = DesignTokens.fontSmall(11.5)
        addLinkBtn.font = pillFont
        pasteBtn.font = pillFont
        sortBtn.font = pillFont
        for entry in layoutButtons { entry.button.font = pillFont }
        for entry in filterButtons { entry.button.font = pillFont }
        for entry in tagButtons { entry.button.font = pillFont }
        tagOverflowButton?.font = pillFont
        clearFiltersBtn.font = pillFont
        enableGlobalCaptureBtn.font = pillFont
        applyTheme()
        for card in mountedCardsByIndex.values {
            card.applyTextScale()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        let metrics = DesignTokens.typography(for: tier)
        titleLabel.font = metrics.panelTitleFont
        countBadgeLabel.font = DesignTokens.fontMonoDigits(max(10, metrics.metaSize))
        filterField.font = metrics.controlFont
        for card in mountedCardsByIndex.values {
            card.setTypographyTier(tier)
        }
        needsLayout = true
    }

    // MARK: - Localized Helpers

    public static func localizedTitle(for mode: BookmarkLayoutMode) -> String {
        switch mode {
        case .grid: return GotooL10n.text("bookmarks.layout.grid", defaultValue: "Grid")
        case .headlines: return GotooL10n.text("bookmarks.layout.headlines", defaultValue: "Headlines")
        case .masonry: return GotooL10n.text("bookmarks.layout.masonry", defaultValue: "Masonry")
        case .list: return GotooL10n.text("bookmarks.layout.list", defaultValue: "List")
        }
    }

    public static func symbolName(for mode: BookmarkLayoutMode) -> String {
        switch mode {
        case .grid: return "square.grid.2x2"
        case .headlines: return "newspaper"
        case .masonry: return "rectangle.3.group"
        case .list: return "list.bullet"
        }
    }

    public static func localizedTitle(for filter: BookmarkFilterKind) -> String {
        switch filter {
        case .all: return GotooL10n.text("bookmarks.filter.all", defaultValue: "All")
        case .articles: return GotooL10n.text("bookmarks.filter.articles", defaultValue: "Articles")
        case .videos: return GotooL10n.text("bookmarks.filter.videos", defaultValue: "Videos")
        case .images: return GotooL10n.text("bookmarks.filter.images", defaultValue: "Images")
        case .files: return GotooL10n.text("bookmarks.filter.files", defaultValue: "Files")
        case .favourites: return GotooL10n.text("bookmarks.filter.favourites", defaultValue: "Favourites")
        }
    }

    public static func symbolName(for filter: BookmarkFilterKind) -> String {
        switch filter {
        case .all: return "sparkles.rectangle.stack"
        case .articles: return "doc.text"
        case .videos: return "play.rectangle"
        case .images: return "photo"
        case .files: return "doc.zipper"
        case .favourites: return "star.fill"
        }
    }

    public static func localizedTitle(for sort: BookmarkSortOrder) -> String {
        switch sort {
        case .dateAdded: return GotooL10n.text("bookmarks.sort.dateAdded", defaultValue: "Date Added")
        case .title: return GotooL10n.text("bookmarks.sort.title", defaultValue: "Title")
        case .domain: return GotooL10n.text("bookmarks.sort.domain", defaultValue: "Domain")
        }
    }

    public static func symbolName(for contentType: BookmarkContentType) -> String {
        switch contentType {
        case .article: return "doc.text"
        case .video: return "play.rectangle.fill"
        case .image: return "photo"
        case .file: return "doc.fill"
        }
    }
}

// MARK: - Async Bookmark Preview Image Loader

@MainActor
internal final class BookmarkPreviewImageLoader {
    internal enum PreviewAvailability: Equatable {
        case available
        case missing
    }

    internal struct LoadResult {
        let image: NSImage?
        let becameMissing: Bool
    }

    static let shared = BookmarkPreviewImageLoader()
    static let defaultMaxPixelSize: Int = 640

    private let imageCache = NSCache<NSString, NSImage>()
    private var availabilityByPath: [String: PreviewAvailability] = [:]
    private let maxAvailabilityEntries = 2048
    private let maxPixelSize: Int

    internal private(set) var asyncDecodeCountForTesting: Int = 0
    internal var decodeHandlerForTesting: (@Sendable (String, Int) -> CGImage?)?

    init(
        maxPixelSize: Int = BookmarkPreviewImageLoader.defaultMaxPixelSize,
        countLimit: Int = 120,
        totalCostLimit: Int = 48 * 1024 * 1024
    ) {
        self.maxPixelSize = max(64, maxPixelSize)
        imageCache.countLimit = max(1, countLimit)
        imageCache.totalCostLimit = max(1, totalCostLimit)
    }

    func cachedImage(forPath path: String) -> NSImage? {
        imageCache.object(forKey: path as NSString)
    }

    func cachedAvailability(forPath path: String) -> PreviewAvailability? {
        availabilityByPath[path]
    }

    func isPreviewPresumedAvailable(forPath path: String) -> Bool {
        availabilityByPath[path] != .missing
    }

    func clearCacheForTesting() {
        imageCache.removeAllObjects()
        availabilityByPath.removeAll()
        asyncDecodeCountForTesting = 0
    }

    func loadPreview(forPath path: String) async -> LoadResult {
        if let cached = imageCache.object(forKey: path as NSString) {
            recordAvailability(.available, forPath: path)
            return LoadResult(image: cached, becameMissing: false)
        }
        if availabilityByPath[path] == .missing {
            return LoadResult(image: nil, becameMissing: false)
        }

        let maxPixels = maxPixelSize
        let customDecoder = decodeHandlerForTesting
        let decodeTask = Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let customDecoder {
                return customDecoder(path, maxPixels)
            }
            return BookmarkPreviewImageLoader.decodeThumbnailCGImage(atPath: path, maxPixelSize: maxPixels)
        }

        let decodedCGImage = await withTaskCancellationHandler {
            await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }

        guard !Task.isCancelled else {
            return LoadResult(image: nil, becameMissing: false)
        }

        asyncDecodeCountForTesting += 1

        if let cgImage = decodedCGImage {
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            let cost = max(1, cgImage.bytesPerRow * cgImage.height)
            imageCache.setObject(image, forKey: path as NSString, cost: cost)
            recordAvailability(.available, forPath: path)
            return LoadResult(image: image, becameMissing: false)
        }

        let wasMissing = (availabilityByPath[path] == .missing)
        recordAvailability(.missing, forPath: path)
        return LoadResult(image: nil, becameMissing: !wasMissing)
    }

    private func recordAvailability(_ availability: PreviewAvailability, forPath path: String) {
        if availabilityByPath.count >= maxAvailabilityEntries && availabilityByPath[path] == nil {
            availabilityByPath.removeAll(keepingCapacity: true)
        }
        availabilityByPath[path] = availability
    }

    nonisolated static func decodeThumbnailCGImage(atPath path: String, maxPixelSize: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let url = URL(fileURLWithPath: path)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbOptions as CFDictionary)
    }
}

// MARK: - Bookmark Item Card / Row View

@MainActor
internal final class BookmarkItemCardView: GotooFocusableView, NSDraggingSource, GotooThemeable, TextScaleResponsive {
    struct ScaledCardMetrics {
        let starSide: CGFloat
        let titleLineHeight: CGFloat
        let domainHeight: CGFloat
        let descriptionHeight: CGFloat
        let tagsHeight: CGFloat
    }

    static func starButtonSide() -> CGFloat {
        max(DesignTokens.minPointerTarget, min(28, DesignTokens.scaledDimension(DesignTokens.minPointerTarget)))
    }

    private static func measuredLineHeight(for font: NSFont, extra: CGFloat = 2) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + extra
    }

    static func scaledMetrics(for tier: TypographyTier) -> ScaledCardMetrics {
        let metrics = DesignTokens.typography(for: tier)
        let titleFont = DesignTokens.fontTitle(max(12, metrics.bodySize))
        let domainFont = DesignTokens.fontSmall(metrics.metaSize)
        let descFont = DesignTokens.fontSmall(metrics.metaSize)
        let tagsFont = DesignTokens.fontSmall(max(10, metrics.metaSize - 0.5))

        let titleLineH = max(DesignTokens.scaledDimension(20), measuredLineHeight(for: titleFont, extra: 4))
        let domainH = max(DesignTokens.scaledDimension(16), measuredLineHeight(for: domainFont, extra: 3))
        let descH = max(DesignTokens.scaledDimension(32), measuredLineHeight(for: descFont, extra: 2) * 2 + 2)
        let tagsH = max(DesignTokens.scaledDimension(16), measuredLineHeight(for: tagsFont, extra: 3))

        return ScaledCardMetrics(
            starSide: starButtonSide(),
            titleLineHeight: titleLineH,
            domainHeight: domainH,
            descriptionHeight: descH,
            tagsHeight: tagsH
        )
    }

    static func preferredListRowHeight(typographyTier: TypographyTier = .standard) -> CGFloat {
        let m = scaledMetrics(for: typographyTier)
        let contentH = max(m.titleLineHeight, max(m.domainHeight, max(m.tagsHeight, m.starSide)))
        return max(DesignTokens.scaledDimension(44), contentH + DesignTokens.scaledDimension(12))
    }

    static func preferredHeadlinesHeight(for bookmark: SavedBookmark, typographyTier: TypographyTier = .standard) -> CGFloat {
        let m = scaledMetrics(for: typographyTier)
        let pad: CGFloat = 12
        let hasDesc = !(bookmark.linkMetadata?.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasTags = !bookmark.tags.isEmpty
        let titleH = max(DesignTokens.scaledDimension(22), m.titleLineHeight)
        let topRowH = max(titleH, m.starSide)
        var totalH = pad + topRowH + 2 + m.domainHeight
        if hasDesc { totalH += 4 + m.descriptionHeight }
        if hasTags { totalH += 4 + m.tagsHeight }
        totalH += pad
        return max(DesignTokens.scaledDimension(hasTags ? 114 : 96), totalH)
    }

    static func preferredGridHeight(typographyTier: TypographyTier = .standard) -> CGFloat {
        let m = scaledMetrics(for: typographyTier)
        let pad: CGFloat = 10
        let previewH: CGFloat = 104
        let topRowH = max(m.titleLineHeight, m.starSide)
        let contentH = pad + previewH + 8 + topRowH + 2 + m.domainHeight + 4 + m.descriptionHeight + 4 + m.tagsHeight + pad
        return max(DesignTokens.scaledDimension(216), contentH)
    }

    private(set) var bookmark: SavedBookmark
    private(set) var layoutMode: BookmarkLayoutMode
    private var collections: [BookmarkCollection]
    private var projectHubs: [ProjectHub]
    private var isSelected: Bool
    private var isHovered: Bool = false
    private var typographyTier: TypographyTier = .standard
    private var mouseDownPoint: NSPoint?
    private var trackingArea: NSTrackingArea?
    var previewLoader: BookmarkPreviewImageLoader
    private var activePreviewImagePath: String?
    private var previewLoadTask: Task<Void, Never>?

    var isSelectedForReuse: Bool { isSelected }
    var hasLoadedPreviewImageForTesting: Bool { !previewImageView.isHidden && previewImageView.image != nil }

    var onSelect: ((UUID) -> Void)?
    var onOpen: ((SavedBookmark) -> Void)?
    var onToggleStar: ((UUID) -> Void)?
    var onEditTitleRequested: ((SavedBookmark) -> Void)?
    var onEditTagsRequested: ((SavedBookmark) -> Void)?
    var onAssignCollection: ((UUID, UUID?) -> Void)?
    var onToggleCollection: ((UUID, UUID) -> Void)?
    var onPinToProjectHub: ((URL, UUID) -> Void)?
    var onRemove: ((UUID) -> Void)?
    var onPreviewBecameMissing: ((String) -> Void)?
    var onMenuPopUpForTesting: ((NSMenu, NSRect) -> Bool)?
    var pasteboardProvider: (() -> NSPasteboard)?

    internal var starButtonForTesting: GotooHoverButton { starButton }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var domainLabelForTesting: NSTextField { domainLabel }
    internal var descriptionLabelForTesting: NSTextField { descriptionLabel }
    internal var tagsLabelForTesting: NSTextField { tagsLabel }

    private let previewBox = BackgroundView(frame: .zero)
    private let previewImageView = NSImageView(frame: .zero)
    private let previewSymbolView = GotooCenteredSymbolView(symbol: "globe", pointSize: 22, weight: .regular)
    private let typeIconView = GotooCenteredSymbolView(symbol: "doc.text", pointSize: 12.5, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(13))
    private let domainLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11))
    private let descriptionLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let tagsLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let starButton = GotooHoverButton(frame: .zero)

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat {
        layoutMode == .list ? DesignTokens.radiusRow : DesignTokens.radiusPanel
    }

    init(
        bookmark: SavedBookmark,
        layoutMode: BookmarkLayoutMode,
        collections: [BookmarkCollection],
        projectHubs: [ProjectHub] = [],
        isSelected: Bool,
        previewLoader: BookmarkPreviewImageLoader = .shared
    ) {
        self.bookmark = bookmark
        self.layoutMode = layoutMode
        self.collections = collections
        self.projectHubs = projectHubs
        self.isSelected = isSelected
        self.previewLoader = previewLoader
        super.init(frame: .zero)
        setup()
        configure(
            bookmark: bookmark,
            layoutMode: layoutMode,
            collections: collections,
            projectHubs: projectHubs,
            isSelected: isSelected
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func preferredMasonryHeight(
        for bookmark: SavedBookmark,
        width: CGFloat,
        typographyTier: TypographyTier = .standard,
        previewLoader: BookmarkPreviewImageLoader = .shared
    ) -> CGFloat {
        let m = scaledMetrics(for: typographyTier)
        let pad: CGFloat = 10
        let hasPreview = Self.hasCachedPreviewImage(for: bookmark, previewLoader: previewLoader)
        let hasDesc = !(bookmark.linkMetadata?.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasTags = !bookmark.tags.isEmpty
        let previewH: CGFloat = hasPreview ? 124 : 44
        let isLongTitle = bookmark.displayTitle.count > 44
        let titleH = isLongTitle ? max(DesignTokens.scaledDimension(34), m.titleLineHeight * 2) : m.titleLineHeight
        let topRowH = max(titleH, m.starSide)
        var h: CGFloat = pad + previewH + 8 + topRowH + 2 + m.domainHeight
        if hasDesc { h += 4 + m.descriptionHeight }
        if hasTags { h += 4 + m.tagsHeight }
        return h + pad
    }

    static func hasCachedPreviewImage(
        for bookmark: SavedBookmark,
        previewLoader: BookmarkPreviewImageLoader = .shared
    ) -> Bool {
        guard let path = bookmark.linkMetadata?.previewImagePath, !path.isEmpty else { return false }
        return previewLoader.isPreviewPresumedAvailable(forPath: path)
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true

        setAccessibilityElement(false)
        setAccessibilityRole(.group)

        previewBox.cornerRadius = DesignTokens.radiusControl
        previewImageView.imageScaling = .scaleProportionallyUpOrDown
        previewImageView.isHidden = true
        previewBox.addSubview(previewImageView)
        previewBox.addSubview(previewSymbolView)
        addSubview(previewBox)

        addSubview(typeIconView)

        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        domainLabel.lineBreakMode = .byTruncatingTail
        addSubview(domainLabel)

        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.maximumNumberOfLines = 2
        addSubview(descriptionLabel)

        tagsLabel.lineBreakMode = .byTruncatingTail
        addSubview(tagsLabel)

        let minTarget = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
        let starLabel = GotooL10n.text("bookmarks.action.toggleFavourite", defaultValue: "Toggle Favourite")
        starButton.isBordered = false
        starButton.title = ""
        starButton.minimumTargetSize = minTarget
        starButton.isToggleable = true
        starButton.isToggledOn = bookmark.isStarred
        starButton.target = self
        starButton.action = #selector(handleStarClicked)
        starButton.toolTip = starLabel
        starButton.setAccessibilityLabel("\(starLabel): \(bookmark.displayTitle)")
        addSubview(starButton)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearKeyboardFocusRing()
        previewLoadTask?.cancel()
        previewLoadTask = nil
        activePreviewImagePath = nil
        previewImageView.image = nil
        previewImageView.isHidden = true
        previewSymbolView.isHidden = false
        isHovered = false
        mouseDownPoint = nil
    }

    func configure(
        bookmark: SavedBookmark,
        layoutMode: BookmarkLayoutMode,
        collections: [BookmarkCollection],
        projectHubs: [ProjectHub] = [],
        isSelected: Bool
    ) {
        self.bookmark = bookmark
        self.layoutMode = layoutMode
        self.collections = collections
        self.projectHubs = projectHubs
        self.isSelected = isSelected

        layer?.cornerRadius = layoutMode == .list ? DesignTokens.radiusRow : DesignTokens.radiusPanel
        setAccessibilityLabel(bookmark.displayTitle)

        typeIconView.symbolName = BookmarksView.symbolName(for: bookmark.effectiveContentType)

        titleLabel.stringValue = bookmark.displayTitle
        titleLabel.maximumNumberOfLines = (layoutMode == .list) ? 1 : 2

        domainLabel.stringValue = bookmark.linkMetadata?.displayDomain ?? bookmark.resolvedWebURL?.host ?? bookmark.displaySubtitle ?? ""

        let desc = bookmark.linkMetadata?.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        descriptionLabel.stringValue = desc
        descriptionLabel.isHidden = desc.isEmpty || layoutMode == .list

        let tagSummary = bookmark.tags.prefix(4).map { "#\($0)" }.joined(separator: "  ")
        tagsLabel.stringValue = tagSummary
        tagsLabel.isHidden = tagSummary.isEmpty

        let starLabel = GotooL10n.text("bookmarks.action.toggleFavourite", defaultValue: "Toggle Favourite")
        starButton.isToggledOn = bookmark.isStarred
        starButton.setAccessibilityLabel("\(starLabel): \(bookmark.displayTitle)")

        configurePreviewImage()
        applyTheme()
        needsLayout = true
    }

    private func configurePreviewImage() {
        let rawPath = bookmark.linkMetadata?.previewImagePath
        let normalizedPath = (rawPath?.isEmpty == false) ? rawPath : nil
        let symbolName = BookmarksView.symbolName(for: bookmark.effectiveContentType)

        guard let path = normalizedPath else {
            previewLoadTask?.cancel()
            previewLoadTask = nil
            activePreviewImagePath = nil
            previewImageView.image = nil
            previewImageView.isHidden = true
            previewSymbolView.symbolName = symbolName
            previewSymbolView.isHidden = false
            return
        }

        if let cached = previewLoader.cachedImage(forPath: path) {
            previewLoadTask?.cancel()
            previewLoadTask = nil
            activePreviewImagePath = path
            previewImageView.image = cached
            previewImageView.isHidden = false
            previewSymbolView.isHidden = true
            return
        }

        if previewLoader.cachedAvailability(forPath: path) == .missing {
            previewLoadTask?.cancel()
            previewLoadTask = nil
            activePreviewImagePath = path
            previewImageView.image = nil
            previewImageView.isHidden = true
            previewSymbolView.symbolName = symbolName
            previewSymbolView.isHidden = false
            return
        }

        if activePreviewImagePath == path && previewLoadTask != nil {
            previewSymbolView.symbolName = symbolName
            return
        }

        previewLoadTask?.cancel()
        previewLoadTask = nil
        activePreviewImagePath = path
        previewImageView.image = nil
        previewImageView.isHidden = true
        previewSymbolView.symbolName = symbolName
        previewSymbolView.isHidden = false

        let loader = previewLoader
        previewLoadTask = Task { @MainActor [weak self] in
            let result = await loader.loadPreview(forPath: path)
            guard let self, !Task.isCancelled, self.activePreviewImagePath == path else { return }
            self.previewLoadTask = nil
            if let image = result.image {
                self.previewImageView.image = image
                self.previewImageView.isHidden = false
                self.previewSymbolView.isHidden = true
                self.needsLayout = true
            } else {
                self.previewImageView.image = nil
                self.previewImageView.isHidden = true
                self.previewSymbolView.symbolName = BookmarksView.symbolName(for: self.bookmark.effectiveContentType)
                self.previewSymbolView.isHidden = false
                self.needsLayout = true
                if result.becameMissing {
                    self.onPreviewBecameMissing?(path)
                }
            }
        }
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        applyTheme()
    }

    @objc private func handleStarClicked() {
        onToggleStar?(bookmark.id)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyTheme()
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        onSelect?(bookmark.id)
        if event.clickCount >= 2 {
            onOpen?(bookmark)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(bookmark.id)
        onOpen?(bookmark)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == [.shift], event.keyCode == 109 else { return false }
        return presentContextMenu(event: event)
    }

    override func isAccessibilitySelected() -> Bool {
        isSelected
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []

        let openTitle = GotooL10n.text("bookmarks.menu.openInBrowser", defaultValue: "Open in Browser")
        actions.append(
            NSAccessibilityCustomAction(name: openTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.ctxOpen()
                    return true
                }
            }
        )

        let copyTitle = GotooL10n.text("bookmarks.menu.copyURL", defaultValue: "Copy URL")
        actions.append(
            NSAccessibilityCustomAction(name: copyTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.ctxCopyURL()
                    return true
                }
            }
        )

        let starTitle =
            bookmark.isStarred
            ? GotooL10n.text("bookmarks.menu.unfavourite", defaultValue: "Remove from Favourites")
            : GotooL10n.text("bookmarks.menu.favourite", defaultValue: "Add to Favourites")
        actions.append(
            NSAccessibilityCustomAction(name: starTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.handleStarClicked()
                    return true
                }
            }
        )

        let editTagsTitle = GotooL10n.text("bookmarks.menu.editTags", defaultValue: "Edit Tags…")
        actions.append(
            NSAccessibilityCustomAction(name: editTagsTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.ctxEditTags()
                    return true
                }
            }
        )

        if !collections.isEmpty {
            let movePrefix = GotooL10n.text("bookmarks.menu.moveToCollection", defaultValue: "Move to Collection")
            let unassignedTitle = GotooL10n.text("bookmarks.menu.unassigned", defaultValue: "No Collection")
            actions.append(
                NSAccessibilityCustomAction(name: "\(movePrefix): \(unassignedTitle)") { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return false }
                        self.onAssignCollection?(self.bookmark.id, nil)
                        return true
                    }
                }
            )
            for col in collections {
                let targetCollectionID = col.id
                actions.append(
                    NSAccessibilityCustomAction(name: "\(movePrefix): \(col.name)") { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return false }
                            self.onAssignCollection?(self.bookmark.id, targetCollectionID)
                            return true
                        }
                    }
                )
            }
        }

        let removeTitle = GotooL10n.text("bookmarks.menu.remove", defaultValue: "Remove Bookmark")
        actions.append(
            NSAccessibilityCustomAction(name: removeTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.ctxRemove()
                    return true
                }
            }
        )

        return actions
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownPoint = nil

        let pbItem = NSPasteboardItem()
        pbItem.setString(bookmark.id.uuidString, forType: FileDragDrop.bookmarkIDPasteboardType)
        if let urlStr = bookmark.webURL ?? bookmark.resolvedWebURL?.absoluteString {
            pbItem.setString(urlStr, forType: .URL)
            pbItem.setString(urlStr, forType: .string)
        }
        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        dragItem.setDraggingFrame(bounds, contents: nil)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.link, .move, .copy] : [.copy]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onSelect?(bookmark.id)
        return buildContextMenu()
    }

    @discardableResult
    func presentContextMenu(event: NSEvent? = nil) -> Bool {
        let menu = buildContextMenu()
        let anchorRect = NSRect(x: min(max(12, bounds.width - 12), 24), y: bounds.midY, width: 1, height: 1)
        if let onMenuPopUpForTesting, onMenuPopUpForTesting(menu, anchorRect) {
            return true
        }
        menu.popUp(positioning: nil, at: anchorRect.origin, in: self)
        return true
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(
            title: GotooL10n.text("bookmarks.menu.openInBrowser", defaultValue: "Open in Browser"),
            action: #selector(ctxOpen),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let copyItem = NSMenuItem(
            title: GotooL10n.text("bookmarks.menu.copyURL", defaultValue: "Copy URL"),
            action: #selector(ctxCopyURL),
            keyEquivalent: "c"
        )
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        menu.addItem(copyItem)

        let starTitle =
            bookmark.isStarred
            ? GotooL10n.text("bookmarks.menu.unfavourite", defaultValue: "Remove from Favourites")
            : GotooL10n.text("bookmarks.menu.favourite", defaultValue: "Add to Favourites")
        let starItem = NSMenuItem(title: starTitle, action: #selector(handleStarClicked), keyEquivalent: "")
        starItem.target = self
        menu.addItem(starItem)

        let editTitleItem = NSMenuItem(
            title: GotooL10n.text("bookmarks.menu.editTitle", defaultValue: "Edit Title…"),
            action: #selector(ctxEditTitle),
            keyEquivalent: ""
        )
        editTitleItem.target = self
        menu.addItem(editTitleItem)

        let tagItem = NSMenuItem(
            title: GotooL10n.text("bookmarks.menu.editTags", defaultValue: "Edit Tags…"),
            action: #selector(ctxEditTags),
            keyEquivalent: ""
        )
        tagItem.target = self
        menu.addItem(tagItem)

        if !collections.isEmpty {
            let collectionsItem = NSMenuItem(
                title: GotooL10n.text("bookmarks.menu.collections", defaultValue: "Collections"),
                action: nil,
                keyEquivalent: ""
            )
            let submenu = NSMenu()
            let noneItem = NSMenuItem(
                title: GotooL10n.text("bookmarks.menu.unassigned", defaultValue: "No Collection"),
                action: #selector(ctxClearCollections),
                keyEquivalent: ""
            )
            noneItem.target = self
            noneItem.state = bookmark.collectionIDs.isEmpty ? .on : .off
            submenu.addItem(noneItem)
            submenu.addItem(.separator())
            for col in collections {
                let colItem = NSMenuItem(title: col.name, action: #selector(ctxToggleCollection(_:)), keyEquivalent: "")
                colItem.target = self
                colItem.representedObject = col.id
                colItem.state = bookmark.belongsToCollection(col.id) ? .on : .off
                submenu.addItem(colItem)
            }
            collectionsItem.submenu = submenu
            menu.addItem(collectionsItem)
        }

        if !projectHubs.isEmpty, let webURL = bookmark.resolvedWebURL {
            let hubItem = NSMenuItem(
                title: GotooL10n.text("bookmarks.menu.addToProjectHub", defaultValue: "Add to Project Hub"),
                action: nil,
                keyEquivalent: ""
            )
            let hubSubmenu = NSMenu()
            for hub in projectHubs {
                let entry = NSMenuItem(title: hub.name, action: #selector(ctxPinToProjectHub(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = hub.id
                let isPinned = hub.items.contains {
                    $0.kind == .webLink && $0.target == webURL.absoluteString
                }
                entry.state = isPinned ? .on : .off
                hubSubmenu.addItem(entry)
            }
            hubItem.submenu = hubSubmenu
            menu.addItem(hubItem)
        }

        menu.addItem(.separator())
        let delItem = NSMenuItem(
            title: GotooL10n.text("bookmarks.menu.remove", defaultValue: "Remove Bookmark"),
            action: #selector(ctxRemove),
            keyEquivalent: ""
        )
        delItem.target = self
        menu.addItem(delItem)
        return menu
    }

    @discardableResult
    func copyURL(to pasteboard: NSPasteboard) -> Bool {
        guard let urlStr = bookmark.webURL ?? bookmark.resolvedWebURL?.absoluteString else { return false }
        pasteboard.clearContents()
        pasteboard.setString(urlStr, forType: .string)
        return true
    }

    @objc private func ctxOpen() { onOpen?(bookmark) }
    @objc private func ctxCopyURL() {
        _ = copyURL(to: pasteboardProvider?() ?? .general)
    }
    @objc private func ctxEditTitle() { onEditTitleRequested?(bookmark) }
    @objc private func ctxEditTags() { onEditTagsRequested?(bookmark) }
    @objc private func ctxClearCollections() {
        onAssignCollection?(bookmark.id, nil)
    }
    @objc private func ctxToggleCollection(_ sender: NSMenuItem) {
        guard let colID = sender.representedObject as? UUID else { return }
        if let onToggleCollection {
            onToggleCollection(bookmark.id, colID)
        } else {
            onAssignCollection?(bookmark.id, colID)
        }
    }
    @objc private func ctxPinToProjectHub(_ sender: NSMenuItem) {
        guard let hubID = sender.representedObject as? UUID,
            let url = bookmark.resolvedWebURL
        else { return }
        onPinToProjectHub?(url, hubID)
    }
    @objc private func ctxRemove() { onRemove?(bookmark.id) }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let m = Self.scaledMetrics(for: typographyTier)
        let starSide = m.starSide
        let iconW = max(14, DesignTokens.scaledDimension(14))

        switch layoutMode {
        case .list:
            previewBox.isHidden = true
            typeIconView.isHidden = false
            let listIconW = max(18, DesignTokens.scaledDimension(18))
            typeIconView.frame = NSRect(x: 12, y: 0, width: listIconW, height: h)
            starButton.frame = NSRect(x: w - starSide - 10, y: floor((h - starSide) / 2), width: starSide, height: starSide)

            let rightEdge = starButton.frame.minX - 6
            let domainW = min(160, max(70, ceil(domainLabel.intrinsicContentSize.width) + 8))
            let tagsW: CGFloat = tagsLabel.isHidden ? 0 : min(140, ceil(tagsLabel.intrinsicContentSize.width) + 8)
            let showTags = !tagsLabel.isHidden && w > 480
            let domainX = rightEdge - domainW - (showTags ? tagsW + 8 : 0)
            if showTags {
                tagsLabel.frame = NSRect(x: rightEdge - tagsW, y: 0, width: tagsW, height: h)
            } else {
                tagsLabel.frame = .zero
            }
            domainLabel.frame = NSRect(x: domainX, y: 0, width: domainW, height: h)
            let titleX = typeIconView.frame.maxX + 6
            titleLabel.frame = NSRect(x: titleX, y: 0, width: max(40, domainX - titleX - 8), height: h)

        case .headlines:
            let pad: CGFloat = 12
            let showThumb = w >= 380
            let thumbW: CGFloat = showThumb ? 112 : 0
            let thumbH: CGFloat = max(44, h - pad * 2)
            previewBox.isHidden = !showThumb
            typeIconView.isHidden = false
            if showThumb {
                previewBox.frame = NSRect(x: w - pad - thumbW, y: pad, width: thumbW, height: thumbH)
                previewImageView.frame = previewBox.bounds
                previewSymbolView.frame = previewBox.bounds
            }
            let textMaxW = max(80, w - pad * 2 - (showThumb ? thumbW + 12 : 0) - (starSide + 4))
            let titleH = max(DesignTokens.scaledDimension(22), m.titleLineHeight)
            let topRowH = max(titleH, starSide)
            starButton.frame = NSRect(
                x: pad + textMaxW + 4,
                y: pad + floor((topRowH - starSide) / 2),
                width: starSide,
                height: starSide
            )
            titleLabel.frame = NSRect(x: pad, y: pad, width: textMaxW, height: titleH)
            var nextY = pad + topRowH + 2
            typeIconView.frame = NSRect(x: pad, y: nextY, width: iconW, height: m.domainHeight)
            domainLabel.frame = NSRect(
                x: pad + iconW + 4,
                y: nextY,
                width: max(40, textMaxW - iconW - 4),
                height: m.domainHeight
            )
            nextY += m.domainHeight
            if !descriptionLabel.isHidden {
                nextY += 4
                descriptionLabel.frame = NSRect(x: pad, y: nextY, width: textMaxW, height: m.descriptionHeight)
                nextY += m.descriptionHeight
            }
            if !tagsLabel.isHidden {
                nextY += 4
                tagsLabel.frame = NSRect(x: pad, y: min(h - pad - m.tagsHeight, nextY), width: textMaxW, height: m.tagsHeight)
            }

        case .grid, .masonry:
            let pad: CGFloat = 10
            let innerW = max(40, w - pad * 2)
            let hasPreviewImage = !previewImageView.isHidden || Self.hasCachedPreviewImage(for: bookmark, previewLoader: previewLoader)
            let previewH: CGFloat = (layoutMode == .grid) ? 104 : (hasPreviewImage ? 124 : 44)
            previewBox.isHidden = false
            previewBox.frame = NSRect(x: pad, y: pad, width: innerW, height: previewH)
            previewImageView.frame = previewBox.bounds
            previewSymbolView.frame = previewBox.bounds

            typeIconView.isHidden = false
            var y = pad + previewH + 8
            let isLongMasonryTitle = (layoutMode == .masonry && bookmark.displayTitle.count > 44)
            let titleH =
                isLongMasonryTitle
                ? max(DesignTokens.scaledDimension(34), m.titleLineHeight * 2)
                : m.titleLineHeight
            let topRowH = max(titleH, starSide)
            starButton.frame = NSRect(
                x: w - pad - starSide,
                y: y + floor((topRowH - starSide) / 2),
                width: starSide,
                height: starSide
            )
            titleLabel.frame = NSRect(x: pad, y: y, width: max(40, innerW - starSide - 4), height: titleH)
            y += topRowH + 2
            typeIconView.frame = NSRect(x: pad, y: y, width: iconW, height: m.domainHeight)
            domainLabel.frame = NSRect(
                x: pad + iconW + 4,
                y: y,
                width: max(40, innerW - iconW - 4),
                height: m.domainHeight
            )
            y += m.domainHeight + 4
            if !descriptionLabel.isHidden && y + m.domainHeight <= h - pad {
                let reservedTagsH: CGFloat = tagsLabel.isHidden ? 0 : (m.tagsHeight + 4)
                let availDescH = max(m.domainHeight, h - y - pad - reservedTagsH)
                let descH = min(m.descriptionHeight, availDescH)
                descriptionLabel.frame = NSRect(x: pad, y: y, width: innerW, height: descH)
                y += descH + 4
            }
            if !tagsLabel.isHidden {
                let tagsY = min(max(y, h - pad - m.tagsHeight), max(y, h - m.tagsHeight))
                tagsLabel.frame = NSRect(x: pad, y: tagsY, width: innerW, height: m.tagsHeight)
            }
        }
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        if isSelected {
            layer?.backgroundColor = theme.accentSoft.cgColor
            layer?.borderColor = theme.accent.withAlphaComponent(0.7).cgColor
            layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        } else {
            layer?.backgroundColor = (isHovered ? theme.controlHover : theme.surfaceBackground).cgColor
            layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
            layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }

        previewBox.backgroundColor = theme.controlBg
        previewSymbolView.tintColor = theme.accent
        typeIconView.tintColor = theme.inkSecondary
        titleLabel.textColor = theme.inkPrimary
        domainLabel.textColor = theme.inkSecondary
        descriptionLabel.textColor = theme.inkSecondary
        tagsLabel.textColor = theme.accent

        starButton.isToggledOn = bookmark.isStarred
        let starSymbol = bookmark.isStarred ? "star.fill" : "star"
        if let img = GotooSymbolMetrics.configuredImage(starSymbol, pointSize: 12.5, weight: .medium) {
            img.isTemplate = true
            starButton.image = img
        }
        starButton.contentTintColor = bookmark.isStarred ? NSColor.systemYellow : theme.inkTertiary
        needsDisplay = true
    }

    func applyTextScale() {
        setTypographyTier(typographyTier)
        applyTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        let metrics = DesignTokens.typography(for: tier)
        titleLabel.font = DesignTokens.fontTitle(max(12, metrics.bodySize))
        domainLabel.font = DesignTokens.fontSmall(metrics.metaSize)
        descriptionLabel.font = DesignTokens.fontSmall(metrics.metaSize)
        tagsLabel.font = DesignTokens.fontSmall(max(10, metrics.metaSize - 0.5))
        needsLayout = true
    }
}
