import AppKit
import Foundation

// MARK: - 智能上下悬浮位置引擎与触发枚举

public enum StashHoverDirection: Equatable, Sendable {
    case above
    case below
}

public enum StashHoverHorizontalAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing
}

public enum StashHoverTrigger: Equatable, Hashable, Sendable {
    case files
    case smartClassify
    case putHere
    case more
}

public struct StashHoverPanelPlacement: Equatable, Sendable {
    public let frame: NSRect
    public let direction: StashHoverDirection
    public let availableVerticalSpace: CGFloat

    public init(frame: NSRect, direction: StashHoverDirection, availableVerticalSpace: CGFloat) {
        self.frame = frame
        self.direction = direction
        self.availableVerticalSpace = availableVerticalSpace
    }

    public static func compute(
        contentSize: NSSize,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        preferAbove: Bool = true,
        horizontalAlignment: StashHoverHorizontalAlignment = .center,
        gap: CGFloat = 6,
        screenMargin: CGFloat = 8,
        minHeight: CGFloat = 110
    ) -> StashHoverPanelPlacement {
        let usableMinX = visibleScreenFrame.minX + screenMargin
        let usableMaxX = max(usableMinX + 120, visibleScreenFrame.maxX - screenMargin)
        let usableMinY = visibleScreenFrame.minY + screenMargin
        let usableMaxY = max(usableMinY + 80, visibleScreenFrame.maxY - screenMargin)

        let maxAllowedW = max(120, usableMaxX - usableMinX)
        let width = min(ceil(contentSize.width), floor(maxAllowedW))
        let maxAllowedH = max(80, usableMaxY - usableMinY)
        let desiredH = ceil(contentSize.height)

        let spaceAbove = max(0, usableMaxY - (anchorScreenRect.maxY + gap))
        let spaceBelow = max(0, (anchorScreenRect.minY - gap) - usableMinY)

        let fitsAbove = spaceAbove >= desiredH
        let fitsBelow = spaceBelow >= desiredH

        let direction: StashHoverDirection
        if preferAbove {
            if fitsAbove {
                direction = .above
            } else if fitsBelow {
                direction = .below
            } else {
                direction = spaceAbove >= spaceBelow ? .above : .below
            }
        } else {
            if fitsBelow {
                direction = .below
            } else if fitsAbove {
                direction = .above
            } else {
                direction = spaceBelow >= spaceAbove ? .below : .above
            }
        }

        let availableSpace = (direction == .above) ? spaceAbove : spaceBelow
        let clampedHeight: CGFloat
        if availableSpace >= desiredH {
            clampedHeight = desiredH
        } else if availableSpace >= minHeight {
            clampedHeight = floor(availableSpace)
        } else {
            let floorH = min(desiredH, min(minHeight, maxAllowedH))
            clampedHeight = min(desiredH, min(floorH, floor(maxAllowedH)))
        }
        let height = min(clampedHeight, floor(maxAllowedH))

        let rawY: CGFloat
        switch direction {
        case .above:
            rawY = anchorScreenRect.maxY + gap
        case .below:
            rawY = anchorScreenRect.minY - gap - height
        }
        let maxOriginY = max(usableMinY, usableMaxY - height)
        let y = min(max(round(rawY), ceil(usableMinY)), floor(maxOriginY))

        let rawX: CGFloat
        switch horizontalAlignment {
        case .leading:
            rawX = anchorScreenRect.minX
        case .center:
            rawX = anchorScreenRect.midX - width / 2.0
        case .trailing:
            rawX = anchorScreenRect.maxX - width
        }
        let maxOriginX = max(usableMinX, usableMaxX - width)
        let x = min(max(round(rawX), ceil(usableMinX)), floor(maxOriginX))

        return StashHoverPanelPlacement(
            frame: NSRect(x: x, y: y, width: width, height: height),
            direction: direction,
            availableVerticalSpace: availableSpace
        )
    }
}

// MARK: - 悬浮菜单内容大小自适应协议

@MainActor
public protocol StashHoverResizableContent: AnyObject {
    func applyHostedSize(_ size: NSSize)
}

@MainActor
public protocol StashHoverKeyboardNavigable: AnyObject {
    func moveSelection(delta: Int)
    func activateKeyboardSelection() -> Bool
}

// MARK: - 分组动作菜单模型与自绘行视图

@MainActor
public struct StashMenuActionItem {
    public let id: String
    public let title: String
    public let symbol: String
    public let shortcut: String?
    public let badgeText: String?
    public let isToggledOn: Bool
    public let isEnabled: Bool
    public let isDestructive: Bool
    public let keepsOpenOnTrigger: Bool
    public let action: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        symbol: String,
        shortcut: String? = nil,
        badgeText: String? = nil,
        isToggledOn: Bool = false,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        keepsOpenOnTrigger: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.badgeText = badgeText
        self.isToggledOn = isToggledOn
        self.isEnabled = isEnabled
        self.isDestructive = isDestructive
        self.keepsOpenOnTrigger = keepsOpenOnTrigger
        self.action = action
    }
}

@MainActor
public struct StashMenuActionSection {
    public let items: [StashMenuActionItem]

    public init(items: [StashMenuActionItem]) {
        self.items = items
    }
}

/// 光学居中的悬浮动作行（图标与文字中心严格对齐 `<= 0.5px`）。
@MainActor
public final class StashHoverActionRowView: NSView {

    public static let rowHeight: CGFloat = 32

    public var item: StashMenuActionItem {
        didSet { needsDisplay = true }
    }
    public var isKeyboardSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    public var onHoverChanged: ((Bool) -> Void)?
    public var onTrigger: ((StashMenuActionItem) -> Void)?

    private var isHovered = false
    private var isPressed = false

    public override var isFlipped: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(item: StashMenuActionItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onHoverChanged?(true)
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
        onHoverChanged?(false)
    }

    public override func mouseDown(with event: NSEvent) {
        guard item.isEnabled else { return }
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        guard wasPressed, item.isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTrigger?(item)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

        let activeHover = item.isEnabled && (isHovered || isKeyboardSelected)
        if item.isEnabled && (isPressed || activeHover) {
            let pillRect = bounds.insetBy(dx: 6, dy: 1.5)
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
            if item.isDestructive {
                theme.danger.withAlphaComponent(isPressed ? (theme.isDark ? 0.24 : 0.16) : (theme.isDark ? 0.16 : 0.10)).setFill()
            } else if isPressed {
                theme.controlPressed.setFill()
            } else {
                theme.rowHover.setFill()
            }
            pillPath.fill()
        }

        let titleColor: NSColor
        let iconColor: NSColor
        if !item.isEnabled {
            titleColor = theme.inkTertiary.withAlphaComponent(0.58)
            iconColor = theme.inkTertiary.withAlphaComponent(0.55)
        } else if item.isDestructive {
            titleColor = theme.danger
            iconColor = theme.danger
        } else {
            titleColor = theme.inkPrimary
            iconColor = item.isToggledOn ? theme.accent : theme.inkSecondary
        }

        let rightInset: CGFloat = 14
        var trailingReserve: CGFloat = rightInset

        var badgeWidth: CGFloat = 0
        let badgeFont = DesignTokens.fontSmall(10.5)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: item.isToggledOn ? theme.accent : theme.inkSecondary,
        ]
        if let badgeText = item.badgeText, !badgeText.isEmpty {
            let bw = ceil((badgeText as NSString).size(withAttributes: badgeAttrs).width)
            badgeWidth = bw + 12
            trailingReserve += badgeWidth + 8
        }

        var shortcutWidth: CGFloat = 0
        let shortcutFont = DesignTokens.fontMonoDigits(10.5)
        let shortcutAttrs: [NSAttributedString.Key: Any] = [
            .font: shortcutFont,
            .foregroundColor: item.isEnabled ? theme.inkTertiary : theme.inkTertiary.withAlphaComponent(0.50),
        ]
        if let shortcut = item.shortcut, !shortcut.isEmpty, badgeWidth == 0 {
            shortcutWidth = ceil((shortcut as NSString).size(withAttributes: shortcutAttrs).width)
            trailingReserve += shortcutWidth + 8
        }

        let titleX: CGFloat = 34
        let titleW = max(48, bounds.width - titleX - trailingReserve)
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMedium(12),
            .foregroundColor: titleColor,
            .paragraphStyle: titlePara,
        ]
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            item.title,
            attributes: titleAttrs,
            in: NSRect(x: titleX, y: 0, width: titleW, height: bounds.height),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        let iconRect = NSRect(x: 13, y: textMidY - 9, width: 18, height: 18)
        GotooSymbolMetrics.drawCenteredSymbol(
            item.symbol,
            pointSize: 12.5,
            weight: .medium,
            tint: iconColor,
            in: iconRect,
            accessibilityDescription: item.title,
            backingScale: scale,
            isFlipped: isFlipped
        )

        if let badgeText = item.badgeText, !badgeText.isEmpty, badgeWidth > 0 {
            let pillH: CGFloat = 18
            let pillY = round((textMidY - pillH / 2.0) * scale) / scale
            let pillRect = NSRect(x: bounds.width - rightInset - badgeWidth, y: pillY, width: badgeWidth, height: pillH)
            let badgePath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2.0, yRadius: pillH / 2.0)
            (item.isToggledOn ? theme.accentSoft : theme.controlBg).setFill()
            badgePath.fill()
            (item.isToggledOn ? theme.accent.withAlphaComponent(0.35) : theme.hairline).setStroke()
            badgePath.lineWidth = DesignTokens.strokeHairline
            badgePath.stroke()

            _ = GotooTextMetrics.drawOpticallyCenteredText(
                badgeText,
                attributes: badgeAttrs,
                in: pillRect,
                alignment: .center,
                isFlipped: isFlipped,
                backingScale: scale
            )
        } else if let shortcut = item.shortcut, !shortcut.isEmpty, shortcutWidth > 0 {
            let sRect = NSRect(x: bounds.width - rightInset - shortcutWidth - 4, y: 0, width: shortcutWidth + 4, height: bounds.height)
            _ = GotooTextMetrics.drawOpticallyCenteredText(
                shortcut,
                attributes: shortcutAttrs,
                in: sRect,
                alignment: .right,
                isFlipped: isFlipped,
                backingScale: scale
            )
        }
    }
}

/// 分组式悬浮动作面板（用于「放入此处」与「更多」）。
@MainActor
public final class StashHoverActionMenuController: NSViewController, StashHoverKeyboardNavigable {

    private var sections: [StashMenuActionSection]
    private let panelWidth: CGFloat
    private let footerHintText: String
    private let onDismissRequested: () -> Void
    private let onItemTriggered: ((StashMenuActionItem) -> Void)?

    private var rowViews: [StashHoverActionRowView] = []
    private var separatorViews: [HairlineView] = []
    private let footerDivider = HairlineView(frame: .zero)
    private let footerLabel: NSTextField
    private var keyboardSelectedRowIndex: Int?

    public var menuItemsForTesting: [StashMenuActionItem] {
        sections.flatMap(\.items)
    }

    public init(
        sections: [StashMenuActionSection],
        width: CGFloat = 264,
        footerHint: String = "↑↓ 选择 · ↵ 执行 · Esc 关闭",
        onDismissRequested: @escaping () -> Void = {},
        onItemTriggered: ((StashMenuActionItem) -> Void)? = nil
    ) {
        self.sections = sections
        self.panelWidth = width
        self.footerHintText = footerHint
        self.onDismissRequested = onDismissRequested
        self.onItemTriggered = onItemTriggered
        self.footerLabel = NSTextField.gotooOpticallyCenteredLabel(
            footerHint,
            font: DesignTokens.fontSmall(10.5),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let totalH = computeTotalHeight(for: sections)
        let root = FlippedPopoverDocView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: totalH))
        self.view = root
        self.preferredContentSize = NSSize(width: panelWidth, height: totalH)
        rebuildContents()
    }

    public func updateSections(_ nextSections: [StashMenuActionSection]) {
        self.sections = nextSections
        guard isViewLoaded else { return }
        let totalH = computeTotalHeight(for: sections)
        view.frame.size = NSSize(width: panelWidth, height: totalH)
        preferredContentSize = NSSize(width: panelWidth, height: totalH)
        rebuildContents()
    }

    private func computeTotalHeight(for sections: [StashMenuActionSection]) -> CGFloat {
        let nonEmpty = sections.filter { !$0.items.isEmpty }
        let itemCount = nonEmpty.reduce(0) { $0 + $1.items.count }
        let sectionGaps = max(0, nonEmpty.count - 1)
        let topPad: CGFloat = 6
        let listPad: CGFloat = 6
        let footerH: CGFloat = 26
        return topPad + CGFloat(itemCount) * StashHoverActionRowView.rowHeight + CGFloat(sectionGaps) * 7 + listPad + footerH
    }

    private func rebuildContents() {
        let theme = AppState.shared.resolvedTheme
        view.subviews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        separatorViews.removeAll()
        keyboardSelectedRowIndex = nil

        let nonEmpty = sections.filter { !$0.items.isEmpty }
        var y: CGFloat = 6
        for (secIdx, section) in nonEmpty.enumerated() {
            for item in section.items {
                let row = StashHoverActionRowView(item: item)
                row.frame = NSRect(x: 0, y: y, width: panelWidth, height: StashHoverActionRowView.rowHeight)
                row.onHoverChanged = { [weak self, weak row] hovered in
                    guard let self, hovered, let row else { return }
                    if let idx = self.rowViews.firstIndex(where: { $0 === row }) {
                        self.setKeyboardSelection(idx)
                    }
                }
                row.onTrigger = { [weak self] triggered in
                    guard let self else { return }
                    triggered.action()
                    self.onItemTriggered?(triggered)
                    if !triggered.keepsOpenOnTrigger {
                        self.onDismissRequested()
                    }
                }
                view.addSubview(row)
                rowViews.append(row)
                y += StashHoverActionRowView.rowHeight
            }
            if secIdx < nonEmpty.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 12, y: y + 3, width: panelWidth - 24, height: 0.5))
                sep.lineColor = theme.hairline
                view.addSubview(sep)
                separatorViews.append(sep)
                y += 7
            }
        }

        y += 6
        footerDivider.frame = NSRect(x: 12, y: y, width: panelWidth - 24, height: 0.5)
        footerDivider.lineColor = theme.hairline
        view.addSubview(footerDivider)

        footerLabel.stringValue = footerHintText
        footerLabel.textColor = theme.inkTertiary
        footerLabel.frame = NSRect(x: 14, y: y, width: panelWidth - 28, height: 26)
        view.addSubview(footerLabel)
    }

    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        separatorViews.forEach { $0.lineColor = theme.hairline }
        footerDivider.lineColor = theme.hairline
        footerLabel.textColor = theme.inkTertiary
        rowViews.forEach { $0.needsDisplay = true }
    }

    private func setKeyboardSelection(_ index: Int?) {
        keyboardSelectedRowIndex = index
        for (idx, row) in rowViews.enumerated() {
            row.isKeyboardSelected = (index == idx)
        }
    }

    public func moveSelection(delta: Int) {
        let enabledIndices = rowViews.indices.filter { rowViews[$0].item.isEnabled }
        guard !enabledIndices.isEmpty else { return }
        if let current = keyboardSelectedRowIndex,
           let pos = enabledIndices.firstIndex(of: current) {
            let nextPos = (pos + delta + enabledIndices.count) % enabledIndices.count
            setKeyboardSelection(enabledIndices[nextPos])
        } else {
            let target = delta >= 0 ? enabledIndices.first : enabledIndices.last
            setKeyboardSelection(target)
        }
    }

    public func activateKeyboardSelection() -> Bool {
        guard let idx = keyboardSelectedRowIndex,
              rowViews.indices.contains(idx),
              rowViews[idx].item.isEnabled else {
            return false
        }
        let item = rowViews[idx].item
        item.action()
        onItemTriggered?(item)
        if !item.keepsOpenOnTrigger {
            onDismissRequested()
        }
        return true
    }
}

// MARK: - 暂存架悬浮加载态占位视图

@MainActor
public final class StashHoverLoadingController: NSViewController {

    private let message: String
    private let symbolName: String
    private var iconView: GotooCenteredSymbolView?
    private var labelField: NSTextField?

    public init(message: String = "正在分析智能归类建议…", symbol: String = "wand.and.stars") {
        self.message = message
        self.symbolName = symbol
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let size = NSSize(width: 248, height: 52)
        let root = FlippedPopoverDocView(frame: NSRect(origin: .zero, size: size))
        let theme = AppState.shared.resolvedTheme

        let icon = GotooCenteredSymbolView(
            symbol: symbolName,
            pointSize: 13.5,
            weight: .medium,
            tintColor: theme.accent
        )
        icon.frame = NSRect(x: 16, y: 0, width: 20, height: size.height)
        root.addSubview(icon)
        iconView = icon

        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            message,
            font: DesignTokens.fontMedium(12),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        lbl.textColor = theme.inkPrimary
        lbl.frame = NSRect(x: 42, y: 0, width: size.width - 56, height: size.height)
        root.addSubview(lbl)
        labelField = lbl

        self.view = root
        self.preferredContentSize = size
    }
}

// MARK: - 暂存架文件列表行视图（支持悬停高亮、整行定位、单行拖出、快捷操作）

@MainActor
private final class StashHoverFileRowView: NSView, NSDraggingSource {

    let item: StashItem
    let rowIndex: Int
    let rowWidth: CGFloat

    var isKeyboardSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    var onHoverChanged: ((Bool) -> Void)?
    var onReveal: ((FileEntry) -> Void)?
    var onMove: ((FileEntry) -> Void)?
    var onCopy: ((FileEntry) -> Void)?
    var onRemove: ((String) -> Void)?
    var onBeginDrag: (() -> Void)?

    private let iconView = NSImageView(frame: .zero)
    private let nameLabel: NSTextField
    private let subLabel: NSTextField
    private let moveBtn = GotooPillButton(title: "", symbol: "arrow.right.doc.on.clipboard", style: .ghost, compactIconOnly: true, tooltip: "移动到当前目录")
    private let copyBtn = GotooPillButton(title: "", symbol: "doc.on.doc", style: .ghost, compactIconOnly: true, tooltip: "复制到当前目录")
    private let removeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost, compactIconOnly: true, tooltip: "从暂存架移出")
    private let separator = HairlineView(frame: .zero)

    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var isFlipped: Bool { true }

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
        super.init(frame: NSRect(x: 0, y: CGFloat(rowIndex) * StashItemsPopoverController.rowHeight, width: rowWidth, height: StashItemsPopoverController.rowHeight))
        wantsLayer = true
        setup(showSeparator: showSeparator)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup(showSeparator: Bool) {
        let theme = AppState.shared.resolvedTheme
        let rowH = StashItemsPopoverController.rowHeight

        iconView.frame = NSRect(x: 12, y: floor((rowH - 24) / 2), width: 24, height: 24)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
        ThumbnailService.shared.thumbnail(for: item.entry, size: 24, scale: 2.0) { [weak iconView] img in
            iconView?.image = img
        }
        addSubview(iconView)

        let btnW: CGFloat = 24
        let btnH: CGFloat = 24
        let btnY = floor((rowH - btnH) / 2)
        removeBtn.frame = NSRect(x: rowWidth - 10 - btnW, y: btnY, width: btnW, height: btnH)
        copyBtn.frame = NSRect(x: removeBtn.frame.minX - 4 - btnW, y: btnY, width: btnW, height: btnH)
        moveBtn.frame = NSRect(x: copyBtn.frame.minX - 4 - btnW, y: btnY, width: btnW, height: btnH)

        for btn in [moveBtn, copyBtn, removeBtn] {
            btn.symbolPointSize = btn === removeBtn ? 10 : 10.5
            btn.cornerRadius = 5
            btn.horizontalPadding = 4
            btn.verticalPadding = 3
            btn.tracksHoverWhenInactive = true
            btn.target = self
            addSubview(btn)
        }
        moveBtn.action = #selector(moveClicked)
        copyBtn.action = #selector(copyClicked)
        removeBtn.action = #selector(removeClicked)

        let textX: CGFloat = 44
        let textW = max(90, moveBtn.frame.minX - textX - 8)
        nameLabel.textColor = theme.inkPrimary
        nameLabel.frame = NSRect(x: textX, y: 5, width: textW, height: 18)
        addSubview(nameLabel)

        subLabel.textColor = theme.inkTertiary
        subLabel.frame = NSRect(x: textX, y: 24, width: textW, height: 15)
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
        addTrackingArea(NSTrackingArea(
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

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isHovered || isKeyboardSelected {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1.5), xRadius: 6, yRadius: 6)
            theme.rowHover.setFill()
            bg.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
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
}

// MARK: - 暂存架堆叠明细浮层（30 分钟生命周期清单）

@MainActor
public final class StashItemsPopoverController: NSViewController, StashHoverResizableContent, StashHoverKeyboardNavigable {

    static let defaultWidth: CGFloat = 412
    static let headerHeight: CGFloat = 36
    static let footerHeight: CGFloat = 28
    static let rowHeight: CGFloat = 46

    private var items: [StashItem]
    private let expireMinutes: Int
    private let maxListHeight: CGFloat
    private let onRemoveItem: (String) -> Void
    private let onRevealItem: (FileEntry) -> Void
    private let onMoveItem: ((FileEntry) -> Void)?
    private let onCopyItem: ((FileEntry) -> Void)?
    private let onBeginItemDrag: (() -> Void)?
    private let onClearAll: () -> Void
    private let onClose: () -> Void

    private let listDoc = FlippedPopoverDocView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let headerIcon = GotooCenteredSymbolView(symbol: "tray.full", pointSize: 12.5, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(12))
    private let clearAllBtn = GotooPillButton(title: "清空", symbol: "trash", style: .ghost, tooltip: "清空暂存架中的所有项目")
    private let topLine = HairlineView(frame: .zero)
    private let bottomLine = HairlineView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))

    private var rowViews: [StashHoverFileRowView] = []
    private var keyboardSelectedIndex: Int?
    private var currentTotalHeight: CGFloat = 150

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
        onClose: @escaping () -> Void
    ) {
        self.items = items
        self.expireMinutes = expireMinutes
        self.maxListHeight = max(Self.rowHeight, maxHeight - Self.headerHeight - Self.footerHeight)
        self.onRemoveItem = onRemoveItem
        self.onRevealItem = onRevealItem
        self.onMoveItem = onMoveItem
        self.onCopyItem = onCopyItem
        self.onBeginItemDrag = onBeginItemDrag
        self.onClearAll = onClearAll
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let width = Self.defaultWidth
        let listH = min(maxListHeight, max(Self.rowHeight, CGFloat(items.count) * Self.rowHeight))
        let totalH = Self.headerHeight + listH + Self.footerHeight
        currentTotalHeight = totalH

        let root = FlippedPopoverDocView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        let theme = AppState.shared.resolvedTheme

        headerIcon.tintColor = theme.inkSecondary
        root.addSubview(headerIcon)

        titleLabel.stringValue = "暂存架内容（\(items.count) 项）"
        titleLabel.textColor = theme.inkPrimary
        root.addSubview(titleLabel)

        clearAllBtn.font = DesignTokens.fontSmall(11)
        clearAllBtn.symbolPointSize = 10
        clearAllBtn.cornerRadius = 6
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

        let expireDesc = expireMinutes > 0 ? "超过 \(expireMinutes) 分钟无操作将自动移出" : "当前已关闭自动移出"
        footerHintLabel.stringValue = "\(expireDesc) · 点击定位 · 可单条拖拽"
        footerHintLabel.textColor = theme.inkTertiary
        root.addSubview(footerHintLabel)

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)
        layoutChrome(for: NSSize(width: width, height: totalH))
        rebuildRows(width: width)
    }

    public func applyHostedSize(_ size: NSSize) {
        guard isViewLoaded else { return }
        let clampedH = max(Self.headerHeight + Self.rowHeight + Self.footerHeight, size.height)
        currentTotalHeight = clampedH
        let w = max(280, size.width)
        view.frame.size = NSSize(width: w, height: clampedH)
        layoutChrome(for: NSSize(width: w, height: clampedH))
        let docH = max(scrollView.bounds.height, CGFloat(items.count) * Self.rowHeight)
        listDoc.frame = NSRect(x: 0, y: 0, width: w, height: docH)
    }

    private func layoutChrome(for size: NSSize) {
        let w = size.width
        let h = size.height
        let listH = max(Self.rowHeight, h - Self.headerHeight - Self.footerHeight)

        headerIcon.frame = NSRect(x: 12, y: 0, width: 18, height: Self.headerHeight)
        clearAllBtn.frame = NSRect(x: w - 12 - 58, y: floor((Self.headerHeight - 22) / 2), width: 58, height: 22)
        titleLabel.frame = NSRect(x: 34, y: 0, width: max(80, clearAllBtn.frame.minX - 42), height: Self.headerHeight)
        topLine.frame = NSRect(x: 12, y: Self.headerHeight - 0.5, width: w - 24, height: 0.5)

        scrollView.frame = NSRect(x: 0, y: Self.footerHeight == 0 ? 0 : Self.headerHeight, width: w, height: listH)

        let footerY = Self.headerHeight + listH
        bottomLine.frame = NSRect(x: 12, y: footerY, width: w - 24, height: 0.5)
        footerHintLabel.frame = NSRect(x: 12, y: footerY, width: w - 24, height: Self.footerHeight)
    }

    private func rebuildRows(width: CGFloat) {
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

        let docH = max(scrollView.bounds.height, CGFloat(items.count) * Self.rowHeight)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)
    }

    private func removeItemLocally(id: String) {
        items.removeAll { $0.id == id }
        onRemoveItem(id)
        if items.isEmpty {
            onClose()
            return
        }
        titleLabel.stringValue = "暂存架内容（\(items.count) 项）"
        rebuildRows(width: view.bounds.width)
    }

    public func moveSelection(delta: Int) {
        guard !rowViews.isEmpty else { return }
        if let current = keyboardSelectedIndex {
            let next = (current + delta + rowViews.count) % rowViews.count
            setKeyboardSelection(next)
            scrollView.contentView.scrollToVisible(rowViews[next].frame)
        } else {
            let target = delta >= 0 ? 0 : (rowViews.count - 1)
            setKeyboardSelection(target)
            scrollView.contentView.scrollToVisible(rowViews[target].frame)
        }
    }

    public func activateKeyboardSelection() -> Bool {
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
        guard expireMinutes > 0 else { return "常驻暂存" }
        let total = TimeInterval(expireMinutes * 60)
        let remaining = max(0, total - now.timeIntervalSince(item.lastInteractedAt))
        let mins = Int(ceil(remaining / 60.0))
        if mins <= 1 { return "1 分钟内移出" }
        return "\(mins) 分钟后移出"
    }

    @objc private func clearAllClicked() {
        onClearAll()
        onClose()
    }
}

// MARK: - 暂存架智能分类移动建议浮层

@MainActor
public final class StashSmartClassifyPopoverController: NSViewController, StashHoverResizableContent {

    static let defaultWidth: CGFloat = 508
    static let headerHeight: CGFloat = 56
    static let footerHeight: CGFloat = 46
    static let rowHeight: CGFloat = 54

    private var suggestions: [StashMoveSuggestion]
    private var currentScope: StashClassifyScope
    private let onConfirm: ([StashMoveSuggestion]) -> Void
    private let onOpenGhostDiff: ([StashMoveSuggestion]) -> Void
    private let onCancel: () -> Void
    private let onScopeChanged: ((StashClassifyScope) -> Void)?
    private let onInteractionPin: (() -> Void)?
    private let onModalPickerStateChanged: ((Bool) -> Void)?
    public var managesKeyEventsExternally: Bool = false

    private let listDoc = FlippedPopoverDocView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(12.5))
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let scopeSeg = GotooSegmentedPill(titles: ["系统目录", "当前目录"])
    private let topLine = HairlineView(frame: .zero)
    private let bottomLine = HairlineView(frame: .zero)
    private let confirmBtn = GotooPillButton(title: "确认移动 ↵", symbol: "wand.and.stars", style: .accent)
    private let ghostDiffBtn = GotooPillButton(title: "Ghost-Diff 审阅", style: .neutral)
    private let hintLabel = NSTextField.gotooOpticallyCenteredLabel("↵ 确认移动 · Esc 关闭", font: DesignTokens.fontSmall(10.5))
    nonisolated(unsafe) private var keyMonitor: Any?

    public init(
        suggestions: [StashMoveSuggestion],
        currentScope: StashClassifyScope = .systemFolders,
        onConfirm: @escaping ([StashMoveSuggestion]) -> Void,
        onOpenGhostDiff: @escaping ([StashMoveSuggestion]) -> Void,
        onCancel: @escaping () -> Void,
        onScopeChanged: ((StashClassifyScope) -> Void)? = nil,
        onInteractionPin: (() -> Void)? = nil,
        onModalPickerStateChanged: ((Bool) -> Void)? = nil
    ) {
        self.suggestions = suggestions
        self.currentScope = currentScope
        self.onConfirm = onConfirm
        self.onOpenGhostDiff = onOpenGhostDiff
        self.onCancel = onCancel
        self.onScopeChanged = onScopeChanged
        self.onInteractionPin = onInteractionPin
        self.onModalPickerStateChanged = onModalPickerStateChanged
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    public override func loadView() {
        let width = Self.defaultWidth
        let listH = min(270, max(Self.rowHeight, CGFloat(suggestions.count) * Self.rowHeight))
        let totalH = Self.headerHeight + listH + Self.footerHeight

        let root = FlippedPopoverDocView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        let theme = AppState.shared.resolvedTheme

        titleLabel.stringValue = "智能分类移动建议（\(suggestions.count) 项）"
        titleLabel.textColor = theme.inkPrimary
        root.addSubview(titleLabel)

        subtitleLabel.stringValue = "已按类型、OCR 与书签匹配建议目录，支持单条改选且可 ⌘Z 撤回"
        subtitleLabel.textColor = theme.inkTertiary
        root.addSubview(subtitleLabel)

        scopeSeg.selectedIndex = StashClassifyScope.allCases.firstIndex(of: currentScope) ?? 0
        scopeSeg.isHidden = (onScopeChanged == nil)
        scopeSeg.toolTip = "切换智能归类的默认目标范围"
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
        confirmBtn.cornerRadius = 7
        confirmBtn.horizontalPadding = 12
        confirmBtn.verticalPadding = 4
        confirmBtn.tracksHoverWhenInactive = true
        confirmBtn.toolTip = "将所选项目批量移动到建议目录并记入时间轴 (↵)"
        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
        root.addSubview(confirmBtn)

        ghostDiffBtn.font = DesignTokens.fontMedium(11.5)
        ghostDiffBtn.cornerRadius = 7
        ghostDiffBtn.horizontalPadding = 10
        ghostDiffBtn.verticalPadding = 4
        ghostDiffBtn.tracksHoverWhenInactive = true
        ghostDiffBtn.toolTip = "在 Ghost-Diff 窗口中逐项审阅移动计划"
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
        titleLabel.stringValue = "智能分类移动建议（\(next.count) 项）"
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
    }

    public func applyHostedSize(_ size: NSSize) {
        guard isViewLoaded else { return }
        let minTotal = Self.headerHeight + Self.rowHeight + Self.footerHeight
        let h = max(minTotal, size.height)
        let w = max(360, size.width)
        view.frame.size = NSSize(width: w, height: h)
        layoutChrome(for: NSSize(width: w, height: h))
        let docH = max(scrollView.bounds.height, CGFloat(suggestions.count) * Self.rowHeight)
        listDoc.frame = NSRect(x: 0, y: 0, width: w, height: docH)
    }

    private func layoutChrome(for size: NSSize) {
        let w = size.width
        let h = size.height
        let listH = max(Self.rowHeight, h - Self.headerHeight - Self.footerHeight)

        let scopeW: CGFloat = scopeSeg.isHidden ? 0 : 148
        if !scopeSeg.isHidden {
            scopeSeg.frame = NSRect(x: w - 14 - scopeW, y: 9, width: scopeW, height: 24)
        }
        let titleW = scopeSeg.isHidden ? (w - 32) : max(120, scopeSeg.frame.minX - 24)
        titleLabel.frame = NSRect(x: 16, y: 8, width: titleW, height: 20)
        subtitleLabel.frame = NSRect(x: 16, y: 31, width: w - 32, height: 17)
        topLine.frame = NSRect(x: 12, y: Self.headerHeight - 0.5, width: w - 24, height: 0.5)

        scrollView.frame = NSRect(x: 0, y: Self.headerHeight, width: w, height: listH)

        let footerY = Self.headerHeight + listH
        bottomLine.frame = NSRect(x: 12, y: footerY, width: w - 24, height: 0.5)
        hintLabel.frame = NSRect(x: 16, y: footerY, width: 170, height: Self.footerHeight)
        confirmBtn.frame = NSRect(x: w - 14 - 114, y: footerY + 10, width: 114, height: 26)
        ghostDiffBtn.frame = NSRect(x: confirmBtn.frame.minX - 8 - 114, y: footerY + 10, width: 114, height: 26)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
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
            guard let self, self.view.window?.isVisible == true else { return event }
            if event.keyCode == 36 || event.keyCode == 76 {
                self.confirmClicked()
                return nil
            }
            if event.keyCode == 53 {
                self.onCancel()
                return nil
            }
            return event
        }
    }

    @discardableResult
    public func triggerConfirmFromHover() -> Bool {
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return false }
        onConfirm(selected)
        return true
    }

    private func rebuildRows(width: CGFloat) {
        let theme = AppState.shared.resolvedTheme
        let rowH = Self.rowHeight
        listDoc.subviews.forEach { $0.removeFromSuperview() }

        for (idx, item) in suggestions.enumerated() {
            let y = CGFloat(idx) * rowH
            let row = FlippedPopoverDocView(frame: NSRect(x: 0, y: y, width: width, height: rowH))

            let checkBtn = GotooPillButton(
                title: "",
                symbol: item.isSelected ? "checkmark" : nil,
                style: item.isSelected ? .accent : .neutral,
                compactIconOnly: true,
                tooltip: item.isSelected ? "取消勾选此项" : "勾选此项"
            )
            checkBtn.symbolPointSize = 9.5
            checkBtn.cornerRadius = 5
            checkBtn.tracksHoverWhenInactive = true
            checkBtn.frame = NSRect(x: 14, y: 17, width: 20, height: 20)
            checkBtn.tag = idx
            checkBtn.target = self
            checkBtn.action = #selector(toggleRowClicked(_:))
            row.addSubview(checkBtn)

            let iconView = NSImageView(frame: NSRect(x: 42, y: 15, width: 24, height: 24))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
            row.addSubview(iconView)

            let pickBtn = GotooPillButton(title: "改选…", style: .neutral, tooltip: "手动选择目标文件夹")
            pickBtn.font = DesignTokens.fontSmall(10.5)
            pickBtn.cornerRadius = 6
            pickBtn.horizontalPadding = 8
            pickBtn.verticalPadding = 2
            pickBtn.tracksHoverWhenInactive = true
            pickBtn.frame = NSRect(x: width - 14 - 54, y: 15, width: 54, height: 24)
            pickBtn.tag = idx
            pickBtn.target = self
            pickBtn.action = #selector(pickCustomFolderClicked(_:))
            row.addSubview(pickBtn)

            let textW = max(120, pickBtn.frame.minX - 74 - 10)
            let titleLbl = NSTextField.gotooOpticallyCenteredLabel(
                "\(item.entry.name)  →  \(item.displayDestinationPath)",
                font: DesignTokens.fontBody(12),
                alignment: .left,
                lineBreakMode: .byTruncatingMiddle
            )
            titleLbl.textColor = item.isSelected ? theme.inkPrimary : theme.inkTertiary
            titleLbl.frame = NSRect(x: 74, y: 8, width: textW, height: 18)
            row.addSubview(titleLbl)

            let subLbl = NSTextField.gotooOpticallyCenteredLabel(
                "\(item.categoryName) · \(item.rationale)",
                font: DesignTokens.fontSmall(10.5),
                alignment: .left,
                lineBreakMode: .byTruncatingTail
            )
            subLbl.textColor = theme.inkTertiary
            subLbl.frame = NSRect(x: 74, y: 28, width: textW, height: 16)
            row.addSubview(subLbl)

            if idx < suggestions.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 14, y: rowH - 0.5, width: width - 28, height: 0.5))
                sep.lineColor = theme.hairline.scalingAlpha(by: 0.65)
                row.addSubview(sep)
            }
            listDoc.addSubview(row)
        }

        let docH = max(scrollView.bounds.height, CGFloat(suggestions.count) * rowH)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)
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
        suggestions[idx].isSelected.toggle()
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
    }

    @objc private func pickCustomFolderClicked(_ sender: NSButton) {
        onInteractionPin?()
        let idx = sender.tag
        guard suggestions.indices.contains(idx) else { return }
        onModalPickerStateChanged?(true)
        defer { onModalPickerStateChanged?(false) }

        let panel = NSOpenPanel()
        panel.title = "为「\(suggestions[idx].entry.name)」选择目标文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = suggestions[idx].effectiveDestinationDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        suggestions[idx].customDestinationDirectory = url.standardizedFileURL
        suggestions[idx].isSelected = true
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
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

@MainActor
public final class StashHoverCoordinator {

    public var openDelay: TimeInterval = 0.08
    public var closeDelay: TimeInterval = 0.22
    public var clickAfterHoverDebounce: TimeInterval = 0.30
    public var bypassAppActiveCheckForTesting: Bool = false
    public var inactiveWindowTopmostCheckerForTesting: ((NSWindow) -> Bool)?

    public private(set) var activeTrigger: StashHoverTrigger?
    public private(set) var activeDirection: StashHoverDirection?
    public private(set) var isPinned: Bool = false
    public private(set) var isPointerInsidePanel: Bool = false
    public private(set) var isModalChildActive: Bool = false
    public var isPanelVisible: Bool { activeTrigger != nil }

    public var panelForTesting: NSPanel? { panel }
    public var activeContentControllerForTesting: NSViewController? { activeContentController }
    public var pendingOpenTriggerForTesting: StashHoverTrigger? { pendingOpenTrigger }
    public var onActiveTriggerChanged: ((StashHoverTrigger?) -> Void)?

    private var panel: StashHoverFloatingPanel?
    private var surfaceView: StashHoverSurfaceView?
    private var activeContentController: NSViewController?
    private weak var activeAnchorView: NSView?
    private var activeAlignment: StashHoverHorizontalAlignment = .center
    private weak var hostWindow: NSWindow?

    private var registeredTriggerViews: [WeakViewBox] = []
    private var hoveredTriggers: Set<StashHoverTrigger> = []
    private var pendingOpenTrigger: StashHoverTrigger?
    private var activeAnchorScreenRect: NSRect = .zero
    private var hoverOpenedUptime: TimeInterval = 0
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    nonisolated(unsafe) private var localEventMonitor: Any?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    public init() {}

    deinit {
        openTask?.cancel()
        closeTask?.cancel()
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        let nc = NotificationCenter.default
        for obs in windowObservers {
            nc.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    public func registerTriggerView(_ view: NSView) {
        if !registeredTriggerViews.contains(where: { $0.view === view }) {
            registeredTriggerViews.append(WeakViewBox(view: view))
        }
    }

    public func setModalChildActive(_ active: Bool) {
        isModalChildActive = active
    }

    public func pinActivePanel() {
        guard activeTrigger != nil else { return }
        isPinned = true
        closeTask?.cancel()
        closeTask = nil
    }

    public func handleTriggerHoverChanged(
        trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        isHovered: Bool,
        immediateForTesting: Bool = false,
        contentProvider: @escaping @MainActor () -> NSViewController?
    ) {
        registerTriggerView(anchor)
        if isHovered {
            hoveredTriggers.insert(trigger)
            closeTask?.cancel()
            closeTask = nil

            guard canAutoOpenHover(for: anchor) else { return }

            if activeTrigger == trigger {
                return
            }

            if activeTrigger != nil {
                if isPinned && activeTrigger == .smartClassify {
                    return
                }
                // 已有面板展开时横向平滑切换，零延迟切换避免闪烁
                openTask?.cancel()
                openTask = nil
                pendingOpenTrigger = nil
                if let vc = contentProvider() {
                    presentContent(vc, for: trigger, anchor: anchor, alignment: alignment, pinned: false, isHoverOpen: true)
                }
                return
            }

            if immediateForTesting || openDelay <= 0 {
                openTask?.cancel()
                openTask = nil
                pendingOpenTrigger = nil
                if let vc = contentProvider() {
                    presentContent(vc, for: trigger, anchor: anchor, alignment: alignment, pinned: false, isHoverOpen: true)
                }
                return
            }

            if pendingOpenTrigger == trigger, openTask != nil {
                return
            }
            openTask?.cancel()
            pendingOpenTrigger = trigger
            let delayNs = UInt64(max(0.01, openDelay) * 1_000_000_000)
            openTask = Task { @MainActor [weak self, weak anchor] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self, let anchor else { return }
                guard self.hoveredTriggers.contains(trigger), self.pendingOpenTrigger == trigger else { return }
                guard self.canAutoOpenHover(for: anchor) else { return }
                self.pendingOpenTrigger = nil
                if let vc = contentProvider() {
                    self.presentContent(vc, for: trigger, anchor: anchor, alignment: alignment, pinned: false, isHoverOpen: true)
                }
            }
        } else {
            hoveredTriggers.remove(trigger)
            if pendingOpenTrigger == trigger {
                openTask?.cancel()
                openTask = nil
                pendingOpenTrigger = nil
            }
            scheduleCloseIfNeeded()
        }
    }

    public func handleTriggerClicked(
        trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        contentProvider: @escaping @MainActor () -> NSViewController?
    ) {
        registerTriggerView(anchor)
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil

        if activeTrigger == trigger {
            let elapsed = ProcessInfo.processInfo.systemUptime - hoverOpenedUptime
            if !isPinned && elapsed < clickAfterHoverDebounce {
                pinActivePanel()
                return
            }
            dismiss()
            return
        }

        if let vc = contentProvider() {
            presentContent(vc, for: trigger, anchor: anchor, alignment: alignment, pinned: true, isHoverOpen: false)
        }
    }

    public func presentContent(
        _ controller: NSViewController,
        for trigger: StashHoverTrigger,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment = .center,
        pinned: Bool,
        isHoverOpen: Bool = false
    ) {
        registerTriggerView(anchor)
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil

        let previousTrigger = activeTrigger
        activeAnchorView = anchor
        activeAlignment = alignment
        activeTrigger = trigger
        isPinned = pinned
        if isHoverOpen {
            hoverOpenedUptime = ProcessInfo.processInfo.systemUptime
        }

        let p = ensurePanel()
        let surface = surfaceView!
        if let smartVC = controller as? StashSmartClassifyPopoverController {
            smartVC.managesKeyEventsExternally = true
        }
        activeContentController?.view.removeFromSuperview()
        activeContentController = controller
        _ = controller.view
        let desiredSize = resolvedContentSize(for: controller)

        let placement = computePlacement(desiredSize: desiredSize, anchor: anchor, alignment: alignment)
        activeDirection = placement.direction
        p.appearance = AppState.shared.resolvedTheme.appearance
        surface.needsDisplay = true

        controller.view.frame = NSRect(origin: .zero, size: placement.frame.size)
        controller.view.autoresizingMask = [.width, .height]
        if let resizable = controller as? StashHoverResizableContent {
            resizable.applyHostedSize(placement.frame.size)
        }
        surface.setHostedContentView(controller.view)

        p.setFrame(placement.frame, display: true)
        p.orderFront(nil)
        if let hostWin = anchor.window, hostWindow !== hostWin {
            hostWindow = hostWin
            installObserversIfNeeded(for: hostWin)
        }
        installLocalEventMonitorIfNeeded()

        if previousTrigger != trigger {
            onActiveTriggerChanged?(trigger)
        }
    }

    public func replaceActiveContent(with controller: NSViewController, for trigger: StashHoverTrigger) {
        guard activeTrigger == trigger, let anchor = activeAnchorView else { return }
        let pinned = isPinned
        presentContent(controller, for: trigger, anchor: anchor, alignment: activeAlignment, pinned: pinned, isHoverOpen: !pinned)
    }

    public func applyTheme() {
        panel?.appearance = AppState.shared.resolvedTheme.appearance
        surfaceView?.needsDisplay = true
        (activeContentController as? StashHoverActionMenuController)?.applyTheme()
    }

    public func dismiss() {
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil
        isPointerInsidePanel = false
        isPinned = false
        isModalChildActive = false

        let hadActive = activeTrigger != nil
        activeTrigger = nil
        activeDirection = nil
        activeAnchorScreenRect = .zero
        activeAnchorView = nil
        hostWindow = nil
        activeContentController?.view.removeFromSuperview()
        activeContentController = nil
        panel?.orderOut(nil)
        removeLocalEventMonitor()
        removeWindowObservers()

        if hadActive {
            onActiveTriggerChanged?(nil)
        }
    }

    private func resolvedContentSize(for controller: NSViewController) -> NSSize {
        let pref = controller.preferredContentSize
        if pref.width > 10, pref.height > 10 {
            return pref
        }
        let bounds = controller.view.bounds.size
        return NSSize(width: max(220, bounds.width), height: max(80, bounds.height))
    }

    private func computePlacement(
        desiredSize: NSSize,
        anchor: NSView,
        alignment: StashHoverHorizontalAlignment
    ) -> StashHoverPanelPlacement {
        let screenRect = screenRectForView(anchor)
        activeAnchorScreenRect = screenRect
        let visibleFrame = (anchor.window?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return StashHoverPanelPlacement.compute(
            contentSize: desiredSize,
            anchorScreenRect: screenRect,
            visibleScreenFrame: visibleFrame,
            preferAbove: true,
            horizontalAlignment: alignment
        )
    }

    private func screenRectForView(_ view: NSView) -> NSRect {
        guard let hostWin = view.window else {
            return NSRect(x: 500, y: 120, width: max(40, view.bounds.width), height: max(24, view.bounds.height))
        }
        let inWin = view.convert(view.bounds, to: nil)
        return hostWin.convertToScreen(inWin)
    }

    private func ensurePanel() -> StashHoverFloatingPanel {
        if let panel { return panel }
        let p = StashHoverFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let surface = StashHoverSurfaceView(frame: NSRect(x: 0, y: 0, width: 260, height: 180))
        surface.onPointerHoverChanged = { [weak self] inside in
            guard let self else { return }
            self.isPointerInsidePanel = inside
            if inside {
                self.closeTask?.cancel()
                self.closeTask = nil
            } else {
                self.scheduleCloseIfNeeded()
            }
        }
        p.contentView = surface
        self.panel = p
        self.surfaceView = surface
        return p
    }

    private func scheduleCloseIfNeeded() {
        guard activeTrigger != nil, !isPinned else { return }
        closeTask?.cancel()
        let delayNs = UInt64(max(0.02, closeDelay) * 1_000_000_000)
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            self.evaluateCloseAfterGraceDelay()
        }
    }

    private func evaluateCloseAfterGraceDelay() {
        guard let activeTrigger, !isPinned, !isModalChildActive else { return }
        if let anchor = activeAnchorView, !(NSApp?.isActive ?? true) {
            if !canAutoOpenHover(for: anchor) {
                dismiss()
                return
            }
        }
        if isPointerInsidePanel { return }
        if hoveredTriggers.contains(activeTrigger) { return }

        if let panel, let anchor = activeAnchorView {
            let liveAnchor = screenRectForView(anchor)
            let panelFrame = panel.frame
            let mousePt = NSEvent.mouseLocation
            if panelFrame.insetBy(dx: -2, dy: -2).contains(mousePt)
                || liveAnchor.insetBy(dx: -2, dy: -2).contains(mousePt) {
                scheduleCloseIfNeeded()
                return
            }

            let minGapY = min(liveAnchor.maxY, panelFrame.maxY) - 2
            let maxGapY = max(liveAnchor.minY, panelFrame.minY) + 2
            let minGapX = min(liveAnchor.minX, panelFrame.minX)
            let maxGapX = max(liveAnchor.maxX, panelFrame.maxX)
            let corridor = NSRect(x: minGapX, y: minGapY, width: max(0, maxGapX - minGapX), height: max(0, maxGapY - minGapY))
            if corridor.contains(mousePt) {
                scheduleCloseIfNeeded()
                return
            }
        }

        dismiss()
    }

    private func installLocalEventMonitorIfNeeded() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isPanelVisible else { return event }
            if self.isModalChildActive {
                return event
            }

            switch event.type {
            case .leftMouseDown, .rightMouseDown:
                if event.window === self.panel {
                    return event
                }
                if let win = event.window, self.isPointInRegisteredTrigger(windowPoint: event.locationInWindow, in: win) {
                    return event
                }
                self.dismiss()
                return event

            case .keyDown:
                if event.keyCode == 53 { // Escape
                    self.dismiss()
                    return nil
                }
                if event.keyCode == 125 { // Down arrow
                    if let nav = self.activeContentController as? StashHoverKeyboardNavigable {
                        nav.moveSelection(delta: 1)
                        return nil
                    }
                }
                if event.keyCode == 126 { // Up arrow
                    if let nav = self.activeContentController as? StashHoverKeyboardNavigable {
                        nav.moveSelection(delta: -1)
                        return nil
                    }
                }
                if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                    if let nav = self.activeContentController as? StashHoverKeyboardNavigable {
                        if nav.activateKeyboardSelection() {
                            return nil
                        }
                    } else if let smartVC = self.activeContentController as? StashSmartClassifyPopoverController {
                        if (self.isPinned || self.isPointerInsidePanel), smartVC.triggerConfirmFromHover() {
                            return nil
                        }
                    }
                }
                return event

            default:
                return event
            }
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func canAutoOpenHover(for anchor: NSView) -> Bool {
        if bypassAppActiveCheckForTesting {
            return true
        }
        if NSApp?.isActive ?? true {
            return true
        }
        guard let hostWin = anchor.window,
              hostWin.isVisible,
              !hostWin.isMiniaturized,
              hostWin.alphaValue > 0.05 else {
            return false
        }
        if let checker = inactiveWindowTopmostCheckerForTesting {
            return checker(hostWin)
        }
        let topWinNum = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        if topWinNum == hostWin.windowNumber {
            return true
        }
        if let panel, topWinNum == panel.windowNumber {
            return true
        }
        return false
    }

    private func installObserversIfNeeded(for window: NSWindow) {
        removeWindowObservers()
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.willMiniaturizeNotification,
            NSWindow.willCloseNotification,
            NSApplication.didResignActiveNotification,
        ]
        for name in names {
            let sender: Any? = (name == NSApplication.didResignActiveNotification) ? NSApp : window
            let obs = nc.addObserver(forName: name, object: sender, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.isModalChildActive && name == NSWindow.didResignKeyNotification {
                        return
                    }
                    if name == NSApplication.didResignActiveNotification {
                        if let hostWin = self.hostWindow,
                           !self.isPinned,
                           let anchor = self.activeAnchorView ?? hostWin.contentView,
                           self.canAutoOpenHover(for: anchor) {
                            let mousePt = NSEvent.mouseLocation
                            if self.panel?.frame.insetBy(dx: -2, dy: -2).contains(mousePt) == true
                                || self.activeAnchorScreenRect.insetBy(dx: -2, dy: -2).contains(mousePt) {
                                return
                            }
                        }
                    }
                    self.dismiss()
                }
            }
            windowObservers.append(obs)
        }
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for obs in windowObservers {
            nc.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    private func isPointInRegisteredTrigger(windowPoint: NSPoint, in window: NSWindow) -> Bool {
        registeredTriggerViews.removeAll { $0.view == nil }
        for box in registeredTriggerViews {
            guard let view = box.view, view.window === window, !view.isHidden else { continue }
            let localPt = view.convert(windowPoint, from: nil)
            if view.bounds.contains(localPt) {
                return true
            }
        }
        return false
    }

    private final class WeakViewBox {
        weak var view: NSView?
        init(view: NSView) { self.view = view }
    }
}

// MARK: - 悬浮卡片窗口与表面视图

@MainActor
private final class StashHoverFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class StashHoverSurfaceView: NSView {

    var onPointerHoverChanged: ((Bool) -> Void)?
    private var isPointerInside = false
    private let rimOverlay = StashHoverRimOverlayView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusCard
        layer?.masksToBounds = true
        rimOverlay.wantsLayer = true
        rimOverlay.autoresizingMask = [.width, .height]
        addSubview(rimOverlay)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setHostedContentView(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: rimOverlay)
        rimOverlay.frame = bounds
        rimOverlay.needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        onPointerHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        onPointerHoverChanged?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            onPointerHoverChanged?(false)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusCard
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        theme.surfaceRaised.setFill()
        path.fill()
    }
}

@MainActor
private final class StashHoverRimOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusCard
        let outerRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: radius, yRadius: radius)
        outerPath.lineWidth = DesignTokens.strokeHairline
        theme.sheetOuterStroke.setStroke()
        outerPath.stroke()

        if theme.isDark {
            let innerRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            innerPath.lineWidth = 1.0
            theme.sheetInnerStroke.setStroke()
            innerPath.stroke()
        }
    }
}

private final class FlippedPopoverDocView: NSView {
    override var isFlipped: Bool { true }
}
