import AppKit
import Foundation

/// Dedicated `Ctrl+D` Directory Hotlist popover supporting grouped single and paired dual-pane targets,
/// live filtering, keyboard navigation (`Return` / `Shift+Return` swap panes / `Esc`), and one-action
/// capture of the current folder or dual-pane pair.
@MainActor
public final class DirectoryHotlistPopover: AccessibleFloatingPanel, NSTextFieldDelegate, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onSelectEntry: ((DirectoryHotlistEntry, Bool) -> Void)?
    public var onAddCurrentFolder: (() -> Void)?
    public var onAddCurrentPanePair: (() -> Void)?
    public var onConfigure: (() -> Void)?

    public var entriesProvider: (() -> [DirectoryHotlistEntry])?
    public var serversProvider: (() -> [ServerConnectionConfig])?
    public var homeDirectoryProvider: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }

    private var allEntries: [DirectoryHotlistEntry] = []
    private var displayedEntries: [DirectoryHotlistEntry] = []
    private var groupTitleByID: [UUID: String] = [:]
    private var serverNameByID: [UUID: String] = [:]
    private var isInputFocused = false

    private let container = FloatingSurfaceView(frame: .zero)
    private let filterContainer = BackgroundView(frame: .zero)
    private let filterIcon = GotooCenteredSymbolView(
        symbol: "star.square.on.square",
        pointSize: 13.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text(
            "hotlist.accessibility.panelTitle",
            defaultValue: "Directory Hotlist",
            comment: "Directory Hotlist popover accessibility label"
        )
    )
    private let filterField = GotooFocusAwareTextField(frame: .zero)
    private let topDivider = HairlineView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let bottomFade = BottomFadeScrimView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "hotlist.empty.noEntries",
            defaultValue: "No hotlist entries yet. Add the current folder or pane pair below.",
            comment: "Empty state in Directory Hotlist popover"
        ),
        font: DesignTokens.fontBody(12.5),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private let footerActionsDivider = HairlineView(frame: .zero)
    private let footerActionsBar = NSView(frame: .zero)
    private let addFolderButton = GotooPillButton(
        title: GotooL10n.text(
            "hotlist.action.addCurrentFolder",
            defaultValue: "Add Current Folder",
            comment: "Footer button to save the active pane folder to hotlist"
        ),
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let addPairButton = GotooPillButton(
        title: GotooL10n.text(
            "hotlist.action.addCurrentPanePair",
            defaultValue: "Add Current Pane Pair",
            comment: "Footer button to save both current pane folders as a pair"
        ),
        symbol: "rectangle.split.2x1.fill",
        style: .accent
    )
    private let configureButton = GotooPillButton(
        title: GotooL10n.text(
            "hotlist.action.configure",
            defaultValue: "Configure…",
            comment: "Footer button to open Directory Hotlist configuration sheet"
        ),
        symbol: "slider.horizontal.3",
        style: .ghost
    )
    private let footerHintDivider = HairlineView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        alignment: .center
    )

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setup()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        delegate = self
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        setAccessibilityLabel(
            GotooL10n.text(
                "hotlist.accessibility.panelTitle",
                defaultValue: "Directory Hotlist",
                comment: "Directory Hotlist popover accessibility title"
            )
        )
        onCancelOperation = { [weak self] in
            self?.dismiss()
        }

        container.cornerRadius = DesignTokens.radiusCard
        container.isInteractiveGlass = true
        container.autoresizingMask = [.width, .height]

        filterField.font = DesignTokens.fontBody(14.5)
        filterField.placeholderString = GotooL10n.text(
            "hotlist.filter.placeholder",
            defaultValue: "Filter hotlist folders and pairs…",
            comment: "Placeholder for Directory Hotlist filter input"
        )
        filterField.setAccessibilityLabel(
            GotooL10n.text(
                "hotlist.accessibility.filterField",
                defaultValue: "Filter hotlist entries",
                comment: "Accessibility label for Directory Hotlist filter input"
            )
        )
        filterField.delegate = self
        filterField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isInputFocused = focused
            self.updateFilterContainerAppearance()
        }

        filterContainer.cornerRadius = DesignTokens.radiusControl
        filterContainer.addSubview(filterIcon)
        filterContainer.addSubview(filterField)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gotoo-hotlist-entry"))
        col.width = 560
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text(
                "hotlist.accessibility.entryList",
                defaultValue: "Directory hotlist entries",
                comment: "Accessibility label for Directory Hotlist table"
            )
        )

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 10, right: 0)

        bottomFade.isHidden = true
        bottomFade.attach(to: scrollView) { [weak self] in
            guard let self, !self.container.isUsingLiquidGlass, !self.displayedEntries.isEmpty, self.table.numberOfRows > 0 else {
                return nil
            }
            return self.table.rect(ofRow: self.table.numberOfRows - 1).maxY + 10
        }

        emptyLabel.isHidden = true

        for button in [addFolderButton, addPairButton, configureButton] {
            button.font = DesignTokens.fontSmall(11.5)
            button.horizontalPadding = 10
            button.verticalPadding = 3
            button.symbolPointSize = 11
            footerActionsBar.addSubview(button)
        }
        addFolderButton.target = self
        addFolderButton.action = #selector(handleAddCurrentFolder)
        addPairButton.target = self
        addPairButton.action = #selector(handleAddCurrentPanePair)
        configureButton.target = self
        configureButton.action = #selector(handleConfigure)

        updateFooterHintText()

        for view: NSView in [
            filterContainer,
            topDivider,
            scrollView,
            bottomFade,
            emptyLabel,
            footerActionsDivider,
            footerActionsBar,
            footerHintDivider,
            footerHintLabel,
        ] {
            container.innerContentView.addSubview(view)
        }
        contentView = container
        registerForThemeUpdates()
        layoutSubtree()
        applyTheme()
    }

    private func updateFooterHintText() {
        let shortcutDisplay = AppState.shared.binding(for: .openDirectoryHotlist).displayString
        footerHintLabel.stringValue = String(
            format: GotooL10n.text(
                "hotlist.footer.hintFormat",
                defaultValue: "%@ Hotlist  ·  ↑↓ Select  ·  ↵ Open  ·  ⇧↵ Swap Panes  ·  Esc Close",
                comment: "Keyboard shortcuts hint bar in Directory Hotlist popover"
            ),
            shortcutDisplay
        )
    }

    private func layoutSubtree() {
        container.frame = contentView?.bounds ?? NSRect(x: 0, y: 0, width: 560, height: 420)
        container.layoutSubtreeIfNeeded()
        let host = container.innerContentView
        let w = host.bounds.width > 0 ? host.bounds.width : 560
        let h = host.bounds.height > 0 ? host.bounds.height : 420
        let theme = AppState.shared.resolvedTheme
        let strokeH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        let fieldH = DesignTokens.scaledDimension(26)
        let containerH = fieldH + 6
        let containerY = h - 10 - containerH
        filterContainer.frame = NSRect(x: 10, y: containerY, width: max(120, w - 20), height: containerH)
        let iconW: CGFloat = 20
        filterIcon.frame = NSRect(x: 10, y: 0, width: iconW, height: containerH)
        filterField.frame = NSRect(x: 34, y: 0, width: max(80, filterContainer.bounds.width - 44), height: containerH)

        let topDividerY = containerY - 8
        topDivider.frame = NSRect(x: 0, y: topDividerY, width: w, height: strokeH)

        let footerHintH = DesignTokens.scaledDimension(26)
        let footerHintDividerY = footerHintH
        let actionsBarH = DesignTokens.scaledDimension(38)
        let actionsBarY = footerHintDividerY + strokeH
        let footerActionsDividerY = actionsBarY + actionsBarH
        let scrollBottom = footerActionsDividerY + strokeH

        footerHintLabel.frame = NSRect(x: 12, y: 0, width: max(60, w - 24), height: footerHintH)
        footerHintDivider.frame = NSRect(x: 0, y: footerHintDividerY, width: w, height: strokeH)
        footerActionsBar.frame = NSRect(x: 0, y: actionsBarY, width: w, height: actionsBarH)
        footerActionsDivider.frame = NSRect(x: 0, y: footerActionsDividerY, width: w, height: strokeH)

        let btnH = DesignTokens.scaledDimension(26)
        let btnY = floor((actionsBarH - btnH) / 2)
        let padX: CGFloat = 12
        let gap: CGFloat = 8
        let cfgW = ceil(configureButton.intrinsicContentSize.width)
        configureButton.frame = NSRect(x: max(padX, w - padX - cfgW), y: btnY, width: cfgW, height: btnH)
        let maxLeftW = max(120, configureButton.frame.minX - padX - gap)
        let addFolderW = min(maxLeftW * 0.48, ceil(addFolderButton.intrinsicContentSize.width))
        addFolderButton.frame = NSRect(x: padX, y: btnY, width: addFolderW, height: btnH)
        let remainingForPair = max(60, configureButton.frame.minX - addFolderButton.frame.maxX - gap * 2)
        let addPairW = min(remainingForPair, ceil(addPairButton.intrinsicContentSize.width))
        addPairButton.frame = NSRect(x: addFolderButton.frame.maxX + gap, y: btnY, width: addPairW, height: btnH)

        let scrollH = max(40, topDividerY - scrollBottom)
        scrollView.frame = NSRect(x: 0, y: scrollBottom, width: w, height: scrollH)
        bottomFade.frame = NSRect(x: 1, y: scrollBottom, width: max(0, w - 2), height: 18)
        let contentW = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : w
        table.tableColumns.first?.width = contentW
        table.frame = NSRect(x: 0, y: 0, width: contentW, height: max(table.frame.height, scrollView.contentSize.height))

        let emptyH = DesignTokens.scaledDimension(24)
        emptyLabel.frame = NSRect(x: 20, y: scrollBottom + floor(max(0, scrollH - emptyH) / 2), width: max(80, w - 40), height: emptyH)
        bottomFade.refreshVisibility()
    }

    private func updateFilterContainerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isInputFocused {
            filterContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.surfaceRaised
            filterContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            filterContainer.borderWidth = 1.5
        } else {
            filterContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.controlBg
            filterContainer.borderColor = theme.hairline
            filterContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
    }

    public func applyTextScale() {
        filterField.font = DesignTokens.fontBody(14.5)
        emptyLabel.font = DesignTokens.fontBody(12.5)
        footerHintLabel.font = DesignTokens.fontMicro(10.5)
        for button in [addFolderButton, addPairButton, configureButton] {
            button.font = DesignTokens.fontSmall(11.5)
        }
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        layoutSubtree()
        table.reloadData()
    }

    public func applyTheme() {
        let state = AppState.shared
        let theme = state.resolvedTheme
        appearance = theme.appearance
        container.applyAppearance(theme: theme, useLiquidGlass: state.settings.ai.enableLiquidGlass)
        updateFilterContainerAppearance(theme: theme)
        filterIcon.tintColor = theme.inkSecondary
        filterField.textColor = theme.inkPrimary
        topDivider.lineColor = theme.hairline
        footerActionsDivider.lineColor = theme.hairline
        footerHintDivider.lineColor = theme.hairline
        footerHintLabel.textColor = theme.inkTertiary
        emptyLabel.textColor = theme.inkTertiary
        bottomFade.baseColor = theme.surfaceRaised
        scrollView.applyThemeToScrollers()
        updateFooterHintText()
        applyTextScale()
        bottomFade.refreshVisibility()
    }

    public func open(relativeTo parentWindow: NSWindow?) {
        captureHostFocus(from: parentWindow)
        applyTheme()
        filterField.stringValue = ""
        reloadEntries()

        if let parent = parentWindow {
            let pf = parent.frame
            let x = pf.midX - frame.width / 2
            let y = pf.maxY - frame.height - 96
            setFrameOrigin(NSPoint(x: x, y: max(40, y)))
        } else {
            center()
        }
        layoutSubtree()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(filterField)
    }

    public func reloadEntries() {
        let entries = entriesProvider?() ?? AppState.shared.settings.directoryHotlist
        let servers = serversProvider?() ?? AppState.shared.settings.savedServers
        allEntries = entries
        groupTitleByID = Dictionary(
            uniqueKeysWithValues: entries.filter { $0.kind == .group }.map { ($0.id, $0.title) }
        )
        serverNameByID = Dictionary(
            uniqueKeysWithValues: servers.map { ($0.id, $0.name) }
        )
        applyFilter(filterField.stringValue)
    }

    public func dismiss(restoreFocus: Bool = true) {
        isInputFocused = false
        updateFilterContainerAppearance()
        if restoreFocus {
            dismissRestoringFocus()
        } else {
            clearSavedHostFocus()
            orderOut(nil)
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        if isVisible {
            dismiss(restoreFocus: false)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        applyFilter(filterField.stringValue)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            moveSelection(delta: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            moveSelection(delta: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || commandSelector == #selector(NSResponder.insertLineBreak(_:))
        {
            let mods = NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
            submitSelection(swapPanes: mods.contains(.shift))
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        }
        return false
    }

    private func applyFilter(_ rawQuery: String) {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            displayedEntries = allEntries
        } else {
            let matchingItemIDs = Set(
                allEntries.compactMap { entry -> UUID? in
                    guard entry.kind == .item else { return nil }
                    return matches(entry: entry, query: query) ? entry.id : nil
                }
            )
            let activeGroupIDs = Set(
                allEntries.compactMap { entry -> UUID? in
                    guard matchingItemIDs.contains(entry.id) else { return nil }
                    return entry.groupID
                }
            )
            displayedEntries = allEntries.filter { entry in
                switch entry.kind {
                case .item:
                    return matchingItemIDs.contains(entry.id)
                case .group:
                    return activeGroupIDs.contains(entry.id)
                case .separator:
                    return false
                }
            }
        }

        table.reloadData()
        selectFirstSelectableRow()
        updateEmptyState(isFiltered: !query.isEmpty)
        bottomFade.refreshVisibility()
    }

    private func matches(entry: DirectoryHotlistEntry, query: String) -> Bool {
        if entry.title.lowercased().contains(query) { return true }
        if let p = entry.primaryPath?.lowercased(), p.contains(query) { return true }
        if let t = entry.targetPath?.lowercased(), t.contains(query) { return true }
        if let sid = entry.primaryServerID, let name = serverNameByID[sid]?.lowercased(), name.contains(query) { return true }
        if let sid = entry.targetServerID, let name = serverNameByID[sid]?.lowercased(), name.contains(query) { return true }
        if let gid = entry.groupID, let groupTitle = groupTitleByID[gid]?.lowercased(), groupTitle.contains(query) { return true }
        return false
    }

    private func updateEmptyState(isFiltered: Bool) {
        let hasSelectable = displayedEntries.contains { $0.kind == .item }
        emptyLabel.isHidden = hasSelectable
        if isFiltered {
            emptyLabel.stringValue = GotooL10n.text(
                "hotlist.empty.noMatches",
                defaultValue: "No matching hotlist entries",
                comment: "Empty filter state in Directory Hotlist popover"
            )
        } else {
            emptyLabel.stringValue = GotooL10n.text(
                "hotlist.empty.noEntries",
                defaultValue: "No hotlist entries yet. Add the current folder or pane pair below.",
                comment: "Empty state in Directory Hotlist popover"
            )
        }
    }

    private func selectFirstSelectableRow() {
        if let firstIdx = displayedEntries.firstIndex(where: { $0.kind == .item }) {
            table.selectRowIndexes(IndexSet(integer: firstIdx), byExtendingSelection: false)
            table.scrollRowToVisible(firstIdx)
        } else {
            table.deselectAll(nil)
        }
        refreshRowHighlights()
    }

    private func moveSelection(delta: Int) {
        let selectableIndices = displayedEntries.indices.filter { displayedEntries[$0].kind == .item }
        guard !selectableIndices.isEmpty else { return }

        let currentRow = table.selectedRow
        let targetRow: Int
        if let pos = selectableIndices.firstIndex(of: currentRow) {
            let nextPos = max(0, min(selectableIndices.count - 1, pos + delta))
            targetRow = selectableIndices[nextPos]
        } else {
            targetRow = delta >= 0 ? selectableIndices[0] : selectableIndices[selectableIndices.count - 1]
        }

        table.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
        table.scrollRowToVisible(targetRow)
        refreshRowHighlights()
    }

    @objc private func rowClicked() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard let entry = displayedEntries[safe: row], entry.kind == .item else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let mods = NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
        submitSelection(swapPanes: mods.contains(.shift))
    }

    private func submitSelection(swapPanes: Bool) {
        let row = table.selectedRow
        guard let entry = displayedEntries[safe: row], entry.kind == .item else { return }
        executeAndDismiss {
            self.onSelectEntry?(entry, swapPanes)
        }
    }

    @objc private func handleAddCurrentFolder() {
        onAddCurrentFolder?()
        reloadEntries()
    }

    @objc private func handleAddCurrentPanePair() {
        onAddCurrentPanePair?()
        reloadEntries()
    }

    @objc private func handleConfigure() {
        dismiss(restoreFocus: false)
        onConfigure?()
    }

    private func executeAndDismiss(_ action: () -> Void) {
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        action()
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
    }

    private func refreshRowHighlights() {
        for r in 0..<table.numberOfRows {
            table.rowView(atRow: r, makeIfNecessary: false)?.needsDisplay = true
            if let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? DirectoryHotlistItemCellView {
                cell.setHighlighted(table.isRowSelected(r))
            }
        }
    }

    private func formatLocationSummary(serverID: UUID?, path: String?) -> String {
        let homePath = homeDirectoryProvider().standardizedFileURL.path
        let formattedPath: String? = path.map { raw in
            if raw == homePath {
                return "~"
            }
            if raw.hasPrefix(homePath + "/") {
                return "~" + raw.dropFirst(homePath.count)
            }
            return raw
        }
        if let serverID {
            let fallbackServer = GotooL10n.text(
                "hotlist.badge.server",
                defaultValue: "Server",
                comment: "Fallback label for a saved server in Directory Hotlist"
            )
            let serverName = serverNameByID[serverID] ?? fallbackServer
            if let formattedPath, !formattedPath.isEmpty {
                return "\(serverName):\(formattedPath)"
            }
            return serverName
        }
        return formattedPath ?? ""
    }

    private func subtitleText(for entry: DirectoryHotlistEntry) -> String {
        let primaryText = formatLocationSummary(serverID: entry.primaryServerID, path: entry.primaryPath)
        guard entry.hasTarget else {
            return primaryText
        }
        let targetText = formatLocationSummary(serverID: entry.targetServerID, path: entry.targetPath)
        if primaryText.isEmpty {
            return targetText
        }
        return "\(primaryText)  ⇄  \(targetText)"
    }

    private func badgeText(for entry: DirectoryHotlistEntry) -> String {
        if entry.isPaired {
            return GotooL10n.text("hotlist.badge.pair", defaultValue: "Pair", comment: "Badge for paired dual-pane hotlist entry")
        }
        if entry.primaryServerID != nil {
            return GotooL10n.text("hotlist.badge.server", defaultValue: "Server", comment: "Badge for remote server hotlist entry")
        }
        return ""
    }

    // MARK: - Testing Support

    public var displayedEntriesForTesting: [DirectoryHotlistEntry] { displayedEntries }
    public var selectedRowForTesting: Int { table.selectedRow }
    public var filterFieldForTesting: NSTextField { filterField }
    public var tableForTesting: NSTableView { table }
    public var footerHintTextForTesting: String { footerHintLabel.stringValue }
    public var topDividerForTesting: HairlineView { topDivider }
    public var footerActionsDividerForTesting: HairlineView { footerActionsDivider }
    public var footerHintDividerForTesting: HairlineView { footerHintDivider }
    public var filterContainerForTesting: BackgroundView { filterContainer }
    public var addFolderButtonForTesting: GotooPillButton { addFolderButton }
    public var addPairButtonForTesting: GotooPillButton { addPairButton }
    public var configureButtonForTesting: GotooPillButton { configureButton }

    public func setFilterQueryForTesting(_ query: String) {
        filterField.stringValue = query
        applyFilter(query)
    }

    public func moveSelectionForTesting(delta: Int) {
        moveSelection(delta: delta)
    }

    public func submitForTesting(swapPanes: Bool = false) {
        submitSelection(swapPanes: swapPanes)
    }

    public func triggerAddCurrentFolderForTesting() {
        handleAddCurrentFolder()
    }

    public func triggerAddCurrentPanePairForTesting() {
        handleAddCurrentPanePair()
    }

    public func triggerConfigureForTesting() {
        handleConfigure()
    }
}

extension DirectoryHotlistPopover: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedEntries.count
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard let entry = displayedEntries[safe: row] else {
            return DesignTokens.scaledRowHeight(40)
        }
        switch entry.kind {
        case .item:
            return DesignTokens.scaledRowHeight(40)
        case .group:
            return DesignTokens.scaledRowHeight(24)
        case .separator:
            return DesignTokens.scaledRowHeight(10)
        }
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        displayedEntries[safe: row]?.kind == .item
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, FileListRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = displayedEntries[safe: row] else { return nil }
        switch entry.kind {
        case .group:
            let cell = Reuse.cell(tableView, DirectoryHotlistGroupCellView.self)
            cell.configure(entry: entry)
            return cell
        case .separator:
            let cell = Reuse.cell(tableView, DirectoryHotlistSeparatorCellView.self)
            cell.applyTheme()
            return cell
        case .item:
            let cell = Reuse.cell(tableView, DirectoryHotlistItemCellView.self)
            cell.configure(
                entry: entry,
                subtitle: subtitleText(for: entry),
                badgeText: badgeText(for: entry),
                isSelected: tableView.isRowSelected(row)
            )
            return cell
        }
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        refreshRowHighlights()
    }
}

@MainActor
private final class DirectoryHotlistGroupCellView: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "folder.badge.gearshape", pointSize: 11, weight: .semibold)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        lineBreakMode: .byTruncatingTail,
        centerByInkContent: true
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 14, y: 0, width: 14, height: h)
        titleLabel.frame = NSRect(x: 34, y: 0, width: max(40, bounds.width - 48), height: h)
    }

    func configure(entry: DirectoryHotlistEntry) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = entry.resolvedIconName
        iconView.tintColor = theme.inkTertiary
        titleLabel.font = DesignTokens.fontSmall(11)
        titleLabel.stringValue = entry.title
        titleLabel.textColor = theme.inkTertiary
        needsLayout = true
    }
}

@MainActor
private final class DirectoryHotlistSeparatorCellView: NSTableCellView {
    private let line = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let theme = AppState.shared.resolvedTheme
        let strokeH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let y = floor((bounds.height - strokeH) / 2)
        line.frame = NSRect(x: 14, y: y, width: max(0, bounds.width - 28), height: strokeH)
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        line.lineColor = theme.hairline
        needsLayout = true
    }
}

@MainActor
private final class DirectoryHotlistItemCellView: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "folder.fill", pointSize: 13, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontBody(13),
        lineBreakMode: .byTruncatingMiddle,
        centerByInkContent: true
    )
    private let subLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(10.5),
        lineBreakMode: .byTruncatingMiddle,
        centerByInkContent: true
    )
    private let badge = ShortcutBadgeView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view: NSView in [iconView, titleLabel, subLabel, badge] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        let badgeSize = badge.intrinsicContentSize
        let badgeW: CGFloat = badge.isHidden ? 0 : badgeSize.width
        let badgeH: CGFloat = badge.isHidden ? 0 : badgeSize.height
        badge.frame = NSRect(x: bounds.width - badgeW - 14, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)

        let textX: CGFloat = 38
        let rightPad: CGFloat = badge.isHidden ? 14 : (badgeW + 22)
        let maxTextW = max(80, bounds.width - textX - rightPad)

        if subLabel.stringValue.isEmpty {
            iconView.frame = NSRect(x: 14, y: 0, width: 18, height: h)
            titleLabel.frame = NSRect(x: textX, y: 0, width: maxTextW, height: h)
            subLabel.frame = .zero
        } else {
            let titleH = DesignTokens.scaledDimension(19)
            let subH = DesignTokens.scaledDimension(15)
            let totalH = titleH + subH
            let subY = max(2, floor((h - totalH) / 2))
            let titleY = subY + subH
            iconView.frame = NSRect(x: 14, y: titleY, width: 18, height: titleH)
            titleLabel.frame = NSRect(x: textX, y: titleY, width: maxTextW, height: titleH)
            subLabel.frame = NSRect(x: textX, y: subY, width: maxTextW, height: subH)
        }
    }

    func configure(entry: DirectoryHotlistEntry, subtitle: String, badgeText: String, isSelected: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = entry.resolvedIconName
        iconView.accessibilityLabel = entry.title
        iconView.tintColor = isSelected ? theme.accent : theme.inkSecondary
        titleLabel.font = DesignTokens.fontBody(13)
        titleLabel.stringValue = entry.title
        titleLabel.textColor = theme.inkPrimary
        subLabel.font = DesignTokens.fontSmall(10.5)
        subLabel.stringValue = subtitle
        subLabel.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        badge.text = badgeText
        badge.isHidden = badgeText.isEmpty
        badge.applyTextScale()
        badge.isHighlighted = isSelected
        needsLayout = true
    }

    func setHighlighted(_ highlighted: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.tintColor = highlighted ? theme.accent : theme.inkSecondary
        subLabel.textColor = highlighted ? theme.inkSecondary : theme.inkTertiary
        badge.isHighlighted = highlighted
    }
}
