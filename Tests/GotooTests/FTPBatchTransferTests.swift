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

    @Test("FTPBatchProgressAggregator emits monotonic byte progress across concurrent workers")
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
        let aggregator = FTPBatchProgressAggregator(itemSizes: [100, 200, 300]) { ratio, done, total in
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
        #expect(ftpSource.contains("runParallelBatchLists("))
        #expect(!ftpSource.contains("func walk(_ dirPath: String)"))
    }
}
