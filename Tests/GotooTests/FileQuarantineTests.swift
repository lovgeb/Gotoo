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

    private func makeCanaryZip(in dir: URL, name: String = "canary.zip") throws -> URL {
        let fm = FileManager.default
        let srcDir = dir.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        let subDir = srcDir.appendingPathComponent("payload", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        let canaryFile = subDir.appendingPathComponent("canary.txt")
        try Data("inert-canary-payload".utf8).write(to: canaryFile)

        let zipURL = dir.appendingPathComponent(name)
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "payload"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)
        return zipURL
    }

    private func setRawQuarantineAttribute(_ value: String, at url: URL) {
        let data = Data(value.utf8)
        let rc = data.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return setxattr(url.path, FileQuarantine.attributeName, base, data.count, 0, XATTR_NOFOLLOW)
        }
        #expect(rc == 0)
    }

    @Test("Extracting a quarantined zip propagates com.apple.quarantine across all extraction paths")
    func quarantinedArchiveExtractionPropagatesQuarantine() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeCanaryZip(in: dir, name: "quarantined.zip")
        let originalQuarantine = "0081;65a1b2c3;Safari;12345678-1234-1234-1234-1234567890AB"
        setRawQuarantineAttribute(originalQuarantine, at: zipURL)
        #expect(FileQuarantine.hasQuarantineAttribute(at: zipURL))

        // 1. FileService.extract
        let fileServiceDest = dir.appendingPathComponent("out-fileservice", isDirectory: true)
        let fsResult = FileService.extract(FileService.makeEntry(for: zipURL), to: fileServiceDest)
        guard case .success = fsResult else {
            Issue.record("Expected FileService.extract to succeed")
            return
        }
        let fsDir = fileServiceDest.appendingPathComponent("payload", isDirectory: true)
        let fsFile = fsDir.appendingPathComponent("canary.txt")
        #expect(FileQuarantine.hasQuarantineAttribute(at: fsDir))
        #expect(FileQuarantine.readQuarantineAttribute(at: fsDir) == originalQuarantine)
        #expect(FileQuarantine.hasQuarantineAttribute(at: fsFile))
        #expect(FileQuarantine.readQuarantineAttribute(at: fsFile) == originalQuarantine)

        // 2. ArchiveBrowseService.extractSelected
        let selectedDest = dir.appendingPathComponent("out-selected", isDirectory: true)
        let selResult = ArchiveBrowseService.extractSelected(["payload/canary.txt"], from: zipURL, to: selectedDest)
        guard case .success = selResult else {
            Issue.record("Expected ArchiveBrowseService.extractSelected to succeed")
            return
        }
        let selDir = selectedDest.appendingPathComponent("payload", isDirectory: true)
        let selFile = selDir.appendingPathComponent("canary.txt")
        #expect(FileQuarantine.hasQuarantineAttribute(at: selDir))
        #expect(FileQuarantine.readQuarantineAttribute(at: selDir) == originalQuarantine)
        #expect(FileQuarantine.hasQuarantineAttribute(at: selFile))
        #expect(FileQuarantine.readQuarantineAttribute(at: selFile) == originalQuarantine)

        // 3. ArchiveBrowseService.extractMember
        let memberDest = dir.appendingPathComponent("out-member/canary.txt")
        let memberResult = ArchiveBrowseService.extractMember("payload/canary.txt", from: zipURL, toExactURL: memberDest)
        guard case .success(let extractedMemberURL) = memberResult else {
            Issue.record("Expected ArchiveBrowseService.extractMember to succeed")
            return
        }
        #expect(FileQuarantine.hasQuarantineAttribute(at: extractedMemberURL))
        #expect(FileQuarantine.readQuarantineAttribute(at: extractedMemberURL) == originalQuarantine)

        // 4. ArchivePreviewCache.materializeAsync
        let cacheDir = dir.appendingPathComponent("preview-cache", isDirectory: true)
        let cache = ArchivePreviewCache(rootDirectory: cacheDir, maxCacheBytes: 4 * 1024 * 1024)
        let previewResult = await cache.materializeAsync(entryPath: "payload/canary.txt", in: zipURL, sessionID: UUID())
        guard case .success(let previewFileURL) = previewResult else {
            Issue.record("Expected ArchivePreviewCache.materializeAsync to succeed")
            return
        }
        #expect(FileQuarantine.hasQuarantineAttribute(at: previewFileURL))
        #expect(FileQuarantine.readQuarantineAttribute(at: previewFileURL) == originalQuarantine)
        #expect(FileQuarantine.hasQuarantineAttribute(at: previewFileURL.deletingLastPathComponent()))

        // 5. SystemAppInstallerBackend.extractZipArchive
        let installerDest = dir.appendingPathComponent("out-installer", isDirectory: true)
        try FileManager.default.createDirectory(at: installerDest, withIntermediateDirectories: true)
        let backend = SystemAppInstallerBackend()
        try await backend.extractZipArchive(at: zipURL, to: installerDest)
        let installerDir = installerDest.appendingPathComponent("payload", isDirectory: true)
        let installerFile = installerDir.appendingPathComponent("canary.txt")
        #expect(FileQuarantine.hasQuarantineAttribute(at: installerDir))
        #expect(FileQuarantine.readQuarantineAttribute(at: installerDir) == originalQuarantine)
        #expect(FileQuarantine.hasQuarantineAttribute(at: installerFile))
        #expect(FileQuarantine.readQuarantineAttribute(at: installerFile) == originalQuarantine)
    }

    @Test("Extracting an unquarantined zip leaves extracted files unquarantined and retroactive quarantine applies on cache hit")
    func unquarantinedArchiveStaysUnquarantinedAndCacheHitPropagatesLaterQuarantine() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeCanaryZip(in: dir, name: "local.zip")
        #expect(rawQuarantineAttributeLength(at: zipURL) == -1)
        #expect(FileQuarantine.hasQuarantineAttribute(at: zipURL) == false)

        // FileService.extract
        let fileServiceDest = dir.appendingPathComponent("out-fileservice", isDirectory: true)
        guard case .success = FileService.extract(FileService.makeEntry(for: zipURL), to: fileServiceDest) else {
            Issue.record("Expected FileService.extract to succeed for local zip")
            return
        }
        #expect(rawQuarantineAttributeLength(at: fileServiceDest.appendingPathComponent("payload/canary.txt")) == -1)
        #expect(rawQuarantineAttributeLength(at: fileServiceDest.appendingPathComponent("payload")) == -1)

        // ArchiveBrowseService.extractSelected
        let selectedDest = dir.appendingPathComponent("out-selected", isDirectory: true)
        guard case .success = ArchiveBrowseService.extractSelected(["payload/canary.txt"], from: zipURL, to: selectedDest) else {
            Issue.record("Expected ArchiveBrowseService.extractSelected to succeed for local zip")
            return
        }
        #expect(rawQuarantineAttributeLength(at: selectedDest.appendingPathComponent("payload/canary.txt")) == -1)

        // ArchiveBrowseService.extractMember
        let memberDest = dir.appendingPathComponent("out-member/canary.txt")
        guard case .success(let extractedMemberURL) = ArchiveBrowseService.extractMember("payload/canary.txt", from: zipURL, toExactURL: memberDest)
        else {
            Issue.record("Expected ArchiveBrowseService.extractMember to succeed for local zip")
            return
        }
        #expect(rawQuarantineAttributeLength(at: extractedMemberURL) == -1)

        // SystemAppInstallerBackend.extractZipArchive
        let installerDest = dir.appendingPathComponent("out-installer", isDirectory: true)
        try FileManager.default.createDirectory(at: installerDest, withIntermediateDirectories: true)
        try await SystemAppInstallerBackend().extractZipArchive(at: zipURL, to: installerDest)
        #expect(rawQuarantineAttributeLength(at: installerDest.appendingPathComponent("payload/canary.txt")) == -1)

        // ArchivePreviewCache.materializeAsync (initial cache fill unquarantined)
        let cacheDir = dir.appendingPathComponent("preview-cache", isDirectory: true)
        let cache = ArchivePreviewCache(rootDirectory: cacheDir, maxCacheBytes: 4 * 1024 * 1024)
        let sessionID = UUID()
        guard case .success(let cachedFile) = await cache.materializeAsync(entryPath: "payload/canary.txt", in: zipURL, sessionID: sessionID) else {
            Issue.record("Expected ArchivePreviewCache.materializeAsync to succeed for local zip")
            return
        }
        #expect(rawQuarantineAttributeLength(at: cachedFile) == -1)

        // Archive gains quarantine after caching; cache hit must propagate quarantine retroactively
        let lateQuarantine = "0081;65a1b2c3;Chrome;87654321-4321-4321-4321-210987654321"
        setRawQuarantineAttribute(lateQuarantine, at: zipURL)
        guard case .success(let recheckedFile) = await cache.materializeAsync(entryPath: "payload/canary.txt", in: zipURL, sessionID: sessionID) else {
            Issue.record("Expected ArchivePreviewCache.materializeAsync cache hit to propagate quarantine")
            return
        }
        #expect(recheckedFile == cachedFile)
        #expect(FileQuarantine.hasQuarantineAttribute(at: recheckedFile))
        #expect(FileQuarantine.readQuarantineAttribute(at: recheckedFile) == lateQuarantine)
    }

    @Test("FileQuarantine.propagate skips symlinks safely, handles malformed attributes, and fails closed on missing targets")
    func propagateSkipsSymlinksAndHandlesEdgeCases() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceArchive = dir.appendingPathComponent("downloaded.zip")
        try Data("zip-bytes".utf8).write(to: sourceArchive)
        let originalQuarantine = "0081;65a1b2c3;Safari;12345678-1234-1234-1234-1234567890AB"
        setRawQuarantineAttribute(originalQuarantine, at: sourceArchive)

        let stagingDir = dir.appendingPathComponent("staging", isDirectory: true)
        let nestedDir = stagingDir.appendingPathComponent("Sample.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let topFile = stagingDir.appendingPathComponent("canary.txt")
        let nestedFile = nestedDir.appendingPathComponent("Sample")
        try Data("canary".utf8).write(to: topFile)
        try Data("#!/bin/sh\n".utf8).write(to: nestedFile)

        // Outside targets that must NEVER be tagged via symlinks
        let outsideDir = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outsideFile = dir.appendingPathComponent("outside-file.txt")
        let outsideNestedFile = outsideDir.appendingPathComponent("outside-nested.txt")
        try Data("outside".utf8).write(to: outsideFile)
        try Data("outside-nested".utf8).write(to: outsideNestedFile)

        let fileSymlink = stagingDir.appendingPathComponent("link-to-file")
        let dirSymlink = stagingDir.appendingPathComponent("link-to-dir")
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: outsideFile)
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: outsideDir)

        let propagateResult = FileQuarantine.propagate(from: sourceArchive, to: stagingDir)
        guard case .success = propagateResult else {
            Issue.record("Expected FileQuarantine.propagate to succeed while skipping symlinks")
            return
        }

        #expect(FileQuarantine.readQuarantineAttribute(at: stagingDir) == originalQuarantine)
        #expect(FileQuarantine.readQuarantineAttribute(at: stagingDir.appendingPathComponent("Sample.app")) == originalQuarantine)
        #expect(FileQuarantine.readQuarantineAttribute(at: topFile) == originalQuarantine)
        #expect(FileQuarantine.readQuarantineAttribute(at: nestedFile) == originalQuarantine)
        #expect(rawQuarantineAttributeLength(at: outsideFile) == -1)
        #expect(rawQuarantineAttributeLength(at: outsideDir) == -1)
        #expect(rawQuarantineAttributeLength(at: outsideNestedFile) == -1)
        #expect(rawQuarantineAttributeLength(at: fileSymlink) == -1)
        #expect(rawQuarantineAttributeLength(at: dirSymlink) == -1)

        // Malformed source quarantine attribute must fall back cleanly instead of dropping quarantine
        let malformedArchive = dir.appendingPathComponent("malformed.zip")
        try Data("zip-bytes".utf8).write(to: malformedArchive)
        setRawQuarantineAttribute("malformed-quarantine-value", at: malformedArchive)

        let fallbackFile = dir.appendingPathComponent("fallback.txt")
        try Data("fallback".utf8).write(to: fallbackFile)
        guard case .success = FileQuarantine.propagate(from: malformedArchive, to: fallbackFile) else {
            Issue.record("Expected FileQuarantine.propagate to fall back cleanly on malformed source attribute")
            return
        }
        #expect(FileQuarantine.hasQuarantineAttribute(at: fallbackFile))
        #expect((FileQuarantine.readQuarantineAttribute(at: fallbackFile) ?? "").contains(FileQuarantine.agentName))

        // Missing extracted target must fail closed
        let missingTarget = dir.appendingPathComponent("does-not-exist")
        if case .success = FileQuarantine.propagate(from: sourceArchive, to: missingTarget) {
            Issue.record("Expected FileQuarantine.propagate to fail closed on missing target")
        }
    }
}
