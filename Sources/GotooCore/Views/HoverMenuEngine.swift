import AppKit
import Foundation

// MARK: - 通用智能上下悬浮位置引擎与共享协议

public enum HoverMenuDirection: Equatable, Sendable {
    case above
    case below
}

public enum HoverMenuHorizontalAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing
}

public struct HoverMenuPanelPlacement: Equatable, Sendable {
    public let frame: NSRect
    public let direction: HoverMenuDirection
    public let availableVerticalSpace: CGFloat

    public init(frame: NSRect, direction: HoverMenuDirection, availableVerticalSpace: CGFloat) {
        self.frame = frame
        self.direction = direction
        self.availableVerticalSpace = availableVerticalSpace
    }

    public static func compute(
        contentSize: NSSize,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        preferAbove: Bool = true,
        horizontalAlignment: HoverMenuHorizontalAlignment = .center,
        gap: CGFloat = 6,
        screenMargin: CGFloat = 8,
        minHeight: CGFloat = 110
    ) -> HoverMenuPanelPlacement {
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

        let direction: HoverMenuDirection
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

        return HoverMenuPanelPlacement(
            frame: NSRect(x: x, y: y, width: width, height: height),
            direction: direction,
            availableVerticalSpace: availableSpace
        )
    }
}

@MainActor
public protocol HoverMenuResizableContent: AnyObject {
    func applyHostedSize(_ size: NSSize)
}

@MainActor
public protocol HoverMenuKeyboardNavigable: AnyObject {
    func moveSelection(delta: Int)
    func activateKeyboardSelection() -> Bool
}

@MainActor
public protocol HoverMenuKeyFocusProviding: AnyObject {
    var initialKeyFocusView: NSView? { get }
    func refreshKeyViewLoop()
}

public extension HoverMenuKeyFocusProviding {
    func refreshKeyViewLoop() {}
}

// MARK: - 跨栏悬浮菜单互斥注册表

/// 确保同一时刻全窗口仅有一个悬浮菜单或工作区预览浮层处于展示状态。
@MainActor
public final class HoverMenuPresentationRegistry {
    public static let shared = HoverMenuPresentationRegistry()

    private var activePresenters: [ObjectIdentifier: @MainActor () -> Void] = [:]

    private init() {}

    public func willPresent(id: ObjectIdentifier, dismiss: @escaping @MainActor () -> Void) {
        let others = activePresenters.filter { $0.key != id }
        for (otherID, otherDismiss) in others {
            activePresenters.removeValue(forKey: otherID)
            otherDismiss()
        }
        activePresenters[id] = dismiss
    }

    public func didDismiss(id: ObjectIdentifier) {
        activePresenters.removeValue(forKey: id)
    }

    public func dismissAll() {
        let all = activePresenters
        activePresenters.removeAll()
        for (_, dismiss) in all {
            dismiss()
        }
    }
}

// MARK: - 分组动作菜单模型与光学居中行视图

@MainActor
public struct HoverMenuActionItem {
    public let id: String
    public let title: String
    public let symbol: String
    public let shortcut: String?
    public let badgeText: String?
    public let isToggledOn: Bool
    public let isEnabled: Bool
    public let isDestructive: Bool
    public let keepsOpenOnTrigger: Bool
    public let subtitle: String?
    public let iconImage: NSImage?
    public let showsCheckmark: Bool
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
        subtitle: String? = nil,
        iconImage: NSImage? = nil,
        showsCheckmark: Bool = false,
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
        self.subtitle = subtitle
        self.iconImage = iconImage
        self.showsCheckmark = showsCheckmark
        self.action = action
    }
}

@MainActor
public struct HoverMenuActionSection {
    public let title: String?
    public let items: [HoverMenuActionItem]

    public init(title: String? = nil, items: [HoverMenuActionItem]) {
        self.title = title
        self.items = items
    }
}

/// 光学居中的悬浮动作行（图标、复选标记与文字中心严格对齐 `<= 0.5px`）。
@MainActor
public final class HoverActionRowView: GotooFocusableView {

    public static let rowHeight: CGFloat = 32
    public static let subtitleRowHeight: CGFloat = 42

    public var item: HoverMenuActionItem {
        didSet { needsDisplay = true }
    }
    public var isKeyboardSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    public var onHoverChanged: ((Bool) -> Void)?
    public var onTrigger: ((HoverMenuActionItem) -> Void)?

    private var isHovered = false
    private var isPressed = false

    public override var isFlipped: Bool { true }
    public override var isKeyboardFocusable: Bool { item.isEnabled }
    public override var focusRingCornerRadius: CGFloat { 6 }
    public override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1.5) }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public static func preferredHeight(for item: HoverMenuActionItem) -> CGFloat {
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            return DesignTokens.scaledRowHeight(subtitleRowHeight)
        }
        return DesignTokens.scaledRowHeight(rowHeight)
    }

    public init(item: HoverMenuActionItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onHoverChanged?(true)
        }
        return ok
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard item.isEnabled else { return false }
        onTrigger?(item)
        return true
    }

    public override func updateTrackingAreas() {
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
        clearKeyboardFocusRing()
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
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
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

        let hasLeadingIcon = item.iconImage != nil || !item.symbol.isEmpty
        let showsTrailingCheck = item.showsCheckmark && item.isToggledOn && hasLeadingIcon
        let showsLeadingCheck = item.showsCheckmark && item.isToggledOn && !hasLeadingIcon

        var badgeWidth: CGFloat = 0
        let badgeFont = DesignTokens.fontSmall(10.5)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: item.isToggledOn ? theme.accent : theme.inkSecondary,
        ]
        if let badgeText = item.badgeText, !badgeText.isEmpty {
            let bw = ceil((badgeText as NSString).size(withAttributes: badgeAttrs).width)
            badgeWidth = bw + DesignTokens.scaledDimension(12)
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

        let checkmarkWidth: CGFloat = showsTrailingCheck ? 14 : 0
        if showsTrailingCheck {
            trailingReserve += checkmarkWidth + 6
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

        let hasSubtitle = !(item.subtitle?.isEmpty ?? true)
        let topPad = DesignTokens.scaledDimension(4)
        let titleBoxH = DesignTokens.scaledDimension(19)
        let titleBoxRect =
            hasSubtitle
            ? NSRect(x: titleX, y: topPad, width: titleW, height: titleBoxH)
            : NSRect(x: titleX, y: 0, width: titleW, height: bounds.height)

        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            item.title,
            attributes: titleAttrs,
            in: titleBoxRect,
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        if let subtitle = item.subtitle, !subtitle.isEmpty {
            let subPara = NSMutableParagraphStyle()
            subPara.lineBreakMode = .byTruncatingTail
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontSmall(10.5),
                .foregroundColor: item.isEnabled ? theme.inkTertiary : theme.inkTertiary.withAlphaComponent(0.50),
                .paragraphStyle: subPara,
            ]
            let subBoxY = topPad + titleBoxH
            let subBoxH = DesignTokens.scaledDimension(15)
            _ = GotooTextMetrics.drawOpticallyCenteredText(
                subtitle,
                attributes: subAttrs,
                in: NSRect(x: titleX, y: subBoxY, width: titleW, height: subBoxH),
                alignment: .left,
                isFlipped: isFlipped,
                backingScale: scale
            )
        }

        let iconRect = NSRect(x: 13, y: textMidY - 9, width: 18, height: 18)
        if let customImage = item.iconImage {
            let imgSize: CGFloat = 15
            let drawRect = NSRect(
                x: round((iconRect.midX - imgSize / 2.0) * scale) / scale,
                y: round((textMidY - imgSize / 2.0) * scale) / scale,
                width: imgSize,
                height: imgSize
            )
            customImage.draw(
                in: drawRect,
                from: .zero,
                operation: .sourceOver,
                fraction: item.isEnabled ? 1.0 : 0.45,
                respectFlipped: true,
                hints: nil
            )
        } else if !item.symbol.isEmpty {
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
        } else if showsLeadingCheck {
            GotooSymbolMetrics.drawCenteredSymbol(
                "checkmark",
                pointSize: 11.5,
                weight: .semibold,
                tint: theme.accent,
                in: iconRect,
                accessibilityDescription: GotooL10n.text("hoverMenu.selectedA11y", defaultValue: "Selected"),
                backingScale: scale,
                isFlipped: isFlipped
            )
        }

        let verticalSpanRect =
            hasSubtitle
            ? NSRect(x: 0, y: topPad, width: bounds.width, height: titleBoxH)
            : bounds

        var trailingCursorX = bounds.width - rightInset

        if let badgeText = item.badgeText, !badgeText.isEmpty, badgeWidth > 0 {
            let pillH = DesignTokens.scaledDimension(18)
            let pillY = round((textMidY - pillH / 2.0) * scale) / scale
            let pillRect = NSRect(x: trailingCursorX - badgeWidth, y: pillY, width: badgeWidth, height: pillH)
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
            trailingCursorX = pillRect.minX - 6
        } else if let shortcut = item.shortcut, !shortcut.isEmpty, shortcutWidth > 0 {
            let sRect = NSRect(
                x: trailingCursorX - shortcutWidth - 4,
                y: verticalSpanRect.minY,
                width: shortcutWidth + 4,
                height: verticalSpanRect.height
            )
            _ = GotooTextMetrics.drawOpticallyCenteredText(
                shortcut,
                attributes: shortcutAttrs,
                in: sRect,
                alignment: .right,
                isFlipped: isFlipped,
                backingScale: scale
            )
            trailingCursorX = sRect.minX - 4
        }

        if showsTrailingCheck {
            let checkRect = NSRect(x: trailingCursorX - checkmarkWidth, y: textMidY - 7, width: checkmarkWidth, height: 14)
            GotooSymbolMetrics.drawCenteredSymbol(
                "checkmark",
                pointSize: 11,
                weight: .semibold,
                tint: theme.accent,
                in: checkRect,
                accessibilityDescription: GotooL10n.text("hoverMenu.selectedA11y", defaultValue: "Selected"),
                backingScale: scale,
                isFlipped: isFlipped
            )
        }

        drawKeyboardFocusRingIfNeeded()
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }
    public override func accessibilityLabel() -> String? {
        if let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
            return "\(item.title)，\(subtitle)"
        }
        return item.title
    }
    public override func isAccessibilityEnabled() -> Bool { item.isEnabled }
    public override func accessibilityValue() -> Any? { item.isToggledOn ? 1 : 0 }
    public override func accessibilityPerformPress() -> Bool {
        guard item.isEnabled else { return false }
        onTrigger?(item)
        return true
    }
}

@MainActor
private final class HoverActionSectionHeaderView: NSView {
    static let headerHeight: CGFloat = 22
    static var scaledHeaderHeight: CGFloat { DesignTokens.scaledRowHeight(headerHeight) }

    var title: String {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontSection(10.5),
            .foregroundColor: theme.sidebarSectionTitle,
            .paragraphStyle: para,
        ]
        _ = GotooTextMetrics.drawOpticallyCenteredText(
            title,
            attributes: attrs,
            in: NSRect(x: 14, y: 0, width: max(20, bounds.width - 28), height: bounds.height),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )
    }
}

/// 通用分组式悬浮动作面板（支持分组小标题、实时快捷键、可选超限滚动、键盘上下选择）。
@MainActor
public final class HoverActionMenuController: NSViewController, HoverMenuKeyboardNavigable, HoverMenuResizableContent, HoverMenuKeyFocusProviding,
    TextScaleResponsive
{

    private var sections: [HoverMenuActionSection]
    private let panelWidth: CGFloat
    private let footerHintText: String
    private let onDismissRequested: () -> Void
    private let onItemTriggered: ((HoverMenuActionItem) -> Void)?

    private let scrollView = NSScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private var rowViews: [HoverActionRowView] = []
    private var sectionHeaders: [HoverActionSectionHeaderView] = []
    private var separatorViews: [HairlineView] = []
    private let footerDivider = HairlineView(frame: .zero)
    private let footerLabel: NSTextField
    private var keyboardSelectedRowIndex: Int?
    private var totalListHeight: CGFloat = 0

    private let baseFooterHeight: CGFloat = 26
    private var scaledFooterHeight: CGFloat { DesignTokens.scaledDimension(baseFooterHeight) }
    private var scaledPanelWidth: CGFloat { DesignTokens.scaledDimension(panelWidth) }

    public var menuItemsForTesting: [HoverMenuActionItem] {
        sections.flatMap(\.items)
    }

    public var rowViewsForTesting: [HoverActionRowView] {
        rowViews
    }

    internal var sectionHeaderViewsForTesting: [NSView] {
        sectionHeaders
    }

    internal var footerLabelForTesting: NSTextField {
        footerLabel
    }

    public var initialKeyFocusView: NSView? {
        rowViews.first { $0.item.isEnabled }
    }

    public init(
        sections: [HoverMenuActionSection],
        width: CGFloat = 264,
        footerHint: String = GotooL10n.text("hoverMenu.footerHint.default", defaultValue: "↑↓ Select · ↵ Run · Esc Close"),
        onDismissRequested: @escaping () -> Void = {},
        onItemTriggered: ((HoverMenuActionItem) -> Void)? = nil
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
        let width = scaledPanelWidth
        let totalH = computeTotalHeight(for: sections)
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = documentView

        root.addSubview(scrollView)
        root.addSubview(footerDivider)
        root.addSubview(footerLabel)
        rebuildContents(width: width)
        applyHostedSize(NSSize(width: width, height: totalH))
    }

    public func updateSections(_ nextSections: [HoverMenuActionSection]) {
        self.sections = nextSections
        guard isViewLoaded else { return }
        let width = scaledPanelWidth
        let totalH = computeTotalHeight(for: sections)
        view.frame.size = NSSize(width: width, height: totalH)
        preferredContentSize = NSSize(width: width, height: totalH)
        rebuildContents(width: width)
        applyHostedSize(NSSize(width: width, height: totalH))
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        let priorSelection = keyboardSelectedRowIndex
        let focusedIdx = rowViews.firstIndex { $0 === view.window?.firstResponder }
        footerLabel.font = DesignTokens.fontSmall(10.5)
        let width = scaledPanelWidth
        let totalH = computeTotalHeight(for: sections)
        view.frame.size = NSSize(width: width, height: totalH)
        preferredContentSize = NSSize(width: width, height: totalH)
        rebuildContents(width: width, preservedSelection: priorSelection)
        applyHostedSize(NSSize(width: width, height: totalH))
        refreshKeyViewLoop()
        if let focusedIdx, rowViews.indices.contains(focusedIdx), rowViews[focusedIdx].item.isEnabled {
            _ = view.window?.makeFirstResponder(rowViews[focusedIdx])
        }
    }

    public func refreshKeyViewLoop() {
        GotooKeyViewLoop.chain(rowViews.filter { $0.item.isEnabled }, closeLoop: true)
    }

    public func applyHostedSize(_ size: NSSize) {
        guard isViewLoaded else { return }
        let footerH = scaledFooterHeight
        let w = size.width > 0 ? size.width : scaledPanelWidth
        let h = size.height > footerH ? size.height : (totalListHeight + footerH)
        let scrollH = max(0, h - footerH)
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: scrollH)
        documentView.frame = NSRect(x: 0, y: 0, width: w, height: max(scrollH, totalListHeight))
        for header in sectionHeaders where abs(header.frame.width - w) > 0.5 {
            header.frame.size.width = w
        }
        for row in rowViews where abs(row.frame.width - w) > 0.5 {
            row.frame.size.width = w
        }
        let sepW = max(0, w - 24)
        for sep in separatorViews where abs(sep.frame.width - sepW) > 0.5 {
            sep.frame.size.width = sepW
        }
        footerDivider.frame = NSRect(x: 12, y: scrollH, width: sepW, height: 0.5)
        footerLabel.frame = NSRect(x: 14, y: scrollH, width: max(0, w - 28), height: footerH)
    }

    private func computeListHeight(for sections: [HoverMenuActionSection]) -> CGFloat {
        let nonEmpty = sections.filter { !$0.items.isEmpty }
        let rowsHeight = nonEmpty.reduce(CGFloat(0)) { partial, section in
            partial + section.items.reduce(CGFloat(0)) { $0 + HoverActionRowView.preferredHeight(for: $1) }
        }
        let headerCount = nonEmpty.filter { !($0.title?.isEmpty ?? true) }.count
        let sectionGaps = max(0, nonEmpty.count - 1)
        let topPad: CGFloat = 6
        let listPad: CGFloat = 6
        return topPad
            + rowsHeight
            + CGFloat(headerCount) * HoverActionSectionHeaderView.scaledHeaderHeight
            + CGFloat(sectionGaps) * 7
            + listPad
    }

    private func computeTotalHeight(for sections: [HoverMenuActionSection]) -> CGFloat {
        computeListHeight(for: sections) + scaledFooterHeight
    }

    private func rebuildContents(width: CGFloat, preservedSelection: Int? = nil) {
        let theme = AppState.shared.resolvedTheme
        for row in rowViews {
            row.nextKeyView = nil
        }
        documentView.subviews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        sectionHeaders.removeAll()
        separatorViews.removeAll()
        keyboardSelectedRowIndex = nil

        let nonEmpty = sections.filter { !$0.items.isEmpty }
        let headerH = HoverActionSectionHeaderView.scaledHeaderHeight
        var y: CGFloat = 6
        for (secIdx, section) in nonEmpty.enumerated() {
            if let title = section.title, !title.isEmpty {
                let header = HoverActionSectionHeaderView(title: title)
                header.frame = NSRect(x: 0, y: y, width: width, height: headerH)
                documentView.addSubview(header)
                sectionHeaders.append(header)
                y += headerH
            }
            for item in section.items {
                let rowH = HoverActionRowView.preferredHeight(for: item)
                let row = HoverActionRowView(item: item)
                row.frame = NSRect(x: 0, y: y, width: width, height: rowH)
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
                documentView.addSubview(row)
                rowViews.append(row)
                y += rowH
            }
            if secIdx < nonEmpty.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 12, y: y + 3, width: max(0, width - 24), height: 0.5))
                sep.lineColor = theme.hairline
                documentView.addSubview(sep)
                separatorViews.append(sep)
                y += 7
            }
        }

        y += 6
        totalListHeight = y
        documentView.frame = NSRect(x: 0, y: 0, width: width, height: totalListHeight)

        footerDivider.lineColor = theme.hairline
        footerLabel.stringValue = footerHintText
        footerLabel.textColor = theme.inkTertiary

        if let preservedSelection, rowViews.indices.contains(preservedSelection), rowViews[preservedSelection].item.isEnabled {
            setKeyboardSelection(preservedSelection)
        }
        refreshKeyViewLoop()
    }

    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        separatorViews.forEach { $0.lineColor = theme.hairline }
        sectionHeaders.forEach { $0.needsDisplay = true }
        footerDivider.lineColor = theme.hairline
        footerLabel.textColor = theme.inkTertiary
        rowViews.forEach { $0.needsDisplay = true }
    }

    private func setKeyboardSelection(_ index: Int?) {
        keyboardSelectedRowIndex = index
        for (idx, row) in rowViews.enumerated() {
            row.isKeyboardSelected = (index == idx)
        }
        if let index, rowViews.indices.contains(index) {
            documentView.scrollToVisible(rowViews[index].frame)
        }
    }

    public func moveSelection(delta: Int) {
        let enabledIndices = rowViews.indices.filter { rowViews[$0].item.isEnabled }
        guard !enabledIndices.isEmpty else { return }
        if let current = keyboardSelectedRowIndex,
            let pos = enabledIndices.firstIndex(of: current)
        {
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
            rowViews[idx].item.isEnabled
        else {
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

// MARK: - 通用非阻塞悬浮菜单协调器（支持顶栏向下、底栏向上、双模按钮与横向平滑切换）

@MainActor
public final class HoverMenuCoordinator<Trigger: Hashable> {

    public var preferAbove: Bool
    public var openDelay: TimeInterval = 0.09
    public var closeDelay: TimeInterval = 0.22
    public var clickAfterHoverDebounce: TimeInterval = 0.30
    public var bypassAppActiveCheckForTesting: Bool = false
    public var inactiveWindowTopmostCheckerForTesting: ((NSWindow) -> Bool)?

    public var shouldBlockHorizontalSwitch: ((Trigger, Bool) -> Bool)?
    public var onPrepareController: ((NSViewController) -> Void)?
    public var onHandleReturnKey: ((NSViewController, Bool, Bool) -> Bool)?

    public private(set) var activeTrigger: Trigger?
    public private(set) var activeDirection: HoverMenuDirection?
    public private(set) var isPinned: Bool = false
    public private(set) var isPointerInsidePanel: Bool = false
    public private(set) var isModalChildActive: Bool = false
    public var isPanelVisible: Bool { activeTrigger != nil }

    public var panelForTesting: NSPanel? { panel }
    public var allowsKeyFocusForTesting: Bool { panel?.allowsKeyFocus ?? false }
    internal var isPanelKeyOverrideForTesting: (() -> Bool)?
    public var activeContentControllerForTesting: NSViewController? { activeContentController }
    public var pendingOpenTriggerForTesting: Trigger? { pendingOpenTrigger }
    public var onActiveTriggerChanged: ((Trigger?) -> Void)?

    private var panel: HoverMenuFloatingPanel?
    private var surfaceView: HoverMenuSurfaceView?
    private var activeContentController: NSViewController?
    private weak var activeAnchorView: NSView?
    private var activeAlignment: HoverMenuHorizontalAlignment = .center
    private weak var hostWindow: NSWindow?

    private var registeredTriggerViews: [WeakViewBox] = []
    private var hoveredTriggers: Set<Trigger> = []
    private var pendingOpenTrigger: Trigger?
    private var activeAnchorScreenRect: NSRect = .zero
    private var hoverOpenedUptime: TimeInterval = 0
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    nonisolated(unsafe) private var localEventMonitor: Any?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    public init(preferAbove: Bool = true) {
        self.preferAbove = preferAbove
    }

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
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            HoverMenuPresentationRegistry.shared.didDismiss(id: id)
        }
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
        if let p = panel,
            let vc = activeContentController,
            let initialFocus = resolveInitialKeyFocusView(for: vc)
        {
            activateKeyFocusIfNeeded(on: p, initialFocus: initialFocus)
        }
    }

    public func handleTriggerHoverChanged(
        trigger: Trigger,
        anchor: NSView,
        alignment: HoverMenuHorizontalAlignment = .center,
        isHovered: Bool,
        customOpenDelay: TimeInterval? = nil,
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

            if let currentActive = activeTrigger {
                if shouldBlockHorizontalSwitch?(currentActive, isPinned) == true {
                    return
                }
                // 已有同栏面板展开时零延迟横向平滑切换
                openTask?.cancel()
                openTask = nil
                pendingOpenTrigger = nil
                if let vc = contentProvider() {
                    presentContent(vc, for: trigger, anchor: anchor, alignment: alignment, pinned: false, isHoverOpen: true)
                }
                return
            }

            let effectiveDelay = customOpenDelay ?? openDelay
            if immediateForTesting || effectiveDelay <= 0 {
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
            let delay = Duration.seconds(max(0.01, effectiveDelay))
            openTask = Task { @MainActor [weak self, weak anchor] in
                try? await Task.sleep(for: delay)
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
        trigger: Trigger,
        anchor: NSView,
        alignment: HoverMenuHorizontalAlignment = .center,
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

    /// 双模按钮（左键直接执行主动作、悬停/右键弹菜单）左键点击处理：取消待展开与收起已开浮层，再执行主动作。
    public func handleDualModePrimaryClick(primaryAction: () -> Void) {
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil
        if isPanelVisible {
            dismiss()
        }
        primaryAction()
    }

    public func presentPinned(
        _ controller: NSViewController,
        for trigger: Trigger,
        anchor: NSView,
        alignment: HoverMenuHorizontalAlignment = .center
    ) {
        registerTriggerView(anchor)
        presentContent(controller, for: trigger, anchor: anchor, alignment: alignment, pinned: true, isHoverOpen: false)
    }

    public func presentContent(
        _ controller: NSViewController,
        for trigger: Trigger,
        anchor: NSView,
        alignment: HoverMenuHorizontalAlignment = .center,
        pinned: Bool,
        isHoverOpen: Bool = false
    ) {
        registerTriggerView(anchor)
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil

        GotooTooltipController.shared.hide(for: anchor)
        HoverMenuPresentationRegistry.shared.willPresent(id: ObjectIdentifier(self)) { [weak self] in
            self?.dismiss()
        }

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
        onPrepareController?(controller)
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
        if let resizable = controller as? HoverMenuResizableContent {
            resizable.applyHostedSize(placement.frame.size)
        }
        surface.setHostedContentView(controller.view)

        let initialKeyFocus: NSView? = (pinned && !isHoverOpen) ? resolveInitialKeyFocusView(for: controller) : nil
        p.allowsKeyFocus = (initialKeyFocus != nil)

        p.setFrame(placement.frame, display: true)
        p.orderFront(nil)
        (controller as? HoverMenuKeyFocusProviding)?.refreshKeyViewLoop()
        if let hostWin = anchor.window, hostWindow !== hostWin {
            hostWindow = hostWin
            installObserversIfNeeded(for: hostWin)
        }
        installLocalEventMonitorIfNeeded()

        if let initialKeyFocus {
            activateKeyFocusIfNeeded(on: p, initialFocus: initialKeyFocus)
        }

        if previousTrigger != trigger {
            onActiveTriggerChanged?(trigger)
        }
    }

    public func replaceActiveContent(with controller: NSViewController, for trigger: Trigger) {
        guard activeTrigger == trigger, let anchor = activeAnchorView else { return }
        let pinned = isPinned
        presentContent(controller, for: trigger, anchor: anchor, alignment: activeAlignment, pinned: pinned, isHoverOpen: !pinned)
    }

    public func applyTheme() {
        panel?.appearance = AppState.shared.resolvedTheme.appearance
        surfaceView?.needsDisplay = true
        (activeContentController as? HoverActionMenuController)?.applyTheme()
    }

    public func applyTextScale() {
        guard let controller = activeContentController else { return }
        if let responsive = controller as? any TextScaleResponsive {
            responsive.applyTextScale()
        } else if controller.isViewLoaded {
            DesignTokens.refreshFonts(in: controller.view)
        }
        guard isPanelVisible, let panel, let anchor = activeAnchorView else { return }
        let desiredSize = resolvedContentSize(for: controller)
        let placement = computePlacement(desiredSize: desiredSize, anchor: anchor, alignment: activeAlignment)
        activeDirection = placement.direction
        controller.view.frame = NSRect(origin: .zero, size: placement.frame.size)
        if let resizable = controller as? HoverMenuResizableContent {
            resizable.applyHostedSize(placement.frame.size)
        }
        panel.setFrame(placement.frame, display: true)
        surfaceView?.needsDisplay = true
        (controller as? HoverMenuKeyFocusProviding)?.refreshKeyViewLoop()
    }

    public func dismiss() {
        dismiss(restoreFocus: true)
    }

    public func dismiss(restoreFocus: Bool) {
        openTask?.cancel()
        openTask = nil
        pendingOpenTrigger = nil
        closeTask?.cancel()
        closeTask = nil
        isPointerInsidePanel = false
        isPinned = false
        isModalChildActive = false

        let hadActive = activeTrigger != nil
        let panelHeldKeyFocus =
            (panel?.allowsKeyFocus == true)
            && (isPanelCurrentlyKey()
                || (panel?.firstResponder != nil && panel?.firstResponder !== panel))
        let anchorToRestore = activeAnchorView
        let hostWindowToRestore = hostWindow ?? anchorToRestore?.window

        activeTrigger = nil
        activeDirection = nil
        activeAnchorScreenRect = .zero
        activeAnchorView = nil
        hostWindow = nil
        activeContentController?.view.removeFromSuperview()
        activeContentController = nil
        panel?.allowsKeyFocus = false
        panel?.orderOut(nil)
        removeLocalEventMonitor()
        removeWindowObservers()
        HoverMenuPresentationRegistry.shared.didDismiss(id: ObjectIdentifier(self))

        if restoreFocus, panelHeldKeyFocus, let hostWin = hostWindowToRestore {
            if hostWin.isVisible && !hostWin.isMiniaturized {
                hostWin.makeKey()
            }
            if let anchor = anchorToRestore,
                anchor.window === hostWin,
                !anchor.isHiddenOrHasHiddenAncestor,
                anchor.acceptsFirstResponder
            {
                _ = hostWin.makeFirstResponder(anchor)
            }
        }

        if hadActive {
            onActiveTriggerChanged?(nil)
        }
    }

    private func resolveInitialKeyFocusView(for controller: NSViewController) -> NSView? {
        if let provider = controller as? HoverMenuKeyFocusProviding {
            return provider.initialKeyFocusView
        }
        return GotooKeyViewLoop.focusableViews(in: controller.view).first
    }

    private func activateKeyFocusIfNeeded(on panel: HoverMenuFloatingPanel, initialFocus: NSView) {
        panel.allowsKeyFocus = true
        panel.initialFirstResponder = initialFocus
        if NSApp?.keyWindow !== panel {
            panel.makeKey()
        }
        if panel.firstResponder == nil || panel.firstResponder === panel {
            _ = panel.makeFirstResponder(initialFocus)
        }
    }

    private func isPanelCurrentlyKey() -> Bool {
        if let override = isPanelKeyOverrideForTesting {
            return override()
        }
        guard let panel else { return false }
        return NSApp?.keyWindow === panel || panel.isKeyWindow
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
        alignment: HoverMenuHorizontalAlignment
    ) -> HoverMenuPanelPlacement {
        let screenRect = screenRectForView(anchor)
        activeAnchorScreenRect = screenRect
        let visibleFrame =
            (anchor.window?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return HoverMenuPanelPlacement.compute(
            contentSize: desiredSize,
            anchorScreenRect: screenRect,
            visibleScreenFrame: visibleFrame,
            preferAbove: preferAbove,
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

    private func ensurePanel() -> HoverMenuFloatingPanel {
        if let panel { return panel }
        let p = HoverMenuFloatingPanel(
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
        p.autorecalculatesKeyViewLoop = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let surface = HoverMenuSurfaceView(frame: NSRect(x: 0, y: 0, width: 260, height: 180))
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
        let delay = Duration.seconds(max(0.02, closeDelay))
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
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
                || liveAnchor.insetBy(dx: -2, dy: -2).contains(mousePt)
            {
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
            guard let self else { return event }
            return self.handleLocalMonitorEvent(event)
        }
    }

    internal func handleLocalMonitorEvent(_ event: NSEvent) -> NSEvent? {
        guard isPanelVisible else { return event }
        if isModalChildActive {
            return event
        }

        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            if event.window === panel {
                return event
            }
            if let win = event.window, isPointInRegisteredTrigger(windowPoint: event.locationInWindow, in: win) {
                return event
            }
            dismiss(restoreFocus: false)
            return event

        case .keyDown:
            // Never swallow Tab / Shift-Tab key-view navigation
            if event.keyCode == 48 {
                return event
            }
            // Do not intercept keys while a modal sheet or other modal window is active
            if hostWindow?.attachedSheet != nil {
                return event
            }
            if let keyWin = NSApp?.keyWindow,
                keyWin !== hostWindow,
                keyWin !== panel
            {
                return event
            }

            if event.keyCode == 53 {  // Escape
                dismiss()
                return nil
            }
            if event.keyCode == 125 {  // Down arrow
                if let nav = activeContentController as? HoverMenuKeyboardNavigable {
                    nav.moveSelection(delta: 1)
                    return nil
                }
            }
            if event.keyCode == 126 {  // Up arrow
                if let nav = activeContentController as? HoverMenuKeyboardNavigable {
                    nav.moveSelection(delta: -1)
                    return nil
                }
            }
            if event.keyCode == 36 || event.keyCode == 76 {  // Return / Enter
                if panel?.allowsKeyFocus == true,
                    let fr = panel?.firstResponder,
                    (fr is NSButton || fr is GotooSegmentedPill)
                {
                    return event
                }
                if let nav = activeContentController as? HoverMenuKeyboardNavigable,
                    nav.activateKeyboardSelection()
                {
                    return nil
                }
                if let vc = activeContentController,
                    onHandleReturnKey?(vc, isPinned, isPointerInsidePanel) == true
                {
                    return nil
                }
            }
            return event

        default:
            return event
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
            hostWin.alphaValue > 0.05
        else {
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
                    self?.handleWindowNotification(name)
                }
            }
            windowObservers.append(obs)
        }
    }

    internal func handleWindowNotification(_ name: Notification.Name) {
        guard isPanelVisible else { return }
        if name == NSWindow.didResignKeyNotification {
            if isModalChildActive {
                return
            }
            if panel?.allowsKeyFocus == true, isPanelCurrentlyKey() {
                return
            }
            dismiss(restoreFocus: false)
            return
        }
        if name == NSApplication.didResignActiveNotification {
            if let hostWin = hostWindow,
                !isPinned,
                let anchor = activeAnchorView ?? hostWin.contentView,
                canAutoOpenHover(for: anchor)
            {
                let mousePt = NSEvent.mouseLocation
                if panel?.frame.insetBy(dx: -2, dy: -2).contains(mousePt) == true
                    || activeAnchorScreenRect.insetBy(dx: -2, dy: -2).contains(mousePt)
                {
                    return
                }
            }
            dismiss(restoreFocus: false)
            return
        }
        let shouldRestore = (name == NSWindow.didMoveNotification || name == NSWindow.didResizeNotification)
        dismiss(restoreFocus: shouldRestore)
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
private final class HoverMenuFloatingPanel: NSPanel {
    var allowsKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class HoverMenuSurfaceView: NSView {

    var onPointerHoverChanged: ((Bool) -> Void)?
    private var isPointerInside = false
    private let rimOverlay = HoverMenuRimOverlayView(frame: .zero)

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
        addTrackingArea(
            NSTrackingArea(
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
private final class HoverMenuRimOverlayView: NSView {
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
