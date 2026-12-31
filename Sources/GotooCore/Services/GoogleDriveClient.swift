import CryptoKit
import Foundation
import Network
import Security
import UniformTypeIdentifiers
import os

// MARK: - Loopback OAuth 回调监听（127.0.0.1 临时端口）

public final class LoopbackOAuthListener: Sendable {
    private struct State {
        var listener: NWListener?
        var boundPort: UInt16?
        var expectedState: String?
        var codeContinuation: CheckedContinuation<String, Error>?
        var isStopped = false
    }

    private let queue = DispatchQueue(label: "com.gotoo.cloud.oauth.loopback")
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    deinit {
        stop()
    }

    public func start() async throws -> URL {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let nwListener = try NWListener(using: params)

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let stateBox = ListenerStartBox(continuation: continuation)
            nwListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let rawPort = nwListener.port?.rawValue {
                        self?.state.withLockUnchecked {
                            $0.boundPort = rawPort
                        }
                        stateBox.succeed(rawPort)
                    } else {
                        stateBox.fail(FileOpError(message: "无法获取本地 OAuth 回调端口"))
                    }
                case .failed(let error):
                    stateBox.fail(FileOpError.from(error, action: "启动本地登录回调监听"))
                case .cancelled:
                    stateBox.fail(FileOpError(message: "OAuth 本地监听已取消"))
                default:
                    break
                }
            }
            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            self.state.withLockUnchecked {
                $0.listener = nwListener
                $0.isStopped = false
            }
            nwListener.start(queue: self.queue)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/oauth2callback") else {
            stop()
            throw FileOpError(message: "无法构造 OAuth 回调地址")
        }
        return url
    }

    public func waitForCallback(expectedState: String, timeout: TimeInterval = 180) async throws -> String {
        if Task.isCancelled {
            stop()
            throw FileOpError(message: "授权已取消")
        }

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { continuation in
                        let alreadyStopped = self.state.withLockUnchecked { state -> Bool in
                            if state.isStopped { return true }
                            state.expectedState = expectedState
                            state.codeContinuation = continuation
                            return false
                        }
                        if alreadyStopped {
                            continuation.resume(throwing: FileOpError(message: "OAuth 监听已停止"))
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(max(1, timeout)))
                    self.failPending(with: FileOpError(message: "等待浏览器 OAuth 授权超时"))
                    throw FileOpError(message: "等待浏览器 OAuth 授权超时")
                }
                guard let code = try await group.next() else {
                    throw FileOpError(message: "授权未完成")
                }
                group.cancelAll()
                self.stop()
                return code
            }
        } onCancel: {
            self.failPending(with: FileOpError(message: "授权已取消"))
            self.stop()
        }
    }

    public func stop() {
        let activeListener = state.withLockUnchecked { state -> NWListener? in
            state.isStopped = true
            let l = state.listener
            state.listener = nil
            return l
        }
        activeListener?.cancel()
        failPending(with: FileOpError(message: "授权已取消"))
    }

    private func failPending(with error: Error) {
        let cont = state.withLockUnchecked { state -> CheckedContinuation<String, Error>? in
            let c = state.codeContinuation
            state.codeContinuation = nil
            return c
        }
        cont?.resume(throwing: error)
    }

    private func succeedPending(with code: String) {
        let cont = state.withLockUnchecked { state -> CheckedContinuation<String, Error>? in
            let c = state.codeContinuation
            state.codeContinuation = nil
            return c
        }
        cont?.resume(returning: code)
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                connection.cancel()
                _ = error
                return
            }
            guard let data, let raw = String(data: data, encoding: .utf8),
                let firstLine = raw.components(separatedBy: "\r\n").first
            else {
                self.sendHTTPResponse(on: connection, status: "400 Bad Request", html: Self.htmlPage(title: "请求无效", body: "无法解析浏览器回调请求。"))
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else {
                self.sendHTTPResponse(on: connection, status: "400 Bad Request", html: Self.htmlPage(title: "请求无效", body: "HTTP 请求行格式错误。"))
                return
            }
            let target = String(parts[1])
            guard let comps = URLComponents(string: "http://127.0.0.1\(target)") else {
                self.sendHTTPResponse(on: connection, status: "400 Bad Request", html: Self.htmlPage(title: "请求无效", body: "无法解析回调参数。"))
                return
            }
            if comps.path != "/oauth2callback" && comps.path != "/" {
                self.sendHTTPResponse(on: connection, status: "404 Not Found", html: Self.htmlPage(title: "未找到", body: "忽略非回调请求。"))
                return
            }
            let items = comps.queryItems ?? []
            if let oauthError = items.first(where: { $0.name == "error" })?.value {
                let desc = items.first(where: { $0.name == "error_description" })?.value ?? oauthError
                self.sendHTTPResponse(on: connection, status: "200 OK", html: Self.htmlPage(title: "授权未完成", body: "Google 返回错误：\(desc)。您可以关闭此页面并返回 Gotoo。"))
                self.failPending(with: FileOpError(message: "Google OAuth 授权失败：\(desc)"))
                return
            }
            let state = items.first(where: { $0.name == "state" })?.value
            let code = items.first(where: { $0.name == "code" })?.value
            let expected = self.state.withLockUnchecked { $0.expectedState }

            guard let code, !code.isEmpty else {
                self.sendHTTPResponse(on: connection, status: "400 Bad Request", html: Self.htmlPage(title: "缺少授权码", body: "回调中未包含 code 参数。"))
                self.failPending(with: FileOpError(message: "OAuth 回调缺少授权码"))
                return
            }
            if let expected, state != expected {
                self.sendHTTPResponse(on: connection, status: "400 Bad Request", html: Self.htmlPage(title: "状态校验失败", body: "OAuth state 不匹配，已拒绝此次授权。"))
                self.failPending(with: FileOpError(message: "OAuth state 校验失败"))
                return
            }
            self.sendHTTPResponse(on: connection, status: "200 OK", html: Self.htmlPage(title: "授权成功", body: "Gotoo 已成功获取 Google Drive 授权，您可以关闭此页面返回应用。"))
            self.succeedPending(with: code)
        }
    }

    private func sendHTTPResponse(on connection: NWConnection, status: String, html: String) {
        let payload = Self.buildHTTPResponse(status: status, html: html)
        connection.send(
            content: payload,
            completion: .contentProcessed { _ in
                connection.cancel()
            })
    }

    static func buildHTTPResponse(status: String, html: String) -> Data {
        let bodyData = Data(html.utf8)
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'",
            "X-Content-Type-Options: nosniff",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        var payload = Data(header.utf8)
        payload.append(bodyData)
        return payload
    }

    static func htmlPage(title: String, body: String) -> String {
        let escapedTitle = escapeHTML(title)
        let escapedBody = escapeHTML(body)
        return """
            <!DOCTYPE html>
            <html lang="zh-CN">
            <head><meta charset="utf-8"><title>\(escapedTitle) - Gotoo</title>
            <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#f5f5f7;color:#1d1d1f;display:flex;align-items:center;justify-content:center;height:100vh;margin:0}main{background:#fff;padding:28px 34px;border-radius:14px;box-shadow:0 8px 30px rgba(0,0,0,.08);max-width:440px;text-align:center}h1{font-size:20px;margin:0 0 10px}p{font-size:14px;color:#555;line-height:1.5;margin:0}</style>
            </head><body><main><h1>\(escapedTitle)</h1><p>\(escapedBody)</p></main></body></html>
            """
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private final class ListenerStartBox: Sendable {
        private let continuation: OSAllocatedUnfairLock<CheckedContinuation<UInt16, Error>?>

        init(continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = OSAllocatedUnfairLock(initialState: continuation)
        }

        func succeed(_ port: UInt16) {
            let cont = continuation.withLock { state -> CheckedContinuation<UInt16, Error>? in
                let c = state
                state = nil
                return c
            }
            cont?.resume(returning: port)
        }

        func fail(_ error: Error) {
            let cont = continuation.withLock { state -> CheckedContinuation<UInt16, Error>? in
                let c = state
                state = nil
                return c
            }
            cont?.resume(throwing: error)
        }
    }
}

// MARK: - Google Drive 客户端（主平台）

public final class GoogleDriveClient: Sendable {

    public static let defaultBaseURL = "https://www.googleapis.com"
    public static let allowedUploadDomainSuffixes: [String] = [
        ".googleapis.com"
    ]
    public static let defaultAuthEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let defaultTokenEndpoint = "https://oauth2.googleapis.com/token"
    public static let defaultScope = "https://www.googleapis.com/auth/drive"
    public struct BundledOAuthConfiguration: Sendable, Equatable {
        public static let clientIDInfoPlistKey = "GotooGoogleOAuthClientID"
        public static let clientSecretInfoPlistKey = "GotooGoogleOAuthClientSecret"

        public let clientID: String?
        public let clientSecret: String?

        public init(clientID: String?, clientSecret: String? = nil) {
            let trimmedID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.clientID = (trimmedID?.isEmpty == false) ? trimmedID : nil
            self.clientSecret = (trimmedSecret?.isEmpty == false) ? trimmedSecret : nil
        }

        public var isConfigured: Bool {
            clientID != nil
        }

        public static func fromBundle(_ bundle: Bundle = .main) -> BundledOAuthConfiguration {
            let info = bundle.infoDictionary
            return BundledOAuthConfiguration(
                clientID: info?[clientIDInfoPlistKey] as? String,
                clientSecret: info?[clientSecretInfoPlistKey] as? String
            )
        }
    }

    public static let sharedDrivesVirtualID = "__shared_drives__"

    public static func resolvedClientID(
        override: String? = nil,
        account: CloudDriveAccount? = nil,
        bundledConfig: BundledOAuthConfiguration = .fromBundle()
    ) -> String? {
        if let raw = override?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        if let custom = account?.customClientID?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return bundledConfig.clientID
    }
    public static let resumableThresholdBytes: Int64 = 5 * 1024 * 1024
    public static let resumableChunkSize: Int = 8 * 1024 * 1024  // 32 * 256 KiB
    private static let maxPaginationPages = 50

    public let transport: any CloudHTTPTransport
    public let secretStore: any CloudSecretStore
    public let retryPolicy: CloudRetryPolicy
    public let authEndpoint: String
    public let tokenEndpoint: String
    public let bundledOAuthConfig: BundledOAuthConfiguration
    private let tokenRefreshCoordinator = CloudTokenRefreshCoordinator()

    public init(
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        retryPolicy: CloudRetryPolicy = CloudRetryPolicy(),
        authEndpoint: String = GoogleDriveClient.defaultAuthEndpoint,
        tokenEndpoint: String = GoogleDriveClient.defaultTokenEndpoint,
        bundledOAuthConfig: BundledOAuthConfiguration = .fromBundle()
    ) {
        self.transport = transport
        self.secretStore = secretStore
        self.retryPolicy = retryPolicy
        self.authEndpoint = authEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.bundledOAuthConfig = bundledOAuthConfig
    }

    public func resolvedClientID(override: String? = nil, account: CloudDriveAccount? = nil) -> String? {
        Self.resolvedClientID(override: override, account: account, bundledConfig: bundledOAuthConfig)
    }

    public func resolvedClientSecret(
        override: String? = nil,
        account: CloudDriveAccount? = nil,
        resolvedClientID: String? = nil
    ) -> String? {
        if let explicit = override?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let account, let stored = loadClientSecret(accountID: account.id) {
            return stored
        }
        let effectiveClientID = resolvedClientID ?? self.resolvedClientID(account: account)
        if let bundledID = bundledOAuthConfig.clientID,
            effectiveClientID == bundledID,
            let bundledSecret = bundledOAuthConfig.clientSecret
        {
            return bundledSecret
        }
        return nil
    }

    private func canRefreshToken(_ token: CloudOAuthToken, account: CloudDriveAccount) -> Bool {
        guard let refresh = token.refreshToken, !refresh.isEmpty else {
            return false
        }
        return resolvedClientID(account: account) != nil
    }

    // MARK: - Keychain 凭据存取

    public static func tokenSecretKey(accountID: UUID) -> String {
        "cloud-\(accountID.uuidString)-token"
    }

    public static func clientSecretKey(accountID: UUID) -> String {
        "cloud-\(accountID.uuidString)-client-secret"
    }

    @discardableResult
    public func saveToken(_ token: CloudOAuthToken, accountID: UUID) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(token),
            let json = String(data: data, encoding: .utf8)
        else {
            return false
        }
        return secretStore.saveSecret(json, key: Self.tokenSecretKey(accountID: accountID))
    }

    public func loadToken(accountID: UUID) -> CloudOAuthToken? {
        guard let json = secretStore.loadSecret(key: Self.tokenSecretKey(accountID: accountID)),
            let data = json.data(using: .utf8)
        else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudOAuthToken.self, from: data)
    }

    public func deleteToken(accountID: UUID) {
        secretStore.deleteSecret(key: Self.tokenSecretKey(accountID: accountID))
    }

    @discardableResult
    public func saveClientSecret(_ clientSecret: String?, accountID: UUID) -> Bool {
        let trimmed = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            secretStore.deleteSecret(key: Self.clientSecretKey(accountID: accountID))
            return true
        }
        return secretStore.saveSecret(trimmed, key: Self.clientSecretKey(accountID: accountID))
    }

    public func loadClientSecret(accountID: UUID) -> String? {
        guard
            let val = secretStore.loadSecret(key: Self.clientSecretKey(accountID: accountID))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !val.isEmpty
        else {
            return nil
        }
        return val
    }

    public func deleteClientSecret(accountID: UUID) {
        secretStore.deleteSecret(key: Self.clientSecretKey(accountID: accountID))
    }

    // MARK: - OAuth 2.0 + PKCE

    public static func generateCodeVerifier(length: Int = 64) -> String {
        let charset = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let clampedLength = min(128, max(43, length))
        var bytes = [UInt8](repeating: 0, count: clampedLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, clampedLength, &bytes)
        if status == errSecSuccess {
            return String(bytes.map { charset[Int($0) % charset.count] })
        }
        return String((0..<clampedLength).compactMap { _ in charset.randomElement() })
    }

    public static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        codeChallenge: String,
        state: String,
        scope: String = GoogleDriveClient.defaultScope
    ) throws -> URL {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw FileOpError(message: "请先填写 Google OAuth Client ID")
        }
        guard var comps = URLComponents(string: authEndpoint) else {
            throw FileOpError(message: "无效的 Google 授权端点地址")
        }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let url = comps.url else {
            throw FileOpError(message: "无法构造 Google OAuth 授权 URL")
        }
        return url
    }

    public func exchangeAuthorizationCode(
        account: CloudDriveAccount,
        code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String,
        clientSecret: String? = nil
    ) async throws -> CloudOAuthToken {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw FileOpError(message: "Google OAuth Client ID 不能为空")
        }
        guard let url = URL(string: tokenEndpoint) else {
            throw FileOpError(message: "无效的 Google Token 端点地址")
        }
        try CloudURLValidator.validate(url, purpose: "Google Token 端点地址")

        let explicitSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSecret = resolvedClientSecret(
            override: explicitSecret,
            account: account,
            resolvedClientID: trimmedClientID
        )

        var params: [(String, String)] = [
            ("code", code),
            ("client_id", trimmedClientID),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", codeVerifier),
        ]
        if let effectiveSecret, !effectiveSecret.isEmpty {
            params.append(("client_secret", effectiveSecret))
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncodedData(params)

        let immutableRequest = request
        let (data, http) = try await retryPolicy.perform {
            try await self.transport.send(immutableRequest)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "换取 Google 访问令牌失败")
        }

        let payload = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        let expiresAt = payload.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        let token = CloudOAuthToken(
            accessToken: payload.accessToken,
            refreshToken: payload.refreshToken,
            expiresAt: expiresAt,
            tokenType: payload.tokenType ?? "Bearer"
        )
        saveToken(token, accountID: account.id)
        if let explicitSecret, !explicitSecret.isEmpty {
            saveClientSecret(explicitSecret, accountID: account.id)
        }
        return token
    }

    private func refreshAccessTokenSingleFlight(
        account: CloudDriveAccount,
        clientID: String? = nil,
        clientSecret: String? = nil,
        failedAccessToken: String?
    ) async throws -> CloudOAuthToken {
        try await tokenRefreshCoordinator.refresh(
            accountID: account.id,
            failedAccessToken: failedAccessToken,
            currentToken: { self.loadToken(accountID: account.id) },
            isStillValid: { !$0.isExpiringSoon(within: 60) }
        ) {
            try await self.performTokenRefreshRequest(
                account: account,
                clientID: clientID,
                clientSecret: clientSecret
            )
        }
    }

    private func performTokenRefreshRequest(
        account: CloudDriveAccount,
        clientID: String? = nil,
        clientSecret: String? = nil
    ) async throws -> CloudOAuthToken {
        guard let existing = loadToken(accountID: account.id),
            let refreshToken = existing.refreshToken,
            !refreshToken.isEmpty
        else {
            throw FileOpError(message: "缺少 Google Refresh Token，请重新登录授权")
        }
        guard let resolvedClientID = resolvedClientID(override: clientID, account: account) else {
            throw FileOpError(message: "刷新令牌需要有效的 Google OAuth Client ID")
        }
        guard let url = URL(string: tokenEndpoint) else {
            throw FileOpError(message: "无效的 Google Token 端点地址")
        }
        try CloudURLValidator.validate(url, purpose: "Google Token 端点地址")

        let resolvedSecret = resolvedClientSecret(
            override: clientSecret,
            account: account,
            resolvedClientID: resolvedClientID
        )

        var params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", resolvedClientID),
        ]
        if let resolvedSecret, !resolvedSecret.isEmpty {
            params.append(("client_secret", resolvedSecret))
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncodedData(params)

        let immutableRequest = request
        let (data, http) = try await retryPolicy.perform {
            try await self.transport.send(immutableRequest)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "刷新 Google 访问令牌失败")
        }

        let payload = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        let expiresAt = payload.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        let updated = CloudOAuthToken(
            accessToken: payload.accessToken,
            refreshToken: payload.refreshToken ?? existing.refreshToken,
            expiresAt: expiresAt,
            tokenType: payload.tokenType ?? existing.tokenType
        )
        saveToken(updated, accountID: account.id)
        return updated
    }

    // MARK: - 授权请求包装

    public func withAuthorizedRequest(
        account: CloudDriveAccount,
        buildRequest: @Sendable (CloudOAuthToken) throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        var token = try await resolveValidToken(for: account)
        var req = try buildRequest(token)
        req.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")
        let immutableReq = req

        let (data, http) = try await retryPolicy.perform {
            try await self.transport.send(immutableReq)
        }
        if http.statusCode == 401, canRefreshToken(token, account: account) {
            token = try await refreshAccessTokenSingleFlight(
                account: account,
                failedAccessToken: token.accessToken
            )
            var retryReq = try buildRequest(token)
            retryReq.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")
            let immutableRetryReq = retryReq
            return try await retryPolicy.perform {
                try await self.transport.send(immutableRetryReq)
            }
        }
        return (data, http)
    }

    private func resolveValidToken(for account: CloudDriveAccount) async throws -> CloudOAuthToken {
        guard var token = loadToken(accountID: account.id) else {
            throw FileOpError(message: "未找到 Google Drive 登录凭据，请先连接账号")
        }
        if token.isExpiringSoon(within: 60), canRefreshToken(token, account: account) {
            token = try await refreshAccessTokenSingleFlight(
                account: account,
                failedAccessToken: token.accessToken
            )
        }
        return token
    }

    // MARK: - Drive REST API v3

    public func fetchQuota(account: CloudDriveAccount) async throws -> CloudQuotaInfo {
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/about",
            queryItems: [
                URLQueryItem(name: "fields", value: "user(displayName,emailAddress),storageQuota(limit,usage,usageInDrive)")
            ]
        )
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            URLRequest(url: url, timeoutInterval: 20)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "获取 Google Drive 配额失败")
        }
        let about = try JSONDecoder().decode(DriveAboutResponse.self, from: data)
        let used =
            about.storageQuota?.usage?.int64Value
            ?? about.storageQuota?.usageInDrive?.int64Value
            ?? 0
        let total = about.storageQuota?.limit?.int64Value
        let identity = about.user?.emailAddress ?? about.user?.displayName
        return CloudQuotaInfo(
            usedBytes: used,
            totalBytes: total,
            accountEmailOrName: identity,
            updatedAt: Date()
        )
    }

    public func listDirectory(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        try Task.checkCancellation()
        let resolvedFolderID = folderID.isEmpty ? account.rootFolderID : folderID
        var entries: [FileEntry] = []
        for try await page in listDirectoryPages(
            account: account,
            folderID: resolvedFolderID,
            cacheManager: cacheManager
        ) {
            entries.append(contentsOf: page)
        }
        try Task.checkCancellation()
        return sortEntries(entries, sharedDrivesFirst: resolvedFolderID != Self.sharedDrivesVirtualID)
    }

    public func listDirectoryPages(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager? = nil
    ) -> AsyncThrowingStream<[FileEntry], Error> {
        AsyncThrowingStream { continuation in
            let producerTask = Task {
                do {
                    let resolvedFolderID = folderID.isEmpty ? account.rootFolderID : folderID

                    if resolvedFolderID == Self.sharedDrivesVirtualID {
                        try await self.streamSharedDrivesPages(account: account, continuation: continuation)
                        continuation.finish()
                        return
                    }

                    let isRoot = resolvedFolderID == "root" || resolvedFolderID == account.rootFolderID
                    let escaped = Self.escapeDriveQuery(resolvedFolderID)
                    let query = "'\(escaped)' in parents and trashed = false"
                    var pageToken: String? = nil
                    var seenPageTokens = Set<String>()
                    var pagesFetched = 0

                    while pagesFetched < Self.maxPaginationPages {
                        try Task.checkCancellation()
                        var pageEntries: [FileEntry] = []
                        let nextToken: String?

                        if pagesFetched == 0 && isRoot {
                            async let hasSharedDrives = self.probeHasSharedDrives(account: account)
                            async let firstPage = self.fetchFilesPage(
                                account: account,
                                query: query,
                                pageToken: nil,
                                cacheManager: cacheManager
                            )
                            let (sharedDrivesExist, pageResult) = try await (hasSharedDrives, firstPage)
                            if sharedDrivesExist {
                                pageEntries.append(self.makeSharedDrivesVirtualEntry(account: account))
                            }
                            pageEntries.append(contentsOf: pageResult.entries)
                            nextToken = pageResult.nextPageToken
                        } else {
                            let pageResult = try await self.fetchFilesPage(
                                account: account,
                                query: query,
                                pageToken: pageToken,
                                cacheManager: cacheManager
                            )
                            pageEntries.append(contentsOf: pageResult.entries)
                            nextToken = pageResult.nextPageToken
                        }

                        try Task.checkCancellation()
                        continuation.yield(pageEntries)
                        pagesFetched += 1

                        guard let candidateToken = nextToken,
                            !candidateToken.isEmpty,
                            candidateToken != pageToken,
                            seenPageTokens.insert(candidateToken).inserted
                        else {
                            break
                        }
                        pageToken = candidateToken
                    }

                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                producerTask.cancel()
            }
        }
    }

    private func probeHasSharedDrives(account: CloudDriveAccount) async -> Bool {
        guard
            let sharedDrives = try? await listSharedDrivesPage(
                account: account,
                pageSize: 1,
                pageToken: nil,
                fields: "drives(id)"
            )
        else {
            return false
        }
        return !sharedDrives.drives.isEmpty
    }

    private func makeSharedDrivesVirtualEntry(account: CloudDriveAccount) -> FileEntry {
        let virtualURL = CloudLocationURL.make(
            provider: .googleDrive,
            accountID: account.id,
            remoteID: Self.sharedDrivesVirtualID
        )
        return FileEntry(
            url: virtualURL,
            name: "共享云端硬盘 (Shared Drives)",
            isDirectory: true,
            localizedKind: "共享云端硬盘",
            isRemote: true,
            remoteID: Self.sharedDrivesVirtualID,
            mimeType: "application/vnd.google-apps.folder",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: nil
        )
    }

    private func fetchFilesPage(
        account: CloudDriveAccount,
        query: String,
        pageToken: String?,
        cacheManager: CloudCacheManager?
    ) async throws -> (entries: [FileEntry], nextPageToken: String?) {
        var items = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            URLQueryItem(name: "pageSize", value: "200"),
            URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId)"),
        ]
        if let pageToken, !pageToken.isEmpty {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        let url = try makeAPIURL(account: account, path: "/drive/v3/files", queryItems: items)
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            URLRequest(url: url, timeoutInterval: 25)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "读取 Google Drive 目录失败")
        }
        let listResp = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
        let pageEntries = (listResp.files ?? [])
            .filter { $0.trashed != true }
            .map { makeFileEntry(from: $0, account: account, cacheManager: cacheManager) }
        return (entries: pageEntries, nextPageToken: listResp.nextPageToken)
    }

    private func streamSharedDrivesPages(
        account: CloudDriveAccount,
        continuation: AsyncThrowingStream<[FileEntry], Error>.Continuation
    ) async throws {
        var pageToken: String? = nil
        var seenPageTokens = Set<String>()
        var pagesFetched = 0

        repeat {
            try Task.checkCancellation()
            let resp = try await listSharedDrivesPage(
                account: account,
                pageSize: 100,
                pageToken: pageToken,
                fields: "nextPageToken,drives(id,name)"
            )
            var pageEntries: [FileEntry] = []
            pageEntries.reserveCapacity(resp.drives.count)
            for drive in resp.drives {
                let url = CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: drive.id)
                pageEntries.append(
                    FileEntry(
                        url: url,
                        name: drive.name ?? drive.id,
                        isDirectory: true,
                        localizedKind: "共享云端硬盘",
                        isRemote: true,
                        remoteID: drive.id,
                        mimeType: "application/vnd.google-apps.folder",
                        cloudSyncState: .cloudOnly,
                        sizeOnDisk: nil
                    ))
            }
            try Task.checkCancellation()
            continuation.yield(pageEntries)
            pagesFetched += 1
            guard let nextToken = resp.nextPageToken,
                !nextToken.isEmpty,
                nextToken != pageToken,
                seenPageTokens.insert(nextToken).inserted
            else {
                break
            }
            pageToken = nextToken
        } while pagesFetched < Self.maxPaginationPages
    }

    private func listSharedDrivesPage(
        account: CloudDriveAccount,
        pageSize: Int,
        pageToken: String?,
        fields: String
    ) async throws -> DriveSharedDrivesResponse {
        var items = [
            URLQueryItem(name: "pageSize", value: "\(pageSize)"),
            URLQueryItem(name: "fields", value: fields),
        ]
        if let pageToken, !pageToken.isEmpty {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        let url = try makeAPIURL(account: account, path: "/drive/v3/drives", queryItems: items)
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            URLRequest(url: url, timeoutInterval: 20)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "获取共享云端硬盘失败")
        }
        return try JSONDecoder().decode(DriveSharedDrivesResponse.self, from: data)
    }

    public func search(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let escaped = Self.escapeDriveQuery(trimmed)
        let q = "name contains '\(escaped)' and trashed = false"
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files",
            queryItems: [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
                URLQueryItem(name: "pageSize", value: "100"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId)"),
            ]
        )
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            URLRequest(url: url, timeoutInterval: 25)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "搜索 Google Drive 失败")
        }
        let listResp = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
        let entries = (listResp.files ?? [])
            .filter { $0.trashed != true }
            .map { makeFileEntry(from: $0, account: account, cacheManager: cacheManager) }
        return sortEntries(entries, sharedDrivesFirst: false)
    }

    // MARK: - Google Workspace 导出规则 & 下载

    public static func exportSpec(forMimeType mimeType: String) -> (exportMime: String, fileExtension: String)? {
        switch mimeType {
        case "application/vnd.google-apps.document":
            return ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx")
        case "application/vnd.google-apps.spreadsheet":
            return ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx")
        case "application/vnd.google-apps.presentation":
            return ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx")
        case "application/vnd.google-apps.drawing":
            return ("image/png", "png")
        case "application/vnd.google-apps.script":
            return ("application/vnd.google-apps.script+json", "json")
        case "application/vnd.google-apps.jam":
            return ("application/pdf", "pdf")
        default:
            return nil
        }
    }

    public static func resolvedExportFilename(name: String, mimeType: String?) -> String {
        guard let mimeType, let spec = exportSpec(forMimeType: mimeType) else {
            return name
        }
        if name.lowercased().hasSuffix(".\(spec.fileExtension.lowercased())") {
            return name
        }
        return "\(name).\(spec.fileExtension)"
    }

    public func downloadFile(
        account: CloudDriveAccount,
        fileID: String,
        filename: String,
        mimeType: String? = nil,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> OpResult {
        do {
            let url: URL
            if let mimeType, mimeType.hasPrefix("application/vnd.google-apps.") {
                guard let spec = Self.exportSpec(forMimeType: mimeType) else {
                    return .failure(FileOpError(message: "不支持直接下载或导出此 Google Workspace 类型（\(mimeType)）"))
                }
                let encodedID = Self.encodePathSegment(fileID)
                url = try makeAPIURL(
                    account: account,
                    path: "/drive/v3/files/\(encodedID)/export",
                    queryItems: [
                        URLQueryItem(name: "mimeType", value: spec.exportMime)
                    ]
                )
            } else {
                let encodedID = Self.encodePathSegment(fileID)
                url = try makeAPIURL(
                    account: account,
                    path: "/drive/v3/files/\(encodedID)",
                    queryItems: [
                        URLQueryItem(name: "alt", value: "media"),
                        URLQueryItem(name: "supportsAllDrives", value: "true"),
                    ]
                )
            }

            var token = try await resolveValidToken(for: account)
            var request = URLRequest(url: url, timeoutInterval: 120)
            request.httpMethod = "GET"
            request.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")

            let result = await transport.download(request, to: destination, onProgress: onProgress, onTaskCreated: onTaskCreated)
            if case .failure(let err) = result,
                err.message.contains("HTTP 401"),
                canRefreshToken(token, account: account)
            {
                token = try await refreshAccessTokenSingleFlight(
                    account: account,
                    failedAccessToken: token.accessToken
                )
                request.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")
                return await transport.download(request, to: destination, onProgress: onProgress, onTaskCreated: onTaskCreated)
            }
            return result
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    // MARK: - 上传（<= 5 MiB Multipart / > 5 MiB FileHandle 流式 Resumable）

    public func uploadFile(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String? = nil,
        mimeType: String? = nil,
        existingFileID: String? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> Result<FileEntry, FileOpError> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "待上传文件不存在：\(localURL.lastPathComponent)"))
        }
        let attrs = try? fm.attributesOfItem(atPath: localURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let targetName = filename ?? localURL.lastPathComponent
        let resolvedMime = mimeType ?? Self.inferMimeType(for: localURL) ?? "application/octet-stream"
        let targetParent = parentFolderID.isEmpty ? account.rootFolderID : parentFolderID
        let trimmedExistingID = existingFileID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetExistingID = (trimmedExistingID?.isEmpty == false) ? trimmedExistingID : nil

        do {
            if fileSize <= Self.resumableThresholdBytes {
                return try await uploadMultipart(
                    account: account,
                    localURL: localURL,
                    fileSize: fileSize,
                    parentFolderID: targetParent,
                    filename: targetName,
                    mimeType: resolvedMime,
                    existingFileID: targetExistingID,
                    onProgress: onProgress,
                    onTaskCreated: onTaskCreated
                )
            } else {
                return try await uploadResumable(
                    account: account,
                    localURL: localURL,
                    fileSize: fileSize,
                    parentFolderID: targetParent,
                    filename: targetName,
                    mimeType: resolvedMime,
                    existingFileID: targetExistingID,
                    onProgress: onProgress,
                    onTaskCreated: onTaskCreated
                )
            }
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    private func uploadMultipart(
        account: CloudDriveAccount,
        localURL: URL,
        fileSize: Int64,
        parentFolderID: String,
        filename: String,
        mimeType: String,
        existingFileID: String? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        var metadata: [String: Any] = [
            "name": filename
        ]
        if existingFileID == nil {
            metadata["parents"] = [parentFolderID]
        }
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)
        let fileData = try Data(contentsOf: localURL)
        let boundary = "GotooBoundary-\(UUID().uuidString)"

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadataData)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let uploadPath: String
        let httpMethod: String
        if let existingFileID {
            uploadPath = "/upload/drive/v3/files/\(Self.encodePathSegment(existingFileID))"
            httpMethod = "PATCH"
        } else {
            uploadPath = "/upload/drive/v3/files"
            httpMethod = "POST"
        }

        let url = try makeAPIURL(
            account: account,
            path: uploadPath,
            queryItems: [
                URLQueryItem(name: "uploadType", value: "multipart"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
            ]
        )

        let uploadResult = try await performAuthorizedUpload(
            account: account,
            buildRequest: { token in
                var req = URLRequest(url: url, timeoutInterval: 120)
                req.httpMethod = httpMethod
                req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                req.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")
                return req
            },
            bodyData: body,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )

        switch uploadResult {
        case .failure(let err):
            return .failure(err)
        case .success(let (data, http)):
            guard (200...299).contains(http.statusCode) else {
                return .failure(Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "上传到 Google Drive 失败"))
            }
            let file = try JSONDecoder().decode(DriveFile.self, from: data)
            onProgress(1.0, fileSize, fileSize)
            return .success(makeFileEntry(from: file, account: account, cacheManager: nil))
        }
    }

    private func uploadResumable(
        account: CloudDriveAccount,
        localURL: URL,
        fileSize: Int64,
        parentFolderID: String,
        filename: String,
        mimeType: String,
        existingFileID: String? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        let uploadPath: String
        let httpMethod: String
        if let existingFileID {
            uploadPath = "/upload/drive/v3/files/\(Self.encodePathSegment(existingFileID))"
            httpMethod = "PATCH"
        } else {
            uploadPath = "/upload/drive/v3/files"
            httpMethod = "POST"
        }

        let initURL = try makeAPIURL(
            account: account,
            path: uploadPath,
            queryItems: [
                URLQueryItem(name: "uploadType", value: "resumable"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
            ]
        )
        var metadata: [String: Any] = [
            "name": filename
        ]
        if existingFileID == nil {
            metadata["parents"] = [parentFolderID]
        }
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)

        let (initData, initHTTP) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: initURL, timeoutInterval: 30)
            req.httpMethod = httpMethod
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
            req.setValue("\(fileSize)", forHTTPHeaderField: "X-Upload-Content-Length")
            req.httpBody = metadataData
            return req
        }
        guard (200...299).contains(initHTTP.statusCode) else {
            return .failure(Self.parseAPIError(data: initData, statusCode: initHTTP.statusCode, fallbackPrefix: "初始化 Google Drive 分块上传失败"))
        }
        guard let rawLocation = initHTTP.value(forHTTPHeaderField: "Location")?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawLocation.isEmpty,
            let sessionURI = URL(string: rawLocation, relativeTo: initURL)?.absoluteURL
        else {
            return .failure(FileOpError(message: "Google Drive 未返回可续传上传会话 URI (Location)"))
        }
        let allowedHosts: Set<String> = initURL.host.map { Set([CloudURLValidator.normalizedHost($0)]) } ?? []
        try CloudURLValidator.validate(
            sessionURI,
            allowedHosts: allowedHosts,
            allowedDomainSuffixes: Self.allowedUploadDomainSuffixes,
            purpose: "Google Drive 上传会话地址"
        )

        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        var offset: Int64 = 0
        while offset < fileSize {
            if Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            let remaining = fileSize - offset
            let readLen = Int(min(Int64(Self.resumableChunkSize), remaining))
            try handle.seek(toOffset: UInt64(offset))
            guard let chunkData = try handle.read(upToCount: readLen), !chunkData.isEmpty else {
                return .failure(FileOpError(message: "读取本地分块文件数据失败"))
            }
            let chunkLen = Int64(chunkData.count)
            let chunkEnd = offset + chunkLen - 1
            let capturedOffset = offset

            let chunkResult = try await performAuthorizedUpload(
                account: account,
                buildRequest: { token in
                    var chunkReq = URLRequest(url: sessionURI, timeoutInterval: 120)
                    chunkReq.httpMethod = "PUT"
                    chunkReq.setValue("\(chunkLen)", forHTTPHeaderField: "Content-Length")
                    chunkReq.setValue("bytes \(capturedOffset)-\(chunkEnd)/\(fileSize)", forHTTPHeaderField: "Content-Range")
                    chunkReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
                    chunkReq.setValue("\(token.tokenType) \(token.accessToken)", forHTTPHeaderField: "Authorization")
                    return chunkReq
                },
                bodyData: chunkData,
                onProgress: { chunkRatio, _, _ in
                    let bytesNow = min(fileSize, capturedOffset + Int64(chunkRatio * Double(chunkLen)))
                    let overall = fileSize > 0 ? min(0.99, Double(bytesNow) / Double(fileSize)) : 0
                    onProgress(overall, bytesNow, fileSize)
                },
                onTaskCreated: onTaskCreated
            )

            switch chunkResult {
            case .failure(let err):
                return .failure(err)
            case .success(let (respData, respHTTP)):
                if respHTTP.statusCode == 308 {
                    if let rangeHeader = respHTTP.value(forHTTPHeaderField: "Range"),
                        let nextOffset = Self.parseRangeNextOffset(rangeHeader)
                    {
                        if nextOffset <= offset {
                            return .failure(FileOpError(message: "Google Drive 分块上传未前进（服务器已接收字节偏移未增长：\(nextOffset) <= \(offset)）"))
                        }
                        if nextOffset <= offset + chunkLen {
                            offset = nextOffset
                        } else {
                            offset += chunkLen
                        }
                    } else {
                        offset += chunkLen
                    }
                    let overall = fileSize > 0 ? min(0.99, Double(offset) / Double(fileSize)) : 0
                    onProgress(overall, min(fileSize, offset), fileSize)
                } else if (200...299).contains(respHTTP.statusCode) {
                    let file = try JSONDecoder().decode(DriveFile.self, from: respData)
                    onProgress(1.0, fileSize, fileSize)
                    return .success(makeFileEntry(from: file, account: account, cacheManager: nil))
                } else {
                    return .failure(Self.parseAPIError(data: respData, statusCode: respHTTP.statusCode, fallbackPrefix: "分块上传失败"))
                }
            }
        }

        return .failure(FileOpError(message: "Google Drive 分块上传结束但未收到完成响应"))
    }

    private func performAuthorizedUpload(
        account: CloudDriveAccount,
        buildRequest: @Sendable (CloudOAuthToken) -> URLRequest,
        bodyData: Data,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<(Data, HTTPURLResponse), FileOpError> {
        var token = try await resolveValidToken(for: account)
        var refreshedOnUnauthorized = false
        var attempt = 0

        while attempt < retryPolicy.maxAttempts {
            if Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            let req = buildRequest(token)
            let res = await transport.upload(
                req,
                bodyData: bodyData,
                fromFile: nil,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
            switch res {
            case .failure(let err):
                return .failure(err)
            case .success(let (data, http)):
                if http.statusCode == 401,
                    !refreshedOnUnauthorized,
                    canRefreshToken(token, account: account)
                {
                    refreshedOnUnauthorized = true
                    token = try await refreshAccessTokenSingleFlight(
                        account: account,
                        failedAccessToken: token.accessToken
                    )
                    continue
                }
                if retryPolicy.shouldRetry(statusCode: http.statusCode), attempt + 1 < retryPolicy.maxAttempts {
                    let wait = retryPolicy.delay(forAttempt: attempt, response: http)
                    if wait > 0 {
                        try await Task.sleep(for: .seconds(wait))
                    }
                    attempt += 1
                    continue
                }
                return .success((data, http))
            }
        }
        return .failure(FileOpError(message: "上传请求重试次数已耗尽"))
    }

    // MARK: - 目录/文件变更操作

    public func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async throws -> FileEntry {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileOpError(message: "文件夹名称不能为空")
        }
        let targetParent = parentFolderID.isEmpty ? account.rootFolderID : parentFolderID
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files",
            queryItems: [
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
            ]
        )
        let body: [String: Any] = [
            "name": trimmed,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [targetParent],
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "新建 Google Drive 文件夹失败")
        }
        let created = try JSONDecoder().decode(DriveFile.self, from: data)
        return makeFileEntry(from: created, account: account, cacheManager: nil)
    }

    public func rename(
        account: CloudDriveAccount,
        fileID: String,
        newName: String
    ) async throws -> FileEntry {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileOpError(message: "名称不能为空")
        }
        let encodedID = Self.encodePathSegment(fileID)
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files/\(encodedID)",
            queryItems: [
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
            ]
        )
        let bodyData = try JSONSerialization.data(withJSONObject: ["name": trimmed])
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "PATCH"
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "重命名失败")
        }
        let updated = try JSONDecoder().decode(DriveFile.self, from: data)
        return makeFileEntry(from: updated, account: account, cacheManager: nil)
    }

    public func move(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        currentParentIDs: [String]? = nil
    ) async throws -> FileEntry {
        let encodedID = Self.encodePathSegment(fileID)
        let existingParents: [String]
        if let currentParentIDs {
            existingParents = currentParentIDs
        } else {
            let metaURL = try makeAPIURL(
                account: account,
                path: "/drive/v3/files/\(encodedID)",
                queryItems: [
                    URLQueryItem(name: "fields", value: "parents"),
                    URLQueryItem(name: "supportsAllDrives", value: "true"),
                ]
            )
            let (metaData, metaHTTP) = try await withAuthorizedRequest(account: account) { _ in
                URLRequest(url: metaURL, timeoutInterval: 20)
            }
            guard (200...299).contains(metaHTTP.statusCode) else {
                throw Self.parseAPIError(data: metaData, statusCode: metaHTTP.statusCode, fallbackPrefix: "获取文件父目录失败")
            }
            let meta = try JSONDecoder().decode(DriveParentsOnly.self, from: metaData)
            existingParents = meta.parents ?? []
        }

        var queryItems = [
            URLQueryItem(name: "addParents", value: toParentID),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
        ]
        if !existingParents.isEmpty {
            queryItems.append(URLQueryItem(name: "removeParents", value: existingParents.joined(separator: ",")))
        }
        let url = try makeAPIURL(account: account, path: "/drive/v3/files/\(encodedID)", queryItems: queryItems)
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "PATCH"
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{}".utf8)
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "移动文件失败")
        }
        let updated = try JSONDecoder().decode(DriveFile.self, from: data)
        return makeFileEntry(from: updated, account: account, cacheManager: nil)
    }

    public func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String? = nil
    ) async throws -> FileEntry {
        let encodedID = Self.encodePathSegment(fileID)
        let targetParent = toParentID.isEmpty ? account.rootFolderID : toParentID
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files/\(encodedID)/copy",
            queryItems: [
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,createdTime,parents,trashed,md5Checksum,driveId"),
            ]
        )
        var body: [String: Any] = ["parents": [targetParent]]
        if let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            body["name"] = trimmed
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "复制文件失败")
        }
        let copied = try JSONDecoder().decode(DriveFile.self, from: data)
        return makeFileEntry(from: copied, account: account, cacheManager: nil)
    }

    public func trash(account: CloudDriveAccount, fileID: String) async throws {
        let encodedID = Self.encodePathSegment(fileID)
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files/\(encodedID)",
            queryItems: [URLQueryItem(name: "supportsAllDrives", value: "true")]
        )
        let bodyData = try JSONSerialization.data(withJSONObject: ["trashed": true])
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "PATCH"
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "移入回收站失败")
        }
    }

    public func deletePermanently(account: CloudDriveAccount, fileID: String) async throws {
        let encodedID = Self.encodePathSegment(fileID)
        let url = try makeAPIURL(
            account: account,
            path: "/drive/v3/files/\(encodedID)",
            queryItems: [URLQueryItem(name: "supportsAllDrives", value: "true")]
        )
        let (data, http) = try await withAuthorizedRequest(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "DELETE"
            return req
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(data: data, statusCode: http.statusCode, fallbackPrefix: "彻底删除失败")
        }
    }

    // MARK: - 内部辅助方法

    private func makeAPIURL(
        account: CloudDriveAccount,
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        let rawBase = account.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseString = (rawBase?.isEmpty == false) ? rawBase! : Self.defaultBaseURL
        _ = try CloudURLValidator.validateBaseURL(baseString, purpose: "Google Drive API 地址")
        guard var comps = URLComponents(string: baseString) else {
            throw FileOpError(message: "无效的 Google Drive API 地址")
        }
        let existingPath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        let subPath = path.hasPrefix("/") ? path : "/\(path)"
        comps.path = existingPath + subPath
        if !queryItems.isEmpty {
            comps.queryItems = queryItems
        }
        guard let url = comps.url else {
            throw FileOpError(message: "无法构造 Google Drive 请求 URL")
        }
        return try CloudURLValidator.validate(url, purpose: "Google Drive API 地址")
    }

    private func makeFileEntry(
        from file: DriveFile,
        account: CloudDriveAccount,
        cacheManager: CloudCacheManager?
    ) -> FileEntry {
        let isDir = file.mimeType == "application/vnd.google-apps.folder"
        let virtualURL = CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: file.id)
        let cacheFilename = Self.resolvedExportFilename(name: file.name, mimeType: file.mimeType)
        let syncState: CloudSyncState
        let diskSize: Int64?

        if isDir {
            syncState = .cloudOnly
            diskSize = nil
        } else if let cacheManager,
            cacheManager.isMaterialized(accountID: account.id, remoteID: file.id, filename: cacheFilename)
        {
            syncState = .materialized
            diskSize = cacheManager.cachedSizeOnDisk(accountID: account.id, remoteID: file.id, filename: cacheFilename) ?? 0
        } else {
            syncState = .cloudOnly
            diskSize = 0
        }

        let localizedKind: String?
        switch file.mimeType {
        case "application/vnd.google-apps.folder": localizedKind = "文件夹"
        case "application/vnd.google-apps.document": localizedKind = "Google 文档"
        case "application/vnd.google-apps.spreadsheet": localizedKind = "Google 表格"
        case "application/vnd.google-apps.presentation": localizedKind = "Google 幻灯片"
        case "application/vnd.google-apps.drawing": localizedKind = "Google 绘图"
        case "application/vnd.google-apps.shortcut": localizedKind = "Google 云端硬盘快捷方式"
        default: localizedKind = nil
        }

        return FileEntry(
            url: virtualURL,
            name: file.name,
            isDirectory: isDir,
            fileSize: isDir ? nil : file.size?.int64Value,
            modificationDate: LockedISO8601DateParser.parse(file.modifiedTime),
            creationDate: LockedISO8601DateParser.parse(file.createdTime),
            localizedKind: localizedKind,
            isRemote: true,
            remoteID: file.id,
            remoteParentIDs: file.parents,
            mimeType: file.mimeType,
            cloudSyncState: syncState,
            sizeOnDisk: diskSize,
            remoteMD5Checksum: isDir ? nil : file.md5Checksum
        )
    }

    private func sortEntries(_ entries: [FileEntry], sharedDrivesFirst: Bool) -> [FileEntry] {
        entries.sorted { lhs, rhs in
            if sharedDrivesFirst {
                let lhsShared = lhs.remoteID == Self.sharedDrivesVirtualID
                let rhsShared = rhs.remoteID == Self.sharedDrivesVirtualID
                if lhsShared != rhsShared { return lhsShared }
            }
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func escapeDriveQuery(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    private static func encodePathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? segment
    }

    private static func formURLEncodedData(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?")
        let encoded = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func parseRangeNextOffset(_ header: String) -> Int64? {
        // 格式如 "bytes=0-2097151"
        guard let dashIdx = header.lastIndex(of: "-") else { return nil }
        let endStr = String(header[header.index(after: dashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastByte = Int64(endStr) else { return nil }
        return lastByte + 1
    }

    private static func inferMimeType(for url: URL) -> String? {
        let ext = url.pathExtension
        guard !ext.isEmpty, let utType = UTType(filenameExtension: ext) else { return nil }
        return utType.preferredMIMEType
    }

    private static func parseAPIError(data: Data, statusCode: Int, fallbackPrefix: String) -> FileOpError {
        if let errResp = try? JSONDecoder().decode(DriveErrorEnvelope.self, from: data),
            let msg = errResp.error?.message, !msg.isEmpty
        {
            return FileOpError(message: "\(fallbackPrefix)（HTTP \(statusCode)）：\(msg)")
        }
        if let oauthErr = try? JSONDecoder().decode(OAuthErrorResponse.self, from: data) {
            let detail = oauthErr.errorDescription ?? oauthErr.error
            if let detail, !detail.isEmpty {
                return FileOpError(message: "\(fallbackPrefix)（HTTP \(statusCode)）：\(detail)")
            }
        }
        return FileOpError(message: "\(fallbackPrefix)：HTTP \(statusCode)")
    }
}

// MARK: - Google Drive JSON 模型

private struct FlexibleInt64: Decodable {
    let int64Value: Int64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intVal = try? container.decode(Int64.self) {
            int64Value = intVal
        } else if let strVal = try? container.decode(String.self) {
            int64Value = Int64(strVal)
        } else {
            int64Value = nil
        }
    }
}

private struct OAuthTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let tokenType: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
    }
}

private struct OAuthErrorResponse: Decodable {
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private struct DriveErrorEnvelope: Decodable {
    struct Inner: Decodable {
        let code: Int?
        let message: String?
    }
    let error: Inner?
}

private struct DriveAboutResponse: Decodable {
    struct User: Decodable {
        let displayName: String?
        let emailAddress: String?
    }
    struct StorageQuota: Decodable {
        let limit: FlexibleInt64?
        let usage: FlexibleInt64?
        let usageInDrive: FlexibleInt64?
    }
    let user: User?
    let storageQuota: StorageQuota?
}

private struct DriveSharedDrivesResponse: Decodable {
    struct DriveItem: Decodable {
        let id: String
        let name: String?
    }
    let nextPageToken: String?
    let drives: [DriveItem]

    enum CodingKeys: String, CodingKey {
        case nextPageToken
        case drives
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nextPageToken = try c.decodeIfPresent(String.self, forKey: .nextPageToken)
        drives = try c.decodeIfPresent([DriveItem].self, forKey: .drives) ?? []
    }
}

private struct DriveFileListResponse: Decodable {
    let nextPageToken: String?
    let files: [DriveFile]?
}

private struct DriveFile: Decodable {
    let id: String
    let name: String
    let mimeType: String?
    let size: FlexibleInt64?
    let modifiedTime: String?
    let createdTime: String?
    let parents: [String]?
    let trashed: Bool?
    let md5Checksum: String?
    let driveId: String?
}

private struct DriveParentsOnly: Decodable {
    let parents: [String]?
}
