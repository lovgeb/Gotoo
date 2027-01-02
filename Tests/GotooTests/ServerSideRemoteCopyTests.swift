import Foundation
import Network
import Testing
import os
@testable import GotooCore

@Suite("Server-Side WebDAV COPY and SSH cp Tests")
struct ServerSideRemoteCopyTests {

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeExecutableScript(in dir: URL, name: String, body: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: - 1. SSH Remote Copy Command Builder

    @Test("buildRemoteCopyCommand quotes spaces, single quotes, and leading dashes safely")
    func buildRemoteCopyCommandQuotingAndOverwrite() throws {
        let cmd = try NetworkService.buildRemoteCopyCommand(
            fromPath: "/srv/my 'configs'/app config.yml",
            toPath: "/srv/backup/-leading-dash copy.yml",
            overwrite: false
        ).get()
        #expect(
            cmd
                == "cp -Rp -- '/srv/my '\\''configs'\\''/app config.yml' '/srv/backup/-leading-dash copy.yml'"
        )

        let overwriteCmd = try NetworkService.buildRemoteCopyCommand(
            fromPath: "/srv/site",
            toPath: "/srv/site-backup",
            overwrite: true
        ).get()
        #expect(
            overwriteCmd
                == "rm -rf -- '/srv/site-backup' && cp -Rp -- '/srv/site' '/srv/site-backup'"
        )

        // Sibling directory with shared prefix must be allowed
        let siblingCmd = try NetworkService.buildRemoteCopyCommand(
            fromPath: "/srv/app",
            toPath: "/srv/app2",
            overwrite: false
        ).get()
        #expect(siblingCmd == "cp -Rp -- '/srv/app' '/srv/app2'")
    }

    @Test("buildRemoteCopyCommand rejects control characters, traversal, empty paths, and self/descendant nesting")
    func buildRemoteCopyCommandValidation() {
        let invalidPairs: [(String, String)] = [
            ("", "/dst/a"),
            ("/src/a", ""),
            ("   ", "/dst/a"),
            ("/src/../etc/passwd", "/dst/a"),
            ("/src/a", "/dst/../etc/passwd"),
            ("/src/bad\nname", "/dst/a"),
            ("/src/a", "/dst/bad\u{0000}name"),
            ("/src/a", "/dst/bad\u{007F}name"),
            ("/", "/backup"),
            ("/src/a", "/"),
            ("~", "~/backup"),
            ("/src/a", "~"),
            ("/srv/dir", "/srv/dir"),
            ("/srv/dir/", "/srv/dir"),
            ("/srv/dir", "/srv/dir/sub"),
            ("/srv/dir", "/srv/dir/sub/nested"),
            ("/srv//dir/", "/srv/dir//child"),
        ]

        for (src, dst) in invalidPairs {
            if case .success(let cmd) = NetworkService.buildRemoteCopyCommand(fromPath: src, toPath: dst) {
                Issue.record("Expected buildRemoteCopyCommand(\(src) -> \(dst)) to fail, got: \(cmd)")
            }
        }
    }

    // MARK: - 2. SSH Unsupported Error Classification & Execution

    @Test("isRemoteCopySSHUnsupportedError classifies SFTP-only, disabled-shell, and missing cp as fallback-eligible")
    func sshUnsupportedClassification() {
        let unsupportedSamples: [(stderr: String, stdout: String, exitCode: Int32)] = [
            ("This service allows sftp connections only.", "", 1),
            ("sftp-only account", "", 1),
            ("Shell access is not enabled on your account.", "", 1),
            ("Shell access is disabled", "", 1),
            ("This account is currently not available. /usr/sbin/nologin", "", 1),
            ("exec request failed on channel 0", "", 255),
            ("rssh: restricted shell", "", 1),
            ("scponly: command not allowed", "", 1),
            ("sh: cp: command not found", "", 127),
            ("", "sh: 1: cp: not found", 127),
        ]

        for sample in unsupportedSamples {
            #expect(
                NetworkService.isRemoteCopySSHUnsupportedError(
                    stderr: sample.stderr,
                    stdout: sample.stdout,
                    exitCode: sample.exitCode
                )
            )
        }

        // Genuine file/permission errors must NOT trigger fallback
        #expect(
            !NetworkService.isRemoteCopySSHUnsupportedError(
                stderr: "cp: /srv/missing.txt: No such file or directory",
                stdout: "",
                exitCode: 1
            )
        )
        #expect(
            !NetworkService.isRemoteCopySSHUnsupportedError(
                stderr: "cp: /srv/secret: Permission denied",
                stdout: "",
                exitCode: 1
            )
        )
    }

    @Test("copyRemoteSFTPUsingExecutable handles success, SFTP-only fallback, failure, and cancellation")
    func copyRemoteSFTPExecution() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-ssh-copy-test")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let config = ServerConnectionConfig(
            name: "Test SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 22,
            username: "deploy"
        )

        let capturedCommandURL = workDir.appendingPathComponent("captured-cmd.txt")
        let successScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-success.sh",
            body: """
                #!/bin/sh
                eval "last=\\${$#}"
                printf '%s' "$last" > '\(capturedCommandURL.path)'
                exit 0
                """
        )

        let okRes = await NetworkService.copyRemoteSFTPUsingExecutable(
            config: config,
            fromPath: "/srv/config.yml",
            toPath: "/srv/config copy.yml",
            overwrite: false,
            executableURL: successScript
        )
        if case .failure(let err) = okRes {
            Issue.record("Expected success from mock ssh, got: \(err)")
        }
        let captured = try String(contentsOf: capturedCommandURL, encoding: .utf8)
        #expect(captured == "cp -Rp -- '/srv/config.yml' '/srv/config copy.yml'")

        let sftpOnlyScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-sftp-only.sh",
            body: """
                #!/bin/sh
                echo "This service allows sftp connections only." >&2
                exit 1
                """
        )
        let unsupportedRes = await NetworkService.copyRemoteSFTPUsingExecutable(
            config: config,
            fromPath: "/srv/a.txt",
            toPath: "/srv/a copy.txt",
            executableURL: sftpOnlyScript
        )
        if case .failure(.unsupported) = unsupportedRes {
            // Expected fallback-eligible classification
        } else {
            Issue.record("Expected .unsupported for SFTP-only server, got: \(unsupportedRes)")
        }

        let failScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-fail.sh",
            body: """
                #!/bin/sh
                echo "cp: /srv/a.txt: No such file or directory" >&2
                exit 1
                """
        )
        let failedRes = await NetworkService.copyRemoteSFTPUsingExecutable(
            config: config,
            fromPath: "/srv/a.txt",
            toPath: "/srv/a copy.txt",
            executableURL: failScript
        )
        if case .failure(.failed) = failedRes {
            // Expected hard failure
        } else {
            Issue.record("Expected .failed for missing source file, got: \(failedRes)")
        }

        let cancelledRes = await NetworkService.copyRemoteSFTPUsingExecutable(
            config: config,
            fromPath: "/srv/a.txt",
            toPath: "/srv/a copy.txt",
            executableURL: successScript,
            isCancelled: { true }
        )
        if case .failure(.cancelled) = cancelledRes {
            // Expected cancellation
        } else {
            Issue.record("Expected .cancelled, got: \(cancelledRes)")
        }
    }

    // MARK: - 3. WebDAV COPY Request Construction, Status Classification, and Loopback

    @Test("makeWebDAVCopyRequest builds HTTP COPY with Destination, Depth: infinity, and Overwrite headers")
    func webdavCopyRequestHeaders() throws {
        let config = ServerConnectionConfig(
            name: "WebDAV Server",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "alice",
            useTLS: true
        )

        let overwriteReq = try #require(
            NetworkService.makeWebDAVCopyRequest(
                config: config,
                fromPath: "/docs/report.pdf",
                toPath: "/archive/report copy.pdf",
                password: "secret",
                overwrite: true
            )
        )
        #expect(overwriteReq.httpMethod == "COPY")
        #expect(overwriteReq.url?.absoluteString == "https://dav.example.com/docs/report.pdf")
        #expect(overwriteReq.value(forHTTPHeaderField: "Destination") == "https://dav.example.com/archive/report%20copy.pdf")
        #expect(overwriteReq.value(forHTTPHeaderField: "Depth") == "infinity")
        #expect(overwriteReq.value(forHTTPHeaderField: "Overwrite") == "T")
        #expect(overwriteReq.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)

        let noOverwriteReq = try #require(
            NetworkService.makeWebDAVCopyRequest(
                config: config,
                fromPath: "/docs/report.pdf",
                toPath: "/archive/report.pdf",
                password: "secret",
                overwrite: false
            )
        )
        #expect(noOverwriteReq.value(forHTTPHeaderField: "Overwrite") == "F")
    }

    @Test("classifyWebDAVCopyHTTPStatus handles 2xx success, 405/501 unsupported, and other errors")
    func webdavCopyStatusClassification() {
        for status in [200, 201, 204, 207] {
            if case .failure(let err) = NetworkService.classifyWebDAVCopyHTTPStatus(status) {
                Issue.record("Expected HTTP \(status) to succeed, got: \(err)")
            }
        }
        for unsupported in [405, 501] {
            if case .failure(.unsupported) = NetworkService.classifyWebDAVCopyHTTPStatus(unsupported) {
                // Expected fallback-eligible classification
            } else {
                Issue.record("Expected HTTP \(unsupported) to classify as .unsupported")
            }
        }
        for failure in [403, 404, 412, 500] {
            if case .failure(.failed) = NetworkService.classifyWebDAVCopyHTTPStatus(failure) {
                // Expected hard failure
            } else {
                Issue.record("Expected HTTP \(failure) to classify as .failed")
            }
        }
    }

    private final class SingleResponseHTTPServer: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.gotoo.test.webdav.copy")
        private let lock = NSLock()
        private var listener: NWListener?
        private let statusLine: String
        private var capturedRequestText: String = ""

        init(statusLine: String) {
            self.statusLine = statusLine
        }

        deinit {
            stop()
        }

        var lastRequest: String {
            lock.withLock { capturedRequestText }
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
                let box = StartBox(continuation: continuation)
                nwListener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let port = nwListener.port?.rawValue {
                            box.finish(.success(port))
                        } else {
                            box.finish(.failure(FileOpError(message: "Missing loopback port")))
                        }
                    case .failed(let err):
                        box.finish(.failure(err))
                    case .cancelled:
                        box.finish(.failure(FileOpError(message: "Cancelled")))
                    default:
                        break
                    }
                }
                nwListener.newConnectionHandler = { [weak self] conn in
                    self?.handle(conn)
                }
                lock.withLock { self.listener = nwListener }
                nwListener.start(queue: queue)
            }
        }

        func stop() {
            let active: NWListener? = lock.withLock {
                let l = listener
                listener = nil
                return l
            }
            active?.cancel()
        }

        private func handle(_ conn: NWConnection) {
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                guard let self else {
                    conn.cancel()
                    return
                }
                if let data, let text = String(data: data, encoding: .utf8) {
                    self.lock.withLock { self.capturedRequestText = text }
                }
                let response = "HTTP/1.1 \(self.statusLine)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(
                    content: Data(response.utf8),
                    completion: .contentProcessed { _ in
                        conn.cancel()
                    }
                )
            }
        }
    }

    @Test("copyWebDAV sends COPY request over loopback and classifies 201 and 405 responses")
    func copyWebDAVLoopback() async throws {
        let pool = WebDAVSessionPool()

        let okServer = SingleResponseHTTPServer(statusLine: "201 Created")
        let okPort = try await okServer.start()
        defer { okServer.stop() }

        let okConfig = ServerConnectionConfig(
            name: "Loopback DAV OK",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(okPort),
            username: "tester",
            useTLS: false
        )
        let okResult = await NetworkService.copyWebDAV(
            config: okConfig,
            fromPath: "/notes/a.md",
            toPath: "/notes/a copy.md",
            password: "pw",
            overwrite: false,
            sessionPool: pool
        )
        if case .failure(let err) = okResult {
            Issue.record("Expected 201 COPY to succeed, got: \(err)")
        }
        let rawReq = okServer.lastRequest
        #expect(rawReq.hasPrefix("COPY /notes/a.md HTTP/1.1"))
        #expect(rawReq.lowercased().contains("depth: infinity"))
        #expect(rawReq.lowercased().contains("overwrite: f"))
        #expect(rawReq.lowercased().contains("destination: http://127.0.0.1:\(okPort)/notes/a%20copy.md"))

        let unsupportedServer = SingleResponseHTTPServer(statusLine: "405 Method Not Allowed")
        let unsupportedPort = try await unsupportedServer.start()
        defer { unsupportedServer.stop() }

        let unsupportedConfig = ServerConnectionConfig(
            name: "Loopback DAV 405",
            kind: .webdav,
            host: "127.0.0.1",
            port: Int(unsupportedPort),
            username: "tester",
            useTLS: false
        )
        let unsupportedResult = await NetworkService.copyWebDAV(
            config: unsupportedConfig,
            fromPath: "/notes/a.md",
            toPath: "/notes/a copy.md",
            password: "pw",
            overwrite: true,
            sessionPool: pool
        )
        if case .failure(.unsupported) = unsupportedResult {
            // Expected fallback-eligible classification
        } else {
            Issue.record("Expected 405 to return .unsupported, got: \(unsupportedResult)")
        }

        // Self-nesting must fail before sending a network request
        let selfNestResult = await NetworkService.copyWebDAV(
            config: okConfig,
            fromPath: "/notes",
            toPath: "/notes/sub",
            password: "pw",
            overwrite: false,
            sessionPool: pool
        )
        if case .failure(.failed) = selfNestResult {
            // Expected failure
        } else {
            Issue.record("Expected self-nesting WebDAV copy to fail, got: \(selfNestResult)")
        }
    }

    // MARK: - 4. PasteRoutingService Same-Server Copy Routing & Protocol Dispatch

    @Test("PasteRoutingService.plan routes same-server remote copies to .copySameServerRemote across protocols")
    func pasteRoutingSameServerRemoteCopy() {
        let srvA = UUID()
        let srvB = UUID()
        let fileA = RemoteLocationURL.make(serverID: srvA, remotePath: "/data/config.yml")
        let fileB = RemoteLocationURL.make(serverID: srvB, remotePath: "/data/other.yml")
        let srcA = RemotePasteSource(url: fileA, serverID: srvA, remotePath: "/data/config.yml")
        let srcB = RemotePasteSource(url: fileB, serverID: srvB, remotePath: "/data/other.yml")

        for kind in [ServerProtocolKind.webdav, .sftp, .ftp] {
            let plan = PasteRoutingService.plan(
                payload: .urls([fileA]),
                destination: .remote(serverID: srvA, kind: kind, remotePath: "/backup"),
                mode: .copy
            )
            #expect(
                plan
                    == .execute([
                        .copySameServerRemote(sources: [srcA], serverID: srvA, destinationRemotePath: "/backup")
                    ])
            )
        }

        // Mixed same-server and cross-server paste splits cleanly
        let mixedPlan = PasteRoutingService.plan(
            payload: .urls([fileA, fileB]),
            destination: .remote(serverID: srvA, kind: .sftp, remotePath: "/backup"),
            mode: .copy
        )
        #expect(
            mixedPlan
                == .execute([
                    .copySameServerRemote(sources: [srcA], serverID: srvA, destinationRemotePath: "/backup"),
                    .stagedCopyRemoteToRemote(
                        sources: [srcB],
                        destinationServerID: srvA,
                        destinationRemotePath: "/backup",
                        deleteSourceOnSuccess: false
                    ),
                ])
        )
    }

    @Test("PasteRoutingService.copyRemoteItem returns .unsupported for FTP")
    func pasteRoutingCopyRemoteItemFTPUnsupported() async {
        let ftpConfig = ServerConnectionConfig(
            name: "FTP Host",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser"
        )
        let res = await PasteRoutingService.copyRemoteItem(
            config: ftpConfig,
            fromPath: "/pub/a.txt",
            toPath: "/pub/a copy.txt",
            overwrite: false,
            password: nil,
            tailscaleRoute: nil
        )
        if case .failure(.unsupported) = res {
            // Expected fallback-eligible classification
        } else {
            Issue.record("Expected FTP copyRemoteItem to return .unsupported, got: \(res)")
        }

        let batchTargets = [
            PasteRoutingService.RemoteCopyTarget(fromPath: "/pub/a.txt", toPath: "/pub/a copy.txt", name: "a.txt"),
            PasteRoutingService.RemoteCopyTarget(fromPath: "/pub/b.txt", toPath: "/pub/b copy.txt", name: "b.txt"),
        ]
        let batchRes = await PasteRoutingService.copyRemoteItemsBatch(
            config: ftpConfig,
            targets: batchTargets,
            password: nil,
            tailscaleRoute: nil
        )
        #expect(!batchRes.wasCancelled)
        #expect(batchRes.succeededCount == 0)
        #expect(batchRes.failures.isEmpty)
        #expect(batchRes.unsupportedIndices == [0, 1])
    }

    @Test("copyRemoteSFTPBatchUsingExecutable launches one SSH per chunk, isolates per-item failures, falls back on unsupported, and honors cancellation")
    func copyRemoteSFTPBatchExecution() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-ssh-copy-batch-test")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let config = ServerConnectionConfig(
            name: "Test SFTP Batch",
            kind: .sftp,
            host: "sftp.example.com",
            port: 22,
            username: "deploy"
        )

        // 1. Verify single SSH launch for one chunk and real per-item error isolation
        let srcDir = workDir.appendingPathComponent("src", isDirectory: true)
        let dstDir = workDir.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try "alpha".write(to: srcDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "beta".write(to: srcDir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "delta".write(to: srcDir.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)

        let launchLogURL = workDir.appendingPathComponent("launches.log")
        let execScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-exec-local.sh",
            body: """
                #!/bin/sh
                echo "launch" >> '\(launchLogURL.path)'
                eval "last=\\${$#}"
                /bin/sh -c "$last"
                """
        )

        let isolationTargets = [
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("a.txt").path,
                toPath: dstDir.appendingPathComponent("a.txt").path
            ),
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("b.txt").path,
                toPath: dstDir.appendingPathComponent("b.txt").path
            ),
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("missing.txt").path,
                toPath: dstDir.appendingPathComponent("missing.txt").path
            ),
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("d.txt").path,
                toPath: dstDir.appendingPathComponent("d.txt").path
            ),
        ]

        let isolationRes = await NetworkService.copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: isolationTargets,
            maxItemsPerChunk: 10,
            executableURL: execScript
        )
        #expect(!isolationRes.wasCancelled)
        #expect(isolationRes.succeededIndices == [0, 1, 3])
        #expect(isolationRes.failures.count == 1)
        #expect(isolationRes.failures.first?.index == 2)
        #expect(isolationRes.unsupportedIndices.isEmpty)
        let launchesSingleChunk = try String(contentsOf: launchLogURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .count
        #expect(launchesSingleChunk == 1)
        #expect(try String(contentsOf: dstDir.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")
        #expect(try String(contentsOf: dstDir.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")
        #expect(try String(contentsOf: dstDir.appendingPathComponent("d.txt"), encoding: .utf8) == "delta")

        // 2. Verify chunking launches one SSH process per chunk
        let chunkLaunchLogURL = workDir.appendingPathComponent("chunk-launches.log")
        let chunkScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-chunk-local.sh",
            body: """
                #!/bin/sh
                echo "launch" >> '\(chunkLaunchLogURL.path)'
                eval "last=\\${$#}"
                /bin/sh -c "$last"
                """
        )
        let chunkDstDir = workDir.appendingPathComponent("dst-chunks", isDirectory: true)
        try FileManager.default.createDirectory(at: chunkDstDir, withIntermediateDirectories: true)
        let chunkTargets = (0..<5).map { idx in
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("a.txt").path,
                toPath: chunkDstDir.appendingPathComponent("copy-\(idx).txt").path
            )
        }
        let chunkRes = await NetworkService.copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: chunkTargets,
            maxItemsPerChunk: 2,
            executableURL: chunkScript
        )
        #expect(!chunkRes.wasCancelled)
        #expect(chunkRes.succeededIndices == [0, 1, 2, 3, 4])
        #expect(chunkRes.failures.isEmpty)
        #expect(chunkRes.unsupportedIndices.isEmpty)
        let chunkLaunches = try String(contentsOf: chunkLaunchLogURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .count
        #expect(chunkLaunches == 3)

        // 3. Verify .unsupported fallback marks all remaining items and stops further chunks
        let unsupportedLogURL = workDir.appendingPathComponent("unsupported-launches.log")
        let sftpOnlyScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-batch-sftp-only.sh",
            body: """
                #!/bin/sh
                echo "launch" >> '\(unsupportedLogURL.path)'
                echo "This service allows sftp connections only." >&2
                exit 1
                """
        )
        let unsupportedRes = await NetworkService.copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: chunkTargets,
            maxItemsPerChunk: 2,
            executableURL: sftpOnlyScript
        )
        #expect(!unsupportedRes.wasCancelled)
        #expect(unsupportedRes.succeededIndices.isEmpty)
        #expect(unsupportedRes.failures.isEmpty)
        #expect(unsupportedRes.unsupportedIndices == [0, 1, 2, 3, 4])
        let unsupportedLaunches = try String(contentsOf: unsupportedLogURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .count
        #expect(unsupportedLaunches == 1)

        // 4. Verify cancellation before launch and between chunks
        let preCancelLogURL = workDir.appendingPathComponent("precancel-launches.log")
        let preCancelScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-precancel.sh",
            body: """
                #!/bin/sh
                echo "launch" >> '\(preCancelLogURL.path)'
                exit 0
                """
        )
        let preCancelledRes = await NetworkService.copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: chunkTargets,
            maxItemsPerChunk: 2,
            executableURL: preCancelScript,
            isCancelled: { true }
        )
        #expect(preCancelledRes.wasCancelled)
        #expect(!FileManager.default.fileExists(atPath: preCancelLogURL.path))

        let midCancelLogURL = workDir.appendingPathComponent("midcancel-launches.log")
        let midCancelScript = try Self.makeExecutableScript(
            in: workDir,
            name: "ssh-midcancel.sh",
            body: """
                #!/bin/sh
                echo "launch" >> '\(midCancelLogURL.path)'
                eval "last=\\${$#}"
                /bin/sh -c "$last"
                """
        )
        let midDstDir = workDir.appendingPathComponent("dst-midcancel", isDirectory: true)
        try FileManager.default.createDirectory(at: midDstDir, withIntermediateDirectories: true)
        let midTargets = (0..<4).map { idx in
            NetworkService.SFTPCopyTarget(
                fromPath: srcDir.appendingPathComponent("a.txt").path,
                toPath: midDstDir.appendingPathComponent("mid-\(idx).txt").path
            )
        }
        let chunkCounter = OSAllocatedUnfairLock(initialState: 0)
        let midCancelRes = await NetworkService.copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: midTargets,
            maxItemsPerChunk: 2,
            executableURL: midCancelScript,
            waitIfPaused: {
                let seen = chunkCounter.withLock { count -> Int in
                    count += 1
                    return count
                }
                return seen == 1
            }
        )
        #expect(midCancelRes.wasCancelled)
        #expect(midCancelRes.succeededIndices == [0, 1])
        let midLaunches = try String(contentsOf: midCancelLogURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .count
        #expect(midLaunches == 1)
    }

    // MARK: - 5. Remote Unique Copy Naming

    @Test("RemoteTransferConflictPlanner.uniqueRemoteCopyName matches FileService.uniqueCopyName convention")
    func uniqueRemoteCopyNaming() {
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                "config.yml",
                existingNames: ["config.yml"],
                isDirectory: false,
                copySuffix: "copy"
            ) == "config copy.yml"
        )
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                "config.yml",
                existingNames: ["config.yml", "config copy.yml"],
                isDirectory: false,
                copySuffix: "copy"
            ) == "config copy 2.yml"
        )
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                "config.yml",
                existingNames: ["config.yml", "config copy.yml", "config copy 2.yml"],
                isDirectory: false,
                copySuffix: "copy"
            ) == "config copy 3.yml"
        )
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                "Makefile",
                existingNames: ["Makefile"],
                isDirectory: false,
                copySuffix: "copy"
            ) == "Makefile copy"
        )
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                ".env",
                existingNames: [".env"],
                isDirectory: false,
                copySuffix: "copy"
            ) == ".env copy"
        )
        #expect(
            RemoteTransferConflictPlanner.uniqueRemoteCopyName(
                "release.v1",
                existingNames: ["release.v1", "release.v1 copy"],
                isDirectory: true,
                copySuffix: "copy"
            ) == "release.v1 copy 2"
        )
    }
}
