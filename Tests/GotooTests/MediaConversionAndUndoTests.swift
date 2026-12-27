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
}
