import AppKit
import Foundation
import os

public struct CloudDownloadPlan: Sendable {
    public let directoriesToCreate: [URL]
    public let files: [(entry: FileEntry, destination: URL)]

    public init(directoriesToCreate: [URL], files: [(entry: FileEntry, destination: URL)]) {
        self.directoriesToCreate = directoriesToCreate
        self.files = files
    }
}

public struct CloudBatchOpResult: Sendable {
    public let succeededIDs: [String]
    public let lastError: FileOpError?

    public init(succeededIDs: [String], lastError: FileOpError? = nil) {
        self.succeededIDs = succeededIDs
        self.lastError = lastError
    }

    public var succeededCount: Int { succeededIDs.count }
    public var isFullSuccess: Bool { lastError == nil }
}

/// 云端存储统一服务门面（Google Drive 主平台 + 123云盘次平台 + 本地物化缓存 + TaskQueue 异步桥接）。
@MainActor
public final class CloudDriveService {

    public static let shared = CloudDriveService()
    public nonisolated static let googleBatchConcurrencyLimit = 6
    public nonisolated static let pan123MetadataConcurrencyLimit = 3
    public nonisolated static let pan123StagedCopyConcurrencyLimit = 2
    public nonisolated static let pan123BatchChunkSize = Pan123Client.maxBatchFileIDCount

    nonisolated public static func metadataConcurrencyLimit(for provider: CloudProviderKind) -> Int {
        switch provider {
        case .googleDrive:
            return googleBatchConcurrencyLimit
        case .cloud123:
            return pan123MetadataConcurrencyLimit
        case .dropbox, .oneDrive:
            return 4
        }
    }

    nonisolated public static func fileCopyConcurrencyLimit(for provider: CloudProviderKind) -> Int {
        switch provider {
        case .googleDrive:
            return googleBatchConcurrencyLimit
        case .cloud123:
            return pan123StagedCopyConcurrencyLimit
        case .dropbox, .oneDrive:
            return 4
        }
    }

    private nonisolated static let copyCancelledMessage = "复制操作已取消"
    private nonisolated static let downloadScanCancelledMessage = "下载扫描已取消"
    private nonisolated static let uploadCancelledMessage = "上传操作已取消"
    private nonisolated static let missingCreatedFolderIDMessage = "创建目标云端文件夹失败：缺少目录 ID"
    private nonisolated static let listDirectoryAction = "读取云盘目录"
    private nonisolated static let createFolderAction = "新建云端文件夹"

    public let transport: any CloudHTTPTransport
    public let secretStore: any CloudSecretStore
    public let cacheManager: CloudCacheManager
    public let googleClient: GoogleDriveClient
    public let pan123Client: Pan123Client
    public let dropboxClient: DropboxClient
    public let oneDriveClient: OneDriveClient

    public init(
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        cacheManager: CloudCacheManager = CloudCacheManager(),
        retryPolicy: CloudRetryPolicy = CloudRetryPolicy(),
        googleBundledOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration = .fromBundle(),
        allowLoopbackForTesting: Bool = false
    ) {
        self.transport = transport
        self.secretStore = secretStore
        self.cacheManager = cacheManager
        self.googleClient = GoogleDriveClient(
            transport: transport,
            secretStore: secretStore,
            retryPolicy: retryPolicy,
            bundledOAuthConfig: googleBundledOAuthConfig
        )
        self.pan123Client = Pan123Client(
            transport: transport,
            secretStore: secretStore,
            retryPolicy: retryPolicy
        )
        self.dropboxClient = DropboxClient(
            transport: transport,
            secretStore: secretStore,
            retryPolicy: retryPolicy,
            allowLoopbackForTesting: allowLoopbackForTesting
        )
        self.oneDriveClient = OneDriveClient(
            transport: transport,
            secretStore: secretStore,
            retryPolicy: retryPolicy,
            allowLoopbackForTesting: allowLoopbackForTesting
        )
    }

    public func backend(for provider: CloudProviderKind) -> any CloudDriveBackend {
        switch provider {
        case .googleDrive:
            return googleClient
        case .cloud123:
            return pan123Client
        case .dropbox:
            return dropboxClient
        case .oneDrive:
            return oneDriveClient
        }
    }

    // MARK: - 目录浏览 / 搜索 / 配额

    public func listDirectory(account: CloudDriveAccount, folderID: String? = nil) async -> Result<[FileEntry], FileOpError> {
        let targetID = (folderID?.isEmpty == false) ? folderID! : account.rootFolderID
        let hostLabel = account.provider.rawValue
        ProtocolTranscriptStore.shared.record(
            protocolKind: .cloud,
            direction: .command,
            host: hostLabel,
            message: "LIST folderID=\(targetID)"
        )
        let client = backend(for: account.provider)
        do {
            let items = try await client.listDirectory(
                account: account,
                folderID: targetID,
                cacheManager: cacheManager
            )
            ProtocolTranscriptStore.shared.record(
                protocolKind: .cloud,
                direction: .response,
                host: hostLabel,
                message: "LIST OK (\(items.count) items) folderID=\(targetID)"
            )
            return .success(items)
        } catch let err as FileOpError {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .cloud,
                direction: .error,
                host: hostLabel,
                message: err.message
            )
            return .failure(err)
        } catch {
            let mapped = FileOpError.from(error, action: "读取云盘目录")
            ProtocolTranscriptStore.shared.record(
                protocolKind: .cloud,
                direction: .error,
                host: hostLabel,
                message: mapped.message
            )
            return .failure(mapped)
        }
    }

    public func listDirectoryPages(
        account: CloudDriveAccount,
        folderID: String? = nil
    ) -> AsyncThrowingStream<[FileEntry], Error> {
        let targetID = (folderID?.isEmpty == false) ? folderID! : account.rootFolderID
        return backend(for: account.provider).listDirectoryPages(
            account: account,
            folderID: targetID,
            cacheManager: cacheManager
        )
    }

    public func search(account: CloudDriveAccount, query: String) async -> Result<[FileEntry], FileOpError> {
        let client = backend(for: account.provider)
        do {
            let items = try await client.search(
                account: account,
                query: query,
                cacheManager: cacheManager
            )
            return .success(items)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "搜索云盘文件"))
        }
    }

    public func fetchQuota(account: CloudDriveAccount) async -> Result<CloudQuotaInfo, FileOpError> {
        let client = backend(for: account.provider)
        do {
            return .success(try await client.fetchQuota(account: account))
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "读取云盘空间配额"))
        }
    }

    // MARK: - 远程目录与文件变更

    public func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async -> Result<FileEntry, FileOpError> {
        let client = backend(for: account.provider)
        do {
            return .success(try await client.createFolder(account: account, parentFolderID: parentFolderID, name: name))
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "新建云端文件夹"))
        }
    }

    public func rename(
        account: CloudDriveAccount,
        fileID: String,
        newName: String
    ) async -> OpResult {
        let client = backend(for: account.provider)
        do {
            try await client.rename(account: account, fileID: fileID, newName: newName)
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "重命名云端项目"))
        }
    }

    public func copy(
        account: CloudDriveAccount,
        entry: FileEntry,
        toParentID: String,
        newName: String? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) async -> Result<FileEntry, FileOpError> {
        let sourceID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
        guard !sourceID.isEmpty else {
            return .failure(FileOpError(message: "无法识别云端项目 ID：\(entry.name)"))
        }
        let resolvedParentID = toParentID.isEmpty ? account.rootFolderID : toParentID
        let client = backend(for: account.provider)
        return await Self.copyTree(
            account: account,
            entry: entry,
            sourceID: sourceID,
            toParentID: resolvedParentID,
            newName: newName,
            backend: client,
            cacheManager: cacheManager,
            isCancelled: isCancelled
        )
    }

    public func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String? = nil,
        isDirectory: Bool = false,
        mimeType: String? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) async -> Result<FileEntry, FileOpError> {
        let virtualURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: fileID)
        let syntheticEntry = FileEntry(
            url: virtualURL,
            name: newName ?? fileID,
            isDirectory: isDirectory,
            isRemote: true,
            remoteID: fileID,
            mimeType: mimeType,
            cloudSyncState: .cloudOnly
        )
        return await copy(
            account: account,
            entry: syntheticEntry,
            toParentID: toParentID,
            newName: newName,
            isCancelled: isCancelled
        )
    }

    private nonisolated static func listDirectoryDirect(
        account: CloudDriveAccount,
        folderID: String,
        backend: any CloudDriveBackend,
        cacheManager: CloudCacheManager
    ) async -> Result<[FileEntry], FileOpError> {
        let targetID = folderID.isEmpty ? account.rootFolderID : folderID
        do {
            let items = try await backend.listDirectory(
                account: account,
                folderID: targetID,
                cacheManager: cacheManager
            )
            return .success(items)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: Self.listDirectoryAction))
        }
    }

    private nonisolated static func createFolderDirect(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String,
        backend: any CloudDriveBackend
    ) async -> Result<FileEntry, FileOpError> {
        do {
            return .success(try await backend.createFolder(account: account, parentFolderID: parentFolderID, name: name))
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: Self.createFolderAction))
        }
    }

    private nonisolated static func copySingleFileDirect(
        account: CloudDriveAccount,
        entry: FileEntry,
        sourceID: String,
        toParentID: String,
        newName: String?,
        targetName: String,
        backend: any CloudDriveBackend
    ) async -> Result<FileEntry, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: Self.copyCancelledMessage))
        }
        switch account.provider {
        case .googleDrive, .dropbox, .oneDrive:
            do {
                let copied = try await backend.copy(
                    account: account,
                    fileID: sourceID,
                    toParentID: toParentID,
                    newName: newName
                )
                return .success(copied)
            } catch let err as FileOpError {
                return .failure(err)
            } catch {
                return .failure(
                    UserFacingErrorMapper.fileOpError(
                        from: error,
                        action: GotooL10n.text("cloud.action.copyRemoteFile", defaultValue: "Copy cloud file")
                    )
                )
            }

        case .cloud123:
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-cloud-copy-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            } catch {
                return .failure(
                    UserFacingErrorMapper.fileOpError(
                        from: error,
                        action: GotooL10n.text("cloud.action.createTempDir", defaultValue: "Create temporary folder")
                    )
                )
            }
            defer { try? FileManager.default.removeItem(at: tempDir) }
            if Task.isCancelled {
                return .failure(FileOpError(message: Self.copyCancelledMessage))
            }
            let safeName = Self.sanitizeDownloadFilename(targetName)
            let stagingFile = tempDir.appendingPathComponent(safeName, isDirectory: false)
            let downloadRes = await backend.downloadFile(
                account: account,
                fileID: sourceID,
                filename: entry.name,
                mimeType: entry.mimeType,
                to: stagingFile,
                onProgress: { _, _, _ in },
                onTaskCreated: { _ in }
            )
            if case .failure(let err) = downloadRes {
                return .failure(err)
            }
            if Task.isCancelled {
                return .failure(FileOpError(message: Self.copyCancelledMessage))
            }
            return await backend.uploadFile(
                account: account,
                localURL: stagingFile,
                parentFolderID: toParentID,
                filename: targetName,
                onProgress: { _, _, _ in },
                onTaskCreated: { _ in }
            )
        }
    }

    private struct PendingFolderListItem: Sendable {
        let sourceID: String
        let destinationParentID: String
    }

    private struct PendingFolderCreateItem: Sendable {
        let sourceID: String
        let name: String
        let destinationParentID: String
    }

    private struct PendingFileCopyItem: Sendable {
        let entry: FileEntry
        let sourceID: String
        let destinationParentID: String
    }

    private nonisolated static func copyTree(
        account: CloudDriveAccount,
        entry: FileEntry,
        sourceID: String,
        toParentID: String,
        newName: String?,
        backend: any CloudDriveBackend,
        cacheManager: CloudCacheManager,
        isCancelled: @Sendable () -> Bool
    ) async -> Result<FileEntry, FileOpError> {
        if Task.isCancelled || isCancelled() {
            return .failure(FileOpError(message: Self.copyCancelledMessage))
        }
        let targetName =
            (newName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? newName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : entry.name

        if !entry.isDirectory {
            return await copySingleFileDirect(
                account: account,
                entry: entry,
                sourceID: sourceID,
                toParentID: toParentID,
                newName: newName,
                targetName: targetName,
                backend: backend
            )
        }

        var visitedFolderIDs: Set<String> = [sourceID]
        let rootCreatedFolder: FileEntry
        switch await createFolderDirect(
            account: account,
            parentFolderID: toParentID,
            name: targetName,
            backend: backend
        ) {
        case .success(let folder):
            rootCreatedFolder = folder
        case .failure(let err):
            return .failure(err)
        }
        let rootCreatedID = rootCreatedFolder.remoteID ?? CloudLocationURL.parse(rootCreatedFolder.url)?.remoteID ?? ""
        guard !rootCreatedID.isEmpty else {
            return .failure(FileOpError(message: Self.missingCreatedFolderIDMessage))
        }

        let metadataLimit = Self.metadataConcurrencyLimit(for: account.provider)
        let fileCopyLimit = Self.fileCopyConcurrencyLimit(for: account.provider)
        var pendingToList: [PendingFolderListItem] = [
            PendingFolderListItem(sourceID: sourceID, destinationParentID: rootCreatedID)
        ]
        var pendingFileCopies: [PendingFileCopyItem] = []

        while !pendingToList.isEmpty {
            if Task.isCancelled || isCancelled() {
                return .failure(FileOpError(message: Self.copyCancelledMessage))
            }

            let listItems = pendingToList
            let listWorkerCap = max(1, min(metadataLimit, listItems.count))
            let listOutcome: Result<[(Int, PendingFolderListItem, [FileEntry])], FileOpError> = await withTaskGroup(
                of: (Int, PendingFolderListItem, Result<[FileEntry], FileOpError>).self
            ) { group in
                var nextIndex = 0
                var inFlight = 0
                var collected: [(Int, PendingFolderListItem, [FileEntry])] = []
                collected.reserveCapacity(listItems.count)

                while true {
                    while inFlight < listWorkerCap,
                        nextIndex < listItems.count,
                        !Task.isCancelled,
                        !isCancelled()
                    {
                        let idx = nextIndex
                        let item = listItems[idx]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return (idx, item, .failure(FileOpError(message: Self.copyCancelledMessage)))
                            }
                            let res = await Self.listDirectoryDirect(
                                account: account,
                                folderID: item.sourceID,
                                backend: backend,
                                cacheManager: cacheManager
                            )
                            return (idx, item, res)
                        }
                    }

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return .failure(FileOpError(message: Self.copyCancelledMessage))
                    }

                    guard let (idx, item, res) = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return .failure(FileOpError(message: Self.copyCancelledMessage))
                    }

                    switch res {
                    case .success(let children):
                        collected.append((idx, item, children))
                    case .failure(let err):
                        group.cancelAll()
                        return .failure(err)
                    }
                }

                collected.sort { $0.0 < $1.0 }
                return .success(collected)
            }

            let listedBatches: [(Int, PendingFolderListItem, [FileEntry])]
            switch listOutcome {
            case .success(let batches):
                listedBatches = batches
            case .failure(let err):
                return .failure(err)
            }

            var foldersToCreate: [PendingFolderCreateItem] = []
            for (_, parentItem, children) in listedBatches {
                for child in children {
                    if Task.isCancelled || isCancelled() {
                        return .failure(FileOpError(message: Self.copyCancelledMessage))
                    }
                    let childID = child.remoteID ?? CloudLocationURL.parse(child.url)?.remoteID ?? ""
                    guard !childID.isEmpty else { continue }
                    if child.isDirectory {
                        guard visitedFolderIDs.insert(childID).inserted else {
                            return .failure(FileOpError(message: "检测到循环文件夹引用：\(child.name)"))
                        }
                        foldersToCreate.append(
                            PendingFolderCreateItem(
                                sourceID: childID,
                                name: child.name,
                                destinationParentID: parentItem.destinationParentID
                            )
                        )
                    } else {
                        pendingFileCopies.append(
                            PendingFileCopyItem(
                                entry: child,
                                sourceID: childID,
                                destinationParentID: parentItem.destinationParentID
                            )
                        )
                    }
                }
            }

            if foldersToCreate.isEmpty {
                pendingToList = []
                continue
            }

            let createItems = foldersToCreate
            let createWorkerCap = max(1, min(metadataLimit, createItems.count))
            let createOutcome: Result<[PendingFolderListItem], FileOpError> = await withTaskGroup(
                of: (Int, PendingFolderCreateItem, Result<FileEntry, FileOpError>).self
            ) { group in
                var nextIndex = 0
                var inFlight = 0
                var created: [(Int, PendingFolderListItem)] = []
                created.reserveCapacity(createItems.count)

                while true {
                    while inFlight < createWorkerCap,
                        nextIndex < createItems.count,
                        !Task.isCancelled,
                        !isCancelled()
                    {
                        let idx = nextIndex
                        let item = createItems[idx]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return (idx, item, .failure(FileOpError(message: Self.copyCancelledMessage)))
                            }
                            let res = await Self.createFolderDirect(
                                account: account,
                                parentFolderID: item.destinationParentID,
                                name: item.name,
                                backend: backend
                            )
                            return (idx, item, res)
                        }
                    }

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return .failure(FileOpError(message: Self.copyCancelledMessage))
                    }

                    guard let (idx, item, res) = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return .failure(FileOpError(message: Self.copyCancelledMessage))
                    }

                    switch res {
                    case .success(let folder):
                        let createdID = folder.remoteID ?? CloudLocationURL.parse(folder.url)?.remoteID ?? ""
                        guard !createdID.isEmpty else {
                            group.cancelAll()
                            return .failure(FileOpError(message: Self.missingCreatedFolderIDMessage))
                        }
                        created.append((idx, PendingFolderListItem(sourceID: item.sourceID, destinationParentID: createdID)))
                    case .failure(let err):
                        group.cancelAll()
                        return .failure(err)
                    }
                }

                created.sort { $0.0 < $1.0 }
                return .success(created.map(\.1))
            }

            switch createOutcome {
            case .success(let nextLevel):
                pendingToList = nextLevel
            case .failure(let err):
                return .failure(err)
            }
        }

        if !pendingFileCopies.isEmpty {
            let fileItems = pendingFileCopies
            let fileWorkerCap = max(1, min(fileCopyLimit, fileItems.count))
            let copyError: FileOpError? = await withTaskGroup(of: Result<FileEntry, FileOpError>.self) { group in
                var nextIndex = 0
                var inFlight = 0

                while true {
                    while inFlight < fileWorkerCap,
                        nextIndex < fileItems.count,
                        !Task.isCancelled,
                        !isCancelled()
                    {
                        let item = fileItems[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return .failure(FileOpError(message: Self.copyCancelledMessage))
                            }
                            return await Self.copySingleFileDirect(
                                account: account,
                                entry: item.entry,
                                sourceID: item.sourceID,
                                toParentID: item.destinationParentID,
                                newName: nil,
                                targetName: item.entry.name,
                                backend: backend
                            )
                        }
                    }

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.copyCancelledMessage)
                    }

                    guard let res = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.copyCancelledMessage)
                    }

                    if case .failure(let err) = res {
                        group.cancelAll()
                        return err
                    }
                }

                return nil
            }
            if let copyError {
                return .failure(copyError)
            }
        }

        return .success(rootCreatedFolder)
    }

    public func move(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        currentParentIDs: [String]? = nil
    ) async -> OpResult {
        let result = await move(
            account: account,
            fileIDs: [fileID],
            toParentID: toParentID,
            currentParentIDs: currentParentIDs
        )
        if let err = result.lastError {
            return .failure(err)
        }
        return .success(())
    }

    public func move(
        account: CloudDriveAccount,
        fileIDs: [String],
        toParentID: String,
        currentParentIDs: [String]? = nil,
        parentIDsByFileID: [String: [String]]? = nil
    ) async -> CloudBatchOpResult {
        guard !fileIDs.isEmpty else {
            return CloudBatchOpResult(succeededIDs: [], lastError: nil)
        }
        switch account.provider {
        case .googleDrive:
            let gClient = googleClient
            let perFileParents = parentIDsByFileID
            return await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: Self.googleBatchConcurrencyLimit
            ) { fileID in
                let resolvedParents = perFileParents?[fileID] ?? currentParentIDs
                _ = try await gClient.move(
                    account: account,
                    fileID: fileID,
                    toParentID: toParentID,
                    currentParentIDs: resolvedParents
                )
            }
        case .cloud123:
            let pClient = pan123Client
            return await Self.runPan123ChunkedBatch(
                fileIDs: fileIDs,
                chunkSize: Self.pan123BatchChunkSize
            ) { chunk in
                try await pClient.move(account: account, fileIDs: chunk, toParentID: toParentID)
            }
        case .dropbox, .oneDrive:
            let client = backend(for: account.provider)
            return await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: client.metadataConcurrencyLimit
            ) { fileID in
                try await client.move(account: account, fileID: fileID, toParentID: toParentID)
            }
        }
    }

    public func trash(account: CloudDriveAccount, fileID: String) async -> OpResult {
        let result = await trash(account: account, fileIDs: [fileID])
        if let err = result.lastError {
            return .failure(err)
        }
        return .success(())
    }

    public func trash(account: CloudDriveAccount, fileIDs: [String]) async -> CloudBatchOpResult {
        guard !fileIDs.isEmpty else {
            return CloudBatchOpResult(succeededIDs: [], lastError: nil)
        }
        switch account.provider {
        case .cloud123:
            let pClient = pan123Client
            return await Self.runPan123ChunkedBatch(
                fileIDs: fileIDs,
                chunkSize: Self.pan123BatchChunkSize
            ) { chunk in
                try await pClient.trash(account: account, fileIDs: chunk)
            }
        case .googleDrive, .dropbox, .oneDrive:
            let client = backend(for: account.provider)
            return await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: client.metadataConcurrencyLimit
            ) { fileID in
                try await client.trash(account: account, fileID: fileID)
            }
        }
    }

    public func deletePermanently(account: CloudDriveAccount, fileID: String) async -> OpResult {
        let result = await deletePermanently(account: account, fileIDs: [fileID])
        if let err = result.lastError {
            return .failure(err)
        }
        return .success(())
    }

    public func deletePermanently(account: CloudDriveAccount, fileIDs: [String]) async -> CloudBatchOpResult {
        guard !fileIDs.isEmpty else {
            return CloudBatchOpResult(succeededIDs: [], lastError: nil)
        }
        let result: CloudBatchOpResult
        switch account.provider {
        case .cloud123:
            let pClient = pan123Client
            result = await Self.runPan123ChunkedBatch(
                fileIDs: fileIDs,
                chunkSize: Self.pan123BatchChunkSize
            ) { chunk in
                try await pClient.deletePermanently(account: account, fileIDs: chunk)
            }
        case .googleDrive, .dropbox, .oneDrive:
            let client = backend(for: account.provider)
            result = await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: client.metadataConcurrencyLimit
            ) { fileID in
                try await client.deletePermanently(account: account, fileID: fileID)
            }
        }
        for deletedID in result.succeededIDs {
            try? cacheManager.evict(accountID: account.id, remoteID: deletedID)
        }
        return result
    }

    private nonisolated static func runBoundedBatch(
        fileIDs: [String],
        maxConcurrency: Int,
        operation: @escaping @Sendable (String) async throws -> Void
    ) async -> CloudBatchOpResult {
        guard !fileIDs.isEmpty else {
            return CloudBatchOpResult(succeededIDs: [], lastError: nil)
        }
        let cap = max(1, min(maxConcurrency, fileIDs.count))
        return await withTaskGroup(of: (Int, String, FileOpError?).self) { group in
            var nextIndex = 0
            while nextIndex < cap {
                let idx = nextIndex
                let fileID = fileIDs[idx]
                nextIndex += 1
                group.addTask {
                    do {
                        try await operation(fileID)
                        return (idx, fileID, nil)
                    } catch let err as FileOpError {
                        return (idx, fileID, err)
                    } catch {
                        return (idx, fileID, FileOpError.from(error, action: "批量处理云端项目"))
                    }
                }
            }

            var outcomes: [(Int, String, FileOpError?)] = []
            outcomes.reserveCapacity(fileIDs.count)

            while let outcome = await group.next() {
                outcomes.append(outcome)
                if nextIndex < fileIDs.count {
                    let idx = nextIndex
                    let fileID = fileIDs[idx]
                    nextIndex += 1
                    group.addTask {
                        do {
                            try await operation(fileID)
                            return (idx, fileID, nil)
                        } catch let err as FileOpError {
                            return (idx, fileID, err)
                        } catch {
                            return (idx, fileID, FileOpError.from(error, action: "批量处理云端项目"))
                        }
                    }
                }
            }

            outcomes.sort { $0.0 < $1.0 }
            var succeededIDs: [String] = []
            succeededIDs.reserveCapacity(outcomes.count)
            var lastError: FileOpError?
            for (_, fileID, err) in outcomes {
                if let err {
                    lastError = err
                } else {
                    succeededIDs.append(fileID)
                }
            }
            return CloudBatchOpResult(succeededIDs: succeededIDs, lastError: lastError)
        }
    }

    private nonisolated static func runPan123ChunkedBatch(
        fileIDs: [String],
        chunkSize: Int,
        operation: @escaping @Sendable ([String]) async throws -> Void
    ) async -> CloudBatchOpResult {
        guard !fileIDs.isEmpty else {
            return CloudBatchOpResult(succeededIDs: [], lastError: nil)
        }
        let step = max(1, chunkSize)
        var succeededIDs: [String] = []
        succeededIDs.reserveCapacity(fileIDs.count)
        var lastError: FileOpError?
        for start in stride(from: 0, to: fileIDs.count, by: step) {
            let chunk = Array(fileIDs[start..<min(start + step, fileIDs.count)])
            do {
                try await operation(chunk)
                succeededIDs.append(contentsOf: chunk)
            } catch let err as FileOpError {
                lastError = err
            } catch {
                lastError = FileOpError.from(error, action: "批量处理云端项目")
            }
        }
        return CloudBatchOpResult(succeededIDs: succeededIDs, lastError: lastError)
    }

    // MARK: - 下载 / 上传 / 本地物化缓存

    public func resolvedDownloadFilename(account: CloudDriveAccount, entry: FileEntry) -> String {
        Self.resolvedDownloadFilename(provider: account.provider, entry: entry)
    }

    private nonisolated static func resolvedDownloadFilename(provider: CloudProviderKind, entry: FileEntry) -> String {
        let safeBase = Self.sanitizeDownloadFilename(entry.name)
        let resolved: String
        switch provider {
        case .googleDrive:
            resolved = GoogleDriveClient.resolvedExportFilename(name: safeBase, mimeType: entry.mimeType)
        case .cloud123, .dropbox, .oneDrive:
            resolved = safeBase
        }
        return Self.sanitizeDownloadFilename(resolved)
    }

    private nonisolated static func sanitizeDownloadFilename(_ raw: String) -> String {
        let cleaned =
            raw
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "untitled"
        }
        return cleaned
    }

    nonisolated public static func sanitizedRelativeURL(
        under destination: URL,
        relativeSegments: [String]
    ) -> URL? {
        guard !relativeSegments.isEmpty else { return nil }
        let resolvedRoot = destination.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = resolvedRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var target = resolvedRoot
        for rawSegment in relativeSegments {
            let trimmed = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty
                || trimmed == "."
                || trimmed == ".."
                || trimmed.contains("/")
                || trimmed.contains("\\")
                || trimmed.contains("\0")
            {
                return nil
            }
            target.appendPathComponent(trimmed, isDirectory: false)
        }
        let resolvedTargetPath = target.standardizedFileURL.path
        guard resolvedTargetPath.hasPrefix(rootPrefix) else {
            return nil
        }
        return target
    }

    private struct DownloadPlanQueueItem: Sendable {
        let folderID: String
        let parentSegments: [String]
        let pathKey: [Int]
    }

    private struct DownloadPlanListResult: Sendable {
        let parentSegments: [String]
        let pathKey: [Int]
        let listing: Result<[FileEntry], FileOpError>
    }

    internal struct LocalUploadFolderSpec: Sendable {
        let nodeID: Int
        let parentNodeID: Int?
        let name: String
        let directFiles: [URL]
    }

    internal struct LocalUploadTreeSnapshot: Sendable {
        let rootFiles: [URL]
        let levels: [[LocalUploadFolderSpec]]
    }

    private struct LocalDirectoryScanError: Error, Sendable {
        let folderName: String
        let underlyingError: any Error
    }

    private nonisolated static func isPathKeyLess(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        let count = min(lhs.count, rhs.count)
        for idx in 0..<count {
            if lhs[idx] != rhs[idx] {
                return lhs[idx] < rhs[idx]
            }
        }
        return lhs.count < rhs.count
    }

    public func collectRecursiveDownloadPlan(
        account: CloudDriveAccount,
        entries: [FileEntry],
        destinationRoot: URL,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) async -> Result<CloudDownloadPlan, FileOpError> {
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules()
        let client = backend(for: account.provider)
        return await Self.collectRecursiveDownloadPlanConcurrent(
            account: account,
            entries: entries,
            destinationRoot: destinationRoot,
            backend: client,
            cacheManager: cacheManager,
            skipRules: effectiveSkipRules,
            onItemSkipped: onItemSkipped,
            isCancelled: isCancelled
        )
    }

    private nonisolated static func collectRecursiveDownloadPlanConcurrent(
        account: CloudDriveAccount,
        entries: [FileEntry],
        destinationRoot: URL,
        backend: any CloudDriveBackend,
        cacheManager: CloudCacheManager,
        skipRules: [TransferSkipRule],
        onItemSkipped: (@Sendable () -> Void)?,
        isCancelled: @Sendable () -> Bool
    ) async -> Result<CloudDownloadPlan, FileOpError> {
        var directoryRecords: [(pathKey: [Int], url: URL)] = []
        var fileRecords: [(pathKey: [Int], entry: FileEntry, destination: URL)] = []
        var visitedFolderIDs: Set<String> = []
        var queue: [DownloadPlanQueueItem] = []
        var headIndex = 0

        func enqueueItems(_ items: [FileEntry], parentSegments: [String], parentPathKey: [Int]) -> FileOpError? {
            for (idx, entry) in items.enumerated() {
                if Task.isCancelled || isCancelled() {
                    return FileOpError(message: Self.downloadScanCancelledMessage)
                }
                if !skipRules.isEmpty {
                    let relPath = (parentSegments + [entry.name]).joined(separator: "/")
                    let candidate = TransferSkipCandidate(entry: entry, relativePath: relPath)
                    if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                        onItemSkipped?()
                        continue
                    }
                }
                let childKey = parentPathKey + [idx]
                if entry.isDirectory {
                    let folderID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                    guard !folderID.isEmpty else { continue }
                    guard visitedFolderIDs.insert(folderID).inserted else { continue }
                    let safeDirName = Self.sanitizeDownloadFilename(entry.name)
                    let nextSegments = parentSegments + [safeDirName]
                    guard let localDir = Self.sanitizedRelativeURL(under: destinationRoot, relativeSegments: nextSegments) else {
                        return FileOpError(message: "检测到不安全的云端目录名：\(entry.name)")
                    }
                    directoryRecords.append((pathKey: childKey, url: localDir))
                    queue.append(DownloadPlanQueueItem(folderID: folderID, parentSegments: nextSegments, pathKey: childKey))
                } else {
                    let safeFileName = Self.resolvedDownloadFilename(provider: account.provider, entry: entry)
                    let nextSegments = parentSegments + [safeFileName]
                    guard let localFile = Self.sanitizedRelativeURL(under: destinationRoot, relativeSegments: nextSegments) else {
                        return FileOpError(message: "检测到不安全的云端文件名：\(entry.name)")
                    }
                    fileRecords.append((pathKey: childKey, entry: entry, destination: localFile))
                }
            }
            return nil
        }

        if let initialError = enqueueItems(entries, parentSegments: [], parentPathKey: []) {
            return .failure(initialError)
        }

        if headIndex < queue.count {
            let workerLimit = max(1, Self.metadataConcurrencyLimit(for: account.provider))
            let scanError: FileOpError? = await withTaskGroup(of: DownloadPlanListResult.self) { group in
                var inFlight = 0

                while true {
                    while inFlight < workerLimit,
                        headIndex < queue.count,
                        !Task.isCancelled,
                        !isCancelled()
                    {
                        let next = queue[headIndex]
                        headIndex += 1
                        if headIndex >= 256 && headIndex * 2 >= queue.count {
                            queue.removeFirst(headIndex)
                            headIndex = 0
                        }
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return DownloadPlanListResult(
                                    parentSegments: next.parentSegments,
                                    pathKey: next.pathKey,
                                    listing: .failure(FileOpError(message: Self.downloadScanCancelledMessage))
                                )
                            }
                            let listing = await Self.listDirectoryDirect(
                                account: account,
                                folderID: next.folderID,
                                backend: backend,
                                cacheManager: cacheManager
                            )
                            return DownloadPlanListResult(
                                parentSegments: next.parentSegments,
                                pathKey: next.pathKey,
                                listing: listing
                            )
                        }
                    }

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.downloadScanCancelledMessage)
                    }

                    guard let taskResult = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.downloadScanCancelledMessage)
                    }

                    switch taskResult.listing {
                    case .failure(let err):
                        group.cancelAll()
                        return err
                    case .success(let children):
                        if let err = enqueueItems(
                            children,
                            parentSegments: taskResult.parentSegments,
                            parentPathKey: taskResult.pathKey
                        ) {
                            group.cancelAll()
                            return err
                        }
                    }
                }

                return nil
            }
            if let scanError {
                return .failure(scanError)
            }
        }

        directoryRecords.sort { Self.isPathKeyLess($0.pathKey, $1.pathKey) }
        fileRecords.sort { Self.isPathKeyLess($0.pathKey, $1.pathKey) }
        return .success(
            CloudDownloadPlan(
                directoriesToCreate: directoryRecords.map(\.url),
                files: fileRecords.map { (entry: $0.entry, destination: $0.destination) }
            )
        )
    }

    nonisolated internal static func scanLocalUploadTree(
        localURLs: [URL],
        onDirectoryEnumerated: (@Sendable (URL, Bool) -> Void)? = nil,
        skipRules: [TransferSkipRule] = [],
        onItemSkipped: (@Sendable () -> Void)? = nil
    ) async throws -> LocalUploadTreeSnapshot {
        let cancelFlag = LockedCancelFlag()
        return try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing {
                let fm = FileManager.default
                var rootFiles: [URL] = []
                var levels: [[LocalUploadFolderSpec]] = []
                var pendingDirs: [(url: URL, parentNodeID: Int?, depth: Int, relativePrefix: String)] = []
                var nextNodeID = 0

                for url in localURLs {
                    if cancelFlag.isCancelled {
                        throw CancellationError()
                    }
                    guard url.isFileURL else { continue }
                    let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                    if rv?.isSymbolicLink == true {
                        continue
                    }
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                    let itemName = url.lastPathComponent
                    if !skipRules.isEmpty {
                        let candidate = TransferSkipCandidate(
                            name: itemName,
                            relativePath: itemName,
                            isDirectory: isDir.boolValue,
                            fileSize: isDir.boolValue ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                            modificationDate: rv?.contentModificationDate
                        )
                        if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                            onItemSkipped?()
                            continue
                        }
                    }
                    if !isDir.boolValue {
                        rootFiles.append(url)
                    } else {
                        pendingDirs.append((url: url, parentNodeID: nil, depth: 0, relativePrefix: itemName))
                    }
                }

                var headIndex = 0
                while headIndex < pendingDirs.count {
                    if cancelFlag.isCancelled {
                        throw CancellationError()
                    }
                    let current = pendingDirs[headIndex]
                    headIndex += 1
                    onDirectoryEnumerated?(current.url, Thread.isMainThread)

                    let myNodeID = nextNodeID
                    nextNodeID += 1

                    let children: [URL]
                    do {
                        children = try fm.contentsOfDirectory(
                            at: current.url,
                            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                            options: []
                        )
                    } catch {
                        throw LocalDirectoryScanError(folderName: current.url.lastPathComponent, underlyingError: error)
                    }

                    let sortedChildren = children.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    var directFiles: [URL] = []
                    for child in sortedChildren {
                        if cancelFlag.isCancelled {
                            throw CancellationError()
                        }
                        guard child.isFileURL else { continue }
                        let childRV = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                        if childRV?.isSymbolicLink == true {
                            continue
                        }
                        var childIsDir: ObjCBool = false
                        guard fm.fileExists(atPath: child.path, isDirectory: &childIsDir) else { continue }
                        let childName = child.lastPathComponent
                        let childRel = current.relativePrefix.isEmpty ? childName : "\(current.relativePrefix)/\(childName)"
                        if !skipRules.isEmpty {
                            let candidate = TransferSkipCandidate(
                                name: childName,
                                relativePath: childRel,
                                isDirectory: childIsDir.boolValue,
                                fileSize: childIsDir.boolValue ? nil : childRV?.fileSize.map { Int64(max(0, $0)) },
                                modificationDate: childRV?.contentModificationDate
                            )
                            if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                                onItemSkipped?()
                                continue
                            }
                        }
                        if !childIsDir.boolValue {
                            directFiles.append(child)
                        } else {
                            pendingDirs.append((url: child, parentNodeID: myNodeID, depth: current.depth + 1, relativePrefix: childRel))
                        }
                    }

                    while levels.count <= current.depth {
                        levels.append([])
                    }
                    levels[current.depth].append(
                        LocalUploadFolderSpec(
                            nodeID: myNodeID,
                            parentNodeID: current.parentNodeID,
                            name: current.url.lastPathComponent,
                            directFiles: directFiles
                        )
                    )
                }

                return LocalUploadTreeSnapshot(rootFiles: rootFiles, levels: levels)
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    public func uploadDirectoryTree(
        account: CloudDriveAccount,
        localURLs: [URL],
        parentFolderID: String,
        taskQueue: TaskQueue = .shared,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) async -> Result<(foldersCreated: Int, filesEnqueued: Int), FileOpError> {
        if Task.isCancelled || isCancelled() {
            return .failure(FileOpError(message: Self.uploadCancelledMessage))
        }

        let rootTargetID = parentFolderID.isEmpty ? account.rootFolderID : parentFolderID
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules()
        let snapshot: LocalUploadTreeSnapshot
        do {
            snapshot = try await Self.scanLocalUploadTree(
                localURLs: localURLs,
                onDirectoryEnumerated: nil,
                skipRules: effectiveSkipRules,
                onItemSkipped: onItemSkipped
            )
        } catch is CancellationError {
            return .failure(FileOpError(message: Self.uploadCancelledMessage))
        } catch let scanErr as LocalDirectoryScanError {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: scanErr.underlyingError,
                    action: String(
                        format: GotooL10n.text("cloud.action.readLocalDirFormat", defaultValue: "Read local folder %@"),
                        scanErr.folderName
                    )
                )
            )
        } catch {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: String(
                        format: GotooL10n.text("cloud.action.readLocalDirFormat", defaultValue: "Read local folder %@"),
                        ""
                    )
                )
            )
        }

        if Task.isCancelled || isCancelled() {
            return .failure(FileOpError(message: Self.uploadCancelledMessage))
        }

        var foldersCreated = 0
        var filesEnqueued = 0

        if !snapshot.rootFiles.isEmpty {
            var wasCancelled = false
            taskQueue.performBatchUpdates {
                for fileURL in snapshot.rootFiles {
                    if Task.isCancelled || isCancelled() {
                        wasCancelled = true
                        break
                    }
                    uploadWithTaskQueue(
                        account: account,
                        localURL: fileURL,
                        parentFolderID: rootTargetID,
                        taskQueue: taskQueue
                    )
                    filesEnqueued += 1
                }
            }
            if wasCancelled {
                return .failure(FileOpError(message: Self.uploadCancelledMessage))
            }
        }

        var remoteIDByNodeID: [Int: String] = [:]
        let metadataLimit = Self.metadataConcurrencyLimit(for: account.provider)
        let client = backend(for: account.provider)

        for level in snapshot.levels {
            if Task.isCancelled || isCancelled() {
                return .failure(FileOpError(message: Self.uploadCancelledMessage))
            }
            guard !level.isEmpty else { continue }

            let workerCap = max(1, min(metadataLimit, level.count))
            let resolvedParentIDs = remoteIDByNodeID
            let levelError: FileOpError? = await withTaskGroup(
                of: (LocalUploadFolderSpec, Result<FileEntry, FileOpError>).self
            ) { group in
                var nextIndex = 0
                var inFlight = 0

                while true {
                    while inFlight < workerCap,
                        nextIndex < level.count,
                        !Task.isCancelled,
                        !isCancelled()
                    {
                        let spec = level[nextIndex]
                        nextIndex += 1
                        let remoteParentID = spec.parentNodeID.flatMap { resolvedParentIDs[$0] } ?? rootTargetID
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return (spec, .failure(FileOpError(message: Self.uploadCancelledMessage)))
                            }
                            let res = await Self.createFolderDirect(
                                account: account,
                                parentFolderID: remoteParentID,
                                name: spec.name,
                                backend: client
                            )
                            return (spec, res)
                        }
                    }

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.uploadCancelledMessage)
                    }

                    guard let (spec, res) = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return FileOpError(message: Self.uploadCancelledMessage)
                    }

                    switch res {
                    case .failure(let err):
                        group.cancelAll()
                        return err
                    case .success(let createdFolder):
                        let createdID = createdFolder.remoteID ?? CloudLocationURL.parse(createdFolder.url)?.remoteID ?? ""
                        guard !createdID.isEmpty else {
                            group.cancelAll()
                            return FileOpError(message: "创建云端目录失败：\(spec.name)")
                        }
                        remoteIDByNodeID[spec.nodeID] = createdID
                        foldersCreated += 1
                        if !spec.directFiles.isEmpty {
                            var wasCancelled = false
                            taskQueue.performBatchUpdates {
                                for fileURL in spec.directFiles {
                                    if Task.isCancelled || isCancelled() {
                                        wasCancelled = true
                                        break
                                    }
                                    uploadWithTaskQueue(
                                        account: account,
                                        localURL: fileURL,
                                        parentFolderID: createdID,
                                        taskQueue: taskQueue
                                    )
                                    filesEnqueued += 1
                                }
                            }
                            if wasCancelled {
                                group.cancelAll()
                                return FileOpError(message: Self.uploadCancelledMessage)
                            }
                        }
                    }
                }

                return nil
            }

            if let levelError {
                return .failure(levelError)
            }
        }

        return .success((foldersCreated: foldersCreated, filesEnqueued: filesEnqueued))
    }

    public func cachedFileURL(account: CloudDriveAccount, entry: FileEntry) -> URL {
        let remoteID = entry.remoteID ?? entry.url.lastPathComponent
        let filename = resolvedDownloadFilename(account: account, entry: entry)
        return cacheManager.cachedFileURL(accountID: account.id, remoteID: remoteID, filename: filename)
    }

    public func isMaterialized(account: CloudDriveAccount, entry: FileEntry) -> Bool {
        let remoteID = entry.remoteID ?? entry.url.lastPathComponent
        let filename = resolvedDownloadFilename(account: account, entry: entry)
        return cacheManager.isMaterialized(accountID: account.id, remoteID: remoteID, filename: filename)
    }

    public func downloadFile(
        account: CloudDriveAccount,
        fileID: String,
        filename: String,
        mimeType: String? = nil,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> OpResult {
        await backend(for: account.provider).downloadFile(
            account: account,
            fileID: fileID,
            filename: filename,
            mimeType: mimeType,
            to: destination,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public func uploadFile(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String? = nil,
        mimeType: String? = nil,
        existingFileID: String? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> Result<FileEntry, FileOpError> {
        if account.provider == .googleDrive {
            return await googleClient.uploadFile(
                account: account,
                localURL: localURL,
                parentFolderID: parentFolderID,
                filename: filename,
                mimeType: mimeType,
                existingFileID: existingFileID,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        }
        return await backend(for: account.provider).uploadFile(
            account: account,
            localURL: localURL,
            parentFolderID: parentFolderID,
            filename: filename,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public func materializeToCache(
        account: CloudDriveAccount,
        entry: FileEntry,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> Result<URL, FileOpError> {
        guard !entry.isDirectory else {
            return .failure(FileOpError(message: "无法直接缓存文件夹"))
        }
        let remoteID = entry.remoteID ?? entry.url.lastPathComponent
        let resolvedName = resolvedDownloadFilename(account: account, entry: entry)
        let cacheURL = cacheManager.cachedFileURL(accountID: account.id, remoteID: remoteID, filename: resolvedName)
        if cacheManager.isMaterialized(accountID: account.id, remoteID: remoteID, filename: resolvedName) {
            let size = cacheManager.cachedSizeOnDisk(accountID: account.id, remoteID: remoteID, filename: resolvedName) ?? 0
            onProgress(1.0, size, size)
            return .success(cacheURL)
        }

        let res = await downloadFile(
            account: account,
            fileID: remoteID,
            filename: entry.name,
            mimeType: entry.mimeType,
            to: cacheURL,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
        switch res {
        case .success:
            return .success(cacheURL)
        case .failure(let err):
            return .failure(err)
        }
    }

    @discardableResult
    public func evictFromCache(accountID: UUID, remoteID: String) -> OpResult {
        do {
            try cacheManager.evict(accountID: accountID, remoteID: remoteID)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "清理云盘本地缓存"))
        }
    }

    // MARK: - TaskQueue 异步传输集成

    @discardableResult
    public func downloadWithTaskQueue(
        account: CloudDriveAccount,
        entry: FileEntry,
        to destination: URL,
        taskQueue: TaskQueue = .shared
    ) -> TaskQueue.TaskItem {
        let remoteID = entry.remoteID ?? entry.url.lastPathComponent
        let filename = entry.name
        let mimeType = entry.mimeType
        let client = backend(for: account.provider)

        let taskTitle = "云端下载 \(filename)"
        let spec = PersistedTransferSpec(
            kind: .download,
            title: taskTitle,
            destinationPath: destination.path,
            cloudAccountID: account.id,
            remoteTargetKind: .cloudDownload,
            remoteSourcePaths: [remoteID],
            remoteFilename: filename,
            remoteMimeType: mimeType
        )
        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: taskTitle,
            destination: destination,
            persistedSpec: spec
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            return await client.downloadFile(
                account: account,
                fileID: remoteID,
                filename: filename,
                mimeType: mimeType,
                to: destination,
                onProgress: report,
                onTaskCreated: onTask
            )
        }
    }

    @discardableResult
    public func materializeWithTaskQueue(
        account: CloudDriveAccount,
        entry: FileEntry,
        taskQueue: TaskQueue = .shared
    ) -> TaskQueue.TaskItem {
        let remoteID = entry.remoteID ?? entry.url.lastPathComponent
        let resolvedName = resolvedDownloadFilename(account: account, entry: entry)
        let cacheURL = cacheManager.cachedFileURL(accountID: account.id, remoteID: remoteID, filename: resolvedName)
        let filename = entry.name
        let mimeType = entry.mimeType
        let client = backend(for: account.provider)

        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "下载到本地 \(filename)",
            destination: cacheURL
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            return await client.downloadFile(
                account: account,
                fileID: remoteID,
                filename: filename,
                mimeType: mimeType,
                to: cacheURL,
                onProgress: report,
                onTaskCreated: onTask
            )
        }
    }

    @discardableResult
    public func uploadWithTaskQueue(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String? = nil,
        taskQueue: TaskQueue = .shared
    ) -> TaskQueue.TaskItem {
        let displayName = filename ?? localURL.lastPathComponent
        let destVirtualURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: parentFolderID)
        let client = backend(for: account.provider)

        let taskTitle = "上传到 \(account.displayName)：\(displayName)"
        let spec = PersistedTransferSpec(
            kind: .upload,
            title: taskTitle,
            sourcePaths: [localURL.path],
            destinationPath: destVirtualURL.absoluteString,
            cloudAccountID: account.id,
            remoteTargetKind: .cloudUpload,
            remoteDestinationPath: parentFolderID,
            remoteFilename: filename
        )
        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .upload,
            title: taskTitle,
            destination: destVirtualURL,
            persistedSpec: spec
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            let res = await client.uploadFile(
                account: account,
                localURL: localURL,
                parentFolderID: parentFolderID,
                filename: filename,
                onProgress: report,
                onTaskCreated: onTask
            )
            return res.map { _ in () }
        }
    }

    internal nonisolated static func makeTaskCancelBridge(for taskItem: TaskQueue.TaskItem) -> @Sendable (URLSessionTask) -> Void {
        let box = LockedActiveSessionTaskBox()
        let baseCancelHook = taskItem.cancelHook
        taskItem.cancelHook = {
            baseCancelHook?()
            box.cancel()
        }
        let basePauseHook = taskItem.pauseHook
        taskItem.pauseHook = {
            basePauseHook?()
            box.suspend()
        }
        let baseResumeHook = taskItem.resumeHook
        taskItem.resumeHook = {
            baseResumeHook?()
            box.resume()
        }
        if taskItem.isCancelled {
            box.cancel()
        } else if taskItem.isPaused {
            box.suspend()
        }
        return { sessionTask in
            box.set(sessionTask)
            if taskItem.isCancelled {
                sessionTask.cancel()
            } else if taskItem.isPaused {
                sessionTask.suspend()
            }
        }
    }

    // MARK: - 认证流程与账号登出

    public func beginGoogleOAuthPKCE(
        clientID: String,
        redirectURI: String,
        scope: String = GoogleDriveClient.defaultScope
    ) throws -> (authURL: URL, codeVerifier: String, state: String) {
        let verifier = GoogleDriveClient.generateCodeVerifier()
        let challenge = GoogleDriveClient.codeChallenge(for: verifier)
        let state = UUID().uuidString
        let url = try googleClient.buildAuthorizationURL(
            clientID: clientID,
            redirectURI: redirectURI,
            codeChallenge: challenge,
            state: state,
            scope: scope
        )
        return (url, verifier, state)
    }

    public func authenticateGoogleDrive(
        account: CloudDriveAccount,
        clientID: String,
        clientSecret: String? = nil,
        timeout: TimeInterval = 180,
        openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async -> Result<CloudOAuthToken, FileOpError> {
        let listener = LoopbackOAuthListener()
        do {
            let redirectURL = try await listener.start()
            let redirectURI = redirectURL.absoluteString
            let pkce = try beginGoogleOAuthPKCE(clientID: clientID, redirectURI: redirectURI)
            guard openBrowser(pkce.authURL) else {
                listener.stop()
                return .failure(FileOpError(message: "无法打开系统浏览器进行 Google 授权"))
            }
            let code = try await listener.waitForCallback(expectedState: pkce.state, timeout: timeout)
            let token = try await googleClient.exchangeAuthorizationCode(
                account: account,
                code: code,
                clientID: clientID,
                redirectURI: redirectURI,
                codeVerifier: pkce.codeVerifier,
                clientSecret: clientSecret
            )
            return .success(token)
        } catch let err as FileOpError {
            listener.stop()
            return .failure(err)
        } catch {
            listener.stop()
            return .failure(FileOpError.from(error, action: "登录 Google Drive"))
        }
    }

    @discardableResult
    public func saveGoogleDirectToken(
        account: CloudDriveAccount,
        accessToken: String,
        refreshToken: String? = nil,
        clientSecret: String? = nil
    ) -> Bool {
        let cleanAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccess.isEmpty else { return false }
        let cleanRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = CloudOAuthToken(
            accessToken: cleanAccess,
            refreshToken: (cleanRefresh?.isEmpty == false) ? cleanRefresh : nil,
            expiresAt: nil,
            tokenType: "Bearer"
        )
        let savedToken = googleClient.saveToken(token, accountID: account.id)
        let savedSecret = googleClient.saveClientSecret(clientSecret, accountID: account.id)
        return savedToken && savedSecret
    }

    public func authenticatePan123(
        account: CloudDriveAccount,
        clientID: String,
        clientSecret: String
    ) async -> Result<CloudOAuthToken, FileOpError> {
        do {
            let token = try await pan123Client.authenticateWithCredentials(
                account: account,
                clientID: clientID,
                clientSecret: clientSecret
            )
            return .success(token)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("cloud.action.signInPan123", defaultValue: "Sign in to 123Pan")
                )
            )
        }
    }

    @discardableResult
    public func savePan123DirectToken(
        account: CloudDriveAccount,
        accessToken: String
    ) -> Bool {
        let cleanAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccess.isEmpty else { return false }
        let token = CloudOAuthToken(accessToken: cleanAccess, refreshToken: nil, expiresAt: nil, tokenType: "Bearer")
        return pan123Client.saveToken(token, accountID: account.id)
    }

    @discardableResult
    public func saveDirectAccessToken(
        account: CloudDriveAccount,
        accessToken: String,
        refreshToken: String? = nil,
        clientSecret: String? = nil
    ) -> Bool {
        let cleanAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccess.isEmpty else { return false }
        let cleanRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = CloudOAuthToken(
            accessToken: cleanAccess,
            refreshToken: (cleanRefresh?.isEmpty == false) ? cleanRefresh : nil,
            expiresAt: nil,
            tokenType: "Bearer"
        )
        switch account.provider {
        case .dropbox:
            _ = dropboxClient.saveClientSecret(clientSecret, accountID: account.id)
            return dropboxClient.saveToken(token, accountID: account.id)
        case .oneDrive:
            _ = oneDriveClient.saveClientSecret(clientSecret, accountID: account.id)
            return oneDriveClient.saveToken(token, accountID: account.id)
        case .googleDrive:
            _ = googleClient.saveClientSecret(clientSecret, accountID: account.id)
            return googleClient.saveToken(token, accountID: account.id)
        case .cloud123:
            return pan123Client.saveToken(token, accountID: account.id)
        }
    }

    public func authenticateDropboxWithOAuth(
        account: CloudDriveAccount,
        clientID: String,
        clientSecret: String?,
        preferredPort: UInt16? = LoopbackOAuthListener.defaultFixedPort,
        openURL: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async -> Result<CloudOAuthToken, FileOpError> {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "cloud.dropbox.error.missingClientID",
                        defaultValue: "Dropbox App Key (Client ID) is required to sign in."
                    )
                )
            )
        }
        let listener = LoopbackOAuthListener(providerDisplayName: "Dropbox")
        defer { listener.stop() }
        do {
            let redirectURL = try await listener.start(preferredPort: preferredPort)
            let verifier = CloudOAuthHelper.generateCodeVerifier()
            let challenge = CloudOAuthHelper.codeChallengeS256(for: verifier)
            let state = CloudOAuthHelper.generateState()
            let authURL = try dropboxClient.buildAuthorizationURL(
                clientID: cleanID,
                redirectURI: redirectURL.absoluteString,
                codeChallenge: challenge,
                state: state
            )
            guard openURL(authURL) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.browserOpenFailed",
                            defaultValue: "Unable to open the default browser for OAuth sign-in."
                        )
                    )
                )
            }
            let code = try await listener.waitForCallback(expectedState: state)
            let token = try await dropboxClient.exchangeAuthorizationCode(
                code: code,
                clientID: cleanID,
                clientSecret: clientSecret,
                redirectURI: redirectURL.absoluteString,
                codeVerifier: verifier
            )
            _ = dropboxClient.saveClientSecret(clientSecret, accountID: account.id)
            _ = dropboxClient.saveToken(token, accountID: account.id)
            return .success(token)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "Dropbox OAuth"))
        }
    }

    public func authenticateOneDriveWithOAuth(
        account: CloudDriveAccount,
        clientID: String,
        clientSecret: String?,
        preferredPort: UInt16? = LoopbackOAuthListener.defaultFixedPort,
        openURL: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async -> Result<CloudOAuthToken, FileOpError> {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "cloud.onedrive.error.missingClientID",
                        defaultValue: "OneDrive Application (Client) ID is required to sign in."
                    )
                )
            )
        }
        let listener = LoopbackOAuthListener(providerDisplayName: "OneDrive")
        defer { listener.stop() }
        do {
            let redirectURL = try await listener.start(preferredPort: preferredPort)
            let verifier = CloudOAuthHelper.generateCodeVerifier()
            let challenge = CloudOAuthHelper.codeChallengeS256(for: verifier)
            let state = CloudOAuthHelper.generateState()
            let authURL = try oneDriveClient.buildAuthorizationURL(
                clientID: cleanID,
                redirectURI: redirectURL.absoluteString,
                codeChallenge: challenge,
                state: state
            )
            guard openURL(authURL) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.browserOpenFailed",
                            defaultValue: "Unable to open the default browser for OAuth sign-in."
                        )
                    )
                )
            }
            let code = try await listener.waitForCallback(expectedState: state)
            let token = try await oneDriveClient.exchangeAuthorizationCode(
                code: code,
                clientID: cleanID,
                clientSecret: clientSecret,
                redirectURI: redirectURL.absoluteString,
                codeVerifier: verifier
            )
            _ = oneDriveClient.saveClientSecret(clientSecret, accountID: account.id)
            _ = oneDriveClient.saveToken(token, accountID: account.id)
            return .success(token)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "OneDrive OAuth"))
        }
    }

    public func hasCredentialsOrToken(for account: CloudDriveAccount) -> Bool {
        if account.provider == .cloud123 {
            return pan123Client.loadToken(accountID: account.id) != nil
                || pan123Client.loadCredentials(accountID: account.id) != nil
        }
        return backend(for: account.provider).loadToken(accountID: account.id) != nil
    }

    public func signOutAccount(_ account: CloudDriveAccount) {
        backend(for: account.provider).deleteSecrets(accountID: account.id)
        try? cacheManager.evictAll(accountID: account.id)
    }
}

private final class LockedCancelFlag: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }
}

internal final class LockedActiveSessionTaskBox: Sendable {
    private struct WeakTaskBox: @unchecked Sendable {
        weak var task: URLSessionTask?
    }

    private struct State: Sendable {
        var tasks: [ObjectIdentifier: WeakTaskBox] = [:]
        var cancelled = false
        var paused = false

        mutating func pruneReleasedTasks() {
            tasks = tasks.filter { $0.value.task != nil }
        }

        func liveTasks() -> [URLSessionTask] {
            tasks.values.compactMap(\.task)
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ task: URLSessionTask) {
        let (shouldCancel, shouldSuspend) = state.withLock { state -> (Bool, Bool) in
            state.pruneReleasedTasks()
            state.tasks[ObjectIdentifier(task)] = WeakTaskBox(task: task)
            return (state.cancelled, state.paused)
        }
        if shouldCancel {
            task.cancel()
        } else if shouldSuspend {
            task.suspend()
        }
    }

    func suspend() {
        let tasks = state.withLock { state -> [URLSessionTask] in
            state.pruneReleasedTasks()
            if !state.cancelled {
                state.paused = true
            }
            return state.liveTasks()
        }
        for task in tasks {
            task.suspend()
        }
    }

    func resume() {
        let tasks = state.withLock { state -> [URLSessionTask] in
            state.pruneReleasedTasks()
            state.paused = false
            return state.cancelled ? [] : state.liveTasks()
        }
        for task in tasks {
            task.resume()
        }
    }

    func cancel() {
        let tasks = state.withLock { state -> [URLSessionTask] in
            state.pruneReleasedTasks()
            state.cancelled = true
            state.paused = false
            let active = state.liveTasks()
            state.tasks.removeAll()
            return active
        }
        for task in tasks {
            task.cancel()
        }
    }
}

/// 远程/云端传输前冲突解析规划器：根据用户冲突策略与目标已有项目列表生成安全的最终传输计划。
public enum RemoteTransferConflictPlanner {

    public struct PlannedItem<Item: Sendable>: Sendable {
        public let item: Item
        public let resolvedName: String
        public let policy: ConflictPolicy

        public init(item: Item, resolvedName: String, policy: ConflictPolicy) {
            self.item = item
            self.resolvedName = resolvedName
            self.policy = policy
        }
    }

    public static func uniqueRemoteName(_ name: String, existingNames: Set<String>) -> String {
        if !existingNames.contains(name) {
            return name
        }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var index = 1
        while true {
            let candidate = "\(base) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
            if !existingNames.contains(candidate) {
                return candidate
            }
            index += 1
        }
    }

    public static func uniqueRemoteCopyName(
        _ name: String,
        existingNames: Set<String>,
        isDirectory: Bool = false,
        copySuffix: String = GotooL10n.text("fileService.copySuffix", defaultValue: "copy")
    ) -> String {
        let ext: String
        let base: String
        if isDirectory {
            ext = ""
            base = name
        } else {
            let rawExt = (name as NSString).pathExtension
            let rawBase = rawExt.isEmpty ? name : (name as NSString).deletingPathExtension
            if rawExt.isEmpty || rawBase.isEmpty {
                ext = ""
                base = name
            } else {
                ext = rawExt
                base = rawBase
            }
        }
        let firstAlt = "\(base) \(copySuffix)" + (ext.isEmpty ? "" : ".\(ext)")
        if !existingNames.contains(firstAlt) {
            return firstAlt
        }
        var index = 2
        while true {
            let candidate = "\(base) \(copySuffix) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
            if !existingNames.contains(candidate) {
                return candidate
            }
            index += 1
        }
    }

    /// 返回 `nil` 表示用户在冲突弹窗中点击了「取消」并中止整批传输。
    @MainActor
    public static func resolve<Item: Sendable>(
        items: [Item],
        nameForItem: (Item) -> String,
        entryForItem: (Item) -> FileEntry,
        existingByName: [String: FileEntry],
        policyOption: ConflictPolicyOption,
        allowResume: Bool = false,
        askHandler: ((FileEntry, FileEntry, Int, Bool) -> (decision: ConflictDecision, applyToAll: Bool))? = nil
    ) -> [PlannedItem<Item>]? {
        guard !items.isEmpty else { return [] }
        var reservedNames = Set(existingByName.keys)
        let conflictingCount = items.filter { existingByName[nameForItem($0)] != nil }.count
        var remainingConflicts = max(0, conflictingCount - 1)
        var cachedApplyAll: ConflictPolicy?
        var planned: [PlannedItem<Item>] = []
        planned.reserveCapacity(items.count)

        let prompt: (FileEntry, FileEntry, Int, Bool) -> (decision: ConflictDecision, applyToAll: Bool) =
            askHandler ?? { _, _, _, _ in (.keepBoth, false) }

        for item in items {
            let rawName = nameForItem(item)
            guard let existing = existingByName[rawName] else {
                reservedNames.insert(rawName)
                planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .overwrite))
                continue
            }

            let srcEntry = entryForItem(item)
            let policy: ConflictPolicy
            if let fixed = policyOption.directPolicy {
                policy = fixed
            } else if let cached = cachedApplyAll {
                policy = cached
            } else {
                let allowMerge = srcEntry.isDirectory && existing.isDirectory
                let response = prompt(srcEntry, existing, remainingConflicts, allowMerge)
                guard let chosen = conflictPolicy(for: response.decision) else {
                    return nil
                }
                if response.applyToAll {
                    cachedApplyAll = chosen
                }
                policy = chosen
            }
            remainingConflicts = max(0, remainingConflicts - 1)
            appendPlannedItem(
                item,
                rawName: rawName,
                srcEntry: srcEntry,
                existing: existing,
                policy: policy,
                allowResume: allowResume,
                reservedNames: &reservedNames,
                planned: &planned
            )
        }
        return planned
    }

    /// 异步版本冲突解析（通过宿主窗口 Sheet 呈现冲突解决界面，不阻塞主事件循环）。
    @MainActor
    public static func resolveAsync<Item: Sendable>(
        in hostWindow: NSWindow? = nil,
        items: [Item],
        nameForItem: (Item) -> String,
        entryForItem: (Item) -> FileEntry,
        existingByName: [String: FileEntry],
        policyOption: ConflictPolicyOption,
        allowResume: Bool = false,
        caseInsensitiveNames: Bool = false,
        nameExists: ((String) async -> Bool)? = nil,
        askHandler: ((FileEntry, FileEntry, Int, Bool) async -> (decision: ConflictDecision, applyToAll: Bool))? = nil
    ) async -> [PlannedItem<Item>]? {
        guard !items.isEmpty else { return [] }
        let existingByNormalizedName: [String: FileEntry] =
            caseInsensitiveNames
            ? Dictionary(
                existingByName.map { (normalizedReservedName($0.key, caseInsensitive: true), $0.value) },
                uniquingKeysWith: { first, _ in first }
            )
            : [:]
        func existingEntry(for rawName: String) -> FileEntry? {
            if let exact = existingByName[rawName] {
                return exact
            }
            if caseInsensitiveNames {
                return existingByNormalizedName[normalizedReservedName(rawName, caseInsensitive: true)]
            }
            return nil
        }

        var reservedNames = Set(
            existingByName.keys.map { normalizedReservedName($0, caseInsensitive: caseInsensitiveNames) }
        )
        let conflictingCount = items.filter { existingEntry(for: nameForItem($0)) != nil }.count
        var remainingConflicts = max(0, conflictingCount - 1)
        var cachedApplyAll: ConflictPolicy?
        var planned: [PlannedItem<Item>] = []
        planned.reserveCapacity(items.count)

        let prompt: (FileEntry, FileEntry, Int, Bool) async -> (decision: ConflictDecision, applyToAll: Bool) =
            askHandler ?? { srcEntry, existingEntry, remaining, allowMerge in
                let canResume = allowResume && !srcEntry.isDirectory && !existingEntry.isDirectory
                return await ConflictResolutionWindowController.presentSheet(
                    in: hostWindow,
                    sourceEntry: srcEntry,
                    existingEntry: existingEntry,
                    remainingCount: remaining,
                    allowMerge: allowMerge,
                    allowResume: canResume,
                    movesReplacedToTrash: false
                )
            }

        for item in items {
            let rawName = nameForItem(item)
            let normalizedRawName = normalizedReservedName(rawName, caseInsensitive: caseInsensitiveNames)
            guard let existing = existingEntry(for: rawName) else {
                if reservedNames.contains(normalizedRawName) {
                    let unique = await uniqueRemoteNameAsync(
                        rawName,
                        reservedNames: reservedNames,
                        caseInsensitive: caseInsensitiveNames,
                        nameExists: nameExists
                    )
                    reservedNames.insert(normalizedReservedName(unique, caseInsensitive: caseInsensitiveNames))
                    planned.append(PlannedItem(item: item, resolvedName: unique, policy: .keepBoth))
                } else {
                    reservedNames.insert(normalizedRawName)
                    planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .overwrite))
                }
                continue
            }

            let srcEntry = entryForItem(item)
            let policy: ConflictPolicy
            if let fixed = policyOption.directPolicy {
                policy = fixed
            } else if let cached = cachedApplyAll {
                policy = cached
            } else {
                let allowMerge = srcEntry.isDirectory && existing.isDirectory
                let response = await prompt(srcEntry, existing, remainingConflicts, allowMerge)
                guard let chosen = conflictPolicy(for: response.decision) else {
                    return nil
                }
                if response.applyToAll {
                    cachedApplyAll = chosen
                }
                policy = chosen
            }
            remainingConflicts = max(0, remainingConflicts - 1)
            await appendPlannedItemAsync(
                item,
                rawName: rawName,
                srcEntry: srcEntry,
                existing: existing,
                policy: policy,
                allowResume: allowResume,
                caseInsensitiveNames: caseInsensitiveNames,
                nameExists: nameExists,
                reservedNames: &reservedNames,
                planned: &planned
            )
        }
        return planned
    }

    private static func normalizedReservedName(_ name: String, caseInsensitive: Bool) -> String {
        caseInsensitive ? name.lowercased() : name
    }

    @MainActor
    private static func uniqueRemoteNameAsync(
        _ name: String,
        reservedNames: Set<String>,
        caseInsensitive: Bool,
        nameExists: ((String) async -> Bool)?
    ) async -> String {
        func isOccupied(_ candidate: String) async -> Bool {
            let key = normalizedReservedName(candidate, caseInsensitive: caseInsensitive)
            if reservedNames.contains(key) {
                return true
            }
            if let nameExists {
                return await nameExists(candidate)
            }
            return false
        }

        if !(await isOccupied(name)) {
            return name
        }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var index = 1
        while true {
            let candidate = "\(base) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
            if !(await isOccupied(candidate)) {
                return candidate
            }
            index += 1
        }
    }

    private static func conflictPolicy(for decision: ConflictDecision) -> ConflictPolicy? {
        switch decision {
        case .cancel: return nil
        case .overwrite: return .overwrite
        case .resume: return .resume
        case .keepBoth: return .keepBoth
        case .skip: return .skip
        case .merge: return .merge
        case .overwriteIfNewer: return .overwriteIfNewer
        case .overwriteIfDifferentSize: return .overwriteIfDifferentSize
        case .overwriteIfLarger: return .overwriteIfLarger
        }
    }

    @MainActor
    private static func appendPlannedItemAsync<Item: Sendable>(
        _ item: Item,
        rawName: String,
        srcEntry: FileEntry,
        existing: FileEntry,
        policy: ConflictPolicy,
        allowResume: Bool,
        caseInsensitiveNames: Bool,
        nameExists: ((String) async -> Bool)?,
        reservedNames: inout Set<String>,
        planned: inout [PlannedItem<Item>]
    ) async {
        let resolvedPolicy = ConditionalConflictEvaluator.resolve(
            policy: policy,
            source: srcEntry,
            existing: existing
        )
        switch resolvedPolicy {
        case .skip, .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger:
            return
        case .overwrite:
            reservedNames.insert(normalizedReservedName(rawName, caseInsensitive: caseInsensitiveNames))
            planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .overwrite))
        case .resume:
            let effectivePolicy: ConflictPolicy =
                (allowResume && !srcEntry.isDirectory && !existing.isDirectory) ? .resume : .overwrite
            reservedNames.insert(normalizedReservedName(rawName, caseInsensitive: caseInsensitiveNames))
            planned.append(PlannedItem(item: item, resolvedName: rawName, policy: effectivePolicy))
        case .keepBoth:
            let unique = await uniqueRemoteNameAsync(
                rawName,
                reservedNames: reservedNames,
                caseInsensitive: caseInsensitiveNames,
                nameExists: nameExists
            )
            reservedNames.insert(normalizedReservedName(unique, caseInsensitive: caseInsensitiveNames))
            planned.append(PlannedItem(item: item, resolvedName: unique, policy: .keepBoth))
        case .merge:
            if srcEntry.isDirectory && existing.isDirectory {
                reservedNames.insert(normalizedReservedName(rawName, caseInsensitive: caseInsensitiveNames))
                planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .merge))
            } else {
                let unique = await uniqueRemoteNameAsync(
                    rawName,
                    reservedNames: reservedNames,
                    caseInsensitive: caseInsensitiveNames,
                    nameExists: nameExists
                )
                reservedNames.insert(normalizedReservedName(unique, caseInsensitive: caseInsensitiveNames))
                planned.append(PlannedItem(item: item, resolvedName: unique, policy: .keepBoth))
            }
        }
    }

    private static func appendPlannedItem<Item: Sendable>(
        _ item: Item,
        rawName: String,
        srcEntry: FileEntry,
        existing: FileEntry,
        policy: ConflictPolicy,
        allowResume: Bool,
        reservedNames: inout Set<String>,
        planned: inout [PlannedItem<Item>]
    ) {
        let resolvedPolicy = ConditionalConflictEvaluator.resolve(
            policy: policy,
            source: srcEntry,
            existing: existing
        )
        switch resolvedPolicy {
        case .skip, .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger:
            return
        case .overwrite:
            reservedNames.insert(rawName)
            planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .overwrite))
        case .resume:
            let effectivePolicy: ConflictPolicy =
                (allowResume && !srcEntry.isDirectory && !existing.isDirectory) ? .resume : .overwrite
            reservedNames.insert(rawName)
            planned.append(PlannedItem(item: item, resolvedName: rawName, policy: effectivePolicy))
        case .keepBoth:
            let unique = uniqueRemoteName(rawName, existingNames: reservedNames)
            reservedNames.insert(unique)
            planned.append(PlannedItem(item: item, resolvedName: unique, policy: .keepBoth))
        case .merge:
            if srcEntry.isDirectory && existing.isDirectory {
                reservedNames.insert(rawName)
                planned.append(PlannedItem(item: item, resolvedName: rawName, policy: .merge))
            } else {
                let unique = uniqueRemoteName(rawName, existingNames: reservedNames)
                reservedNames.insert(unique)
                planned.append(PlannedItem(item: item, resolvedName: unique, policy: .keepBoth))
            }
        }
    }
}
