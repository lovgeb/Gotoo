import AppKit
import CoreText
import Foundation

// MARK: - 内置交互式终端画布（渲染 + 键盘 + 中文 IME + 选区拷贝粘贴 + 文件拖入）

@MainActor
public final class TerminalCanvasView: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {

    public let buffer = TerminalScreenBuffer(cols: 80, rows: 24)

    public var onSendBytes: ((String) -> Void)?
    public var onGridSizeChanged: ((Int, Int) -> Void)?
    public var onFontSizeDelta: ((CGFloat) -> Void)?
    public var onOpenExternalRequested: (() -> Void)?
    public var onRestartRequested: (() -> Void)?
    public var onEnterWhenExited: (() -> Void)?

    public var isSessionExited: Bool = false {
        didSet { needsDisplay = true }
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
                needsDisplay = true
            }
        }
    }

    public var currentRegularFont: NSFont { regularFont }
    public var currentBoldFont: NSFont { boldFont }

    private var regularFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var boldFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    private var cellWidth: CGFloat = 7.5
    private var cellHeight: CGFloat = 17.0
    private var fontAscent: CGFloat = 12.0
    private var glyphDrawOffsetY: CGFloat = 1.5

    private let insetX: CGFloat = 8
    private let insetY: CGFloat = 6

    private var scrollOffset: Int = 0
    private var scrollRemainderY: CGFloat = 0

    private var selectionAnchor: TerminalPosition?
    private var selectionEnd: TerminalPosition?
    private var isDraggingSelection = false

    private var cursorBlinkOn = true
    nonisolated(unsafe) private var blinkTimer: Timer?

    private var markedTextStorage = NSMutableAttributedString()
    private var markedRangeValue = NSRange(location: NSNotFound, length: 0)
    private var selectedRangeValue = NSRange(location: 0, length: 0)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        recomputeMetrics()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        blinkTimer?.invalidate()
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            startBlinkTimer()
            needsDisplay = true
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            stopBlinkTimer()
            needsDisplay = true
        }
        return ok
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopBlinkTimer()
        } else if window?.firstResponder === self {
            startBlinkTimer()
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeGridToFit()
    }

    public func feedOutput(_ data: Data) {
        let wasAtBottom = (scrollOffset == 0)
        buffer.feed(data)
        if wasAtBottom {
            scrollOffset = 0
        } else {
            scrollOffset = min(scrollOffset, maxScrollOffset)
        }
        needsDisplay = true
    }

    public func clearTerminal() {
        buffer.clearScreenAndScrollback()
        scrollOffset = 0
        clearSelection()
        hasPendingUserInput = false
        needsDisplay = true
    }

    public func scrollToBottom() {
        if scrollOffset != 0 {
            scrollOffset = 0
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

    private func startBlinkTimer() {
        blinkTimer?.invalidate()
        cursorBlinkOn = true
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.58, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isFocused else { return }
                self.cursorBlinkOn.toggle()
                self.needsDisplay = true
            }
        }
    }

    private func stopBlinkTimer() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        cursorBlinkOn = true
    }

    private func resetBlink() {
        cursorBlinkOn = true
        if isFocused {
            startBlinkTimer()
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
    }

    private func resizeGridToFit() {
        guard bounds.width > 40 && bounds.height > 40 else { return }
        let availW = max(80, bounds.width - insetX * 2)
        let availH = max(50, bounds.height - insetY * 2)
        let newCols = max(10, Int(floor(availW / cellWidth)))
        let newRows = max(4, Int(floor(availH / cellHeight)))
        if newCols != buffer.cols || newRows != buffer.rows {
            buffer.resize(cols: newCols, rows: newRows)
            scrollOffset = min(scrollOffset, maxScrollOffset)
            onGridSizeChanged?(newCols, newRows)
            needsDisplay = true
        }
    }

    // MARK: - 颜色解析

    private func resolveColor(_ color: TerminalColor, isForeground: Bool, theme: ResolvedTheme) -> NSColor {
        switch color {
        case .defaultForeground:
            return theme.inkPrimary
        case .defaultBackground:
            return theme.surfaceBackground
        case .ansi(let idx):
            return Self.ansiColor(index: idx, isDark: theme.isDark)
        case .palette256(let idx):
            if idx < 16 {
                return Self.ansiColor(index: idx, isDark: theme.isDark)
            } else if idx < 232 {
                let cube = Int(idx) - 16
                let r = cube / 36
                let g = (cube % 36) / 6
                let b = cube % 6
                let level: (Int) -> CGFloat = { $0 == 0 ? 0 : CGFloat(55 + $0 * 40) / 255.0 }
                return NSColor(srgbRed: level(r), green: level(g), blue: level(b), alpha: 1)
            } else {
                let gray = CGFloat(8 + (Int(idx) - 232) * 10) / 255.0
                return NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
            }
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1)
        }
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

    // MARK: - 绘制

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let bgColor = theme.surfaceBackground
        bgColor.setFill()
        bounds.fill()

        let totalLines = buffer.totalLineCount
        let startLine = max(0, totalLines - buffer.rows - scrollOffset)
        let selRange = normalizedSelectionRange()

        // 1. 先绘制单元格背景、选区背景与文本
        for visualRow in 0..<buffer.rows {
            let lineIdx = startLine + visualRow
            guard lineIdx < totalLines else { continue }
            let rowCells = buffer.rowCells(atCombinedIndex: lineIdx)
            let y = insetY + CGFloat(visualRow) * cellHeight

            for col in 0..<min(buffer.cols, rowCells.count) {
                let cell = rowCells[col]
                let x = insetX + CGFloat(col) * cellWidth
                let pos = TerminalPosition(row: lineIdx, col: col)
                let isSelected = selRange.map { pos >= $0.start && pos <= $0.end } ?? false

                var fg = resolveColor(cell.fg, isForeground: true, theme: theme)
                var bg = resolveColor(cell.bg, isForeground: false, theme: theme)
                if cell.inverse {
                    swap(&fg, &bg)
                }
                if cell.dim {
                    fg = fg.withAlphaComponent(0.62)
                }

                if cell.inverse || cell.bg != .defaultBackground {
                    bg.setFill()
                    NSRect(x: x, y: y, width: ceil(cellWidth), height: cellHeight).fill()
                }
                if isSelected {
                    theme.accent.withAlphaComponent(theme.isDark ? 0.34 : 0.24).setFill()
                    NSRect(x: x, y: y, width: ceil(cellWidth), height: cellHeight).fill()
                }

                if cell.isWideContinuation { continue }
                if cell.character != " " {
                    let isWide = (col + 1 < rowCells.count && rowCells[col + 1].isWideContinuation)
                    let cellSpanW = isWide ? cellWidth * 2 : cellWidth
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: cell.bold ? boldFont : regularFont,
                        .foregroundColor: fg,
                    ]
                    if cell.italic {
                        attrs[.obliqueness] = 0.18
                    }
                    if cell.underline {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if cell.strikethrough {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                    let str = String(cell.character) as NSString
                    let drawPoint = NSPoint(x: x, y: y + glyphDrawOffsetY)
                    str.draw(at: drawPoint, withAttributes: attrs)
                    _ = cellSpanW
                } else if cell.underline || cell.strikethrough {
                    if cell.underline {
                        fg.setFill()
                        NSRect(x: x, y: y + fontAscent + 3, width: cellWidth, height: 1).fill()
                    }
                    if cell.strikethrough {
                        fg.setFill()
                        NSRect(x: x, y: y + cellHeight * 0.52, width: cellWidth, height: 1).fill()
                    }
                }
            }
        }

        // 2. 绘制输入法组合候选文本（IME markedText）
        if hasMarkedText(), scrollOffset == 0 {
            let cx = insetX + CGFloat(buffer.cursorCol) * cellWidth
            let cy = insetY + CGFloat(buffer.cursorRow) * cellHeight
            let text = markedTextStorage.string as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: regularFont,
                .foregroundColor: theme.inkPrimary,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
            let size = text.size(withAttributes: attrs)
            let box = NSRect(x: cx, y: cy, width: max(cellWidth, size.width + 4), height: cellHeight)
            theme.surfaceRaised.setFill()
            box.fill()
            text.draw(at: NSPoint(x: cx + 2, y: cy + glyphDrawOffsetY), withAttributes: attrs)
        }

        // 3. 绘制光标
        if scrollOffset == 0 && buffer.cursorVisible && !isSessionExited {
            let cx = insetX + CGFloat(min(buffer.cols - 1, buffer.cursorCol)) * cellWidth
            let cy = insetY + CGFloat(min(buffer.rows - 1, buffer.cursorRow)) * cellHeight
            let cursorRect = NSRect(x: cx, y: cy + 1, width: max(2, cellWidth), height: max(10, cellHeight - 2))
            if isFocused {
                if cursorBlinkOn {
                    theme.accent.withAlphaComponent(0.38).setFill()
                    NSBezierPath(roundedRect: cursorRect, xRadius: 1.5, yRadius: 1.5).fill()
                    theme.accent.setFill()
                    NSRect(x: cx, y: cursorRect.minY, width: 2, height: cursorRect.height).fill()
                }
            } else {
                theme.accent.withAlphaComponent(0.65).setStroke()
                let path = NSBezierPath(roundedRect: cursorRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5)
                path.lineWidth = 1
                path.stroke()
            }
        }

        // 4. 历史回看指示条
        if scrollOffset > 0 && maxScrollOffset > 0 {
            let trackH = max(20, bounds.height - 12)
            let thumbH = max(24, trackH * CGFloat(buffer.rows) / CGFloat(max(1, totalLines)))
            let ratio = 1.0 - CGFloat(scrollOffset) / CGFloat(maxScrollOffset)
            let thumbY = 6 + (trackH - thumbH) * ratio
            theme.inkTertiary.withAlphaComponent(0.45).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.width - 5, y: thumbY, width: 3, height: thumbH), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    // MARK: - 选区与鼠标滚轮

    private func clearSelection() {
        selectionAnchor = nil
        selectionEnd = nil
    }

    private func normalizedSelectionRange() -> (start: TerminalPosition, end: TerminalPosition)? {
        guard let a = selectionAnchor, let b = selectionEnd else { return nil }
        return a <= b ? (a, b) : (b, a)
    }

    private func position(atWindowPoint point: NSPoint) -> TerminalPosition {
        let local = convert(point, from: nil)
        let visualRow = max(0, min(buffer.rows - 1, Int(floor((local.y - insetY) / cellHeight))))
        let col = max(0, min(buffer.cols - 1, Int(floor((local.x - insetX) / cellWidth))))
        let startLine = max(0, buffer.totalLineCount - buffer.rows - scrollOffset)
        let combinedRow = max(0, min(max(0, buffer.totalLineCount - 1), startLine + visualRow))
        return TerminalPosition(row: combinedRow, col: col)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pos = position(atWindowPoint: event.locationInWindow)
        if event.clickCount >= 3 {
            selectionAnchor = TerminalPosition(row: pos.row, col: 0)
            selectionEnd = TerminalPosition(row: pos.row, col: max(0, buffer.cols - 1))
            isDraggingSelection = false
            needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            let row = buffer.rowCells(atCombinedIndex: pos.row)
            if !row.isEmpty {
                var left = pos.col
                var right = pos.col
                let isWordChar: (TerminalCell) -> Bool = { cell in
                    if cell.isWideContinuation { return true }
                    let ch = cell.character
                    return ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." || ch == "/"
                }
                if isWordChar(row[pos.col]) {
                    while left > 0 && isWordChar(row[left - 1]) { left -= 1 }
                    while right + 1 < row.count && isWordChar(row[right + 1]) { right += 1 }
                    selectionAnchor = TerminalPosition(row: pos.row, col: left)
                    selectionEnd = TerminalPosition(row: pos.row, col: right)
                    isDraggingSelection = false
                    needsDisplay = true
                    return
                }
            }
        }
        selectionAnchor = pos
        selectionEnd = nil
        isDraggingSelection = true
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDraggingSelection else { return }
        selectionEnd = position(atWindowPoint: event.locationInWindow)
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        isDraggingSelection = false
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !buffer.usingAlternateScreen else { return }
        if event.hasPreciseScrollingDeltas {
            scrollRemainderY += event.scrollingDeltaY
            let step = cellHeight
            let deltaLines = Int(scrollRemainderY / step)
            if deltaLines != 0 {
                scrollRemainderY -= CGFloat(deltaLines) * step
                scrollOffset = max(0, min(maxScrollOffset, scrollOffset + deltaLines))
                needsDisplay = true
            }
        } else {
            let delta = event.scrollingDeltaY > 0 ? 3 : (event.scrollingDeltaY < 0 ? -3 : 0)
            if delta != 0 {
                scrollOffset = max(0, min(maxScrollOffset, scrollOffset + delta))
                needsDisplay = true
            }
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

    @objc private func menuOpenExternal() {
        onOpenExternalRequested?()
    }

    @objc private func menuRestartSession() {
        onRestartRequested?()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "拷贝", action: #selector(copy(_:)), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "粘贴", action: #selector(paste(_:)), keyEquivalent: "v")
        pasteItem.target = self
        menu.addItem(pasteItem)

        let selAllItem = NSMenuItem(title: "全选", action: #selector(selectAll(_:)), keyEquivalent: "a")
        selAllItem.target = self
        menu.addItem(selAllItem)

        menu.addItem(.separator())
        let clearItem = NSMenuItem(title: "清屏", action: #selector(menuClearTerminal), keyEquivalent: "k")
        clearItem.target = self
        menu.addItem(clearItem)

        let extItem = NSMenuItem(title: "在外部终端中打开当前目录", action: #selector(menuOpenExternal), keyEquivalent: "")
        extItem.target = self
        menu.addItem(extItem)

        let restartItem = NSMenuItem(title: "重启终端会话", action: #selector(menuRestartSession), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)
        return menu
    }

    private func sendPastedString(_ raw: String) {
        clearSelection()
        scrollToBottom()
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        hasPendingUserInput = true
        if buffer.bracketedPasteMode {
            sendInput("\u{1b}[200~\(normalized)\u{1b}[201~")
        } else {
            sendInput(normalized)
        }
    }

    // MARK: - 文件拖入

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return []
        }
        return .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        let quoted = urls.map { QuickLaunchService.shellQuote($0.path) }.joined(separator: " ") + " "
        window?.makeFirstResponder(self)
        scrollToBottom()
        hasPendingUserInput = true
        sendInput(quoted)
        return true
    }

    // MARK: - 键盘与 NSTextInputClient

    private func sendInput(_ str: String) {
        resetBlink()
        onSendBytes?(str)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if isSessionExited && (event.keyCode == 36 || event.keyCode == 76) {
            onEnterWhenExited?()
            return
        }

        if mods.contains(.command) {
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            if chars == "k" && mods == [.command] {
                clearTerminal()
                return
            }
            if (chars == "=" || chars == "+") {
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
            if event.keyCode == 51 { // ⌘⌫ 清行
                scrollToBottom()
                hasPendingUserInput = false
                sendInput("\u{15}")
                return
            }
            super.keyDown(with: event)
            return
        }

        if !hasMarkedText() {
            // Shift + PageUp/PageDown/Home/End 翻看 scrollback
            if mods.contains(.shift) && !buffer.usingAlternateScreen {
                if event.keyCode == 116 { // PageUp
                    scrollOffset = min(maxScrollOffset, scrollOffset + max(1, buffer.rows - 2))
                    needsDisplay = true
                    return
                }
                if event.keyCode == 121 { // PageDown
                    scrollOffset = max(0, scrollOffset - max(1, buffer.rows - 2))
                    needsDisplay = true
                    return
                }
                if event.keyCode == 115 { // Home
                    scrollOffset = maxScrollOffset
                    needsDisplay = true
                    return
                }
                if event.keyCode == 119 { // End
                    scrollToBottom()
                    return
                }
            }

            if let special = mapSpecialKey(event: event, mods: mods) {
                clearSelection()
                scrollToBottom()
                if event.keyCode == 36 || event.keyCode == 76 {
                    hasPendingUserInput = false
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
                    }
                    sendInput(ctrlSeq)
                    return
                }
            }

            if mods.contains(.option),
               let chars = event.charactersIgnoringModifiers,
               !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ $0.isASCII }) {
                clearSelection()
                scrollToBottom()
                hasPendingUserInput = true
                sendInput("\u{1b}" + chars)
                return
            }
        }

        interpretKeyEvents([event])
    }

    private func mapControlKey(event: NSEvent) -> String? {
        guard let raw = event.charactersIgnoringModifiers?.lowercased(), let scalar = raw.unicodeScalars.first else {
            return nil
        }
        let v = scalar.value
        if v >= 97 && v <= 122 { // a...z -> 1...26
            return String(Unicode.Scalar(v - 96)!)
        }
        switch v {
        case 32, 64: return "\u{00}" // Ctrl+Space / Ctrl+@
        case 91: return "\u{1b}"     // Ctrl+[
        case 92: return "\u{1c}"     // Ctrl+\
        case 93: return "\u{1d}"     // Ctrl+]
        case 94: return "\u{1e}"     // Ctrl+^
        case 95: return "\u{1f}"     // Ctrl+_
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
        case 126: return appCursor ? "\u{1b}OA" : "\u{1b}[A" // Up
        case 125: return appCursor ? "\u{1b}OB" : "\u{1b}[B" // Down
        case 124: return appCursor ? "\u{1b}OC" : "\u{1b}[C" // Right
        case 123: return appCursor ? "\u{1b}OD" : "\u{1b}[D" // Left
        case 115: return appCursor ? "\u{1b}OH" : "\u{1b}[H" // Home
        case 119: return appCursor ? "\u{1b}OF" : "\u{1b}[F" // End
        case 116: return "\u{1b}[5~" // PageUp
        case 121: return "\u{1b}[6~" // PageDown
        case 122: return "\u{1b}OP"  // F1
        case 120: return "\u{1b}OQ"  // F2
        case 99:  return "\u{1b}OR"  // F3
        case 118: return "\u{1b}OS"  // F4
        case 96:  return "\u{1b}[15~" // F5
        case 97:  return "\u{1b}[17~" // F6
        case 98:  return "\u{1b}[18~" // F7
        case 100: return "\u{1b}[19~" // F8
        case 101: return "\u{1b}[20~" // F9
        case 109: return "\u{1b}[21~" // F10
        case 103: return "\u{1b}[23~" // F11
        case 111: return "\u{1b}[24~" // F12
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
        markedTextStorage = NSMutableAttributedString()
        markedRangeValue = NSRange(location: NSNotFound, length: 0)
        selectedRangeValue = NSRange(location: 0, length: 0)
        clearSelection()
        scrollToBottom()
        if !plain.isEmpty {
            if plain.contains("\r") || plain.contains("\n") {
                hasPendingUserInput = false
            } else {
                hasPendingUserInput = true
            }
            sendInput(plain)
        }
        needsDisplay = true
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
        needsDisplay = true
    }

    public func unmarkText() {
        markedTextStorage = NSMutableAttributedString()
        markedRangeValue = NSRange(location: NSNotFound, length: 0)
        selectedRangeValue = NSRange(location: 0, length: 0)
        needsDisplay = true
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
        let cx = insetX + CGFloat(min(buffer.cols - 1, buffer.cursorCol)) * cellWidth
        let cy = insetY + CGFloat(min(buffer.rows - 1, buffer.cursorRow)) * cellHeight
        let localRect = NSRect(x: cx, y: cy, width: cellWidth, height: cellHeight)
        let winRect = convert(localRect, to: nil)
        return window?.convertToScreen(winRect) ?? winRect
    }

    public func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }

    public override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            hasPendingUserInput = false
            sendInput("\r")
        } else if selector == #selector(NSResponder.deleteBackward(_:)) {
            sendInput("\u{7f}")
        } else if selector == #selector(NSResponder.cancelOperation(_:)) {
            sendInput("\u{1b}")
        }
    }
}

// MARK: - 右栏内置终端面板（与 PreviewPanelView 统一悬浮卡片外壳）

@MainActor
public final class EmbeddedTerminalPanelView: NSView {

    public var onOpenInExternalTerminal: ((URL) -> Void)?
    public var onFontSizeChanged: ((CGFloat) -> Void)?

    private let shadowHost = ShadowCardHostView(frame: .zero)
    private let cardContainer = InnerRimCardView(frame: .zero)

    public var innerRimFrame: NSRect { cardContainer.innerRimLayer.frame }
    public var cardContainerBounds: NSRect { cardContainer.bounds }

    private let headerBar = NSView(frame: .zero)
    private let headerHairline = HairlineView(frame: .zero)
    private let statusDot = BackgroundView(frame: .zero)
    private let folderLabel = NSTextField(labelWithString: "内置终端")
    private let shellBadge = GotooPillButton(title: "zsh", style: .neutral, tooltip: "当前 Shell")

    private let syncDirBtn = IconToolButton(symbol: "arrow.turn.down.right", tooltip: "同步目录")
    private let clearBtn = IconToolButton(symbol: "eraser", tooltip: "清屏 (⌘K)")
    private let restartBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "重启终端")
    private let externalBtn = IconToolButton(symbol: "arrow.up.forward.app", tooltip: "外部终端打开")

    public let canvasView = TerminalCanvasView(frame: .zero)

    private let exitedBanner = BackgroundView(frame: .zero)
    private let exitedLabel = NSTextField(labelWithString: "终端会话已结束 · 按回车或点击重启")
    private let exitedRestartBtn = GotooPillButton(title: "重启会话", style: .accent)

    private var session: TerminalPTYSession?
    private var currentTerminalDirectory: URL?
    private var targetActiveDirectory: URL?
    private var currentShellPath: String = "/bin/zsh"
    private final class PTYOutputCoalescer: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var scheduled = false
        private var cancelled = false

        func enqueue(_ data: Data, onFlush: @MainActor @escaping (Data) -> Void) {
            guard !data.isEmpty else { return }
            let shouldSchedule: Bool = lock.withLock {
                guard !cancelled else { return false }
                buffer.append(data)
                if scheduled { return false }
                scheduled = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                guard let self else { return }
                let chunk: Data? = self.lock.withLock {
                    self.scheduled = false
                    guard !self.cancelled, !self.buffer.isEmpty else { return nil }
                    let out = self.buffer
                    self.buffer.removeAll(keepingCapacity: true)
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
            lock.withLock {
                cancelled = true
                buffer.removeAll(keepingCapacity: false)
            }
        }
    }
    private var outputCoalescer: PTYOutputCoalescer?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        folderLabel.font = DesignTokens.fontMedium(tier == .standard ? 12.0 : scale.sidebarItemSize)
        shellBadge.font = scale.microFont
        exitedLabel.font = scale.metaFont
        exitedRestartBtn.font = DesignTokens.fontMicro(tier == .standard ? 10.5 : scale.microSize)
        shellBadge.needsDisplay = true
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

        shadowHost.cornerRadius = DesignTokens.paneCornerRadius
        shadowHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowHost)

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(cardContainer)

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerHairline.translatesAutoresizingMaskIntoConstraints = false

        statusDot.cornerRadius = 3.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        let folderCell = OpticallyCenteredTextFieldCell(textCell: "内置终端")
        folderCell.lineBreakMode = .byTruncatingMiddle
        folderLabel.cell = folderCell
        folderLabel.font = DesignTokens.fontMedium(12)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.translatesAutoresizingMaskIntoConstraints = false

        shellBadge.font = DesignTokens.fontMicro(10)
        shellBadge.cornerRadius = 6
        shellBadge.horizontalPadding = 6
        shellBadge.verticalPadding = 1.5
        shellBadge.isEnabled = false
        shellBadge.translatesAutoresizingMaskIntoConstraints = false

        syncDirBtn.symbolPointSize = 11.5
        clearBtn.symbolPointSize = 11.5
        restartBtn.symbolPointSize = 11.5
        externalBtn.symbolPointSize = 11.5

        syncDirBtn.onClick = { [weak self] in self?.syncToTargetDirectory() }
        clearBtn.onClick = { [weak self] in self?.canvasView.clearTerminal() }
        restartBtn.onClick = { [weak self] in self?.restartSession() }
        externalBtn.onClick = { [weak self] in
            guard let self else { return }
            let dir = self.targetActiveDirectory ?? self.currentTerminalDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            self.onOpenInExternalTerminal?(dir)
        }

        for v: NSView in [statusDot, folderLabel, shellBadge, syncDirBtn, clearBtn, restartBtn, externalBtn, headerHairline] {
            v.translatesAutoresizingMaskIntoConstraints = false
            headerBar.addSubview(v)
        }

        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.onSendBytes = { [weak self] str in
            self?.session?.write(str)
        }
        canvasView.onGridSizeChanged = { [weak self] cols, rows in
            self?.session?.resize(cols: cols, rows: rows)
        }
        canvasView.onFontSizeDelta = { [weak self] delta in
            guard let self else { return }
            let next = (delta == 0) ? 12.0 : min(20, max(10, self.canvasView.fontSize + delta))
            self.canvasView.fontSize = next
            self.onFontSizeChanged?(next)
        }
        canvasView.onOpenExternalRequested = { [weak self] in
            guard let self else { return }
            let dir = self.targetActiveDirectory ?? self.currentTerminalDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            self.onOpenInExternalTerminal?(dir)
        }
        canvasView.onRestartRequested = { [weak self] in self?.restartSession() }
        canvasView.onEnterWhenExited = { [weak self] in self?.restartSession() }

        canvasView.buffer.onResponse = { [weak self] resp in
            self?.session?.write(resp)
        }
        canvasView.buffer.onDirectoryChanged = { [weak self] url in
            guard let self else { return }
            self.currentTerminalDirectory = url
            self.refreshHeaderState()
        }

        exitedBanner.cornerRadius = 7
        exitedBanner.borderWidth = 0.5
        exitedBanner.isHidden = true
        exitedBanner.translatesAutoresizingMaskIntoConstraints = false

        let exitedCell = OpticallyCenteredTextFieldCell(textCell: exitedLabel.stringValue)
        exitedCell.lineBreakMode = .byTruncatingTail
        exitedLabel.cell = exitedCell
        exitedLabel.font = DesignTokens.fontSmall(11)
        exitedLabel.translatesAutoresizingMaskIntoConstraints = false
        exitedRestartBtn.font = DesignTokens.fontMicro(10.5)
        exitedRestartBtn.cornerRadius = 5
        exitedRestartBtn.horizontalPadding = 8
        exitedRestartBtn.verticalPadding = 2
        exitedRestartBtn.target = self
        exitedRestartBtn.action = #selector(restartFromBanner)
        exitedRestartBtn.translatesAutoresizingMaskIntoConstraints = false

        exitedBanner.addSubview(exitedLabel)
        exitedBanner.addSubview(exitedRestartBtn)

        cardContainer.addSubview(headerBar)
        cardContainer.addSubview(canvasView)
        cardContainer.addSubview(exitedBanner)

        NSLayoutConstraint.activate([
            shadowHost.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shadowHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            shadowHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            cardContainer.topAnchor.constraint(equalTo: shadowHost.topAnchor),
            cardContainer.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),

            headerBar.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 34),

            statusDot.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            statusDot.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),

            folderLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 6),
            folderLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            folderLabel.heightAnchor.constraint(equalToConstant: 22),
            folderLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),

            shellBadge.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 6),
            shellBadge.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            shellBadge.trailingAnchor.constraint(lessThanOrEqualTo: syncDirBtn.leadingAnchor, constant: -6),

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

            headerHairline.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            headerHairline.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            headerHairline.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            canvasView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),

            exitedBanner.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 10),
            exitedBanner.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -10),
            exitedBanner.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -10),
            exitedBanner.heightAnchor.constraint(equalToConstant: 32),

            exitedLabel.leadingAnchor.constraint(equalTo: exitedBanner.leadingAnchor, constant: 10),
            exitedLabel.centerYAnchor.constraint(equalTo: exitedBanner.centerYAnchor),
            exitedLabel.heightAnchor.constraint(equalToConstant: 20),
            exitedLabel.trailingAnchor.constraint(lessThanOrEqualTo: exitedRestartBtn.leadingAnchor, constant: -8),

            exitedRestartBtn.trailingAnchor.constraint(equalTo: exitedBanner.trailingAnchor, constant: -8),
            exitedRestartBtn.centerYAnchor.constraint(equalTo: exitedBanner.centerYAnchor),
        ])

        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shellBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        applyTheme()
        refreshShortcutTooltips()
    }

    public func refreshShortcutTooltips() {
        clearBtn.toolTip = "清屏 (⌘K)"
        restartBtn.toolTip = "重启终端"
        externalBtn.toolTip = "外部终端打开"
        refreshHeaderState()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = theme.paneShadowOpacity
        shadowHost.layer?.shadowRadius = 4.5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)

        cardContainer.layer?.backgroundColor = theme.canvasBackground.cgColor
        cardContainer.layer?.borderWidth = 0.75
        cardContainer.layer?.borderColor = theme.paneBorderOuter.cgColor
        cardContainer.innerRimLayer.borderColor = theme.paneInnerRim.cgColor

        headerHairline.lineColor = theme.hairline
        folderLabel.textColor = theme.inkPrimary
        shellBadge.needsDisplay = true
        exitedBanner.backgroundColor = theme.surfaceRaised
        exitedBanner.borderColor = theme.hairline
        exitedLabel.textColor = theme.inkSecondary
        exitedRestartBtn.needsDisplay = true
        for btn in [syncDirBtn, clearBtn, restartBtn, externalBtn] {
            btn.needsDisplay = true
        }
        refreshHeaderState()
        canvasView.needsDisplay = true
    }

    public var isSessionRunning: Bool {
        session?.isRunning == true
    }

    public var currentDirectoryPath: String? {
        currentTerminalDirectory?.standardizedFileURL.path
    }

    public func applyFontSize(_ size: CGFloat) {
        canvasView.fontSize = size
    }

    public func applyFontFamily(_ familyName: String) {
        canvasView.fontFamilyName = familyName
    }

    public func applyFont(familyName: String, size: CGFloat) {
        canvasView.fontFamilyName = familyName
        canvasView.fontSize = size
    }

    public func focusTerminal() {
        window?.makeFirstResponder(canvasView)
    }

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

        if session?.isRunning != true || resolvedShell != currentShellPath && session == nil {
            startSession(in: stdDir, shell: resolvedShell)
        } else if forceChangeDirectory {
            changeDirectoryIfSafe(to: stdDir)
        }
        refreshHeaderState()
    }

    public func updateActiveFolder(_ directory: URL, autoFollow: Bool) {
        guard directory.isFileURL else { return }
        let stdDir = directory.standardizedFileURL
        targetActiveDirectory = stdDir
        if autoFollow && !isHidden && window != nil {
            changeDirectoryIfSafe(to: stdDir)
        }
        refreshHeaderState()
    }

    public func terminateSession() {
        outputCoalescer?.cancel()
        outputCoalescer = nil
        session?.terminate()
        session = nil
    }

    private func startSession(in directory: URL, shell: String) {
        terminateSession()
        currentShellPath = shell
        currentTerminalDirectory = directory
        canvasView.isSessionExited = false
        canvasView.hasPendingUserInput = false
        exitedBanner.isHidden = true

        let shellName = URL(fileURLWithPath: shell).lastPathComponent
        shellBadge.title = shellName

        let coalescer = PTYOutputCoalescer()
        self.outputCoalescer = coalescer
        let newSession = TerminalPTYSession()
        newSession.onOutput = { [weak self, weak coalescer] data in
            coalescer?.enqueue(data) { [weak self] chunk in
                self?.canvasView.feedOutput(chunk)
            }
        }
        newSession.onExit = { [weak self, weak newSession] code in
            Task { @MainActor [weak self] in
                guard let self, self.session === newSession else { return }
                self.canvasView.isSessionExited = true
                self.exitedLabel.stringValue = code == 0
                    ? "终端会话已结束 · 按回车或点击重启"
                    : "终端已退出 (code \(code)) · 按回车或点击重启"
                self.exitedBanner.isHidden = false
                self.refreshHeaderState()
            }
        }

        self.session = newSession
        do {
            try newSession.start(
                shell: shell,
                workingDirectory: directory,
                cols: canvasView.buffer.cols,
                rows: canvasView.buffer.rows
            )
        } catch {
            canvasView.feedOutput(Data("\r\n[Gotoo Terminal] 启动失败: \(error.localizedDescription)\r\n".utf8))
            canvasView.isSessionExited = true
            exitedBanner.isHidden = false
        }
        refreshHeaderState()
    }

    private func changeDirectoryIfSafe(to directory: URL) {
        guard let session, session.isRunning else { return }
        if currentTerminalDirectory?.standardizedFileURL.path == directory.standardizedFileURL.path {
            return
        }
        guard session.isShellIdleAtPrompt && !canvasView.hasPendingUserInput else {
            return
        }
        let quoted = QuickLaunchService.shellQuote(directory.path)
        session.write(" cd \(quoted)\r")
        currentTerminalDirectory = directory
    }

    @objc private func restartFromBanner() {
        restartSession()
    }

    public func syncToTargetDirectory() {
        let dir = targetActiveDirectory ?? currentTerminalDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        if session?.isRunning != true {
            let shell = TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
            startSession(in: dir, shell: shell)
            focusTerminal()
            return
        }
        guard let session else { return }
        if session.isShellIdleAtPrompt {
            let quoted = QuickLaunchService.shellQuote(dir.path)
            session.write(" cd \(quoted)\r")
            currentTerminalDirectory = dir
            canvasView.hasPendingUserInput = false
            refreshHeaderState()
        } else {
            AppState.shared.setStatus("当前终端有前台任务运行，请结束后再同步目录", severity: .info)
        }
        focusTerminal()
    }

    public func restartSession() {
        let dir = targetActiveDirectory ?? currentTerminalDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let shell = TerminalService.resolvedShellPath(configured: AppState.shared.settings.embeddedTerminalShell)
        canvasView.clearTerminal()
        startSession(in: dir, shell: shell)
        focusTerminal()
    }

    private func refreshHeaderState() {
        let theme = AppState.shared.resolvedTheme
        let running = session?.isRunning == true
        statusDot.backgroundColor = running ? theme.success : theme.inkTertiary

        let displayDir = currentTerminalDirectory ?? targetActiveDirectory
        if let displayDir {
            let name = displayDir.lastPathComponent.isEmpty ? displayDir.path : displayDir.lastPathComponent
            folderLabel.stringValue = name
            folderLabel.toolTip = displayDir.path
        } else {
            folderLabel.stringValue = "内置终端"
            folderLabel.toolTip = nil
        }

        let needsSync: Bool
        if let t = targetActiveDirectory?.standardizedFileURL.path,
           let c = currentTerminalDirectory?.standardizedFileURL.path {
            needsSync = (t != c)
        } else {
            needsSync = false
        }
        syncDirBtn.isToggledOn = needsSync
        syncDirBtn.toolTip = needsSync
            ? "同步到 \(targetActiveDirectory?.lastPathComponent ?? "")"
            : "已同步目录"
    }
}
