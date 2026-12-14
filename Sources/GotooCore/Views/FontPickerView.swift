import AppKit

public enum FontPickerMode: Sendable {
    case ui
    case terminal
}

// MARK: - 字体选择器按钮（与 GotooPopUpButton 统一视觉与光学居中规范）

@MainActor
public final class GotooFontPickerButton: NSView {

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
        toolTip = "选择系统已安装字体（空格 / ↵ 展开）"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 220, height: 26)
    }

    public func applyTheme() {
        activePopover?.applyTheme()
        needsDisplay = true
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
        mode == .terminal ? "终端字体" : "界面字体"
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
            pop.closePopover()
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

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let title = SystemFontCatalog.displayTitle(for: selectedFamily, isTerminal: mode == .terminal)
        let labelFont: NSFont = {
            if selectedFamily.isEmpty || !SystemFontCatalog.isFamilyInstalled(selectedFamily) {
                return DesignTokens.fontSmall(12)
            }
            return SystemFontCatalog.resolveFont(
                familyName: selectedFamily,
                size: 12,
                weight: .regular,
                monospacedFallback: mode == .terminal
            )
        }()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: theme.inkPrimary,
        ]
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            title,
            attributes: attrs,
            in: NSRect(x: 10, y: 0, width: max(20, bounds.width - 32), height: bounds.height),
            isFlipped: false,
            backingScale: scale
        )

        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.up.chevron.down",
            pointSize: 10,
            weight: .medium,
            tint: theme.inkSecondary,
            in: NSRect(x: bounds.width - 22, y: textMidY - bounds.height / 2, width: 14, height: bounds.height),
            backingScale: scale,
            isFlipped: false
        )
    }
}

// MARK: - 可搜索系统字体弹出面板

@MainActor
public final class FontPickerPopoverController: NSViewController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {

    public var onSelectFont: ((String) -> Void)?
    public var onClosed: (() -> Void)?

    public let mode: FontPickerMode
    public private(set) var selectedFamily: String
    public private(set) var monospaceOnly: Bool

    private var panel: FontPickerDropdownPanel?
    private weak var anchorView: NSView?

    private let panelWidth: CGFloat = 320
    private let panelHeight: CGFloat = 368

    private let searchField = GotooCapsuleSearchField(frame: .zero)
    private let filterPill = GotooSegmentedPill(titles: ["等宽字体", "全部字体"])
    private let countLabel = NSTextField(labelWithString: "")
    private let topHairline = HairlineView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let tableView = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: "未找到匹配的系统字体")
    private let bottomHairline = HairlineView(frame: .zero)
    private let footerHintsLabel = NSTextField(labelWithString: "↑↓ 选择 · ↵ 应用 · ⌘⌫ 恢复默认 · Esc 关闭")

    private var allOptions: [SystemFontOption] = []
    private var filteredOptions: [SystemFontOption] = []
    private var currentQuery: String = ""
    private var highlightedIndex: Int = 0

    public var isShown: Bool { panel?.isVisible == true }
    public var filteredOptionsForTesting: [SystemFontOption] { filteredOptions }
    public var highlightedIndexForTesting: Int { highlightedIndex }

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
        let surface = FontPickerSurfaceView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        surface.onDidLayout = { [weak self] in
            self?.layoutContent()
        }
        view = surface
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        reloadOptions(forceRefresh: true)
        applyTheme()
    }

    private func setupViews() {
        searchField.placeholderString = "搜索系统已安装字体（中/英文）…"
        searchField.onTextChanged = { [weak self] query in
            self?.applySearchQuery(query)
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
        col.width = panelWidth - 20
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.rowHeight = 34
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(tableClicked)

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

    private func layoutContent() {
        let W = view.bounds.width
        let H = view.bounds.height
        let pad: CGFloat = 12
        var curTop = H - pad

        searchField.frame = NSRect(x: pad, y: curTop - 26, width: W - pad * 2, height: 26)
        curTop -= 26 + 8

        if mode == .terminal {
            let pillW: CGFloat = 152
            filterPill.isHidden = false
            filterPill.frame = NSRect(x: pad, y: curTop - 24, width: pillW, height: 24)
            countLabel.frame = NSRect(x: pad + pillW + 8, y: curTop - 20, width: W - pad * 2 - pillW - 8, height: 15)
            curTop -= 24 + 8
        } else {
            filterPill.isHidden = true
            countLabel.frame = NSRect(x: pad, y: curTop - 15, width: W - pad * 2, height: 15)
            curTop -= 15 + 6
        }

        topHairline.frame = NSRect(x: pad, y: curTop - 1, width: W - pad * 2, height: 1)
        curTop -= 5

        let footerH: CGFloat = 24
        bottomHairline.frame = NSRect(x: pad, y: footerH, width: W - pad * 2, height: 1)
        footerHintsLabel.frame = NSRect(x: pad, y: 5, width: W - pad * 2, height: 14)

        let listBottom = footerH + 4
        let listHeight = max(80, curTop - listBottom)
        scrollView.frame = NSRect(x: 6, y: listBottom, width: W - 12, height: listHeight)
        if let col = tableView.tableColumns.first {
            col.width = max(120, W - 24)
        }
        emptyLabel.frame = NSRect(x: pad, y: listBottom + floor(listHeight / 2) - 9, width: W - pad * 2, height: 18)
    }

    public func present(from positioningView: NSView) {
        anchorView = positioningView
        _ = view  // 触发 viewDidLoad
        reloadOptions(forceRefresh: false)
        let p = ensurePanel()
        p.appearance = AppState.shared.resolvedTheme.appearance
        applyTheme()
        positionPanel(p, relativeTo: positioningView, size: NSSize(width: panelWidth, height: panelHeight))
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(searchField.textField)
        scrollHighlightedIntoView()
    }

    public func closePopover() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        onClosed?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        closePopover()
    }

    private func ensurePanel() -> FontPickerDropdownPanel {
        if let panel { return panel }
        let p = FontPickerDropdownPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self
        p.contentView = view
        p.onKeyAction = { [weak self] action in
            self?.handlePanelKeyAction(action) ?? false
        }
        panel = p
        return p
    }

    private func positionPanel(_ panel: NSPanel, relativeTo anchor: NSView, size: NSSize) {
        guard let hostWin = anchor.window else {
            panel.setContentSize(size)
            panel.center()
            return
        }
        let anchorInWin = anchor.convert(anchor.bounds, to: nil)
        let anchorOnScreen = hostWin.convertToScreen(anchorInWin)
        var x = anchorOnScreen.maxX - size.width
        var y = anchorOnScreen.minY - 4 - size.height

        if let visible = (hostWin.screen ?? NSScreen.main)?.visibleFrame {
            x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
            if y < visible.minY + 8 {
                y = min(visible.maxY - size.height - 8, anchorOnScreen.maxY + 4)
            }
        }
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
    }

    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        panel?.appearance = theme.appearance
        (view as? FontPickerSurfaceView)?.needsDisplay = true
        searchField.applyTheme()
        filterPill.applyTheme()
        countLabel.textColor = theme.inkTertiary
        topHairline.lineColor = theme.hairline
        bottomHairline.lineColor = theme.hairline
        emptyLabel.textColor = theme.inkTertiary
        footerHintsLabel.textColor = theme.inkTertiary
        scrollView.applyThemeToScrollers()
        tableView.reloadData()
    }

    public func applySearchQueryForTesting(_ query: String) {
        _ = view
        searchField.stringValue = query
        applySearchQuery(query)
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
        reloadOptions(forceRefresh: false)
    }

    private func reloadOptions(forceRefresh: Bool) {
        switch mode {
        case .ui:
            allOptions = SystemFontCatalog.uiFontOptions(forceRefresh: forceRefresh)
        case .terminal:
            allOptions = SystemFontCatalog.terminalFontOptions(monospaceOnly: monospaceOnly, forceRefresh: forceRefresh)
        }
        applySearchQuery(currentQuery)
    }

    private func applySearchQuery(_ query: String) {
        currentQuery = query
        filteredOptions = SystemFontCatalog.filter(allOptions, query: query)
        emptyLabel.isHidden = !filteredOptions.isEmpty
        let totalInstalled = max(0, allOptions.count - (allOptions.first?.isSystemDefault == true ? 1 : 0))
        let shownInstalled = filteredOptions.filter { !$0.isSystemDefault }.count
        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            countLabel.stringValue = "\(totalInstalled) 款系统字体"
        } else {
            countLabel.stringValue = "匹配 \(shownInstalled) / \(totalInstalled)"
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
    }

    private func scrollHighlightedIntoView() {
        guard filteredOptions.indices.contains(highlightedIndex) else { return }
        tableView.scrollRowToVisible(highlightedIndex)
    }

    private func handlePanelKeyAction(_ action: FontPickerDropdownPanel.KeyAction) -> Bool {
        if (searchField.textField.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            return false
        }
        switch action {
        case .moveDown:
            guard !filteredOptions.isEmpty else { return true }
            highlightedIndex = min(filteredOptions.count - 1, max(0, highlightedIndex + 1))
            updateVisibleRowHighlights()
            scrollHighlightedIntoView()
            return true
        case .moveUp:
            guard !filteredOptions.isEmpty else { return true }
            highlightedIndex = max(0, highlightedIndex - 1)
            updateVisibleRowHighlights()
            scrollHighlightedIntoView()
            return true
        case .confirm:
            confirmSelection(at: highlightedIndex)
            return true
        case .resetDefault:
            selectedFamily = ""
            onSelectFont?("")
            closePopover()
            return true
        case .cancel:
            closePopover()
            return true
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
        closePopover()
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredOptions.count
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
        return cell
    }
}

// MARK: - 内部弹出窗口、表面与行视图

@MainActor
private final class FontPickerDropdownPanel: NSPanel {
    enum KeyAction {
        case moveUp
        case moveDown
        case confirm
        case resetDefault
        case cancel
    }

    var onKeyAction: ((KeyAction) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch event.keyCode {
            case 125:  // Down
                if onKeyAction?(.moveDown) == true { return }
            case 126:  // Up
                if onKeyAction?(.moveUp) == true { return }
            case 36, 76:  // Return / Keypad Enter
                if onKeyAction?(.confirm) == true { return }
            case 53:  // Escape
                if onKeyAction?(.cancel) == true { return }
            case 51 where flags == .command:  // ⌘⌫
                if onKeyAction?(.resetDefault) == true { return }
            default:
                break
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class FontPickerSurfaceView: NSView {
    var onDidLayout: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusCard
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        onDidLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusCard

        let outerRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: radius, yRadius: radius)
        theme.surfaceRaised.setFill()
        outerPath.fill()

        outerPath.lineWidth = DesignTokens.strokeHairline
        theme.sheetOuterStroke.setStroke()
        outerPath.stroke()

        if theme.isDark {
            let innerRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            innerPath.lineWidth = 1.0
            theme.sheetInnerStroke.setStroke()
            innerPath.stroke()
        }
    }
}

@MainActor
private final class FontOptionRowCell: NSView {

    private let checkIcon = GotooCenteredSymbolView(symbol: "checkmark", pointSize: 10.5, weight: .semibold, accessibilityLabel: "已选中")
    private let titleLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let monoBadgeBg = BackgroundView(frame: .zero)
    private let monoBadgeLabel = NSTextField(labelWithString: "等宽")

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

        monoBadgeBg.cornerRadius = 4
        monoBadgeBg.borderWidth = 0.5
        let badgeCell = OpticallyCenteredTextFieldCell(textCell: "等宽")
        badgeCell.alignment = .center
        monoBadgeLabel.cell = badgeCell
        monoBadgeLabel.font = DesignTokens.fontMicro(9.5)
        monoBadgeLabel.alignment = .center
        monoBadgeBg.addSubview(monoBadgeLabel)

        addSubview(checkIcon)
        addSubview(titleLabel)
        addSubview(secondaryLabel)
        addSubview(monoBadgeBg)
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

        titleLabel.stringValue = option.displayName
        titleLabel.font =
            option.isSystemDefault
            ? (isTerminal ? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium) : NSFont.systemFont(ofSize: 12.5, weight: .medium))
            : SystemFontCatalog.resolveFont(
                familyName: option.familyName,
                size: 13,
                weight: .regular,
                monospacedFallback: isTerminal
            )
        titleLabel.textColor = isSelected ? theme.accent : theme.inkPrimary

        secondaryLabel.font = DesignTokens.fontSmall(10.5)
        secondaryLabel.textColor = theme.inkTertiary
        if option.isSystemDefault {
            secondaryLabel.stringValue = isTerminal ? "系统等宽" : "系统默认"
        } else {
            secondaryLabel.stringValue = option.secondaryName ?? ""
        }
        secondaryLabel.isHidden = secondaryLabel.stringValue.isEmpty

        monoBadgeBg.isHidden = !showMonoBadge
        monoBadgeBg.backgroundColor = theme.accentSoft
        monoBadgeBg.borderColor = theme.accent.withAlphaComponent(0.28)
        monoBadgeLabel.font = DesignTokens.fontMicro(9.5)
        monoBadgeLabel.textColor = theme.accent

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
            let badgeW: CGFloat = 30
            let badgeH: CGFloat = 16
            rightEdge -= badgeW
            monoBadgeBg.frame = NSRect(x: rightEdge, y: floor((H - badgeH) / 2), width: badgeW, height: badgeH)
            monoBadgeLabel.frame = NSRect(x: 0, y: 0, width: badgeW, height: badgeH)
            rightEdge -= 6
        }

        if !secondaryLabel.isHidden {
            let secW = min(105, ceil(secondaryLabel.intrinsicContentSize.width) + 2)
            rightEdge -= secW
            secondaryLabel.frame = NSRect(x: rightEdge, y: 0, width: secW, height: H)
            rightEdge -= 6
        }

        let titleX: CGFloat = 26
        let titleW = max(60, rightEdge - titleX)
        titleLabel.frame = NSRect(x: titleX, y: 0, width: titleW, height: H)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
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

    public var mode: FontPickerMode
    public var familyName: String {
        didSet { needsDisplay = true }
    }
    public var fontSize: CGFloat {
        didSet { needsDisplay = true }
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

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        (mode == .terminal ? theme.surfaceBackground : theme.controlBg).setFill()
        path.fill()
        theme.hairline.scalingAlpha(by: 0.85).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let badgeText = mode == .terminal ? "终端预览" : "界面预览"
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

        let sampleText =
            mode == .terminal
            ? "$ ls -la ~/Gotoo  # 0O 1lI 中文等宽对齐"
            : "Gotoo 文件管理 · AaBbCc 0123456789 清晰排版"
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
