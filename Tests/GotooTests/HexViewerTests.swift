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
        panel.update(entries: [entry], forceReload: true)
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
}
