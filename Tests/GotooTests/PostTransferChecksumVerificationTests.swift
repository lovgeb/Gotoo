import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Int = 0

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }

    var value: Int {
        lock.withLock { storage }
    }
}

private final class LockedList<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.withLock { storage.append(element) }
    }

    var elements: [Element] {
        lock.withLock { storage }
    }
}

@Suite("Post-Transfer Checksum Verification Tests", .serialized)
@MainActor
struct PostTransferChecksumVerificationTests {

    private func makeTempDir(_ prefix: String = "gotoo-checksum-verify") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeServerConfig(
        kind: ServerProtocolKind,
        override: ServerChecksumVerificationOverride = .inherit
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "Verify \(kind.rawValue)",
            kind: kind,
            host: "127.0.0.1",
            port: kind == .sftp ? 22 : (kind == .ftp ? 21 : 443),
            username: "tester",
            basePath: "/",
            checksumVerificationOverride: override
        )
    }

    private func waitUntil(
        timeoutSeconds: Double = 5.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for expected condition")
    }

    // MARK: - 1. Settings & Per-Server Override Models

    @Test("UserSettings defaults verifyTransferChecksums to false and round-trips via Codable")
    func userSettingsDefaultAndRoundTrip() throws {
        let defaults = UserSettings()
        #expect(defaults.verifyTransferChecksums == false)

        var enabled = defaults
        enabled.verifyTransferChecksums = true
        let encoded = try JSONEncoder().encode(enabled)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.verifyTransferChecksums == true)

        // Legacy payload missing verifyTransferChecksums must default to false.
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.verifyTransferChecksums == false)
    }

    @Test("ServerConnectionConfig tri-state override resolves effective verification state and round-trips")
    func serverOverrideResolutionAndRoundTrip() throws {
        let inherit = makeServerConfig(kind: .sftp, override: .inherit)
        let enabled = makeServerConfig(kind: .ftp, override: .enabled)
        let disabled = makeServerConfig(kind: .webdav, override: .disabled)

        #expect(inherit.effectiveChecksumVerificationEnabled(globalDefault: false) == false)
        #expect(inherit.effectiveChecksumVerificationEnabled(globalDefault: true) == true)
        #expect(enabled.effectiveChecksumVerificationEnabled(globalDefault: false) == true)
        #expect(enabled.effectiveChecksumVerificationEnabled(globalDefault: true) == true)
        #expect(disabled.effectiveChecksumVerificationEnabled(globalDefault: false) == false)
        #expect(disabled.effectiveChecksumVerificationEnabled(globalDefault: true) == false)

        // Unsupported protocols stay disabled regardless of global or per-server override.
        let smb = makeServerConfig(kind: .smb, override: .enabled)
        let ssh = makeServerConfig(kind: .ssh, override: .enabled)
        let s3 = makeServerConfig(kind: .s3, override: .enabled)
        #expect(TransferChecksumVerifier.shouldVerify(config: smb, globalDefault: true) == false)
        #expect(TransferChecksumVerifier.shouldVerify(config: ssh, globalDefault: true) == false)
        #expect(TransferChecksumVerifier.shouldVerify(config: s3, globalDefault: true) == false)
        #expect(TransferChecksumVerifier.shouldVerify(config: enabled, globalDefault: false) == true)
        #expect(TransferChecksumVerifier.shouldVerify(config: disabled, globalDefault: true) == false)

        let encoded = try JSONEncoder().encode(enabled)
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: encoded)
        #expect(decoded.checksumVerificationOverride == .enabled)
    }

    @Test("ConnectServerWindowController exposes tri-state checksum verification override")
    func connectServerWindowControllerTriStateOverride() {
        let controller = ConnectServerWindowController()
        _ = controller.window
        #expect(controller.currentChecksumVerificationOverrideForTesting == .inherit)

        controller.setChecksumVerificationOverrideForTesting(.enabled)
        #expect(controller.currentChecksumVerificationOverrideForTesting == .enabled)

        controller.setChecksumVerificationOverrideForTesting(.disabled)
        #expect(controller.currentChecksumVerificationOverrideForTesting == .disabled)

        controller.setChecksumVerificationOverrideForTesting(.inherit)
        #expect(controller.currentChecksumVerificationOverrideForTesting == .inherit)
    }

    // MARK: - 2. RemoteUploadPipelineExecutor Verification Behavior

    @Test("RemoteUploadPipelineExecutor makes zero remote checksum calls when verification is disabled")
    func uploadPipelineSkipsVerificationWhenDisabled() async throws {
        let dir = try makeTempDir("gotoo-verify-disabled")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("payload.bin")
        try Data("unchanged payload".utf8).write(to: file)

        let probeCount = AtomicCounter()
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Upload Disabled", destination: dir)
        let uploadHooks = RemoteUploadPipelineExecutor.Hooks(
            uploadWebDAVBatch: { _, _, _, onProgress in
                onProgress(1.0, 17, 17)
                return .success(())
            }
        )
        let verifyHooks = TransferChecksumVerifier.Hooks(
            resolveRemoteChecksums: { _, _, _, _ in
                probeCount.increment()
                return .serverUnsupported(reason: "Should not be called")
            }
        )

        let result = await TransferChecksumVerifier.$globalEnabledOverrideForTesting.withValue(false) {
            await TransferChecksumVerifier.$hooksForTesting.withValue(verifyHooks) {
                await RemoteUploadPipelineExecutor.execute(
                    config: makeServerConfig(kind: .webdav, override: .inherit),
                    targets: [RemoteUploadTarget(localURL: file, remoteTarget: "/remote/payload.bin")],
                    password: nil,
                    tailscaleRoute: nil,
                    taskItem: taskItem,
                    options: RemoteUploadOptions(
                        cancellationMessage: "Cancelled",
                        unsupportedProtocolMessage: "Unsupported"
                    ),
                    hooks: uploadHooks,
                    onProgress: { _, _, _ in }
                )
            }
        }

        if case .failure(let err) = result {
            Issue.record("Expected upload success, got: \(err.message)")
        }
        #expect(probeCount.value == 0)
        #expect(taskItem.checksumVerificationStatus == .none)
    }

    @Test("RemoteUploadPipelineExecutor verifies matching SHA-256 across SFTP, FTP, and WebDAV")
    func uploadPipelineVerifiesMatchingHashesAcrossProtocols() async throws {
        let dir = try makeTempDir("gotoo-verify-match")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("archive.tar")
        let payload = Data("verified transfer content 1234567890".utf8)
        try payload.write(to: file)

        let localHashResult = try FileService.computeHashes(for: file, algorithms: [.sha256]).get()
        let expectedSHA256 = localHashResult.sha256

        for kind in [ServerProtocolKind.sftp, .ftp, .webdav] {
            let probeCount = AtomicCounter()
            let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Upload \(kind.rawValue)", destination: dir)

            let uploadHooks = RemoteUploadPipelineExecutor.Hooks(
                uploadWebDAVBatch: { _, _, _, onProgress in
                    onProgress(1.0, Int64(payload.count), Int64(payload.count))
                    return .success(())
                },
                uploadFTPBatch: { items, _, onProgress in
                    onProgress(1.0, Int64(payload.count), Int64(payload.count))
                    return FTPService.FTPBatchUploadResult(
                        completedCount: items.count,
                        failures: [],
                        wasCancelled: false
                    )
                },
                uploadSFTPBatch: { _, _, _, _, onProgress in
                    onProgress(1.0, Int64(payload.count), Int64(payload.count))
                    return .success(())
                },
                uploadSFTP: { _, _, _, _, onProgress in
                    onProgress(1.0, Int64(payload.count), Int64(payload.count))
                    return .success(())
                }
            )
            let verifyHooks = TransferChecksumVerifier.Hooks(
                resolveRemoteChecksums: { _, _, _, _ in
                    probeCount.increment()
                    return .resolved(
                        RemoteChecksumService.RemoteChecksumResult(
                            fileName: "archive.tar",
                            byteCount: Int64(payload.count),
                            digests: [.sha256: expectedSHA256],
                            source: .server(protocolLabel: kind.rawValue)
                        )
                    )
                }
            )

            let result = await TransferChecksumVerifier.$globalEnabledOverrideForTesting.withValue(false) {
                await TransferChecksumVerifier.$hooksForTesting.withValue(verifyHooks) {
                    await RemoteUploadPipelineExecutor.execute(
                        config: makeServerConfig(kind: kind, override: .enabled),
                        targets: [RemoteUploadTarget(localURL: file, remoteTarget: "/remote/archive.tar")],
                        password: nil,
                        tailscaleRoute: nil,
                        taskItem: taskItem,
                        options: RemoteUploadOptions(
                            cancellationMessage: "Cancelled",
                            unsupportedProtocolMessage: "Unsupported"
                        ),
                        hooks: uploadHooks,
                        onProgress: { _, _, _ in }
                    )
                }
            }

            if case .failure(let err) = result {
                Issue.record("Expected verified upload for \(kind.rawValue), got: \(err.message)")
            }
            #expect(probeCount.value == 1)
            #expect(taskItem.checksumVerificationStatus == .verified(algorithm: .sha256))
            #expect(taskItem.disableResumeOnNextRetry == false)
        }
    }

    @Test("Unsupported remote server finishes transfer cleanly and marks status as unverified")
    func serverUnsupportedFinishesCleanlyAsUnverified() async throws {
        let dir = try makeTempDir("gotoo-verify-unsupported")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notes.txt")
        try Data("hello unsupported server".utf8).write(to: file)

        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Upload Unsupported", destination: dir)
        let uploadHooks = RemoteUploadPipelineExecutor.Hooks(
            uploadSFTPBatch: { _, _, _, _, onProgress in
                onProgress(1.0, 24, 24)
                return .success(())
            },
            uploadSFTP: { _, _, _, _, onProgress in
                onProgress(1.0, 24, 24)
                return .success(())
            }
        )
        let verifyHooks = TransferChecksumVerifier.Hooks(
            resolveRemoteChecksums: { _, _, _, _ in
                .serverUnsupported(reason: "Server does not expose check-file extension")
            }
        )

        let result = await TransferChecksumVerifier.$globalEnabledOverrideForTesting.withValue(true) {
            await TransferChecksumVerifier.$hooksForTesting.withValue(verifyHooks) {
                await RemoteUploadPipelineExecutor.execute(
                    config: makeServerConfig(kind: .sftp, override: .inherit),
                    targets: [RemoteUploadTarget(localURL: file, remoteTarget: "/remote/notes.txt")],
                    password: nil,
                    tailscaleRoute: nil,
                    taskItem: taskItem,
                    options: RemoteUploadOptions(
                        cancellationMessage: "Cancelled",
                        unsupportedProtocolMessage: "Unsupported"
                    ),
                    hooks: uploadHooks,
                    onProgress: { _, _, _ in }
                )
            }
        }

        if case .failure(let err) = result {
            Issue.record("Expected clean success on serverUnsupported, got: \(err.message)")
        }
        if case .unverified(let reason) = taskItem.checksumVerificationStatus {
            #expect(reason?.contains("check-file") == true)
        } else {
            Issue.record("Expected .unverified status, got \(taskItem.checksumVerificationStatus)")
        }
        #expect(taskItem.stagedErrorEntries.isEmpty)
        #expect(taskItem.errorEntries.isEmpty)
        #expect(taskItem.disableResumeOnNextRetry == false)
    }

    // MARK: - 3. TaskQueue Completion Holding, Mismatch Auto-Retry & Cancellation

    @Test("TaskQueue holds onRemoteTransferFinished until verification completes")
    func taskQueueHoldsCompletionUntilVerificationFinishes() async throws {
        let dir = try makeTempDir("gotoo-verify-hold")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("video.bin")
        let payload = Data("hold completion payload".utf8)
        try payload.write(to: file)
        let expectedSHA256 = try FileService.computeHashes(for: file, algorithms: [.sha256]).get().sha256

        let queue = TaskQueue()
        queue.maxConcurrent = 1
        let finishedCount = AtomicCounter()
        queue.onRemoteTransferFinished = { _, _ in
            finishedCount.increment()
        }

        let enteredVerification = AsyncStream<Void>.makeStream()
        let releaseVerification = AsyncStream<Void>.makeStream()
        let config = makeServerConfig(kind: .sftp, override: .enabled)

        let task = queue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "Download With Hold",
            destination: dir
        ) { taskItem, _ in
            let hooks = TransferChecksumVerifier.Hooks(
                resolveRemoteChecksums: { _, _, _, _ in
                    enteredVerification.continuation.yield(())
                    for await _ in releaseVerification.stream {
                        break
                    }
                    return .resolved(
                        RemoteChecksumService.RemoteChecksumResult(
                            fileName: "video.bin",
                            byteCount: Int64(payload.count),
                            digests: [.sha256: expectedSHA256],
                            source: .server(protocolLabel: "SFTP")
                        )
                    )
                }
            )
            return await TransferChecksumVerifier.$hooksForTesting.withValue(hooks) {
                await TransferChecksumVerifier.verify(
                    items: [TransferChecksumVerifier.VerificationItem(localURL: file, remotePath: "/video.bin")],
                    config: config,
                    password: nil,
                    tailscaleRoute: nil,
                    direction: .download,
                    taskItem: taskItem,
                    cancellationMessage: "Cancelled"
                )
            }
        }

        for await _ in enteredVerification.stream {
            break
        }
        // Verification is in flight: completion must still be held.
        #expect(finishedCount.value == 0)
        #expect(task.checksumVerificationStatus == .verifying)

        releaseVerification.continuation.yield(())
        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }

        #expect(finishedCount.value == 1)
        #expect(task.checksumVerificationStatus == .verified(algorithm: .sha256))
    }

    @Test("Checksum mismatch records digest error, disables resume on retry, and succeeds on clean auto-retry")
    func checksumMismatchFailsAndRetriesWithoutResume() async throws {
        let dir = try makeTempDir("gotoo-verify-mismatch-retry")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("dataset.bin")
        let payload = Data("retryable mismatch payload".utf8)
        try payload.write(to: file)
        let localSHA256 = try FileService.computeHashes(for: file, algorithms: [.sha256]).get().sha256
        let wrongSHA256 = String(repeating: "0", count: 64)

        let queue = TaskQueue()
        queue.maxConcurrent = 1
        queue.autoRetryMaxAttempts = 1
        queue.autoRetryBaseDelaySeconds = 0.1

        let attemptCounter = AtomicCounter()
        let resumeFlags = LockedList<Bool>()
        let observedMismatchError = LockedList<String>()
        let config = makeServerConfig(kind: .ftp, override: .enabled)

        let task = queue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "Mismatch Retry Download",
            destination: dir
        ) { taskItem, _ in
            let attempt = attemptCounter.increment()
            let effectiveResumeExisting = !taskItem.disableResumeOnNextRetry
            resumeFlags.append(effectiveResumeExisting)

            let remoteDigest = attempt == 1 ? wrongSHA256 : localSHA256
            let hooks = TransferChecksumVerifier.Hooks(
                resolveRemoteChecksums: { _, _, _, _ in
                    .resolved(
                        RemoteChecksumService.RemoteChecksumResult(
                            fileName: "dataset.bin",
                            byteCount: Int64(payload.count),
                            digests: [.sha256: remoteDigest],
                            source: .server(protocolLabel: "FTP")
                        )
                    )
                }
            )
            let result = await TransferChecksumVerifier.$hooksForTesting.withValue(hooks) {
                await TransferChecksumVerifier.verify(
                    items: [TransferChecksumVerifier.VerificationItem(localURL: file, remotePath: "/dataset.bin")],
                    config: config,
                    password: nil,
                    tailscaleRoute: nil,
                    direction: .download,
                    taskItem: taskItem,
                    cancellationMessage: "Cancelled"
                )
            }
            if attempt == 1, let detail = taskItem.stagedErrorEntries.last?.message {
                observedMismatchError.append(detail)
            }
            return result
        }

        try await waitUntil(timeoutSeconds: 6.0) {
            if case .finished = task.state { return true }
            return false
        }

        #expect(attemptCounter.value == 2)
        #expect(resumeFlags.elements == [true, false])
        #expect(task.checksumVerificationStatus == .verified(algorithm: .sha256))
        #expect(task.disableResumeOnNextRetry == false)

        let firstError = observedMismatchError.elements.first ?? ""
        #expect(firstError.contains("SHA-256"))
        #expect(firstError.contains(wrongSHA256))
        #expect(firstError.contains(localSHA256))
    }

    @Test("Cancelling a task during verification terminates in-flight check and marks task cancelled")
    func cancelDuringVerificationTransitionsToCancelled() async throws {
        let dir = try makeTempDir("gotoo-verify-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cancel-me.bin")
        try Data("cancel verification test".utf8).write(to: file)

        let queue = TaskQueue()
        queue.maxConcurrent = 1
        let enteredVerification = AsyncStream<Void>.makeStream()
        let config = makeServerConfig(kind: .webdav, override: .enabled)

        let task = queue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "Cancel Verification",
            destination: dir
        ) { taskItem, _ in
            let hooks = TransferChecksumVerifier.Hooks(
                resolveRemoteChecksums: { _, _, _, isCancelled in
                    enteredVerification.continuation.yield(())
                    while !isCancelled() && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(15))
                    }
                    return .cancelled
                }
            )
            return await TransferChecksumVerifier.$hooksForTesting.withValue(hooks) {
                await TransferChecksumVerifier.verify(
                    items: [TransferChecksumVerifier.VerificationItem(localURL: file, remotePath: "/cancel-me.bin")],
                    config: config,
                    password: nil,
                    tailscaleRoute: nil,
                    direction: .download,
                    taskItem: taskItem,
                    cancellationMessage: "Cancelled"
                )
            }
        }

        for await _ in enteredVerification.stream {
            break
        }
        queue.cancel(task)

        try await waitUntil {
            if case .cancelled = task.state { return true }
            return false
        }
        #expect(task.checksumVerificationStatus == .none)
    }

    // MARK: - 4. Transfer Queue State Column Verification Badges

    @Test("TaskListWindowController renders compact verification badges in the state column")
    func taskListStateColumnRendersVerificationBadges() async throws {
        let dir = try makeTempDir("gotoo-verify-ui")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sharedQueue = TaskQueue.shared
        let task = sharedQueue.enqueueCustom(kind: .upload, title: "Badge Verification Test", destination: dir) {
            .success(())
        }
        try await waitUntil {
            if case .finished = task.state { return true }
            return false
        }
        defer {
            sharedQueue.clearFinished()
        }

        let ctrl = TaskListWindowController()
        ctrl.window?.layoutIfNeeded()

        guard let row = sharedQueue.tasks.firstIndex(where: { $0.id == task.id }) else {
            Issue.record("Expected enqueued task to appear in TaskQueue.shared")
            return
        }

        task.checksumVerificationStatus = .verifying
        ctrl.refresh()
        #expect(ctrl.stateBadgeTextForTesting(atRow: row) == TaskQueue.ChecksumVerificationStatus.verifying.badgeLabel)

        let verifiedStatus = TaskQueue.ChecksumVerificationStatus.verified(algorithm: .sha256)
        task.checksumVerificationStatus = verifiedStatus
        ctrl.refresh()
        #expect(ctrl.stateBadgeTextForTesting(atRow: row) == verifiedStatus.badgeLabel)

        let unverifiedStatus = TaskQueue.ChecksumVerificationStatus.unverified(reason: "Unsupported")
        task.checksumVerificationStatus = unverifiedStatus
        ctrl.refresh()
        #expect(ctrl.stateBadgeTextForTesting(atRow: row) == unverifiedStatus.badgeLabel)

        let mismatchStatus = TaskQueue.ChecksumVerificationStatus.mismatch(
            algorithm: .sha256,
            expected: String(repeating: "a", count: 64),
            actual: String(repeating: "b", count: 64)
        )
        task.checksumVerificationStatus = mismatchStatus
        ctrl.refresh()
        #expect(ctrl.stateBadgeTextForTesting(atRow: row) == mismatchStatus.badgeLabel)
    }
}
