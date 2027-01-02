import CryptoKit
import Darwin
import Foundation
import GotooAI
import os

/// OpenSSH ControlMaster 连接池：为每组 SFTP 服务器配置维护复用控制套接字，
/// 确保套接字路径严格小于 macOS 104 字节 Unix Domain Socket 限制、目录权限为 `0700`，
/// 支持失效套接字检测与自动清理，并在断开或应用退出时关闭所有主连接。
public final class SSHControlMasterPool: Sendable {

    public static let shared = SSHControlMasterPool()

    /// macOS `sockaddr_un.sun_path` 最大 104 字节（含 NUL 终止符）。
    public static let maxUnixSocketPathBytes = 103
    public static let defaultControlPersistSeconds = 300

    private struct TrackedSocket: Sendable {
        let socketPath: String
        let targetSpec: String
        let serverID: UUID
        let host: String
        let port: Int
    }

    private static let socketFileNameByteLength = "/c-".utf8.count + 24 + ".sock".utf8.count

    private let baseDirectoryPath: String
    private let trackedBySocketPath = OSAllocatedUnfairLock(initialState: [String: TrackedSocket]())

    public init(baseDirectoryPath: String? = nil) {
        if let custom = baseDirectoryPath, !custom.isEmpty {
            self.baseDirectoryPath = Self.normalizeDirectoryPath(custom)
        } else {
            self.baseDirectoryPath = Self.makeDefaultSocketDirectory() ?? ""
        }
    }

    /// 供测试或诊断读取套接字所在目录路径。
    public var socketDirectoryPath: String {
        baseDirectoryPath
    }

    /// 为指定服务器配置生成并注册稳定的 ControlPath 套接字路径（保证权限 `0700` 且总长 `< 104` 字节）。
    /// 若目录校验失败或套接字路径超过系统限制，返回 `nil` 以安全降级为非复用 SFTP。
    public func controlSocketPath(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> String? {
        guard let candidate = candidateSocketPath(for: config, targetSpec: targetSpec, tailscaleRoute: tailscaleRoute) else {
            return nil
        }
        guard ensureVerifiedSocketDirectory() else {
            return nil
        }
        let normalizedHost = config.host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        trackedBySocketPath.withLock {
            $0[candidate] = TrackedSocket(
                socketPath: candidate,
                targetSpec: targetSpec,
                serverID: config.id,
                host: normalizedHost,
                port: config.port
            )
        }
        return candidate
    }

    /// 生成 OpenSSH `ControlMaster=auto`、`ControlPersist` 与 `ControlPath` 参数列表。
    public static func controlMasterArguments(
        socketPath: String,
        persistSeconds: Int = defaultControlPersistSeconds
    ) -> [String] {
        [
            "-o",
            "ControlMaster=auto",
            "-o",
            "ControlPersist=\(max(10, persistSeconds))",
            "-o",
            "ControlPath=\(socketPath)",
        ]
    }

    /// 判断 OpenSSH stderr 输出是否表明复用控制套接字已损坏或失效。
    public static func isStaleControlSocketError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        let indicators = [
            "control socket",
            "controlpath",
            "mux_client_request_session",
            "mux_client_hello_exchange",
            "mux_client_read_packet",
            "muxserver_listen",
            "control master",
            "broken pipe",
            "connection closed by remote host",
            "socket connect",
        ]
        return indicators.contains { lower.contains($0) }
    }

    /// 检测并移除失效控制套接字，避免后续连接持续复用坏套接字。
    public func evictStaleSocket(at socketPath: String) {
        let tracked = trackedBySocketPath.withLock { $0[socketPath] }
        if let tracked {
            sendControlExit(socketPath: tracked.socketPath, targetSpec: tracked.targetSpec)
        }
        removeSocketFileIfPresent(at: socketPath)
    }

    /// Evict and close all tracked ControlMaster sockets matching the given host and port.
    @discardableResult
    public func evictSockets(forHost host: String, port: Int) -> Int {
        let normalizedHost =
            host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        guard !normalizedHost.isEmpty else { return 0 }
        let matched = trackedBySocketPath.withLock { tracked -> [TrackedSocket] in
            let items = tracked.values.filter { $0.host == normalizedHost && $0.port == port }
            for item in items {
                tracked.removeValue(forKey: item.socketPath)
            }
            return items
        }
        for item in matched {
            sendControlExit(socketPath: item.socketPath, targetSpec: item.targetSpec)
            removeSocketFileIfPresent(at: item.socketPath)
        }
        return matched.count
    }

    /// 断开并关闭指定服务器 ID 关联的所有 ControlMaster 套接字。
    public func closeConnection(forServerID serverID: UUID) {
        let matched = trackedBySocketPath.withLock { tracked -> [TrackedSocket] in
            let items = tracked.values.filter { $0.serverID == serverID }
            for item in items {
                tracked.removeValue(forKey: item.socketPath)
            }
            return items
        }
        for item in matched {
            sendControlExit(socketPath: item.socketPath, targetSpec: item.targetSpec)
            removeSocketFileIfPresent(at: item.socketPath)
        }
    }

    /// 断开并关闭指定服务器配置关联的 ControlMaster 套接字。
    public func closeConnection(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        guard let candidate = candidateSocketPath(for: config, targetSpec: targetSpec, tailscaleRoute: tailscaleRoute) else {
            return
        }
        let tracked = trackedBySocketPath.withLock { $0.removeValue(forKey: candidate) }
        guard Self.verifySocketDirectory(at: baseDirectoryPath) else {
            return
        }
        sendControlExit(socketPath: candidate, targetSpec: tracked?.targetSpec ?? targetSpec)
        removeSocketFileIfPresent(at: candidate)
    }

    /// 关闭所有已跟踪的 ControlMaster 主连接（用于应用退出清理）。
    public func closeAll() {
        let all = trackedBySocketPath.withLock { tracked -> [TrackedSocket] in
            let items = Array(tracked.values)
            tracked.removeAll()
            return items
        }
        for item in all {
            sendControlExit(socketPath: item.socketPath, targetSpec: item.targetSpec)
            removeSocketFileIfPresent(at: item.socketPath)
        }
    }

    /// 当前已跟踪的活跃套接字数量（供单元测试校验）。
    public var trackedSocketCount: Int {
        trackedBySocketPath.withLock { $0.count }
    }

    private static func canonicalKey(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute?
    ) -> String {
        let keyPath = config.sshIdentityFile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let jump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let proxyCmd = tailscaleRoute?.openSSHProxyCommand ?? ""
        let customProxyKey: String
        if jump.isEmpty && tailscaleRoute == nil, let proxy = config.activeCustomProxy {
            let host = proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let user = proxy.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            customProxyKey = "\(proxy.mode.rawValue):\(host):\(proxy.port):\(user)"
        } else {
            customProxyKey = ""
        }
        let timeoutKey = config.connectTimeoutSeconds.map(String.init) ?? ""
        let keepAliveKey = config.effectiveKeepAliveIntervalSeconds.map(String.init) ?? ""
        let persistKey = config.effectiveControlPersistSeconds.map(String.init) ?? ""
        return "\(targetSpec)|\(config.port)|\(keyPath)|\(jump)|\(proxyCmd)|\(customProxyKey)|\(timeoutKey)|\(keepAliveKey)|\(persistKey)"
    }

    private func candidateSocketPath(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute?
    ) -> String? {
        guard !baseDirectoryPath.isEmpty else { return nil }
        let keyMaterial = Self.canonicalKey(for: config, targetSpec: targetSpec, tailscaleRoute: tailscaleRoute)
        let digest = SHA256.hash(data: Data(keyMaterial.utf8))
        let hexPrefix = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        let candidate = "\(baseDirectoryPath)/c-\(hexPrefix).sock"
        guard candidate.utf8.count <= Self.maxUnixSocketPathBytes else { return nil }
        return candidate
    }

    private static func normalizeDirectoryPath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    private static func socketPathFitsLimit(inDirectory directoryPath: String) -> Bool {
        directoryPath.utf8.count + socketFileNameByteLength <= maxUnixSocketPathBytes
    }

    private static func makeDefaultSocketDirectory() -> String? {
        let tempDir = FileManager.default.temporaryDirectory.path
        if let created = createUniqueSocketDirectory(in: tempDir) {
            return created
        }
        return createUniqueSocketDirectory(in: "/tmp")
    }

    private static func createUniqueSocketDirectory(in parentDirectory: String) -> String? {
        let normalizedParent = normalizeDirectoryPath(parentDirectory)
        guard !normalizedParent.isEmpty else { return nil }
        let template = "\(normalizedParent)/gt-ssh-XXXXXX"
        guard socketPathFitsLimit(inDirectory: template) else { return nil }

        var buffer = Array(template.utf8CString)
        let createdPath: String? = buffer.withUnsafeMutableBufferPointer { pointer in
            guard let baseAddress = pointer.baseAddress,
                let result = Darwin.mkdtemp(baseAddress)
            else {
                return nil
            }
            return String(cString: result)
        }
        guard let createdPath, verifySocketDirectory(at: createdPath) else {
            return nil
        }
        return createdPath
    }

    private static func verifySocketDirectory(at directoryPath: String) -> Bool {
        guard !directoryPath.isEmpty else { return false }
        var st = stat()
        guard Darwin.lstat(directoryPath, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        guard st.st_uid == Darwin.getuid() else { return false }
        guard (st.st_mode & 0o777) == 0o700 else { return false }
        return true
    }

    private func ensureVerifiedSocketDirectory() -> Bool {
        guard !baseDirectoryPath.isEmpty else { return false }
        var st = stat()
        if Darwin.lstat(baseDirectoryPath, &st) == 0 {
            return (st.st_mode & S_IFMT) == S_IFDIR
                && st.st_uid == Darwin.getuid()
                && (st.st_mode & 0o777) == 0o700
        }
        guard errno == ENOENT else { return false }
        if Darwin.mkdir(baseDirectoryPath, 0o700) != 0 {
            let mkdirErrno = errno
            if mkdirErrno == ENOENT {
                try? FileManager.default.createDirectory(
                    atPath: baseDirectoryPath,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } else if mkdirErrno != EEXIST {
                return false
            }
        }
        return Self.verifySocketDirectory(at: baseDirectoryPath)
    }

    private func sendControlExit(socketPath: String, targetSpec: String) {
        let normalizedSocketPath = Self.normalizeDirectoryPath(socketPath)
        let parentDir = Self.normalizeDirectoryPath((normalizedSocketPath as NSString).deletingLastPathComponent)
        guard !baseDirectoryPath.isEmpty,
            parentDir == baseDirectoryPath,
            Self.verifySocketDirectory(at: parentDir)
        else {
            return
        }
        var st = stat()
        guard Darwin.lstat(normalizedSocketPath, &st) == 0,
            st.st_uid == Darwin.getuid(),
            (st.st_mode & S_IFMT) == S_IFSOCK
        else {
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-S",
            normalizedSocketPath,
            "-O",
            "exit",
            "--",
            targetSpec,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        _ = try? SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                standardInput: .nullDevice,
                captureStandardOutput: false,
                captureStandardError: false,
                timeout: SubprocessRunner.Timeout(duration: 2.0)
            )
        )
    }

    private func removeSocketFileIfPresent(at socketPath: String) {
        let normalizedSocketPath = Self.normalizeDirectoryPath(socketPath)
        let parentDir = Self.normalizeDirectoryPath((normalizedSocketPath as NSString).deletingLastPathComponent)
        guard !baseDirectoryPath.isEmpty,
            parentDir == baseDirectoryPath,
            Self.verifySocketDirectory(at: parentDir)
        else {
            return
        }
        var st = stat()
        guard Darwin.lstat(normalizedSocketPath, &st) == 0,
            st.st_uid == Darwin.getuid()
        else {
            return
        }
        let fileType = st.st_mode & S_IFMT
        guard fileType == S_IFSOCK || fileType == S_IFREG else {
            return
        }
        _ = Darwin.unlink(normalizedSocketPath)
    }
}
