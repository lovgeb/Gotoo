import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import GotooAI
@testable import GotooCore

@Suite("Media Conversion & Shrink with Undo Tests", .serialized)
struct MediaConversionAndUndoTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-convert-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeCGImage(width: Int, height: Int, color: (CGFloat, CGFloat, CGFloat)) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Draw a contrasting corner stripe so JPEG encoding has non-trivial detail.
        ctx.setFillColor(CGColor(red: 1.0 - color.0, green: 1.0 - color.1, blue: 1.0 - color.2, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: max(4, width / 4), height: max(4, height / 4)))
        return try #require(ctx.makeImage())
    }

    private func writeJPEGWithMetadata(to url: URL, width: Int = 60, height: Int = 40, orientation: Int = 6) throws {
        let image = try makeCGImage(width: width, height: height, color: (0.2, 0.5, 0.8))
        let dest = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:11:30 12:34:56",
                kCGImagePropertyExifUserComment: "Secret Camera Note",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.3349,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.0090,
                kCGImagePropertyGPSLongitudeRef: "W",
            ],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCKeywords: ["Private", "Test"]
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func writePNG(to url: URL, width: Int = 120, height: Int = 90) throws {
        let image = try makeCGImage(width: width, height: height, color: (0.85, 0.35, 0.2))
        let dest = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func writeImageHeavyPDF(to url: URL, pageCount: Int = 2) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try #require(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        for idx in 0..<pageCount {
            // Render a high-resolution noisy bitmap directly so the PDF is large before shrinking.
            let w = 1200
            let h = 1550
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let offset = (y * w + x) * 4
                    pixels[offset] = UInt8((x &* 13 &+ y &* 7 &+ idx &* 41) & 0xFF)
                    pixels[offset + 1] = UInt8((x &* 5 &+ y &* 19 &+ idx &* 17) & 0xFF)
                    pixels[offset + 2] = UInt8((x &* 23 &+ y &* 3 &+ idx &* 29) & 0xFF)
                    pixels[offset + 3] = 255
                }
            }
            let bmpCtx = try #require(
                pixels.withUnsafeMutableBytes { buf in
                    CGContext(
                        data: buf.baseAddress,
                        width: w,
                        height: h,
                        bitsPerComponent: 8,
                        bytesPerRow: w * 4,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )
                }
            )
            let cgImg = try #require(bmpCtx.makeImage())
            ctx.beginPage(mediaBox: &mediaBox)
            ctx.draw(cgImg, in: mediaBox)
            ctx.endPage()
        }
        ctx.closePDF()
    }

    private func writeSyntheticVideo(to url: URL, width: Int = 320, height: Int = 240, frameCount: Int = 12, fps: Int32 = 20) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        #expect(writer.canAdd(input))
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let pool = try #require(adaptor.pixelBufferPool)
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(10))
            }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            #expect(status == kCVReturnSuccess)
            let buffer = try #require(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let r = UInt8((frame * 20) % 255)
                let g = UInt8((frame * 40 + 80) % 255)
                let b = UInt8((255 - frame * 15) % 255)
                for y in 0..<height {
                    for x in 0..<width {
                        let offset = y * bytesPerRow + x * 4
                        ptr[offset] = 255
                        ptr[offset + 1] = r
                        ptr[offset + 2] = g
                        ptr[offset + 3] = b
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(frame), timescale: fps)
            #expect(adaptor.append(buffer, withPresentationTime: pts))
        }

        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test("FileEntry identifies PDFs, videos, and convertible local media")
    func fileEntryMediaHelpers() {
        let img = FileEntry(url: URL(fileURLWithPath: "/tmp/photo.heic"), isDirectory: false)
        let pdf = FileEntry(url: URL(fileURLWithPath: "/tmp/report.pdf"), isDirectory: false)
        let video = FileEntry(url: URL(fileURLWithPath: "/tmp/clip.mov"), isDirectory: false)
        let folder = FileEntry(url: URL(fileURLWithPath: "/tmp/folder.mov"), isDirectory: true)
        let remoteVideo = FileEntry(url: URL(fileURLWithPath: "/tmp/remote.mp4"), isDirectory: false, isRemote: true)
        let text = FileEntry(url: URL(fileURLWithPath: "/tmp/notes.txt"), isDirectory: false)

        #expect(img.isImage && img.isConvertibleMedia)
        #expect(pdf.isPDF && pdf.isConvertibleMedia)
        #expect(video.isVideo && video.isConvertibleMedia)
        #expect(!folder.isConvertibleMedia)
        #expect(!remoteVideo.isConvertibleMedia)
        #expect(!text.isConvertibleMedia)
    }

    @Test("ImageToolsService strips EXIF, GPS, and IPTC metadata when stripMetadata is enabled while preserving visual orientation")
    func imageMetadataStrippingAndOrientation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("camera.jpg")
        // Raw 60x40 with EXIF orientation 6 -> visual 40x60.
        try writeJPEGWithMetadata(to: src, width: 60, height: 40, orientation: 6)

        // 1. stripMetadata = true across JPEG, PNG, and HEIC
        for format in [ImageOutputFormat.jpeg, .png, .heic] {
            let out = dir.appendingPathComponent("stripped.\(format.fileExtension)")
            let res = ImageToolsService.convertImage(at: src, to: out, format: format, quality: 0.85, stripMetadata: true)
            switch res {
            case .success:
                break
            case .failure(let err):
                Issue.record("Failed converting to \(format.rawValue): \(err.message)")
                return
            }

            let outSource = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any])
            let allowedStructuralExifKeys: Set<CFString> = [
                kCGImagePropertyExifPixelXDimension,
                kCGImagePropertyExifPixelYDimension,
                kCGImagePropertyExifColorSpace,
            ]
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                let unexpectedKeys = Set(exif.keys).subtracting(allowedStructuralExifKeys)
                #expect(unexpectedKeys.isEmpty, "\(format.rawValue) should strip non-structural EXIF keys, found: \(unexpectedKeys)")
                #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil, "\(format.rawValue) should strip DateTimeOriginal")
                #expect(exif[kCGImagePropertyExifUserComment] == nil, "\(format.rawValue) should strip UserComment")
            }
            #expect(props[kCGImagePropertyGPSDictionary] == nil, "\(format.rawValue) should strip GPS")
            #expect(props[kCGImagePropertyIPTCDictionary] == nil, "\(format.rawValue) should strip IPTC")

            // Orientation 6 baked into pixels: width == 40, height == 60
            let outW = try #require(props[kCGImagePropertyPixelWidth] as? Int)
            let outH = try #require(props[kCGImagePropertyPixelHeight] as? Int)
            #expect(outW == 40)
            #expect(outH == 60)
        }

        // 2. stripMetadata = false retains EXIF/GPS/IPTC
        let preserved = dir.appendingPathComponent("preserved.jpg")
        let keepRes = ImageToolsService.convertImage(at: src, to: preserved, format: .jpeg, quality: 0.85, stripMetadata: false)
        if case .failure(let err) = keepRes {
            Issue.record("Failed converting with preserved metadata: \(err.message)")
            return
        }
        let keptSource = try #require(CGImageSourceCreateWithURL(preserved as CFURL, nil))
        let keptProps = try #require(CGImageSourceCopyPropertiesAtIndex(keptSource, 0, nil) as? [CFString: Any])
        #expect(keptProps[kCGImagePropertyExifDictionary] != nil)
        #expect(keptProps[kCGImagePropertyGPSDictionary] != nil)
        #expect(keptProps[kCGImagePropertyIPTCDictionary] != nil)
    }

    @Test("MediaConversionService shrinks image-heavy PDFs and combines PDFs with images")
    func pdfShrinkAndCombine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("heavy.pdf")
        try writeImageHeavyPDF(to: pdfURL, pageCount: 2)
        let originalSize = try #require(try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.size] as? NSNumber).int64Value

        let shrunkURL = dir.appendingPathComponent("shrunk.pdf")
        let shrinkRes = MediaConversionService.shrinkPDF(at: pdfURL, to: shrunkURL, preset: .compact)
        if case .failure(let err) = shrinkRes {
            Issue.record("PDF shrink failed: \(err.message)")
            return
        }
        let shrunkDoc = try #require(PDFDocument(url: shrunkURL))
        #expect(shrunkDoc.pageCount == 2)
        let shrunkSize = try #require(try FileManager.default.attributesOfItem(atPath: shrunkURL.path)[.size] as? NSNumber).int64Value
        #expect(shrunkSize < originalSize, "Shrunk PDF (\(shrunkSize)B) should be smaller than original (\(originalSize)B)")

        // Combine 2-page PDF + 1 PNG image with shrink preset -> 3-page PDF
        let pngURL = dir.appendingPathComponent("extra.png")
        try writePNG(to: pngURL)
        let mergedURL = dir.appendingPathComponent("merged.pdf")
        let combineRes = QuickActionsService.createPDF(from: [pdfURL, pngURL], destinationURL: mergedURL, shrinkPreset: .medium)
        switch combineRes {
        case .success(let output):
            #expect(output == mergedURL)
            let mergedDoc = try #require(PDFDocument(url: output))
            #expect(mergedDoc.pageCount == 3)
        case .failure(let err):
            Issue.record("PDF combine failed: \(err.message)")
        }
    }

    @Test("MediaConversionService converts local video to MP4 720p and animated GIF, and reports missing audio track for M4A")
    func videoToMP4AndGIF() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appendingPathComponent("sample.mov")
        try await writeSyntheticVideo(to: videoURL)

        // 1. MP4 720p
        let mp4URL = dir.appendingPathComponent("sample.mp4")
        let mp4Res = await MediaConversionService.convertVideo(at: videoURL, to: mp4URL, preset: .mp4720p)
        if case .failure(let err) = mp4Res {
            Issue.record("MP4 export failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: mp4URL.path))
        let exportedAsset = AVURLAsset(url: mp4URL)
        let videoTracks = try await exportedAsset.loadTracks(withMediaType: .video)
        #expect(!videoTracks.isEmpty)

        // 2. Animated GIF
        let gifURL = dir.appendingPathComponent("sample.gif")
        let gifRes = await MediaConversionService.convertVideo(
            at: videoURL,
            to: gifURL,
            preset: .animatedGIF,
            gifFrameRate: 8,
            gifMaxWidth: 240
        )
        if case .failure(let err) = gifRes {
            Issue.record("GIF export failed: \(err.message)")
            return
        }
        let gifSource = try #require(CGImageSourceCreateWithURL(gifURL as CFURL, nil))
        #expect(CGImageSourceGetCount(gifSource) >= 2)
        if let uti = CGImageSourceGetType(gifSource) as String? {
            #expect(UTType(uti)?.conforms(to: .gif) == true)
        }

        // 3. M4A on video-only clip fails gracefully without leaving partial output
        let m4aURL = dir.appendingPathComponent("sample.m4a")
        let m4aRes = await MediaConversionService.convertVideo(at: videoURL, to: m4aURL, preset: .audioM4A)
        if case .success = m4aRes {
            Issue.record("Expected M4A export to fail cleanly for a video-only clip")
        }
        #expect(!FileManager.default.fileExists(atPath: m4aURL.path))
    }

    @Test("All three destination modes create expected outputs and roll back cleanly via UndoService")
    func destinationModesAndUndoRollback() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let undoService = UndoService()

        // Mode 1: Next to originals
        let img1 = dir.appendingPathComponent("photo1.png")
        try writePNG(to: img1)
        let nextResult = await MediaConversionService.convertBatch(
            entries: [FileEntry(url: img1, isDirectory: false)],
            options: MediaConversionOptions(imageFormat: .jpeg, stripImageMetadata: true, destinationMode: .nextToOriginals)
        )
        #expect(nextResult.failures.isEmpty)
        #expect(nextResult.createdURLs.count == 1)
        #expect(nextResult.trashedOriginals.isEmpty)
        let created1 = try #require(nextResult.createdURLs.first)
        #expect(created1.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: created1.path))
        undoService.record(try #require(nextResult.undoAction()))
        if case .failure(let err) = undoService.undo() {
            Issue.record("Undo nextToOriginals failed: \(err.message)")
        }
        #expect(!FileManager.default.fileExists(atPath: created1.path))
        #expect(FileManager.default.fileExists(atPath: img1.path))

        // Mode 2: Converted subfolder
        let subResult = await MediaConversionService.convertBatch(
            entries: [FileEntry(url: img1, isDirectory: false)],
            options: MediaConversionOptions(imageFormat: .jpeg, stripImageMetadata: true, destinationMode: .convertedSubfolder)
        )
        #expect(subResult.failures.isEmpty)
        let created2 = try #require(subResult.createdURLs.first)
        #expect(created2.deletingLastPathComponent().lastPathComponent == "Converted")
        #expect(FileManager.default.fileExists(atPath: created2.path))
        undoService.record(try #require(subResult.undoAction()))
        if case .failure(let err) = undoService.undo() {
            Issue.record("Undo convertedSubfolder failed: \(err.message)")
        }
        #expect(!FileManager.default.fileExists(atPath: created2.path))
        #expect(FileManager.default.fileExists(atPath: img1.path))

        // Mode 3: Replace originals
        let img3 = dir.appendingPathComponent("replace_me.png")
        try writePNG(to: img3)
        let originalBytes = try Data(contentsOf: img3)
        let replaceResult = await MediaConversionService.convertBatch(
            entries: [FileEntry(url: img3, isDirectory: false)],
            options: MediaConversionOptions(imageFormat: .jpeg, stripImageMetadata: true, destinationMode: .replaceOriginals)
        )
        #expect(replaceResult.failures.isEmpty)
        #expect(replaceResult.createdURLs.count == 1)
        #expect(replaceResult.trashedOriginals.count == 1)
        let created3 = try #require(replaceResult.createdURLs.first)
        #expect(FileManager.default.fileExists(atPath: created3.path))
        #expect(!FileManager.default.fileExists(atPath: img3.path))

        undoService.record(try #require(replaceResult.undoAction()))
        if case .failure(let err) = undoService.undo() {
            Issue.record("Undo replaceOriginals failed: \(err.message)")
        }
        #expect(!FileManager.default.fileExists(atPath: created3.path))
        #expect(FileManager.default.fileExists(atPath: img3.path))
        let restoredBytes = try Data(contentsOf: img3)
        #expect(restoredBytes == originalBytes)
    }

    @Test("Cancelled conversion leaves originals untouched and cleans up staging files")
    func cancellationLeavesNoStagingFiles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let img = dir.appendingPathComponent("keep.png")
        try writePNG(to: img)

        let token = ToolOperationCancelToken()
        token.cancel()

        let result = await MediaConversionService.convertBatch(
            entries: [FileEntry(url: img, isDirectory: false)],
            options: MediaConversionOptions(imageFormat: .jpeg, destinationMode: .replaceOriginals),
            cancelToken: token
        )
        #expect(result.wasCancelled)
        #expect(result.createdURLs.isEmpty)
        #expect(result.trashedOriginals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: img.path))

        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!contents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @MainActor
    @Test("ShortcutRegistry binds convertMedia to Ctrl-Cmd-C without conflicts and ConvertAndShrinkWindowController supports mixed media")
    func shortcutAndWindowControllerMixedMedia() throws {
        let binding = ShortcutRegistry.defaultBinding(for: .convertMedia)
        #expect(binding == KeyBinding(key: "c", modifiers: [.control, .command]))
        for preset in ShortcutPreset.allCases {
            let presetBinding = ShortcutRegistry.defaultBinding(for: .convertMedia, preset: preset)
            #expect(ShortcutRegistry.findConflict(for: presetBinding, excluding: .convertMedia, preset: preset, custom: [:]) == nil)
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgURL = dir.appendingPathComponent("a.png")
        try writePNG(to: imgURL)
        let pdfURL = dir.appendingPathComponent("b.pdf")
        try writeImageHeavyPDF(to: pdfURL, pageCount: 1)
        let videoURL = dir.appendingPathComponent("c.mov")
        try Data().write(to: videoURL)

        let entries = [
            FileEntry(url: imgURL, isDirectory: false),
            FileEntry(url: pdfURL, isDirectory: false),
            FileEntry(url: videoURL, isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/remote/d.mp4"), isDirectory: false, isRemote: true),
        ]

        let wc = ConvertAndShrinkWindowController(entries: entries)
        defer { wc.close() }
        let win = try #require(wc.window)
        #expect(win.titlebarAppearsTransparent)
        #expect(wc.operationBarForTesting.isHidden)
        let opts = wc.currentOptions()
        #expect(opts.stripImageMetadata == true)
        #expect(opts.destinationMode == .nextToOriginals)
        wc.applyTheme()
    }

    @Test("plannedUnitCount and Combine PDF progress keep a stable denominator without mid-run jumps")
    func plannedUnitCountAndCombinePDFProgress() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdf1 = dir.appendingPathComponent("part1.pdf")
        let pdf2 = dir.appendingPathComponent("part2.pdf")
        let img1 = dir.appendingPathComponent("extra.png")
        let video1 = dir.appendingPathComponent("clip.mov")
        try writeImageHeavyPDF(to: pdf1, pageCount: 1)
        try writeImageHeavyPDF(to: pdf2, pageCount: 1)
        try writePNG(to: img1)
        try Data().write(to: video1)

        let pdfEntries = [
            FileEntry(url: pdf1, isDirectory: false),
            FileEntry(url: pdf2, isDirectory: false),
        ]
        let mixedEntries =
            pdfEntries + [
                FileEntry(url: img1, isDirectory: false),
                FileEntry(url: video1, isDirectory: false),
            ]

        #expect(
            MediaConversionService.plannedUnitCount(
                entries: pdfEntries,
                options: MediaConversionOptions(pdfMode: .combine)
            ) == 1
        )
        #expect(
            MediaConversionService.plannedUnitCount(
                entries: pdfEntries,
                options: MediaConversionOptions(pdfMode: .shrink)
            ) == 2
        )
        #expect(
            MediaConversionService.plannedUnitCount(
                entries: mixedEntries,
                options: MediaConversionOptions(pdfMode: .combine, includeImagesInCombinedPDF: true)
            ) == 2
        )
        #expect(
            MediaConversionService.plannedUnitCount(
                entries: mixedEntries,
                options: MediaConversionOptions(pdfMode: .combine, includeImagesInCombinedPDF: false)
            ) == 3
        )

        let progressBox = TestLockedBox<[ToolOperationProgress]>([])
        let result = await MediaConversionService.convertBatch(
            entries: pdfEntries,
            options: MediaConversionOptions(pdfMode: .combine, destinationMode: .nextToOriginals)
        ) { snapshot in
            progressBox.withLock { $0.append(snapshot) }
        }

        #expect(result.failures.isEmpty)
        #expect(result.createdURLs.count == 1)
        #expect(result.processedCount == 1)
        let snapshots = progressBox.withLock { $0 }
        #expect(!snapshots.isEmpty)
        #expect(snapshots.allSatisfy { $0.total == 1 })
    }

    @Test("MediaConversionService preserves structured per-item failure details across multiple failures")
    func structuredMultiFailureDetails() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bad1 = dir.appendingPathComponent("corrupt1.png")
        let bad2 = dir.appendingPathComponent("corrupt2.png")
        try Data("not-an-image".utf8).write(to: bad1)
        try Data("also-not-an-image".utf8).write(to: bad2)

        let result = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: bad1, isDirectory: false),
                FileEntry(url: bad2, isDirectory: false),
            ],
            options: MediaConversionOptions(imageFormat: .jpeg, destinationMode: .nextToOriginals)
        )

        #expect(result.processedCount == 0)
        #expect(result.failures.count == 2)
        #expect(result.failureDetails.count == 2)
        #expect(result.failureDetails[0].fileName == "corrupt1.png")
        #expect(!result.failureDetails[0].reason.isEmpty)
        #expect(result.failureDetails[1].fileName == "corrupt2.png")
        #expect(!result.failureDetails[1].reason.isEmpty)
        #expect(result.failures[0] == result.failureDetails[0].displayText)
        #expect(result.failures[1] == result.failureDetails[1].displayText)
    }

    @MainActor
    @Test("Closing ConvertAndShrinkWindowController mid-batch cancels work and invokes onBatchFinished once for partial undo")
    func midBatchWindowClosePreservesUndoOnce() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let img1 = dir.appendingPathComponent("one.png")
        let img2 = dir.appendingPathComponent("two.png")
        let created1 = dir.appendingPathComponent("one.jpg")
        let trashed1 = dir.appendingPathComponent("one-trashed.png")
        try writePNG(to: img1)
        try writePNG(to: img2)
        try Data("out".utf8).write(to: created1)
        try Data("orig".utf8).write(to: trashed1)

        let startedBox = TestLockedBox<Bool>(false)
        let sawCancelBox = TestLockedBox<Bool>(false)
        let undoService = UndoService()
        var callbackCount = 0
        var receivedOutcome: MediaConversionBatchResult?

        var wc: ConvertAndShrinkWindowController? = ConvertAndShrinkWindowController(
            entries: [
                FileEntry(url: img1, isDirectory: false),
                FileEntry(url: img2, isDirectory: false),
            ]
        )
        wc?.batchRunnerForTesting = { _, _, cancelToken, _ in
            startedBox.withLock { $0 = true }
            for _ in 0..<200 {
                if cancelToken?.isCancelled == true {
                    sawCancelBox.withLock { $0 = true }
                    break
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return MediaConversionBatchResult(
                createdURLs: [created1],
                trashedOriginals: [(original: img1, trashed: trashed1)],
                processedCount: 1,
                failures: [],
                failureDetails: [],
                wasCancelled: true
            )
        }
        wc?.onBatchFinished = { outcome in
            callbackCount += 1
            receivedOutcome = outcome
            if let action = outcome.undoAction() {
                undoService.record(action)
            }
        }

        wc?.startConvertForTesting()

        for _ in 0..<100 where !startedBox.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(startedBox.withLock { $0 })

        // Close window mid-batch and release controller reference just like MainWindowController does.
        wc?.window?.close()
        wc = nil

        for _ in 0..<200 where callbackCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(sawCancelBox.withLock { $0 })
        #expect(callbackCount == 1)
        #expect(receivedOutcome?.wasCancelled == true)
        #expect(receivedOutcome?.processedCount == 1)
        #expect(receivedOutcome?.trashedOriginals.count == 1)
        #expect(undoService.canUndo)
    }

    @MainActor
    @Test("ConvertAndShrinkWindowController stays open on multi-failure batches with accessible inline summary and media-neutral copy")
    func multiFailureInlineSummaryAndMediaNeutralCopy() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdf1 = dir.appendingPathComponent("report1.pdf")
        let pdf2 = dir.appendingPathComponent("report2.pdf")
        try writeImageHeavyPDF(to: pdf1, pageCount: 1)
        try writeImageHeavyPDF(to: pdf2, pageCount: 1)

        let wc = ConvertAndShrinkWindowController(
            entries: [
                FileEntry(url: pdf1, isDirectory: false),
                FileEntry(url: pdf2, isDirectory: false),
            ]
        )
        defer { wc.window?.close() }

        let initialHeight = try #require(wc.window?.contentView?.bounds.height)
        let failure1 = MediaConversionFailure(fileName: "report1.pdf", reason: "Corrupted PDF stream")
        let failure2 = MediaConversionFailure(fileName: "report2.pdf", reason: "Permission denied")

        var callbackCount = 0
        wc.batchRunnerForTesting = { _, _, _, _ in
            MediaConversionBatchResult(
                createdURLs: [],
                trashedOriginals: [],
                processedCount: 0,
                failures: [failure1.displayText, failure2.displayText],
                failureDetails: [failure1, failure2],
                wasCancelled: false
            )
        }
        wc.onBatchFinished = { _ in
            callbackCount += 1
        }

        wc.startConvertForTesting()
        for _ in 0..<200 where callbackCount == 0 || wc.isConvertingForTesting {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(callbackCount == 1)
        #expect(wc.failureSummaryVisibleForTesting)
        #expect(wc.failureRowTextsForTesting == [failure1.displayText, failure2.displayText])
        #expect(wc.failureSummaryCopyTextForTesting == "\(failure1.displayText)\n\(failure2.displayText)")
        #expect(!wc.progressTextForTesting.localizedCaseInsensitiveContains("images"))

        let expandedHeight = try #require(wc.window?.contentView?.bounds.height)
        #expect(expandedHeight > initialHeight)

        // Verify key-view loop includes failure summary buttons and theme/text-scale updates work cleanly.
        let loop = wc.rebuildKeyViewLoop()
        #expect(loop.contains { $0 === wc.copyErrorsButtonForTesting })
        #expect(loop.contains { $0 === wc.closeFailureButtonForTesting })
        wc.applyTheme()
        wc.applyTextScale()
    }

    @MainActor
    @Test("MainWindowController status bar messages distinguish full success, partial cancellation with undo, and failure counts")
    func mainWindowConversionStatusMessages() {
        let fakeURL = URL(fileURLWithPath: "/tmp/out.pdf")

        let successResult = MediaConversionBatchResult(
            createdURLs: [fakeURL],
            trashedOriginals: [],
            processedCount: 1,
            failures: [],
            failureDetails: [],
            wasCancelled: false
        )
        let successStatus = MainWindowController.conversionStatusMessage(for: successResult, undoKey: "⌘Z")
        #expect(successStatus.severity == .success)
        #expect(successStatus.message.contains("⌘Z"))
        #expect(!successStatus.message.localizedCaseInsensitiveContains("images"))

        let cancelledPartialResult = MediaConversionBatchResult(
            createdURLs: [fakeURL],
            trashedOriginals: [],
            processedCount: 1,
            failures: [],
            failureDetails: [],
            wasCancelled: true
        )
        let cancelledPartialStatus = MainWindowController.conversionStatusMessage(for: cancelledPartialResult, undoKey: "⌘Z")
        #expect(cancelledPartialStatus.severity == .info)
        #expect(cancelledPartialStatus.message.contains("1"))
        #expect(cancelledPartialStatus.message.contains("⌘Z"))

        let cancelledEmptyResult = MediaConversionBatchResult(
            createdURLs: [],
            trashedOriginals: [],
            processedCount: 0,
            failures: [],
            failureDetails: [],
            wasCancelled: true
        )
        let cancelledEmptyStatus = MainWindowController.conversionStatusMessage(for: cancelledEmptyResult, undoKey: "⌘Z")
        #expect(cancelledEmptyStatus.severity == .info)

        let singleFailure = MediaConversionFailure(fileName: "clip.mov", reason: "No audio track")
        let singleFailResult = MediaConversionBatchResult(
            createdURLs: [],
            trashedOriginals: [],
            processedCount: 0,
            failures: [singleFailure.displayText],
            failureDetails: [singleFailure],
            wasCancelled: false
        )
        let singleFailStatus = MainWindowController.conversionStatusMessage(for: singleFailResult, undoKey: "⌘Z")
        #expect(singleFailStatus.severity == .error)
        #expect(singleFailStatus.message.contains("clip.mov"))

        let multiFailResult = MediaConversionBatchResult(
            createdURLs: [fakeURL],
            trashedOriginals: [],
            processedCount: 1,
            failures: ["a.pdf — Error A", "b.mov — Error B"],
            failureDetails: [
                MediaConversionFailure(fileName: "a.pdf", reason: "Error A"),
                MediaConversionFailure(fileName: "b.mov", reason: "Error B"),
            ],
            wasCancelled: false
        )
        let multiFailStatus = MainWindowController.conversionStatusMessage(for: multiFailResult, undoKey: "⌘Z")
        #expect(multiFailStatus.severity == .error)
        #expect(multiFailStatus.message.contains("2"))
    }

    @Test("Mixed-batch conversion reports monotonic progress across standalone images, standalone PDFs, combined PDFs, and local videos")
    func mixedBatchProgressAcrossAllFourModes() async throws {
        // 1. Shrink mode covering Stage 1 (standalone image), Stage 2 (standalone PDF), and Stage 4 (local video)
        let shrinkDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: shrinkDir) }

        let img1 = shrinkDir.appendingPathComponent("photo.png")
        let pdf1 = shrinkDir.appendingPathComponent("report.pdf")
        let video1 = shrinkDir.appendingPathComponent("clip.mov")
        try writePNG(to: img1)
        try writeImageHeavyPDF(to: pdf1, pageCount: 2)
        try await writeSyntheticVideo(to: video1)

        let shrinkProgressBox = TestLockedBox<[ToolOperationProgress]>([])
        let shrinkResult = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: video1, isDirectory: false),
                FileEntry(url: pdf1, isDirectory: false),
                FileEntry(url: img1, isDirectory: false),
            ],
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                pdfMode: .shrink,
                pdfShrinkPreset: .compact,
                videoPreset: .mp4720p,
                destinationMode: .nextToOriginals
            )
        ) { snapshot in
            shrinkProgressBox.withLock { $0.append(snapshot) }
        }

        #expect(shrinkResult.failures.isEmpty)
        #expect(!shrinkResult.wasCancelled)
        #expect(shrinkResult.processedCount == 3)
        #expect(shrinkResult.createdURLs.count == 3)
        // Verify sequential stage order: image -> standalone PDF -> video
        #expect(shrinkResult.createdURLs[0].pathExtension.lowercased() == "jpg")
        #expect(shrinkResult.createdURLs[1].pathExtension.lowercased() == "pdf")
        #expect(shrinkResult.createdURLs[2].pathExtension.lowercased() == "mp4")

        let shrinkSnapshots = shrinkProgressBox.withLock { $0 }
        #expect(!shrinkSnapshots.isEmpty)
        #expect(shrinkSnapshots.allSatisfy { $0.total == 3 })
        let shrinkFractions = try shrinkSnapshots.map { try #require($0.fraction) }
        #expect(shrinkFractions.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        for idx in 1..<shrinkFractions.count {
            #expect(shrinkFractions[idx] >= shrinkFractions[idx - 1] - 0.0001)
        }
        #expect(shrinkSnapshots.contains { $0.completed == 1 && ($0.fraction ?? -1.0) > (1.0 / 3.0) })
        let finalShrinkSnapshot = try #require(shrinkSnapshots.last)
        #expect(finalShrinkSnapshot.completed == 3)
        #expect(finalShrinkSnapshot.fraction == 1.0)
        #expect(finalShrinkSnapshot.message == "3 / 3")

        let shrinkContents = try FileManager.default.contentsOfDirectory(atPath: shrinkDir.path)
        #expect(!shrinkContents.contains { $0.hasPrefix(".gotoo-convert-") })

        // 2. Combine mode covering Stage 1 (standalone image), Stage 3 (combined PDF), and Stage 4 (local video)
        let combineDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: combineDir) }

        let cImg = combineDir.appendingPathComponent("cover.png")
        let cPdf1 = combineDir.appendingPathComponent("part1.pdf")
        let cPdf2 = combineDir.appendingPathComponent("part2.pdf")
        let cVideo = combineDir.appendingPathComponent("trailer.mov")
        try writePNG(to: cImg)
        try writeImageHeavyPDF(to: cPdf1, pageCount: 1)
        try writeImageHeavyPDF(to: cPdf2, pageCount: 1)
        try await writeSyntheticVideo(to: cVideo)

        let combineProgressBox = TestLockedBox<[ToolOperationProgress]>([])
        let combineResult = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: cImg, isDirectory: false),
                FileEntry(url: cPdf1, isDirectory: false),
                FileEntry(url: cPdf2, isDirectory: false),
                FileEntry(url: cVideo, isDirectory: false),
            ],
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                pdfMode: .combine,
                pdfShrinkPreset: .compact,
                shrinkCombinedPDF: true,
                includeImagesInCombinedPDF: false,
                videoPreset: .mp4720p,
                destinationMode: .nextToOriginals
            )
        ) { snapshot in
            combineProgressBox.withLock { $0.append(snapshot) }
        }

        #expect(combineResult.failures.isEmpty)
        #expect(!combineResult.wasCancelled)
        #expect(combineResult.processedCount == 3)
        #expect(combineResult.createdURLs.count == 3)
        #expect(combineResult.createdURLs[0].pathExtension.lowercased() == "jpg")
        #expect(combineResult.createdURLs[1].lastPathComponent.contains("Combined"))
        #expect(combineResult.createdURLs[1].pathExtension.lowercased() == "pdf")
        #expect(combineResult.createdURLs[2].pathExtension.lowercased() == "mp4")

        let combineSnapshots = combineProgressBox.withLock { $0 }
        #expect(!combineSnapshots.isEmpty)
        #expect(combineSnapshots.allSatisfy { $0.total == 3 })
        let combineFractions = try combineSnapshots.map { try #require($0.fraction) }
        for idx in 1..<combineFractions.count {
            #expect(combineFractions[idx] >= combineFractions[idx - 1] - 0.0001)
        }
        let finalCombineSnapshot = try #require(combineSnapshots.last)
        #expect(finalCombineSnapshot.completed == 3)
        #expect(finalCombineSnapshot.fraction == 1.0)
        #expect(finalCombineSnapshot.message == "3 / 3")

        let combineContents = try FileManager.default.contentsOfDirectory(atPath: combineDir.path)
        #expect(!combineContents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @Test("Cancellation leaves no staging files and preserves originals across all four conversion modes")
    func cancellationCleanupAcrossAllFourModes() async throws {
        // 1. Mid-batch cancellation after Stage 1 stops before Stage 2 (standalone PDF) and Stage 4 (video)
        let shrinkDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: shrinkDir) }

        let img = shrinkDir.appendingPathComponent("first.png")
        let pdf = shrinkDir.appendingPathComponent("second.pdf")
        let video = shrinkDir.appendingPathComponent("third.mov")
        try writePNG(to: img)
        try writeImageHeavyPDF(to: pdf, pageCount: 2)
        try await writeSyntheticVideo(to: video)

        let shrinkToken = ToolOperationCancelToken()
        let shrinkResult = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: img, isDirectory: false),
                FileEntry(url: pdf, isDirectory: false),
                FileEntry(url: video, isDirectory: false),
            ],
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                pdfMode: .shrink,
                videoPreset: .mp4720p,
                destinationMode: .nextToOriginals
            ),
            cancelToken: shrinkToken
        ) { snapshot in
            if snapshot.completed >= 1 {
                shrinkToken.cancel()
            }
        }

        #expect(shrinkResult.wasCancelled)
        #expect(shrinkResult.processedCount == 1)
        #expect(shrinkResult.createdURLs.count == 1)
        #expect(shrinkResult.createdURLs[0].pathExtension.lowercased() == "jpg")
        #expect(FileManager.default.fileExists(atPath: pdf.path))
        #expect(FileManager.default.fileExists(atPath: video.path))
        let shrinkContents = try FileManager.default.contentsOfDirectory(atPath: shrinkDir.path)
        #expect(!shrinkContents.contains { $0.hasPrefix(".gotoo-convert-") })

        // 2. Mid-batch cancellation after Stage 1 stops before Stage 3 (combined PDF) and Stage 4 (video)
        let combineDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: combineDir) }

        let cImg = combineDir.appendingPathComponent("first.png")
        let cPdf1 = combineDir.appendingPathComponent("part1.pdf")
        let cPdf2 = combineDir.appendingPathComponent("part2.pdf")
        let cVideo = combineDir.appendingPathComponent("clip.mov")
        try writePNG(to: cImg)
        try writeImageHeavyPDF(to: cPdf1, pageCount: 1)
        try writeImageHeavyPDF(to: cPdf2, pageCount: 1)
        try await writeSyntheticVideo(to: cVideo)

        let combineToken = ToolOperationCancelToken()
        let combineProgressBox = TestLockedBox<[ToolOperationProgress]>([])
        let combineResult = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: cImg, isDirectory: false),
                FileEntry(url: cPdf1, isDirectory: false),
                FileEntry(url: cPdf2, isDirectory: false),
                FileEntry(url: cVideo, isDirectory: false),
            ],
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                pdfMode: .combine,
                includeImagesInCombinedPDF: false,
                videoPreset: .mp4720p,
                destinationMode: .nextToOriginals
            ),
            cancelToken: combineToken
        ) { snapshot in
            combineProgressBox.withLock { $0.append(snapshot) }
            if snapshot.completed >= 1 {
                combineToken.cancel()
            }
        }

        #expect(combineResult.wasCancelled)
        #expect(combineResult.processedCount == 1)
        #expect(combineResult.createdURLs.count == 1)
        #expect(combineResult.createdURLs[0].pathExtension.lowercased() == "jpg")
        #expect(combineProgressBox.withLock { $0 }.allSatisfy { $0.completed <= 1 })
        let combineContents = try FileManager.default.contentsOfDirectory(atPath: combineDir.path)
        #expect(!combineContents.contains { $0.hasPrefix(".gotoo-convert-") })

        // 3. Pre-cancelled Stage 3 (combined PDF) and Stage 4 (video) emit no completed units and leave originals intact
        let preCancelToken = ToolOperationCancelToken()
        preCancelToken.cancel()
        let preCancelProgressBox = TestLockedBox<[ToolOperationProgress]>([])
        let preCancelResult = await MediaConversionService.convertBatch(
            entries: [
                FileEntry(url: cPdf1, isDirectory: false),
                FileEntry(url: cPdf2, isDirectory: false),
                FileEntry(url: cVideo, isDirectory: false),
            ],
            options: MediaConversionOptions(
                pdfMode: .combine,
                videoPreset: .mp4720p,
                destinationMode: .replaceOriginals
            ),
            cancelToken: preCancelToken
        ) { snapshot in
            preCancelProgressBox.withLock { $0.append(snapshot) }
        }

        #expect(preCancelResult.wasCancelled)
        #expect(preCancelResult.processedCount == 0)
        #expect(preCancelResult.createdURLs.isEmpty)
        #expect(preCancelResult.trashedOriginals.isEmpty)
        #expect(preCancelProgressBox.withLock { $0 }.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cPdf1.path))
        #expect(FileManager.default.fileExists(atPath: cPdf2.path))
        #expect(FileManager.default.fileExists(atPath: cVideo.path))
        let finalContents = try FileManager.default.contentsOfDirectory(atPath: combineDir.path)
        #expect(!finalContents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @Test("Parallel batch conversion handles duplicate output stems in the same directory without collisions")
    func duplicateOutputStemsProduceUniqueFilesInParallelBatch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let photoPNG = dir.appendingPathComponent("photo.png")
        let photoHEIC = dir.appendingPathComponent("photo.heic")
        let bannerPNG = dir.appendingPathComponent("banner.png")
        let bannerHEIC = dir.appendingPathComponent("banner.heic")

        try writePNG(to: photoPNG, width: 240, height: 180)
        try writePNG(to: bannerPNG, width: 240, height: 180)

        let heic1 = ImageToolsService.convertImage(at: photoPNG, to: photoHEIC, format: .heic, quality: 0.85)
        let heic2 = ImageToolsService.convertImage(at: bannerPNG, to: bannerHEIC, format: .heic, quality: 0.85)
        if case .failure(let err) = heic1 {
            Issue.record("Failed preparing photo.heic fixture: \(err.message)")
            return
        }
        if case .failure(let err) = heic2 {
            Issue.record("Failed preparing banner.heic fixture: \(err.message)")
            return
        }

        let entries = [
            FileEntry(url: photoPNG, isDirectory: false),
            FileEntry(url: photoHEIC, isDirectory: false),
            FileEntry(url: bannerPNG, isDirectory: false),
            FileEntry(url: bannerHEIC, isDirectory: false),
        ]

        let result = await MediaConversionService.convertBatch(
            entries: entries,
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                imageQuality: 0.85,
                stripImageMetadata: true,
                destinationMode: .nextToOriginals
            )
        )

        #expect(result.failures.isEmpty)
        #expect(!result.wasCancelled)
        #expect(result.processedCount == 4)
        #expect(result.createdURLs.count == 4)
        #expect(Set(result.createdURLs.map(\.standardizedFileURL)).count == 4)

        for created in result.createdURLs {
            #expect(FileManager.default.fileExists(atPath: created.path))
            let source = try #require(CGImageSourceCreateWithURL(created as CFURL, nil))
            #expect(CGImageSourceGetCount(source) >= 1)
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!contents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @Test("Cancelling parallel batch via Task.cancel() or ToolOperationCancelToken stops workers and cleans staging files")
    func taskCancelAndTokenCancelCleanUpStagingFiles() async throws {
        // 1. Mid-batch cancellation via Swift Task.cancel() on multi-PDF shrink
        let taskCancelDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: taskCancelDir) }

        var pdfURLs: [URL] = []
        for idx in 0..<6 {
            let pdfURL = taskCancelDir.appendingPathComponent("doc\(idx).pdf")
            try writeImageHeavyPDF(to: pdfURL, pageCount: 3)
            pdfURLs.append(pdfURL)
        }
        let pdfEntries = pdfURLs.map { FileEntry(url: $0, isDirectory: false) }

        let sawProgressBox = TestLockedBox<Bool>(false)
        let batchTask = Task {
            await MediaConversionService.convertBatch(
                entries: pdfEntries,
                options: MediaConversionOptions(
                    pdfMode: .shrink,
                    pdfShrinkPreset: .high,
                    destinationMode: .replaceOriginals
                )
            ) { _ in
                sawProgressBox.withLock { $0 = true }
            }
        }

        for _ in 0..<200 where !sawProgressBox.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        batchTask.cancel()
        let taskResult = await batchTask.value

        #expect(taskResult.wasCancelled)
        let taskDirContents = try FileManager.default.contentsOfDirectory(atPath: taskCancelDir.path)
        #expect(!taskDirContents.contains { $0.hasPrefix(".gotoo-convert-") })

        if let undoAction = taskResult.undoAction() {
            let undoService = UndoService()
            undoService.record(undoAction)
            if case .failure(let err) = undoService.undo() {
                Issue.record("Undo after Task.cancel() failed: \(err.message)")
            }
        }
        for pdfURL in pdfURLs {
            #expect(FileManager.default.fileExists(atPath: pdfURL.path))
        }

        // 2. Mid-batch cancellation via ToolOperationCancelToken on mixed parallel images + PDFs
        let tokenCancelDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tokenCancelDir) }

        var mixedEntries: [FileEntry] = []
        for idx in 0..<8 {
            let imgURL = tokenCancelDir.appendingPathComponent("img\(idx).png")
            try writePNG(to: imgURL, width: 320, height: 240)
            mixedEntries.append(FileEntry(url: imgURL, isDirectory: false))
        }
        for idx in 0..<4 {
            let pdfURL = tokenCancelDir.appendingPathComponent("file\(idx).pdf")
            try writeImageHeavyPDF(to: pdfURL, pageCount: 2)
            mixedEntries.append(FileEntry(url: pdfURL, isDirectory: false))
        }

        let token = ToolOperationCancelToken()
        let progressBox = TestLockedBox<[ToolOperationProgress]>([])
        let tokenResult = await MediaConversionService.convertBatch(
            entries: mixedEntries,
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                pdfMode: .shrink,
                pdfShrinkPreset: .medium,
                destinationMode: .nextToOriginals
            ),
            cancelToken: token
        ) { snapshot in
            progressBox.withLock { $0.append(snapshot) }
            if snapshot.completed >= 1 {
                token.cancel()
            }
        }

        #expect(tokenResult.wasCancelled)
        #expect(tokenResult.processedCount < mixedEntries.count)
        let snapshots = progressBox.withLock { $0 }
        let fractions = try snapshots.map { try #require($0.fraction) }
        for idx in 1..<fractions.count {
            #expect(fractions[idx] >= fractions[idx - 1] - 0.0001)
        }
        let tokenDirContents = try FileManager.default.contentsOfDirectory(atPath: tokenCancelDir.path)
        #expect(!tokenDirContents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @Test("Parallel batch conversion keeps cooperative pool responsive and measures multi-image and multi-PDF runtime")
    func parallelBatchConversionKeepsCooperativePoolResponsiveAndMeasuresRuntime() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let imageDir = dir.appendingPathComponent("images", isDirectory: true)
        let pdfDir = dir.appendingPathComponent("pdfs", isDirectory: true)
        let serialImageOutDir = dir.appendingPathComponent("serial-images", isDirectory: true)
        let serialPDFOutDir = dir.appendingPathComponent("serial-pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: serialImageOutDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: serialPDFOutDir, withIntermediateDirectories: true)

        let imageEntries: [FileEntry] = try (0..<20).map { idx in
            let imgURL = imageDir.appendingPathComponent("photo_\(idx).png")
            try writePNG(to: imgURL, width: 640, height: 480)
            return FileEntry(url: imgURL, isDirectory: false)
        }

        let pdfEntries: [FileEntry] = try (0..<4).map { idx in
            let pdfURL = pdfDir.appendingPathComponent("doc_\(idx).pdf")
            try writeImageHeavyPDF(to: pdfURL, pageCount: 2)
            return FileEntry(url: pdfURL, isDirectory: false)
        }

        // 1. Measure serial baseline for 20 images and 4 PDFs
        let serialImageStart = ContinuousClock.now
        for (idx, entry) in imageEntries.enumerated() {
            let outURL = serialImageOutDir.appendingPathComponent("photo_\(idx).jpg")
            let res = ImageToolsService.convertImage(
                at: entry.url,
                to: outURL,
                format: .jpeg,
                quality: 0.85,
                stripMetadata: true
            )
            if case .failure(let err) = res {
                Issue.record("Serial baseline image conversion failed: \(err.message)")
                return
            }
        }
        let serialImageDuration = ContinuousClock.now - serialImageStart

        let serialPDFStart = ContinuousClock.now
        for (idx, entry) in pdfEntries.enumerated() {
            let outURL = serialPDFOutDir.appendingPathComponent("doc_\(idx).pdf")
            let res = MediaConversionService.shrinkPDF(at: entry.url, to: outURL, preset: .medium)
            if case .failure(let err) = res {
                Issue.record("Serial baseline PDF shrink failed: \(err.message)")
                return
            }
        }
        let serialPDFDuration = ContinuousClock.now - serialPDFStart

        // 2. Measure parallel batch conversion for 20 images
        let parallelImageStart = ContinuousClock.now
        let imageBatchResult = await MediaConversionService.convertBatch(
            entries: imageEntries,
            options: MediaConversionOptions(
                imageFormat: .jpeg,
                imageQuality: 0.85,
                stripImageMetadata: true,
                destinationMode: .convertedSubfolder
            )
        )
        let parallelImageDuration = ContinuousClock.now - parallelImageStart

        #expect(imageBatchResult.failures.isEmpty)
        #expect(!imageBatchResult.wasCancelled)
        #expect(imageBatchResult.processedCount == 20)
        #expect(imageBatchResult.createdURLs.count == 20)

        // 3. Measure parallel batch conversion for 4 PDFs while probing cooperative pool progress
        let batchFinishedBox = TestLockedBox<Bool>(false)
        let probeTicksBox = TestLockedBox<Int>(0)
        let progressBox = TestLockedBox<[ToolOperationProgress]>([])

        let parallelPDFStart = ContinuousClock.now
        let pdfBatchResult: MediaConversionBatchResult = await withTaskGroup(of: MediaConversionBatchResult?.self) { group in
            group.addTask {
                let result = await MediaConversionService.convertBatch(
                    entries: pdfEntries,
                    options: MediaConversionOptions(
                        pdfMode: .shrink,
                        pdfShrinkPreset: .medium,
                        destinationMode: .convertedSubfolder
                    )
                ) { snapshot in
                    progressBox.withLock { $0.append(snapshot) }
                }
                batchFinishedBox.withLock { $0 = true }
                return result
            }

            group.addTask {
                while !batchFinishedBox.withLock({ $0 }) {
                    probeTicksBox.withLock { $0 += 1 }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return nil
            }

            var capturedResult: MediaConversionBatchResult?
            for await value in group {
                if let value {
                    capturedResult = value
                }
            }
            return capturedResult
                ?? MediaConversionBatchResult(
                    createdURLs: [],
                    trashedOriginals: [],
                    processedCount: 0,
                    failures: ["Missing batch result"],
                    wasCancelled: false
                )
        }
        let parallelPDFDuration = ContinuousClock.now - parallelPDFStart

        #expect(pdfBatchResult.failures.isEmpty)
        #expect(!pdfBatchResult.wasCancelled)
        #expect(pdfBatchResult.processedCount == 4)
        #expect(pdfBatchResult.createdURLs.count == 4)
        #expect(probeTicksBox.withLock { $0 } > 0)

        let pdfSnapshots = progressBox.withLock { $0 }
        #expect(!pdfSnapshots.isEmpty)
        #expect(pdfSnapshots.allSatisfy { $0.total == 4 })
        let pdfFractions = try pdfSnapshots.map { try #require($0.fraction) }
        for idx in 1..<pdfFractions.count {
            #expect(pdfFractions[idx] >= pdfFractions[idx - 1] - 0.0001)
        }
        let finalSnapshot = try #require(pdfSnapshots.last)
        #expect(finalSnapshot.completed == 4)
        #expect(finalSnapshot.fraction == 1.0)
        #expect(finalSnapshot.message == "4 / 4")

        #expect(serialImageDuration > .zero)
        #expect(parallelImageDuration > .zero)
        #expect(serialPDFDuration > .zero)
        #expect(parallelPDFDuration > .zero)

        let imageConvertedContents = try FileManager.default.contentsOfDirectory(
            atPath: imageDir.appendingPathComponent("Converted").path
        )
        #expect(!imageConvertedContents.contains { $0.hasPrefix(".gotoo-convert-") })
        let pdfConvertedContents = try FileManager.default.contentsOfDirectory(
            atPath: pdfDir.appendingPathComponent("Converted").path
        )
        #expect(!pdfConvertedContents.contains { $0.hasPrefix(".gotoo-convert-") })
    }

    @Test("FileService.setTimestamps updates creation and modification dates and UndoService restores and redoes them cleanly")
    func fileServiceSetTimestampsAndUndoRedo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)

        let fm = FileManager.default
        let initialCreatedA = Date(timeIntervalSince1970: 1_678_439_700)
        let initialModifiedA = Date(timeIntervalSince1970: 1_681_295_400)
        let initialCreatedB = Date(timeIntervalSince1970: 1_705_759_200)
        let initialModifiedB = Date(timeIntervalSince1970: 1_708_620_300)
        try fm.setAttributes([.creationDate: initialCreatedA, .modificationDate: initialModifiedA], ofItemAtPath: fileA.path)
        try fm.setAttributes([.creationDate: initialCreatedB, .modificationDate: initialModifiedB], ofItemAtPath: fileB.path)

        let undoService = UndoService()

        // 1. Single-item creation + modification update, then undo and redo
        let updatedCreatedA = Date(timeIntervalSince1970: 1_715_000_000)
        let updatedModifiedA = Date(timeIntervalSince1970: 1_720_000_000)
        let singleResult = FileService.setTimestamps(
            [fileA],
            creationDate: updatedCreatedA,
            modificationDate: updatedModifiedA
        )
        #expect(!singleResult.hasFailures)
        #expect(singleResult.applied.count == 1)

        let afterSingleAttrs = try fm.attributesOfItem(atPath: fileA.path)
        let diskCreatedA = try #require(afterSingleAttrs[.creationDate] as? Date)
        let diskModifiedA = try #require(afterSingleAttrs[.modificationDate] as? Date)
        #expect(abs(diskCreatedA.timeIntervalSince(updatedCreatedA)) < 1.5)
        #expect(abs(diskModifiedA.timeIntervalSince(updatedModifiedA)) < 1.5)

        undoService.record(.timestampChanges(singleResult.applied, label: "Update Timestamps"))
        if case .failure(let err) = undoService.undo() {
            Issue.record("Undo timestampChanges failed: \(err.message)")
        }
        let undoneAttrs = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(undoneAttrs[.creationDate] as? Date)).timeIntervalSince(initialCreatedA)) < 1.5)
        #expect(abs((try #require(undoneAttrs[.modificationDate] as? Date)).timeIntervalSince(initialModifiedA)) < 1.5)

        if case .failure(let err) = undoService.redo() {
            Issue.record("Redo timestampChanges failed: \(err.message)")
        }
        let redoneAttrs = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(redoneAttrs[.creationDate] as? Date)).timeIntervalSince(updatedCreatedA)) < 1.5)
        #expect(abs((try #require(redoneAttrs[.modificationDate] as? Date)).timeIntervalSince(updatedModifiedA)) < 1.5)

        // 2. Multi-item modification-only update leaves each file's creation date untouched
        let sharedModified = Date(timeIntervalSince1970: 1_735_000_000)
        let batchResult = FileService.setTimestamps(
            [fileA, fileB],
            creationDate: nil,
            modificationDate: sharedModified
        )
        #expect(!batchResult.hasFailures)
        #expect(batchResult.applied.count == 2)
        #expect(batchResult.applied.allSatisfy { $0.previousCreationDate == nil && $0.updatedCreationDate == nil })

        let batchAttrsA = try fm.attributesOfItem(atPath: fileA.path)
        let batchAttrsB = try fm.attributesOfItem(atPath: fileB.path)
        #expect(abs((try #require(batchAttrsA[.creationDate] as? Date)).timeIntervalSince(updatedCreatedA)) < 1.5)
        #expect(abs((try #require(batchAttrsB[.creationDate] as? Date)).timeIntervalSince(initialCreatedB)) < 1.5)
        #expect(abs((try #require(batchAttrsA[.modificationDate] as? Date)).timeIntervalSince(sharedModified)) < 1.5)
        #expect(abs((try #require(batchAttrsB[.modificationDate] as? Date)).timeIntervalSince(sharedModified)) < 1.5)

        // 3. Partial failure reports per-item error and omits failed item from applied undo records
        let missingURL = dir.appendingPathComponent("does-not-exist.txt")
        let partialTargetMod = Date(timeIntervalSince1970: 1_740_000_000)
        let partialResult = FileService.setTimestamps(
            [fileA, missingURL],
            creationDate: nil,
            modificationDate: partialTargetMod
        )
        #expect(partialResult.hasFailures)
        #expect(partialResult.failures.count == 1)
        #expect(partialResult.applied.count == 1)
        #expect(partialResult.applied[0].url == fileA)

        // 4. UndoService rolls back already-restored items if a later item in the same batch fails
        let rollbackUndo = UndoService()
        let failingRecord = FileService.TimestampChangeRecord(
            url: missingURL,
            previousCreationDate: nil,
            previousModificationDate: initialModifiedB,
            updatedCreationDate: nil,
            updatedModificationDate: partialTargetMod
        )
        rollbackUndo.record(.timestampChanges([partialResult.applied[0], failingRecord], label: "Partial Batch"))
        if case .success = rollbackUndo.undo() {
            Issue.record("Expected undo to fail when a target file is missing")
        }
        let afterRollbackAttrsA = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(afterRollbackAttrsA[.modificationDate] as? Date)).timeIntervalSince(partialTargetMod)) < 1.5)
    }
}

private final class TestLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
