import AppKit
import QuartzCore

/// AppKit 复用辅助：绝不强解包或触发跨类型强转。
@MainActor
public enum Reuse {
    public static func cell<T: NSTableCellView>(_ table: NSTableView, _ type: T.Type) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = table.makeView(withIdentifier: id, owner: nil) as? T {
            return v
        }
        let v = T(frame: .zero)
        v.identifier = id
        return v
    }

    public static func row<T: NSTableRowView>(_ table: NSTableView, _ type: T.Type) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = table.makeView(withIdentifier: id, owner: nil) as? T {
            return v
        }
        let v = T(frame: .zero)
        v.identifier = id
        return v
    }

    public static func item<T: NSCollectionViewItem>(_ view: NSCollectionView, _ type: T.Type, at indexPath: IndexPath) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = view.makeItem(withIdentifier: id, for: indexPath) as? T {
            return v
        }
        let v = T()
        v.identifier = id
        return v
    }
}

/// 可配置背景色、圆角与描边的轻量自绘容器（用于卡片、图标项、状态条、分割线）。
public final class BackgroundView: NSView {

    public var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    public var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    public var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    public var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    public var ignoresHitTest: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        ignoresHitTest ? nil : super.hitTest(point)
    }

    public override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            if cornerRadius > 0 {
                NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            } else {
                bounds.fill()
            }
        }
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path = cornerRadius > 0
                ? NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
                : NSBezierPath(rect: rect)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

/// 极细分隔线（0.5pt 实线）。
public final class HairlineView: NSView {
    public var lineColor: NSColor = NSColor(white: 0.5, alpha: 0.2) { didSet { needsDisplay = true } }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func draw(_ dirtyRect: NSRect) {
        lineColor.setFill()
        bounds.fill()
    }
}

/// 键盘提示胶囊（如 Command Palette 右侧的 ⌘D / ⇧⌘P）。
public final class ShortcutBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    public var isHighlighted: Bool = false {
        didSet {
            if isHighlighted != oldValue {
                needsDisplay = true
            }
        }
    }

    public var text: String = "" {
        didSet {
            label.stringValue = text
            isHidden = text.isEmpty
            needsDisplay = true
            invalidateIntrinsicContentSize()
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = DesignTokens.fontMicro(10)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        let s = label.intrinsicContentSize
        return NSSize(width: max(22, s.width + 12), height: 18)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 4, yRadius: 4)
        if isHighlighted {
            label.textColor = theme.inkPrimary
            theme.surfaceRaised.withAlphaComponent(theme.isDark ? 0.36 : 0.78).setFill()
            path.fill()
            theme.accent.withAlphaComponent(0.36).setStroke()
        } else {
            label.textColor = theme.inkSecondary
            theme.controlBg.setFill()
            path.fill()
            theme.hairline.setStroke()
        }
        path.lineWidth = 0.5
        path.stroke()
    }
}

/// 空文件夹 / 无匹配结果占位视图。
@MainActor
public final class EmptyFolderView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "此文件夹为空")
    private let subLabel = NSTextField(labelWithString: "按 ⇧⌘N 新建文件夹，或按 / 进行当前目录快速筛选")

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        if let img = NSImage(systemSymbolName: "folder", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = DesignTokens.fontTitle(14)
        titleLabel.alignment = .center
        subLabel.font = DesignTokens.fontSmall(11.5)
        subLabel.alignment = .center

        for v: NSView in [iconView, titleLabel, subLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
            iconView.widthAnchor.constraint(equalToConstant: 42),
            iconView.heightAnchor.constraint(equalToConstant: 42),
            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 10),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public func setTitle(_ title: String, subtitle: String) {
        titleLabel.stringValue = title
        subLabel.stringValue = subtitle
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconView.contentTintColor = theme.inkTertiary
        titleLabel.textColor = theme.inkSecondary
        subLabel.textColor = theme.inkTertiary
    }
}

/// 原生悬浮行内重命名编辑器（用于图标网格与 Miller 分栏视图的就地重命名）。
@MainActor
public final class InlineRenameOverlayField: NSTextField, NSTextFieldDelegate {

    private var originalName: String = ""
    private var finishCallback: ((String?) -> Void)?

    public static func stemSelectionRange(for name: String, isDirectory: Bool) -> NSRange {
        let ns = name as NSString
        if !isDirectory && !ns.pathExtension.isEmpty {
            let stem = ns.deletingPathExtension
            return NSRange(location: 0, length: max(0, stem.utf16.count))
        }
        return NSRange(location: 0, length: ns.length)
    }

    public func begin(
        entry: FileEntry,
        multiLineCentered: Bool,
        font: NSFont,
        onFinish: @escaping (String?) -> Void
    ) {
        originalName = entry.name
        finishCallback = onFinish
        stringValue = entry.name
        self.font = font
        isEditable = true
        isSelectable = true
        isBezeled = false
        focusRingType = .none
        drawsBackground = true
        let theme = AppState.shared.resolvedTheme
        backgroundColor = theme.surfaceRaised
        textColor = theme.inkPrimary
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.borderWidth = 1.5
        layer?.borderColor = theme.accent.cgColor

        if multiLineCentered {
            alignment = .center
            usesSingleLineMode = false
            maximumNumberOfLines = 2
            lineBreakMode = .byWordWrapping
        } else {
            alignment = .left
            usesSingleLineMode = true
            lineBreakMode = .byTruncatingMiddle
        }

        delegate = self
        window?.makeFirstResponder(self)
        if let editor = currentEditor() {
            editor.selectedRange = Self.stemSelectionRange(for: entry.name, isDirectory: entry.isDirectory)
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            complete(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            complete(commit: false)
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        complete(commit: true)
    }

    private func complete(commit: Bool) {
        guard let callback = finishCallback else { return }
        finishCallback = nil
        isEditable = false
        let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if commit && !trimmed.isEmpty && trimmed != originalName {
            callback(trimmed)
        } else {
            callback(nil)
        }
    }
}

// MARK: - Gotoo 轻量复用控件

private func verticallyCenteredCellRect(for bounds: NSRect, contentHeight: CGFloat) -> NSRect {
    let dy = max(0, (bounds.height - contentHeight) / 2.0)
    return NSRect(
        x: bounds.origin.x,
        y: bounds.origin.y + dy,
        width: bounds.width,
        height: min(bounds.height, contentHeight)
    )
}

/// 单行无边框输入框垂直居中单元格，消除 AppKit 无边框 NSTextField 默认贴顶绘制导致的偏移。
public final class VerticallyCenteredTextFieldCell: NSTextFieldCell {

    private var isEditingOrSelecting = false

    public override init(textCell string: String) {
        super.init(textCell: string)
        configureDefaults()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = true
        wraps = false
        isScrollable = true
        lineBreakMode = .byTruncatingTail
    }

    private func centeredRect(for bounds: NSRect) -> NSRect {
        let contentH = super.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: max(1, bounds.width), height: .greatestFiniteMagnitude)
        ).height
        return verticallyCenteredCellRect(for: bounds, contentHeight: contentH)
    }

    public override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let base = super.drawingRect(forBounds: rect)
        return isEditingOrSelecting ? base : centeredRect(for: base)
    }

    public override func titleRect(forBounds rect: NSRect) -> NSRect {
        centeredRect(for: super.titleRect(forBounds: rect))
    }

    public override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let centered = centeredRect(for: super.drawingRect(forBounds: rect))
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        isEditingOrSelecting = false
    }

    public override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let centered = centeredRect(for: super.drawingRect(forBounds: rect))
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        isEditingOrSelecting = false
    }
}

/// 密码输入场景的垂直居中单元格（NSSecureTextField 必须搭配 NSSecureTextFieldCell）。
public final class VerticallyCenteredSecureTextFieldCell: NSSecureTextFieldCell {

    private var isEditingOrSelecting = false

    public override init(textCell string: String) {
        super.init(textCell: string)
        configureDefaults()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = true
        wraps = false
        isScrollable = true
        lineBreakMode = .byTruncatingTail
    }

    private func centeredRect(for bounds: NSRect) -> NSRect {
        let contentH = super.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: max(1, bounds.width), height: .greatestFiniteMagnitude)
        ).height
        return verticallyCenteredCellRect(for: bounds, contentHeight: contentH)
    }

    public override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let base = super.drawingRect(forBounds: rect)
        return isEditingOrSelecting ? base : centeredRect(for: base)
    }

    public override func titleRect(forBounds rect: NSRect) -> NSRect {
        centeredRect(for: super.titleRect(forBounds: rect))
    }

    public override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let centered = centeredRect(for: super.drawingRect(forBounds: rect))
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        isEditingOrSelecting = false
    }

    public override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let centered = centeredRect(for: super.drawingRect(forBounds: rect))
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        isEditingOrSelecting = false
    }
}

/// SF Symbol 实际墨迹包围盒测量与光学居中绘制辅助（消除不同字重/符号自带基线留白导致的上下跳动）。
@MainActor
public enum GotooSymbolMetrics {

    private struct CacheKey: Hashable {
        let name: String
        let pt10: Int
        let weightRaw: CGFloat
    }

    private static var cache: [CacheKey: NSRect] = [:]

    public static func configuredImage(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        if name == "gotoo.pane.split.1t2b" || name == "gotoo.pane.split.2t1b" {
            return makePaneSplitSymbol(
                name: name,
                pointSize: pointSize,
                weight: weight,
                accessibilityDescription: accessibilityDescription
            )
        }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription) else {
            return nil
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return base.withSymbolConfiguration(cfg) ?? base
    }

    private static func makePaneSplitSymbol(
        name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        accessibilityDescription: String?
    ) -> NSImage {
        let w = max(10, round(pointSize * 1.46))
        let h = max(8, round(pointSize * 1.08))
        let weightScale: CGFloat
        if weight.rawValue >= NSFont.Weight.semibold.rawValue {
            weightScale = 1.12
        } else if weight.rawValue <= NSFont.Weight.light.rawValue {
            weightScale = 0.85
        } else {
            weightScale = 1.0
        }
        let strokeW = max(1.0, min(1.5, pointSize * 0.095)) * weightScale
        let cornerR = max(1.5, pointSize * 0.19)
        let isTopOneBottomTwo = (name == "gotoo.pane.split.1t2b")

        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { bounds in
            let box = bounds.insetBy(dx: strokeW * 0.65, dy: strokeW * 0.65)
            NSColor.black.setStroke()

            let outer = NSBezierPath(roundedRect: box, xRadius: cornerR, yRadius: cornerR)
            outer.lineWidth = strokeW
            outer.stroke()

            let dividers = NSBezierPath()
            dividers.lineWidth = strokeW
            // 水平中线
            dividers.move(to: NSPoint(x: box.minX, y: box.midY))
            dividers.line(to: NSPoint(x: box.maxX, y: box.midY))
            // AppKit 非翻转坐标系：minY 为底部，maxY 为顶部
            if isTopOneBottomTwo {
                // 上一下二：下半部分居中竖线
                dividers.move(to: NSPoint(x: box.midX, y: box.minY))
                dividers.line(to: NSPoint(x: box.midX, y: box.midY))
            } else {
                // 上二下一：上半部分居中竖线
                dividers.move(to: NSPoint(x: box.midX, y: box.midY))
                dividers.line(to: NSPoint(x: box.midX, y: box.maxY))
            }
            dividers.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    public static func inkBounds(
        for name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        image: NSImage
    ) -> NSRect {
        let key = CacheKey(name: name, pt10: Int(round(pointSize * 10)), weightRaw: weight.rawValue)
        if let hit = cache[key] {
            return hit
        }
        let s = image.size
        guard s.width > 0, s.height > 0 else {
            return NSRect(origin: .zero, size: s)
        }
        let scale = 2
        let pw = max(1, Int(ceil(s.width * CGFloat(scale))))
        let ph = max(1, Int(ceil(s.height * CGFloat(scale))))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pw,
            pixelsHigh: ph,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSRect(origin: .zero, size: s)
        }
        rep.size = s
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: s), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        var minX = pw
        var maxX = -1
        var minY = ph
        var maxY = -1
        if let data = rep.bitmapData {
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            for y in 0..<ph {
                let row = data.advanced(by: y * bpr)
                for x in 0..<pw {
                    if row[x * spp + (spp - 1)] > 16 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        let rect: NSRect
        if maxX >= minX && maxY >= minY {
            let l = CGFloat(minX) / CGFloat(scale)
            let r = CGFloat(maxX + 1) / CGFloat(scale)
            let b = s.height - CGFloat(maxY + 1) / CGFloat(scale)
            let t = s.height - CGFloat(minY) / CGFloat(scale)
            rect = NSRect(x: l, y: b, width: r - l, height: t - b)
        } else {
            rect = NSRect(origin: .zero, size: s)
        }
        cache[key] = rect
        return rect
    }

    public static func drawCenteredSymbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        tint: NSColor,
        in targetRect: NSRect,
        accessibilityDescription: String? = nil,
        backingScale: CGFloat = 2.0,
        isFlipped: Bool = false
    ) {
        guard let styled = configuredImage(
            name,
            pointSize: pointSize,
            weight: weight,
            accessibilityDescription: accessibilityDescription
        ) else {
            return
        }
        let s = styled.size
        let ink = inkBounds(for: name, pointSize: pointSize, weight: weight, image: styled)
        let scale = max(1.0, backingScale)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let drawX = align(targetRect.midX - ink.midX)
        let inkMidYInView = isFlipped ? (s.height - ink.midY) : ink.midY
        let drawY = align(targetRect.midY - inkMidYInView)
        let tinted = NSImage(size: s, flipped: false) { r in
            tint.set()
            r.fill()
            styled.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        tinted.draw(in: NSRect(x: drawX, y: drawY, width: s.width, height: s.height))
    }
}

/// 基于实际墨迹包围盒光学居中的纯符号视图（替代易受 SF Symbol 留白影响的 NSImageView）。
@MainActor
public final class GotooCenteredSymbolView: NSView {

    public var symbolName: String { didSet { needsDisplay = true } }
    public var pointSize: CGFloat { didSet { needsDisplay = true } }
    public var weight: NSFont.Weight { didSet { needsDisplay = true } }
    public var tintColor: NSColor { didSet { needsDisplay = true } }
    public var accessibilityLabel: String? { didSet { needsDisplay = true } }

    public init(
        symbol: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .medium,
        tintColor: NSColor = .secondaryLabelColor,
        accessibilityLabel: String? = nil
    ) {
        self.symbolName = symbol
        self.pointSize = pointSize
        self.weight = weight
        self.tintColor = tintColor
        self.accessibilityLabel = accessibilityLabel
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func draw(_ dirtyRect: NSRect) {
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: pointSize,
            weight: weight,
            tint: tintColor,
            in: bounds,
            accessibilityDescription: accessibilityLabel,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )
    }
}

/// Gotoo 胶囊按钮（NSButton 子类，严格遵循 inkPrimary 低 alpha 派生规则，保留完整 NSButton 点击与查找兼容）。
@MainActor
public final class GotooPillButton: NSButton {

    public enum Style: Sendable {
        case neutral
        case accent
        case ghost
        case destructive
    }

    public enum SymbolPosition: Sendable {
        case leading
        case trailing
    }

    public var style: Style = .neutral { didSet { needsDisplay = true } }
    public var symbolPosition: SymbolPosition = .leading { didSet { needsDisplay = true } }
    public var symbolName: String? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var symbolPointSize: CGFloat = 11.5 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var isToggledOn: Bool = false { didSet { needsDisplay = true } }
    public var cornerRadius: CGFloat = DesignTokens.radiusControl { didSet { needsDisplay = true } }
    public var horizontalPadding: CGFloat = 10 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var verticalPadding: CGFloat = 4 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var compactIconOnly: Bool = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public func applyTheme() {
        needsDisplay = true
    }

    private var isHovered = false
    private var customTooltipText: String?

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: resolvedHoverTooltip, for: self)
        }
    }

    private var resolvedHoverTooltip: String? {
        let custom = customTooltipText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    public convenience init(
        title: String = "",
        symbol: String? = nil,
        style: Style = .neutral,
        compactIconOnly: Bool = false,
        tooltip: String? = nil
    ) {
        self.init(frame: .zero)
        self.title = title
        self.symbolName = symbol
        self.style = style
        self.compactIconOnly = compactIconOnly
        self.toolTip = tooltip
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        focusRingType = .none
        font = DesignTokens.fontMedium(11)
        wantsLayer = true
    }

    public override var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var font: NSFont? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    public override var intrinsicContentSize: NSSize {
        let isSmall = (controlSize == .small || controlSize == .mini)
        let minH: CGFloat = isSmall ? 22 : 24
        let iconSize: CGFloat = symbolName != nil ? ceil(symbolPointSize + 2) : 0
        if compactIconOnly || (title.isEmpty && symbolName != nil) {
            let side = max(minH, iconSize + horizontalPadding * 1.4)
            return NSSize(width: side, height: max(minH, iconSize + verticalPadding * 2))
        }
        let textFont = font ?? DesignTokens.fontMedium(isSmall ? 11 : 12)
        let textSize = (title as NSString).size(withAttributes: [.font: textFont])
        let spacing: CGFloat = (symbolName != nil && !title.isEmpty) ? 5 : 0
        let hPad = isSmall ? max(7, horizontalPadding - 2) : horizontalPadding
        let w = ceil(hPad * 2 + iconSize + spacing + textSize.width)
        let h = max(minH, ceil(max(textSize.height, iconSize) + verticalPadding * 2))
        return NSSize(width: w, height: h)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        GotooTooltipController.shared.schedule(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        GotooTooltipController.shared.hide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        super.mouseDown(with: event)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let pressed = isEnabled && isHighlighted
        let hovered = isEnabled && isHovered

        let bg: NSColor?
        let border: NSColor?
        let fg: NSColor

        switch style {
        case .accent:
            if !isEnabled {
                bg = theme.controlBg
                border = theme.hairline
                fg = theme.inkTertiary
            } else if pressed {
                bg = theme.accent.withAlphaComponent(0.82)
                border = nil
                fg = theme.accentForeground
            } else if hovered {
                bg = theme.accent.withAlphaComponent(0.92)
                border = nil
                fg = theme.accentForeground
            } else {
                bg = theme.accent
                border = nil
                fg = theme.accentForeground
            }
        case .neutral:
            if !isEnabled {
                bg = theme.controlBg.scalingAlpha(by: 0.55)
                border = theme.hairline.scalingAlpha(by: 0.5)
                fg = theme.inkTertiary
            } else if isToggledOn {
                bg = theme.accentSoft
                border = theme.accent.withAlphaComponent(0.32)
                fg = theme.accent
            } else if pressed {
                bg = theme.controlPressed
                border = theme.strokeStrong
                fg = theme.inkPrimary
            } else if hovered {
                bg = theme.controlHover
                border = theme.hairline
                fg = theme.inkPrimary
            } else {
                bg = theme.controlBg
                border = theme.hairline
                fg = theme.inkPrimary
            }
        case .ghost:
            if !isEnabled {
                bg = nil
                border = nil
                fg = theme.inkTertiary
            } else if isToggledOn {
                bg = theme.accentSoft
                border = theme.accent.withAlphaComponent(0.28)
                fg = theme.accent
            } else if pressed {
                bg = theme.controlPressed
                border = theme.hairline
                fg = theme.inkPrimary
            } else if hovered {
                bg = theme.controlHover
                border = theme.hairline.scalingAlpha(by: 0.6)
                fg = theme.inkPrimary
            } else {
                bg = nil
                border = nil
                fg = theme.inkSecondary
            }
        case .destructive:
            if !isEnabled {
                bg = theme.controlBg.scalingAlpha(by: 0.55)
                border = theme.hairline.scalingAlpha(by: 0.5)
                fg = theme.inkTertiary
            } else if pressed {
                bg = theme.danger
                border = nil
                fg = NSColor.white
            } else if hovered {
                bg = theme.danger.withAlphaComponent(theme.isDark ? 0.24 : 0.16)
                border = theme.danger.withAlphaComponent(0.38)
                fg = theme.danger
            } else {
                bg = theme.danger.withAlphaComponent(theme.isDark ? 0.16 : 0.10)
                border = theme.danger.withAlphaComponent(0.32)
                fg = theme.danger
            }
        }

        if let bg {
            bg.setFill()
            path.fill()
        }
        if let border {
            border.setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }

        let showTitle = !compactIconOnly && !title.isEmpty
        let textFont = font ?? DesignTokens.fontMedium(11)
        let textAttrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: fg]
        let textSize = showTitle ? (title as NSString).size(withAttributes: textAttrs) : .zero

        var iconVisualWidth: CGFloat = 0
        if let symbolName,
           let styled = GotooSymbolMetrics.configuredImage(
               symbolName,
               pointSize: symbolPointSize,
               weight: .medium,
               accessibilityDescription: toolTip ?? title
           ) {
            iconVisualWidth = GotooSymbolMetrics.inkBounds(
                for: symbolName,
                pointSize: symbolPointSize,
                weight: .medium,
                image: styled
            ).width
        }
        let hasIcon = symbolName != nil && iconVisualWidth > 0

        let spacing: CGFloat = (hasIcon && showTitle) ? 5 : 0
        let totalW = iconVisualWidth + spacing + textSize.width
        var x = max(bounds.minX + 4, align((bounds.width - totalW) / 2))

        if symbolPosition == .trailing && showTitle {
            let maxTextW = max(8, bounds.maxX - x - 4 - (hasIcon ? (iconVisualWidth + spacing) : 0))
            let drawnTextW = min(textSize.width, maxTextW)
            let ty = align((bounds.height - textSize.height) / 2)
            (title as NSString).draw(
                with: NSRect(x: x, y: ty, width: maxTextW, height: textSize.height + 1),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: textAttrs
            )
            if hasIcon, let symbolName {
                let iconRect = NSRect(x: x + drawnTextW + spacing, y: bounds.minY, width: iconVisualWidth, height: bounds.height)
                GotooSymbolMetrics.drawCenteredSymbol(
                    symbolName,
                    pointSize: symbolPointSize,
                    weight: .medium,
                    tint: fg,
                    in: iconRect,
                    accessibilityDescription: toolTip ?? title,
                    backingScale: scale,
                    isFlipped: true
                )
            }
        } else {
            if hasIcon, let symbolName {
                let iconRect = NSRect(x: x, y: bounds.minY, width: iconVisualWidth, height: bounds.height)
                GotooSymbolMetrics.drawCenteredSymbol(
                    symbolName,
                    pointSize: symbolPointSize,
                    weight: .medium,
                    tint: fg,
                    in: iconRect,
                    accessibilityDescription: toolTip ?? title,
                    backingScale: scale,
                    isFlipped: true
                )
                x += iconVisualWidth + spacing
            }
            if showTitle {
                let ty = align((bounds.height - textSize.height) / 2)
                let availW = max(8, bounds.maxX - x - 4)
                (title as NSString).draw(
                    with: NSRect(x: x, y: ty, width: availW, height: textSize.height + 1),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: textAttrs
                )
            }
        }
    }
}

/// Gotoo 分段胶囊切换器（支持图标模式与文字标签模式）。
@MainActor
public final class GotooSegmentedPill: NSView, NSViewToolTipOwner {

    public struct Item: Sendable {
        public let title: String?
        public let symbol: String?
        public let tooltip: String
        public init(symbol: String, tooltip: String) {
            self.title = nil
            self.symbol = symbol
            self.tooltip = tooltip
        }
        public init(title: String, symbol: String? = nil, tooltip: String = "") {
            self.title = title
            self.symbol = symbol
            self.tooltip = tooltip.isEmpty ? title : tooltip
        }
    }

    public var onSelect: ((Int) -> Void)?
    public var selectedIndex: Int = 0 {
        didSet {
            if selectedIndex != oldValue {
                needsDisplay = true
            }
        }
    }

    private var items: [Item] = []
    private var hoveredIndex: Int?
    public var iconItemWidth: CGFloat = 28 {
        didSet {
            if iconItemWidth != oldValue {
                invalidateIntrinsicContentSize()
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    public convenience init(titles: [String], onSelect: ((Int) -> Void)? = nil) {
        self.init(frame: .zero)
        self.onSelect = onSelect
        configure(titles: titles)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(items: [Item]) {
        self.items = items
        if !items.isEmpty, selectedIndex >= items.count {
            selectedIndex = 0
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func configure(titles: [String]) {
        configure(items: titles.map { Item(title: $0) })
    }

    public func setTitle(_ title: String, at index: Int) {
        guard items.indices.contains(index) else { return }
        let old = items[index]
        let newTooltip = old.tooltip == old.title ? title : old.tooltip
        items[index] = Item(title: title, symbol: old.symbol, tooltip: newTooltip)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        needsDisplay = true
    }

    private var hasTextItems: Bool {
        items.contains { ($0.title?.isEmpty == false) }
    }

    public override var intrinsicContentSize: NSSize {
        let count = max(1, items.count)
        if !hasTextItems {
            return NSSize(width: CGFloat(count) * iconItemWidth + 4, height: 26)
        }
        let font = DesignTokens.fontMedium(11.5)
        var maxSegW: CGFloat = 68
        for item in items {
            let textW = ((item.title ?? "") as NSString).size(withAttributes: [.font: font]).width
            let iconW: CGFloat = item.symbol != nil ? 17 : 0
            maxSegW = max(maxSegW, ceil(textW + iconW + 24))
        }
        return NSSize(width: maxSegW * CGFloat(count) + 4, height: 26)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        let idx = index(at: convert(event.locationInWindow, from: nil))
        hoveredIndex = idx
        needsDisplay = true
        if let idx, let item = items[safe: idx] {
            GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: segmentRect(at: idx))
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        let idx = index(at: convert(event.locationInWindow, from: nil))
        if idx != hoveredIndex {
            hoveredIndex = idx
            needsDisplay = true
            if let idx, let item = items[safe: idx] {
                GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: segmentRect(at: idx))
            } else {
                GotooTooltipController.shared.hide(for: self)
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
        GotooTooltipController.shared.hide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = index(at: pt), items.indices.contains(idx) {
            selectedIndex = idx
            needsDisplay = true
            onSelect?(idx)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    private func index(at point: NSPoint) -> Int? {
        guard bounds.contains(point), !items.isEmpty else { return nil }
        let innerW = max(1, bounds.width - 4)
        let segW = innerW / CGFloat(items.count)
        let raw = Int(floor((point.x - 2) / segW))
        return items.indices.contains(raw) ? raw : nil
    }

    private func segmentRect(at idx: Int) -> NSRect {
        let count = max(1, items.count)
        let innerW = max(1, bounds.width - 4)
        let segW = innerW / CGFloat(count)
        return NSRect(x: 2 + CGFloat(idx) * segW, y: 2, width: segW, height: max(10, bounds.height - 4))
    }

    public func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        if let idx = index(at: point), let item = items[safe: idx] {
            return item.tooltip
        }
        return ""
    }

    public override func layout() {
        super.layout()
        removeAllToolTips()
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: 7.5, yRadius: 7.5)
        theme.tabTrackBackground.setFill()
        trackPath.fill()

        for (idx, item) in items.enumerated() {
            let rect = segmentRect(at: idx)
            let isSelected = (idx == selectedIndex)
            let isHovered = (idx == hoveredIndex)
            if isSelected {
                let pillRect = rect.insetBy(dx: 0.5, dy: 0.5)
                let pill = NSBezierPath(roundedRect: pillRect, xRadius: 5.5, yRadius: 5.5)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(theme.isDark ? 0.30 : 0.10)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                theme.surfaceRaised.setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
                theme.tabActiveBorder.setStroke()
                pill.lineWidth = DesignTokens.strokeHairline
                pill.stroke()
            } else if isHovered {
                theme.controlHover.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
            }

            let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
            let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }

            let tint = isSelected ? theme.inkPrimary : theme.inkSecondary
            let titleText = item.title ?? ""
            let hasTitle = !titleText.isEmpty
            let weight: NSFont.Weight = isSelected ? .semibold : .medium

            if hasTitle {
                let textFont = isSelected ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.5)
                let attrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: tint]
                let textSize = (titleText as NSString).size(withAttributes: attrs)
                var iconVisualW: CGFloat = 0
                if let sym = item.symbol,
                   let styled = GotooSymbolMetrics.configuredImage(
                       sym,
                       pointSize: 11,
                       weight: weight,
                       accessibilityDescription: item.tooltip
                   ) {
                    iconVisualW = GotooSymbolMetrics.inkBounds(for: sym, pointSize: 11, weight: weight, image: styled).width
                }
                let hasIcon = item.symbol != nil && iconVisualW > 0
                let spacing: CGFloat = hasIcon ? 5 : 0
                let totalW = min(rect.width - 10, iconVisualW + spacing + textSize.width)
                var drawX = max(rect.minX + 5, align(rect.midX - totalW / 2))
                if hasIcon, let sym = item.symbol {
                    let iconRect = NSRect(x: drawX, y: rect.minY, width: iconVisualW, height: rect.height)
                    GotooSymbolMetrics.drawCenteredSymbol(
                        sym,
                        pointSize: 11,
                        weight: weight,
                        tint: tint,
                        in: iconRect,
                        accessibilityDescription: item.tooltip,
                        backingScale: scale,
                        isFlipped: false
                    )
                    drawX += iconVisualW + spacing
                }
                let availW = max(8, rect.maxX - drawX - 5)
                let ty = align(rect.midY - textSize.height / 2)
                (titleText as NSString).draw(
                    with: NSRect(x: drawX, y: ty, width: availW, height: textSize.height + 1),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attrs
                )
            } else if let sym = item.symbol {
                GotooSymbolMetrics.drawCenteredSymbol(
                    sym,
                    pointSize: 12,
                    weight: weight,
                    tint: tint,
                    in: rect,
                    accessibilityDescription: item.tooltip,
                    backingScale: scale,
                    isFlipped: false
                )
            }
        }
    }
}

/// Gotoo 统一浮层圆角卡片容器（10pt 圆角 + 双层内外描边 + 柔和投影，兼容 Frame 布局与 Auto Layout）。
@MainActor
public final class GotooCardView: NSView {

    public var cornerRadius: CGFloat = DesignTokens.paneCornerRadius {
        didSet {
            applyTheme()
            needsLayout = true
        }
    }
    public var showsShadow: Bool = true {
        didSet { applyTheme() }
    }

    private let shadowHost = NSView(frame: .zero)
    private let cardContainer = NSView(frame: .zero)
    private let innerRimLayer = CALayer()

    public var contentContainer: NSView { cardContainer }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true

        shadowHost.wantsLayer = true
        shadowHost.autoresizingMask = [.width, .height]
        addSubview(shadowHost)

        cardContainer.wantsLayer = true
        cardContainer.layer?.masksToBounds = true
        cardContainer.layer?.borderWidth = 1.0
        cardContainer.autoresizingMask = [.width, .height]
        shadowHost.addSubview(cardContainer)

        innerRimLayer.borderWidth = 1.0
        cardContainer.layer?.addSublayer(innerRimLayer)

        applyTheme()
    }

    public override func layout() {
        super.layout()
        shadowHost.frame = bounds
        cardContainer.frame = shadowHost.bounds
        innerRimLayer.frame = cardContainer.bounds
        innerRimLayer.cornerRadius = cornerRadius
        if showsShadow, bounds.width > 2, bounds.height > 2 {
            shadowHost.layer?.shadowPath = CGPath(
                roundedRect: shadowHost.bounds,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
        } else {
            shadowHost.layer?.shadowPath = nil
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        cardContainer.layer?.cornerRadius = cornerRadius
        cardContainer.layer?.backgroundColor = theme.surfaceRaised.cgColor
        cardContainer.layer?.borderColor = theme.paneBorderOuter.cgColor

        innerRimLayer.cornerRadius = cornerRadius
        innerRimLayer.borderColor = theme.paneInnerRim.cgColor

        if showsShadow {
            shadowHost.layer?.shadowColor = NSColor.black.cgColor
            shadowHost.layer?.shadowOpacity = theme.paneShadowOpacity
            shadowHost.layer?.shadowRadius = 4.5
            shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            shadowHost.layer?.shadowOpacity = 0
            shadowHost.layer?.shadowRadius = 0
        }
    }
}

/// Gotoo 胶囊搜索输入框（8pt 圆角胶囊底 + 放大镜图标 + NSTextField + 一键清除）。
@MainActor
public final class GotooCapsuleSearchField: NSView, NSTextFieldDelegate {

    public var onTextChanged: ((String) -> Void)?
    public let textField = NSTextField(frame: .zero)

    public var stringValue: String {
        get { textField.stringValue }
        set {
            textField.stringValue = newValue
            updateClearButtonVisibility()
        }
    }

    public var placeholderString: String? {
        get { textField.placeholderString }
        set { textField.placeholderString = newValue }
    }

    private let bgView = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 11.5, weight: .medium, accessibilityLabel: "搜索")
    private let clearBtn = GotooPillButton(symbol: "xmark.circle.fill", style: .ghost, compactIconOnly: true, tooltip: "清空搜索")

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        bgView.cornerRadius = DesignTokens.radiusControl
        bgView.borderWidth = DesignTokens.strokeHairline
        addSubview(bgView)

        bgView.addSubview(iconView)

        textField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = DesignTokens.fontSmall(12)
        textField.maximumNumberOfLines = 1
        textField.cell?.usesSingleLineMode = true
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        bgView.addSubview(textField)

        clearBtn.symbolPointSize = 11
        clearBtn.horizontalPadding = 3
        clearBtn.verticalPadding = 2
        clearBtn.target = self
        clearBtn.action = #selector(clearClicked)
        clearBtn.isHidden = true
        bgView.addSubview(clearBtn)

        applyTheme()
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 240, height: 26)
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        bgView.frame = bounds
        iconView.frame = NSRect(x: 9, y: 0, width: 13, height: h)
        let rightPad: CGFloat = clearBtn.isHidden ? 8 : 26
        clearBtn.frame = NSRect(x: max(26, w - 24), y: floor((h - 20) / 2), width: 20, height: 20)
        textField.frame = NSRect(x: 27, y: 0, width: max(40, w - 27 - rightPad), height: h)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        bgView.backgroundColor = theme.controlBg
        bgView.borderColor = theme.hairline.scalingAlpha(by: 0.75)
        iconView.tintColor = theme.inkTertiary
        textField.textColor = theme.inkPrimary
        clearBtn.applyTheme()
    }

    public func controlTextDidChange(_ obj: Notification) {
        updateClearButtonVisibility()
        onTextChanged?(textField.stringValue)
    }

    private func updateClearButtonVisibility() {
        let shouldHide = textField.stringValue.isEmpty
        if clearBtn.isHidden != shouldHide {
            clearBtn.isHidden = shouldHide
            needsLayout = true
        }
    }

    @objc private func clearClicked() {
        textField.stringValue = ""
        updateClearButtonVisibility()
        onTextChanged?("")
    }
}

/// Gotoo 透明画布间隙分割视图：提供顺滑可拖拽分栏热区而不绘制生硬分隔黑线。
public final class GotooCanvasSplitView: NSSplitView {
    private let customThickness: CGFloat

    public init(frame frameRect: NSRect = .zero, dividerThickness: CGFloat = DesignTokens.paneGutter) {
        self.customThickness = dividerThickness
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        self.customThickness = DesignTokens.paneGutter
        super.init(coder: coder)
    }

    public override var dividerThickness: CGFloat { customThickness }
    public override var dividerColor: NSColor { .clear }
    public override func drawDivider(in rect: NSRect) {}
}

// MARK: - Gotoo 表单控件（开关、胶囊输入框、下拉选择器）

/// Gotoo 胶囊滑动开关（34 × 19pt）。
@MainActor
public final class GotooToggleSwitch: NSControl {

    public var isOn: Bool = false {
        didSet {
            if isOn != oldValue {
                needsDisplay = true
            }
        }
    }
    public var onToggle: ((Bool) -> Void)?

    private var isHovered = false
    private var isPressed = false

    public convenience init(isOn: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        self.init(frame: NSRect(x: 0, y: 0, width: 34, height: 19))
        self.isOn = isOn
        self.onToggle = onToggle
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 19) }

    public func applyTheme() {
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside {
            toggleValue()
        } else {
            needsDisplay = true
        }
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && isEnabled { // Space
            toggleValue()
            return
        }
        super.keyDown(with: event)
    }

    private func toggleValue() {
        isOn.toggle()
        needsDisplay = true
        onToggle?(isOn)
        if let action, let target {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trackRect = NSRect(
            x: floor((bounds.width - 34) / 2),
            y: floor((bounds.height - 19) / 2),
            width: 34,
            height: 19
        )
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 9.5, yRadius: 9.5)

        let bg: NSColor
        if !isEnabled {
            bg = isOn ? theme.accent.withAlphaComponent(0.45) : theme.controlBg.scalingAlpha(by: 0.6)
        } else if isOn {
            bg = isPressed ? theme.accent.withAlphaComponent(0.82) : (isHovered ? theme.accent.withAlphaComponent(0.92) : theme.accent)
        } else {
            let offAlpha: CGFloat = isPressed ? 0.22 : (isHovered ? 0.19 : (theme.isDark ? 0.16 : 0.14))
            bg = theme.inkPrimary.withAlphaComponent(offAlpha)
        }
        bg.setFill()
        trackPath.fill()

        if !isOn {
            theme.hairline.scalingAlpha(by: 0.9).setStroke()
            trackPath.lineWidth = DesignTokens.strokeHairline
            trackPath.stroke()
        }

        let knobW: CGFloat = isPressed ? 17 : 15
        let knobH: CGFloat = 15
        let knobX = isOn ? (trackRect.maxX - 2 - knobW) : (trackRect.minX + 2)
        let knobRect = NSRect(x: knobX, y: trackRect.minY + 2, width: knobW, height: knobH)
        let knobPath = NSBezierPath(roundedRect: knobRect, xRadius: knobH / 2, yRadius: knobH / 2)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(theme.isDark ? 0.35 : 0.18)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        let knobColor: NSColor = isEnabled ? .white : NSColor.white.withAlphaComponent(0.75)
        knobColor.setFill()
        knobPath.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Gotoo 8pt 圆角胶囊文本输入框（支持明文/密码、焦点高亮边与即时回调）。
@MainActor
public final class GotooCapsuleTextField: NSView, NSTextFieldDelegate {

    public var onTextChanged: ((String) -> Void)?
    public var onEndEditing: ((String) -> Void)?
    public var onSubmit: ((String) -> Void)?
    public let textField: NSTextField

    public var stringValue: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    public var placeholderString: String? {
        get { textField.placeholderString }
        set { textField.placeholderString = newValue }
    }

    public var font: NSFont? {
        get { textField.font }
        set { textField.font = newValue }
    }

    public var isEditable: Bool {
        get { textField.isEditable }
        set {
            textField.isEditable = newValue
            applyTheme()
        }
    }

    public var isTextSelectable: Bool {
        get { textField.isSelectable }
        set { textField.isSelectable = newValue }
    }

    public var lineBreakMode: NSLineBreakMode {
        get { textField.lineBreakMode }
        set {
            textField.lineBreakMode = newValue
            textField.cell?.lineBreakMode = newValue
        }
    }

    public var alignment: NSTextAlignment {
        get { textField.alignment }
        set { textField.alignment = newValue }
    }

    public var isEnabled: Bool {
        get { textField.isEnabled }
        set {
            textField.isEnabled = newValue
            alphaValue = newValue ? 1.0 : 0.6
        }
    }

    private let bgView = BackgroundView(frame: .zero)
    private var isFocusedField = false

    public init(secure: Bool = false, frame frameRect: NSRect = .zero) {
        self.textField = secure ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        self.textField = NSTextField(frame: .zero)
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        bgView.cornerRadius = DesignTokens.radiusControl
        bgView.borderWidth = DesignTokens.strokeHairline
        addSubview(bgView)

        textField.cell = (textField is NSSecureTextField)
            ? VerticallyCenteredSecureTextFieldCell(textCell: "")
            : VerticallyCenteredTextFieldCell(textCell: "")
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = DesignTokens.fontSmall(12)
        textField.maximumNumberOfLines = 1
        textField.cell?.usesSingleLineMode = true
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        bgView.addSubview(textField)
        applyTheme()
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 240, height: 28)
    }

    public override func layout() {
        super.layout()
        bgView.frame = bounds
        textField.frame = NSRect(
            x: 10,
            y: 0,
            width: max(40, bounds.width - 20),
            height: bounds.height
        )
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        bgView.backgroundColor = textField.isEditable ? theme.controlBg : theme.surfaceBackground
        bgView.borderColor = isFocusedField
            ? theme.accent.withAlphaComponent(0.78)
            : theme.hairline.scalingAlpha(by: textField.isEditable ? 0.78 : 0.6)
        bgView.borderWidth = isFocusedField ? 1.2 : DesignTokens.strokeHairline
        textField.textColor = theme.inkPrimary
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?(textField.stringValue)
            return false
        }
        return false
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        isFocusedField = true
        applyTheme()
    }

    public func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(textField.stringValue)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        isFocusedField = false
        applyTheme()
        onEndEditing?(textField.stringValue)
    }
}

/// Gotoo 8pt 圆角胶囊下拉选择器（弹出原生 NSMenu）。
@MainActor
public final class GotooPopUpButton: NSView {

    public var onSelect: ((Int, String) -> Void)?
    public private(set) var items: [String] = []
    public private(set) var selectedIndex: Int = -1

    public var titleOfSelectedItem: String? {
        items[safe: selectedIndex]
    }
    public var indexOfSelectedItem: Int { selectedIndex }

    private var isHovered = false
    private var isPressed = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 220, height: 26)
    }

    public func setItems(_ titles: [String], selectedIndex: Int = 0) {
        self.items = titles
        if titles.isEmpty {
            self.selectedIndex = -1
        } else {
            self.selectedIndex = max(0, min(titles.count - 1, selectedIndex))
        }
        needsDisplay = true
    }

    public func selectItem(withTitle title: String) {
        if let idx = items.firstIndex(of: title) {
            selectedIndex = idx
            needsDisplay = true
        }
    }

    public func selectItem(at index: Int) {
        if items.indices.contains(index) {
            selectedIndex = index
            needsDisplay = true
        }
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard !items.isEmpty else { return }
        isPressed = true
        needsDisplay = true

        let menu = NSMenu()
        for (idx, title) in items.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(menuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (idx == selectedIndex) ? .on : .off
            menu.addItem(item)
        }
        menu.minimumWidth = max(140, bounds.width)
        menu.popUp(positioning: menu.items[safe: selectedIndex], at: NSPoint(x: 0, y: 2), in: self)
        isPressed = false
        needsDisplay = true
    }

    @objc private func menuItemPicked(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard let title = items[safe: idx] else { return }
        selectedIndex = idx
        needsDisplay = true
        onSelect?(idx, title)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        let bg = isPressed ? theme.controlPressed : (isHovered ? theme.controlHover : theme.controlBg)
        bg.setFill()
        path.fill()

        theme.hairline.scalingAlpha(by: isHovered ? 1.0 : 0.8).setStroke()
        path.lineWidth = DesignTokens.strokeHairline
        path.stroke()

        let text = titleOfSelectedItem ?? "—"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontSmall(12),
            .foregroundColor: theme.inkPrimary,
        ]
        let textH = (text as NSString).size(withAttributes: attrs).height
        let textRect = NSRect(
            x: 10,
            y: floor((bounds.height - textH) / 2),
            width: max(20, bounds.width - 32),
            height: textH + 1
        )
        (text as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )

        if let base = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            let styled = base.withSymbolConfiguration(cfg) ?? base
            let s = styled.size
            let tinted = NSImage(size: s, flipped: false) { r in
                theme.inkSecondary.set()
                r.fill()
                styled.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
                return true
            }
            tinted.draw(in: NSRect(
                x: bounds.width - 10 - s.width,
                y: floor((bounds.height - s.height) / 2),
                width: s.width,
                height: s.height
            ))
        }
    }
}

/// Gotoo 16×16pt 圆角复选框（可选带右侧文案）。
@MainActor
public final class GotooCheckBox: NSControl {

    public var isChecked: Bool = false {
        didSet {
            if isChecked != oldValue {
                needsDisplay = true
            }
        }
    }
    public var title: String = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var titleFont: NSFont = DesignTokens.fontSmall(12) {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var onToggle: ((Bool) -> Void)?

    private var isHovered = false
    private var isPressed = false

    public convenience init(title: String = "", isChecked: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        self.init(frame: NSRect(x: 0, y: 0, width: 18, height: 20))
        self.title = title
        self.isChecked = isChecked
        self.onToggle = onToggle
        invalidateIntrinsicContentSize()
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var acceptsFirstResponder: Bool { true }

    public override var intrinsicContentSize: NSSize {
        if title.isEmpty {
            return NSSize(width: 18, height: 20)
        }
        let w = (title as NSString).size(withAttributes: [.font: titleFont]).width
        return NSSize(width: ceil(w) + 26, height: 20)
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside {
            toggleValue()
        } else {
            needsDisplay = true
        }
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && isEnabled {
            toggleValue()
            return
        }
        super.keyDown(with: event)
    }

    private func toggleValue() {
        isChecked.toggle()
        needsDisplay = true
        onToggle?(isChecked)
        if let action, let target {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let boxSize: CGFloat = 15
        let boxX: CGFloat = title.isEmpty ? floor((bounds.width - boxSize) / 2) : 1
        let boxY = floor((bounds.height - boxSize) / 2)
        let boxRect = NSRect(x: boxX, y: boxY, width: boxSize, height: boxSize)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 4.5, yRadius: 4.5)

        if isChecked {
            let fill: NSColor
            if !isEnabled {
                fill = theme.accent.withAlphaComponent(0.42)
            } else if isPressed {
                fill = theme.accent.withAlphaComponent(0.8)
            } else if isHovered {
                fill = theme.accent.withAlphaComponent(0.92)
            } else {
                fill = theme.accent
            }
            fill.setFill()
            boxPath.fill()

            if let base = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
                let styled = base.withSymbolConfiguration(cfg) ?? base
                let s = styled.size
                let tinted = NSImage(size: s, flipped: false) { r in
                    theme.accentForeground.set()
                    r.fill()
                    styled.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
                    return true
                }
                tinted.draw(in: NSRect(
                    x: boxRect.midX - s.width / 2,
                    y: boxRect.midY - s.height / 2,
                    width: s.width,
                    height: s.height
                ))
            }
        } else {
            let fill = isPressed ? theme.controlPressed : (isHovered ? theme.controlHover : theme.controlBg)
            fill.setFill()
            boxPath.fill()
            theme.hairline.scalingAlpha(by: isHovered ? 1.2 : 0.9).setStroke()
            boxPath.lineWidth = DesignTokens.strokeHairline
            boxPath.stroke()
        }

        if !title.isEmpty {
            let color = isEnabled ? theme.inkPrimary : theme.inkTertiary
            let attrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: color,
            ]
            let sz = (title as NSString).size(withAttributes: attrs)
            let textRect = NSRect(
                x: boxRect.maxX + 6,
                y: floor((bounds.height - sz.height) / 2),
                width: max(12, bounds.width - boxRect.maxX - 7),
                height: sz.height + 1
            )
            (title as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attrs
            )
        }
    }
}

/// Gotoo 轻量级语义状态胶囊（低透明度色底 + 细描边 + 微字号）。
@MainActor
public final class GotooStatusBadge: NSView {

    public private(set) var text: String = ""
    private var tint: NSColor = .systemBlue

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(text: String, tint: NSColor) {
        self.text = text
        self.tint = tint
        isHidden = text.isEmpty
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public override var intrinsicContentSize: NSSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: DesignTokens.fontMicro(10)]
        let w = (text as NSString).size(withAttributes: attrs).width
        return NSSize(width: max(36, ceil(w) + 14), height: 18)
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        tint.withAlphaComponent(theme.isDark ? 0.22 : 0.13).setFill()
        path.fill()
        tint.withAlphaComponent(theme.isDark ? 0.36 : 0.26).setStroke()
        path.lineWidth = 0.6
        path.stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMicro(10),
            .foregroundColor: tint,
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(
            at: NSPoint(x: floor((bounds.width - sz.width) / 2), y: floor((bounds.height - sz.height) / 2)),
            withAttributes: attrs
        )
    }
}

/// Gotoo 扁平无竖线分隔的表头单元格（对齐三层语义令牌）。
public final class GotooTableHeaderCell: NSTableHeaderCell {

    public override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let theme = AppState.shared.resolvedTheme
        let title = stringValue
        guard !title.isEmpty else { return }
        let isSorted = title.contains("↑") || title.contains("↓")
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMicro(11),
            .foregroundColor: isSorted ? theme.inkPrimary : theme.inkSecondary,
            .paragraphStyle: para,
        ]
        let sz = (title as NSString).size(withAttributes: attrs)
        let leftInset: CGFloat = cellFrame.minX < 1 ? DesignTokens.listPillInset + DesignTokens.listInnerPadding : 10
        let rightInset: CGFloat = 10
        let textRect = NSRect(
            x: cellFrame.minX + leftInset,
            y: cellFrame.minY + floor((cellFrame.height - sz.height) / 2),
            width: max(12, cellFrame.width - leftInset - rightInset),
            height: sz.height + 1
        )
        (title as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }
}

/// Gotoo 表头容器视图：单条底部 0.5pt 发丝线 + 透明/语义画布底，无列分隔竖线。
public final class GotooTableHeaderView: NSTableHeaderView {

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        theme.surfaceBackground.setFill()
        bounds.fill()

        if let tableView {
            for (idx, col) in tableView.tableColumns.enumerated() where !col.isHidden {
                let rect = headerRect(ofColumn: idx)
                if rect.intersects(dirtyRect) {
                    col.headerCell.draw(withFrame: rect, in: self)
                }
            }
        }

        theme.hairline.scalingAlpha(by: 0.72).setFill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }
}

/// 仅允许垂直滚动、彻底锁定横向 origin.x == 0 的 ClipView，防止侧栏或列表视图在触控板横向误触或列宽抖动时内部横向位移。
@MainActor
public final class VerticalOnlyClipView: NSClipView {

    public override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        rect.origin.x = 0
        return rect
    }
}

/// 轻量级悬停提示按钮：替代裸 `NSButton`，抑制原生滞后 toolTip 并联动 `GotooTooltipController` 浮现按钮名称。
@MainActor
public final class GotooHoverButton: NSButton {
    private var customTooltipText: String?

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: resolvedHoverTooltip, for: self)
        }
    }

    private var resolvedHoverTooltip: String? {
        let custom = customTooltipText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        GotooTooltipController.shared.schedule(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
    }

    public override func mouseExited(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        super.mouseExited(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        super.mouseDown(with: event)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }
}

public enum TooltipBeakEdge: Equatable, Sendable {
    case top
    case bottom
}

public struct TooltipPlacement: Equatable, Sendable {
    public let visualFrame: NSRect
    public let panelFrame: NSRect
    public let beakEdge: TooltipBeakEdge
    public let beakCenterXInPanel: CGFloat
}

/// Gotoo 全局轻量悬停浮层控制器：鼠标悬停按钮时无感浮现简洁按钮名称（不抢焦点、不穿透误触、自动防重）。
@MainActor
public final class GotooTooltipController {
    public static let shared = GotooTooltipController()

    static let shadowPadX: CGFloat = 12
    static let shadowPadTop: CGFloat = 8
    static let shadowPadBottom: CGFloat = 14
    static let beakWidth: CGFloat = 10
    static let beakHeight: CGFloat = 5
    static let pillHeight: CGFloat = 26
    static let pillCornerRadius: CGFloat = 8

    private let panel: NSPanel
    private let bubbleView = GotooTooltipBubbleView(frame: .zero)

    private weak var pendingOwner: NSView?
    private weak var currentOwner: NSView?
    private var pendingWork: DispatchWorkItem?
    private var lastDismissTime: CFAbsoluteTime = 0
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    public private(set) var isVisible: Bool = false
    public private(set) var currentDisplayedText: String?
    public private(set) var currentBeakEdge: TooltipBeakEdge?

    private init() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 50),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.contentView = bubbleView
        self.panel = p

        installDismissMonitors()
    }

    /// 剥离尾部快捷键注释（如 `后退 (⌘[)` -> `后退`、`快速查看 (Space)` -> `快速查看`），保留普通括号说明（如 `(≤ 8 MB)`）。
    public static func displayButtonName(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let openRange = trimmed.range(of: " (", options: .backwards),
           trimmed.hasSuffix(")") {
            let innerStart = openRange.upperBound
            let innerEnd = trimmed.index(before: trimmed.endIndex)
            let inner = String(trimmed[innerStart..<innerEnd])
            let shortcutHints = ["⌘", "⌥", "⌃", "⇧", "Space", "Esc", "Return", "Enter", "Tab", "⌫", "↑", "↓", "←", "→"]
            if shortcutHints.contains(where: { inner.contains($0) }) {
                return String(trimmed[..<openRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    public static func computedPanelFrame(
        panelSize: NSSize,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        gap: CGFloat = 6
    ) -> NSRect {
        let marginX: CGFloat = 8
        let marginY: CGFloat = 6
        let minX = visibleScreenFrame.minX + marginX
        let maxX = max(minX, visibleScreenFrame.maxX - panelSize.width - marginX)
        let x = min(maxX, max(minX, round(anchorScreenRect.midX - panelSize.width / 2)))

        var y = anchorScreenRect.minY - gap - panelSize.height
        if y < visibleScreenFrame.minY + marginY {
            y = anchorScreenRect.maxY + gap
        }
        let minY = visibleScreenFrame.minY + marginY
        let maxY = max(minY, visibleScreenFrame.maxY - panelSize.height - marginY)
        y = min(maxY, max(minY, round(y)))
        return NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
    }

    public static func computedPlacement(
        pillWidth: CGFloat,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        gap: CGFloat = 4
    ) -> TooltipPlacement {
        let visualSize = NSSize(width: pillWidth, height: pillHeight + beakHeight)
        let visualFrame = computedPanelFrame(
            panelSize: visualSize,
            anchorScreenRect: anchorScreenRect,
            visibleScreenFrame: visibleScreenFrame,
            gap: gap
        )
        let beakEdge: TooltipBeakEdge = (visualFrame.maxY <= anchorScreenRect.minY + 1) ? .top : .bottom
        let panelFrame = NSRect(
            x: visualFrame.minX - shadowPadX,
            y: visualFrame.minY - shadowPadBottom,
            width: visualFrame.width + shadowPadX * 2,
            height: visualFrame.height + shadowPadTop + shadowPadBottom
        )
        let rawBeakX = anchorScreenRect.midX - panelFrame.minX
        let minBeakX = shadowPadX + pillCornerRadius + beakWidth / 2 + 1
        let maxBeakX = max(minBeakX, shadowPadX + pillWidth - pillCornerRadius - beakWidth / 2 - 1)
        let clampedBeakX = min(maxBeakX, max(minBeakX, round(rawBeakX)))
        return TooltipPlacement(
            visualFrame: visualFrame,
            panelFrame: panelFrame,
            beakEdge: beakEdge,
            beakCenterXInPanel: clampedBeakX
        )
    }

    public func schedule(text: String?, for owner: NSView, anchorRect: NSRect) {
        let clean = Self.displayButtonName(from: text ?? "")
        guard !clean.isEmpty, owner.window != nil, !owner.isHiddenOrHasHiddenAncestor else {
            hide(for: owner)
            return
        }

        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = owner

        let now = CFAbsoluteTimeGetCurrent()
        let isWarmSwitch = isVisible || (now - lastDismissTime) < 0.35
        let delay: TimeInterval = isWarmSwitch ? 0.02 : 0.22

        let work = DispatchWorkItem { [weak self, weak owner] in
            guard let self, let owner else { return }
            guard self.pendingOwner === owner,
                  let win = owner.window,
                  win.isVisible,
                  !owner.isHiddenOrHasHiddenAncestor else {
                return
            }
            self.showImmediately(text: clean, for: owner, anchorRect: anchorRect)
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func showImmediately(text: String, for owner: NSView, anchorRect: NSRect) {
        let clean = Self.displayButtonName(from: text)
        guard !clean.isEmpty, let window = owner.window else {
            hide(for: owner)
            return
        }

        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = nil

        let pillWidth = bubbleView.measurePillWidth(for: clean)
        let rectInWindow = owner.convert(anchorRect, to: nil)
        let anchorScreenRect = window.convertToScreen(rectInWindow)
        let visibleFrame = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = Self.computedPlacement(
            pillWidth: pillWidth,
            anchorScreenRect: anchorScreenRect,
            visibleScreenFrame: visibleFrame
        )

        let wasVisible = isVisible
        currentOwner = owner
        currentDisplayedText = clean
        currentBeakEdge = placement.beakEdge
        isVisible = true

        bubbleView.configure(
            text: clean,
            pillWidth: pillWidth,
            beakEdge: placement.beakEdge,
            beakCenterX: placement.beakCenterXInPanel
        )
        bubbleView.frame = NSRect(origin: .zero, size: placement.panelFrame.size)

        if !wasVisible && AppState.shared.settings.motionSpeed != .off {
            var startFrame = placement.panelFrame
            startFrame.origin.y += (placement.beakEdge == .top ? 3 : -3)
            panel.alphaValue = 0
            panel.setFrame(startFrame, display: true)
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.13
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(placement.panelFrame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrame(placement.panelFrame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
        }
    }

    public func updateIfShowing(text: String?, for owner: NSView) {
        guard isVisible, currentOwner === owner else { return }
        let clean = Self.displayButtonName(from: text ?? "")
        guard !clean.isEmpty else {
            hide(for: owner)
            return
        }
        guard clean != currentDisplayedText else { return }
        showImmediately(text: clean, for: owner, anchorRect: owner.bounds)
    }

    public func hide(for owner: NSView) {
        if pendingOwner === owner {
            pendingWork?.cancel()
            pendingWork = nil
            pendingOwner = nil
        }
        if currentOwner === owner {
            hide(immediately: true)
        }
    }

    public func hide(immediately: Bool = true) {
        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = nil
        let hadVisible = isVisible
        currentOwner = nil
        currentDisplayedText = nil
        currentBeakEdge = nil
        if hadVisible {
            lastDismissTime = CFAbsoluteTimeGetCurrent()
            isVisible = false
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    private func installDismissMonitors() {
        let nc = NotificationCenter.default
        let winNames: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        for name in winNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let targetWin = note.object as? NSWindow
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let ownerWin = self.currentOwner?.window ?? self.pendingOwner?.window {
                        if targetWin == nil || targetWin === ownerWin {
                            self.hide(immediately: true)
                        }
                    }
                }
            }
            observers.append(obs)
        }

        let appObs = nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hide(immediately: true)
            }
        }
        observers.append(appObs)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            if let self, self.isVisible || self.pendingWork != nil {
                self.hide(immediately: true)
            }
            return event
        }
    }
}

@MainActor
private final class GotooTooltipBubbleView: NSView {
    private var text: String = ""
    private var pillWidth: CGFloat = 60
    private var beakEdge: TooltipBeakEdge = .top
    private var beakCenterX: CGFloat = 30

    private static let textFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func measurePillWidth(for text: String) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.textFont]
        let measured = (text as NSString).size(withAttributes: attrs).width
        return min(280, max(42, ceil(measured) + 22))
    }

    func configure(text: String, pillWidth: CGFloat, beakEdge: TooltipBeakEdge, beakCenterX: CGFloat) {
        self.text = text
        self.pillWidth = pillWidth
        self.beakEdge = beakEdge
        self.beakCenterX = beakCenterX
        needsDisplay = true
    }

    private func makeBubblePath(pillRect: NSRect) -> NSBezierPath {
        let r = GotooTooltipController.pillCornerRadius
        let hw = GotooTooltipController.beakWidth / 2
        let bh = GotooTooltipController.beakHeight
        let x0 = pillRect.minX
        let x1 = pillRect.maxX
        let y0 = pillRect.minY
        let y1 = pillRect.maxY
        let minBx = x0 + r + hw
        let maxBx = max(minBx, x1 - r - hw)
        let bx = min(maxBx, max(minBx, beakCenterX))

        let path = NSBezierPath()
        path.move(to: NSPoint(x: x0 + r, y: y0))

        if beakEdge == .bottom {
            path.line(to: NSPoint(x: bx - hw, y: y0))
            path.curve(
                to: NSPoint(x: bx, y: y0 - bh),
                controlPoint1: NSPoint(x: bx - hw * 0.45, y: y0),
                controlPoint2: NSPoint(x: bx - 1.6, y: y0 - bh)
            )
            path.curve(
                to: NSPoint(x: bx + hw, y: y0),
                controlPoint1: NSPoint(x: bx + 1.6, y: y0 - bh),
                controlPoint2: NSPoint(x: bx + hw * 0.45, y: y0)
            )
        }
        path.line(to: NSPoint(x: x1 - r, y: y0))
        path.appendArc(withCenter: NSPoint(x: x1 - r, y: y0 + r), radius: r, startAngle: 270, endAngle: 0)
        path.line(to: NSPoint(x: x1, y: y1 - r))
        path.appendArc(withCenter: NSPoint(x: x1 - r, y: y1 - r), radius: r, startAngle: 0, endAngle: 90)

        if beakEdge == .top {
            path.line(to: NSPoint(x: bx + hw, y: y1))
            path.curve(
                to: NSPoint(x: bx, y: y1 + bh),
                controlPoint1: NSPoint(x: bx + hw * 0.45, y: y1),
                controlPoint2: NSPoint(x: bx + 1.6, y: y1 + bh)
            )
            path.curve(
                to: NSPoint(x: bx - hw, y: y1),
                controlPoint1: NSPoint(x: bx - 1.6, y: y1 + bh),
                controlPoint2: NSPoint(x: bx - hw * 0.45, y: y1)
            )
        }
        path.line(to: NSPoint(x: x0 + r, y: y1))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y1 - r), radius: r, startAngle: 90, endAngle: 180)
        path.line(to: NSPoint(x: x0, y: y0 + r))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y0 + r), radius: r, startAngle: 180, endAngle: 270)
        path.close()
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        let isDark = theme.isDark
        let padX = GotooTooltipController.shadowPadX
        let padBottom = GotooTooltipController.shadowPadBottom
        let pillH = GotooTooltipController.pillHeight
        let pillY = padBottom + (beakEdge == .bottom ? GotooTooltipController.beakHeight : 0)
        let pillRect = NSRect(x: padX, y: pillY, width: pillWidth, height: pillH)
        let path = makeBubblePath(pillRect: pillRect)

        // 1. 环境大阴影（柔和扩散层）
        NSGraphicsContext.saveGraphicsState()
        let ambient = NSShadow()
        ambient.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.22)
        ambient.shadowBlurRadius = 11
        ambient.shadowOffset = NSSize(width: 0, height: -4)
        ambient.set()
        NSColor(calibratedWhite: 0.12, alpha: 1.0).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 2. 近距接触阴影（锚定感）
        NSGraphicsContext.saveGraphicsState()
        let contact = NSShadow()
        contact.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.34 : 0.14)
        contact.shadowBlurRadius = 2.5
        contact.shadowOffset = NSSize(width: 0, height: -1)
        contact.set()
        NSColor(calibratedWhite: 0.12, alpha: 1.0).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 3. 烟熏石墨纵向微渐变填充 + 4. 内侧高光细描边
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let topColor = isDark
            ? NSColor(calibratedRed: 0.23, green: 0.245, blue: 0.29, alpha: 0.97)
            : NSColor(calibratedRed: 0.16, green: 0.175, blue: 0.21, alpha: 0.96)
        let bottomColor = isDark
            ? NSColor(calibratedRed: 0.165, green: 0.18, blue: 0.215, alpha: 0.97)
            : NSColor(calibratedRed: 0.105, green: 0.115, blue: 0.145, alpha: 0.96)
        if let gradient = NSGradient(starting: bottomColor, ending: topColor) {
            gradient.draw(in: path.bounds, angle: 90)
        } else {
            topColor.setFill()
            path.fill()
        }
        NSColor.white.withAlphaComponent(isDark ? 0.16 : 0.13).setStroke()
        path.lineWidth = 1.4
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // 4b. 外侧 Crisp 发丝边框
        NSColor.black.withAlphaComponent(isDark ? 0.50 : 0.24).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        // 5. 光学居中精细文本排版
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.textFont,
            .foregroundColor: NSColor(calibratedWhite: 0.98, alpha: 1.0),
            .paragraphStyle: para,
        ]
        let availW = max(12, pillRect.width - 22)
        let ts = (text as NSString).size(withAttributes: attrs)
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let drawW = min(availW, ceil(ts.width) + 2)
        let drawX = round((pillRect.minX + (pillRect.width - drawW) / 2) * scale) / scale
        let drawY = round((pillRect.minY + (pillRect.height - ts.height) / 2) * scale) / scale
        (text as NSString).draw(
            with: NSRect(x: drawX, y: drawY, width: drawW, height: ts.height + 1),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }
}
