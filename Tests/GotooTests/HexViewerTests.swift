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

    // MARK: - 5. BlockingIOExecutor Offload, Deduplication, Edge Cases & Benchmarks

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
        let asyncExcerpt = await #require(diffTask).value
        #expect(asyncExcerpt != nil)
        #expect(asyncDiffMainThreadDuration < syncDiffDuration)
    }
}
