import Foundation
import os

/// 批量重命名选择来源分类（用于路由执行后端及拒绝跨后端混合选择）。
public enum BatchRenameOrigin: Sendable, Equatable {
    case local
    case remote(identifier: String)
    case cloud(accountID: UUID, provider: CloudProviderKind)
    case mixed
    case unsupported

    public var isRemoteOrCloud: Bool {
        switch self {
        case .remote, .cloud:
            return true
        case .local, .mixed, .unsupported:
            return false
        }
    }
}

/// 批量重命名目标上下文（由调用方结合当前窗格状态构造）。
public enum BatchRenameTargetContext: Sendable {
    case local(existingNames: Set<String> = [])
    case remote(
        config: ServerConnectionConfig,
        parentPath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        existingNames: Set<String>
    )
    case cloud(
        account: CloudDriveAccount,
        existingNames: Set<String>,
        service: CloudDriveService
    )

    public static var local: BatchRenameTargetContext {
        .local(existingNames: [])
    }

    public var isRemoteOrCloud: Bool {
        switch self {
        case .local:
            return false
        case .remote, .cloud:
            return true
        }
    }

    public var existingSiblingNames: Set<String> {
        switch self {
        case .local(let existingNames):
            return existingNames
        case .remote(_, _, _, _, let existingNames):
            return existingNames
        case .cloud(_, let existingNames, _):
            return existingNames
        }
    }
}

/// 校验后的单个批量重命名执行项。
public struct BatchRenamePlanItem: Sendable, Equatable {
    public let entry: FileEntry
    public let sourcePath: String
    public let originalName: String
    public let targetName: String
    public let targetPath: String

    public init(
        entry: FileEntry,
        sourcePath: String,
        originalName: String,
        targetName: String,
        targetPath: String
    ) {
        self.entry = entry
        self.sourcePath = sourcePath
        self.originalName = originalName
        self.targetName = targetName
        self.targetPath = targetPath
    }
}

/// 批量重命名实时进度快照。
public struct BatchRenameProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let currentName: String
    public let isIndeterminate: Bool

    public init(completed: Int, total: Int, currentName: String, isIndeterminate: Bool = false) {
        self.completed = completed
        self.total = total
        self.currentName = currentName
        self.isIndeterminate = isIndeterminate
    }
}

/// 批量重命名执行结果。
public struct BatchRenameExecutionResult: Sendable {
    public let origin: BatchRenameOrigin
    public let completed: [(from: URL, to: URL, oldName: String, newName: String)]
    public let isUndoable: Bool
    public let logURL: URL?

    public var urlPairs: [(from: URL, to: URL)] {
        completed.map { ($0.from, $0.to) }
    }
}

/// 单元测试与可替换传输层钩子（默认直连 FileService / NetworkService / CloudDriveService）。
public struct BatchRenameExecutorHooks: Sendable {
    public var renameLocalBatch: (@Sendable ([(source: URL, newName: String)]) -> Result<[(from: URL, to: URL)], FileOpError>)?
    public var runSFTPCommands: (@Sendable (ServerConnectionConfig, [String], String?, TailscaleDialRoute?, Bool) -> Result<String, FileOpError>)?
    public var moveWebDAV: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) async -> OpResult)?
    public var renameFTP: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) -> OpResult)?
    public var renameFTPBatch:
        (@Sendable (ServerConnectionConfig, [FTPService.FTPRenamePair], String?, TailscaleDialRoute?, Bool) -> FTPService.FTPBatchRenameResult)?
    public var renameCloud: (@Sendable (CloudDriveAccount, String, String) async -> OpResult)?
    public var writeLog: (@Sendable ([String]) -> URL?)?

    public init(
        renameLocalBatch: (@Sendable ([(source: URL, newName: String)]) -> Result<[(from: URL, to: URL)], FileOpError>)? = nil,
        runSFTPCommands: (@Sendable (ServerConnectionConfig, [String], String?, TailscaleDialRoute?, Bool) -> Result<String, FileOpError>)? = nil,
        moveWebDAV: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) async -> OpResult)? = nil,
        renameFTP: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) -> OpResult)? = nil,
        renameFTPBatch:
            (@Sendable (ServerConnectionConfig, [FTPService.FTPRenamePair], String?, TailscaleDialRoute?, Bool) -> FTPService.FTPBatchRenameResult)? = nil,
        renameCloud: (@Sendable (CloudDriveAccount, String, String) async -> OpResult)? = nil,
        writeLog: (@Sendable ([String]) -> URL?)? = nil
    ) {
        self.renameLocalBatch = renameLocalBatch
        self.runSFTPCommands = runSFTPCommands
        self.moveWebDAV = moveWebDAV
        self.renameFTP = renameFTP
        self.renameFTPBatch = renameFTPBatch
        self.renameCloud = renameCloud
        self.writeLog = writeLog
    }
}

private final class SFTPProcessCancellationBox: Sendable {
    private struct State {
        var process: Process?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func attach(_ proc: Process) {
        let shouldTerminate: Bool = state.withLockUnchecked { state in
            state.process = proc
            return state.cancelled
        }
        if shouldTerminate && proc.isRunning {
            proc.terminate()
        }
    }

    func cancel() {
        let proc: Process? = state.withLockUnchecked { state in
            state.cancelled = true
            return state.process
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

private final class FTPBatchCancellationFlag: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }
}

/// 协议感知批量重命名调度器（Local / SFTP / WebDAV / FTP / Google Drive / 123 Pan）。
public enum BatchRenameService {

    /// WebDAV 并发重命名请求上限。
    public static let webDAVRenameConcurrency = 4
    /// Google Drive 并发重命名请求上限。
    public static let googleDriveRenameConcurrency = 4
    /// 123 云盘并发重命名请求上限（规避限流）。
    public static let cloud123RenameConcurrency = 2

    /// 返回指定云盘提供商的并发重命名上限。
    public static func concurrencyLimit(for provider: CloudProviderKind) -> Int {
        switch provider {
        case .googleDrive, .dropbox, .oneDrive:
            return googleDriveRenameConcurrency
        case .cloud123:
            return cloud123RenameConcurrency
        }
    }

    /// 判断远程批量重命名（WebDAV / FTP）是否存在目标路径与源路径重叠，决定是否需要两阶段中转。
    public static func needsTwoPhaseRemote(plan: [BatchRenamePlanItem]) -> Bool {
        let sourcePaths = Set(plan.map(\.sourcePath))
        return plan.contains { sourcePaths.contains($0.targetPath) }
    }

    /// 判断云盘批量重命名是否存在目标名与原名重叠，决定是否需要两阶段中转。
    public static func needsTwoPhaseCloud(plan: [BatchRenamePlanItem]) -> Bool {
        let originalNames = Set(plan.map(\.originalName))
        return plan.contains { originalNames.contains($0.targetName) }
    }

    /// 判断所选条目属于单一后端还是跨后端混合选择。
    public static func classifySelection(
        _ entries: [FileEntry],
        activeRemoteServerID: UUID? = nil,
        activeCloudAccountID: UUID? = nil,
        activeCloudProvider: CloudProviderKind? = nil
    ) -> BatchRenameOrigin {
        guard !entries.isEmpty else { return .unsupported }
        var resolved: BatchRenameOrigin?
        for entry in entries {
            let itemOrigin = classifyEntry(
                entry,
                activeRemoteServerID: activeRemoteServerID,
                activeCloudAccountID: activeCloudAccountID,
                activeCloudProvider: activeCloudProvider
            )
            if itemOrigin == .unsupported {
                return .unsupported
            }
            if let existing = resolved {
                if existing != itemOrigin {
                    return .mixed
                }
            } else {
                resolved = itemOrigin
            }
        }
        return resolved ?? .unsupported
    }

    /// 上下文菜单快速判定：至少 2 项且来自同一受支持后端。
    public static func canBatchRename(
        _ entries: [FileEntry],
        activeRemoteServerID: UUID? = nil,
        activeCloudAccountID: UUID? = nil,
        activeCloudProvider: CloudProviderKind? = nil
    ) -> Bool {
        guard entries.count > 1 else { return false }
        let origin = classifySelection(
            entries,
            activeRemoteServerID: activeRemoteServerID,
            activeCloudAccountID: activeCloudAccountID,
            activeCloudProvider: activeCloudProvider
        )
        switch origin {
        case .local, .remote, .cloud:
            return true
        case .mixed, .unsupported:
            return false
        }
    }

    private static func classifyEntry(
        _ entry: FileEntry,
        activeRemoteServerID: UUID?,
        activeCloudAccountID: UUID?,
        activeCloudProvider: CloudProviderKind?
    ) -> BatchRenameOrigin {
        if ArchiveLocationURL.parse(entry.url) != nil {
            return .unsupported
        }
        if let cloud = CloudLocationURL.parse(entry.url) {
            return .cloud(accountID: cloud.accountID, provider: cloud.provider)
        }
        if let remote = RemoteLocationURL.parse(entry.url) {
            return .remote(identifier: "server:\(remote.serverID.uuidString)")
        }
        if entry.isRemote || !entry.url.isFileURL {
            if let accID = activeCloudAccountID, let provider = activeCloudProvider, entry.remoteID != nil {
                return .cloud(accountID: accID, provider: provider)
            }
            if let srvID = activeRemoteServerID {
                return .remote(identifier: "server:\(srvID.uuidString)")
            }
            if let scheme = entry.url.scheme?.lowercased(),
                ["sftp", "http", "https", "ftp", "ftps"].contains(scheme),
                let host = entry.url.host?.lowercased(),
                !host.isEmpty
            {
                let port = entry.url.port.map { ":\($0)" } ?? ""
                return .remote(identifier: "\(scheme)://\(host)\(port)")
            }
            return .unsupported
        }
        return .local
    }

    /// 归一化本地父目录键（与 `FileService.batchRename` 的 `standardizedFileURL` 保持一致）。
    public static func localParentDirectoryKey(for url: URL) -> String {
        url.deletingLastPathComponent().standardizedFileURL.path.lowercased()
    }

    /// 按唯一父目录一次性读取本地目录已有兄弟文件名（含隐藏文件），并与调用方提供的 `existingNames` 合并。
    public static func loadLocalSiblingNamesByParent(
        for entries: [FileEntry],
        existingNames: Set<String> = [],
        fileManager: FileManager = .default
    ) -> [String: Set<String>] {
        var parentURLsByKey: [String: URL] = [:]
        for entry in entries where entry.url.isFileURL {
            let parentURL = entry.url.deletingLastPathComponent().standardizedFileURL
            let key = parentURL.path.lowercased()
            if parentURLsByKey[key] == nil {
                parentURLsByKey[key] = parentURL
            }
        }

        let shouldMergeFlatExistingNames = parentURLsByKey.count == 1
        var siblingsByParent: [String: Set<String>] = [:]
        for (key, parentURL) in parentURLsByKey {
            var names = Set<String>()
            if let diskNames = try? fileManager.contentsOfDirectory(atPath: parentURL.path) {
                names.formUnion(diskNames)
            } else if !existingNames.isEmpty {
                names.formUnion(existingNames)
            }
            if shouldMergeFlatExistingNames {
                names.formUnion(existingNames)
            }
            siblingsByParent[key] = names
        }
        return siblingsByParent
    }

    /// 规范化远程路径拼接。
    public static func joinedRemotePath(parent: String, child: String) -> String {
        let trimmedParent = parent.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if trimmedParent.isEmpty || trimmedParent == "/" {
            base = ""
        } else if trimmedParent.hasSuffix("/") {
            base = String(trimmedParent.dropLast())
        } else {
            base = trimmedParent
        }
        let cleanChild = child.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.isEmpty {
            return "/\(cleanChild)"
        }
        return "\(base)/\(cleanChild)"
    }

    /// 从远程条目中提取实际远程路径。
    public static func resolveRemotePath(for entry: FileEntry, parentPath: String) -> String {
        if let parsed = RemoteLocationURL.parse(entry.url) {
            return parsed.remotePath
        }
        if !entry.url.path.isEmpty && entry.url.path != "/" {
            return entry.url.path
        }
        return joinedRemotePath(parent: parentPath, child: entry.name)
    }

    /// 校验目标文件名并检测批内重名与目标目录冲突（在发送任何远程/云端请求前执行）。
    public static func validatePlan(
        entries: [FileEntry],
        targetNames: [String],
        existingSiblingNames: Set<String> = [],
        parentRemotePath: String? = nil,
        origin: BatchRenameOrigin
    ) -> Result<[BatchRenamePlanItem], FileOpError> {
        guard entries.count == targetNames.count else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "batchRename.error.mismatchedMappingCount",
                        defaultValue: "Target filename count does not match selected items"
                    )
                )
            )
        }
        let caseInsensitive = (origin == .local)
        func normKey(_ s: String) -> String {
            caseInsensitive ? s.lowercased() : s
        }

        var items: [BatchRenamePlanItem] = []
        for (entry, rawTarget) in zip(entries, targetNames) {
            let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == entry.name {
                continue
            }
            guard FileService.isValidItemName(trimmed) else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.invalidTargetName", defaultValue: "Invalid target name: %@"),
                            rawTarget
                        )
                    )
                )
            }
            let sourcePath: String
            let targetPath: String
            switch origin {
            case .local:
                sourcePath = entry.url.standardizedFileURL.path
                targetPath = entry.url.deletingLastPathComponent().appendingPathComponent(trimmed).standardizedFileURL.path
            case .remote:
                let parent = parentRemotePath ?? "/"
                let resolvedSource = resolveRemotePath(for: entry, parentPath: parent)
                let sourceDir = (resolvedSource as NSString).deletingLastPathComponent
                let effectiveParent = sourceDir.isEmpty ? parent : sourceDir
                sourcePath = resolvedSource
                targetPath = joinedRemotePath(parent: effectiveParent, child: trimmed)
            case .cloud:
                guard let fileID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID, !fileID.isEmpty else {
                    return .failure(
                        FileOpError(
                            message: String(
                                format: GotooL10n.text("batchRename.error.missingCloudID", defaultValue: "Missing cloud file ID for %@"),
                                entry.name
                            )
                        )
                    )
                }
                sourcePath = fileID
                targetPath = trimmed
            case .mixed, .unsupported:
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "batchRename.error.mixedSelection",
                            defaultValue: "Batch Rename cannot run on mixed or unsupported selections"
                        )
                    )
                )
            }
            items.append(
                BatchRenamePlanItem(
                    entry: entry,
                    sourcePath: sourcePath,
                    originalName: entry.name,
                    targetName: trimmed,
                    targetPath: targetPath
                )
            )
        }

        guard !items.isEmpty else { return .success([]) }

        let movingOriginalKeys = Set(items.map { normKey($0.originalName) })
        let existingKeys = Set(existingSiblingNames.map { normKey($0) })
        var seenTargetKeys = Set<String>()
        for item in items {
            let key = normKey(item.targetName)
            if !seenTargetKeys.insert(key).inserted {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.duplicateTargetName", defaultValue: "Duplicate target name: %@"),
                            item.targetName
                        )
                    )
                )
            }
            if existingKeys.contains(key) && !movingOriginalKeys.contains(key) {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.itemAlreadyExists", defaultValue: "An item with the same name already exists: %@"),
                            item.targetName
                        )
                    )
                )
            }
        }
        return .success(items)
    }

    /// 构造 SFTP 两阶段临时中转命令序列（Phase 1: original -> temp，Phase 2: temp -> final）。
    public static func buildSFTPTwoPhaseCommands(
        items: [BatchRenamePlanItem],
        batchToken: String = String(UUID().uuidString.prefix(8))
    ) -> Result<(commands: [String], tempPaths: [String]), FileOpError> {
        var phase1: [String] = []
        var phase2: [String] = []
        var tempPaths: [String] = []
        for (index, item) in items.enumerated() {
            let parent = (item.sourcePath as NSString).deletingLastPathComponent
            let tempPath = joinedRemotePath(parent: parent.isEmpty ? "/" : parent, child: ".gotoo-rename-\(batchToken)-\(index)")
            guard case .success(let escSource) = NetworkService.validatedSFTPPath(item.sourcePath),
                case .success(let escTemp) = NetworkService.validatedSFTPPath(tempPath),
                case .success(let escTarget) = NetworkService.validatedSFTPPath(item.targetPath)
            else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "batchRename.error.invalidSFTPPath",
                            defaultValue: "SFTP path contains unsupported control characters or line breaks"
                        )
                    )
                )
            }
            phase1.append("rename \(escSource) \(escTemp)")
            phase2.append("rename \(escTemp) \(escTarget)")
            tempPaths.append(tempPath)
        }
        return .success((phase1 + phase2, tempPaths))
    }

    /// 构造 SFTP 尽力回滚命令序列（使用 `-rename` 忽略未到达阶段的路径错误）。
    public static func buildSFTPRollbackCommands(
        items: [BatchRenamePlanItem],
        tempPaths: [String]
    ) -> [String] {
        guard items.count == tempPaths.count else { return [] }
        var rollbackPhase2: [String] = []
        var rollbackPhase1: [String] = []
        for (item, tempPath) in zip(items, tempPaths).reversed() {
            if case .success(let escTarget) = NetworkService.validatedSFTPPath(item.targetPath),
                case .success(let escTemp) = NetworkService.validatedSFTPPath(tempPath),
                case .success(let escSource) = NetworkService.validatedSFTPPath(item.sourcePath)
            {
                rollbackPhase2.append("-rename \(escTarget) \(escTemp)")
                rollbackPhase1.append("-rename \(escTemp) \(escSource)")
            }
        }
        return rollbackPhase2 + rollbackPhase1
    }

    /// 协议感知异步批量重命名入口。
    public static func execute(
        entries: [FileEntry],
        targetNames: [String],
        context: BatchRenameTargetContext,
        hooks: BatchRenameExecutorHooks = BatchRenameExecutorHooks(),
        onProgress: (@Sendable (BatchRenameProgress) -> Void)? = nil
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let origin: BatchRenameOrigin
        switch context {
        case .local:
            origin = classifySelection(entries)
        case .remote(let config, _, _, _, _):
            origin = classifySelection(entries, activeRemoteServerID: config.id)
        case .cloud(let account, _, _):
            origin = classifySelection(entries, activeCloudAccountID: account.id, activeCloudProvider: account.provider)
        }

        if origin == .mixed || origin == .unsupported {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "batchRename.error.mixedSelection",
                        defaultValue: "Batch Rename cannot run on mixed or unsupported selections"
                    )
                )
            )
        }

        switch context {
        case .local:
            guard origin == .local else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "batchRename.error.mixedSelection",
                            defaultValue: "Batch Rename cannot run on mixed or unsupported selections"
                        )
                    )
                )
            }
            return await executeLocal(entries: entries, targetNames: targetNames, hooks: hooks)

        case .remote(let config, let parentPath, let password, let tailscaleRoute, let existingNames):
            switch validatePlan(
                entries: entries,
                targetNames: targetNames,
                existingSiblingNames: existingNames,
                parentRemotePath: parentPath,
                origin: origin
            ) {
            case .failure(let err):
                return .failure(err)
            case .success(let plan):
                guard !plan.isEmpty else {
                    return .success(
                        BatchRenameExecutionResult(origin: origin, completed: [], isUndoable: false, logURL: nil)
                    )
                }
                switch config.kind {
                case .sftp:
                    return await executeSFTP(
                        plan: plan,
                        origin: origin,
                        config: config,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        hooks: hooks,
                        onProgress: onProgress
                    )
                case .webdav:
                    return await executeRemote(
                        plan: plan,
                        origin: origin,
                        protocolLabel: "WebDAV",
                        maxConcurrency: webDAVRenameConcurrency,
                        makeTargetURL: { item in
                            NetworkService.buildWebDAVURL(config: config, remotePath: item.targetPath) ?? item.entry.url
                        },
                        moveStep: { fromPath, toPath in
                            if let custom = hooks.moveWebDAV {
                                return await custom(config, fromPath, toPath, password, tailscaleRoute)
                            }
                            return await NetworkService.moveWebDAV(
                                config: config,
                                fromPath: fromPath,
                                toPath: toPath,
                                password: password,
                                tailscaleRoute: tailscaleRoute
                            )
                        },
                        hooks: hooks,
                        onProgress: onProgress
                    )
                case .s3:
                    return await executeRemote(
                        plan: plan,
                        origin: origin,
                        protocolLabel: "S3",
                        maxConcurrency: webDAVRenameConcurrency,
                        makeTargetURL: { item in
                            RemoteLocationURL.make(serverID: config.id, remotePath: item.targetPath)
                        },
                        moveStep: { fromPath, toPath in
                            await NetworkService.renameS3(
                                config: config,
                                sourcePath: fromPath,
                                destinationPath: toPath,
                                password: password,
                                tailscaleRoute: tailscaleRoute
                            )
                        },
                        hooks: hooks,
                        onProgress: onProgress
                    )
                case .ftp:
                    if hooks.renameFTPBatch != nil || hooks.renameFTP == nil {
                        return await executeFTPBatch(
                            plan: plan,
                            origin: origin,
                            config: config,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            hooks: hooks,
                            onProgress: onProgress
                        )
                    }
                    let customRenameFTP = hooks.renameFTP
                    return await executeRemote(
                        plan: plan,
                        origin: origin,
                        protocolLabel: "FTP",
                        maxConcurrency: 1,
                        makeTargetURL: { item in
                            NetworkService.buildFTPURL(
                                config: config,
                                remotePath: item.targetPath,
                                ensureTrailingSlash: item.entry.isDirectory
                            ) ?? item.entry.url
                        },
                        moveStep: { fromPath, toPath in
                            if let custom = customRenameFTP {
                                return await Task.detached(priority: .userInitiated) {
                                    custom(config, fromPath, toPath, password, tailscaleRoute)
                                }.value
                            }
                            return await Task.detached(priority: .userInitiated) {
                                NetworkService.renameFTP(
                                    config: config,
                                    fromPath: fromPath,
                                    toPath: toPath,
                                    password: password,
                                    tailscaleRoute: tailscaleRoute
                                )
                            }.value
                        },
                        hooks: hooks,
                        onProgress: onProgress
                    )
                case .ssh, .smb:
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text(
                                "batchRename.error.unsupportedProtocol",
                                defaultValue: "Batch Rename is not supported for this server protocol"
                            )
                        )
                    )
                }
            }

        case .cloud(let account, let existingNames, let service):
            switch validatePlan(
                entries: entries,
                targetNames: targetNames,
                existingSiblingNames: existingNames,
                parentRemotePath: nil,
                origin: origin
            ) {
            case .failure(let err):
                return .failure(err)
            case .success(let plan):
                guard !plan.isEmpty else {
                    return .success(
                        BatchRenameExecutionResult(origin: origin, completed: [], isUndoable: false, logURL: nil)
                    )
                }
                return await executeCloud(
                    plan: plan,
                    origin: origin,
                    account: account,
                    service: service,
                    hooks: hooks,
                    onProgress: onProgress
                )
            }
        }
    }

    private static func executeLocal(
        entries: [FileEntry],
        targetNames: [String],
        hooks: BatchRenameExecutorHooks
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let mappings = zip(entries, targetNames).map { (source: $0.url, newName: $1) }
        let result: Result<[(from: URL, to: URL)], FileOpError> = await Task.detached(priority: .userInitiated) {
            if let custom = hooks.renameLocalBatch {
                return custom(mappings)
            }
            return FileService.batchRename(mappings: mappings)
        }.value

        switch result {
        case .success(let done):
            let completed = done.map {
                (from: $0.from, to: $0.to, oldName: $0.from.lastPathComponent, newName: $0.to.lastPathComponent)
            }
            let logLines = completed.map { "\($0.oldName) → \($0.newName)" }
            let logURL = writeLog(lines: logLines, hooks: hooks)
            return .success(
                BatchRenameExecutionResult(
                    origin: .local,
                    completed: completed,
                    isUndoable: true,
                    logURL: logURL
                )
            )
        case .failure(let err):
            return .failure(err)
        }
    }

    private static func executeSFTP(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let batchToken = String(UUID().uuidString.prefix(8))
        let built: (commands: [String], tempPaths: [String])
        switch buildSFTPTwoPhaseCommands(items: plan, batchToken: batchToken) {
        case .success(let res):
            built = res
        case .failure(let err):
            return .failure(err)
        }

        if Task.isCancelled {
            return .failure(
                FileOpError(message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled"))
            )
        }

        onProgress?(BatchRenameProgress(completed: 0, total: plan.count, currentName: plan[0].originalName, isIndeterminate: true))

        let cancelBox = SFTPProcessCancellationBox()
        let batchResult: Result<String, FileOpError> = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                if let custom = hooks.runSFTPCommands {
                    return custom(config, built.commands, password, tailscaleRoute, false)
                }
                return NetworkService.runSFTPBatch(
                    config: config,
                    commands: built.commands,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: max(60, TimeInterval(plan.count * 4)),
                    onProcessCreated: { proc in
                        cancelBox.attach(proc)
                    }
                )
            }.value
        } onCancel: {
            cancelBox.cancel()
        }

        switch batchResult {
        case .success:
            let completed = plan.map { item in
                let targetURL = NetworkService.buildSFTPURL(config: config, remotePath: item.targetPath) ?? item.entry.url
                return (from: item.entry.url, to: targetURL, oldName: item.originalName, newName: item.targetName)
            }
            onProgress?(BatchRenameProgress(completed: plan.count, total: plan.count, currentName: "", isIndeterminate: false))
            let logLines = completed.map { "[SFTP] \($0.oldName) → \($0.newName)" }
            let logURL = writeLog(lines: logLines, hooks: hooks)
            return .success(
                BatchRenameExecutionResult(
                    origin: origin,
                    completed: completed,
                    isUndoable: false,
                    logURL: logURL
                )
            )
        case .failure(let err):
            let rollbackCommands = buildSFTPRollbackCommands(items: plan, tempPaths: built.tempPaths)
            if !rollbackCommands.isEmpty {
                await Task.detached(priority: .utility) {
                    if let custom = hooks.runSFTPCommands {
                        _ = custom(config, rollbackCommands, password, tailscaleRoute, true)
                    } else {
                        _ = NetworkService.runSFTPBatch(
                            config: config,
                            commands: rollbackCommands,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            timeoutSeconds: 60,
                            ignoreExitStatus: true
                        )
                    }
                }.value
            }
            var logLines = plan.map { "[SFTP FAILED/ROLLED BACK] \($0.originalName) → \($0.targetName)" }
            logLines.append("[SFTP ERROR] \(err.message)")
            _ = writeLog(lines: logLines, hooks: hooks)
            if Task.isCancelled {
                return .failure(
                    FileOpError(message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled"))
                )
            }
            return .failure(err)
        }
    }

    private struct PhaseStepOutcome: Sendable {
        let index: Int
        let result: OpResult
    }

    private struct PhaseExecutionSummary<Item: Sendable>: Sendable {
        let completed: [Item]
        let failureError: FileOpError?
        let failedItem: Item?
    }

    private struct StagedRenameItem: Sendable {
        let item: BatchRenamePlanItem
        let tempTarget: String
    }

    private static func makeRemoteTempPath(for item: BatchRenamePlanItem, batchToken: String, index: Int) -> String {
        let parent = (item.sourcePath as NSString).deletingLastPathComponent
        return joinedRemotePath(parent: parent.isEmpty ? "/" : parent, child: ".gotoo-rename-\(batchToken)-\(index)")
    }

    private static func executeFTPBatch(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let needsTwoPhase = needsTwoPhaseRemote(plan: plan)
        let totalSteps = needsTwoPhase ? plan.count * 2 : plan.count
        let makeTargetURL: @Sendable (BatchRenamePlanItem) -> URL = { item in
            NetworkService.buildFTPURL(
                config: config,
                remotePath: item.targetPath,
                ensureTrailingSlash: item.entry.isDirectory
            ) ?? item.entry.url
        }

        if Task.isCancelled {
            return .failure(cancelledError())
        }

        onProgress?(BatchRenameProgress(completed: 0, total: totalSteps, currentName: plan[0].originalName))

        func runChunkedBatch(
            pairs: [FTPService.FTPRenamePair],
            ignoreErrors: Bool,
            onChunkCompleted: (@Sendable (Int) -> Void)? = nil
        ) async -> FTPService.FTPBatchRenameResult {
            let cancelFlag = FTPBatchCancellationFlag()
            return await withTaskCancellationHandler {
                await Task.detached(priority: ignoreErrors ? .utility : .userInitiated) {
                    if let custom = hooks.renameFTPBatch {
                        let result = custom(config, pairs, password, tailscaleRoute, ignoreErrors)
                        if result.completedPairCount > 0 {
                            onChunkCompleted?(result.completedPairCount)
                        }
                        return result
                    }
                    return NetworkService.renameFTPBatch(
                        config: config,
                        pairs: pairs,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        ignoreErrors: ignoreErrors,
                        isCancelled: { cancelFlag.isCancelled },
                        onChunkCompleted: onChunkCompleted
                    )
                }.value
            } onCancel: {
                cancelFlag.cancel()
            }
        }

        if !needsTwoPhase {
            let forwardPairs = plan.map { FTPService.FTPRenamePair(fromPath: $0.sourcePath, toPath: $0.targetPath) }
            let forwardResult = await runChunkedBatch(
                pairs: forwardPairs,
                ignoreErrors: false,
                onChunkCompleted: { completedCount in
                    let clamped = min(completedCount, plan.count)
                    let name = clamped < plan.count ? plan[clamped].originalName : (plan.last?.originalName ?? "")
                    onProgress?(BatchRenameProgress(completed: clamped, total: totalSteps, currentName: name))
                }
            )

            let forwardFailure: FileOpError? =
                (forwardResult.wasCancelled || Task.isCancelled) ? cancelledError() : forwardResult.error
            if let effectiveError = forwardFailure {
                let rollbackSliceCount = min(plan.count, forwardResult.attemptedPairCount)
                var rolledBackCount = 0
                if rollbackSliceCount > 0 {
                    let rollbackPairs = plan.prefix(rollbackSliceCount).reversed().map {
                        FTPService.FTPRenamePair(fromPath: $0.targetPath, toPath: $0.sourcePath)
                    }
                    let rollbackResult = await runChunkedBatch(pairs: rollbackPairs, ignoreErrors: true)
                    rolledBackCount = rollbackResult.error == nil ? rollbackSliceCount : min(rollbackSliceCount, rollbackResult.completedPairCount)
                }
                let completedCount = min(plan.count, forwardResult.completedPairCount)
                let failedItem = completedCount < plan.count ? plan[completedCount] : plan.last
                return finishFailure(
                    protocolLabel: "FTP",
                    completedItems: Array(plan.prefix(completedCount)),
                    failedItem: failedItem,
                    error: effectiveError,
                    rolledBackCount: rolledBackCount,
                    rollbackTotalCount: rollbackSliceCount,
                    hooks: hooks
                )
            }

            return finishSuccess(
                items: plan,
                origin: origin,
                protocolLabel: "FTP",
                totalSteps: totalSteps,
                makeTargetURL: makeTargetURL,
                hooks: hooks,
                onProgress: onProgress
            )
        }

        // Two-phase batched FTP rename (overlapping/cyclic paths)
        let batchToken = String(UUID().uuidString.prefix(8))
        let tempPaths = plan.enumerated().map { index, item in
            makeRemoteTempPath(for: item, batchToken: batchToken, index: index)
        }
        let phase1Pairs = zip(plan, tempPaths).map { item, tempPath in
            FTPService.FTPRenamePair(fromPath: item.sourcePath, toPath: tempPath)
        }

        let phase1Result = await runChunkedBatch(
            pairs: phase1Pairs,
            ignoreErrors: false,
            onChunkCompleted: { completedCount in
                let clamped = min(completedCount, plan.count)
                let name = clamped < plan.count ? plan[clamped].originalName : (plan.last?.originalName ?? "")
                onProgress?(BatchRenameProgress(completed: clamped, total: totalSteps, currentName: name))
            }
        )

        let phase1Failure: FileOpError? =
            (phase1Result.wasCancelled || Task.isCancelled) ? cancelledError() : phase1Result.error
        if let effectiveError = phase1Failure {
            let rollbackSliceCount = min(plan.count, phase1Result.attemptedPairCount)
            var rolledBackCount = 0
            if rollbackSliceCount > 0 {
                let rollbackPairs = zip(plan, tempPaths).prefix(rollbackSliceCount).reversed().map { item, tempPath in
                    FTPService.FTPRenamePair(fromPath: tempPath, toPath: item.sourcePath)
                }
                let rollbackResult = await runChunkedBatch(pairs: rollbackPairs, ignoreErrors: true)
                rolledBackCount = rollbackResult.error == nil ? rollbackSliceCount : min(rollbackSliceCount, rollbackResult.completedPairCount)
            }
            let failedIndex = min(plan.count - 1, phase1Result.completedPairCount)
            return finishFailure(
                protocolLabel: "FTP",
                completedItems: [],
                failedItem: plan[failedIndex],
                error: effectiveError,
                rolledBackCount: rolledBackCount,
                rollbackTotalCount: rollbackSliceCount,
                hooks: hooks
            )
        }

        // Strict barrier: Phase 2 only runs after every Phase 1 staging pair succeeds.
        let phase2Pairs = zip(plan, tempPaths).map { item, tempPath in
            FTPService.FTPRenamePair(fromPath: tempPath, toPath: item.targetPath)
        }
        let phase2Result = await runChunkedBatch(
            pairs: phase2Pairs,
            ignoreErrors: false,
            onChunkCompleted: { completedCount in
                let clamped = min(completedCount, plan.count)
                let name = clamped < plan.count ? plan[clamped].targetName : (plan.last?.targetName ?? "")
                onProgress?(BatchRenameProgress(completed: plan.count + clamped, total: totalSteps, currentName: name))
            }
        )

        let phase2Failure: FileOpError? =
            (phase2Result.wasCancelled || Task.isCancelled) ? cancelledError() : phase2Result.error
        if let effectiveError = phase2Failure {
            let phase2RollbackSliceCount = min(plan.count, phase2Result.attemptedPairCount)
            let rollbackPhase2Pairs = zip(plan, tempPaths).prefix(phase2RollbackSliceCount).reversed().map { item, tempPath in
                FTPService.FTPRenamePair(fromPath: item.targetPath, toPath: tempPath)
            }
            let rollbackPhase1Pairs = zip(plan, tempPaths).reversed().map { item, tempPath in
                FTPService.FTPRenamePair(fromPath: tempPath, toPath: item.sourcePath)
            }
            let combinedRollbackPairs = rollbackPhase2Pairs + rollbackPhase1Pairs
            let rollbackResult = await runChunkedBatch(pairs: combinedRollbackPairs, ignoreErrors: true)
            let rolledBackCount: Int
            if rollbackResult.error == nil {
                rolledBackCount = plan.count
            } else {
                rolledBackCount = max(0, min(plan.count, rollbackResult.completedPairCount - rollbackPhase2Pairs.count))
            }
            let completedPhase2Count = min(plan.count, phase2Result.completedPairCount)
            let failedItem = completedPhase2Count < plan.count ? plan[completedPhase2Count] : plan.last
            return finishFailure(
                protocolLabel: "FTP",
                completedItems: Array(plan.prefix(completedPhase2Count)),
                failedItem: failedItem,
                error: effectiveError,
                rolledBackCount: rolledBackCount,
                rollbackTotalCount: plan.count,
                hooks: hooks
            )
        }

        return finishSuccess(
            items: plan,
            origin: origin,
            protocolLabel: "FTP",
            totalSteps: totalSteps,
            makeTargetURL: makeTargetURL,
            hooks: hooks,
            onProgress: onProgress
        )
    }

    private static func executeRemote(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        protocolLabel: String,
        maxConcurrency: Int,
        makeTargetURL: @Sendable (BatchRenamePlanItem) -> URL,
        moveStep: @escaping @Sendable (String, String) async -> OpResult,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        if needsTwoPhaseRemote(plan: plan) {
            return await executeTwoPhase(
                plan: plan,
                origin: origin,
                protocolLabel: protocolLabel,
                maxConcurrency: maxConcurrency,
                makeTempTarget: { item, batchToken, index in
                    makeRemoteTempPath(for: item, batchToken: batchToken, index: index)
                },
                stageStep: { await moveStep($0.sourcePath, $1) },
                finalizeStep: { await moveStep($1, $0.targetPath) },
                rollbackPhase2Step: { await moveStep($0.targetPath, $1) },
                rollbackPhase1Step: { await moveStep($1, $0.sourcePath) },
                makeTargetURL: makeTargetURL,
                hooks: hooks,
                onProgress: onProgress
            )
        }

        return await executeSinglePhase(
            plan: plan,
            origin: origin,
            protocolLabel: protocolLabel,
            maxConcurrency: maxConcurrency,
            renameStep: { await moveStep($0.sourcePath, $0.targetPath) },
            rollbackStep: { await moveStep($0.targetPath, $0.sourcePath) },
            makeTargetURL: makeTargetURL,
            hooks: hooks,
            onProgress: onProgress
        )
    }

    private static func executeCloud(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        account: CloudDriveAccount,
        service: CloudDriveService,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let needsTwoPhase = needsTwoPhaseCloud(plan: plan)
        let providerLabel = account.provider.localizedTitle
        let maxConcurrency = concurrencyLimit(for: account.provider)

        let performRename: @Sendable (String, String) async -> OpResult = { fileID, newName in
            if let custom = hooks.renameCloud {
                return await custom(account, fileID, newName)
            }
            return await service.rename(account: account, fileID: fileID, newName: newName)
        }

        if needsTwoPhase {
            return await executeTwoPhase(
                plan: plan,
                origin: origin,
                protocolLabel: providerLabel,
                maxConcurrency: maxConcurrency,
                makeTempTarget: { _, batchToken, index in ".gotoo-rename-\(batchToken)-\(index)" },
                stageStep: { await performRename($0.sourcePath, $1) },
                finalizeStep: { item, _ in await performRename(item.sourcePath, item.targetName) },
                rollbackPhase2Step: { await performRename($0.sourcePath, $1) },
                rollbackPhase1Step: { item, _ in await performRename(item.sourcePath, item.originalName) },
                makeTargetURL: { $0.entry.url },
                hooks: hooks,
                onProgress: onProgress
            )
        }

        return await executeSinglePhase(
            plan: plan,
            origin: origin,
            protocolLabel: providerLabel,
            maxConcurrency: maxConcurrency,
            renameStep: { await performRename($0.sourcePath, $0.targetName) },
            rollbackStep: { await performRename($0.sourcePath, $0.originalName) },
            makeTargetURL: { $0.entry.url },
            hooks: hooks,
            onProgress: onProgress
        )
    }

    private static func runBoundedConcurrentPhase<Item: Sendable>(
        items: [Item],
        maxConcurrency: Int,
        totalSteps: Int,
        completedOffset: Int,
        progressName: @Sendable (Item) -> String,
        step: @escaping @Sendable (Item) async -> OpResult,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> PhaseExecutionSummary<Item> {
        guard !items.isEmpty else {
            return PhaseExecutionSummary(completed: [], failureError: nil, failedItem: nil)
        }

        if completedOffset == 0 {
            onProgress?(BatchRenameProgress(completed: 0, total: totalSteps, currentName: progressName(items[0])))
        }

        let limit = max(1, min(maxConcurrency, items.count))

        return await withTaskGroup(of: PhaseStepOutcome.self) { group in
            var nextIndex = 0
            var inFlight = 0
            var succeededMask = Array(repeating: false, count: items.count)
            var completedCount = 0
            var failureError: FileOpError?
            var failedIndex: Int?
            var stopped = false

            func scheduleAvailable() {
                while !stopped && inFlight < limit && nextIndex < items.count {
                    if Task.isCancelled {
                        if failureError == nil {
                            failureError = cancelledError()
                            failedIndex = nextIndex
                        }
                        stopped = true
                        break
                    }
                    let idx = nextIndex
                    let item = items[idx]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        let res = await step(item)
                        return PhaseStepOutcome(index: idx, result: res)
                    }
                }
            }

            scheduleAvailable()

            while let outcome = await group.next() {
                inFlight -= 1
                switch outcome.result {
                case .success:
                    succeededMask[outcome.index] = true
                    completedCount += 1
                    onProgress?(
                        BatchRenameProgress(
                            completed: completedOffset + completedCount,
                            total: totalSteps,
                            currentName: progressName(items[outcome.index])
                        )
                    )
                case .failure(let err):
                    if failureError == nil {
                        failureError = err
                        failedIndex = outcome.index
                    }
                    stopped = true
                }

                if Task.isCancelled && !stopped {
                    if failureError == nil {
                        failureError = cancelledError()
                        failedIndex = nextIndex < items.count ? nextIndex : outcome.index
                    }
                    stopped = true
                }

                if !stopped {
                    scheduleAvailable()
                }
            }

            let completed: [Item] = items.enumerated().compactMap { idx, item in
                succeededMask[idx] ? item : nil
            }
            let failedItem = failedIndex.map { items[$0] }
            return PhaseExecutionSummary(completed: completed, failureError: failureError, failedItem: failedItem)
        }
    }

    private static func executeSinglePhase(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        protocolLabel: String,
        maxConcurrency: Int,
        renameStep: @escaping @Sendable (BatchRenamePlanItem) async -> OpResult,
        rollbackStep: @escaping @Sendable (BatchRenamePlanItem) async -> OpResult,
        makeTargetURL: @Sendable (BatchRenamePlanItem) -> URL,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let phaseSummary = await runBoundedConcurrentPhase(
            items: plan,
            maxConcurrency: maxConcurrency,
            totalSteps: plan.count,
            completedOffset: 0,
            progressName: { $0.originalName },
            step: renameStep,
            onProgress: onProgress
        )

        if let failureError = phaseSummary.failureError {
            var rolledBackCount = 0
            for item in phaseSummary.completed.reversed() {
                if case .success = await rollbackStep(item) {
                    rolledBackCount += 1
                }
            }
            return finishFailure(
                protocolLabel: protocolLabel,
                completedItems: phaseSummary.completed,
                failedItem: phaseSummary.failedItem,
                error: failureError,
                rolledBackCount: rolledBackCount,
                rollbackTotalCount: phaseSummary.completed.count,
                hooks: hooks
            )
        }

        return finishSuccess(
            items: phaseSummary.completed,
            origin: origin,
            protocolLabel: protocolLabel,
            totalSteps: plan.count,
            makeTargetURL: makeTargetURL,
            hooks: hooks,
            onProgress: onProgress
        )
    }

    private static func executeTwoPhase(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        protocolLabel: String,
        maxConcurrency: Int,
        makeTempTarget: @Sendable (BatchRenamePlanItem, String, Int) -> String,
        stageStep: @escaping @Sendable (BatchRenamePlanItem, String) async -> OpResult,
        finalizeStep: @escaping @Sendable (BatchRenamePlanItem, String) async -> OpResult,
        rollbackPhase2Step: @escaping @Sendable (BatchRenamePlanItem, String) async -> OpResult,
        rollbackPhase1Step: @escaping @Sendable (BatchRenamePlanItem, String) async -> OpResult,
        makeTargetURL: @Sendable (BatchRenamePlanItem) -> URL,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let batchToken = String(UUID().uuidString.prefix(8))
        let totalSteps = plan.count * 2
        let stagedPlan: [StagedRenameItem] = plan.enumerated().map { index, item in
            StagedRenameItem(item: item, tempTarget: makeTempTarget(item, batchToken, index))
        }

        let phase1Summary = await runBoundedConcurrentPhase(
            items: stagedPlan,
            maxConcurrency: maxConcurrency,
            totalSteps: totalSteps,
            completedOffset: 0,
            progressName: { $0.item.originalName },
            step: { entry in await stageStep(entry.item, entry.tempTarget) },
            onProgress: onProgress
        )

        var failureError = phase1Summary.failureError
        var failedItem = phase1Summary.failedItem?.item
        var completedPhase2: [StagedRenameItem] = []

        // Strict barrier: Phase 2 begins only after every Phase 1 staging step succeeds.
        if failureError == nil {
            let phase2Summary = await runBoundedConcurrentPhase(
                items: phase1Summary.completed,
                maxConcurrency: maxConcurrency,
                totalSteps: totalSteps,
                completedOffset: plan.count,
                progressName: { $0.item.targetName },
                step: { entry in await finalizeStep(entry.item, entry.tempTarget) },
                onProgress: onProgress
            )
            completedPhase2 = phase2Summary.completed
            failureError = phase2Summary.failureError
            failedItem = phase2Summary.failedItem?.item
        }

        if let failureError {
            var rolledBackCount = 0
            for entry in completedPhase2.reversed() {
                _ = await rollbackPhase2Step(entry.item, entry.tempTarget)
            }
            for entry in phase1Summary.completed.reversed() {
                if case .success = await rollbackPhase1Step(entry.item, entry.tempTarget) {
                    rolledBackCount += 1
                }
            }
            return finishFailure(
                protocolLabel: protocolLabel,
                completedItems: completedPhase2.map(\.item),
                failedItem: failedItem,
                error: failureError,
                rolledBackCount: rolledBackCount,
                rollbackTotalCount: phase1Summary.completed.count,
                hooks: hooks
            )
        }

        return finishSuccess(
            items: completedPhase2.map(\.item),
            origin: origin,
            protocolLabel: protocolLabel,
            totalSteps: totalSteps,
            makeTargetURL: makeTargetURL,
            hooks: hooks,
            onProgress: onProgress
        )
    }

    private static func cancelledError() -> FileOpError {
        FileOpError(message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled"))
    }

    private static func finishFailure(
        protocolLabel: String,
        completedItems: [BatchRenamePlanItem],
        failedItem: BatchRenamePlanItem?,
        error: FileOpError,
        rolledBackCount: Int,
        rollbackTotalCount: Int,
        hooks: BatchRenameExecutorHooks
    ) -> Result<BatchRenameExecutionResult, FileOpError> {
        var logLines = completedItems.map { "[\(protocolLabel) ROLLED BACK] \($0.originalName) → \($0.targetName)" }
        if let failedItem {
            logLines.append("[\(protocolLabel) FAILED] \(failedItem.originalName) → \(failedItem.targetName): \(error.message)")
        }
        _ = writeLog(lines: logLines, hooks: hooks)
        let summaryMessage = String(
            format: GotooL10n.text(
                "batchRename.error.remotePartialFailure",
                defaultValue: "%@ (rolled back %lld of %lld staged items)"
            ),
            error.message,
            Int64(rolledBackCount),
            Int64(rollbackTotalCount)
        )
        return .failure(FileOpError(message: rollbackTotalCount == 0 ? error.message : summaryMessage))
    }

    private static func finishSuccess(
        items: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        protocolLabel: String,
        totalSteps: Int,
        makeTargetURL: @Sendable (BatchRenamePlanItem) -> URL,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) -> Result<BatchRenameExecutionResult, FileOpError> {
        onProgress?(BatchRenameProgress(completed: totalSteps, total: totalSteps, currentName: ""))
        let completed = items.map {
            (from: $0.entry.url, to: makeTargetURL($0), oldName: $0.originalName, newName: $0.targetName)
        }
        let logLines = completed.map { "[\(protocolLabel)] \($0.oldName) → \($0.newName)" }
        let logURL = writeLog(lines: logLines, hooks: hooks)
        return .success(BatchRenameExecutionResult(origin: origin, completed: completed, isUndoable: false, logURL: logURL))
    }

    private static func writeLog(lines: [String], hooks: BatchRenameExecutorHooks) -> URL? {
        if let custom = hooks.writeLog {
            return custom(lines)
        }
        return RenamePresetStore.writeLog(lines: lines)
    }
}
