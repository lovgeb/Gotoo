import CryptoKit
import Darwin
import Foundation

/// OpenSSH ControlMaster 连接池：为每组 SFTP 服务器配置维护复用控制套接字，
/// 确保套接字路径严格小于 macOS 104 字节 Unix Domain Socket 限制、目录权限为 `0700`，
/// 支持失效套接字检测与自动清理，并在断开或应用退出时关闭所有主连接。
public final class SSHControlMasterPool: @unchecked Sendable {

    public static let shared = SSHControlMasterPool()

    /// macOS `sockaddr_un.sun_path` 最大 104 字节（含 NUL 终止符）。
    public static let maxUnixSocketPathBytes = 103
    public static let defaultControlPersistSeconds = 300

    private struct TrackedSocket: Sendable {
        let socketPath: String
        let targetSpec: String
        let serverID: UUID
    }

    private let lock = NSLock()
    private let baseDirectoryPath: String
    private var trackedBySocketPath: [String: TrackedSocket] = [:]

    public init(baseDirectoryPath: String? = nil) {
        if let custom = baseDirectoryPath, !custom.isEmpty {
            self.baseDirectoryPath = custom
        } else {
            self.baseDirectoryPath = "/tmp/gt-ssh-\(getuid())"
        }
    }

    /// 供测试或诊断读取套接字所在目录路径。
    public var socketDirectoryPath: String {
        baseDirectoryPath
    }

    /// 为指定服务器配置生成并注册稳定的 ControlPath 套接字路径（保证权限 `0700` 且总长 `< 104` 字节）。
    public func controlSocketPath(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> String {
        ensureSocketDirectory()
        let keyMaterial = Self.canonicalKey(for: config, targetSpec: targetSpec, tailscaleRoute: tailscaleRoute)
        let digest = SHA256.hash(data: Data(keyMaterial.utf8))
        let hexPrefix = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        var candidate = "\(baseDirectoryPath)/c-\(hexPrefix).sock"
        if candidate.utf8.count > Self.maxUnixSocketPathBytes {
            let shortHex = String(hexPrefix.prefix(12))
            candidate = "/tmp/gt-\(getuid())-\(shortHex).s"
        }
        lock.withLock {
            trackedBySocketPath[candidate] = TrackedSocket(
                socketPath: candidate,
                targetSpec: targetSpec,
                serverID: config.id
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
        let tracked = lock.withLock { trackedBySocketPath[socketPath] }
        if let tracked {
            sendControlExit(socketPath: tracked.socketPath, targetSpec: tracked.targetSpec)
        }
        removeSocketFileIfPresent(at: socketPath)
    }

    /// 断开并关闭指定服务器 ID 关联的所有 ControlMaster 套接字。
    public func closeConnection(forServerID serverID: UUID) {
        let matched: [TrackedSocket] = lock.withLock {
            let items = trackedBySocketPath.values.filter { $0.serverID == serverID }
            for item in items {
                trackedBySocketPath.removeValue(forKey: item.socketPath)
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
        let keyMaterial = Self.canonicalKey(for: config, targetSpec: targetSpec, tailscaleRoute: tailscaleRoute)
        let digest = SHA256.hash(data: Data(keyMaterial.utf8))
        let hexPrefix = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        let candidate = "\(baseDirectoryPath)/c-\(hexPrefix).sock"
        let tracked = lock.withLock { trackedBySocketPath.removeValue(forKey: candidate) }
        sendControlExit(socketPath: candidate, targetSpec: tracked?.targetSpec ?? targetSpec)
        removeSocketFileIfPresent(at: candidate)
    }

    /// 关闭所有已跟踪的 ControlMaster 主连接（用于应用退出清理）。
    public func closeAll() {
        let all: [TrackedSocket] = lock.withLock {
            let items = Array(trackedBySocketPath.values)
            trackedBySocketPath.removeAll()
            return items
        }
        for item in all {
            sendControlExit(socketPath: item.socketPath, targetSpec: item.targetSpec)
            removeSocketFileIfPresent(at: item.socketPath)
        }
    }

    /// 当前已跟踪的活跃套接字数量（供单元测试校验）。
    public var trackedSocketCount: Int {
        lock.withLock { trackedBySocketPath.count }
    }

    private static func canonicalKey(
        for config: ServerConnectionConfig,
        targetSpec: String,
        tailscaleRoute: TailscaleDialRoute?
    ) -> String {
        let keyPath = config.sshIdentityFile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let jump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let proxyCmd = tailscaleRoute?.openSSHProxyCommand ?? ""
        return "\(targetSpec)|\(config.port)|\(keyPath)|\(jump)|\(proxyCmd)"
    }

    private func ensureSocketDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: baseDirectoryPath) {
            try? fm.createDirectory(
                atPath: baseDirectoryPath,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectoryPath)
    }

    private func sendControlExit(socketPath: String, targetSpec: String) {
        guard FileManager.default.fileExists(atPath: socketPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-S",
            socketPath,
            "-O",
            "exit",
            "--",
            targetSpec,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in sem.signal() }
        do {
            try process.run()
            if sem.wait(timeout: .now() + 2.0) == .timedOut {
                process.terminate()
            }
        } catch {
            return
        }
    }

    private func removeSocketFileIfPresent(at socketPath: String) {
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
    }
}
