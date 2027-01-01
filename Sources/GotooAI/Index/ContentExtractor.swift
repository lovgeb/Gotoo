import CoreGraphics
import CoreML
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import os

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

/// 共享有界池外抽取执行器：
/// 使用独立 Foundation `OperationQueue`（`.utility` QoS，最大并发 2）执行同步 Vision / ImageIO / PDFKit 抽取，
/// 避免阻塞 Swift 协同线程池或占用 `SemanticIndexStore` actor 锁。
internal final class BoundedExtractionExecutor: Sendable {
    private struct Stats: Sendable {
        var activeCount = 0
        var peakCount = 0
        var completedCount = 0
    }

    static let shared = BoundedExtractionExecutor(maxConcurrentOperations: ContentExtractor.maxConcurrentExtractions)

    let maxConcurrentOperations: Int
    private let queue: OperationQueue
    private let stats = OSAllocatedUnfairLock(initialState: Stats())

    init(maxConcurrentOperations: Int) {
        let limit = max(1, maxConcurrentOperations)
        self.maxConcurrentOperations = limit
        let q = OperationQueue()
        q.name = "com.gotoo.ai.extraction"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = limit
        self.queue = q
    }

    private final class OperationState<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, Never>?
            var started = false
            var cancelled = false
            var completed = false
            weak var operation: BlockOperation?
        }

        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        func enqueue(
            continuation: CheckedContinuation<T, Never>,
            operation: BlockOperation,
            onCancel: () -> T
        ) -> Bool {
            let shouldCancelImmediately = state.withLockUnchecked { state -> Bool in
                if state.completed || state.cancelled {
                    state.completed = true
                    return true
                }
                state.continuation = continuation
                state.operation = operation
                return false
            }
            if shouldCancelImmediately {
                continuation.resume(returning: onCancel())
                return false
            }
            return true
        }

        func tryBeginExecution() -> Bool {
            state.withLockUnchecked { state in
                if state.completed || state.cancelled {
                    return false
                }
                state.started = true
                return true
            }
        }

        func finish(with value: T) {
            let cont = state.withLockUnchecked { state -> CheckedContinuation<T, Never>? in
                if state.completed {
                    return nil
                }
                state.completed = true
                let pending = state.continuation
                state.continuation = nil
                return pending
            }
            cont?.resume(returning: value)
        }

        func cancel(onCancel: () -> T) {
            let (op, cont) = state.withLockUnchecked { state -> (BlockOperation?, CheckedContinuation<T, Never>?) in
                state.cancelled = true
                let op = state.operation
                let cont: CheckedContinuation<T, Never>?
                if state.completed || state.started {
                    cont = nil
                } else {
                    state.completed = true
                    cont = state.continuation
                    state.continuation = nil
                }
                return (op, cont)
            }
            op?.cancel()
            if let cont {
                cont.resume(returning: onCancel())
            }
        }
    }

    func run<T: Sendable>(
        onCancel: @escaping @Sendable () -> T,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        if Task.isCancelled {
            return onCancel()
        }

        let state = OperationState<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let op = BlockOperation()
                op.addExecutionBlock { [weak self] in
                    guard state.tryBeginExecution() else { return }
                    self?.recordStart()
                    defer { self?.recordEnd() }
                    let value = work()
                    state.finish(with: value)
                }
                if state.enqueue(continuation: continuation, operation: op, onCancel: onCancel) {
                    self.queue.addOperation(op)
                }
            }
        } onCancel: {
            state.cancel(onCancel: onCancel)
        }
    }

    private func recordStart() {
        stats.withLock { state in
            state.activeCount += 1
            if state.activeCount > state.peakCount {
                state.peakCount = state.activeCount
            }
        }
    }

    private func recordEnd() {
        stats.withLock { state in
            state.activeCount = max(0, state.activeCount - 1)
            state.completedCount += 1
        }
    }

    func activeOperationsCount() -> Int {
        stats.withLock { $0.activeCount }
    }

    func peakConcurrentOperationsCount() -> Int {
        stats.withLock { $0.peakCount }
    }

    func totalCompletedOperationsCount() -> Int {
        stats.withLock { $0.completedCount }
    }
}

/// 零第三方依赖多模态内容抽取器（纯 Swift + PDFKit + Vision OCR/FeaturePrint + ImageIO + xattr）。
public enum ContentExtractor {

    public static let maxConcurrentExtractions = 2

    private struct VisualPrintPayload: Sendable {
        let printData: Data
        let pixelWidth: Int
        let pixelHeight: Int
    }

    internal static func runOffPool<T: Sendable>(
        onCancel: @escaping @Sendable () -> T,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await BoundedExtractionExecutor.shared.run(onCancel: onCancel, work)
    }

    internal static func activeExtractionsForTesting() -> Int {
        BoundedExtractionExecutor.shared.activeOperationsCount()
    }

    internal static func peakConcurrentExtractionsForTesting() -> Int {
        BoundedExtractionExecutor.shared.peakConcurrentOperationsCount()
    }

    internal static func totalCompletedExtractionsForTesting() -> Int {
        BoundedExtractionExecutor.shared.totalCompletedOperationsCount()
    }

    public static func extractAsync(url: URL, includeVision: Bool = true) async -> ExtractedContent {
        await runOffPool(
            onCancel: {
                ExtractedContent(
                    kind: classifyKind(for: url),
                    text: "",
                    ocrText: nil,
                    finderComment: "",
                    tagNames: [],
                    visualPrintData: nil,
                    pixelWidth: 0,
                    pixelHeight: 0
                )
            },
            {
                extract(url: url, includeVision: includeVision)
            }
        )
    }

    public static func extractVisualFeaturePrintOnlyAsync(
        url: URL
    ) async -> (printData: Data, pixelWidth: Int, pixelHeight: Int)? {
        let payload: VisualPrintPayload? = await runOffPool(onCancel: { nil }) {
            guard let res = extractVisualFeaturePrintOnly(url: url) else { return nil }
            return VisualPrintPayload(
                printData: res.printData,
                pixelWidth: res.pixelWidth,
                pixelHeight: res.pixelHeight
            )
        }
        guard let payload else { return nil }
        return (payload.printData, payload.pixelWidth, payload.pixelHeight)
    }

    private static let finderCommentAttr = "com.apple.metadata:kMDItemFinderComment"
    private static let codeExtensions: Set<String> = [
        "swift", "rs", "go", "py", "js", "ts", "tsx", "jsx", "c", "cc", "cpp", "h", "hpp",
        "m", "mm", "java", "kt", "rb", "php", "sh", "zsh", "bash", "sql", "json", "yaml",
        "yml", "toml", "xml", "html", "css", "scss",
    ]
    private static let docExtensions: Set<String> = [
        "txt", "md", "markdown", "rtf", "csv", "log", "tex", "org", "docx", "pages",
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso",
    ]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm"]
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "gif", "bmp",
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
                !pageText.isEmpty
            {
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

    /// Direct Vision feature-print observation extraction without archiving or OCR.
    public static func extractVisualFeaturePrintObservation(
        url: URL
    ) -> (observation: VNFeaturePrintObservation, pixelWidth: Int, pixelHeight: Int)? {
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
                let observation = featurePrintObservation(for: cg)
            else {
                return nil
            }
            return (observation, pw > 0 ? pw : cg.width, ph > 0 ? ph : cg.height)
        }
    }

    /// 轻量视觉指纹提取（不执行耗时 OCR，专为去重工作室优化）。
    public static func extractVisualFeaturePrintOnly(url: URL) -> (printData: Data, pixelWidth: Int, pixelHeight: Int)? {
        autoreleasepool {
            guard let extracted = extractVisualFeaturePrintObservation(url: url),
                let data = try? NSKeyedArchiver.archivedData(
                    withRootObject: extracted.observation,
                    requiringSecureCoding: true
                )
            else {
                return nil
            }
            return (data, extracted.pixelWidth, extracted.pixelHeight)
        }
    }

    private static func loadBoundedCGImage(from src: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return thumb
        }
        let fallbackOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, fallbackOpts as CFDictionary)
    }

    private static let isRunningInVirtualMachine: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value != 0
    }()

    private static let primaryRecognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

    private static func configureCPUComputeDevice(on request: VNRequest) {
        if let stageDevices = try? request.supportedComputeStageDevices {
            for (stage, devices) in stageDevices {
                if let cpu = devices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
    }

    private static func performTextRecognition(
        in cgImage: CGImage,
        level: VNRequestTextRecognitionLevel,
        usesLanguageCorrection: Bool,
        languages: [String],
        forceCPU: Bool
    ) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = usesLanguageCorrection
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let filtered = languages.filter { supported.contains($0) }
        if !filtered.isEmpty {
            request.recognitionLanguages = filtered
        }
        if forceCPU {
            configureCPUComputeDevice(on: request)
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return strings.joined(separator: "\n")
    }

    public static func recognizeText(in cgImage: CGImage) -> String {
        if !isRunningInVirtualMachine {
            if let text = try? performTextRecognition(
                in: cgImage,
                level: .accurate,
                usesLanguageCorrection: true,
                languages: primaryRecognitionLanguages,
                forceCPU: false
            ) {
                return text
            }
        }
        if let cpuAccurate = try? performTextRecognition(
            in: cgImage,
            level: .accurate,
            usesLanguageCorrection: true,
            languages: primaryRecognitionLanguages,
            forceCPU: true
        ), !cpuAccurate.isEmpty {
            return cpuAccurate
        }
        return
            (try? performTextRecognition(
                in: cgImage,
                level: .fast,
                usesLanguageCorrection: false,
                languages: primaryRecognitionLanguages,
                forceCPU: true
            )) ?? ""
    }

    private static func performFeaturePrintObservation(
        for cgImage: CGImage,
        forceCPU: Bool
    ) throws -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        if forceCPU {
            configureCPUComputeDevice(on: request)
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return request.results?.first
    }

    public static func featurePrintObservation(for cgImage: CGImage) -> VNFeaturePrintObservation? {
        if !isRunningInVirtualMachine {
            do {
                return try performFeaturePrintObservation(for: cgImage, forceCPU: false)
            } catch {
                // Fall back to CPU compute device below.
            }
        }
        return try? performFeaturePrintObservation(for: cgImage, forceCPU: true)
    }

    public static func featurePrintData(for cgImage: CGImage) -> Data? {
        guard let obs = featurePrintObservation(for: cgImage) else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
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
            let obsB = unarchiveFeaturePrint(printDataB)
        else {
            return nil
        }
        return visualDistance(obsA, obsB)
    }

    public static func readFinderComment(for url: URL) -> String {
        guard let data = POSIXExtendedAttributes.read(named: finderCommentAttr, atPath: url.path, options: 0),
            !data.isEmpty,
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let str = plist as? String
        else {
            return ""
        }
        return str
    }
}
