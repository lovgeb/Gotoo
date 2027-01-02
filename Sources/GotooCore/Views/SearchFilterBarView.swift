import AppKit

/// 折叠式 32pt 单行搜索筛选栏：左侧范围分段胶囊、中间可移除条件芯片与 `+` 菜单、右侧「保存」智能文件夹按钮。
@MainActor
public final class SearchFilterBarView: NSView {

    public static let barHeight: CGFloat = 32

    public var onScopeChanged: ((SearchScope) -> Void)?
    public var onQueryChanged: ((String) -> Void)?
    public var onMatchContentChanged: ((Bool) -> Void)?
    public var onSaveSmartFolder: (() -> Void)?
    public var onEditCriteria: (() -> Void)?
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
        tooltip: GotooL10n.text("search.filterBar.addCriteria", defaultValue: "Add Search Criteria")
    )
    private let saveButton = GotooPillButton(
        title: GotooL10n.text("common.save", defaultValue: "Save"),
        style: .accent,
        tooltip: GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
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
        addChipButton.setAccessibilityLabel(
            GotooL10n.text("search.filterBar.addCriteria", defaultValue: "Add Search Criteria")
        )
        chipsDocumentView.addSubview(addChipButton)

        saveButton.font = DesignTokens.fontMedium(11)
        saveButton.cornerRadius = 6
        saveButton.visualHeight = 22
        saveButton.horizontalPadding = 10
        saveButton.verticalPadding = 2
        saveButton.target = self
        saveButton.action = #selector(handleSaveClicked)
        saveButton.setAccessibilityLabel(
            GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
        )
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
        isReadOnlySmartFolder: Bool = false,
        ruleGroup: SearchRuleGroup? = nil
    ) {
        let backendChanged = (self.searchBackend != searchBackend)
        let normalizedScope = searchBackend.normalizedScope(scope)
        if let ruleGroup {
            self.currentQuery = SearchQuery(ruleGroup: ruleGroup, rawQuery: queryText)
        } else {
            self.currentQuery = SearchQuery(rawQuery: queryText)
        }
        self.currentScope = normalizedScope
        self.matchContent = searchBackend.allowsMatchContent ? matchContent : false
        self.searchBackend = searchBackend
        self.isReadOnlySmartFolder = isReadOnlySmartFolder

        if backendChanged {
            rebuildScopeButtons()
        }
        syncScopeSelection()
        rebuildChipViews()

        saveButton.title =
            isReadOnlySmartFolder
            ? GotooL10n.text("search.filterBar.saveAs", defaultValue: "Save As")
            : GotooL10n.text("common.save", defaultValue: "Save")
        saveButton.toolTip =
            isReadOnlySmartFolder
            ? GotooL10n.text(
                "search.filterBar.saveAsSmartFolderTooltip",
                defaultValue: "Duplicate as an editable Gotoo Smart Folder"
            )
            : GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
        saveButton.setAccessibilityLabel(
            isReadOnlySmartFolder
                ? GotooL10n.text("search.filterBar.saveAsSmartFolderA11y", defaultValue: "Save as Smart Folder")
                : GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
        )
        needsLayout = true
    }

    public func update(
        queryText: String,
        scope: SearchScope,
        matchContent: Bool,
        isRemotePane: Bool,
        isReadOnlySmartFolder: Bool = false,
        ruleGroup: SearchRuleGroup? = nil
    ) {
        update(
            queryText: queryText,
            scope: scope,
            matchContent: matchContent,
            searchBackend: isRemotePane ? .remote : .local,
            isReadOnlySmartFolder: isReadOnlySmartFolder,
            ruleGroup: ruleGroup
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
        if searchBackend == .archive {
            return GotooL10n.text("search.scope.archive.title", defaultValue: "Archive")
        }
        switch scope {
        case .currentFolder:
            return GotooL10n.text("search.filterBar.scope.currentFolder", defaultValue: "Current Folder")
        case .spotlight:
            return GotooL10n.text("search.filterBar.scope.spotlight", defaultValue: "This Mac")
        case .semantic:
            return GotooL10n.text("search.filterBar.scope.semantic", defaultValue: "Semantic")
        case .remote:
            return GotooL10n.text("search.filterBar.scope.remote", defaultValue: "Remote")
        }
    }

    private func rebuildScopeButtons() {
        for pair in scopeButtons {
            pair.button.removeFromSuperview()
        }
        scopeButtons.removeAll()

        let font = DesignTokens.typography(for: typographyTier).chromeTabMediumFont
        for scope in availableScopes() {
            let tooltip: String
            if searchBackend == .archive {
                tooltip = GotooL10n.text("search.scope.archive.tooltip", defaultValue: "Search current archive")
            } else {
                tooltip = String(
                    format: GotooL10n.text("search.filterBar.scopeTooltipFormat", defaultValue: "Search scope: %@"),
                    scope.localizedTitle
                )
            }
            let btn = GotooPillButton(
                title: scopeDisplayTitle(scope),
                style: .ghost,
                tooltip: tooltip,
                isToggleable: true
            )
            btn.font = font
            btn.cornerRadius = 5
            btn.visualHeight = 20
            btn.horizontalPadding = 8
            btn.verticalPadding = 2
            btn.target = self
            btn.action = #selector(handleScopeButtonClicked(_:))
            btn.setAccessibilityLabel(
                String(
                    format: GotooL10n.text("search.filterBar.scopeA11yFormat", defaultValue: "Search scope %@"),
                    scopeDisplayTitle(scope)
                )
            )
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
        if let compoundSummary = currentQuery.compoundSummaryLabel {
            let summaryBtn = SearchFilterChipButton(label: compoundSummary, font: font, showsCloseGlyph: false)
            summaryBtn.toolTip = GotooL10n.text(
                "search.filterBar.editCompoundTooltip",
                defaultValue: "Edit compound search criteria"
            )
            summaryBtn.onRemove = { [weak self] in
                self?.onEditCriteria?()
            }
            chipsDocumentView.addSubview(summaryBtn, positioned: .below, relativeTo: addChipButton)
            chipButtons.append(summaryBtn)
        } else {
            let chips = currentQuery.filterChips
            for chip in chips {
                let btn = SearchFilterChipButton(label: chip.label, font: font)
                btn.toolTip = String(
                    format: GotooL10n.text("search.filterBar.removeChipTooltipFormat", defaultValue: "Remove filter: %@"),
                    chip.label
                )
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
        }

        if matchContent {
            let contentBtn = SearchFilterChipButton(
                label: GotooL10n.text("search.filterBar.matchContentChip", defaultValue: "Name & Content"),
                font: font
            )
            contentBtn.toolTip = GotooL10n.text(
                "search.filterBar.matchContentChipTooltip",
                defaultValue: "Stop matching file contents (match file names only)"
            )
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
        let kindItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.kindMenu", defaultValue: "Kind"),
            action: nil,
            keyEquivalent: ""
        )
        let kindMenu = NSMenu()
        let pdfItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.pdfDocument", defaultValue: "PDF Document (ext:pdf)"),
            action: #selector(addExtTerm(_:)),
            keyEquivalent: ""
        )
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
        let sizeItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.sizeMenu", defaultValue: "Size"),
            action: nil,
            keyEquivalent: ""
        )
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
        sizeMenu.addItem(.separator())
        let customSizeItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.customSize", defaultValue: "Custom Size…"),
            action: #selector(promptCustomSizeTerm),
            keyEquivalent: ""
        )
        customSizeItem.target = self
        sizeMenu.addItem(customSizeItem)
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        // Modified submenu
        let modItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.modifiedDateMenu", defaultValue: "Modified Date"),
            action: nil,
            keyEquivalent: ""
        )
        let modMenu = NSMenu()
        let modPresets: [(title: String, days: Int, token: String)] = [
            (GotooL10n.text("search.filterBar.modifiedToday", defaultValue: "Today (modified:today)"), 1, "today"),
            (GotooL10n.text("search.filterBar.modified7d", defaultValue: "Last 7 Days (modified:7d)"), 7, "7d"),
            (GotooL10n.text("search.filterBar.modified30d", defaultValue: "Last 30 Days (modified:30d)"), 30, "30d"),
            (GotooL10n.text("search.filterBar.modified90d", defaultValue: "Last 90 Days (modified:90d)"), 90, "90d"),
        ]
        for preset in modPresets {
            let item = NSMenuItem(title: preset.title, action: #selector(addModifiedTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: preset.days)
            modMenu.addItem(item)
        }
        modMenu.addItem(.separator())
        let customModDateItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.customDateRange", defaultValue: "Custom Date / Range…"),
            action: #selector(promptCustomModifiedDateTerm),
            keyEquivalent: ""
        )
        customModDateItem.target = self
        modMenu.addItem(customModDateItem)
        modItem.submenu = modMenu
        menu.addItem(modItem)

        // Created Date submenu
        let createdItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.createdDateMenu", defaultValue: "Created Date"),
            action: nil,
            keyEquivalent: ""
        )
        let createdMenu = NSMenu()
        let createdPresets: [(title: String, days: Int)] = [
            (GotooL10n.text("search.filterBar.createdToday", defaultValue: "Today (created:today)"), 1),
            (GotooL10n.text("search.filterBar.created7d", defaultValue: "Last 7 Days (created:7d)"), 7),
            (GotooL10n.text("search.filterBar.created30d", defaultValue: "Last 30 Days (created:30d)"), 30),
            (GotooL10n.text("search.filterBar.created90d", defaultValue: "Last 90 Days (created:90d)"), 90),
        ]
        for preset in createdPresets {
            let item = NSMenuItem(title: preset.title, action: #selector(addCreatedTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: preset.days)
            createdMenu.addItem(item)
        }
        createdMenu.addItem(.separator())
        let customCreatedDateItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.customDateRange", defaultValue: "Custom Date / Range…"),
            action: #selector(promptCustomCreatedDateTerm),
            keyEquivalent: ""
        )
        customCreatedDateItem.target = self
        createdMenu.addItem(customCreatedDateItem)
        createdItem.submenu = createdMenu
        menu.addItem(createdItem)

        // Tag submenu (populated from AppState.shared.tagCatalog; disabled on non-local panes)
        let isLocalBackend = (searchBackend == .local)
        let tagItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.tagMenu", defaultValue: "Tag"),
            action: nil,
            keyEquivalent: ""
        )
        tagItem.isEnabled = isLocalBackend
        let tagMenu = NSMenu()
        tagMenu.autoenablesItems = false
        for entry in AppState.shared.tagCatalog {
            let item = NSMenuItem(title: "\(entry.name) (tag:\(entry.name))", action: #selector(addTagTerm(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.name
            item.isEnabled = isLocalBackend
            tagMenu.addItem(item)
        }
        tagItem.submenu = tagMenu
        menu.addItem(tagItem)

        menu.addItem(.separator())

        // Open Visual Criteria Builder Sheet
        let editCriteriaItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.editCriteria", defaultValue: "Edit Criteria…"),
            action: #selector(handleEditCriteriaClicked),
            keyEquivalent: ""
        )
        editCriteriaItem.target = self
        menu.addItem(editCriteriaItem)

        menu.addItem(.separator())

        // Match content toggle (supported on local and remote panes; disabled on cloud; kept last for keyboard test parity)
        let contentItem = NSMenuItem(
            title: GotooL10n.text("search.filterBar.matchContentMenu", defaultValue: "Also Match File Contents (Name & Content)"),
            action: #selector(toggleMatchContent),
            keyEquivalent: ""
        )
        contentItem.target = self
        contentItem.state = matchContent ? .on : .off
        contentItem.isEnabled = searchBackend.allowsMatchContent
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

    internal func triggerAddFilterMenuForTesting() {
        showAddFilterMenu()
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

    @objc private func addCreatedTerm(_ sender: NSMenuItem) {
        guard let days = (sender.representedObject as? NSNumber)?.intValue else { return }
        appendTerm(.createdDate(.withinDays(days), negated: false))
    }

    @objc private func promptCustomSizeTerm() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let raw = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: GotooL10n.text("search.filterBar.customSizeTitle", defaultValue: "Custom Size Filter"),
                    message: GotooL10n.text(
                        "search.filterBar.customSizeMessage",
                        defaultValue: "Enter a size condition such as >10MB, <500KB, or >1.5GB:"
                    ),
                    initialValue: ">10MB",
                    placeholder: ">10MB"
                ),
                let parsed = SearchQuery.parseSizeFilter(raw)
            else { return }
            self.appendTerm(.size(op: parsed.0, bytes: parsed.1, negated: false))
        }
    }

    @objc private func promptCustomModifiedDateTerm() {
        promptCustomDateTerm(isCreated: false)
    }

    @objc private func promptCustomCreatedDateTerm() {
        promptCustomDateTerm(isCreated: true)
    }

    private func promptCustomDateTerm(isCreated: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let title =
                isCreated
                ? GotooL10n.text("search.filterBar.customCreatedDateTitle", defaultValue: "Custom Created Date Filter")
                : GotooL10n.text("search.filterBar.customModifiedDateTitle", defaultValue: "Custom Modified Date Filter")
            guard
                let raw = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: title,
                    message: GotooL10n.text(
                        "search.filterBar.customDateMessage",
                        defaultValue: "Enter >YYYY-MM-DD, <YYYY-MM-DD, YYYY-MM-DD..YYYY-MM-DD, or relative days (e.g. 14d):"
                    ),
                    initialValue: ">\(SearchQuery.formatISODate(Date()))",
                    placeholder: ">2026-01-01"
                ),
                let comparison = SearchQuery.parseDateComparison(raw)
            else { return }
            if isCreated {
                self.appendTerm(.createdDate(comparison, negated: false))
            } else if case .withinDays(let days) = comparison {
                self.appendTerm(.modifiedWithinDays(days, negated: false))
            } else {
                self.appendTerm(.modifiedDate(comparison, negated: false))
            }
        }
    }

    @objc private func addTagTerm(_ sender: NSMenuItem) {
        guard searchBackend == .local else { return }
        guard let tag = sender.representedObject as? String else { return }
        appendTerm(.tag(tag, negated: false))
    }

    @objc private func toggleMatchContent() {
        guard searchBackend.allowsMatchContent else { return }
        matchContent.toggle()
        rebuildChipViews()
        needsLayout = true
        onMatchContentChanged?(matchContent)
    }

    @objc private func handleEditCriteriaClicked() {
        onEditCriteria?()
    }

    @objc private func handleSaveClicked() {
        onSaveSmartFolder?()
    }

    // MARK: - Testing Accessors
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
    let showsCloseGlyph: Bool
    var font: NSFont {
        didSet { needsDisplay = true }
    }
    var onRemove: (() -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(label: String, font: NSFont, showsCloseGlyph: Bool = true) {
        self.label = label
        self.showsCloseGlyph = showsCloseGlyph
        self.font = font
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(
            showsCloseGlyph
                ? String(
                    format: GotooL10n.text("search.filterBar.removeChipA11yFormat", defaultValue: "Remove filter %@"),
                    label
                )
                : label
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var preferredWidth: CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textW = ceil((label as NSString).size(withAttributes: attrs).width)
        return showsCloseGlyph ? max(52, 8 + textW + 6 + 12 + 6) : max(52, 8 + textW + 10)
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
        let closeAreaW: CGFloat = showsCloseGlyph ? 16 : 4
        let textRect = NSRect(x: 8, y: 0, width: max(8, bounds.width - 8 - closeAreaW - 4), height: bounds.height)
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            label,
            attributes: attrs,
            in: textRect,
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        if showsCloseGlyph {
            let closeCenterX = bounds.width - 11
            let closeRect = NSRect(x: closeCenterX - 6, y: textMidY - 6, width: 12, height: 12)
            GotooSymbolMetrics.drawCenteredSymbol(
                "xmark",
                pointSize: 8.5,
                weight: .semibold,
                tint: isHovered ? theme.inkPrimary : theme.inkSecondary,
                in: closeRect,
                accessibilityDescription: GotooL10n.text("search.filterBar.removeChipIconA11y", defaultValue: "Remove"),
                backingScale: scale,
                isFlipped: isFlipped
            )
        }

        drawKeyboardFocusRingIfNeeded(in: pillRect, cornerRadius: pillRect.height / 2)
    }
}
