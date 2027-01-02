import Foundation
import os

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
    case copySameServerRemote(sources: [RemotePasteSource], serverID: UUID, destinationRemotePath: String)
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
        kind == .sftp || kind == .webdav || kind == .ftp || kind == .s3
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
                            .copySameServerRemote(
                                sources: sameServer,
                                serverID: destServerID,
                                destinationRemotePath: destRemotePath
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

    public struct RemoteMoveTarget: Sendable, Equatable {
        public let fromPath: String
        public let toPath: String
        public let name: String

        public init(fromPath: String, toPath: String, name: String) {
            self.fromPath = fromPath
            self.toPath = toPath
            self.name = name
        }
    }

    public struct RemoteCopyTarget: Sendable, Equatable {
        public let fromPath: String
        public let toPath: String
        public let overwrite: Bool
        public let name: String

        public init(fromPath: String, toPath: String, overwrite: Bool = false, name: String) {
            self.fromPath = fromPath
            self.toPath = toPath
            self.overwrite = overwrite
            self.name = name
        }
    }

    public struct RemoteDeleteTarget: Sendable, Equatable {
        public let remotePath: String
        public let isDirectory: Bool
        public let isSymlink: Bool
        public let name: String

        public init(remotePath: String, isDirectory: Bool, isSymlink: Bool = false, name: String) {
            self.remotePath = remotePath
            self.isDirectory = isDirectory
            self.isSymlink = isSymlink
            self.name = name
        }
    }

    public struct RemoteBatchOperationFailure: Sendable, Equatable {
        public let name: String
        public let sourcePath: String
        public let error: FileOpError

        public init(name: String, sourcePath: String, error: FileOpError) {
            self.name = name
            self.sourcePath = sourcePath
            self.error = error
        }

        public static func == (lhs: RemoteBatchOperationFailure, rhs: RemoteBatchOperationFailure) -> Bool {
            lhs.name == rhs.name
                && lhs.sourcePath == rhs.sourcePath
                && lhs.error.message == rhs.error.message
                && lhs.error.recoverySuggestion == rhs.error.recoverySuggestion
                && lhs.error.technicalDetail == rhs.error.technicalDetail
                && lhs.error.archiveErrorKind == rhs.error.archiveErrorKind
        }
    }

    public struct RemoteBatchOperationResult: Sendable, Equatable {
        public let succeededCount: Int
        public let failures: [RemoteBatchOperationFailure]
        public let wasCancelled: Bool

        public init(succeededCount: Int, failures: [RemoteBatchOperationFailure], wasCancelled: Bool) {
            self.succeededCount = succeededCount
            self.failures = failures
            self.wasCancelled = wasCancelled
        }
    }

    public struct RemoteCopyBatchResult: Sendable, Equatable {
        public let succeededCount: Int
        public let failures: [RemoteBatchOperationFailure]
        public let unsupportedIndices: [Int]
        public let wasCancelled: Bool

        public init(
            succeededCount: Int,
            failures: [RemoteBatchOperationFailure],
            unsupportedIndices: [Int],
            wasCancelled: Bool
        ) {
            self.succeededCount = succeededCount
            self.failures = failures
            self.unsupportedIndices = unsupportedIndices
            self.wasCancelled = wasCancelled
        }
    }

    public static let defaultCloudBatchConcurrency = 4

    public static func defaultBatchConcurrency(for kind: ServerProtocolKind) -> Int {
        switch kind {
        case .webdav, .s3:
            return 4
        case .ftp, .sftp:
            return 3
        default:
            return 2
        }
    }

    private final class LockedObjectIDBox: Sendable {
        private let storage = OSAllocatedUnfairLock<ObjectIdentifier?>(initialState: nil)

        func replace(with next: ObjectIdentifier) -> ObjectIdentifier? {
            storage.withLock { state in
                let prev = state
                state = next
                return prev
            }
        }

        var value: ObjectIdentifier? {
            storage.withLock { $0 }
        }
    }

    internal static func runTrackedSubprocess<T: Sendable>(
        processRegistry: ActiveTransferRegistry<ObjectIdentifier, Process>?,
        taskItem: TaskQueue.TaskItem?,
        _ work: @escaping @Sendable (@escaping @Sendable (Process) -> Void) -> T
    ) async -> T {
        let procIDBox = LockedObjectIDBox()
        let onProcessCreated: @Sendable (Process) -> Void = { proc in
            if let processRegistry {
                let key = ObjectIdentifier(proc)
                if let prev = procIDBox.replace(with: key) {
                    processRegistry.unregister(key: prev)
                }
                processRegistry.register(proc, key: key)
            } else {
                taskItem?.bindSubprocess(proc, pauseMode: .cancelAndResume)
            }
        }
        let result = await BlockingIOExecutor.run {
            work(onProcessCreated)
        }
        if let processRegistry, let key = procIDBox.value {
            processRegistry.unregister(key: key)
        }
        return result
    }

    private final class LockedTaskIDBox: Sendable {
        private let storage = OSAllocatedUnfairLock<Int?>(initialState: nil)

        func replace(with next: Int) -> Int? {
            storage.withLock { state in
                let prev = state
                state = next
                return prev
            }
        }

        var value: Int? {
            storage.withLock { $0 }
        }
    }

    private final class LockedCompletedCounter: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)

        func add(_ delta: Int) -> Int {
            count.withLock { state in
                state += delta
                return state
            }
        }
    }

    private static func waitWhilePaused(taskItem: TaskQueue.TaskItem?) async -> Bool {
        guard let taskItem else { return !Task.isCancelled }
        while taskItem.isPaused && !taskItem.isCancelled && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !taskItem.isCancelled && !Task.isCancelled
    }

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
            let res = await BlockingIOExecutor.run {
                NetworkService.listSFTP(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }
            return (try? res.get()) ?? []
        case .ftp:
            let res = await BlockingIOExecutor.run {
                NetworkService.listFTP(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }
            return (try? res.get()) ?? []
        case .s3:
            let res = await NetworkService.listS3(
                config: config,
                remotePath: remotePath,
                password: password
            )
            return (try? res.get()) ?? []
        default:
            return []
        }
    }

    public static func copyRemoteItem(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        overwrite: Bool = false,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Void, NetworkService.RemoteServerCopyError> {
        switch config.kind {
        case .webdav:
            return await NetworkService.copyWebDAV(
                config: config,
                fromPath: fromPath,
                toPath: toPath,
                password: password,
                overwrite: overwrite,
                tailscaleRoute: tailscaleRoute
            )
        case .sftp:
            return await NetworkService.copyRemoteSFTP(
                config: config,
                fromPath: fromPath,
                toPath: toPath,
                overwrite: overwrite,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: isCancelled
            )
        case .s3:
            let copyResult = await NetworkService.copyS3(
                config: config,
                sourcePath: fromPath,
                destinationPath: toPath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
            switch copyResult {
            case .success:
                return .success(())
            case .failure(let error):
                return .failure(.failed(error))
            }
        case .ftp:
            return .failure(
                .unsupported(
                    GotooL10n.text(
                        "paste.error.remoteCopyUnsupportedFTP",
                        defaultValue: "FTP does not support server-side copy"
                    )
                )
            )
        default:
            return .failure(
                .unsupported(
                    GotooL10n.text(
                        "paste.error.remoteCopyUnsupported",
                        defaultValue: "Server-side remote copy is not supported for this protocol"
                    )
                )
            )
        }
    }

    private static func waitIfPausedForCopy(taskItem: TaskQueue.TaskItem?) async -> Bool {
        if let taskItem {
            let canContinue = await taskItem.pauseGate.waitIfPausedAsync()
            return canContinue && !taskItem.isCancelled && !Task.isCancelled
        }
        return !Task.isCancelled
    }

    public static func copyRemoteItemsBatch(
        config: ServerConnectionConfig,
        targets: [RemoteCopyTarget],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxConcurrency: Int? = nil,
        taskItem: TaskQueue.TaskItem? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> RemoteCopyBatchResult {
        await copyRemoteItemsBatch(
            config: config,
            targets: targets,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            webdavSessionPool: .shared,
            onProgress: onProgress
        )
    }

    internal static func copyRemoteItemsBatch(
        config: ServerConnectionConfig,
        targets: [RemoteCopyTarget],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxConcurrency: Int? = nil,
        taskItem: TaskQueue.TaskItem? = nil,
        webdavSessionPool: WebDAVSessionPool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> RemoteCopyBatchResult {
        guard !targets.isEmpty else {
            return RemoteCopyBatchResult(succeededCount: 0, failures: [], unsupportedIndices: [], wasCancelled: false)
        }
        if Task.isCancelled || taskItem?.isCancelled == true {
            return RemoteCopyBatchResult(succeededCount: 0, failures: [], unsupportedIndices: [], wasCancelled: true)
        }

        let total = targets.count
        switch config.kind {
        case .webdav:
            let limit = max(1, min(maxConcurrency ?? defaultBatchConcurrency(for: .webdav), targets.count))
            let completedCounter = LockedCompletedCounter()
            var outcomes: [(index: Int, result: Result<Void, NetworkService.RemoteServerCopyError>)] = []
            outcomes.reserveCapacity(targets.count)
            var nextIndex = 0
            var cancelled = false
            var sawUnsupported = false

            await withTaskGroup(of: (Int, Result<Void, NetworkService.RemoteServerCopyError>).self) { group in
                func enqueueOne(
                    into group: inout TaskGroup<(Int, Result<Void, NetworkService.RemoteServerCopyError>)>,
                    index idx: Int
                ) {
                    let target = targets[idx]
                    group.addTask {
                        if Task.isCancelled || taskItem?.isCancelled == true {
                            return (idx, .failure(.cancelled))
                        }
                        let res = await NetworkService.copyWebDAV(
                            config: config,
                            fromPath: target.fromPath,
                            toPath: target.toPath,
                            password: password,
                            overwrite: target.overwrite,
                            tailscaleRoute: tailscaleRoute,
                            sessionPool: webdavSessionPool
                        )
                        if case .success = res {
                            let done = completedCounter.add(1)
                            onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                        }
                        return (idx, res)
                    }
                }

                while nextIndex < limit && !Task.isCancelled && taskItem?.isCancelled != true {
                    guard await waitIfPausedForCopy(taskItem: taskItem) else {
                        cancelled = true
                        break
                    }
                    enqueueOne(into: &group, index: nextIndex)
                    nextIndex += 1
                }

                while let pair = await group.next() {
                    outcomes.append(pair)
                    if case .failure(.cancelled) = pair.1 {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if Task.isCancelled || taskItem?.isCancelled == true {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if case .failure(.unsupported) = pair.1 {
                        sawUnsupported = true
                        continue
                    }
                    if !sawUnsupported && nextIndex < targets.count {
                        if await waitIfPausedForCopy(taskItem: taskItem) {
                            enqueueOne(into: &group, index: nextIndex)
                            nextIndex += 1
                        } else {
                            cancelled = true
                            group.cancelAll()
                        }
                    }
                }
            }

            if cancelled || Task.isCancelled || taskItem?.isCancelled == true {
                let succeeded = outcomes.filter {
                    if case .success = $0.result { return true }
                    return false
                }.count
                return RemoteCopyBatchResult(succeededCount: succeeded, failures: [], unsupportedIndices: [], wasCancelled: true)
            }

            outcomes.sort { $0.index < $1.index }
            var succeeded = 0
            var failures: [RemoteBatchOperationFailure] = []
            var unsupportedIndices: [Int] = []
            for entry in outcomes {
                switch entry.result {
                case .success:
                    succeeded += 1
                case .failure(.unsupported):
                    unsupportedIndices.append(entry.index)
                case .failure(.failed(let err)):
                    let target = targets[entry.index]
                    failures.append(RemoteBatchOperationFailure(name: target.name, sourcePath: target.fromPath, error: err))
                case .failure(.cancelled):
                    break
                }
            }
            if sawUnsupported && nextIndex < targets.count {
                unsupportedIndices.append(contentsOf: nextIndex..<targets.count)
            }
            if failures.isEmpty && unsupportedIndices.isEmpty {
                onProgress?(1.0, Int64(total), Int64(total))
            }
            return RemoteCopyBatchResult(
                succeededCount: succeeded,
                failures: failures,
                unsupportedIndices: unsupportedIndices,
                wasCancelled: false
            )

        case .sftp:
            let completedCounter = LockedCompletedCounter()
            let sftpTargets = targets.map {
                NetworkService.SFTPCopyTarget(
                    fromPath: $0.fromPath,
                    toPath: $0.toPath,
                    overwrite: $0.overwrite
                )
            }
            let sftpResult = await NetworkService.copyRemoteSFTPBatch(
                config: config,
                targets: sftpTargets,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: { taskItem?.isCancelled == true },
                waitIfPaused: { await waitIfPausedForCopy(taskItem: taskItem) },
                onChunkSucceeded: { chunkDone in
                    let done = min(total, completedCounter.add(chunkDone))
                    onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                }
            )
            if sftpResult.wasCancelled || Task.isCancelled || taskItem?.isCancelled == true {
                return RemoteCopyBatchResult(
                    succeededCount: sftpResult.succeededIndices.count,
                    failures: [],
                    unsupportedIndices: [],
                    wasCancelled: true
                )
            }
            let failures = sftpResult.failures.compactMap { failure -> RemoteBatchOperationFailure? in
                guard targets.indices.contains(failure.index) else { return nil }
                let target = targets[failure.index]
                return RemoteBatchOperationFailure(name: target.name, sourcePath: target.fromPath, error: failure.error)
            }
            if failures.isEmpty && sftpResult.unsupportedIndices.isEmpty {
                onProgress?(1.0, Int64(total), Int64(total))
            }
            return RemoteCopyBatchResult(
                succeededCount: sftpResult.succeededIndices.count,
                failures: failures,
                unsupportedIndices: sftpResult.unsupportedIndices,
                wasCancelled: false
            )

        case .s3:
            let limit = max(1, min(maxConcurrency ?? defaultBatchConcurrency(for: .s3), targets.count))
            let completedCounter = LockedCompletedCounter()
            var outcomes: [(index: Int, result: OpResult)] = []
            outcomes.reserveCapacity(targets.count)
            var nextIndex = 0
            var cancelled = false

            await withTaskGroup(of: (Int, OpResult).self) { group in
                func enqueueOne(into group: inout TaskGroup<(Int, OpResult)>, index idx: Int) {
                    let target = targets[idx]
                    group.addTask {
                        if Task.isCancelled || taskItem?.isCancelled == true {
                            return (
                                idx,
                                .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                            )
                        }
                        let res = await NetworkService.copyS3(
                            config: config,
                            sourcePath: target.fromPath,
                            destinationPath: target.toPath,
                            password: password,
                            tailscaleRoute: tailscaleRoute
                        )
                        if case .success = res {
                            let done = completedCounter.add(1)
                            onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                        }
                        return (idx, res)
                    }
                }

                while nextIndex < limit && !Task.isCancelled && taskItem?.isCancelled != true {
                    guard await waitIfPausedForCopy(taskItem: taskItem) else {
                        cancelled = true
                        break
                    }
                    enqueueOne(into: &group, index: nextIndex)
                    nextIndex += 1
                }

                while let pair = await group.next() {
                    outcomes.append(pair)
                    if Task.isCancelled || taskItem?.isCancelled == true {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if nextIndex < targets.count {
                        if await waitIfPausedForCopy(taskItem: taskItem) {
                            enqueueOne(into: &group, index: nextIndex)
                            nextIndex += 1
                        } else {
                            cancelled = true
                            group.cancelAll()
                        }
                    }
                }
            }

            if cancelled || Task.isCancelled || taskItem?.isCancelled == true {
                let succeeded = outcomes.filter {
                    if case .success = $0.result { return true }
                    return false
                }.count
                return RemoteCopyBatchResult(succeededCount: succeeded, failures: [], unsupportedIndices: [], wasCancelled: true)
            }

            outcomes.sort { $0.index < $1.index }
            var succeeded = 0
            var failures: [RemoteBatchOperationFailure] = []
            for entry in outcomes {
                switch entry.result {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    let target = targets[entry.index]
                    failures.append(RemoteBatchOperationFailure(name: target.name, sourcePath: target.fromPath, error: err))
                }
            }
            if failures.isEmpty {
                onProgress?(1.0, Int64(total), Int64(total))
            }
            return RemoteCopyBatchResult(
                succeededCount: succeeded,
                failures: failures,
                unsupportedIndices: [],
                wasCancelled: false
            )

        case .ftp:
            return RemoteCopyBatchResult(
                succeededCount: 0,
                failures: [],
                unsupportedIndices: Array(0..<targets.count),
                wasCancelled: false
            )

        default:
            return RemoteCopyBatchResult(
                succeededCount: 0,
                failures: [],
                unsupportedIndices: Array(0..<targets.count),
                wasCancelled: false
            )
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
            return await BlockingIOExecutor.run {
                NetworkService.renameSFTP(
                    config: config,
                    fromPath: fromPath,
                    toPath: toPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }
        case .ftp:
            return await BlockingIOExecutor.run {
                NetworkService.renameFTP(
                    config: config,
                    fromPath: fromPath,
                    toPath: toPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }
        case .s3:
            return await NetworkService.renameS3(
                config: config,
                sourcePath: fromPath,
                destinationPath: toPath,
                password: password
            )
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

    public static func moveRemoteItemsBatch(
        config: ServerConnectionConfig,
        targets: [RemoteMoveTarget],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxConcurrency: Int? = nil,
        taskItem: TaskQueue.TaskItem? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> RemoteBatchOperationResult {
        guard !targets.isEmpty else {
            return RemoteBatchOperationResult(succeededCount: 0, failures: [], wasCancelled: false)
        }
        if Task.isCancelled || taskItem?.isCancelled == true {
            return RemoteBatchOperationResult(succeededCount: 0, failures: [], wasCancelled: true)
        }

        let total = targets.count
        switch config.kind {
        case .ftp:
            guard await waitWhilePaused(taskItem: taskItem) else {
                return RemoteBatchOperationResult(succeededCount: 0, failures: [], wasCancelled: true)
            }
            let processRegistry = ActiveTransferRegistry<ObjectIdentifier, Process>.makeSubprocessRegistry()
            if let taskItem {
                processRegistry.bind(to: taskItem)
            }
            let completedCounter = LockedCompletedCounter()
            let ftpTargets = targets.map { FTPService.FTPRenameTarget(fromPath: $0.fromPath, toPath: $0.toPath) }
            let result = await runTrackedSubprocess(processRegistry: processRegistry, taskItem: taskItem) { onProcessCreated in
                NetworkService.renameFTPBatch(
                    config: config,
                    targets: ftpTargets,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { taskItem?.isCancelled == true },
                    onProcessCreated: onProcessCreated,
                    onChunkCompleted: { chunkDone in
                        let done = min(total, completedCounter.add(chunkDone))
                        onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                    }
                )
            }
            if result.wasCancelled || Task.isCancelled || taskItem?.isCancelled == true {
                return RemoteBatchOperationResult(succeededCount: result.succeededCount, failures: [], wasCancelled: true)
            }
            if result.failedCount > 0 {
                let err =
                    result.lastError
                    ?? FileOpError(message: GotooL10n.text("paste.error.remoteMoveFailed", defaultValue: "Remote move failed"))
                let failedSlice = targets.dropFirst(min(result.succeededCount, targets.count))
                let failures: [RemoteBatchOperationFailure]
                if failedSlice.isEmpty {
                    let first = targets[0]
                    failures = [RemoteBatchOperationFailure(name: first.name, sourcePath: first.fromPath, error: err)]
                } else {
                    failures = failedSlice.map {
                        RemoteBatchOperationFailure(name: $0.name, sourcePath: $0.fromPath, error: err)
                    }
                }
                return RemoteBatchOperationResult(
                    succeededCount: result.succeededCount,
                    failures: failures,
                    wasCancelled: false
                )
            }
            onProgress?(1.0, Int64(total), Int64(total))
            return RemoteBatchOperationResult(succeededCount: result.succeededCount, failures: [], wasCancelled: false)

        case .webdav, .sftp, .s3:
            let limit = max(1, min(maxConcurrency ?? defaultBatchConcurrency(for: config.kind), targets.count))
            let completedCounter = LockedCompletedCounter()
            var outcomes: [(index: Int, result: OpResult)] = []
            outcomes.reserveCapacity(targets.count)
            var nextIndex = 0
            var cancelled = false

            await withTaskGroup(of: (Int, OpResult).self) { group in
                func enqueueOne(into group: inout TaskGroup<(Int, OpResult)>, index idx: Int) {
                    let target = targets[idx]
                    group.addTask {
                        if Task.isCancelled || taskItem?.isCancelled == true {
                            return (
                                idx,
                                .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                            )
                        }
                        if target.fromPath == target.toPath {
                            let done = completedCounter.add(1)
                            onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                            return (idx, .success(()))
                        }
                        let res = await moveRemoteItem(
                            config: config,
                            fromPath: target.fromPath,
                            toPath: target.toPath,
                            password: password,
                            tailscaleRoute: tailscaleRoute
                        )
                        if case .success = res {
                            let done = completedCounter.add(1)
                            onProgress?(Double(done) / Double(max(1, total)), Int64(done), Int64(total))
                        }
                        return (idx, res)
                    }
                }

                while nextIndex < limit && !Task.isCancelled && taskItem?.isCancelled != true {
                    guard await waitWhilePaused(taskItem: taskItem) else {
                        cancelled = true
                        break
                    }
                    enqueueOne(into: &group, index: nextIndex)
                    nextIndex += 1
                }

                while let pair = await group.next() {
                    outcomes.append(pair)
                    if Task.isCancelled || taskItem?.isCancelled == true {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if nextIndex < targets.count {
                        if await waitWhilePaused(taskItem: taskItem) {
                            enqueueOne(into: &group, index: nextIndex)
                            nextIndex += 1
                        } else {
                            cancelled = true
                            group.cancelAll()
                        }
                    }
                }
            }

            if cancelled || Task.isCancelled || taskItem?.isCancelled == true {
                let succeeded = outcomes.filter {
                    if case .success = $0.result { return true }
                    return false
                }.count
                return RemoteBatchOperationResult(succeededCount: succeeded, failures: [], wasCancelled: true)
            }

            outcomes.sort { $0.index < $1.index }
            var succeeded = 0
            var failures: [RemoteBatchOperationFailure] = []
            for entry in outcomes {
                switch entry.result {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    let target = targets[entry.index]
                    failures.append(RemoteBatchOperationFailure(name: target.name, sourcePath: target.fromPath, error: err))
                }
            }
            if failures.isEmpty {
                onProgress?(1.0, Int64(total), Int64(total))
            }
            return RemoteBatchOperationResult(succeededCount: succeeded, failures: failures, wasCancelled: false)

        default:
            let err = FileOpError(
                message: GotooL10n.text(
                    "paste.error.remoteMoveUnsupported",
                    defaultValue: "Remote move is not supported for this protocol"
                )
            )
            let failures = targets.map { RemoteBatchOperationFailure(name: $0.name, sourcePath: $0.fromPath, error: err) }
            return RemoteBatchOperationResult(succeededCount: 0, failures: failures, wasCancelled: false)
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
            return await BlockingIOExecutor.run {
                NetworkService.deleteSFTP(
                    config: config,
                    remotePath: remotePath,
                    isDirectory: isDirectory,
                    isSymlink: isSymlink,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: isCancelled
                )
            }
        case .ftp:
            return await BlockingIOExecutor.run {
                NetworkService.deleteFTP(
                    config: config,
                    remotePath: remotePath,
                    isDirectory: isDirectory,
                    isSymlink: isSymlink,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: isCancelled
                )
            }
        case .s3:
            return await NetworkService.deleteS3(
                config: config,
                remotePath: remotePath,
                password: password
            )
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

    public static func deleteRemoteItemsBatch(
        config: ServerConnectionConfig,
        targets: [RemoteDeleteTarget],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxConcurrency: Int? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> RemoteBatchOperationResult {
        guard !targets.isEmpty else {
            return RemoteBatchOperationResult(succeededCount: 0, failures: [], wasCancelled: false)
        }
        if Task.isCancelled || isCancelled() {
            return RemoteBatchOperationResult(succeededCount: 0, failures: [], wasCancelled: true)
        }

        switch config.kind {
        case .ftp:
            let ftpTargets = targets.map {
                FTPService.FTPDeleteTarget(
                    remotePath: $0.remotePath,
                    isDirectory: $0.isDirectory,
                    isSymlink: $0.isSymlink
                )
            }
            let concurrency = maxConcurrency ?? FTPService.defaultMaxConcurrency
            let result = await NetworkService.deleteFTPBatch(
                config: config,
                targets: ftpTargets,
                password: password,
                tailscaleRoute: tailscaleRoute,
                maxConcurrency: concurrency,
                isCancelled: isCancelled
            )
            if Task.isCancelled || isCancelled() {
                return RemoteBatchOperationResult(succeededCount: result.succeededCount, failures: [], wasCancelled: true)
            }
            if result.failedCount > 0 || result.lastError != nil {
                let err =
                    result.lastError
                    ?? FileOpError(
                        message: GotooL10n.text(
                            "paste.error.remoteDeleteUnsupported",
                            defaultValue: "Remote deletion is not supported for this protocol"
                        )
                    )
                let failedTarget = targets[0]
                return RemoteBatchOperationResult(
                    succeededCount: result.succeededCount,
                    failures: [RemoteBatchOperationFailure(name: failedTarget.name, sourcePath: failedTarget.remotePath, error: err)],
                    wasCancelled: false
                )
            }
            return RemoteBatchOperationResult(succeededCount: result.succeededCount, failures: [], wasCancelled: false)

        case .webdav, .sftp, .s3:
            let limit = max(1, min(maxConcurrency ?? defaultBatchConcurrency(for: config.kind), targets.count))
            var outcomes: [(index: Int, result: OpResult)] = []
            outcomes.reserveCapacity(targets.count)
            var nextIndex = 0
            var cancelled = false

            await withTaskGroup(of: (Int, OpResult).self) { group in
                func enqueueOne(into group: inout TaskGroup<(Int, OpResult)>, index idx: Int) {
                    let target = targets[idx]
                    group.addTask {
                        if Task.isCancelled || isCancelled() {
                            return (
                                idx,
                                .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                            )
                        }
                        let res = await deleteRemoteItem(
                            config: config,
                            remotePath: target.remotePath,
                            isDirectory: target.isDirectory,
                            isSymlink: target.isSymlink,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            isCancelled: isCancelled
                        )
                        return (idx, res)
                    }
                }

                while nextIndex < limit && !Task.isCancelled && !isCancelled() {
                    enqueueOne(into: &group, index: nextIndex)
                    nextIndex += 1
                }

                while let pair = await group.next() {
                    outcomes.append(pair)
                    if Task.isCancelled || isCancelled() {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if nextIndex < targets.count {
                        enqueueOne(into: &group, index: nextIndex)
                        nextIndex += 1
                    }
                }
            }

            if cancelled || Task.isCancelled || isCancelled() {
                let succeeded = outcomes.filter {
                    if case .success = $0.result { return true }
                    return false
                }.count
                return RemoteBatchOperationResult(succeededCount: succeeded, failures: [], wasCancelled: true)
            }

            outcomes.sort { $0.index < $1.index }
            var succeeded = 0
            var failures: [RemoteBatchOperationFailure] = []
            for entry in outcomes {
                switch entry.result {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    let target = targets[entry.index]
                    failures.append(RemoteBatchOperationFailure(name: target.name, sourcePath: target.remotePath, error: err))
                }
            }
            return RemoteBatchOperationResult(succeededCount: succeeded, failures: failures, wasCancelled: false)

        default:
            let err = FileOpError(
                message: GotooL10n.text(
                    "paste.error.remoteDeleteUnsupported",
                    defaultValue: "Remote deletion is not supported for this protocol"
                )
            )
            let failures = targets.map { RemoteBatchOperationFailure(name: $0.name, sourcePath: $0.remotePath, error: err) }
            return RemoteBatchOperationResult(succeededCount: 0, failures: failures, wasCancelled: false)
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
        maxConcurrency: Int? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        await downloadRemoteItem(
            config: config,
            remotePath: remotePath,
            isDirectory: isDirectory,
            password: password,
            tailscaleRoute: tailscaleRoute,
            to: destination,
            taskItem: taskItem,
            maxConcurrency: maxConcurrency,
            processRegistry: nil,
            urlTaskRegistry: nil,
            sessionPool: .shared,
            onProgress: onProgress
        )
    }

    internal static func downloadRemoteItem(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        to destination: URL,
        taskItem: TaskQueue.TaskItem,
        maxConcurrency: Int? = nil,
        processRegistry: ActiveTransferRegistry<ObjectIdentifier, Process>?,
        urlTaskRegistry: ActiveTransferRegistry<Int, URLSessionTask>?,
        sessionPool: WebDAVSessionPool = .shared,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        if taskItem.isCancelled || Task.isCancelled {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        let downloadResult: OpResult
        switch config.kind {
        case .webdav:
            if isDirectory {
                downloadResult = await NetworkService.downloadWebDAVDirectory(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    sessionPool: sessionPool,
                    maxConcurrency: maxConcurrency ?? 4,
                    taskItem: taskItem,
                    isCancelled: { taskItem.isCancelled },
                    onProgress: onProgress
                )
            } else {
                let taskIDBox = LockedTaskIDBox()
                let res = await NetworkService.downloadWebDAVStreamingAsync(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    sessionPool: sessionPool,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        if let urlTaskRegistry {
                            let key = urlTask.taskIdentifier
                            if let prev = taskIDBox.replace(with: key) {
                                urlTaskRegistry.unregister(key: prev)
                            }
                            urlTaskRegistry.register(urlTask, key: key)
                        } else {
                            taskItem.bindURLSessionTask(urlTask)
                        }
                    }
                )
                if let urlTaskRegistry, let key = taskIDBox.value {
                    urlTaskRegistry.unregister(key: key)
                }
                downloadResult = res
            }
        case .sftp:
            downloadResult = await runTrackedSubprocess(processRegistry: processRegistry, taskItem: taskItem) { onProcessCreated in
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
                    onProcessCreated: onProcessCreated
                )
            }
        case .ftp:
            downloadResult = await runTrackedSubprocess(processRegistry: processRegistry, taskItem: taskItem) { onProcessCreated in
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
                    onProcessCreated: onProcessCreated
                )
            }
        case .s3:
            return await NetworkService.downloadS3(
                config: config,
                remotePath: remotePath,
                password: password,
                to: destination,
                onProgress: onProgress
            )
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
        guard case .success = downloadResult, TransferChecksumVerifier.shouldVerify(config: config) else {
            return downloadResult
        }
        let verifyItems = await BlockingIOExecutor.run(qos: .userInitiated) {
            TransferChecksumVerifier.collectVerificationItems(localURL: destination, remotePath: remotePath)
        }
        return await TransferChecksumVerifier.verify(
            items: verifyItems,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            direction: .download,
            taskItem: taskItem,
            cancellationMessage: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")
        )
    }

    public static func uploadLocalItemToRemote(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        maxConcurrency: Int? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        await uploadLocalItemToRemote(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            taskItem: taskItem,
            maxConcurrency: maxConcurrency,
            processRegistry: nil,
            sessionPool: .shared,
            onProgress: onProgress
        )
    }

    internal static func uploadLocalItemToRemote(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        maxConcurrency: Int? = nil,
        processRegistry: ActiveTransferRegistry<ObjectIdentifier, Process>?,
        sessionPool: WebDAVSessionPool = .shared,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        let options = RemoteUploadOptions(
            cancellationMessage: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled"),
            errorSeparator: ": ",
            unsupportedProtocolMessage: GotooL10n.text(
                "paste.error.remoteUploadUnsupported",
                defaultValue: "Remote upload is not supported for this protocol"
            ),
            webDAVMaxConcurrency: maxConcurrency ?? 4,
            webDAVSessionPool: sessionPool,
            ftpMaxConcurrency: maxConcurrency ?? FTPService.defaultMaxConcurrency,
            checkPauseBeforeStart: true,
            checkCancellationOnFTPDirectoryError: true,
            recordFTPDirectoryErrorEntries: false,
            recordFTPBatchErrorEntries: false,
            recordSFTPErrorEntries: false,
            allowSingleItemFTPFallback: true,
            sftpMode: .perItemPrepared(failOnPlanError: true, wrapItemErrors: false),
            processRegistry: processRegistry
        )
        return await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: [RemoteUploadTarget(localURL: localURL, remoteTarget: remotePath)],
            password: password,
            tailscaleRoute: tailscaleRoute,
            taskItem: taskItem,
            options: options,
            onProgress: onProgress
        )
    }

    internal typealias SFTPUploadPreparation = RemoteUploadPipelineExecutor.SFTPUploadPreparation

    internal static func prepareSFTPUpload(
        localURL: URL,
        remotePath: String,
        skipRules: [TransferSkipRule]
    ) -> Result<SFTPUploadPreparation, FileOpError> {
        RemoteUploadPipelineExecutor.prepareSFTPUpload(
            localURL: localURL,
            remotePath: remotePath,
            skipRules: skipRules
        )
    }
    internal static func downloadWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        destinationDir: URL,
        taskItem: TaskQueue.TaskItem,
        maxConcurrency: Int = 4,
        sessionPool: WebDAVSessionPool = .shared,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: remotePath,
            password: password,
            to: destinationDir,
            tailscaleRoute: tailscaleRoute,
            sessionPool: sessionPool,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            skipRules: TransferSkipRuleEngine.resolveActiveRules(for: config),
            onItemSkipped: { taskItem.incrementSkippedCount() },
            isCancelled: { taskItem.isCancelled },
            onProgress: onProgress
        )
    }
}
