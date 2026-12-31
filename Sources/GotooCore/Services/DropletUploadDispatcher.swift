import AppKit
import Foundation

/// Outcome of dispatching a `gotoo://droplet-upload` request.
public enum DropletDispatchOutcome: Sendable, Equatable {
    case enqueued(serverID: UUID, itemCount: Int, remoteDirectory: String)
    case missingServer(UUID)
    case unsupportedProtocol(ServerProtocolKind)
    case invalidURL
    case invalidHandoff(String)
    case noValidFiles
    case cancelled
}

/// Routes `gotoo://droplet-upload` custom URLs and Application Support handoff payloads
/// directly into `TaskQueue` for headless uploads without opening a remote pane.
@MainActor
public final class DropletUploadDispatcher {
    public static let urlScheme = "gotoo"
    public static let urlHost = "droplet-upload"
    public static let requestQueryItemName = "request"

    public typealias RemoteEntriesLoader =
        @Sendable (ServerConnectionConfig, String, String?, TailscaleDialRoute?) async -> [FileEntry]
    public typealias UploadEnqueuer =
        @MainActor (
            _ server: ServerConnectionConfig,
            _ parentPath: String,
            _ targets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)],
            _ password: String?,
            _ tailscaleRoute: TailscaleDialRoute?
        ) -> Void

    private let savedServersProvider: @MainActor () -> [ServerConnectionConfig]
    private let passwordProvider: @Sendable (UUID) -> String?
    private let tailscaleStatusProvider: @MainActor () -> TailscaleStatusSnapshot
    private let handoffDirectoryURL: URL?
    private let notificationService: NotificationService
    private let statusReporter: (@MainActor (String, StatusSeverity, StatusAction?) -> Void)?
    private let onOpenConnectServer: (@MainActor () -> Void)?
    private let hostWindowProvider: (@MainActor () -> NSWindow?)?
    private let remoteEntriesLoader: RemoteEntriesLoader
    private let uploadEnqueuerOverride: UploadEnqueuer?

    public init(
        savedServersProvider: @escaping @MainActor () -> [ServerConnectionConfig] = { AppState.shared.settings.savedServers },
        passwordProvider: @escaping @Sendable (UUID) -> String? = { KeychainHelper.loadPassword(account: $0.uuidString) },
        tailscaleStatusProvider: @escaping @MainActor () -> TailscaleStatusSnapshot = { AppState.shared.tailscaleStatus },
        handoffDirectoryURL: URL? = nil,
        notificationService: NotificationService = .shared,
        statusReporter: (@MainActor (String, StatusSeverity, StatusAction?) -> Void)? = nil,
        onOpenConnectServer: (@MainActor () -> Void)? = nil,
        hostWindowProvider: (@MainActor () -> NSWindow?)? = nil,
        remoteEntriesLoader: @escaping RemoteEntriesLoader = { config, remotePath, password, tailscaleRoute in
            await PasteRoutingService.listRemoteEntries(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        },
        uploadEnqueuerOverride: UploadEnqueuer? = nil
    ) {
        self.savedServersProvider = savedServersProvider
        self.passwordProvider = passwordProvider
        self.tailscaleStatusProvider = tailscaleStatusProvider
        self.handoffDirectoryURL = handoffDirectoryURL
        self.notificationService = notificationService
        self.statusReporter = statusReporter
        self.onOpenConnectServer = onOpenConnectServer
        self.hostWindowProvider = hostWindowProvider
        self.remoteEntriesLoader = remoteEntriesLoader
        self.uploadEnqueuerOverride = uploadEnqueuerOverride
    }

    // MARK: - URL Parsing & Building

    nonisolated public static func isDropletUploadURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == urlScheme else {
            return false
        }
        return url.host?.lowercased() == urlHost
    }

    nonisolated public static func parseRequestID(from url: URL) -> UUID? {
        guard isDropletUploadURL(url),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let rawID = components.queryItems?.first(where: { $0.name == requestQueryItemName })?.value
        else {
            return nil
        }
        return UUID(uuidString: rawID)
    }

    nonisolated public static func buildDispatchURL(requestID: UUID) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = urlHost
        components.queryItems = [
            URLQueryItem(name: requestQueryItemName, value: requestID.uuidString)
        ]
        return components.url
    }

    // MARK: - Handoff Persistence

    nonisolated public static func defaultHandoffDirectoryURL(baseAppSupportURL: URL? = nil) -> URL {
        let fm = FileManager.default
        let appSupport =
            baseAppSupportURL
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return
            appSupport
            .appendingPathComponent("Gotoo", isDirectory: true)
            .appendingPathComponent("DropletHandoffs", isDirectory: true)
    }

    @discardableResult
    nonisolated public static func writeHandoffPayload(
        _ payload: DropletHandoffPayload,
        directoryURL: URL? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let dir = directoryURL ?? defaultHandoffDirectoryURL()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        let targetURL = dir.appendingPathComponent("\(payload.requestID.uuidString).json")
        try data.write(to: targetURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        return targetURL
    }

    nonisolated public static func readAndConsumeHandoff(
        requestID: UUID,
        directoryURL: URL? = nil
    ) throws -> DropletHandoffPayload {
        let fm = FileManager.default
        let dir = directoryURL ?? defaultHandoffDirectoryURL()
        let fileURL = dir.appendingPathComponent("\(requestID.uuidString).json")
        let data = try Data(contentsOf: fileURL)
        defer { try? fm.removeItem(at: fileURL) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DropletHandoffPayload.self, from: data)
    }

    nonisolated public static func pruneStaleHandoffs(
        olderThan age: TimeInterval = 86_400,
        directoryURL: URL? = nil,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        let dir = directoryURL ?? defaultHandoffDirectoryURL()
        guard
            let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return
        }
        let cutoff = now.addingTimeInterval(-age)
        for entry in entries where entry.pathExtension.lowercased() == "json" {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    // MARK: - Dispatch

    @discardableResult
    public func handleURL(_ url: URL) async -> DropletDispatchOutcome {
        guard let requestID = Self.parseRequestID(from: url) else {
            return .invalidURL
        }
        let handoffDir = handoffDirectoryURL
        Self.pruneStaleHandoffs(directoryURL: handoffDir)
        let payload: DropletHandoffPayload
        do {
            payload = try Self.readAndConsumeHandoff(requestID: requestID, directoryURL: handoffDir)
        } catch {
            let message = GotooL10n.text(
                "droplet.error.handoffUnreadable",
                defaultValue: "Could not read the droplet upload request. Please drop the files onto the droplet again."
            )
            postDropletNotification(
                title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                body: message,
                isError: true,
                requiresUserAction: false,
                activationAction: .openTasks
            )
            statusReporter?(message, .error, nil)
            return .invalidHandoff(error.localizedDescription)
        }
        return await dispatch(payload: payload)
    }

    @discardableResult
    public func dispatch(payload: DropletHandoffPayload) async -> DropletDispatchOutcome {
        let servers = savedServersProvider()
        guard let server = servers.first(where: { $0.id == payload.serverID }) else {
            let title = GotooL10n.text("droplet.notification.missingServerTitle", defaultValue: "Droplet Server Not Found")
            let body = GotooL10n.text(
                "droplet.notification.missingServerBody",
                defaultValue: "The saved server linked to this droplet was deleted. Open Connect Server to reconnect or recreate the droplet."
            )
            postDropletNotification(
                title: title,
                body: body,
                isError: true,
                requiresUserAction: true,
                activationAction: .openConnectServer
            )
            let action = StatusAction(
                title: GotooL10n.text("droplet.action.openConnectServer", defaultValue: "Connect Server…")
            ) { [weak self] in
                self?.onOpenConnectServer?()
            }
            statusReporter?(body, .error, action)
            return .missingServer(payload.serverID)
        }

        guard DropletExportService.isSupportedProtocol(server.kind) else {
            let reason =
                DropletExportService.unsupportedReason(for: server.kind)
                ?? GotooL10n.text(
                    "droplet.error.unsupportedProtocolGeneric",
                    defaultValue: "Upload droplets are only supported for SFTP, WebDAV, and FTP servers."
                )
            postDropletNotification(
                title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                body: reason,
                isError: true,
                requiresUserAction: false,
                activationAction: .openConnectServer
            )
            statusReporter?(reason, .error, nil)
            return .unsupportedProtocol(server.kind)
        }

        let fm = FileManager.default
        let validURLs: [URL] = payload.filePaths.compactMap { rawPath in
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        guard !validURLs.isEmpty else {
            let body = GotooL10n.text(
                "droplet.error.noValidFiles",
                defaultValue: "None of the dropped files could be found on disk."
            )
            postDropletNotification(
                title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                body: body,
                isError: true,
                requiresUserAction: false,
                activationAction: .openTasks
            )
            statusReporter?(body, .error, nil)
            return .noValidFiles
        }

        let remoteDir = Self.resolvedRemoteDirectory(server: server, overridePath: payload.remotePathOverride)
        let password = passwordProvider(server.id)
        let tailscaleRoute = TailscaleService.resolveDialRoute(
            forHost: server.host,
            snapshot: tailscaleStatusProvider()
        )

        let existingEntries = await remoteEntriesLoader(server, remoteDir, password, tailscaleRoute)
        let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let supportsResume = (server.kind == .sftp || server.kind == .ftp)
        let hostWindow = hostWindowProvider?()
        let effectivePolicy: ConflictPolicyOption = (payload.conflictPolicy == .ask && hostWindow == nil) ? .keepBoth : payload.conflictPolicy

        guard
            let planned = await RemoteTransferConflictPlanner.resolveAsync(
                in: hostWindow,
                items: validURLs,
                nameForItem: { $0.lastPathComponent },
                entryForItem: { FileService.makeEntry(for: $0) },
                existingByName: existingByName,
                policyOption: effectivePolicy,
                allowResume: supportsResume
            )
        else {
            return .cancelled
        }

        guard !planned.isEmpty else {
            let skippedMsg = GotooL10n.text(
                "droplet.status.allSkipped",
                defaultValue: "All dropped items were skipped due to conflicts."
            )
            statusReporter?(skippedMsg, .info, nil)
            return .cancelled
        }

        let targets = planned.map {
            (
                localURL: $0.item,
                remoteTarget: Self.joinedRemotePath(parent: remoteDir, child: $0.resolvedName),
                resumeExisting: $0.policy == .resume
            )
        }

        if let uploadEnqueuerOverride {
            uploadEnqueuerOverride(server, remoteDir, targets, password, tailscaleRoute)
        } else {
            enqueueHeadlessUpload(
                server: server,
                parentPath: remoteDir,
                targets: targets,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        }

        let queuedMsg = String(
            format: GotooL10n.text(
                "droplet.status.queued",
                defaultValue: "Queued droplet upload (%d items) to %@"
            ),
            targets.count,
            server.name
        )
        statusReporter?(queuedMsg, .info, nil)
        return .enqueued(serverID: server.id, itemCount: targets.count, remoteDirectory: remoteDir)
    }

    // MARK: - Headless Upload Queue Execution

    private func enqueueHeadlessUpload(
        server cfg: ServerConnectionConfig,
        parentPath: String,
        targets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)],
        password pwd: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) {
        let uploadTitle = String(
            format: GotooL10n.text(
                "droplet.task.title",
                defaultValue: "Droplet Upload (%d) → %@"
            ),
            targets.count,
            cfg.name
        )
        let spec = PersistedTransferSpec(
            kind: .upload,
            title: uploadTitle,
            sourcePaths: targets.map(\.localURL.path),
            destinationPath: FileManager.default.temporaryDirectory.path,
            remoteServerID: cfg.id,
            remoteTargetKind: .serverUpload,
            remoteSourcePaths: targets.map(\.remoteTarget),
            remoteDestinationPath: parentPath,
            resumeExisting: targets.contains(where: \.resumeExisting),
            requiresKeychainPassword: !(pwd?.isEmpty ?? true)
        )

        let itemCount = targets.count
        _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
            kind: .upload,
            title: uploadTitle,
            destination: FileManager.default.temporaryDirectory,
            persistedSpec: spec
        ) { [weak self] taskItem, onProgress in
            let result: OpResult
            switch cfg.kind {
            case .webdav:
                result = await Self.executeWebDAVUpload(
                    config: cfg,
                    targets: targets,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    taskItem: taskItem,
                    onProgress: onProgress
                )
            case .ftp:
                result = await Self.executeFTPUpload(
                    config: cfg,
                    targets: targets,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    taskItem: taskItem,
                    onProgress: onProgress
                )
            case .sftp:
                result = await Self.executeSFTPUpload(
                    config: cfg,
                    targets: targets,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    taskItem: taskItem,
                    onProgress: onProgress
                )
            case .ssh, .smb:
                result = .failure(
                    FileOpError(
                        message: DropletExportService.unsupportedReason(for: cfg.kind)
                            ?? GotooL10n.text(
                                "droplet.error.unsupportedProtocolGeneric",
                                defaultValue: "Upload droplets are only supported for SFTP, WebDAV, and FTP servers."
                            )
                    )
                )
            }

            await MainActor.run { [weak self] in
                guard let self, !taskItem.isCancelled else { return }
                switch result {
                case .success:
                    let body = String(
                        format: GotooL10n.text(
                            "droplet.notification.completedBody",
                            defaultValue: "Uploaded %d item(s) to %@ (%@)."
                        ),
                        itemCount,
                        cfg.name,
                        parentPath
                    )
                    self.postDropletNotification(
                        title: GotooL10n.text("droplet.notification.completedTitle", defaultValue: "Droplet Upload Completed"),
                        body: body,
                        isError: false,
                        requiresUserAction: false,
                        activationAction: .openTasks
                    )
                    self.statusReporter?(body, .success, nil)
                case .failure(let err):
                    let body = String(
                        format: GotooL10n.text(
                            "droplet.notification.errorBody",
                            defaultValue: "%@: %@"
                        ),
                        cfg.name,
                        err.message
                    )
                    self.postDropletNotification(
                        title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                        body: body,
                        isError: true,
                        requiresUserAction: false,
                        activationAction: .openTasks
                    )
                    self.statusReporter?(body, .error, nil)
                }
            }
            return result
        }
    }

    nonisolated private static func executeWebDAVUpload(
        config cfg: ServerConnectionConfig,
        targets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)],
        password pwd: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: cfg)
        var directoriesToCreate: [String] = []
        var seenDirectories: Set<String> = []
        var uploadItems: [NetworkService.WebDAVUploadItem] = []

        for (localURL, remoteTarget, _) in targets {
            if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                localURL: localURL,
                remoteRootPath: remoteTarget,
                skipRules: activeSkipRules
            ) {
                if plan.skippedCount > 0 {
                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                }
                for dir in plan.directories where seenDirectories.insert(dir).inserted {
                    directoriesToCreate.append(dir)
                }
                uploadItems.append(
                    contentsOf: plan.files.map {
                        NetworkService.WebDAVUploadItem(
                            localURL: $0.localURL,
                            remotePath: $0.remotePath,
                            byteSize: $0.size
                        )
                    }
                )
            } else {
                uploadItems.append(
                    NetworkService.WebDAVUploadItem(localURL: localURL, remotePath: remoteTarget)
                )
            }
        }

        if !directoriesToCreate.isEmpty {
            let mkRes = await NetworkService.createWebDAVDirectoriesBatch(
                remotePaths: directoriesToCreate,
                config: cfg,
                password: pwd,
                tailscaleRoute: tailscaleRoute,
                allowExisting: true,
                maxConcurrency: 4,
                taskItem: taskItem
            )
            if case .failure(let err) = mkRes {
                return .failure(err)
            }
        }

        return await NetworkService.uploadWebDAVBatch(
            items: uploadItems,
            config: cfg,
            password: pwd,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: 4,
            taskItem: taskItem,
            onProgress: onProgress
        )
    }

    nonisolated private static func executeFTPUpload(
        config cfg: ServerConnectionConfig,
        targets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)],
        password pwd: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: cfg)
        let scan = await BlockingIOExecutor.run {
            var allDirectories: [String] = []
            var uploadItems: [FTPService.FTPUploadItem] = []
            var skippedCount = 0
            for (localURL, remoteTarget, resumeExisting) in targets {
                if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                    localURL: localURL,
                    remoteRootPath: remoteTarget,
                    skipRules: activeSkipRules
                ) {
                    skippedCount += plan.skippedCount
                    allDirectories.append(contentsOf: plan.directories)
                    uploadItems.append(
                        contentsOf: plan.files.map {
                            FTPService.FTPUploadItem(
                                localURL: $0.localURL,
                                remotePath: $0.remotePath,
                                byteSize: $0.size,
                                resumeExisting: resumeExisting && plan.directories.isEmpty
                            )
                        }
                    )
                } else {
                    let sz = max(0, FileService.totalByteSize(of: [localURL]))
                    uploadItems.append(
                        FTPService.FTPUploadItem(
                            localURL: localURL,
                            remotePath: remoteTarget,
                            byteSize: sz,
                            resumeExisting: resumeExisting
                        )
                    )
                }
            }
            return (directories: allDirectories, items: uploadItems, skippedCount: skippedCount)
        }

        if scan.skippedCount > 0 {
            taskItem.incrementSkippedCount(by: scan.skippedCount)
        }

        if !scan.directories.isEmpty {
            if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                return .failure(FileOpError(message: GotooL10n.text("droplet.error.cancelled", defaultValue: "Upload cancelled.")))
            }
            let directoriesToCreate = scan.directories
            let mkRes = await BlockingIOExecutor.run {
                NetworkService.createFTPDirectoriesBatch(
                    config: cfg,
                    remotePaths: directoriesToCreate,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    allowExisting: true,
                    isCancelled: { taskItem.isCancelled }
                )
            }
            if case .failure(let err) = mkRes {
                return .failure(err)
            }
        }

        let batchResult = await NetworkService.uploadFTPBatch(
            items: scan.items,
            config: cfg,
            password: pwd,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: FTPService.defaultMaxConcurrency,
            taskItem: taskItem,
            onProgress: onProgress
        )
        if batchResult.wasCancelled || taskItem.isCancelled || Task.isCancelled {
            return .failure(FileOpError(message: GotooL10n.text("droplet.error.cancelled", defaultValue: "Upload cancelled.")))
        }
        if !batchResult.failures.isEmpty {
            taskItem.stagedErrorEntries = batchResult.failures.map { failure in
                TaskQueue.TaskErrorEntry(
                    itemName: failure.item.localURL.lastPathComponent,
                    sourcePath: failure.item.localURL.path,
                    message: failure.error.message
                )
            }
            let messages = batchResult.failures.map {
                "\($0.item.localURL.lastPathComponent): \($0.error.message)"
            }
            return .failure(FileOpError(message: messages.joined(separator: "\n")))
        }
        return .success(())
    }

    nonisolated private static func executeSFTPUpload(
        config cfg: ServerConnectionConfig,
        targets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)],
        password pwd: String?,
        tailscaleRoute: TailscaleDialRoute?,
        taskItem: TaskQueue.TaskItem,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async -> OpResult {
        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: cfg)
        let sftpItems = await BlockingIOExecutor.run {
            targets.map {
                NetworkService.SFTPUploadItem(
                    localURL: $0.localURL,
                    remotePath: $0.remoteTarget
                )
            }
        }
        return await Task.detached(priority: .userInitiated) {
            NetworkService.uploadSFTPBatch(
                items: sftpItems,
                config: cfg,
                password: pwd,
                tailscaleRoute: tailscaleRoute,
                taskItem: taskItem,
                skipRules: activeSkipRules,
                isCancelled: { taskItem.isCancelled },
                onProgress: onProgress,
                onProcessCreated: { proc in
                    taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                }
            )
        }.value
    }

    // MARK: - Helpers

    private func postDropletNotification(
        title: String,
        body: String,
        isError: Bool,
        requiresUserAction: Bool,
        activationAction: NotificationActivationAction?
    ) {
        notificationService.notifyRemoteEvent(
            eventTitle: title,
            body: body,
            subtitle: GotooL10n.text("droplet.notification.subtitle", defaultValue: "Upload Droplet"),
            isError: isError,
            requiresUserAction: requiresUserAction,
            activationAction: activationAction,
            isUrgent: true
        )
    }

    nonisolated public static func resolvedRemoteDirectory(
        server: ServerConnectionConfig,
        overridePath: String?
    ) -> String {
        let rawOverride = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosen = rawOverride.isEmpty ? server.basePath.trimmingCharacters(in: .whitespacesAndNewlines) : rawOverride
        guard !chosen.isEmpty else { return "/" }
        return chosen.hasPrefix("/") ? chosen : "/\(chosen)"
    }

    nonisolated public static func joinedRemotePath(parent: String, child: String) -> String {
        let trimmedParent = parent.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmedParent.isEmpty ? "/" : trimmedParent
        let cleanChild = child.hasPrefix("/") ? String(child.dropFirst()) : child
        if base.hasSuffix("/") {
            return "\(base)\(cleanChild)"
        }
        return "\(base)/\(cleanChild)"
    }
}
