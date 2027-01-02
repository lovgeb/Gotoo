import AppKit
import Foundation
import Testing
@testable import GotooCore

private actor RemoteSearchTestCoordinator {
    struct Invocation: Sendable {
        let rootPath: String
        let query: String
        let maxDepth: Int
        let limit: Int
        let matchContent: Bool
    }

    private var invocations: [Invocation] = []
    private var nextResults: [Result<SearchResultPage, FileOpError>]
    private var gateContinuation: CheckedContinuation<Void, Never>?
    private var isHoldingGate = false
    private var waitingForGateCount = 0

    init(results: [Result<SearchResultPage, FileOpError>], holdFirstCall: Bool = false) {
        self.nextResults = results
        self.isHoldingGate = holdFirstCall
    }

    func handle(_ request: MainWindowController.RemoteSearchPageRequest) async -> Result<SearchResultPage, FileOpError> {
        invocations.append(
            Invocation(
                rootPath: request.rootPath,
                query: request.query.rawQuery,
                maxDepth: request.maxDepth,
                limit: request.limit,
                matchContent: request.matchContent
            )
        )
        if isHoldingGate {
            isHoldingGate = false
            waitingForGateCount += 1
            await withCheckedContinuation { continuation in
                gateContinuation = continuation
            }
        }
        if !nextResults.isEmpty {
            return nextResults.removeFirst()
        }
        return .success(SearchResultPage(entries: []))
    }

    func releaseGate() {
        if let continuation = gateContinuation {
            gateContinuation = nil
            continuation.resume()
        }
    }

    func hasReachedGate() -> Bool {
        waitingForGateCount > 0
    }

    func recordedInvocations() -> [Invocation] {
        invocations
    }
}

@Suite("Archive Search Backend & Remote Search Load States")
struct ArchiveAndRemoteSearchTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-archive-remote-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("PaneSearchBackend.archive restricts scopes, disables content match, and classifies archive panes")
    func archiveSearchBackendClassificationAndNormalization() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let archiveURL = home.appendingPathComponent("bundle.zip")
        let archiveLocationURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "docs")

        let archivePaneWithActiveURL = PaneState(
            currentURL: archiveLocationURL,
            activeArchiveURL: archiveURL,
            archiveInternalPath: "docs"
        )
        let archivePaneWithLocationOnly = PaneState(currentURL: archiveLocationURL)

        #expect(archivePaneWithActiveURL.searchBackend == .archive)
        #expect(archivePaneWithLocationOnly.searchBackend == .archive)

        #expect(PaneSearchBackend.archive.availableScopes == [.currentFolder])
        #expect(PaneSearchBackend.archive.allowsScopeSelection == false)
        #expect(PaneSearchBackend.archive.allowsMatchContent == false)
        #expect(PaneSearchBackend.archive.normalizedScope(.currentFolder) == .currentFolder)
        #expect(PaneSearchBackend.archive.normalizedScope(.spotlight) == .currentFolder)
        #expect(PaneSearchBackend.archive.normalizedScope(.semantic) == .currentFolder)
        #expect(PaneSearchBackend.archive.normalizedScope(.remote) == .currentFolder)
    }

    @MainActor
    @Test("SearchFilterBarView and CompactSearchPopoverController render archive controls")
    func archiveSearchUIRestrictsUnsupportedControls() throws {
        let archiveScopeTitle = GotooL10n.text("search.scope.archive.title", defaultValue: "Archive")

        // SearchFilterBarView shows only the locked Archive scope pill and disables Tag & Match Content.
        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 720, height: SearchFilterBarView.barHeight))
        var emittedScopes: [SearchScope] = []
        bar.onScopeChanged = { emittedScopes.append($0) }

        bar.update(queryText: "report", scope: .spotlight, matchContent: true, searchBackend: .archive)
        #expect(bar.displayedScopesForTesting == [.currentFolder])
        #expect(bar.scopeButtonTitlesForTesting == [archiveScopeTitle])
        #expect(bar.currentScope == .currentFolder)
        #expect(bar.matchContent == false)

        bar.scopeButtonsForTesting.first?.performClick(nil)
        #expect(emittedScopes.isEmpty)

        var capturedMenu: NSMenu?
        bar.presentAddFilterMenuOverrideForTesting = { menu in
            capturedMenu = menu
        }
        bar.triggerAddFilterMenuForTesting()
        let archiveMenu = try #require(capturedMenu)
        let tagItem = try #require(
            archiveMenu.items.first(where: {
                $0.title == GotooL10n.text("search.filterBar.tagMenu", defaultValue: "Tag")
            })
        )
        #expect(tagItem.isEnabled == false)
        let contentItem = try #require(
            archiveMenu.items.first(where: {
                $0.title == GotooL10n.text("search.filterBar.matchContentMenu", defaultValue: "Also Match File Contents (Name & Content)")
            })
        )
        #expect(contentItem.isEnabled == false)

        // CompactSearchPopoverController displays only the Archive scope pill and hides Spotlight & Match Content.
        let popover = CompactSearchPopoverController()
        _ = popover.view
        popover.updateState(query: "", scope: .spotlight, matchContent: true, searchBackend: .archive)
        #expect(popover.visibleScopeTitlesForTesting == [archiveScopeTitle])
        #expect(popover.isContentToggleHiddenForTesting == true)
    }

    @Test("PaneEmptyState.resolve disables Search This Mac and Match Content for archive searches")
    func archiveEmptyStateOmitsUnsupportedSearchActions() {
        let backend = PaneSearchBackend.archive
        let state = PaneEmptyState.resolve(
            isSearching: true,
            searchQuery: "roadmap",
            searchScope: backend.normalizedScope(.spotlight),
            searchMatchContent: false,
            allowsMatchContent: backend.allowsMatchContent,
            allowsSpotlightScope: backend.availableScopes.contains(.spotlight),
            isReadOnly: true
        )
        #expect(
            state
                == .searchNoMatch(
                    query: "roadmap",
                    canSearchThisMac: false,
                    canEnableContentSearch: false
                )
        )
        #expect(state.actions.isEmpty)
    }

    @MainActor
    @Test("PaneLoadSource.remoteSearch integrates with PaneState.remoteErrorMessage and FileBrowserView")
    func remoteSearchLoadSourceIntegratesWithRemoteErrorMessage() {
        let serverID = UUID()
        let home = FileManager.default.homeDirectoryForCurrentUser
        var pane = PaneState(currentURL: home, activeServerID: serverID, remotePath: "/srv")
        let source = PaneLoadSource.remoteSearch(serverID: serverID, path: "/srv", query: "invoice")

        pane.loadState = .failed(
            source: source,
            title: "Remote search failed",
            message: "Connection timed out",
            actions: [.retry, .clearSearch, .editServer(serverID: serverID), .viewProtocolTranscript]
        )
        #expect(pane.remoteErrorMessage == "Connection timed out")

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        browser.update(pane: pane)
        #expect(browser.isRemoteErrorBannerVisible == true)
        #expect(browser.displayedRemoteErrorMessage == "Connection timed out")
        #expect(browser.remoteReconnectButtonTitle == GotooL10n.text("browser.remote.reconnect", defaultValue: "Reconnect"))

        pane.remoteErrorMessage = nil
        #expect(pane.loadState == .idle)
        #expect(pane.remoteErrorMessage == nil)
    }

    @MainActor
    @Test("MainWindowController.performSearch transitions remote search through loading, failure, retry, pagination, and clearSearch")
    func remoteSearchLoadStateLifecycleRetryAndPagination() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let serverID = UUID()
        let serverConfig = ServerConnectionConfig(
            id: serverID,
            name: "Staging SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 22,
            username: "deploy",
            basePath: "/srv"
        )
        var initialSettings = UserSettings()
        initialSettings.motionSpeed = .off
        initialSettings.savedServers = [serverConfig]

        let isolatedState = AppState(
            settingsURL: tempRoot.appendingPathComponent("settings.json"),
            initialSettings: initialSettings,
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let controller = MainWindowController(state: isolatedState)
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        let staleURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/stale.txt")
        let staleEntry = FileEntry(url: staleURL, name: "stale.txt", isDirectory: false, isRemote: true)
        let hitURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/report-2026.pdf")
        let hitEntry = FileEntry(url: hitURL, name: "report-2026.pdf", isDirectory: false, isRemote: true)
        let page2URL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/nested/report-extra.pdf")
        let page2Entry = FileEntry(url: page2URL, name: "report-extra.pdf", isDirectory: false, isRemote: true)

        isolatedState.updatePane(id: paneID) { p in
            p.activeServerID = serverID
            p.remotePath = "/srv"
            p.currentURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv")
            p.entries = [staleEntry]
            p.selection = [staleURL]
            p.resolvedSelectedEntries = [staleEntry]
        }

        let coordinator = RemoteSearchTestCoordinator(
            results: [
                .failure(FileOpError(message: "Network timeout")),
                .success(SearchResultPage(entries: [hitEntry], isTruncated: true, reachedLimit: true)),
                .success(SearchResultPage(entries: [hitEntry, page2Entry])),
            ],
            holdFirstCall: true
        )
        controller.remoteSearchPageHandlerForTesting = { request in
            await coordinator.handle(request)
        }
        defer {
            controller.remoteSearchPageHandlerForTesting = nil
            _ = controller.beginPaneLoadForTesting(for: paneID)
            Task { await coordinator.releaseGate() }
        }

        // 1. Starting remote search clears stale entries/selection and enters .loading with .remoteSearch.
        controller.performSearch(query: "report", scope: .spotlight, paneID: paneID)
        for _ in 0..<100 {
            if await coordinator.hasReachedGate() {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let loadingPane = try #require(isolatedState.activePane)
        #expect(loadingPane.searchScope == .remote)
        #expect(loadingPane.entries.isEmpty)
        #expect(loadingPane.selection.isEmpty)
        #expect(loadingPane.resolvedSelectedEntries.isEmpty)
        if case .loading(let source, let message) = loadingPane.loadState {
            #expect(source == .remoteSearch(serverID: serverID, path: "/srv", query: "report"))
            #expect(message.contains("report"))
        } else {
            Issue.record("Expected .loading state with .remoteSearch, got \(loadingPane.loadState)")
        }

        // 2. Failing remote search transitions to .failed with retry, clearSearch, editServer, and viewProtocolTranscript.
        await coordinator.releaseGate()
        for _ in 0..<150 {
            if isolatedState.activePane?.loadState.isFailed == true {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let failedPane = try #require(isolatedState.activePane)
        if case .failed(let source, _, let message, let actions) = failedPane.loadState {
            #expect(source == .remoteSearch(serverID: serverID, path: "/srv", query: "report"))
            #expect(message == "Network timeout")
            #expect(actions == [.retry, .clearSearch, .editServer(serverID: serverID), .viewProtocolTranscript])
        } else {
            Issue.record("Expected .failed state with .remoteSearch, got \(failedPane.loadState)")
        }

        // 3. Invoking .retry re-runs the failed remote search and resets loadState to .idle on success.
        controller.handlePaneLoadAction(.retry, inPane: paneID)
        for _ in 0..<150 {
            if isolatedState.activePane?.loadState == .idle && isolatedState.activePane?.entries.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let retriedPane = try #require(isolatedState.activePane)
        #expect(retriedPane.loadState == .idle)
        #expect(retriedPane.entries.map(\.name) == ["report-2026.pdf"])

        // 4. Pagination preserves current entries during loading and forwards limitOverride/maxDepthOverride.
        controller.performSearch(
            query: "report",
            scope: .remote,
            paneID: paneID,
            limitOverride: 500,
            maxDepthOverride: 8
        )
        for _ in 0..<150 {
            if isolatedState.activePane?.loadState == .idle && isolatedState.activePane?.entries.count == 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let paginatedPane = try #require(isolatedState.activePane)
        #expect(paginatedPane.loadState == .idle)
        #expect(Set(paginatedPane.entries.map(\.name)) == ["report-2026.pdf", "report-extra.pdf"])

        let invocations = await coordinator.recordedInvocations()
        #expect(invocations.count == 3)
        #expect(invocations[2].limit == 500)
        #expect(invocations[2].maxDepth == 8)

        // 5. Invoking .clearSearch exits search cleanly and transitions out of .remoteSearch into the normal SFTP directory reload.
        controller.handlePaneLoadAction(.clearSearch, inPane: paneID)
        let clearedPane = try #require(isolatedState.activePane)
        #expect(clearedPane.isSearching == false)
        #expect(clearedPane.searchQuery.isEmpty)
        #expect(clearedPane.loadState.isFailed == false)
        if case .loading(let source, _) = clearedPane.loadState {
            #expect(source == .sftp(serverID: serverID, path: "/srv"))
        } else {
            Issue.record("Expected .loading state with .sftp directory reload after clearSearch, got \(clearedPane.loadState)")
        }
    }

    @MainActor
    @Test("MainWindowController.performSearch inside an archive normalizes Spotlight scope without trapping Spotlight")
    func archiveSearchNormalizesSpotlightScopeDirectly() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archiveURL = tempRoot.appendingPathComponent("sample.zip")
        var initialSettings = UserSettings()
        initialSettings.motionSpeed = .off

        let isolatedState = AppState(
            settingsURL: tempRoot.appendingPathComponent("settings.json"),
            initialSettings: initialSettings,
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let controller = MainWindowController(state: isolatedState)
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        var spotlightInvoked = false
        controller.spotlightSearchPageHandlerForTesting = { _, _ in
            spotlightInvoked = true
        }
        defer {
            controller.spotlightSearchPageHandlerForTesting = nil
        }

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        let cachedArchiveEntries = [
            ArchiveEntry(path: "docs/notes.txt", isDirectory: false, uncompressedSize: 128, modifiedText: "2026-01-01"),
            ArchiveEntry(path: "docs/spec.pdf", isDirectory: false, uncompressedSize: 512, modifiedText: "2026-01-01"),
        ]
        isolatedState.updatePane(id: paneID) { p in
            p.activeArchiveURL = archiveURL
            p.archiveInternalPath = ""
            p.currentURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "")
            p.archiveAllEntries = cachedArchiveEntries
        }

        controller.performSearch(query: "spec", scope: .spotlight, matchContent: true, paneID: paneID)
        for _ in 0..<150 {
            if isolatedState.activePane?.entries.map(\.name) == ["spec.pdf"] {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let pane = try #require(isolatedState.activePane)
        #expect(pane.searchBackend == .archive)
        #expect(pane.searchScope == .currentFolder)
        #expect(pane.searchMatchContent == false)
        #expect(pane.entries.map(\.name) == ["spec.pdf"])
        #expect(spotlightInvoked == false)
    }
}
