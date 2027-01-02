import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("File Split & Combine Streaming Tests", .serialized)
@MainActor
struct FileSplitCombineTests {

    private func makeTempDir(_ prefix: String = "gotoo-split-combine") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDeterministicData(byteCount: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        for idx in 0..<byteCount {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[idx] = UInt8(truncatingIfNeeded: state >> 33)
        }
        return Data(bytes)
    }

    private func waitUntil(
        timeoutSeconds: Double = 4.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for expected condition")
    }

    // MARK: - 1. Round-Trip Split & Combine (Custom Bytes, Part Count, Preset, Non-Divisible)

    @Test("Round-trip split by custom byte size and combine with CRC32 verification")
    func roundTripCustomSizeNonDivisible() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let splitDir = dir.appendingPathComponent("parts", isDirectory: true)
        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let originalData = makeDeterministicData(byteCount: 100_003)
        let sourceURL = srcDir.appendingPathComponent("payload.bin")
        try originalData.write(to: sourceURL)

        let splitOptions = FileSplitCombineService.SplitOptions(
            sourceURL: sourceURL,
            destinationDirectory: splitDir,
            sizingMode: .customBytes(30_000),
            generateCRCFile: true,
            allowOverwrite: false,
            bufferSize: 8_192
        )
        let splitResult = try FileSplitCombineService.split(options: splitOptions).get()
        #expect(splitResult.partURLs.count == 4)
        #expect(
            splitResult.partURLs.map(\.lastPathComponent) == [
                "payload.bin.001",
                "payload.bin.002",
                "payload.bin.003",
                "payload.bin.004",
            ])
        #expect(splitResult.totalBytes == 100_003)
        let crcURL = try #require(splitResult.crcFileURL)
        #expect(FileManager.default.fileExists(atPath: crcURL.path))

        let manifest = try FileSplitCombineService.CRCFileManifest.parse(from: crcURL).get()
        #expect(manifest.filename == "payload.bin")
        #expect(manifest.size == 100_003)
        #expect(manifest.crc32Hex == splitResult.crc32Hex)

        // Auto-discover from .001
        let discovery = try FileSplitCombineService.discoverCombineParts(from: [splitResult.partURLs[0]]).get()
        #expect(discovery.partURLs == splitResult.partURLs)
        #expect(discovery.crcFileURL == crcURL)
        #expect(discovery.suggestedOutputName == "payload.bin")
        #expect(discovery.totalBytes == 100_003)

        let combineOptions = FileSplitCombineService.CombineOptions(
            partURLs: discovery.partURLs,
            destinationDirectory: outDir,
            outputFileName: discovery.suggestedOutputName,
            crcFileURL: discovery.crcFileURL,
            verifyCRC: true,
            allowOverwrite: false,
            bufferSize: 8_192
        )
        let combineResult = try FileSplitCombineService.combine(options: combineOptions).get()
        #expect(combineResult.totalBytes == 100_003)
        #expect(combineResult.crc32Hex == splitResult.crc32Hex)
        #expect(combineResult.verification == .verified(crc32Hex: splitResult.crc32Hex))

        let combinedData = try Data(contentsOf: combineResult.outputURL)
        #expect(combinedData == originalData)
    }

    @Test("Round-trip split by target part count and discovery from .crc file")
    func roundTripByPartCountAndCRCDiscovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let originalData = makeDeterministicData(byteCount: 25_001)
        let sourceURL = dir.appendingPathComponent("archive.dat")
        try originalData.write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitOptions = FileSplitCombineService.SplitOptions(
            sourceURL: sourceURL,
            destinationDirectory: partsDir,
            sizingMode: .partCount(5),
            generateCRCFile: true,
            bufferSize: 4_096
        )
        let splitResult = try FileSplitCombineService.split(options: splitOptions).get()
        #expect(splitResult.partURLs.count == 5)
        let crcURL = try #require(splitResult.crcFileURL)

        let discovery = try FileSplitCombineService.discoverCombineParts(from: [crcURL]).get()
        #expect(discovery.partURLs.count == 5)
        #expect(discovery.suggestedOutputName == "archive.dat")

        let outDir = dir.appendingPathComponent("combined", isDirectory: true)
        let combineResult = try FileSplitCombineService.combine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: discovery.partURLs,
                destinationDirectory: outDir,
                outputFileName: discovery.suggestedOutputName,
                crcFileURL: discovery.crcFileURL,
                verifyCRC: true,
                bufferSize: 4_096
            )
        ).get()
        #expect(combineResult.verification == .verified(crc32Hex: splitResult.crc32Hex))
        #expect(try Data(contentsOf: combineResult.outputURL) == originalData)
    }

    @Test("Preset sizing modes and single-chunk edge case produce valid output")
    func presetSizingAndSingleChunkEdgeCase() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // FAT32 preset must stay strictly under 4 GiB - 1 (4,294,967,295 bytes).
        #expect(FileSplitCombineService.SplitSizePreset.mb4096.byteSize <= 4_294_967_295)

        let originalData = makeDeterministicData(byteCount: 1_024)
        let sourceURL = dir.appendingPathComponent("tiny.bin")
        try originalData.write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: partsDir,
                sizingMode: .preset(.mb10),
                generateCRCFile: true
            )
        ).get()
        #expect(splitResult.partURLs.count == 1)
        #expect(splitResult.partURLs[0].lastPathComponent == "tiny.bin.001")

        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        let combineResult = try FileSplitCombineService.combine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: splitResult.partURLs,
                destinationDirectory: outDir,
                outputFileName: "tiny.bin",
                crcFileURL: splitResult.crcFileURL,
                verifyCRC: true
            )
        ).get()
        #expect(try Data(contentsOf: combineResult.outputURL) == originalData)
    }

    @Test("Part count exceeding 999 uses 4-digit zero-padded part extensions")
    func partCountExceeding999UsesWiderPadding() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("wide.bin")
        try Data(repeating: 0xAB, count: 1_005).write(to: sourceURL)

        let plan = try FileSplitCombineService.planSplit(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: dir.appendingPathComponent("out", isDirectory: true),
                sizingMode: .customBytes(1)
            )
        ).get()
        #expect(plan.partCount == 1_005)
        #expect(plan.digitWidth == 4)
        #expect(plan.partURLs.first?.lastPathComponent == "wide.bin.0001")
        #expect(plan.partURLs.last?.lastPathComponent == "wide.bin.1005")
    }

    @Test("Empty 0-byte file is rejected cleanly")
    func emptyFileRejected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let emptyURL = dir.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)

        let result = FileSplitCombineService.planSplit(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: emptyURL,
                destinationDirectory: dir,
                sizingMode: .custom(value: 1, unit: .kb)
            )
        )
        if case .success = result {
            Issue.record("Expected 0-byte file split to fail")
        }
    }

    // MARK: - 2. CRC Corruption & Missing Parts Detection

    @Test("Combine detects corrupted part bytes against .crc and leaves no corrupt output")
    func combineDetectsCorruptedBytes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("doc.bin")
        try makeDeterministicData(byteCount: 16_384).write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: partsDir,
                sizingMode: .customBytes(4_096),
                generateCRCFile: true
            )
        ).get()

        // Flip a byte in part .002
        var part2Data = try Data(contentsOf: splitResult.partURLs[1])
        part2Data[100] ^= 0xFF
        try part2Data.write(to: splitResult.partURLs[1])

        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        let combineResult = FileSplitCombineService.combine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: splitResult.partURLs,
                destinationDirectory: outDir,
                outputFileName: "doc.bin",
                crcFileURL: splitResult.crcFileURL,
                verifyCRC: true
            )
        )
        if case .success = combineResult {
            Issue.record("Expected CRC32 verification failure on corrupted part")
        }
        let finalPath = outDir.appendingPathComponent("doc.bin").path
        #expect(!FileManager.default.fileExists(atPath: finalPath))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: outDir.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test("Combine detects missing part via size mismatch against .crc")
    func combineDetectsMissingPart() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("doc.bin")
        try makeDeterministicData(byteCount: 12_000).write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: partsDir,
                sizingMode: .customBytes(4_000),
                generateCRCFile: true
            )
        ).get()

        // Remove part .003 and try combining only .001 and .002 with the .crc manifest
        try FileManager.default.removeItem(at: splitResult.partURLs[2])
        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        let combineResult = FileSplitCombineService.combine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: Array(splitResult.partURLs.prefix(2)),
                destinationDirectory: outDir,
                outputFileName: "doc.bin",
                crcFileURL: splitResult.crcFileURL,
                verifyCRC: true
            )
        )
        if case .success = combineResult {
            Issue.record("Expected size mismatch failure when part is missing")
        }
        #expect(!FileManager.default.fileExists(atPath: outDir.appendingPathComponent("doc.bin").path))
    }

    // MARK: - 3. Cancellation & Cleanup via TransferPauseGate

    @Test("Cancelling split mid-stream via TransferPauseGate removes partial outputs and preserves source")
    func cancelSplitMidStreamCleansUpPartialOutputs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let originalData = makeDeterministicData(byteCount: 64_000)
        let sourceURL = dir.appendingPathComponent("large.bin")
        try originalData.write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let gate = TransferPauseGate()
        let result = FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: partsDir,
                sizingMode: .customBytes(16_000),
                generateCRCFile: true,
                bufferSize: 4_096
            ),
            pauseGate: gate,
            progress: { done, _ in
                if done >= 20_000 {
                    gate.cancel()
                }
            }
        )

        if case .success = result {
            Issue.record("Expected cancelled split to return failure")
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: partsDir.path)) ?? []
        #expect(remaining.isEmpty)
        #expect(try Data(contentsOf: sourceURL) == originalData)
    }

    @Test("Cancelling combine mid-stream via TransferPauseGate removes staging file")
    func cancelCombineMidStreamCleansUpStagingFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("large.bin")
        try makeDeterministicData(byteCount: 48_000).write(to: sourceURL)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: sourceURL,
                destinationDirectory: partsDir,
                sizingMode: .customBytes(12_000),
                generateCRCFile: true
            )
        ).get()

        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        let gate = TransferPauseGate()
        let result = FileSplitCombineService.combine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: splitResult.partURLs,
                destinationDirectory: outDir,
                outputFileName: "large.bin",
                crcFileURL: splitResult.crcFileURL,
                verifyCRC: true,
                bufferSize: 4_096
            ),
            pauseGate: gate,
            progress: { done, _ in
                if done >= 16_000 {
                    gate.cancel()
                }
            }
        )

        if case .success = result {
            Issue.record("Expected cancelled combine to return failure")
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: outDir.path)) ?? []
        #expect(remaining.isEmpty)
    }

    // MARK: - 4. Guardrails: Directories, Symlinks, Remote URLs, Overwrite Protection

    @Test("Directories, symlinks to directories, remote URLs, and overwrite conflicts are rejected")
    func guardrailsRejectInvalidInputsAndSilentOverwrite() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let symlinkToDir = dir.appendingPathComponent("folder-link")
        try FileManager.default.createSymbolicLink(at: symlinkToDir, withDestinationURL: subDir)

        #expect(!FileSplitCombineService.isLocalRegularFile(subDir))
        #expect(!FileSplitCombineService.isLocalRegularFile(symlinkToDir))
        let remoteURL = try #require(URL(string: "sftp://example.com/file.bin"))
        #expect(!FileSplitCombineService.isLocalRegularFile(remoteURL))

        if case .success = FileSplitCombineService.validateSourceFile(subDir) {
            Issue.record("Expected directory rejection")
        }
        if case .success = FileSplitCombineService.validateSourceFile(symlinkToDir) {
            Issue.record("Expected symlink-to-directory rejection")
        }
        if case .success = FileSplitCombineService.validateSourceFile(remoteURL) {
            Issue.record("Expected remote URL rejection")
        }

        // Overwrite protection
        let srcURL = dir.appendingPathComponent("item.bin")
        try makeDeterministicData(byteCount: 2_048).write(to: srcURL)
        let destDir = dir.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let existingPart = destDir.appendingPathComponent("item.bin.001")
        try Data([0x01, 0x02]).write(to: existingPart)

        let blocked = FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: destDir,
                sizingMode: .customBytes(1_024),
                allowOverwrite: false
            )
        )
        if case .success = blocked {
            Issue.record("Expected silent overwrite to be blocked")
        }
        #expect(try Data(contentsOf: existingPart) == Data([0x01, 0x02]))
    }

    @Test("Crafted .crc manifest with path traversal or invalid component is rejected")
    func craftedCRCManifestWithPathTraversalRejected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let invalidNames = ["../../secret", "sub/file.bin", "sub\\file.bin", ".", "..", "bad\0name", ""]
        for name in invalidNames {
            #expect(!FileSplitCombineService.isValidSinglePathComponent(name))
            let manifestText = "filename=\(name)\nsize=16\ncrc32=12345678\n"
            if case .success = FileSplitCombineService.CRCFileManifest.parse(text: manifestText) {
                Issue.record("Expected CRCFileManifest.parse to reject filename: \(name)")
            }
        }
        #expect(FileSplitCombineService.isValidSinglePathComponent("valid-archive.bin"))

        // Create a sibling file outside `partsDir` that a traversal `.crc` attempts to reference.
        let secretPart = dir.appendingPathComponent("secret.001")
        try Data([0xAA, 0xBB, 0xCC]).write(to: secretPart)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: partsDir, withIntermediateDirectories: true)
        let craftedCRC = partsDir.appendingPathComponent("crafted.crc")
        try Data("filename=../secret\nsize=3\ncrc32=12345678\n".utf8).write(to: craftedCRC)

        if case .success = FileSplitCombineService.discoverCombineParts(from: [craftedCRC]) {
            Issue.record("Expected discoverCombineParts to reject crafted .crc with ../ path traversal")
        }

        let slashCRC = partsDir.appendingPathComponent("slash.crc")
        try Data("filename=nested/payload.bin\nsize=3\ncrc32=12345678\n".utf8).write(to: slashCRC)
        if case .success = FileSplitCombineService.discoverCombineParts(from: [slashCRC]) {
            Issue.record("Expected discoverCombineParts to reject crafted .crc containing /")
        }
    }

    @Test("Combine rejects dot, dot-dot, slash, backslash, and NUL output file names")
    func combineRejectsInvalidOutputNames() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let partURL = dir.appendingPathComponent("chunk.bin.001")
        try Data([0x01, 0x02, 0x03, 0x04]).write(to: partURL)
        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for invalidName in [".", "..", " . ", " .. ", "nested/out.bin", "nested\\out.bin", "bad\0out.bin", ""] {
            let result = FileSplitCombineService.combine(
                options: FileSplitCombineService.CombineOptions(
                    partURLs: [partURL],
                    destinationDirectory: outDir,
                    outputFileName: invalidName,
                    verifyCRC: false,
                    allowOverwrite: true
                )
            )
            if case .success = result {
                Issue.record("Expected combine to reject invalid output name: \(invalidName)")
            }
        }
        // Verify destination directory itself was untouched.
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: outDir.path, isDirectory: &isDir) && isDir.boolValue)
    }

    @Test("planSplit handles customBytes(Int64.max) and large custom GB sizes without arithmetic overflow")
    func planSplitHandlesInt64MaxWithoutOverflow() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("sample.bin")
        try makeDeterministicData(byteCount: 256).write(to: srcURL)
        let outDir = dir.appendingPathComponent("out", isDirectory: true)

        let maxBytesPlan = try FileSplitCombineService.planSplit(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: outDir,
                sizingMode: .customBytes(Int64.max)
            )
        ).get()
        #expect(maxBytesPlan.partCount == 1)
        #expect(maxBytesPlan.partSize == Int64.max)
        #expect(maxBytesPlan.partURLs.map(\.lastPathComponent) == ["sample.bin.001"])

        // 8,589,934,591 GB * 1,073,741,824 fits in Int64 right near Int64.max.
        let largeGBPlan = try FileSplitCombineService.planSplit(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: outDir,
                sizingMode: .custom(value: 8_589_934_591, unit: .gb)
            )
        ).get()
        #expect(largeGBPlan.partCount == 1)
        #expect(largeGBPlan.partURLs.map(\.lastPathComponent) == ["sample.bin.001"])
    }

    // MARK: - 5. TaskQueue Integration

    @Test("TaskQueue enqueues and executes split and combine jobs to completion")
    func taskQueueSplitAndCombineRoundTrip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let originalData = makeDeterministicData(byteCount: 32_768)
        let srcURL = dir.appendingPathComponent("queued.bin")
        try originalData.write(to: srcURL)
        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let outDir = dir.appendingPathComponent("out", isDirectory: true)

        let queue = TaskQueue()
        let splitTask = queue.enqueueSplit(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: partsDir,
                sizingMode: .customBytes(10_000),
                generateCRCFile: true
            )
        )
        #expect(splitTask.kind == .split)
        try await waitUntil {
            if case .finished = splitTask.state { return true }
            return false
        }

        let firstPart = partsDir.appendingPathComponent("queued.bin.001")
        let discovery = try FileSplitCombineService.discoverCombineParts(from: [firstPart]).get()
        let combineTask = queue.enqueueCombine(
            options: FileSplitCombineService.CombineOptions(
                partURLs: discovery.partURLs,
                destinationDirectory: outDir,
                outputFileName: discovery.suggestedOutputName,
                crcFileURL: discovery.crcFileURL,
                verifyCRC: true
            )
        )
        #expect(combineTask.kind == .combine)
        try await waitUntil {
            if case .finished = combineTask.state { return true }
            return false
        }

        let combined = try Data(contentsOf: outDir.appendingPathComponent("queued.bin"))
        #expect(combined == originalData)
    }

    // MARK: - 6. Context Menu & Sheet Integration

    @Test("FileContextMenu exposes Split File and Combine Files for eligible local selections")
    func contextMenuExposure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let part1URL = dir.appendingPathComponent("movie.mkv.001")
        let part2URL = dir.appendingPathComponent("movie.mkv.002")
        let crcURL = dir.appendingPathComponent("movie.mkv.crc")
        try Data([1, 2, 3]).write(to: part1URL)
        try Data([4, 5, 6]).write(to: part2URL)
        try Data("filename=movie.mkv\nsize=6\ncrc32=00000000\n".utf8).write(to: crcURL)

        let part1Entry = FileEntry(url: part1URL, name: part1URL.lastPathComponent, isDirectory: false)
        let part2Entry = FileEntry(url: part2URL, name: part2URL.lastPathComponent, isDirectory: false)
        let crcEntry = FileEntry(url: crcURL, name: crcURL.lastPathComponent, isDirectory: false)
        let dirEntry = FileEntry(url: dir, name: dir.lastPathComponent, isDirectory: true)

        #expect(FileSplitCombineService.isSplittableEntry(part1Entry))
        #expect(!FileSplitCombineService.isSplittableEntry(dirEntry))
        #expect(FileSplitCombineService.isCombinableSelection([part1Entry]))
        #expect(FileSplitCombineService.isCombinableSelection([crcEntry]))
        #expect(FileSplitCombineService.isCombinableSelection([part1Entry, part2Entry]))
        #expect(!FileSplitCombineService.isCombinableSelection([dirEntry]))

        let ctx = FileContextMenu()
        let menu = ctx.buildMenu(for: [part1Entry], directory: dir, hasClipboard: false, hasOtherPane: true)
        let archiveMenu = menu.items.first(where: { $0.submenu != nil && ($0.submenu?.items.contains(where: { $0.title.contains("Split") }) == true) })
        #expect(archiveMenu != nil)
        let hasCombine = archiveMenu?.submenu?.items.contains(where: { $0.title.contains("Combine") }) ?? false
        #expect(hasCombine)
    }

    @Test("SplitFileWindowController and CombineFilesWindowController adapt to theme, contrast, and text scale")
    func sheetsAdaptToThemeAndTextScale() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("sample.bin")
        try makeDeterministicData(byteCount: 8_192).write(to: srcURL)
        let oppositeDir = dir.appendingPathComponent("opposite", isDirectory: true)
        try FileManager.default.createDirectory(at: oppositeDir, withIntermediateDirectories: true)

        let splitSheet = SplitFileWindowController(sourceURL: srcURL, sourceSize: 8_192, defaultDestination: oppositeDir)
        #expect(splitSheet.destinationDirectory == oppositeDir)
        splitSheet.selectModeForTesting(.partCount)
        splitSheet.applyTheme()
        splitSheet.applyTextScale()
        let splitOpts = try #require(splitSheet.currentSplitOptions())
        #expect(splitOpts.destinationDirectory == oppositeDir)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: partsDir,
                sizingMode: .partCount(3),
                generateCRCFile: true
            )
        ).get()
        let discovery = try FileSplitCombineService.discoverCombineParts(from: [splitResult.partURLs[0]]).get()
        let combineSheet = CombineFilesWindowController(discovery: discovery, defaultDestination: oppositeDir)
        #expect(combineSheet.partURLs.count == 3)
        combineSheet.movePartDownForTesting(at: 0)
        #expect(combineSheet.partURLs[0].lastPathComponent == "sample.bin.002")
        combineSheet.movePartUpForTesting(at: 1)
        #expect(combineSheet.partURLs[0].lastPathComponent == "sample.bin.001")
        combineSheet.applyTheme()
        combineSheet.applyTextScale()
        let combineOpts = try #require(combineSheet.currentCombineOptions())
        #expect(combineOpts.destinationDirectory == oppositeDir)
        #expect(combineOpts.verifyCRC)
    }

    @Test("SplitFileWindowController relays out live validation errors, validates empty destinations, and recovers")
    func splitSheetLiveValidationAndEmptyDestination() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("sample.bin")
        try makeDeterministicData(byteCount: 8_192).write(to: srcURL)
        let oppositeDir = dir.appendingPathComponent("opposite", isDirectory: true)
        try FileManager.default.createDirectory(at: oppositeDir, withIntermediateDirectories: true)

        let splitSheet = SplitFileWindowController(sourceURL: srcURL, sourceSize: 8_192, defaultDestination: oppositeDir)
        #expect(splitSheet.okBtn.isEnabled)
        #expect(splitSheet.validationErrorLabel.isHidden)
        #expect(splitSheet.validationErrorLabel.frame == .zero)
        #expect(splitSheet.validationErrorLabel.toolTip == nil)
        #expect(splitSheet.lastValidationError == nil)

        // Live invalid custom size shows a non-zero validation label with tooltip and disables Split.
        splitSheet.selectModeForTesting(.customSize)
        splitSheet.customSizeField.stringValue = "0"
        splitSheet.customSizeField.onTextChanged?("0")
        let expectedInvalidParam = GotooL10n.text(
            "fileTools.split.error.invalidParameters",
            defaultValue: "Enter a valid positive size or part count."
        )
        #expect(!splitSheet.okBtn.isEnabled)
        #expect(!splitSheet.validationErrorLabel.isHidden)
        #expect(splitSheet.validationErrorLabel.frame.width > 0)
        #expect(splitSheet.validationErrorLabel.frame.height > 0)
        #expect(splitSheet.lastValidationError == expectedInvalidParam)
        #expect(splitSheet.validationErrorLabel.toolTip == expectedInvalidParam)

        // Clearing destination shows emptyDestination error while preserving destinationDirectory for Browse.
        splitSheet.destinationField.stringValue = "   "
        splitSheet.destinationField.onTextChanged?("   ")
        let expectedEmptyDest = GotooL10n.text(
            "fileTools.splitCombine.error.emptyDestination",
            defaultValue: "Choose a destination folder."
        )
        #expect(!splitSheet.okBtn.isEnabled)
        #expect(!splitSheet.validationErrorLabel.isHidden)
        #expect(splitSheet.validationErrorLabel.frame.width > 0)
        #expect(splitSheet.validationErrorLabel.frame.height > 0)
        #expect(splitSheet.lastValidationError == expectedEmptyDest)
        #expect(splitSheet.validationErrorLabel.toolTip == expectedEmptyDest)
        #expect(splitSheet.destinationDirectory == oppositeDir)

        // Restoring valid destination and size recovers cleanly and collapses the error label.
        splitSheet.destinationField.stringValue = oppositeDir.path
        splitSheet.destinationField.onTextChanged?(oppositeDir.path)
        splitSheet.customSizeField.stringValue = "2"
        splitSheet.customSizeField.onTextChanged?("2")
        #expect(splitSheet.okBtn.isEnabled)
        #expect(splitSheet.validationErrorLabel.isHidden)
        #expect(splitSheet.validationErrorLabel.frame == .zero)
        #expect(splitSheet.validationErrorLabel.toolTip == nil)
        #expect(splitSheet.lastValidationError == nil)
        #expect(!splitSheet.summaryLabel.stringValue.isEmpty)
        #expect(splitSheet.summaryLabel.frame.height > 0)
    }

    @Test("CombineFilesWindowController relays out live validation errors, wraps long messages, and validates empty destinations")
    func combineSheetLiveValidationWrappingAndEmptyDestination() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcURL = dir.appendingPathComponent("sample.bin")
        try makeDeterministicData(byteCount: 8_192).write(to: srcURL)
        let oppositeDir = dir.appendingPathComponent("opposite", isDirectory: true)
        try FileManager.default.createDirectory(at: oppositeDir, withIntermediateDirectories: true)

        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        let splitResult = try FileSplitCombineService.split(
            options: FileSplitCombineService.SplitOptions(
                sourceURL: srcURL,
                destinationDirectory: partsDir,
                sizingMode: .partCount(3),
                generateCRCFile: true
            )
        ).get()
        let discovery = try FileSplitCombineService.discoverCombineParts(from: [splitResult.partURLs[0]]).get()
        let combineSheet = CombineFilesWindowController(discovery: discovery, defaultDestination: oppositeDir)
        var confirmedCount = 0
        combineSheet.onConfirm = { _ in confirmedCount += 1 }

        #expect(combineSheet.okBtn.isEnabled)
        #expect(combineSheet.validationErrorLabel.isHidden)
        #expect(combineSheet.validationErrorLabel.frame == .zero)
        #expect(combineSheet.validationErrorLabel.toolTip == nil)

        // Live invalid output name shows a non-zero validation label with tooltip and disables Combine.
        combineSheet.outputNameField.stringValue = "nested/invalid.bin"
        combineSheet.outputNameField.onTextChanged?("nested/invalid.bin")
        let expectedInvalidName = GotooL10n.text(
            "fileTools.combine.error.invalidOutputName",
            defaultValue: "Output file name is invalid."
        )
        #expect(!combineSheet.okBtn.isEnabled)
        #expect(!combineSheet.validationErrorLabel.isHidden)
        #expect(combineSheet.validationErrorLabel.frame.width > 0)
        #expect(combineSheet.validationErrorLabel.frame.height > 0)
        #expect(combineSheet.lastValidationError == expectedInvalidName)
        #expect(combineSheet.validationErrorLabel.toolTip == expectedInvalidName)

        // Restoring output name and clearing destination disables Combine and shows emptyDestination error.
        combineSheet.outputNameField.stringValue = "sample.bin"
        combineSheet.outputNameField.onTextChanged?("sample.bin")
        combineSheet.destinationField.stringValue = "   "
        combineSheet.destinationField.onTextChanged?("   ")
        let expectedEmptyDest = GotooL10n.text(
            "fileTools.splitCombine.error.emptyDestination",
            defaultValue: "Choose a destination folder."
        )
        #expect(!combineSheet.okBtn.isEnabled)
        #expect(!combineSheet.validationErrorLabel.isHidden)
        #expect(combineSheet.validationErrorLabel.frame.width > 0)
        #expect(combineSheet.validationErrorLabel.frame.height > 0)
        #expect(combineSheet.lastValidationError == expectedEmptyDest)
        #expect(combineSheet.validationErrorLabel.toolTip == expectedEmptyDest)
        #expect(combineSheet.destinationDirectory == oppositeDir)
        combineSheet.triggerConfirmForTesting()
        #expect(confirmedCount == 0)

        // Long conflicting output filename wraps beyond a single line inside formCard without clipping or overlapping summaryLabel.
        combineSheet.destinationField.stringValue = oppositeDir.path
        combineSheet.destinationField.onTextChanged?(oppositeDir.path)
        let longConflictName =
            "very-long-conflicting-output-archive-name-to-verify-multiline-wrapping-in-combine-sheet-validation-error-banner-0123456789.bin"
        try Data([0x01]).write(to: oppositeDir.appendingPathComponent(longConflictName))
        combineSheet.outputNameField.stringValue = longConflictName
        combineSheet.outputNameField.onTextChanged?(longConflictName)

        let singleLineH = GotooScaledSheetLayout.singleLineHeight(for: DesignTokens.fontSmall(11), minimum: 16)
        let content = try #require(combineSheet.window?.contentView)
        let errorInContent = combineSheet.validationErrorLabel.convert(combineSheet.validationErrorLabel.bounds, to: content)
        let summaryInContent = combineSheet.summaryLabel.convert(combineSheet.summaryLabel.bounds, to: content)
        #expect(!combineSheet.okBtn.isEnabled)
        #expect(!combineSheet.validationErrorLabel.isHidden)
        #expect(combineSheet.validationErrorLabel.frame.height > singleLineH)
        #expect(combineSheet.validationErrorLabel.frame.minY >= combineSheet.summaryLabel.frame.maxY)
        #expect(errorInContent.minY >= combineSheet.formCardForTesting.frame.minY - 0.5)
        #expect(errorInContent.maxY <= summaryInContent.minY + 0.5)

        // Switching to a non-conflicting filename clears and collapses the validation error.
        combineSheet.outputNameField.stringValue = "fresh-output.bin"
        combineSheet.outputNameField.onTextChanged?("fresh-output.bin")
        #expect(combineSheet.okBtn.isEnabled)
        #expect(combineSheet.validationErrorLabel.isHidden)
        #expect(combineSheet.validationErrorLabel.frame == .zero)
        #expect(combineSheet.validationErrorLabel.toolTip == nil)
        #expect(combineSheet.lastValidationError == nil)
    }
}
