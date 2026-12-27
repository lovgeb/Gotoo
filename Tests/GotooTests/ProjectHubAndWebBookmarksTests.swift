import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

private actor LinkMetadataRequestRecorder {
    private(set) var urls: [URL] = []

    func record(_ url: URL) {
        urls.append(url)
    }
}

@Suite("Project Hubs and Web Bookmarks Tests")
struct ProjectHubAndWebBookmarksTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-hub-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. ProjectHubLocationURL

    @Test("ProjectHubLocationURL makes and parses gotoo-hub:// URLs")
    func hubLocationURLRoundTrip() throws {
        let id = UUID()
        let url = ProjectHubLocationURL.make(hubID: id)
        #expect(url.scheme == ProjectHubLocationURL.scheme)
        #expect(ProjectHubLocationURL.isHubURL(url) == true)
        #expect(ProjectHubLocationURL.parse(url) == id)

        let localURL = URL(fileURLWithPath: "/tmp")
        #expect(ProjectHubLocationURL.isHubURL(localURL) == false)
        #expect(ProjectHubLocationURL.parse(localURL) == nil)
    }

    // MARK: - 2. Backward-Compatible Codable Decoding

    @Test("Legacy SavedBookmark, SavedWorkspace, and AppSettings JSON decode without migration errors")
    func legacyJSONDecodesCleanly() throws {
        let legacyBookmarkJSON = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "title": "Projects",
              "path": "/Users/test/Projects",
              "iconName": "folder.fill"
            }
            """
        let bm = try JSONDecoder().decode(SavedBookmark.self, from: Data(legacyBookmarkJSON.utf8))
        #expect(bm.title == "Projects")
        #expect(bm.path == "/Users/test/Projects")
        #expect(bm.kind == .localFolder)
        #expect(bm.isWebLink == false)
        #expect(bm.isStarred == false)
        #expect(bm.tags.isEmpty)
        #expect(bm.collectionID == nil)

        let legacyWorkspaceJSON = """
            {
              "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
              "name": "Default",
              "iconName": "square.grid.2x2",
              "tabs": [],
              "activeTabIndex": 0,
              "showSidebar": true,
              "showPreview": true,
              "createdAt": 1000,
              "updatedAt": 1000
            }
            """
        let ws = try JSONDecoder().decode(SavedWorkspace.self, from: Data(legacyWorkspaceJSON.utf8))
        #expect(ws.name == "Default")
        #expect(ws.linkedHubID == nil)

        let emptySettingsJSON = "{}"
        let settings = try JSONDecoder().decode(UserSettings.self, from: Data(emptySettingsJSON.utf8))
        #expect(settings.projectHubs.isEmpty)
        #expect(settings.bookmarkCollections.isEmpty)
        #expect(settings.showSidebar == true)
        #expect(settings.showPreview == true)
    }

    @Test("ProjectHub, ProjectHubItem, BookmarkCollection, and WebLinkMetadata round-trip through Codable")
    func projectHubAndBookmarkCodableRoundTrip() throws {
        let hubID = UUID()
        let collection = BookmarkCollection(name: "Design Docs", iconName: "folder.fill")
        let meta = WebLinkMetadata(
            urlString: "https://example.com/spec",
            title: "Design Spec",
            siteName: "Example",
            host: "example.com",
            previewImagePath: "/tmp/preview.png"
        )
        let webItem = ProjectHubItem(
            kind: .webLink,
            title: "Design Spec",
            target: "https://example.com/spec",
            isDirectory: false,
            isStarred: true,
            tags: ["spec", "ui"],
            linkMetadata: meta
        )
        let folderItem = ProjectHubItem(
            kind: .folder,
            title: "Assets",
            target: "/tmp/Assets",
            isDirectory: true
        )
        let hub = ProjectHub(
            id: hubID,
            name: "Launch Q4",
            iconName: "square.grid.2x2.fill",
            items: [webItem, folderItem]
        )
        let webBookmark = SavedBookmark(
            title: "Design Spec",
            path: "https://example.com/spec",
            iconName: "globe",
            kind: .webLink,
            webURL: "https://example.com/spec",
            collectionID: collection.id,
            isStarred: true,
            tags: ["design"],
            linkMetadata: meta
        )

        var settings = UserSettings()
        settings.projectHubs = [hub]
        settings.bookmarkCollections = [collection]
        settings.bookmarks = [webBookmark]

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)

        #expect(decoded.projectHubs.count == 1)
        #expect(decoded.projectHubs[0].id == hubID)
        #expect(decoded.projectHubs[0].items.count == 2)
        #expect(decoded.projectHubs[0].items[0].linkMetadata?.title == "Design Spec")
        #expect(decoded.bookmarkCollections.count == 1)
        #expect(decoded.bookmarkCollections[0].name == "Design Docs")
        #expect(decoded.bookmarks.count == 1)
        #expect(decoded.bookmarks[0].isWebLink == true)
        #expect(decoded.bookmarks[0].isStarred == true)
        #expect(decoded.bookmarks[0].collectionID == collection.id)
    }

    // MARK: - 3. Classification & Filtering

    @Test("ProjectHubItem.from classifies folders, images, documents, files, and web links accurately")
    func itemKindClassificationAndCategoryFiltering() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderURL = dir.appendingPathComponent("Design", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let webURL = URL(string: "https://developer.apple.com/documentation/appkit")!
        let imageURL = dir.appendingPathComponent("hero.png")
        let docURL = dir.appendingPathComponent("roadmap.pdf")
        let codeURL = dir.appendingPathComponent("App.swift")

        let webItem = try #require(ProjectHubItem.from(url: webURL))
        let imageItem = try #require(ProjectHubItem.from(url: imageURL))
        let docItem = try #require(ProjectHubItem.from(url: docURL))
        let codeItem = try #require(ProjectHubItem.from(url: codeURL))
        let folderItem = try #require(ProjectHubItem.from(url: folderURL))

        #expect(webItem.kind == .webLink)
        #expect(imageItem.kind == .image)
        #expect(docItem.kind == .document)
        #expect(codeItem.kind == .file)
        #expect(folderItem.kind == .folder)

        let items = [folderItem, imageItem, docItem, codeItem, webItem]

        #expect(items.filter { ProjectHubCategoryFilter.all.matches($0) }.count == 5)
        #expect(items.filter { ProjectHubCategoryFilter.folders.matches($0) }.count == 1)
        #expect(items.filter { ProjectHubCategoryFilter.images.matches($0) }.count == 1)
        #expect(items.filter { ProjectHubCategoryFilter.documents.matches($0) }.count == 1)
        #expect(items.filter { ProjectHubCategoryFilter.files.matches($0) }.count == 3)
        #expect(items.filter { ProjectHubCategoryFilter.links.matches($0) }.count == 1)
    }

    // MARK: - 4. ClipboardService Web URL Extraction & PasteRoutingService

    @MainActor
    @Test("ClipboardService detects web URLs and PasteRoutingService routes them to hubs and bookmarks")
    func clipboardWebURLsAndPasteRouting() {
        let extracted = ClipboardService.extractWebURLs(
            from: "https://apple.com\nhttps://swift.org/documentation/"
        )
        #expect(extracted.count == 2)
        #expect(extracted[0].host == "apple.com")
        #expect(extracted[1].host == "swift.org")

        #expect(ClipboardService.extractWebURLs(from: "hello world not a url").isEmpty)
        #expect(ClipboardService.extractWebURLs(from: "ftp://example.com/file").isEmpty)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let service = ClipboardService(pasteboard: pb)
        pb.clearContents()
        pb.setString("https://swift.org", forType: .URL)

        let payload = service.readPayload()
        #expect(payload == .urls([URL(string: "https://swift.org")!]))
        #expect(service.hasPasteableContent == true)

        let hubID = UUID()
        let hubPlan = PasteRoutingService.plan(
            payload: payload,
            destination: .projectHub(hubID: hubID),
            mode: .copy
        )
        #expect(hubPlan == .execute([.pinURLsToProjectHub(hubID: hubID, urls: [URL(string: "https://swift.org")!])]))

        let collectionID = UUID()
        let bookmarkPlan = PasteRoutingService.plan(
            payload: payload,
            destination: .bookmarkCollection(collectionID: collectionID),
            mode: .copy
        )
        #expect(
            bookmarkPlan
                == .execute([.addWebBookmarks(urls: [URL(string: "https://swift.org")!], collectionID: collectionID)])
        )

        let localDir = URL(fileURLWithPath: "/tmp")
        let localPlan = PasteRoutingService.plan(
            payload: payload,
            destination: .local(directory: localDir),
            mode: .copy
        )
        #expect(localPlan == .blocked(.noSupportedSources))

        pb.clearContents()
        pb.setString("https://swift.org", forType: .string)
        let textPayload = service.readPayload()
        #expect(textPayload == .plainText("https://swift.org"))
        #expect(
            PasteRoutingService.plan(payload: textPayload, destination: .projectHub(hubID: hubID), mode: .copy)
                == .execute([.pinURLsToProjectHub(hubID: hubID, urls: [URL(string: "https://swift.org")!])])
        )
        #expect(
            PasteRoutingService.plan(payload: textPayload, destination: .bookmarkCollection(collectionID: collectionID), mode: .copy)
                == .execute([.addWebBookmarks(urls: [URL(string: "https://swift.org")!], collectionID: collectionID)])
        )
    }

    // MARK: - 5. LinkMetadataService HTML Parsing & Offline Cache

    @Test("LinkMetadataService parses HTML title/OpenGraph metadata and falls back cleanly when offline")
    func linkMetadataParsingAndOfflineFallback() async throws {
        let baseURL = URL(string: "https://example.org/docs/guide")!
        let html = """
            <html>
              <head>
                <title>Fallback &amp; Title</title>
                <meta property="og:title" content="Gotoo &amp; Friends &quot;Guide&quot;" />
                <meta property="og:site_name" content="Example Docs" />
                <meta property="og:image" content="/assets/og-card.png" />
              </head>
              <body>Hello</body>
            </html>
            """
        let parsed = LinkMetadataService.parseHTMLMetadata(html, baseURL: baseURL)
        #expect(parsed.title == "Gotoo & Friends \"Guide\"")
        #expect(parsed.siteName == "Example Docs")
        #expect(parsed.imageURL?.absoluteString == "https://example.org/assets/og-card.png")

        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let metadataService = LinkMetadataService(cacheDirectory: cacheDir)
        let offline = await metadataService.fetchMetadata(for: baseURL, allowNetwork: false)
        #expect(offline.displayDomain == "example.org")
        #expect(offline.displayTitle == "example.org")
    }

    private static func makeHTTPResponse(
        url: URL,
        statusCode: Int,
        contentType: String? = nil
    ) -> HTTPURLResponse {
        var headers: [String: String] = [:]
        if let contentType {
            headers["Content-Type"] = contentType
        }
        return HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers.isEmpty ? nil : headers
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
        let response = Self.makeHTTPResponse(url: responseURL ?? originalRequest.url!, statusCode: statusCode)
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

    @Test("LinkMetadataService blocks loopback, link-local, RFC1918, CGNAT, private IPv6, and DNS-rebound hosts without network I/O")
    func linkMetadataBlocksForbiddenHostsAndDNSRebinding() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let recorder = LinkMetadataRequestRecorder()
        let stubDNS: CloudURLValidator.DNSResolver = { host in
            switch host {
            case "rebind.example.org":
                return ["127.0.0.1"]
            case "mixed.example.org":
                return ["93.184.216.34", "10.0.0.1"]
            case "example.org":
                return ["93.184.216.34"]
            default:
                return ["93.184.216.34"]
            }
        }

        let service = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                if let url = request.url {
                    await recorder.record(url)
                }
                let html = "<html><head><title>Secret Internal Page</title></head></html>"
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/html; charset=utf-8"]
                )!
                return (Data(html.utf8), response)
            }
        )

        let forbiddenURLs = [
            "http://127.0.0.1:8080/admin",
            "http://localhost:3000/dashboard",
            "http://[::1]:8080/status",
            "http://169.254.169.254/latest/meta-data/",
            "http://[fe80::1]/status",
            "http://10.0.0.1/internal",
            "http://172.16.0.1/internal",
            "http://192.168.1.1/router",
            "http://100.64.0.1/cgnat",
            "http://[fd00::1]/private",
            "https://rebind.example.org/secret",
            "https://mixed.example.org/secret",
        ]

        for raw in forbiddenURLs {
            let url = try #require(URL(string: raw))
            #expect(LinkMetadataService.isSupportedWebURL(url) == true)
            let metadata = await service.fetchMetadata(for: url)
            #expect(metadata.fetchedAt == nil)
            #expect(metadata.title == url.host)
        }

        let requestedURLs = await recorder.urls
        #expect(requestedURLs.isEmpty)
    }

    @Test("LinkMetadataService default session attaches HTTPRedirectPolicyDelegate and blocks SSRF and downgrade redirects")
    func linkMetadataSessionDelegateBlocksUnsafeRedirects() async throws {
        let stubDNS: CloudURLValidator.DNSResolver = { host in
            switch host {
            case "rebind.example.org":
                return ["127.0.0.1"]
            case "mixed.example.org":
                return ["93.184.216.34", "192.168.1.5"]
            case "example.org", "cdn.example.org":
                return ["93.184.216.34"]
            default:
                return ["93.184.216.34"]
            }
        }

        let session = LinkMetadataService.makeSession(dnsResolver: stubDNS)
        defer { session.finishTasksAndInvalidate() }
        let delegate = try #require(session.delegate as? HTTPRedirectPolicyDelegate)

        let httpsOriginal = URLRequest(url: URL(string: "https://example.org/start")!)

        // Blocked: 3xx redirects to loopback, link-local, RFC1918, DNS-rebound, HTTPS->HTTP downgrade, non-HTTP(S)
        let blockedTargets = [
            "https://127.0.0.1/admin",
            "https://169.254.169.254/latest/meta-data/",
            "https://10.0.0.1/internal",
            "https://rebind.example.org/secret",
            "https://mixed.example.org/secret",
            "http://example.org/downgraded",
            "file:///etc/passwd",
        ]
        for target in blockedTargets {
            let targetURL = try #require(URL(string: target))
            let redirected = await invokeRedirect(
                delegate: delegate,
                originalRequest: httpsOriginal,
                statusCode: 302,
                newRequest: URLRequest(url: targetURL)
            )
            #expect(redirected == nil)
        }

        // Allowed: public HTTPS -> HTTPS redirect
        let allowedHTTPS = URLRequest(url: URL(string: "https://cdn.example.org/final")!)
        let allowedHTTPSResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: httpsOriginal,
            statusCode: 302,
            newRequest: allowedHTTPS
        )
        #expect(allowedHTTPSResult?.url == allowedHTTPS.url)

        // Allowed: public HTTP -> HTTPS upgrade redirect
        let httpOriginal = URLRequest(url: URL(string: "http://example.org/start")!)
        let upgradedHTTPS = URLRequest(url: URL(string: "https://example.org/final")!)
        let upgradedResult = await invokeRedirect(
            delegate: delegate,
            originalRequest: httpOriginal,
            statusCode: 301,
            newRequest: upgradedHTTPS
        )
        #expect(upgradedResult?.url == upgradedHTTPS.url)
    }

    @Test("LinkMetadataService blocks internal og:image URLs, non-image Content-Types, and non-allowlisted extensions while caching public pages")
    func linkMetadataPreviewImageValidationAndPublicCaching() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let stubDNS: CloudURLValidator.DNSResolver = { host in
            switch host {
            case "rebind.example.org":
                return ["10.0.0.5"]
            case "example.org", "cdn.example.org":
                return ["93.184.216.34"]
            default:
                return ["93.184.216.34"]
            }
        }

        // 1. Internal & DNS-rebound og:image URLs are skipped without network I/O while page metadata caches
        let internalImageRecorder = LinkMetadataRequestRecorder()
        let articleURL = try #require(URL(string: "https://example.org/article-internal-image"))
        let rebindImageArticleURL = try #require(URL(string: "https://example.org/article-rebind-image"))
        let internalImageService = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                await internalImageRecorder.record(url)
                let imageTarget =
                    url == rebindImageArticleURL
                    ? "https://rebind.example.org/pic.png"
                    : "http://169.254.169.254/latest/meta-data/"
                let html = """
                    <html>
                      <head>
                        <meta property="og:title" content="Public Article" />
                        <meta property="og:site_name" content="Example" />
                        <meta property="og:image" content="\(imageTarget)" />
                      </head>
                    </html>
                    """
                let response = Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html; charset=utf-8")
                return (Data(html.utf8), response)
            }
        )
        let articleMeta = await internalImageService.fetchMetadata(for: articleURL)
        #expect(articleMeta.title == "Public Article")
        #expect(articleMeta.siteName == "Example")
        #expect(articleMeta.previewImagePath == nil)
        #expect(articleMeta.fetchedAt != nil)

        let rebindImageMeta = await internalImageService.fetchMetadata(for: rebindImageArticleURL)
        #expect(rebindImageMeta.title == "Public Article")
        #expect(rebindImageMeta.previewImagePath == nil)
        #expect(rebindImageMeta.fetchedAt != nil)

        let internalImageRequested = await internalImageRecorder.urls
        #expect(internalImageRequested == [articleURL, rebindImageArticleURL])

        // 2. Non-image Content-Type preview response is rejected
        let nonImageURL = try #require(URL(string: "https://example.org/article-non-image"))
        let fakeImageURL = try #require(URL(string: "https://cdn.example.org/not-an-image.png"))
        let nonImageService = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                if url == nonImageURL {
                    let html = """
                        <html><head>
                          <meta property="og:title" content="Text Preview" />
                          <meta property="og:image" content="\(fakeImageURL.absoluteString)" />
                        </head></html>
                        """
                    return (Data(html.utf8), Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html"))
                }
                return (Data("<html>not an image</html>".utf8), Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html; charset=utf-8"))
            }
        )
        let nonImageMeta = await nonImageService.fetchMetadata(for: nonImageURL)
        #expect(nonImageMeta.title == "Text Preview")
        #expect(nonImageMeta.previewImagePath == nil)

        // 3. Valid public page + image/png with non-allowlisted extension (.php) defaults to .img
        let phpExtPageURL = try #require(URL(string: "https://example.org/article-php-ext"))
        let phpImageURL = try #require(URL(string: "https://cdn.example.org/render.php"))
        let samplePNGBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let phpExtService = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                if url == phpExtPageURL {
                    let html = """
                        <html><head>
                          <meta property="og:title" content="PHP Rendered Image" />
                          <meta property="og:image" content="\(phpImageURL.absoluteString)" />
                        </head></html>
                        """
                    return (Data(html.utf8), Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html"))
                }
                return (samplePNGBytes, Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "image/png; charset=binary"))
            }
        )
        let phpExtMeta = await phpExtService.fetchMetadata(for: phpExtPageURL)
        let phpPreviewPath = try #require(phpExtMeta.previewImagePath)
        #expect(phpPreviewPath.hasSuffix(".img"))
        #expect(FileManager.default.fileExists(atPath: phpPreviewPath))

        // 4. Valid public page + allowlisted .png extension caches metadata and .png preview
        let publicPageURL = try #require(URL(string: "https://example.org/article-public"))
        let publicImageURL = try #require(URL(string: "https://cdn.example.org/card.png"))
        let publicService = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                if url == publicPageURL {
                    let html = """
                        <html><head>
                          <meta property="og:title" content="Public Page" />
                          <meta property="og:site_name" content="Example Site" />
                          <meta property="og:image" content="\(publicImageURL.absoluteString)" />
                        </head></html>
                        """
                    return (Data(html.utf8), Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html"))
                }
                return (samplePNGBytes, Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "image/png"))
            }
        )
        let publicMeta = await publicService.fetchMetadata(for: publicPageURL)
        #expect(publicMeta.title == "Public Page")
        #expect(publicMeta.siteName == "Example Site")
        let publicPreviewPath = try #require(publicMeta.previewImagePath)
        #expect(publicPreviewPath.hasSuffix(".png"))
        #expect(FileManager.default.fileExists(atPath: publicPreviewPath))

        // 5. Blocked 3xx response returned directly is not cached, and allowLoopbackForTesting enables loopback in tests
        let redirectStatusURL = try #require(URL(string: "https://example.org/blocked-redirect"))
        let redirectStatusService = LinkMetadataService(
            cacheDirectory: cacheDir,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                return (Data("<html><head><title>Redirect Body</title></head></html>".utf8), Self.makeHTTPResponse(url: url, statusCode: 302))
            }
        )
        let redirectMeta = await redirectStatusService.fetchMetadata(for: redirectStatusURL)
        #expect(redirectMeta.fetchedAt == nil)
        #expect(redirectMeta.title == "example.org")

        let loopbackURL = try #require(URL(string: "http://127.0.0.1:8080/local-test"))
        let loopbackService = LinkMetadataService(
            cacheDirectory: cacheDir,
            allowLoopbackForTesting: true,
            dnsResolver: stubDNS,
            fetcher: { request in
                let url = request.url!
                let html = "<html><head><title>Local Test Server</title></head></html>"
                return (Data(html.utf8), Self.makeHTTPResponse(url: url, statusCode: 200, contentType: "text/html"))
            }
        )
        let loopbackMeta = await loopbackService.fetchMetadata(for: loopbackURL)
        #expect(loopbackMeta.title == "Local Test Server")
        #expect(loopbackMeta.fetchedAt != nil)
    }

    // MARK: - 6. Non-Destructive Pinning, Offline Badges, and Opt-In Sidebar Section

    @MainActor
    @Test("Pinning to a Project Hub does not move source files and sidebar hides Projects section when empty")
    func nonDestructivePinningAndOptInSidebar() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subFolder = dir.appendingPathComponent("ReferenceFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        let sampleFile = dir.appendingPathComponent("notes.txt")
        try "hello".write(to: sampleFile, atomically: true, encoding: .utf8)
        let missingExternalFile = dir.appendingPathComponent("unmounted-drive/report.pdf")
        let webURL = URL(string: "https://swift.org")!

        let state = AppState.shared
        let originalHubs = state.settings.projectHubs
        defer {
            state.updateSettings { $0.projectHubs = originalHubs }
            state.rebuildSidebarNodes()
        }

        state.updateSettings { $0.projectHubs = [] }
        state.rebuildSidebarNodes()
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-hub" }) == false)

        let hub = state.createProjectHub(name: "Unit Test Hub")
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-hub" }) == true)

        let pinned = state.pinURLs([subFolder, sampleFile, missingExternalFile, webURL], toHub: hub.id)
        #expect(pinned.count == 4)

        // Source files remain untouched on disk
        #expect(FileManager.default.fileExists(atPath: subFolder.path) == true)
        #expect(FileManager.default.fileExists(atPath: sampleFile.path) == true)
        #expect(try String(contentsOf: sampleFile, encoding: .utf8) == "hello")

        let updatedHub = try #require(state.projectHub(id: hub.id))
        let offlineItem = try #require(updatedHub.items.first(where: { $0.target == missingExternalFile.standardizedFileURL.path }))
        #expect(offlineItem.isAvailableLocally == false)
        let onlineItem = try #require(updatedHub.items.first(where: { $0.target == sampleFile.standardizedFileURL.path }))
        #expect(onlineItem.isAvailableLocally == true)
    }

    // MARK: - 7. ProjectHubView Filtering & Stroke Guardrails

    @MainActor
    @Test("ProjectHubView respects hairline border width and filters items by category and query")
    func projectHubViewFilteringAndBorderGuardrail() {
        let hub = ProjectHub(
            name: "Alpha",
            items: [
                ProjectHubItem(kind: .folder, title: "Sources", target: "/tmp/Sources", isDirectory: true),
                ProjectHubItem(kind: .webLink, title: "Swift Docs", target: "https://swift.org", isDirectory: false),
                ProjectHubItem(kind: .image, title: "Mockup.png", target: "/tmp/Mockup.png", isDirectory: false),
            ]
        )

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        view.update(hub: hub)
        #expect(view.displayedItemsForTesting.count == 3)

        view.setCategoryFilter(.links)
        #expect(view.displayedItemsForTesting.count == 1)
        #expect(view.displayedItemsForTesting[0].kind == .webLink)

        view.setCategoryFilter(.all)
        view.setInlineFilter("mockup")
        #expect(view.displayedItemsForTesting.count == 1)
        #expect(view.displayedItemsForTesting[0].title == "Mockup.png")

        let expectedBorder =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline
        #expect(view.cardBorderWidthForTesting == expectedBorder)
    }
}
