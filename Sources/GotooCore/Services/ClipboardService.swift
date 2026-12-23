import AppKit
import Foundation

/// 剪贴板强类型载荷：优先文件/虚拟 URL，其次 PNG 图片数据，最后非空纯 UTF-8 文本。
public enum ClipboardPayload: Equatable, Sendable {
    case urls([URL])
    case imagePNG(Data)
    case plainText(String)
    case empty

    public var isEmpty: Bool {
        if case .empty = self {
            return true
        }
        return false
    }
}

/// 文件剪贴板服务：同步系统剪贴板（与 Finder 互通），并区分复制与剪切（移动）语义。
@MainActor
public final class ClipboardService {
    public enum Mode: String, Sendable {
        case copy
        case cut
    }

    public private(set) var items: [URL] = []
    public private(set) var mode: Mode = .copy
    private let pasteboard: NSPasteboard
    private var lastWrittenChangeCount: Int = -1
    public var onChange: (() -> Void)?

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var activeCutPaths: Set<String> {
        guard mode == .cut, !items.isEmpty else { return [] }
        if lastWrittenChangeCount >= 0 && pasteboard.changeCount != lastWrittenChangeCount {
            return []
        }
        return Set(items.map(Self.cutIdentity(for:)))
    }

    public func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        items = urls
        mode = .copy
        writeToSystemPasteboard(urls)
        onChange?()
    }

    public func cut(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        items = urls
        mode = .cut
        writeToSystemPasteboard(urls)
        onChange?()
    }

    @discardableResult
    public func cancelCut() -> Bool {
        guard mode == .cut, !items.isEmpty else { return false }
        items.removeAll()
        mode = .copy
        if pasteboard.changeCount == lastWrittenChangeCount {
            pasteboard.clearContents()
        }
        lastWrittenChangeCount = -1
        onChange?()
        return true
    }

    public var hasItems: Bool {
        !effectiveURLs().isEmpty
    }

    /// 剪贴板中存在可粘贴的文件/远程 URL、图片或非空纯文本时返回 true。
    public var hasPasteableContent: Bool {
        if !effectiveURLs().isEmpty {
            return true
        }
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return true
        }
        if pasteboard.canReadObject(forClasses: [NSImage.self], options: nil) {
            return true
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return true
        }
        if !readWebURLs().isEmpty {
            return true
        }
        return false
    }

    /// Extracts supported `http`/`https` web URLs from arbitrary clipboard text (one per line or whitespace-separated).
    public nonisolated static func extractWebURLs(from text: String) -> [URL] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [URL] = []
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        for token in tokens {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[]{}"))
            guard let url = URL(string: cleaned),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                let host = url.host,
                !host.isEmpty
            else {
                continue
            }
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }
        return result
    }

    /// Reads `http`/`https` web URLs directly from the system pasteboard (`.URL` or plain-text `.string`).
    public func readWebURLs() -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let rawURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in rawURLs where LinkMetadataService.isSupportedWebURL(url) {
                if seen.insert(url.absoluteString).inserted {
                    urls.append(url)
                }
            }
        }
        if let urlStr = pasteboard.string(forType: .URL),
            let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)),
            LinkMetadataService.isSupportedWebURL(url),
            seen.insert(url.absoluteString).inserted
        {
            urls.append(url)
        }
        if let text = pasteboard.string(forType: .string) {
            for url in Self.extractWebURLs(from: text) {
                if seen.insert(url.absoluteString).inserted {
                    urls.append(url)
                }
            }
        }
        return urls
    }

    /// 按「文件/虚拟 URL -> 图片 -> 非空纯文本」优先级解析当前剪贴板载荷。
    public func readPayload() -> ClipboardPayload {
        let urls = effectiveURLs()
        if !urls.isEmpty {
            return .urls(urls)
        }
        if let pngData = Self.readImagePNGData(from: pasteboard) {
            return .imagePNG(pngData)
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return .plainText(text)
        }
        let webURLs = readWebURLs()
        if !webURLs.isEmpty {
            return .urls(webURLs)
        }
        return .empty
    }

    /// 将 NSImage 转换为 PNG 数据（与暂存架剪贴板图片捕获共用）。
    public static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:]),
            !png.isEmpty
        else {
            return nil
        }
        return png
    }

    /// 优先返回系统剪贴板里的最新文件 URL（支持从 Finder 复制过来粘贴到 Gotoo）。
    public func effectiveURLs() -> [URL] {
        if pasteboard.changeCount == lastWrittenChangeCount && lastWrittenChangeCount >= 0 {
            return items
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return urls
        }
        return lastWrittenChangeCount >= 0 && pasteboard.changeCount != lastWrittenChangeCount ? [] : items
    }

    public func effectiveModeForPaste(forceMove: Bool = false) -> Mode {
        if forceMove { return .cut }
        if pasteboard.changeCount != lastWrittenChangeCount {
            return .copy
        }
        return mode
    }

    public func consumeCut() {
        if mode == .cut {
            items.removeAll()
            mode = .copy
            if pasteboard.changeCount == lastWrittenChangeCount {
                pasteboard.clearContents()
            }
            lastWrittenChangeCount = -1
            onChange?()
        }
    }

    private func writeToSystemPasteboard(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        lastWrittenChangeCount = pasteboard.changeCount
    }

    private static func cutIdentity(for url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }

    private static func readImagePNGData(from pasteboard: NSPasteboard) -> Data? {
        if let directPNG = pasteboard.data(forType: .png), !directPNG.isEmpty {
            return directPNG
        }
        guard let image = NSImage(pasteboard: pasteboard) else {
            return nil
        }
        return pngData(from: image)
    }
}
