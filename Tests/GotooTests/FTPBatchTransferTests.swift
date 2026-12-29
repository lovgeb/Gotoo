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
        #expect(ftpSource.contains("buildBatchDownloadArguments("))
        #expect(ftpSource.contains("downloadFTPDirectoryBatched("))
        #expect(!ftpSource.contains("func walk(_ dirPath: String)"))
    }

    @Test("Regression guard: FTPService shares one runBatchCurlChunk subprocess and polling loop for batch uploads and downloads")
    func regressionGuardSharedBatchCurlChunkRunner() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let ftpURL = repoRoot.appendingPathComponent("Sources/GotooCore/Services/FTPService.swift")
        let ftpSource = try String(contentsOf: ftpURL, encoding: .utf8)

        #expect(ftpSource.contains("private static func runBatchCurlChunk("))
        let runnerCallCount = ftpSource.components(separatedBy: "runBatchCurlChunk(").count - 1
        // One declaration plus two call sites (runCurlBatchUploadChunk and runCurlBatchDownloadChunk)
        #expect(runnerCallCount == 3)

        let darwinReadCount = ftpSource.components(separatedBy: "Darwin.read(").count - 1
        #expect(darwinReadCount == 2)

        let pollingLoopCount = ftpSource.components(separatedBy: "while finishSem.wait(timeout:").count - 1
        #expect(pollingLoopCount == 1)
    }

    @Test("buildBatchDownloadArguments generates chunked --next blocks for plain FTP, explicit/implicit FTPS, SOCKS5, resume, and bandwidth limit")
    func batchDownloadArgumentsGeneration() throws {
        let plainFTP = ServerConnectionConfig(
            name: "Plain FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "bob",
            useTLS: false
        )
        let explicitFTPS = ServerConnectionConfig(
            name: "FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 21,
            username: "alice",
            useTLS: true,
            allowInsecureTLS: true
        )
        let implicitFTPS = ServerConnectionConfig(
            name: "Implicit FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 990,
            username: "alice",
            useTLS: true
        )
        let route = TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-tsnet",
            socketPath: "/tmp/ts.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 1080
        )

        let items: [(index: Int, item: FTPService.FTPDownloadItem)] = [
            (0, FTPService.FTPDownloadItem(remotePath: "/pub/a.txt", localURL: URL(fileURLWithPath: "/tmp/dl/a.txt"), byteSize: 120)),
            (
                1,
                FTPService.FTPDownloadItem(
                    remotePath: "/pub/sub/b.bin",
                    localURL: URL(fileURLWithPath: "/tmp/dl/sub/b.bin"),
                    byteSize: 480,
                    resumeExisting: true
                )
            ),
        ]

        // Plain FTP without TLS, without global resume (only item 1 has resumeExisting)
        let plainArgs = try FTPService.buildBatchDownloadArguments(
            config: plainFTP,
            items: items,
            resume: false,
            authConfigPath: "/tmp/gotoo-ftp/auth.cfg",
            bandwidthLimitKBps: 512
        ).get()
        #expect(plainArgs.filter { $0 == "--next" }.count == 1)
        #expect(plainArgs.filter { $0 == "-o" }.count == 2)
        #expect(plainArgs.filter { $0 == "-C" }.count == 1)
        #expect(plainArgs.filter { $0 == "--limit-rate" }.count == 2)
        #expect(plainArgs.contains("512K"))
        #expect(plainArgs.contains("ftp://ftp.example.com/pub/a.txt"))
        #expect(plainArgs.contains("ftp://ftp.example.com/pub/sub/b.bin"))
        #expect(!plainArgs.contains("--ssl-reqd"))
        #expect(!plainArgs.contains("--insecure"))
        #expect(!plainArgs.contains("-u"))
        #expect(!plainArgs.contains("--user"))

        // Explicit FTPS + insecure + Tailscale SOCKS5 + resume
        let explicitArgs = try FTPService.buildBatchDownloadArguments(
            config: explicitFTPS,
            items: items,
            resume: true,
            authConfigPath: "/tmp/gotoo-ftp/auth.cfg",
            tailscaleRoute: route
        ).get()
        #expect(explicitArgs.filter { $0 == "--next" }.count == 1)
        #expect(explicitArgs.filter { $0 == "--url" }.count == 2)
        #expect(explicitArgs.filter { $0 == "-o" }.count == 2)
        #expect(explicitArgs.filter { $0 == "-C" }.count == 2)
        #expect(explicitArgs.filter { $0 == "-K" }.count == 2)
        #expect(explicitArgs.filter { $0 == "--ssl-reqd" }.count == 2)
        #expect(explicitArgs.filter { $0 == "--insecure" }.count == 2)
        #expect(explicitArgs.filter { $0 == "--socks5-hostname" }.count == 2)
        #expect(explicitArgs.contains("127.0.0.1:1080"))
        #expect(explicitArgs.filter { $0 == "--write-out" }.count == 2)
        #expect(explicitArgs.contains("/tmp/dl/a.txt"))
        #expect(explicitArgs.contains("/tmp/dl/sub/b.bin"))
        #expect(!explicitArgs.contains("--"))

        // Implicit FTPS on port 990 uses ftps:// without --ssl-reqd
        let implicitArgs = try FTPService.buildBatchDownloadArguments(
            config: implicitFTPS,
            items: [items[0]],
            resume: false,
            authConfigPath: "/tmp/gotoo-ftp/auth.cfg"
        ).get()
        #expect(implicitArgs.contains("ftps://ftps.example.com/pub/a.txt"))
        #expect(!implicitArgs.contains("--ssl-reqd"))
        #expect(!implicitArgs.contains("-C"))

        // Path traversal must be rejected
        let badItem = FTPService.FTPDownloadItem(
            remotePath: "/pub/../escape.txt",
            localURL: URL(fileURLWithPath: "/tmp/dl/escape.txt"),
            byteSize: 10
        )
        if case .success = FTPService.buildBatchDownloadArguments(config: explicitFTPS, items: [(0, badItem)]) {
            Issue.record("Expected FTP path traversal in batch download to be rejected")
        }
    }

    @Test("parseBatchDownloadMarkerLine extracts exit code, downloaded bytes, and colons inside error messages")
    func parseBatchDownloadMarkers() {
        let okLine = "\(FTPService.batchDownloadMarkerPrefix)0:0:8192:"
        let okStatus = FTPService.parseBatchDownloadMarkerLine(okLine)
        #expect(okStatus == FTPService.BatchDownloadItemStatus(index: 0, exitCode: 0, bytesDownloaded: 8192, errorMessage: ""))

        let floatBytesLine = "\(FTPService.batchDownloadMarkerPrefix)2:0:1024.0:"
        let floatStatus = FTPService.parseBatchDownloadMarkerLine(floatBytesLine)
        #expect(floatStatus == FTPService.BatchDownloadItemStatus(index: 2, exitCode: 0, bytesDownloaded: 1024, errorMessage: ""))

        let errLine = "\(FTPService.batchDownloadMarkerPrefix)5:19:0:RETR response: 550 Failed to open file"
        let errStatus = FTPService.parseBatchDownloadMarkerLine(errLine)
        #expect(
            errStatus
                == FTPService.BatchDownloadItemStatus(
                    index: 5,
                    exitCode: 19,
                    bytesDownloaded: 0,
                    errorMessage: "RETR response: 550 Failed to open file"
                )
        )

        #expect(FTPService.parseBatchDownloadMarkerLine("random stderr line") == nil)
        #expect(FTPService.parseBatchDownloadMarkerLine("\(FTPService.batchDownloadMarkerPrefix)bad:0:0:") == nil)
    }

    @Test("downloadFTPDirectoryBatched discovers multi-level trees in batches, creates empty dirs, skips symlinks/cycles, and quarantines files")
    func batchedDirectoryDiscoveryAndQuarantine() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-batch-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = ServerConnectionConfig(
            name: "Batch FTP",
            kind: .ftp,
            host: "batch.example.internal",
            port: 21,
            username: "ftpuser",
            useTLS: false
        )

        func entry(_ path: String, name: String, isDir: Bool, isSymlink: Bool = false, size: Int64 = 16) throws -> FileEntry {
            let url = try #require(FTPService.buildFTPURL(config: config, remotePath: path, ensureTrailingSlash: isDir))
            return FileEntry(url: url, name: name, isDirectory: isDir, isSymlink: isSymlink, fileSize: size, isRemote: true)
        }

        let unsafeURL = try #require(URL(string: "ftp://batch.example.internal/root/escape.txt"))
        let listings: [String: [FileEntry]] = [
            "/root": [
                try entry("/root/d1", name: "d1", isDir: true),
                try entry("/root/d2", name: "d2", isDir: true),
                try entry("/root/empty", name: "empty", isDir: true),
                try entry("/root/linkdir", name: "linkdir", isDir: true, isSymlink: true),
                FileEntry(url: unsafeURL, name: "../escape.txt", isDirectory: false, fileSize: 8, isRemote: true),
                try entry("/root/top.txt", name: "top.txt", isDir: false, size: 10),
            ],
            "/root/d1": [
                try entry("/root/d1/a.txt", name: "a.txt", isDir: false, size: 20),
                try entry("/root/d1/sub", name: "sub", isDir: true),
            ],
            "/root/d2": [
                try entry("/root/d2/b.txt", name: "b.txt", isDir: false, size: 30),
                try entry("/root", name: "cycle", isDir: true),
            ],
            "/root/empty": [],
            "/root/d1/sub": [
                try entry("/root/d1/sub/deep.txt", name: "deep.txt", isDir: false, size: 40)
            ],
        ]

        final class DiscoveryRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var listBatchesCalls: [[[String]]] = []
            var downloadChunkCalls: [[String]] = []
            func recordList(_ chunks: [[String]]) {
                lock.withLock { listBatchesCalls.append(chunks) }
            }
            func recordDownload(_ paths: [String]) {
                lock.withLock { downloadChunkCalls.append(paths) }
            }
        }

        let recorder = DiscoveryRecorder()
        let destDir = tempRoot.appendingPathComponent("root", isDirectory: true)
        let res = await FTPService.downloadFTPDirectoryBatched(
            config: config,
            remotePath: "/root",
            to: destDir,
            maxConcurrency: 2,
            listBatchSize: 2,
            transferBatchSize: 2,
            listBatches: { chunks, _ in
                recorder.recordList(chunks)
                return chunks.map { chunk in
                    chunk.map { dir in .success(listings[dir] ?? []) }
                }
            },
            downloadChunk: { items, _, _ in
                recorder.recordDownload(items.map(\.item.remotePath))
                var completed: [Int] = []
                for entry in items {
                    do {
                        try FileManager.default.createDirectory(
                            at: entry.item.localURL.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        try Data("payload:\(entry.item.remotePath)".utf8).write(to: entry.item.localURL)
                        completed.append(entry.index)
                    } catch {
                        return FTPService.BatchDownloadChunkOutcome(
                            completedIndices: completed,
                            firstError: FileOpError(message: error.localizedDescription)
                        )
                    }
                }
                return FTPService.BatchDownloadChunkOutcome(completedIndices: completed)
            }
        )

        if case .failure(let err) = res {
            Issue.record("Expected batched FTP directory download to succeed, got: \(err.message)")
        }

        // Level 0: [/root], Level 1: [[/root/d1, /root/d2], [/root/empty]], Level 2: [[/root/d1/sub]]
        #expect(recorder.listBatchesCalls.count == 3)
        #expect(recorder.listBatchesCalls[0] == [["/root"]])
        #expect(recorder.listBatchesCalls[1] == [["/root/d1", "/root/d2"], ["/root/empty"]])
        #expect(recorder.listBatchesCalls[2] == [["/root/d1/sub"]])
        #expect(recorder.downloadChunkCalls.count == 2)

        let expectedFiles = [
            destDir.appendingPathComponent("top.txt"),
            destDir.appendingPathComponent("d1/a.txt"),
            destDir.appendingPathComponent("d2/b.txt"),
            destDir.appendingPathComponent("d1/sub/deep.txt"),
        ]
        for fileURL in expectedFiles {
            #expect(FileManager.default.fileExists(atPath: fileURL.path))
            #expect(FileQuarantine.hasQuarantineAttribute(at: fileURL))
        }
        var isEmptyDir: ObjCBool = false
        let emptyExists = FileManager.default.fileExists(atPath: destDir.appendingPathComponent("empty").path, isDirectory: &isEmptyDir)
        #expect(emptyExists && isEmptyDir.boolValue)
        #expect(!FileManager.default.fileExists(atPath: destDir.appendingPathComponent("linkdir").path))
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("escape.txt").path))
    }

    @Test("downloadFTPDirectoryBatched handles pause/resume with -C - and cancellation cleanly")
    func batchedDownloadPauseResumeAndCancel() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-batch-pause-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = ServerConnectionConfig(
            name: "Pause FTP",
            kind: .ftp,
            host: "pause.example.internal",
            port: 21,
            username: "ftpuser",
            useTLS: false
        )

        let f1URL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/dir/f1.txt"))
        let f2URL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/dir/f2.txt"))
        let rootEntries = [
            FileEntry(url: f1URL, name: "f1.txt", isDirectory: false, fileSize: 10, isRemote: true),
            FileEntry(url: f2URL, name: "f2.txt", isDirectory: false, fileSize: 10, isRemote: true),
        ]

        final class PauseTestState: @unchecked Sendable {
            private let lock = NSLock()
            var paused = false
            var cancelled = false
            var attempts: [(paths: [String], resume: Bool)] = []
            func recordAttempt(paths: [String], resume: Bool) -> Int {
                lock.withLock {
                    attempts.append((paths, resume))
                    return attempts.count
                }
            }
            func setPaused(_ value: Bool) {
                lock.withLock { paused = value }
            }
            func isPaused() -> Bool {
                lock.withLock { paused }
            }
            func setCancelled(_ value: Bool) {
                lock.withLock { cancelled = value }
            }
            func isCancelled() -> Bool {
                lock.withLock { cancelled }
            }
        }

        let pauseState = PauseTestState()
        let destDir = tempRoot.appendingPathComponent("resumed", isDirectory: true)
        let res = await FTPService.downloadFTPDirectoryBatched(
            config: config,
            remotePath: "/dir",
            to: destDir,
            maxConcurrency: 1,
            listBatchSize: 16,
            transferBatchSize: 16,
            isCancelled: { pauseState.isCancelled() },
            isPaused: { pauseState.isPaused() },
            waitIfPaused: {
                pauseState.setPaused(false)
                return !pauseState.isCancelled()
            },
            listBatches: { chunks, _ in
                chunks.map { chunk in chunk.map { _ in .success(rootEntries) } }
            },
            downloadChunk: { items, resume, _ in
                let attempt = pauseState.recordAttempt(paths: items.map(\.item.remotePath), resume: resume)
                if attempt == 1 {
                    // Complete first file, then pause before second file
                    let first = items[0]
                    try? Data("f1".utf8).write(to: first.item.localURL)
                    pauseState.setPaused(true)
                    return FTPService.BatchDownloadChunkOutcome(wasPaused: true, completedIndices: [first.index])
                }
                var completed: [Int] = []
                for entry in items {
                    try? Data("done:\(entry.item.remotePath)".utf8).write(to: entry.item.localURL)
                    completed.append(entry.index)
                }
                return FTPService.BatchDownloadChunkOutcome(completedIndices: completed)
            }
        )

        if case .failure(let err) = res {
            Issue.record("Expected paused-and-resumed download to succeed, got: \(err.message)")
        }
        #expect(pauseState.attempts.count == 2)
        #expect(pauseState.attempts[0].paths == ["/dir/f1.txt", "/dir/f2.txt"])
        #expect(pauseState.attempts[0].resume == false)
        // Only incomplete file f2.txt is retried with resume == true
        #expect(pauseState.attempts[1].paths == ["/dir/f2.txt"])
        #expect(pauseState.attempts[1].resume == true)
        #expect(FileQuarantine.hasQuarantineAttribute(at: destDir.appendingPathComponent("f1.txt")))
        #expect(FileQuarantine.hasQuarantineAttribute(at: destDir.appendingPathComponent("f2.txt")))

        // Cancellation returns ftp.error.directoryDownloadCancelled
        let cancelState = PauseTestState()
        cancelState.setCancelled(true)
        let cancelDir = tempRoot.appendingPathComponent("cancelled", isDirectory: true)
        let cancelRes = await FTPService.downloadFTPDirectoryBatched(
            config: config,
            remotePath: "/dir",
            to: cancelDir,
            isCancelled: { cancelState.isCancelled() },
            listBatches: { chunks, _ in chunks.map { chunk in chunk.map { _ in .success(rootEntries) } } },
            downloadChunk: { _, _, _ in FTPService.BatchDownloadChunkOutcome() }
        )
        let expectedCancelMsg = GotooL10n.text("ftp.error.directoryDownloadCancelled", defaultValue: "FTP folder download cancelled")
        switch cancelRes {
        case .success:
            Issue.record("Expected cancelled batched download to fail")
        case .failure(let err):
            #expect(err.message == expectedCancelMsg)
        }
    }

    @Test("downloadFTPDirectoryBatched drops to concurrency 1 and retries rejected items on FTP 421 connection limit")
    func batchedDownloadConnectionLimitFallback() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-batch-421-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = ServerConnectionConfig(
            name: "Limit FTP",
            kind: .ftp,
            host: "limit.example.internal",
            port: 21,
            username: "ftpuser",
            useTLS: false
        )

        let entries: [FileEntry] = try (0..<6).map { idx in
            let url = try #require(FTPService.buildFTPURL(config: config, remotePath: "/dir/f\(idx).txt"))
            return FileEntry(url: url, name: "f\(idx).txt", isDirectory: false, fileSize: 10, isRemote: true)
        }

        final class FallbackState: @unchecked Sendable {
            private let lock = NSLock()
            var injected421 = false
            var activeWorkers = 0
            var maxObservedAfterFallback = 0
            var downloadCounts: [String: Int] = [:]

            func beginWorker() -> Bool {
                lock.withLock {
                    activeWorkers += 1
                    if injected421 && activeWorkers > maxObservedAfterFallback {
                        maxObservedAfterFallback = activeWorkers
                    }
                    if !injected421 && activeWorkers > 1 {
                        injected421 = true
                        return true
                    }
                    return false
                }
            }

            func endWorker() {
                lock.withLock { activeWorkers = max(0, activeWorkers - 1) }
            }

            func recordDownloaded(_ path: String) {
                lock.withLock { downloadCounts[path, default: 0] += 1 }
            }

            func snapshot() -> (injected: Bool, maxAfter: Int, counts: [String: Int]) {
                lock.withLock { (injected421, maxObservedAfterFallback, downloadCounts) }
            }
        }

        let state = FallbackState()
        let destDir = tempRoot.appendingPathComponent("fallback", isDirectory: true)
        let res = await FTPService.downloadFTPDirectoryBatched(
            config: config,
            remotePath: "/dir",
            to: destDir,
            maxConcurrency: 3,
            listBatchSize: 16,
            transferBatchSize: 2,
            listBatches: { chunks, _ in chunks.map { chunk in chunk.map { _ in .success(entries) } } },
            downloadChunk: { items, _, _ in
                let shouldReject = state.beginWorker()
                defer { state.endWorker() }
                Thread.sleep(forTimeInterval: 0.03)
                if shouldReject {
                    return FTPService.BatchDownloadChunkOutcome(
                        connectionLimitItems: items,
                        connectionLimitError: FileOpError(message: "421 Too many connections (1) from this IP")
                    )
                }
                var completed: [Int] = []
                for entry in items {
                    try? Data("ok:\(entry.item.remotePath)".utf8).write(to: entry.item.localURL)
                    state.recordDownloaded(entry.item.remotePath)
                    completed.append(entry.index)
                }
                return FTPService.BatchDownloadChunkOutcome(completedIndices: completed)
            }
        )

        if case .failure(let err) = res {
            Issue.record("Expected 421 fallback download to succeed, got: \(err.message)")
        }

        let snap = state.snapshot()
        #expect(snap.injected == true)
        #expect(snap.counts.count == 6)
        for idx in 0..<6 {
            let path = "/dir/f\(idx).txt"
            #expect(snap.counts[path] == 1)
            let localURL = destDir.appendingPathComponent("f\(idx).txt")
            #expect(FileManager.default.fileExists(atPath: localURL.path))
            #expect(FileQuarantine.hasQuarantineAttribute(at: localURL))
        }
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
        #expect(sessions.allSatisfy { $0.authExists })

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
