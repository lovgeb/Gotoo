import AppKit
import Foundation

private let toolbarActionPasteboardType = NSPasteboard.PasteboardType("com.gotoo.toolbar-action-id")

@MainActor
private final class ToolbarCustomizerTableView: NSTableView {
    var onMoveSelectedUp: (() -> Void)?
    var onMoveSelectedDown: (() -> Void)?
    var onRemoveSelected: (() -> Void)?
    var onActivateSelected: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 126 where mods == [.option] || mods == [.command]:
            onMoveSelectedUp?()
            return
        case 125 where mods == [.option] || mods == [.command]:
            onMoveSelectedDown?()
            return
        case 51, 117:
            if let onRemoveSelected {
                onRemoveSelected()
                return
            }
        case 36, 76, 49:
            if let onActivateSelected {
                onActivateSelected()
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class ToolbarCustomizerRowCellView: NSTableCellView {
    private let dragHandleView = GotooCenteredSymbolView(
        symbol: "line.3.horizontal",
        pointSize: 10.5,
        weight: .medium
    )
    private let iconView = GotooCenteredSymbolView(
        symbol: "square",
        pointSize: 13,
        weight: .medium
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontBody(12.5)
    )
    private let shortcutLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMonoDigits(10.5),
        alignment: .right
    )
    private let moveUpButton = IconToolButton(
        symbol: "chevron.up",
        tooltip: GotooL10n.text("toolbar.customizer.moveUp", defaultValue: "Move Up")
    )
    private let moveDownButton = IconToolButton(
        symbol: "chevron.down",
        tooltip: GotooL10n.text("toolbar.customizer.moveDown", defaultValue: "Move Down")
    )
    private let actionButton = IconToolButton(
        symbol: "minus.circle",
        tooltip: GotooL10n.text("toolbar.customizer.removeAction", defaultValue: "Remove from Toolbar")
    )

    private var showsReorderControls = true

    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onPrimaryAction: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        moveUpButton.symbolPointSize = 10.5
        moveDownButton.symbolPointSize = 10.5
        actionButton.symbolPointSize = 12

        moveUpButton.onClick = { [weak self] in self?.onMoveUp?() }
        moveDownButton.onClick = { [weak self] in self?.onMoveDown?() }
        actionButton.onClick = { [weak self] in self?.onPrimaryAction?() }

        for subview: NSView in [
            dragHandleView,
            iconView,
            titleLabel,
            shortcutLabel,
            moveUpButton,
            moveDownButton,
            actionButton,
        ] {
            addSubview(subview)
        }
    }

    func configure(
        action: ToolbarActionID,
        isActiveList: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool,
        theme: ResolvedTheme
    ) {
        showsReorderControls = isActiveList
        dragHandleView.isHidden = !isActiveList
        dragHandleView.tintColor = theme.inkTertiary

        iconView.symbolName = action.symbolName
        iconView.tintColor = theme.inkPrimary
        iconView.accessibilityLabel = action.localizedTitle

        titleLabel.stringValue = action.localizedTitle
        titleLabel.textColor = theme.inkPrimary

        if let shortcutID = action.shortcutActionID {
            let display = AppState.shared.binding(for: shortcutID).displayString
            shortcutLabel.stringValue = display
            shortcutLabel.isHidden = display.isEmpty
        } else {
            shortcutLabel.stringValue = ""
            shortcutLabel.isHidden = true
        }
        shortcutLabel.textColor = theme.inkTertiary

        moveUpButton.isHidden = !isActiveList
        moveDownButton.isHidden = !isActiveList
        moveUpButton.isEnabled = canMoveUp
        moveDownButton.isEnabled = canMoveDown

        if isActiveList {
            actionButton.symbolName = "minus.circle"
            actionButton.toolTip = GotooL10n.text("toolbar.customizer.removeAction", defaultValue: "Remove from Toolbar")
        } else {
            actionButton.symbolName = "plus.circle"
            actionButton.toolTip = GotooL10n.text("toolbar.customizer.addAction", defaultValue: "Add to Toolbar")
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        var x: CGFloat = 8

        if showsReorderControls {
            dragHandleView.frame = NSRect(x: x, y: 0, width: 14, height: h)
            x += 18
        } else {
            dragHandleView.frame = .zero
        }

        iconView.frame = NSRect(x: x, y: 0, width: 18, height: h)
        x += 24

        let btnSize: CGFloat = 22
        let btnY = floor((h - btnSize) / 2)
        var rightX = w - 6

        rightX -= btnSize
        actionButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)

        if showsReorderControls {
            rightX -= 2 + btnSize
            moveDownButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)
            rightX -= 2 + btnSize
            moveUpButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)
        } else {
            moveUpButton.frame = .zero
            moveDownButton.frame = .zero
        }

        if !shortcutLabel.isHidden {
            let shortcutW: CGFloat = 52
            rightX -= 6 + shortcutW
            shortcutLabel.frame = NSRect(x: rightX, y: 0, width: shortcutW, height: h)
            rightX -= 6
        } else {
            shortcutLabel.frame = .zero
            rightX -= 6
        }

        titleLabel.frame = NSRect(x: x, y: 0, width: max(40, rightX - x), height: h)
    }
}

/// Native AppKit popover for customizing optional center-strip actions in `ToolbarView`.
@MainActor
public final class ToolbarCustomizerPopoverController: NSViewController, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate {

    public static let preferredPopoverSize = NSSize(width: 392, height: 486)
    private static let rowHeight: CGFloat = 30

    public var onDidClose: (() -> Void)?

    public var isShown: Bool { popover.isShown }

    private let popover = NSPopover()
    private let rootView = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("toolbar.customizer.title", defaultValue: "Customize Toolbar"),
        font: DesignTokens.fontTitle(14)
    )
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "toolbar.customizer.subtitle",
            defaultValue: "Drag or use Option+Up/Down to reorder active buttons."
        ),
        font: DesignTokens.fontSmall(11)
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let activeSectionLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11)
    )
    private let activeListCard = BackgroundView(frame: .zero)
    private let activeScrollView = NSScrollView(frame: .zero)
    private let activeTableView = ToolbarCustomizerTableView(frame: .zero)
    private let activeEmptyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "toolbar.customizer.activeEmpty",
            defaultValue: "No optional buttons pinned. Add actions below or reset defaults."
        ),
        font: DesignTokens.fontSmall(11),
        alignment: .center
    )

    private let availableSectionLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11)
    )
    private let availableListCard = BackgroundView(frame: .zero)
    private let availableScrollView = NSScrollView(frame: .zero)
    private let availableTableView = ToolbarCustomizerTableView(frame: .zero)
    private let availableEmptyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "toolbar.customizer.availableEmpty",
            defaultValue: "All optional actions are currently on the toolbar."
        ),
        font: DesignTokens.fontSmall(11),
        alignment: .center
    )

    private let footerDivider = HairlineView(frame: .zero)
    private let pinnedNoteLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "toolbar.customizer.pinnedNote",
            defaultValue: "Top-right panel switchers remain pinned."
        ),
        font: DesignTokens.fontMicro(10.5)
    )
    private let resetButton = GotooPillButton(
        title: GotooL10n.text("toolbar.customizer.resetDefault", defaultValue: "Reset to Default"),
        symbol: "arrow.counterclockwise",
        style: .neutral
    )
    private let doneButton = GotooPillButton(
        title: GotooL10n.text("toolbar.customizer.done", defaultValue: "Done"),
        style: .accent
    )

    private var activeActions: [ToolbarActionID] = []
    private var availableActions: [ToolbarActionID] = []
    private var observerIDs: [UUID] = []

    public init() {
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = self
        popover.contentSize = Self.preferredPopoverSize
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        rootView.frame = NSRect(origin: .zero, size: Self.preferredPopoverSize)
        view = rootView
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        reloadData()
        applyTheme()
    }

    public override func viewWillAppear() {
        super.viewWillAppear()
        startObserving()
        reloadData()
        applyTheme()
    }

    public override func viewWillDisappear() {
        super.viewWillDisappear()
        stopObserving()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        layoutSubviews()
    }

    public func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge = .minY) {
        loadViewIfNeeded()
        reloadData()
        applyTheme()
        popover.appearance = AppState.shared.resolvedTheme.appearance
        popover.contentSize = Self.preferredPopoverSize
        popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
    }

    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        stopObserving()
    }

    public func popoverDidClose(_ notification: Notification) {
        stopObserving()
        onDidClose?()
    }

    private func startObserving() {
        guard observerIDs.isEmpty else { return }
        observerIDs.append(
            AppState.shared.observe(.interactionSettings) { [weak self] in
                self?.reloadData()
            }
        )
        observerIDs.append(
            AppState.shared.observe(.theme) { [weak self] in
                self?.applyTheme()
            }
        )
        observerIDs.append(
            AppState.shared.observe(.shortcuts) { [weak self] in
                self?.reloadData()
            }
        )
    }

    private func stopObserving() {
        for id in observerIDs {
            AppState.shared.removeObserver(id)
        }
        observerIDs.removeAll()
    }

    private func setupViews() {
        configureTableView(activeTableView, in: activeScrollView, isActiveList: true)
        configureTableView(availableTableView, in: availableScrollView, isActiveList: false)

        activeTableView.registerForDraggedTypes([toolbarActionPasteboardType])
        activeTableView.setDraggingSourceOperationMask(.move, forLocal: true)
        activeTableView.onMoveSelectedUp = { [weak self] in self?.moveSelectedUp() }
        activeTableView.onMoveSelectedDown = { [weak self] in self?.moveSelectedDown() }
        activeTableView.onRemoveSelected = { [weak self] in self?.removeSelectedActiveAction() }

        availableTableView.doubleAction = #selector(availableTableDoubleClicked)
        availableTableView.target = self
        availableTableView.onActivateSelected = { [weak self] in self?.addSelectedAvailableAction() }

        activeListCard.cornerRadius = DesignTokens.radiusControl
        availableListCard.cornerRadius = DesignTokens.radiusControl
        activeListCard.addSubview(activeScrollView)
        activeListCard.addSubview(activeEmptyLabel)
        availableListCard.addSubview(availableScrollView)
        availableListCard.addSubview(availableEmptyLabel)

        resetButton.font = DesignTokens.fontSmall(11.5)
        resetButton.horizontalPadding = 10
        resetButton.verticalPadding = 3
        resetButton.target = self
        resetButton.action = #selector(resetButtonClicked)

        doneButton.font = DesignTokens.fontSmall(11.5)
        doneButton.horizontalPadding = 14
        doneButton.verticalPadding = 3
        doneButton.target = self
        doneButton.action = #selector(doneButtonClicked)

        for subview: NSView in [
            titleLabel,
            subtitleLabel,
            headerDivider,
            activeSectionLabel,
            activeListCard,
            availableSectionLabel,
            availableListCard,
            footerDivider,
            pinnedNoteLabel,
            resetButton,
            doneButton,
        ] {
            rootView.addSubview(subview)
        }
    }

    private func configureTableView(_ tableView: ToolbarCustomizerTableView, in scrollView: NSScrollView, isActiveList: Bool) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(isActiveList ? "activeAction" : "availableAction"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
    }

    public func reloadData() {
        let configured = ToolbarActionID.deduplicated(AppState.shared.settings.toolbarActionIDs)
        let activeSet = Set(configured)
        activeActions = configured
        availableActions = ToolbarActionID.allCases.filter { !activeSet.contains($0) }

        activeSectionLabel.stringValue = String(
            format: GotooL10n.text("toolbar.customizer.activeSection", defaultValue: "On Toolbar (%lld)"),
            Int64(activeActions.count)
        )
        availableSectionLabel.stringValue = String(
            format: GotooL10n.text("toolbar.customizer.availableSection", defaultValue: "Available Actions (%lld)"),
            Int64(availableActions.count)
        )
        activeEmptyLabel.isHidden = !activeActions.isEmpty
        availableEmptyLabel.isHidden = !availableActions.isEmpty
        resetButton.isEnabled = (activeActions != ToolbarActionID.defaultOrder)

        activeTableView.reloadData()
        availableTableView.reloadData()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        popover.appearance = theme.appearance
        rootView.backgroundColor = theme.surfaceBackground

        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        headerDivider.lineColor = theme.hairline
        footerDivider.lineColor = theme.hairline

        activeSectionLabel.textColor = theme.inkSecondary
        availableSectionLabel.textColor = theme.inkSecondary
        activeEmptyLabel.textColor = theme.inkTertiary
        availableEmptyLabel.textColor = theme.inkTertiary
        pinnedNoteLabel.textColor = theme.inkTertiary

        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        for card in [activeListCard, availableListCard] {
            card.backgroundColor = theme.controlBg
            card.borderWidth = borderWidth
            card.borderColor = borderColor
        }

        activeTableView.reloadData()
        availableTableView.reloadData()
        resetButton.needsDisplay = true
        doneButton.needsDisplay = true
    }

    private func layoutSubviews() {
        let w = rootView.bounds.width
        let h = rootView.bounds.height
        let padX: CGFloat = 14
        let contentW = max(120, w - padX * 2)

        // Non-flipped coordinate system (y = 0 at bottom)
        let footerH: CGFloat = 52
        footerDivider.frame = NSRect(x: 0, y: footerH, width: w, height: DesignTokens.strokeHairline)

        let doneW = max(62, ceil(doneButton.intrinsicContentSize.width) + 8)
        let resetW = max(116, ceil(resetButton.intrinsicContentSize.width) + 8)
        let btnH: CGFloat = 24
        let btnY: CGFloat = 10
        doneButton.frame = NSRect(x: w - padX - doneW, y: btnY, width: doneW, height: btnH)
        resetButton.frame = NSRect(x: padX, y: btnY, width: resetW, height: btnH)
        pinnedNoteLabel.frame = NSRect(x: padX, y: btnY + btnH + 2, width: contentW, height: 14)

        let headerTop = h - 12
        titleLabel.frame = NSRect(x: padX, y: headerTop - 20, width: contentW, height: 20)
        subtitleLabel.frame = NSRect(x: padX, y: headerTop - 36, width: contentW, height: 15)
        let headerDividerY = headerTop - 44
        headerDivider.frame = NSRect(x: 0, y: headerDividerY, width: w, height: DesignTokens.strokeHairline)

        let bodyTop = headerDividerY - 10
        let bodyBottom = footerH + 10
        let totalBodyH = max(140, bodyTop - bodyBottom)
        let labelH: CGFloat = 16
        let sectionGap: CGFloat = 10
        let listTotalH = max(80, totalBodyH - labelH * 2 - 8 - sectionGap)
        let activeListH = floor(listTotalH * 0.52)
        let availableListH = max(40, listTotalH - activeListH)

        activeSectionLabel.frame = NSRect(x: padX, y: bodyTop - labelH, width: contentW, height: labelH)
        let activeCardY = activeSectionLabel.frame.minY - 4 - activeListH
        activeListCard.frame = NSRect(x: padX, y: activeCardY, width: contentW, height: activeListH)
        activeScrollView.frame = activeListCard.bounds.insetBy(dx: 2, dy: 2)
        activeEmptyLabel.frame = activeListCard.bounds.insetBy(dx: 12, dy: 0)
        if let col = activeTableView.tableColumns.first {
            col.width = max(80, activeScrollView.bounds.width)
        }

        availableSectionLabel.frame = NSRect(x: padX, y: activeCardY - sectionGap - labelH, width: contentW, height: labelH)
        let availableCardY = max(bodyBottom, availableSectionLabel.frame.minY - 4 - availableListH)
        availableListCard.frame = NSRect(x: padX, y: availableCardY, width: contentW, height: max(40, availableSectionLabel.frame.minY - 4 - availableCardY))
        availableScrollView.frame = availableListCard.bounds.insetBy(dx: 2, dy: 2)
        availableEmptyLabel.frame = availableListCard.bounds.insetBy(dx: 12, dy: 0)
        if let col = availableTableView.tableColumns.first {
            col.width = max(80, availableScrollView.bounds.width)
        }
    }

    // MARK: - Actions & Mutations

    public func addAction(_ action: ToolbarActionID) {
        AppState.shared.updateSettings { settings in
            settings.addToolbarAction(action)
        }
        reloadData()
        if let idx = activeActions.firstIndex(of: action) {
            activeTableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            activeTableView.scrollRowToVisible(idx)
        }
    }

    public func removeAction(_ action: ToolbarActionID) {
        AppState.shared.updateSettings { settings in
            settings.removeToolbarAction(action)
        }
        reloadData()
    }

    public func moveAction(from sourceIndex: Int, to destinationIndex: Int) {
        guard activeActions.indices.contains(sourceIndex),
            activeActions.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        AppState.shared.updateSettings { settings in
            settings.moveToolbarAction(from: sourceIndex, to: destinationIndex)
        }
        reloadData()
        activeTableView.selectRowIndexes(IndexSet(integer: destinationIndex), byExtendingSelection: false)
        activeTableView.scrollRowToVisible(destinationIndex)
    }

    public func moveSelectedUp() {
        let row = activeTableView.selectedRow
        guard row > 0, activeActions.indices.contains(row) else { return }
        moveAction(from: row, to: row - 1)
    }

    public func moveSelectedDown() {
        let row = activeTableView.selectedRow
        guard row >= 0, row + 1 < activeActions.count else { return }
        moveAction(from: row, to: row + 1)
    }

    public func resetToDefault() {
        AppState.shared.updateSettings { settings in
            settings.resetToolbarActionsToDefault()
        }
        reloadData()
    }

    private func removeSelectedActiveAction() {
        let row = activeTableView.selectedRow
        guard activeActions.indices.contains(row) else { return }
        let action = activeActions[row]
        removeAction(action)
        if !activeActions.isEmpty {
            let nextRow = min(row, activeActions.count - 1)
            activeTableView.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        }
    }

    private func addSelectedAvailableAction() {
        let row = availableTableView.selectedRow
        guard availableActions.indices.contains(row) else { return }
        addAction(availableActions[row])
    }

    @objc private func availableTableDoubleClicked() {
        let row = availableTableView.clickedRow
        guard availableActions.indices.contains(row) else { return }
        addAction(availableActions[row])
    }

    @objc private func resetButtonClicked() {
        resetToDefault()
    }

    @objc private func doneButtonClicked() {
        closePopover()
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === activeTableView {
            return activeActions.count
        }
        return availableActions.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let isActiveList = (tableView === activeTableView)
        let list = isActiveList ? activeActions : availableActions
        guard list.indices.contains(row) else { return nil }
        let action = list[row]

        let identifier = NSUserInterfaceItemIdentifier(isActiveList ? "ToolbarCustomizerActiveCell" : "ToolbarCustomizerAvailableCell")
        let cell: ToolbarCustomizerRowCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? ToolbarCustomizerRowCellView {
            cell = reused
        } else {
            cell = ToolbarCustomizerRowCellView(frame: .zero)
            cell.identifier = identifier
        }

        cell.configure(
            action: action,
            isActiveList: isActiveList,
            canMoveUp: isActiveList && row > 0,
            canMoveDown: isActiveList && row + 1 < list.count,
            theme: AppState.shared.resolvedTheme
        )
        if isActiveList {
            cell.onMoveUp = { [weak self] in
                guard let self, let currentIdx = self.activeActions.firstIndex(of: action), currentIdx > 0 else { return }
                self.moveAction(from: currentIdx, to: currentIdx - 1)
            }
            cell.onMoveDown = { [weak self] in
                guard let self, let currentIdx = self.activeActions.firstIndex(of: action), currentIdx + 1 < self.activeActions.count else { return }
                self.moveAction(from: currentIdx, to: currentIdx + 1)
            }
            cell.onPrimaryAction = { [weak self] in
                self?.removeAction(action)
            }
        } else {
            cell.onMoveUp = nil
            cell.onMoveDown = nil
            cell.onPrimaryAction = { [weak self] in
                self?.addAction(action)
            }
        }
        return cell
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard tableView === activeTableView, activeActions.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(activeActions[row].rawValue, forType: toolbarActionPasteboardType)
        return item
    }

    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard tableView === activeTableView else { return [] }
        if dropOperation == .on {
            tableView.setDropRow(row, dropOperation: .above)
        }
        return .move
    }

    public func tableView(
        _ tableView: NSTableView,
        acceptDrop info: any NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard tableView === activeTableView,
            let rawID = info.draggingPasteboard.string(forType: toolbarActionPasteboardType),
            let action = ToolbarActionID(rawValue: rawID),
            let sourceIndex = activeActions.firstIndex(of: action)
        else { return false }

        let targetIndex = sourceIndex < row ? max(0, row - 1) : min(activeActions.count - 1, row)
        guard sourceIndex != targetIndex else { return false }
        moveAction(from: sourceIndex, to: targetIndex)
        return true
    }

    // MARK: - Testing Accessors

    internal var activeActionIDsForTesting: [ToolbarActionID] { activeActions }
    internal var availableActionIDsForTesting: [ToolbarActionID] { availableActions }
    internal var resetButtonForTesting: GotooPillButton { resetButton }
    internal func selectActiveRowForTesting(_ row: Int) {
        guard activeActions.indices.contains(row) else { return }
        activeTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
}
