import Foundation
import Testing
@testable import GotooCore

@Suite("FTP Batched Quotes, Chunked Transfers & Bounded Workers")
struct FTPBatchTransferTests {

    @Test("buildBatchDirectoryQuoteCommands deduplicates top-down directories, validates paths, and builds chunked -Q arguments")
    func batchDirectoryQuoteArgumentsAndChunking() throws {
        let config = ServerConnectionConfig(
            name: "FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 21,
            username: "alice",
            useTLS: true,
            allowInsecureTLS: true
        )
        let route = TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-tsnet",
            socketPath: "/tmp/ts.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 1080
        )

        let rawDirs = [
            "/",
            "/uploads/project",
            "/uploads/project/src",
            "/uploads/project/src",
            "/uploads/project/src/nested",
        ]
        let commands = try FTPService.buildBatchDirectoryQuoteCommands(remotePaths: rawDirs, allowExisting: true).get()
        #expect(
            commands == [
                "*MKD /uploads/project",
                "*MKD /uploads/project/src",
                "*MKD /uploads/project/src/nested",
            ]
        )

        let strictCommands = try FTPService.buildBatchDirectoryQuoteCommands(remotePaths: ["/uploads/a"], allowExisting: false).get()
        #expect(strictCommands == ["MKD /uploads/a"])

        let args = try FTPService.buildCurlFTPArguments(
            config: config,
            remotePath: "/",
            operation: .quote(commands),
            authConfigPath: "/tmp/shared-auth.cfg",
            tailscaleRoute: route
        ).get()
        #expect(args.contains("--ssl-reqd"))
        #expect(args.contains("--insecure"))
        #expect(args.contains("--socks5-hostname"))
        #expect(args.contains("127.0.0.1:1080"))
        #expect(args.contains("-K"))
        #expect(args.contains("/tmp/shared-auth.cfg"))
        #expect(args.filter { $0 == "-Q" }.count == 3)
        #expect(args.contains("*MKD /uploads/project"))
        #expect(args.contains("*MKD /uploads/project/src/nested"))

        // Chunking and timeout scaling
        let manyDirs = (1...120).map { "/uploads/dir_\($0)" }
        let manyCommands = try FTPService.buildBatchDirectoryQuoteCommands(remotePaths: manyDirs).get()
        let chunks = FTPService.chunkItems(manyCommands, chunkSize: FTPService.defaultQuoteChunkSize)
        #expect(chunks.count == 3)
        #expect(chunks[0].count == 50)
        #expect(chunks[1].count == 50)
        #expect(chunks[2].count == 20)
        #expect(FTPService.scaledQuoteTimeout(commandCount: 50) > 30)

        // Path traversal must be rejected
        if case .success = FTPService.buildBatchDirectoryQuoteCommands(remotePaths: ["/uploads/../escape"]) {
            Issue.record("Expected FTP path traversal in batch directories to be rejected")
        }
    }

    @Test("buildBatchUploadArguments generates chunked --next transfer blocks preserving FTPS, SOCKS5, and shared auth.cfg")
    func batchUploadArgumentsGeneration() throws {
        let explicitFTPS = ServerConnectionConfig(
            name: "FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 21,
            username: "alice",
            useTLS: true,
            allowInsecureTLS: true
        )
        let route = TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-tsnet",
            socketPath: "/tmp/ts.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 1080
        )

        let items: [(index: Int, item: FTPService.FTPUploadItem)] = [
            (0, FTPService.FTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/a.txt"), remotePath: "/pub/a.txt", byteSize: 100)),
            (1, FTPService.FTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/b.bin"), remotePath: "/pub/sub/b.bin", byteSize: 250)),
        ]
        let args = try FTPService.buildBatchUploadArguments(
            config: explicitFTPS,
            items: items,
            resume: true,
            authConfigPath: "/tmp/gotoo-ftp/auth.cfg",
            tailscaleRoute: route
        ).get()

        #expect(args.filter { $0 == "--next" }.count == 1)
        #expect(args.filter { $0 == "--url" }.count == 2)
        #expect(args.filter { $0 == "-T" }.count == 2)
        #expect(args.filter { $0 == "-K" }.count == 2)
        #expect(args.filter { $0 == "--ssl-reqd" }.count == 2)
        #expect(args.filter { $0 == "--insecure" }.count == 2)
        #expect(args.filter { $0 == "--socks5-hostname" }.count == 2)
        #expect(args.filter { $0 == "--write-out" }.count == 2)
        #expect(args.contains("ftp://ftps.example.com/pub/a.txt"))
        #expect(args.contains("ftp://ftps.example.com/pub/sub/b.bin"))
        #expect(!args.contains("--"))
        #expect(!args.contains("-u"))
        #expect(!args.contains("--user"))

        // Implicit FTPS on port 990 uses ftps:// without --ssl-reqd
        let implicitFTPS = ServerConnectionConfig(
            name: "Implicit FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 990,
            username: "alice",
            useTLS: true
        )
        let implicitArgs = try FTPService.buildBatchUploadArguments(
            config: implicitFTPS,
            items: [items[0]],
            resume: false,
            authConfigPath: "/tmp/gotoo-ftp/auth.cfg"
        ).get()
        #expect(implicitArgs.contains("ftps://ftps.example.com/pub/a.txt"))
        #expect(!implicitArgs.contains("--ssl-reqd"))
        #expect(!implicitArgs.contains("-C"))

        // Path traversal must be rejected
        let badItem = FTPService.FTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/a.txt"), remotePath: "/pub/../bad.txt", byteSize: 10)
        if case .success = FTPService.buildBatchUploadArguments(config: explicitFTPS, items: [(0, badItem)]) {
            Issue.record("Expected FTP path traversal in batch upload to be rejected")
        }
    }

    @Test("parseBatchUploadMarkerLine extracts exit code, uploaded bytes, and colons inside error messages")
    func parseBatchUploadMarkers() {
        let okLine = "\(FTPService.batchUploadMarkerPrefix)0:0:4096:"
        let okStatus = FTPService.parseBatchUploadMarkerLine(okLine)
        #expect(okStatus == FTPService.BatchUploadItemStatus(index: 0, exitCode: 0, bytesUploaded: 4096, errorMessage: ""))

        let errLine = "\(FTPService.batchUploadMarkerPrefix)7:25:0:Failed FTP upload: 550 Permission denied"
        let errStatus = FTPService.parseBatchUploadMarkerLine(errLine)
        #expect(
            errStatus
                == FTPService.BatchUploadItemStatus(
                    index: 7,
                    exitCode: 25,
                    bytesUploaded: 0,
                    errorMessage: "Failed FTP upload: 550 Permission denied"
                )
        )

        #expect(FTPService.parseBatchUploadMarkerLine("random progress line") == nil)
        #expect(FTPService.parseBatchUploadMarkerLine("\(FTPService.batchUploadMarkerPrefix)bad:0:0:") == nil)
    }

    @Test("buildBatchListArguments and parseBatchListOutput split multi-URL directory listings cleanly")
    func batchListArgumentsAndOutputParsing() throws {
        let config = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice")
        let paths = ["/tree/a", "/tree/b", "/tree/missing"]

        let args = try FTPService.buildBatchListArguments(
            config: config,
            remotePaths: paths,
            authConfigPath: "/tmp/auth.cfg"
        ).get()
        #expect(args.filter { $0 == "--next" }.count == 2)
        #expect(args.filter { $0 == "--url" }.count == 3)
        #expect(args.contains("ftp://ftp.example.com/tree/a/"))
        #expect(args.contains("ftp://ftp.example.com/tree/b/"))
        #expect(args.contains("ftp://ftp.example.com/tree/missing/"))

        let stdout = """
            drwxr-xr-x 2 alice staff 4096 Mar 15 10:30 sub
            -rw-r--r-- 1 alice staff  512 Mar 15 10:30 file1.txt
            \(FTPService.batchListMarkerPrefix)0:0:
            03-15-24  10:35AM                 1024 notes.txt
            \(FTPService.batchListMarkerPrefix)1:0:
            \(FTPService.batchListMarkerPrefix)2:9:Server denied you to change to the given directory
            """

        let parsed = FTPService.parseBatchListOutput(stdout, paths: paths, config: config)
        #expect(parsed.count == 3)

        let entriesA = try parsed[0].get()
        #expect(entriesA.count == 2)
        #expect(entriesA[0].name == "sub")
        #expect(entriesA[0].isDirectory == true)
        #expect(entriesA[1].name == "file1.txt")

        let entriesB = try parsed[1].get()
        #expect(entriesB.count == 1)
        #expect(entriesB[0].name == "notes.txt")

        if case .success = parsed[2] {
            Issue.record("Expected directory listing failure for index 2")
        }
    }

    @Test("buildBreadthFirstDeleteCommands orders all DELE before deepest-first RMD and deduplicates paths")
    func breadthFirstDeleteOrdering() {
        let files = [
            "/root/f0.txt",
            "/root/a/f1.txt",
            "/root/a/f1.txt",
            "/root/a/sub/f2.txt",
        ]
        let dirs = [
            "/",
            "/root",
            "/root/a",
            "/root/b",
            "/root/a/sub",
            "/root/a/sub",
        ]

        let commands = FTPService.buildBreadthFirstDeleteCommands(filePaths: files, directoryPaths: dirs)
        #expect(
            commands == [
                "DELE /root/f0.txt",
                "DELE /root/a/f1.txt",
                "DELE /root/a/sub/f2.txt",
                "RMD /root/a/sub",
                "RMD /root/a",
                "RMD /root/b",
                "RMD /root",
            ]
        )
    }

    @Test("BatchTransferProgressAggregator emits monotonic byte progress across concurrent workers")
    func batchProgressAggregatorMonotonicity() {
        final class SamplesBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(ratio: Double, done: Int64, total: Int64)] = []
            func append(_ item: (ratio: Double, done: Int64, total: Int64)) {
                lock.withLock { items.append(item) }
            }
            func snapshot() -> [(ratio: Double, done: Int64, total: Int64)] {
                lock.withLock { items }
            }
        }
        let samplesBox = SamplesBox()
        let aggregator = BatchTransferProgressAggregator(itemSizes: [100, 200, 300]) { ratio, done, total in
            samplesBox.append((ratio, done, total))
        }

        aggregator.update(index: 1, bytesSent: 50, expectedBytes: 200)
        aggregator.update(index: 0, bytesSent: 100, expectedBytes: 100)
        aggregator.markCompleted(index: 0)
        // Regressing update for index 1 must not reduce aggregate progress
        aggregator.update(index: 1, bytesSent: 20, expectedBytes: 200)
        aggregator.markCompleted(index: 1)
        aggregator.markCompleted(index: 2)
        aggregator.finishAll()

        let snapshot = samplesBox.snapshot()
        #expect(!snapshot.isEmpty)
        for i in 1..<snapshot.count {
            #expect(snapshot[i].done >= snapshot[i - 1].done)
            #expect(snapshot[i].ratio >= snapshot[i - 1].ratio)
        }
        #expect(snapshot.last?.done == 600)
        #expect(snapshot.last?.total == 600)
        #expect(snapshot.last?.ratio == 1.0)
    }

    @Test("BatchTransferProgressAggregator tracks zero-byte completion idempotently")
    func batchProgressAggregatorZeroByteIdempotency() {
        final class SamplesBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(ratio: Double, done: Int64, total: Int64)] = []
            func append(_ item: (ratio: Double, done: Int64, total: Int64)) {
                lock.withLock { items.append(item) }
            }
            func snapshot() -> [(ratio: Double, done: Int64, total: Int64)] {
                lock.withLock { items }
            }
        }
        let samplesBox = SamplesBox()
        let aggregator = BatchTransferProgressAggregator(itemSizes: [0, 0, 0]) { ratio, done, total in
            samplesBox.append((ratio, done, total))
        }

        aggregator.markCompleted(index: 0)
        aggregator.markCompleted(index: 0)
        aggregator.markCompleted(index: 0)
        let afterDuplicates = samplesBox.snapshot()
        #expect(afterDuplicates.count == 1)
        #expect(abs((afterDuplicates.last?.ratio ?? 0) - (1.0 / 3.0)) < 0.0001)
        #expect(afterDuplicates.last?.done == 0)
        #expect(afterDuplicates.last?.total == 0)

        aggregator.markCompleted(index: 1)
        aggregator.markCompleted(index: 1)
        let afterSecond = samplesBox.snapshot()
        #expect(afterSecond.count == 2)
        #expect(abs((afterSecond.last?.ratio ?? 0) - (2.0 / 3.0)) < 0.0001)

        aggregator.markCompleted(index: 2)
        let afterThird = samplesBox.snapshot()
        #expect(afterThird.count == 3)
        #expect(afterThird.last?.ratio == 0.99)

        aggregator.finishAll()
        let finalSnapshot = samplesBox.snapshot()
        #expect(finalSnapshot.count == 4)
        #expect(finalSnapshot.last?.ratio == 1.0)
        #expect(finalSnapshot.last?.done == 0)
        #expect(finalSnapshot.last?.total == 0)
    }

    @Test("ActiveTransferRegistry with retainOnPause false drops handles on pause and preserves hook order")
    func activeTransferRegistryDropOnPausePolicy() {
        final class EventLog: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [String] = []
            func record(_ event: String) {
                lock.withLock { events.append(event) }
            }
            func snapshot() -> [String] {
                lock.withLock { events }
            }
        }

        let log = EventLog()
        let registry = ActiveTransferRegistry<Int, String>(
            retainOnPause: false,
            onCancel: { log.record("cancel:\($0)") },
            onPause: { log.record("pause:\($0)") }
        )

        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "FTP Batch", destination: URL(fileURLWithPath: "/tmp"))
        taskItem.cancelHook = { log.record("prevCancel") }
        taskItem.pauseHook = { log.record("prevPause") }
        taskItem.resumeHook = { log.record("prevResume") }
        registry.bind(to: taskItem)

        registry.register("p1", key: 1)
        registry.register("p2", key: 2)
        registry.unregister(key: 2)

        // Pause terminates active handle p1 and drops it; registry runs before previous hook
        taskItem.pauseHook?()
        #expect(log.snapshot() == ["pause:p1", "prevPause"])

        // Registering while paused triggers onPause immediately without retaining
        registry.register("p3", key: 3)
        #expect(log.snapshot() == ["pause:p1", "prevPause", "pause:p3"])

        // Resume clears paused state and chains to previous hook
        taskItem.resumeHook?()
        #expect(log.snapshot() == ["pause:p1", "prevPause", "pause:p3", "prevResume"])

        // New handle after resume is stored normally and cancelled on cancelHook
        registry.register("p4", key: 4)
        taskItem.cancelHook?()
        #expect(log.snapshot() == ["pause:p1", "prevPause", "pause:p3", "prevResume", "cancel:p4", "prevCancel"])

        // Once cancelled, pause/resume are no-ops and new registrations cancel immediately
        registry.pauseAll()
        registry.resumeAll()
        registry.register("p5", key: 5)
        #expect(log.snapshot() == ["pause:p1", "prevPause", "pause:p3", "prevResume", "cancel:p4", "prevCancel", "cancel:p5"])
    }

    @Test("ActiveTransferRegistry with retainOnPause true suspends, retains, and resumes active handles")
    func activeTransferRegistryRetainOnPausePolicy() {
        final class EventLog: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [String] = []
            func record(_ event: String) {
                lock.withLock { events.append(event) }
            }
            func snapshot() -> [String] {
                lock.withLock { events }
            }
        }

        let log = EventLog()
        let registry = ActiveTransferRegistry<Int, String>(
            retainOnPause: true,
            onCancel: { log.record("cancel:\($0)") },
            onPause: { log.record("pause:\($0)") },
            onResume: { log.record("resume:\($0)") }
        )

        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "WebDAV Batch", destination: URL(fileURLWithPath: "/tmp"))
        taskItem.cancelHook = { log.record("prevCancel") }
        taskItem.pauseHook = { log.record("prevPause") }
        taskItem.resumeHook = { log.record("prevResume") }
        registry.bind(to: taskItem)

        registry.register("t1", key: 1)

        // Pause suspends t1 and retains it; registry action runs before previous hook
        taskItem.pauseHook?()
        #expect(log.snapshot() == ["pause:t1", "prevPause"])

        // Registering while paused suspends t2 immediately and retains it for resume
        registry.register("t2", key: 2)
        #expect(log.snapshot() == ["pause:t1", "prevPause", "pause:t2"])

        // Resume resumes both retained handles before running previous hook
        let beforeResumeCount = log.snapshot().count
        taskItem.resumeHook?()
        let resumeEvents = Array(log.snapshot().dropFirst(beforeResumeCount))
        #expect(resumeEvents.count == 3)
        #expect(Set(resumeEvents.prefix(2)) == Set(["resume:t1", "resume:t2"]))
        #expect(resumeEvents.last == "prevResume")

        // Unregistering t1 leaves only t2 to cancel
        registry.unregister(key: 1)
        let beforeCancelCount = log.snapshot().count
        taskItem.cancelHook?()
        #expect(Array(log.snapshot().dropFirst(beforeCancelCount)) == ["cancel:t2", "prevCancel"])

        // Once cancelled, pause/resume are no-ops and new registrations cancel immediately
        let afterCancelCount = log.snapshot().count
        registry.pauseAll()
        registry.resumeAll()
        #expect(log.snapshot().count == afterCancelCount)

        registry.register("t3", key: 3)
        #expect(log.snapshot().last == "cancel:t3")
    }

    @Test("isFTPConnectionLimitError identifies server concurrency limit rejections without false positives")
    func connectionLimitErrorDetection() {
        #expect(FTPService.isFTPConnectionLimitError("421 Too many connections (3) from this IP"))
        #expect(FTPService.isFTPConnectionLimitError("530 Sorry, the maximum number of clients (2) are already connected"))
        #expect(!FTPService.isFTPConnectionLimitError("Failed FTP upload: 550 Permission denied"))
    }

    @Test("Regression guard: MainWindowController and FTPService use batched paths instead of sequential per-item spawning")
    func regressionGuardNoSequentialPerItemSpawning() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let mwcURL = repoRoot.appendingPathComponent("Sources/GotooCore/MainWindowController.swift")
        let mwcSource = try String(contentsOf: mwcURL, encoding: .utf8)
        #expect(mwcSource.contains("NetworkService.createFTPDirectoriesBatch("))
        #expect(mwcSource.contains("NetworkService.uploadFTPBatch("))
        #expect(mwcSource.contains("NetworkService.deleteFTPBatch("))
        #expect(!mwcSource.contains("for remoteDir in plan.directories"))
        #expect(!mwcSource.contains("for file in plan.files"))

        let ftpURL = repoRoot.appendingPathComponent("Sources/GotooCore/Services/FTPService.swift")
        let ftpSource = try String(contentsOf: ftpURL, encoding: .utf8)
        #expect(ftpSource.contains("deleteFTPBatch("))
        #expect(ftpSource.contains("renameFTPBatch("))
        #expect(ftpSource.contains("runParallelBatchLists("))
        #expect(!ftpSource.contains("func walk(_ dirPath: String)"))
    }

    @Test("buildBatchRenameQuoteCommands validates paths and formats RNFR/RNTO and *RNFR/*RNTO commands")
    func batchRenameQuoteCommandsValidationAndFormatting() throws {
        let pairs = [
            FTPService.FTPRenamePair(fromPath: "/pub//a.txt", toPath: "/pub/a2.txt"),
            FTPService.FTPRenamePair(fromPath: "pub/b.txt", toPath: "/pub/b2.txt"),
        ]

        let strictCommands = try FTPService.buildBatchRenameQuoteCommands(pairs: pairs, ignoreErrors: false).get()
        #expect(
            strictCommands == [
                "RNFR /pub/a.txt",
                "RNTO /pub/a2.txt",
                "RNFR /pub/b.txt",
                "RNTO /pub/b2.txt",
            ]
        )

        let rollbackCommands = try FTPService.buildBatchRenameQuoteCommands(pairs: pairs, ignoreErrors: true).get()
        #expect(
            rollbackCommands == [
                "*RNFR /pub/a.txt",
                "*RNTO /pub/a2.txt",
                "*RNFR /pub/b.txt",
                "*RNTO /pub/b2.txt",
            ]
        )

        let traversalPairs = [FTPService.FTPRenamePair(fromPath: "/pub/../escape.txt", toPath: "/pub/ok.txt")]
        if case .success = FTPService.buildBatchRenameQuoteCommands(pairs: traversalPairs) {
            Issue.record("Expected FTP path traversal in batch rename to be rejected")
        }
    }

    @Test("renameFTPBatch invokes one curl quote session per 25 rename pairs and reuses one auth config file per batch")
    func batchRenameChunkingAuthReuseFailureAndRollback() {
        final class SessionRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var sessions: [(commands: [String], authPath: String?, authExists: Bool, timeout: TimeInterval)] = []

            func record(commands: [String], authPath: String?, authExists: Bool, timeout: TimeInterval) {
                lock.withLock {
                    sessions.append((commands, authPath, authExists, timeout))
                }
            }

            var snapshot: [(commands: [String], authPath: String?, authExists: Bool, timeout: TimeInterval)] {
                lock.withLock { sessions }
            }
        }

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Int] = []

            func append(_ value: Int) {
                lock.withLock { values.append(value) }
            }

            var snapshot: [Int] {
                lock.withLock { values }
            }
        }

        let config = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice")
        let pairs = (0..<60).map { idx in
            FTPService.FTPRenamePair(fromPath: "/photos/img_\(idx).jpg", toPath: "/photos/trip_\(idx).jpg")
        }

        let recorder = SessionRecorder()
        let progress = ProgressRecorder()
        let result = FTPService.renameFTPBatchWithExecutor(
            config: config,
            pairs: pairs,
            password: "secret",
            ignoreErrors: false,
            onChunkCompleted: { completed in
                progress.append(completed)
            },
            quoteChunkExecutor: { commands, authPath, timeout in
                let exists = authPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                recorder.record(commands: commands, authPath: authPath, authExists: exists, timeout: timeout)
                return .success("")
            }
        )

        #expect(result.error == nil)
        #expect(!result.wasCancelled)
        #expect(result.completedPairCount == 60)
        #expect(result.attemptedPairCount == 60)
        #expect(progress.snapshot == [25, 50, 60])

        let sessions = recorder.snapshot
        #expect(sessions.count == 3)
        #expect(sessions[0].commands.count == 50)
        #expect(sessions[1].commands.count == 50)
        #expect(sessions[2].commands.count == 20)
        #expect(sessions.allSatisfy { $0.commands.count <= FTPService.defaultQuoteChunkSize })
        #expect(sessions.allSatisfy(\.authExists))

        let uniqueAuthPaths = Set(sessions.compactMap(\.authPath))
        #expect(uniqueAuthPaths.count == 1)
        if let authPath = uniqueAuthPaths.first {
            // Auth config file must be cleaned up after batch completion.
            #expect(!FileManager.default.fileExists(atPath: authPath))
        }

        // Mid-batch failure on chunk 1 stops before chunk 2 and reports completed + attempted counts
        let failureRecorder = SessionRecorder()
        let failResult = FTPService.renameFTPBatchWithExecutor(
            config: config,
            pairs: pairs,
            password: "secret",
            ignoreErrors: false,
            quoteChunkExecutor: { commands, authPath, timeout in
                failureRecorder.record(commands: commands, authPath: authPath, authExists: true, timeout: timeout)
                if failureRecorder.snapshot.count == 2 {
                    return .failure(FileOpError(message: "FTP 550"))
                }
                return .success("")
            }
        )
        #expect(failResult.error?.message == "FTP 550")
        #expect(failResult.completedPairCount == 25)
        #expect(failResult.attemptedPairCount == 50)
        #expect(failureRecorder.snapshot.count == 2)

        // Rollback mode (ignoreErrors: true) emits *RNFR/*RNTO and executes all chunks best-effort
        let rollbackRecorder = SessionRecorder()
        let rollbackResult = FTPService.renameFTPBatchWithExecutor(
            config: config,
            pairs: Array(pairs.prefix(30)),
            password: "secret",
            ignoreErrors: true,
            quoteChunkExecutor: { commands, authPath, timeout in
                rollbackRecorder.record(commands: commands, authPath: authPath, authExists: true, timeout: timeout)
                return .success("")
            }
        )
        #expect(rollbackResult.error == nil)
        #expect(rollbackResult.completedPairCount == 30)
        #expect(rollbackRecorder.snapshot.count == 2)
        let allStarred = rollbackRecorder.snapshot.flatMap(\.commands).allSatisfy { $0.hasPrefix("*RNFR ") || $0.hasPrefix("*RNTO ") }
        #expect(allStarred)
    }
}
