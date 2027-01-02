import AppKit
import CoreText
import Foundation
import QuartzCore
import os

// MARK: - 内置交互式终端画布（渲染 + 幽灵补全 + 键盘 + 中文 IME + 选区拷贝粘贴 + 文件拖入）

@MainActor
public final class TerminalCanvasView: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {

    public var buffer = TerminalScreenBuffer(cols: 80, rows: 24) {
        didSet {
            scrollOffset = 0
            clearSelection()
            resizeGridToFit()
            updateCursorLayer()
            needsDisplay = true
            scheduleAccessibilityValueChangedNotification()
        }
    }

    public var onSendBytes: ((String) -> Void)?
    public var onGridSizeChanged: ((Int, Int) -> Void)?
    public var onFontSizeDelta: ((CGFloat) -> Void)?
    public var onOpenExternalRequested: (() -> Void)?
    public var onRestartRequested: (() -> Void)?
    public var onEnterWhenExited: (() -> Void)?
    public var onHistorySearchRequested: (() -> Void)?
    public var onNewTabRequested: (() -> Void)?
    public var onCloseTabRequested: (() -> Void)?
    public var canCloseTabProvider: (() -> Bool)?
    public var activeShellPathProvider: (() -> String)?
    public var onKeyIntercept: ((NSEvent) -> Bool)?
    public var onPerformKeyEquivalent: ((NSEvent) -> Bool)?
    public var onConfirmMultilinePaste: ((Int) -> Bool)?
    public var onInputCommittedText: ((String) -> Void)?
    public var onInputControlEvent: ((TerminalInputControlEvent) -> Void)?

    public var ghostText: String = "" {
        didSet {
            if oldValue != ghostText, scrollOffset == 0 {
                invalidateCursorRow()
            }
        }
    }

    public var isSessionExited: Bool = false {
        didSet {
            updateCursorLayer()
            needsDisplay = true
        }
    }
    public var hasPendingUserInput: Bool = false

    public var fontSize: CGFloat = 12.0 {
        didSet {
            let clamped = min(20, max(10, fontSize))
            if clamped != fontSize {
                fontSize = clamped
                return
            }
            if oldValue != fontSize {
                recomputeMetrics()
                resizeGridToFit()
                updateCursorLayer()
                needsDisplay = true
            }
        }
    }

    public var fontFamilyName: String = "" {
        didSet {
            let trimmed = fontFamilyName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != fontFamilyName {
                fontFamilyName = trimmed
                return
            }
            if oldValue != fontFamilyName {
                recomputeMetrics()
                resizeGridToFit()
                updateCursorLayer()
                needsDisplay = true
            }
        }
    }

    public var currentRegularFont: NSFont { regularFont }

    private var regularFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var boldFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    private var isRegularFontMonospaced: Bool = true
    private var isBoldFontMonospaced: Bool = true
    private var cellWidth: CGFloat = 7.5
    private var cellHeight: CGFloat = 17.0
    private var fontAscent: CGFloat = 12.0
    private var glyphDrawOffsetY: CGFloat = 1.5

    private let insetX: CGFloat = 8
    private let insetY: CGFloat = 6

    private var scrollOffset: Int = 0 {
        didSet {
            if oldValue != scrollOffset {
                updateCursorLayer()
            }
        }
    }
    private var scrollRemainderY: CGFloat = 0

    private var selectionAnchor: TerminalPosition?
    private var selectionEnd: TerminalPosition?
    private var isDraggingSelection = false

    private var cursorBlinkOn = true
    nonisolated(unsafe) private var blinkTimer: Timer?
    private let cursorLayer = CALayer()
    private let cursorBarLayer = CALayer()
    private var colorPaletteCache: ColorPaletteCache?

    internal var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    internal var isCursorBlinkTimerActiveForTesting: Bool {
        blinkTimer != nil
    }

    internal var isCursorBlinkVisibleForTesting: Bool {
        cursorBlinkOn
    }

    private var lastAccessibilityValuePostTime: TimeInterval = 0
    nonisolated(unsafe) private var accessibilityNotifyTimer: Timer?

    private var markedTextStorage = NSMutableAttributedString()
    private var markedRangeValue = NSRange(location: NSNotFound, length: 0)
    private var selectedRangeValue = NSRange(location: 0, length: 0)

    // Internal test hooks (accessible via @testable import GotooCore)
    internal var drawInvocationCountForTesting: Int = 0
    internal var textRunDrawCountForTesting: Int = 0
    internal var onSetNeedsDisplayRectForTesting: ((NSRect) -> Void)?
    internal var cursorLayerForTesting: CALayer { cursorLayer }
    internal var isCursorBlinkOnForTesting: Bool { cursorBlinkOn }

    internal func stepBlinkForTesting() {
        cursorBlinkOn.toggle()
        updateCursorLayer()
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        configureCursorLayers()
        recomputeMetrics()
        updateCursorLayer()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        blinkTimer?.invalidate()
        accessibilityNotifyTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public static func focusExitHelpText(for shortcutDisplay: String) -> String {
        let trimmed = shortcutDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return GotooL10n.text(
                "terminal.focusExit.helpNoShortcut",
                defaultValue: "Use the Switch Active Pane shortcut to return focus to the active file pane (keeps terminal open)"
            )
        }
        return GotooL10n.format(
            "terminal.focusExit.helpWithShortcut",
            defaultValue: "Press %@ to return focus to the active file pane (keeps terminal open)",
            trimmed
        )
    }

    public override func accessibilityHelp() -> String? {
        if let explicit = super.accessibilityHelp(), !explicit.isEmpty {
            return explicit
        }
        let sc = AppState.shared.binding(for: .cyclePane).displayString
        return Self.focusExitHelpText(for: sc)
    }

    public override func setNeedsDisplay(_ invalidRect: NSRect) {
        onSetNeedsDisplayRectForTesting?(invalidRect)
        super.setNeedsDisplay(invalidRect)
    }

    public override func layout() {
        super.layout()
        updateCursorLayer()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateThemeCache()
        needsDisplay = true
    }

    public func invalidateThemeCache() {
        colorPaletteCache = nil
        updateCursorLayer()
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            startBlinkTimer()
            updateCursorLayer()
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            stopBlinkTimer()
            updateCursorLayer()
        }
        return ok
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyChange),
                name: NSWindow.didBecomeKeyNotification,
                object: win
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyChange),
                name: NSWindow.didResignKeyNotification,
                object: win
            )
            if win.firstResponder === self {
                startBlinkTimer()
            }
        } else {
            stopBlinkTimer()
        }
        updateCursorLayer()
    }

    @objc private func handleWindowKeyChange() {
        if isFocused {
            startBlinkTimer()
        } else {
            stopBlinkTimer()
        }
        updateCursorLayer()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeGridToFit()
        updateCursorLayer()
    }

    public func cursorScreenRect() -> NSRect {
        let cx = insetX + CGFloat(min(max(0, buffer.cols - 1), buffer.cursorCol)) * cellWidth
        let cy = insetY + CGFloat(min(max(0, buffer.rows - 1), buffer.cursorRow)) * cellHeight
        return NSRect(x: cx, y: cy, width: cellWidth, height: cellHeight)
    }

    private func rowRect(forVisualRow visualRow: Int) -> NSRect {
        let clamped = max(0, min(max(0, buffer.rows - 1), visualRow))
        let y = insetY + CGFloat(clamped) * cellHeight
        return NSRect(x: 0, y: y, width: bounds.width, height: cellHeight)
    }

    private func invalidateCursorRow() {
        setNeedsDisplay(rowRect(forVisualRow: buffer.cursorRow))
    }

    private func invalidateVisualRows(_ rows: IndexSet) {
        guard !rows.isEmpty else { return }
        let maxRow = max(0, buffer.rows - 1)
        for range in rows.rangeView {
            let startRow = max(0, min(maxRow, range.lowerBound))
            let endRow = max(startRow, min(maxRow, range.upperBound - 1))
            let y = insetY + CGFloat(startRow) * cellHeight
            let height = CGFloat(endRow - startRow + 1) * cellHeight
            setNeedsDisplay(NSRect(x: 0, y: y, width: bounds.width, height: height))
        }
    }

    public func feedOutput(_ data: Data) {
        let wasAtBottom = (scrollOffset == 0)
        let prevCursorRow = buffer.cursorRow
        let hadGhost = !ghostText.isEmpty
        let hadMarked = hasMarkedText()
        buffer.feed(data)
        let dirty = buffer.consumeDirtyState()

        if wasAtBottom {
            scrollOffset = 0
        } else {
            scrollOffset = min(scrollOffset, maxScrollOffset)
        }
        if scrollOffset != 0 || !wasAtBottom || dirty.fullRedraw || dirty.rows.count >= buffer.rows {
            needsDisplay = true
        } else {
            var rowsToInvalidate = dirty.rows
            if (hadGhost || hadMarked) && buffer.cursorRow != prevCursorRow {
                rowsToInvalidate.insert(prevCursorRow)
                rowsToInvalidate.insert(buffer.cursorRow)
            }
            invalidateVisualRows(rowsToInvalidate)
        }
        updateCursorLayer()
        scheduleAccessibilityValueChangedNotification()
    }

    public func clearTerminal() {
        buffer.clearScreenAndScrollback()
        _ = buffer.consumeDirtyState()
        scrollOffset = 0
        clearSelection()
        hasPendingUserInput = false
        ghostText = ""
        updateCursorLayer()
        needsDisplay = true
        scheduleAccessibilityValueChangedNotification()
    }

    public func scrollToBottom() {
        if scrollOffset != 0 {
            scrollOffset = 0
            needsDisplay = true
        }
    }

    public func resizeGridToFit() {
        guard bounds.width > 40 && bounds.height > 40 else { return }
        let availW = max(80, bounds.width - insetX * 2)
        let availH = max(50, bounds.height - insetY * 2)
        let newCols = max(10, Int(floor(availW / cellWidth)))
        let newRows = max(4, Int(floor(availH / cellHeight)))
        if newCols != buffer.cols || newRows != buffer.rows {
            buffer.resize(cols: newCols, rows: newRows)
            _ = buffer.consumeDirtyState()
            scrollOffset = min(scrollOffset, maxScrollOffset)
            onGridSizeChanged?(newCols, newRows)
            updateCursorLayer()
            needsDisplay = true
        }
    }

    private var maxScrollOffset: Int {
        if buffer.usingAlternateScreen { return 0 }
        return max(0, buffer.totalLineCount - buffer.rows)
    }

    private var isFocused: Bool {
        window?.isKeyWindow == true && window?.firstResponder === self
    }

    private func configureCursorLayers() {
        let noActions: [String: any CAAction] = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "hidden": NSNull(),
            "opacity": NSNull(),
            "backgroundColor": NSNull(),
            "borderColor": NSNull(),
            "borderWidth": NSNull(),
            "cornerRadius": NSNull(),
            "contentsScale": NSNull(),
        ]
        cursorLayer.actions = noActions
        cursorLayer.zPosition = 100
        cursorLayer.cornerRadius = DesignTokens.radiusMicro / 2
        cursorBarLayer.actions = noActions
        cursorLayer.addSublayer(cursorBarLayer)
        ensureCursorLayerAttached()
    }

    private func ensureCursorLayerAttached() {
        guard let rootLayer = self.layer else { return }
        if cursorLayer.superlayer !== rootLayer {
            rootLayer.addSublayer(cursorLayer)
        }
    }

    private func updateCursorLayer() {
        ensureCursorLayerAttached()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let shouldShow = (scrollOffset == 0 && buffer.cursorVisible && !isSessionExited)
        guard shouldShow else {
            cursorLayer.isHidden = true
            return
        }

        let theme = AppState.shared.resolvedTheme
        let baseRect = cursorScreenRect()
        let cursorRect = NSRect(
            x: baseRect.minX,
            y: baseRect.minY + 1,
            width: max(2, baseRect.width),
            height: max(10, baseRect.height - 2)
        )
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        cursorLayer.contentsScale = scale
        cursorBarLayer.contentsScale = scale
        cursorLayer.frame = cursorRect
        cursorLayer.cornerRadius = DesignTokens.radiusMicro / 2

        if isFocused {
            cursorLayer.isHidden = !cursorBlinkOn
            cursorLayer.backgroundColor = theme.accent.withAlphaComponent(0.38).cgColor
            cursorLayer.borderWidth = 0
            cursorLayer.borderColor = nil
            cursorBarLayer.isHidden = false
            cursorBarLayer.frame = CGRect(x: 0, y: 0, width: 2, height: cursorRect.height)
            cursorBarLayer.backgroundColor = theme.accent.cgColor
        } else {
            cursorLayer.isHidden = false
            cursorLayer.backgroundColor = NSColor.clear.cgColor
            cursorLayer.borderWidth = 1
            cursorLayer.borderColor = theme.accent.withAlphaComponent(0.65).cgColor
            cursorBarLayer.isHidden = true
        }
    }

    public var shouldBlinkCursor: Bool {
        !reduceMotionProvider()
            && AppState.shared.settings.motionSpeed != .off
            && AppState.shared.settings.embeddedTerminalCursorBlink
    }

    public func syncCursorBlinkState() {
        guard shouldBlinkCursor else {
            stopBlinkTimer()
            return
        }
        if window != nil && window?.firstResponder === self {
            if blinkTimer == nil {
                startBlinkTimer()
            }
        } else {
            stopBlinkTimer()
        }
    }

    private func startBlinkTimer() {
        guard shouldBlinkCursor else {
            stopBlinkTimer()
            return
        }
        blinkTimer?.invalidate()
        cursorBlinkOn = true
        updateCursorLayer()
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.58, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.shouldBlinkCursor else {
                    self.stopBlinkTimer()
                    return
                }
                guard self.isFocused else { return }
                self.cursorBlinkOn.toggle()
                self.updateCursorLayer()
            }
        }
    }

    private func stopBlinkTimer() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        cursorBlinkOn = true
        updateCursorLayer()
    }

    private func resetBlink() {
        guard shouldBlinkCursor else {
            stopBlinkTimer()
            return
        }
        cursorBlinkOn = true
        if isFocused {
            startBlinkTimer()
        } else {
            updateCursorLayer()
        }
    }

    private func recomputeMetrics() {
        regularFont = SystemFontCatalog.resolveFont(
            familyName: fontFamilyName,
            size: fontSize,
            weight: .regular,
            monospacedFallback: true
        )
        boldFont = SystemFontCatalog.resolveFont(
            familyName: fontFamilyName,
            size: fontSize,
            weight: .semibold,
            monospacedFallback: true
        )
        let isMono = regularFont.isFixedPitch || regularFont.fontDescriptor.symbolicTraits.contains(.monoSpace)
        let sampleChar = isMono ? "M" : "0"
        let attrStr = NSAttributedString(string: sampleChar, attributes: [.font: regularFont])
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        cellWidth = max(5.5, CGFloat(width))
        let lineHeight = ceil(ascent + descent + leading)
        cellHeight = max(12.0, lineHeight + 3)
        fontAscent = ceil(ascent)
        glyphDrawOffsetY = max(1.0, floor((cellHeight - lineHeight) / 2.0))

        isRegularFontMonospaced = isMono
        let boldIsMono = boldFont.isFixedPitch || boldFont.fontDescriptor.symbolicTraits.contains(.monoSpace)
        if boldIsMono {
            let boldSample = NSAttributedString(string: "M", attributes: [.font: boldFont])
            let boldLine = CTLineCreateWithAttributedString(boldSample)
            let boldWidth = CGFloat(CTLineGetTypographicBounds(boldLine, nil, nil, nil))
            isBoldFontMonospaced = abs(boldWidth - cellWidth) < 0.05
        } else {
            isBoldFontMonospaced = false
        }
    }

    // MARK: - 颜色解析与主题色板缓存

    private struct ThemeCacheKey: Equatable {
        let preset: ThemePreset
        let isDark: Bool
        let isIncreasedContrast: Bool
    }

    @MainActor
    private final class ColorPaletteCache {
        let key: ThemeCacheKey
        let defaultForeground: NSColor
        let defaultBackground: NSColor
        let defaultForegroundDim: NSColor
        let defaultBackgroundDim: NSColor
        let selectionFill: NSColor
        let ghostForeground: NSColor
        let surfaceRaised: NSColor
        let scrollIndicatorFill: NSColor
        let ansi16: [NSColor]
        let ansi16Dim: [NSColor]
        let palette256: [NSColor]
        let palette256Dim: [NSColor]
        private var rgbCache: [UInt32: NSColor] = [:]
        private var rgbDimCache: [UInt32: NSColor] = [:]

        init(theme: ResolvedTheme) {
            self.key = ThemeCacheKey(
                preset: theme.preset,
                isDark: theme.isDark,
                isIncreasedContrast: theme.isIncreasedContrast
            )
            self.defaultForeground = theme.inkPrimary
            self.defaultBackground = theme.surfaceBackground
            self.defaultForegroundDim = theme.inkPrimary.withAlphaComponent(0.62)
            self.defaultBackgroundDim = theme.surfaceBackground.withAlphaComponent(0.62)
            self.selectionFill = theme.accent.withAlphaComponent(theme.isDark ? 0.34 : 0.24)
            self.ghostForeground = theme.inkTertiary.withAlphaComponent(theme.isDark ? 0.55 : 0.62)
            self.surfaceRaised = theme.surfaceRaised
            self.scrollIndicatorFill = theme.inkTertiary.withAlphaComponent(0.45)

            var a16: [NSColor] = []
            var a16Dim: [NSColor] = []
            a16.reserveCapacity(16)
            a16Dim.reserveCapacity(16)
            for idx in 0..<16 {
                let c = TerminalCanvasView.ansiColor(index: UInt8(idx), isDark: theme.isDark)
                a16.append(c)
                a16Dim.append(c.withAlphaComponent(0.62))
            }
            self.ansi16 = a16
            self.ansi16Dim = a16Dim

            var p256: [NSColor] = []
            var p256Dim: [NSColor] = []
            p256.reserveCapacity(256)
            p256Dim.reserveCapacity(256)
            for idx in 0..<256 {
                let c: NSColor
                if idx < 16 {
                    c = a16[idx]
                } else if idx < 232 {
                    let cube = idx - 16
                    let r = cube / 36
                    let g = (cube % 36) / 6
                    let b = cube % 6
                    let level: (Int) -> CGFloat = { $0 == 0 ? 0 : CGFloat(55 + $0 * 40) / 255.0 }
                    c = NSColor(srgbRed: level(r), green: level(g), blue: level(b), alpha: 1)
                } else {
                    let gray = CGFloat(8 + (idx - 232) * 10) / 255.0
                    c = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
                }
                p256.append(c)
                p256Dim.append(idx < 16 ? a16Dim[idx] : c.withAlphaComponent(0.62))
            }
            self.palette256 = p256
            self.palette256Dim = p256Dim
        }

        func resolve(_ color: TerminalColor, dim: Bool = false) -> NSColor {
            switch color {
            case .defaultForeground:
                return dim ? defaultForegroundDim : defaultForeground
            case .defaultBackground:
                return dim ? defaultBackgroundDim : defaultBackground
            case .ansi(let idx):
                let i = Int(idx) & 15
                return dim ? ansi16Dim[i] : ansi16[i]
            case .palette256(let idx):
                let i = Int(idx)
                return dim ? palette256Dim[i] : palette256[i]
            case .rgb(let r, let g, let b):
                let packed = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                if dim {
                    if let cached = rgbDimCache[packed] { return cached }
                    let base = resolveRGB(packed: packed, r: r, g: g, b: b)
                    let dimmed = base.withAlphaComponent(0.62)
                    if rgbDimCache.count >= 512 { rgbDimCache.removeAll(keepingCapacity: true) }
                    rgbDimCache[packed] = dimmed
                    return dimmed
                }
                return resolveRGB(packed: packed, r: r, g: g, b: b)
            }
        }

        private func resolveRGB(packed: UInt32, r: UInt8, g: UInt8, b: UInt8) -> NSColor {
            if let cached = rgbCache[packed] { return cached }
            let color = NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1)
            if rgbCache.count >= 512 { rgbCache.removeAll(keepingCapacity: true) }
            rgbCache[packed] = color
            return color
        }
    }

    private struct TextRunStyle: Equatable {
        let fg: TerminalColor
        let bold: Bool
        let dim: Bool
        let italic: Bool
        let underline: Bool
        let strikethrough: Bool
    }

    private func activeColorPalette(for theme: ResolvedTheme) -> ColorPaletteCache {
        let key = ThemeCacheKey(
            preset: theme.preset,
            isDark: theme.isDark,
            isIncreasedContrast: theme.isIncreasedContrast
        )
        if let cached = colorPaletteCache, cached.key == key {
            return cached
        }
        let rebuilt = ColorPaletteCache(theme: theme)
        colorPaletteCache = rebuilt
        return rebuilt
    }

    private static func ansiColor(index: UInt8, isDark: Bool) -> NSColor {
        let darkPalette: [UInt32] = [
            0x2E3440, 0xF85149, 0x3FB950, 0xD29922, 0x58A6FF, 0xBC8CFF, 0x39C5CF, 0xD0D7DE,
            0x6E7681, 0xFF7B72, 0x56D364, 0xE3B341, 0x79C0FF, 0xD2A8FF, 0x56D4DD, 0xF0F6FC,
        ]
        let lightPalette: [UInt32] = [
            0x24292F, 0xCF222E, 0x1A7F37, 0x9A6700, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
            0x57606A, 0xA40E26, 0x116329, 0x7D4E00, 0x0550AE, 0x6639BA, 0x136067, 0x1F2328,
        ]
        let pal = isDark ? darkPalette : lightPalette
        let hex = pal[Int(index) % pal.count]
        return NSColor(hex: hex)
    }

    private func canBatchFont(bold: Bool) -> Bool {
        bold ? isBoldFontMonospaced : isRegularFontMonospaced
    }

    private func canBatchASCII(_ ch: Character, bold: Bool) -> Bool {
        guard canBatchFont(bold: bold), ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        return scalar.value >= 0x20 && scalar.value <= 0x7E
    }

    private func drawCoreTextRun(
        _ text: String,
        at x: CGFloat,
        baselineY: CGFloat,
        font: NSFont,
        color: NSColor,
        italic: Bool,
        in cgContext: CGContext
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        cgContext.textMatrix =
            italic
            ? CGAffineTransform(a: 1.0, b: 0.0, c: 0.18, d: -1.0, tx: 0.0, ty: 0.0)
            : CGAffineTransform(a: 1.0, b: 0.0, c: 0.0, d: -1.0, tx: 0.0, ty: 0.0)
        cgContext.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, cgContext)
        textRunDrawCountForTesting += 1
    }

    // MARK: - 绘制

    public override func draw(_ dirtyRect: NSRect) {
        drawInvocationCountForTesting += 1

        let theme = AppState.shared.resolvedTheme
        let palette = activeColorPalette(for: theme)
        palette.defaultBackground.setFill()
        dirtyRect.fill()

        guard let cgContext = NSGraphicsContext.current?.cgContext else { return }

        let totalLines = buffer.totalLineCount
        let startLine = max(0, totalLines - buffer.rows - scrollOffset)
        let selRange = normalizedSelectionRange()

        let minVisualRow = max(0, Int(floor((dirtyRect.minY - insetY) / cellHeight)))
        let maxVisualRow = min(buffer.rows - 1, Int(ceil((dirtyRect.maxY - insetY) / cellHeight)) - 1)

        // 1. 仅绘制与 dirtyRect 相交的可见行：合并背景块、选区块，并按样式批处理 CoreText 文本
        if minVisualRow <= maxVisualRow {
            cgContext.saveGState()
            for visualRow in minVisualRow...maxVisualRow {
                let lineIdx = startLine + visualRow
                guard lineIdx < totalLines else { continue }
                let rowCells = buffer.rowCells(atCombinedIndex: lineIdx)
                let colCount = min(buffer.cols, rowCells.count)
                guard colCount > 0 else { continue }

                let y = insetY + CGFloat(visualRow) * cellHeight
                let baselineY = y + glyphDrawOffsetY + fontAscent

                // 1a. 合并相邻的非默认背景单元格为单个 NSRect 填充
                var bgRunStart = -1
                var bgRunColor: TerminalColor?
                for col in 0..<colCount {
                    let cell = rowCells[col]
                    let hasNonDefaultBG = cell.inverse || cell.bg != .defaultBackground
                    let effectiveBG: TerminalColor? = hasNonDefaultBG ? (cell.inverse ? cell.fg : cell.bg) : nil

                    if effectiveBG != bgRunColor {
                        if let colorKey = bgRunColor, bgRunStart >= 0 {
                            let rx = insetX + CGFloat(bgRunStart) * cellWidth
                            let rEndX = insetX + CGFloat(col - 1) * cellWidth + ceil(cellWidth)
                            palette.resolve(colorKey).setFill()
                            NSRect(x: rx, y: y, width: rEndX - rx, height: cellHeight).fill()
                        }
                        bgRunColor = effectiveBG
                        bgRunStart = (effectiveBG != nil) ? col : -1
                    }
                }
                if let colorKey = bgRunColor, bgRunStart >= 0 {
                    let rx = insetX + CGFloat(bgRunStart) * cellWidth
                    let rEndX = insetX + CGFloat(colCount - 1) * cellWidth + ceil(cellWidth)
                    palette.resolve(colorKey).setFill()
                    NSRect(x: rx, y: y, width: rEndX - rx, height: cellHeight).fill()
                }

                // 1b. 单行选区高亮（单次 NSRect 填充）
                if let sel = selRange, lineIdx >= sel.start.row && lineIdx <= sel.end.row {
                    let selStart = (lineIdx == sel.start.row) ? max(0, sel.start.col) : 0
                    let selEnd = (lineIdx == sel.end.row) ? min(colCount - 1, sel.end.col) : (colCount - 1)
                    if selStart <= selEnd {
                        let sx = insetX + CGFloat(selStart) * cellWidth
                        let sEndX = insetX + CGFloat(selEnd) * cellWidth + ceil(cellWidth)
                        palette.selectionFill.setFill()
                        NSRect(x: sx, y: y, width: sEndX - sx, height: cellHeight).fill()
                    }
                }

                // 1c. 同样式连续单宽文本 run 批处理绘制 + 宽字符/非 ASCII 精确定位绘制
                var runStartCol = -1
                var runEndCol = -1
                var runStyle: TextRunStyle?
                var runText = ""
                var runHasNonSpace = false
                var runTrailingSpaces = 0

                func flushTextRun() {
                    guard let style = runStyle, runStartCol >= 0, runEndCol > runStartCol else {
                        runStartCol = -1
                        runEndCol = -1
                        runStyle = nil
                        runText.removeAll(keepingCapacity: true)
                        runHasNonSpace = false
                        runTrailingSpaces = 0
                        return
                    }
                    let fgColor = palette.resolve(style.fg, dim: style.dim)
                    let runX = insetX + CGFloat(runStartCol) * cellWidth

                    if runHasNonSpace {
                        if runTrailingSpaces > 0 {
                            runText.removeLast(runTrailingSpaces)
                        }
                        if !runText.isEmpty {
                            drawCoreTextRun(
                                runText,
                                at: runX,
                                baselineY: baselineY,
                                font: style.bold ? boldFont : regularFont,
                                color: fgColor,
                                italic: style.italic,
                                in: cgContext
                            )
                        }
                    }

                    if style.underline || style.strikethrough {
                        let spanWidth = CGFloat(runEndCol - runStartCol) * cellWidth
                        fgColor.setFill()
                        if style.underline {
                            NSRect(x: runX, y: y + fontAscent + 3, width: spanWidth, height: 1).fill()
                        }
                        if style.strikethrough {
                            NSRect(x: runX, y: y + cellHeight * 0.52, width: spanWidth, height: 1).fill()
                        }
                    }

                    runStartCol = -1
                    runEndCol = -1
                    runStyle = nil
                    runText.removeAll(keepingCapacity: true)
                    runHasNonSpace = false
                    runTrailingSpaces = 0
                }

                for col in 0..<colCount {
                    let cell = rowCells[col]
                    if cell.isWideContinuation { continue }

                    let isWide = (col + 1 < rowCells.count && rowCells[col + 1].isWideContinuation)
                    let effectiveFG: TerminalColor = cell.inverse ? cell.bg : cell.fg
                    let style = TextRunStyle(
                        fg: effectiveFG,
                        bold: cell.bold,
                        dim: cell.dim,
                        italic: cell.italic,
                        underline: cell.underline,
                        strikethrough: cell.strikethrough
                    )
                    let isPlainSpace = (cell.character == " " && !style.underline && !style.strikethrough)

                    if isPlainSpace {
                        if runStyle == style && runEndCol == col && runTrailingSpaces < 2 && canBatchFont(bold: style.bold) {
                            runText.append(" ")
                            runEndCol = col + 1
                            runTrailingSpaces += 1
                        } else {
                            flushTextRun()
                        }
                        continue
                    }

                    if !isWide && canBatchASCII(cell.character, bold: style.bold) {
                        if runStyle != style || runEndCol != col {
                            flushTextRun()
                            runStartCol = col
                            runStyle = style
                        }
                        runEndCol = col + 1
                        if cell.character == " " {
                            runText.append(" ")
                            runTrailingSpaces += 1
                        } else {
                            runText.append(cell.character)
                            runHasNonSpace = true
                            runTrailingSpaces = 0
                        }
                    } else {
                        flushTextRun()
                        let x = insetX + CGFloat(col) * cellWidth
                        let fgColor = palette.resolve(style.fg, dim: style.dim)
                        if cell.character != " " {
                            drawCoreTextRun(
                                String(cell.character),
                                at: x,
                                baselineY: baselineY,
                                font: style.bold ? boldFont : regularFont,
                                color: fgColor,
                                italic: style.italic,
                                in: cgContext
                            )
                        }
                        if style.underline || style.strikethrough {
                            let spanWidth = isWide ? cellWidth * 2 : cellWidth
                            fgColor.setFill()
                            if style.underline {
                                NSRect(x: x, y: y + fontAscent + 3, width: spanWidth, height: 1).fill()
                            }
                            if style.strikethrough {
                                NSRect(x: x, y: y + cellHeight * 0.52, width: spanWidth, height: 1).fill()
                            }
                        }
                    }
                }
                flushTextRun()
            }
            cgContext.restoreGState()
        }

        // 2. 绘制行内幽灵自动补全（仅在无全屏交互、无选区、无 IME 组合输入且光标行与 dirtyRect 相交时展示）
        let cursorVisualRow = min(max(0, buffer.rows - 1), buffer.cursorRow)
        if scrollOffset == 0 && !hasMarkedText() && !buffer.usingAlternateScreen && !isSessionExited && !ghostText.isEmpty && cursorVisualRow >= minVisualRow
            && cursorVisualRow <= maxVisualRow
        {
            let ghostColor = palette.ghostForeground
            var col = buffer.cursorCol
            let rowY = insetY + CGFloat(cursorVisualRow) * cellHeight
            let baselineY = rowY + glyphDrawOffsetY + fontAscent

            cgContext.saveGState()
            var ghostRunStart = -1
            var ghostRunText = ""
            var ghostTrailingSpaces = 0

            func flushGhostRun() {
                if ghostTrailingSpaces > 0 {
                    ghostRunText.removeLast(ghostTrailingSpaces)
                }
                if ghostRunStart >= 0 && !ghostRunText.isEmpty {
                    let gx = insetX + CGFloat(ghostRunStart) * cellWidth
                    drawCoreTextRun(
                        ghostRunText,
                        at: gx,
                        baselineY: baselineY,
                        font: regularFont,
                        color: ghostColor,
                        italic: false,
                        in: cgContext
                    )
                }
                ghostRunStart = -1
                ghostRunText.removeAll(keepingCapacity: true)
                ghostTrailingSpaces = 0
            }

            for ch in ghostText {
                let scalarWidth = ch.unicodeScalars.first.map { TerminalScreenBuffer.displayWidth(of: $0) } ?? 1
                let stepCols = max(1, scalarWidth)
                guard col + stepCols <= buffer.cols else { break }

                if stepCols == 1 && canBatchASCII(ch, bold: false) {
                    if ch == " " {
                        if ghostRunStart >= 0 && ghostTrailingSpaces < 2 {
                            ghostRunText.append(" ")
                            ghostTrailingSpaces += 1
                        } else {
                            flushGhostRun()
                        }
                    } else {
                        if ghostRunStart < 0 {
                            ghostRunStart = col
                        }
                        ghostRunText.append(ch)
                        ghostTrailingSpaces = 0
                    }
                } else {
                    flushGhostRun()
                    if ch != " " {
                        let gx = insetX + CGFloat(col) * cellWidth
                        drawCoreTextRun(
                            String(ch),
                            at: gx,
                            baselineY: baselineY,
                            font: regularFont,
                            color: ghostColor,
                            italic: false,
                            in: cgContext
                        )
                    }
                }
                col += stepCols
            }
            flushGhostRun()
            cgContext.restoreGState()
        }

        // 3. 绘制输入法组合候选文本（IME markedText）
        if hasMarkedText(), scrollOffset == 0,
            cursorVisualRow >= minVisualRow && cursorVisualRow <= maxVisualRow
        {
            let cx = insetX + CGFloat(buffer.cursorCol) * cellWidth
            let cy = insetY + CGFloat(buffer.cursorRow) * cellHeight
            let text = markedTextStorage.string as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: regularFont,
                .foregroundColor: palette.defaultForeground,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
            let size = text.size(withAttributes: attrs)
            let box = NSRect(x: cx, y: cy, width: max(cellWidth, size.width + 4), height: cellHeight)
            palette.surfaceRaised.setFill()
            box.fill()
            text.draw(at: NSPoint(x: cx + 2, y: cy + glyphDrawOffsetY), withAttributes: attrs)
        }

        // 4. 历史回看指示条（光标由独立 CALayer 负责，不触发视图重绘）
        if scrollOffset > 0 && maxScrollOffset > 0 {
            let trackH = max(20, bounds.height - 12)
            let thumbH = max(24, trackH * CGFloat(buffer.rows) / CGFloat(max(1, totalLines)))
            let ratio = 1.0 - CGFloat(scrollOffset) / CGFloat(maxScrollOffset)
            let thumbY = 6 + (trackH - thumbH) * ratio
            let thumbRect = NSRect(x: bounds.width - 5, y: thumbY, width: 3, height: thumbH)
            if thumbRect.intersects(dirtyRect) {
                palette.scrollIndicatorFill.setFill()
                NSBezierPath(roundedRect: thumbRect, xRadius: thumbRect.width / 2, yRadius: thumbRect.width / 2).fill()
            }
        }
    }

    // MARK: - 选区与鼠标滚轮

    private func clearSelection() {
        selectionAnchor = nil
        selectionEnd = nil
    }

    private func normalizedSelectionRange() -> (start: TerminalPosition, end: TerminalPosition)? {
        guard let a = selectionAnchor, let b = selectionEnd, a != b else { return nil }
        return a <= b ? (a, b) : (b, a)
    }

    private func position(at point: NSPoint) -> TerminalPosition {
        let total = max(1, buffer.totalLineCount)
        let startLine = max(0, total - buffer.rows - scrollOffset)
        let visualRow = max(0, min(buffer.rows - 1, Int(floor((point.y - insetY) / cellHeight))))
        let lineIdx = max(0, min(total - 1, startLine + visualRow))
        let col = max(0, min(buffer.cols - 1, Int(floor((point.x - insetX) / cellWidth))))
        return TerminalPosition(row: lineIdx, col: col)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let pos = position(at: pt)

        if event.clickCount == 2 {
            let rowCells = buffer.rowCells(atCombinedIndex: pos.row)
            if pos.col < rowCells.count {
                var s = pos.col
                var e = pos.col
                let isWordChar: (Character) -> Bool = { $0 != " " && $0 != "\t" }
                if isWordChar(rowCells[pos.col].character) {
                    while s > 0 && isWordChar(rowCells[s - 1].character) { s -= 1 }
                    while e + 1 < rowCells.count && isWordChar(rowCells[e + 1].character) { e += 1 }
                    selectionAnchor = TerminalPosition(row: pos.row, col: s)
                    selectionEnd = TerminalPosition(row: pos.row, col: e)
                    isDraggingSelection = false
                    needsDisplay = true
                    return
                }
            }
        } else if event.clickCount >= 3 {
            selectionAnchor = TerminalPosition(row: pos.row, col: 0)
            selectionEnd = TerminalPosition(row: pos.row, col: max(0, buffer.cols - 1))
            isDraggingSelection = false
            needsDisplay = true
            return
        }

        selectionAnchor = pos
        selectionEnd = pos
        isDraggingSelection = true
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDraggingSelection else { return }
        let pt = convert(event.locationInWindow, from: nil)
        selectionEnd = position(at: pt)
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        isDraggingSelection = false
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !buffer.usingAlternateScreen else { return }
        scrollRemainderY += event.scrollingDeltaY
        let stepThreshold: CGFloat = event.hasPreciseScrollingDeltas ? max(8, cellHeight * 0.65) : 1.0
        let steps = Int(scrollRemainderY / stepThreshold)
        if steps != 0 {
            scrollRemainderY -= CGFloat(steps) * stepThreshold
            let next = max(0, min(maxScrollOffset, scrollOffset + steps))
            if next != scrollOffset {
                scrollOffset = next
                needsDisplay = true
            }
        }
        if event.phase == .ended || event.momentumPhase == .ended {
            scrollRemainderY = 0
        }
    }

    // MARK: - 剪切板 & 菜单动作

    public var hasSelection: Bool {
        normalizedSelectionRange() != nil
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) {
            return normalizedSelectionRange() != nil
        }
        if menuItem.action == #selector(paste(_:)) {
            return NSPasteboard.general.string(forType: .string)?.isEmpty == false
        }
        if menuItem.action == #selector(menuCloseTab) {
            return canCloseTabProvider?() ?? true
        }
        return true
    }

    @objc public func copy(_ sender: Any?) {
        guard let range = normalizedSelectionRange() else { return }
        let text = buffer.text(from: range.start, to: range.end)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc public func paste(_ sender: Any?) {
        guard let raw = NSPasteboard.general.string(forType: .string), !raw.isEmpty else { return }
        sendPastedString(raw)
    }

    @objc public override func selectAll(_ sender: Any?) {
        let total = buffer.totalLineCount
        guard total > 0 else { return }
        selectionAnchor = TerminalPosition(row: 0, col: 0)
        selectionEnd = TerminalPosition(row: total - 1, col: max(0, buffer.cols - 1))
        needsDisplay = true
    }

    @objc private func menuClearTerminal() {
        clearTerminal()
    }

    @objc private func menuSearchHistory() {
        onHistorySearchRequested?()
    }

    @objc private func menuOpenExternal() {
        onOpenExternalRequested?()
    }

    @objc private func menuRestartSession() {
        onRestartRequested?()
    }

    @objc private func menuNewTab() {
        onNewTabRequested?()
    }

    @objc private func menuCloseTab() {
        onCloseTabRequested?()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copyItem = NSMenuItem(
            title: GotooL10n.text("common.copy", defaultValue: "Copy"),
            action: #selector(copy(_:)),
            keyEquivalent: "c"
        )
        copyItem.target = self
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(
            title: GotooL10n.text("common.paste", defaultValue: "Paste"),
            action: #selector(paste(_:)),
            keyEquivalent: "v"
        )
        pasteItem.target = self
        menu.addItem(pasteItem)

        let selAllItem = NSMenuItem(
            title: GotooL10n.text("common.selectAll", defaultValue: "Select All"),
            action: #selector(selectAll(_:)),
            keyEquivalent: "a"
        )
        selAllItem.target = self
        menu.addItem(selAllItem)

        menu.addItem(.separator())
        let histItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.searchHistory", defaultValue: "Search Command History…"),
            action: #selector(menuSearchHistory),
            keyEquivalent: "r"
        )
        histItem.keyEquivalentModifierMask = [.control]
        histItem.target = self
        menu.addItem(histItem)

        let clearItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.clearScreen", defaultValue: "Clear Screen"),
            action: #selector(menuClearTerminal),
            keyEquivalent: "k"
        )
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())
        let newTabItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.newTab", defaultValue: "New Terminal Tab"),
            action: #selector(menuNewTab),
            keyEquivalent: ""
        )
        newTabItem.target = self
        newTabItem.applyShortcut(.newTerminalSession)
        menu.addItem(newTabItem)

        let closeTabItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.closeTab", defaultValue: "Close Terminal Tab"),
            action: #selector(menuCloseTab),
            keyEquivalent: ""
        )
        closeTabItem.target = self
        closeTabItem.applyShortcut(.closeTerminalSession)
        menu.addItem(closeTabItem)

        menu.addItem(.separator())
        let extItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.openExternal", defaultValue: "Open in External Terminal"),
            action: #selector(menuOpenExternal),
            keyEquivalent: ""
        )
        extItem.target = self
        menu.addItem(extItem)

        let restartItem = NSMenuItem(
            title: GotooL10n.text("terminal.menu.restartSession", defaultValue: "Restart Terminal Session"),
            action: #selector(menuRestartSession),
            keyEquivalent: ""
        )
        restartItem.target = self
        menu.addItem(restartItem)
        return menu
    }

    func sendPastedString(_ raw: String) {
        let sanitized =
            raw
            .replacingOccurrences(of: "\u{1b}[200~", with: "")
            .replacingOccurrences(of: "\u{1b}[201~", with: "")
        guard !sanitized.isEmpty else { return }

        let normalized = sanitized.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if !buffer.bracketedPasteMode && normalized.contains("\r") {
            let lineCount = normalized.components(separatedBy: "\r").count
            if let onConfirmMultilinePaste {
                guard onConfirmMultilinePaste(lineCount) else { return }
            } else if let hostWindow = window {
                Task { @MainActor [weak self] in
                    let confirmed = await WindowSheetCoordinator.confirm(
                        in: hostWindow,
                        title: GotooL10n.text("terminal.multilinePaste.title", defaultValue: "Confirm Multiline Paste"),
                        message: GotooL10n.format(
                            "terminal.multilinePaste.message",
                            defaultValue:
                                "Bracketed Paste mode is not active in this terminal. Pasting %lld lines may execute commands immediately line by line. Continue pasting?",
                            lineCount
                        ),
                        confirmTitle: GotooL10n.text("terminal.multilinePaste.confirm", defaultValue: "Paste Anyway"),
                        cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                        style: .warning
                    )
                    guard confirmed, let self else { return }
                    self.commitPastedNormalizedString(normalized)
                }
                return
            }
        }

        commitPastedNormalizedString(normalized)
    }

    private func commitPastedNormalizedString(_ normalized: String) {
        clearSelection()
        scrollToBottom()
        hasPendingUserInput = true
        if !normalized.contains("\r") {
            onInputCommittedText?(normalized)
        } else {
            onInputControlEvent?(.arrowUpOrDown)
        }
        if buffer.bracketedPasteMode {
            sendInput("\u{1b}[200~\(normalized)\u{1b}[201~")
        } else {
            sendInput(normalized)
        }
    }

    // MARK: - 文件拖入

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            urls.contains(where: { !TerminalService.containsASCIIControlCharacters($0.path) })
        else {
            return []
        }
        return .copy
    }

    @discardableResult
    func sendDroppedFileURLs(_ urls: [URL]) -> Bool {
        let shellPath = activeShellPathProvider?() ?? "/bin/zsh"
        let quotedPaths = urls.compactMap { TerminalService.shellQuoteForPTY($0.path, shellPath: shellPath) }
        guard !quotedPaths.isEmpty else {
            return false
        }
        let quoted = quotedPaths.joined(separator: " ") + " "
        window?.makeFirstResponder(self)
        scrollToBottom()
        hasPendingUserInput = true
        onInputCommittedText?(quoted)
        if buffer.bracketedPasteMode {
            sendInput("\u{1b}[200~\(quoted)\u{1b}[201~")
        } else {
            sendInput(quoted)
        }
        return true
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        else {
            return false
        }
        return sendDroppedFileURLs(urls)
    }

    // MARK: - 键盘与 NSTextInputClient

    private func sendInput(_ str: String) {
        resetBlink()
        onSendBytes?(str)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
            onPerformKeyEquivalent?(event) == true
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if isSessionExited && (event.keyCode == 36 || event.keyCode == 76) {
            onEnterWhenExited?()
            return
        }

        if !hasMarkedText(), onKeyIntercept?(event) == true {
            return
        }

        if mods.contains(.command) {
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            if chars == "k" && mods == [.command] {
                clearTerminal()
                return
            }
            if chars == "=" || chars == "+" {
                onFontSizeDelta?(1)
                return
            }
            if chars == "-" {
                onFontSizeDelta?(-1)
                return
            }
            if chars == "0" {
                onFontSizeDelta?(0)
                return
            }
            if event.keyCode == 51 {  // ⌘⌫ 清行
                scrollToBottom()
                hasPendingUserInput = false
                onInputControlEvent?(.clearLine)
                sendInput("\u{15}")
                return
            }
            super.keyDown(with: event)
            return
        }

        if !hasMarkedText() {
            // Shift + PageUp/PageDown/Home/End 翻看 scrollback
            if mods.contains(.shift) && !buffer.usingAlternateScreen {
                if event.keyCode == 116 {  // PageUp
                    scrollOffset = min(maxScrollOffset, scrollOffset + max(1, buffer.rows - 2))
                    needsDisplay = true
                    return
                }
                if event.keyCode == 121 {  // PageDown
                    scrollOffset = max(0, scrollOffset - max(1, buffer.rows - 2))
                    needsDisplay = true
                    return
                }
                if event.keyCode == 115 {  // Home
                    scrollOffset = maxScrollOffset
                    needsDisplay = true
                    return
                }
                if event.keyCode == 119 {  // End
                    scrollToBottom()
                    return
                }
            }

            if let special = mapSpecialKey(event: event, mods: mods) {
                clearSelection()
                scrollToBottom()
                if event.keyCode == 36 || event.keyCode == 76 {
                    hasPendingUserInput = false
                    onInputControlEvent?(.newline)
                } else {
                    emitControlEventForSpecialKey(event: event, mods: mods)
                }
                sendInput(special)
                return
            }

            if mods.contains(.control) {
                if let ctrlSeq = mapControlKey(event: event) {
                    clearSelection()
                    scrollToBottom()
                    if ctrlSeq == "\u{03}" || ctrlSeq == "\u{04}" || ctrlSeq == "\u{15}" {
                        hasPendingUserInput = false
                        onInputControlEvent?(.interruptOrEOF)
                    } else if ctrlSeq == "\u{0b}" {
                        onInputControlEvent?(.killToEnd)
                    } else if ctrlSeq == "\u{17}" {
                        onInputControlEvent?(.deleteWordBackward)
                    } else if ctrlSeq == "\u{01}" {
                        onInputControlEvent?(.moveStart)
                    } else if ctrlSeq == "\u{05}" {
                        onInputControlEvent?(.moveEnd)
                    }
                    sendInput(ctrlSeq)
                    return
                }
            }

            if mods.contains(.option),
                let chars = event.charactersIgnoringModifiers,
                !chars.isEmpty,
                chars.unicodeScalars.allSatisfy({ $0.isASCII })
            {
                clearSelection()
                scrollToBottom()
                hasPendingUserInput = true
                onInputControlEvent?(.arrowUpOrDown)
                sendInput("\u{1b}" + chars)
                return
            }
        }

        interpretKeyEvents([event])
    }

    private func emitControlEventForSpecialKey(event: NSEvent, mods: NSEvent.ModifierFlags) {
        switch event.keyCode {
        case 48:
            onInputControlEvent?(.tab)
        case 51:
            onInputControlEvent?(mods.contains(.option) ? .deleteWordBackward : .backspace)
        case 117:
            onInputControlEvent?(.deleteForward)
        case 126, 125:
            onInputControlEvent?(.arrowUpOrDown)
        case 123:
            onInputControlEvent?(mods == [.option] ? .moveWordLeft : .moveLeft)
        case 124:
            onInputControlEvent?(mods == [.option] ? .moveWordRight : .moveRight)
        case 115:
            onInputControlEvent?(.moveStart)
        case 119:
            onInputControlEvent?(.moveEnd)
        default:
            break
        }
    }

    private func mapControlKey(event: NSEvent) -> String? {
        guard let raw = event.charactersIgnoringModifiers?.lowercased(), let scalar = raw.unicodeScalars.first else {
            return nil
        }
        let v = scalar.value
        if v >= 97 && v <= 122 {  // a...z -> 1...26
            return String(Unicode.Scalar(v - 96)!)
        }
        switch v {
        case 32, 64: return "\u{00}"  // Ctrl+Space / Ctrl+@
        case 91: return "\u{1b}"  // Ctrl+[
        case 92: return "\u{1c}"  // Ctrl+\
        case 93: return "\u{1d}"  // Ctrl+]
        case 94: return "\u{1e}"  // Ctrl+^
        case 95: return "\u{1f}"  // Ctrl+_
        default: return nil
        }
    }

    private func mapSpecialKey(event: NSEvent, mods: NSEvent.ModifierFlags) -> String? {
        let appCursor = buffer.applicationCursorKeys
        switch event.keyCode {
        case 36, 76: return "\r"
        case 48: return mods.contains(.shift) ? "\u{1b}[Z" : "\t"
        case 51: return mods.contains(.option) ? "\u{1b}\u{7f}" : "\u{7f}"
        case 53: return "\u{1b}"
        case 117: return "\u{1b}[3~"
        case 126: return appCursor ? "\u{1b}OA" : "\u{1b}[A"  // Up
        case 125: return appCursor ? "\u{1b}OB" : "\u{1b}[B"  // Down
        case 124:
            if mods == [.option] {
                return buffer.usingAlternateScreen ? "\u{1b}[1;3C" : "\u{1b}f"
            }
            return appCursor ? "\u{1b}OC" : "\u{1b}[C"  // Right
        case 123:
            if mods == [.option] {
                return buffer.usingAlternateScreen ? "\u{1b}[1;3D" : "\u{1b}b"
            }
            return appCursor ? "\u{1b}OD" : "\u{1b}[D"  // Left
        case 115: return appCursor ? "\u{1b}OH" : "\u{1b}[H"  // Home
        case 119: return appCursor ? "\u{1b}OF" : "\u{1b}[F"  // End
        case 116: return "\u{1b}[5~"  // PageUp
        case 121: return "\u{1b}[6~"  // PageDown
        case 122: return "\u{1b}OP"  // F1
        case 120: return "\u{1b}OQ"  // F2
        case 99: return "\u{1b}OR"  // F3
        case 118: return "\u{1b}OS"  // F4
        case 96: return "\u{1b}[15~"  // F5
        case 97: return "\u{1b}[17~"  // F6
        case 98: return "\u{1b}[18~"  // F7
        case 100: return "\u{1b}[19~"  // F8
        case 101: return "\u{1b}[20~"  // F9
        case 109: return "\u{1b}[21~"  // F10
        case 103: return "\u{1b}[23~"  // F11
        case 111: return "\u{1b}[24~"  // F12
        default: return nil
        }
    }

    // MARK: NSTextInputClient

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let plain: String
        if let s = string as? String {
            plain = s
        } else if let attr = string as? NSAttributedString {
            plain = attr.string
        } else {
            return
        }
        let hadSelection = hasSelection
        markedTextStorage = NSMutableAttributedString()
        markedRangeValue = NSRange(location: NSNotFound, length: 0)
        selectedRangeValue = NSRange(location: 0, length: 0)
        clearSelection()
        scrollToBottom()
        if !plain.isEmpty {
            if plain.contains("\r") || plain.contains("\n") {
                hasPendingUserInput = false
                onInputControlEvent?(.newline)
            } else {
                hasPendingUserInput = true
                onInputCommittedText?(plain)
            }
            sendInput(plain)
        }
        if hadSelection {
            needsDisplay = true
        } else if scrollOffset == 0 {
            invalidateCursorRow()
        }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? String {
            markedTextStorage = NSMutableAttributedString(string: s)
        } else if let attr = string as? NSAttributedString {
            markedTextStorage = NSMutableAttributedString(attributedString: attr)
        } else {
            markedTextStorage = NSMutableAttributedString()
        }
        if markedTextStorage.length > 0 {
            markedRangeValue = NSRange(location: 0, length: markedTextStorage.length)
        } else {
            markedRangeValue = NSRange(location: NSNotFound, length: 0)
        }
        selectedRangeValue = selectedRange
        if scrollOffset == 0 {
            invalidateCursorRow()
        }
    }

    public func unmarkText() {
        markedTextStorage = NSMutableAttributedString()
        markedRangeValue = NSRange(location: NSNotFound, length: 0)
        selectedRangeValue = NSRange(location: 0, length: 0)
        if scrollOffset == 0 {
            invalidateCursorRow()
        }
    }

    public func selectedRange() -> NSRange { selectedRangeValue }
    public func markedRange() -> NSRange { markedRangeValue }
    public func hasMarkedText() -> Bool { markedRangeValue.location != NSNotFound && markedTextStorage.length > 0 }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .foregroundColor, .backgroundColor]
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let localRect = cursorScreenRect()
        let winRect = convert(localRect, to: nil)
        return window?.convertToScreen(winRect) ?? winRect
    }

    public func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }

    public override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            hasPendingUserInput = false
            onInputControlEvent?(.newline)
            sendInput("\r")
        } else if selector == #selector(NSResponder.deleteBackward(_:)) {
            onInputControlEvent?(.backspace)
            sendInput("\u{7f}")
        } else if selector == #selector(NSResponder.cancelOperation(_:)) {
            sendInput("\u{1b}")
        }
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    public override func accessibilityLabel() -> String? {
        let trimmedTitle = buffer.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedTitle.isEmpty
            ? GotooL10n.text("terminal.title", defaultValue: "Embedded Terminal")
            : GotooL10n.format("terminal.a11y.withTitle", defaultValue: "Terminal: %@", trimmedTitle)
    }

    private func visibleAccessibilityText() -> String {
        let total = buffer.totalLineCount
        guard total > 0 else { return "" }
        let startRow = max(0, total - buffer.rows - scrollOffset)
        let endRow = max(startRow, min(total - 1, startRow + buffer.rows - 1))
        return buffer.text(
            from: TerminalPosition(row: startRow, col: 0),
            to: TerminalPosition(row: endRow, col: max(0, buffer.cols - 1))
        )
    }

    public override func accessibilityValue() -> Any? {
        visibleAccessibilityText()
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        (visibleAccessibilityText() as NSString).length
    }

    public override func accessibilitySelectedText() -> String? {
        guard let range = normalizedSelectionRange() else { return "" }
        return buffer.text(from: range.start, to: range.end)
    }

    public override func accessibilitySelectedTextRange() -> NSRange {
        let visible = visibleAccessibilityText() as NSString
        guard let range = normalizedSelectionRange() else {
            return NSRange(location: visible.length, length: 0)
        }
        let selected = buffer.text(from: range.start, to: range.end)
        guard !selected.isEmpty else {
            return NSRange(location: visible.length, length: 0)
        }
        let found = visible.range(of: selected)
        if found.location != NSNotFound {
            return found
        }
        return NSRange(location: 0, length: min(visible.length, (selected as NSString).length))
    }

    private func scheduleAccessibilityValueChangedNotification() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAccessibilityValuePostTime
        if elapsed >= 0.25 {
            accessibilityNotifyTimer?.invalidate()
            accessibilityNotifyTimer = nil
            lastAccessibilityValuePostTime = now
            NSAccessibility.post(element: self, notification: .valueChanged)
            return
        }
        guard accessibilityNotifyTimer == nil else { return }
        let delay = max(0.01, 0.25 - elapsed)
        accessibilityNotifyTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.accessibilityNotifyTimer = nil
                self.lastAccessibilityValuePostTime = ProcessInfo.processInfo.systemUptime
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }
}

// MARK: - 右栏内置终端面板（多标签本地 + SSH / Tailscale 会话 + 智能命令记忆补全）

@MainActor
public final class EmbeddedTerminalPanelView: NSView, TextScaleResponsive {

    private final class PTYOutputCoalescer: Sendable {
        private struct State: Sendable {
            var buffer = Data()
            var scheduled = false
            var cancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func enqueue(_ data: Data, onFlush: @MainActor @escaping (Data) -> Void) {
            guard !data.isEmpty else { return }
            let shouldSchedule: Bool = state.withLock { state in
                guard !state.cancelled else { return false }
                state.buffer.append(data)
                if state.scheduled { return false }
                state.scheduled = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                guard let self else { return }
                let chunk: Data? = self.state.withLock { state in
                    state.scheduled = false
                    guard !state.cancelled, !state.buffer.isEmpty else { return nil }
                    let out = state.buffer
                    state.buffer.removeAll(keepingCapacity: true)
                    return out
                }
                if let chunk {
                    Task { @MainActor in
                        onFlush(chunk)
                    }
                }
            }
        }

        func cancel() {
            state.withLock { state in
                state.cancelled = true
                state.buffer.removeAll(keepingCapacity: false)
            }
        }
    }

    @MainActor
    private final class TerminalTabSession {
        enum Kind {
            case local(shellPath: String)
            case ssh(spec: SSHProcessSpec, initialRemotePath: String?)
            case command(title: String, command: String)
        }

        enum TerminationState: Equatable {
            case running
            case exited(code: Int32)
            case launchFailed(message: String)
        }

        let id = UUID()
        var kind: Kind
        var title: String
        var badgeText: String
        var symbolName: String
        var currentDirectory: URL
        let buffer: TerminalScreenBuffer
        var pty: TerminalPTYSession?
        var coalescer: PTYOutputCoalescer?
        var tracker = TerminalInputLineTracker()
        var remoteCurrentDirectory: String?
        var lastExecutedCommand: (command: String, scopeKey: String)?
        var hasPendingUserInput = false
        var terminationState: TerminationState = .running
        var onExitCallback: (@MainActor (Int32) -> Void)?

        var isExited: Bool { terminationState != .running }

        init(
            kind: Kind,
            title: String,
            badgeText: String,
            symbolName: String,
            currentDirectory: URL,
            cols: Int,
            rows: Int
        ) {
            self.kind = kind
            self.title = title
            self.badgeText = badgeText
            self.symbolName = symbolName
            self.currentDirectory = currentDirectory
            self.buffer = TerminalScreenBuffer(cols: cols, rows: rows)
        }

        var isRemote: Bool {
            if case .ssh = kind { return true }
            return false
        }

        var isRunning: Bool {
            pty?.isRunning == true
        }

        var scopeKey: String {
            switch kind {
            case .local:
                return "local:\(currentDirectory.standardizedFileURL.path)"
            case .ssh(let spec, _):
                return spec.scopeKey
            case .command:
                return "command:\(currentDirectory.standardizedFileURL.path)"
            }
        }

        var scopeDisplayLabel: String {
            switch kind {
            case .local:
                let name = currentDirectory.lastPathComponent
                return name.isEmpty
                    ? GotooL10n.text("terminal.scope.currentFolder", defaultValue: "Current Folder")
                    : name
            case .ssh(let spec, _):
                return spec.displayTitle
            case .command(let title, _):
                return title
            }
        }

        var sftpConfig: ServerConnectionConfig? {
            if case .ssh(let spec, _) = kind {
                return spec.sftpConfig
            }
            return nil
        }

        var sshSpec: SSHProcessSpec? {
            if case .ssh(let spec, _) = kind {
                return spec
            }
            return nil
        }
    }

    public var onOpenInExternalTerminal: ((URL) -> Void)?
    public var onOpenExternalSSH: ((SSHProcessSpec) -> Void)?
    public var onOpenSFTPForSSH: ((ServerConnectionConfig) -> Void)?
    public var onRequestQuickConnectSSH: (() -> Void)?
    public var onRefreshTailscale: (() -> Void)?
    public var onFontSizeChanged: ((CGFloat) -> Void)?
    public var onCloseTabRequested: (() -> Void)?
    public var onSSHSessionsChanged: (() -> Void)?
    public var onSSHSessionUnexpectedExit: ((_ displayTitle: String, _ exitCode: Int32, _ isTailscaleSSH: Bool) -> Void)?

    private let panelCard = FramedPanelCardView(frame: .zero)
    private var cardContainer: NSView { panelCard.contentContainer }

    public var innerRimFrame: NSRect { panelCard.innerRimFrame }
    public var cardContainerBounds: NSRect { panelCard.cardContainerBounds }

    private let headerBar = NSView(frame: .zero)
    private let headerHairline = HairlineView(frame: .zero)
    private let statusIndicatorStack = NSStackView(frame: .zero)
    private let statusIconView = NSImageView(frame: .zero)
    private let statusStateLabel = NSTextField(labelWithString: "")
    private var currentStatusSymbolName: String = ""
    private let folderLabel = NSTextField(
        labelWithString: GotooL10n.text("terminal.title", defaultValue: "Embedded Terminal")
    )
    private let shellBadge = GotooPillButton(
        title: "zsh",
        symbol: "chevron.down",
        style: .neutral,
        tooltip: GotooL10n.text(
            "terminal.connector.tooltip",
            defaultValue: "Switch or start a local / SSH / Tailscale session"
        )
    )

    private let historyBtn = IconToolButton(
        symbol: "clock.arrow.circlepath",
        tooltip: GotooL10n.text("terminal.header.historyTooltip", defaultValue: "Search Command History (⌃R)")
    )
    private let syncDirBtn = IconToolButton(
        symbol: "arrow.turn.down.right",
        tooltip: GotooL10n.text("terminal.header.syncDirTooltip", defaultValue: "Sync Directory")
    )
    private let sftpJumpBtn = IconToolButton(
        symbol: "folder.badge.gearshape",
        tooltip: GotooL10n.text("terminal.header.openSFTPTooltip", defaultValue: "Open SFTP Directory in File Pane")
    )
    private let clearBtn = IconToolButton(
        symbol: "eraser",
        tooltip: GotooL10n.text("terminal.header.clearTooltip", defaultValue: "Clear Screen (⌘K)")
    )
    private let restartBtn = IconToolButton(
        symbol: "arrow.clockwise",
        tooltip: GotooL10n.text("terminal.header.restartTooltip", defaultValue: "Restart Terminal")
    )
    private let externalBtn = IconToolButton(
        symbol: "arrow.up.forward.app",
        tooltip: GotooL10n.text("terminal.header.openExternalTooltip", defaultValue: "Open in External Terminal")
    )

    private let tabBarView = TerminalSessionTabBarView(frame: .zero)
    private var tabBarHeightConstraint: NSLayoutConstraint?

    public let canvasView = TerminalCanvasView(frame: .zero)
    public let completionPopup = TerminalCompletionPopupView(frame: .zero)

    private let footerBar = NSView(frame: .zero)
    private let footerHairline = HairlineView(frame: .zero)
    private let exitHintLabel = NSTextField(labelWithString: "")

    public var focusExitHintText: String { exitHintLabel.stringValue }

    private let exitedBanner = BackgroundView(frame: .zero)
    private let exitedErrorIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 11.5,
        weight: .semibold,
        tintColor: .systemRed,
        accessibilityLabel: GotooL10n.text(
            "terminal.launchFailed.iconAccessibility",
            defaultValue: "Launch Error"
        )
    )
    private let exitedLabel = NSTextField(
        labelWithString: GotooL10n.text(
            "terminal.exited.defaultMessage",
            defaultValue: "Terminal session ended · Press Return or click Restart"
        )
    )
    private let exitedActionStack = NSStackView(frame: .zero)
    private let exitedRecoveryBtn = GotooPillButton(
        title: GotooL10n.text("terminal.launchFailed.fallbackShellButton", defaultValue: "Fallback Shell"),
        style: .neutral
    )
    private let exitedRestartBtn = GotooPillButton(
        title: GotooL10n.text("terminal.exited.restartButton", defaultValue: "Restart Session"),
        style: .accent
    )
    private var exitedLabelNormalLeadingConstraint: NSLayoutConstraint?
    private var exitedLabelErrorLeadingConstraint: NSLayoutConstraint?

    private var sessions: [TerminalTabSession] = []
    private var activeSessionID: UUID?
    private var targetActiveDirectory: URL?

    private var currentSuggestions: [TerminalCommandSuggestion] = []
    private var selectedSuggestionIndex: Int = 0
    private var isHistoryPopupOpen: Bool = false
    private var historyLimitToScope: Bool = true
    private var menuActionTargets: [MenuActionTrampoline] = []

    private var folderLabelMinWidthConstraint: NSLayoutConstraint?
    private var shellBadgeNormalLeadingConstraint: NSLayoutConstraint?
    private var shellBadgeCompactLeadingConstraint: NSLayoutConstraint?
    private var isCompactHeaderMode: Bool = false

    public private(set) var typographyTier: TypographyTier = .standard

    public var isCompactHeaderModeForTesting: Bool { isCompactHeaderMode }
    internal var headerInteractiveFramesForTesting: [NSRect] {
        [shellBadge, historyBtn, syncDirBtn, sftpJumpBtn, clearBtn, restartBtn, externalBtn]
            .filter { !$0.isHidden }
            .map(\.frame)
    }

    private var activeSession: TerminalTabSession? {
        guard let activeSessionID else { return sessions.first }
        return sessions.first(where: { $0.id == activeSessionID }) ?? sessions.first
    }

    public var activeSessionCount: Int { sessions.count }

    public var activeSSHSessionCount: Int {
        sessions.filter { $0.sshSpec != nil && $0.isRunning && !$0.isExited }.count
    }

    public var activeSSHServerIDs: Set<UUID> {
        var ids = Set<UUID>()
        for session in sessions where session.isRunning && !session.isExited {
            if let spec = session.sshSpec, case .savedServer(let cfg) = spec.target {
                ids.insert(cfg.id)
            }
        }
        return ids
    }

    public var isSessionRunning: Bool {
        activeSession?.isRunning == true
    }

    internal var runningTaskDescriptionsForTestingOverride: [String]?
    internal var localLaunchOverrideForTesting: ((_ shell: String, _ directory: URL) throws -> Void)?
    internal var processLaunchOverrideForTesting: ((_ executable: String, _ arguments: [String], _ directory: URL) throws -> Void)?

    internal var isTerminationBannerVisibleForTesting: Bool { !exitedBanner.isHidden }
    internal var terminationBannerTextForTesting: String { exitedLabel.stringValue }
    internal var isTerminationBannerErrorStyledForTesting: Bool { !exitedErrorIconView.isHidden }
    internal var terminationBannerBorderWidthForTesting: CGFloat { exitedBanner.borderWidth }
    internal var isSecondaryRecoveryButtonVisibleForTesting: Bool { !exitedRecoveryBtn.isHidden }
    internal var secondaryRecoveryButtonTitleForTesting: String { exitedRecoveryBtn.title }
    internal var secondaryRecoveryButtonTooltipForTesting: String? { exitedRecoveryBtn.toolTip }
    internal var restartBannerButtonTooltipForTesting: String? { exitedRestartBtn.toolTip }
    internal var isBannerActionCompactIconOnlyForTesting: Bool {
        exitedRestartBtn.compactIconOnly && (exitedRecoveryBtn.isHidden || exitedRecoveryBtn.compactIconOnly)
    }
    internal var activeSessionHasPTYForTesting: Bool { activeSession?.pty != nil }
    internal var activeSessionHasCoalescerForTesting: Bool { activeSession?.coalescer != nil }
    internal var bannerBoundsForTesting: NSRect { exitedBanner.bounds }
    internal var bannerElementFramesForTesting: [NSRect] {
        var frames: [NSRect] = []
        if !exitedErrorIconView.isHidden {
            frames.append(exitedErrorIconView.frame)
        }
        frames.append(exitedLabel.frame)
        if !exitedRecoveryBtn.isHidden {
            frames.append(exitedBanner.convert(exitedRecoveryBtn.bounds, from: exitedRecoveryBtn))
        }
        if !exitedRestartBtn.isHidden {
            frames.append(exitedBanner.convert(exitedRestartBtn.bounds, from: exitedRestartBtn))
        }
        return frames
    }

    internal func clickSecondaryRecoveryButtonForTesting() {
        exitedRecoveryBtn.performClick(nil)
    }

    internal func clickRestartBannerButtonForTesting() {
        exitedRestartBtn.performClick(nil)
    }

    public var hasRunningTasks: Bool {
        !runningTaskDescriptions.isEmpty
    }

    public var runningTaskDescriptions: [String] {
        if let runningTaskDescriptionsForTestingOverride {
            return runningTaskDescriptionsForTestingOverride
        }
        var descriptions: [String] = []
        for session in sessions where session.isRunning && !session.isExited {
            switch session.kind {
            case .local:
                let hasForegroundChild = session.pty?.isShellIdleAtPrompt == false
                let isBusy = hasForegroundChild || session.buffer.usingAlternateScreen || session.buffer.osc133CommandRunning
                guard isBusy else { continue }
                if let procName = session.pty?.foregroundProcessName {
                    descriptions.append("\(session.title)（\(procName)）")
                } else if let cmd = session.lastExecutedCommand?.command.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                    let preview = cmd.count > 36 ? String(cmd.prefix(36)) + "…" : cmd
                    descriptions.append("\(session.title)（\(preview)）")
                } else {
                    descriptions.append(
                        GotooL10n.format("terminal.runningTask.running", defaultValue: "%@ (Running)", session.title)
                    )
                }
            case .ssh(let spec, _):
                descriptions.append("SSH · \(spec.displayTitle)")
            case .command(let title, _):
                descriptions.append(title)
            }
        }
        return descriptions
    }

    public var statusSymbolNameForTesting: String { currentStatusSymbolName }
    public var statusIndicatorAccessibilityLabelForTesting: String? { statusIconView.accessibilityLabel() }
    public var isStatusStateLabelVisibleForTesting: Bool { !statusStateLabel.isHidden }
    public var statusStateLabelTextForTesting: String { statusStateLabel.stringValue }
    public var isStatusStateLabelAccessibilityElementForTesting: Bool {
        statusStateLabel.isAccessibilityElement()
            || (statusStateLabel.cell?.isAccessibilityElement() == true)
    }

    public var currentDirectoryPath: String? {
        activeSession?.currentDirectory.standardizedFileURL.path
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        folderLabel.font = DesignTokens.fontMedium(tier == .standard ? 12.0 : scale.sidebarItemSize)
        statusStateLabel.font = scale.microFont
        shellBadge.font = scale.microFont
        exitedLabel.font = scale.metaFont
        exitedRecoveryBtn.font = DesignTokens.fontMicro(tier == .standard ? 10.5 : scale.microSize)
        exitedRestartBtn.font = DesignTokens.fontMicro(tier == .standard ? 10.5 : scale.microSize)
        exitHintLabel.font = DesignTokens.fontMicro(tier == .standard ? 10 : scale.microSize)
        tabBarView.setTypographyTier(tier)
        completionPopup.setTypographyTier(tier)
        shellBadge.needsDisplay = true
        exitedRecoveryBtn.needsDisplay = true
        exitedRestartBtn.needsDisplay = true
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        panelCard.cornerRadius = DesignTokens.paneCornerRadius
        panelCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelCard)

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerHairline.translatesAutoresizingMaskIntoConstraints = false

        statusIndicatorStack.orientation = .horizontal
        statusIndicatorStack.alignment = .centerY
        statusIndicatorStack.spacing = 4
        statusIndicatorStack.detachesHiddenViews = true
        statusIndicatorStack.translatesAutoresizingMaskIntoConstraints = false
        statusIndicatorStack.setHuggingPriority(.required, for: .horizontal)
        statusIndicatorStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        statusIconView.imageScaling = .scaleProportionallyDown
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconView.setAccessibilityElement(true)

        let stateCell = OpticallyCenteredTextFieldCell(textCell: "")
        stateCell.lineBreakMode = .byClipping
        stateCell.setAccessibilityElement(false)
        statusStateLabel.cell = stateCell
        statusStateLabel.font = DesignTokens.fontMicro(10)
        statusStateLabel.isHidden = true
        statusStateLabel.translatesAutoresizingMaskIntoConstraints = false
        statusStateLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusStateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusStateLabel.setAccessibilityElement(false)

        statusIndicatorStack.addArrangedSubview(statusIconView)
        statusIndicatorStack.addArrangedSubview(statusStateLabel)

        let folderCell = OpticallyCenteredTextFieldCell(
            textCell: GotooL10n.text("terminal.title", defaultValue: "Embedded Terminal")
        )
        folderCell.lineBreakMode = .byTruncatingMiddle
        folderLabel.cell = folderCell
        folderLabel.font = DesignTokens.fontMedium(12)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.translatesAutoresizingMaskIntoConstraints = false

        shellBadge.font = DesignTokens.fontMicro(10)
        shellBadge.symbolPointSize = 8.5
        shellBadge.symbolPosition = .trailing
        shellBadge.cornerRadius = DesignTokens.radiusControl
        shellBadge.horizontalPadding = 7
        shellBadge.verticalPadding = 1.5
        shellBadge.isEnabled = true
        shellBadge.target = self
        shellBadge.action = #selector(connectorBadgeClicked)
        shellBadge.translatesAutoresizingMaskIntoConstraints = false

        historyBtn.symbolPointSize = 11.0
        syncDirBtn.symbolPointSize = 11.5
        sftpJumpBtn.symbolPointSize = 11.5
        clearBtn.symbolPointSize = 11.5
        restartBtn.symbolPointSize = 11.5
        externalBtn.symbolPointSize = 11.5

        historyBtn.onClick = { [weak self] in self?.openHistorySearch() }
        syncDirBtn.onClick = { [weak self] in self?.syncToTargetDirectory() }
        sftpJumpBtn.onClick = { [weak self] in self?.jumpToSFTPFromActiveSession() }
        clearBtn.onClick = { [weak self] in
            self?.dismissCompletionPopup(restoreFocus: false)
            self?.canvasView.clearTerminal()
        }
        restartBtn.onClick = { [weak self] in self?.restartSession() }
        externalBtn.onClick = { [weak self] in self?.openActiveInExternalTerminal() }

        sftpJumpBtn.isHidden = true

        let headerSubviews: [NSView] = [
            statusIndicatorStack,
            folderLabel,
            shellBadge,
            historyBtn,
            syncDirBtn,
            sftpJumpBtn,
            clearBtn,
            restartBtn,
            externalBtn,
            headerHairline,
        ]
        for v in headerSubviews {
            v.translatesAutoresizingMaskIntoConstraints = false
            headerBar.addSubview(v)
        }

        tabBarView.translatesAutoresizingMaskIntoConstraints = false
        tabBarView.isHidden = true
        tabBarView.onSelectSession = { [weak self] id in self?.selectSession(id: id) }
        tabBarView.onCloseSession = { [weak self] id in self?.closeSession(id: id) }
        tabBarView.onCloseOtherSessions = { [weak self] id in self?.closeOtherSessions(keeping: id) }
        tabBarView.onNewLocalSession = { [weak self] in self?.openNewLocalSession() }
        tabBarView.onRequestSessionMenu = { [weak self] anchor in self?.showConnectorMenu(anchoredTo: anchor) }

        canvasView.translatesAutoresizingMaskIntoConstraints = false
        wireCanvasCallbacks()

        completionPopup.isHidden = true
        completionPopup.onSelectSuggestion = { [weak self] item, executeNow in
            self?.applySelectedSuggestion(item, executeNow: executeNow)
        }
        completionPopup.onDeleteSuggestion = { [weak self] item in
            self?.deleteSuggestionFromMemory(item)
        }
        completionPopup.onQueryChanged = { [weak self] query, limitToScope in
            self?.refreshHistorySearchResults(query: query, limitToScope: limitToScope)
        }
        completionPopup.onDismissRequested = { [weak self] restoreFocus in
            self?.dismissCompletionPopup(restoreFocus: restoreFocus)
        }

        exitedBanner.cornerRadius = DesignTokens.radiusControl
        exitedBanner.borderWidth = DesignTokens.strokeHairline
        exitedBanner.isHidden = true
        exitedBanner.translatesAutoresizingMaskIntoConstraints = false

        exitedErrorIconView.isHidden = true
        exitedErrorIconView.translatesAutoresizingMaskIntoConstraints = false

        let exitedCell = OpticallyCenteredTextFieldCell(textCell: exitedLabel.stringValue)
        exitedCell.lineBreakMode = .byTruncatingTail
        exitedLabel.cell = exitedCell
        exitedLabel.font = DesignTokens.fontSmall(11)
        exitedLabel.lineBreakMode = .byTruncatingTail
        exitedLabel.maximumNumberOfLines = 1
        exitedLabel.translatesAutoresizingMaskIntoConstraints = false
        exitedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        exitedLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        exitedActionStack.orientation = .horizontal
        exitedActionStack.alignment = .centerY
        exitedActionStack.spacing = 4
        exitedActionStack.detachesHiddenViews = true
        exitedActionStack.translatesAutoresizingMaskIntoConstraints = false
        exitedActionStack.setHuggingPriority(.required, for: .horizontal)
        exitedActionStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        exitedRecoveryBtn.font = DesignTokens.fontMicro(10.5)
        exitedRecoveryBtn.cornerRadius = DesignTokens.radiusControl
        exitedRecoveryBtn.horizontalPadding = 8
        exitedRecoveryBtn.verticalPadding = 2
        exitedRecoveryBtn.target = self
        exitedRecoveryBtn.action = #selector(recoverFromBanner)
        exitedRecoveryBtn.isHidden = true
        exitedRecoveryBtn.translatesAutoresizingMaskIntoConstraints = false
        exitedRecoveryBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        exitedRestartBtn.font = DesignTokens.fontMicro(10.5)
        exitedRestartBtn.cornerRadius = DesignTokens.radiusControl
        exitedRestartBtn.horizontalPadding = 8
        exitedRestartBtn.verticalPadding = 2
        exitedRestartBtn.target = self
        exitedRestartBtn.action = #selector(restartFromBanner)
        exitedRestartBtn.toolTip = GotooL10n.text(
            "terminal.exited.restartButtonTooltip",
            defaultValue: "Restart Session"
        )
        exitedRestartBtn.translatesAutoresizingMaskIntoConstraints = false
        exitedRestartBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        exitedActionStack.addArrangedSubview(exitedRecoveryBtn)
        exitedActionStack.addArrangedSubview(exitedRestartBtn)

        exitedBanner.addSubview(exitedErrorIconView)
        exitedBanner.addSubview(exitedLabel)
        exitedBanner.addSubview(exitedActionStack)

        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerHairline.translatesAutoresizingMaskIntoConstraints = false
        let exitHintCell = OpticallyCenteredTextFieldCell(textCell: "")
        exitHintCell.lineBreakMode = .byTruncatingTail
        exitHintLabel.cell = exitHintCell
        exitHintLabel.font = DesignTokens.fontMicro(10)
        exitHintLabel.lineBreakMode = .byTruncatingTail
        exitHintLabel.maximumNumberOfLines = 1
        exitHintLabel.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footerHairline)
        footerBar.addSubview(exitHintLabel)

        cardContainer.addSubview(headerBar)
        cardContainer.addSubview(tabBarView)
        cardContainer.addSubview(canvasView)
        cardContainer.addSubview(footerBar)
        cardContainer.addSubview(exitedBanner)
        cardContainer.addSubview(completionPopup)

        let tabH = tabBarView.heightAnchor.constraint(equalToConstant: 0)
        self.tabBarHeightConstraint = tabH

        NSLayoutConstraint.activate([
            panelCard.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            panelCard.leadingAnchor.constraint(equalTo: leadingAnchor),
            panelCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            panelCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            headerBar.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 34),

            statusIndicatorStack.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            statusIndicatorStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 12),
            statusIconView.heightAnchor.constraint(equalToConstant: 12),

            folderLabel.leadingAnchor.constraint(equalTo: statusIndicatorStack.trailingAnchor, constant: 6),
            folderLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            folderLabel.heightAnchor.constraint(equalToConstant: 22),

            shellBadge.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            shellBadge.trailingAnchor.constraint(lessThanOrEqualTo: historyBtn.leadingAnchor, constant: -6),

            externalBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            externalBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            externalBtn.widthAnchor.constraint(equalToConstant: 24),
            externalBtn.heightAnchor.constraint(equalToConstant: 24),

            restartBtn.trailingAnchor.constraint(equalTo: externalBtn.leadingAnchor, constant: -2),
            restartBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            restartBtn.widthAnchor.constraint(equalToConstant: 24),
            restartBtn.heightAnchor.constraint(equalToConstant: 24),

            clearBtn.trailingAnchor.constraint(equalTo: restartBtn.leadingAnchor, constant: -2),
            clearBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 24),
            clearBtn.heightAnchor.constraint(equalToConstant: 24),

            syncDirBtn.trailingAnchor.constraint(equalTo: clearBtn.leadingAnchor, constant: -2),
            syncDirBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            syncDirBtn.widthAnchor.constraint(equalToConstant: 24),
            syncDirBtn.heightAnchor.constraint(equalToConstant: 24),

            sftpJumpBtn.trailingAnchor.constraint(equalTo: clearBtn.leadingAnchor, constant: -2),
            sftpJumpBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            sftpJumpBtn.widthAnchor.constraint(equalToConstant: 24),
            sftpJumpBtn.heightAnchor.constraint(equalToConstant: 24),

            historyBtn.trailingAnchor.constraint(equalTo: syncDirBtn.leadingAnchor, constant: -2),
            historyBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            historyBtn.widthAnchor.constraint(equalToConstant: 24),
            historyBtn.heightAnchor.constraint(equalToConstant: 24),

            headerHairline.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            headerHairline.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            headerHairline.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            tabBarView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            tabH,

            canvasView.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: 22),

            footerHairline.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerHairline.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerHairline.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            exitHintLabel.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 10),
            exitHintLabel.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -10),
            exitHintLabel.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            exitHintLabel.heightAnchor.constraint(equalToConstant: 16),

            exitedBanner.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 10),
            exitedBanner.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -10),
            exitedBanner.bottomAnchor.constraint(equalTo: footerBar.topAnchor, constant: -10),
            exitedBanner.heightAnchor.constraint(equalToConstant: 32),

            exitedErrorIconView.leadingAnchor.constraint(equalTo: exitedBanner.leadingAnchor, constant: 8),
            exitedErrorIconView.centerYAnchor.constraint(equalTo: exitedBanner.centerYAnchor),
            exitedErrorIconView.widthAnchor.constraint(equalToConstant: 14),
            exitedErrorIconView.heightAnchor.constraint(equalToConstant: 20),

            exitedLabel.centerYAnchor.constraint(equalTo: exitedBanner.centerYAnchor),
            exitedLabel.heightAnchor.constraint(equalToConstant: 20),
            exitedLabel.trailingAnchor.constraint(lessThanOrEqualTo: exitedActionStack.leadingAnchor, constant: -6),

            exitedActionStack.trailingAnchor.constraint(equalTo: exitedBanner.trailingAnchor, constant: -6),
            exitedActionStack.centerYAnchor.constraint(equalTo: exitedBanner.centerYAnchor),
        ])

        let normalExitedLead = exitedLabel.leadingAnchor.constraint(equalTo: exitedBanner.leadingAnchor, constant: 10)
        let errorExitedLead = exitedLabel.leadingAnchor.constraint(equalTo: exitedErrorIconView.trailingAnchor, constant: 5)
        exitedLabelNormalLeadingConstraint = normalExitedLead
        exitedLabelErrorLeadingConstraint = errorExitedLead
        normalExitedLead.isActive = true
        errorExitedLead.isActive = false

        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shellBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let minFolderW = folderLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32)
        let normalBadgeLead = shellBadge.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 6)
        let compactBadgeLead = shellBadge.leadingAnchor.constraint(equalTo: statusIndicatorStack.trailingAnchor, constant: 4)
        folderLabelMinWidthConstraint = minFolderW
        shellBadgeNormalLeadingConstraint = normalBadgeLead
        shellBadgeCompactLeadingConstraint = compactBadgeLead
        minFolderW.isActive = true
        normalBadgeLead.isActive = true
        compactBadgeLead.isActive = false

        TerminalCommandMemoryStore.shared.loadAsync(importShellHistory: AppState.shared.settings.embeddedTerminalImportShellHistory)
        applyTheme()
        refreshShortcutTooltips()
    }

    private func wireCanvasCallbacks() {
        canvasView.onSendBytes = { [weak self] str in
            self?.activeSession?.pty?.write(str)
        }
        canvasView.onGridSizeChanged = { [weak self] cols, rows in
            self?.activeSession?.pty?.resize(cols: cols, rows: rows)
            self?.positionCompletionPopup()
        }
        canvasView.onFontSizeDelta = { [weak self] delta in
            guard let self else { return }
            let next = (delta == 0) ? 12.0 : min(20, max(10, self.canvasView.fontSize + delta))
            self.canvasView.fontSize = next
            self.onFontSizeChanged?(next)
            self.positionCompletionPopup()
        }
        canvasView.onOpenExternalRequested = { [weak self] in
            self?.openActiveInExternalTerminal()
        }
        canvasView.onRestartRequested = { [weak self] in
            self?.restartSession()
        }
        canvasView.onEnterWhenExited = { [weak self] in
            self?.restartSession()
        }
        canvasView.onHistorySearchRequested = { [weak self] in
            self?.openHistorySearch()
        }
        canvasView.onNewTabRequested = { [weak self] in
            self?.openNewLocalSession()
        }
        canvasView.onCloseTabRequested = { [weak self] in
            guard let self else { return }
            if let onCloseTabRequested = self.onCloseTabRequested {
                onCloseTabRequested()
            } else {
                self.closeActiveSession()
            }
        }
        canvasView.canCloseTabProvider = { [weak self] in
            (self?.sessions.count ?? 0) >= 1
        }
        canvasView.activeShellPathProvider = { [weak self] in
            guard let self else {
                return TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
            }
            switch self.activeSession?.kind {
            case .local(let shellPath):
                return shellPath
            case .ssh:
                return "/bin/sh"
            case .command:
                return "/bin/zsh"
            case nil:
                return TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
            }
        }
        canvasView.onKeyIntercept = { [weak self] event in
            self?.interceptTerminalKeyDown(event) ?? false
        }
        canvasView.onInputCommittedText = { [weak self] text in
            self?.handleTerminalCommittedText(text)
        }
        canvasView.onInputControlEvent = { [weak self] control in
            self?.handleTerminalControlEvent(control)
        }
    }

    public func refreshShortcutTooltips() {
        clearBtn.toolTip = GotooL10n.text("terminal.header.clearTooltip", defaultValue: "Clear Screen (⌘K)")
        historyBtn.toolTip = GotooL10n.text("terminal.header.historyTooltip", defaultValue: "Search Command History (⌃R)")
        restartBtn.toolTip = GotooL10n.text("terminal.header.restartTooltip", defaultValue: "Restart Terminal")
        externalBtn.toolTip = GotooL10n.text("terminal.header.openExternalTooltip", defaultValue: "Open in External Terminal")
        let newSC = AppState.shared.binding(for: .newTerminalSession).displayString
        let sshSC = AppState.shared.binding(for: .sshQuickConnect).displayString
        let hints = [
            newSC.isEmpty ? nil : GotooL10n.format("terminal.connector.hintNew", defaultValue: "New %@", newSC),
            sshSC.isEmpty ? nil : "SSH \(sshSC)",
        ].compactMap { $0 }.joined(separator: " · ")
        shellBadge.toolTip =
            hints.isEmpty
            ? GotooL10n.text("terminal.connector.tooltip", defaultValue: "Switch or start a local / SSH / Tailscale session")
            : GotooL10n.format("terminal.connector.tooltipWithHints", defaultValue: "Switch or start session (%@)", hints)
        let cycleSC = AppState.shared.binding(for: .cyclePane).displayString
        exitHintLabel.stringValue =
            cycleSC.isEmpty
            ? GotooL10n.text(
                "terminal.focusExit.hintNoShortcut",
                defaultValue: "Use the Switch Active Pane shortcut to return to the file pane"
            )
            : GotooL10n.format(
                "terminal.focusExit.hintWithShortcut",
                defaultValue: "Press %@ to return to the file pane",
                cycleSC
            )
        let exitHelp = TerminalCanvasView.focusExitHelpText(for: cycleSC)
        exitHintLabel.toolTip = exitHelp
        canvasView.setAccessibilityHelp(exitHelp)
        tabBarView.refreshShortcutTooltips()
        refreshHeaderState()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        panelCard.applyTheme(theme, style: .dockedElevatedPane, surfaceColor: theme.canvasBackground)

        headerHairline.lineColor = theme.hairline
        footerHairline.lineColor = theme.hairline
        exitHintLabel.textColor = theme.inkTertiary
        folderLabel.textColor = theme.inkPrimary
        shellBadge.needsDisplay = true
        tabBarView.applyTheme()
        completionPopup.applyTheme()
        refreshTerminationBanner()
        for btn in [historyBtn, syncDirBtn, sftpJumpBtn, clearBtn, restartBtn, externalBtn] {
            btn.needsDisplay = true
        }
        refreshHeaderState()
        canvasView.invalidateThemeCache()
        canvasView.syncCursorBlinkState()
        canvasView.needsDisplay = true
    }

    public func applyTextScale() {
        completionPopup.applyTextScale()
        positionCompletionPopup()
        needsLayout = true
    }

    public func syncCursorBlinkState() {
        canvasView.syncCursorBlinkState()
    }

    public func applyFont(familyName: String, size: CGFloat) {
        canvasView.fontFamilyName = familyName
        canvasView.fontSize = size
    }

    public func focusTerminal() {
        window?.makeFirstResponder(canvasView)
    }

    public override func layout() {
        let cardW = bounds.width > 20 ? max(0, bounds.width - DesignTokens.windowEdgeMargin) : cardContainer.bounds.width
        if cardW > 20 {
            let compact = cardW < DesignTokens.previewCompactIconOnlyThreshold
            if compact != isCompactHeaderMode {
                applyCompactHeaderMode(compact)
            }
        }
        super.layout()
        positionCompletionPopup()
    }

    private func applyCompactHeaderMode(_ compact: Bool) {
        isCompactHeaderMode = compact
        folderLabel.isHidden = compact
        folderLabelMinWidthConstraint?.isActive = !compact
        if compact {
            shellBadgeNormalLeadingConstraint?.isActive = false
            shellBadgeCompactLeadingConstraint?.isActive = true
        } else {
            shellBadgeCompactLeadingConstraint?.isActive = false
            shellBadgeNormalLeadingConstraint?.isActive = true
        }
        shellBadge.compactIconOnly = compact
        shellBadge.symbolName = compact ? "terminal" : "chevron.down"
        shellBadge.symbolPointSize = compact ? 10.5 : 8.5
        shellBadge.horizontalPadding = compact ? 5 : 7
        statusStateLabel.isHidden = compact || !AppState.shared.resolvedTheme.differentiateWithoutColor
        shellBadge.invalidateIntrinsicContentSize()
        refreshTerminationBanner()
        headerBar.needsLayout = true
    }

    // MARK: - 公共会话调度 API

    public func activate(
        for directory: URL,
        shell configuredShell: String,
        fontSize: CGFloat,
        fontFamily: String = AppState.shared.settings.terminalFontFamily,
        forceChangeDirectory: Bool
    ) {
        let stdDir = directory.isFileURL ? directory.standardizedFileURL : FileManager.default.homeDirectoryForCurrentUser
        targetActiveDirectory = stdDir
        canvasView.fontFamilyName = fontFamily
        canvasView.fontSize = fontSize
        let resolvedShell = TerminalService.resolvedShellPath(configured: configuredShell)

        if let active = activeSession {
            if case .local = active.kind {
                if !active.isRunning {
                    startLocalSession(session: active, in: stdDir, shell: resolvedShell)
                } else if forceChangeDirectory {
                    changeDirectoryIfSafe(session: active, to: stdDir)
                }
            } else if let local = sessions.first(where: {
                if case .local = $0.kind { return true }; return false
            }) {
                selectSession(id: local.id)
                if !local.isRunning {
                    startLocalSession(session: local, in: stdDir, shell: resolvedShell)
                } else if forceChangeDirectory {
                    changeDirectoryIfSafe(session: local, to: stdDir)
                }
            } else {
                openNewLocalSession(in: stdDir, shell: resolvedShell)
            }
        } else {
            openNewLocalSession(in: stdDir, shell: resolvedShell)
        }
        refreshHeaderState()
    }

    public func updateActiveFolder(_ directory: URL, autoFollow: Bool) {
        guard directory.isFileURL else { return }
        let stdDir = directory.standardizedFileURL
        targetActiveDirectory = stdDir
        if autoFollow && !isHidden && window != nil,
            let active = activeSession,
            case .local = active.kind
        {
            changeDirectoryIfSafe(session: active, to: stdDir)
        }
        refreshHeaderState()
    }

    @discardableResult
    public func runAllowlistedCommand(
        in directory: URL,
        executablePath: String,
        shell configuredShell: String,
        fontSize: CGFloat,
        fontFamily: String = AppState.shared.settings.terminalFontFamily
    ) -> Bool {
        let resolvedShell = TerminalService.resolvedShellPath(configured: configuredShell)
        guard
            let launchCommand = TerminalService.safeAgentLaunchCommand(
                binaryPath: executablePath,
                workingDirectory: directory.standardizedFileURL.path,
                shellPath: resolvedShell
            )
        else {
            return false
        }
        activate(
            for: directory,
            shell: configuredShell,
            fontSize: fontSize,
            fontFamily: fontFamily,
            forceChangeDirectory: false
        )
        guard let session = activeSession, let pty = session.pty, pty.isRunning else {
            return false
        }
        pty.write(launchCommand)
        session.currentDirectory = directory.standardizedFileURL
        session.title = directory.lastPathComponent.isEmpty ? directory.path : directory.lastPathComponent
        syncTabBar()
        refreshHeaderState()
        focusTerminal()
        return true
    }

    /// Opens a dedicated labeled terminal tab executing `/bin/zsh -lc <command>` via `TerminalPTYSession.startProcess`.
    @discardableResult
    public func openCommandSession(
        title: String,
        command: String,
        workingDirectory: URL,
        fontSize: CGFloat,
        fontFamily: String = AppState.shared.settings.terminalFontFamily,
        onExit: (@MainActor (Int32) -> Void)? = nil
    ) -> Bool {
        let dir = workingDirectory.isFileURL ? workingDirectory.standardizedFileURL : FileManager.default.homeDirectoryForCurrentUser
        applyFont(familyName: fontFamily, size: fontSize)
        targetActiveDirectory = dir

        let tabTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Quick Launch" : title
        let tab = TerminalTabSession(
            kind: .command(title: tabTitle, command: command),
            title: tabTitle,
            badgeText: "CMD",
            symbolName: "bolt.fill",
            currentDirectory: dir,
            cols: canvasView.buffer.cols,
            rows: canvasView.buffer.rows
        )
        tab.onExitCallback = onExit
        sessions.append(tab)
        bindSessionBufferCallbacks(tab)
        switchToSession(tab)
        let started = startCommandSession(session: tab, title: tabTitle, command: command, in: dir)
        focusTerminal()
        return started
    }

    public func openNewLocalSession(in directory: URL? = nil, shell: String? = nil) {
        let dir =
            (directory?.isFileURL == true ? directory?.standardizedFileURL : nil)
            ?? targetActiveDirectory
            ?? activeSession?.currentDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser
        let resolvedShell = TerminalService.resolvedShellPath(configured: shell ?? AppState.shared.settings.embeddedTerminalShell)
        let shellName = URL(fileURLWithPath: resolvedShell).lastPathComponent
        let title = dir.lastPathComponent.isEmpty ? dir.path : dir.lastPathComponent

        let tab = TerminalTabSession(
            kind: .local(shellPath: resolvedShell),
            title: title,
            badgeText: shellName,
            symbolName: "terminal",
            currentDirectory: dir,
            cols: canvasView.buffer.cols,
            rows: canvasView.buffer.rows
        )
        sessions.append(tab)
        bindSessionBufferCallbacks(tab)
        switchToSession(tab)
        startLocalSession(session: tab, in: dir, shell: resolvedShell)
        focusTerminal()
    }

    @discardableResult
    public func openSSHSession(target: SSHLaunchTarget, initialRemotePath: String? = nil, reuseExisting: Bool = true) -> Bool {
        let settings = AppState.shared.settings
        let tsStatus = AppState.shared.tailscaleStatus
        let preferredUser = settings.sshPreferredUsernames[target.hostKey] ?? settings.sshDefaultUsername
        let dialRoute = TailscaleService.resolveDialRoute(forHost: target.effectiveHost, snapshot: tsStatus)
        switch SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: initialRemotePath,
            tailscaleCLIPath: settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath,
            fallbackUsername: preferredUser,
            tailscaleDialRoute: dialRoute,
            promptOnUnknownHostKey: settings.sshPromptOnUnknownHostKey
        ) {
        case .failure(let err):
            AppState.shared.setStatus(err.message, severity: .error)
            return false
        case .success(let spec):
            SSHConnectionService.recordLaunchTranscript(spec: spec)
            if reuseExisting,
                let existing = sessions.first(where: {
                    if case .ssh(let s, let p) = $0.kind {
                        return s.scopeKey == spec.scopeKey && (initialRemotePath == nil || p == initialRemotePath)
                    }
                    return false
                })
            {
                switchToSession(existing)
                var ok = existing.isRunning
                if !existing.isRunning {
                    ok = startSSHSession(session: existing, spec: spec)
                }
                focusTerminal()
                return ok
            }

            let isTS = spec.badgeText == "TS-SSH"
            let tab = TerminalTabSession(
                kind: .ssh(spec: spec, initialRemotePath: initialRemotePath),
                title: spec.displayTitle,
                badgeText: spec.badgeText,
                symbolName: isTS ? "bolt.horizontal.circle" : "network",
                currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
                cols: canvasView.buffer.cols,
                rows: canvasView.buffer.rows
            )
            tab.remoteCurrentDirectory = initialRemotePath
            sessions.append(tab)
            bindSessionBufferCallbacks(tab)
            switchToSession(tab)
            let ok = startSSHSession(session: tab, spec: spec)
            focusTerminal()
            return ok
        }
    }

    public func selectSession(id: UUID) {
        guard let target = sessions.first(where: { $0.id == id }) else { return }
        switchToSession(target)
        focusTerminal()
    }

    public func selectNextSession() {
        guard sessions.count > 1,
            let curID = activeSession?.id,
            let idx = sessions.firstIndex(where: { $0.id == curID })
        else { return }
        let next = sessions[(idx + 1) % sessions.count]
        selectSession(id: next.id)
    }

    public func selectPreviousSession() {
        guard sessions.count > 1,
            let curID = activeSession?.id,
            let idx = sessions.firstIndex(where: { $0.id == curID })
        else { return }
        let prev = sessions[(idx - 1 + sessions.count) % sessions.count]
        selectSession(id: prev.id)
    }

    public func closeActiveSession() {
        guard let id = activeSession?.id else { return }
        closeSession(id: id)
    }

    public func closeOtherSessions(keeping id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        for s in sessions where s.id != id {
            s.coalescer?.cancel()
            s.coalescer = nil
            s.pty?.terminate()
            s.pty = nil
        }
        sessions.removeAll { $0.id != id }
        if let kept = sessions.first {
            switchToSession(kept)
        } else {
            syncTabBar()
        }
        onSSHSessionsChanged?()
    }

    public func closeSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let removed = sessions.remove(at: idx)
        removed.coalescer?.cancel()
        removed.coalescer = nil
        removed.pty?.terminate()
        removed.pty = nil

        if sessions.isEmpty {
            openNewLocalSession()
            return
        }
        if activeSessionID == id {
            let nextIdx = min(idx, sessions.count - 1)
            switchToSession(sessions[nextIdx])
        } else {
            syncTabBar()
        }
        onSSHSessionsChanged?()
    }

    public func terminateSession() {
        dismissCompletionPopup(restoreFocus: false)
        for s in sessions {
            s.coalescer?.cancel()
            s.coalescer = nil
            s.pty?.terminate()
            s.pty = nil
        }
        sessions.removeAll()
        activeSessionID = nil
        refreshTerminationBanner()
        syncTabBar()
        onSSHSessionsChanged?()
    }

    // MARK: - 内部会话生命周期

    private static func isLocalHostName(_ rawHost: String) -> Bool {
        LocalHostIdentity.current(tailscale: AppState.shared.tailscaleStatus).isLocalHost(rawHost)
    }

    private func bindSessionBufferCallbacks(_ tab: TerminalTabSession) {
        tab.buffer.onResponse = { [weak tab] resp in
            tab?.pty?.write(resp)
        }
        tab.buffer.onDirectoryChanged = { [weak self, weak tab] url in
            guard let self, let tab else { return }
            switch tab.kind {
            case .local:
                if let host = tab.buffer.reportedDirectoryHost,
                    !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    !Self.isLocalHostName(host)
                {
                    return
                }
                tab.currentDirectory = url
                let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
                tab.title = name
                if self.activeSession?.id == tab.id {
                    self.refreshHeaderState()
                }
                self.syncTabBar()
            case .ssh:
                let remotePath = url.path
                if !remotePath.isEmpty {
                    tab.remoteCurrentDirectory = remotePath
                    if self.activeSession?.id == tab.id {
                        self.refreshHeaderState()
                    }
                    self.syncTabBar()
                }
            case .command:
                break
            }
        }
        tab.buffer.onPromptStateChanged = { [weak self, weak tab] inPromptInput in
            guard let self, let tab else { return }
            if !inPromptInput && !tab.buffer.osc133CommandRunning {
                tab.lastExecutedCommand = nil
            }
            if self.activeSession?.id == tab.id {
                if tab.buffer.osc133CommandRunning {
                    self.clearInlineSuggestions()
                } else if inPromptInput {
                    self.refreshInlineSuggestions()
                }
            }
        }
        tab.buffer.onCommandFinished = { [weak self, weak tab] exitCode in
            guard let self, let tab else { return }
            if let pending = tab.lastExecutedCommand {
                tab.lastExecutedCommand = nil
                if let exitCode {
                    TerminalCommandMemoryStore.shared.updateLastCommandExitCode(
                        command: pending.command,
                        scopeKey: pending.scopeKey,
                        exitCode: exitCode
                    )
                }
            }
            if self.activeSession?.id == tab.id {
                self.refreshInlineSuggestions()
            }
        }
    }

    private func switchToSession(_ tab: TerminalTabSession) {
        dismissCompletionPopup(restoreFocus: false)
        if let prev = activeSession, prev.id != tab.id {
            prev.hasPendingUserInput = canvasView.hasPendingUserInput
        }
        activeSessionID = tab.id
        canvasView.buffer = tab.buffer
        canvasView.isSessionExited = tab.isExited
        canvasView.hasPendingUserInput = tab.hasPendingUserInput
        canvasView.ghostText = ""
        canvasView.resizeGridToFit()

        refreshTerminationBanner()
        syncTabBar()
        refreshHeaderState()
    }

    private func startLocalSession(session: TerminalTabSession, in directory: URL, shell: String) {
        stopSessionProcess(session)
        session.kind = .local(shellPath: shell)
        session.currentDirectory = directory
        session.badgeText = URL(fileURLWithPath: shell).lastPathComponent
        session.symbolName = "terminal"
        session.title = directory.lastPathComponent.isEmpty ? directory.path : directory.lastPathComponent
        session.terminationState = .running
        session.hasPendingUserInput = false
        session.lastExecutedCommand = nil
        session.remoteCurrentDirectory = nil
        session.tracker.reset()
        session.buffer.feed(Data("\u{1b}\u{07}\u{1b}c".utf8))
        session.buffer.clearScreenAndScrollback()

        if activeSession?.id == session.id {
            canvasView.isSessionExited = false
            canvasView.hasPendingUserInput = false
            canvasView.ghostText = ""
            refreshTerminationBanner()
        }

        let coalescer = PTYOutputCoalescer()
        session.coalescer = coalescer
        let pty = TerminalPTYSession()
        wirePTYHandlers(pty: pty, session: session, coalescer: coalescer)
        session.pty = pty

        do {
            if let override = localLaunchOverrideForTesting {
                try override(shell, directory)
            } else {
                try pty.start(
                    shell: shell,
                    workingDirectory: directory,
                    cols: session.buffer.cols,
                    rows: session.buffer.rows
                )
            }
        } catch {
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("terminal.action.startTerminal", defaultValue: "Start Terminal")
            )
            let msg = Data(
                GotooL10n.format("terminal.error.localPrefix", defaultValue: "\r\n[Gotoo Terminal] %@\r\n", mapped.message).utf8
            )
            handleSessionLaunchFailure(session: session, errorMessage: mapped.message, terminalOutput: msg)
        }
        syncTabBar()
        refreshHeaderState()
    }

    @discardableResult
    private func startSSHSession(session: TerminalTabSession, spec: SSHProcessSpec) -> Bool {
        stopSessionProcess(session)
        session.title = spec.displayTitle
        session.badgeText = spec.badgeText
        session.symbolName = (spec.badgeText == "TS-SSH") ? "bolt.horizontal.circle" : "network"
        session.terminationState = .running
        session.hasPendingUserInput = false
        session.lastExecutedCommand = nil
        session.tracker.reset()
        session.buffer.feed(Data("\u{1b}\u{07}\u{1b}c".utf8))
        session.buffer.clearScreenAndScrollback()

        if activeSession?.id == session.id {
            canvasView.isSessionExited = false
            canvasView.hasPendingUserInput = false
            canvasView.ghostText = ""
            refreshTerminationBanner()
        }

        let coalescer = PTYOutputCoalescer()
        session.coalescer = coalescer
        let pty = TerminalPTYSession()
        wirePTYHandlers(pty: pty, session: session, coalescer: coalescer)
        session.pty = pty

        let banner = Data(
            GotooL10n.format("terminal.ssh.connectingBanner", defaultValue: "[Gotoo SSH] Connecting to %@…\r\n", spec.displayTitle).utf8
        )
        session.buffer.feed(banner)
        if activeSession?.id == session.id {
            canvasView.needsDisplay = true
        }

        var started = true
        do {
            let workingDirectory = FileManager.default.homeDirectoryForCurrentUser
            if let override = processLaunchOverrideForTesting {
                try override(spec.executable, spec.arguments, workingDirectory)
            } else {
                try pty.startProcess(
                    executable: spec.executable,
                    arguments: spec.arguments,
                    workingDirectory: workingDirectory,
                    cols: session.buffer.cols,
                    rows: session.buffer.rows
                )
            }
        } catch {
            started = false
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("terminal.action.startRemote", defaultValue: "Start Remote Connection")
            )
            let msg = Data(
                GotooL10n.format("terminal.error.remotePrefix", defaultValue: "\r\n[Gotoo Remote Terminal] %@\r\n", mapped.message).utf8
            )
            handleSessionLaunchFailure(session: session, errorMessage: mapped.message, terminalOutput: msg)
            onSSHSessionUnexpectedExit?(spec.displayTitle, -1, spec.badgeText == "TS-SSH")
        }
        syncTabBar()
        refreshHeaderState()
        onSSHSessionsChanged?()
        return started
    }

    @discardableResult
    private func startCommandSession(
        session: TerminalTabSession,
        title: String,
        command: String,
        in directory: URL
    ) -> Bool {
        stopSessionProcess(session)
        session.title = title
        session.badgeText = "CMD"
        session.symbolName = "bolt.fill"
        session.currentDirectory = directory
        session.terminationState = .running
        session.hasPendingUserInput = false
        session.lastExecutedCommand = nil
        session.tracker.reset()
        session.buffer.feed(Data("\u{1b}\u{07}\u{1b}c".utf8))
        session.buffer.clearScreenAndScrollback()

        if activeSession?.id == session.id {
            canvasView.isSessionExited = false
            canvasView.hasPendingUserInput = false
            canvasView.ghostText = ""
            refreshTerminationBanner()
        }

        let coalescer = PTYOutputCoalescer()
        session.coalescer = coalescer
        let pty = TerminalPTYSession()
        wirePTYHandlers(pty: pty, session: session, coalescer: coalescer)
        session.pty = pty

        let header = Data("$ \(command)\r\n".utf8)
        session.buffer.feed(header)
        if activeSession?.id == session.id {
            canvasView.needsDisplay = true
        }

        var started = true
        do {
            if let override = processLaunchOverrideForTesting {
                try override("/bin/zsh", ["-lc", command], directory)
            } else {
                try pty.startProcess(
                    executable: "/bin/zsh",
                    arguments: ["-lc", command],
                    workingDirectory: directory,
                    cols: session.buffer.cols,
                    rows: session.buffer.rows
                )
            }
        } catch {
            started = false
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("quickLaunch.action.runCommand", defaultValue: "Run Quick Launch command")
            )
            let msg = Data("\r\n[Quick Launch] \(mapped.message)\r\n".utf8)
            handleSessionLaunchFailure(session: session, errorMessage: mapped.message, terminalOutput: msg)
            session.onExitCallback?(-1)
        }
        syncTabBar()
        refreshHeaderState()
        return started
    }

    private func handleSessionLaunchFailure(
        session: TerminalTabSession,
        errorMessage: String,
        terminalOutput: Data
    ) {
        stopSessionProcess(session)
        session.buffer.feed(terminalOutput)
        session.terminationState = .launchFailed(message: errorMessage)
        if activeSession?.id == session.id {
            canvasView.isSessionExited = true
            canvasView.ghostText = ""
            dismissCompletionPopup(restoreFocus: false)
            refreshTerminationBanner()
            canvasView.needsDisplay = true
        }
    }

    private func refreshTerminationBanner() {
        let theme = AppState.shared.resolvedTheme
        let compact = isCompactHeaderMode

        exitedRestartBtn.compactIconOnly = compact
        exitedRestartBtn.symbolName = compact ? "arrow.clockwise" : nil
        exitedRestartBtn.symbolPointSize = 10.5
        exitedRestartBtn.horizontalPadding = compact ? 5 : 8
        exitedRestartBtn.toolTip = GotooL10n.text(
            "terminal.exited.restartButtonTooltip",
            defaultValue: "Restart Session"
        )

        guard let active = activeSession else {
            exitedBanner.isHidden = true
            exitedErrorIconView.isHidden = true
            exitedRecoveryBtn.isHidden = true
            return
        }

        switch active.terminationState {
        case .running:
            exitedBanner.isHidden = true
            exitedErrorIconView.isHidden = true
            exitedRecoveryBtn.isHidden = true

        case .exited(let code):
            exitedBanner.backgroundColor = theme.surfaceRaised
            exitedBanner.borderColor = theme.hairline
            exitedBanner.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

            exitedErrorIconView.isHidden = true
            exitedLabelErrorLeadingConstraint?.isActive = false
            exitedLabelNormalLeadingConstraint?.isActive = true

            let message =
                code == 0
                ? GotooL10n.text(
                    "terminal.exited.defaultMessage",
                    defaultValue: "Terminal session ended · Press Return or click Restart"
                )
                : GotooL10n.format(
                    "terminal.exited.withCodeMessage",
                    defaultValue: "Terminal exited (code %lld) · Press Return or click Restart",
                    Int(code)
                )
            exitedLabel.stringValue = message
            exitedLabel.toolTip = message
            exitedLabel.textColor = theme.inkSecondary

            exitedRestartBtn.style = .accent
            exitedRecoveryBtn.isHidden = true
            exitedBanner.isHidden = false

        case .launchFailed(let message):
            let dangerColors = theme.chipColors(for: .danger, on: .surfaceRaised, showsDefaultHairline: true)
            exitedBanner.backgroundColor = dangerColors.background.composited(over: theme.surfaceRaised)
            exitedBanner.borderColor = dangerColors.border ?? theme.danger
            exitedBanner.borderWidth = DesignTokens.strokeRegular

            exitedErrorIconView.tintColor = dangerColors.foreground
            exitedErrorIconView.isHidden = false
            exitedLabelNormalLeadingConstraint?.isActive = false
            exitedLabelErrorLeadingConstraint?.isActive = true

            let displayMessage =
                theme.differentiateWithoutColor
                ? GotooL10n.format(
                    "terminal.launchFailed.bannerPrefix",
                    defaultValue: "Error: %@",
                    message
                )
                : message
            exitedLabel.stringValue = displayMessage
            exitedLabel.toolTip = message
            exitedLabel.textColor = dangerColors.foreground

            exitedRestartBtn.style = .accent

            let recoveryTitle: String
            let recoveryTooltip: String
            let recoverySymbol: String
            switch active.kind {
            case .local:
                recoveryTitle = GotooL10n.text(
                    "terminal.launchFailed.fallbackShellButton",
                    defaultValue: "Fallback Shell"
                )
                recoveryTooltip = GotooL10n.text(
                    "terminal.launchFailed.fallbackShellTooltip",
                    defaultValue: "Start fallback /bin/zsh session in home directory"
                )
                recoverySymbol = "terminal"
            case .ssh, .command:
                recoveryTitle = GotooL10n.text(
                    "terminal.launchFailed.openExternalButton",
                    defaultValue: "Open External"
                )
                recoveryTooltip = GotooL10n.text(
                    "terminal.launchFailed.openExternalTooltip",
                    defaultValue: "Open session in external terminal"
                )
                recoverySymbol = "arrow.up.forward.app"
            }

            exitedRecoveryBtn.style = .neutral
            exitedRecoveryBtn.title = recoveryTitle
            exitedRecoveryBtn.toolTip = recoveryTooltip
            exitedRecoveryBtn.compactIconOnly = compact
            exitedRecoveryBtn.symbolName = compact ? recoverySymbol : nil
            exitedRecoveryBtn.symbolPointSize = 10.5
            exitedRecoveryBtn.horizontalPadding = compact ? 5 : 8
            exitedRecoveryBtn.isHidden = false
            exitedBanner.isHidden = false
        }

        exitedRestartBtn.invalidateIntrinsicContentSize()
        exitedRecoveryBtn.invalidateIntrinsicContentSize()
        exitedRestartBtn.needsDisplay = true
        exitedRecoveryBtn.needsDisplay = true
        exitedBanner.needsLayout = true
    }

    private func wirePTYHandlers(pty: TerminalPTYSession, session: TerminalTabSession, coalescer: PTYOutputCoalescer) {
        pty.onOutput = { [weak self, weak session, weak coalescer] data in
            coalescer?.enqueue(data) { [weak self, weak session] chunk in
                guard let self, let session else { return }
                if self.activeSession?.id == session.id {
                    self.canvasView.feedOutput(chunk)
                    if TerminalInputLineTracker.isSensitivePromptLine(session.buffer.currentCursorLineText()) {
                        self.clearInlineSuggestions()
                    }
                } else {
                    session.buffer.feed(chunk)
                }
            }
        }
        pty.onExit = { [weak self, weak session, weak pty] code in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session, session.pty === pty else { return }
                session.terminationState = .exited(code: code)
                if case .command = session.kind {
                    let statusLine = String(
                        format: GotooL10n.text(
                            "quickLaunch.terminal.exitStatusLine",
                            defaultValue: "\r\n[Quick Launch] Process exited with status %d\r\n"
                        ),
                        code
                    )
                    if self.activeSession?.id == session.id {
                        self.canvasView.feedOutput(Data(statusLine.utf8))
                    } else {
                        session.buffer.feed(Data(statusLine.utf8))
                    }
                }
                if self.activeSession?.id == session.id {
                    self.canvasView.isSessionExited = true
                    self.canvasView.ghostText = ""
                    self.dismissCompletionPopup(restoreFocus: false)
                    self.refreshTerminationBanner()
                    self.refreshHeaderState()
                }
                self.syncTabBar()
                self.onSSHSessionsChanged?()
                if let spec = session.sshSpec, code != 0 {
                    self.onSSHSessionUnexpectedExit?(spec.displayTitle, code, spec.badgeText == "TS-SSH")
                }
                session.onExitCallback?(code)
            }
        }
    }

    private func stopSessionProcess(_ session: TerminalTabSession) {
        session.coalescer?.cancel()
        session.coalescer = nil
        session.pty?.terminate()
        session.pty = nil
    }

    private func changeDirectoryIfSafe(session: TerminalTabSession, to directory: URL) {
        guard case .local(let shellPath) = session.kind, let pty = session.pty, pty.isRunning else { return }
        if session.currentDirectory.standardizedFileURL.path == directory.standardizedFileURL.path {
            return
        }
        let pending = (activeSession?.id == session.id) ? canvasView.hasPendingUserInput : session.hasPendingUserInput
        guard pty.isShellIdleAtPrompt && !pending else {
            return
        }
        guard let cdCommand = TerminalService.safeChangeDirectoryCommand(for: directory.path, shellPath: shellPath) else {
            AppState.shared.setStatus(
                GotooL10n.text(
                    "terminal.status.pathHasControlChars",
                    defaultValue: "Directory path contains control characters; skipped auto-follow (click Sync to switch safely)"
                ),
                severity: .info
            )
            return
        }
        pty.write(cdCommand)
        session.currentDirectory = directory
        session.title = directory.lastPathComponent.isEmpty ? directory.path : directory.lastPathComponent
        syncTabBar()
        refreshHeaderState()
    }

    @objc private func restartFromBanner() {
        restartSession()
    }

    @objc private func recoverFromBanner() {
        guard let active = activeSession else { return }
        guard case .launchFailed = active.terminationState else { return }
        switch active.kind {
        case .local:
            dismissCompletionPopup(restoreFocus: false)
            canvasView.clearTerminal()
            let fallbackDir = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            startLocalSession(session: active, in: fallbackDir, shell: "/bin/zsh")
            focusTerminal()
        case .ssh, .command:
            openActiveInExternalTerminal()
        }
    }

    public func syncToTargetDirectory() {
        let dir = targetActiveDirectory ?? activeSession?.currentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        guard let active = activeSession else {
            openNewLocalSession(in: dir)
            return
        }
        guard case .local(let sessionShellPath) = active.kind else {
            openNewLocalSession(in: dir)
            return
        }
        if !active.isRunning {
            let shell = TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
            startLocalSession(session: active, in: dir, shell: shell)
            focusTerminal()
            return
        }
        guard let pty = active.pty else { return }
        if pty.isShellIdleAtPrompt {
            if let cdCommand = TerminalService.safeChangeDirectoryCommand(for: dir.path, shellPath: sessionShellPath) {
                pty.write(cdCommand)
                active.currentDirectory = dir
                active.title = dir.lastPathComponent.isEmpty ? dir.path : dir.lastPathComponent
                canvasView.hasPendingUserInput = false
                active.hasPendingUserInput = false
                syncTabBar()
                refreshHeaderState()
            } else {
                startLocalSession(session: active, in: dir, shell: sessionShellPath)
            }
        } else {
            AppState.shared.setStatus(
                GotooL10n.text(
                    "terminal.status.foregroundTaskRunning",
                    defaultValue: "A foreground task is running in the terminal; wait for it to finish before syncing directory"
                ),
                severity: .info
            )
        }
        focusTerminal()
    }

    public func restartSession() {
        guard let active = activeSession else {
            let dir = targetActiveDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            openNewLocalSession(in: dir)
            return
        }
        dismissCompletionPopup(restoreFocus: false)
        canvasView.clearTerminal()
        switch active.kind {
        case .local:
            let dir = targetActiveDirectory ?? active.currentDirectory
            let shell = TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
            startLocalSession(session: active, in: dir, shell: shell)
        case .ssh(let spec, let initialRemotePath):
            active.remoteCurrentDirectory = initialRemotePath
            startSSHSession(session: active, spec: spec)
        case .command(let title, let command):
            startCommandSession(session: active, title: title, command: command, in: active.currentDirectory)
        }
        focusTerminal()
    }

    private func openActiveInExternalTerminal() {
        if let spec = activeSession?.sshSpec {
            onOpenExternalSSH?(spec)
            return
        }
        let dir = targetActiveDirectory ?? activeSession?.currentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        onOpenInExternalTerminal?(dir)
    }

    private func jumpToSFTPFromActiveSession() {
        guard var cfg = activeSession?.sftpConfig else { return }
        if let remoteDir = activeSession?.remoteCurrentDirectory, !remoteDir.isEmpty {
            cfg.basePath = remoteDir
        }
        onOpenSFTPForSSH?(cfg)
    }

    private func syncTabBar() {
        let showTabs = sessions.count >= 2
        tabBarView.isHidden = !showTabs
        tabBarHeightConstraint?.constant = showTabs ? 26 : 0
        if showTabs {
            let items = sessions.map { s in
                let detail: String
                switch s.kind {
                case .local:
                    detail = s.currentDirectory.path
                case .ssh(let spec, _):
                    if let rDir = s.remoteCurrentDirectory, !rDir.isEmpty {
                        detail = "\(spec.displayTitle) · \(rDir)"
                    } else {
                        detail = spec.externalCommandLine
                    }
                case .command(_, let command):
                    detail = "\(s.currentDirectory.path) · \(command)"
                }
                return TerminalSessionTabItem(
                    id: s.id,
                    title: s.title,
                    symbolName: s.symbolName,
                    isRunning: s.isRunning,
                    isRemote: s.isRemote,
                    tooltipDetail: detail
                )
            }
            tabBarView.updateSessions(items, activeID: activeSession?.id)
        }
        needsLayout = true
    }

    private func refreshHeaderState() {
        let theme = AppState.shared.resolvedTheme
        let active = activeSession
        let running = active?.isRunning == true
        let isRemote = active?.isRemote == true
        let cue = DesignTokens.terminalStateCue(isRunning: running, isRemote: isRemote)
        let statusTint = running ? (isRemote ? theme.accent : theme.success) : theme.inkTertiary
        currentStatusSymbolName = cue.symbolName
        if let img = NSImage(systemSymbolName: cue.symbolName, accessibilityDescription: cue.accessibilityLabel) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            statusIconView.image = configured
        } else {
            statusIconView.image = nil
        }
        statusIconView.contentTintColor = statusTint
        statusIconView.toolTip = cue.tooltip
        statusIconView.setAccessibilityLabel(cue.accessibilityLabel)

        statusStateLabel.stringValue = cue.shortLabel
        statusStateLabel.textColor = running ? statusTint : theme.inkSecondary
        statusStateLabel.toolTip = cue.tooltip
        statusStateLabel.isHidden = isCompactHeaderMode || !theme.differentiateWithoutColor
        folderLabel.isHidden = isCompactHeaderMode

        if let active {
            switch active.kind {
            case .local:
                folderLabel.stringValue = active.title
                folderLabel.toolTip = active.currentDirectory.path
                shellBadge.title = active.badgeText
                syncDirBtn.isHidden = false
                sftpJumpBtn.isHidden = true
                sftpJumpBtn.toolTip = GotooL10n.text(
                    "terminal.header.openSFTPTooltip",
                    defaultValue: "Open SFTP Directory in File Pane"
                )
            case .ssh(let spec, _):
                folderLabel.stringValue = spec.displayTitle
                if let remoteDir = active.remoteCurrentDirectory, !remoteDir.isEmpty {
                    folderLabel.toolTip = "\(spec.externalCommandLine) · \(remoteDir)"
                    sftpJumpBtn.toolTip = GotooL10n.format(
                        "terminal.header.openSFTPTooltipWithPath",
                        defaultValue: "Open SFTP Directory in File Pane (%@)",
                        remoteDir
                    )
                } else {
                    folderLabel.toolTip = spec.externalCommandLine
                    sftpJumpBtn.toolTip = GotooL10n.text(
                        "terminal.header.openSFTPTooltip",
                        defaultValue: "Open SFTP Directory in File Pane"
                    )
                }
                shellBadge.title = spec.badgeText
                syncDirBtn.isHidden = true
                sftpJumpBtn.isHidden = (spec.sftpConfig == nil)
            case .command(let title, let command):
                folderLabel.stringValue = title
                folderLabel.toolTip = "\(active.currentDirectory.path) · \(command)"
                shellBadge.title = active.badgeText
                syncDirBtn.isHidden = true
                sftpJumpBtn.isHidden = true
            }
        } else {
            let displayDir = targetActiveDirectory
            folderLabel.stringValue =
                displayDir?.lastPathComponent.isEmpty == false
                ? displayDir!.lastPathComponent
                : GotooL10n.text("terminal.title", defaultValue: "Embedded Terminal")
            folderLabel.toolTip = displayDir?.path
            shellBadge.title =
                URL(fileURLWithPath: TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)).lastPathComponent
            syncDirBtn.isHidden = false
            sftpJumpBtn.isHidden = true
            sftpJumpBtn.toolTip = GotooL10n.text(
                "terminal.header.openSFTPTooltip",
                defaultValue: "Open SFTP Directory in File Pane"
            )
        }

        let needsSync: Bool
        if let active, case .local = active.kind,
            let t = targetActiveDirectory?.standardizedFileURL.path
        {
            needsSync = (t != active.currentDirectory.standardizedFileURL.path)
        } else {
            needsSync = false
        }
        syncDirBtn.isToggledOn = needsSync
        syncDirBtn.toolTip =
            needsSync
            ? GotooL10n.format(
                "terminal.header.syncToFolder",
                defaultValue: "Sync to %@",
                targetActiveDirectory?.lastPathComponent ?? ""
            )
            : GotooL10n.text("terminal.header.synced", defaultValue: "Directory Synced")
        shellBadge.needsDisplay = true
    }

    // MARK: - 连接器下拉菜单（本地 / Tailscale / SSH Config / 已存服务器）

    @objc private func connectorBadgeClicked() {
        showConnectorMenu(anchoredTo: shellBadge)
    }

    private func showConnectorMenu(anchoredTo anchorView: NSView) {
        menuActionTargets.removeAll()
        let menu = NSMenu()

        func makeItem(_ title: String, symbol: String? = nil, key: String = "", mods: NSEvent.ModifierFlags = [], handler: @escaping @MainActor () -> Void)
            -> NSMenuItem
        {
            let trampoline = MenuActionTrampoline(handler: handler)
            menuActionTargets.append(trampoline)
            let item = NSMenuItem(title: title, action: #selector(MenuActionTrampoline.fire), keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = trampoline
            if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                item.image = img
            }
            return item
        }

        let newLocal = makeItem(
            GotooL10n.text("terminal.connector.newLocalTab", defaultValue: "New Local Terminal Tab"),
            symbol: "terminal"
        ) { [weak self] in
            self?.openNewLocalSession()
        }
        newLocal.applyShortcut(.newTerminalSession)
        menu.addItem(newLocal)

        let quickSSH = makeItem(
            GotooL10n.text("terminal.connector.sshQuickConnect", defaultValue: "SSH Quick Connect…"),
            symbol: "bolt.shield"
        ) { [weak self] in
            self?.onRequestQuickConnectSSH?()
        }
        quickSSH.applyShortcut(.sshQuickConnect)
        menu.addItem(quickSSH)

        // Tailscale 节点（自动过滤本机与同机伴生节点）
        let tsStatus = AppState.shared.tailscaleStatus
        let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
        menu.addItem(.separator())
        let tsHeader = NSMenuItem(
            title: GotooL10n.text("terminal.connector.tailscaleServers", defaultValue: "Tailscale Servers"),
            action: nil,
            keyEquivalent: ""
        )
        tsHeader.isEnabled = false
        menu.addItem(tsHeader)

        if tsStatus.state.isRunning {
            let remotePeers = tsStatus.peers.filter { !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0) }
            if remotePeers.isEmpty {
                let emptyItem = NSMenuItem(
                    title: "  "
                        + GotooL10n.text(
                            "terminal.connector.noTailscaleDevices",
                            defaultValue: "No Tailscale devices available"
                        ),
                    action: nil,
                    keyEquivalent: ""
                )
                emptyItem.isEnabled = false
                menu.addItem(emptyItem)
            } else {
                for node in remotePeers.prefix(12) {
                    let statusTag =
                        node.isOnline
                        ? (node.supportsTailscaleSSH
                            ? "TS-SSH"
                            : (node.ipv4 ?? GotooL10n.text("common.online", defaultValue: "Online")))
                        : GotooL10n.text("common.offline", defaultValue: "Offline")
                    let item = makeItem("  \(node.hostName)  (\(statusTag))", symbol: node.symbolName) { [weak self] in
                        self?.openSSHSession(
                            target: .tailscaleNode(node, username: nil, useTailscaleSSH: node.supportsTailscaleSSH)
                        )
                    }
                    item.isEnabled = node.isOnline
                    menu.addItem(item)
                }
            }
        } else {
            let statusItem = makeItem(
                "  "
                    + GotooL10n.format(
                        "terminal.connector.openTailscale",
                        defaultValue: "%@ · Open Tailscale",
                        tsStatus.state.statusDescription
                    ),
                symbol: "exclamationmark.triangle"
            ) {
                _ = TailscaleService.openTailscaleApp()
            }
            menu.addItem(statusItem)
        }
        menu.addItem(
            makeItem(
                "  "
                    + GotooL10n.text(
                        "terminal.connector.refreshTailscale",
                        defaultValue: "Refresh Tailscale Status"
                    ),
                symbol: "arrow.clockwise"
            ) { [weak self] in
                self?.onRefreshTailscale?()
            })

        // 已保存 SSH/SFTP 服务器
        let sshServers = AppState.shared.settings.savedServers.filter { $0.kind == .ssh || $0.kind == .sftp }
        if !sshServers.isEmpty {
            menu.addItem(.separator())
            let srvHeader = NSMenuItem(
                title: GotooL10n.text("terminal.connector.savedServers", defaultValue: "Saved Servers (SSH)"),
                action: nil,
                keyEquivalent: ""
            )
            srvHeader.isEnabled = false
            menu.addItem(srvHeader)
            for srv in sshServers.prefix(12) {
                let item = makeItem("  \(srv.name)  (\(srv.host))", symbol: "server.rack") { [weak self] in
                    self?.openSSHSession(target: .savedServer(srv))
                }
                menu.addItem(item)
            }
        }

        // ~/.ssh/config 主机（自动过滤本机与本地 VM）
        let cfgHosts = AppState.shared.sshConfigHosts.filter {
            !localIdentity.shouldExcludeFromRemoteDiscovery(sshConfigHost: $0)
        }
        if AppState.shared.settings.showSSHConfigHosts && !cfgHosts.isEmpty {
            menu.addItem(.separator())
            let cfgHeader = NSMenuItem(
                title: GotooL10n.text("terminal.connector.sshConfigHosts", defaultValue: "~/.ssh/config Hosts"),
                action: nil,
                keyEquivalent: ""
            )
            cfgHeader.isEnabled = false
            menu.addItem(cfgHeader)
            for entry in cfgHosts.prefix(10) {
                let item = makeItem("  \(entry.alias)  (\(entry.subtitle))", symbol: "terminal.fill") { [weak self] in
                    self?.openSSHSession(target: .sshConfigHost(entry))
                }
                menu.addItem(item)
            }
            if cfgHosts.count > 10 {
                let moreItem = NSMenuItem(
                    title: "  "
                        + GotooL10n.format(
                            "terminal.connector.moreSSHHosts",
                            defaultValue: "More SSH Hosts (%lld)",
                            cfgHosts.count - 10
                        ),
                    action: nil,
                    keyEquivalent: ""
                )
                let subMenu = NSMenu()
                for entry in cfgHosts.dropFirst(10) {
                    subMenu.addItem(
                        makeItem("\(entry.alias) (\(entry.subtitle))", symbol: "terminal.fill") { [weak self] in
                            self?.openSSHSession(target: .sshConfigHost(entry))
                        })
                }
                moreItem.submenu = subMenu
                menu.addItem(moreItem)
            }
        }

        let origin = NSPoint(x: 0, y: anchorView.bounds.height + 2)
        menu.popUp(positioning: nil, at: origin, in: anchorView)
    }

    // MARK: - 自动补全（幽灵文字 + 轻量候选浮层 + ⌃R 历史搜索）

    private func isSessionTUIOccupied(_ session: TerminalTabSession) -> Bool {
        if session.buffer.usingAlternateScreen { return true }
        switch session.kind {
        case .local:
            if session.pty?.isShellIdleAtPrompt == false { return true }
            return session.buffer.osc133CommandRunning
        case .ssh:
            return session.buffer.osc133CommandRunning
        case .command:
            return true
        }
    }

    private func isSessionPromptReadyForMemory(_ session: TerminalTabSession) -> Bool {
        guard !session.isExited, !session.buffer.usingAlternateScreen else { return false }
        switch session.kind {
        case .local:
            return session.pty?.isShellIdleAtPrompt == true && !session.buffer.osc133CommandRunning
        case .ssh:
            return !session.buffer.osc133CommandRunning
        case .command:
            return false
        }
    }

    public func openHistorySearch() {
        guard let active = activeSession, !active.isExited, !isSessionTUIOccupied(active) else { return }
        isHistoryPopupOpen = true
        historyLimitToScope = true
        canvasView.ghostText = ""
        let initialQuery = active.tracker.lineBuffer
        let results = TerminalCommandMemoryStore.shared.fuzzySearch(
            query: initialQuery,
            scopeKey: active.scopeKey,
            limit: 30
        )
        currentSuggestions = results
        selectedSuggestionIndex = 0
        completionPopup.configure(
            mode: .historySearch,
            suggestions: results,
            selectedIndex: 0,
            limitToCurrentScope: true,
            scopeLabel: active.scopeDisplayLabel
        )
        completionPopup.isHidden = false
        positionCompletionPopup()
        completionPopup.beginHistorySearch(
            initialQuery: initialQuery,
            scopeLabel: active.scopeDisplayLabel,
            limitToCurrentScope: true
        )
    }

    private func refreshHistorySearchResults(query: String, limitToScope: Bool) {
        guard let active = activeSession else { return }
        historyLimitToScope = limitToScope
        let results = TerminalCommandMemoryStore.shared.fuzzySearch(
            query: query,
            scopeKey: limitToScope ? active.scopeKey : nil,
            limit: 30
        )
        currentSuggestions = results
        selectedSuggestionIndex = 0
        completionPopup.configure(
            mode: .historySearch,
            suggestions: results,
            selectedIndex: 0,
            limitToCurrentScope: limitToScope,
            scopeLabel: active.scopeDisplayLabel
        )
        positionCompletionPopup()
    }

    private func interceptTerminalKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        // ⌃⇧T：新建终端标签（在焦点位于终端内部时直接响应）
        if AppState.shared.binding(for: .newTerminalSession).matches(event: event) {
            openNewLocalSession()
            return true
        }

        // ⌃Tab / ⌃⇧Tab 在多个终端标签间快速切换（>=2 标签时）
        if sessions.count >= 2 && mods.contains(.control) && event.keyCode == 48 {
            if mods.contains(.shift) {
                selectPreviousSession()
            } else {
                selectNextSession()
            }
            return true
        }

        guard let active = activeSession else { return false }

        // TUI / 全屏交替屏 / 前台非空闲命令运行期间，严禁拦截终端键盘输入（确保 vim/fzf/htop/less/tmux 正常使用）
        if isSessionTUIOccupied(active) {
            return false
        }

        // ⌃R：打开历史模糊搜索浮层
        if mods == [.control] && chars == "r" {
            openHistorySearch()
            return true
        }

        // 当行内幽灵补全或自动候选浮层激活时的热键拦截（绝不劫持 Tab 和普通 ↑/↓）
        let hasGhost = !canvasView.ghostText.isEmpty
        let hasInlinePopup = !completionPopup.isHidden && !isHistoryPopupOpen

        if event.keyCode == 53 && (hasGhost || hasInlinePopup) {  // Esc 仅关闭建议
            active.tracker.isDismissedByEscape = true
            clearInlineSuggestions()
            return true
        }

        // → (无修饰键) 接受当前完整幽灵后缀
        if event.keyCode == 124 && mods.isEmpty && hasGhost && active.tracker.isCursorAtEnd {
            acceptGhostSuffix(canvasView.ghostText)
            return true
        }

        // ⌥→ 逐词接受幽灵后缀
        if event.keyCode == 124 && mods == [.option] && hasGhost && active.tracker.isCursorAtEnd {
            let chunk = TerminalInputLineTracker.nextWordChunk(from: canvasView.ghostText)
            if !chunk.isEmpty {
                acceptGhostSuffix(chunk)
                return true
            }
        }

        if hasInlinePopup && !currentSuggestions.isEmpty {
            // ⌃N / ⌥↓ 下一条；⌃P / ⌥↑ 上一条
            if (mods == [.control] && chars == "n") || (mods == [.option] && event.keyCode == 125) {
                selectedSuggestionIndex = (selectedSuggestionIndex + 1) % currentSuggestions.count
                completionPopup.moveSelection(delta: 1)
                syncGhostToSelectedSuggestion()
                return true
            }
            if (mods == [.control] && chars == "p") || (mods == [.option] && event.keyCode == 126) {
                selectedSuggestionIndex = (selectedSuggestionIndex - 1 + currentSuggestions.count) % currentSuggestions.count
                completionPopup.moveSelection(delta: -1)
                syncGhostToSelectedSuggestion()
                return true
            }
            // ⌥↵ 补全并立即执行
            if mods == [.option] && (event.keyCode == 36 || event.keyCode == 76) {
                if let item = currentSuggestions[safe: selectedSuggestionIndex] {
                    applySelectedSuggestion(item, executeNow: true)
                    return true
                }
            }
        }

        return false
    }

    private func handleTerminalCommittedText(_ text: String) {
        guard let active = activeSession else { return }
        let cursorLine = active.buffer.currentCursorLineText()
        active.tracker.insertText(text, currentPromptLine: cursorLine)
        refreshInlineSuggestions()
    }

    private func handleTerminalControlEvent(_ event: TerminalInputControlEvent) {
        guard let active = activeSession else { return }
        switch event {
        case .newline:
            let promptLine = active.buffer.currentCursorLineText()
            if let committed = active.tracker.commitLine(currentPromptLine: promptLine),
                AppState.shared.settings.embeddedTerminalAutocompleteEnabled,
                isSessionPromptReadyForMemory(active)
            {
                let scope = active.scopeKey
                TerminalCommandMemoryStore.shared.record(command: committed, scopeKey: scope)
                active.lastExecutedCommand = (command: committed, scopeKey: scope)
            } else {
                active.lastExecutedCommand = nil
            }
            clearInlineSuggestions()
        case .interruptOrEOF:
            active.lastExecutedCommand = nil
            active.tracker.handleControl(event)
            refreshInlineSuggestions()
        default:
            active.tracker.handleControl(event)
            refreshInlineSuggestions()
        }
    }

    private func refreshInlineSuggestions() {
        guard let active = activeSession,
            !active.isExited,
            !isHistoryPopupOpen,
            AppState.shared.settings.embeddedTerminalAutocompleteEnabled,
            !active.buffer.usingAlternateScreen,
            !active.buffer.osc133CommandRunning,
            active.tracker.canShowSuggestions
        else {
            clearInlineSuggestions()
            return
        }

        if case .local = active.kind, active.pty?.isShellIdleAtPrompt == false {
            clearInlineSuggestions()
            return
        }

        if TerminalInputLineTracker.isSensitivePromptLine(active.buffer.currentCursorLineText()) {
            clearInlineSuggestions()
            return
        }

        let suggestions = TerminalCommandMemoryStore.shared.prefixSuggestions(
            for: active.tracker.lineBuffer,
            scopeKey: active.scopeKey,
            limit: 5
        )
        guard !suggestions.isEmpty else {
            clearInlineSuggestions()
            return
        }

        currentSuggestions = suggestions
        selectedSuggestionIndex = 0
        syncGhostToSelectedSuggestion()

        if AppState.shared.settings.embeddedTerminalShowSuggestionPopup && active.tracker.lineBuffer.count >= 2 {
            completionPopup.configure(
                mode: .inlineSuggestions,
                suggestions: suggestions,
                selectedIndex: 0,
                limitToCurrentScope: true,
                scopeLabel: active.scopeDisplayLabel
            )
            completionPopup.isHidden = false
            positionCompletionPopup()
        } else {
            completionPopup.isHidden = true
        }
    }

    private func syncGhostToSelectedSuggestion() {
        guard let active = activeSession,
            let item = currentSuggestions[safe: selectedSuggestionIndex],
            item.command.count > active.tracker.lineBuffer.count
        else {
            canvasView.ghostText = ""
            return
        }
        let suffixStart = item.command.index(item.command.startIndex, offsetBy: active.tracker.lineBuffer.count)
        canvasView.ghostText = String(item.command[suffixStart...])
    }

    private func acceptGhostSuffix(_ suffix: String) {
        guard let active = activeSession, let pty = active.pty, pty.isRunning, !suffix.isEmpty else { return }
        pty.write(suffix)
        active.tracker.acceptSuffix(suffix)
        canvasView.hasPendingUserInput = true
        refreshInlineSuggestions()
    }

    private func applySelectedSuggestion(_ item: TerminalCommandSuggestion, executeNow: Bool) {
        guard let active = activeSession, let pty = active.pty, pty.isRunning else {
            dismissCompletionPopup(restoreFocus: true)
            return
        }

        let currentInput = active.tracker.lineBuffer
        let remaining: String
        if !currentInput.isEmpty && item.command.lowercased().hasPrefix(currentInput.lowercased()) {
            let start = item.command.index(item.command.startIndex, offsetBy: currentInput.count)
            remaining = String(item.command[start...])
            if !remaining.isEmpty {
                pty.write(remaining)
            }
        } else {
            if !currentInput.isEmpty {
                pty.write("\u{15}")
            }
            pty.write(item.command)
        }

        dismissCompletionPopup(restoreFocus: true)

        if executeNow {
            let canRecord = isSessionPromptReadyForMemory(active)
            pty.write("\r")
            active.tracker.reset()
            canvasView.hasPendingUserInput = false
            if AppState.shared.settings.embeddedTerminalAutocompleteEnabled && canRecord {
                let scope = active.scopeKey
                TerminalCommandMemoryStore.shared.record(command: item.command, scopeKey: scope)
                active.lastExecutedCommand = (command: item.command, scopeKey: scope)
            } else {
                active.lastExecutedCommand = nil
            }
        } else {
            active.tracker.replaceLine(with: item.command)
            canvasView.hasPendingUserInput = true
            refreshInlineSuggestions()
        }
    }

    private func deleteSuggestionFromMemory(_ item: TerminalCommandSuggestion) {
        guard let active = activeSession else { return }
        TerminalCommandMemoryStore.shared.delete(command: item.command, scopeKey: historyLimitToScope ? active.scopeKey : nil)
        refreshHistorySearchResults(query: completionPopup.searchQuery, limitToScope: historyLimitToScope)
    }

    private func clearInlineSuggestions() {
        canvasView.ghostText = ""
        currentSuggestions = []
        selectedSuggestionIndex = 0
        if !isHistoryPopupOpen {
            completionPopup.isHidden = true
        }
    }

    private func dismissCompletionPopup(restoreFocus: Bool) {
        isHistoryPopupOpen = false
        completionPopup.isHidden = true
        canvasView.ghostText = ""
        if restoreFocus {
            focusTerminal()
        }
    }

    private func positionCompletionPopup() {
        guard !completionPopup.isHidden else { return }
        let containerW = cardContainer.bounds.width
        let containerH = cardContainer.bounds.height
        guard containerW > 40 && containerH > 40 else { return }

        let desiredH = completionPopup.preferredHeight()
        let maxW = max(180, containerW - 16)
        let popupW = isHistoryPopupOpen ? maxW : min(maxW, 380)

        if isHistoryPopupOpen {
            let topY = canvasView.frame.minY + 10
            let availH = max(80, containerH - topY - 10)
            let h = min(desiredH, availH)
            completionPopup.frame = NSRect(x: floor((containerW - popupW) / 2), y: topY, width: popupW, height: h)
            return
        }

        let cursorInCard = canvasView.convert(canvasView.cursorScreenRect(), to: cardContainer)
        let spaceBelow = containerH - cursorInCard.maxY - 8
        let spaceAbove = cursorInCard.minY - canvasView.frame.minY - 6
        let y: CGFloat
        let h: CGFloat
        if spaceBelow >= desiredH || spaceBelow >= spaceAbove {
            h = min(desiredH, max(60, spaceBelow))
            y = cursorInCard.maxY + 4
        } else {
            h = min(desiredH, max(60, spaceAbove))
            y = max(canvasView.frame.minY + 4, cursorInCard.minY - h - 4)
        }
        let x = max(8, min(cursorInCard.minX, containerW - popupW - 8))
        completionPopup.frame = NSRect(x: floor(x), y: floor(y), width: floor(popupW), height: floor(h))
    }

    internal func showCompletionPopupForTesting(
        mode: TerminalCompletionPopupView.Mode,
        suggestions: [TerminalCommandSuggestion],
        limitToCurrentScope: Bool = true,
        scopeLabel: String = "Gotoo"
    ) {
        isHistoryPopupOpen = (mode == .historySearch)
        currentSuggestions = suggestions
        selectedSuggestionIndex = 0
        completionPopup.isHidden = false
        completionPopup.configure(
            mode: mode,
            suggestions: suggestions,
            selectedIndex: 0,
            limitToCurrentScope: limitToCurrentScope,
            scopeLabel: scopeLabel
        )
        positionCompletionPopup()
    }
}

@MainActor
private final class MenuActionTrampoline: NSObject {
    private let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    @objc func fire() {
        handler()
    }
}
