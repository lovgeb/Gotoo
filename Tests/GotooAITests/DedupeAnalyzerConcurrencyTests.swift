import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Vision
import os
@testable import GotooAI

@Suite("DedupeAnalyzer Bounded Concurrency & Vision Tests")
struct DedupeAnalyzerConcurrencyTests {

    private func makeTempDir(prefix: String = "gotoo-dedupe-concurrency") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func renderTextPNG(text: String, to url: URL, backgroundColor: CGColor) throws {
        let w = 320
        let h = 120
        guard
            let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw NSError(domain: "DedupeAnalyzerConcurrencyTests", code: 1)
        }
        ctx.setFillColor(backgroundColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 26, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0),
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: 20, y: 48)
        CTLineDraw(line, ctx)

        guard let img = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "DedupeAnalyzerConcurrencyTests", code: 2)
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }

    private func assertEquivalentResults(_ lhs: DedupeScanResult, _ rhs: DedupeScanResult) {
        #expect(lhs.scannedFileCount == rhs.scannedFileCount)
        #expect(lhs.skippedUnreadableCount == rhs.skippedUnreadableCount)
        #expect(lhs.rootReadError == rhs.rootReadError)
        #expect(lhs.fileLimitHit == rhs.fileLimitHit)
        #expect(lhs.imageLimitHit == rhs.imageLimitHit)
        #expect(lhs.maxFiles == rhs.maxFiles)
        #expect(lhs.maxImages == rhs.maxImages)
        #expect(lhs.groups.count == rhs.groups.count)
        for (groupA, groupB) in zip(lhs.groups, rhs.groups) {
            #expect(groupA.kind == groupB.kind)
            #expect(groupA.title == groupB.title)
            #expect(groupA.items == groupB.items)
        }
    }

    @Test("Default hash and Vision concurrency caps stay within bounded limits")
    func defaultConcurrencyCapsMatchBounds() {
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let expectedCap = min(4, cores)
        #expect(DedupeAnalyzer.defaultHashConcurrency == expectedCap)
        #expect(DedupeAnalyzer.defaultVisionConcurrency == expectedCap)
        #expect(DedupeAnalyzer.defaultHashConcurrency >= 1 && DedupeAnalyzer.defaultHashConcurrency <= 4)
        #expect(DedupeAnalyzer.defaultVisionConcurrency >= 1 && DedupeAnalyzer.defaultVisionConcurrency <= 4)
    }

    @Test("runBoundedParallel enforces maxWorkers cap and preserves deterministic slot order")
    func boundedParallelEnforcesMaxWorkersAndSlotOrder() {
        struct ConcurrencyMetrics: Sendable {
            var active = 0
            var peak = 0
        }

        let inputs = Array(0..<32)
        for limit in [1, 2, 3, 4] {
            let metrics = OSAllocatedUnfairLock(initialState: ConcurrencyMetrics())
            let results = DedupeAnalyzer.runBoundedParallel(
                items: inputs,
                maxWorkers: limit,
                queueLabel: "com.gotoo.ai.dedupe.test.bound.\(limit)"
            ) { idx, value -> Int? in
                metrics.withLock { state in
                    state.active += 1
                    if state.active > state.peak {
                        state.peak = state.active
                    }
                }
                Thread.sleep(forTimeInterval: 0.01)
                metrics.withLock { state in
                    state.active -= 1
                }
                return idx * 100 + value
            }

            let snapshot = metrics.withLock { $0 }
            #expect(snapshot.active == 0)
            #expect(snapshot.peak >= 1)
            #expect(snapshot.peak <= limit)
            if limit >= 2 {
                #expect(snapshot.peak >= 2)
            }
            let expected = inputs.map { Optional($0 * 100 + $0) }
            #expect(results == expected)
        }
    }

    @Test("runBoundedParallel stops dispatching pending items promptly upon cancellation")
    func boundedParallelCancellationStopsPendingItems() {
        let token = ToolOperationCancelToken()
        let executedCount = OSAllocatedUnfairLock(initialState: 0)
        let inputs = Array(0..<64)

        let results = DedupeAnalyzer.runBoundedParallel(
            items: inputs,
            maxWorkers: 4,
            queueLabel: "com.gotoo.ai.dedupe.test.cancel",
            isCancelled: token.isCancelledClosure
        ) { _, value -> Int? in
            let count = executedCount.withLock { current -> Int in
                current += 1
                return current
            }
            if count >= 2 {
                token.cancel()
            }
            Thread.sleep(forTimeInterval: 0.01)
            return value
        }

        let executed = executedCount.withLock { $0 }
        #expect(executed < inputs.count)
        #expect(results.count == inputs.count)
    }

    @Test("ContentExtractor.extractVisualFeaturePrintObservation matches archived print distance")
    func directObservationHelperMatchesArchivedDistance() throws {
        let dir = try makeTempDir(prefix: "gotoo-direct-vision")
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgA = dir.appendingPathComponent("a.png")
        let imgB = dir.appendingPathComponent("b.png")
        try renderTextPNG(text: "GOTOOTEST 2026", to: imgA, backgroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        try renderTextPNG(text: "GOTOOTEST 2026 ", to: imgB, backgroundColor: CGColor(red: 0.99, green: 0.99, blue: 0.99, alpha: 1))

        let directA = try #require(ContentExtractor.extractVisualFeaturePrintObservation(url: imgA))
        let directB = try #require(ContentExtractor.extractVisualFeaturePrintObservation(url: imgB))
        #expect(directA.pixelWidth == 320)
        #expect(directA.pixelHeight == 120)
        #expect(directB.pixelWidth == 320)
        #expect(directB.pixelHeight == 120)

        let archivedA = try #require(ContentExtractor.extractVisualFeaturePrintOnly(url: imgA))
        let archivedB = try #require(ContentExtractor.extractVisualFeaturePrintOnly(url: imgB))
        let directDist = try #require(ContentExtractor.visualDistance(directA.observation, directB.observation))
        let archivedDist = try #require(
            ContentExtractor.visualDistance(printDataA: archivedA.printData, printDataB: archivedB.printData)
        )
        #expect(abs(directDist - archivedDist) < 0.0001)
    }

    @Test("Parallel hashing and Vision produce deterministic results identical to serial baseline")
    func serialAndParallelProduceIdenticalDeterministicResults() throws {
        let dir = try makeTempDir(prefix: "gotoo-dedupe-determinism")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Small exact duplicates (<= 16 KB, bypass partial edge hash)
        let smallPayload = Data("small-identical-payload-123456".utf8)
        try smallPayload.write(to: dir.appendingPathComponent("small_1.txt"))
        try smallPayload.write(to: dir.appendingPathComponent("small_2.txt"))

        // 2. Large exact duplicates (> 16 KB, pass partial edge hash + full SHA-256)
        let largeSize = 32 * 1024
        let largePayloadA = Data(repeating: 0x41, count: largeSize)
        var largePayloadDiffTail = Data(repeating: 0x41, count: largeSize)
        largePayloadDiffTail[largeSize - 1] = 0x42
        var largePayloadDiffMid = Data(repeating: 0x41, count: largeSize)
        largePayloadDiffMid[largeSize / 2] = 0x43

        try largePayloadA.write(to: dir.appendingPathComponent("large_dup_1.bin"))
        try largePayloadA.write(to: dir.appendingPathComponent("large_dup_2.bin"))
        try largePayloadDiffTail.write(to: dir.appendingPathComponent("large_diff_tail.bin"))
        try largePayloadDiffMid.write(to: dir.appendingPathComponent("large_diff_mid.bin"))

        // 3. Visually similar pair + distinct image
        try renderTextPNG(
            text: "VISUAL DEDUPE 1",
            to: dir.appendingPathComponent("shot_a.png"),
            backgroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        )
        try renderTextPNG(
            text: "VISUAL DEDUPE 1 ",
            to: dir.appendingPathComponent("shot_b.png"),
            backgroundColor: CGColor(red: 0.99, green: 0.99, blue: 0.99, alpha: 1)
        )
        try renderTextPNG(
            text: "COMPLETELY OTHER",
            to: dir.appendingPathComponent("distinct.png"),
            backgroundColor: CGColor(red: 0.15, green: 0.25, blue: 0.85, alpha: 1)
        )

        let serial = DedupeAnalyzer.analyzeWithReportInternal(
            directory: dir,
            recursive: false,
            visualSimilarityThreshold: 0.80,
            maxFiles: 500,
            maxImages: DedupeAnalyzer.defaultMaxVisualImages,
            hashConcurrency: 1,
            visionConcurrency: 1
        )
        let parallel = DedupeAnalyzer.analyzeWithReportInternal(
            directory: dir,
            recursive: false,
            visualSimilarityThreshold: 0.80,
            maxFiles: 500,
            maxImages: DedupeAnalyzer.defaultMaxVisualImages,
            hashConcurrency: 4,
            visionConcurrency: 4
        )

        assertEquivalentResults(serial, parallel)
        let exactGroups = parallel.groups.filter { $0.kind == .exactByte }
        let visualGroups = parallel.groups.filter { $0.kind == .visualSimilar }
        #expect(exactGroups.count == 2)
        #expect(visualGroups.count == 1)
    }

    @Test("Mid-scan cancellation aborts parallel hashing and Vision promptly with empty result")
    func midScanCancellationAbortsHashingAndVision() throws {
        let dir = try makeTempDir(prefix: "gotoo-dedupe-mid-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let largePayload = Data(repeating: 0x3C, count: 64 * 1024)
        for i in 0..<24 {
            try largePayload.write(to: dir.appendingPathComponent("file_\(i).bin"))
        }

        let hashCancelToken = ToolOperationCancelToken()
        let hashProgressCount = OSAllocatedUnfairLock(initialState: 0)
        let hashCancelled = DedupeAnalyzer.analyzeWithReport(
            directory: dir,
            recursive: false,
            isCancelled: hashCancelToken.isCancelledClosure,
            onProgress: { progress in
                if progress.fraction != nil {
                    hashProgressCount.withLock { $0 += 1 }
                    hashCancelToken.cancel()
                }
            }
        )
        #expect(hashCancelled.groups.isEmpty)
        #expect(hashCancelled.scannedFileCount == 0)
        #expect(hashProgressCount.withLock { $0 } >= 1)

        // Vision mid-scan cancellation
        let imgDir = try makeTempDir(prefix: "gotoo-dedupe-vision-cancel")
        defer { try? FileManager.default.removeItem(at: imgDir) }
        for i in 0..<12 {
            try renderTextPNG(
                text: "IMG \(i)",
                to: imgDir.appendingPathComponent("img_\(i).png"),
                backgroundColor: CGColor(
                    red: CGFloat(i % 4) * 0.2 + 0.2,
                    green: CGFloat((i + 1) % 4) * 0.2 + 0.2,
                    blue: CGFloat((i + 2) % 4) * 0.2 + 0.2,
                    alpha: 1
                )
            )
        }

        let visionCancelToken = ToolOperationCancelToken()
        let visionProgressCount = OSAllocatedUnfairLock(initialState: 0)
        let visionCancelled = DedupeAnalyzer.analyzeWithReport(
            directory: imgDir,
            recursive: false,
            isCancelled: visionCancelToken.isCancelledClosure,
            onProgress: { progress in
                if progress.fraction != nil {
                    visionProgressCount.withLock { $0 += 1 }
                    visionCancelToken.cancel()
                }
            }
        )
        #expect(visionCancelled.groups.isEmpty)
        #expect(visionCancelled.scannedFileCount == 0)
        #expect(visionProgressCount.withLock { $0 } >= 1)
    }

    @Test("Benchmark: 100 same-size files and 100 images match serial baseline and speed up in parallel")
    func benchmarkSerialVsParallelHashingAndVision() throws {
        let clock = ContinuousClock()

        // 1. 100 same-size files (50 identical pairs of 512 KB each)
        let hashDir = try makeTempDir(prefix: "gotoo-dedupe-bench-hash")
        defer { try? FileManager.default.removeItem(at: hashDir) }

        let fileSize = 512 * 1024
        for pairIndex in 0..<50 {
            var payload = Data(repeating: UInt8(pairIndex & 0xFF), count: fileSize)
            payload[0] = UInt8((pairIndex * 7) & 0xFF)
            payload[fileSize - 1] = UInt8((pairIndex * 13) & 0xFF)
            try payload.write(to: hashDir.appendingPathComponent(String(format: "pair_%02d_a.bin", pairIndex)))
            try payload.write(to: hashDir.appendingPathComponent(String(format: "pair_%02d_b.bin", pairIndex)))
        }

        var serialHashResult = DedupeScanResult()
        let serialHashElapsed = clock.measure {
            serialHashResult = DedupeAnalyzer.analyzeWithReportInternal(
                directory: hashDir,
                recursive: false,
                maxFiles: 500,
                maxImages: 0,
                hashConcurrency: 1,
                visionConcurrency: 1
            )
        }

        var parallelHashResult = DedupeScanResult()
        let parallelHashElapsed = clock.measure {
            parallelHashResult = DedupeAnalyzer.analyzeWithReportInternal(
                directory: hashDir,
                recursive: false,
                maxFiles: 500,
                maxImages: 0,
                hashConcurrency: DedupeAnalyzer.defaultHashConcurrency,
                visionConcurrency: 1
            )
        }

        assertEquivalentResults(serialHashResult, parallelHashResult)
        #expect(parallelHashResult.groups.count == 50)
        if DedupeAnalyzer.defaultHashConcurrency >= 2 {
            #expect(parallelHashElapsed < serialHashElapsed)
        }

        // 2. 100 distinct images (maxImages == 100)
        let visionDir = try makeTempDir(prefix: "gotoo-dedupe-bench-vision")
        defer { try? FileManager.default.removeItem(at: visionDir) }

        for i in 0..<100 {
            let r = CGFloat((i * 17) % 100) / 100.0
            let g = CGFloat((i * 31) % 100) / 100.0
            let b = CGFloat((i * 47) % 100) / 100.0
            try renderTextPNG(
                text: String(format: "BENCH IMG %03d", i),
                to: visionDir.appendingPathComponent(String(format: "img_%03d.png", i)),
                backgroundColor: CGColor(red: r, green: g, blue: b, alpha: 1.0)
            )
        }

        var serialVisionResult = DedupeScanResult()
        let serialVisionElapsed = clock.measure {
            serialVisionResult = DedupeAnalyzer.analyzeWithReportInternal(
                directory: visionDir,
                recursive: false,
                maxFiles: 500,
                maxImages: DedupeAnalyzer.defaultMaxVisualImages,
                hashConcurrency: 1,
                visionConcurrency: 1
            )
        }

        var parallelVisionResult = DedupeScanResult()
        let parallelVisionElapsed = clock.measure {
            parallelVisionResult = DedupeAnalyzer.analyzeWithReportInternal(
                directory: visionDir,
                recursive: false,
                maxFiles: 500,
                maxImages: DedupeAnalyzer.defaultMaxVisualImages,
                hashConcurrency: 1,
                visionConcurrency: DedupeAnalyzer.defaultVisionConcurrency
            )
        }

        assertEquivalentResults(serialVisionResult, parallelVisionResult)
        #expect(parallelVisionResult.scannedFileCount == 100)
        #expect(parallelVisionResult.imageLimitHit == false)
        if DedupeAnalyzer.defaultVisionConcurrency >= 2 {
            #expect(parallelVisionElapsed < serialVisionElapsed)
        }
    }
}
