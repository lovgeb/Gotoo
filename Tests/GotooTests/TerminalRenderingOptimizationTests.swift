import AppKit
import CoreText
import Foundation
import QuartzCore
import Testing
@testable import GotooCore

@Suite("Terminal Dirty-Rect, CoreText Batching, and Cursor Layer")
struct TerminalRenderingOptimizationTests {

    // MARK: - 1. TerminalScreenBuffer Dirty-Row Tracking

    @Test("TerminalScreenBuffer tracks exact dirty rows for putScalar, combining marks, and wide overlap")
    @MainActor
    func dirtyTrackingPutScalarAndWideOverlap() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 6)
        #expect(buf.consumeDirtyState().isEmpty)

        // Single-line ASCII write on row 0
        buf.feed("hello")
        let d1 = buf.consumeDirtyState()
        #expect(d1.fullRedraw == false)
        #expect(d1.rows == IndexSet(integer: 0))
        #expect(buf.consumeDirtyState().isEmpty)

        // Move to row 3 and write combining mark
        buf.feed("\u{1b}[4;1He\u{0301}")
        let d2 = buf.consumeDirtyState()
        #expect(d2.fullRedraw == false)
        #expect(d2.rows == IndexSet(integer: 3))

        // Write wide CJK on row 2, then overwrite continuation cell
        buf.feed("\u{1b}[3;1H你好")
        let d3 = buf.consumeDirtyState()
        #expect(d3.fullRedraw == false)
        #expect(d3.rows == IndexSet(integer: 2))

        buf.feed("\u{1b}[3;2HX")
        let d4 = buf.consumeDirtyState()
        #expect(d4.fullRedraw == false)
        #expect(d4.rows == IndexSet(integer: 2))
    }

    @Test("TerminalScreenBuffer tracks exact dirty rows for eraseInLine, eraseInDisplay, insertChars, and deleteChars")
    @MainActor
    func dirtyTrackingEraseAndCharEdits() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 6)
        buf.feed("row0\r\nrow1\r\nrow2\r\nrow3\r\nrow4\r\nrow5")
        _ = buf.consumeDirtyState()

        // Erase in line (mode 0, 1, 2) on row 2
        buf.feed("\u{1b}[3;2H\u{1b}[0K")
        let el0 = buf.consumeDirtyState()
        #expect(el0.fullRedraw == false)
        #expect(el0.rows == IndexSet(integer: 2))

        buf.feed("\u{1b}[4;3H\u{1b}[1K")
        let el1 = buf.consumeDirtyState()
        #expect(el1.fullRedraw == false)
        #expect(el1.rows == IndexSet(integer: 3))

        buf.feed("\u{1b}[5;1H\u{1b}[2K")
        let el2 = buf.consumeDirtyState()
        #expect(el2.fullRedraw == false)
        #expect(el2.rows == IndexSet(integer: 4))

        // Insert / delete chars on row 1
        buf.feed("\u{1b}[2;2H\u{1b}[2@")
        let ich = buf.consumeDirtyState()
        #expect(ich.fullRedraw == false)
        #expect(ich.rows == IndexSet(integer: 1))

        buf.feed("\u{1b}[2;2H\u{1b}[2P")
        let dch = buf.consumeDirtyState()
        #expect(dch.fullRedraw == false)
        #expect(dch.rows == IndexSet(integer: 1))

        // Erase in display mode 0 from row 3 -> rows 3...5
        buf.feed("\u{1b}[4;1H\u{1b}[0J")
        let ed0 = buf.consumeDirtyState()
        #expect(ed0.fullRedraw == false)
        #expect(ed0.rows == IndexSet(integersIn: 3...5))

        // Erase in display mode 1 from row 2 -> rows 0...2
        buf.feed("\u{1b}[3;1H\u{1b}[1J")
        let ed1 = buf.consumeDirtyState()
        #expect(ed1.fullRedraw == false)
        #expect(ed1.rows == IndexSet(integersIn: 0...2))

        // Erase in display mode 2 -> fullRedraw
        buf.feed("\u{1b}[2J")
        let ed2 = buf.consumeDirtyState()
        #expect(ed2.fullRedraw == true)
    }

    @Test("TerminalScreenBuffer tracks exact dirty rows for scrollUpRegion, scrollDownRegion, resize, and alternate screen")
    @MainActor
    func dirtyTrackingScrollResizeAndAltScreen() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 6)
        // Set scroll region rows 2..5 (0-based 1...4)
        buf.feed("\u{1b}[2;5r")
        _ = buf.consumeDirtyState()

        // Scroll up inside region (CSI S)
        buf.feed("\u{1b}[1S")
        let su = buf.consumeDirtyState()
        #expect(su.fullRedraw == false)
        #expect(su.rows == IndexSet(integersIn: 1...4))

        // Scroll down inside region (CSI T)
        buf.feed("\u{1b}[1T")
        let sd = buf.consumeDirtyState()
        #expect(sd.fullRedraw == false)
        #expect(sd.rows == IndexSet(integersIn: 1...4))

        // Resize -> fullRedraw
        buf.resize(cols: 30, rows: 8)
        let rs = buf.consumeDirtyState()
        #expect(rs.fullRedraw == true)

        // Enter & exit alternate screen -> fullRedraw
        buf.feed("\u{1b}[?1049h")
        let altOn = buf.consumeDirtyState()
        #expect(altOn.fullRedraw == true)

        buf.feed("\u{1b}[?1049l")
        let altOff = buf.consumeDirtyState()
        #expect(altOff.fullRedraw == true)

        // Reset terminal (ESC c) -> fullRedraw
        buf.feed("\u{1b}c")
        let reset = buf.consumeDirtyState()
        #expect(reset.fullRedraw == true)

        // Clear screen and scrollback -> fullRedraw
        buf.clearScreenAndScrollback()
        let cleared = buf.consumeDirtyState()
        #expect(cleared.fullRedraw == true)
    }

    // MARK: - 2. Cursor CALayer & Zero Draw on Idle Blink

    @Test("TerminalCanvasView blinks cursor CALayer without triggering draw(_:) or view invalidation")
    @MainActor
    func cursorLayerBlinksWithoutDrawInvalidation() {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let window = NSWindow(
            contentRect: canvas.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = canvas
        window.makeFirstResponder(canvas)

        // Cursor layer must be attached to the backing layer
        #expect(canvas.cursorLayerForTesting.superlayer === canvas.layer)

        var invalidatedRects: [NSRect] = []
        canvas.drawInvocationCountForTesting = 0
        canvas.onSetNeedsDisplayRectForTesting = { rect in
            invalidatedRects.append(rect)
        }

        // Simulate multiple blink intervals (equivalent to >5s idle)
        let initialBlink = canvas.isCursorBlinkOnForTesting
        for i in 1...10 {
            canvas.stepBlinkForTesting()
            let expectedBlink = (i % 2 == 0) ? initialBlink : !initialBlink
            #expect(canvas.isCursorBlinkOnForTesting == expectedBlink)
        }

        #expect(canvas.drawInvocationCountForTesting == 0)
        #expect(invalidatedRects.isEmpty)

        // Hiding cursor via DECTCEM hides the cursor layer
        canvas.feedOutput(Data("\u{1b}[?25l".utf8))
        #expect(canvas.cursorLayerForTesting.isHidden == true)

        // Showing cursor makes it visible again
        canvas.feedOutput(Data("\u{1b}[?25h".utf8))
        #expect(canvas.cursorLayerForTesting.isHidden == false)
    }

    // MARK: - 3. Targeted Dirty-Rect Invalidation

    @Test("TerminalCanvasView invalidates only affected row rects for single-line output, ghostText, and IME")
    @MainActor
    func targetedRowRectInvalidation() {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        canvas.feedOutput(Data("line0\r\nline1\r\nline2".utf8))

        var invalidatedRects: [NSRect] = []
        canvas.onSetNeedsDisplayRectForTesting = { rect in
            invalidatedRects.append(rect)
        }

        // Single-line update on row 2
        canvas.feedOutput(Data(" updated".utf8))
        #expect(invalidatedRects.count == 1)
        if let rect = invalidatedRects.first {
            #expect(rect.height < canvas.bounds.height * 0.25)
            #expect(rect.intersects(canvas.cursorScreenRect()))
        }

        // ghostText update invalidates only cursor row
        invalidatedRects.removeAll()
        canvas.ghostText = " --verbose"
        #expect(invalidatedRects.count == 1)
        if let rect = invalidatedRects.first {
            #expect(rect.height < canvas.bounds.height * 0.25)
            #expect(rect.intersects(canvas.cursorScreenRect()))
        }

        // setMarkedText / unmarkText invalidate only cursor row
        invalidatedRects.removeAll()
        canvas.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(invalidatedRects.count == 1)
        if let rect = invalidatedRects.first {
            #expect(rect.height < canvas.bounds.height * 0.25)
            #expect(rect.intersects(canvas.cursorScreenRect()))
        }

        invalidatedRects.removeAll()
        canvas.unmarkText()
        #expect(invalidatedRects.count == 1)
        if let rect = invalidatedRects.first {
            #expect(rect.height < canvas.bounds.height * 0.25)
            #expect(rect.intersects(canvas.cursorScreenRect()))
        }

        // Full screen clear invalidates full bounds
        invalidatedRects.removeAll()
        canvas.feedOutput(Data("\u{1b}[2J".utf8))
        #expect(invalidatedRects.contains(where: { $0.height >= canvas.bounds.height - 1 }))
    }

    // MARK: - 4. CoreText Run Batching, Wide Characters, and Theme Cache

    @MainActor
    private func renderCanvasOffscreen(_ canvas: TerminalCanvasView, rect: NSRect? = nil) throws {
        let bounds = canvas.bounds
        let width = max(1, Int(ceil(bounds.width)))
        let height = max(1, Int(ceil(bounds.height)))
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = ctx.cgContext
        cg.translateBy(x: 0, y: bounds.height)
        cg.scaleBy(x: 1, y: -1)
        canvas.draw(rect ?? bounds)
    }

    @Test("TerminalCanvasView batches uniform ASCII runs and handles CJK, emoji, combining marks, underlined spaces, and ghost text")
    @MainActor
    func coreTextRunBatchingAndSpecialGlyphs() throws {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let line80 = String(repeating: "a", count: min(70, canvas.buffer.cols))
        canvas.feedOutput(Data(line80.utf8))

        canvas.textRunDrawCountForTesting = 0
        try renderCanvasOffscreen(canvas)
        // A single uniform ASCII line should batch into 1 CoreText run draw instead of 70 per-cell draws
        #expect(canvas.textRunDrawCountForTesting == 1)

        // Now render CJK, emoji, combining marks, underlined/strikethrough spaces, inverse, dim, italic, bold, ghost text, and IME
        let richContent = "\r\n\u{1b}[1;3;4;9;38;5;208;48;2;30;40;50mBoldItalicUL   你好🚀 e\u{0301}\u{1b}[0m \u{1b}[2;7mDimInv\u{1b}[0m"
        canvas.feedOutput(Data(richContent.utf8))
        canvas.ghostText = " --help 中文"
        canvas.invalidateThemeCache()
        try renderCanvasOffscreen(canvas)
        #expect(canvas.textRunDrawCountForTesting > 1)

        // Dirty-rect clip: rendering a 1-row rect on an empty row performs 0 text runs
        canvas.ghostText = ""
        canvas.textRunDrawCountForTesting = 0
        let emptyRowRect = NSRect(x: 0, y: canvas.bounds.height - 20, width: canvas.bounds.width, height: 16)
        try renderCanvasOffscreen(canvas, rect: emptyRowRect)
        #expect(canvas.textRunDrawCountForTesting == 0)
    }

    // MARK: - 5. Before-and-After Performance Benchmark (80x24 and 140x40)

    @MainActor
    private func drawPerCellBaseline(buffer: TerminalScreenBuffer, font: NSFont, bounds: NSRect) throws {
        let width = max(1, Int(ceil(bounds.width)))
        let height = max(1, Int(ceil(bounds.height)))
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = ctx.cgContext
        cg.translateBy(x: 0, y: bounds.height)
        cg.scaleBy(x: 1, y: -1)

        NSColor.black.setFill()
        bounds.fill()

        let cellW: CGFloat = 7.5
        let cellH: CGFloat = 17.0
        for r in 0..<buffer.rows {
            let rowCells = buffer.rowCells(atCombinedIndex: r)
            let y = 6.0 + CGFloat(r) * cellH
            for c in 0..<min(buffer.cols, rowCells.count) {
                let cell = rowCells[c]
                if cell.isWideContinuation || cell.character == " " { continue }
                let x = 8.0 + CGFloat(c) * cellW
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor(srgbRed: 0.85, green: 0.88, blue: 0.92, alpha: 1),
                ]
                (String(cell.character) as NSString).draw(at: NSPoint(x: x, y: y + 1.5), withAttributes: attrs)
            }
        }
    }

    @Test("Run-batched CoreText TerminalCanvasView.draw(_:) is measurably faster than per-cell NSString.draw on 80x24 and 140x40 grids")
    @MainActor
    func benchmarkRunBatchedVsPerCellBaseline() throws {
        let configs: [(cols: Int, rows: Int, width: CGFloat, height: CGFloat)] = [
            (80, 24, 620, 420),
            (140, 40, 1070, 700),
        ]

        for cfg in configs {
            let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: cfg.width, height: cfg.height))
            canvas.resizeGridToFit()
            var payload = ""
            for r in 0..<canvas.buffer.rows {
                let colorCode = 31 + (r % 6)
                payload += "\u{1b}[\(colorCode)m"
                payload += String(repeating: "X", count: max(10, canvas.buffer.cols - 2))
                if r + 1 < canvas.buffer.rows { payload += "\r\n" }
            }
            canvas.feedOutput(Data(payload.utf8))

            // Warm up
            try renderCanvasOffscreen(canvas)
            try drawPerCellBaseline(buffer: canvas.buffer, font: canvas.currentRegularFont, bounds: canvas.bounds)

            let iterations = 5
            let t0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<iterations {
                try renderCanvasOffscreen(canvas)
            }
            let batchedDuration = CFAbsoluteTimeGetCurrent() - t0

            let t1 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<iterations {
                try drawPerCellBaseline(buffer: canvas.buffer, font: canvas.currentRegularFont, bounds: canvas.bounds)
            }
            let baselineDuration = CFAbsoluteTimeGetCurrent() - t1

            // Run-batched CoreText draw must be faster than per-cell NSString.draw
            #expect(batchedDuration < baselineDuration)
        }
    }
}
