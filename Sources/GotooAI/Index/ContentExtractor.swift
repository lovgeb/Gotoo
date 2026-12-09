import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

public struct ExtractedContent: Sendable {
    public let kind: String
    public let text: String
    public let ocrText: String?
    public let finderComment: String
    public let tagNames: [String]
    public let visualPrintData: Data?
    public let pixelWidth: Int
    public let pixelHeight: Int
}

/// 零第三方依赖多模态内容抽取器（纯 Swift + PDFKit + Vision OCR/FeaturePrint + ImageIO + xattr）。
public enum ContentExtractor {

    private static let finderCommentAttr = "com.apple.metadata:kMDItemFinderComment"
    private static let codeExtensions: Set<String> = [
        "swift", "rs", "go", "py", "js", "ts", "tsx", "jsx", "c", "cc", "cpp", "h", "hpp",
        "m", "mm", "java", "kt", "rb", "php", "sh", "zsh", "bash", "sql", "json", "yaml",
        "yml", "toml", "xml", "html", "css", "scss"
    ]
    private static let docExtensions: Set<String> = [
        "txt", "md", "markdown", "rtf", "csv", "log", "tex", "org", "docx", "pages"
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso"
    ]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm"]
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "gif", "bmp"
    ]

    public static func classifyKind(for url: URL, isDirectory: Bool = false) -> String {
        if isDirectory { return "folder" }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return "pdf" }
        if imageExtensions.contains(ext) { return "image" }
        if codeExtensions.contains(ext) { return "code" }
        if docExtensions.contains(ext) { return "doc" }
        if archiveExtensions.contains(ext) { return "archive" }
        if audioExtensions.contains(ext) { return "audio" }
        if videoExtensions.contains(ext) { return "video" }
        if let ut = UTType(filenameExtension: ext) {
            if ut.conforms(to: .image) { return "image" }
            if ut.conforms(to: .sourceCode) { return "code" }
            if ut.conforms(to: .text) { return "doc" }
            if ut.conforms(to: .audio) { return "audio" }
            if ut.conforms(to: .movie) { return "video" }
        }
        return "other"
    }

    public static func extract(url: URL, includeVision: Bool = true) -> ExtractedContent {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let kind = classifyKind(for: url, isDirectory: isDir)
        let comment = readFinderComment(for: url)
        let tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []

        if isDir {
            return ExtractedContent(
                kind: "folder", text: "", ocrText: nil, finderComment: comment,
                tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
            )
        }

        switch kind {
        case "code", "doc":
            let snippet = readLimitedUTF8(url: url, maxBytes: 48 * 1024)
            return ExtractedContent(
                kind: kind, text: snippet, ocrText: nil, finderComment: comment,
                tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
            )

        case "pdf":
            return extractPDF(url: url, comment: comment, tags: tags, allowOCR: includeVision)

        case "image":
            return extractImage(url: url, comment: comment, tags: tags, runVision: includeVision)

        default:
            return ExtractedContent(
                kind: kind, text: "", ocrText: nil, finderComment: comment,
                tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
            )
        }
    }

    public static func readLimitedUTF8(url: URL, maxBytes: Int = 48 * 1024) -> String {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? fh.close() }
        guard let rawData = try? fh.read(upToCount: maxBytes), !rawData.isEmpty else { return "" }

        // 先检测 UTF-16 BOM（UTF-16 含 0x00 字节，不能先做 NUL 过滤）
        if rawData.count >= 2 {
            let b0 = rawData[rawData.startIndex]
            let b1 = rawData[rawData.startIndex + 1]
            if (b0 == 0xFE && b1 == 0xFF) || (b0 == 0xFF && b1 == 0xFE) {
                let evenCount = rawData.count - (rawData.count % 2)
                if let s = String(data: rawData.prefix(evenCount), encoding: .utf16) {
                    return s
                }
            }
        }

        if rawData.contains(0) { return "" }

        // 裁剪尾部被截断的不完整 UTF-8 多字节序列（最多 3 字节）
        let trimmed = rawData
        for drop in 0..<min(4, trimmed.count) {
            let candidate = drop == 0 ? trimmed : trimmed.dropLast(drop)
            if let str = String(data: candidate, encoding: .utf8) {
                return str
            }
        }
        return String(decoding: trimmed, as: UTF8.self)
    }

    private static func extractPDF(url: URL, comment: String, tags: [String], allowOCR: Bool) -> ExtractedContent {
        guard let doc = PDFDocument(url: url) else {
            return ExtractedContent(
                kind: "pdf", text: "", ocrText: nil, finderComment: comment,
                tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
            )
        }
        var chunks: [String] = []
        var totalLen = 0
        let pageLimit = min(doc.pageCount, 12)
        for idx in 0..<pageLimit {
            if let pageText = doc.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pageText.isEmpty {
                chunks.append(pageText)
                totalLen += pageText.count
                if totalLen >= 48_000 { break }
            }
        }
        var text = chunks.joined(separator: "\n")
        var ocrText: String? = nil

        if text.count < 24 && allowOCR && doc.pageCount > 0 {
            var ocrChunks: [String] = []
            for idx in 0..<min(doc.pageCount, 3) {
                autoreleasepool {
                    guard let page = doc.page(at: idx) else { return }
                    let mediaBox = page.bounds(for: .mediaBox)
                    guard mediaBox.width > 1, mediaBox.height > 1 else { return }
                    let scale = min(2.0, min(1200.0 / mediaBox.width, 1600.0 / mediaBox.height))
                    let w = max(64, Int((mediaBox.width * scale).rounded()))
                    let h = max(64, Int((mediaBox.height * scale).rounded()))
                    if let ctx = CGContext(
                        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) {
                        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                        ctx.scaleBy(x: scale, y: scale)
                        ctx.translateBy(x: -mediaBox.origin.x, y: -mediaBox.origin.y)
                        page.draw(with: .mediaBox, to: ctx)
                        if let cg = ctx.makeImage() {
                            let pageOCR = recognizeText(in: cg)
                            if !pageOCR.isEmpty { ocrChunks.append(pageOCR) }
                        }
                    }
                }
            }
            if !ocrChunks.isEmpty {
                let mergedOCR = ocrChunks.joined(separator: "\n")
                ocrText = mergedOCR
                text = mergedOCR
            }
        }

        return ExtractedContent(
            kind: "pdf", text: String(text.prefix(48_000)), ocrText: ocrText,
            finderComment: comment, tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
        )
    }

    private static func extractImage(url: URL, comment: String, tags: [String], runVision: Bool) -> ExtractedContent {
        autoreleasepool {
            var pw = 0
            var ph = 0
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else {
                return ExtractedContent(
                    kind: "image", text: "", ocrText: nil, finderComment: comment,
                    tagNames: tags, visualPrintData: nil, pixelWidth: 0, pixelHeight: 0
                )
            }
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                (pw, ph) = (orient >= 5 && orient <= 8) ? (rawH, rawW) : (rawW, rawH)
            }

            guard runVision else {
                return ExtractedContent(
                    kind: "image", text: "", ocrText: nil, finderComment: comment,
                    tagNames: tags, visualPrintData: nil, pixelWidth: pw, pixelHeight: ph
                )
            }

            guard let cg = loadBoundedCGImage(from: src, maxPixelSize: 1280) else {
                return ExtractedContent(
                    kind: "image", text: "", ocrText: nil, finderComment: comment,
                    tagNames: tags, visualPrintData: nil, pixelWidth: pw, pixelHeight: ph
                )
            }

            let ocr = recognizeText(in: cg)
            let printData = featurePrintData(for: cg)

            return ExtractedContent(
                kind: "image", text: ocr, ocrText: ocr.isEmpty ? nil : ocr,
                finderComment: comment, tagNames: tags, visualPrintData: printData,
                pixelWidth: pw > 0 ? pw : cg.width, pixelHeight: ph > 0 ? ph : cg.height
            )
        }
    }

    /// 轻量视觉指纹提取（不执行耗时 OCR，专为去重工作室优化）。
    public static func extractVisualFeaturePrintOnly(url: URL) -> (printData: Data, pixelWidth: Int, pixelHeight: Int)? {
        autoreleasepool {
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else { return nil }
            var pw = 0
            var ph = 0
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                (pw, ph) = (orient >= 5 && orient <= 8) ? (rawH, rawW) : (rawW, rawH)
            }
            guard let cg = loadBoundedCGImage(from: src, maxPixelSize: 1024),
                  let data = featurePrintData(for: cg) else {
                return nil
            }
            return (data, pw > 0 ? pw : cg.width, ph > 0 ? ph : cg.height)
        }
    }

    private static func loadBoundedCGImage(from src: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return thumb
        }
        let fallbackOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, fallbackOpts as CFDictionary)
    }

    public static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return strings.joined(separator: "\n")
        } catch {
            return ""
        }
    }

    public static func featurePrintData(for cgImage: CGImage) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else { return nil }
            return try NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
        } catch {
            return nil
        }
    }

    public static func unarchiveFeaturePrint(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    public static func visualDistance(_ obsA: VNFeaturePrintObservation, _ obsB: VNFeaturePrintObservation) -> Float? {
        var dist: Float = .greatestFiniteMagnitude
        do {
            try obsA.computeDistance(&dist, to: obsB)
            return dist
        } catch {
            return nil
        }
    }

    public static func visualDistance(printDataA: Data, printDataB: Data) -> Float? {
        guard let obsA = unarchiveFeaturePrint(printDataA),
              let obsB = unarchiveFeaturePrint(printDataB) else {
            return nil
        }
        return visualDistance(obsA, obsB)
    }

    public static func readFinderComment(for url: URL) -> String {
        let len = getxattr(url.path, finderCommentAttr, nil, 0, 0, 0)
        guard len > 0 else { return "" }
        var buf = Data(count: len)
        let readLen = buf.withUnsafeMutableBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return getxattr(url.path, finderCommentAttr, base, len, 0, 0)
        }
        guard readLen > 0,
              let plist = try? PropertyListSerialization.propertyList(from: buf.prefix(readLen), options: [], format: nil),
              let str = plist as? String else {
            return ""
        }
        return str
    }
}
