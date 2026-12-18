import AppKit

/// 侧栏与底栏检索轻量柔和清除/关闭按钮：默认使用低对比 `inkTertiary`，悬停/按下时呈现柔和圆角胶囊反馈。
@MainActor
internal final class SidebarSearchClearButton: GotooFocusableView {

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

    override var isKeyboardFocusable: Bool { isEnabled }
    override var focusRingCornerRadius: CGFloat { min(bounds.width, bounds.height) / 2 }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 53 && isEnabled {
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        if let custom = customTooltipText {
            let parsed = GotooTooltipController.parseTooltipLine(custom).label
            if !parsed.isEmpty { return parsed }
        }
        return "清除搜索"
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
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        guard isEnabled else { return }
        pressed = true
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        if showsKeyboardFocusRing {
            GotooTooltipController.shared.showForFocus(text: customTooltipText, for: self, anchorRect: bounds)
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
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

        drawKeyboardFocusRingIfNeeded()
    }
}

/// 紧凑侧栏（62pt）与隐藏侧栏底栏左下角共用的浮动搜索弹出对话框：
/// 避免在窄栏内硬塞输入框导致折行与截断，提供作用域切换与常用搜索语法快捷筹码。
@MainActor
internal final class CompactSearchPopoverController: NSViewController, NSTextFieldDelegate, NSWindowDelegate {

    enum Placement {
        case beside(sidebarFrameInWindow: NSRect)
        case above
    }

    var onQueryChanged: ((String, SearchScope) -> Void)?
    var onSubmitSearch: ((String, SearchScope) -> Void)?
    var onExitSearch: (() -> Void)?
    var onScopeChanged: ((SearchScope) -> Void)?
    var onMatchContentChanged: ((Bool) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onPopoverClosed: (() -> Void)?

    var isShown: Bool { panelHost.isShown }
    var panelForTesting: NSPanel? { panelHost.panel }
    var recentlyDismissed: Bool {
        panelHost.recentlyDismissed(within: 0.22)
    }
    var panelFrame: NSRect { panelHost.panelFrame }
    var searchFieldForTesting: GotooFocusAwareTextField { searchField }
    var searchInputContainerForTesting: NSView { searchBox }
    var currentTypographyTier: TypographyTier { typographyTier }
    var searchDebounceInterval: TimeInterval = AppState.isRunningUnitTests ? 0 : 0.25
    var visibleScopeTitlesForTesting: [String] {
        [folderScopeBtn, spotlightScopeBtn, remoteScopeBtn].filter { !$0.isHidden }.map(\.title)
    }
    var isContentToggleHiddenForTesting: Bool { contentToggleBtn.isHidden }

    private let panelWidth: CGFloat = 288
    private let headerHeight: CGFloat = 42
    private let scopeRowHeight: CGFloat = 32
    private let chipsRowHeight: CGFloat = 28
    private let footerHeight: CGFloat = 24
    private var panelHeight: CGFloat {
        headerHeight + 0.5 + scopeRowHeight + chipsRowHeight + 0.5 + footerHeight
    }

    private let panelHost = FloatingPopoverPanelHost()
    private var typographyTier: TypographyTier = .standard
    private var isFieldFocused = false
    private var currentQuery = ""
    private var currentScope: SearchScope = .currentFolder
    private var currentMatchContent = false
    private var searchBackend: PaneSearchBackend = .local
    nonisolated(unsafe) private var searchDebounceWorkItem: DispatchWorkItem?
    private var pendingDebouncedSearch: (query: String, scope: SearchScope)?

    private let searchBox = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 11,
        weight: .medium,
        accessibilityLabel: "搜索"
    )
    private let searchField = GotooFocusAwareTextField(frame: .zero)
    private let clearBtn = SidebarSearchClearButton(
        symbol: "xmark",
        pointSize: 9.5,
        weight: .semibold,
        tooltip: "关闭搜索 (Esc)"
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let folderScopeBtn = GotooPillButton(
        title: "当前文件夹",
        style: .ghost,
        tooltip: "仅搜索当前目录及子目录",
        isToggleable: true
    )
    private let spotlightScopeBtn = GotooPillButton(
        title: "全盘 Spotlight",
        style: .ghost,
        tooltip: "全局 Spotlight 检索",
        isToggleable: true
    )
    private let contentToggleBtn = GotooPillButton(
        title: "包含内容",
        style: .ghost,
        tooltip: "同时匹配文件正文内容",
        isToggleable: true
    )
    private let remoteScopeBtn = GotooPillButton(
        title: "远程目录",
        style: .neutral,
        tooltip: "搜索远程服务器当前目录",
        isToggleable: true
    )

    private let chipSpecs: [(title: String, token: String, tooltip: String)] = [
        ("PDF", "ext:pdf", "追加条件 ext:pdf"),
        ("图片", "kind:image", "追加条件 kind:image"),
        ("近7天", "modified:7d", "追加条件 modified:7d"),
        ("大文件", "size:>10MB", "追加条件 size:>10MB"),
    ]
    private var quickChipButtons: [GotooPillButton] = []

    private let footerDivider = HairlineView(frame: .zero)
    private let hintLabel = NSTextField.gotooOpticallyCenteredLabel(
        "↩ 搜索 · Esc 清除/关闭",
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )

    deinit {
        searchDebounceWorkItem?.cancel()
    }

    override func loadView() {
        let root = FloatingPopoverSurfaceView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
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

        searchBox.cornerRadius = DesignTokens.radiusControl
        searchBox.borderWidth = DesignTokens.strokeHairline

        let scale = DesignTokens.typography(for: typographyTier)
        searchField.font = scale.controlFont
        searchField.delegate = self
        searchField.setAccessibilityLabel("搜索文件")
        searchField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isFieldFocused = focused
            self.updateSearchBoxAppearance()
            self.onFocusChanged?(focused)
        }

        clearBtn.onClick = { [weak self] in
            self?.handleClearOrCloseClicked()
        }

        for v: NSView in [searchIcon, searchField, clearBtn] {
            searchBox.addSubview(v)
        }

        folderScopeBtn.cornerRadius = DesignTokens.radiusControl
        folderScopeBtn.horizontalPadding = 8
        folderScopeBtn.verticalPadding = 3
        folderScopeBtn.target = self
        folderScopeBtn.action = #selector(folderScopeClicked)

        spotlightScopeBtn.cornerRadius = DesignTokens.radiusControl
        spotlightScopeBtn.horizontalPadding = 8
        spotlightScopeBtn.verticalPadding = 3
        spotlightScopeBtn.target = self
        spotlightScopeBtn.action = #selector(spotlightScopeClicked)

        contentToggleBtn.cornerRadius = DesignTokens.radiusControl
        contentToggleBtn.horizontalPadding = 8
        contentToggleBtn.verticalPadding = 3
        contentToggleBtn.target = self
        contentToggleBtn.action = #selector(contentToggleClicked)

        remoteScopeBtn.cornerRadius = DesignTokens.radiusControl
        remoteScopeBtn.horizontalPadding = 8
        remoteScopeBtn.verticalPadding = 3
        remoteScopeBtn.isToggledOn = true
        remoteScopeBtn.isEnabled = false
        remoteScopeBtn.isHidden = true

        quickChipButtons = chipSpecs.enumerated().map { idx, spec in
            let btn = GotooPillButton(title: spec.title, style: .neutral, tooltip: spec.tooltip)
            btn.cornerRadius = 9
            btn.horizontalPadding = 7
            btn.verticalPadding = 2
            btn.tag = idx
            btn.target = self
            btn.action = #selector(quickChipClicked(_:))
            return btn
        }

        for v: NSView in [
            searchBox, headerDivider, folderScopeBtn, spotlightScopeBtn, contentToggleBtn, remoteScopeBtn,
            footerDivider, hintLabel,
        ] {
            root.addSubview(v)
        }
        for btn in quickChipButtons {
            root.addSubview(btn)
        }
    }

    private func ensurePanel() -> FloatingPopoverPanel {
        panelHost.ensurePanel(
            initialSize: NSSize(width: panelWidth, height: panelHeight),
            contentView: view,
            delegate: self
        ) { [weak self] p in
            p.onCancelOperation = { [weak self] in
                self?.clearAndExit()
            }
        }
    }

    func present(
        from anchorView: NSView,
        placement: Placement,
        query: String,
        scope: SearchScope,
        matchContent: Bool,
        searchBackend: PaneSearchBackend
    ) {
        if !isViewLoaded { _ = view }
        guard let hostWin = anchorView.window else { return }

        cancelPendingSearchDebounce()
        currentQuery = query
        currentScope = searchBackend.normalizedScope(scope)
        currentMatchContent = searchBackend.allowsMatchContent ? matchContent : false
        self.searchBackend = searchBackend
        searchField.stringValue = query

        let p = ensurePanel()
        p.appearance = AppState.shared.resolvedTheme.appearance
        applyTheme()
        switch placement {
        case .beside(let sidebarFrameInWindow):
            panelHost.positionBesideAnchor(
                anchorView,
                referenceFrameInWindow: sidebarFrameInWindow,
                width: panelWidth,
                preferredHeight: panelHeight
            )
        case .above:
            panelHost.positionAboveAnchor(
                anchorView,
                size: NSSize(width: panelWidth, height: panelHeight),
                alignment: .leading,
                gap: 6
            )
        }
        panelHost.attachParentWindowObservers(to: hostWin) { [weak self] in
            self?.closePopover(reason: .hostWindowEvent)
        }

        panelHost.present(from: hostWin, stealFocus: true, initialFirstResponder: searchField)
        if !query.isEmpty, let editor = searchField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: 0, length: editor.string.utf16.count)
        }
        searchField.recenterEditorIfNeeded()
        layoutContent()
    }

    func present(
        from anchorView: NSView,
        placement: Placement,
        query: String,
        scope: SearchScope,
        matchContent: Bool,
        isRemotePane: Bool
    ) {
        present(
            from: anchorView,
            placement: placement,
            query: query,
            scope: scope,
            matchContent: matchContent,
            searchBackend: isRemotePane ? .remote : .local
        )
    }

    func updateState(query: String, scope: SearchScope, matchContent: Bool, searchBackend: PaneSearchBackend) {
        self.searchBackend = searchBackend
        currentScope = searchBackend.normalizedScope(scope)
        currentMatchContent = searchBackend.allowsMatchContent ? matchContent : false
        if searchField.currentEditor() == nil || query != currentQuery {
            currentQuery = query
            if searchField.stringValue != query {
                searchField.stringValue = query
            }
        }
        guard isViewLoaded else { return }
        updateHeaderControls()
        updateScopeButtons()
        updateSearchBoxAppearance()
        layoutContent()
    }

    func updateState(query: String, scope: SearchScope, matchContent: Bool, isRemotePane: Bool) {
        updateState(
            query: query,
            scope: scope,
            matchContent: matchContent,
            searchBackend: isRemotePane ? .remote : .local
        )
    }

    func closePopover(
        reason: FloatingPopoverPanelHost.DismissReason = .hostWindowEvent,
        recordOutsideDismiss: Bool = false
    ) {
        if reason == .userKeyboard {
            cancelPendingSearchDebounce()
        } else {
            flushPendingSearchDebounce()
        }
        let hadPanel = panelHost.panel != nil
        let wasVisible = panelHost.dismiss(
            reason: reason,
            recordDismissal: recordOutsideDismiss
        )
        guard hadPanel else { return }
        if isFieldFocused {
            isFieldFocused = false
            onFocusChanged?(false)
        }
        updateSearchBoxAppearance()
        if wasVisible {
            onPopoverClosed?()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        closePopover(reason: .outsideClick, recordOutsideDismiss: true)
    }

    func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        guard isViewLoaded else { return }
        applyTheme()
        layoutContent()
    }

    func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: typographyTier)
        panelHost.applyTheme(theme, surfaceView: view)

        searchField.font = scale.controlFont
        searchField.textColor = theme.inkPrimary
        let focusSC = AppState.shared.binding(for: .focusSearch).displayString
        searchField.toolTip = focusSC.isEmpty ? "支持 ext: kind: -排除" : "支持 ext: kind: -排除 (\(focusSC))"
        searchField.setTruncatedPlaceholder("搜索文件… 支持 ext: kind: -排除", font: scale.controlFont, color: theme.inkTertiary)
        searchField.recenterEditorIfNeeded()

        for btn in [folderScopeBtn, spotlightScopeBtn, contentToggleBtn, remoteScopeBtn] {
            btn.font = scale.microFont
            btn.needsDisplay = true
        }
        for chip in quickChipButtons {
            chip.font = scale.microFont
            chip.needsDisplay = true
        }

        hintLabel.font = scale.microFont
        hintLabel.textColor = theme.inkTertiary
        headerDivider.lineColor = theme.hairline
        footerDivider.lineColor = theme.hairline

        updateHeaderControls()
        updateScopeButtons()
        updateSearchBoxAppearance(theme: theme)
    }

    private func updateSearchBoxAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        let hasQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isFieldFocused {
            searchBox.backgroundColor = theme.surfaceRaised
            searchBox.borderColor = theme.accent.withAlphaComponent(0.85)
            searchBox.borderWidth = 1.25
        } else if hasQuery {
            searchBox.backgroundColor = theme.controlBg
            searchBox.borderColor = theme.accent.withAlphaComponent(0.35)
            searchBox.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        } else {
            searchBox.backgroundColor = theme.controlBg
            searchBox.borderColor = theme.hairline
            searchBox.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
    }

    private func updateHeaderControls() {
        let theme = AppState.shared.resolvedTheme
        let hasQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        searchIcon.tintColor = hasQuery ? theme.accent : theme.inkTertiary
        if hasQuery {
            clearBtn.symbolName = "xmark.circle.fill"
            clearBtn.symbolPointSize = 11
            clearBtn.symbolWeight = .medium
            clearBtn.toolTip = "清除搜索 (Esc)"
        } else {
            clearBtn.symbolName = "xmark"
            clearBtn.symbolPointSize = 9.5
            clearBtn.symbolWeight = .semibold
            clearBtn.toolTip = "关闭搜索 (Esc)"
        }
        clearBtn.needsDisplay = true
    }

    private func updateScopeButtons() {
        switch searchBackend {
        case .remote:
            folderScopeBtn.isHidden = true
            spotlightScopeBtn.isHidden = true
            contentToggleBtn.isHidden = true
            remoteScopeBtn.title = GotooL10n.text("search.scope.remoteDir.title", defaultValue: "Remote Folder")
            remoteScopeBtn.toolTip = GotooL10n.text("search.scope.remoteDir.tooltip", defaultValue: "Search current remote server folder")
            remoteScopeBtn.setAccessibilityLabel(GotooL10n.text("search.scope.remoteDir.accessibility", defaultValue: "Search scope Remote Folder"))
            remoteScopeBtn.isHidden = false
            remoteScopeBtn.isToggledOn = true
        case .cloud:
            folderScopeBtn.isHidden = true
            spotlightScopeBtn.isHidden = true
            contentToggleBtn.isHidden = true
            remoteScopeBtn.title = GotooL10n.text("search.scope.cloud.title", defaultValue: "Cloud")
            remoteScopeBtn.toolTip = GotooL10n.text("search.scope.cloud.tooltip", defaultValue: "Search current cloud drive")
            remoteScopeBtn.setAccessibilityLabel(GotooL10n.text("search.scope.cloud.accessibility", defaultValue: "Search scope Cloud"))
            remoteScopeBtn.isHidden = false
            remoteScopeBtn.isToggledOn = true
        case .local:
            remoteScopeBtn.isHidden = true
            folderScopeBtn.isHidden = false
            spotlightScopeBtn.isHidden = false
            contentToggleBtn.isHidden = false
            let activeScope: SearchScope = (currentScope == .spotlight || currentScope == .semantic) ? .spotlight : .currentFolder
            folderScopeBtn.isToggledOn = (activeScope == .currentFolder)
            spotlightScopeBtn.isToggledOn = (activeScope == .spotlight)
            contentToggleBtn.isToggledOn = currentMatchContent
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

        searchIcon.frame = NSRect(x: 8, y: 0, width: 13, height: boxH)
        let clearSide = DesignTokens.minPointerTarget
        clearBtn.frame = NSRect(x: boxW - clearSide - 1, y: floor((boxH - clearSide) / 2), width: clearSide, height: clearSide)
        let fieldRight = clearBtn.frame.minX - 3
        let fieldFrame = NSRect(x: 26, y: 0, width: max(40, fieldRight - 26), height: boxH)
        if searchField.frame != fieldFrame {
            searchField.frame = fieldFrame
        }
        searchField.recenterEditorIfNeeded()

        let headerDivY = h - headerHeight - 0.5
        headerDivider.frame = NSRect(x: 0, y: headerDivY, width: w, height: 0.5)

        let scopeY = headerDivY - scopeRowHeight + floor((scopeRowHeight - 24) / 2)
        var sx: CGFloat = 8
        if !searchBackend.allowsScopeSelection {
            let rw = ceil(remoteScopeBtn.intrinsicContentSize.width)
            remoteScopeBtn.frame = NSRect(x: sx, y: scopeY, width: rw, height: 24)
        } else {
            for btn in [folderScopeBtn, spotlightScopeBtn] {
                let bw = ceil(btn.intrinsicContentSize.width)
                btn.frame = NSRect(x: sx, y: scopeY, width: bw, height: 24)
                sx += bw + 4
            }
            let cw = ceil(contentToggleBtn.intrinsicContentSize.width)
            contentToggleBtn.frame = NSRect(x: max(sx, w - 8 - cw), y: scopeY, width: cw, height: 24)
        }

        let chipsY = headerDivY - scopeRowHeight - chipsRowHeight + floor((chipsRowHeight - 22) / 2)
        var cx: CGFloat = 8
        for chip in quickChipButtons {
            let cw = ceil(chip.intrinsicContentSize.width)
            chip.frame = NSRect(x: cx, y: chipsY, width: cw, height: 22)
            cx += cw + 5
        }

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: w, height: 0.5)
        hintLabel.frame = NSRect(x: 10, y: 0, width: w - 20, height: footerHeight)
    }

    @objc private func folderScopeClicked() {
        selectScope(.currentFolder)
    }

    @objc private func spotlightScopeClicked() {
        selectScope(.spotlight)
    }

    @objc private func contentToggleClicked() {
        guard searchBackend.allowsMatchContent else { return }
        currentMatchContent.toggle()
        updateScopeButtons()
        onMatchContentChanged?(currentMatchContent)
    }

    @objc private func quickChipClicked(_ sender: NSButton) {
        guard let spec = chipSpecs[safe: sender.tag] else { return }
        appendQuickToken(spec.token)
    }

    private func selectScope(_ scope: SearchScope) {
        guard searchBackend.allowsScopeSelection, currentScope != scope else { return }
        currentScope = scope
        updateScopeButtons()
        onScopeChanged?(scope)
    }

    private func appendQuickToken(_ token: String) {
        cancelPendingSearchDebounce()
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let next: String
        if trimmed.isEmpty {
            next = token
        } else if trimmed.components(separatedBy: .whitespacesAndNewlines).contains(token) {
            next = trimmed
        } else {
            next = "\(trimmed) \(token)"
        }
        currentQuery = next
        searchField.stringValue = next
        updateHeaderControls()
        updateSearchBoxAppearance()
        onQueryChanged?(next, currentScope)
        panelHost.panel?.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        }
        searchField.recenterEditorIfNeeded()
    }

    private func handleClearOrCloseClicked() {
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            cancelPendingSearchDebounce()
            currentQuery = ""
            searchField.stringValue = ""
            onQueryChanged?("", currentScope)
            updateHeaderControls()
            updateSearchBoxAppearance()
            panelHost.panel?.makeFirstResponder(searchField)
            searchField.recenterEditorIfNeeded()
        } else {
            closePopover(reason: .userKeyboard)
        }
    }

    private func clearAndExit() {
        cancelPendingSearchDebounce()
        currentQuery = ""
        searchField.stringValue = ""
        onExitSearch?()
        closePopover(reason: .userKeyboard)
    }

    private func cancelPendingSearchDebounce() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        pendingDebouncedSearch = nil
    }

    private func flushPendingSearchDebounce() {
        guard let pending = pendingDebouncedSearch else { return }
        cancelPendingSearchDebounce()
        onQueryChanged?(pending.query, pending.scope)
    }

    private func scheduleDebouncedSearch(_ query: String, scope: SearchScope) {
        cancelPendingSearchDebounce()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchDebounceInterval <= 0 {
            onQueryChanged?(query, scope)
            return
        }
        pendingDebouncedSearch = (query: query, scope: scope)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.searchDebounceWorkItem = nil
                let pending = self.pendingDebouncedSearch ?? (query: query, scope: scope)
                self.pendingDebouncedSearch = nil
                self.onQueryChanged?(pending.query, pending.scope)
            }
        }
        searchDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + searchDebounceInterval, execute: work)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        isFieldFocused = true
        updateSearchBoxAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if searchField.isUpdatingPlaceholder || searchField.isSuppressingResignFocus { return }
        isFieldFocused = false
        updateSearchBoxAppearance()
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = searchField.stringValue
        currentQuery = q
        updateHeaderControls()
        updateSearchBoxAppearance()
        scheduleDebouncedSearch(q, scope: currentScope)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            cancelPendingSearchDebounce()
            currentQuery = searchField.stringValue
            onSubmitSearch?(currentQuery, currentScope)
            closePopover(reason: .selectionMovedFocus)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            clearAndExit()
            return true
        }
        return false
    }
}
