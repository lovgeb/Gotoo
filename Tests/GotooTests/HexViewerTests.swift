import AppKit
import Foundation
import os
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

    @Test("HexInspectionService searchBytes executes on BlockingIOExecutor and handles offset boundaries")
    func searchBytesExecutesOnBlockingIOExecutorAndHandlesBoundaries() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-executor")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("executor.bin", isDirectory: false)
        let fileSize = 20_480
        var data = Data(repeating: 0x33, count: fileSize)
        let marker: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        let boundaryOffset = 12_286
        data.replaceSubrange(boundaryOffset..<(boundaryOffset + marker.count), with: marker)
        try data.write(to: fileURL)

        let executorChecks = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let found = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: 0,
            chunkSize: 4096,
            onChunkReadForTesting: {
                executorChecks.withLock { $0.append(BlockingIOExecutor.isRunningOnExecutorForTesting) }
            }
        )
        #expect(found == Int64(boundaryOffset))

        let checks = executorChecks.withLock { $0 }
        #expect(!checks.isEmpty)
        #expect(checks.allSatisfy { $0 })

        let atEOF = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: Int64(fileSize)
        )
        #expect(atEOF == nil)

        await #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
            _ = try await HexInspectionService.searchBytes(
                in: fileURL,
                pattern: marker,
                startingAt: Int64(fileSize + 1)
            )
        }
    }

    @Test("HexInspectionService searchBytes respects Task cancellation promptly")
    func searchBytesRespectsTaskCancellationPromptly() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("cancel.bin", isDirectory: false)
        let data = Data(repeating: 0x22, count: 16 * 1024 * 1024)
        try data.write(to: fileURL)

        let chunkCounter = OSAllocatedUnfairLock(initialState: 0)
        let releaseFirstChunk = DispatchSemaphore(value: 0)
        defer { releaseFirstChunk.signal() }

        let searchTask = Task {
            try await HexInspectionService.searchBytes(
                in: fileURL,
                pattern: [0xDE, 0xAD, 0xBE, 0xEF],
                startingAt: 0,
                chunkSize: 64 * 1024,
                onChunkReadForTesting: {
                    let count = chunkCounter.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 {
                        _ = releaseFirstChunk.wait(timeout: .now() + .seconds(2))
                    }
                }
            )
        }

        let startDeadline = ContinuousClock.now + .seconds(2)
        while chunkCounter.withLock({ $0 }) < 1 && ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(chunkCounter.withLock { $0 } >= 1)

        let cancelStart = ContinuousClock.now
        searchTask.cancel()
        releaseFirstChunk.signal()

        await #expect(throws: CancellationError.self) {
            _ = try await searchTask.value
        }

        let cancelElapsed = ContinuousClock.now - cancelStart
        #expect(cancelElapsed < .seconds(1))
        #expect(chunkCounter.withLock { $0 } <= 2)
    }

    @Test("HexInspectionService searchBytes 64 MiB benchmark opens file once compared to per-chunk readRangeNoFollow")
    func searchBytesBenchmarkReusesSingleOpen() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-bench")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileSize = 64 * 1024 * 1024
        let pattern: [UInt8] = [0x51, 0x7A, 0x9C, 0xE3, 0x42, 0x19, 0x8B, 0xF0]
        let expectedOffset = Int64(fileSize - 16)

        let fileURL = dir.appendingPathComponent("bench-64mib.bin", isDirectory: false)
        var data = Data(repeating: 0x00, count: fileSize)
        data.replaceSubrange(Int(expectedOffset)..<(Int(expectedOffset) + pattern.count), with: pattern)
        try data.write(to: fileURL)

        let openCount = OSAllocatedUnfairLock(initialState: 0)
        let observerID = POSIXRegularFileIO.addOpenObserverForTesting { openedURL in
            if openedURL == fileURL {
                openCount.withLock { $0 += 1 }
            }
        }
        defer { POSIXRegularFileIO.removeOpenObserverForTesting(observerID) }

        let baselineStart = ContinuousClock.now
        let baselineMatch = try baselineSearchUsingReadRangeNoFollow(
            in: fileURL,
            pattern: pattern,
            chunkSize: HexInspectionService.defaultPageSize
        )
        let baselineDuration = ContinuousClock.now - baselineStart
        let baselineOpenCount = openCount.withLock { value -> Int in
            let count = value
            value = 0
            return count
        }

        let optimizedStart = ContinuousClock.now
        let optimizedMatch = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: pattern,
            startingAt: 0
        )
        let optimizedDuration = ContinuousClock.now - optimizedStart
        let optimizedOpenCount = openCount.withLock { $0 }

        #expect(baselineMatch == expectedOffset)
        #expect(optimizedMatch == expectedOffset)
        #expect(baselineOpenCount == fileSize / HexInspectionService.defaultPageSize)
        #expect(optimizedOpenCount == 1)
        #expect(baselineDuration > .zero)
        #expect(optimizedDuration > .zero)
    }

    private func baselineSearchUsingReadRangeNoFollow(
        in url: URL,
        pattern: [UInt8],
        chunkSize: Int
    ) throws -> Int64? {
        let overlap = pattern.count - 1
        var currentOffset: Int64 = 0
        var tail: [UInt8] = []

        while true {
            let (chunkData, fileSize) = try POSIXRegularFileIO.readRangeNoFollow(
                at: url,
                offset: currentOffset,
                length: chunkSize
            )
            if chunkData.isEmpty {
                return nil
            }

            let chunkStartOffset = currentOffset - Int64(tail.count)
            var window: [UInt8]
            if tail.isEmpty {
                window = Array(chunkData)
            } else {
                window = tail
                window.append(contentsOf: chunkData)
            }

            if let matchIndex = baselineIndexOfSubsequence(pattern, in: window) {
                return chunkStartOffset + Int64(matchIndex)
            }

            currentOffset += Int64(chunkData.count)
            if currentOffset >= fileSize {
                return nil
            }

            if overlap > 0 {
                tail = window.count >= overlap ? Array(window.suffix(overlap)) : window
            } else {
                tail = []
            }
        }
    }

    private func baselineIndexOfSubsequence(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        let needleCount = needle.count
        guard needleCount > 0, haystack.count >= needleCount else { return nil }
        let firstByte = needle[0]
        let limit = haystack.count - needleCount

        var i = 0
        while i <= limit {
            if haystack[i] == firstByte {
                var matched = true
                for j in 1..<needleCount where haystack[i + j] != needle[j] {
                    matched = false
                    break
                }
                if matched {
                    return i
                }
            }
            i += 1
        }
        return nil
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
    func peekHexModeRoutingAndShortcuts() async throws {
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
        await overlay.hexViewerForTesting.waitForPendingLoadForTesting()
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
    func hexRowMetricsCacheReuseAcrossRows() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-metrics-cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("metrics.bin", isDirectory: false)
        let payload = Data((0..<1600).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        #expect(viewer.load(url: fileURL) == true)
        await viewer.waitForPendingLoadForTesting()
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
    func inPlaceSelectionUpdatesWithoutFullVisibleRowReloads() async throws {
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
        await viewer.waitForPendingLoadForTesting()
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
    func benchmark50VisibleRowsAnd100TickSelectionDrag() async throws {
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
        await viewer.waitForPendingLoadForTesting()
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

    // MARK: - 6. BlockingIOExecutor Offload, Deduplication, Edge Cases & Benchmarks

    private final class LockedRecorder<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []

        func append(_ item: T) {
            lock.lock()
            items.append(item)
            lock.unlock()
        }

        func snapshot() -> [T] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private struct ExecutorObservation: Sendable {
        let onExecutor: Bool
        let onMainThread: Bool
        let offset: Int64
        let length: Int
    }

    @Test("Async page open, prefetch, range copy, and binary diff excerpt run on BlockingIOExecutor off main thread")
    @MainActor
    func asyncHexAndBinaryDiffReadsRunOnBlockingIOExecutor() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.bin", isDirectory: false)
        let fileB = dir.appendingPathComponent("b.bin", isDirectory: false)
        var dataA = Data((0..<24_576).map { UInt8($0 & 0xFF) })
        var dataB = dataA
        dataA[500] = 0xAA
        dataB[500] = 0xBB
        try dataA.write(to: fileA)
        try dataB.write(to: fileB)

        let observations = LockedRecorder<ExecutorObservation>()
        let recordingReader: @Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64) = { url, offset, length in
            observations.append(
                ExecutorObservation(
                    onExecutor: BlockingIOExecutor.isRunningOnExecutorForTesting,
                    onMainThread: Thread.isMainThread,
                    offset: offset,
                    length: length
                )
            )
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }

        let cache = HexPageCache(pageSize: 4096, maxCachedPages: 4)
        cache.readRangeProviderForTesting = recordingReader

        let size = try await cache.openAsync(url: fileA)
        #expect(size == 24_576)
        #expect(cache.cachedBytes(at: 0, length: 4) == [0, 1, 2, 3])
        #expect(cache.cachedBytes(at: 4096, length: 4) == nil)

        #expect(cache.prefetchPage(pageIndex: 1) == true)
        await cache.waitForInFlightPrefetchesForTesting()
        #expect(cache.cachedBytes(at: 4096, length: 4) == [0, 1, 2, 3])

        let copied = try await cache.bytesAsync(at: 8192, length: 8192)
        #expect(copied.count == 8192)

        let excerpt = await HexInspectionService.loadBinaryDiffExcerptAsync(
            leftURL: fileA,
            rightURL: fileB,
            around: 500,
            contextRowsBefore: 1,
            totalRows: 4,
            bytesPerRow: 16,
            readRange: recordingReader
        )
        #expect(excerpt != nil)

        let recorded = observations.snapshot()
        #expect(recorded.count >= 6)
        let allOnExecutor = recorded.allSatisfy { $0.onExecutor && !$0.onMainThread }
        #expect(allOnExecutor)
    }

    @Test("Rapid file switches drop stale openAsync and prefetchPage completions")
    @MainActor
    func rapidFileSwitchesDropStaleCompletions() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-rapid-switch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("first.bin", isDirectory: false)
        let fileB = dir.appendingPathComponent("second.bin", isDirectory: false)
        try Data(repeating: 0x11, count: 16_384).write(to: fileA)
        try Data(repeating: 0x22, count: 8_192).write(to: fileB)

        let fileAEntered = DispatchSemaphore(value: 0)
        let releaseFileA = DispatchSemaphore(value: 0)

        let cache = HexPageCache(pageSize: 4096, maxCachedPages: 4)
        cache.readRangeProviderForTesting = { url, offset, length in
            if url == fileA {
                fileAEntered.signal()
                _ = releaseFileA.wait(timeout: .now() + .seconds(5))
            }
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }

        let openATask = Task { @MainActor in
            try? await cache.openAsync(url: fileA)
        }

        await BlockingIOExecutor.run {
            _ = fileAEntered.wait(timeout: .now() + .seconds(5))
        }

        let sizeB = try await cache.openAsync(url: fileB)
        #expect(sizeB == 8_192)
        #expect(cache.url == fileB)

        releaseFileA.signal()
        _ = await openATask.value

        #expect(cache.url == fileB)
        #expect(cache.fileSize == 8_192)
        #expect(cache.cachedBytes(at: 0, length: 4) == [0x22, 0x22, 0x22, 0x22])

        // Also verify reset() drops an in-flight prefetchPage completion.
        let prefetchEntered = DispatchSemaphore(value: 0)
        let releasePrefetch = DispatchSemaphore(value: 0)
        cache.readRangeProviderForTesting = { url, offset, length in
            if offset == 4096 {
                prefetchEntered.signal()
                _ = releasePrefetch.wait(timeout: .now() + .seconds(5))
            }
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }
        #expect(cache.prefetchPage(pageIndex: 1) == true)
        await BlockingIOExecutor.run {
            _ = prefetchEntered.wait(timeout: .now() + .seconds(5))
        }
        cache.reset()
        releasePrefetch.signal()
        try await Task.sleep(for: .milliseconds(30))
        #expect(cache.url == nil)
        #expect(cache.cachedPageCount == 0)
    }

    @Test("Concurrent page misses deduplicate into a single BlockingIOExecutor read")
    @MainActor
    func concurrentPageMissesDeduplicateReads() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-dedup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("dedup.bin", isDirectory: false)
        var data = Data(repeating: 0x00, count: 16_384)
        data.replaceSubrange(4096..<4100, with: [0xDE, 0xAD, 0xBE, 0xEF])
        try data.write(to: fileURL)

        let page1Entered = DispatchSemaphore(value: 0)
        let releasePage1 = DispatchSemaphore(value: 0)
        let page1ReadCount = LockedRecorder<Int64>()

        let cache = HexPageCache(pageSize: 4096, maxCachedPages: 4)
        cache.readRangeProviderForTesting = { url, offset, length in
            if offset == 4096 {
                page1ReadCount.append(offset)
                page1Entered.signal()
                _ = releasePage1.wait(timeout: .now() + .seconds(5))
            }
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }

        _ = try await cache.openAsync(url: fileURL)
        #expect(cache.cachedBytes(at: 4096, length: 4) == nil)

        #expect(cache.prefetchPage(pageIndex: 1) == true)
        #expect(cache.prefetchPage(pageIndex: 1) == false)
        #expect(cache.prefetchPage(pageIndex: 1) == false)
        #expect(cache.inFlightPageCountForTesting == 1)

        await BlockingIOExecutor.run {
            _ = page1Entered.wait(timeout: .now() + .seconds(5))
        }
        releasePage1.signal()
        await cache.waitForInFlightPrefetchesForTesting()

        #expect(page1ReadCount.snapshot().count == 1)
        #expect(cache.inFlightPageCountForTesting == 0)
        #expect(cache.cachedBytes(at: 4096, length: 4) == [0xDE, 0xAD, 0xBE, 0xEF])
    }

    @Test("Binary diff excerpt uses single-pass clamping without redundant length-0 probe past EOF")
    func binaryDiffExcerptSinglePassClampingPastEOF() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-eof-clamp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let leftURL = dir.appendingPathComponent("short.bin", isDirectory: false)
        let rightURL = dir.appendingPathComponent("long.bin", isDirectory: false)
        try Data(repeating: 0xAA, count: 16).write(to: leftURL)
        var rightData = Data(repeating: 0xAA, count: 128)
        rightData[96] = 0x55
        try rightData.write(to: rightURL)

        let calls = LockedRecorder<ExecutorObservation>()
        let countingReader: @Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64) = { url, offset, length in
            calls.append(
                ExecutorObservation(
                    onExecutor: BlockingIOExecutor.isRunningOnExecutorForTesting,
                    onMainThread: Thread.isMainThread,
                    offset: offset,
                    length: length
                )
            )
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }

        let excerpt = try #require(
            await HexInspectionService.loadBinaryDiffExcerptAsync(
                leftURL: leftURL,
                rightURL: rightURL,
                around: 96,
                contextRowsBefore: 1,
                totalRows: 4,
                bytesPerRow: 16,
                readRange: countingReader
            )
        )

        let recordedCalls = calls.snapshot()
        #expect(recordedCalls.count == 2)
        let hasZeroLengthProbe = recordedCalls.contains { $0.length == 0 }
        #expect(!hasZeroLengthProbe)
        let allOnExecutor = recordedCalls.allSatisfy { $0.onExecutor && !$0.onMainThread }
        #expect(allOnExecutor)

        let diffRow = try #require(excerpt.rows.first { $0.offset == 96 })
        #expect(diffRow.leftBytes.isEmpty)
        #expect(diffRow.rightBytes.first == 0x55)
        #expect(diffRow.differingByteIndices.contains(0))
    }

    @Test("HexViewerView renders placeholder on cache miss, populates after prefetch, and handles async copy and truncation")
    @MainActor
    func hexViewerPlaceholderRefreshAsyncCopyAndTruncation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-view-async")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("two-pages.bin", isDirectory: false)
        var payload = Data(repeating: 0x33, count: 131_072)  // 2 * 64 KiB
        payload.replaceSubrange(65_536..<65_540, with: [0xCA, 0xFE, 0xBA, 0xBE])
        try payload.write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 400))
        viewer.layoutSubtreeIfNeeded()
        viewer.load(url: fileURL)
        await viewer.waitForPendingLoadForTesting()

        #expect(viewer.fileSize == 131_072)
        #expect(viewer.isRowPlaceholderForTesting(0) == false)

        // Row 4096 starts at byte offset 65_536 (page 1), which is not cached yet.
        #expect(viewer.isRowPlaceholderForTesting(4096) == true)
        await viewer.waitForPendingPrefetchesForTesting()
        #expect(viewer.isRowPlaceholderForTesting(4096) == false)

        // Async copy of an uncached selection on page 1 after resetting page 1 via a fresh load.
        viewer.load(url: fileURL)
        await viewer.waitForPendingLoadForTesting()
        viewer.selectByteRange(65_536..<65_540)
        #expect(viewer.selectedHexString() == nil)

        var copiedText: String?
        viewer.pasteboardWriterForTesting = { text in
            copiedText = text
        }
        #expect(viewer.copySelectedAsHex() == true)
        await viewer.waitForPendingCopyForTesting()
        #expect(copiedText == "CA FE BA BE")

        // File truncation between open and prefetch clamps fileSize cleanly.
        viewer.load(url: fileURL)
        await viewer.waitForPendingLoadForTesting()
        #expect(viewer.fileSize == 131_072)
        try Data(repeating: 0x44, count: 4096).write(to: fileURL)
        #expect(viewer.pageCacheForTesting.prefetchPage(pageIndex: 1) == true)
        await viewer.waitForPendingPrefetchesForTesting()
        #expect(viewer.fileSize == 4096)
    }

    @Test("InlineQuickLookSurface falls back from hex mode when async load fails")
    @MainActor
    func inlineQuickLookSurfaceFallsBackOnAsyncHexFailure() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingURL = dir.appendingPathComponent("missing.bin", isDirectory: false)
        let entry = FileEntry(url: missingURL, isDirectory: false, fileSize: 64)

        let surface = InlineQuickLookSurface(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        surface.disableLiveQuickLookView = true
        var failureCallbackFired = false
        let started = surface.displayHex(for: entry) {
            failureCallbackFired = true
        }
        #expect(started == true)
        await surface.hexViewerForTesting.waitForPendingLoadForTesting()

        #expect(failureCallbackFired == true)
        #expect(surface.displayMode != .hex)
    }

    @Test("Benchmark: main-thread blocking duration drops for cold-cache scroll, 1 MiB copy, and binary diff excerpt")
    @MainActor
    func benchmarkMainThreadBlockingBeforeAndAfterOffload() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-bench")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 5 MiB file (> 4 MiB default LRU ceiling) + comparison file for binary diff excerpt.
        let fileSize = 5 * 1024 * 1024
        let leftURL = dir.appendingPathComponent("bench-left.bin", isDirectory: false)
        let rightURL = dir.appendingPathComponent("bench-right.bin", isDirectory: false)
        var leftData = Data(repeating: 0x5A, count: fileSize)
        var rightData = Data(repeating: 0x5A, count: 128 * 1024)
        leftData[4096] = 0x10
        rightData[4096] = 0x20
        try leftData.write(to: leftURL)
        try rightData.write(to: rightURL)

        let slowReader: @Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64) = { url, offset, length in
            Thread.sleep(forTimeInterval: 0.002)
            return try POSIXRegularFileIO.readRangeNoFollow(at: url, offset: offset, length: length)
        }

        let clock = ContinuousClock()

        // 1. Cold-cache scroll past 4 MiB: sync baseline vs non-blocking cache miss + prefetch dispatch.
        let syncScrollCache = HexPageCache()
        syncScrollCache.readRangeProviderForTesting = slowReader
        _ = try syncScrollCache.open(url: leftURL)
        let syncScrollDuration = clock.measure {
            for page in 65..<70 {
                _ = syncScrollCache.bytes(at: Int64(page * HexInspectionService.defaultPageSize), length: 16)
            }
        }

        let asyncScrollCache = HexPageCache()
        asyncScrollCache.readRangeProviderForTesting = slowReader
        _ = try await asyncScrollCache.openAsync(url: leftURL)
        let asyncScrollMainThreadDuration = clock.measure {
            for page in 65..<70 {
                let offset = Int64(page * HexInspectionService.defaultPageSize)
                if asyncScrollCache.cachedBytes(at: offset, length: 16) == nil {
                    asyncScrollCache.prefetchPage(pageIndex: Int64(page))
                }
            }
        }
        await asyncScrollCache.waitForInFlightPrefetchesForTesting()
        #expect(asyncScrollMainThreadDuration < syncScrollDuration)

        // 2. 1 MiB selection copy: sync baseline vs async bytesAsync offload.
        let syncCopyCache = HexPageCache()
        syncCopyCache.readRangeProviderForTesting = slowReader
        _ = try syncCopyCache.open(url: leftURL)
        let syncCopyDuration = clock.measure {
            _ = syncCopyCache.bytes(at: 4 * 1024 * 1024, length: 1024 * 1024)
        }

        let asyncCopyCache = HexPageCache()
        asyncCopyCache.readRangeProviderForTesting = slowReader
        _ = try await asyncCopyCache.openAsync(url: leftURL)
        var copyTask: Task<[UInt8], Error>?
        let asyncCopyMainThreadDuration = clock.measure {
            copyTask = Task { @MainActor in
                try await asyncCopyCache.bytesAsync(at: 4 * 1024 * 1024, length: 1024 * 1024)
            }
        }
        let copiedBytes = try await #require(copyTask).value
        #expect(copiedBytes.count == 1024 * 1024)
        #expect(asyncCopyMainThreadDuration < syncCopyDuration)

        // 3. Binary diff excerpt loading: sync baseline vs async BlockingIOExecutor offload.
        let syncDiffDuration = clock.measure {
            _ = HexInspectionService.loadBinaryDiffExcerpt(
                leftURL: leftURL,
                rightURL: rightURL,
                around: 4096,
                readRange: slowReader
            )
        }

        var diffTask: Task<HexInspectionService.BinaryDiffExcerpt?, Never>?
        let asyncDiffMainThreadDuration = clock.measure {
            diffTask = Task { @MainActor in
                await HexInspectionService.loadBinaryDiffExcerptAsync(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    around: 4096,
                    readRange: slowReader
                )
            }
        }
        let asyncExcerpt = try await #require(diffTask).value
        #expect(asyncExcerpt != nil)
        #expect(asyncDiffMainThreadDuration < syncDiffDuration)
    }

    // MARK: - 7. Accessibility: Keyboard Navigation, Focus Rings, VoiceOver, Announcements & 200% Scale

    @MainActor
    private final class HexKeyableTestWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private final class HexMockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message: message, priority: priority))
        }
    }

    @MainActor
    private final class HexManualAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class Work: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var pending: [Work] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let work = Work(action: action)
            pending.append(work)
            return work
        }

        func flushAll() {
            let snapshot = pending
            pending.removeAll()
            for item in snapshot where !item.isCancelled {
                item.action()
            }
        }
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    @Test("HexViewerView supports arrow-key byte cursor movement, Home/End/Page navigation, and Shift-arrow range selection")
    @MainActor
    func keyboardByteNavigationAndRangeSelection() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-kb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("nav.bin", isDirectory: false)
        try Data((0..<128).map { UInt8($0) }).write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 140))
        viewer.layoutMode = .standard16
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()
        viewer.layoutSubtreeIfNeeded()

        viewer.selectByteRange(0..<1)
        #expect(viewer.focusedByteOffset == 0)
        #expect(viewer.tableViewForTesting.selectedRow == 0)

        // Right arrow moves to byte 1
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 124)))
        #expect(viewer.focusedByteOffset == 1)
        #expect(viewer.selectedByteRange == 1..<2)

        // Shift+Right extends selection to 1..<3
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 124, modifiers: [.shift])))
        #expect(viewer.focusedByteOffset == 2)
        #expect(viewer.selectedByteRange == 1..<3)

        // Down arrow moves to next row (+16 bytes) and collapses selection
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 125)))
        #expect(viewer.focusedByteOffset == 18)
        #expect(viewer.selectedByteRange == 18..<19)
        #expect(viewer.tableViewForTesting.selectedRow == 1)

        // Shift+Left extends backwards to 17..<19
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 123, modifiers: [.shift])))
        #expect(viewer.focusedByteOffset == 17)
        #expect(viewer.selectedByteRange == 17..<19)

        // Up arrow moves back to row 0 (byte 1)
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 126)))
        #expect(viewer.focusedByteOffset == 1)
        #expect(viewer.selectedByteRange == 1..<2)
        #expect(viewer.tableViewForTesting.selectedRow == 0)

        // Page Down advances by visible rows without shrinking the standard 720x140 viewport;
        // in a 140pt view (22pt header + hairline => ~117pt scroll viewport, 20pt rows => 5 visible rows,
        // pageStride = 80 bytes), Page Down from byte 1 lands at 1 + pageStride (81 < 127), so Page Up
        // returns symmetrically to byte 1 and a subsequent Page Up clamps to byte 0.
        #expect(viewer.hasHorizontalScrollerForTesting == false)
        let scrollView = try #require(viewer.tableViewForTesting.enclosingScrollView)
        let rowHeight = max(1, viewer.tableViewForTesting.rowHeight)
        let expectedPageRows = max(1, Int(floor(scrollView.contentView.bounds.height / rowHeight)))
        #expect(expectedPageRows >= 4 && expectedPageRows < 8)
        let expectedPageStride = Int64(expectedPageRows) * 16
        let expectedAfterPageDown = min(127, 1 + expectedPageStride)
        let expectedAfterPageUp = max(0, expectedAfterPageDown - expectedPageStride)

        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 121)))
        #expect(viewer.focusedByteOffset == expectedAfterPageDown)
        #expect(viewer.selectedByteRange == expectedAfterPageDown..<(expectedAfterPageDown + 1))

        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 116)))
        #expect(viewer.focusedByteOffset == expectedAfterPageUp)
        #expect(viewer.selectedByteRange == expectedAfterPageUp..<(expectedAfterPageUp + 1))

        // Another Page Up from byte 1 clamps cleanly to byte 0
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 116)))
        #expect(viewer.focusedByteOffset == 0)
        #expect(viewer.selectedByteRange == 0..<1)

        // End jumps to final byte; Home jumps to byte 0
        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 119)))
        #expect(viewer.focusedByteOffset == 127)
        #expect(viewer.selectedByteRange == 127..<128)

        #expect(viewer.handleKeyboardKeyDown(try makeKeyEvent(keyCode: 115)))
        #expect(viewer.focusedByteOffset == 0)
        #expect(viewer.selectedByteRange == 0..<1)
    }

    @Test("InWindowPeekOverlayView lets focused HexViewerView table consume Left/Right arrows while keeping Esc and stepping outside table")
    @MainActor
    func peekOverlayYieldsArrowsToFocusedHexTable() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-peek-hex-focus")
        defer { try? FileManager.default.removeItem(at: dir) }

        let binURL = dir.appendingPathComponent("a.bin", isDirectory: false)
        try Data((0..<32).map { UInt8($0) }).write(to: binURL)
        let entry = FileEntry(url: binURL, isDirectory: false, fileSize: 32)

        let window = HexKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.disableLiveQuickLookView = true
        window.contentView = overlay
        overlay.setFilmstripEntries([entry], activeIndex: 0)
        overlay.display(entry: entry, index: 0, total: 1)

        var stepNextCount = 0
        var dismissCount = 0
        overlay.onStepNext = { stepNextCount += 1 }
        overlay.onDismiss = { dismissCount += 1 }

        // Enter Hex mode
        #expect(overlay.handleKeyEvent(try makeKeyEvent(keyCode: 19, characters: "2", modifiers: [.command])))
        #expect(overlay.isHexModeActive == true)
        await overlay.hexViewerForTesting.waitForPendingLoadForTesting()

        // When byte table is NOT first responder, Right arrow still steps Peek
        #expect(window.makeFirstResponder(overlay))
        #expect(overlay.handleKeyEvent(try makeKeyEvent(keyCode: 124)) == true)
        #expect(stepNextCount == 1)

        // When byte table IS first responder, Peek yields Right arrow to HexViewerView
        #expect(window.makeFirstResponder(overlay.hexViewerForTesting.tableViewForTesting))
        #expect(overlay.hexViewerForTesting.isByteTableFirstResponder == true)
        #expect(overlay.handleKeyEvent(try makeKeyEvent(keyCode: 124)) == false)
        #expect(stepNextCount == 1)

        // Esc still dismisses Peek while byte table is focused
        #expect(overlay.handleKeyEvent(try makeKeyEvent(keyCode: 53)) == true)
        #expect(dismissCount == 1)
    }

    @Test("HexViewerView uses GotooAccessibleTableView and GotooAccessibleTableRowView with keyboard focus rings")
    @MainActor
    func accessibleTableFocusRingState() async throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let dir = try makeTempDir(prefix: "gotoo-hex-focus-ring")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("ring.bin", isDirectory: false)
        try Data((0..<32).map { UInt8($0) }).write(to: fileURL)

        let window = HexKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        window.contentView = viewer
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()
        viewer.layoutSubtreeIfNeeded()

        let table = try #require(viewer.tableViewForTesting as? GotooAccessibleTableView)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let rowView = try #require(table.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)

        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Keyboard focus activates focus ring and initializes focusedByteOffset
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(window.makeFirstResponder(table))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)
        #expect(viewer.focusedByteOffset == 0)

        // Mouse click suppresses focus ring
        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 12, y: 12),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(window.makeFirstResponder(nil))
        #expect(window.makeFirstResponder(table))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)
    }

    @Test("HexRowCellView exposes VoiceOver semantics and toolbar controls expose labels and toggle state")
    @MainActor
    func voiceOverRowSemanticsAndToolbarLabels() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-vo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("vo.bin", isDirectory: false)
        try Data([0x4D, 0x5A, 0x41, 0x42, 0x43, 0x44, 0x00, 0x7E]).write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 840, height: 320))
        viewer.showsToolbar = true
        viewer.layoutMode = .standard16
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()
        viewer.layoutSubtreeIfNeeded()

        // Verify row cell VoiceOver metadata
        viewer.selectByteRange(0..<2)
        let cell = try #require(viewer.tableViewForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true))
        #expect(cell.isAccessibilityElement() == true)
        #expect(cell.accessibilityRole() == .staticText)
        let label = try #require(cell.accessibilityLabel())
        #expect(label.contains("00000000"))
        #expect(label.contains("4D 5A"))
        #expect(label.contains("MZABCD.~"))
        let value = try #require(cell.accessibilityValue() as? String)
        #expect(value.contains("0x0"))
        #expect(value.contains("0x1"))

        // Verify toolbar field accessibility labels and help
        #expect(!(viewer.offsetFieldForTesting.accessibilityLabel() ?? "").isEmpty)
        #expect(!(viewer.offsetFieldForTesting.accessibilityHelp() ?? "").isEmpty)
        #expect(!(viewer.searchFieldForTesting.accessibilityLabel() ?? "").isEmpty)
        #expect(!(viewer.searchFieldForTesting.accessibilityHelp() ?? "").isEmpty)

        // Verify searchModeBtn toggle semantics and label updates
        let modeBtn = viewer.searchModeButtonForTesting
        #expect(modeBtn.isToggleable == true)
        #expect(modeBtn.isToggledOn == false)
        #expect(modeBtn.accessibilitySubrole() == .toggle)
        #expect((modeBtn.accessibilityValue() as? Int) == 0)
        let hexModeLabel = try #require(modeBtn.accessibilityLabel())
        #expect(hexModeLabel.contains("Hex") || hexModeLabel.contains("十六进制"))

        viewer.toggleSearchModeForTesting()
        #expect(viewer.searchMode == .utf8)
        #expect(modeBtn.isToggledOn == true)
        #expect((modeBtn.accessibilityValue() as? Int) == 1)
        let utf8ModeLabel = try #require(modeBtn.accessibilityLabel())
        #expect(utf8ModeLabel.contains("UTF-8"))
        #expect(utf8ModeLabel != hexModeLabel)
    }

    @Test("HexViewerView routes status updates through AccessibilityAnnouncementService with severity priorities")
    @MainActor
    func statusAnnouncementsBySeverityAndPeekForwarding() async throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.hexViewer.defaultDebounceInterval == 0.15)

        let dir = try makeTempDir(prefix: "gotoo-hex-announce")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("status.bin", isDirectory: false)
        try Data([0x4D, 0x5A, 0x00, 0x01, 0x02, 0x03]).write(to: fileURL)

        let poster = HexMockAnnouncementPoster()
        let scheduler = HexManualAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            isLowPriorityEnabled: { true }
        )

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.disableLiveQuickLookView = true
        overlay.announcementService = service
        let viewer = overlay.hexViewerForTesting
        #expect(viewer.announcementService === service)
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()

        // Error (.high) bypasses debounce immediately
        #expect(viewer.jumpToOffset(input: "0xZZZZ") == false)
        #expect(poster.posted.last?.priority == .high)
        #expect(poster.posted.last?.message == viewer.lastStatusMessage)

        // Jump outcome (.medium) posts after channel debounce
        #expect(viewer.jumpToOffset(input: "0x2") == true)
        scheduler.flushAll()
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message == viewer.lastStatusMessage)

        // Copy outcome (.medium)
        #expect(viewer.copySelectedAsHex() == true)
        scheduler.flushAll()
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message == viewer.lastStatusMessage)

        // Searching progress (.low)
        viewer.searchFieldForTesting.stringValue = "4D 5A"
        viewer.findNextForTesting()
        scheduler.flushAll()
        #expect(poster.posted.contains { $0.priority == .low })
        viewer.cancelSearch()
    }

    @Test("HexViewerView preserves scaled monospace legibility and wraps toolbar cleanly at 200% text scale")
    @MainActor
    func textScale200PercentLegibilityAndToolbarWrap() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir(prefix: "gotoo-hex-scale200")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("scaled.bin", isDirectory: false)
        try Data((0..<64).map { UInt8($0) }).write(to: fileURL)

        DesignTokens.configureTextScale(2.0)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
        viewer.showsToolbar = true
        viewer.layoutMode = .standard16
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()
        viewer.applyTextScale()
        _ = viewer.jumpToOffset(input: "0x10")
        viewer.layoutSubtreeIfNeeded()

        // Monospace bytes stay at full 200% scaled font size (not shrunk to 7.5pt)
        let expectedScaledMono = DesignTokens.fontMonospace(11.5).pointSize
        #expect(viewer.effectiveMonoFontSizeForTesting >= expectedScaledMono - 0.1)
        #expect(viewer.hasHorizontalScrollerForTesting == true)

        // Toolbar wraps cleanly so copy buttons are unclipped and statusLabel remains visible
        let tbBounds = viewer.toolbarContainerForTesting.bounds
        let minControlH = GotooScaledSheetLayout.controlHeight(24)
        #expect(viewer.copyHexButtonForTesting.frame.height >= minControlH - 0.5)
        #expect(viewer.copyASCIIButtonForTesting.frame.height >= minControlH - 0.5)
        #expect(viewer.copyHexButtonForTesting.frame.maxX <= tbBounds.maxX + 0.5)
        #expect(viewer.copyASCIIButtonForTesting.frame.maxX <= tbBounds.maxX + 0.5)
        #expect(viewer.statusLabelForTesting.isHidden == false)
        #expect(viewer.statusLabelForTesting.frame.width > 0)
    }

    // MARK: - 8. Search State Reset, Wrap-Around, Cancellation & Narrow Status

    @MainActor
    private func waitForSearchCompletion(in viewer: HexViewerView, timeout: Duration = .seconds(2)) async throws {
        let deadline = ContinuousClock.now + timeout
        while viewer.isSearchingForTesting && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
            await Task.yield()
        }
        #expect(viewer.isSearchingForTesting == false)
    }

    @Test("HexInspectionService searchBytes respects endingBefore across chunk boundaries")
    func searchBytesRespectsEndingBeforeAcrossChunkBoundaries() async throws {
        let dir = try makeTempDir(prefix: "gotoo-hex-bounded")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("bounded.bin", isDirectory: false)
        var data = Data(repeating: 0x11, count: 12_288)
        let marker: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE]
        let firstOffset = 4094
        let secondOffset = 8192
        data.replaceSubrange(firstOffset..<(firstOffset + marker.count), with: marker)
        data.replaceSubrange(secondOffset..<(secondOffset + marker.count), with: marker)
        try data.write(to: fileURL)

        let foundBeforeBoundary = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: 0,
            endingBefore: Int64(firstOffset + 1),
            chunkSize: 4096
        )
        #expect(foundBeforeBoundary == Int64(firstOffset))

        let excludedAtExactOffset = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: 0,
            endingBefore: Int64(firstOffset),
            chunkSize: 4096
        )
        #expect(excludedAtExactOffset == nil)

        let excludedSecondMatch = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: Int64(firstOffset + 1),
            endingBefore: Int64(secondOffset),
            chunkSize: 4096
        )
        #expect(excludedSecondMatch == nil)

        let includedSecondMatch = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: Int64(firstOffset + 1),
            endingBefore: Int64(secondOffset + 1),
            chunkSize: 4096
        )
        #expect(includedSecondMatch == Int64(secondOffset))

        let emptyRange = try await HexInspectionService.searchBytes(
            in: fileURL,
            pattern: marker,
            startingAt: 4096,
            endingBefore: 4096,
            chunkSize: 4096
        )
        #expect(emptyRange == nil)
    }

    @Test("HexViewerView resets lastSearchOffset on searchField edits, programmatic changes, and mode toggles")
    @MainActor
    func searchStateResetsOnEditAndModeToggle() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-reset")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("reset.bin", isDirectory: false)
        var data = Data(repeating: 0x00, count: 64)
        data.replaceSubrange(4..<6, with: [0xAA, 0xBB])
        data.replaceSubrange(8..<13, with: Array("HELLO".utf8))
        data.replaceSubrange(48..<50, with: [0xCC, 0xDD])
        try data.write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        viewer.showsToolbar = true
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()

        // Find later match first
        viewer.searchFieldForTesting.stringValue = "CC DD"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 48..<50)
        #expect(viewer.lastSearchOffsetForTesting == 49)

        // Interactive edit via onTextChanged resets cursor, highlight, and stale search status
        viewer.searchFieldForTesting.stringValue = "AA BB"
        viewer.searchFieldForTesting.onTextChanged?("AA BB")
        #expect(viewer.lastSearchOffsetForTesting == 0)
        #expect(viewer.highlightedMatchRange == nil)
        #expect(viewer.lastStatusMessage.isEmpty)

        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 4..<6)

        // Programmatic query change without onTextChanged still resets cursor and finds earlier match
        viewer.searchFieldForTesting.stringValue = "CC DD"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 48..<50)

        viewer.searchFieldForTesting.stringValue = "AA BB"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 4..<6)

        // Toggling searchMode resets cursor, highlight, and stale search status
        viewer.toggleSearchModeForTesting()
        #expect(viewer.searchMode == .utf8)
        #expect(viewer.lastSearchOffsetForTesting == 0)
        #expect(viewer.highlightedMatchRange == nil)
        #expect(viewer.lastStatusMessage.isEmpty)

        viewer.searchFieldForTesting.stringValue = "HELLO"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 8..<13)
    }

    @Test("HexViewerView wraps around EOF on Find Next and reports Not found only when absent")
    @MainActor
    func findNextWrapsAroundEOFAndReportsNotFoundWhenAbsent() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-wrap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("wrap.bin", isDirectory: false)
        var data = Data(repeating: 0x10, count: 64)
        data.replaceSubrange(2..<4, with: [0xDE, 0xAD])
        data.replaceSubrange(30..<32, with: [0xDE, 0xAD])
        data[63] = 0xFF
        try data.write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        viewer.showsToolbar = true
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()

        let notFoundText = GotooL10n.text("hex.status.notFound", defaultValue: "Not found")
        let wrappedFmt = GotooL10n.text("hex.status.wrappedFoundAtOffset", defaultValue: "Match at 0x%llX (wrapped)")

        viewer.searchFieldForTesting.stringValue = "DE AD"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 2..<4)

        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 30..<32)

        // Third find wraps to offset 2 instead of reporting Not found
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 2..<4)
        #expect(viewer.lastStatusMessage == String(format: wrappedFmt, Int64(2)))
        #expect(viewer.lastStatusMessage != notFoundText)

        // Match at final byte (EOF) wraps cleanly back to itself
        viewer.searchFieldForTesting.stringValue = "FF"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 63..<64)

        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == 63..<64)
        #expect(viewer.lastStatusMessage == String(format: wrappedFmt, Int64(63)))

        // Absent pattern reports Not found
        viewer.searchFieldForTesting.stringValue = "BA AD F0 0D"
        viewer.findNextForTesting()
        try await waitForSearchCompletion(in: viewer)
        #expect(viewer.highlightedMatchRange == nil)
        #expect(viewer.lastSearchOffsetForTesting == 0)
        #expect(viewer.lastStatusMessage == notFoundText)
    }

    @Test("HexViewerView clicking findNextBtn during active search cancels scan and restores Find button")
    @MainActor
    func clickingFindNextCancelsActiveSearch() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-ui-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("large.bin", isDirectory: false)
        try Data(repeating: 0x22, count: 512 * 1024).write(to: fileURL)

        let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        viewer.showsToolbar = true
        #expect(viewer.load(url: fileURL))
        await viewer.waitForPendingLoadForTesting()

        let chunkStarted = OSAllocatedUnfairLock(initialState: false)
        let releaseChunk = DispatchSemaphore(value: 0)
        defer { releaseChunk.signal() }

        viewer.onSearchChunkReadForTesting = {
            let shouldWait = chunkStarted.withLock { started -> Bool in
                if !started {
                    started = true
                    return true
                }
                return false
            }
            if shouldWait {
                _ = releaseChunk.wait(timeout: .now() + .seconds(2))
            }
        }

        viewer.searchFieldForTesting.stringValue = "DE AD BE EF"
        viewer.findNextForTesting()

        let startDeadline = ContinuousClock.now + .seconds(2)
        while !chunkStarted.withLock({ $0 }) && ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(1))
            await Task.yield()
        }

        let findBtn = viewer.findNextButtonForTesting
        #expect(viewer.isSearchingForTesting == true)
        #expect(findBtn.title == GotooL10n.text("hex.action.cancelSearch", defaultValue: "Cancel"))
        #expect(findBtn.symbolName == "xmark")
        #expect(viewer.lastStatusMessage == GotooL10n.text("hex.status.searching", defaultValue: "Searching…"))

        findBtn.performClick(nil)
        releaseChunk.signal()

        #expect(viewer.isSearchingForTesting == false)
        #expect(findBtn.title == GotooL10n.text("hex.action.findNext", defaultValue: "Find"))
        #expect(findBtn.symbolName == "magnifyingglass")
        #expect(viewer.lastStatusMessage == GotooL10n.text("hex.status.searchCancelled", defaultValue: "Search cancelled"))
    }

    @Test("HexViewerView keeps statusLabel visible on narrow Peek widths and uses hairline status strip fallback")
    @MainActor
    func narrowPeekWidthsKeepStatusVisible() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-hex-narrow-status")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("narrow.bin", isDirectory: false)
        try Data([0x4D, 0x5A, 0x90, 0x00, 0x41, 0x42, 0x43, 0x44]).write(to: fileURL)

        for width in [CGFloat(420), CGFloat(320)] {
            let viewer = HexViewerView(frame: NSRect(x: 0, y: 0, width: width, height: 320))
            viewer.showsToolbar = true
            #expect(viewer.load(url: fileURL))
            await viewer.waitForPendingLoadForTesting()
            viewer.layoutSubtreeIfNeeded()

            #expect(viewer.copyHexButtonForTesting.compactIconOnly == true)
            #expect(viewer.copyASCIIButtonForTesting.compactIconOnly == true)
            #expect(!(viewer.copyHexButtonForTesting.toolTip ?? "").isEmpty)
            #expect(!(viewer.copyASCIIButtonForTesting.toolTip ?? "").isEmpty)

            // Invalid offset
            #expect(viewer.jumpToOffset(input: "0xZZZZ") == false)
            viewer.layoutSubtreeIfNeeded()
            #expect(viewer.statusLabelForTesting.isHidden == false)
            #expect(!viewer.statusLabelForTesting.stringValue.isEmpty)
            #expect(viewer.statusLabelForTesting.frame.width > 0)

            // Invalid pattern
            viewer.searchFieldForTesting.stringValue = "4D5"
            viewer.findNextForTesting()
            viewer.layoutSubtreeIfNeeded()
            #expect(viewer.statusLabelForTesting.isHidden == false)
            #expect(!viewer.statusLabelForTesting.stringValue.isEmpty)
            #expect(viewer.statusLabelForTesting.frame.width > 0)

            // Copy confirmation
            viewer.selectByteRange(0..<2)
            #expect(viewer.copySelectedAsHex() == true)
            viewer.layoutSubtreeIfNeeded()
            #expect(viewer.statusLabelForTesting.isHidden == false)
            #expect(!viewer.statusLabelForTesting.stringValue.isEmpty)
            #expect(viewer.statusLabelForTesting.frame.width > 0)

            // Search result
            viewer.searchFieldForTesting.stringValue = "4D 5A"
            viewer.findNextForTesting()
            try await waitForSearchCompletion(in: viewer)
            viewer.layoutSubtreeIfNeeded()
            #expect(viewer.statusLabelForTesting.isHidden == false)
            #expect(!viewer.statusLabelForTesting.stringValue.isEmpty)
            #expect(viewer.statusLabelForTesting.frame.width > 0)
        }

        // Ultra-narrow width triggers compact hairline-separated status strip below toolbar
        let ultraNarrow = HexViewerView(frame: NSRect(x: 0, y: 0, width: 100, height: 320))
        ultraNarrow.showsToolbar = true
        #expect(ultraNarrow.load(url: fileURL))
        await ultraNarrow.waitForPendingLoadForTesting()
        #expect(ultraNarrow.jumpToOffset(input: "0xZZZZ") == false)
        ultraNarrow.layoutSubtreeIfNeeded()

        #expect(ultraNarrow.statusStripContainerForTesting.isHidden == false)
        #expect(ultraNarrow.statusStripDividerForTesting.isHidden == false)
        #expect(ultraNarrow.statusStripDividerForTesting.frame.height == DesignTokens.strokeHairline)
        #expect(ultraNarrow.statusLabelForTesting.superview === ultraNarrow.statusStripContainerForTesting)
        #expect(ultraNarrow.statusLabelForTesting.isHidden == false)
        #expect(ultraNarrow.statusLabelForTesting.frame.width > 0)

        // Inspector (showsToolbar = false) never shows toolbar or status strip
        ultraNarrow.showsToolbar = false
        ultraNarrow.layoutSubtreeIfNeeded()
        #expect(ultraNarrow.toolbarContainerForTesting.isHidden == true)
        #expect(ultraNarrow.statusStripContainerForTesting.isHidden == true)
        #expect(ultraNarrow.statusStripDividerForTesting.isHidden == true)
    }
}
