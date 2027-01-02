import AppKit
import Foundation
import Testing
import os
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

    // MARK: - 8. Backward-Compatible ProjectHub & ProjectHubItem Codable Fields

    @Test("Legacy ProjectHub and ProjectHubItem JSON decode cleanly and new fields round-trip")
    func projectHubAndItemNewFieldsBackwardCompatibility() throws {
        let legacyJSON = """
            {
              "id": "22222222-3333-4444-5555-666666666666",
              "name": "Legacy Hub",
              "iconName": "folder.fill",
              "items": [
                {
                  "id": "33333333-4444-5555-6666-777777777777",
                  "kind": "folder",
                  "title": "Docs",
                  "target": "/tmp/Docs",
                  "isDirectory": true,
                  "isStarred": false,
                  "tags": []
                }
              ],
              "createdAt": 1000,
              "updatedAt": 1000
            }
            """
        let decodedLegacy = try JSONDecoder().decode(ProjectHub.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.isArchived == false)
        #expect(decodedLegacy.archivedAt == nil)
        #expect(decodedLegacy.items.count == 1)
        #expect(decodedLegacy.items[0].volumeUUID == nil)
        #expect(decodedLegacy.items[0].volumeName == nil)
        #expect(decodedLegacy.items[0].pinnedSlot == nil)
        #expect(decodedLegacy.items[0].bookmarkData == nil)

        let bookmark = Data([0x01, 0x02, 0x03, 0x04])
        let archivedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let richItem = ProjectHubItem(
            kind: .document,
            title: "Spec.pdf",
            target: "/Volumes/StudioSSD/Spec.pdf",
            isDirectory: false,
            volumeUUID: "VOL-UUID-1234",
            volumeName: "StudioSSD",
            pinnedSlot: 2,
            bookmarkData: bookmark
        )
        let richHub = ProjectHub(
            name: "Shipped Hub",
            items: [richItem],
            isArchived: true,
            archivedAt: archivedDate
        )
        let encoded = try JSONEncoder().encode(richHub)
        let decoded = try JSONDecoder().decode(ProjectHub.self, from: encoded)
        #expect(decoded.isArchived == true)
        #expect(decoded.archivedAt == archivedDate)
        #expect(decoded.items[0].volumeUUID == "VOL-UUID-1234")
        #expect(decoded.items[0].volumeName == "StudioSSD")
        #expect(decoded.items[0].pinnedSlot == 2)
        #expect(decoded.items[0].bookmarkData == bookmark)
    }

    // MARK: - 9. Three-State Availability Classification

    @Test("ProjectHubItem distinguishes available, disconnected external drive, and moved file on mounted volume")
    func threeStateAvailabilityClassification() {
        let mountedInternal = ProjectHubMountedVolumeSnapshot(uuid: "INTERNAL-UUID", name: "Macintosh HD", path: "/")
        let mountedExternal = ProjectHubMountedVolumeSnapshot(uuid: "EXTERNAL-UUID", name: "BackupSSD", path: "/Volumes/BackupSSD")

        let externalItem = ProjectHubItem(
            kind: .document,
            title: "Budget.pdf",
            target: "/Volumes/BackupSSD/Budget.pdf",
            isDirectory: false,
            volumeUUID: "EXTERNAL-UUID",
            volumeName: "BackupSSD"
        )

        // 1. Present on disk -> .available
        let availableState = externalItem.resolveAvailability(
            mountedVolumes: [mountedInternal, mountedExternal],
            fileExists: { $0 == "/Volumes/BackupSSD/Budget.pdf" }
        )
        #expect(availableState == .available)

        // 2. Volume UUID not mounted -> .driveDisconnected(volumeName: "BackupSSD")
        let disconnectedState = externalItem.resolveAvailability(
            mountedVolumes: [mountedInternal],
            fileExists: { _ in false }
        )
        #expect(disconnectedState == .driveDisconnected(volumeName: "BackupSSD"))

        // 3. Volume UUID IS mounted, but file missing -> .missingMoved
        let movedState = externalItem.resolveAvailability(
            mountedVolumes: [mountedInternal, mountedExternal],
            fileExists: { _ in false }
        )
        #expect(movedState == .missingMoved)

        // 4. Web links always remain .available
        let webItem = ProjectHubItem(kind: .webLink, title: "Docs", target: "https://swift.org", isDirectory: false)
        #expect(webItem.resolveAvailability(mountedVolumes: [], fileExists: { _ in false }) == .available)
    }

    // MARK: - 10. Bounded ProjectHubActivityScanner

    @Test("ProjectHubActivityScanner enumerates local folders newest-first with depth, skip-dir, and file-cap bounds")
    func activityScannerBoundedEnumeration() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let olderFile = root.appendingPathComponent("older.txt")
        let newerFile = root.appendingPathComponent("nested/newer.md")
        let tooDeepFile = root.appendingPathComponent("a/b/c/d/e/too-deep.txt")
        let gitIgnoredFile = root.appendingPathComponent(".git/config")
        let nodeModulesFile = root.appendingPathComponent("node_modules/pkg/index.js")
        let buildDirFile = root.appendingPathComponent(".build/debug/artifact.txt")

        let fm = FileManager.default
        try fm.createDirectory(at: newerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: tooDeepFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: gitIgnoredFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: nodeModulesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: buildDirFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        try "old".write(to: olderFile, atomically: true, encoding: .utf8)
        try "new".write(to: newerFile, atomically: true, encoding: .utf8)
        try "deep".write(to: tooDeepFile, atomically: true, encoding: .utf8)
        try "git".write(to: gitIgnoredFile, atomically: true, encoding: .utf8)
        try "nm".write(to: nodeModulesFile, atomically: true, encoding: .utf8)
        try "build".write(to: buildDirFile, atomically: true, encoding: .utf8)

        let olderDate = Date(timeIntervalSinceNow: -600)
        let newerDate = Date(timeIntervalSinceNow: -10)
        try fm.setAttributes([.modificationDate: olderDate], ofItemAtPath: olderFile.path)
        try fm.setAttributes([.modificationDate: newerDate], ofItemAtPath: newerFile.path)

        let scanner = ProjectHubActivityScanner()
        let webURL = try #require(URL(string: "https://example.com/ignored"))
        let scanned = await scanner.scan(folderURLs: [root, webURL], maxDepth: 4, maxFilesPerFolder: 1_500, maxResults: 20)

        let names = scanned.map(\.fileName)
        #expect(names == ["newer.md", "older.txt"])
        #expect(!names.contains("too-deep.txt"))
        #expect(!names.contains("config"))
        #expect(!names.contains("index.js"))
        #expect(!names.contains("artifact.txt"))

        // Verify per-folder file cap
        let capped = await scanner.scan(folderURLs: [root], maxDepth: 4, maxFilesPerFolder: 1, maxResults: 20)
        #expect(capped.count == 1)
    }

    // MARK: - 11. AppState Relink, Pin Slots, and Archive/Restore Mutations

    @MainActor
    @Test("AppState supports relinkItem, 6-slot pinning, and non-destructive archive/restore sidebar filtering")
    func appStateRelinkPinAndArchiveRestore() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        let relocatedFile = dir.appendingPathComponent("alpha-renamed.txt")
        try "a".write(to: fileA, atomically: true, encoding: .utf8)
        try "b".write(to: fileB, atomically: true, encoding: .utf8)
        try "a2".write(to: relocatedFile, atomically: true, encoding: .utf8)

        let state = AppState.shared
        let originalHubs = state.settings.projectHubs
        defer {
            state.updateSettings { $0.projectHubs = originalHubs }
            state.rebuildSidebarNodes()
        }

        state.updateSettings { $0.projectHubs = [] }
        state.rebuildSidebarNodes()

        let hub = state.createProjectHub(name: "Release Hub")
        let pinnedItems = state.pinURLs([fileA, fileB], toHub: hub.id)
        #expect(pinnedItems.count == 2)
        let itemA = pinnedItems[0]
        let itemB = pinnedItems[1]

        // Pin to top slots and swap
        state.setPinnedSlot(1, forItemID: itemA.id, inHub: hub.id)
        state.setPinnedSlot(2, forItemID: itemB.id, inHub: hub.id)
        var updated = try #require(state.projectHub(id: hub.id))
        #expect(updated.pinnedItem(forSlot: 1)?.id == itemA.id)
        #expect(updated.pinnedItem(forSlot: 2)?.id == itemB.id)

        state.setPinnedSlot(1, forItemID: itemB.id, inHub: hub.id)
        updated = try #require(state.projectHub(id: hub.id))
        #expect(updated.pinnedItem(forSlot: 1)?.id == itemB.id)
        #expect(updated.pinnedItem(forSlot: 2)?.id == itemA.id)

        // Relink itemA to relocatedFile
        state.relinkItem(itemID: itemA.id, inHub: hub.id, to: relocatedFile)
        updated = try #require(state.projectHub(id: hub.id))
        let relinkedA = try #require(updated.items.first(where: { $0.id == itemA.id }))
        #expect(relinkedA.target == relocatedFile.standardizedFileURL.path)
        #expect(relinkedA.title == "alpha-renamed.txt")

        // Archive hub -> moves from sec-hub to sec-hub-archived without deleting disk files
        state.archiveProjectHub(id: hub.id)
        let archivedHub = try #require(state.projectHub(id: hub.id))
        #expect(archivedHub.isArchived == true)
        #expect(archivedHub.archivedAt != nil)
        #expect(FileManager.default.fileExists(atPath: relocatedFile.path) == true)
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-hub" }) == false)
        let archivedSection = try #require(state.sidebarNodes.first(where: { $0.id == "sec-hub-archived" }))
        #expect(archivedSection.children.contains(where: { $0.projectHubID == hub.id }) == true)

        // Restore hub -> returns to sec-hub with items & pinned slots intact
        state.restoreProjectHub(id: hub.id)
        let restoredHub = try #require(state.projectHub(id: hub.id))
        #expect(restoredHub.isArchived == false)
        #expect(restoredHub.archivedAt == nil)
        #expect(restoredHub.pinnedItem(forSlot: 1)?.id == itemB.id)
        #expect(restoredHub.pinnedItem(forSlot: 2)?.id == itemA.id)
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-hub" }) == true)
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-hub-archived" }) == false)
    }

    // MARK: - 12. ProjectHubView Pinned Strip, Contextual Shortcuts, Repair States, and Activity Rail

    @MainActor
    @Test("ProjectHubView renders repair states, pinned strip shortcuts with fallback, and responsive Changed Lately rail")
    func projectHubViewRepairPinsAndActivityRail() async throws {
        _ = NSApplication.shared

        let unpluggedItem = ProjectHubItem(
            kind: .document,
            title: "Archive.pdf",
            target: "/Volumes/StudioSSD/Archive.pdf",
            isDirectory: false,
            volumeUUID: "UNPLUGGED-VOL-UUID",
            volumeName: "StudioSSD"
        )
        let movedItem = ProjectHubItem(
            kind: .document,
            title: "Spec.md",
            target: "/tmp/gotoo-nonexistent-\(UUID().uuidString)/Spec.md",
            isDirectory: false,
            volumeUUID: "MOUNTED-VOL-UUID",
            volumeName: "Macintosh HD",
            pinnedSlot: 1
        )
        let hub = ProjectHub(name: "Daily Work", items: [unpluggedItem, movedItem])

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 820, height: 540))
        view.mountedVolumeSnapshotsOverrideForTesting = [
            ProjectHubMountedVolumeSnapshot(uuid: "MOUNTED-VOL-UUID", name: "Macintosh HD", path: "/")
        ]
        var openedIDs: [UUID] = []
        var locatedIDs: [UUID] = []
        view.onOpenItem = { openedIDs.append($0.id) }
        view.onLocateItem = { itemID, _ in locatedIDs.append(itemID) }

        view.update(hub: hub)
        await waitForActivityScanCompletion(in: view)
        view.layoutSubtreeIfNeeded()

        // Docked rail at >= 720pt
        #expect(view.isActivityRailDockedForTesting == true)
        #expect(view.isActivityToggleButtonVisibleForTesting == false)

        // Collapses to toggle button below 720pt
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 540)
        view.layoutSubtreeIfNeeded()
        #expect(view.isActivityRailDockedForTesting == false)
        #expect(view.isActivityToggleButtonVisibleForTesting == true)

        // Verify repair states on cards
        let unpluggedCard = try #require(view.itemCardViewsForTesting.first(where: { $0.item.id == unpluggedItem.id }))
        #expect(unpluggedCard.availabilityForTesting == .driveDisconnected(volumeName: "StudioSSD"))
        #expect(unpluggedCard.offlineBadgeLabelForTesting.stringValue.contains("StudioSSD"))
        #expect(unpluggedCard.locateButtonForTesting.isHidden == true)

        let movedCard = try #require(view.itemCardViewsForTesting.first(where: { $0.item.id == movedItem.id }))
        #expect(movedCard.availabilityForTesting == .missingMoved)
        #expect(movedCard.locateButtonForTesting.isHidden == false)
        movedCard.locateButtonForTesting.performClick(nil)
        #expect(locatedIDs == [movedItem.id])

        // Verify Pinned strip and contextual Ctrl+Opt+1..6 dispatch + empty slot fallback
        #expect(view.pinnedChipViewsForTesting.count == 1)
        #expect(view.pinnedChipViewsForTesting[0].shortcutBadgeLabelForTesting.stringValue == "⌃⌥1")

        let slot1Event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "1",
                charactersIgnoringModifiers: "1",
                isARepeat: false,
                keyCode: 18
            )
        )
        #expect(view.performKeyEquivalent(with: slot1Event) == true)
        #expect(openedIDs == [movedItem.id])

        let slot6Event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "6",
                charactersIgnoringModifiers: "6",
                isARepeat: false,
                keyCode: 22
            )
        )
        #expect(view.performKeyEquivalent(with: slot6Event) == false)

        view.stopActivityMonitoring()
        #expect(view.activeFolderWatcherCountForTesting == 0)
    }

    // MARK: - 13. Explicit ProjectHubActivityRailState Modeling & Volume Rescans

    @MainActor
    private func waitForActivityScanCompletion(
        in view: ProjectHubView,
        maxAttempts: Int = 100
    ) async {
        for _ in 0..<maxAttempts {
            if !view.isAvailabilityRefreshInFlightForTesting && !view.isActivityScanInFlightForTesting && view.activityRailState != .loading {
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    @Test("ProjectHubView classifies empty, non-folder, missing folder, and offline volume activity rail states")
    func projectHubActivityRailStateClassification() async {
        _ = NSApplication.shared

        let mountedInternal = ProjectHubMountedVolumeSnapshot(uuid: "INTERNAL-UUID", name: "Macintosh HD", path: "/")
        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 820, height: 540))
        view.mountedVolumeSnapshotsOverrideForTesting = [mountedInternal]
        defer { view.stopActivityMonitoring() }

        // 1. Empty hub -> immediate .noLocalFolders
        let emptyHub = ProjectHub(name: "Empty Hub", items: [])
        view.update(hub: emptyHub)
        #expect(view.activityRailState == .noLocalFolders)
        #expect(view.activityRailViewForTesting.stateForTesting == .noLocalFolders)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .noLocalFolders)
        )

        // 2. Non-folder hub (pinned files, remote folder, web link) -> immediate .nonFolderItemsOnly
        let nonFolderHub = ProjectHub(
            name: "Links & Files",
            items: [
                ProjectHubItem(kind: .document, title: "Notes.md", target: "/tmp/Notes.md", isDirectory: false),
                ProjectHubItem(kind: .remoteItem, title: "Server Share", target: "sftp://example.com/share", isDirectory: true),
                ProjectHubItem(kind: .webLink, title: "Swift Docs", target: "https://swift.org", isDirectory: false),
            ]
        )
        view.update(hub: nonFolderHub)
        #expect(view.activityRailState == .nonFolderItemsOnly)
        #expect(view.activityRailViewForTesting.stateForTesting == .nonFolderItemsOnly)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .nonFolderItemsOnly)
        )
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                != ProjectHubActivityRailView.statusMessage(for: .noLocalFolders)
        )
        await waitForActivityScanCompletion(in: view)

        // 3. Missing/moved local folder on mounted volume -> .loading immediately, then .missingLocalFolders
        let missingFolderHub = ProjectHub(
            name: "Missing Folder Hub",
            items: [
                ProjectHubItem(
                    kind: .folder,
                    title: "Old Project",
                    target: "/tmp/gotoo-missing-folder-\(UUID().uuidString)",
                    isDirectory: true,
                    volumeUUID: "INTERNAL-UUID",
                    volumeName: "Macintosh HD"
                )
            ]
        )
        view.update(hub: missingFolderHub)
        #expect(view.activityRailState == .loading)
        await waitForActivityScanCompletion(in: view)
        #expect(view.activityRailState == .missingLocalFolders)
        #expect(view.activityRailViewForTesting.stateForTesting == .missingLocalFolders)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .missingLocalFolders)
        )

        // 4. Disconnected external volumes -> .loading immediately, then .offlineVolumes naming deduplicated volumes
        let offlineHub = ProjectHub(
            name: "External Drive Hub",
            items: [
                ProjectHubItem(
                    kind: .folder,
                    title: "Footage",
                    target: "/Volumes/StudioSSD/Footage",
                    isDirectory: true,
                    volumeUUID: "STUDIO-SSD-UUID",
                    volumeName: "StudioSSD"
                ),
                ProjectHubItem(
                    kind: .folder,
                    title: "Exports",
                    target: "/Volumes/StudioSSD/Exports",
                    isDirectory: true,
                    volumeUUID: "STUDIO-SSD-UUID",
                    volumeName: "StudioSSD"
                ),
                ProjectHubItem(
                    kind: .folder,
                    title: "Backups",
                    target: "/Volumes/ArchiveDrive/Backups",
                    isDirectory: true,
                    volumeUUID: "ARCHIVE-UUID",
                    volumeName: "ArchiveDrive"
                ),
            ]
        )
        view.update(hub: offlineHub)
        #expect(view.activityRailState == .loading)
        await waitForActivityScanCompletion(in: view)
        #expect(view.activityRailState == .offlineVolumes(["StudioSSD", "ArchiveDrive"]))
        #expect(view.activityRailViewForTesting.stateForTesting == .offlineVolumes(["StudioSSD", "ArchiveDrive"]))
        let offlineMessage = view.activityRailViewForTesting.emptyLabelForTesting.stringValue
        #expect(offlineMessage.contains("StudioSSD"))
        #expect(offlineMessage.contains("ArchiveDrive"))
        #expect(offlineMessage != ProjectHubActivityRailView.statusMessage(for: .noLocalFolders))
    }

    @MainActor
    @Test("ProjectHubView enters loading state immediately during scan and resolves to loaded or noRecentChanges without flashing noLocalFolders")
    func projectHubActivityRailLoadingTransitions() async throws {
        _ = NSApplication.shared

        let populatedFolder = try makeTempDir()
        let emptyFolder = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: populatedFolder)
            try? FileManager.default.removeItem(at: emptyFolder)
        }

        let recentFile = populatedFolder.appendingPathComponent("design-notes.md")
        try "hello".write(to: recentFile, atomically: true, encoding: .utf8)

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 820, height: 540))
        defer { view.stopActivityMonitoring() }

        let populatedHub = ProjectHub(
            name: "Active Hub",
            items: [
                ProjectHubItem(
                    kind: .folder,
                    title: "Workspace",
                    target: populatedFolder.path,
                    isDirectory: true
                )
            ]
        )

        // Immediately after update(hub:), state must be .loading — never .noLocalFolders
        view.update(hub: populatedHub)
        #expect(view.activityRailState == .loading)
        #expect(view.activityRailViewForTesting.stateForTesting == .loading)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .loading)
        )
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                != ProjectHubActivityRailView.statusMessage(for: .noLocalFolders)
        )

        await waitForActivityScanCompletion(in: view)

        #expect(view.activityItems.map(\.fileName) == ["design-notes.md"])
        #expect(view.activityRailState == .loaded(view.activityItems))
        #expect(view.activityRailViewForTesting.rowViewsForTesting.count == 1)
        #expect(view.activityRailViewForTesting.emptyLabelForTesting.isHidden == true)

        // Switching to a hub with an empty mounted folder transitions directly to .loading then .noRecentChanges
        let emptyFolderHub = ProjectHub(
            name: "Quiet Hub",
            items: [
                ProjectHubItem(
                    kind: .folder,
                    title: "Empty Dir",
                    target: emptyFolder.path,
                    isDirectory: true
                )
            ]
        )
        view.update(hub: emptyFolderHub)
        #expect(view.activityRailState == .loading)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .loading)
        )

        await waitForActivityScanCompletion(in: view)

        #expect(view.activityItems.isEmpty)
        #expect(view.activityRailState == .noRecentChanges)
        #expect(view.activityRailViewForTesting.stateForTesting == .noRecentChanges)
        #expect(
            view.activityRailViewForTesting.emptyLabelForTesting.stringValue
                == ProjectHubActivityRailView.statusMessage(for: .noRecentChanges)
        )
    }

    @MainActor
    @Test("ProjectHubView syncs popover with activityRailState and rescans both rail and popover on refreshAvailability()")
    func projectHubActivityPopoverSyncAndVolumeRescan() async throws {
        _ = NSApplication.shared

        let sandboxRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandboxRoot) }

        let simulatedVolumeFolder = sandboxRoot.appendingPathComponent("StudioProject", isDirectory: true)
        let mountedInternal = ProjectHubMountedVolumeSnapshot(uuid: "INTERNAL-UUID", name: "Macintosh HD", path: "/")
        let mountedExternal = ProjectHubMountedVolumeSnapshot(
            uuid: "STUDIO-VOL-UUID",
            name: "StudioSSD",
            path: sandboxRoot.path
        )

        let hub = ProjectHub(
            name: "Video Production",
            items: [
                ProjectHubItem(
                    kind: .folder,
                    title: "StudioProject",
                    target: simulatedVolumeFolder.path,
                    isDirectory: true,
                    volumeUUID: "STUDIO-VOL-UUID",
                    volumeName: "StudioSSD"
                )
            ]
        )

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        defer { view.stopActivityMonitoring() }

        // Start with external volume unmounted
        view.mountedVolumeSnapshotsOverrideForTesting = [mountedInternal]
        view.update(hub: hub)
        view.layoutSubtreeIfNeeded()
        await waitForActivityScanCompletion(in: view)

        #expect(view.isActivityRailDockedForTesting == false)
        #expect(view.activityRailState == .offlineVolumes(["StudioSSD"]))

        // Open popover while offline -> popover inherits stored activityRailState
        view.triggerToggleActivityPopoverForTesting()
        let popoverRail = try #require(view.popoverRailViewForTesting)
        #expect(popoverRail.stateForTesting == .offlineVolumes(["StudioSSD"]))
        #expect(popoverRail.emptyLabelForTesting.stringValue.contains("StudioSSD"))

        // Simulate volume mount + file present -> refreshAvailability() rescans docked rail and open popover
        try FileManager.default.createDirectory(at: simulatedVolumeFolder, withIntermediateDirectories: true)
        let mountedFile = simulatedVolumeFolder.appendingPathComponent("timeline.fcpxml")
        try "timeline".write(to: mountedFile, atomically: true, encoding: .utf8)
        view.mountedVolumeSnapshotsOverrideForTesting = [mountedInternal, mountedExternal]

        view.refreshAvailability()
        #expect(view.activityRailState == .loading)
        #expect(view.activityRailViewForTesting.stateForTesting == .loading)
        #expect(popoverRail.stateForTesting == .loading)

        await waitForActivityScanCompletion(in: view)

        #expect(view.activeFolderWatcherCountForTesting == 1)
        #expect(view.activityItems.map(\.fileName) == ["timeline.fcpxml"])
        #expect(view.activityRailState == .loaded(view.activityItems))
        #expect(view.activityRailViewForTesting.stateForTesting == .loaded(view.activityItems))
        #expect(popoverRail.stateForTesting == .loaded(view.activityItems))
        #expect(popoverRail.rowViewsForTesting.count == 1)

        // Simulate volume unmount -> refreshAvailability() reverts both rail and popover to .offlineVolumes
        try FileManager.default.removeItem(at: simulatedVolumeFolder)
        view.mountedVolumeSnapshotsOverrideForTesting = [mountedInternal]

        view.refreshAvailability()
        await waitForActivityScanCompletion(in: view)
        #expect(view.activityRailState == .offlineVolumes(["StudioSSD"]))
        #expect(view.activityRailViewForTesting.stateForTesting == .offlineVolumes(["StudioSSD"]))
        #expect(popoverRail.stateForTesting == .offlineVolumes(["StudioSSD"]))
        #expect(popoverRail.emptyLabelForTesting.stringValue.contains("StudioSSD"))
        #expect(view.activeFolderWatcherCountForTesting == 0)
    }

    // MARK: - 14. BlockingIOExecutor Offload & Incremental Single-Folder Rescanning

    @Test("ProjectHubActivityScanner runs filesystem scans on BlockingIOExecutor without stalling cooperative tasks")
    func activityScannerRunsOnBlockingIOExecutorWithoutStallingCooperativePool() async throws {
        let rootA = try makeTempDir()
        let rootB = try makeTempDir()
        let rootC = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
            try? FileManager.default.removeItem(at: rootC)
        }

        let folders = [rootA, rootB, rootC]
        for (folderIdx, folder) in folders.enumerated() {
            for fileIdx in 0..<40 {
                let fileURL = folder.appendingPathComponent("f\(folderIdx)-item-\(fileIdx).txt")
                try "payload-\(folderIdx)-\(fileIdx)".write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }

        let executorChecks = OSAllocatedUnfairLock(initialState: [Bool]())
        let scanner = ProjectHubActivityScanner(onScanFolderForTesting: { _ in
            executorChecks.withLock { $0.append(BlockingIOExecutor.isRunningOnExecutorForTesting) }
        })

        async let scannedItems = scanner.scan(
            folderURLs: folders,
            maxDepth: 4,
            maxFilesPerFolder: 1_500,
            maxResults: 40
        )

        let coopStart = ContinuousClock.now
        let completedCount = await withTaskGroup(of: Int.self) { group in
            for idx in 0..<16 {
                group.addTask {
                    await Task.yield()
                    return idx
                }
            }
            var count = 0
            for await _ in group {
                count += 1
            }
            return count
        }
        let coopElapsed = coopStart.duration(to: .now)
        let coopSeconds = Double(coopElapsed.components.seconds) + Double(coopElapsed.components.attoseconds) / 1e18

        let results = await scannedItems
        let recordedChecks = executorChecks.withLock { $0 }

        #expect(completedCount == 16)
        #expect(coopSeconds < 0.50)
        #expect(results.count == 40)
        #expect(recordedChecks.count == folders.count)
        #expect(recordedChecks.allSatisfy { $0 })

        let byFolder = await scanner.scanByFolder(folderURLs: folders, maxDepth: 4, maxFilesPerFolder: 1_500)
        #expect(byFolder.count == folders.count)
        for folder in folders {
            let folderItems = byFolder[folder.standardizedFileURL.path]
            #expect(folderItems?.count == 40)
        }
        let merged = ProjectHubActivityScanner.mergeAndSort(byFolder, maxResults: 40)
        #expect(merged == results)
    }

    @MainActor
    @Test("ProjectHubView runs availability off MainActor and rescans only the modified folder on watcher events")
    func projectHubViewSingleFolderWatcherRescanAndOffMainActorAvailability() async throws {
        _ = NSApplication.shared

        let folderA = try makeTempDir()
        let folderB = try makeTempDir()
        let folderC = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
            try? FileManager.default.removeItem(at: folderC)
        }

        let fileA = folderA.appendingPathComponent("alpha.txt")
        let fileB = folderB.appendingPathComponent("beta.txt")
        let fileC = folderC.appendingPathComponent("gamma.txt")
        try "a".write(to: fileA, atomically: true, encoding: .utf8)
        try "b".write(to: fileB, atomically: true, encoding: .utf8)
        try "c".write(to: fileC, atomically: true, encoding: .utf8)

        let itemA = ProjectHubItem(kind: .folder, title: "Alpha", target: folderA.path, isDirectory: true)
        let itemB = ProjectHubItem(kind: .folder, title: "Beta", target: folderB.path, isDirectory: true)
        let itemC = ProjectHubItem(kind: .folder, title: "Gamma", target: folderC.path, isDirectory: true)
        let hub = ProjectHub(name: "Multi-Folder Hub", items: [itemA, itemB, itemC])

        let availabilityChecks = OSAllocatedUnfairLock(initialState: [(onExecutor: Bool, isMainThread: Bool)]())
        let folderScans = OSAllocatedUnfairLock(initialState: [(path: String, onExecutor: Bool, isMainThread: Bool)]())

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 820, height: 540))
        view.mountedVolumeSnapshotsOverrideForTesting = [
            ProjectHubMountedVolumeSnapshot(uuid: "INTERNAL-UUID", name: "Macintosh HD", path: "/")
        ]
        view.onAvailabilityEvaluatedForTesting = { onExecutor in
            let isMain = Thread.isMainThread
            availabilityChecks.withLock { $0.append((onExecutor: onExecutor, isMainThread: isMain)) }
        }
        view.onActivityFolderScannedForTesting = { url in
            let onExecutor = BlockingIOExecutor.isRunningOnExecutorForTesting
            let isMain = Thread.isMainThread
            folderScans.withLock {
                $0.append((path: url.standardizedFileURL.path, onExecutor: onExecutor, isMainThread: isMain))
            }
        }
        defer { view.stopActivityMonitoring() }

        view.update(hub: hub)
        #expect(view.activityRailState == .loading)

        await waitForActivityScanCompletion(in: view)

        let initialAvailability = availabilityChecks.withLock { $0 }
        let initialScans = folderScans.withLock { $0 }
        #expect(initialAvailability.count == 1)
        #expect(initialAvailability.allSatisfy { $0.onExecutor && !$0.isMainThread })
        #expect(initialScans.count == 3)
        #expect(initialScans.allSatisfy { $0.onExecutor && !$0.isMainThread })
        #expect(view.activeFolderWatcherCountForTesting == 3)
        #expect(Set(view.activityItems.map(\.fileName)) == Set(["alpha.txt", "beta.txt", "gamma.txt"]))

        // Modify a single folder (folderB) and trigger its watcher callback -> only folderB is rescanned.
        availabilityChecks.withLock { $0.removeAll() }
        folderScans.withLock { $0.removeAll() }

        let updatedFileB = folderB.appendingPathComponent("beta-updated.md")
        try "updated".write(to: updatedFileB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)],
            ofItemAtPath: updatedFileB.path
        )

        view.simulateFolderChangeForTesting(at: folderB)
        await waitForActivityScanCompletion(in: view)

        let incrementalAvailability = availabilityChecks.withLock { $0 }
        let incrementalScans = folderScans.withLock { $0 }
        #expect(incrementalAvailability.isEmpty)
        #expect(incrementalScans.count == 1)
        #expect(incrementalScans.first?.path == folderB.standardizedFileURL.path)
        #expect(incrementalScans.allSatisfy { $0.onExecutor && !$0.isMainThread })
        #expect(view.activityItems.first?.fileName == "beta-updated.md")
        #expect(Set(view.activityItems.map(\.fileName)) == Set(["alpha.txt", "beta.txt", "beta-updated.md", "gamma.txt"]))

        // Deleting a watched folder triggers an async availability refresh off MainActor and stops its watcher.
        availabilityChecks.withLock { $0.removeAll() }
        try FileManager.default.removeItem(at: folderC)
        view.simulateFolderChangeForTesting(at: folderC)
        await waitForActivityScanCompletion(in: view)

        let deletionAvailability = availabilityChecks.withLock { $0 }
        #expect(!deletionAvailability.isEmpty)
        #expect(deletionAvailability.allSatisfy { $0.onExecutor && !$0.isMainThread })
        #expect(view.activeFolderWatcherCountForTesting == 2)
        let cardC = try #require(view.itemCardViewsForTesting.first(where: { $0.item.id == itemC.id }))
        #expect(cardC.availabilityForTesting == .missingMoved)
        #expect(!view.activityItems.map(\.fileName).contains("gamma.txt"))
    }

    // MARK: - 14. Multi-Root Hub Search, Offline Skipping, Visibility, Placeholders, Add Button & Card Menu

    @Test("SearchService.searchDirectoriesPage deduplicates nested directories and searches multiple hub roots plus direct files")
    func multiRootHubSearchDeduplicatesNestedDirectoriesAndDirectFiles() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        let nestedA = folderA.appendingPathComponent("Nested", isDirectory: true)
        let folderB = root.appendingPathComponent("Beta", isDirectory: true)
        let looseDir = root.appendingPathComponent("Loose", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: looseDir, withIntermediateDirectories: true)

        let specA = nestedA.appendingPathComponent("launch-spec.md")
        let specB = folderB.appendingPathComponent("beta-spec.md")
        let directSpec = looseDir.appendingPathComponent("direct-spec.md")
        let ignoredNote = folderB.appendingPathComponent("notes.txt")
        try "alpha".write(to: specA, atomically: true, encoding: .utf8)
        try "beta".write(to: specB, atomically: true, encoding: .utf8)
        try "direct".write(to: directSpec, atomically: true, encoding: .utf8)
        try "notes".write(to: ignoredNote, atomically: true, encoding: .utf8)

        let deduped = SearchService.deduplicatedLocalRoots([nestedA, folderA, folderB, folderA])
        #expect(deduped.map(\.standardizedFileURL.path) == [folderA.standardizedFileURL.path, folderB.standardizedFileURL.path])

        let page = SearchService.searchDirectoriesPage(
            at: [nestedA, folderA, folderB],
            directFiles: [directSpec],
            query: SearchQuery(rawQuery: "spec ext:md"),
            showHidden: false,
            maxDepth: 5,
            limit: 50,
            isCancelled: { false }
        )

        let matchedNames = page.entries.map(\.name).sorted()
        #expect(matchedNames == ["beta-spec.md", "direct-spec.md", "launch-spec.md"])

        let limitedPage = SearchService.searchDirectoriesPage(
            at: [folderA, folderB],
            directFiles: [directSpec],
            query: SearchQuery(rawQuery: "spec ext:md"),
            showHidden: false,
            maxDepth: 5,
            limit: 2,
            isCancelled: { false }
        )
        #expect(limitedPage.entries.count == 2)
        #expect(limitedPage.reachedLimit == true)
        #expect(limitedPage.isTruncated == true)
    }

    @MainActor
    @Test("resolveProjectHubSearchScope deduplicates nested folders and reports skipped offline and missing paths")
    func projectHubSearchScopeSkipsOfflineAndMissingPaths() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let parentFolder = root.appendingPathComponent("Workspace", isDirectory: true)
        let nestedFolder = parentFolder.appendingPathComponent("Specs", isDirectory: true)
        let insideFile = nestedFolder.appendingPathComponent("inside.md")
        let standaloneFile = root.appendingPathComponent("standalone.md")
        let missingFolder = root.appendingPathComponent("DeletedFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
        try "inside".write(to: insideFile, atomically: true, encoding: .utf8)
        try "standalone".write(to: standaloneFile, atomically: true, encoding: .utf8)

        let mountedInternal = ProjectHubMountedVolumeSnapshot(uuid: "INTERNAL-UUID", name: "Macintosh HD", path: "/")
        let hub = ProjectHub(
            name: "Product Launch",
            items: [
                ProjectHubItem(kind: .folder, title: "Workspace", target: parentFolder.path, isDirectory: true),
                ProjectHubItem(kind: .folder, title: "Specs", target: nestedFolder.path, isDirectory: true),
                ProjectHubItem(kind: .file, title: "inside.md", target: insideFile.path, isDirectory: false),
                ProjectHubItem(kind: .file, title: "standalone.md", target: standaloneFile.path, isDirectory: false),
                ProjectHubItem(
                    kind: .folder,
                    title: "ArchiveDrive",
                    target: "/Volumes/ArchiveSSD/Assets",
                    isDirectory: true,
                    volumeUUID: "OFFLINE-UUID",
                    volumeName: "ArchiveSSD"
                ),
                ProjectHubItem(kind: .folder, title: "DeletedFolder", target: missingFolder.path, isDirectory: true),
                ProjectHubItem(kind: .webLink, title: "Figma", target: "https://figma.com/file/123", isDirectory: false),
            ]
        )

        let scope = MainWindowController.resolveProjectHubSearchScope(for: hub, mountedVolumes: [mountedInternal])
        #expect(scope.hubID == hub.id)
        #expect(scope.hubName == "Product Launch")
        #expect(scope.folderURLs.map(\.standardizedFileURL.path) == [parentFolder.standardizedFileURL.path])
        #expect(scope.directFileURLs.map(\.standardizedFileURL.path) == [standaloneFile.standardizedFileURL.path])
        #expect(scope.skippedOfflinePaths == ["ArchiveSSD", "DeletedFolder"])
        #expect(MainWindowController.formattedSkippedOfflineSuffix(scope.skippedOfflinePaths).contains("ArchiveSSD"))
    }

    @MainActor
    @Test("FileBrowserView hides ProjectHubView while searching and restores it when search is cleared")
    func fileBrowserViewHidesProjectHubDuringSearchAndRestoresOnClear() throws {
        _ = NSApplication.shared

        let hub = ProjectHub(name: "Product Launch", items: [])
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 800, height: 520))

        var pane = PaneState(currentURL: hub.hubURL)
        pane.viewMode = .list
        pane.isSearching = false
        browser.update(pane: pane)

        #expect(browser.isShowingProjectHubView == true)
        #expect(browser.projectHubView.isHidden == false)
        #expect(browser.listView.isHidden == true)

        pane.isSearching = true
        pane.searchQuery = "spec"
        browser.update(pane: pane)

        #expect(browser.isShowingProjectHubView == false)
        #expect(browser.projectHubView.isHidden == true)
        #expect(browser.listView.isHidden == false)

        pane.isSearching = false
        pane.searchQuery = ""
        browser.update(pane: pane)

        #expect(browser.isShowingProjectHubView == true)
        #expect(browser.projectHubView.isHidden == false)
        #expect(browser.listView.isHidden == true)
    }

    @MainActor
    @Test("Bottom-left search controls display hub-scoped placeholders and tooltips when a project hub is active")
    func bottomLeftSearchControlsShowHubScopedPlaceholders() throws {
        _ = NSApplication.shared

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 500))
        sidebar.syncSearchState(
            query: "",
            scope: .currentFolder,
            isSearching: false,
            matchContent: false,
            hasActiveSmartFolder: false,
            searchBackend: .local,
            activeProjectHubName: "Product Launch"
        )
        sidebar.layoutSubtreeIfNeeded()

        let sidebarPlaceholder = sidebar.searchFieldForTesting.placeholderAttributedString?.string ?? ""
        #expect(sidebarPlaceholder.contains("Product Launch"))
        #expect((sidebar.searchTriggerButtonForTesting.toolTip ?? "").contains("Product Launch"))

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 720, height: 28))
        statusBar.syncSearchState(
            query: "",
            scope: .currentFolder,
            isSearching: false,
            matchContent: false,
            hasActiveSmartFolder: false,
            searchBackend: .local,
            activeProjectHubName: "Product Launch"
        )
        #expect((statusBar.searchTriggerButtonForTesting.toolTip ?? "").contains("Product Launch"))

        let popover = CompactSearchPopoverController()
        _ = popover.view
        popover.updateState(
            query: "",
            scope: .currentFolder,
            matchContent: false,
            searchBackend: .local,
            activeProjectHubName: "Product Launch"
        )
        let popoverPlaceholder = popover.searchFieldForTesting.placeholderAttributedString?.string ?? ""
        #expect(popoverPlaceholder.contains("Product Launch"))
        #expect((popover.folderScopeButtonForTesting.toolTip ?? "").contains("Product Launch"))
    }

    @MainActor
    @Test("ProjectHubView exposes header Add button and card context menu includes standard local file actions")
    func projectHubHeaderAddButtonAndCardContextMenuActions() throws {
        _ = NSApplication.shared

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let localFolder = root.appendingPathComponent("Design", isDirectory: true)
        try FileManager.default.createDirectory(at: localFolder, withIntermediateDirectories: true)

        let folderItem = ProjectHubItem(kind: .folder, title: "Design", target: localFolder.path, isDirectory: true)
        let webItem = ProjectHubItem(kind: .webLink, title: "Spec Doc", target: "https://example.com/spec", isDirectory: false)
        let hub = ProjectHub(name: "Product Launch", items: [folderItem, webItem])

        let view = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 820, height: 520))
        var requestedAddHubID: UUID?
        var performedActions: [ProjectHubItemAction] = []
        view.onAddItemsRequested = { hubID in
            requestedAddHubID = hubID
        }
        view.onPerformItemAction = { _, action in
            performedActions.append(action)
        }
        view.update(hub: hub)
        view.layoutSubtreeIfNeeded()
        defer { view.stopActivityMonitoring() }

        let addBtn = view.addItemsButtonForTesting
        #expect(addBtn.isHidden == false)
        #expect(addBtn.frame.width >= DesignTokens.minPointerTarget)
        _ = addBtn.target?.perform(addBtn.action, with: addBtn)
        #expect(requestedAddHubID == hub.id)

        let localCard = try #require(view.itemCardViewsForTesting.first(where: { $0.item.id == folderItem.id }))
        let webCard = try #require(view.itemCardViewsForTesting.first(where: { $0.item.id == webItem.id }))

        let dummyEvent = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )

        let localMenu = try #require(localCard.menu(for: dummyEvent))
        let localTitles = localMenu.items.map(\.title)
        let expectedTitles = [
            GotooL10n.text("hub.menu.openInOtherPane", defaultValue: "Open in Other Pane"),
            GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal"),
            GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"),
            GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look"),
            GotooL10n.text("hub.menu.showInFolder", defaultValue: "Show in Folder"),
            GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Show in Finder"),
            GotooL10n.text("contextMenu.copy", defaultValue: "Copy"),
        ]
        for expected in expectedTitles {
            #expect(localTitles.contains(expected))
            if let menuItem = localMenu.items.first(where: { $0.title == expected }),
                let action = menuItem.action
            {
                _ = menuItem.target?.perform(action, with: menuItem)
            }
        }
        #expect(
            performedActions == [
                .openInOtherPane,
                .openInTerminal,
                .openInEditor,
                .quickLook,
                .showInFolder,
                .showInFinder,
                .copy,
            ]
        )

        let webMenu = try #require(webCard.menu(for: dummyEvent))
        let webTitles = webMenu.items.map(\.title)
        #expect(!webTitles.contains(GotooL10n.text("hub.menu.openInOtherPane", defaultValue: "Open in Other Pane")))
        #expect(!webTitles.contains(GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal")))
    }
}
