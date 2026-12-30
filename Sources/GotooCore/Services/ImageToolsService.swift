import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

public enum ImageOutputFormat: String, CaseIterable, Sendable {
    case png = "PNG (.png)"
    case jpeg = "JPEG (.jpg)"
    case heic = "HEIC (.heic)"
    case tiff = "TIFF (.tiff)"
    case bmp = "BMP (.bmp)"

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        case .bmp: return .bmp
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        case .bmp: return "bmp"
        }
    }

    public var supportsQuality: Bool {
        self == .jpeg || self == .heic
    }
}

public enum ImageTransform: String, CaseIterable, Sendable {
    case rotateLeft90
    case rotateRight90
    case flipHorizontal
    case flipVertical

    public var localizedTitle: String {
        switch self {
        case .rotateLeft90: return GotooL10n.text("enum.imageTransform.rotateLeft90", defaultValue: "Rotate Left 90°")
        case .rotateRight90: return GotooL10n.text("enum.imageTransform.rotateRight90", defaultValue: "Rotate Right 90°")
        case .flipHorizontal: return GotooL10n.text("enum.imageTransform.flipHorizontal", defaultValue: "Flip Horizontal")
        case .flipVertical: return GotooL10n.text("enum.imageTransform.flipVertical", defaultValue: "Flip Vertical")
        }
    }
}

public struct ImageMetadata: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let colorModel: String?
    public let dpi: Int?
    public let hasAlpha: Bool
    public let captureDate: Date?
    public let cameraModel: String?
    public let lensModel: String?
    public let colorProfile: String?

    public init(
        width: Int,
        height: Int,
        colorModel: String?,
        dpi: Int?,
        hasAlpha: Bool,
        captureDate: Date? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        colorProfile: String? = nil
    ) {
        self.width = width
        self.height = height
        self.colorModel = colorModel
        self.dpi = dpi
        self.hasAlpha = hasAlpha
        self.captureDate = captureDate
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.colorProfile = colorProfile
    }

    public var dimensionsText: String {
        "\(width) × \(height) px"
    }

    public var formattedSummary: String {
        var parts = [dimensionsText]
        if let colorModel, !colorModel.isEmpty {
            parts.append(colorModel)
        }
        if let dpi, dpi > 0 {
            parts.append("\(dpi) DPI")
        }
        if hasAlpha {
            parts.append("含透明通道")
        }
        return parts.joined(separator: " · ")
    }
}

/// 纯 Swift + ImageIO + CoreGraphics 图像处理服务（元数据读取、格式转换/缩放、无损重编码旋转/翻转）。
public enum ImageToolsService {

    private static let exifDateFormatters = OSAllocatedUnfairLock<[DateFormatter]>(
        uncheckedState: {
            let formats = [
                "yyyy:MM:dd HH:mm:ss",
                "yyyy:MM:dd HH:mm:ss.SSS",
                "yyyy-MM-dd HH:mm:ss",
                "yyyy:MM:dd HH:mm:ssXXXXX",
                "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            ]
            return formats.map { fmt in
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = fmt
                return df
            }
        }())

    /// 解析 EXIF / TIFF 日期字符串（常见格式 `yyyy:MM:dd HH:mm:ss`）。
    public static func parseExifDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("0000:00:00") else { return nil }
        return exifDateFormatters.withLockUnchecked { formatters in
            for formatter in formatters {
                if let parsed = formatter.date(from: trimmed) {
                    return parsed
                }
            }
            return nil
        }
    }

    /// 快速读取图片像素宽高、色彩模型与 EXIF 拍摄元数据（仅解析文件头，自动处理 EXIF 方向 5–8 宽高对调）。
    public static func metadata(for url: URL) -> ImageMetadata? {
        guard url.isFileURL,
            let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let rawW = props[kCGImagePropertyPixelWidth] as? Int,
            let rawH = props[kCGImagePropertyPixelHeight] as? Int,
            rawW > 0, rawH > 0
        else {
            return nil
        }
        let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let (w, h) = (orient >= 5 && orient <= 8) ? (rawH, rawW) : (rawW, rawH)
        let color = props[kCGImagePropertyColorModel] as? String
        let dpiNum = (props[kCGImagePropertyDPIWidth] as? Double) ?? (props[kCGImagePropertyDPIHeight] as? Double)
        let dpi = dpiNum.map { Int($0.rounded()) }
        let alpha = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false

        let exifDict = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiffDict = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let rawDate =
            (exifDict?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exifDict?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiffDict?[kCGImagePropertyTIFFDateTime] as? String)
        let captureDate = rawDate.flatMap { parseExifDate($0) }

        let rawModel = (tiffDict?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMake = (tiffDict?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cameraModel: String?
        if let rawModel, !rawModel.isEmpty {
            cameraModel = rawModel
        } else if let rawMake, !rawMake.isEmpty {
            cameraModel = rawMake
        } else {
            cameraModel = nil
        }

        let rawLens = (exifDict?[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lensModel = (rawLens?.isEmpty == false) ? rawLens : nil

        let rawProfile = (props[kCGImagePropertyProfileName] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let colorProfile = (rawProfile?.isEmpty == false) ? rawProfile : nil

        return ImageMetadata(
            width: w,
            height: h,
            colorModel: color,
            dpi: dpi,
            hasAlpha: alpha,
            captureDate: captureDate,
            cameraModel: cameraModel,
            lensModel: lensModel,
            colorProfile: colorProfile
        )
    }

    /// 格式转换与等比缩放（支持 EXIF 方向修正、保留关键元信息或剥离隐私元数据）。
    public static func convertImage(
        at source: URL,
        to destination: URL,
        format: ImageOutputFormat,
        maxDimension: Int? = nil,
        quality: Double = 0.88,
        stripMetadata: Bool = false
    ) -> OpResult {
        autoreleasepool {
            guard let imgSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
                return .failure(FileOpError(message: "无法读取图像文件：\(source.lastPathComponent)"))
            }

            let sourceProps = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any]
            let cgImage = loadOrientedCGImage(from: imgSource, props: sourceProps, maxDimension: maxDimension)
            guard let image = cgImage else {
                return .failure(FileOpError(message: "解码图像失败：\(source.lastPathComponent)"))
            }

            return writeCGImage(
                image,
                to: destination,
                utTypeIdentifier: format.utType.identifier as CFString,
                quality: quality,
                preservedProps: sourceProps,
                stripMetadata: stripMetadata
            )
        }
    }

    /// 旋转或翻转图像。
    public static func transformImage(
        at source: URL,
        transform: ImageTransform,
        overwrite: Bool = true
    ) -> Result<URL, FileOpError> {
        autoreleasepool {
            guard let imgSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
                return .failure(FileOpError(message: "无法读取图像：\(source.lastPathComponent)"))
            }
            let sourceProps = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any]
            guard let cgImage = loadOrientedCGImage(from: imgSource, props: sourceProps, maxDimension: nil) else {
                return .failure(FileOpError(message: "无法读取图像：\(source.lastPathComponent)"))
            }

            let srcW = cgImage.width
            let srcH = cgImage.height
            let dstW: Int
            let dstH: Int
            switch transform {
            case .rotateLeft90, .rotateRight90:
                dstW = srcH
                dstH = srcW
            case .flipHorizontal, .flipVertical:
                dstW = srcW
                dstH = srcH
            }

            guard dstW > 0, dstH > 0,
                let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                let ctx = CGContext(
                    data: nil,
                    width: dstW,
                    height: dstH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                    ?? CGContext(
                        data: nil,
                        width: dstW,
                        height: dstH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )
            else {
                return .failure(FileOpError(message: "无法创建图像渲染上下文"))
            }

            switch transform {
            case .rotateLeft90:
                ctx.translateBy(x: CGFloat(dstW), y: 0)
                ctx.rotate(by: .pi / 2)
            case .rotateRight90:
                ctx.translateBy(x: 0, y: CGFloat(dstH))
                ctx.rotate(by: -.pi / 2)
            case .flipHorizontal:
                ctx.translateBy(x: CGFloat(dstW), y: 0)
                ctx.scaleBy(x: -1, y: 1)
            case .flipVertical:
                ctx.translateBy(x: 0, y: CGFloat(dstH))
                ctx.scaleBy(x: 1, y: -1)
            }

            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            guard let outputImage = ctx.makeImage() else {
                return .failure(FileOpError(message: "生成变换图像失败"))
            }

            let sourceType = CGImageSourceGetType(imgSource) ?? (UTType.png.identifier as CFString)
            let targetURL: URL
            if overwrite {
                let tempURL = source.deletingLastPathComponent().appendingPathComponent(".gotoo-img-\(UUID().uuidString)")
                if case .failure(let err) = writeCGImage(outputImage, to: tempURL, utTypeIdentifier: sourceType, quality: 0.92, preservedProps: sourceProps) {
                    try? FileManager.default.removeItem(at: tempURL)
                    return .failure(err)
                }
                do {
                    _ = try FileManager.default.replaceItemAt(source, withItemAt: tempURL)
                    targetURL = source
                } catch {
                    try? FileManager.default.removeItem(at: tempURL)
                    return .failure(FileOpError.from(error, action: "处理图片"))
                }
            } else {
                let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension
                let stem = source.deletingPathExtension().lastPathComponent
                let alt = FileService.uniqueTarget(source.deletingLastPathComponent(), "\(stem)_edited.\(ext)")
                if case .failure(let err) = writeCGImage(outputImage, to: alt, utTypeIdentifier: sourceType, quality: 0.92, preservedProps: sourceProps) {
                    return .failure(err)
                }
                targetURL = alt
            }

            return .success(targetURL)
        }
    }

    private static func loadOrientedCGImage(
        from source: CGImageSource,
        props: [CFString: Any]?,
        maxDimension: Int?
    ) -> CGImage? {
        if let maxDim = maxDimension, maxDim > 0 {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
        }
        let orient = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orient != 1,
            let rawW = props?[kCGImagePropertyPixelWidth] as? Int,
            let rawH = props?[kCGImagePropertyPixelHeight] as? Int
        {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(rawW, rawH, 1),
            ]
            if let transformed = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
                return transformed
            }
        }
        let fullOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        return CGImageSourceCreateImageAtIndex(source, 0, fullOpts as CFDictionary)
    }

    private static func writeCGImage(
        _ image: CGImage,
        to destination: URL,
        utTypeIdentifier: CFString,
        quality: Double,
        preservedProps: [CFString: Any]? = nil,
        stripMetadata: Bool = false
    ) -> OpResult {
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "处理图片"))
        }
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL, utTypeIdentifier, 1, nil) else {
            return .failure(FileOpError(message: "不支持的目标图像格式"))
        }
        let clampedQ = max(0.05, min(1.0, quality))
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQ,
            kCGImagePropertyOrientation: 1,
        ]
        if let preservedProps {
            let keysToCopy: [CFString] =
                stripMetadata
                ? [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight]
                : [
                    kCGImagePropertyExifDictionary,
                    kCGImagePropertyGPSDictionary,
                    kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyDPIWidth,
                    kCGImagePropertyDPIHeight,
                ]
            for key in keysToCopy {
                if let val = preservedProps[key] {
                    props[key] = val
                }
            }
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return .failure(FileOpError(message: "写入图像文件失败"))
        }
        return .success(())
    }
}
