import AppKit
import Foundation

/// 统一文件（夹）拖拽策略与剪贴板解析辅助（支持同盘移动、跨盘复制、Option 强制复制与自身/子目录拦截）。
public enum FileDragDrop {

    /// 应用内拖拽支持的源操作掩码（含 `.link` 以支持拖入侧栏收藏/路径栏）。
    nonisolated public static let localSourceOperationMask: NSDragOperation = [.copy, .move, .link]

    /// 跨应用（如 Finder）拖拽支持的源操作掩码。
    nonisolated public static let externalSourceOperationMask: NSDragOperation = [.copy, .move, .link, .generic]

    /// 从拖拽信息读取本地文件/文件夹 URL 列表。
    @MainActor
    public static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    /// 判断本次拖拽是否要求强制复制：按住 Option (⌥) 键，或源拖拽会话仅允许复制。
    @MainActor
    public static func isCopyForced(
        info: NSDraggingInfo,
        modifierFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) -> Bool {
        if modifierFlags.contains(.option) {
            return true
        }
        let mask = info.draggingSourceOperationMask
        return mask.contains(.copy) && !mask.contains(.move)
    }

    /// 判断源项目的直接父目录是否即为目标目录。
    public static func isSameParentDirectory(_ source: URL, destination: URL) -> Bool {
        source.deletingLastPathComponent().standardizedFileURL.path.lowercased()
            == destination.standardizedFileURL.path.lowercased()
    }

    /// 计算传输是否应执行移动（否则执行复制）。
    public static func shouldUseMove(
        urls: [URL],
        destination: URL,
        forceCopy: Bool,
        sameVolumeMove: Bool
    ) -> Bool {
        guard !forceCopy, sameVolumeMove, destination.isFileURL, let first = urls.first else {
            return false
        }
        return FileService.areOnSameVolume(first, destination)
    }

    /// 计算拖拽悬停/释放时应呈现和执行的 `NSDragOperation`。
    @MainActor
    public static func resolveDropOperation(
        urls: [URL],
        destination: URL,
        forceCopy: Bool,
        sameVolumeMove: Bool = AppState.shared.settings.sameVolumeMove
    ) -> NSDragOperation {
        guard !urls.isEmpty else { return [] }

        if CloudLocationURL.parse(destination) != nil {
            return urls.contains(where: \.isFileURL) ? .copy : []
        }

        guard destination.isFileURL else { return [] }

        if urls.contains(where: { FileService.isSelfOrDescendant(source: $0, destination: destination) }) {
            return []
        }

        let useMove = shouldUseMove(
            urls: urls,
            destination: destination,
            forceCopy: forceCopy,
            sameVolumeMove: sameVolumeMove
        )

        if useMove && urls.allSatisfy({ isSameParentDirectory($0, destination: destination) }) {
            return []
        }

        return useMove ? .move : .copy
    }
}
