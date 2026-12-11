import AppKit
import Foundation
import Security

/// 系统钥匙串凭据读写（远程服务器密码绝不写入 JSON）。
public enum KeychainHelper {
    private static let service = "com.gotoo.app.server"

    @discardableResult
    public static func savePassword(_ password: String, account: String) -> Bool {
        let data = Data(password.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(matchQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess {
            return true
        }
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    public static func loadPassword(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public static func deletePassword(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 远程存储与网络盘服务：纯 Swift WebDAV PROPFIND + SFTP 批处理 + SMB/FTP 系统挂载。
public enum NetworkService {

    // MARK: - WebDAV HTTP 请求与解析

    public static func buildWebDAVURL(config: ServerConnectionConfig, remotePath: String) -> URL? {
        let scheme = config.useTLS ? "https" : "http"
        let normalized = remotePath.hasPrefix("/") ? remotePath : "/\(remotePath)"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = config.host
        comps.port = config.port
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
        timeoutInterval: TimeInterval = 20
    ) -> URLRequest? {
        guard let url = buildWebDAVURL(config: config, remotePath: remotePath) else {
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

    public static func listWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?
    ) async -> Result<[FileEntry], FileOpError> {
        let propBody = Data("""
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
        guard let request = makeWebDAVRequest(
            method: "PROPFIND",
            config: config,
            remotePath: remotePath,
            password: password,
            headers: [
                "Depth": "1",
                "Content-Type": "application/xml; charset=utf-8",
            ],
            body: propBody
        ), let url = request.url else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    return .failure(FileOpError(message: "WebDAV 响应错误：HTTP \(http.statusCode)"))
                }
                if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
                   contentType.contains("text/html") {
                    return .failure(FileOpError(message: "WebDAV 返回了 HTML 登录页而非目录 XML，请检查认证信息"))
                }
            }
            let parser = WebDAVXMLParser(baseURL: url)
            guard let entries = parser.parseStrict(data: data) else {
                return .failure(FileOpError(message: "WebDAV 响应不是有效的 XML 目录列表"))
            }
            return .success(entries)
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }
    }

    public static func downloadWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL
    ) async -> OpResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = downloadWebDAVStreaming(config: config, remotePath: remotePath, password: password, to: localURL)
                continuation.resume(returning: res)
            }
        }
    }

    public static func downloadWebDAVStreaming(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) -> OpResult {
        guard let request = makeWebDAVRequest(method: "GET", config: config, remotePath: remotePath, password: password, timeoutInterval: 120) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        let delegate = StreamingTransferDelegate(destinationURL: localURL, onProgress: onProgress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        onTaskCreated?(task)
        task.resume()
        return delegate.wait()
    }

    public static func uploadWebDAV(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?
    ) async -> OpResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = uploadWebDAVStreaming(localURL: localURL, config: config, remotePath: remotePath, password: password)
                continuation.resume(returning: res)
            }
        }
    }

    public static func uploadWebDAVStreaming(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) -> OpResult {
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "本地文件不存在：\(localURL.lastPathComponent)"))
        }
        guard let request = makeWebDAVRequest(
            method: "PUT",
            config: config,
            remotePath: remotePath,
            password: password,
            headers: ["Content-Type": "application/octet-stream"],
            body: nil,
            timeoutInterval: 120
        ) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        let delegate = StreamingTransferDelegate(destinationURL: nil, onProgress: onProgress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.uploadTask(with: request, fromFile: localURL)
        onTaskCreated?(task)
        task.resume()
        return delegate.wait()
    }

    public static func createWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?
    ) async -> OpResult {
        guard let request = makeWebDAVRequest(method: "MKCOL", config: config, remotePath: remotePath, password: password) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "新建远程目录失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }
    }

    public static func deleteWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?
    ) async -> OpResult {
        guard let request = makeWebDAVRequest(method: "DELETE", config: config, remotePath: remotePath, password: password) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "删除远程项目失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }
    }

    public static func moveWebDAV(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?
    ) async -> OpResult {
        guard let destURL = buildWebDAVURL(config: config, remotePath: toPath),
              let request = makeWebDAVRequest(
                method: "MOVE",
                config: config,
                remotePath: fromPath,
                password: password,
                headers: ["Destination": destURL.absoluteString, "Overwrite": "T"]
              ) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "移动/重命名失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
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
            "authorized_keys", "authorized_keys2", "environment"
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
            return .failure(FileOpError(message: "修改私钥权限失败：\(error.localizedDescription)"))
        }
    }

    public static func escapeSFTPPath(_ path: String) -> String {
        let cleaned = path
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
        let escaped = cleaned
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
              !host.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" }) else {
            return .failure(FileOpError(message: "无效的 SFTP 主机地址"))
        }
        guard (1...65535).contains(config.port) else {
            return .failure(FileOpError(message: "无效的 SFTP 端口号：\(config.port)"))
        }
        let targetUser = config.username.isEmpty ? NSUserName() : config.username
        guard !targetUser.hasPrefix("-"),
              !targetUser.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" || $0 == "@" }) else {
            return .failure(FileOpError(message: "无效的 SFTP 用户名"))
        }
        return .success("\(targetUser)@\(host)")
    }

    private static func runSFTPBatch(
        config: ServerConnectionConfig,
        commands: [String],
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<String, FileOpError> {
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(err)
        }

        var args = [
            "-P", "\(config.port)",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=8",
        ]
        if let rawKey = config.sshIdentityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawKey.isEmpty {
            guard !rawKey.hasPrefix("-"), !rawKey.contains(where: { $0.isNewline || $0 == "\0" }) else {
                return .failure(FileOpError(message: "无效的 SSH 私钥文件路径"))
            }
            args.append(contentsOf: ["-i", rawKey, "-o", "IdentitiesOnly=yes"])
        }
        args.append(contentsOf: ["--", targetSpec])

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        process.arguments = args
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = LockedStreamBuffer()
        let errBox = LockedStreamBuffer()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { outBox.append(chunk) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errBox.append(chunk) }
        }

        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            try? inPipe.fileHandleForWriting.close()
        }
        do {
            onProcessCreated?(process)
            try process.run()
            let script = (commands + ["bye", ""]).joined(separator: "\n")
            try? inPipe.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try? inPipe.fileHandleForWriting.close()
            process.waitUntilExit()

            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            outBox.append(outPipe.fileHandleForReading.readDataToEndOfFile())
            errBox.append(errPipe.fileHandleForReading.readDataToEndOfFile())
            let fullOut = outBox.snapshot()
            let fullErr = errBox.snapshot()

            let output = String(data: fullOut, encoding: .utf8) ?? ""
            let errOut = String(data: fullErr, encoding: .utf8) ?? ""
            if process.terminationStatus != 0 {
                let msg = errOut.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(FileOpError(message: msg.isEmpty ? "SFTP 操作失败（请确认已配置 SSH 私钥或公钥免密）" : msg))
            }
            return .success(output)
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            return .failure(FileOpError(message: error.localizedDescription))
        }
    }

    public static func listSFTP(
        config: ServerConnectionConfig,
        remotePath: String
    ) -> Result<[FileEntry], FileOpError> {
        let normalized = remotePath.isEmpty ? "/" : remotePath
        switch validatedSFTPPath(normalized) {
        case .failure(let err): return .failure(err)
        case .success(let escaped):
            return runSFTPBatch(config: config, commands: ["ls -la \(escaped)"]).map { output in
                parseSFTPLongListing(output, config: config, parentPath: normalized)
            }
        }
    }

    public static func downloadSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath),
              case .success(let escLocal) = validatedSFTPPath(localURL.path) else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        do {
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }
        onProgress?(0.05, 0, 0)
        let res = runSFTPBatch(config: config, commands: ["get -r \(escRemote) \(escLocal)"], onProcessCreated: onProcessCreated).map { _ in () }
        if case .success = res {
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, finalSize, finalSize)
        }
        return res
    }

    public static func uploadSFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escLocal) = validatedSFTPPath(localURL.path),
              case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        let total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        onProgress?(0.05, 0, total)
        let res = runSFTPBatch(config: config, commands: ["put -r \(escLocal) \(escRemote)"], onProcessCreated: onProcessCreated).map { _ in () }
        if case .success = res {
            onProgress?(1.0, total, total)
        }
        return res
    }

    public static func createSFTPDirectory(config: ServerConnectionConfig, remotePath: String) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(config: config, commands: ["mkdir \(escRemote)"]).map { _ in () }
    }

    public static func deleteSFTP(config: ServerConnectionConfig, remotePath: String, isDirectory: Bool) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        let cmd = isDirectory ? "rmdir \(escRemote)" : "rm \(escRemote)"
        return runSFTPBatch(config: config, commands: [cmd]).map { _ in () }
    }

    public static func renameSFTP(config: ServerConnectionConfig, fromPath: String, toPath: String) -> OpResult {
        guard case .success(let escFrom) = validatedSFTPPath(fromPath),
              case .success(let escTo) = validatedSFTPPath(toPath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(config: config, commands: ["rename \(escFrom) \(escTo)"]).map { _ in () }
    }

    public static func parseSFTPLongListing(
        _ output: String,
        config: ServerConnectionConfig,
        parentPath: String
    ) -> [FileEntry] {
        var entries: [FileEntry] = []
        let base = parentPath.hasSuffix("/") ? String(parentPath.dropLast()) : parentPath
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  trimmed.hasPrefix("d") || trimmed.hasPrefix("-") || trimmed.hasPrefix("l") else { continue }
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
            let fullRemote = "\(base)/\(name)"
            var comps = URLComponents()
            comps.scheme = "sftp"
            comps.host = config.host
            comps.port = config.port
            comps.path = fullRemote
            if let url = comps.url {
                entries.append(FileEntry(
                    url: url,
                    name: name,
                    isDirectory: isDir,
                    isSymlink: isSymlink,
                    fileSize: isDir ? nil : sizeVal,
                    isRemote: true
                ))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - SMB / FTP 挂载

    public static func openNativeMount(config: ServerConnectionConfig) -> OpResult {
        var comps = URLComponents()
        comps.scheme = config.kind == .smb ? "smb" : (config.kind == .ftp ? "ftp" : (config.kind == .sftp ? "sftp" : (config.useTLS ? "https" : "http")))
        comps.host = config.host
        comps.port = config.port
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
        return .failure(FileOpError(message: "系统无法打开连接：\(config.displayURL)"))
    }
}

private final class LockedStreamBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }
    func snapshot() -> Data {
        lock.withLock { data }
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

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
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
        let resolvedURL = URL(string: href, relativeTo: baseURL)?.absoluteURL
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

        entries.append(FileEntry(
            url: itemURL,
            name: title,
            isDirectory: isCollection,
            fileSize: isCollection ? nil : contentLength,
            modificationDate: lastModified,
            isRemote: true
        ))
    }
}

private final class StreamingTransferDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let destinationURL: URL?
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: OpResult = .failure(FileOpError(message: "传输未完成"))

    init(destinationURL: URL?, onProgress: (@Sendable (Double, Int64, Int64) -> Void)?) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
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
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let ratio = totalBytesExpectedToWrite > 0 ? min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : 0
        onProgress?(ratio, totalBytesWritten, max(0, totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(FileOpError(message: "下载失败：HTTP \(http.statusCode)")))
            return
        }
        guard let dest = destinationURL else {
            finish(.success(()))
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: location, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: location, to: dest)
            }
            let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, size, size)
            finish(.success(()))
        } catch {
            finish(.failure(FileOpError(message: error.localizedDescription)))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let ratio = totalBytesExpectedToSend > 0 ? min(0.99, Double(totalBytesSent) / Double(totalBytesExpectedToSend)) : 0
        onProgress?(ratio, totalBytesSent, max(0, totalBytesExpectedToSend))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(FileOpError(message: error.localizedDescription)))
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
