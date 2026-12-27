import Foundation

/// 粘贴目标位置分类：覆盖本地、远程服务器、云盘与只读归档目录。
public enum PasteDestination: Equatable, Sendable {
    case local(directory: URL)
    case remote(serverID: UUID, kind: ServerProtocolKind, remotePath: String)
    case cloud(accountID: UUID, folderID: String)
    case archive(archiveURL: URL, internalPath: String)
    case projectHub(hubID: UUID)
    case bookmarkCollection(collectionID: UUID?)
}

/// 解析自 `gotoo-remote://` 的远程粘贴源项。
public struct RemotePasteSource: Equatable, Hashable, Sendable {
    public let url: URL
    public let serverID: UUID
    public let remotePath: String

    public init(url: URL, serverID: UUID, remotePath: String) {
        self.url = url
        self.serverID = serverID
        self.remotePath = remotePath
    }

    public var filename: String {
        let last = (remotePath as NSString).lastPathComponent
        return last.isEmpty || last == "/" ? "untitled" : last
    }
}

/// 解析自 `gotoo-cloud://` 的云端粘贴源项。
public struct CloudPasteSource: Equatable, Hashable, Sendable {
    public let url: URL
    public let provider: CloudProviderKind
    public let accountID: UUID
    public let remoteID: String

    public init(url: URL, provider: CloudProviderKind, accountID: UUID, remoteID: String) {
        self.url = url
        self.provider = provider
        self.accountID = accountID
        self.remoteID = remoteID
    }
}

/// 粘贴被阻止的原因。
public enum PasteBlockedReason: Equatable, Sendable {
    case readOnlyArchive
    case emptyClipboard
    case unsupportedRemoteProtocol(ServerProtocolKind)
    case noSupportedSources
}

/// 粘贴路由规划出的具体执行动作。
public enum PasteRouteAction: Equatable, Sendable {
    case materializeMediaToLocal(payload: ClipboardPayload, destination: URL)
    case materializeAndUploadMediaToRemote(payload: ClipboardPayload, serverID: UUID, remotePath: String)
    case materializeAndUploadMediaToCloud(payload: ClipboardPayload, accountID: UUID, folderID: String)
    case extractArchivesToLocal(urls: [URL], destination: URL)
    case downloadCloudToLocal(sources: [CloudPasteSource], destination: URL, deleteSourceOnSuccess: Bool)
    case downloadRemoteToLocal(sources: [RemotePasteSource], destination: URL, deleteSourceOnSuccess: Bool)
    case transferLocalToLocal(urls: [URL], destination: URL, isMove: Bool)
    case uploadLocalToRemote(urls: [URL], serverID: UUID, remotePath: String, deleteSourceOnSuccess: Bool)
    case moveSameServerRemote(sources: [RemotePasteSource], serverID: UUID, destinationRemotePath: String)
    case stagedCopyRemoteToRemote(
        sources: [RemotePasteSource],
        destinationServerID: UUID,
        destinationRemotePath: String,
        deleteSourceOnSuccess: Bool
    )
    case stagedCloudToRemote(
        sources: [CloudPasteSource],
        destinationServerID: UUID,
        destinationRemotePath: String,
        deleteSourceOnSuccess: Bool
    )
    case uploadLocalToCloud(urls: [URL], accountID: UUID, folderID: String, deleteSourceOnSuccess: Bool)
    case copySameAccountCloud(urls: [URL], accountID: UUID, folderID: String)
    case moveSameAccountCloud(urls: [URL], accountID: UUID, folderID: String)
    case stagedCloudToCloud(
        sources: [CloudPasteSource],
        destinationAccountID: UUID,
        destinationFolderID: String,
        deleteSourceOnSuccess: Bool
    )
    case stagedRemoteToCloud(
        sources: [RemotePasteSource],
        destinationAccountID: UUID,
        destinationFolderID: String,
        deleteSourceOnSuccess: Bool
    )
    case pinURLsToProjectHub(hubID: UUID, urls: [URL])
    case addWebBookmarks(urls: [URL], collectionID: UUID?)
}

/// 粘贴路由结果：要么返回一组有序动作，要么给出明确的阻止原因。
public enum PasteRoutePlan: Equatable, Sendable {
    case execute([PasteRouteAction])
    case blocked(PasteBlockedReason)
}

/// 统一的多后端粘贴路由、剪贴板媒体落盘、临时中转目录管理与剪切状态安全判定服务。
public enum PasteRoutingService {
    public static func isSupportedRemotePasteProtocol(_ kind: ServerProtocolKind) -> Bool {
        kind == .sftp || kind == .webdav || kind == .ftp
    }

    public static func plan(
        payload: ClipboardPayload,
        destination: PasteDestination,
        mode: ClipboardService.Mode
    ) -> PasteRoutePlan {
        if case .archive = destination {
            return .blocked(.readOnlyArchive)
        }
        if case .empty = payload {
            return .blocked(.emptyClipboard)
        }
        if case .remote(_, let kind, _) = destination, !isSupportedRemotePasteProtocol(kind) {
            return .blocked(.unsupportedRemoteProtocol(kind))
        }

        switch payload {
        case .empty:
            return .blocked(.emptyClipboard)

        case .imagePNG, .plainText:
            switch destination {
            case .local(let dir):
                return .execute([.materializeMediaToLocal(payload: payload, destination: dir)])
            case .remote(let serverID, _, let remotePath):
                return .execute([
                    .materializeAndUploadMediaToRemote(payload: payload, serverID: serverID, remotePath: remotePath)
                ])
            case .cloud(let accountID, let folderID):
                return .execute([
                    .materializeAndUploadMediaToCloud(payload: payload, accountID: accountID, folderID: folderID)
                ])
            case .projectHub(let hubID):
                if case .plainText(let text) = payload {
                    let webURLs = ClipboardService.extractWebURLs(from: text)
                    if !webURLs.isEmpty {
                        return .execute([.pinURLsToProjectHub(hubID: hubID, urls: webURLs)])
                    }
                }
                return .blocked(.noSupportedSources)
            case .bookmarkCollection(let collectionID):
                if case .plainText(let text) = payload {
                    let webURLs = ClipboardService.extractWebURLs(from: text)
                    if !webURLs.isEmpty {
                        return .execute([.addWebBookmarks(urls: webURLs, collectionID: collectionID)])
                    }
                }
                return .blocked(.noSupportedSources)
            case .archive:
                return .blocked(.readOnlyArchive)
            }

        case .urls(let urls):
            if case .projectHub(let hubID) = destination {
                let pinnable = urls.filter { url in
                    url.isFileURL
                        || LinkMetadataService.isSupportedWebURL(url)
                        || CloudLocationURL.parse(url) != nil
                        || RemoteLocationURL.parse(url) != nil
                }
                return pinnable.isEmpty ? .blocked(.noSupportedSources) : .execute([.pinURLsToProjectHub(hubID: hubID, urls: pinnable)])
            }
            if case .bookmarkCollection(let collectionID) = destination {
                let webURLs = urls.filter(LinkMetadataService.isSupportedWebURL)
                return webURLs.isEmpty ? .blocked(.noSupportedSources) : .execute([.addWebBookmarks(urls: webURLs, collectionID: collectionID)])
            }

            let isMove = (mode == .cut)
            var localURLs: [URL] = []
            var remoteSources: [RemotePasteSource] = []
            var cloudSources: [CloudPasteSource] = []
            var archiveURLs: [URL] = []

            for url in urls {
                if ArchiveLocationURL.isArchiveURL(url) {
                    archiveURLs.append(url)
                } else if let parsedRemote = RemoteLocationURL.parse(url) {
                    remoteSources.append(
                        RemotePasteSource(url: url, serverID: parsedRemote.serverID, remotePath: parsedRemote.remotePath)
                    )
                } else if let parsedCloud = CloudLocationURL.parse(url) {
                    cloudSources.append(
                        CloudPasteSource(
                            url: url,
                            provider: parsedCloud.provider,
                            accountID: parsedCloud.accountID,
                            remoteID: parsedCloud.remoteID
                        )
                    )
                } else if url.isFileURL {
                    localURLs.append(url)
                }
            }

            var actions: [PasteRouteAction] = []
            switch destination {
            case .local(let dir):
                if !archiveURLs.isEmpty {
                    actions.append(.extractArchivesToLocal(urls: archiveURLs, destination: dir))
                }
                if !cloudSources.isEmpty {
                    actions.append(.downloadCloudToLocal(sources: cloudSources, destination: dir, deleteSourceOnSuccess: isMove))
                }
                if !remoteSources.isEmpty {
                    actions.append(.downloadRemoteToLocal(sources: remoteSources, destination: dir, deleteSourceOnSuccess: isMove))
                }
                if !localURLs.isEmpty {
                    actions.append(.transferLocalToLocal(urls: localURLs, destination: dir, isMove: isMove))
                }

            case .remote(let destServerID, _, let destRemotePath):
                if !localURLs.isEmpty {
                    actions.append(
                        .uploadLocalToRemote(
                            urls: localURLs,
                            serverID: destServerID,
                            remotePath: destRemotePath,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }
                let sameServer = remoteSources.filter { $0.serverID == destServerID }
                let otherServer = remoteSources.filter { $0.serverID != destServerID }
                if !sameServer.isEmpty {
                    if isMove {
                        actions.append(
                            .moveSameServerRemote(
                                sources: sameServer,
                                serverID: destServerID,
                                destinationRemotePath: destRemotePath
                            )
                        )
                    } else {
                        actions.append(
                            .stagedCopyRemoteToRemote(
                                sources: sameServer,
                                destinationServerID: destServerID,
                                destinationRemotePath: destRemotePath,
                                deleteSourceOnSuccess: false
                            )
                        )
                    }
                }
                if !otherServer.isEmpty {
                    actions.append(
                        .stagedCopyRemoteToRemote(
                            sources: otherServer,
                            destinationServerID: destServerID,
                            destinationRemotePath: destRemotePath,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }
                if !cloudSources.isEmpty {
                    actions.append(
                        .stagedCloudToRemote(
                            sources: cloudSources,
                            destinationServerID: destServerID,
                            destinationRemotePath: destRemotePath,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }

            case .cloud(let destAccountID, let destFolderID):
                if !localURLs.isEmpty {
                    actions.append(
                        .uploadLocalToCloud(
                            urls: localURLs,
                            accountID: destAccountID,
                            folderID: destFolderID,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }
                let sameAccount = cloudSources.filter { $0.accountID == destAccountID }
                let otherAccount = cloudSources.filter { $0.accountID != destAccountID }
                if !sameAccount.isEmpty {
                    let sameURLs = sameAccount.map(\.url)
                    if isMove {
                        actions.append(.moveSameAccountCloud(urls: sameURLs, accountID: destAccountID, folderID: destFolderID))
                    } else {
                        actions.append(.copySameAccountCloud(urls: sameURLs, accountID: destAccountID, folderID: destFolderID))
                    }
                }
                if !otherAccount.isEmpty {
                    actions.append(
                        .stagedCloudToCloud(
                            sources: otherAccount,
                            destinationAccountID: destAccountID,
                            destinationFolderID: destFolderID,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }
                if !remoteSources.isEmpty {
                    actions.append(
                        .stagedRemoteToCloud(
                            sources: remoteSources,
                            destinationAccountID: destAccountID,
                            destinationFolderID: destFolderID,
                            deleteSourceOnSuccess: isMove
                        )
                    )
                }

            case .archive, .projectHub, .bookmarkCollection:
                return .blocked(.readOnlyArchive)
            }

            return actions.isEmpty ? .blocked(.noSupportedSources) : .execute(actions)
        }
    }

    /// 将剪贴板图片（PNG）或纯文本（UTF-8 `.txt`）写入目标目录，自动通过 `FileService.uniqueTarget` 避免重名冲突。
    public static func materializeMedia(
        _ payload: ClipboardPayload,
        in directory: URL,
        date: Date = Date()
    ) -> Result<URL, FileOpError> {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: date)

        let baseName: String
        let data: Data
        switch payload {
        case .imagePNG(let pngData):
            baseName = "Clipboard_\(stamp).png"
            data = pngData
        case .plainText(let text):
            baseName = "Clipboard_\(stamp).txt"
            data = Data(text.utf8)
        case .urls, .empty:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "paste.error.noClipboardMedia",
                        defaultValue: "No image or text on clipboard to save"
                    )
                )
            )
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let targetURL = FileService.uniqueTarget(directory, baseName)
            try data.write(to: targetURL, options: .atomic)
            return .success(targetURL)
        } catch {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: GotooL10n.text("paste.action.writeClipboardContent", defaultValue: "Write clipboard content")
                )
            )
        }
    }

    /// 创建独立的临时中转目录（用于跨后端传输及远程/云端粘贴剪贴板媒体）。
    public static func makeTemporaryStagingDirectory(prefix: String = "GotooPasteStaging") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 安全移除临时中转目录（幂等，目录不存在时忽略）。
    public static func cleanupStagingDirectory(_ directory: URL?) {
        guard let directory else { return }
        if FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// 在作用域内提供临时中转目录，并在正常返回或抛出错误时通过 `defer` 保证清理。
    public static func withTemporaryStagingDirectory<T>(
        prefix: String = "GotooPasteStaging",
        _ body: (URL) async throws -> T
    ) async throws -> T {
        let stagingDir = try makeTemporaryStagingDirectory(prefix: prefix)
        defer { cleanupStagingDirectory(stagingDir) }
        return try await body(stagingDir)
    }

    /// 判定在移动传输结束后是否允许消费剪切状态并清理源文件：
    /// 仅当所有目标传输均成功、未取消且当前剪切集合未变化时才返回 true。
    public static func shouldConsumeCut(
        completedCount: Int,
        totalCount: Int,
        failedCount: Int,
        wasCancelled: Bool,
        expectedCutPaths: Set<String>,
        currentCutPaths: Set<String>
    ) -> Bool {
        guard !expectedCutPaths.isEmpty else { return false }
        guard !wasCancelled, failedCount == 0, totalCount > 0, completedCount == totalCount else {
            return false
        }
        return currentCutPaths == expectedCutPaths
    }

    // MARK: - 远程传输执行原语（供 MainWindowController 复用）

    public static func listRemoteEntries(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) async -> [FileEntry] {
        switch config.kind {
        case .webdav:
            let res = await NetworkService.listWebDAV(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
            return (try? res.get()) ?? []
        case .sftp:
            let res = await Task.detached(priority: .userInitiated) {
                NetworkService.listSFTP(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }.value
            return (try? res.get()) ?? []
        case .ftp:
            let res = await Task.detached(priority: .userInitiated) {
                NetworkService.listFTP(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }.value
            return (try? res.get()) ?? []
        default:
            return []
        }
    }

    public static func moveRemoteItem(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) async -> OpResult {
        switch config.kind {
        case .webdav:
            return await NetworkService.moveWebDAV(
                config: config,
                fromPath: fromPath,
                toPath: toPath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .sftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.renameSFTP(
                    config: config,
                    fromPath: fromPath,
                    toPath: toPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }.value
        case .ftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.renameFTP(
                    config: config,
                    fromPath: fromPath,
                    toPath: toPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }.value
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "paste.error.remoteMoveUnsupported",
                        defaultValue: "Remote move is not supported for this protocol"
                    )
                )
            )
        }
    }

    public static func deleteRemoteItem(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> OpResult {
        switch config.kind {
        case .webdav:
            return await NetworkService.deleteWebDAV(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .sftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.deleteSFTP(
                    config: config,
                    remotePath: remotePath,
                    isDirectory: isDirectory,
                    isSymlink: isSymlink,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: isCancelled
                )
            }.value
        case .ftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.deleteFTP(
                    config: config,
                    remotePath: remotePath,
                    isDirectory: isDirectory,
                    isSymlink: isSymlink,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: isCancelled
                )
            }.value
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "paste.error.remoteDeleteUnsupported",
                        defaultValue: "Remote deletion is not supported for this protocol"
                    )
                )
            )
        }
    }

    public static func downloadRemoteItem(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        to destination: URL,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        if taskItem.isCancelled || Task.isCancelled {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        switch config.kind {
        case .webdav:
            if isDirectory {
                return await downloadWebDAVDirectory(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    destinationDir: destination,
                    taskItem: taskItem,
                    onProgress: onProgress
                )
            }
            return await Task.detached(priority: .userInitiated) {
                NetworkService.downloadWebDAVStreaming(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                )
            }.value
        case .sftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.downloadSFTP(
                    config: config,
                    remotePath: remotePath,
                    to: destination,
                    isDirectory: isDirectory,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            }.value
        case .ftp:
            return await Task.detached(priority: .userInitiated) {
                NetworkService.downloadFTP(
                    config: config,
                    remotePath: remotePath,
                    to: destination,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            }.value
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "paste.error.remoteDownloadUnsupported",
                        defaultValue: "Download from this protocol via mounted Finder volume"
                    )
                )
            )
        }
    }

    public static func uploadLocalItemToRemote(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: config)
        switch config.kind {
        case .webdav:
            var directoriesToCreate: [String] = []
            var seenDirectories: Set<String> = []
            var uploadItems: [NetworkService.WebDAVUploadItem] = []
            if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                localURL: localURL,
                remoteRootPath: remotePath,
                skipRules: activeSkipRules
            ) {
                if plan.skippedCount > 0 {
                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                }
                for dir in plan.directories where seenDirectories.insert(dir).inserted {
                    directoriesToCreate.append(dir)
                }
                for file in plan.files {
                    uploadItems.append(
                        NetworkService.WebDAVUploadItem(
                            localURL: file.localURL,
                            remotePath: file.remotePath,
                            byteSize: file.size
                        )
                    )
                }
            } else {
                uploadItems.append(NetworkService.WebDAVUploadItem(localURL: localURL, remotePath: remotePath))
            }
            for remoteDir in directoriesToCreate {
                if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                    return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                let mkRes = await NetworkService.createWebDAVDirectory(
                    config: config,
                    remotePath: remoteDir,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    allowExisting: true
                )
                if case .failure(let err) = mkRes {
                    return .failure(err)
                }
            }
            return await NetworkService.uploadWebDAVBatch(
                items: uploadItems,
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                maxConcurrency: 4,
                taskItem: taskItem,
                onProgress: onProgress
            )
        case .ftp:
            if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                localURL: localURL,
                remoteRootPath: remotePath,
                skipRules: activeSkipRules
            ) {
                if plan.skippedCount > 0 {
                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                }
                for remoteDir in plan.directories {
                    if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    let mkRes = await Task.detached(priority: .userInitiated) {
                        NetworkService.createFTPDirectory(
                            config: config,
                            remotePath: remoteDir,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            allowExisting: true
                        )
                    }.value
                    if case .failure(let err) = mkRes {
                        return .failure(err)
                    }
                }
                for file in plan.files {
                    if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    let res = await Task.detached(priority: .userInitiated) {
                        NetworkService.uploadFTP(
                            localURL: file.localURL,
                            config: config,
                            remotePath: file.remotePath,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            isCancelled: { taskItem.isCancelled },
                            isPaused: { taskItem.isPaused },
                            waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                            onProgress: onProgress,
                            onProcessCreated: { proc in
                                taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                            }
                        )
                    }.value
                    if case .failure(let err) = res {
                        return .failure(err)
                    }
                }
                return .success(())
            }
            return await Task.detached(priority: .userInitiated) {
                NetworkService.uploadFTP(
                    localURL: localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            }.value
        case .sftp:
            if !activeSkipRules.isEmpty {
                let rootCandidate = TransferSkipCandidate(localURL: localURL, relativePath: localURL.lastPathComponent)
                if TransferSkipRuleEngine.shouldSkip(rootCandidate, rules: activeSkipRules) {
                    taskItem.incrementSkippedCount()
                    onProgress(1.0, 0, 0)
                    return .success(())
                }
                if FileService.isRealDirectory(localURL)
                    && TransferSkipRuleEngine.directoryContainsSkippedItem(at: localURL, rules: activeSkipRules)
                {
                    let sftpItem = NetworkService.SFTPUploadItem(localURL: localURL, remotePath: remotePath)
                    return await Task.detached(priority: .userInitiated) {
                        NetworkService.uploadSFTPBatch(
                            items: [sftpItem],
                            config: config,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            taskItem: taskItem,
                            skipRules: activeSkipRules,
                            onProgress: onProgress,
                            onProcessCreated: { proc in
                                taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                            }
                        )
                    }.value
                }
            }
            return await Task.detached(priority: .userInitiated) {
                NetworkService.uploadSFTP(
                    localURL: localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            }.value
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "paste.error.remoteUploadUnsupported",
                        defaultValue: "Remote upload is not supported for this protocol"
                    )
                )
            )
        }
    }

    private static func downloadWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        destinationDir: URL,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        } catch {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: GotooL10n.text("transfer.action.createDownloadDir", defaultValue: "Create download folder")
                )
            )
        }
        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: config)
        var visitedPaths: Set<String> = []
        func walk(remoteDir: String, relativeSegments: [String]) async -> FileOpError? {
            if Task.isCancelled || taskItem.isCancelled {
                return FileOpError(
                    message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                )
            }
            let normalized = remoteDir.hasSuffix("/") && remoteDir != "/" ? String(remoteDir.dropLast()) : remoteDir
            guard visitedPaths.insert(normalized).inserted else { return nil }
            let listRes = await NetworkService.listWebDAV(
                config: config,
                remotePath: normalized,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
            guard case .success(let items) = listRes else {
                if case .failure(let err) = listRes { return err }
                return FileOpError(
                    message: String(
                        format: GotooL10n.text("paste.error.remoteDirReadFailed", defaultValue: "Unable to read remote folder: %@"),
                        normalized
                    )
                )
            }
            for item in items {
                if Task.isCancelled || taskItem.isCancelled {
                    return FileOpError(
                        message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                    )
                }
                let nextSegments = relativeSegments + [item.name]
                if !activeSkipRules.isEmpty {
                    let candidate = TransferSkipCandidate(entry: item, relativePath: nextSegments.joined(separator: "/"))
                    if TransferSkipRuleEngine.shouldSkip(candidate, rules: activeSkipRules) {
                        taskItem.incrementSkippedCount()
                        continue
                    }
                }
                guard
                    let localTarget = CloudDriveService.sanitizedRelativeURL(
                        under: destinationDir,
                        relativeSegments: nextSegments
                    )
                else {
                    return FileOpError(
                        message: String(
                            format: GotooL10n.text("paste.error.unsafeRemotePath", defaultValue: "Unsafe remote path detected: %@"),
                            item.name
                        )
                    )
                }
                let childRemotePath = item.url.path.isEmpty ? "\(normalized)/\(item.name)" : item.url.path
                if item.isDirectory {
                    do {
                        try fm.createDirectory(at: localTarget, withIntermediateDirectories: true)
                    } catch {
                        return UserFacingErrorMapper.fileOpError(
                            from: error,
                            action: GotooL10n.text("transfer.action.createLocalDir", defaultValue: "Create local folder")
                        )
                    }
                    if let err = await walk(remoteDir: childRemotePath, relativeSegments: nextSegments) {
                        return err
                    }
                } else {
                    let res = await Task.detached(priority: .userInitiated) {
                        NetworkService.downloadWebDAVStreaming(
                            config: config,
                            remotePath: childRemotePath,
                            password: password,
                            to: localTarget,
                            tailscaleRoute: tailscaleRoute,
                            onProgress: onProgress,
                            onTaskCreated: { urlTask in
                                taskItem.bindURLSessionTask(urlTask)
                            }
                        )
                    }.value
                    if case .failure(let err) = res {
                        return err
                    }
                }
            }
            return nil
        }
        if let err = await walk(remoteDir: remotePath, relativeSegments: []) {
            return .failure(err)
        }
        return .success(())
    }
}
