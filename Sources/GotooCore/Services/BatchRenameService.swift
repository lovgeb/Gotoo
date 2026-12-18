import Foundation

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
    case local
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
        case .local:
            return []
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
    public var renameCloud: (@Sendable (CloudDriveAccount, String, String) async -> OpResult)?
    public var writeLog: (@Sendable ([String]) -> URL?)?

    public init(
        renameLocalBatch: (@Sendable ([(source: URL, newName: String)]) -> Result<[(from: URL, to: URL)], FileOpError>)? = nil,
        runSFTPCommands: (@Sendable (ServerConnectionConfig, [String], String?, TailscaleDialRoute?, Bool) -> Result<String, FileOpError>)? = nil,
        moveWebDAV: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) async -> OpResult)? = nil,
        renameFTP: (@Sendable (ServerConnectionConfig, String, String, String?, TailscaleDialRoute?) -> OpResult)? = nil,
        renameCloud: (@Sendable (CloudDriveAccount, String, String) async -> OpResult)? = nil,
        writeLog: (@Sendable ([String]) -> URL?)? = nil
    ) {
        self.renameLocalBatch = renameLocalBatch
        self.runSFTPCommands = runSFTPCommands
        self.moveWebDAV = moveWebDAV
        self.renameFTP = renameFTP
        self.renameCloud = renameCloud
        self.writeLog = writeLog
    }
}

private final class SFTPProcessCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func attach(_ proc: Process) {
        let shouldTerminate: Bool = lock.withLock {
            process = proc
            return cancelled
        }
        if shouldTerminate && proc.isRunning {
            proc.terminate()
        }
    }

    func cancel() {
        let proc: Process? = lock.withLock {
            cancelled = true
            return process
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

/// 协议感知批量重命名调度器（Local / SFTP / WebDAV / FTP / Google Drive / 123 Pan）。
public enum BatchRenameService {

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
                    return await executeTwoPhaseRemote(
                        plan: plan,
                        origin: origin,
                        protocolLabel: "WebDAV",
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
                case .ftp:
                    return await executeTwoPhaseRemote(
                        plan: plan,
                        origin: origin,
                        protocolLabel: "FTP",
                        makeTargetURL: { item in
                            NetworkService.buildFTPURL(
                                config: config,
                                remotePath: item.targetPath,
                                ensureTrailingSlash: item.entry.isDirectory
                            ) ?? item.entry.url
                        },
                        moveStep: { fromPath, toPath in
                            if let custom = hooks.renameFTP {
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

    private static func executeTwoPhaseRemote(
        plan: [BatchRenamePlanItem],
        origin: BatchRenameOrigin,
        protocolLabel: String,
        makeTargetURL: (BatchRenamePlanItem) -> URL,
        moveStep: @Sendable (String, String) async -> OpResult,
        hooks: BatchRenameExecutorHooks,
        onProgress: (@Sendable (BatchRenameProgress) -> Void)?
    ) async -> Result<BatchRenameExecutionResult, FileOpError> {
        let batchToken = String(UUID().uuidString.prefix(8))
        let totalSteps = plan.count * 2
        var completedStepCount = 0
        var staged: [(item: BatchRenamePlanItem, tempPath: String)] = []
        var completedPhase2: [(item: BatchRenamePlanItem, tempPath: String)] = []
        var failureError: FileOpError?
        var failedItem: BatchRenamePlanItem?

        for (index, item) in plan.enumerated() {
            if Task.isCancelled {
                failureError = FileOpError(
                    message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled")
                )
                failedItem = item
                break
            }
            let parent = (item.sourcePath as NSString).deletingLastPathComponent
            let tempPath = joinedRemotePath(parent: parent.isEmpty ? "/" : parent, child: ".gotoo-rename-\(batchToken)-\(index)")
            onProgress?(BatchRenameProgress(completed: completedStepCount, total: totalSteps, currentName: item.originalName))
            let res = await moveStep(item.sourcePath, tempPath)
            if case .failure(let err) = res {
                failureError = err
                failedItem = item
                break
            }
            staged.append((item, tempPath))
            completedStepCount += 1
        }

        if failureError == nil {
            for entry in staged {
                if Task.isCancelled {
                    failureError = FileOpError(
                        message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled")
                    )
                    failedItem = entry.item
                    break
                }
                onProgress?(BatchRenameProgress(completed: completedStepCount, total: totalSteps, currentName: entry.item.targetName))
                let res = await moveStep(entry.tempPath, entry.item.targetPath)
                if case .failure(let err) = res {
                    failureError = err
                    failedItem = entry.item
                    break
                }
                completedPhase2.append(entry)
                completedStepCount += 1
            }
        }

        if let failureError {
            var rolledBackCount = 0
            for entry in completedPhase2.reversed() {
                _ = await moveStep(entry.item.targetPath, entry.tempPath)
            }
            for entry in staged.reversed() {
                if case .success = await moveStep(entry.tempPath, entry.item.sourcePath) {
                    rolledBackCount += 1
                }
            }
            var logLines: [String] = []
            for entry in completedPhase2 {
                logLines.append("[\(protocolLabel) COMPLETED/ROLLED BACK] \(entry.item.originalName) → \(entry.item.targetName)")
            }
            if let failedItem {
                logLines.append("[\(protocolLabel) FAILED] \(failedItem.originalName) → \(failedItem.targetName): \(failureError.message)")
            }
            _ = writeLog(lines: logLines, hooks: hooks)
            let summaryMessage = String(
                format: GotooL10n.text(
                    "batchRename.error.remotePartialFailure",
                    defaultValue: "%@ (rolled back %lld of %lld staged items)"
                ),
                failureError.message,
                Int64(rolledBackCount),
                Int64(staged.count)
            )
            return .failure(FileOpError(message: staged.isEmpty ? failureError.message : summaryMessage))
        }

        onProgress?(BatchRenameProgress(completed: totalSteps, total: totalSteps, currentName: ""))
        let completed = completedPhase2.map { entry in
            (
                from: entry.item.entry.url,
                to: makeTargetURL(entry.item),
                oldName: entry.item.originalName,
                newName: entry.item.targetName
            )
        }
        let logLines = completed.map { "[\(protocolLabel)] \($0.oldName) → \($0.newName)" }
        let logURL = writeLog(lines: logLines, hooks: hooks)
        return .success(
            BatchRenameExecutionResult(
                origin: origin,
                completed: completed,
                isUndoable: false,
                logURL: logURL
            )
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
        let originalNames = Set(plan.map(\.originalName))
        let needsTwoPhase = plan.contains { originalNames.contains($0.targetName) }
        let providerLabel = account.provider.localizedTitle

        func performRename(fileID: String, newName: String) async -> OpResult {
            if let custom = hooks.renameCloud {
                return await custom(account, fileID, newName)
            }
            return await service.rename(account: account, fileID: fileID, newName: newName)
        }

        if needsTwoPhase {
            let batchToken = String(UUID().uuidString.prefix(8))
            let totalSteps = plan.count * 2
            var completedStepCount = 0
            var staged: [(item: BatchRenamePlanItem, tempName: String)] = []
            var completedPhase2: [(item: BatchRenamePlanItem, tempName: String)] = []
            var failureError: FileOpError?
            var failedItem: BatchRenamePlanItem?

            for (index, item) in plan.enumerated() {
                if Task.isCancelled {
                    failureError = FileOpError(
                        message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled")
                    )
                    failedItem = item
                    break
                }
                let tempName = ".gotoo-rename-\(batchToken)-\(index)"
                onProgress?(BatchRenameProgress(completed: completedStepCount, total: totalSteps, currentName: item.originalName))
                let res = await performRename(fileID: item.sourcePath, newName: tempName)
                if case .failure(let err) = res {
                    failureError = err
                    failedItem = item
                    break
                }
                staged.append((item, tempName))
                completedStepCount += 1
            }

            if failureError == nil {
                for entry in staged {
                    if Task.isCancelled {
                        failureError = FileOpError(
                            message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled")
                        )
                        failedItem = entry.item
                        break
                    }
                    onProgress?(BatchRenameProgress(completed: completedStepCount, total: totalSteps, currentName: entry.item.targetName))
                    let res = await performRename(fileID: entry.item.sourcePath, newName: entry.item.targetName)
                    if case .failure(let err) = res {
                        failureError = err
                        failedItem = entry.item
                        break
                    }
                    completedPhase2.append(entry)
                    completedStepCount += 1
                }
            }

            if let failureError {
                var rolledBackCount = 0
                for entry in completedPhase2.reversed() {
                    _ = await performRename(fileID: entry.item.sourcePath, newName: entry.tempName)
                }
                for entry in staged.reversed() {
                    if case .success = await performRename(fileID: entry.item.sourcePath, newName: entry.item.originalName) {
                        rolledBackCount += 1
                    }
                }
                var logLines = completedPhase2.map { "[\(providerLabel) ROLLED BACK] \($0.item.originalName) → \($0.item.targetName)" }
                if let failedItem {
                    logLines.append("[\(providerLabel) FAILED] \(failedItem.originalName) → \(failedItem.targetName): \(failureError.message)")
                }
                _ = writeLog(lines: logLines, hooks: hooks)
                let summaryMessage = String(
                    format: GotooL10n.text(
                        "batchRename.error.remotePartialFailure",
                        defaultValue: "%@ (rolled back %lld of %lld staged items)"
                    ),
                    failureError.message,
                    Int64(rolledBackCount),
                    Int64(staged.count)
                )
                return .failure(FileOpError(message: staged.isEmpty ? failureError.message : summaryMessage))
            }

            onProgress?(BatchRenameProgress(completed: totalSteps, total: totalSteps, currentName: ""))
            let completed = completedPhase2.map { entry in
                (from: entry.item.entry.url, to: entry.item.entry.url, oldName: entry.item.originalName, newName: entry.item.targetName)
            }
            let logLines = completed.map { "[\(providerLabel)] \($0.oldName) → \($0.newName)" }
            let logURL = writeLog(lines: logLines, hooks: hooks)
            return .success(
                BatchRenameExecutionResult(origin: origin, completed: completed, isUndoable: false, logURL: logURL)
            )
        }

        // Direct single-phase cloud rename (no overlapping names in batch)
        var completedItems: [BatchRenamePlanItem] = []
        var failureError: FileOpError?
        var failedItem: BatchRenamePlanItem?

        for (index, item) in plan.enumerated() {
            if Task.isCancelled {
                failureError = FileOpError(
                    message: GotooL10n.text("batchRename.error.cancelled", defaultValue: "Batch rename was cancelled")
                )
                failedItem = item
                break
            }
            onProgress?(BatchRenameProgress(completed: index, total: plan.count, currentName: item.originalName))
            let res = await performRename(fileID: item.sourcePath, newName: item.targetName)
            if case .failure(let err) = res {
                failureError = err
                failedItem = item
                break
            }
            completedItems.append(item)
        }

        if let failureError {
            var rolledBackCount = 0
            for item in completedItems.reversed() {
                if case .success = await performRename(fileID: item.sourcePath, newName: item.originalName) {
                    rolledBackCount += 1
                }
            }
            var logLines = completedItems.map { "[\(providerLabel) ROLLED BACK] \($0.originalName) → \($0.targetName)" }
            if let failedItem {
                logLines.append("[\(providerLabel) FAILED] \(failedItem.originalName) → \(failedItem.targetName): \(failureError.message)")
            }
            _ = writeLog(lines: logLines, hooks: hooks)
            let summaryMessage = String(
                format: GotooL10n.text(
                    "batchRename.error.remotePartialFailure",
                    defaultValue: "%@ (rolled back %lld of %lld staged items)"
                ),
                failureError.message,
                Int64(rolledBackCount),
                Int64(completedItems.count)
            )
            return .failure(FileOpError(message: completedItems.isEmpty ? failureError.message : summaryMessage))
        }

        onProgress?(BatchRenameProgress(completed: plan.count, total: plan.count, currentName: ""))
        let completed = completedItems.map { item in
            (from: item.entry.url, to: item.entry.url, oldName: item.originalName, newName: item.targetName)
        }
        let logLines = completed.map { "[\(providerLabel)] \($0.oldName) → \($0.newName)" }
        let logURL = writeLog(lines: logLines, hooks: hooks)
        return .success(
            BatchRenameExecutionResult(origin: origin, completed: completed, isUndoable: false, logURL: logURL)
        )
    }

    private static func writeLog(lines: [String], hooks: BatchRenameExecutorHooks) -> URL? {
        if let custom = hooks.writeLog {
            return custom(lines)
        }
        return RenamePresetStore.writeLog(lines: lines)
    }
}
