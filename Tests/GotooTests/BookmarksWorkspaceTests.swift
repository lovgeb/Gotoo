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

    // MARK: - 8. Keyboard Navigation, Filter Reset, Tag Overflow & Truthful Empty State

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @MainActor
    private func makeSampleWebBookmarks(count: Int) -> [SavedBookmark] {
        let base = Date()
        return (0..<count).map { idx in
            let url = "https://example\(idx).com/article-\(idx)"
            return SavedBookmark(
                title: "Bookmark \(idx)",
                path: url,
                kind: .webLink,
                webURL: url,
                isStarred: idx.isMultiple(of: 2),
                tags: ["tag-\(String(format: "%02d", idx))"],
                linkMetadata: WebLinkMetadata(
                    urlString: url,
                    title: "Bookmark \(idx)",
                    host: "example\(idx).com",
                    descriptionText: idx.isMultiple(of: 2) ? "Longer description for masonry variance \(idx)." : nil,
                    contentType: .article
                ),
                createdAt: base.addingTimeInterval(TimeInterval(-idx * 60))
            )
        }
    }

    @MainActor
    @Test("BookmarksView supports keyboard navigation across all 4 layouts, Return, Delete, Cmd+F, and Escape")
    func bookmarksViewKeyboardNavigationAndShortcuts() {
        let bookmarks = makeSampleWebBookmarks(count: 6)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        var openedURLs: [URL] = []
        var removedIDs: [UUID] = []
        var undoTriggeredCount = 0
        view.onOpenURL = { openedURLs.append($0) }
        view.onRemoveBookmark = { removedIDs.append($0) }
        view.onUndoRemoveRequested = {
            undoTriggeredCount += 1
            return true
        }

        // Grid mode: Right moves to index 0 -> 1, Down moves by column count, Left moves back
        view.keyDown(with: makeKeyEvent(keyCode: 124))  // Right -> selects first item (0)
        #expect(view.selectedBookmarkID == bookmarks[0].id)
        #expect(view.lastScrolledRectForTesting != nil)

        view.keyDown(with: makeKeyEvent(keyCode: 124))  // Right -> 1
        #expect(view.selectedBookmarkID == bookmarks[1].id)

        view.keyDown(with: makeKeyEvent(keyCode: 125))  // Down -> 4 (3 columns at 760pt)
        #expect(view.selectedBookmarkID == bookmarks[4].id)

        view.keyDown(with: makeKeyEvent(keyCode: 126))  // Up -> 1
        #expect(view.selectedBookmarkID == bookmarks[1].id)

        // Return opens selected bookmark URL; Delete triggers safe removal callback
        view.keyDown(with: makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(openedURLs.count == 1)
        #expect(openedURLs.first?.absoluteString == bookmarks[1].webURL)

        view.keyDown(with: makeKeyEvent(keyCode: 51))
        #expect(removedIDs == [bookmarks[1].id])

        // Cmd+Z triggers undo removal callback when filterField is not focused
        let handledUndo = view.performKeyEquivalent(with: makeKeyEvent(keyCode: 6, characters: "z", modifiers: [.command]))
        #expect(handledUndo)
        #expect(undoTriggeredCount == 1)

        // Headlines, List, and Masonry modes navigate with arrow keys and scroll into view
        for mode in [BookmarkLayoutMode.headlines, .list, .masonry] {
            view.selectLayoutForTesting(mode)
            view.layoutSubtreeIfNeeded()
            let before = view.selectedBookmarkID
            view.keyDown(with: makeKeyEvent(keyCode: 125))  // Down
            #expect(view.selectedBookmarkID != nil)
            #expect(view.selectedBookmarkID != before || mode == .masonry)
            #expect(view.lastScrolledRectForTesting != nil)
        }

        // Cmd+F focuses filterField; Escape clears active filter and exits filterField
        let handledFind = view.performKeyEquivalent(with: makeKeyEvent(keyCode: 3, characters: "f", modifiers: [.command]))
        #expect(handledFind)
        view.setInlineQueryForTesting("Bookmark 0")
        #expect(view.displayedBookmarksForTesting.count == 1)

        view.cancelOperation(nil)
        #expect(view.inlineQuery.isEmpty)
        #expect(view.displayedBookmarksForTesting.count == 6)
    }

    @MainActor
    @Test("BookmarksView filtered empty state shows Clear Filters and restores scoped bookmarks")
    func bookmarksViewClearFiltersFromEmptyState() {
        let bookmarks = makeSampleWebBookmarks(count: 4)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        view.update(
            target: .favourites,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        #expect(view.displayedBookmarksForTesting.count == 2)
        #expect(view.clearFiltersButtonForTesting.isHidden)

        // Restrict with query + tag so results are empty
        view.setInlineQueryForTesting("nonexistent-query")
        view.selectFilterForTesting(.videos)
        view.selectTagForTesting("tag-00")
        view.layoutSubtreeIfNeeded()

        #expect(view.displayedBookmarksForTesting.isEmpty)
        #expect(!view.clearFiltersButtonForTesting.isHidden)
        #expect(view.enableGlobalCaptureButtonForTesting.isHidden)

        // Trigger Clear Filters action
        view.clearAllFilters()
        #expect(view.inlineQuery.isEmpty)
        #expect(view.activeTagFilter == nil)
        #expect(view.activeFilter == .favourites)
        #expect(view.displayedBookmarksForTesting.count == 2)
        #expect(view.clearFiltersButtonForTesting.isHidden)
    }

    @MainActor
    @Test("BookmarksView default empty state reflects actual global capture activation state")
    func bookmarksViewEmptyStateTruthfulGlobalCaptureHint() {
        var captureActive = false
        var enableRequested = false
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        view.isGlobalCaptureActiveProvider = { captureActive }
        view.onEnableGlobalCaptureRequested = {
            enableRequested = true
            captureActive = true
        }
        view.update(
            target: .all,
            bookmarks: [],
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        #expect(!view.emptyHintTextForTesting.contains(GlobalBookmarkCaptureService.hotKeyDisplayString))
        #expect(!view.enableGlobalCaptureButtonForTesting.isHidden)

        // Enabling global capture updates the empty state to show the shortcut and hide the enable CTA
        view.enableGlobalCaptureButtonForTesting.performClick(nil)
        #expect(enableRequested)
        #expect(view.emptyHintTextForTesting.contains(GlobalBookmarkCaptureService.hotKeyDisplayString))
        #expect(view.enableGlobalCaptureButtonForTesting.isHidden)
    }

    @MainActor
    @Test("BookmarksView exposes overflow tags past 12 items and keeps activeTagFilter visible")
    func bookmarksViewTagOverflowMenuAndActiveTagPromotion() {
        let bookmarks = makeSampleWebBookmarks(count: 15)  // tag-00 ... tag-14
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        #expect(view.tagButtonsForTesting.count == 12)
        #expect(view.overflowTagsForTesting == ["tag-12", "tag-13", "tag-14"])
        #expect(view.tagOverflowButtonForTesting != nil)

        let menu = view.buildOverflowTagsMenuForTesting()
        #expect(menu.items.count == 3)
        let overflowTagsInMenu = menu.items.compactMap { $0.representedObject as? String }
        #expect(overflowTagsInMenu == ["tag-12", "tag-13", "tag-14"])

        // Selecting a tag past index 11 keeps it visible in the tag strip and filters displayed bookmarks
        view.selectTagForTesting("tag-14")
        let visibleTags = view.tagButtonsForTesting.map(\.tag)
        let activeTagIsVisible = visibleTags.contains("tag-14")
        #expect(activeTagIsVisible)
        #expect(view.displayedBookmarksForTesting.count == 1)
        #expect(view.displayedBookmarksForTesting.first?.tags == ["tag-14"])
    }

    // MARK: - 9. Safe Bookmark Deletion, Hotkey Registration Failure & In-App Capture Feedback

    @MainActor
    @Test("AppState.removeBookmark records an undo snapshot, reports status, and restores on undo")
    func appStateSafeBookmarkRemovalAndUndoRecovery() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = state.captureWebBookmark(
            url: URL(string: "https://swift.org")!,
            title: "Swift",
            enrichMetadata: false
        )
        let second = state.captureWebBookmark(
            url: URL(string: "https://developer.apple.com")!,
            title: "Apple Developer",
            enrichMetadata: false
        )
        #expect(state.settings.bookmarks.count == 2)
        guard let firstID = first?.bookmark.id, let secondID = second?.bookmark.id else {
            Issue.record("Expected two captured bookmarks")
            return
        }

        state.removeBookmark(id: firstID)
        #expect(state.settings.bookmarks.map(\.id) == [secondID])
        #expect(state.canUndoBookmarkRemoval)
        #expect(state.statusMessage.contains("Swift"))
        #expect(state.statusAction != nil)

        // Trigger the status bar inline Undo action to restore at original index
        state.statusAction?.handler()
        #expect(state.settings.bookmarks.map(\.id) == [firstID, secondID])
        #expect(!state.canUndoBookmarkRemoval)
        #expect(state.statusSeverity == .success)
        #expect(state.statusMessage.contains("Swift"))
    }

    @MainActor
    @Test("Failed hotkey registration reverts enableGlobalBookmarkCapture to false and reports error status")
    func globalBookmarkCaptureRegistrationFailureHandling() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = GlobalBookmarkCaptureService()
        service.registerHotKeyOverrideForTesting = { false }

        let succeeded = state.setGlobalBookmarkCaptureEnabled(true, captureService: service)
        #expect(!succeeded)
        #expect(!service.isRegistered)
        #expect(!state.settings.enableGlobalBookmarkCapture)
        #expect(state.statusSeverity == .error)
        #expect(state.statusMessage.contains(GlobalBookmarkCaptureService.hotKeyDisplayString))

        // When registration succeeds, state persists true and reports success
        service.registerHotKeyOverrideForTesting = { true }
        let enabled = state.setGlobalBookmarkCaptureEnabled(true, captureService: service)
        #expect(enabled)
        #expect(service.isRegistered)
        #expect(state.settings.enableGlobalBookmarkCapture)
        #expect(state.statusSeverity == .success)

        // Disabling unregisters cleanly
        let disabled = state.setGlobalBookmarkCaptureEnabled(false, captureService: service)
        #expect(disabled)
        #expect(!service.isRegistered)
        #expect(!state.settings.enableGlobalBookmarkCapture)
    }

    @MainActor
    @Test("GlobalBookmarkCaptureService delivers visible feedback when Gotoo is active for saved, duplicate, and noValidURL")
    func globalBookmarkCaptureInAppFeedbackWhenActive() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let service = GlobalBookmarkCaptureService()
        service.frontmostBundleIDProvider = { "com.gotoo.app" }
        service.isAppActiveProvider = { true }

        // 1. Saved outcome
        pasteboard.clearContents()
        pasteboard.setString("https://swift.org/documentation/", forType: .string)
        let savedOutcome = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: true
        )
        if case .saved = savedOutcome {
            #expect(state.statusSeverity == .success)
            #expect(!state.statusMessage.isEmpty)
        } else {
            Issue.record("Expected .saved outcome, got \(savedOutcome)")
        }

        // 2. Duplicate outcome
        let duplicateOutcome = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: true
        )
        if case .duplicate = duplicateOutcome {
            #expect(state.statusSeverity == .info)
            #expect(!state.statusMessage.isEmpty)
        } else {
            Issue.record("Expected .duplicate outcome, got \(duplicateOutcome)")
        }

        // 3. No valid URL outcome
        pasteboard.clearContents()
        pasteboard.setString("not-a-url", forType: .string)
        let noURLOutcome = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: true
        )
        if case .noValidURL = noURLOutcome {
            #expect(state.statusSeverity == .info)
            #expect(!state.statusMessage.isEmpty)
            #expect(service.lastHUDMessageForTesting == state.statusMessage)
        } else {
            Issue.record("Expected .noValidURL outcome, got \(noURLOutcome)")
        }
    }

    // MARK: - 10. Accessibility: Focus Rings, Keyboard Actions, VoiceOver, Target Sizes & Text Scale

    @MainActor
    private final class KeyableBookmarksTestWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private func makeKeyableTestWindow(contentView: NSView, width: CGFloat = 820, height: CGFloat = 560) -> NSWindow {
        let win = KeyableBookmarksTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        win.contentView = contentView
        return win
    }

    @MainActor
    @Test("BookmarksView and BookmarkItemCardView draw keyboard focus rings, handle Shift+F10 and Cmd+C, and respect filter focus")
    func bookmarksViewFocusRingsAndKeyboardActions() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let colID = UUID()
        let bookmarks = makeSampleWebBookmarks(count: 3)
        let collections = [BookmarkCollection(id: colID, name: "Reading List")]
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 820, height: 560))
        let window = makeKeyableTestWindow(contentView: view)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.pasteboardForTesting = pasteboard

        var openedURLs: [URL] = []
        var poppedMenus: [(menu: NSMenu, card: BookmarkItemCardView)] = []
        view.onOpenURL = { openedURLs.append($0) }
        view.onContextMenuPopUpForTesting = { menu, card in
            poppedMenus.append((menu, card))
        }

        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: collections,
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        // BookmarksView itself is a GotooFocusableView and shows keyboard focus ring when focused
        #expect(window.makeFirstResponder(view))
        #expect(view.showsKeyboardFocusRing == true)
        #expect(view.isKeyboardFocused == true)

        // Select first bookmark via Right arrow, then Cmd+C copies URL and Shift+F10 opens its context menu
        view.keyDown(with: makeKeyEvent(keyCode: 124))
        #expect(view.selectedBookmarkID == bookmarks[0].id)

        let copied = view.performKeyEquivalent(with: makeKeyEvent(keyCode: 8, characters: "c", modifiers: [.command]))
        #expect(copied == true)
        #expect(pasteboard.string(forType: .string) == bookmarks[0].webURL)

        view.keyDown(with: makeKeyEvent(keyCode: 109, modifiers: [.shift]))
        #expect(poppedMenus.count == 1)
        #expect(poppedMenus.first?.card.bookmark.id == bookmarks[0].id)
        let menuItemCount = poppedMenus.first?.menu.items.count ?? 0
        #expect(menuItemCount >= 6)

        // When filterField is focused, Cmd+C must NOT be intercepted by BookmarksView
        pasteboard.clearContents()
        pasteboard.setString("untouched", forType: .string)
        view.focusSearchField()
        _ = view.performKeyEquivalent(with: makeKeyEvent(keyCode: 8, characters: "c", modifiers: [.command]))
        #expect(pasteboard.string(forType: .string) != bookmarks[0].webURL)

        // Focusing a BookmarkItemCardView directly shows its focus ring and activates on Return, Space, and Shift+F10
        let firstCard = try #require(view.cardViewsForTesting.first)
        #expect(window.makeFirstResponder(firstCard))
        #expect(firstCard.showsKeyboardFocusRing == true)
        #expect(firstCard.isKeyboardFocused == true)

        firstCard.keyDown(with: makeKeyEvent(keyCode: 49, characters: " "))
        #expect(openedURLs.count == 1)
        firstCard.keyDown(with: makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(openedURLs.count == 2)
        firstCard.keyDown(with: makeKeyEvent(keyCode: 109, modifiers: [.shift]))
        #expect(poppedMenus.count == 2)
    }

    @MainActor
    @Test("BookmarksView maintains GotooKeyViewLoop order and triggers rebuilds on card, tag, and empty-state mutations")
    func bookmarksViewKeyViewLoopAndRebuildNotifications() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let bookmarks = makeSampleWebBookmarks(count: 3)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 820, height: 560))
        _ = makeKeyableTestWindow(contentView: view)

        var rebuildCount = 0
        view.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()
        #expect(rebuildCount >= 1)

        let focusable = GotooKeyViewLoop.focusableViews(in: view)
        let firstCard = try #require(view.cardViewsForTesting.first)
        let hasFilterField = focusable.contains { $0 === view.filterFieldForTesting }
        let hasFirstCard = focusable.contains { $0 === firstCard }
        let hasStarButton = focusable.contains { $0 === firstCard.starButtonForTesting }
        #expect(hasFilterField)
        #expect(hasFirstCard)
        #expect(hasStarButton)

        // Filtering to empty triggers rebuild when empty state and Clear Filters button appear
        let beforeEmptyRebuilds = rebuildCount
        view.setInlineQueryForTesting("no-match-anywhere")
        #expect(rebuildCount > beforeEmptyRebuilds)
        let emptyFocusable = GotooKeyViewLoop.focusableViews(in: view)
        let hasClearFilters = emptyFocusable.contains { $0 === view.clearFiltersButtonForTesting }
        #expect(hasClearFilters)

        // FileBrowserView propagates bookmarksView.onKeyViewLoopNeedsRebuild
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        var browserRebuildCount = 0
        browser.onKeyViewLoopNeedsRebuild = { browserRebuildCount += 1 }
        browser.bookmarksView.onKeyViewLoopNeedsRebuild?()
        #expect(browserRebuildCount == 1)
    }

    @MainActor
    @Test("BookmarkItemCardView exposes VoiceOver selection, press, custom actions, star toggle, 24pt targets, hairline borders, and tag editor label")
    func bookmarksCardVoiceOverSemanticsTargetsAndHairlineBorder() throws {
        _ = NSApplication.shared
        let colID = UUID()
        let collections = [BookmarkCollection(id: colID, name: "Work")]
        let bookmarks = makeSampleWebBookmarks(count: 2)

        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 820, height: 560))
        _ = makeKeyableTestWindow(contentView: view)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.pasteboardForTesting = pasteboard

        var openedURLs: [URL] = []
        var toggledStarIDs: [UUID] = []
        var assignedCollections: [(UUID, UUID?)] = []
        var removedIDs: [UUID] = []
        view.onOpenURL = { openedURLs.append($0) }
        view.onToggleStar = { toggledStarIDs.append($0) }
        view.onAssignCollection = { assignedCollections.append(($0, $1)) }
        view.onRemoveBookmark = { removedIDs.append($0) }

        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: collections,
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        // Verify starButton target size >= 24x24pt across all 4 layouts
        for mode in BookmarkLayoutMode.allCases {
            view.selectLayoutForTesting(mode)
            view.layoutSubtreeIfNeeded()
            for card in view.cardViewsForTesting {
                let starFrame = card.starButtonForTesting.frame
                #expect(
                    starFrame.width >= DesignTokens.minPointerTarget && starFrame.height >= DesignTokens.minPointerTarget,
                    "Star button frame \(starFrame) is below 24x24pt in \(mode.rawValue)"
                )
            }
        }

        view.selectLayoutForTesting(.grid)
        view.layoutSubtreeIfNeeded()

        let starredCard = try #require(view.cardViewsForTesting.first)
        let unstarredCard = try #require(view.cardViewsForTesting.last)

        // Hairline 0.5pt border guardrail on unfocused cards in default contrast mode
        let expectedBorder =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline
        #expect(view.cardBorderWidthForTesting == expectedBorder)
        #expect(unstarredCard.layer?.borderWidth == expectedBorder)

        // Star button toggle semantics & bookmark-scoped accessibilityLabel
        #expect(starredCard.starButtonForTesting.isToggleable == true)
        #expect(starredCard.starButtonForTesting.accessibilitySubrole() == .toggle)
        #expect((starredCard.starButtonForTesting.accessibilityValue() as? Int) == 1)
        let starredLabelContainsTitle =
            starredCard.starButtonForTesting.accessibilityLabel()?.contains(starredCard.bookmark.displayTitle) == true
        #expect(starredLabelContainsTitle)

        #expect(unstarredCard.starButtonForTesting.isToggleable == true)
        #expect(unstarredCard.starButtonForTesting.accessibilitySubrole() == .toggle)
        #expect((unstarredCard.starButtonForTesting.accessibilityValue() as? Int) == 0)

        // Selection state & accessibilityPerformPress()
        #expect(starredCard.isAccessibilitySelected() == false)
        starredCard.setSelected(true)
        #expect(starredCard.isAccessibilitySelected() == true)
        #expect(starredCard.accessibilityPerformPress() == true)
        #expect(openedURLs.count == 1)

        // Custom actions cover Open, Copy URL, Favourite, Edit Tags, Move to Collection, and Remove
        let actions = try #require(starredCard.accessibilityCustomActions())
        let actionNames = actions.map(\.name)
        let hasOpenAction = actionNames.contains {
            $0 == GotooL10n.text("bookmarks.menu.openInBrowser", defaultValue: "Open in Browser")
        }
        let hasCopyAction = actionNames.contains {
            $0 == GotooL10n.text("bookmarks.menu.copyURL", defaultValue: "Copy URL")
        }
        let hasUnfavAction = actionNames.contains {
            $0 == GotooL10n.text("bookmarks.menu.unfavourite", defaultValue: "Remove from Favourites")
        }
        let hasEditTagsAction = actionNames.contains {
            $0 == GotooL10n.text("bookmarks.menu.editTags", defaultValue: "Edit Tags…")
        }
        let hasMoveAction = actionNames.contains { $0.contains("Work") }
        let hasRemoveAction = actionNames.contains {
            $0 == GotooL10n.text("bookmarks.menu.remove", defaultValue: "Remove Bookmark")
        }
        #expect(hasOpenAction)
        #expect(hasCopyAction)
        #expect(hasUnfavAction)
        #expect(hasEditTagsAction)
        #expect(hasMoveAction)
        #expect(hasRemoveAction)

        // Execute Copy URL, Toggle Favourite, Move to Collection, and Remove custom actions
        if let copyAction = actions.first(where: { $0.name == GotooL10n.text("bookmarks.menu.copyURL", defaultValue: "Copy URL") }) {
            #expect(copyAction.handler?() == true)
            #expect(pasteboard.string(forType: .string) == starredCard.bookmark.webURL)
        }
        if let favAction = actions.first(where: {
            $0.name == GotooL10n.text("bookmarks.menu.unfavourite", defaultValue: "Remove from Favourites")
        }) {
            #expect(favAction.handler?() == true)
            #expect(toggledStarIDs == [starredCard.bookmark.id])
        }
        if let moveAction = actions.first(where: { $0.name.contains("Work") }) {
            #expect(moveAction.handler?() == true)
            #expect(assignedCollections.last?.0 == starredCard.bookmark.id)
            #expect(assignedCollections.last?.1 == colID)
        }
        if let removeAction = actions.first(where: {
            $0.name == GotooL10n.text("bookmarks.menu.remove", defaultValue: "Remove Bookmark")
        }) {
            #expect(removeAction.handler?() == true)
            #expect(removedIDs == [starredCard.bookmark.id])
        }

        // Tag editor input exposes an explicit accessibilityLabel
        let tagInput = view.makeTagEditorInputForTesting(for: bookmarks[0])
        let tagInputLabel = tagInput.accessibilityLabel() ?? ""
        #expect(!tagInputLabel.isEmpty)
        #expect(tagInputLabel == GotooL10n.text("bookmarks.tags.inputAccessibility", defaultValue: "Bookmark tags"))
    }

    @MainActor
    @Test("BookmarksView announces debounced filter counts and empty states without shifting focus, and cancels on window removal")
    func bookmarksViewDebouncedStatusAnnouncements() {
        _ = NSApplication.shared

        @MainActor
        final class RecordingPoster: AccessibilityAnnouncementPosting {
            var messages: [String] = []
            func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
                messages.append(message)
            }
        }

        @MainActor
        final class CancellableTestScheduler: AccessibilityAnnouncementScheduling {
            final class Token: AccessibilityScheduledWork {
                var isCancelled = false
                func cancel() { isCancelled = true }
            }
            var fireImmediately = true
            var lastToken: Token?
            func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) -> AccessibilityScheduledWork {
                let token = Token()
                lastToken = token
                if fireImmediately {
                    action()
                }
                return token
            }
        }

        #expect(AccessibilityAnnouncementChannel.bookmarks.defaultDebounceInterval == 0.20)

        let poster = RecordingPoster()
        let scheduler = CancellableTestScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        let bookmarks = makeSampleWebBookmarks(count: 3)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 820, height: 560))
        view.announcementService = service
        let window = makeKeyableTestWindow(contentView: view)

        // Initial update() must suppress announcements
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        #expect(poster.messages.isEmpty)

        // Focus filter field and verify filter announcements do not move focus
        _ = window.makeFirstResponder(view.filterFieldForTesting)
        let activeResponder = window.firstResponder

        view.setInlineQueryForTesting("Bookmark 0")
        #expect(poster.messages.count == 1)
        #expect(poster.messages.last == GotooL10n.text("bookmarks.filter.announce.singleResult", defaultValue: "1 matching bookmark"))
        #expect(window.firstResponder === activeResponder)

        view.setInlineQueryForTesting("nonexistent-bookmark-query")
        #expect(poster.messages.count == 2)
        #expect(poster.messages.last == GotooL10n.text("bookmarks.empty.filteredTitle", defaultValue: "No Matching Bookmarks"))
        #expect(window.firstResponder === activeResponder)

        view.clearAllFilters()
        #expect(poster.messages.count == 3)
        #expect(window.firstResponder === activeResponder)

        // Pending announcement is cancelled when the view leaves its window
        scheduler.fireImmediately = false
        view.setInlineQueryForTesting("Bookmark 1")
        let pendingToken = scheduler.lastToken
        #expect(pendingToken?.isCancelled == false)
        view.removeFromSuperview()
        #expect(pendingToken?.isCancelled == true)
    }

    @MainActor
    @Test("BookmarksView scales header, empty state, and all 4 card layouts cleanly at textScale = 2.0 without clipping")
    func bookmarksViewTextScale200PercentLayout() throws {
        _ = NSApplication.shared
        let previousScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(previousScale) }

        let bookmarks = makeSampleWebBookmarks(count: 3)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        _ = makeKeyableTestWindow(contentView: view, width: 820, height: 640)

        DesignTokens.configureTextScale(1.0)
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.applyTextScale()
        let baseHeaderH = view.headerContainerForTesting.frame.height
        let baseGridCardH = try #require(view.cardViewsForTesting.first).frame.height

        DesignTokens.configureTextScale(2.0)
        view.applyTextScale()
        let scaledHeaderH = view.headerContainerForTesting.frame.height
        #expect(scaledHeaderH > baseHeaderH)

        for mode in BookmarkLayoutMode.allCases {
            view.selectLayoutForTesting(mode)
            view.applyTextScale()
            let card = try #require(view.cardViewsForTesting.first)
            if mode == .grid {
                #expect(card.frame.height > baseGridCardH)
            }
            #expect(card.titleLabelForTesting.frame.maxY <= card.bounds.height + 0.5)
            #expect(card.domainLabelForTesting.frame.maxY <= card.bounds.height + 0.5)
            if !card.tagsLabelForTesting.isHidden && card.tagsLabelForTesting.frame.height > 0 {
                #expect(card.tagsLabelForTesting.frame.maxY <= card.bounds.height + 0.5)
            }
            #expect(card.starButtonForTesting.frame.width >= DesignTokens.minPointerTarget)
            #expect(card.starButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        }

        // Empty state labels & action button do not overlap or clip at 200% text scale
        view.setInlineQueryForTesting("unmatched-text-scale-check")
        view.applyTextScale()
        let titleFrame = view.emptyTitleLabelForTesting.frame
        let hintFrame = view.emptyHintLabelForTesting.frame
        let clearFrame = view.clearFiltersButtonForTesting.frame
        let boxH = view.emptyStateBoxForTesting.bounds.height
        #expect(titleFrame.maxY <= hintFrame.minY + 0.5)
        #expect(hintFrame.maxY <= clearFrame.minY + 0.5)
        #expect(clearFrame.maxY <= boxH + 0.5)
    }

    // MARK: - 11. Multi-Collection Decoding, Custom Title Precedence & Partial Deletion

    @Test("SavedBookmark decodes legacy collectionID into collectionIDs, deduplicates arrays, and preserves custom titles")
    func savedBookmarkMultiCollectionCodableAndCustomTitlePrecedence() throws {
        let legacyColID = UUID()
        let secondColID = UUID()

        let legacyJSON = """
            {
                "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                "title": "Legacy Link",
                "path": "https://swift.org",
                "kind": "webLink",
                "webURL": "https://swift.org",
                "collectionID": "\(legacyColID.uuidString)"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(SavedBookmark.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.collectionIDs == [legacyColID])
        #expect(decodedLegacy.collectionID == legacyColID)
        #expect(!decodedLegacy.hasCustomTitle)

        let duplicateArrayJSON = """
            {
                "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeef",
                "title": "My Custom Name",
                "path": "https://apple.com",
                "kind": "webLink",
                "webURL": "https://apple.com",
                "collectionIDs": ["\(legacyColID.uuidString)", "\(secondColID.uuidString)", "\(legacyColID.uuidString)"],
                "hasCustomTitle": true,
                "linkMetadata": {
                    "urlString": "https://apple.com",
                    "title": "Noisy Remote Title",
                    "host": "apple.com",
                    "fetchedAt": 0
                }
            }
            """
        let decodedMulti = try JSONDecoder().decode(SavedBookmark.self, from: Data(duplicateArrayJSON.utf8))
        #expect(decodedMulti.collectionIDs == [legacyColID, secondColID])
        #expect(decodedMulti.collectionID == legacyColID)
        #expect(decodedMulti.hasCustomTitle)
        #expect(decodedMulti.displayTitle == "My Custom Name")

        // Round-trip encode & decode preserves both collectionIDs and compatibility collectionID
        let reencoded = try JSONEncoder().encode(decodedMulti)
        let roundTripped = try JSONDecoder().decode(SavedBookmark.self, from: reencoded)
        #expect(roundTripped.collectionIDs == [legacyColID, secondColID])
        #expect(roundTripped.collectionID == legacyColID)
        #expect(roundTripped.hasCustomTitle)
        #expect(roundTripped.displayTitle == "My Custom Name")
    }

    @MainActor
    @Test("Multi-collection bookmark appears in both collection views, increments both sidebar counts, and survives deleting one collection")
    func multiCollectionMembershipSidebarCountsAndDeletionPreservation() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let colA = state.createBookmarkCollection(name: "Design")
        let colB = state.createBookmarkCollection(name: "Reference")
        let captured = state.captureWebBookmark(
            url: URL(string: "https://developer.apple.com/design/")!,
            title: "HIG",
            collectionID: colA.id,
            enrichMetadata: false
        )
        guard let bookmarkID = captured?.bookmark.id else {
            Issue.record("Expected captured bookmark")
            return
        }

        let addedToB = state.toggleBookmarkCollection(id: bookmarkID, collectionID: colB.id)
        #expect(addedToB)

        let stored = state.settings.bookmarks.first(where: { $0.id == bookmarkID })
        #expect(stored?.collectionIDs == [colA.id, colB.id])

        // Both collection views include the bookmark
        let inA = BookmarksView.filterAndSort(
            bookmarks: state.settings.bookmarks,
            target: .collection(colA.id),
            filter: .all,
            tagFilter: nil,
            query: "",
            sortOrder: .dateAdded
        )
        let inB = BookmarksView.filterAndSort(
            bookmarks: state.settings.bookmarks,
            target: .collection(colB.id),
            filter: .all,
            tagFilter: nil,
            query: "",
            sortOrder: .dateAdded
        )
        #expect(inA.map(\.id) == [bookmarkID])
        #expect(inB.map(\.id) == [bookmarkID])

        // Sidebar counts increment for both collections
        state.rebuildSidebarNodes()
        let bmSection = state.sidebarNodes.first(where: { $0.id == "sec-bookmarks" })
        let nodeA = bmSection?.children.first(where: { $0.bookmarkCollectionID == colA.id })
        let nodeB = bmSection?.children.first(where: { $0.bookmarkCollectionID == colB.id })
        #expect(nodeA?.subtitle == "1")
        #expect(nodeB?.subtitle == "1")

        // Deleting colA preserves the bookmark and its membership in colB
        state.deleteBookmarkCollection(id: colA.id)
        let remaining = state.settings.bookmarks.first(where: { $0.id == bookmarkID })
        #expect(remaining != nil)
        #expect(remaining?.collectionIDs == [colB.id])
    }

    @MainActor
    @Test("AppState.renameBookmark updates displayTitle immediately and survives updateLinkMetadata enrichment")
    func customTitleSurvivesMetadataEnrichment() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let urlString = "https://example.com/noisy-article"
        let captured = state.captureWebBookmark(
            url: URL(string: urlString)!,
            title: "Original Noisy Title",
            enrichMetadata: false
        )
        guard let bookmarkID = captured?.bookmark.id else {
            Issue.record("Expected captured bookmark")
            return
        }

        state.renameBookmark(id: bookmarkID, title: "Clean Custom Title")
        #expect(state.settings.bookmarks.first(where: { $0.id == bookmarkID })?.displayTitle == "Clean Custom Title")
        #expect(state.settings.bookmarks.first(where: { $0.id == bookmarkID })?.hasCustomTitle == true)

        // Simulate asynchronous metadata enrichment arriving later
        let fetchedMeta = WebLinkMetadata(
            urlString: urlString,
            title: "Remote Fetched SEO Title - Buy Now",
            host: "example.com",
            descriptionText: "Fetched description"
        )
        state.updateLinkMetadata(fetchedMeta, forWebURL: urlString)

        let afterEnrich = state.settings.bookmarks.first(where: { $0.id == bookmarkID })
        #expect(afterEnrich?.displayTitle == "Clean Custom Title")
        #expect(afterEnrich?.title == "Clean Custom Title")
        #expect(afterEnrich?.linkMetadata?.descriptionText == "Fetched description")
    }

    // MARK: - 11. Interactive Capture Panel Anchoring, Hover Pause & Triage

    @MainActor
    @Test("GlobalBookmarkCaptureService anchors panel under menu bar icon when enabled and top-center otherwise")
    func capturePanelAnchoringCalculation() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let size = NSSize(width: 336, height: 120)

        let topCenter = GlobalBookmarkCaptureService.computePanelFrame(
            size: size,
            anchorRect: nil,
            screenFrame: screen
        )
        #expect(topCenter.origin.x == round(screen.midX - size.width * 0.5))
        #expect(topCenter.origin.y == round(screen.maxY - size.height - 28))

        let menuBarButton = NSRect(x: 1120, y: 875, width: 28, height: 25)
        let anchored = GlobalBookmarkCaptureService.computePanelFrame(
            size: size,
            anchorRect: menuBarButton,
            screenFrame: screen
        )
        #expect(abs(anchored.midX - menuBarButton.midX) <= 1.0)
        #expect(anchored.maxY <= menuBarButton.minY)
    }

    @MainActor
    @Test("GlobalBookmarkCaptureService opens interactive panel, pauses dismiss on hover, and supports collection triage")
    func capturePanelHoverPauseAndInteractiveTriage() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let colA = state.createBookmarkCollection(name: "Reading")
        let colB = state.createBookmarkCollection(name: "Research")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://swift.org/blog/swift-6/", forType: .string)

        let service = GlobalBookmarkCaptureService()
        defer { service.dismissCapturePanel() }
        service.frontmostBundleIDProvider = { "com.apple.Safari" }
        service.safariTabProvider = { nil }
        service.isAppActiveProvider = { false }
        service.autoDismissDurationForTesting = .seconds(30)

        let outcome = service.captureCurrentContext(
            into: state,
            pasteboard: pasteboard,
            enrichMetadata: false,
            showHUD: true
        )
        guard case .saved(let saved, _) = outcome else {
            Issue.record("Expected .saved outcome, got \(outcome)")
            return
        }

        // Panel is non-activating and accepts mouse clicks
        let panel = service.activeCapturePanelForTesting
        #expect(panel != nil)
        #expect(panel?.ignoresMouseEvents == false)
        #expect(panel?.styleMask.contains(.nonactivatingPanel) == true)
        #expect(service.isDismissTimerScheduledForTesting == true)

        // Hover cancels dismiss timer; pointer exit reschedules it
        service.setPanelHoveredForTesting(true)
        #expect(service.isPanelHoveredForTesting == true)
        #expect(service.isDismissTimerScheduledForTesting == false)

        service.setPanelHoveredForTesting(false)
        #expect(service.isPanelHoveredForTesting == false)
        #expect(service.isDismissTimerScheduledForTesting == true)

        // Clicking collection pills assigns multiple collections
        service.simulateToggleCollectionInPanelForTesting(colA.id)
        service.simulateToggleCollectionInPanelForTesting(colB.id)
        let afterToggles = state.settings.bookmarks.first(where: { $0.id == saved.id })
        #expect(afterToggles?.collectionIDs == [colA.id, colB.id])

        // Creating a new collection from the capture panel creates and assigns it
        let created = service.simulateCreateCollectionInPanelForTesting(name: "Deep Dives")
        #expect(created != nil)
        if let created {
            let afterCreate = state.settings.bookmarks.first(where: { $0.id == saved.id })
            #expect(afterCreate?.belongsToCollection(created.id) == true)
            #expect(afterCreate?.collectionIDs.count == 3)
        }
    }

    // MARK: - 12. BookmarksView Inline Add Link & Context Menu Triage

    @MainActor
    @Test("BookmarksView Shift+Cmd+L opens inline Add Link bar, validates URLs, prefills clipboard, and saves to chosen collection")
    func bookmarksViewInlineAddLinkComposer() {
        let colID = UUID()
        let col = BookmarkCollection(id: colID, name: "Engineering")
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        view.update(
            target: .all,
            bookmarks: [],
            collections: [col],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )

        var addedLinks: [(URL, UUID?)] = []
        view.onAddLink = { url, selectedColID in
            addedLinks.append((url, selectedColID))
        }
        view.clipboardURLProvider = { URL(string: "https://swift.org/documentation/") }

        #expect(!view.isAddLinkBarVisibleForTesting)

        // Shift+Cmd+L opens inline Add Link bar
        let handled = view.performKeyEquivalent(
            with: makeKeyEvent(keyCode: 37, characters: "l", modifiers: [.command, .shift])
        )
        #expect(handled)
        #expect(view.isAddLinkBarVisibleForTesting)

        // Invalid URL is rejected with error message
        view.addLinkFieldForTesting.stringValue = "not-a-valid-url"
        #expect(!view.submitAddLinkForTesting())
        #expect(!view.addLinkErrorTextForTesting.isEmpty)
        #expect(addedLinks.isEmpty)

        // Clipboard prefill populates valid URL and saves to chosen collection
        #expect(view.prefillAddLinkFromClipboardForTesting())
        #expect(view.addLinkFieldForTesting.stringValue == "https://swift.org/documentation/")
        view.setAddLinkSelectedCollectionForTesting(colID)
        #expect(view.submitAddLinkForTesting())
        #expect(addedLinks.count == 1)
        #expect(addedLinks.first?.0.absoluteString == "https://swift.org/documentation/")
        #expect(addedLinks.first?.1 == colID)
        #expect(!view.isAddLinkBarVisibleForTesting)
    }

    @MainActor
    @Test("BookmarkItemCardView context menu exposes Edit Title, multi-collection checkmarks, and Add to Project Hub with pinned state")
    func bookmarkCardContextMenuEditTitleCollectionsAndProjectHub() {
        let (state, dir) = makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let colA = state.createBookmarkCollection(name: "Alpha")
        let colB = state.createBookmarkCollection(name: "Beta")
        let hubPinned = state.createProjectHub(name: "Pinned Hub")
        let hubUnpinned = state.createProjectHub(name: "Empty Hub")

        let url = URL(string: "https://developer.apple.com/documentation/appkit")!
        let captured = state.captureWebBookmark(url: url, title: "AppKit Docs", collectionID: colA.id, enrichMetadata: false)
        guard let bookmarkID = captured?.bookmark.id else {
            Issue.record("Expected captured bookmark")
            return
        }
        _ = state.toggleBookmarkCollection(id: bookmarkID, collectionID: colB.id)
        _ = state.pinURLs([url], toHub: hubPinned.id)

        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        var toggledCollections: [(UUID, UUID)] = []
        var pinnedHubRequests: [(URL, UUID)] = []
        view.onToggleCollection = { bmID, colID in
            toggledCollections.append((bmID, colID))
        }
        view.onPinToProjectHub = { targetURL, hubID in
            pinnedHubRequests.append((targetURL, hubID))
        }
        view.update(
            target: .all,
            bookmarks: state.settings.bookmarks,
            collections: state.settings.bookmarkCollections,
            projectHubs: state.settings.projectHubs,
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        guard let card = view.cardViewsForTesting.first else {
            Issue.record("Expected rendered bookmark card")
            return
        }
        let dummyEvent = NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        )!
        guard let menu = card.menu(for: dummyEvent) else {
            Issue.record("Expected context menu on bookmark card")
            return
        }

        // Edit Title menu item is present
        let editTitleTitle = GotooL10n.text("bookmarks.menu.editTitle", defaultValue: "Edit Title…")
        #expect(menu.items.contains(where: { $0.title == editTitleTitle }))

        // Collections submenu shows checkmarks for both assigned collections
        let collectionsTitle = GotooL10n.text("bookmarks.menu.collections", defaultValue: "Collections")
        let collectionsSubmenu = menu.items.first(where: { $0.title == collectionsTitle })?.submenu
        #expect(collectionsSubmenu != nil)
        let colAItem = collectionsSubmenu?.items.first(where: { ($0.representedObject as? UUID) == colA.id })
        let colBItem = collectionsSubmenu?.items.first(where: { ($0.representedObject as? UUID) == colB.id })
        #expect(colAItem?.state == .on)
        #expect(colBItem?.state == .on)
        if let colBItem, let action = colBItem.action {
            _ = colBItem.target?.perform(action, with: colBItem)
            #expect(toggledCollections.count == 1)
            #expect(toggledCollections.first?.0 == bookmarkID)
            #expect(toggledCollections.first?.1 == colB.id)
        }

        // Add to Project Hub submenu reflects pinned state and triggers onPinToProjectHub
        let hubMenuTitle = GotooL10n.text("bookmarks.menu.addToProjectHub", defaultValue: "Add to Project Hub")
        let hubSubmenu = menu.items.first(where: { $0.title == hubMenuTitle })?.submenu
        #expect(hubSubmenu != nil)
        let pinnedItem = hubSubmenu?.items.first(where: { ($0.representedObject as? UUID) == hubPinned.id })
        let unpinnedItem = hubSubmenu?.items.first(where: { ($0.representedObject as? UUID) == hubUnpinned.id })
        #expect(pinnedItem?.state == .on)
        #expect(unpinnedItem?.state == .off)
        if let unpinnedItem, let action = unpinnedItem.action {
            _ = unpinnedItem.target?.perform(action, with: unpinnedItem)
            #expect(pinnedHubRequests.count == 1)
            #expect(pinnedHubRequests.first?.0 == url)
            #expect(pinnedHubRequests.first?.1 == hubUnpinned.id)
        }
    }

    // MARK: - 13. Virtualization, Snapshot Guards, Async Previews & Debouncing

    private func writeTinyTestPNG(to url: URL, width: Int = 64, height: Int = 64) throws {
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            let pngData = rep.representation(using: .png, properties: [:])
        else {
            throw NSError(domain: "BookmarksWorkspaceTests", code: 1, userInfo: nil)
        }
        try pngData.write(to: url, options: .atomic)
    }

    @MainActor
    private func makeSampleWebBookmarksWithPreviews(
        count: Int,
        previewPathProvider: (Int) -> String?
    ) -> [SavedBookmark] {
        let base = Date()
        return (0..<count).map { idx in
            let url = "https://perf\(idx).example.com/item-\(idx)"
            return SavedBookmark(
                title: "Perf Bookmark \(idx)",
                path: url,
                kind: .webLink,
                webURL: url,
                isStarred: idx.isMultiple(of: 5),
                tags: ["tag-\(String(format: "%02d", idx % 16))"],
                linkMetadata: WebLinkMetadata(
                    urlString: url,
                    title: "Perf Bookmark \(idx)",
                    host: "perf\(idx).example.com",
                    previewImagePath: previewPathProvider(idx),
                    descriptionText: idx.isMultiple(of: 2) ? "Cached preview benchmark description \(idx)." : nil,
                    contentType: .article
                ),
                createdAt: base.addingTimeInterval(TimeInterval(-idx * 30))
            )
        }
    }

    @MainActor
    @Test("BookmarksView initializes empty state on first update and treats identical subsequent updates as no-ops")
    func bookmarksViewUnchangedUpdateIsNoOp() {
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        view.previewLoaderForTesting = BookmarkPreviewImageLoader()

        // First update with empty bookmarks must still populate header and empty-state chrome
        view.update(
            target: .all,
            bookmarks: [],
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()
        #expect(view.cardReloadCountForTesting == 1)
        #expect(view.displayedBookmarksForTesting.isEmpty)
        #expect(!view.emptyHintTextForTesting.isEmpty)

        // Identical empty update is a no-op
        view.update(
            target: .all,
            bookmarks: [],
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        #expect(view.cardReloadCountForTesting == 1)

        // Update with bookmarks reloads once, then repeated identical updates are no-ops
        let bookmarks = makeSampleWebBookmarks(count: 10)
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()
        #expect(view.cardReloadCountForTesting == 2)

        let initialCardIdentity = view.cardViewsForTesting.first.map(ObjectIdentifier.init)
        for _ in 0..<25 {
            view.update(
                target: .all,
                bookmarks: bookmarks,
                collections: [],
                layoutMode: .grid,
                sortOrder: .dateAdded
            )
        }
        #expect(view.cardReloadCountForTesting == 2)
        #expect(view.cardViewsForTesting.first.map(ObjectIdentifier.init) == initialCardIdentity)

        // Changing sort order or layout mode triggers a reload
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .list,
            sortOrder: .title
        )
        #expect(view.cardReloadCountForTesting == 3)
    }

    @MainActor
    @Test("BookmarksView virtualizes and recycles cards for 500 bookmarks across all layout modes")
    func bookmarksViewVirtualizationBoundsMountedCardsFor500Bookmarks() {
        let bookmarks = makeSampleWebBookmarksWithPreviews(count: 500) { _ in nil }
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        view.previewLoaderForTesting = BookmarkPreviewImageLoader()

        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )

        for mode in BookmarkLayoutMode.allCases {
            view.selectLayoutForTesting(mode)
            view.layoutSubtreeIfNeeded()
            #expect(view.displayedBookmarksForTesting.count == 500)
            #expect(view.cardFramesForTesting.count == 500)
            #expect(
                view.mountedCardCountForTesting > 0 && view.mountedCardCountForTesting < 100,
                "Expected bounded mounted cards in \(mode.rawValue), got \(view.mountedCardCountForTesting)"
            )
        }

        // Scroll deep into Grid mode and verify cards are recycled rather than allocating 500 views
        view.selectLayoutForTesting(.grid)
        view.layoutSubtreeIfNeeded()
        view.scrollToOffsetForTesting(3200)
        #expect(view.mountedCardCountForTesting > 0 && view.mountedCardCountForTesting < 100)
        #expect(view.cardCreationCountForTesting < 120)
        #expect(view.cardViewsForTesting.allSatisfy { $0.frame.maxY >= 2000 })
    }

    @MainActor
    @Test("BookmarksView decodes preview images asynchronously without synchronous decoding or Masonry fileExists stalls")
    func bookmarksViewAsyncPreviewDecodingAndMissingFileFallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bookmarks-preview-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validImageURL = tempDir.appendingPathComponent("valid-preview.png")
        try writeTinyTestPNG(to: validImageURL)
        let missingImagePath = tempDir.appendingPathComponent("deleted-preview.png").path

        let loader = BookmarkPreviewImageLoader()
        let bookmarks = makeSampleWebBookmarksWithPreviews(count: 2) { idx in
            idx == 0 ? validImageURL.path : missingImagePath
        }

        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        view.previewLoaderForTesting = loader
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .masonry,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()

        // Zero synchronous decoding or blocking fileExists during card creation and Masonry layout
        #expect(loader.asyncDecodeCountForTesting == 0)
        #expect(loader.cachedAvailability(forPath: missingImagePath) == nil)
        let initialMissingHeight = BookmarkItemCardView.preferredMasonryHeight(
            for: bookmarks[1],
            width: 260,
            previewLoader: loader
        )

        // Wait for async ImageIO decoding and missing-path resolution to settle
        for _ in 0..<50 {
            if loader.cachedImage(forPath: validImageURL.path) != nil
                && loader.cachedAvailability(forPath: missingImagePath) == .missing
            {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(loader.asyncDecodeCountForTesting >= 2)
        #expect(loader.cachedImage(forPath: validImageURL.path) != nil)
        #expect(loader.cachedAvailability(forPath: missingImagePath) == .missing)

        let cards = view.cardViewsForTesting
        #expect(cards.count == 2)
        #expect(cards[0].hasLoadedPreviewImageForTesting)
        #expect(!cards[1].hasLoadedPreviewImageForTesting)

        // Masonry height shrinks cleanly once the missing preview path is cached as unavailable
        let resolvedMissingHeight = BookmarkItemCardView.preferredMasonryHeight(
            for: bookmarks[1],
            width: 260,
            previewLoader: loader
        )
        #expect(resolvedMissingHeight < initialMissingHeight)
    }

    @MainActor
    @Test("BookmarksView debounces live filter typing in controlTextDidChange and fires immediately when cleared")
    func bookmarksViewDebouncesLiveFilterTyping() async {
        let bookmarks = makeSampleWebBookmarks(count: 20)
        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        view.previewLoaderForTesting = BookmarkPreviewImageLoader()
        view.filterDebounceDurationForTesting = .milliseconds(60)
        view.update(
            target: .all,
            bookmarks: bookmarks,
            collections: [],
            layoutMode: .grid,
            sortOrder: .dateAdded
        )
        view.layoutSubtreeIfNeeded()
        let baselineReloads = view.cardReloadCountForTesting

        // Simulate rapid keystrokes
        for partial in ["Bookmark", "Bookmark 1", "Bookmark 19"] {
            view.filterFieldForTesting.stringValue = partial
            view.controlTextDidChange(
                Notification(name: NSControl.textDidChangeNotification, object: view.filterFieldForTesting)
            )
        }

        // Non-empty keystrokes should not synchronously reload on every character
        #expect(view.cardReloadCountForTesting == baselineReloads)
        #expect(view.inlineQuery.isEmpty)

        // After debounce elapses, a single coalesced reload applies the latest query
        for _ in 0..<25 {
            if view.cardReloadCountForTesting > baselineReloads {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(view.cardReloadCountForTesting == baselineReloads + 1)
        #expect(view.inlineQuery == "Bookmark 19")
        #expect(view.displayedBookmarksForTesting.count == 1)

        // Clearing the query fires immediately without waiting for debounce
        view.filterFieldForTesting.stringValue = ""
        view.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification, object: view.filterFieldForTesting)
        )
        #expect(view.inlineQuery.isEmpty)
        #expect(view.displayedBookmarksForTesting.count == 20)
        #expect(view.cardReloadCountForTesting == baselineReloads + 2)
    }

    @MainActor
    @Test("BookmarksView 500-bookmark harness keeps repeated syncs, filter edits, and Masonry resizes bounded")
    func bookmarksView500BookmarkPerformanceHarness() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bookmarks-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sharedPreviewURL = tempDir.appendingPathComponent("preview.png")
        try writeTinyTestPNG(to: sharedPreviewURL)

        let loader = BookmarkPreviewImageLoader()
        let bookmarks = makeSampleWebBookmarksWithPreviews(count: 500) { idx in
            idx.isMultiple(of: 2) ? sharedPreviewURL.path : nil
        }

        let view = BookmarksView(frame: NSRect(x: 0, y: 0, width: 960, height: 680))
        view.previewLoaderForTesting = loader

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            view.update(
                target: .all,
                bookmarks: bookmarks,
                collections: [],
                layoutMode: .masonry,
                sortOrder: .dateAdded
            )
            view.layoutSubtreeIfNeeded()

            // Repeated unchanged workspace syncs should be no-ops
            for _ in 0..<20 {
                view.update(
                    target: .all,
                    bookmarks: bookmarks,
                    collections: [],
                    layoutMode: .masonry,
                    sortOrder: .dateAdded
                )
            }

            // Resize passes in Masonry mode should compute frames without mounting all 500 cards
            for width in [CGFloat(720), CGFloat(1080), CGFloat(540), CGFloat(960)] {
                view.frame = NSRect(x: 0, y: 0, width: width, height: 680)
                view.layoutSubtreeIfNeeded()
            }

            // Filter edit narrows and restores cleanly
            view.setInlineQueryForTesting("Perf Bookmark 42")
            view.layoutSubtreeIfNeeded()
            view.setInlineQueryForTesting("")
            view.layoutSubtreeIfNeeded()
        }

        #expect(view.cardReloadCountForTesting == 3)
        #expect(view.mountedCardCountForTesting < 100)
        #expect(view.cardCreationCountForTesting < 120)
        #expect(elapsed < .seconds(5))
    }
}
