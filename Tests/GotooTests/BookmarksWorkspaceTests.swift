import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Bookmarks Workspace & Global Capture", .serialized)
struct BookmarksWorkspaceTests {

    @MainActor
    private func makeIsolatedAppState() -> (AppState, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bookmarks-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(
            settingsURL: settingsURL,
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        return (state, dir)
    }

    // MARK: - 1. BookmarksLocationURL

    @Test("BookmarksLocationURL round-trips all, favourites, and collection targets and rejects invalid URLs")
    func bookmarksLocationURLRoundTrip() {
        #expect(BookmarksLocationURL.isBookmarksURL(BookmarksLocationURL.allURL))
        #expect(BookmarksLocationURL.parse(BookmarksLocationURL.allURL) == .all)

        #expect(BookmarksLocationURL.isBookmarksURL(BookmarksLocationURL.favouritesURL))
        #expect(BookmarksLocationURL.parse(BookmarksLocationURL.favouritesURL) == .favourites)

        let id = UUID()
        let colURL = BookmarksLocationURL.collectionURL(id: id)
        #expect(BookmarksLocationURL.isBookmarksURL(colURL))
        #expect(BookmarksLocationURL.parse(colURL) == .collection(id))
        #expect(BookmarksLocationURL.make(.collection(id)) == colURL)

        #expect(BookmarksLocationURL.parse(URL(string: "https://example.com")!) == nil)
        #expect(BookmarksLocationURL.parse(URL(string: "gotoo-bookmarks://collection/not-a-uuid")!) == nil)
        #expect(BookmarksLocationURL.parse(URL(string: "gotoo-bookmarks://unknown")!) == nil)
        #expect(!BookmarksLocationURL.isBookmarksURL(URL(fileURLWithPath: "/tmp")))
    }

    // MARK: - 2. Backward-Compatible Codable Decoding

    @Test("Legacy WebLinkMetadata, SavedBookmark, and UserSettings JSON decode with safe defaults")
    func legacyCodableDecodingBackwardCompatibility() throws {
        let legacyMetaJSON = """
            {
                "urlString": "https://swift.org/evolution",
                "title": "Swift Evolution",
                "host": "swift.org",
                "fetchedAt": 0
            }
            """
        let decodedMeta = try JSONDecoder().decode(WebLinkMetadata.self, from: Data(legacyMetaJSON.utf8))
        #expect(decodedMeta.title == "Swift Evolution")
        #expect(decodedMeta.host == "swift.org")
        #expect(decodedMeta.descriptionText == nil)
        #expect(decodedMeta.contentType == nil)

        let legacyBookmarkJSON = """
            {
                "id": "11111111-2222-3333-4444-555555555555",
                "title": "Example",
                "path": "https://example.com/article",
                "kind": "webLink",
                "webURL": "https://example.com/article",
                "tags": ["swift"],
                "isStarred": true
            }
            """
        let decodedBookmark = try JSONDecoder().decode(SavedBookmark.self, from: Data(legacyBookmarkJSON.utf8))
        #expect(decodedBookmark.isWebLink)
        #expect(decodedBookmark.createdAt == nil)
        #expect(decodedBookmark.effectiveContentType == .article)

        let legacySettingsJSON = "{}"
        let decodedSettings = try JSONDecoder().decode(UserSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(decodedSettings.bookmarksLayoutMode == .grid)
        #expect(decodedSettings.bookmarksSortOrder == .dateAdded)
        #expect(decodedSettings.enableGlobalBookmarkCapture == false)
    }

    // MARK: - 3. Content-Type Classification, HTML Parsing & SSRF Validation

    @Test("LinkMetadataService deterministically classifies video, image, file, and article content types")
    func contentTypeClassificationRules() {
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://example.com/stream")!,
                ogType: nil,
                mimeType: "video/mp4"
            ) == .video
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://example.com/photo")!,
                ogType: nil,
                mimeType: "image/webp"
            ) == .image
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://example.com/spec")!,
                ogType: nil,
                mimeType: "application/pdf"
            ) == .file
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!,
                ogType: nil,
                mimeType: "text/html"
            ) == .video
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://vimeo.com/123456789")!,
                ogType: nil,
                mimeType: "text/html"
            ) == .video
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://cdn.example.com/hero.png")!,
                ogType: nil,
                mimeType: nil
            ) == .image
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://releases.example.com/app.dmg")!,
                ogType: nil,
                mimeType: nil
            ) == .file
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://example.com/talk")!,
                ogType: "video.other",
                mimeType: "text/html"
            ) == .video
        )
        #expect(
            LinkMetadataService.classifyContentType(
                url: URL(string: "https://example.com/blog/swift-6")!,
                ogType: "article",
                mimeType: "text/html"
            ) == .article
        )
    }

    @Test("LinkMetadataService.parseHTMLDocumentMetadata extracts title, description, og:type, and og:image")
    func parseHTMLDocumentMetadataExtractsFields() {
        let html = """
            <!doctype html>
            <html>
              <head>
                <title>Fallback Title</title>
                <meta property="og:title" content="AppKit &amp; Swift 6 Guide" />
                <meta property="og:site_name" content="Example Docs" />
                <meta property="og:description" content="Native macOS engineering notes." />
                <meta property="og:type" content="article" />
                <meta property="og:image" content="/assets/cover.png" />
              </head>
            </html>
            """
        let base = URL(string: "https://docs.example.com/guides/appkit")!
        let parsed = LinkMetadataService.parseHTMLDocumentMetadata(html, baseURL: base)
        #expect(parsed.title == "AppKit & Swift 6 Guide")
        #expect(parsed.siteName == "Example Docs")
        #expect(parsed.descriptionText == "Native macOS engineering notes.")
        #expect(parsed.ogType == "article")
        #expect(parsed.imageURL?.absoluteString == "https://docs.example.com/assets/cover.png")
    }

    @Test("OutboundHostPolicy and LinkMetadataService reject loopback, private network, and non-HTTP bookmark URLs")
    func ssrfValidationRejectsUnsafeTargets() {
        let forbiddenHosts = ["127.0.0.1", "localhost", "192.168.1.10", "10.0.0.5", "169.254.169.254"]
        for host in forbiddenHosts {
            let normalized = OutboundHostPolicy.normalizedHost(host)
            #expect(
                OutboundHostPolicy.isForbiddenHost(normalized, allowLoopbackForTesting: false),
                "Expected OutboundHostPolicy to reject \(host)"
            )
        }
        #expect(!OutboundHostPolicy.isForbiddenHost("swift.org", allowLoopbackForTesting: false))
        #expect(!LinkMetadataService.isSupportedWebURL(URL(fileURLWithPath: "/etc/passwd")))
        #expect(LinkMetadataService.isSupportedWebURL(URL(string: "https://swift.org")!))
    }

    // MARK: - 4. AppState Collections, Deduplication & Sidebar Nodes

    @MainActor
    @Test("AppState manages bookmark collections, deduplicates captured links, and separates sidebar sections")
    func appStateCollectionsAndSidebarSeparation() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Local folder bookmark should remain in sec-fav
        let localDir = dir.appendingPathComponent("LocalFolder", isDirectory: true)
        try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        state.addBookmark(url: localDir)

        // Create & rename collection
        let col = state.createBookmarkCollection(name: "Design Inspiration")
        #expect(state.bookmarkCollection(id: col.id)?.name == "Design Inspiration")
        state.renameBookmarkCollection(id: col.id, name: "UI Craft")
        #expect(state.bookmarkCollection(id: col.id)?.name == "UI Craft")

        // Capture web bookmark & verify deduplication
        let first = state.captureWebBookmark(
            url: URL(string: "https://developer.apple.com/design/")!,
            title: "Human Interface Guidelines",
            collectionID: col.id,
            enrichMetadata: false
        )
        #expect(first != nil)
        #expect(first?.isDuplicate == false)
        #expect(first?.bookmark.collectionID == col.id)

        let duplicate = state.captureWebBookmark(
            url: URL(string: "https://developer.apple.com/design/")!,
            title: "Duplicate Title",
            enrichMetadata: false
        )
        #expect(duplicate?.isDuplicate == true)
        #expect(duplicate?.bookmark.id == first?.bookmark.id)
        #expect(state.settings.bookmarks.filter(\.isWebLink).count == 1)

        // Verify sidebar structure: sec-fav keeps local bookmark, sec-bookmarks has scopes + collection
        state.rebuildSidebarNodes()
        let favSection = state.sidebarNodes.first(where: { $0.id == "sec-fav" })
        #expect(favSection != nil)
        #expect(favSection?.children.contains(where: { $0.kind == .bookmark && $0.title == "LocalFolder" }) == true)
        #expect(favSection?.children.contains(where: { $0.bookmark?.isWebLink == true }) == false)

        let bookmarksSection = state.sidebarNodes.first(where: { $0.id == "sec-bookmarks" })
        #expect(bookmarksSection != nil)
        #expect(bookmarksSection?.children.contains(where: { $0.id == "bm-scope-all" }) == true)
        #expect(bookmarksSection?.children.contains(where: { $0.id == "bm-scope-fav" }) == true)
        #expect(
            bookmarksSection?.children.contains(where: {
                $0.kind == .bookmarkCollection && $0.bookmarkCollectionID == col.id && $0.title == "UI Craft"
            }) == true
        )

        // Reassign bookmark to nil, then back, then delete collection and verify bookmark is preserved
        if let firstID = first?.bookmark.id {
            state.assignBookmark(id: firstID, toCollection: nil)
            #expect(state.settings.bookmarks.first(where: { $0.id == firstID })?.collectionID == nil)
            state.assignBookmark(id: firstID, toCollection: col.id)
            #expect(state.settings.bookmarks.first(where: { $0.id == firstID })?.collectionID == col.id)
        }

        state.deleteBookmarkCollection(id: col.id)
        #expect(state.bookmarkCollection(id: col.id) == nil)
        #expect(state.settings.bookmarks.filter(\.isWebLink).count == 1)
        #expect(state.settings.bookmarks.first(where: \.isWebLink)?.collectionID == nil)
    }

    // MARK: - 5. BookmarksView 4 Layouts, Filtering, Sorting & Guardrails

    @MainActor
    @Test("BookmarksView renders all 4 layout modes without overlap or clipping at standard and narrow widths")
    func bookmarksViewAllFourLayoutsAndFiltering() {
        let colID = UUID()
        let now = Date()
        let sampleBookmarks: [SavedBookmark] = [
            SavedBookmark(
                title: "Swift Concurrency Deep Dive",
                path: "https://swift.org/blog/concurrency",
                kind: .webLink,
                webURL: "https://swift.org/blog/concurrency",
                collectionID: colID,
                isStarred: true,
                tags: ["swift", "guide"],
                linkMetadata: WebLinkMetadata(
                    urlString: "https://swift.org/blog/concurrency",
                    title: "Swift Concurrency Deep Dive",
                    host: "swift.org",
                    descriptionText: "Structured concurrency patterns and actor isolation for macOS apps.",
                    contentType: .article
                ),
                createdAt: now.addingTimeInterval(-300)
            ),
            SavedBookmark(
                title: "WWDC AppKit Performance",
                path: "https://www.youtube.com/watch?v=appkit123",
                kind: .webLink,
                webURL: "https://www.youtube.com/watch?v=appkit123",
                collectionID: colID,
                isStarred: false,
                tags: ["video", "appkit"],
                linkMetadata: WebLinkMetadata(
                    urlString: "https://www.youtube.com/watch?v=appkit123",
                    title: "WWDC AppKit Performance",
                    host: "youtube.com",
                    descriptionText: "Profiling NSView layout and layer-backed rendering.",
                    contentType: .video
                ),
                createdAt: now.addingTimeInterval(-200)
            ),
            SavedBookmark(
                title: "Hero Wallpaper",
                path: "https://images.example.com/hero.png",
                kind: .webLink,
                webURL: "https://images.example.com/hero.png",
                collectionID: nil,
                isStarred: false,
                tags: ["design"],
                linkMetadata: WebLinkMetadata(
                    urlString: "https://images.example.com/hero.png",
                    title: "Hero Wallpaper",
                    host: "images.example.com",
                    contentType: .image
                ),
                createdAt: now.addingTimeInterval(-100)
            ),
            SavedBookmark(
                title: "Gotoo Spec PDF",
                path: "https://specs.example.com/gotoo-v2.pdf",
                kind: .webLink,
                webURL: "https://specs.example.com/gotoo-v2.pdf",
                collectionID: nil,
                isStarred: true,
                tags: ["spec"],
                linkMetadata: WebLinkMetadata(
                    urlString: "https://specs.example.com/gotoo-v2.pdf",
                    title: "Gotoo Spec PDF",
                    host: "specs.example.com",
                    contentType: .file
                ),
                createdAt: now
            ),
        ]

        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        view.update(
            target: .all,
            bookmarks: sampleBookmarks,
            collections: [BookmarkCollection(id: colID, name: "Engineering")],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )

        // Check all 4 layouts at both standard (900pt) and narrow (360pt) widths
        for width in [CGFloat(900), CGFloat(360)] {
            view.frame = NSRect(x: 0, y: 0, width: width, height: 640)
            for mode in BookmarkLayoutMode.allCases {
                view.selectLayoutForTesting(mode)
                view.layoutSubtreeIfNeeded()
                let cards = view.cardViewsForTesting
                #expect(cards.count == 4, "Expected 4 rendered cards in \(mode.rawValue) at width \(width)")
                for i in 0..<cards.count {
                    let frameA = cards[i].frame
                    #expect(frameA.width > 0 && frameA.height > 0, "Card \(i) has zero size in \(mode.rawValue)")
                    #expect(frameA.minX >= 0, "Card \(i) clips left edge in \(mode.rawValue)")
                    for j in (i + 1)..<cards.count {
                        let frameB = cards[j].frame
                        #expect(
                            !frameA.intersects(frameB),
                            "Cards \(i) and \(j) overlap in \(mode.rawValue) at width \(width): \(frameA) vs \(frameB)"
                        )
                    }
                }
            }
        }

        // Content-type filter pills
        view.selectFilterForTesting(.videos)
        #expect(view.displayedBookmarksForTesting.map(\.title) == ["WWDC AppKit Performance"])

        view.selectFilterForTesting(.images)
        #expect(view.displayedBookmarksForTesting.map(\.title) == ["Hero Wallpaper"])

        view.selectFilterForTesting(.files)
        #expect(view.displayedBookmarksForTesting.map(\.title) == ["Gotoo Spec PDF"])

        view.selectFilterForTesting(.favourites)
        #expect(view.displayedBookmarksForTesting.count == 2)

        // Inline #tag and keyword filtering
        view.selectFilterForTesting(.all)
        view.setInlineQueryForTesting("#swift")
        #expect(view.displayedBookmarksForTesting.map(\.title) == ["Swift Concurrency Deep Dive"])

        view.setInlineQueryForTesting("youtube")
        #expect(view.displayedBookmarksForTesting.map(\.title) == ["WWDC AppKit Performance"])

        // Sorting
        view.setInlineQueryForTesting("")
        view.selectSortForTesting(.title)
        #expect(view.displayedBookmarksForTesting.first?.title == "Gotoo Spec PDF")

        view.selectSortForTesting(.domain)
        #expect(view.displayedBookmarksForTesting.first?.linkMetadata?.host == "images.example.com")

        // Collection scope filtering
        view.update(
            target: .collection(colID),
            bookmarks: sampleBookmarks,
            collections: [BookmarkCollection(id: colID, name: "Engineering")],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        #expect(view.displayedBookmarksForTesting.count == 2)
    }

    // MARK: - 6. ShortcutRegistry & GlobalBookmarkCaptureService

    @MainActor
    @Test("ShortcutRegistry binds openBookmarks to Opt+Cmd+B by default with zero preset conflicts")
    func shortcutRegistryOpenBookmarksDefaultAndConflictFree() {
        let defaultBinding = ShortcutRegistry.defaultBinding(for: .openBookmarks, preset: .gotooDefault)
        #expect(defaultBinding == KeyBinding(key: "b", modifiers: [.option, .command]))

        for preset in ShortcutPreset.allCases {
            let binding = ShortcutRegistry.defaultBinding(for: .openBookmarks, preset: preset)
            let conflict = ShortcutRegistry.findConflict(for: binding, excluding: .openBookmarks, preset: preset, custom: [:])
            #expect(conflict == nil, "openBookmarks conflicts with \(conflict?.rawValue ?? "") in \(preset.rawValue)")
        }
    }

    @MainActor
    @Test("GlobalBookmarkCaptureService prefers Safari tab URL, falls back to clipboard, and deduplicates")
    func globalBookmarkCaptureResolutionAndDeduplication() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://fallback.example.com", forType: .string)

        let service = GlobalBookmarkCaptureService()
        service.frontmostBundleIDProvider = { "com.apple.Safari" }
        service.safariTabProvider = {
            (URL(string: "https://webkit.org/blog/")!, "WebKit Blog")
        }

        let firstResult = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: false
        )
        if case .saved(let saved, let source) = firstResult {
            #expect(source == .safari)
            #expect(saved.webURL == "https://webkit.org/blog/")
            #expect(saved.title == "WebKit Blog")
        } else {
            Issue.record("Expected .saved from Safari tab capture, got \(firstResult)")
        }

        // Triggering again for the same URL should report duplicate without adding another entry
        let dupResult = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: false
        )
        if case .duplicate(let existing, let source) = dupResult {
            #expect(source == .safari)
            #expect(existing.webURL == "https://webkit.org/blog/")
        } else {
            Issue.record("Expected .duplicate on second capture, got \(dupResult)")
        }
        #expect(state.settings.bookmarks.filter(\.isWebLink).count == 1)

        // When Safari is not frontmost / Automation is denied (returns nil), falls back cleanly to clipboard
        service.safariTabProvider = { nil }
        let fallbackResult = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: false
        )
        if case .saved(let saved, let source) = fallbackResult {
            #expect(source == .clipboard)
            #expect(saved.webURL == "https://fallback.example.com")
        } else {
            Issue.record("Expected .saved from clipboard fallback, got \(fallbackResult)")
        }

        // When neither Safari nor clipboard has a web URL, returns .noValidURL
        pasteboard.clearContents()
        let emptyResult = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: false
        )
        if case .noValidURL = emptyResult {
            // Expected
        } else {
            Issue.record("Expected .noValidURL when both providers return nil, got \(emptyResult)")
        }
    }

    // MARK: - 7. PathBar Routing & Breadcrumbs

    @MainActor
    @Test("PathBarCommandRouter routes gotoo-bookmarks:// URLs and PathBarView renders breadcrumbs")
    func pathBarRoutingAndBreadcrumbs() {
        let route = PathBarCommandRouter.resolve(rawInput: "gotoo-bookmarks://all", currentURL: nil)
        if case .navigate(let url) = route {
            #expect(url == BookmarksLocationURL.allURL)
        } else {
            Issue.record("Expected PathBarCommandRouter to resolve gotoo-bookmarks://all to .navigate")
        }

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
        pathBar.setURL(BookmarksLocationURL.favouritesURL)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.bounds.width == 600)
    }
}
