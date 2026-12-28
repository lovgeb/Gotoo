import AppKit

/// Result returned from `FolderSymbolPickerSheetController`.
public enum FolderSymbolPickerDecision: Equatable, Sendable {
    case cancel
    case automatic
    case apply(symbolName: String?, colorHex: String?)
}

/// Compact symbol & color picker sheet for customizing one or more local folders.
/// Features a live hover preview on a folder tile, automatic classification reason subtitle,
/// inline color dot selector, search, category filters, and an `Automatic` reset action.
@MainActor
public final class FolderSymbolPickerSheetController: GotooAccessibleWindowController, GotooThemeable, TextScaleResponsive {

    /// Testing hook bypassing real window presentation when non-nil.
    public static var presentationHandlerForTesting: ((_ entries: [FileEntry], _ primaryAppearance: FolderResolvedAppearance) -> FolderSymbolPickerDecision)?

    /// Presents the sheet serialized through `WindowSheetCoordinator`.
    public static func present(
        entries: [FileEntry],
        primaryAppearance: FolderResolvedAppearance,
        initialOverride: FolderAppearanceOverride?,
        in window: NSWindow?
    ) async -> FolderSymbolPickerDecision {
        if let hook = presentationHandlerForTesting {
            return hook(entries, primaryAppearance)
        }
        let controller = FolderSymbolPickerSheetController(
            entries: entries,
            primaryAppearance: primaryAppearance,
            initialOverride: initialOverride
        )
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    public let entries: [FileEntry]
    public let primaryAppearance: FolderResolvedAppearance
    public private(set) var decision: FolderSymbolPickerDecision = .cancel

    public private(set) var selectedSymbolName: String?
    public private(set) var hoveredSymbolName: String?
    public private(set) var selectedColorHex: String?
    public private(set) var activeCategory: FolderSymbolCategory = .all
    public private(set) var searchQuery: String = ""

    /// Injectable accessibility announcement service for debounced filter status updates.
    public var announcementService: AccessibilityAnnouncementService = .shared

    private var didFinish = false
    private var filteredOptions: [FolderSymbolOption] = FolderSymbolCatalog.options
    private var gridColumnCount: Int = 8

    private let previewCard = BackgroundView(frame: .zero)
    private let previewTileImageView = NSImageView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let reasonLabel = NSTextField.gotooOpticallyCenteredLabel()

    private let colorRowLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let colorRowView = FolderColorDotStripView(frame: .zero)

    private let searchField = GotooCapsuleSearchField(frame: .zero)
    private let categoryPill = GotooSegmentedPill(frame: .zero)

    private let gridContainer = BackgroundView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let gridDocumentView = FlippedView(frame: .zero)
    private let emptyLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
    private var tileViews: [FolderSymbolTileView] = []

    private let automaticButton: GotooPillButton
    private let cancelButton: GotooPillButton
    private let applyButton: GotooPillButton

    /// Exposed for Retina 2x optical centering & interaction tests.
    internal var previewImageForTesting: NSImage? { previewTileImageView.image }
    internal var reasonTextForTesting: String { reasonLabel.stringValue }
    internal var searchFieldForTesting: GotooCapsuleSearchField { searchField }
    internal var colorRowLabelForTesting: NSTextField { colorRowLabel }
    internal var colorRowViewForTesting: FolderColorDotStripView { colorRowView }
    internal var categoryPillForTesting: GotooSegmentedPill { categoryPill }
    internal var gridContainerForTesting: BackgroundView { gridContainer }
    internal var tileViewsForTesting: [FolderSymbolTileView] { tileViews }
    internal var emptyLabelForTesting: NSTextField { emptyLabel }
    internal var automaticButtonForTesting: GotooPillButton { automaticButton }
    internal var cancelButtonForTesting: GotooPillButton { cancelButton }
    internal var applyButtonForTesting: GotooPillButton { applyButton }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var reasonLabelForTesting: NSTextField { reasonLabel }
    internal var previewCardForTesting: BackgroundView { previewCard }

    internal func setSearchQueryForTesting(_ query: String) {
        searchField.stringValue = query
        searchQuery = query
        refreshFilteredGrid(announce: true)
    }

    internal func setCategoryForTesting(_ category: FolderSymbolCategory) {
        activeCategory = category
        if let idx = FolderSymbolCategory.allCases.firstIndex(of: category) {
            categoryPill.selectedIndex = idx
        }
        refreshFilteredGrid(announce: true)
    }

    public init(
        entries: [FileEntry],
        primaryAppearance: FolderResolvedAppearance,
        initialOverride: FolderAppearanceOverride?
    ) {
        self.entries = entries
        self.primaryAppearance = primaryAppearance
        self.selectedSymbolName = initialOverride?.symbolName
        self.selectedColorHex = initialOverride?.colorHex

        self.automaticButton = GotooPillButton(
            title: GotooL10n.text("folderPicker.action.automatic", defaultValue: "Automatic"),
            symbol: "sparkles",
            style: .ghost,
            tooltip: GotooL10n.text(
                "folderPicker.action.automaticTooltip",
                defaultValue: "Clear custom symbol and color and return to automatic classification"
            )
        )
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral,
            tooltip: GotooL10n.text("common.cancel", defaultValue: "Cancel")
        )
        let applyTitle = GotooL10n.text("folderPicker.action.apply", defaultValue: "Apply")
        self.applyButton = GotooPillButton(
            title: applyTitle,
            style: .accent,
            tooltip: "\(applyTitle) ↵"
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 486, height: 468),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("folderPicker.windowTitle", defaultValue: "Choose Folder Symbol")
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()
        registerForThemeUpdates()
        applyTheme()
        refreshFilteredGrid(announce: false)
        updatePreviewTile()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Accessibility Focus Order

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = [
            colorRowView,
            searchField,
            categoryPill,
        ]
        if !tileViews.isEmpty {
            roots.append(gridContainer)
        }
        roots.append(contentsOf: [
            automaticButton,
            cancelButton,
            applyButton,
        ])
        return roots
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        searchField.textField
    }

    // MARK: - Live Preview & Selection State

    /// Resolved appearance currently displayed in the live preview tile (hover overrides selection live).
    public var livePreviewAppearance: FolderResolvedAppearance {
        let activeSymbol = hoveredSymbolName ?? selectedSymbolName ?? primaryAppearance.automaticSymbolName
        let source: FolderSymbolSource
        if hoveredSymbolName != nil || selectedSymbolName != nil || selectedColorHex != nil {
            source = .userOverride
        } else {
            source = primaryAppearance.automaticSource
        }
        return FolderResolvedAppearance(
            symbolName: activeSymbol,
            colorHex: selectedColorHex,
            source: source,
            automaticSymbolName: primaryAppearance.automaticSymbolName,
            automaticSource: primaryAppearance.automaticSource,
            automaticReasonDetail: primaryAppearance.automaticReasonDetail,
            hasUserOverride: selectedSymbolName != nil || selectedColorHex != nil
        )
    }

    public func setHoveredSymbol(_ symbolName: String?) {
        guard hoveredSymbolName != symbolName else { return }
        hoveredSymbolName = symbolName
        updatePreviewTile()
    }

    public func selectSymbol(_ symbolName: String?) {
        selectedSymbolName = symbolName
        for tile in tileViews {
            tile.isSelectedTile = (tile.symbolName == selectedSymbolName)
        }
        updatePreviewTile()
    }

    public func selectColorHex(_ hex: String?) {
        selectedColorHex = hex
        colorRowView.selectedHex = hex
        updatePreviewTile()
    }

    // MARK: - Actions

    @objc public func applyAction() {
        guard !didFinish else { return }
        didFinish = true
        if selectedSymbolName == nil && selectedColorHex == nil {
            decision = .automatic
        } else {
            decision = .apply(symbolName: selectedSymbolName, colorHex: selectedColorHex)
        }
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func automaticAction() {
        guard !didFinish else { return }
        didFinish = true
        decision = .automatic
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        decision = .cancel
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    // MARK: - UI Construction & Responsive Layout

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // 1. Live preview header card
        previewCard.cornerRadius = DesignTokens.radiusPanel
        previewCard.borderWidth = DesignTokens.strokeHairline
        contentView.addSubview(previewCard)

        previewTileImageView.imageScaling = .scaleProportionallyUpOrDown
        previewCard.addSubview(previewTileImageView)

        titleLabel.font = DesignTokens.fontTitle(14)
        if entries.count > 1 {
            titleLabel.stringValue = String(
                format: GotooL10n.text("folderPicker.multiFolderTitle", defaultValue: "%lld Folders Selected"),
                Int64(entries.count)
            )
        } else {
            titleLabel.stringValue = entries.first?.name ?? GotooL10n.text("folderPicker.defaultFolderName", defaultValue: "Folder")
        }
        previewCard.addSubview(titleLabel)

        reasonLabel.font = DesignTokens.fontSmall(11.5)
        reasonLabel.stringValue = primaryAppearance.automaticReasonDescription
        previewCard.addSubview(reasonLabel)

        // 2. Inline Folder Color selector row
        colorRowLabel.font = DesignTokens.fontSmall(12)
        colorRowLabel.stringValue = GotooL10n.text("folderPicker.folderColor", defaultValue: "Folder Color")
        contentView.addSubview(colorRowLabel)

        colorRowView.selectedHex = selectedColorHex
        colorRowView.onSelectHex = { [weak self] hex in
            self?.selectColorHex(hex)
        }
        GotooAccessibilityHelpers.associateLabel(colorRowLabel, with: colorRowView)
        contentView.addSubview(colorRowView)

        // 3. Search field
        searchField.placeholderString = GotooL10n.text("folderPicker.searchPlaceholder", defaultValue: "Search symbols…")
        searchField.onTextChanged = { [weak self] text in
            self?.searchQuery = text
            self?.refreshFilteredGrid(announce: true)
        }
        contentView.addSubview(searchField)

        // 4. Category filter segmented pill
        categoryPill.configure(
            items: FolderSymbolCategory.allCases.map { category in
                GotooSegmentedPill.Item(title: category.localizedTitle, tooltip: category.localizedTitle)
            }
        )
        categoryPill.selectedIndex = 0
        categoryPill.onSelect = { [weak self] index in
            guard let self, index >= 0, index < FolderSymbolCategory.allCases.count else { return }
            self.activeCategory = FolderSymbolCategory.allCases[index]
            self.refreshFilteredGrid(announce: true)
        }
        contentView.addSubview(categoryPill)

        // 5. Footer buttons
        automaticButton.target = self
        automaticButton.action = #selector(automaticAction)
        contentView.addSubview(automaticButton)

        applyButton.target = self
        applyButton.action = #selector(applyAction)
        contentView.addSubview(applyButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        contentView.addSubview(cancelButton)

        // 6. Scrollable symbol grid
        gridContainer.cornerRadius = DesignTokens.radiusPanel
        gridContainer.borderWidth = DesignTokens.strokeHairline
        contentView.addSubview(gridContainer)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = gridDocumentView
        gridContainer.addSubview(scrollView)

        emptyLabel.font = DesignTokens.fontSmall(12)
        emptyLabel.stringValue = GotooL10n.text("folderPicker.noMatchingSymbols", defaultValue: "No matching symbols")
        emptyLabel.isHidden = true
        gridContainer.addSubview(emptyLabel)

        relayout()
    }

    private func fontLineHeight(_ font: NSFont?) -> CGFloat {
        let resolved = font ?? DesignTokens.fontSmall(12)
        return ceil(resolved.ascender - resolved.descender + resolved.leading)
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(14)
        reasonLabel.font = DesignTokens.fontSmall(11.5)
        colorRowLabel.font = DesignTokens.fontSmall(12)
        emptyLabel.font = DesignTokens.fontSmall(12)
        automaticButton.font = DesignTokens.fontBody(12)
        cancelButton.font = DesignTokens.fontBody(12)
        applyButton.font = DesignTokens.fontBody(12)
        searchField.applyTextScale()
        categoryPill.applyTextScale()

        relayout()
        layoutTileGrid()
    }

    private func relayout() {
        guard let win = window, let contentView = win.contentView else { return }
        let scale = DesignTokens.activeTextScale
        let pad: CGFloat = 16
        let sectionGap: CGFloat = scale <= 1.0 ? 10 : DesignTokens.scaledDimension(10)
        let compactGap: CGFloat = scale <= 1.0 ? 8 : DesignTokens.scaledDimension(8)

        let titleH = scale <= 1.0 ? CGFloat(22) : max(DesignTokens.scaledDimension(22), fontLineHeight(titleLabel.font) + 4)
        let reasonH = scale <= 1.0 ? CGFloat(18) : max(DesignTokens.scaledDimension(18), fontLineHeight(reasonLabel.font) + 4)
        let previewH = scale <= 1.0 ? CGFloat(84) : max(DesignTokens.scaledDimension(84), titleH + reasonH + 28)

        let colorLabelH = scale <= 1.0 ? CGFloat(24) : max(DesignTokens.minPointerTarget, fontLineHeight(colorRowLabel.font) + 6)
        let colorRowH = max(DesignTokens.minPointerTarget, scale <= 1.0 ? CGFloat(28) : max(DesignTokens.scaledDimension(28), colorLabelH))
        let colorLabelW =
            scale <= 1.0
            ? CGFloat(92)
            : max(DesignTokens.scaledDimension(92), ceil(colorRowLabel.intrinsicContentSize.width) + 8)

        let searchH = scale <= 1.0 ? CGFloat(28) : max(DesignTokens.scaledDimension(28), ceil(searchField.intrinsicContentSize.height))
        let categoryH = scale <= 1.0 ? CGFloat(26) : max(DesignTokens.scaledDimension(26), ceil(categoryPill.intrinsicContentSize.height))
        let footerH =
            scale <= 1.0
            ? CGFloat(30)
            : max(
                DesignTokens.scaledDimension(30),
                ceil(
                    max(
                        automaticButton.intrinsicContentSize.height,
                        max(cancelButton.intrinsicContentSize.height, applyButton.intrinsicContentSize.height)
                    )
                ) + 4
            )

        let autoW = max(DesignTokens.scaledDimension(96), ceil(automaticButton.intrinsicContentSize.width))
        let applyW = max(DesignTokens.scaledDimension(78), ceil(applyButton.intrinsicContentSize.width))
        let cancelW = max(DesignTokens.scaledDimension(74), ceil(cancelButton.intrinsicContentSize.width))

        let minGridH: CGFloat = scale <= 1.0 ? 120 : max(120, DesignTokens.scaledDimension(120))
        let requiredW = max(
            scale <= 1.0 ? CGFloat(486) : DesignTokens.scaledDimension(486),
            pad * 2 + autoW + cancelW + applyW + 24,
            pad * 2 + colorLabelW + 8 + colorRowView.requiredMinimumWidth
        )
        let requiredH = max(
            scale <= 1.0 ? CGFloat(468) : DesignTokens.scaledDimension(468),
            pad + previewH + sectionGap + colorRowH + sectionGap + searchH + compactGap + categoryH + sectionGap + minGridH + 12 + footerH + pad
        )
        let targetSize = NSSize(width: ceil(requiredW), height: ceil(requiredH))
        if abs(contentView.bounds.width - targetSize.width) > 0.5 || abs(contentView.bounds.height - targetSize.height) > 0.5 {
            win.setContentSize(targetSize)
        }

        let contentW = contentView.bounds.width - pad * 2
        var topY = contentView.bounds.height - pad

        // 1. Live preview header card
        topY -= previewH
        previewCard.frame = NSRect(x: pad, y: topY, width: contentW, height: previewH)

        let previewIconSize: CGFloat = 64
        let previewIconY = floor((previewH - previewIconSize) / 2)
        previewTileImageView.frame = NSRect(x: 14, y: previewIconY, width: previewIconSize, height: previewIconSize)

        let textX: CGFloat = 90
        let textW = max(120, contentW - textX - 14)
        if scale <= 1.0 {
            titleLabel.frame = NSRect(x: textX, y: 44, width: textW, height: titleH)
            reasonLabel.frame = NSRect(x: textX, y: 20, width: textW, height: reasonH)
        } else {
            let textStackH = titleH + 4 + reasonH
            let reasonY = floor((previewH - textStackH) / 2)
            reasonLabel.frame = NSRect(x: textX, y: reasonY, width: textW, height: reasonH)
            titleLabel.frame = NSRect(x: textX, y: reasonY + reasonH + 4, width: textW, height: titleH)
        }

        // 2. Inline Folder Color selector row
        topY -= (sectionGap + colorRowH)
        let labelOffsetY = floor((colorRowH - colorLabelH) / 2)
        colorRowLabel.frame = NSRect(x: pad, y: topY + labelOffsetY, width: colorLabelW, height: colorLabelH)
        let colorStripX = pad + colorLabelW + 4
        colorRowView.frame = NSRect(x: colorStripX, y: topY, width: max(colorRowView.requiredMinimumWidth, contentW - colorLabelW - 4), height: colorRowH)

        // 3. Search field
        topY -= (sectionGap + searchH)
        searchField.frame = NSRect(x: pad, y: topY, width: contentW, height: searchH)

        // 4. Category filter segmented pill
        topY -= (compactGap + categoryH)
        categoryPill.frame = NSRect(x: pad, y: topY, width: contentW, height: categoryH)

        // 5. Footer buttons
        let footerY: CGFloat = pad
        automaticButton.frame = NSRect(x: pad, y: footerY, width: autoW, height: footerH)
        applyButton.frame = NSRect(x: pad + contentW - applyW, y: footerY, width: applyW, height: footerH)
        cancelButton.frame = NSRect(x: applyButton.frame.minX - 8 - cancelW, y: footerY, width: cancelW, height: footerH)

        // 6. Scrollable symbol grid
        let gridBottom = footerY + footerH + 12
        let gridTop = topY - sectionGap
        let gridH = max(minGridH, gridTop - gridBottom)
        gridContainer.frame = NSRect(x: pad, y: gridBottom, width: contentW, height: gridH)
        scrollView.frame = gridContainer.bounds.insetBy(dx: 1, dy: 1)

        let emptyH = scale <= 1.0 ? CGFloat(24) : max(DesignTokens.scaledDimension(24), fontLineHeight(emptyLabel.font) + 6)
        emptyLabel.frame = NSRect(x: 16, y: floor((gridH - emptyH) / 2), width: max(80, contentW - 32), height: emptyH)
    }

    private func layoutTileGrid() {
        let innerW = max(200, scrollView.bounds.width - 16)
        let gap: CGFloat = 6
        let inset: CGFloat = 8
        let scaledMinTile =
            DesignTokens.activeTextScale <= 1.0
            ? DesignTokens.minPointerTarget
            : DesignTokens.scaledDimension(32)
        let minTileSize = max(DesignTokens.minPointerTarget, scaledMinTile)
        let maxFittingCols = max(1, Int(floor((innerW - inset * 2 + gap) / (minTileSize + gap))))
        let cols = max(1, min(8, maxFittingCols))
        gridColumnCount = cols

        let rawTileSize = floor((innerW - inset * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols))
        let tileSize = max(DesignTokens.minPointerTarget, rawTileSize)
        let rows = max(1, Int(ceil(Double(tileViews.count) / Double(cols))))
        let docH = max(scrollView.bounds.height, inset * 2 + CGFloat(rows) * tileSize + CGFloat(max(0, rows - 1)) * gap)
        gridDocumentView.frame = NSRect(x: 0, y: 0, width: scrollView.bounds.width, height: docH)

        for (idx, tile) in tileViews.enumerated() {
            let row = idx / cols
            let col = idx % cols
            let x = inset + CGFloat(col) * (tileSize + gap)
            let y = inset + CGFloat(row) * (tileSize + gap)
            tile.frame = NSRect(x: x, y: y, width: tileSize, height: tileSize)
            tile.needsDisplay = true
        }
    }

    private func refreshFilteredGrid(announce: Bool) {
        let hadFocusInGrid = tileViews.contains { $0 === window?.firstResponder }

        filteredOptions = FolderSymbolCatalog.filtered(category: activeCategory, query: searchQuery)
        for view in tileViews {
            view.removeFromSuperview()
        }
        tileViews.removeAll()

        emptyLabel.isHidden = !filteredOptions.isEmpty

        for (idx, option) in filteredOptions.enumerated() {
            let tile = FolderSymbolTileView(frame: .zero, option: option)
            tile.isSelectedTile = (option.symbolName == selectedSymbolName)
            tile.onHoverChanged = { [weak self] hovered in
                guard let self else { return }
                if hovered {
                    self.setHoveredSymbol(option.symbolName)
                } else if self.hoveredSymbolName == option.symbolName {
                    self.setHoveredSymbol(nil)
                }
            }
            tile.onClick = { [weak self] isDoubleClick in
                guard let self else { return }
                self.selectSymbol(option.symbolName)
                if isDoubleClick {
                    self.applyAction()
                }
            }
            tile.onNavigate = { [weak self] direction in
                self?.navigateSymbolGrid(from: idx, direction: direction) ?? false
            }
            gridDocumentView.addSubview(tile)
            tileViews.append(tile)
        }

        layoutTileGrid()
        rebuildKeyViewLoop()

        if hadFocusInGrid {
            if let targetTile = tileViews.first(where: { $0.symbolName == selectedSymbolName }) ?? tileViews.first {
                window?.makeFirstResponder(targetTile)
                targetTile.scrollToVisible(targetTile.bounds.insetBy(dx: -4, dy: -4))
            } else {
                window?.makeFirstResponder(searchField.textField)
            }
        }

        if announce {
            announceFilterResults()
        }
    }

    private func navigateSymbolGrid(from index: Int, direction: FolderSymbolTileView.NavigationDirection) -> Bool {
        guard !tileViews.isEmpty, tileViews.indices.contains(index) else { return false }
        let cols = max(1, gridColumnCount)
        let targetIndex: Int
        switch direction {
        case .left:
            targetIndex = max(0, index - 1)
        case .right:
            targetIndex = min(tileViews.count - 1, index + 1)
        case .up:
            targetIndex = index - cols >= 0 ? index - cols : index
        case .down:
            targetIndex = index + cols < tileViews.count ? index + cols : index
        case .home:
            targetIndex = 0
        case .end:
            targetIndex = tileViews.count - 1
        }

        let targetTile = tileViews[targetIndex]
        if targetIndex != index {
            _ = window?.makeFirstResponder(targetTile)
        }
        targetTile.scrollToVisible(targetTile.bounds.insetBy(dx: -4, dy: -4))
        return true
    }

    private func announceFilterResults() {
        let message: String
        if filteredOptions.isEmpty {
            message = GotooL10n.text("folderPicker.noMatchingSymbols", defaultValue: "No matching symbols")
        } else {
            message = String(
                format: GotooL10n.text("folderPicker.matchingSymbolsCount", defaultValue: "%lld matching symbols"),
                Int64(filteredOptions.count)
            )
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .quickFilter,
            element: window ?? gridContainer
        )
    }

    private func updatePreviewTile() {
        let isDark = AppState.shared.resolvedTheme.isDark
        previewTileImageView.image = ThumbnailService.renderFolderIcon(
            size: 64,
            appearance: livePreviewAppearance,
            isDark: isDark
        )
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        window?.backgroundColor = theme.windowBackground

        previewCard.backgroundColor = theme.surfaceRaised
        previewCard.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        previewCard.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        titleLabel.textColor = theme.inkPrimary
        reasonLabel.textColor = theme.inkSecondary
        colorRowLabel.textColor = theme.inkSecondary

        gridContainer.backgroundColor = theme.surfaceRaised
        gridContainer.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        gridContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        emptyLabel.textColor = theme.inkTertiary

        searchField.applyTheme()
        categoryPill.applyTheme()
        colorRowView.needsDisplay = true
        for tile in tileViews {
            tile.needsDisplay = true
        }
        automaticButton.needsDisplay = true
        cancelButton.needsDisplay = true
        applyButton.needsDisplay = true
        applyTextScale()
        updatePreviewTile()
    }
}

/// Interactive SF Symbol grid tile with optical centering, hover tracking, keyboard navigation, and VoiceOver semantics.
@MainActor
internal final class FolderSymbolTileView: GotooFocusableView {
    internal enum NavigationDirection: Equatable, Sendable {
        case left
        case right
        case up
        case down
        case home
        case end
    }

    let option: FolderSymbolOption
    var symbolName: String { option.symbolName }
    var accessibleTitle: String { option.localizedDisplayName }
    var onHoverChanged: ((Bool) -> Void)?
    var onClick: ((Bool) -> Void)?
    var onNavigate: ((NavigationDirection) -> Bool)?

    var isSelectedTile: Bool = false {
        didSet {
            if isSelectedTile != oldValue {
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    private var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
                onHoverChanged?(isHovered)
            }
        }
    }

    private var trackingAreaRef: NSTrackingArea?

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 1, dy: 1) }

    init(frame frameRect: NSRect, option: FolderSymbolOption) {
        self.option = option
        super.init(frame: frameRect)
        toolTip = option.localizedDisplayName
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            scrollToVisible(bounds.insetBy(dx: -4, dy: -4))
        }
        return accepted
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty {
            let direction: NavigationDirection?
            switch event.keyCode {
            case 123: direction = .left
            case 124: direction = .right
            case 125: direction = .down
            case 126: direction = .up
            case 115: direction = .home
            case 119: direction = .end
            default: direction = nil
            }
            if let direction, onNavigate?(direction) == true {
                return
            }
        }
        super.keyDown(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onClick?(event.clickCount >= 2)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { accessibleTitle }
    override func accessibilityValue() -> Any? { isSelectedTile ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isSelectedTile }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        if isSelectedTile {
            theme.accentSoft.setFill()
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = 1.25
            path.stroke()
        } else if isHovered {
            theme.controlBg.setFill()
            path.fill()
            (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).setStroke()
            path.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            path.stroke()
        } else if theme.isIncreasedContrast {
            theme.strokeStrong.setStroke()
            path.lineWidth = DesignTokens.strokeRegular
            path.stroke()
        }

        let tint = isSelectedTile ? theme.accent : (isHovered ? theme.inkPrimary : theme.inkSecondary)
        let pointSize: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 16 : min(24, DesignTokens.scaledDimension(16))
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: pointSize,
            weight: isSelectedTile ? .semibold : .medium,
            tint: tint,
            in: bounds,
            accessibilityDescription: accessibleTitle,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: isFlipped
        )

        drawKeyboardFocusRingIfNeeded()
    }
}

/// Horizontal row of clickable and keyboard-accessible folder color dots reusing `LocationColorPalette.options` plus a default/clear dot.
@MainActor
internal final class FolderColorDotStripView: GotooFocusableView {
    internal struct ColorOption: Equatable, Sendable {
        let name: String
        let hex: String?
    }

    var selectedHex: String? {
        didSet {
            if selectedHex?.caseInsensitiveCompare(oldValue ?? "") != .orderedSame || (selectedHex == nil) != (oldValue == nil) {
                focusedIndex = selectedIndex
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }
    var onSelectHex: ((String?) -> Void)?

    internal private(set) var focusedIndex: Int = 0

    private var hoveredIndex: Int? {
        didSet {
            if hoveredIndex != oldValue {
                needsDisplay = true
            }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    internal var colorOptions: [ColorOption] {
        [
            ColorOption(
                name: GotooL10n.text("folderPicker.color.default", defaultValue: "Default"),
                hex: nil
            )
        ] + LocationColorPalette.options.map { ColorOption(name: $0.name, hex: $0.hex) }
    }

    internal var selectedIndex: Int {
        guard let selectedHex else { return 0 }
        return colorOptions.firstIndex { opt in
            guard let hex = opt.hex else { return false }
            return hex.caseInsensitiveCompare(selectedHex) == .orderedSame
        } ?? 0
    }

    internal var requiredMinimumWidth: CGFloat {
        let count = colorOptions.count
        guard count > 0 else { return DesignTokens.minPointerTarget }
        return 3 + CGFloat(count) * 26
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    internal func dotRect(at index: Int) -> NSRect {
        let dotDiameter: CGFloat = 18
        let spacing: CGFloat = 8
        let x = 3 + CGFloat(index) * (dotDiameter + spacing)
        let y = round(((bounds.height - dotDiameter) / 2) * 2) / 2
        return NSRect(x: x, y: y, width: dotDiameter, height: dotDiameter)
    }

    internal func hitRect(at index: Int) -> NSRect {
        let dot = dotRect(at: index)
        let target = max(DesignTokens.minPointerTarget, dot.width + 6)
        return NSRect(
            x: dot.midX - target / 2,
            y: dot.midY - target / 2,
            width: target,
            height: target
        )
    }

    private func index(at point: NSPoint) -> Int? {
        for idx in 0..<colorOptions.count {
            if hitRect(at: idx).contains(point) {
                return idx
            }
        }
        return nil
    }

    private func selectOption(at index: Int, notify: Bool) {
        let options = colorOptions
        guard options.indices.contains(index) else { return }
        focusedIndex = index
        let chosen = options[index].hex
        selectedHex = chosen
        needsDisplay = true
        if notify {
            onSelectHex?(chosen)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            focusedIndex = selectedIndex
            needsDisplay = true
        }
        return accepted
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard colorOptions.indices.contains(focusedIndex) else { return false }
        selectOption(at: focusedIndex, notify: true)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let options = colorOptions
        if mods.isEmpty && !options.isEmpty {
            switch event.keyCode {
            case 123:  // Left arrow
                selectOption(at: max(0, focusedIndex - 1), notify: true)
                return
            case 124:  // Right arrow
                selectOption(at: min(options.count - 1, focusedIndex + 1), notify: true)
                return
            case 115:  // Home
                selectOption(at: 0, notify: true)
                return
            case 119:  // End
                selectOption(at: options.count - 1, notify: true)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoveredIndex = index(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = index(at: pt) else { return }
        selectOption(at: idx, notify: true)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func accessibilityValue() -> Any? {
        colorOptions[safe: selectedIndex]?.name
    }

    override func accessibilityChildren() -> [Any]? {
        colorOptions.enumerated().map { idx, option in
            GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                localFrame: { [weak self] in self?.hitRect(at: idx) ?? .zero },
                label: { option.name },
                value: { [weak self] in (self?.selectedIndex == idx) ? 1 : 0 },
                isSelected: { [weak self] in self?.selectedIndex == idx },
                onPress: { [weak self] in
                    guard let self, self.colorOptions.indices.contains(idx) else { return false }
                    self.selectOption(at: idx, notify: true)
                    return true
                }
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let options = colorOptions
        for (idx, option) in options.enumerated() {
            let rect = dotRect(at: idx)
            let isSelected = (idx == selectedIndex)
            let isHovered = (hoveredIndex == idx)

            if isSelected || isHovered {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -1.5, dy: -1.5))
                ring.lineWidth = isSelected ? 1.5 : 1.0
                (isSelected ? theme.accent : theme.inkTertiary).setStroke()
                ring.stroke()
            }

            let circleRect = rect.insetBy(dx: 2, dy: 2)
            let circle = NSBezierPath(ovalIn: circleRect)
            if let hex = option.hex, let color = LocationColorPalette.nsColor(fromHex: hex) {
                color.setFill()
                circle.fill()
            } else {
                // Default / clear folder color dot with subtle diagonal slash
                theme.controlBg.setFill()
                circle.fill()
                theme.inkTertiary.setStroke()
                circle.lineWidth = DesignTokens.strokeHairline
                circle.stroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: circleRect.minX + 3, y: circleRect.minY + 3))
                slash.line(to: NSPoint(x: circleRect.maxX - 3, y: circleRect.maxY - 3))
                slash.lineWidth = 1.0
                slash.stroke()
            }

            if isKeyboardFocused && idx == focusedIndex {
                let focusRect = rect.insetBy(dx: -2.5, dy: -2.5)
                Self.drawFocusRing(in: focusRect, cornerRadius: focusRect.height / 2)
            }
        }
    }
}

/// Inline menu item view displaying a "Folder Color" heading and clickable `LocationColorPalette.options` dots.
@MainActor
internal final class FolderColorMenuRowView: NSView {
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let dotStrip = FolderColorDotStripView(frame: .zero)

    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var dotStripForTesting: FolderColorDotStripView { dotStrip }

    var onSelectHex: ((String?) -> Void)? {
        didSet { dotStrip.onSelectHex = onSelectHex }
    }

    init(frame frameRect: NSRect, selectedHex: String?) {
        super.init(frame: frameRect)
        let theme = AppState.shared.resolvedTheme
        titleLabel.stringValue = GotooL10n.text("contextMenu.folderColor", defaultValue: "Folder Color")
        titleLabel.font = DesignTokens.fontMicro(11)
        titleLabel.textColor = theme.inkSecondary
        titleLabel.frame = NSRect(x: 14, y: frameRect.height - 20, width: frameRect.width - 28, height: 16)
        addSubview(titleLabel)

        dotStrip.selectedHex = selectedHex
        dotStrip.frame = NSRect(x: 12, y: 4, width: frameRect.width - 24, height: max(DesignTokens.minPointerTarget, 24))
        GotooAccessibilityHelpers.associateLabel(titleLabel, with: dotStrip)
        addSubview(dotStrip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
