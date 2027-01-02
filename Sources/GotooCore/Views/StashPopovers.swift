import AppKit
import Foundation

// MARK: - 智能上下悬浮位置引擎与触发枚举（复用通用 HoverMenuEngine）

public typealias StashHoverDirection = HoverMenuDirection
public typealias StashHoverHorizontalAlignment = HoverMenuHorizontalAlignment
public typealias StashHoverPanelPlacement = HoverMenuPanelPlacement
public typealias StashHoverResizableContent = HoverMenuResizableContent
public typealias StashHoverKeyboardNavigable = HoverMenuKeyboardNavigable
public typealias StashMenuActionItem = HoverMenuActionItem
public typealias StashMenuActionSection = HoverMenuActionSection
public typealias StashHoverActionRowView = HoverActionRowView
public typealias StashHoverActionMenuController = HoverActionMenuController

public enum StashHoverTrigger: Equatable, Hashable, Sendable {
    case files
    case smartClassify
    case putHere
    case more
}

// MARK: - 暂存架悬浮加载态占位视图

@MainActor
public final class StashHoverLoadingController: NSViewController {

    private let message: String
    private let symbolName: String
    private let announcementService: AccessibilityAnnouncementService

    public init(
        message: String = GotooL10n.text("stash.popover.smartClassify.analyzing", defaultValue: "Analyzing Smart Organize suggestions…"),
        symbol: String = "wand.and.stars",
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.message = message
        self.symbolName = symbol
        self.announcementService = announcementService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let size = NSSize(width: 248, height: 52)
        let root = FlippedView(frame: NSRect(origin: .zero, size: size))
        let theme = AppState.shared.resolvedTheme

        let icon = GotooCenteredSymbolView(
            symbol: symbolName,
            pointSize: 13.5,
            weight: .medium,
            tintColor: theme.accent
        )
        icon.frame = NSRect(x: 16, y: 0, width: 20, height: size.height)
        root.addSubview(icon)

        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            message,
            font: DesignTokens.fontMedium(12),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        lbl.textColor = theme.inkPrimary
        lbl.frame = NSRect(x: 42, y: 0, width: size.width - 56, height: size.height)
        root.addSubview(lbl)

        self.view = root
        self.preferredContentSize = size
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        announcementService.announce(
            message,
            priority: .medium,
            channel: .stash,
            element: view.window ?? view
        )
    }
}

private final class StashKeyLoopContainerView: NSView {
    var onDidMoveToWindow: (() -> Void)?

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.autorecalculatesKeyViewLoop = false
        onDidMoveToWindow?()
    }
}

// MARK: - 暂存架文件列表行视图（支持悬停高亮、整行定位、单行拖出、快捷操作）

@MainActor
internal final class StashHoverFileRowView: GotooFocusableView, NSDraggingSource {

    let item: StashItem
    let rowIndex: Int
    let rowWidth: CGFloat

    var isKeyboardSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    var onHoverChanged: ((Bool) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var onReveal: ((FileEntry) -> Void)?
    var onMove: ((FileEntry) -> Void)?
    var onCopy: ((FileEntry) -> Void)?
    var onRemove: ((String) -> Void)?
    var onBeginDrag: (() -> Void)?

    private let iconView = NSImageView(frame: .zero)
    private let nameLabel: NSTextField
    private let subLabel: NSTextField
    internal var nameLabelForTesting: NSTextField { nameLabel }
    internal var subLabelForTesting: NSTextField { subLabel }
    internal let moveBtn = GotooPillButton(
        title: "",
        symbol: "arrow.right.doc.on.clipboard",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("stash.popover.row.moveToCurrent", defaultValue: "Move to Current Folder")
    )
    internal let copyBtn = GotooPillButton(
        title: "",
        symbol: "doc.on.doc",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("stash.popover.row.copyToCurrent", defaultValue: "Copy to Current Folder")
    )
    internal let removeBtn = GotooPillButton(
        title: "",
        symbol: "xmark",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("stash.popover.row.removeFromStash", defaultValue: "Remove from Stash")
    )
    private let separator = HairlineView(frame: .zero)

    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { 6 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1.5) }

    init(
        item: StashItem,
        rowIndex: Int,
        rowWidth: CGFloat,
        expireMinutes: Int,
        now: Date,
        showSeparator: Bool
    ) {
        self.item = item
        self.rowIndex = rowIndex
        self.rowWidth = rowWidth
        self.nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.entry.name,
            font: DesignTokens.fontBody(12),
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        let parentAbbr = (item.entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let remainText = StashItemsPopoverController.remainingLifetimeText(for: item, expireMinutes: expireMinutes, now: now)
        self.subLabel = NSTextField.gotooOpticallyCenteredLabel(
            "\(parentAbbr) · \(remainText)",
            font: DesignTokens.fontSmall(10.5),
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        let rowH = StashItemsPopoverController.scaledRowHeight
        super.init(
            frame: NSRect(x: 0, y: CGFloat(rowIndex) * rowH, width: rowWidth, height: rowH))
        wantsLayer = true
        setup(showSeparator: showSeparator)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup(showSeparator: Bool) {
        let theme = AppState.shared.resolvedTheme
        let rowH = StashItemsPopoverController.scaledRowHeight

        iconView.frame = NSRect(x: 12, y: floor((rowH - 24) / 2), width: 24, height: 24)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
        ThumbnailService.shared.thumbnail(for: item.entry, size: 24, scale: 2.0) { [weak iconView] img in
            iconView?.image = img
        }
        addSubview(iconView)

        let btnSize = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(24))
        let btnY = floor((rowH - btnSize) / 2)
        removeBtn.frame = NSRect(x: rowWidth - 10 - btnSize, y: btnY, width: btnSize, height: btnSize)
        copyBtn.frame = NSRect(x: removeBtn.frame.minX - 4 - btnSize, y: btnY, width: btnSize, height: btnSize)
        moveBtn.frame = NSRect(x: copyBtn.frame.minX - 4 - btnSize, y: btnY, width: btnSize, height: btnSize)

        for btn in [moveBtn, copyBtn, removeBtn] {
            btn.symbolPointSize = btn === removeBtn ? 10 : 10.5
            btn.cornerRadius = DesignTokens.radiusControl
            btn.horizontalPadding = 4
            btn.verticalPadding = 3
            btn.tracksHoverWhenInactive = true
            btn.target = self
            addSubview(btn)
        }
        moveBtn.action = #selector(moveClicked)
        copyBtn.action = #selector(copyClicked)
        removeBtn.action = #selector(removeClicked)
        moveBtn.setAccessibilityLabel(
            GotooL10n.format("stash.popover.row.a11y.moveFormat", defaultValue: "Move %@ to current folder", item.entry.name)
        )
        copyBtn.setAccessibilityLabel(
            GotooL10n.format("stash.popover.row.a11y.copyFormat", defaultValue: "Copy %@ to current folder", item.entry.name)
        )
        removeBtn.setAccessibilityLabel(
            GotooL10n.format("stash.popover.row.a11y.removeFormat", defaultValue: "Remove %@ from stash", item.entry.name)
        )

        let textX: CGFloat = 44
        let textW = max(90, moveBtn.frame.minX - textX - 8)
        let nameY = DesignTokens.scaledDimension(5)
        let nameH = DesignTokens.scaledDimension(18)
        let subY = nameY + nameH + DesignTokens.scaledDimension(1)
        let subH = DesignTokens.scaledDimension(15)
        nameLabel.textColor = theme.inkPrimary
        nameLabel.frame = NSRect(x: textX, y: nameY, width: textW, height: nameH)
        addSubview(nameLabel)

        subLabel.textColor = theme.inkTertiary
        subLabel.frame = NSRect(x: textX, y: subY, width: textW, height: subH)
        addSubview(subLabel)

        separator.isHidden = !showSeparator
        separator.lineColor = theme.hairline.scalingAlpha(by: 0.65)
        separator.frame = NSRect(x: 12, y: rowH - 0.5, width: rowWidth - 24, height: 0.5)
        addSubview(separator)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        onHoverChanged?(false)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onHoverChanged?(true)
        }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117:  // Delete / Forward Delete
            onRemove?(item.id)
            return
        case 123:  // Left arrow from inline action button -> return focus to row
            if window?.firstResponder !== self {
                _ = window?.makeFirstResponder(self)
                return
            }
            super.keyDown(with: event)
        case 124:  // Right arrow -> move focus to inline action button
            _ = window?.makeFirstResponder(moveBtn)
            return
        case 125:  // Down arrow
            onMoveFocus?(1)
            return
        case 126:  // Up arrow
            onMoveFocus?(-1)
            return
        default:
            super.keyDown(with: event)
        }
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onReveal?(item.entry)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isHovered || isKeyboardSelected {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1.5), xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
            theme.rowHover.setFill()
            bg.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) > 4 else { return }
        guard !item.entry.isRemote, item.entry.url.isFileURL else { return }
        didStartDrag = true
        onBeginDrag?()

        let dragItem = NSDraggingItem(pasteboardWriter: item.entry.url as NSURL)
        let img = ThumbnailService.shared.immediateIcon(for: item.entry, size: 28)
        dragItem.setDraggingFrame(NSRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28), contents: img)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let started = didStartDrag
        mouseDownPoint = nil
        didStartDrag = false
        guard !started, bounds.contains(pt) else { return }
        let overButton = [moveBtn, copyBtn, removeBtn].contains { $0.frame.contains(pt) }
        if !overButton {
            onReveal?(item.entry)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }

    @objc private func moveClicked() { onMove?(item.entry) }
    @objc private func copyClicked() { onCopy?(item.entry) }
    @objc private func removeClicked() { onRemove?(item.id) }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { item.entry.name }
    override func accessibilityPerformPress() -> Bool {
        onReveal?(item.entry)
        return true
    }
}

// MARK: - 暂存架堆叠明细浮层（30 分钟生命周期清单）

@MainActor
public final class StashItemsPopoverController: NSViewController, StashHoverResizableContent, StashHoverKeyboardNavigable, HoverMenuKeyFocusProviding,
    TextScaleResponsive
{

    static let defaultWidth: CGFloat = 412
    static let headerHeight: CGFloat = 36
    static let footerHeight: CGFloat = 28
    static let rowHeight: CGFloat = 46

    static var scaledDefaultWidth: CGFloat { DesignTokens.scaledDimension(defaultWidth) }
    static var scaledHeaderHeight: CGFloat { DesignTokens.scaledDimension(headerHeight) }
    static var scaledFooterHeight: CGFloat { DesignTokens.scaledDimension(footerHeight) }
    static var scaledRowHeight: CGFloat { DesignTokens.scaledRowHeight(rowHeight) }

    private var items: [StashItem]
    private let expireMinutes: Int
    private let baseMaxHeight: CGFloat
    private let onRemoveItem: (String) -> Void
    private let onRevealItem: (FileEntry) -> Void
    private let onMoveItem: ((FileEntry) -> Void)?
    private let onCopyItem: ((FileEntry) -> Void)?
    private let onBeginItemDrag: (() -> Void)?
    private let onClearAll: () -> Void
    private let onClose: () -> Void
    private let announcementService: AccessibilityAnnouncementService

    private var scaledMaxListHeight: CGFloat {
        max(Self.scaledRowHeight, DesignTokens.scaledDimension(baseMaxHeight) - Self.scaledHeaderHeight - Self.scaledFooterHeight)
    }

    private let listDoc = FlippedView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let headerIcon = GotooCenteredSymbolView(symbol: "tray.full", pointSize: 12.5, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(12))
    private let clearAllBtn = GotooPillButton(
        title: GotooL10n.text("stash.popover.clearAll", defaultValue: "Clear"),
        symbol: "trash",
        style: .ghost,
        tooltip: GotooL10n.text("stash.popover.clearAllTooltip", defaultValue: "Clear all items from Stash")
    )
    private let topLine = HairlineView(frame: .zero)
    private let bottomLine = HairlineView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))

    private var rowViews: [StashHoverFileRowView] = []
    internal var rowViewsForTesting: [StashHoverFileRowView] { rowViews }
    internal var clearAllButtonForTesting: GotooPillButton { clearAllBtn }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var footerHintLabelForTesting: NSTextField { footerHintLabel }
    internal var keyboardSelectedIndexForTesting: Int? { keyboardSelectedIndex }
    public var initialKeyFocusView: NSView? { clearAllBtn }
    private var keyboardSelectedIndex: Int?

    public init(
        items: [StashItem],
        expireMinutes: Int,
        maxHeight: CGFloat = 310,
        onRemoveItem: @escaping (String) -> Void,
        onRevealItem: @escaping (FileEntry) -> Void,
        onMoveItem: ((FileEntry) -> Void)? = nil,
        onCopyItem: ((FileEntry) -> Void)? = nil,
        onBeginItemDrag: (() -> Void)? = nil,
        onClearAll: @escaping () -> Void,
        onClose: @escaping () -> Void,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.items = items
        self.expireMinutes = expireMinutes
        self.baseMaxHeight = maxHeight
        self.onRemoveItem = onRemoveItem
        self.onRevealItem = onRevealItem
        self.onMoveItem = onMoveItem
        self.onCopyItem = onCopyItem
        self.onBeginItemDrag = onBeginItemDrag
        self.onClearAll = onClearAll
        self.onClose = onClose
        self.announcementService = announcementService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let width = Self.scaledDefaultWidth
        let listH = min(scaledMaxListHeight, max(Self.scaledRowHeight, CGFloat(items.count) * Self.scaledRowHeight))
        let totalH = Self.scaledHeaderHeight + listH + Self.scaledFooterHeight

        let root = StashKeyLoopContainerView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        root.onDidMoveToWindow = { [weak self] in
            self?.updateKeyViewLoop()
        }
        let theme = AppState.shared.resolvedTheme

        headerIcon.tintColor = theme.inkSecondary
        root.addSubview(headerIcon)

        titleLabel.stringValue = GotooL10n.format("stash.popover.itemsTitleFormat", defaultValue: "Stash Items (%lld)", Int64(items.count))
        titleLabel.textColor = theme.inkPrimary
        root.addSubview(titleLabel)

        clearAllBtn.font = DesignTokens.fontSmall(11)
        clearAllBtn.symbolPointSize = 10
        clearAllBtn.cornerRadius = DesignTokens.radiusControl
        clearAllBtn.horizontalPadding = 7
        clearAllBtn.verticalPadding = 2
        clearAllBtn.tracksHoverWhenInactive = true
        clearAllBtn.target = self
        clearAllBtn.action = #selector(clearAllClicked)
        root.addSubview(clearAllBtn)

        topLine.lineColor = theme.hairline
        root.addSubview(topLine)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.documentView = listDoc
        root.addSubview(scrollView)

        bottomLine.lineColor = theme.hairline
        root.addSubview(bottomLine)

        let expireDesc =
            expireMinutes > 0
            ? GotooL10n.format(
                "stash.popover.expireAfterMinutesFormat",
                defaultValue: "Auto-removes after %lld min idle",
                Int64(expireMinutes)
            )
            : GotooL10n.text("stash.popover.autoExpireDisabled", defaultValue: "Auto-remove off")
        footerHintLabel.stringValue = GotooL10n.format(
            "stash.popover.footerHintFormat",
            defaultValue: "%@ · Click to reveal · Drag items out",
            expireDesc
        )
        footerHintLabel.textColor = theme.inkTertiary
        root.addSubview(footerHintLabel)

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)
        layoutChrome(for: NSSize(width: width, height: totalH))
        rebuildRows(width: width)
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        let priorSelection = keyboardSelectedIndex
        let win = view.window
        let priorResponder = win?.firstResponder as? NSView
        let focusedRowIdx = rowViews.firstIndex { row in
            priorResponder === row || priorResponder?.isDescendant(of: row) == true
        }
        let clearWasFocused = (priorResponder === clearAllBtn)

        titleLabel.font = DesignTokens.fontSection(12)
        clearAllBtn.font = DesignTokens.fontSmall(11)
        footerHintLabel.font = DesignTokens.fontSmall(10.5)

        let width = Self.scaledDefaultWidth
        let listH = min(scaledMaxListHeight, max(Self.scaledRowHeight, CGFloat(items.count) * Self.scaledRowHeight))
        let totalH = Self.scaledHeaderHeight + listH + Self.scaledFooterHeight
        let nextSize = NSSize(width: width, height: totalH)
        view.frame.size = nextSize
        preferredContentSize = nextSize
        layoutChrome(for: nextSize)
        rebuildRows(width: width, preservedSelection: priorSelection)
        refreshKeyViewLoop()

        if clearWasFocused {
            _ = win?.makeFirstResponder(clearAllBtn)
        } else if let focusedRowIdx, rowViews.indices.contains(focusedRowIdx) {
            _ = win?.makeFirstResponder(rowViews[focusedRowIdx])
        }
    }

    public func applyHostedSize(_ size: NSSize) {
        guard isViewLoaded else { return }
        let headerH = Self.scaledHeaderHeight
        let footerH = Self.scaledFooterHeight
        let rowH = Self.scaledRowHeight
        let clampedH = max(headerH + rowH + footerH, size.height)
        let w = max(280, size.width)
        view.frame.size = NSSize(width: w, height: clampedH)
        layoutChrome(for: NSSize(width: w, height: clampedH))
        if let firstRowW = rowViews.first?.frame.width, abs(firstRowW - w) > 0.5 {
            let priorSelection = keyboardSelectedIndex
            let win = view.window
            let priorResponder = win?.firstResponder as? NSView
            let focusedRowIdx = rowViews.firstIndex { row in
                priorResponder === row || priorResponder?.isDescendant(of: row) == true
            }
            rebuildRows(width: w, preservedSelection: priorSelection)
            if let focusedRowIdx, rowViews.indices.contains(focusedRowIdx) {
                _ = win?.makeFirstResponder(rowViews[focusedRowIdx])
            }
        } else {
            let docH = max(scrollView.bounds.height, CGFloat(items.count) * rowH)
            listDoc.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        }
    }

    private func layoutChrome(for size: NSSize) {
        let w = size.width
        let h = size.height
        let headerH = Self.scaledHeaderHeight
        let footerH = Self.scaledFooterHeight
        let rowH = Self.scaledRowHeight
        let listH = max(rowH, h - headerH - footerH)

        let clearBtnH = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(DesignTokens.minPointerTargetSize))
        let clearBtnW = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(58))
        headerIcon.frame = NSRect(x: 12, y: 0, width: 18, height: headerH)
        clearAllBtn.frame = NSRect(x: w - 12 - clearBtnW, y: floor((headerH - clearBtnH) / 2), width: clearBtnW, height: clearBtnH)
        titleLabel.frame = NSRect(x: 34, y: 0, width: max(80, clearAllBtn.frame.minX - 42), height: headerH)
        topLine.frame = NSRect(x: 12, y: headerH - 0.5, width: w - 24, height: 0.5)

        scrollView.frame = NSRect(x: 0, y: footerH == 0 ? 0 : headerH, width: w, height: listH)

        let footerY = headerH + listH
        bottomLine.frame = NSRect(x: 12, y: footerY, width: w - 24, height: 0.5)
        footerHintLabel.frame = NSRect(x: 12, y: footerY, width: w - 24, height: footerH)
    }

    private func rebuildRows(width: CGFloat, preservedSelection: Int? = nil) {
        clearAllBtn.nextKeyView = nil
        for row in rowViews {
            row.nextKeyView = nil
            row.moveBtn.nextKeyView = nil
            row.copyBtn.nextKeyView = nil
            row.removeBtn.nextKeyView = nil
        }
        listDoc.subviews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        keyboardSelectedIndex = nil
        let now = Date()

        for (idx, item) in items.enumerated() {
            let row = StashHoverFileRowView(
                item: item,
                rowIndex: idx,
                rowWidth: width,
                expireMinutes: expireMinutes,
                now: now,
                showSeparator: idx < items.count - 1
            )
            row.onHoverChanged = { [weak self] hovered in
                if hovered { self?.setKeyboardSelection(idx) }
            }
            row.onMoveFocus = { [weak self] delta in
                self?.moveSelection(delta: delta)
                if let self, let targetIdx = self.keyboardSelectedIndex, self.rowViews.indices.contains(targetIdx) {
                    self.view.window?.makeFirstResponder(self.rowViews[targetIdx])
                }
            }
            row.onReveal = { [weak self] entry in
                self?.onRevealItem(entry)
                self?.onClose()
            }
            row.onMove = { [weak self] entry in
                self?.onMoveItem?(entry)
                self?.onClose()
            }
            row.onCopy = { [weak self] entry in
                self?.onCopyItem?(entry)
                self?.onClose()
            }
            row.onRemove = { [weak self] id in
                self?.removeItemLocally(id: id)
            }
            row.onBeginDrag = { [weak self] in
                self?.onBeginItemDrag?()
            }
            listDoc.addSubview(row)
            rowViews.append(row)
        }

        let docH = max(scrollView.bounds.height, CGFloat(items.count) * Self.scaledRowHeight)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)

        if let preservedSelection, !rowViews.isEmpty {
            let clamped = max(0, min(preservedSelection, rowViews.count - 1))
            setKeyboardSelection(clamped)
        }
        updateKeyViewLoop()
    }

    public func refreshKeyViewLoop() {
        updateKeyViewLoop()
    }

    private func updateKeyViewLoop() {
        var chainViews: [NSView] = [clearAllBtn]
        for row in rowViews {
            chainViews.append(row)
            chainViews.append(contentsOf: [row.moveBtn, row.copyBtn, row.removeBtn])
        }
        GotooKeyViewLoop.chain(chainViews, closeLoop: true)
    }

    internal func removeItemLocally(id: String) {
        let removedIndex = items.firstIndex { $0.id == id }
        let priorSelection = keyboardSelectedIndex
        let win = isViewLoaded ? view.window : nil
        let priorResponder = win?.firstResponder as? NSView
        let hadRowFocus =
            priorResponder != nil
            && rowViews.contains { row in
                priorResponder === row || priorResponder?.isDescendant(of: row) == true
            }

        items.removeAll { $0.id == id }
        onRemoveItem(id)

        let message = String(
            format: GotooL10n.text(
                "stash.a11y.items.removed",
                defaultValue: "Item removed from Stash, %lld remaining"
            ),
            Int64(items.count)
        )
        announcementService.announce(
            message,
            priority: .medium,
            channel: .stash,
            element: isViewLoaded ? (view.window ?? view) : nil
        )

        if items.isEmpty {
            keyboardSelectedIndex = nil
            onClose()
            return
        }
        guard isViewLoaded else { return }

        let nextSelection: Int?
        if let prior = priorSelection {
            if let removedIndex, removedIndex < prior {
                nextSelection = max(0, min(prior - 1, items.count - 1))
            } else {
                nextSelection = max(0, min(prior, items.count - 1))
            }
        } else if hadRowFocus, let removedIndex {
            nextSelection = max(0, min(removedIndex, items.count - 1))
        } else {
            nextSelection = nil
        }

        titleLabel.stringValue = GotooL10n.format("stash.popover.itemsTitleFormat", defaultValue: "Stash Items (%lld)", Int64(items.count))
        rebuildRows(width: view.bounds.width, preservedSelection: nextSelection)

        if hadRowFocus, let targetIdx = keyboardSelectedIndex, rowViews.indices.contains(targetIdx) {
            _ = win?.makeFirstResponder(rowViews[targetIdx])
            scrollView.contentView.scrollToVisible(rowViews[targetIdx].frame)
        }
    }

    public func moveSelection(delta: Int) {
        guard !rowViews.isEmpty else { return }
        let target: Int
        if let current = keyboardSelectedIndex {
            target = (current + delta + rowViews.count) % rowViews.count
        } else {
            target = delta >= 0 ? 0 : (rowViews.count - 1)
        }
        setKeyboardSelection(target)
        scrollView.contentView.scrollToVisible(rowViews[target].frame)
        if view.window?.isKeyWindow == true {
            _ = view.window?.makeFirstResponder(rowViews[target])
        }
    }

    public func activateKeyboardSelection() -> Bool {
        if view.window?.firstResponder is NSButton {
            return false
        }
        guard let idx = keyboardSelectedIndex, items.indices.contains(idx) else { return false }
        onRevealItem(items[idx].entry)
        onClose()
        return true
    }

    private func setKeyboardSelection(_ index: Int?) {
        keyboardSelectedIndex = index
        for (idx, row) in rowViews.enumerated() {
            row.isKeyboardSelected = (index == idx)
        }
    }

    static func remainingLifetimeText(for item: StashItem, expireMinutes: Int, now: Date) -> String {
        guard expireMinutes > 0 else {
            return GotooL10n.text("stash.popover.lifetime.pinned", defaultValue: "Pinned")
        }
        let total = TimeInterval(expireMinutes * 60)
        let remaining = max(0, total - now.timeIntervalSince(item.lastInteractedAt))
        let mins = Int(ceil(remaining / 60.0))
        if mins <= 1 {
            return GotooL10n.text("stash.popover.lifetime.underOneMinute", defaultValue: "Removes in < 1 min")
        }
        return GotooL10n.format("stash.popover.lifetime.minutesFormat", defaultValue: "Removes in %lld min", Int64(mins))
    }

    @objc private func clearAllClicked() {
        onClearAll()
        onClose()
    }
}

// MARK: - 暂存架智能分类移动建议浮层

@MainActor
public final class StashSmartClassifyPopoverController: NSViewController, StashHoverResizableContent, StashHoverKeyboardNavigable, HoverMenuKeyFocusProviding,
    TextScaleResponsive
{

    private struct RowControls {
        let checkBtn: GotooPillButton
        let pickBtn: GotooPillButton
        let titleLabel: NSTextField
        let subLabel: NSTextField
    }

    static let defaultWidth: CGFloat = 508
    static let headerHeight: CGFloat = 56
    static let footerHeight: CGFloat = 46
    static let rowHeight: CGFloat = 54

    static var scaledDefaultWidth: CGFloat { DesignTokens.scaledDimension(defaultWidth) }
    static var scaledHeaderHeight: CGFloat { DesignTokens.scaledDimension(headerHeight) }
    static var scaledFooterHeight: CGFloat { DesignTokens.scaledDimension(footerHeight) }
    static var scaledRowHeight: CGFloat { DesignTokens.scaledRowHeight(rowHeight) }

    private var suggestions: [StashMoveSuggestion]
    private var currentScope: StashClassifyScope
    private let onConfirm: ([StashMoveSuggestion]) -> Void
    private let onOpenGhostDiff: ([StashMoveSuggestion]) -> Void
    private let onCancel: () -> Void
    private let onScopeChanged: ((StashClassifyScope) -> Void)?
    private let onInteractionPin: (() -> Void)?
    private let onModalPickerStateChanged: ((Bool) -> Void)?
    private let announcementService: AccessibilityAnnouncementService
    public var managesKeyEventsExternally: Bool = false

    private let listDoc = FlippedView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(12.5))
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let scopeSeg = GotooSegmentedPill(titles: [
        GotooL10n.text("stash.popover.smartClassify.scope.systemFolders", defaultValue: "System Folders"),
        GotooL10n.text("stash.popover.smartClassify.scope.currentFolder", defaultValue: "Current Folder"),
    ])
    private let topLine = HairlineView(frame: .zero)
    private let bottomLine = HairlineView(frame: .zero)
    private let confirmBtn = GotooPillButton(
        title: GotooL10n.text("stash.popover.smartClassify.confirmMove", defaultValue: "Confirm Move ↵"),
        symbol: "wand.and.stars",
        style: .accent
    )
    private let ghostDiffBtn = GotooPillButton(
        title: GotooL10n.text("stash.popover.smartClassify.previewAndApprove", defaultValue: "Preview & Approve"),
        style: .neutral
    )
    private let hintLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("stash.popover.smartClassify.footerHint", defaultValue: "↵ Confirm Move · Esc Close"),
        font: DesignTokens.fontSmall(10.5)
    )
    private var rowControls: [RowControls] = []
    private var keyboardSelectedRowIndex: Int?
    nonisolated(unsafe) private var keyMonitor: Any?

    public var suggestionCount: Int { suggestions.count }
    internal var scopeSegmentedControlForTesting: GotooSegmentedPill { scopeSeg }
    internal var ghostDiffButtonForTesting: GotooPillButton { ghostDiffBtn }
    internal var confirmButtonForTesting: GotooPillButton { confirmBtn }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var rowControlsForTesting: [(checkBtn: GotooPillButton, pickBtn: GotooPillButton)] {
        rowControls.map { ($0.checkBtn, $0.pickBtn) }
    }
    internal var rowLabelsForTesting: [(titleLabel: NSTextField, subLabel: NSTextField)] {
        rowControls.map { ($0.titleLabel, $0.subLabel) }
    }
    public var initialKeyFocusView: NSView? {
        if !scopeSeg.isHidden {
            return scopeSeg
        }
        return rowControls.first?.checkBtn ?? ghostDiffBtn
    }

    public init(
        suggestions: [StashMoveSuggestion],
        currentScope: StashClassifyScope = .systemFolders,
        onConfirm: @escaping ([StashMoveSuggestion]) -> Void,
        onOpenGhostDiff: @escaping ([StashMoveSuggestion]) -> Void,
        onCancel: @escaping () -> Void,
        onScopeChanged: ((StashClassifyScope) -> Void)? = nil,
        onInteractionPin: (() -> Void)? = nil,
        onModalPickerStateChanged: ((Bool) -> Void)? = nil,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.suggestions = suggestions
        self.currentScope = currentScope
        self.onConfirm = onConfirm
        self.onOpenGhostDiff = onOpenGhostDiff
        self.onCancel = onCancel
        self.onScopeChanged = onScopeChanged
        self.onInteractionPin = onInteractionPin
        self.onModalPickerStateChanged = onModalPickerStateChanged
        self.announcementService = announcementService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    public override func loadView() {
        let width = Self.scaledDefaultWidth
        let maxListH = DesignTokens.scaledDimension(270)
        let listH = min(maxListH, max(Self.scaledRowHeight, CGFloat(suggestions.count) * Self.scaledRowHeight))
        let totalH = Self.scaledHeaderHeight + listH + Self.scaledFooterHeight

        let root = StashKeyLoopContainerView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        root.onDidMoveToWindow = { [weak self] in
            self?.updateKeyViewLoop()
        }
        let theme = AppState.shared.resolvedTheme

        titleLabel.stringValue = GotooL10n.format(
            "stash.popover.smartClassify.titleFormat",
            defaultValue: "Smart Organize Suggestions (%lld)",
            Int64(suggestions.count)
        )
        titleLabel.textColor = theme.inkPrimary
        root.addSubview(titleLabel)

        subtitleLabel.stringValue = GotooL10n.text(
            "stash.popover.smartClassify.subtitle",
            defaultValue: "Matched by type, OCR, and bookmarks. Override individually or undo with ⌘Z."
        )
        subtitleLabel.textColor = theme.inkTertiary
        root.addSubview(subtitleLabel)

        scopeSeg.selectedIndex = StashClassifyScope.allCases.firstIndex(of: currentScope) ?? 0
        scopeSeg.isHidden = (onScopeChanged == nil)
        scopeSeg.toolTip = GotooL10n.text(
            "stash.popover.smartClassify.scopeTooltip",
            defaultValue: "Switch default target scope for Smart Organize"
        )
        scopeSeg.onSelect = { [weak self] idx in
            guard let self, let scope = StashClassifyScope.allCases[safe: idx] else { return }
            self.onInteractionPin?()
            guard scope != self.currentScope else { return }
            self.currentScope = scope
            self.onScopeChanged?(scope)
        }
        root.addSubview(scopeSeg)

        topLine.lineColor = theme.hairline
        root.addSubview(topLine)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.documentView = listDoc
        root.addSubview(scrollView)

        bottomLine.lineColor = theme.hairline
        root.addSubview(bottomLine)

        hintLabel.textColor = theme.inkTertiary
        root.addSubview(hintLabel)

        confirmBtn.font = DesignTokens.fontMedium(11.5)
        confirmBtn.cornerRadius = DesignTokens.radiusControl
        confirmBtn.horizontalPadding = 12
        confirmBtn.verticalPadding = 4
        confirmBtn.tracksHoverWhenInactive = true
        confirmBtn.toolTip = GotooL10n.text(
            "stash.popover.smartClassify.confirmTooltip",
            defaultValue: "Move selected items to suggested folders and record in Timeline (↵)"
        )
        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
        root.addSubview(confirmBtn)

        ghostDiffBtn.font = DesignTokens.fontMedium(11.5)
        ghostDiffBtn.cornerRadius = DesignTokens.radiusControl
        ghostDiffBtn.horizontalPadding = 10
        ghostDiffBtn.verticalPadding = 4
        ghostDiffBtn.tracksHoverWhenInactive = true
        ghostDiffBtn.toolTip = GotooL10n.text(
            "stash.popover.smartClassify.previewTooltip",
            defaultValue: "Review each move in the Ghost Diff preview window"
        )
        ghostDiffBtn.target = self
        ghostDiffBtn.action = #selector(ghostDiffClicked)
        root.addSubview(ghostDiffBtn)

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)
        layoutChrome(for: NSSize(width: width, height: totalH))
        rebuildRows(width: width)
        updateFooterButtonStates()
    }

    public func updateSuggestions(_ next: [StashMoveSuggestion], scope: StashClassifyScope) {
        self.suggestions = next
        self.currentScope = scope
        guard isViewLoaded else { return }
        scopeSeg.selectedIndex = StashClassifyScope.allCases.firstIndex(of: scope) ?? 0
        titleLabel.stringValue = GotooL10n.format(
            "stash.popover.smartClassify.titleFormat",
            defaultValue: "Smart Organize Suggestions (%lld)",
            Int64(next.count)
        )
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
        let message = String(
            format: GotooL10n.text(
                "stash.a11y.smartClassify.scopeUpdated",
                defaultValue: "Smart Organize switched to %@, %lld suggestions"
            ),
            scope.localizedTitle,
            Int64(next.count)
        )
        announcementService.announce(
            message,
            priority: .medium,
            channel: .stash,
            element: view.window ?? view
        )
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        let win = view.window
        let priorResponder = win?.firstResponder as? NSView
        let focusedCheckIdx = rowControls.firstIndex { $0.checkBtn === priorResponder }
        let focusedPickIdx = rowControls.firstIndex { $0.pickBtn === priorResponder }

        titleLabel.font = DesignTokens.fontSection(12.5)
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        hintLabel.font = DesignTokens.fontSmall(10.5)
        confirmBtn.font = DesignTokens.fontMedium(11.5)
        ghostDiffBtn.font = DesignTokens.fontMedium(11.5)
        DesignTokens.refreshFonts(in: scopeSeg)

        let width = Self.scaledDefaultWidth
        let maxListH = DesignTokens.scaledDimension(270)
        let listH = min(maxListH, max(Self.scaledRowHeight, CGFloat(suggestions.count) * Self.scaledRowHeight))
        let totalH = Self.scaledHeaderHeight + listH + Self.scaledFooterHeight
        let nextSize = NSSize(width: width, height: totalH)
        view.frame.size = nextSize
        preferredContentSize = nextSize
        layoutChrome(for: nextSize)
        rebuildRows(width: width)
        refreshKeyViewLoop()

        if let idx = focusedCheckIdx, rowControls.indices.contains(idx) {
            _ = win?.makeFirstResponder(rowControls[idx].checkBtn)
        } else if let idx = focusedPickIdx, rowControls.indices.contains(idx) {
            _ = win?.makeFirstResponder(rowControls[idx].pickBtn)
        }
    }

    public func applyHostedSize(_ size: NSSize) {
        guard isViewLoaded else { return }
        let headerH = Self.scaledHeaderHeight
        let footerH = Self.scaledFooterHeight
        let rowH = Self.scaledRowHeight
        let minTotal = headerH + rowH + footerH
        let h = max(minTotal, size.height)
        let w = max(360, size.width)
        view.frame.size = NSSize(width: w, height: h)
        layoutChrome(for: NSSize(width: w, height: h))
        if abs(listDoc.bounds.width - w) > 0.5 {
            let win = view.window
            let priorResponder = win?.firstResponder as? NSView
            let focusedCheckIdx = rowControls.firstIndex { $0.checkBtn === priorResponder }
            let focusedPickIdx = rowControls.firstIndex { $0.pickBtn === priorResponder }
            rebuildRows(width: w)
            if let idx = focusedCheckIdx, rowControls.indices.contains(idx) {
                _ = win?.makeFirstResponder(rowControls[idx].checkBtn)
            } else if let idx = focusedPickIdx, rowControls.indices.contains(idx) {
                _ = win?.makeFirstResponder(rowControls[idx].pickBtn)
            }
        } else {
            let docH = max(scrollView.bounds.height, CGFloat(suggestions.count) * rowH)
            listDoc.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        }
    }

    private func layoutChrome(for size: NSSize) {
        let w = size.width
        let h = size.height
        let headerH = Self.scaledHeaderHeight
        let footerH = Self.scaledFooterHeight
        let rowH = Self.scaledRowHeight
        let listH = max(rowH, h - headerH - footerH)

        let scopeH = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(24))
        let scopeW: CGFloat = scopeSeg.isHidden ? 0 : min(DesignTokens.scaledDimension(148), max(120, floor(w * 0.42)))
        if !scopeSeg.isHidden {
            scopeSeg.frame = NSRect(x: w - 14 - scopeW, y: DesignTokens.scaledDimension(9), width: scopeW, height: scopeH)
        }
        let titleW = scopeSeg.isHidden ? (w - 32) : max(120, scopeSeg.frame.minX - 24)
        let titleY = DesignTokens.scaledDimension(8)
        let titleH = DesignTokens.scaledDimension(20)
        let subY = titleY + titleH + DesignTokens.scaledDimension(3)
        let subH = DesignTokens.scaledDimension(17)
        titleLabel.frame = NSRect(x: 16, y: titleY, width: titleW, height: titleH)
        subtitleLabel.frame = NSRect(x: 16, y: subY, width: w - 32, height: subH)
        topLine.frame = NSRect(x: 12, y: headerH - 0.5, width: w - 24, height: 0.5)

        scrollView.frame = NSRect(x: 0, y: headerH, width: w, height: listH)

        let footerY = headerH + listH
        bottomLine.frame = NSRect(x: 12, y: footerY, width: w - 24, height: 0.5)
        let btnH = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(26))
        let btnW = min(DesignTokens.scaledDimension(114), max(80, floor((w - 48) / 2.5)))
        let btnY = footerY + floor((footerH - btnH) / 2)
        confirmBtn.frame = NSRect(x: w - 14 - btnW, y: btnY, width: btnW, height: btnH)
        ghostDiffBtn.frame = NSRect(x: confirmBtn.frame.minX - 8 - btnW, y: btnY, width: btnW, height: btnH)
        let hintW = max(80, ghostDiffBtn.frame.minX - 24)
        hintLabel.frame = NSRect(x: 16, y: footerY, width: hintW, height: footerH)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        updateKeyViewLoop()
        if !managesKeyEventsExternally {
            installKeyMonitorIfNeeded()
        }
    }

    public override func viewWillDisappear() {
        super.viewWillDisappear()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyMonitorEvent(event)
        }
    }

    internal func handleKeyMonitorEvent(_ event: NSEvent) -> NSEvent? {
        guard view.window?.isVisible == true else { return event }
        // Never swallow Tab / Shift-Tab key-view navigation
        if event.keyCode == 48 {
            return event
        }
        // Do not swallow keys when a sheet, another modal window, or text field editor is active
        if view.window?.attachedSheet != nil {
            return event
        }
        if let keyWin = NSApp?.keyWindow,
            keyWin !== view.window,
            keyWin !== view.window?.parent
        {
            return event
        }
        if view.window?.firstResponder is NSTextView {
            return event
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if let fr = view.window?.firstResponder, (fr is NSButton || fr is GotooSegmentedPill) {
                return event
            }
            confirmClicked()
            return nil
        }
        if event.keyCode == 53 {
            onCancel()
            return nil
        }
        return event
    }

    public func moveSelection(delta: Int) {
        guard !rowControls.isEmpty else { return }
        let target: Int
        if let current = keyboardSelectedRowIndex, rowControls.indices.contains(current) {
            target = (current + delta + rowControls.count) % rowControls.count
        } else {
            target = delta >= 0 ? 0 : (rowControls.count - 1)
        }
        keyboardSelectedRowIndex = target
        let rowH = Self.scaledRowHeight
        let rowRect = NSRect(x: 0, y: CGFloat(target) * rowH, width: listDoc.bounds.width, height: rowH)
        scrollView.contentView.scrollToVisible(rowRect)
        if let win = view.window, win.isKeyWindow {
            let preferPick = rowControls.contains { $0.pickBtn === win.firstResponder }
            let targetControl = preferPick ? rowControls[target].pickBtn : rowControls[target].checkBtn
            _ = win.makeFirstResponder(targetControl)
        }
    }

    public func activateKeyboardSelection() -> Bool {
        if let fr = view.window?.firstResponder, (fr is NSButton || fr is GotooSegmentedPill) {
            return false
        }
        if managesKeyEventsExternally {
            return false
        }
        return triggerConfirmFromHover()
    }

    @discardableResult
    public func triggerConfirmFromHover() -> Bool {
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return false }
        onConfirm(selected)
        return true
    }

    private static func checkButtonTooltip(isSelected: Bool) -> String {
        isSelected
            ? GotooL10n.text("stash.popover.smartClassify.uncheckItem", defaultValue: "Uncheck this item")
            : GotooL10n.text("stash.popover.smartClassify.checkItem", defaultValue: "Check this item")
    }

    private func rebuildRows(width: CGFloat) {
        let theme = AppState.shared.resolvedTheme
        let rowH = Self.scaledRowHeight
        let checkSize = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(DesignTokens.minPointerTargetSize))
        let pickH = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(24))
        let pickW = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(54))
        let titleY = DesignTokens.scaledDimension(8)
        let titleH = DesignTokens.scaledDimension(18)
        let subY = titleY + titleH + DesignTokens.scaledDimension(2)
        let subH = DesignTokens.scaledDimension(16)
        // Clear closed key-view links before removing old row buttons so AppKit never retains stale nextKeyView targets.
        scopeSeg.nextKeyView = nil
        ghostDiffBtn.nextKeyView = nil
        confirmBtn.nextKeyView = nil
        for controls in rowControls {
            controls.checkBtn.nextKeyView = nil
            controls.pickBtn.nextKeyView = nil
        }
        listDoc.subviews.forEach { $0.removeFromSuperview() }
        rowControls.removeAll()

        for (idx, item) in suggestions.enumerated() {
            let y = CGFloat(idx) * rowH
            let row = FlippedView(frame: NSRect(x: 0, y: y, width: width, height: rowH))

            let checkBtn = GotooPillButton(
                title: "",
                symbol: item.isSelected ? "checkmark" : nil,
                style: item.isSelected ? .accent : .neutral,
                compactIconOnly: true,
                tooltip: Self.checkButtonTooltip(isSelected: item.isSelected),
                isToggleable: true
            )
            checkBtn.isToggledOn = item.isSelected
            checkBtn.symbolPointSize = 9.5
            checkBtn.cornerRadius = DesignTokens.radiusControl
            checkBtn.tracksHoverWhenInactive = true
            checkBtn.frame = NSRect(x: 14, y: floor((rowH - checkSize) / 2), width: checkSize, height: checkSize)
            checkBtn.tag = idx
            checkBtn.target = self
            checkBtn.action = #selector(toggleRowClicked(_:))
            checkBtn.setAccessibilityLabel(
                String(
                    format: GotooL10n.text(
                        "stash.a11y.smartClassify.selectItem",
                        defaultValue: "Include %@ in Smart Organize"
                    ),
                    item.entry.name
                )
            )
            row.addSubview(checkBtn)

            let iconX = checkBtn.frame.maxX + 6
            let iconView = NSImageView(frame: NSRect(x: iconX, y: floor((rowH - 24) / 2), width: 24, height: 24))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.setAccessibilityElement(false)
            iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
            row.addSubview(iconView)

            let pickBtn = GotooPillButton(
                title: GotooL10n.text("stash.popover.smartClassify.changeFolder", defaultValue: "Change…"),
                style: .neutral,
                tooltip: GotooL10n.text("stash.popover.smartClassify.changeFolderTooltip", defaultValue: "Choose a destination folder manually")
            )
            pickBtn.font = DesignTokens.fontSmall(10.5)
            pickBtn.cornerRadius = DesignTokens.radiusControl
            pickBtn.horizontalPadding = 8
            pickBtn.verticalPadding = 2
            pickBtn.tracksHoverWhenInactive = true
            pickBtn.frame = NSRect(x: width - 14 - pickW, y: floor((rowH - pickH) / 2), width: pickW, height: pickH)
            pickBtn.tag = idx
            pickBtn.target = self
            pickBtn.action = #selector(pickCustomFolderClicked(_:))
            pickBtn.setAccessibilityLabel(
                String(
                    format: GotooL10n.text(
                        "stash.a11y.smartClassify.pickFolder",
                        defaultValue: "Choose custom folder for %@"
                    ),
                    item.entry.name
                )
            )
            row.addSubview(pickBtn)

            let textX = iconView.frame.maxX + 8
            let textW = max(120, pickBtn.frame.minX - textX - 10)
            let titleLbl = NSTextField.gotooOpticallyCenteredLabel(
                "\(item.entry.name)  →  \(item.displayDestinationPath)",
                font: DesignTokens.fontBody(12),
                alignment: .left,
                lineBreakMode: .byTruncatingMiddle
            )
            titleLbl.textColor = item.isSelected ? theme.inkPrimary : theme.inkTertiary
            titleLbl.frame = NSRect(x: textX, y: titleY, width: textW, height: titleH)
            row.addSubview(titleLbl)

            let subLbl = NSTextField.gotooOpticallyCenteredLabel(
                "\(item.categoryName) · \(item.rationale)",
                font: DesignTokens.fontSmall(10.5),
                alignment: .left,
                lineBreakMode: .byTruncatingTail
            )
            subLbl.textColor = theme.inkTertiary
            subLbl.frame = NSRect(x: textX, y: subY, width: textW, height: subH)
            row.addSubview(subLbl)

            rowControls.append(RowControls(checkBtn: checkBtn, pickBtn: pickBtn, titleLabel: titleLbl, subLabel: subLbl))

            if idx < suggestions.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 14, y: rowH - 0.5, width: width - 28, height: 0.5))
                sep.lineColor = theme.hairline.scalingAlpha(by: 0.65)
                row.addSubview(sep)
            }
            listDoc.addSubview(row)
        }

        let docH = max(scrollView.bounds.height, CGFloat(suggestions.count) * rowH)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)

        updateKeyViewLoop()
    }

    public func refreshKeyViewLoop() {
        updateKeyViewLoop()
    }

    private func updateKeyViewLoop() {
        var chainViews: [NSView] = []
        if !scopeSeg.isHidden {
            chainViews.append(scopeSeg)
        }
        for controls in rowControls {
            chainViews.append(controls.checkBtn)
            chainViews.append(controls.pickBtn)
        }
        chainViews.append(ghostDiffBtn)
        chainViews.append(confirmBtn)
        GotooKeyViewLoop.chain(chainViews, closeLoop: true)
    }

    private func updateFooterButtonStates() {
        let selected = suggestions.filter(\.isSelected)
        confirmBtn.isEnabled = !selected.isEmpty
        ghostDiffBtn.isEnabled = selected.contains(where: { !$0.isInstallAction })
    }

    @objc private func toggleRowClicked(_ sender: NSButton) {
        onInteractionPin?()
        let idx = sender.tag
        guard suggestions.indices.contains(idx) else { return }
        keyboardSelectedRowIndex = idx
        suggestions[idx].isSelected.toggle()
        let isSelected = suggestions[idx].isSelected
        if rowControls.indices.contains(idx) {
            let theme = AppState.shared.resolvedTheme
            let controls = rowControls[idx]
            controls.checkBtn.isToggledOn = isSelected
            controls.checkBtn.symbolName = isSelected ? "checkmark" : nil
            controls.checkBtn.style = isSelected ? .accent : .neutral
            controls.checkBtn.toolTip = Self.checkButtonTooltip(isSelected: isSelected)
            controls.titleLabel.textColor = isSelected ? theme.inkPrimary : theme.inkTertiary
        } else {
            rebuildRows(width: view.bounds.width)
        }
        updateFooterButtonStates()
    }

    @objc private func pickCustomFolderClicked(_ sender: NSButton) {
        onInteractionPin?()
        let idx = sender.tag
        guard suggestions.indices.contains(idx) else { return }
        let entryName = suggestions[idx].entry.name
        let initialDir = suggestions[idx].effectiveDestinationDirectory
        let hostWindow = view.window?.parent ?? view.window
        let shouldRestorePickFocus = (view.window?.firstResponder === sender) || (view.window?.isKeyWindow == true)
        keyboardSelectedRowIndex = idx
        onModalPickerStateChanged?(true)

        let panel = NSOpenPanel()
        panel.title = GotooL10n.format(
            "stash.popover.smartClassify.chooseFolderTitleFormat",
            defaultValue: "Choose Destination Folder for \"%@\"",
            entryName
        )
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialDir

        Task { @MainActor [weak self] in
            defer { self?.onModalPickerStateChanged?(false) }
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else {
                if let self, shouldRestorePickFocus, self.rowControls.indices.contains(idx) {
                    _ = self.view.window?.makeFirstResponder(self.rowControls[idx].pickBtn)
                }
                return
            }
            self?.applyCustomFolder(url, at: idx, restorePickFocus: shouldRestorePickFocus)
        }
    }

    internal func applyCustomFolder(_ url: URL, at idx: Int, restorePickFocus: Bool) {
        guard suggestions.indices.contains(idx) else { return }
        suggestions[idx].customDestinationDirectory = url.standardizedFileURL
        suggestions[idx].isSelected = true
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
        if restorePickFocus, rowControls.indices.contains(idx) {
            if let win = view.window, win.canBecomeKey {
                win.makeKey()
            }
            _ = view.window?.makeFirstResponder(rowControls[idx].pickBtn)
        }
    }

    @objc private func confirmClicked() {
        _ = triggerConfirmFromHover()
    }

    @objc private func ghostDiffClicked() {
        onInteractionPin?()
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return }
        onOpenGhostDiff(selected)
    }
}

// MARK: - 统一悬浮浮窗协调器（单一面板、上下智能弹出、走廊防误关、点击防抖）

/// 暂存架悬停菜单统一协调器（复用通用 HoverMenuCoordinator 并保留暂存架专有防误触策略）。
@MainActor
public final class StashHoverCoordinator {

    private let core: HoverMenuCoordinator<StashHoverTrigger>

    public var openDelay: TimeInterval {
        get { core.openDelay }
        set { core.openDelay = newValue }
    }
    public var closeDelay: TimeInterval {
        get { core.closeDelay }
        set { core.closeDelay = newValue }
    }
    public var clickAfterHoverDebounce: TimeInterval {
        get { core.clickAfterHoverDebounce }
        set { core.clickAfterHoverDebounce = newValue }
    }
    public var bypassAppActiveCheckForTesting: Bool {
        get { core.bypassAppActiveCheckForTesting }
        set { core.bypassAppActiveCheckForTesting = newValue }
    }
    public var inactiveWindowTopmostCheckerForTesting: ((NSWindow) -> Bool)? {
        get { core.inactiveWindowTopmostCheckerForTesting }
        set { core.inactiveWindowTopmostCheckerForTesting = newValue }
    }

    public var activeTrigger: StashHoverTrigger? { core.activeTrigger }
    public var activeDirection: StashHoverDirection? { core.activeDirection }
    public var isPinned: Bool { core.isPinned }
    public var isPointerInsidePanel: Bool { core.isPointerInsidePanel }
    public var isModalChildActive: Bool { core.isModalChildActive }
    public var isPanelVisible: Bool { core.isPanelVisible }

    public var panelForTesting: NSPanel? { core.panelForTesting }
    public var allowsKeyFocusForTesting: Bool { core.allowsKeyFocusForTesting }
    internal var isPanelKeyOverrideForTesting: (() -> Bool)? {
        get { core.isPanelKeyOverrideForTesting }
        set { core.isPanelKeyOverrideForTesting = newValue }
    }
    public var activeContentControllerForTesting: NSViewController? { core.activeContentControllerForTesting }
    public var pendingOpenTriggerForTesting: StashHoverTrigger? { core.pendingOpenTriggerForTesting }
    public var onActiveTriggerChanged: ((StashHoverTrigger?) -> Void)? {
        get { core.onActiveTriggerChanged }
        set { core.onActiveTriggerChanged = newValue }
    }

    public init() {
        let c = HoverMenuCoordinator<StashHoverTrigger>(preferAbove: true)
        c.openDelay = 0.08
        c.closeDelay = 0.22
        c.clickAfterHoverDebounce = 0.30
        c.shouldBlockHorizontalSwitch = { active, pinned in
            pinned && active == .smartClassify
        }
        c.onPrepareController = { controller in
            if let smartVC = controller as? StashSmartClassifyPopoverController {
                smartVC.managesKeyEventsExternally = true
            }
        }
        c.onHandleReturnKey = { controller, isPinned, isPointerInsidePanel in
            if let smartVC = controller as? StashSmartClassifyPopoverController,
                (isPinned || isPointerInsidePanel),
                smartVC.triggerConfirmFromHover()
            {
                return true
            }
            return false
        }
        self.core = c
    }

    public func registerTriggerView(_ view: NSView) {
        core.registerTriggerView(view)
    }

    public func setModalChildActive(_ active: Bool) {
        core.setModalChildActive(active)
    }

    public func pinActivePanel() {
        core.pinActivePanel()
    }

    public func handleTriggerHoverChanged(
        trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        isHovered: Bool,
        immediateForTesting: Bool = false,
        contentProvider: @escaping @MainActor () -> NSViewController?
    ) {
        core.handleTriggerHoverChanged(
            trigger: trigger,
            anchor: anchor,
            alignment: alignment,
            isHovered: isHovered,
            immediateForTesting: immediateForTesting,
            contentProvider: contentProvider
        )
    }

    public func handleTriggerClicked(
        trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        contentProvider: @escaping @MainActor () -> NSViewController?
    ) {
        core.handleTriggerClicked(
            trigger: trigger,
            anchor: anchor,
            alignment: alignment,
            contentProvider: contentProvider
        )
    }

    public func presentContent(
        _ controller: NSViewController,
        for trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        pinned: Bool,
        isHoverOpen: Bool = false
    ) {
        core.presentContent(
            controller,
            for: trigger,
            anchor: anchor,
            alignment: alignment,
            pinned: pinned,
            isHoverOpen: isHoverOpen
        )
    }

    public func replaceActiveContent(with controller: NSViewController, for trigger: StashHoverTrigger) {
        core.replaceActiveContent(with: controller, for: trigger)
    }

    public func applyTheme() {
        core.applyTheme()
    }

    public func applyTextScale() {
        core.applyTextScale()
    }

    public func dismiss() {
        core.dismiss()
    }
}
