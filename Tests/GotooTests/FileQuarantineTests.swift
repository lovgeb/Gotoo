import Darwin
import Foundation
import Network
import Testing
@testable import GotooCore

private final class LoopbackHTTPFileServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gotoo.test.quarantine.http")
    private let lock = NSLock()
    private let payload: Data
    private var listener: NWListener?

    init(payload: Data) {
        self.payload = payload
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
        let body = payload
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(body)
            connection.send(
                content: response,
                completion: .contentProcessed { _ in
                    connection.cancel()
                })
        }
    }
}

private final class MockCloudDownloadProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let payload = Data("cloud-payload".utf8)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(payload.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("FileQuarantine & Remote/Cloud Download Quarantine")
struct FileQuarantineTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-quarantine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func rawQuarantineAttributeLength(at url: URL) -> Int {
        getxattr(url.path, FileQuarantine.attributeName, nil, 0, 0, XATTR_NOFOLLOW)
    }

    @Test("sanitizeSourceURL and sanitizeOriginURL strip credentials, query secrets, fragments, and reject file URLs")
    func urlSanitization() {
        let sensitive = URL(string: "https://alice:supersecret@cdn.example.com:8443/downloads/app.command?token=ya29.abc&auth_key=xyz#access_token=123")!
        let cleanSource = FileQuarantine.sanitizeSourceURL(sensitive)
        #expect(cleanSource?.absoluteString == "https://cdn.example.com:8443/downloads/app.command")
        #expect(cleanSource?.absoluteString.contains("supersecret") == false)
        #expect(cleanSource?.absoluteString.contains("alice") == false)
        #expect(cleanSource?.absoluteString.contains("token") == false)
        #expect(cleanSource?.absoluteString.contains("auth_key") == false)
        #expect(cleanSource?.absoluteString.contains("123") == false)

        let cleanOrigin = FileQuarantine.sanitizeOriginURL(sensitive)
        #expect(cleanOrigin?.absoluteString == "https://cdn.example.com:8443")

        let localFile = URL(fileURLWithPath: "/tmp/local-file.txt")
        #expect(FileQuarantine.sanitizeSourceURL(localFile) == nil)
        #expect(FileQuarantine.sanitizeOriginURL(localFile) == nil)
        #expect(FileQuarantine.sanitizeSourceURL(nil) == nil)
    }

    @Test("FileQuarantine.apply sets com.apple.quarantine with agent metadata and local file creation remains unquarantined")
    func singleFileQuarantineAndLocalFileUnquarantined() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Local file creation must remain unquarantined
        let localFile = dir.appendingPathComponent("local-note.txt")
        try Data("local content".utf8).write(to: localFile)
        #expect(rawQuarantineAttributeLength(at: localFile) == -1)
        #expect(FileQuarantine.hasQuarantineAttribute(at: localFile) == false)

        // Apply quarantine to a downloaded file
        let remoteFile = dir.appendingPathComponent("remote-script.command")
        try Data("#!/bin/sh\necho hello\n".utf8).write(to: remoteFile)
        let source = URL(string: "https://user:pass@dav.example.com/share/remote-script.command?sig=secret")!
        let result = FileQuarantine.apply(to: remoteFile, sourceURL: source)
        guard case .success = result else {
            Issue.record("Expected FileQuarantine.apply to succeed")
            return
        }

        #expect(rawQuarantineAttributeLength(at: remoteFile) > 0)
        #expect(FileQuarantine.hasQuarantineAttribute(at: remoteFile))
        let attrValue = FileQuarantine.readQuarantineAttribute(at: remoteFile) ?? ""
        #expect(!attrValue.isEmpty)
        #expect(attrValue.contains(FileQuarantine.agentName))

        // Local file must still be untouched
        #expect(rawQuarantineAttributeLength(at: localFile) == -1)
    }

    @Test("FileQuarantine.apply tags recursive directory trees without following symlinks")
    func recursiveDirectorySkipsSymlinks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let downloadedTree = dir.appendingPathComponent("sftp-tree", isDirectory: true)
        let nestedDir = downloadedTree.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let topFile = downloadedTree.appendingPathComponent("readme.txt")
        let nestedFile = nestedDir.appendingPathComponent("payload.command")
        try Data("top".utf8).write(to: topFile)
        try Data("nested".utf8).write(to: nestedFile)

        // Outside targets that must NEVER be quarantined through symlinks
        let outsideDir = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outsideFile = dir.appendingPathComponent("outside-secret.txt")
        let outsideNestedFile = outsideDir.appendingPathComponent("outside-nested.txt")
        try Data("outside".utf8).write(to: outsideFile)
        try Data("outside nested".utf8).write(to: outsideNestedFile)

        let fileSymlink = downloadedTree.appendingPathComponent("link-to-file")
        let dirSymlink = downloadedTree.appendingPathComponent("link-to-dir")
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: outsideFile)
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: outsideDir)

        let sftpSource = URL(string: "sftp://files.example.com:22/srv/sftp-tree")!
        let result = FileQuarantine.apply(to: downloadedTree, sourceURL: sftpSource)
        guard case .success = result else {
            Issue.record("Expected recursive FileQuarantine.apply to succeed")
            return
        }

        #expect(rawQuarantineAttributeLength(at: topFile) > 0)
        #expect(rawQuarantineAttributeLength(at: nestedFile) > 0)
        #expect(rawQuarantineAttributeLength(at: outsideFile) == -1)
        #expect(rawQuarantineAttributeLength(at: outsideNestedFile) == -1)
    }

    @Test("FileQuarantine.ensureQuarantined retroactively tags legacy cached files and fails closed on symlinks or missing files")
    func ensureQuarantinedRetroactiveAndFailClosed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Legacy cached file without quarantine attribute
        let legacyCached = dir.appendingPathComponent("legacy-cached.pdf")
        try Data("pdf bytes".utf8).write(to: legacyCached)
        #expect(rawQuarantineAttributeLength(at: legacyCached) == -1)

        let res = FileQuarantine.ensureQuarantined(
            at: legacyCached,
            sourceURL: URL(string: "https://www.googleapis.com/drive/v3/files/abc?alt=media")
        )
        guard case .success = res else {
            Issue.record("Expected ensureQuarantined to retroactively tag legacy cached file")
            return
        }
        #expect(rawQuarantineAttributeLength(at: legacyCached) > 0)

        // Missing file must fail closed
        let missing = dir.appendingPathComponent("does-not-exist.txt")
        if case .success = FileQuarantine.ensureQuarantined(at: missing) {
            Issue.record("Expected ensureQuarantined to fail closed on missing file")
        }

        // Symlink must fail closed without quarantining its target
        let targetFile = dir.appendingPathComponent("local-target.txt")
        try Data("local".utf8).write(to: targetFile)
        let symlink = dir.appendingPathComponent("cached-symlink.txt")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: targetFile)

        if case .success = FileQuarantine.ensureQuarantined(at: symlink) {
            Issue.record("Expected ensureQuarantined to fail closed on symlink")
        }
        #expect(rawQuarantineAttributeLength(at: targetFile) == -1)
    }

    @Test("NetworkService.downloadWebDAVStreaming sets com.apple.quarantine before returning success")
    func webDAVDownloadSetsQuarantine() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = LoopbackHTTPFileServer(payload: Data("webdav-payload".utf8))
        let port = try await server.start()
        defer { server.stop() }

        let config = ServerConnectionConfig(
            name: "Local WebDAV Test",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(port),
            username: "tester",
            basePath: "/",
            useTLS: false
        )
        let dest = dir.appendingPathComponent("downloaded-webdav.txt")
        let result = await NetworkService.downloadWebDAV(
            config: config,
            remotePath: "/downloaded-webdav.txt",
            password: "secret-password",
            to: dest
        )
        guard case .success = result else {
            Issue.record("Expected WebDAV download to succeed")
            return
        }

        #expect(rawQuarantineAttributeLength(at: dest) > 0)
        #expect(FileQuarantine.hasQuarantineAttribute(at: dest))
        let attr = FileQuarantine.readQuarantineAttribute(at: dest) ?? ""
        #expect(attr.contains(FileQuarantine.agentName))
    }

    @Test("URLSessionCloudTransport.download sets com.apple.quarantine on downloaded cloud files")
    func cloudTransportDownloadSetsQuarantine() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockCloudDownloadProtocol.self]
        let transport = URLSessionCloudTransport(
            configuration: config,
            dnsResolver: { _ in ["93.184.216.34"] }
        )
        let url = URL(string: "https://cdn.example.com/cloud-file.bin?auth_key=secret-token")!
        let request = URLRequest(url: url, timeoutInterval: 10)
        let dest = dir.appendingPathComponent("downloaded-cloud.bin")

        let result = await transport.download(
            request,
            to: dest,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        guard case .success = result else {
            Issue.record("Expected URLSessionCloudTransport.download to succeed")
            return
        }

        #expect(rawQuarantineAttributeLength(at: dest) > 0)
        #expect(FileQuarantine.hasQuarantineAttribute(at: dest))
        let attr = FileQuarantine.readQuarantineAttribute(at: dest) ?? ""
        #expect(attr.contains(FileQuarantine.agentName))
    }
}
