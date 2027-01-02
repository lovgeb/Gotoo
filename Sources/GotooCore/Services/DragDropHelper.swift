import AppKit
import Foundation
import UniformTypeIdentifiers
import os

public struct ArchivePromisePayload: Sendable {
    public let archiveURL: URL
    public let internalPath: String
    public let fileName: String
    public let isDirectory: Bool
    public let sessionID: UUID?

    public init(
        archiveURL: URL,
        internalPath: String,
        fileName: String,
        isDirectory: Bool,
        sessionID: UUID? = nil
    ) {
        self.archiveURL = archiveURL
        self.internalPath = internalPath
        self.fileName = fileName
        self.isDirectory = isDirectory
        self.sessionID = sessionID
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
        let password = payload.sessionID.flatMap {
            ArchiveSessionPasswordStore.shared.password(for: payload.archiveURL, sessionID: $0)
        }
        switch ArchiveBrowseService.extractMember(
            payload.internalPath,
            from: payload.archiveURL,
            toExactURL: url,
            password: password
        ) {
        case .success:
            completionHandler(nil)
        case .failure(let err):
            completionHandler(err)
        }
    }
}

public enum RemotePromiseSource: Sendable {
    case sftp(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case webdav(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case ftp(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case s3(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case cloud(account: CloudDriveAccount, entry: FileEntry)
}

public struct RemotePromisePayload: Sendable {
    public let source: RemotePromiseSource
    public let fileName: String
    public let fileSize: Int64?

    public init(source: RemotePromiseSource, fileName: String, fileSize: Int64? = nil) {
        self.source = source
        self.fileName = fileName
        self.fileSize = fileSize
    }
}

private final class PromiseCompletionBox: Sendable {
    private let handler: OSAllocatedUnfairLock<((Error?) -> Void)?>

    init(_ handler: @escaping (Error?) -> Void) {
        self.handler = OSAllocatedUnfairLock(uncheckedState: handler)
    }

    func finish(_ error: Error?) {
        let callback: ((Error?) -> Void)? = handler.withLockUnchecked { current in
            let existing = current
            current = nil
            return existing
        }
        callback?(error)
    }
}

@MainActor
private final class PromiseListenerHandle {
    var id: UUID?

    func clear() {
        if let id {
            TaskQueue.shared.removeChangeListener(id)
            self.id = nil
        }
    }
}

/// 通过 `NSFilePromiseProvider` 与 `TaskQueue.shared` 异步下载拖拽出的远程/云端文件（支持拖入本地窗格或 Finder）。
public final class RemoteFilePromiseProviderDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    public static let shared = RemoteFilePromiseProviderDelegate()

    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.gotoo.remote.filepromise"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    public func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let payload = filePromiseProvider.userInfo as? RemotePromisePayload, !payload.fileName.isEmpty {
            return RemotePreviewCache.sanitizeFilename(payload.fileName)
        }
        return "remote-item"
    }

    public func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }

    public func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let payload = filePromiseProvider.userInfo as? RemotePromisePayload else {
            completionHandler(FileOpError(message: "缺少远程文件拖拽元数据"))
            return
        }
        let completionBox = PromiseCompletionBox(completionHandler)
        Task { @MainActor in
            Self.enqueuePromisedDownload(payload: payload, destination: url, completionBox: completionBox)
        }
    }

    @MainActor
    private static func enqueuePromisedDownload(
        payload: RemotePromisePayload,
        destination: URL,
        completionBox: PromiseCompletionBox
    ) {
        let title = "拖出下载 \(payload.fileName)"
        let listenerHandle = PromiseListenerHandle()

        let taskItem: TaskQueue.TaskItem
        switch payload.source {
        case .sftp(let config, let remotePath, let password, let tailscaleRoute):
            taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { item, onProgress in
                let res = await BlockingIOExecutor.run {
                    NetworkService.downloadSFTP(
                        config: config,
                        remotePath: remotePath,
                        to: destination,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        onProgress: onProgress,
                        onProcessCreated: { proc in
                            item.bindSubprocess(proc)
                        }
                    )
                }
                let finalResult: OpResult
                if case .success = res, TransferChecksumVerifier.shouldVerify(config: config) {
                    let verifyItems = [
                        TransferChecksumVerifier.VerificationItem(
                            localURL: destination,
                            remotePath: remotePath,
                            displayName: payload.fileName
                        )
                    ]
                    finalResult = await TransferChecksumVerifier.verify(
                        items: verifyItems,
                        config: config,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        direction: .download,
                        taskItem: item,
                        cancellationMessage: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
                    )
                } else {
                    finalResult = res
                }
                Task { @MainActor in
                    listenerHandle.clear()
                    Self.completePromisedDownload(
                        result: finalResult,
                        isCancelled: item.isCancelled,
                        fileName: payload.fileName,
                        destination: destination,
                        completionBox: completionBox
                    )
                }
                return finalResult
            }
        case .webdav(let config, let remotePath, let password, let tailscaleRoute):
            taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { item, onProgress in
                let res = await NetworkService.downloadWebDAVStreamingAsync(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        item.bindURLSessionTask(urlTask)
                    }
                )
                let finalResult: OpResult
                if case .success = res, TransferChecksumVerifier.shouldVerify(config: config) {
                    let verifyItems = [
                        TransferChecksumVerifier.VerificationItem(
                            localURL: destination,
                            remotePath: remotePath,
                            displayName: payload.fileName
                        )
                    ]
                    finalResult = await TransferChecksumVerifier.verify(
                        items: verifyItems,
                        config: config,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        direction: .download,
                        taskItem: item,
                        cancellationMessage: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
                    )
                } else {
                    finalResult = res
                }
                Task { @MainActor in
                    listenerHandle.clear()
                    Self.completePromisedDownload(
                        result: finalResult,
                        isCancelled: item.isCancelled,
                        fileName: payload.fileName,
                        destination: destination,
                        completionBox: completionBox
                    )
                }
                return finalResult
            }
        case .s3(let config, let remotePath, let password, let tailscaleRoute):
            taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { item, onProgress in
                let res = await NetworkService.downloadS3(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress
                )
                Task { @MainActor in
                    listenerHandle.clear()
                    Self.completePromisedDownload(
                        result: res,
                        isCancelled: item.isCancelled,
                        fileName: payload.fileName,
                        destination: destination,
                        completionBox: completionBox
                    )
                }
                return res
            }
        case .ftp(let config, let remotePath, let password, let tailscaleRoute):
            taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { item, onProgress in
                let res = await BlockingIOExecutor.run {
                    NetworkService.downloadFTP(
                        config: config,
                        remotePath: remotePath,
                        to: destination,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        isCancelled: { item.isCancelled },
                        isPaused: { item.isPaused },
                        waitIfPaused: { item.pauseGate.waitIfPaused() },
                        onProgress: onProgress,
                        onProcessCreated: { proc in
                            item.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
                var finalResult: OpResult
                if case .success = res {
                    let sourceURL = NetworkService.buildFTPURL(config: config, remotePath: remotePath)
                    if case .failure(let quarantineError) = FileQuarantine.ensureQuarantined(at: destination, sourceURL: sourceURL) {
                        finalResult = .failure(quarantineError)
                    } else if TransferChecksumVerifier.shouldVerify(config: config) {
                        let verifyItems = [
                            TransferChecksumVerifier.VerificationItem(
                                localURL: destination,
                                remotePath: remotePath,
                                displayName: payload.fileName
                            )
                        ]
                        finalResult = await TransferChecksumVerifier.verify(
                            items: verifyItems,
                            config: config,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            direction: .download,
                            taskItem: item,
                            cancellationMessage: GotooL10n.text("taskQueue.state.cancelled", defaultValue: "Cancelled")
                        )
                    } else {
                        finalResult = res
                    }
                } else {
                    finalResult = res
                }
                Task { @MainActor in
                    listenerHandle.clear()
                    Self.completePromisedDownload(
                        result: finalResult,
                        isCancelled: item.isCancelled,
                        fileName: payload.fileName,
                        destination: destination,
                        completionBox: completionBox
                    )
                }
                return finalResult
            }
        case .cloud(let account, let entry):
            let service = AppState.shared.cloudDriveService
            let remoteID = entry.remoteID ?? entry.url.lastPathComponent
            taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { item, onProgress in
                let onTask: @Sendable (URLSessionTask) -> Void = { urlTask in
                    item.bindURLSessionTask(urlTask)
                }
                let res = await service.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: entry.name,
                    mimeType: entry.mimeType,
                    to: destination,
                    onProgress: onProgress,
                    onTaskCreated: onTask
                )
                await MainActor.run {
                    listenerHandle.clear()
                    Self.completePromisedDownload(
                        result: res,
                        isCancelled: item.isCancelled,
                        fileName: payload.fileName,
                        destination: destination,
                        completionBox: completionBox
                    )
                }
                return res
            }
        }

        listenerHandle.id = TaskQueue.shared.addChangeListener { [weak taskItem] in
            guard let taskItem else {
                listenerHandle.clear()
                return
            }
            if case .cancelled = taskItem.state {
                listenerHandle.clear()
                try? FileManager.default.removeItem(at: destination)
                completionBox.finish(CocoaError(.userCancelled))
            }
        }
    }

    @MainActor
    private static func completePromisedDownload(
        result: OpResult,
        isCancelled: Bool,
        fileName: String,
        destination: URL,
        completionBox: PromiseCompletionBox
    ) {
        if isCancelled {
            try? FileManager.default.removeItem(at: destination)
            AppState.shared.setStatus("已取消拖出下载：\(fileName)", severity: .info)
            completionBox.finish(CocoaError(.userCancelled))
            return
        }
        switch result {
        case .success:
            completionBox.finish(nil)
        case .failure(let err):
            try? FileManager.default.removeItem(at: destination)
            AppState.shared.setStatus("远程拖出下载失败（\(fileName)）：\(err.message)", severity: .error)
            completionBox.finish(err)
        }
    }
}

/// 统一文件（夹）拖拽策略与剪贴板解析辅助（支持同盘移动、跨盘复制、Option 强制复制、归档与远程 FilePromise 及自身/子目录拦截）。
public enum FileDragDrop {

    public static let filePromiseDidCompleteNotification = Notification.Name("GotooArchiveFilePromiseDidComplete")

    /// 可选的瞬态远程服务器解析器（由主窗口控制器注入以支持临时 SFTP/WebDAV 连接）。
    @MainActor
    public static var transientServerResolver: (@MainActor (FileEntry) -> ServerConnectionConfig?)?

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

    /// 侧栏个人收藏行拖拽重排专用剪贴板类型（携带 SidebarNode ID 字符串）。
    nonisolated public static let sidebarFavoriteNodeIDPasteboardType = NSPasteboard.PasteboardType(
        "com.gotoo.sidebar-favorite-node-id"
    )

    /// 书签卡片拖拽到侧栏集合的专用剪贴板类型（携带 SavedBookmark UUID 字符串）。
    nonisolated public static let bookmarkIDPasteboardType = NSPasteboard.PasteboardType("com.gotoo.bookmark-id")

    /// 侧栏收藏与项目集线器可接收的拖拽类型（侧栏收藏重排、本地文件/文件夹、网页 URL、书签 ID 与文本链接）。
    nonisolated public static var acceptedBookmarkAndHubDraggedTypes: [NSPasteboard.PasteboardType] {
        [sidebarFavoriteNodeIDPasteboardType, bookmarkIDPasteboardType, .fileURL, .URL, .string]
    }

    /// 从拖拽信息中提取侧栏个人收藏行节点 ID（用于侧栏个人收藏内部拖拽重排）。
    @MainActor
    public static func draggedSidebarFavoriteNodeID(from info: NSDraggingInfo) -> String? {
        guard
            let raw = info.draggingPasteboard.string(forType: sidebarFavoriteNodeIDPasteboardType)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    /// 从拖拽信息中提取书签 ID（用于将书签卡片拖放到侧栏集合）。
    @MainActor
    public static func draggedBookmarkID(from info: NSDraggingInfo) -> UUID? {
        guard
            let raw = info.draggingPasteboard.string(forType: bookmarkIDPasteboardType)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        return UUID(uuidString: raw)
    }

    /// 应用内拖拽支持的源操作掩码（含 `.link` 以支持拖入侧栏收藏/路径栏）。
    nonisolated public static let localSourceOperationMask: NSDragOperation = [.copy, .move, .link]

    /// 跨应用（如 Finder）拖拽支持的源操作掩码。
    nonisolated public static let externalSourceOperationMask: NSDragOperation = [.copy, .move, .link, .generic]

    /// 远程、云端与归档目录拖拽源操作掩码：始终限制为复制，避免拖出到 Finder 时删除远程或缓存源文件。
    nonisolated public static let remoteSourceOperationMask: NSDragOperation = [.copy]

    /// 判断目录 URL 是否属于远程、云端或归档虚拟位置。
    nonisolated public static func isRemoteOrArchiveDirectory(_ url: URL?) -> Bool {
        guard let url else { return false }
        if ArchiveLocationURL.isArchiveURL(url)
            || CloudLocationURL.parse(url) != nil
            || RemoteLocationURL.parse(url) != nil
        {
            return true
        }
        return !url.isFileURL
    }

    /// 判断目标 URL 是否为可写归档（当前仅支持 `.zip`）。
    nonisolated public static func isWritableArchiveDestination(_ url: URL?) -> Bool {
        guard let url, let parsed = ArchiveLocationURL.parse(url) else { return false }
        return ArchiveBrowseService.isWritableArchive(parsed.archiveURL)
    }

    @MainActor
    public static func resolveServerConfig(for entry: FileEntry) -> ServerConnectionConfig? {
        if let transient = transientServerResolver?(entry) {
            return transient
        }
        let saved = AppState.shared.settings.savedServers
        if let parsedRemote = RemoteLocationURL.parse(entry.url) {
            return saved.first(where: { $0.id == parsedRemote.serverID })
        }
        guard let scheme = entry.url.scheme?.lowercased(),
            let host = entry.url.host?.lowercased(),
            !host.isEmpty
        else {
            return nil
        }
        let targetKind: ServerProtocolKind
        let expectedTLS: Bool?
        switch scheme {
        case "sftp":
            targetKind = .sftp
            expectedTLS = nil
        case "https":
            targetKind = .webdav
            expectedTLS = true
        case "http":
            targetKind = .webdav
            expectedTLS = false
        case "ftp":
            targetKind = .ftp
            expectedTLS = nil
        case "ftps":
            targetKind = .ftp
            expectedTLS = true
        case "s3":
            targetKind = .s3
            expectedTLS = nil
        default:
            return nil
        }
        let defaultPort: Int = {
            switch targetKind {
            case .sftp:
                return ServerProtocolKind.sftp.defaultPort
            case .ftp:
                return (scheme == "ftps") ? 990 : ServerProtocolKind.ftp.defaultPort
            default:
                return (expectedTLS == false) ? 80 : 443
            }
        }()
        let entryPort = entry.url.port ?? defaultPort
        let entryUser = entry.url.user ?? ""

        return saved.first { cfg in
            guard cfg.kind == targetKind else { return false }
            guard cfg.host.lowercased() == host else { return false }
            if let expectedTLS, cfg.useTLS != expectedTLS { return false }
            if cfg.port != entryPort { return false }
            if !entryUser.isEmpty, !cfg.username.isEmpty, cfg.username != entryUser { return false }
            return true
        }
    }

    private static func resolvedUTTypeIdentifier(for entry: FileEntry) -> String {
        if entry.isDirectory {
            return UTType.folder.identifier
        }
        if !entry.fileExtension.isEmpty, let ut = UTType(filenameExtension: entry.fileExtension) {
            return ut.identifier
        }
        return UTType.data.identifier
    }

    /// 为文件条目构建拖拽写入器：归档虚拟条目与未缓存远程/云端文件返回 `NSFilePromiseProvider`，
    /// 已缓存云端文件返回本地缓存 `NSURL`（配合视图 `.copy` 源掩码以复制方式拖出），本地条目返回 `NSURL`。
    @MainActor
    public static func pasteboardWriter(for entry: FileEntry) -> (any NSPasteboardWriting)? {
        if entry.isRemote {
            guard !entry.isDirectory else { return nil }
            if let parsedCloud = CloudLocationURL.parse(entry.url),
                let account = AppState.shared.cloudAccount(id: parsedCloud.accountID)
            {
                let service = AppState.shared.cloudDriveService
                if service.isMaterialized(account: account, entry: entry) {
                    let cachedURL = service.cachedFileURL(account: account, entry: entry)
                    if FileManager.default.fileExists(atPath: cachedURL.path) {
                        return cachedURL as NSURL
                    }
                }
                let fileName = service.resolvedDownloadFilename(account: account, entry: entry)
                let provider = NSFilePromiseProvider(
                    fileType: resolvedUTTypeIdentifier(for: entry),
                    delegate: RemoteFilePromiseProviderDelegate.shared
                )
                provider.userInfo = RemotePromisePayload(
                    source: .cloud(account: account, entry: entry),
                    fileName: fileName,
                    fileSize: entry.fileSize
                )
                return provider
            }

            guard let config = resolveServerConfig(for: entry) else { return nil }
            let remotePath =
                RemoteLocationURL.parse(entry.url)?.remotePath
                ?? (entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path)
            let password = KeychainHelper.loadPassword(account: config.id.uuidString)
            let tailscaleRoute = TailscaleService.resolveDialRoute(
                forHost: config.host,
                snapshot: AppState.shared.tailscaleStatus
            )
            let source: RemotePromiseSource
            switch config.kind {
            case .sftp:
                source = .sftp(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            case .webdav:
                source = .webdav(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            case .ftp:
                source = .ftp(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            case .s3:
                source = .s3(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            default:
                return nil
            }
            let provider = NSFilePromiseProvider(
                fileType: resolvedUTTypeIdentifier(for: entry),
                delegate: RemoteFilePromiseProviderDelegate.shared
            )
            provider.userInfo = RemotePromisePayload(
                source: source,
                fileName: entry.name,
                fileSize: entry.fileSize
            )
            return provider
        }
        if let parsed = ArchiveLocationURL.parse(entry.url) {
            let provider = NSFilePromiseProvider(
                fileType: resolvedUTTypeIdentifier(for: entry),
                delegate: ArchiveFilePromiseProviderDelegate.shared
            )
            provider.userInfo = ArchivePromisePayload(
                archiveURL: parsed.archiveURL,
                internalPath: parsed.internalPath,
                fileName: entry.name,
                isDirectory: entry.isDirectory,
                sessionID: AppState.shared.activePane?.id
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

    /// 从拖拽信息读取文件、云端、远程以及 `http`/`https` 网页 URL（用于收藏栏与项目集线器）。
    @MainActor
    public static func droppedURLsIncludingWeb(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        var result: [URL] = []
        var seen = Set<String>()

        func appendIfUnique(_ url: URL) {
            let key = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
            if seen.insert(key).inserted {
                result.append(url)
            }
        }

        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in fileURLs {
                appendIfUnique(url)
            }
        }
        if let anyURLs = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in anyURLs {
                if url.isFileURL
                    || LinkMetadataService.isSupportedWebURL(url)
                    || CloudLocationURL.parse(url) != nil
                    || RemoteLocationURL.parse(url) != nil
                {
                    appendIfUnique(url)
                }
            }
        }
        if let urlStr = pb.string(forType: .URL),
            let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)),
            LinkMetadataService.isSupportedWebURL(url)
        {
            appendIfUnique(url)
        }
        if let text = pb.string(forType: .string) {
            for url in ClipboardService.extractWebURLs(from: text) {
                appendIfUnique(url)
            }
        }
        return result
    }

    /// 从拖拽信息读取 `NSFilePromiseReceiver` 列表（例如从归档窗格拖出）。
    @MainActor
    public static func filePromiseReceivers(from info: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver]) ?? []
    }

    internal enum ArchivePromiseWriteOutcome: Equatable, Sendable {
        case added
        case cancelled
        case failed(String)
    }

    @MainActor
    private static func resolveArchiveSessionID(for archiveURL: URL) -> UUID? {
        let stdPath = archiveURL.standardizedFileURL.path
        if let matchingPane = AppState.activeWindowState.activeTab?.panes.first(where: {
            $0.activeArchiveURL?.standardizedFileURL.path == stdPath
        }) {
            return matchingPane.id
        }
        if let matchingSharedPane = AppState.shared.activeTab?.panes.first(where: {
            $0.activeArchiveURL?.standardizedFileURL.path == stdPath
        }) {
            return matchingSharedPane.id
        }
        return AppState.activeWindowState.activePane?.id ?? AppState.shared.activePane?.id
    }

    internal enum ArchiveWritePasswordResolution: Equatable, Sendable {
        case notNeeded
        case password(String)
        case cancelled
    }

    @MainActor
    internal static func makeArchiveWritePasswordTaskIfNeeded(
        for archiveURL: URL,
        sessionID: UUID?,
        parentWindow: NSWindow? = nil,
        passwordStore: ArchiveSessionPasswordStore = .shared
    ) -> (cachedPassword: String?, promptTask: Task<ArchiveWritePasswordResolution, Never>?) {
        let stdArchive = archiveURL.standardizedFileURL
        let resolvedSessionID = sessionID ?? resolveArchiveSessionID(for: stdArchive)
        let cachedPassword = resolvedSessionID.flatMap {
            passwordStore.password(for: stdArchive, sessionID: $0)
        }
        if cachedPassword == nil && ArchiveBrowseService.archiveKind(for: stdArchive) == .zip {
            let hostWindow = parentWindow ?? NSApp?.keyWindow ?? NSApp?.mainWindow
            let archiveName = stdArchive.lastPathComponent
            let promptTask = Task { @MainActor () -> ArchiveWritePasswordResolution in
                let isEncrypted = await BlockingIOExecutor.run(qos: .userInitiated) {
                    ArchiveBrowseService.zipContainsEncryptedEntries(at: stdArchive)
                }
                guard !Task.isCancelled else {
                    return .cancelled
                }
                guard isEncrypted else {
                    return .notNeeded
                }
                guard
                    let entered = await ArchivePasswordPromptSheetController.presentSheet(
                        in: hostWindow,
                        archiveName: archiveName,
                        isRetry: false
                    )
                else {
                    return .cancelled
                }
                if let resolvedSessionID {
                    passwordStore.setPassword(entered, for: stdArchive, sessionID: resolvedSessionID)
                }
                return .password(entered)
            }
            return (nil, promptTask)
        }
        return (cachedPassword, nil)
    }

    internal static func addStagedFileToArchive(
        _ fileURL: URL,
        toZipArchive archiveURL: URL,
        inInternalDirectory internalDir: String,
        cachedPassword: String?,
        promptTask: Task<ArchiveWritePasswordResolution, Never>?
    ) async -> ArchivePromiseWriteOutcome {
        let effectivePassword: String?
        if let promptTask {
            switch await promptTask.value {
            case .notNeeded:
                effectivePassword = nil
            case .password(let entered):
                effectivePassword = entered
            case .cancelled:
                return .cancelled
            }
        } else {
            effectivePassword = cachedPassword
        }
        let addResult = await ArchiveBrowseService.addEntriesAsync(
            [fileURL],
            toZipArchive: archiveURL,
            inInternalDirectory: internalDir,
            password: effectivePassword
        )
        switch addResult {
        case .success:
            return .added
        case .failure(let err):
            return .failed(err.message)
        }
    }

    /// 接收拖拽的 FilePromise 并解压至本地目标目录（或写入可写 `.zip` 归档），完成后发送刷新通知。
    @MainActor
    public static func receiveFilePromises(
        _ receivers: [NSFilePromiseReceiver],
        to destination: URL,
        sessionID: UUID? = nil,
        parentWindow: NSWindow? = nil,
        passwordStore: ArchiveSessionPasswordStore = .shared
    ) -> Bool {
        guard !receivers.isEmpty else { return false }
        if let parsedArchive = ArchiveLocationURL.parse(destination) {
            guard ArchiveBrowseService.isWritableArchive(parsedArchive.archiveURL) else {
                return false
            }
            let archiveURL = parsedArchive.archiveURL.standardizedFileURL
            let internalDir = parsedArchive.internalPath
            let passwordResolution = makeArchiveWritePasswordTaskIfNeeded(
                for: archiveURL,
                sessionID: sessionID,
                parentWindow: parentWindow,
                passwordStore: passwordStore
            )
            let cachedPassword = passwordResolution.cachedPassword
            let promptTask = passwordResolution.promptTask
            for receiver in receivers {
                let stageDir: URL
                do {
                    stageDir = try ArchiveBrowseService.makeStagingDirectory(appropriateFor: archiveURL)
                } catch {
                    continue
                }
                receiver.receivePromisedFiles(
                    atDestination: stageDir,
                    options: [:],
                    operationQueue: promiseReceiveQueue
                ) { fileURL, error in
                    Task {
                        defer { try? FileManager.default.removeItem(at: stageDir) }
                        var errorMessage = error?.localizedDescription
                        var wasCancelled = false
                        if errorMessage == nil {
                            let outcome = await addStagedFileToArchive(
                                fileURL,
                                toZipArchive: archiveURL,
                                inInternalDirectory: internalDir,
                                cachedPassword: cachedPassword,
                                promptTask: promptTask
                            )
                            switch outcome {
                            case .added:
                                break
                            case .cancelled:
                                wasCancelled = true
                            case .failed(let message):
                                errorMessage = message
                            }
                        }
                        await MainActor.run {
                            var userInfo: [String: Any] = ["destination": destination]
                            if wasCancelled {
                                userInfo["cancelled"] = true
                            } else if let errorMessage {
                                userInfo["error"] = errorMessage
                            }
                            NotificationCenter.default.post(
                                name: FileDragDrop.filePromiseDidCompleteNotification,
                                object: destination,
                                userInfo: userInfo
                            )
                        }
                    }
                }
            }
            return true
        }
        guard destination.isFileURL else {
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

        if let parsedArchive = ArchiveLocationURL.parse(destination) {
            guard ArchiveBrowseService.isWritableArchive(parsedArchive.archiveURL) else {
                return []
            }
            guard urls.allSatisfy(\.isFileURL) else {
                return []
            }
            let targetArchivePath = parsedArchive.archiveURL.standardizedFileURL.path
            if urls.contains(where: { src in
                src.standardizedFileURL.path == targetArchivePath
                    || FileService.isSelfOrDescendant(source: src, destination: parsedArchive.archiveURL)
            }) {
                return []
            }
            return .copy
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

    /// 单次拖放验证的结果：包含计算出的操作类型、解析后的目标目录以及是否命中悬停文件夹。
    public struct DropValidation: Equatable, Sendable {
        public let operation: NSDragOperation
        public let destination: URL?
        public let targetsHoveredEntry: Bool

        public init(operation: NSDragOperation, destination: URL?, targetsHoveredEntry: Bool) {
            self.operation = operation
            self.destination = destination
            self.targetsHoveredEntry = targetsHoveredEntry
        }
    }

    /// 判断文件条目是否可作为拖放目标文件夹（本地非归档目录，或启用可写归档时的 `.zip` 目录条目）。
    nonisolated public static func canDropIntoEntry(
        _ entry: FileEntry,
        allowWritableArchive: Bool = false
    ) -> Bool {
        entry.isDirectory && !entry.isRemote
            && (!entry.isArchiveMember || (allowWritableArchive && isWritableArchiveDestination(entry.url)))
    }

    nonisolated private static func resolveDropTarget(
        hoveredEntry: FileEntry?,
        fallbackDirectory: URL?,
        allowWritableArchive: Bool = false
    ) -> (destination: URL?, targetsHoveredEntry: Bool) {
        if let hoveredEntry, canDropIntoEntry(hoveredEntry, allowWritableArchive: allowWritableArchive) {
            return (hoveredEntry.url, true)
        }
        return (fallbackDirectory, false)
    }

    /// 校验拖放载荷与目标目录：优先读取本地文件 URL，仅在无 URL 且允许 Promise 时读取 `NSFilePromiseReceiver`。
    @MainActor
    public static func validateDrop(
        info: NSDraggingInfo,
        hoveredEntry: FileEntry?,
        fallbackDirectory: URL?,
        allowPromises: Bool = true,
        allowWritableArchive: Bool = false,
        modifierFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        sameVolumeMove: Bool = AppState.shared.settings.sameVolumeMove
    ) -> DropValidation {
        let urls = fileURLs(from: info)
        let promises = (urls.isEmpty && allowPromises) ? filePromiseReceivers(from: info) : []
        guard !urls.isEmpty || !promises.isEmpty else {
            return DropValidation(operation: [], destination: nil, targetsHoveredEntry: false)
        }

        let target = resolveDropTarget(
            hoveredEntry: hoveredEntry,
            fallbackDirectory: fallbackDirectory,
            allowWritableArchive: allowWritableArchive
        )
        guard let destination = target.destination else {
            return DropValidation(operation: [], destination: nil, targetsHoveredEntry: false)
        }

        let operation: NSDragOperation
        if !urls.isEmpty {
            let isCopy = isCopyForced(info: info, modifierFlags: modifierFlags)
            operation = resolveDropOperation(
                urls: urls,
                destination: destination,
                forceCopy: isCopy,
                sameVolumeMove: sameVolumeMove
            )
        } else {
            let canReceivePromise =
                (destination.isFileURL && !ArchiveLocationURL.isArchiveURL(destination))
                || (allowWritableArchive && isWritableArchiveDestination(destination))
            operation = canReceivePromise ? .copy : []
        }

        guard !operation.isEmpty else {
            return DropValidation(operation: [], destination: nil, targetsHoveredEntry: false)
        }
        return DropValidation(
            operation: operation,
            destination: destination,
            targetsHoveredEntry: target.targetsHoveredEntry
        )
    }

    /// 执行拖放接收：重新校验载荷与目标目录，本地 URL 交由 `onDropURLs` 回调处理，FilePromise 交由 `onDropPromises`（默认 `receiveFilePromises(_:to:)`）处理。
    @MainActor
    public static func acceptDrop(
        info: NSDraggingInfo,
        hoveredEntry: FileEntry?,
        fallbackDirectory: URL?,
        allowPromises: Bool = true,
        allowWritableArchive: Bool = false,
        modifierFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        sameVolumeMove: Bool = AppState.shared.settings.sameVolumeMove,
        onDropPromises: (([NSFilePromiseReceiver], URL) -> Bool)? = nil,
        onDropURLs: (([URL], URL, Bool) -> Void)?
    ) -> Bool {
        let urls = fileURLs(from: info)
        let promises = (urls.isEmpty && allowPromises) ? filePromiseReceivers(from: info) : []
        guard !urls.isEmpty || !promises.isEmpty else { return false }

        let target = resolveDropTarget(
            hoveredEntry: hoveredEntry,
            fallbackDirectory: fallbackDirectory,
            allowWritableArchive: allowWritableArchive
        )
        guard let destination = target.destination else { return false }

        if !urls.isEmpty {
            let isCopy = isCopyForced(info: info, modifierFlags: modifierFlags)
            guard
                !resolveDropOperation(
                    urls: urls,
                    destination: destination,
                    forceCopy: isCopy,
                    sameVolumeMove: sameVolumeMove
                ).isEmpty
            else {
                return false
            }
            onDropURLs?(urls, destination, isCopy)
            return true
        }
        return onDropPromises?(promises, destination) ?? receiveFilePromises(promises, to: destination)
    }
}

/// 跨导航视图共享的 `NSSpringLoadingDestination` 状态机，封装目标追踪、高亮过渡、目标切换重置及激活触发。
public struct SpringLoadingState<Target: Equatable>: Equatable {
    public private(set) var target: Target?
    public private(set) var highlight: NSSpringLoadingHighlight = .none
    public private(set) var isActivated: Bool = false

    public init() {}

    public mutating func enter(target: Target?, continuous: Bool = false) -> NSSpringLoadingOptions {
        self.target = target
        self.isActivated = false
        guard target != nil else {
            self.highlight = .none
            return []
        }
        return continuous ? [.enabled, .continuousActivation] : [.enabled]
    }

    public mutating func update(target: Target?, continuous: Bool = false) -> (options: NSSpringLoadingOptions, targetChanged: Bool) {
        let changed = (self.target != target)
        if changed {
            self.target = target
            self.isActivated = false
            if target == nil {
                self.highlight = .none
            }
        }
        let options: NSSpringLoadingOptions =
            target == nil
            ? []
            : (continuous ? [.enabled, .continuousActivation] : [.enabled])
        return (options, changed)
    }

    @discardableResult
    public mutating func updateHighlight(_ newHighlight: NSSpringLoadingHighlight) -> Bool {
        guard highlight != newHighlight else { return false }
        highlight = newHighlight
        return true
    }

    public mutating func activate(_ activated: Bool) -> Target? {
        isActivated = activated
        return activated ? target : nil
    }

    @discardableResult
    public mutating func exit() -> Bool {
        let hadState = (target != nil || highlight != .none || isActivated)
        target = nil
        highlight = .none
        isActivated = false
        return hadState
    }
}
