import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("HTTP Redirect Policy Tests")
struct HTTPRedirectPolicyTests {

    private func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
    }

    private func invokeRedirect(
        delegate: any URLSessionTaskDelegate & Sendable,
        originalRequest: URLRequest,
        responseURL: URL? = nil,
        statusCode: Int,
        newRequest: URLRequest
    ) async -> URLRequest? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: originalRequest)
        let response = makeHTTPResponse(url: responseURL ?? originalRequest.url!, statusCode: statusCode)
        return await withCheckedContinuation { continuation in
            let invoked: Void? = delegate.urlSession?(
                session,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: newRequest
            ) { redirected in
                continuation.resume(returning: redirected)
            }
            if invoked == nil {
                continuation.resume(returning: nil)
            }
        }
    }

    // MARK: - HTTPRedirectPolicy Pure Helper

    @Test("Effective port defaults to 443 for https and 80 for http")
    func effectivePortDefaults() {
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "https://example.com/a")!) == 443)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "https://example.com:443/a")!) == 443)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "https://example.com:8443/a")!) == 8443)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "http://example.com/a")!) == 80)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "http://example.com:80/a")!) == 80)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "http://example.com:8080/a")!) == 8080)
        #expect(HTTPRedirectPolicy.effectivePort(for: URL(string: "ftp://example.com/a")!) == nil)
    }

    @Test("isSameOrigin normalizes trailing dots, IPv6 brackets, and zone IDs consistently with OutboundHostPolicy")
    func isSameOriginNormalizesHosts() throws {
        // Trailing dots and case normalization
        let plain = try #require(URL(string: "https://API.Example.com/v1/items"))
        let trailingDot = try #require(URL(string: "HTTPS://api.example.com.:443/v2/items"))
        let multiTrailingDots = try #require(URL(string: "https://api.example.com.../v3/items"))
        #expect(HTTPRedirectPolicy.isSameOrigin(plain, trailingDot))
        #expect(HTTPRedirectPolicy.isSameOrigin(plain, multiTrailingDots))
        #expect(CloudURLValidator.isSameOrigin(plain, trailingDot))
        #expect(CloudURLValidator.isSameOrigin(plain, multiTrailingDots))

        // IPv6 bracketed hosts with case and default port
        let ipv6Lower = try #require(URL(string: "https://[2001:db8::1]/a"))
        let ipv6UpperDefaultPort = try #require(URL(string: "https://[2001:DB8::1]:443/b"))
        let ipv6OtherPort = try #require(URL(string: "https://[2001:db8::1]:8443/b"))
        #expect(HTTPRedirectPolicy.isSameOrigin(ipv6Lower, ipv6UpperDefaultPort))
        #expect(CloudURLValidator.isSameOrigin(ipv6Lower, ipv6UpperDefaultPort))
        #expect(!HTTPRedirectPolicy.isSameOrigin(ipv6Lower, ipv6OtherPort))

        // IPv6 zone IDs are stripped consistently with OutboundHostPolicy.normalizedHost
        let ipv6Bare = try #require(URL(string: "https://[fe80::1]/a"))
        let ipv6ZoneEn0 = try #require(URL(string: "https://[fe80::1%25en0]/b"))
        let ipv6ZoneEn1 = try #require(URL(string: "https://[FE80::1%25en1]:443/c"))
        #expect(HTTPRedirectPolicy.isSameOrigin(ipv6Bare, ipv6ZoneEn0))
        #expect(HTTPRedirectPolicy.isSameOrigin(ipv6ZoneEn0, ipv6ZoneEn1))
        #expect(CloudURLValidator.isSameOrigin(ipv6Bare, ipv6ZoneEn0))

        // Hosts that normalize to empty (e.g. dots only) are never same-origin
        let dotOnly = try #require(URL(string: "https://.../a"))
        #expect(!HTTPRedirectPolicy.isSameOrigin(dotOnly, dotOnly))
        #expect(!CloudURLValidator.isSameOrigin(dotOnly, dotOnly))
    }

    @Test("HTTPRedirectPolicy.stripSensitiveHeaders and CloudURLValidator.stripAuthorizationHeaders strip sensitive headers identically")
    func stripSensitiveHeadersSharedHelper() throws {
        var request = URLRequest(url: try #require(URL(string: "https://cdn.example.com/file")))
        request.setValue("Bearer secret-token", forHTTPHeaderField: "authorization")
        request.setValue("open_platform", forHTTPHeaderField: "PLATFORM")
        request.setValue("Gotoo/1.0", forHTTPHeaderField: "User-Agent")

        var direct = request
        HTTPRedirectPolicy.stripSensitiveHeaders(from: &direct)
        #expect(direct.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(direct.value(forHTTPHeaderField: "authorization") == nil)
        #expect(direct.value(forHTTPHeaderField: "Platform") == nil)
        #expect(direct.value(forHTTPHeaderField: "PLATFORM") == nil)
        #expect(direct.value(forHTTPHeaderField: "User-Agent") == "Gotoo/1.0")

        let delegated = CloudURLValidator.stripAuthorizationHeaders(from: request)
        #expect(delegated.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(delegated.value(forHTTPHeaderField: "Platform") == nil)
        #expect(delegated.value(forHTTPHeaderField: "User-Agent") == "Gotoo/1.0")
    }

    @Test("Rejects HTTPS to HTTP downgrade redirects and non-HTTP schemes")
    func rejectsDowngradesAndNonHTTPSchemes() {
        var original = URLRequest(url: URL(string: "https://api.example.com/v1/items")!)
        original.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")

        var sameHostDowngrade = URLRequest(url: URL(string: "http://api.example.com/v1/items")!)
        sameHostDowngrade.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        #expect(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: original,
                responseURL: original.url,
                newRequest: sameHostDowngrade
            ) == nil
        )

        let crossHostDowngrade = URLRequest(url: URL(string: "http://cdn.example.com/file.bin")!)
        #expect(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: original,
                responseURL: original.url,
                newRequest: crossHostDowngrade
            ) == nil
        )

        let fileRedirect = URLRequest(url: URL(string: "file:///etc/passwd")!)
        #expect(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: original,
                responseURL: original.url,
                newRequest: fileRedirect
            ) == nil
        )

        let ftpRedirect = URLRequest(url: URL(string: "ftp://files.example.com/data")!)
        #expect(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: original,
                responseURL: original.url,
                newRequest: ftpRedirect
            ) == nil
        )

        // Chained HTTPS downgrade via responseURL even if initial request was HTTP
        let httpOriginal = URLRequest(url: URL(string: "http://example.com/start")!)
        let httpsHop = URL(string: "https://example.com/secure")!
        let httpTarget = URLRequest(url: URL(string: "http://example.com/downgraded")!)
        #expect(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: httpOriginal,
                responseURL: httpsHop,
                newRequest: httpTarget
            ) == nil
        )
    }

    @Test("Preserves Authorization and Platform on exact same-origin redirects")
    func preservesHeadersOnSameOriginRedirect() {
        var original = URLRequest(url: URL(string: "https://API.Example.com/v1/files")!)
        original.setValue("Bearer token-123", forHTTPHeaderField: "Authorization")
        original.setValue("open_platform", forHTTPHeaderField: "Platform")

        var redirected = URLRequest(url: URL(string: "HTTPS://api.example.com:443/v2/files/")!)
        redirected.setValue("Bearer token-123", forHTTPHeaderField: "Authorization")
        redirected.setValue("open_platform", forHTTPHeaderField: "Platform")
        redirected.setValue("application/json", forHTTPHeaderField: "Accept")

        let sanitized = HTTPRedirectPolicy.sanitizedRedirectRequest(
            originalRequest: original,
            responseURL: original.url,
            newRequest: redirected
        )
        #expect(sanitized != nil)
        #expect(sanitized?.value(forHTTPHeaderField: "Authorization") == "Bearer token-123")
        #expect(sanitized?.value(forHTTPHeaderField: "Platform") == "open_platform")
        #expect(sanitized?.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test("Strips Authorization and Platform case-insensitively on cross-host, cross-port, and scheme-change redirects")
    func stripsSensitiveHeadersAcrossOrigins() {
        let original = URLRequest(url: URL(string: "https://api.example.com/v1/download")!)

        // Cross-host redirect (with mixed/lowercase header casings)
        var crossHost = URLRequest(url: URL(string: "https://cdn.other.example/object/42")!)
        crossHost.setValue("Bearer secret", forHTTPHeaderField: "authorization")
        crossHost.setValue("open_platform", forHTTPHeaderField: "platform")
        crossHost.setValue("Gotoo/1.0", forHTTPHeaderField: "User-Agent")

        let sanitizedHost = HTTPRedirectPolicy.sanitizedRedirectRequest(
            originalRequest: original,
            responseURL: original.url,
            newRequest: crossHost
        )
        #expect(sanitizedHost != nil)
        #expect(sanitizedHost?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitizedHost?.value(forHTTPHeaderField: "authorization") == nil)
        #expect(sanitizedHost?.value(forHTTPHeaderField: "Platform") == nil)
        #expect(sanitizedHost?.value(forHTTPHeaderField: "platform") == nil)
        #expect(sanitizedHost?.value(forHTTPHeaderField: "User-Agent") == "Gotoo/1.0")

        // Cross-port redirect (443 -> 8443)
        var crossPort = URLRequest(url: URL(string: "https://api.example.com:8443/v1/download")!)
        crossPort.setValue("Bearer secret", forHTTPHeaderField: "AUTHORIZATION")
        crossPort.setValue("open_platform", forHTTPHeaderField: "PLATFORM")

        let sanitizedPort = HTTPRedirectPolicy.sanitizedRedirectRequest(
            originalRequest: original,
            responseURL: original.url,
            newRequest: crossPort
        )
        #expect(sanitizedPort != nil)
        #expect(sanitizedPort?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitizedPort?.value(forHTTPHeaderField: "Platform") == nil)

        // Scheme-change redirect (http -> https)
        let httpOriginal = URLRequest(url: URL(string: "http://dav.example.com/files")!)
        var httpsUpgraded = URLRequest(url: URL(string: "https://dav.example.com/files/")!)
        httpsUpgraded.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        httpsUpgraded.setValue("open_platform", forHTTPHeaderField: "Platform")

        let sanitizedUpgrade = HTTPRedirectPolicy.sanitizedRedirectRequest(
            originalRequest: httpOriginal,
            responseURL: httpOriginal.url,
            newRequest: httpsUpgraded,
            preserveOriginalAuthorizationOnSameOrigin: true
        )
        #expect(sanitizedUpgrade != nil)
        #expect(sanitizedUpgrade?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitizedUpgrade?.value(forHTTPHeaderField: "Platform") == nil)
    }

    // MARK: - CloudUploadTransferDelegate & CloudDownloadTransferDelegate

    @Test("CloudUploadTransferDelegate suppresses HTTP 308 and sanitizes 302/307 redirects")
    func cloudUploadDelegate308AndRedirects() async {
        let delegate = CloudUploadTransferDelegate(
            dnsResolver: { _ in ["93.184.216.34"] },
            onProgress: { _, _, _ in },
            completion: { _ in }
        )

        var original = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
        original.setValue("Bearer gdrive-token", forHTTPHeaderField: "Authorization")

        // HTTP 308 Resume Incomplete must return nil
        let redirect308 = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
        let result308 = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 308,
            newRequest: redirect308
        )
        #expect(result308 == nil)

        // HTTP 302 cross-origin redirect strips Authorization and Platform
        var redirect302 = URLRequest(url: URL(string: "https://storage.other-host.example/chunk")!)
        redirect302.setValue("Bearer gdrive-token", forHTTPHeaderField: "Authorization")
        redirect302.setValue("open_platform", forHTTPHeaderField: "Platform")
        let result302 = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: redirect302
        )
        #expect(result302 != nil)
        #expect(result302?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(result302?.value(forHTTPHeaderField: "Platform") == nil)

        // HTTP 307 cross-origin redirect strips Authorization
        var redirect307 = URLRequest(url: URL(string: "https://upload.other-host.example/chunk")!)
        redirect307.setValue("Bearer gdrive-token", forHTTPHeaderField: "Authorization")
        let result307 = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 307,
            newRequest: redirect307
        )
        #expect(result307 != nil)
        #expect(result307?.value(forHTTPHeaderField: "Authorization") == nil)

        // HTTP 302 HTTPS -> HTTP downgrade returns nil
        let downgrade = URLRequest(url: URL(string: "http://www.googleapis.com/upload/drive/v3/files")!)
        let resultDowngrade = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: downgrade
        )
        #expect(resultDowngrade == nil)
    }

    @Test("CloudDownloadTransferDelegate blocks downgrades and allows Pan123-style cross-host CDN redirects without auth headers")
    func cloudDownloadDelegateRedirects() async {
        let tempDest = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-dl-\(UUID().uuidString).bin")
        let delegate = CloudDownloadTransferDelegate(
            destinationURL: tempDest,
            dnsResolver: { _ in ["93.184.216.34"] },
            onProgress: { _, _, _ in },
            completion: { _ in }
        )

        let cdnOriginal = URLRequest(url: URL(string: "https://cdn.123pan.example/signed/file?sig=abc")!)
        var cdnEdge = URLRequest(url: URL(string: "https://edge-node.123pan.example/signed/file?sig=abc")!)
        cdnEdge.setValue("Bearer stale", forHTTPHeaderField: "Authorization")
        cdnEdge.setValue("open_platform", forHTTPHeaderField: "Platform")

        let allowed = await invokeRedirect(
            delegate: delegate,
            originalRequest: cdnOriginal,
            statusCode: 302,
            newRequest: cdnEdge
        )
        #expect(allowed?.url == cdnEdge.url)
        #expect(allowed?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(allowed?.value(forHTTPHeaderField: "Platform") == nil)

        let downgraded = URLRequest(url: URL(string: "http://edge-node.123pan.example/signed/file?sig=abc")!)
        let blocked = await invokeRedirect(
            delegate: delegate,
            originalRequest: cdnOriginal,
            statusCode: 302,
            newRequest: downgraded
        )
        #expect(blocked == nil)
    }

    // MARK: - WebDAVSessionDelegate & StreamingTransferDelegate

    @Test("WebDAVSessionDelegate and StreamingTransferDelegate protect Basic Auth across downgrades and cross-origin redirects")
    func webDAVDelegatesRedirectPolicy() async {
        let webdavDelegate = WebDAVSessionDelegate(host: "dav.example.com", allowInsecureTLS: false)
        let streamingDelegate = StreamingTransferDelegate(
            destinationURL: nil,
            host: "dav.example.com",
            allowInsecureTLS: false,
            onProgress: nil
        )

        var original = URLRequest(url: URL(string: "https://dav.example.com/remote.php/dav/files/alice")!)
        original.setValue("Basic YWxpY2U6c2VjcmV0", forHTTPHeaderField: "Authorization")

        let delegates: [any URLSessionTaskDelegate & Sendable] = [webdavDelegate, streamingDelegate]
        for delegate in delegates {
            // Same-origin trailing-slash redirect re-attaches Basic Auth when URLSession omits it
            let sameOrigin = URLRequest(url: URL(string: "https://dav.example.com:443/remote.php/dav/files/alice/")!)
            let sameOriginResult = await invokeRedirect(
                delegate: delegate,
                originalRequest: original,
                statusCode: 301,
                newRequest: sameOrigin
            )
            #expect(sameOriginResult?.value(forHTTPHeaderField: "Authorization") == "Basic YWxpY2U6c2VjcmV0")

            // Same-host HTTPS -> HTTP downgrade must be rejected (nil)
            let downgrade = URLRequest(url: URL(string: "http://dav.example.com/remote.php/dav/files/alice/")!)
            let downgradeResult = await invokeRedirect(
                delegate: delegate,
                originalRequest: original,
                statusCode: 302,
                newRequest: downgrade
            )
            #expect(downgradeResult == nil)

            // Same-host cross-port redirect must strip Authorization and not re-attach it
            var crossPort = URLRequest(url: URL(string: "https://dav.example.com:8443/remote.php/dav/files/alice/")!)
            crossPort.setValue("Basic YWxpY2U6c2VjcmV0", forHTTPHeaderField: "Authorization")
            let crossPortResult = await invokeRedirect(
                delegate: delegate,
                originalRequest: original,
                statusCode: 302,
                newRequest: crossPort
            )
            #expect(crossPortResult != nil)
            #expect(crossPortResult?.value(forHTTPHeaderField: "Authorization") == nil)

            // Cross-host redirect must strip Authorization and not re-attach it
            var crossHost = URLRequest(url: URL(string: "https://evil.example.com/steal")!)
            crossHost.setValue("Basic YWxpY2U6c2VjcmV0", forHTTPHeaderField: "Authorization")
            let crossHostResult = await invokeRedirect(
                delegate: delegate,
                originalRequest: original,
                statusCode: 302,
                newRequest: crossHost
            )
            #expect(crossHostResult != nil)
            #expect(crossHostResult?.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    // MARK: - Transport Session Delegate Wiring

    @Test("URLSessionCloudTransport and OpenAICompatibleProvider attach HTTPRedirectPolicyDelegate")
    func transportsAttachRedirectPolicyDelegate() {
        let transport = URLSessionCloudTransport()
        #expect(transport.sessionDelegate is HTTPRedirectPolicyDelegate)
        #expect(OpenAICompatibleProvider.httpSession.delegate is HTTPRedirectPolicyDelegate)
    }

    @Test("URLSessionCloudTransport session redirect delegate cancels redirects resolving to non-public IPs")
    func cloudTransportSessionDelegateCancelsPrivateDNSRedirects() async throws {
        let transport = URLSessionCloudTransport(
            allowedDomainSuffixes: [".123pan.com"],
            dnsResolver: { host in
                switch host {
                case "rebind.123pan.com":
                    return ["127.0.0.1"]
                case "mixed.123pan.com":
                    return ["93.184.216.34", "10.0.0.1"]
                case "edge.123pan.com":
                    return ["93.184.216.34"]
                default:
                    return ["93.184.216.34"]
                }
            }
        )
        let delegate = try #require(transport.sessionDelegate as? HTTPRedirectPolicyDelegate)
        var original = URLRequest(url: URL(string: "https://open-api.123pan.com/api/v1/user/info")!)
        original.setValue("Bearer secret-tok", forHTTPHeaderField: "Authorization")
        original.setValue("open_platform", forHTTPHeaderField: "Platform")

        let rebindResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: URLRequest(url: URL(string: "https://rebind.123pan.com/secret")!)
        )
        #expect(rebindResult == nil)

        let mixedResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: URLRequest(url: URL(string: "https://mixed.123pan.com/secret")!)
        )
        #expect(mixedResult == nil)

        let disallowedHostResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: URLRequest(url: URL(string: "https://evil.example.com/secret")!)
        )
        #expect(disallowedHostResult == nil)

        var allowedRedirect = URLRequest(url: URL(string: "https://edge.123pan.com/next")!)
        allowedRedirect.setValue("Bearer secret-tok", forHTTPHeaderField: "Authorization")
        allowedRedirect.setValue("open_platform", forHTTPHeaderField: "Platform")
        let allowedResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: original,
            statusCode: 302,
            newRequest: allowedRedirect
        )
        #expect(allowedResult?.url == allowedRedirect.url)
        #expect(allowedResult?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(allowedResult?.value(forHTTPHeaderField: "Platform") == nil)
    }
}
