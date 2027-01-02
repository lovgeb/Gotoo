import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import os

// MARK: - Loopback OAuth Callback Listener (127.0.0.1 fixed or ephemeral port)

public final class LoopbackOAuthListener: Sendable {
    public static let defaultFixedPort: UInt16 = 53682
    public static let callbackPath = "/oauth2callback"
    public static var defaultFixedRedirectURI: String {
        "http://127.0.0.1:\(defaultFixedPort)\(callbackPath)"
    }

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

    public func start(preferredPort: UInt16? = nil) async throws -> URL {
        if Task.isCancelled {
            stop()
            throw FileOpError(
                message: GotooL10n.text("cloud.oauth.error.cancelled", defaultValue: "Authorization was cancelled")
            )
        }

        let endpointPort: NWEndpoint.Port
        if let preferredPort {
            guard let fixedPort = NWEndpoint.Port(rawValue: preferredPort) else {
                throw FileOpError(
                    message: GotooL10n.text(
                        "cloud.oauth.error.portUnavailable",
                        defaultValue: "Unable to acquire local OAuth callback port"
                    )
                )
            }
            endpointPort = fixedPort
        } else {
            endpointPort = .any
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)
        let nwListener = try NWListener(using: params)

        self.state.withLockUnchecked {
            $0.listener = nwListener
            $0.boundPort = nil
            $0.isStopped = false
        }

        let port: UInt16 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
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
                            self?.clearListener(nwListener)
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
                        self?.clearListener(nwListener)
                        nwListener.cancel()
                        if let preferredPort, case .posix(let code) = error, code == .EADDRINUSE {
                            stateBox.fail(
                                FileOpError(
                                    message: String(
                                        format: GotooL10n.text(
                                            "cloud.oauth.error.portInUseFormat",
                                            defaultValue:
                                                "Local OAuth callback port %lld is already in use. Close any other app or sign-in using port %lld and try again."
                                        ),
                                        Int(preferredPort),
                                        Int(preferredPort)
                                    )
                                )
                            )
                        } else {
                            stateBox.fail(
                                FileOpError.from(
                                    error,
                                    action: GotooL10n.text(
                                        "cloud.oauth.action.startListener",
                                        defaultValue: "Start local OAuth callback listener"
                                    )
                                )
                            )
                        }
                    case .cancelled:
                        self?.clearListener(nwListener)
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
                let alreadyStopped = self.state.withLockUnchecked { $0.isStopped }
                if alreadyStopped {
                    nwListener.cancel()
                    stateBox.fail(
                        FileOpError(
                            message: GotooL10n.text(
                                "cloud.oauth.error.listenerCancelled",
                                defaultValue: "Local OAuth listener was cancelled"
                            )
                        )
                    )
                    return
                }
                nwListener.start(queue: self.queue)
            }
        } onCancel: {
            self.stop()
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)\(Self.callbackPath)") else {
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

    private func clearListener(_ target: NWListener) {
        state.withLockUnchecked { state in
            if state.listener === target {
                state.listener = nil
            }
        }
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
        return base64URLEncode(Data((UUID().uuidString + UUID().uuidString).utf8))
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
