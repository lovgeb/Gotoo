import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("GotooThemedSliderCell Tests", .serialized)
struct GotooThemedSliderCellTests {

    @MainActor
    private final class SliderFocusTestWindow: NSWindow {
        var simulatedIsKeyWindow = true
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { simulatedIsKeyWindow }
    }

    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-slider-cell-tests-\(suffix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("Default and explicit initializer configurations")
    func initializerConfigurations() {
        let defaultCell = GotooThemedSliderCell()
        #expect(defaultCell.trackStyle == .themed)
        #expect(defaultCell.knobStyle == .themed)
        #expect(defaultCell.drawsCustomFocusRing == false)

        let focusCell = GotooThemedSliderCell(drawsCustomFocusRing: true)
        #expect(focusCell.trackStyle == .themed)
        #expect(focusCell.knobStyle == .themed)
        #expect(focusCell.drawsCustomFocusRing == true)

        let accentCell = GotooThemedSliderCell(trackStyle: .accentFill, knobStyle: .system)
        #expect(accentCell.trackStyle == .accentFill)
        #expect(accentCell.knobStyle == .system)
        #expect(accentCell.drawsCustomFocusRing == false)
    }

    @MainActor
    @Test("shouldDrawFocusRing respects drawsCustomFocusRing, enabled state, key window, and first responder")
    func focusRingGating() {
        _ = NSApplication.shared

        let win = SliderFocusTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer { win.close() }

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        win.contentView = content

        let slider = NSSlider(frame: NSRect(x: 20, y: 40, width: 180, height: 24))
        let focusCell = GotooThemedSliderCell(drawsCustomFocusRing: true)
        slider.cell = focusCell
        content.addSubview(slider)

        // Not first responder yet.
        #expect(focusCell.shouldDrawFocusRing == false)

        // First responder in a key window while enabled.
        #expect(win.makeFirstResponder(slider))
        #expect(focusCell.shouldDrawFocusRing == true)

        // Non-key window suppresses custom focus ring.
        win.simulatedIsKeyWindow = false
        #expect(focusCell.shouldDrawFocusRing == false)

        // Disabled slider suppresses custom focus ring even in key window.
        win.simulatedIsKeyWindow = true
        slider.isEnabled = false
        #expect(focusCell.shouldDrawFocusRing == false)

        // Re-enabling restores focus ring when still first responder.
        slider.isEnabled = true
        #expect(win.makeFirstResponder(slider))
        #expect(focusCell.shouldDrawFocusRing == true)

        // Cell with drawsCustomFocusRing == false never draws custom focus ring.
        let noFocusSlider = NSSlider(frame: NSRect(x: 20, y: 10, width: 180, height: 24))
        let noFocusCell = GotooThemedSliderCell()
        noFocusSlider.cell = noFocusCell
        content.addSubview(noFocusSlider)
        #expect(win.makeFirstResponder(noFocusSlider))
        #expect(noFocusCell.shouldDrawFocusRing == false)
    }

    @MainActor
    @Test("Window controllers assign GotooThemedSliderCell with expected styles")
    func windowControllerSliderCellAssignments() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("controllers")
        defer { try? FileManager.default.removeItem(at: dir) }

        let viewOptions = ViewOptionsPanelController()
        defer { viewOptions.close(restoreFocus: false) }
        let iconCell = try #require(viewOptions.iconSizeSliderForTesting.cell as? GotooThemedSliderCell)
        #expect(iconCell.trackStyle == .themed)
        #expect(iconCell.knobStyle == .themed)
        #expect(iconCell.drawsCustomFocusRing == true)

        let imgURL = dir.appendingPathComponent("sample.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imgURL)
        let convertWC = ConvertAndShrinkWindowController(entries: [FileEntry(url: imgURL, isDirectory: false)])
        convertWC.window?.isReleasedWhenClosed = false
        defer { convertWC.close() }
        let qualityCell = try #require(convertWC.qualitySliderForTesting.cell as? GotooThemedSliderCell)
        #expect(qualityCell.trackStyle == .themed)
        #expect(qualityCell.knobStyle == .themed)
        #expect(qualityCell.drawsCustomFocusRing == false)

        let dedupeWC = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        dedupeWC.window?.isReleasedWhenClosed = false
        defer { dedupeWC.close() }
        let thresholdCell = try #require(dedupeWC.thresholdSliderForTesting.cell as? GotooThemedSliderCell)
        #expect(thresholdCell.trackStyle == .accentFill)
        #expect(thresholdCell.knobStyle == .system)
        #expect(thresholdCell.drawsCustomFocusRing == false)
    }

    @MainActor
    @Test("Zero-span slider ranges draw safely without NaN")
    func zeroSpanRangeDrawingIsSafe() throws {
        _ = NSApplication.shared
        let configs: [(GotooThemedSliderCell.TrackStyle, GotooThemedSliderCell.KnobStyle)] = [
            (.themed, .themed),
            (.accentFill, .system),
        ]

        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 160,
                pixelsHigh: 32,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )

        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        for (trackStyle, knobStyle) in configs {
            let slider = NSSlider(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
            let cell = GotooThemedSliderCell(trackStyle: trackStyle, knobStyle: knobStyle, drawsCustomFocusRing: true)
            slider.cell = cell
            slider.minValue = 50
            slider.maxValue = 50
            slider.doubleValue = 50
            cell.drawBar(inside: NSRect(x: 4, y: 0, width: 152, height: 24), flipped: false)
            cell.drawKnob(NSRect(x: 70, y: 4, width: 16, height: 16))
        }
    }
}
