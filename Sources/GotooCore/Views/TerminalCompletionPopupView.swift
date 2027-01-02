import AppKit

/// 终端命令记忆与历史检索浮层：支持输入中轻量候选（不抢焦）和 `⌃R` 历史模糊搜索（获取焦点）。
@MainActor
public final class TerminalCompletionPopupView: NSView, TextScaleResponsive {

    private static let defaultScopeLabel = GotooL10n.text(
        "terminal.completion.scope.currentLocation",
        defaultValue: "Current Location"
    )
    private static let historySearchAccessibilityLabel = GotooL10n.text(
        "terminal.completion.historySearchA11y",
        defaultValue: "Search terminal command history"
    )

    public enum Mode: Equatable, Sendable {
        case inlineSuggestions
        case historySearch
    }

    public var onSelectSuggestion: ((TerminalCommandSuggestion, Bool) -> Void)?
    public var onDeleteSuggestion: ((TerminalCommandSuggestion) -> Void)?
    public var onQueryChanged: ((String, Bool) -> Void)?
    public var onDismissRequested: ((Bool) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var mode: Mode = .inlineSuggestions
    public private(set) var suggestions: [TerminalCommandSuggestion] = []
    public private(set) var selectedIndex: Int = 0
    public private(set) var limitToCurrentScope: Bool = true
    public var scopeDisplayLabel: String = TerminalCompletionPopupView.defaultScopeLabel {
        didSet {
            updateScopeButtonTitle()
        }
    }
    public private(set) var typographyTier: TypographyTier = .standard

    private let panelCard = FramedPanelCardView(frame: .zero)
    private let contentHost = FlippedView(frame: .zero)

    private let searchHeader = FlippedView(frame: .zero)
    let searchField = GotooCapsuleSearchField(frame: .zero)
    let scopeButton = GotooPillButton(
        title: TerminalCompletionPopupView.defaultScopeLabel,
        style: .neutral,
        tooltip: GotooL10n.text("terminal.completion.scope.toggleTooltip", defaultValue: "Toggle search scope (⌃R)"),
        isToggleable: true
    )
    private let headerHairline = HairlineView(frame: .zero)

    private let listView = CompletionSuggestionListView(frame: .zero)
    internal var suggestionListViewForTesting: CompletionSuggestionListView { listView }
    private let scrollView = GotooScrollView(frame: .zero)

    private let footerHairline = HairlineView(frame: .zero)
    private let footerView = CompletionFooterBarView(frame: .zero)
    internal var footerViewForTesting: CompletionFooterBarView { footerView }

    public override var isHidden: Bool {
        didSet {
            if isHidden {
                announcementService.cancelPending(for: .terminalCompletion)
            }
        }
    }

    public var currentSuggestion: TerminalCommandSuggestion? {
        suggestions[safe: selectedIndex]
    }

    public var searchQuery: String {
        searchField.stringValue
    }

    public override var isFlipped: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        panelCard.cornerRadius = DesignTokens.radiusPanel
        panelCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelCard)

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        panelCard.contentContainer.addSubview(contentHost)

        searchHeader.wantsLayer = true
        let searchCell = HistorySearchTextFieldCell(textCell: "")
        searchCell.customEditor.onControlShortcut = { [weak self] event in
            self?.handleControlShortcutEvent(event) ?? false
        }
        searchField.textField.cell = searchCell
        searchField.textField.font = DesignTokens.fontSmall(12)
        searchField.textField.maximumNumberOfLines = 1
        searchField.textField.setAccessibilityLabel(Self.historySearchAccessibilityLabel)
        searchField.placeholderString = "\(Self.historySearchAccessibilityLabel)…"
        searchField.onTextChanged = { [weak self] text in
            guard let self else { return }
            self.onQueryChanged?(text, self.limitToCurrentScope)
        }
        searchField.onCommandSelector = { [weak self] commandSelector in
            self?.handleSearchCommandSelector(commandSelector) ?? false
        }

        scopeButton.font = DesignTokens.fontMicro(10)
        scopeButton.cornerRadius = DesignTokens.radiusControl
        scopeButton.horizontalPadding = 7
        scopeButton.verticalPadding = 2
        scopeButton.target = self
        scopeButton.action = #selector(toggleScopeClicked)

        headerHairline.lineColor = AppState.shared.resolvedTheme.hairline

        searchHeader.addSubview(searchField)
        searchHeader.addSubview(scopeButton)
        searchHeader.addSubview(headerHairline)

        listView.onSelectRow = { [weak self] idx in
            guard let self, let item = self.suggestions[safe: idx] else { return }
            self.selectedIndex = idx
            self.listView.selectedIndex = idx
            self.onSelectSuggestion?(item, false)
        }
        listView.onDeleteRow = { [weak self] idx in
            guard let self, let item = self.suggestions[safe: idx] else { return }
            self.onDeleteSuggestion?(item)
        }
        listView.onMoveSelection = { [weak self] delta in
            self?.moveSelection(delta: delta)
        }

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = listView

        contentHost.addSubview(searchHeader)
        contentHost.addSubview(scrollView)
        contentHost.addSubview(footerHairline)
        contentHost.addSubview(footerView)

        NSLayoutConstraint.activate([
            panelCard.topAnchor.constraint(equalTo: topAnchor),
            panelCard.leadingAnchor.constraint(equalTo: leadingAnchor),
            panelCard.trailingAnchor.constraint(equalTo: trailingAnchor),
            panelCard.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentHost.topAnchor.constraint(equalTo: panelCard.contentContainer.topAnchor),
            contentHost.leadingAnchor.constraint(equalTo: panelCard.contentContainer.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: panelCard.contentContainer.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: panelCard.contentContainer.bottomAnchor),
        ])

        applyTheme()
        updateKeyViewLoop()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            announcementService.cancelPending(for: .terminalCompletion)
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        listView.typographyTier = tier
        footerView.typographyTier = tier
        listView.needsDisplay = true
        footerView.needsDisplay = true
        needsLayout = true
    }

    public func configure(
        mode: Mode,
        suggestions: [TerminalCommandSuggestion],
        selectedIndex: Int = 0,
        limitToCurrentScope: Bool = true,
        scopeLabel: String? = nil
    ) {
        self.mode = mode
        self.suggestions = suggestions
        self.selectedIndex = suggestions.isEmpty ? 0 : max(0, min(suggestions.count - 1, selectedIndex))
        self.limitToCurrentScope = limitToCurrentScope
        if let scopeLabel {
            self.scopeDisplayLabel = scopeLabel
        }
        updateScopeButtonTitle()

        searchHeader.isHidden = (mode != .historySearch)
        listView.mode = mode
        listView.suggestions = suggestions
        listView.selectedIndex = self.selectedIndex
        footerView.mode = mode
        footerView.needsDisplay = true
        updateKeyViewLoop()
        needsLayout = true
        layoutSubtreeIfNeeded()
        listView.needsDisplay = true
        scrollSelectedRowIntoView()
        announceHistorySearchResultsIfVisible()
    }

    public func beginHistorySearch(initialQuery: String = "", scopeLabel: String, limitToCurrentScope: Bool) {
        self.limitToCurrentScope = limitToCurrentScope
        self.scopeDisplayLabel = scopeLabel
        searchField.stringValue = initialQuery
        configure(
            mode: .historySearch,
            suggestions: suggestions,
            selectedIndex: 0,
            limitToCurrentScope: limitToCurrentScope,
            scopeLabel: scopeLabel
        )
        window?.makeFirstResponder(searchField.textField)
    }

    public func moveSelection(delta: Int) {
        guard !suggestions.isEmpty else { return }
        let count = suggestions.count
        selectedIndex = (selectedIndex + delta + count) % count
        listView.selectedIndex = selectedIndex
        listView.needsDisplay = true
        scrollSelectedRowIntoView()
    }

    private var resolvedHeaderHeight: CGFloat {
        guard mode == .historySearch else { return 0 }
        let fieldH = searchField.intrinsicContentSize.height
        let buttonH = max(DesignTokens.minPointerTargetSize, ceil(scopeButton.intrinsicContentSize.height))
        return max(DesignTokens.scaledDimension(38), max(fieldH, buttonH) + 12)
    }

    private var resolvedFooterHeight: CGFloat {
        DesignTokens.scaledDimension(22)
    }

    public func preferredHeight() -> CGFloat {
        let rowH = listView.rowHeight
        let maxVisible = (mode == .historySearch) ? 8 : 5
        let visibleRows = max(1, min(maxVisible, suggestions.count))
        let headerH = resolvedHeaderHeight
        let footerH = resolvedFooterHeight
        let listPad: CGFloat = 6
        return headerH + CGFloat(visibleRows) * rowH + listPad + footerH
    }

    public func applyTextScale() {
        searchField.applyTextScale()
        scopeButton.font = DesignTokens.fontMicro(10)
        scopeButton.invalidateIntrinsicContentSize()
        needsLayout = true
        layoutSubtreeIfNeeded()
        listView.needsDisplay = true
        footerView.needsDisplay = true
        needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        panelCard.applyTheme(theme, style: .floatingPopup, surfaceColor: theme.surfaceRaised)

        headerHairline.lineColor = theme.hairline
        footerHairline.lineColor = theme.hairline
        searchField.applyTheme()
        scopeButton.needsDisplay = true
        listView.needsDisplay = true
        footerView.needsDisplay = true
    }

    private func updateScopeButtonTitle() {
        scopeButton.title =
            limitToCurrentScope
            ? scopeDisplayLabel
            : GotooL10n.text("terminal.completion.scope.allLocations", defaultValue: "All Locations")
        scopeButton.isToggledOn = limitToCurrentScope
        needsLayout = true
    }

    @objc private func toggleScopeClicked() {
        limitToCurrentScope.toggle()
        updateScopeButtonTitle()
        onQueryChanged?(searchField.stringValue, limitToCurrentScope)
    }

    func toggleScopeFromKeyboard() {
        guard mode == .historySearch, !isHidden else { return }
        toggleScopeClicked()
    }

    private func handleControlShortcutEvent(_ event: NSEvent) -> Bool {
        guard mode == .historySearch, !isHidden else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if mods == [.control] && chars == "r" {
            if !event.isARepeat {
                toggleScopeClicked()
            }
            return true
        }
        if mods == [.control] && chars == "n" {
            moveSelection(delta: 1)
            return true
        }
        if mods == [.control] && chars == "p" {
            moveSelection(delta: -1)
            return true
        }
        return false
    }

    private func scrollSelectedRowIntoView() {
        guard !suggestions.isEmpty else { return }
        let y = CGFloat(selectedIndex) * listView.rowHeight + 3
        let rect = NSRect(x: 0, y: y, width: listView.bounds.width, height: listView.rowHeight)
        listView.scrollToVisible(rect)
    }

    private func updateKeyViewLoop() {
        guard mode == .historySearch else {
            searchField.textField.nextKeyView = nil
            scopeButton.nextKeyView = nil
            listView.nextKeyView = nil
            return
        }
        if listView.isKeyboardFocusable {
            GotooKeyViewLoop.chain([searchField.textField, scopeButton, listView], closeLoop: true)
        } else {
            listView.nextKeyView = nil
            GotooKeyViewLoop.chain([searchField.textField, scopeButton], closeLoop: true)
            if window?.firstResponder === listView {
                window?.makeFirstResponder(searchField.textField)
            }
        }
    }

    private func announceHistorySearchResultsIfVisible() {
        guard mode == .historySearch, !isHidden else {
            announcementService.cancelPending(for: .terminalCompletion)
            return
        }
        let message =
            suggestions.isEmpty
            ? CompletionSuggestionListView.emptyStateMessage
            : GotooL10n.format(
                "terminal.completion.a11y.matchCountFormat",
                defaultValue: "Found %lld matching commands",
                Int64(suggestions.count)
            )
        announcementService.announce(
            message,
            priority: .low,
            channel: .terminalCompletion,
            element: window ?? self
        )
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        panelCard.frame = bounds
        contentHost.frame = bounds
        let footerH = resolvedFooterHeight
        let headerH = resolvedHeaderHeight

        if mode == .historySearch {
            searchHeader.frame = NSRect(x: 0, y: 0, width: w, height: headerH)
            let fieldH = searchField.intrinsicContentSize.height
            let buttonH = max(DesignTokens.minPointerTargetSize, ceil(scopeButton.intrinsicContentSize.height))
            let maxScopeW = max(66, min(DesignTokens.scaledDimension(110), floor(w * 0.42)))
            let scopeW = min(maxScopeW, max(66, ceil(scopeButton.intrinsicContentSize.width)))
            let scopeY = floor((headerH - buttonH) / 2)
            let fieldY = floor((headerH - fieldH) / 2)
            scopeButton.frame = NSRect(x: w - 8 - scopeW, y: scopeY, width: scopeW, height: buttonH)
            searchField.frame = NSRect(x: 8, y: fieldY, width: max(80, scopeButton.frame.minX - 14), height: fieldH)
            headerHairline.frame = NSRect(x: 0, y: headerH - DesignTokens.strokeHairline, width: w, height: DesignTokens.strokeHairline)
        } else {
            searchHeader.frame = .zero
        }

        let listTop = headerH
        let listH = max(0, h - headerH - footerH)
        scrollView.frame = NSRect(x: 0, y: listTop, width: w, height: listH)

        let docW = max(80, w)
        let contentH = max(listH, CGFloat(max(1, suggestions.count)) * listView.rowHeight + 6)
        listView.frame = NSRect(x: 0, y: 0, width: docW, height: contentH)

        footerHairline.frame = NSRect(x: 0, y: h - footerH, width: w, height: DesignTokens.strokeHairline)
        footerView.frame = NSRect(x: 0, y: h - footerH, width: w, height: footerH)
    }

    // MARK: - ⌃R 搜索框键盘交互

    private func handleSearchCommandSelector(_ commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            moveSelection(delta: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            moveSelection(delta: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            announcementService.cancelPending(for: .terminalCompletion)
            if let item = currentSuggestion {
                let executeNow = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                onSelectSuggestion?(item, executeNow)
            } else {
                onDismissRequested?(true)
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            announcementService.cancelPending(for: .terminalCompletion)
            onDismissRequested?(true)
            return true
        }
        if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
            if searchField.stringValue.isEmpty, let item = currentSuggestion {
                onDeleteSuggestion?(item)
                return true
            }
            return false
        }
        return false
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleControlShortcutEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 搜索输入框自定义 FieldEditor（拦截 ⌃R / ⌃N / ⌃P，保持 @2x 垂直居中）

@MainActor
private final class HistorySearchFieldEditor: NSTextView {
    var onControlShortcut: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onControlShortcut?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class HistorySearchTextFieldCell: NSTextFieldCell {
    private var isEditingOrSelecting = false
    lazy var customEditor: HistorySearchFieldEditor = {
        let editor = HistorySearchFieldEditor(frame: .zero)
        editor.isFieldEditor = true
        return editor
    }()

    override var usesSingleLineMode: Bool {
        get { false }
        set {}
    }

    override init(textCell string: String) {
        super.init(textCell: string)
        configureDefaults()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = false
        wraps = false
        isScrollable = true
        lineBreakMode = .byTruncatingTail
    }

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        customEditor
    }

    private func lineHeight(forWidth width: CGFloat) -> CGFloat {
        ceil(super.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }

    private func shiftedRect(for rect: NSRect, forEditor: Bool) -> NSRect {
        let activeFont = font ?? DesignTokens.fontSmall(12)
        let offset =
            forEditor
            ? GotooTextMetrics.editorOpticalCenterOffsetFromTop(for: activeFont)
            : GotooTextMetrics.inputCellOpticalCenterOffsetFromTop(for: activeFont)
        let rawTop = floor((rect.midY - offset) * 2.0 + 0.5 - 1e-6) / 2.0
        let topY = forEditor ? max(rect.origin.y, rawTop) : rawTop
        return NSRect(x: rect.origin.x, y: topY, width: rect.width, height: max(lineHeight(forWidth: rect.width), rect.maxY - topY))
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let targetFrame =
            isEditingOrSelecting
            ? cellFrame
            : shiftedRect(for: cellFrame, forEditor: false)
        super.drawInterior(withFrame: targetFrame, in: controlView)
    }

    override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let centered = shiftedRect(for: super.drawingRect(forBounds: rect), forEditor: true)
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        isEditingOrSelecting = false
    }

    override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let centered = shiftedRect(for: super.drawingRect(forBounds: rect), forEditor: true)
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        isEditingOrSelecting = false
    }
}

// MARK: - 候选列表与提示底栏自绘视图（严格遵循 @2x 光学居中）

@MainActor
internal final class CompletionSuggestionListView: GotooFocusableView {

    var mode: TerminalCompletionPopupView.Mode = .inlineSuggestions
    var suggestions: [TerminalCommandSuggestion] = [] {
        didSet {
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
    }
    var selectedIndex: Int = 0 {
        didSet {
            if selectedIndex != oldValue {
                NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            }
        }
    }
    var typographyTier: TypographyTier = .standard
    var onSelectRow: ((Int) -> Void)?
    var onDeleteRow: ((Int) -> Void)?
    var onMoveSelection: ((Int) -> Void)?

    static let emptyStateMessage = GotooL10n.text("terminal.completion.empty", defaultValue: "No matching command history")

    private var hoveredRow: Int?
    private var hoveredDeleteRow: Int?

    var rowHeight: CGFloat { DesignTokens.scaledRowHeight(24) }
    override var isFlipped: Bool { true }
    override var isKeyboardFocusable: Bool { !suggestions.isEmpty }
    override var focusRingCornerRadius: CGFloat { 5 }

    override func keyDown(with event: NSEvent) {
        guard !suggestions.isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 125:  // Down arrow
            onMoveSelection?(1)
            return
        case 126:  // Up arrow
            onMoveSelection?(-1)
            return
        case 51, 117:  // Delete / Forward Delete
            if mode == .historySearch, suggestions.indices.contains(selectedIndex) {
                onDeleteRow?(selectedIndex)
                return
            }
            super.keyDown(with: event)
        default:
            super.keyDown(with: event)
        }
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard suggestions.indices.contains(selectedIndex) else { return false }
        onSelectRow?(selectedIndex)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = rowIndex(at: pt)
        let delIdx: Int? = (mode == .historySearch && idx != nil && deleteRect(forRow: idx!).contains(pt)) ? idx : nil
        if idx != hoveredRow || delIdx != hoveredDeleteRow {
            hoveredRow = idx
            hoveredDeleteRow = delIdx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredRow = nil
        hoveredDeleteRow = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = rowIndex(at: pt) else { return }
        if mode == .historySearch && deleteRect(forRow: idx).contains(pt) {
            onDeleteRow?(idx)
        } else {
            onSelectRow?(idx)
        }
    }

    private func rowIndex(at pt: NSPoint) -> Int? {
        let idx = Int(floor((pt.y - 3) / rowHeight))
        guard idx >= 0, idx < suggestions.count else { return nil }
        return idx
    }

    internal func deleteRect(forRow row: Int) -> NSRect {
        let rowFrame = rowRect(forRow: row)
        let targetSize = max(DesignTokens.minPointerTargetSize, rowHeight)
        return NSRect(
            x: max(rowFrame.minX, rowFrame.maxX - targetSize),
            y: rowFrame.minY,
            width: targetSize,
            height: targetSize
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let scale = GotooTextMetrics.resolvedBackingScale(fallback: window?.backingScaleFactor ?? 2.0)

        if suggestions.isEmpty {
            let emptyFont = DesignTokens.fontSmall(11)
            GotooTextMetrics.drawOpticallyCenteredText(
                Self.emptyStateMessage,
                attributes: [.font: emptyFont, .foregroundColor: theme.inkTertiary],
                in: bounds,
                alignment: .center,
                isFlipped: true,
                backingScale: scale
            )
            return
        }

        let cmdFont = DesignTokens.fontMonospace(typographyTier == .standard ? 11.5 : 10.5)
        let metaFont = DesignTokens.fontMonoDigits(10)

        for (idx, item) in suggestions.enumerated() {
            let rowRect = self.rowRect(forRow: idx)
            let isSelected = (idx == selectedIndex)
            let isHovered = (idx == hoveredRow)

            if isSelected {
                theme.accentSoft.setFill()
                NSBezierPath(roundedRect: rowRect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
            } else if isHovered {
                theme.controlHover.setFill()
                NSBezierPath(roundedRect: rowRect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
            }

            let showDel = (mode == .historySearch) && (isSelected || isHovered)
            let rightEdge = showDel ? (deleteRect(forRow: idx).minX - 4) : (rowRect.maxX - 8)
            let countText = item.count > 1 ? "×\(item.count)" : ""
            let countWidth = countText.isEmpty ? 0 : ceil((countText as NSString).size(withAttributes: [.font: metaFont]).width)
            let countBoxW = countText.isEmpty ? 0 : max(DesignTokens.scaledDimension(36), countWidth)
            let metaReserve: CGFloat = countText.isEmpty ? 8 : (countBoxW + 6)
            let leadingTextX = rowRect.minX + DesignTokens.scaledDimension(24)
            let textMaxW = max(24, rightEdge - leadingTextX - metaReserve)

            let attrCmd = NSMutableAttributedString(
                string: item.command,
                attributes: [
                    .font: cmdFont,
                    .foregroundColor: isSelected ? theme.inkPrimary : theme.inkSecondary,
                ]
            )
            for range in item.matchedRanges {
                let nsRange = NSRange(range, in: item.command)
                if nsRange.location != NSNotFound && nsRange.upperBound <= item.command.utf16.count {
                    attrCmd.addAttribute(.foregroundColor, value: theme.accent, range: nsRange)
                    attrCmd.addAttribute(.font, value: DesignTokens.fontMonospace(typographyTier == .standard ? 11.5 : 10.5, weight: .semibold), range: nsRange)
                }
            }

            // 锚定命令文本的光学中线，再把图标和右侧频次对齐到同一 midY
            let optOff = GotooTextMetrics.opticalCenterOffsetFromTop(for: cmdFont, text: item.command)
            let cmdSize = (item.command as NSString).size(withAttributes: [.font: cmdFont])
            let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
            let topFromTop = align(rowRect.height / 2 - optOff)
            let topY = align(rowRect.minY) + topFromTop
            let renderedMidY = topY + optOff

            let symbolName = item.scopeMatched ? "scope" : "clock.arrow.circlepath"
            let symbolTint = item.scopeMatched ? theme.accent : theme.inkTertiary
            GotooSymbolMetrics.drawCenteredSymbol(
                symbolName,
                pointSize: DesignTokens.scaledDimension(10),
                weight: .medium,
                tint: symbolTint,
                in: NSRect(x: rowRect.minX + 6, y: renderedMidY - rowRect.height / 2, width: DesignTokens.scaledDimension(14), height: rowRect.height),
                accessibilityDescription: nil,
                backingScale: scale,
                isFlipped: true
            )

            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingMiddle
            attrCmd.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: attrCmd.length))
            attrCmd.draw(
                with: NSRect(x: leadingTextX, y: topY, width: textMaxW, height: cmdSize.height + 1),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )

            if !countText.isEmpty {
                GotooTextMetrics.drawOpticallyCenteredText(
                    countText,
                    attributes: [.font: metaFont, .foregroundColor: theme.inkTertiary],
                    in: NSRect(x: rightEdge - countBoxW, y: rowRect.minY, width: countBoxW, height: rowRect.height),
                    alignment: .right,
                    isFlipped: true,
                    backingScale: scale
                )
            }

            if showDel {
                let dRect = deleteRect(forRow: idx)
                let delHover = (hoveredDeleteRow == idx)
                if delHover {
                    theme.danger.withAlphaComponent(0.15).setFill()
                    let ovalRect = dRect.insetBy(dx: 2, dy: 2)
                    NSBezierPath(ovalIn: ovalRect).fill()
                }
                GotooSymbolMetrics.drawCenteredSymbol(
                    "trash",
                    pointSize: DesignTokens.scaledDimension(9.5),
                    weight: .medium,
                    tint: delHover ? theme.danger : theme.inkTertiary,
                    in: NSRect(x: dRect.minX, y: renderedMidY - rowRect.height / 2, width: dRect.width, height: rowRect.height),
                    accessibilityDescription: GotooL10n.text(
                        "terminal.completion.deleteMemory",
                        defaultValue: "Delete this command memory"
                    ),
                    backingScale: scale,
                    isFlipped: true
                )
            }

            if isSelected && isKeyboardFocused {
                Self.drawFocusRing(in: rowRect, cornerRadius: 5)
            }
        }
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? {
        mode == .historySearch
            ? GotooL10n.text("terminal.completion.a11y.historySuggestions", defaultValue: "Command history search suggestions")
            : GotooL10n.text("terminal.completion.a11y.inlineSuggestions", defaultValue: "Command completion suggestions")
    }

    private func rowRect(forRow row: Int) -> NSRect {
        let y = 3 + CGFloat(row) * rowHeight
        return NSRect(x: 4, y: y, width: max(40, bounds.width - 8), height: rowHeight)
    }

    override func accessibilityChildren() -> [Any]? {
        if suggestions.isEmpty {
            let emptyProxy = GotooAccessibilityProxyElement(
                hostView: self,
                role: .staticText,
                localFrame: { [weak self] in self?.bounds ?? .zero },
                label: { Self.emptyStateMessage }
            )
            return [emptyProxy]
        }

        var children: [Any] = []
        for (idx, item) in suggestions.enumerated() {
            let labelText =
                item.count > 1
                ? GotooL10n.format(
                    "terminal.completion.a11y.commandUsageFormat",
                    defaultValue: "%@, used %lld times",
                    item.command,
                    Int64(item.count)
                )
                : item.command
            let rowProxy = GotooAccessibilityProxyElement(
                hostView: self,
                role: .row,
                localFrame: { [weak self] in self?.rowRect(forRow: idx) ?? .zero },
                label: { labelText },
                value: { [weak self] in (self?.selectedIndex == idx) ? 1 : 0 },
                isSelected: { [weak self] in self?.selectedIndex == idx },
                onPress: { [weak self] in
                    self?.onSelectRow?(idx)
                    return true
                }
            )
            children.append(rowProxy)

            if mode == .historySearch {
                let deleteProxy = GotooAccessibilityProxyElement(
                    hostView: self,
                    role: .button,
                    localFrame: { [weak self] in self?.deleteRect(forRow: idx) ?? .zero },
                    label: {
                        GotooL10n.format(
                            "terminal.completion.a11y.deleteMemoryFormat",
                            defaultValue: "Delete command memory: %@",
                            item.command
                        )
                    },
                    onPress: { [weak self] in
                        self?.onDeleteRow?(idx)
                        return true
                    }
                )
                children.append(deleteProxy)
            }
        }
        return children
    }
}

@MainActor
internal final class CompletionFooterBarView: NSView {
    var mode: TerminalCompletionPopupView.Mode = .inlineSuggestions
    var typographyTier: TypographyTier = .standard

    var hintText: String {
        switch mode {
        case .inlineSuggestions:
            return GotooL10n.text(
                "terminal.completion.footer.inlineHint",
                defaultValue: "→ Accept · ⌥→ Word · ⌃N/P Select · ⌥↵ Run · Esc Hide"
            )
        case .historySearch:
            return GotooL10n.text(
                "terminal.completion.footer.historyHint",
                defaultValue: "⌃R Scope · ↑↓ Select · ↵ Insert · ⇧↵ Run · Esc Close"
            )
        }
    }

    override var isFlipped: Bool { true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { hintText }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let scale = GotooTextMetrics.resolvedBackingScale(fallback: window?.backingScaleFactor ?? 2.0)
        let font = DesignTokens.fontMicro(typographyTier == .standard ? 9.5 : 9.0)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        GotooTextMetrics.drawOpticallyCenteredText(
            hintText,
            attributes: [.font: font, .foregroundColor: theme.inkTertiary, .paragraphStyle: p],
            in: NSRect(x: 8, y: 0, width: max(20, bounds.width - 16), height: bounds.height),
            alignment: .left,
            isFlipped: true,
            backingScale: scale
        )
    }
}
