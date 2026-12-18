import AppKit

/// 折叠式 32pt 单行搜索筛选栏：左侧范围分段胶囊、中间可移除条件芯片与 `+` 菜单、右侧「保存」智能文件夹按钮。
@MainActor
public final class SearchFilterBarView: NSView {

    public static let barHeight: CGFloat = 32

    public var onScopeChanged: ((SearchScope) -> Void)?
    public var onQueryChanged: ((String) -> Void)?
    public var onMatchContentChanged: ((Bool) -> Void)?
    public var onSaveSmartFolder: (() -> Void)?
    public var onExitSearch: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var onAddFilterMenuDidClose: (() -> Void)?
    public private(set) var isAddFilterMenuOpen: Bool = false
    internal var presentAddFilterMenuOverrideForTesting: ((NSMenu) -> Void)?

    private let backgroundView = BackgroundView(frame: .zero)
    private let bottomDivider = NSView(frame: .zero)
    private let scopeTrack = BackgroundView(frame: .zero)
    private var scopeButtons: [(scope: SearchScope, button: GotooPillButton)] = []

    private let chipsScrollView = NSScrollView(frame: .zero)
    private let chipsDocumentView = FlippedView(frame: .zero)
    private var chipButtons: [SearchFilterChipButton] = []

    public var currentChipLabelsForTesting: [String] {
        chipButtons.map(\.label)
    }
    private let addChipButton = GotooPillButton(
        title: "",
        symbol: "plus",
        style: .neutral,
        compactIconOnly: true,
        tooltip: "添加搜索条件"
    )
    private let saveButton = GotooPillButton(
        title: "保存",
        style: .accent,
        tooltip: "保存为智能文件夹"
    )

    public private(set) var currentScope: SearchScope = .currentFolder
    public private(set) var currentQuery: SearchQuery = SearchQuery(rawQuery: "")
    public private(set) var matchContent: Bool = false
    public private(set) var searchBackend: PaneSearchBackend = .local
    public var isRemotePane: Bool { searchBackend == .remote }
    public private(set) var isReadOnlySmartFolder: Bool = false
    public private(set) var typographyTier: TypographyTier = .standard

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        backgroundView.cornerRadius = 0
        backgroundView.borderWidth = 0
        addSubview(backgroundView)

        bottomDivider.wantsLayer = true
        addSubview(bottomDivider)

        scopeTrack.cornerRadius = 6
        scopeTrack.borderWidth = DesignTokens.strokeHairline
        addSubview(scopeTrack)

        chipsScrollView.drawsBackground = false
        chipsScrollView.borderType = .noBorder
        chipsScrollView.hasHorizontalScroller = false
        chipsScrollView.hasVerticalScroller = false
        chipsScrollView.automaticallyAdjustsContentInsets = false
        chipsScrollView.documentView = chipsDocumentView
        addSubview(chipsScrollView)

        addChipButton.symbolPointSize = 10.5
        addChipButton.cornerRadius = 11
        addChipButton.visualHeight = 22
        addChipButton.horizontalPadding = 5
        addChipButton.verticalPadding = 2
        addChipButton.target = self
        addChipButton.action = #selector(showAddFilterMenu)
        addChipButton.setAccessibilityLabel("添加搜索条件")
        chipsDocumentView.addSubview(addChipButton)

        saveButton.font = DesignTokens.fontMedium(11)
        saveButton.cornerRadius = 6
        saveButton.visualHeight = 22
        saveButton.horizontalPadding = 10
        saveButton.verticalPadding = 2
        saveButton.target = self
        saveButton.action = #selector(handleSaveClicked)
        saveButton.setAccessibilityLabel("保存为智能文件夹")
        addSubview(saveButton)

        rebuildScopeButtons()
        rebuildChipViews()
        applyTheme()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        saveButton.font = scale.chromeTabMediumFont
        for pair in scopeButtons {
            pair.button.font = scale.chromeTabMediumFont
        }
        for chip in chipButtons {
            chip.font = scale.chromeTabMediumFont
        }
        needsLayout = true
    }

    public func update(
        queryText: String,
        scope: SearchScope,
        matchContent: Bool,
        searchBackend: PaneSearchBackend,
        isReadOnlySmartFolder: Bool = false
    ) {
        let backendChanged = (self.searchBackend != searchBackend)
        let normalizedScope = searchBackend.normalizedScope(scope)
        self.currentQuery = SearchQuery(rawQuery: queryText)
        self.currentScope = normalizedScope
        self.matchContent = matchContent
        self.searchBackend = searchBackend
        self.isReadOnlySmartFolder = isReadOnlySmartFolder

        if backendChanged {
            rebuildScopeButtons()
        }
        syncScopeSelection()
        rebuildChipViews()

        saveButton.title = isReadOnlySmartFolder ? "另存为" : "保存"
        saveButton.toolTip = isReadOnlySmartFolder ? "复制为可编辑的 Gotoo 智能文件夹" : "保存为智能文件夹"
        saveButton.setAccessibilityLabel(isReadOnlySmartFolder ? "另存为智能文件夹" : "保存为智能文件夹")
        needsLayout = true
    }

    public func update(
        queryText: String,
        scope: SearchScope,
        matchContent: Bool,
        isRemotePane: Bool,
        isReadOnlySmartFolder: Bool = false
    ) {
        update(
            queryText: queryText,
            scope: scope,
            matchContent: matchContent,
            searchBackend: isRemotePane ? .remote : .local,
            isReadOnlySmartFolder: isReadOnlySmartFolder
        )
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        backgroundView.backgroundColor = theme.toolbarBackground
        bottomDivider.layer?.backgroundColor = theme.hairline.cgColor
        scopeTrack.backgroundColor = theme.controlBg
        scopeTrack.borderColor = theme.hairline

        for pair in scopeButtons {
            pair.button.applyTheme()
        }
        for chip in chipButtons {
            chip.applyTheme()
        }
        addChipButton.applyTheme()
        saveButton.applyTheme()
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let padX: CGFloat = 12

        backgroundView.frame = bounds
        bottomDivider.frame = NSRect(x: 0, y: 0, width: bounds.width, height: DesignTokens.strokeHairline)

        // Left: Scope segmented track
        let trackH: CGFloat = 24
        let trackY = floor((h - trackH) / 2)
        var scopeX: CGFloat = 2
        for pair in scopeButtons {
            let bw = max(46, ceil(pair.button.intrinsicContentSize.width))
            pair.button.frame = NSRect(x: scopeX, y: 0, width: bw, height: trackH)
            scopeX += bw + 1
        }
        let trackW = max(50, scopeX + 1)
        scopeTrack.frame = NSRect(x: padX, y: trackY, width: trackW, height: trackH)

        // Right: Save button
        let saveW = max(44, ceil(saveButton.intrinsicContentSize.width))
        let saveH: CGFloat = 24
        saveButton.frame = NSRect(x: bounds.width - padX - saveW, y: floor((h - saveH) / 2), width: saveW, height: saveH)

        // Center: Scrollable chips + "+" button
        let chipsX = scopeTrack.frame.maxX + 10
        let chipsW = max(40, saveButton.frame.minX - 10 - chipsX)
        let chipsH: CGFloat = 24
        let chipsY = floor((h - chipsH) / 2)
        chipsScrollView.frame = NSRect(x: chipsX, y: chipsY, width: chipsW, height: chipsH)

        var cx: CGFloat = 0
        for chip in chipButtons {
            let cw = chip.preferredWidth
            chip.frame = NSRect(x: cx, y: 1, width: cw, height: 22)
            cx += cw + 6
        }
        addChipButton.frame = NSRect(x: cx, y: 0, width: 24, height: chipsH)
        let docW = max(chipsW, cx + 26)
        chipsDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: chipsH)
    }

    // MARK: - Scope Controls

    private func availableScopes() -> [SearchScope] {
        searchBackend.availableScopes
    }

    private func scopeDisplayTitle(_ scope: SearchScope) -> String {
        if searchBackend == .cloud {
            return GotooL10n.text("search.scope.cloud.title", defaultValue: "Cloud")
        }
        switch scope {
        case .currentFolder: return "当前目录"
        case .spotlight: return "本机"
        case .semantic: return "语义"
        case .remote: return "远程"
        }
    }

    private func rebuildScopeButtons() {
        for pair in scopeButtons {
            pair.button.removeFromSuperview()
        }
        scopeButtons.removeAll()

        let font = DesignTokens.typography(for: typographyTier).chromeTabMediumFont
        for scope in availableScopes() {
            let btn = GotooPillButton(
                title: scopeDisplayTitle(scope),
                style: .ghost,
                tooltip: "搜索范围：\(scope.localizedTitle)",
                isToggleable: true
            )
            btn.font = font
            btn.cornerRadius = 5
            btn.visualHeight = 20
            btn.horizontalPadding = 8
            btn.verticalPadding = 2
            btn.target = self
            btn.action = #selector(handleScopeButtonClicked(_:))
            btn.setAccessibilityLabel("搜索范围 \(scopeDisplayTitle(scope))")
            scopeTrack.addSubview(btn)
            scopeButtons.append((scope, btn))
        }
        syncScopeSelection()
        updateKeyViewChain()
        onKeyViewLoopNeedsRebuild?()
    }

    private func syncScopeSelection() {
        for pair in scopeButtons {
            let selected = (pair.scope == currentScope)
            pair.button.style = selected ? .accent : .ghost
            pair.button.isToggledOn = selected
        }
    }

    @objc private func handleScopeButtonClicked(_ sender: GotooPillButton) {
        guard searchBackend.allowsScopeSelection else { return }
        guard let matched = scopeButtons.first(where: { $0.button === sender }) else { return }
        guard matched.scope != currentScope else { return }
        currentScope = matched.scope
        syncScopeSelection()
        onScopeChanged?(matched.scope)
    }

    // MARK: - Filter Chips

    private func rebuildChipViews() {
        let hadChips = !chipButtons.isEmpty
        let previouslyFocusedIndex = chipButtons.firstIndex { chip in
            chip.window?.firstResponder === chip && chip.showsKeyboardFocusRing
        }

        for chip in chipButtons {
            chip.removeFromSuperview()
        }
        chipButtons.removeAll()

        let font = DesignTokens.typography(for: typographyTier).chromeTabMediumFont
        let chips = currentQuery.filterChips
        for chip in chips {
            let btn = SearchFilterChipButton(label: chip.label, font: font)
            btn.toolTip = "移除筛选条件：\(chip.label)"
            btn.onRemove = { [weak self] in
                guard let self else { return }
                let updated = self.currentQuery.removingTerm(groupIndex: chip.groupIndex, termIndex: chip.termIndex)
                self.currentQuery = updated
                self.rebuildChipViews()
                self.needsLayout = true
                self.onQueryChanged?(updated.serializedQueryString())
            }
            chipsDocumentView.addSubview(btn, positioned: .below, relativeTo: addChipButton)
            chipButtons.append(btn)
        }

        if matchContent {
            let contentBtn = SearchFilterChipButton(label: "名称与内容", font: font)
            contentBtn.toolTip = "取消匹配文件内容（仅匹配文件名）"
            contentBtn.onRemove = { [weak self] in
                guard let self else { return }
                self.matchContent = false
                self.rebuildChipViews()
                self.needsLayout = true
                self.onMatchContentChanged?(false)
            }
            chipsDocumentView.addSubview(contentBtn, positioned: .below, relativeTo: addChipButton)
            chipButtons.append(contentBtn)
        }

        updateKeyViewChain()
        if hadChips || !chipButtons.isEmpty {
            onKeyViewLoopNeedsRebuild?()
        }

        if let previouslyFocusedIndex {
            focusChipOrAddButton(preferredIndex: previouslyFocusedIndex)
        }
    }

    private func updateKeyViewChain() {
        let controls: [NSView] = scopeButtons.map(\.button) + chipButtons + [addChipButton, saveButton]
        GotooKeyViewLoop.chain(controls)
    }

    private func focusChipOrAddButton(preferredIndex: Int) {
        guard let window, !isHiddenOrHasHiddenAncestor else { return }
        let target: NSView
        if !chipButtons.isEmpty {
            let clampedIndex = min(max(0, preferredIndex), chipButtons.count - 1)
            target = chipButtons[clampedIndex]
        } else {
            target = addChipButton
        }
        window.makeFirstResponder(target)
    }

    @objc private func showAddFilterMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Kind submenu
        let kindItem = NSMenuItem(title: "类型 (Kind)", action: nil, keyEquivalent: "")
        let kindMenu = NSMenu()
        let pdfItem = NSMenuItem(title: "PDF 文档 (ext:pdf)", action: #selector(addExtTerm(_:)), keyEquivalent: "")
        pdfItem.target = self
        pdfItem.representedObject = "pdf"
        kindMenu.addItem(pdfItem)
        kindMenu.addItem(.separator())
        for kind in SearchQuery.KindFilter.allCases {
            let item = NSMenuItem(title: "\(kind.displayName) (kind:\(kind.rawValue))", action: #selector(addKindTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            kindMenu.addItem(item)
        }
        kindItem.submenu = kindMenu
        menu.addItem(kindItem)

        // Size submenu
        let sizeItem = NSMenuItem(title: "大小 (Size)", action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        let sizePresets: [(title: String, raw: String)] = [
            ("> 1 MB", ">1MB"),
            ("> 5 MB", ">5MB"),
            ("> 20 MB", ">20MB"),
            ("> 100 MB", ">100MB"),
            ("< 1 MB", "<1MB"),
        ]
        for preset in sizePresets {
            let item = NSMenuItem(title: "\(preset.title) (size:\(preset.raw))", action: #selector(addSizeTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.raw
            sizeMenu.addItem(item)
        }
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        // Modified submenu
        let modItem = NSMenuItem(title: "修改时间 (Modified)", action: nil, keyEquivalent: "")
        let modMenu = NSMenu()
        let modPresets: [(title: String, days: Int, token: String)] = [
            ("今天 (modified:today)", 1, "today"),
            ("最近 7 天 (modified:7d)", 7, "7d"),
            ("最近 30 天 (modified:30d)", 30, "30d"),
            ("最近 90 天 (modified:90d)", 90, "90d"),
        ]
        for preset in modPresets {
            let item = NSMenuItem(title: preset.title, action: #selector(addModifiedTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: preset.days)
            modMenu.addItem(item)
        }
        modItem.submenu = modMenu
        menu.addItem(modItem)

        // Tag submenu
        let tagItem = NSMenuItem(title: "标签 (Tag)", action: nil, keyEquivalent: "")
        let tagMenu = NSMenu()
        for pair in FileService.standardTagPalette {
            let item = NSMenuItem(title: "\(pair.name) (tag:\(pair.name))", action: #selector(addTagTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pair.name
            tagMenu.addItem(item)
        }
        tagItem.submenu = tagMenu
        menu.addItem(tagItem)

        menu.addItem(.separator())

        // Match content toggle
        let contentItem = NSMenuItem(title: "同时匹配文件内容 (Name & Content)", action: #selector(toggleMatchContent), keyEquivalent: "")
        contentItem.target = self
        contentItem.state = matchContent ? .on : .off
        menu.addItem(contentItem)

        let anchor = NSPoint(x: 0, y: addChipButton.bounds.minY - 2)
        isAddFilterMenuOpen = true
        defer {
            isAddFilterMenuOpen = false
            onAddFilterMenuDidClose?()
        }
        if let presentOverride = presentAddFilterMenuOverrideForTesting {
            presentOverride(menu)
        } else {
            menu.popUp(positioning: nil, at: anchor, in: addChipButton)
        }
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        if let onExitSearch {
            onExitSearch()
            return
        }
        if let wc = window?.windowController, wc.responds(to: #selector(NSResponder.cancelOperation(_:))) {
            wc.cancelOperation(sender)
            return
        }
        super.cancelOperation(sender)
    }

    private func appendTerm(_ term: SearchQuery.Term) {
        let updated = currentQuery.addingTerm(term)
        currentQuery = updated
        rebuildChipViews()
        needsLayout = true
        onQueryChanged?(updated.serializedQueryString())
    }

    @objc private func addExtTerm(_ sender: NSMenuItem) {
        guard let ext = sender.representedObject as? String else { return }
        appendTerm(.ext(ext, negated: false))
    }

    @objc private func addKindTerm(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = SearchQuery.KindFilter.parse(raw) else { return }
        appendTerm(.kind(kind, negated: false))
    }

    @objc private func addSizeTerm(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        let parsed = SearchQuery(rawQuery: "size:\(raw)")
        if let term = parsed.orGroups.first?.first {
            appendTerm(term)
        }
    }

    @objc private func addModifiedTerm(_ sender: NSMenuItem) {
        guard let days = (sender.representedObject as? NSNumber)?.intValue else { return }
        appendTerm(.modifiedWithinDays(days, negated: false))
    }

    @objc private func addTagTerm(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else { return }
        appendTerm(.tag(tag, negated: false))
    }

    @objc private func toggleMatchContent() {
        matchContent.toggle()
        rebuildChipViews()
        needsLayout = true
        onMatchContentChanged?(matchContent)
    }

    @objc private func handleSaveClicked() {
        onSaveSmartFolder?()
    }

    // MARK: - Testing Accessors
    internal var chipLabelsForTesting: [String] { chipButtons.map(\.label) }
    internal var chipButtonsForTesting: [SearchFilterChipButton] { chipButtons }
    internal var saveButtonForTesting: GotooPillButton { saveButton }
    internal var addChipButtonForTesting: GotooPillButton { addChipButton }
    internal var displayedScopesForTesting: [SearchScope] { scopeButtons.map(\.scope) }
    internal var scopeButtonTitlesForTesting: [String] { scopeButtons.map { $0.button.title } }
    internal var scopeButtonsForTesting: [GotooPillButton] { scopeButtons.map(\.button) }
}

/// 单个可移除筛选条件胶囊（遵循光学水平居中规范：`GotooTextMetrics.drawOpticallyCenteredText` + `GotooSymbolMetrics.drawCenteredSymbol`）。
@MainActor
internal final class SearchFilterChipButton: GotooFocusableView {
    let label: String
    var font: NSFont {
        didSet { needsDisplay = true }
    }
    var onRemove: (() -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(label: String, font: NSFont) {
        self.label = label
        self.font = font
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("移除筛选条件 \(label)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var preferredWidth: CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textW = ceil((label as NSString).size(withAttributes: attrs).width)
        return max(52, 8 + textW + 6 + 12 + 6)
    }

    func applyTheme() {
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override var focusRingCornerRadius: CGFloat { bounds.height / 2 }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
            if handleKeyboardPrimaryAction() {
                return
            }
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onRemove?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onRemove?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
        (isHovered ? theme.controlHover : theme.surfaceRaised).setFill()
        path.fill()
        (isHovered ? theme.strokeStrong : theme.hairline).setStroke()
        path.lineWidth = DesignTokens.strokeHairline
        path.stroke()

        let scale = window?.backingScaleFactor ?? 2.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkPrimary,
        ]
        let closeAreaW: CGFloat = 16
        let textRect = NSRect(x: 8, y: 0, width: max(8, bounds.width - 8 - closeAreaW - 4), height: bounds.height)
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            label,
            attributes: attrs,
            in: textRect,
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        let closeCenterX = bounds.width - 11
        let closeRect = NSRect(x: closeCenterX - 6, y: textMidY - 6, width: 12, height: 12)
        GotooSymbolMetrics.drawCenteredSymbol(
            "xmark",
            pointSize: 8.5,
            weight: .semibold,
            tint: isHovered ? theme.inkPrimary : theme.inkSecondary,
            in: closeRect,
            accessibilityDescription: "移除",
            backingScale: scale,
            isFlipped: isFlipped
        )

        drawKeyboardFocusRingIfNeeded(in: pillRect, cornerRadius: pillRect.height / 2)
    }
}
