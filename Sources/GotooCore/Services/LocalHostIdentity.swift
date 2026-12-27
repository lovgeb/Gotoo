import Darwin
import Foundation
import SystemConfiguration
import os

public enum LocalHostMatchReason: Equatable, Hashable, Sendable {
    case loopback
    case localHostname
    case localInterfaceIP
    case tailscaleSelf
    case tailscaleColocatedService(serviceName: String)

    public var displayDescription: String {
        switch self {
        case .loopback:
            return "回环地址"
        case .localHostname:
            return "本机主机名"
        case .localInterfaceIP:
            return "本机网卡 IP"
        case .tailscaleSelf:
            return "本机 Tailscale 地址"
        case .tailscaleColocatedService(let serviceName):
            return "本机同机 Tailscale 服务（\(serviceName)）"
        }
    }
}

public enum HostLocality: Equatable, Hashable, Sendable {
    case local(LocalHostMatchReason)
    case remote

    public var isLocal: Bool {
        if case .local = self { return true }
        return false
    }

    public var reason: LocalHostMatchReason? {
        if case .local(let r) = self { return r }
        return nil
    }
}

/// 识别某个主机名、IP、SSH 目标或 Tailscale 节点是否指向当前这台 Mac 本机。
public struct LocalMachineIdentitySnapshot: Equatable, Sendable {
    public let hostNames: Set<String>
    public let localDNSLabel: String
    public let interfaceIPs: Set<String>
    public let tailscaleSelfIDs: Set<String>
    public let tailscaleSelfHostNames: Set<String>
    public let tailscaleSelfDNSNames: Set<String>
    public let tailscaleSelfIPs: Set<String>
    public let magicDNSSuffix: String?

    public init(
        hostNames: Set<String>,
        localDNSLabel: String,
        interfaceIPs: Set<String>,
        tailscaleSelfIDs: Set<String> = [],
        tailscaleSelfHostNames: Set<String> = [],
        tailscaleSelfDNSNames: Set<String> = [],
        tailscaleSelfIPs: Set<String> = [],
        magicDNSSuffix: String? = nil
    ) {
        self.hostNames = Set(hostNames.map { Self.normalizeHostToken($0) }.filter { !$0.isEmpty })
        self.localDNSLabel = Self.sanitizeDNSLabel(localDNSLabel)
        self.interfaceIPs = Set(interfaceIPs.map { Self.normalizeIPToken($0) }.filter { !$0.isEmpty })
        self.tailscaleSelfIDs = Set(tailscaleSelfIDs.map { $0.lowercased() }.filter { !$0.isEmpty })
        self.tailscaleSelfHostNames = Set(tailscaleSelfHostNames.map { Self.normalizeHostToken($0) }.filter { !$0.isEmpty })
        self.tailscaleSelfDNSNames = Set(tailscaleSelfDNSNames.map { Self.normalizeHostToken($0) }.filter { !$0.isEmpty })
        self.tailscaleSelfIPs = Set(tailscaleSelfIPs.map { Self.normalizeIPToken($0) }.filter { !$0.isEmpty })
        if let suffix = magicDNSSuffix?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r")).lowercased(),
            !suffix.isEmpty
        {
            self.magicDNSSuffix = suffix
        } else {
            self.magicDNSSuffix = nil
        }
    }

    public func classifyHost(
        _ rawHost: String,
        port: Int? = nil,
        defaultStandardPort: Int? = nil,
        proxyJump: String? = nil
    ) -> HostLocality {
        if let proxyJump, !proxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .remote
        }

        let host = Self.normalizeHostToken(rawHost)
        guard !host.isEmpty else { return .remote }

        // 非标准端口的本地回环通常是 SSH 端口转发隧道（如 localhost:2222），仍视为远程连接。
        let isCustomForwardedPort = (port != nil && defaultStandardPort != nil && port != defaultStandardPort)

        if Self.isLoopbackAddress(host) {
            return isCustomForwardedPort ? .remote : .local(.loopback)
        }

        let ipNormalized = Self.normalizeIPToken(host)
        if tailscaleSelfIPs.contains(ipNormalized)
            || tailscaleSelfDNSNames.contains(host)
            || tailscaleSelfHostNames.contains(host)
        {
            return .local(.tailscaleSelf)
        }

        if interfaceIPs.contains(ipNormalized) {
            return isCustomForwardedPort ? .remote : .local(.localInterfaceIP)
        }

        if hostNames.contains(host) {
            return isCustomForwardedPort ? .remote : .local(.localHostname)
        }

        if let colocatedName = matchingColocatedServiceLabel(forNormalizedHost: host) {
            return .local(.tailscaleColocatedService(serviceName: colocatedName))
        }

        return .remote
    }

    public func classify(tailscaleNode node: TailscaleNode) -> HostLocality {
        let lowerID = node.id.lowercased()
        if !lowerID.isEmpty && tailscaleSelfIDs.contains(lowerID) {
            return .local(.tailscaleSelf)
        }

        if let ipv4 = node.ipv4.map(Self.normalizeIPToken),
            !ipv4.isEmpty,
            (tailscaleSelfIPs.contains(ipv4) || interfaceIPs.contains(ipv4))
        {
            return .local(.tailscaleSelf)
        }

        if let ipv6 = node.ipv6.map(Self.normalizeIPToken),
            !ipv6.isEmpty,
            (tailscaleSelfIPs.contains(ipv6) || interfaceIPs.contains(ipv6))
        {
            return .local(.tailscaleSelf)
        }

        let normDNS = Self.normalizeHostToken(node.dnsName)
        let normHost = Self.normalizeHostToken(node.hostName)
        if (!normDNS.isEmpty && tailscaleSelfDNSNames.contains(normDNS))
            || (!normHost.isEmpty && tailscaleSelfHostNames.contains(normHost))
        {
            return .local(.tailscaleSelf)
        }

        if let curAddr = node.curAddr,
            let curIP = Self.extractHostFromAddr(curAddr)
        {
            let normCur = Self.normalizeIPToken(curIP)
            if Self.isLoopbackAddress(normCur) || interfaceIPs.contains(normCur) || tailscaleSelfIPs.contains(normCur) {
                return .local(.tailscaleColocatedService(serviceName: node.hostName))
            }
        }

        // 同机伴生节点（如本机运行 Rex Server / Gotoo embedded tsnet）：
        // OS 为 macOS 且主机标签为 `<localDNSLabel>-rex` / `<localDNSLabel>-gotoo` / `<localDNSLabel>`，且 CurAddr 为空（未走跨网直连地址）
        let lowerOS = node.os.lowercased()
        let isMacNode = lowerOS.isEmpty || lowerOS.contains("mac") || lowerOS.contains("darwin")
        if isMacNode, !localDNSLabel.isEmpty {
            let shortDNS = normDNS.split(separator: ".").first.map(String.init) ?? ""
            let sanitizedHost = Self.sanitizeDNSLabel(node.hostName)
            let companionLabels = [localDNSLabel, "\(localDNSLabel)-rex", "\(localDNSLabel)-gotoo"]
            let curIsRemote: Bool = {
                guard let curAddr = node.curAddr, let curIP = Self.extractHostFromAddr(curAddr) else {
                    return false
                }
                let normCur = Self.normalizeIPToken(curIP)
                return !Self.isLoopbackAddress(normCur) && !interfaceIPs.contains(normCur) && !tailscaleSelfIPs.contains(normCur)
            }()
            if !curIsRemote && (companionLabels.contains(shortDNS) || companionLabels.contains(sanitizedHost)) {
                return .local(.tailscaleColocatedService(serviceName: node.hostName))
            }
        }

        return .remote
    }

    public func classify(serverConfig cfg: ServerConnectionConfig) -> HostLocality {
        classifyHost(
            cfg.host,
            port: cfg.port,
            defaultStandardPort: cfg.kind.defaultPort,
            proxyJump: cfg.proxyJump
        )
    }

    public func classify(sshConfigHost entry: SSHConfigHostEntry) -> HostLocality {
        classifyHost(
            entry.effectiveHost,
            port: entry.port,
            defaultStandardPort: 22,
            proxyJump: entry.proxyJump
        )
    }

    public func classify(target: SSHLaunchTarget) -> HostLocality {
        switch target {
        case .savedServer(let cfg):
            return classify(serverConfig: cfg)
        case .sshConfigHost(let entry):
            return classify(sshConfigHost: entry)
        case .tailscaleNode(let node, _, _):
            return classify(tailscaleNode: node)
        case .quickConnect(let host, let port, _, _, let proxyJump, _):
            return classifyHost(host, port: port, defaultStandardPort: 22, proxyJump: proxyJump)
        }
    }

    public func isLocalHost(_ rawHost: String) -> Bool {
        classifyHost(rawHost).isLocal
    }

    /// 远程主机自动发现（侧栏、快速连接、命令行面板）应排除本机地址与本机托管的本地 VM（如 Colima/Lima）。
    public func shouldExcludeFromRemoteDiscovery(sshConfigHost entry: SSHConfigHostEntry) -> Bool {
        classify(sshConfigHost: entry).isLocal || entry.isLocalManagedVM
    }

    public func shouldExcludeFromRemoteDiscovery(tailscaleNode node: TailscaleNode) -> Bool {
        classify(tailscaleNode: node).isLocal
    }

    // MARK: - Helpers

    private func matchingColocatedServiceLabel(forNormalizedHost host: String) -> String? {
        guard !localDNSLabel.isEmpty else { return nil }
        let candidateLabel: String
        if host.hasSuffix(".ts.net") {
            candidateLabel = host.split(separator: ".").first.map(String.init) ?? ""
        } else if let magicDNSSuffix, host.hasSuffix(".\(magicDNSSuffix)") {
            candidateLabel = host.split(separator: ".").first.map(String.init) ?? ""
        } else if !host.contains(".") {
            candidateLabel = Self.sanitizeDNSLabel(host)
        } else {
            return nil
        }
        guard !candidateLabel.isEmpty else { return nil }
        let companionSuffixes = ["\(localDNSLabel)-rex", "\(localDNSLabel)-gotoo"]
        if companionSuffixes.contains(candidateLabel) {
            return candidateLabel
        }
        if candidateLabel == localDNSLabel && (host.hasSuffix(".ts.net") || (magicDNSSuffix != nil && host.hasSuffix(".\(magicDNSSuffix!)"))) {
            return candidateLabel
        }
        return nil
    }

    public static func normalizeHostToken(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("[") && s.hasSuffix("]") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        if let pct = s.firstIndex(of: "%"), s.contains(":") {
            s = String(s[..<pct])
        }
        while s.hasSuffix(".") {
            s.removeLast()
        }
        return s
    }

    public static func normalizeIPToken(_ raw: String) -> String {
        var s = normalizeHostToken(raw)
        if let slash = s.firstIndex(of: "/") {
            s = String(s[..<slash])
        }
        if let pct = s.firstIndex(of: "%") {
            s = String(s[..<pct])
        }
        return s
    }

    public static func sanitizeDNSLabel(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var prevHyphen = false
        for scalar in lowered.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                out.unicodeScalars.append(scalar)
                prevHyphen = false
            } else if (scalar == "-" || scalar == "_" || scalar == " ") && !prevHyphen && !out.isEmpty {
                out.append("-")
                prevHyphen = true
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    public static func isLoopbackAddress(_ host: String) -> Bool {
        if host == "localhost" || host == "localhost.localdomain" || host == "::1" || host == "0:0:0:0:0:0:0:1" || host == "0.0.0.0" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4,
            let a = Int(octets[0]), let b = Int(octets[1]), let c = Int(octets[2]), let d = Int(octets[3]),
            a == 127, (0...255).contains(b), (0...255).contains(c), (0...255).contains(d)
        {
            return true
        }
        return false
    }

    private static func extractHostFromAddr(_ addr: String) -> String? {
        let trimmed = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        }
        if let colon = trimmed.lastIndex(of: ":"), trimmed.firstIndex(of: ":") == colon {
            return String(trimmed[..<colon])
        }
        return trimmed
    }
}

public enum LocalHostIdentity {

    public static let didUpdateNotification = Notification.Name("Gotoo.LocalHostIdentityDidUpdate")

    internal struct ResolvedBaseValues: Sendable {
        let hostNames: Set<String>
        let localDNSLabel: String
        let interfaceIPs: Set<String>
    }

    private struct BaseSystemIdentity: Sendable {
        let hostNames: Set<String>
        let localDNSLabel: String
        let interfaceIPs: Set<String>
        let fetchedAt: Date

        func hasSameIdentity(as other: BaseSystemIdentity) -> Bool {
            hostNames == other.hostNames
                && localDNSLabel == other.localDNSLabel
                && interfaceIPs == other.interfaceIPs
        }
    }

    private struct BaseCacheState: Sendable {
        var cachedBaseIdentity: BaseSystemIdentity?
        var isRefreshingBaseIdentity = false
        var cacheGeneration: UInt64 = 0
        var baseIdentityResolverForTesting: (@Sendable () -> ResolvedBaseValues)?
    }

    private struct BaseCacheReadOutcome: Sendable {
        let result: BaseSystemIdentity
        let shouldStartRefresh: Bool
        let generation: UInt64
        let customResolver: (@Sendable () -> ResolvedBaseValues)?
    }

    private static let baseCache = OSAllocatedUnfairLock(initialState: BaseCacheState())
    private static let baseCacheTTL: TimeInterval = 30.0

    /// 清除本机主机名与网卡 IP 的短时缓存（用于网络或系统主机名变更后强制刷新）。
    public static func invalidateCache() {
        baseCache.withLock { state in
            state.cachedBaseIdentity = nil
            state.isRefreshingBaseIdentity = false
            state.cacheGeneration &+= 1
        }
    }

    internal static func setBaseIdentityResolverForTesting(_ resolver: (@Sendable () -> ResolvedBaseValues)?) {
        baseCache.withLock { state in
            state.baseIdentityResolverForTesting = resolver
        }
    }

    internal static func expireCacheForTesting() {
        baseCache.withLock { state in
            if let cached = state.cachedBaseIdentity {
                state.cachedBaseIdentity = BaseSystemIdentity(
                    hostNames: cached.hostNames,
                    localDNSLabel: cached.localDNSLabel,
                    interfaceIPs: cached.interfaceIPs,
                    fetchedAt: .distantPast
                )
            }
        }
    }

    private static func makeFallbackBaseIdentity() -> BaseSystemIdentity {
        var hostNames = Set<String>(["localhost", "localhost.localdomain"])
        var localDNSLabel = ""
        let rawHost = ProcessInfo.processInfo.hostName
        let norm = LocalMachineIdentitySnapshot.normalizeHostToken(rawHost)
        if !norm.isEmpty {
            hostNames.insert(norm)
            if let short = norm.split(separator: ".").first.map(String.init), !short.isEmpty {
                hostNames.insert(short)
                hostNames.insert("\(short).local")
                localDNSLabel = LocalMachineIdentitySnapshot.sanitizeDNSLabel(short)
            }
        }
        return BaseSystemIdentity(
            hostNames: hostNames,
            localDNSLabel: localDNSLabel,
            interfaceIPs: ["127.0.0.1", "::1"],
            fetchedAt: .distantPast
        )
    }

    private static func resolveBaseSystemIdentityUncached() -> ResolvedBaseValues {
        var hostNames = Set<String>(["localhost", "localhost.localdomain"])
        var primaryLabels: [String] = []

        if let scLocal = SCDynamicStoreCopyLocalHostName(nil) as String? {
            let norm = LocalMachineIdentitySnapshot.normalizeHostToken(scLocal)
            if !norm.isEmpty {
                hostNames.insert(norm)
                hostNames.insert("\(norm).local")
                primaryLabels.append(norm)
            }
        }
        if let scComputer = SCDynamicStoreCopyComputerName(nil, nil) as String? {
            let norm = LocalMachineIdentitySnapshot.normalizeHostToken(scComputer)
            if !norm.isEmpty {
                hostNames.insert(norm)
            }
            let sanitized = LocalMachineIdentitySnapshot.sanitizeDNSLabel(scComputer)
            if !sanitized.isEmpty {
                hostNames.insert(sanitized)
                hostNames.insert("\(sanitized).local")
                primaryLabels.append(sanitized)
            }
        }

        for candidate in [
            ProcessInfo.processInfo.hostName,
            Host.current().localizedName,
            Host.current().name,
        ] {
            guard let raw = candidate else { continue }
            let norm = LocalMachineIdentitySnapshot.normalizeHostToken(raw)
            guard !norm.isEmpty else { continue }
            hostNames.insert(norm)
            if let short = norm.split(separator: ".").first.map(String.init), !short.isEmpty {
                hostNames.insert(short)
                hostNames.insert("\(short).local")
                primaryLabels.append(short)
            }
        }

        let localDNSLabel = primaryLabels.map(LocalMachineIdentitySnapshot.sanitizeDNSLabel).first(where: { !$0.isEmpty }) ?? ""
        let interfaceIPs = collectLocalInterfaceIPs()
        return ResolvedBaseValues(
            hostNames: hostNames,
            localDNSLabel: localDNSLabel,
            interfaceIPs: interfaceIPs
        )
    }

    private static func resolveBaseSystemIdentity() -> BaseSystemIdentity {
        let now = Date()
        let outcome = baseCache.withLock { state -> BaseCacheReadOutcome in
            if let cached = state.cachedBaseIdentity {
                if now.timeIntervalSince(cached.fetchedAt) >= baseCacheTTL && !state.isRefreshingBaseIdentity {
                    state.isRefreshingBaseIdentity = true
                    return BaseCacheReadOutcome(
                        result: cached,
                        shouldStartRefresh: true,
                        generation: state.cacheGeneration,
                        customResolver: state.baseIdentityResolverForTesting
                    )
                }
                return BaseCacheReadOutcome(
                    result: cached,
                    shouldStartRefresh: false,
                    generation: 0,
                    customResolver: nil
                )
            }
            let fallback = makeFallbackBaseIdentity()
            if !state.isRefreshingBaseIdentity {
                state.isRefreshingBaseIdentity = true
                return BaseCacheReadOutcome(
                    result: fallback,
                    shouldStartRefresh: true,
                    generation: state.cacheGeneration,
                    customResolver: state.baseIdentityResolverForTesting
                )
            }
            return BaseCacheReadOutcome(
                result: fallback,
                shouldStartRefresh: false,
                generation: 0,
                customResolver: nil
            )
        }

        if outcome.shouldStartRefresh {
            let baseline = outcome.result
            let capturedGeneration = outcome.generation
            let capturedResolver = outcome.customResolver
            DispatchQueue.global(qos: .utility).async {
                let values = capturedResolver?() ?? resolveBaseSystemIdentityUncached()
                let resolved = BaseSystemIdentity(
                    hostNames: values.hostNames,
                    localDNSLabel: values.localDNSLabel,
                    interfaceIPs: values.interfaceIPs,
                    fetchedAt: Date()
                )
                let didChange = baseCache.withLock { state -> Bool in
                    guard capturedGeneration == state.cacheGeneration else { return false }
                    let previous = state.cachedBaseIdentity ?? baseline
                    let changed = !previous.hasSameIdentity(as: resolved)
                    state.cachedBaseIdentity = resolved
                    state.isRefreshingBaseIdentity = false
                    return changed
                }

                if didChange {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: didUpdateNotification, object: nil)
                    }
                }
            }
        }

        return outcome.result
    }

    public static func current(
        tailscale: TailscaleStatusSnapshot? = nil,
        additionalSelfNodes: [TailscaleNode] = []
    ) -> LocalMachineIdentitySnapshot {
        let base = resolveBaseSystemIdentity()

        var selfIDs = Set<String>()
        var selfHosts = Set<String>()
        var selfDNS = Set<String>()
        var selfIPs = Set<String>()

        var selfNodes = additionalSelfNodes
        if let selfNode = tailscale?.selfNode {
            selfNodes.append(selfNode)
        }
        for node in selfNodes {
            if !node.id.isEmpty { selfIDs.insert(node.id.lowercased()) }
            if !node.hostName.isEmpty {
                let norm = LocalMachineIdentitySnapshot.normalizeHostToken(node.hostName)
                selfHosts.insert(norm)
                let san = LocalMachineIdentitySnapshot.sanitizeDNSLabel(node.hostName)
                if !san.isEmpty { selfHosts.insert(san) }
            }
            if !node.dnsName.isEmpty {
                let normDNS = LocalMachineIdentitySnapshot.normalizeHostToken(node.dnsName)
                selfDNS.insert(normDNS)
                if let short = normDNS.split(separator: ".").first.map(String.init), !short.isEmpty {
                    selfHosts.insert(short)
                }
            }
            if let v4 = node.ipv4 { selfIPs.insert(LocalMachineIdentitySnapshot.normalizeIPToken(v4)) }
            if let v6 = node.ipv6 { selfIPs.insert(LocalMachineIdentitySnapshot.normalizeIPToken(v6)) }
        }

        return LocalMachineIdentitySnapshot(
            hostNames: base.hostNames,
            localDNSLabel: base.localDNSLabel,
            interfaceIPs: base.interfaceIPs,
            tailscaleSelfIDs: selfIDs,
            tailscaleSelfHostNames: selfHosts,
            tailscaleSelfDNSNames: selfDNS,
            tailscaleSelfIPs: selfIPs,
            magicDNSSuffix: tailscale?.magicDNSSuffix
        )
    }

    public static func collectLocalInterfaceIPs() -> Set<String> {
        var ips = Set<String>(["127.0.0.1", "::1"])
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return ips
        }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(addr.pointee.sa_len)
            if getnameinfo(addr, len, &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let utf8Bytes = hostBuffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:))
                let raw = String(decoding: utf8Bytes, as: UTF8.self)
                let norm = LocalMachineIdentitySnapshot.normalizeIPToken(raw)
                if !norm.isEmpty {
                    ips.insert(norm)
                }
            }
        }
        return ips
    }
}

extension SSHConfigHostEntry {
    /// 判断是否为本机托管容器/虚拟机（如 Colima、Lima、OrbStack、Rancher Desktop、Multipass）的回环 SSH 入口。
    public var isLocalManagedVM: Bool {
        let host = LocalMachineIdentitySnapshot.normalizeHostToken(effectiveHost)
        guard LocalMachineIdentitySnapshot.isLoopbackAddress(host) else { return false }
        let markers = ["/.colima/", "/.lima/", "/.orbstack/", "/.rd/", "/.multipass/"]
        let paths = [sourceFilePath, identityFile].compactMap { $0?.lowercased() }
        if paths.contains(where: { p in markers.contains(where: { p.contains($0) }) }) {
            return true
        }
        let lowerAlias = alias.lowercased()
        return lowerAlias == "colima" || lowerAlias.hasPrefix("lima-")
    }
}
