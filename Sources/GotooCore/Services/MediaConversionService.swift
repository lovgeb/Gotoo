import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import GotooAI
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum ConversionDestinationMode: String, CaseIterable, Codable, Sendable {
    case nextToOriginals
    case convertedSubfolder
    case replaceOriginals

    public var localizedTitle: String {
        switch self {
        case .nextToOriginals:
            return GotooL10n.text("convert.destination.nextToOriginals", defaultValue: "Next to Originals")
        case .convertedSubfolder:
            return GotooL10n.text("convert.destination.convertedSubfolder", defaultValue: "In \"Converted\" Folder")
        case .replaceOriginals:
            return GotooL10n.text("convert.destination.replaceOriginals", defaultValue: "Replace Originals")
        }
    }

    public var localizedDescription: String {
        switch self {
        case .nextToOriginals:
            return GotooL10n.text(
                "convert.destination.desc.nextToOriginals",
                defaultValue: "Saves new files beside the originals using unique names."
            )
        case .convertedSubfolder:
            return GotooL10n.text(
                "convert.destination.desc.convertedSubfolder",
                defaultValue: "Saves outputs inside a \"Converted\" subfolder next to each source."
            )
        case .replaceOriginals:
            return GotooL10n.text(
                "convert.destination.desc.replaceOriginals",
                defaultValue: "Moves originals to Trash only after each replacement finishes writing."
            )
        }
    }
}

public enum PDFConversionMode: String, CaseIterable, Codable, Sendable {
    case shrink
    case combine

    public var localizedTitle: String {
        switch self {
        case .shrink:
            return GotooL10n.text("convert.pdf.mode.shrink", defaultValue: "Shrink PDF")
        case .combine:
            return GotooL10n.text("convert.pdf.mode.combine", defaultValue: "Combine into One PDF")
        }
    }
}

public enum PDFShrinkPreset: String, CaseIterable, Codable, Sendable {
    case high
    case medium
    case compact

    public var dpi: CGFloat {
        switch self {
        case .high: return 200
        case .medium: return 144
        case .compact: return 96
        }
    }

    public var jpegQuality: Double {
        switch self {
        case .high: return 0.84
        case .medium: return 0.70
        case .compact: return 0.52
        }
    }

    public var localizedTitle: String {
        switch self {
        case .high:
            return GotooL10n.text("convert.pdf.preset.high", defaultValue: "Balanced (200 DPI)")
        case .medium:
            return GotooL10n.text("convert.pdf.preset.medium", defaultValue: "Smaller (144 DPI)")
        case .compact:
            return GotooL10n.text("convert.pdf.preset.compact", defaultValue: "Smallest (96 DPI)")
        }
    }
}

public enum VideoConversionPreset: String, CaseIterable, Codable, Sendable {
    case mp41080p
    case mp4720p
    case audioM4A
    case animatedGIF

    public var fileExtension: String {
        switch self {
        case .mp41080p, .mp4720p: return "mp4"
        case .audioM4A: return "m4a"
        case .animatedGIF: return "gif"
        }
    }

    public var outputFileType: AVFileType? {
        switch self {
        case .mp41080p, .mp4720p: return .mp4
        case .audioM4A: return .m4a
        case .animatedGIF: return nil
        }
    }

    public var avExportPresetNames: [String] {
        switch self {
        case .mp41080p:
            return [AVAssetExportPreset1920x1080, AVAssetExportPresetHighestQuality, AVAssetExportPresetPassthrough]
        case .mp4720p:
            return [AVAssetExportPreset1280x720, AVAssetExportPresetMediumQuality, AVAssetExportPresetHighestQuality]
        case .audioM4A:
            return [AVAssetExportPresetAppleM4A]
        case .animatedGIF:
            return []
        }
    }

    public var localizedTitle: String {
        switch self {
        case .mp41080p:
            return GotooL10n.text("convert.video.preset.mp41080p", defaultValue: "MP4 (1080p)")
        case .mp4720p:
            return GotooL10n.text("convert.video.preset.mp4720p", defaultValue: "MP4 (720p)")
        case .audioM4A:
            return GotooL10n.text("convert.video.preset.audioM4A", defaultValue: "Audio Only (M4A)")
        case .animatedGIF:
            return GotooL10n.text("convert.video.preset.animatedGIF", defaultValue: "Animated GIF")
        }
    }
}

public struct MediaConversionOptions: Sendable, Equatable {
    public var imageFormat: ImageOutputFormat
    public var imageQuality: Double
    public var imageMaxDimension: Int?
    public var stripImageMetadata: Bool
    public var pdfMode: PDFConversionMode
    public var pdfShrinkPreset: PDFShrinkPreset
    public var shrinkCombinedPDF: Bool
    public var includeImagesInCombinedPDF: Bool
    public var videoPreset: VideoConversionPreset
    public var gifFrameRate: Double
    public var gifMaxWidth: Int
    public var destinationMode: ConversionDestinationMode

    public init(
        imageFormat: ImageOutputFormat = .jpeg,
        imageQuality: Double = 0.85,
        imageMaxDimension: Int? = nil,
        stripImageMetadata: Bool = true,
        pdfMode: PDFConversionMode = .shrink,
        pdfShrinkPreset: PDFShrinkPreset = .medium,
        shrinkCombinedPDF: Bool = true,
        includeImagesInCombinedPDF: Bool = false,
        videoPreset: VideoConversionPreset = .mp41080p,
        gifFrameRate: Double = 10,
        gifMaxWidth: Int = 640,
        destinationMode: ConversionDestinationMode = .nextToOriginals
    ) {
        self.imageFormat = imageFormat
        self.imageQuality = imageQuality
        self.imageMaxDimension = imageMaxDimension
        self.stripImageMetadata = stripImageMetadata
        self.pdfMode = pdfMode
        self.pdfShrinkPreset = pdfShrinkPreset
        self.shrinkCombinedPDF = shrinkCombinedPDF
        self.includeImagesInCombinedPDF = includeImagesInCombinedPDF
        self.videoPreset = videoPreset
        self.gifFrameRate = gifFrameRate
        self.gifMaxWidth = gifMaxWidth
        self.destinationMode = destinationMode
    }
}

public struct MediaConversionFailure: Sendable, Equatable {
    public let fileName: String
    public let reason: String

    public init(fileName: String, reason: String) {
        self.fileName = fileName
        self.reason = reason
    }

    public var displayText: String {
        fileName.isEmpty ? reason : "\(fileName) — \(reason)"
    }
}

public struct MediaConversionBatchResult: Sendable {
    public let createdURLs: [URL]
    public let trashedOriginals: [(original: URL, trashed: URL)]
    public let processedCount: Int
    public let failures: [String]
    public let failureDetails: [MediaConversionFailure]
    public let wasCancelled: Bool

    public init(
        createdURLs: [URL],
        trashedOriginals: [(original: URL, trashed: URL)],
        processedCount: Int,
        failures: [String],
        failureDetails: [MediaConversionFailure]? = nil,
        wasCancelled: Bool
    ) {
        self.createdURLs = createdURLs
        self.trashedOriginals = trashedOriginals
        self.processedCount = processedCount
        self.failures = failures
        self.failureDetails =
            failureDetails
            ?? failures.map { MediaConversionFailure(fileName: "", reason: $0) }
        self.wasCancelled = wasCancelled
    }

    public func undoAction(label: String? = nil) -> UndoService.Action? {
        guard !createdURLs.isEmpty || !trashedOriginals.isEmpty else { return nil }
        let undoLabel =
            label
            ?? String(
                format: GotooL10n.text("convert.undo.batchLabel", defaultValue: "Convert %lld item(s)"),
                Int64(max(processedCount, createdURLs.count))
            )
        if !trashedOriginals.isEmpty {
            return .composite(
                [
                    .trashed(trashedOriginals, label: undoLabel),
                    .createdCopies(createdURLs, label: undoLabel),
                ],
                label: undoLabel
            )
        }
        return .createdCopies(createdURLs, label: undoLabel)
    }
}

/// Pure Apple-framework media conversion service for images, PDFs, and local videos with atomic staging, cancellation, and Undo support.
public enum MediaConversionService {

    private static let maxRasterDimension: CGFloat = 4096
    private static let maxGIFDurationSeconds: Double = 60
    private static let maxGIFFrameCount: Int = 300

    private final class ExportSessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) {
            self.session = session
        }
    }

    private final class ImageDestinationBox: @unchecked Sendable {
        let destination: CGImageDestination
        init(_ destination: CGImageDestination) {
            self.destination = destination
        }
    }

    private final class CGImageBox: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) {
            self.image = image
        }
    }

    private struct FinalizedOutput: Sendable {
        let created: URL
        let trashed: [(original: URL, trashed: URL)]
    }

    private static func withBridgedCancelToken<T: Sendable>(
        _ externalToken: ToolOperationCancelToken?,
        operation: (ToolOperationCancelToken) async -> T
    ) async -> T {
        let bridgedToken = ToolOperationCancelToken()
        let registrationID = externalToken?.registerCancelHandler {
            bridgedToken.cancel()
        }
        defer {
            if let registrationID {
                externalToken?.unregisterCancelHandler(registrationID)
            }
        }
        return await withTaskCancellationHandler {
            await operation(bridgedToken)
        } onCancel: {
            bridgedToken.cancel()
        }
    }

    // MARK: - Destination & Staging Helpers

    public static func targetDirectory(for sourceURL: URL, mode: ConversionDestinationMode) -> URL {
        let parent = sourceURL.deletingLastPathComponent()
        switch mode {
        case .nextToOriginals, .replaceOriginals:
            return parent
        case .convertedSubfolder:
            return parent.appendingPathComponent("Converted", isDirectory: true)
        }
    }

    private static func makeStagingURL(in directory: URL, fileExtension: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let suffix = cleanExt.isEmpty ? "" : ".\(cleanExt)"
        return directory.appendingPathComponent(".gotoo-convert-\(UUID().uuidString)\(suffix)")
    }

    private static func finalizeStagedOutput(
        stagingURL: URL,
        targetDirectory: URL,
        desiredFilename: String,
        originalsToReplace: [URL],
        mode: ConversionDestinationMode
    ) -> Result<FinalizedOutput, FileOpError> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stagingURL.path) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "convert.error.missingOutput",
                        defaultValue: "Conversion finished without producing an output file."
                    )
                )
            )
        }

        switch mode {
        case .nextToOriginals, .convertedSubfolder:
            let finalURL = FileService.uniqueTarget(targetDirectory, desiredFilename, fm)
            do {
                try fm.moveItem(at: stagingURL, to: finalURL)
                return .success(FinalizedOutput(created: finalURL, trashed: []))
            } catch {
                try? fm.removeItem(at: stagingURL)
                return .failure(FileOpError.from(error, action: "convert"))
            }

        case .replaceOriginals:
            var trashedPairs: [(original: URL, trashed: URL)] = []
            do {
                for orig in originalsToReplace {
                    var resulting: NSURL?
                    try fm.trashItem(at: orig, resultingItemURL: &resulting)
                    guard let trashedURL = resulting as URL? else {
                        throw FileOpError(
                            message: String(
                                format: GotooL10n.text(
                                    "convert.error.trashOriginalFailed",
                                    defaultValue: "Could not move original \"%@\" to Trash."
                                ),
                                orig.lastPathComponent
                            )
                        )
                    }
                    trashedPairs.append((original: orig, trashed: trashedURL))
                }
                let finalURL = FileService.uniqueTarget(targetDirectory, desiredFilename, fm)
                try fm.moveItem(at: stagingURL, to: finalURL)
                return .success(FinalizedOutput(created: finalURL, trashed: trashedPairs))
            } catch {
                try? fm.removeItem(at: stagingURL)
                for pair in trashedPairs.reversed() {
                    try? fm.moveItem(at: pair.trashed, to: pair.original)
                }
                if let opErr = error as? FileOpError {
                    return .failure(opErr)
                }
                return .failure(FileOpError.from(error, action: "convert"))
            }
        }
    }

    // MARK: - PDF Shrinking

    public static func shrinkPDF(
        at source: URL,
        to destination: URL,
        preset: PDFShrinkPreset,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) -> OpResult {
        guard source.isFileURL, let doc = PDFDocument(url: source) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "convert.error.unreadablePDF",
                            defaultValue: "Could not open PDF \"%@\"."
                        ),
                        source.lastPathComponent
                    )
                )
            )
        }
        return shrinkPDF(document: doc, to: destination, preset: preset, cancelToken: cancelToken, onProgress: onProgress)
    }

    public static func shrinkPDF(
        document: PDFDocument,
        to destination: URL,
        preset: PDFShrinkPreset,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) -> OpResult {
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "convert.error.emptyPDF",
                        defaultValue: "The selected PDF has no pages."
                    )
                )
            )
        }

        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return .failure(FileOpError.from(error, action: "shrinkPDF"))
        }

        guard let pdfContext = CGContext(destination as CFURL, mediaBox: nil, nil) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "convert.error.createPDFContextFailed",
                        defaultValue: "Could not create PDF output writer."
                    )
                )
            )
        }

        let scale = preset.dpi / 72.0
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let jpegProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.1, min(1.0, preset.jpegQuality))
        ]

        for pageIndex in 0..<pageCount {
            if cancelToken?.isCancelled == true || Task.isCancelled {
                pdfContext.closePDF()
                try? FileManager.default.removeItem(at: destination)
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.cancelled",
                            defaultValue: "Conversion was cancelled."
                        )
                    )
                )
            }

            let pageSucceeded: Bool = autoreleasepool {
                guard let page = document.page(at: pageIndex) else { return false }
                let pageRect = page.bounds(for: .mediaBox)
                guard pageRect.width > 0, pageRect.height > 0 else { return false }

                let rawWidth = pageRect.width * scale
                let rawHeight = pageRect.height * scale
                let maxEdge = max(rawWidth, rawHeight)
                let clampRatio = maxEdge > maxRasterDimension ? (maxRasterDimension / maxEdge) : 1.0
                let pixelWidth = max(1, Int((rawWidth * clampRatio).rounded()))
                let pixelHeight = max(1, Int((rawHeight * clampRatio).rounded()))

                guard
                    let bitmapCtx = CGContext(
                        data: nil,
                        width: pixelWidth,
                        height: pixelHeight,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                    )
                else {
                    return false
                }

                bitmapCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                bitmapCtx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
                bitmapCtx.interpolationQuality = .high
                bitmapCtx.scaleBy(
                    x: CGFloat(pixelWidth) / pageRect.width,
                    y: CGFloat(pixelHeight) / pageRect.height
                )
                bitmapCtx.translateBy(x: -pageRect.minX, y: -pageRect.minY)
                page.draw(with: .mediaBox, to: bitmapCtx)

                guard let rendered = bitmapCtx.makeImage() else { return false }

                let jpegData = NSMutableData()
                guard
                    let imgDest = CGImageDestinationCreateWithData(
                        jpegData as CFMutableData,
                        UTType.jpeg.identifier as CFString,
                        1,
                        nil
                    )
                else {
                    return false
                }
                CGImageDestinationAddImage(imgDest, rendered, jpegProps as CFDictionary)
                guard CGImageDestinationFinalize(imgDest),
                    let provider = CGDataProvider(data: jpegData as CFData),
                    let jpegImage = CGImage(
                        jpegDataProviderSource: provider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                    )
                else {
                    return false
                }

                var mediaBox = CGRect(origin: .zero, size: pageRect.size)
                pdfContext.beginPage(mediaBox: &mediaBox)
                pdfContext.draw(jpegImage, in: mediaBox)
                pdfContext.endPage()
                return true
            }

            guard pageSucceeded else {
                pdfContext.closePDF()
                try? FileManager.default.removeItem(at: destination)
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.renderPDFPageFailed",
                            defaultValue: "Could not compress PDF page."
                        )
                    )
                )
            }

            onProgress?(Double(pageIndex + 1) / Double(pageCount))
        }

        pdfContext.closePDF()
        return .success(())
    }

    // MARK: - Video Conversion (AVFoundation)

    public static func convertVideo(
        at source: URL,
        to destination: URL,
        preset: VideoConversionPreset,
        gifFrameRate: Double = 10,
        gifMaxWidth: Int = 640,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async -> OpResult {
        await withBridgedCancelToken(cancelToken) { bridgedToken in
            if bridgedToken.isCancelled || Task.isCancelled {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                    )
                )
            }

            if preset == .animatedGIF {
                return await exportAnimatedGIF(
                    at: source,
                    to: destination,
                    frameRate: gifFrameRate,
                    maxWidth: gifMaxWidth,
                    cancelToken: bridgedToken,
                    onProgress: onProgress
                )
            }

            guard let outputFileType = preset.outputFileType else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.unsupportedVideoPreset",
                            defaultValue: "Unsupported video export preset."
                        )
                    )
                )
            }

            let asset = AVURLAsset(url: source)
            if preset == .audioM4A {
                let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                if audioTracks.isEmpty {
                    return .failure(
                        FileOpError(
                            message: String(
                                format: GotooL10n.text(
                                    "convert.error.noAudioTrack",
                                    defaultValue: "\"%@\" does not contain an audio track."
                                ),
                                source.lastPathComponent
                            )
                        )
                    )
                }
            }

            var chosenPreset: String?
            for candidate in preset.avExportPresetNames {
                let isCompatible = await AVAssetExportSession.compatibility(
                    ofExportPreset: candidate,
                    with: asset,
                    outputFileType: outputFileType
                )
                if isCompatible {
                    chosenPreset = candidate
                    break
                }
            }

            guard let exportPreset = chosenPreset,
                let session = AVAssetExportSession(asset: asset, presetName: exportPreset)
            else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "convert.error.videoExportUnavailable",
                                defaultValue: "Cannot export \"%@\" with the selected preset."
                            ),
                            source.lastPathComponent
                        )
                    )
                )
            }

            await BlockingIOExecutor.run(qos: .userInitiated) {
                try? FileManager.default.removeItem(at: destination)
            }
            session.outputURL = destination
            session.outputFileType = outputFileType
            session.shouldOptimizeForNetworkUse = true

            let box = ExportSessionBox(session)
            let watcher = Task {
                while !Task.isCancelled {
                    if bridgedToken.isCancelled {
                        box.session.cancelExport()
                        return
                    }
                    let progress = Double(box.session.progress)
                    onProgress?(max(0.0, min(1.0, progress)))
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }

            await withTaskCancellationHandler {
                await box.session.export()
            } onCancel: {
                box.session.cancelExport()
            }
            watcher.cancel()

            switch box.session.status {
            case .completed:
                onProgress?(1.0)
                return .success(())
            case .cancelled:
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    try? FileManager.default.removeItem(at: destination)
                }
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                    )
                )
            default:
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    try? FileManager.default.removeItem(at: destination)
                }
                let detail = box.session.error?.localizedDescription ?? source.lastPathComponent
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "convert.error.videoExportFailed",
                                defaultValue: "Video conversion failed: %@"
                            ),
                            detail
                        )
                    )
                )
            }
        }
    }

    public static func exportAnimatedGIF(
        at source: URL,
        to destination: URL,
        frameRate: Double = 10,
        maxWidth: Int = 640,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async -> OpResult {
        await withBridgedCancelToken(cancelToken) { bridgedToken in
            let asset = AVURLAsset(url: source)
            let duration: CMTime
            do {
                duration = try await asset.load(.duration)
            } catch {
                return .failure(FileOpError.from(error, action: "exportGIF"))
            }

            let totalSeconds = CMTimeGetSeconds(duration)
            guard totalSeconds.isFinite, totalSeconds > 0 else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "convert.error.invalidVideoDuration",
                                defaultValue: "Could not read video duration for \"%@\"."
                            ),
                            source.lastPathComponent
                        )
                    )
                )
            }

            let clampedFPS = max(1.0, min(20.0, frameRate))
            let cappedDuration = min(totalSeconds, maxGIFDurationSeconds)
            let frameCount = max(1, min(maxGIFFrameCount, Int((cappedDuration * clampedFPS).rounded())))
            let frameDelay = cappedDuration / Double(frameCount)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            let clampedWidth = CGFloat(max(64, min(1920, maxWidth)))
            generator.maximumSize = CGSize(width: clampedWidth, height: clampedWidth)
            let tolerance = CMTime(seconds: min(0.05, frameDelay * 0.5), preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance

            let destBox: ImageDestinationBox? = await BlockingIOExecutor.run(qos: .userInitiated) {
                try? FileManager.default.removeItem(at: destination)
                guard
                    let imageDest = CGImageDestinationCreateWithURL(
                        destination as CFURL,
                        UTType.gif.identifier as CFString,
                        frameCount,
                        nil
                    )
                else {
                    return nil
                }
                let gifFileProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFLoopCount: 0
                    ]
                ]
                CGImageDestinationSetProperties(imageDest, gifFileProps as CFDictionary)
                return ImageDestinationBox(imageDest)
            }

            guard let destBox else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.createGIFDestinationFailed",
                            defaultValue: "Could not create GIF output file."
                        )
                    )
                )
            }

            var writtenFrames = 0
            for frameIndex in 0..<frameCount {
                if bridgedToken.isCancelled || Task.isCancelled {
                    await BlockingIOExecutor.run(qos: .userInitiated) {
                        try? FileManager.default.removeItem(at: destination)
                    }
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                        )
                    )
                }
                let sampleTime = CMTime(seconds: Double(frameIndex) * frameDelay, preferredTimescale: 600)
                do {
                    let (cgImage, _) = try await generator.image(at: sampleTime)
                    let imageBox = CGImageBox(cgImage)
                    let added: Bool = await BlockingIOExecutor.run(qos: .userInitiated) {
                        if bridgedToken.isCancelled {
                            return false
                        }
                        let frameProps: [CFString: Any] = [
                            kCGImagePropertyGIFDictionary: [
                                kCGImagePropertyGIFUnclampedDelayTime: frameDelay,
                                kCGImagePropertyGIFDelayTime: frameDelay,
                            ]
                        ]
                        CGImageDestinationAddImage(destBox.destination, imageBox.image, frameProps as CFDictionary)
                        return true
                    }
                    if !added {
                        await BlockingIOExecutor.run(qos: .userInitiated) {
                            try? FileManager.default.removeItem(at: destination)
                        }
                        return .failure(
                            FileOpError(
                                message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                            )
                        )
                    }
                    writtenFrames += 1
                } catch {
                    if writtenFrames == 0 && frameIndex == frameCount - 1 {
                        await BlockingIOExecutor.run(qos: .userInitiated) {
                            try? FileManager.default.removeItem(at: destination)
                        }
                        return .failure(FileOpError.from(error, action: "exportGIF"))
                    }
                }
                onProgress?(Double(frameIndex + 1) / Double(frameCount))
            }

            let finalWrittenFrames = writtenFrames
            let finalized: Bool = await BlockingIOExecutor.run(qos: .userInitiated) {
                if bridgedToken.isCancelled || finalWrittenFrames == 0 {
                    try? FileManager.default.removeItem(at: destination)
                    return false
                }
                let ok = CGImageDestinationFinalize(destBox.destination)
                if !ok {
                    try? FileManager.default.removeItem(at: destination)
                }
                return ok
            }

            if bridgedToken.isCancelled || Task.isCancelled {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                    )
                )
            }

            guard finalized else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.finalizeGIFFailed",
                            defaultValue: "Could not finalize animated GIF output."
                        )
                    )
                )
            }

            return .success(())
        }
    }

    // MARK: - Unified Batch Execution

    private struct BatchPlan {
        let standaloneImages: [FileEntry]
        let standalonePDFs: [FileEntry]
        let shouldCombinePDFs: Bool
        let combineSources: [FileEntry]
        let videoEntries: [FileEntry]

        var totalUnits: Int {
            standaloneImages.count + standalonePDFs.count + (shouldCombinePDFs ? 1 : 0) + videoEntries.count
        }
    }

    private static func makeBatchPlan(entries: [FileEntry], options: MediaConversionOptions) -> BatchPlan {
        let localEntries = entries.filter(\.isConvertibleMedia)
        let pdfEntries = localEntries.filter(\.isPDF)
        let videoEntries = localEntries.filter(\.isVideo)
        let allImageEntries = localEntries.filter(\.isImage)

        let shouldCombinePDFs = !pdfEntries.isEmpty && options.pdfMode == .combine
        let combineSources: [FileEntry] =
            shouldCombinePDFs
            ? (options.includeImagesInCombinedPDF ? (pdfEntries + allImageEntries) : pdfEntries)
            : []
        let standaloneImages: [FileEntry] =
            (shouldCombinePDFs && options.includeImagesInCombinedPDF) ? [] : allImageEntries
        let standalonePDFs: [FileEntry] = shouldCombinePDFs ? [] : pdfEntries

        return BatchPlan(
            standaloneImages: standaloneImages,
            standalonePDFs: standalonePDFs,
            shouldCombinePDFs: shouldCombinePDFs,
            combineSources: combineSources,
            videoEntries: videoEntries
        )
    }

    public static func plannedUnitCount(entries: [FileEntry], options: MediaConversionOptions) -> Int {
        makeBatchPlan(entries: entries, options: options).totalUnits
    }

    private struct BatchExecutionState {
        var createdURLs: [URL] = []
        var trashedOriginals: [(original: URL, trashed: URL)] = []
        var failures: [String] = []
        var failureDetails: [MediaConversionFailure] = []
        var completedUnits = 0
        var processedCount = 0
        var wasCancelled = false

        mutating func recordFailure(fileName: String, reason: String) {
            let detail = MediaConversionFailure(fileName: fileName, reason: reason)
            failureDetails.append(detail)
            failures.append(detail.displayText)
        }
    }

    private struct StagedWorkItem: Sendable {
        let index: Int
        let unitID: Int
        let sourceURL: URL
        let targetDirectory: URL
        let fileExtension: String
        let desiredFilename: String
        let failureFileName: String
        let originalsToReplace: [URL]
        let processedCountDelta: Int
        let errorAction: String
    }

    private struct StagedWorkOutcome: Sendable {
        let item: StagedWorkItem
        let stagingURL: URL?
        let result: OpResult?
        let stagingError: FileOpError?
        let wasCancelled: Bool
    }

    private final class BatchProgressTracker: @unchecked Sendable {
        private let lock = NSLock()
        private let totalUnits: Int
        private let cancelToken: ToolOperationCancelToken
        private let onProgress: (@Sendable (ToolOperationProgress) -> Void)?
        private var completedUnits = 0
        private var activeFractions: [Int: Double] = [:]
        private var maxEmittedFraction = 0.0
        private var maxEmittedCompleted = 0

        init(
            totalUnits: Int,
            cancelToken: ToolOperationCancelToken,
            onProgress: (@Sendable (ToolOperationProgress) -> Void)?
        ) {
            self.totalUnits = max(1, totalUnits)
            self.cancelToken = cancelToken
            self.onProgress = onProgress
        }

        func reportUnitFraction(unitID: Int, fraction: Double) {
            guard let onProgress, !cancelToken.isCancelled else { return }
            let clamped = max(0.0, min(1.0, fraction))
            lock.lock()
            defer { lock.unlock() }
            guard !cancelToken.isCancelled else { return }
            let previous = activeFractions[unitID] ?? 0.0
            activeFractions[unitID] = max(previous, clamped)
            let snapshot = makeMonotonicSnapshotLocked()
            onProgress(snapshot)
        }

        func markUnitCompleted(unitID: Int) {
            guard let onProgress else { return }
            lock.lock()
            defer { lock.unlock() }
            activeFractions.removeValue(forKey: unitID)
            completedUnits = min(totalUnits, completedUnits + 1)
            let snapshot = makeMonotonicSnapshotLocked()
            onProgress(snapshot)
        }

        func clearActiveUnit(unitID: Int) {
            lock.lock()
            activeFractions.removeValue(forKey: unitID)
            lock.unlock()
        }

        private func makeMonotonicSnapshotLocked() -> ToolOperationProgress {
            let activeSum = activeFractions.values.reduce(0.0, +)
            let rawFraction = min(1.0, max(0.0, (Double(completedUnits) + activeSum) / Double(totalUnits)))
            let emittedFraction = max(maxEmittedFraction, rawFraction)
            maxEmittedFraction = emittedFraction
            let emittedCompleted = max(maxEmittedCompleted, completedUnits)
            maxEmittedCompleted = emittedCompleted
            return ToolOperationProgress(
                fraction: emittedFraction,
                completed: Int64(emittedCompleted),
                total: Int64(totalUnits),
                message: "\(emittedCompleted) / \(totalUnits)"
            )
        }
    }

    private static func isCancelled(_ cancelToken: ToolOperationCancelToken?) -> Bool {
        cancelToken?.isCancelled == true || Task.isCancelled
    }

    private static func imageWorkerLimit() -> Int {
        max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4))
    }

    private static func pdfWorkerLimit() -> Int {
        min(max(1, ProcessInfo.processInfo.activeProcessorCount / 2), 2)
    }

    private static func executeStagedWorker(
        item: StagedWorkItem,
        cancelToken: ToolOperationCancelToken,
        onItemProgress: @escaping @Sendable (Double) -> Void,
        convert: @escaping @Sendable (StagedWorkItem, URL, @escaping @Sendable (Double) -> Void) -> OpResult
    ) async -> StagedWorkOutcome {
        await BlockingIOExecutor.run(qos: .userInitiated) {
            if cancelToken.isCancelled {
                return StagedWorkOutcome(
                    item: item,
                    stagingURL: nil,
                    result: nil,
                    stagingError: nil,
                    wasCancelled: true
                )
            }

            let stagingURL: URL
            do {
                stagingURL = try Self.makeStagingURL(in: item.targetDirectory, fileExtension: item.fileExtension)
            } catch {
                return StagedWorkOutcome(
                    item: item,
                    stagingURL: nil,
                    result: nil,
                    stagingError: FileOpError.from(error, action: item.errorAction),
                    wasCancelled: false
                )
            }

            if cancelToken.isCancelled {
                try? FileManager.default.removeItem(at: stagingURL)
                return StagedWorkOutcome(
                    item: item,
                    stagingURL: nil,
                    result: nil,
                    stagingError: nil,
                    wasCancelled: true
                )
            }

            let result = convert(item, stagingURL, onItemProgress)
            if cancelToken.isCancelled {
                try? FileManager.default.removeItem(at: stagingURL)
                return StagedWorkOutcome(
                    item: item,
                    stagingURL: nil,
                    result: nil,
                    stagingError: nil,
                    wasCancelled: true
                )
            }

            return StagedWorkOutcome(
                item: item,
                stagingURL: stagingURL,
                result: result,
                stagingError: nil,
                wasCancelled: false
            )
        }
    }

    private static func runParallelStagedStage(
        items: [StagedWorkItem],
        maxConcurrency: Int,
        state: inout BatchExecutionState,
        destinationMode: ConversionDestinationMode,
        cancelToken: ToolOperationCancelToken,
        progressTracker: BatchProgressTracker,
        convert: @escaping @Sendable (StagedWorkItem, URL, @escaping @Sendable (Double) -> Void) -> OpResult
    ) async {
        guard !items.isEmpty else { return }
        if isCancelled(cancelToken) {
            state.wasCancelled = true
            return
        }

        let workerLimit = max(1, min(maxConcurrency, items.count))
        var stageCreated: [(index: Int, url: URL)] = []
        var stageTrashed: [(index: Int, pairs: [(original: URL, trashed: URL)])] = []
        var stageFailures: [(index: Int, fileName: String, reason: String)] = []

        await withTaskGroup(of: StagedWorkOutcome.self) { group in
            var nextIndex = 0
            var inFlight = 0

            while inFlight < workerLimit && nextIndex < items.count && !isCancelled(cancelToken) {
                let item = items[nextIndex]
                nextIndex += 1
                inFlight += 1
                group.addTask {
                    await Self.executeStagedWorker(
                        item: item,
                        cancelToken: cancelToken,
                        onItemProgress: { fraction in
                            progressTracker.reportUnitFraction(unitID: item.unitID, fraction: fraction)
                        },
                        convert: convert
                    )
                }
            }

            while let outcome = await group.next() {
                inFlight -= 1

                if state.wasCancelled || outcome.wasCancelled || isCancelled(cancelToken) {
                    progressTracker.clearActiveUnit(unitID: outcome.item.unitID)
                    if let stagingURL = outcome.stagingURL {
                        await BlockingIOExecutor.run(qos: .userInitiated) {
                            try? FileManager.default.removeItem(at: stagingURL)
                        }
                    }
                    if !state.wasCancelled {
                        state.wasCancelled = true
                        group.cancelAll()
                    }
                    continue
                }

                switch outcome.result {
                case .success:
                    if let stagingURL = outcome.stagingURL {
                        let finalized = await BlockingIOExecutor.run(qos: .userInitiated) {
                            Self.finalizeStagedOutput(
                                stagingURL: stagingURL,
                                targetDirectory: outcome.item.targetDirectory,
                                desiredFilename: outcome.item.desiredFilename,
                                originalsToReplace: outcome.item.originalsToReplace,
                                mode: destinationMode
                            )
                        }
                        switch finalized {
                        case .success(let finalizedOutput):
                            stageCreated.append((index: outcome.item.index, url: finalizedOutput.created))
                            if !finalizedOutput.trashed.isEmpty {
                                stageTrashed.append((index: outcome.item.index, pairs: finalizedOutput.trashed))
                            }
                            state.processedCount += outcome.item.processedCountDelta
                        case .failure(let err):
                            stageFailures.append(
                                (index: outcome.item.index, fileName: outcome.item.failureFileName, reason: err.message)
                            )
                        }
                    }
                case .failure(let err):
                    if let stagingURL = outcome.stagingURL {
                        await BlockingIOExecutor.run(qos: .userInitiated) {
                            try? FileManager.default.removeItem(at: stagingURL)
                        }
                    }
                    stageFailures.append(
                        (index: outcome.item.index, fileName: outcome.item.failureFileName, reason: err.message)
                    )
                case nil:
                    if let stagingError = outcome.stagingError {
                        stageFailures.append(
                            (index: outcome.item.index, fileName: outcome.item.failureFileName, reason: stagingError.message)
                        )
                    }
                }

                state.completedUnits += 1
                progressTracker.markUnitCompleted(unitID: outcome.item.unitID)

                if isCancelled(cancelToken) {
                    state.wasCancelled = true
                    group.cancelAll()
                } else if nextIndex < items.count {
                    let nextItem = items[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        await Self.executeStagedWorker(
                            item: nextItem,
                            cancelToken: cancelToken,
                            onItemProgress: { fraction in
                                progressTracker.reportUnitFraction(unitID: nextItem.unitID, fraction: fraction)
                            },
                            convert: convert
                        )
                    }
                }
            }
        }

        for entry in stageCreated.sorted(by: { $0.index < $1.index }) {
            state.createdURLs.append(entry.url)
        }
        for entry in stageTrashed.sorted(by: { $0.index < $1.index }) {
            state.trashedOriginals.append(contentsOf: entry.pairs)
        }
        for failure in stageFailures.sorted(by: { $0.index < $1.index }) {
            state.recordFailure(fileName: failure.fileName, reason: failure.reason)
        }
    }

    @discardableResult
    private static func runStagedUnit(
        state: inout BatchExecutionState,
        unitID: Int,
        targetDirectory: URL,
        fileExtension: String,
        desiredFilename: String,
        failureFileName: String,
        originalsToReplace: [URL],
        destinationMode: ConversionDestinationMode,
        processedCountDelta: Int = 1,
        errorAction: String,
        cancelToken: ToolOperationCancelToken,
        progressTracker: BatchProgressTracker,
        convert: (URL, @escaping @Sendable (Double) -> Void) async -> OpResult
    ) async -> Bool {
        if isCancelled(cancelToken) {
            state.wasCancelled = true
            return false
        }
        let subUnitProgress: @Sendable (Double) -> Void = { fraction in
            progressTracker.reportUnitFraction(unitID: unitID, fraction: fraction)
        }
        do {
            let stagingURL = try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                try Self.makeStagingURL(in: targetDirectory, fileExtension: fileExtension)
            }
            let result = await convert(stagingURL, subUnitProgress)
            if isCancelled(cancelToken) {
                progressTracker.clearActiveUnit(unitID: unitID)
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
                state.wasCancelled = true
                return false
            }
            switch result {
            case .success:
                let finalized = await BlockingIOExecutor.run(qos: .userInitiated) {
                    Self.finalizeStagedOutput(
                        stagingURL: stagingURL,
                        targetDirectory: targetDirectory,
                        desiredFilename: desiredFilename,
                        originalsToReplace: originalsToReplace,
                        mode: destinationMode
                    )
                }
                switch finalized {
                case .success(let outcome):
                    state.createdURLs.append(outcome.created)
                    state.trashedOriginals.append(contentsOf: outcome.trashed)
                    state.processedCount += processedCountDelta
                case .failure(let err):
                    state.recordFailure(fileName: failureFileName, reason: err.message)
                }
            case .failure(let err):
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
                state.recordFailure(fileName: failureFileName, reason: err.message)
            }
        } catch {
            state.recordFailure(
                fileName: failureFileName,
                reason: FileOpError.from(error, action: errorAction).message
            )
        }
        state.completedUnits += 1
        progressTracker.markUnitCompleted(unitID: unitID)
        return true
    }

    public static func convertBatch(
        entries: [FileEntry],
        options: MediaConversionOptions,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil
    ) async -> MediaConversionBatchResult {
        let plan = makeBatchPlan(entries: entries, options: options)
        let totalUnits = plan.totalUnits
        guard totalUnits > 0 else {
            return MediaConversionBatchResult(
                createdURLs: [],
                trashedOriginals: [],
                processedCount: 0,
                failures: [],
                failureDetails: [],
                wasCancelled: false
            )
        }

        return await withBridgedCancelToken(cancelToken) { bridgedToken in
            var state = BatchExecutionState()
            let progressTracker = BatchProgressTracker(
                totalUnits: totalUnits,
                cancelToken: bridgedToken,
                onProgress: onProgress
            )
            var nextUnitID = 0

            // 1. Standalone Images (bounded parallel pool on BlockingIOExecutor)
            if !state.wasCancelled && !isCancelled(bridgedToken) && !plan.standaloneImages.isEmpty {
                let ext = options.imageFormat.fileExtension
                let imageItems: [StagedWorkItem] = plan.standaloneImages.enumerated().map { index, entry in
                    let unitID = nextUnitID
                    nextUnitID += 1
                    let stem = entry.url.deletingPathExtension().lastPathComponent
                    return StagedWorkItem(
                        index: index,
                        unitID: unitID,
                        sourceURL: entry.url,
                        targetDirectory: targetDirectory(for: entry.url, mode: options.destinationMode),
                        fileExtension: ext,
                        desiredFilename: "\(stem).\(ext)",
                        failureFileName: entry.url.lastPathComponent,
                        originalsToReplace: [entry.url],
                        processedCountDelta: 1,
                        errorAction: "convertImage"
                    )
                }
                await runParallelStagedStage(
                    items: imageItems,
                    maxConcurrency: imageWorkerLimit(),
                    state: &state,
                    destinationMode: options.destinationMode,
                    cancelToken: bridgedToken,
                    progressTracker: progressTracker
                ) { item, stagingURL, _ in
                    ImageToolsService.convertImage(
                        at: item.sourceURL,
                        to: stagingURL,
                        format: options.imageFormat,
                        maxDimension: options.imageMaxDimension,
                        quality: options.imageQuality,
                        stripMetadata: options.stripImageMetadata
                    )
                }
            }

            // 2. Standalone PDFs (Shrink mode, bounded parallel pool on BlockingIOExecutor)
            if !state.wasCancelled && !isCancelled(bridgedToken) && !plan.standalonePDFs.isEmpty {
                let pdfItems: [StagedWorkItem] = plan.standalonePDFs.enumerated().map { index, entry in
                    let unitID = nextUnitID
                    nextUnitID += 1
                    let stem = entry.url.deletingPathExtension().lastPathComponent
                    return StagedWorkItem(
                        index: index,
                        unitID: unitID,
                        sourceURL: entry.url,
                        targetDirectory: targetDirectory(for: entry.url, mode: options.destinationMode),
                        fileExtension: "pdf",
                        desiredFilename: "\(stem).pdf",
                        failureFileName: entry.url.lastPathComponent,
                        originalsToReplace: [entry.url],
                        processedCountDelta: 1,
                        errorAction: "shrinkPDF"
                    )
                }
                await runParallelStagedStage(
                    items: pdfItems,
                    maxConcurrency: pdfWorkerLimit(),
                    state: &state,
                    destinationMode: options.destinationMode,
                    cancelToken: bridgedToken,
                    progressTracker: progressTracker
                ) { item, stagingURL, subUnitProgress in
                    shrinkPDF(
                        at: item.sourceURL,
                        to: stagingURL,
                        preset: options.pdfShrinkPreset,
                        cancelToken: bridgedToken,
                        onProgress: subUnitProgress
                    )
                }
            }

            // 3. Combined PDF (Combine mode, sequential on BlockingIOExecutor)
            if !state.wasCancelled && !isCancelled(bridgedToken), plan.shouldCombinePDFs,
                let firstSource = plan.combineSources.first
            {
                let unitID = nextUnitID
                nextUnitID += 1
                let rawStem = firstSource.url.deletingPathExtension().lastPathComponent
                let baseStem = rawStem.isEmpty ? "Combined" : "\(rawStem) Combined"
                let desiredName = "\(baseStem).pdf"
                let sourceURLs = plan.combineSources.map(\.url)
                let shrinkPreset: PDFShrinkPreset? = options.shrinkCombinedPDF ? options.pdfShrinkPreset : nil
                await runStagedUnit(
                    state: &state,
                    unitID: unitID,
                    targetDirectory: targetDirectory(for: firstSource.url, mode: options.destinationMode),
                    fileExtension: "pdf",
                    desiredFilename: desiredName,
                    failureFileName: desiredName,
                    originalsToReplace: sourceURLs,
                    destinationMode: options.destinationMode,
                    processedCountDelta: 1,
                    errorAction: "combinePDF",
                    cancelToken: bridgedToken,
                    progressTracker: progressTracker
                ) { stagingURL, _ in
                    await BlockingIOExecutor.run(qos: .userInitiated) {
                        QuickActionsService.createPDF(
                            from: sourceURLs,
                            destinationURL: stagingURL,
                            shrinkPreset: shrinkPreset,
                            cancelToken: bridgedToken
                        ).map { _ in () }
                    }
                }
            }

            // 4. Local Videos (sequential; blocking disk & GIF steps on BlockingIOExecutor)
            if !state.wasCancelled && !isCancelled(bridgedToken) {
                for entry in plan.videoEntries {
                    let unitID = nextUnitID
                    nextUnitID += 1
                    let stem = entry.url.deletingPathExtension().lastPathComponent
                    let ext = options.videoPreset.fileExtension
                    let shouldContinue = await runStagedUnit(
                        state: &state,
                        unitID: unitID,
                        targetDirectory: targetDirectory(for: entry.url, mode: options.destinationMode),
                        fileExtension: ext,
                        desiredFilename: "\(stem).\(ext)",
                        failureFileName: entry.url.lastPathComponent,
                        originalsToReplace: [entry.url],
                        destinationMode: options.destinationMode,
                        processedCountDelta: 1,
                        errorAction: "convertVideo",
                        cancelToken: bridgedToken,
                        progressTracker: progressTracker
                    ) { stagingURL, subUnitProgress in
                        await convertVideo(
                            at: entry.url,
                            to: stagingURL,
                            preset: options.videoPreset,
                            gifFrameRate: options.gifFrameRate,
                            gifMaxWidth: options.gifMaxWidth,
                            cancelToken: bridgedToken,
                            onProgress: subUnitProgress
                        )
                    }
                    if !shouldContinue { break }
                }
            }

            return MediaConversionBatchResult(
                createdURLs: state.createdURLs,
                trashedOriginals: state.trashedOriginals,
                processedCount: state.processedCount,
                failures: state.failures,
                failureDetails: state.failureDetails,
                wasCancelled: state.wasCancelled || isCancelled(bridgedToken)
            )
        }
    }
}
