import AppKit
import Foundation
import Testing
@testable import GotooCore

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
