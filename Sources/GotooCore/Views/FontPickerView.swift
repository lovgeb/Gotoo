import AppKit

public enum FontPickerMode: Sendable {
    case ui
    case terminal
}

// MARK: - 字体选择器按钮（与 GotooPopUpButton 统一视觉与光学居中规范）

@MainActor
public final class GotooFontPickerButton: NSView, TextScaleResponsive {

    public let mode: FontPickerMode
    public var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }
    public var selectedFamily: String = "" {
        didSet {
            let trimmed = selectedFamily.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != selectedFamily {
                selectedFamily = trimmed
                return
            }
            if oldValue != selectedFamily {
                needsDisplay = true
            }
        }
    }
    public var onSelectFont: ((String) -> Void)?

    private var isHovered = false
    private var isPressed = false
    private var showsKeyboardFocusRing = false
    private var activePopover: FontPickerPopoverController?

    public init(mode: FontPickerMode, selectedFamily: String = "", frame: NSRect = .zero) {
        self.mode = mode
        self.selectedFamily = selectedFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        super.init(frame: frame)
        wantsLayer = true
        toolTip = GotooL10n.text("fontPicker.button.tooltip", defaultValue: "Choose an installed system font (Space / ↵ to open)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        let font = resolvedLabelFont()
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 26
            : max(DesignTokens.scaledDimension(26), lineH + 10)
        return NSSize(width: 220, height: h)
    }

    public func applyTheme() {
        invalidateIntrinsicContentSize()
        activePopover?.applyTheme()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTextScale() {
        invalidateIntrinsicContentSize()
        activePopover?.applyTextScale()
        needsLayout = true
        needsDisplay = true
    }

    internal func resolvedLabelFont() -> NSFont {
        if selectedFamily.isEmpty || !SystemFontCatalog.isFamilyInstalled(selectedFamily) {
            return DesignTokens.fontSmall(12)
        }
        return SystemFontCatalog.resolveFont(
            familyName: selectedFamily,
            size: 12 * DesignTokens.activeTextScale,
            weight: .regular,
            monospacedFallback: mode == .terminal
        )
    }

    public func closePopover() {
        activePopover?.closePopover()
        activePopover = nil
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            closePopover()
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override var acceptsFirstResponder: Bool {
        isEnabled && !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override var canBecomeKeyView: Bool {
        isEnabled && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override func becomeFirstResponder() -> Bool {
        showsKeyboardFocusRing = !isCurrentEventMouseClick()
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    public override func keyDown(with event: NSEvent) {
        if isEnabled && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 125) {
            togglePopover()
            return
        }
        super.keyDown(with: event)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    public override func accessibilityLabel() -> String? {
        mode == .terminal
            ? GotooL10n.text("fontPicker.mode.terminal", defaultValue: "Terminal Font")
            : GotooL10n.text("fontPicker.mode.ui", defaultValue: "Interface Font")
    }
    public override func accessibilityValue() -> Any? {
        SystemFontCatalog.displayTitle(for: selectedFamily, isTerminal: mode == .terminal)
    }
    public override func isAccessibilityEnabled() -> Bool { isEnabled }
    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        togglePopover()
        return true
    }

    public override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        guard isEnabled else { return }
        togglePopover()
    }

    public func togglePopover() {
        if let pop = activePopover, pop.isShown {
            pop.closePopover(reason: .userKeyboard)
            activePopover = nil
            isPressed = false
            needsDisplay = true
            return
        }
        let pop = FontPickerPopoverController(mode: mode, selectedFamily: selectedFamily)
        pop.onSelectFont = { [weak self] picked in
            guard let self else { return }
            self.selectedFamily = picked
            self.onSelectFont?(picked)
        }
        pop.onClosed = { [weak self] in
            guard let self else { return }
            self.isPressed = false
            self.activePopover = nil
            self.needsDisplay = true
        }
        activePopover = pop
        isPressed = true
        needsDisplay = true
        pop.present(from: self)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let isFocused = showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self
        let rect = bounds.insetBy(dx: isFocused ? 1.0 : 0.5, dy: isFocused ? 1.0 : 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        let bg = isPressed ? theme.controlPressed : (isHovered ? theme.controlHover : theme.controlBg)
        bg.setFill()
        path.fill()

        if isFocused {
            theme.accent.setStroke()
            path.lineWidth = 1.5
        } else {
            theme.hairline.scalingAlpha(by: isHovered ? 1.0 : 0.8).setStroke()
            path.lineWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        }
        path.stroke()

        let scale = GotooTextMetrics.resolvedBackingScale(fallback: window?.backingScaleFactor ?? 2.0)
        let title = SystemFontCatalog.displayTitle(for: selectedFamily, isTerminal: mode == .terminal)
        let labelFont = resolvedLabelFont()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: theme.inkPrimary,
        ]
        let chevronPointSize = min(16, DesignTokens.scaledDimension(10))
        let chevronWidth = max(14, DesignTokens.scaledDimension(14))
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            title,
            attributes: attrs,
            in: NSRect(x: 10, y: 0, width: max(20, bounds.width - chevronWidth - 18), height: bounds.height),
            isFlipped: false,
            backingScale: scale,
            centerByInkContent: true
        )

        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.up.chevron.down",
            pointSize: chevronPointSize,
            weight: .medium,
            tint: theme.inkSecondary,
            in: NSRect(x: bounds.width - chevronWidth - 8, y: textMidY - bounds.height / 2, width: chevronWidth, height: bounds.height),
            backingScale: scale,
            isFlipped: false
        )
    }
}

// MARK: - 可搜索系统字体弹出面板

@MainActor
public final class FontPickerPopoverController: NSViewController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
    GotooThemeable, TextScaleResponsive
{

    public var onSelectFont: ((String) -> Void)?
    public var onClosed: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public let mode: FontPickerMode
    public private(set) var selectedFamily: String
    public private(set) var monospaceOnly: Bool

    private let panelHost = FloatingPopoverPanelHost()
    private weak var anchorView: NSView?

    private let basePanelWidth: CGFloat = 320
    private let basePanelHeight: CGFloat = 368

    private let searchField = GotooCapsuleSearchField(frame: .zero)
    private let filterPill = GotooSegmentedPill(titles: [
        GotooL10n.text("fontPicker.filter.monospace", defaultValue: "Monospace"),
        GotooL10n.text("fontPicker.filter.all", defaultValue: "All Fonts"),
    ])
    private let countLabel = NSTextField(labelWithString: "")
    private let topHairline = HairlineView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let tableView = GotooAccessibleTableView(frame: .zero)
    private let emptyLabel = NSTextField(
        labelWithString: GotooL10n.text("fontPicker.announce.empty", defaultValue: "No matching system fonts found")
    )
    private let bottomHairline = HairlineView(frame: .zero)
    private let footerHintsLabel = NSTextField(
        labelWithString: GotooL10n.text("fontPicker.footer.hints", defaultValue: "↑↓ Select · ↵ Apply · ⌘⌫ Reset · Esc Close")
    )

    private var allOptions: [SystemFontOption] = []
    private var filteredOptions: [SystemFontOption] = []
    private var currentQuery: String = ""
    private var highlightedIndex: Int = 0

    public var isShown: Bool { panelHost.isShown }
    public var panelForTesting: NSPanel? { panelHost.panel }
    public var filteredOptionsForTesting: [SystemFontOption] { filteredOptions }
    public var highlightedIndexForTesting: Int { highlightedIndex }
    internal var filterPillForTesting: GotooSegmentedPill { filterPill }
    internal var countLabelForTesting: NSTextField { countLabel }
    internal var tableViewForTesting: NSTableView { tableView }

    public init(mode: FontPickerMode, selectedFamily: String = "") {
        self.mode = mode
        let trimmed = selectedFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        self.selectedFamily = trimmed
        if mode == .terminal {
            if trimmed.isEmpty {
                self.monospaceOnly = true
            } else {
                let monoList = SystemFontCatalog.terminalFontOptions(monospaceOnly: true)
                self.monospaceOnly = monoList.contains { $0.familyName.caseInsensitiveCompare(trimmed) == .orderedSame }
            }
        } else {
            self.monospaceOnly = false
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let initialSize = effectivePanelSize()
        let surface = FloatingPopoverSurfaceView(frame: NSRect(origin: .zero, size: initialSize))
        surface.onDidLayout = { [weak self] in
            self?.layoutContent()
        }
        view = surface
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        registerForThemeUpdates()
        reloadOptions(forceRefresh: true, announce: false)
        applyTheme()
    }

    private func setupViews() {
        searchField.placeholderString = GotooL10n.text("fontPicker.search.placeholder", defaultValue: "Search installed fonts…")
        searchField.onTextChanged = { [weak self] query in
            guard let self else { return }
            self.applySearchQuery(query, announce: self.isShown)
        }
        view.addSubview(searchField)

        filterPill.isHidden = (mode != .terminal)
        filterPill.selectedIndex = monospaceOnly ? 0 : 1
        filterPill.onSelect = { [weak self] idx in
            guard let self else { return }
            self.setMonospaceOnly(idx == 0)
        }
        view.addSubview(filterPill)

        countLabel.font = DesignTokens.fontMonoDigits(10.5)
        countLabel.alignment = .right
        view.addSubview(countLabel)

        view.addSubview(topHairline)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("font"))
        col.width = basePanelWidth - 20
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(34, for: tableView)
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(tableClicked)
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("fontPicker.table.a11y", defaultValue: "Font options list")
        )

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        view.addSubview(scrollView)

        emptyLabel.font = DesignTokens.fontSmall(12)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        view.addSubview(bottomHairline)

        footerHintsLabel.font = DesignTokens.fontMicro(10)
        footerHintsLabel.lineBreakMode = .byTruncatingTail
        footerHintsLabel.maximumNumberOfLines = 1
        view.addSubview(footerHintsLabel)

        layoutContent()
    }

    private func availableVisibleScreenFrame() -> NSRect? {
        if let anchorWin = anchorView?.window {
            return (anchorWin.screen ?? NSScreen.main)?.visibleFrame
        }
        return (panelHost.panel?.screen ?? NSScreen.main)?.visibleFrame
    }

    private func effectivePanelSize() -> NSSize {
        let pad: CGFloat = 12
        let scaledW = DesignTokens.scaledDimension(basePanelWidth)
        let scaledH = DesignTokens.scaledDimension(basePanelHeight)
        let minRequiredW: CGFloat =
            mode == .terminal
            ? max(scaledW, ceil(filterPill.intrinsicContentSize.width) + pad * 2)
            : scaledW
        guard let visibleFrame = availableVisibleScreenFrame() else {
            return NSSize(width: minRequiredW, height: scaledH)
        }
        let maxW = max(basePanelWidth, floor(visibleFrame.width - 16))
        let maxH = max(basePanelHeight, floor(visibleFrame.height - 16))
        return NSSize(width: min(minRequiredW, maxW), height: min(scaledH, maxH))
    }

    private func layoutContent() {
        let W = view.bounds.width
        let H = view.bounds.height
        let pad: CGFloat = 12
        let innerW = max(120, W - pad * 2)
        var curTop = H - pad

        let searchH = searchField.intrinsicContentSize.height
        searchField.frame = NSRect(x: pad, y: curTop - searchH, width: innerW, height: searchH)
        curTop -= searchH + 8

        let countH = max(DesignTokens.scaledDimension(15), ceil(countLabel.intrinsicContentSize.height))
        if mode == .terminal {
            let pillIntrinsic = filterPill.intrinsicContentSize
            let pillW = min(innerW, max(DesignTokens.scaledDimension(152), ceil(pillIntrinsic.width)))
            let pillH = max(DesignTokens.scaledDimension(24), ceil(pillIntrinsic.height))
            let minInlineCountW = max(DesignTokens.scaledDimension(72), ceil(countLabel.intrinsicContentSize.width))
            let remainingW = innerW - pillW - 8
            filterPill.isHidden = false
            filterPill.frame = NSRect(x: pad, y: curTop - pillH, width: pillW, height: pillH)
            if remainingW >= minInlineCountW {
                countLabel.alignment = .right
                let countY = curTop - pillH + floor((pillH - countH) / 2)
                countLabel.frame = NSRect(x: pad + pillW + 8, y: countY, width: remainingW, height: countH)
                curTop -= pillH + 8
            } else {
                countLabel.alignment = .left
                curTop -= pillH + 6
                countLabel.frame = NSRect(x: pad, y: curTop - countH, width: innerW, height: countH)
                curTop -= countH + 8
            }
        } else {
            filterPill.isHidden = true
            countLabel.alignment = .right
            countLabel.frame = NSRect(x: pad, y: curTop - countH, width: innerW, height: countH)
            curTop -= countH + 6
        }

        topHairline.frame = NSRect(x: pad, y: curTop - 1, width: innerW, height: 1)
        curTop -= 5

        let footerHintH = max(DesignTokens.scaledDimension(14), ceil(footerHintsLabel.intrinsicContentSize.height))
        let footerH = max(DesignTokens.scaledDimension(24), footerHintH + 8)
        bottomHairline.frame = NSRect(x: pad, y: footerH, width: innerW, height: 1)
        footerHintsLabel.frame = NSRect(x: pad, y: floor((footerH - footerHintH) / 2), width: innerW, height: footerHintH)

        let listBottom = footerH + 4
        let listHeight = max(80, curTop - listBottom)
        scrollView.frame = NSRect(x: 6, y: listBottom, width: W - 12, height: listHeight)
        if let col = tableView.tableColumns.first {
            col.width = max(120, W - 24)
        }
        let emptyH = max(DesignTokens.scaledDimension(18), ceil(emptyLabel.intrinsicContentSize.height))
        emptyLabel.frame = NSRect(x: pad, y: listBottom + floor((listHeight - emptyH) / 2), width: innerW, height: emptyH)
    }

    public func present(from positioningView: NSView) {
        _ = view  // 触发 viewDidLoad
        anchorView = positioningView
        reloadOptions(forceRefresh: false, announce: false)
        let p = ensurePanel()
        p.appearance = AppState.shared.resolvedTheme.appearance
        applyTheme()
        let size = effectivePanelSize()
        preferredContentSize = size
        panelHost.positionBelowAnchor(
            positioningView,
            size: size,
            alignment: .trailing
        )
        panelHost.present(
            from: positioningView.window,
            stealFocus: true,
            initialFirstResponder: searchField.textField
        )
        scrollHighlightedIntoView()
    }

    public func closePopover() {
        closePopover(reason: .hostWindowEvent)
    }

    internal func closePopover(reason: FloatingPopoverPanelHost.DismissReason) {
        announcementService.cancelPending(for: .fontPicker)
        guard panelHost.dismiss(reason: reason) else { return }
        onClosed?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        closePopover(reason: .outsideClick)
    }

    private func ensurePanel() -> FloatingPopoverPanel {
        panelHost.ensurePanel(
            initialSize: effectivePanelSize(),
            contentView: view,
            delegate: self
        ) { [weak self] p in
            p.onCancelOperation = { [weak self] in
                self?.closePopover(reason: .userKeyboard)
            }
            p.onSendKeyDownEvent = { [weak self] event in
                self?.handlePanelKeyDown(event) ?? false
            }
        }
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        searchField.applyTextScale()
        filterPill.applyTextScale()
        countLabel.font = DesignTokens.fontMonoDigits(10.5)
        emptyLabel.font = DesignTokens.fontSmall(12)
        footerHintsLabel.font = DesignTokens.fontMicro(10)
        tableView.rowHeight = DesignTokens.scaledRowHeight(34)
        if tableView.numberOfRows > 0 {
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
        let newSize = effectivePanelSize()
        preferredContentSize = newSize
        if panelHost.isShown {
            panelHost.resizeBelowAnchor(anchorView, newSize: newSize)
        } else {
            view.frame = NSRect(origin: .zero, size: newSize)
        }
        layoutContent()
        tableView.reloadData()
    }
    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        panelHost.applyTheme(theme, surfaceView: view)
        searchField.applyTheme()
        filterPill.applyTheme()
        countLabel.textColor = theme.inkTertiary
        topHairline.lineColor = theme.hairline
        bottomHairline.lineColor = theme.hairline
        emptyLabel.textColor = theme.inkTertiary
        footerHintsLabel.textColor = theme.inkTertiary
        scrollView.applyThemeToScrollers()
        applyTextScale()
    }

    public func applySearchQueryForTesting(_ query: String) {
        _ = view
        searchField.stringValue = query
        applySearchQuery(query, announce: isShown)
    }

    public func setMonospaceOnlyForTesting(_ monoOnly: Bool) {
        _ = view
        setMonospaceOnly(monoOnly)
    }

    public func selectOptionForTesting(at index: Int) {
        _ = view
        confirmSelection(at: index)
    }

    private func setMonospaceOnly(_ monoOnly: Bool) {
        guard mode == .terminal else { return }
        monospaceOnly = monoOnly
        filterPill.selectedIndex = monoOnly ? 0 : 1
        reloadOptions(forceRefresh: false, announce: isShown)
    }

    private func reloadOptions(forceRefresh: Bool, announce: Bool = false) {
        switch mode {
        case .ui:
            allOptions = SystemFontCatalog.uiFontOptions(forceRefresh: forceRefresh)
        case .terminal:
            allOptions = SystemFontCatalog.terminalFontOptions(monospaceOnly: monospaceOnly, forceRefresh: forceRefresh)
        }
        applySearchQuery(currentQuery, announce: announce)
    }

    private func applySearchQuery(_ query: String, announce: Bool = true) {
        currentQuery = query
        filteredOptions = SystemFontCatalog.filter(allOptions, query: query)
        emptyLabel.isHidden = !filteredOptions.isEmpty
        let totalInstalled = max(0, allOptions.count - (allOptions.first?.isSystemDefault == true ? 1 : 0))
        let shownInstalled = filteredOptions.filter { !$0.isSystemDefault }.count
        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            countLabel.stringValue = GotooL10n.format(
                "fontPicker.count.totalFormat",
                defaultValue: "%lld system fonts",
                Int64(totalInstalled)
            )
        } else {
            countLabel.stringValue = GotooL10n.format(
                "fontPicker.count.matchedFormat",
                defaultValue: "%lld / %lld matched",
                Int64(shownInstalled),
                Int64(totalInstalled)
            )
        }

        if let selectedIdx = filteredOptions.firstIndex(where: {
            $0.familyName.caseInsensitiveCompare(selectedFamily) == .orderedSame
        }) {
            highlightedIndex = selectedIdx
        } else {
            highlightedIndex = filteredOptions.isEmpty ? -1 : 0
        }
        tableView.reloadData()
        scrollHighlightedIntoView()

        if announce && isShown {
            announceSearchResults(totalInstalled: totalInstalled)
        }
    }

    private func announceSearchResults(totalInstalled: Int) {
        let trimmedQuery = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String
        if filteredOptions.isEmpty {
            if trimmedQuery.isEmpty {
                message = GotooL10n.text(
                    "fontPicker.announce.empty",
                    defaultValue: "No matching system fonts found"
                )
            } else {
                let format = GotooL10n.text(
                    "fontPicker.announce.noMatchFormat",
                    defaultValue: "No fonts found matching \"%@\""
                )
                message = String(format: format, trimmedQuery)
            }
        } else if trimmedQuery.isEmpty {
            let format = GotooL10n.text(
                "fontPicker.announce.totalCountFormat",
                defaultValue: "%d system fonts available"
            )
            message = String(format: format, totalInstalled)
        } else if filteredOptions.count == 1 {
            message = GotooL10n.text(
                "fontPicker.announce.singleResult",
                defaultValue: "1 font found"
            )
        } else {
            let format = GotooL10n.text(
                "fontPicker.announce.resultsCountFormat",
                defaultValue: "%d fonts found"
            )
            message = String(format: format, filteredOptions.count)
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fontPicker,
            element: panelHost.panel ?? view
        )
    }

    private func announceHighlightedOption() {
        guard isShown, let option = filteredOptions[safe: highlightedIndex] else { return }
        let isSelected = option.familyName.caseInsensitiveCompare(selectedFamily) == .orderedSame
        let positionFormat = GotooL10n.text(
            "fontPicker.announce.positionFormat",
            defaultValue: "%d of %d"
        )
        let positionText = String(format: positionFormat, highlightedIndex + 1, filteredOptions.count)
        let message: String
        if isSelected {
            let selectedText = GotooL10n.text("fontPicker.row.selectedState", defaultValue: "Selected")
            message = "\(option.displayName), \(selectedText), \(positionText)"
        } else {
            message = "\(option.displayName), \(positionText)"
        }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fontPicker,
            element: panelHost.panel ?? view
        )
    }

    private func scrollHighlightedIntoView() {
        guard filteredOptions.indices.contains(highlightedIndex) else { return }
        tableView.scrollRowToVisible(highlightedIndex)
    }

    private func handlePanelKeyDown(_ event: NSEvent) -> Bool {
        if (searchField.textField.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 125:  // Down
            guard !filteredOptions.isEmpty else { return true }
            let previousIndex = highlightedIndex
            highlightedIndex = min(filteredOptions.count - 1, max(0, highlightedIndex + 1))
            updateVisibleRowHighlights()
            scrollHighlightedIntoView()
            if highlightedIndex != previousIndex {
                announceHighlightedOption()
            }
            return true
        case 126:  // Up
            guard !filteredOptions.isEmpty else { return true }
            let previousIndex = highlightedIndex
            highlightedIndex = max(0, highlightedIndex - 1)
            updateVisibleRowHighlights()
            scrollHighlightedIntoView()
            if highlightedIndex != previousIndex {
                announceHighlightedOption()
            }
            return true
        case 36, 76:  // Return / Keypad Enter
            confirmSelection(at: highlightedIndex)
            return true
        case 51 where flags == .command:  // ⌘⌫
            selectedFamily = ""
            onSelectFont?("")
            closePopover(reason: .selectionCommitted)
            return true
        case 53:  // Escape
            closePopover(reason: .userKeyboard)
            return true
        default:
            return false
        }
    }

    private func updateVisibleRowHighlights() {
        for row in 0..<filteredOptions.count {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? FontOptionRowCell {
                cell.setHighlighted(row == highlightedIndex)
            }
        }
    }

    @objc private func tableClicked() {
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        confirmSelection(at: row)
    }

    private func confirmSelection(at index: Int) {
        guard let option = filteredOptions[safe: index] else { return }
        selectedFamily = option.familyName
        onSelectFont?(option.familyName)
        closePopover(reason: .selectionCommitted)
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredOptions.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.focusRingInset = NSSize(width: 4, height: 2)
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let option = filteredOptions[safe: row] else { return nil }
        let id = NSUserInterfaceItemIdentifier("FontOptionRowCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? FontOptionRowCell) ?? FontOptionRowCell()
        cell.identifier = id
        let isSelected = option.familyName.caseInsensitiveCompare(selectedFamily) == .orderedSame
        let showMonoBadge = (mode == .terminal && !monospaceOnly && option.isMonospace && !option.isSystemDefault)
        cell.configure(
            option: option,
            isSelected: isSelected,
            isHighlighted: row == highlightedIndex,
            showMonoBadge: showMonoBadge,
            isTerminal: mode == .terminal
        )
        cell.onActivate = { [weak self] in
            self?.confirmSelection(at: row)
        }
        return cell
    }
}

// MARK: - 内部字体列表行视图

@MainActor
internal final class FontOptionRowCell: NSView {

    var onActivate: (() -> Void)?

    private let checkIcon = GotooCenteredSymbolView(
        symbol: "checkmark",
        pointSize: 10.5,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text("fontPicker.a11y.selected", defaultValue: "Selected")
    )
    private let titleLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let monoBadge = GotooStatusBadge(frame: .zero)

    private var isSelectedOption = false
    private var isHighlightedOption = false
    private var isHovered = false
    private var showsMonoBadge = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // 字体列表行用各字体自身渲染，防止被批量字体刷新覆盖
        identifier = DesignTokens.preserveOwnFontIdentifier

        titleLabel.identifier = DesignTokens.preserveOwnFontIdentifier
        let titleCell = OpticallyCenteredTextFieldCell(textCell: "")
        titleCell.lineBreakMode = .byTruncatingTail
        titleLabel.cell = titleCell
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true

        let secCell = OpticallyCenteredTextFieldCell(textCell: "")
        secCell.lineBreakMode = .byTruncatingMiddle
        secCell.alignment = .right
        secondaryLabel.cell = secCell
        secondaryLabel.lineBreakMode = .byTruncatingMiddle
        secondaryLabel.maximumNumberOfLines = 1
        secondaryLabel.usesSingleLineMode = true
        secondaryLabel.alignment = .right

        monoBadge.configure(
            text: GotooL10n.text("fontPicker.badge.mono", defaultValue: "Mono"),
            tone: .accent,
            surface: .surfaceRaised,
            style: .mini,
            showsDefaultHairline: true,
            cornerRadius: DesignTokens.radiusMicro
        )

        addSubview(checkIcon)
        addSubview(titleLabel)
        addSubview(secondaryLabel)
        addSubview(monoBadge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        option: SystemFontOption,
        isSelected: Bool,
        isHighlighted: Bool,
        showMonoBadge: Bool,
        isTerminal: Bool
    ) {
        let theme = AppState.shared.resolvedTheme
        isSelectedOption = isSelected
        isHighlightedOption = isHighlighted
        showsMonoBadge = showMonoBadge

        checkIcon.isHidden = !isSelected
        checkIcon.tintColor = theme.accent

        let scale = DesignTokens.activeTextScale
        titleLabel.stringValue = option.displayName
        titleLabel.font =
            option.isSystemDefault
            ? (isTerminal
                ? NSFont.monospacedSystemFont(ofSize: 12.5 * scale, weight: .medium)
                : NSFont.systemFont(ofSize: 12.5 * scale, weight: .medium))
            : SystemFontCatalog.resolveFont(
                familyName: option.familyName,
                size: 13 * scale,
                weight: .regular,
                monospacedFallback: isTerminal
            )
        titleLabel.textColor = isSelected ? theme.accent : theme.inkPrimary

        secondaryLabel.font = DesignTokens.fontSmall(10.5)
        secondaryLabel.textColor = theme.inkTertiary
        if option.isSystemDefault {
            secondaryLabel.stringValue =
                isTerminal
                ? GotooL10n.text("fontPicker.default.systemMono", defaultValue: "System Monospace")
                : GotooL10n.text("fontPicker.default.systemDefault", defaultValue: "System Default")
        } else {
            secondaryLabel.stringValue = option.secondaryName ?? ""
        }
        secondaryLabel.isHidden = secondaryLabel.stringValue.isEmpty

        monoBadge.isHidden = !showMonoBadge
        monoBadge.applyTheme()

        needsLayout = true
        needsDisplay = true
    }

    func setHighlighted(_ highlighted: Bool) {
        if isHighlightedOption != highlighted {
            isHighlightedOption = highlighted
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let W = bounds.width
        let H = bounds.height

        checkIcon.frame = NSRect(x: 8, y: 0, width: 14, height: H)

        var rightEdge = W - 10
        if showsMonoBadge {
            let badgeSize = monoBadge.intrinsicContentSize
            let badgeW = max(30, ceil(badgeSize.width))
            let badgeH = min(H - 4, max(DesignTokens.scaledDimension(16), ceil(badgeSize.height)))
            rightEdge -= badgeW
            monoBadge.frame = NSRect(x: rightEdge, y: floor((H - badgeH) / 2), width: badgeW, height: badgeH)
            rightEdge -= 6
        }

        if !secondaryLabel.isHidden {
            let maxSecW = max(105, floor(W * 0.4))
            let secW = min(maxSecW, ceil(secondaryLabel.intrinsicContentSize.width) + 2)
            rightEdge -= secW
            secondaryLabel.frame = NSRect(x: rightEdge, y: 0, width: secW, height: H)
            rightEdge -= 6
        }

        let titleX: CGFloat = 26
        let titleW = max(60, rightEdge - titleX)
        titleLabel.frame = NSRect(x: titleX, y: 0, width: titleW, height: H)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        guard !titleLabel.stringValue.isEmpty else { return nil }
        var parts: [String] = [titleLabel.stringValue]
        if !secondaryLabel.isHidden, !secondaryLabel.stringValue.isEmpty {
            parts.append(secondaryLabel.stringValue)
        }
        if showsMonoBadge {
            parts.append(GotooL10n.text("fontPicker.row.monospaceBadge", defaultValue: "Monospace"))
        }
        if isSelectedOption {
            parts.append(GotooL10n.text("fontPicker.row.selectedState", defaultValue: "Selected"))
        }
        return parts.joined(separator: ", ")
    }

    override func isAccessibilitySelected() -> Bool { isSelectedOption }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override func accessibilityChildren() -> [Any]? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        if isSelectedOption {
            theme.accentSoft.setFill()
            path.fill()
        } else if isHighlightedOption || isHovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}

/// 自绘光学水平居中字体预览条：确保左侧「界面预览/终端预览」徽标与右侧示例文案在任意系统/自定义字体下严格同轴。
@MainActor
public final class GotooFontPreviewStripView: NSView {

    public var mode: FontPickerMode {
        didSet {
            guard mode != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
    public var familyName: String {
        didSet {
            guard familyName != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
    public var fontSize: CGFloat {
        didSet {
            guard fontSize != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    private var sampleText: String {
        mode == .terminal
            ? GotooL10n.text("fontPicker.preview.sampleTerminal", defaultValue: "$ ls -la ~/Gotoo  # 0O 1lI Monospace Alignment")
            : GotooL10n.text("fontPicker.preview.sampleUI", defaultValue: "Gotoo Files · AaBbCc 0123456789 Crisp Typography")
    }

    public init(mode: FontPickerMode, familyName: String, fontSize: CGFloat, frame: NSRect = .zero) {
        self.mode = mode
        self.familyName = familyName
        self.fontSize = fontSize
        super.init(frame: frame)
        wantsLayer = true
        identifier = DesignTokens.preserveOwnFontIdentifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func isAccessibilityElement() -> Bool { true }

    public override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    public override func accessibilityLabel() -> String? {
        mode == .terminal
            ? GotooL10n.text("fontPicker.preview.terminalLabel", defaultValue: "Terminal Font Preview")
            : GotooL10n.text("fontPicker.preview.uiLabel", defaultValue: "Interface Font Preview")
    }

    public override func accessibilityValue() -> Any? {
        let fontTitle = SystemFontCatalog.displayTitle(for: familyName, isTerminal: mode == .terminal)
        return "\(fontTitle), \(Int(fontSize.rounded())) pt, \(sampleText)"
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        (mode == .terminal ? theme.surfaceBackground : theme.controlBg).setFill()
        path.fill()
        theme.hairline.scalingAlpha(by: 0.85).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        let scale = GotooTextMetrics.resolvedBackingScale(fallback: window?.backingScaleFactor ?? 2.0)
        let badgeText =
            mode == .terminal
            ? GotooL10n.text("fontPicker.preview.badgeTerminal", defaultValue: "Terminal Preview")
            : GotooL10n.text("fontPicker.preview.badgeUI", defaultValue: "UI Preview")
        let badgeFont = DesignTokens.fontMicro(10)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: theme.inkTertiary,
        ]
        let badgeW = ceil((badgeText as NSString).size(withAttributes: badgeAttrs).width) + 2
        let badgeRect = NSRect(x: 12, y: 0, width: badgeW, height: bounds.height)
        GotooTextMetrics.drawOpticallyCenteredText(
            badgeText,
            attributes: badgeAttrs,
            in: badgeRect,
            alignment: .left,
            isFlipped: false,
            backingScale: scale
        )

        let sampleFont = SystemFontCatalog.resolveFont(
            familyName: familyName,
            size: min(14, max(11, fontSize)),
            weight: .regular,
            monospacedFallback: mode == .terminal
        )
        let sampleAttrs: [NSAttributedString.Key: Any] = [
            .font: sampleFont,
            .foregroundColor: theme.inkPrimary,
        ]
        let sampleX = 12 + badgeW + 12
        let sampleRect = NSRect(x: sampleX, y: 0, width: max(60, bounds.width - sampleX - 12), height: bounds.height)
        GotooTextMetrics.drawOpticallyCenteredText(
            sampleText,
            attributes: sampleAttrs,
            in: sampleRect,
            alignment: .left,
            isFlipped: false,
            backingScale: scale
        )
    }
}
