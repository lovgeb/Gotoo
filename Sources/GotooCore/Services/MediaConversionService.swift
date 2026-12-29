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
    ) -> Result<(created: URL, trashed: [(original: URL, trashed: URL)]), FileOpError> {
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
                return .success((created: finalURL, trashed: []))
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
                return .success((created: finalURL, trashed: trashedPairs))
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
        if cancelToken?.isCancelled == true || Task.isCancelled {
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
                cancelToken: cancelToken,
                onProgress: onProgress
            )
        }

        guard let outputFileType = preset.outputFileType else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("convert.error.unsupportedVideoPreset", defaultValue: "Unsupported video export preset.")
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

        try? FileManager.default.removeItem(at: destination)
        session.outputURL = destination
        session.outputFileType = outputFileType
        session.shouldOptimizeForNetworkUse = true

        let box = ExportSessionBox(session)
        let watcher = Task {
            while !Task.isCancelled {
                if cancelToken?.isCancelled == true {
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
            try? FileManager.default.removeItem(at: destination)
            return .failure(
                FileOpError(
                    message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                )
            )
        default:
            try? FileManager.default.removeItem(at: destination)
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

    public static func exportAnimatedGIF(
        at source: URL,
        to destination: URL,
        frameRate: Double = 10,
        maxWidth: Int = 640,
        cancelToken: ToolOperationCancelToken? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async -> OpResult {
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

        try? FileManager.default.removeItem(at: destination)
        guard
            let imageDest = CGImageDestinationCreateWithURL(
                destination as CFURL,
                UTType.gif.identifier as CFString,
                frameCount,
                nil
            )
        else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "convert.error.createGIFDestinationFailed",
                        defaultValue: "Could not create GIF output file."
                    )
                )
            )
        }

        let gifFileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(imageDest, gifFileProps as CFDictionary)

        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay,
                kCGImagePropertyGIFDelayTime: frameDelay,
            ]
        ]

        var writtenFrames = 0
        for frameIndex in 0..<frameCount {
            if cancelToken?.isCancelled == true || Task.isCancelled {
                try? FileManager.default.removeItem(at: destination)
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("convert.error.cancelled", defaultValue: "Conversion was cancelled.")
                    )
                )
            }
            let sampleTime = CMTime(seconds: Double(frameIndex) * frameDelay, preferredTimescale: 600)
            do {
                let (cgImage, _) = try await generator.image(at: sampleTime)
                CGImageDestinationAddImage(imageDest, cgImage, frameProps as CFDictionary)
                writtenFrames += 1
            } catch {
                if writtenFrames == 0 && frameIndex == frameCount - 1 {
                    try? FileManager.default.removeItem(at: destination)
                    return .failure(FileOpError.from(error, action: "exportGIF"))
                }
            }
            onProgress?(Double(frameIndex + 1) / Double(frameCount))
        }

        guard writtenFrames > 0, CGImageDestinationFinalize(imageDest) else {
            try? FileManager.default.removeItem(at: destination)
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

        var createdURLs: [URL] = []
        var trashedOriginals: [(original: URL, trashed: URL)] = []
        var failures: [String] = []
        var failureDetails: [MediaConversionFailure] = []
        var completedUnits = 0
        var processedCount = 0
        var wasCancelled = false

        func recordFailure(fileName: String, reason: String) {
            let detail = MediaConversionFailure(fileName: fileName, reason: reason)
            failureDetails.append(detail)
            failures.append(detail.displayText)
        }

        func emitUnitProgress(unitFraction: Double = 0.0) {
            let overall = (Double(completedUnits) + max(0.0, min(1.0, unitFraction))) / Double(totalUnits)
            let msg = "\(min(completedUnits + (unitFraction >= 1.0 ? 1 : 0), totalUnits)) / \(totalUnits)"
            onProgress?(
                ToolOperationProgress(
                    fraction: overall,
                    completed: Int64(completedUnits),
                    total: Int64(totalUnits),
                    message: msg
                )
            )
        }

        func isCancelledNow() -> Bool {
            cancelToken?.isCancelled == true || Task.isCancelled
        }

        // 1. Standalone Images
        for entry in plan.standaloneImages {
            if isCancelledNow() {
                wasCancelled = true
                break
            }
            let fileName = entry.url.lastPathComponent
            let targetDir = targetDirectory(for: entry.url, mode: options.destinationMode)
            let stem = entry.url.deletingPathExtension().lastPathComponent
            let desiredName = "\(stem).\(options.imageFormat.fileExtension)"
            do {
                let stagingURL = try makeStagingURL(in: targetDir, fileExtension: options.imageFormat.fileExtension)
                let res = ImageToolsService.convertImage(
                    at: entry.url,
                    to: stagingURL,
                    format: options.imageFormat,
                    maxDimension: options.imageMaxDimension,
                    quality: options.imageQuality,
                    stripMetadata: options.stripImageMetadata
                )
                if isCancelledNow() {
                    try? FileManager.default.removeItem(at: stagingURL)
                    wasCancelled = true
                    break
                }
                switch res {
                case .success:
                    switch finalizeStagedOutput(
                        stagingURL: stagingURL,
                        targetDirectory: targetDir,
                        desiredFilename: desiredName,
                        originalsToReplace: [entry.url],
                        mode: options.destinationMode
                    ) {
                    case .success(let outcome):
                        createdURLs.append(outcome.created)
                        trashedOriginals.append(contentsOf: outcome.trashed)
                        processedCount += 1
                    case .failure(let err):
                        recordFailure(fileName: fileName, reason: err.message)
                    }
                case .failure(let err):
                    try? FileManager.default.removeItem(at: stagingURL)
                    recordFailure(fileName: fileName, reason: err.message)
                }
            } catch {
                recordFailure(fileName: fileName, reason: FileOpError.from(error, action: "convertImage").message)
            }
            completedUnits += 1
            emitUnitProgress(unitFraction: 0.0)
        }

        // 2. Standalone PDFs (Shrink mode)
        if !wasCancelled {
            for entry in plan.standalonePDFs {
                if isCancelledNow() {
                    wasCancelled = true
                    break
                }
                let fileName = entry.url.lastPathComponent
                let targetDir = targetDirectory(for: entry.url, mode: options.destinationMode)
                let stem = entry.url.deletingPathExtension().lastPathComponent
                let desiredName = "\(stem).pdf"
                let baseCompleted = completedUnits
                do {
                    let stagingURL = try makeStagingURL(in: targetDir, fileExtension: "pdf")
                    let res = shrinkPDF(
                        at: entry.url,
                        to: stagingURL,
                        preset: options.pdfShrinkPreset,
                        cancelToken: cancelToken
                    ) { pageFraction in
                        let overall = (Double(baseCompleted) + pageFraction) / Double(totalUnits)
                        onProgress?(
                            ToolOperationProgress(
                                fraction: overall,
                                completed: Int64(baseCompleted),
                                total: Int64(totalUnits),
                                message: "\(baseCompleted) / \(totalUnits)"
                            )
                        )
                    }
                    if isCancelledNow() {
                        try? FileManager.default.removeItem(at: stagingURL)
                        wasCancelled = true
                        break
                    }
                    switch res {
                    case .success:
                        switch finalizeStagedOutput(
                            stagingURL: stagingURL,
                            targetDirectory: targetDir,
                            desiredFilename: desiredName,
                            originalsToReplace: [entry.url],
                            mode: options.destinationMode
                        ) {
                        case .success(let outcome):
                            createdURLs.append(outcome.created)
                            trashedOriginals.append(contentsOf: outcome.trashed)
                            processedCount += 1
                        case .failure(let err):
                            recordFailure(fileName: fileName, reason: err.message)
                        }
                    case .failure(let err):
                        try? FileManager.default.removeItem(at: stagingURL)
                        recordFailure(fileName: fileName, reason: err.message)
                    }
                } catch {
                    recordFailure(fileName: fileName, reason: FileOpError.from(error, action: "shrinkPDF").message)
                }
                completedUnits += 1
                emitUnitProgress(unitFraction: 0.0)
            }
        }

        // 3. Combined PDF (Combine mode)
        if !wasCancelled, plan.shouldCombinePDFs, let firstSource = plan.combineSources.first {
            if isCancelledNow() {
                wasCancelled = true
            } else {
                let targetDir = targetDirectory(for: firstSource.url, mode: options.destinationMode)
                let rawStem = firstSource.url.deletingPathExtension().lastPathComponent
                let baseStem = rawStem.isEmpty ? "Combined" : "\(rawStem) Combined"
                let desiredName = "\(baseStem).pdf"
                let sourceURLs = plan.combineSources.map(\.url)
                do {
                    let stagingURL = try makeStagingURL(in: targetDir, fileExtension: "pdf")
                    let shrinkPreset: PDFShrinkPreset? = options.shrinkCombinedPDF ? options.pdfShrinkPreset : nil
                    let res = QuickActionsService.createPDF(
                        from: sourceURLs,
                        destinationURL: stagingURL,
                        shrinkPreset: shrinkPreset,
                        cancelToken: cancelToken
                    )
                    if isCancelledNow() {
                        try? FileManager.default.removeItem(at: stagingURL)
                        wasCancelled = true
                    } else {
                        switch res {
                        case .success:
                            switch finalizeStagedOutput(
                                stagingURL: stagingURL,
                                targetDirectory: targetDir,
                                desiredFilename: desiredName,
                                originalsToReplace: sourceURLs,
                                mode: options.destinationMode
                            ) {
                            case .success(let outcome):
                                createdURLs.append(outcome.created)
                                trashedOriginals.append(contentsOf: outcome.trashed)
                                processedCount += 1
                            case .failure(let err):
                                recordFailure(fileName: desiredName, reason: err.message)
                            }
                        case .failure(let err):
                            try? FileManager.default.removeItem(at: stagingURL)
                            recordFailure(fileName: desiredName, reason: err.message)
                        }
                    }
                } catch {
                    recordFailure(fileName: desiredName, reason: FileOpError.from(error, action: "combinePDF").message)
                }
                completedUnits += 1
                emitUnitProgress(unitFraction: 0.0)
            }
        }

        // 4. Local Videos
        if !wasCancelled {
            for entry in plan.videoEntries {
                if isCancelledNow() {
                    wasCancelled = true
                    break
                }
                let fileName = entry.url.lastPathComponent
                let targetDir = targetDirectory(for: entry.url, mode: options.destinationMode)
                let stem = entry.url.deletingPathExtension().lastPathComponent
                let ext = options.videoPreset.fileExtension
                let desiredName = "\(stem).\(ext)"
                let baseCompleted = completedUnits
                do {
                    let stagingURL = try makeStagingURL(in: targetDir, fileExtension: ext)
                    let res = await convertVideo(
                        at: entry.url,
                        to: stagingURL,
                        preset: options.videoPreset,
                        gifFrameRate: options.gifFrameRate,
                        gifMaxWidth: options.gifMaxWidth,
                        cancelToken: cancelToken
                    ) { videoFraction in
                        let overall = (Double(baseCompleted) + videoFraction) / Double(totalUnits)
                        onProgress?(
                            ToolOperationProgress(
                                fraction: overall,
                                completed: Int64(baseCompleted),
                                total: Int64(totalUnits),
                                message: "\(baseCompleted) / \(totalUnits)"
                            )
                        )
                    }
                    if isCancelledNow() {
                        try? FileManager.default.removeItem(at: stagingURL)
                        wasCancelled = true
                        break
                    }
                    switch res {
                    case .success:
                        switch finalizeStagedOutput(
                            stagingURL: stagingURL,
                            targetDirectory: targetDir,
                            desiredFilename: desiredName,
                            originalsToReplace: [entry.url],
                            mode: options.destinationMode
                        ) {
                        case .success(let outcome):
                            createdURLs.append(outcome.created)
                            trashedOriginals.append(contentsOf: outcome.trashed)
                            processedCount += 1
                        case .failure(let err):
                            recordFailure(fileName: fileName, reason: err.message)
                        }
                    case .failure(let err):
                        try? FileManager.default.removeItem(at: stagingURL)
                        recordFailure(fileName: fileName, reason: err.message)
                    }
                } catch {
                    recordFailure(fileName: fileName, reason: FileOpError.from(error, action: "convertVideo").message)
                }
                completedUnits += 1
                emitUnitProgress(unitFraction: 0.0)
            }
        }

        return MediaConversionBatchResult(
            createdURLs: createdURLs,
            trashedOriginals: trashedOriginals,
            processedCount: processedCount,
            failures: failures,
            failureDetails: failureDetails,
            wasCancelled: wasCancelled || isCancelledNow()
        )
    }
}
