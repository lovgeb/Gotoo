import AppKit
import Darwin
import Foundation

public enum TailscaleSource: String, Equatable, Hashable, Sendable {
    case none
    case embedded
    case systemCLI

    public var displayName: String {
        switch self {
        case .none: return "未连接"
        case .embedded: return "内置 Tailscale 服务"
        case .systemCLI: return "系统 Tailscale 客户端"
        }
    }
}

public struct TailscaleDialRoute: Equatable, Hashable, Sendable {
    public let helperPath: String
    public let socketPath: String
    public let httpProxyHost: String?
    public let httpProxyPort: Int?
    public let socksProxyHost: String?
    public let socksProxyPort: Int?
    public let proxyUsername: String?
    public let proxyPassword: String?

    public init(
        helperPath: String,
        socketPath: String,
        httpProxyHost: String? = nil,
        httpProxyPort: Int? = nil,
        socksProxyHost: String? = nil,
        socksProxyPort: Int? = nil,
        proxyUsername: String? = nil,
        proxyPassword: String? = nil
    ) {
        self.helperPath = helperPath
        self.socketPath = socketPath
        self.httpProxyHost = httpProxyHost
        self.httpProxyPort = httpProxyPort
        self.socksProxyHost = socksProxyHost
        self.socksProxyPort = socksProxyPort
        self.proxyUsername = proxyUsername
        self.proxyPassword = proxyPassword
    }

    public var openSSHProxyCommand: String {
        "\(QuickLaunchService.shellQuote(helperPath)) dial --socket \(QuickLaunchService.shellQuote(socketPath)) %h %p"
    }
}

public enum TailscaleBackendState: Equatable, Hashable, Sendable {
    case notInstalled
    case stopped
    case starting
    case needsLogin
    case needsApproval
    case running
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var statusDescription: String {
        switch self {
        case .notInstalled: return "未安装 Tailscale"
        case .stopped: return "Tailscale 已停止"
        case .starting: return "Tailscale 正在启动…"
        case .needsLogin: return "Tailscale 需要登录"
        case .needsApproval: return "等待 Tailnet 管理员批准"
        case .running: return "Tailscale 已连接"
        case .error(let msg): return msg.isEmpty ? "Tailscale 状态异常" : msg
        }
    }
}

public struct TailscaleNode: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let hostName: String
    public let dnsName: String
    public let ipv4: String?
    public let ipv6: String?
    public let os: String
    public let isOnline: Bool
    public let isActive: Bool
    public let isExitNode: Bool
    public let supportsTailscaleSSH: Bool
    public let tags: [String]
    public let lastSeen: Date?
    public let curAddr: String?

    public init(
        id: String,
        hostName: String,
        dnsName: String,
        ipv4: String?,
        ipv6: String?,
        os: String,
        isOnline: Bool,
        isActive: Bool,
        isExitNode: Bool,
        supportsTailscaleSSH: Bool,
        tags: [String],
        lastSeen: Date?,
        curAddr: String? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.dnsName = dnsName
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.os = os
        self.isOnline = isOnline
        self.isActive = isActive
        self.isExitNode = isExitNode
        self.supportsTailscaleSSH = supportsTailscaleSSH
        self.tags = tags
        self.lastSeen = lastSeen
        self.curAddr = curAddr
    }

    /// 优先使用 MagicDNS 域名，其次 IPv4，再次 hostName。
    public var preferredConnectHost: String {
        if !dnsName.isEmpty { return dnsName }
        if let ipv4, !ipv4.isEmpty { return ipv4 }
        return hostName
    }

    public var symbolName: String {
        let lower = os.lowercased()
        if lower.contains("linux") { return "server.rack" }
        if lower.contains("macos") || lower.contains("darwin") { return "laptopcomputer" }
        if lower.contains("windows") { return "desktopcomputer" }
        if lower.contains("ios") { return "iphone" }
        if lower.contains("android") { return "smartphone" }
        return "network"
    }

    public var shortSubtitle: String {
        if isOnline {
            return ipv4 ?? (supportsTailscaleSSH ? "TS-SSH" : "在线")
        }
        return "离线"
    }
}

public struct TailscaleStatusSnapshot: Equatable, Sendable {
    public let state: TailscaleBackendState
    public let source: TailscaleSource
    public let cliPath: String?
    public let tailnetName: String?
    public let magicDNSSuffix: String?
    public let selfNode: TailscaleNode?
    public let peers: [TailscaleNode]
    public let authURL: String?
    public let controlURL: String?
    public let outboundEnabled: Bool
    public let socksProxyAddress: String?
    public let httpProxyAddress: String?
    public let proxyUsername: String?
    public let proxyPassword: String?
    public let helperBinaryPath: String?
    public let socketPath: String?
    public let fetchedAt: Date

    public static let empty = TailscaleStatusSnapshot(
        state: .notInstalled,
        source: .none,
        cliPath: nil,
        tailnetName: nil,
        magicDNSSuffix: nil,
        selfNode: nil,
        peers: [],
        fetchedAt: .distantPast
    )

    public init(
        state: TailscaleBackendState,
        source: TailscaleSource = .systemCLI,
        cliPath: String?,
        tailnetName: String?,
        magicDNSSuffix: String?,
        selfNode: TailscaleNode?,
        peers: [TailscaleNode],
        authURL: String? = nil,
        controlURL: String? = nil,
        outboundEnabled: Bool = false,
        socksProxyAddress: String? = nil,
        httpProxyAddress: String? = nil,
        proxyUsername: String? = nil,
        proxyPassword: String? = nil,
        helperBinaryPath: String? = nil,
        socketPath: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.state = state
        self.source = source
        self.cliPath = cliPath
        self.tailnetName = tailnetName
        self.magicDNSSuffix = magicDNSSuffix
        self.selfNode = selfNode
        self.peers = peers
        self.authURL = authURL
        self.controlURL = controlURL
        self.outboundEnabled = outboundEnabled
        self.socksProxyAddress = socksProxyAddress
        self.httpProxyAddress = httpProxyAddress
        self.proxyUsername = proxyUsername
        self.proxyPassword = proxyPassword
        self.helperBinaryPath = helperBinaryPath
        self.socketPath = socketPath
        self.fetchedAt = fetchedAt
    }

    public var onlinePeers: [TailscaleNode] {
        peers.filter(\.isOnline)
    }

    public var activeDialRoute: TailscaleDialRoute? {
        guard source == .embedded,
            state.isRunning,
            outboundEnabled,
            let helperBinaryPath, !helperBinaryPath.isEmpty,
            let socketPath, !socketPath.isEmpty
        else {
            return nil
        }
        let httpParsed = Self.parseHostPort(httpProxyAddress)
        let socksParsed = Self.parseHostPort(socksProxyAddress)
        return TailscaleDialRoute(
            helperPath: helperBinaryPath,
            socketPath: socketPath,
            httpProxyHost: httpParsed?.0,
            httpProxyPort: httpParsed?.1,
            socksProxyHost: socksParsed?.0,
            socksProxyPort: socksParsed?.1,
            proxyUsername: proxyUsername,
            proxyPassword: proxyPassword
        )
    }

    private static func parseHostPort(_ raw: String?) -> (String, Int)? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let colonIdx = raw.lastIndex(of: ":")
        else {
            return nil
        }
        let host = String(raw[..<colonIdx]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty,
            let port = Int(raw[raw.index(after: colonIdx)...]),
            (1...65535).contains(port)
        else {
            return nil
        }
        return (host, port)
    }
}

/// Tailscale CLI 探测、`status --json` / 内置 `tsnet` 状态解析与出站路由判定服务。
public enum TailscaleService {

    public static let standardCLIPaths: [String] = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
        "/usr/bin/tailscale",
    ]

    public static let allowedCustomCLIDirectoryPrefixes: [String] = [
        "/Applications/",
        "/opt/homebrew/bin/",
        "/opt/homebrew/Cellar/",
        "/opt/homebrew/opt/",
        "/usr/local/bin/",
        "/usr/local/Cellar/",
        "/usr/local/opt/",
        "/usr/bin/",
        "/opt/local/bin/",
    ]

    public static func validateCustomCLIPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else { return nil }

        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }

        let resolvedPath = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        let homePath = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
        let allowedPrefixes =
            allowedCustomCLIDirectoryPrefixes + [
                homePath + "/Applications/",
                homePath + "/bin/",
                homePath + "/.local/bin/",
                homePath + "/go/bin/",
            ]
        guard allowedPrefixes.contains(where: { resolvedPath.hasPrefix($0) }) else { return nil }
        guard isExecutableRegularFile(atPath: resolvedPath) else { return nil }
        return resolvedPath
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        let fm = FileManager.default
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard let attrs = try? fm.attributesOfItem(atPath: resolvedPath),
            (attrs[.type] as? FileAttributeType) == .typeRegular
        else {
            return false
        }
        return fm.isExecutableFile(atPath: resolvedPath)
    }

    public static func discoverCLIPath(customPath: String? = nil) -> String? {
        if let customPath, let validated = validateCustomCLIPath(customPath) {
            return validated
        }
        for path in standardCLIPaths where isExecutableRegularFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func defaultEmbeddedHostname() -> String {
        let rawHost = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let firstPart = rawHost.split(separator: ".").first.map(String.init) ?? rawHost
        let lowered = firstPart.lowercased()
        var cleaned = ""
        var prevHyphen = false
        for scalar in lowered.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                cleaned.unicodeScalars.append(scalar)
                prevHyphen = false
            } else if (scalar == "-" || scalar == "_" || scalar == " ") && !prevHyphen && !cleaned.isEmpty {
                cleaned.append("-")
                prevHyphen = true
            }
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if cleaned.isEmpty {
            return "gotoo-mac"
        }
        var candidate = "\(cleaned)-gotoo"
        if candidate.count > 63 {
            candidate = String(candidate.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        return candidate.isEmpty ? "gotoo-mac" : candidate
    }

    public static func validateDNSLabel(_ raw: String) -> Result<String, FileOpError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(FileOpError(message: "Tailscale 主机名不能为空"))
        }
        guard trimmed.count <= 63 else {
            return .failure(FileOpError(message: "Tailscale 主机名长度不能超过 63 个字符"))
        }
        let pattern = #"^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$"#
        guard trimmed.range(of: pattern, options: .regularExpression) != nil else {
            return .failure(FileOpError(message: "主机名仅支持 ASCII 字母、数字或连字符，且不能以连字符开头或结尾"))
        }
        return .success(trimmed)
    }

    public static func isTailscaleAddress(_ rawHost: String, snapshot: TailscaleStatusSnapshot) -> Bool {
        guard case .success = SSHConnectionService.validateHost(rawHost, fieldName: "Tailscale 主机") else {
            return false
        }
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") {
            host = String(host.dropLast())
        }
        guard !host.isEmpty else { return false }

        // 1. CGNAT IPv4 100.64.0.0/10 (100.64.0.0 - 100.127.255.255)
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4,
            let a = Int(octets[0]), let b = Int(octets[1]),
            let c = Int(octets[2]), let d = Int(octets[3]),
            (0...255).contains(a), (0...255).contains(b), (0...255).contains(c), (0...255).contains(d),
            a == 100, (64...127).contains(b)
        {
            return true
        }

        // 2. Tailscale IPv6 ULA prefix fd7a:115c:a1e0::/48
        if host.hasPrefix("fd7a:115c:a1e0:") {
            return true
        }

        // 3. MagicDNS suffixes
        if host.hasSuffix(".ts.net") {
            return true
        }
        if let suffix = snapshot.magicDNSSuffix?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r")).lowercased(),
            !suffix.isEmpty,
            (host == suffix || host.hasSuffix(".\(suffix)"))
        {
            return true
        }

        // 4. Known peer names or IPs
        for peer in snapshot.peers {
            let pHost = peer.hostName.lowercased()
            let pDNS = peer.dnsName.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            if (!pHost.isEmpty && host == pHost) || (!pDNS.isEmpty && host == pDNS) {
                return true
            }
            if let v4 = peer.ipv4?.lowercased(), host == v4 { return true }
            if let v6 = peer.ipv6?.lowercased(), host == v6 { return true }
        }
        return false
    }

    public static func resolveDialRoute(forHost host: String, snapshot: TailscaleStatusSnapshot) -> TailscaleDialRoute? {
        guard let route = snapshot.activeDialRoute else { return nil }
        return isTailscaleAddress(host, snapshot: snapshot) ? route : nil
    }

    public static func fetchStatus(
        customCLIPath: String? = nil,
        timeoutSeconds: TimeInterval = 5.0
    ) async -> TailscaleStatusSnapshot {
        guard let cliPath = discoverCLIPath(customPath: customCLIPath) else {
            return TailscaleStatusSnapshot(
                state: .notInstalled,
                source: .none,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: []
            )
        }

        return await Task.detached(priority: .utility) {
            runStatusCommand(cliPath: cliPath, timeoutSeconds: timeoutSeconds)
        }.value
    }

    private static func runStatusCommand(cliPath: String, timeoutSeconds: TimeInterval) -> TailscaleStatusSnapshot {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = ["status", "--json"]
        let outPipe = Pipe()
        let errPipe = Pipe()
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

        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
        }

        let finishSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finishSem.signal()
        }

        do {
            try process.run()
        } catch {
            return TailscaleStatusSnapshot(
                state: .error(UserFacingErrorMapper.map(error, action: "启动 Tailscale").message),
                source: .systemCLI,
                cliPath: cliPath,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: []
            )
        }

        if finishSem.wait(timeout: .now() + max(1.0, timeoutSeconds)) == .timedOut {
            process.terminate()
            if finishSem.wait(timeout: .now() + 0.5) == .timedOut {
                let pid = process.processIdentifier
                if pid > 0 {
                    _ = kill(pid, SIGKILL)
                    _ = finishSem.wait(timeout: .now() + 0.3)
                }
            }
            return TailscaleStatusSnapshot(
                state: .error("获取 Tailscale 状态超时"),
                source: .systemCLI,
                cliPath: cliPath,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: []
            )
        }

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        if let remainingOut = try? outPipe.fileHandleForReading.readToEnd(), !remainingOut.isEmpty {
            outBox.append(remainingOut)
        }
        if let remainingErr = try? errPipe.fileHandleForReading.readToEnd(), !remainingErr.isEmpty {
            errBox.append(remainingErr)
        }

        let outData = outBox.snapshot()
        if !outData.isEmpty {
            return parseStatusJSON(outData, cliPath: cliPath)
        }

        let errStr = (String(data: errBox.snapshot(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerErr = errStr.lowercased()
        let inferredState: TailscaleBackendState
        if lowerErr.contains("stopped") {
            inferredState = .stopped
        } else if lowerErr.contains("login") || lowerErr.contains("logged out") {
            inferredState = .needsLogin
        } else {
            inferredState = .error(errStr.isEmpty ? "Tailscale 返回异常 (code \(process.terminationStatus))" : errStr)
        }
        return TailscaleStatusSnapshot(
            state: inferredState,
            source: .systemCLI,
            cliPath: cliPath,
            tailnetName: nil,
            magicDNSSuffix: nil,
            selfNode: nil,
            peers: []
        )
    }

    public static func validatedAuthURL(_ raw: String?, allowedControlURL: String? = nil) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            let host = url.host,
            !host.isEmpty
        else {
            return nil
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http", allowsPlaintextHTTPControlURL(allowedControlURL) {
            return url
        }
        return nil
    }

    private static func allowsPlaintextHTTPControlURL(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            let host = url.host,
            !host.isEmpty
        else {
            return false
        }
        return scheme == "http"
    }

    public static func parseStatusJSON(_ data: Data, cliPath: String? = nil, now: Date = Date()) -> TailscaleStatusSnapshot {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return TailscaleStatusSnapshot(
                state: .error("Tailscale 状态 JSON 解析失败"),
                source: .systemCLI,
                cliPath: cliPath,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                fetchedAt: now
            )
        }

        let backendRaw = (root["BackendState"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let state = mapBackendState(backendRaw, errorText: nil)

        let tailnetDict = root["CurrentTailnet"] as? [String: Any]
        let tailnetName = (tailnetDict?["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSuffix = (root["MagicDNSSuffix"] as? String) ?? (tailnetDict?["MagicDNSSuffix"] as? String)
        let magicDNSSuffix = rawSuffix?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        let authURL = validatedAuthURL(root["AuthURL"] as? String)?.absoluteString

        let selfNode = (root["Self"] as? [String: Any]).flatMap { parseNodeDict($0, fallbackID: "self") }
        var peers: [TailscaleNode] = []
        if let peerMap = root["Peer"] as? [String: Any] {
            for (key, value) in peerMap {
                guard let dict = value as? [String: Any],
                    let node = parseNodeDict(dict, fallbackID: key)
                else { continue }
                peers.append(node)
            }
        }

        peers.sort { lhs, rhs in
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            return lhs.hostName.localizedStandardCompare(rhs.hostName) == .orderedAscending
        }

        return TailscaleStatusSnapshot(
            state: state,
            source: .systemCLI,
            cliPath: cliPath,
            tailnetName: tailnetName,
            magicDNSSuffix: magicDNSSuffix,
            selfNode: selfNode,
            peers: peers,
            authURL: authURL,
            fetchedAt: now
        )
    }

    public static func parseEmbeddedStatusJSON(
        _ data: Data,
        helperPath: String?,
        socketPath: String?,
        now: Date = Date()
    ) -> TailscaleStatusSnapshot {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return TailscaleStatusSnapshot(
                state: .error("内置 Tailscale 状态 JSON 解析失败"),
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helperPath,
                socketPath: socketPath,
                fetchedAt: now
            )
        }

        if let errField = (root["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !errField.isEmpty,
            root["backendState"] == nil
        {
            return TailscaleStatusSnapshot(
                state: .error(errField),
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helperPath,
                socketPath: socketPath,
                fetchedAt: now
            )
        }

        let enabled = (root["enabled"] as? Bool) ?? false
        let backendRaw = (root["backendState"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lastError = (root["lastError"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let state: TailscaleBackendState =
            enabled
            ? mapBackendState(backendRaw, errorText: lastError)
            : .stopped

        let controlURL = (root["controlURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let authURL = validatedAuthURL(root["authURL"] as? String, allowedControlURL: controlURL)?.absoluteString
        let tailnetName = (root["tailnetName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let magicSuffix = (root["magicDNSSuffix"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        let outboundEnabled = (root["outboundEnabled"] as? Bool) ?? false
        let socksAddr = (root["socksAddr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let httpAddr = (root["httpProxyAddr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyUsername = (root["proxyUsername"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyPassword = (root["proxyPassword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let selfNode = (root["self"] as? [String: Any]).flatMap { parseNodeDict($0, fallbackID: "self") }
        var peers: [TailscaleNode] = []
        if let peerArray = root["peers"] as? [[String: Any]] {
            for (idx, dict) in peerArray.enumerated() {
                if let node = parseNodeDict(dict, fallbackID: "peer-\(idx)") {
                    peers.append(node)
                }
            }
        }
        peers.sort { lhs, rhs in
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            return lhs.hostName.localizedStandardCompare(rhs.hostName) == .orderedAscending
        }

        return TailscaleStatusSnapshot(
            state: state,
            source: .embedded,
            cliPath: nil,
            tailnetName: (tailnetName?.isEmpty == false) ? tailnetName : nil,
            magicDNSSuffix: (magicSuffix?.isEmpty == false) ? magicSuffix : nil,
            selfNode: selfNode,
            peers: peers,
            authURL: authURL,
            controlURL: (controlURL?.isEmpty == false) ? controlURL : nil,
            outboundEnabled: outboundEnabled,
            socksProxyAddress: (socksAddr?.isEmpty == false) ? socksAddr : nil,
            httpProxyAddress: (httpAddr?.isEmpty == false) ? httpAddr : nil,
            proxyUsername: (proxyUsername?.isEmpty == false) ? proxyUsername : nil,
            proxyPassword: (proxyPassword?.isEmpty == false) ? proxyPassword : nil,
            helperBinaryPath: helperPath,
            socketPath: socketPath,
            fetchedAt: now
        )
    }

    private static func mapBackendState(_ raw: String, errorText: String?) -> TailscaleBackendState {
        switch raw.lowercased() {
        case "running":
            return .running
        case "starting":
            return .starting
        case "stopped", "off", "nostate", "":
            if let errorText, !errorText.isEmpty {
                return .error(errorText)
            }
            return .stopped
        case "needslogin":
            return .needsLogin
        case "needsmachineauth":
            return .needsApproval
        case "error":
            return .error((errorText?.isEmpty == false) ? errorText! : "Tailscale 服务异常")
        default:
            return .error((errorText?.isEmpty == false) ? errorText! : "Tailscale 状态: \(raw)")
        }
    }

    private static func parseNodeDict(_ dict: [String: Any], fallbackID: String) -> TailscaleNode? {
        let id = (dict["ID"] as? String) ?? fallbackID
        let rawDNS = (dict["DNSName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dnsName = rawDNS.hasSuffix(".") ? String(rawDNS.dropLast()) : rawDNS
        let hostNameRaw = (dict["HostName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dnsShort = dnsName.split(separator: ".").first.map(String.init) ?? ""
        let hostName = hostNameRaw.isEmpty ? (dnsShort.isEmpty ? id : dnsShort) : hostNameRaw

        let ips = (dict["TailscaleIPs"] as? [String]) ?? []
        let ipv4 = ips.first { !$0.contains(":") }
        let ipv6 = ips.first { $0.contains(":") }

        let os = (dict["OS"] as? String) ?? ""
        let isOnline = (dict["Online"] as? Bool) ?? false
        let isActive = (dict["Active"] as? Bool) ?? false
        let isExitNode = (dict["ExitNode"] as? Bool) ?? false
        let sshHostKeys = (dict["SSHHostKeys"] as? [Any]) ?? []
        let capMap = (dict["CapMap"] as? [String: Any]) ?? [:]
        let capabilities = (dict["Capabilities"] as? [String]) ?? []
        let supportsTailscaleSSH =
            !sshHostKeys.isEmpty
            || capMap.keys.contains { $0.localizedCaseInsensitiveContains("ssh") }
            || capabilities.contains { $0.localizedCaseInsensitiveContains("ssh") }
        let tags = (dict["Tags"] as? [String]) ?? []
        let rawCurAddr = (dict["CurAddr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let curAddr = (rawCurAddr?.isEmpty == false) ? rawCurAddr : nil

        let lastSeen = (dict["LastSeen"] as? String).flatMap { parseISO8601Date($0) }

        return TailscaleNode(
            id: id,
            hostName: hostName,
            dnsName: dnsName,
            ipv4: ipv4,
            ipv6: ipv6,
            os: os,
            isOnline: isOnline,
            isActive: isActive,
            isExitNode: isExitNode,
            supportsTailscaleSSH: supportsTailscaleSSH,
            tags: tags,
            lastSeen: lastSeen,
            curAddr: curAddr
        )
    }

    private static let isoDateFormatterLock = NSLock()
    nonisolated(unsafe) private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()
    nonisolated(unsafe) private static let isoBasicFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt
    }()

    static func parseISO8601Date(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        return isoDateFormatterLock.withLock {
            isoFractionalFormatter.date(from: value) ?? isoBasicFormatter.date(from: value)
        }
    }

    @MainActor
    @discardableResult
    public static func openTailscaleApp() -> Bool {
        let appURL = URL(fileURLWithPath: "/Applications/Tailscale.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
            return true
        }
        return false
    }
}
