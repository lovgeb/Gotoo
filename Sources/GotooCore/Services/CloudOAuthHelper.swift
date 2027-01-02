import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UniformTypeIdentifiers
import os

// MARK: - Loopback OAuth Callback Listener (127.0.0.1 ephemeral port)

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
    private let providerDisplayName: String

    public init(providerDisplayName: String = "Cloud Drive") {
        self.providerDisplayName = providerDisplayName
    }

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
                        stateBox.fail(
                            FileOpError(
                                message: GotooL10n.text(
                                    "cloud.oauth.error.portUnavailable",
                                    defaultValue: "Unable to acquire local OAuth callback port"
                                )
                            )
                        )
                    }
                case .failed(let error):
                    stateBox.fail(
                        FileOpError.from(
                            error,
                            action: GotooL10n.text(
                                "cloud.oauth.action.startListener",
                                defaultValue: "Start local OAuth callback listener"
                            )
                        )
                    )
                case .cancelled:
                    stateBox.fail(
                        FileOpError(
                            message: GotooL10n.text(
                                "cloud.oauth.error.listenerCancelled",
                                defaultValue: "Local OAuth listener was cancelled"
                            )
                        )
                    )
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
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.oauth.error.callbackURLInvalid",
                    defaultValue: "Unable to construct OAuth callback URL"
                )
            )
        }
        return url
    }

    public func waitForCallback(expectedState: String, timeout: TimeInterval = 180) async throws -> String {
        if Task.isCancelled {
            stop()
            throw FileOpError(
                message: GotooL10n.text("cloud.oauth.error.cancelled", defaultValue: "Authorization was cancelled")
            )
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
                            continuation.resume(
                                throwing: FileOpError(
                                    message: GotooL10n.text(
                                        "cloud.oauth.error.listenerStopped",
                                        defaultValue: "OAuth listener has stopped"
                                    )
                                )
                            )
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(max(1, timeout)))
                    let timeoutError = FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.timeout",
                            defaultValue: "Timed out waiting for browser OAuth authorization"
                        )
                    )
                    self.failPending(with: timeoutError)
                    throw timeoutError
                }
                guard let code = try await group.next() else {
                    throw FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.incomplete",
                            defaultValue: "Authorization did not complete"
                        )
                    )
                }
                group.cancelAll()
                self.stop()
                return code
            }
        } onCancel: {
            self.failPending(
                with: FileOpError(
                    message: GotooL10n.text("cloud.oauth.error.cancelled", defaultValue: "Authorization was cancelled")
                )
            )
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
        failPending(
            with: FileOpError(
                message: GotooL10n.text("cloud.oauth.error.cancelled", defaultValue: "Authorization was cancelled")
            )
        )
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
            if error != nil {
                connection.cancel()
                return
            }
            guard let data, let raw = String(data: data, encoding: .utf8),
                let firstLine = raw.components(separatedBy: "\r\n").first
            else {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.invalidRequest", defaultValue: "Invalid Request"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.parseFailed",
                            defaultValue: "Unable to parse the browser callback request."
                        )
                    )
                )
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.invalidRequest", defaultValue: "Invalid Request"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.malformedLine",
                            defaultValue: "Malformed HTTP request line."
                        )
                    )
                )
                return
            }
            let target = String(parts[1])
            guard let comps = URLComponents(string: "http://127.0.0.1\(target)") else {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.invalidRequest", defaultValue: "Invalid Request"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.paramsFailed",
                            defaultValue: "Unable to parse callback parameters."
                        )
                    )
                )
                return
            }
            if comps.path != "/oauth2callback" && comps.path != "/" {
                self.sendHTTPResponse(
                    on: connection,
                    status: "404 Not Found",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.notFound", defaultValue: "Not Found"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.ignoredPath",
                            defaultValue: "Ignored non-callback request."
                        )
                    )
                )
                return
            }
            let items = comps.queryItems ?? []
            if let oauthError = items.first(where: { $0.name == "error" })?.value {
                let desc = items.first(where: { $0.name == "error_description" })?.value ?? oauthError
                let body = String(
                    format: GotooL10n.text(
                        "cloud.oauth.html.providerError",
                        defaultValue: "%@ returned an error: %@. You can close this tab and return to Gotoo."
                    ),
                    self.providerDisplayName,
                    desc
                )
                self.sendHTTPResponse(
                    on: connection,
                    status: "200 OK",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.failedTitle", defaultValue: "Authorization Incomplete"),
                        body: body
                    )
                )
                self.failPending(
                    with: FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "cloud.oauth.error.providerFailed",
                                defaultValue: "%@ OAuth authorization failed: %@"
                            ),
                            self.providerDisplayName,
                            desc
                        )
                    )
                )
                return
            }
            let stateValue = items.first(where: { $0.name == "state" })?.value
            let code = items.first(where: { $0.name == "code" })?.value
            let expected = self.state.withLockUnchecked { $0.expectedState }

            guard let code, !code.isEmpty else {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.missingCodeTitle", defaultValue: "Missing Code"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.missingCodeBody",
                            defaultValue: "The callback did not include an authorization code."
                        )
                    )
                )
                self.failPending(
                    with: FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.missingCode",
                            defaultValue: "OAuth callback is missing the authorization code"
                        )
                    )
                )
                return
            }
            if let expected, stateValue != expected {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    html: Self.htmlPage(
                        title: GotooL10n.text("cloud.oauth.html.stateMismatchTitle", defaultValue: "State Mismatch"),
                        body: GotooL10n.text(
                            "cloud.oauth.html.stateMismatchBody",
                            defaultValue: "OAuth state verification failed. Authorization was rejected."
                        )
                    )
                )
                self.failPending(
                    with: FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.stateMismatch",
                            defaultValue: "OAuth state verification failed"
                        )
                    )
                )
                return
            }
            let successBody = String(
                format: GotooL10n.text(
                    "cloud.oauth.html.successBody",
                    defaultValue: "Gotoo has been authorized for %@. You can close this tab and return to the app."
                ),
                self.providerDisplayName
            )
            self.sendHTTPResponse(
                on: connection,
                status: "200 OK",
                html: Self.htmlPage(
                    title: GotooL10n.text("cloud.oauth.html.successTitle", defaultValue: "Authorization Successful"),
                    body: successBody
                )
            )
            self.succeedPending(with: code)
        }
    }

    private func sendHTTPResponse(on connection: NWConnection, status: String, html: String) {
        let payload = Self.buildHTTPResponse(status: status, html: html)
        connection.send(
            content: payload,
            completion: .contentProcessed { _ in
                connection.cancel()
            }
        )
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
            <html lang="en">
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

// MARK: - Shared OAuth2 PKCE + ASWebAuthenticationSession Helper

public enum CloudOAuthHelper {
    public static func generateCodeVerifier() -> String {
        randomBase64URLString(byteCount: 32)
    }

    internal static func generateCodeVerifier(length: Int) -> String {
        let clampedLength = min(128, max(43, length))
        let byteCount = ((clampedLength * 3) + 3) / 4
        return String(randomBase64URLString(byteCount: byteCount).prefix(clampedLength))
    }

    public static func codeChallengeS256(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func generateState() -> String {
        randomBase64URLString(byteCount: 24)
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomBase64URLString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status == errSecSuccess {
            return base64URLEncode(Data(bytes))
        }
        var fallbackBytes = [UInt8](repeating: 0, count: byteCount)
        for index in fallbackBytes.indices {
            fallbackBytes[index] = UInt8.random(in: UInt8.min...UInt8.max)
        }
        return base64URLEncode(Data(fallbackBytes))
    }

    @MainActor
    public static func authenticateWithWebSession(
        authURL: URL,
        callbackURLScheme: String,
        expectedState: String,
        presentationWindow: NSWindow? = nil
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let anchorProvider = WebAuthPresentationProvider(window: presentationWindow)
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackURLScheme
            ) { callbackURL, error in
                _ = anchorProvider
                if let error {
                    continuation.resume(
                        throwing: FileOpError.from(
                            error,
                            action: GotooL10n.text("cloud.oauth.action.authorize", defaultValue: "OAuth authorization")
                        )
                    )
                    return
                }
                guard let callbackURL,
                    let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
                else {
                    continuation.resume(
                        throwing: FileOpError(
                            message: GotooL10n.text(
                                "cloud.oauth.error.missingCode",
                                defaultValue: "OAuth callback is missing the authorization code"
                            )
                        )
                    )
                    return
                }
                let items = comps.queryItems ?? []
                if let oauthError = items.first(where: { $0.name == "error" })?.value {
                    let desc = items.first(where: { $0.name == "error_description" })?.value ?? oauthError
                    continuation.resume(throwing: FileOpError(message: desc))
                    return
                }
                let returnedState = items.first(where: { $0.name == "state" })?.value
                if returnedState != expectedState {
                    continuation.resume(
                        throwing: FileOpError(
                            message: GotooL10n.text(
                                "cloud.oauth.error.stateMismatch",
                                defaultValue: "OAuth state verification failed"
                            )
                        )
                    )
                    return
                }
                guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                    continuation.resume(
                        throwing: FileOpError(
                            message: GotooL10n.text(
                                "cloud.oauth.error.missingCode",
                                defaultValue: "OAuth callback is missing the authorization code"
                            )
                        )
                    )
                    return
                }
                continuation.resume(returning: code)
            }
            session.presentationContextProvider = anchorProvider
            session.prefersEphemeralWebBrowserSession = false
            if !session.start() {
                continuation.resume(
                    throwing: FileOpError(
                        message: GotooL10n.text(
                            "cloud.oauth.error.sessionStartFailed",
                            defaultValue: "Unable to start system OAuth authentication session"
                        )
                    )
                )
            }
        }
    }

    public static func formURLEncodedBody(_ parameters: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = parameters.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    // MARK: - Shared Secret Storage Helpers

    @discardableResult
    internal static func saveToken(_ token: CloudOAuthToken, secretStore: any CloudSecretStore, key: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(token), let json = String(data: data, encoding: .utf8) else { return false }
        return secretStore.saveSecret(json, key: key)
    }

    internal static func loadToken(secretStore: any CloudSecretStore, key: String) -> CloudOAuthToken? {
        guard let json = secretStore.loadSecret(key: key) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudOAuthToken.self, from: Data(json.utf8))
    }

    internal static func deleteToken(secretStore: any CloudSecretStore, key: String) {
        secretStore.deleteSecret(key: key)
    }

    @discardableResult
    internal static func saveClientSecret(_ secret: String?, secretStore: any CloudSecretStore, key: String) -> Bool {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            secretStore.deleteSecret(key: key)
            return true
        }
        return secretStore.saveSecret(trimmed, key: key)
    }

    internal static func loadClientSecret(secretStore: any CloudSecretStore, key: String) -> String? {
        guard let value = secretStore.loadSecret(key: key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    internal static func deleteClientSecret(secretStore: any CloudSecretStore, key: String) {
        secretStore.deleteSecret(key: key)
    }

    // MARK: - Shared URL, Token Request & Authorized Request Helpers

    internal static func validatedURL(_ raw: String, allowLoopbackForTesting: Bool, purpose: String) throws -> URL {
        guard let url = URL(string: raw) else {
            let fmt = GotooL10n.text("cloud.error.invalidURL", defaultValue: "Invalid URL for %@")
            throw FileOpError(message: String(format: fmt, purpose))
        }
        return try CloudURLValidator.validate(url, allowLoopbackForTesting: allowLoopbackForTesting, purpose: purpose)
    }

    internal static func resolvedBaseURL(
        customBaseURL: String?,
        defaultBaseURL: String,
        allowLoopbackForTesting: Bool,
        purpose: String
    ) throws -> String {
        guard let custom = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty else {
            return defaultBaseURL
        }
        let cleaned = custom.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        _ = try validatedURL(cleaned, allowLoopbackForTesting: allowLoopbackForTesting, purpose: purpose)
        return cleaned
    }

    internal static func resolvedTokenEndpoint(customBaseURL: String?, tokenPath: String, defaultEndpoint: String) -> String {
        guard let customBase = customBaseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !customBase.isEmpty else {
            return defaultEndpoint
        }
        return "\(customBase)\(tokenPath)"
    }

    internal static func buildAuthorizationURL(
        endpoint: String,
        queryItems: [URLQueryItem],
        invalidEndpointMessage: String
    ) throws -> URL {
        guard var comps = URLComponents(string: endpoint) else {
            throw FileOpError(message: invalidEndpointMessage)
        }
        comps.queryItems = queryItems
        guard let url = comps.url else {
            throw FileOpError(message: invalidEndpointMessage)
        }
        return url
    }

    internal static func decodeTokenResponse(
        data: Data,
        fallbackRefreshToken: String? = nil,
        fallbackTokenType: String = "Bearer"
    ) throws -> CloudOAuthToken {
        struct TokenPayload: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: Double?
            let tokenType: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(TokenPayload.self, from: data)
        return CloudOAuthToken(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken ?? fallbackRefreshToken,
            expiresAt: decoded.expiresIn.map { Date().addingTimeInterval($0) },
            tokenType: decoded.tokenType ?? fallbackTokenType
        )
    }

    internal static func performFormTokenRequest(
        endpoint: String,
        purpose: String,
        parameters: [(String, String)],
        fallbackRefreshToken: String? = nil,
        transport: any CloudHTTPTransport,
        retryPolicy: CloudRetryPolicy,
        allowLoopbackForTesting: Bool,
        parseError: (Data, Int) -> FileOpError
    ) async throws -> CloudOAuthToken {
        let url = try validatedURL(endpoint, allowLoopbackForTesting: allowLoopbackForTesting, purpose: purpose)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formURLEncodedBody(parameters)
        let immutableRequest = req
        let (data, response) = try await retryPolicy.perform { try await transport.send(immutableRequest) }
        guard (200..<300).contains(response.statusCode) else {
            throw parseError(data, response.statusCode)
        }
        return try decodeTokenResponse(data: data, fallbackRefreshToken: fallbackRefreshToken)
    }

    internal static func resolveAccessToken(
        accountID: UUID,
        loadToken: @escaping @Sendable () -> CloudOAuthToken?,
        refreshCoordinator: CloudTokenRefreshCoordinator,
        notAuthenticatedMessage: String,
        refreshOperation: @escaping @Sendable (CloudOAuthToken) async throws -> CloudOAuthToken
    ) async throws -> CloudOAuthToken {
        guard let token = loadToken() else {
            throw FileOpError(message: notAuthenticatedMessage)
        }
        if token.isExpiringSoon(), token.refreshToken != nil {
            return try await refreshCoordinator.refresh(
                accountID: accountID,
                failedAccessToken: token.accessToken,
                currentToken: loadToken,
                isStillValid: { !$0.isExpiringSoon() },
                operation: { try await refreshOperation(token) }
            )
        }
        return token
    }

    internal static func performAuthorizedRequest(
        accountID: UUID,
        transport: any CloudHTTPTransport,
        retryPolicy: CloudRetryPolicy,
        refreshCoordinator: CloudTokenRefreshCoordinator,
        loadToken: @escaping @Sendable () -> CloudOAuthToken?,
        notAuthenticatedMessage: String,
        refreshOperation: @escaping @Sendable (CloudOAuthToken) async throws -> CloudOAuthToken,
        buildRequest: (String) throws -> URLRequest,
        parseError: (Data, Int) -> FileOpError
    ) async throws -> (Data, HTTPURLResponse) {
        var token = try await resolveAccessToken(
            accountID: accountID,
            loadToken: loadToken,
            refreshCoordinator: refreshCoordinator,
            notAuthenticatedMessage: notAuthenticatedMessage,
            refreshOperation: refreshOperation
        )
        let initialRequest = try buildRequest(token.accessToken)
        var (data, response) = try await retryPolicy.perform { try await transport.send(initialRequest) }
        if response.statusCode == 401, let currentToken = loadToken(), currentToken.refreshToken != nil {
            token = try await refreshCoordinator.refresh(
                accountID: accountID,
                failedAccessToken: token.accessToken,
                currentToken: loadToken,
                isStillValid: { !$0.isExpiringSoon() },
                operation: { try await refreshOperation(currentToken) }
            )
            let retryRequest = try buildRequest(token.accessToken)
            (data, response) = try await retryPolicy.perform { try await transport.send(retryRequest) }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw parseError(data, response.statusCode)
        }
        return (data, response)
    }

    // MARK: - Shared Remote FileEntry Assembly

    internal static func makeRemoteFileEntry(
        url: URL,
        name: String,
        isDirectory: Bool,
        fileSize: Int64?,
        modificationDate: Date?,
        creationDate: Date?,
        accountID: UUID,
        remoteID: String,
        mimeType: String? = nil,
        cacheManager: CloudCacheManager?
    ) -> FileEntry {
        let isMaterialized =
            !isDirectory
            && (cacheManager?.isMaterialized(accountID: accountID, remoteID: remoteID, filename: name) ?? false)
        let localizedKind: String
        if isDirectory {
            localizedKind = GotooL10n.text("common.folder", defaultValue: "Folder")
        } else {
            let ext = (name as NSString).pathExtension
            localizedKind =
                UTType(filenameExtension: ext)?.localizedDescription
                ?? GotooL10n.text("common.file", defaultValue: "File")
        }
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isHidden: name.hasPrefix("."),
            fileSize: isDirectory ? nil : fileSize,
            modificationDate: modificationDate,
            creationDate: creationDate,
            localizedKind: localizedKind,
            isRemote: true,
            remoteID: remoteID,
            mimeType: mimeType,
            cloudSyncState: isMaterialized ? .materialized : .cloudOnly
        )
    }
}

@MainActor
private final class WebAuthPresentationProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    private weak var window: NSWindow?

    init(window: NSWindow?) {
        self.window = window
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
    }
}
