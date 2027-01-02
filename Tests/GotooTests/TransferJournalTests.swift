import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Transfer Journal, Auto-Retry Backoff, Bulk Retry & Log Export Tests", .serialized)
@MainActor
struct TransferJournalTests {

    private final class AtomicInt: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int
        init(_ initial: Int = 0) { self.value = initial }
        var current: Int { lock.withLock { value } }
        @discardableResult
        func increment() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
    }

    private func makeTempDir(_ prefix: String = "gotoo-journal-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        timeoutSeconds: Double = 4.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting for expected condition")
    }

    // MARK: - 1. Journal Persistence & Secret Safety

    @Test("Enqueueing local and remote transfers writes valid transfer-queue.json without secrets and excludes session-only tasks")
    func persistLocalAndRemoteWithoutSecrets() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("transfer-queue.json")
        let srcFile = dir.appendingPathComponent("report.txt")
        let dstDir = dir.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: srcFile)

        let queue = TaskQueue(journalURL: journalURL)
        queue.maxConcurrent = 1

        // Hold slot 1 with a session-only custom task so subsequent tasks stay queued/paused for inspection
        let gate = DispatchSemaphore(value: 0)
        let blocker = queue.enqueueCustom(kind: .copy, title: "Session Blocker", destination: dstDir) {
            _ = gate.wait(timeout: .now() + 2.0)
            return .success(())
        }
        defer {
            gate.signal()
            queue.cancelAll()
        }

        // 1) Local copy task -> should be persisted
        let localTask = queue.enqueue(
            [FileService.makeEntry(for: srcFile)],
            kind: .copy,
            destination: dstDir,
            conflictPolicy: .overwrite
        )

        // 2) Password-protected archive -> must remain session-only (never persisted)
        let secretArchivePassword = "SuperSecretArchivePassword!999"
        let encryptedTask = queue.enqueue(
            [FileService.makeEntry(for: srcFile)],
            kind: .compress,
            destination: dstDir,
            archiveFormat: .zip,
            archiveName: "secret",
            password: secretArchivePassword
        )
        #expect(encryptedTask.isSessionOnly == true)

        // 3) Remote SFTP download with serverID -> persisted without any plaintext password
        let serverID = UUID()
        let remoteSpec = PersistedTransferSpec(
            kind: .download,
            title: "SFTP Download",
            destinationPath: dstDir.appendingPathComponent("remote.bin").path,
            remoteServerID: serverID,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: ["/srv/data/remote.bin"],
            resumeExisting: true,
            requiresKeychainPassword: true
        )
        let remoteTask = queue.enqueueRemoteTransfer(
            kind: .download,
            title: "SFTP Download",
            destination: dstDir.appendingPathComponent("remote.bin"),
            persistedSpec: remoteSpec
        ) { _, _ in
            .success(())
        }

        #expect(queue.persistJournalSync() == true)
        TransferJournalStore.flushPendingWrites()

        let rawJSON = try String(contentsOf: journalURL, encoding: .utf8)
        #expect(!rawJSON.contains(secretArchivePassword))
        #expect(!rawJSON.contains(blocker.id.uuidString))
        #expect(!rawJSON.contains(encryptedTask.id.uuidString))
        #expect(rawJSON.contains(localTask.id.uuidString))
        #expect(rawJSON.contains(remoteTask.id.uuidString))
        #expect(rawJSON.contains(serverID.uuidString))

        let loaded = TransferJournalStore.loadWithStatus(from: journalURL)
        #expect(loaded.didFailDecode == false)
        #expect(loaded.entries.count == 2)
        #expect(loaded.entries.contains { $0.id == localTask.id && $0.kind == .copy })
        #expect(loaded.entries.contains { $0.id == remoteTask.id && $0.remoteServerID == serverID && $0.requiresKeychainPassword == true })
    }

    // MARK: - 2. Launch Restoration & End-to-End Local Resume

    @Test("Restoring from journal loads unfinished tasks as paused and failed tasks as failed, and resuming executes transfer end to end")
    func restorePausedAndFailedTasksAndResumeLocalTransfer() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("transfer-queue.json")
        let srcFile = dir.appendingPathComponent("payload.txt")
        let dstDir = dir.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try Data("persisted-content".utf8).write(to: srcFile)

        let runningSpec = PersistedTransferSpec(
            kind: .copy,
            title: "Copy payload.txt",
            sourcePaths: [srcFile.path],
            destinationPath: dstDir.path,
            conflictPolicy: .overwrite,
            state: .running
        )
        let failedEntry = TaskQueue.TaskErrorEntry(
            itemName: "remote.bin",
            sourcePath: "/srv/remote.bin",
            message: "Connection timed out"
        )
        let failedSpec = PersistedTransferSpec(
            kind: .download,
            title: "Failed SFTP Download",
            destinationPath: dstDir.appendingPathComponent("remote.bin").path,
            remoteServerID: UUID(),
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: ["/srv/remote.bin"],
            state: .failed,
            failureMessage: "Connection timed out",
            retryCount: 2,
            errorEntries: [failedEntry]
        )

        #expect(TransferJournalStore.saveSync([runningSpec, failedSpec], to: journalURL) == true)

        // Simulate app restart with a fresh TaskQueue instance
        let restoredQueue = TaskQueue(journalURL: journalURL)
        let result = restoredQueue.restoreFromJournal()
        #expect(result.didFailDecode == false)
        #expect(restoredQueue.tasks.count == 2)

        let restoredLocal = try #require(restoredQueue.tasks.first { $0.id == runningSpec.id })
        let restoredFailed = try #require(restoredQueue.tasks.first { $0.id == failedSpec.id })

        // Unfinished task must restore as .paused and NOT auto-start
        if case .paused = restoredLocal.state {
            #expect(true)
        } else {
            Issue.record("Expected restored running task to be .paused, got \(restoredLocal.stateText)")
        }
        let copiedFileURL = dstDir.appendingPathComponent("payload.txt")
        #expect(!FileManager.default.fileExists(atPath: copiedFileURL.path))

        // Failed task must restore as .failed with preserved error entries and retry count
        if case .failed(let msg) = restoredFailed.state {
            #expect(msg == "Connection timed out")
        } else {
            Issue.record("Expected restored failed task to remain .failed")
        }
        #expect(restoredFailed.errorEntries.count == 1)
        #expect(restoredFailed.errorEntries[0].itemName == "remote.bin")
        #expect(restoredFailed.retryCount == 2)
        #expect(restoredFailed.canRetry == true)

        // Resuming the restored local task executes end to end
        restoredQueue.resume(restoredLocal)
        try await waitUntil {
            if case .finished = restoredLocal.state { return true }
            return false
        }
        #expect(try String(contentsOf: copiedFileURL, encoding: .utf8) == "persisted-content")
    }

    // MARK: - 3. Rehydration Error Handling (Missing Server / Keychain / Source)

    @Test("Rehydration fails gracefully with clear messages when server config or Keychain credentials are missing")
    func rehydrationHandlesMissingServerAndKeychain() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("transfer-queue.json")
        let missingServerID = UUID()
        let existingServer = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "deploy"
        )

        let missingServerSpec = PersistedTransferSpec(
            kind: .download,
            title: "Missing Server Download",
            destinationPath: dir.appendingPathComponent("a.bin").path,
            remoteServerID: missingServerID,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: ["/remote/a.bin"],
            state: .paused
        )
        let missingKeychainSpec = PersistedTransferSpec(
            kind: .download,
            title: "Missing Keychain Download",
            destinationPath: dir.appendingPathComponent("b.bin").path,
            remoteServerID: existingServer.id,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: ["/remote/b.bin"],
            requiresKeychainPassword: true,
            state: .paused
        )

        #expect(TransferJournalStore.saveSync([missingServerSpec, missingKeychainSpec], to: journalURL) == true)

        let queue = TaskQueue(journalURL: journalURL)
        queue.autoRetryMaxAttempts = 0
        queue.serverLookup = { id in
            id == existingServer.id ? existingServer : nil
        }
        queue.passwordLookup = { _ in nil }
        queue.tailscaleStatusLookup = { .empty }

        queue.restoreFromJournal()
        let t1 = try #require(queue.tasks.first { $0.id == missingServerSpec.id })
        let t2 = try #require(queue.tasks.first { $0.id == missingKeychainSpec.id })

        queue.resume(t1)
        queue.resume(t2)

        try await waitUntil {
            if case .failed = t1.state, case .failed = t2.state { return true }
            return false
        }

        if case .failed(let msg1) = t1.state {
            #expect(!msg1.isEmpty)
        }
        if case .failed(let msg2) = t2.state {
            #expect(!msg2.isEmpty)
        }
    }

    // MARK: - 4. Corrupt Journal Backup & Recovery

    @Test("Corrupt transfer-queue.json creates a timestamped .bak backup and recovers with an empty queue")
    func corruptJournalCreatesBackupAndStartsEmpty() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("transfer-queue.json")
        let corruptPayload = "{ not valid json !!!"
        try Data(corruptPayload.utf8).write(to: journalURL)

        let queue = TaskQueue(journalURL: journalURL)
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let result = queue.restoreFromJournal(now: fixedNow)

        #expect(result.didFailDecode == true)
        #expect(result.entries.isEmpty)
        #expect(queue.tasks.isEmpty)

        let backupURL = try #require(result.backupURL)
        #expect(backupURL.lastPathComponent.hasPrefix("transfer-queue.json."))
        #expect(backupURL.pathExtension == "bak")
        #expect(try String(contentsOf: backupURL, encoding: .utf8) == corruptPayload)
    }

    // MARK: - 5. Exponential Backoff Auto-Retry & Cancellation

    @Test("Transient remote failures auto-retry with exponential backoff up to autoRetryMaxAttempts and cancellation stops pending timer")
    func autoRetryBackoffAndCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Verify exponential backoff math
        #expect(TaskQueue.retryDelay(attempt: 1, baseDelaySeconds: 2.0) == 2.0)
        #expect(TaskQueue.retryDelay(attempt: 2, baseDelaySeconds: 2.0) == 4.0)
        #expect(TaskQueue.retryDelay(attempt: 3, baseDelaySeconds: 2.0) == 8.0)

        // Verify transient vs non-transient classification
        #expect(TaskQueue.isTransientRemoteError("Connection reset by peer") == true)
        #expect(TaskQueue.isTransientRemoteError("Request timed out") == true)
        #expect(TaskQueue.isTransientRemoteError("HTTP 503 Service Temporarily Unavailable") == true)
        #expect(TaskQueue.isTransientRemoteError("Permission denied (403)") == false)
        #expect(TaskQueue.isTransientRemoteError("Authentication failed") == false)

        let queue = TaskQueue()
        queue.autoRetryMaxAttempts = 2
        queue.autoRetryBaseDelaySeconds = 0.1

        let attempts = AtomicInt(0)
        let flakyTask = queue.enqueueRemoteTransfer(kind: .download, title: "Flaky Remote", destination: dir) { _, _ in
            if attempts.increment() <= 2 {
                return .failure(FileOpError(message: "Connection reset by peer"))
            }
            return .success(())
        }

        try await waitUntil(timeoutSeconds: 4.0) {
            if case .finished = flakyTask.state { return true }
            return false
        }
        #expect(attempts.current == 3)
        #expect(flakyTask.retryCount == 2)

        // Non-transient error must NOT schedule auto-retry
        let authAttempts = AtomicInt(0)
        let authTask = queue.enqueueRemoteTransfer(kind: .upload, title: "Auth Fail", destination: dir) { _, _ in
            authAttempts.increment()
            return .failure(FileOpError(message: "Authentication failed (401)"))
        }
        try await waitUntil {
            if case .failed = authTask.state { return true }
            return false
        }
        #expect(queue.hasPendingAutoRetry(for: authTask.id) == false)
        #expect(authAttempts.current == 1)

        // Cancelling during a long backoff timer must stop the retry immediately
        queue.autoRetryBaseDelaySeconds = 10.0
        let cancelAttempts = AtomicInt(0)
        let cancellableTask = queue.enqueueRemoteTransfer(kind: .download, title: "Cancel Backoff", destination: dir) { _, _ in
            cancelAttempts.increment()
            return .failure(FileOpError(message: "Network connection was lost"))
        }
        try await waitUntil {
            queue.hasPendingAutoRetry(for: cancellableTask.id)
        }
        #expect(cancellableTask.isPendingAutoRetry == true)

        queue.cancel(cancellableTask)
        #expect(queue.hasPendingAutoRetry(for: cancellableTask.id) == false)
        #expect(cancellableTask.isPendingAutoRetry == false)
        if case .cancelled = cancellableTask.state {
            #expect(true)
        } else {
            Issue.record("Expected cancelled state after cancelling pending retry timer")
        }
        #expect(cancelAttempts.current == 1)
    }

    // MARK: - 6. Bulk Retry All Failed & TaskListWindowController Button State

    @Test("retryAllFailed requeues every retryable failed task and updates TaskListWindowController footer button")
    func retryAllFailedAndWindowButtonState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxAttempts = q.autoRetryMaxAttempts
        q.autoRetryMaxAttempts = 0
        q.clearFinished()
        q.clearFailed()
        defer {
            q.autoRetryMaxAttempts = prevMaxAttempts
            q.clearFinished()
            q.clearFailed()
        }

        let ctrl = TaskListWindowController()
        #expect(ctrl.isRetryAllFailedEnabledForTesting == false)

        let attemptsA = AtomicInt(0)
        let attemptsB = AtomicInt(0)

        let taskA = q.enqueueCustom(kind: .upload, title: "Batch Fail A", destination: dir) {
            if attemptsA.increment() == 1 {
                return .failure(FileOpError(message: "Permission denied"))
            }
            return .success(())
        }
        let taskB = q.enqueueCustom(kind: .download, title: "Batch Fail B", destination: dir) {
            if attemptsB.increment() == 1 {
                return .failure(FileOpError(message: "Permission denied"))
            }
            return .success(())
        }

        try await waitUntil {
            if case .failed = taskA.state, case .failed = taskB.state { return true }
            return false
        }
        #expect(q.retryableFailedCount == 2)
        #expect(ctrl.isRetryAllFailedEnabledForTesting == true)
        #expect(ctrl.isExportLogsEnabledForTesting == true)

        ctrl.triggerRetryAllFailedForTesting()

        try await waitUntil {
            if case .finished = taskA.state, case .finished = taskB.state { return true }
            return false
        }
        #expect(attemptsA.current == 2)
        #expect(attemptsB.current == 2)
        #expect(q.retryableFailedCount == 0)
        #expect(ctrl.isRetryAllFailedEnabledForTesting == false)
    }

    // MARK: - 7. Transfer Log Export (.log & .json)

    @Test("Exporting transfer logs produces valid .log and .json files with titles, states, timestamps, and error entries")
    func exportTransferLogsPlainTextAndJSON() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        let prevMaxAttempts = q.autoRetryMaxAttempts
        q.autoRetryMaxAttempts = 0
        q.clearFinished()
        q.clearFailed()
        defer {
            q.autoRetryMaxAttempts = prevMaxAttempts
            q.clearFinished()
            q.clearFailed()
        }

        let failedTask = q.enqueueCustom(kind: .download, title: "Diagnostic Download", destination: dir) {
            .failure(FileOpError(message: "Checksum mismatch"))
        }
        try await waitUntil {
            if case .failed = failedTask.state { return true }
            return false
        }

        let ctrl = TaskListWindowController()
        let logURL = dir.appendingPathComponent("queue.log")
        let jsonURL = dir.appendingPathComponent("queue.json")

        try ctrl.exportQueueLogs(to: logURL, format: .log)
        try ctrl.exportQueueLogs(to: jsonURL, format: .json)

        let plainText = try String(contentsOf: logURL, encoding: .utf8)
        #expect(plainText.contains("Gotoo Transfer Queue Log"))
        #expect(plainText.contains("Diagnostic Download"))
        #expect(plainText.contains("State: failed"))
        #expect(plainText.contains("Checksum mismatch"))

        let jsonData = try Data(contentsOf: jsonURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(TransferLogExportBundle.self, from: jsonData)
        #expect(bundle.taskCount >= 1)
        let exportedRecord = try #require(bundle.tasks.first { $0.id == failedTask.id })
        #expect(exportedRecord.title == "Diagnostic Download")
        #expect(exportedRecord.state == "failed")
        #expect(exportedRecord.finishedAt != nil)
        #expect(exportedRecord.errorEntries.count == 1)
        #expect(exportedRecord.errorEntries[0].message == "Checksum mismatch")
    }

    // MARK: - 8. UserSettings Auto-Retry Persistence & Sanitization

    @Test("UserSettings persists and clamps autoRetryMaxAttempts and autoRetryBaseDelaySeconds")
    func userSettingsAutoRetryCodableAndSanitization() throws {
        var settings = UserSettings()
        #expect(settings.autoRetryMaxAttempts == 3)
        #expect(settings.autoRetryBaseDelaySeconds == 2.0)

        settings.autoRetryMaxAttempts = 5
        settings.autoRetryBaseDelaySeconds = 5.0

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(settings)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(UserSettings.self, from: data)
        #expect(decoded.autoRetryMaxAttempts == 5)
        #expect(decoded.autoRetryBaseDelaySeconds == 5.0)

        var extreme = UserSettings()
        extreme.autoRetryMaxAttempts = 99
        extreme.autoRetryBaseDelaySeconds = -10.0
        let sanitized = SettingsStore.sanitizeImportedSettings(extreme)
        #expect(sanitized.autoRetryMaxAttempts == 10)
        #expect(sanitized.autoRetryBaseDelaySeconds == 0.5)
    }
}
