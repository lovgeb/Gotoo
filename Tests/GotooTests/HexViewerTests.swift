import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Paged Hex Viewer", .serialized)
struct HexViewerTests {

    private func makeTempDir(prefix: String = "gotoo-hex-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. HexInspectionService Formatting & Parsing

    @Test("HexInspectionService formats 16-byte rows with 8-byte group gap and 8-byte compact rows")
    func formatRows16And8Bytes() {
        let payload = Data([
            0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00,
            0x41, 0x42, 0x43, 0x44, 0x7E, 0x7F, 0x20, 0xFF,
            0xDE, 0xAD, 0xBE, 0xEF,
        ])

        let rows16 = HexInspectionService.formatRows(data: payload, baseOffset: 0, bytesPerRow: 16)
        #expect(rows16.count == 2)
        #expect(rows16[0].offset == 0)
        #expect(rows16[0].offsetText == "00000000")
        #expect(rows16[0].hexText == "4D 5A 90 00 03 00 00 00  41 42 43 44 7E 7F 20 FF")
        #expect(rows16[0].asciiText == "MZ......ABCD~. .")
        #expect(rows16[1].offset == 16)
        #expect(rows16[1].offsetText == "00000010")
        #expect(rows16[1].bytes == [0xDE, 0xAD, 0xBE, 0xEF])
        #expect(rows16[1].asciiText == "....")

        let rows8 = HexInspectionService.formatRows(data: payload, baseOffset: 0, bytesPerRow: 8)
        #expect(rows8.count == 3)
        #expect(rows8[0].hexText == "4D 5A 90 00 03 00 00 00")
        #expect(rows8[0].asciiText == "MZ......")
        #expect(rows8[1].offset == 8)
        #expect(rows8[1].hexText == "41 42 43 44 7E 7F 20 FF")
        #expect(rows8[1].asciiText == "ABCD~. .")
    }

    @Test("HexInspectionService parses hex and decimal offsets and hex byte patterns")
    func parseOffsetAndHexPattern() {
        #expect(HexInspectionService.parseOffset("0x4000", fileSize: 32_768) == 0x4000)
        #expect(HexInspectionService.parseOffset("0X10", fileSize: 64) == 16)
        #expect(HexInspectionService.parseOffset("128", fileSize: 256) == 128)
        #expect(HexInspectionService.parseOffset("0", fileSize: 0) == 0)
        #expect(HexInspectionService.parseOffset("256", fileSize: 256) == nil)
        #expect(HexInspectionService.parseOffset("-4", fileSize: 256) == nil)
        #expect(HexInspectionService.parseOffset("0xZZ", fileSize: 256) == nil)

        #expect(HexInspectionService.parseHexPattern("4D 5A 90 00") == [0x4D, 0x5A, 0x90, 0x00])
        #expect(HexInspectionService.parseHexPattern("0xdeadbeef") == [0xDE, 0xAD, 0xBE, 0xEF])
        #expect(HexInspectionService.parseHexPattern("4D5") == nil)
        #expect(HexInspectionService.parseHexPattern("") == nil)

        #expect(HexInspectionService.formatHexSelection([0x89, 0x50, 0x4E, 0x47]) == "89 50 4E 47")
        #expect(HexInspectionService.formatASCIISelection([0x89, 0x50, 0x4E, 0x47]) == ".PNG")
    }

    @Test("HexInspectionService searchBytes finds hex and UTF-8 patterns across chunk boundaries")
    func chunkedSearchAcrossBoundaries() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-search")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("stream.bin", isDirectory: false)
        var data = Data(repeating: 0x11, count: 10_000)
        let boundaryOffset = 4094
        let marker: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE]
        data.replaceSubrange(boundaryOffset..<(boundaryOffset + marker.count), with: marker)
        let textMarker = Array("GOTOO_HEX".utf8)
        data.replaceSubrange(8190..<(8190 + textMarker.count), with: textMarker)
        try data.write(to: fileURL)

        let foundHex = try await HexInspectionService.search(
            in: fileURL,
            query: "CA FE BA BE",
            mode: .hex,
            startingAt: 0,
            chunkSize: 4096
        )
        #expect(foundHex == Int64(boundaryOffset))

        let foundUTF8 = try await HexInspectionService.search(
            in: fileURL,
            query: "GOTOO_HEX",
            mode: .utf8,
            startingAt: 0,
            chunkSize: 4096
        )
        #expect(foundUTF8 == 8190)

        let notFound = try await HexInspectionService.search(
            in: fileURL,
            query: "FF EE DD CC",
            mode: .hex,
            startingAt: 0,
            chunkSize: 4096
        )
        #expect(notFound == nil)
    }

    @Test("HexPageCache keeps cached pages strictly bounded on multi-page reads")
    @MainActor
    func boundedPageCacheEvictsOldPages() throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("paged.bin", isDirectory: false)
        let data = Data((0..<40_960).map { UInt8($0 & 0xFF) })
        try data.write(to: fileURL)

        let cache = HexPageCache(pageSize: 4096, maxCachedPages: 3)
        let size = try cache.open(url: fileURL)
        #expect(size == 40_960)
        #expect(cache.cachedPageCount == 1)

        for page in 1..<8 {
            let slice = cache.bytes(at: Int64(page * 4096), length: 16)
            #expect(slice.count == 16)
        }
        #expect(cache.cachedPageCount <= 3)
        #expect(cache.cachedByteCount <= 3 * 4096)
    }

    // MARK: - 2. Peek Hex Routing & Cmd+2 / Cmd+1 Shortcuts

    @Test("InWindowPeekOverlayView toggles Hex mode with Cmd+2 and Cmd+1 without losing stepping list")
    @MainActor
    func peekHexModeRoutingAndShortcuts() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-peek-hex")
        defer { try? FileManager.default.removeItem(at: dir) }

        let binURL = dir.appendingPathComponent("header.bin", isDirectory: false)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: binURL)
        let secondURL = dir.appendingPathComponent("second.bin", isDirectory: false)
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: secondURL)

        let entry1 = FileEntry(url: binURL, isDirectory: false, fileSize: 8)
        let entry2 = FileEntry(url: secondURL, isDirectory: false, fileSize: 4)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.disableLiveQuickLookView = true
        overlay.setFilmstripEntries([entry1, entry2], activeIndex: 0)
        overlay.display(entry: entry1, index: 0, total: 2)

        #expect(overlay.currentContentKind == .quickLook(binURL))
        #expect(overlay.hexToggleButtonForTesting.isHidden == false)
        #expect(overlay.isHexModeActive == false)

        let cmd2 = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "2",
                charactersIgnoringModifiers: "2",
                isARepeat: false,
                keyCode: 19
            )
        )
        #expect(overlay.handleKeyEvent(cmd2) == true)
        #expect(overlay.currentContentKind == .hex(binURL))
        #expect(overlay.isHexModeActive == true)
        #expect(overlay.hexToggleButtonForTesting.isToggledOn == true)
        #expect(overlay.filmstripEntries.count == 2)
        #expect(overlay.currentIndex == 0)
        #expect(overlay.totalCount == 2)

        overlay.hexViewerForTesting.selectByteRange(0..<4)
        #expect(overlay.hexViewerForTesting.selectedHexString() == "89 50 4E 47")
        #expect(overlay.hexViewerForTesting.selectedASCIIString() == ".PNG")

        let cmd1 = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "1",
                charactersIgnoringModifiers: "1",
                isARepeat: false,
                keyCode: 18
            )
        )
        #expect(overlay.handleKeyEvent(cmd1) == true)
        #expect(overlay.currentContentKind == .quickLook(binURL))
        #expect(overlay.isHexModeActive == false)
        #expect(overlay.filmstripEntries.count == 2)
    }

    @Test("InWindowPeekPolicy blocks Hex mode for symlinks, directories, and cloud-only stubs")
    func peekHexEligibilityGuardrails() throws {
        let dir = try makeTempDir(prefix: "gotoo-peek-hex-guard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("real.bin", isDirectory: false)
        try Data([0x01, 0x02]).write(to: fileURL)

        let symlinkEntry = FileEntry(url: fileURL, isDirectory: false, isSymlink: true, fileSize: 2)
        #expect(InWindowPeekPolicy.hexEligibleURL(for: symlinkEntry, defaultKind: .quickLook(fileURL)) == nil)

        let folderEntry = FileEntry(url: dir, isDirectory: true)
        #expect(InWindowPeekPolicy.hexEligibleURL(for: folderEntry, defaultKind: .folder) == nil)

        let cloudEntry = FileEntry(url: fileURL, isDirectory: false, fileSize: 2, cloudSyncState: .cloudOnly)
        #expect(InWindowPeekPolicy.hexEligibleURL(for: cloudEntry, defaultKind: .cloudOnly) == nil)
    }

    // MARK: - 3. Inspector Narrow-Width Adaptation (< 246pt)

    @Test("PreviewPanelView switches Inspector Hex button to icon-only and 8-byte rows below 246pt")
    @MainActor
    func inspectorHexNarrowWidthAdaptation() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-inspector-hex")
        defer { try? FileManager.default.removeItem(at: dir) }

        let binURL = dir.appendingPathComponent("sample.bin", isDirectory: false)
        try Data((0..<64).map { UInt8($0) }).write(to: binURL)
        let entry = FileEntry(url: binURL, isDirectory: false, fileSize: 64)

        let panel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 220, height: 640))
        panel.disableLiveQuickLookView = true
        panel.layoutSubtreeIfNeeded()
        panel.setEntries([entry], force: true)
        panel.setHexModeEnabled(true)
        panel.layoutSubtreeIfNeeded()

        #expect(panel.isCompactInspectorMode == true)
        #expect(panel.hexButtonForTesting.compactIconOnly == true)
        #expect((panel.hexButtonForTesting.toolTip ?? "").isEmpty == false)
        #expect(panel.isHexModeActiveForTesting == true)
        #expect(panel.inlineQuickLookSurfaceForTesting.displayMode == .hex)
        #expect(panel.inlineQuickLookSurfaceForTesting.hexViewerForTesting.activeBytesPerRow == 8)
        #expect(panel.inlineQuickLookSurfaceForTesting.hexViewerForTesting.hasHorizontalScrollerForTesting == false)
    }

    // MARK: - 4. Context Menu & Binary Diff Excerpt

    @Test("FileContextMenu exposes View as Hex only for single materialized regular local files")
    @MainActor
    func contextMenuViewAsHexEligibility() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-ctx-hex")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("data.bin", isDirectory: false)
        try Data([0x00, 0xFF]).write(to: fileURL)

        let regularEntry = FileEntry(url: fileURL, isDirectory: false, fileSize: 2)
        let folderEntry = FileEntry(url: dir, isDirectory: true)
        let symlinkEntry = FileEntry(url: fileURL, isDirectory: false, isSymlink: true, fileSize: 2)
        let cloudEntry = FileEntry(url: fileURL, isDirectory: false, fileSize: 2, cloudSyncState: .cloudOnly)

        let menuBuilder = FileContextMenu()
        let regularMenu = menuBuilder.buildMenu(for: [regularEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let hexTitle = GotooL10n.text("contextMenu.viewAsHex", defaultValue: "View as Hex")
        #expect(regularMenu.items.contains { $0.title == hexTitle })

        let folderMenu = menuBuilder.buildMenu(for: [folderEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(!folderMenu.items.contains { $0.title == hexTitle })

        let symlinkMenu = menuBuilder.buildMenu(for: [symlinkEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(!symlinkMenu.items.contains { $0.title == hexTitle })

        let cloudMenu = menuBuilder.buildMenu(for: [cloudEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(!cloudMenu.items.contains { $0.title == hexTitle })
    }

    @Test("HexInspectionService.loadBinaryDiffExcerpt highlights differing bytes around firstDifferingByteOffset")
    func binaryDiffExcerptHighlightsDifferences() throws {
        let dir = try makeTempDir(prefix: "gotoo-diff-hex")
        defer { try? FileManager.default.removeItem(at: dir) }

        let leftURL = dir.appendingPathComponent("left.bin", isDirectory: false)
        let rightURL = dir.appendingPathComponent("right.bin", isDirectory: false)

        var leftData = Data(repeating: 0xAA, count: 64)
        var rightData = Data(repeating: 0xAA, count: 64)
        leftData[34] = 0x10
        rightData[34] = 0x20
        try leftData.write(to: leftURL)
        try rightData.write(to: rightURL)

        let excerpt = try #require(
            HexInspectionService.loadBinaryDiffExcerpt(
                leftURL: leftURL,
                rightURL: rightURL,
                around: 34,
                contextRowsBefore: 1,
                totalRows: 4,
                bytesPerRow: 16
            )
        )
        #expect(excerpt.startOffset == 16)
        #expect(excerpt.firstDifferingOffset == 34)
        let diffRow = try #require(excerpt.rows.first { $0.offset == 32 })
        #expect(diffRow.differingByteIndices == Set([2]))
    }

    // MARK: - 5. Batched Row Rendering, Metric Caching & In-Place Selection Updates

    @MainActor
    private func drawCellOffscreen(_ cell: HexRowCellView) throws {
        let width = max(1, Int(ceil(cell.bounds.width)))
        let height = max(1, Int(ceil(cell.bounds.height)))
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
            )
        )
        rep.size = cell.bounds.size

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let bitmapCtx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmapCtx.cgContext, flipped: cell.isFlipped)
        cell.draw(cell.bounds)
    }

    @Test("HexViewerView reuses cached HexRowMetrics across rows and invalidates on theme/scale changes")
    @MainActor
    func hexRowMetricsCacheReuseAcrossRows() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-metrics-cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("metrics.bin", isDirectory: false)
        let payload = Data((0..<1600).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        #expect(viewer.load(url: fileURL) == true)
        viewer.layoutSubtreeIfNeeded()

        let cachedMetrics = try #require(viewer.cachedRowMetricsForTesting)
        let initialStyleGeneration = viewer.cachedRowStyleGenerationForTesting

        HexRowMetrics.computeCountForTesting = 0
        var cells: [HexRowCellView] = []
        for row in 0..<20 {
            let cell = try #require(
                viewer.tableView(viewer.tableViewForTesting, viewFor: nil, row: row) as? HexRowCellView
            )
            cell.frame = NSRect(x: 0, y: 0, width: cachedMetrics.width, height: 20)
            let drawsBefore = cell.textDrawCallCountForTesting
            let loopsBefore = cell.highlightLoopExecutionCountForTesting
            let buildsBefore = cell.attributedStringBuildCountForTesting
            try drawCellOffscreen(cell)
            #expect(cell.cachedMetricsForTesting == cachedMetrics)
            #expect(cell.textDrawCallCountForTesting - drawsBefore == 3)
            #expect(cell.highlightLoopExecutionCountForTesting - loopsBefore == 0)
            #expect(cell.attributedStringBuildCountForTesting - buildsBefore == 1)
            cells.append(cell)
        }
        // Zero metric recomputations while configuring and drawing 20 rows at the cached width
        #expect(HexRowMetrics.computeCountForTesting == 0)

        // Redrawing an already-configured cell reuses its cached NSAttributedStrings
        let buildsBeforeRedraw = cells[0].attributedStringBuildCountForTesting
        try drawCellOffscreen(cells[0])
        #expect(cells[0].attributedStringBuildCountForTesting == buildsBeforeRedraw)
        #expect(HexRowMetrics.computeCountForTesting == 0)

        // Rendering a cell at a different width recomputes metrics once and caches the new width
        cells[0].frame = NSRect(x: 0, y: 0, width: 300, height: 20)
        try drawCellOffscreen(cells[0])
        #expect(HexRowMetrics.computeCountForTesting == 1)
        #expect(cells[0].attributedStringBuildCountForTesting == buildsBeforeRedraw + 1)
        try drawCellOffscreen(cells[0])
        #expect(HexRowMetrics.computeCountForTesting == 1)

        // Theme and text scale updates invalidate cached text style generation
        viewer.applyTheme()
        #expect(viewer.cachedRowStyleGenerationForTesting > initialStyleGeneration)
        let postThemeGeneration = viewer.cachedRowStyleGenerationForTesting
        viewer.applyTextScale()
        #expect(viewer.cachedRowStyleGenerationForTesting > postThemeGeneration)
    }

    @Test("HexRowCellView preserves dimming, partial-row bounds, highlight skipping, and hit testing")
    @MainActor
    func batchedRowDimmingAndHitTestingOnFullAndPartialRows() throws {
        _ = NSApplication.shared
        let theme = AppState.shared.resolvedTheme
        let metrics = HexRowMetrics.compute(width: 640, bytesPerRow: 16, offsetHexDigits: 8, baseFontSize: 11.5)
        let style = HexRowTextStyle.make(font: metrics.font, theme: theme, generation: 1)

        // Full 16-byte row with zero bytes before and after the 8-byte group gap
        let fullBytes: [UInt8] = [
            0x4D, 0x5A, 0x90, 0x00, 0x03, 0x20, 0x41, 0x7E,
            0x00, 0x42, 0x43, 0x7F, 0x00, 0xFF, 0x44, 0x00,
        ]
        let fullRow = HexInspectionService.formatRow(
            bytes: fullBytes[...],
            baseOffset: 0,
            bytesPerRow: 16,
            uppercaseHex: true,
            offsetHexDigits: 8,
            insertEightByteGroupGap: true
        )

        let fullCell = HexRowCellView(frame: NSRect(x: 0, y: 0, width: 640, height: 20))
        fullCell.configure(
            row: fullRow,
            offsetHexDigits: 8,
            baseFontSize: 11.5,
            metrics: metrics,
            style: style,
            selectedByteRange: 32..<36,
            highlightedMatchRange: nil
        )
        try drawCellOffscreen(fullCell)
        #expect(fullCell.textDrawCallCountForTesting == 3)
        #expect(fullCell.highlightLoopExecutionCountForTesting == 0)

        let fullHexAttr = try #require(fullCell.hexAttributedStringForTesting)
        let fullASCIIAttr = try #require(fullCell.asciiAttributedStringForTesting)
        #expect(fullHexAttr.string == fullRow.hexText)
        #expect(fullASCIIAttr.string == fullRow.asciiText)

        let hexColor0 = fullHexAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let hexColor3 = fullHexAttr.attribute(.foregroundColor, at: 9, effectiveRange: nil) as? NSColor
        let hexColor8 = fullHexAttr.attribute(.foregroundColor, at: 25, effectiveRange: nil) as? NSColor
        let hexColor9 = fullHexAttr.attribute(.foregroundColor, at: 28, effectiveRange: nil) as? NSColor
        #expect(hexColor0 == theme.inkPrimary)
        #expect(hexColor3 == theme.inkTertiary)
        #expect(hexColor8 == theme.inkTertiary)
        #expect(hexColor9 == theme.inkPrimary)

        let asciiColor0 = fullASCIIAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let asciiColor3 = fullASCIIAttr.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        let asciiColor8 = fullASCIIAttr.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? NSColor
        let asciiColor9 = fullASCIIAttr.attribute(.foregroundColor, at: 9, effectiveRange: nil) as? NSColor
        let asciiColor11 = fullASCIIAttr.attribute(.foregroundColor, at: 11, effectiveRange: nil) as? NSColor
        #expect(asciiColor0 == theme.inkPrimary)
        #expect(asciiColor3 == theme.inkTertiary)
        #expect(asciiColor8 == theme.inkTertiary)
        #expect(asciiColor9 == theme.inkPrimary)
        #expect(asciiColor11 == theme.inkTertiary)

        // Updating selection to intersect the row executes the highlight loop
        fullCell.updateSelection(selectedByteRange: 2..<5, highlightedMatchRange: nil, markNeedsDisplay: true)
        try drawCellOffscreen(fullCell)
        #expect(fullCell.highlightLoopExecutionCountForTesting == 1)

        // Partial final row (4 bytes in 16-byte mode)
        let partialBytes: [UInt8] = [0xDE, 0x00, 0x41, 0xFF]
        let partialRow = HexInspectionService.formatRow(
            bytes: partialBytes[...],
            baseOffset: 16,
            bytesPerRow: 16,
            uppercaseHex: true,
            offsetHexDigits: 8,
            insertEightByteGroupGap: true
        )
        let partialCell = HexRowCellView(frame: NSRect(x: 0, y: 0, width: 640, height: 20))
        partialCell.configure(
            row: partialRow,
            offsetHexDigits: 8,
            baseFontSize: 11.5,
            metrics: metrics,
            style: style,
            selectedByteRange: nil,
            highlightedMatchRange: nil
        )
        try drawCellOffscreen(partialCell)
        let partialHexAttr = try #require(partialCell.hexAttributedStringForTesting)
        let partialASCIIAttr = try #require(partialCell.asciiAttributedStringForTesting)
        #expect(partialASCIIAttr.length == 4)
        #expect((partialHexAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == theme.inkPrimary)
        #expect((partialHexAttr.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor) == theme.inkTertiary)
        #expect((partialASCIIAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == theme.inkTertiary)
        #expect((partialASCIIAttr.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor) == theme.inkPrimary)
        #expect((partialASCIIAttr.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor) == theme.inkTertiary)

        // Hit testing matches byte rects on both full and partial rows
        for idx in [0, 3, 7, 8, 12, 15] {
            let hexMidX = metrics.hexByteRect(index: idx, rowHeight: 20).midX
            let asciiMidX = metrics.asciiCharRect(index: idx, rowHeight: 20).midX
            #expect(metrics.byteIndex(at: hexMidX, byteCount: fullBytes.count) == idx)
            #expect(metrics.byteIndex(at: asciiMidX, byteCount: fullBytes.count) == idx)
        }
        let partialByte2X = metrics.asciiCharRect(index: 2, rowHeight: 20).midX
        let partialOutOfBoundsX = metrics.asciiCharRect(index: 10, rowHeight: 20).midX
        #expect(metrics.byteIndex(at: partialByte2X, byteCount: partialBytes.count) == 2)
        #expect(metrics.byteIndex(at: partialOutOfBoundsX, byteCount: partialBytes.count) == nil)
    }

    @Test("HexViewerView updates affected visible cells in place during selection drags without full reloads")
    @MainActor
    func inPlaceSelectionUpdatesWithoutFullVisibleRowReloads() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-inplace")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("selection.bin", isDirectory: false)
        let bytes = Data((0..<1024).map { UInt8($0 & 0xFF) })
        try bytes.write(to: fileURL)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 680, height: 480))
        window.contentView = viewer
        #expect(viewer.load(url: fileURL) == true)
        viewer.layoutSubtreeIfNeeded()
        viewer.tableViewForTesting.layoutSubtreeIfNeeded()

        var callbackCount = 0
        viewer.onSelectionChanged = { _ in
            callbackCount += 1
        }

        let baselineReloads = viewer.visibleRowReloadCountForTesting
        viewer.selectByteRange(0..<4)
        #expect(viewer.selectedByteRange == 0..<4)
        #expect(viewer.visibleRowReloadCountForTesting == baselineReloads)
        #expect(callbackCount == 1)
        #expect(viewer.selectedHexString() == "00 01 02 03")
        #expect(viewer.selectedASCIIString() == "....")

        if let row0Cell = viewer.visibleCellForTesting(row: 0) {
            #expect(row0Cell.selectedByteRangeForTesting == 0..<4)
        }

        // Selecting the exact same range returns early without notifying or redrawing
        let updatesAfterFirst = viewer.inPlaceSelectionUpdateCountForTesting
        viewer.selectByteRange(0..<4)
        #expect(callbackCount == 1)
        #expect(viewer.inPlaceSelectionUpdateCountForTesting == updatesAfterFirst)
        #expect(viewer.visibleRowReloadCountForTesting == baselineReloads)

        // Extending selection from 0..<20 to 0..<21 only invalidates row 1 for display
        viewer.selectByteRange(0..<20)
        let displaysBeforeSingleByteTick = viewer.inPlaceSelectionDisplayCountForTesting
        viewer.selectByteRange(0..<21)
        #expect(viewer.visibleRowReloadCountForTesting == baselineReloads)
        if let row0Cell = viewer.visibleCellForTesting(row: 0),
            let row1Cell = viewer.visibleCellForTesting(row: 1)
        {
            #expect(row0Cell.selectedByteRangeForTesting == 0..<21)
            #expect(row1Cell.selectedByteRangeForTesting == 0..<21)
            #expect(viewer.inPlaceSelectionDisplayCountForTesting - displaysBeforeSingleByteTick == 1)
        }
    }

    @Test("Benchmark: 50 visible rows draw in 3 batched calls per row and 100-tick drag avoids reloads")
    @MainActor
    func benchmark50VisibleRowsAnd100TickSelectionDrag() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-bench")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("bench.bin", isDirectory: false)
        let payload = Data((0..<4096).map { UInt8(($0 * 37) & 0xFF) })
        try payload.write(to: fileURL)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 1080),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 680, height: 1080))
        window.contentView = viewer
        #expect(viewer.load(url: fileURL) == true)
        viewer.layoutSubtreeIfNeeded()
        viewer.tableViewForTesting.layoutSubtreeIfNeeded()

        let cachedMetrics = try #require(viewer.cachedRowMetricsForTesting)
        let clock = ContinuousClock()

        HexRowMetrics.computeCountForTesting = 0
        var totalTextDraws = 0
        var totalHighlightLoops = 0
        let renderElapsed = try clock.measure {
            for row in 0..<50 {
                let cell = try #require(
                    viewer.tableView(viewer.tableViewForTesting, viewFor: nil, row: row) as? HexRowCellView
                )
                cell.frame = NSRect(x: 0, y: 0, width: cachedMetrics.width, height: 20)
                let drawsBefore = cell.textDrawCallCountForTesting
                let loopsBefore = cell.highlightLoopExecutionCountForTesting
                try drawCellOffscreen(cell)
                totalTextDraws += cell.textDrawCallCountForTesting - drawsBefore
                totalHighlightLoops += cell.highlightLoopExecutionCountForTesting - loopsBefore
            }
        }

        // 50 rows * 3 batched draws = 150 (down from 1,650), 0 metric recomputations, 0 highlight loops
        #expect(totalTextDraws == 150)
        #expect(totalHighlightLoops == 0)
        #expect(HexRowMetrics.computeCountForTesting == 0)
        #expect(renderElapsed < .seconds(5))

        // 100-tick selection drag across visible rows
        let reloadsBeforeDrag = viewer.visibleRowReloadCountForTesting
        let displaysBeforeDrag = viewer.inPlaceSelectionDisplayCountForTesting
        let dragElapsed = clock.measure {
            for tick in 1...100 {
                viewer.selectByteRange(0..<Int64(tick))
            }
        }

        #expect(viewer.visibleRowReloadCountForTesting == reloadsBeforeDrag)
        #expect(HexRowMetrics.computeCountForTesting == 0)
        #expect(viewer.inPlaceSelectionDisplayCountForTesting - displaysBeforeDrag <= 100)
        #expect(dragElapsed < .seconds(5))
    }
}
