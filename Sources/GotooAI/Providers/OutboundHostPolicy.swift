import Darwin
import Foundation

/// 共享出站主机与 IP 校验策略（供 `GotooAI` 与 `GotooCore` 共用）：
/// - 规范化主机名（去空白、小写、剥离 IPv6 方括号、zone ID 与尾部点号）；
/// - 识别回环、未指定、私网（RFC 1918）、CGNAT、链路本地、唯一本地及组播/保留地址；
/// - 对非字面量主机名通过 `getaddrinfo` 解析并拒绝任何解析到非公网地址的目标。
public enum OutboundHostPolicy: Sendable {

    public static func normalizedHost(_ host: String) -> String {
        var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        if let zoneIndex = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<zoneIndex])
        }
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return false }
        if normalized == "localhost"
            || normalized.hasSuffix(".localhost")
            || normalized == "ip6-localhost"
            || normalized == "ip6-loopback"
        {
            return true
        }
        if let ipv4 = parseIPv4HostOrder(normalized) {
            return (ipv4 & 0xFF00_0000) == 0x7F00_0000
        }
        if let ipv6Bytes = parseIPv6Bytes(normalized) {
            if ipv6Bytes[0..<15].allSatisfy({ $0 == 0 }) && ipv6Bytes[15] == 1 {
                return true
            }
            if let mappedV4 = ipv4MappedFromIPv6(ipv6Bytes) {
                return (mappedV4 & 0xFF00_0000) == 0x7F00_0000
            }
        }
        return false
    }

    public static func isPrivateOrLinkLocalIPHost(_ host: String) -> Bool {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return false }
        if let ipv4 = parseIPv4HostOrder(normalized) {
            return isNonPublicIPv4(ipv4, includeLoopback: false)
        }
        if let ipv6Bytes = parseIPv6Bytes(normalized) {
            return isNonPublicIPv6(ipv6Bytes, includeLoopback: false)
        }
        return false
    }

    public static func isForbiddenHost(_ host: String, allowLoopbackForTesting: Bool = false) -> Bool {
        if isLoopbackHost(host) {
            return !allowLoopbackForTesting
        }
        return isPrivateOrLinkLocalIPHost(host)
    }

    public static func isIPLiteral(_ host: String) -> Bool {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return false }
        return parseIPv4HostOrder(normalized) != nil || parseIPv6Bytes(normalized) != nil
    }

    /// 校验主机名本身或其 DNS 解析结果（`getaddrinfo`）是否命中禁止访问的非公网地址；
    /// DNS 解析失败、结果为空或包含非 IP 字面量时一律按禁止访问处理（fail closed）。
    public static func resolvesToForbiddenIP(_ host: String, allowLoopbackForTesting: Bool = false) -> Bool {
        resolvesToForbiddenIP(
            host,
            allowLoopbackForTesting: allowLoopbackForTesting,
            resolver: resolveHostAddresses(_:)
        )
    }

    internal static func resolvesToForbiddenIP(
        _ host: String,
        allowLoopbackForTesting: Bool = false,
        resolver: (String) throws -> [String]
    ) -> Bool {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return true }
        if isForbiddenHost(normalized, allowLoopbackForTesting: allowLoopbackForTesting) {
            return true
        }
        if isIPLiteral(normalized) {
            return false
        }
        let resolvedAddresses: [String]
        do {
            resolvedAddresses = try resolver(normalized)
        } catch {
            return true
        }
        guard !resolvedAddresses.isEmpty else {
            return true
        }
        return resolvedAddresses.contains { rawIP in
            let normalizedIP = normalizedHost(rawIP)
            guard !normalizedIP.isEmpty, isIPLiteral(normalizedIP) else {
                return true
            }
            return isForbiddenHost(normalizedIP, allowLoopbackForTesting: allowLoopbackForTesting)
        }
    }

    /// `getaddrinfo` 域名解析失败错误。
    public struct DNSResolutionError: Error, Sendable, Equatable {
        public let host: String
        public let status: Int32
        public let detail: String

        public init(host: String, status: Int32, detail: String) {
            self.host = host
            self.status = status
            self.detail = detail
        }
    }

    /// 通过 POSIX `getaddrinfo` 解析主机对应的 IPv4 / IPv6 地址列表；失败时抛出 `DNSResolutionError`。
    public static func resolveHostAddresses(_ host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0 else {
            let detail = gai_strerror(status).map { String(cString: $0) } ?? "code \(status)"
            throw DNSResolutionError(host: host, status: status, detail: detail)
        }
        guard let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                switch info.pointee.ai_family {
                case AF_INET:
                    if Int(info.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                        var addr = sockaddr_in()
                        memcpy(&addr, sa, MemoryLayout<sockaddr_in>.size)
                        var sinAddr = addr.sin_addr
                        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                            addresses.append(String(cString: buffer))
                        }
                    }
                case AF_INET6:
                    if Int(info.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                        var addr6 = sockaddr_in6()
                        memcpy(&addr6, sa, MemoryLayout<sockaddr_in6>.size)
                        var sin6Addr = addr6.sin6_addr
                        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                        if inet_ntop(AF_INET6, &sin6Addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                            addresses.append(String(cString: buffer))
                        }
                    }
                default:
                    break
                }
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }

    private static func parseIPv4HostOrder(_ host: String) -> UInt32? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 {
            return UInt32(bigEndian: addr.s_addr)
        }
        if inet_aton(host, &addr) != 0 {
            return UInt32(bigEndian: addr.s_addr)
        }
        return nil
    }

    private static func parseIPv6Bytes(_ host: String) -> [UInt8]? {
        var addr6 = in6_addr()
        guard inet_pton(AF_INET6, host, &addr6) == 1 else {
            return nil
        }
        let copy = addr6
        return withUnsafeBytes(of: copy) { Array($0) }
    }

    private static func ipv4MappedFromIPv6(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16,
            bytes[0..<10].allSatisfy({ $0 == 0 }),
            bytes[10] == 0xFF,
            bytes[11] == 0xFF
        else {
            return nil
        }
        return (UInt32(bytes[12]) << 24)
            | (UInt32(bytes[13]) << 16)
            | (UInt32(bytes[14]) << 8)
            | UInt32(bytes[15])
    }

    private static func isNonPublicIPv4(_ ip: UInt32, includeLoopback: Bool) -> Bool {
        if includeLoopback && (ip & 0xFF00_0000) == 0x7F00_0000 { return true }  // 127.0.0.0/8 loopback
        if (ip & 0xFF00_0000) == 0x0000_0000 { return true }  // 0.0.0.0/8 unspecified
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }  // 10.0.0.0/8 RFC 1918
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return true }  // 100.64.0.0/10 CGNAT
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }  // 169.254.0.0/16 link-local
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }  // 172.16.0.0/12 RFC 1918
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }  // 192.168.0.0/16 RFC 1918
        if (ip & 0xE000_0000) == 0xE000_0000 { return true }  // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved
        return false
    }

    private static func isNonPublicIPv6(_ bytes: [UInt8], includeLoopback: Bool) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return true }  // :: unspecified
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
            return includeLoopback  // ::1 loopback (handled by isLoopbackHost when includeLoopback is false)
        }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }  // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return true }  // fec0::/10 deprecated site-local (RFC 3879)
        if (bytes[0] & 0xFE) == 0xFC { return true }  // fc00::/7 unique local
        if bytes[0] == 0xFF { return true }  // ff00::/8 multicast
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4..<12].allSatisfy({ $0 == 0 }) { return true }  // 64:ff9b::/96 NAT64 well-known (RFC 6052)
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return true }  // 64:ff9b:1::/48 NAT64 local-use (RFC 8215)
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return true }  // 2002::/16 6to4 (RFC 3056)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 {
            return true  // 2001:0000::/32 Teredo (RFC 4380)
        }
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) {
            return true  // 100::/64 discard-only (RFC 6666)
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }  // ::/96 deprecated IPv4-compatible
        if bytes[0..<8].allSatisfy({ $0 == 0 })
            && bytes[8] == 0xFF
            && bytes[9] == 0xFF
            && bytes[10] == 0x00
            && bytes[11] == 0x00
        {
            return true  // ::ffff:0:0:0/96 IPv4-translated (RFC 2765)
        }
        if let mappedV4 = ipv4MappedFromIPv6(bytes) {
            return isNonPublicIPv4(mappedV4, includeLoopback: includeLoopback)
        }
        return false
    }
}
