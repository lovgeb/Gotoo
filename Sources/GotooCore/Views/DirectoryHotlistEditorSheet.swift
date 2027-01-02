import AppKit
import Foundation

/// Modal configuration sheet for managing `DirectoryHotlistEntry` items, groups, separators,
/// ordering, and optional paired target paths or saved server references.
@MainActor
public final class DirectoryHotlistEditorSheetController: GotooAccessibleWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {

    public private(set) var resultEntries: [DirectoryHotlistEntry]?

    private var entries: [DirectoryHotlistEntry]
    private let savedServers: [ServerConnectionConfig]
    private var selectedIndex: Int = -1
    private var didFinish = false

    private let listContainer = BackgroundView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let addItemButton = GotooPillButton(
        title: GotooL10n.text("hotlist.editor.addItem", defaultValue: "Entry"),
        symbol: "plus",
        style: .neutral
    )
    private let addGroupButton = GotooPillButton(
        title: GotooL10n.text("hotlist.editor.addGroup", defaultValue: "Group"),
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let addSeparatorButton = GotooPillButton(
        title: GotooL10n.text("hotlist.editor.addSeparator", defaultValue: "Separator"),
        symbol: "minus",
        style: .neutral
    )
    private let moveUpButton = GotooPillButton(title: "", symbol: "chevron.up", style: .ghost)
    private let moveDownButton = GotooPillButton(title: "", symbol: "chevron.down", style: .ghost)
    private let deleteButton = GotooPillButton(title: "", symbol: "trash", style: .destructive)

    private let inspectorContainer = BackgroundView(frame: .zero)
    private let emptyInspectorLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.selectEntry", defaultValue: "Select an entry to edit"),
        font: DesignTokens.fontBody(12.5),
        alignment: .center
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.title", defaultValue: "Title"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let titleField = GotooCapsuleTextField(frame: .zero)
    private let groupLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.group", defaultValue: "Group"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let groupPopUp = GotooPopUpButton(frame: .zero)
    private let primaryServerLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.primarySource", defaultValue: "Active Pane Source"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let primaryServerPopUp = GotooPopUpButton(frame: .zero)
    private let primaryPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.primaryPath", defaultValue: "Active Pane Path"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let primaryPathField = GotooCapsuleTextField(frame: .zero)
    private let targetServerLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.targetSource", defaultValue: "Opposite Pane Target (Optional)"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let targetServerPopUp = GotooPopUpButton(frame: .zero)
    private let targetPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.targetPath", defaultValue: "Opposite Pane Path (Optional)"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let targetPathField = GotooCapsuleTextField(frame: .zero)
    private let iconLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hotlist.editor.field.icon", defaultValue: "SF Symbol Icon (Optional)"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let iconField = GotooCapsuleTextField(frame: .zero)

    private let bottomDivider = HairlineView(frame: .zero)
    private let cancelButton = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let saveButton = GotooPillButton(
        title: GotooL10n.text("common.save", defaultValue: "Save"),
        style: .accent
    )

    private var groupIDOptions: [UUID?] = [nil]

    public init(entries: [DirectoryHotlistEntry], savedServers: [ServerConnectionConfig]) {
        self.entries = entries
        self.savedServers = savedServers

        let winTitle = GotooL10n.text(
            "hotlist.editor.title",
            defaultValue: "Configure Directory Hotlist",
            comment: "Title for Directory Hotlist configuration sheet"
        )
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 470),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = winTitle
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI(sheetTitle: winTitle)
        reloadTable(selectingIndex: entries.isEmpty ? -1 : 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(sheetTitle: String) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let pad: CGFloat = 18
        let w = content.bounds.width
        let h = content.bounds.height

        let heading = NSTextField.gotooOpticallyCenteredLabel(
            sheetTitle,
            font: DesignTokens.fontTitle(14),
            textColor: theme.inkPrimary
        )
        heading.frame = NSRect(x: pad, y: h - 38, width: w - pad * 2, height: 22)
        content.addSubview(heading)

        let footerH: CGFloat = 52
        bottomDivider.lineColor = theme.hairline
        bottomDivider.frame = NSRect(x: 0, y: footerH, width: w, height: strokeW)
        content.addSubview(bottomDivider)

        let bodyBottom = footerH + 12
        let bodyTop = h - 48
        let bodyH = bodyTop - bodyBottom
        let leftW: CGFloat = 250
        let rightX = pad + leftW + 14
        let rightW = w - rightX - pad

        // Left list & action buttons
        let actionRowH: CGFloat = 26
        listContainer.cornerRadius = DesignTokens.radiusControl
        listContainer.backgroundColor = theme.surfaceRaised
        listContainer.borderColor = theme.hairline
        listContainer.borderWidth = strokeW
        listContainer.frame = NSRect(x: pad, y: bodyBottom + actionRowH + 8, width: leftW, height: bodyH - actionRowH - 8)
        content.addSubview(listContainer)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gotoo-hotlist-editor-col"))
        col.width = leftW - 4
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.frame = listContainer.bounds.insetBy(dx: 2, dy: 4)
        scrollView.autoresizingMask = [.width, .height]
        listContainer.addSubview(scrollView)

        for button in [addItemButton, addGroupButton, addSeparatorButton, moveUpButton, moveDownButton, deleteButton] {
            button.font = DesignTokens.fontSmall(11)
            button.horizontalPadding = 7
            button.verticalPadding = 2
            button.symbolPointSize = 10.5
            content.addSubview(button)
        }
        moveUpButton.setAccessibilityLabel(GotooL10n.text("hotlist.editor.moveUp", defaultValue: "Move Up"))
        moveDownButton.setAccessibilityLabel(GotooL10n.text("hotlist.editor.moveDown", defaultValue: "Move Down"))
        deleteButton.setAccessibilityLabel(GotooL10n.text("hotlist.editor.delete", defaultValue: "Delete"))

        var bx = pad
        let by = bodyBottom
        for btn in [addItemButton, addGroupButton, addSeparatorButton] {
            let bw = ceil(btn.intrinsicContentSize.width)
            btn.frame = NSRect(x: bx, y: by, width: bw, height: actionRowH)
            bx += bw + 4
        }
        let iconBtnW: CGFloat = 24
        deleteButton.frame = NSRect(x: pad + leftW - iconBtnW, y: by, width: iconBtnW, height: actionRowH)
        moveDownButton.frame = NSRect(x: deleteButton.frame.minX - iconBtnW - 2, y: by, width: iconBtnW, height: actionRowH)
        moveUpButton.frame = NSRect(x: moveDownButton.frame.minX - iconBtnW - 2, y: by, width: iconBtnW, height: actionRowH)

        addItemButton.target = self
        addItemButton.action = #selector(addItemAction)
        addGroupButton.target = self
        addGroupButton.action = #selector(addGroupAction)
        addSeparatorButton.target = self
        addSeparatorButton.action = #selector(addSeparatorAction)
        moveUpButton.target = self
        moveUpButton.action = #selector(moveUpAction)
        moveDownButton.target = self
        moveDownButton.action = #selector(moveDownAction)
        deleteButton.target = self
        deleteButton.action = #selector(deleteAction)

        // Right inspector panel
        inspectorContainer.cornerRadius = DesignTokens.radiusControl
        inspectorContainer.backgroundColor = theme.surfaceRaised
        inspectorContainer.borderColor = theme.hairline
        inspectorContainer.borderWidth = strokeW
        inspectorContainer.frame = NSRect(x: rightX, y: bodyBottom, width: rightW, height: bodyH)
        content.addSubview(inspectorContainer)

        let iw = rightW - 28
        let ih = bodyH
        emptyInspectorLabel.textColor = theme.inkTertiary
        emptyInspectorLabel.frame = NSRect(x: 14, y: floor((ih - 24) / 2), width: iw, height: 24)
        inspectorContainer.addSubview(emptyInspectorLabel)

        let labelH: CGFloat = 18
        let fieldH: CGFloat = 26
        var cy = ih - 14

        func placeRow(label: NSTextField, control: NSView, gapAfter: CGFloat = 10) {
            label.textColor = theme.inkSecondary
            label.frame = NSRect(x: 14, y: cy - labelH, width: iw, height: labelH)
            cy -= labelH + 3
            control.frame = NSRect(x: 14, y: cy - fieldH, width: iw, height: fieldH)
            cy -= fieldH + gapAfter
            inspectorContainer.addSubview(label)
            inspectorContainer.addSubview(control)
        }

        titleField.placeholderString = GotooL10n.text("hotlist.editor.placeholder.title", defaultValue: "e.g. Deploy Release")
        primaryPathField.placeholderString = GotooL10n.text("hotlist.editor.placeholder.primaryPath", defaultValue: "~/Projects/app/dist")
        targetPathField.placeholderString = GotooL10n.text("hotlist.editor.placeholder.targetPath", defaultValue: "/var/www/release")
        iconField.placeholderString = GotooL10n.text("hotlist.editor.placeholder.icon", defaultValue: "rectangle.split.2x1")

        placeRow(label: titleLabel, control: titleField)
        placeRow(label: groupLabel, control: groupPopUp)
        placeRow(label: primaryServerLabel, control: primaryServerPopUp)
        placeRow(label: primaryPathLabel, control: primaryPathField)
        placeRow(label: targetServerLabel, control: targetServerPopUp)
        placeRow(label: targetPathLabel, control: targetPathField)
        placeRow(label: iconLabel, control: iconField, gapAfter: 0)

        titleField.onTextChanged = { [weak self] text in
            self?.mutateSelectedEntry { $0.title = text }
        }
        primaryPathField.onTextChanged = { [weak self] text in
            self?.mutateSelectedEntry {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.primaryPath = trimmed.isEmpty ? nil : trimmed
            }
        }
        targetPathField.onTextChanged = { [weak self] text in
            self?.mutateSelectedEntry {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.targetPath = trimmed.isEmpty ? nil : trimmed
            }
        }
        iconField.onTextChanged = { [weak self] text in
            self?.mutateSelectedEntry {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.iconName = trimmed.isEmpty ? nil : trimmed
            }
        }
        groupPopUp.onSelect = { [weak self] idx, _ in
            guard let self, let groupID = self.groupIDOptions[safe: idx] else { return }
            self.mutateSelectedEntry { $0.groupID = groupID }
        }
        primaryServerPopUp.onSelect = { [weak self] idx, _ in
            guard let self else { return }
            let serverID: UUID? = (idx > 0) ? self.savedServers[safe: idx - 1]?.id : nil
            self.mutateSelectedEntry { $0.primaryServerID = serverID }
        }
        targetServerPopUp.onSelect = { [weak self] idx, _ in
            guard let self else { return }
            let serverID: UUID? = (idx > 0) ? self.savedServers[safe: idx - 1]?.id : nil
            self.mutateSelectedEntry { $0.targetServerID = serverID }
        }

        // Footer buttons
        let footerBtnH: CGFloat = 28
        let footerBtnY = floor((footerH - footerBtnH) / 2)
        let saveW = max(84, ceil(saveButton.intrinsicContentSize.width))
        let cancelW = max(84, ceil(cancelButton.intrinsicContentSize.width))
        saveButton.frame = NSRect(x: w - pad - saveW, y: footerBtnY, width: saveW, height: footerBtnH)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 10 - cancelW, y: footerBtnY, width: cancelW, height: footerBtnH)
        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        saveButton.target = self
        saveButton.action = #selector(saveAction)
        content.addSubview(cancelButton)
        content.addSubview(saveButton)

        populateServerPopUps()
    }

    private func populateServerPopUps() {
        let localTitle = GotooL10n.text("hotlist.editor.source.local", defaultValue: "Local Folder")
        let serverTitles = savedServers.map { "\($0.name) (\($0.host))" }
        primaryServerPopUp.setItems([localTitle] + serverTitles, selectedIndex: 0)
        targetServerPopUp.setItems([localTitle] + serverTitles, selectedIndex: 0)
    }

    private func populateGroupPopUp(selectedGroupID: UUID?) {
        let noneTitle = GotooL10n.text("hotlist.editor.group.none", defaultValue: "None")
        let groups = entries.filter { $0.kind == .group }
        groupIDOptions = [nil] + groups.map { Optional($0.id) }
        let titles = [noneTitle] + groups.map { $0.title.isEmpty ? GotooL10n.text("hotlist.editor.untitledGroup", defaultValue: "Untitled Group") : $0.title }
        let selectedIdx = groupIDOptions.firstIndex(where: { $0 == selectedGroupID }) ?? 0
        groupPopUp.setItems(titles, selectedIndex: selectedIdx)
    }

    private func reloadTable(selectingIndex targetIndex: Int) {
        table.reloadData()
        if targetIndex >= 0 && targetIndex < entries.count {
            selectedIndex = targetIndex
            table.selectRowIndexes(IndexSet(integer: targetIndex), byExtendingSelection: false)
            table.scrollRowToVisible(targetIndex)
        } else {
            selectedIndex = -1
            table.deselectAll(nil)
        }
        syncInspector()
    }

    private func syncInspector() {
        guard let entry = entries[safe: selectedIndex] else {
            emptyInspectorLabel.isHidden = false
            setInspectorControlsHidden(all: true)
            updateOrderButtons()
            return
        }

        emptyInspectorLabel.isHidden = true
        let isItem = entry.kind == .item
        let isSeparator = entry.kind == .separator

        titleLabel.isHidden = isSeparator
        titleField.isHidden = isSeparator
        groupLabel.isHidden = !isItem
        groupPopUp.isHidden = !isItem
        primaryServerLabel.isHidden = !isItem
        primaryServerPopUp.isHidden = !isItem
        primaryPathLabel.isHidden = !isItem
        primaryPathField.isHidden = !isItem
        targetServerLabel.isHidden = !isItem
        targetServerPopUp.isHidden = !isItem
        targetPathLabel.isHidden = !isItem
        targetPathField.isHidden = !isItem
        iconLabel.isHidden = isSeparator
        iconField.isHidden = isSeparator

        if isSeparator {
            emptyInspectorLabel.stringValue = GotooL10n.text(
                "hotlist.editor.separatorHint",
                defaultValue: "Visual separator line. Use ↑ / ↓ to reposition."
            )
            emptyInspectorLabel.isHidden = false
        } else {
            titleField.stringValue = entry.title
            iconField.stringValue = entry.iconName ?? ""
            if isItem {
                populateGroupPopUp(selectedGroupID: entry.groupID)
                let primaryIdx = entry.primaryServerID.flatMap { sid in savedServers.firstIndex { $0.id == sid }.map { $0 + 1 } } ?? 0
                primaryServerPopUp.selectItem(at: primaryIdx)
                primaryPathField.stringValue = entry.primaryPath ?? ""

                let targetIdx = entry.targetServerID.flatMap { sid in savedServers.firstIndex { $0.id == sid }.map { $0 + 1 } } ?? 0
                targetServerPopUp.selectItem(at: targetIdx)
                targetPathField.stringValue = entry.targetPath ?? ""
            }
        }
        updateOrderButtons()
    }

    private func setInspectorControlsHidden(all hidden: Bool) {
        let views: [NSView] = [
            titleLabel, titleField, groupLabel, groupPopUp,
            primaryServerLabel, primaryServerPopUp, primaryPathLabel, primaryPathField,
            targetServerLabel, targetServerPopUp, targetPathLabel, targetPathField,
            iconLabel, iconField,
        ]
        for view in views {
            view.isHidden = hidden
        }
    }

    private func updateOrderButtons() {
        moveUpButton.isEnabled = selectedIndex > 0
        moveDownButton.isEnabled = selectedIndex >= 0 && selectedIndex < entries.count - 1
        deleteButton.isEnabled = selectedIndex >= 0 && selectedIndex < entries.count
    }

    private func mutateSelectedEntry(_ mutate: (inout DirectoryHotlistEntry) -> Void) {
        guard entries.indices.contains(selectedIndex) else { return }
        mutate(&entries[selectedIndex])
        entries[selectedIndex].updatedAt = Date()
        table.reloadData(forRowIndexes: IndexSet(integer: selectedIndex), columnIndexes: IndexSet(integer: 0))
    }

    @objc private func addItemAction() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let newEntry = DirectoryHotlistEntry.item(
            title: GotooL10n.text("hotlist.editor.defaultItemTitle", defaultValue: "New Folder Pair"),
            primaryPath: home
        )
        let insertIdx = selectedIndex >= 0 ? min(entries.count, selectedIndex + 1) : entries.count
        entries.insert(newEntry, at: insertIdx)
        reloadTable(selectingIndex: insertIdx)
    }

    @objc private func addGroupAction() {
        let newGroup = DirectoryHotlistEntry.group(
            title: GotooL10n.text("hotlist.editor.defaultGroupTitle", defaultValue: "New Group")
        )
        let insertIdx = selectedIndex >= 0 ? min(entries.count, selectedIndex + 1) : entries.count
        entries.insert(newGroup, at: insertIdx)
        reloadTable(selectingIndex: insertIdx)
    }

    @objc private func addSeparatorAction() {
        let newSep = DirectoryHotlistEntry.separator()
        let insertIdx = selectedIndex >= 0 ? min(entries.count, selectedIndex + 1) : entries.count
        entries.insert(newSep, at: insertIdx)
        reloadTable(selectingIndex: insertIdx)
    }

    @objc private func moveUpAction() {
        guard selectedIndex > 0, entries.indices.contains(selectedIndex) else { return }
        entries.swapAt(selectedIndex, selectedIndex - 1)
        reloadTable(selectingIndex: selectedIndex - 1)
    }

    @objc private func moveDownAction() {
        guard selectedIndex >= 0, selectedIndex + 1 < entries.count else { return }
        entries.swapAt(selectedIndex, selectedIndex + 1)
        reloadTable(selectingIndex: selectedIndex + 1)
    }

    @objc private func deleteAction() {
        guard entries.indices.contains(selectedIndex) else { return }
        let removed = entries.remove(at: selectedIndex)
        if removed.kind == .group {
            for idx in entries.indices where entries[idx].groupID == removed.id {
                entries[idx].groupID = nil
            }
        }
        let nextIdx = entries.isEmpty ? -1 : min(selectedIndex, entries.count - 1)
        reloadTable(selectingIndex: nextIdx)
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        didFinish = true
        resultEntries = entries
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        resultEntries = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, FileListRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = entries[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, HotlistEditorRowCellView.self)
        cell.configure(entry: entry, isSelected: tableView.isRowSelected(row))
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        selectedIndex = table.selectedRow
        syncInspector()
    }
}

@MainActor
private final class HotlistEditorRowCellView: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "folder.fill", pointSize: 12, weight: .medium)
    private let label = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontBody(12),
        lineBreakMode: .byTruncatingTail
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 8, y: 0, width: 16, height: h)
        label.frame = NSRect(x: 28, y: 0, width: max(40, bounds.width - 36), height: h)
    }

    func configure(entry: DirectoryHotlistEntry, isSelected: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = entry.resolvedIconName
        iconView.tintColor = isSelected ? theme.accent : theme.inkSecondary
        switch entry.kind {
        case .separator:
            label.stringValue = GotooL10n.text("hotlist.editor.separatorRow", defaultValue: "──────────")
            label.textColor = theme.inkTertiary
        case .group:
            label.stringValue =
                entry.title.isEmpty
                ? GotooL10n.text("hotlist.editor.untitledGroup", defaultValue: "Untitled Group")
                : entry.title
            label.textColor = theme.inkSecondary
        case .item:
            label.stringValue =
                entry.title.isEmpty
                ? GotooL10n.text("hotlist.editor.untitledEntry", defaultValue: "Untitled Entry")
                : entry.title
            label.textColor = theme.inkPrimary
        }
    }
}
