import AppKit

/// Draws breadcrumb text in flipped coordinates with half-up pixel rounding matching
/// `GotooTextMetrics.drawOpticallyCenteredText`, using a row-shared optical reference string
/// so all segments in the breadcrumb bar share a single baseline and stay optically aligned
/// with sibling labels, icons, and pill buttons at Retina @2x.
@MainActor
private func drawStatusBarBreadcrumbText(
    _ text: String,
    opticalReferenceText: String?,
    font: NSFont,
    color: NSColor,
    in rect: NSRect,
    backingScale: CGFloat
) {
    guard !text.isEmpty, let ctx = NSGraphicsContext.current else { return }
    let scale = GotooTextMetrics.resolvedBackingScale(fallback: backingScale)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .left
    paragraph.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
    ]
    let textSize = (text as NSString).size(withAttributes: attrs)
    let optOff: CGFloat
    if let reference = opticalReferenceText, !reference.isEmpty {
        optOff = GotooTextMetrics.opticalCenterOffsetFromTop(for: font, text: reference)
    } else {
        optOff = GotooTextMetrics.opticalCenterOffsetFromTop(for: font)
    }
    let drawH = textSize.height + 1
    let topFromTop = round((rect.height / 2 - optOff) * scale) / scale

    let cg = ctx.cgContext
    cg.saveGState()
    cg.translateBy(x: 0, y: rect.maxY)
    cg.scaleBy(x: 1, y: -1)
    let prevCtx = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    (text as NSString).draw(
        with: NSRect(x: rect.minX, y: topFromTop, width: max(8, rect.width), height: drawH),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: attrs
    )
    NSGraphicsContext.current = prevCtx
    cg.restoreGState()
}

@MainActor
internal final class StatusBarAncestorMenuPayload: NSObject {
    let item: PathBarView.AncestorItem

    init(item: PathBarView.AncestorItem) {
        self.item = item
    }
}

@MainActor
internal final class StatusBarAncestorDropPayload: NSObject {
    let urls: [URL]
    let destination: URL
    let isCopy: Bool

    init(urls: [URL], destination: URL, isCopy: Bool) {
        self.urls = urls
        self.destination = destination
        self.isCopy = isCopy
    }
}

/// Leading overflow ellipsis button inside `StatusBarPathView` for depth- or width-clipped ancestors.
@MainActor
internal final class StatusBarBreadcrumbEllipsisButton: GotooFocusableView, NSSpringLoadingDestination {
    private var hovered = false
    internal private(set) var isDropHighlighted = false
    private var springLoadingState = SpringLoadingState<Bool>()

    var onClick: ((NSView) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var onValidateDrag: ((NSDraggingInfo) -> NSDragOperation)?
    var onDragHoverTriggered: (([URL], Bool, NSView) -> Void)?
    var onPerformDrop: (([URL], Bool, NSView) -> Bool)?
    var typographyTier: TypographyTier = .standard
    var opticalReferenceText: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        toolTip = GotooL10n.text("statusBar.path.moreAncestorsTooltip", defaultValue: "Show Hidden Parent Folders")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    func cancelPendingDragHover() {
        let hadHighlight = springLoadingState.highlight != .none || springLoadingState.target != nil
        springLoadingState.exit()
        if hadHighlight {
            needsDisplay = true
        }
    }

    internal func resolvedBorderWidth(for theme: ResolvedTheme, isFocused: Bool = false) -> CGFloat {
        if isDropHighlighted || springLoadingState.highlight != .none {
            return springLoadingState.highlight == .emphasized ? 1.8 : 1.2
        }
        if isFocused {
            return 1.5
        }
        return theme.isIncreasedContrast ? DesignTokens.strokeRegular : 0
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 123 {
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 124 {
            onMoveFocus?(1)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(self)
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        GotooL10n.text("statusBar.path.moreAncestorsA11y", defaultValue: "More Parent Folders")
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(self)
        return true
    }

    override var intrinsicContentSize: NSSize {
        let font = DesignTokens.fontSmall(typographyTier == .standard ? 11.5 : 10.5)
        let textW = ("…" as NSString).size(withAttributes: [.font: font]).width
        let width = max(DesignTokens.minPointerTarget, ceil(textW) + 20)
        return NSSize(width: width, height: DesignTokens.minPointerTarget)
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
            )
        )
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if bounds.width > 0 && bounds.height > 0 {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onClick?(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let borderWidth = resolvedBorderWidth(for: theme, isFocused: false)
        if springLoadingState.highlight == .emphasized {
            theme.accent.withAlphaComponent(0.28).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if isDropHighlighted || springLoadingState.highlight != .none {
            theme.accent.withAlphaComponent(0.18).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            let path = NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            if borderWidth > 0 {
                let strokePath = NSBezierPath(
                    roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: DesignTokens.radiusMicro,
                    yRadius: DesignTokens.radiusMicro
                )
                theme.controlBorderHover.setStroke()
                strokePath.lineWidth = borderWidth
                strokePath.stroke()
            }
        } else if borderWidth > 0 {
            let strokePath = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                xRadius: DesignTokens.radiusMicro,
                yRadius: DesignTokens.radiusMicro
            )
            theme.controlBorder.setStroke()
            strokePath.lineWidth = borderWidth
            strokePath.stroke()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let font = DesignTokens.fontSmall(typographyTier == .standard ? 11.5 : 10.5)
        let textW = max(8, bounds.width - 16)
        drawStatusBarBreadcrumbText(
            "…",
            opticalReferenceText: opticalReferenceText,
            font: font,
            color: theme.inkSecondary,
            in: NSRect(x: 4, y: 0, width: textW, height: bounds.height),
            backingScale: scale
        )
        let chevronBox = NSRect(x: bounds.width - 12, y: 0, width: 10, height: bounds.height)
        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.right",
            pointSize: 8.0,
            weight: .semibold,
            tint: theme.inkTertiary,
            in: chevronBox,
            backingScale: scale,
            isFlipped: false
        )
        drawKeyboardFocusRingIfNeeded(
            in: NSRect(x: 1, y: 1, width: max(2, bounds.width - 2), height: max(2, bounds.height - 2)),
            cornerRadius: DesignTokens.radiusMicro
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = onValidateDrag?(sender) ?? []
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = onValidateDrag?(sender) ?? []
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let valid = !(onValidateDrag?(draggingInfo) ?? []).isEmpty
        let options = springLoadingState.enter(target: valid ? true : nil)
        needsDisplay = true
        return options
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let valid = !(onValidateDrag?(draggingInfo) ?? []).isEmpty
        let (options, targetChanged) = springLoadingState.update(target: valid ? true : nil)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            needsDisplay = true
        }
        return options
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if springLoadingState.updateHighlight(draggingInfo.springLoadingHighlight) {
            needsDisplay = true
        }
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let target = springLoadingState.activate(activated)
        needsDisplay = true
        if target == true {
            let urls = FileDragDrop.fileURLs(from: draggingInfo)
            guard !urls.isEmpty else { return }
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            onDragHoverTriggered?(urls, isCopy, self)
        }
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingState.exit()
        needsDisplay = true
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        return onPerformDrop?(urls, isCopy, self) ?? false
    }
}

/// Interactive breadcrumb segment inside `StatusBarPathView` supporting click navigation,
/// sibling folder chevron menus, and per-segment file drag-and-drop.
@MainActor
internal final class StatusBarBreadcrumbSegmentView: GotooFocusableView, NSSpringLoadingDestination {
    private let title: String
    internal let url: URL
    internal let cloudAccountID: UUID?
    internal let cloudFolderID: String?
    internal let isLast: Bool
    internal let hasSiblingMenu: Bool
    private let leadingSymbol: String?
    private let leadingSymbolTint: NSColor?
    private var hovered = false
    internal private(set) var isDropHighlighted = false
    private var springLoadingState = SpringLoadingState<URL>()

    var onClick: ((URL) -> Void)?
    var onShowSiblings: ((URL, NSView) -> Void)?
    var onDropFiles: (([URL], URL, Bool) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var segmentTitle: String { title }
    var typographyTier: TypographyTier = .standard
    var opticalReferenceText: String?

    private var canAcceptFileDrops: Bool {
        url.isFileURL || CloudLocationURL.parse(url) != nil || FileDragDrop.isWritableArchiveDestination(url)
    }

    init(
        title: String,
        url: URL,
        isLast: Bool,
        hasSiblingMenu: Bool = false,
        cloudAccountID: UUID? = nil,
        cloudFolderID: String? = nil,
        leadingSymbol: String? = nil,
        leadingSymbolTint: NSColor? = nil
    ) {
        self.title = title
        self.url = url
        self.isLast = isLast
        self.hasSiblingMenu = hasSiblingMenu
        self.cloudAccountID = cloudAccountID
        self.cloudFolderID = cloudFolderID
        self.leadingSymbol = leadingSymbol
        self.leadingSymbolTint = leadingSymbolTint
        super.init(frame: .zero)
        if canAcceptFileDrops {
            registerForDraggedTypes([.fileURL])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    internal func resolvedBorderWidth(for theme: ResolvedTheme, isFocused: Bool = false) -> CGFloat {
        if isDropHighlighted || springLoadingState.highlight != .none {
            return springLoadingState.highlight == .emphasized ? 1.8 : 1.2
        }
        if isFocused {
            return 1.5
        }
        return theme.isIncreasedContrast ? DesignTokens.strokeRegular : 0
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 123 {
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 124 {
            onMoveFocus?(1)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(url)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        guard !isLast && hasSiblingMenu else { return false }
        onShowSiblings?(url, self)
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityPerformPress() -> Bool {
        onClick?(url)
        return true
    }

    var chevronHitRect: NSRect {
        guard !isLast && hasSiblingMenu else { return .zero }
        let hitW = min(20, max(14, floor(bounds.width * 0.4)))
        return NSRect(x: max(0, bounds.width - hitW), y: 0, width: min(hitW, bounds.width), height: bounds.height)
    }

    var segmentClickRect: NSRect {
        guard !isLast && hasSiblingMenu else { return bounds }
        return NSRect(x: 0, y: 0, width: max(0, bounds.width - chevronHitRect.width), height: bounds.height)
    }

    private func labelFont() -> NSFont {
        let size: CGFloat = typographyTier == .standard ? 11.5 : 10.5
        return isLast ? DesignTokens.fontMedium(size) : DesignTokens.fontSmall(size)
    }

    override var intrinsicContentSize: NSSize {
        let font = labelFont()
        let textW = (title as NSString).size(withAttributes: [.font: font]).width
        let leadingW: CGFloat = leadingSymbol != nil ? 15 : 0
        let labelW = max(24, ceil(textW) + 10 + leadingW)
        let trailingW: CGFloat = isLast ? 0 : (hasSiblingMenu ? 20 : 12)
        return NSSize(width: min(176, labelW + trailingW), height: DesignTokens.minPointerTarget)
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
            )
        )
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if bounds.width > 0 && bounds.height > 0 {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        if !isLast && hasSiblingMenu && chevronHitRect.contains(pt) {
            onShowSiblings?(url, self)
        } else {
            onClick?(url)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trailingReserve: CGFloat = isLast ? 10 : (hasSiblingMenu ? chevronHitRect.width + 6 : 16)
        let textW = max(10, bounds.width - trailingReserve)
        let borderWidth = resolvedBorderWidth(for: theme, isFocused: false)

        if springLoadingState.highlight == .emphasized {
            theme.accent.withAlphaComponent(0.28).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if isDropHighlighted || springLoadingState.highlight != .none {
            theme.accent.withAlphaComponent(0.18).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            let pillRect = (isLast || !hasSiblingMenu) ? bounds : segmentClickRect
            let highlightRect = NSRect(x: pillRect.minX, y: 0, width: max(12, pillRect.width), height: bounds.height)
            NSBezierPath(
                roundedRect: highlightRect,
                xRadius: DesignTokens.radiusMicro,
                yRadius: DesignTokens.radiusMicro
            ).fill()
            if borderWidth > 0 {
                let strokePath = NSBezierPath(
                    roundedRect: highlightRect.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: DesignTokens.radiusMicro,
                    yRadius: DesignTokens.radiusMicro
                )
                theme.controlBorderHover.setStroke()
                strokePath.lineWidth = borderWidth
                strokePath.stroke()
            }
        } else if borderWidth > 0 {
            let pillRect = (isLast || !hasSiblingMenu) ? bounds : segmentClickRect
            let strokeRect = NSRect(x: pillRect.minX, y: 0, width: max(12, pillRect.width), height: bounds.height).insetBy(dx: 0.5, dy: 0.5)
            let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.controlBorder.setStroke()
            strokePath.lineWidth = borderWidth
            strokePath.stroke()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let font = labelFont()
        let color = isLast ? theme.inkPrimary : theme.inkSecondary
        let leadingReserve: CGFloat = leadingSymbol != nil ? 15 : 0
        drawStatusBarBreadcrumbText(
            title,
            opticalReferenceText: opticalReferenceText,
            font: font,
            color: color,
            in: NSRect(x: 5 + leadingReserve, y: 0, width: max(10, textW - leadingReserve), height: bounds.height),
            backingScale: scale
        )
        if let leadingSymbol {
            let iconBox = NSRect(x: 5, y: 0, width: 12, height: bounds.height)
            GotooSymbolMetrics.drawCenteredSymbol(
                leadingSymbol,
                pointSize: typographyTier == .standard ? 10.5 : 9.5,
                weight: .medium,
                tint: leadingSymbolTint ?? color,
                in: iconBox,
                backingScale: scale,
                isFlipped: false
            )
        }

        if !isLast {
            let chevronBox =
                hasSiblingMenu
                ? NSRect(x: chevronHitRect.minX, y: 0, width: chevronHitRect.width, height: bounds.height)
                : NSRect(x: bounds.width - 11, y: 0, width: 10, height: bounds.height)
            GotooSymbolMetrics.drawCenteredSymbol(
                "chevron.right",
                pointSize: 8.0,
                weight: .semibold,
                tint: theme.inkTertiary,
                in: chevronBox,
                backingScale: scale,
                isFlipped: false
            )
        }

        let focusW = (isLast || !hasSiblingMenu) ? bounds.width : max(12, segmentClickRect.width)
        drawKeyboardFocusRingIfNeeded(
            in: NSRect(x: 1, y: 1, width: max(2, focusW - 2), height: max(2, bounds.height - 2)),
            cornerRadius: DesignTokens.radiusMicro
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateSegmentDrop(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateSegmentDrop(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
        guard canAcceptFileDrops else { return false }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        guard PathBarBreadcrumbHelper.canAcceptFileDrop(urls: urls, destination: url, isCopy: isCopy) else {
            return false
        }
        onDropFiles?(urls, url, isCopy)
        return true
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetURL(for: draggingInfo)
        let options = springLoadingState.enter(target: target)
        needsDisplay = true
        return options
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetURL(for: draggingInfo)
        let (options, targetChanged) = springLoadingState.update(target: target)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            needsDisplay = true
        }
        return options
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if springLoadingState.updateHighlight(draggingInfo.springLoadingHighlight) {
            needsDisplay = true
        }
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let target = springLoadingState.activate(activated)
        needsDisplay = true
        if let target {
            onClick?(target)
        }
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingState.exit()
        needsDisplay = true
    }

    private func springLoadingTargetURL(for sender: NSDraggingInfo) -> URL? {
        guard !isLast, canAcceptFileDrops else { return nil }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return nil }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        return PathBarBreadcrumbHelper.canAcceptFileDrop(urls: urls, destination: url, isCopy: isCopy) ? url : nil
    }

    private func validateSegmentDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAcceptFileDrops else { return [] }
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: url, forceCopy: isCopy)
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }
}
