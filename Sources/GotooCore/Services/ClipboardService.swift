import AppKit
import Foundation

/// 文件剪贴板服务：同步系统剪贴板（与 Finder 互通），并区分复制与剪切（移动）语义。
@MainActor
public final class ClipboardService {
    public enum Mode: String, Sendable {
        case copy
        case cut
    }

    public private(set) var items: [URL] = []
    public private(set) var mode: Mode = .copy
    private var lastWrittenChangeCount: Int = -1
    public var onChange: (() -> Void)?

    public init() {}

    public var activeCutPaths: Set<String> {
        guard mode == .cut, !items.isEmpty else { return [] }
        let pb = NSPasteboard.general
        if lastWrittenChangeCount >= 0 && pb.changeCount != lastWrittenChangeCount {
            return []
        }
        return Set(items.map { $0.standardizedFileURL.path })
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
        if NSPasteboard.general.changeCount == lastWrittenChangeCount {
            NSPasteboard.general.clearContents()
        }
        lastWrittenChangeCount = -1
        onChange?()
        return true
    }

    public var hasItems: Bool {
        !effectiveURLs().isEmpty
    }

    /// 优先返回系统剪贴板里的最新文件 URL（支持从 Finder 复制过来粘贴到 Gotoo）。
    public func effectiveURLs() -> [URL] {
        let pb = NSPasteboard.general
        if pb.changeCount == lastWrittenChangeCount && lastWrittenChangeCount >= 0 {
            return items
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return urls
        }
        return lastWrittenChangeCount >= 0 && pb.changeCount != lastWrittenChangeCount ? [] : items
    }

    public func effectiveModeForPaste(forceMove: Bool = false) -> Mode {
        if forceMove { return .cut }
        let pb = NSPasteboard.general
        if pb.changeCount != lastWrittenChangeCount {
            return .copy
        }
        return mode
    }

    public func consumeCut() {
        if mode == .cut {
            items.removeAll()
            mode = .copy
            if NSPasteboard.general.changeCount == lastWrittenChangeCount {
                NSPasteboard.general.clearContents()
            }
            lastWrittenChangeCount = -1
            onChange?()
        }
    }

    private func writeToSystemPasteboard(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        lastWrittenChangeCount = pb.changeCount
    }
}
