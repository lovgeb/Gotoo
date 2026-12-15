import AppKit
import Darwin
import Foundation
import GotooAI

/// 系统钥匙串凭据读写（远程服务器密码绝不写入 JSON）。
public enum KeychainHelper {
    static let service = "com.gotoo.app.server"

    @discardableResult
    public static func savePassword(_ password: String, account: String) -> Bool {
        KeychainStore.save(password, service: service, account: account)
    }

    public static func loadPassword(account: String) -> String? {
        KeychainStore.load(service: service, account: account)
    }

    public static func deletePassword(account: String) {
        KeychainStore.delete(service: service, account: account)
    }
}

/// 远程存储与网络盘服务：纯 Swift WebDAV PROPFIND + SFTP 批处理 + SMB/FTP 系统挂载。
public enum NetworkService {

    // MARK: - WebDAV HTTP 请求与解析

    public static func buildWebDAVURL(
        config: ServerConnectionConfig,
        remotePath: String,
        ensureTrailingSlash: Bool = false
    ) -> URL? {
        let scheme = config.useTLS ? "https" : "http"
        var normalized = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { normalized = "/" }
        if !normalized.hasPrefix("/") { normalized = "/\(normalized)" }
        if ensureTrailingSlash && !normalized.hasSuffix("/") {
            normalized += "/"
        }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = config.host
        let isDefaultPort = (config.useTLS && config.port == 443) || (!config.useTLS && config.port == 80)
        comps.port = isDefaultPort ? nil : config.port
        comps.path = normalized
        return comps.url
    }

    public static func makeWebDAVRequest(
        method: String,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutInterval: TimeInterval = 20,
        ensureTrailingSlash: Bool = false
    ) -> URLRequest? {
        guard let url = buildWebDAVURL(config: config, remotePath: remotePath, ensureTrailingSlash: ensureTrailingSlash) else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = method
        if !config.username.isEmpty {
            let token = Data("\(config.username):\(password ?? "")".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = body
        return request
    }

    internal static func makeWebDAVConfiguration(
        tailscaleRoute: TailscaleDialRoute?,
        timeoutInterval: TimeInterval
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutInterval
        cfg.timeoutIntervalForResource = max(60, timeoutInterval * 4)
        if let route = tailscaleRoute,
            let proxyHost = route.httpProxyHost,
            let proxyPort = route.httpProxyPort
        {
            var proxyDict: [AnyHashable: Any] = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: proxyHost,
                kCFNetworkProxiesHTTPPort as String: proxyPort,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: proxyHost,
                kCFNetworkProxiesHTTPSPort as String: proxyPort,
            ]
            if let proxyUsername = route.proxyUsername, !proxyUsername.isEmpty,
                let proxyPassword = route.proxyPassword, !proxyPassword.isEmpty
            {
                proxyDict[kCFProxyUsernameKey as String] = proxyUsername
                proxyDict[kCFProxyPasswordKey as String] = proxyPassword
            }
            cfg.connectionProxyDictionary = proxyDict
        }
        return cfg
    }

    private static func performWebDAVDataRequest(
        _ request: URLRequest,
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?
    ) async throws -> (Data, URLResponse) {
        let sessionCfg = makeWebDAVConfiguration(tailscaleRoute: tailscaleRoute, timeoutInterval: request.timeoutInterval)
        let delegate = WebDAVSessionDelegate(
            host: config.host,
            allowInsecureTLS: config.allowInsecureTLS,
            tailscaleRoute: tailscaleRoute
        )
        let session = URLSession(configuration: sessionCfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    public static func listWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> Result<[FileEntry], FileOpError> {
        let propBody = Data(
            """
            <?xml version="1.0" encoding="utf-8" ?>
            <D:propfind xmlns:D="DAV:">
              <D:prop>
                <D:displayname/>
                <D:getcontentlength/>
                <D:getlastmodified/>
                <D:resourcetype/>
              </D:prop>
            </D:propfind>
            """.utf8)
        guard
            let request = makeWebDAVRequest(
                method: "PROPFIND",
                config: config,
                remotePath: remotePath,
                password: password,
                headers: [
                    "Depth": "1",
                    "Content-Type": "application/xml; charset=utf-8",
                ],
                body: propBody,
                ensureTrailingSlash: true
            ), let url = request.url
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }

        do {
            let (data, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    return .failure(FileOpError(message: "WebDAV 响应错误：HTTP \(http.statusCode)"))
                }
                if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
                    contentType.contains("text/html")
                {
                    return .failure(FileOpError(message: "WebDAV 返回了 HTML 登录页而非目录 XML，请检查认证信息"))
                }
            }
            let parser = WebDAVXMLParser(baseURL: url)
            guard let entries = parser.parseStrict(data: data) else {
                return .failure(FileOpError(message: "WebDAV 响应不是有效的 XML 目录列表"))
            }
            return .success(entries)
        } catch {
            return .failure(FileOpError.from(error, action: "读取远程目录"))
        }
    }

    public static func downloadWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = downloadWebDAVStreaming(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: localURL,
                    tailscaleRoute: tailscaleRoute
                )
                continuation.resume(returning: res)
            }
        }
    }

    public static func downloadWebDAVStreaming(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) -> OpResult {
        guard let request = makeWebDAVRequest(method: "GET", config: config, remotePath: remotePath, password: password, timeoutInterval: 120) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        let delegate = StreamingTransferDelegate(
            destinationURL: localURL,
            host: config.host,
            allowInsecureTLS: config.allowInsecureTLS,
            tailscaleRoute: tailscaleRoute,
            onProgress: onProgress
        )
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let sessionCfg = makeWebDAVConfiguration(tailscaleRoute: tailscaleRoute, timeoutInterval: 120)
        let session = URLSession(configuration: sessionCfg, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        task.resume()
        onTaskCreated?(task)
        return delegate.wait()
    }

    public static func uploadWebDAV(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = uploadWebDAVStreaming(
                    localURL: localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
                continuation.resume(returning: res)
            }
        }
    }

    public static func uploadWebDAVStreaming(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) -> OpResult {
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "本地文件不存在：\(localURL.lastPathComponent)"))
        }
        guard
            let request = makeWebDAVRequest(
                method: "PUT",
                config: config,
                remotePath: remotePath,
                password: password,
                headers: ["Content-Type": "application/octet-stream"],
                body: nil,
                timeoutInterval: 120
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        let delegate = StreamingTransferDelegate(
            destinationURL: nil,
            host: config.host,
            allowInsecureTLS: config.allowInsecureTLS,
            tailscaleRoute: tailscaleRoute,
            onProgress: onProgress
        )
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let sessionCfg = makeWebDAVConfiguration(tailscaleRoute: tailscaleRoute, timeoutInterval: 120)
        let session = URLSession(configuration: sessionCfg, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.uploadTask(with: request, fromFile: localURL)
        task.resume()
        onTaskCreated?(task)
        return delegate.wait()
    }

    public static func createWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        guard
            let request = makeWebDAVRequest(
                method: "MKCOL",
                config: config,
                remotePath: remotePath,
                password: password,
                ensureTrailingSlash: true
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "新建远程目录失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "新建远程目录"))
        }
    }

    public static func deleteWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        guard let request = makeWebDAVRequest(method: "DELETE", config: config, remotePath: remotePath, password: password) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "删除远程项目失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "删除远程项目"))
        }
    }

    public static func moveWebDAV(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        guard let destURL = buildWebDAVURL(config: config, remotePath: toPath),
            let request = makeWebDAVRequest(
                method: "MOVE",
                config: config,
                remotePath: fromPath,
                password: password,
                headers: ["Destination": destURL.absoluteString, "Overwrite": "T"]
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "移动/重命名失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "移动或重命名远程项目"))
        }
    }

    /// 纯 Swift XMLParser 解析 WebDAV multistatus 响应（可直接离线单元测试）。
    public static func parseWebDAVMultiStatus(data: Data, requestURL: URL) -> [FileEntry] {
        let parser = WebDAVXMLParser(baseURL: requestURL)
        return parser.parse(data: data)
    }

    // MARK: - SFTP 私钥发现、权限检查与文件操作

    public struct SSHIdentityCandidate: Sendable, Hashable {
        public let path: String
        public let name: String
        public let posixPermissions: Int?
        public let isPermissionsSecure: Bool
    }

    public static func discoverSSHIdentityFiles(sshDirectory: URL? = nil) -> [SSHIdentityCandidate] {
        let fm = FileManager.default
        let dir = sshDirectory ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            return []
        }
        let ignoredNames: Set<String> = [
            ".ds_store", "config", "known_hosts", "known_hosts.old",
            "authorized_keys", "authorized_keys2", "environment",
        ]
        var items: [SSHIdentityCandidate] = []
        for u in urls {
            let name = u.lastPathComponent
            let lower = name.lowercased()
            if lower.hasSuffix(".pub") || ignoredNames.contains(lower) || lower.hasPrefix("agent") {
                continue
            }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                continue
            }
            let perm = (try? fm.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue
            let secure = perm.map { ($0 & 0o077) == 0 } ?? false
            items.append(SSHIdentityCandidate(path: u.path, name: name, posixPermissions: perm, isPermissionsSecure: secure))
        }
        let priority = ["id_ed25519", "id_rsa", "id_ecdsa", "id_dsa"]
        return items.sorted { a, b in
            let pa = priority.firstIndex(of: a.name) ?? Int.max
            let pb = priority.firstIndex(of: b.name) ?? Int.max
            if pa != pb { return pa < pb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    public static func fixSSHKeyPermissions(path: String) -> OpResult {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "修改私钥权限"))
        }
    }

    public static func escapeSFTPPath(_ path: String) -> String {
        let cleaned =
            path
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
        let escaped =
            cleaned
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    public static func validatedSFTPPath(_ path: String) -> Result<String, FileOpError> {
        if path.contains("\n") || path.contains("\r") || path.contains("\0") {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        if path.hasPrefix("-") {
            return .failure(FileOpError(message: "SFTP 路径不能以 '-' 开头"))
        }
        if path.split(separator: "/").contains("..") {
            return .failure(FileOpError(message: "SFTP 路径不允许 '..' 上级穿越段"))
        }
        return .success(escapeSFTPPath(path))
    }

    private static func validateSSHHostAndUser(config: ServerConnectionConfig) -> Result<String, FileOpError> {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty,
            !host.hasPrefix("-"),
            !host.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" })
        else {
            return .failure(FileOpError(message: "无效的 SFTP 主机地址"))
        }
        if (host.contains("[") || host.contains("]")) && !(host.hasPrefix("[") && host.hasSuffix("]")) {
            return .failure(FileOpError(message: "无效的 SFTP 主机地址"))
        }
        guard (1...65535).contains(config.port) else {
            return .failure(FileOpError(message: "无效的 SFTP 端口号：\(config.port)"))
        }
        let cleanUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetUser = cleanUser.isEmpty ? NSUserName() : cleanUser
        guard !targetUser.hasPrefix("-"),
            !targetUser.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" || $0 == "@" })
        else {
            return .failure(FileOpError(message: "无效的 SFTP 用户名"))
        }
        let formattedHost: String
        if host.contains(":") && !(host.hasPrefix("[") && host.hasSuffix("]")) {
            formattedHost = "[\(host)]"
        } else {
            formattedHost = host
        }
        if targetUser.isEmpty {
            return .success(formattedHost)
        }
        return .success("\(targetUser)@\(formattedHost)")
    }

    public static func buildSFTPURL(config: ServerConnectionConfig, remotePath: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "sftp"
        let cleanHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        comps.host = cleanHost
        comps.port = config.port
        var path = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        if !path.hasPrefix("/") {
            path = "/\(path)"
        }
        comps.path = path
        return comps.url
    }

    public static func buildSFTPArguments(
        for config: ServerConnectionConfig,
        usePasswordAuth: Bool = false,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[String], FileOpError> {
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(err)
        }

        var args = [
            "-P", "\(config.port)",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=8",
        ]
        if usePasswordAuth {
            args.append(contentsOf: [
                "-o", "PreferredAuthentications=publickey,keyboard-interactive,password",
                "-o", "NumberOfPasswordPrompts=1",
            ])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }
        if let rawKey = config.sshIdentityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawKey.isEmpty
        {
            let expandedKey = (rawKey as NSString).expandingTildeInPath
            guard !expandedKey.hasPrefix("-"),
                !expandedKey.contains(where: { $0.isNewline || $0 == "\0" })
            else {
                return .failure(FileOpError(message: "无效的 SSH 私钥文件路径"))
            }
            args.append(contentsOf: ["-i", expandedKey, "-o", "IdentitiesOnly=yes"])
        }
        if let rawJump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawJump.isEmpty
        {
            switch SSHConnectionService.validateToken(rawJump, fieldName: "ProxyJump 跳板机", allowAt: true) {
            case .success(let jump):
                args.append(contentsOf: ["-J", jump])
            case .failure(let err):
                return .failure(err)
            }
        } else if let tailscaleRoute {
            args.append(contentsOf: ["-o", "ProxyCommand=\(tailscaleRoute.openSSHProxyCommand)"])
        }
        args.append(contentsOf: ["--", targetSpec])
        return .success(args)
    }

    public static func friendlySSHErrorMessage(from rawError: String, fallback: String) -> String {
        let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let lower = trimmed.lowercased()
        if lower.contains("unprotected private key file") {
            return "SSH 私钥文件权限过宽，OpenSSH 已拒绝（请在连接弹窗中修复为 0600）"
        }
        if lower.contains("permission denied") {
            return "SSH/SFTP 认证失败：请检查用户名、密码或私钥（\(trimmed)）"
        }
        if lower.contains("connection refused") {
            return "远程主机拒绝连接（端口未开放或 SSH 服务未启动）"
        }
        if lower.contains("could not resolve hostname") || lower.contains("nodename nor servname provided") {
            return "无法解析主机地址（若使用 Tailscale MagicDNS，请确认 Tailscale 已连接）"
        }
        if lower.contains("operation timed out") || lower.contains("connection timed out") {
            return "连接远程主机超时（请检查网络、防火墙或 Tailscale 连通性）"
        }
        if lower.contains("host key verification failed") {
            return "主机指纹校验失败（~/.ssh/known_hosts 存在旧记录）"
        }
        if lower.contains("no such file or directory") {
            return "远程路径不存在"
        }
        return trimmed
    }

    private static func runSFTPBatch(
        config: ServerConnectionConfig,
        commands: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 25,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<String, FileOpError> {
        let hasPassword = (password?.isEmpty == false)
        let args: [String]
        switch buildSFTPArguments(for: config, usePasswordAuth: hasPassword, tailscaleRoute: tailscaleRoute) {
        case .success(let built): args = built
        case .failure(let err): return .failure(err)
        }

        var askpassDir: URL?
        var env = ProcessInfo.processInfo.environment
        if hasPassword, let pwd = password {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-askpass-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let scriptURL = dir.appendingPathComponent("askpass.sh")
                let scriptContent = "#!/bin/sh\nprintf '%s\\n' \"$GOTOO_SFTP_PASSWORD\"\n"
                try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
                askpassDir = dir
                env["GOTOO_SFTP_PASSWORD"] = pwd
                env["SSH_ASKPASS"] = scriptURL.path
                env["SSH_ASKPASS_REQUIRE"] = "force"
                env["DISPLAY"] = env["DISPLAY"] ?? "gotoo:0"
            } catch {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        process.arguments = args
        process.environment = env
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = LockedDataBuffer()
        let errBox = LockedDataBuffer()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { outBox.append(chunk) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errBox.append(chunk) }
        }

        let finishSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finishSem.signal()
        }

        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            try? inPipe.fileHandleForWriting.close()
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }
        do {
            onProcessCreated?(process)
            try process.run()
            let script = (commands + ["bye", ""]).joined(separator: "\n")
            try? inPipe.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try? inPipe.fileHandleForWriting.close()

            if finishSem.wait(timeout: .now() + max(5.0, timeoutSeconds)) == .timedOut {
                let pid = process.processIdentifier
                if pid > 0 {
                    _ = kill(pid, SIGCONT)
                }
                process.terminate()
                if finishSem.wait(timeout: .now() + 0.8) == .timedOut {
                    if pid > 0 {
                        _ = kill(pid, SIGKILL)
                        _ = finishSem.wait(timeout: .now() + 0.5)
                    }
                }
                return .failure(FileOpError(message: "SFTP 操作超时，请检查网络连接或服务器响应"))
            }

            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            outBox.append((try? outPipe.fileHandleForReading.readToEnd()) ?? Data())
            errBox.append((try? errPipe.fileHandleForReading.readToEnd()) ?? Data())
            let fullOut = outBox.snapshot()
            let fullErr = errBox.snapshot()

            let output = String(data: fullOut, encoding: .utf8) ?? ""
            let errOut = String(data: fullErr, encoding: .utf8) ?? ""
            if process.terminationStatus != 0 {
                return .failure(
                    FileOpError(
                        message: friendlySSHErrorMessage(
                            from: errOut,
                            fallback: "SFTP 操作失败（请确认密码、SSH 私钥或免密配置）"
                        )
                    ))
            }
            return .success(output)
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            return .failure(FileOpError.from(error, action: "执行远程命令"))
        }
    }

    public static func listSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[FileEntry], FileOpError> {
        listSFTPWithResolvedPath(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map(\.entries)
    }

    public static func listSFTPWithResolvedPath(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<(entries: [FileEntry], resolvedPath: String), FileOpError> {
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" {
            return runSFTPBatch(
                config: config,
                commands: ["pwd", "ls -la"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { output in
                let resolved = parseSFTPWorkingDirectory(output) ?? "/"
                let entries = parseSFTPLongListing(output, config: config, parentPath: resolved)
                return (entries, resolved)
            }
        }
        if trimmed.hasPrefix("~/") {
            let rel = String(trimmed.dropFirst(2))
            switch validatedSFTPPath(rel) {
            case .failure(let err): return .failure(err)
            case .success(let escapedRel):
                return runSFTPBatch(
                    config: config,
                    commands: ["pwd", "ls -la \(escapedRel)"],
                    password: password,
                    tailscaleRoute: tailscaleRoute
                ).map { output in
                    let home = parseSFTPWorkingDirectory(output) ?? "/"
                    let base = home == "/" ? "" : (home.hasSuffix("/") ? String(home.dropLast()) : home)
                    let resolved = "\(base)/\(rel)"
                    let entries = parseSFTPLongListing(output, config: config, parentPath: resolved)
                    return (entries, resolved)
                }
            }
        }
        let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        switch validatedSFTPPath(normalized) {
        case .failure(let err): return .failure(err)
        case .success(let escaped):
            return runSFTPBatch(
                config: config,
                commands: ["ls -la \(escaped)"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { output in
                let entries = parseSFTPLongListing(output, config: config, parentPath: normalized)
                return (entries, normalized)
            }
        }
    }

    private static func parseSFTPWorkingDirectory(_ output: String) -> String? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = trimmed.range(of: "Remote working directory:", options: .caseInsensitive) {
                let path = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    return path
                }
            }
        }
        return nil
    }

    public static func downloadSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath),
            case .success(let escLocal) = validatedSFTPPath(localURL.path)
        else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        do {
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "创建下载目标目录"))
        }
        onProgress?(0.05, 0, 0)
        let res = runSFTPBatch(
            config: config,
            commands: ["get -r \(escRemote) \(escLocal)"],
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 300,
            onProcessCreated: onProcessCreated
        ).map { _ in () }
        if case .success = res {
            let sourceURL = buildSFTPURL(config: config, remotePath: remotePath)
            if case .failure(let quarantineError) = FileQuarantine.apply(to: localURL, sourceURL: sourceURL) {
                return .failure(quarantineError)
            }
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, finalSize, finalSize)
        }
        return res
    }

    public static func uploadSFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escLocal) = validatedSFTPPath(localURL.path),
            case .success(let escRemote) = validatedSFTPPath(remotePath)
        else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        let total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        onProgress?(0.05, 0, total)
        let res = runSFTPBatch(
            config: config,
            commands: ["put -r \(escLocal) \(escRemote)"],
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 300,
            onProcessCreated: onProcessCreated
        ).map { _ in () }
        if case .success = res {
            onProgress?(1.0, total, total)
        }
        return res
    }

    public static func createSFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(
            config: config,
            commands: ["mkdir \(escRemote)"],
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func buildSFTPPostOrderDeleteCommands(
        rootPath: String,
        childrenProvider: (String) -> Result<[FileEntry], FileOpError>,
        isCancelled: () -> Bool = { false }
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []
        var visited: Set<String> = []

        func normalizePath(_ raw: String) -> String {
            var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.contains("//") {
                p = p.replacingOccurrences(of: "//", with: "/")
            }
            if p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p.isEmpty ? "/" : p
        }

        func walk(directoryPath: String) -> FileOpError? {
            if isCancelled() {
                return FileOpError(message: "SFTP 删除已取消")
            }
            let normalized = normalizePath(directoryPath)
            guard visited.insert(normalized).inserted else {
                return nil
            }
            guard case .success(let escDir) = validatedSFTPPath(normalized) else {
                return FileOpError(message: "SFTP 路径包含非法控制字符或换行符")
            }
            let children: [FileEntry]
            switch childrenProvider(normalized) {
            case .success(let list):
                children = list
            case .failure(let err):
                return err
            }
            for child in children {
                if isCancelled() {
                    return FileOpError(message: "SFTP 删除已取消")
                }
                if child.name == "." || child.name == ".." || child.name.isEmpty {
                    continue
                }
                let childPath: String
                if let parsed = RemoteLocationURL.parse(child.url) {
                    childPath = normalizePath(parsed.remotePath)
                } else if !child.url.path.isEmpty && child.url.path != "/" {
                    childPath = normalizePath(child.url.path)
                } else {
                    let prefix = normalized == "/" ? "" : normalized
                    childPath = normalizePath("\(prefix)/\(child.name)")
                }
                let expectedPrefix = normalized == "/" ? "/" : "\(normalized)/"
                guard childPath != "/", childPath != normalized, childPath.hasPrefix(expectedPrefix) else {
                    return FileOpError(message: "检测到越界或非法的 SFTP 子路径：\(child.name)")
                }
                if child.isDirectory && !child.isSymlink {
                    if let err = walk(directoryPath: childPath) {
                        return err
                    }
                } else {
                    guard case .success(let escChild) = validatedSFTPPath(childPath) else {
                        return FileOpError(message: "SFTP 路径包含非法控制字符或换行符")
                    }
                    commands.append("rm \(escChild)")
                }
            }
            commands.append("rmdir \(escDir)")
            return nil
        }

        guard normalizePath(rootPath) != "/" else {
            return .failure(FileOpError(message: "拒绝递归删除远程根目录"))
        }
        if let err = walk(directoryPath: rootPath) {
            return .failure(err)
        }
        return .success(commands)
    }

    public static func deleteSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        if !isDirectory {
            return runSFTPBatch(
                config: config,
                commands: ["rm \(escRemote)"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { _ in () }
        }
        let commandsResult = buildSFTPPostOrderDeleteCommands(
            rootPath: remotePath,
            childrenProvider: { dirPath in
                listSFTP(
                    config: config,
                    remotePath: dirPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            },
            isCancelled: isCancelled
        )
        switch commandsResult {
        case .failure(let err):
            return .failure(err)
        case .success(let commands):
            guard !commands.isEmpty else {
                return .success(())
            }
            if isCancelled() {
                return .failure(FileOpError(message: "SFTP 删除已取消"))
            }
            return runSFTPBatch(
                config: config,
                commands: commands,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: 120
            ).map { _ in () }
        }
    }

    public static func renameSFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let escFrom) = validatedSFTPPath(fromPath),
            case .success(let escTo) = validatedSFTPPath(toPath)
        else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(
            config: config,
            commands: ["rename \(escFrom) \(escTo)"],
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func parseSFTPLongListing(
        _ output: String,
        config: ServerConnectionConfig,
        parentPath: String
    ) -> [FileEntry] {
        var entries: [FileEntry] = []
        var base = parentPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.contains("//") {
            base = base.replacingOccurrences(of: "//", with: "/")
        }
        if base == "/" {
            base = ""
        } else {
            if !base.isEmpty && !base.hasPrefix("/") {
                base = "/\(base)"
            }
            if base.hasSuffix("/") {
                base = String(base.dropLast())
            }
        }
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                trimmed.hasPrefix("d") || trimmed.hasPrefix("-") || trimmed.hasPrefix("l")
            else { continue }
            let parts = trimmed.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 9 else { continue }
            let rawName = String(parts[8])
            let isSymlink = trimmed.hasPrefix("l")
            let name: String
            if isSymlink, let arrowRange = rawName.range(of: " -> ") {
                name = String(rawName[..<arrowRange.lowerBound])
            } else {
                name = rawName
            }
            if name == "." || name == ".." || name.isEmpty { continue }
            let isDir = trimmed.hasPrefix("d")
            let sizeVal = Int64(parts[4])
            let modDate = parseSFTPDate(month: String(parts[5]), day: String(parts[6]), timeOrYear: String(parts[7]))
            let fullRemote = "\(base)/\(name)"
            if let url = buildSFTPURL(config: config, remotePath: fullRemote) {
                entries.append(
                    FileEntry(
                        url: url,
                        name: name,
                        isDirectory: isDir,
                        isSymlink: isSymlink,
                        fileSize: isDir ? nil : sizeVal,
                        modificationDate: modDate,
                        isRemote: true
                    ))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static let sftpDateWithTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d HH:mm"
        return f
    }()

    private static let sftpDateWithYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d"
        return f
    }()

    private static func parseSFTPDate(month: String, day: String, timeOrYear: String) -> Date? {
        if timeOrYear.contains(":") {
            let year = Calendar.current.component(.year, from: Date())
            return sftpDateWithTimeFormatter.date(from: "\(year) \(month) \(day) \(timeOrYear)")
        }
        return sftpDateWithYearFormatter.date(from: "\(timeOrYear) \(month) \(day)")
    }

    // MARK: - SMB / FTP 挂载与连接测试

    public static func openNativeMount(config: ServerConnectionConfig) -> OpResult {
        var comps = URLComponents()
        comps.scheme = config.kind == .smb ? "smb" : (config.kind == .ftp ? "ftp" : (config.kind == .sftp ? "sftp" : (config.useTLS ? "https" : "http")))
        comps.host = config.host
        let isDefaultSMB = (config.kind == .smb && config.port == 445)
        comps.port = isDefaultSMB ? nil : config.port
        if !config.username.isEmpty { comps.user = config.username }
        let p = config.basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty && p != "/" {
            comps.path = p.hasPrefix("/") ? p : "/\(p)"
        }
        guard let url = comps.url ?? URL(string: config.displayURL) else {
            return .failure(FileOpError(message: "无法构造服务器 URL"))
        }
        if NSWorkspace.shared.open(url) {
            return .success(())
        }
        if config.kind == .ftp {
            return .failure(FileOpError(message: "当前 macOS 访达不支持直接挂载 FTP，请改用 SFTP 或 WebDAV"))
        }
        return .failure(FileOpError(message: "系统无法打开连接：\(config.displayURL)"))
    }

    public static func testConnection(
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        localIdentity: LocalMachineIdentitySnapshot? = nil
    ) async -> Result<String, FileOpError> {
        let identity = localIdentity ?? LocalHostIdentity.current()
        if case .local(let reason) = identity.classify(serverConfig: config),
            (config.kind == .ssh || config.kind == .sftp || config.kind == .smb)
        {
            return .success("检测到本机地址（\(reason.displayDescription)），将直接打开本地目录或终端")
        }

        switch config.kind {
        case .webdav:
            let res = await listWebDAV(config: config, remotePath: config.basePath, password: password, tailscaleRoute: tailscaleRoute)
            return res.map { "WebDAV 连接成功 · 找到 \($0.count) 项" }

        case .sftp:
            return await Task.detached(priority: .userInitiated) {
                let res = listSFTPWithResolvedPath(
                    config: config,
                    remotePath: config.basePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
                return res.map { "SFTP 连接成功 · 目录 \($0.resolvedPath)（\($0.entries.count) 项）" }
            }.value

        case .ssh:
            return await Task.detached(priority: .userInitiated) {
                testSSHConnectionSync(config: config, tailscaleRoute: tailscaleRoute)
            }.value

        case .smb, .ftp:
            return await Task.detached(priority: .userInitiated) {
                testTCPReachability(host: config.host, port: config.port, timeoutSeconds: 5.0)
                    .map { "\(config.kind.rawValue) 端口 \(config.port) 可达，可以挂载连接" }
            }.value
        }
    }

    private static func testSSHConnectionSync(
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?
    ) -> Result<String, FileOpError> {
        let target = SSHLaunchTarget.savedServer(config)
        let built = SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: nil,
            tailscaleCLIPath: nil,
            fallbackUsername: "",
            tailscaleDialRoute: tailscaleRoute
        )
        guard case .success(let spec) = built else {
            if case .failure(let err) = built { return .failure(err) }
            return .failure(FileOpError(message: "无法构建 SSH 连接参数"))
        }

        if spec.executable != "/usr/bin/ssh" {
            return .success("将使用 Tailscale SSH 连接 \(config.host)")
        }

        var probeArgs = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=6",
        ]
        probeArgs.append(contentsOf: spec.arguments)
        probeArgs.append("exit")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = probeArgs
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe

        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in sem.signal() }
        do {
            try process.run()
        } catch {
            return .failure(FileOpError.from(error, action: "测试远程连接"))
        }
        if sem.wait(timeout: .now() + 8.0) == .timedOut {
            process.terminate()
            return .failure(FileOpError(message: "SSH 连接测试超时"))
        }
        let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
        let errText = String(data: errData, encoding: .utf8) ?? ""
        if process.terminationStatus == 0 {
            return .success("SSH 免密连接就绪")
        }
        if errText.localizedCaseInsensitiveContains("permission denied") {
            return .success("SSH 主机可达（连接时将提示输入密码或私钥口令）")
        }
        return .failure(FileOpError(message: friendlySSHErrorMessage(from: errText, fallback: "SSH 连接测试失败")))
    }

    public static func testTCPReachability(host: String, port: Int, timeoutSeconds: TimeInterval = 5.0) -> Result<Void, FileOpError> {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty, (1...65535).contains(port) else {
            return .failure(FileOpError(message: "主机地址或端口无效"))
        }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultList: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(cleanHost, "\(port)", &hints, &resultList)
        guard gai == 0, let head = resultList else {
            let msg = String(cString: gai_strerror(gai))
            return .failure(FileOpError(message: "无法解析地址 \(cleanHost)：\(msg)"))
        }
        defer { freeaddrinfo(head) }

        var lastErrno: Int32 = ETIMEDOUT
        var ptr: UnsafeMutablePointer<addrinfo>? = head
        while let info = ptr {
            defer { ptr = info.pointee.ai_next }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else {
                lastErrno = errno
                continue
            }
            defer { Darwin.close(fd) }

            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            let conn = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if conn == 0 {
                return .success(())
            }
            if errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, Int32(max(1, Int(timeoutSeconds * 1000))))
                if ready > 0 {
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
                    if soErr == 0 {
                        return .success(())
                    }
                    lastErrno = soErr
                } else if ready == 0 {
                    lastErrno = ETIMEDOUT
                } else {
                    lastErrno = errno
                }
            } else {
                lastErrno = errno
            }
        }
        return .failure(FileOpError(message: "连接 \(cleanHost):\(port) 失败：\(String(cString: strerror(lastErrno)))"))
    }
}

internal struct WebDAVSessionPolicy: Sendable {
    let host: String
    let allowInsecureTLS: Bool
    let proxyHost: String?
    let proxyPort: Int?
    let proxyUsername: String?
    let proxyPassword: String?

    init(
        host: String,
        allowInsecureTLS: Bool,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        self.host = host
        self.allowInsecureTLS = allowInsecureTLS
        self.proxyHost = tailscaleRoute?.httpProxyHost
        self.proxyPort = tailscaleRoute?.httpProxyPort
        self.proxyUsername = tailscaleRoute?.proxyUsername
        self.proxyPassword = tailscaleRoute?.proxyPassword
    }

    internal func proxyAuthenticationResponse(
        isProxy: Bool,
        host challengeHost: String,
        port challengePort: Int,
        authenticationMethod: String,
        previousFailureCount: Int
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?)? {
        guard isProxy,
            let proxyUsername, !proxyUsername.isEmpty,
            let proxyPassword, !proxyPassword.isEmpty,
            let proxyHost, !proxyHost.isEmpty,
            let proxyPort,
            challengeHost.caseInsensitiveCompare(proxyHost) == .orderedSame,
            challengePort == proxyPort
        else {
            return nil
        }
        guard authenticationMethod == NSURLAuthenticationMethodHTTPBasic || authenticationMethod == NSURLAuthenticationMethodDefault else {
            return nil
        }
        if previousFailureCount > 0 {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(user: proxyUsername, password: proxyPassword, persistence: .none))
    }

    func handleAuthenticationChallenge(
        _ challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            allowInsecureTLS,
            space.host.caseInsensitiveCompare(host) == .orderedSame,
            let trust = space.serverTrust
        {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if let (disposition, credential) = proxyAuthenticationResponse(
            isProxy: space.isProxy,
            host: space.host,
            port: space.port,
            authenticationMethod: space.authenticationMethod,
            previousFailureCount: challenge.previousFailureCount
        ) {
            completionHandler(disposition, credential)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func handleRedirect(
        task: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: task.originalRequest, responseURL: response.url, newRequest: request, preserveOriginalAuthorizationOnSameOrigin: true))
    }
}

internal final class WebDAVSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: WebDAVSessionPolicy

    init(host: String, allowInsecureTLS: Bool, tailscaleRoute: TailscaleDialRoute? = nil) {
        self.policy = WebDAVSessionPolicy(host: host, allowInsecureTLS: allowInsecureTLS, tailscaleRoute: tailscaleRoute)
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        policy.handleRedirect(task: task, response: response, newRequest: request, completionHandler: completionHandler)
    }
}

private final class WebDAVXMLParser: NSObject, XMLParserDelegate {
    private let baseURL: URL
    private var entries: [FileEntry] = []

    private var inResponse = false
    private var currentText = ""
    private var href: String = ""
    private var displayName: String = ""
    private var contentLength: Int64?
    private var lastModified: Date?
    private var isCollection = false

    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
    private let isoFormatter = ISO8601DateFormatter()
    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func parse(data: Data) -> [FileEntry] {
        parseStrict(data: data) ?? []
    }

    func parseStrict(data: Data) -> [FileEntry]? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { return nil }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        currentText = ""
        if name == "response" {
            inResponse = true
            href = ""
            displayName = ""
            contentLength = nil
            lastModified = nil
            isCollection = false
        } else if inResponse && name == "collection" {
            isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inResponse else { return }
        let name = localName(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "href":
            href = text
        case "displayname":
            displayName = text
        case "getcontentlength":
            contentLength = Int64(text)
        case "getlastmodified":
            lastModified = Self.rfc1123Formatter.date(from: text) ?? isoFormatter.date(from: text)
        case "response":
            inResponse = false
            appendCurrentEntry()
        default:
            break
        }
    }

    private func appendCurrentEntry() {
        let encodedHref = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
        let resolvedURL =
            URL(string: href, relativeTo: baseURL)?.absoluteURL
            ?? URL(string: href)
            ?? URL(string: encodedHref, relativeTo: baseURL)?.absoluteURL
            ?? URL(string: encodedHref)
        guard let itemURL = resolvedURL else { return }
        // 跳过当前目录自身条目
        let normBase = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normItem = itemURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normBase == normItem { return }

        let fallbackName = itemURL.lastPathComponent.removingPercentEncoding ?? itemURL.lastPathComponent
        let title = displayName.isEmpty ? fallbackName : displayName
        guard !title.isEmpty else { return }

        entries.append(
            FileEntry(
                url: itemURL,
                name: title,
                isDirectory: isCollection,
                fileSize: isCollection ? nil : contentLength,
                modificationDate: lastModified,
                isRemote: true
            ))
    }
}

internal final class StreamingTransferDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let destinationURL: URL?
    private let policy: WebDAVSessionPolicy
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: OpResult = .failure(FileOpError(message: "传输未完成"))

    init(
        destinationURL: URL?,
        host: String,
        allowInsecureTLS: Bool,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        self.destinationURL = destinationURL
        self.policy = WebDAVSessionPolicy(host: host, allowInsecureTLS: allowInsecureTLS, tailscaleRoute: tailscaleRoute)
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        policy.handleRedirect(task: task, response: response, newRequest: request, completionHandler: completionHandler)
    }

    func wait() -> OpResult {
        semaphore.wait()
        return lock.withLock { result }
    }

    private func finish(_ res: OpResult) {
        lock.withLock { result = res }
        semaphore.signal()
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: totalBytesWritten, expectedBytes: totalBytesExpectedToWrite, to: onProgress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let dest = destinationURL else {
            finish(TransferDelegateHelpers.validateDownloadHTTPStatus(response: downloadTask.response).map(OpResult.failure) ?? .success(()))
            return
        }
        switch TransferDelegateHelpers.finalizeDownload(
            from: location, to: dest, response: downloadTask.response, currentRequest: downloadTask.currentRequest,
            originalRequest: downloadTask.originalRequest)
        {
        case .success(let size):
            onProgress?(1.0, size, size)
            finish(.success(()))
        case .failure(let err):
            finish(.failure(err))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: totalBytesSent, expectedBytes: totalBytesExpectedToSend, to: onProgress)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(FileOpError.from(error, action: "传输文件")))
            return
        }
        if destinationURL == nil {
            if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(.failure(FileOpError(message: "上传失败：HTTP \(http.statusCode)")))
                return
            }
            onProgress?(1.0, task.countOfBytesSent, max(task.countOfBytesSent, task.countOfBytesExpectedToSend))
            finish(.success(()))
        }
    }
}
