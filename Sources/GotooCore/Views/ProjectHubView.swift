import AppKit
import Foundation

/// Native AppKit virtual project hub view hosted inside `FileBrowserView` for `gotoo-hub://<uuid>` locations.
@MainActor
public final class ProjectHubView: NSView, NSTextFieldDelegate, GotooThemeable {
    public var onOpenItem: ((ProjectHubItem) -> Void)?
    public var onSelectItem: ((ProjectHubItem?) -> Void)?
    public var onDropURLs: ((UUID, [URL]) -> Void)?
    public var onRemoveItem: ((UUID, UUID) -> Void)?
    public var onToggleStar: ((UUID, UUID) -> Void)?
    public var onPasteLinkRequested: ((UUID) -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var currentHub: ProjectHub?
    public private(set) var activeCategory: ProjectHubCategoryFilter = .all
    public private(set) var inlineFilterQuery: String = ""
    public private(set) var selectedItemID: UUID?
    public private(set) var typographyTier: TypographyTier = .standard

    public var displayedItemsForTesting: [ProjectHubItem] { displayedItems }
    public var cardBorderWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }
    internal var categoryButtonsForTesting: [GotooPillButton] {
        categoryButtons.map(\.button)
    }
    internal var itemCardViewsForTesting: [ProjectHubItemCardView] {
        itemCardViews
    }

    private var displayedItems: [ProjectHubItem] = []
    private var isFilterFocused = false
    private var isDropTargeted = false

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
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private var itemCardViews: [ProjectHubItemCardView] = []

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

        addSubview(headerDivider)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        emptyStateBox.addSubview(emptyIconView)
        emptyStateBox.addSubview(emptyTitleLabel)
        emptyStateBox.addSubview(emptyHintLabel)
        addSubview(emptyStateBox)

        applyTheme()
    }

    public func update(hub: ProjectHub?) {
        let hubChanged = currentHub?.id != hub?.id
        currentHub = hub
        if hubChanged {
            activeCategory = .all
            inlineFilterQuery = ""
            filterField.stringValue = ""
            selectedItemID = nil
            updateCategoryButtonStyles()
        }
        hubIconView.symbolName = hub?.iconName ?? ProjectHub.defaultIconName
        titleLabel.stringValue = hub?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        reloadItems()
        applyTheme()
        needsLayout = true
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
        for card in itemCardViews {
            card.applyTheme()
        }
        needsLayout = true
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
            let card = ProjectHubItemCardView(
                item: item,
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
        var cx = pad
        let pillY = floor((catBarH - pillH) / 2)
        for pair in categoryButtons {
            let titleWidth = (pair.button.title as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11.5)]).width
            let btnW = ceil(titleWidth) + 34
            pair.button.frame = NSRect(x: cx, y: pillY, width: btnW, height: pillH)
            cx += btnW + 6
        }

        let dividerY = headerH + catBarH
        headerDivider.frame = NSRect(x: 0, y: dividerY, width: bounds.width, height: 1)

        let bodyY = dividerY + 1
        let bodyRect = NSRect(x: 0, y: bodyY, width: bounds.width, height: max(0, bounds.height - bodyY))
        scrollView.frame = bodyRect
        emptyStateBox.frame = bodyRect

        if !emptyStateBox.isHidden {
            let centerY = floor(bodyRect.height * 0.42)
            emptyIconView.frame = NSRect(x: floor((bodyRect.width - 40) / 2), y: max(20, centerY - 38), width: 40, height: 34)
            emptyTitleLabel.frame = NSRect(x: 24, y: emptyIconView.frame.maxY + 8, width: max(80, bodyRect.width - 48), height: 22)
            emptyHintLabel.frame = NSRect(x: 32, y: emptyTitleLabel.frame.maxY + 4, width: max(80, bodyRect.width - 64), height: 22)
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

    public override func mouseDown(with event: NSEvent) {
        onFocused?()
        super.mouseDown(with: event)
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

    private let iconBox = BackgroundView(frame: .zero)
    private let symbolView: GotooCenteredSymbolView
    private let thumbnailView = NSImageView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(13))
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11))
    private let offlineBadgeBg = BackgroundView(frame: .zero)
    private let offlineBadgeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hub.badge.offline", defaultValue: "Offline"),
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )
    private let starBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let removeBtn = GotooHoverButton(title: "", target: nil, action: nil)

    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var offlineBadgeLabelForTesting: NSTextField { offlineBadgeLabel }
    internal var starButtonForTesting: GotooHoverButton { starBtn }
    internal var removeButtonForTesting: GotooHoverButton { removeBtn }

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusCard }

    init(item: ProjectHubItem, isSelected: Bool, typographyTier: TypographyTier = .standard) {
        self.item = item
        self.isSelected = isSelected
        self.typographyTier = typographyTier
        self.symbolView = GotooCenteredSymbolView(symbol: item.symbolName, pointSize: 16, weight: .medium)
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        offlineBadgeBg.isHidden = item.isAvailableLocally
        addSubview(offlineBadgeBg)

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

        applyTypography()
        applyTheme()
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

        iconBox.backgroundColor = theme.controlBg
        symbolView.tintColor = item.isAvailableLocally ? theme.accent : theme.inkTertiary
        titleLabel.textColor = item.isAvailableLocally ? theme.inkPrimary : theme.inkSecondary
        subtitleLabel.textColor = theme.inkSecondary

        offlineBadgeBg.backgroundColor = theme.warning.withAlphaComponent(0.16)
        offlineBadgeLabel.textColor = theme.warning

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

        let textX = iconBox.frame.maxX + 10
        let textBlockH = metrics.titleHeight + metrics.labelGap + max(metrics.subtitleHeight, metrics.badgeHeight)
        let textTopY = max(metrics.verticalPadding, floor((bounds.height - textBlockH) / 2))
        let titleW = max(0, starBtn.frame.minX - textX - 6)
        titleLabel.frame = NSRect(x: textX, y: textTopY, width: titleW, height: metrics.titleHeight)

        let subtitleY = titleLabel.frame.maxY + metrics.labelGap
        if !offlineBadgeBg.isHidden {
            let badgeFont = offlineBadgeLabel.font ?? DesignTokens.typography(for: typographyTier).microFont
            let measuredBadgeW = ceil((offlineBadgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width) + 12
            let desiredBadgeW = max(DesignTokens.scaledDimension(48), measuredBadgeW)
            let maxBadgeW = max(0, bounds.width - pad - textX - 46)
            let badgeW = min(desiredBadgeW, maxBadgeW)
            let badgeH = metrics.badgeHeight
            let badgeY = subtitleY + floor((metrics.subtitleHeight - badgeH) / 2)
            offlineBadgeBg.frame = NSRect(x: bounds.width - pad - badgeW, y: badgeY, width: badgeW, height: badgeH)
            offlineBadgeLabel.frame = offlineBadgeBg.bounds
            subtitleLabel.frame = NSRect(
                x: textX,
                y: subtitleY,
                width: max(0, offlineBadgeBg.frame.minX - textX - 6),
                height: metrics.subtitleHeight
            )
        } else {
            subtitleLabel.frame = NSRect(
                x: textX,
                y: subtitleY,
                width: max(0, bounds.width - pad - textX),
                height: metrics.subtitleHeight
            )
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onSelect?(item)
        if event.clickCount >= 2 {
            onOpen?(item)
        }
    }

    @objc private func handleStarClicked() {
        onToggleStar?(item)
    }

    @objc private func handleRemoveClicked() {
        onRemove?(item)
    }
}
