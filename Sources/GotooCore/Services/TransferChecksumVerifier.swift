import Foundation
import os

/// Shared inline post-transfer checksum verification service for SFTP, FTP, and WebDAV
/// uploads and downloads. Uses protocol-native remote checksum probes only and never
/// triggers local streaming fallback automatically.
public enum TransferChecksumVerifier {
    public enum TransferDirection: Sendable, Equatable {
        case upload
        case download
    }

    public struct VerificationItem: Sendable, Equatable {
        public let localURL: URL
        public let remotePath: String
        public let displayName: String
        public let byteCount: Int64?

        public init(
            localURL: URL,
            remotePath: String,
            displayName: String? = nil,
            byteCount: Int64? = nil
        ) {
            self.localURL = localURL
            self.remotePath = remotePath
            self.displayName = displayName ?? localURL.lastPathComponent
            self.byteCount = byteCount
        }
    }

    internal struct Hooks: Sendable {
        var resolveRemoteChecksums:
            (
                @Sendable (
                    HashTarget,
                    [ChecksumAlgorithm],
                    TimeInterval,
                    @escaping @Sendable () -> Bool
                ) async -> RemoteChecksumService.RemoteChecksumResolution
            )?
        var computeLocalHashes:
            (
                @Sendable (
                    URL,
                    Set<ChecksumAlgorithm>,
                    @escaping @Sendable () -> Bool
                ) -> Result<FileHashResult, FileOpError>
            )?
    }

    private static let globalEnabledLock = OSAllocatedUnfairLock(initialState: false)
    @TaskLocal internal static var globalEnabledOverrideForTesting: Bool?
    @TaskLocal internal static var hooksForTesting: Hooks?

    /// Strongest-first algorithm preference order when comparing remote and local digests.
    public static let preferredAlgorithms: [ChecksumAlgorithm] = [
        .sha256,
        .sha512,
        .sha384,
        .sha1,
        .md5,
        .crc32,
    ]

    public static var isGlobalVerificationEnabled: Bool {
        get { globalEnabledLock.withLock { $0 } }
        set { globalEnabledLock.withLock { $0 = newValue } }
    }

    public static func supportsProtocol(_ kind: ServerProtocolKind) -> Bool {
        switch kind {
        case .sftp, .ftp, .webdav:
            return true
        case .ssh, .smb, .s3:
            return false
        }
    }

    public static func shouldVerify(
        config: ServerConnectionConfig,
        globalDefault: Bool? = nil
    ) -> Bool {
        guard supportsProtocol(config.kind) else { return false }
        let effectiveGlobal = globalDefault ?? globalEnabledOverrideForTesting ?? isGlobalVerificationEnabled
        return config.effectiveChecksumVerificationEnabled(globalDefault: effectiveGlobal)
    }

    /// Expands a local file or directory tree into file-level verification items mapped to their remote paths.
    public static func collectVerificationItems(
        localURL: URL,
        remotePath: String
    ) -> [VerificationItem] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isDir) else {
            return []
        }
        if !isDir.boolValue {
            let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
            return [
                VerificationItem(
                    localURL: localURL,
                    remotePath: remotePath,
                    displayName: localURL.lastPathComponent,
                    byteCount: size
                )
            ]
        }

        let normalizedRemoteRoot =
            remotePath.hasSuffix("/") && remotePath.count > 1
            ? String(remotePath.dropLast())
            : remotePath
        guard
            let enumerator = FileManager.default.enumerator(
                at: localURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: []
            )
        else {
            return []
        }

        let rootComponents = localURL.standardizedFileURL.pathComponents
        var results: [VerificationItem] = []
        while let child = enumerator.nextObject() as? URL {
            guard
                let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true,
                values.isSymbolicLink != true
            else {
                continue
            }
            let childComponents = child.standardizedFileURL.pathComponents
            guard childComponents.count > rootComponents.count else { continue }
            let relative = childComponents.dropFirst(rootComponents.count).joined(separator: "/")
            let childRemotePath = normalizedRemoteRoot == "/" ? "/\(relative)" : "\(normalizedRemoteRoot)/\(relative)"
            results.append(
                VerificationItem(
                    localURL: child,
                    remotePath: childRemotePath,
                    displayName: relative,
                    byteCount: values.fileSize.map { Int64($0) }
                )
            )
        }
        return results
    }

    internal static func verify(
        items: [VerificationItem],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        direction: TransferDirection,
        taskItem: TaskQueue.TaskItem,
        cancellationMessage: String,
        timeoutSeconds: TimeInterval = 30,
        globalEnabledOverride: Bool? = nil,
        hooks: Hooks? = nil
    ) async -> OpResult {
        guard shouldVerify(config: config, globalDefault: globalEnabledOverride) else {
            return .success(())
        }

        let activeHooks = hooks ?? hooksForTesting
        let regularItems = items.filter { item in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: item.localURL.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !regularItems.isEmpty else {
            return .success(())
        }

        if !(await waitIfPausedOrCancelled(taskItem: taskItem)) {
            return .failure(FileOpError(message: cancellationMessage))
        }

        taskItem.checksumVerificationStatus = .verifying
        taskItem.notifyStatusChanged()

        var verifiedAlgorithm: ChecksumAlgorithm?
        var anyUnverified = false
        var unverifiedReason: String?

        for item in regularItems {
            if !(await waitIfPausedOrCancelled(taskItem: taskItem)) {
                return .failure(FileOpError(message: cancellationMessage))
            }

            guard
                let remoteTarget = makeRemoteHashTarget(
                    item: item,
                    config: config,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            else {
                continue
            }

            let isCancelledCheck: @Sendable () -> Bool = {
                taskItem.isCancelled || Task.isCancelled
            }

            let resolution: RemoteChecksumService.RemoteChecksumResolution
            if let resolveHook = activeHooks?.resolveRemoteChecksums {
                resolution = await resolveHook(remoteTarget, preferredAlgorithms, timeoutSeconds, isCancelledCheck)
            } else {
                resolution = await RemoteChecksumService.resolveChecksums(
                    for: remoteTarget,
                    algorithms: preferredAlgorithms,
                    timeoutSeconds: timeoutSeconds,
                    isCancelled: isCancelledCheck
                )
            }

            if taskItem.isCancelled || Task.isCancelled {
                return .failure(FileOpError(message: cancellationMessage))
            }

            switch resolution {
            case .cancelled:
                return .failure(FileOpError(message: cancellationMessage))

            case .serverUnsupported(let reason):
                anyUnverified = true
                if unverifiedReason == nil {
                    unverifiedReason = reason
                }
                // Server lacks protocol-native checksum support; finish cleanly without re-probing every file.
                taskItem.checksumVerificationStatus = .unverified(reason: unverifiedReason)
                taskItem.notifyStatusChanged()
                return .success(())

            case .failed(let err):
                if taskItem.isCancelled || Task.isCancelled {
                    return .failure(FileOpError(message: cancellationMessage))
                }
                let msg = String(
                    format: GotooL10n.text(
                        "taskQueue.checksum.probeFailedFormat",
                        defaultValue: "Checksum verification failed for %@: %@"
                    ),
                    item.displayName,
                    err.message
                )
                var staged = taskItem.stagedErrorEntries
                staged.append(
                    TaskQueue.TaskErrorEntry(
                        itemName: item.displayName,
                        sourcePath: item.localURL.path,
                        message: msg
                    )
                )
                taskItem.stagedErrorEntries = staged
                taskItem.notifyStatusChanged()
                return .failure(FileOpError(message: msg))

            case .resolved(let remoteResult):
                guard let (algorithm, remoteDigest) = selectComparisonDigest(from: remoteResult) else {
                    anyUnverified = true
                    if unverifiedReason == nil {
                        unverifiedReason = remoteResult.unavailableReason
                    }
                    taskItem.checksumVerificationStatus = .unverified(reason: unverifiedReason)
                    taskItem.notifyStatusChanged()
                    return .success(())
                }

                if !(await waitIfPausedOrCancelled(taskItem: taskItem)) {
                    return .failure(FileOpError(message: cancellationMessage))
                }

                let localHashResult: Result<FileHashResult, FileOpError>
                if let localHook = activeHooks?.computeLocalHashes {
                    localHashResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                        localHook(item.localURL, [algorithm], isCancelledCheck)
                    }
                } else {
                    localHashResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                        FileService.computeHashes(
                            for: item.localURL,
                            algorithms: [algorithm],
                            isCancelled: isCancelledCheck
                        )
                    }
                }

                if taskItem.isCancelled || Task.isCancelled {
                    return .failure(FileOpError(message: cancellationMessage))
                }

                switch localHashResult {
                case .failure(let err):
                    if taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: cancellationMessage))
                    }
                    let msg = String(
                        format: GotooL10n.text(
                            "taskQueue.checksum.localHashFailedFormat",
                            defaultValue: "Local checksum calculation failed for %@: %@"
                        ),
                        item.displayName,
                        err.message
                    )
                    var staged = taskItem.stagedErrorEntries
                    staged.append(
                        TaskQueue.TaskErrorEntry(
                            itemName: item.displayName,
                            sourcePath: item.localURL.path,
                            message: msg
                        )
                    )
                    taskItem.stagedErrorEntries = staged
                    taskItem.notifyStatusChanged()
                    return .failure(FileOpError(message: msg))

                case .success(let localHashes):
                    let localDigest = algorithm.digest(from: localHashes).lowercased()
                    let normalizedRemote = remoteDigest.lowercased()
                    if localDigest != normalizedRemote {
                        let expectedDigest: String
                        let actualDigest: String
                        switch direction {
                        case .upload:
                            expectedDigest = localDigest
                            actualDigest = normalizedRemote
                        case .download:
                            expectedDigest = normalizedRemote
                            actualDigest = localDigest
                        }

                        taskItem.checksumVerificationStatus = .mismatch(
                            algorithm: algorithm,
                            expected: expectedDigest,
                            actual: actualDigest
                        )
                        taskItem.disableResumeOnNextRetry = true

                        let entryMessage = String(
                            format: GotooL10n.text(
                                "taskQueue.checksum.mismatchDetailFormat",
                                defaultValue: "Checksum mismatch (%@) — expected %@, actual %@"
                            ),
                            algorithm.displayName,
                            expectedDigest,
                            actualDigest
                        )
                        var staged = taskItem.stagedErrorEntries
                        staged.append(
                            TaskQueue.TaskErrorEntry(
                                itemName: item.displayName,
                                sourcePath: item.localURL.path,
                                message: entryMessage
                            )
                        )
                        taskItem.stagedErrorEntries = staged
                        taskItem.notifyStatusChanged()

                        let summaryMessage = String(
                            format: GotooL10n.text(
                                "taskQueue.checksum.mismatchSummaryFormat",
                                defaultValue: "Checksum mismatch (%@) for %@"
                            ),
                            algorithm.displayName,
                            item.displayName
                        )
                        return .failure(FileOpError(message: summaryMessage))
                    }

                    if verifiedAlgorithm == nil {
                        verifiedAlgorithm = algorithm
                    }
                }
            }
        }

        if taskItem.isCancelled || Task.isCancelled {
            return .failure(FileOpError(message: cancellationMessage))
        }

        if anyUnverified {
            taskItem.checksumVerificationStatus = .unverified(reason: unverifiedReason)
        } else if let verifiedAlgorithm {
            taskItem.checksumVerificationStatus = .verified(algorithm: verifiedAlgorithm)
        }
        taskItem.notifyStatusChanged()
        return .success(())
    }

    private static func selectComparisonDigest(
        from result: RemoteChecksumService.RemoteChecksumResult
    ) -> (ChecksumAlgorithm, String)? {
        for algo in preferredAlgorithms {
            if let digest = result.digest(for: algo), !digest.isEmpty {
                return (algo, digest)
            }
        }
        return nil
    }

    private static func makeRemoteHashTarget(
        item: VerificationItem,
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) -> HashTarget? {
        let syntheticURL = URL(fileURLWithPath: item.remotePath)
        let location: HashTarget.Location
        switch config.kind {
        case .sftp:
            location = .sftp(
                config: config,
                remotePath: item.remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .ftp:
            location = .ftp(
                config: config,
                remotePath: item.remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .webdav:
            location = .webdav(
                config: config,
                remotePath: item.remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .ssh, .smb, .s3:
            return nil
        }
        return HashTarget(
            id: "\(config.id.uuidString):\(item.remotePath)",
            displayName: item.displayName,
            url: syntheticURL,
            byteCount: item.byteCount,
            location: location
        )
    }

    private static func waitIfPausedOrCancelled(taskItem: TaskQueue.TaskItem) async -> Bool {
        let resumed = await taskItem.pauseGate.waitIfPausedAsync()
        return resumed && !taskItem.isCancelled && !Task.isCancelled
    }
}
