import AppKit
import Foundation
import UniformTypeIdentifiers

public struct ArchivePromisePayload: Sendable {
    public let archiveURL: URL
    public let internalPath: String
    public let fileName: String
    public let isDirectory: Bool

    public init(archiveURL: URL, internalPath: String, fileName: String, isDirectory: Bool) {
        self.archiveURL = archiveURL
        self.internalPath = internalPath
        self.fileName = fileName
        self.isDirectory = isDirectory
    }
}

/// 通过 `NSFilePromiseProvider` 在后台队列安全解压拖拽出的归档成员（支持拖入另一窗格或 Finder）。
public final class ArchiveFilePromiseProviderDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    public static let shared = ArchiveFilePromiseProviderDelegate()

    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.gotoo.archive.filepromise"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    public func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let payload = filePromiseProvider.userInfo as? ArchivePromisePayload, !payload.fileName.isEmpty {
            return payload.fileName
        }
        return "archive-item"
    }

    public func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }

    public func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let payload = filePromiseProvider.userInfo as? ArchivePromisePayload else {
            completionHandler(FileOpError(message: "缺少归档拖拽元数据"))
            return
        }
        switch ArchiveBrowseService.extractMember(payload.internalPath, from: payload.archiveURL, toExactURL: url) {
        case .success:
            completionHandler(nil)
        case .failure(let err):
            completionHandler(err)
        }
    }
}

/// 统一文件（夹）拖拽策略与剪贴板解析辅助（支持同盘移动、跨盘复制、Option 强制复制、归档 FilePromise 解压与自身/子目录拦截）。
public enum FileDragDrop {

    public static let filePromiseDidCompleteNotification = Notification.Name("GotooArchiveFilePromiseDidComplete")

    private static let promiseReceiveQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.gotoo.archive.filepromise.receive"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    /// 视图注册的可接收拖拽类型（本地文件 URL + `NSFilePromiseReceiver`）。
    nonisolated public static var acceptedDraggedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// 应用内拖拽支持的源操作掩码（含 `.link` 以支持拖入侧栏收藏/路径栏）。
    nonisolated public static let localSourceOperationMask: NSDragOperation = [.copy, .move, .link]

    /// 跨应用（如 Finder）拖拽支持的源操作掩码。
    nonisolated public static let externalSourceOperationMask: NSDragOperation = [.copy, .move, .link, .generic]

    /// 为文件条目构建拖拽写入器：归档虚拟条目返回 `NSFilePromiseProvider`，本地条目返回 `NSURL`，远程条目返回 `nil`。
    @MainActor
    public static func pasteboardWriter(for entry: FileEntry) -> (any NSPasteboardWriting)? {
        guard !entry.isRemote else { return nil }
        if let parsed = ArchiveLocationURL.parse(entry.url) {
            let fileType: String
            if entry.isDirectory {
                fileType = UTType.folder.identifier
            } else if !entry.fileExtension.isEmpty, let ut = UTType(filenameExtension: entry.fileExtension) {
                fileType = ut.identifier
            } else {
                fileType = UTType.data.identifier
            }
            let provider = NSFilePromiseProvider(fileType: fileType, delegate: ArchiveFilePromiseProviderDelegate.shared)
            provider.userInfo = ArchivePromisePayload(
                archiveURL: parsed.archiveURL,
                internalPath: parsed.internalPath,
                fileName: entry.name,
                isDirectory: entry.isDirectory
            )
            return provider
        }
        guard entry.url.isFileURL else { return nil }
        return entry.url as NSURL
    }

    /// 从拖拽信息读取本地文件/文件夹 URL 列表。
    @MainActor
    public static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    /// 从拖拽信息读取 `NSFilePromiseReceiver` 列表（例如从归档窗格拖出）。
    @MainActor
    public static func filePromiseReceivers(from info: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver]) ?? []
    }

    /// 接收拖拽的 FilePromise 并解压至本地目标目录，完成后发送刷新通知。
    @MainActor
    public static func receiveFilePromises(
        _ receivers: [NSFilePromiseReceiver],
        to destination: URL
    ) -> Bool {
        guard !receivers.isEmpty, destination.isFileURL, !ArchiveLocationURL.isArchiveURL(destination) else {
            return false
        }
        let destURL = destination.standardizedFileURL
        for receiver in receivers {
            receiver.receivePromisedFiles(
                atDestination: destURL,
                options: [:],
                operationQueue: promiseReceiveQueue
            ) { fileURL, error in
                Task { @MainActor in
                    var userInfo: [String: Any] = ["destination": destURL]
                    if let error {
                        userInfo["error"] = error.localizedDescription
                    } else {
                        userInfo["extractedURL"] = fileURL
                    }
                    NotificationCenter.default.post(
                        name: FileDragDrop.filePromiseDidCompleteNotification,
                        object: destURL,
                        userInfo: userInfo
                    )
                }
            }
        }
        return true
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

        if ArchiveLocationURL.isArchiveURL(destination) {
            return []
        }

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
