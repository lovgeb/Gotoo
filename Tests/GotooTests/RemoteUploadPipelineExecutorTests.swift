import Foundation
import Testing
@testable import GotooCore

private final class LockedRecorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    func append(_ value: Value) {
        lock.withLock { storage.append(value) }
    }

    var values: [Value] {
        lock.withLock { storage }
    }
}

@Suite("RemoteUploadPipelineExecutor Option Parity")
struct RemoteUploadPipelineExecutorTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeConfig(
        kind: ServerProtocolKind,
        skipRules: [TransferSkipRule] = []
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "Test \(kind.rawValue)",
            kind: kind,
            host: "127.0.0.1",
            port: kind == .sftp ? 22 : (kind == .ftp ? 21 : 443),
            username: "tester",
            basePath: "/",
            skipRuleOverrideMode: skipRules.isEmpty ? .disableAll : .customOnly,
            customSkipRules: skipRules
        )
    }

    @Test("Pre-start cancellation gate preserves caller cancellation message")
    func preStartCancellationParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)

        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Cancelled", destination: dir)
        taskItem.isCancelled = true

        let options = RemoteUploadOptions(
            cancellationMessage: "Task cancelled",
            unsupportedProtocolMessage: "Unsupported",
            checkPauseBeforeStart: true
        )
        let invoked = LockedRecorder<Bool>()
        let hooks = RemoteUploadPipelineExecutor.Hooks(
            uploadWebDAVBatch: { _, _, _, _ in
                invoked.append(true)
                return .success(())
            }
        )

        let result = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .webdav),
            targets: [RemoteUploadTarget(localURL: file, remoteTarget: "/remote/note.txt")],
            password: nil,
            tailscaleRoute: nil,
            taskItem: taskItem,
            options: options,
            hooks: hooks,
            onProgress: { _, _, _ in }
        )

        guard case .failure(let err) = result else {
            Issue.record("Expected failure when task is cancelled before start")
            return
        }
        #expect(err.message == "Task cancelled")
        #expect(invoked.values.isEmpty)
    }

    @Test("Unsupported protocols return caller-supplied error message")
    func unsupportedProtocolErrorParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-unsupported")
        defer { try? FileManager.default.removeItem(at: dir) }
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Unsupported", destination: dir)

        for kind in [ServerProtocolKind.ssh, ServerProtocolKind.smb] {
            let expected = "Custom unsupported message for \(kind.rawValue)"
            let options = RemoteUploadOptions(
                cancellationMessage: "Cancelled",
                unsupportedProtocolMessage: expected
            )
            let result = await RemoteUploadPipelineExecutor.execute(
                config: makeConfig(kind: kind),
                targets: [],
                password: nil,
                tailscaleRoute: nil,
                taskItem: taskItem,
                options: options,
                onProgress: { _, _, _ in }
            )
            guard case .failure(let err) = result else {
                Issue.record("Expected failure for unsupported protocol \(kind)")
                return
            }
            #expect(err.message == expected)
        }
    }

    @Test("WebDAV pipeline deduplicates directories, forwards pool and concurrency, and counts skipped items")
    func webDAVDeduplicationAndSkipParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-webdav")
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderA = dir.appendingPathComponent("a", isDirectory: true)
        let folderB = dir.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: folderA.appendingPathComponent("keep.txt"))
        try Data("skip".utf8).write(to: folderA.appendingPathComponent("ignore.tmp"))
        try Data("two".utf8).write(to: folderB.appendingPathComponent("keep2.txt"))

        let tempRule = TransferSkipRule(name: "Tmp", target: .filesOnly, patterns: ["*.tmp"])
        let customPool = WebDAVSessionPool()
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "WebDAV", destination: dir)

        let createdDirs = LockedRecorder<[String]>()
        let capturedConcurrency = LockedRecorder<Int>()
        let capturedPoolMatch = LockedRecorder<Bool>()
        let uploadedCount = LockedRecorder<Int>()

        let hooks = RemoteUploadPipelineExecutor.Hooks(
            createWebDAVDirectories: { dirs, concurrency, pool in
                createdDirs.append(dirs)
                capturedConcurrency.append(concurrency)
                capturedPoolMatch.append(pool === customPool)
                return .success(())
            },
            uploadWebDAVBatch: { items, concurrency, pool, onProgress in
                uploadedCount.append(items.count)
                capturedConcurrency.append(concurrency)
                capturedPoolMatch.append(pool === customPool)
                onProgress(1.0, 6, 6)
                return .success(())
            }
        )

        let options = RemoteUploadOptions(
            cancellationMessage: "Cancelled",
            unsupportedProtocolMessage: "Unsupported",
            webDAVMaxConcurrency: 2,
            webDAVSessionPool: customPool
        )

        let result = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .webdav, skipRules: [tempRule]),
            targets: [
                RemoteUploadTarget(localURL: folderA, remoteTarget: "/shared"),
                RemoteUploadTarget(localURL: folderB, remoteTarget: "/shared"),
            ],
            password: nil,
            tailscaleRoute: nil,
            taskItem: taskItem,
            options: options,
            hooks: hooks,
            onProgress: { _, _, _ in }
        )

        if case .failure(let err) = result {
            Issue.record("Unexpected WebDAV failure: \(err.message)")
        }
        #expect(taskItem.skippedItemCount == 1)
        #expect(createdDirs.values == [["/shared"]])
        #expect(uploadedCount.values == [2])
        #expect(capturedConcurrency.values == [2, 2])
        #expect(capturedPoolMatch.values == [true, true])
    }

    @Test("FTP batch failure preserves caller error separator and stagedErrorEntries toggle")
    func ftpBatchErrorAndStagedEntriesParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-ftp-err")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("report.csv")
        try Data("a,b\n1,2\n".utf8).write(to: file)

        let target = RemoteUploadTarget(localURL: file, remoteTarget: "/remote/report.csv")
        let failingHooks = RemoteUploadPipelineExecutor.Hooks(
            uploadFTPBatch: { items, _, _ in
                let failedItem = items[0]
                return FTPService.FTPBatchUploadResult(
                    completedCount: 0,
                    failures: [FTPService.FTPUploadFailure(item: failedItem, error: FileOpError(message: "550 Denied"))],
                    wasCancelled: false
                )
            }
        )

        // MainWindow parity: full-width colon + stagedErrorEntries recorded.
        let mainTask = TaskQueue.TaskItem(kind: .upload, title: "Main FTP", destination: dir)
        let mainResult = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .ftp),
            targets: [target],
            password: nil,
            tailscaleRoute: nil,
            taskItem: mainTask,
            options: RemoteUploadOptions(
                cancellationMessage: "任务已取消",
                errorSeparator: "：",
                unsupportedProtocolMessage: "Unsupported",
                recordFTPBatchErrorEntries: true
            ),
            hooks: failingHooks,
            onProgress: { _, _, _ in }
        )
        guard case .failure(let mainErr) = mainResult else {
            Issue.record("Expected MainWindow FTP failure")
            return
        }
        #expect(mainErr.message == "report.csv：550 Denied")
        #expect(mainTask.stagedErrorEntries.count == 1)
        #expect(mainTask.stagedErrorEntries.first?.itemName == "report.csv")

        // Paste parity: ASCII colon + stagedErrorEntries omitted.
        let pasteTask = TaskQueue.TaskItem(kind: .upload, title: "Paste FTP", destination: dir)
        let pasteResult = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .ftp),
            targets: [target],
            password: nil,
            tailscaleRoute: nil,
            taskItem: pasteTask,
            options: RemoteUploadOptions(
                cancellationMessage: "Task cancelled",
                errorSeparator: ": ",
                unsupportedProtocolMessage: "Unsupported",
                recordFTPBatchErrorEntries: false
            ),
            hooks: failingHooks,
            onProgress: { _, _, _ in }
        )
        guard case .failure(let pasteErr) = pasteResult else {
            Issue.record("Expected Paste FTP failure")
            return
        }
        #expect(pasteErr.message == "report.csv: 550 Denied")
        #expect(pasteTask.stagedErrorEntries.isEmpty)
    }

    @Test("FTP directory failure respects recordFTPDirectoryErrorEntries and cancellation override")
    func ftpDirectoryErrorAndCancellationParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-ftp-dir")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("img".utf8).write(to: folder.appendingPathComponent("logo.png"))

        let target = RemoteUploadTarget(localURL: folder, remoteTarget: "/remote/assets")

        // MainWindow records stagedErrorEntries on directory creation failure.
        let mainTask = TaskQueue.TaskItem(kind: .upload, title: "FTP Dir Main", destination: dir)
        let mainRes = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .ftp),
            targets: [target],
            password: nil,
            tailscaleRoute: nil,
            taskItem: mainTask,
            options: RemoteUploadOptions(
                cancellationMessage: "任务已取消",
                errorSeparator: "：",
                unsupportedProtocolMessage: "Unsupported",
                checkCancellationOnFTPDirectoryError: true,
                recordFTPDirectoryErrorEntries: true
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                createFTPDirectories: { _ in .failure(FileOpError(message: "550 Mkdir failed")) }
            ),
            onProgress: { _, _, _ in }
        )
        guard case .failure(let err) = mainRes else {
            Issue.record("Expected FTP directory creation failure")
            return
        }
        #expect(err.message == "550 Mkdir failed")
        #expect(mainTask.stagedErrorEntries.count == 1)
        #expect(mainTask.stagedErrorEntries.first?.itemName == "assets")

        // When task becomes cancelled during mkdir and checkCancellationOnFTPDirectoryError is true, cancellationMessage wins.
        let cancelTask = TaskQueue.TaskItem(kind: .upload, title: "FTP Dir Cancel", destination: dir)
        let cancelRes = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .ftp),
            targets: [target],
            password: nil,
            tailscaleRoute: nil,
            taskItem: cancelTask,
            options: RemoteUploadOptions(
                cancellationMessage: "Task cancelled",
                unsupportedProtocolMessage: "Unsupported",
                checkCancellationOnFTPDirectoryError: true,
                recordFTPDirectoryErrorEntries: false
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                createFTPDirectories: { _ in
                    cancelTask.isCancelled = true
                    return .failure(FileOpError(message: "aborted"))
                }
            ),
            onProgress: { _, _, _ in }
        )
        guard case .failure(let cancelErr) = cancelRes else {
            Issue.record("Expected cancelled failure")
            return
        }
        #expect(cancelErr.message == "Task cancelled")
        #expect(cancelTask.stagedErrorEntries.isEmpty)
    }

    @Test("FTP single-item fallback invokes uploadFTP when planning fails and allowSingleItemFTPFallback is enabled")
    func ftpSingleItemFallbackParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-ftp-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let missingFile = dir.appendingPathComponent("missing.bin")
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "FTP Fallback", destination: dir)

        let fallbackPaths = LockedRecorder<String>()
        let hooks = RemoteUploadPipelineExecutor.Hooks(
            uploadFTP: { _, remotePath, _ in
                fallbackPaths.append(remotePath)
                return .success(())
            }
        )

        let result = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .ftp),
            targets: [RemoteUploadTarget(localURL: missingFile, remoteTarget: "/remote/missing.bin")],
            password: nil,
            tailscaleRoute: nil,
            taskItem: taskItem,
            options: RemoteUploadOptions(
                cancellationMessage: "Task cancelled",
                unsupportedProtocolMessage: "Unsupported",
                allowSingleItemFTPFallback: true
            ),
            hooks: hooks,
            onProgress: { _, _, _ in }
        )

        if case .failure(let err) = result {
            Issue.record("Unexpected fallback failure: \(err.message)")
        }
        #expect(fallbackPaths.values == ["/remote/missing.bin"])
    }

    @Test("SFTP modes preserve root skip rules for MainWindow/Paste and resume bypass for Droplet")
    func sftpModeAndSkipRuleParity() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-sftp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let skippedFile = dir.appendingPathComponent("ignored.tmp")
        try Data("temp".utf8).write(to: skippedFile)
        let folder = dir.appendingPathComponent("pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: folder.appendingPathComponent("app.bin"))
        try Data("drop".utf8).write(to: folder.appendingPathComponent("cache.tmp"))

        let tempRule = TransferSkipRule(name: "Tmp", target: .filesOnly, patterns: ["*.tmp"])
        let config = makeConfig(kind: .sftp, skipRules: [tempRule])

        // 1. Paste mode (perItemPrepared, wrapItemErrors: false): root skip increments skippedItemCount without uploading.
        let pasteTask = TaskQueue.TaskItem(kind: .upload, title: "Paste SFTP Skip", destination: dir)
        let pasteUploads = LockedRecorder<String>()
        let pasteProgress = LockedRecorder<Double>()
        let pasteRes = await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: [RemoteUploadTarget(localURL: skippedFile, remoteTarget: "/remote/ignored.tmp")],
            password: nil,
            tailscaleRoute: nil,
            taskItem: pasteTask,
            options: RemoteUploadOptions(
                cancellationMessage: "Task cancelled",
                unsupportedProtocolMessage: "Unsupported",
                recordSFTPErrorEntries: false,
                sftpMode: .perItemPrepared(failOnPlanError: true, wrapItemErrors: false)
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                uploadSFTP: { _, remote, _, _, _ in
                    pasteUploads.append(remote)
                    return .success(())
                }
            ),
            onProgress: { ratio, _, _ in pasteProgress.append(ratio) }
        )
        if case .failure(let err) = pasteRes {
            Issue.record("Expected skipped root to succeed, got: \(err.message)")
        }
        #expect(pasteTask.skippedItemCount == 1)
        #expect(pasteUploads.values.isEmpty)
        #expect(pasteProgress.values == [1.0])

        // 2. MainWindow mode (perItemPrepared, wrapItemErrors: true): filteredBatch passes nil batchTaskItem to avoid double-counting skippedItemCount.
        let mainTask = TaskQueue.TaskItem(kind: .upload, title: "Main SFTP", destination: dir)
        let batchTaskWasNil = LockedRecorder<Bool>()
        let mainRes = await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: [
                RemoteUploadTarget(localURL: skippedFile, remoteTarget: "/remote/ignored.tmp"),
                RemoteUploadTarget(localURL: folder, remoteTarget: "/remote/pkg"),
            ],
            password: nil,
            tailscaleRoute: nil,
            taskItem: mainTask,
            options: RemoteUploadOptions(
                cancellationMessage: "任务已取消",
                errorSeparator: "：",
                unsupportedProtocolMessage: "Unsupported",
                recordSFTPErrorEntries: true,
                sftpMode: .perItemPrepared(failOnPlanError: false, wrapItemErrors: true)
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                uploadSFTPBatch: { _, batchTask, _, plan, _ in
                    batchTaskWasNil.append(batchTask == nil)
                    #expect(plan?.skippedCount == 1)
                    return .failure(FileOpError(message: "Permission denied"))
                }
            ),
            onProgress: { _, _, _ in }
        )
        guard case .failure(let mainErr) = mainRes else {
            Issue.record("Expected MainWindow SFTP failure")
            return
        }
        #expect(mainTask.skippedItemCount == 2)
        #expect(batchTaskWasNil.values == [true])
        #expect(mainErr.message == "pkg：Permission denied")
        #expect(mainTask.stagedErrorEntries.count == 1)
        #expect(mainTask.stagedErrorEntries.first?.itemName == "pkg")

        // 3. Droplet resume mode (batchWhenNoResume with resumeExisting == true): preserves existing bypass of root skip check and ": " formatting.
        let dropletTask = TaskQueue.TaskItem(kind: .upload, title: "Droplet SFTP Resume", destination: dir)
        let dropletResumedPaths = LockedRecorder<String>()
        let dropletRes = await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: [RemoteUploadTarget(localURL: skippedFile, remoteTarget: "/remote/ignored.tmp", resumeExisting: true)],
            password: nil,
            tailscaleRoute: nil,
            taskItem: dropletTask,
            options: RemoteUploadOptions(
                cancellationMessage: "Upload cancelled.",
                errorSeparator: ": ",
                unsupportedProtocolMessage: "Unsupported",
                recordSFTPErrorEntries: true,
                sftpMode: .batchWhenNoResume
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                uploadSFTP: { _, remote, resumeExisting, _, _ in
                    #expect(resumeExisting)
                    dropletResumedPaths.append(remote)
                    return .failure(FileOpError(message: "Broken pipe"))
                }
            ),
            onProgress: { _, _, _ in }
        )
        guard case .failure(let dropletErr) = dropletRes else {
            Issue.record("Expected Droplet SFTP resume failure")
            return
        }
        #expect(dropletResumedPaths.values == ["/remote/ignored.tmp"])
        #expect(dropletErr.message == "ignored.tmp: Broken pipe")
        #expect(dropletTask.stagedErrorEntries.count == 1)
        #expect(dropletTask.stagedErrorEntries.first?.itemName == "ignored.tmp")
    }

    @Test("SFTP batchWhenNoResume batches multiple non-resumed targets into one uploadSFTPBatch call and falls back on resume")
    func sftpBatchWhenNoResumeBatchesMultipleTargetsIntoSingleSession() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-sftp-batch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        let fileC = dir.appendingPathComponent("gamma.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)
        try Data("gamma".utf8).write(to: fileC)

        let tempRule = TransferSkipRule(name: "Tmp", target: .filesOnly, patterns: ["*.tmp"])
        let config = makeConfig(kind: .sftp, skipRules: [tempRule])
        let targets = [
            RemoteUploadTarget(localURL: fileA, remoteTarget: "/remote/alpha.txt"),
            RemoteUploadTarget(localURL: fileB, remoteTarget: "/remote/beta.txt"),
            RemoteUploadTarget(localURL: fileC, remoteTarget: "/remote/gamma.txt"),
        ]

        // 1. Non-resumed multi-target upload: invokes uploadSFTPBatch once instead of uploadSFTP per item (3 -> 1).
        let batchTask = TaskQueue.TaskItem(kind: .upload, title: "Main SFTP Batch", destination: dir)
        let batchItemCounts = LockedRecorder<Int>()
        let batchRemotePaths = LockedRecorder<[String]>()
        let batchTaskMatches = LockedRecorder<Bool>()
        let batchSkipRuleCounts = LockedRecorder<Int>()
        let singleUploadPaths = LockedRecorder<String>()

        let batchRes = await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: targets,
            password: nil,
            tailscaleRoute: nil,
            taskItem: batchTask,
            options: RemoteUploadOptions(
                cancellationMessage: "任务已取消",
                errorSeparator: "：",
                unsupportedProtocolMessage: "Unsupported",
                recordSFTPErrorEntries: true,
                sftpMode: .batchWhenNoResume
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                uploadSFTPBatch: { items, batchTaskItem, skipRules, precomputedPlan, onProgress in
                    batchItemCounts.append(items.count)
                    batchRemotePaths.append(items.map(\.remotePath))
                    batchTaskMatches.append(batchTaskItem === batchTask)
                    batchSkipRuleCounts.append(skipRules.count)
                    #expect(precomputedPlan == nil)
                    onProgress(1.0, 14, 14)
                    return .success(())
                },
                uploadSFTP: { _, remotePath, _, _, _ in
                    singleUploadPaths.append(remotePath)
                    return .success(())
                }
            ),
            onProgress: { _, _, _ in }
        )

        if case .failure(let err) = batchRes {
            Issue.record("Unexpected SFTP batch failure: \(err.message)")
        }
        #expect(batchItemCounts.values == [3])
        #expect(batchRemotePaths.values == [["/remote/alpha.txt", "/remote/beta.txt", "/remote/gamma.txt"]])
        #expect(batchTaskMatches.values == [true])
        #expect(batchSkipRuleCounts.values == [1])
        #expect(singleUploadPaths.values.isEmpty)

        // 2. Any target with resumeExisting == true falls back to per-item uploadSFTP.
        let resumeTask = TaskQueue.TaskItem(kind: .upload, title: "Main SFTP Resume", destination: dir)
        let resumeTargets = [
            RemoteUploadTarget(localURL: fileA, remoteTarget: "/remote/alpha.txt", resumeExisting: false),
            RemoteUploadTarget(localURL: fileB, remoteTarget: "/remote/beta.txt", resumeExisting: true),
            RemoteUploadTarget(localURL: fileC, remoteTarget: "/remote/gamma.txt", resumeExisting: false),
        ]
        let resumeBatchCalls = LockedRecorder<Int>()
        let resumeSingleCalls = LockedRecorder<String>()
        let resumeFlags = LockedRecorder<Bool>()

        let resumeRes = await RemoteUploadPipelineExecutor.execute(
            config: config,
            targets: resumeTargets,
            password: nil,
            tailscaleRoute: nil,
            taskItem: resumeTask,
            options: RemoteUploadOptions(
                cancellationMessage: "任务已取消",
                errorSeparator: "：",
                unsupportedProtocolMessage: "Unsupported",
                recordSFTPErrorEntries: true,
                sftpMode: .batchWhenNoResume
            ),
            hooks: RemoteUploadPipelineExecutor.Hooks(
                uploadSFTPBatch: { items, _, _, _, _ in
                    resumeBatchCalls.append(items.count)
                    return .success(())
                },
                uploadSFTP: { _, remotePath, resumeExisting, _, onProgress in
                    resumeSingleCalls.append(remotePath)
                    resumeFlags.append(resumeExisting)
                    onProgress(1.0, 5, 5)
                    return .success(())
                }
            ),
            onProgress: { _, _, _ in }
        )

        if case .failure(let err) = resumeRes {
            Issue.record("Unexpected SFTP resume fallback failure: \(err.message)")
        }
        #expect(resumeBatchCalls.values.isEmpty)
        #expect(resumeSingleCalls.values == ["/remote/alpha.txt", "/remote/beta.txt", "/remote/gamma.txt"])
        #expect(resumeFlags.values == [false, true, false])
    }

    @Test("WebDAV planning runs on BlockingIOExecutor and preserves deduplication, skip counts, and failure fallback")
    func webDAVPlanningRunsOnBlockingIOExecutorWithDedupSkipAndFallback() async throws {
        let dir = try makeTempDir(prefix: "gotoo-exec-webdav-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderA = dir.appendingPathComponent("a", isDirectory: true)
        let folderB = dir.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: folderA.appendingPathComponent("keep1.txt"))
        try Data("skip".utf8).write(to: folderA.appendingPathComponent("skip.tmp"))
        try Data("two".utf8).write(to: folderB.appendingPathComponent("keep2.txt"))
        let missingFile = dir.appendingPathComponent("missing.bin")

        let tempRule = TransferSkipRule(name: "Tmp", target: .filesOnly, patterns: ["*.tmp"])
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "WebDAV Offload", destination: dir)

        let ranOnBlockingIO = LockedRecorder<Bool>()
        let createdDirs = LockedRecorder<[String]>()
        let uploadedPaths = LockedRecorder<[String]>()

        let hooks = RemoteUploadPipelineExecutor.Hooks(
            createWebDAVDirectories: { dirs, _, _ in
                createdDirs.append(dirs)
                return .success(())
            },
            uploadWebDAVBatch: { items, _, _, onProgress in
                uploadedPaths.append(items.map(\.remotePath))
                onProgress(1.0, 6, 6)
                return .success(())
            },
            planWebDAVTarget: { localURL, remotePath, skipRules in
                ranOnBlockingIO.append(BlockingIOExecutor.isRunningOnExecutorForTesting)
                return LocalDirectoryUploadPlanner.plan(
                    localURL: localURL,
                    remoteRootPath: remotePath,
                    skipRules: skipRules
                )
            }
        )

        let result = await RemoteUploadPipelineExecutor.execute(
            config: makeConfig(kind: .webdav, skipRules: [tempRule]),
            targets: [
                RemoteUploadTarget(localURL: folderA, remoteTarget: "/shared"),
                RemoteUploadTarget(localURL: folderB, remoteTarget: "/shared"),
                RemoteUploadTarget(localURL: missingFile, remoteTarget: "/shared/missing.bin"),
            ],
            password: nil,
            tailscaleRoute: nil,
            taskItem: taskItem,
            options: RemoteUploadOptions(
                cancellationMessage: "Cancelled",
                unsupportedProtocolMessage: "Unsupported"
            ),
            hooks: hooks,
            onProgress: { _, _, _ in }
        )

        if case .failure(let err) = result {
            Issue.record("Unexpected WebDAV offload failure: \(err.message)")
        }
        let executorFlags = ranOnBlockingIO.values
        let cooperativePoolCalls = executorFlags.filter { !$0 }.count
        #expect(executorFlags.count == 3)
        #expect(executorFlags.allSatisfy { $0 })
        #expect(cooperativePoolCalls == 0)
        #expect(taskItem.skippedItemCount == 1)
        #expect(createdDirs.values == [["/shared"]])
        #expect(uploadedPaths.values == [["/shared/keep1.txt", "/shared/keep2.txt", "/shared/missing.bin"]])
    }
}
