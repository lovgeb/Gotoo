import AppKit
import CryptoKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

// MARK: - Test Doubles (MockCloudTransport)

private final class MockCloudTransport: CloudHTTPTransport, @unchecked Sendable {

    enum RequestKind: Sendable {
        case send
        case download
        case upload
    }

    struct RecordedRequest: @unchecked Sendable {
        let kind: RequestKind
        let request: URLRequest
        let bodyData: Data?
        let fileURL: URL?
        let allowedHosts: Set<String>
        let allowedDomainSuffixes: [String]
    }

    private let lock = NSLock()
    private var _recorded: [RecordedRequest] = []

    var sendHandler: (@Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse))?
    var downloadHandler: (@Sendable (URLRequest, URL, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)?
    var uploadHandler:
        (@Sendable (URLRequest, Data?, URL?, Int, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> Result<(Data, HTTPURLResponse), FileOpError>)?

    var recordedRequests: [RecordedRequest] {
        lock.withLock { _recorded }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index = lock.withLock { () -> Int in
            let idx = _recorded.count
            _recorded.append(
                RecordedRequest(
                    kind: .send,
                    request: request,
                    bodyData: request.httpBody,
                    fileURL: nil,
                    allowedHosts: [],
                    allowedDomainSuffixes: []
                )
            )
            return idx
        }
        guard let handler = sendHandler else {
            throw FileOpError(message: "MockCloudTransport.sendHandler not configured for \(request.url?.absoluteString ?? "")")
        }
        return try await handler(request, index)
    }

    func download(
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

    func download(
        _ request: URLRequest,
        to destination: URL,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        lock.withLock {
            _recorded.append(
                RecordedRequest(
                    kind: .download,
                    request: request,
                    bodyData: nil,
                    fileURL: nil,
                    allowedHosts: allowedHosts,
                    allowedDomainSuffixes: allowedDomainSuffixes
                )
            )
        }
        guard let handler = downloadHandler else {
            return .failure(FileOpError(message: "MockCloudTransport.downloadHandler not configured"))
        }
        return await handler(request, destination, onProgress)
    }

    func upload(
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

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        let index = lock.withLock { () -> Int in
            let idx = _recorded.count
            _recorded.append(
                RecordedRequest(
                    kind: .upload,
                    request: request,
                    bodyData: bodyData,
                    fileURL: fileURL,
                    allowedHosts: allowedHosts,
                    allowedDomainSuffixes: allowedDomainSuffixes
                )
            )
            return idx
        }
        guard let handler = uploadHandler else {
            return .failure(FileOpError(message: "MockCloudTransport.uploadHandler not configured"))
        }
        return await handler(request, bodyData, fileURL, index, onProgress)
    }

    static func httpResponse(
        url: URL,
        statusCode: Int,
        headers: [String: String] = [:]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
    }

    static func jsonResponse(
        url: URL,
        statusCode: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        object: Any
    ) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        return (data, httpResponse(url: url, statusCode: statusCode, headers: headers))
    }

    static func jsonResult(
        url: URL,
        statusCode: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        object: Any
    ) -> Result<(Data, HTTPURLResponse), FileOpError> {
        do {
            return .success(try jsonResponse(url: url, statusCode: statusCode, headers: headers, object: object))
        } catch {
            preconditionFailure("MockCloudTransport.jsonResponse failed: \(error)")
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&value) }
    }

    var current: Value {
        lock.withLock { value }
    }
}

// MARK: - Cloud & Drives Acceptance Tests (M1 & M2)

@Suite("Cloud Storage and Drives Tests")
struct CloudAndDrivesTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-cloud-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func formParams(from bodyData: Data?) -> [String: String] {
        guard let bodyData, let raw = String(data: bodyData, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let k = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let v = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            out[k] = v
        }
        return out
    }

    // MARK: - 1. Google Drive Client (Primary)

    @Test("Google Drive PKCE verifier/challenge, authorization URL validation, and code exchange with/without clientSecret")
    func googleDrivePKCEAndCodeExchange() async throws {
        let verifierA = GoogleDriveClient.generateCodeVerifier()
        let verifierB = GoogleDriveClient.generateCodeVerifier()
        #expect(verifierA.count == 64)
        #expect(verifierA != verifierB)
        let allowedChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        #expect(verifierA.unicodeScalars.allSatisfy { allowedChars.contains($0) })

        let challenge = GoogleDriveClient.codeChallenge(for: verifierA)
        #expect(!challenge.isEmpty)
        #expect(!challenge.contains("+"))
        #expect(!challenge.contains("/"))
        #expect(!challenge.contains("="))

        // Verify RFC 7636 S256 deterministic digest
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let rfcChallenge = GoogleDriveClient.codeChallenge(for: rfcVerifier)
        #expect(rfcChallenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0),
            authEndpoint: "https://auth.mock.test/oauth2/v2/auth",
            tokenEndpoint: "https://token.mock.test/token"
        )

        // Empty clientID must throw
        do {
            _ = try client.buildAuthorizationURL(
                clientID: "   ",
                redirectURI: "http://127.0.0.1:12345/oauth2callback",
                codeChallenge: challenge,
                state: "state-1"
            )
            Issue.record("Expected empty clientID to fail")
        } catch {
            // Expected FileOpError
        }

        let authURL = try client.buildAuthorizationURL(
            clientID: "google-cid-1",
            redirectURI: "http://127.0.0.1:54321/oauth2callback",
            codeChallenge: challenge,
            state: "st-xyz"
        )
        let comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)
        let queryMap = Dictionary(
            uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
        #expect(queryMap["client_id"] == "google-cid-1")
        #expect(queryMap["redirect_uri"] == "http://127.0.0.1:54321/oauth2callback")
        #expect(queryMap["response_type"] == "code")
        #expect(queryMap["scope"] == GoogleDriveClient.defaultScope)
        #expect(queryMap["code_challenge"] == challenge)
        #expect(queryMap["code_challenge_method"] == "S256")
        #expect(queryMap["state"] == "st-xyz")
        #expect(queryMap["access_type"] == "offline")
        #expect(queryMap["prompt"] == "consent")

        let capturedParams = LockedBox<[String: String]>([:])
        transport.sendHandler = { request, _ in
            let parsed = formParams(from: request.httpBody)
            capturedParams.withLock { $0 = parsed }
            return try MockCloudTransport.jsonResponse(
                url: request.url!,
                object: [
                    "access_token": "ya29.token-1",
                    "refresh_token": "1//refresh-1",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                ]
            )
        }

        // Exchange without clientSecret
        let accountNoSecret = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive NoSecret",
            customClientID: "google-cid-1"
        )
        let token1 = try await client.exchangeAuthorizationCode(
            account: accountNoSecret,
            code: "auth-code-1",
            clientID: "google-cid-1",
            redirectURI: "http://127.0.0.1:54321/oauth2callback",
            codeVerifier: verifierA,
            clientSecret: nil
        )
        #expect(token1.accessToken == "ya29.token-1")
        #expect(token1.refreshToken == "1//refresh-1")
        #expect(capturedParams.current["code"] == "auth-code-1")
        #expect(capturedParams.current["grant_type"] == "authorization_code")
        #expect(capturedParams.current["code_verifier"] == verifierA)
        #expect(capturedParams.current["client_secret"] == nil)
        #expect(client.loadToken(accountID: accountNoSecret.id)?.accessToken == "ya29.token-1")
        #expect(client.loadClientSecret(accountID: accountNoSecret.id) == nil)

        // Exchange with clientSecret
        let accountWithSecret = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive WithSecret",
            customClientID: "google-cid-2"
        )
        let token2 = try await client.exchangeAuthorizationCode(
            account: accountWithSecret,
            code: "auth-code-2",
            clientID: "google-cid-2",
            redirectURI: "http://127.0.0.1:54321/oauth2callback",
            codeVerifier: verifierB,
            clientSecret: "gsec-desktop-xyz"
        )
        #expect(token2.accessToken == "ya29.token-1")
        #expect(capturedParams.current["client_secret"] == "gsec-desktop-xyz")
        #expect(client.loadClientSecret(accountID: accountWithSecret.id) == "gsec-desktop-xyz")
    }

    @Test("LoopbackOAuthListener escapes HTML entities and includes CSP and nosniff headers")
    func loopbackOAuthListenerEscapesHTMLAndSetsSecurityHeaders() throws {
        let title = #"授权失败 <"a" & 'b'>"#
        let body = #"Google 返回错误：<img src=x onerror="alert('1')">&amp;。您可以关闭此页面并返回 Gotoo。"#

        let html = LoopbackOAuthListener.htmlPage(title: title, body: body)
        #expect(html.contains("<title>授权失败 &lt;&quot;a&quot; &amp; &#39;b&#39;&gt; - Gotoo</title>"))
        #expect(html.contains("<h1>授权失败 &lt;&quot;a&quot; &amp; &#39;b&#39;&gt;</h1>"))
        #expect(html.contains("<p>Google 返回错误：&lt;img src=x onerror=&quot;alert(&#39;1&#39;)&quot;&gt;&amp;amp;。您可以关闭此页面并返回 Gotoo。</p>"))
        #expect(!html.contains("<img src=x"))
        #expect(!html.contains(#"onerror="alert"#))
        #expect(!html.contains("&amp;lt;"))

        let normalHTML = LoopbackOAuthListener.htmlPage(
            title: "授权成功",
            body: "Gotoo 已成功获取 Google Drive 授权，您可以关闭此页面返回应用。"
        )
        #expect(normalHTML.contains("<title>授权成功 - Gotoo</title>"))
        #expect(normalHTML.contains("<p>Gotoo 已成功获取 Google Drive 授权，您可以关闭此页面返回应用。</p>"))

        let responseData = LoopbackOAuthListener.buildHTTPResponse(status: "200 OK", html: html)
        let responseText = try #require(String(data: responseData, encoding: .utf8))
        let parts = responseText.components(separatedBy: "\r\n\r\n")
        #expect(parts.count == 2)

        let headerLines = parts[0].components(separatedBy: "\r\n")
        #expect(headerLines.first == "HTTP/1.1 200 OK")
        #expect(headerLines.contains("Content-Type: text/html; charset=utf-8"))
        #expect(headerLines.contains("Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'"))
        #expect(headerLines.contains("X-Content-Type-Options: nosniff"))
        #expect(headerLines.contains("Content-Length: \(Data(html.utf8).count)"))
        #expect(headerLines.contains("Connection: close"))
        #expect(parts[1] == html)
    }

    @Test("LoopbackOAuthListener binds fixed preferred port, reports conflict clearly, and stops on cancellation")
    func loopbackOAuthListenerFixedPortConflictAndCancellation() async throws {
        let primary = LoopbackOAuthListener(providerDisplayName: "Dropbox")
        defer { primary.stop() }
        let primaryURL = try await primary.start()
        let boundPort = try #require(primaryURL.port)
        let preferredPort = UInt16(boundPort)

        // Attempting to bind the same port while primary is active returns a clear localized port-conflict error
        let conflicting = LoopbackOAuthListener(providerDisplayName: "OneDrive")
        defer { conflicting.stop() }
        var conflictMessage = ""
        do {
            _ = try await conflicting.start(preferredPort: preferredPort)
            Issue.record("Expected port conflict error when preferred port \(preferredPort) is already in use")
        } catch let err as FileOpError {
            conflictMessage = err.message
        }
        #expect(conflictMessage.contains("\(preferredPort)"))

        // Once primary stops, a new listener can bind the exact preferred port and cancels cleanly
        primary.stop()
        let fixedListener = LoopbackOAuthListener(providerDisplayName: "Dropbox")
        defer { fixedListener.stop() }
        let fixedURL = try await fixedListener.start(preferredPort: preferredPort)
        #expect(fixedURL.absoluteString == "http://127.0.0.1:\(preferredPort)/oauth2callback")

        let waitTask = Task {
            try await fixedListener.waitForCallback(expectedState: "state-cancel-test", timeout: 30)
        }
        try await Task.sleep(for: .milliseconds(30))
        waitTask.cancel()
        do {
            _ = try await waitTask.value
            Issue.record("Expected waitForCallback to throw when task is cancelled")
        } catch let err as FileOpError {
            #expect(!err.message.isEmpty)
        } catch is CancellationError {
            // Also acceptable if cancelled before entering continuation
        }
    }

    @Test("Google Drive auto-refreshes expired token and retries once on HTTP 401")
    func googleDriveAutoRefreshOnExpiryAnd401() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0),
            tokenEndpoint: "https://token.mock.test/token"
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work Drive",
            customClientID: "cid-refresh",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveClientSecret("sec-refresh", accountID: account.id)

        // Case 1: Expiring within 60s triggers proactive refresh before API call
        client.saveToken(
            CloudOAuthToken(
                accessToken: "expired-tok",
                refreshToken: "ref-1",
                expiresAt: Date().addingTimeInterval(15),
                tokenType: "Bearer"
            ),
            accountID: account.id
        )

        let callLog = LockedBox<[String]>([])
        transport.sendHandler = { request, _ in
            let path = request.url?.path ?? ""
            callLog.withLock { $0.append("\(request.httpMethod ?? "") \(path)") }

            if path == "/token" {
                let params = formParams(from: request.httpBody)
                #expect(params["grant_type"] == "refresh_token")
                #expect(params["refresh_token"] == "ref-1")
                #expect(params["client_secret"] == "sec-refresh")
                return try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: [
                        "access_token": "fresh-tok-1",
                        "expires_in": 3600,
                        "token_type": "Bearer",
                    ]
                )
            }
            if path == "/drive/v3/about" {
                let auth = request.value(forHTTPHeaderField: "Authorization")
                if auth == "Bearer fresh-tok-1" {
                    return try MockCloudTransport.jsonResponse(
                        url: request.url!,
                        object: [
                            "user": ["displayName": "Alice", "emailAddress": "alice@example.com"],
                            "storageQuota": ["limit": "10000", "usage": "2500"],
                        ]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Invalid Credentials"]]
                )
            }
            return try MockCloudTransport.jsonResponse(url: request.url!, statusCode: 404, object: [:])
        }

        let quota1 = try await client.fetchQuota(account: account)
        #expect(quota1.usedBytes == 2500)
        #expect(quota1.totalBytes == 10000)
        #expect(quota1.accountEmailOrName == "alice@example.com")
        #expect(callLog.current == ["POST /token", "GET /drive/v3/about"])

        // Case 2: Non-expired token receives HTTP 401 -> refreshes -> retries API call
        callLog.withLock { $0.removeAll() }
        client.saveToken(
            CloudOAuthToken(
                accessToken: "stale-server-tok",
                refreshToken: "ref-2",
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            ),
            accountID: account.id
        )
        transport.sendHandler = { request, _ in
            let path = request.url?.path ?? ""
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            callLog.withLock { $0.append("\(path)|\(auth)") }

            if path == "/token" {
                return try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: [
                        "access_token": "fresh-tok-2",
                        "expires_in": 3600,
                        "token_type": "Bearer",
                    ]
                )
            }
            if auth == "Bearer stale-server-tok" {
                return try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Token revoked"]]
                )
            }
            return try MockCloudTransport.jsonResponse(
                url: request.url!,
                object: [
                    "user": ["displayName": "Alice", "emailAddress": "alice@example.com"],
                    "storageQuota": ["limit": "20000", "usage": "5000"],
                ]
            )
        }

        let quota2 = try await client.fetchQuota(account: account)
        #expect(quota2.usedBytes == 5000)
        #expect(quota2.totalBytes == 20000)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "fresh-tok-2")
        #expect(
            callLog.current == [
                "/drive/v3/about|Bearer stale-server-tok",
                "/token|",
                "/drive/v3/about|Bearer fresh-tok-2",
            ])
    }

    @Test("Google Drive paginated listing, Shared Drives, and search query escaping")
    func googleDriveListPaginationSharedDrivesAndSearch() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Drive",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let capturedSearchQ = LockedBox<String?>(nil)
        transport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })

            if url.path == "/drive/v3/drives" {
                if qItems["pageToken"] == "drv-p2" {
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "drives": [["id": "drive-2", "name": "Finance Drive"]]
                        ]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "nextPageToken": qItems["pageSize"] == "1" ? NSNull() : "drv-p2",
                        "drives": [["id": "drive-1", "name": "Engineering Drive"]],
                    ]
                )
            }

            if url.path == "/drive/v3/files" {
                let q = qItems["q"] ?? ""
                if q.contains("name contains") {
                    capturedSearchQ.withLock { $0 = q }
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "files": [
                                [
                                    "id": "hit-1",
                                    "name": "O'Reilly\\2026 Notes.md",
                                    "mimeType": "text/markdown",
                                    "size": "512",
                                ]
                            ]
                        ]
                    )
                }
                if qItems["pageToken"] == "page-2" {
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "files": [
                                [
                                    "id": "f-2",
                                    "name": "Budget.xlsx",
                                    "mimeType": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                                    "size": "2048",
                                    "modifiedTime": "2026-10-01T12:00:00Z",
                                ],
                                [
                                    "id": "f-trashed",
                                    "name": "Deleted.txt",
                                    "mimeType": "text/plain",
                                    "trashed": true,
                                ],
                            ]
                        ]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "nextPageToken": "page-2",
                        "files": [
                            [
                                "id": "dir-1",
                                "name": "Projects",
                                "mimeType": "application/vnd.google-apps.folder",
                            ],
                            [
                                "id": "f-1",
                                "name": "Spec.gdoc",
                                "mimeType": "application/vnd.google-apps.document",
                            ],
                        ],
                    ]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        // Root listing includes synthetic Shared Drives entry + both pages, excluding trashed
        let rootEntries = try await client.listDirectory(account: account, folderID: "root")
        #expect(rootEntries.first?.remoteID == GoogleDriveClient.sharedDrivesVirtualID)
        #expect(rootEntries.first?.isDirectory == true)
        let names = rootEntries.map(\.name)
        #expect(names.contains("Projects"))
        #expect(names.contains("Spec.gdoc"))
        #expect(names.contains("Budget.xlsx"))
        #expect(!names.contains("Deleted.txt"))

        // __shared_drives__ virtual folder lists paginated shared drives
        let sharedEntries = try await client.listDirectory(account: account, folderID: GoogleDriveClient.sharedDrivesVirtualID)
        #expect(sharedEntries.count == 2)
        #expect(sharedEntries.allSatisfy { $0.isDirectory })
        #expect(Set(sharedEntries.compactMap(\.remoteID)) == ["drive-1", "drive-2"])

        // Search escapes single quote & backslash
        let searchHits = try await client.search(account: account, query: "O'Reilly\\2026")
        #expect(searchHits.count == 1)
        #expect(capturedSearchQ.current == "name contains 'O\\'Reilly\\\\2026' and trashed = false")
    }

    @Test("Google Drive binary download, Workspace Docs export, and non-exportable guard")
    func googleDriveDownloadAndExport() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Drive",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-dl", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let downloadedURLs = LockedBox<[URL]>([])
        transport.downloadHandler = { request, destination, onProgress in
            if let url = request.url {
                downloadedURLs.withLock { $0.append(url) }
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-dl")
            let payload = Data("exported-or-binary-bytes".utf8)
            try? payload.write(to: destination)
            onProgress(1.0, Int64(payload.count), Int64(payload.count))
            return .success(())
        }

        // Binary download
        let binDest = dir.appendingPathComponent("archive.zip")
        let binRes = await client.downloadFile(
            account: account,
            fileID: "bin-1",
            filename: "archive.zip",
            mimeType: "application/zip",
            to: binDest
        )
        if case .failure(let err) = binRes {
            Issue.record("Binary download failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: binDest.path))
        #expect(downloadedURLs.current.last?.path == "/drive/v3/files/bin-1")
        #expect(downloadedURLs.current.last?.query?.contains("alt=media") == true)

        // Google Doc -> .docx export
        let resolvedDocName = GoogleDriveClient.resolvedExportFilename(
            name: "Annual Report",
            mimeType: "application/vnd.google-apps.document"
        )
        #expect(resolvedDocName == "Annual Report.docx")

        let docDest = dir.appendingPathComponent(resolvedDocName)
        let docRes = await client.downloadFile(
            account: account,
            fileID: "doc-1",
            filename: "Annual Report",
            mimeType: "application/vnd.google-apps.document",
            to: docDest
        )
        if case .failure(let err) = docRes {
            Issue.record("Workspace export failed: \(err.message)")
        }
        #expect(downloadedURLs.current.last?.path == "/drive/v3/files/doc-1/export")
        let docComps = URLComponents(url: downloadedURLs.current.last!, resolvingAgainstBaseURL: false)
        let exportMime = docComps?.queryItems?.first(where: { $0.name == "mimeType" })?.value
        #expect(exportMime == "application/vnd.openxmlformats-officedocument.wordprocessingml.document")

        // Non-exportable shortcut & form must fail cleanly without calling transport
        let countBefore = downloadedURLs.current.count
        for nonExportable in ["application/vnd.google-apps.shortcut", "application/vnd.google-apps.form"] {
            let res = await client.downloadFile(
                account: account,
                fileID: "bad-1",
                filename: "Item",
                mimeType: nonExportable,
                to: dir.appendingPathComponent("unused")
            )
            if case .success = res {
                Issue.record("Expected non-exportable \(nonExportable) to fail")
            }
        }
        #expect(downloadedURLs.current.count == countBefore)
    }

    @Test("Google Drive multipart upload (0-byte & small) and streamed resumable chunked upload (308 + progress + cancel)")
    func googleDriveMultipartAndResumableUploads() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Drive",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-up", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        // 1. 0-byte multipart upload
        let emptyURL = dir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)

        let uploadContentTypes = LockedBox<[String]>([])
        transport.uploadHandler = { request, bodyData, _, _, onProgress in
            if let ct = request.value(forHTTPHeaderField: "Content-Type") {
                uploadContentTypes.withLock { $0.append(ct) }
            }
            let total = Int64(bodyData?.count ?? 0)
            onProgress(1.0, total, total)
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: [
                    "id": "up-empty",
                    "name": "empty.txt",
                    "mimeType": "text/plain",
                    "size": "0",
                ]
            )
        }

        let emptyRes = await client.uploadFile(account: account, localURL: emptyURL, parentFolderID: "root")
        guard case .success(let emptyEntry) = emptyRes else {
            Issue.record("0-byte multipart upload failed")
            return
        }
        #expect(emptyEntry.remoteID == "up-empty")
        #expect(uploadContentTypes.current.first?.hasPrefix("multipart/related; boundary=") == true)

        // 2. Resumable upload (> 5 MiB: 16.5 MiB -> 3 chunks of 8 MiB, 8 MiB, 0.5 MiB)
        let totalSize = 16 * 1024 * 1024 + 512 * 1024
        var payload = Data(count: totalSize)
        for i in stride(from: 0, to: totalSize, by: 4096) {
            payload[i] = UInt8((i / 4096) & 0xFF)
        }
        let bigURL = dir.appendingPathComponent("large.bin")
        try payload.write(to: bigURL)

        let sessionURI = "https://drive.mock.test/resumable/sess-1"
        let initHeaders = LockedBox<[String: String]>([:])
        transport.sendHandler = { request, _ in
            #expect(request.url?.path == "/upload/drive/v3/files")
            #expect(request.url?.query?.contains("uploadType=resumable") == true)
            initHeaders.withLock {
                $0["X-Upload-Content-Type"] = request.value(forHTTPHeaderField: "X-Upload-Content-Type")
                $0["X-Upload-Content-Length"] = request.value(forHTTPHeaderField: "X-Upload-Content-Length")
            }
            let resp = MockCloudTransport.httpResponse(
                url: request.url!,
                statusCode: 200,
                headers: ["Location": sessionURI]
            )
            return (Data(), resp)
        }

        let reassembled = LockedBox<Data>(Data())
        let contentRanges = LockedBox<[String]>([])
        let chunkCount = LockedBox<Int>(0)

        transport.uploadHandler = { request, bodyData, _, _, onProgress in
            #expect(request.url?.absoluteString == sessionURI)
            #expect(request.httpMethod == "PUT")
            let range = request.value(forHTTPHeaderField: "Content-Range") ?? ""
            contentRanges.withLock { $0.append(range) }
            if let bodyData {
                reassembled.withLock { $0.append(bodyData) }
                onProgress(1.0, Int64(bodyData.count), Int64(bodyData.count))
            }
            let idx = chunkCount.withLock { val -> Int in
                val += 1
                return val
            }
            if idx < 3 {
                let endByte = idx * GoogleDriveClient.resumableChunkSize - 1
                let resp = MockCloudTransport.httpResponse(
                    url: request.url!,
                    statusCode: 308,
                    headers: idx == 1 ? ["Range": "bytes=0-\(endByte)"] : [:]
                )
                return .success((Data(), resp))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                statusCode: 200,
                object: [
                    "id": "up-big",
                    "name": "large.bin",
                    "mimeType": "application/octet-stream",
                    "size": "\(totalSize)",
                ]
            )
        }

        let progressValues = LockedBox<[Double]>([])
        let bigRes = await client.uploadFile(
            account: account,
            localURL: bigURL,
            parentFolderID: "folder-p",
            onProgress: { ratio, _, _ in
                progressValues.withLock { $0.append(ratio) }
            }
        )
        guard case .success(let bigEntry) = bigRes else {
            Issue.record("Resumable upload failed")
            return
        }
        #expect(bigEntry.remoteID == "up-big")
        #expect(initHeaders.current["X-Upload-Content-Length"] == "\(totalSize)")
        #expect(initHeaders.current["X-Upload-Content-Type"] != nil)
        #expect(
            contentRanges.current == [
                "bytes 0-8388607/\(totalSize)",
                "bytes 8388608-16777215/\(totalSize)",
                "bytes 16777216-\(totalSize - 1)/\(totalSize)",
            ])
        #expect(reassembled.current == payload)
        #expect(progressValues.current.last == 1.0)
        #expect(progressValues.current.contains(where: { $0 > 0 && $0 < 1.0 }))

        // 3. Cancellation during resumable upload
        let cancelChunkCount = LockedBox<Int>(0)
        let taskHolder = LockedBox<Task<Result<FileEntry, FileOpError>, Never>?>(nil)
        transport.uploadHandler = { request, _, _, _, _ in
            let idx = cancelChunkCount.withLock { val -> Int in
                val += 1
                return val
            }
            if idx == 1 {
                taskHolder.current?.cancel()
                let resp = MockCloudTransport.httpResponse(url: request.url!, statusCode: 308)
                return .success((Data(), resp))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "should-not-finish", "name": "large.bin"]
            )
        }

        let (readyStream, readyCont) = AsyncStream<Void>.makeStream()
        let cancelTask = Task {
            for await _ in readyStream { break }
            return await client.uploadFile(account: account, localURL: bigURL, parentFolderID: "folder-p")
        }
        taskHolder.withLock { $0 = cancelTask }
        readyCont.finish()
        let cancelRes = await cancelTask.value
        if case .success = cancelRes {
            Issue.record("Expected cancelled resumable upload to fail")
        }
        #expect(cancelChunkCount.current == 1)
    }

    @Test("Google Drive mutations (mkdir, rename, move with parents lookup, trash, delete) and 429 Retry-After")
    func googleDriveMutationsAndRateLimitRetry() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 3, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Drive",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-mut", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let events = LockedBox<[String]>([])
        let attemptsForCreate = LockedBox<Int>(0)

        transport.sendHandler = { request, _ in
            let url = request.url!
            let method = request.httpMethod ?? ""
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })
            events.withLock { $0.append("\(method) \(url.path)") }

            // Simulate 429 with Retry-After on first createFolder attempt
            if method == "POST" && url.path == "/drive/v3/files" {
                let count = attemptsForCreate.withLock { val -> Int in
                    val += 1
                    return val
                }
                if count == 1 {
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        statusCode: 429,
                        headers: ["Retry-After": "0"],
                        object: ["error": ["code": 429, "message": "Rate Limit Exceeded"]]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "id": "new-dir-1",
                        "name": "Receipts",
                        "mimeType": "application/vnd.google-apps.folder",
                    ]
                )
            }

            if method == "GET" && url.path == "/drive/v3/files/item-1" && qItems["fields"] == "parents" {
                return try MockCloudTransport.jsonResponse(url: url, object: ["parents": ["old-p1", "old-p2"]])
            }

            if method == "PATCH" && url.path == "/drive/v3/files/item-1" {
                if let add = qItems["addParents"] {
                    #expect(add == "dest-parent")
                    #expect(qItems["removeParents"] == "old-p1,old-p2")
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "id": "item-1",
                        "name": "Renamed.pdf",
                        "mimeType": "application/pdf",
                    ]
                )
            }

            if method == "DELETE" && url.path == "/drive/v3/files/item-1" {
                return (Data(), MockCloudTransport.httpResponse(url: url, statusCode: 204))
            }

            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        // createFolder recovers from 429
        let created = try await client.createFolder(account: account, parentFolderID: "root", name: "Receipts")
        #expect(created.remoteID == "new-dir-1")
        #expect(created.isDirectory)
        #expect(attemptsForCreate.current == 2)

        // rename
        let renamed: FileEntry = try await client.rename(account: account, fileID: "item-1", newName: "Renamed.pdf")
        #expect(renamed.name == "Renamed.pdf")

        // move without explicit currentParentIDs triggers GET fields=parents then PATCH addParents/removeParents
        _ = try await client.move(account: account, fileID: "item-1", toParentID: "dest-parent")

        // trash & deletePermanently
        try await client.trash(account: account, fileID: "item-1")
        try await client.deletePermanently(account: account, fileID: "item-1")

        #expect(events.current.contains("GET /drive/v3/files/item-1"))
        #expect(events.current.contains("DELETE /drive/v3/files/item-1"))
    }

    // MARK: - 2. 123云盘 Client (Secondary)

    @Test("123云盘 access_token auth, auto-refresh on expiry & code=401/HTTP 401, and envelope error handling")
    func pan123AuthRefreshAndErrors() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )

        let authCalls = LockedBox<Int>(0)
        let mode = LockedBox<String>("normal")

        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/api/v1/access_token" {
                #expect(request.value(forHTTPHeaderField: "Platform") == "open_platform")
                let bodyObj = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                #expect(bodyObj?["clientID"] as? String == "pan-id")
                #expect(bodyObj?["clientSecret"] as? String == "pan-sec")

                let seq = authCalls.withLock { val -> Int in
                    val += 1
                    return val
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "accessToken": "pan-tok-\(seq)",
                            "expiredAt": "2030-01-01T00:00:00Z",
                        ],
                    ]
                )
            }

            if url.path == "/api/v1/user/info" {
                #expect(request.value(forHTTPHeaderField: "Platform") == "open_platform")
                let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""

                switch mode.current {
                case "envelope401":
                    if auth == "Bearer stale-pan-tok" {
                        return try MockCloudTransport.jsonResponse(
                            url: url,
                            statusCode: 200,
                            object: ["code": 401, "message": "token expired"]
                        )
                    }
                case "http401":
                    if auth == "Bearer stale-http-tok" {
                        return try MockCloudTransport.jsonResponse(
                            url: url,
                            statusCode: 401,
                            object: ["code": 401, "message": "unauthorized"]
                        )
                    }
                case "envelopeError":
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        statusCode: 200,
                        object: ["code": 5003, "message": "空间权限不足"]
                    )
                default:
                    break
                }

                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "nickname": "GotooUser",
                            "spaceUsed": 400,
                            "spacePermanent": 1000,
                            "spaceTemp": 600,
                        ],
                    ]
                )
            }

            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        // Initial credential auth
        let tok1 = try await client.authenticateWithCredentials(
            account: account,
            clientID: "pan-id",
            clientSecret: "pan-sec"
        )
        #expect(tok1.accessToken == "pan-tok-1")
        #expect(client.loadCredentials(accountID: account.id)?.clientID == "pan-id")

        // Quota calculation: spaceUsed=400, spacePermanent+spaceTemp=1600
        let quota = try await client.fetchQuota(account: account)
        #expect(quota.usedBytes == 400)
        #expect(quota.totalBytes == 1600)
        #expect(quota.usageFraction == 0.25)
        #expect(quota.accountEmailOrName == "GotooUser")

        // Expiring token within 120s auto-refreshes proactively
        client.saveToken(
            CloudOAuthToken(accessToken: "expiring-tok", expiresAt: Date().addingTimeInterval(30)),
            accountID: account.id
        )
        _ = try await client.fetchQuota(account: account)
        #expect(authCalls.current == 2)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "pan-tok-2")

        // Envelope code == 401 triggers refresh & retry
        mode.withLock { $0 = "envelope401" }
        client.saveToken(
            CloudOAuthToken(accessToken: "stale-pan-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        _ = try await client.fetchQuota(account: account)
        #expect(authCalls.current == 3)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "pan-tok-3")

        // HTTP 401 triggers refresh & retry
        mode.withLock { $0 = "http401" }
        client.saveToken(
            CloudOAuthToken(accessToken: "stale-http-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        _ = try await client.fetchQuota(account: account)
        #expect(authCalls.current == 4)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "pan-tok-4")

        // Non-zero code envelope surfaces message as FileOpError
        mode.withLock { $0 = "envelopeError" }
        do {
            _ = try await client.fetchQuota(account: account)
            Issue.record("Expected non-zero 123pan envelope code to throw")
        } catch let err as FileOpError {
            #expect(err.message.contains("空间权限不足"))
        }
    }

    @Test("123云盘 paginated file/list, null fileList tolerance, dual dates, and trashed == 0 filtering")
    func pan123ListPaginationNullAndDualDates() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        transport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })
            #expect(url.path == "/api/v2/file/list")

            if qItems["lastFileId"] == nil {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "lastFileId": 200,
                            "fileList": [
                                [
                                    "fileId": 101,
                                    "filename": "WorkFolder",
                                    "type": 1,
                                    "trashed": 0,
                                    "createAt": "2026-09-01 08:30:00",
                                    "updateAt": "2026-09-02T10:15:30Z",
                                ],
                                [
                                    "fileId": 102,
                                    "filename": "Contract.pdf",
                                    "type": 0,
                                    "size": 12345,
                                    "trashed": 0,
                                    "createAt": "2026-09-03 09:00:00",
                                    "updateAt": "2026-09-03 18:45:00",
                                ],
                                [
                                    "fileId": 103,
                                    "filename": "Trashed.txt",
                                    "type": 0,
                                    "size": 100,
                                    "trashed": 1,
                                ],
                            ],
                        ],
                    ]
                )
            }

            // Second page with lastFileId=200 returns null fileList & lastFileId = -1
            #expect(qItems["lastFileId"] == "200")
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "code": 0,
                    "message": "ok",
                    "data": [
                        "lastFileId": -1,
                        "fileList": NSNull(),
                    ],
                ]
            )
        }

        let entries = try await client.listDirectory(account: account, parentID: "0")
        #expect(entries.count == 2)
        #expect(entries[0].isDirectory == true)
        #expect(entries[0].remoteID == "101")
        #expect(entries[0].creationDate != nil)
        #expect(entries[0].modificationDate != nil)
        #expect(entries[1].name == "Contract.pdf")
        #expect(entries[1].fileSize == 12345)
        #expect(entries[1].creationDate != nil)
        #expect(entries[1].modificationDate != nil)
        #expect(!entries.contains(where: { $0.name == "Trashed.txt" }))
    }

    @Test("123云盘 upload: reuse=true instant upload, 0-byte file, and reuse=false slice multipart + upload_complete")
    func pan123UploadsReuseZeroByteAndSlices() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-u", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        // 1. reuse = true (秒传)
        let reuseFile = dir.appendingPathComponent("instant.txt")
        try Data("hello-pan123".utf8).write(to: reuseFile)

        transport.sendHandler = { request, _ in
            let url = request.url!
            #expect(url.path == "/upload/v2/file/create")
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "code": 0,
                    "message": "ok",
                    "data": [
                        "fileID": 9001,
                        "reuse": true,
                    ],
                ]
            )
        }
        let reuseProgress = LockedBox<[Double]>([])
        let reuseRes = await client.uploadFile(
            account: account,
            localURL: reuseFile,
            parentFolderID: "0",
            onProgress: { r, _, _ in reuseProgress.withLock { $0.append(r) } }
        )
        guard case .success(let reuseEntry) = reuseRes else {
            Issue.record("123pan reuse upload failed")
            return
        }
        #expect(reuseEntry.remoteID == "9001")
        #expect(reuseProgress.current.last == 1.0)
        #expect(transport.recordedRequests.filter { $0.kind == .upload }.isEmpty)

        // 2. 0-byte file (reuse = false)
        let zeroFile = dir.appendingPathComponent("zero.bin")
        try Data().write(to: zeroFile)
        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/upload/v2/file/create" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-zero",
                            "sliceSize": 1000,
                            "servers": ["https://upload.123pan.mock.test"],
                        ],
                    ]
                )
            }
            if url.path == "/upload/v2/file/upload_complete" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": true, "fileID": 9002],
                    ]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }
        let zeroRes = await client.uploadFile(account: account, localURL: zeroFile, parentFolderID: "0")
        guard case .success(let zeroEntry) = zeroRes else {
            Issue.record("123pan 0-byte upload failed")
            return
        }
        #expect(zeroEntry.remoteID == "9002")
        #expect(zeroEntry.fileSize == 0)

        // 3. reuse = false with 2500 bytes & sliceSize = 1000 -> 3 slices + async poll
        let multiFile = dir.appendingPathComponent("chunked.dat")
        let multiData = Data((0..<2500).map { UInt8($0 & 0xFF) })
        try multiData.write(to: multiFile)

        let completeCalled = LockedBox<Bool>(false)
        let asyncPollCount = LockedBox<Int>(0)
        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-multi",
                            "sliceSize": 1000,
                            "servers": ["https://upload-node.123pan.com"],
                        ],
                    ]
                )
            case "/upload/v2/file/upload_complete":
                completeCalled.withLock { $0 = true }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["async": true, "completed": false],
                    ]
                )
            case "/upload/v1/file/upload_async_result":
                let n = asyncPollCount.withLock { v -> Int in
                    v += 1; return v
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": n >= 2, "fileID": 9003],
                    ]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
            }
        }

        let uploadedSlices = LockedBox<[Data]>([])
        transport.uploadHandler = { request, bodyData, _, _, onProgress in
            #expect(request.url?.absoluteString == "https://upload-node.123pan.com/upload/v2/file/slice")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-u")
            #expect(request.value(forHTTPHeaderField: "Platform") == "open_platform")
            let ct = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            #expect(ct.hasPrefix("multipart/form-data; boundary="))
            if let bodyData {
                let text = String(decoding: bodyData, as: UTF8.self)
                #expect(text.contains("name=\"preuploadID\""))
                #expect(text.contains("pre-multi"))
                #expect(text.contains("name=\"sliceNo\""))
                #expect(text.contains("name=\"sliceMD5\""))
                #expect(text.contains("name=\"slice\"; filename=\"slice\""))
                uploadedSlices.withLock { $0.append(bodyData) }
                onProgress(1.0, Int64(bodyData.count), Int64(bodyData.count))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["code": 0, "message": "ok"]
            )
        }

        let multiProgress = LockedBox<[Double]>([])
        let multiRes = await client.uploadFile(
            account: account,
            localURL: multiFile,
            parentFolderID: "0",
            onProgress: { r, _, _ in multiProgress.withLock { $0.append(r) } }
        )
        guard case .success(let multiEntry) = multiRes else {
            Issue.record("123pan chunked slice upload failed")
            return
        }
        #expect(multiEntry.remoteID == "9003")
        #expect(uploadedSlices.current.count == 3)
        #expect(completeCalled.current == true)
        #expect(asyncPollCount.current == 2)
        #expect(multiProgress.current.last == 1.0)
    }

    @Test("123云盘 clean CDN download (no Auth/Platform headers) and Int64 ID mutations")
    func pan123DownloadAndInt64Mutations() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-m", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let capturedPayloads = LockedBox<[String: Data]>([:])
        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/api/v1/file/download_info" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["downloadUrl": "https://cdn.123pan.com/file?token=signed"],
                    ]
                )
            }
            if let body = request.httpBody {
                capturedPayloads.withLock { $0[url.path] = body }
            }
            if url.path == "/upload/v1/file/mkdir" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["dirID": 888]]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, object: ["code": 0, "message": "ok"])
        }

        let cdnRequestHeaders = LockedBox<[String: String]>([:])
        transport.downloadHandler = { request, destination, onProgress in
            cdnRequestHeaders.withLock { $0 = request.allHTTPHeaderFields ?? [:] }
            #expect(request.url?.absoluteString == "https://cdn.123pan.com/file?token=signed")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Platform") == nil)
            let bytes = Data("cdn-body".utf8)
            try? bytes.write(to: destination)
            onProgress(1.0, Int64(bytes.count), Int64(bytes.count))
            return .success(())
        }

        let dest = dir.appendingPathComponent("dl.txt")
        let dlRes = await client.downloadFile(account: account, fileID: "555", filename: "dl.txt", to: dest)
        if case .failure(let err) = dlRes {
            Issue.record("123pan download failed: \(err.message)")
        }
        #expect(cdnRequestHeaders.current["Authorization"] == nil)
        #expect(cdnRequestHeaders.current["Platform"] == nil)
        #expect(try String(contentsOf: dest, encoding: .utf8) == "cdn-body")

        // Int64 ID serialization for mkdir, rename, move, trash, delete
        let createdFolder = try await client.createFolder(account: account, parentID: "42", name: "Archive")
        #expect(createdFolder.remoteID == "888")
        try await client.rename(account: account, fileID: "555", newName: "Renamed.txt")
        try await client.move(account: account, fileID: "555", toParentID: "888")
        try await client.trash(account: account, fileID: "555")
        try await client.deletePermanently(account: account, fileID: "555")

        let rawPayloads = capturedPayloads.current
        let payloads = rawPayloads.compactMapValues { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect((payloads["/upload/v1/file/mkdir"]?["parentID"] as? NSNumber)?.int64Value == 42)
        #expect((payloads["/api/v1/file/name"]?["fileId"] as? NSNumber)?.int64Value == 555)
        #expect(payloads["/api/v1/file/name"]?["fileName"] as? String == "Renamed.txt")
        #expect((payloads["/api/v1/file/move"]?["fileIDs"] as? [NSNumber])?.map(\.int64Value) == [555])
        #expect((payloads["/api/v1/file/move"]?["toParentFileID"] as? NSNumber)?.int64Value == 888)
        #expect((payloads["/api/v1/file/trash"]?["fileIDs"] as? [NSNumber])?.map(\.int64Value) == [555])
        #expect((payloads["/api/v1/file/delete"]?["fileIDs"] as? [NSNumber])?.map(\.int64Value) == [555])
    }

    // MARK: - 3. CloudCacheManager, CloudLocationURL & FileEntry

    @Test("CloudCacheManager materialize and evict lifecycle, CloudLocationURL round-trip, and FileEntry extension/kind")
    func cacheManagerLocationURLAndFileEntry() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = CloudCacheManager(rootDirectory: dir)
        let accountID = UUID()
        let remoteID = "1AbC_opaque_file_id"
        let filename = "QuarterlyReport.PDF"

        #expect(!cache.isMaterialized(accountID: accountID, remoteID: remoteID, filename: filename))
        #expect(cache.cachedSizeOnDisk(accountID: accountID, remoteID: remoteID, filename: filename) == nil)

        let payload = Data(repeating: 0x41, count: 4096)
        _ = try cache.storeMaterializedData(payload, accountID: accountID, remoteID: remoteID, filename: filename)
        #expect(cache.isMaterialized(accountID: accountID, remoteID: remoteID, filename: filename))
        let diskSize = cache.cachedSizeOnDisk(accountID: accountID, remoteID: remoteID, filename: filename) ?? 0
        #expect(diskSize > 0)

        try cache.evict(accountID: accountID, remoteID: remoteID)
        #expect(!cache.isMaterialized(accountID: accountID, remoteID: remoteID, filename: filename))
        #expect(cache.cachedSizeOnDisk(accountID: accountID, remoteID: remoteID, filename: filename) == nil)

        // CloudLocationURL round-trip
        let gURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root")
        let parsedG = CloudLocationURL.parse(gURL)
        #expect(parsedG?.provider == .googleDrive)
        #expect(parsedG?.accountID == accountID)
        #expect(parsedG?.remoteID == "root")

        let pURL = CloudLocationURL.make(provider: .cloud123, accountID: accountID, remoteID: "0")
        let parsedP = CloudLocationURL.parse(pURL)
        #expect(parsedP?.provider == .cloud123)
        #expect(parsedP?.accountID == accountID)
        #expect(parsedP?.remoteID == "0")

        #expect(CloudLocationURL.parse(URL(fileURLWithPath: "/tmp")) == nil)

        // FileEntry extension & localizedKind resolved from `name` on opaque ID cloud URL
        let opaqueURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: remoteID)
        let pdfEntry = FileEntry(
            url: opaqueURL,
            name: filename,
            isDirectory: false,
            fileSize: 4096,
            isRemote: true,
            remoteID: remoteID,
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        #expect(pdfEntry.fileExtension == "pdf")
        #expect(pdfEntry.localizedKind == "PDF 文件")
        #expect(pdfEntry.displayName(showExtension: false) == "QuarterlyReport")
        #expect(pdfEntry.availabilityText == "仅云端")
        #expect(pdfEntry.formattedSizeOnDisk == "0 字节")

        let imgEntry = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: accountID, remoteID: "987654"),
            name: "cover.HEIC",
            isDirectory: false,
            isRemote: true,
            remoteID: "987654"
        )
        #expect(imgEntry.fileExtension == "heic")
        #expect(imgEntry.isImage)
    }

    // MARK: - 4. M1 Drives, TaskQueue, PrivacyGuard & Settings Compatibility

    @Test("UserSettings decodes legacy v1.1 JSON with M1 defaults and round-trips cloud/location settings")
    func userSettingsLegacyAndRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyJSON = #"{"themePreset":"经典晴蓝","showHiddenFiles":true,"maxConcurrentTasks":3}"#
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.showHiddenFiles == true)
        #expect(legacyDecoded.maxConcurrentTasks == 3)
        #expect(legacyDecoded.volumeSpaceDisplay == .usageBar)
        #expect(legacyDecoded.locationIndicationMode == .outline)
        #expect(legacyDecoded.showCloudLocations == true)
        #expect(legacyDecoded.showVolumesSection == true)
        #expect(legacyDecoded.showRemoteLocations == true)
        #expect(legacyDecoded.visibleListColumns == ["name", "size", "kind", "date"])
        #expect(legacyDecoded.autoCloseListColumns == true)
        #expect(legacyDecoded.cloudAccounts.isEmpty)
        #expect(legacyDecoded.locationColors.isEmpty)

        var settings = UserSettings()
        let accID = UUID()
        settings.cloudAccounts = [
            CloudDriveAccount(
                id: accID,
                provider: .googleDrive,
                displayName: "Personal Drive",
                accountIdentifier: "me@example.com",
                customClientID: "cid-1"
            )
        ]
        settings.locationColors = [
            "cloud:\(accID.uuidString)": "#3B82F6",
            "volume-uuid:VOL-123": "#30A46C",
        ]
        settings.volumeSpaceDisplay = .inline
        settings.locationIndicationMode = .softGlow
        settings.visibleListColumns = ["name", "size", "availability", "sizeOnDisk"]
        settings.showRemoteLocations = false

        let fileURL = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(settings, to: fileURL))
        let loaded = SettingsStore.load(from: fileURL)
        #expect(loaded.cloudAccounts.count == 1)
        #expect(loaded.cloudAccounts.first?.id == accID)
        #expect(loaded.cloudAccounts.first?.provider == .googleDrive)
        #expect(loaded.locationColors["cloud:\(accID.uuidString)"] == "#3B82F6")
        #expect(loaded.locationColors["volume-uuid:VOL-123"] == "#30A46C")
        #expect(loaded.volumeSpaceDisplay == .inline)
        #expect(loaded.locationIndicationMode == .softGlow)
        #expect(loaded.visibleListColumns == ["name", "size", "availability", "sizeOnDisk"])
        #expect(loaded.showRemoteLocations == false)
    }

    @Test("FileService.mountedVolumeInfos returns startup disk first without crashing")
    func mountedVolumeInfosStartupFirst() {
        let volumes = FileService.mountedVolumeInfos()
        #expect(!volumes.isEmpty)
        #expect(volumes.first?.isStartupDisk == true)
        #expect(volumes.first?.url.path == "/")
    }

    @MainActor
    @Test("TaskQueue.enqueueAsyncRemoteTransfer completes and cancels cleanly")
    func taskQueueAsyncRemoteTransferCompleteAndCancel() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()

        // 1. Completion path
        let doneTask = queue.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "Async Cloud Download",
            destination: dir.appendingPathComponent("out.bin")
        ) { _, report in
            report(0.5, 50, 100)
            try? await Task.sleep(for: .milliseconds(20))
            report(1.0, 100, 100)
            return .success(())
        }

        for _ in 0..<80 {
            if !doneTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .finished = doneTask.state {
            #expect(doneTask.progress == 1.0)
        } else {
            Issue.record("Expected async remote transfer to finish, got \(doneTask.stateText)")
        }

        // 2. Cancellation path
        let cancelObserved = LockedBox<Bool>(false)
        let cancelTask = queue.enqueueAsyncRemoteTransfer(
            kind: .upload,
            title: "Async Cloud Upload Cancel",
            destination: CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root")
        ) { taskItem, _ in
            while !Task.isCancelled && !taskItem.isCancelled {
                try? await Task.sleep(for: .milliseconds(15))
            }
            cancelObserved.withLock { $0 = true }
            return .failure(FileOpError(message: "任务已取消"))
        }

        // Allow task to start or cancel immediately
        try await Task.sleep(for: .milliseconds(30))
        queue.cancel(cancelTask)

        for _ in 0..<80 {
            if !cancelTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .cancelled = cancelTask.state {
            #expect(cancelTask.isCancelled)
        } else {
            Issue.record("Expected async remote transfer to be cancelled, got \(cancelTask.stateText)")
        }
    }

    @Test("PrivacyGuard safely ignores gotoo-cloud:// URLs even for sensitive-looking filenames")
    func privacyGuardIgnoresCloudURLs() {
        let accountID = UUID()
        let envCloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: ".env")
        let secretsCloudURL = CloudLocationURL.make(provider: .cloud123, accountID: accountID, remoteID: "secrets.json")

        #expect(PrivacyGuard.isSensitive(url: envCloudURL) == false)
        #expect(PrivacyGuard.isSensitive(url: secretsCloudURL) == false)

        let settings = AISettings()
        #expect(PrivacyGuard.shouldIndex(url: envCloudURL, settings: settings) == false)
        #expect(PrivacyGuard.shouldIndex(url: secretsCloudURL, settings: settings) == false)

        var hybrid = AISettings()
        hybrid.privacyMode = .hybridOptIn
        #expect(PrivacyGuard.canSendToCloud(urls: [envCloudURL, secretsCloudURL], settings: hybrid) == true)
    }

    // MARK: - 5. M3 AppState, Sidebar Sections, Location Colors & Cloud Pane State

    @MainActor
    @Test("AppState location colors separate persistent volume-uuid vs session-only volume-session and omit startup disk")
    func appStateLocationColorsAndKeys() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let appState = AppState(
            settingsURL: settingsURL,
            initialSettings: UserSettings(),
            secretStore: InMemoryCloudSecretStore(),
            transport: MockCloudTransport(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let startupVol = VolumeInfo(
            id: "volume-uuid:STARTUP-UUID",
            name: "Macintosh HD",
            url: URL(fileURLWithPath: "/"),
            volumeUUID: "STARTUP-UUID",
            isStartupDisk: true,
            isInternal: true,
            isEjectable: false,
            isRemovable: false,
            isReadOnly: false,
            fileSystem: "APFS",
            totalBytes: 1_000_000,
            availableBytes: 500_000
        )
        let extVol = VolumeInfo(
            id: "volume-uuid:EXT-UUID-1",
            name: "BackupSSD",
            url: URL(fileURLWithPath: "/Volumes/BackupSSD"),
            volumeUUID: "EXT-UUID-1",
            isStartupDisk: false,
            isInternal: false,
            isEjectable: true,
            isRemovable: true,
            isReadOnly: false,
            fileSystem: "APFS",
            totalBytes: 2_000_000,
            availableBytes: 1_000_000
        )
        appState.cachedVolumeInfos = [startupVol, extVol]

        // Startup disk must return nil locationKey
        let startupPane = PaneState(currentURL: URL(fileURLWithPath: "/Users"))
        #expect(appState.locationKey(forPane: startupPane) == nil)

        // External volume returns its volume-uuid key
        let extPane = PaneState(currentURL: URL(fileURLWithPath: "/Volumes/BackupSSD/Projects"))
        #expect(appState.locationKey(forPane: extPane) == "volume-uuid:EXT-UUID-1")

        // Cloud and server panes return cloud:/server: keys
        let cloudID = UUID()
        let cloudPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "root"),
            activeCloudAccountID: cloudID,
            cloudFolderID: "root"
        )
        #expect(appState.locationKey(forPane: cloudPane) == "cloud:\(cloudID.uuidString)")

        let serverID = UUID()
        let serverPane = PaneState(
            currentURL: URL(fileURLWithPath: "/"),
            activeServerID: serverID,
            remotePath: "/"
        )
        #expect(appState.locationKey(forPane: serverPane) == "server:\(serverID.uuidString)")

        // Persistent volume-uuid color saves to settings.locationColors & disk
        appState.setLocationColor("#3B82F6", forLocationKey: "volume-uuid:EXT-UUID-1")
        #expect(appState.settings.locationColors["volume-uuid:EXT-UUID-1"] == "#3B82F6")
        #expect(appState.sessionLocationColors["volume-uuid:EXT-UUID-1"] == nil)
        #expect(appState.locationColorHex(forLocationKey: "volume-uuid:EXT-UUID-1") == "#3B82F6")
        appState.flushPendingSettingsSaveSync()
        let persisted = SettingsStore.load(from: settingsURL)
        #expect(persisted.locationColors["volume-uuid:EXT-UUID-1"] == "#3B82F6")

        // Session-only volume-session color stays only in sessionLocationColors
        let sessionKey = "volume-session:/Volumes/NoUUIDDisk"
        appState.setLocationColor("#E5484D", forLocationKey: sessionKey)
        #expect(appState.sessionLocationColors[sessionKey] == "#E5484D")
        #expect(appState.settings.locationColors[sessionKey] == nil)
        #expect(appState.locationColorHex(forLocationKey: sessionKey) == "#E5484D")

        appState.setLocationColor(nil, forLocationKey: sessionKey)
        #expect(appState.locationColorHex(forLocationKey: sessionKey) == nil)
    }

    @MainActor
    @Test("AppState.rebuildSidebarNodes separates sec-cloud, sec-vol, sec-srv and respects visibility toggles")
    func appStateSidebarSectionsAndToggles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            secretStore: InMemoryCloudSecretStore(),
            transport: MockCloudTransport(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let cloudAcc = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Google Drive",
            accountIdentifier: "user@example.com"
        )
        appState.saveCloudAccount(cloudAcc)
        let serverCfg = ServerConnectionConfig(name: "Office NAS", kind: .webdav, host: "nas.local")
        appState.updateSettings { $0.savedServers.append(serverCfg) }
        appState.rebuildSidebarNodes()

        let sectionIDs = appState.sidebarNodes.map(\.id)
        #expect(sectionIDs.contains("sec-cloud"))
        #expect(sectionIDs.contains("sec-vol"))
        #expect(sectionIDs.contains("sec-srv"))

        let cloudSection = appState.sidebarNodes.first(where: { $0.id == "sec-cloud" })
        #expect(cloudSection?.children.contains(where: { $0.cloudAccountID == cloudAcc.id && $0.kind == .cloudAccount }) == true)
        let volSection = appState.sidebarNodes.first(where: { $0.id == "sec-vol" })
        #expect(volSection?.children.contains(where: { $0.kind == .volume && $0.volumeInfo?.isStartupDisk == true && $0.locationKey == nil }) == true)
        let srvSection = appState.sidebarNodes.first(where: { $0.id == "sec-srv" })
        #expect(srvSection?.children.contains(where: { $0.serverID == serverCfg.id && $0.kind == .server }) == true)

        // Toggle visibility off one by one
        appState.updateSettings { $0.showCloudLocations = false }
        appState.rebuildSidebarNodes()
        #expect(!appState.sidebarNodes.contains(where: { $0.id == "sec-cloud" }))
        #expect(appState.sidebarNodes.contains(where: { $0.id == "sec-vol" }))
        #expect(appState.sidebarNodes.contains(where: { $0.id == "sec-srv" }))

        appState.updateSettings { $0.showVolumesSection = false }
        appState.rebuildSidebarNodes()
        #expect(!appState.sidebarNodes.contains(where: { $0.id == "sec-vol" }))

        appState.updateSettings { $0.showRemoteLocations = false }
        appState.rebuildSidebarNodes()
        #expect(!appState.sidebarNodes.contains(where: { $0.id == "sec-srv" }))
    }

    @MainActor
    @Test("AppState swapFirstTwoPanes, duplicateTab preserve cloud state and never write gotoo-cloud:// to lastPanePaths")
    func appStateCloudPanePreservationAndLastPanePathsGuard() throws {
        let dir = try makeTempDir()
        let localA = dir.appendingPathComponent("LocalA", isDirectory: true)
        let localB = dir.appendingPathComponent("LocalB", isDirectory: true)
        try FileManager.default.createDirectory(at: localA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var initial = UserSettings()
        initial.lastPanePaths = [localA.path, localB.path]
        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            secretStore: InMemoryCloudSecretStore(),
            transport: MockCloudTransport(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let tab = appState.addTab(url: localA, layout: .vertical, activate: true)
        let pane0ID = tab.panes[0].id
        let pane1ID = tab.panes[1].id

        let cloudID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "folder-42")
        let crumbs = [
            CloudBreadcrumb(id: "root", name: "我的云端硬盘"),
            CloudBreadcrumb(id: "folder-42", name: "DesignAssets"),
        ]

        let expectedFailure = PaneLoadState.failed(
            source: .cloudDirectory(accountID: cloudID, folderID: "folder-42"),
            title: "读取云端目录失败",
            message: "rate limit",
            actions: [.retry, .reconnectCloud(accountID: cloudID)]
        )

        appState.updatePane(id: pane0ID) { pane in
            pane.currentURL = cloudURL
            pane.activeCloudAccountID = cloudID
            pane.cloudFolderID = "folder-42"
            pane.cloudBreadcrumbs = crumbs
            pane.loadState = expectedFailure
        }
        appState.updatePane(id: pane1ID) { pane in
            pane.currentURL = localB
        }

        // Updating a cloud pane must not pollute lastPanePaths with gotoo-cloud://
        #expect(appState.settings.lastPanePaths.allSatisfy { !$0.hasPrefix("gotoo-cloud:") })
        #expect(appState.settings.lastPanePaths[safe: 0] == localA.path)
        #expect(appState.activeTab?.displayTitle == "DesignAssets")

        // Swap first two panes preserves all cloud fields on the swapped pane
        appState.swapFirstTwoPanes()
        let swappedPane0 = appState.activeTab?.panes[safe: 0]
        let swappedPane1 = appState.activeTab?.panes[safe: 1]
        #expect(swappedPane0?.currentURL.path == localB.path)
        #expect(swappedPane0?.activeCloudAccountID == nil)
        #expect(swappedPane0?.cloudFolderID == nil)
        #expect(swappedPane0?.cloudBreadcrumbs.isEmpty == true)
        #expect(swappedPane0?.loadState == .idle)

        #expect(swappedPane1?.currentURL == cloudURL)
        #expect(swappedPane1?.activeCloudAccountID == cloudID)
        #expect(swappedPane1?.cloudFolderID == "folder-42")
        #expect(swappedPane1?.cloudBreadcrumbs == crumbs)
        #expect(swappedPane1?.loadState == expectedFailure)
        #expect(appState.settings.lastPanePaths.allSatisfy { !$0.hasPrefix("gotoo-cloud:") })

        // Duplicate tab preserves cloud fields across panes
        appState.duplicateTab(id: tab.id)
        let dupTab = appState.activeTab
        #expect(dupTab?.id != tab.id)
        let dupPane1 = dupTab?.panes[safe: 1]
        #expect(dupPane1?.currentURL == cloudURL)
        #expect(dupPane1?.activeCloudAccountID == cloudID)
        #expect(dupPane1?.cloudFolderID == "folder-42")
        #expect(dupPane1?.cloudBreadcrumbs == crumbs)
        #expect(dupPane1?.loadState == expectedFailure)

        // syncActiveFolderToOtherPane when active pane is cloud also avoids lastPanePaths pollution
        appState.setActivePane(id: dupTab!.panes[1].id)
        appState.syncActiveFolderToOtherPane()
        #expect(appState.activeTab?.panes[safe: 0]?.activeCloudAccountID == cloudID)
        #expect(appState.activeTab?.panes[safe: 0]?.cloudFolderID == "folder-42")
        #expect(appState.settings.lastPanePaths.allSatisfy { !$0.hasPrefix("gotoo-cloud:") })
    }

    // MARK: - 6. M4/M5 CloudDriveService E2E & UI Acceptance Tests

    @MainActor
    private func findSubviews<T: NSView>(ofType type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        for sub in root.subviews {
            if let match = sub as? T {
                result.append(match)
            }
            result.append(contentsOf: findSubviews(ofType: type, in: sub))
        }
        return result
    }

    @MainActor
    private func isEffectivelyVisible(_ view: NSView, within ancestor: NSView) -> Bool {
        var cursor: NSView? = view
        while let current = cursor {
            if current.isHidden { return false }
            if current === ancestor { return true }
            cursor = current.superview
        }
        return false
    }

    private func contextActionTag(_ action: FileContextMenu.ContextAction) -> String {
        switch action {
        case .cloudDownloadNow: return "cloudDownloadNow"
        case .cloudRemoveDownload: return "cloudRemoveDownload"
        case .cloudUpload: return "cloudUpload"
        case .cloudNewFolder: return "cloudNewFolder"
        case .cloudRename: return "cloudRename"
        case .cloudTrash: return "cloudTrash"
        case .cloudDelete: return "cloudDelete"
        case .open: return "open"
        case .refresh: return "refresh"
        default: return "other"
        }
    }

    @MainActor
    @Test("CloudDriveService end-to-end Google Drive and 123云盘 workflows with cache & TaskQueue")
    func cloudDriveServiceEndToEndGoogleAndPan123() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let cache = CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache"))
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: cache,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let queue = TaskQueue()

        // --- Google Drive E2E ---
        let gAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "E2E Google Drive",
            customClientID: "g-cid",
            customBaseURL: "https://drive.e2e.test"
        )
        #expect(service.saveGoogleDirectToken(account: gAccount, accessToken: "g-tok", refreshToken: "g-ref", clientSecret: "g-sec"))
        #expect(service.hasCredentialsOrToken(for: gAccount))

        transport.sendHandler = { request, _ in
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""

            if url.path == "/drive/v3/drives" {
                return try MockCloudTransport.jsonResponse(url: url, object: ["drives": []])
            }
            if url.path == "/drive/v3/files" && method == "GET" {
                let item: [String: Any] = [
                    "id": "g-file-1",
                    "name": q.contains("name contains") ? "SearchHit.txt" : "Notes.txt",
                    "mimeType": "text/plain",
                    "size": "12",
                ]
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": [item]])
            }
            if url.path == "/drive/v3/files" && method == "POST" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "g-dir-1", "name": "NewFolder", "mimeType": "application/vnd.google-apps.folder"]
                )
            }
            if url.path == "/drive/v3/files/g-file-1" && method == "PATCH" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "g-file-1", "name": "NotesRenamed.txt", "mimeType": "text/plain"]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, object: [:])
        }
        transport.downloadHandler = { _, destination, onProgress in
            let data = Data("google-bytes".utf8)
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: destination)
            onProgress(1.0, Int64(data.count), Int64(data.count))
            return .success(())
        }
        transport.uploadHandler = { request, _, _, _, onProgress in
            onProgress(1.0, 10, 10)
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "g-up-1", "name": "local.txt", "mimeType": "text/plain", "size": "10"]
            )
        }

        let gList = await service.listDirectory(account: gAccount)
        guard case .success(let gEntries) = gList, let gFirst = gEntries.first else {
            Issue.record("Google listDirectory failed")
            return
        }
        #expect(gFirst.name == "Notes.txt")
        #expect(!service.isMaterialized(account: gAccount, entry: gFirst))

        let gMatRes = await service.materializeToCache(account: gAccount, entry: gFirst)
        guard case .success(let gCacheURL) = gMatRes else {
            Issue.record("Google materializeToCache failed")
            return
        }
        #expect(FileManager.default.fileExists(atPath: gCacheURL.path))
        #expect(service.isMaterialized(account: gAccount, entry: gFirst))

        // Listing again sees materialized state
        if case .success(let refreshed) = await service.listDirectory(account: gAccount) {
            #expect(refreshed.first?.cloudSyncState == .materialized)
            #expect((refreshed.first?.sizeOnDisk ?? 0) > 0)
        }

        if case .failure(let err) = service.evictFromCache(accountID: gAccount.id, remoteID: "g-file-1") {
            Issue.record("evictFromCache failed: \(err.message)")
        }
        #expect(!service.isMaterialized(account: gAccount, entry: gFirst))

        if case .success(let hits) = await service.search(account: gAccount, query: "SearchHit") {
            #expect(hits.first?.name == "SearchHit.txt")
        } else {
            Issue.record("Google search failed")
        }
        if case .success(let folder) = await service.createFolder(account: gAccount, parentFolderID: "root", name: "NewFolder") {
            #expect(folder.remoteID == "g-dir-1")
        } else {
            Issue.record("Google createFolder failed")
        }
        if case .failure(let err) = await service.rename(account: gAccount, fileID: "g-file-1", newName: "NotesRenamed.txt") {
            Issue.record("Google rename failed: \(err.message)")
        }
        if case .failure(let err) = await service.trash(account: gAccount, fileID: "g-file-1") {
            Issue.record("Google trash failed: \(err.message)")
        }

        let gDownloadTarget = dir.appendingPathComponent("downloaded_notes.txt")
        let dlTask = service.downloadWithTaskQueue(account: gAccount, entry: gFirst, to: gDownloadTarget, taskQueue: queue)
        for _ in 0..<80 {
            if !dlTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect((try? String(contentsOf: gDownloadTarget, encoding: .utf8)) == "google-bytes")

        let localUploadFile = dir.appendingPathComponent("local.txt")
        try Data("0123456789".utf8).write(to: localUploadFile)
        let ulTask = service.uploadWithTaskQueue(account: gAccount, localURL: localUploadFile, parentFolderID: "root", taskQueue: queue)
        for _ in 0..<80 {
            if !ulTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if case .finished = ulTask.state {
        } else {
            Issue.record("Google uploadWithTaskQueue did not finish: \(ulTask.stateText)")
        }

        service.signOutAccount(gAccount)
        #expect(!service.hasCredentialsOrToken(for: gAccount))

        // --- 123云盘 E2E ---
        let pAccount = CloudDriveAccount(
            provider: .cloud123,
            displayName: "E2E 123云盘",
            customBaseURL: "https://pan123.e2e.test"
        )
        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/api/v1/access_token":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["accessToken": "p-tok", "expiredAt": "2030-01-01T00:00:00Z"]]
                )
            case "/api/v2/file/list":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "lastFileId": -1,
                            "fileList": [
                                ["fileId": 701, "filename": "PanDoc.txt", "type": 0, "size": 9, "trashed": 0]
                            ],
                        ],
                    ]
                )
            case "/upload/v1/file/mkdir":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["dirID": 702]]
                )
            case "/api/v1/file/download_info":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["downloadUrl": "https://cdn.123pan.com/701"]]
                )
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["fileID": 703, "reuse": true]]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, object: ["code": 0, "message": "ok"])
            }
        }
        transport.downloadHandler = { _, destination, onProgress in
            let data = Data("pan-bytes".utf8)
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: destination)
            onProgress(1.0, Int64(data.count), Int64(data.count))
            return .success(())
        }

        let authRes = await service.authenticatePan123(account: pAccount, clientID: "pid", clientSecret: "psec")
        if case .failure(let err) = authRes {
            Issue.record("authenticatePan123 failed: \(err.message)")
        }
        #expect(service.hasCredentialsOrToken(for: pAccount))

        let pList = await service.listDirectory(account: pAccount)
        guard case .success(let pEntries) = pList, let pFirst = pEntries.first else {
            Issue.record("Pan123 listDirectory failed")
            return
        }
        #expect(pFirst.remoteID == "701")

        if case .success(let pCacheURL) = await service.materializeToCache(account: pAccount, entry: pFirst) {
            #expect(FileManager.default.fileExists(atPath: pCacheURL.path))
            #expect(service.isMaterialized(account: pAccount, entry: pFirst))
        } else {
            Issue.record("Pan123 materializeToCache failed")
        }
        _ = service.evictFromCache(accountID: pAccount.id, remoteID: "701")
        #expect(!service.isMaterialized(account: pAccount, entry: pFirst))

        let pDlDest = dir.appendingPathComponent("pan_dl.txt")
        let pDlTask = service.downloadWithTaskQueue(account: pAccount, entry: pFirst, to: pDlDest, taskQueue: queue)
        for _ in 0..<80 {
            if !pDlTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect((try? String(contentsOf: pDlDest, encoding: .utf8)) == "pan-bytes")

        let pUlTask = service.uploadWithTaskQueue(account: pAccount, localURL: localUploadFile, parentFolderID: "0", taskQueue: queue)
        for _ in 0..<80 {
            if !pUlTask.state.isActive { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if case .finished = pUlTask.state {
        } else {
            Issue.record("Pan123 uploadWithTaskQueue did not finish: \(pUlTask.stateText)")
        }

        if case .failure(let err) = await service.rename(account: pAccount, fileID: "701", newName: "PanDoc2.txt") {
            Issue.record("Pan123 rename failed: \(err.message)")
        }
        if case .failure(let err) = await service.trash(account: pAccount, fileID: "701") {
            Issue.record("Pan123 trash failed: \(err.message)")
        }
        service.signOutAccount(pAccount)
        #expect(!service.hasCredentialsOrToken(for: pAccount))
    }

    @MainActor
    @Test("FileContextMenu builds cloud actions and local FileProvider materialize/evict actions")
    func fileContextMenuCloudAndFileProviderActions() {
        let accountID = UUID()
        let cloudDir = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root")
        let cloudOnlyEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f1"),
            name: "Deck.pptx",
            isDirectory: false,
            fileSize: 1024,
            isRemote: true,
            remoteID: "f1",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        let materializedCloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f2"),
            name: "Cached.pdf",
            isDirectory: false,
            fileSize: 2048,
            isRemote: true,
            remoteID: "f2",
            cloudSyncState: .materialized,
            sizeOnDisk: 4096
        )

        let ctxMenu = FileContextMenu()
        var firedTags: [String] = []
        ctxMenu.onAction = { action in
            firedTags.append(contextActionTag(action))
        }

        // 1. Cloud directory with .cloudOnly item
        let cloudOnlyMenu = ctxMenu.buildMenu(
            for: [cloudOnlyEntry],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDirectory: true
        )
        let cloudTrashIdx = cloudOnlyMenu.items.firstIndex { $0.title == GotooL10n.text("contextMenu.cloudTrash", defaultValue: "Move to Cloud Trash") }
        let cloudDeleteIdx = cloudOnlyMenu.items.firstIndex {
            $0.title == GotooL10n.text("contextMenu.deletePermanentlyEllipsis", defaultValue: "Delete Permanently…")
        }
        #expect(cloudTrashIdx != nil && cloudDeleteIdx == cloudTrashIdx.map { $0 + 1 })
        if let cloudDeleteIdx {
            let cloudDeleteItem = cloudOnlyMenu.items[cloudDeleteIdx]
            #expect(cloudDeleteItem.isAlternate == true)
            #expect(cloudDeleteItem.keyEquivalentModifierMask.contains(.option))
        }
        #expect(cloudOnlyMenu.items.first?.isSeparatorItem != true)
        #expect(cloudOnlyMenu.items.last?.isSeparatorItem != true)

        for item in cloudOnlyMenu.items where !item.isSeparatorItem && !item.hasSubmenu && item.isEnabled && (item.target as AnyObject?) === ctxMenu {
            if let action = item.action {
                _ = ctxMenu.perform(action, with: item)
            }
        }
        #expect(firedTags.contains("cloudDownloadNow"))
        #expect(!firedTags.contains("cloudRemoveDownload"))
        #expect(firedTags.contains("cloudRename"))
        #expect(firedTags.contains("cloudTrash"))
        #expect(firedTags.contains("cloudDelete"))
        #expect(firedTags.contains("cloudUpload"))
        #expect(firedTags.contains("cloudNewFolder"))

        // 2. Cloud directory with .materialized item
        firedTags.removeAll()
        let materializedCloudMenu = ctxMenu.buildMenu(
            for: [materializedCloudEntry],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDirectory: true
        )
        for item in materializedCloudMenu.items where !item.isSeparatorItem && !item.hasSubmenu && item.isEnabled && (item.target as AnyObject?) === ctxMenu {
            if let action = item.action {
                _ = ctxMenu.perform(action, with: item)
            }
        }
        #expect(firedTags.contains("cloudRemoveDownload"))
        #expect(!firedTags.contains("cloudDownloadNow"))

        // 3. Local FileProvider (.cloudOnly and .materialized)
        let fpDir = URL(fileURLWithPath: "/tmp/CloudStorageMock", isDirectory: true)
        let localCloudOnly = FileEntry(
            url: fpDir.appendingPathComponent("iCloudDoc.txt"),
            isDirectory: false,
            fileSize: 512,
            isRemote: false,
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        let localMaterialized = FileEntry(
            url: fpDir.appendingPathComponent("iCloudLocal.txt"),
            isDirectory: false,
            fileSize: 512,
            isRemote: false,
            cloudSyncState: .materialized,
            sizeOnDisk: 4096
        )

        firedTags.removeAll()
        let fpOnlyMenu = ctxMenu.buildMenu(for: [localCloudOnly], directory: fpDir, hasClipboard: false, hasOtherPane: false)
        for item in fpOnlyMenu.items where item.title == GotooL10n.text("contextMenu.cloudDownloadNow", defaultValue: "Download Now") {
            if let target = item.target as AnyObject?, let action = item.action {
                _ = target.perform(action, with: item)
            }
        }
        #expect(firedTags == ["cloudDownloadNow"])

        firedTags.removeAll()
        let fpMatMenu = ctxMenu.buildMenu(for: [localMaterialized], directory: fpDir, hasClipboard: false, hasOtherPane: false)
        for item in fpMatMenu.items where item.title == GotooL10n.text("contextMenu.cloudRemoveDownload", defaultValue: "Remove Download") {
            if let target = item.target as AnyObject?, let action = item.action {
                _ = target.perform(action, with: item)
            }
        }
        #expect(firedTags == ["cloudRemoveDownload"])
    }

    @MainActor
    @Test("FileListView, PreviewPanelView, ToolbarView, and PathBarView support cloud columns, lazy preview, and navigation")
    func viewsCloudColumnsLazyPreviewAndToolbar() {
        let savedSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(savedSettings) }

        let accountID = UUID()
        let smallCloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f-small"),
            name: "Summary.md",
            isDirectory: false,
            fileSize: 2048,
            isRemote: true,
            remoteID: "f-small",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        let largeCloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f-large"),
            name: "Archive.zip",
            isDirectory: false,
            fileSize: 20 * 1024 * 1024,
            isRemote: true,
            remoteID: "f-large",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )

        // 1. FileListView respects visibleListColumns ("availability", "sizeOnDisk") and renders cell values
        AppState.shared.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date", "availability", "sizeOnDisk"]
            s.autoCloseListColumns = false
        }
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 980, height: 360))
        listView.syncColumnsFromSettings()
        listView.setEntries([smallCloudEntry], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()

        guard let table = findSubviews(ofType: NSTableView.self, in: listView).first else {
            Issue.record("Expected NSTableView inside FileListView")
            return
        }
        let availCol = table.tableColumns.first(where: { $0.identifier.rawValue == "availability" })
        let sizeDiskCol = table.tableColumns.first(where: { $0.identifier.rawValue == "sizeOnDisk" })
        #expect(availCol != nil && availCol?.isHidden == false)
        #expect(sizeDiskCol != nil && sizeDiskCol?.isHidden == false)

        if let availCol, let cell = listView.tableView(table, viewFor: availCol, row: 0) {
            let texts = findSubviews(ofType: NSTextField.self, in: cell).map(\.stringValue)
            #expect(texts.contains("仅云端"))
        } else {
            Issue.record("Expected availability cell view")
        }
        if let sizeDiskCol, let cell = listView.tableView(table, viewFor: sizeDiskCol, row: 0) {
            let texts = findSubviews(ofType: NSTextField.self, in: cell).map(\.stringValue)
            #expect(texts.contains("0 字节"))
        } else {
            Issue.record("Expected sizeOnDisk cell view")
        }

        AppState.shared.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
        }
        listView.syncColumnsFromSettings()
        #expect(availCol?.isHidden == true)
        #expect(sizeDiskCol?.isHidden == true)

        // 2. PreviewPanelView lazy download-to-preview (<= 8 MB shown, > 8 MB hidden, zero auto-download)
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 280, height: 560))
        preview.disableLiveQuickLookView = true
        var downloadForPreviewCalls = 0
        preview.onDownloadForPreview = { _ in downloadForPreviewCalls += 1 }

        preview.setEntries([smallCloudEntry])
        preview.layoutSubtreeIfNeeded()
        #expect(downloadForPreviewCalls == 0)

        let dlPreviewBtn = findSubviews(ofType: NSButton.self, in: preview)
            .first(where: {
                $0.title == GotooL10n.text("preview.download.button.idle", defaultValue: "Download & Preview (≤ 8 MB)")
            })
        #expect(dlPreviewBtn != nil)
        if let dlPreviewBtn {
            #expect(isEffectivelyVisible(dlPreviewBtn, within: preview))
            dlPreviewBtn.performClick(nil)
            #expect(downloadForPreviewCalls == 1)
        }

        preview.setEntries([largeCloudEntry])
        preview.layoutSubtreeIfNeeded()
        #expect(dlPreviewBtn?.isHidden == true)
        let expectedLargeHint = GotooL10n.text(
            "preview.cloud.largeFilePrompt",
            defaultValue: "File is too large to preview — double-click or right-click to download"
        )
        let largeHintVisible = findSubviews(ofType: NSTextField.self, in: preview)
            .contains(where: { $0.stringValue == expectedLargeHint && isEffectivelyVisible($0, within: preview) })
        #expect(largeHintVisible)

        // 3. ToolbarView.sync disables upBtn at cloud root and enables in subfolders; PathBarView populates cloud breadcrumbs
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 960, height: 42))
        let rootPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root"),
            activeCloudAccountID: accountID,
            cloudFolderID: "root",
            cloudBreadcrumbs: [CloudBreadcrumb(id: "root", name: "我的云端硬盘")]
        )
        toolbar.sync(pane: rootPane, tab: nil, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 0)
        #expect(toolbar.isUpButtonEnabled == false)

        let subPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "sub-1"),
            activeCloudAccountID: accountID,
            cloudFolderID: "sub-1",
            cloudBreadcrumbs: [
                CloudBreadcrumb(id: "root", name: "我的云端硬盘"),
                CloudBreadcrumb(id: "sub-1", name: "Reports"),
            ]
        )
        toolbar.sync(pane: subPane, tab: nil, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 0)
        #expect(toolbar.isUpButtonEnabled == true)

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        var selectedCrumb: (UUID, String)?
        pathBar.onSelectCloudFolder = { id, folder in
            selectedCrumb = (id, folder)
        }
        pathBar.setLocation(
            url: subPane.currentURL,
            cloudAccountID: accountID,
            cloudProvider: .googleDrive,
            cloudBreadcrumbs: subPane.cloudBreadcrumbs
        )
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.subviews.first?.subviews.count == 3)  // icon + 2 breadcrumb segments
        #expect(selectedCrumb == nil)

        let paneView = PaneView(paneID: subPane.id)
        paneView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        paneView.configure(
            pane: subPane,
            isActive: true,
            showHeader: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(paneView.header.isHidden == false)
        #expect(paneView.header.currentDisplayPath == "我的云端硬盘 / Reports")

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 720, height: DesignTokens.statusBarHeight + 2))
        statusBar.update(pane: subPane, statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.currentDisplayPath == "我的云端硬盘 / Reports")
    }

    // MARK: - 7. Gate 2 Regression Tests

    @MainActor
    @Test("CloudDriveService.resolvedDownloadFilename sanitizes traversal and special path names")
    func downloadFilenameSanitizationPreventsTraversal() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = CloudDriveService(
            transport: MockCloudTransport(),
            secretStore: InMemoryCloudSecretStore(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache"))
        )
        let gAccount = CloudDriveAccount(provider: .googleDrive, displayName: "G")
        let pAccount = CloudDriveAccount(provider: .cloud123, displayName: "P")

        let maliciousNames = [
            "../../escaped-pwned.txt",
            "sub/dir\\file.txt",
            "..",
            ".",
            "",
            "   ",
        ]

        for rawName in maliciousNames {
            for acc in [gAccount, pAccount] {
                let entry = FileEntry(
                    url: CloudLocationURL.make(provider: acc.provider, accountID: acc.id, remoteID: "id-1"),
                    name: rawName,
                    isDirectory: false,
                    isRemote: true,
                    remoteID: "id-1"
                )
                let safe = service.resolvedDownloadFilename(account: acc, entry: entry)
                #expect(!safe.isEmpty)
                #expect(safe != ".")
                #expect(safe != "..")
                #expect(!safe.contains("/"))
                #expect(!safe.contains("\\"))
                #expect(!safe.contains("\0"))

                let resolved = FileService.uniqueTarget(dir, safe)
                #expect(resolved.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path)
            }
        }

        // Google Workspace export on traversal-like name also remains sanitized
        let docEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: gAccount.id, remoteID: "doc-1"),
            name: "../secret/report",
            isDirectory: false,
            isRemote: true,
            remoteID: "doc-1",
            mimeType: "application/vnd.google-apps.document"
        )
        let safeDoc = service.resolvedDownloadFilename(account: gAccount, entry: docEntry)
        #expect(!safeDoc.contains("/"))
        #expect(safeDoc.hasSuffix(".docx"))
    }

    @Test("Google Drive resumable upload handles partial 308 Range without skipping bytes")
    func googleDriveResumablePartial308RangeNoByteSkip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Partial 308",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-308", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let totalSize = 21_495_808  // 20.5 MiB
        var originalData = Data(count: totalSize)
        originalData.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in stride(from: 0, to: totalSize, by: 4096) {
                ptr[i] = UInt8(((i / 4096) &* 31 + 7) & 0xFF)
            }
        }
        let fileURL = dir.appendingPathComponent("partial308.bin")
        try originalData.write(to: fileURL)

        let sessionURI = "https://drive.mock.test/resumable/partial-308"
        transport.sendHandler = { request, _ in
            let resp = MockCloudTransport.httpResponse(
                url: request.url!,
                statusCode: 200,
                headers: ["Location": sessionURI]
            )
            return (Data(), resp)
        }

        let uploadedBuffer = LockedBox<Data>(Data())
        let seenContentRanges = LockedBox<[String]>([])
        let chunkStep = LockedBox<Int>(0)

        transport.uploadHandler = { request, bodyData, _, _, onProgress in
            let rangeHeader = request.value(forHTTPHeaderField: "Content-Range") ?? ""
            seenContentRanges.withLock { $0.append(rangeHeader) }
            let chunk = bodyData ?? Data()
            onProgress(1.0, Int64(chunk.count), Int64(chunk.count))

            let step = chunkStep.withLock { val -> Int in
                val += 1
                return val
            }

            switch step {
            case 1:
                // Server only commits first 4 MiB (4_194_304 bytes) of the 8 MiB chunk
                uploadedBuffer.withLock { $0.append(chunk.prefix(4_194_304)) }
                let resp = MockCloudTransport.httpResponse(
                    url: request.url!,
                    statusCode: 308,
                    headers: ["Range": "bytes=0-4194303"]
                )
                return .success((Data(), resp))
            case 2:
                uploadedBuffer.withLock { $0.append(chunk) }
                let resp = MockCloudTransport.httpResponse(
                    url: request.url!,
                    statusCode: 308,
                    headers: ["Range": "bytes=0-12582911"]
                )
                return .success((Data(), resp))
            case 3:
                uploadedBuffer.withLock { $0.append(chunk) }
                let resp = MockCloudTransport.httpResponse(url: request.url!, statusCode: 308)
                return .success((Data(), resp))
            default:
                uploadedBuffer.withLock { $0.append(chunk) }
                return MockCloudTransport.jsonResult(
                    url: request.url!,
                    statusCode: 200,
                    object: [
                        "id": "up-partial-ok",
                        "name": "partial308.bin",
                        "mimeType": "application/octet-stream",
                        "size": "\(totalSize)",
                    ]
                )
            }
        }

        let res = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "root")
        guard case .success(let entry) = res else {
            Issue.record("Resumable upload with partial 308 failed")
            return
        }
        #expect(entry.remoteID == "up-partial-ok")
        #expect(
            seenContentRanges.current == [
                "bytes 0-8388607/21495808",
                "bytes 4194304-12582911/21495808",
                "bytes 12582912-20971519/21495808",
                "bytes 20971520-21495807/21495808",
            ])
        #expect(uploadedBuffer.current.count == totalSize)
        #expect(uploadedBuffer.current == originalData)
    }

    @Test("Google Drive performAuthorizedUpload refreshes on 401 even when maxAttempts is 1")
    func googleDriveUpload401RefreshWithMaxAttempts1() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
            tokenEndpoint: "https://token.mock.test/token"
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive MaxAttempts1",
            customClientID: "cid-up-401",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(
                accessToken: "stale-up-tok",
                refreshToken: "ref-up-401",
                expiresAt: Date().addingTimeInterval(3600)
            ),
            accountID: account.id
        )

        let smallFile = dir.appendingPathComponent("retry401.txt")
        try Data("hello-401".utf8).write(to: smallFile)

        transport.sendHandler = { request, _ in
            #expect(request.url?.path == "/token")
            return try MockCloudTransport.jsonResponse(
                url: request.url!,
                object: [
                    "access_token": "fresh-up-tok",
                    "expires_in": 3600,
                    "token_type": "Bearer",
                ]
            )
        }

        let uploadAttempts = LockedBox<Int>(0)
        transport.uploadHandler = { request, _, _, _, onProgress in
            let count = uploadAttempts.withLock { v -> Int in
                v += 1; return v
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if count == 1 {
                #expect(auth == "Bearer stale-up-tok")
                return MockCloudTransport.jsonResult(
                    url: request.url!,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Invalid Credentials"]]
                )
            }
            #expect(auth == "Bearer fresh-up-tok")
            onProgress(1.0, 9, 9)
            return MockCloudTransport.jsonResult(
                url: request.url!,
                statusCode: 200,
                object: ["id": "up-after-401", "name": "retry401.txt", "mimeType": "text/plain", "size": "9"]
            )
        }

        let res = await client.uploadFile(account: account, localURL: smallFile, parentFolderID: "root")
        guard case .success(let entry) = res else {
            Issue.record("Expected 401 refresh upload with maxAttempts=1 to succeed")
            return
        }
        #expect(entry.remoteID == "up-after-401")
        #expect(uploadAttempts.current == 2)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "fresh-up-tok")
    }

    @Test("Google Drive listDirectory breaks early on stuck or cyclic nextPageToken")
    func googleDriveListDirectoryStuckPageTokenBreaksEarly() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Stuck Cursor",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "tok-stuck", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let filesFetchCount = LockedBox<Int>(0)
        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/drive/v3/drives" {
                return try MockCloudTransport.jsonResponse(url: url, object: ["drives": []])
            }
            if url.path == "/drive/v3/files" {
                filesFetchCount.withLock { $0 += 1 }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "nextPageToken": "stuck-cursor",
                        "files": [
                            ["id": "only-1", "name": "Single.txt", "mimeType": "text/plain", "size": "42"]
                        ],
                    ]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        let entries = try await client.listDirectory(account: account, folderID: "root")
        #expect(filesFetchCount.current == 2)
        #expect(entries.first?.remoteID == "only-1")

        // Also test 2-token cycle: A -> B -> A stops after 2 fetches
        filesFetchCount.withLock { $0 = 0 }
        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/drive/v3/drives" {
                return try MockCloudTransport.jsonResponse(url: url, object: ["drives": []])
            }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let tokenParam = comps?.queryItems?.first(where: { $0.name == "pageToken" })?.value
            let n = filesFetchCount.withLock { v -> Int in
                v += 1; return v
            }
            let nextTok = (tokenParam == nil) ? "tok-a" : ((tokenParam == "tok-a") ? "tok-b" : "tok-a")
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "nextPageToken": nextTok,
                    "files": [
                        ["id": "item-\(n)", "name": "Item\(n).txt", "mimeType": "text/plain"]
                    ],
                ]
            )
        }

        let cyclicEntries = try await client.listDirectory(account: account, folderID: "root")
        #expect(filesFetchCount.current == 3)  // initial(nil)->tok-a, tok-a->tok-b, tok-b->tok-a (seen!)
        #expect(cyclicEntries.count == 3)
    }

    @MainActor
    @Test("PaneView.applyTheme refreshes live locationIndicationMode and border/glow appearance")
    func paneViewApplyThemeRefreshesLocationIndicationMode() {
        let savedSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(savedSettings) }

        AppState.shared.updateSettings { $0.locationIndicationMode = .outline }
        let paneView = PaneView(paneID: UUID())
        paneView.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        paneView.updateLocationAppearance(colorHex: "#3B82F6", mode: .outline, isExternalOrRemote: true)
        #expect(paneView.locationIndicationMode == .outline)
        #expect(paneView.layer?.borderWidth == 1.5)
        #expect(paneView.layer?.shadowOpacity == 0)

        AppState.shared.updateSettings { $0.locationIndicationMode = .off }
        paneView.applyTheme(isMultiPane: true)
        #expect(paneView.locationIndicationMode == .off)
        #expect(paneView.layer?.borderWidth == 0)

        AppState.shared.updateSettings { $0.locationIndicationMode = .softGlow }
        paneView.applyTheme(isMultiPane: true)
        #expect(paneView.locationIndicationMode == .softGlow)
        #expect(paneView.layer?.borderWidth == 1.5)
        #expect((paneView.layer?.shadowOpacity ?? 0) > 0)
    }

    // MARK: - 8. Cloud URL Validation & Redirect Guard Tests

    @Test("CloudURLValidator accepts valid HTTPS endpoints and rejects non-HTTPS, loopback, link-local, and private IP targets")
    func cloudURLValidatorRulesAndOptIn() throws {
        // Valid HTTPS URLs (including existing mock/e2e test domains)
        let validURLs = [
            "https://drive.mock.test",
            "https://pan123.mock.test",
            "https://cdn.e2e.test/701",
            "https://www.googleapis.com/drive/v3/files",
            "https://open-api.123pan.com/api/v1/user/info",
        ]
        for raw in validURLs {
            let url = try #require(URL(string: raw))
            let validated = try CloudURLValidator.validate(url)
            #expect(validated == url)
        }

        // Rejected schemes, empty host, loopback, link-local, and private IPs
        let rejectedURLs = [
            "http://drive.mock.test/api",
            "http://127.0.0.1:19999/upload",
            "file:///etc/passwd",
            "ftp://example.com/file",
            "https:///missing-host",
            "https://localhost/api",
            "https://sub.localhost/api",
            "https://127.0.0.1:8443/api",
            "https://[::1]/api",
            "https://[::ffff:127.0.0.1]/api",
            "https://169.254.169.254/latest/meta-data",
            "https://10.0.0.1/internal",
            "https://172.16.0.1/internal",
            "https://192.168.1.1/internal",
            "https://[fe80::1]/internal",
            "https://[fc00::1]/internal",
        ]
        for raw in rejectedURLs {
            let url = try #require(URL(string: raw))
            do {
                _ = try CloudURLValidator.validate(url)
                Issue.record("Expected CloudURLValidator to reject \(raw)")
            } catch is FileOpError {
                // Expected
            }
        }

        // Explicit loopback opt-in for unit tests allows HTTPS loopback, still rejects HTTP and link-local
        let httpsLoopback = try #require(URL(string: "https://127.0.0.1:8443/mock"))
        #expect(try CloudURLValidator.validate(httpsLoopback, allowLoopbackForTesting: true) == httpsLoopback)

        let httpLoopback = try #require(URL(string: "http://127.0.0.1:8443/mock"))
        do {
            _ = try CloudURLValidator.validate(httpLoopback, allowLoopbackForTesting: true)
            Issue.record("Expected HTTP loopback to be rejected even with allowLoopbackForTesting")
        } catch is FileOpError {
            // Expected
        }

        let linkLocal = try #require(URL(string: "https://169.254.169.254/latest/meta-data"))
        do {
            _ = try CloudURLValidator.validate(linkLocal, allowLoopbackForTesting: true)
            Issue.record("Expected link-local IP to be rejected even with allowLoopbackForTesting")
        } catch is FileOpError {
            // Expected
        }

        // Host and domain suffix boundary matching
        #expect(CloudURLValidator.hostMatches("www.googleapis.com", allowedDomainSuffixes: [".googleapis.com"]))
        #expect(CloudURLValidator.hostMatches("googleapis.com", allowedDomainSuffixes: [".googleapis.com"]))
        #expect(!CloudURLValidator.hostMatches("evilgoogleapis.com", allowedDomainSuffixes: [".googleapis.com"]))
        #expect(!CloudURLValidator.hostMatches("googleapis.com.evil.com", allowedDomainSuffixes: [".googleapis.com"]))
    }

    @Test("Pan123Client and GoogleDriveClient reject non-HTTPS and loopback customBaseURL without transport requests")
    func clientsRejectInvalidCustomBaseURL() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let panClient = Pan123Client(transport: transport, secretStore: secrets, retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0))
        let googleClient = GoogleDriveClient(transport: transport, secretStore: secrets, retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0))

        for badBase in ["http://127.0.0.1:19999", "http://pan123.mock.test", "file:///etc/passwd", "https://localhost:8443"] {
            let panAccount = CloudDriveAccount(provider: .cloud123, displayName: "Bad Pan", customBaseURL: badBase)
            panClient.saveToken(CloudOAuthToken(accessToken: "secret-pan-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: panAccount.id)
            do {
                _ = try await panClient.fetchQuota(account: panAccount)
                Issue.record("Expected Pan123Client to reject customBaseURL \(badBase)")
            } catch let err as FileOpError {
                #expect(!err.message.isEmpty)
                #expect(!err.message.contains("secret-pan-tok"))
            }

            let gAccount = CloudDriveAccount(provider: .googleDrive, displayName: "Bad Google", customClientID: "cid", customBaseURL: badBase)
            googleClient.saveToken(CloudOAuthToken(accessToken: "secret-g-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: gAccount.id)
            do {
                _ = try await googleClient.fetchQuota(account: gAccount)
                Issue.record("Expected GoogleDriveClient to reject customBaseURL \(badBase)")
            } catch let err as FileOpError {
                #expect(!err.message.isEmpty)
                #expect(!err.message.contains("secret-g-tok"))
            }
        }
        #expect(transport.recordedRequests.isEmpty)
    }

    @Test("Pan123Client.uploadFile rejects http://127.0.0.1 and untrusted server hosts without sending upload requests")
    func pan123UploadRejectsUntrustedSliceServerHosts() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("payload.bin")
        try Data("pan123-slice-test-body".utf8).write(to: fileURL)

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "pan-secret-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let maliciousServers = [
            "http://127.0.0.1:19999",
            "https://127.0.0.1:19999",
            "https://evil.attacker.example",
            "https://123pan.com.evil.example",
        ]
        for badServer in maliciousServers {
            transport.sendHandler = { request, _ in
                try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-bad",
                            "sliceSize": 1024,
                            "servers": [badServer],
                        ],
                    ]
                )
            }
            let res = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
            switch res {
            case .success:
                Issue.record("Expected Pan123Client.uploadFile to reject server \(badServer)")
            case .failure(let err):
                #expect(!err.message.isEmpty)
                #expect(!err.message.contains("pan-secret-tok"))
            }
        }
        #expect(transport.recordedRequests.filter { $0.kind == .upload }.isEmpty)

        // Allowlisted Pan123 upload domain suffixes and configured base host succeed
        let allowedServers = [
            "https://pan123.mock.test",
            "https://upload.123pan.com",
            "https://upload.123pan.cn",
            "https://node.123684.com",
            "https://node.123952.com",
        ]
        for goodServer in allowedServers {
            transport.sendHandler = { request, _ in
                let url = request.url!
                if url.path == "/upload/v2/file/create" {
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "code": 0,
                            "message": "ok",
                            "data": [
                                "reuse": false,
                                "preuploadID": "pre-good",
                                "sliceSize": 1024,
                                "servers": [goodServer],
                            ],
                        ]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["completed": true, "fileID": 777]]
                )
            }
            transport.uploadHandler = { request, _, _, _, onProgress in
                onProgress(1.0, 22, 22)
                return MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
            }
            let res = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
            if case .failure(let err) = res {
                Issue.record("Expected Pan123Client.uploadFile to accept \(goodServer), got error: \(err.message)")
            }
        }
    }

    @Test("Pan123Client.downloadFile rejects file://, http://, loopback, and link-local downloadUrl without calling transport.download")
    func pan123DownloadRejectsUnsafeURLs() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "pan-dl-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let unsafeURLs = [
            "file:///etc/passwd",
            "http://cdn.presigned.test/file",
            "http://127.0.0.1:8080/secret",
            "https://127.0.0.1/secret",
            "https://localhost/secret",
            "https://169.254.169.254/latest/meta-data",
        ]
        for badURL in unsafeURLs {
            transport.sendHandler = { request, _ in
                try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["downloadUrl": badURL],
                    ]
                )
            }
            let res = await client.downloadFile(
                account: account,
                fileID: "123",
                filename: "out.txt",
                to: dir.appendingPathComponent("out.txt")
            )
            switch res {
            case .success:
                Issue.record("Expected Pan123Client.downloadFile to reject \(badURL)")
            case .failure(let err):
                #expect(!err.message.isEmpty)
            }
        }
        #expect(transport.recordedRequests.filter { $0.kind == .download }.isEmpty)
    }

    @Test("GoogleDriveClient.uploadResumable rejects http://, loopback, and cross-host Location without leaking Authorization")
    func googleDriveResumableUploadRejectsUnsafeLocation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let totalSize = Int(GoogleDriveClient.resumableThresholdBytes) + 1024
        let bigFile = dir.appendingPathComponent("resumable-guard.bin")
        try Data(repeating: 0x42, count: totalSize).write(to: bigFile)

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "My Drive",
            customClientID: "cid",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "gdrive-secret-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let unsafeLocations = [
            "http://drive.mock.test/resumable/sess-http",
            "http://127.0.0.1:19999/resumable/sess-loopback",
            "https://127.0.0.1:19999/resumable/sess-loopback-tls",
            "https://evil.attacker.example/resumable/sess-evil",
            "https://googleapis.com.evil.example/resumable/sess-spoof",
        ]
        for badLocation in unsafeLocations {
            transport.sendHandler = { request, _ in
                let resp = MockCloudTransport.httpResponse(
                    url: request.url!,
                    statusCode: 200,
                    headers: ["Location": badLocation]
                )
                return (Data(), resp)
            }
            let res = await client.uploadFile(account: account, localURL: bigFile, parentFolderID: "root")
            switch res {
            case .success:
                Issue.record("Expected GoogleDriveClient.uploadResumable to reject Location \(badLocation)")
            case .failure(let err):
                #expect(!err.message.isEmpty)
                #expect(!err.message.contains("gdrive-secret-tok"))
            }
        }
        #expect(transport.recordedRequests.filter { $0.kind == .upload }.isEmpty)

        // Official .googleapis.com Location host is accepted
        transport.sendHandler = { request, _ in
            let resp = MockCloudTransport.httpResponse(
                url: request.url!,
                statusCode: 200,
                headers: ["Location": "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=ok"]
            )
            return (Data(), resp)
        }
        transport.uploadHandler = { request, _, _, _, onProgress in
            onProgress(1.0, Int64(totalSize), Int64(totalSize))
            return MockCloudTransport.jsonResult(
                url: request.url!,
                statusCode: 200,
                object: ["id": "up-ok", "name": "resumable-guard.bin", "mimeType": "application/octet-stream", "size": "\(totalSize)"]
            )
        }
        let okRes = await client.uploadFile(account: account, localURL: bigFile, parentFolderID: "root")
        if case .failure(let err) = okRes {
            Issue.record("Expected .googleapis.com Location to succeed, got: \(err.message)")
        }
    }

    @Test("CloudUploadTransferDelegate and CloudDownloadTransferDelegate block non-HTTPS redirects and strip Authorization cross-origin")
    func transferDelegatesGuardRedirectsAndStripCrossOriginAuth() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let publicDNS: CloudURLValidator.DNSResolver = { _ in ["93.184.216.34"] }
        let originURL = try #require(URL(string: "https://drive.mock.test/api/v1/resource"))
        var originalReq = URLRequest(url: originURL)
        originalReq.setValue("Bearer super-secret-token", forHTTPHeaderField: "Authorization")
        let dummyTask = session.dataTask(with: originalReq)

        func evaluateUploadRedirect(
            delegate: CloudUploadTransferDelegate,
            statusCode: Int = 302,
            to targetString: String
        ) async throws -> URLRequest? {
            let targetURL = try #require(URL(string: targetString))
            var nextReq = URLRequest(url: targetURL)
            nextReq.setValue("Bearer super-secret-token", forHTTPHeaderField: "Authorization")
            let resp = MockCloudTransport.httpResponse(url: originURL, statusCode: statusCode, headers: ["Location": targetString])
            return await withCheckedContinuation { continuation in
                delegate.urlSession(session, task: dummyTask, willPerformHTTPRedirection: resp, newRequest: nextReq) { req in
                    continuation.resume(returning: req)
                }
            }
        }

        func evaluateDownloadRedirect(
            delegate: CloudDownloadTransferDelegate,
            statusCode: Int = 302,
            to targetString: String
        ) async throws -> URLRequest? {
            let targetURL = try #require(URL(string: targetString))
            var nextReq = URLRequest(url: targetURL)
            nextReq.setValue("Bearer super-secret-token", forHTTPHeaderField: "Authorization")
            let resp = MockCloudTransport.httpResponse(url: originURL, statusCode: statusCode, headers: ["Location": targetString])
            return await withCheckedContinuation { continuation in
                delegate.urlSession(session, task: dummyTask, willPerformHTTPRedirection: resp, newRequest: nextReq) { req in
                    continuation.resume(returning: req)
                }
            }
        }

        let uploadDelegate = CloudUploadTransferDelegate(dnsResolver: publicDNS, onProgress: { _, _, _ in }, completion: { _ in })

        // 308 Resume Incomplete stays suppressed
        #expect(try await evaluateUploadRedirect(delegate: uploadDelegate, statusCode: 308, to: "https://drive.mock.test/next") == nil)

        // Same-origin HTTPS redirect preserves Authorization
        let uploadSameOrigin = try await evaluateUploadRedirect(delegate: uploadDelegate, to: "https://drive.mock.test/api/v2/resource")
        #expect(uploadSameOrigin?.url?.absoluteString == "https://drive.mock.test/api/v2/resource")
        #expect(uploadSameOrigin?.value(forHTTPHeaderField: "Authorization") == "Bearer super-secret-token")

        // Cross-origin HTTPS redirect strips Authorization
        let uploadCrossOrigin = try await evaluateUploadRedirect(delegate: uploadDelegate, to: "https://cdn.other.test/upload/target")
        #expect(uploadCrossOrigin?.url?.absoluteString == "https://cdn.other.test/upload/target")
        #expect(uploadCrossOrigin?.value(forHTTPHeaderField: "Authorization") == nil)

        // Non-HTTPS, file://, and loopback redirects are rejected
        #expect(try await evaluateUploadRedirect(delegate: uploadDelegate, to: "http://drive.mock.test/api/v2/resource") == nil)
        #expect(try await evaluateUploadRedirect(delegate: uploadDelegate, to: "file:///etc/passwd") == nil)
        #expect(try await evaluateUploadRedirect(delegate: uploadDelegate, to: "https://127.0.0.1:8443/steal") == nil)

        // Host-restricted upload delegate blocks disallowed host
        let restrictedUploadDelegate = CloudUploadTransferDelegate(
            allowedRedirectHosts: ["drive.mock.test"],
            dnsResolver: publicDNS,
            onProgress: { _, _, _ in },
            completion: { _ in }
        )
        #expect(try await evaluateUploadRedirect(delegate: restrictedUploadDelegate, to: "https://evil.other.test/steal") == nil)

        // Download delegate checks
        let downloadDest = FileManager.default.temporaryDirectory.appendingPathComponent("redirect-guard-dl-\(UUID().uuidString)")
        let downloadDelegate = CloudDownloadTransferDelegate(
            destinationURL: downloadDest,
            dnsResolver: publicDNS,
            onProgress: { _, _, _ in },
            completion: { _ in }
        )

        let downloadSameOrigin = try await evaluateDownloadRedirect(delegate: downloadDelegate, to: "https://drive.mock.test/download/v2")
        #expect(downloadSameOrigin?.value(forHTTPHeaderField: "Authorization") == "Bearer super-secret-token")

        let downloadCrossOrigin = try await evaluateDownloadRedirect(delegate: downloadDelegate, to: "https://cdn.other.test/download/v2")
        #expect(downloadCrossOrigin?.url?.absoluteString == "https://cdn.other.test/download/v2")
        #expect(downloadCrossOrigin?.value(forHTTPHeaderField: "Authorization") == nil)

        #expect(try await evaluateDownloadRedirect(delegate: downloadDelegate, to: "http://cdn.other.test/download/v2") == nil)
        #expect(try await evaluateDownloadRedirect(delegate: downloadDelegate, to: "file:///etc/passwd") == nil)
        #expect(try await evaluateDownloadRedirect(delegate: downloadDelegate, to: "https://127.0.0.1/download") == nil)

        let restrictedDownloadDelegate = CloudDownloadTransferDelegate(
            destinationURL: downloadDest,
            allowedRedirectHosts: ["drive.mock.test"],
            dnsResolver: publicDNS,
            onProgress: { _, _, _ in },
            completion: { _ in }
        )
        #expect(try await evaluateDownloadRedirect(delegate: restrictedDownloadDelegate, to: "https://evil.other.test/download") == nil)
    }

    @Test("CloudURLValidator.validateWithDNS rejects loopback, private, link-local, CGNAT, multicast, empty, and mixed DNS records")
    func cloudURLValidatorDNSValidation() async throws {
        let targetURL = try #require(URL(string: "https://cdn.123pan.com/download/object"))

        let rejectedRecords: [[String]] = [
            ["127.0.0.1"],
            ["169.254.169.254"],
            ["10.0.0.1"],
            ["172.16.0.1"],
            ["192.168.1.1"],
            ["100.64.0.1"],
            ["224.0.0.1"],
            ["0.0.0.0"],
            ["::1"],
            ["fe80::1"],
            ["fc00::1"],
            ["::ffff:127.0.0.1"],
            ["::ffff:10.0.0.1"],
            [],
            ["93.184.216.34", "10.0.0.1"],
            ["93.184.216.34", "127.0.0.1"],
            ["93.184.216.34", "fe80::1"],
            ["2001:4860:4860::8888", "::1"],
        ]

        for records in rejectedRecords {
            do {
                _ = try await CloudURLValidator.validateWithDNS(
                    targetURL,
                    dnsResolver: { _ in records }
                )
                Issue.record("Expected CloudURLValidator.validateWithDNS to reject DNS records \(records)")
            } catch is FileOpError {
                // Expected
            }
        }

        // Public IPv4 + IPv6 records succeed
        let validated = try await CloudURLValidator.validateWithDNS(
            targetURL,
            dnsResolver: { _ in ["93.184.216.34", "2001:4860:4860::8888"] }
        )
        #expect(validated == targetURL)

        // allowLoopbackForTesting allows loopback DNS responses, still rejects link-local and private IPs
        let loopbackURL = try #require(URL(string: "https://localhost:8443/mock"))
        #expect(
            try await CloudURLValidator.validateWithDNS(
                loopbackURL,
                allowLoopbackForTesting: true,
                dnsResolver: { _ in ["127.0.0.1", "::1"] }
            ) == loopbackURL
        )
        for forbiddenWhenLoopbackEnabled in [["169.254.169.254"], ["10.0.0.1"], ["fe80::1"]] {
            do {
                _ = try await CloudURLValidator.validateWithDNS(
                    targetURL,
                    allowLoopbackForTesting: true,
                    dnsResolver: { _ in forbiddenWhenLoopbackEnabled }
                )
                Issue.record("Expected non-loopback private/link-local DNS \(forbiddenWhenLoopbackEnabled) to be rejected even with allowLoopbackForTesting")
            } catch is FileOpError {
                // Expected
            }
        }
    }

    @Test("Pan123Client.downloadFile enforces base host and download domain suffix allowlist and passes allowlists to transport.download")
    func pan123DownloadEnforcesExplicitDomainAllowlist() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123测试盘",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(CloudOAuthToken(accessToken: "pan-dl-allowlist-tok", expiresAt: Date().addingTimeInterval(3600)), accountID: account.id)

        let disallowedURLs = [
            "https://evil.attacker.example/file.bin",
            "https://123pan.com.evil.example/file.bin",
            "https://cdn.presigned.test/file.bin",
            "https://not123pan.com/file.bin",
        ]
        for badURL in disallowedURLs {
            transport.sendHandler = { request, _ in
                try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: ["code": 0, "message": "ok", "data": ["downloadUrl": badURL]]
                )
            }
            let res = await client.downloadFile(
                account: account,
                fileID: "900",
                filename: "out.bin",
                to: dir.appendingPathComponent("rejected.bin")
            )
            switch res {
            case .success:
                Issue.record("Expected Pan123Client.downloadFile to reject disallowed host \(badURL)")
            case .failure(let err):
                #expect(!err.message.isEmpty)
            }
        }
        #expect(transport.recordedRequests.filter { $0.kind == .download }.isEmpty)

        let allowedURLs = [
            "https://pan123.mock.test/direct/file.bin",
            "https://cdn.123pan.com/direct/file.bin",
            "https://cdn.123pan.cn/direct/file.bin",
            "https://dl.123684.com/direct/file.bin",
            "https://dl.123952.com/direct/file.bin",
            "https://dl.123865.com/direct/file.bin",
            "https://dl.123912.com/direct/file.bin",
        ]
        transport.downloadHandler = { _, destination, onProgress in
            let data = Data("ok".utf8)
            try? data.write(to: destination)
            onProgress(1.0, Int64(data.count), Int64(data.count))
            return .success(())
        }
        for goodURL in allowedURLs {
            transport.sendHandler = { request, _ in
                try MockCloudTransport.jsonResponse(
                    url: request.url!,
                    object: ["code": 0, "message": "ok", "data": ["downloadUrl": goodURL]]
                )
            }
            let res = await client.downloadFile(
                account: account,
                fileID: "901",
                filename: "ok.bin",
                to: dir.appendingPathComponent("ok.bin")
            )
            if case .failure(let err) = res {
                Issue.record("Expected Pan123Client.downloadFile to accept \(goodURL), got: \(err.message)")
            }
        }
        let downloadRecords = transport.recordedRequests.filter { $0.kind == .download }
        #expect(downloadRecords.count == allowedURLs.count)
        for record in downloadRecords {
            #expect(record.allowedHosts == ["pan123.mock.test"])
            #expect(record.allowedDomainSuffixes == Pan123Client.allowedDownloadDomainSuffixes)
        }
    }

    @Test("Transfer delegates and URLSessionCloudTransport cancel redirects resolving to non-public IPs and enforce pre-flight DNS and allowlists")
    func transferDelegatesAndTransportEnforceDNSValidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let stubDNS: CloudURLValidator.DNSResolver = { host in
            switch host {
            case "loopback.123pan.com":
                return ["127.0.0.1"]
            case "metadata.123pan.com":
                return ["169.254.169.254"]
            case "private.123pan.com":
                return ["10.0.0.1"]
            case "linklocal.123pan.com":
                return ["fe80::1"]
            case "mixed.123pan.com":
                return ["93.184.216.34", "10.0.0.1"]
            case "empty.123pan.com":
                return []
            default:
                return ["93.184.216.34"]
            }
        }

        let originURL = try #require(URL(string: "https://open-api.123pan.com/api/v1/file/download_info"))
        var originalReq = URLRequest(url: originURL)
        originalReq.setValue("Bearer secret-tok", forHTTPHeaderField: "Authorization")
        let dummyTask = session.dataTask(with: originalReq)

        let downloadDelegate = CloudDownloadTransferDelegate(
            destinationURL: dir.appendingPathComponent("dns-dl.bin"),
            allowedRedirectHosts: ["open-api.123pan.com"],
            allowedRedirectDomainSuffixes: Pan123Client.allowedDownloadDomainSuffixes,
            dnsResolver: stubDNS,
            onProgress: { _, _, _ in },
            completion: { _ in }
        )
        let uploadDelegate = CloudUploadTransferDelegate(
            allowedRedirectHosts: ["open-api.123pan.com"],
            allowedRedirectDomainSuffixes: Pan123Client.allowedUploadDomainSuffixes,
            dnsResolver: stubDNS,
            onProgress: { _, _, _ in },
            completion: { _ in }
        )

        let blockedTargets = [
            "https://loopback.123pan.com/file",
            "https://metadata.123pan.com/file",
            "https://private.123pan.com/file",
            "https://linklocal.123pan.com/file",
            "https://mixed.123pan.com/file",
            "https://empty.123pan.com/file",
            "https://evil.other.example/file",
        ]
        for target in blockedTargets {
            let targetURL = try #require(URL(string: target))
            let nextReq = URLRequest(url: targetURL)
            let resp = MockCloudTransport.httpResponse(url: originURL, statusCode: 302, headers: ["Location": target])

            let dlRedirect: URLRequest? = await withCheckedContinuation { continuation in
                downloadDelegate.urlSession(session, task: dummyTask, willPerformHTTPRedirection: resp, newRequest: nextReq) { req in
                    continuation.resume(returning: req)
                }
            }
            #expect(dlRedirect == nil)

            let ulRedirect: URLRequest? = await withCheckedContinuation { continuation in
                uploadDelegate.urlSession(session, task: dummyTask, willPerformHTTPRedirection: resp, newRequest: nextReq) { req in
                    continuation.resume(returning: req)
                }
            }
            #expect(ulRedirect == nil)
        }

        // Pre-flight DNS and allowlist rejection on URLSessionCloudTransport.send / download / upload
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DNSPreFlightMockURLProtocol.self]
        let countBefore = DNSPreFlightMockURLProtocol.requestCount

        let transport = URLSessionCloudTransport(
            configuration: config,
            allowedHosts: ["open-api.123pan.com"],
            allowedDomainSuffixes: [".123pan.com"],
            dnsResolver: stubDNS
        )

        do {
            _ = try await transport.send(URLRequest(url: URL(string: "https://private.123pan.com/api")!))
            Issue.record("Expected URLSessionCloudTransport.send to reject private DNS target")
        } catch is FileOpError {
            // Expected
        }

        let dlPrivate = await transport.download(
            URLRequest(url: URL(string: "https://mixed.123pan.com/file")!),
            to: dir.appendingPathComponent("blocked-dl.bin"),
            allowedHosts: ["open-api.123pan.com"],
            allowedDomainSuffixes: Pan123Client.allowedDownloadDomainSuffixes,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        if case .success = dlPrivate {
            Issue.record("Expected URLSessionCloudTransport.download to reject mixed DNS target")
        }

        let dlDisallowed = await transport.download(
            URLRequest(url: URL(string: "https://evil.other.example/file")!),
            to: dir.appendingPathComponent("blocked-host.bin"),
            allowedHosts: ["open-api.123pan.com"],
            allowedDomainSuffixes: Pan123Client.allowedDownloadDomainSuffixes,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        if case .success = dlDisallowed {
            Issue.record("Expected URLSessionCloudTransport.download to reject disallowed host")
        }

        let ulPrivate = await transport.upload(
            URLRequest(url: URL(string: "https://linklocal.123pan.com/upload")!),
            bodyData: Data("payload".utf8),
            fromFile: nil,
            allowedHosts: ["open-api.123pan.com"],
            allowedDomainSuffixes: Pan123Client.allowedUploadDomainSuffixes,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        if case .success = ulPrivate {
            Issue.record("Expected URLSessionCloudTransport.upload to reject link-local DNS target")
        }

        #expect(DNSPreFlightMockURLProtocol.requestCount == countBefore)
    }

    // MARK: - 9. Shared Transfer Sessions, Batch Cloud APIs, Single-Flight Refresh & Benchmarks

    @Test("URLSessionCloudTransport reuses shared transfer URLSession, suppresses 308 redirects, replaces downloads, and cancels cleanly")
    func urlSessionCloudTransportReusesSharedSessionSuppresses308AndCancels() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SharedTransferMockURLProtocol.self]

        let requestPaths = LockedBox<[String]>([])
        SharedTransferMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            requestPaths.withLock { $0.append(path) }
            switch path {
            case "/upload/chunk-308":
                return .response(
                    statusCode: 308,
                    headers: ["Range": "bytes=0-1023", "Location": "https://transfer.mock.test/should-not-follow"],
                    body: Data()
                )
            case "/upload/final":
                return .response(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{\"id\":\"ok-1\"}".utf8)
                )
            case "/download/v1":
                return .response(statusCode: 200, headers: [:], body: Data("first-version".utf8))
            case "/download/v2":
                return .response(statusCode: 200, headers: [:], body: Data("second-version-replaced".utf8))
            case "/upload/hang":
                return .hangUntilCancelled
            default:
                return .response(statusCode: 404, headers: [:], body: Data())
            }
        }
        defer { SharedTransferMockURLProtocol.setHandler(nil) }

        let publicDNS: CloudURLValidator.DNSResolver = { _ in ["93.184.216.34"] }
        let transport = URLSessionCloudTransport(configuration: config, dnsResolver: publicDNS)
        let initialSessionID = ObjectIdentifier(transport.sharedTransferSession)

        // 1. Sequential uploads share one URLSession and preserve HTTP 308 without following redirect
        var req308 = URLRequest(url: URL(string: "https://transfer.mock.test/upload/chunk-308")!)
        req308.httpMethod = "PUT"
        let res308 = await transport.upload(
            req308,
            bodyData: Data(repeating: 0xAA, count: 1024),
            fromFile: nil,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        guard case .success(let (_, http308)) = res308 else {
            Issue.record("Expected 308 upload chunk to succeed without following redirect")
            return
        }
        #expect(http308.statusCode == 308)
        #expect(http308.value(forHTTPHeaderField: "Range") == "bytes=0-1023")
        #expect(ObjectIdentifier(transport.sharedTransferSession) == initialSessionID)
        #expect(!requestPaths.current.contains("/should-not-follow"))

        var reqFinal = URLRequest(url: URL(string: "https://transfer.mock.test/upload/final")!)
        reqFinal.httpMethod = "PUT"
        let resFinal = await transport.upload(
            reqFinal,
            bodyData: Data(repeating: 0xBB, count: 512),
            fromFile: nil,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        guard case .success(let (finalBody, httpFinal)) = resFinal else {
            Issue.record("Expected final upload chunk to succeed")
            return
        }
        #expect(httpFinal.statusCode == 200)
        #expect(String(data: finalBody, encoding: .utf8) == "{\"id\":\"ok-1\"}")
        #expect(ObjectIdentifier(transport.sharedTransferSession) == initialSessionID)

        // 2. Sequential downloads reuse the same session and replace existing destination files
        let destURL = dir.appendingPathComponent("downloaded.txt")
        let dl1 = await transport.download(
            URLRequest(url: URL(string: "https://transfer.mock.test/download/v1")!),
            to: destURL,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        guard case .success = dl1 else {
            Issue.record("First download failed")
            return
        }
        #expect((try? String(contentsOf: destURL, encoding: .utf8)) == "first-version")

        let dl2 = await transport.download(
            URLRequest(url: URL(string: "https://transfer.mock.test/download/v2")!),
            to: destURL,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        guard case .success = dl2 else {
            Issue.record("Second download replacement failed")
            return
        }
        #expect((try? String(contentsOf: destURL, encoding: .utf8)) == "second-version-replaced")
        #expect(ObjectIdentifier(transport.sharedTransferSession) == initialSessionID)
        #expect(transport.activeTransferHandlerCount == 0)

        // 3. Direct verification of CloudUploadTransferDelegate 308 redirect suppression vs 302 redirect
        let uploadDelegate = CloudUploadTransferDelegate(dnsResolver: publicDNS, onProgress: { _, _, _ in }, completion: { _ in })
        let dummyURL = URL(string: "https://transfer.mock.test/upload/chunk")!
        let redirectTarget = URLRequest(url: URL(string: "https://transfer.mock.test/redirected")!)
        let dummyTask = transport.sharedTransferSession.dataTask(with: dummyURL)

        let suppressed308: Bool = await withCheckedContinuation { continuation in
            uploadDelegate.urlSession(
                transport.sharedTransferSession,
                task: dummyTask,
                willPerformHTTPRedirection: MockCloudTransport.httpResponse(url: dummyURL, statusCode: 308),
                newRequest: redirectTarget
            ) { nextReq in
                continuation.resume(returning: nextReq == nil)
            }
        }
        #expect(suppressed308 == true)

        let followed302: Bool = await withCheckedContinuation { continuation in
            uploadDelegate.urlSession(
                transport.sharedTransferSession,
                task: dummyTask,
                willPerformHTTPRedirection: MockCloudTransport.httpResponse(url: dummyURL, statusCode: 302),
                newRequest: redirectTarget
            ) { nextReq in
                continuation.resume(returning: nextReq?.url == redirectTarget.url)
            }
        }
        #expect(followed302 == true)

        // 4. Task.cancel() cancels an active transfer immediately and maps NSURLErrorCancelled
        let taskCreated = LockedBox<Bool>(false)
        let cancelTask = Task {
            var hangReq = URLRequest(url: URL(string: "https://transfer.mock.test/upload/hang")!)
            hangReq.httpMethod = "PUT"
            return await transport.upload(
                hangReq,
                bodyData: Data(repeating: 0xCC, count: 256),
                fromFile: nil,
                onProgress: { _, _, _ in },
                onTaskCreated: { _ in taskCreated.withLock { $0 = true } }
            )
        }
        for _ in 0..<100 where !taskCreated.current {
            try? await Task.sleep(for: .milliseconds(5))
        }
        cancelTask.cancel()
        let cancelOutcome = await cancelTask.value
        guard case .failure(let cancelErr) = cancelOutcome else {
            Issue.record("Expected cancelled upload to fail")
            return
        }
        #expect(cancelErr.message == GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled"))
        #expect(transport.activeTransferHandlerCount == 0)
    }

    @MainActor
    @Test("123Pan bulk move, trash, and deletePermanently issue 1 request per <=100 items, chunk >100, and evict cache for all deleted IDs")
    func pan123BatchActionsChunkAt100AndEvictCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let cache = CloudCacheManager(rootDirectory: dir)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: cache,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123 Batch",
            customBaseURL: "https://pan123.mock.test"
        )
        service.pan123Client.saveToken(
            CloudOAuthToken(accessToken: "pan-batch-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let recordedBatches = LockedBox<[(String, Int)]>([])
        transport.sendHandler = { request, _ in
            let url = request.url!
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            let ids = (json?["fileIDs"] as? [Any]) ?? []
            recordedBatches.withLock { $0.append((url.path, ids.count)) }
            return try MockCloudTransport.jsonResponse(url: url, object: ["code": 0, "message": "ok", "data": NSNull()])
        }

        let ids20 = (1...20).map(String.init)
        for id in ids20 {
            try cache.storeMaterializedData(Data("cached-\(id)".utf8), accountID: account.id, remoteID: id, filename: "f\(id).txt")
            #expect(cache.isMaterialized(accountID: account.id, remoteID: id, filename: "f\(id).txt"))
        }

        let moveRes = await service.move(account: account, fileIDs: ids20, toParentID: "999")
        #expect(moveRes.isFullSuccess)
        #expect(moveRes.succeededCount == 20)

        let trashRes = await service.trash(account: account, fileIDs: ids20)
        #expect(trashRes.isFullSuccess)
        #expect(trashRes.succeededCount == 20)

        let delRes = await service.deletePermanently(account: account, fileIDs: ids20)
        #expect(delRes.isFullSuccess)
        #expect(delRes.succeededCount == 20)
        for id in ids20 {
            #expect(!cache.isMaterialized(accountID: account.id, remoteID: id, filename: "f\(id).txt"))
        }

        // Verify 1 HTTP request each for 20-item move, trash, and delete
        #expect(recordedBatches.current.count == 3)
        #expect(recordedBatches.current[0].0 == "/api/v1/file/move" && recordedBatches.current[0].1 == 20)
        #expect(recordedBatches.current[1].0 == "/api/v1/file/trash" && recordedBatches.current[1].1 == 20)
        #expect(recordedBatches.current[2].0 == "/api/v1/file/delete" && recordedBatches.current[2].1 == 20)

        // Verify >100 items split into chunks of at most 100 (105 -> 100 + 5)
        recordedBatches.withLock { $0.removeAll() }
        let ids105 = (1...105).map(String.init)
        let bigTrash = await service.trash(account: account, fileIDs: ids105)
        #expect(bigTrash.isFullSuccess)
        #expect(bigTrash.succeededCount == 105)
        #expect(recordedBatches.current.count == 2)
        #expect(recordedBatches.current[0].1 == 100)
        #expect(recordedBatches.current[1].1 == 5)
    }

    @MainActor
    @Test("Google Drive bulk actions bound concurrency to 6, skip GET parents when currentParentIDs provided, and report partial failures")
    func googleDriveBatchActionsBoundConcurrencySkipParentsAndPartialFailure() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let cache = CloudCacheManager(rootDirectory: dir)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: cache,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Batch",
            customClientID: "cid-batch",
            customBaseURL: "https://drive.mock.test"
        )
        service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "gd-batch-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let inFlight = LockedBox<Int>(0)
        let maxInFlight = LockedBox<Int>(0)
        let getParentsCount = LockedBox<Int>(0)
        let seenRemoveParents = LockedBox<[String]>([])

        transport.sendHandler = { request, _ in
            let current = inFlight.withLock { v -> Int in
                v += 1
                return v
            }
            maxInFlight.withLock { $0 = max($0, current) }
            defer {
                inFlight.withLock { $0 -= 1 }
            }
            try? await Task.sleep(for: .milliseconds(15))

            let url = request.url!
            let method = request.httpMethod ?? ""
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })

            if method == "GET" && qItems["fields"] == "parents" {
                getParentsCount.withLock { $0 += 1 }
                return try MockCloudTransport.jsonResponse(url: url, object: ["parents": ["fetched-parent"]])
            }
            if method == "PATCH" {
                if let rm = qItems["removeParents"] {
                    seenRemoveParents.withLock { $0.append(rm) }
                }
                let id = url.lastPathComponent
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": id, "name": "\(id).txt", "mimeType": "text/plain"]
                )
            }
            if method == "DELETE" {
                let id = url.lastPathComponent
                if id == "f-2" || id == "f-4" {
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        statusCode: 403,
                        object: ["error": ["code": 403, "message": "Forbidden \(id)"]]
                    )
                }
                return (Data(), MockCloudTransport.httpResponse(url: url, statusCode: 204))
            }
            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        // 1. 20-item move with currentParentIDs bounds concurrency to 6 and skips GET parents
        let moveIDs = (1...20).map { "m-\($0)" }
        let moveRes = await service.move(
            account: account,
            fileIDs: moveIDs,
            toParentID: "dst-folder",
            currentParentIDs: ["src-folder"]
        )
        #expect(moveRes.isFullSuccess)
        #expect(moveRes.succeededCount == 20)
        #expect(getParentsCount.current == 0)
        #expect(seenRemoveParents.current.count == 20)
        #expect(seenRemoveParents.current.allSatisfy { $0 == "src-folder" })
        #expect(maxInFlight.current <= CloudDriveService.googleBatchConcurrencyLimit)
        #expect(maxInFlight.current > 1)

        // 2. Partial failure reporting & selective cache eviction on deletePermanently
        let deleteIDs = ["f-1", "f-2", "f-3", "f-4", "f-5"]
        for id in deleteIDs {
            try cache.storeMaterializedData(Data("body-\(id)".utf8), accountID: account.id, remoteID: id, filename: "\(id).txt")
        }
        let delRes = await service.deletePermanently(account: account, fileIDs: deleteIDs)
        #expect(!delRes.isFullSuccess)
        #expect(delRes.succeededIDs == ["f-1", "f-3", "f-5"])
        #expect(delRes.lastError?.message.contains("Forbidden f-4") == true)
        #expect(!cache.isMaterialized(accountID: account.id, remoteID: "f-1", filename: "f-1.txt"))
        #expect(cache.isMaterialized(accountID: account.id, remoteID: "f-2", filename: "f-2.txt"))
        #expect(!cache.isMaterialized(accountID: account.id, remoteID: "f-3", filename: "f-3.txt"))
        #expect(cache.isMaterialized(accountID: account.id, remoteID: "f-4", filename: "f-4.txt"))
        #expect(!cache.isMaterialized(accountID: account.id, remoteID: "f-5", filename: "f-5.txt"))
    }

    @Test("GoogleDriveClient and Pan123Client coalesce concurrent 401 token refreshes into 1 refresh request")
    func singleFlightTokenRefreshCoalescesConcurrent401s() async throws {
        // 1. Google Drive concurrent 401 refresh coalescing
        let gTransport = MockCloudTransport()
        let gSecrets = InMemoryCloudSecretStore()
        let gClient = GoogleDriveClient(
            transport: gTransport,
            secretStore: gSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
            tokenEndpoint: "https://token.mock.test/token"
        )
        let gAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive SingleFlight",
            customClientID: "cid-sf",
            customBaseURL: "https://drive.mock.test"
        )
        gClient.saveToken(
            CloudOAuthToken(accessToken: "stale-g-tok", refreshToken: "ref-g-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: gAccount.id
        )

        let gRefreshCalls = LockedBox<Int>(0)
        gTransport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/token" {
                try? await Task.sleep(for: .milliseconds(30))
                let n = gRefreshCalls.withLock { v -> Int in
                    v += 1; return v
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["access_token": "fresh-g-tok-\(n)", "expires_in": 3600, "token_type": "Bearer"]
                )
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer stale-g-tok" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Invalid Credentials"]]
                )
            }
            #expect(auth == "Bearer fresh-g-tok-1")
            return (Data(), MockCloudTransport.httpResponse(url: url, statusCode: 204))
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...12 {
                group.addTask {
                    try await gClient.deletePermanently(account: gAccount, fileID: "gd-\(i)")
                }
            }
            try await group.waitForAll()
        }
        #expect(gRefreshCalls.current == 1)
        #expect(gClient.loadToken(accountID: gAccount.id)?.accessToken == "fresh-g-tok-1")

        // 2. 123Pan concurrent 401 refresh coalescing
        let pTransport = MockCloudTransport()
        let pSecrets = InMemoryCloudSecretStore()
        let pClient = Pan123Client(
            transport: pTransport,
            secretStore: pSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let pAccount = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 SingleFlight",
            customBaseURL: "https://pan123.mock.test"
        )
        pClient.saveCredentials(clientID: "p-id", clientSecret: "p-sec", accountID: pAccount.id)
        pClient.saveToken(
            CloudOAuthToken(accessToken: "stale-p-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: pAccount.id
        )

        let pRefreshCalls = LockedBox<Int>(0)
        pTransport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/api/v1/access_token" {
                try? await Task.sleep(for: .milliseconds(30))
                let n = pRefreshCalls.withLock { v -> Int in
                    v += 1; return v
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["accessToken": "fresh-p-tok-\(n)", "expiredAt": "2030-01-01T00:00:00Z"],
                    ]
                )
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer stale-p-tok" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    statusCode: 401,
                    object: ["code": 401, "message": "token expired"]
                )
            }
            #expect(auth == "Bearer fresh-p-tok-1")
            return try MockCloudTransport.jsonResponse(url: url, object: ["code": 0, "message": "ok", "data": NSNull()])
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...12 {
                group.addTask {
                    try await pClient.trash(account: pAccount, fileID: "\(i)")
                }
            }
            try await group.waitForAll()
        }
        #expect(pRefreshCalls.current == 1)
        #expect(pClient.loadToken(accountID: pAccount.id)?.accessToken == "fresh-p-tok-1")
    }

    @MainActor
    @Test("Monotonic upload progress callbacks and immediate cancellation via TaskQueue.TaskItem.cancelHook")
    func monotonicUploadProgressAndTaskQueueCancelHook() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Verify monotonic upload progress across 3 chunks (17 MiB)
        let totalSize = 17 * 1024 * 1024
        let fileURL = dir.appendingPathComponent("monotonic.bin")
        try Data(count: totalSize).write(to: fileURL)

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Monotonic",
            customClientID: "cid-mono",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(accessToken: "mono-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        transport.sendHandler = { request, _ in
            let resp = MockCloudTransport.httpResponse(
                url: request.url!,
                statusCode: 200,
                headers: ["Location": "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=mono"]
            )
            return (Data(), resp)
        }
        let chunkIdx = LockedBox<Int>(0)
        transport.uploadHandler = { request, bodyData, _, _, onProgress in
            let len = Int64(bodyData?.count ?? 0)
            onProgress(0.25, len / 4, len)
            onProgress(0.75, (len * 3) / 4, len)
            onProgress(1.0, len, len)
            let idx = chunkIdx.withLock { v -> Int in
                v += 1; return v
            }
            if idx < 3 {
                return .success((Data(), MockCloudTransport.httpResponse(url: request.url!, statusCode: 308)))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "mono-ok", "name": "monotonic.bin", "mimeType": "application/octet-stream", "size": "\(totalSize)"]
            )
        }

        let progressSamples = LockedBox<[Double]>([])
        let res = await client.uploadFile(
            account: account,
            localURL: fileURL,
            parentFolderID: "root",
            onProgress: { ratio, _, _ in
                progressSamples.withLock { $0.append(ratio) }
            }
        )
        guard case .success = res else {
            Issue.record("Expected monotonic upload to succeed")
            return
        }
        let samples = progressSamples.current
        #expect(samples.count >= 6)
        #expect(samples.last == 1.0)
        for i in 1..<samples.count {
            #expect(samples[i] >= samples[i - 1])
        }

        // 2. Verify TaskQueue.TaskItem.cancelHook immediately cancels active URLSessionTask on shared transfer session
        let smallFile = dir.appendingPathComponent("cancel-hook.txt")
        try Data("cancel-me".utf8).write(to: smallFile)

        let cancelConfig = URLSessionConfiguration.ephemeral
        cancelConfig.protocolClasses = [CancelHookMockURLProtocol.self]
        let realTransport = URLSessionCloudTransport(configuration: cancelConfig, dnsResolver: { _ in ["93.184.216.34"] })
        let service = CloudDriveService(
            transport: realTransport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: dir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "cancel-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let queue = TaskQueue()
        let taskItem = service.uploadWithTaskQueue(
            account: account,
            localURL: smallFile,
            parentFolderID: "root",
            taskQueue: queue
        )
        for _ in 0..<100 where realTransport.activeTransferHandlerCount == 0 && taskItem.state.isActive {
            try? await Task.sleep(for: .milliseconds(5))
        }
        queue.cancel(taskItem)
        for _ in 0..<100 where taskItem.state.isActive {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if case .cancelled = taskItem.state {
            #expect(taskItem.isCancelled)
        } else {
            Issue.record("Expected TaskQueue upload to be cancelled, got \(taskItem.stateText)")
        }
        #expect(realTransport.activeTransferHandlerCount == 0)
    }

    @MainActor
    @Test("Benchmark: 50 ms RTT 20-item bulk cloud actions and 32 MiB upload latency and request counts")
    func benchmarkBulkCloudActionsAnd32MiBUpload() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rtt: Duration = .milliseconds(50)  // 50 ms simulated RTT
        let ids20 = (1...20).map(String.init)

        // 1. 123Pan 20-item bulk move: serial baseline (20 requests) vs batch API (1 request)
        let pTransport = MockCloudTransport()
        let pService = CloudDriveService(
            transport: pTransport,
            secretStore: InMemoryCloudSecretStore(),
            cacheManager: CloudCacheManager(rootDirectory: dir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let pAccount = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Bench",
            customBaseURL: "https://pan123.mock.test"
        )
        pService.pan123Client.saveToken(
            CloudOAuthToken(accessToken: "p-bench", expiresAt: Date().addingTimeInterval(3600)),
            accountID: pAccount.id
        )
        pTransport.sendHandler = { request, _ in
            try? await Task.sleep(for: rtt)
            return try MockCloudTransport.jsonResponse(url: request.url!, object: ["code": 0, "message": "ok", "data": NSNull()])
        }

        let pSerialStart = Date()
        for id in ids20 {
            _ = await pService.move(account: pAccount, fileID: id, toParentID: "100")
        }
        let pSerialElapsed = Date().timeIntervalSince(pSerialStart)
        let pSerialRequests = pTransport.recordedRequests.count

        let pBatchStart = Date()
        let pBatchRes = await pService.move(account: pAccount, fileIDs: ids20, toParentID: "100")
        let pBatchElapsed = Date().timeIntervalSince(pBatchStart)
        let pBatchRequests = pTransport.recordedRequests.count - pSerialRequests

        #expect(pBatchRes.isFullSuccess)
        #expect(pSerialRequests == 20)
        #expect(pBatchRequests == 1)
        #expect(pBatchElapsed < pSerialElapsed / 4.0)

        // 2. Google Drive 20-item bulk trash: serial baseline vs bounded parallel batch (cap 6)
        let gTransport = MockCloudTransport()
        let gService = CloudDriveService(
            transport: gTransport,
            secretStore: InMemoryCloudSecretStore(),
            cacheManager: CloudCacheManager(rootDirectory: dir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let gAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Bench",
            customClientID: "cid-bench",
            customBaseURL: "https://drive.mock.test"
        )
        gService.googleClient.saveToken(
            CloudOAuthToken(accessToken: "g-bench", expiresAt: Date().addingTimeInterval(3600)),
            accountID: gAccount.id
        )
        gTransport.sendHandler = { request, _ in
            try? await Task.sleep(for: rtt)
            return (Data(), MockCloudTransport.httpResponse(url: request.url!, statusCode: 200))
        }

        let gSerialStart = Date()
        for id in ids20 {
            _ = await gService.trash(account: gAccount, fileID: id)
        }
        let gSerialElapsed = Date().timeIntervalSince(gSerialStart)

        let gBatchStart = Date()
        let gBatchRes = await gService.trash(account: gAccount, fileIDs: ids20)
        let gBatchElapsed = Date().timeIntervalSince(gBatchStart)

        #expect(gBatchRes.isFullSuccess)
        #expect(gBatchElapsed < gSerialElapsed / 3.0)

        // 3. 32 MiB Google Drive resumable upload: 8 MiB chunks -> 4 chunk PUTs (4x fewer than 2 MiB -> 16)
        #expect(GoogleDriveClient.resumableChunkSize == 8 * 1024 * 1024)
        let file32MiB = dir.appendingPathComponent("bench32.bin")
        try Data(count: 32 * 1024 * 1024).write(to: file32MiB)

        let uTransport = MockCloudTransport()
        let uClient = GoogleDriveClient(
            transport: uTransport,
            secretStore: InMemoryCloudSecretStore(),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        uClient.saveToken(
            CloudOAuthToken(accessToken: "u-bench", expiresAt: Date().addingTimeInterval(3600)),
            accountID: gAccount.id
        )
        uTransport.sendHandler = { request, _ in
            try? await Task.sleep(for: rtt)
            return (
                Data(),
                MockCloudTransport.httpResponse(
                    url: request.url!,
                    statusCode: 200,
                    headers: ["Location": "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=bench32"]
                )
            )
        }
        let chunkPuts = LockedBox<Int>(0)
        uTransport.uploadHandler = { request, _, _, _, _ in
            try? await Task.sleep(for: rtt)
            let count = chunkPuts.withLock { v -> Int in
                v += 1; return v
            }
            if count < 4 {
                return .success((Data(), MockCloudTransport.httpResponse(url: request.url!, statusCode: 308)))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "bench-32", "name": "bench32.bin", "mimeType": "application/octet-stream", "size": "33554432"]
            )
        }

        let uploadRes = await uClient.uploadFile(account: gAccount, localURL: file32MiB, parentFolderID: "root")
        guard case .success = uploadRes else {
            Issue.record("32 MiB benchmark upload failed")
            return
        }
        #expect(chunkPuts.current == 4)
    }

    @Test("GoogleDriveClient bundled OAuth config drives default-account token exchange, refresh, and 401 retry while custom accounts stay isolated")
    func googleDriveBundledOAuthAndDefaultAccountRefresh() async throws {
        let bundled = GoogleDriveClient.BundledOAuthConfiguration(
            clientID: "registered-desktop.apps.googleusercontent.com",
            clientSecret: "bundled-desktop-secret"
        )
        let unconfigured = GoogleDriveClient.BundledOAuthConfiguration(clientID: nil, clientSecret: nil)
        let defaultAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Default GDrive",
            customClientID: nil
        )
        let customAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Custom GDrive",
            customClientID: "custom-account.apps.googleusercontent.com"
        )

        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: nil, bundledConfig: unconfigured) == nil)
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: defaultAccount, bundledConfig: bundled) == bundled.clientID)
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: customAccount, bundledConfig: bundled) == customAccount.customClientID)
        #expect(
            GoogleDriveClient.resolvedClientID(
                override: "override.apps.googleusercontent.com",
                account: customAccount,
                bundledConfig: bundled
            ) == "override.apps.googleusercontent.com"
        )

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0),
            authEndpoint: "https://auth.mock.test/oauth2/v2/auth",
            tokenEndpoint: "https://token.mock.test/token",
            bundledOAuthConfig: bundled
        )

        let capturedTokenParams = LockedBox<[[String: String]]>([])
        let quotaAttempts = LockedBox<Int>(0)
        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.absoluteString == "https://token.mock.test/token" {
                let parsed = formParams(from: request.httpBody)
                capturedTokenParams.withLock { $0.append(parsed) }
                let count = capturedTokenParams.current.count
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "access_token": "ya29.bundled-\(count)",
                        "refresh_token": "1//refresh-bundled",
                        "expires_in": 3600,
                        "token_type": "Bearer",
                    ]
                )
            }
            let attempt = quotaAttempts.withLock { val -> Int in
                val += 1
                return val
            }
            if attempt == 2 {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Invalid Credentials"]]
                )
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "user": ["displayName": "Alice", "emailAddress": "alice@example.com"],
                    "storageQuota": ["limit": "1000", "usage": "250"],
                ]
            )
        }

        // 1. Code exchange with bundled client ID sends bundled client_secret without saving it into Keychain
        _ = try await client.exchangeAuthorizationCode(
            account: defaultAccount,
            code: "code-bundled",
            clientID: bundled.clientID!,
            redirectURI: "http://127.0.0.1:54321/oauth2callback",
            codeVerifier: "verifier-bundled",
            clientSecret: nil
        )
        #expect(capturedTokenParams.current.last?["client_id"] == bundled.clientID)
        #expect(capturedTokenParams.current.last?["client_secret"] == bundled.clientSecret)
        #expect(client.loadClientSecret(accountID: defaultAccount.id) == nil)

        // 2. Code exchange with a different custom client ID must NOT leak bundled client_secret
        _ = try await client.exchangeAuthorizationCode(
            account: customAccount,
            code: "code-custom",
            clientID: customAccount.customClientID!,
            redirectURI: "http://127.0.0.1:54321/oauth2callback",
            codeVerifier: "verifier-custom",
            clientSecret: nil
        )
        #expect(capturedTokenParams.current.last?["client_id"] == customAccount.customClientID)
        #expect(capturedTokenParams.current.last?["client_secret"] == nil)

        // 3. Pre-expiry refresh for defaultAccount (customClientID == nil) succeeds with bundled secret
        client.saveToken(
            CloudOAuthToken(
                accessToken: "ya29.expiring",
                refreshToken: "1//refresh-bundled",
                expiresAt: Date().addingTimeInterval(15),
                tokenType: "Bearer"
            ),
            accountID: defaultAccount.id
        )
        let quotaAfterPreExpiry = try await client.fetchQuota(account: defaultAccount)
        #expect(quotaAfterPreExpiry.usedBytes == 250)
        #expect(capturedTokenParams.current.last?["grant_type"] == "refresh_token")
        #expect(capturedTokenParams.current.last?["client_id"] == bundled.clientID)
        #expect(capturedTokenParams.current.last?["client_secret"] == bundled.clientSecret)

        // 4. 401 refresh and retry for defaultAccount (customClientID == nil)
        let quotaAfter401 = try await client.fetchQuota(account: defaultAccount)
        #expect(quotaAfter401.usedBytes == 250)
        #expect(quotaAttempts.current == 3)
        #expect(capturedTokenParams.current.count == 4)

        // 5. downloadFile 401 refresh and retry for defaultAccount
        let downloadAttempts = LockedBox<Int>(0)
        transport.downloadHandler = { _, destination, _ in
            let attempt = downloadAttempts.withLock { val -> Int in
                val += 1
                return val
            }
            if attempt == 1 {
                return .failure(FileOpError(message: "下载失败：HTTP 401"))
            }
            try? Data("ok".utf8).write(to: destination)
            return .success(())
        }
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dlDest = tempDir.appendingPathComponent("dl.txt")
        let dlResult = await client.downloadFile(
            account: defaultAccount,
            fileID: "f-1",
            filename: "dl.txt",
            to: dlDest
        )
        if case .failure(let err) = dlResult {
            Issue.record("Expected downloadFile to refresh on 401 for default account, got: \(err.message)")
        }
        #expect(downloadAttempts.current == 2)
        #expect(capturedTokenParams.current.count == 5)

        // 6. performAuthorizedUpload 401 refresh and retry for defaultAccount
        let uploadAttempts = LockedBox<Int>(0)
        transport.uploadHandler = { request, _, _, _, _ in
            let attempt = uploadAttempts.withLock { val -> Int in
                val += 1
                return val
            }
            if attempt == 1 {
                return MockCloudTransport.jsonResult(
                    url: request.url!,
                    statusCode: 401,
                    object: ["error": ["code": 401, "message": "Expired"]]
                )
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "up-1", "name": "small.txt", "mimeType": "text/plain", "size": "5"]
            )
        }
        let uploadFileURL = tempDir.appendingPathComponent("small.txt")
        try Data("hello".utf8).write(to: uploadFileURL)
        let upResult = await client.uploadFile(
            account: defaultAccount,
            localURL: uploadFileURL,
            parentFolderID: "root"
        )
        if case .failure(let err) = upResult {
            Issue.record("Expected uploadFile to refresh on 401 for default account, got: \(err.message)")
        }
        #expect(uploadAttempts.current == 2)
        #expect(capturedTokenParams.current.count == 6)
    }

    @MainActor
    @Test("Google Drive move propagates FileEntry.remoteParentIDs for 20 items with 0 GET parents and preserves nil fallback")
    func googleDriveMovePropagatesRemoteParentIDsAndPreservesNilFallback() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let cache = CloudCacheManager(rootDirectory: dir)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: cache,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Move Parents",
            customClientID: "cid-move-parents",
            customBaseURL: "https://drive.mock.test"
        )
        service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "gd-move-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let getParentsCount = LockedBox<Int>(0)
        let patchCount = LockedBox<Int>(0)
        let removeParentsByFileID = LockedBox<[String: String]>([:])
        let requestOrder = LockedBox<[String]>([])

        transport.sendHandler = { request, _ in
            let url = request.url!
            let method = request.httpMethod ?? ""
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })

            if method == "GET" && url.path == "/drive/v3/files" {
                let files: [[String: Any]] = (1...20).map { idx in
                    [
                        "id": "item-\(idx)",
                        "name": "Doc-\(idx).txt",
                        "mimeType": "text/plain",
                        "size": "128",
                        "parents": ["parent-\(idx)"],
                    ]
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": files])
            }

            if method == "GET" && qItems["fields"] == "parents" {
                getParentsCount.withLock { $0 += 1 }
                requestOrder.withLock { $0.append("GET:\(url.lastPathComponent)") }
                return try MockCloudTransport.jsonResponse(url: url, object: ["parents": ["fetched-parent"]])
            }

            if method == "PATCH" {
                let fileID = url.lastPathComponent
                patchCount.withLock { $0 += 1 }
                requestOrder.withLock { $0.append("PATCH:\(fileID)") }
                if let rm = qItems["removeParents"] {
                    removeParentsByFileID.withLock { $0[fileID] = rm }
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "id": fileID,
                        "name": "\(fileID).txt",
                        "mimeType": "text/plain",
                        "parents": ["dst-folder"],
                    ]
                )
            }

            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        // 1. Listed entries preserve remoteParentIDs from DriveFile.parents
        let listed = try await service.googleClient.listDirectory(account: account, folderID: "src-folder")
        #expect(listed.count == 20)
        for idx in 1...20 {
            let match = listed.first(where: { $0.remoteID == "item-\(idx)" })
            #expect(match?.remoteParentIDs == ["parent-\(idx)"])
        }

        // 2. Resolving 20 URLs from a searching pane keeps per-entry remoteParentIDs and skips GET parents
        var searchPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "unrelated-folder"),
            activeCloudAccountID: account.id,
            cloudFolderID: "unrelated-folder"
        )
        searchPane.isSearching = true
        searchPane.entries = listed

        let resolved = MainWindowController.resolveCloudMoveInputs(urls: listed.map(\.url), panes: [searchPane])
        #expect(resolved.sourcePaneID == searchPane.id)
        #expect(resolved.fallbackParentIDs == nil)
        let perFileParents = MainWindowController.parentIDsByFileID(from: resolved.entries)
        #expect(perFileParents.count == 20)

        let moveIDs = resolved.entries.compactMap(\.remoteID)
        let moveRes = await service.move(
            account: account,
            fileIDs: moveIDs,
            toParentID: "dst-folder",
            currentParentIDs: resolved.fallbackParentIDs,
            parentIDsByFileID: perFileParents
        )
        #expect(moveRes.isFullSuccess)
        #expect(moveRes.succeededCount == 20)
        #expect(patchCount.current == 20)
        #expect(getParentsCount.current == 0)
        for idx in 1...20 {
            #expect(removeParentsByFileID.current["item-\(idx)"] == "parent-\(idx)")
        }

        // 3. External URL with remoteParentIDs == nil still falls back to GET parents before PATCH
        requestOrder.withLock { $0.removeAll() }
        let externalURL = CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "ext-1")
        let externalResolved = MainWindowController.resolveCloudMoveInputs(urls: [externalURL], panes: [searchPane])
        #expect(externalResolved.sourcePaneID == nil)
        #expect(externalResolved.fallbackParentIDs == nil)
        #expect(externalResolved.entries.first?.remoteParentIDs == nil)

        let externalParents = MainWindowController.parentIDsByFileID(from: externalResolved.entries)
        #expect(externalParents.isEmpty)
        let fallbackRes = await service.move(
            account: account,
            fileIDs: ["ext-1"],
            toParentID: "dst-folder",
            currentParentIDs: externalResolved.fallbackParentIDs,
            parentIDsByFileID: nil
        )
        #expect(fallbackRes.isFullSuccess)
        #expect(getParentsCount.current == 1)
        #expect(patchCount.current == 21)
        #expect(removeParentsByFileID.current["ext-1"] == "fetched-parent")
        #expect(requestOrder.current == ["GET:ext-1", "PATCH:ext-1"])
    }

    @Test("Google Drive root listDirectory runs /drive/v3/drives and /drive/v3/files concurrently with minimal fields")
    func googleDriveRootProbeRunsConcurrentlyWithMinimalFields() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Root Parallel",
            customClientID: "cid-root-parallel",
            customBaseURL: "https://drive.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(accessToken: "gd-root-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let inFlightPaths = LockedBox<Set<String>>([])
        let sawConcurrentOverlap = LockedBox<Bool>(false)
        let drivesFieldsByPageSize = LockedBox<[String: String]>([:])

        transport.sendHandler = { request, _ in
            let url = request.url!
            let path = url.path
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })

            inFlightPaths.withLock { paths in
                paths.insert(path)
                if paths.contains("/drive/v3/drives") && paths.contains("/drive/v3/files") {
                    sawConcurrentOverlap.withLock { $0 = true }
                }
            }
            defer {
                inFlightPaths.withLock { _ = $0.remove(path) }
            }

            try? await Task.sleep(for: .milliseconds(35))

            if path == "/drive/v3/drives" {
                let pageSize = qItems["pageSize"] ?? ""
                if let fields = qItems["fields"] {
                    drivesFieldsByPageSize.withLock { $0[pageSize] = fields }
                }
                if pageSize == "1" {
                    // Minimal root probe response without `name`
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: ["drives": [["id": "drv-1"]]]
                    )
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["drives": [["id": "drv-1", "name": "Engineering Drive"]]]
                )
            }

            if path == "/drive/v3/files" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            [
                                "id": "root-file-1",
                                "name": "Roadmap.md",
                                "mimeType": "text/markdown",
                                "parents": ["root"],
                            ]
                        ]
                    ]
                )
            }

            return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
        }

        let rootEntries = try await client.listDirectory(account: account, folderID: "root")
        #expect(sawConcurrentOverlap.current)
        #expect(drivesFieldsByPageSize.current["1"] == "drives(id)")
        #expect(rootEntries.first?.remoteID == GoogleDriveClient.sharedDrivesVirtualID)
        let hasRootFile = rootEntries.contains {
            $0.remoteID == "root-file-1" && $0.remoteParentIDs == ["root"]
        }
        #expect(hasRootFile)

        let sharedEntries = try await client.listDirectory(account: account, folderID: GoogleDriveClient.sharedDrivesVirtualID)
        #expect(drivesFieldsByPageSize.current["100"] == "nextPageToken,drives(id,name)")
        #expect(sharedEntries.count == 1)
        #expect(sharedEntries.first?.name == "Engineering Drive")
    }

    @MainActor
    @Test("Google Drive listDirectoryPages yields page 1 before page 2 finishes, stops on cancellation, and breaks on cyclic tokens")
    func googleDriveListDirectoryPagesStreamsCancelsAndBreaksCycles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let cache = CloudCacheManager(rootDirectory: dir)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: cache,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Stream",
            customClientID: "cid-stream",
            customBaseURL: "https://drive.mock.test"
        )
        service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "gd-stream-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        // 1. Page 1 (200 items) arrives before delayed page 2 finishes
        let page2Finished = LockedBox<Bool>(false)
        transport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })

            if qItems["pageToken"] == "page-2" {
                try? await Task.sleep(for: .milliseconds(120))
                page2Finished.withLock { $0 = true }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            ["id": "p2-1", "name": "Tail.txt", "mimeType": "text/plain", "parents": ["big-folder"]]
                        ]
                    ]
                )
            }

            let page1Files: [[String: Any]] = (1...200).map { idx in
                [
                    "id": "p1-\(idx)",
                    "name": "Item-\(idx).txt",
                    "mimeType": "text/plain",
                    "parents": ["big-folder"],
                ]
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "nextPageToken": "page-2",
                    "files": page1Files,
                ]
            )
        }

        var pageCounts: [Int] = []
        var page1ArrivedBeforePage2Finished = false
        for try await page in service.listDirectoryPages(account: account, folderID: "big-folder") {
            pageCounts.append(page.count)
            if pageCounts.count == 1 {
                page1ArrivedBeforePage2Finished = !page2Finished.current
            }
        }
        #expect(pageCounts == [200, 1])
        #expect(page1ArrivedBeforePage2Finished)
        #expect(page2Finished.current)

        // 2. Cancelling consumer after page 1 stops immediately without yielding page 2
        let cancelPage2Completed = LockedBox<Bool>(false)
        transport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })
            if qItems["pageToken"] == "cancel-p2" {
                try await Task.sleep(for: .milliseconds(200))
                cancelPage2Completed.withLock { $0 = true }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["files": [["id": "late-1", "name": "Late.txt", "mimeType": "text/plain"]]]
                )
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "nextPageToken": "cancel-p2",
                    "files": [["id": "early-1", "name": "Early.txt", "mimeType": "text/plain"]],
                ]
            )
        }

        var receivedBeforeCancel = 0
        for try await page in service.listDirectoryPages(account: account, folderID: "cancel-folder") {
            receivedBeforeCancel += page.count
            break
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(receivedBeforeCancel == 1)
        #expect(!cancelPage2Completed.current)

        // 3. Cyclic nextPageToken terminates cleanly
        let cyclicCalls = LockedBox<Int>(0)
        transport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let qItems = Dictionary(
                uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                })
            cyclicCalls.withLock { $0 += 1 }
            let token = qItems["pageToken"]
            let next: String
            switch token {
            case nil: next = "tok-A"
            case "tok-A": next = "tok-B"
            default: next = "tok-A"
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "nextPageToken": next,
                    "files": [["id": "cyc-\(cyclicCalls.current)", "name": "Cyc.txt", "mimeType": "text/plain"]],
                ]
            )
        }

        var cyclicPages = 0
        for try await _ in service.listDirectoryPages(account: account, folderID: "cyclic-folder") {
            cyclicPages += 1
        }
        #expect(cyclicPages == 3)
        #expect(cyclicCalls.current == 3)
    }

    @Test("GoogleDriveClient uploadMultipart and uploadResumable send PATCH without parents when existingFileID is set and POST with parents when nil")
    func googleDriveUploadPatchVsPost() async throws {
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDrive Patch")
        client.saveToken(
            CloudOAuthToken(
                accessToken: "ya29.valid",
                refreshToken: nil,
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            ),
            accountID: account.id
        )

        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let smallFile = tempDir.appendingPathComponent("doc.txt")
        try Data("updated-body".utf8).write(to: smallFile)

        let recordedMultipart = LockedBox<[(method: String, path: String, metadata: [String: Any])]>(
            []
        )
        transport.uploadHandler = { request, bodyData, _, _, _ in
            if request.httpMethod == "PUT" {
                return MockCloudTransport.jsonResult(
                    url: request.url!,
                    statusCode: 200,
                    object: ["id": "resumable-id", "name": "big.bin", "mimeType": "application/octet-stream", "size": "5242881"]
                )
            }
            var parsedMeta: [String: Any] = [:]
            if let bodyData, let raw = String(data: bodyData, encoding: .utf8),
                let jsonStart = raw.range(of: "Content-Type: application/json; charset=UTF-8\r\n\r\n")?.upperBound,
                let jsonEnd = raw[jsonStart...].range(of: "\r\n--")?.lowerBound
            {
                let jsonStr = String(raw[jsonStart..<jsonEnd])
                if let obj = try? JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any] {
                    parsedMeta = obj
                }
            }
            recordedMultipart.withLock {
                $0.append((request.httpMethod ?? "", request.url?.path ?? "", parsedMeta))
            }
            return MockCloudTransport.jsonResult(
                url: request.url!,
                object: ["id": "file-existing-1", "name": "doc.txt", "mimeType": "text/plain", "size": "12"]
            )
        }

        // Multipart POST (existingFileID == nil)
        let createRes = await client.uploadFile(
            account: account,
            localURL: smallFile,
            parentFolderID: "folder-parent",
            filename: "doc.txt",
            existingFileID: nil
        )
        if case .failure(let err) = createRes {
            Issue.record("Multipart create failed: \(err.message)")
        }

        // Multipart PATCH (existingFileID set)
        let patchRes = await client.uploadFile(
            account: account,
            localURL: smallFile,
            parentFolderID: "folder-parent",
            filename: "doc.txt",
            existingFileID: "file-existing-1"
        )
        if case .failure(let err) = patchRes {
            Issue.record("Multipart patch failed: \(err.message)")
        }

        let mpCalls = recordedMultipart.current
        #expect(mpCalls.count == 2)
        #expect(mpCalls[0].method == "POST")
        #expect(mpCalls[0].path == "/upload/drive/v3/files")
        #expect((mpCalls[0].metadata["parents"] as? [String]) == ["folder-parent"])
        #expect(mpCalls[1].method == "PATCH")
        #expect(mpCalls[1].path == "/upload/drive/v3/files/file-existing-1")
        #expect(mpCalls[1].metadata["parents"] == nil)
        #expect((mpCalls[1].metadata["name"] as? String) == "doc.txt")

        // Resumable (> 5 MiB) POST vs PATCH
        let bigFile = tempDir.appendingPathComponent("big.bin")
        try Data(repeating: 0x41, count: Int(GoogleDriveClient.resumableThresholdBytes) + 1).write(to: bigFile)

        let recordedResumableInits = LockedBox<[(method: String, path: String, metadata: [String: Any])]>(
            []
        )
        transport.sendHandler = { request, _ in
            let meta = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            recordedResumableInits.withLock {
                $0.append((request.httpMethod ?? "", request.url?.path ?? "", meta))
            }
            let headers = [
                "Content-Type": "application/json",
                "Location": "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=sess-1",
            ]
            return (Data(), MockCloudTransport.httpResponse(url: request.url!, statusCode: 200, headers: headers))
        }

        let resCreate = await client.uploadFile(
            account: account,
            localURL: bigFile,
            parentFolderID: "folder-parent",
            filename: "big.bin",
            existingFileID: nil
        )
        if case .failure(let err) = resCreate {
            Issue.record("Resumable create failed: \(err.message)")
        }

        let resPatch = await client.uploadFile(
            account: account,
            localURL: bigFile,
            parentFolderID: "folder-parent",
            filename: "big.bin",
            existingFileID: "file-existing-2"
        )
        if case .failure(let err) = resPatch {
            Issue.record("Resumable patch failed: \(err.message)")
        }

        let initCalls = recordedResumableInits.current
        #expect(initCalls.count == 2)
        #expect(initCalls[0].method == "POST")
        #expect(initCalls[0].path == "/upload/drive/v3/files")
        #expect((initCalls[0].metadata["parents"] as? [String]) == ["folder-parent"])
        #expect(initCalls[1].method == "PATCH")
        #expect(initCalls[1].path == "/upload/drive/v3/files/file-existing-2")
        #expect(initCalls[1].metadata["parents"] == nil)
        #expect((initCalls[1].metadata["name"] as? String) == "big.bin")
    }

    @MainActor
    @Test("collectRecursiveDownloadPlan runs bounded concurrent BFS, preserves deterministic order, handles cycles, and cancels promptly")
    func collectRecursiveDownloadPlanBoundedConcurrencyOrderCyclesAndCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Google Drive wide tree: peak concurrency > 1 and <= 6, deterministic order even with reversed delays
        let gTransport = MockCloudTransport()
        let gSecrets = InMemoryCloudSecretStore()
        let gAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive BFS",
            customBaseURL: "https://drive.mock.test"
        )
        let gService = CloudDriveService(
            transport: gTransport,
            secretStore: gSecrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("g-cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = gService.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok-g", refreshToken: "ref-g", expiresAt: Date().addingTimeInterval(3600)),
            accountID: gAccount.id
        )

        let inFlight = LockedBox<Int>(0)
        let maxInFlight = LockedBox<Int>(0)

        gTransport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""

            let current = inFlight.withLock { v -> Int in
                v += 1
                return v
            }
            maxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer {
                inFlight.withLock { $0 -= 1 }
            }

            if q.contains("'root-dir'") {
                try? await Task.sleep(for: .milliseconds(10))
                let subs: [[String: Any]] = (0..<12).map { idx in
                    [
                        "id": "sub-\(idx)",
                        "name": String(format: "Folder-%02d", idx),
                        "mimeType": "application/vnd.google-apps.folder",
                    ]
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": subs])
            }

            for idx in 0..<12 where q.contains("'sub-\(idx)'") {
                // Reverse delay so higher indices finish first, verifying deterministic output sorting.
                let delayMs = max(15, 50 - idx * 3)
                try? await Task.sleep(for: .milliseconds(delayMs))
                var items: [[String: Any]] = [
                    [
                        "id": "file-\(idx)",
                        "name": String(format: "file-%02d.txt", idx),
                        "mimeType": "text/plain",
                        "size": "16",
                    ]
                ]
                if idx == 3 {
                    // Inject a cycle back to root-dir to verify cycle handling does not loop.
                    items.append([
                        "id": "root-dir",
                        "name": "CycleBack",
                        "mimeType": "application/vnd.google-apps.folder",
                    ])
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": items])
            }

            return try MockCloudTransport.jsonResponse(url: url, object: ["files": []])
        }

        let rootEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: gAccount.id, remoteID: "root-dir"),
            name: "Root",
            isDirectory: true,
            isRemote: true,
            remoteID: "root-dir"
        )
        let destRoot = dir.appendingPathComponent("dl-root", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let planRes = await gService.collectRecursiveDownloadPlan(
            account: gAccount,
            entries: [rootEntry],
            destinationRoot: destRoot
        )
        guard case .success(let plan) = planRes else {
            Issue.record("Expected concurrent Google Drive download plan to succeed")
            return
        }
        #expect(maxInFlight.current > 1)
        #expect(maxInFlight.current <= CloudDriveService.googleBatchConcurrencyLimit)
        #expect(plan.directoriesToCreate.count == 13)
        #expect(plan.files.count == 12)
        let expectedFileNames = (0..<12).map { String(format: "file-%02d.txt", $0) }
        #expect(plan.files.map(\.entry.name) == expectedFileNames)
        let expectedDirNames = ["Root"] + (0..<12).map { String(format: "Folder-%02d", $0) }
        #expect(plan.directoriesToCreate.map(\.lastPathComponent) == expectedDirNames)

        // Unsafe path segments remain rejected.
        #expect(CloudDriveService.sanitizedRelativeURL(under: destRoot, relativeSegments: [".."]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: destRoot, relativeSegments: ["a/b"]) == nil)

        // 2. 123Pan metadata concurrency cap (<= 3, > 1)
        let pTransport = MockCloudTransport()
        let pAccount = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123Pan BFS",
            customBaseURL: "https://pan123.mock.test"
        )
        let pService = CloudDriveService(
            transport: pTransport,
            secretStore: gSecrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("p-cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = pService.pan123Client.saveToken(
            CloudOAuthToken(accessToken: "tok-p", expiresAt: Date().addingTimeInterval(3600)),
            accountID: pAccount.id
        )

        let pInFlight = LockedBox<Int>(0)
        let pMaxInFlight = LockedBox<Int>(0)
        pTransport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let parentID = comps?.queryItems?.first(where: { $0.name == "parentFileId" })?.value ?? "0"

            let current = pInFlight.withLock { v -> Int in
                v += 1
                return v
            }
            pMaxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer { pInFlight.withLock { $0 -= 1 } }

            try? await Task.sleep(for: .milliseconds(25))
            if parentID == "100" {
                let subs: [[String: Any]] = (1...8).map { idx in
                    ["fileId": 100 + idx, "filename": "PanSub-\(idx)", "type": 1, "trashed": 0]
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["lastFileId": -1, "fileList": subs]]
                )
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "code": 0,
                    "message": "ok",
                    "data": [
                        "lastFileId": -1,
                        "fileList": [
                            ["fileId": 9000 + (Int(parentID) ?? 0), "filename": "p-\(parentID).txt", "type": 0, "size": 10, "trashed": 0]
                        ],
                    ],
                ]
            )
        }

        let panRoot = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: pAccount.id, remoteID: "100"),
            name: "PanRoot",
            isDirectory: true,
            isRemote: true,
            remoteID: "100"
        )
        let panPlanRes = await pService.collectRecursiveDownloadPlan(
            account: pAccount,
            entries: [panRoot],
            destinationRoot: destRoot
        )
        guard case .success(let panPlan) = panPlanRes else {
            Issue.record("Expected 123Pan concurrent download plan to succeed")
            return
        }
        #expect(pMaxInFlight.current > 1)
        #expect(pMaxInFlight.current <= CloudDriveService.pan123MetadataConcurrencyLimit)
        #expect(panPlan.files.count == 8)

        // 3. Cancellation stops promptly before traversing the full tree
        let cancelFlag = LockedBox<Bool>(false)
        let listedCount = LockedBox<Int>(0)
        gTransport.sendHandler = { request, _ in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            let n = listedCount.withLock { v -> Int in
                v += 1
                return v
            }
            if n >= 2 {
                cancelFlag.withLock { $0 = true }
            }
            try? await Task.sleep(for: .milliseconds(20))
            if q.contains("'root-dir'") {
                let subs: [[String: Any]] = (0..<20).map { idx in
                    ["id": "sub-\(idx)", "name": "S-\(idx)", "mimeType": "application/vnd.google-apps.folder"]
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": subs])
            }
            return try MockCloudTransport.jsonResponse(url: url, object: ["files": []])
        }

        let cancelledRes = await gService.collectRecursiveDownloadPlan(
            account: gAccount,
            entries: [rootEntry],
            destinationRoot: destRoot,
            isCancelled: { cancelFlag.current }
        )
        if case .success = cancelledRes {
            Issue.record("Expected mid-scan cancellation to fail")
        }
        #expect(listedCount.current < 21)
    }

    @MainActor
    @Test("uploadDirectoryTree scans local tree off main thread, skips symlinks, creates parents before children with bounded concurrency")
    func uploadDirectoryTreeOffMainThreadAndLevelOrderConcurrency() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootLocal = dir.appendingPathComponent("UploadRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: rootLocal, withIntermediateDirectories: true)
        try Data("root-file".utf8).write(to: rootLocal.appendingPathComponent("root.txt"))

        for idx in 0..<8 {
            let sub = rootLocal.appendingPathComponent(String(format: "Sub-%02d", idx), isDirectory: true)
            let leaf = sub.appendingPathComponent("Leaf", isDirectory: true)
            try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
            try Data("sub-\(idx)".utf8).write(to: sub.appendingPathComponent("s-\(idx).txt"))
            try Data("leaf-\(idx)".utf8).write(to: leaf.appendingPathComponent("l-\(idx).txt"))
        }

        // Create file and directory symlinks that must be skipped.
        let externalFile = dir.appendingPathComponent("external.txt")
        try Data("ext".utf8).write(to: externalFile)
        try FileManager.default.createSymbolicLink(
            at: rootLocal.appendingPathComponent("link.txt"),
            withDestinationURL: externalFile
        )
        let externalDir = dir.appendingPathComponent("ExternalDir", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: rootLocal.appendingPathComponent("link-dir"),
            withDestinationURL: externalDir
        )
        let missingPath = dir.appendingPathComponent("does-not-exist")

        // 1. Verify scanLocalUploadTree runs local enumeration off the main thread.
        let observedMainThreadFlags = LockedBox<[Bool]>([])
        let snapshot = try await CloudDriveService.scanLocalUploadTree(localURLs: [rootLocal, missingPath]) { _, isMain in
            observedMainThreadFlags.withLock { $0.append(isMain) }
        }
        #expect(!observedMainThreadFlags.current.isEmpty)
        #expect(observedMainThreadFlags.current.allSatisfy { !$0 })
        #expect(snapshot.levels.count == 3)
        #expect(snapshot.levels[0].count == 1)
        #expect(snapshot.levels[1].count == 8)
        #expect(snapshot.levels[2].count == 8)

        // 2. Verify end-to-end uploadDirectoryTree creates parents before children with bounded concurrency.
        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Upload",
            customBaseURL: "https://drive.mock.test"
        )
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok-up", refreshToken: "ref-up", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let inFlight = LockedBox<Int>(0)
        let maxInFlight = LockedBox<Int>(0)
        let createdFolderIDs = LockedBox<Set<String>>(["parent-root"])
        let parentOrderViolation = LockedBox<Bool>(false)
        let nextFolderNum = LockedBox<Int>(0)

        transport.sendHandler = { request, _ in
            let url = request.url!
            let current = inFlight.withLock { v -> Int in
                v += 1
                return v
            }
            maxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer { inFlight.withLock { $0 -= 1 } }

            let body = request.httpBody ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            let name = (json["name"] as? String) ?? "unknown"
            let parents = (json["parents"] as? [String]) ?? []
            if let parentID = parents.first {
                let parentExists = createdFolderIDs.withLock { $0.contains(parentID) }
                if !parentExists {
                    parentOrderViolation.withLock { $0 = true }
                }
            }

            try? await Task.sleep(for: .milliseconds(25))
            let idNum = nextFolderNum.withLock { v -> Int in
                v += 1
                return v
            }
            let newID = "remote-dir-\(idNum)"
            createdFolderIDs.withLock { $0.insert(newID) }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "id": newID,
                    "name": name,
                    "mimeType": "application/vnd.google-apps.folder",
                ]
            )
        }
        transport.uploadHandler = { request, _, _, _, _ in
            let url = request.url!
            do {
                let response = try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "uploaded-\(UUID().uuidString)", "name": "f.txt", "mimeType": "text/plain"]
                )
                return .success(response)
            } catch {
                return .failure(FileOpError(message: "\(error)"))
            }
        }

        let queue = TaskQueue()
        let uploadRes = await service.uploadDirectoryTree(
            account: account,
            localURLs: [rootLocal, missingPath],
            parentFolderID: "parent-root",
            taskQueue: queue
        )
        guard case .success(let summary) = uploadRes else {
            Issue.record("Expected uploadDirectoryTree to succeed")
            return
        }
        #expect(summary.foldersCreated == 17)
        #expect(summary.filesEnqueued == 17)
        #expect(!parentOrderViolation.current)
        #expect(maxInFlight.current > 1)
        #expect(maxInFlight.current <= CloudDriveService.googleBatchConcurrencyLimit)
    }

    @MainActor
    @Test("CloudDriveService.copy runs bounded concurrent tree copy for Google Drive and 123Pan, detects cycles, and cleans up temp staging dirs")
    func concurrentCloudCopyCyclesAndTempCleanup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = InMemoryCloudSecretStore()

        // 1. Google Drive recursive copy: peak concurrency > 1 and <= 6
        let gTransport = MockCloudTransport()
        let gAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Copy",
            customBaseURL: "https://drive.mock.test"
        )
        let gService = CloudDriveService(
            transport: gTransport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("g-copy-cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = gService.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok-gc", refreshToken: "ref-gc", expiresAt: Date().addingTimeInterval(3600)),
            accountID: gAccount.id
        )

        let gInFlight = LockedBox<Int>(0)
        let gMaxInFlight = LockedBox<Int>(0)
        let gFileCopyCount = LockedBox<Int>(0)
        let gNextID = LockedBox<Int>(0)

        gTransport.sendHandler = { request, _ in
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            let current = gInFlight.withLock { v -> Int in
                v += 1
                return v
            }
            gMaxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer { gInFlight.withLock { $0 -= 1 } }

            try? await Task.sleep(for: .milliseconds(20))

            if method == "POST" && url.path.hasSuffix("/copy") {
                gFileCopyCount.withLock { $0 += 1 }
                let id = gNextID.withLock { v -> Int in
                    v += 1
                    return v
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "copied-file-\(id)", "name": "f.txt", "mimeType": "text/plain"]
                )
            }
            if method == "POST" {
                let id = gNextID.withLock { v -> Int in
                    v += 1
                    return v
                }
                let body = request.httpBody ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
                let name = (json["name"] as? String) ?? "Folder"
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "created-dir-\(id)", "name": name, "mimeType": "application/vnd.google-apps.folder"]
                )
            }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            if q.contains("'src-root'") {
                let subs: [[String: Any]] = (0..<10).map { idx in
                    ["id": "src-sub-\(idx)", "name": "Sub-\(idx)", "mimeType": "application/vnd.google-apps.folder"]
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": subs])
            }
            for idx in 0..<10 where q.contains("'src-sub-\(idx)'") {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            ["id": "src-file-\(idx)", "name": "item-\(idx).txt", "mimeType": "text/plain", "size": "10"]
                        ]
                    ]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, object: ["files": []])
        }

        let srcRoot = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: gAccount.id, remoteID: "src-root"),
            name: "SourceTree",
            isDirectory: true,
            isRemote: true,
            remoteID: "src-root"
        )
        let copyRes = await gService.copy(account: gAccount, entry: srcRoot, toParentID: "dst-parent")
        guard case .success = copyRes else {
            Issue.record("Expected Google Drive recursive copy to succeed")
            return
        }
        #expect(gFileCopyCount.current == 10)
        #expect(gMaxInFlight.current > 1)
        #expect(gMaxInFlight.current <= CloudDriveService.googleBatchConcurrencyLimit)

        // 2. Cycle detection in copy fails with cycle error
        gTransport.sendHandler = { request, _ in
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            if method == "POST" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["id": "dir-cycle-out", "name": "Cycle", "mimeType": "application/vnd.google-apps.folder"]
                )
            }
            return try MockCloudTransport.jsonResponse(
                url: url,
                object: [
                    "files": [
                        ["id": "src-root", "name": "SelfRef", "mimeType": "application/vnd.google-apps.folder"]
                    ]
                ]
            )
        }
        let cycleRes = await gService.copy(account: gAccount, entry: srcRoot, toParentID: "dst-parent")
        switch cycleRes {
        case .success:
            Issue.record("Expected cyclic folder copy to fail")
        case .failure(let err):
            #expect(err.message.contains("循环"))
        }

        // 2b. Mid-copy cancellation stops promptly
        let copyCancelledRes = await gService.copy(
            account: gAccount,
            entry: srcRoot,
            toParentID: "dst-parent",
            isCancelled: { true }
        )
        if case .success = copyCancelledRes {
            Issue.record("Expected cancelled copy to fail")
        }

        // 3. 123Pan staged file copy: enforces cap <= 2 and cleans up temp staging directories even on sibling failure
        let pTransport = MockCloudTransport()
        let pAccount = CloudDriveAccount(
            provider: .cloud123,
            displayName: "123Pan Copy",
            customBaseURL: "https://pan123.mock.test"
        )
        let pService = CloudDriveService(
            transport: pTransport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("p-copy-cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = pService.pan123Client.saveToken(
            CloudOAuthToken(accessToken: "tok-pc", expiresAt: Date().addingTimeInterval(3600)),
            accountID: pAccount.id
        )

        let pCopyInFlight = LockedBox<Int>(0)
        let pCopyMaxInFlight = LockedBox<Int>(0)
        let stagingDirsObserved = LockedBox<[URL]>([])

        pTransport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/upload/v1/file/mkdir" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["dirID": 500]]
                )
            }
            if url.path == "/api/v2/file/list" {
                let files: [[String: Any]] = (1...5).map { idx in
                    ["fileId": 700 + idx, "filename": "f-\(idx).txt", "type": 0, "size": 5, "trashed": 0]
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["lastFileId": -1, "fileList": files]]
                )
            }
            if url.path == "/api/v1/file/download_info" {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let fileID = comps?.queryItems?.first(where: { $0.name == "fileId" })?.value ?? "0"
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["downloadUrl": "https://cdn.123pan.com/file/\(fileID)"]]
                )
            }
            if url.path == "/upload/v2/file/create" {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: ["code": 0, "message": "ok", "data": ["fileID": 8001, "reuse": true]]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, object: ["code": 0, "message": "ok"])
        }

        pTransport.downloadHandler = { request, destination, onProgress in
            let current = pCopyInFlight.withLock { v -> Int in
                v += 1
                return v
            }
            pCopyMaxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer { pCopyInFlight.withLock { $0 -= 1 } }

            stagingDirsObserved.withLock { $0.append(destination.deletingLastPathComponent()) }
            try? await Task.sleep(for: .milliseconds(30))
            if request.url?.lastPathComponent == "703" {
                return .failure(FileOpError(message: "Simulated 123Pan download failure"))
            }
            let bytes = Data("hello".utf8)
            try? bytes.write(to: destination)
            onProgress(1.0, Int64(bytes.count), Int64(bytes.count))
            return .success(())
        }

        let panFolder = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: pAccount.id, remoteID: "400"),
            name: "PanCopyRoot",
            isDirectory: true,
            isRemote: true,
            remoteID: "400"
        )
        let panCopyRes = await pService.copy(account: pAccount, entry: panFolder, toParentID: "0")
        if case .success = panCopyRes {
            Issue.record("Expected 123Pan copy with failing sibling to fail")
        }
        #expect(pCopyMaxInFlight.current > 1)
        #expect(pCopyMaxInFlight.current <= CloudDriveService.pan123StagedCopyConcurrencyLimit)
        #expect(!stagingDirsObserved.current.isEmpty)
        for stagingDir in stagingDirsObserved.current {
            #expect(!FileManager.default.fileExists(atPath: stagingDir.path))
        }
    }

    @MainActor
    @Test("Synthetic multi-level cloud tree benchmark verifies wall-clock speedup over serial traversal")
    func syntheticTreeConcurrentSpeedupBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "GDrive Benchmark",
            customBaseURL: "https://drive.mock.test"
        )
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("bench-cache", isDirectory: true)),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok-b", refreshToken: "ref-b", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let perRequestDelayMs = 30
        let branchCount = 12
        let requestCount = LockedBox<Int>(0)

        transport.sendHandler = { request, _ in
            requestCount.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(perRequestDelayMs))
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            if q.contains("'bench-root'") {
                let subs: [[String: Any]] = (0..<branchCount).map { idx in
                    ["id": "b-sub-\(idx)", "name": "B-\(idx)", "mimeType": "application/vnd.google-apps.folder"]
                }
                return try MockCloudTransport.jsonResponse(url: url, object: ["files": subs])
            }
            for idx in 0..<branchCount where q.contains("'b-sub-\(idx)'") {
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            ["id": "b-file-\(idx)", "name": "b-\(idx).txt", "mimeType": "text/plain", "size": "8"]
                        ]
                    ]
                )
            }
            return try MockCloudTransport.jsonResponse(url: url, object: ["files": []])
        }

        let rootEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "bench-root"),
            name: "BenchRoot",
            isDirectory: true,
            isRemote: true,
            remoteID: "bench-root"
        )
        let destRoot = dir.appendingPathComponent("bench-dl", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let clock = ContinuousClock()
        let start = clock.now
        let planRes = await service.collectRecursiveDownloadPlan(
            account: account,
            entries: [rootEntry],
            destinationRoot: destRoot
        )
        let elapsed = start.duration(to: clock.now)

        guard case .success(let plan) = planRes else {
            Issue.record("Expected benchmark download plan to succeed")
            return
        }
        #expect(plan.files.count == branchCount)
        #expect(requestCount.current == branchCount + 1)

        // Serial execution would require at least (branchCount + 1) * perRequestDelayMs = 390ms.
        // Bounded concurrency (6 workers) runs in ~3 rounds (~90ms), well below 60% of serial time.
        let serialLowerBoundMs = Double(requestCount.current * perRequestDelayMs)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        #expect(elapsedMs < serialLowerBoundMs * 0.65)
    }

    @Test("MainWindowController.runBoundedCloudCopyBatch bounds concurrency and reports exact partial failures")
    func mainWindowControllerBoundedCloudCopyBatch() async {
        let accountID = UUID()
        let entries: [FileEntry] = (1...12).map { idx in
            FileEntry(
                url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "item-\(idx)"),
                name: "item-\(idx).txt",
                isDirectory: false,
                isRemote: true,
                remoteID: "item-\(idx)"
            )
        }

        let inFlight = LockedBox<Int>(0)
        let maxInFlight = LockedBox<Int>(0)

        let summary = await MainWindowController.runBoundedCloudCopyBatch(
            entries: entries,
            maxConcurrency: 4
        ) { entry in
            let current = inFlight.withLock { v -> Int in
                v += 1
                return v
            }
            maxInFlight.withLock { m in
                if current > m { m = current }
            }
            defer { inFlight.withLock { $0 -= 1 } }

            try? await Task.sleep(for: .milliseconds(20))
            if entry.remoteID == "item-3" || entry.remoteID == "item-9" {
                return .failure(FileOpError(message: "Failed \(entry.remoteID ?? "")"))
            }
            return .success(entry)
        }

        #expect(maxInFlight.current > 1)
        #expect(maxInFlight.current <= 4)
        #expect(summary.succeededCount == 10)
        #expect(summary.lastError?.message == "Failed item-9")
    }

    // MARK: - Pan123 Bounded Concurrent Slice Uploads & Offloaded I/O

    @Test("Pan123Client.uploadFile offloads file hashing and slice reads onto BlockingIOExecutor")
    func pan123UploadOffloadsFileHashAndSliceReadsToBlockingIOExecutor() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("offload-slices.bin")
        let payload = Data((0..<3500).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let hashExecutorChecks = LockedBox<[Bool]>([])
        let sliceExecutorChecks = LockedBox<[Int: Bool]>([:])

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
            maxConcurrentSlices: 3,
            onFileHashForTesting: {
                hashExecutorChecks.withLock { $0.append(BlockingIOExecutor.isRunningOnExecutorForTesting) }
            },
            onSliceReadForTesting: { sliceNo in
                sliceExecutorChecks.withLock { $0[sliceNo] = BlockingIOExecutor.isRunningOnExecutorForTesting }
            }
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Offload",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(accessToken: "offload-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-offload",
                            "sliceSize": 1000,
                            "servers": ["https://upload-node.123pan.com"],
                        ],
                    ]
                )
            case "/upload/v2/file/upload_complete":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": true, "fileID": 4101],
                    ]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
            }
        }
        transport.uploadHandler = { request, _, _, _, _ in
            MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
        }

        let result = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
        guard case .success(let entry) = result else {
            Issue.record("Expected offloaded 123Pan upload to succeed")
            return
        }
        #expect(entry.remoteID == "4101")
        #expect(hashExecutorChecks.current == [true])
        let sliceMap = sliceExecutorChecks.current
        #expect(sliceMap.count == 4)
        let allSlicesOnExecutor = (1...4).allSatisfy { sliceMap[$0] == true }
        #expect(allSlicesOnExecutor)
    }

    @Test("Pan123Client.uploadFile reuses resolved OAuth token across multi-slice uploads with at most 1 Keychain lookup")
    func pan123UploadReusesResolvedTokenAcrossSlices() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("token-reuse.bin")
        try Data((0..<6000).map { UInt8($0 & 0xFF) }).write(to: fileURL)

        let transport = MockCloudTransport()
        let countingSecrets = CountingCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: countingSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
            maxConcurrentSlices: 3
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Token Reuse",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(accessToken: "reused-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        countingSecrets.resetCounts()

        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-reuse-tok",
                            "sliceSize": 1000,
                            "servers": ["https://upload-node.123pan.com"],
                        ],
                    ]
                )
            case "/upload/v2/file/upload_complete":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": true, "fileID": 4102],
                    ]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
            }
        }
        let uploadedCount = LockedBox<Int>(0)
        transport.uploadHandler = { request, _, _, _, _ in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer reused-tok")
            uploadedCount.withLock { $0 += 1 }
            return MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
        }

        let result = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
        guard case .success(let entry) = result else {
            Issue.record("Expected token-reusing 123Pan upload to succeed")
            return
        }
        #expect(entry.remoteID == "4102")
        #expect(uploadedCount.current == 6)
        let tokenKey = Pan123Client.tokenSecretKey(accountID: account.id)
        #expect(countingSecrets.loadCount(forKey: tokenKey) == 1)
    }

    @Test("Benchmark: Pan123Client bounded concurrent slice uploads outperform serial baseline with bounded concurrency")
    func benchmarkPan123ConcurrentSliceUploadsVsSerialBaseline() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("bench-6-slices.bin")
        try Data((0..<6000).map { UInt8($0 & 0xFF) }).write(to: fileURL)

        let perSliceDelay: Duration = .milliseconds(50)
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Bench Slices",
            customBaseURL: "https://pan123.mock.test"
        )

        func runBenchmark(maxConcurrentSlices: Int) async throws -> (elapsed: TimeInterval, peakConcurrency: Int, sliceCount: Int) {
            let transport = MockCloudTransport()
            let secrets = InMemoryCloudSecretStore()
            let client = Pan123Client(
                transport: transport,
                secretStore: secrets,
                retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
                maxConcurrentSlices: maxConcurrentSlices
            )
            client.saveToken(
                CloudOAuthToken(accessToken: "bench-tok", expiresAt: Date().addingTimeInterval(3600)),
                accountID: account.id
            )
            transport.sendHandler = { request, _ in
                let url = request.url!
                switch url.path {
                case "/upload/v2/file/create":
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "code": 0,
                            "message": "ok",
                            "data": [
                                "reuse": false,
                                "preuploadID": "pre-bench-\(maxConcurrentSlices)",
                                "sliceSize": 1000,
                                "servers": ["https://upload-node.123pan.com"],
                            ],
                        ]
                    )
                case "/upload/v2/file/upload_complete":
                    return try MockCloudTransport.jsonResponse(
                        url: url,
                        object: [
                            "code": 0,
                            "message": "ok",
                            "data": ["completed": true, "fileID": 4103],
                        ]
                    )
                default:
                    return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
                }
            }

            let inFlight = LockedBox<Int>(0)
            let peak = LockedBox<Int>(0)
            let count = LockedBox<Int>(0)
            transport.uploadHandler = { request, _, _, _, _ in
                let active = inFlight.withLock { v -> Int in
                    v += 1
                    return v
                }
                peak.withLock { p in
                    if active > p { p = active }
                }
                defer { inFlight.withLock { $0 -= 1 } }
                try? await Task.sleep(for: perSliceDelay)
                count.withLock { $0 += 1 }
                return MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
            }

            let start = Date()
            let res = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
            let elapsed = Date().timeIntervalSince(start)
            guard case .success = res else {
                Issue.record("Expected benchmark upload with maxConcurrentSlices=\(maxConcurrentSlices) to succeed")
                return (elapsed, peak.current, count.current)
            }
            return (elapsed, peak.current, count.current)
        }

        let serial = try await runBenchmark(maxConcurrentSlices: 1)
        let concurrent = try await runBenchmark(maxConcurrentSlices: Pan123Client.defaultMaxConcurrentSlices)

        #expect(serial.sliceCount == 6)
        #expect(serial.peakConcurrency == 1)
        #expect(concurrent.sliceCount == 6)
        #expect(concurrent.peakConcurrency >= 2)
        #expect(concurrent.peakConcurrency <= Pan123Client.defaultMaxConcurrentSlices)
        #expect(concurrent.elapsed < serial.elapsed * 0.7)
    }

    @MainActor
    @Test("Pan123Client concurrent upload reports monotonic progress and TaskQueue pause/resume/cancel applies to all active slice tasks")
    func pan123ConcurrentUploadMonotonicProgressAndMultiTaskPauseResumeCancel() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Concurrent slice progress aggregation stays strictly monotonic and <= 0.99 before upload_complete
        let fileSize: Int64 = 6000
        let fileURL = dir.appendingPathComponent("monotonic-pan123.bin")
        try Data((0..<Int(fileSize)).map { UInt8($0 & 0xFF) }).write(to: fileURL)

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0),
            maxConcurrentSlices: 3
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Monotonic",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveToken(
            CloudOAuthToken(accessToken: "mono-p-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let completeReached = LockedBox<Bool>(false)
        let preCompleteRatios = LockedBox<[Double]>([])
        let progressSamples = LockedBox<[(Double, Int64, Int64)]>([])

        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-mono-p",
                            "sliceSize": 1000,
                            "servers": ["https://upload-node.123pan.com"],
                        ],
                    ]
                )
            case "/upload/v2/file/upload_complete":
                completeReached.withLock { $0 = true }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": true, "fileID": 4104],
                    ]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
            }
        }
        transport.uploadHandler = { request, bodyData, _, index, onProgress in
            let len = Int64(bodyData?.count ?? 1000)
            for fraction in [0.25, 0.5, 0.75, 1.0] {
                onProgress(fraction, Int64(Double(len) * fraction), len)
                try? await Task.sleep(for: .milliseconds(index % 2 == 0 ? 5 : 8))
            }
            return MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
        }

        let res = await client.uploadFile(
            account: account,
            localURL: fileURL,
            parentFolderID: "0",
            onProgress: { ratio, completed, total in
                progressSamples.withLock { $0.append((ratio, completed, total)) }
                if !completeReached.current {
                    preCompleteRatios.withLock { $0.append(ratio) }
                }
            }
        )
        guard case .success = res else {
            Issue.record("Expected concurrent monotonic 123Pan upload to succeed")
            return
        }
        let samples = progressSamples.current
        #expect(samples.count >= 6)
        for idx in 1..<samples.count {
            #expect(samples[idx].0 >= samples[idx - 1].0)
            #expect(samples[idx].1 >= samples[idx - 1].1)
            #expect(samples[idx].2 == fileSize)
        }
        let allPreCompleteClamped = preCompleteRatios.current.allSatisfy { $0 <= 0.99 }
        #expect(allPreCompleteClamped)
        #expect(samples.last?.0 == 1.0)
        #expect(samples.last?.1 == fileSize)

        // 2. TaskQueue.TaskItem pause/resume/cancel applies to all concurrent URLSessionTasks via LockedActiveSessionTaskBox
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CancelHookMockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let taskItem = TaskQueue.TaskItem(
            kind: .upload, title: "Multi-slice Pan123 Upload", destination: URL(string: "https://upload-node.123pan.com/upload/v2/")!)
        let onTaskCreated = CloudDriveService.makeTaskCancelBridge(for: taskItem)

        let t1 = session.dataTask(with: URL(string: "https://upload-node.123pan.com/upload/v2/file/slice?n=1")!)
        let t2 = session.dataTask(with: URL(string: "https://upload-node.123pan.com/upload/v2/file/slice?n=2")!)
        let t3 = session.dataTask(with: URL(string: "https://upload-node.123pan.com/upload/v2/file/slice?n=3")!)
        let activeTasks = [t1, t2, t3]
        for task in activeTasks {
            task.resume()
            onTaskCreated(task)
        }

        taskItem.pauseHook?()
        let allSuspended = activeTasks.allSatisfy { $0.state == .suspended }
        #expect(allSuspended)

        taskItem.resumeHook?()
        let allRunning = activeTasks.allSatisfy { $0.state == .running }
        #expect(allRunning)

        taskItem.cancelHook?()
        let allCancelled = activeTasks.allSatisfy { $0.state == .canceling || $0.state == .completed }
        #expect(allCancelled)

        let lateTask = session.dataTask(with: URL(string: "https://upload-node.123pan.com/upload/v2/file/slice?n=4")!)
        lateTask.resume()
        onTaskCreated(lateTask)
        let lateCancelled = lateTask.state == .canceling || lateTask.state == .completed
        #expect(lateCancelled)
    }

    @Test("Pan123Client coalesces concurrent slice HTTP 401 responses into a single token refresh and retries cleanly")
    func pan123ConcurrentSlice401TriggersSingleFlightRefresh() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("slice-401-refresh.bin")
        try Data((0..<6000).map { UInt8($0 & 0xFF) }).write(to: fileURL)

        let transport = MockCloudTransport()
        let secrets = InMemoryCloudSecretStore()
        let client = Pan123Client(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 2, baseDelay: 0),
            maxConcurrentSlices: 3
        )
        let account = CloudDriveAccount(
            provider: .cloud123,
            displayName: "Pan123 Slice 401",
            customBaseURL: "https://pan123.mock.test"
        )
        client.saveCredentials(clientID: "cid-slice", clientSecret: "csec-slice", accountID: account.id)
        client.saveToken(
            CloudOAuthToken(accessToken: "stale-slice-tok", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )

        let refreshCalls = LockedBox<Int>(0)
        transport.sendHandler = { request, _ in
            let url = request.url!
            switch url.path {
            case "/upload/v2/file/create":
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": [
                            "reuse": false,
                            "preuploadID": "pre-401",
                            "sliceSize": 1000,
                            "servers": ["https://upload-node.123pan.com"],
                        ],
                    ]
                )
            case "/api/v1/access_token":
                try? await Task.sleep(for: .milliseconds(30))
                let n = refreshCalls.withLock { v -> Int in
                    v += 1
                    return v
                }
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["accessToken": "fresh-slice-tok-\(n)", "expiredAt": "2030-01-01T00:00:00Z"],
                    ]
                )
            case "/upload/v2/file/upload_complete":
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh-slice-tok-1")
                return try MockCloudTransport.jsonResponse(
                    url: url,
                    object: [
                        "code": 0,
                        "message": "ok",
                        "data": ["completed": true, "fileID": 4105],
                    ]
                )
            default:
                return try MockCloudTransport.jsonResponse(url: url, statusCode: 404, object: [:])
            }
        }

        let succeededSlices = LockedBox<Int>(0)
        transport.uploadHandler = { request, _, _, _, _ in
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer stale-slice-tok" {
                try? await Task.sleep(for: .milliseconds(20))
                return MockCloudTransport.jsonResult(
                    url: request.url!,
                    statusCode: 401,
                    object: ["code": 401, "message": "token expired"]
                )
            }
            #expect(auth == "Bearer fresh-slice-tok-1")
            succeededSlices.withLock { $0 += 1 }
            return MockCloudTransport.jsonResult(url: request.url!, object: ["code": 0, "message": "ok"])
        }

        let res = await client.uploadFile(account: account, localURL: fileURL, parentFolderID: "0")
        guard case .success(let entry) = res else {
            Issue.record("Expected 123Pan upload to recover from concurrent slice 401s")
            return
        }
        #expect(entry.remoteID == "4105")
        #expect(refreshCalls.current == 1)
        #expect(succeededSlices.current == 6)
        #expect(client.loadToken(accountID: account.id)?.accessToken == "fresh-slice-tok-1")
    }

    @Test("Pan123Client.buildSliceMultipartBody produces byte-identical multipart payload with exact length")
    func pan123BuildSliceMultipartBodyByteIdentityAndExactSize() {
        let boundary = "Gotoo123Boundary-Test-1234"
        let preuploadID = "preupload-abc"
        let sliceNo = 3
        let sliceMD5 = "d41d8cd98f00b204e9800998ecf8427e"
        let sliceData = Data([0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF, 0x41, 0x42])

        let actual = Pan123Client.buildSliceMultipartBody(
            boundary: boundary,
            preuploadID: preuploadID,
            sliceNo: sliceNo,
            sliceMD5: sliceMD5,
            sliceData: sliceData
        )

        var expected = Data()
        expected.append(Data("--\(boundary)\r\n".utf8))
        expected.append(Data("Content-Disposition: form-data; name=\"preuploadID\"\r\n\r\n".utf8))
        expected.append(Data("\(preuploadID)\r\n".utf8))
        expected.append(Data("--\(boundary)\r\n".utf8))
        expected.append(Data("Content-Disposition: form-data; name=\"sliceNo\"\r\n\r\n".utf8))
        expected.append(Data("\(sliceNo)\r\n".utf8))
        expected.append(Data("--\(boundary)\r\n".utf8))
        expected.append(Data("Content-Disposition: form-data; name=\"sliceMD5\"\r\n\r\n".utf8))
        expected.append(Data("\(sliceMD5)\r\n".utf8))
        expected.append(Data("--\(boundary)\r\n".utf8))
        expected.append(Data("Content-Disposition: form-data; name=\"slice\"; filename=\"slice\"\r\n".utf8))
        expected.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        expected.append(sliceData)
        expected.append(Data("\r\n--\(boundary)--\r\n".utf8))

        #expect(actual == expected)
        #expect(actual.count == expected.count)
    }
}

private final class CountingCloudSecretStore: CloudSecretStore, Sendable {
    private let backing = InMemoryCloudSecretStore()
    private let loadCounts = LockedBox<[String: Int]>([:])

    @discardableResult
    func saveSecret(_ value: String, key: String) -> Bool {
        backing.saveSecret(value, key: key)
    }

    func loadSecret(key: String) -> String? {
        loadCounts.withLock { $0[key, default: 0] += 1 }
        return backing.loadSecret(key: key)
    }

    func deleteSecret(key: String) {
        backing.deleteSecret(key: key)
    }

    func loadCount(forKey key: String) -> Int {
        loadCounts.current[key, default: 0]
    }

    func resetCounts() {
        loadCounts.withLock { $0.removeAll() }
    }
}

private final class SharedTransferMockURLProtocol: URLProtocol, @unchecked Sendable {
    enum Action: Sendable {
        case response(statusCode: Int, headers: [String: String], body: Data)
        case hangUntilCancelled
    }

    private static let handlerBox = LockedBox<(@Sendable (URLRequest) -> Action)?>(nil)

    static func setHandler(_ handler: (@Sendable (URLRequest) -> Action)?) {
        handlerBox.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let action = Self.handlerBox.current?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch action {
        case .response(let statusCode, let headers, let body):
            let resp = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .hangUntilCancelled:
            break
        }
    }

    override func stopLoading() {}
}

private final class CancelHookMockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // Intentionally hang until TaskQueue.TaskItem.cancelHook cancels the active URLSessionTask
    }

    override func stopLoading() {}
}

private final class DNSPreFlightMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let countBox = LockedBox<Int>(0)

    static var requestCount: Int { countBox.current }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.countBox.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}
