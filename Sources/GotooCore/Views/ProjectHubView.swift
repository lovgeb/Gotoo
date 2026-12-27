import AppKit
import Foundation

/// Native AppKit virtual project hub view hosted inside `FileBrowserView` for `gotoo-hub://<uuid>` locations.
@MainActor
public final class ProjectHubView: NSView, NSTextFieldDelegate, GotooThemeable {
    public static let activityRailWidthThreshold: CGFloat = 720

    public var onOpenItem: ((ProjectHubItem) -> Void)?
    public var onSelectItem: ((ProjectHubItem?) -> Void)?
    public var onDropURLs: ((UUID, [URL]) -> Void)?
    public var onRemoveItem: ((UUID, UUID) -> Void)?
    public var onToggleStar: ((UUID, UUID) -> Void)?
    public var onLocateItem: ((UUID, UUID) -> Void)?
    public var onSetPinnedSlot: ((UUID, UUID, Int?) -> Void)?
    public var onPinItemToNextSlot: ((UUID, UUID) -> Void)?
    public var onRevealActivityItem: ((ProjectHubActivityItem) -> Void)?
    public var onPasteLinkRequested: ((UUID) -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var currentHub: ProjectHub?
    public private(set) var activeCategory: ProjectHubCategoryFilter = .all
    public private(set) var inlineFilterQuery: String = ""
    public private(set) var selectedItemID: UUID?
    public private(set) var typographyTier: TypographyTier = .standard
    public private(set) var activityItems: [ProjectHubActivityItem] = []

    public var mountedVolumeSnapshotsOverrideForTesting: [ProjectHubMountedVolumeSnapshot]?
    public var displayedItemsForTesting: [ProjectHubItem] { displayedItems }
    public var activityItemsForTesting: [ProjectHubActivityItem] { activityItems }
    public var isActivityRailDockedForTesting: Bool { isActivityRailDocked }
    public var isActivityToggleButtonVisibleForTesting: Bool { !activityToggleBtn.isHidden }
    public var activeFolderWatcherCountForTesting: Int { folderWatchers.count }
    public var cardBorderWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }
    internal var categoryButtonsForTesting: [GotooPillButton] {
        categoryButtons.map(\.button)
    }
    internal var itemCardViewsForTesting: [ProjectHubItemCardView] {
        itemCardViews
    }
    internal var pinnedChipViewsForTesting: [ProjectHubPinnedChipView] {
        pinnedChipViews
    }
    internal var activityRowViewsForTesting: [ProjectHubActivityRowView] {
        activityRailView.rowViewsForTesting
    }

    private var displayedItems: [ProjectHubItem] = []
    private var isFilterFocused = false
    private var isDropTargeted = false
    private var isActivityRailDocked: Bool {
        bounds.width >= Self.activityRailWidthThreshold
    }

    private let activityScanner = ProjectHubActivityScanner()
    private var folderWatchers: [String: DirectoryWatcher] = [:]
    nonisolated(unsafe) private var activityScanTask: Task<Void, Never>?

    private let headerContainer = BackgroundView(frame: .zero)
    private let hubIconView = GotooCenteredSymbolView(symbol: ProjectHub.defaultIconName, pointSize: 16, weight: .semibold)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(15))
    private let countBadgeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .center)
    private let filterContainer = BackgroundView(frame: .zero)
    private let filterIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 11.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("hub.filter.accessibility", defaultValue: "Filter project hub items")
    )
    private let filterField = GotooFocusAwareTextField(frame: .zero)
    private let pasteLinkBtn = GotooPillButton(
        title: GotooL10n.text("hub.action.pasteLink", defaultValue: "Paste Link"),
        symbol: "link.badge.plus",
        style: .neutral,
        tooltip: GotooL10n.text("hub.action.pasteLink.tooltip", defaultValue: "Paste link or item from clipboard (⌘V)")
    )

    private let categoryBar = NSView(frame: .zero)
    private var categoryButtons: [(filter: ProjectHubCategoryFilter, button: GotooPillButton)] = []
    private let activityToggleBtn = GotooPillButton(
        title: GotooL10n.text("hub.activity.title", defaultValue: "Changed Lately"),
        symbol: "clock.arrow.circlepath",
        style: .neutral,
        tooltip: GotooL10n.text("hub.activity.toggleTooltip", defaultValue: "Show recently changed files across hub folders"),
        isToggleable: true
    )

    private let pinnedStripContainer = NSView(frame: .zero)
    private let pinnedStripIcon = GotooCenteredSymbolView(symbol: "pin.fill", pointSize: 10.5, weight: .medium)
    private let pinnedStripLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hub.pinned.sectionTitle", defaultValue: "Pinned"),
        font: DesignTokens.fontSmall(11)
    )
    private var pinnedChipViews: [ProjectHubPinnedChipView] = []
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private var itemCardViews: [ProjectHubItemCardView] = []

    private let activityRailDivider = HairlineView(frame: .zero)
    private let activityRailView = ProjectHubActivityRailView(frame: .zero)
    private var activityPopover: NSPopover?
    private var popoverRailView: ProjectHubActivityRailView?

    private let emptyStateBox = NSView(frame: .zero)
    private let emptyIconView = GotooCenteredSymbolView(symbol: "square.grid.2x2", pointSize: 28, weight: .regular)
    private let emptyTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(14), alignment: .center)
    private let emptyHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12), alignment: .center)

    public override var isFlipped: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        activityScanTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes(FileDragDrop.acceptedBookmarkAndHubDraggedTypes)

        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel(GotooL10n.text("hub.accessibility.container", defaultValue: "Project Hub"))

        headerContainer.cornerRadius = DesignTokens.radiusNone
        addSubview(headerContainer)

        headerContainer.addSubview(hubIconView)
        headerContainer.addSubview(titleLabel)
        headerContainer.addSubview(countBadgeLabel)

        filterContainer.cornerRadius = DesignTokens.radiusPill
        filterContainer.addSubview(filterIcon)
        filterField.font = DesignTokens.fontSmall(12)
        filterField.placeholderString = GotooL10n.text("hub.filter.placeholder", defaultValue: "Filter hub items…")
        filterField.setAccessibilityLabel(GotooL10n.text("hub.filter.accessibility", defaultValue: "Filter project hub items"))
        filterField.delegate = self
        filterField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isFilterFocused = focused
            self.applyFilterContainerTheme()
        }
        filterContainer.addSubview(filterField)
        headerContainer.addSubview(filterContainer)

        pasteLinkBtn.target = self
        pasteLinkBtn.action = #selector(handlePasteLinkClicked)
        pasteLinkBtn.setAccessibilityLabel(GotooL10n.text("hub.action.pasteLink", defaultValue: "Paste Link"))
        headerContainer.addSubview(pasteLinkBtn)

        addSubview(categoryBar)
        for filter in ProjectHubCategoryFilter.allCases {
            let isActive = filter == activeCategory
            let btn = GotooPillButton(
                title: Self.localizedTitle(for: filter),
                symbol: Self.symbolName(for: filter),
                style: isActive ? .accent : .neutral,
                tooltip: Self.localizedTitle(for: filter),
                isToggleable: true
            )
            btn.isToggledOn = isActive
            btn.target = self
            btn.action = #selector(handleCategoryClicked(_:))
            btn.tag = ProjectHubCategoryFilter.allCases.firstIndex(of: filter) ?? 0
            btn.setAccessibilityLabel(Self.localizedTitle(for: filter))
            categoryBar.addSubview(btn)
            categoryButtons.append((filter, btn))
        }

        activityToggleBtn.target = self
        activityToggleBtn.action = #selector(handleToggleActivityPopover)
        activityToggleBtn.setAccessibilityLabel(GotooL10n.text("hub.activity.title", defaultValue: "Changed Lately"))
        categoryBar.addSubview(activityToggleBtn)

        pinnedStripContainer.addSubview(pinnedStripIcon)
        pinnedStripContainer.addSubview(pinnedStripLabel)
        pinnedStripContainer.isHidden = true
        addSubview(pinnedStripContainer)

        addSubview(headerDivider)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        addSubview(activityRailDivider)
        activityRailView.onSelectActivityItem = { [weak self] item in
            self?.onFocused?()
            self?.onRevealActivityItem?(item)
        }
        addSubview(activityRailView)

        emptyStateBox.addSubview(emptyIconView)
        emptyStateBox.addSubview(emptyTitleLabel)
        emptyStateBox.addSubview(emptyHintLabel)
        addSubview(emptyStateBox)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAvailabilityNotification),
            name: AppState.projectHubAvailabilityDidChangeNotification,
            object: nil
        )

        applyTheme()
    }

    @objc private func handleAvailabilityNotification() {
        refreshAvailability()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopActivityMonitoring()
        } else if !isHidden, currentHub != nil {
            syncActivityMonitoringAndScan()
        }
    }

    public func stopActivityMonitoring() {
        activityScanTask?.cancel()
        activityScanTask = nil
        for watcher in folderWatchers.values {
            watcher.stop()
        }
        folderWatchers.removeAll()
        activityPopover?.performClose(nil)
        activityToggleBtn.isToggledOn = false
    }

    public func refreshAvailability() {
        guard currentHub != nil else { return }
        let snapshots = currentMountedVolumes()
        for card in itemCardViews {
            card.updateAvailability(card.item.resolveAvailability(mountedVolumes: snapshots))
        }
        syncFolderWatchers(mountedVolumes: snapshots)
        needsLayout = true
    }

    public func update(hub: ProjectHub?) {
        let hubChanged = currentHub?.id != hub?.id
        currentHub = hub
        if hubChanged {
            activeCategory = .all
            inlineFilterQuery = ""
            filterField.stringValue = ""
            selectedItemID = nil
            activityItems = []
            activityRailView.update(items: [], hasLocalFolders: false)
            popoverRailView?.update(items: [], hasLocalFolders: false)
            updateCategoryButtonStyles()
        }
        hubIconView.symbolName = hub?.iconName ?? ProjectHub.defaultIconName
        titleLabel.stringValue = hub?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        reloadPinnedStrip()
        reloadItems()
        if hub == nil || isHidden {
            stopActivityMonitoring()
        } else {
            syncActivityMonitoringAndScan()
        }
        applyTheme()
        needsLayout = true
    }

    public func refreshActivityNow() async {
        guard let hub = currentHub else {
            activityItems = []
            activityRailView.update(items: [], hasLocalFolders: false)
            popoverRailView?.update(items: [], hasLocalFolders: false)
            return
        }
        let folders = localAvailableFolderURLs(in: hub, mountedVolumes: currentMountedVolumes())
        let scanned = await activityScanner.scan(folderURLs: folders)
        guard currentHub?.id == hub.id else { return }
        activityItems = scanned
        activityRailView.update(items: scanned, hasLocalFolders: !folders.isEmpty)
        popoverRailView?.update(items: scanned, hasLocalFolders: !folders.isEmpty)
    }

    public func setCategoryFilter(_ category: ProjectHubCategoryFilter) {
        guard activeCategory != category else { return }
        activeCategory = category
        updateCategoryButtonStyles()
        reloadItems()
        needsLayout = true
    }

    public func setInlineFilter(_ query: String) {
        inlineFilterQuery = query
        if filterField.stringValue != query {
            filterField.stringValue = query
        }
        reloadItems()
        needsLayout = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        filterField.font = scale.controlFont
        emptyHintLabel.font = scale.listMetaFont
        for card in itemCardViews {
            card.setTypographyTier(tier)
        }
        for chip in pinnedChipViews {
            chip.setTypographyTier(tier)
        }
        activityRailView.setTypographyTier(tier)
        popoverRailView?.setTypographyTier(tier)
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        headerContainer.backgroundColor = theme.canvasBackground
        hubIconView.tintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        countBadgeLabel.textColor = theme.inkSecondary
        filterIcon.tintColor = theme.inkTertiary
        filterField.textColor = theme.inkPrimary
        pinnedStripIcon.tintColor = theme.accent
        pinnedStripLabel.textColor = theme.inkSecondary
        emptyIconView.tintColor = theme.inkTertiary
        emptyTitleLabel.textColor = theme.inkPrimary
        emptyHintLabel.textColor = theme.inkSecondary

        if isDropTargeted {
            layer?.borderWidth = 1.5
            layer?.borderColor = theme.accent.cgColor
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = NSColor.clear.cgColor
        }

        applyFilterContainerTheme()
        updateCategoryButtonStyles()
        for chip in pinnedChipViews {
            chip.applyTheme()
        }
        for card in itemCardViews {
            card.applyTheme()
        }
        activityRailView.applyTheme()
        popoverRailView?.applyTheme()
        needsLayout = true
    }

    private func currentMountedVolumes() -> [ProjectHubMountedVolumeSnapshot] {
        mountedVolumeSnapshotsOverrideForTesting ?? ProjectHubItem.currentMountedVolumeSnapshots()
    }

    private func localAvailableFolderURLs(
        in hub: ProjectHub,
        mountedVolumes: [ProjectHubMountedVolumeSnapshot]
    ) -> [URL] {
        hub.items.compactMap { item -> URL? in
            guard item.isLocalDiskReference,
                item.kind == .folder || item.isDirectory,
                item.resolveAvailability(mountedVolumes: mountedVolumes) == .available,
                let url = item.resolvedURL,
                url.isFileURL
            else {
                return nil
            }
            return url
        }
    }

    private func syncActivityMonitoringAndScan() {
        let snapshots = currentMountedVolumes()
        syncFolderWatchers(mountedVolumes: snapshots)
        scheduleActivityScan(mountedVolumes: snapshots)
    }

    private func syncFolderWatchers(mountedVolumes: [ProjectHubMountedVolumeSnapshot]) {
        guard let hub = currentHub, !isHidden else {
            for watcher in folderWatchers.values {
                watcher.stop()
            }
            folderWatchers.removeAll()
            return
        }
        let folders = localAvailableFolderURLs(in: hub, mountedVolumes: mountedVolumes)
        let desiredPaths = Set(folders.map(\.path))

        for (path, watcher) in folderWatchers where !desiredPaths.contains(path) {
            watcher.stop()
            folderWatchers.removeValue(forKey: path)
        }
        for url in folders where folderWatchers[url.path] == nil {
            let watcher = DirectoryWatcher()
            watcher.onChange = { [weak self] in
                guard let self else { return }
                self.scheduleActivityScan(mountedVolumes: self.currentMountedVolumes())
            }
            watcher.watch(url: url)
            folderWatchers[url.path] = watcher
        }
    }

    private func scheduleActivityScan(mountedVolumes: [ProjectHubMountedVolumeSnapshot]) {
        activityScanTask?.cancel()
        guard let hub = currentHub, !isHidden else {
            activityItems = []
            activityRailView.update(items: [], hasLocalFolders: false)
            popoverRailView?.update(items: [], hasLocalFolders: false)
            return
        }
        let hubID = hub.id
        let folders = localAvailableFolderURLs(in: hub, mountedVolumes: mountedVolumes)
        if folders.isEmpty {
            activityItems = []
            activityRailView.update(items: [], hasLocalFolders: false)
            popoverRailView?.update(items: [], hasLocalFolders: false)
            return
        }
        let scanner = activityScanner
        activityScanTask = Task { [weak self] in
            let scanned = await scanner.scan(folderURLs: folders)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentHub?.id == hubID else { return }
                self.activityItems = scanned
                self.activityRailView.update(items: scanned, hasLocalFolders: true)
                self.popoverRailView?.update(items: scanned, hasLocalFolders: true)
            }
        }
    }

    private func applyFilterContainerTheme() {
        let theme = AppState.shared.resolvedTheme
        filterContainer.backgroundColor = theme.controlBg
        if isFilterFocused {
            filterContainer.borderWidth = 1.5
            filterContainer.borderColor = theme.accent
        } else {
            filterContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            filterContainer.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder
        }
    }

    private func updateCategoryButtonStyles() {
        for pair in categoryButtons {
            let isActive = pair.filter == activeCategory
            pair.button.style = isActive ? .accent : .neutral
            pair.button.isToggledOn = isActive
        }
    }

    private func reloadPinnedStrip() {
        for chip in pinnedChipViews {
            chip.removeFromSuperview()
        }
        pinnedChipViews.removeAll()

        let pinned = currentHub?.pinnedItems ?? []
        pinnedStripContainer.isHidden = pinned.isEmpty
        guard !pinned.isEmpty else { return }

        for item in pinned {
            guard let slot = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) else { continue }
            let chip = ProjectHubPinnedChipView(item: item, slot: slot, typographyTier: typographyTier)
            chip.onOpen = { [weak self] opened in
                self?.onFocused?()
                self?.onOpenItem?(opened)
            }
            chip.onSetPinnedSlot = { [weak self] targetItem, newSlot in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onSetPinnedSlot?(targetItem.id, hubID, newSlot)
            }
            pinnedStripContainer.addSubview(chip)
            pinnedChipViews.append(chip)
        }
    }

    private func reloadItems() {
        for card in itemCardViews {
            card.removeFromSuperview()
        }
        itemCardViews.removeAll()

        guard let hub = currentHub else {
            displayedItems = []
            countBadgeLabel.stringValue = "0"
            updateEmptyStateVisibility()
            onKeyViewLoopNeedsRebuild?()
            return
        }

        let snapshots = currentMountedVolumes()
        displayedItems = hub.filteredItems(category: activeCategory, query: inlineFilterQuery)
        countBadgeLabel.stringValue = "\(displayedItems.count)"

        for item in displayedItems {
            let availability = item.resolveAvailability(mountedVolumes: snapshots)
            let card = ProjectHubItemCardView(
                item: item,
                availability: availability,
                isSelected: item.id == selectedItemID,
                typographyTier: typographyTier
            )
            card.onSelect = { [weak self] selected in
                guard let self else { return }
                self.selectedItemID = selected.id
                self.onFocused?()
                self.updateCardSelectionState()
                self.onSelectItem?(selected)
            }
            card.onOpen = { [weak self] opened in
                self?.onFocused?()
                self?.onOpenItem?(opened)
            }
            card.onToggleStar = { [weak self] toggled in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onToggleStar?(toggled.id, hubID)
            }
            card.onRemove = { [weak self] removed in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onRemoveItem?(removed.id, hubID)
            }
            card.onLocate = { [weak self] missing in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onFocused?()
                self.onLocateItem?(missing.id, hubID)
            }
            card.onTogglePin = { [weak self] targetItem in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onFocused?()
                if targetItem.pinnedSlot != nil {
                    self.onSetPinnedSlot?(targetItem.id, hubID, nil)
                } else {
                    self.onPinItemToNextSlot?(targetItem.id, hubID)
                }
            }
            card.onSetPinnedSlot = { [weak self] targetItem, slot in
                guard let self, let hubID = self.currentHub?.id else { return }
                self.onFocused?()
                self.onSetPinnedSlot?(targetItem.id, hubID, slot)
            }
            documentView.addSubview(card)
            itemCardViews.append(card)
        }
        updateEmptyStateVisibility()
        layoutCards()
        onKeyViewLoopNeedsRebuild?()
    }

    private func updateCardSelectionState() {
        for card in itemCardViews {
            card.isSelected = (card.item.id == selectedItemID)
        }
    }

    private func updateEmptyStateVisibility() {
        let isEmpty = displayedItems.isEmpty
        emptyStateBox.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
        if isEmpty {
            let hasItemsAtAll = !(currentHub?.items.isEmpty ?? true)
            if hasItemsAtAll {
                emptyIconView.symbolName = "line.3.horizontal.decrease.circle"
                emptyTitleLabel.stringValue = GotooL10n.text("hub.empty.filtered.title", defaultValue: "No matching items")
                emptyHintLabel.stringValue = GotooL10n.text(
                    "hub.empty.filtered.hint",
                    defaultValue: "Try switching the category filter or clearing your search query."
                )
            } else {
                emptyIconView.symbolName = currentHub?.iconName ?? ProjectHub.defaultIconName
                emptyTitleLabel.stringValue = GotooL10n.text("hub.empty.title", defaultValue: "This project hub is empty")
                emptyHintLabel.stringValue = GotooL10n.text(
                    "hub.empty.hint",
                    defaultValue: "Drag local folders, files, cloud items, or press ⌘V to pin web links without moving source files."
                )
            }
        }
    }

    public override func layout() {
        super.layout()
        let pad: CGFloat = 16
        let headerH: CGFloat = 46
        headerContainer.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerH)

        let pasteW: CGFloat = min(116, max(88, bounds.width * 0.18))
        let pasteH: CGFloat = 26
        let pasteX = max(pad, bounds.width - pad - pasteW)
        pasteLinkBtn.frame = NSRect(x: pasteX, y: floor((headerH - pasteH) / 2), width: pasteW, height: pasteH)

        let filterW: CGFloat = min(210, max(120, bounds.width * 0.28))
        let filterH: CGFloat = 26
        let filterX = max(pad + 140, pasteX - 8 - filterW)
        let showFilter = bounds.width >= 420
        filterContainer.isHidden = !showFilter
        if showFilter {
            filterContainer.frame = NSRect(x: filterX, y: floor((headerH - filterH) / 2), width: filterW, height: filterH)
            filterIcon.frame = NSRect(x: 8, y: 0, width: 14, height: filterH)
            filterField.frame = NSRect(x: 26, y: 0, width: max(40, filterW - 34), height: filterH)
        }

        hubIconView.frame = NSRect(x: pad, y: 0, width: 20, height: headerH)
        let rightLimit = showFilter ? filterX - 10 : pasteX - 10
        let countW: CGFloat = 28
        let titleMaxW = max(60, rightLimit - (pad + 26) - countW - 6)
        titleLabel.frame = NSRect(x: pad + 26, y: 0, width: titleMaxW, height: headerH)
        countBadgeLabel.frame = NSRect(x: titleLabel.frame.maxX + 4, y: 0, width: countW, height: headerH)

        let pillH = DesignTokens.scaledDimension(24)
        let catBarH = pillH + 10
        categoryBar.frame = NSRect(x: 0, y: headerH, width: bounds.width, height: catBarH)

        let dockedRail = isActivityRailDocked
        activityToggleBtn.isHidden = dockedRail
        if dockedRail, activityPopover?.isShown == true {
            activityPopover?.performClose(nil)
            activityToggleBtn.isToggledOn = false
        }

        let pillY = floor((catBarH - pillH) / 2)
        var toggleMinX = bounds.width - pad
        if !dockedRail {
            let toggleTitleW = (activityToggleBtn.title as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11.5)]).width
            let showIconOnly = bounds.width < 520
            activityToggleBtn.compactIconOnly = showIconOnly
            let toggleW = showIconOnly ? max(28, pillH) : min(148, ceil(toggleTitleW) + 34)
            toggleMinX = max(pad, bounds.width - pad - toggleW)
            activityToggleBtn.frame = NSRect(x: toggleMinX, y: pillY, width: toggleW, height: pillH)
        }

        var cx = pad
        let catMaxX = dockedRail ? bounds.width - pad : toggleMinX - 8
        for pair in categoryButtons {
            let titleWidth = (pair.button.title as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11.5)]).width
            let btnW = ceil(titleWidth) + 34
            if cx + btnW <= catMaxX || pair.filter == .all {
                pair.button.isHidden = false
                pair.button.frame = NSRect(x: cx, y: pillY, width: min(btnW, max(44, catMaxX - cx)), height: pillH)
                cx += pair.button.frame.width + 6
            } else {
                pair.button.isHidden = true
            }
        }

        var currentY = headerH + catBarH

        if !pinnedStripContainer.isHidden {
            let chipH = DesignTokens.scaledDimension(26)
            let stripH = chipH + 10
            pinnedStripContainer.frame = NSRect(x: 0, y: currentY, width: bounds.width, height: stripH)
            pinnedStripIcon.frame = NSRect(x: pad, y: 0, width: 14, height: stripH)
            let labelW =
                ceil((pinnedStripLabel.stringValue as NSString).size(withAttributes: [.font: pinnedStripLabel.font ?? DesignTokens.fontSmall(11)]).width) + 6
            pinnedStripLabel.frame = NSRect(x: pinnedStripIcon.frame.maxX + 4, y: 0, width: labelW, height: stripH)

            let chipStartX = pinnedStripLabel.frame.maxX + 8
            let availableW = max(0, bounds.width - pad - chipStartX)
            let chipGap: CGFloat = 6
            let chipCount = max(1, pinnedChipViews.count)
            let maxChipW = floor((availableW - chipGap * CGFloat(chipCount - 1)) / CGFloat(chipCount))
            let chipY = floor((stripH - chipH) / 2)
            var chipX = chipStartX
            for chip in pinnedChipViews {
                let desiredW = min(max(108, chip.preferredWidth), max(84, min(190, maxChipW)))
                let remaining = bounds.width - pad - chipX
                if remaining >= 72 {
                    chip.isHidden = false
                    chip.frame = NSRect(x: chipX, y: chipY, width: min(desiredW, remaining), height: chipH)
                    chip.needsLayout = true
                    chipX += chip.frame.width + chipGap
                } else {
                    chip.isHidden = true
                }
            }
            currentY += stripH
        }

        headerDivider.frame = NSRect(x: 0, y: currentY, width: bounds.width, height: 1)

        let bodyY = currentY + 1
        let bodyH = max(0, bounds.height - bodyY)

        let gridWidth: CGFloat
        if dockedRail {
            let railW = min(260, max(210, floor(bounds.width * 0.30)))
            gridWidth = max(240, bounds.width - railW - 1)
            activityRailDivider.isHidden = false
            activityRailView.isHidden = false
            activityRailDivider.frame = NSRect(x: gridWidth, y: bodyY, width: 1, height: bodyH)
            activityRailView.frame = NSRect(x: gridWidth + 1, y: bodyY, width: max(0, bounds.width - gridWidth - 1), height: bodyH)
            activityRailView.needsLayout = true
        } else {
            gridWidth = bounds.width
            activityRailDivider.isHidden = true
            activityRailView.isHidden = true
        }

        let gridRect = NSRect(x: 0, y: bodyY, width: gridWidth, height: bodyH)
        scrollView.frame = gridRect
        emptyStateBox.frame = gridRect

        if !emptyStateBox.isHidden {
            let centerY = floor(gridRect.height * 0.42)
            emptyIconView.frame = NSRect(x: floor((gridRect.width - 40) / 2), y: max(20, centerY - 38), width: 40, height: 34)
            emptyTitleLabel.frame = NSRect(x: 24, y: emptyIconView.frame.maxY + 8, width: max(80, gridRect.width - 48), height: 22)
            emptyHintLabel.frame = NSRect(x: 32, y: emptyTitleLabel.frame.maxY + 4, width: max(80, gridRect.width - 64), height: 22)
        }

        layoutCards()
    }

    private func layoutCards() {
        let pad: CGFloat = 16
        let gap: CGFloat = 10
        let contentW = max(200, scrollView.bounds.width - pad * 2)
        let minCardW: CGFloat = 220
        let columns = max(1, Int(floor((contentW + gap) / (minCardW + gap))))
        let cardW = floor((contentW - gap * CGFloat(columns - 1)) / CGFloat(columns))
        let cardH = ProjectHubItemCardView.cardMetrics(for: typographyTier).cardHeight

        for (index, card) in itemCardViews.enumerated() {
            let col = index % columns
            let row = index / columns
            let x = pad + CGFloat(col) * (cardW + gap)
            let y = pad + CGFloat(row) * (cardH + gap)
            card.frame = NSRect(x: x, y: y, width: cardW, height: cardH)
            card.needsLayout = true
        }
        let rows = itemCardViews.isEmpty ? 0 : ((itemCardViews.count - 1) / columns + 1)
        let totalH = max(scrollView.bounds.height, pad * 2 + CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap)
        documentView.frame = NSRect(x: 0, y: 0, width: scrollView.bounds.width, height: totalH)
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === filterField else { return }
        inlineFilterQuery = filterField.stringValue
        reloadItems()
        needsLayout = true
    }

    @objc private func handleCategoryClicked(_ sender: NSButton) {
        let all = ProjectHubCategoryFilter.allCases
        guard all.indices.contains(sender.tag) else { return }
        setCategoryFilter(all[sender.tag])
    }

    @objc private func handlePasteLinkClicked() {
        guard let hubID = currentHub?.id else { return }
        onFocused?()
        onPasteLinkRequested?(hubID)
    }

    @objc private func handleToggleActivityPopover() {
        onFocused?()
        if let popover = activityPopover, popover.isShown {
            popover.performClose(nil)
            activityToggleBtn.isToggledOn = false
            return
        }
        let rail = ProjectHubActivityRailView(frame: NSRect(x: 0, y: 0, width: 280, height: 340))
        rail.setTypographyTier(typographyTier)
        let hasFolders = currentHub.map { !localAvailableFolderURLs(in: $0, mountedVolumes: currentMountedVolumes()).isEmpty } ?? false
        rail.update(items: activityItems, hasLocalFolders: hasFolders)
        rail.onSelectActivityItem = { [weak self] item in
            self?.activityPopover?.performClose(nil)
            self?.activityToggleBtn.isToggledOn = false
            self?.onRevealActivityItem?(item)
        }
        popoverRailView = rail

        let vc = NSViewController()
        vc.view = rail
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 280, height: 340)
        popover.contentViewController = vc
        activityPopover = popover
        activityToggleBtn.isToggledOn = true
        popover.show(relativeTo: activityToggleBtn.bounds, of: activityToggleBtn, preferredEdge: .maxY)
    }

    public override func mouseDown(with event: NSEvent) {
        onFocused?()
        super.mouseDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == [.control, .option],
            let chars = event.charactersIgnoringModifiers,
            chars.count == 1,
            let slot = Int(chars),
            (1...ProjectHubItem.maxPinnedSlots).contains(slot)
        else {
            return super.performKeyEquivalent(with: event)
        }
        if let window {
            let responder = window.firstResponder
            let isFocusedHere: Bool
            if let view = responder as? NSView {
                isFocusedHere = (view === self || view.isDescendant(of: self))
            } else {
                isFocusedHere = (responder === window && window.contentView === self)
            }
            guard isFocusedHere else {
                return super.performKeyEquivalent(with: event)
            }
        }
        guard let item = currentHub?.pinnedItem(forSlot: slot) else {
            return false
        }
        onFocused?()
        onOpenItem?(item)
        return true
    }

    // MARK: - Drag and Drop Pinning

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard currentHub != nil else { return [] }
        let urls = FileDragDrop.droppedURLsIncludingWeb(from: sender)
        guard !urls.isEmpty else { return [] }
        isDropTargeted = true
        applyTheme()
        return .link
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        if isDropTargeted {
            isDropTargeted = false
            applyTheme()
        }
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isDropTargeted {
            isDropTargeted = false
            applyTheme()
        }
        guard let hubID = currentHub?.id else { return false }
        let urls = FileDragDrop.droppedURLsIncludingWeb(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(hubID, urls)
        return true
    }

    public static func localizedTitle(for filter: ProjectHubCategoryFilter) -> String {
        switch filter {
        case .all:
            return GotooL10n.text("hub.filter.all", defaultValue: "All")
        case .folders:
            return GotooL10n.text("hub.filter.folders", defaultValue: "Folders")
        case .files:
            return GotooL10n.text("hub.filter.files", defaultValue: "Files")
        case .images:
            return GotooL10n.text("hub.filter.images", defaultValue: "Images")
        case .documents:
            return GotooL10n.text("hub.filter.documents", defaultValue: "Documents")
        case .links:
            return GotooL10n.text("hub.filter.links", defaultValue: "Links")
        }
    }

    public static func symbolName(for filter: ProjectHubCategoryFilter) -> String {
        switch filter {
        case .all: return "square.grid.2x2"
        case .folders: return "folder"
        case .files: return "doc"
        case .images: return "photo"
        case .documents: return "doc.text"
        case .links: return "globe"
        }
    }
}

/// Pinned quick-open chip displayed in the top Pinned strip of `ProjectHubView` with `⌃⌥1`–`⌃⌥6` badge.
@MainActor
internal final class ProjectHubPinnedChipView: GotooFocusableView, GotooThemeable {
    let item: ProjectHubItem
    let slot: Int
    private(set) var typographyTier: TypographyTier
    var onOpen: ((ProjectHubItem) -> Void)?
    var onSetPinnedSlot: ((ProjectHubItem, Int?) -> Void)?

    private let symbolView: GotooCenteredSymbolView
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let shortcutBadgeBg = BackgroundView(frame: .zero)
    private let shortcutBadgeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10), alignment: .center)

    internal var symbolViewForTesting: GotooCenteredSymbolView { symbolView }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var shortcutBadgeLabelForTesting: NSTextField { shortcutBadgeLabel }

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusPill }

    var preferredWidth: CGFloat {
        let titleFont = titleLabel.font ?? DesignTokens.fontSmall(11.5)
        let titleW = ceil((titleLabel.stringValue as NSString).size(withAttributes: [.font: titleFont]).width)
        let badgeFont = shortcutBadgeLabel.font ?? DesignTokens.fontMonoDigits(10)
        let badgeW = ceil((shortcutBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 10
        return 8 + 14 + 5 + titleW + 6 + badgeW + 6
    }

    init(item: ProjectHubItem, slot: Int, typographyTier: TypographyTier = .standard) {
        self.item = item
        self.slot = slot
        self.typographyTier = typographyTier
        self.symbolView = GotooCenteredSymbolView(symbol: item.symbolName, pointSize: 11.5, weight: .medium)
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        titleLabel.font = scale.controlFont
        shortcutBadgeLabel.font = scale.microFont
        needsLayout = true
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusPill

        let shortcutText = "⌃⌥\(slot)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.displayTitle), \(shortcutText)")
        toolTip = "\(item.displayTitle) (\(shortcutText))\n\(item.displaySubtitle)"

        titleLabel.stringValue = item.displayTitle
        (titleLabel.cell as? OpticallyCenteredTextFieldCell)?.centerByInkContent = true
        shortcutBadgeLabel.stringValue = shortcutText
        shortcutBadgeBg.cornerRadius = DesignTokens.radiusPill
        shortcutBadgeBg.addSubview(shortcutBadgeLabel)

        addSubview(symbolView)
        addSubview(titleLabel)
        addSubview(shortcutBadgeBg)
        applyTheme()
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.controlBg.cgColor
        layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor

        symbolView.tintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        shortcutBadgeBg.backgroundColor = theme.surfaceBackground
        shortcutBadgeLabel.textColor = theme.inkSecondary
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onOpen?(item)
        return true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let pad: CGFloat = 8
        let badgeFont = shortcutBadgeLabel.font ?? DesignTokens.fontMonoDigits(10)
        let badgeW = max(28, ceil((shortcutBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 10)
        let badgeH = max(16, h - 8)
        let badgeX = max(pad, bounds.width - 5 - badgeW)

        symbolView.frame = NSRect(x: pad, y: 0, width: 14, height: h)
        shortcutBadgeBg.frame = NSRect(x: badgeX, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        shortcutBadgeLabel.frame = shortcutBadgeBg.bounds

        let titleX = symbolView.frame.maxX + 5
        let titleW = max(0, shortcutBadgeBg.frame.minX - titleX - 5)
        titleLabel.frame = NSRect(x: titleX, y: 0, width: titleW, height: h)
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onOpen?(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let openItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.open", defaultValue: "Open"),
            action: #selector(handleMenuOpen),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let moveSubmenu = NSMenu()
        let slotFormat = GotooL10n.text("hub.pinned.slotFormat", defaultValue: "Slot %d (⌃⌥%d)")
        for targetSlot in 1...ProjectHubItem.maxPinnedSlots {
            let slotItem = NSMenuItem(
                title: String(format: slotFormat, targetSlot, targetSlot),
                action: #selector(handleMenuMoveToSlot(_:)),
                keyEquivalent: ""
            )
            slotItem.target = self
            slotItem.tag = targetSlot
            slotItem.state = (targetSlot == slot) ? .on : .off
            moveSubmenu.addItem(slotItem)
        }
        let moveParent = NSMenuItem(
            title: GotooL10n.text("hub.pinned.moveToSlot", defaultValue: "Move to Pinned Slot"),
            action: nil,
            keyEquivalent: ""
        )
        moveParent.submenu = moveSubmenu
        menu.addItem(moveParent)

        menu.addItem(.separator())

        let unpinItem = NSMenuItem(
            title: GotooL10n.text("hub.pinned.unpin", defaultValue: "Unpin from Top Bar"),
            action: #selector(handleMenuUnpin),
            keyEquivalent: ""
        )
        unpinItem.target = self
        menu.addItem(unpinItem)
        return menu
    }

    @objc private func handleMenuOpen() {
        onOpen?(item)
    }

    @objc private func handleMenuMoveToSlot(_ sender: NSMenuItem) {
        onSetPinnedSlot?(item, sender.tag)
    }

    @objc private func handleMenuUnpin() {
        onSetPinnedSlot?(item, nil)
    }
}

/// Docked or popover "Changed Lately" feed view hosted inside `ProjectHubView`.
@MainActor
internal final class ProjectHubActivityRailView: NSView, GotooThemeable {
    var onSelectActivityItem: ((ProjectHubActivityItem) -> Void)?

    private var items: [ProjectHubActivityItem] = []
    private var hasLocalFolders = false
    private var typographyTier: TypographyTier = .standard

    private let headerIcon = GotooCenteredSymbolView(symbol: "clock.arrow.circlepath", pointSize: 12, weight: .semibold)
    private let headerTitle = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hub.activity.title", defaultValue: "Changed Lately"),
        font: DesignTokens.fontSection(12)
    )
    private let headerDivider = HairlineView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private var rowViews: [ProjectHubActivityRowView] = []
    private let emptyLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5), alignment: .center)

    internal var rowViewsForTesting: [ProjectHubActivityRowView] { rowViews }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        addSubview(headerIcon)
        addSubview(headerTitle)
        addSubview(headerDivider)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        addSubview(emptyLabel)

        applyTheme()
    }

    func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        for row in rowViews {
            row.setTypographyTier(tier)
        }
        needsLayout = true
    }

    func update(items: [ProjectHubActivityItem], hasLocalFolders: Bool) {
        self.items = items
        self.hasLocalFolders = hasLocalFolders
        reloadRows()
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        headerIcon.tintColor = theme.accent
        headerTitle.textColor = theme.inkPrimary
        emptyLabel.textColor = theme.inkSecondary
        for row in rowViews {
            row.applyTheme()
        }
    }

    private func reloadRows() {
        for row in rowViews {
            row.removeFromSuperview()
        }
        rowViews.removeAll()

        let isEmpty = items.isEmpty
        scrollView.isHidden = isEmpty
        emptyLabel.isHidden = !isEmpty
        if isEmpty {
            emptyLabel.stringValue =
                hasLocalFolders
                ? GotooL10n.text("hub.activity.empty", defaultValue: "No recently modified files found.")
                : GotooL10n.text("hub.activity.noLocalFolders", defaultValue: "Pin a local folder to track recent changes.")
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        let now = Date()

        for item in items {
            let relative = formatter.localizedString(for: item.modifiedAt, relativeTo: now)
            let row = ProjectHubActivityRowView(
                item: item,
                relativeTimeText: relative,
                typographyTier: typographyTier
            )
            row.onSelect = { [weak self] selected in
                self?.onSelectActivityItem?(selected)
            }
            documentView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let headerH: CGFloat = 34
        headerIcon.frame = NSRect(x: pad, y: 0, width: 15, height: headerH)
        headerTitle.frame = NSRect(x: headerIcon.frame.maxX + 6, y: 0, width: max(0, bounds.width - headerIcon.frame.maxX - 6 - pad), height: headerH)
        headerDivider.frame = NSRect(x: 0, y: headerH, width: bounds.width, height: 1)

        let bodyY = headerH + 1
        let bodyRect = NSRect(x: 0, y: bodyY, width: bounds.width, height: max(0, bounds.height - bodyY))
        scrollView.frame = bodyRect
        emptyLabel.frame = NSRect(
            x: pad,
            y: bodyY + max(20, floor(bodyRect.height * 0.35)),
            width: max(0, bounds.width - pad * 2),
            height: 44
        )
        layoutRows()
    }

    private func layoutRows() {
        let pad: CGFloat = 8
        let gap: CGFloat = 4
        let rowH = DesignTokens.scaledDimension(44)
        let rowW = max(0, scrollView.bounds.width - pad * 2)
        for (idx, row) in rowViews.enumerated() {
            let y = pad + CGFloat(idx) * (rowH + gap)
            row.frame = NSRect(x: pad, y: y, width: rowW, height: rowH)
            row.needsLayout = true
        }
        let totalH = max(scrollView.bounds.height, pad * 2 + CGFloat(rowViews.count) * rowH + CGFloat(max(0, rowViews.count - 1)) * gap)
        documentView.frame = NSRect(x: 0, y: 0, width: scrollView.bounds.width, height: totalH)
    }
}

/// Single clickable row inside `ProjectHubActivityRailView`.
@MainActor
internal final class ProjectHubActivityRowView: GotooFocusableView, GotooThemeable {
    let item: ProjectHubActivityItem
    var onSelect: ((ProjectHubActivityItem) -> Void)?

    private let symbolView = GotooCenteredSymbolView(symbol: "doc.text", pointSize: 13, weight: .medium)
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12))
    private let metaLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMicro(10.5))

    internal var symbolViewForTesting: GotooCenteredSymbolView { symbolView }
    internal var nameLabelForTesting: NSTextField { nameLabel }
    internal var metaLabelForTesting: NSTextField { metaLabel }

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    init(item: ProjectHubActivityItem, relativeTimeText: String, typographyTier: TypographyTier = .standard) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusControl

        nameLabel.stringValue = item.fileName
        metaLabel.stringValue = "\(item.sourceFolderName) · \(relativeTimeText)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.fileName), \(metaLabel.stringValue)")
        toolTip = "\(item.fileURL.path)\n\(metaLabel.stringValue)"

        addSubview(symbolView)
        addSubview(nameLabel)
        addSubview(metaLabel)
        setTypographyTier(typographyTier)
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTypographyTier(_ tier: TypographyTier) {
        let scale = DesignTokens.typography(for: tier)
        nameLabel.font = scale.controlFont
        metaLabel.font = scale.microFont
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.surfaceBackground.cgColor
        layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor
        symbolView.tintColor = theme.inkSecondary
        nameLabel.textColor = theme.inkPrimary
        metaLabel.textColor = theme.inkSecondary
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(item)
        return true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 8
        let iconW: CGFloat = 18
        symbolView.frame = NSRect(x: pad, y: 0, width: iconW, height: bounds.height)
        let textX = symbolView.frame.maxX + 6
        let textW = max(0, bounds.width - textX - pad)
        let nameH = floor(bounds.height * 0.52)
        let metaH = max(0, bounds.height - nameH - 4)
        nameLabel.frame = NSRect(x: textX, y: 2, width: textW, height: nameH)
        metaLabel.frame = NSRect(x: textX, y: nameLabel.frame.maxY, width: textW, height: metaH)
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onSelect?(item)
    }
}

/// Individual card view for a pinned item inside `ProjectHubView`.
@MainActor
internal final class ProjectHubItemCardView: GotooFocusableView, GotooThemeable {
    struct CardMetrics {
        let cardHeight: CGFloat
        let titleHeight: CGFloat
        let subtitleHeight: CGFloat
        let badgeHeight: CGFloat
        let verticalPadding: CGFloat
        let labelGap: CGFloat
    }

    static func cardMetrics(for tier: TypographyTier) -> CardMetrics {
        let scale = DesignTokens.typography(for: tier)
        let titleFont = scale.bodyFont
        let subtitleFont = scale.metaFont
        let badgeFont = scale.microFont

        let baseTitleH: CGFloat
        let baseSubtitleH: CGFloat
        let baseCardH: CGFloat
        switch tier {
        case .standard:
            baseTitleH = 20
            baseSubtitleH = 18
            baseCardH = 76
        case .compact:
            baseTitleH = 19
            baseSubtitleH = 17
            baseCardH = 72
        case .tight:
            baseTitleH = 18
            baseSubtitleH = 16
            baseCardH = 68
        }

        let titleLineH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading) + 4
        let subtitleLineH = ceil(subtitleFont.ascender - subtitleFont.descender + subtitleFont.leading) + 4
        let badgeLineH = ceil(badgeFont.ascender - badgeFont.descender + badgeFont.leading) + 4

        let titleHeight = max(DesignTokens.scaledDimension(baseTitleH), titleLineH)
        let subtitleHeight = max(DesignTokens.scaledDimension(baseSubtitleH), subtitleLineH)
        let badgeHeight = max(DesignTokens.scaledDimension(18), badgeLineH)
        let verticalPadding = DesignTokens.scaledDimension(12)
        let labelGap = DesignTokens.scaledDimension(4)
        let contentHeight = verticalPadding * 2 + titleHeight + labelGap + max(subtitleHeight, badgeHeight)
        let cardHeight = max(DesignTokens.scaledDimension(baseCardH), contentHeight)

        return CardMetrics(
            cardHeight: cardHeight,
            titleHeight: titleHeight,
            subtitleHeight: subtitleHeight,
            badgeHeight: badgeHeight,
            verticalPadding: verticalPadding,
            labelGap: labelGap
        )
    }

    let item: ProjectHubItem
    private(set) var availability: ProjectHubItemAvailability
    private(set) var typographyTier: TypographyTier
    var isSelected: Bool {
        didSet {
            if isSelected != oldValue {
                applyTheme()
            }
        }
    }
    var onSelect: ((ProjectHubItem) -> Void)?
    var onOpen: ((ProjectHubItem) -> Void)?
    var onToggleStar: ((ProjectHubItem) -> Void)?
    var onRemove: ((ProjectHubItem) -> Void)?
    var onLocate: ((ProjectHubItem) -> Void)?
    var onTogglePin: ((ProjectHubItem) -> Void)?
    var onSetPinnedSlot: ((ProjectHubItem, Int?) -> Void)?

    private let iconBox = BackgroundView(frame: .zero)
    private let symbolView: GotooCenteredSymbolView
    private let thumbnailView = NSImageView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(13))
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11))
    private let offlineBadgeBg = BackgroundView(frame: .zero)
    private let offlineBadgeLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )
    private let locateBtn = GotooPillButton(
        title: GotooL10n.text("hub.action.locate", defaultValue: "Locate…"),
        symbol: nil,
        style: .neutral,
        tooltip: GotooL10n.text("hub.action.locate.tooltip", defaultValue: "Locate moved or renamed file on disk")
    )
    private let pinBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let starBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let removeBtn = GotooHoverButton(title: "", target: nil, action: nil)

    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var offlineBadgeLabelForTesting: NSTextField { offlineBadgeLabel }
    internal var locateButtonForTesting: GotooPillButton { locateBtn }
    internal var pinButtonForTesting: GotooHoverButton { pinBtn }
    internal var starButtonForTesting: GotooHoverButton { starBtn }
    internal var removeButtonForTesting: GotooHoverButton { removeBtn }
    internal var availabilityForTesting: ProjectHubItemAvailability { availability }

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusCard }

    init(
        item: ProjectHubItem,
        availability: ProjectHubItemAvailability? = nil,
        isSelected: Bool,
        typographyTier: TypographyTier = .standard
    ) {
        self.item = item
        self.availability = availability ?? item.resolveAvailability()
        self.isSelected = isSelected
        self.typographyTier = typographyTier
        self.symbolView = GotooCenteredSymbolView(symbol: item.symbolName, pointSize: 16, weight: .medium)
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateAvailability(_ newAvailability: ProjectHubItemAvailability) {
        guard availability != newAvailability else { return }
        availability = newAvailability
        applyAvailabilityState()
        applyTheme()
        needsLayout = true
    }

    func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        applyTypography()
        needsLayout = true
    }

    private func applyTypography() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.bodyFont
        subtitleLabel.font = scale.metaFont
        offlineBadgeLabel.font = scale.microFont
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusCard

        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel(item.displayTitle)
        setAccessibilityHelp(item.displaySubtitle)
        toolTip = "\(item.displayTitle)\n\(item.displaySubtitle)"

        iconBox.cornerRadius = DesignTokens.radiusControl
        addSubview(iconBox)
        iconBox.addSubview(symbolView)

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = DesignTokens.radiusControl
        thumbnailView.layer?.masksToBounds = true
        if let previewPath = item.linkMetadata?.previewImagePath,
            FileManager.default.fileExists(atPath: previewPath),
            let img = NSImage(contentsOfFile: previewPath)
        {
            thumbnailView.image = img
            thumbnailView.isHidden = false
            symbolView.isHidden = true
        } else {
            thumbnailView.isHidden = true
            symbolView.isHidden = false
        }
        iconBox.addSubview(thumbnailView)

        titleLabel.stringValue = item.displayTitle
        subtitleLabel.stringValue = item.displaySubtitle
        addSubview(titleLabel)
        addSubview(subtitleLabel)

        offlineBadgeBg.cornerRadius = DesignTokens.radiusPill
        offlineBadgeBg.addSubview(offlineBadgeLabel)
        addSubview(offlineBadgeBg)

        locateBtn.cornerRadius = DesignTokens.radiusPill
        locateBtn.horizontalPadding = 8
        locateBtn.verticalPadding = 2
        locateBtn.target = self
        locateBtn.action = #selector(handleLocateClicked)
        locateBtn.setAccessibilityLabel("\(GotooL10n.text("hub.action.locate", defaultValue: "Locate…")): \(item.displayTitle)")
        addSubview(locateBtn)

        let pinLabel: String
        if let slot = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) {
            pinLabel = String(
                format: GotooL10n.text("hub.item.pinnedSlot.tooltipFormat", defaultValue: "Pinned to slot %d (⌃⌥%d) — Click to unpin"),
                slot,
                slot
            )
        } else {
            pinLabel = GotooL10n.text("hub.item.pin.tooltip", defaultValue: "Pin to top bar (⌃⌥1–⌃⌥6)")
        }
        pinBtn.isBordered = false
        pinBtn.target = self
        pinBtn.action = #selector(handlePinClicked)
        pinBtn.toolTip = pinLabel
        pinBtn.setAccessibilityLabel("\(pinLabel): \(item.displayTitle)")
        addSubview(pinBtn)

        let starLabel = GotooL10n.text("hub.item.star.tooltip", defaultValue: "Toggle favorite")
        starBtn.isBordered = false
        starBtn.target = self
        starBtn.action = #selector(handleStarClicked)
        starBtn.toolTip = starLabel
        starBtn.setAccessibilityLabel("\(starLabel): \(item.displayTitle)")
        addSubview(starBtn)

        let removeLabel = GotooL10n.text("hub.item.remove.tooltip", defaultValue: "Remove from hub")
        removeBtn.isBordered = false
        removeBtn.target = self
        removeBtn.action = #selector(handleRemoveClicked)
        removeBtn.toolTip = removeLabel
        removeBtn.setAccessibilityLabel("\(removeLabel): \(item.displayTitle)")
        addSubview(removeBtn)

        applyAvailabilityState()
        applyTypography()
        applyTheme()
    }

    private func applyAvailabilityState() {
        switch availability {
        case .available:
            offlineBadgeBg.isHidden = true
            locateBtn.isHidden = true
        case .driveDisconnected(let volumeName):
            offlineBadgeLabel.stringValue = String(
                format: GotooL10n.text("hub.badge.driveDisconnectedFormat", defaultValue: "%@ isn't connected"),
                volumeName
            )
            offlineBadgeBg.isHidden = false
            locateBtn.isHidden = true
        case .missingMoved:
            offlineBadgeLabel.stringValue = GotooL10n.text("hub.badge.missingMoved", defaultValue: "Can't find it")
            offlineBadgeBg.isHidden = false
            locateBtn.isHidden = false
        }
    }

    func applyTheme() {
        applyTypography()
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = (isSelected ? theme.accentSoft : theme.surfaceBackground).cgColor
        if isSelected {
            layer?.borderWidth = 1.5
            layer?.borderColor = theme.accent.cgColor
        } else {
            layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor
        }

        let isAvailable = (availability == .available)
        iconBox.backgroundColor = theme.controlBg
        symbolView.tintColor = isAvailable ? theme.accent : theme.inkTertiary
        titleLabel.textColor = isAvailable ? theme.inkPrimary : theme.inkSecondary
        subtitleLabel.textColor = theme.inkSecondary

        switch availability {
        case .available:
            offlineBadgeBg.backgroundColor = .clear
            offlineBadgeLabel.textColor = theme.inkSecondary
        case .driveDisconnected:
            offlineBadgeBg.backgroundColor = theme.warning.withAlphaComponent(0.16)
            offlineBadgeLabel.textColor = theme.warning
        case .missingMoved:
            offlineBadgeBg.backgroundColor = theme.danger.withAlphaComponent(0.14)
            offlineBadgeLabel.textColor = theme.danger
        }

        let isPinned = (ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) != nil)
        let pinSymbol = isPinned ? "pin.fill" : "pin"
        if let pinImg = GotooSymbolMetrics.configuredImage(pinSymbol, pointSize: 10.5, weight: .medium) {
            pinImg.isTemplate = true
            pinBtn.image = pinImg
        }
        pinBtn.contentTintColor = isPinned ? theme.accent : theme.inkTertiary

        let starSymbol = item.isStarred ? "star.fill" : "star"
        if let starImg = GotooSymbolMetrics.configuredImage(starSymbol, pointSize: 11.5, weight: .medium) {
            starImg.isTemplate = true
            starBtn.image = starImg
        }
        starBtn.contentTintColor = item.isStarred ? theme.warning : theme.inkTertiary

        if let rmImg = GotooSymbolMetrics.configuredImage("xmark", pointSize: 10.5, weight: .medium) {
            rmImg.isTemplate = true
            removeBtn.image = rmImg
        }
        removeBtn.contentTintColor = theme.inkTertiary
        needsDisplay = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(item)
        onOpen?(item)
        return true
    }

    override func layout() {
        super.layout()
        let metrics = Self.cardMetrics(for: typographyTier)
        let pad: CGFloat = 10
        let iconSide: CGFloat = 44
        iconBox.frame = NSRect(x: pad, y: floor((bounds.height - iconSide) / 2), width: iconSide, height: iconSide)
        symbolView.frame = iconBox.bounds
        thumbnailView.frame = iconBox.bounds

        let btnSide: CGFloat = 22
        removeBtn.frame = NSRect(x: bounds.width - pad - btnSide, y: pad - 2, width: btnSide, height: btnSide)
        starBtn.frame = NSRect(x: removeBtn.frame.minX - btnSide - 2, y: pad - 2, width: btnSide, height: btnSide)
        pinBtn.frame = NSRect(x: starBtn.frame.minX - btnSide - 2, y: pad - 2, width: btnSide, height: btnSide)

        let textX = iconBox.frame.maxX + 10
        let textBlockH = metrics.titleHeight + metrics.labelGap + max(metrics.subtitleHeight, metrics.badgeHeight)
        let textTopY = max(metrics.verticalPadding, floor((bounds.height - textBlockH) / 2))
        let titleW = max(0, pinBtn.frame.minX - textX - 6)
        titleLabel.frame = NSRect(x: textX, y: textTopY, width: titleW, height: metrics.titleHeight)

        let subtitleY = titleLabel.frame.maxY + metrics.labelGap
        var trailingX = bounds.width - pad
        let badgeH = metrics.badgeHeight
        let badgeY = subtitleY + floor((metrics.subtitleHeight - badgeH) / 2)

        if !locateBtn.isHidden {
            let locateFont = DesignTokens.typography(for: typographyTier).microFont
            let measuredLocateW = ceil((locateBtn.title as NSString).size(withAttributes: [.font: locateFont]).width) + 16
            let maxLocateW = max(0, trailingX - textX)
            let locateW = min(max(DesignTokens.scaledDimension(56), measuredLocateW), maxLocateW)
            locateBtn.frame = NSRect(x: trailingX - locateW, y: badgeY, width: locateW, height: badgeH)
            trailingX = locateBtn.frame.minX - 6
        }

        if !offlineBadgeBg.isHidden {
            let badgeFont = offlineBadgeLabel.font ?? DesignTokens.typography(for: typographyTier).microFont
            let measuredBadgeW = ceil((offlineBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 12
            let desiredBadgeW = max(DesignTokens.scaledDimension(48), measuredBadgeW)
            let maxBadgeW = max(0, trailingX - textX - 40)
            let badgeW = min(desiredBadgeW, maxBadgeW)
            offlineBadgeBg.frame = NSRect(x: trailingX - badgeW, y: badgeY, width: badgeW, height: badgeH)
            offlineBadgeLabel.frame = offlineBadgeBg.bounds
            trailingX = offlineBadgeBg.frame.minX - 6
        }

        subtitleLabel.frame = NSRect(
            x: textX,
            y: subtitleY,
            width: max(0, trailingX - textX),
            height: metrics.subtitleHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onSelect?(item)
        if event.clickCount >= 2 {
            onOpen?(item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if availability == .missingMoved {
            let locateItem = NSMenuItem(
                title: GotooL10n.text("hub.action.locate", defaultValue: "Locate…"),
                action: #selector(handleLocateClicked),
                keyEquivalent: ""
            )
            locateItem.target = self
            menu.addItem(locateItem)
            menu.addItem(.separator())
        }

        let pinSubmenu = NSMenu()
        let slotFormat = GotooL10n.text("hub.pinned.slotFormat", defaultValue: "Slot %d (⌃⌥%d)")
        let currentSlot = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot)
        for slot in 1...ProjectHubItem.maxPinnedSlots {
            let slotItem = NSMenuItem(
                title: String(format: slotFormat, slot, slot),
                action: #selector(handleMenuSetPinnedSlot(_:)),
                keyEquivalent: ""
            )
            slotItem.target = self
            slotItem.tag = slot
            slotItem.state = (currentSlot == slot) ? .on : .off
            pinSubmenu.addItem(slotItem)
        }
        if currentSlot != nil {
            pinSubmenu.addItem(.separator())
            let unpinItem = NSMenuItem(
                title: GotooL10n.text("hub.pinned.unpin", defaultValue: "Unpin from Top Bar"),
                action: #selector(handleMenuUnpin),
                keyEquivalent: ""
            )
            unpinItem.target = self
            pinSubmenu.addItem(unpinItem)
        }
        let pinParent = NSMenuItem(
            title: GotooL10n.text("hub.pinned.pinToSlot", defaultValue: "Pin to Top Bar"),
            action: nil,
            keyEquivalent: ""
        )
        pinParent.submenu = pinSubmenu
        menu.addItem(pinParent)

        menu.addItem(.separator())

        let starItem = NSMenuItem(
            title: GotooL10n.text("hub.item.star.tooltip", defaultValue: "Toggle favorite"),
            action: #selector(handleStarClicked),
            keyEquivalent: ""
        )
        starItem.target = self
        menu.addItem(starItem)

        let removeItem = NSMenuItem(
            title: GotooL10n.text("hub.item.remove.tooltip", defaultValue: "Remove from hub"),
            action: #selector(handleRemoveClicked),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)
        return menu
    }

    @objc private func handleLocateClicked() {
        onLocate?(item)
    }

    @objc private func handlePinClicked() {
        onTogglePin?(item)
    }

    @objc private func handleMenuSetPinnedSlot(_ sender: NSMenuItem) {
        onSetPinnedSlot?(item, sender.tag)
    }

    @objc private func handleMenuUnpin() {
        onSetPinnedSlot?(item, nil)
    }

    @objc private func handleStarClicked() {
        onToggleStar?(item)
    }

    @objc private func handleRemoveClicked() {
        onRemove?(item)
    }
}
