import AppKit

/// Draws breadcrumb text in flipped coordinates with half-up pixel rounding matching
/// `GotooTextMetrics.drawOpticallyCenteredText`, using a row-shared optical reference string
/// so all segments in the breadcrumb bar share a single baseline and stay optically aligned
/// with sibling labels, icons, and pill buttons at Retina @2x.
@MainActor
private func drawBreadcrumbOpticalReferenceText(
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

/// Visual and layout configuration preset shared by `PathBarView` and `StatusBarPathView` breadcrumbs.
internal struct BreadcrumbControlStyle: Equatable, Sendable {
    internal enum FontPreset: Equatable, Sendable {
        case chromeTab
        case compactStatusBar
    }

    internal enum TextDrawingMode: Equatable, Sendable {
        case opticallyCentered
        case opticalReference
    }

    internal enum ChevronHitWidthMode: Equatable, Sendable {
        case fixedMinPointerTarget
        case proportionalCompact
    }

    internal enum LocalizationPreset: Equatable, Sendable {
        case pathBar
        case statusBar
    }

    let fontPreset: FontPreset
    let textDrawingMode: TextDrawingMode
    let chevronHitWidthMode: ChevronHitWidthMode
    let localizationPreset: LocalizationPreset
    let ellipsisTextOriginX: CGFloat
    let ellipsisTextTrailingInset: CGFloat
    let ellipsisTextMinWidth: CGFloat
    let ellipsisChevronTrailingOffset: CGFloat
    let ellipsisIntrinsicLabelPadding: CGFloat
    let ellipsisIntrinsicExtraWidth: CGFloat
    let segmentLeadingSymbolReserve: CGFloat
    let segmentLeadingSymbolWidth: CGFloat
    let segmentLeadingPadding: CGFloat
    let segmentIntrinsicLabelPadding: CGFloat
    let segmentIntrinsicMinLabelWidth: CGFloat
    let segmentIntrinsicSiblingTrailingWidth: CGFloat
    let segmentIntrinsicPlainTrailingWidth: CGFloat
    let segmentMaxIntrinsicWidth: CGFloat
    let segmentTrailingReserveLast: CGFloat
    let segmentTrailingReservePlain: CGFloat
    let segmentPlainChevronTrailingOffset: CGFloat
    let chevronPointSize: CGFloat
    let leadingSymbolStandardPointSize: CGFloat
    let leadingSymbolCompactPointSize: CGFloat

    static let pathBar = BreadcrumbControlStyle(
        fontPreset: .chromeTab,
        textDrawingMode: .opticallyCentered,
        chevronHitWidthMode: .fixedMinPointerTarget,
        localizationPreset: .pathBar,
        ellipsisTextOriginX: 6,
        ellipsisTextTrailingInset: 18,
        ellipsisTextMinWidth: 10,
        ellipsisChevronTrailingOffset: 13,
        ellipsisIntrinsicLabelPadding: 12,
        ellipsisIntrinsicExtraWidth: 12,
        segmentLeadingSymbolReserve: 17,
        segmentLeadingSymbolWidth: 13,
        segmentLeadingPadding: 6,
        segmentIntrinsicLabelPadding: 12,
        segmentIntrinsicMinLabelWidth: DesignTokens.minPointerTarget,
        segmentIntrinsicSiblingTrailingWidth: DesignTokens.minPointerTarget,
        segmentIntrinsicPlainTrailingWidth: 14,
        segmentMaxIntrinsicWidth: 192,
        segmentTrailingReserveLast: 12,
        segmentTrailingReservePlain: 22,
        segmentPlainChevronTrailingOffset: 13,
        chevronPointSize: 8.5,
        leadingSymbolStandardPointSize: 11.0,
        leadingSymbolCompactPointSize: 11.0
    )

    static let statusBar = BreadcrumbControlStyle(
        fontPreset: .compactStatusBar,
        textDrawingMode: .opticalReference,
        chevronHitWidthMode: .proportionalCompact,
        localizationPreset: .statusBar,
        ellipsisTextOriginX: 4,
        ellipsisTextTrailingInset: 16,
        ellipsisTextMinWidth: 8,
        ellipsisChevronTrailingOffset: 12,
        ellipsisIntrinsicLabelPadding: 20,
        ellipsisIntrinsicExtraWidth: 0,
        segmentLeadingSymbolReserve: 15,
        segmentLeadingSymbolWidth: 12,
        segmentLeadingPadding: 5,
        segmentIntrinsicLabelPadding: 10,
        segmentIntrinsicMinLabelWidth: 24,
        segmentIntrinsicSiblingTrailingWidth: 20,
        segmentIntrinsicPlainTrailingWidth: 12,
        segmentMaxIntrinsicWidth: 176,
        segmentTrailingReserveLast: 10,
        segmentTrailingReservePlain: 16,
        segmentPlainChevronTrailingOffset: 11,
        chevronPointSize: 8.0,
        leadingSymbolStandardPointSize: 10.5,
        leadingSymbolCompactPointSize: 9.5
    )

    @MainActor
    func ellipsisFont(for tier: TypographyTier) -> NSFont {
        switch fontPreset {
        case .chromeTab:
            return DesignTokens.typography(for: tier).chromeTabRegularFont
        case .compactStatusBar:
            return DesignTokens.fontSmall(tier == .standard ? 11.5 : 10.5)
        }
    }

    @MainActor
    func segmentFont(for tier: TypographyTier, isLast: Bool) -> NSFont {
        switch fontPreset {
        case .chromeTab:
            let scale = DesignTokens.typography(for: tier)
            return isLast ? scale.chromeTabMediumFont : scale.chromeTabRegularFont
        case .compactStatusBar:
            let size: CGFloat = tier == .standard ? 11.5 : 10.5
            return isLast ? DesignTokens.fontMedium(size) : DesignTokens.fontSmall(size)
        }
    }

    func chevronHitWidth(forBoundsWidth boundsWidth: CGFloat) -> CGFloat {
        switch chevronHitWidthMode {
        case .fixedMinPointerTarget:
            return DesignTokens.minPointerTarget
        case .proportionalCompact:
            return min(20, max(14, floor(boundsWidth * 0.4)))
        }
    }

    func leadingSymbolPointSize(for tier: TypographyTier) -> CGFloat {
        tier == .standard ? leadingSymbolStandardPointSize : leadingSymbolCompactPointSize
    }

    func ellipsisTooltip() -> String {
        switch localizationPreset {
        case .pathBar:
            return GotooL10n.text("pathBar.overflow.tooltip", defaultValue: "Show Hidden Parent Folders")
        case .statusBar:
            return GotooL10n.text("statusBar.path.moreAncestorsTooltip", defaultValue: "Show Hidden Parent Folders")
        }
    }

    func ellipsisAccessibilityLabel() -> String {
        switch localizationPreset {
        case .pathBar:
            return GotooL10n.text("pathBar.overflow.a11y", defaultValue: "More Parent Folders")
        case .statusBar:
            return GotooL10n.text("statusBar.path.moreAncestorsA11y", defaultValue: "More Parent Folders")
        }
    }
}

/// Shared base view for breadcrumb controls providing tracking areas, pointing-hand cursors,
/// hover state, high-contrast border discipline, pill background drawing, and arrow-key focus handling.
@MainActor
internal class BreadcrumbControlBaseView: GotooFocusableView {
    internal let style: BreadcrumbControlStyle
    private var hovered = false
    internal private(set) var isDropHighlighted = false

    var onMoveFocus: ((Int) -> Void)?
    var typographyTier: TypographyTier = .standard
    var opticalReferenceText: String?

    init(frame frameRect: NSRect, style: BreadcrumbControlStyle) {
        self.style = style
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    internal var currentSpringLoadingHighlight: NSSpringLoadingHighlight { .none }

    internal func setDropHighlighted(_ highlighted: Bool) {
        if isDropHighlighted != highlighted {
            isDropHighlighted = highlighted
            needsDisplay = true
        }
    }

    internal func resolvedBorderWidth(for theme: ResolvedTheme, isFocused: Bool = false) -> CGFloat {
        let springHighlight = currentSpringLoadingHighlight
        if isDropHighlighted || springHighlight != .none {
            return springHighlight == .emphasized ? 1.8 : 1.2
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

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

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

    internal func drawBreadcrumbPillBackgroundAndBorder(in pillRect: NSRect, theme: ResolvedTheme) {
        let borderWidth = resolvedBorderWidth(for: theme, isFocused: false)
        let springHighlight = currentSpringLoadingHighlight

        if springHighlight == .emphasized {
            theme.accent.withAlphaComponent(0.28).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if isDropHighlighted || springHighlight != .none {
            theme.accent.withAlphaComponent(0.18).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            theme.accent.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            let path = NSBezierPath(roundedRect: pillRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            path.fill()
            if borderWidth > 0 {
                let strokePath = NSBezierPath(
                    roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: DesignTokens.radiusMicro,
                    yRadius: DesignTokens.radiusMicro
                )
                theme.controlBorderHover.setStroke()
                strokePath.lineWidth = borderWidth
                strokePath.stroke()
            }
        } else if borderWidth > 0 {
            let strokePath = NSBezierPath(
                roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: DesignTokens.radiusMicro,
                yRadius: DesignTokens.radiusMicro
            )
            theme.controlBorder.setStroke()
            strokePath.lineWidth = borderWidth
            strokePath.stroke()
        }
    }

    internal func drawBreadcrumbText(
        _ text: String,
        font: NSFont,
        color: NSColor,
        in rect: NSRect,
        backingScale: CGFloat
    ) -> CGFloat? {
        switch style.textDrawingMode {
        case .opticallyCentered:
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
            ]
            return GotooTextMetrics.drawOpticallyCenteredText(
                text,
                attributes: attrs,
                in: rect,
                isFlipped: false,
                backingScale: backingScale
            )
        case .opticalReference:
            drawBreadcrumbOpticalReferenceText(
                text,
                opticalReferenceText: opticalReferenceText,
                font: font,
                color: color,
                in: rect,
                backingScale: backingScale
            )
            return nil
        }
    }

    internal func alignedSymbolOriginY(forTextMidY textMidY: CGFloat?) -> CGFloat {
        guard let textMidY else { return 0 }
        return textMidY - bounds.height / 2
    }
}

/// Leading overflow ellipsis button shared by `PathBarView` and `StatusBarPathView` for depth- or width-clipped ancestors.
@MainActor
internal final class BreadcrumbEllipsisButton: BreadcrumbControlBaseView, NSSpringLoadingDestination {
    private var springLoadingState = SpringLoadingState<Bool>()

    var onClick: ((NSView) -> Void)?
    var onValidateDrag: ((NSDraggingInfo) -> NSDragOperation)?
    var onDragHoverTriggered: (([URL], Bool, NSView) -> Void)?
    var onPerformDrop: (([URL], Bool, NSView) -> Bool)?

    override init(frame frameRect: NSRect = .zero, style: BreadcrumbControlStyle = .statusBar) {
        super.init(frame: frameRect, style: style)
        registerForDraggedTypes([.fileURL])
        toolTip = style.ellipsisTooltip()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var currentSpringLoadingHighlight: NSSpringLoadingHighlight { springLoadingState.highlight }

    func cancelPendingDragHover() {
        let hadHighlight = springLoadingState.highlight != .none || springLoadingState.target != nil
        springLoadingState.exit()
        if hadHighlight {
            needsDisplay = true
        }
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(self)
        return true
    }

    override func accessibilityLabel() -> String? {
        style.ellipsisAccessibilityLabel()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(self)
        return true
    }

    override var intrinsicContentSize: NSSize {
        let font = style.ellipsisFont(for: typographyTier)
        let textW = ("…" as NSString).size(withAttributes: [.font: font]).width
        let minTarget = DesignTokens.minPointerTarget
        let labelW = max(minTarget, ceil(textW) + style.ellipsisIntrinsicLabelPadding)
        return NSSize(width: labelW + style.ellipsisIntrinsicExtraWidth, height: minTarget)
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onClick?(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        drawBreadcrumbPillBackgroundAndBorder(in: bounds, theme: theme)

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let font = style.ellipsisFont(for: typographyTier)
        let textW = max(style.ellipsisTextMinWidth, bounds.width - style.ellipsisTextTrailingInset)
        let textMidY = drawBreadcrumbText(
            "…",
            font: font,
            color: theme.inkSecondary,
            in: NSRect(x: style.ellipsisTextOriginX, y: 0, width: textW, height: bounds.height),
            backingScale: scale
        )
        let symbolY = alignedSymbolOriginY(forTextMidY: textMidY)
        let chevronBox = NSRect(
            x: bounds.width - style.ellipsisChevronTrailingOffset,
            y: symbolY,
            width: 10,
            height: bounds.height
        )
        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.right",
            pointSize: style.chevronPointSize,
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
        setDropHighlighted(!op.isEmpty)
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = onValidateDrag?(sender) ?? []
        setDropHighlighted(!op.isEmpty)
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
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        cancelPendingDragHover()
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        cancelPendingDragHover()
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cancelPendingDragHover()
        setDropHighlighted(false)
        needsDisplay = true
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        return onPerformDrop?(urls, isCopy, self) ?? false
    }
}

/// Interactive breadcrumb segment shared by `PathBarView` and `StatusBarPathView` supporting
/// click navigation, sibling folder chevron menus, and local, cloud, or writable archive file drops.
@MainActor
internal final class BreadcrumbSegmentView: BreadcrumbControlBaseView, NSSpringLoadingDestination {
    private let title: String
    internal let url: URL
    internal let cloudAccountID: UUID?
    internal let cloudFolderID: String?
    internal let isLast: Bool
    internal let hasSiblingMenu: Bool
    private let leadingSymbol: String?
    private let leadingSymbolTint: NSColor?
    private var springLoadingState = SpringLoadingState<URL>()

    var onClick: ((URL) -> Void)?
    var onShowSiblings: ((URL, NSView) -> Void)?
    var onDropFiles: (([URL], URL, Bool) -> Void)?
    var segmentTitle: String { title }

    internal var canAcceptFileDrops: Bool {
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
        leadingSymbolTint: NSColor? = nil,
        style: BreadcrumbControlStyle = .statusBar
    ) {
        self.title = title
        self.url = url
        self.isLast = isLast
        self.hasSiblingMenu = hasSiblingMenu
        self.cloudAccountID = cloudAccountID
        self.cloudFolderID = cloudFolderID
        self.leadingSymbol = leadingSymbol
        self.leadingSymbolTint = leadingSymbolTint
        super.init(frame: .zero, style: style)
        if canAcceptFileDrops {
            registerForDraggedTypes([.fileURL])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var currentSpringLoadingHighlight: NSSpringLoadingHighlight { springLoadingState.highlight }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(url)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        guard !isLast && hasSiblingMenu else { return false }
        onShowSiblings?(url, self)
        return true
    }

    override func accessibilityLabel() -> String? { title }

    override func accessibilityPerformPress() -> Bool {
        onClick?(url)
        return true
    }

    var chevronHitRect: NSRect {
        guard !isLast && hasSiblingMenu else { return .zero }
        let hitW = style.chevronHitWidth(forBoundsWidth: bounds.width)
        return NSRect(x: max(0, bounds.width - hitW), y: 0, width: min(hitW, bounds.width), height: bounds.height)
    }

    var segmentClickRect: NSRect {
        guard !isLast && hasSiblingMenu else { return bounds }
        return NSRect(x: 0, y: 0, width: max(0, bounds.width - chevronHitRect.width), height: bounds.height)
    }

    override var intrinsicContentSize: NSSize {
        let font = style.segmentFont(for: typographyTier, isLast: isLast)
        let textW = (title as NSString).size(withAttributes: [.font: font]).width
        let leadingW: CGFloat = leadingSymbol != nil ? style.segmentLeadingSymbolReserve : 0
        let labelW = max(style.segmentIntrinsicMinLabelWidth, ceil(textW) + style.segmentIntrinsicLabelPadding + leadingW)
        let trailingW: CGFloat =
            isLast
            ? 0
            : (hasSiblingMenu ? style.segmentIntrinsicSiblingTrailingWidth : style.segmentIntrinsicPlainTrailingWidth)
        return NSSize(width: min(style.segmentMaxIntrinsicWidth, labelW + trailingW), height: DesignTokens.minPointerTarget)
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
        let trailingReserve: CGFloat =
            isLast
            ? style.segmentTrailingReserveLast
            : (hasSiblingMenu ? chevronHitRect.width + 6 : style.segmentTrailingReservePlain)
        let textW = max(10, bounds.width - trailingReserve)
        let basePill = (isLast || !hasSiblingMenu) ? bounds : segmentClickRect
        let pillRect = NSRect(x: basePill.minX, y: 0, width: max(12, basePill.width), height: bounds.height)
        drawBreadcrumbPillBackgroundAndBorder(in: pillRect, theme: theme)

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let font = style.segmentFont(for: typographyTier, isLast: isLast)
        let color = isLast ? theme.inkPrimary : theme.inkSecondary
        let leadingReserve: CGFloat = leadingSymbol != nil ? style.segmentLeadingSymbolReserve : 0
        let textMidY = drawBreadcrumbText(
            title,
            font: font,
            color: color,
            in: NSRect(
                x: style.segmentLeadingPadding + leadingReserve,
                y: 0,
                width: max(10, textW - leadingReserve),
                height: bounds.height
            ),
            backingScale: scale
        )
        let symbolY = alignedSymbolOriginY(forTextMidY: textMidY)
        if let leadingSymbol {
            let iconBox = NSRect(
                x: style.segmentLeadingPadding,
                y: symbolY,
                width: style.segmentLeadingSymbolWidth,
                height: bounds.height
            )
            GotooSymbolMetrics.drawCenteredSymbol(
                leadingSymbol,
                pointSize: style.leadingSymbolPointSize(for: typographyTier),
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
                ? NSRect(x: chevronHitRect.minX, y: symbolY, width: chevronHitRect.width, height: bounds.height)
                : NSRect(
                    x: bounds.width - style.segmentPlainChevronTrailingOffset,
                    y: symbolY,
                    width: 10,
                    height: bounds.height
                )
            GotooSymbolMetrics.drawCenteredSymbol(
                "chevron.right",
                pointSize: style.chevronPointSize,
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
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        springLoadingState.exit()
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        setDropHighlighted(false)
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        springLoadingState.exit()
        setDropHighlighted(false)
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
        setDropHighlighted(!op.isEmpty)
        return op
    }
}
