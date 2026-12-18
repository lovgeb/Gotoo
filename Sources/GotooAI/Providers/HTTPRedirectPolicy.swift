import Foundation

/// 共享 HTTP 重定向安全策略：
/// - 阻止 HTTPS -> HTTP 降级重定向与非 HTTP(S) 协议跳转；
/// - 跨源（scheme / host / effective port 任一变化）时剥离 `Authorization` 与 `Platform` 敏感请求头；
/// - 仅在完全同源重定向时可选保留原始 `Authorization`（用于 WebDAV 目录尾部斜杠等合法同源重定向）。
public enum HTTPRedirectPolicy: Sendable {

    /// 跨源重定向时必须剥离的敏感请求头（全小写匹配）。
    public static let sensitiveHeaderNames: Set<String> = [
        "authorization",
        "platform",
    ]

    /// 计算 URL 的有效端口（`https` 默认 443，`http` 默认 80）。
    public static func effectivePort(for url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        switch url.scheme?.lowercased() {
        case "https":
            return 443
        case "http":
            return 80
        default:
            return nil
        }
    }

    /// 按规范化 scheme、host 与有效端口判断两个 URL 是否严格同源。
    public static func isSameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs,
            let lhsScheme = lhs.scheme?.lowercased(),
            let rhsScheme = rhs.scheme?.lowercased(),
            (lhsScheme == "http" || lhsScheme == "https"),
            (rhsScheme == "http" || rhsScheme == "https"),
            let lhsRawHost = lhs.host,
            let rhsRawHost = rhs.host,
            let lhsPort = effectivePort(for: lhs),
            let rhsPort = effectivePort(for: rhs)
        else {
            return false
        }
        let lhsHost = OutboundHostPolicy.normalizedHost(lhsRawHost)
        let rhsHost = OutboundHostPolicy.normalizedHost(rhsRawHost)
        guard !lhsHost.isEmpty, !rhsHost.isEmpty else {
            return false
        }
        return lhsScheme == rhsScheme && lhsHost == rhsHost && lhsPort == rhsPort
    }

    /// 清洗并校验重定向目标请求：
    /// - 目标不是合法 `http`/`https` URL（含空 host）时返回 `nil`；
    /// - 原请求或重定向响应为 `https` 而目标降级为 `http` 时返回 `nil`；
    /// - 跨源重定向时，从可变副本中大小写不敏感地移除 `Authorization` 与 `Platform` 头；
    /// - 仅在严格同源重定向且 `preserveOriginalAuthorizationOnSameOrigin == true` 时，补回缺失的原始 `Authorization` 头。
    public static func sanitizedRedirectRequest(
        originalRequest: URLRequest?,
        responseURL: URL? = nil,
        newRequest: URLRequest,
        preserveOriginalAuthorizationOnSameOrigin: Bool = false
    ) -> URLRequest? {
        guard let newURL = newRequest.url,
            let newScheme = newURL.scheme?.lowercased(),
            (newScheme == "http" || newScheme == "https"),
            let newHost = newURL.host,
            !newHost.isEmpty
        else {
            return nil
        }

        if originalRequest?.url?.scheme?.lowercased() == "https", newScheme != "https" {
            return nil
        }
        if responseURL?.scheme?.lowercased() == "https", newScheme != "https" {
            return nil
        }

        let sameAsOriginal = isSameOrigin(originalRequest?.url, newURL)
        let sameAsResponse = responseURL.map { isSameOrigin($0, newURL) } ?? true
        let sameOrigin = sameAsOriginal && sameAsResponse

        var sanitized = newRequest
        if !sameOrigin {
            stripSensitiveHeaders(from: &sanitized)
        } else if preserveOriginalAuthorizationOnSameOrigin,
            sanitized.value(forHTTPHeaderField: "Authorization") == nil,
            let originalAuth = originalRequest?.value(forHTTPHeaderField: "Authorization")
        {
            sanitized.setValue(originalAuth, forHTTPHeaderField: "Authorization")
        }
        return sanitized
    }

    /// 从可变请求副本中大小写不敏感地移除敏感请求头。
    public static func stripSensitiveHeaders(from request: inout URLRequest) {
        if let fields = request.allHTTPHeaderFields {
            for key in fields.keys where sensitiveHeaderNames.contains(key.lowercased()) {
                request.setValue(nil, forHTTPHeaderField: key)
            }
        }
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Platform")
    }
}

/// 可复用的 `URLSessionTaskDelegate`，对所有重定向应用 `HTTPRedirectPolicy`。
public final class HTTPRedirectPolicyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let preserveOriginalAuthorizationOnSameOrigin: Bool
    private let additionalValidator: (@Sendable (URL?, URL?, URLRequest) -> URLRequest?)?
    private let asyncAdditionalValidator: (@Sendable (URL?, URL?, URLRequest) async -> URLRequest?)?

    public init(
        preserveOriginalAuthorizationOnSameOrigin: Bool = false,
        additionalValidator: (@Sendable (URL?, URL?, URLRequest) -> URLRequest?)? = nil
    ) {
        self.preserveOriginalAuthorizationOnSameOrigin = preserveOriginalAuthorizationOnSameOrigin
        self.additionalValidator = additionalValidator
        self.asyncAdditionalValidator = nil
        super.init()
    }

    private init(
        preserveOriginalAuthorizationOnSameOrigin: Bool,
        asyncValidator: @escaping @Sendable (URL?, URL?, URLRequest) async -> URLRequest?
    ) {
        self.preserveOriginalAuthorizationOnSameOrigin = preserveOriginalAuthorizationOnSameOrigin
        self.additionalValidator = nil
        self.asyncAdditionalValidator = asyncValidator
        super.init()
    }

    public static func makeAsync(
        preserveOriginalAuthorizationOnSameOrigin: Bool = false,
        validator: @escaping @Sendable (URL?, URL?, URLRequest) async -> URLRequest?
    ) -> HTTPRedirectPolicyDelegate {
        HTTPRedirectPolicyDelegate(
            preserveOriginalAuthorizationOnSameOrigin: preserveOriginalAuthorizationOnSameOrigin,
            asyncValidator: validator
        )
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard
            let sanitized = HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: task.originalRequest,
                responseURL: response.url,
                newRequest: request,
                preserveOriginalAuthorizationOnSameOrigin: preserveOriginalAuthorizationOnSameOrigin
            )
        else {
            completionHandler(nil)
            return
        }
        if let asyncAdditionalValidator {
            let sourceURL = task.originalRequest?.url ?? task.currentRequest?.url ?? response.url
            let responseURL = response.url
            Task {
                let validated = await asyncAdditionalValidator(sourceURL, responseURL, sanitized)
                if validated == nil {
                    task.cancel()
                }
                completionHandler(validated)
            }
            return
        }
        if let additionalValidator {
            let sourceURL = task.originalRequest?.url ?? task.currentRequest?.url ?? response.url
            completionHandler(additionalValidator(sourceURL, response.url, sanitized))
        } else {
            completionHandler(sanitized)
        }
    }
}
