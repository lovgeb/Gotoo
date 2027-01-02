import Foundation
import Network
import Testing
@testable import GotooCore

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Int = 0
    private var peak: Int = 0
    private var total: Int = 0

    func enter() -> Int {
        lock.withLock {
            active += 1
            total += 1
            if active > peak {
                peak = active
            }
            return active
        }
    }

    func leave() {
        lock.withLock {
            active = max(0, active - 1)
        }
    }

    var peakValue: Int {
        lock.withLock { peak }
    }

    var totalValue: Int {
        lock.withLock { total }
    }
}

private final class LockedEventLog<Element: Sendable>: @unchecked Sendable {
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

private final class MockHandle: @unchecked Sendable {
    let id: Int
    private let lock = NSLock()
    private var events: [String] = []

    init(id: Int) {
        self.id = id
    }

    func record(_ event: String) {
        lock.withLock {
            events.append(event)
        }
    }

    func snapshot() -> [String] {
        lock.withLock { events }
    }
}

private final class RemotePasteLoopbackWebDAVServer: @unchecked Sendable {
    struct PropEntry: Sendable {
        let href: String
        let isCollection: Bool
        let size: Int64
    }

    private let queue = DispatchQueue(label: "com.gotoo.test.remote.paste.webdav")
    private let lock = NSLock()
    private var listener: NWListener?
    private let responseDelayMs: UInt64
    private let failPathSubstring: String?
    private let unsupportedCopyPathSubstring: String?
    private let propfindResponses: [String: [PropEntry]]
    let concurrencyTracker = ConcurrencyTracker()
    let getPaths = LockedEventLog<String>()
    let copyPaths = LockedEventLog<String>()
    let movePaths = LockedEventLog<String>()
    let deletePaths = LockedEventLog<String>()

    init(
        responseDelayMs: UInt64 = 0,
        failPathSubstring: String? = nil,
        unsupportedCopyPathSubstring: String? = nil,
        propfindResponses: [String: [PropEntry]] = [:]
    ) {
        self.responseDelayMs = responseDelayMs
        self.failPathSubstring = failPathSubstring
        self.unsupportedCopyPathSubstring = unsupportedCopyPathSubstring
        self.propfindResponses = propfindResponses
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
                let current = continuation
                continuation = nil
                return current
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
            for line in lines.dropFirst() where line.lowercased().hasPrefix("content-length:") {
                let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                contentLength = Int(raw) ?? 0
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
        _ = concurrencyTracker.enter()
        let sendResponse: @Sendable () -> Void = { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            defer { self.concurrencyTracker.leave() }
            let responseBytes: Data
            if let failSub = self.failPathSubstring, path.contains(failSub) {
                let msg = "Simulated server failure"
                let raw =
                    "HTTP/1.1 500 Internal Server Error\r\nContent-Length: \(msg.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(msg)"
                responseBytes = Data(raw.utf8)
            } else if method == "PROPFIND" {
                let normalizedKey = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
                let entries =
                    self.propfindResponses[path]
                    ?? self.propfindResponses[normalizedKey]
                    ?? self.propfindResponses[normalizedKey + "/"]
                    ?? []
                var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
                for entry in entries {
                    let resType = entry.isCollection ? "<D:collection/>" : ""
                    xml += """
                        <D:response>
                          <D:href>\(entry.href)</D:href>
                          <D:propstat>
                            <D:prop>
                              <D:resourcetype>\(resType)</D:resourcetype>
                              <D:getcontentlength>\(entry.size)</D:getcontentlength>
                            </D:prop>
                          </D:propstat>
                        </D:response>
                        """
                }
                xml += "</D:multistatus>"
                let xmlData = Data(xml.utf8)
                let header =
                    "HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml; charset=utf-8\r\n"
                    + "Content-Length: \(xmlData.count)\r\nConnection: keep-alive\r\n\r\n"
                var full = Data(header.utf8)
                full.append(xmlData)
                responseBytes = full
            } else if method == "COPY" {
                if let unsupportedSub = self.unsupportedCopyPathSubstring, path.contains(unsupportedSub) {
                    let msg = "Method Not Allowed"
                    let raw =
                        "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: \(msg.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(msg)"
                    responseBytes = Data(raw.utf8)
                } else {
                    self.copyPaths.append(path)
                    let raw = "HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                    responseBytes = Data(raw.utf8)
                }
            } else if method == "MOVE" {
                self.movePaths.append(path)
                let raw = "HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                responseBytes = Data(raw.utf8)
            } else if method == "DELETE" {
                self.deletePaths.append(path)
                let raw = "HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                responseBytes = Data(raw.utf8)
            } else {
                self.getPaths.append(path)
                let payload = Data("payload:\(path)".utf8)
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

@Suite("Remote Paste Batch Concurrency Tests")
struct RemotePasteBatchConcurrencyTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FTPService.buildBatchRenameQuoteCommands emits RNFR/RNTO pairs, skips no-ops, and rejects unsafe paths")
    func ftpBatchRenameQuoteCommandBuilder() throws {
        let targets = [
            FTPService.FTPRenameTarget(fromPath: "/a/file1.txt", toPath: "/b/file1.txt"),
            FTPService.FTPRenameTarget(fromPath: "/a/same.txt", toPath: "/a/same.txt"),
            FTPService.FTPRenameTarget(fromPath: "/a/file2.txt", toPath: "/b/file2.txt"),
        ]
        let commands = try FTPService.buildBatchRenameQuoteCommands(targets: targets).get()
        #expect(
            commands == [
                "RNFR /a/file1.txt",
                "RNTO /b/file1.txt",
                "RNFR /a/file2.txt",
                "RNTO /b/file2.txt",
            ])

        let traversalTarget = [FTPService.FTPRenameTarget(fromPath: "/a/../secret", toPath: "/b/secret")]
        if case .success = FTPService.buildBatchRenameQuoteCommands(targets: traversalTarget) {
            Issue.record("Expected path traversal target to fail validation")
        }

        let controlCharTarget = [FTPService.FTPRenameTarget(fromPath: "/a/ok.txt", toPath: "/b/bad\r\nDELE /x")]
        if case .success = FTPService.buildBatchRenameQuoteCommands(targets: controlCharTarget) {
            Issue.record("Expected CRLF injection target to fail validation")
        }
    }

    @Test("PasteRoutingService default batch concurrency bounds protocols safely")
    func defaultBatchConcurrencyByProtocol() {
        #expect(PasteRoutingService.defaultBatchConcurrency(for: .webdav) == 4)
        #expect(PasteRoutingService.defaultBatchConcurrency(for: .ftp) == FTPService.defaultMaxConcurrency)
        #expect(PasteRoutingService.defaultBatchConcurrency(for: .sftp) == 3)
        #expect(PasteRoutingService.defaultCloudBatchConcurrency == 4)
    }

    @Test("ConcurrentRatioProgressAggregator reports monotonic progress under concurrent updates")
    func concurrentRatioProgressAggregatorIsMonotonic() async {
        let samples = LockedEventLog<(Double, Int64, Int64)>()
        let aggregator = ConcurrentRatioProgressAggregator(itemCount: 8) { ratio, done, total in
            samples.append((ratio, done, total))
        }

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<8 {
                group.addTask {
                    for step in 1...10 {
                        let ratio = Double(step) / 10.0
                        let done = Int64(step * 100)
                        aggregator.update(index: idx, ratio: ratio, bytesCompleted: done, bytesTotal: 1000)
                    }
                    aggregator.markCompleted(index: idx)
                }
            }
        }
        aggregator.finishAll()

        let recorded = samples.snapshot()
        #expect(!recorded.isEmpty)
        var prevRatio = -1.0
        var prevBytes: Int64 = -1
        for (ratio, done, _) in recorded {
            #expect(ratio >= prevRatio)
            #expect(done >= prevBytes)
            prevRatio = ratio
            prevBytes = done
        }
        #expect(recorded.last?.0 == 1.0)
        #expect(recorded.last?.1 == 8000)
    }

    @Test("ActiveTransferRegistry propagates pause, resume, and cancel across multiple concurrent handles")
    func activeTransferRegistryMultiHandleLifecycle() {
        let h1 = MockHandle(id: 1)
        let h2 = MockHandle(id: 2)
        let h3 = MockHandle(id: 3)

        let registry = ActiveTransferRegistry<Int, MockHandle>(
            retainOnPause: true,
            onCancel: { $0.record("cancel") },
            onPause: { $0.record("pause") },
            onResume: { $0.record("resume") }
        )

        registry.register(h1, key: 1)
        registry.register(h2, key: 2)
        registry.pauseAll()
        #expect(h1.snapshot() == ["pause"])
        #expect(h2.snapshot() == ["pause"])

        registry.resumeAll()
        #expect(h1.snapshot() == ["pause", "resume"])
        #expect(h2.snapshot() == ["pause", "resume"])

        registry.cancelAll()
        #expect(h1.snapshot() == ["pause", "resume", "cancel"])
        #expect(h2.snapshot() == ["pause", "resume", "cancel"])

        // Late registration after cancellation immediately cancels the handle
        registry.register(h3, key: 3)
        #expect(h3.snapshot() == ["cancel"])
    }

    @Test("runTrackedSubprocess registers a subprocess in processRegistry during execution and unregisters it on completion")
    func runTrackedSubprocessRegistersAndUnregistersSingleProcess() async {
        let pausedIDs = LockedEventLog<ObjectIdentifier>()
        let cancelledIDs = LockedEventLog<ObjectIdentifier>()
        let registry = ActiveTransferRegistry<ObjectIdentifier, Process>(
            retainOnPause: true,
            onCancel: { cancelledIDs.append(ObjectIdentifier($0)) },
            onPause: { pausedIDs.append(ObjectIdentifier($0)) }
        )

        let createdID = await PasteRoutingService.runTrackedSubprocess(
            processRegistry: registry,
            taskItem: nil
        ) { onProcessCreated in
            let proc = Process()
            let procID = ObjectIdentifier(proc)
            onProcessCreated(proc)
            registry.pauseAll()
            registry.resumeAll()
            return procID
        }

        #expect(pausedIDs.snapshot() == [createdID])

        registry.cancelAll()
        #expect(cancelledIDs.snapshot().isEmpty)
    }

    @Test("runTrackedSubprocess unregisters previous subprocess before registering replacement and cleans up the final process")
    func runTrackedSubprocessReplacesPreviousProcessSequentially() async {
        let pausedIDs = LockedEventLog<ObjectIdentifier>()
        let cancelledIDs = LockedEventLog<ObjectIdentifier>()
        let registry = ActiveTransferRegistry<ObjectIdentifier, Process>(
            retainOnPause: true,
            onCancel: { cancelledIDs.append(ObjectIdentifier($0)) },
            onPause: { pausedIDs.append(ObjectIdentifier($0)) }
        )

        let createdIDs = await PasteRoutingService.runTrackedSubprocess(
            processRegistry: registry,
            taskItem: nil
        ) { onProcessCreated in
            let first = Process()
            let firstID = ObjectIdentifier(first)
            onProcessCreated(first)
            registry.pauseAll()
            registry.resumeAll()

            let second = Process()
            let secondID = ObjectIdentifier(second)
            onProcessCreated(second)
            registry.pauseAll()
            registry.resumeAll()

            // Re-registering the same process verifies the previous key is unregistered before re-registering.
            onProcessCreated(second)
            registry.pauseAll()
            registry.resumeAll()

            return [firstID, secondID]
        }

        #expect(createdIDs.count == 2)
        #expect(pausedIDs.snapshot() == [createdIDs[0], createdIDs[1], createdIDs[1]])

        registry.cancelAll()
        #expect(cancelledIDs.snapshot().isEmpty)
    }

    @Test("runTrackedSubprocess binds subprocess to taskItem with cancelAndResume when processRegistry is nil")
    func runTrackedSubprocessFallsBackToTaskItemBindSubprocess() async throws {
        let taskItem = TaskQueue.TaskItem(
            kind: .download,
            title: "Tracked Subprocess Fallback",
            destination: URL(fileURLWithPath: NSTemporaryDirectory())
        )

        let expectedProcessID = await PasteRoutingService.runTrackedSubprocess(
            processRegistry: nil,
            taskItem: taskItem
        ) { onProcessCreated in
            let proc = Process()
            onProcessCreated(proc)
            return ObjectIdentifier(proc)
        }

        let boundProcess = try #require(taskItem.activeProcess)
        #expect(ObjectIdentifier(boundProcess) == expectedProcessID)
        #expect(taskItem.subprocessPauseMode == .cancelAndResume)

        let nilFallbackResult = await PasteRoutingService.runTrackedSubprocess(
            processRegistry: nil,
            taskItem: nil
        ) { onProcessCreated in
            onProcessCreated(Process())
            return "ok"
        }
        #expect(nilFallbackResult == "ok")
    }

    @Test("downloadWebDAVBatch runs bounded concurrent downloads, reuses pooled session, and is faster than sequential")
    func webDAVBatchDownloadConcurrencyAndSpeedup() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dl-batch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = RemotePasteLoopbackWebDAVServer(responseDelayMs: 60)
        let port = try await server.start()
        defer { server.stop() }

        let sessionCreated = ConcurrencyTracker()
        let pool = WebDAVSessionPool(
            idleTimeout: 120,
            sessionFactory: { _, tailscaleRoute, delegate in
                _ = sessionCreated.enter()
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

        func makeItems(prefix: String) -> [NetworkService.WebDAVDownloadItem] {
            (0..<8).map { idx in
                let dest = dir.appendingPathComponent("\(prefix)-\(idx).txt")
                return NetworkService.WebDAVDownloadItem(
                    remotePath: "/files/item-\(idx).txt",
                    localURL: dest,
                    byteSize: Int64("payload:/files/item-\(idx).txt".utf8.count)
                )
            }
        }

        // Baseline: sequential (maxConcurrency: 1)
        let seqItems = makeItems(prefix: "seq")
        let seqStart = ContinuousClock.now
        let seqResult = await NetworkService.downloadWebDAVBatch(
            items: seqItems,
            config: config,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 1,
            taskItem: nil,
            sessionPool: pool
        )
        let seqDuration = ContinuousClock.now - seqStart
        guard case .success = seqResult else {
            Issue.record("Expected sequential WebDAV batch download to succeed")
            return
        }

        // Parallel: maxConcurrency: 4
        let parItems = makeItems(prefix: "par")
        let progressEvents = LockedEventLog<(Double, Int64, Int64)>()
        let parStart = ContinuousClock.now
        let parResult = await NetworkService.downloadWebDAVBatch(
            items: parItems,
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
        let parDuration = ContinuousClock.now - parStart
        guard case .success = parResult else {
            Issue.record("Expected concurrent WebDAV batch download to succeed")
            return
        }

        #expect(sessionCreated.totalValue == 1)
        #expect(server.concurrencyTracker.peakValue >= 2)
        #expect(server.concurrencyTracker.peakValue <= 4)
        #expect(parDuration < seqDuration)

        for (idx, item) in parItems.enumerated() {
            let content = try String(contentsOf: item.localURL, encoding: .utf8)
            #expect(content == "payload:/files/item-\(idx).txt")
        }

        let events = progressEvents.snapshot()
        #expect(!events.isEmpty)
        var lastBytes: Int64 = -1
        var lastRatio = -1.0
        for (ratio, done, _) in events {
            #expect(done >= lastBytes)
            #expect(ratio >= lastRatio)
            lastBytes = done
            lastRatio = ratio
        }
        #expect(events.last?.0 == 1.0)
    }

    @Test("downloadWebDAVDirectory separates traversal from parallel download and prevents cycles")
    func webDAVDirectoryDownloadSeparatesTraversalAndProtectsCycles() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dir-dl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = RemotePasteLoopbackWebDAVServer(
            responseDelayMs: 40,
            propfindResponses: [
                "/root": [
                    .init(href: "/root/", isCollection: true, size: 0),
                    .init(href: "/root/sub/", isCollection: true, size: 0),
                    .init(href: "/root/a.txt", isCollection: false, size: 19),
                    .init(href: "/root/b.txt", isCollection: false, size: 19),
                ],
                "/root/sub": [
                    .init(href: "/root/sub/", isCollection: true, size: 0),
                    .init(href: "/root/", isCollection: true, size: 0),
                    .init(href: "/root/sub/c.txt", isCollection: false, size: 23),
                    .init(href: "/root/sub/d.txt", isCollection: false, size: 23),
                ],
            ]
        )
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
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

        let destDir = dir.appendingPathComponent("downloaded-root", isDirectory: true)
        let taskItem = TaskQueue.TaskItem(kind: .download, title: "DAV Dir", destination: destDir)
        let result = await PasteRoutingService.downloadWebDAVDirectory(
            config: config,
            remotePath: "/root",
            password: "secret",
            tailscaleRoute: nil,
            destinationDir: destDir,
            taskItem: taskItem,
            maxConcurrency: 4,
            sessionPool: pool,
            onProgress: { _, _, _ in }
        )
        guard case .success = result else {
            Issue.record("Expected downloadWebDAVDirectory to succeed despite self/parent cycle href")
            return
        }

        let fileA = try String(contentsOf: destDir.appendingPathComponent("a.txt"), encoding: .utf8)
        let fileB = try String(contentsOf: destDir.appendingPathComponent("b.txt"), encoding: .utf8)
        let fileC = try String(contentsOf: destDir.appendingPathComponent("sub/c.txt"), encoding: .utf8)
        let fileD = try String(contentsOf: destDir.appendingPathComponent("sub/d.txt"), encoding: .utf8)
        #expect(fileA == "payload:/root/a.txt")
        #expect(fileB == "payload:/root/b.txt")
        #expect(fileC == "payload:/root/sub/c.txt")
        #expect(fileD == "payload:/root/sub/d.txt")
        #expect(server.concurrencyTracker.peakValue >= 2)
    }

    @Test("moveRemoteItemsBatch and deleteRemoteItemsBatch execute concurrently on WebDAV and report partial failures")
    func webDAVMoveAndDeleteBatchesConcurrencyAndPartialFailure() async throws {
        let server = RemotePasteLoopbackWebDAVServer(responseDelayMs: 50, failPathSubstring: "fail-item")
        let port = try await server.start()
        defer { server.stop() }

        let config = ServerConnectionConfig(
            name: "Local DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        let moveTargets = (0..<6).map { idx -> PasteRoutingService.RemoteMoveTarget in
            let name = idx == 2 ? "fail-item.txt" : "item-\(idx).txt"
            return PasteRoutingService.RemoteMoveTarget(
                fromPath: "/src/\(name)",
                toPath: "/dst/\(name)",
                name: name
            )
        }

        let moveResult = await PasteRoutingService.moveRemoteItemsBatch(
            config: config,
            targets: moveTargets,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 4
        )
        #expect(!moveResult.wasCancelled)
        #expect(moveResult.succeededCount == 5)
        #expect(moveResult.failures.count == 1)
        #expect(moveResult.failures.first?.name == "fail-item.txt")
        #expect(server.concurrencyTracker.peakValue >= 2)
        #expect(server.concurrencyTracker.peakValue <= 4)

        let deleteTargets = (0..<6).map { idx -> PasteRoutingService.RemoteDeleteTarget in
            let name = idx == 4 ? "fail-item-del.txt" : "del-\(idx).txt"
            return PasteRoutingService.RemoteDeleteTarget(
                remotePath: "/dst/\(name)",
                isDirectory: false,
                isSymlink: false,
                name: name
            )
        }

        let deleteResult = await PasteRoutingService.deleteRemoteItemsBatch(
            config: config,
            targets: deleteTargets,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 4
        )
        #expect(!deleteResult.wasCancelled)
        #expect(deleteResult.succeededCount == 5)
        #expect(deleteResult.failures.count == 1)
        #expect(deleteResult.failures.first?.name == "fail-item-del.txt")
    }

    @Test("downloadWebDAVBatch stops immediately when cancelled via taskItem.cancelHook")
    func webDAVBatchDownloadCancelHookCancelsInFlightTasks() async throws {
        let dir = try makeTempDir(prefix: "gotoo-webdav-dl-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = RemotePasteLoopbackWebDAVServer(responseDelayMs: 4000)
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 60)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Slow DAV",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "u",
            basePath: "/",
            useTLS: false
        )

        let items = (0..<8).map { idx in
            NetworkService.WebDAVDownloadItem(
                remotePath: "/slow-\(idx).bin",
                localURL: dir.appendingPathComponent("slow-\(idx).bin"),
                byteSize: 1024
            )
        }

        let taskItem = TaskQueue.TaskItem(kind: .download, title: "Cancel DAV DL", destination: dir)
        let startedAt = Date()
        let job = Task {
            await NetworkService.downloadWebDAVBatch(
                items: items,
                config: config,
                password: "p",
                maxConcurrency: 4,
                taskItem: taskItem,
                sessionPool: pool
            )
        }

        try await Task.sleep(for: .milliseconds(150))
        taskItem.isCancelled = true
        taskItem.cancelHook?()

        let result = await job.value
        let elapsed = Date().timeIntervalSince(startedAt)
        if case .success = result {
            Issue.record("Expected cancelled WebDAV download batch to fail")
        }
        #expect(elapsed < 2.5)
    }

    @Test("copyRemoteItemsBatch runs bounded concurrent WebDAV COPY, beats sequential, reports monotonic progress, and falls back on HTTP 405")
    func webDAVCopyBatchConcurrencySpeedupAnd405Fallback() async throws {
        let server = RemotePasteLoopbackWebDAVServer(responseDelayMs: 60)
        let port = try await server.start()
        defer { server.stop() }

        let pool = WebDAVSessionPool(idleTimeout: 120)
        defer { pool.invalidateAll() }

        let config = ServerConnectionConfig(
            name: "Local DAV Copy",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        func makeTargets(prefix: String, count: Int) -> [PasteRoutingService.RemoteCopyTarget] {
            (0..<count).map { idx in
                let name = "\(prefix)-\(idx).txt"
                return PasteRoutingService.RemoteCopyTarget(
                    fromPath: "/src/\(name)",
                    toPath: "/dst/\(name)",
                    overwrite: false,
                    name: name
                )
            }
        }

        // Baseline: sequential (maxConcurrency: 1)
        let seqTargets = makeTargets(prefix: "seq", count: 8)
        let seqStart = ContinuousClock.now
        let seqResult = await PasteRoutingService.copyRemoteItemsBatch(
            config: config,
            targets: seqTargets,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 1,
            taskItem: nil,
            webdavSessionPool: pool
        )
        let seqDuration = ContinuousClock.now - seqStart
        #expect(!seqResult.wasCancelled)
        #expect(seqResult.succeededCount == 8)
        #expect(seqResult.failures.isEmpty)
        #expect(seqResult.unsupportedIndices.isEmpty)

        // Parallel: maxConcurrency: 4
        let parServer = RemotePasteLoopbackWebDAVServer(responseDelayMs: 60)
        let parPort = try await parServer.start()
        defer { parServer.stop() }

        let parConfig = ServerConnectionConfig(
            name: "Local DAV Copy Parallel",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(parPort),
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        let parTargets = makeTargets(prefix: "par", count: 8)
        let progressEvents = LockedEventLog<(Double, Int64, Int64)>()
        let parStart = ContinuousClock.now
        let parResult = await PasteRoutingService.copyRemoteItemsBatch(
            config: parConfig,
            targets: parTargets,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 4,
            taskItem: nil,
            webdavSessionPool: pool,
            onProgress: { ratio, done, total in
                progressEvents.append((ratio, done, total))
            }
        )
        let parDuration = ContinuousClock.now - parStart
        #expect(!parResult.wasCancelled)
        #expect(parResult.succeededCount == 8)
        #expect(parResult.failures.isEmpty)
        #expect(parResult.unsupportedIndices.isEmpty)
        #expect(parServer.concurrencyTracker.peakValue >= 2)
        #expect(parServer.concurrencyTracker.peakValue <= 4)
        #expect(parDuration < seqDuration)

        let events = progressEvents.snapshot()
        #expect(!events.isEmpty)
        var lastDone: Int64 = -1
        var lastRatio = -1.0
        for (ratio, done, _) in events {
            #expect(done >= lastDone)
            #expect(ratio >= lastRatio)
            lastDone = done
            lastRatio = ratio
        }
        #expect(events.last?.0 == 1.0)

        // HTTP 405 fallback: stops enqueueing new items and never duplicates already-succeeded items
        let fallbackServer = RemotePasteLoopbackWebDAVServer(
            responseDelayMs: 30,
            unsupportedCopyPathSubstring: "unsupported-2"
        )
        let fallbackPort = try await fallbackServer.start()
        defer { fallbackServer.stop() }

        let fallbackConfig = ServerConnectionConfig(
            name: "Local DAV 405",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(fallbackPort),
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        let fallbackTargets = (0..<8).map { idx -> PasteRoutingService.RemoteCopyTarget in
            let name = idx == 2 ? "unsupported-2.txt" : "item-\(idx).txt"
            return PasteRoutingService.RemoteCopyTarget(
                fromPath: "/src/\(name)",
                toPath: "/dst/\(name)",
                overwrite: false,
                name: name
            )
        }
        let fallbackResult = await PasteRoutingService.copyRemoteItemsBatch(
            config: fallbackConfig,
            targets: fallbackTargets,
            password: "secret",
            tailscaleRoute: nil,
            maxConcurrency: 4,
            taskItem: nil,
            webdavSessionPool: pool
        )
        #expect(!fallbackResult.wasCancelled)
        #expect(fallbackResult.failures.isEmpty)
        #expect(fallbackResult.unsupportedIndices.contains(2))
        #expect(fallbackResult.unsupportedIndices == fallbackResult.unsupportedIndices.sorted())
        #expect(Set(fallbackResult.unsupportedIndices).count == fallbackResult.unsupportedIndices.count)
        #expect(fallbackResult.succeededCount + fallbackResult.unsupportedIndices.count == fallbackTargets.count)
        let copiedCount = fallbackServer.copyPaths.snapshot().count
        #expect(copiedCount == fallbackResult.succeededCount)
        #expect(fallbackResult.unsupportedIndices.contains(7))
    }
}
