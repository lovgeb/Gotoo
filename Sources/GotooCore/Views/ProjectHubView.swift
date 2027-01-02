import AppKit
import Foundation
import os

/// Explicit state model for the "Changed Lately" activity rail in `ProjectHubView`.
public enum ProjectHubActivityRailState: Equatable, Hashable, Sendable {
    case loading
    case loaded([ProjectHubActivityItem])
    case noRecentChanges
    case offlineVolumes([String])
    case missingLocalFolders
    case nonFolderItemsOnly
    case noLocalFolders
}

/// Standard file/folder actions available from a `ProjectHubItemCardView` context menu.
public enum ProjectHubItemAction: Equatable, Hashable, Sendable {
    case openInOtherPane
    case openInTerminal
    case openInEditor
    case quickLook
    case showInFolder
    case showInFinder
    case copy
}

/// Native AppKit virtual project hub view hosted inside `FileBrowserView` for `gotoo-hub://<uuid>` locations.
@MainActor
public final class ProjectHubView: NSView, NSTextFieldDelegate, NSPopoverDelegate, GotooThemeable, TextScaleResponsive {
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
    public var onAddItemsRequested: ((UUID) -> Void)?
    public var onPasteLinkRequested: ((UUID) -> Void)?
    public var onPerformItemAction: ((ProjectHubItem, ProjectHubItemAction) -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var currentHub: ProjectHub?
    public private(set) var activeCategory: ProjectHubCategoryFilter = .all
    public private(set) var inlineFilterQuery: String = ""
    public private(set) var selectedItemID: UUID?
    public private(set) var typographyTier: TypographyTier = .standard
    public private(set) var activityItems: [ProjectHubActivityItem] = []
    public private(set) var activityRailState: ProjectHubActivityRailState = .noLocalFolders

    public var announcementService: AccessibilityAnnouncementService = .shared
    public var mountedVolumeSnapshotsOverrideForTesting: [ProjectHubMountedVolumeSnapshot]?
    public var displayedItemsForTesting: [ProjectHubItem] { displayedItems }
    public var isActivityRailDockedForTesting: Bool { isActivityRailDocked }
    public var isActivityToggleButtonVisibleForTesting: Bool { !activityToggleBtn.isHidden }
    public var activeFolderWatcherCountForTesting: Int { folderWatchers.count }
    public var cardBorderWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }
    internal var headerContainerForTesting: NSView { headerContainer }
    internal var filterContainerForTesting: NSView { filterContainer }
    internal var filterFieldForTesting: NSTextField { filterField }
    internal var addItemsButtonForTesting: GotooPillButton { addItemsBtn }
    internal var pasteLinkButtonForTesting: GotooPillButton { pasteLinkBtn }
    internal var categoryBarForTesting: NSView { categoryBar }
    internal var activityToggleButtonForTesting: GotooPillButton { activityToggleBtn }
    internal var pinnedStripContainerForTesting: NSView { pinnedStripContainer }
    internal var emptyTitleLabelForTesting: NSTextField { emptyTitleLabel }
    internal var emptyHintLabelForTesting: NSTextField { emptyHintLabel }
    internal var activityRailViewForTesting: ProjectHubActivityRailView { activityRailView }
    internal var activityPopoverForTesting: NSPopover? { activityPopover }
    internal var popoverRailViewForTesting: ProjectHubActivityRailView? { popoverRailView }
    internal var categoryButtonsForTesting: [GotooPillButton] {
        categoryButtons.map(\.button)
    }
    internal var itemCardViewsForTesting: [ProjectHubItemCardView] {
        itemCardViews
    }
    internal var pinnedChipViewsForTesting: [ProjectHubPinnedChipView] {
        pinnedChipViews
    }

    internal var onAvailabilityEvaluatedForTesting: (@Sendable (Bool) -> Void)?
    internal var onActivityFolderScannedForTesting: (@Sendable (URL) -> Void)?
    internal var isAvailabilityRefreshInFlightForTesting: Bool { availabilityTask != nil }
    internal var isActivityScanInFlightForTesting: Bool { activityScanTask != nil }

    internal func triggerToggleActivityPopoverForTesting() {
        handleToggleActivityPopover()
    }

    internal func simulateFolderChangeForTesting(at folderURL: URL) {
        enqueueDirtyActivityFolder(folderURL)
    }

    private var displayedItems: [ProjectHubItem] = []
    private var isFilterFocused = false
    private var isDropTargeted = false
    private var shouldRestoreFocusToActivityToggleOnPopoverClose = true
    private var wasFilterReflowedToSecondRow = false
    private var isActivityRailDocked: Bool {
        bounds.width >= Self.activityRailWidthThreshold
    }

    private let activityScanner = ProjectHubActivityScanner()
    private var folderWatchers: [String: DirectoryWatcher] = [:]
    private var itemAvailabilityByID: [UUID: ProjectHubItemAvailability] = [:]
    private var availabilityGeneration: UInt64 = 0
    private var activityScanGeneration: UInt64 = 0
    private var activityItemsByFolderPath: [String: [ProjectHubActivityItem]] = [:]
    private var pendingDirtyFolderURLs: [String: URL] = [:]
    private var trackedActivityFolderPaths: Set<String> = []
    nonisolated(unsafe) private var availabilityTask: Task<Void, Never>?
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
    private let addItemsBtn = GotooPillButton(
        title: GotooL10n.text("hub.action.add", defaultValue: "Add"),
        symbol: "plus",
        style: .neutral,
        tooltip: GotooL10n.text("hub.action.add.tooltip", defaultValue: "Add local files or folders to this hub")
    )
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
        availabilityTask?.cancel()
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

        addItemsBtn.target = self
        addItemsBtn.action = #selector(handleAddItemsClicked)
        addItemsBtn.setAccessibilityLabel(GotooL10n.text("hub.action.add", defaultValue: "Add"))
        headerContainer.addSubview(addItemsBtn)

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

        emptyTitleLabel.maximumNumberOfLines = 0
        emptyTitleLabel.lineBreakMode = .byWordWrapping
        emptyHintLabel.maximumNumberOfLines = 0
        emptyHintLabel.lineBreakMode = .byWordWrapping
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
            scheduleAvailabilityRefresh(syncActivity: true)
        }
    }

    public func stopActivityMonitoring() {
        announcementService.cancelPending(for: .projectHub)
        availabilityGeneration &+= 1
        availabilityTask?.cancel()
        availabilityTask = nil
        activityScanGeneration &+= 1
        activityScanTask?.cancel()
        activityScanTask = nil
        pendingDirtyFolderURLs.removeAll()
        trackedActivityFolderPaths.removeAll()
        for watcher in folderWatchers.values {
            watcher.stop()
        }
        folderWatchers.removeAll()
        shouldRestoreFocusToActivityToggleOnPopoverClose = false
        activityPopover?.performClose(nil)
        activityToggleBtn.isToggledOn = false
    }

    public func refreshAvailability() {
        guard currentHub != nil else { return }
        scheduleAvailabilityRefresh(syncActivity: !isHidden)
        needsLayout = true
    }

    public func update(hub: ProjectHub?) {
        let hubChanged = currentHub?.id != hub?.id
        currentHub = hub
        if hubChanged {
            announcementService.cancelPending(for: .projectHub)
            activeCategory = .all
            inlineFilterQuery = ""
            filterField.stringValue = ""
            selectedItemID = nil
            itemAvailabilityByID.removeAll()
            activityItems = []
            activityItemsByFolderPath.removeAll()
            pendingDirtyFolderURLs.removeAll()
            trackedActivityFolderPaths.removeAll()
            updateCategoryButtonStyles()
        } else if let hub {
            let validIDs = Set(hub.items.map(\.id))
            itemAvailabilityByID = itemAvailabilityByID.filter { validIDs.contains($0.key) }
        }
        hubIconView.symbolName = hub?.iconName ?? ProjectHub.defaultIconName
        titleLabel.stringValue = hub?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        reloadPinnedStrip()
        reloadItems()
        if hub == nil {
            stopActivityMonitoring()
            activityItems = []
            activityItemsByFolderPath.removeAll()
            applyActivityRailState(.noLocalFolders)
        } else if isHidden {
            stopActivityMonitoring()
            if hubChanged {
                activityItems = []
                activityItemsByFolderPath.removeAll()
                applyActivityRailState(.noLocalFolders)
            }
            scheduleAvailabilityRefresh(syncActivity: false)
        } else {
            scheduleAvailabilityRefresh(syncActivity: true)
        }
        applyTheme()
        needsLayout = true
    }

    public func setCategoryFilter(_ category: ProjectHubCategoryFilter) {
        guard activeCategory != category else { return }
        activeCategory = category
        updateCategoryButtonStyles()
        reloadItems()
        announceFilterResults()
        needsLayout = true
    }

    public func setInlineFilter(_ query: String) {
        let changed = (inlineFilterQuery != query)
        inlineFilterQuery = query
        if filterField.stringValue != query {
            filterField.stringValue = query
        }
        reloadItems()
        if changed {
            announceFilterResults()
        }
        needsLayout = true
    }

    public func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = DesignTokens.fontTitle(15)
        countBadgeLabel.font = DesignTokens.fontMonoDigits(11)
        filterField.font = scale.controlFont
        pinnedStripLabel.font = DesignTokens.fontSmall(11)
        emptyTitleLabel.font = DesignTokens.fontTitle(14)
        emptyHintLabel.font = scale.listMetaFont
        let pillFont = DesignTokens.fontSmall(11.5)
        addItemsBtn.font = pillFont
        pasteLinkBtn.font = pillFont
        activityToggleBtn.font = pillFont
        for pair in categoryButtons {
            pair.button.font = pillFont
        }
        if let popoverRail = popoverRailView {
            DesignTokens.refreshFonts(in: popoverRail)
            activityPopover?.contentSize = scaledActivityPopoverSize()
        }
        needsLayout = true
        needsDisplay = true
    }

    private func announceFilterResults() {
        guard currentHub != nil else { return }
        let message: String
        if displayedItems.isEmpty {
            message = GotooL10n.text("hub.empty.filtered.title", defaultValue: "No matching items")
        } else if displayedItems.count == 1 {
            message = GotooL10n.text("hub.filter.announce.singleResult", defaultValue: "1 matching item")
        } else {
            let format = GotooL10n.text(
                "hub.filter.announce.resultsCountFormat",
                defaultValue: "%d matching items"
            )
            message = String(format: format, displayedItems.count)
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .projectHub,
            element: window ?? self
        )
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

    internal enum ActivityFolderResolution: Equatable {
        case scanFolders([URL])
        case nonScanning(ProjectHubActivityRailState)
    }

    private static func hasLocalFolderCandidates(in hub: ProjectHub) -> Bool {
        hub.items.contains { $0.isLocalDiskReference && ($0.kind == .folder || $0.isDirectory) }
    }

    internal static func resolveActivityFolders(
        in hub: ProjectHub,
        mountedVolumes: [ProjectHubMountedVolumeSnapshot]
    ) -> ActivityFolderResolution {
        var availabilityByItemID: [UUID: ProjectHubItemAvailability] = [:]
        availabilityByItemID.reserveCapacity(hub.items.count)
        for item in hub.items where item.isLocalDiskReference && (item.kind == .folder || item.isDirectory) {
            availabilityByItemID[item.id] = item.resolveAvailability(mountedVolumes: mountedVolumes)
        }
        return resolveActivityFolders(in: hub, availabilityByItemID: availabilityByItemID)
    }

    internal static func resolveActivityFolders(
        in hub: ProjectHub,
        availabilityByItemID: [UUID: ProjectHubItemAvailability]
    ) -> ActivityFolderResolution {
        guard !hub.items.isEmpty else {
            return .nonScanning(.noLocalFolders)
        }

        var availableFolderURLs: [URL] = []
        var offlineVolumeNames: [String] = []
        var seenOfflineVolumeKeys = Set<String>()
        var hasMissingLocalFolders = false

        for item in hub.items {
            guard item.isLocalDiskReference, item.kind == .folder || item.isDirectory else {
                continue
            }
            let availability = availabilityByItemID[item.id] ?? .missingMoved
            switch availability {
            case .available:
                if let url = item.resolvedURL, url.isFileURL {
                    availableFolderURLs.append(url)
                } else {
                    hasMissingLocalFolders = true
                }
            case .driveDisconnected(let volumeName):
                let trimmed = volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName =
                    trimmed.isEmpty
                    ? GotooL10n.text("hub.volume.externalFallback", defaultValue: "External Drive")
                    : trimmed
                let key = displayName.lowercased()
                if seenOfflineVolumeKeys.insert(key).inserted {
                    offlineVolumeNames.append(displayName)
                }
            case .missingMoved:
                hasMissingLocalFolders = true
            }
        }

        if !availableFolderURLs.isEmpty {
            return .scanFolders(availableFolderURLs)
        }
        if !offlineVolumeNames.isEmpty {
            return .nonScanning(.offlineVolumes(offlineVolumeNames))
        }
        if hasMissingLocalFolders {
            return .nonScanning(.missingLocalFolders)
        }
        return .nonScanning(.nonFolderItemsOnly)
    }

    private func applyActivityRailState(_ state: ProjectHubActivityRailState) {
        activityRailState = state
        activityRailView.update(state: state)
        popoverRailView?.update(state: state)
    }

    private func stopFolderWatchersAndClearCache() {
        for watcher in folderWatchers.values {
            watcher.stop()
        }
        folderWatchers.removeAll()
        trackedActivityFolderPaths.removeAll()
        activityItemsByFolderPath.removeAll()
        pendingDirtyFolderURLs.removeAll()
    }

    private func scheduleAvailabilityRefresh(syncActivity: Bool) {
        availabilityGeneration &+= 1
        let generation = availabilityGeneration
        availabilityTask?.cancel()
        availabilityTask = nil

        if syncActivity {
            activityScanGeneration &+= 1
            activityScanTask?.cancel()
            activityScanTask = nil
            pendingDirtyFolderURLs.removeAll()
        }

        guard let hub = currentHub else {
            if syncActivity {
                stopFolderWatchersAndClearCache()
                activityItems = []
                applyActivityRailState(.noLocalFolders)
            }
            return
        }

        let hubID = hub.id
        let items = hub.items

        if syncActivity {
            if items.isEmpty {
                stopFolderWatchersAndClearCache()
                activityItems = []
                applyActivityRailState(.noLocalFolders)
                return
            }
            if !Self.hasLocalFolderCandidates(in: hub) {
                stopFolderWatchersAndClearCache()
                activityItems = []
                applyActivityRailState(.nonFolderItemsOnly)
            } else {
                activityItems = []
                activityItemsByFolderPath.removeAll()
                applyActivityRailState(.loading)
            }
        } else if items.isEmpty {
            itemAvailabilityByID.removeAll()
            return
        }

        let overrideSnapshots = mountedVolumeSnapshotsOverrideForTesting
        let onAvailabilityEvaluated = onAvailabilityEvaluatedForTesting
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)

        availabilityTask = Task { [weak self] in
            let resolvedAvailability: [UUID: ProjectHubItemAvailability]? = await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    if cancelledFlag.withLock({ $0 }) {
                        return nil
                    }
                    onAvailabilityEvaluated?(BlockingIOExecutor.isRunningOnExecutorForTesting)
                    let snapshots = overrideSnapshots ?? ProjectHubItem.currentMountedVolumeSnapshots()
                    var result: [UUID: ProjectHubItemAvailability] = [:]
                    result.reserveCapacity(items.count)
                    for item in items {
                        if cancelledFlag.withLock({ $0 }) {
                            return nil
                        }
                        result[item.id] = item.resolveAvailability(mountedVolumes: snapshots)
                    }
                    return result
                }
            } onCancel: {
                cancelledFlag.withLock { $0 = true }
            }

            guard
                !Task.isCancelled,
                let resolvedAvailability,
                let self,
                self.availabilityGeneration == generation,
                let currentHub = self.currentHub,
                currentHub.id == hubID
            else {
                return
            }

            self.availabilityTask = nil
            self.itemAvailabilityByID = resolvedAvailability
            for card in self.itemCardViews {
                card.updateAvailability(resolvedAvailability[card.item.id] ?? .available)
            }

            guard syncActivity, !self.isHidden else { return }
            let resolution = Self.resolveActivityFolders(
                in: currentHub,
                availabilityByItemID: resolvedAvailability
            )
            switch resolution {
            case .nonScanning(let state):
                self.stopFolderWatchersAndClearCache()
                self.activityItems = []
                self.applyActivityRailState(state)
            case .scanFolders(let folders):
                self.syncFolderWatchers(availableFolders: folders)
                self.scheduleFullActivityScan(folderURLs: folders)
            }
        }
    }

    private func syncFolderWatchers(availableFolders: [URL]) {
        guard currentHub != nil, !isHidden else {
            stopFolderWatchersAndClearCache()
            return
        }

        var normalizedByPath: [String: URL] = [:]
        var normalizedFolders: [URL] = []
        for url in availableFolders where url.isFileURL {
            let stdURL = url.standardizedFileURL
            let stdPath = stdURL.path
            if normalizedByPath[stdPath] == nil {
                normalizedByPath[stdPath] = stdURL
                normalizedFolders.append(stdURL)
            }
        }
        let desiredPaths = Set(normalizedByPath.keys)
        trackedActivityFolderPaths = desiredPaths

        for (path, watcher) in folderWatchers where !desiredPaths.contains(path) {
            watcher.stop()
            folderWatchers.removeValue(forKey: path)
            activityItemsByFolderPath.removeValue(forKey: path)
            pendingDirtyFolderURLs.removeValue(forKey: path)
        }

        for stdURL in normalizedFolders {
            let stdPath = stdURL.path
            guard folderWatchers[stdPath] == nil else { continue }
            let watcher = DirectoryWatcher()
            let watchedURL = stdURL
            watcher.onChange = { [weak self] in
                self?.enqueueDirtyActivityFolder(watchedURL)
            }
            watcher.watch(url: stdURL)
            folderWatchers[stdPath] = watcher
        }
    }

    private func enqueueDirtyActivityFolder(_ folderURL: URL) {
        guard currentHub != nil, !isHidden else { return }
        let stdURL = folderURL.standardizedFileURL
        let stdPath = stdURL.path
        guard trackedActivityFolderPaths.contains(stdPath) else { return }
        pendingDirtyFolderURLs[stdPath] = stdURL
        guard activityScanTask == nil else { return }
        drainPendingDirtyFolders()
    }

    private func drainPendingDirtyFolders() {
        guard !pendingDirtyFolderURLs.isEmpty else { return }
        let dirtyFolders = Array(pendingDirtyFolderURLs.values)
        pendingDirtyFolderURLs.removeAll()
        startActivityScan(folderURLs: dirtyFolders, isIncremental: true)
    }

    private func scheduleFullActivityScan(folderURLs: [URL]) {
        activityScanGeneration &+= 1
        activityScanTask?.cancel()
        activityScanTask = nil
        pendingDirtyFolderURLs.removeAll()
        activityItemsByFolderPath.removeAll()
        activityItems = []
        applyActivityRailState(.loading)
        startActivityScan(folderURLs: folderURLs, isIncremental: false)
    }

    private func startActivityScan(folderURLs: [URL], isIncremental: Bool) {
        guard let hub = currentHub, !isHidden else {
            activityItems = []
            applyActivityRailState(.noLocalFolders)
            return
        }
        let hubID = hub.id
        let generation = activityScanGeneration
        let scanner = activityScanner
        let onFolderScan = onActivityFolderScannedForTesting
        let normalizedTargets = folderURLs.map(\.standardizedFileURL)

        activityScanTask = Task { [weak self] in
            let batch = await scanner.scanFoldersBatch(
                folderURLs: normalizedTargets,
                onFolderScanForTesting: onFolderScan
            )
            guard
                !Task.isCancelled,
                let self,
                self.activityScanGeneration == generation,
                self.currentHub?.id == hubID,
                !self.isHidden
            else {
                return
            }
            self.activityScanTask = nil

            for targetURL in normalizedTargets {
                let stdPath = targetURL.path
                if batch.missingFolderPaths.contains(stdPath) || !self.trackedActivityFolderPaths.contains(stdPath) {
                    self.activityItemsByFolderPath.removeValue(forKey: stdPath)
                } else if let items = batch.itemsByFolderPath[stdPath] {
                    self.activityItemsByFolderPath[stdPath] = items
                } else {
                    self.activityItemsByFolderPath[stdPath] = []
                }
            }

            let activeByFolder = self.activityItemsByFolderPath.filter {
                self.trackedActivityFolderPaths.contains($0.key)
            }
            self.activityItemsByFolderPath = activeByFolder

            let merged = ProjectHubActivityScanner.mergeAndSort(
                activeByFolder,
                maxResults: ProjectHubActivityScanner.defaultMaxResults
            )
            self.activityItems = merged
            let resolvedState: ProjectHubActivityRailState = merged.isEmpty ? .noRecentChanges : .loaded(merged)
            self.applyActivityRailState(resolvedState)

            if isIncremental, !batch.missingFolderPaths.isEmpty {
                self.pendingDirtyFolderURLs.removeAll()
                self.refreshAvailability()
                return
            }

            if !self.pendingDirtyFolderURLs.isEmpty {
                self.drainPendingDirtyFolders()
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

        displayedItems = hub.filteredItems(category: activeCategory, query: inlineFilterQuery)
        countBadgeLabel.stringValue = "\(displayedItems.count)"

        for item in displayedItems {
            let availability = itemAvailabilityByID[item.id] ?? .available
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
            card.onPerformAction = { [weak self] targetItem, action in
                self?.onFocused?()
                self?.onPerformItemAction?(targetItem, action)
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

    private static func measuredLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 4
    }

    private static func measuredWrappedHeight(for text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let safeWidth = max(40, width)
        let lineH = measuredLineHeight(for: font)
        guard !text.isEmpty else { return lineH }
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: safeWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(lineH, ceil(rect.height) + 6)
    }

    private func scaledActivityPopoverSize() -> NSSize {
        let desiredW = DesignTokens.scaledDimension(280)
        let desiredH = DesignTokens.scaledDimension(340)
        let maxW: CGFloat
        let maxH: CGFloat
        if let contentSize = window?.contentView?.bounds.size, contentSize.width > 0, contentSize.height > 0 {
            maxW = max(220, contentSize.width - 24)
            maxH = max(220, contentSize.height - 24)
        } else if bounds.width > 0, bounds.height > 0 {
            maxW = max(220, bounds.width - 24)
            maxH = max(220, bounds.height - 24)
        } else {
            maxW = desiredW
            maxH = desiredH
        }
        return NSSize(
            width: min(desiredW, maxW),
            height: min(desiredH, maxH)
        )
    }

    public override func layout() {
        super.layout()
        var keyViewOrderOrVisibilityChanged = false

        let pad: CGFloat = 16
        let titleFont = titleLabel.font ?? DesignTokens.fontTitle(15)
        let countFont = countBadgeLabel.font ?? DesignTokens.fontMonoDigits(11)
        let filterFont = filterField.font ?? DesignTokens.typography(for: typographyTier).controlFont
        let pillFont = pasteLinkBtn.font ?? DesignTokens.fontSmall(11.5)

        let titleLineH = Self.measuredLineHeight(for: titleFont)
        let pasteH = max(DesignTokens.minPointerTarget, max(DesignTokens.scaledDimension(26), Self.measuredLineHeight(for: pillFont) + 4))
        let filterH = max(DesignTokens.minPointerTarget, max(DesignTokens.scaledDimension(26), Self.measuredLineHeight(for: filterFont) + 4))
        let row1H = max(DesignTokens.scaledDimension(46), max(titleLineH, max(pasteH, filterH)) + 12)

        let actionGap: CGFloat = 6
        let pasteTitleW = ceil((pasteLinkBtn.title as NSString).size(withAttributes: [.font: pillFont]).width)
        let desiredPasteW = max(DesignTokens.scaledDimension(88), pasteTitleW + DesignTokens.scaledDimension(34))
        let pasteW = min(desiredPasteW, max(DesignTokens.minPointerTarget, bounds.width - pad * 2))
        let pasteX = max(pad, bounds.width - pad - pasteW)
        pasteLinkBtn.frame = NSRect(x: pasteX, y: floor((row1H - pasteH) / 2), width: pasteW, height: pasteH)

        let compactAdd = bounds.width < 340
        addItemsBtn.compactIconOnly = compactAdd
        let addTitleW = ceil((addItemsBtn.title as NSString).size(withAttributes: [.font: pillFont]).width)
        let desiredAddW =
            compactAdd
            ? max(DesignTokens.minPointerTarget, pasteH)
            : max(DesignTokens.scaledDimension(68), addTitleW + DesignTokens.scaledDimension(34))
        let maxAddW = max(DesignTokens.minPointerTarget, pasteX - actionGap - pad)
        let addW = min(desiredAddW, maxAddW)
        let addX = max(pad, pasteX - actionGap - addW)
        addItemsBtn.frame = NSRect(x: addX, y: floor((row1H - pasteH) / 2), width: addW, height: pasteH)

        let countTextW = ceil((countBadgeLabel.stringValue as NSString).size(withAttributes: [.font: countFont]).width)
        let countW = max(DesignTokens.scaledDimension(28), countTextW + 10)
        let iconW = max(20, DesignTokens.scaledDimension(20))
        let titleStartX = pad + iconW + 6

        let inlineFilterW = min(DesignTokens.scaledDimension(210), max(DesignTokens.scaledDimension(120), bounds.width * 0.28))
        let inlineFilterX = addX - 8 - inlineFilterW
        let minInlineTitleW = DesignTokens.scaledDimension(84)
        let canPlaceFilterInline =
            bounds.width >= 420
            && (inlineFilterX - 10 - titleStartX - countW - 6) >= minInlineTitleW
        let isFilterReflowed = !canPlaceFilterInline

        if isFilterReflowed != wasFilterReflowedToSecondRow {
            wasFilterReflowedToSecondRow = isFilterReflowed
            if isFilterReflowed {
                headerContainer.addSubview(filterContainer, positioned: .above, relativeTo: pasteLinkBtn)
            } else {
                headerContainer.addSubview(addItemsBtn, positioned: .above, relativeTo: filterContainer)
                headerContainer.addSubview(pasteLinkBtn, positioned: .above, relativeTo: addItemsBtn)
            }
            keyViewOrderOrVisibilityChanged = true
        }

        filterContainer.isHidden = false
        let filterIconW = max(14, DesignTokens.scaledDimension(14))
        let headerH: CGFloat
        if canPlaceFilterInline {
            filterContainer.frame = NSRect(x: inlineFilterX, y: floor((row1H - filterH) / 2), width: inlineFilterW, height: filterH)
            filterIcon.frame = NSRect(x: 8, y: 0, width: filterIconW, height: filterH)
            filterField.frame = NSRect(x: filterIcon.frame.maxX + 4, y: 0, width: max(40, inlineFilterW - filterIcon.frame.maxX - 12), height: filterH)
            headerH = row1H
        } else {
            let row2W = max(80, bounds.width - pad * 2)
            filterContainer.frame = NSRect(x: pad, y: row1H, width: row2W, height: filterH)
            filterIcon.frame = NSRect(x: 8, y: 0, width: filterIconW, height: filterH)
            filterField.frame = NSRect(x: filterIcon.frame.maxX + 4, y: 0, width: max(40, row2W - filterIcon.frame.maxX - 12), height: filterH)
            headerH = row1H + filterH + 8
        }
        headerContainer.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerH)

        hubIconView.frame = NSRect(x: pad, y: 0, width: iconW, height: row1H)
        let rightLimit = canPlaceFilterInline ? inlineFilterX - 10 : addX - 10
        let titleMaxW = max(48, rightLimit - titleStartX - countW - 6)
        titleLabel.frame = NSRect(x: titleStartX, y: 0, width: titleMaxW, height: row1H)
        countBadgeLabel.frame = NSRect(x: titleLabel.frame.maxX + 4, y: 0, width: countW, height: row1H)

        let dockedRail = isActivityRailDocked
        if activityToggleBtn.isHidden != dockedRail {
            activityToggleBtn.isHidden = dockedRail
            keyViewOrderOrVisibilityChanged = true
        }
        if dockedRail, activityPopover?.isShown == true {
            shouldRestoreFocusToActivityToggleOnPopoverClose = false
            activityPopover?.performClose(nil)
            activityToggleBtn.isToggledOn = false
        }

        let catFont = categoryButtons.first?.button.font ?? DesignTokens.fontSmall(11.5)
        let pillH = max(DesignTokens.minPointerTarget, max(DesignTokens.scaledDimension(24), Self.measuredLineHeight(for: catFont) + 4))
        let catPadY: CGFloat = 5
        let catGapX: CGFloat = 6
        let catGapY: CGFloat = 6
        let maxRowW = max(DesignTokens.minPointerTarget, bounds.width - pad * 2)

        var toggleW: CGFloat = 0
        if !dockedRail {
            let toggleFont = activityToggleBtn.font ?? catFont
            let toggleTitleW = ceil((activityToggleBtn.title as NSString).size(withAttributes: [.font: toggleFont]).width)
            let showIconOnly = bounds.width < 520
            activityToggleBtn.compactIconOnly = showIconOnly
            let desiredToggleW = showIconOnly ? max(28, pillH) : min(maxRowW, toggleTitleW + DesignTokens.scaledDimension(34))
            toggleW = max(DesignTokens.minPointerTarget, min(maxRowW, desiredToggleW))
        }

        var cx = pad
        var cy = catPadY
        var rowIndex = 0
        let maxX = max(pad + DesignTokens.minPointerTarget, bounds.width - pad)
        for pair in categoryButtons {
            let buttonFont = pair.button.font ?? catFont
            let titleWidth = ceil((pair.button.title as NSString).size(withAttributes: [.font: buttonFont]).width)
            let btnW = max(DesignTokens.minPointerTarget, min(maxRowW, titleWidth + DesignTokens.scaledDimension(34)))
            if cx > pad && cx + btnW > maxX {
                cx = pad
                cy += pillH + catGapY
                rowIndex += 1
            }
            pair.button.isHidden = false
            pair.button.frame = NSRect(x: cx, y: cy, width: min(btnW, max(DesignTokens.minPointerTarget, maxX - cx)), height: pillH)
            cx += pair.button.frame.width + catGapX
        }

        if !dockedRail {
            if rowIndex == 0 && cx + toggleW <= maxX {
                let rightAlignedX = max(cx, maxX - toggleW)
                activityToggleBtn.frame = NSRect(x: rightAlignedX, y: cy, width: toggleW, height: pillH)
            } else {
                if cx > pad && cx + toggleW > maxX {
                    cx = pad
                    cy += pillH + catGapY
                }
                activityToggleBtn.frame = NSRect(x: cx, y: cy, width: min(toggleW, max(DesignTokens.minPointerTarget, maxX - cx)), height: pillH)
            }
        }

        let catBarH = cy + pillH + catPadY
        categoryBar.frame = NSRect(x: 0, y: headerH, width: bounds.width, height: catBarH)

        var currentY = headerH + catBarH

        if !pinnedStripContainer.isHidden {
            let chipFont = pinnedStripLabel.font ?? DesignTokens.fontSmall(11)
            let chipH = max(DesignTokens.minPointerTarget, max(DesignTokens.scaledDimension(26), Self.measuredLineHeight(for: chipFont) + 6))
            let stripPadY: CGFloat = 5
            let chipGapX: CGFloat = 6
            let chipGapY: CGFloat = 6
            let pinIconW = max(14, DesignTokens.scaledDimension(14))

            pinnedStripIcon.frame = NSRect(x: pad, y: stripPadY, width: pinIconW, height: chipH)
            let labelW = ceil((pinnedStripLabel.stringValue as NSString).size(withAttributes: [.font: chipFont]).width) + 6
            pinnedStripLabel.frame = NSRect(x: pinnedStripIcon.frame.maxX + 4, y: stripPadY, width: labelW, height: chipH)

            let firstRowStartX = pinnedStripLabel.frame.maxX + 8
            var chipX = firstRowStartX
            var chipY = stripPadY
            var isFirstChipOnRow = true
            let stripMaxX = max(pad + DesignTokens.minPointerTarget, bounds.width - pad)
            let fullRowW = max(DesignTokens.minPointerTarget, stripMaxX - pad)

            for chip in pinnedChipViews {
                let desiredW = min(max(DesignTokens.scaledDimension(108), chip.preferredWidth), min(DesignTokens.scaledDimension(240), fullRowW))
                if chipX + desiredW > stripMaxX && (!isFirstChipOnRow || chipX > pad) {
                    chipX = pad
                    chipY += chipH + chipGapY
                    isFirstChipOnRow = true
                }
                let remaining = max(DesignTokens.minPointerTarget, stripMaxX - chipX)
                chip.isHidden = false
                chip.frame = NSRect(x: chipX, y: chipY, width: min(desiredW, remaining), height: chipH)
                chip.needsLayout = true
                chipX += chip.frame.width + chipGapX
                isFirstChipOnRow = false
            }

            let stripH = chipY + chipH + stripPadY
            pinnedStripContainer.frame = NSRect(x: 0, y: currentY, width: bounds.width, height: stripH)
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
            let iconW = DesignTokens.scaledDimension(40)
            let iconH = DesignTokens.scaledDimension(34)
            let titleW = max(80, gridRect.width - 48)
            let hintW = max(80, gridRect.width - 64)
            let emptyTitleFont = emptyTitleLabel.font ?? DesignTokens.fontTitle(14)
            let emptyHintFont = emptyHintLabel.font ?? DesignTokens.typography(for: typographyTier).listMetaFont
            let emptyTitleH = Self.measuredWrappedHeight(for: emptyTitleLabel.stringValue, font: emptyTitleFont, width: titleW)
            let emptyHintH = Self.measuredWrappedHeight(for: emptyHintLabel.stringValue, font: emptyHintFont, width: hintW)
            let totalEmptyH = iconH + 8 + emptyTitleH + 4 + emptyHintH
            let topY = max(16, floor((gridRect.height - totalEmptyH) * 0.45))

            emptyIconView.frame = NSRect(x: floor((gridRect.width - iconW) / 2), y: topY, width: iconW, height: iconH)
            emptyTitleLabel.frame = NSRect(x: 24, y: emptyIconView.frame.maxY + 8, width: titleW, height: emptyTitleH)
            emptyHintLabel.frame = NSRect(x: 32, y: emptyTitleLabel.frame.maxY + 4, width: hintW, height: emptyHintH)
        }

        layoutCards()

        if keyViewOrderOrVisibilityChanged {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    private func layoutCards() {
        let pad: CGFloat = 16
        let gap: CGFloat = 10
        let contentW = max(200, scrollView.bounds.width - pad * 2)
        let minCardW = max(220, min(320, DesignTokens.scaledDimension(220)))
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
        let nextQuery = filterField.stringValue
        let changed = (inlineFilterQuery != nextQuery)
        inlineFilterQuery = nextQuery
        reloadItems()
        if changed {
            announceFilterResults()
        }
        needsLayout = true
    }

    @objc private func handleCategoryClicked(_ sender: NSButton) {
        let all = ProjectHubCategoryFilter.allCases
        guard all.indices.contains(sender.tag) else { return }
        setCategoryFilter(all[sender.tag])
    }

    @objc private func handleAddItemsClicked() {
        guard let hubID = currentHub?.id else { return }
        onFocused?()
        onAddItemsRequested?(hubID)
    }

    @objc private func handlePasteLinkClicked() {
        guard let hubID = currentHub?.id else { return }
        onFocused?()
        onPasteLinkRequested?(hubID)
    }

    @objc private func handleToggleActivityPopover() {
        onFocused?()
        if let popover = activityPopover, popover.isShown {
            shouldRestoreFocusToActivityToggleOnPopoverClose = true
            popover.performClose(nil)
            activityToggleBtn.isToggledOn = false
            return
        }
        let popoverSize = scaledActivityPopoverSize()
        let rail = ProjectHubActivityRailView(frame: NSRect(origin: .zero, size: popoverSize))
        rail.setTypographyTier(typographyTier)
        rail.applyTextScale()
        rail.update(state: activityRailState)
        rail.onSelectActivityItem = { [weak self] item in
            guard let self else { return }
            self.shouldRestoreFocusToActivityToggleOnPopoverClose = false
            self.activityPopover?.performClose(nil)
            self.activityToggleBtn.isToggledOn = false
            self.onRevealActivityItem?(item)
        }
        popoverRailView = rail

        let vc = NSViewController()
        vc.view = rail
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = popoverSize
        popover.contentViewController = vc
        activityPopover = popover
        shouldRestoreFocusToActivityToggleOnPopoverClose = true
        activityToggleBtn.isToggledOn = true
        popover.show(relativeTo: activityToggleBtn.bounds, of: activityToggleBtn, preferredEdge: .maxY)
    }

    public func popoverDidClose(_ notification: Notification) {
        let shouldRestoreFocus = shouldRestoreFocusToActivityToggleOnPopoverClose
        shouldRestoreFocusToActivityToggleOnPopoverClose = true
        activityToggleBtn.isToggledOn = false
        activityPopover = nil
        popoverRailView = nil
        if shouldRestoreFocus, !activityToggleBtn.isHidden, let window {
            window.makeFirstResponder(activityToggleBtn)
        }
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
internal final class ProjectHubPinnedChipView: GotooFocusableView, GotooThemeable, TextScaleResponsive {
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
        let measuredBadgeW = ceil((shortcutBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 10
        let badgeW = max(DesignTokens.scaledDimension(28), measuredBadgeW)
        let iconW = max(14, DesignTokens.scaledDimension(14))
        return 8 + iconW + 5 + titleW + 6 + badgeW + 6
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
        applyTextScale()
    }

    func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.controlFont
        shortcutBadgeLabel.font = scale.microFont
        needsLayout = true
        needsDisplay = true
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
        let iconW = max(14, DesignTokens.scaledDimension(14))
        let badgeFont = shortcutBadgeLabel.font ?? DesignTokens.fontMonoDigits(10)
        let measuredBadgeW = ceil((shortcutBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 10
        let badgeW = max(DesignTokens.scaledDimension(28), measuredBadgeW)
        let badgeH = max(16, h - 8)
        let badgeX = max(pad, bounds.width - 5 - badgeW)

        symbolView.frame = NSRect(x: pad, y: 0, width: iconW, height: h)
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
internal final class ProjectHubActivityRailView: NSView, GotooThemeable, TextScaleResponsive {
    var onSelectActivityItem: ((ProjectHubActivityItem) -> Void)?

    private var state: ProjectHubActivityRailState = .noLocalFolders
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

    internal var headerTitleForTesting: NSTextField { headerTitle }
    internal var emptyLabelForTesting: NSTextField { emptyLabel }
    internal var stateForTesting: ProjectHubActivityRailState { state }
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

        emptyLabel.maximumNumberOfLines = 0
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

    func applyTextScale() {
        headerTitle.font = DesignTokens.fontSection(12)
        emptyLabel.font = DesignTokens.fontSmall(11.5)
        needsLayout = true
        needsDisplay = true
    }

    func update(state: ProjectHubActivityRailState) {
        self.state = state
        reloadRows()
        needsLayout = true
    }

    internal static func statusMessage(for state: ProjectHubActivityRailState) -> String {
        switch state {
        case .loading:
            return GotooL10n.text("hub.activity.loading", defaultValue: "Scanning recent changes…")
        case .loaded, .noRecentChanges:
            return GotooL10n.text("hub.activity.empty", defaultValue: "No recently modified files found.")
        case .offlineVolumes(let volumeNames):
            let fallbackName = GotooL10n.text("hub.volume.externalFallback", defaultValue: "External Drive")
            let joinedNames = volumeNames.isEmpty ? fallbackName : volumeNames.joined(separator: ", ")
            let format = GotooL10n.text(
                "hub.activity.offlineVolumesFormat",
                defaultValue: "Connect %@ to check recent changes."
            )
            return String(format: format, joinedNames)
        case .missingLocalFolders:
            return GotooL10n.text(
                "hub.activity.missingLocalFolders",
                defaultValue: "Pinned local folders are currently unavailable or moved."
            )
        case .nonFolderItemsOnly:
            return GotooL10n.text(
                "hub.activity.nonFolderItemsOnly",
                defaultValue: "Changed Lately tracks pinned local folders."
            )
        case .noLocalFolders:
            return GotooL10n.text(
                "hub.activity.noLocalFolders",
                defaultValue: "Pin a local folder to track recent changes."
            )
        }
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

        let items: [ProjectHubActivityItem]
        switch state {
        case .loaded(let loadedItems) where !loadedItems.isEmpty:
            items = loadedItems
            scrollView.isHidden = false
            emptyLabel.isHidden = true
            emptyLabel.stringValue = ""
        default:
            items = []
            scrollView.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = Self.statusMessage(for: state)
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
        let headerFont = headerTitle.font ?? DesignTokens.fontSection(12)
        let headerLineH = ceil(headerFont.ascender - headerFont.descender + headerFont.leading) + 4
        let headerH = max(DesignTokens.scaledDimension(34), headerLineH + 10)
        let iconW = max(15, DesignTokens.scaledDimension(15))
        headerIcon.frame = NSRect(x: pad, y: 0, width: iconW, height: headerH)
        headerTitle.frame = NSRect(x: headerIcon.frame.maxX + 6, y: 0, width: max(0, bounds.width - headerIcon.frame.maxX - 6 - pad), height: headerH)
        headerDivider.frame = NSRect(x: 0, y: headerH, width: bounds.width, height: 1)

        let bodyY = headerH + 1
        let bodyRect = NSRect(x: 0, y: bodyY, width: bounds.width, height: max(0, bounds.height - bodyY))
        scrollView.frame = bodyRect

        let emptyW = max(60, bounds.width - pad * 2)
        let emptyFont = emptyLabel.font ?? DesignTokens.fontSmall(11.5)
        let emptyLineH = ceil(emptyFont.ascender - emptyFont.descender + emptyFont.leading) + 4
        let measuredEmptyRect = (emptyLabel.stringValue as NSString).boundingRect(
            with: NSSize(width: emptyW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: emptyFont]
        )
        let emptyH = max(DesignTokens.scaledDimension(44), max(emptyLineH, ceil(measuredEmptyRect.height) + 8))
        let emptyY = bodyY + max(16, floor((bodyRect.height - emptyH) * 0.38))
        emptyLabel.frame = NSRect(x: pad, y: emptyY, width: emptyW, height: emptyH)
        layoutRows()
    }

    private func layoutRows() {
        let pad: CGFloat = 8
        let gap: CGFloat = 4
        let scale = DesignTokens.typography(for: typographyTier)
        let nameLineH = ceil(scale.controlFont.ascender - scale.controlFont.descender + scale.controlFont.leading) + 4
        let metaLineH = ceil(scale.microFont.ascender - scale.microFont.descender + scale.microFont.leading) + 4
        let rowH = max(DesignTokens.scaledDimension(44), nameLineH + metaLineH + 8)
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
internal final class ProjectHubActivityRowView: GotooFocusableView, GotooThemeable, TextScaleResponsive {
    let item: ProjectHubActivityItem
    private(set) var typographyTier: TypographyTier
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
        self.typographyTier = typographyTier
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
        typographyTier = tier
        applyTextScale()
    }

    func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        nameLabel.font = scale.controlFont
        metaLabel.font = scale.microFont
        needsLayout = true
        needsDisplay = true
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
        let iconW = max(18, DesignTokens.scaledDimension(18))
        symbolView.frame = NSRect(x: pad, y: 0, width: iconW, height: bounds.height)
        let textX = symbolView.frame.maxX + 6
        let textW = max(0, bounds.width - textX - pad)
        let nameFont = nameLabel.font ?? DesignTokens.fontSmall(12)
        let metaFont = metaLabel.font ?? DesignTokens.fontMicro(10.5)
        let nameLineH = ceil(nameFont.ascender - nameFont.descender + nameFont.leading) + 2
        let metaLineH = ceil(metaFont.ascender - metaFont.descender + metaFont.leading) + 2
        let usableH = max(0, bounds.height - 4)
        let nameH: CGFloat
        let metaH: CGFloat
        if nameLineH + metaLineH <= usableH {
            let extra = floor((usableH - nameLineH - metaLineH) / 2)
            nameH = nameLineH + extra
            metaH = max(0, usableH - nameH)
        } else {
            nameH = floor(usableH * 0.54)
            metaH = max(0, usableH - nameH)
        }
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
internal final class ProjectHubItemCardView: GotooFocusableView, GotooThemeable, TextScaleResponsive {
    struct CardMetrics {
        let cardHeight: CGFloat
        let titleHeight: CGFloat
        let subtitleHeight: CGFloat
        let badgeHeight: CGFloat
        let verticalPadding: CGFloat
        let labelGap: CGFloat
    }

    static func actionButtonSide() -> CGFloat {
        max(DesignTokens.minPointerTarget, min(28, DesignTokens.scaledDimension(DesignTokens.minPointerTarget)))
    }

    static func cardMetrics(for tier: TypographyTier) -> CardMetrics {
        let scale = DesignTokens.typography(for: tier)
        let titleFont = scale.bodyFont
        let subtitleFont = scale.metaFont
        let badgeFont = scale.microFont

        let baseTitleH: CGFloat
        let baseSubtitleH: CGFloat
        let baseCardH: CGFloat
        let baseVerticalPad: CGFloat
        switch tier {
        case .standard:
            baseTitleH = 20
            baseSubtitleH = 18
            baseCardH = 76
            baseVerticalPad = 12
        case .compact:
            baseTitleH = 19
            baseSubtitleH = 17
            baseCardH = 72
            baseVerticalPad = 10
        case .tight:
            baseTitleH = 18
            baseSubtitleH = 16
            baseCardH = 68
            baseVerticalPad = 8
        }

        let titleLineH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading) + 4
        let subtitleLineH = ceil(subtitleFont.ascender - subtitleFont.descender + subtitleFont.leading) + 4
        let badgeLineH = ceil(badgeFont.ascender - badgeFont.descender + badgeFont.leading) + 4

        let titleHeight = max(DesignTokens.scaledDimension(baseTitleH), titleLineH)
        let subtitleHeight = max(DesignTokens.scaledDimension(baseSubtitleH), subtitleLineH)
        let badgeHeight = max(DesignTokens.scaledDimension(18), badgeLineH)
        let verticalPadding = DesignTokens.scaledDimension(baseVerticalPad)
        let labelGap = max(4, DesignTokens.scaledDimension(4))
        let topRowHeight = max(titleHeight, actionButtonSide())
        let bottomRowHeight = max(subtitleHeight, max(badgeHeight, DesignTokens.minPointerTarget))
        let contentHeight = verticalPadding * 2 + topRowHeight + labelGap + bottomRowHeight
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
    var onPerformAction: ((ProjectHubItem, ProjectHubItemAction) -> Void)?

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

    func applyTextScale() {
        applyTypography()
        needsLayout = true
        needsDisplay = true
    }

    private func applyTypography() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.bodyFont
        subtitleLabel.font = scale.metaFont
        offlineBadgeLabel.font = scale.microFont
        locateBtn.font = scale.microFont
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

        let pinLabel: String
        let isPinned = (ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) != nil)
        if let slot = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) {
            pinLabel = String(
                format: GotooL10n.text("hub.item.pinnedSlot.tooltipFormat", defaultValue: "Pinned to slot %d (⌃⌥%d) — Click to unpin"),
                slot,
                slot
            )
        } else {
            pinLabel = GotooL10n.text("hub.item.pin.tooltip", defaultValue: "Pin to top bar (⌃⌥1–⌃⌥6)")
        }
        let minTarget = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
        pinBtn.isBordered = false
        pinBtn.minimumTargetSize = minTarget
        pinBtn.isToggleable = true
        pinBtn.isToggledOn = isPinned
        pinBtn.target = self
        pinBtn.action = #selector(handlePinClicked)
        pinBtn.toolTip = pinLabel
        pinBtn.setAccessibilityLabel("\(pinLabel): \(item.displayTitle)")
        addSubview(pinBtn)

        let starLabel = GotooL10n.text("hub.item.star.tooltip", defaultValue: "Toggle favorite")
        starBtn.isBordered = false
        starBtn.minimumTargetSize = minTarget
        starBtn.isToggleable = true
        starBtn.isToggledOn = item.isStarred
        starBtn.target = self
        starBtn.action = #selector(handleStarClicked)
        starBtn.toolTip = starLabel
        starBtn.setAccessibilityLabel("\(starLabel): \(item.displayTitle)")
        addSubview(starBtn)

        let removeLabel = GotooL10n.text("hub.item.remove.tooltip", defaultValue: "Remove from hub")
        removeBtn.isBordered = false
        removeBtn.minimumTargetSize = minTarget
        removeBtn.target = self
        removeBtn.action = #selector(handleRemoveClicked)
        removeBtn.toolTip = removeLabel
        removeBtn.setAccessibilityLabel("\(removeLabel): \(item.displayTitle)")
        addSubview(removeBtn)

        locateBtn.cornerRadius = DesignTokens.radiusPill
        locateBtn.horizontalPadding = 8
        locateBtn.verticalPadding = 2
        locateBtn.target = self
        locateBtn.action = #selector(handleLocateClicked)
        locateBtn.setAccessibilityLabel("\(GotooL10n.text("hub.action.locate", defaultValue: "Locate…")): \(item.displayTitle)")
        addSubview(locateBtn)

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
        pinBtn.isToggledOn = isPinned
        let pinSymbol = isPinned ? "pin.fill" : "pin"
        if let pinImg = GotooSymbolMetrics.configuredImage(pinSymbol, pointSize: 10.5, weight: .medium) {
            pinImg.isTemplate = true
            pinBtn.image = pinImg
        }
        pinBtn.contentTintColor = isPinned ? theme.accent : theme.inkTertiary

        starBtn.isToggledOn = item.isStarred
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

    override func isAccessibilitySelected() -> Bool {
        isSelected
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        let openTitle = GotooL10n.text("contextMenu.open", defaultValue: "Open")
        actions.append(
            NSAccessibilityCustomAction(name: openTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.onSelect?(self.item)
                    self.onOpen?(self.item)
                    return true
                }
            }
        )

        let isPinned = (ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) != nil)
        let pinTitle =
            isPinned
            ? GotooL10n.text("hub.pinned.unpin", defaultValue: "Unpin from Top Bar")
            : GotooL10n.text("hub.pinned.pinToSlot", defaultValue: "Pin to Top Bar")
        actions.append(
            NSAccessibilityCustomAction(name: pinTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.handlePinClicked()
                    return true
                }
            }
        )

        let starTitle = GotooL10n.text("hub.item.star.tooltip", defaultValue: "Toggle favorite")
        actions.append(
            NSAccessibilityCustomAction(name: starTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.handleStarClicked()
                    return true
                }
            }
        )

        if availability == .missingMoved {
            let locateTitle = GotooL10n.text("hub.action.locate", defaultValue: "Locate…")
            actions.append(
                NSAccessibilityCustomAction(name: locateTitle) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return false }
                        self.handleLocateClicked()
                        return true
                    }
                }
            )
        }

        let removeTitle = GotooL10n.text("hub.item.remove.tooltip", defaultValue: "Remove from hub")
        actions.append(
            NSAccessibilityCustomAction(name: removeTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.handleRemoveClicked()
                    return true
                }
            }
        )

        return actions
    }

    override func layout() {
        super.layout()
        let metrics = Self.cardMetrics(for: typographyTier)
        let pad: CGFloat = 10
        let iconSide: CGFloat = 44
        iconBox.frame = NSRect(x: pad, y: floor((bounds.height - iconSide) / 2), width: iconSide, height: iconSide)
        symbolView.frame = iconBox.bounds
        thumbnailView.frame = iconBox.bounds

        let btnSide = Self.actionButtonSide()
        let btnGap: CGFloat = 4
        let topRowH = max(metrics.titleHeight, btnSide)
        let bottomRowH = max(metrics.subtitleHeight, max(metrics.badgeHeight, DesignTokens.minPointerTarget))
        let textBlockH = topRowH + metrics.labelGap + bottomRowH
        let blockTopY = max(4, floor((bounds.height - textBlockH) / 2))
        let btnY = blockTopY + floor((topRowH - btnSide) / 2)

        removeBtn.frame = NSRect(x: bounds.width - pad - btnSide, y: btnY, width: btnSide, height: btnSide)
        starBtn.frame = NSRect(x: removeBtn.frame.minX - btnSide - btnGap, y: btnY, width: btnSide, height: btnSide)
        pinBtn.frame = NSRect(x: starBtn.frame.minX - btnSide - btnGap, y: btnY, width: btnSide, height: btnSide)

        let textX = iconBox.frame.maxX + 10
        let titleY = blockTopY + floor((topRowH - metrics.titleHeight) / 2)
        let titleW = max(0, pinBtn.frame.minX - textX - 6)
        titleLabel.frame = NSRect(x: textX, y: titleY, width: titleW, height: metrics.titleHeight)

        let bottomRowY = blockTopY + topRowH + metrics.labelGap
        let subtitleY = bottomRowY + floor((bottomRowH - metrics.subtitleHeight) / 2)
        var trailingX = bounds.width - pad
        let badgeH = metrics.badgeHeight
        let badgeY = bottomRowY + floor((bottomRowH - badgeH) / 2)

        if !locateBtn.isHidden {
            let locateFont = locateBtn.font ?? DesignTokens.typography(for: typographyTier).microFont
            let measuredLocateW = ceil((locateBtn.title as NSString).size(withAttributes: [.font: locateFont]).width) + 16
            let maxLocateW = max(DesignTokens.minPointerTarget, trailingX - textX)
            let locateW = min(max(DesignTokens.minPointerTarget, max(DesignTokens.scaledDimension(56), measuredLocateW)), maxLocateW)
            let locateH = max(DesignTokens.minPointerTarget, badgeH)
            locateBtn.visualHeight = badgeH < locateH ? badgeH : nil
            let locateY = min(
                max(0, bounds.height - locateH - 2),
                max(pinBtn.frame.maxY + btnGap, bottomRowY + floor((bottomRowH - locateH) / 2))
            )
            locateBtn.frame = NSRect(x: trailingX - locateW, y: locateY, width: locateW, height: locateH)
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
        } else if availability == .available, item.isLocalDiskReference, item.resolvedURL?.isFileURL == true {
            let openInOtherPaneItem = NSMenuItem(
                title: GotooL10n.text("hub.menu.openInOtherPane", defaultValue: "Open in Other Pane"),
                action: #selector(handleMenuOpenInOtherPane),
                keyEquivalent: ""
            )
            openInOtherPaneItem.target = self
            menu.addItem(openInOtherPaneItem)

            let openInTerminalItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal"),
                action: #selector(handleMenuOpenInTerminal),
                keyEquivalent: ""
            )
            openInTerminalItem.target = self
            menu.addItem(openInTerminalItem)

            let openInEditorItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"),
                action: #selector(handleMenuOpenInEditor),
                keyEquivalent: ""
            )
            openInEditorItem.target = self
            menu.addItem(openInEditorItem)

            let quickLookItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look"),
                action: #selector(handleMenuQuickLook),
                keyEquivalent: ""
            )
            quickLookItem.target = self
            menu.addItem(quickLookItem)

            menu.addItem(.separator())

            let showInFolderItem = NSMenuItem(
                title: GotooL10n.text("hub.menu.showInFolder", defaultValue: "Show in Folder"),
                action: #selector(handleMenuShowInFolder),
                keyEquivalent: ""
            )
            showInFolderItem.target = self
            menu.addItem(showInFolderItem)

            let showInFinderItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Show in Finder"),
                action: #selector(handleMenuShowInFinder),
                keyEquivalent: ""
            )
            showInFinderItem.target = self
            menu.addItem(showInFinderItem)

            let copyItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.copy", defaultValue: "Copy"),
                action: #selector(handleMenuCopy),
                keyEquivalent: ""
            )
            copyItem.target = self
            menu.addItem(copyItem)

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
        pinBtn.isToggledOn.toggle()
        onTogglePin?(item)
    }

    @objc private func handleMenuSetPinnedSlot(_ sender: NSMenuItem) {
        onSetPinnedSlot?(item, sender.tag)
    }

    @objc private func handleMenuUnpin() {
        onSetPinnedSlot?(item, nil)
    }

    @objc private func handleStarClicked() {
        starBtn.isToggledOn.toggle()
        onToggleStar?(item)
    }

    @objc private func handleRemoveClicked() {
        onRemove?(item)
    }

    @objc private func handleMenuOpenInOtherPane() {
        onPerformAction?(item, .openInOtherPane)
    }

    @objc private func handleMenuOpenInTerminal() {
        onPerformAction?(item, .openInTerminal)
    }

    @objc private func handleMenuOpenInEditor() {
        onPerformAction?(item, .openInEditor)
    }

    @objc private func handleMenuQuickLook() {
        onPerformAction?(item, .quickLook)
    }

    @objc private func handleMenuShowInFolder() {
        onPerformAction?(item, .showInFolder)
    }

    @objc private func handleMenuShowInFinder() {
        onPerformAction?(item, .showInFinder)
    }

    @objc private func handleMenuCopy() {
        onPerformAction?(item, .copy)
    }
}
