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
internal final class ToolbarCustomizerRowCellView: NSTableCellView, TextScaleResponsive {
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

    internal var dragHandleViewForTesting: GotooCenteredSymbolView { dragHandleView }
    internal var iconViewForTesting: GotooCenteredSymbolView { iconView }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var shortcutLabelForTesting: NSTextField { shortcutLabel }
    internal var moveUpButtonForTesting: IconToolButton { moveUpButton }
    internal var moveDownButtonForTesting: IconToolButton { moveDownButton }
    internal var actionButtonForTesting: IconToolButton { actionButton }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        dragHandleView.setAccessibilityElement(false)
        iconView.setAccessibilityElement(false)
        iconView.accessibilityLabel = nil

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
        applyTextScale()
    }

    func applyTextScale() {
        titleLabel.font = DesignTokens.fontBody(12.5)
        shortcutLabel.font = DesignTokens.fontMonoDigits(10.5)
        dragHandleView.pointSize = DesignTokens.scaledDimension(10.5)
        iconView.pointSize = DesignTokens.scaledDimension(13)
        moveUpButton.symbolPointSize = DesignTokens.scaledDimension(10.5)
        moveDownButton.symbolPointSize = DesignTokens.scaledDimension(10.5)
        actionButton.symbolPointSize = DesignTokens.scaledDimension(12)
        needsLayout = true
    }

    func configure(
        action: ToolbarActionID,
        isActiveList: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool,
        theme: ResolvedTheme
    ) {
        applyTextScale()
        showsReorderControls = isActiveList
        dragHandleView.isHidden = !isActiveList
        dragHandleView.tintColor = theme.inkTertiary
        dragHandleView.setAccessibilityElement(false)

        iconView.symbolName = action.symbolName
        iconView.tintColor = theme.inkPrimary
        iconView.accessibilityLabel = nil
        iconView.setAccessibilityElement(false)

        let actionTitle = action.localizedTitle
        titleLabel.stringValue = actionTitle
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

        let moveUpLabel = "\(GotooL10n.text("toolbar.customizer.moveUp", defaultValue: "Move Up")): \(actionTitle)"
        let moveDownLabel = "\(GotooL10n.text("toolbar.customizer.moveDown", defaultValue: "Move Down")): \(actionTitle)"
        moveUpButton.isHidden = !isActiveList
        moveDownButton.isHidden = !isActiveList
        moveUpButton.isEnabled = canMoveUp
        moveDownButton.isEnabled = canMoveDown
        moveUpButton.toolTip = moveUpLabel
        moveUpButton.setAccessibilityLabel(moveUpLabel)
        moveDownButton.toolTip = moveDownLabel
        moveDownButton.setAccessibilityLabel(moveDownLabel)

        if isActiveList {
            let removeLabel = "\(GotooL10n.text("toolbar.customizer.removeAction", defaultValue: "Remove from Toolbar")): \(actionTitle)"
            actionButton.symbolName = "minus.circle"
            actionButton.toolTip = removeLabel
            actionButton.setAccessibilityLabel(removeLabel)
        } else {
            let addLabel = "\(GotooL10n.text("toolbar.customizer.addAction", defaultValue: "Add to Toolbar")): \(actionTitle)"
            actionButton.symbolName = "plus.circle"
            actionButton.toolTip = addLabel
            actionButton.setAccessibilityLabel(addLabel)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let padLeft = DesignTokens.scaledDimension(8)
        let padRight = DesignTokens.scaledDimension(6)
        var x = padLeft

        if showsReorderControls {
            let dragW = DesignTokens.scaledDimension(14)
            dragHandleView.frame = NSRect(x: x, y: 0, width: dragW, height: h)
            x += DesignTokens.scaledDimension(18)
        } else {
            dragHandleView.frame = .zero
        }

        let iconW = DesignTokens.scaledDimension(18)
        iconView.frame = NSRect(x: x, y: 0, width: iconW, height: h)
        x += DesignTokens.scaledDimension(24)

        let btnSize = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        let btnGap = max(2, DesignTokens.scaledDimension(2))
        let btnY = floor((h - btnSize) / 2)
        var rightX = w - padRight

        rightX -= btnSize
        actionButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)

        if showsReorderControls {
            rightX -= btnGap + btnSize
            moveDownButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)
            rightX -= btnGap + btnSize
            moveUpButton.frame = NSRect(x: rightX, y: btnY, width: btnSize, height: btnSize)
        } else {
            moveUpButton.frame = .zero
            moveDownButton.frame = .zero
        }

        let labelGap = DesignTokens.scaledDimension(6)
        if !shortcutLabel.isHidden {
            let baseShortcutW = DesignTokens.scaledDimension(52)
            let measuredShortcutW = ceil(shortcutLabel.intrinsicContentSize.width) + DesignTokens.scaledDimension(4)
            let maxShortcutW = max(baseShortcutW, floor(max(0, rightX - x - labelGap * 2 - DesignTokens.scaledDimension(60))))
            let shortcutW = min(maxShortcutW, max(baseShortcutW, measuredShortcutW))
            rightX -= labelGap + shortcutW
            shortcutLabel.frame = NSRect(x: rightX, y: 0, width: shortcutW, height: h)
            rightX -= labelGap
        } else {
            shortcutLabel.frame = .zero
            rightX -= labelGap
        }

        titleLabel.frame = NSRect(x: x, y: 0, width: max(40, rightX - x), height: h)
    }
}

/// Native AppKit popover for customizing optional center-strip actions in `ToolbarView`.
@MainActor
public final class ToolbarCustomizerPopoverController: NSViewController, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate, TextScaleResponsive {

    public static let preferredPopoverSize = NSSize(width: 392, height: 486)
    private static let baseRowHeight: CGFloat = 30

    public var onDidClose: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public var isShown: Bool { popover.isShown }

    private let popover = NSPopover()
    private let rootView = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("toolbar.customizer.title", defaultValue: "Customize Toolbar"),
        font: DesignTokens.fontTitle(14)
    )
    private let subtitleLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "toolbar.customizer.subtitle",
            defaultValue: "Drag or use Option+Up/Down to reorder active buttons."
        )
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let activeSectionLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11)
    )
    private let activeListCard = BackgroundView(frame: .zero)
    private let activeScrollView = NSScrollView(frame: .zero)
    private let activeTableView = ToolbarCustomizerTableView(frame: .zero)
    private let activeEmptyLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "toolbar.customizer.activeEmpty",
            defaultValue: "No optional buttons pinned. Add actions below or reset defaults."
        )
    )

    private let availableSectionLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSection(11)
    )
    private let availableListCard = BackgroundView(frame: .zero)
    private let availableScrollView = NSScrollView(frame: .zero)
    private let availableTableView = ToolbarCustomizerTableView(frame: .zero)
    private let availableEmptyLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "toolbar.customizer.availableEmpty",
            defaultValue: "All optional actions are currently on the toolbar."
        )
    )

    private let footerDivider = HairlineView(frame: .zero)
    private let pinnedNoteLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "toolbar.customizer.pinnedNote",
            defaultValue: "Top-right panel switchers remain pinned."
        )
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
    private weak var triggerPositioningView: NSView?
    private weak var previousFirstResponder: NSResponder?
    private weak var previousFirstResponderWindow: NSWindow?
    internal var screenVisibleFrameOverrideForTesting: NSRect?

    public init() {
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = self
        popover.contentSize = resolvedPopoverSize(for: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        rootView.frame = NSRect(origin: .zero, size: resolvedPopoverSize(for: nil))
        view = rootView
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        applyTextScale()
        reloadData()
        applyTheme()
    }

    public override func viewWillAppear() {
        super.viewWillAppear()
        startObserving()
        applyTextScale()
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
        triggerPositioningView = positioningView
        previousFirstResponder = positioningView.window?.firstResponder
        previousFirstResponderWindow = positioningView.window

        loadViewIfNeeded()
        applyTextScale()
        reloadData()
        applyTheme()
        popover.appearance = AppState.shared.resolvedTheme.appearance
        popover.contentSize = resolvedPopoverSize(for: positioningView)
        popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
        rebuildKeyViewLoop(assignInitialFocus: true)
    }

    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        stopObserving()
    }

    public func popoverDidClose(_ notification: Notification) {
        stopObserving()
        restoreFocusAfterClose()
        onDidClose?()
    }

    private static func fontLineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private static func resolvedRowHeight() -> CGFloat {
        let scaledBase = DesignTokens.scaledDimension(baseRowHeight)
        let minForButtons = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24)) + 6
        let titleLineH = fontLineHeight(DesignTokens.fontBody(12.5)) + 8
        return max(scaledBase, minForButtons, titleLineH)
    }

    private func resolvedPopoverSize(for anchorView: NSView? = nil) -> NSSize {
        let targetW = DesignTokens.scaledDimension(Self.preferredPopoverSize.width)
        let targetH = DesignTokens.scaledDimension(Self.preferredPopoverSize.height)
        let visibleFrame =
            screenVisibleFrameOverrideForTesting
            ?? anchorView?.window?.screen?.visibleFrame
            ?? (isViewLoaded ? view.window?.screen?.visibleFrame : nil)
            ?? NSScreen.main?.visibleFrame
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return NSSize(width: targetW, height: targetH)
        }
        let margin: CGFloat = 24
        let maxW = max(240, floor(visibleFrame.width - margin))
        let maxH = max(260, floor(visibleFrame.height - margin))
        return NSSize(width: min(targetW, maxW), height: min(targetH, maxH))
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(14)
        subtitleLabel.font = DesignTokens.fontSmall(11)
        activeSectionLabel.font = DesignTokens.fontSection(11)
        availableSectionLabel.font = DesignTokens.fontSection(11)
        activeEmptyLabel.font = DesignTokens.fontSmall(11)
        availableEmptyLabel.font = DesignTokens.fontSmall(11)
        pinnedNoteLabel.font = DesignTokens.fontMicro(10.5)
        resetButton.font = DesignTokens.fontSmall(11.5)
        resetButton.symbolPointSize = DesignTokens.scaledDimension(11.5)
        doneButton.font = DesignTokens.fontSmall(11.5)

        let rowH = Self.resolvedRowHeight()
        let intercellH = max(2, DesignTokens.scaledDimension(2))
        for tableView in [activeTableView, availableTableView] {
            tableView.rowHeight = rowH
            tableView.intercellSpacing = NSSize(width: 0, height: intercellH)
            let count = tableView.numberOfRows
            if count > 0 {
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<count))
            }
            tableView.enumerateAvailableRowViews { rowView, _ in
                rowView.needsLayout = true
                for col in 0..<rowView.numberOfColumns {
                    if let cell = rowView.view(atColumn: col) as? ToolbarCustomizerRowCellView {
                        cell.applyTextScale()
                    }
                }
            }
        }

        let targetSize = resolvedPopoverSize(for: triggerPositioningView)
        popover.contentSize = targetSize
        if isViewLoaded {
            if !popover.isShown {
                rootView.frame.size = targetSize
            }
            layoutSubviews()
            rootView.needsLayout = true
            activeTableView.reloadData()
            availableTableView.reloadData()
        }
    }

    private func preferredInitialFocusView() -> NSView {
        if !activeActions.isEmpty {
            return activeTableView
        }
        if !availableActions.isEmpty {
            return availableTableView
        }
        if resetButton.isEnabled {
            return resetButton
        }
        return doneButton
    }

    @discardableResult
    internal func rebuildKeyViewLoop(assignInitialFocus: Bool = false) -> [NSView] {
        guard isViewLoaded else { return [] }
        let preferred = preferredInitialFocusView()
        let loop = GotooKeyViewLoop.rebuild(
            in: view.window,
            orderedRoots: [rootView],
            preferredInitialFirstResponder: preferred
        )
        if assignInitialFocus, let targetWindow = view.window {
            let focusTarget = targetWindow.initialFirstResponder ?? preferred
            targetWindow.makeFirstResponder(focusTarget)
        }
        return loop
    }

    private func restoreFocusAfterClose() {
        let triggerView = triggerPositioningView
        let prevResponder = previousFirstResponder
        let prevWindow = previousFirstResponderWindow
        triggerPositioningView = nil
        previousFirstResponder = nil
        previousFirstResponderWindow = nil

        if let triggerView, let targetWindow = triggerView.window {
            if triggerView.acceptsFirstResponder && targetWindow.makeFirstResponder(triggerView) {
                return
            }
            if let prevView = prevResponder as? NSView, prevView.window === targetWindow {
                _ = targetWindow.makeFirstResponder(prevView)
                return
            }
            if let prevResponder, prevWindow === targetWindow {
                _ = targetWindow.makeFirstResponder(prevResponder)
                return
            }
            return
        }

        if let prevView = prevResponder as? NSView, let targetWindow = prevView.window {
            _ = targetWindow.makeFirstResponder(prevView)
        }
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
        subtitleLabel.font = DesignTokens.fontSmall(11)
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 0

        activeEmptyLabel.font = DesignTokens.fontSmall(11)
        activeEmptyLabel.alignment = .center
        activeEmptyLabel.lineBreakMode = .byWordWrapping
        activeEmptyLabel.maximumNumberOfLines = 0

        availableEmptyLabel.font = DesignTokens.fontSmall(11)
        availableEmptyLabel.alignment = .center
        availableEmptyLabel.lineBreakMode = .byWordWrapping
        availableEmptyLabel.maximumNumberOfLines = 0

        pinnedNoteLabel.font = DesignTokens.fontMicro(10.5)
        pinnedNoteLabel.lineBreakMode = .byWordWrapping
        pinnedNoteLabel.maximumNumberOfLines = 0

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
        tableView.rowHeight = Self.resolvedRowHeight()
        tableView.intercellSpacing = NSSize(width: 0, height: max(2, DesignTokens.scaledDimension(2)))
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self

        let sectionLabel = isActiveList ? activeSectionLabel : availableSectionLabel
        let fallbackLabel =
            isActiveList
            ? String(format: GotooL10n.text("toolbar.customizer.activeSection", defaultValue: "On Toolbar (%lld)"), Int64(activeActions.count))
            : String(format: GotooL10n.text("toolbar.customizer.availableSection", defaultValue: "Available Actions (%lld)"), Int64(availableActions.count))
        GotooAccessibilityHelpers.associateLabel(sectionLabel, with: tableView, fallbackLabel: fallbackLabel)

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
        GotooAccessibilityHelpers.associateLabel(activeSectionLabel, with: activeTableView)
        GotooAccessibilityHelpers.associateLabel(availableSectionLabel, with: availableTableView)

        activeEmptyLabel.isHidden = !activeActions.isEmpty
        availableEmptyLabel.isHidden = !availableActions.isEmpty
        resetButton.isEnabled = (activeActions != ToolbarActionID.defaultOrder)

        activeTableView.reloadData()
        availableTableView.reloadData()
        rebuildKeyViewLoop(assignInitialFocus: false)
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

    private static func measuredSingleLineHeight(for label: NSTextField, baseHeight: CGFloat) -> CGFloat {
        let fontH = label.font.map { fontLineHeight($0) + 2 } ?? 0
        let intrinsicH = ceil(label.intrinsicContentSize.height)
        return max(DesignTokens.scaledDimension(baseHeight), fontH, intrinsicH)
    }

    private static func measuredWrappingHeight(for label: NSTextField, width: CGFloat, baseHeight: CGFloat) -> CGFloat {
        let safeW = max(40, width)
        let fittedH = ceil(label.sizeThatFits(NSSize(width: safeW, height: .greatestFiniteMagnitude)).height)
        let fontH = label.font.map { fontLineHeight($0) + 2 } ?? 0
        return max(DesignTokens.scaledDimension(baseHeight), fontH, fittedH)
    }

    private func layoutSubviews() {
        let w = rootView.bounds.width
        let h = rootView.bounds.height
        let padX = DesignTokens.scaledDimension(14)
        let contentW = max(120, w - padX * 2)

        // Non-flipped coordinate system (y = 0 at bottom)
        let btnY = DesignTokens.scaledDimension(10)
        let btnH = max(
            DesignTokens.minPointerTarget,
            DesignTokens.scaledDimension(24),
            ceil(resetButton.intrinsicContentSize.height),
            ceil(doneButton.intrinsicContentSize.height)
        )
        let buttonPadExtra = DesignTokens.scaledDimension(8)
        let buttonGap = DesignTokens.scaledDimension(8)
        let doneW = min(
            max(DesignTokens.scaledDimension(62), ceil(doneButton.intrinsicContentSize.width) + buttonPadExtra),
            max(DesignTokens.scaledDimension(62), floor(contentW * 0.4))
        )
        let maxResetW = max(DesignTokens.scaledDimension(80), contentW - doneW - buttonGap)
        let resetW = min(
            maxResetW,
            max(DesignTokens.scaledDimension(116), ceil(resetButton.intrinsicContentSize.width) + buttonPadExtra)
        )
        let pinnedNoteGap = DesignTokens.scaledDimension(2)
        let pinnedNoteH = Self.measuredWrappingHeight(for: pinnedNoteLabel, width: contentW, baseHeight: 14)
        let footerTopPad = DesignTokens.scaledDimension(4)
        let footerH = max(
            DesignTokens.scaledDimension(52),
            btnY + btnH + pinnedNoteGap + pinnedNoteH + footerTopPad
        )
        footerDivider.frame = NSRect(x: 0, y: footerH, width: w, height: DesignTokens.strokeHairline)

        doneButton.frame = NSRect(x: w - padX - doneW, y: btnY, width: doneW, height: btnH)
        resetButton.frame = NSRect(x: padX, y: btnY, width: resetW, height: btnH)
        pinnedNoteLabel.frame = NSRect(x: padX, y: btnY + btnH + pinnedNoteGap, width: contentW, height: pinnedNoteH)

        let headerTopPad = DesignTokens.scaledDimension(12)
        let headerTop = h - headerTopPad
        let titleH = Self.measuredSingleLineHeight(for: titleLabel, baseHeight: 20)
        let subtitleGap = DesignTokens.scaledDimension(1)
        let subtitleH = Self.measuredWrappingHeight(for: subtitleLabel, width: contentW, baseHeight: 15)
        let headerBottomPad = DesignTokens.scaledDimension(8)

        titleLabel.frame = NSRect(x: padX, y: headerTop - titleH, width: contentW, height: titleH)
        subtitleLabel.frame = NSRect(x: padX, y: titleLabel.frame.minY - subtitleGap - subtitleH, width: contentW, height: subtitleH)
        let headerDividerY = subtitleLabel.frame.minY - headerBottomPad
        headerDivider.frame = NSRect(x: 0, y: headerDividerY, width: w, height: DesignTokens.strokeHairline)

        let bodyMargin = DesignTokens.scaledDimension(10)
        let bodyTop = headerDividerY - bodyMargin
        let bodyBottom = footerH + bodyMargin
        let totalBodyH = max(120, bodyTop - bodyBottom)
        let labelH = max(
            Self.measuredSingleLineHeight(for: activeSectionLabel, baseHeight: 16),
            Self.measuredSingleLineHeight(for: availableSectionLabel, baseHeight: 16)
        )
        let labelToCardGap = DesignTokens.scaledDimension(4)
        let sectionGap = DesignTokens.scaledDimension(10)
        let listTotalH = max(80, totalBodyH - labelH * 2 - labelToCardGap * 2 - sectionGap)
        let activeListH = floor(listTotalH * 0.52)
        let availableListH = max(40, listTotalH - activeListH)

        activeSectionLabel.frame = NSRect(x: padX, y: bodyTop - labelH, width: contentW, height: labelH)
        let activeCardY = activeSectionLabel.frame.minY - labelToCardGap - activeListH
        activeListCard.frame = NSRect(x: padX, y: activeCardY, width: contentW, height: activeListH)
        activeScrollView.frame = activeListCard.bounds.insetBy(dx: 2, dy: 2)
        layoutEmptyLabel(activeEmptyLabel, in: activeListCard.bounds)
        if let col = activeTableView.tableColumns.first {
            col.width = max(80, activeScrollView.bounds.width)
        }

        availableSectionLabel.frame = NSRect(x: padX, y: activeCardY - sectionGap - labelH, width: contentW, height: labelH)
        let availableCardY = max(bodyBottom, availableSectionLabel.frame.minY - labelToCardGap - availableListH)
        availableListCard.frame = NSRect(
            x: padX,
            y: availableCardY,
            width: contentW,
            height: max(40, availableSectionLabel.frame.minY - labelToCardGap - availableCardY)
        )
        availableScrollView.frame = availableListCard.bounds.insetBy(dx: 2, dy: 2)
        layoutEmptyLabel(availableEmptyLabel, in: availableListCard.bounds)
        if let col = availableTableView.tableColumns.first {
            col.width = max(80, availableScrollView.bounds.width)
        }
    }

    private func layoutEmptyLabel(_ label: NSTextField, in cardBounds: NSRect) {
        let insetX = DesignTokens.scaledDimension(12)
        let insetY = DesignTokens.scaledDimension(6)
        let availW = max(40, cardBounds.width - insetX * 2)
        let availH = max(20, cardBounds.height - insetY * 2)
        let measuredH = Self.measuredWrappingHeight(for: label, width: availW, baseHeight: 16)
        let labelH = min(availH, measuredH)
        let y = floor((cardBounds.height - labelH) / 2)
        label.frame = NSRect(x: insetX, y: y, width: availW, height: labelH)
    }

    // MARK: - Actions & Mutations

    public func addAction(_ action: ToolbarActionID) {
        let wasActive = activeActions.contains(action)
        AppState.shared.updateSettings { settings in
            settings.addToolbarAction(action)
        }
        reloadData()
        if let idx = activeActions.firstIndex(of: action) {
            activeTableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            activeTableView.scrollRowToVisible(idx)
        }
        if !wasActive {
            let prefix = GotooL10n.text("toolbar.customizer.addAction", defaultValue: "Add to Toolbar")
            announcementService.announceStatus(
                "\(prefix): \(action.localizedTitle)",
                severity: .success,
                element: view.window
            )
        }
    }

    public func removeAction(_ action: ToolbarActionID) {
        let wasActive = activeActions.contains(action)
        AppState.shared.updateSettings { settings in
            settings.removeToolbarAction(action)
        }
        reloadData()
        if wasActive {
            let prefix = GotooL10n.text("toolbar.customizer.removeAction", defaultValue: "Remove from Toolbar")
            announcementService.announceStatus(
                "\(prefix): \(action.localizedTitle)",
                severity: .success,
                element: view.window
            )
        }
    }

    public func moveAction(from sourceIndex: Int, to destinationIndex: Int) {
        guard activeActions.indices.contains(sourceIndex),
            activeActions.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let movedAction = activeActions[sourceIndex]
        AppState.shared.updateSettings { settings in
            settings.moveToolbarAction(from: sourceIndex, to: destinationIndex)
        }
        reloadData()
        activeTableView.selectRowIndexes(IndexSet(integer: destinationIndex), byExtendingSelection: false)
        activeTableView.scrollRowToVisible(destinationIndex)
        let directionLabel =
            destinationIndex < sourceIndex
            ? GotooL10n.text("toolbar.customizer.moveUp", defaultValue: "Move Up")
            : GotooL10n.text("toolbar.customizer.moveDown", defaultValue: "Move Down")
        announcementService.announceStatus(
            "\(directionLabel): \(movedAction.localizedTitle)",
            severity: .success,
            element: view.window
        )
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
        announcementService.announceStatus(
            GotooL10n.text("toolbar.customizer.resetDefault", defaultValue: "Reset to Default"),
            severity: .success,
            element: view.window
        )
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
    internal var doneButtonForTesting: GotooPillButton { doneButton }
    internal var activeTableViewForTesting: NSTableView { activeTableView }
    internal var availableTableViewForTesting: NSTableView { availableTableView }
    internal var activeSectionLabelForTesting: NSTextField { activeSectionLabel }
    internal var availableSectionLabelForTesting: NSTextField { availableSectionLabel }
    internal var activeEmptyLabelForTesting: NSTextField { activeEmptyLabel }
    internal var availableEmptyLabelForTesting: NSTextField { availableEmptyLabel }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var pinnedNoteLabelForTesting: NSTextField { pinnedNoteLabel }
    internal var activeScrollViewForTesting: NSScrollView { activeScrollView }
    internal var availableScrollViewForTesting: NSScrollView { availableScrollView }
    internal var activeListCardForTesting: BackgroundView { activeListCard }
    internal var availableListCardForTesting: BackgroundView { availableListCard }
    internal var popoverContentSizeForTesting: NSSize { popover.contentSize }
    internal func rowCellForTesting(isActiveList: Bool, row: Int) -> ToolbarCustomizerRowCellView? {
        let table = isActiveList ? activeTableView : availableTableView
        let column = table.tableColumns.first
        return tableView(table, viewFor: column, row: row) as? ToolbarCustomizerRowCellView
    }
    internal func selectActiveRowForTesting(_ row: Int) {
        guard activeActions.indices.contains(row) else { return }
        activeTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
}
