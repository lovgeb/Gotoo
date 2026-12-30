import Darwin
import Foundation
import Network
import Testing
@testable import GotooCore

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0
    private var peak: Int = 0
    private var total: Int = 0

    func increment() -> Int {
        lock.withLock {
            count += 1
            total += 1
            if count > peak {
                peak = count
            }
            return count
        }
    }

    func decrement() {
        lock.withLock {
            count = max(0, count - 1)
        }
    }

    var currentValue: Int {
        lock.withLock { count }
    }

    var peakValue: Int {
        lock.withLock { peak }
    }

    var totalValue: Int {
        lock.withLock { total }
    }
}

private final class LockedArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func append(_ element: Element) {
        lock.withLock {
            items.append(element)
        }
    }

    func snapshot() -> [Element] {
        lock.withLock { items }
    }
}

private final class LockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

private final class LoopbackWebDAVTestServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gotoo.test.webdav.pool")
    private let lock = NSLock()
    private var listener: NWListener?
    private let responseDelayMs: UInt64
    private let failPathSubstring: String?
    private let propfindResponses: [String: String]
    private let filePayloads: [String: Data]
    private let enforceMKCOLParentExists: Bool
    private let existingMKCOLPaths: Set<String>
    private var createdMKCOLPaths: Set<String>
    let concurrencyCounter = LockedCounter()
    let propfindConcurrencyCounter = LockedCounter()
    let getConcurrencyCounter = LockedCounter()
    let mkcolConcurrencyCounter = LockedCounter()
    let connectionCounter = LockedCounter()
    let uploadedPaths = LockedArray<String>()
    let propfindPaths = LockedArray<String>()
    let downloadedPaths = LockedArray<String>()
    let mkcolPaths = LockedArray<String>()

    init(
        responseDelayMs: UInt64 = 0,
        failPathSubstring: String? = nil,
        propfindResponses: [String: String] = [:],
        filePayloads: [String: Data] = [:],
        enforceMKCOLParentExists: Bool = false,
        existingMKCOLPaths: Set<String> = []
    ) {
        self.responseDelayMs = responseDelayMs
        self.failPathSubstring = failPathSubstring
        self.propfindResponses = propfindResponses
        self.filePayloads = filePayloads
        self.enforceMKCOLParentExists = enforceMKCOLParentExists
        let normalizedExisting = Set(existingMKCOLPaths.map(Self.normalizePath))
        self.existingMKCOLPaths = normalizedExisting
        self.createdMKCOLPaths = Set(["/"]).union(normalizedExisting)
    }

    private static func normalizePath(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result.isEmpty ? "/" : result
    }

    private static func parentPath(of normalizedPath: String) -> String {
        guard normalizedPath != "/" else { return "/" }
        let components = normalizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return "/" }
        return "/" + components.dropLast().joined(separator: "/")
    }

    deinit {
        stop()
    }

    private final class StartBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?

        init(continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<UInt16, Error>) {
            let cont: CheckedContinuation<UInt16, Error>? = lock.withLock {
                let c = continuation
                continuation = nil
                return c
            }
            cont?.resume(with: result)
        }
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let nwListener = try NWListener(using: params)

        return try await withCheckedThrowingContinuation { continuation in
            let startBox = StartBox(continuation: continuation)
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = nwListener.port?.rawValue {
                        startBox.finish(.success(port))
                    } else {
                        startBox.finish(.failure(FileOpError(message: "Failed to obtain loopback port")))
                    }
                case .failed(let error):
                    startBox.finish(.failure(error))
                case .cancelled:
                    startBox.finish(.failure(FileOpError(message: "Loopback server cancelled")))
                default:
                    break
                }
            }
            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            lock.withLock { self.listener = nwListener }
            nwListener.start(queue: queue)
        }
    }

    func stop() {
        let active: NWListener? = lock.withLock {
            let current = listener
            listener = nil
            return current
        }
        active?.cancel()
    }

    private func handle(_ connection: NWConnection) {
        _ = connectionCounter.increment()
        connection.start(queue: queue)
        receiveNextRequest(on: connection, buffer: Data())
    }

    private func receiveNextRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            let headerSeparator = Data("\r\n\r\n".utf8)
            guard let sepRange = accumulated.range(of: headerSeparator) else {
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveNextRequest(on: connection, buffer: accumulated)
                }
                return
            }
            let headerData = accumulated[..<sepRange.lowerBound]
            let headerText = String(data: headerData, encoding: .utf8) ?? ""
            let lines = headerText.components(separatedBy: "\r\n")
            let requestLineParts = (lines.first ?? "").split(separator: " ")
            let method = requestLineParts.first.map(String.init) ?? "GET"
            let path = requestLineParts.count > 1 ? String(requestLineParts[1]) : "/"
            var contentLength = 0
            for line in lines.dropFirst() {
                if line.lowercased().hasPrefix("content-length:") {
                    let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                    contentLength = Int(raw) ?? 0
                }
            }
            let bodyStart = sepRange.upperBound
            let totalNeeded = bodyStart + contentLength
            if accumulated.count < totalNeeded {
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveNextRequest(on: connection, buffer: accumulated)
                }
                return
            }
            let leftover = accumulated.count > totalNeeded ? Data(accumulated[totalNeeded...]) : Data()
            self.respond(method: method, path: path, on: connection, leftover: leftover)
        }
    }

    private func respond(method: String, path: String, on connection: NWConnection, leftover: Data) {
        _ = concurrencyCounter.increment()
        if method == "PROPFIND" {
            _ = propfindConcurrencyCounter.increment()
        } else if method == "MKCOL" {
            _ = mkcolConcurrencyCounter.increment()
        } else if method != "PUT" {
            _ = getConcurrencyCounter.increment()
        }

        let normalizedMKCOLPath = method == "MKCOL" ? Self.normalizePath(path) : ""
        let mkcolParentMissing: Bool
        if method == "MKCOL" && enforceMKCOLParentExists {
            let parent = Self.parentPath(of: normalizedMKCOLPath)
            mkcolParentMissing = lock.withLock { !createdMKCOLPaths.contains(parent) }
        } else {
            mkcolParentMissing = false
        }

        let sendResponse: @Sendable () -> Void = { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            defer {
                self.concurrencyCounter.decrement()
                if method == "PROPFIND" {
                    self.propfindConcurrencyCounter.decrement()
                } else if method == "MKCOL" {
                    self.mkcolConcurrencyCounter.decrement()
                } else if method != "PUT" {
                    self.getConcurrencyCounter.decrement()
                }
            }
            let responseBytes: Data
            if let failSub = self.failPathSubstring, path.contains(failSub) {
                let msg = "Simulated server failure"
                let raw = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: \(msg.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(msg)"
                responseBytes = Data(raw.utf8)
            } else if method == "MKCOL" {
                if mkcolParentMissing {
                    let msg = "Parent collection does not exist"
                    let raw = "HTTP/1.1 409 Conflict\r\nContent-Length: \(msg.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(msg)"
                    responseBytes = Data(raw.utf8)
                } else if self.existingMKCOLPaths.contains(normalizedMKCOLPath) {
                    self.mkcolPaths.append(path)
                    let raw = "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                    responseBytes = Data(raw.utf8)
                } else {
                    self.lock.withLock {
                        self.createdMKCOLPaths.insert(normalizedMKCOLPath)
                    }
                    self.mkcolPaths.append(path)
                    let raw = "HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                    responseBytes = Data(raw.utf8)
                }
            } else if method == "PUT" {
                self.uploadedPaths.append(path)
                let raw = "HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                responseBytes = Data(raw.utf8)
            } else if method == "PROPFIND" {
                self.propfindPaths.append(path)
                let normalizedPath = path.hasSuffix("/") && path != "/" ? String(path.dropLast()) : path
                let xml =
                    self.propfindResponses[path]
                    ?? self.propfindResponses[normalizedPath]
                        ?? """
                        <?xml version="1.0" encoding="utf-8"?>
                        <D:multistatus xmlns:D="DAV:">
                          <D:response>
                            <D:href>/</D:href>
                            <D:propstat>
                              <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
                            </D:propstat>
                          </D:response>
                        </D:multistatus>
                        """
                let xmlData = Data(xml.utf8)
                let header =
                    "HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml; charset=utf-8\r\n"
                    + "Content-Length: \(xmlData.count)\r\nConnection: keep-alive\r\n\r\n"
                var full = Data(header.utf8)
                full.append(xmlData)
                responseBytes = full
            } else {
                self.downloadedPaths.append(path)
                let payload = self.filePayloads[path] ?? Data("webdav-download-body".utf8)
                let header =
                    "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
                    + "Content-Length: \(payload.count)\r\nConnection: keep-alive\r\n\r\n"
                var full = Data(header.utf8)
                full.append(payload)
                responseBytes = full
            }

            connection.send(
                content: responseBytes,
                completion: .contentProcessed { [weak self] sendError in
                    guard let self, sendError == nil else {
                        connection.cancel()
                        return
                    }
                    self.receiveNextRequest(on: connection, buffer: leftover)
                }
            )
        }

        if responseDelayMs > 0 {
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(responseDelayMs)), execute: sendResponse)
        } else {
            sendResponse()
        }
    }
}

@Suite("Batch SFTP Uploads & Pooled Concurrent WebDAV Sessions")
struct BatchUploadAndWebDAVPoolTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeExecutableScript(_ content: String, at url: URL) throws {
        try content.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    @Test("uploadSFTPBatch spawns one process and one askpass dir for 20 files and streams monotonic progress")
    func sftpBatchSingleProcessAndProgress() throws {
        let dir = try makeTempDir(prefix: "gotoo-sftp-batch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stdinLog = dir.appendingPathComponent("stdin.log")
        let fakeSFTP = dir.appendingPathComponent("fake-sftp.sh")
        try writeExecutableScript(
            """
            #!/bin/sh
            while IFS= read -r line; do
                printf '%s\\n' "$line" >> "\(stdinLog.path)"
                printf 'sftp> %s\\n' "$line"
                case "$line" in
                    put*)
                        printf 'Uploading item\\n'
                        ;;
                esac
            done
            exit 0
            """,
            at: fakeSFTP
        )

        var items: [NetworkService.SFTPUploadItem] = []
        for idx in 0..<20 {
            let fileURL = dir.appendingPathComponent("file-\(idx).bin")
            try Data(repeating: UInt8(idx % 251), count: 1024 * (idx + 1)).write(to: fileURL)
            items.append(NetworkService.SFTPUploadItem(localURL: fileURL, remotePath: "/remote/dir/file-\(idx).bin"))
        }

        let config = ServerConnectionConfig(
            name: "SFTP Batch Test",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: "/remote/dir"
        )

        let processCount = LockedCounter()
        let askpassDirs = LockedArray<URL>()
        let progressEvents = LockedArray<(Double, Int64, Int64)>()

        let result = NetworkService.uploadSFTPBatch(
            items: items,
            config: config,
            password: "test-password",
            tailscaleRoute: nil,
            executableURL: fakeSFTP,
            onAskpassCreated: { url in
                askpassDirs.append(url)
            },
            onProgress: { ratio, done, total in
                progressEvents.append((ratio, done, total))
            },
            onProcessCreated: { _ in
                _ = processCount.increment()
            }
        )

        guard case .success = result else {
            Issue.record("Expected SFTP batch upload to succeed")
            return
        }

        #expect(processCount.totalValue == 1)
        let createdAskpass = askpassDirs.snapshot()
        #expect(createdAskpass.count == 1)
        if let firstAskpass = createdAskpass.first {
            #expect(FileManager.default.fileExists(atPath: firstAskpass.path) == false)
        }

        let recordedCommands = (try String(contentsOf: stdinLog, encoding: .utf8))
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        #expect(recordedCommands.filter { $0.hasPrefix("put -r ") }.count == 20)
        #expect(recordedCommands.last == "bye")

        let events = progressEvents.snapshot()
        #expect(events.count >= 20)
        var lastBytes: Int64 = -1
        for (_, done, _) in events {
            #expect(done >= lastBytes)
            lastBytes = done
        }
        let expectedTotal = items.reduce(Int64(0)) { $0 + $1.byteSize }
        #expect(events.last?.0 == 1.0)
        #expect(events.last?.1 == expectedTotal)
        #expect(events.last?.2 == expectedTotal)
    }

    @Test("buildSFTPBatchUploadPlan validates paths and scales timeout with item count and bytes")
    func sftpBatchValidationAndTimeoutScaling() {
        let smallItems = [
            NetworkService.SFTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/a.txt"), remotePath: "/srv/a.txt", byteSize: 1024)
        ]
        let largeItems = (0..<25).map { idx in
            NetworkService.SFTPUploadItem(
                localURL: URL(fileURLWithPath: "/tmp/f\(idx).bin"),
                remotePath: "/srv/f\(idx).bin",
                byteSize: 20 * 1024 * 1024
            )
        }

        guard case .success(let smallPlan) = NetworkService.buildSFTPBatchUploadPlan(items: smallItems),
            case .success(let largePlan) = NetworkService.buildSFTPBatchUploadPlan(items: largeItems)
        else {
            Issue.record("Expected valid SFTP batch plans")
            return
        }
        #expect(smallPlan.commands.count == 1)
        #expect(smallPlan.timeoutSeconds >= 300.0)
        #expect(largePlan.commands.count == 25)
        #expect(largePlan.timeoutSeconds > smallPlan.timeoutSeconds)

        let traversalItem = NetworkService.SFTPUploadItem(
            localURL: URL(fileURLWithPath: "/tmp/a.txt"),
            remotePath: "/srv/../etc/passwd",
            byteSize: 10
        )
        if case .success = NetworkService.buildSFTPBatchUploadPlan(items: [traversalItem]) {
            Issue.record("Expected traversal remotePath to fail validation")
        }

        let leadingDashItem = NetworkService.SFTPUploadItem(
            localURL: URL(fileURLWithPath: "/tmp/a.txt"),
            remotePath: "-oProxyCommand=bad",
            byteSize: 10
        )
        if case .success = NetworkService.buildSFTPBatchUploadPlan(items: [leadingDashItem]) {
            Issue.record("Expected leading-dash remotePath to fail validation")
        }
    }

    @Test("buildSFTPBatchUploadPlan reuses precomputed UploadPlan without scanning filesystem")
    func sftpBatchPlanReusesPrecomputedPlan() {
        let syntheticRoot = URL(fileURLWithPath: "/nonexistent-gotoo-precomputed-dir")
        let syntheticFile = syntheticRoot.appendingPathComponent("app.swift")
        let item = NetworkService.SFTPUploadItem(localURL: syntheticRoot, remotePath: "/remote/project", byteSize: 512)
        let tempRule = TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"])

        let filteredPlan = LocalDirectoryUploadPlanner.UploadPlan(
            directories: ["/remote/project"],
            files: [LocalDirectoryUploadPlanner.PlannedFile(localURL: syntheticFile, remotePath: "/remote/project/app.swift", size: 512)],
            totalBytes: 512,
            skippedCount: 2
        )
        let skippedCallbacks = LockedCounter()
        guard
            case .success(let builtFiltered) = NetworkService.buildSFTPBatchUploadPlan(
                items: [item],
                skipRules: [tempRule],
                precomputedPlan: filteredPlan,
                onItemSkipped: { _ = skippedCallbacks.increment() }
            )
        else {
            Issue.record("Expected precomputed filtered plan to succeed without filesystem access")
            return
        }
        #expect(builtFiltered.skippedCount == 2)
        #expect(skippedCallbacks.totalValue == 2)
        #expect(builtFiltered.totalBytes == 512)
        #expect(builtFiltered.commands.count == 2)
        #expect(builtFiltered.commands.first?.hasPrefix("-mkdir ") == true)
        #expect(builtFiltered.commands.last?.hasPrefix("put ") == true)

        let cleanPlan = LocalDirectoryUploadPlanner.UploadPlan(
            directories: ["/remote/project"],
            files: [LocalDirectoryUploadPlanner.PlannedFile(localURL: syntheticFile, remotePath: "/remote/project/app.swift", size: 4096)],
            totalBytes: 4096,
            skippedCount: 0
        )
        guard
            case .success(let builtClean) = NetworkService.buildSFTPBatchUploadPlan(
                items: [item],
                skipRules: [tempRule],
                precomputedPlan: cleanPlan
            )
        else {
            Issue.record("Expected precomputed clean plan to emit put -r fast path")
            return
        }
        #expect(builtClean.skippedCount == 0)
        #expect(builtClean.totalBytes == 4096)
        #expect(builtClean.commands.count == 1)
        #expect(builtClean.commands.first?.hasPrefix("put -r ") == true)
    }

    @Test("buildSFTPBatchUploadPlan scans unplanned directory once and keeps put -r when nothing is skipped")
    func sftpBatchPlanSingleScanFastPathAndFilteredFallback() throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-single-scan")
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("site", isDirectory: true)
        let sub = folder.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: folder.appendingPathComponent("index.html"))
        try Data(repeating: 2, count: 20).write(to: sub.appendingPathComponent("app.css"))

        let tempRule = TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"])
        let item = NetworkService.SFTPUploadItem(localURL: folder, remotePath: "/var/www/site", byteSize: 30)

        let cleanPlan = try NetworkService.buildSFTPBatchUploadPlan(items: [item], skipRules: [tempRule]).get()
        #expect(cleanPlan.skippedCount == 0)
        #expect(cleanPlan.totalBytes == 30)
        #expect(cleanPlan.commands.count == 1)
        #expect(cleanPlan.commands.first?.hasPrefix("put -r ") == true)

        try Data(repeating: 3, count: 50).write(to: sub.appendingPathComponent("draft.tmp"))
        let filteredPlan = try NetworkService.buildSFTPBatchUploadPlan(items: [item], skipRules: [tempRule]).get()
        #expect(filteredPlan.skippedCount == 1)
        #expect(filteredPlan.totalBytes == 30)
        let hasPutR = filteredPlan.commands.contains { $0.hasPrefix("put -r ") }
        let putCount = filteredPlan.commands.filter { $0.hasPrefix("put ") }.count
        let mkdirCount = filteredPlan.commands.filter { $0.hasPrefix("-mkdir ") }.count
        #expect(!hasPutR)
        #expect(putCount == 2)
        #expect(mkdirCount == 2)
    }

    @Test("PasteRoutingService.prepareSFTPUpload returns skippedRoot, directUpload, or filteredBatch in one pass")
    func pasteRoutingPrepareSFTPUploadModes() throws {
        let root = try makeTempDir(prefix: "gotoo-paste-sftp-prep")
        defer { try? FileManager.default.removeItem(at: root) }

        let tempRule = TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"])
        let skippedFile = root.appendingPathComponent("ignored.tmp")
        try Data("x".utf8).write(to: skippedFile)
        let skippedPrep = try PasteRoutingService.prepareSFTPUpload(
            localURL: skippedFile,
            remotePath: "/remote/ignored.tmp",
            skipRules: [tempRule]
        ).get()
        #expect(skippedPrep == .skippedRoot)

        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: 30).write(to: folder.appendingPathComponent("data.bin"))
        let directPrep = try PasteRoutingService.prepareSFTPUpload(
            localURL: folder,
            remotePath: "/remote/bundle",
            skipRules: [tempRule]
        ).get()
        #expect(directPrep == .directUpload(knownTotalBytes: 30))

        try Data(repeating: 0x66, count: 40).write(to: folder.appendingPathComponent("cache.tmp"))
        let filteredPrep = try PasteRoutingService.prepareSFTPUpload(
            localURL: folder,
            remotePath: "/remote/bundle",
            skipRules: [tempRule]
        ).get()
        if case .filteredBatch(let plan) = filteredPrep {
            #expect(plan.skippedCount == 1)
            #expect(plan.totalBytes == 30)
            #expect(plan.files.count == 1)
        } else {
            Issue.record("Expected .filteredBatch when folder contains skipped descendant")
        }
    }

    @Test("Cancelling running SFTP batch upload terminates the active process immediately")
    func sftpBatchCancellationTerminatesProcess() async throws {
        let dir = try makeTempDir(prefix: "gotoo-sftp-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let slowSFTP = dir.appendingPathComponent("slow-sftp.sh")
        try writeExecutableScript(
            """
            #!/bin/sh
            printf 'sftp> put -r "a" "b"\\n'
            exec /bin/sleep 30
            """,
            at: slowSFTP
        )

        let localFile = dir.appendingPathComponent("slow.bin")
        try Data(repeating: 0x41, count: 4096).write(to: localFile)
        let items = [NetworkService.SFTPUploadItem(localURL: localFile, remotePath: "/remote/slow.bin")]
        let config = ServerConnectionConfig(name: "Slow SFTP", kind: .sftp, host: "127.0.0.1", port: 22, username: "u", basePath: "/")
        let taskItem = TaskQueue.TaskItem(kind: .upload, title: "Cancel SFTP", destination: dir)

        let started = LockedCounter()
        let startTime = Date()

        let uploadTask = Task.detached {
            NetworkService.uploadSFTPBatch(
                items: items,
                config: config,
                password: nil,
                tailscaleRoute: nil,
                executableURL: slowSFTP,
                onProcessCreated: { proc in
                    taskItem.bindSubprocess(proc)
                    _ = started.increment()
                }
            )
        }

        while started.currentValue == 0 && Date().timeIntervalSince(startTime) < 5.0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(started.currentValue > 0)
        taskItem.isCancelled = true
        taskItem.activeProcess?.terminate()

        let result = await uploadTask.value
        let elapsed = Date().timeIntervalSince(startTime)
        if case .success = result {
            Issue.record("Expected cancelled SFTP batch upload to fail")
        }
        #expect(elapsed < 5.0)
    }

    @Test("WebDAVSessionPool reuses sessions per key, separates on TLS or proxy changes, and evicts idle sessions")
    func webDAVSessionPoolReuseInvalidationAndEviction() {
        let clock = LockedClock(Date(timeIntervalSince1970: 1_700_000_000))
        let createdSessions = LockedCounter()
        let pool = WebDAVSessionPool(
            idleTimeout: 60,
            nowProvider: { clock.now() },
            sessionFactory: { _, tailscaleRoute, delegate in
                _ = createdSessions.increment()
                let cfg = NetworkService.makeWebDAVConfiguration(tailscaleRoute: tailscaleRoute, timeoutInterval: 30)
                return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            }
        )
        defer { pool.invalidateAll() }

        let baseConfig = ServerConnectionConfig(
            name: "DAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "u",
            basePath: "/",
            useTLS: true,
            allowInsecureTLS: false
        )

        let lease1 = pool.acquire(config: baseConfig, tailscaleRoute: nil)
        let lease2 = pool.acquire(config: baseConfig, tailscaleRoute: nil)
        #expect(lease1.sessionID == lease2.sessionID)
        #expect(createdSessions.totalValue == 1)
        #expect(pool.pooledSessionCount == 1)

        // Different allowInsecureTLS must get a separate session
        var insecureConfig = baseConfig
        insecureConfig.allowInsecureTLS = true
        let leaseInsecure = pool.acquire(config: insecureConfig, tailscaleRoute: nil)
        #expect(leaseInsecure.sessionID != lease1.sessionID)
        #expect(createdSessions.totalValue == 2)

        // Different Tailscale HTTP proxy must get a separate session
        let proxyRoute = TailscaleDialRoute(
            helperPath: "/tmp/gotoo-tsnet",
            socketPath: "/tmp/ts.sock",
            httpProxyHost: "127.0.0.1",
            httpProxyPort: 51235
        )
        let leaseProxy = pool.acquire(config: baseConfig, tailscaleRoute: proxyRoute)
        #expect(leaseProxy.sessionID != lease1.sessionID)
        #expect(createdSessions.totalValue == 3)
        #expect(pool.pooledSessionCount == 3)

        // Proxy invalidation removes only proxy sessions
        pool.release(leaseProxy)
        pool.invalidateProxySessions()
        #expect(pool.pooledSessionCount == 2)

        // Active leases must not be evicted even after idle window
        clock.advance(by: 120)
        #expect(pool.evictIdleSessions() == 0)
        #expect(pool.pooledSessionCount == 2)

        // Once released and idle past timeout, sessions are evicted
        pool.release(lease1)
        pool.release(lease2)
        pool.release(leaseInsecure)
        clock.advance(by: 61)
        #expect(pool.evictIdleSessions() == 2)
        #expect(pool.pooledSessionCount == 0)
    }

    @Test("uploadWebDAVBatch reuses one pooled URLSession, runs up to 4 concurrent uploads, and reports monotonic progress")
    func webDAVBatchPooledConcurrencyAndProgress() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-batch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(responseDelayMs: 60)
        let port = try await server.start()
        defer { server.stop() }

        let sessionCreated = LockedCounter()
        let pool = WebDAVSessionPool(
            idleTimeout: 120,
            sessionFactory: { _, tailscaleRoute, delegate in
                _ = sessionCreated.increment()
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 4
                let cfg = NetworkService.makeWebDAVConfiguration(
                    tailscaleRoute: tailscaleRoute,
                    timeoutInterval: 30,
                    maxConnectionsPerHost: 6
                )
                return URLSession(configuration: cfg, delegate: delegate, delegateQueue: queue)
            }
        )
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Local DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        // Perform a PROPFIND data request first to verify pool sharing across data + upload + download
        let propReq = try #require(
            NetworkService.makeWebDAVRequest(method: "PROPFIND", config: config, remotePath: "/", password: "secret")
        )
        _ = try await NetworkService.performWebDAVDataRequest(propReq, config: config, tailscaleRoute: nil, sessionPool: pool)

        var items: [NetworkService.WebDAVUploadItem] = []
        for idx in 0..<12 {
            let fileURL = dir.appendingPathComponent("upload-\(idx).bin")
            try Data(repeating: UInt8(idx), count: 8192).write(to: fileURL)
            items.append(NetworkService.WebDAVUploadItem(localURL: fileURL, remotePath: "/upload-\(idx).bin"))
        }

        let progressEvents = LockedArray<(Double, Int64, Int64)>()
        let result = await NetworkService.uploadWebDAVBatch(
            items: items,
            config: config,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 4,
            taskItem: nil,
            sessionPool: pool,
            onProgress: { ratio, done, total in
                progressEvents.append((ratio, done, total))
            }
        )

        guard case .success = result else {
            Issue.record("Expected WebDAV batch upload to succeed")
            return
        }

        // Also run a streaming download on the same pool to verify full reuse
        let downloadDest = dir.appendingPathComponent("dl.bin")
        let dlResult = await NetworkService.downloadWebDAVStreamingAsync(
            config: config,
            remotePath: "/dl.bin",
            password: "secret",
            to: downloadDest,
            tailscaleRoute: nil,
            sessionPool: pool
        )
        guard case .success = dlResult else {
            Issue.record("Expected WebDAV download on pooled session to succeed")
            return
        }

        #expect(sessionCreated.totalValue == 1)
        #expect(server.uploadedPaths.snapshot().count == 12)
        #expect(server.concurrencyCounter.peakValue >= 2)
        #expect(server.concurrencyCounter.peakValue <= 4)

        let events = progressEvents.snapshot()
        #expect(!events.isEmpty)
        var lastBytes: Int64 = -1
        var lastRatio: Double = -1
        for (ratio, done, _) in events {
            #expect(done >= lastBytes)
            #expect(ratio >= lastRatio)
            lastBytes = done
            lastRatio = ratio
        }
        let expectedTotal = items.reduce(Int64(0)) { $0 + $1.byteSize }
        #expect(events.last?.0 == 1.0)
        #expect(events.last?.1 == expectedTotal)
    }

    @Test("uploadWebDAVBatch stops scheduling on first error and cancels active tasks on cancelHook")
    func webDAVBatchErrorStopsSchedulingAndCancelHookCancelsActive() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-err-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. First non-cancelled error stops scheduling remaining queued items
        let errorServer = LoopbackWebDAVTestServer(responseDelayMs: 20, failPathSubstring: "item-1.bin")
        let errorPort = try await errorServer.start()
        defer { errorServer.stop() }

        let errorPool = WebDAVSessionPool(idleTimeout: 60)
        defer { errorPool.invalidateAll() }

        let errorConfig = ServerConnectionConfig(
            name: "Err DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(errorPort),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        var errorItems: [NetworkService.WebDAVUploadItem] = []
        for idx in 0..<10 {
            let fileURL = dir.appendingPathComponent("item-\(idx).bin")
            try Data(repeating: 0x22, count: 2048).write(to: fileURL)
            errorItems.append(NetworkService.WebDAVUploadItem(localURL: fileURL, remotePath: "/item-\(idx).bin"))
        }

        let errTaskItem = TaskQueue.TaskItem(kind: .upload, title: "Err DAV Batch", destination: dir)
        let errRes = await NetworkService.uploadWebDAVBatch(
            items: errorItems,
            config: errorConfig,
            password: "p",
            maxConcurrency: 2,
            taskItem: errTaskItem,
            sessionPool: errorPool
        )
        guard case .failure(let err) = errRes else {
            Issue.record("Expected WebDAV batch to fail on HTTP 500")
            return
        }
        #expect(err.message.contains("item-1.bin"))
        #expect(errorServer.uploadedPaths.snapshot().count < errorItems.count)
        #expect(errTaskItem.stagedErrorEntries.count == 1)

        // 2. Cancelling via taskItem.cancelHook cancels active URLSessionUploadTasks immediately
        let slowServer = LoopbackWebDAVTestServer(responseDelayMs: 4000)
        let slowPort = try await slowServer.start()
        defer { slowServer.stop() }

        let slowPool = WebDAVSessionPool(idleTimeout: 60)
        defer { slowPool.invalidateAll() }

        let slowConfig = ServerConnectionConfig(
            name: "Slow DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(slowPort),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let cancelTaskItem = TaskQueue.TaskItem(kind: .upload, title: "Cancel DAV Batch", destination: dir)
        let startedAt = Date()

        let batchTask = Task {
            await NetworkService.uploadWebDAVBatch(
                items: errorItems,
                config: slowConfig,
                password: "p",
                maxConcurrency: 4,
                taskItem: cancelTaskItem,
                sessionPool: slowPool
            )
        }

        try await Task.sleep(for: .milliseconds(150))
        cancelTaskItem.isCancelled = true
        cancelTaskItem.cancelHook?()

        let cancelRes = await batchTask.value
        let elapsed = Date().timeIntervalSince(startedAt)
        if case .success = cancelRes {
            Issue.record("Expected cancelled WebDAV batch to fail")
        }
        #expect(elapsed < 2.5)
        #expect(slowServer.uploadedPaths.snapshot().isEmpty)
    }

    private func makeWebDAVPropfindXML(
        selfHref: String,
        entries: [(href: String, displayName: String, isCollection: Bool)]
    ) -> String {
        var responses = [
            """
              <D:response>
                <D:href>\(selfHref)</D:href>
                <D:propstat>
                  <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
                </D:propstat>
              </D:response>
            """
        ]
        for entry in entries {
            let resourceType = entry.isCollection ? "<D:collection/>" : ""
            responses.append(
                """
                  <D:response>
                    <D:href>\(entry.href)</D:href>
                    <D:propstat>
                      <D:prop>
                        <D:displayname>\(entry.displayName)</D:displayname>
                        <D:resourcetype>\(resourceType)</D:resourcetype>
                      </D:prop>
                    </D:propstat>
                  </D:response>
                """
            )
        }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
            \(responses.joined(separator: "\n"))
            </D:multistatus>
            """
    }

    @Test("downloadWebDAVDirectory recursively downloads nested folders and files")
    func webDAVDirectoryDownloadTraversesNestedFolders() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-nested")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(
            propfindResponses: [
                "/docs/": makeWebDAVPropfindXML(
                    selfHref: "/docs/",
                    entries: [
                        (href: "/docs/readme.txt", displayName: "readme.txt", isCollection: false),
                        (href: "/docs/nested/", displayName: "nested", isCollection: true),
                    ]
                ),
                "/docs/nested/": makeWebDAVPropfindXML(
                    selfHref: "/docs/nested/",
                    entries: [
                        (href: "/docs/nested/notes.md", displayName: "notes.md", isCollection: false),
                        (href: "/docs/nested/deep/", displayName: "deep", isCollection: true),
                    ]
                ),
                "/docs/nested/deep/": makeWebDAVPropfindXML(
                    selfHref: "/docs/nested/deep/",
                    entries: [
                        (href: "/docs/nested/deep/data.bin", displayName: "data.bin", isCollection: false)
                    ]
                ),
            ],
            filePayloads: [
                "/docs/readme.txt": Data("hello-root".utf8),
                "/docs/nested/notes.md": Data("hello-nested".utf8),
                "/docs/nested/deep/data.bin": Data("hello-deep".utf8),
            ]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Nested DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let destinationDir = dir.appendingPathComponent("downloaded-docs")
        let createdTasks = LockedCounter()
        let result = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/docs/",
            password: "secret",
            to: destinationDir,
            tailscaleRoute: nil,
            sessionPool: pool,
            onTaskCreated: { _ in
                _ = createdTasks.increment()
            }
        )

        guard case .success = result else {
            Issue.record("Expected recursive WebDAV directory download to succeed")
            return
        }

        let rootText = try String(contentsOf: destinationDir.appendingPathComponent("readme.txt"), encoding: .utf8)
        let nestedText = try String(
            contentsOf: destinationDir.appendingPathComponent("nested").appendingPathComponent("notes.md"),
            encoding: .utf8
        )
        let deepText = try String(
            contentsOf:
                destinationDir
                .appendingPathComponent("nested")
                .appendingPathComponent("deep")
                .appendingPathComponent("data.bin"),
            encoding: .utf8
        )
        #expect(rootText == "hello-root")
        #expect(nestedText == "hello-nested")
        #expect(deepText == "hello-deep")
        #expect(createdTasks.totalValue == 3)
    }

    @Test("downloadWebDAVDirectory skips already visited remote paths to prevent cycles")
    func webDAVDirectoryDownloadSkipsVisitedCycles() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-cycle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(
            propfindResponses: [
                "/cycle/": makeWebDAVPropfindXML(
                    selfHref: "/cycle/",
                    entries: [
                        (href: "/cycle/root.txt", displayName: "root.txt", isCollection: false),
                        (href: "/cycle/sub/", displayName: "sub", isCollection: true),
                    ]
                ),
                "/cycle/sub/": makeWebDAVPropfindXML(
                    selfHref: "/cycle/sub/",
                    entries: [
                        (href: "/cycle/", displayName: "back-to-root", isCollection: true),
                        (href: "/cycle/sub/leaf.txt", displayName: "leaf.txt", isCollection: false),
                    ]
                ),
            ],
            filePayloads: [
                "/cycle/root.txt": Data("cycle-root".utf8),
                "/cycle/sub/leaf.txt": Data("cycle-leaf".utf8),
            ]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Cycle DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let destinationDir = dir.appendingPathComponent("downloaded-cycle")
        let result = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/cycle",
            password: "secret",
            to: destinationDir,
            tailscaleRoute: nil,
            sessionPool: pool
        )

        guard case .success = result else {
            Issue.record("Expected cyclic WebDAV directory download to terminate cleanly")
            return
        }

        let propfindPaths = server.propfindPaths.snapshot()
        #expect(propfindPaths.filter { $0 == "/cycle/" }.count == 1)
        #expect(propfindPaths.filter { $0 == "/cycle/sub/" }.count == 1)
        #expect(propfindPaths.count == 2)

        let rootText = try String(contentsOf: destinationDir.appendingPathComponent("root.txt"), encoding: .utf8)
        let leafText = try String(
            contentsOf: destinationDir.appendingPathComponent("sub").appendingPathComponent("leaf.txt"),
            encoding: .utf8
        )
        #expect(rootText == "cycle-root")
        #expect(leafText == "cycle-leaf")
    }

    @Test("downloadWebDAVDirectory rejects unsafe remote path traversal segments")
    func webDAVDirectoryDownloadRejectsUnsafePaths() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-unsafe")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(
            propfindResponses: [
                "/unsafe/": makeWebDAVPropfindXML(
                    selfHref: "/unsafe/",
                    entries: [
                        (href: "/unsafe/evil.txt", displayName: "../escape.txt", isCollection: false)
                    ]
                )
            ],
            filePayloads: [
                "/unsafe/evil.txt": Data("should-not-write".utf8)
            ]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Unsafe DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let destinationDir = dir.appendingPathComponent("safe-root")
        let result = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/unsafe",
            password: "secret",
            to: destinationDir,
            tailscaleRoute: nil,
            sessionPool: pool
        )

        guard case .failure(let err) = result else {
            Issue.record("Expected unsafe remote path to be rejected")
            return
        }

        #expect(err.message.contains("../escape.txt"))
        #expect(server.downloadedPaths.snapshot().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("escape.txt").path))
    }

    @Test("downloadWebDAVDirectory honors pre-cancellation and mid-download URLSessionTask cancellation")
    func webDAVDirectoryDownloadHonorsCancellation() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(
            responseDelayMs: 100,
            propfindResponses: [
                "/cancel/": makeWebDAVPropfindXML(
                    selfHref: "/cancel/",
                    entries: [
                        (href: "/cancel/a.txt", displayName: "a.txt", isCollection: false),
                        (href: "/cancel/b.txt", displayName: "b.txt", isCollection: false),
                    ]
                )
            ],
            filePayloads: [
                "/cancel/a.txt": Data("file-a".utf8),
                "/cancel/b.txt": Data("file-b".utf8),
            ]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Cancel DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        // 1. Pre-cancelled before any PROPFIND or GET request
        let preCancelDest = dir.appendingPathComponent("pre-cancel")
        let preCancelRes = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/cancel",
            password: "secret",
            to: preCancelDest,
            tailscaleRoute: nil,
            sessionPool: pool,
            isCancelled: { true }
        )
        if case .success = preCancelRes {
            Issue.record("Expected pre-cancelled WebDAV directory download to fail")
        }
        #expect(server.propfindPaths.snapshot().isEmpty)
        #expect(server.downloadedPaths.snapshot().isEmpty)

        // 2. Mid-download cancellation via TaskItem.bindURLSessionTask stops remaining files
        let midCancelDest = dir.appendingPathComponent("mid-cancel")
        let taskItem = TaskQueue.TaskItem(kind: .download, title: "Cancel WebDAV Dir", destination: midCancelDest)
        let createdTasks = LockedCounter()
        let midCancelRes = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/cancel",
            password: "secret",
            to: midCancelDest,
            tailscaleRoute: nil,
            sessionPool: pool,
            maxConcurrency: 1,
            isCancelled: { taskItem.isCancelled },
            onTaskCreated: { urlTask in
                _ = createdTasks.increment()
                taskItem.bindURLSessionTask(urlTask)
                taskItem.isCancelled = true
                taskItem.cancelHook?()
            }
        )
        if case .success = midCancelRes {
            Issue.record("Expected mid-download cancelled WebDAV directory download to fail")
        }
        #expect(createdTasks.totalValue == 1)
        #expect(!FileManager.default.fileExists(atPath: midCancelDest.appendingPathComponent("b.txt").path))
    }

    private func makeSizedWebDAVPropfindXML(
        selfHref: String,
        entries: [(href: String, displayName: String, isCollection: Bool, byteSize: Int64)]
    ) -> String {
        var responses = [
            """
              <D:response>
                <D:href>\(selfHref)</D:href>
                <D:propstat>
                  <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
                </D:propstat>
              </D:response>
            """
        ]
        for entry in entries {
            let resourceType = entry.isCollection ? "<D:collection/>" : ""
            let lengthTag = entry.isCollection ? "" : "<D:getcontentlength>\(entry.byteSize)</D:getcontentlength>"
            responses.append(
                """
                  <D:response>
                    <D:href>\(entry.href)</D:href>
                    <D:propstat>
                      <D:prop>
                        <D:displayname>\(entry.displayName)</D:displayname>
                        <D:resourcetype>\(resourceType)</D:resourcetype>
                        \(lengthTag)
                      </D:prop>
                    </D:propstat>
                  </D:response>
                """
            )
        }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
            \(responses.joined(separator: "\n"))
            </D:multistatus>
            """
    }

    @Test("downloadWebDAVDirectory defaults to bounded parallel traversal and file downloads")
    func webDAVDirectoryDownloadDefaultConcurrency() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-parallel")
        defer { try? FileManager.default.removeItem(at: dir) }

        var propfindResponses: [String: String] = [:]
        var filePayloads: [String: Data] = [:]
        var rootEntries: [(href: String, displayName: String, isCollection: Bool, byteSize: Int64)] = []
        var expectedTotalBytes: Int64 = 0

        for idx in 0..<6 {
            let subName = "sub-\(idx)"
            let subHref = "/tree/\(subName)/"
            rootEntries.append((href: subHref, displayName: subName, isCollection: true, byteSize: 0))

            var subEntries: [(href: String, displayName: String, isCollection: Bool, byteSize: Int64)] = []
            for fileIdx in 0..<2 {
                let fileName = "file-\(idx)-\(fileIdx).bin"
                let fileHref = "/tree/\(subName)/\(fileName)"
                let payload = Data(repeating: UInt8((idx * 10 + fileIdx) % 251), count: 2048)
                filePayloads[fileHref] = payload
                expectedTotalBytes += Int64(payload.count)
                subEntries.append((href: fileHref, displayName: fileName, isCollection: false, byteSize: Int64(payload.count)))
            }
            propfindResponses[subHref] = makeSizedWebDAVPropfindXML(selfHref: subHref, entries: subEntries)
        }
        propfindResponses["/tree/"] = makeSizedWebDAVPropfindXML(selfHref: "/tree/", entries: rootEntries)

        let server = LoopbackWebDAVTestServer(
            responseDelayMs: 60,
            propfindResponses: propfindResponses,
            filePayloads: filePayloads
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Parallel DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let destDir = dir.appendingPathComponent("downloaded-tree")
        let progressEvents = LockedArray<(Double, Int64, Int64)>()
        let result = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/tree",
            password: "secret",
            to: destDir,
            tailscaleRoute: nil,
            sessionPool: pool,
            onProgress: { ratio, done, total in
                progressEvents.append((ratio, done, total))
            }
        )

        guard case .success = result else {
            Issue.record("Expected default-concurrency WebDAV directory download to succeed")
            return
        }

        #expect(server.propfindPaths.snapshot().count == 7)
        #expect(server.downloadedPaths.snapshot().count == 12)
        #expect(server.propfindConcurrencyCounter.peakValue >= 2)
        #expect(server.propfindConcurrencyCounter.peakValue <= 4)
        #expect(server.getConcurrencyCounter.peakValue >= 2)
        #expect(server.getConcurrencyCounter.peakValue <= 4)

        let events = progressEvents.snapshot()
        #expect(!events.isEmpty)
        var lastBytes: Int64 = -1
        for (_, done, total) in events {
            #expect(done >= lastBytes)
            #expect(total == expectedTotalBytes)
            lastBytes = done
        }
        #expect(events.last?.0 == 1.0)
        #expect(events.last?.1 == expectedTotalBytes)
    }

    @Test("createWebDAVDirectoriesBatch enforces parent-before-child ordering, overlaps siblings, and allows HTTP 405")
    func webDAVCreateDirectoriesBatchOrderingAndConcurrency() async throws {
        let server = LoopbackWebDAVTestServer(
            responseDelayMs: 60,
            enforceMKCOLParentExists: true,
            existingMKCOLPaths: ["/upload/existing"]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "MKCOL DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        // Intentionally shuffled with duplicates and trailing slashes to verify depth grouping
        let plannedDirs = [
            "/upload/existing/leaf-a",
            "/upload/d0/c0",
            "/upload/d1/c1",
            "/upload/d2/c2",
            "/upload/d3/c3",
            "/upload/d0/",
            "/upload/d1",
            "/upload/d2",
            "/upload/d3",
            "/upload/d4",
            "/upload/existing",
            "/upload",
            "/upload/d0",
        ]

        let result = await NetworkService.createWebDAVDirectoriesBatch(
            remotePaths: plannedDirs,
            config: config,
            password: "secret",
            tailscaleRoute: nil,
            allowExisting: true,
            maxConcurrency: 4,
            taskItem: nil,
            sessionPool: pool
        )

        guard case .success = result else {
            Issue.record("Expected depth-grouped MKCOL batch to succeed without HTTP 409")
            return
        }

        let created = server.mkcolPaths.snapshot()
        #expect(created.count == 12)
        #expect(server.mkcolConcurrencyCounter.peakValue >= 2)
        #expect(server.mkcolConcurrencyCounter.peakValue <= 4)

        let rootIndex = try #require(created.firstIndex(of: "/upload/"))
        for idx in 0..<4 {
            let parentIdx = try #require(created.firstIndex(of: "/upload/d\(idx)/"))
            let childIdx = try #require(created.firstIndex(of: "/upload/d\(idx)/c\(idx)/"))
            #expect(rootIndex < parentIdx)
            #expect(parentIdx < childIdx)
        }
    }

    @Test("createWebDAVDirectoriesBatch pauses asynchronously without blocking cooperative tasks and handles cancel")
    func webDAVCreateDirectoriesBatchPauseResumeAndCancel() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-mkcol-pause")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackWebDAVTestServer(
            responseDelayMs: 30,
            enforceMKCOLParentExists: true
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Pause MKCOL DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        // 1. Pause before starting, verify cooperative sibling task completes, then resume
        let resumeItem = TaskQueue.TaskItem(kind: .upload, title: "Pause Resume MKCOL", destination: dir)
        resumeItem.isPaused = true

        let resumeDirs = ["/paused", "/paused/a", "/paused/b", "/paused/a/leaf"]
        let batchTask = Task {
            await NetworkService.createWebDAVDirectoriesBatch(
                remotePaths: resumeDirs,
                config: config,
                password: "secret",
                tailscaleRoute: nil,
                allowExisting: true,
                maxConcurrency: 4,
                taskItem: resumeItem,
                sessionPool: pool
            )
        }

        try await Task.sleep(for: .milliseconds(80))
        #expect(server.mkcolPaths.snapshot().isEmpty)

        let cooperativeWork = Task { () -> Int in
            try? await Task.sleep(for: .milliseconds(20))
            return 42
        }
        let cooperativeResult = await cooperativeWork.value
        #expect(cooperativeResult == 42)
        #expect(server.mkcolPaths.snapshot().isEmpty)

        resumeItem.isPaused = false
        let resumeResult = await batchTask.value
        guard case .success = resumeResult else {
            Issue.record("Expected resumed MKCOL batch to succeed")
            return
        }
        #expect(server.mkcolPaths.snapshot().count == resumeDirs.count)

        // 2. Cancel while paused terminates promptly without issuing MKCOL requests
        let cancelItem = TaskQueue.TaskItem(kind: .upload, title: "Pause Cancel MKCOL", destination: dir)
        cancelItem.isPaused = true
        let cancelDirs = ["/cancelled", "/cancelled/a", "/cancelled/b"]
        let startedAt = Date()
        let cancelTask = Task {
            await NetworkService.createWebDAVDirectoriesBatch(
                remotePaths: cancelDirs,
                config: config,
                password: "secret",
                tailscaleRoute: nil,
                allowExisting: true,
                maxConcurrency: 4,
                taskItem: cancelItem,
                sessionPool: pool
            )
        }

        try await Task.sleep(for: .milliseconds(80))
        cancelItem.isCancelled = true
        let cancelResult = await cancelTask.value
        let elapsed = Date().timeIntervalSince(startedAt)
        if case .success = cancelResult {
            Issue.record("Expected cancelled MKCOL batch to fail")
        }
        #expect(elapsed < 1.5)
        let hasCancelledPath = server.mkcolPaths.snapshot().contains { $0.hasPrefix("/cancelled") }
        #expect(!hasCancelledPath)
    }

    @Test("Loopback latency benchmark shows reduced wall-clock time for parallel WebDAV download and MKCOL")
    func webDAVLoopbackLatencyBenchmark() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-bench")
        defer { try? FileManager.default.removeItem(at: dir) }

        var propfindResponses: [String: String] = [:]
        var filePayloads: [String: Data] = [:]
        var rootEntries: [(href: String, displayName: String, isCollection: Bool, byteSize: Int64)] = []
        for idx in 0..<6 {
            let subName = "dir-\(idx)"
            let subHref = "/bench/\(subName)/"
            rootEntries.append((href: subHref, displayName: subName, isCollection: true, byteSize: 0))
            var subEntries: [(href: String, displayName: String, isCollection: Bool, byteSize: Int64)] = []
            for fileIdx in 0..<2 {
                let fileName = "f-\(idx)-\(fileIdx).bin"
                let fileHref = "/bench/\(subName)/\(fileName)"
                let payload = Data(repeating: 0x33, count: 1024)
                filePayloads[fileHref] = payload
                subEntries.append((href: fileHref, displayName: fileName, isCollection: false, byteSize: 1024))
            }
            propfindResponses[subHref] = makeSizedWebDAVPropfindXML(selfHref: subHref, entries: subEntries)
        }
        propfindResponses["/bench/"] = makeSizedWebDAVPropfindXML(selfHref: "/bench/", entries: rootEntries)

        let server = LoopbackWebDAVTestServer(
            responseDelayMs: 50,
            propfindResponses: propfindResponses,
            filePayloads: filePayloads,
            enforceMKCOLParentExists: true
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Bench DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let serialDownloadStart = ContinuousClock.now
        let serialDownloadRes = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/bench",
            password: "secret",
            to: dir.appendingPathComponent("serial"),
            tailscaleRoute: nil,
            sessionPool: pool,
            maxConcurrency: 1
        )
        let serialDownloadDuration = ContinuousClock.now - serialDownloadStart
        guard case .success = serialDownloadRes else {
            Issue.record("Expected serial benchmark download to succeed")
            return
        }

        let parallelDownloadStart = ContinuousClock.now
        let parallelDownloadRes = await NetworkService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/bench",
            password: "secret",
            to: dir.appendingPathComponent("parallel"),
            tailscaleRoute: nil,
            sessionPool: pool
        )
        let parallelDownloadDuration = ContinuousClock.now - parallelDownloadStart
        guard case .success = parallelDownloadRes else {
            Issue.record("Expected parallel benchmark download to succeed")
            return
        }
        #expect(parallelDownloadDuration < serialDownloadDuration)

        let serialDirs = ["/mk-s"] + (0..<6).map { "/mk-s/d\($0)" } + (0..<6).map { "/mk-s/d\($0)/sub" }
        let parallelDirs = ["/mk-p"] + (0..<6).map { "/mk-p/d\($0)" } + (0..<6).map { "/mk-p/d\($0)/sub" }

        let serialMKCOLStart = ContinuousClock.now
        let serialMKCOLRes = await NetworkService.createWebDAVDirectoriesBatch(
            remotePaths: serialDirs,
            config: config,
            password: "secret",
            tailscaleRoute: nil,
            allowExisting: true,
            maxConcurrency: 1,
            taskItem: nil,
            sessionPool: pool
        )
        let serialMKCOLDuration = ContinuousClock.now - serialMKCOLStart
        guard case .success = serialMKCOLRes else {
            Issue.record("Expected serial benchmark MKCOL to succeed")
            return
        }

        let parallelMKCOLStart = ContinuousClock.now
        let parallelMKCOLRes = await NetworkService.createWebDAVDirectoriesBatch(
            remotePaths: parallelDirs,
            config: config,
            password: "secret",
            tailscaleRoute: nil,
            allowExisting: true,
            maxConcurrency: 4,
            taskItem: nil,
            sessionPool: pool
        )
        let parallelMKCOLDuration = ContinuousClock.now - parallelMKCOLStart
        guard case .success = parallelMKCOLRes else {
            Issue.record("Expected parallel benchmark MKCOL to succeed")
            return
        }
        #expect(parallelMKCOLDuration < serialMKCOLDuration)
    }
}
