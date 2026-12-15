import AppKit
import Foundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 图标与缩略图缓存服务：立即返回系统文件图标，异步生成高分 QuickLook 缩略图。
@MainActor
public final class ThumbnailService {

    public static let shared = ThumbnailService()

    private let cache = NSCache<NSString, NSImage>()
    private let iconCache = NSCache<NSString, NSImage>()
    private var pendingCallbacks: [String: [@MainActor (NSImage) -> Void]] = [:]

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 96 * 1024 * 1024
        iconCache.countLimit = 250
    }

    public func immediateIcon(for entry: FileEntry, size: CGFloat) -> NSImage {
        if entry.isRemote || !entry.url.isFileURL {
            if !entry.isDirectory && !entry.isPackage && !entry.fileExtension.isEmpty {
                let iconKey = "ext:\(entry.fileExtension)#\(Int(size))" as NSString
                if let cached = iconCache.object(forKey: iconKey) {
                    return cached
                }
                if let ut = UTType(filenameExtension: entry.fileExtension) {
                    let img = NSWorkspace.shared.icon(for: ut)
                    let copy = (img.copy() as? NSImage) ?? img
                    copy.size = NSSize(width: size, height: size)
                    iconCache.setObject(copy, forKey: iconKey)
                    return copy
                }
            }
            let symbol = entry.isDirectory ? "folder.fill" : "doc.fill"
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: entry.name) ?? NSImage()
            img.size = NSSize(width: size, height: size)
            return img
        }
        let iconKey: NSString?
        if !entry.isDirectory && !entry.isPackage && !entry.fileExtension.isEmpty {
            iconKey = "ext:\(entry.fileExtension)#\(Int(size))" as NSString
        } else if entry.isDirectory && !entry.isPackage {
            iconKey = "folder#\(Int(size))" as NSString
        } else {
            iconKey = nil
        }

        if let iconKey, let cached = iconCache.object(forKey: iconKey) {
            return cached
        }

        let img: NSImage
        if let iconKey, (iconKey as String).hasPrefix("ext:"), let ut = UTType(filenameExtension: entry.fileExtension) {
            img = NSWorkspace.shared.icon(for: ut)
        } else {
            img = NSWorkspace.shared.icon(forFile: entry.url.path)
        }
        let copy = (img.copy() as? NSImage) ?? img
        copy.size = NSSize(width: size, height: size)
        if let iconKey {
            iconCache.setObject(copy, forKey: iconKey)
        }
        return copy
    }

    public func thumbnail(
        for entry: FileEntry,
        size: CGFloat,
        scale: CGFloat = 2.0,
        completion: @escaping @MainActor (NSImage) -> Void
    ) {
        guard !entry.isRemote, !entry.isDirectory, entry.url.isFileURL else {
            completion(immediateIcon(for: entry, size: size))
            return
        }

        let mtimeMs = Int64((entry.modificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let fsize = entry.fileSize ?? -1
        let intScale = max(1, Int(scale.rounded()))
        let keyStr = "\(entry.id)#\(Int(size))@\(intScale)#\(mtimeMs)#\(fsize)"
        if let cached = cache.object(forKey: keyStr as NSString) {
            completion(cached)
            return
        }

        // 先给出系统图标占位，仅对图片/PDF/视频/文档请求 QuickLook 缩略图
        let fallback = immediateIcon(for: entry, size: size)
        completion(fallback)

        guard shouldGenerateThumbnail(for: entry) else { return }
        if pendingCallbacks[keyStr] != nil {
            pendingCallbacks[keyStr]?.append(completion)
            return
        }
        pendingCallbacks[keyStr] = [completion]

        let request = QLThumbnailGenerator.Request(
            fileAt: entry.url,
            size: CGSize(width: size, height: size),
            scale: max(1, scale),
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            let cgImg = rep?.cgImage
            let ptSize =
                cgImg.map { NSSize(width: CGFloat($0.width) / max(1, scale), height: CGFloat($0.height) / max(1, scale)) } ?? NSSize(width: size, height: size)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let callbacks = self.pendingCallbacks.removeValue(forKey: keyStr) ?? []
                if let cgImg {
                    let img = NSImage(cgImage: cgImg, size: ptSize)
                    let cost = max(1, cgImg.width * cgImg.height * 4)
                    self.cache.setObject(img, forKey: keyStr as NSString, cost: cost)
                    for cb in callbacks {
                        cb(img)
                    }
                }
            }
        }
    }

    private func shouldGenerateThumbnail(for entry: FileEntry) -> Bool {
        let thumbExts: Set<String> = [
            "jpg", "jpeg", "png", "gif", "webp", "tiff", "tif", "heic", "heif", "bmp", "svg",
            "pdf", "mov", "mp4", "m4v", "avi", "mkv", "psd", "ai", "sketch",
        ]
        return thumbExts.contains(entry.fileExtension)
    }

    public func clearCache() {
        cache.removeAllObjects()
        iconCache.removeAllObjects()
    }
}
