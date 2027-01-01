import AppKit
import Darwin
import Foundation

/// Validation and security errors raised when reading or validating a droplet handoff request.
public enum DropletHandoffError: Error, LocalizedError, Equatable, Sendable {
    case invalidDirectory
    case symlinkRejected
    case unreadableFile
    case notRegularFile
    case payloadTooLarge(maxBytes: Int)
    case requestIDMismatch
    case stalePayload
    case invalidFilePath(String)
    case invalidRemotePath(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDirectory:
            return GotooL10n.text(
                "droplet.error.invalidDirectory",
                defaultValue: "The droplet handoff directory is invalid."
            )
        case .symlinkRejected:
            return GotooL10n.text(
                "droplet.error.symlinkRejected",
                defaultValue: "Symbolic links are not allowed in droplet upload requests."
            )
        case .unreadableFile:
            return GotooL10n.text(
                "droplet.error.handoffUnreadable",
                defaultValue: "Could not read the droplet upload request. Please drop the files onto the droplet again."
            )
        case .notRegularFile:
            return GotooL10n.text(
                "droplet.error.notRegularFile",
                defaultValue: "The droplet handoff payload must be a regular file."
            )
        case .payloadTooLarge:
            return GotooL10n.text(
                "droplet.error.payloadTooLarge",
                defaultValue: "The droplet upload request exceeds the maximum allowed size."
            )
        case .requestIDMismatch:
            return GotooL10n.text(
                "droplet.error.requestIDMismatch",
                defaultValue: "The droplet upload request identifier does not match."
            )
        case .stalePayload:
            return GotooL10n.text(
                "droplet.error.stalePayload",
                defaultValue: "The droplet upload request has expired. Please drop the files onto the droplet again."
            )
        case .invalidFilePath:
            return GotooL10n.text(
                "droplet.error.invalidFilePath",
                defaultValue: "The droplet upload request contains an invalid or unsupported local file path."
            )
        case .invalidRemotePath:
            return GotooL10n.text(
                "droplet.error.invalidRemotePath",
                defaultValue: "The remote path override cannot contain '..' segments or control characters."
            )
        }
    }
}

/// Details presented to the user before connecting or uploading on a `gotoo://droplet-upload` request.
public struct DropletUploadConfirmationRequest: Sendable, Equatable {
    public let serverName: String
    public let serverHost: String
    public let protocolKind: ServerProtocolKind
    public let remoteDirectory: String
    public let conflictPolicy: ConflictPolicyOption
    public let fileURLs: [URL]
}

/// Result of validating a local file path from a droplet handoff payload.
public enum LocalFilePathValidationResult: Sendable, Equatable {
    case valid(URL)
    case missing
    case rejected(DropletHandoffError)
}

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
    nonisolated public static let urlScheme = "gotoo"
    nonisolated public static let urlHost = "droplet-upload"
    nonisolated public static let requestQueryItemName = "request"
    nonisolated public static let maxHandoffPayloadBytes = 1_048_576
    nonisolated public static let maxHandoffAge: TimeInterval = 300
    nonisolated public static let maxHandoffFutureSkew: TimeInterval = 60

    public typealias RemoteEntriesLoader =
        @Sendable (ServerConnectionConfig, String, String?, TailscaleDialRoute?) async -> [FileEntry]
    public typealias UploadConfirmer =
        @MainActor (DropletUploadConfirmationRequest) async -> Bool
    public typealias ConflictAskHandler =
        @MainActor (FileEntry, FileEntry, Int, Bool) async -> (decision: ConflictDecision, applyToAll: Bool)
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
    private let uploadConfirmer: UploadConfirmer?
    private let conflictAskHandler: ConflictAskHandler?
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
        uploadConfirmer: UploadConfirmer? = nil,
        conflictAskHandler: ConflictAskHandler? = nil,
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
        self.uploadConfirmer = uploadConfirmer
        self.conflictAskHandler = conflictAskHandler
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
        var existingStat = stat()
        if lstat(dir.path, &existingStat) == 0 {
            let entryType = existingStat.st_mode & S_IFMT
            if entryType == S_IFLNK {
                throw DropletHandoffError.symlinkRejected
            }
            guard entryType == S_IFDIR else {
                throw DropletHandoffError.invalidDirectory
            }
        } else {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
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
        directoryURL: URL? = nil,
        maxPayloadBytes: Int = maxHandoffPayloadBytes,
        maxAge: TimeInterval = maxHandoffAge,
        maxFutureSkew: TimeInterval = maxHandoffFutureSkew,
        now: Date = Date()
    ) throws -> DropletHandoffPayload {
        let fm = FileManager.default
        let dir = directoryURL ?? defaultHandoffDirectoryURL()
        var dirStat = stat()
        guard lstat(dir.path, &dirStat) == 0 else {
            throw DropletHandoffError.invalidDirectory
        }
        let dirType = dirStat.st_mode & S_IFMT
        if dirType == S_IFLNK {
            throw DropletHandoffError.symlinkRejected
        }
        guard dirType == S_IFDIR else {
            throw DropletHandoffError.invalidDirectory
        }

        let fileURL = dir.appendingPathComponent("\(requestID.uuidString).json")
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ELOOP {
                throw DropletHandoffError.symlinkRejected
            }
            throw DropletHandoffError.unreadableFile
        }
        defer { close(fd) }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            throw DropletHandoffError.unreadableFile
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            throw DropletHandoffError.notRegularFile
        }
        defer { try? fm.removeItem(at: fileURL) }

        let limit = max(1, maxPayloadBytes)
        if fileStat.st_size > Int64(limit) {
            throw DropletHandoffError.payloadTooLarge(maxBytes: limit)
        }

        var data = Data()
        if fileStat.st_size > 0 {
            data.reserveCapacity(Int(fileStat.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw DropletHandoffError.unreadableFile
            }
            if bytesRead == 0 {
                break
            }
            if data.count + bytesRead > limit {
                throw DropletHandoffError.payloadTooLarge(maxBytes: limit)
            }
            data.append(buffer, count: bytesRead)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(DropletHandoffPayload.self, from: data)
        guard payload.requestID == requestID else {
            throw DropletHandoffError.requestIDMismatch
        }
        let age = now.timeIntervalSince(payload.createdAt)
        if age > maxAge || age < -maxFutureSkew {
            throw DropletHandoffError.stalePayload
        }
        return payload
    }

    nonisolated public static func validateLocalFilePath(_ rawPath: String) -> LocalFilePathValidationResult {
        guard !rawPath.isEmpty else {
            return .rejected(.invalidFilePath(rawPath))
        }
        if rawPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .rejected(.invalidFilePath(rawPath))
        }
        guard rawPath.hasPrefix("/") else {
            return .rejected(.invalidFilePath(rawPath))
        }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            return .rejected(.invalidFilePath(rawPath))
        }

        var st = stat()
        if lstat(rawPath, &st) != 0 {
            if errno == ENOENT || errno == ENOTDIR {
                return .missing
            }
            return .rejected(.invalidFilePath(rawPath))
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return .rejected(.symlinkRejected)
        }
        guard fileType == S_IFREG || fileType == S_IFDIR else {
            return .rejected(.invalidFilePath(rawPath))
        }
        return .valid(URL(fileURLWithPath: rawPath).standardizedFileURL)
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
            let message =
                (error as? DropletHandoffError)?.localizedDescription
                ?? GotooL10n.text(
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

        var validURLs: [URL] = []
        validURLs.reserveCapacity(payload.filePaths.count)
        for rawPath in payload.filePaths {
            switch Self.validateLocalFilePath(rawPath) {
            case .valid(let url):
                validURLs.append(url)
            case .missing:
                continue
            case .rejected(let validationError):
                let body = validationError.localizedDescription
                postDropletNotification(
                    title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                    body: body,
                    isError: true,
                    requiresUserAction: false,
                    activationAction: .openTasks
                )
                statusReporter?(body, .error, nil)
                return .invalidHandoff(body)
            }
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

        let remoteDir: String
        do {
            remoteDir = try Self.resolvedRemoteDirectory(server: server, overridePath: payload.remotePathOverride)
        } catch {
            let body = error.localizedDescription
            postDropletNotification(
                title: GotooL10n.text("droplet.notification.failedTitle", defaultValue: "Droplet Upload Failed"),
                body: body,
                isError: true,
                requiresUserAction: false,
                activationAction: .openTasks
            )
            statusReporter?(body, .error, nil)
            return .invalidHandoff(body)
        }

        let hostWindow = hostWindowProvider?()
        let confirmationRequest = DropletUploadConfirmationRequest(
            serverName: server.name,
            serverHost: server.host,
            protocolKind: server.kind,
            remoteDirectory: remoteDir,
            conflictPolicy: payload.conflictPolicy,
            fileURLs: validURLs
        )
        let confirmed: Bool
        if let uploadConfirmer {
            confirmed = await uploadConfirmer(confirmationRequest)
        } else {
            confirmed = await Self.presentUploadConfirmationAlert(for: confirmationRequest, in: hostWindow)
        }
        guard confirmed else {
            return .cancelled
        }

        let password = passwordProvider(server.id)
        let tailscaleRoute = TailscaleService.resolveDialRoute(
            forHost: server.host,
            snapshot: tailscaleStatusProvider()
        )

        let existingEntries = await remoteEntriesLoader(server, remoteDir, password, tailscaleRoute)
        let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let supportsResume = (server.kind == .sftp || server.kind == .ftp)

        guard
            let planned = await RemoteTransferConflictPlanner.resolveAsync(
                in: hostWindow,
                items: validURLs,
                nameForItem: { $0.lastPathComponent },
                entryForItem: { FileService.makeEntry(for: $0) },
                existingByName: existingByName,
                policyOption: payload.conflictPolicy,
                allowResume: supportsResume,
                askHandler: conflictAskHandler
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
            if !(await taskItem.pauseGate.waitIfPausedAsync()) || taskItem.isCancelled || Task.isCancelled {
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
        let hasResumeTargets = targets.contains(where: \.resumeExisting)
        if !hasResumeTargets {
            let sftpItems = await BlockingIOExecutor.run {
                targets.map {
                    NetworkService.SFTPUploadItem(
                        localURL: $0.localURL,
                        remotePath: $0.remoteTarget
                    )
                }
            }
            return await BlockingIOExecutor.run(qos: .userInitiated) {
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
            }
        }

        let sizedTargets = await BlockingIOExecutor.run {
            targets.map { target in
                (
                    localURL: target.localURL,
                    remoteTarget: target.remoteTarget,
                    resumeExisting: target.resumeExisting,
                    byteSize: max(0, FileService.totalByteSize(of: [target.localURL]))
                )
            }
        }
        let totalBytes = max(Int64(1), sizedTargets.reduce(Int64(0)) { $0 + $1.byteSize })
        var completedBytes: Int64 = 0
        var failures: [String] = []
        var errorEntries: [TaskQueue.TaskErrorEntry] = []

        for target in sizedTargets {
            if !(await taskItem.pauseGate.waitIfPausedAsync()) || taskItem.isCancelled || Task.isCancelled {
                return .failure(FileOpError(message: GotooL10n.text("droplet.error.cancelled", defaultValue: "Upload cancelled.")))
            }
            let baseBytes = completedBytes
            let itemSize = target.byteSize
            let itemProgress: @Sendable (Double, Int64, Int64) -> Void = { _, itemDone, _ in
                let overallDone = baseBytes + min(itemSize, itemDone)
                let ratio = min(0.99, Double(overallDone) / Double(totalBytes))
                onProgress(ratio, overallDone, totalBytes)
            }
            let res = await BlockingIOExecutor.run(qos: .userInitiated) {
                NetworkService.uploadSFTP(
                    localURL: target.localURL,
                    config: cfg,
                    remotePath: target.remoteTarget,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: target.resumeExisting,
                    knownTotalBytes: itemSize,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: itemProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            }
            if case .failure(let err) = res {
                failures.append("\(target.localURL.lastPathComponent): \(err.message)")
                errorEntries.append(
                    TaskQueue.TaskErrorEntry(
                        itemName: target.localURL.lastPathComponent,
                        sourcePath: target.localURL.path,
                        message: err.message
                    )
                )
                continue
            }
            completedBytes += itemSize
        }

        if !failures.isEmpty {
            taskItem.stagedErrorEntries = errorEntries
            return .failure(FileOpError(message: failures.joined(separator: "\n")))
        }
        onProgress(1.0, totalBytes, totalBytes)
        return .success(())
    }

    // MARK: - Helpers

    @MainActor
    public static func presentUploadConfirmationAlert(
        for request: DropletUploadConfirmationRequest,
        in hostWindow: NSWindow?
    ) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = GotooL10n.text(
            "droplet.confirm.title",
            defaultValue: "Confirm Droplet Upload"
        )
        let maxListed = 8
        let listedPaths = request.fileURLs.prefix(maxListed).map(\.path).joined(separator: "\n")
        let overflowCount = max(0, request.fileURLs.count - maxListed)
        let filesSection: String
        if overflowCount > 0 {
            let moreLine = String(
                format: GotooL10n.text(
                    "droplet.confirm.moreFiles",
                    defaultValue: "… and %d more item(s)"
                ),
                overflowCount
            )
            filesSection = "\(listedPaths)\n\(moreLine)"
        } else {
            filesSection = listedPaths
        }
        alert.informativeText = String(
            format: GotooL10n.text(
                "droplet.confirm.body",
                defaultValue: "Upload %d item(s) to %@ (%@://%@)\nRemote folder: %@\nConflict policy: %@\n\nFiles:\n%@"
            ),
            request.fileURLs.count,
            request.serverName,
            request.protocolKind.rawValue.lowercased(),
            request.serverHost,
            request.remoteDirectory,
            request.conflictPolicy.localizedTitle,
            filesSection
        )
        alert.addButton(
            withTitle: GotooL10n.text("droplet.confirm.uploadButton", defaultValue: "Upload")
        )
        alert.addButton(
            withTitle: GotooL10n.text("droplet.confirm.cancelButton", defaultValue: "Cancel")
        )
        if let hostWindow, WindowSheetCoordinator.hasVisibleHostWindow(preferred: hostWindow) {
            return await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: hostWindow) { response in
                    continuation.resume(returning: response == .alertFirstButtonReturn)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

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
    ) throws -> String {
        guard DropletExportService.isValidRemotePathOverride(overridePath) else {
            throw DropletHandoffError.invalidRemotePath(overridePath ?? "")
        }
        let rawOverride = overridePath?.trimmingCharacters(in: .whitespaces) ?? ""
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
