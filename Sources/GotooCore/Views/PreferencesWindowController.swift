import AppKit
import GotooAI
import UniformTypeIdentifiers

// MARK: - Gotoo 偏好设置窗口 (⌘,)

@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onOpenCloudDriveManager: (() -> Void)?
    public var onOpenConnectServer: (() -> Void)?
    public var onOpenSSHQuickConnect: (() -> Void)?
    public var onRebuildSemanticIndex: (() -> Void)?
    public var onOpenRightPanelPlugin: ((String) -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var defaultFileManagerService: DefaultFileManagerService = .shared
    public var currentDefaultFileManagerSummaryText: String? { defaultFileManagerStatusLabel?.stringValue }
    public var currentBodyScrollY: CGFloat { bodyScroll.contentView.bounds.origin.y }
    public var currentEditorChoiceNamesForTesting: [String] { editorChoices.map(\.name) }

    public var renderedTextsInBodyForTesting: [String] {
        var result: [String] = []
        func walk(_ view: NSView) {
            if let tf = view as? NSTextField, !tf.stringValue.isEmpty {
                result.append(tf.stringValue)
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(bodyDoc)
        return result
    }

    public func scrollBodyToForTesting(y: CGFloat) {
        bodyScroll.layoutSubtreeIfNeeded()
        let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
        let targetY = max(0, min(y, maxScrollY))
        bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        bodyBottomFade.refreshVisibility()
    }

    public func toggleMaxYInBodyForTesting(accessibilityLabel: String) -> CGFloat? {
        bodyDoc.layoutSubtreeIfNeeded()
        func findSwitch(in view: NSView) -> GotooToggleSwitch? {
            if let sw = view as? GotooToggleSwitch, sw.accessibilityLabel() == accessibilityLabel {
                return sw
            }
            for sub in view.subviews {
                if let hit = findSwitch(in: sub) { return hit }
            }
            return nil
        }
        guard let sw = findSwitch(in: bodyDoc) else { return nil }
        return sw.convert(sw.bounds, to: bodyDoc).maxY
    }

    public func toggleIsEnabledInBodyForTesting(accessibilityLabel: String) -> Bool? {
        func findSwitch(in view: NSView) -> GotooToggleSwitch? {
            if let sw = view as? GotooToggleSwitch, sw.accessibilityLabel() == accessibilityLabel {
                return sw
            }
            for sub in view.subviews {
                if let hit = findSwitch(in: sub) { return hit }
            }
            return nil
        }
        return findSwitch(in: bodyDoc)?.isEnabled
    }

    public func segmentedIsEnabledInBodyForTesting(accessibilityLabel: String) -> Bool? {
        func findSegmented(in view: NSView) -> GotooSegmentedPill? {
            if let seg = view as? GotooSegmentedPill, seg.accessibilityLabel() == accessibilityLabel {
                return seg
            }
            for sub in view.subviews {
                if let hit = findSegmented(in: sub) { return hit }
            }
            return nil
        }
        return findSegmented(in: bodyDoc)?.isEnabled
    }

    public func buttonIsEnabledInBodyForTesting(title: String) -> Bool? {
        func findButton(in view: NSView) -> GotooPillButton? {
            if let btn = view as? GotooPillButton, btn.title == title {
                return btn
            }
            for sub in view.subviews {
                if let hit = findButton(in: sub) { return hit }
            }
            return nil
        }
        return findButton(in: bodyDoc)?.isEnabled
    }

    public func textFieldIsEnabledInBodyForTesting(placeholder: String) -> Bool? {
        func findField(in view: NSView) -> GotooCapsuleTextField? {
            if let field = view as? GotooCapsuleTextField, field.placeholderString == placeholder {
                return field
            }
            for sub in view.subviews {
                if let hit = findField(in: sub) { return hit }
            }
            return nil
        }
        return findField(in: bodyDoc)?.isEnabled
    }

    private let settingsSearchField = GotooCapsuleSearchField(frame: .zero)
    private let serviceStatusCard = PrefsServiceStatusCard(frame: .zero)
    private let searchEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("未找到匹配的设置项", font: DesignTokens.fontSmall(12), alignment: .center)
    private let sidebarTable = NSTableView(frame: .zero)
    private let sideScroll = GotooScrollView(frame: .zero)
    private let detailCard = GotooCardView(frame: .zero)
    private let detailContainer = NSView(frame: .zero)

    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(labelWithString: "")
    private let headerHairline = HairlineView(frame: .zero)
    private let bodyScroll = GotooScrollView(frame: .zero)
    private let bodyBottomFade = BottomFadeScrimView(frame: .zero)
    private let bodyDoc = FlippedView(frame: .zero)

    private enum SidebarRowItem {
        case page(PreferencesPageID)
        case groupSpacer
        case searchHit(PreferenceSearchEntry)
    }

    private static let lastPageDefaultsKey = "Gotoo.Preferences.LastSelectedPageID"
    private var selectedPage: PreferencesPageID = .general
    public var selectedPageID: PreferencesPageID { selectedPage }
    public var allPageIDs: [PreferencesPageID] { PreferencesPageID.allCases }
    public var selectedCategoryIndex: Int { PreferencesPageID.allCases.firstIndex(of: selectedPage) ?? 0 }
    private var sidebarRows: [SidebarRowItem] = []
    private var isSuppressingSidebarSelection = false
    private var sectionYOffsets: [String: CGFloat] = [:]
    private var sectionGroupBoxes: [String: FlippedSettingsGroupBoxView] = [:]
    private var currentBuildingSectionTitle: String?
    private var highlightClearWorkItem: DispatchWorkItem?
    private var bodyDocContentHeight: CGFloat = 0

    public var settingsSearchFieldForTesting: GotooCapsuleSearchField { settingsSearchField }
    public var serviceStatusCardForTesting: PrefsServiceStatusCard { serviceStatusCard }
    public var sidebarTableForTesting: NSTableView { sidebarTable }
    public var searchResultPageIDsForTesting: [PreferencesPageID] {
        sidebarRows.compactMap {
            if case .searchHit(let entry) = $0 { return entry.pageID }
            return nil
        }
    }

    // 非快捷键页签动态引用的输入/状态控件（切页签即重建）
    private var cloudDriveFallbackWindow: CloudDriveWindowController?
    private var hiddenPatternsField: GotooCapsuleTextField?
    private var hiddenPatternsDebounce: DispatchWorkItem?
    private var terminalChoices: [(name: String, path: String)] = []
    private var shellChoices: [(name: String, path: String)] = []
    private var editorChoices: [(name: String, path: String)] = []
    private var customTerminalCommandField: GotooCapsuleTextField?
    private var customTerminalCommandDebounce: DispatchWorkItem?
    private var sshDefaultUsernameField: GotooCapsuleTextField?
    private var sshDefaultUsernameDebounce: DispatchWorkItem?
    private var newColorRuleExtField: GotooCapsuleTextField?
    private var newTemplatePatternField: GotooCapsuleTextField?
    private var newQuickLaunchNameField: GotooCapsuleTextField?
    private var newQuickLaunchTargetField: GotooCapsuleTextField?
    private var newQuickLaunchKind: QuickLaunchKind = .shellCommand

    private var ollamaURLField: GotooCapsuleTextField?
    private var ollamaModelField: GotooCapsuleTextField?
    private var cloudURLField: GotooCapsuleTextField?
    private var cloudModelField: GotooCapsuleTextField?
    private var cloudKeyField: GotooCapsuleTextField?
    private var customIgnoreField: GotooCapsuleTextField?
    private var aiIgnoreDebounce: DispatchWorkItem?
    private var engineStatusLabel: NSTextField?
    private var probeEnginesBtn: GotooPillButton?
    private var engineProbeGeneration: UInt64 = 0
    private var indexStatusLabel: NSTextField?
    private var serviceHubIndexStatusLabel: NSTextField?
    private var mcpStatusLabel: NSTextField?
    private var defaultFileManagerStatusLabel: NSTextField?
    private var setDefaultFileManagerBtn: GotooPillButton?
    private var restoreFinderDefaultBtn: GotooPillButton?
    private var lastRenderedDefaultFileManagerStatus: DefaultFileManagerStatus?
    private var isUpdatingDefaultFileManager = false
    private var automationObserverID: UUID?
    private var tailscaleObserverID: UUID?
    private var sidebarObserverID: UUID?
    private var aiIndexObserverID: UUID?
    private var pluginManagerObserverID: UUID?
    private var pluginSettingsObserverID: UUID?
    private var isApplyingSidebarToggle = false
    private var pluginRegistryURLField: GotooCapsuleTextField?
    private var pluginRegistryURLDebounce: DispatchWorkItem?
    private var fontPickerButtons: [GotooFontPickerButton] = []
    private var tsHostnameField: GotooCapsuleTextField?
    private var tsControlURLField: GotooCapsuleTextField?
    private var tsTagsField: GotooCapsuleTextField?
    private var tsAuthKeyField: GotooCapsuleTextField?
    private var tsCustomCLIField: GotooCapsuleTextField?
    private var tsControlURLDebounce: DispatchWorkItem?
    private var tsTagsDebounce: DispatchWorkItem?
    private var tsCustomCLIDebounce: DispatchWorkItem?

    // 快捷键页签持久控件
    private let shortcutSearchField = GotooCapsuleSearchField(frame: .zero)
    private let shortcutsContainer = BackgroundView(frame: .zero)
    private let shortcutsScroll = GotooScrollView(frame: .zero)
    private let shortcutsBottomFade = BottomFadeScrimView(frame: .zero)
    private let shortcutsTable = NSTableView(frame: .zero)
    private let resetShortcutsBtn = GotooPillButton(title: "全部恢复默认", style: .neutral)
    private let conflictBanner = BackgroundView(frame: .zero)
    private let conflictIcon = GotooCenteredSymbolView(symbol: "exclamationmark.triangle.fill", pointSize: 12, weight: .medium, accessibilityLabel: "快捷键冲突")
    private let conflictLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let conflictOverrideBtn = GotooPillButton(title: "强制替换", style: .accent)
    private let conflictCancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private var filteredShortcuts: [ShortcutDescriptor] = ShortcutRegistry.allDescriptors
    private enum ShortcutDisplayRow {
        case section(String)
        case item(descriptor: ShortcutDescriptor, filteredIndex: Int)
    }
    private var shortcutDisplayRows: [ShortcutDisplayRow] = []
    private var recordingAction: ShortcutActionID?
    private var pendingConflict: (target: ShortcutActionID, conflict: ShortcutActionID, binding: KeyBinding)?
    private var shortcutMonitor: Any?

    public convenience init() {
        self.init(restoreLastCategory: true)
    }

    public init(restoreLastCategory: Bool) {
        let win = PreferencesPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "偏好设置"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        win.onCommandF = { [weak self] in
            self?.focusSettingsSearch()
        }
        win.onKeyDownIntercept = { [weak self] event in
            self?.handleSearchKeyboardEvent(event) ?? false
        }
        buildUI()
        registerForThemeUpdates()
        if PluginManager.shared.reloadGeneration == 0 {
            PluginManager.shared.reloadAll()
        }
        refreshServiceStatusCard()
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        var initialPage: PreferencesPageID = .general
        if restoreLastCategory && !isRunningTests,
            let savedRaw = UserDefaults.standard.string(forKey: Self.lastPageDefaultsKey),
            let saved = PreferencesPageID(rawValue: savedRaw)
        {
            initialPage = saved
        }
        showPage(initialPage)
        automationObserverID = AppState.shared.observe(.automationSettings) { [weak self] in
            guard let self, self.selectedPage == .general, self.window?.isVisible == true else { return }
            self.showPage(.general, preserveScroll: true)
        }
        tailscaleObserverID = AppState.shared.observe(.tailscale) { [weak self] in
            guard let self else { return }
            self.refreshServiceStatusCard()
            guard (self.selectedPage == .remoteHosts || self.selectedPage == .serviceHub),
                self.window?.isVisible == true
            else { return }
            guard !self.isEditingTailscaleTextField() else { return }
            self.showPage(self.selectedPage, preserveScroll: true)
        }
        sidebarObserverID = AppState.shared.observe(.sidebar) { [weak self] in
            guard let self,
                !self.isApplyingSidebarToggle,
                self.window?.isVisible == true,
                self.selectedPage == .locations
            else { return }
            self.showPage(.locations, preserveScroll: true)
        }
        aiIndexObserverID = AppState.shared.aiCoordinator.addIndexActivityObserver { [weak self] active in
            guard let self else { return }
            if active {
                let text = "正在更新本地文件索引，完成后自动刷新统计…"
                let col = AppState.shared.resolvedTheme.accent
                self.indexStatusLabel?.stringValue = text
                self.indexStatusLabel?.textColor = col
                self.serviceHubIndexStatusLabel?.stringValue = text
                self.serviceHubIndexStatusLabel?.textColor = col
            } else {
                self.refreshIndexCountAsync()
            }
        }
        pluginManagerObserverID = PluginManager.shared.observe { [weak self] in
            self?.handlePluginStateChanged()
        }
        pluginSettingsObserverID = AppState.shared.observe(.pluginSettings) { [weak self] in
            self?.handlePluginStateChanged()
        }
    }

    private func handlePluginStateChanged() {
        refreshServiceStatusCard()
        guard window?.isVisible == true else { return }
        guard selectedPage == .serviceHub || selectedPage == .plugins || selectedPage == .developer else { return }
        guard !isEditingPluginRegistryField() else { return }
        showPage(selectedPage, preserveScroll: true)
    }

    private func isEditingPluginRegistryField() -> Bool {
        guard let responder = window?.firstResponder as? NSView, let field = pluginRegistryURLField else { return false }
        return responder === field || responder.isDescendant(of: field)
    }

    private func setSidebarSectionVisibleFromPreferences(_ section: SidebarToggleableSection, visible: Bool) {
        isApplyingSidebarToggle = true
        AppState.shared.setSidebarSectionVisible(section, visible: visible)
        isApplyingSidebarToggle = false
    }

    private func setShowHiddenSidebarItemsFromPreferences(_ show: Bool) {
        isApplyingSidebarToggle = true
        AppState.shared.setShowHiddenSidebarItems(show)
        isApplyingSidebarToggle = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        let obs = [automationObserverID, tailscaleObserverID, sidebarObserverID, pluginSettingsObserverID].compactMap { $0 }
        let aiObs = aiIndexObserverID
        let pmObs = pluginManagerObserverID
        NotificationCenter.default.removeObserver(self)
        Task { @MainActor in
            for id in obs {
                AppState.shared.removeObserver(id)
            }
            if let aiObs {
                AppState.shared.aiCoordinator.removeIndexActivityObserver(aiObs)
            }
            if let pmObs {
                PluginManager.shared.removeObserver(pmObs)
            }
        }
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let sideW: CGFloat = 216
        let H = content.bounds.height
        let W = content.bounds.width

        settingsSearchField.placeholderString = "搜索设置"
        settingsSearchField.toolTip = "搜索设置项、分组或关键词 (⌘F)"
        settingsSearchField.textField.toolTip = "搜索设置项、分组或关键词 (⌘F)"
        let searchH = DesignTokens.scaledDimension(26)
        settingsSearchField.frame = NSRect(x: 12, y: H - 40 - searchH, width: sideW - 24, height: searchH)
        settingsSearchField.autoresizingMask = [.minYMargin]
        settingsSearchField.onTextChanged = { [weak self] query in
            self?.applySettingsSearch(query)
        }
        content.addSubview(settingsSearchField)

        serviceStatusCard.frame = NSRect(x: 10, y: H - 124, width: sideW - 20, height: 50)
        serviceStatusCard.autoresizingMask = [.minYMargin]
        serviceStatusCard.onClick = { [weak self] in
            self?.showPage(.serviceHub)
        }
        content.addSubview(serviceStatusCard)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
        col.width = sideW - 12
        sidebarTable.addTableColumn(col)
        sidebarTable.headerView = nil
        sidebarTable.style = .plain
        sidebarTable.backgroundColor = .clear
        sidebarTable.selectionHighlightStyle = .none
        sidebarTable.rowHeight = DesignTokens.scaledRowHeight(32)
        sidebarTable.intercellSpacing = NSSize(width: 0, height: 2)
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        sidebarTable.target = self
        sidebarTable.action = #selector(sidebarTableRowClicked(_:))
        GotooAccessibilityHelpers.labelTable(sidebarTable, label: "设置分类列表")

        sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, H - 144))
        sideScroll.documentView = sidebarTable
        sideScroll.drawsBackground = false
        sideScroll.borderType = .noBorder
        sideScroll.autoresizingMask = [.height]
        content.addSubview(sideScroll)

        searchEmptyLabel.textColor = theme.inkTertiary
        searchEmptyLabel.frame = NSRect(x: 16, y: floor(H * 0.48), width: sideW - 32, height: 24)
        searchEmptyLabel.isHidden = true
        content.addSubview(searchEmptyLabel)

        detailCard.useSheetCanvasSurface = true
        detailCard.showsShadow = false
        detailCard.frame = NSRect(x: sideW, y: 12, width: W - sideW - 12, height: H - 24)
        detailCard.autoresizingMask = [.width, .height]
        detailCard.layoutSubtreeIfNeeded()
        content.addSubview(detailCard)

        detailContainer.frame = detailCard.contentContainer.bounds
        detailContainer.autoresizingMask = [.width, .height]
        detailCard.contentContainer.addSubview(detailContainer)

        bodyBottomFade.attach(to: bodyScroll) { [weak self] in
            guard let self, self.selectedPage != .shortcuts else { return nil }
            return self.bodyDoc.frame.height
        }
        shortcutsBottomFade.attach(to: shortcutsScroll) { [weak self] in
            guard let self, self.selectedPage == .shortcuts, self.shortcutsTable.numberOfRows > 0 else { return nil }
            return self.shortcutsTable.rect(ofRow: self.shortcutsTable.numberOfRows - 1).maxY
        }

        rebuildSidebarRows()
        refreshServiceStatusCard()
        rebuildKeyViewLoop()
    }

    /// 按确定性逻辑顺序重建设置窗口键视图循环（搜索框 → 服务状态卡 → 分类列表 → 详情内容区）。
    public func rebuildKeyViewLoop() {
        guard let window else { return }
        GotooKeyViewLoop.rebuild(
            in: window,
            orderedRoots: [
                settingsSearchField.textField,
                serviceStatusCard,
                sidebarTable,
                detailContainer,
            ],
            preferredInitialFirstResponder: sidebarTable
        )
    }

    public func applyTextScale() {
        sidebarTable.rowHeight = DesignTokens.scaledRowHeight(32)
        shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
        if sidebarTable.numberOfRows > 0 {
            sidebarTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<sidebarTable.numberOfRows))
        }
        if shortcutsTable.numberOfRows > 0 {
            shortcutsTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<shortcutsTable.numberOfRows))
        }
        layoutSidebarArea()
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        settingsSearchField.applyTheme()
        DesignTokens.refreshFonts(in: settingsSearchField)
        searchEmptyLabel.textColor = theme.inkTertiary
        DesignTokens.refreshFonts(in: serviceStatusCard)
        serviceStatusCard.refreshColors()
        refreshServiceStatusCard()
        detailCard.applyTheme()
        DesignTokens.refreshFonts(in: shortcutSearchField)
        sideScroll.applyThemeToScrollers()
        bodyScroll.applyThemeToScrollers()
        shortcutsScroll.applyThemeToScrollers()
        applyTextScale()
        sidebarTable.reloadData()
        showPage(selectedPage)
    }

    public func selectPage(_ page: PreferencesPageID) {
        showPage(page)
    }

    public func applySettingsSearchForTesting(_ query: String) {
        settingsSearchField.stringValue = query
        applySettingsSearch(query)
    }

    public func selectSearchHitForTesting(at index: Int) {
        let hits: [PreferenceSearchEntry] = sidebarRows.compactMap {
            if case .searchHit(let entry) = $0 { return entry }
            return nil
        }
        guard let entry = hits[safe: index] else { return }
        showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
    }

    private func focusSettingsSearch() {
        guard let win = window else { return }
        win.makeFirstResponder(settingsSearchField.textField)
        settingsSearchField.textField.selectText(nil)
    }

    private func handleSearchKeyboardEvent(_ event: NSEvent) -> Bool {
        guard recordingAction == nil,
            let win = window,
            let responder = win.firstResponder as? NSView,
            responder.isDescendant(of: settingsSearchField)
        else {
            return false
        }
        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if event.keyCode == 53 {  // Esc
            if isSearching {
                settingsSearchField.stringValue = ""
                applySettingsSearch("")
                return true
            }
            return false
        }
        guard isSearching else { return false }
        let hitIndices = sidebarRows.indices.filter {
            if case .searchHit = sidebarRows[$0] { return true }
            return false
        }
        guard !hitIndices.isEmpty else { return false }
        switch event.keyCode {
        case 125:  // Down Arrow
            let cur = sidebarTable.selectedRow
            let next = hitIndices.first(where: { $0 > cur }) ?? hitIndices[0]
            sidebarTable.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            sidebarTable.scrollRowToVisible(next)
            refreshVisibleSearchHitSelection()
            return true
        case 126:  // Up Arrow
            let cur = sidebarTable.selectedRow
            let prev = hitIndices.last(where: { $0 < cur }) ?? hitIndices[hitIndices.count - 1]
            sidebarTable.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            sidebarTable.scrollRowToVisible(prev)
            refreshVisibleSearchHitSelection()
            return true
        case 36, 76:  // Return / Enter
            let targetRow = hitIndices.contains(sidebarTable.selectedRow) ? sidebarTable.selectedRow : hitIndices[0]
            if case .searchHit(let entry) = sidebarRows[targetRow] {
                showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
            }
            return true
        default:
            return false
        }
    }

    private func applySettingsSearch(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildSidebarRows(query: trimmed)
        layoutSidebarArea()
    }

    private func rebuildSidebarRows(query: String? = nil) {
        let q = (query ?? settingsSearchField.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            var rows: [SidebarRowItem] = []
            for (groupIdx, group) in PreferencesPageID.sidebarGroups.enumerated() {
                if groupIdx > 0 {
                    rows.append(.groupSpacer)
                }
                for page in group {
                    rows.append(.page(page))
                }
            }
            sidebarRows = rows
            searchEmptyLabel.isHidden = true
        } else {
            let hits = PreferenceSearchIndex.search(q)
            sidebarRows = hits.map { .searchHit($0) }
            searchEmptyLabel.isHidden = !hits.isEmpty
        }
        isSuppressingSidebarSelection = true
        sidebarTable.reloadData()
        if q.isEmpty {
            if let rowIdx = sidebarRows.firstIndex(where: {
                if case .page(let id) = $0 { return id == selectedPage }
                return false
            }) {
                sidebarTable.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            } else {
                sidebarTable.deselectAll(nil)
            }
        } else if !sidebarRows.isEmpty {
            sidebarTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        isSuppressingSidebarSelection = false
    }

    private func layoutSidebarArea() {
        guard let content = window?.contentView else { return }
        let sideW: CGFloat = 216
        let H = content.bounds.height
        let searchH = DesignTokens.scaledDimension(26)
        let searchY = H - 40 - searchH
        settingsSearchField.frame = NSRect(x: 12, y: searchY, width: sideW - 24, height: searchH)
        let cardH = DesignTokens.scaledDimension(50)
        let cardY = searchY - 8 - cardH
        serviceStatusCard.frame = NSRect(x: 10, y: cardY, width: sideW - 20, height: cardH)
        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        serviceStatusCard.isHidden = isSearching
        if isSearching {
            sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, searchY - 20))
        } else {
            sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, cardY - 20))
        }
        let emptyH = DesignTokens.scaledDimension(24)
        searchEmptyLabel.frame = NSRect(x: 16, y: floor(H * 0.48), width: sideW - 32, height: emptyH)
    }

    private func refreshServiceStatusCard() {
        let settings = AppState.shared.settings
        let ts = AppState.shared.tailscaleStatus
        var parts: [String] = ["AI 就绪"]
        if ts.state.isRunning {
            parts.append("Tailscale 在线")
        } else if settings.tailscaleEmbeddedEnabled {
            parts.append("Tailscale \(ts.state.statusDescription)")
        } else {
            parts.append("MCP 就绪")
        }
        if settings.pluginSystem.enabled {
            parts.append("已启用 \(PluginManager.shared.enabledPlugins.count) 个插件")
        } else {
            parts.append("插件已停用")
        }
        serviceStatusCard.statusSummaryText = parts.joined(separator: " · ")
        if case .error = ts.state {
            serviceStatusCard.isServiceHealthy = false
        } else {
            serviceStatusCard.isServiceHealthy = true
        }
        serviceStatusCard.isSelected = (selectedPage == .serviceHub)
        serviceStatusCard.refreshColors()
    }

    public func showPage(_ page: PreferencesPageID, preserveScroll: Bool? = nil, scrollToSection: String? = nil) {
        stopShortcutRecording()
        highlightClearWorkItem?.cancel()
        highlightClearWorkItem = nil

        let shouldPreserveScroll = preserveScroll ?? (page == selectedPage && page != .shortcuts && scrollToSection == nil && !bodyDoc.subviews.isEmpty)
        let savedScrollOrigin = shouldPreserveScroll ? bodyScroll.contentView.bounds.origin : .zero
        selectedPage = page
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            UserDefaults.standard.set(page.rawValue, forKey: Self.lastPageDefaultsKey)
        }
        window?.title = "\(page.title) — Gotoo 设置"

        serviceStatusCard.isSelected = (page == .serviceHub)
        serviceStatusCard.refreshColors()

        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !isSearching {
            isSuppressingSidebarSelection = true
            if let rowIdx = sidebarRows.firstIndex(where: {
                if case .page(let id) = $0 { return id == page }
                return false
            }) {
                sidebarTable.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            } else {
                sidebarTable.deselectAll(nil)
            }
            isSuppressingSidebarSelection = false
            for r in 0..<sidebarRows.count {
                if case .page(let p) = sidebarRows[r],
                    let cell = sidebarTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? PrefsSidebarCell
                {
                    cell.configure(descriptor: p.descriptor, selected: p == page)
                }
            }
        }

        clearTransientRefs()
        sectionYOffsets.removeAll()
        sectionGroupBoxes.removeAll()
        currentBuildingSectionTitle = nil
        detailContainer.subviews.forEach { $0.removeFromSuperview() }
        bodyDoc.subviews.forEach { $0.removeFromSuperview() }

        let theme = AppState.shared.resolvedTheme
        let settings = AppState.shared.settings
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }

        let W = detailContainer.bounds.width
        let H = detailContainer.bounds.height

        // 固定顶部页头
        let headerH: CGFloat = 68
        headerTitleLabel.stringValue = page.title
        headerTitleLabel.font = DesignTokens.fontTitle(16.5)
        headerTitleLabel.textColor = theme.inkPrimary
        headerTitleLabel.frame = NSRect(x: 24, y: H - 36, width: W - 48, height: 22)
        headerTitleLabel.autoresizingMask = [.width, .minYMargin]

        headerSubtitleLabel.stringValue = page.subtitle
        headerSubtitleLabel.font = DesignTokens.fontSmall(11.5)
        headerSubtitleLabel.textColor = theme.inkSecondary
        headerSubtitleLabel.lineBreakMode = .byTruncatingTail
        headerSubtitleLabel.frame = NSRect(x: 24, y: H - 56, width: W - 48, height: 16)
        headerSubtitleLabel.autoresizingMask = [.width, .minYMargin]

        headerHairline.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        headerHairline.frame = NSRect(x: 24, y: H - headerH, width: W - 48, height: 0.5)
        headerHairline.autoresizingMask = [.width, .minYMargin]

        detailContainer.addSubview(headerTitleLabel)
        detailContainer.addSubview(headerSubtitleLabel)
        detailContainer.addSubview(headerHairline)

        if page == .shortcuts {
            buildShortcutsPage(in: detailContainer, width: W, topY: H - headerH - 12, theme: theme)
            rebuildKeyViewLoop()
            return
        }

        bodyScroll.frame = NSRect(x: 0, y: 10, width: W, height: max(80, H - headerH - 12))
        bodyScroll.autoresizingMask = [.width, .height]
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.hasVerticalScroller = true
        if bodyScroll.documentView !== bodyDoc {
            bodyScroll.documentView = bodyDoc
        }
        detailContainer.addSubview(bodyScroll)

        bodyBottomFade.baseColor = theme.surfaceBackground
        bodyBottomFade.frame = NSRect(x: 1, y: 10, width: max(0, W - 2), height: 24)
        bodyBottomFade.autoresizingMask = [.width, .maxYMargin]
        detailContainer.addSubview(bodyBottomFade)

        let docW = W
        let contentTop: CGFloat = 14
        let nextY: CGFloat
        switch page {
        case .serviceHub:
            nextY = buildServiceHubPage(in: bodyDoc, width: docW, startY: contentTop, theme: theme)
        case .general:
            nextY = buildGeneralPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .locations:
            nextY = buildLocationsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .remoteHosts:
            nextY = buildRemoteHostsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .interface:
            nextY = buildInterfacePage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .themes:
            nextY = buildThemesPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .terminal:
            nextY = buildTerminalPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .shortcuts:
            nextY = contentTop
        case .ai:
            nextY = buildAIPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .plugins:
            nextY = buildPluginsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .notifications:
            nextY = buildNotificationsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .developer:
            nextY = buildDeveloperPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        }

        bodyDocContentHeight = nextY + 24
        bodyDoc.frame = NSRect(x: 0, y: 0, width: docW, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
        bodyScroll.layoutSubtreeIfNeeded()
        if let scrollToSection, let sectionY = sectionYOffsets[scrollToSection] {
            let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
            let targetY = max(0, min(maxScrollY, sectionY - 12))
            bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            highlightSectionGroupBox(titled: scrollToSection, theme: theme)
        } else if shouldPreserveScroll {
            let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
            let targetY = max(0, min(savedScrollOrigin.y, maxScrollY))
            bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        } else {
            bodyScroll.contentView.scroll(to: .zero)
        }
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        bodyBottomFade.refreshVisibility()
        rebuildKeyViewLoop()
    }

    private func highlightSectionGroupBox(titled sectionTitle: String, theme: ResolvedTheme) {
        guard let box = sectionGroupBoxes[sectionTitle] else { return }
        let originalColor = box.borderColor
        let originalWidth = box.borderWidth
        box.borderColor = theme.accent.withAlphaComponent(0.85)
        box.borderWidth = 1.5
        let work = DispatchWorkItem { [weak box] in
            guard let box else { return }
            box.borderColor = originalColor
            box.borderWidth = originalWidth
        }
        highlightClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: work)
    }

    private func clearTransientRefs() {
        fontPickerButtons.forEach { $0.closePopover() }
        fontPickerButtons.removeAll()
        hiddenPatternsDebounce?.cancel()
        hiddenPatternsDebounce = nil
        customTerminalCommandDebounce?.cancel()
        customTerminalCommandDebounce = nil
        sshDefaultUsernameDebounce?.cancel()
        sshDefaultUsernameDebounce = nil
        aiIgnoreDebounce?.cancel()
        aiIgnoreDebounce = nil
        hiddenPatternsField = nil
        customTerminalCommandField = nil
        sshDefaultUsernameField = nil
        ollamaURLField = nil
        ollamaModelField = nil
        cloudURLField = nil
        cloudModelField = nil
        cloudKeyField = nil
        customIgnoreField = nil
        engineStatusLabel = nil
        indexStatusLabel = nil
        serviceHubIndexStatusLabel = nil
        mcpStatusLabel = nil
        defaultFileManagerStatusLabel = nil
        setDefaultFileManagerBtn = nil
        restoreFinderDefaultBtn = nil
        lastRenderedDefaultFileManagerStatus = nil
        tsControlURLDebounce?.cancel()
        tsControlURLDebounce = nil
        tsTagsDebounce?.cancel()
        tsTagsDebounce = nil
        tsCustomCLIDebounce?.cancel()
        tsCustomCLIDebounce = nil
        tsHostnameField = nil
        tsControlURLField = nil
        tsTagsField = nil
        tsAuthKeyField = nil
        tsCustomCLIField = nil
        pluginRegistryURLDebounce?.cancel()
        pluginRegistryURLDebounce = nil
        pluginRegistryURLField = nil
    }

    // MARK: - 页签：服务中枢

    private func buildServiceHubPage(in doc: NSView, width: CGFloat, startY: CGFloat, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let tsStatus = AppState.shared.tailscaleStatus

        y = addSectionHeading("运行总览", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let aiIdxLbl = NSTextField(labelWithString: "正在读取本地语义索引统计…")
        aiIdxLbl.font = DesignTokens.fontSmall(11)
        aiIdxLbl.textColor = theme.inkTertiary
        aiIdxLbl.lineBreakMode = .byTruncatingTail
        self.serviceHubIndexStatusLabel = aiIdxLbl

        let goAIBtn = GotooPillButton(title: "AI 与智能…", symbol: "sparkles", style: .neutral)
        goAIBtn.controlSize = .small
        goAIBtn.target = self
        goAIBtn.action = #selector(openAIPageFromHubClicked)

        let reindexBtn = GotooPillButton(title: "立即索引", style: .neutral)
        reindexBtn.controlSize = .small
        reindexBtn.target = self
        reindexBtn.action = #selector(rebuildIndexClicked)

        let tsLbl = NSTextField(labelWithString: tsStatus.state.statusDescription + (tsStatus.source == .none ? "" : " · \(tsStatus.source.displayName)"))
        tsLbl.font = DesignTokens.fontSmall(11)
        tsLbl.textColor = tsStatus.state.isRunning ? theme.success : theme.inkTertiary
        tsLbl.lineBreakMode = .byTruncatingTail

        let goTSBtn = GotooPillButton(title: "远程主机…", symbol: "globe", style: .neutral)
        goTSBtn.controlSize = .small
        goTSBtn.target = self
        goTSBtn.action = #selector(openTailscaleCategoryClicked)

        let mcpLbl = NSTextField(labelWithString: "外部 AI 助手连接已就绪（仅限只读搜索与变更提案）")
        mcpLbl.font = DesignTokens.fontSmall(11)
        mcpLbl.textColor = theme.inkTertiary
        mcpLbl.lineBreakMode = .byTruncatingTail

        let copyMCPBtn = GotooPillButton(title: "复制配置", symbol: "doc.on.doc", style: .neutral)
        copyMCPBtn.controlSize = .small
        copyMCPBtn.target = self
        copyMCPBtn.action = #selector(copyMCPConfig)

        let pluginSettings = AppState.shared.settings.pluginSystem
        let loadedPlugins = PluginManager.shared.plugins
        let enabledPlugins = PluginManager.shared.enabledPlugins
        let pluginDiagnostics = PluginManager.shared.diagnostics
        let pluginStatusText: String
        if !pluginSettings.enabled {
            pluginStatusText = "插件已停用（已发现 \(loadedPlugins.count) 个插件）"
        } else if pluginDiagnostics.isEmpty {
            pluginStatusText = "已启用 \(enabledPlugins.count) 个插件 · 共发现 \(loadedPlugins.count) 个"
        } else {
            pluginStatusText = "已启用 \(enabledPlugins.count) 个插件 · 共发现 \(loadedPlugins.count) 个 · \(pluginDiagnostics.count) 条异常"
        }
        let pluginLbl = NSTextField(labelWithString: pluginStatusText)
        pluginLbl.font = DesignTokens.fontSmall(11)
        pluginLbl.textColor = (pluginSettings.enabled && pluginDiagnostics.isEmpty) ? theme.success : theme.inkTertiary
        pluginLbl.lineBreakMode = .byTruncatingTail

        let reloadPluginsHubBtn = GotooPillButton(title: "重载插件", symbol: "arrow.clockwise", style: .neutral)
        reloadPluginsHubBtn.controlSize = .small
        reloadPluginsHubBtn.target = self
        reloadPluginsHubBtn.action = #selector(reloadPluginsClicked)

        let goPluginsBtn = GotooPillButton(title: "插件与社区…", symbol: "puzzlepiece.extension", style: .neutral)
        goPluginsBtn.controlSize = .small
        goPluginsBtn.target = self
        goPluginsBtn.action = #selector(openPluginsPageFromHubClicked)

        y = addSettingGroup(
            [
                .statusAction(title: "本地 AI 与语义索引", statusLabel: aiIdxLbl, buttons: [reindexBtn, goAIBtn]),
                .statusAction(title: "Tailscale 组网服务", statusLabel: tsLbl, buttons: [goTSBtn]),
                .statusAction(title: "Gotoo MCP 外部代理接口", statusLabel: mcpLbl, buttons: [copyMCPBtn]),
                .statusAction(title: "插件运行时与社区", statusLabel: pluginLbl, buttons: [reloadPluginsHubBtn, goPluginsBtn]),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("数据目录与 MCP 诊断", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let openSupportBtn = GotooPillButton(title: "配置目录", style: .neutral)
        openSupportBtn.controlSize = .small
        openSupportBtn.identifier = NSUserInterfaceItemIdentifier("datadir:support")
        openSupportBtn.target = self
        openSupportBtn.action = #selector(openSupportSubdirClicked(_:))

        let openIndexDirBtn = GotooPillButton(title: "语义索引", style: .neutral)
        openIndexDirBtn.controlSize = .small
        openIndexDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:index")
        openIndexDirBtn.target = self
        openIndexDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPendingDirBtn = GotooPillButton(title: "MCP 待审", style: .neutral)
        openPendingDirBtn.controlSize = .small
        openPendingDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:pending")
        openPendingDirBtn.target = self
        openPendingDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let mcpExe = Bundle.main.executablePath ?? "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let copyMCPDiagBtn = GotooPillButton(title: "复制 MCP 配置", symbol: "doc.on.doc", style: .neutral)
        copyMCPDiagBtn.controlSize = .small
        copyMCPDiagBtn.target = self
        copyMCPDiagBtn.action = #selector(copyMCPConfig)

        let openSpecBtn = GotooPillButton(title: "打开规范文档", symbol: "doc.text", style: .neutral)
        openSpecBtn.controlSize = .small
        openSpecBtn.target = self
        openSpecBtn.action = #selector(openPluginArchSpecClicked)

        let exportDiagBtn = GotooPillButton(title: "导出诊断包…", symbol: "square.and.arrow.up", style: .neutral)
        exportDiagBtn.controlSize = .small
        exportDiagBtn.target = self
        exportDiagBtn.action = #selector(exportDiagnosticsClicked)

        y = addSettingGroup(
            [
                .action(
                    title: "配置与索引数据目录",
                    subtitle: (SettingsStore.defaultDirectory.path as NSString).abbreviatingWithTildeInPath,
                    buttons: [openIndexDirBtn, openSupportBtn]
                ),
                .action(
                    title: "MCP 待审队列与命令行诊断",
                    subtitle: "在访达中检查 Ghost-Diff 待审 JSON · \(mcpExe) --mcp-stdio",
                    buttons: [copyMCPDiagBtn, openPendingDirBtn]
                ),
                .action(
                    title: "系统与日志诊断包",
                    subtitle: "导出应用版本、macOS 环境、近期日志、已脱敏的配置摘要与架构规范",
                    buttons: [openSpecBtn, exportDiagBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        refreshIndexCountAsync()
        return y
    }

    // MARK: - 页签：主题与字体

    private func buildThemesPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("主题预设", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 5 主题微缩色卡组
        let groupBox = makeGroupBox(x: cardX, y: y, width: cardW, theme: theme)
        let pad: CGFloat = 12
        let gap: CGFloat = 10
        let presets = ThemePreset.allCases
        let swatchW = floor((cardW - pad * 2 - gap * CGFloat(presets.count - 1)) / CGFloat(presets.count))
        let swatchH: CGFloat = 68

        for (idx, preset) in presets.enumerated() {
            let sx = pad + CGFloat(idx) * (swatchW + gap)
            let isSelected = (preset == settings.themePreset)
            let swatch = ThemeSwatchButton(
                preset: preset,
                appearanceMode: settings.appearanceMode,
                isSelected: isSelected
            ) { [weak self] picked in
                AppState.shared.applyTheme(preset: picked)
                self?.applyTheme()
            }
            swatch.frame = NSRect(x: sx, y: pad, width: swatchW, height: swatchH)
            groupBox.addSubview(swatch)
        }

        let subtitleLbl = NSTextField(labelWithString: "\(settings.themePreset.localizedTitle)：\(settings.themePreset.subtitle)")
        subtitleLbl.font = DesignTokens.fontSmall(11)
        subtitleLbl.textColor = theme.inkSecondary
        subtitleLbl.lineBreakMode = .byTruncatingTail
        subtitleLbl.frame = NSRect(x: pad, y: pad + swatchH + 10, width: cardW - pad * 2, height: 15)
        groupBox.addSubview(subtitleLbl)

        let boxH = pad * 2 + swatchH + 28
        groupBox.frame.size.height = boxH
        doc.addSubview(groupBox)
        y += boxH + 16

        y = addSectionHeading("外观与材质", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .segmented(
                    title: "外观模式",
                    subtitle: "浅色、深色或自动跟随 macOS 系统外观",
                    titles: AppearanceMode.allCases.map(\.localizedTitle),
                    selectedIndex: AppearanceMode.allCases.firstIndex(of: settings.appearanceMode) ?? 0
                ) { [weak self] idx in
                    guard let a = AppearanceMode.allCases[safe: idx] else { return }
                    AppState.shared.applyTheme(appearance: a)
                    self?.applyTheme()
                },
                .toggle(
                    title: "浮层毛玻璃质感",
                    subtitle: "命令面板与审批浮层使用自适应半透明材质（macOS 26+ 启用 Liquid Glass，低透明度自动降级）",
                    isOn: settings.ai.enableLiquidGlass
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.enableLiquidGlass.toggle() }
                    AppState.shared.applyTheme(preset: AppState.shared.settings.themePreset)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("字体自定义", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let uiFontMissing = !settings.uiFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.uiFontFamily)
        let termFontMissing = !settings.terminalFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.terminalFontFamily)
        let uiFontSubtitle =
            uiFontMissing
            ? "所选字体「\(settings.uiFontFamily)」未安装，已自动回退系统默认字体"
            : "应用于列表、侧栏、标签栏、弹窗与提示的界面显示字体"
        let termFontSubtitle =
            termFontMissing
            ? "所选字体「\(settings.terminalFontFamily)」未安装，已自动回退系统默认等宽字体"
            : "应用于内置终端与代码预览；默认筛选等宽字体，支持切换全部系统字体"

        y = addSettingGroup(
            [
                makeFontPickerRow(
                    mode: .ui,
                    selectedFamily: settings.uiFontFamily,
                    title: "界面字体",
                    subtitle: uiFontSubtitle,
                    subtitleHighlightedWarning: uiFontMissing
                ) { [weak self] picked in
                    AppState.shared.applyUIFontFamily(picked)
                    self?.applyTheme()
                },
                makeFontPreviewRow(
                    mode: .ui,
                    familyName: settings.uiFontFamily,
                    fontSize: 12.5
                ),
                makeFontPickerRow(
                    mode: .terminal,
                    selectedFamily: settings.terminalFontFamily,
                    title: "终端字体",
                    subtitle: termFontSubtitle,
                    subtitleHighlightedWarning: termFontMissing
                ) { [weak self] picked in
                    AppState.shared.applyTerminalFontFamily(picked)
                    AppState.shared.applyTerminalFontFamily(picked)
                    self?.showPage(.themes, preserveScroll: true)
                },
                makeFontPreviewRow(
                    mode: .terminal,
                    familyName: settings.terminalFontFamily,
                    fontSize: CGFloat(settings.embeddedTerminalFontSize)
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件规则着色（仅列表视图）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var colorRows: [SettingRow] = [
            .toggle(
                title: "按规则为文件和文件夹着色",
                subtitle: "依据扩展名、大小或近期修改自动施加文本与背景色调",
                isOn: settings.fileColoringEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringEnabled.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(
                title: "选中项目时忽略自定义着色",
                subtitle: "高亮选中行时恢复标准高对比文字，避免背景混色干扰",
                isOn: settings.fileColoringIgnoreSelected
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringIgnoreSelected.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
        ]
        for rule in settings.fileColorRules {
            let descParts: [String] = [
                rule.extensions.isEmpty ? nil : "扩展名: " + rule.extensions.joined(separator: ", "),
                rule.namePattern.isEmpty ? nil : "名称: \(rule.namePattern)",
                rule.minSizeBytes.map { "≥ \(FileSizeFormatter.formatSystem($0))" },
                rule.maxModifiedAgeHours.map { "近 \(Int($0)) 小时内修改" },
            ].compactMap { $0 }
            let ruleSub = descParts.isEmpty ? rule.target.localizedTitle : "\(rule.target.localizedTitle) · \(descParts.joined(separator: " · "))"
            let ruleID = rule.id
            colorRows.append(
                .customView(height: 46) { [weak self] rowView, rowW, t in
                    self?.populateManageRow(
                        in: rowView,
                        width: rowW,
                        height: 46,
                        title: rule.name,
                        subtitle: ruleSub,
                        swatchHex: rule.textColorHex ?? rule.backgroundColorHex,
                        deleteKey: "color:\(ruleID.uuidString)",
                        isOn: rule.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.fileColorRules.firstIndex(where: { $0.id == ruleID }) {
                                    s.fileColorRules[idx].isEnabled = on
                                }
                            }
                            AppState.shared.applyDensity(AppState.shared.settings.density)
                        },
                        theme: t
                    )
                })
        }

        let extAddField = GotooCapsuleTextField()
        extAddField.font = DesignTokens.fontMonoDigits(11.5)
        extAddField.placeholderString = "快速新增扩展名规则，例如: log, md, csv"
        extAddField.setAccessibilityLabel("新增颜色规则扩展名")
        self.newColorRuleExtField = extAddField

        let addColorRuleBtn = GotooPillButton(title: "添加规则", style: .accent)
        addColorRuleBtn.controlSize = .small
        addColorRuleBtn.target = self
        addColorRuleBtn.action = #selector(addColorRuleClicked)

        let resetColorRulesBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetColorRulesBtn.controlSize = .small
        resetColorRulesBtn.target = self
        resetColorRulesBtn.action = #selector(resetColorRulesClicked)

        colorRows.append(
            .customView(height: 44) { rowView, rowW, _ in
                resetColorRulesBtn.frame = NSRect(x: rowW - 14 - 72, y: 9, width: 72, height: 26)
                addColorRuleBtn.frame = NSRect(x: rowW - 14 - 72 - 8 - 72, y: 9, width: 72, height: 26)
                extAddField.frame = NSRect(x: 14, y: 8, width: max(120, rowW - 14 - 72 - 8 - 72 - 10 - 14), height: 28)
                rowView.addSubview(extAddField)
                rowView.addSubview(addColorRuleBtn)
                rowView.addSubview(resetColorRulesBtn)
            })
        y = addSettingGroup(colorRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：界面与浏览

    private func buildInterfacePage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("默认视图与节奏", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let textScalePresets: [Double] = [1.0, 1.25, 1.5, 1.75, 2.0]
        let currentTextScalePct = Int(round(settings.textScale * 100.0))
        let nearestScaleIdx =
            textScalePresets.enumerated().min(by: {
                abs($0.element - settings.textScale) < abs($1.element - settings.textScale)
            })?.offset ?? 0
        let activeScale = DesignTokens.activeTextScale
        let scaleTitleH = max(17, ceil(17 * activeScale))
        let scaleSubH = max(15, ceil(15 * activeScale))
        let scaleCtrlH = max(26, ceil(26 * activeScale))
        let scaleRowH = 10 + scaleTitleH + 4 + scaleSubH + 8 + scaleCtrlH + 10
        let textScaleRow: SettingRow = .customView(height: scaleRowH) { [weak self] rowView, rowW, t in
            let padX: CGFloat = 14
            let textW = max(140, rowW - padX * 2)
            let titleLbl = NSTextField(labelWithString: "全局界面文字缩放")
            titleLbl.font = DesignTokens.fontBody(13)
            titleLbl.textColor = t.inkPrimary
            titleLbl.frame = NSRect(x: padX, y: 10, width: textW, height: scaleTitleH)
            rowView.addSubview(titleLbl)

            let subLbl = NSTextField(labelWithString: "当前：\(currentTextScalePct)% · 支持在「视图」菜单使用 ⌘= / ⌘- / ⌘0 实时缩放（100%–200%）")
            subLbl.font = DesignTokens.fontSmall(11)
            subLbl.textColor = t.inkTertiary
            subLbl.lineBreakMode = .byTruncatingTail
            subLbl.frame = NSRect(x: padX, y: 10 + scaleTitleH + 4, width: textW, height: scaleSubH)
            rowView.addSubview(subLbl)

            let ctrlY = 10 + scaleTitleH + 4 + scaleSubH + 8
            let resetBtn = GotooPillButton(title: "重置", style: .neutral)
            resetBtn.controlSize = .small
            resetBtn.setAccessibilityLabel("重置全局界面文字缩放为 100%")
            resetBtn.isEnabled = abs(settings.textScale - 1.0) > 0.001
            resetBtn.target = self
            resetBtn.action = #selector(PreferencesWindowController.resetTextScaleClicked)
            let resetW = max(60, ceil(resetBtn.intrinsicContentSize.width) + 8)

            let seg = GotooSegmentedPill(titles: textScalePresets.map { "\(Int(round($0 * 100)))%" })
            seg.setAccessibilityLabel("全局界面文字缩放")
            seg.selectedIndex = nearestScaleIdx
            seg.onSelect = { idx in
                let preset = textScalePresets[safe: idx] ?? 1.0
                AppState.shared.applyTextScale(preset)
            }
            let maxSegW = max(160, rowW - padX * 2 - resetW - 10)
            let segW = min(maxSegW, max(seg.intrinsicContentSize.width + 18, 260))
            seg.frame = NSRect(x: padX, y: ctrlY, width: segW, height: scaleCtrlH)
            resetBtn.frame = NSRect(x: rowW - padX - resetW, y: ctrlY, width: resetW, height: scaleCtrlH)
            rowView.addSubview(seg)
            rowView.addSubview(resetBtn)
        }

        y = addSettingGroup(
            [
                .segmented(
                    title: "新建标签/窗格默认视图",
                    subtitle: "控制打开新标签页或分屏新增窗格时的初始展示形态",
                    titles: ViewMode.allCases.map(\.localizedTitle),
                    selectedIndex: ViewMode.allCases.firstIndex(of: settings.defaultViewMode) ?? 0
                ) { idx in
                    guard let mode = ViewMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultViewMode = mode }
                },
                .segmented(
                    title: "列表与侧栏密度",
                    subtitle: "紧凑适合信息密集浏览，宽松提供更大点击热区",
                    titles: DensityMode.allCases.map(\.localizedTitle),
                    selectedIndex: DensityMode.allCases.firstIndex(of: settings.density) ?? 1
                ) { idx in
                    guard let d = DensityMode.allCases[safe: idx] else { return }
                    AppState.shared.applyDensity(d)
                },
                textScaleRow,
                .segmented(
                    title: "界面动效档位",
                    subtitle: "影响侧栏折叠与呼吸指示灯；若开启系统减弱动态效果则自动停用",
                    titles: MotionSpeed.allCases.map(\.localizedTitle),
                    selectedIndex: MotionSpeed.allCases.firstIndex(of: settings.motionSpeed) ?? 0
                ) { idx in
                    guard let m = MotionSpeed.allCases[safe: idx] else { return }
                    AppState.shared.applyMotionSpeed(m)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("排序与分组", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearSavedSortBtn = GotooPillButton(title: "清除全部目录记忆", style: .neutral)
        clearSavedSortBtn.controlSize = .small
        clearSavedSortBtn.isEnabled = !settings.folderSortPreferences.isEmpty
        clearSavedSortBtn.target = self
        clearSavedSortBtn.action = #selector(clearFolderSortPreferencesClicked)

        y = addSettingGroup(
            [
                .popup(
                    title: "全局默认排序方式",
                    subtitle: "未单独设置过排序的目录将默认按此维度排列",
                    items: SortKey.allCases.map(\.localizedTitle),
                    selectedIndex: SortKey.allCases.firstIndex(of: settings.defaultSortKey) ?? 0
                ) { [weak self] idx, _ in
                    guard let key = SortKey.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings {
                        $0.defaultSortKey = key
                        $0.defaultSortAscending = key.defaultAscending
                    }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                    self?.showPage(.interface)
                },
                .segmented(
                    title: "默认排序方向",
                    subtitle: "设置全局默认排序的升序或降序",
                    titles: [settings.defaultSortKey.ascendingLabel, settings.defaultSortKey.descendingLabel],
                    selectedIndex: settings.defaultSortAscending ? 0 : 1
                ) { idx in
                    AppState.shared.updateSettings { $0.defaultSortAscending = (idx == 0) }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                },
                .popup(
                    title: "全局默认分组",
                    subtitle: "列表、图标与分栏视图的默认分段方式",
                    items: GroupByKey.allCases.map(\.localizedTitle),
                    selectedIndex: GroupByKey.allCases.firstIndex(of: settings.defaultGroupBy) ?? 0
                ) { idx, _ in
                    guard let grp = GroupByKey.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultGroupBy = grp }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                },
                .segmented(
                    title: "文件夹排序位置",
                    subtitle: "控制文件夹与普通文件的相对排位（不含 .app 等包文件）",
                    titles: FolderPlacement.allCases.map(\.localizedTitle),
                    selectedIndex: FolderPlacement.allCases.firstIndex(of: settings.folderPlacement) ?? 0
                ) { idx in
                    guard let fp = FolderPlacement.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.folderPlacement = fp }
                    AppState.shared.notifySortSettingsChanged()
                },
                .toggle(
                    title: "按文件夹记住独立排序",
                    subtitle: "为不同目录（如「下载」）分别保存排序字段、方向与分组",
                    isOn: settings.rememberFolderSort
                ) { _ in
                    AppState.shared.updateSettings { $0.rememberFolderSort.toggle() }
                },
                .action(
                    title: "已记住的目录排序",
                    subtitle: settings.folderSortPreferences.isEmpty
                        ? "当前尚未保存任何目录的独立排序偏好"
                        : "已记住 \(settings.folderSortPreferences.count) 个目录的独立排序设置",
                    buttons: [clearSavedSortBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件列表与窗格栏", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(title: "始终显示隐藏文件 (⇧⌘.)", subtitle: "显示以点号开头及自定义隐藏模式匹配的文件", isOn: settings.showHiddenFiles) { _ in
                    AppState.shared.toggleShowHiddenFiles()
                },
                .toggle(title: "显示文件扩展名", subtitle: "在列表中完整呈现 .swift、.pdf、.png 等后缀", isOn: settings.showFileExtensions) { _ in
                    AppState.shared.updateSettings { $0.showFileExtensions.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(title: "窄窗格自动隐藏次要信息列", subtitle: "四分屏或窄窗口时保留名称与大小，防止列头互相挤压", isOn: settings.autoCloseListColumns) { _ in
                    AppState.shared.updateSettings { $0.autoCloseListColumns.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("位置高亮与容量展示", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .segmented(
                    title: "外接与云端窗格高亮",
                    subtitle: "为已着色外接卷、云盘或远程服务器窗格显示位置指示边界",
                    titles: LocationIndicationMode.allCases.map(\.localizedTitle),
                    selectedIndex: LocationIndicationMode.allCases.firstIndex(of: settings.locationIndicationMode) ?? 1
                ) { idx in
                    guard let m = LocationIndicationMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.locationIndicationMode = m }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .segmented(
                    title: "磁盘与云盘空间展示",
                    subtitle: "控制侧栏磁盘卷与云盘账号旁边的容量可视化样式",
                    titles: VolumeSpaceDisplayMode.allCases.map(\.localizedTitle),
                    selectedIndex: VolumeSpaceDisplayMode.allCases.firstIndex(of: settings.volumeSpaceDisplay) ?? 0
                ) { idx in
                    guard let m = VolumeSpaceDisplayMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.volumeSpaceDisplay = m }
                    AppState.shared.rebuildSidebarNodes()
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：通用

    private func buildGeneralPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("系统集成与默认文件管理", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let fmStatus = defaultFileManagerService.currentStatus()
        self.lastRenderedDefaultFileManagerStatus = fmStatus
        let fmStatusLbl = NSTextField(labelWithString: fmStatus.summaryText)
        fmStatusLbl.font = DesignTokens.fontSmall(11)
        fmStatusLbl.textColor = fmStatus.isGotooDefault ? theme.accent : theme.inkTertiary
        fmStatusLbl.lineBreakMode = .byTruncatingTail
        self.defaultFileManagerStatusLabel = fmStatusLbl

        let setDefaultBtn = GotooPillButton(
            title: fmStatus.isPartiallyGotoo ? "重新设为默认" : "设为默认",
            symbol: "checkmark.seal",
            style: .accent
        )
        setDefaultBtn.controlSize = .small
        setDefaultBtn.toolTip = "将 Gotoo 设为全局 NSFileViewer 与文件夹 (public.folder) 默认打开方式"
        setDefaultBtn.target = self
        setDefaultBtn.action = #selector(setAsDefaultFileManagerClicked)
        setDefaultBtn.isEnabled = !isUpdatingDefaultFileManager
        self.setDefaultFileManagerBtn = setDefaultBtn

        let restoreFinderBtn = GotooPillButton(
            title: "恢复访达",
            symbol: "arrow.uturn.backward",
            style: .neutral
        )
        restoreFinderBtn.controlSize = .small
        restoreFinderBtn.toolTip = "清除全局 NSFileViewer 并将文件夹 (public.folder) 默认打开方式恢复为访达"
        restoreFinderBtn.target = self
        restoreFinderBtn.action = #selector(restoreFinderDefaultClicked)
        restoreFinderBtn.isEnabled = !isUpdatingDefaultFileManager
        self.restoreFinderDefaultBtn = restoreFinderBtn

        let fmButtons: [GotooPillButton]
        if fmStatus.isGotooDefault {
            fmButtons = [restoreFinderBtn]
        } else if fmStatus.isPartiallyGotoo || !fmStatus.isFinderDefault {
            fmButtons = [setDefaultBtn, restoreFinderBtn]
        } else {
            fmButtons = [setDefaultBtn]
        }

        y = addSettingGroup(
            [
                .statusAction(title: "设为默认文件管理 App", statusLabel: fmStatusLbl, buttons: fmButtons),
                .info(
                    title: "生效范围与提示",
                    subtitle: "同步配置全局 NSFileViewer 与文件夹 (public.folder) 默认打开方式；部分已运行应用重启后生效",
                    valueText: fmStatus.badgeText
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("操作与冲突策略", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "悬停工具栏与底栏按钮自动展开菜单",
                    subtitle: "鼠标悬停在工作区、排序、布局、主题、终端与任务队列按钮上时自动弹出功能菜单；关闭后恢复为仅点击展开",
                    isOn: settings.hoverBarMenusEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.hoverBarMenusEnabled.toggle() }
                },
                .toggle(title: "删除到废纸篓前弹窗确认", subtitle: "防止误触快捷键直接移除文件", isOn: settings.confirmDelete) { _ in
                    AppState.shared.updateSettings { $0.confirmDelete.toggle() }
                },
                .toggle(title: "同磁盘拖拽移动，跨磁盘拖拽复制", subtitle: "拖拽期间按住 ⌥ 可临时强制执行复制", isOn: settings.sameVolumeMove) { _ in
                    AppState.shared.updateSettings { $0.sameVolumeMove.toggle() }
                },
                .toggle(
                    title: "双击压缩包时在当前窗格内联浏览",
                    subtitle: "默认以只读虚拟目录在当前窗格打开 .zip / .tar / .7z / .rar 等归档；关闭后双击将交由系统「归档实用工具」处理",
                    isOn: settings.openArchivesInline
                ) { _ in
                    AppState.shared.updateSettings { $0.openArchivesInline.toggle() }
                },
                .segmented(
                    title: "同名文件冲突处理",
                    subtitle: "复制或移动遇到同名目标时的默认响应策略",
                    titles: ConflictPolicyOption.allCases.map(\.localizedTitle),
                    selectedIndex: ConflictPolicyOption.allCases.firstIndex(of: settings.defaultConflictPolicy) ?? 0
                ) { idx in
                    guard let c = ConflictPolicyOption.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultConflictPolicy = c }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("安装包自动安装（DMG / ZIP / App）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "自动打开安装包并复制到「应用程序」",
                    subtitle: "监控目录收到新 .dmg 安装包时自动挂载并将 .app 复制到 /Applications（右键手动安装始终可用）",
                    isOn: settings.autoInstallAppPackages
                ) { _ in
                    AppState.shared.updateSettings { $0.autoInstallAppPackages.toggle() }
                },
                .toggle(
                    title: "安装完成后自动推出临时挂载磁盘",
                    subtitle: "从 .dmg 复制应用到「应用程序」后自动安全卸载对应的磁盘镜像",
                    isOn: settings.autoEjectAfterAppInstall
                ) { _ in
                    AppState.shared.updateSettings { $0.autoEjectAfterAppInstall.toggle() }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("暂存架自动化", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let defaultDownloadsStdPath = AutoStashService.defaultWatchDirectory.standardizedFileURL.path
        let addAutoStashDirBtn = GotooPillButton(title: "新增目录…", symbol: "plus", style: .neutral)
        addAutoStashDirBtn.font = DesignTokens.fontSmall(11.5)
        addAutoStashDirBtn.cornerRadius = DesignTokens.radiusControl
        addAutoStashDirBtn.horizontalPadding = 10
        addAutoStashDirBtn.verticalPadding = 3
        addAutoStashDirBtn.toolTip = "在默认下载目录基础上新增其他监控目录"
        addAutoStashDirBtn.target = self
        addAutoStashDirBtn.action = #selector(addAutoStashDirectoryClicked)

        var autoStashDirButtons: [GotooPillButton] = [addAutoStashDirBtn]
        if !settings.autoStashDirectories.isEmpty {
            let resetAutoStashBtn = GotooPillButton(title: "恢复默认", style: .neutral)
            resetAutoStashBtn.font = DesignTokens.fontSmall(11.5)
            resetAutoStashBtn.cornerRadius = DesignTokens.radiusControl
            resetAutoStashBtn.horizontalPadding = 10
            resetAutoStashBtn.verticalPadding = 3
            resetAutoStashBtn.toolTip = "恢复为默认监控下载目录 (~/Downloads)"
            resetAutoStashBtn.target = self
            resetAutoStashBtn.action = #selector(resetAutoStashDirectoriesClicked)
            autoStashDirButtons.append(resetAutoStashBtn)
        }

        let hideSecondsOptions = [3, 5, 10, 0]
        let hideSecondsTitles = ["3 秒", "5 秒", "10 秒", "不隐藏"]
        let selectedHideIdx = hideSecondsOptions.firstIndex(of: settings.stashAutoHideSeconds) ?? 1

        let expireMinuteOptions = [15, 30, 60, 0]
        let expireMinuteTitles = ["15 分钟", "30 分钟", "60 分钟", "不移出"]
        let selectedExpireIdx = expireMinuteOptions.firstIndex(of: settings.stashAutoExpireMinutes) ?? 1

        var autoStashRows: [SettingRow] = [
            .toggle(
                title: "下载目录新内容自动进入暂存架",
                subtitle: "默认监控下载目录，自动过滤下载中临时文件，就绪后自动弹出暂存架",
                isOn: settings.autoStashNewItems
            ) { _ in
                AppState.shared.updateSettings { $0.autoStashNewItems.toggle() }
            },
            .segmented(
                title: "自动弹出后隐藏倒计时",
                subtitle: "鼠标停留在暂存架时暂停计数，任意操作后固定显示",
                titles: hideSecondsTitles,
                selectedIndex: selectedHideIdx
            ) { idx in
                let sec = hideSecondsOptions[safe: idx] ?? 5
                AppState.shared.updateSettings { $0.stashAutoHideSeconds = sec }
            },
            .segmented(
                title: "无操作自动移出时长",
                subtitle: "超时未处理的项目将自动移出暂存架（仅清理暂存列表，不删除原文件）",
                titles: expireMinuteTitles,
                selectedIndex: selectedExpireIdx
            ) { idx in
                let mins = expireMinuteOptions[safe: idx] ?? 30
                AppState.shared.updateSettings { $0.stashAutoExpireMinutes = mins }
            },
            .segmented(
                title: "智能归类目标策略",
                subtitle: "「智能归类」优先建议的系统标准目录或当前目录子文件夹",
                titles: StashClassifyScope.allCases.map(\.localizedTitle),
                selectedIndex: StashClassifyScope.allCases.firstIndex(of: settings.stashSmartClassifyScope) ?? 0
            ) { idx in
                guard let scope = StashClassifyScope.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.stashSmartClassifyScope = scope }
            },
            .action(
                title: "监控目录",
                subtitle: settings.autoStashDirectories.isEmpty
                    ? "~/Downloads（默认）"
                    : "已监控 \(settings.autoStashDirectories.count) 个目录",
                buttons: autoStashDirButtons
            ),
        ]

        if !settings.autoStashDirectories.isEmpty {
            for dirPath in settings.autoStashDirectories {
                let expanded = (dirPath as NSString).expandingTildeInPath
                let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
                let isDefaultDownloads = (stdPath == defaultDownloadsStdPath)
                let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
                let displayTitle = isDefaultDownloads ? "\(shortPath)（默认）" : shortPath
                autoStashRows.append(
                    .customView(height: 36) { [weak self] rowView, rowW, t in
                        let removeBtn = GotooPillButton(title: "", symbol: "trash", style: .ghost, compactIconOnly: true, tooltip: "移除监控目录")
                        removeBtn.controlSize = .small
                        removeBtn.frame = NSRect(x: rowW - 14 - 24, y: floor((36 - 24) / 2), width: 24, height: 24)
                        removeBtn.identifier = NSUserInterfaceItemIdentifier("autostash:\(stdPath)")
                        removeBtn.target = self
                        removeBtn.action = #selector(self?.deleteManageItemClicked(_:))
                        rowView.addSubview(removeBtn)

                        let textW = max(100, removeBtn.frame.minX - 24)
                        self?.addRowLabelsFlipped(
                            title: displayTitle,
                            subtitle: nil,
                            in: rowView,
                            x: 14,
                            rowH: 36,
                            textW: textW,
                            theme: t
                        )
                    })
            }
        }

        y = addSettingGroup(autoStashRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("任务队列与编辑器集成", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        editorChoices = QuickLaunchService.detectInstalledEditors(including: settings.customEditorApp)
        let resolvedEditorPath =
            settings.customEditorApp.isEmpty
            ? QuickLaunchService.defaultEditorPath()
            : (settings.customEditorApp as NSString).expandingTildeInPath
        let stdResolvedEditorPath = URL(fileURLWithPath: resolvedEditorPath).standardizedFileURL.path
        let selectedEditorIdx =
            editorChoices.firstIndex(where: {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdResolvedEditorPath
            }) ?? 0

        let browseEditorBtn = GotooPillButton(title: "选择应用…", symbol: "folder", style: .neutral)
        browseEditorBtn.font = DesignTokens.fontSmall(11.5)
        browseEditorBtn.cornerRadius = DesignTokens.radiusControl
        browseEditorBtn.horizontalPadding = 10
        browseEditorBtn.verticalPadding = 3
        browseEditorBtn.toolTip = "浏览并选择任意 .app 作为默认文本/代码编辑器"
        browseEditorBtn.target = self
        browseEditorBtn.action = #selector(browseCustomEditorClicked)

        y = addSettingGroup(
            [
                .segmented(
                    title: "传输与归档并发上限",
                    subtitle: "同时运行的复制、云端传输与压缩任务数（1–6）",
                    titles: (1...6).map { "\($0)" },
                    selectedIndex: max(0, min(5, settings.maxConcurrentTasks - 1))
                ) { idx in
                    let n = max(1, min(6, idx + 1))
                    AppState.shared.updateSettings { $0.maxConcurrentTasks = n }
                    TaskQueue.shared.maxConcurrent = n
                },
                .popup(
                    title: "「在编辑器中打开」默认应用",
                    subtitle: "右键文件或目录时快速拉起的代码/文本编辑器",
                    items: editorChoices.map(\.name) + ["选择其他应用…"],
                    selectedIndex: selectedEditorIdx
                ) { [weak self] idx, _ in
                    guard let self else { return }
                    if idx == self.editorChoices.count {
                        self.browseCustomEditorClicked()
                        return
                    }
                    guard let choice = self.editorChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customEditorApp = choice.path }
                    self.showPage(.general, preserveScroll: true)
                },
                .action(
                    title: "自定义编辑器应用 (.app)",
                    subtitle: resolvedEditorPath,
                    buttons: [browseEditorBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("无障碍语音播报", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "播报非必要后台状态更新（VoiceOver）",
                    subtitle: "关闭后将静音目录简报、任务中间进度、命令面板筛选与 AI 后台微光等低优先级提示；错误与关键完成提示仍会播报",
                    isOn: settings.enableBackgroundAccessibilityAnnouncements
                ) { _ in
                    AppState.shared.updateSettings { $0.enableBackgroundAccessibilityAnnouncements.toggle() }
                }
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：终端

    private func buildTerminalPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("终端集成与自定义", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        terminalChoices = TerminalService.installedTerminalApps(including: settings.customTerminalApp)
        let selectedTermIdx = terminalChoices.firstIndex(where: { $0.path == settings.customTerminalApp }) ?? 0
        shellChoices = TerminalService.availableShells()
        let selectedShellIdx = shellChoices.firstIndex(where: { $0.path == settings.embeddedTerminalShell }) ?? 0

        let browseTerminalBtn = GotooPillButton(title: "选择应用…", symbol: "folder", style: .neutral)
        browseTerminalBtn.font = DesignTokens.fontSmall(11.5)
        browseTerminalBtn.cornerRadius = DesignTokens.radiusControl
        browseTerminalBtn.horizontalPadding = 10
        browseTerminalBtn.verticalPadding = 3
        browseTerminalBtn.target = self
        browseTerminalBtn.action = #selector(browseCustomTerminalClicked)

        var termRows: [SettingRow] = [
            .segmented(
                title: "终端默认呈现方式",
                subtitle: "点击工具栏终端图标、右键或按 ⌃` 时启动的终端方式",
                titles: TerminalLaunchMode.allCases.map(\.localizedTitle),
                selectedIndex: TerminalLaunchMode.allCases.firstIndex(of: settings.terminalLaunchMode) ?? 0
            ) { [weak self] idx in
                guard let mode = TerminalLaunchMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.terminalLaunchMode = mode }
                AppState.shared.notifyTerminalSettingsChanged()
                self?.showPage(.terminal)
            }
        ]

        switch settings.terminalLaunchMode {
        case .embedded:
            let fontSizes = [11, 12, 13, 14]
            let roundedFont = Int(round(settings.embeddedTerminalFontSize))
            let selectedFontIdx = fontSizes.firstIndex(of: roundedFont) ?? 1
            termRows.append(contentsOf: [
                .popup(
                    title: "内置终端默认 Shell",
                    subtitle: "启动右栏内置终端会话时使用的登录 Shell",
                    items: shellChoices.map(\.name),
                    selectedIndex: selectedShellIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.shellChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.embeddedTerminalShell = choice.path }
                },
                .toggle(
                    title: "切换文件夹时自动跟随目录",
                    subtitle: "浏览本地文件夹且终端空闲时自动执行 cd 切换目录",
                    isOn: settings.embeddedTerminalFollowFolder
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalFollowFolder.toggle() }
                },
                makeFontPickerRow(
                    mode: .terminal,
                    selectedFamily: settings.terminalFontFamily,
                    title: "内置终端字体",
                    subtitle: "从系统已安装字体中选择，默认优先筛选等宽字体",
                    subtitleHighlightedWarning: !settings.terminalFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.terminalFontFamily)
                ) { [weak self] picked in
                    AppState.shared.applyTerminalFontFamily(picked)
                    self?.showPage(.terminal, preserveScroll: true)
                },
                .segmented(
                    title: "内置终端字体大小",
                    subtitle: "支持在终端内按 ⌘+ / ⌘- 实时缩放",
                    titles: fontSizes.map { "\($0) pt" },
                    selectedIndex: selectedFontIdx
                ) { idx in
                    let pt = fontSizes[safe: idx] ?? 12
                    AppState.shared.updateSettings { $0.embeddedTerminalFontSize = Double(pt) }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .toggle(
                    title: "内置终端光标闪烁",
                    subtitle: "关闭后光标保持常亮；开启系统「减弱动态效果」或将动效设为「关闭」时也会自动停止闪烁",
                    isOn: settings.embeddedTerminalCursorBlink
                ) { isOn in
                    AppState.shared.updateSettings { $0.embeddedTerminalCursorBlink = isOn }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .popup(
                    title: "外部终端备选应用",
                    subtitle: "右键选择「在外部终端中打开」时使用的目标应用",
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: "自定义外部终端路径",
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .externalApp:
            termRows.append(contentsOf: [
                .popup(
                    title: "「在终端中打开」默认应用",
                    subtitle: "支持 Terminal / iTerm2 / Warp / Ghostty / WezTerm / Alacritty / Kitty 等",
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: "浏览其他终端应用 (.app)",
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .customCommand:
            let cmdField = GotooCapsuleTextField()
            cmdField.font = DesignTokens.fontMonoDigits(11.5)
            cmdField.placeholderString = "例如: open -na Ghostty --args --working-directory=$folder"
            cmdField.stringValue = settings.customTerminalCommand
            cmdField.onTextChanged = { [weak self] _ in
                self?.scheduleCommitCustomTerminalCommand()
            }
            cmdField.onEndEditing = { [weak self] _ in
                self?.customTerminalCommandDebounce?.cancel()
                self?.commitCustomTerminalCommand()
            }
            self.customTerminalCommandField = cmdField
            termRows.append(
                .textField(
                    title: "自定义终端命令",
                    subtitle: "支持 $folder（当前目录路径）与 $name（目录名），将在当前目录上下文执行",
                    field: cmdField
                )
            )
        }

        y = addSettingGroup(termRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("命令记忆与自动补全", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearTermMemBtn = GotooPillButton(title: "清除记忆", style: .destructive)
        clearTermMemBtn.font = DesignTokens.fontSmall(11.5)
        clearTermMemBtn.cornerRadius = DesignTokens.radiusControl
        clearTermMemBtn.horizontalPadding = 10
        clearTermMemBtn.verticalPadding = 3
        clearTermMemBtn.target = self
        clearTermMemBtn.action = #selector(clearTerminalMemoryClicked)

        y = addSettingGroup(
            [
                .toggle(
                    title: "启用终端命令记忆与幽灵补全",
                    subtitle: "按目录与 SSH 主机分别记忆常用命令，支持 → 补全、⌥→ 逐词与 ⌃R 搜索",
                    isOn: settings.embeddedTerminalAutocompleteEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalAutocompleteEnabled.toggle() }
                },
                .toggle(
                    title: "输入时自动展示轻量候选浮层",
                    subtitle: "输入 ≥ 2 个字符后在光标附近展示历史候选，⌃N/⌃P 切换，⌥↵ 直接执行",
                    isOn: settings.embeddedTerminalShowSuggestionPopup
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalShowSuggestionPopup.toggle() }
                },
                .toggle(
                    title: "自动读取本地 Shell 历史 (zsh / bash / fish)",
                    subtitle: "只读导入 ~/.zsh_history、~/.bash_history 与 fish_history，自动过滤敏感凭证",
                    isOn: settings.embeddedTerminalImportShellHistory
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalImportShellHistory.toggle() }
                    if AppState.shared.settings.embeddedTerminalImportShellHistory {
                        TerminalCommandMemoryStore.shared.loadAsync(importShellHistory: true)
                    }
                },
                .action(
                    title: "本地终端命令记忆库",
                    subtitle: "当前共记忆 \(TerminalCommandMemoryStore.shared.recordCount) 条非敏感命令记录",
                    buttons: [clearTermMemBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：位置与工作区

    private func buildLocationsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("侧栏分组显示与隐藏", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var sidebarVisRows: [SettingRow] = [
            .toggle(
                title: "在侧栏显示「远程服务器」分组",
                subtitle: "关闭即可隐藏左栏的远程服务器分组（可随时在此或右键菜单重新开启）",
                isOn: settings.showRemoteLocations
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.remoteServers, visible: visible)
            },
            .toggle(
                title: "在侧栏显示「Tailscale」分组",
                subtitle: "关闭即可隐藏左栏的 Tailscale 分组（已自动过滤本机节点）",
                isOn: settings.showTailscaleInSidebar
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.tailscale, visible: visible)
            },
            .toggle(title: "在侧栏显示「云端存储」分组", subtitle: nil, isOn: settings.showCloudLocations) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.cloud, visible: visible)
            },
            .toggle(title: "在侧栏显示「磁盘卷」分组", subtitle: nil, isOn: settings.showVolumesSection) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.volumes, visible: visible)
            },
            .toggle(
                title: "在侧栏显示已隐藏的单条项目",
                subtitle: "开启后以半透明方式显示已单独隐藏的主机/设备，右键可取消隐藏",
                isOn: settings.showHiddenSidebarItems
            ) { [weak self] visible in
                self?.setShowHiddenSidebarItemsFromPreferences(visible)
            },
        ]
        if !settings.hiddenSidebarItemIDs.isEmpty {
            let restoreAllBtn = GotooPillButton(title: "全部恢复显示", style: .neutral)
            restoreAllBtn.controlSize = .small
            restoreAllBtn.target = self
            restoreAllBtn.action = #selector(unhideAllSidebarItemsClicked)
            sidebarVisRows.append(
                .action(
                    title: "已单独隐藏的侧栏项目",
                    subtitle: "当前隐藏了 \(settings.hiddenSidebarItemIDs.count) 项，可开启上方开关查看或一键全部恢复",
                    buttons: [restoreAllBtn]
                ))
        }
        y = addSettingGroup(sidebarVisRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let gCount = settings.cloudAccounts.filter { $0.provider == .googleDrive }.count
        let pCount = settings.cloudAccounts.filter { $0.provider == .cloud123 }.count
        let cloudSub: String
        if settings.cloudAccounts.isEmpty {
            cloudSub = "尚未接入云盘 · 支持 Google Drive 与 123云盘（钥匙串存储）"
        } else {
            let names = settings.cloudAccounts.prefix(3).map(\.displayName).joined(separator: "、")
            cloudSub = "已接入 \(settings.cloudAccounts.count) 个账号（Google Drive \(gCount) · 123云盘 \(pCount)）：\(names)"
        }

        let cloudBtn = GotooPillButton(title: "连接 / 管理云盘…", symbol: "icloud.and.arrow.up", style: .neutral)
        cloudBtn.controlSize = .small
        cloudBtn.target = self
        cloudBtn.action = #selector(openCloudDriveManagerClicked)

        let srvSub =
            settings.savedServers.isEmpty
            ? "支持 SFTP（含 ~/.ssh 私钥权限自检）与 WebDAV / HTTPS"
            : "已保存 \(settings.savedServers.count) 台服务器配置，密码仅存系统钥匙串"
        let srvBtn = GotooPillButton(title: "连接服务器…", symbol: "server.rack", style: .neutral)
        srvBtn.controlSize = .small
        srvBtn.target = self
        srvBtn.action = #selector(openConnectServerClicked)

        let tsSummary = AppState.shared.tailscaleStatus
        let tsLocSub: String
        if tsSummary.state.isRunning {
            let remoteCount = tsSummary.onlinePeers.count
            tsLocSub = "\(tsSummary.source.displayName) · 已连接（\(remoteCount) 台在线设备）"
        } else {
            tsLocSub = "\(tsSummary.state.statusDescription) · 支持内置服务（无需独立 Tailscale.app）"
        }
        let tsCfgBtn = GotooPillButton(title: "配置 Tailscale…", symbol: "network", style: .neutral)
        tsCfgBtn.controlSize = .small
        tsCfgBtn.target = self
        tsCfgBtn.action = #selector(openTailscaleCategoryClicked)

        y = addSectionHeading("云端存储与远程连接", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .action(title: "云端网盘账号", subtitle: cloudSub, buttons: [cloudBtn]),
                .action(title: "远程文件服务器", subtitle: srvSub, buttons: [srvBtn]),
                .action(title: "Tailscale 组网与本机识别", subtitle: tsLocSub, buttons: [tsCfgBtn]),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("工作区、书签与历史", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearRecentsBtn = GotooPillButton(title: "清空最近访问", style: .neutral)
        clearRecentsBtn.controlSize = .small
        clearRecentsBtn.isEnabled = !settings.recentLocations.isEmpty
        clearRecentsBtn.target = self
        clearRecentsBtn.action = #selector(clearRecentLocationsClicked)

        y = addSettingGroup(
            [
                .info(
                    title: "工作区与标签页组",
                    subtitle: "已保存工作区 \(settings.workspaces.count) 个 · 标签页组 \(settings.tabGroups.count) 个 · 侧栏书签 \(settings.bookmarks.count) 个",
                    valueText: "\(settings.workspaces.count + settings.bookmarks.count + settings.tabGroups.count) 项"
                ),
                .action(
                    title: "最近访问历史",
                    subtitle: "当前记录了 \(settings.recentLocations.count) 个常用路径（最多保留 12 条）",
                    buttons: [clearRecentsBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件列表隐藏规则", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let patternsField = GotooCapsuleTextField()
        patternsField.font = DesignTokens.fontMonoDigits(11.5)
        patternsField.placeholderString = "例如: *.tmp, node_modules, .DS_Store"
        patternsField.stringValue = settings.customHiddenPatterns.joined(separator: ", ")
        patternsField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitHiddenPatterns()
        }
        patternsField.onEndEditing = { [weak self] _ in
            self?.hiddenPatternsDebounce?.cancel()
            self?.commitHiddenPatterns()
        }
        self.hiddenPatternsField = patternsField

        y = addSettingGroup(
            [
                .textField(
                    title: "自定义隐藏通配符",
                    subtitle: "支持 * 与 ? 通配符，英文逗号分隔；开启「显示隐藏文件 (⇧⌘.)」时将临时全部展示",
                    field: patternsField
                )
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("新建文件模板（支持 $date(yyyy-MM-dd) 变量）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var tplRows: [SettingRow] = []
        for tpl in settings.newFileTemplates {
            let tplID = tpl.id
            let sub = tpl.makeExecutable ? "\(tpl.fileNamePattern) · 自动赋予 +x 权限" : tpl.fileNamePattern
            tplRows.append(
                .customView(height: 36) { [weak self] rowView, rowW, t in
                    self?.populateManageRow(
                        in: rowView,
                        width: rowW,
                        height: 36,
                        title: tpl.name,
                        subtitle: sub,
                        swatchHex: nil,
                        deleteKey: "tpl:\(tplID.uuidString)",
                        isOn: tpl.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.newFileTemplates.firstIndex(where: { $0.id == tplID }) {
                                    s.newFileTemplates[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                })
        }
        let tplField = GotooCapsuleTextField()
        tplField.font = DesignTokens.fontMonoDigits(11.5)
        tplField.placeholderString = "例如: 周报_$date(yyyy-MM-dd).md"
        tplField.setAccessibilityLabel("新增新建文件模板名称")
        self.newTemplatePatternField = tplField
        let addTplBtn = GotooPillButton(title: "添加模板", style: .accent)
        addTplBtn.controlSize = .small
        addTplBtn.target = self
        addTplBtn.action = #selector(addTemplateClicked)
        let resetTplBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetTplBtn.controlSize = .small
        resetTplBtn.target = self
        resetTplBtn.action = #selector(resetTemplatesClicked)
        tplRows.append(
            .customView(height: 44) { rowView, rowW, _ in
                resetTplBtn.frame = NSRect(x: rowW - 14 - 72, y: 9, width: 72, height: 26)
                addTplBtn.frame = NSRect(x: rowW - 14 - 72 - 8 - 72, y: 9, width: 72, height: 26)
                tplField.frame = NSRect(x: 14, y: 8, width: max(120, rowW - 14 - 72 - 8 - 72 - 10 - 14), height: 28)
                rowView.addSubview(tplField)
                rowView.addSubview(addTplBtn)
                rowView.addSubview(resetTplBtn)
            })
        y = addSettingGroup(tplRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("快捷启动项（支持 $folder / $file / $stash_items 变量）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var qlRows: [SettingRow] = []
        for item in settings.quickLaunchItems {
            let itemID = item.id
            qlRows.append(
                .customView(height: 36) { [weak self] rowView, rowW, t in
                    self?.populateManageRow(
                        in: rowView,
                        width: rowW,
                        height: 36,
                        title: item.name,
                        subtitle: "\(item.kind.localizedTitle) · \(item.target)",
                        swatchHex: nil,
                        deleteKey: "ql:\(itemID.uuidString)",
                        isOn: item.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.quickLaunchItems.firstIndex(where: { $0.id == itemID }) {
                                    s.quickLaunchItems[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                })
        }
        let qlNameField = GotooCapsuleTextField()
        qlNameField.placeholderString = "显示名称，如：Git 状态 / 预览脚本"
        qlNameField.setAccessibilityLabel("新增快捷启动项名称")
        self.newQuickLaunchNameField = qlNameField
        let qlTargetField = GotooCapsuleTextField()
        qlTargetField.font = DesignTokens.fontMonoDigits(11.5)
        qlTargetField.placeholderString = "命令或应用路径，如：open -a Fork $folder"
        qlTargetField.setAccessibilityLabel("新增快捷启动项命令或路径")
        self.newQuickLaunchTargetField = qlTargetField
        let qlKindSeg = GotooSegmentedPill(titles: [QuickLaunchKind.shellCommand.localizedTitle, QuickLaunchKind.application.localizedTitle])
        qlKindSeg.setAccessibilityLabel("新增快捷启动项类型")
        qlKindSeg.selectedIndex = (newQuickLaunchKind == .application) ? 1 : 0
        qlKindSeg.onSelect = { [weak self] idx in
            self?.newQuickLaunchKind = (idx == 1) ? .application : .shellCommand
        }
        let addQLBtn = GotooPillButton(title: "添加启动项", style: .accent)
        addQLBtn.controlSize = .small
        addQLBtn.target = self
        addQLBtn.action = #selector(addQuickLaunchClicked)
        qlRows.append(
            .customView(height: 78) { rowView, rowW, _ in
                qlKindSeg.frame = NSRect(x: rowW - 14 - 116, y: 8, width: 116, height: 26)
                qlNameField.frame = NSRect(x: 14, y: 7, width: max(120, rowW - 14 - 116 - 10 - 14), height: 28)
                addQLBtn.frame = NSRect(x: rowW - 14 - 86, y: 42, width: 86, height: 26)
                qlTargetField.frame = NSRect(x: 14, y: 41, width: max(120, rowW - 14 - 86 - 10 - 14), height: 28)
                rowView.addSubview(qlNameField)
                rowView.addSubview(qlKindSeg)
                rowView.addSubview(qlTargetField)
                rowView.addSubview(addQLBtn)
            })
        y = addSettingGroup(qlRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("配置备份与迁移", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let exportBtn = GotooPillButton(title: "导出备份…", symbol: "square.and.arrow.up", style: .neutral)
        exportBtn.controlSize = .small
        exportBtn.target = self
        exportBtn.action = #selector(exportSettings)

        let importBtn = GotooPillButton(title: "从备份恢复…", symbol: "square.and.arrow.down", style: .neutral)
        importBtn.controlSize = .small
        importBtn.target = self
        importBtn.action = #selector(importSettings)

        y = addSettingGroup(
            [
                .action(
                    title: "JSON 配置档案",
                    subtitle: "导出或恢复外观、快捷键与规则（密钥存钥匙串，不写入备份）",
                    buttons: [importBtn, exportBtn]
                )
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：远程主机（Tailscale + 本机识别 + SSH）

    private func buildRemoteHostsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let tsStatus = AppState.shared.tailscaleStatus
        let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)

        y = addSectionHeading("Tailscale 状态与连接模式", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let statusLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
        statusLbl.lineBreakMode = .byTruncatingTail
        var summaryParts: [String] = [tsStatus.state.statusDescription]
        if tsStatus.source != .none {
            summaryParts.append(tsStatus.source.displayName)
        }
        if let tailnet = tsStatus.tailnetName, !tailnet.isEmpty {
            summaryParts.append(tailnet)
        }
        if let selfIP = tsStatus.selfNode?.ipv4, !selfIP.isEmpty {
            summaryParts.append(selfIP)
        }
        if tsStatus.state.isRunning {
            let remoteOnline = tsStatus.onlinePeers.filter { !localIdentity.classify(tailscaleNode: $0).isLocal }.count
            summaryParts.append("\(remoteOnline) 台远程在线")
        }
        statusLbl.stringValue = summaryParts.joined(separator: " · ")
        switch tsStatus.state {
        case .running: statusLbl.textColor = theme.success
        case .needsLogin, .needsApproval, .starting: statusLbl.textColor = theme.warning
        case .error: statusLbl.textColor = theme.danger
        case .stopped, .notInstalled: statusLbl.textColor = theme.inkTertiary
        }

        var statusButtons: [GotooPillButton] = []
        let refreshBtn = GotooPillButton(title: "刷新状态", symbol: "arrow.clockwise", style: .neutral)
        refreshBtn.controlSize = .small
        refreshBtn.target = self
        refreshBtn.action = #selector(refreshTailscaleClicked)

        switch tsStatus.state {
        case .needsLogin:
            statusButtons.append(refreshBtn)
            if let authURL = tsStatus.authURL, !authURL.isEmpty {
                let copyAuthBtn = GotooPillButton(title: "复制登录链接", style: .neutral)
                copyAuthBtn.controlSize = .small
                copyAuthBtn.target = self
                copyAuthBtn.action = #selector(copyTailscaleAuthURLClicked)
                statusButtons.append(copyAuthBtn)

                let signInBtn = GotooPillButton(title: "在浏览器中登录", symbol: "safari", style: .accent)
                signInBtn.controlSize = .small
                signInBtn.target = self
                signInBtn.action = #selector(openTailscaleLoginURLClicked)
                statusButtons.append(signInBtn)
            } else {
                let reqLoginBtn = GotooPillButton(title: "获取登录链接", style: .accent)
                reqLoginBtn.controlSize = .small
                reqLoginBtn.target = self
                reqLoginBtn.action = #selector(requestEmbeddedLoginClicked)
                statusButtons.append(reqLoginBtn)
            }
        case .needsApproval:
            statusButtons.append(refreshBtn)
            let adminBtn = GotooPillButton(title: "打开管理台批准", style: .accent)
            adminBtn.controlSize = .small
            adminBtn.target = self
            adminBtn.action = #selector(openTailscaleAdminMachinesClicked)
            statusButtons.append(adminBtn)
        case .running:
            statusButtons.append(refreshBtn)
            if let selfAddr = tsStatus.selfNode?.preferredConnectHost, !selfAddr.isEmpty {
                let copyAddrBtn = GotooPillButton(title: "复制节点地址", style: .neutral)
                copyAddrBtn.controlSize = .small
                copyAddrBtn.target = self
                copyAddrBtn.action = #selector(copyTailscaleSelfAddressClicked)
                statusButtons.append(copyAddrBtn)
            }
            if tsStatus.source == .embedded {
                let logoutBtn = GotooPillButton(title: "登出节点", style: .destructive)
                logoutBtn.controlSize = .small
                logoutBtn.target = self
                logoutBtn.action = #selector(logoutEmbeddedTailscaleClicked)
                statusButtons.append(logoutBtn)
            }
        case .error:
            let retryBtn = GotooPillButton(title: "重试", style: .accent)
            retryBtn.controlSize = .small
            retryBtn.target = self
            retryBtn.action = #selector(retryTailscaleClicked)
            let copyErrBtn = GotooPillButton(title: "复制错误", style: .neutral)
            copyErrBtn.controlSize = .small
            copyErrBtn.target = self
            copyErrBtn.action = #selector(copyTailscaleErrorClicked)
            statusButtons.append(copyErrBtn)
            statusButtons.append(retryBtn)
        case .starting:
            statusButtons.append(refreshBtn)
        case .stopped, .notInstalled:
            statusButtons.append(refreshBtn)
            if TailscaleService.discoverCLIPath(customPath: settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath) != nil {
                let openAppBtn = GotooPillButton(title: "打开系统 Tailscale", style: .neutral)
                openAppBtn.controlSize = .small
                openAppBtn.target = self
                openAppBtn.action = #selector(openSystemTailscaleAppClicked)
                statusButtons.append(openAppBtn)
            }
        }

        let modes = TailscaleConnectionMode.allCases
        let modeIdx = modes.firstIndex(of: settings.tailscaleConnectionMode) ?? 0
        let remoteTopRows: [SettingRow] = [
            .statusAction(title: "当前服务状态", statusLabel: statusLbl, buttons: statusButtons),
            .popup(
                title: "连接模式",
                subtitle: "自动模式下优先使用内置 tsnet 服务，未开启时回退至系统 Tailscale.app",
                items: modes.map(\.localizedTitle),
                selectedIndex: modeIdx
            ) { [weak self] idx, _ in
                guard let chosen = TailscaleConnectionMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.tailscaleConnectionMode = chosen }
                AppState.shared.refreshTailscaleAndSSHAsync(force: true)
                self?.showPage(.remoteHosts, preserveScroll: true)
            },
        ]
        y = addSettingGroup(remoteTopRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("内置 Tailscale 服务（不依赖独立 Tailscale.app）", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let hostField = GotooCapsuleTextField()
        hostField.font = DesignTokens.fontMonoDigits(11.5)
        hostField.placeholderString = TailscaleService.defaultEmbeddedHostname()
        hostField.stringValue = settings.tailscaleEmbeddedHostname
        hostField.onEndEditing = { [weak self] _ in
            self?.commitEmbeddedHostnameOnly()
        }
        self.tsHostnameField = hostField

        let renameBtn = GotooPillButton(title: tsStatus.source == .embedded && tsStatus.state.isRunning ? "重命名" : "保存", style: .neutral)
        renameBtn.controlSize = .small
        renameBtn.target = self
        renameBtn.action = #selector(renameEmbeddedTailscaleClicked)

        let controlField = GotooCapsuleTextField()
        controlField.font = DesignTokens.fontMonoDigits(11.5)
        controlField.placeholderString = "留空使用官方 Tailscale（支持自建 Headscale URL）"
        controlField.stringValue = settings.tailscaleEmbeddedControlURL
        controlField.onTextChanged = { [weak self] _ in self?.scheduleCommitEmbeddedControlURL() }
        controlField.onEndEditing = { [weak self] _ in
            self?.tsControlURLDebounce?.cancel()
            self?.commitEmbeddedControlURL()
        }
        self.tsControlURLField = controlField

        let tagsField = GotooCapsuleTextField()
        tagsField.font = DesignTokens.fontMonoDigits(11.5)
        tagsField.placeholderString = "可选 ACL 标签，逗号分隔，例如：tag:workstation"
        tagsField.stringValue = settings.tailscaleEmbeddedTags
        tagsField.onTextChanged = { [weak self] _ in self?.scheduleCommitEmbeddedTags() }
        tagsField.onEndEditing = { [weak self] _ in
            self?.tsTagsDebounce?.cancel()
            self?.commitEmbeddedTags()
        }
        self.tsTagsField = tagsField

        let authKeyField = GotooCapsuleTextField(secure: true)
        authKeyField.font = DesignTokens.fontMonoDigits(11.5)
        authKeyField.placeholderString = "可选一次性 tskey-auth-...（仅本次注册使用，不落盘保存）"
        self.tsAuthKeyField = authKeyField

        let enrollBtn = GotooPillButton(title: "使用密钥注册", style: .accent)
        enrollBtn.controlSize = .small
        enrollBtn.target = self
        enrollBtn.action = #selector(enrollEmbeddedWithAuthKeyClicked)

        let helperAvailable = TailscaleEmbeddedManager.discoverHelperBinaryPath() != nil
        let enableSubtitle =
            helperAvailable
            ? "内嵌独立 Tailscale 节点，可连接 Tailnet 与 Headscale 并在后台完成登录认证"
            : "未检测到内置 gotoo-tsnet 助手文件，请使用构建脚本重新打包应用"

        y = addSettingGroup(
            [
                .toggle(
                    title: "启用内置 Tailscale 服务",
                    subtitle: enableSubtitle,
                    isOn: settings.tailscaleEmbeddedEnabled
                ) { [weak self] enabled in
                    self?.commitEmbeddedControlURL()
                    self?.commitEmbeddedTags()
                    self?.commitEmbeddedHostnameOnly()
                    if enabled {
                        AppState.shared.enableEmbeddedTailscale(authKey: nil)
                    } else {
                        AppState.shared.disableEmbeddedTailscale()
                    }
                    self?.showPage(.remoteHosts, preserveScroll: true)
                },
                .toggle(
                    title: "允许出站访问 Tailnet 设备（SSH / SFTP / WebDAV）",
                    subtitle: "开启后内置 SSH、SFTP 与 WebDAV 请求将自动经由内置 Tailnet 隧道拨号直连",
                    isOn: settings.tailscaleEmbeddedOutbound
                ) { [weak self] enabled in
                    AppState.shared.updateSettings { $0.tailscaleEmbeddedOutbound = enabled }
                    if AppState.shared.settings.tailscaleEmbeddedEnabled {
                        AppState.shared.enableEmbeddedTailscale(authKey: nil)
                    }
                    self?.showPage(.remoteHosts, preserveScroll: true)
                },
                .customView(height: 66) { rowView, rowW, t in
                    let lbl = NSTextField.gotooOpticallyCenteredLabel("节点主机名 (Hostname)", font: DesignTokens.fontBody(12.5), alignment: .left)
                    lbl.textColor = t.inkPrimary
                    lbl.frame = NSRect(x: 14, y: 10, width: 150, height: 22)
                    rowView.addSubview(lbl)

                    let btnW: CGFloat = 74
                    renameBtn.frame = NSRect(x: rowW - 14 - btnW, y: 9, width: btnW, height: 24)
                    rowView.addSubview(renameBtn)

                    hostField.frame = NSRect(x: 172, y: 7, width: max(120, rowW - 172 - 14 - btnW - 8), height: 28)
                    rowView.addSubview(hostField)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: hostField, fallbackLabel: "节点主机名 (Hostname)")

                    let sub = NSTextField.gotooOpticallyCenteredLabel("1–63 位 ASCII 字母/数字/连字符；运行中可直接重命名节点", font: DesignTokens.fontSmall(11), alignment: .left)
                    sub.textColor = t.inkTertiary
                    sub.lineBreakMode = .byTruncatingTail
                    sub.frame = NSRect(x: 14, y: 40, width: rowW - 28, height: 16)
                    rowView.addSubview(sub)
                },
                .textField(
                    title: "控制服务器 URL",
                    subtitle: "留空使用官方 Tailscale；填写 Headscale 地址后按控制服务器分别隔离登录态",
                    field: controlField
                ),
                .textField(
                    title: "ACL 标签 (Tags)",
                    subtitle: "首次注册节点时声明设备标签，切换请先登出再重新注册",
                    field: tagsField
                ),
                .customView(height: 66) { rowView, rowW, t in
                    let lbl = NSTextField.gotooOpticallyCenteredLabel("Auth Key 免密注册", font: DesignTokens.fontBody(12.5), alignment: .left)
                    lbl.textColor = t.inkPrimary
                    lbl.frame = NSRect(x: 14, y: 10, width: 150, height: 22)
                    rowView.addSubview(lbl)

                    let btnW: CGFloat = 104
                    enrollBtn.frame = NSRect(x: rowW - 14 - btnW, y: 9, width: btnW, height: 24)
                    rowView.addSubview(enrollBtn)

                    authKeyField.frame = NSRect(x: 172, y: 7, width: max(120, rowW - 172 - 14 - btnW - 8), height: 28)
                    rowView.addSubview(authKeyField)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: authKeyField, fallbackLabel: "Auth Key 免密注册")

                    let sub = NSTextField.gotooOpticallyCenteredLabel("通过受保护本地 Socket 一次性提交，绝不写入配置文件或命令行参数", font: DesignTokens.fontSmall(11), alignment: .left)
                    sub.textColor = t.inkTertiary
                    sub.lineBreakMode = .byTruncatingTail
                    sub.frame = NSRect(x: 14, y: 40, width: rowW - 28, height: 16)
                    rowView.addSubview(sub)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("本机与远程识别、系统客户端与 SSH", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let sshUserField = GotooCapsuleTextField()
        sshUserField.font = DesignTokens.fontMonoDigits(11.5)
        sshUserField.placeholderString = "留空则使用当前系统用户 (\(NSUserName()))"
        sshUserField.stringValue = settings.sshDefaultUsername
        sshUserField.onTextChanged = { [weak self] _ in self?.scheduleCommitSSHDefaultUsername() }
        sshUserField.onEndEditing = { [weak self] _ in
            self?.sshDefaultUsernameDebounce?.cancel()
            self?.commitSSHDefaultUsername()
        }
        self.sshDefaultUsernameField = sshUserField

        let customCLIField = GotooCapsuleTextField()
        customCLIField.font = DesignTokens.fontMonoDigits(11.5)
        customCLIField.placeholderString = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        customCLIField.stringValue = settings.customTailscaleCLIPath
        customCLIField.onTextChanged = { [weak self] _ in self?.scheduleCommitCustomTailscaleCLI() }
        customCLIField.onEndEditing = { [weak self] _ in
            self?.tsCustomCLIDebounce?.cancel()
            self?.commitCustomTailscaleCLI()
        }
        self.tsCustomCLIField = customCLIField

        let localPeerCount = tsStatus.peers.filter { localIdentity.classify(tailscaleNode: $0).isLocal }.count
        let remotePeerCount = max(0, tsStatus.peers.count - localPeerCount)
        let selfLabelText = localIdentity.localDNSLabel.isEmpty ? ProcessInfo.processInfo.hostName : localIdentity.localDNSLabel
        let selfTSIP = tsStatus.selfNode?.ipv4 ?? "未分配"

        let openServerBtn = GotooPillButton(title: "连接服务器…", symbol: "server.rack", style: .neutral)
        openServerBtn.controlSize = .small
        openServerBtn.target = self
        openServerBtn.action = #selector(openConnectServerClicked)

        let openSSHQuickBtn = GotooPillButton(title: "SSH 快速连接…", symbol: "terminal", style: .neutral)
        openSSHQuickBtn.controlSize = .small
        openSSHQuickBtn.target = self
        openSSHQuickBtn.action = #selector(openSSHQuickConnectClicked)

        y = addSettingGroup(
            [
                .info(
                    title: "本机地址与同机节点识别",
                    subtitle: "已识别本机 (\(selfLabelText) · 本机 Tailscale IP: \(selfTSIP))，自动过滤本机及同机伴生节点（不显示在远程与 Tailscale 列表中）",
                    valueText: "已过滤本机 \(localPeerCount) · 远程 \(remotePeerCount)"
                ),
                .toggle(
                    title: "自动发现 ~/.ssh/config 主机",
                    subtitle: "解析本地 SSH 配置别名并在侧边栏、命令面板与终端连接器中展示",
                    isOn: settings.showSSHConfigHosts
                ) { _ in
                    AppState.shared.updateSettings { $0.showSSHConfigHosts.toggle() }
                    AppState.shared.refreshTailscaleAndSSHAsync(force: true)
                },
                .textField(
                    title: "SSH / Tailscale 默认用户名",
                    subtitle: "连接未指定用户名的主机时默认使用的登录账号",
                    field: sshUserField
                ),
                .textField(
                    title: "系统 Tailscale CLI 路径",
                    subtitle: "留空自动探测 /Applications/Tailscale.app 与 Homebrew 路径",
                    field: customCLIField
                ),
                .action(
                    title: "远程连接工具",
                    subtitle: "快速配置 WebDAV / SFTP / SSH 服务器或打开终端快速连接弹窗",
                    buttons: [openSSHQuickBtn, openServerBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    private func isEditingTailscaleTextField() -> Bool {
        guard let win = window,
            let editor = win.firstResponder as? NSTextView
        else {
            return false
        }
        let fields: [NSView?] = [tsHostnameField, tsControlURLField, tsTagsField, tsAuthKeyField, tsCustomCLIField, sshDefaultUsernameField]
        return fields.compactMap { $0 }.contains { editor.isDescendant(of: $0) }
    }

    private func buildAIPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let isHybrid = (settings.ai.privacyMode == .hybridOptIn)
        let effectiveProviderPref = Self.sanitizedAIProviderPreference(settings.ai.providerPreference, for: settings.ai.privacyMode)
        let showsOllamaConfig = (effectiveProviderPref == .auto || effectiveProviderPref == .localOpenAICompatible)

        y = addSectionHeading("隐私边界与推理路由", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let privacyHint =
            isHybrid
            ? "允许将用户授权目录的脱敏文件摘要发送至下方的自定义云端接口（敏感文件仍严格拦截）"
            : "严格本地：内容、OCR 与向量仅在本机处理，禁止出站请求"
        let probeBtn = GotooPillButton(title: "重新检测", symbol: "cpu", style: .neutral)
        probeBtn.controlSize = .small
        probeBtn.target = self
        probeBtn.action = #selector(probeEnginesClicked)
        self.probeEnginesBtn = probeBtn

        let engLbl = NSTextField(labelWithString: "正在检测可用的智能引擎…")
        engLbl.font = DesignTokens.fontSmall(11)
        engLbl.textColor = theme.inkTertiary
        engLbl.lineBreakMode = .byTruncatingTail
        self.engineStatusLabel = engLbl

        let providerLabels = AIProviderPreference.allCases.map(Self.providerDisplayLabel(for:))
        var disabledProviderIndices: Set<Int> = []
        if !isHybrid, let cloudIdx = AIProviderPreference.allCases.firstIndex(of: .cloudBYOK) {
            disabledProviderIndices.insert(cloudIdx)
        }

        y = addSettingGroup(
            [
                .segmented(
                    title: "隐私路由边界",
                    subtitle: privacyHint,
                    titles: ["仅限本地", "允许授权云端"],
                    selectedIndex: isHybrid ? 1 : 0
                ) { [weak self] idx in
                    let mode: AIPrivacyMode = (idx == 1) ? .hybridOptIn : .strictLocal
                    AppState.shared.updateSettings { s in
                        s.ai.privacyMode = mode
                        s.ai.providerPreference = Self.sanitizedAIProviderPreference(s.ai.providerPreference, for: mode)
                    }
                    self?.showPage(.ai)
                },
                .popup(
                    title: "规划推理引擎",
                    subtitle: "决定 ⌘K 意图规划与语义重命名的优先调用顺序",
                    items: providerLabels,
                    selectedIndex: AIProviderPreference.allCases.firstIndex(of: effectiveProviderPref) ?? 0,
                    disabledIndices: disabledProviderIndices
                ) { [weak self] idx, _ in
                    guard let pref = AIProviderPreference.allCases[safe: idx] else { return }
                    guard !disabledProviderIndices.contains(idx) else { return }
                    AppState.shared.updateSettings { $0.ai.providerPreference = pref }
                    self?.showPage(.ai)
                },
                .statusAction(title: "当前引擎探测", statusLabel: engLbl, buttons: [probeBtn]),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        if showsOllamaConfig {
            y = addSectionHeading("本地模型服务 (Ollama / MLX)", to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let urlField = GotooCapsuleTextField()
            urlField.font = DesignTokens.fontMonoDigits(11.5)
            urlField.stringValue = settings.ai.ollamaBaseURL
            urlField.placeholderString = "http://127.0.0.1:11434/v1"
            urlField.onTextChanged = { [weak self] _ in self?.commitAIServerFields(validateOnEndEditing: false) }
            urlField.onEndEditing = { [weak self] _ in self?.commitAIServerFields(validateOnEndEditing: true) }
            self.ollamaURLField = urlField

            let modelField = GotooCapsuleTextField()
            modelField.font = DesignTokens.fontMonoDigits(11.5)
            modelField.stringValue = settings.ai.ollamaModel
            modelField.placeholderString = "qwen2.5:7b"
            modelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            modelField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.ollamaModelField = modelField

            y = addSettingGroup(
                [
                    .textField(title: "本地服务地址", subtitle: nil, field: urlField),
                    .textField(title: "本地模型名称", subtitle: nil, field: modelField),
                ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        if isHybrid {
            y = addSectionHeading("自定义云端模型", to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let cURLField = GotooCapsuleTextField()
            cURLField.font = DesignTokens.fontMonoDigits(11.5)
            cURLField.stringValue = settings.ai.cloudBaseURL
            cURLField.placeholderString = "https://api.openai.com/v1"
            cURLField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cURLField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.cloudURLField = cURLField

            let cModelField = GotooCapsuleTextField()
            cModelField.font = DesignTokens.fontMonoDigits(11.5)
            cModelField.stringValue = settings.ai.cloudModel
            cModelField.placeholderString = "gpt-4o-mini"
            cModelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cModelField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.cloudModelField = cModelField

            let cKeyField = GotooCapsuleTextField(secure: true)
            cKeyField.font = DesignTokens.fontMonoDigits(11.5)
            cKeyField.stringValue = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key") ?? ""
            cKeyField.placeholderString = "仅存 macOS 系统钥匙串"
            cKeyField.onTextChanged = { [weak self] _ in self?.saveCloudAPIKey() }
            cKeyField.onEndEditing = { [weak self] _ in self?.saveCloudAPIKey() }
            self.cloudKeyField = cKeyField

            y = addSettingGroup(
                [
                    .textField(title: "云端服务地址", subtitle: nil, field: cURLField),
                    .textField(title: "云端模型名称", subtitle: nil, field: cModelField),
                    .textField(title: "访问密钥（系统钥匙串）", subtitle: nil, field: cKeyField),
                ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        y = addSectionHeading("目录智能摘要与语义索引", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let idxLbl = NSTextField(labelWithString: "正在读取本地语义索引统计…")
        idxLbl.font = DesignTokens.fontSmall(11)
        idxLbl.textColor = theme.inkTertiary
        idxLbl.lineBreakMode = .byTruncatingTail
        self.indexStatusLabel = idxLbl

        let reindexBtn = GotooPillButton(title: "立即索引当前目录", style: .neutral)
        reindexBtn.controlSize = .small
        reindexBtn.target = self
        reindexBtn.action = #selector(rebuildIndexClicked)

        let clearIndexBtn = GotooPillButton(title: "清空索引", style: .neutral, tooltip: "清空本地语义索引数据库")
        clearIndexBtn.controlSize = .small
        clearIndexBtn.target = self
        clearIndexBtn.action = #selector(clearIndexClicked)

        let ignoreField = GotooCapsuleTextField()
        ignoreField.font = DesignTokens.fontMonoDigits(11.5)
        ignoreField.placeholderString = "例如: *.secret, private/, secrets.json"
        ignoreField.stringValue = settings.ai.customIgnorePatterns.joined(separator: ", ")
        ignoreField.onTextChanged = { [weak self] _ in self?.scheduleCommitAIIgnorePatterns() }
        ignoreField.onEndEditing = { [weak self] _ in
            self?.aiIgnoreDebounce?.cancel()
            self?.commitAIIgnorePatterns()
        }
        self.customIgnoreField = ignoreField

        y = addSettingGroup(
            [
                .toggle(
                    title: "在底部状态栏显示目录智能摘要",
                    subtitle: "在底部状态栏单行展示当前目录文件构成、近期更新与相似图提醒（关闭后仍保留「AI 整理」入口）",
                    isOn: settings.ai.showFolderBrief
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.showFolderBrief.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: "后台低功耗本地语义索引",
                    subtitle: "空闲时在本机为桌面、文稿与下载建立全文、语义与图片内容索引",
                    isOn: settings.ai.backgroundIndexingEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.backgroundIndexingEnabled.toggle() }
                },
                .statusAction(title: "本地索引数据库", statusLabel: idxLbl, buttons: [clearIndexBtn, reindexBtn]),
                .textField(
                    title: "自定义 AI 屏蔽规则",
                    subtitle: "额外排除不参与索引与 AI 分析的路径（默认已永久屏蔽 .ssh / .env / .git / 钥匙串）",
                    field: ignoreField
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("外部 AI 助手接入", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let mcpLbl = NSTextField(labelWithString: "外部 AI 助手仅可进行只读搜索并提交变更预览提案，严禁静默删改文件")
        mcpLbl.font = DesignTokens.fontSmall(11)
        mcpLbl.textColor = theme.inkTertiary
        mcpLbl.lineBreakMode = .byTruncatingTail
        self.mcpStatusLabel = mcpLbl

        let copyMCPBtn = GotooPillButton(title: "复制连接配置", symbol: "doc.on.doc", style: .neutral)
        copyMCPBtn.controlSize = .small
        copyMCPBtn.target = self
        copyMCPBtn.action = #selector(copyMCPConfig)

        y = addSettingGroup(
            [
                .statusAction(title: "外部助手配置", statusLabel: mcpLbl, buttons: [copyMCPBtn])
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        refreshIndexCountAsync()
        probeEnginesAsync()
        return y
    }

    // MARK: - 页签：插件与社区

    private func buildPluginsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        if PluginManager.shared.reloadGeneration == 0 {
            PluginManager.shared.reloadAll()
        }
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let pluginSettings = settings.pluginSystem

        y = addSectionHeading("插件系统与本地目录", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let revealPluginsDirBtn = GotooPillButton(title: "在访达中显示", style: .neutral)
        revealPluginsDirBtn.controlSize = .small
        revealPluginsDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugins")
        revealPluginsDirBtn.target = self
        revealPluginsDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let installLocalBtn = GotooPillButton(title: "安装本地插件…", symbol: "plus", style: .accent)
        installLocalBtn.controlSize = .small
        installLocalBtn.target = self
        installLocalBtn.action = #selector(installLocalPluginClicked)

        let rescanBtn = GotooPillButton(title: "重新扫描", symbol: "arrow.clockwise", style: .neutral)
        rescanBtn.controlSize = .small
        rescanBtn.target = self
        rescanBtn.action = #selector(reloadPluginsClicked)

        let pluginsShortPath = (SettingsStore.defaultPluginsDirectory.path as NSString).abbreviatingWithTildeInPath

        y = addSettingGroup(
            [
                .toggle(
                    title: "启用 Gotoo 插件系统",
                    subtitle: "开启后将自动加载内置、已安装与本地开发插件，并在右栏标签条与命令面板中开放入口",
                    isOn: pluginSettings.enabled
                ) { [weak self] isOn in
                    PluginManager.shared.setPluginSystemEnabled(isOn)
                    AppState.shared.notifyPluginSettingsChanged()
                    self?.refreshServiceStatusCard()
                    self?.showPage(.plugins, preserveScroll: true)
                },
                .toggle(
                    title: "允许从 GitHub 开放社区安装插件",
                    subtitle: "启用社区注册表解析与 SHA-256 校验安装策略（始终强制权限声明与安全解包检查）",
                    isOn: pluginSettings.allowCommunityPlugins
                ) { isOn in
                    AppState.shared.updateSettings { $0.pluginSystem.allowCommunityPlugins = isOn }
                    AppState.shared.notifyPluginSettingsChanged()
                },
                .action(
                    title: "本地插件存储目录",
                    subtitle: pluginsShortPath,
                    buttons: [rescanBtn, installLocalBtn, revealPluginsDirBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("已加载插件", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let loadedPlugins = PluginManager.shared.plugins
        if loadedPlugins.isEmpty {
            y = addSettingGroup(
                [
                    .info(
                        title: "暂无已加载插件",
                        subtitle: "点击上方「安装本地插件…」安装目录或 .zip 插件包，或点击「重新扫描」检查内置插件",
                        valueText: "0 个"
                    )
                ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        } else {
            let pluginRows: [SettingRow] = loadedPlugins.map { plugin in
                let descText = plugin.manifest.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hasDesc = !descText.isEmpty
                let rowH = DesignTokens.scaledDimension(hasDesc ? 94 : 74)
                return .customView(height: rowH) { [weak self] rowView, rowW, t in
                    let padX: CGFloat = 14
                    let iconBg = BackgroundView(frame: NSRect(x: padX, y: 14, width: 32, height: 32))
                    iconBg.cornerRadius = DesignTokens.radiusControl
                    iconBg.backgroundColor = plugin.isEnabled ? t.accentSoft : t.controlBg
                    iconBg.borderColor = t.hairline.scalingAlpha(by: 0.7)
                    iconBg.borderWidth = DesignTokens.strokeHairline
                    let iconView = GotooCenteredSymbolView(
                        symbol: plugin.resolvedSymbolName,
                        pointSize: 15,
                        weight: .medium,
                        accessibilityLabel: plugin.manifest.name
                    )
                    iconView.tintColor = plugin.isEnabled ? t.accent : t.inkTertiary
                    iconView.frame = iconBg.bounds
                    iconBg.addSubview(iconView)
                    rowView.addSubview(iconBg)

                    // 右侧控制区（从右向左排布：启停开关、打开按钮、卸载按钮）
                    let btnH = DesignTokens.scaledDimension(24)
                    var rightCursor = rowW - padX
                    let sw = GotooToggleSwitch(isOn: plugin.isEnabled) { [weak self] isOn in
                        PluginManager.shared.setPluginEnabled(plugin.id, enabled: isOn)
                        AppState.shared.notifyPluginSettingsChanged()
                        self?.refreshServiceStatusCard()
                        self?.showPage(.plugins, preserveScroll: true)
                    }
                    sw.isEnabled = pluginSettings.enabled
                    sw.setAccessibilityLabel("启用插件：\(plugin.manifest.name)")
                    rightCursor -= 36
                    sw.frame = NSRect(x: rightCursor, y: 18, width: 36, height: 20)
                    rowView.addSubview(sw)

                    if plugin.hasRightPanelTab {
                        let openBtn = GotooPillButton(title: "打开", style: .neutral)
                        openBtn.controlSize = .small
                        openBtn.isEnabled = plugin.isEnabled
                        openBtn.identifier = NSUserInterfaceItemIdentifier("pluginopen:\(plugin.id)")
                        openBtn.target = self
                        openBtn.action = #selector(PreferencesWindowController.openRightPanelPluginFromPrefsClicked(_:))
                        let btnW = max(46, ceil(openBtn.intrinsicContentSize.width) + 2)
                        rightCursor -= 8 + btnW
                        openBtn.frame = NSRect(x: rightCursor, y: 16, width: btnW, height: btnH)
                        rowView.addSubview(openBtn)
                    }

                    if plugin.source == .installed {
                        let uninstallBtn = GotooPillButton(title: "卸载", style: .destructive)
                        uninstallBtn.controlSize = .small
                        uninstallBtn.identifier = NSUserInterfaceItemIdentifier("pluginuninstall:\(plugin.id)")
                        uninstallBtn.target = self
                        uninstallBtn.action = #selector(PreferencesWindowController.uninstallPluginClicked(_:))
                        let btnW = max(46, ceil(uninstallBtn.intrinsicContentSize.width) + 2)
                        rightCursor -= 8 + btnW
                        uninstallBtn.frame = NSRect(x: rightCursor, y: 16, width: btnW, height: btnH)
                        rowView.addSubview(uninstallBtn)
                    }

                    // 标题行：插件名称 + 版本 + 来源徽标
                    let textX = padX + 42
                    let titleMaxRight = max(textX + 80, rightCursor - 10)
                    let nameH = DesignTokens.scaledDimension(20)
                    let verH = DesignTokens.scaledDimension(18)
                    let nameLbl = NSTextField.gotooOpticallyCenteredLabel(plugin.manifest.name, font: DesignTokens.fontMedium(13))
                    nameLbl.textColor = t.inkPrimary
                    nameLbl.lineBreakMode = .byTruncatingTail
                    let nameW = min(max(60, titleMaxRight - textX - 110), ceil(nameLbl.intrinsicContentSize.width) + 4)
                    nameLbl.frame = NSRect(x: textX, y: 11, width: nameW, height: nameH)
                    rowView.addSubview(nameLbl)

                    let versionText = "v\(plugin.manifest.version)"
                    let verLbl = NSTextField.gotooOpticallyCenteredLabel(versionText, font: DesignTokens.fontMonoDigits(10.5))
                    verLbl.textColor = t.inkTertiary
                    let verW = ceil(verLbl.intrinsicContentSize.width) + 4
                    verLbl.frame = NSRect(x: nameLbl.frame.maxX + 6, y: 12, width: verW, height: verH)
                    rowView.addSubview(verLbl)

                    if let badge = self?.makePreviewBadge(text: plugin.source.displayTitle, theme: t) {
                        badge.view.frame = NSRect(
                            x: verLbl.frame.maxX + 6,
                            y: 12,
                            width: badge.width,
                            height: max(badge.view.frame.height, DesignTokens.scaledDimension(18))
                        )
                        rowView.addSubview(badge.view)
                    }

                    let fullTextW = max(120, rowW - textX - padX)
                    var metaY = DesignTokens.scaledDimension(34)
                    if hasDesc {
                        let descLbl = NSTextField(labelWithString: descText)
                        descLbl.font = DesignTokens.fontSmall(11)
                        descLbl.textColor = t.inkSecondary
                        descLbl.lineBreakMode = .byTruncatingTail
                        descLbl.frame = NSRect(x: textX, y: metaY, width: fullTextW, height: DesignTokens.scaledDimension(16))
                        rowView.addSubview(descLbl)
                        metaY += DesignTokens.scaledDimension(19)
                    }

                    let slotSummary = Self.formatPluginSlotsSummary(plugin.manifest.slots)
                    let permSummary = Self.formatPluginPermissionsSummary(plugin.manifest.permissions)
                    let metaLine = "ID：\(plugin.id) · 槽位：\(slotSummary) · 权限：\(permSummary)"
                    let metaLbl = NSTextField(labelWithString: metaLine)
                    metaLbl.font = DesignTokens.fontSmall(10.5)
                    metaLbl.textColor = t.inkTertiary
                    metaLbl.lineBreakMode = .byTruncatingTail
                    metaLbl.toolTip = metaLine
                    metaLbl.frame = NSRect(x: textX, y: metaY, width: fullTextW, height: DesignTokens.scaledDimension(15))
                    rowView.addSubview(metaLbl)
                }
            }
            y = addSettingGroup(pluginRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        let diagnostics = PluginManager.shared.diagnostics
        if !diagnostics.isEmpty {
            y = addSectionHeading("加载异常诊断", to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let diagRows: [SettingRow] = diagnostics.map { diag in
                let shortPath = (diag.path as NSString).abbreviatingWithTildeInPath
                return .info(
                    title: "[\(diag.source.displayTitle)] \(shortPath)",
                    subtitle: diag.message,
                    valueText: "校验失败"
                )
            }
            y = addSettingGroup(diagRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        y = addSectionHeading("GitHub 开放社区源", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let regField = GotooCapsuleTextField()
        regField.font = DesignTokens.fontMonoDigits(11.5)
        regField.placeholderString = PluginSystemSettings.defaultRegistryURL
        regField.stringValue = pluginSettings.registryURL
        regField.onTextChanged = { [weak self] _ in self?.scheduleCommitPluginRegistryURL() }
        regField.onEndEditing = { [weak self] _ in
            self?.pluginRegistryURLDebounce?.cancel()
            self?.commitPluginRegistryURL()
        }
        self.pluginRegistryURLField = regField

        let resetRegBtn = GotooPillButton(title: "恢复官方源", style: .neutral)
        resetRegBtn.controlSize = .small
        resetRegBtn.target = self
        resetRegBtn.action = #selector(resetPluginRegistryURLClicked)

        let openDevBtn = GotooPillButton(title: "开发者调试…", symbol: "hammer", style: .neutral)
        openDevBtn.controlSize = .small
        openDevBtn.target = self
        openDevBtn.action = #selector(openPluginsDeveloperPageClicked)

        let openSpecBtn = GotooPillButton(title: "打开规范文档", symbol: "doc.text", style: .neutral)
        openSpecBtn.controlSize = .small
        openSpecBtn.target = self
        openSpecBtn.action = #selector(openPluginArchSpecClicked)

        y = addSettingGroup(
            [
                .textField(
                    title: "社区注册表 URL",
                    subtitle: "配置 GitHub 开放社区插件索引地址（registry.json），修改后自动保存",
                    field: regField
                ),
                .action(
                    title: "社区源操作与开发规范",
                    subtitle: "管理官方源恢复、开发者热重载调试及插件协议规范文档",
                    buttons: [openSpecBtn, openDevBtn, resetRegBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    private static func formatPluginSlotsSummary(_ slots: [PluginSlot]) -> String {
        guard !slots.isEmpty else { return "无" }
        return slots.map { slot in
            switch slot {
            case .rightPanelTab: return "右栏标签"
            case .previewBackground: return "预览背景"
            case .companionAdaptive: return "灵动伴侣"
            case .sidebarFooter: return "侧栏底栏"
            case .commandPaletteActions: return "命令面板"
            case .mcpTools: return "MCP 工具"
            }
        }.joined(separator: "、")
    }

    private static func formatPluginPermissionsSummary(_ permissions: [PluginPermission]) -> String {
        guard !permissions.isEmpty else { return "仅沙盒静态视图" }
        let titles = permissions.map(\.displayTitle)
        if titles.count <= 3 {
            return titles.joined(separator: "、")
        }
        return titles.prefix(3).joined(separator: "、") + " 等 \(titles.count) 项"
    }

    // MARK: - 页签：通知与提醒

    private func buildNotificationsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("文件与任务通知", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "批量文件任务完成时发送提醒",
                    subtitle: "跨卷复制、云端传输与归档压缩队列完成后展示通知",
                    isOn: settings.notifications.notifyOnTaskCompletion
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnTaskCompletion = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .toggle(
                    title: "安装包自动安装完成后发送提醒",
                    subtitle: "自动打开 DMG/ZIP 并复制到「应用程序」后提示安装结果",
                    isOn: settings.notifications.notifyOnAutoInstall
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnAutoInstall = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("插件智能提醒路由", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "允许插件发送定时与智能提醒",
                    subtitle: "控制具备 reminders.schedule 权限的插件是否可推送定时、待办与状态提醒",
                    isOn: settings.notifications.allowPluginReminders
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.allowPluginReminders = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .segmented(
                    title: "提醒呈现方式",
                    subtitle: "决定插件提醒优先通过应用内提示气泡、macOS 系统通知中心还是静默角标展示",
                    titles: ReminderDeliveryStyle.allCases.map(\.localizedTitle),
                    selectedIndex: ReminderDeliveryStyle.allCases.firstIndex(of: settings.notifications.reminderDeliveryStyle) ?? 0
                ) { idx in
                    guard let style = ReminderDeliveryStyle.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.notifications.reminderDeliveryStyle = style }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("免打扰时段", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let hourItems = (0..<24).map { String(format: "%02d:00", $0) }
        y = addSettingGroup(
            [
                .toggle(
                    title: "启用免打扰时段",
                    subtitle: "在指定时段内自动静音非紧急通知横幅（支持跨午夜时段，如 22:00 至 08:00）",
                    isOn: settings.notifications.quietHoursEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursEnabled.toggle() }
                },
                .popup(
                    title: "免打扰开始时间",
                    subtitle: "每晚或专注开始时刻",
                    items: hourItems,
                    selectedIndex: min(23, max(0, settings.notifications.quietHoursStartHour))
                ) { idx, _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursStartHour = min(23, max(0, idx)) }
                },
                .popup(
                    title: "免打扰结束时间",
                    subtitle: "次日恢复智能提醒时刻",
                    items: hourItems,
                    selectedIndex: min(23, max(0, settings.notifications.quietHoursEndHour))
                ) { idx, _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursEndHour = min(23, max(0, idx)) }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：开发者

    private func buildDeveloperPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        if PluginManager.shared.reloadGeneration == 0 {
            PluginManager.shared.reloadAll()
        }
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let pluginSettings = settings.pluginSystem

        y = addSectionHeading("插件开发与调试", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: "启用插件开发者模式",
                    subtitle: "允许挂载本地未打包插件目录（优先级高于已安装与内置插件），并在右栏标签条显示重载按钮与目录变更热重载",
                    isOn: pluginSettings.developerModeEnabled
                ) { [weak self] isOn in
                    PluginManager.shared.setDeveloperModeEnabled(isOn)
                    AppState.shared.notifyPluginSettingsChanged()
                    self?.refreshServiceStatusCard()
                    self?.showPage(.developer, preserveScroll: true)
                },
                .toggle(
                    title: "允许 WKWebView 审查器（Inspect Element）",
                    subtitle: "开启开发者模式后，允许在插件页面右键「检查元素」与连接 Safari Web Inspector 调试",
                    isOn: pluginSettings.enableWebViewInspector
                ) { isOn in
                    AppState.shared.updateSettings { $0.pluginSystem.enableWebViewInspector = isOn }
                    AppState.shared.notifyPluginSettingsChanged()
                },
                .toggle(
                    title: "输出详细插件运行时日志",
                    subtitle: "记录 Bridge 消息往返、权限门控、资源加载与重载事件到系统统一日志，便于排查插件问题",
                    isOn: pluginSettings.verbosePluginLogging
                ) { isOn in
                    AppState.shared.updateSettings { $0.pluginSystem.verbosePluginLogging = isOn }
                    AppState.shared.notifyPluginSettingsChanged()
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("本地开发插件目录（热重载调试）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let addDevPluginBtn = GotooPillButton(title: "添加本地目录…", symbol: "plus", style: .accent)
        addDevPluginBtn.controlSize = .small
        addDevPluginBtn.target = self
        addDevPluginBtn.action = #selector(addLocalDevPluginDirClicked)

        let reloadAllDevBtn = GotooPillButton(title: "立即重载全部", symbol: "arrow.clockwise", style: .neutral)
        reloadAllDevBtn.controlSize = .small
        reloadAllDevBtn.target = self
        reloadAllDevBtn.action = #selector(reloadPluginsClicked)

        let localDevPlugins = PluginManager.shared.plugins.filter { $0.source == .localDev }
        let localDevDiagnostics = PluginManager.shared.diagnostics.filter { $0.source == .localDev }
        let devSummary: String
        if !pluginSettings.developerModeEnabled {
            devSummary = "开发者模式未开启（已保存 \(pluginSettings.localDevPluginPaths.count) 个目录，开启后自动挂载）"
        } else if pluginSettings.localDevPluginPaths.isEmpty {
            devSummary = "尚未挂载本地插件工程目录（目录内需包含 manifest.json 或其子目录）"
        } else {
            devSummary =
                "已挂载 \(pluginSettings.localDevPluginPaths.count) 个目录 · 加载 \(localDevPlugins.count) 个本地开发插件"
                + (localDevDiagnostics.isEmpty ? "" : " · \(localDevDiagnostics.count) 条异常")
                + " · 代数 #\(PluginManager.shared.reloadGeneration)"
        }

        var devPluginRows: [SettingRow] = [
            .action(
                title: "未打包插件目录",
                subtitle: devSummary,
                buttons: [reloadAllDevBtn, addDevPluginBtn]
            )
        ]

        for rawPath in pluginSettings.localDevPluginPaths {
            let stdPath = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL.path
            let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
            let matchedCount = localDevPlugins.filter { $0.rootURL.path == stdPath || $0.rootURL.path.hasPrefix(stdPath + "/") }.count
            let hasDiag = localDevDiagnostics.contains { $0.path == stdPath || $0.path.hasPrefix(stdPath + "/") }
            let statusBadgeText: String
            if !pluginSettings.developerModeEnabled {
                statusBadgeText = "待开启"
            } else if matchedCount > 0 {
                statusBadgeText = "已加载 \(matchedCount)"
            } else if hasDiag {
                statusBadgeText = "异常"
            } else {
                statusBadgeText = "无清单"
            }

            devPluginRows.append(
                .customView(height: 38) { [weak self] rowView, rowW, t in
                    let padX: CGFloat = 14
                    let removeBtn = GotooPillButton(title: "移除", style: .destructive)
                    removeBtn.controlSize = .small
                    removeBtn.identifier = NSUserInterfaceItemIdentifier("devpluginremove:\(stdPath)")
                    removeBtn.target = self
                    removeBtn.action = #selector(PreferencesWindowController.removeLocalDevPluginDirClicked(_:))
                    let removeW = max(48, ceil(removeBtn.intrinsicContentSize.width) + 2)
                    removeBtn.frame = NSRect(x: rowW - padX - removeW, y: 7, width: removeW, height: 24)
                    rowView.addSubview(removeBtn)

                    let revealBtn = GotooPillButton(title: "访达", style: .neutral)
                    revealBtn.controlSize = .small
                    revealBtn.identifier = NSUserInterfaceItemIdentifier("devpluginreveal:\(stdPath)")
                    revealBtn.target = self
                    revealBtn.action = #selector(PreferencesWindowController.revealLocalDevPluginDirClicked(_:))
                    let revealW = max(46, ceil(revealBtn.intrinsicContentSize.width) + 2)
                    revealBtn.frame = NSRect(x: removeBtn.frame.minX - 6 - revealW, y: 7, width: revealW, height: 24)
                    rowView.addSubview(revealBtn)

                    var badgeLeft = revealBtn.frame.minX - 8
                    if let badge = self?.makePreviewBadge(text: statusBadgeText, theme: t) {
                        badgeLeft = revealBtn.frame.minX - 8 - badge.width
                        badge.view.frame = NSRect(
                            x: badgeLeft,
                            y: floor((38 - badge.view.frame.height) / 2),
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    let pathLbl = NSTextField.gotooOpticallyCenteredLabel(shortPath, font: DesignTokens.fontMonoDigits(11.5))
                    pathLbl.textColor = t.inkPrimary
                    pathLbl.lineBreakMode = .byTruncatingMiddle
                    pathLbl.toolTip = stdPath
                    pathLbl.frame = NSRect(x: padX, y: 0, width: max(80, badgeLeft - padX - 8), height: 38)
                    rowView.addSubview(pathLbl)
                }
            )
        }
        y = addSettingGroup(devPluginRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("数据目录与 MCP 诊断", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let openSupportBtn = GotooPillButton(title: "配置目录", style: .neutral)
        openSupportBtn.controlSize = .small
        openSupportBtn.identifier = NSUserInterfaceItemIdentifier("datadir:support")
        openSupportBtn.target = self
        openSupportBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPluginsDirBtn = GotooPillButton(title: "插件目录", style: .neutral)
        openPluginsDirBtn.controlSize = .small
        openPluginsDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugins")
        openPluginsDirBtn.target = self
        openPluginsDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPluginDataDirBtn = GotooPillButton(title: "插件数据", style: .neutral)
        openPluginDataDirBtn.controlSize = .small
        openPluginDataDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugindata")
        openPluginDataDirBtn.target = self
        openPluginDataDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openIndexDirBtn = GotooPillButton(title: "语义索引", style: .neutral)
        openIndexDirBtn.controlSize = .small
        openIndexDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:index")
        openIndexDirBtn.target = self
        openIndexDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPendingDirBtn = GotooPillButton(title: "MCP 待审", style: .neutral)
        openPendingDirBtn.controlSize = .small
        openPendingDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:pending")
        openPendingDirBtn.target = self
        openPendingDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let mcpExe = Bundle.main.executablePath ?? "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let copyMCPBtn = GotooPillButton(title: "复制 MCP 配置", symbol: "doc.on.doc", style: .neutral)
        copyMCPBtn.controlSize = .small
        copyMCPBtn.target = self
        copyMCPBtn.action = #selector(copyMCPConfig)

        let exportDiagBtn = GotooPillButton(title: "导出诊断包…", symbol: "square.and.arrow.up", style: .neutral)
        exportDiagBtn.controlSize = .small
        exportDiagBtn.target = self
        exportDiagBtn.action = #selector(exportDiagnosticsClicked)

        y = addSettingGroup(
            [
                .action(
                    title: "配置、插件与数据目录",
                    subtitle: (SettingsStore.defaultDirectory.path as NSString).abbreviatingWithTildeInPath,
                    buttons: [openPluginDataDirBtn, openPluginsDirBtn, openSupportBtn]
                ),
                .action(
                    title: "语义索引与 Ghost-Diff 待审队列",
                    subtitle: "在访达中直接检查 SQLite 索引库与外部 Agent 投递的待审 JSON",
                    buttons: [openPendingDirBtn, openIndexDirBtn]
                ),
                .action(
                    title: "Gotoo MCP stdio 诊断命令",
                    subtitle: "\(mcpExe) --mcp-stdio",
                    buttons: [copyMCPBtn]
                ),
                .action(
                    title: "系统与日志诊断包",
                    subtitle: "导出应用版本、macOS 环境、近期日志与已脱敏的配置摘要（不含密钥与原始路径）",
                    buttons: [exportDiagBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：快捷键编辑器

    private func buildShortcutsPage(in container: NSView, width: CGFloat, topY: CGFloat, theme: ResolvedTheme) {
        let searchH = DesignTokens.scaledDimension(26)
        shortcutSearchField.placeholderString = "搜索命令、分类或快捷键"
        shortcutSearchField.onTextChanged = { [weak self] _ in
            self?.refreshShortcutsFilter()
        }
        shortcutSearchField.applyTheme()
        shortcutSearchField.frame = NSRect(x: 24, y: topY - searchH, width: width - 160, height: searchH)
        shortcutSearchField.autoresizingMask = [.width, .minYMargin]
        container.addSubview(shortcutSearchField)

        resetShortcutsBtn.controlSize = .small
        resetShortcutsBtn.target = self
        resetShortcutsBtn.action = #selector(resetAllShortcutsClicked)
        resetShortcutsBtn.applyTheme()
        resetShortcutsBtn.frame = NSRect(x: width - 126, y: topY - searchH, width: 102, height: searchH)
        resetShortcutsBtn.autoresizingMask = [.minXMargin, .minYMargin]
        container.addSubview(resetShortcutsBtn)

        if shortcutsTable.tableColumns.isEmpty {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
            col.resizingMask = .autoresizingMask
            shortcutsTable.addTableColumn(col)
            shortcutsTable.style = .plain
            shortcutsTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            shortcutsTable.headerView = nil
            shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
            shortcutsTable.intercellSpacing = NSSize(width: 0, height: 1)
            shortcutsTable.selectionHighlightStyle = .none
            shortcutsTable.backgroundColor = .clear
            shortcutsTable.dataSource = self
            shortcutsTable.delegate = self
            GotooAccessibilityHelpers.labelTable(shortcutsTable, label: "快捷键列表")
        } else {
            shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
        }

        let conflictBannerH = DesignTokens.scaledDimension(30)
        let conflictH: CGFloat = pendingConflict == nil ? 0 : conflictBannerH + 8
        conflictBanner.isHidden = (pendingConflict == nil)
        conflictBanner.cornerRadius = DesignTokens.radiusControl
        conflictBanner.borderWidth = 0.75
        conflictBanner.backgroundColor = theme.warning.withAlphaComponent(0.14)
        conflictBanner.borderColor = theme.warning.withAlphaComponent(0.55)
        conflictBanner.frame = NSRect(x: 24, y: 14, width: width - 48, height: conflictBannerH)
        conflictBanner.autoresizingMask = [.width, .maxYMargin]
        conflictIcon.tintColor = theme.warning
        conflictIcon.frame = NSRect(x: 10, y: 0, width: 16, height: conflictBannerH)
        conflictLabel.font = DesignTokens.fontSmall(11.5)
        conflictLabel.textColor = theme.inkPrimary
        conflictLabel.lineBreakMode = .byTruncatingTail
        conflictLabel.frame = NSRect(x: 30, y: 0, width: max(100, width - 236), height: conflictBannerH)
        let conflictBtnH = DesignTokens.scaledDimension(20)
        let conflictBtnY = floor((conflictBannerH - conflictBtnH) / 2)
        conflictOverrideBtn.controlSize = .mini
        conflictOverrideBtn.font = DesignTokens.fontMedium(10.5)
        conflictOverrideBtn.target = self
        conflictOverrideBtn.action = #selector(confirmConflictOverride)
        conflictOverrideBtn.applyTheme()
        conflictOverrideBtn.frame = NSRect(x: width - 174, y: conflictBtnY, width: 68, height: conflictBtnH)
        conflictCancelBtn.controlSize = .mini
        conflictCancelBtn.font = DesignTokens.fontMedium(10.5)
        conflictCancelBtn.target = self
        conflictCancelBtn.action = #selector(cancelConflictOverride)
        conflictCancelBtn.applyTheme()
        conflictCancelBtn.frame = NSRect(x: width - 102, y: conflictBtnY, width: 46, height: conflictBtnH)
        conflictBanner.subviews.forEach { $0.removeFromSuperview() }
        conflictBanner.addSubview(conflictIcon)
        conflictBanner.addSubview(conflictLabel)
        conflictBanner.addSubview(conflictOverrideBtn)
        conflictBanner.addSubview(conflictCancelBtn)
        container.addSubview(conflictBanner)

        let tableBottom: CGFloat = 16 + conflictH
        let tableH = max(80, (topY - searchH - 10) - tableBottom)
        shortcutsContainer.cornerRadius = DesignTokens.radiusPanel
        shortcutsContainer.borderWidth = DesignTokens.strokeHairline
        shortcutsContainer.backgroundColor = theme.surfaceRaised
        shortcutsContainer.borderColor =
            theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.42)
            : theme.hairline.scalingAlpha(by: 0.90)
        shortcutsContainer.frame = NSRect(x: 24, y: tableBottom, width: width - 48, height: tableH)
        shortcutsContainer.autoresizingMask = [.width, .height]
        container.addSubview(shortcutsContainer)

        shortcutsScroll.frame = NSRect(x: 0, y: 1, width: shortcutsContainer.bounds.width, height: max(20, shortcutsContainer.bounds.height - 2))
        shortcutsScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        shortcutsScroll.autoresizingMask = [.width, .height]
        shortcutsScroll.documentView = shortcutsTable
        shortcutsScroll.hasVerticalScroller = true
        shortcutsScroll.drawsBackground = false
        shortcutsScroll.borderType = .noBorder
        shortcutsScroll.applyThemeToScrollers()
        shortcutsContainer.subviews.forEach { $0.removeFromSuperview() }
        shortcutsContainer.addSubview(shortcutsScroll)

        shortcutsBottomFade.baseColor = theme.surfaceRaised
        shortcutsBottomFade.frame = NSRect(x: 1, y: 1, width: max(0, shortcutsContainer.bounds.width - 2), height: 18)
        shortcutsBottomFade.autoresizingMask = [.width, .maxYMargin]
        shortcutsContainer.addSubview(shortcutsBottomFade)
        let contentW = max(200, shortcutsScroll.contentSize.width)
        if let col = shortcutsTable.tableColumns.first {
            col.width = contentW
        }
        shortcutsTable.frame.size.width = contentW
        refreshShortcutsFilter()
        shortcutsTable.layoutSubtreeIfNeeded()
        for r in 0..<shortcutsTable.numberOfRows {
            shortcutsTable.view(atColumn: 0, row: r, makeIfNecessary: false)?.needsLayout = true
        }
    }

    // MARK: - 声明式设置分组构建器

    private enum SettingRow {
        case toggle(title: String, subtitle: String?, isOn: Bool, isEnabled: Bool = true, badgeText: String? = nil, onChange: (Bool) -> Void)
        case segmented(
            title: String,
            subtitle: String?,
            titles: [String],
            selectedIndex: Int,
            isEnabled: Bool = true,
            badgeText: String? = nil,
            onChange: (Int) -> Void
        )
        case popup(title: String, subtitle: String?, items: [String], selectedIndex: Int, disabledIndices: Set<Int> = [], onSelect: (Int, String) -> Void)
        case textField(title: String, subtitle: String?, field: GotooCapsuleTextField, badgeText: String? = nil)
        case action(title: String, subtitle: String?, buttons: [GotooPillButton], badgeText: String? = nil)
        case statusAction(title: String, statusLabel: NSTextField, buttons: [GotooPillButton])
        case info(title: String, subtitle: String?, valueText: String)
        case customView(height: CGFloat, build: (NSView, CGFloat, ResolvedTheme) -> Void)
    }

    private func makePreviewBadge(text: String, theme: ResolvedTheme) -> (view: BackgroundView, width: CGFloat) {
        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: DesignTokens.fontMedium(10.5),
            alignment: .center
        )
        lbl.textColor = theme.inkSecondary
        let badgeW = max(46, ceil(lbl.intrinsicContentSize.width) + 12)
        let badgeH: CGFloat = 18
        let pill = BackgroundView(frame: NSRect(x: 0, y: 0, width: badgeW, height: badgeH))
        pill.backgroundColor = theme.controlBg
        pill.borderColor = theme.hairline
        pill.borderWidth = DesignTokens.strokeHairline
        pill.cornerRadius = 9
        lbl.frame = NSRect(x: 0, y: 0, width: badgeW, height: badgeH)
        pill.addSubview(lbl)
        return (pill, badgeW)
    }

    private func addSectionHeading(_ title: String, to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        sectionYOffsets[title] = y
        currentBuildingSectionTitle = title
        let headingH = max(15, ceil(15 * DesignTokens.activeTextScale))
        let lbl = NSTextField(labelWithString: title)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.textColor = theme.inkSecondary
        lbl.frame = NSRect(x: x + 4, y: y, width: width - 8, height: headingH)
        doc.addSubview(lbl)
        return y + headingH + 3
    }

    private func makeGroupBox(x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> FlippedSettingsGroupBoxView {
        let box = FlippedSettingsGroupBoxView(frame: NSRect(x: x, y: y, width: width, height: 40))
        box.cornerRadius = DesignTokens.radiusPanel
        box.borderWidth = DesignTokens.strokeHairline
        box.backgroundColor = theme.surfaceRaised
        box.borderColor =
            theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.42)
            : theme.hairline.scalingAlpha(by: 0.90)
        return box
    }

    private func addSettingGroup(_ rows: [SettingRow], to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        guard !rows.isEmpty else { return y }
        let groupBox = makeGroupBox(x: x, y: y, width: width, theme: theme)
        var curY: CGFloat = 0

        for (idx, row) in rows.enumerated() {
            let rowH = buildSettingRow(row, in: groupBox, y: curY, width: width, theme: theme)
            curY += rowH
            if idx < rows.count - 1 {
                let line = HairlineView(frame: NSRect(x: 14, y: curY - 0.5, width: width - 28, height: 0.5))
                line.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.15 : 0.75)
                groupBox.addSubview(line)
            }
        }

        groupBox.frame.size.height = curY
        doc.addSubview(groupBox)
        if let secTitle = currentBuildingSectionTitle {
            sectionGroupBoxes[secTitle] = groupBox
            currentBuildingSectionTitle = nil
        }
        return y + curY + 11
    }

    private func buildSettingRow(_ row: SettingRow, in container: NSView, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let padX: CGFloat = 14
        switch row {
        case .toggle(let title, let subtitle, let isOn, let isEnabled, let badgeText, let onChange):
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let badgeReserve: CGFloat = badge.map { $0.width + 8 } ?? 0
            let textW = max(120, width - padX * 2 - 48 - badgeReserve)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 72 : (hasSub ? 50 : 38)
            let sw = GotooToggleSwitch(isOn: isOn, onToggle: onChange)
            sw.isEnabled = isEnabled
            sw.setAccessibilityLabel(title)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                let swX = width - padX - 36
                sw.frame = NSRect(x: swX, y: floor((rowH - 20) / 2), width: 36, height: 20)
                rowView.addSubview(sw)
                if let badge {
                    badge.view.frame = NSRect(
                        x: swX - 8 - badge.width,
                        y: floor((rowH - badge.view.frame.height) / 2),
                        width: badge.width,
                        height: badge.view.frame.height
                    )
                    rowView.addSubview(badge.view)
                }
                let titleLbl = addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    in: rowView,
                    x: padX,
                    rowH: rowH,
                    textW: textW,
                    wrapSubtitle: subNeedsWrap,
                    theme: theme
                )
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: sw, fallbackLabel: title)
            }

        case .segmented(let title, let subtitle, let titles, let selectedIndex, let isEnabled, let badgeText, let onChange):
            let seg = GotooSegmentedPill(titles: titles)
            seg.setAccessibilityLabel(title)
            seg.selectedIndex = max(0, min(max(0, titles.count - 1), selectedIndex))
            seg.isEnabled = isEnabled
            seg.onSelect = onChange
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let naturalSegW = seg.intrinsicContentSize.width
            let hasSub = (subtitle?.isEmpty == false)

            // 宽分段（如 5 项视图 / 6 项并发 / 4 项冲突）拆成三层：标题 -> 说明 -> 分段条
            if naturalSegW > width * 0.48 {
                let textW = max(140, width - padX * 2)
                let titleW = max(100, textW - (badge.map { $0.width + 8 } ?? 0))
                let subNeedsWrap: Bool = {
                    guard let subtitle, !subtitle.isEmpty else { return false }
                    let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                    return w > textW - 2
                }()
                let rowH: CGFloat = !hasSub ? 64 : (subNeedsWrap ? 98 : 80)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let titleLbl = NSTextField(labelWithString: title)
                    titleLbl.font = DesignTokens.fontBody(13)
                    titleLbl.textColor = theme.inkPrimary
                    titleLbl.frame = NSRect(x: padX, y: 10, width: titleW, height: 17)
                    rowView.addSubview(titleLbl)

                    if let badge {
                        badge.view.frame = NSRect(
                            x: width - padX - badge.width,
                            y: 9,
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    if let subtitle, !subtitle.isEmpty {
                        let subLbl = subNeedsWrap ? NSTextField(wrappingLabelWithString: subtitle) : NSTextField(labelWithString: subtitle)
                        subLbl.font = DesignTokens.fontSmall(11)
                        subLbl.textColor = theme.inkTertiary
                        subLbl.lineBreakMode = subNeedsWrap ? .byWordWrapping : .byTruncatingTail
                        if subNeedsWrap {
                            subLbl.maximumNumberOfLines = 2
                            subLbl.cell?.wraps = true
                            subLbl.preferredMaxLayoutWidth = textW
                        }
                        subLbl.frame = NSRect(x: padX, y: 29, width: textW, height: subNeedsWrap ? 34 : 15)
                        rowView.addSubview(subLbl)
                    }

                    let segY: CGFloat = !hasSub ? 31 : (subNeedsWrap ? 66 : 47)
                    let segW = min(width - padX * 2, max(naturalSegW + 18, 280))
                    seg.frame = NSRect(x: padX, y: segY, width: segW, height: 26)
                    rowView.addSubview(seg)
                    GotooAccessibilityHelpers.associateLabel(titleLbl, with: seg, fallbackLabel: title)
                }
            } else {
                let rowH: CGFloat = hasSub ? 52 : 40
                let segW = min(width * 0.52, naturalSegW)
                let badgeReserve: CGFloat = badge.map { $0.width + 8 } ?? 0
                let textW = max(100, width - padX * 2 - segW - 14 - badgeReserve)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let segX = width - padX - segW
                    seg.frame = NSRect(x: segX, y: floor((rowH - 26) / 2), width: segW, height: 26)
                    rowView.addSubview(seg)
                    if let badge {
                        badge.view.frame = NSRect(
                            x: segX - 8 - badge.width,
                            y: floor((rowH - badge.view.frame.height) / 2),
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }
                    let titleLbl = addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, theme: theme)
                    GotooAccessibilityHelpers.associateLabel(titleLbl, with: seg, fallbackLabel: title)
                }
            }

        case .popup(let title, let subtitle, let items, let selectedIndex, let disabledIndices, let onSelect):
            let popW: CGFloat = min(268, floor(width * 0.50))
            let textW = max(100, width - padX * 2 - popW - 14)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 68 : (hasSub ? 54 : 42)
            let pop = GotooPopUpButton(frame: NSRect(x: width - padX - popW, y: floor((rowH - 26) / 2), width: popW, height: 26))
            pop.setItems(items, selectedIndex: selectedIndex, disabledIndices: disabledIndices)
            pop.onSelect = onSelect
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                rowView.addSubview(pop)
                let titleLbl = addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    in: rowView,
                    x: padX,
                    rowH: rowH,
                    textW: textW,
                    wrapSubtitle: subNeedsWrap,
                    theme: theme
                )
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: pop, fallbackLabel: title)
            }

        case .textField(let title, let subtitle, let field, let badgeText):
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let hasSub = (subtitle?.isEmpty == false)
            if hasSub {
                let textW = max(140, width - padX * 2)
                let titleW = max(100, textW - (badge.map { $0.width + 8 } ?? 0))
                let subNeedsWrap: Bool = {
                    guard let subtitle, !subtitle.isEmpty else { return false }
                    let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                    return w > textW - 2
                }()
                let rowH: CGFloat = subNeedsWrap ? 104 : 88
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let lbl = NSTextField(labelWithString: title)
                    lbl.font = DesignTokens.fontBody(13)
                    lbl.textColor = theme.inkPrimary
                    lbl.frame = NSRect(x: padX, y: 10, width: titleW, height: 17)
                    rowView.addSubview(lbl)

                    if let badge {
                        badge.view.frame = NSRect(
                            x: width - padX - badge.width,
                            y: 9,
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    field.frame = NSRect(x: padX, y: 32, width: textW, height: 28)
                    rowView.addSubview(field)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)

                    if let subtitle, !subtitle.isEmpty {
                        let sub = subNeedsWrap ? NSTextField(wrappingLabelWithString: subtitle) : NSTextField(labelWithString: subtitle)
                        sub.font = DesignTokens.fontSmall(11)
                        sub.textColor = theme.inkTertiary
                        sub.lineBreakMode = subNeedsWrap ? .byWordWrapping : .byTruncatingTail
                        if subNeedsWrap {
                            sub.maximumNumberOfLines = 2
                            sub.cell?.wraps = true
                            sub.preferredMaxLayoutWidth = textW
                        }
                        sub.frame = NSRect(x: padX, y: 65, width: textW, height: subNeedsWrap ? 34 : 15)
                        rowView.addSubview(sub)
                    }
                }
            } else {
                let rowH: CGFloat = 42
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let lbl = NSTextField.gotooOpticallyCenteredLabel(title, font: DesignTokens.fontBody(12.5))
                    lbl.textColor = theme.inkPrimary
                    lbl.frame = NSRect(x: padX, y: 0, width: 156, height: rowH)
                    rowView.addSubview(lbl)

                    field.frame = NSRect(x: 176, y: 7, width: width - 176 - padX, height: 28)
                    rowView.addSubview(field)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)
                }
            }

        case .action(let title, let subtitle, let buttons, let badgeText):
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            var usedBtnW: CGFloat = 0
            for btn in buttons {
                let btnW = max(68, btn.intrinsicContentSize.width + 4)
                usedBtnW += btnW + 8
            }
            if let badge {
                usedBtnW += badge.width + 8
            }
            let textW = max(120, width - padX * 2 - usedBtnW)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 72 : (hasSub ? 58 : 42)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(68, sz.width + 4)
                    let btnH = max(26, sz.height)
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: floor((rowH - btnH) / 2), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                if let badge {
                    rightEdge -= badge.width
                    badge.view.frame = NSRect(
                        x: rightEdge,
                        y: floor((rowH - badge.view.frame.height) / 2),
                        width: badge.width,
                        height: badge.view.frame.height
                    )
                    rowView.addSubview(badge.view)
                    rightEdge -= 8
                }
                addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    in: rowView,
                    x: padX,
                    rowH: rowH,
                    textW: max(120, rightEdge - padX),
                    wrapSubtitle: subNeedsWrap,
                    theme: theme
                )
            }

        case .statusAction(let title, let statusLabel, let buttons):
            var usedBtnW: CGFloat = 0
            for btn in buttons {
                let btnW = max(64, btn.intrinsicContentSize.width + 4)
                usedBtnW += btnW + 8
            }
            let textWApprox = max(100, width - padX * 2 - usedBtnW)
            let statusText = statusLabel.stringValue
            let statusW = ceil((statusText as NSString).size(withAttributes: [.font: statusLabel.font ?? DesignTokens.fontSmall(11)]).width)
            let statusNeedsWrap = !statusText.isEmpty && statusW > textWApprox - 2
            let rowH: CGFloat = statusNeedsWrap ? 64 : 54
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(64, sz.width + 4)
                    let btnH = max(26, sz.height)
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: floor((rowH - btnH) / 2), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                let textW = max(100, rightEdge - padX)
                let titleLbl = NSTextField(labelWithString: title)
                titleLbl.font = DesignTokens.fontBody(13)
                titleLbl.textColor = theme.inkPrimary
                titleLbl.lineBreakMode = .byTruncatingTail
                titleLbl.frame = NSRect(x: padX, y: 9, width: textW, height: 17)
                rowView.addSubview(titleLbl)

                statusLabel.lineBreakMode = statusNeedsWrap ? .byWordWrapping : .byTruncatingTail
                statusLabel.maximumNumberOfLines = statusNeedsWrap ? 2 : 1
                statusLabel.frame = NSRect(x: padX, y: 29, width: textW, height: statusNeedsWrap ? 28 : 15)
                rowView.addSubview(statusLabel)
            }

        case .info(let title, let subtitle, let valueText):
            let valLbl = NSTextField.gotooOpticallyCenteredLabel(
                valueText,
                font: DesignTokens.fontSmall(11.5),
                alignment: .right
            )
            valLbl.textColor = theme.inkTertiary
            let valW = max(36, ceil(valLbl.intrinsicContentSize.width) + 4)
            let textW = max(120, width - padX * 2 - valW - 14)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 64 : (hasSub ? 52 : 38)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                valLbl.frame = NSRect(x: width - padX - valW, y: 0, width: valW, height: rowH)
                rowView.addSubview(valLbl)
                addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, wrapSubtitle: subNeedsWrap, theme: theme)
            }

        case .customView(let height, let build):
            return layoutFlippedRow(in: container, y: y, width: width, height: height) { rowView in
                build(rowView, width, theme)
            }
        }
    }

    private func populateManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        swatchHex: String?,
        deleteKey: String,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.frame = NSRect(x: width - 14 - 24 - 10 - 36, y: floor((height - 20) / 2), width: 36, height: 20)
        rowView.addSubview(sw)

        let delBtn = GotooPillButton(title: "", symbol: "trash", style: .ghost, compactIconOnly: true, tooltip: "移除")
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - 24, y: floor((height - 24) / 2), width: 24, height: 24)
        delBtn.identifier = NSUserInterfaceItemIdentifier(deleteKey)
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        var textX: CGFloat = 14
        if let hex = swatchHex, let col = LocationColorPalette.nsColor(fromHex: hex) {
            let dot = BackgroundView(frame: NSRect(x: 14, y: floor((height - 10) / 2), width: 10, height: 10))
            dot.backgroundColor = col
            dot.cornerRadius = DesignTokens.radiusControl
            rowView.addSubview(dot)
            textX = 32
        }
        let textW = max(100, sw.frame.minX - textX - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: textX, rowH: height, textW: textW, theme: theme)
    }

    private func layoutFlippedRow(
        in container: NSView,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        populate: (NSView) -> Void
    ) -> CGFloat {
        let rowView = FlippedView(frame: NSRect(x: 0, y: y, width: width, height: height))
        populate(rowView)
        container.addSubview(rowView)
        return height
    }

    private func makeFontPickerRow(
        mode: FontPickerMode,
        selectedFamily: String,
        title: String,
        subtitle: String,
        subtitleHighlightedWarning: Bool,
        onSelect: @escaping (String) -> Void
    ) -> SettingRow {
        let picker = GotooFontPickerButton(mode: mode, selectedFamily: selectedFamily)
        picker.onSelectFont = onSelect
        fontPickerButtons.append(picker)

        let resetBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetBtn.controlSize = .small
        resetBtn.isEnabled = !selectedFamily.isEmpty
        resetBtn.toolTip = "恢复为系统默认字体"
        resetBtn.target = self
        resetBtn.action = (mode == .ui) ? #selector(resetUIFontClicked) : #selector(resetTerminalFontClicked)

        return .customView(height: 54) { [weak self] rowView, rowW, t in
            let padX: CGFloat = 14
            let resetW: CGFloat = 68
            let pickerW: CGFloat = min(204, max(140, floor(rowW * 0.34)))
            let controlsW = pickerW + 8 + resetW
            let textW = max(120, rowW - padX * 2 - controlsW - 12)

            resetBtn.frame = NSRect(x: rowW - padX - resetW, y: 14, width: resetW, height: 26)
            picker.frame = NSRect(x: rowW - padX - resetW - 8 - pickerW, y: 14, width: pickerW, height: 26)
            rowView.addSubview(picker)
            rowView.addSubview(resetBtn)

            self?.addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: 54, textW: textW, theme: t)
            if subtitleHighlightedWarning,
                let subLbl = rowView.subviews.compactMap({ $0 as? NSTextField }).last
            {
                subLbl.textColor = t.warning
            }
        }
    }

    private func makeFontPreviewRow(
        mode: FontPickerMode,
        familyName: String,
        fontSize: CGFloat
    ) -> SettingRow {
        .customView(height: 44) { rowView, rowW, _ in
            let padX: CGFloat = 14
            let previewStrip = GotooFontPreviewStripView(
                mode: mode,
                familyName: familyName,
                fontSize: fontSize,
                frame: NSRect(x: padX, y: 6, width: rowW - padX * 2, height: 32)
            )
            rowView.addSubview(previewStrip)
        }
    }

    @objc private func resetUIFontClicked() {
        AppState.shared.applyUIFontFamily("")
        applyTheme()
    }

    @objc private func resetTerminalFontClicked() {
        AppState.shared.applyTerminalFontFamily("")
        showPage(selectedPage, preserveScroll: true)
    }

    @discardableResult
    private func addRowLabelsFlipped(
        title: String,
        subtitle: String?,
        in rowView: NSView,
        x: CGFloat,
        rowH: CGFloat,
        textW: CGFloat,
        wrapSubtitle: Bool = false,
        theme: ResolvedTheme
    ) -> NSTextField {
        if let subtitle, !subtitle.isEmpty {
            let s = DesignTokens.activeTextScale
            let titleH = max(17, ceil(17 * s))
            let subH = wrapSubtitle ? max(36, ceil(36 * s)) : max(15, ceil(15 * s))
            let gap: CGFloat = 2
            let blockH = titleH + gap + subH
            let topY: CGFloat = wrapSubtitle ? 7 : max(1, floor((rowH - blockH) / 2))
            let titleLbl = NSTextField(labelWithString: title)
            titleLbl.font = DesignTokens.fontBody(13)
            titleLbl.textColor = theme.inkPrimary
            titleLbl.lineBreakMode = .byTruncatingTail
            titleLbl.frame = NSRect(x: x, y: topY, width: textW, height: titleH)
            rowView.addSubview(titleLbl)

            let subLbl = wrapSubtitle ? NSTextField(wrappingLabelWithString: subtitle) : NSTextField(labelWithString: subtitle)
            subLbl.font = DesignTokens.fontSmall(11)
            subLbl.textColor = theme.inkTertiary
            subLbl.lineBreakMode = wrapSubtitle ? .byWordWrapping : .byTruncatingTail
            if wrapSubtitle {
                subLbl.maximumNumberOfLines = 2
                subLbl.usesSingleLineMode = false
                subLbl.cell?.wraps = true
                subLbl.preferredMaxLayoutWidth = textW
            }
            subLbl.frame = NSRect(x: x, y: topY + titleH + gap, width: textW, height: subH)
            rowView.addSubview(subLbl)
            return titleLbl
        } else {
            let titleLbl = NSTextField.gotooOpticallyCenteredLabel(
                title,
                font: DesignTokens.fontBody(13),
                lineBreakMode: .byTruncatingTail
            )
            titleLbl.textColor = theme.inkPrimary
            titleLbl.frame = NSRect(x: x, y: 0, width: textW, height: rowH)
            rowView.addSubview(titleLbl)
            return titleLbl
        }
    }

    // MARK: - 快捷键与异步回调处理

    private func refreshShortcutsFilter() {
        let custom = AppState.shared.settings.customShortcuts
        let q = shortcutSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredShortcuts = ShortcutRegistry.allDescriptors.filter { desc in
            if q.isEmpty { return true }
            let cur = ShortcutRegistry.effectiveBinding(for: desc.action, custom: custom).displayString
            return desc.title.localizedCaseInsensitiveContains(q)
                || desc.category.localizedCaseInsensitiveContains(q)
                || cur.localizedCaseInsensitiveContains(q)
        }
        var rebuilt: [ShortcutDisplayRow] = []
        var lastCategory: String?
        for (idx, desc) in filteredShortcuts.enumerated() {
            if desc.category != lastCategory {
                rebuilt.append(.section(desc.category))
                lastCategory = desc.category
            }
            rebuilt.append(.item(descriptor: desc, filteredIndex: idx))
        }
        shortcutDisplayRows = rebuilt
        shortcutsTable.reloadData()
        shortcutsBottomFade.refreshVisibility()
    }

    private static func providerDisplayLabel(for pref: AIProviderPreference) -> String {
        switch pref {
        case .auto: return "自动路由（Apple → 本地 → 规则）"
        case .appleOnDevice: return "Apple 端侧模型 (macOS 26+)"
        case .localOpenAICompatible: return "本地 Ollama / MLX"
        case .cloudBYOK: return "自定义云端模型"
        }
    }

    internal static func sanitizedAIProviderPreference(_ pref: AIProviderPreference, for mode: AIPrivacyMode) -> AIProviderPreference {
        if mode == .strictLocal && pref == .cloudBYOK {
            return .auto
        }
        return pref
    }

    private func stopShortcutRecording() {
        if let mon = shortcutMonitor {
            NSEvent.removeMonitor(mon)
            shortcutMonitor = nil
        }
        recordingAction = nil
    }

    public func windowDidResize(_ notification: Notification) {
        layoutSidebarArea()
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }
        if selectedPage != .shortcuts {
            let docW = detailContainer.bounds.width
            bodyDoc.frame = NSRect(x: 0, y: 0, width: docW, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
            bodyBottomFade.refreshVisibility()
        } else {
            let contentW = max(200, shortcutsScroll.contentSize.width)
            if let col = shortcutsTable.tableColumns.first {
                col.width = contentW
            }
            shortcutsTable.frame.size.width = contentW
            shortcutsBottomFade.refreshVisibility()
        }
    }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard selectedPage == .general, !isUpdatingDefaultFileManager else { return }
        let latest = defaultFileManagerService.currentStatus()
        if latest != lastRenderedDefaultFileManagerStatus {
            showPage(.general, preserveScroll: true)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        fontPickerButtons.forEach { $0.closePopover() }
        stopShortcutRecording()
        pendingConflict = nil
    }

    public override func cancelOperation(_ sender: Any?) {
        if !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settingsSearchField.stringValue = ""
            applySettingsSearch("")
            return
        }
        close()
    }

    private func saveCloudAPIKey() {
        guard let cloudKeyField else { return }
        let key = cloudKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            KeychainHelper.deletePassword(account: "gotoo-ai-cloud-key")
        } else {
            KeychainHelper.savePassword(key, account: "gotoo-ai-cloud-key")
        }
    }

    private func commitAIServerFields(validateOnEndEditing: Bool = false) {
        var rejectedStrictLocalURL: String?
        var warnedNonHTTPSHybridURL = false
        var preservedOllamaURL: String?

        AppState.shared.updateSettings { s in
            if let ollamaURLField {
                let candidate = ollamaURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.ai.privacyMode == .strictLocal && !PrivacyGuard.isLoopbackEndpoint(candidate) {
                    rejectedStrictLocalURL = candidate
                    preservedOllamaURL = s.ai.ollamaBaseURL
                } else {
                    s.ai.ollamaBaseURL = candidate
                    if s.ai.privacyMode == .hybridOptIn,
                        !candidate.isEmpty,
                        !PrivacyGuard.isLoopbackEndpoint(candidate),
                        URLComponents(string: candidate)?.scheme?.lowercased() != "https"
                    {
                        warnedNonHTTPSHybridURL = true
                    }
                }
            }
            if let ollamaModelField {
                s.ai.ollamaModel = ollamaModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudURLField {
                s.ai.cloudBaseURL = cloudURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudModelField {
                s.ai.cloudModel = cloudModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if validateOnEndEditing {
            if rejectedStrictLocalURL != nil {
                if let preservedOllamaURL {
                    ollamaURLField?.stringValue = preservedOllamaURL
                }
                AppState.shared.setStatus("仅限本地模式仅允许回环地址 (localhost / 127.0.0.1 / ::1)，已保留原设置", severity: .error)
            } else if warnedNonHTTPSHybridURL {
                AppState.shared.setStatus("非回环模型端点在混合模式下必须使用 HTTPS 加密连接", severity: .error)
            }
        }
    }

    private func scheduleCommitHiddenPatterns() {
        hiddenPatternsDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitHiddenPatterns()
        }
        hiddenPatternsDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func scheduleCommitSSHDefaultUsername() {
        sshDefaultUsernameDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitSSHDefaultUsername()
        }
        sshDefaultUsernameDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitSSHDefaultUsername() {
        guard let sshDefaultUsernameField else { return }
        let clean = sshDefaultUsernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.sshDefaultUsername = clean }
    }

    @objc private func clearTerminalMemoryClicked() {
        TerminalCommandMemoryStore.shared.clearAll()
        AppState.shared.setStatus("已清空本地终端命令记忆", severity: .info)
        showPage(.terminal, preserveScroll: true)
    }

    @objc private func refreshTailscaleClicked() {
        AppState.shared.refreshTailscaleAndSSHAsync(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.refreshServiceStatusCard()
            if self.selectedPage == .remoteHosts || self.selectedPage == .serviceHub {
                self.showPage(self.selectedPage, preserveScroll: true)
            }
        }
    }

    @objc private func openTailscaleCategoryClicked() {
        showPage(.remoteHosts)
    }

    @objc private func openAIPageFromHubClicked() {
        showPage(.ai)
    }

    @objc private func openPluginsPageFromHubClicked() {
        showPage(.plugins)
    }

    @objc private func openPluginsDeveloperPageClicked() {
        showPage(.developer)
    }

    @objc private func reloadPluginsClicked() {
        PluginManager.shared.reloadAll()
        refreshServiceStatusCard()
        let count = PluginManager.shared.enabledPlugins.count
        AppState.shared.setStatus("已重载插件（当前已启用 \(count) 个）", severity: .info)
        if selectedPage == .serviceHub || selectedPage == .plugins || selectedPage == .developer {
            showPage(selectedPage, preserveScroll: true)
        }
    }

    @objc private func installLocalPluginClicked() {
        let panel = NSOpenPanel()
        panel.title = "安装本地插件（选择插件目录或 .zip 归档）"
        panel.prompt = "安装"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch PluginManager.shared.installPlugin(from: url) {
        case .success(let res):
            AppState.shared.notifyPluginSettingsChanged()
            refreshServiceStatusCard()
            AppState.shared.setStatus("已安装插件 \(res.pluginID) v\(res.version)", severity: .success)
            showPage(.plugins, preserveScroll: true)
        case .failure(let err):
            AppState.shared.setStatus(err.localizedDescription, severity: .error)
            showPage(.plugins, preserveScroll: true)
        }
    }

    @objc private func openRightPanelPluginFromPrefsClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("pluginopen:") else { return }
        let pluginID = String(raw.dropFirst("pluginopen:".count))
        onOpenRightPanelPlugin?(pluginID)
    }

    @objc private func uninstallPluginClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("pluginuninstall:") else { return }
        let pluginID = String(raw.dropFirst("pluginuninstall:".count))
        switch PluginManager.shared.uninstallPlugin(id: pluginID) {
        case .success:
            AppState.shared.notifyPluginSettingsChanged()
            refreshServiceStatusCard()
            AppState.shared.setStatus("已卸载插件：\(pluginID)", severity: .info)
            showPage(.plugins, preserveScroll: true)
        case .failure(let err):
            AppState.shared.setStatus(err.localizedDescription, severity: .error)
        }
    }

    private func scheduleCommitPluginRegistryURL() {
        pluginRegistryURLDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.commitPluginRegistryURL()
        }
        pluginRegistryURLDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(320), execute: work)
    }

    private func commitPluginRegistryURL() {
        guard let pluginRegistryURLField else { return }
        let raw = pluginRegistryURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = raw.isEmpty ? PluginSystemSettings.defaultRegistryURL : raw
        guard AppState.shared.settings.pluginSystem.registryURL != resolved else { return }
        AppState.shared.updateSettings { $0.pluginSystem.registryURL = resolved }
        AppState.shared.notifyPluginSettingsChanged()
    }

    @objc private func resetPluginRegistryURLClicked() {
        pluginRegistryURLDebounce?.cancel()
        let official = PluginSystemSettings.defaultRegistryURL
        AppState.shared.updateSettings { $0.pluginSystem.registryURL = official }
        pluginRegistryURLField?.stringValue = official
        AppState.shared.notifyPluginSettingsChanged()
        AppState.shared.setStatus("已恢复 Gotoo 官方插件社区源", severity: .info)
    }

    @objc private func addLocalDevPluginDirClicked() {
        let panel = NSOpenPanel()
        panel.title = "选择本地未打包插件目录"
        panel.prompt = "挂载"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map(\.path)
        guard !paths.isEmpty else { return }
        AppState.shared.updateSettings { $0.pluginSystem.addLocalDevPluginPaths(paths) }
        PluginManager.shared.reloadAll()
        AppState.shared.notifyPluginSettingsChanged()
        refreshServiceStatusCard()
        showPage(.developer, preserveScroll: true)
    }

    @objc private func removeLocalDevPluginDirClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("devpluginremove:") else { return }
        let targetPath = String(raw.dropFirst("devpluginremove:".count))
        AppState.shared.updateSettings { $0.pluginSystem.removeLocalDevPluginPath(targetPath) }
        PluginManager.shared.reloadAll()
        AppState.shared.notifyPluginSettingsChanged()
        refreshServiceStatusCard()
        showPage(.developer, preserveScroll: true)
    }

    @objc private func revealLocalDevPluginDirClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("devpluginreveal:") else { return }
        let targetPath = String(raw.dropFirst("devpluginreveal:".count))
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: targetPath)])
    }

    @objc private func openSupportSubdirClicked(_ sender: NSButton) {
        let fm = FileManager.default
        let rawID = sender.identifier?.rawValue ?? "datadir:support"
        let target: URL
        switch rawID {
        case "datadir:index":
            target = SQLiteDatabase.defaultDatabaseURL.deletingLastPathComponent()
        case "datadir:pending":
            target = MCPServerBridge.defaultPendingPlansDirectory
        case "datadir:plugins":
            target = SettingsStore.defaultPluginsDirectory
        case "datadir:plugindata":
            target = SettingsStore.defaultPluginDataDirectory
        default:
            target = SettingsStore.defaultDirectory
        }
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    @objc private func exportDiagnosticsClicked() {
        let panel = NSSavePanel()
        panel.title = "导出 Gotoo 诊断信息"
        panel.nameFieldStringValue = DiagnosticsService.defaultExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            try DiagnosticsService.exportDiagnosticsBundle(
                settings: AppState.shared.settings,
                to: destinationURL
            )
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            AppState.shared.setStatus("已导出诊断信息：\(destinationURL.lastPathComponent)", severity: .success)
        } catch {
            DiagnosticsService.diagnosticsLogger.error(
                "Preferences diagnostics export failed: \(error.localizedDescription, privacy: .public)"
            )
            AppState.shared.setStatus("导出诊断信息失败：\(error.localizedDescription)", severity: .error)
        }
    }

    @objc private func openPluginArchSpecClicked() {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let bundleSpec = Bundle.main.url(forResource: "plugin-architecture-spec", withExtension: "md") {
            candidates.append(bundleSpec)
        }
        let repoRootFromFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(repoRootFromFile.appendingPathComponent("docs/plugin-architecture-spec.md"))
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("docs/plugin-architecture-spec.md"))

        if let existing = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.open(existing)
        } else {
            AppState.shared.setStatus("规范文档位于源码仓库 docs/plugin-architecture-spec.md", severity: .info)
        }
    }

    @objc private func openTailscaleLoginURLClicked() {
        let status = AppState.shared.tailscaleStatus
        guard let raw = status.authURL, !raw.isEmpty else { return }
        let allowedControlURL: String? =
            status.source == .embedded
            ? (status.controlURL ?? AppState.shared.settings.tailscaleEmbeddedControlURL)
            : nil
        guard let url = TailscaleService.validatedAuthURL(raw, allowedControlURL: allowedControlURL) else {
            AppState.shared.setStatus("已拦截不安全的 Tailscale 登录链接", severity: .error)
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyTailscaleAuthURLClicked() {
        guard let raw = AppState.shared.tailscaleStatus.authURL, !raw.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw, forType: .string)
        AppState.shared.setStatus("已复制 Tailscale 登录链接", severity: .info)
    }

    @objc private func requestEmbeddedLoginClicked() {
        AppState.shared.requestEmbeddedTailscaleLogin()
    }

    @objc private func openTailscaleAdminMachinesClicked() {
        if let url = URL(string: "https://login.tailscale.com/admin/machines") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyTailscaleSelfAddressClicked() {
        guard let addr = AppState.shared.tailscaleStatus.selfNode?.preferredConnectHost, !addr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(addr, forType: .string)
        AppState.shared.setStatus("已复制本机 Tailscale 地址：\(addr)", severity: .info)
    }

    @objc private func logoutEmbeddedTailscaleClicked() {
        AppState.shared.logoutEmbeddedTailscale()
        showPage(.remoteHosts, preserveScroll: true)
    }

    @objc private func retryTailscaleClicked() {
        if AppState.shared.settings.tailscaleEmbeddedEnabled && AppState.shared.settings.tailscaleConnectionMode != .systemApp {
            AppState.shared.enableEmbeddedTailscale(authKey: nil)
        } else {
            AppState.shared.refreshTailscaleAndSSHAsync(force: true)
        }
    }

    @objc private func copyTailscaleErrorClicked() {
        let msg = AppState.shared.tailscaleStatus.state.statusDescription
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(msg, forType: .string)
        AppState.shared.setStatus("已复制错误信息", severity: .info)
    }

    @objc private func openSystemTailscaleAppClicked() {
        _ = TailscaleService.openTailscaleApp()
    }

    private func commitEmbeddedHostnameOnly() {
        guard let tsHostnameField else { return }
        let clean = tsHostnameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedHostname = clean }
    }

    @objc private func renameEmbeddedTailscaleClicked() {
        guard let tsHostnameField else { return }
        let raw = tsHostnameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetName = raw.isEmpty ? TailscaleService.defaultEmbeddedHostname() : raw
        if AppState.shared.tailscaleStatus.source == .embedded && AppState.shared.tailscaleStatus.state.isRunning {
            AppState.shared.renameEmbeddedTailscale(hostname: targetName)
        } else {
            switch TailscaleService.validateDNSLabel(targetName) {
            case .success(let valid):
                AppState.shared.updateSettings { $0.tailscaleEmbeddedHostname = valid }
                AppState.shared.setStatus("已保存 Tailscale 主机名：\(valid)", severity: .success)
            case .failure(let err):
                AppState.shared.setStatus(err.message, severity: .error)
            }
        }
    }

    private func scheduleCommitEmbeddedControlURL() {
        tsControlURLDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitEmbeddedControlURL()
        }
        tsControlURLDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitEmbeddedControlURL() {
        guard let tsControlURLField else { return }
        let clean = tsControlURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedControlURL = clean }
    }

    private func scheduleCommitEmbeddedTags() {
        tsTagsDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitEmbeddedTags()
        }
        tsTagsDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitEmbeddedTags() {
        guard let tsTagsField else { return }
        let clean = tsTagsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedTags = clean }
    }

    private func scheduleCommitCustomTailscaleCLI() {
        tsCustomCLIDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitCustomTailscaleCLI()
        }
        tsCustomCLIDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitCustomTailscaleCLI() {
        guard let tsCustomCLIField else { return }
        let clean = tsCustomCLIField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.customTailscaleCLIPath = clean }
    }

    @objc private func enrollEmbeddedWithAuthKeyClicked() {
        commitEmbeddedHostnameOnly()
        commitEmbeddedControlURL()
        commitEmbeddedTags()
        let key = tsAuthKeyField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            AppState.shared.setStatus("请先输入一次性 Tailscale Auth Key", severity: .error)
            return
        }
        tsAuthKeyField?.stringValue = ""
        AppState.shared.enableEmbeddedTailscale(authKey: key)
    }

    @objc private func openSSHQuickConnectClicked() {
        if let onOpenSSHQuickConnect {
            onOpenSSHQuickConnect()
        } else {
            let ctrl = SSHQuickConnectWindowController()
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    private func commitHiddenPatterns() {
        guard let hiddenPatternsField else { return }
        let parsed = hiddenPatternsField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.customHiddenPatterns = parsed }
        AppState.shared.applyDensity(AppState.shared.settings.density)
    }

    private func scheduleCommitCustomTerminalCommand() {
        customTerminalCommandDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitCustomTerminalCommand()
        }
        customTerminalCommandDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitCustomTerminalCommand() {
        guard let customTerminalCommandField else { return }
        let cmd = customTerminalCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.customTerminalCommand = cmd }
        AppState.shared.notifyTerminalSettingsChanged()
    }

    @objc private func setAsDefaultFileManagerClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = "正在更新系统默认文件管理设置…"
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.setGotooAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: "已将 Gotoo 设为默认文件管理 App（部分已运行应用重启后生效）"
            )
        }
    }

    @objc private func restoreFinderDefaultClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = "正在恢复系统默认文件管理设置…"
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.restoreFinderAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: "已恢复访达 (Finder) 为默认文件管理 App"
            )
        }
    }

    private func finishDefaultFileManagerUpdate(result: DefaultFileManagerChangeResult, successStatus: String) {
        isUpdatingDefaultFileManager = false
        if result.succeeded {
            AppState.shared.setStatus(successStatus, severity: .success)
        } else if let warning = result.warningMessage {
            AppState.shared.setStatus(warning, severity: .info)
        } else if let error = result.errorMessage {
            AppState.shared.setStatus(error, severity: .error)
        }

        if selectedPage == .general {
            showPage(.general)
            let theme = AppState.shared.resolvedTheme
            if let warning = result.warningMessage {
                defaultFileManagerStatusLabel?.stringValue = warning
                defaultFileManagerStatusLabel?.textColor = theme.warning
            } else if let error = result.errorMessage {
                defaultFileManagerStatusLabel?.stringValue = error
                defaultFileManagerStatusLabel?.textColor = theme.danger
            }
        }
    }

    @objc private func browseCustomEditorClicked() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义编辑器应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            AppState.shared.updateSettings { $0.customEditorApp = url.path }
            AppState.shared.setStatus(
                "已将默认编辑器设为「\(QuickLaunchService.displayNameForApp(at: url.path))」",
                severity: .success
            )
        }
        showPage(.general, preserveScroll: true)
    }

    @objc private func browseCustomTerminalClicked() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义终端应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AppState.shared.updateSettings { $0.customTerminalApp = url.path }
        AppState.shared.notifyTerminalSettingsChanged()
        showPage(.terminal, preserveScroll: true)
    }

    @objc private func addAutoStashDirectoryClicked() {
        let panel = NSOpenPanel()
        panel.title = "新增自动收入监控目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = AutoStashService.defaultWatchDirectory
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let paths = panel.urls.map { $0.standardizedFileURL.path }
        AppState.shared.updateSettings { $0.addAutoStashDirectories(paths) }
        showPage(.general, preserveScroll: true)
    }

    @objc private func resetAutoStashDirectoriesClicked() {
        AppState.shared.updateSettings { $0.autoStashDirectories = [] }
        showPage(.general, preserveScroll: true)
    }

    private func scheduleCommitAIIgnorePatterns() {
        aiIgnoreDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitAIIgnorePatterns()
        }
        aiIgnoreDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitAIIgnorePatterns() {
        guard let customIgnoreField else { return }
        let parsed = customIgnoreField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.ai.customIgnorePatterns = parsed }
    }

    private func refreshIndexCountAsync() {
        Task { @MainActor [weak self] in
            let count = await AppState.shared.aiCoordinator.indexedDocumentCount()
            let text = "当前已索引 \(count) 个本地文件（支持全文、语义与图片内容检索）"
            let col = AppState.shared.resolvedTheme.inkSecondary
            self?.indexStatusLabel?.stringValue = text
            self?.indexStatusLabel?.textColor = col
            self?.serviceHubIndexStatusLabel?.stringValue = text
            self?.serviceHubIndexStatusLabel?.textColor = col
        }
    }

    private func probeEnginesAsync() {
        engineProbeGeneration &+= 1
        let gen = engineProbeGeneration
        probeEnginesBtn?.isEnabled = false
        let theme = AppState.shared.resolvedTheme
        let aiSettings = AppState.shared.settings.ai
        engineStatusLabel?.stringValue =
            aiSettings.privacyMode == .hybridOptIn
            ? "正在探测端侧、本地模型与云端 BYOK 接口连通性…"
            : "正在探测端侧模型与本地服务连通性…"
        engineStatusLabel?.textColor = theme.inkSecondary
        let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
        Task { @MainActor [weak self] in
            let status = await AppState.shared.aiCoordinator.probeEngineStatus(settings: aiSettings, cloudAPIKey: cloudKey)
            guard let self, self.engineProbeGeneration == gen else { return }
            self.probeEnginesBtn?.isEnabled = true
            self.engineStatusLabel?.stringValue = status
            self.engineStatusLabel?.textColor = AppState.shared.resolvedTheme.inkPrimary
        }
    }

    @objc private func probeEnginesClicked(_ sender: NSButton) {
        probeEnginesAsync()
    }

    @objc private func rebuildIndexClicked() {
        let text = "正在更新本地文件索引，完成后自动刷新统计…"
        let col = AppState.shared.resolvedTheme.accent
        indexStatusLabel?.stringValue = text
        indexStatusLabel?.textColor = col
        serviceHubIndexStatusLabel?.stringValue = text
        serviceHubIndexStatusLabel?.textColor = col
        if let onRebuildSemanticIndex {
            onRebuildSemanticIndex()
        } else {
            let root = AppState.shared.activePane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            AppState.shared.aiCoordinator.scheduleBackgroundIndex(for: root, settings: AppState.shared.settings.ai, force: true)
        }
    }

    @objc private func clearIndexClicked() {
        Task { @MainActor [weak self] in
            let ok = await AppState.shared.aiCoordinator.clearSemanticIndex()
            let theme = AppState.shared.resolvedTheme
            if ok {
                self?.indexStatusLabel?.stringValue = "本地语义索引已清空（共 0 个文件）"
                self?.indexStatusLabel?.textColor = theme.success
            } else {
                self?.indexStatusLabel?.stringValue = "索引库当前未初始化或清空失败"
                self?.indexStatusLabel?.textColor = theme.warning
            }
        }
    }

    @objc private func openCloudDriveManagerClicked() {
        if let onOpenCloudDriveManager {
            onOpenCloudDriveManager()
        } else {
            let ctrl = CloudDriveWindowController()
            ctrl.onAccountSaved = { [weak self] _ in
                guard let self else { return }
                self.showPage(self.selectedPage)
            }
            cloudDriveFallbackWindow = ctrl
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func openConnectServerClicked() {
        if let onOpenConnectServer {
            onOpenConnectServer()
        } else {
            let ctrl = ConnectServerWindowController()
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func clearRecentLocationsClicked() {
        AppState.shared.updateSettings { $0.recentLocations.removeAll() }
        AppState.shared.rebuildSidebarNodes()
        showPage(.locations)
    }

    @objc private func clearFolderSortPreferencesClicked() {
        AppState.shared.updateSettings { $0.folderSortPreferences.removeAll() }
        AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
        showPage(.interface)
    }

    @objc private func resetTextScaleClicked() {
        AppState.shared.resetTextScale()
    }

    @objc private func addColorRuleClicked() {
        let raw = newColorRuleExtField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exts = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        guard !exts.isEmpty else { return }
        let paletteIdx = AppState.shared.settings.fileColorRules.count % LocationColorPalette.options.count
        let chosen = LocationColorPalette.options[paletteIdx]
        let rule = FileColorRule(
            name: "自定义：.\(exts.joined(separator: "/."))",
            isEnabled: true,
            target: .filesOnly,
            extensions: exts,
            textColorHex: chosen.hex,
            backgroundColorHex: chosen.hex
        )
        AppState.shared.updateSettings {
            $0.fileColoringEnabled = true
            $0.fileColorRules.append(rule)
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showPage(.themes)
    }

    @objc private func resetColorRulesClicked() {
        AppState.shared.updateSettings {
            $0.fileColorRules = FileColoringService.defaultPresetRules
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showPage(.themes)
    }

    @objc private func addTemplateClicked() {
        let pat = newTemplatePatternField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pat.isEmpty else { return }
        let ext = (pat as NSString).pathExtension.lowercased()
        let tpl = NewFileTemplate(
            name: pat,
            fileNamePattern: pat,
            defaultContent: ext == "md" ? "# \(pat)\n\n" : "",
            makeExecutable: ext == "sh"
        )
        AppState.shared.updateSettings { $0.newFileTemplates.append(tpl) }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func resetTemplatesClicked() {
        AppState.shared.updateSettings { $0.newFileTemplates = NewFileTemplate.builtInDefaults }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func addQuickLaunchClicked() {
        let name = newQuickLaunchNameField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = newQuickLaunchTargetField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, !target.isEmpty else { return }
        let sym = (newQuickLaunchKind == .application) ? "app.badge" : "terminal.fill"
        let item = QuickLaunchItem(name: name, kind: newQuickLaunchKind, target: target, symbolName: sym)
        AppState.shared.updateSettings { $0.quickLaunchItems.append(item) }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func deleteManageItemClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        if raw.hasPrefix("color:"), let id = UUID(uuidString: String(raw.dropFirst("color:".count))) {
            AppState.shared.updateSettings { $0.fileColorRules.removeAll { $0.id == id } }
            AppState.shared.applyDensity(AppState.shared.settings.density)
            showPage(.themes, preserveScroll: true)
        } else if raw.hasPrefix("tpl:"), let id = UUID(uuidString: String(raw.dropFirst("tpl:".count))) {
            AppState.shared.updateSettings { $0.newFileTemplates.removeAll { $0.id == id } }
            showPage(.locations, preserveScroll: true)
        } else if raw.hasPrefix("ql:"), let id = UUID(uuidString: String(raw.dropFirst("ql:".count))) {
            AppState.shared.updateSettings { $0.quickLaunchItems.removeAll { $0.id == id } }
            showPage(.locations, preserveScroll: true)
        } else if raw.hasPrefix("autostash:") {
            let path = String(raw.dropFirst("autostash:".count))
            AppState.shared.updateSettings { $0.removeAutoStashDirectory(path) }
            showPage(.general, preserveScroll: true)
        }
    }

    @objc private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Gotoo-Settings-Backup.json"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        switch SettingsStore.exportJSON(AppState.shared.settings, to: dest) {
        case .success: AppState.shared.setStatus("已导出配置备份：\(dest.lastPathComponent)", severity: .success)
        case .failure(let err): AppState.shared.setStatus(err.message, severity: .error)
        }
    }

    @objc private func importSettings() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let src = panel.url else { return }
        switch SettingsStore.importJSONWithReport(from: src) {
        case .success(let report):
            let restored = report.settings
            let strippedFields = report.strippedFields
            let sensitiveItems = SettingsStore.sensitiveImportDescriptions(for: restored)
            if !sensitiveItems.isEmpty {
                var message =
                    "该备份文件包含以下可能影响隐私或命令执行的配置项，请确认来源可信后再应用：\n\n• "
                    + sensitiveItems.joined(separator: "\n• ")
                if !strippedFields.isEmpty {
                    message += "\n\n以下本机路径或不安全选项已在导入时自动重置：\n• " + strippedFields.joined(separator: "\n• ")
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let confirmed = await WindowSheetCoordinator.confirm(
                        in: self.window,
                        title: "确认导入包含网络端点或命令的配置？",
                        message: message,
                        confirmTitle: "确认导入",
                        cancelTitle: "取消",
                        style: .warning
                    )
                    guard confirmed else {
                        AppState.shared.setStatus("已取消导入配置", severity: .info)
                        return
                    }
                    self.applyRestoredSettings(restored, strippedFields: strippedFields)
                }
                return
            }
            applyRestoredSettings(restored, strippedFields: strippedFields)
        case .failure(let err):
            AppState.shared.setStatus(err.message, severity: .error)
        }
    }

    private func applyRestoredSettings(_ restored: UserSettings, strippedFields: [String] = []) {
        AppState.shared.replaceSettings(restored)
        applyTheme()
        showPage(selectedPage, preserveScroll: true)
        if strippedFields.isEmpty {
            AppState.shared.setStatus("已从备份恢复配置", severity: .success)
        } else {
            AppState.shared.setStatus(
                "已从备份恢复配置（已重置本机或高风险项：\(strippedFields.joined(separator: "、"))）",
                severity: .info
            )
        }
    }

    @objc private func unhideAllSidebarItemsClicked() {
        isApplyingSidebarToggle = true
        AppState.shared.unhideAllSidebarItems()
        isApplyingSidebarToggle = false
        showPage(selectedPage, preserveScroll: true)
    }

    @objc private func copyMCPConfig() {
        let json = SystemIntegrationService.mcpConfigSnippetJSON()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        mcpStatusLabel?.stringValue = "✓ 已复制 MCP 客户端配置 JSON 至剪贴板"
        mcpStatusLabel?.textColor = AppState.shared.resolvedTheme.success
    }

    @objc private func shortcutPillClicked(_ sender: NSButton) {
        guard let desc = filteredShortcuts[safe: sender.tag] else { return }
        if recordingAction == desc.action {
            stopShortcutRecording()
            shortcutsTable.reloadData()
            return
        }
        stopShortcutRecording()
        pendingConflict = nil
        recordingAction = desc.action
        shortcutsTable.reloadData()

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = self.recordingAction else { return event }
            if event.keyCode == 53 {  // Esc 取消录制
                self.stopShortcutRecording()
                self.shortcutsTable.reloadData()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && flags.isEmpty {  // 裸退格键恢复默认
                self.stopShortcutRecording()
                AppState.shared.setShortcut(nil, for: action)
                self.showPage(.shortcuts)
                return nil
            }
            guard let binding = KeyBinding.from(event: event) else {
                NSSound.beep()
                return nil
            }
            self.stopShortcutRecording()
            let custom = AppState.shared.settings.customShortcuts
            if let conflictID = ShortcutRegistry.findConflict(for: binding, excluding: action, custom: custom) {
                let conflictTitle = ShortcutRegistry.descriptor(for: conflictID).title
                let targetTitle = ShortcutRegistry.descriptor(for: action).title
                self.pendingConflict = (action, conflictID, binding)
                let conflictText = "\(binding.displayString) 已分配给「\(conflictTitle)」，是否替换给「\(targetTitle)」？"
                self.conflictLabel.stringValue = conflictText
                self.showPage(.shortcuts)
                self.conflictLabel.stringValue = conflictText
            } else {
                AppState.shared.setShortcut(binding, for: action)
                self.shortcutsTable.reloadData()
            }
            return nil
        }
    }

    @objc private func confirmConflictOverride() {
        guard let pending = pendingConflict else { return }
        pendingConflict = nil
        AppState.shared.setShortcut(pending.binding, for: pending.target, clearConflictingAction: pending.conflict)
        showPage(.shortcuts)
    }

    @objc private func cancelConflictOverride() {
        pendingConflict = nil
        showPage(.shortcuts)
    }

    @objc private func resetAllShortcutsClicked() {
        stopShortcutRecording()
        pendingConflict = nil
        AppState.shared.resetAllShortcuts()
        showPage(.shortcuts)
    }

    @objc private func sidebarTableRowClicked(_ sender: Any?) {
        let row = sidebarTable.clickedRow
        guard row >= 0, case .searchHit(let entry)? = sidebarRows[safe: row] else { return }
        refreshVisibleSearchHitSelection()
        showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
    }

    private func refreshVisibleSearchHitSelection() {
        let selectedRow = sidebarTable.selectedRow
        for r in 0..<sidebarRows.count {
            if case .searchHit(let entry) = sidebarRows[r],
                let cell = sidebarTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? PrefsSearchHitCell
            {
                cell.configure(entry: entry, selected: r == selectedRow)
            }
        }
    }
}

extension PreferencesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === shortcutsTable ? shortcutDisplayRows.count : sidebarRows.count
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return DesignTokens.scaledRowHeight(32) }
            switch displayRow {
            case .section: return DesignTokens.scaledRowHeight(26)
            case .item: return DesignTokens.scaledRowHeight(32)
            }
        }
        guard let item = sidebarRows[safe: row] else { return DesignTokens.scaledRowHeight(32) }
        switch item {
        case .page: return DesignTokens.scaledRowHeight(32)
        case .groupSpacer: return DesignTokens.scaledRowHeight(14)
        case .searchHit: return DesignTokens.scaledRowHeight(44)
        }
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return false }
            if case .section = displayRow { return false }
            return true
        }
        guard let item = sidebarRows[safe: row] else { return false }
        if case .groupSpacer = item {
            return false
        }
        return true
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return nil }
            switch displayRow {
            case .section(let title):
                let cell = Reuse.cell(tableView, ShortcutSectionHeaderCell.self)
                cell.configure(title: title, isFirstSection: row == 0)
                return cell
            case .item(let desc, let filteredIndex):
                let cell = Reuse.cell(tableView, ShortcutRowCell.self)
                let custom = AppState.shared.settings.customShortcuts
                let binding = ShortcutRegistry.effectiveBinding(for: desc.action, custom: custom)
                let showDivider: Bool
                if case .item? = shortcutDisplayRows[safe: row + 1] {
                    showDivider = true
                } else {
                    showDivider = false
                }
                cell.configure(
                    descriptor: desc,
                    binding: binding,
                    isRecording: recordingAction == desc.action,
                    isCustomized: ShortcutRegistry.isCustomized(desc.action, custom: custom),
                    showDivider: showDivider,
                    rowIndex: filteredIndex,
                    target: self,
                    action: #selector(shortcutPillClicked(_:))
                )
                return cell
            }
        }
        guard let item = sidebarRows[safe: row] else { return nil }
        switch item {
        case .page(let pageID):
            let cell = Reuse.cell(tableView, PrefsSidebarCell.self)
            cell.configure(descriptor: pageID.descriptor, selected: pageID == selectedPage)
            return cell
        case .searchHit(let entry):
            let cell = Reuse.cell(tableView, PrefsSearchHitCell.self)
            cell.configure(entry: entry, selected: row == sidebarTable.selectedRow)
            return cell
        case .groupSpacer:
            return NSTableCellView(frame: .zero)
        }
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableView === sidebarTable else { return nil }
        if case .groupSpacer? = sidebarRows[safe: row] {
            return NSTableRowView(frame: .zero)
        }
        return PrefsSidebarRowView()
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSuppressingSidebarSelection,
            (notification.object as? NSTableView) === sidebarTable
        else { return }
        let row = sidebarTable.selectedRow
        guard let item = sidebarRows[safe: row] else { return }
        switch item {
        case .page(let pageID):
            if pageID != selectedPage {
                showPage(pageID)
            }
        case .searchHit(let entry):
            refreshVisibleSearchHitSelection()
            showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
        case .groupSpacer:
            break
        }
    }
}

// MARK: - 辅助子视图

@MainActor
private final class PreferencesPanelWindow: NSWindow {
    var onCommandF: (() -> Void)?
    var onKeyDownIntercept: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "f" {
            onCommandF?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDownIntercept?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

private final class FlippedSettingsGroupBoxView: NSView {
    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 8 { didSet { needsDisplay = true } }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

/// 5 主题微缩配色预览按钮（绘制侧栏 + 浮动内容卡 + 强调色点）。
@MainActor
internal final class ThemeSwatchButton: GotooFocusableView {
    private let preset: ThemePreset
    private let appearanceMode: AppearanceMode
    private let isSelectedSwatch: Bool
    private let onPick: (ThemePreset) -> Void
    private var isHovered = false

    init(preset: ThemePreset, appearanceMode: AppearanceMode, isSelected: Bool, onPick: @escaping (ThemePreset) -> Void) {
        self.preset = preset
        self.appearanceMode = appearanceMode
        self.isSelectedSwatch = isSelected
        self.onPick = onPick
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { 8 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 1, dy: 1) }

    override func handleKeyboardPrimaryAction() -> Bool {
        onPick(preset)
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

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onPick(preset)
    }

    override func draw(_ dirtyRect: NSRect) {
        let activeTheme = AppState.shared.resolvedTheme
        let previewTheme = ResolvedTheme.resolve(preset: preset, appearanceMode: appearanceMode)

        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        previewTheme.windowBackground.setFill()
        cardPath.fill()

        // 迷你界面构图（侧栏高亮项 + 主视图画布 + 选中行预览 + 强调色标识条）
        let inner = NSRect(x: cardRect.minX + 6, y: cardRect.minY + 20, width: cardRect.width - 12, height: cardRect.height - 26)
        let sideRect = NSRect(x: inner.minX, y: inner.minY, width: floor(inner.width * 0.30), height: inner.height)
        previewTheme.sidebarBackground.setFill()
        NSBezierPath(roundedRect: sideRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro).fill()

        let sideSel = NSRect(x: sideRect.minX + 2.5, y: sideRect.maxY - 10, width: sideRect.width - 5, height: 5)
        previewTheme.sidebarSelected.setFill()
        NSBezierPath(roundedRect: sideSel, xRadius: sideSel.height / 2, yRadius: sideSel.height / 2).fill()

        let sideBar2 = NSRect(x: sideRect.minX + 3, y: sideRect.maxY - 17, width: sideRect.width - 8, height: 3)
        previewTheme.inkTertiary.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: sideBar2, xRadius: sideBar2.height / 2, yRadius: sideBar2.height / 2).fill()

        let paneRect = NSRect(x: sideRect.maxX + 4, y: inner.minY, width: inner.maxX - sideRect.maxX - 4, height: inner.height)
        let panePath = NSBezierPath(roundedRect: paneRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
        previewTheme.canvasBackground.setFill()
        panePath.fill()
        previewTheme.paneBorderOuter.setStroke()
        panePath.lineWidth = 0.75
        panePath.stroke()

        let accentPill = NSRect(x: paneRect.minX + 5, y: paneRect.maxY - 9, width: 14, height: 4.5)
        previewTheme.accent.setFill()
        NSBezierPath(roundedRect: accentPill, xRadius: accentPill.height / 2, yRadius: accentPill.height / 2).fill()

        let rowSel = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 19, width: paneRect.width - 8, height: 6)
        previewTheme.rowSelected.setFill()
        NSBezierPath(roundedRect: rowSel, xRadius: rowSel.height / 2, yRadius: rowSel.height / 2).fill()

        let row2 = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 28, width: (paneRect.width - 12) * 0.72, height: 4)
        previewTheme.inkSecondary.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: row2, xRadius: row2.height / 2, yRadius: row2.height / 2).fill()

        // 标题栏（画在底端 y: 4..18，居中排版）
        let titlePara = NSMutableParagraphStyle()
        titlePara.alignment = .center
        titlePara.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: isSelectedSwatch ? DesignTokens.fontMedium(10.5) : DesignTokens.fontSmall(10.5),
            .foregroundColor: isSelectedSwatch ? activeTheme.accent : previewTheme.inkPrimary,
            .paragraphStyle: titlePara,
        ]
        let labelStr = preset.localizedTitle as NSString
        labelStr.draw(
            with: NSRect(x: cardRect.minX + 4, y: cardRect.minY + 3, width: cardRect.width - 8, height: 14),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )

        if isSelectedSwatch {
            activeTheme.accent.setStroke()
            cardPath.lineWidth = 1.75
            cardPath.stroke()
        } else {
            (isHovered ? activeTheme.strokeStrong : activeTheme.hairline).setStroke()
            cardPath.lineWidth = DesignTokens.strokeHairline
            cardPath.stroke()
        }

        drawKeyboardFocusRingIfNeeded()
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { preset.localizedTitle }
    override func accessibilityValue() -> Any? { isSelectedSwatch ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isSelectedSwatch }
    override func accessibilityPerformPress() -> Bool {
        onPick(preset)
        return true
    }
}

@MainActor
private final class PrefsSidebarCell: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "gearshape", pointSize: 13.5, weight: .medium)
    private let titleLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(13))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: 0, width: 22, height: h)
        titleLbl.frame = NSRect(x: 45, y: 0, width: max(60, bounds.width - 55), height: h)
    }

    func configure(descriptor: PreferencesPageDescriptor, selected: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = descriptor.symbolName
        iconView.pointSize = 13.5
        iconView.weight = selected ? .semibold : .medium
        iconView.tintColor = selected ? theme.accent : theme.inkSecondary
        iconView.accessibilityLabel = descriptor.title
        titleLbl.stringValue = descriptor.title
        titleLbl.font = selected ? DesignTokens.fontMedium(13) : DesignTokens.fontBody(13)
        titleLbl.textColor = theme.inkPrimary
    }
}

@MainActor
private final class PrefsSearchHitCell: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "gearshape", pointSize: 13.0, weight: .medium)
    private let titleLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12))
    private let pathLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.lineBreakMode = .byTruncatingTail
        pathLbl.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(titleLbl)
        addSubview(pathLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: 0, width: 22, height: h)
        let textX: CGFloat = 45
        let textW = max(60, bounds.width - textX - 12)
        let titleH: CGFloat = 18
        let pathH: CGFloat = 16
        let bottomY = round(((h - (titleH + pathH)) / 2) * 2) / 2
        pathLbl.frame = NSRect(x: textX, y: bottomY, width: textW, height: pathH)
        titleLbl.frame = NSRect(x: textX, y: bottomY + pathH, width: textW, height: titleH)
    }

    func configure(entry: PreferenceSearchEntry, selected: Bool) {
        let theme = AppState.shared.resolvedTheme
        let desc = entry.pageID.descriptor
        iconView.symbolName = desc.symbolName
        iconView.pointSize = 13.0
        iconView.weight = selected ? .semibold : .medium
        iconView.tintColor = selected ? theme.accent : theme.inkSecondary
        iconView.accessibilityLabel = entry.itemTitle
        titleLbl.stringValue = entry.itemTitle
        titleLbl.textColor = theme.inkPrimary
        pathLbl.stringValue = "\(desc.title) › \(entry.sectionTitle)"
        pathLbl.textColor = theme.inkSecondary
    }
}

@MainActor
private final class ShortcutSectionHeaderCell: NSTableCellView {
    private let bgFill = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(11.5))
    private let bottomLine = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(bgFill)
        addSubview(titleLabel)
        addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        bgFill.frame = bounds
        titleLabel.frame = NSRect(x: 14, y: 1, width: max(60, w - 28), height: max(18, h - 2))
        bottomLine.frame = NSRect(x: 12, y: 0, width: max(40, w - 24), height: 0.5)
    }

    func configure(title: String, isFirstSection: Bool) {
        let theme = AppState.shared.resolvedTheme
        bgFill.backgroundColor =
            theme.isDark
            ? theme.inkPrimary.withAlphaComponent(0.06)
            : theme.windowBackground
        titleLabel.stringValue = title
        titleLabel.textColor = theme.inkSecondary
        bottomLine.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.95 : 0.65)
        bottomLine.isHidden = false
        _ = isFirstSection
        needsLayout = true
    }
}

@MainActor
private final class ShortcutRowCell: NSTableCellView {
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(12.5))
    private let pillBtn = GotooPillButton(title: "", style: .neutral, isToggleable: true)
    private let dividerLine = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pillBtn.controlSize = .small
        pillBtn.font = DesignTokens.fontMonoDigits(11)
        pillBtn.horizontalPadding = 8
        for v: NSView in [titleLabel, pillBtn, dividerLine] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let pillW = min(116, max(38, ceil(pillBtn.intrinsicContentSize.width) + 2))
        pillBtn.frame = NSRect(x: w - 12 - pillW, y: round(((h - 22) / 2) * 2) / 2, width: pillW, height: 22)
        titleLabel.frame = NSRect(x: 14, y: 0, width: max(80, pillBtn.frame.minX - 24), height: h)
        dividerLine.frame = NSRect(x: 14, y: 0, width: max(40, w - 28), height: 0.5)
    }

    func configure(
        descriptor: ShortcutDescriptor,
        binding: KeyBinding,
        isRecording: Bool,
        isCustomized: Bool,
        showDivider: Bool,
        rowIndex: Int,
        target: AnyObject?,
        action: Selector
    ) {
        let theme = AppState.shared.resolvedTheme
        titleLabel.stringValue = descriptor.title
        titleLabel.textColor = theme.inkPrimary
        dividerLine.isHidden = !showDivider
        dividerLine.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.8 : 0.48)

        if isRecording {
            pillBtn.style = .accent
            pillBtn.isToggledOn = false
            pillBtn.title = "按下快捷键…"
        } else if binding.keyEquivalent.isEmpty {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = false
            pillBtn.title = "点击录制"
        } else {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = isCustomized
            pillBtn.title = binding.displayString
        }
        pillBtn.tag = rowIndex
        pillBtn.target = target
        pillBtn.action = action
        pillBtn.applyTheme()
        needsLayout = true
    }
}

@MainActor
private final class PrefsSidebarRowView: NSTableRowView {
    private var hovered = false

    override var isSelected: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 10, dy: 2)
        let path = NSBezierPath(roundedRect: pill, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        if isSelected {
            theme.sidebarSelected.setFill()
            path.fill()
        } else if hovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}
