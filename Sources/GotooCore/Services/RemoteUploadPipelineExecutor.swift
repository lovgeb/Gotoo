import Foundation

internal struct RemoteUploadTarget: Sendable, Equatable {
    let localURL: URL
    let remoteTarget: String
    var resumeExisting: Bool = false
}

internal struct RemoteUploadOptions: Sendable {
    internal enum SFTPMode: Sendable, Equatable {
        case batchWhenNoResume
        case perItemPrepared(failOnPlanError: Bool, wrapItemErrors: Bool)
    }

    var cancellationMessage: String
    var errorSeparator: String = ": "
    var unsupportedProtocolMessage: String
    var webDAVMaxConcurrency: Int = 4
    var webDAVSessionPool: WebDAVSessionPool = .shared
    var ftpMaxConcurrency: Int = FTPService.defaultMaxConcurrency
    var checkPauseBeforeStart: Bool = false
    var checkCancellationOnFTPDirectoryError: Bool = false
    var recordFTPDirectoryErrorEntries: Bool = false
    var recordFTPBatchErrorEntries: Bool = true
    var recordSFTPErrorEntries: Bool = true
    var allowSingleItemFTPFallback: Bool = false
    var reportFinalProgressOnFTPSuccess: Bool = false
    var sftpMode: SFTPMode = .batchWhenNoResume
    var processRegistry: ActiveTransferRegistry<ObjectIdentifier, Process>? = nil
}

internal enum RemoteUploadPipelineExecutor {
    internal enum SFTPUploadPreparation: Sendable, Equatable {
        case skippedRoot
        case filteredBatch(LocalDirectoryUploadPlanner.UploadPlan)
        case directUpload(knownTotalBytes: Int64)
    }

    internal typealias ProgressCallback = @Sendable (Double, Int64, Int64) -> Void

    internal struct Hooks: Sendable {
        var createWebDAVDirectories: (@Sendable ([String], Int, WebDAVSessionPool) async -> OpResult)?
        var uploadWebDAVBatch: (@Sendable ([NetworkService.WebDAVUploadItem], Int, WebDAVSessionPool, @escaping ProgressCallback) async -> OpResult)?
        var createFTPDirectories: (@Sendable ([String]) -> OpResult)?
        var uploadFTPBatch: (@Sendable ([FTPService.FTPUploadItem], Int, @escaping ProgressCallback) async -> FTPService.FTPBatchUploadResult)?
        var uploadFTP: (@Sendable (URL, String, @escaping ProgressCallback) -> OpResult)?
        var uploadSFTPBatch:
            (
                @Sendable (
                    [NetworkService.SFTPUploadItem], TaskQueue.TaskItem?, [TransferSkipRule],
                    LocalDirectoryUploadPlanner.UploadPlan?, @escaping ProgressCallback
                ) -> OpResult
            )?
        var uploadSFTP: (@Sendable (URL, String, Bool, Int64, @escaping ProgressCallback) -> OpResult)?
        var planWebDAVTarget: (@Sendable (URL, String, [TransferSkipRule]) -> Result<LocalDirectoryUploadPlanner.UploadPlan, FileOpError>)?
    }

    internal static func prepareSFTPUpload(
        localURL: URL,
        remotePath: String,
        skipRules: [TransferSkipRule]
    ) -> Result<SFTPUploadPreparation, FileOpError> {
        if !skipRules.isEmpty {
            let rootCandidate = TransferSkipCandidate(localURL: localURL, relativePath: localURL.lastPathComponent)
            if TransferSkipRuleEngine.shouldSkip(rootCandidate, rules: skipRules) {
                return .success(.skippedRoot)
            }
            if FileService.isRealDirectory(localURL) {
                switch LocalDirectoryUploadPlanner.plan(localURL: localURL, remoteRootPath: remotePath, skipRules: skipRules) {
                case .success(let plan):
                    return plan.skippedCount > 0
                        ? .success(.filteredBatch(plan))
                        : .success(.directUpload(knownTotalBytes: max(0, plan.totalBytes)))
                case .failure(let err):
                    return .failure(err)
                }
            }
        }
        return .success(.directUpload(knownTotalBytes: max(0, FileService.totalByteSize(of: [localURL]))))
    }

    internal static func execute(
        config: ServerConnectionConfig,
        targets: [RemoteUploadTarget],
        password: String?,
        s3SessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        options: RemoteUploadOptions,
        hooks: Hooks? = nil,
        onProgress: @escaping ProgressCallback
    ) async -> OpResult {
        let effectiveTargets: [RemoteUploadTarget] =
            taskItem.disableResumeOnNextRetry
            ? targets.map { RemoteUploadTarget(localURL: $0.localURL, remoteTarget: $0.remoteTarget, resumeExisting: false) }
            : targets
        return await Runner(
            config: config, targets: effectiveTargets, password: password, s3SessionToken: s3SessionToken, tailscaleRoute: tailscaleRoute,
            taskItem: taskItem, options: options, hooks: hooks, onProgress: onProgress
        ).run()
    }

    private struct PreparedSFTPItem: Sendable {
        let target: RemoteUploadTarget
        let plan: LocalDirectoryUploadPlanner.UploadPlan?
        let byteSize: Int64
    }

    private struct Runner: Sendable {
        let config: ServerConnectionConfig
        let targets: [RemoteUploadTarget]
        let password: String?
        let s3SessionToken: String?
        let tailscaleRoute: TailscaleDialRoute?
        let taskItem: TaskQueue.TaskItem
        let options: RemoteUploadOptions
        let hooks: Hooks?
        let onProgress: ProgressCallback

        func run() async -> OpResult {
            if options.checkPauseBeforeStart, !(await waitIfPausedOrCancelled()) {
                return .failure(FileOpError(message: options.cancellationMessage))
            }
            let skipRules = TransferSkipRuleEngine.resolveActiveRules(for: config)
            switch config.kind {
            case .webdav: return await executeWebDAV(skipRules: skipRules)
            case .ftp: return await executeFTP(skipRules: skipRules)
            case .sftp: return await executeSFTP(skipRules: skipRules)
            case .s3: return await executeS3(skipRules: skipRules)
            case .ssh, .smb: return .failure(FileOpError(message: options.unsupportedProtocolMessage))
            }
        }

        private func executeS3(skipRules: [TransferSkipRule]) async -> OpResult {
            var directoriesToCreate: [String] = []
            var seenDirectories: Set<String> = []
            var uploadItems: [(localURL: URL, remotePath: String)] = []

            for target in targets {
                if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                    localURL: target.localURL,
                    remoteRootPath: target.remoteTarget,
                    skipRules: skipRules
                ) {
                    if plan.skippedCount > 0 { taskItem.incrementSkippedCount(by: plan.skippedCount) }
                    for dir in plan.directories where seenDirectories.insert(dir).inserted {
                        directoriesToCreate.append(dir)
                    }
                    for file in plan.files {
                        uploadItems.append((localURL: file.localURL, remotePath: file.remotePath))
                    }
                } else {
                    uploadItems.append((localURL: target.localURL, remotePath: target.remoteTarget))
                }
            }

            for dir in directoriesToCreate {
                if taskItem.isCancelled {
                    return .failure(FileOpError(message: options.cancellationMessage))
                }
                _ = await NetworkService.createS3Directory(
                    config: config,
                    remotePath: dir,
                    password: password,
                    sessionToken: s3SessionToken,
                    tailscaleRoute: tailscaleRoute
                )
            }

            let totalCount = max(1, uploadItems.count)
            for (index, item) in uploadItems.enumerated() {
                if taskItem.isCancelled {
                    return .failure(FileOpError(message: options.cancellationMessage))
                }
                let result = await NetworkService.uploadS3(
                    localURL: item.localURL,
                    config: config,
                    remotePath: item.remotePath,
                    password: password,
                    sessionToken: s3SessionToken,
                    tailscaleRoute: tailscaleRoute
                )
                if case .failure(let err) = result {
                    return .failure(err)
                }
                onProgress(Double(index + 1) / Double(totalCount), Int64(index + 1), Int64(totalCount))
            }
            return .success(())
        }

        private func effectiveBatchConcurrency(default defaultLimit: Int) -> Int {
            let safeDefault = max(1, defaultLimit)
            if let serverCap = config.effectiveMaxConcurrentTransfers {
                return max(1, min(safeDefault, serverCap))
            }
            return safeDefault
        }

        private func executeWebDAV(skipRules: [TransferSkipRule]) async -> OpResult {
            let webDAVConcurrency = effectiveBatchConcurrency(default: options.webDAVMaxConcurrency)
            struct WebDAVScanResult: Sendable {
                let directories: [String]
                let items: [NetworkService.WebDAVUploadItem]
                let skippedCount: Int
            }

            let planTarget = hooks?.planWebDAVTarget
            let scan = await BlockingIOExecutor.run {
                var directoriesToCreate: [String] = []
                var seenDirectories: Set<String> = []
                var uploadItems: [NetworkService.WebDAVUploadItem] = []
                var skippedCount = 0

                for target in targets {
                    let planResult =
                        planTarget?(target.localURL, target.remoteTarget, skipRules)
                        ?? LocalDirectoryUploadPlanner.plan(
                            localURL: target.localURL, remoteRootPath: target.remoteTarget, skipRules: skipRules
                        )
                    if case .success(let plan) = planResult {
                        skippedCount += plan.skippedCount
                        for dir in plan.directories where seenDirectories.insert(dir).inserted {
                            directoriesToCreate.append(dir)
                        }
                        uploadItems.append(
                            contentsOf: plan.files.map {
                                NetworkService.WebDAVUploadItem(localURL: $0.localURL, remotePath: $0.remotePath, byteSize: $0.size)
                            }
                        )
                    } else {
                        uploadItems.append(NetworkService.WebDAVUploadItem(localURL: target.localURL, remotePath: target.remoteTarget))
                    }
                }
                return WebDAVScanResult(
                    directories: directoriesToCreate,
                    items: uploadItems,
                    skippedCount: skippedCount
                )
            }

            if scan.skippedCount > 0 { taskItem.incrementSkippedCount(by: scan.skippedCount) }

            if !scan.directories.isEmpty {
                let mkRes: OpResult
                if let hook = hooks?.createWebDAVDirectories {
                    mkRes = await hook(scan.directories, webDAVConcurrency, options.webDAVSessionPool)
                } else {
                    mkRes = await NetworkService.createWebDAVDirectoriesBatch(
                        remotePaths: scan.directories, config: config, password: password, tailscaleRoute: tailscaleRoute,
                        allowExisting: true, maxConcurrency: webDAVConcurrency, taskItem: taskItem, sessionPool: options.webDAVSessionPool
                    )
                }
                if case .failure(let err) = mkRes { return .failure(err) }
            }

            let uploadRes: OpResult
            if let hook = hooks?.uploadWebDAVBatch {
                uploadRes = await hook(scan.items, webDAVConcurrency, options.webDAVSessionPool, onProgress)
            } else {
                uploadRes = await NetworkService.uploadWebDAVBatch(
                    items: scan.items, config: config, password: password, tailscaleRoute: tailscaleRoute,
                    maxConcurrency: webDAVConcurrency, taskItem: taskItem, sessionPool: options.webDAVSessionPool, onProgress: onProgress
                )
            }
            guard case .success = uploadRes else { return uploadRes }
            let verifyItems = scan.items.map {
                TransferChecksumVerifier.VerificationItem(localURL: $0.localURL, remotePath: $0.remotePath, byteCount: $0.byteSize)
            }
            return await verifyUploadedItems(verifyItems)
        }

        private func executeFTP(skipRules: [TransferSkipRule]) async -> OpResult {
            struct FTPScanResult: Sendable {
                let directories: [String]
                let items: [FTPService.FTPUploadItem]
                let skippedCount: Int
                let totalBytes: Int64
                let singleItemFallback: RemoteUploadTarget?
            }

            let allowFallback = options.allowSingleItemFTPFallback && targets.count == 1
            let scan = await BlockingIOExecutor.run {
                var allDirectories: [String] = []
                var uploadItems: [FTPService.FTPUploadItem] = []
                var skippedCount = 0
                var totalBytes: Int64 = 0

                for target in targets {
                    if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                        localURL: target.localURL, remoteRootPath: target.remoteTarget, skipRules: skipRules
                    ) {
                        skippedCount += plan.skippedCount
                        totalBytes += max(0, plan.totalBytes)
                        allDirectories.append(contentsOf: plan.directories)
                        uploadItems.append(
                            contentsOf: plan.files.map {
                                FTPService.FTPUploadItem(
                                    localURL: $0.localURL, remotePath: $0.remotePath, byteSize: $0.size,
                                    resumeExisting: target.resumeExisting && plan.directories.isEmpty
                                )
                            }
                        )
                    } else if allowFallback {
                        return FTPScanResult(directories: [], items: [], skippedCount: 0, totalBytes: 0, singleItemFallback: target)
                    } else {
                        let sz = max(0, FileService.totalByteSize(of: [target.localURL]))
                        totalBytes += sz
                        uploadItems.append(
                            FTPService.FTPUploadItem(
                                localURL: target.localURL, remotePath: target.remoteTarget, byteSize: sz, resumeExisting: target.resumeExisting
                            )
                        )
                    }
                }
                return FTPScanResult(
                    directories: allDirectories, items: uploadItems, skippedCount: skippedCount, totalBytes: totalBytes, singleItemFallback: nil
                )
            }

            if let fallback = scan.singleItemFallback {
                let fallbackRes: OpResult
                if let hook = hooks?.uploadFTP {
                    fallbackRes = await BlockingIOExecutor.run { hook(fallback.localURL, fallback.remoteTarget, onProgress) }
                } else {
                    fallbackRes = await PasteRoutingService.runTrackedSubprocess(
                        processRegistry: options.processRegistry,
                        taskItem: taskItem
                    ) { onProcessCreated in
                        NetworkService.uploadFTP(
                            localURL: fallback.localURL, config: config, remotePath: fallback.remoteTarget, password: password,
                            tailscaleRoute: tailscaleRoute,
                            isCancelled: { taskItem.isCancelled }, isPaused: { taskItem.isPaused }, waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                            onProgress: onProgress, onProcessCreated: onProcessCreated
                        )
                    }
                }
                guard case .success = fallbackRes else { return fallbackRes }
                let verifyItems = await BlockingIOExecutor.run(qos: .userInitiated) {
                    TransferChecksumVerifier.collectVerificationItems(localURL: fallback.localURL, remotePath: fallback.remoteTarget)
                }
                return await verifyUploadedItems(verifyItems)
            }

            if scan.skippedCount > 0 { taskItem.incrementSkippedCount(by: scan.skippedCount) }

            if !scan.directories.isEmpty {
                if !(await waitIfPausedOrCancelled()) {
                    return .failure(FileOpError(message: options.cancellationMessage))
                }
                let directoriesToCreate = scan.directories
                let mkRes = await BlockingIOExecutor.run {
                    if let hook = hooks?.createFTPDirectories { return hook(directoriesToCreate) }
                    return NetworkService.createFTPDirectoriesBatch(
                        config: config, remotePaths: directoriesToCreate, password: password,
                        tailscaleRoute: tailscaleRoute, allowExisting: true, isCancelled: { taskItem.isCancelled }
                    )
                }
                if case .failure(let err) = mkRes {
                    if options.checkCancellationOnFTPDirectoryError && (taskItem.isCancelled || Task.isCancelled) {
                        return .failure(FileOpError(message: options.cancellationMessage))
                    }
                    if options.recordFTPDirectoryErrorEntries {
                        let firstDirName = (directoriesToCreate.first as NSString?)?.lastPathComponent ?? config.name
                        taskItem.stagedErrorEntries = [TaskQueue.TaskErrorEntry(itemName: firstDirName, sourcePath: nil, message: err.message)]
                    }
                    return .failure(err)
                }
            }

            if !scan.items.isEmpty || !allowFallback {
                let ftpConcurrency = effectiveBatchConcurrency(default: options.ftpMaxConcurrency)
                let batchResult: FTPService.FTPBatchUploadResult
                if let hook = hooks?.uploadFTPBatch {
                    batchResult = await hook(scan.items, ftpConcurrency, onProgress)
                } else {
                    batchResult = await NetworkService.uploadFTPBatch(
                        items: scan.items, config: config, password: password, tailscaleRoute: tailscaleRoute,
                        maxConcurrency: ftpConcurrency, taskItem: taskItem, onProgress: onProgress
                    )
                }
                if batchResult.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                    return .failure(FileOpError(message: options.cancellationMessage))
                }
                if !batchResult.failures.isEmpty {
                    if options.recordFTPBatchErrorEntries {
                        taskItem.stagedErrorEntries = batchResult.failures.map {
                            TaskQueue.TaskErrorEntry(itemName: $0.item.localURL.lastPathComponent, sourcePath: $0.item.localURL.path, message: $0.error.message)
                        }
                    }
                    let messages = batchResult.failures.map { "\($0.item.localURL.lastPathComponent)\(options.errorSeparator)\($0.error.message)" }
                    return .failure(FileOpError(message: messages.joined(separator: "\n")))
                }
            }

            if options.reportFinalProgressOnFTPSuccess {
                let effectiveTotalBytes = max(Int64(1), scan.totalBytes)
                onProgress(1.0, effectiveTotalBytes, effectiveTotalBytes)
            }
            let verifyItems = scan.items.map {
                TransferChecksumVerifier.VerificationItem(localURL: $0.localURL, remotePath: $0.remotePath, byteCount: $0.byteSize)
            }
            return await verifyUploadedItems(verifyItems)
        }

        private func executeSFTP(skipRules: [TransferSkipRule]) async -> OpResult {
            switch options.sftpMode {
            case .batchWhenNoResume:
                if !targets.contains(where: \.resumeExisting) {
                    let sftpItems = await BlockingIOExecutor.run {
                        targets.map { NetworkService.SFTPUploadItem(localURL: $0.localURL, remotePath: $0.remoteTarget) }
                    }
                    let batchRes = await runSFTPBatch(
                        items: sftpItems, batchTaskItem: taskItem, skipRules: skipRules, precomputedPlan: nil, onProgress: onProgress
                    )
                    guard case .success = batchRes else { return batchRes }
                    let verifyItems = await collectSFTPVerificationItems(targets: targets, skipRules: skipRules)
                    return await verifyUploadedItems(verifyItems)
                }
                let sizedItems = await BlockingIOExecutor.run {
                    targets.map { PreparedSFTPItem(target: $0, plan: nil, byteSize: max(0, FileService.totalByteSize(of: [$0.localURL]))) }
                }
                return await executeSFTPItems(sizedItems, totalBytes: sizedItems.reduce(Int64(0)) { $0 + $1.byteSize }, skipRules: skipRules)

            case .perItemPrepared(let failOnPlanError, let wrapItemErrors):
                if !wrapItemErrors, let target = targets.first, targets.count == 1 {
                    return await executeSinglePreparedSFTP(target: target, skipRules: skipRules)
                }
                let scanResult = await BlockingIOExecutor.run { () -> Result<(items: [PreparedSFTPItem], totalBytes: Int64, skippedCount: Int), FileOpError> in
                    var prepared: [PreparedSFTPItem] = []
                    prepared.reserveCapacity(targets.count)
                    var totalBytes: Int64 = 0
                    var skippedCount = 0
                    for target in targets {
                        switch prepareSFTPUpload(localURL: target.localURL, remotePath: target.remoteTarget, skipRules: skipRules) {
                        case .success(.skippedRoot):
                            skippedCount += 1
                        case .success(.filteredBatch(let plan)):
                            skippedCount += plan.skippedCount
                            let safeBytes = max(0, plan.totalBytes)
                            prepared.append(PreparedSFTPItem(target: target, plan: plan, byteSize: safeBytes))
                            totalBytes += safeBytes
                        case .success(.directUpload(let knownTotalBytes)):
                            let safeBytes = max(0, knownTotalBytes)
                            prepared.append(PreparedSFTPItem(target: target, plan: nil, byteSize: safeBytes))
                            totalBytes += safeBytes
                        case .failure(let err):
                            if failOnPlanError { return .failure(err) }
                            let sz = max(0, FileService.totalByteSize(of: [target.localURL]))
                            prepared.append(PreparedSFTPItem(target: target, plan: nil, byteSize: sz))
                            totalBytes += sz
                        }
                    }
                    return .success((items: prepared, totalBytes: totalBytes, skippedCount: skippedCount))
                }
                switch scanResult {
                case .failure(let err): return .failure(err)
                case .success(let scan):
                    if scan.skippedCount > 0 { taskItem.incrementSkippedCount(by: scan.skippedCount) }
                    return await executeSFTPItems(scan.items, totalBytes: scan.totalBytes, skipRules: skipRules)
                }
            }
        }

        private func executeSinglePreparedSFTP(target: RemoteUploadTarget, skipRules: [TransferSkipRule]) async -> OpResult {
            let prepResult = await BlockingIOExecutor.run {
                prepareSFTPUpload(localURL: target.localURL, remotePath: target.remoteTarget, skipRules: skipRules)
            }
            switch prepResult {
            case .failure(let err): return .failure(err)
            case .success(.skippedRoot):
                taskItem.incrementSkippedCount()
                onProgress(1.0, 0, 0)
                return .success(())
            case .success(.filteredBatch(let plan)):
                let item = NetworkService.SFTPUploadItem(localURL: target.localURL, remotePath: target.remoteTarget, byteSize: plan.totalBytes)
                let res = await runSFTPBatch(items: [item], batchTaskItem: taskItem, skipRules: skipRules, precomputedPlan: plan, onProgress: onProgress)
                guard case .success = res else { return res }
                let verifyItems = plan.files.map {
                    TransferChecksumVerifier.VerificationItem(localURL: $0.localURL, remotePath: $0.remotePath, byteCount: $0.size)
                }
                return await verifyUploadedItems(verifyItems)
            case .success(.directUpload(let knownTotalBytes)):
                let res = await runSingleSFTP(target: target, knownTotalBytes: knownTotalBytes, onProgress: onProgress)
                guard case .success = res else { return res }
                let verifyItems = await BlockingIOExecutor.run(qos: .userInitiated) {
                    TransferChecksumVerifier.collectVerificationItems(localURL: target.localURL, remotePath: target.remoteTarget)
                }
                return await verifyUploadedItems(verifyItems)
            }
        }

        private func executeSFTPItems(_ items: [PreparedSFTPItem], totalBytes: Int64, skipRules: [TransferSkipRule]) async -> OpResult {
            let effectiveTotalBytes = max(Int64(1), totalBytes)
            var completedBefore: Int64 = 0
            var failures: [String] = []
            var errorEntries: [TaskQueue.TaskErrorEntry] = []

            for entry in items {
                if !(await waitIfPausedOrCancelled()) {
                    return .failure(FileOpError(message: options.cancellationMessage))
                }
                let baseBytes = completedBefore
                let itemSize = max(0, entry.byteSize)
                let itemProgress: ProgressCallback = { _, itemDone, _ in
                    let overallDone = baseBytes + min(itemSize, itemDone)
                    onProgress(min(0.99, Double(overallDone) / Double(effectiveTotalBytes)), overallDone, effectiveTotalBytes)
                }
                let res: OpResult
                if let plan = entry.plan {
                    let sftpItem = NetworkService.SFTPUploadItem(localURL: entry.target.localURL, remotePath: entry.target.remoteTarget, byteSize: itemSize)
                    res = await runSFTPBatch(items: [sftpItem], batchTaskItem: nil, skipRules: skipRules, precomputedPlan: plan, onProgress: itemProgress)
                } else {
                    res = await runSingleSFTP(target: entry.target, knownTotalBytes: itemSize, onProgress: itemProgress)
                }
                if case .failure(let err) = res {
                    failures.append("\(entry.target.localURL.lastPathComponent)\(options.errorSeparator)\(err.message)")
                    errorEntries.append(
                        TaskQueue.TaskErrorEntry(
                            itemName: entry.target.localURL.lastPathComponent, sourcePath: entry.target.localURL.path, message: err.message
                        )
                    )
                    continue
                }
                completedBefore += itemSize
            }

            if !failures.isEmpty {
                if options.recordSFTPErrorEntries { taskItem.stagedErrorEntries = errorEntries }
                return .failure(FileOpError(message: failures.joined(separator: "\n")))
            }
            onProgress(1.0, effectiveTotalBytes, effectiveTotalBytes)
            let verifyItems = await collectPreparedSFTPVerificationItems(items)
            return await verifyUploadedItems(verifyItems)
        }

        private func runSFTPBatch(
            items: [NetworkService.SFTPUploadItem],
            batchTaskItem: TaskQueue.TaskItem?,
            skipRules: [TransferSkipRule],
            precomputedPlan: LocalDirectoryUploadPlanner.UploadPlan?,
            onProgress: @escaping ProgressCallback
        ) async -> OpResult {
            if let hook = hooks?.uploadSFTPBatch {
                return await BlockingIOExecutor.run { hook(items, batchTaskItem, skipRules, precomputedPlan, onProgress) }
            }
            let cancelCheck: (@Sendable () -> Bool)? = batchTaskItem == nil ? nil : { @Sendable in taskItem.isCancelled }
            return await PasteRoutingService.runTrackedSubprocess(processRegistry: options.processRegistry, taskItem: taskItem) { onProcessCreated in
                NetworkService.uploadSFTPBatch(
                    items: items, config: config, password: password, tailscaleRoute: tailscaleRoute,
                    taskItem: batchTaskItem, skipRules: skipRules, precomputedPlan: precomputedPlan,
                    isCancelled: cancelCheck,
                    onProgress: onProgress, onProcessCreated: onProcessCreated
                )
            }
        }

        private func runSingleSFTP(target: RemoteUploadTarget, knownTotalBytes: Int64, onProgress: @escaping ProgressCallback) async -> OpResult {
            if let hook = hooks?.uploadSFTP {
                return await BlockingIOExecutor.run { hook(target.localURL, target.remoteTarget, target.resumeExisting, knownTotalBytes, onProgress) }
            }
            return await PasteRoutingService.runTrackedSubprocess(processRegistry: options.processRegistry, taskItem: taskItem) { onProcessCreated in
                NetworkService.uploadSFTP(
                    localURL: target.localURL, config: config, remotePath: target.remoteTarget, password: password, tailscaleRoute: tailscaleRoute,
                    resumeExisting: target.resumeExisting, knownTotalBytes: knownTotalBytes,
                    isCancelled: { taskItem.isCancelled }, isPaused: { taskItem.isPaused }, waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress, onProcessCreated: onProcessCreated
                )
            }
        }

        private func verifyUploadedItems(_ items: [TransferChecksumVerifier.VerificationItem]) async -> OpResult {
            await TransferChecksumVerifier.verify(
                items: items,
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                direction: .upload,
                taskItem: taskItem,
                cancellationMessage: options.cancellationMessage
            )
        }

        private func collectSFTPVerificationItems(
            targets: [RemoteUploadTarget],
            skipRules: [TransferSkipRule]
        ) async -> [TransferChecksumVerifier.VerificationItem] {
            guard TransferChecksumVerifier.shouldVerify(config: config) else { return [] }
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                var results: [TransferChecksumVerifier.VerificationItem] = []
                for target in targets {
                    if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                        localURL: target.localURL, remoteRootPath: target.remoteTarget, skipRules: skipRules
                    ) {
                        results.append(
                            contentsOf: plan.files.map {
                                TransferChecksumVerifier.VerificationItem(localURL: $0.localURL, remotePath: $0.remotePath, byteCount: $0.size)
                            }
                        )
                    } else {
                        results.append(
                            contentsOf: TransferChecksumVerifier.collectVerificationItems(
                                localURL: target.localURL, remotePath: target.remoteTarget
                            )
                        )
                    }
                }
                return results
            }
        }

        private func collectPreparedSFTPVerificationItems(
            _ items: [PreparedSFTPItem]
        ) async -> [TransferChecksumVerifier.VerificationItem] {
            guard TransferChecksumVerifier.shouldVerify(config: config) else { return [] }
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                var results: [TransferChecksumVerifier.VerificationItem] = []
                for entry in items {
                    if let plan = entry.plan {
                        results.append(
                            contentsOf: plan.files.map {
                                TransferChecksumVerifier.VerificationItem(localURL: $0.localURL, remotePath: $0.remotePath, byteCount: $0.size)
                            }
                        )
                    } else {
                        results.append(
                            contentsOf: TransferChecksumVerifier.collectVerificationItems(
                                localURL: entry.target.localURL, remotePath: entry.target.remoteTarget
                            )
                        )
                    }
                }
                return results
            }
        }

        private func waitIfPausedOrCancelled() async -> Bool {
            let resumed = await taskItem.pauseGate.waitIfPausedAsync()
            return resumed && !taskItem.isCancelled && !Task.isCancelled
        }
    }
}
