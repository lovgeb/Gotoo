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
        return GotooL10n.text("search.compact.clearA11y", defaultValue: "Clear Search")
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
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if isEnabled
            && ((mods.isEmpty && event.keyCode == 53) || event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76)
        {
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
        let pillSide = min(DesignTokens.scaledDimension(18), min(bounds.width, bounds.height))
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
internal final class CompactSearchPopoverController: NSViewController, NSTextFieldDelegate, NSWindowDelegate, TextScaleResponsive {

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
    var clearButtonForTesting: NSView { clearBtn }
    var folderScopeButtonForTesting: GotooPillButton { folderScopeBtn }
    var spotlightScopeButtonForTesting: GotooPillButton { spotlightScopeBtn }
    var contentToggleButtonForTesting: GotooPillButton { contentToggleBtn }
    var remoteScopeButtonForTesting: GotooPillButton { remoteScopeBtn }
    var quickChipButtonsForTesting: [GotooPillButton] { quickChipButtons }
    var hintLabelForTesting: NSTextField { hintLabel }
    var maxPanelWidthOverrideForTesting: CGFloat?
    var currentTypographyTier: TypographyTier { typographyTier }
    var searchDebounceInterval: TimeInterval {
        get { searchDebouncer.interval }
        set { searchDebouncer.interval = newValue }
    }
    var visibleScopeTitlesForTesting: [String] {
        [folderScopeBtn, spotlightScopeBtn, remoteScopeBtn].filter { !$0.isHidden }.map(\.title)
    }
    var isContentToggleHiddenForTesting: Bool { contentToggleBtn.isHidden }

    private let basePanelWidth: CGFloat = 288
    private let baseSearchBoxHeight: CGFloat = 26
    private let baseHeaderHeight: CGFloat = 42
    private let baseScopeButtonHeight: CGFloat = 24
    private let baseScopeRowHeight: CGFloat = 32
    private let baseChipButtonHeight: CGFloat = 22
    private let baseChipsRowHeight: CGFloat = 28
    private let baseFooterHeight: CGFloat = 24
    private var basePanelHeight: CGFloat {
        baseHeaderHeight + 0.5 + baseScopeRowHeight + baseChipsRowHeight + 0.5 + baseFooterHeight
    }

    private var isDefaultTextScale: Bool {
        DesignTokens.activeTextScale <= 1.0
    }

    private var searchBoxHeight: CGFloat {
        guard !isDefaultTextScale else { return baseSearchBoxHeight }
        let fieldH = ceil(searchField.intrinsicContentSize.height)
        return max(DesignTokens.scaledDimension(baseSearchBoxHeight), fieldH + 4)
    }

    private var headerHeight: CGFloat {
        guard !isDefaultTextScale else { return baseHeaderHeight }
        return max(DesignTokens.scaledDimension(baseHeaderHeight), searchBoxHeight + 16)
    }

    private var scopeButtonHeight: CGFloat {
        guard !isDefaultTextScale else { return baseScopeButtonHeight }
        let maxIntrinsic = visibleScopeRowButtons().map { ceil($0.intrinsicContentSize.height) }.max() ?? 0
        return max(DesignTokens.scaledDimension(baseScopeButtonHeight), maxIntrinsic)
    }

    private var singleScopeRowHeight: CGFloat {
        guard !isDefaultTextScale else { return baseScopeRowHeight }
        return max(DesignTokens.scaledDimension(baseScopeRowHeight), scopeButtonHeight + 8)
    }

    private var chipButtonHeight: CGFloat {
        guard !isDefaultTextScale else { return baseChipButtonHeight }
        let maxIntrinsic = quickChipButtons.map { ceil($0.intrinsicContentSize.height) }.max() ?? 0
        return max(DesignTokens.scaledDimension(baseChipButtonHeight), maxIntrinsic)
    }

    private var singleChipsRowHeight: CGFloat {
        guard !isDefaultTextScale else { return baseChipsRowHeight }
        return max(DesignTokens.scaledDimension(baseChipsRowHeight), chipButtonHeight + 6)
    }

    private var footerHeight: CGFloat {
        guard !isDefaultTextScale else { return baseFooterHeight }
        let hintH = ceil(hintLabel.intrinsicContentSize.height)
        return max(DesignTokens.scaledDimension(baseFooterHeight), hintH + 6)
    }

    private let panelHost = FloatingPopoverPanelHost()
    private weak var lastAnchorView: NSView?
    private var lastPlacement: Placement?
    private var typographyTier: TypographyTier = .standard
    private var isFieldFocused = false
    private var currentQuery = ""
    private var currentScope: SearchScope = .currentFolder
    private var currentMatchContent = false
    private var searchBackend: PaneSearchBackend = .local
    private var activeProjectHubName: String?
    private let searchDebouncer = SearchQueryDebouncer()

    private let searchBox = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 11,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("search.compact.searchIconA11y", defaultValue: "Search")
    )
    private let searchField = GotooFocusAwareTextField(frame: .zero)
    private let clearBtn = SidebarSearchClearButton(
        symbol: "xmark",
        pointSize: 9.5,
        weight: .semibold,
        tooltip: GotooL10n.text("search.compact.closeTooltip", defaultValue: "Close Search (Esc)")
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let folderScopeBtn = GotooPillButton(
        title: GotooL10n.text("search.compact.scope.currentFolder", defaultValue: "Current Folder"),
        style: .ghost,
        tooltip: GotooL10n.text("search.compact.scope.currentFolderTooltip", defaultValue: "Search only the current folder and subfolders"),
        isToggleable: true
    )
    private let spotlightScopeBtn = GotooPillButton(
        title: GotooL10n.text("search.compact.scope.spotlight", defaultValue: "Spotlight (All Disks)"),
        style: .ghost,
        tooltip: GotooL10n.text("search.compact.scope.spotlightTooltip", defaultValue: "Search across all indexed disks via Spotlight"),
        isToggleable: true
    )
    private let contentToggleBtn = GotooPillButton(
        title: GotooL10n.text("search.compact.matchContent", defaultValue: "Contents"),
        style: .ghost,
        tooltip: GotooL10n.text("search.compact.matchContentTooltip", defaultValue: "Also match text inside file contents"),
        isToggleable: true
    )
    private let remoteScopeBtn = GotooPillButton(
        title: GotooL10n.text("search.scope.remoteDir.title", defaultValue: "Remote Folder"),
        style: .neutral,
        tooltip: GotooL10n.text("search.scope.remoteDir.tooltip", defaultValue: "Search current remote server folder"),
        isToggleable: true
    )

    private let chipSpecs: [(title: String, token: String, tooltip: String)] = [
        ("PDF", "ext:pdf", GotooL10n.text("search.compact.chip.pdfTooltip", defaultValue: "Append filter ext:pdf")),
        (
            GotooL10n.text("search.compact.chip.images", defaultValue: "Images"),
            "kind:image",
            GotooL10n.text("search.compact.chip.imagesTooltip", defaultValue: "Append filter kind:image")
        ),
        (
            GotooL10n.text("search.compact.chip.recent7d", defaultValue: "Last 7d"),
            "modified:7d",
            GotooL10n.text("search.compact.chip.recent7dTooltip", defaultValue: "Append filter modified:7d")
        ),
        (
            GotooL10n.text("search.compact.chip.largeFiles", defaultValue: "Large"),
            "size:>10MB",
            GotooL10n.text("search.compact.chip.largeFilesTooltip", defaultValue: "Append filter size:>10MB")
        ),
    ]
    private var quickChipButtons: [GotooPillButton] = []

    private let footerDivider = HairlineView(frame: .zero)
    private let hintLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("search.compact.footerHint", defaultValue: "↩ Search · Esc Clear/Close"),
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        searchDebouncer.onFire = { [weak self] query, scope in
            self?.onQueryChanged?(query, scope)
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        searchDebouncer.onFire = { [weak self] query, scope in
            self?.onQueryChanged?(query, scope)
        }
    }

    deinit {
        searchDebouncer.cancelWorkItem()
    }

    override func loadView() {
        let root = FloatingPopoverSurfaceView(frame: NSRect(x: 0, y: 0, width: basePanelWidth, height: basePanelHeight))
        root.onDidLayout = { [weak self] in
            self?.layoutContent()
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        applyTheme()
        if !isDefaultTextScale {
            view.setFrameSize(resolvedPanelSize(for: nil))
        }
    }

    private func setupViews() {
        let root = view
        root.wantsLayer = true

        searchBox.cornerRadius = DesignTokens.radiusControl
        searchBox.borderWidth = DesignTokens.strokeHairline

        let scale = DesignTokens.typography(for: typographyTier)
        searchField.font = scale.controlFont
        searchField.delegate = self
        searchField.setAccessibilityLabel(GotooL10n.text("search.compact.fieldA11y", defaultValue: "Search Files"))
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
        let initialSize = resolvedPanelSize(for: lastAnchorView)
        return panelHost.ensurePanel(
            initialSize: initialSize,
            contentView: view,
            delegate: self
        ) { [weak self] p in
            p.contentViewController = self
            p.onCancelOperation = { [weak self] in
                self?.clearAndExit()
            }
        }
    }

    @discardableResult
    func rebuildKeyViewLoop() -> [NSView] {
        guard isViewLoaded else { return [] }
        return GotooKeyViewLoop.rebuild(
            in: panelHost.panel,
            orderedRoots: [view],
            preferredInitialFirstResponder: searchField
        )
    }

    func present(
        from anchorView: NSView,
        placement: Placement,
        query: String,
        scope: SearchScope,
        matchContent: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        if !isViewLoaded { _ = view }
        guard let hostWin = anchorView.window else { return }

        searchDebouncer.cancel()
        lastAnchorView = anchorView
        lastPlacement = placement
        currentQuery = query
        currentScope = searchBackend.normalizedScope(scope)
        currentMatchContent = searchBackend.allowsMatchContent ? matchContent : false
        self.searchBackend = searchBackend
        let trimmedHubName = activeProjectHubName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeProjectHubName = (trimmedHubName?.isEmpty == false) ? trimmedHubName : nil
        searchField.stringValue = query

        let p = ensurePanel()
        p.appearance = AppState.shared.resolvedTheme.appearance
        applyTheme()
        let size = resolvedPanelSize(for: anchorView)
        positionPanel(for: anchorView, placement: placement, size: size)
        panelHost.attachParentWindowObservers(to: hostWin) { [weak self] in
            self?.closePopover(reason: .hostWindowEvent)
        }
        rebuildKeyViewLoop()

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

    func updateState(
        query: String,
        scope: SearchScope,
        matchContent: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        self.searchBackend = searchBackend
        let trimmedHubName = activeProjectHubName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeProjectHubName = (trimmedHubName?.isEmpty == false) ? trimmedHubName : nil
        currentScope = searchBackend.normalizedScope(scope)
        currentMatchContent = searchBackend.allowsMatchContent ? matchContent : false
        if searchField.currentEditor() == nil || query != currentQuery {
            currentQuery = query
            if searchField.stringValue != query {
                searchField.stringValue = query
            }
        }
        guard isViewLoaded else { return }
        updateSearchPlaceholder()
        updateHeaderControls()
        updateScopeButtons()
        rebuildKeyViewLoop()
        updateSearchBoxAppearance()
        if panelHost.isShown {
            resizeAndRepositionPanel()
        }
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
            searchDebouncer.cancel()
        } else {
            searchDebouncer.flush()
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
        resizeAndRepositionPanel()
        layoutContent()
    }

    func applyTextScale() {
        guard isViewLoaded else { return }
        applyTheme()
        resizeAndRepositionPanel()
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
        searchField.toolTip =
            focusSC.isEmpty
            ? GotooL10n.text("search.compact.syntaxTooltip", defaultValue: "Supports ext: kind: -exclude")
            : String(
                format: GotooL10n.text("search.compact.syntaxTooltipShortcutFormat", defaultValue: "Supports ext: kind: -exclude (%@)"),
                focusSC
            )
        updateSearchPlaceholder(theme: theme, scale: scale)
        searchField.recenterEditorIfNeeded()

        for btn in [folderScopeBtn, spotlightScopeBtn, contentToggleBtn, remoteScopeBtn] {
            btn.font = scale.microFont
            btn.horizontalPadding = isDefaultTextScale ? 8 : DesignTokens.scaledDimension(8)
            btn.verticalPadding = isDefaultTextScale ? 3 : DesignTokens.scaledDimension(3)
            btn.needsDisplay = true
        }
        for chip in quickChipButtons {
            chip.font = scale.microFont
            chip.horizontalPadding = isDefaultTextScale ? 7 : DesignTokens.scaledDimension(7)
            chip.verticalPadding = isDefaultTextScale ? 2 : DesignTokens.scaledDimension(2)
            chip.cornerRadius = isDefaultTextScale ? 9 : min(floor(chipButtonHeight / 2), DesignTokens.scaledDimension(9))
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

    private func updateSearchPlaceholder(
        theme: ResolvedTheme = AppState.shared.resolvedTheme,
        scale: TypographyScale? = nil
    ) {
        let resolvedScale = scale ?? DesignTokens.typography(for: typographyTier)
        let placeholderText: String
        if let hubName = activeProjectHubName, !hubName.isEmpty {
            placeholderText = String(
                format: GotooL10n.text("search.compact.placeholderInHubFormat", defaultValue: "Search in %@…"),
                hubName
            )
        } else {
            placeholderText = GotooL10n.text("search.compact.placeholder", defaultValue: "Search files… ext: kind: -exclude")
        }
        searchField.setTruncatedPlaceholder(
            placeholderText,
            font: resolvedScale.controlFont,
            color: theme.inkTertiary
        )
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
        searchIcon.pointSize = DesignTokens.scaledDimension(11)
        searchIcon.tintColor = hasQuery ? theme.accent : theme.inkTertiary
        if hasQuery {
            clearBtn.symbolName = "xmark.circle.fill"
            clearBtn.symbolPointSize = DesignTokens.scaledDimension(11)
            clearBtn.symbolWeight = .medium
            clearBtn.toolTip = GotooL10n.text("search.compact.clearTooltip", defaultValue: "Clear Search (Esc)")
        } else {
            clearBtn.symbolName = "xmark"
            clearBtn.symbolPointSize = isDefaultTextScale ? 9.5 : DesignTokens.scaledDimension(9.5)
            clearBtn.symbolWeight = .semibold
            clearBtn.toolTip = GotooL10n.text("search.compact.closeTooltip", defaultValue: "Close Search (Esc)")
        }
        clearBtn.needsDisplay = true
    }

    private func updateScopeButtons() {
        switch searchBackend {
        case .remote:
            folderScopeBtn.isHidden = true
            spotlightScopeBtn.isHidden = true
            contentToggleBtn.isHidden = !searchBackend.allowsMatchContent
            contentToggleBtn.isToggledOn = currentMatchContent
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
        case .archive:
            folderScopeBtn.isHidden = true
            spotlightScopeBtn.isHidden = true
            contentToggleBtn.isHidden = true
            remoteScopeBtn.title = GotooL10n.text("search.scope.archive.title", defaultValue: "Archive")
            remoteScopeBtn.toolTip = GotooL10n.text("search.scope.archive.tooltip", defaultValue: "Search current archive")
            remoteScopeBtn.setAccessibilityLabel(GotooL10n.text("search.scope.archive.accessibility", defaultValue: "Search scope Archive"))
            remoteScopeBtn.isHidden = false
            remoteScopeBtn.isToggledOn = true
        case .local:
            remoteScopeBtn.isHidden = true
            folderScopeBtn.isHidden = false
            spotlightScopeBtn.isHidden = false
            contentToggleBtn.isHidden = false
            if let hubName = activeProjectHubName, !hubName.isEmpty {
                folderScopeBtn.title = GotooL10n.text("search.compact.scope.projectHub", defaultValue: "This Hub")
                folderScopeBtn.toolTip = String(
                    format: GotooL10n.text("search.compact.scope.projectHubTooltip", defaultValue: "Search all folders in %@"),
                    hubName
                )
            } else {
                folderScopeBtn.title = GotooL10n.text("search.compact.scope.currentFolder", defaultValue: "Current Folder")
                folderScopeBtn.toolTip = GotooL10n.text(
                    "search.compact.scope.currentFolderTooltip",
                    defaultValue: "Search only the current folder and subfolders"
                )
            }
            let activeScope: SearchScope = (currentScope == .spotlight || currentScope == .semantic) ? .spotlight : .currentFolder
            folderScopeBtn.isToggledOn = (activeScope == .currentFolder)
            spotlightScopeBtn.isToggledOn = (activeScope == .spotlight)
            contentToggleBtn.isToggledOn = currentMatchContent
        }
    }

    private func visibleScopeRowButtons() -> [GotooPillButton] {
        if !searchBackend.allowsScopeSelection {
            return searchBackend.allowsMatchContent ? [remoteScopeBtn, contentToggleBtn] : [remoteScopeBtn]
        }
        return [folderScopeBtn, spotlightScopeBtn, contentToggleBtn]
    }

    private func scopeRowRequiredWidth() -> CGFloat {
        let buttons = visibleScopeRowButtons()
        let contentWidth = buttons.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.width) }
        let gaps = CGFloat(max(0, buttons.count - 1)) * 4
        return 16 + contentWidth + gaps
    }

    private func chipsSingleRowRequiredWidth() -> CGFloat {
        let contentWidth = quickChipButtons.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.width) }
        let gaps = CGFloat(max(0, quickChipButtons.count - 1)) * 5
        return 16 + contentWidth + gaps
    }

    private func wrappedButtonRows(
        _ buttons: [GotooPillButton],
        forWidth width: CGFloat,
        horizontalInset: CGFloat = 8,
        spacing: CGFloat
    ) -> [[GotooPillButton]] {
        guard !buttons.isEmpty else { return [] }
        let maxX = width - horizontalInset
        var rows: [[GotooPillButton]] = []
        var currentRow: [GotooPillButton] = []
        var x = horizontalInset

        for btn in buttons {
            let bw = ceil(btn.intrinsicContentSize.width)
            if !currentRow.isEmpty && x + bw > maxX {
                rows.append(currentRow)
                currentRow = [btn]
                x = horizontalInset + bw + spacing
            } else {
                currentRow.append(btn)
                x += bw + spacing
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    private func scopeSectionHeight(forWidth width: CGFloat) -> CGFloat {
        let rows = wrappedButtonRows(visibleScopeRowButtons(), forWidth: width, spacing: 4)
        let rowCount = max(1, rows.count)
        guard rowCount > 1 else { return singleScopeRowHeight }
        let vPad = max(4, floor((singleScopeRowHeight - scopeButtonHeight) / 2))
        let rowGap: CGFloat = 4
        return vPad * 2 + CGFloat(rowCount) * scopeButtonHeight + CGFloat(rowCount - 1) * rowGap
    }

    private func chipsSectionHeight(forWidth width: CGFloat) -> CGFloat {
        let rows = wrappedButtonRows(quickChipButtons, forWidth: width, spacing: 5)
        let rowCount = max(1, rows.count)
        guard rowCount > 1 else { return singleChipsRowHeight }
        let vPad = max(3, floor((singleChipsRowHeight - chipButtonHeight) / 2))
        let rowGap: CGFloat = 4
        return vPad * 2 + CGFloat(rowCount) * chipButtonHeight + CGFloat(rowCount - 1) * rowGap
    }

    private func resolvedMaxAvailableWidth(for anchorView: NSView?) -> CGFloat? {
        if let overrideWidth = maxPanelWidthOverrideForTesting {
            return overrideWidth
        }
        let visibleFrame =
            anchorView?.window?.screen?.visibleFrame
            ?? panelHost.panel?.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        return visibleFrame.map { floor($0.width - 16) }
    }

    private func resolvedPanelSize(for anchorView: NSView?) -> NSSize {
        let baseWidth = DesignTokens.scaledDimension(basePanelWidth)
        let desiredWidth = max(baseWidth, scopeRowRequiredWidth(), chipsSingleRowRequiredWidth())
        let width: CGFloat
        if let maxWidth = resolvedMaxAvailableWidth(for: anchorView) {
            width = min(desiredWidth, max(160, maxWidth))
        } else {
            width = desiredWidth
        }
        let height = headerHeight + 0.5 + scopeSectionHeight(forWidth: width) + chipsSectionHeight(forWidth: width) + 0.5 + footerHeight
        return NSSize(width: ceil(width), height: ceil(height))
    }

    private func positionPanel(for anchorView: NSView, placement: Placement, size: NSSize) {
        switch placement {
        case .beside(let sidebarFrameInWindow):
            panelHost.positionBesideAnchor(
                anchorView,
                referenceFrameInWindow: sidebarFrameInWindow,
                width: size.width,
                preferredHeight: size.height
            )
        case .above:
            panelHost.positionAboveAnchor(
                anchorView,
                size: size,
                alignment: .leading,
                gap: 6
            )
        }
    }

    private func resizeAndRepositionPanel() {
        guard isViewLoaded else { return }
        let size = resolvedPanelSize(for: lastAnchorView)
        if let anchorView = lastAnchorView, let placement = lastPlacement, panelHost.panel != nil, anchorView.window != nil {
            positionPanel(for: anchorView, placement: placement, size: size)
        } else if let panel = panelHost.panel {
            panel.setContentSize(size)
        } else {
            view.setFrameSize(size)
        }
    }

    private func layoutContent() {
        guard isViewLoaded else { return }
        let w = view.bounds.width
        let h = view.bounds.height
        let headerH = headerHeight
        let footerH = footerHeight
        guard w > 40, h > headerH + footerH + 10 else { return }

        let boxW = max(80, w - 16)
        let boxH = searchBoxHeight
        let boxTopPad = floor((headerH - boxH) / 2)
        let boxY = h - boxTopPad - boxH
        let boxFrame = NSRect(x: 8, y: boxY, width: boxW, height: boxH)
        if searchBox.frame != boxFrame {
            searchBox.frame = boxFrame
        }

        let iconW = DesignTokens.scaledDimension(13)
        searchIcon.frame = NSRect(x: 8, y: 0, width: iconW, height: boxH)
        let clearSide = min(boxH, DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
        clearBtn.frame = NSRect(x: boxW - clearSide - 1, y: floor((boxH - clearSide) / 2), width: clearSide, height: clearSide)
        let fieldLeft = searchIcon.frame.maxX + 5
        let fieldRight = clearBtn.frame.minX - 3
        let fieldFrame = NSRect(x: fieldLeft, y: 0, width: max(40, fieldRight - fieldLeft), height: boxH)
        if searchField.frame != fieldFrame {
            searchField.frame = fieldFrame
        }
        searchField.recenterEditorIfNeeded()

        let headerDivY = h - headerH - 0.5
        headerDivider.frame = NSRect(x: 0, y: headerDivY, width: w, height: 0.5)

        let scopeBtnH = scopeButtonHeight
        let scopeSecH = scopeSectionHeight(forWidth: w)
        let scopeRows = wrappedButtonRows(visibleScopeRowButtons(), forWidth: w, spacing: 4)
        if scopeRows.count <= 1 {
            let scopeY = headerDivY - scopeSecH + floor((scopeSecH - scopeBtnH) / 2)
            var sx: CGFloat = 8
            if !searchBackend.allowsScopeSelection {
                let rw = min(max(40, w - 16), ceil(remoteScopeBtn.intrinsicContentSize.width))
                remoteScopeBtn.frame = NSRect(x: sx, y: scopeY, width: rw, height: scopeBtnH)
                sx += rw + 4
                if searchBackend.allowsMatchContent {
                    let cw = ceil(contentToggleBtn.intrinsicContentSize.width)
                    contentToggleBtn.frame = NSRect(x: max(sx, w - 8 - cw), y: scopeY, width: cw, height: scopeBtnH)
                }
            } else {
                for btn in [folderScopeBtn, spotlightScopeBtn] {
                    let bw = ceil(btn.intrinsicContentSize.width)
                    btn.frame = NSRect(x: sx, y: scopeY, width: bw, height: scopeBtnH)
                    sx += bw + 4
                }
                let cw = ceil(contentToggleBtn.intrinsicContentSize.width)
                contentToggleBtn.frame = NSRect(x: max(sx, w - 8 - cw), y: scopeY, width: cw, height: scopeBtnH)
            }
        } else {
            let vPad = max(4, floor((singleScopeRowHeight - scopeBtnH) / 2))
            let rowGap: CGFloat = 4
            for (rowIdx, row) in scopeRows.enumerated() {
                let rowY = headerDivY - vPad - scopeBtnH - CGFloat(rowIdx) * (scopeBtnH + rowGap)
                var sx: CGFloat = 8
                for btn in row {
                    let bw = min(max(40, w - 16), ceil(btn.intrinsicContentSize.width))
                    btn.frame = NSRect(x: sx, y: rowY, width: bw, height: scopeBtnH)
                    sx += bw + 4
                }
            }
        }

        let chipBtnH = chipButtonHeight
        let chipsSecH = chipsSectionHeight(forWidth: w)
        let chipRows = wrappedButtonRows(quickChipButtons, forWidth: w, spacing: 5)
        let chipsTopY = headerDivY - scopeSecH
        if chipRows.count <= 1 {
            let chipsY = chipsTopY - chipsSecH + floor((chipsSecH - chipBtnH) / 2)
            var cx: CGFloat = 8
            for chip in quickChipButtons {
                let cw = min(max(32, w - 16), ceil(chip.intrinsicContentSize.width))
                chip.frame = NSRect(x: cx, y: chipsY, width: cw, height: chipBtnH)
                cx += cw + 5
            }
        } else {
            let vPad = max(3, floor((singleChipsRowHeight - chipBtnH) / 2))
            let rowGap: CGFloat = 4
            for (rowIdx, row) in chipRows.enumerated() {
                let rowY = chipsTopY - vPad - chipBtnH - CGFloat(rowIdx) * (chipBtnH + rowGap)
                var cx: CGFloat = 8
                for chip in row {
                    let cw = min(max(32, w - 16), ceil(chip.intrinsicContentSize.width))
                    chip.frame = NSRect(x: cx, y: rowY, width: cw, height: chipBtnH)
                    cx += cw + 5
                }
            }
        }

        footerDivider.frame = NSRect(x: 0, y: footerH, width: w, height: 0.5)
        hintLabel.frame = NSRect(x: 10, y: 0, width: w - 20, height: footerH)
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
        searchDebouncer.cancel()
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
            searchDebouncer.cancel()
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
        searchDebouncer.cancel()
        currentQuery = ""
        searchField.stringValue = ""
        onExitSearch?()
        closePopover(reason: .userKeyboard)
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
        searchDebouncer.schedule(query: q, scope: currentScope)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            searchDebouncer.cancel()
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
