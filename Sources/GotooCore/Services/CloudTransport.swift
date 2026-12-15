import Darwin
import Foundation
import GotooAI

// MARK: - 云端出站 URL 校验与重定向守卫

public enum CloudURLValidator: Sendable {

    public typealias DNSResolver = @Sendable (String) async throws -> [String]

    private static let dnsQueue = DispatchQueue(
        label: "com.gotoo.cloud.dns.resolver",
        qos: .userInitiated,
        attributes: .concurrent
    )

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

    public static func hostMatches(
        _ host: String,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = []
    ) -> Bool {
        if allowedHosts.isEmpty && allowedDomainSuffixes.isEmpty {
            return true
        }
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else { return false }
        let normalizedAllowed = Set(allowedHosts.map { normalizedHost($0) }.filter { !$0.isEmpty })
        if normalizedAllowed.contains(normalized) {
            return true
        }
        for rawSuffix in allowedDomainSuffixes {
            var bare = normalizedHost(rawSuffix)
            while bare.hasPrefix(".") {
                bare.removeFirst()
            }
            guard !bare.isEmpty else { continue }
            if normalized == bare || normalized.hasSuffix("." + bare) {
                return true
            }
        }
        return false
    }

    @discardableResult
    public static func validate(
        _ url: URL,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        purpose: String = "云端请求地址"
    ) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            throw FileOpError(message: "\(purpose)缺少协议，仅允许使用 HTTPS")
        }
        guard scheme == "https" else {
            throw FileOpError(message: "\(purpose)仅允许使用 HTTPS 协议（当前为 \(scheme)://）")
        }
        guard let rawHost = url.host else {
            throw FileOpError(message: "\(purpose)缺少有效主机名")
        }
        let host = normalizedHost(rawHost)
        guard !host.isEmpty else {
            throw FileOpError(message: "\(purpose)缺少有效主机名")
        }
        if isLoopbackHost(host) && !allowLoopbackForTesting {
            throw FileOpError(message: "\(purpose)禁止访问本机回环地址（\(host)）")
        }
        if isPrivateOrLinkLocalIPHost(host) {
            throw FileOpError(message: "\(purpose)禁止访问内网或链路本地地址（\(host)）")
        }
        if !hostMatches(host, allowedHosts: allowedHosts, allowedDomainSuffixes: allowedDomainSuffixes) {
            throw FileOpError(message: "\(purpose)主机未在允许列表中（\(host)）")
        }
        return url
    }

    @discardableResult
    public static func validateBaseURL(
        _ raw: String,
        allowLoopbackForTesting: Bool = false,
        purpose: String = "自定义 Base URL"
    ) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw FileOpError(message: "无效的\(purpose)")
        }
        return try validate(
            url,
            allowLoopbackForTesting: allowLoopbackForTesting,
            purpose: purpose
        )
    }

    public static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lScheme = lhs.scheme?.lowercased(),
            let rScheme = rhs.scheme?.lowercased(),
            lScheme == rScheme,
            let lHost = lhs.host.map(normalizedHost),
            let rHost = rhs.host.map(normalizedHost),
            !lHost.isEmpty,
            lHost == rHost
        else {
            return false
        }
        return effectivePort(for: lhs, scheme: lScheme) == effectivePort(for: rhs, scheme: rScheme)
    }

    public static func stripAuthorizationHeaders(from request: URLRequest) -> URLRequest {
        var sanitized = request
        if let headers = request.allHTTPHeaderFields {
            for key in headers.keys where HTTPRedirectPolicy.sensitiveHeaderNames.contains(key.lowercased()) {
                sanitized.setValue(nil, forHTTPHeaderField: key)
            }
        }
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Platform")
        return sanitized
    }

    public static func validateRedirect(
        from sourceURL: URL?,
        responseURL: URL? = nil,
        to newRequest: URLRequest,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false
    ) -> Result<URLRequest, FileOpError> {
        guard let targetURL = newRequest.url else {
            return .failure(FileOpError(message: "已阻止重定向：目标地址无效"))
        }
        do {
            try validate(
                targetURL,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: allowedDomainSuffixes,
                allowLoopbackForTesting: allowLoopbackForTesting,
                purpose: "重定向目标地址"
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }

        let sameAsSource = sourceURL.map { isSameOrigin($0, targetURL) } ?? false
        let sameAsResponse = responseURL.map { isSameOrigin($0, targetURL) } ?? true
        if !sameAsSource || !sameAsResponse {
            return .success(stripAuthorizationHeaders(from: newRequest))
        }
        return .success(newRequest)
    }

    public static func systemResolveHost(_ host: String) async throws -> [String] {
        let normalized = normalizedHost(host)
        guard !normalized.isEmpty else {
            throw FileOpError(message: "域名解析失败：主机名为空")
        }
        return try await withCheckedThrowingContinuation { continuation in
            dnsQueue.async {
                do {
                    let addresses = try resolveHostSync(normalized)
                    continuation.resume(returning: addresses)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func validateResolvedAddresses(
        _ addresses: [String],
        forHost host: String,
        allowLoopbackForTesting: Bool = false,
        purpose: String = "云端请求地址"
    ) throws {
        guard !addresses.isEmpty else {
            throw FileOpError(message: "\(purpose)域名解析未返回任何有效地址（\(host)）")
        }
        for rawIP in addresses {
            let normalizedIP = normalizedHost(rawIP)
            guard !normalizedIP.isEmpty else {
                throw FileOpError(message: "\(purpose)域名解析返回无效地址（\(host)）")
            }
            if let ipv4 = parseIPv4HostOrder(normalizedIP) {
                if isNonPublicIPv4(ipv4, includeLoopback: !allowLoopbackForTesting) {
                    throw FileOpError(message: "\(purpose)域名解析到禁止访问的地址（\(host) -> \(normalizedIP)）")
                }
            } else if let ipv6Bytes = parseIPv6Bytes(normalizedIP) {
                if isNonPublicIPv6(ipv6Bytes, includeLoopback: !allowLoopbackForTesting) {
                    throw FileOpError(message: "\(purpose)域名解析到禁止访问的地址（\(host) -> \(normalizedIP)）")
                }
            } else {
                throw FileOpError(message: "\(purpose)域名解析返回无效 IP 地址（\(host) -> \(rawIP)）")
            }
        }
    }

    @discardableResult
    public static func validateWithDNS(
        _ url: URL,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        purpose: String = "云端请求地址",
        dnsResolver: DNSResolver = systemResolveHost
    ) async throws -> URL {
        let validated = try validate(
            url,
            allowedHosts: allowedHosts,
            allowedDomainSuffixes: allowedDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting,
            purpose: purpose
        )
        let host = normalizedHost(validated.host ?? "")
        let resolvedAddresses: [String]
        do {
            resolvedAddresses = try await dnsResolver(host)
        } catch let err as FileOpError {
            throw err
        } catch {
            throw FileOpError.from(error)
        }
        try validateResolvedAddresses(
            resolvedAddresses,
            forHost: host,
            allowLoopbackForTesting: allowLoopbackForTesting,
            purpose: purpose
        )
        return validated
    }

    public static func validateRedirectWithDNS(
        from sourceURL: URL?,
        responseURL: URL? = nil,
        to newRequest: URLRequest,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        dnsResolver: DNSResolver = systemResolveHost
    ) async -> Result<URLRequest, FileOpError> {
        let sanitized: URLRequest
        switch validateRedirect(
            from: sourceURL,
            responseURL: responseURL,
            to: newRequest,
            allowedHosts: allowedHosts,
            allowedDomainSuffixes: allowedDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting
        ) {
        case .success(let request):
            sanitized = request
        case .failure(let err):
            return .failure(err)
        }

        guard let rawHost = sanitized.url?.host else {
            return .failure(FileOpError(message: "已阻止重定向：目标地址缺少有效主机名"))
        }
        let host = normalizedHost(rawHost)
        do {
            let resolvedAddresses = try await dnsResolver(host)
            try validateResolvedAddresses(
                resolvedAddresses,
                forHost: host,
                allowLoopbackForTesting: allowLoopbackForTesting,
                purpose: "重定向目标地址"
            )
            return .success(sanitized)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    private static func resolveHostSync(_ host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &resultPtr)
        guard status == 0 else {
            let detail = gai_strerror(status).map { String(cString: $0) } ?? "code \(status)"
            throw FileOpError(message: "域名解析失败（\(host)）：\(detail)")
        }
        guard let firstInfo = resultPtr else {
            return []
        }
        defer { freeaddrinfo(firstInfo) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = firstInfo
        while let infoPtr = cursor {
            let info = infoPtr.pointee
            if let sa = info.ai_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET where Int(info.ai_addrlen) >= MemoryLayout<sockaddr_in>.size:
                    var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        addresses.append(String(cString: buffer))
                    }
                case AF_INET6 where Int(info.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size:
                    var addr6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                        addresses.append(String(cString: buffer))
                    }
                default:
                    break
                }
            }
            cursor = info.ai_next
        }
        return addresses
    }

    private static func effectivePort(for url: URL, scheme: String) -> Int? {
        if let port = url.port {
            return port
        }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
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
        if includeLoopback && bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }  // ::1 loopback
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }  // fe80::/10 link-local
        if (bytes[0] & 0xFE) == 0xFC { return true }  // fc00::/7 unique local
        if bytes[0] == 0xFF { return true }  // ff00::/8 multicast
        if let mappedV4 = ipv4MappedFromIPv6(bytes) {
            return isNonPublicIPv4(mappedV4, includeLoopback: includeLoopback)
        }
        return false
    }
}

// MARK: - HTTP 传输抽象

public protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)

    func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult

    func download(
        _ request: URLRequest,
        to destination: URL,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError>

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError>
}

extension CloudHTTPTransport {
    public func download(
        _ request: URLRequest,
        to destination: URL,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        await download(
            request,
            to: destination,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        await upload(
            request,
            bodyData: bodyData,
            fromFile: fileURL,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }
}

// MARK: - URLSession 实现（支持 308 重定向抑制、重定向安全校验与流式进度）

public final class URLSessionCloudTransport: CloudHTTPTransport, @unchecked Sendable {

    private let session: URLSession
    private let allowedHosts: Set<String>
    private let allowedDomainSuffixes: [String]
    private let allowLoopbackForTesting: Bool
    private let dnsResolver: CloudURLValidator.DNSResolver
    private let transferSession: URLSession
    private let transferDelegate: CloudTransferDelegateMultiplexer
    private let transferQueue: OperationQueue

    internal var sessionDelegate: URLSessionDelegate? {
        session.delegate
    }
    internal var sharedTransferSession: URLSession { transferSession }
    internal var activeTransferHandlerCount: Int { transferDelegate.activeHandlerCount }

    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost
    ) {
        self.allowedHosts = allowedHosts
        self.allowedDomainSuffixes = allowedDomainSuffixes
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.dnsResolver = dnsResolver
        let redirectDelegate = HTTPRedirectPolicyDelegate.makeAsync { sourceURL, responseURL, request in
            switch await CloudURLValidator.validateRedirectWithDNS(
                from: sourceURL,
                responseURL: responseURL,
                to: request,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: allowedDomainSuffixes,
                allowLoopbackForTesting: allowLoopbackForTesting,
                dnsResolver: dnsResolver
            ) {
            case .success(let sanitized):
                return sanitized
            case .failure:
                return nil
            }
        }
        self.session = URLSession(configuration: configuration, delegate: redirectDelegate, delegateQueue: nil)
        let transferConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        let queue = OperationQueue()
        queue.name = "com.gotoo.cloud.transfer.delegate"
        queue.maxConcurrentOperationCount = 1
        let delegate = CloudTransferDelegateMultiplexer(
            allowedHosts: allowedHosts,
            allowedDomainSuffixes: allowedDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting,
            dnsResolver: dnsResolver
        )
        self.transferQueue = queue
        self.transferDelegate = delegate
        self.transferSession = URLSession(
            configuration: transferConfig,
            delegate: delegate,
            delegateQueue: queue
        )
    }

    deinit {
        session.finishTasksAndInvalidate()
        transferSession.finishTasksAndInvalidate()
    }

    private func effectiveAllowlist(
        requestHosts: Set<String>,
        requestDomainSuffixes: [String]
    ) -> (hosts: Set<String>, domainSuffixes: [String]) {
        if !requestHosts.isEmpty || !requestDomainSuffixes.isEmpty {
            return (requestHosts, requestDomainSuffixes)
        }
        return (allowedHosts, allowedDomainSuffixes)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else {
            throw FileOpError(message: "无效的云端请求 URL")
        }
        try await CloudURLValidator.validateWithDNS(
            url,
            allowedHosts: allowedHosts,
            allowedDomainSuffixes: allowedDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting,
            dnsResolver: dnsResolver
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FileOpError(message: "无效的 HTTP 响应")
        }
        return (data, http)
    }

    public func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        await download(
            request,
            to: destination,
            allowedHosts: [],
            allowedDomainSuffixes: [],
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public func download(
        _ request: URLRequest,
        to destination: URL,
        allowedHosts requestAllowedHosts: Set<String>,
        allowedDomainSuffixes requestAllowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard let url = request.url else {
            return .failure(FileOpError(message: "无效的下载 URL"))
        }
        let (effectiveHosts, effectiveSuffixes) = effectiveAllowlist(
            requestHosts: requestAllowedHosts,
            requestDomainSuffixes: requestAllowedDomainSuffixes
        )
        do {
            try await CloudURLValidator.validateWithDNS(
                url,
                allowedHosts: effectiveHosts,
                allowedDomainSuffixes: effectiveSuffixes,
                allowLoopbackForTesting: allowLoopbackForTesting,
                purpose: "下载地址",
                dnsResolver: dnsResolver
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let taskBox = LockedTaskBox()
        let allowLoopback = allowLoopbackForTesting
        let resolver = dnsResolver
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = CloudDownloadTransferDelegate(
                    destinationURL: destination,
                    allowedRedirectHosts: effectiveHosts,
                    allowedRedirectDomainSuffixes: effectiveSuffixes,
                    allowLoopbackForTesting: allowLoopback,
                    dnsResolver: resolver,
                    onProgress: onProgress
                ) { result in
                    continuation.resume(returning: result)
                }
                let task = transferSession.downloadTask(with: request)
                transferDelegate.registerDownload(delegate, for: task.taskIdentifier)
                taskBox.set(task)
                task.resume()
                onTaskCreated(task)
                if Task.isCancelled {
                    task.cancel()
                }
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    public func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        await upload(
            request,
            bodyData: bodyData,
            fromFile: fileURL,
            allowedHosts: [],
            allowedDomainSuffixes: [],
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        allowedHosts requestAllowedHosts: Set<String>,
        allowedDomainSuffixes requestAllowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard let url = request.url else {
            return .failure(FileOpError(message: "无效的上传 URL"))
        }
        let (effectiveHosts, effectiveSuffixes) = effectiveAllowlist(
            requestHosts: requestAllowedHosts,
            requestDomainSuffixes: requestAllowedDomainSuffixes
        )
        do {
            try await CloudURLValidator.validateWithDNS(
                url,
                allowedHosts: effectiveHosts,
                allowedDomainSuffixes: effectiveSuffixes,
                allowLoopbackForTesting: allowLoopbackForTesting,
                purpose: "上传地址",
                dnsResolver: dnsResolver
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let fileURL, !FileManager.default.fileExists(atPath: fileURL.path) {
            return .failure(FileOpError(message: "待上传文件不存在：\(fileURL.lastPathComponent)"))
        }
        let taskBox = LockedTaskBox()
        let allowLoopback = allowLoopbackForTesting
        let resolver = dnsResolver
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = CloudUploadTransferDelegate(
                    allowedRedirectHosts: effectiveHosts,
                    allowedRedirectDomainSuffixes: effectiveSuffixes,
                    allowLoopbackForTesting: allowLoopback,
                    dnsResolver: resolver,
                    onProgress: onProgress
                ) { result in
                    continuation.resume(returning: result)
                }
                let task: URLSessionUploadTask
                if let fileURL {
                    task = transferSession.uploadTask(with: request, fromFile: fileURL)
                } else {
                    task = transferSession.uploadTask(with: request, from: bodyData ?? Data())
                }
                transferDelegate.registerUpload(delegate, for: task.taskIdentifier)
                taskBox.set(task)
                task.resume()
                onTaskCreated(task)
                if Task.isCancelled {
                    task.cancel()
                }
            }
        } onCancel: {
            taskBox.cancel()
        }
    }
}

private final class CloudTransferDelegateMultiplexer: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable
{
    private let lock = NSLock()
    private let allowedHosts: Set<String>
    private let allowedDomainSuffixes: [String]
    private let allowLoopbackForTesting: Bool
    private let dnsResolver: CloudURLValidator.DNSResolver
    private var downloadHandlers: [Int: CloudDownloadTransferDelegate] = [:]
    private var uploadHandlers: [Int: CloudUploadTransferDelegate] = [:]

    init(
        allowedHosts: Set<String> = [],
        allowedDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost
    ) {
        self.allowedHosts = allowedHosts
        self.allowedDomainSuffixes = allowedDomainSuffixes
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.dnsResolver = dnsResolver
        super.init()
    }

    var activeHandlerCount: Int {
        lock.withLock { downloadHandlers.count + uploadHandlers.count }
    }

    func registerDownload(_ handler: CloudDownloadTransferDelegate, for taskIdentifier: Int) {
        lock.withLock {
            downloadHandlers[taskIdentifier] = handler
        }
    }

    func registerUpload(_ handler: CloudUploadTransferDelegate, for taskIdentifier: Int) {
        lock.withLock {
            uploadHandlers[taskIdentifier] = handler
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let handler = lock.withLock { downloadHandlers[downloadTask.taskIdentifier] }
        handler?.urlSession(
            session,
            downloadTask: downloadTask,
            didWriteData: bytesWritten,
            totalBytesWritten: totalBytesWritten,
            totalBytesExpectedToWrite: totalBytesExpectedToWrite
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let handler = lock.withLock { downloadHandlers.removeValue(forKey: downloadTask.taskIdentifier) }
        handler?.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let (downloadHandler, uploadHandler) = lock.withLock {
            (downloadHandlers[task.taskIdentifier], uploadHandlers[task.taskIdentifier])
        }
        if let downloadHandler {
            downloadHandler.urlSession(
                session,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: request,
                completionHandler: completionHandler
            )
            return
        }
        if let uploadHandler {
            uploadHandler.urlSession(
                session,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: request,
                completionHandler: completionHandler
            )
            return
        }
        let sourceURL = task.originalRequest?.url ?? task.currentRequest?.url ?? response.url
        let responseURL = response.url
        let hosts = allowedHosts
        let suffixes = allowedDomainSuffixes
        let allowLoopback = allowLoopbackForTesting
        let resolver = dnsResolver
        Task {
            switch await CloudURLValidator.validateRedirectWithDNS(
                from: sourceURL,
                responseURL: responseURL,
                to: request,
                allowedHosts: hosts,
                allowedDomainSuffixes: suffixes,
                allowLoopbackForTesting: allowLoopback,
                dnsResolver: resolver
            ) {
            case .success(let sanitized):
                completionHandler(sanitized)
            case .failure:
                task.cancel()
                completionHandler(nil)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let handler = lock.withLock { uploadHandlers[task.taskIdentifier] }
        handler?.urlSession(
            session,
            task: task,
            didSendBodyData: bytesSent,
            totalBytesSent: totalBytesSent,
            totalBytesExpectedToSend: totalBytesExpectedToSend
        )
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let handler = lock.withLock { uploadHandlers[dataTask.taskIdentifier] }
        handler?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (downloadHandler, uploadHandler) = lock.withLock {
            (
                downloadHandlers.removeValue(forKey: task.taskIdentifier),
                uploadHandlers.removeValue(forKey: task.taskIdentifier)
            )
        }
        downloadHandler?.urlSession(session, task: task, didCompleteWithError: error)
        uploadHandler?.urlSession(session, task: task, didCompleteWithError: error)
    }
}

internal actor CloudTokenRefreshCoordinator {
    private var inFlight: [UUID: Task<CloudOAuthToken, Error>] = [:]

    func refresh(
        accountID: UUID,
        failedAccessToken: String? = nil,
        currentToken: @Sendable () -> CloudOAuthToken?,
        isStillValid: @Sendable (CloudOAuthToken) -> Bool,
        operation: @escaping @Sendable () async throws -> CloudOAuthToken
    ) async throws -> CloudOAuthToken {
        if let existing = inFlight[accountID] {
            return try await existing.value
        }
        if let failedAccessToken,
            let stored = currentToken(),
            stored.accessToken != failedAccessToken,
            isStillValid(stored)
        {
            return stored
        }
        let task = Task<CloudOAuthToken, Error> {
            try await operation()
        }
        inFlight[accountID] = task
        defer {
            inFlight.removeValue(forKey: accountID)
        }
        return try await task.value
    }
}

private final class LockedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        let shouldCancel: Bool = lock.withLock {
            self.task = task
            return cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let current: URLSessionTask? = lock.withLock {
            cancelled = true
            return task
        }
        current?.cancel()
    }
}

internal final class CloudTransferGuard<Value>: @unchecked Sendable {
    private let allowedRedirectHosts: Set<String>
    private let allowedRedirectDomainSuffixes: [String]
    private let allowLoopbackForTesting: Bool
    private let dnsResolver: CloudURLValidator.DNSResolver
    private let suppressHTTP308: Bool
    private let completion: @Sendable (Result<Value, FileOpError>) -> Void
    private let lock = NSLock()
    private var hasCompleted = false
    private var redirectRejectionError: FileOpError?

    init(
        allowedRedirectHosts: Set<String>,
        allowedRedirectDomainSuffixes: [String],
        allowLoopbackForTesting: Bool,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost,
        suppressHTTP308: Bool = false,
        completion: @escaping @Sendable (Result<Value, FileOpError>) -> Void
    ) {
        self.allowedRedirectHosts = allowedRedirectHosts
        self.allowedRedirectDomainSuffixes = allowedRedirectDomainSuffixes
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.dnsResolver = dnsResolver
        self.suppressHTTP308 = suppressHTTP308
        self.completion = completion
    }

    var currentRedirectRejectionError: FileOpError? { lock.withLock { redirectRejectionError } }

    func finish(_ result: Result<Value, FileOpError>) {
        let shouldInvoke: Bool = lock.withLock {
            if hasCompleted { return false }
            hasCompleted = true
            return true
        }
        if shouldInvoke { completion(result) }
    }

    func handleRedirect(
        task: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Google Drive Resumable Upload 分块上传返回 308 Resume Incomplete，禁止 URLSession 自动跟随重定向。
        if suppressHTTP308, response.statusCode == 308 {
            completionHandler(nil)
            return
        }
        let sourceURL = task.originalRequest?.url ?? task.currentRequest?.url ?? response.url
        let responseURL = response.url
        let allowedHosts = allowedRedirectHosts
        let allowedDomainSuffixes = allowedRedirectDomainSuffixes
        let allowLoopback = allowLoopbackForTesting
        let resolver = dnsResolver
        Task {
            switch await CloudURLValidator.validateRedirectWithDNS(
                from: sourceURL,
                responseURL: responseURL,
                to: request,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: allowedDomainSuffixes,
                allowLoopbackForTesting: allowLoopback,
                dnsResolver: resolver
            ) {
            case .success(let sanitized):
                completionHandler(sanitized)
            case .failure(let err):
                self.lock.withLock { self.redirectRejectionError = err }
                task.cancel()
                completionHandler(nil)
            }
        }
    }

    func mappedCompletionError(_ error: Error?) -> FileOpError? {
        if let redirectErr = currentRedirectRejectionError { return redirectErr }
        guard let error else { return nil }
        return (error as NSError).code == NSURLErrorCancelled
            ? FileOpError(message: "任务已取消")
            : FileOpError.from(error)
    }
}

public final class CloudDownloadTransferDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let guardState: CloudTransferGuard<Void>

    public init(
        destinationURL: URL,
        allowedRedirectHosts: Set<String> = [],
        allowedRedirectDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        completion: @escaping @Sendable (OpResult) -> Void
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        self.guardState = CloudTransferGuard(
            allowedRedirectHosts: allowedRedirectHosts,
            allowedRedirectDomainSuffixes: allowedRedirectDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting,
            dnsResolver: dnsResolver,
            completion: completion
        )
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guardState.handleRedirect(task: task, response: response, newRequest: request, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: totalBytesWritten, expectedBytes: totalBytesExpectedToWrite, to: onProgress)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let redirectErr = guardState.currentRedirectRejectionError {
            guardState.finish(.failure(redirectErr))
            return
        }
        switch TransferDelegateHelpers.finalizeDownload(
            from: location, to: destinationURL, response: downloadTask.response, currentRequest: downloadTask.currentRequest,
            originalRequest: downloadTask.originalRequest, includeErrorBodySnippet: true)
        {
        case .success(let finalSize):
            onProgress(1.0, finalSize, finalSize)
            guardState.finish(.success(()))
        case .failure(let err):
            guardState.finish(.failure(err))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guardState.finish(guardState.mappedCompletionError(error).map(OpResult.failure) ?? .success(()))
    }
}

public final class CloudUploadTransferDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let guardState: CloudTransferGuard<(Data, HTTPURLResponse)>
    private let dataLock = NSLock()
    private var accumulatedData = Data()

    public init(
        allowedRedirectHosts: Set<String> = [],
        allowedRedirectDomainSuffixes: [String] = [],
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        completion: @escaping @Sendable (Result<(Data, HTTPURLResponse), FileOpError>) -> Void
    ) {
        self.onProgress = onProgress
        self.guardState = CloudTransferGuard(
            allowedRedirectHosts: allowedRedirectHosts,
            allowedRedirectDomainSuffixes: allowedRedirectDomainSuffixes,
            allowLoopbackForTesting: allowLoopbackForTesting,
            dnsResolver: dnsResolver,
            suppressHTTP308: true,
            completion: completion
        )
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guardState.handleRedirect(task: task, response: response, newRequest: request, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: totalBytesSent, expectedBytes: totalBytesExpectedToSend, to: onProgress)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        dataLock.withLock { accumulatedData.append(data) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let err = guardState.mappedCompletionError(error) {
            guardState.finish(.failure(err))
            return
        }
        guard let http = task.response as? HTTPURLResponse else {
            guardState.finish(.failure(FileOpError(message: "无效的 HTTP 上传响应")))
            return
        }
        guardState.finish(.success((dataLock.withLock { accumulatedData }, http)))
    }
}

// MARK: - 云端凭据安全存储

public protocol CloudSecretStore: Sendable {
    @discardableResult
    func saveSecret(_ value: String, key: String) -> Bool
    func loadSecret(key: String) -> String?
    func deleteSecret(key: String)
}

public struct KeychainCloudSecretStore: CloudSecretStore, Sendable {
    public static let serviceName = "com.gotoo.app.cloud"
    private let backend: KeychainStore.Backend

    public init() {
        self.backend = .live
    }

    init(backend: KeychainStore.Backend) {
        self.backend = backend
    }

    @discardableResult
    public func saveSecret(_ value: String, key: String) -> Bool {
        KeychainStore.save(value, service: Self.serviceName, account: key, backend: backend)
    }

    public func loadSecret(key: String) -> String? {
        KeychainStore.load(service: Self.serviceName, account: key, backend: backend)
    }

    public func deleteSecret(key: String) {
        KeychainStore.delete(service: Self.serviceName, account: key, backend: backend)
    }
}

public final class InMemoryCloudSecretStore: CloudSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init(initialSecrets: [String: String] = [:]) {
        self.storage = initialSecrets
    }

    @discardableResult
    public func saveSecret(_ value: String, key: String) -> Bool {
        lock.withLock {
            storage[key] = value
        }
        return true
    }

    public func loadSecret(key: String) -> String? {
        lock.withLock {
            storage[key]
        }
    }

    public func deleteSecret(key: String) {
        _ = lock.withLock {
            storage.removeValue(forKey: key)
        }
    }
}

// MARK: - OAuth Token 模型

public struct CloudOAuthToken: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var tokenType: String

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        tokenType: String = "Bearer"
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
    }

    public func isExpiringSoon(within leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(leeway)
    }
}

// MARK: - 重试策略

public struct CloudRetryPolicy: Sendable, Equatable {
    public let maxAttempts: Int
    public let baseDelay: TimeInterval
    public let retryableStatusCodes: Set<Int>

    public init(
        maxAttempts: Int = 3,
        baseDelay: TimeInterval = 0.5,
        retryableStatusCodes: Set<Int> = [429, 500, 502, 503, 504]
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelay = max(0, baseDelay)
        self.retryableStatusCodes = retryableStatusCodes
    }

    public func shouldRetry(statusCode: Int) -> Bool {
        retryableStatusCodes.contains(statusCode)
    }

    public func delay(forAttempt attemptIndex: Int, response: HTTPURLResponse? = nil) -> TimeInterval {
        if let raw = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
            let seconds = TimeInterval(raw), seconds >= 0
        {
            return min(seconds, 60)
        }
        guard baseDelay > 0 else { return 0 }
        let exp = baseDelay * pow(2.0, Double(max(0, attemptIndex)))
        let jitter = Double.random(in: 0...(baseDelay * 0.25))
        return min(exp + jitter, 60)
    }

    public func perform(
        _ operation: @Sendable () async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        var lastResult: (Data, HTTPURLResponse)?
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            let (data, response) = try await operation()
            lastResult = (data, response)
            if !shouldRetry(statusCode: response.statusCode) || attempt + 1 >= maxAttempts {
                return (data, response)
            }
            let wait = delay(forAttempt: attempt, response: response)
            if wait > 0 {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        if let lastResult {
            return lastResult
        }
        throw FileOpError(message: "请求未完成")
    }
}

// MARK: - 本地物化缓存管理器

public struct CloudCacheManager: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let cachesBase =
                FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory =
                cachesBase
                .appendingPathComponent("Gotoo", isDirectory: true)
                .appendingPathComponent("CloudCache", isDirectory: true)
        }
    }

    private func sanitizeComponent(_ raw: String, fallback: String) -> String {
        let replaced =
            raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if replaced.isEmpty || replaced == "." || replaced == ".." {
            return fallback
        }
        return replaced
    }

    public func remoteDirectoryURL(accountID: UUID, remoteID: String) -> URL {
        rootDirectory
            .appendingPathComponent(accountID.uuidString, isDirectory: true)
            .appendingPathComponent(sanitizeComponent(remoteID, fallback: "root"), isDirectory: true)
    }

    public func cachedFileURL(accountID: UUID, remoteID: String, filename: String) -> URL {
        remoteDirectoryURL(accountID: accountID, remoteID: remoteID)
            .appendingPathComponent(sanitizeComponent(filename, fallback: "file"), isDirectory: false)
    }

    public func isMaterialized(accountID: UUID, remoteID: String, filename: String) -> Bool {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    public func cachedSizeOnDisk(accountID: UUID, remoteID: String, filename: String) -> Int64? {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        if let allocated = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize, allocated > 0 {
            return Int64(allocated)
        }
        if let logical = values?.fileSize {
            return Int64(logical)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? NSNumber
        {
            return size.int64Value
        }
        return nil
    }

    @discardableResult
    public func storeMaterializedData(
        _ data: Data,
        accountID: UUID,
        remoteID: String,
        filename: String
    ) throws -> URL {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    public func evict(accountID: UUID, remoteID: String) throws {
        let dir = remoteDirectoryURL(accountID: accountID, remoteID: remoteID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    public func evictAll(accountID: UUID) throws {
        let accountDir = rootDirectory.appendingPathComponent(accountID.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: accountDir.path) {
            try FileManager.default.removeItem(at: accountDir)
        }
    }
}
