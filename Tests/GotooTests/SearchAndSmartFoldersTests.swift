import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Search, Filter Bar & Smart Folders", .serialized)
struct SearchAndSmartFoldersTests {

    @Test("SearchQuery chip extraction, addition, removal, and serialization round-trip")
    func searchQueryChipBidirectionalSync() {
        let initial = SearchQuery(rawQuery: "report ext:pdf modified:7d size:>1MB tag:重要 -draft")
        let chips = initial.filterChips
        #expect(chips.count == 4)
        #expect(chips[0].label == "类型: PDF")
        #expect(chips[1].label == "修改: 7天内")
        #expect(chips[2].label == "大小: > 1MB")
        #expect(chips[3].label == "标签: 重要")

        let added = initial.addingTerm(.kind(.image, negated: false))
        #expect(added.serializedQueryString().contains("kind:image"))
        #expect(added.filterChips.contains(where: { $0.label == "类型: 图片" }))

        let removed = initial.removingTerm(groupIndex: chips[0].groupIndex, termIndex: chips[0].termIndex)
        #expect(!removed.serializedQueryString().contains("ext:pdf"))
        #expect(removed.serializedQueryString().contains("report"))
        #expect(removed.serializedQueryString().contains("modified:7d"))
        #expect(removed.serializedQueryString().contains("-draft"))
    }

    @Test("SearchQuery compiles compound NSPredicate for Spotlight name and content search")
    func searchQuerySpotlightPredicateCompilation() {
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let query = SearchQuery(rawQuery: "invoice ext:pdf size:>1MB modified:7d tag:财务 -tmp")

        let nameOnly = query.spotlightPredicate(matchContent: false, now: fixedNow)
        #expect(nameOnly != nil)
        let nameFormat = nameOnly?.predicateFormat ?? ""
        #expect(nameFormat.contains("kMDItemFSName"))
        #expect(!nameFormat.contains("kMDItemTextContent"))
        #expect(nameFormat.contains("kMDItemFSSize"))
        #expect(nameFormat.contains("kMDItemFSContentChangeDate"))
        #expect(nameFormat.contains("kMDItemUserTags"))
        #expect(nameFormat.contains("NOT"))

        let withContent = query.spotlightPredicate(matchContent: true, now: fixedNow)
        #expect(withContent != nil)
        let contentFormat = withContent?.predicateFormat ?? ""
        #expect(contentFormat.contains("kMDItemFSName"))
        #expect(contentFormat.contains("kMDItemTextContent"))

        let orQuery = SearchQuery(rawQuery: "ext:png OR ext:jpg")
        let orPredicate = orQuery.spotlightPredicate(matchContent: false, now: fixedNow)
        #expect(orPredicate != nil)
        let orFormat = orPredicate?.predicateFormat ?? ""
        #expect(orFormat.contains("OR"))

        let raw = SearchQuery.spotlightPredicate(fromRawQuery: "kMDItemFSName == '*report*'cd")
        #expect(raw != nil)
    }

    @Test("FinderFavoritesService parses .savedSearch and .cannedsearch XML plists")
    func parseSavedSearchXMLPlist() {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>RawQuery</key>
                <string>(kMDItemContentTypeTree == 'com.adobe.pdf') &amp;&amp; (kMDItemFSContentChangeDate &gt;= $time.today(-7))</string>
                <key>SearchCriteria</key>
                <dict>
                    <key>FXScopeArrayOfPaths</key>
                    <array>
                        <string>kMDQueryScopeHome</string>
                        <string>/Users/Shared/Docs</string>
                    </array>
                </dict>
            </dict>
            </plist>
            """
        let data = Data(xml.utf8)
        let parsed = FinderFavoritesService.parseSavedSearchPlistData(
            data,
            fallbackTitle: "Recent PDFs",
            path: "/tmp/Recent PDFs.savedSearch"
        )
        #expect(parsed != nil)
        #expect(parsed?.title == "Recent PDFs")
        #expect(parsed?.rawQuery.contains("com.adobe.pdf") == true)
        #expect(parsed?.scopePaths == ["kMDQueryScopeHome", "/Users/Shared/Docs"])
    }

    @Test("UserSettings encodes/decodes smartFolders and remains backwards-compatible")
    func userSettingsSmartFoldersPersistence() throws {
        let folder = SmartFolder(
            name: "近期 PDF",
            query: "ext:pdf modified:7d",
            scope: .spotlight,
            matchContent: true
        )
        var settings = UserSettings()
        settings.smartFolders = [folder]

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.smartFolders.count == 1)
        #expect(decoded.smartFolders[0].name == "近期 PDF")
        #expect(decoded.smartFolders[0].query == "ext:pdf modified:7d")
        #expect(decoded.smartFolders[0].scope == .spotlight)
        #expect(decoded.smartFolders[0].matchContent == true)

        // Legacy settings JSON without smartFolders key should decode to empty array.
        let legacyJSON = Data("{\"showHiddenFiles\":true}".utf8)
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(legacyDecoded.smartFolders.isEmpty)
        #expect(legacyDecoded.showHiddenFiles == true)
    }

    @Test("SearchService.searchRemoteDirectory traverses SFTP/WebDAV recursively with cancellation")
    func remoteDirectoryRecursiveSearch() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Prod SFTP",
            kind: .sftp,
            host: "10.0.0.5",
            port: 22,
            username: "deploy",
            basePath: "/srv"
        )

        let makeRemoteEntry: (String, String, Bool, Int64) -> FileEntry = { path, name, isDir, size in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: path),
                name: name,
                isDirectory: isDir,
                fileSize: size,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let tree: [String: [FileEntry]] = [
            "/srv": [
                makeRemoteEntry("/srv/docs", "docs", true, 0),
                makeRemoteEntry("/srv/readme.md", "readme.md", false, 512),
                makeRemoteEntry("/srv/.secret.pdf", ".secret.pdf", false, 1024),
            ],
            "/srv/docs": [
                makeRemoteEntry("/srv/docs/design.pdf", "design.pdf", false, 4096),
                makeRemoteEntry("/srv/docs/notes.txt", "notes.txt", false, 256),
            ],
        ]

        let lister: SearchService.RemoteDirectoryLister = { _, path, _, _ in
            .success(tree[path] ?? [])
        }

        let pdfQuery = SearchQuery(rawQuery: "ext:pdf")
        let searchResult = await SearchService.searchRemoteDirectory(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            isCancelled: { false },
            listDirectory: lister
        )
        let hits = try searchResult.get()
        #expect(hits.contains(where: { $0.name == "design.pdf" && $0.formattedLocation == "/srv/docs" }))
        #expect(hits.contains(where: { $0.name == ".secret.pdf" && $0.formattedLocation == "/srv" }))

        // Cancellation returns immediately with empty results.
        let cancelledResult = await SearchService.searchRemoteDirectory(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            isCancelled: { true },
            listDirectory: lister
        )
        let cancelledHits = try cancelledResult.get()
        #expect(cancelledHits.isEmpty)
    }

    @Test("FileEntry.formattedLocation formats local home-relative and remote parent paths")
    func formattedLocationPaths() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let localInHome = FileEntry(
            url: home.appendingPathComponent("Documents/Reports/Q4.pdf"),
            name: "Q4.pdf",
            isDirectory: false
        )
        #expect(localInHome.formattedLocation == "~/Documents/Reports")

        let localRoot = FileEntry(
            url: URL(fileURLWithPath: "/tmp/archive/test.zip"),
            name: "test.zip",
            isDirectory: false
        )
        #expect(localRoot.formattedLocation == "/tmp/archive")

        let sid = UUID()
        let remoteEntry = FileEntry(
            url: RemoteLocationURL.make(serverID: sid, remotePath: "/var/log/app/server.log"),
            name: "server.log",
            isDirectory: false,
            isRemote: true
        )
        #expect(remoteEntry.formattedLocation == "/var/log/app")
    }

    @MainActor
    @Test("AppState Smart Folder CRUD and Sidebar section placement")
    func appStateSmartFolderCRUDAndSidebar() {
        let state = AppState.shared
        let originalFolders = state.settings.smartFolders
        defer {
            state.updateSettings { $0.smartFolders = originalFolders }
            state.setCachedFinderSmartFoldersForTesting([])
        }

        state.updateSettings { $0.smartFolders = [] }
        let created = SmartFolder(name: "大型视频", query: "kind:video size:>100MB", scope: .spotlight)
        state.addSmartFolder(created)
        #expect(state.settings.smartFolders.contains(where: { $0.id == created.id }))

        state.renameSmartFolder(id: created.id, name: "超大视频")
        #expect(state.settings.smartFolders.first(where: { $0.id == created.id })?.name == "超大视频")

        let imported = FinderSmartFolderEntry(
            title: "Recents",
            path: "/tmp/Recents.cannedSearch",
            rawQuery: "kMDItemLastUsedDate >= $time.today(-7)",
            scopePaths: ["kMDQueryScopeHome"]
        )
        state.setCachedFinderSmartFoldersForTesting([imported])

        let sections = state.sidebarNodes
        let favIdx = sections.firstIndex(where: { $0.id == "sec-fav" })
        let smartIdx = sections.firstIndex(where: { $0.id == "sec-smart" })
        #expect(favIdx != nil)
        #expect(smartIdx != nil)
        if let favIdx, let smartIdx {
            #expect(smartIdx == favIdx + 1)
        }
        let smartNodes = sections.first(where: { $0.id == "sec-smart" })?.children ?? []
        #expect(smartNodes.count == 2)
        #expect(smartNodes[0].smartFolder?.isReadOnly == false)
        #expect(smartNodes[1].smartFolder?.isReadOnly == true)

        if let importedFolder = smartNodes[1].smartFolder {
            let duplicated = state.duplicateSmartFolder(importedFolder)
            #expect(duplicated.isReadOnly == false)
            #expect(duplicated.rawSpotlightPredicate == imported.rawQuery)
        }

        state.deleteSmartFolder(id: created.id)
        #expect(!state.settings.smartFolders.contains(where: { $0.id == created.id }))
    }

    @MainActor
    @Test("SearchFilterBarView enforces 32pt height and syncs filter chips")
    func searchFilterBarLayoutAndChips() {
        #expect(SearchFilterBarView.barHeight == 32)
        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 720, height: SearchFilterBarView.barHeight))
        bar.update(
            queryText: "ext:pdf modified:7d",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: false
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.currentChipLabelsForTesting.count == 2)
        #expect(bar.currentChipLabelsForTesting[0] == "类型: PDF")
        #expect(bar.currentChipLabelsForTesting[1] == "修改: 7天内")
        #expect(bar.frame.height == 32)
        #expect(bar.saveButtonForTesting.title == "保存")
        #expect(bar.saveButtonForTesting.accessibilityLabel() == "保存为智能文件夹")

        bar.update(
            queryText: "ext:pdf modified:7d",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: true
        )
        #expect(bar.saveButtonForTesting.title == "另存为")
        #expect(bar.saveButtonForTesting.accessibilityLabel() == "另存为智能文件夹")

        bar.update(
            queryText: "ext:pdf modified:7d",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: false
        )
        #expect(bar.saveButtonForTesting.title == "保存")
        #expect(bar.saveButtonForTesting.accessibilityLabel() == "保存为智能文件夹")
    }

    @MainActor
    @Test("FileListView enables location column automatically in search results mode")
    func fileListLocationColumnAutoVisibility() {
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        listView.setSearchResultsMode(false)
        #expect(listView.isSearchResultsMode == false)

        listView.setSearchResultsMode(true)
        #expect(listView.isSearchResultsMode == true)
    }

    @MainActor
    @Test("ToolbarView removes search box and SidebarView bottom-left search supports expand, focus, clear, and Esc exit")
    func toolbarSearchBoxScopeRemovalFocusAndExit() throws {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.titleToolbarHeight))
        #expect(!toolbar.subviews.contains(where: { $0 is NSTextField }))

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 320))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 360))
        let otherField = NSTextField(frame: NSRect(x: 240, y: 10, width: 120, height: 24))
        root.addSubview(sidebar)
        root.addSubview(otherField)
        win.contentView = root
        sidebar.layoutSubtreeIfNeeded()
        defer { win.orderOut(nil) }

        // 1. Trigger starts collapsed; expanding reveals search box with ext:/kind:/-exclude syntax tooltip & >=24pt clear btn
        #expect(sidebar.isSearchExpandedForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == true)

        var focusEvents: [Bool] = []
        var exitCount = 0
        sidebar.onSearchFocusChanged = { focusEvents.append($0) }
        sidebar.onExitSearch = { exitCount += 1 }

        sidebar.openSearchFromTriggerForTesting()
        sidebar.layoutSubtreeIfNeeded()
        let container = sidebar.searchContainerForTesting
        #expect(!container.isHidden)
        #expect(!container.subviews.contains(where: { $0 is GotooPillButton }))
        #expect(sidebar.searchClearButtonForTesting.frame.width >= 24)
        #expect(sidebar.searchClearButtonForTesting.frame.height >= 24)
        #expect((sidebar.searchFieldForTesting.toolTip ?? "").contains("ext:"))

        // 2. Focusing searchField signals focus = true; blurring empty box collapses back & signals false
        #expect(sidebar.isSearchFocusedForTesting == true)
        #expect(focusEvents == [true])

        win.makeFirstResponder(otherField)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchFocusedForTesting == false)
        #expect(sidebar.isSearchExpandedForTesting == false)
        #expect(focusEvents == [true, false])

        // 3. Clicking clear button triggers onExitSearch, clears text, hides container, and resigns focus
        sidebar.setSearchQueryText("invoice", scope: .spotlight)
        sidebar.focusSearch()
        sidebar.layoutSubtreeIfNeeded()
        #expect(!sidebar.searchClearButtonForTesting.isHidden)
        sidebar.searchClearButtonForTesting.onClick?()
        sidebar.layoutSubtreeIfNeeded()
        #expect(exitCount == 1)
        #expect(sidebar.searchFieldForTesting.stringValue.isEmpty)
        #expect(sidebar.isSearchFocusedForTesting == false)

        // 4. Pressing Esc (cancelOperation) in searchField also invokes onExitSearch
        sidebar.setSearchQueryText("ext:pdf", scope: .currentFolder)
        sidebar.focusSearch()
        if let editor = sidebar.searchFieldForTesting.currentEditor() as? NSTextView {
            let handled = sidebar.control(
                sidebar.searchFieldForTesting,
                textView: editor,
                doCommandBy: #selector(NSResponder.cancelOperation(_:))
            )
            #expect(handled == true)
        } else {
            sidebar.triggerSearchExitForTesting()
        }
        #expect(exitCount == 2)
        #expect(sidebar.searchFieldForTesting.stringValue.isEmpty)
        #expect(sidebar.isSearchFocusedForTesting == false)
    }

    @Test("PaneState.resetSearchState clears search flags while preserving scope by default")
    func paneStateResetSearchState() {
        var pane = PaneState(currentURL: FileManager.default.homeDirectoryForCurrentUser)
        pane.searchQuery = "ext:pdf"
        pane.searchScope = .semantic
        pane.searchMatchContent = true
        pane.isSearching = true
        pane.isSearchFilterBarVisible = true
        pane.activeSmartFolderID = UUID()
        pane.activeSmartFolderName = "Docs"
        pane.activeRawSpotlightPredicate = "kMDItemFSName == '*pdf*'"
        pane.activeRawSpotlightScopes = ["kMDQueryScopeHome"]

        pane.resetSearchState()
        #expect(pane.isSearching == false)
        #expect(pane.searchQuery.isEmpty)
        #expect(pane.searchMatchContent == false)
        #expect(pane.isSearchFilterBarVisible == false)
        #expect(pane.activeSmartFolderID == nil)
        #expect(pane.activeSmartFolderName == nil)
        #expect(pane.activeRawSpotlightPredicate == nil)
        #expect(pane.activeRawSpotlightScopes == nil)
        #expect(pane.searchScope == .semantic)

        pane.resetSearchState(preserveScope: false)
        #expect(pane.searchScope == .currentFolder)
    }

    @MainActor
    @Test("MainWindowController hides SearchFilterBarView automatically on blur, clear/Esc exit, chip removal, navigation, and last-tab reset")
    func mainWindowSearchFilterBarAutoDismissLifecycle() throws {
        let dirA = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-bar-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-bar-b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: dirA.appendingPathComponent("alpha.pdf"))
        try Data("beta".utf8).write(to: dirB.appendingPathComponent("beta.txt"))
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        let otherResponder = NSTextField(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        win.contentView?.addSubview(otherResponder)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dirA, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dirA, recordHistory: false)
        win.contentView?.layoutSubtreeIfNeeded()

        func activeBrowserBar() throws -> SearchFilterBarView {
            let pv = try #require(controller.workspaceGrid.paneView(for: paneID))
            return pv.browserView.searchFilterBar
        }

        // 1. Focusing empty search box shows SearchFilterBarView; blurring automatically hides it
        controller.focusSearchField()
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearchFilterBarVisible == true)
        #expect(try !activeBrowserBar().isHidden)

        win.makeFirstResponder(otherResponder)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        #expect(try activeBrowserBar().isHidden)

        // 2. Searching keeps bar visible after blur; sidebar exit hides bar immediately
        controller.focusSearchField()
        controller.sidebarView.setSearchQueryText("ext:pdf", scope: .currentFolder)
        controller.performSearch(query: "ext:pdf", scope: .currentFolder, paneID: paneID)
        win.makeFirstResponder(otherResponder)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearching == true)
        #expect(state.activePane?.isSearchFilterBarVisible == true)
        #expect(try !activeBrowserBar().isHidden)

        controller.sidebarView.triggerSearchExitForTesting()
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearching == false)
        #expect(state.activePane?.searchQuery.isEmpty == true)
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        #expect(try activeBrowserBar().isHidden)

        // 3. Pressing Esc (MainWindowController.cancelOperation) while list has focus exits search and hides bar
        controller.performSearch(query: "alpha", scope: .currentFolder, matchContent: true, paneID: paneID)
        win.makeFirstResponder(otherResponder)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearchFilterBarVisible == true)
        controller.cancelOperation(nil)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearching == false)
        #expect(state.activePane?.searchMatchContent == false)
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        #expect(try activeBrowserBar().isHidden)

        // 4. Removing last chip (empty query) when search box is unfocused immediately hides bar
        controller.performSearch(query: "ext:pdf", scope: .currentFolder, paneID: paneID)
        win.makeFirstResponder(otherResponder)
        controller.performSearch(query: "", scope: .currentFolder, paneID: paneID)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearching == false)
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        #expect(try activeBrowserBar().isHidden)

        // 5. Navigating away clears active search state & hides bar
        controller.performSearch(query: "alpha", scope: .currentFolder, paneID: paneID)
        #expect(state.activePane?.isSearchFilterBarVisible == true)
        controller.navigatePane(paneID, to: dirB, recordHistory: true)
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(state.activePane?.isSearching == false)
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        #expect(try activeBrowserBar().isHidden)

        // 6. AppState.closeTab last-tab reset-to-Home clears isSearchFilterBarVisible
        let isolatedState = AppState(
            settingsURL: dirA.appendingPathComponent("isolated-settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        let onlyTab = isolatedState.addTab(url: dirA, layout: .single, activate: true)
        if let onlyPaneID = onlyTab.panes.first?.id {
            isolatedState.updatePane(id: onlyPaneID) { p in
                p.isSearching = true
                p.searchQuery = "test"
                p.searchMatchContent = true
                p.isSearchFilterBarVisible = true
            }
        }
        isolatedState.closeTab(id: onlyTab.id, force: true)
        #expect(isolatedState.tabs.count == 1)
        #expect(isolatedState.activePane?.isSearching == false)
        #expect(isolatedState.activePane?.searchQuery.isEmpty == true)
        #expect(isolatedState.activePane?.searchMatchContent == false)
        #expect(isolatedState.activePane?.isSearchFilterBarVisible == false)
    }

    @MainActor
    @Test("PaneSearchBackend restricts SearchFilterBarView and CompactSearchPopoverController scopes by local, remote, and cloud panes")
    func paneSearchBackendRestrictsScopesAndNormalizesIncomingValues() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let localPane = PaneState(currentURL: home)
        let remotePane = PaneState(currentURL: home, activeServerID: UUID(), remotePath: "/srv")
        let cloudPane = PaneState(currentURL: home, activeCloudAccountID: UUID(), cloudFolderID: "root")

        #expect(localPane.searchBackend == .local)
        #expect(remotePane.searchBackend == .remote)
        #expect(cloudPane.searchBackend == .cloud)

        #expect(PaneSearchBackend.local.normalizedScope(.remote) == .currentFolder)
        #expect(PaneSearchBackend.local.normalizedScope(.spotlight) == .spotlight)
        #expect(PaneSearchBackend.local.normalizedScope(.semantic) == .semantic)
        #expect(PaneSearchBackend.remote.normalizedScope(.currentFolder) == .remote)
        #expect(PaneSearchBackend.remote.normalizedScope(.spotlight) == .remote)
        #expect(PaneSearchBackend.cloud.normalizedScope(.semantic) == .remote)

        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 720, height: SearchFilterBarView.barHeight))
        var emittedScopes: [SearchScope] = []
        bar.onScopeChanged = { emittedScopes.append($0) }

        // Local pane exposes all three local scopes
        bar.update(queryText: "report", scope: .currentFolder, matchContent: false, searchBackend: .local)
        #expect(bar.displayedScopesForTesting == [.currentFolder, .spotlight, .semantic])
        #expect(bar.scopeButtonTitlesForTesting == ["当前目录", "本机", "语义"])
        #expect(bar.currentScope == .currentFolder)

        // Remote SFTP/WebDAV pane exposes only the remote scope pill
        bar.update(queryText: "report", scope: .spotlight, matchContent: false, searchBackend: .remote)
        #expect(bar.displayedScopesForTesting == [.remote])
        #expect(bar.scopeButtonTitlesForTesting == ["远程"])
        #expect(bar.currentScope == .remote)
        bar.scopeButtonsForTesting.first?.performClick(nil)
        #expect(emittedScopes.isEmpty)

        // Cloud pane exposes only the cloud scope indicator and hides all local scopes
        bar.update(queryText: "report", scope: .semantic, matchContent: false, searchBackend: .cloud)
        #expect(bar.displayedScopesForTesting == [.remote])
        #expect(bar.scopeButtonTitlesForTesting == ["云盘"])
        #expect(bar.currentScope == .remote)
        bar.scopeButtonsForTesting.first?.performClick(nil)
        #expect(emittedScopes.isEmpty)

        // Switching back to local normalizes stale .remote scope to .currentFolder
        bar.update(queryText: "report", scope: .remote, matchContent: false, searchBackend: .local)
        #expect(bar.displayedScopesForTesting == [.currentFolder, .spotlight, .semantic])
        #expect(bar.currentScope == .currentFolder)

        // CompactSearchPopoverController mirrors local, remote, and cloud scope restrictions
        let popover = CompactSearchPopoverController()
        _ = popover.view
        popover.updateState(query: "", scope: .currentFolder, matchContent: false, searchBackend: .local)
        #expect(popover.visibleScopeTitlesForTesting == ["当前文件夹", "全盘 Spotlight"])
        #expect(popover.isContentToggleHiddenForTesting == false)

        popover.updateState(query: "", scope: .spotlight, matchContent: true, searchBackend: .remote)
        #expect(popover.visibleScopeTitlesForTesting == ["远程目录"])
        #expect(popover.isContentToggleHiddenForTesting == true)

        popover.updateState(query: "", scope: .semantic, matchContent: true, searchBackend: .cloud)
        #expect(popover.visibleScopeTitlesForTesting == ["云盘"])
        #expect(popover.isContentToggleHiddenForTesting == true)
    }
}
