import AppKit
import Foundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 图标与缩略图缓存服务：立即返回系统文件图标，异步生成高分 QuickLook 缩略图。
@MainActor
public final class ThumbnailService {

    public static let shared = ThumbnailService()

    public static let defaultFileIconCountLimit = 1024
    public static let defaultFileIconTotalCostLimit = 32 * 1024 * 1024

    private let cache = NSCache<NSString, NSImage>()
    private let iconCache = NSCache<NSString, NSImage>()
    private let fileIconCache = NSCache<NSString, NSImage>()
    private var fileIconKeysByPath: [String: Set<String>] = [:]
    private var folderAppearanceMemoryCache: [String: FolderResolvedAppearance] = [:]
    private var pendingCallbacks: [String: [@MainActor (NSImage) -> Void]] = [:]
    private let fileIconProvider: @MainActor (String) -> NSImage
    private let typeIconProvider: @MainActor (UTType) -> NSImage

    internal init(
        fileIconProvider: @escaping @MainActor (String) -> NSImage = { NSWorkspace.shared.icon(forFile: $0) },
        typeIconProvider: @escaping @MainActor (UTType) -> NSImage = { NSWorkspace.shared.icon(for: $0) },
        fileIconCountLimit: Int = ThumbnailService.defaultFileIconCountLimit,
        fileIconTotalCostLimit: Int = ThumbnailService.defaultFileIconTotalCostLimit
    ) {
        self.fileIconProvider = fileIconProvider
        self.typeIconProvider = typeIconProvider
        cache.countLimit = 400
        cache.totalCostLimit = 96 * 1024 * 1024
        iconCache.countLimit = 512
        fileIconCache.countLimit = max(1, fileIconCountLimit)
        fileIconCache.totalCostLimit = max(1, fileIconTotalCostLimit)
    }

    internal var fileIconCountLimit: Int { fileIconCache.countLimit }
    internal var fileIconTotalCostLimit: Int { fileIconCache.totalCostLimit }

    /// Builds a deterministic cache key for local packages and extensionless files using precomputed `FileEntry` fields.
    internal static func fileIconCacheKey(for entry: FileEntry, size: CGFloat) -> String {
        let mtimeMs: Int64
        if let modificationDate = entry.modificationDate {
            mtimeMs = Int64((modificationDate.timeIntervalSince1970 * 1000).rounded())
        } else {
            mtimeMs = -1
        }
        let fileSize = entry.fileSize ?? -1
        return "file:\(entry.id)#\(Int(size))#\(mtimeMs)#\(fileSize)"
    }

    /// Estimates the memory cost in bytes for a cached icon at `@2x` Retina resolution.
    internal static func estimatedIconCost(for size: CGFloat) -> Int {
        let sidePoints = min(4096, max(1, Int(size.rounded())))
        let sidePixels = sidePoints * 2
        return sidePixels * sidePixels * 4
    }

    /// Stores a resolved folder appearance in main-actor memory for zero-I/O synchronous lookup during scrolling.
    public func cacheFolderAppearance(_ appearance: FolderResolvedAppearance, for url: URL) {
        let key = url.standardizedFileURL.path
        if folderAppearanceMemoryCache.count > 2048 {
            folderAppearanceMemoryCache.removeAll(keepingCapacity: true)
        }
        folderAppearanceMemoryCache[key] = appearance
    }

    public func cachedFolderAppearance(for url: URL) -> FolderResolvedAppearance? {
        folderAppearanceMemoryCache[url.standardizedFileURL.path]
    }

    public func invalidateFolderAppearance(for urls: [URL]) {
        for url in urls {
            folderAppearanceMemoryCache.removeValue(forKey: url.standardizedFileURL.path)
        }
        iconCache.removeAllObjects()
        fileIconCache.removeAllObjects()
        fileIconKeysByPath.removeAll()
    }

    public func clearFolderAppearanceCache() {
        folderAppearanceMemoryCache.removeAll()
        iconCache.removeAllObjects()
        fileIconCache.removeAllObjects()
        fileIconKeysByPath.removeAll()
    }

    /// Invalidates cached per-file icons for specific local file or package URLs without clearing unrelated entries.
    public func invalidateFileIcons(for urls: [URL]) {
        for url in urls {
            let path = url.standardizedFileURL.path
            if let keys = fileIconKeysByPath.removeValue(forKey: path) {
                for key in keys {
                    fileIconCache.removeObject(forKey: key as NSString)
                }
            }
        }
    }

    private func recordFileIconKey(_ key: String, forPath path: String) {
        if fileIconKeysByPath.count >= 2048 {
            pruneEvictedFileIconKeys()
        }
        fileIconKeysByPath[path, default: []].insert(key)
    }

    private func pruneEvictedFileIconKeys() {
        var pruned: [String: Set<String>] = [:]
        pruned.reserveCapacity(min(fileIconKeysByPath.count, fileIconCache.countLimit))
        for (path, keys) in fileIconKeysByPath {
            let liveKeys = keys.filter { fileIconCache.object(forKey: $0 as NSString) != nil }
            if !liveKeys.isEmpty {
                pruned[path] = liveKeys
            }
        }
        fileIconKeysByPath = pruned
    }

    public func immediateIcon(for entry: FileEntry, size: CGFloat, appearance: FolderResolvedAppearance? = nil) -> NSImage {
        if entry.isRemote || !entry.url.isFileURL {
            if !entry.isDirectory && !entry.isPackage && !entry.fileExtension.isEmpty {
                let iconKey = "ext:\(entry.fileExtension)#\(Int(size))" as NSString
                if let cached = iconCache.object(forKey: iconKey) {
                    return cached
                }
                if let ut = UTType(filenameExtension: entry.fileExtension) {
                    let img = typeIconProvider(ut)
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

        if entry.isDirectory && !entry.isPackage {
            let resolved = appearance ?? cachedFolderAppearance(for: entry.url)
            if let resolved {
                return folderIcon(for: entry, size: size, appearance: resolved)
            }
        }

        let iconKey: NSString?
        if !entry.isDirectory && !entry.isPackage && !entry.fileExtension.isEmpty {
            iconKey = "ext:\(entry.fileExtension)#\(Int(size))" as NSString
        } else if entry.isDirectory && !entry.isPackage {
            let genericKey = FolderResolvedAppearance(symbolName: nil, colorHex: nil, source: .generic).cacheKeyFragment
            iconKey = "folder#\(Int(size))#\(genericKey)" as NSString
        } else {
            iconKey = nil
        }

        if let iconKey {
            if let cached = iconCache.object(forKey: iconKey) {
                return cached
            }

            let img: NSImage
            if (iconKey as String).hasPrefix("ext:"), let ut = UTType(filenameExtension: entry.fileExtension) {
                img = typeIconProvider(ut)
            } else if entry.isDirectory && !entry.isPackage {
                img = typeIconProvider(.folder)
            } else {
                img = fileIconProvider(entry.url.path)
            }
            let copy = (img.copy() as? NSImage) ?? img
            copy.size = NSSize(width: size, height: size)
            iconCache.setObject(copy, forKey: iconKey)
            return copy
        }

        let fileKeyStr = Self.fileIconCacheKey(for: entry, size: size)
        let fileKey = fileKeyStr as NSString
        if let cached = fileIconCache.object(forKey: fileKey) {
            return cached
        }

        let img = fileIconProvider(entry.url.path)
        let copy = (img.copy() as? NSImage) ?? img
        copy.size = NSSize(width: size, height: size)
        fileIconCache.setObject(copy, forKey: fileKey, cost: Self.estimatedIconCost(for: size))
        recordFileIconKey(fileKeyStr, forPath: entry.id)
        return copy
    }

    /// Renders and caches a styled folder icon for a local directory using a composite appearance key.
    public func folderIcon(for entry: FileEntry, size: CGFloat, appearance: FolderResolvedAppearance) -> NSImage {
        cacheFolderAppearance(appearance, for: entry.url)
        let isDark = AppState.shared.resolvedTheme.isDark

        // Native Finder special folder icon when user hasn't overridden symbol or color.
        if appearance.source == .finderSpecialFolder && appearance.symbolName == nil && appearance.colorHex == nil {
            let specialKey = "folder#\(Int(size))#special:\(entry.url.standardizedFileURL.path)" as NSString
            if let cached = iconCache.object(forKey: specialKey) {
                return cached
            }
            let native = fileIconProvider(entry.url.path)
            let copy = (native.copy() as? NSImage) ?? native
            copy.size = NSSize(width: size, height: size)
            iconCache.setObject(copy, forKey: specialKey)
            return copy
        }

        let compositeKey = "folder#\(Int(size))#\(appearance.cacheKeyFragment)#\(isDark ? "d" : "l")" as NSString
        if let cached = iconCache.object(forKey: compositeKey) {
            return cached
        }

        let baseFolder = typeIconProvider(.folder)
        let rendered = Self.renderFolderIcon(size: size, baseFolderImage: baseFolder, appearance: appearance, isDark: isDark)
        iconCache.setObject(rendered, forKey: compositeKey)
        return rendered
    }

    /// Renders a folder icon with optional tint color and an optically centered SF Symbol on the folder body.
    /// Shared by `ThumbnailService.folderIcon` and `FolderSymbolPickerSheetController`'s live preview tile.
    public static func renderFolderIcon(
        size: CGFloat,
        baseFolderImage: NSImage? = nil,
        appearance: FolderResolvedAppearance,
        isDark: Bool = false
    ) -> NSImage {
        let clampedSize = max(12, size)
        let canvasSize = NSSize(width: clampedSize, height: clampedSize)
        let base = baseFolderImage ?? NSWorkspace.shared.icon(for: .folder)
        let tintColor = appearance.colorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
        let symbolName = appearance.symbolName

        guard tintColor != nil || symbolName != nil else {
            let copy = (base.copy() as? NSImage) ?? base
            copy.size = canvasSize
            return copy
        }

        let img = NSImage(size: canvasSize, flipped: false) { rect in
            let folderLayer: NSImage
            if let tintColor {
                folderLayer = tintedFolderImage(base: base, size: canvasSize, tint: tintColor)
            } else {
                folderLayer = base
            }
            folderLayer.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)

            if let symbolName, !symbolName.isEmpty {
                let targetRect = folderSymbolTargetRect(for: rect)
                let symbolPt = max(6.5, min(clampedSize * 0.34, targetRect.height * 0.62))
                let symbolWeight: NSFont.Weight = clampedSize <= 20 ? .semibold : .medium
                let symbolTint = resolvedSymbolTint(folderTint: tintColor, isDark: isDark)
                GotooSymbolMetrics.drawCenteredSymbol(
                    symbolName,
                    pointSize: symbolPt,
                    weight: symbolWeight,
                    tint: symbolTint,
                    in: targetRect,
                    accessibilityDescription: symbolName,
                    backingScale: 2.0,
                    isFlipped: false
                )
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    /// Returns the front-face target rect of the macOS folder artwork (slightly below vertical midpoint
    /// to account for the top-left folder tab) for optically centering the SF Symbol.
    public static func folderSymbolTargetRect(for canvasRect: NSRect) -> NSRect {
        let insetX = canvasRect.width * 0.22
        let bodyHeight = canvasRect.height * 0.56
        // Unflipped AppKit coordinates: minY is bottom; folder front face sits slightly below center.
        let bodyBottom = canvasRect.minY + canvasRect.height * 0.16
        return NSRect(
            x: canvasRect.minX + insetX,
            y: bodyBottom,
            width: canvasRect.width - insetX * 2,
            height: bodyHeight
        )
    }

    private static func tintedFolderImage(base: NSImage, size: NSSize, tint: NSColor) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            tint.withAlphaComponent(0.78).setFill()
            rect.fill(using: .sourceAtop)
            // Restore subtle highlight/depth modulation from the original folder shading.
            base.draw(in: rect, from: .zero, operation: .softLight, fraction: 0.45)
            return true
        }
    }

    private static func resolvedSymbolTint(folderTint: NSColor?, isDark: Bool) -> NSColor {
        if let folderTint, let rgb = folderTint.usingColorSpace(.sRGB) {
            let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            if luminance > 0.62 {
                return NSColor(srgbRed: 0.12, green: 0.10, blue: 0.06, alpha: 0.62)
            }
            return NSColor.white.withAlphaComponent(0.86)
        }
        return isDark
            ? NSColor(srgbRed: 0.05, green: 0.22, blue: 0.42, alpha: 0.62)
            : NSColor(srgbRed: 0.08, green: 0.30, blue: 0.55, alpha: 0.56)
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
}
