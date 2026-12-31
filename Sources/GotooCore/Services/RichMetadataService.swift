import AVFoundation
import CoreMedia
import Darwin
import Foundation
import PDFKit

/// Kind-specific rich metadata extracted asynchronously for files and app bundles in `PreviewPanelView`.
public struct RichFileMetadata: Sendable, Equatable {
    // Photo (ImageIO)
    public let imageSummary: String?
    public let imageDimensions: String?
    public let cameraModel: String?
    public let lensModel: String?
    public let colorProfile: String?
    public let captureDate: Date?

    // PDF (PDFKit)
    public let pdfPageCount: Int?
    public let pdfTitle: String?
    public let pdfAuthor: String?
    public let pdfCreator: String?

    // Video (AVFoundation)
    public let videoDurationSeconds: Double?
    public let videoWidth: Int?
    public let videoHeight: Int?
    public let videoFrameRate: Double?

    // Text (bounded UTF-8 scan)
    public let textWordCount: Int?
    public let textLineCount: Int?
    public let textCountTruncated: Bool

    // App bundle (.app)
    public let appShortVersion: String?
    public let appBuildVersion: String?

    // Download origin (com.apple.metadata:kMDItemWhereFroms)
    public let whereFrom: String?

    // Extended attributes & Gatekeeper quarantine (local XATTR_NOFOLLOW)
    public let extendedAttributeCount: Int?
    public let quarantineSummary: String?

    public static let empty = RichFileMetadata()

    public init(
        imageSummary: String? = nil,
        imageDimensions: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        colorProfile: String? = nil,
        captureDate: Date? = nil,
        pdfPageCount: Int? = nil,
        pdfTitle: String? = nil,
        pdfAuthor: String? = nil,
        pdfCreator: String? = nil,
        videoDurationSeconds: Double? = nil,
        videoWidth: Int? = nil,
        videoHeight: Int? = nil,
        videoFrameRate: Double? = nil,
        textWordCount: Int? = nil,
        textLineCount: Int? = nil,
        textCountTruncated: Bool = false,
        appShortVersion: String? = nil,
        appBuildVersion: String? = nil,
        whereFrom: String? = nil,
        extendedAttributeCount: Int? = nil,
        quarantineSummary: String? = nil
    ) {
        self.imageSummary = imageSummary
        self.imageDimensions = imageDimensions
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.colorProfile = colorProfile
        self.captureDate = captureDate
        self.pdfPageCount = pdfPageCount
        self.pdfTitle = pdfTitle
        self.pdfAuthor = pdfAuthor
        self.pdfCreator = pdfCreator
        self.videoDurationSeconds = videoDurationSeconds
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.videoFrameRate = videoFrameRate
        self.textWordCount = textWordCount
        self.textLineCount = textLineCount
        self.textCountTruncated = textCountTruncated
        self.appShortVersion = appShortVersion
        self.appBuildVersion = appBuildVersion
        self.whereFrom = whereFrom
        self.extendedAttributeCount = extendedAttributeCount
        self.quarantineSummary = quarantineSummary
    }

    public var isEmpty: Bool {
        imageSummary == nil
            && imageDimensions == nil
            && cameraModel == nil
            && lensModel == nil
            && colorProfile == nil
            && captureDate == nil
            && pdfPageCount == nil
            && pdfTitle == nil
            && pdfAuthor == nil
            && pdfCreator == nil
            && videoDurationSeconds == nil
            && videoWidth == nil
            && videoHeight == nil
            && videoFrameRate == nil
            && textWordCount == nil
            && textLineCount == nil
            && appShortVersion == nil
            && appBuildVersion == nil
            && whereFrom == nil
            && extendedAttributeCount == nil
            && quarantineSummary == nil
    }

    public var formattedCaptureDate: String? {
        guard let captureDate else { return nil }
        return captureDate.formatted(Self.captureDateFormatStyle)
    }

    public var formattedVideoDuration: String? {
        guard let seconds = videoDurationSeconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    public var formattedVideoResolution: String? {
        guard let w = videoWidth, let h = videoHeight, w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    public var formattedVideoFrameRate: String? {
        guard let fps = videoFrameRate, fps.isFinite, fps > 0 else { return nil }
        let rounded = (fps * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.01 {
            return "\(Int(rounded.rounded())) fps"
        }
        return String(format: "%.2f fps", rounded)
    }

    public var formattedAppVersion: String? {
        switch (appShortVersion, appBuildVersion) {
        case (let short?, let build?) where !short.isEmpty && !build.isEmpty && short != build:
            return "\(short) (\(build))"
        case (let short?, _) where !short.isEmpty:
            return short
        case (_, let build?) where !build.isEmpty:
            return build
        default:
            return nil
        }
    }

    public var formattedTextStats: String? {
        guard let words = textWordCount, let lines = textLineCount else { return nil }
        let fmt =
            textCountTruncated
            ? GotooL10n.text("preview.meta.textStats.truncated", defaultValue: "%1$lld+ words · %2$lld+ lines")
            : GotooL10n.text("preview.meta.textStats", defaultValue: "%1$lld words · %2$lld lines")
        return String(format: fmt, Int64(words), Int64(lines))
    }

    public var formattedExtendedAttributeCount: String? {
        guard let count = extendedAttributeCount, count > 0 else { return nil }
        return count == 1 ? "1 attribute" : "\(count) attributes"
    }

    private static let captureDateFormatStyle = Date.VerbatimFormatStyle(
        format:
            "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )
}

/// Pure-Apple-framework service extracting kind-specific metadata for photos, PDFs, videos,
/// text files, app bundles, and download provenance (`com.apple.metadata:kMDItemWhereFroms`).
public enum RichMetadataService: Sendable {
    private static let whereFromXattrName = "com.apple.metadata:kMDItemWhereFroms"
    private static let maxWhereFromBytes = 64 * 1024
    public static let defaultTextScanMaxBytes = 2 * 1024 * 1024

    public static let videoExtensions: Set<String> = [
        "mp4",
        "mov",
        "m4v",
        "mkv",
        "avi",
        "webm",
        "ts",
        "mts",
        "m2ts",
        "flv",
        "wmv",
        "3gp",
    ]

    /// Extracts kind-specific metadata for a local materialized file or package.
    public static func extract(
        for url: URL,
        isDirectory: Bool,
        isPackage: Bool,
        isImage: Bool,
        textScanMaxBytes: Int = defaultTextScanMaxBytes,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async -> RichFileMetadata {
        guard url.isFileURL else { return .empty }
        if isCancelled?() == true || Task.isCancelled { return .empty }

        let whereFrom = extractWhereFrom(for: url)
        if isCancelled?() == true || Task.isCancelled { return .empty }

        let xattrSummary = ExtendedAttributesService.inspectSummary(at: url)
        let xattrCount: Int? = xattrSummary.attributeCount > 0 ? xattrSummary.attributeCount : nil
        let quarantineSummary = xattrSummary.quarantine?.compactSummary
        if isCancelled?() == true || Task.isCancelled { return .empty }

        let ext = url.pathExtension.lowercased()

        // 1. App bundle (.app)
        if ext == "app" && (isPackage || isDirectory) {
            let appVer = extractAppMetadata(for: url)
            return RichFileMetadata(
                appShortVersion: appVer.shortVersion,
                appBuildVersion: appVer.buildVersion,
                whereFrom: whereFrom,
                extendedAttributeCount: xattrCount,
                quarantineSummary: quarantineSummary
            )
        }

        // Plain directories only surface download origin and extended attributes if present
        if isDirectory && !isPackage {
            return RichFileMetadata(
                whereFrom: whereFrom,
                extendedAttributeCount: xattrCount,
                quarantineSummary: quarantineSummary
            )
        }

        // 2. Photo (ImageIO)
        if isImage {
            let imgMeta = ImageToolsService.metadata(for: url)
            return RichFileMetadata(
                imageSummary: imgMeta?.formattedSummary,
                imageDimensions: imgMeta?.dimensionsText,
                cameraModel: imgMeta?.cameraModel,
                lensModel: imgMeta?.lensModel,
                colorProfile: imgMeta?.colorProfile,
                captureDate: imgMeta?.captureDate,
                whereFrom: whereFrom,
                extendedAttributeCount: xattrCount,
                quarantineSummary: quarantineSummary
            )
        }

        // 3. PDF (PDFKit)
        if ext == "pdf" {
            let pdf = extractPDFMetadata(for: url)
            return RichFileMetadata(
                pdfPageCount: pdf.pageCount,
                pdfTitle: pdf.title,
                pdfAuthor: pdf.author,
                pdfCreator: pdf.creator,
                whereFrom: whereFrom,
                extendedAttributeCount: xattrCount,
                quarantineSummary: quarantineSummary
            )
        }

        // 4. Video (AVFoundation)
        if videoExtensions.contains(ext) {
            let video = await extractVideoMetadata(for: url, isCancelled: isCancelled)
            if isCancelled?() == true || Task.isCancelled { return .empty }
            return RichFileMetadata(
                videoDurationSeconds: video.durationSeconds,
                videoWidth: video.width,
                videoHeight: video.height,
                videoFrameRate: video.frameRate,
                whereFrom: whereFrom,
                extendedAttributeCount: xattrCount,
                quarantineSummary: quarantineSummary
            )
        }

        // 5. Text (bounded streaming UTF-8 scan)
        if !isPackage && FileService.isLikelyTextPreview(for: url) {
            if let counts = extractTextCounts(for: url, maxBytes: textScanMaxBytes, isCancelled: isCancelled) {
                return RichFileMetadata(
                    textWordCount: counts.words,
                    textLineCount: counts.lines,
                    textCountTruncated: counts.truncated,
                    whereFrom: whereFrom,
                    extendedAttributeCount: xattrCount,
                    quarantineSummary: quarantineSummary
                )
            }
        }

        return RichFileMetadata(
            whereFrom: whereFrom,
            extendedAttributeCount: xattrCount,
            quarantineSummary: quarantineSummary
        )
    }

    // MARK: - PDF (PDFKit)

    public static func extractPDFMetadata(for url: URL) -> (pageCount: Int?, title: String?, author: String?, creator: String?) {
        guard url.isFileURL, let doc = PDFDocument(url: url) else {
            return (nil, nil, nil, nil)
        }
        let pageCount = doc.pageCount > 0 ? doc.pageCount : nil
        let attrs = doc.documentAttributes
        let title = sanitizedMetadataString(
            (attrs?[PDFDocumentAttribute.titleAttribute] as? String)
                ?? (attrs?[PDFDocumentAttribute.titleAttribute.rawValue] as? String)
        )
        let author = sanitizedMetadataString(
            (attrs?[PDFDocumentAttribute.authorAttribute] as? String)
                ?? (attrs?[PDFDocumentAttribute.authorAttribute.rawValue] as? String)
        )
        let creator = sanitizedMetadataString(
            (attrs?[PDFDocumentAttribute.creatorAttribute] as? String)
                ?? (attrs?[PDFDocumentAttribute.creatorAttribute.rawValue] as? String)
        )
        return (pageCount, title, author, creator)
    }

    // MARK: - Video (AVFoundation)

    public static func extractVideoMetadata(
        for url: URL,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async -> (durationSeconds: Double?, width: Int?, height: Int?, frameRate: Double?) {
        guard url.isFileURL else { return (nil, nil, nil, nil) }
        if isCancelled?() == true || Task.isCancelled { return (nil, nil, nil, nil) }

        let asset = AVURLAsset(url: url)
        var durationSeconds: Double?
        if let duration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 {
                durationSeconds = secs
            }
        }

        if isCancelled?() == true || Task.isCancelled { return (nil, nil, nil, nil) }

        var width: Int?
        var height: Int?
        var frameRate: Double?
        if let tracks = try? await asset.loadTracks(withMediaType: .video), let videoTrack = tracks.first {
            if let naturalSize = try? await videoTrack.load(.naturalSize) {
                let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
                let transformed = naturalSize.applying(transform)
                let w = Int(abs(transformed.width).rounded())
                let h = Int(abs(transformed.height).rounded())
                if w > 0 && h > 0 {
                    width = w
                    height = h
                }
            }
            if isCancelled?() == true || Task.isCancelled { return (nil, nil, nil, nil) }
            if let nominalFPS = try? await videoTrack.load(.nominalFrameRate), nominalFPS.isFinite, nominalFPS > 0 {
                frameRate = Double(nominalFPS)
            }
        }

        return (durationSeconds, width, height, frameRate)
    }

    // MARK: - Text (Bounded Streaming UTF-8 Scan)

    public static func extractTextCounts(
        for url: URL,
        maxBytes: Int = defaultTextScanMaxBytes,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> (words: Int, lines: Int, truncated: Bool)? {
        guard url.isFileURL, maxBytes > 0 else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let chunkSize = 32 * 1024
        var totalBytesRead = 0
        var wordCount = 0
        var newlineCount = 0
        var inWord = false
        var sawAnyByte = false
        var lastByteWasNewline = false
        var truncated = false

        while totalBytesRead < maxBytes {
            if isCancelled?() == true || Task.isCancelled { return nil }
            let remaining = maxBytes - totalBytesRead
            let toRead = min(chunkSize, remaining + 1)
            guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
                break
            }

            let effectiveCount: Int
            if totalBytesRead + chunk.count > maxBytes {
                effectiveCount = remaining
                truncated = true
            } else {
                effectiveCount = chunk.count
            }

            for idx in 0..<effectiveCount {
                let byte = chunk[chunk.index(chunk.startIndex, offsetBy: idx)]
                if byte == 0 {
                    // Reject binary payloads containing NUL bytes
                    return nil
                }
                sawAnyByte = true
                if byte == 0x0A {
                    newlineCount += 1
                    lastByteWasNewline = true
                    inWord = false
                } else if byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0B || byte == 0x0C {
                    lastByteWasNewline = false
                    inWord = false
                } else {
                    lastByteWasNewline = false
                    if !inWord {
                        wordCount += 1
                        inWord = true
                    }
                }
            }

            totalBytesRead += effectiveCount
            if truncated {
                break
            }
        }

        let lineCount: Int
        if !sawAnyByte {
            lineCount = 0
        } else {
            lineCount = lastByteWasNewline ? newlineCount : (newlineCount + 1)
        }
        return (words: wordCount, lines: lineCount, truncated: truncated)
    }

    // MARK: - App Bundle (.app)

    public static func extractAppMetadata(for url: URL) -> (shortVersion: String?, buildVersion: String?) {
        guard url.isFileURL else { return (nil, nil) }
        let infoPlistURL = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        if let data = try? Data(contentsOf: infoPlistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        {
            let shortVer = sanitizedMetadataString(plist["CFBundleShortVersionString"] as? String)
            let buildVer = sanitizedMetadataString(plist["CFBundleVersion"] as? String)
            if shortVer != nil || buildVer != nil {
                return (shortVer, buildVer)
            }
        }
        if let info = Bundle(url: url)?.infoDictionary {
            let shortVer = sanitizedMetadataString(info["CFBundleShortVersionString"] as? String)
            let buildVer = sanitizedMetadataString(info["CFBundleVersion"] as? String)
            return (shortVer, buildVer)
        }
        return (nil, nil)
    }

    // MARK: - Download Origin (kMDItemWhereFroms)

    public static func extractWhereFrom(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let path = url.path
        let size = path.withCString { cPath in
            Darwin.getxattr(cPath, whereFromXattrName, nil, 0, 0, 0)
        }
        guard size > 0, size <= maxWhereFromBytes else { return nil }

        var buffer = Data(count: size)
        let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
            guard let baseAddress = rawBuf.baseAddress else { return -1 }
            return path.withCString { cPath in
                Darwin.getxattr(cPath, whereFromXattrName, baseAddress, size, 0, 0)
            }
        }
        guard bytesRead > 0 else { return nil }
        return parseWhereFromPlist(buffer.prefix(bytesRead))
    }

    /// Parses and sanitizes a `kMDItemWhereFroms` property list payload into a clean source domain or URL string.
    public static func parseWhereFromPlist(_ data: Data) -> String? {
        guard !data.isEmpty,
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        else {
            return nil
        }

        let candidates: [String]
        if let array = plist as? [String] {
            candidates = array
        } else if let single = plist as? String {
            candidates = [single]
        } else {
            return nil
        }

        for raw in candidates {
            if let sanitized = sanitizeWhereFromEntry(raw) {
                return sanitized
            }
        }
        return nil
    }

    private static func sanitizeWhereFromEntry(_ raw: String) -> String? {
        guard let cleaned = sanitizedMetadataString(raw) else { return nil }
        if let parsed = URL(string: cleaned), let scheme = parsed.scheme?.lowercased(),
            scheme == "http" || scheme == "https" || scheme == "ftp" || scheme == "sftp"
        {
            if let host = parsed.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
                return host
            }
            return nil
        }
        // Fallback: strip query/fragment if it looks like a URL without standard scheme
        if let qIdx = cleaned.firstIndex(of: "?") {
            let prefix = String(cleaned[..<qIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            return prefix.isEmpty ? nil : String(prefix.prefix(120))
        }
        return String(cleaned.prefix(120))
    }

    private static func sanitizedMetadataString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let filtered = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        }
        let trimmed = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
