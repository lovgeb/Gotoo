import AppKit
import Foundation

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
    public static let googleBatchConcurrencyLimit = 6
    public static let pan123BatchChunkSize = Pan123Client.maxBatchFileIDCount

    public let transport: any CloudHTTPTransport
    public let secretStore: any CloudSecretStore
    public let cacheManager: CloudCacheManager
    public let googleClient: GoogleDriveClient
    public let pan123Client: Pan123Client

    public init(
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        cacheManager: CloudCacheManager = CloudCacheManager(),
        retryPolicy: CloudRetryPolicy = CloudRetryPolicy(),
        googleBundledOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration = .fromBundle()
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
    }

    // MARK: - 目录浏览 / 搜索 / 配额

    public func listDirectory(account: CloudDriveAccount, folderID: String? = nil) async -> Result<[FileEntry], FileOpError> {
        let targetID = (folderID?.isEmpty == false) ? folderID! : account.rootFolderID
        do {
            switch account.provider {
            case .googleDrive:
                let items = try await googleClient.listDirectory(
                    account: account,
                    folderID: targetID,
                    cacheManager: cacheManager
                )
                return .success(items)
            case .cloud123:
                let items = try await pan123Client.listDirectory(
                    account: account,
                    parentID: targetID,
                    cacheManager: cacheManager
                )
                return .success(items)
            }
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "读取云盘目录"))
        }
    }

    public func listDirectoryPages(
        account: CloudDriveAccount,
        folderID: String? = nil
    ) -> AsyncThrowingStream<[FileEntry], Error> {
        let targetID = (folderID?.isEmpty == false) ? folderID! : account.rootFolderID
        switch account.provider {
        case .googleDrive:
            return googleClient.listDirectoryPages(
                account: account,
                folderID: targetID,
                cacheManager: cacheManager
            )
        case .cloud123:
            return Self.makePan123DirectoryStream(
                client: pan123Client,
                account: account,
                parentID: targetID,
                cacheManager: cacheManager
            )
        }
    }

    private nonisolated static func makePan123DirectoryStream(
        client: Pan123Client,
        account: CloudDriveAccount,
        parentID: String,
        cacheManager: CloudCacheManager
    ) -> AsyncThrowingStream<[FileEntry], Error> {
        AsyncThrowingStream { continuation in
            let producerTask = Task {
                do {
                    try Task.checkCancellation()
                    let items = try await client.listDirectory(
                        account: account,
                        parentID: parentID,
                        cacheManager: cacheManager
                    )
                    try Task.checkCancellation()
                    continuation.yield(items)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                producerTask.cancel()
            }
        }
    }

    public func search(account: CloudDriveAccount, query: String) async -> Result<[FileEntry], FileOpError> {
        do {
            switch account.provider {
            case .googleDrive:
                let items = try await googleClient.search(
                    account: account,
                    query: query,
                    cacheManager: cacheManager
                )
                return .success(items)
            case .cloud123:
                let items = try await pan123Client.search(
                    account: account,
                    query: query,
                    cacheManager: cacheManager
                )
                return .success(items)
            }
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "搜索云盘文件"))
        }
    }

    public func fetchQuota(account: CloudDriveAccount) async -> Result<CloudQuotaInfo, FileOpError> {
        do {
            switch account.provider {
            case .googleDrive:
                return .success(try await googleClient.fetchQuota(account: account))
            case .cloud123:
                return .success(try await pan123Client.fetchQuota(account: account))
            }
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
        do {
            switch account.provider {
            case .googleDrive:
                return .success(try await googleClient.createFolder(account: account, parentFolderID: parentFolderID, name: name))
            case .cloud123:
                return .success(try await pan123Client.createFolder(account: account, parentID: parentFolderID, name: name))
            }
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
        do {
            switch account.provider {
            case .googleDrive:
                _ = try await googleClient.rename(account: account, fileID: fileID, newName: newName)
                return .success(())
            case .cloud123:
                try await pan123Client.rename(account: account, fileID: fileID, newName: newName)
                return .success(())
            }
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
        var visited: Set<String> = []
        return await copyRecursive(
            account: account,
            entry: entry,
            sourceID: sourceID,
            toParentID: toParentID.isEmpty ? account.rootFolderID : toParentID,
            newName: newName,
            isCancelled: isCancelled,
            visitedFolderIDs: &visited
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

    private func copyRecursive(
        account: CloudDriveAccount,
        entry: FileEntry,
        sourceID: String,
        toParentID: String,
        newName: String?,
        isCancelled: @Sendable () -> Bool,
        visitedFolderIDs: inout Set<String>
    ) async -> Result<FileEntry, FileOpError> {
        if Task.isCancelled || isCancelled() {
            return .failure(FileOpError(message: "复制操作已取消"))
        }
        let targetName =
            (newName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? newName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : entry.name

        if entry.isDirectory {
            guard visitedFolderIDs.insert(sourceID).inserted else {
                return .failure(FileOpError(message: "检测到循环文件夹引用：\(entry.name)"))
            }
            let createdFolder: FileEntry
            switch await createFolder(account: account, parentFolderID: toParentID, name: targetName) {
            case .success(let folder):
                createdFolder = folder
            case .failure(let err):
                return .failure(err)
            }
            let newFolderID = createdFolder.remoteID ?? CloudLocationURL.parse(createdFolder.url)?.remoteID ?? ""
            guard !newFolderID.isEmpty else {
                return .failure(FileOpError(message: "创建目标云端文件夹失败：缺少目录 ID"))
            }
            let children: [FileEntry]
            switch await listDirectory(account: account, folderID: sourceID) {
            case .success(let list):
                children = list
            case .failure(let err):
                return .failure(err)
            }
            for child in children {
                if Task.isCancelled || isCancelled() {
                    return .failure(FileOpError(message: "复制操作已取消"))
                }
                let childID = child.remoteID ?? CloudLocationURL.parse(child.url)?.remoteID ?? ""
                guard !childID.isEmpty else { continue }
                if case .failure(let err) = await copyRecursive(
                    account: account,
                    entry: child,
                    sourceID: childID,
                    toParentID: newFolderID,
                    newName: nil,
                    isCancelled: isCancelled,
                    visitedFolderIDs: &visitedFolderIDs
                ) {
                    return .failure(err)
                }
            }
            return .success(createdFolder)
        }

        switch account.provider {
        case .googleDrive:
            do {
                let copied = try await googleClient.copy(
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
            let safeName = Self.sanitizeDownloadFilename(targetName)
            let stagingFile = tempDir.appendingPathComponent(safeName, isDirectory: false)
            let downloadRes = await downloadFile(
                account: account,
                fileID: sourceID,
                filename: entry.name,
                mimeType: entry.mimeType,
                to: stagingFile
            )
            if case .failure(let err) = downloadRes {
                return .failure(err)
            }
            if Task.isCancelled || isCancelled() {
                return .failure(FileOpError(message: "复制操作已取消"))
            }
            return await uploadFile(
                account: account,
                localURL: stagingFile,
                parentFolderID: toParentID,
                filename: targetName,
                mimeType: entry.mimeType
            )
        }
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
        case .googleDrive:
            let gClient = googleClient
            return await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: Self.googleBatchConcurrencyLimit
            ) { fileID in
                try await gClient.trash(account: account, fileID: fileID)
            }
        case .cloud123:
            let pClient = pan123Client
            return await Self.runPan123ChunkedBatch(
                fileIDs: fileIDs,
                chunkSize: Self.pan123BatchChunkSize
            ) { chunk in
                try await pClient.trash(account: account, fileIDs: chunk)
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
        case .googleDrive:
            let gClient = googleClient
            result = await Self.runBoundedBatch(
                fileIDs: fileIDs,
                maxConcurrency: Self.googleBatchConcurrencyLimit
            ) { fileID in
                try await gClient.deletePermanently(account: account, fileID: fileID)
            }
        case .cloud123:
            let pClient = pan123Client
            result = await Self.runPan123ChunkedBatch(
                fileIDs: fileIDs,
                chunkSize: Self.pan123BatchChunkSize
            ) { chunk in
                try await pClient.deletePermanently(account: account, fileIDs: chunk)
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
        let safeBase = Self.sanitizeDownloadFilename(entry.name)
        let resolved: String
        switch account.provider {
        case .googleDrive:
            resolved = GoogleDriveClient.resolvedExportFilename(name: safeBase, mimeType: entry.mimeType)
        case .cloud123:
            resolved = safeBase
        }
        return Self.sanitizeDownloadFilename(resolved)
    }

    private static func sanitizeDownloadFilename(_ raw: String) -> String {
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

    public func collectRecursiveDownloadPlan(
        account: CloudDriveAccount,
        entries: [FileEntry],
        destinationRoot: URL,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) async -> Result<CloudDownloadPlan, FileOpError> {
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules()
        var directories: [URL] = []
        var files: [(entry: FileEntry, destination: URL)] = []
        var visitedFolderIDs: Set<String> = []

        func walk(items: [FileEntry], parentSegments: [String]) async -> FileOpError? {
            for entry in items {
                if Task.isCancelled || isCancelled() {
                    return FileOpError(message: "下载扫描已取消")
                }
                if !effectiveSkipRules.isEmpty {
                    let relPath = (parentSegments + [entry.name]).joined(separator: "/")
                    let candidate = TransferSkipCandidate(entry: entry, relativePath: relPath)
                    if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                        onItemSkipped?()
                        continue
                    }
                }
                if entry.isDirectory {
                    let folderID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                    guard !folderID.isEmpty else { continue }
                    guard visitedFolderIDs.insert(folderID).inserted else { continue }
                    let safeDirName = Self.sanitizeDownloadFilename(entry.name)
                    let nextSegments = parentSegments + [safeDirName]
                    guard let localDir = Self.sanitizedRelativeURL(under: destinationRoot, relativeSegments: nextSegments) else {
                        return FileOpError(message: "检测到不安全的云端目录名：\(entry.name)")
                    }
                    directories.append(localDir)
                    switch await listDirectory(account: account, folderID: folderID) {
                    case .success(let children):
                        if let err = await walk(items: children, parentSegments: nextSegments) {
                            return err
                        }
                    case .failure(let err):
                        return err
                    }
                } else {
                    let safeFileName = resolvedDownloadFilename(account: account, entry: entry)
                    let nextSegments = parentSegments + [safeFileName]
                    guard let localFile = Self.sanitizedRelativeURL(under: destinationRoot, relativeSegments: nextSegments) else {
                        return FileOpError(message: "检测到不安全的云端文件名：\(entry.name)")
                    }
                    files.append((entry: entry, destination: localFile))
                }
            }
            return nil
        }

        if let err = await walk(items: entries, parentSegments: []) {
            return .failure(err)
        }
        return .success(CloudDownloadPlan(directoriesToCreate: directories, files: files))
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
        let fm = FileManager.default
        let rootTargetID = parentFolderID.isEmpty ? account.rootFolderID : parentFolderID
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules()
        var foldersCreated = 0
        var filesEnqueued = 0

        func walkLocal(url: URL, remoteParentID: String, relativePrefix: String) async -> FileOpError? {
            if Task.isCancelled || isCancelled() {
                return FileOpError(message: "上传操作已取消")
            }
            guard url.isFileURL else { return nil }
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if rv?.isSymbolicLink == true {
                return nil
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
            let itemName = url.lastPathComponent
            let itemRel = relativePrefix.isEmpty ? itemName : "\(relativePrefix)/\(itemName)"
            if !effectiveSkipRules.isEmpty {
                let candidate = TransferSkipCandidate(
                    name: itemName,
                    relativePath: itemRel,
                    isDirectory: isDir.boolValue,
                    fileSize: isDir.boolValue ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                    modificationDate: rv?.contentModificationDate
                )
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                    onItemSkipped?()
                    return nil
                }
            }
            if !isDir.boolValue {
                uploadWithTaskQueue(
                    account: account,
                    localURL: url,
                    parentFolderID: remoteParentID,
                    taskQueue: taskQueue
                )
                filesEnqueued += 1
                return nil
            }
            let createdFolder: FileEntry
            switch await createFolder(account: account, parentFolderID: remoteParentID, name: itemName) {
            case .success(let folder):
                createdFolder = folder
            case .failure(let err):
                return err
            }
            foldersCreated += 1
            let createdID = createdFolder.remoteID ?? CloudLocationURL.parse(createdFolder.url)?.remoteID ?? ""
            guard !createdID.isEmpty else {
                return FileOpError(message: "创建云端目录失败：\(itemName)")
            }
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: []
                )
            } catch {
                return UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: String(
                        format: GotooL10n.text("cloud.action.readLocalDirFormat", defaultValue: "Read local folder %@"),
                        itemName
                    )
                )
            }
            for child in children {
                if let err = await walkLocal(url: child, remoteParentID: createdID, relativePrefix: itemRel) {
                    return err
                }
            }
            return nil
        }

        for url in localURLs {
            if let err = await walkLocal(url: url, remoteParentID: rootTargetID, relativePrefix: "") {
                return .failure(err)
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
        switch account.provider {
        case .googleDrive:
            return await googleClient.downloadFile(
                account: account,
                fileID: fileID,
                filename: filename,
                mimeType: mimeType,
                to: destination,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        case .cloud123:
            return await pan123Client.downloadFile(
                account: account,
                fileID: fileID,
                filename: filename,
                to: destination,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        }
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
        switch account.provider {
        case .googleDrive:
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
        case .cloud123:
            return await pan123Client.uploadFile(
                account: account,
                localURL: localURL,
                parentFolderID: parentFolderID,
                filename: filename,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        }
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
        let gClient = googleClient
        let pClient = pan123Client

        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "云端下载 \(filename)",
            destination: destination
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            switch account.provider {
            case .googleDrive:
                return await gClient.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: filename,
                    mimeType: mimeType,
                    to: destination,
                    onProgress: report,
                    onTaskCreated: onTask
                )
            case .cloud123:
                return await pClient.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: filename,
                    to: destination,
                    onProgress: report,
                    onTaskCreated: onTask
                )
            }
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
        let gClient = googleClient
        let pClient = pan123Client

        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "下载到本地 \(filename)",
            destination: cacheURL
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            switch account.provider {
            case .googleDrive:
                return await gClient.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: filename,
                    mimeType: mimeType,
                    to: cacheURL,
                    onProgress: report,
                    onTaskCreated: onTask
                )
            case .cloud123:
                return await pClient.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: filename,
                    to: cacheURL,
                    onProgress: report,
                    onTaskCreated: onTask
                )
            }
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
        let gClient = googleClient
        let pClient = pan123Client

        return taskQueue.enqueueAsyncRemoteTransfer(
            kind: .upload,
            title: "上传到 \(account.displayName)：\(displayName)",
            destination: destVirtualURL
        ) { taskItem, report in
            let onTask = Self.makeTaskCancelBridge(for: taskItem)
            switch account.provider {
            case .googleDrive:
                let res = await gClient.uploadFile(
                    account: account,
                    localURL: localURL,
                    parentFolderID: parentFolderID,
                    filename: filename,
                    onProgress: report,
                    onTaskCreated: onTask
                )
                return res.map { _ in () }
            case .cloud123:
                let res = await pClient.uploadFile(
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
    }

    private nonisolated static func makeTaskCancelBridge(for taskItem: TaskQueue.TaskItem) -> @Sendable (URLSessionTask) -> Void {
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

    public func hasCredentialsOrToken(for account: CloudDriveAccount) -> Bool {
        switch account.provider {
        case .googleDrive:
            return googleClient.loadToken(accountID: account.id) != nil
        case .cloud123:
            return pan123Client.loadToken(accountID: account.id) != nil
                || pan123Client.loadCredentials(accountID: account.id) != nil
        }
    }

    public func signOutAccount(_ account: CloudDriveAccount) {
        switch account.provider {
        case .googleDrive:
            googleClient.deleteToken(accountID: account.id)
            googleClient.deleteClientSecret(accountID: account.id)
        case .cloud123:
            pan123Client.deleteToken(accountID: account.id)
            pan123Client.deleteCredentials(accountID: account.id)
        }
        try? cacheManager.evictAll(accountID: account.id)
    }
}

private final class LockedActiveSessionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var currentTask: URLSessionTask?
    private var cancelled = false
    private var paused = false

    func set(_ task: URLSessionTask) {
        let (shouldCancel, shouldSuspend): (Bool, Bool) = lock.withLock {
            currentTask = task
            return (cancelled, paused)
        }
        if shouldCancel {
            task.cancel()
        } else if shouldSuspend {
            task.suspend()
        }
    }

    func suspend() {
        let task: URLSessionTask? = lock.withLock {
            if !cancelled {
                paused = true
            }
            return currentTask
        }
        task?.suspend()
    }

    func resume() {
        let task: URLSessionTask? = lock.withLock {
            paused = false
            return cancelled ? nil : currentTask
        }
        task?.resume()
    }

    func cancel() {
        let task: URLSessionTask? = lock.withLock {
            cancelled = true
            paused = false
            return currentTask
        }
        task?.cancel()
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
        askHandler: ((FileEntry, FileEntry, Int, Bool) async -> (decision: ConflictDecision, applyToAll: Bool))? = nil
    ) async -> [PlannedItem<Item>]? {
        guard !items.isEmpty else { return [] }
        var reservedNames = Set(existingByName.keys)
        let conflictingCount = items.filter { existingByName[nameForItem($0)] != nil }.count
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
                    allowResume: canResume
                )
            }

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

    private static func conflictPolicy(for decision: ConflictDecision) -> ConflictPolicy? {
        switch decision {
        case .cancel: return nil
        case .overwrite: return .overwrite
        case .resume: return .resume
        case .keepBoth: return .keepBoth
        case .skip: return .skip
        case .merge: return .merge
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
        switch policy {
        case .skip:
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
