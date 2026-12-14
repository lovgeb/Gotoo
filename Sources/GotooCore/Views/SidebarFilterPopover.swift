import AppKit

/// 左侧边栏筛选专用单行输入框：
/// 1. 保持 `isScrollable == true` 与无换行单行行高，避免窄宽度下触发多行折行。
/// 2. 在 `becomeFirstResponder` 即刻同步聚焦态（而非等输入首字符），在 `textDidEndEditing` 失焦。
/// 3. 任意尺寸/字体变化后自动重校准 AppKit active field editor (`_NSKeyboardFocusClipView`)，杜绝贴顶偏移。
@MainActor
internal final class SidebarFilterTextField: NSTextField {

    var onFocusChanged: ((Bool) -> Void)?
    private(set) var isUpdatingPlaceholder = false

    override var font: NSFont? {
        didSet {
            if currentEditor() != nil {
                recenterEditorIfNeeded()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        cell = VerticallyCenteredTextFieldCell(textCell: "")
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        maximumNumberOfLines = 1
        cell?.wraps = false
        cell?.isScrollable = true
    }

    func setTruncatedPlaceholder(_ text: String, font: NSFont, color: NSColor) {
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = .byTruncatingTail
        isUpdatingPlaceholder = true
        defer { isUpdatingPlaceholder = false }
        placeholderAttributedString = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para,
            ]
        )
        if currentEditor() != nil {
            recenterEditorIfNeeded()
        }
    }

    func recenterEditorIfNeeded() {
        VerticallyCenteredTextFieldCell.recenterActiveFieldEditor(in: self)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocusChanged?(true)
            recenterEditorIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.recenterEditorIfNeeded()
            }
        }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        if !isUpdatingPlaceholder {
            onFocusChanged?(false)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if currentEditor() != nil {
            recenterEditorIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        if currentEditor() != nil {
            recenterEditorIfNeeded()
        }
    }
}

/// 侧栏筛选轻量柔和清除/关闭按钮：默认使用低对比 `inkTertiary`，悬停/按下时呈现柔和圆角胶囊反馈。
@MainActor
internal final class SidebarFilterClearButton: NSView {

    var onClick: (() -> Void)?
    var symbolName: String {
        didSet {
            if symbolName != oldValue {
                needsDisplay = true
            }
        }
    }
    var symbolPointSize: CGFloat {
        didSet {
            if symbolPointSize != oldValue {
                needsDisplay = true
            }
        }
    }
    var symbolWeight: NSFont.Weight {
        didSet {
            if symbolWeight != oldValue {
                needsDisplay = true
            }
        }
    }
    var isEnabled: Bool = true {
        didSet {
            if isEnabled != oldValue {
                needsDisplay = true
            }
        }
    }

    private var hovered = false
    private var pressed = false
    private var showsKeyboardFocusRing = false
    private var customTooltipText: String?

    override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: customTooltipText, for: self)
        }
    }

    init(
        symbol: String = "xmark.circle.fill",
        pointSize: CGFloat = 11,
        weight: NSFont.Weight = .medium,
        tooltip: String
    ) {
        self.symbolName = symbol
        self.symbolPointSize = pointSize
        self.symbolWeight = weight
        super.init(frame: .zero)
        self.toolTip = tooltip
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        if let custom = customTooltipText {
            let parsed = GotooTooltipController.parseTooltipLine(custom).label
            if !parsed.isEmpty { return parsed }
        }
        return "清除筛选"
    }
    override func accessibilityHelp() -> String? { customTooltipText }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        GotooTooltipController.shared.schedule(text: customTooltipText, for: self, anchorRect: bounds)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        needsDisplay = true
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        GotooTooltipController.shared.hide(for: self)
        guard isEnabled else { return }
        pressed = true
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool {
        isEnabled && !isCurrentEventMouseClick()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        let isKeyboardFocus = !isCurrentEventMouseClick()
        showsKeyboardFocusRing = isKeyboardFocus
        needsDisplay = true
        if isKeyboardFocus {
            GotooTooltipController.shared.showForFocus(text: customTooltipText, for: self, anchorRect: bounds)
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        GotooTooltipController.shared.hideForFocus(for: self)
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            GotooTooltipController.shared.hide(for: self)
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if isEnabled && inside {
            onClick?()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            hovered = false
            pressed = false
            GotooTooltipController.shared.hide(for: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pillSide = min(18, min(bounds.width, bounds.height))
        let pillRect = NSRect(
            x: floor((bounds.width - pillSide) / 2),
            y: floor((bounds.height - pillSide) / 2),
            width: pillSide,
            height: pillSide
        )
        let radius = pillSide / 2
        if pressed && isEnabled {
            theme.controlPressed.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius).fill()
        } else if hovered && isEnabled {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius).fill()
        }

        let tint: NSColor
        if !isEnabled {
            tint = theme.inkTertiary.scalingAlpha(by: 0.55)
        } else if pressed {
            tint = theme.inkPrimary
        } else if hovered {
            tint = theme.isIncreasedContrast ? theme.inkPrimary : theme.inkSecondary
        } else {
            tint = theme.inkTertiary
        }

        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: symbolPointSize,
            weight: symbolWeight,
            tint: tint,
            in: bounds,
            accessibilityDescription: accessibilityLabel(),
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )

        if showsKeyboardFocusRing && isEnabled && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}

/// 紧凑窄栏（62pt）底部的浮动筛选面板：避免在 62pt 栏内硬塞输入框导致折行与截断。
@MainActor
internal final class SidebarCompactFilterPopoverController: NSViewController, NSTextFieldDelegate, NSWindowDelegate {

    var onQueryChanged: ((String) -> Void)?
    var onSelectNode: ((SidebarNode) -> Void)?
    var onClearFilter: (() -> Void)?
    var onPopoverClosed: (() -> Void)?

    var isShown: Bool { panel?.isVisible == true }
    var recentlyDismissed: Bool {
        ProcessInfo.processInfo.systemUptime - lastDismissUptime < 0.22
    }
    private(set) var highlightedIndex: Int?
    var displayedNodeCount: Int { filteredItems.count }
    var panelFrame: NSRect { panel?.frame ?? .zero }
    var filterFieldForTesting: NSTextField { filterField }
    var searchInputContainerForTesting: NSView { searchBox }
    var currentTypographyTier: TypographyTier { typographyTier }

    private let panelWidth: CGFloat = 256
    private let headerHeight: CGFloat = 42
    private let footerHeight: CGFloat = 24
    private let rowHeight: CGFloat = 28
    private let maxListHeight: CGFloat = 196
    private let emptyBodyHeight: CGFloat = 72

    private var panel: CompactFilterDropdownPanel?
    private weak var anchorWindow: NSWindow?
    nonisolated(unsafe) private var parentWindowObservers: [any NSObjectProtocol] = []
    private var lastDismissUptime: TimeInterval = 0
    private var typographyTier: TypographyTier = .standard
    private var isFieldFocused = false
    private var currentQuery = ""
    private var prefilteredQuery: String?
    private var sections: [SidebarNode] = []
    private var filteredItems: [(sectionTitle: String, node: SidebarNode)] = []

    private let searchBox = BackgroundView(frame: .zero)
    private let filterIcon = GotooCenteredSymbolView(
        symbol: "line.3.horizontal.decrease",
        pointSize: 11,
        weight: .medium,
        accessibilityLabel: "筛选"
    )
    private let filterField = SidebarFilterTextField(frame: .zero)
    private let countLabel = GotooCenteredLabel(
        string: "",
        font: DesignTokens.fontMonoDigits(10, weight: .medium),
        alignment: .right
    )
    private let clearBtn = SidebarFilterClearButton(
        symbol: "xmark",
        pointSize: 9.5,
        weight: .semibold,
        tooltip: "关闭筛选 (Esc)"
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedCompactFilterListView(frame: .zero)
    private var rowViews: [CompactFilterResultRowView] = []
    private let emptyLabel = GotooCenteredLabel(
        string: "无匹配项",
        font: DesignTokens.fontSmall(11),
        alignment: .center
    )

    private let footerDivider = HairlineView(frame: .zero)
    private let hintLabel = GotooCenteredLabel(
        string: "↑↓ 选择 · ↩ 打开 · Esc 清除",
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )

    deinit {
        for obs in parentWindowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func loadView() {
        let root = CompactFilterPopupSurfaceView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 220))
        root.onDidLayout = { [weak self] in
            self?.layoutContent()
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        applyTheme()
    }

    private func setupViews() {
        let root = view
        root.wantsLayer = true

        searchBox.cornerRadius = 7
        searchBox.borderWidth = DesignTokens.strokeHairline

        let scale = DesignTokens.typography(for: typographyTier)
        filterField.font = scale.controlFont
        filterField.delegate = self
        filterField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isFieldFocused = focused
            self.updateSearchBoxAppearance()
        }

        countLabel.isHidden = true
        clearBtn.onClick = { [weak self] in
            self?.handleClearOrCloseClicked()
        }

        for v: NSView in [filterIcon, filterField, countLabel, clearBtn] {
            searchBox.addSubview(v)
        }

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.configureCompactVerticalScroller(true)

        emptyLabel.isHidden = true

        for v: NSView in [searchBox, headerDivider, scrollView, emptyLabel, footerDivider, hintLabel] {
            root.addSubview(v)
        }
    }

    private func ensurePanel() -> CompactFilterDropdownPanel {
        if let panel { return panel }
        let p = CompactFilterDropdownPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 220),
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
        p.onCancelOperation = { [weak self] in
            self?.clearAndDismiss()
        }
        panel = p
        return p
    }

    func present(
        from anchorView: NSView,
        sidebarFrameInWindow: NSRect,
        sections: [SidebarNode],
        query: String,
        filterLocally: Bool = true
    ) {
        if !isViewLoaded { _ = view }
        guard let hostWin = anchorView.window else { return }

        currentQuery = query
        prefilteredQuery = filterLocally ? nil : query
        filterField.stringValue = query
        self.sections = sections
        rebuildFilteredItems()

        let p = ensurePanel()
        p.captureHostFocus(from: hostWin)
        p.appearance = AppState.shared.resolvedTheme.appearance
        applyTheme()
        positionPanel(p, hostWindow: hostWin, anchorView: anchorView, sidebarFrameInWindow: sidebarFrameInWindow)
        attachParentWindowObservers(to: hostWin)

        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(filterField)
        if !query.isEmpty, let editor = filterField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        }
        filterField.recenterEditorIfNeeded()
        layoutContent()
    }

    func updateResults(sections: [SidebarNode], query: String, filterLocally: Bool = true) {
        self.sections = sections
        prefilteredQuery = filterLocally ? nil : query
        if filterField.currentEditor() == nil || query != currentQuery {
            currentQuery = query
            if filterField.stringValue != query {
                filterField.stringValue = query
            }
        }
        guard isViewLoaded else { return }
        rebuildFilteredItems()
        updateHeaderControls()
        resizePanelPreservingTopEdge()
        layoutContent()
    }

    func closePopover(recordOutsideDismiss: Bool = false, restoreFocus: Bool = false) {
        removeParentWindowObservers()
        guard let panel else { return }
        let wasVisible = panel.isVisible
        if wasVisible {
            if recordOutsideDismiss {
                lastDismissUptime = ProcessInfo.processInfo.systemUptime
            }
            if restoreFocus {
                panel.dismissRestoringFocus()
            } else {
                panel.clearSavedHostFocus()
                panel.orderOut(nil)
            }
        } else {
            panel.clearSavedHostFocus()
        }
        isFieldFocused = false
        updateSearchBoxAppearance()
        if wasVisible {
            onPopoverClosed?()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        closePopover(recordOutsideDismiss: true, restoreFocus: false)
    }

    func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        guard isViewLoaded else { return }
        let scale = DesignTokens.typography(for: tier)
        filterField.font = scale.controlFont
        countLabel.font = scale.microMonoFont
        hintLabel.font = scale.microFont
        emptyLabel.font = scale.metaFont
        applyTheme()
        layoutContent()
    }

    func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: typographyTier)
        panel?.appearance = theme.appearance
        (view as? CompactFilterPopupSurfaceView)?.needsDisplay = true

        filterField.font = scale.controlFont
        filterField.textColor = theme.inkPrimary
        filterField.setTruncatedPlaceholder("筛选位置、工作区、标签…", font: scale.controlFont, color: theme.inkTertiary)
        filterField.recenterEditorIfNeeded()

        countLabel.font = scale.microMonoFont
        hintLabel.font = scale.microFont
        hintLabel.textColor = theme.inkTertiary
        emptyLabel.font = scale.metaFont
        emptyLabel.textColor = theme.inkTertiary
        headerDivider.lineColor = theme.hairline
        footerDivider.lineColor = theme.hairline
        scrollView.applyThemeToScrollers()

        updateHeaderControls()
        updateSearchBoxAppearance(theme: theme)
        for row in rowViews {
            row.updateTypography(scale)
            row.applyTheme()
        }
    }

    private func updateSearchBoxAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        let hasQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isFieldFocused {
            searchBox.backgroundColor = theme.surfaceRaised
            searchBox.borderColor = theme.accent.withAlphaComponent(0.82)
            searchBox.borderWidth = 1.25
        } else if hasQuery {
            searchBox.backgroundColor = theme.controlBg
            searchBox.borderColor = theme.accent.withAlphaComponent(0.35)
            searchBox.borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        } else {
            searchBox.backgroundColor = theme.controlBg
            searchBox.borderColor = theme.hairline
            searchBox.borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        }
    }

    private func updateHeaderControls() {
        let theme = AppState.shared.resolvedTheme
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQuery = !trimmed.isEmpty

        filterIcon.tintColor = hasQuery ? theme.accent : theme.inkTertiary
        if hasQuery {
            clearBtn.symbolName = "xmark.circle.fill"
            clearBtn.symbolPointSize = 11
            clearBtn.symbolWeight = .medium
            clearBtn.toolTip = "清除筛选 (Esc)"
            countLabel.isHidden = false
            countLabel.stringValue = "\(filteredItems.count)"
            countLabel.textColor = filteredItems.isEmpty ? theme.warning : theme.inkTertiary
        } else {
            clearBtn.symbolName = "xmark"
            clearBtn.symbolPointSize = 9.5
            clearBtn.symbolWeight = .semibold
            clearBtn.toolTip = "关闭筛选 (Esc)"
            countLabel.isHidden = true
            countLabel.stringValue = ""
        }
        clearBtn.needsDisplay = true
    }

    private func rebuildFilteredItems() {
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let applyLocalFilter = !trimmed.isEmpty && (prefilteredQuery != currentQuery)
        var collected: [(sectionTitle: String, node: SidebarNode)] = []
        for section in sections {
            if section.kind == .section {
                for child in section.children where child.isSelectable {
                    if !applyLocalFilter || Self.nodeMatches(child, query: trimmed) {
                        collected.append((section.title, child))
                    }
                }
            } else if section.isSelectable {
                if !applyLocalFilter || Self.nodeMatches(section, query: trimmed) {
                    collected.append(("", section))
                }
            }
        }
        filteredItems = collected

        if filteredItems.isEmpty {
            highlightedIndex = nil
        } else if !trimmed.isEmpty {
            if let idx = highlightedIndex, idx < filteredItems.count {
                highlightedIndex = idx
            } else {
                highlightedIndex = 0
            }
        } else if let idx = highlightedIndex, idx >= filteredItems.count {
            highlightedIndex = filteredItems.count - 1
        }

        rebuildRowViews()
    }

    private static func nodeMatches(_ node: SidebarNode, query: String) -> Bool {
        if node.title.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let sub = node.subtitle, sub.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let path = node.path {
            let last = URL(fileURLWithPath: path).lastPathComponent
            if !last.isEmpty && last.localizedCaseInsensitiveContains(query) {
                return true
            }
        }
        return false
    }

    private func rebuildRowViews() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()

        let scale = DesignTokens.typography(for: typographyTier)
        for (idx, item) in filteredItems.enumerated() {
            let row = CompactFilterResultRowView(frame: .zero)
            row.configure(
                node: item.node,
                sectionTitle: item.sectionTitle,
                isKeyboardHighlighted: highlightedIndex == idx,
                typographyScale: scale
            )
            row.onSelect = { [weak self] in
                self?.activateItem(at: idx)
            }
            documentView.addSubview(row)
            rowViews.append(row)
        }
    }

    private func preferredPanelHeight() -> CGFloat {
        let listH: CGFloat
        if filteredItems.isEmpty {
            listH = emptyBodyHeight
        } else {
            let rawH = CGFloat(filteredItems.count) * rowHeight + 8
            listH = min(maxListHeight, rawH)
        }
        return min(274, headerHeight + 0.5 + listH + 0.5 + footerHeight)
    }

    private func positionPanel(
        _ panel: NSPanel,
        hostWindow: NSWindow,
        anchorView: NSView,
        sidebarFrameInWindow: NSRect
    ) {
        let refInWin = sidebarFrameInWindow.isEmpty
            ? anchorView.convert(anchorView.bounds, to: nil)
            : sidebarFrameInWindow
        let sidebarOnScreen = hostWindow.convertToScreen(refInWin)
        let visible = (hostWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxAllowedH = max(140, visible.height - 16)
        let height = min(preferredPanelHeight(), maxAllowedH)

        var x = sidebarOnScreen.maxX + 6
        if x + panelWidth > visible.maxX - 8 {
            let leftCandidate = sidebarOnScreen.minX - 6 - panelWidth
            if leftCandidate >= visible.minX + 8 {
                x = leftCandidate
            } else {
                x = max(visible.minX + 8, min(x, visible.maxX - panelWidth - 8))
            }
        }

        let minY = visible.minY + 8
        let maxY = max(minY, visible.maxY - height - 8)
        let y = min(max(round(sidebarOnScreen.minY + 4), ceil(minY)), floor(maxY))

        panel.setFrame(NSRect(x: round(x), y: y, width: panelWidth, height: round(height)), display: true)
    }

    private func resizePanelPreservingTopEdge() {
        guard let panel, panel.isVisible else { return }
        let visible = (panel.screen ?? anchorWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let currentTopY = panel.frame.maxY
        let maxHBelowTop = max(120, currentTopY - (visible.minY + 8))
        let targetH = round(min(preferredPanelHeight(), maxHBelowTop))
        let targetY = round(max(visible.minY + 8, currentTopY - targetH))
        let targetFrame = NSRect(x: panel.frame.origin.x, y: targetY, width: panelWidth, height: targetH)
        if abs(panel.frame.height - targetFrame.height) > 0.5 || abs(panel.frame.origin.y - targetFrame.origin.y) > 0.5 {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func layoutContent() {
        guard isViewLoaded else { return }
        let w = view.bounds.width
        let h = view.bounds.height
        guard w > 40, h > headerHeight + footerHeight + 10 else { return }

        let boxW = max(80, w - 16)
        let boxH: CGFloat = 26
        let boxY = h - 8 - boxH
        let boxFrame = NSRect(x: 8, y: boxY, width: boxW, height: boxH)
        if searchBox.frame != boxFrame {
            searchBox.frame = boxFrame
        }

        filterIcon.frame = NSRect(x: 8, y: 0, width: 13, height: boxH)
        let clearSide = DesignTokens.minPointerTarget
        clearBtn.frame = NSRect(x: boxW - clearSide - 1, y: floor((boxH - clearSide) / 2), width: clearSide, height: clearSide)

        let fieldRight: CGFloat
        if !countLabel.isHidden {
            let countW = max(14, ceil(countLabel.intrinsicContentSize.width) + 2)
            let cx = max(46, clearBtn.frame.minX - 4 - countW)
            countLabel.frame = NSRect(x: cx, y: 0, width: countW, height: boxH)
            fieldRight = cx - 4
        } else {
            countLabel.frame = .zero
            fieldRight = clearBtn.frame.minX - 3
        }
        let fieldFrame = NSRect(x: 26, y: 0, width: max(40, fieldRight - 26), height: boxH)
        if filterField.frame != fieldFrame {
            filterField.frame = fieldFrame
        }
        filterField.recenterEditorIfNeeded()

        headerDivider.frame = NSRect(x: 0, y: h - headerHeight - 0.5, width: w, height: 0.5)
        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: w, height: 0.5)
        hintLabel.frame = NSRect(x: 10, y: 0, width: w - 20, height: footerHeight)

        let bodyBottom = footerHeight + 0.5
        let bodyHeight = max(20, (h - headerHeight - 0.5) - bodyBottom)
        let bodyRect = NSRect(x: 0, y: bodyBottom, width: w, height: bodyHeight)

        if filteredItems.isEmpty {
            scrollView.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无侧栏项目" : "无匹配项"
            emptyLabel.frame = bodyRect
        } else {
            emptyLabel.isHidden = true
            scrollView.isHidden = false
            scrollView.frame = bodyRect

            let contentH = CGFloat(filteredItems.count) * rowHeight + 8
            documentView.frame = NSRect(x: 0, y: 0, width: w, height: max(bodyHeight, contentH))
            for (idx, row) in rowViews.enumerated() {
                row.frame = NSRect(x: 0, y: 4 + CGFloat(idx) * rowHeight, width: w, height: rowHeight)
            }
        }
    }

    private func handleClearOrCloseClicked() {
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            currentQuery = ""
            filterField.stringValue = ""
            onQueryChanged?("")
            rebuildFilteredItems()
            updateHeaderControls()
            updateSearchBoxAppearance()
            resizePanelPreservingTopEdge()
            layoutContent()
            panel?.makeFirstResponder(filterField)
            filterField.recenterEditorIfNeeded()
        } else {
            closePopover(restoreFocus: true)
        }
    }

    private func clearAndDismiss() {
        currentQuery = ""
        filterField.stringValue = ""
        onClearFilter?()
        closePopover(restoreFocus: true)
    }

    private func activateItem(at index: Int) {
        guard let item = filteredItems[safe: index] else { return }
        onSelectNode?(item.node)
        closePopover()
    }

    private func moveHighlight(delta: Int) {
        guard !filteredItems.isEmpty else {
            highlightedIndex = nil
            return
        }
        let next: Int
        if let cur = highlightedIndex {
            next = (cur + delta + filteredItems.count) % filteredItems.count
        } else {
            next = delta >= 0 ? 0 : filteredItems.count - 1
        }
        highlightedIndex = next
        for (idx, row) in rowViews.enumerated() {
            row.setKeyboardHighlighted(idx == next)
        }
        if let targetRow = rowViews[safe: next] {
            documentView.scrollToVisible(targetRow.frame.insetBy(dx: 0, dy: -4))
        }
    }

    private func attachParentWindowObservers(to hostWin: NSWindow) {
        removeParentWindowObservers()
        anchorWindow = hostWin
        let nc = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            let token = nc.addObserver(forName: name, object: hostWin, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
            }
            parentWindowObservers.append(token)
        }
    }

    private func removeParentWindowObservers() {
        for obs in parentWindowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        parentWindowObservers.removeAll()
        anchorWindow = nil
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        isFieldFocused = true
        updateSearchBoxAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if filterField.isUpdatingPlaceholder { return }
        isFieldFocused = false
        updateSearchBoxAppearance()
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = filterField.stringValue
        currentQuery = q
        onQueryChanged?(q)
        rebuildFilteredItems()
        updateHeaderControls()
        updateSearchBoxAppearance()
        resizePanelPreservingTopEdge()
        layoutContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            moveHighlight(delta: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            moveHighlight(delta: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if let idx = highlightedIndex, filteredItems[safe: idx] != nil {
                activateItem(at: idx)
            } else if !filteredItems.isEmpty {
                activateItem(at: 0)
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            clearAndDismiss()
            return true
        }
        return false
    }
}

// MARK: - 紧凑筛选弹出面板辅助视图

@MainActor
private final class CompactFilterDropdownPanel: AccessibleFloatingPanel {
}

@MainActor
private final class CompactFilterPopupSurfaceView: NSView {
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
private final class FlippedCompactFilterListView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class CompactFilterResultRowView: NSView {
    var onSelect: (() -> Void)?

    private var node: SidebarNode?
    private var isKeyboardHighlighted = false
    private var isHovered = false

    private let iconView = NSImageView()
    private let titleLabel = GotooCenteredLabel(
        string: "",
        font: DesignTokens.fontBody(12.5),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let sectionLabel = GotooCenteredLabel(
        string: "",
        font: DesignTokens.fontMicro(10),
        alignment: .right,
        lineBreakMode: .byTruncatingTail
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(sectionLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        node: SidebarNode,
        sectionTitle: String,
        isKeyboardHighlighted: Bool,
        typographyScale: TypographyScale
    ) {
        self.node = node
        self.isKeyboardHighlighted = isKeyboardHighlighted
        alphaValue = (node.kind != .tailscaleNode && node.isUnavailable) ? 0.52 : 1.0

        if let img = NSImage(systemSymbolName: node.iconName, accessibilityDescription: node.title) {
            let cfg = NSImage.SymbolConfiguration(pointSize: node.kind == .tag ? 9 : 13, weight: .medium)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            iconView.image = configured
        }
        titleLabel.font = typographyScale.sidebarItemFont
        titleLabel.stringValue = node.title

        sectionLabel.font = typographyScale.microFont
        sectionLabel.stringValue = sectionTitle
        sectionLabel.isHidden = sectionTitle.isEmpty

        applyTheme()
        needsLayout = true
        needsDisplay = true
    }

    func updateTypography(_ typographyScale: TypographyScale) {
        titleLabel.font = typographyScale.sidebarItemFont
        sectionLabel.font = typographyScale.microFont
        needsLayout = true
    }

    func setKeyboardHighlighted(_ highlighted: Bool) {
        guard isKeyboardHighlighted != highlighted else { return }
        isKeyboardHighlighted = highlighted
        applyTheme()
        needsDisplay = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        if let node {
            let locationColor = node.locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            if let locationColor {
                iconView.contentTintColor = locationColor
            } else if let tagCol = node.tagColor {
                iconView.contentTintColor = tagCol
            } else if node.kind == .tailscaleNode {
                iconView.contentTintColor = (node.isOnline == true)
                    ? theme.success
                    : theme.inkSecondary.withAlphaComponent(theme.isDark ? 0.80 : 0.85)
            } else if isKeyboardHighlighted {
                iconView.contentTintColor = theme.accent
            } else {
                iconView.contentTintColor = theme.inkSecondary
            }

            titleLabel.textColor = (node.kind == .tailscaleNode && node.isOnline == false)
                ? (theme.isDark ? theme.inkSecondary.withAlphaComponent(0.82) : theme.inkSecondary)
                : theme.inkPrimary
        }
        sectionLabel.textColor = theme.inkTertiary
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let iconSz: CGFloat = node?.kind == .tag ? 10 : 14
        iconView.frame = NSRect(
            x: 12 + (14 - iconSz) / 2,
            y: round(((h - iconSz) / 2) * 2) / 2,
            width: iconSz,
            height: iconSz
        )

        let textX: CGFloat = 33
        let rightPad: CGFloat = 12
        var titleRight = w - rightPad
        if !sectionLabel.isHidden {
            let secW = min(64, ceil(sectionLabel.intrinsicContentSize.width) + 4)
            let secX = max(textX + 60, w - rightPad - secW)
            sectionLabel.frame = NSRect(x: secX, y: 0, width: max(0, w - rightPad - secX), height: h)
            titleRight = secX - 6
        } else {
            sectionLabel.frame = .zero
        }
        titleLabel.frame = NSRect(x: textX, y: 0, width: max(40, titleRight - textX), height: h)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 6, dy: 1)
        let path = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
        if isKeyboardHighlighted {
            theme.accentSoft.setFill()
            path.fill()
        } else if isHovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}
