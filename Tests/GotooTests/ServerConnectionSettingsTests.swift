import AppKit
import CFNetwork
import Foundation
import Security
import Testing
@testable import GotooCore

// MARK: - Test Helpers

private final class LockedConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var peak = 0
    private var total = 0

    func enter() -> Int {
        lock.withLock {
            current += 1
            total += 1
            if current > peak {
                peak = current
            }
            return current
        }
    }

    func leave() {
        lock.withLock {
            current = max(0, current - 1)
        }
    }

    var peakValue: Int { lock.withLock { peak } }
    var totalValue: Int { lock.withLock { total } }
}

private final class LockedIntRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []

    func append(_ value: Int) {
        lock.withLock { storage.append(value) }
    }

    var values: [Int] { lock.withLock { storage } }
}

private final class InMemoryKeychainBackend: @unchecked Sendable {
    private struct ItemKey: Hashable, Sendable {
        let service: String
        let account: String
    }

    private let lock = NSLock()
    private var storage: [ItemKey: Data] = [:]

    var backend: KeychainStore.Backend {
        KeychainStore.Backend(
            update: { [self] query, attributes in
                let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
                let attrsDict = (attributes as NSDictionary) as? [String: Any] ?? [:]
                guard
                    let service = queryDict[kSecAttrService as String] as? String,
                    let account = queryDict[kSecAttrAccount as String] as? String,
                    let data = attrsDict[kSecValueData as String] as? Data
                else {
                    return errSecParam
                }
                return lock.withLock {
                    let key = ItemKey(service: service, account: account)
                    guard storage[key] != nil else { return errSecItemNotFound }
                    storage[key] = data
                    return errSecSuccess
                }
            },
            add: { [self] attributes in
                let attrsDict = (attributes as NSDictionary) as? [String: Any] ?? [:]
                guard
                    let service = attrsDict[kSecAttrService as String] as? String,
                    let account = attrsDict[kSecAttrAccount as String] as? String,
                    let data = attrsDict[kSecValueData as String] as? Data
                else {
                    return errSecParam
                }
                return lock.withLock {
                    let key = ItemKey(service: service, account: account)
                    guard storage[key] == nil else { return errSecDuplicateItem }
                    storage[key] = data
                    return errSecSuccess
                }
            },
            copyMatching: { [self] query in
                let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
                guard
                    let service = queryDict[kSecAttrService as String] as? String,
                    let account = queryDict[kSecAttrAccount as String] as? String
                else {
                    return (errSecParam, nil)
                }
                return lock.withLock {
                    let key = ItemKey(service: service, account: account)
                    guard let data = storage[key] else {
                        return (errSecItemNotFound, nil)
                    }
                    return (errSecSuccess, data as CFTypeRef)
                }
            },
            delete: { [self] query in
                let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
                guard
                    let service = queryDict[kSecAttrService as String] as? String,
                    let account = queryDict[kSecAttrAccount as String] as? String
                else {
                    return errSecParam
                }
                return lock.withLock {
                    let key = ItemKey(service: service, account: account)
                    guard storage.removeValue(forKey: key) != nil else {
                        return errSecItemNotFound
                    }
                    return errSecSuccess
                }
            }
        )
    }
}

// MARK: - Test Suite

@Suite("Server Connection Limits, Keep-Alive, ControlPersist & Custom Proxy Tests", .serialized)
struct ServerConnectionSettingsTests {

    private func makeServer(
        id: UUID = UUID(),
        kind: ServerProtocolKind = .sftp,
        host: String = "files.example.com",
        port: Int? = nil,
        username: String = "deploy",
        useTLS: Bool = false,
        proxyJump: String? = nil,
        maxConcurrentTransfers: Int? = nil,
        connectTimeoutSeconds: Int? = nil,
        keepAliveIntervalSeconds: Int? = nil,
        controlPersistSeconds: Int? = nil,
        customProxy: ServerProxyConfig? = nil
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            id: id,
            name: "Test \(kind.rawValue)",
            kind: kind,
            host: host,
            port: port ?? kind.defaultPort,
            username: username,
            basePath: "/",
            useTLS: useTLS,
            proxyJump: proxyJump,
            maxConcurrentTransfers: maxConcurrentTransfers,
            connectTimeoutSeconds: connectTimeoutSeconds,
            keepAliveIntervalSeconds: keepAliveIntervalSeconds,
            controlPersistSeconds: controlPersistSeconds,
            customProxy: customProxy
        )
    }

    private func makeTailscaleRoute(
        proxyPort: Int = 1055
    ) -> TailscaleDialRoute {
        TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-ts",
            socketPath: "/tmp/gotoo-ts.sock",
            httpProxyHost: "127.0.0.1",
            httpProxyPort: proxyPort,
            socksProxyHost: "127.0.0.1",
            socksProxyPort: proxyPort
        )
    }

    // MARK: - 1. Model Backward Compatibility & Validation

    @Test("Legacy ServerConnectionConfig JSON decodes cleanly with nil advanced fields")
    func legacyJSONDecodesWithNilAdvancedFields() throws {
        let serverID = UUID()
        let legacyJSON = """
            {
              "id": "\(serverID.uuidString)",
              "name": "Legacy SFTP",
              "kind": "SFTP",
              "host": "legacy.example.com",
              "port": 22,
              "username": "ops",
              "basePath": "/srv",
              "useTLS": false
            }
            """
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == serverID)
        #expect(decoded.host == "legacy.example.com")
        #expect(decoded.maxConcurrentTransfers == nil)
        #expect(decoded.connectTimeoutSeconds == nil)
        #expect(decoded.keepAliveIntervalSeconds == nil)
        #expect(decoded.controlPersistSeconds == nil)
        #expect(decoded.customProxy == nil)
        #expect(decoded.activeCustomProxy == nil)
        #expect(decoded.effectiveControlPersistSeconds == SSHControlMasterPool.defaultControlPersistSeconds)
    }

    @Test("ServerConnectionConfig round-trips all advanced connection fields and SMB suppresses keep-alive and proxy")
    func roundTripsAdvancedConnectionFieldsAndSMBSuppression() throws {
        let proxy = ServerProxyConfig(mode: .socks5, host: "127.0.0.1", port: 1080, username: "proxyuser")
        let sftpConfig = makeServer(
            kind: .sftp,
            maxConcurrentTransfers: 2,
            connectTimeoutSeconds: 45,
            keepAliveIntervalSeconds: 30,
            controlPersistSeconds: 120,
            customProxy: proxy
        )
        let data = try JSONEncoder().encode(sftpConfig)
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: data)
        #expect(decoded.maxConcurrentTransfers == 2)
        #expect(decoded.connectTimeoutSeconds == 45)
        #expect(decoded.keepAliveIntervalSeconds == 30)
        #expect(decoded.controlPersistSeconds == 120)
        #expect(decoded.customProxy == proxy)
        #expect(decoded.effectiveMaxConcurrentTransfers == 2)
        #expect(decoded.effectiveConnectTimeoutSeconds(default: 15) == 45)
        #expect(decoded.effectiveKeepAliveIntervalSeconds == 30)
        #expect(decoded.effectiveControlPersistSeconds == 120)
        #expect(decoded.activeCustomProxy == proxy)

        let smbConfig = makeServer(
            kind: .smb,
            maxConcurrentTransfers: 2,
            connectTimeoutSeconds: 30,
            keepAliveIntervalSeconds: 20,
            customProxy: proxy
        )
        #expect(smbConfig.effectiveKeepAliveIntervalSeconds == nil)
        #expect(smbConfig.activeCustomProxy == nil)

        #expect(ServerProxyMode.none.rawValue == "none")
        #expect(ServerProxyMode.http.rawValue == "http")
        #expect(ServerProxyMode.socks5.rawValue == "socks5")
    }

    @Test("ServerProxyConfig validation rejects shell/flag injection and accepts valid hostnames and IPv6")
    func proxyConfigValidationGuardsAgainstInjection() {
        let validHTTP = ServerProxyConfig(mode: .http, host: "  proxy.corp.local  ", port: 8080, username: "alice")
        if case .success(let cleaned) = validHTTP.validated() {
            #expect(cleaned.host == "proxy.corp.local")
            #expect(cleaned.port == 8080)
            #expect(cleaned.username == "alice")
            #expect(cleaned.formattedEndpoint == "proxy.corp.local:8080")
        } else {
            Issue.record("Expected valid HTTP proxy to pass validation")
        }

        let validIPv6 = ServerProxyConfig(mode: .socks5, host: "::1", port: 1080)
        if case .success(let cleaned) = validIPv6.validated() {
            #expect(cleaned.formattedEndpoint == "[::1]:1080")
        } else {
            Issue.record("Expected IPv6 proxy to pass validation")
        }

        let badHosts = [
            "",
            "-oProxyCommand=evil",
            "proxy.local; id",
            "proxy.local | cat /etc/passwd",
            "proxy.local $(whoami)",
            "proxy.local`id`",
            "proxy.local\n-X",
            "proxy host",
            "\"quoted\"",
        ]
        for badHost in badHosts {
            let result = ServerProxyConfig(mode: .http, host: badHost, port: 8080).validated()
            if case .success = result {
                Issue.record("Expected invalid proxy host '\(badHost)' to be rejected")
            }
        }

        for badPort in [0, -1, 65536] {
            let result = ServerProxyConfig(mode: .http, host: "proxy.example.com", port: badPort).validated()
            if case .success = result {
                Issue.record("Expected invalid proxy port \(badPort) to be rejected")
            }
        }

        for badUser in ["user:pass", "user\npass", "user\"name"] {
            let result = ServerProxyConfig(mode: .http, host: "proxy.example.com", port: 8080, username: badUser).validated()
            if case .success = result {
                Issue.record("Expected invalid proxy username '\(badUser)' to be rejected")
            }
        }
    }

    // MARK: - 2. Keychain Proxy Password Storage

    @Test("KeychainHelper stores, loads, and deletes custom proxy passwords under server-scoped account")
    func keychainHelperStoresProxyPasswordSeparatelyFromServerPassword() {
        let mock = InMemoryKeychainBackend()
        let serverID = UUID()

        #expect(KeychainHelper.proxyPasswordAccount(for: serverID) == "\(serverID.uuidString):proxy-password")
        #expect(KeychainHelper.loadProxyPassword(for: serverID, backend: mock.backend) == nil)

        KeychainHelper.saveProxyPassword("proxy-secret-1", for: serverID, backend: mock.backend)
        #expect(KeychainHelper.loadProxyPassword(for: serverID, backend: mock.backend) == "proxy-secret-1")

        KeychainHelper.saveProxyPassword("proxy-secret-2", for: serverID, backend: mock.backend)
        #expect(KeychainHelper.loadProxyPassword(for: serverID, backend: mock.backend) == "proxy-secret-2")

        KeychainHelper.deleteProxyPassword(for: serverID, backend: mock.backend)
        #expect(KeychainHelper.loadProxyPassword(for: serverID, backend: mock.backend) == nil)
    }

    // MARK: - 3. Per-Server TaskQueue Concurrency Cap

    @Test("TaskQueue enforces per-server maxConcurrentTransfers while allowing another server to use remaining global slots")
    @MainActor
    func taskQueueEnforcesPerServerConcurrencyLimit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-srv-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        queue.maxConcurrent = 4

        let serverA = UUID()
        let serverB = UUID()
        let trackerA = LockedConcurrencyTracker()
        let trackerB = LockedConcurrencyTracker()

        let releaseServerA = DispatchSemaphore(value: 0)
        let serverBCompletedWhileABlocked = LockedIntRecorder()

        var itemsA: [TaskQueue.TaskItem] = []
        for idx in 0..<5 {
            let item = queue.enqueueRemoteTransfer(
                kind: .upload,
                title: "ServerA-\(idx)",
                destination: dir,
                targetServerID: serverA,
                serverMaxConcurrent: 1
            ) { _, _ in
                _ = trackerA.enter()
                if idx == 0 {
                    _ = releaseServerA.wait(timeout: .now() + 3.0)
                } else {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                trackerA.leave()
                return .success(())
            }
            itemsA.append(item)
        }

        let startDeadline = Date().addingTimeInterval(3.0)
        var startedA = false
        while Date() < startDeadline {
            if trackerA.totalValue >= 1 {
                startedA = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(startedA)

        // Enqueue a task for Server B while Server A holds its single allowed slot.
        // Because global maxConcurrent is 4, Server B must run immediately without waiting for Server A.
        let itemB = queue.enqueueRemoteTransfer(
            kind: .upload,
            title: "ServerB-0",
            destination: dir,
            targetServerID: serverB,
            serverMaxConcurrent: 2
        ) { _, _ in
            _ = trackerB.enter()
            serverBCompletedWhileABlocked.append(1)
            trackerB.leave()
            return .success(())
        }

        let deadlineB = Date().addingTimeInterval(3.0)
        while Date() < deadlineB {
            if case .finished = itemB.state { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if case .finished = itemB.state {
            #expect(serverBCompletedWhileABlocked.values == [1])
        } else {
            Issue.record("Expected Server B task to finish while Server A was capped at 1")
        }

        // Release Server A and wait for all 5 Server A tasks to finish.
        releaseServerA.signal()
        let deadlineA = Date().addingTimeInterval(5.0)
        while Date() < deadlineA {
            let allDone = itemsA.allSatisfy { item in
                if case .finished = item.state { return true }
                return false
            }
            if allDone { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(trackerA.totalValue == 5)
        #expect(trackerA.peakValue == 1)
        #expect(trackerB.totalValue == 1)
    }

    // MARK: - 4. RemoteUploadPipelineExecutor Concurrency Clamping

    @Test("RemoteUploadPipelineExecutor clamps WebDAV and FTP batch concurrency by server maxConcurrentTransfers")
    @MainActor
    func pipelineExecutorClampsBatchConcurrency() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-pipe-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appendingPathComponent("sample-a.txt")
        let fileB = dir.appendingPathComponent("sample-b.txt")
        try Data("payload-a".utf8).write(to: fileA)
        try Data("payload-b".utf8).write(to: fileB)

        let webDAVConcurrency = LockedIntRecorder()
        let ftpConcurrency = LockedIntRecorder()

        let options = RemoteUploadOptions(
            cancellationMessage: "Cancelled",
            unsupportedProtocolMessage: "Unsupported",
            webDAVMaxConcurrency: 6,
            ftpMaxConcurrency: 4,
            allowSingleItemFTPFallback: false
        )
        let hooks = RemoteUploadPipelineExecutor.Hooks(
            uploadWebDAVBatch: { _, maxConcurrency, _, _ in
                webDAVConcurrency.append(maxConcurrency)
                return .success(())
            },
            uploadFTPBatch: { items, maxConcurrency, _ in
                ftpConcurrency.append(maxConcurrency)
                return FTPService.FTPBatchUploadResult(
                    completedCount: items.count,
                    failures: [],
                    wasCancelled: false
                )
            }
        )

        let targets = [
            RemoteUploadTarget(localURL: fileA, remoteTarget: "/sample-a.txt"),
            RemoteUploadTarget(localURL: fileB, remoteTarget: "/sample-b.txt"),
        ]

        let webDAVTask = TaskQueue.TaskItem(kind: .upload, title: "WebDAV Cap", destination: dir)
        let webDAVConfig = makeServer(kind: .webdav, maxConcurrentTransfers: 2)
        let webDAVResult = await RemoteUploadPipelineExecutor.execute(
            config: webDAVConfig,
            targets: targets,
            password: nil,
            tailscaleRoute: nil,
            taskItem: webDAVTask,
            options: options,
            hooks: hooks,
            onProgress: { _, _, _ in }
        )
        if case .failure(let err) = webDAVResult {
            Issue.record("Unexpected WebDAV failure: \(err.message)")
        }
        #expect(webDAVConcurrency.values == [2])

        let ftpTask = TaskQueue.TaskItem(kind: .upload, title: "FTP Cap", destination: dir)
        let ftpConfig = makeServer(kind: .ftp, maxConcurrentTransfers: 1)
        let ftpResult = await RemoteUploadPipelineExecutor.execute(
            config: ftpConfig,
            targets: targets,
            password: nil,
            tailscaleRoute: nil,
            taskItem: ftpTask,
            options: options,
            hooks: hooks,
            onProgress: { _, _, _ in }
        )
        if case .failure(let err) = ftpResult {
            Issue.record("Unexpected FTP failure: \(err.message)")
        }
        #expect(ftpConcurrency.values == [1])
    }

    // MARK: - 5. SFTP Arguments & SSHControlMasterPool Key

    @Test("buildSFTPArguments emits custom timeout, keep-alive, ControlPersist, and nc ProxyCommand with proper precedence")
    func sftpArgumentsHonorTimeoutKeepAliveControlPersistAndProxy() throws {
        let httpProxy = ServerProxyConfig(mode: .http, host: "proxy.example.com", port: 8080)
        let config = makeServer(
            kind: .sftp,
            connectTimeoutSeconds: 45,
            keepAliveIntervalSeconds: 30,
            controlPersistSeconds: 90,
            customProxy: httpProxy
        )
        let args = try NetworkService.buildSFTPArguments(
            for: config,
            controlSocketPath: "/tmp/test-ctrl.sock"
        ).get()
        #expect(args.contains("ConnectTimeout=45"))
        #expect(args.contains("ServerAliveInterval=30"))
        #expect(args.contains("ServerAliveCountMax=3"))
        #expect(args.contains("ControlPersist=90"))
        #expect(args.contains("ProxyCommand=/usr/bin/nc -X connect -x proxy.example.com:8080 %h %p"))

        // SOCKS5 proxy and disabled keep-alive (0)
        let socksProxy = ServerProxyConfig(mode: .socks5, host: "127.0.0.1", port: 1080)
        let socksConfig = makeServer(
            kind: .sftp,
            keepAliveIntervalSeconds: 0,
            customProxy: socksProxy
        )
        let socksArgs = try NetworkService.buildSFTPArguments(for: socksConfig).get()
        #expect(!socksArgs.contains { $0.hasPrefix("ServerAliveInterval=") })
        #expect(socksArgs.contains("ProxyCommand=/usr/bin/nc -X 5 -x 127.0.0.1:1080 %h %p"))

        // ProxyJump takes precedence over customProxy
        let jumpConfig = makeServer(
            kind: .sftp,
            proxyJump: "bastion.example.com",
            customProxy: httpProxy
        )
        let jumpArgs = try NetworkService.buildSFTPArguments(for: jumpConfig).get()
        #expect(jumpArgs.contains("-J"))
        #expect(!jumpArgs.contains { $0.hasPrefix("ProxyCommand=") })

        // Tailscale route takes precedence over customProxy
        let tsRoute = makeTailscaleRoute(proxyPort: 1055)
        let tsArgs = try NetworkService.buildSFTPArguments(for: config, tailscaleRoute: tsRoute).get()
        #expect(tsArgs.contains("ProxyCommand=\(tsRoute.openSSHProxyCommand)"))
        #expect(!tsArgs.contains("ProxyCommand=/usr/bin/nc -X connect -x proxy.example.com:8080 %h %p"))

        // Injection host is rejected
        let malicious = makeServer(
            kind: .sftp,
            customProxy: ServerProxyConfig(mode: .http, host: "proxy.local; id", port: 8080)
        )
        if case .success = NetworkService.buildSFTPArguments(for: malicious) {
            Issue.record("Expected malicious proxy host to fail buildSFTPArguments")
        }
    }

    @Test("SSHControlMasterPool produces distinct control socket paths when proxy or timing settings change")
    func sshControlMasterPoolKeyReflectsProxyAndTimingOverrides() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-cm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = SSHControlMasterPool(baseDirectoryPath: dir.path)
        let base = makeServer(kind: .sftp)
        let withProxy = makeServer(
            id: base.id,
            kind: .sftp,
            customProxy: ServerProxyConfig(mode: .socks5, host: "127.0.0.1", port: 1080)
        )
        let withTimeout = makeServer(id: base.id, kind: .sftp, connectTimeoutSeconds: 45)
        let withKeepAlive = makeServer(id: base.id, kind: .sftp, keepAliveIntervalSeconds: 20)
        let withPersist = makeServer(id: base.id, kind: .sftp, controlPersistSeconds: 60)

        let pBase = try #require(pool.controlSocketPath(for: base, targetSpec: "deploy@files.example.com"))
        let pProxy = try #require(pool.controlSocketPath(for: withProxy, targetSpec: "deploy@files.example.com"))
        let pTimeout = try #require(pool.controlSocketPath(for: withTimeout, targetSpec: "deploy@files.example.com"))
        let pKeepAlive = try #require(pool.controlSocketPath(for: withKeepAlive, targetSpec: "deploy@files.example.com"))
        let pPersist = try #require(pool.controlSocketPath(for: withPersist, targetSpec: "deploy@files.example.com"))

        #expect(Set([pBase, pProxy, pTimeout, pKeepAlive, pPersist]).count == 5)
    }

    // MARK: - 6. FTP curl Arguments & Auth Config File

    @Test("FTPService emits timeout, keepalive, and proxy args without leaking proxy credentials to CLI")
    func ftpCurlArgumentsAndAuthFileHandleProxySafely() throws {
        let httpProxy = ServerProxyConfig(mode: .http, host: "proxy.example.com", port: 8080, username: "puser")
        let ftpConfig = makeServer(
            kind: .ftp,
            connectTimeoutSeconds: 35,
            keepAliveIntervalSeconds: 25,
            customProxy: httpProxy
        )
        let args = try FTPService.buildCurlFTPArguments(
            config: ftpConfig,
            remotePath: "/incoming",
            operation: .list,
            authConfigPath: "/tmp/auth.cfg"
        ).get()
        #expect(args.contains("--connect-timeout"))
        #expect(args.contains("35"))
        #expect(args.contains("--keepalive-time"))
        #expect(args.contains("25"))
        #expect(args.contains("--proxy"))
        #expect(args.contains("http://proxy.example.com:8080"))
        #expect(!args.contains { $0.contains("puser") || $0.contains("proxy-user") })

        // SOCKS5 proxy + keepAlive disabled (0)
        let socksConfig = makeServer(
            kind: .ftp,
            keepAliveIntervalSeconds: 0,
            customProxy: ServerProxyConfig(mode: .socks5, host: "127.0.0.1", port: 1080)
        )
        let socksArgs = try FTPService.buildCurlFTPArguments(
            config: socksConfig,
            remotePath: "/",
            operation: .list
        ).get()
        #expect(!socksArgs.contains("--keepalive-time"))
        #expect(socksArgs.contains("--socks5-hostname"))
        #expect(socksArgs.contains("127.0.0.1:1080"))

        // Tailscale route takes precedence over customProxy
        let tsRoute = makeTailscaleRoute(proxyPort: 1055)
        let tsArgs = try FTPService.buildCurlFTPArguments(
            config: ftpConfig,
            remotePath: "/",
            operation: .list,
            tailscaleRoute: tsRoute
        ).get()
        #expect(tsArgs.contains("--socks5-hostname"))
        #expect(tsArgs.contains("127.0.0.1:1055"))
        #expect(!tsArgs.contains("http://proxy.example.com:8080"))

        // Auth config file includes both user and proxy-user
        let authContent = try #require(
            FTPService.formatCurlAuthConfigContent(
                username: "ftpuser",
                password: "ftppass",
                proxyUsername: "puser",
                proxyPassword: "p\"pass\\1"
            )
        )
        #expect(authContent.contains("user = \"ftpuser:ftppass\""))
        #expect(authContent.contains("proxy-user = \"puser:p\\\"pass\\\\1\""))
    }

    // MARK: - 7. WebDAV URLSessionConfiguration & Session Pool Key

    @Test("makeWebDAVConfiguration applies timeout, maxConnectionsPerHost, and HTTP/SOCKS5 proxy dictionary")
    func webDAVConfigurationAppliesTimeoutConcurrencyAndProxy() throws {
        let httpProxy = ServerProxyConfig(mode: .http, host: "proxy.example.com", port: 8080)
        let httpConfig = makeServer(
            kind: .webdav,
            useTLS: true,
            maxConcurrentTransfers: 2,
            connectTimeoutSeconds: 40,
            customProxy: httpProxy
        )
        let sessionCfg = NetworkService.makeWebDAVConfiguration(
            config: httpConfig,
            tailscaleRoute: nil,
            timeoutInterval: 15,
            maxConnectionsPerHost: 6
        )
        #expect(sessionCfg.timeoutIntervalForRequest == 40)
        #expect(sessionCfg.httpMaximumConnectionsPerHost == 2)
        let dict = try #require(sessionCfg.connectionProxyDictionary)
        #expect(dict[kCFNetworkProxiesHTTPEnable as String] as? Int == 1)
        #expect(dict[kCFNetworkProxiesHTTPProxy as String] as? String == "proxy.example.com")
        #expect(dict[kCFNetworkProxiesHTTPPort as String] as? Int == 8080)
        #expect(dict[kCFNetworkProxiesHTTPSEnable as String] as? Int == 1)
        #expect(dict[kCFNetworkProxiesHTTPSProxy as String] as? String == "proxy.example.com")
        #expect(dict[kCFNetworkProxiesHTTPSPort as String] as? Int == 8080)

        let socksConfig = makeServer(
            kind: .webdav,
            useTLS: true,
            customProxy: ServerProxyConfig(mode: .socks5, host: "127.0.0.1", port: 1080, username: "socksuser")
        )
        let socksSessionCfg = NetworkService.makeWebDAVConfiguration(
            config: socksConfig,
            tailscaleRoute: nil,
            timeoutInterval: 15,
            proxyPassword: "sockspassword"
        )
        let socksDict = try #require(socksSessionCfg.connectionProxyDictionary)
        #expect(socksDict[kCFNetworkProxiesSOCKSEnable as String] as? Int == 1)
        #expect(socksDict[kCFNetworkProxiesSOCKSProxy as String] as? String == "127.0.0.1")
        #expect(socksDict[kCFNetworkProxiesSOCKSPort as String] as? Int == 1080)
        #expect(socksDict[kCFProxyUsernameKey as String] as? String == "socksuser")
        #expect(socksDict[kCFProxyPasswordKey as String] as? String == "sockspassword")

        // Tailscale route takes precedence over customProxy
        let tsRoute = makeTailscaleRoute(proxyPort: 1055)
        let tsSessionCfg = NetworkService.makeWebDAVConfiguration(
            config: httpConfig,
            tailscaleRoute: tsRoute,
            timeoutInterval: 15
        )
        let tsDict = try #require(tsSessionCfg.connectionProxyDictionary)
        #expect(tsDict[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1")
        #expect(tsDict[kCFNetworkProxiesHTTPPort as String] as? Int == 1055)

        // WebDAVSessionPoolKey differentiates proxy, timeout, and concurrency settings
        let keyA = WebDAVSessionPoolKey(config: httpConfig, tailscaleRoute: nil)
        let keyB = WebDAVSessionPoolKey(config: socksConfig, tailscaleRoute: nil)
        let keyC = WebDAVSessionPoolKey(config: makeServer(kind: .webdav, useTLS: true, connectTimeoutSeconds: 90), tailscaleRoute: nil)
        #expect(keyA != keyB)
        #expect(keyA != keyC)
    }

    // MARK: - 8. ConnectServerWindowController UI & Validation

    @Test("ConnectServerWindowController toggles advanced section, hides irrelevant controls for SMB, and validates inputs")
    @MainActor
    func connectServerWindowControllerAdvancedControlsAndValidation() throws {
        _ = NSApplication.shared
        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        // Starts collapsed
        #expect(!ctrl.isAdvancedSectionExpandedForTesting)
        #expect(!ctrl.isKeepAliveControlVisibleForTesting)
        #expect(!ctrl.isProxyModeControlVisibleForTesting)

        // Expand on SFTP -> keep-alive, ControlPersist, and proxy mode are visible
        ctrl.setProtocolForTesting(.sftp)
        ctrl.setAdvancedSectionExpandedForTesting(true)
        #expect(ctrl.isAdvancedSectionExpandedForTesting)
        #expect(ctrl.isKeepAliveControlVisibleForTesting)
        #expect(ctrl.isControlPersistControlVisibleForTesting)
        #expect(ctrl.isProxyModeControlVisibleForTesting)
        #expect(!ctrl.isProxyHostControlVisibleForTesting)

        // Selecting SOCKS5 reveals proxy host/port/auth fields
        ctrl.setProxyModeForTesting(.socks5)
        #expect(ctrl.isProxyHostControlVisibleForTesting)

        // Switching to SMB hides keep-alive, ControlPersist, and proxy controls
        ctrl.setProtocolForTesting(.smb)
        #expect(!ctrl.isKeepAliveControlVisibleForTesting)
        #expect(!ctrl.isControlPersistControlVisibleForTesting)
        #expect(!ctrl.isProxyModeControlVisibleForTesting)
        #expect(!ctrl.isProxyHostControlVisibleForTesting)

        // Valid SMB config ignores keep-alive & proxy even if text was previously entered
        ctrl.setHostInputForTesting("nas.local")
        ctrl.setMaxConcurrentInputForTesting("2")
        ctrl.setConnectTimeoutInputForTesting("25")
        ctrl.setKeepAliveInputForTesting("30")
        ctrl.setProxyHostInputForTesting("proxy.local; id")
        let (smbCfg, _) = try ctrl.buildValidatedConfigForTesting().get()
        #expect(smbCfg.maxConcurrentTransfers == 2)
        #expect(smbCfg.connectTimeoutSeconds == 25)
        #expect(smbCfg.keepAliveIntervalSeconds == nil)
        #expect(smbCfg.customProxy == nil)

        // Switching back to SFTP validates proxy injection and rejects it
        ctrl.setProtocolForTesting(.sftp)
        ctrl.setProxyModeForTesting(.http)
        ctrl.setProxyHostInputForTesting("proxy.local; id")
        if case .success = ctrl.buildValidatedConfigForTesting() {
            Issue.record("Expected ConnectServerWindowController to reject proxy host injection")
        }

        // Valid SFTP advanced fields pass validation
        ctrl.setProxyHostInputForTesting("proxy.example.com")
        ctrl.setProxyPortInputForTesting("8080")
        ctrl.setProxyUserInputForTesting("corpuser")
        ctrl.setControlPersistInputForTesting("180")
        let (sftpCfg, _) = try ctrl.buildValidatedConfigForTesting().get()
        #expect(sftpCfg.maxConcurrentTransfers == 2)
        #expect(sftpCfg.connectTimeoutSeconds == 25)
        #expect(sftpCfg.keepAliveIntervalSeconds == 30)
        #expect(sftpCfg.controlPersistSeconds == 180)
        #expect(sftpCfg.customProxy == ServerProxyConfig(mode: .http, host: "proxy.example.com", port: 8080, username: "corpuser"))

        // Out-of-range maxConcurrent fails validation
        ctrl.setMaxConcurrentInputForTesting("99")
        if case .success = ctrl.buildValidatedConfigForTesting() {
            Issue.record("Expected maxConcurrent=99 to fail validation")
        }
    }
}
