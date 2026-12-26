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
public final class FolderSymbolPickerSheetController: GotooAccessibleWindowController, GotooThemeable {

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

    private var didFinish = false
    private var filteredOptions: [FolderSymbolOption] = FolderSymbolCatalog.options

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
    internal var automaticButtonForTesting: GotooPillButton { automaticButton }
    internal var applyButtonForTesting: GotooPillButton { applyButton }
    internal var cancelButtonForTesting: GotooPillButton { cancelButton }
    internal var categoryPillForTesting: GotooSegmentedPill { categoryPill }
    internal var searchFieldForTesting: GotooCapsuleSearchField { searchField }
    internal var previewHeaderViewForTesting: NSView { previewCard }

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
        applyTheme()
        refreshFilteredGrid()
        updatePreviewTile()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

    public func setCategory(_ category: FolderSymbolCategory) {
        activeCategory = category
        if let idx = FolderSymbolCategory.allCases.firstIndex(of: category) {
            categoryPill.selectedIndex = idx
        }
        refreshFilteredGrid()
    }

    public func setSearchQuery(_ query: String) {
        searchQuery = query
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        refreshFilteredGrid()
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

    // MARK: - UI Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        let pad: CGFloat = 16
        let contentW = contentView.bounds.width - pad * 2
        var topY = contentView.bounds.height - pad

        // 1. Live preview header card
        let previewH: CGFloat = 84
        topY -= previewH
        previewCard.frame = NSRect(x: pad, y: topY, width: contentW, height: previewH)
        previewCard.cornerRadius = DesignTokens.radiusPanel
        previewCard.borderWidth = DesignTokens.strokeHairline
        contentView.addSubview(previewCard)

        previewTileImageView.imageScaling = .scaleProportionallyUpOrDown
        previewTileImageView.frame = NSRect(x: 14, y: 10, width: 64, height: 64)
        previewCard.addSubview(previewTileImageView)

        let textX: CGFloat = 90
        let textW = max(120, contentW - textX - 14)
        titleLabel.frame = NSRect(x: textX, y: 44, width: textW, height: 22)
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

        reasonLabel.frame = NSRect(x: textX, y: 20, width: textW, height: 18)
        reasonLabel.font = DesignTokens.fontSmall(11.5)
        reasonLabel.stringValue = primaryAppearance.automaticReasonDescription
        previewCard.addSubview(reasonLabel)

        // 2. Inline Folder Color selector row
        topY -= 38
        colorRowLabel.frame = NSRect(x: pad, y: topY + 2, width: 92, height: 24)
        colorRowLabel.font = DesignTokens.fontSmall(12)
        colorRowLabel.stringValue = GotooL10n.text("folderPicker.folderColor", defaultValue: "Folder Color")
        contentView.addSubview(colorRowLabel)

        colorRowView.frame = NSRect(x: pad + 96, y: topY, width: contentW - 96, height: 28)
        colorRowView.selectedHex = selectedColorHex
        colorRowView.onSelectHex = { [weak self] hex in
            self?.selectColorHex(hex)
        }
        contentView.addSubview(colorRowView)

        // 3. Search field
        topY -= 38
        searchField.frame = NSRect(x: pad, y: topY, width: contentW, height: 28)
        searchField.placeholderString = GotooL10n.text("folderPicker.searchPlaceholder", defaultValue: "Search symbols…")
        searchField.onTextChanged = { [weak self] text in
            self?.searchQuery = text
            self?.refreshFilteredGrid()
        }
        contentView.addSubview(searchField)

        // 4. Category filter segmented pill
        topY -= 34
        categoryPill.frame = NSRect(x: pad, y: topY, width: contentW, height: 26)
        categoryPill.configure(
            items: FolderSymbolCategory.allCases.map { category in
                GotooSegmentedPill.Item(title: category.localizedTitle, tooltip: category.localizedTitle)
            }
        )
        categoryPill.selectedIndex = 0
        categoryPill.onSelect = { [weak self] index in
            guard let self, index >= 0, index < FolderSymbolCategory.allCases.count else { return }
            self.activeCategory = FolderSymbolCategory.allCases[index]
            self.refreshFilteredGrid()
        }
        contentView.addSubview(categoryPill)

        // 5. Footer buttons
        let footerH: CGFloat = 30
        let footerY: CGFloat = pad
        automaticButton.target = self
        automaticButton.action = #selector(automaticAction)
        let autoW = max(96, ceil(automaticButton.intrinsicContentSize.width))
        automaticButton.frame = NSRect(x: pad, y: footerY, width: autoW, height: footerH)
        contentView.addSubview(automaticButton)

        applyButton.target = self
        applyButton.action = #selector(applyAction)
        let applyW = max(78, ceil(applyButton.intrinsicContentSize.width))
        applyButton.frame = NSRect(x: pad + contentW - applyW, y: footerY, width: applyW, height: footerH)
        contentView.addSubview(applyButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        let cancelW = max(74, ceil(cancelButton.intrinsicContentSize.width))
        cancelButton.frame = NSRect(x: applyButton.frame.minX - 8 - cancelW, y: footerY, width: cancelW, height: footerH)
        contentView.addSubview(cancelButton)

        // 6. Scrollable symbol grid
        let gridBottom = footerY + footerH + 12
        let gridTop = topY - 10
        let gridH = max(120, gridTop - gridBottom)
        gridContainer.frame = NSRect(x: pad, y: gridBottom, width: contentW, height: gridH)
        gridContainer.cornerRadius = DesignTokens.radiusPanel
        gridContainer.borderWidth = DesignTokens.strokeHairline
        contentView.addSubview(gridContainer)

        scrollView.frame = gridContainer.bounds.insetBy(dx: 1, dy: 1)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = gridDocumentView
        gridContainer.addSubview(scrollView)

        emptyLabel.frame = NSRect(x: 16, y: (gridH - 24) / 2, width: contentW - 32, height: 24)
        emptyLabel.font = DesignTokens.fontSmall(12)
        emptyLabel.stringValue = GotooL10n.text("folderPicker.noMatchingSymbols", defaultValue: "No matching symbols")
        emptyLabel.isHidden = true
        gridContainer.addSubview(emptyLabel)
    }

    private func refreshFilteredGrid() {
        filteredOptions = FolderSymbolCatalog.filtered(category: activeCategory, query: searchQuery)
        for view in tileViews {
            view.removeFromSuperview()
        }
        tileViews.removeAll()

        emptyLabel.isHidden = !filteredOptions.isEmpty
        let innerW = max(200, scrollView.bounds.width - 16)
        let cols = 8
        let gap: CGFloat = 6
        let inset: CGFloat = 8
        let tileSize = floor((innerW - inset * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols))
        let rows = max(1, Int(ceil(Double(filteredOptions.count) / Double(cols))))
        let docH = max(scrollView.bounds.height, inset * 2 + CGFloat(rows) * tileSize + CGFloat(max(0, rows - 1)) * gap)
        gridDocumentView.frame = NSRect(x: 0, y: 0, width: scrollView.bounds.width, height: docH)

        for (idx, option) in filteredOptions.enumerated() {
            let row = idx / cols
            let col = idx % cols
            let x = inset + CGFloat(col) * (tileSize + gap)
            let y = inset + CGFloat(row) * (tileSize + gap)
            let tile = FolderSymbolTileView(frame: NSRect(x: x, y: y, width: tileSize, height: tileSize), symbolName: option.symbolName)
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
            gridDocumentView.addSubview(tile)
            tileViews.append(tile)
        }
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
        updatePreviewTile()
    }
}

/// Interactive SF Symbol grid tile with optical centering and hover tracking.
@MainActor
private final class FolderSymbolTileView: NSView {
    let symbolName: String
    var onHoverChanged: ((Bool) -> Void)?
    var onClick: ((Bool) -> Void)?

    var isSelectedTile: Bool = false {
        didSet {
            if isSelectedTile != oldValue {
                needsDisplay = true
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

    init(frame frameRect: NSRect, symbolName: String) {
        self.symbolName = symbolName
        super.init(frame: frameRect)
        toolTip = symbolName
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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(event.clickCount >= 2)
    }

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
            theme.hairline.setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        }

        let tint = isSelectedTile ? theme.accent : (isHovered ? theme.inkPrimary : theme.inkSecondary)
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: 16,
            weight: isSelectedTile ? .semibold : .medium,
            tint: tint,
            in: bounds,
            accessibilityDescription: symbolName,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: isFlipped
        )
    }
}

/// Horizontal row of clickable folder color dots reusing `LocationColorPalette.options` plus a default/clear dot.
@MainActor
internal final class FolderColorDotStripView: NSView {
    var selectedHex: String? {
        didSet { needsDisplay = true }
    }
    var onSelectHex: ((String?) -> Void)?

    private var hoveredIndex: Int? {
        didSet {
            if hoveredIndex != oldValue {
                needsDisplay = true
            }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    private var dotHexes: [String?] {
        [nil] + LocationColorPalette.options.map(\.hex)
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

    private func dotRect(at index: Int) -> NSRect {
        let dotDiameter: CGFloat = 18
        let spacing: CGFloat = 8
        let x = 2 + CGFloat(index) * (dotDiameter + spacing)
        let y = round(((bounds.height - dotDiameter) / 2) * 2) / 2
        return NSRect(x: x, y: y, width: dotDiameter, height: dotDiameter)
    }

    private func index(at point: NSPoint) -> Int? {
        for idx in 0..<dotHexes.count {
            if dotRect(at: idx).insetBy(dx: -3, dy: -3).contains(point) {
                return idx
            }
        }
        return nil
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
        let chosen = dotHexes[idx]
        selectedHex = chosen
        onSelectHex?(chosen)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        for (idx, hex) in dotHexes.enumerated() {
            let rect = dotRect(at: idx)
            let isSelected: Bool =
                if let hex, let selectedHex {
                    hex.caseInsensitiveCompare(selectedHex) == .orderedSame
                } else {
                    hex == nil && selectedHex == nil
                }
            let isHovered = (hoveredIndex == idx)

            if isSelected || isHovered {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -1.5, dy: -1.5))
                ring.lineWidth = isSelected ? 1.5 : 1.0
                (isSelected ? theme.accent : theme.inkTertiary).setStroke()
                ring.stroke()
            }

            let circleRect = rect.insetBy(dx: 2, dy: 2)
            let circle = NSBezierPath(ovalIn: circleRect)
            if let hex, let color = LocationColorPalette.nsColor(fromHex: hex) {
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
        }
    }
}

/// Inline menu item view displaying a "Folder Color" heading and clickable `LocationColorPalette.options` dots.
@MainActor
internal final class FolderColorMenuRowView: NSView {
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let dotStrip = FolderColorDotStripView(frame: .zero)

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
        dotStrip.frame = NSRect(x: 12, y: 4, width: frameRect.width - 24, height: 24)
        addSubview(dotStrip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
