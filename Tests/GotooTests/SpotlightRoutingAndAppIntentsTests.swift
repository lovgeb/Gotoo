import AppIntents
import AppKit
import CoreSpotlight
import Foundation
import Testing
@testable import GotooCore

@Suite("Spotlight Indexing, Continuation Routing & Expanded AppIntents Tests", .serialized)
struct SpotlightRoutingAndAppIntentsTests {

    @MainActor
    private final class MockSpotlightIndex: SpotlightSearchableIndex {
        var indexedBatches: [[CSSearchableItem]] = []
        var deletedIdentifierBatches: [[String]] = []
        var deletedDomainBatches: [[String]] = []
        var storedItemsByID: [String: CSSearchableItem] = [:]

        func indexSearchableItems(_ items: [CSSearchableItem]) {
            indexedBatches.append(items)
            for item in items {
                storedItemsByID[item.uniqueIdentifier] = item
            }
        }

        func deleteSearchableItems(withIdentifiers identifiers: [String]) {
            deletedIdentifierBatches.append(identifiers)
            for id in identifiers {
                storedItemsByID.removeValue(forKey: id)
            }
        }

        func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) {
            deletedDomainBatches.append(domainIdentifiers)
            let domainSet = Set(domainIdentifiers)
            storedItemsByID = storedItemsByID.filter { _, item in
                guard let domain = item.domainIdentifier else { return true }
                return !domainSet.contains(domain)
            }
        }
    }

    private func makeTempDir(_ prefix: String = "gotoo-spotlight-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 1. Incremental Spotlight Indexing, Rename, Delete, Archive & PrivacyGuard

    @MainActor
    @Test("SpotlightIndexCoordinator performs incremental upsert, rename update, single-item delete, archive exclusion, and PrivacyGuard filtering")
    func spotlightIncrementalDiffAndFiltering() throws {
        let dir = try makeTempDir("gotoo-spotlight-diff")
        defer { cleanup(dir) }

        let mockIndex = MockSpotlightIndex()
        let coordinator = SpotlightIndexCoordinator(searchableIndex: mockIndex, debounceInterval: .zero)

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings()
        )
        state.spotlightCoordinatorForTesting = coordinator

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let sensitiveKeyPath = "\(homePath)/.ssh/id_rsa"
        let safeFolderPath = dir.appendingPathComponent("Projects", isDirectory: true).path

        let ws1 = SavedWorkspace(
            name: "Alpha Space",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [safeFolderPath, sensitiveKeyPath])]
        )
        let ws2 = SavedWorkspace(
            name: "Beta Space",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir.path])]
        )
        let activeHub = ProjectHub(
            name: "Active Hub",
            items: [
                ProjectHubItem(kind: .folder, title: "Docs", target: safeFolderPath, isDirectory: true),
                ProjectHubItem(kind: .file, title: "id_rsa", target: sensitiveKeyPath, isDirectory: false),
            ],
            isArchived: false
        )
        let archivedHub = ProjectHub(
            name: "Archived Hub",
            items: [],
            isArchived: true
        )
        let collection = BookmarkCollection(name: "Reading List")
        let linkURL = try #require(URL(string: "https://swift.org/documentation/"))
        let savedLink = SavedBookmark(
            title: "Swift Documentation",
            path: linkURL.absoluteString,
            iconName: "globe",
            kind: .webLink,
            webURL: linkURL.absoluteString,
            collectionID: collection.id
        )
        let localBookmark = SavedBookmark(
            title: "Secret Key",
            path: sensitiveKeyPath,
            iconName: "doc.fill",
            kind: .localFile,
            collectionID: collection.id
        )

        state.updateSettings { s in
            s.workspaces = [ws1, ws2]
            s.projectHubs = [activeHub, archivedHub]
            s.bookmarkCollections = [collection]
            s.bookmarks = [savedLink, localBookmark]
        }

        let ws1ID = SpotlightItemIdentifier.workspace(ws1.id).uniqueIdentifier
        let ws2ID = SpotlightItemIdentifier.workspace(ws2.id).uniqueIdentifier
        let activeHubID = SpotlightItemIdentifier.projectHub(activeHub.id).uniqueIdentifier
        let archivedHubID = SpotlightItemIdentifier.projectHub(archivedHub.id).uniqueIdentifier
        let collectionID = SpotlightItemIdentifier.bookmarkCollection(collection.id).uniqueIdentifier
        let linkID = SpotlightItemIdentifier.savedLink(savedLink.id).uniqueIdentifier

        #expect(mockIndex.storedItemsByID[ws1ID]?.domainIdentifier == SpotlightDomain.workspaces.rawValue)
        #expect(mockIndex.storedItemsByID[ws2ID]?.domainIdentifier == SpotlightDomain.workspaces.rawValue)
        #expect(mockIndex.storedItemsByID[activeHubID]?.domainIdentifier == SpotlightDomain.projectHubs.rawValue)
        #expect(mockIndex.storedItemsByID[archivedHubID] == nil)
        #expect(mockIndex.storedItemsByID[collectionID]?.domainIdentifier == SpotlightDomain.bookmarkCollections.rawValue)
        #expect(mockIndex.storedItemsByID[linkID]?.domainIdentifier == SpotlightDomain.savedLinks.rawValue)
        #expect(mockIndex.storedItemsByID[linkID]?.attributeSet.url == linkURL)

        // PrivacyGuard: sensitive path components must not leak into Spotlight keywords
        let ws1Keywords = mockIndex.storedItemsByID[ws1ID]?.attributeSet.keywords ?? []
        #expect(ws1Keywords.contains("Projects"))
        #expect(!ws1Keywords.contains("id_rsa"))

        let hubKeywords = mockIndex.storedItemsByID[activeHubID]?.attributeSet.keywords ?? []
        #expect(hubKeywords.contains("Docs"))
        #expect(!hubKeywords.contains("id_rsa"))

        // Rename single workspace -> incremental diff upserts only ws1, not ws2
        mockIndex.indexedBatches.removeAll()
        mockIndex.deletedIdentifierBatches.removeAll()
        state.renameWorkspace(id: ws1.id, name: "Alpha Renamed")
        let upsertedWorkspaceIDs = mockIndex.indexedBatches.flatMap { $0.map(\.uniqueIdentifier) }
        #expect(upsertedWorkspaceIDs == [ws1ID])
        #expect(mockIndex.storedItemsByID[ws1ID]?.attributeSet.title?.contains("Alpha Renamed") == true)
        #expect(mockIndex.deletedIdentifierBatches.isEmpty)

        // Archive active hub -> deleted by identifier; restore -> re-indexed
        mockIndex.indexedBatches.removeAll()
        mockIndex.deletedIdentifierBatches.removeAll()
        state.archiveProjectHub(id: activeHub.id)
        let deletedAfterArchive = mockIndex.deletedIdentifierBatches.flatMap { $0 }
        #expect(deletedAfterArchive == [activeHubID])
        #expect(mockIndex.storedItemsByID[activeHubID] == nil)

        state.restoreProjectHub(id: activeHub.id)
        let restoredIDs = mockIndex.indexedBatches.flatMap { $0.map(\.uniqueIdentifier) }
        #expect(restoredIDs == [activeHubID])
        #expect(mockIndex.storedItemsByID[activeHubID] != nil)

        // Single-item deletion removes only the deleted identifier
        mockIndex.deletedIdentifierBatches.removeAll()
        _ = state.deleteWorkspace(id: ws2.id)
        let deletedWorkspaceIDs = mockIndex.deletedIdentifierBatches.flatMap { $0 }
        #expect(deletedWorkspaceIDs == [ws2ID])
        #expect(mockIndex.storedItemsByID[ws2ID] == nil)
        #expect(mockIndex.storedItemsByID[ws1ID] != nil)

        mockIndex.deletedIdentifierBatches.removeAll()
        state.removeBookmark(id: savedLink.id)
        let deletedLinkIDs = mockIndex.deletedIdentifierBatches.flatMap { $0 }
        #expect(deletedLinkIDs == [linkID])
        #expect(mockIndex.storedItemsByID[linkID] == nil)
    }

    // MARK: - 2. Per-Category Toggle Domain Deletion & Re-Indexing

    @MainActor
    @Test("Disabling each Spotlight category toggle deletes only that domain and re-enabling immediately re-indexes it")
    func spotlightCategoryToggleDomainDeletion() throws {
        let dir = try makeTempDir("gotoo-spotlight-toggles")
        defer { cleanup(dir) }

        let mockIndex = MockSpotlightIndex()
        let coordinator = SpotlightIndexCoordinator(searchableIndex: mockIndex, debounceInterval: .zero)

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings()
        )
        state.spotlightCoordinatorForTesting = coordinator

        let ws = SavedWorkspace(name: "Work", tabs: [])
        let hub = ProjectHub(name: "Core Hub")
        let collection = BookmarkCollection(name: "Docs")
        let url = try #require(URL(string: "https://example.com/guide"))
        let link = SavedBookmark(
            title: "Guide",
            path: url.absoluteString,
            iconName: "globe",
            kind: .webLink,
            webURL: url.absoluteString,
            collectionID: collection.id
        )

        state.updateSettings { s in
            s.workspaces = [ws]
            s.projectHubs = [hub]
            s.bookmarkCollections = [collection]
            s.bookmarks = [link]
        }
        #expect(mockIndex.storedItemsByID.count == 4)

        let wsID = SpotlightItemIdentifier.workspace(ws.id).uniqueIdentifier
        let hubID = SpotlightItemIdentifier.projectHub(hub.id).uniqueIdentifier
        let colID = SpotlightItemIdentifier.bookmarkCollection(collection.id).uniqueIdentifier
        let linkID = SpotlightItemIdentifier.savedLink(link.id).uniqueIdentifier

        // Disable Saved Links -> only com.gotoo.savedLinks deleted
        mockIndex.deletedDomainBatches.removeAll()
        state.updateSettings { $0.spotlightIndexSavedLinks = false }
        #expect(mockIndex.deletedDomainBatches == [[SpotlightDomain.savedLinks.rawValue]])
        #expect(mockIndex.storedItemsByID[linkID] == nil)
        #expect(mockIndex.storedItemsByID[wsID] != nil)
        #expect(mockIndex.storedItemsByID[hubID] != nil)
        #expect(mockIndex.storedItemsByID[colID] != nil)

        // Re-enable Saved Links -> immediately re-indexed
        state.updateSettings { $0.spotlightIndexSavedLinks = true }
        #expect(mockIndex.storedItemsByID[linkID] != nil)

        // Disable Workspaces -> only com.gotoo.workspaces deleted
        mockIndex.deletedDomainBatches.removeAll()
        state.updateSettings { $0.spotlightIndexWorkspaces = false }
        #expect(mockIndex.deletedDomainBatches == [[SpotlightDomain.workspaces.rawValue]])
        #expect(mockIndex.storedItemsByID[wsID] == nil)
        #expect(mockIndex.storedItemsByID[hubID] != nil)

        // Disable Project Hubs -> only com.gotoo.projectHubs deleted
        mockIndex.deletedDomainBatches.removeAll()
        state.updateSettings { $0.spotlightIndexProjectHubs = false }
        #expect(mockIndex.deletedDomainBatches == [[SpotlightDomain.projectHubs.rawValue]])
        #expect(mockIndex.storedItemsByID[hubID] == nil)
        #expect(mockIndex.storedItemsByID[colID] != nil)

        // Disable Bookmark Collections -> only com.gotoo.bookmarkCollections deleted
        mockIndex.deletedDomainBatches.removeAll()
        state.updateSettings { $0.spotlightIndexBookmarkCollections = false }
        #expect(mockIndex.deletedDomainBatches == [[SpotlightDomain.bookmarkCollections.rawValue]])
        #expect(mockIndex.storedItemsByID[colID] == nil)
        #expect(mockIndex.storedItemsByID[linkID] != nil)
    }

    // MARK: - 3. UserSettings Spotlight Toggles Round-Trip Persistence

    @Test("UserSettings defaults all four Spotlight toggles to enabled and persists custom states")
    func spotlightSettingsPersistence() throws {
        let dir = try makeTempDir("gotoo-spotlight-settings")
        defer { cleanup(dir) }
        let settingsURL = dir.appendingPathComponent("settings.json")

        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacy.spotlightIndexWorkspaces == true)
        #expect(legacy.spotlightIndexProjectHubs == true)
        #expect(legacy.spotlightIndexBookmarkCollections == true)
        #expect(legacy.spotlightIndexSavedLinks == true)

        var custom = UserSettings()
        custom.spotlightIndexWorkspaces = false
        custom.spotlightIndexProjectHubs = true
        custom.spotlightIndexBookmarkCollections = false
        custom.spotlightIndexSavedLinks = false

        SettingsStore.save(custom, to: settingsURL)
        let loaded = SettingsStore.load(from: settingsURL)
        #expect(loaded.spotlightIndexWorkspaces == false)
        #expect(loaded.spotlightIndexProjectHubs == true)
        #expect(loaded.spotlightIndexBookmarkCollections == false)
        #expect(loaded.spotlightIndexSavedLinks == false)
    }

    // MARK: - 4. AppDelegate Continuation Routing (Warm & Cold Launch)

    @MainActor
    @Test("AppDelegate.application(_:continue:restorationHandler:) routes all four Spotlight targets during cold and warm launches")
    func appDelegateSpotlightContinuationWarmAndColdLaunch() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-spotlight-delegate")
        defer { cleanup(dir) }

        let ws = SavedWorkspace(name: "Release", tabs: [])
        let hub = ProjectHub(name: "Ship Hub")
        let collection = BookmarkCollection(name: "References")
        let validURL = try #require(URL(string: "https://developer.apple.com/documentation/"))
        let savedLink = SavedBookmark(
            title: "Apple Docs",
            path: validURL.absoluteString,
            iconName: "globe",
            kind: .webLink,
            webURL: validURL.absoluteString
        )
        let unsafeLink = SavedBookmark(
            title: "Bad Scheme",
            path: "javascript:alert(1)",
            iconName: "globe",
            kind: .webLink,
            webURL: "javascript:alert(1)"
        )

        var activatedWorkspaces: [UUID] = []
        var openedHubURLs: [URL] = []
        var openedCollectionURLs: [URL] = []
        var openedWebURLs: [URL] = []

        let router = SystemDestinationRouter()
        router.workspacesProvider = { [ws] }
        router.projectHubsProvider = { [hub] }
        router.bookmarkCollectionsProvider = { [collection] }
        router.savedLinksProvider = { [savedLink, unsafeLink] }
        router.activateWorkspaceHandler = { id in
            activatedWorkspaces.append(id)
            return id == ws.id ? ws : nil
        }
        router.openProjectHubURLHandler = { openedHubURLs.append($0) }
        router.openBookmarkCollectionURLHandler = { openedCollectionURLs.append($0) }
        router.openExternalWebURLHandler = { url in
            openedWebURLs.append(url)
            return true
        }

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        let delegate = AppDelegate(state: state)
        delegate.destinationRouterForTesting = router

        func makeActivity(_ identifier: String, type: String = CSSearchableItemActionType) -> NSUserActivity {
            let activity = NSUserActivity(activityType: type)
            activity.userInfo = [CSSearchableItemActivityIdentifier: identifier]
            return activity
        }

        let wsIdentifier = SpotlightItemIdentifier.workspace(ws.id).uniqueIdentifier
        let hubIdentifier = SpotlightItemIdentifier.projectHub(hub.id).uniqueIdentifier
        let colIdentifier = SpotlightItemIdentifier.bookmarkCollection(collection.id).uniqueIdentifier
        let linkIdentifier = SpotlightItemIdentifier.savedLink(savedLink.id).uniqueIdentifier
        let unsafeLinkIdentifier = SpotlightItemIdentifier.savedLink(unsafeLink.id).uniqueIdentifier

        // Cold launch: buffer activities until bootstrap completes
        delegate.isWarmLaunchOverrideForTesting = false
        #expect(delegate.application(NSApp, continue: makeActivity(wsIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(hubIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(colIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(linkIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity("unknown-id"), restorationHandler: { _ in }) == false)
        #expect(
            delegate.application(NSApp, continue: makeActivity(wsIdentifier, type: "com.example.other"), restorationHandler: { _ in })
                == false
        )
        #expect(delegate.pendingSpotlightIdentifiersForTesting == [wsIdentifier, hubIdentifier, colIdentifier, linkIdentifier])
        #expect(activatedWorkspaces.isEmpty)
        #expect(openedHubURLs.isEmpty)
        #expect(openedCollectionURLs.isEmpty)
        #expect(openedWebURLs.isEmpty)

        // Replay after window bootstrap
        delegate.replayPendingSpotlightIdentifiers()
        #expect(delegate.pendingSpotlightIdentifiersForTesting.isEmpty)
        #expect(activatedWorkspaces == [ws.id])
        #expect(openedHubURLs == [ProjectHubLocationURL.make(hubID: hub.id)])
        #expect(openedCollectionURLs == [BookmarksLocationURL.collectionURL(id: collection.id)])
        #expect(openedWebURLs == [validURL])

        // Warm launch: immediate routing
        activatedWorkspaces.removeAll()
        openedHubURLs.removeAll()
        openedCollectionURLs.removeAll()
        openedWebURLs.removeAll()
        delegate.isWarmLaunchOverrideForTesting = true

        #expect(delegate.application(NSApp, continue: makeActivity(wsIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(hubIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(colIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(linkIdentifier), restorationHandler: { _ in }) == true)
        #expect(delegate.application(NSApp, continue: makeActivity(unsafeLinkIdentifier), restorationHandler: { _ in }) == false)

        #expect(activatedWorkspaces == [ws.id])
        #expect(openedHubURLs == [ProjectHubLocationURL.make(hubID: hub.id)])
        #expect(openedCollectionURLs == [BookmarksLocationURL.collectionURL(id: collection.id)])
        #expect(openedWebURLs == [validURL])
    }

    // MARK: - 5. New AppEntities & Four Non-Destructive AppIntents

    @Test("BookmarkCollectionAppEntityQuery, SavedLinkAppEntityQuery, and all 4 new AppIntents work with URL validation and duplicate handling")
    func expandedAppEntitiesAndIntents() async throws {
        let dir = try makeTempDir("gotoo-expanded-intents")
        defer { cleanup(dir) }

        let colDesign = BookmarkCollection(name: "Design Systems")
        let colSwift = BookmarkCollection(name: "Swift Concurrency")
        let docsURL = try #require(URL(string: "https://swift.org/concurrency/"))
        let existingLink = SavedBookmark(
            title: "Swift Concurrency Guide",
            path: docsURL.absoluteString,
            iconName: "globe",
            kind: .webLink,
            webURL: docsURL.absoluteString,
            collectionID: colSwift.id
        )
        let localFolderBookmark = SavedBookmark(
            title: "Local Folder",
            path: dir.path,
            iconName: "bookmark.fill",
            kind: .localFolder,
            collectionID: colDesign.id
        )

        var initialSettings = UserSettings()
        initialSettings.bookmarkCollections = [colDesign, colSwift]
        initialSettings.bookmarks = [existingLink, localFolderBookmark]

        let isolatedState = await MainActor.run {
            AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: initialSettings)
        }

        final class CapturedIntentEvents: @unchecked Sendable {
            var smartCleanOpenedCount = 0
            var openedCollectionID: UUID?
            var openedSavedLinkID: UUID?
        }
        let captured = CapturedIntentEvents()

        await MainActor.run {
            GotooIntentRouter.shared.bookmarkCollectionsProvider = { isolatedState.settings.bookmarkCollections }
            GotooIntentRouter.shared.bookmarkCountForCollectionProvider = { colID in
                isolatedState.settings.bookmarks.filter { $0.collectionID == colID }.count
            }
            GotooIntentRouter.shared.savedLinksProvider = { isolatedState.settings.bookmarks.filter(\.isWebLink) }
            GotooIntentRouter.shared.openSmartCleanHandler = {
                captured.smartCleanOpenedCount += 1
            }
            GotooIntentRouter.shared.openBookmarkCollectionHandler = { colID in
                captured.openedCollectionID = colID
                return isolatedState.settings.bookmarkCollections.first(where: { $0.id == colID })
            }
            GotooIntentRouter.shared.openSavedLinkHandler = { linkID in
                captured.openedSavedLinkID = linkID
                return isolatedState.settings.bookmarks.first(where: { $0.id == linkID && $0.isWebLink })
            }
            GotooIntentRouter.shared.addLinkHandler = { url, title, colID in
                isolatedState.captureWebBookmark(url: url, title: title, collectionID: colID, enrichMetadata: false)
            }
        }
        defer {
            Task { @MainActor in
                GotooIntentRouter.shared.resetToDefaults()
            }
        }

        #expect(GotooAppShortcutsProvider.appShortcuts.count == 9)

        // Entity queries
        let colQuery = BookmarkCollectionAppEntityQuery()
        let suggestedCols = try await colQuery.suggestedEntities()
        #expect(suggestedCols.count == 2)
        let matchedCols = try await colQuery.entities(matching: "swift")
        #expect(matchedCols.map(\.id) == [colSwift.id])
        #expect(matchedCols.first?.itemCount == 1)

        let linkQuery = SavedLinkAppEntityQuery()
        let suggestedLinks = try await linkQuery.suggestedEntities()
        #expect(suggestedLinks.count == 1)
        #expect(suggestedLinks.first?.id == existingLink.id)
        let matchedLinks = try await linkQuery.entities(matching: "swift.org")
        #expect(matchedLinks.map(\.id) == [existingLink.id])

        // OpenSmartCleanIntent
        _ = try await OpenSmartCleanIntent().perform()
        #expect(captured.smartCleanOpenedCount == 1)

        // OpenBookmarkCollectionIntent
        let colEntity = BookmarkCollectionAppEntity(collection: colSwift, itemCount: 1)
        _ = try await OpenBookmarkCollectionIntent(collection: colEntity).perform()
        #expect(captured.openedCollectionID == colSwift.id)

        let missingCol = BookmarkCollectionAppEntity(id: UUID(), name: "Missing")
        await #expect(throws: GotooIntentError.bookmarkCollectionNotFound("Missing")) {
            _ = try await OpenBookmarkCollectionIntent(collection: missingCol).perform()
        }

        // OpenSavedLinkIntent
        let linkEntity = try #require(SavedLinkAppEntity(bookmark: existingLink))
        _ = try await OpenSavedLinkIntent(link: linkEntity).perform()
        #expect(captured.openedSavedLinkID == existingLink.id)

        let badLinkEntity = SavedLinkAppEntity(id: UUID(), title: "Bad", urlString: "javascript:alert(1)")
        await #expect(throws: GotooIntentError.invalidWebURL("javascript:alert(1)")) {
            _ = try await OpenSavedLinkIntent(link: badLinkEntity).perform()
        }

        // AddLinkIntent: valid URL, duplicate handling, and invalid URL rejection
        let newURL = try #require(URL(string: "https://developer.apple.com/macos/"))
        _ = try await AddLinkIntent(url: newURL, title: "macOS Dev", collection: colEntity).perform()
        let countAfterAdd = await MainActor.run { isolatedState.settings.bookmarks.filter(\.isWebLink).count }
        #expect(countAfterAdd == 2)

        // Duplicate URL must not create a duplicate bookmark
        _ = try await AddLinkIntent(url: newURL, title: "Duplicate Attempt", collection: colEntity).perform()
        let countAfterDuplicate = await MainActor.run { isolatedState.settings.bookmarks.filter(\.isWebLink).count }
        #expect(countAfterDuplicate == 2)

        // Invalid schemes must be rejected
        let fileURL = URL(fileURLWithPath: "/etc/hosts")
        await #expect(throws: GotooIntentError.invalidWebURL(fileURL.absoluteString)) {
            _ = try await AddLinkIntent(url: fileURL).perform()
        }
        let ftpURL = try #require(URL(string: "ftp://example.com/file.zip"))
        await #expect(throws: GotooIntentError.invalidWebURL(ftpURL.absoluteString)) {
            _ = try await AddLinkIntent(url: ftpURL).perform()
        }
        let jsURL = try #require(URL(string: "javascript:alert(1)"))
        await #expect(throws: GotooIntentError.invalidWebURL(jsURL.absoluteString)) {
            _ = try await AddLinkIntent(url: jsURL).perform()
        }
    }

    // MARK: - 6. Preferences Catalog Search for Spotlight Toggles

    @Test("PreferencesCatalog search finds all four Spotlight category toggles under General")
    func preferencesCatalogFindsAllFourSpotlightToggles() {
        let spotlightResults = PreferenceSearchIndex.search("Spotlight")
        let titles = Set(spotlightResults.map(\.itemTitle))

        let expectedTitles = [
            GotooL10n.text("prefs.general.spotlight.workspacesTitle", defaultValue: "Index Workspaces in Spotlight"),
            GotooL10n.text("prefs.general.spotlight.projectHubsTitle", defaultValue: "Index Project Hubs in Spotlight"),
            GotooL10n.text("prefs.general.spotlight.bookmarkCollectionsTitle", defaultValue: "Index Bookmark Collections in Spotlight"),
            GotooL10n.text("prefs.general.spotlight.savedLinksTitle", defaultValue: "Index Saved Links in Spotlight"),
        ]

        for expected in expectedTitles {
            let found = titles.contains(expected)
            #expect(found)
        }

        let allGeneral =
            spotlightResults
            .filter { expectedTitles.contains($0.itemTitle) }
            .allSatisfy { $0.pageID == .general }
        #expect(allGeneral)
    }
}
