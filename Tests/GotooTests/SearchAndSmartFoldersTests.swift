import AppKit
import Foundation
import Testing
import os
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

    @Test("SearchService.searchRemoteDirectoryPage traverses SFTP/WebDAV recursively with cancellation")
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
        let searchResult = await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            isCancelled: { false },
            listDirectory: lister
        )
        let hits = try searchResult.get().entries
        #expect(hits.contains(where: { $0.name == "design.pdf" && $0.formattedLocation == "/srv/docs" }))
        #expect(hits.contains(where: { $0.name == ".secret.pdf" && $0.formattedLocation == "/srv" }))

        // Cancellation returns immediately with empty results.
        let cancelledResult = await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            isCancelled: { true },
            listDirectory: lister
        )
        let cancelledHits = try cancelledResult.get().entries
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
        #expect(bar.saveButtonForTesting.title == GotooL10n.text("common.save", defaultValue: "Save"))
        #expect(
            bar.saveButtonForTesting.accessibilityLabel()
                == GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
        )

        bar.update(
            queryText: "ext:pdf modified:7d",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: true
        )
        #expect(bar.saveButtonForTesting.title == GotooL10n.text("search.filterBar.saveAs", defaultValue: "Save As"))
        #expect(
            bar.saveButtonForTesting.accessibilityLabel()
                == GotooL10n.text("search.filterBar.saveAsSmartFolderA11y", defaultValue: "Save as Smart Folder")
        )

        bar.update(
            queryText: "ext:pdf modified:7d",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: false
        )
        #expect(bar.saveButtonForTesting.title == GotooL10n.text("common.save", defaultValue: "Save"))
        #expect(
            bar.saveButtonForTesting.accessibilityLabel()
                == GotooL10n.text("search.filterBar.saveSmartFolder", defaultValue: "Save as Smart Folder")
        )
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

    @Test("SearchQuery expands localized Finder color tag aliases in Spotlight predicates and supports negation")
    func searchQuerySpotlightTagAliasesAndNegation() throws {
        let aliases = try #require(FileService.standardTagAliases(for: "Red"))
        #expect(aliases.count > 1)

        let englishPred = try #require(SearchQuery(rawQuery: "tag:Red").spotlightPredicate(matchContent: false))
        let englishFormat = englishPred.predicateFormat
        #expect(englishFormat.contains("OR"))
        for alias in aliases {
            #expect(englishFormat.contains(alias))
        }

        let localizedPred = try #require(SearchQuery(rawQuery: "tag:红色").spotlightPredicate(matchContent: false))
        let localizedFormat = localizedPred.predicateFormat
        #expect(localizedFormat.contains("OR"))
        for alias in aliases {
            #expect(localizedFormat.contains(alias))
        }

        let negatedPred = try #require(SearchQuery(rawQuery: "-tag:Red").spotlightPredicate(matchContent: false))
        let negatedFormat = negatedPred.predicateFormat
        #expect(negatedFormat.contains("NOT"))
        for alias in aliases {
            #expect(negatedFormat.contains(alias))
        }
    }

    @Test("SpotlightSearchSession.composePredicate combines Smart Folder raw predicate with refinement query via AND")
    func spotlightSessionComposePredicateCombinesSmartFolderAndRefinement() throws {
        let rawPredicate = try #require(
            SearchQuery.spotlightPredicate(fromRawQuery: "kMDItemContentTypeTree == 'com.adobe.pdf'")
        )

        let unrefined = try #require(
            SpotlightSearchSession.composePredicate(
                rawPredicate: rawPredicate,
                tagFilter: nil,
                queryText: "",
                searchQuery: nil,
                matchContent: false
            )
        )
        #expect(unrefined.predicateFormat == rawPredicate.predicateFormat)

        let refinement = SearchQuery(rawQuery: "report size:>1MB")
        let combined = try #require(
            SpotlightSearchSession.composePredicate(
                rawPredicate: rawPredicate,
                tagFilter: nil,
                queryText: refinement.rawQuery,
                searchQuery: refinement,
                matchContent: false
            )
        )
        let compound = try #require(combined as? NSCompoundPredicate)
        #expect(compound.compoundPredicateType == .and)
        let format = compound.predicateFormat
        #expect(format.contains("com.adobe.pdf"))
        #expect(format.contains("kMDItemFSName"))
        #expect(format.contains("kMDItemFSSize"))
    }

    @Test("SearchQuery.cloudSearchQuery extracts positive search terms and post-filters structured cloud results")
    func cloudSearchQueryExtractionAndPostFiltering() {
        #expect(SearchQuery(rawQuery: "report ext:pdf size:>1MB -draft").cloudSearchQuery == "report")
        #expect(SearchQuery(rawQuery: "ext:pdf size:>1MB").cloudSearchQuery == ".pdf")
        #expect(SearchQuery(rawQuery: "-draft size:>1MB").cloudSearchQuery == "")

        let accountID = UUID()
        let makeCloudEntry: (String, Int64) -> FileEntry = { name, size in
            FileEntry(
                url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: name),
                name: name,
                isDirectory: false,
                fileSize: size,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let candidates = [
            makeCloudEntry("quarterly-report.pdf", 2 * 1024 * 1024),
            makeCloudEntry("quarterly-report-draft.pdf", 2 * 1024 * 1024),
            makeCloudEntry("small-report.pdf", 128 * 1024),
            makeCloudEntry("quarterly-notes.txt", 3 * 1024 * 1024),
        ]

        let structured = SearchQuery(rawQuery: "ext:pdf size:>1MB -draft")
        let matched = candidates.filter { structured.matches($0) }
        #expect(matched.map(\.name) == ["quarterly-report.pdf"])
    }

    @Test("SearchService.searchDirectoryPage and searchRemoteDirectoryPage report limit and depth truncation accurately")
    func searchDirectoryPageAndRemotePageReportTruncationMetadata() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-page-\(UUID().uuidString)", isDirectory: true)
        let nested = root.appendingPathComponent("level1/level2", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for idx in 1...5 {
            try Data("file-\(idx)".utf8).write(to: root.appendingPathComponent("doc-\(idx).txt"))
        }
        try Data("deep".utf8).write(to: nested.appendingPathComponent("deep.txt"))
        defer { try? FileManager.default.removeItem(at: root) }

        let txtQuery = SearchQuery(rawQuery: "ext:txt")

        let limitPage = SearchService.searchDirectoryPage(
            at: root,
            query: txtQuery,
            showHidden: false,
            maxDepth: 5,
            limit: 3,
            isCancelled: { false }
        )
        #expect(limitPage.entries.count == 3)
        #expect(limitPage.isTruncated == true)
        #expect(limitPage.reachedLimit == true)
        #expect(limitPage.reachedDepthLimit == false)

        let depthPage = SearchService.searchDirectoryPage(
            at: root,
            query: txtQuery,
            showHidden: false,
            maxDepth: 0,
            limit: 100,
            isCancelled: { false }
        )
        #expect(depthPage.entries.count == 5)
        #expect(depthPage.isTruncated == true)
        #expect(depthPage.reachedLimit == false)
        #expect(depthPage.reachedDepthLimit == true)

        let fullPage = SearchService.searchDirectoryPage(
            at: root,
            query: txtQuery,
            showHidden: false,
            maxDepth: 5,
            limit: 100,
            isCancelled: { false }
        )
        #expect(fullPage.entries.count == 6)
        #expect(fullPage.isTruncated == false)
        #expect(fullPage.reachedLimit == false)
        #expect(fullPage.reachedDepthLimit == false)

        // Remote pagination metadata
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Page SFTP",
            kind: .sftp,
            host: "10.0.0.8",
            port: 22,
            username: "ops",
            basePath: "/srv"
        )
        let makeRemoteEntry: (String, String, Bool) -> FileEntry = { path, name, isDir in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: path),
                name: name,
                isDirectory: isDir,
                fileSize: isDir ? 0 : 1024,
                modificationDate: Date(),
                isRemote: true
            )
        }
        let remoteTree: [String: [FileEntry]] = [
            "/srv": [
                makeRemoteEntry("/srv/a.txt", "a.txt", false),
                makeRemoteEntry("/srv/b.txt", "b.txt", false),
                makeRemoteEntry("/srv/sub", "sub", true),
            ],
            "/srv/sub": [
                makeRemoteEntry("/srv/sub/c.txt", "c.txt", false)
            ],
        ]
        let lister: SearchService.RemoteDirectoryLister = { _, path, _, _ in
            .success(remoteTree[path] ?? [])
        }

        let remoteLimitPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: txtQuery,
            password: nil,
            maxDepth: 4,
            limit: 1,
            isCancelled: { false },
            listDirectory: lister
        ).get()
        #expect(remoteLimitPage.entries.count == 1)
        #expect(remoteLimitPage.isTruncated == true)
        #expect(remoteLimitPage.reachedLimit == true)

        let remoteDepthPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: txtQuery,
            password: nil,
            maxDepth: 0,
            limit: 100,
            isCancelled: { false },
            listDirectory: lister
        ).get()
        #expect(remoteDepthPage.entries.count == 2)
        #expect(remoteDepthPage.isTruncated == true)
        #expect(remoteDepthPage.reachedLimit == false)
        #expect(remoteDepthPage.reachedDepthLimit == true)

        let remoteFullPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: txtQuery,
            password: nil,
            maxDepth: 4,
            limit: 100,
            isCancelled: { false },
            listDirectory: lister
        ).get()
        #expect(remoteFullPage.entries.count == 3)
        #expect(remoteFullPage.isTruncated == false)
        #expect(remoteFullPage.reachedLimit == false)
        #expect(remoteFullPage.reachedDepthLimit == false)
    }

    @MainActor
    @Test("MainWindowController preserves Smart Folder predicate on refinement, honors remote scope switch, and loads more truncated results")
    func mainWindowControllerSearchRoutingRefinementAndLoadMore() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-routing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for idx in 1...5 {
            try Data("item-\(idx)".utf8).write(to: dir.appendingPathComponent("item-\(idx).txt"))
        }
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dir, recordHistory: false)

        // 1. Smart Folder refinement preserves raw Spotlight predicate & scopes until cleared
        let smartFolder = SmartFolder(
            name: "PDF Smart",
            query: "",
            scope: .spotlight,
            matchContent: false,
            rawSpotlightPredicate: "kMDItemContentTypeTree == 'com.adobe.pdf'",
            rawSpotlightScopes: ["kMDQueryScopeHome"],
            isReadOnly: true
        )
        controller.openSmartFolder(smartFolder, in: paneID)
        controller.performSearch(query: "ext:pdf", scope: .spotlight, paneID: paneID)
        #expect(state.activePane?.activeRawSpotlightPredicate == "kMDItemContentTypeTree == 'com.adobe.pdf'")
        #expect(state.activePane?.activeRawSpotlightScopes == ["kMDQueryScopeHome"])

        controller.performSearch(query: "", scope: .spotlight, paneID: paneID)
        #expect(state.activePane?.activeRawSpotlightPredicate == nil)
        #expect(state.activePane?.activeRawSpotlightScopes == nil)

        // 2. Remote pane normalizes .currentFolder to .remote, and local pane normalizes .remote back to .currentFolder
        let serverID = UUID()
        state.updatePane(id: paneID) { p in
            p.backStack = [dir]
            p.currentURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv")
            p.activeServerID = serverID
            p.remotePath = "/srv"
            p.searchScope = .remote
            p.entries = []
        }
        controller.performSearch(query: "ext:txt", scope: .currentFolder, paneID: paneID)
        #expect(state.activePane?.searchScope == .remote)

        controller.navigatePane(paneID, to: dir, recordHistory: false)
        controller.performSearch(query: "ext:txt", scope: .remote, paneID: paneID)
        #expect(state.activePane?.searchScope == .currentFolder)

        for _ in 0..<50 {
            if state.activePane?.entries.count == 5 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.activePane?.entries.count == 5)

        // 3. Truncated local search exposes status bar Load More action and expands limit on click
        controller.navigatePane(paneID, to: dir, recordHistory: false)
        controller.performSearch(query: "ext:txt", scope: .currentFolder, paneID: paneID, limitOverride: 2)
        for _ in 0..<50 {
            if state.activePane?.entries.count == 2 && !controller.statusBar.isInlineActionButtonHiddenForTesting {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.activePane?.entries.count == 2)
        #expect(controller.statusBar.isInlineActionButtonHiddenForTesting == false)
        #expect(controller.statusBar.inlineActionButtonTitleForTesting == "加载更多")

        controller.statusBar.triggerInlineActionForTesting()
        for _ in 0..<50 {
            if state.activePane?.entries.count == 4 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.activePane?.entries.count == 4)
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
        #expect(
            bar.scopeButtonTitlesForTesting == [
                GotooL10n.text("search.filterBar.scope.currentFolder", defaultValue: "Current Folder"),
                GotooL10n.text("search.filterBar.scope.spotlight", defaultValue: "This Mac"),
                GotooL10n.text("search.filterBar.scope.semantic", defaultValue: "Semantic"),
            ]
        )
        #expect(bar.currentScope == .currentFolder)

        // Remote SFTP/WebDAV pane exposes only the remote scope pill
        bar.update(queryText: "report", scope: .spotlight, matchContent: false, searchBackend: .remote)
        #expect(bar.displayedScopesForTesting == [.remote])
        #expect(
            bar.scopeButtonTitlesForTesting == [
                GotooL10n.text("search.filterBar.scope.remote", defaultValue: "Remote")
            ]
        )
        #expect(bar.currentScope == .remote)
        bar.scopeButtonsForTesting.first?.performClick(nil)
        #expect(emittedScopes.isEmpty)

        // Cloud pane exposes only the cloud scope indicator and hides all local scopes
        let cloudScopeTitle = GotooL10n.text("search.scope.cloud.title", defaultValue: "Cloud")
        let remoteDirScopeTitle = GotooL10n.text("search.scope.remoteDir.title", defaultValue: "Remote Folder")
        bar.update(queryText: "report", scope: .semantic, matchContent: false, searchBackend: .cloud)
        #expect(bar.displayedScopesForTesting == [.remote])
        #expect(bar.scopeButtonTitlesForTesting == [cloudScopeTitle])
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
        #expect(
            popover.visibleScopeTitlesForTesting == [
                GotooL10n.text("search.compact.scope.currentFolder", defaultValue: "Current Folder"),
                GotooL10n.text("search.compact.scope.spotlight", defaultValue: "Spotlight (All Disks)"),
            ]
        )
        #expect(popover.isContentToggleHiddenForTesting == false)

        popover.updateState(query: "", scope: .spotlight, matchContent: true, searchBackend: .remote)
        #expect(popover.visibleScopeTitlesForTesting == [remoteDirScopeTitle])
        #expect(popover.isContentToggleHiddenForTesting == false)

        popover.updateState(query: "", scope: .semantic, matchContent: true, searchBackend: .cloud)
        #expect(popover.visibleScopeTitlesForTesting == [cloudScopeTitle])
        #expect(popover.isContentToggleHiddenForTesting == true)
    }

    @Test("SearchService.defaultRemoteSearchConcurrency returns protocol-aware worker limits")
    func remoteSearchDefaultConcurrencyLimits() {
        #expect(SearchService.defaultRemoteSearchConcurrency(for: .webdav) == 4)
        #expect(SearchService.defaultRemoteSearchConcurrency(for: .sftp) == 3)
        #expect(SearchService.defaultRemoteSearchConcurrency(for: .ftp) == 2)
        #expect(SearchService.defaultRemoteSearchConcurrency(for: .ssh) == 1)
        #expect(SearchService.defaultRemoteSearchConcurrency(for: .smb) == 1)
    }

    @Test("SearchService.searchRemoteDirectoryPage bounds concurrency, speeds up traversal, and matches single-threaded metadata")
    func remoteDirectoryConcurrentBFSBoundsSpeedupAndParity() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Concurrent WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "reader",
            basePath: "/srv"
        )

        let makeRemoteEntry: (String, String, Bool) -> FileEntry = { path, name, isDir in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: path),
                name: name,
                isDirectory: isDir,
                fileSize: isDir ? 0 : 1024,
                modificationDate: Date(),
                isRemote: true
            )
        }

        var tree: [String: [FileEntry]] = [:]
        var rootEntries: [FileEntry] = [
            makeRemoteEntry("/srv/root.pdf", "root.pdf", false)
        ]
        for idx in 1...6 {
            let branchPath = "/srv/branch-\(idx)"
            let deepPath = "\(branchPath)/deep"
            let deeperPath = "\(deepPath)/leaf"
            rootEntries.append(makeRemoteEntry(branchPath, "branch-\(idx)", true))
            tree[branchPath] = [
                makeRemoteEntry("\(branchPath)/doc-\(idx).pdf", "doc-\(idx).pdf", false),
                makeRemoteEntry(deepPath, "deep", true),
                // Symlink loop back to root and duplicate reference to branch-1 must be deduplicated.
                makeRemoteEntry("/srv", "root-loop", true),
                makeRemoteEntry("/srv/branch-1", "branch-1-dup", true),
            ]
            tree[deepPath] = [
                makeRemoteEntry("\(deepPath)/deep-\(idx).pdf", "deep-\(idx).pdf", false),
                makeRemoteEntry(deeperPath, "leaf", true),
            ]
            tree[deeperPath] = [
                makeRemoteEntry("\(deeperPath)/leaf-\(idx).pdf", "leaf-\(idx).pdf", false)
            ]
        }
        tree["/srv"] = rootEntries
        let immutableTree = tree

        struct Metrics: Sendable {
            var currentInFlight = 0
            var peakInFlight = 0
            var listedPaths: [String] = []
        }

        func makeDelayedLister(
            delayNanoseconds: UInt64,
            metrics: OSAllocatedUnfairLock<Metrics>
        ) -> SearchService.RemoteDirectoryLister {
            { _, path, _, _ in
                metrics.withLock { state in
                    state.currentInFlight += 1
                    if state.currentInFlight > state.peakInFlight {
                        state.peakInFlight = state.currentInFlight
                    }
                    state.listedPaths.append(path)
                }
                if delayNanoseconds > 0 {
                    try? await Task.sleep(for: .nanoseconds(delayNanoseconds))
                }
                metrics.withLock { state in
                    state.currentInFlight -= 1
                }
                return .success(immutableTree[path] ?? [])
            }
        }

        let pdfQuery = SearchQuery(rawQuery: "ext:pdf")
        let clock = ContinuousClock()
        let delayNs: UInt64 = 35_000_000

        let sequentialMetrics = OSAllocatedUnfairLock(initialState: Metrics())
        let sequentialStart = clock.now
        let sequentialPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            maxDepth: 2,
            limit: 100,
            maxConcurrency: 1,
            isCancelled: { false },
            listDirectory: makeDelayedLister(delayNanoseconds: delayNs, metrics: sequentialMetrics)
        ).get()
        let sequentialElapsed = clock.now - sequentialStart

        let concurrentMetrics = OSAllocatedUnfairLock(initialState: Metrics())
        let concurrentStart = clock.now
        let concurrentPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            maxDepth: 2,
            limit: 100,
            maxConcurrency: 3,
            isCancelled: { false },
            listDirectory: makeDelayedLister(delayNanoseconds: delayNs, metrics: concurrentMetrics)
        ).get()
        let concurrentElapsed = clock.now - concurrentStart

        let seqSnapshot = sequentialMetrics.withLock { $0 }
        let concSnapshot = concurrentMetrics.withLock { $0 }

        #expect(seqSnapshot.peakInFlight == 1)
        #expect(concSnapshot.peakInFlight > 1)
        #expect(concSnapshot.peakInFlight <= 3)
        #expect(concurrentElapsed < sequentialElapsed)

        // Exact parity with single-threaded traversal and deduplication of symlink/duplicate paths.
        #expect(Set(concurrentPage.entries.map(\.url)) == Set(sequentialPage.entries.map(\.url)))
        #expect(concurrentPage.entries.count == 13)
        #expect(concurrentPage.reachedLimit == sequentialPage.reachedLimit)
        #expect(concurrentPage.reachedDepthLimit == sequentialPage.reachedDepthLimit)
        #expect(concurrentPage.reachedDepthLimit == true)
        #expect(concurrentPage.isTruncated == sequentialPage.isTruncated)
        #expect(Set(concSnapshot.listedPaths).count == concSnapshot.listedPaths.count)

        // Clamping maxConcurrency < 1 falls back to 1 worker.
        let clampedMetrics = OSAllocatedUnfairLock(initialState: Metrics())
        let clampedPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            maxDepth: 1,
            limit: 100,
            maxConcurrency: 0,
            isCancelled: { false },
            listDirectory: makeDelayedLister(delayNanoseconds: 5_000_000, metrics: clampedMetrics)
        ).get()
        #expect(clampedMetrics.withLock { $0.peakInFlight } == 1)
        #expect(clampedPage.reachedDepthLimit == true)
        #expect(clampedPage.entries.count == 7)

        // Limit truncation under concurrency matches single-threaded flags.
        let limitMetrics = OSAllocatedUnfairLock(initialState: Metrics())
        let limitedPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: pdfQuery,
            password: nil,
            maxDepth: 3,
            limit: 4,
            maxConcurrency: 3,
            isCancelled: { false },
            listDirectory: makeDelayedLister(delayNanoseconds: 5_000_000, metrics: limitMetrics)
        ).get()
        #expect(limitedPage.entries.count == 4)
        #expect(limitedPage.reachedLimit == true)
        #expect(limitedPage.isTruncated == true)
    }

    @Test("SearchService.searchRemoteDirectoryPage stops dispatches on cancellation and preserves root vs child error semantics")
    func remoteDirectoryConcurrentCancellationAndErrors() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Cancel SFTP",
            kind: .sftp,
            host: "10.0.0.9",
            port: 22,
            username: "ops",
            basePath: "/srv"
        )

        let makeRemoteEntry: (String, String, Bool) -> FileEntry = { path, name, isDir in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: path),
                name: name,
                isDirectory: isDir,
                fileSize: isDir ? 0 : 512,
                modificationDate: Date(),
                isRemote: true
            )
        }

        // 1. Cancellation mid-traversal prevents remaining queued directories from being dispatched.
        var cancelTree: [String: [FileEntry]] = [:]
        cancelTree["/srv"] = (1...10).map { makeRemoteEntry("/srv/dir-\($0)", "dir-\($0)", true) }
        for idx in 1...10 {
            cancelTree["/srv/dir-\(idx)"] = [
                makeRemoteEntry("/srv/dir-\(idx)/item-\(idx).txt", "item-\(idx).txt", false)
            ]
        }
        let immutableCancelTree = cancelTree

        let cancelState = OSAllocatedUnfairLock(initialState: (cancelled: false, listedCount: 0))
        let cancelLister: SearchService.RemoteDirectoryLister = { _, path, _, _ in
            let shouldDelay = cancelState.withLock { state -> Bool in
                state.listedCount += 1
                if path != "/srv" && state.listedCount >= 3 {
                    state.cancelled = true
                }
                return path != "/srv"
            }
            if shouldDelay {
                try? await Task.sleep(for: .milliseconds(25))
            }
            return .success(immutableCancelTree[path] ?? [])
        }

        let cancelledPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "ext:txt"),
            password: nil,
            maxDepth: 2,
            limit: 100,
            maxConcurrency: 2,
            isCancelled: { cancelState.withLock { $0.cancelled } },
            listDirectory: cancelLister
        ).get()
        let totalListed = cancelState.withLock { $0.listedCount }
        #expect(totalListed < 11)
        #expect(cancelledPage.entries.count < 10)

        // 2. Failing root directory returns .failure immediately.
        let rootFailResult = await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "ext:txt"),
            password: nil,
            maxConcurrency: 3,
            isCancelled: { false },
            listDirectory: { _, _, _, _ in
                .failure(FileOpError(message: "root unreachable"))
            }
        )
        if case .failure(let err) = rootFailResult {
            #expect(err.message == "root unreachable")
        } else {
            Issue.record("Expected root failure to return .failure")
        }

        // 3. Failing subdirectory after successful root records error and continues scanning siblings.
        let partialTree: [String: Result<[FileEntry], FileOpError>] = [
            "/srv": .success([
                makeRemoteEntry("/srv/broken", "broken", true),
                makeRemoteEntry("/srv/good", "good", true),
            ]),
            "/srv/broken": .failure(FileOpError(message: "permission denied")),
            "/srv/good": .success([
                makeRemoteEntry("/srv/good/found.txt", "found.txt", false)
            ]),
        ]
        let partialPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "ext:txt"),
            password: nil,
            maxConcurrency: 2,
            isCancelled: { false },
            listDirectory: { _, path, _, _ in
                partialTree[path] ?? .success([])
            }
        ).get()
        #expect(partialPage.entries.map(\.name) == ["found.txt"])
    }

    @Test("SearchService.searchRemoteDirectoryPage supports bounded content search, snippets, short-circuiting, and filtering")
    func remoteDirectoryContentSearchMatchesSnippetsAndFilters() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Content WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "reader",
            basePath: "/srv"
        )

        let makeRemoteFile: (String, String, Int64?) -> FileEntry = { path, name, size in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: path),
                name: name,
                isDirectory: false,
                fileSize: size,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let nameHitEntry = makeRemoteFile("/srv/quarterly-invoice.txt", "quarterly-invoice.txt", 256)
        let contentHitEntry = makeRemoteFile("/srv/notes.md", "notes.md", 512)
        let nulPayloadEntry = makeRemoteFile("/srv/corrupt.txt", "corrupt.txt", 256)
        let binaryEntry = makeRemoteFile("/srv/diagram.png", "diagram.png", 1024)
        let oversizedEntry = makeRemoteFile(
            "/srv/huge.log",
            "huge.log",
            SearchService.remoteContentSearchMaxFileSizeBytes + 1024
        )
        let readErrorEntry = makeRemoteFile("/srv/unreadable.txt", "unreadable.txt", 128)

        let tree: [String: [FileEntry]] = [
            "/srv": [
                nameHitEntry,
                contentHitEntry,
                nulPayloadEntry,
                binaryEntry,
                oversizedEntry,
                readErrorEntry,
            ]
        ]

        let payloads: [String: Data] = [
            "/srv/notes.md": Data("Summary: the Q4 invoice reconciliation is complete.\n".utf8),
            "/srv/corrupt.txt": Data([0x69, 0x6E, 0x76, 0x6F, 0x69, 0x63, 0x65, 0x00, 0xFF]),
        ]

        let readPaths = OSAllocatedUnfairLock(initialState: [String]())
        let reader: SearchService.RemoteFileContentReader = { _, path, _, _, maxBytes, _ in
            readPaths.withLock { $0.append(path) }
            guard let data = payloads[path] else { return nil }
            return Data(data.prefix(maxBytes))
        }

        // 1. matchContent == true matches filename hits without reading, matches content-only hits with snippets,
        //    and skips binary, oversized, NUL-byte, and unreadable files while preserving partial results.
        let contentPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "invoice"),
            password: nil,
            maxConcurrency: 2,
            matchContent: true,
            isCancelled: { false },
            listDirectory: { _, path, _, _ in .success(tree[path] ?? []) },
            readRemoteFilePrefix: reader
        ).get()

        let matchedNames = Set(contentPage.entries.map(\.name))
        #expect(matchedNames == Set(["quarterly-invoice.txt", "notes.md"]))
        let snippet = try #require(contentPage.contentSnippets[contentHitEntry.url])
        #expect(snippet.text.localizedCaseInsensitiveContains("invoice"))
        #expect(snippet.matchedTerm.lowercased() == "invoice")
        #expect(contentPage.contentSnippets[nameHitEntry.url] == nil)

        let inspectedPaths = Set(readPaths.withLock { $0 })
        #expect(!inspectedPaths.contains("/srv/quarterly-invoice.txt"))
        #expect(!inspectedPaths.contains("/srv/diagram.png"))
        #expect(!inspectedPaths.contains("/srv/huge.log"))
        #expect(inspectedPaths.contains("/srv/notes.md"))
        #expect(inspectedPaths.contains("/srv/corrupt.txt"))

        // 2. matchContent == false preserves metadata-only parity and performs zero content reads.
        readPaths.withLock { $0.removeAll() }
        let metadataOnlyPage = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "invoice"),
            password: nil,
            maxConcurrency: 2,
            matchContent: false,
            isCancelled: { false },
            listDirectory: { _, path, _, _ in .success(tree[path] ?? []) },
            readRemoteFilePrefix: reader
        ).get()

        #expect(metadataOnlyPage.entries.map(\.name) == ["quarterly-invoice.txt"])
        #expect(metadataOnlyPage.contentSnippets.isEmpty)
        #expect(readPaths.withLock { $0.isEmpty })
    }

    @Test("SearchService.searchRemoteDirectoryPage aborts remote content reads promptly on cancellation")
    func remoteDirectoryContentSearchStopsOnCancellation() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Cancel Content SFTP",
            kind: .sftp,
            host: "10.0.0.12",
            port: 22,
            username: "ops",
            basePath: "/srv"
        )

        let files = (1...12).map { idx in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/doc-\(idx).txt"),
                name: "doc-\(idx).txt",
                isDirectory: false,
                fileSize: 256,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let cancelState = OSAllocatedUnfairLock(initialState: (cancelled: false, readCount: 0))
        let reader: SearchService.RemoteFileContentReader = { _, _, _, _, _, _ in
            cancelState.withLock { state in
                state.readCount += 1
                if state.readCount >= 2 {
                    state.cancelled = true
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
            return Data("contains needle token".utf8)
        }

        let page = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "needle"),
            password: nil,
            maxConcurrency: 2,
            matchContent: true,
            isCancelled: { cancelState.withLock { $0.cancelled } },
            listDirectory: { _, path, _, _ in .success(path == "/srv" ? files : []) },
            readRemoteFilePrefix: reader
        ).get()

        let readsExecuted = cancelState.withLock { $0.readCount }
        #expect(readsExecuted < files.count)
        #expect(page.entries.count < files.count)
    }

    // MARK: - Smart Folder Predicate Builder & Extended SearchQuery

    @Test("SearchQuery parses and serializes created dates, absolute date ranges, custom sizes, and name prefix/suffix/exact operators")
    func searchQueryExtendedOperatorsParseAndSerialize() throws {
        let query = SearchQuery(
            rawQuery: "name:^report name:$final name:=invoice.pdf created:<=7d created:>2026-01-15 modified:2026-01-01..2026-03-31 size:>250MB"
        )
        let terms = try #require(query.orGroups.first)
        #expect(terms.count == 7)
        #expect(terms.contains(.name(op: .beginsWith, value: "report", negated: false)))
        #expect(terms.contains(.name(op: .endsWith, value: "final", negated: false)))
        #expect(terms.contains(.name(op: .exact, value: "invoice.pdf", negated: false)))
        #expect(terms.contains(.createdDate(.withinDays(7), negated: false)))
        #expect(terms.contains(.size(op: .greaterThan, bytes: 250 * 1024 * 1024, negated: false)))

        let jan15 = try #require(SearchQuery.parseISODate("2026-01-15"))
        let jan01 = try #require(SearchQuery.parseISODate("2026-01-01"))
        let mar31 = try #require(SearchQuery.parseISODate("2026-03-31", endOfDay: true))
        #expect(terms.contains(.createdDate(.after(jan15), negated: false)))
        #expect(terms.contains(.modifiedDate(.between(start: jan01, end: mar31), negated: false)))

        // Round-trip serialization preserves all extended tokens.
        let serialized = query.serializedQueryString()
        let reparsed = SearchQuery(rawQuery: serialized)
        #expect(reparsed.orGroups == query.orGroups)
        #expect(reparsed.requiredResourceKeys.contains(.creationDateKey))
        #expect(reparsed.requiredResourceKeys.contains(.contentModificationDateKey))
        #expect(reparsed.requiredResourceKeys.contains(.fileSizeKey))
    }

    @Test("SearchQuery evaluates nested All/Any/None SearchRuleGroup locally and compiles matching Spotlight NSPredicate")
    func searchQueryCompoundRuleGroupLocalMatchingAndSpotlightPredicate() throws {
        let jan01 = try #require(SearchQuery.parseISODate("2026-01-01"))
        let jun01 = try #require(SearchQuery.parseISODate("2026-06-01"))
        let mar15 = try #require(SearchQuery.parseISODate("2026-03-15"))
        let dec01 = try #require(SearchQuery.parseISODate("2025-12-01"))

        let group = SearchRuleGroup(
            match: .all,
            nodes: [
                .group(
                    SearchRuleGroup(
                        match: .any,
                        nodes: [
                            .term(.name(op: .beginsWith, value: "report", negated: false)),
                            .term(.name(op: .endsWith, value: "_final", negated: false)),
                        ]
                    )
                ),
                .group(
                    SearchRuleGroup(
                        match: .none,
                        nodes: [
                            .term(.ext("tmp", negated: false)),
                            .term(.name(op: .exact, value: "report.bak", negated: false)),
                        ]
                    )
                ),
                .term(.createdDate(.between(start: jan01, end: jun01), negated: false)),
            ]
        )

        let query = SearchQuery(ruleGroup: group)
        #expect(query.hasCompoundGroups == true)
        #expect(query.compoundSummaryLabel != nil)
        #expect(query.requiredResourceKeys.contains(.creationDateKey))

        let makeEntry: (String, Date) -> FileEntry = { name, created in
            FileEntry(
                url: URL(fileURLWithPath: "/tmp/\(name)"),
                name: name,
                isDirectory: false,
                fileSize: 2048,
                modificationDate: created,
                creationDate: created
            )
        }

        // Matches: begins with "report", not .tmp / report.bak, created in range.
        #expect(query.matches(makeEntry("report-q1.pdf", mar15), now: jun01) == true)
        // Matches: ends with "_final" (stem or full name), created in range.
        #expect(query.matches(makeEntry("budget_final", mar15), now: jun01) == true)
        // Rejected by None subgroup (.tmp extension).
        #expect(query.matches(makeEntry("report-q1.tmp", mar15), now: jun01) == false)
        // Rejected by None subgroup (exact name).
        #expect(query.matches(makeEntry("report.bak", mar15), now: jun01) == false)
        // Rejected by createdDate range.
        #expect(query.matches(makeEntry("report-q1.pdf", dec01), now: jun01) == false)
        // Rejected by Any subgroup (neither prefix nor suffix).
        #expect(query.matches(makeEntry("notes.pdf", mar15), now: jun01) == false)

        // Spotlight predicate compilation covers compound AND/OR/NOT, BEGINSWITH/ENDSWITH/==, and kMDItemFSCreationDate.
        let predicate = try #require(query.spotlightPredicate(matchContent: false, now: jun01))
        let format = predicate.predicateFormat
        #expect(format.contains("BEGINSWITH[cd]"))
        #expect(format.contains("ENDSWITH[cd]"))
        #expect(format.contains("kMDItemFSCreationDate"))
        #expect(format.contains("OR"))
        #expect(format.contains("NOT"))
    }

    @Test("SmartFolder Codable round-trips structured ruleGroup and decodes legacy JSON without ruleGroup")
    func smartFolderCodableRuleGroupAndLegacyBackwardCompatibility() throws {
        let group = SearchRuleGroup(
            match: .any,
            nodes: [
                .term(.ext("pdf", negated: false)),
                .term(.size(op: .greaterThan, bytes: 10 * 1024 * 1024, negated: false)),
            ]
        )
        let folder = SmartFolder(
            name: "Large or PDF",
            query: SearchQuery(ruleGroup: group).serializedQueryString(),
            ruleGroup: group,
            scope: .spotlight,
            scopePath: nil,
            matchContent: true
        )
        let encoded = try JSONEncoder().encode(folder)
        let decoded = try JSONDecoder().decode(SmartFolder.self, from: encoded)
        #expect(decoded.name == "Large or PDF")
        #expect(decoded.ruleGroup == group)
        #expect(decoded.effectiveSearchQuery.hasCompoundGroups == true)
        #expect(decoded.matchContent == true)

        // Legacy JSON without `ruleGroup` key must still decode cleanly.
        let legacyJSON = """
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Legacy Folder",
              "query": "ext:png size:>1MB",
              "scope": "currentFolder",
              "scopePath": "/tmp",
              "matchContent": false,
              "isReadOnly": false
            }
            """
        let legacyData = try #require(legacyJSON.data(using: .utf8))
        let legacyDecoded = try JSONDecoder().decode(SmartFolder.self, from: legacyData)
        #expect(legacyDecoded.name == "Legacy Folder")
        #expect(legacyDecoded.ruleGroup == nil)
        #expect(legacyDecoded.effectiveSearchQuery.orGroups.first?.count == 2)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController edits rules, supports nested groups, respects remote backend, and protects raw Spotlight predicates")
    func smartFolderPredicateSheetControllerBehavior() async throws {
        // 1. Pre-fill, add rule, add subgroup, reorder, remove, and build draft.
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Reports",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: true,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        #expect(controller.rootGroupModel.nodes.count == 1)
        let firstNodeID = try #require(controller.rootGroupModel.nodes.first?.id)

        let addedRowID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .name, textValue: "invoice", nameOperator: .beginsWith)
        )
        let subgroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .none))
        #expect(controller.rootGroupModel.nodes.count == 3)

        // Reorder newly added rule up before the first rule.
        controller.moveNode(id: addedRowID, delta: -1)
        #expect(controller.rootGroupModel.nodes.first?.id == addedRowID)

        // Remove original first rule.
        controller.removeNode(id: firstNodeID)
        #expect(controller.rootGroupModel.nodes.count == 2)

        let draft = controller.buildDraft()
        #expect(draft.name == "Reports")
        #expect(draft.scope == .currentFolder)
        #expect(draft.scopePath == "/tmp")
        #expect(draft.matchContent == true)
        #expect(draft.ruleGroup?.nodes.count == 2)
        #expect(draft.ruleGroup?.hasCompoundSemantics == true)
        #expect(subgroupID != rootID)

        // 2. Remote backend forces .remote scope and enables matchContent while cloud disables matchContent.
        let remoteController = SmartFolderPredicateSheetController(
            mode: .editSearchCriteria,
            name: "",
            query: "ext:txt",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: true,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: true
        )
        let remoteDraft = remoteController.buildDraft()
        #expect(remoteDraft.scope == .remote)
        #expect(remoteDraft.matchContent == true)
        #expect(remoteController.matchContentCheckBoxForTesting.isEnabled == true)

        let cloudController = SmartFolderPredicateSheetController(
            mode: .editSearchCriteria,
            name: "",
            query: "ext:txt",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: true,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: true,
            searchBackend: .cloud
        )
        let cloudDraft = cloudController.buildDraft()
        #expect(cloudDraft.scope == .remote)
        #expect(cloudDraft.matchContent == false)
        #expect(cloudController.matchContentCheckBoxForTesting.isEnabled == false)

        // 3. Imported raw Spotlight predicate is preserved on metadata-only edit and cleared only after confirmation.
        let importedController = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Imported PDF",
            query: "",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: "kMDItemContentTypeTree == 'com.adobe.pdf'",
            rawSpotlightScopes: ["kMDQueryScopeHome"],
            isRemoteBackend: false
        )
        #expect(importedController.isPreservingRawSpotlightPredicate == true)
        let preservedDraft = importedController.buildDraft()
        #expect(preservedDraft.rawSpotlightPredicate == "kMDItemContentTypeTree == 'com.adobe.pdf'")
        #expect(preservedDraft.rawSpotlightScopes == ["kMDQueryScopeHome"])
        #expect(preservedDraft.didReplaceRawSpotlightPredicate == false)

        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }

        // Declining confirmation keeps raw predicate intact.
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in false }
        let declined = await importedController.requestReplaceRawSpotlightPredicate()
        #expect(declined == false)
        #expect(importedController.isPreservingRawSpotlightPredicate == true)

        // Confirming clears raw predicate and switches to visual rules.
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        let confirmed = await importedController.requestReplaceRawSpotlightPredicate()
        #expect(confirmed == true)
        #expect(importedController.isPreservingRawSpotlightPredicate == false)
        let replacedDraft = importedController.buildDraft()
        #expect(replacedDraft.rawSpotlightPredicate == nil)
        #expect(replacedDraft.rawSpotlightScopes == nil)
        #expect(replacedDraft.didReplaceRawSpotlightPredicate == true)
        #expect(replacedDraft.ruleGroup != nil)
    }

    @MainActor
    @Test("MainWindowController.promptEditSmartFolder persists edited ruleGroup and reloads active pane")
    func mainWindowControllerPromptEditSmartFolderPersistsAndReloads() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-smart-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: dir.appendingPathComponent("alpha.pdf"))
        try Data("b".utf8).write(to: dir.appendingPathComponent("beta.txt"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        let origSheetHook = SmartFolderPredicateSheetController.presentationHandlerForTesting

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            SmartFolderPredicateSheetController.presentationHandlerForTesting = origSheetHook
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dir, recordHistory: false)

        let folder = SmartFolder(
            name: "Initial Smart",
            query: "ext:txt",
            scope: .currentFolder,
            scopePath: dir.path,
            matchContent: false
        )
        state.addSmartFolder(folder)
        controller.openSmartFolder(folder, in: paneID)

        let editedGroup = SearchRuleGroup(
            match: .any,
            nodes: [
                .term(.ext("pdf", negated: false)),
                .term(.name(op: .beginsWith, value: "alpha", negated: false)),
            ]
        )
        SmartFolderPredicateSheetController.presentationHandlerForTesting = { _, initialDraft, _ in
            var updated = initialDraft
            updated.name = "Updated Smart"
            updated.ruleGroup = editedGroup
            updated.serializedQuery = SearchQuery(ruleGroup: editedGroup).serializedQueryString()
            return .save(updated)
        }

        controller.promptEditSmartFolder(id: folder.id)
        for _ in 0..<50 {
            if state.settings.smartFolders.first(where: { $0.id == folder.id })?.name == "Updated Smart"
                && state.activePane?.entries.map(\.name) == ["alpha.pdf"]
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let updatedFolder = try #require(state.settings.smartFolders.first(where: { $0.id == folder.id }))
        #expect(updatedFolder.name == "Updated Smart")
        #expect(updatedFolder.ruleGroup == editedGroup)
        #expect(state.activePane?.activeSearchRuleGroup == editedGroup)
        #expect(state.activePane?.entries.map(\.name) == ["alpha.pdf"])
    }

    @MainActor
    @Test(
        "SearchFilterBarView populates Tag catalog, Created Date, Custom Size/Date, Edit Criteria, disables remote Spotlight items, and renders compound chip"
    )
    func searchFilterBarMenuCatalogRemoteRestrictionsAndCompoundChip() throws {
        let state = AppState.shared
        let origDiscovered = state.discoveredCustomTags
        let origRecent = state.recentCustomTags
        defer { state.setDiscoveredCustomTagsForTesting(origDiscovered, recent: origRecent) }

        let customTagName = "Sprint-Q4"
        state.setDiscoveredCustomTagsForTesting([customTagName], recent: [])

        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 760, height: SearchFilterBarView.barHeight))
        var capturedMenu: NSMenu?
        bar.presentAddFilterMenuOverrideForTesting = { menu in
            capturedMenu = menu
        }

        // 1. Local pane menu includes Tag catalog (with custom tag), Created Date, Custom Size/Date, and Edit Criteria.
        bar.update(queryText: "ext:pdf", scope: .currentFolder, matchContent: false, searchBackend: .local)
        bar.triggerAddFilterMenuForTesting()
        let localMenu = try #require(capturedMenu)

        let createdTitle = GotooL10n.text("search.filterBar.createdDate", defaultValue: "Created Date")
        let editCriteriaTitle = GotooL10n.text("search.filterBar.editCriteria", defaultValue: "Edit Criteria…")
        let customSizeTitle = GotooL10n.text("search.filterBar.customSize", defaultValue: "Custom Size…")
        let customDateTitle = GotooL10n.text("search.filterBar.customDateRange", defaultValue: "Custom Date / Range…")

        let tagMenuTitle = GotooL10n.text("search.filterBar.tagMenu", defaultValue: "Tag")
        let sizeMenuTitle = GotooL10n.text("search.filterBar.sizeMenu", defaultValue: "Size")
        let matchContentTitle = GotooL10n.text("search.filterBar.matchContentMenu", defaultValue: "Also Match File Contents (Name & Content)")

        let tagMenuItem = try #require(localMenu.items.first(where: { $0.title == tagMenuTitle }))
        #expect(tagMenuItem.isEnabled == true)
        let tagRepresentedNames = tagMenuItem.submenu?.items.compactMap { $0.representedObject as? String } ?? []
        #expect(tagRepresentedNames.contains(customTagName))

        let createdMenuItem = try #require(localMenu.items.first(where: { $0.title == createdTitle }))
        let createdSubmenuTitles = createdMenuItem.submenu?.items.map(\.title) ?? []
        #expect(createdSubmenuTitles.contains(customDateTitle))

        let sizeMenuItem = try #require(localMenu.items.first(where: { $0.title == sizeMenuTitle }))
        let sizeSubmenuTitles = sizeMenuItem.submenu?.items.map(\.title) ?? []
        #expect(sizeSubmenuTitles.contains(customSizeTitle))

        let hasEditCriteria = localMenu.items.contains(where: { $0.title == editCriteriaTitle })
        #expect(hasEditCriteria == true)

        // 2. Remote pane keeps Tag disabled while enabling Match Content; cloud disables both.
        bar.update(queryText: "ext:pdf", scope: .remote, matchContent: false, searchBackend: .remote)
        bar.triggerAddFilterMenuForTesting()
        let remoteMenu = try #require(capturedMenu)
        let remoteTagItem = try #require(remoteMenu.items.first(where: { $0.title == tagMenuTitle }))
        #expect(remoteTagItem.isEnabled == false)
        let remoteContentItem = try #require(remoteMenu.items.first(where: { $0.title == matchContentTitle }))
        #expect(remoteContentItem.isEnabled == true)

        bar.update(queryText: "ext:pdf", scope: .remote, matchContent: false, searchBackend: .cloud)
        bar.triggerAddFilterMenuForTesting()
        let cloudMenu = try #require(capturedMenu)
        let cloudTagItem = try #require(cloudMenu.items.first(where: { $0.title == tagMenuTitle }))
        #expect(cloudTagItem.isEnabled == false)
        let cloudContentItem = try #require(cloudMenu.items.first(where: { $0.title == matchContentTitle }))
        #expect(cloudContentItem.isEnabled == false)

        // 3. Compound ruleGroup displays a compound summary chip.
        let compoundGroup = SearchRuleGroup(
            match: .any,
            nodes: [
                .term(.ext("pdf", negated: false)),
                .term(.ext("docx", negated: false)),
            ]
        )
        bar.update(
            queryText: SearchQuery(ruleGroup: compoundGroup).serializedQueryString(),
            scope: .currentFolder,
            matchContent: false,
            searchBackend: .local,
            ruleGroup: compoundGroup
        )
        let expectedSummary = SearchQuery(ruleGroup: compoundGroup).compoundSummaryLabel
        #expect(expectedSummary != nil)
        let hasCompoundChip = bar.currentChipLabelsForTesting.contains(where: { $0 == expectedSummary })
        #expect(hasCompoundChip == true)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController blocks save on invalid rules, empty subgroups, and blank folder names")
    func smartFolderPredicateSheetBlocksInvalidSaves() throws {
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Audit",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        #expect(controller.saveButtonForTesting.isEnabled == true)

        // Add invalid rules across malformed date, zero days, negative size, and blank keyword.
        let badDateID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .modifiedDate, dateOperator: .after, dateStartText: "not-a-date")
        )
        let badDaysID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .modifiedDate, dateOperator: .withinDays, dateDaysText: "0")
        )
        let badSizeID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .size, sizeOp: .greaterThan, sizeAmountText: "-5", sizeUnit: .megabytes)
        )
        let blankTextID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .text, textValue: "   ")
        )

        // Add a subgroup and remove its only child rule to create an empty nested subgroup.
        let subgroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))
        let subgroupNode = try #require(
            controller.rootGroupModel.nodes.first(where: { $0.id == subgroupID })
        )
        let subChildID: UUID
        if case .group(let subGroup) = subgroupNode, let firstChild = subGroup.nodes.first {
            subChildID = firstChild.id
        } else {
            Issue.record("Expected nested subgroup with an initial rule")
            return
        }
        controller.removeNode(id: subChildID)

        // Strict compilation must return .invalid with all 5 errors reported by ID.
        let compilation = controller.rootGroupModel.toSearchRuleGroup()
        guard case .invalid(let report) = compilation else {
            Issue.record("Expected .invalid compilation result when rules and subgroup are invalid")
            return
        }
        #expect(report.rowErrors[badDateID] == .invalidDate)
        #expect(report.rowErrors[badDaysID] == .invalidDays)
        #expect(report.rowErrors[badSizeID] == .invalidSize)
        #expect(report.rowErrors[blankTextID] == .emptyKeyword)
        #expect(report.groupErrors[subgroupID] == .emptyGroup)
        #expect(report.errorCount == 5)

        // Save button is disabled, inline error messages are rendered, and saveAction() is rejected.
        #expect(controller.saveButtonForTesting.isEnabled == false)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: badDateID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.invalidDate.localizedMessage)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: badDaysID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.invalidDays.localizedMessage)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: badSizeID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.invalidSize.localizedMessage)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: blankTextID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.emptyKeyword.localizedMessage)
        #expect(
            controller.renderedGroupErrorTextForTesting(groupID: subgroupID)
                == SmartFolderPredicateSheetController.RuleGroupValidationError.emptyGroup.localizedMessage)
        let expectedSummary = String(
            format: GotooL10n.text(
                "smartFolder.sheet.summaryMultipleErrors",
                defaultValue: "Fix %lld invalid rules before saving"
            ),
            Int64(5)
        )
        #expect(controller.summaryLabelForTesting.stringValue == expectedSummary)

        controller.saveAction()
        #expect(controller.decision == .cancel)

        // Fix every invalid row and populate the empty subgroup.
        controller.updateRuleRow(id: badDateID) { $0.dateStartText = "2026-04-01" }
        controller.updateRuleRow(id: badDaysID) { $0.dateDaysText = "7" }
        controller.updateRuleRow(id: badSizeID) { $0.sizeAmountText = "10" }
        controller.updateRuleRow(id: blankTextID) { $0.textValue = "budget" }
        controller.addRule(toGroupID: subgroupID, row: .init(attribute: .ext, textValue: "md"))

        // Blank folder name in .editSmartFolder mode still blocks Save.
        controller.folderName = "   "
        #expect(controller.saveButtonForTesting.isEnabled == false)
        controller.saveAction()
        #expect(controller.decision == .cancel)

        // Restoring a valid folder name enables Save and persists all rules intact.
        controller.folderName = "Audit"
        #expect(controller.saveButtonForTesting.isEnabled == true)
        #expect(controller.renderedRowErrorTextForTesting(rowID: badDateID) == nil)
        #expect(controller.renderedGroupErrorTextForTesting(groupID: subgroupID) == nil)
        controller.saveAction()
        guard case .save(let draft) = controller.decision else {
            Issue.record("Expected .save decision after fixing all errors")
            return
        }
        #expect(draft.name == "Audit")
        #expect(draft.ruleGroup?.nodes.count == 6)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController round-trips negated name, regex, size, and date terms accurately")
    func smartFolderPredicateSheetNegatedRoundTrip() throws {
        let startDate = try #require(SearchQuery.parseISODate("2026-01-10", endOfDay: false))
        let endDate = try #require(SearchQuery.parseISODate("2026-02-20", endOfDay: true))

        let negatedTerms: [SearchQuery.Term] = [
            .name(op: .contains, value: "tmp", negated: true),
            .name(op: .beginsWith, value: "draft", negated: true),
            .name(op: .endsWith, value: ".bak", negated: true),
            .name(op: .exact, value: "README", negated: true),
            .regex("^test_.*", negated: true),
            .size(op: .greaterThan, bytes: 10 * 1024 * 1024, negated: true),
            .size(op: .lessThan, bytes: 512, negated: true),
            .modifiedWithinDays(7, negated: true),
            .modifiedDate(.after(startDate), negated: true),
            .modifiedDate(.before(startDate), negated: true),
            .modifiedDate(.between(start: startDate, end: endDate), negated: true),
            .createdDate(.withinDays(14), negated: true),
            .createdDate(.after(startDate), negated: true),
            .createdDate(.before(startDate), negated: true),
            .createdDate(.between(start: startDate, end: endDate), negated: true),
        ]

        let expectedGroup = SearchRuleGroup(
            match: .all,
            nodes: negatedTerms.map { .term($0) }
        )
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Negated Rules",
            query: "",
            ruleGroup: expectedGroup,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )

        let expectedTitles: [String] = [
            SmartFolderPredicateSheetController.NameOperator.doesNotContain.localizedTitle,
            SmartFolderPredicateSheetController.NameOperator.doesNotBeginWith.localizedTitle,
            SmartFolderPredicateSheetController.NameOperator.doesNotEndWith.localizedTitle,
            SmartFolderPredicateSheetController.NameOperator.isNotExact.localizedTitle,
            SmartFolderPredicateSheetController.NameOperator.doesNotMatchRegex.localizedTitle,
            SmartFolderPredicateSheetController.SizeOperator.notGreaterThan.localizedTitle,
            SmartFolderPredicateSheetController.SizeOperator.notLessThan.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notWithinDays.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notAfter.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notBefore.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notBetween.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notWithinDays.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notAfter.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notBefore.localizedTitle,
            SmartFolderPredicateSheetController.DateOperator.notBetween.localizedTitle,
        ]
        #expect(controller.rootGroupModel.nodes.count == expectedTitles.count)
        for (idx, node) in controller.rootGroupModel.nodes.enumerated() {
            #expect(controller.renderedOperatorTitleForTesting(rowID: node.id) == expectedTitles[idx])
        }

        let compiled = controller.rootGroupModel.toSearchRuleGroup()
        #expect(compiled == .valid(expectedGroup))

        controller.saveAction()
        guard case .save(let draft) = controller.decision else {
            Issue.record("Expected .save decision for valid negated rules")
            return
        }
        #expect(draft.ruleGroup == expectedGroup)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController preserves custom tag input when cleared and supports returning to catalog")
    func smartFolderPredicateSheetCustomTagLifecycle() throws {
        let firstCatalogTag = try #require(AppState.shared.tagCatalog.first?.name)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Tagged",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let tagRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .tag))

        // Starts in catalog popup mode with first catalog tag selected.
        #expect(controller.isShowingCustomTagFieldForTesting(rowID: tagRowID) == false)

        // Selecting "Custom…" activates isCustomTag = true and mounts the text field with validation error.
        controller.selectCustomTagOptionForTesting(rowID: tagRowID)
        #expect(controller.isShowingCustomTagFieldForTesting(rowID: tagRowID) == true)
        #expect(controller.saveButtonForTesting.isEnabled == false)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: tagRowID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.emptyTag.localizedMessage
        )

        // Typing a custom tag validates the row; clearing it keeps custom field mounted instead of snapping back to catalog.first.
        controller.simulatedTagFieldEditForTesting(rowID: tagRowID, text: "Sprint-Q4")
        #expect(controller.saveButtonForTesting.isEnabled == true)
        #expect(controller.renderedRowErrorTextForTesting(rowID: tagRowID) == nil)

        controller.simulatedTagFieldEditForTesting(rowID: tagRowID, text: "")
        // Trigger a full view-tree rebuild to confirm cleared custom tag does not snap back to catalog popup.
        controller.setGroupOperator(.any, forGroupID: rootID)
        #expect(controller.isShowingCustomTagFieldForTesting(rowID: tagRowID) == true)
        #expect(controller.saveButtonForTesting.isEnabled == false)
        #expect(
            controller.renderedRowErrorTextForTesting(rowID: tagRowID)
                == SmartFolderPredicateSheetController.RuleRowValidationError.emptyTag.localizedMessage
        )

        let clearedRow = controller.rootGroupModel.nodes.compactMap { node -> SmartFolderPredicateSheetController.RuleRowModel? in
            if case .rule(let row) = node, row.id == tagRowID { return row }
            return nil
        }.first
        #expect(clearedRow?.isCustomTag == true)
        #expect(clearedRow?.tagValue == "")

        // Clicking return-to-catalog restores catalog tag selection.
        controller.triggerReturnToCatalogTagForTesting(rowID: tagRowID)
        #expect(controller.isShowingCustomTagFieldForTesting(rowID: tagRowID) == false)
        #expect(controller.saveButtonForTesting.isEnabled == true)
        let restoredRow = controller.rootGroupModel.nodes.compactMap { node -> SmartFolderPredicateSheetController.RuleRowModel? in
            if case .rule(let row) = node, row.id == tagRowID { return row }
            return nil
        }.first
        #expect(restoredRow?.isCustomTag == false)
        #expect(restoredRow?.tagValue == firstCatalogTag)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController binds Return/Escape shortcuts and refreshes rule tree theme in place")
    func smartFolderPredicateSheetShortcutsAndLiveThemeRefresh() throws {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        AppState.shared.applyTheme(preset: .ivory, appearance: .light)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Themed Folder",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let subgroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))

        // Verify Return and Escape key equivalents.
        #expect(controller.saveButtonForTesting.keyEquivalent == "\r")
        #expect(controller.cancelButtonForTesting.keyEquivalent == "\u{1b}")

        let rootCardBefore = try #require(controller.renderedGroupCardForTesting(groupID: rootID))
        let subCardBefore = try #require(controller.renderedGroupCardForTesting(groupID: subgroupID))
        let lightTheme = AppState.shared.resolvedTheme
        #expect(rootCardBefore.backgroundColor == lightTheme.surfaceBackground)
        #expect(subCardBefore.backgroundColor == lightTheme.surfaceRaised)

        // Switch theme to dark and call applyTheme() — rule cards must update in place without rebuilding.
        AppState.shared.applyTheme(preset: .nordic, appearance: .dark)
        controller.applyTheme()

        let darkTheme = AppState.shared.resolvedTheme
        let expectedStroke = darkTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let rootCardAfter = try #require(controller.renderedGroupCardForTesting(groupID: rootID))
        let subCardAfter = try #require(controller.renderedGroupCardForTesting(groupID: subgroupID))

        #expect(rootCardBefore === rootCardAfter)
        #expect(subCardBefore === subCardAfter)
        #expect(rootCardAfter.backgroundColor == darkTheme.surfaceBackground)
        #expect(rootCardAfter.borderColor == darkTheme.hairline)
        #expect(rootCardAfter.borderWidth == expectedStroke)
        #expect(subCardAfter.backgroundColor == darkTheme.surfaceRaised)
        #expect(subCardAfter.borderColor == darkTheme.hairline)
        #expect(subCardAfter.borderWidth == expectedStroke)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController maintains deterministic key-view loop across modes, scopes, and save validity")
    func smartFolderPredicateSheetKeyViewLoopOrderAndDynamicRebuilds() throws {
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }

        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Invoices",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let win = try #require(controller.window)
        let rootID = controller.rootGroupModel.id
        let rowID = try #require(controller.rootGroupModel.nodes.first?.id)

        // 1. Initial key-view loop in .editSmartFolder + .currentFolder includes metadata, rules, and footer in order.
        let initialLoop = controller.rebuildKeyViewLoop()
        #expect(controller.preferredInitialFirstResponder() === controller.nameFieldForTesting.textField)
        #expect(win.initialFirstResponder === controller.nameFieldForTesting.textField)

        let nameIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.nameFieldForTesting.textField }))
        let scopeIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.scopePopUpForTesting }))
        let pathIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.scopePathFieldForTesting.textField }))
        let chooseIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.chooseFolderButtonForTesting }))
        let matchIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.matchContentCheckBoxForTesting }))
        let groupOp = try #require(controller.renderedGroupOpPopUpForTesting(groupID: rootID))
        let groupOpIdx = try #require(initialLoop.firstIndex(where: { $0 === groupOp }))
        let rowAttr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: rowID))
        let rowAttrIdx = try #require(initialLoop.firstIndex(where: { $0 === rowAttr }))
        let cancelIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.cancelButtonForTesting }))
        let saveIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.saveButtonForTesting }))

        #expect(nameIdx < scopeIdx)
        #expect(scopeIdx < pathIdx)
        #expect(pathIdx < chooseIdx)
        #expect(chooseIdx < matchIdx)
        #expect(matchIdx < groupOpIdx)
        #expect(groupOpIdx < rowAttrIdx)
        #expect(rowAttrIdx < cancelIdx)
        #expect(cancelIdx < saveIdx)

        // 2. Switching scope to .spotlight hides folder path controls and excludes them from key-view loop.
        controller.selectScopeForTesting(.spotlight)
        #expect(controller.scopePathFieldForTesting.isHidden == true)
        #expect(controller.chooseFolderButtonForTesting.isHidden == true)
        let spotlightLoop = controller.rebuildKeyViewLoop()
        #expect(!spotlightLoop.contains(where: { $0 === controller.scopePathFieldForTesting.textField }))
        #expect(!spotlightLoop.contains(where: { $0 === controller.chooseFolderButtonForTesting }))

        // 3. Disabling saveButton excludes it from the key-view loop; restoring validity re-includes it.
        controller.folderName = "   "
        #expect(controller.saveButtonForTesting.isEnabled == false)
        let invalidLoop = controller.rebuildKeyViewLoop()
        #expect(!invalidLoop.contains(where: { $0 === controller.saveButtonForTesting }))

        controller.folderName = "Invoices"
        #expect(controller.saveButtonForTesting.isEnabled == true)
        let validLoop = controller.rebuildKeyViewLoop()
        #expect(validLoop.contains(where: { $0 === controller.saveButtonForTesting }))

        // 4. .editSearchCriteria hides nameField and excludes it from keyViewLoopRoots() and initial focus.
        let criteriaController = SmartFolderPredicateSheetController(
            mode: .editSearchCriteria,
            name: "",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        #expect(criteriaController.nameFieldForTesting.isHidden == true)
        #expect(!criteriaController.keyViewLoopRoots().contains(where: { $0 === criteriaController.nameFieldForTesting }))
        let criteriaLoop = criteriaController.rebuildKeyViewLoop()
        #expect(!criteriaLoop.contains(where: { $0 === criteriaController.nameFieldForTesting.textField }))
        #expect(criteriaController.preferredInitialFirstResponder() === criteriaController.scopePopUpForTesting)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController restores focus across rule tree rebuilds and node removal")
    func smartFolderPredicateSheetRestoresFocusAcrossRebuildsAndRemoval() throws {
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }

        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Focus Audit",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let win = try #require(controller.window)
        let rootID = controller.rootGroupModel.id
        let rowAID = try #require(controller.rootGroupModel.nodes.first?.id)
        let rowBID = controller.addRule(toGroupID: rootID, row: .init(attribute: .text, textValue: "budget"))
        let subgroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))
        let subNode = try #require(controller.rootGroupModel.nodes.first(where: { $0.id == subgroupID }))
        let subRowID: UUID
        if case .group(let subGroup) = subNode, let firstChild = subGroup.nodes.first {
            subRowID = firstChild.id
        } else {
            Issue.record("Expected subgroup to contain an initial rule row")
            return
        }

        // 1. Rebuilding the tree preserves focus on the rebuilt equivalent text field.
        let fieldABefore = try #require(controller.renderedRowTextFieldsForTesting(rowID: rowAID).first)
        #expect(win.makeFirstResponder(fieldABefore.textField) == true)
        controller.setGroupOperator(.any, forGroupID: rootID)
        let fieldAAfter = try #require(controller.renderedRowTextFieldsForTesting(rowID: rowAID).first)
        #expect(fieldABefore !== fieldAAfter)
        let responderAfterRebuild = win.firstResponder
        let matchesRebuiltField: Bool
        if let tv = responderAfterRebuild as? NSTextView {
            matchesRebuiltField = (tv.delegate as AnyObject?) === fieldAAfter.textField
        } else {
            matchesRebuiltField = responderAfterRebuild === fieldAAfter.textField
        }
        #expect(matchesRebuiltField == true)

        // 2. Removing the focused row restores focus to the next surviving sibling row.
        let rowAAttr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: rowAID))
        #expect(win.makeFirstResponder(rowAAttr) == true)
        controller.removeNode(id: rowAID)
        let rowBAttr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: rowBID))
        #expect(win.firstResponder === rowBAttr)

        // 3. Removing the only row in a subgroup restores focus to the parent subgroup's + Rule button.
        let subRowAttr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: subRowID))
        #expect(win.makeFirstResponder(subRowAttr) == true)
        controller.removeNode(id: subRowID)
        let subgroupAddRuleBtn = try #require(controller.renderedGroupAddRuleButtonForTesting(groupID: subgroupID))
        #expect(win.firstResponder === subgroupAddRuleBtn)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController exposes accessible labels for metadata, all rule attributes, and validation help")
    func smartFolderPredicateSheetAccessibleLabelsAndErrorHelp() throws {
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Accessibility Audit",
            query: "kind:document",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let kindRowID = try #require(controller.rootGroupModel.nodes.first?.id)

        // 1. Metadata controls associate visible labels and expose accessibilityLabel.
        #expect(controller.nameFieldForTesting.accessibilityTitleUIElement() != nil)
        #expect(!(controller.nameFieldForTesting.accessibilityLabel() ?? "").isEmpty)
        #expect(controller.scopePopUpForTesting.accessibilityTitleUIElement() != nil)
        #expect(!(controller.scopePopUpForTesting.accessibilityLabel() ?? "").isEmpty)
        #expect(controller.scopePathFieldForTesting.accessibilityTitleUIElement() != nil)
        #expect(!(controller.scopePathFieldForTesting.accessibilityLabel() ?? "").isEmpty)

        // 2. Group operator popup has a localized label.
        let groupOp = try #require(controller.renderedGroupOpPopUpForTesting(groupID: rootID))
        #expect(!(groupOp.accessibilityLabel() ?? "").isEmpty)

        // 3. Add rows covering every RuleAttribute and date operator variant.
        let extRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .ext, textValue: "pdf"))
        let nameRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .name, textValue: "invoice"))
        let sizeRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .size, sizeAmountText: "5", sizeUnit: .megabytes))
        let daysRowID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .modifiedDate, dateOperator: .withinDays, dateDaysText: "7")
        )
        let afterDateRowID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .modifiedDate, dateOperator: .after, dateStartText: "2026-01-01")
        )
        let betweenDateRowID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .createdDate, dateOperator: .between, dateStartText: "2026-01-01", dateEndText: "2026-03-31")
        )
        let catalogTagRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .tag))
        let customTagRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .tag, tagValue: "Sprint", isCustomTag: true))
        let keywordRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .text, textValue: "report"))

        let allRowIDs = [
            kindRowID,
            extRowID,
            nameRowID,
            sizeRowID,
            daysRowID,
            afterDateRowID,
            betweenDateRowID,
            catalogTagRowID,
            customTagRowID,
            keywordRowID,
        ]
        for rowID in allRowIDs {
            for popUp in controller.renderedRowPopUpsForTesting(rowID: rowID) {
                #expect(!(popUp.accessibilityLabel() ?? "").isEmpty)
            }
            for field in controller.renderedRowTextFieldsForTesting(rowID: rowID) {
                #expect(!(field.accessibilityLabel() ?? "").isEmpty)
            }
        }

        // 4. Date range start and end inputs have distinct labels instead of identical YYYY-MM-DD placeholders.
        let betweenFields = controller.renderedRowTextFieldsForTesting(rowID: betweenDateRowID)
        #expect(betweenFields.count == 2)
        let startLabel = try #require(betweenFields[0].accessibilityLabel())
        let endLabel = try #require(betweenFields[1].accessibilityLabel())
        #expect(startLabel != endLabel)
        #expect(startLabel != "YYYY-MM-DD")
        #expect(endLabel != "YYYY-MM-DD")

        // 5. Invalid inputs expose active validation error text via accessibilityHelp and clear once fixed.
        controller.updateRuleRow(id: extRowID) { $0.textValue = "" }
        let extFieldInvalid = try #require(controller.renderedRowTextFieldsForTesting(rowID: extRowID).first)
        #expect(
            extFieldInvalid.accessibilityHelp()
                == SmartFolderPredicateSheetController.RuleRowValidationError.emptyExtension.localizedMessage
        )

        controller.updateRuleRow(id: extRowID) { $0.textValue = "pdf" }
        let extFieldValid = try #require(controller.renderedRowTextFieldsForTesting(rowID: extRowID).first)
        #expect(extFieldValid.accessibilityHelp() == nil)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController posts high-priority validation announcements and focuses first invalid control on blocked save")
    func smartFolderPredicateSheetAnnouncementsAndFocusOnBlockedSave() throws {
        @MainActor
        final class MockPoster: AccessibilityAnnouncementPosting {
            var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

            func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
                posted.append((message, priority))
            }
        }

        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }

        #expect(AccessibilityAnnouncementChannel.smartFolderBuilder.defaultDebounceInterval == 0.15)

        let poster = MockPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Announcements",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false,
            announcementService: service
        )
        let win = try #require(controller.window)
        let rootID = controller.rootGroupModel.id

        // Valid initialization must not post error announcements.
        #expect(poster.posted.isEmpty)

        // Adding an invalid rule posts a .high priority announcement.
        let invalidRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .ext, textValue: ""))
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .high)
        #expect(poster.posted.last?.message == controller.summaryLabelForTesting.stringValue)

        // Blocking saveAction() posts a .high priority announcement and focuses the first invalid control.
        poster.posted.removeAll()
        #expect(win.makeFirstResponder(controller.cancelButtonForTesting) == true)
        controller.saveAction()
        #expect(controller.decision == .cancel)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .high)

        let invalidField = try #require(controller.renderedRowTextFieldsForTesting(rowID: invalidRowID).first)
        let responder = win.firstResponder
        let focusedInvalidField: Bool
        if let tv = responder as? NSTextView {
            focusedInvalidField = (tv.delegate as AnyObject?) === invalidField.textField
        } else {
            focusedInvalidField = responder === invalidField.textField
        }
        #expect(focusedInvalidField == true)

        // Fixing the rule and blanking the folder name focuses nameField on blocked saveAction().
        controller.updateRuleRow(id: invalidRowID) { $0.textValue = "md" }
        controller.folderName = "   "
        poster.posted.removeAll()
        controller.saveAction()
        #expect(controller.decision == .cancel)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .high)
        let nameResponder = win.firstResponder
        let focusedNameField: Bool
        if let tv = nameResponder as? NSTextView {
            focusedNameField = (tv.delegate as AnyObject?) === controller.nameFieldForTesting.textField
        } else {
            focusedNameField = nameResponder === controller.nameFieldForTesting.textField
        }
        #expect(focusedNameField == true)
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController supports resizing, 200% text scaling, reflow without horizontal overflow, and hairline borders")
    func smartFolderPredicateSheetTextScaleAndResizing() throws {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        AppState.shared.applyTextScale(1.0)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Scaled Sheet",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let responsive: any TextScaleResponsive = controller
        _ = responsive
        let isRegisteredForTheme = GotooThemeRegistry.shared.activeTargets.contains { $0 === controller }
        #expect(isRegisteredForTheme == true)

        let win = try #require(controller.window)
        #expect(win.styleMask.contains(.resizable) == true)
        #expect(win.delegate === controller)

        let rootID = controller.rootGroupModel.id
        let sub1 = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))
        let sub2 = try #require(controller.addSubgroup(toGroupID: sub1, match: .none))
        _ = controller.addRule(
            toGroupID: sub2,
            row: .init(attribute: .modifiedDate, dateOperator: .between, dateStartText: "2026-01-01", dateEndText: "2026-06-01")
        )

        let metadataHeight100 = controller.metadataCardForTesting.frame.height
        let nameHeight100 = controller.nameFieldForTesting.frame.height
        let saveHeight100 = controller.saveButtonForTesting.frame.height

        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()

        #expect(controller.nameFieldForTesting.frame.height == DesignTokens.scaledDimension(28))
        #expect(controller.nameFieldForTesting.frame.height > nameHeight100)
        #expect(controller.saveButtonForTesting.frame.height == DesignTokens.scaledDimension(28))
        #expect(controller.saveButtonForTesting.frame.height > saveHeight100)
        #expect(controller.metadataCardForTesting.frame.height > metadataHeight100)
        #expect(controller.rulesScrollViewForTesting.hasHorizontalScroller == false)
        #expect(controller.rulesDocumentViewForTesting.frame.width <= controller.rulesScrollViewForTesting.bounds.width + 0.5)

        // Unfocused cards preserve DesignTokens.strokeHairline (0.5pt) in default contrast mode.
        let theme = AppState.shared.resolvedTheme
        let expectedStroke = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let rootCard = try #require(controller.renderedGroupCardForTesting(groupID: rootID))
        #expect(controller.metadataCardForTesting.borderWidth == expectedStroke)
        #expect(rootCard.borderWidth == expectedStroke)

        // Cross-control optical midline between Match/of labels and opPopUp stays aligned at 200% scale.
        let headerLabels = rootCard.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        let opPopUp = try #require(rootCard.subviews.compactMap { $0 as? GotooPopUpButton }.first)
        #expect(headerLabels.count >= 2)
        for label in headerLabels {
            #expect(abs(label.frame.midY - opPopUp.frame.midY) <= 0.5)
        }

        // contentMinSize reflects scaled minimum height.
        #expect(win.contentMinSize.height >= 600)

        // Resizing adjusts rendered group width in place without recreating focused rule text fields.
        let editedRowID = controller.addRule(toGroupID: rootID, row: .init(attribute: .ext, textValue: "swift"))
        let activeRootCard = try #require(controller.renderedGroupCardForTesting(groupID: rootID))
        let fieldBefore = try #require(controller.renderedRowTextFieldsForTesting(rowID: editedRowID).first)
        #expect(win.makeFirstResponder(fieldBefore.textField) == true)
        if let editor = win.firstResponder as? NSTextView {
            editor.setSelectedRange(NSRange(location: 2, length: 2))
        }
        let widthBefore = activeRootCard.frame.width
        let targetContentW = max(win.contentLayoutRect.width + 120, widthBefore + 160)
        win.setContentSize(NSSize(width: targetContentW, height: max(win.contentLayoutRect.height, win.contentMinSize.height)))
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: win))
        let fieldAfter = try #require(controller.renderedRowTextFieldsForTesting(rowID: editedRowID).first)
        #expect(fieldAfter === fieldBefore)
        #expect(activeRootCard.frame.width > widthBefore)
        if let editorAfter = win.firstResponder as? NSTextView {
            #expect(editorAfter.selectedRange() == NSRange(location: 2, length: 2))
        }
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController prioritizes invalid rule focus over blank name to match summary announcement")
    func smartFolderPredicateSheetFocusMatchesAnnouncementPrecedence() throws {
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "   ",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let win = try #require(controller.window)
        let invalidRowID = controller.addRule(toGroupID: controller.rootGroupModel.id, row: .init(attribute: .ext, textValue: ""))
        #expect(
            controller.summaryLabelForTesting.stringValue.contains("invalid rule") == true
                || controller.summaryLabelForTesting.stringValue.contains("无效") == true)
        controller.saveAction()
        let invalidField = try #require(controller.renderedRowTextFieldsForTesting(rowID: invalidRowID).first)
        let responder = win.firstResponder
        let focusedInvalidField: Bool
        if let tv = responder as? NSTextView {
            focusedInvalidField = (tv.delegate as AnyObject?) === invalidField.textField
        } else {
            focusedInvalidField = responder === invalidField.textField
        }
        #expect(focusedInvalidField == true)
    }

    @MainActor
    @Test("MainWindowController.applyThemeToAll dispatches live applyTextScale to TextScaleResponsive window controllers")
    func mainWindowControllerDispatchesLiveTextScaleToWindowControllers() throws {
        @MainActor
        final class MockResponsiveWC: NSWindowController, TextScaleResponsive {
            var scaleCallCount = 0

            func applyTextScale() {
                scaleCallCount += 1
            }
        }

        let mainWC = MainWindowController()
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let mockWC = MockResponsiveWC(window: win)
        win.orderFront(nil)
        defer { win.orderOut(nil) }

        mainWC.applyThemeToAll(includeRegisteredWindows: false)
        #expect(mockWC.scaleCallCount >= 1)
    }

    // MARK: - Pre-compiled SearchQuery.PreparedEvaluator

    @Test("SearchQuery prunes empty nested groups at compile time and preserves match semantics")
    func searchQueryPrunesEmptyNestedGroupsAndPreservesSemantics() {
        let nestedEmptyAll = SearchRuleGroup(
            match: .all,
            nodes: [
                .group(SearchRuleGroup(match: .any, nodes: [])),
                .group(
                    SearchRuleGroup(
                        match: .none,
                        nodes: [
                            .group(SearchRuleGroup(match: .all, nodes: []))
                        ]
                    )
                ),
            ]
        )
        let emptyQuery = SearchQuery(ruleGroup: nestedEmptyAll)
        #expect(emptyQuery.isEmpty == true)
        #expect(emptyQuery.evaluationRootGroupForTesting.nodes.isEmpty == true)
        let emptyEvaluator = emptyQuery.prepared(now: Date(timeIntervalSince1970: 1_750_000_000))
        #expect(emptyEvaluator.isEmpty == true)

        let sampleEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/quarterly-report.pdf"),
            name: "quarterly-report.pdf",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: Date(timeIntervalSince1970: 1_750_000_000),
            tagNames: ["红色"]
        )
        #expect(emptyQuery.matches(sampleEntry) == true)
        #expect(emptyEvaluator.matches(sampleEntry) == true)

        // Mix active nodes with deeply nested empty groups under all / any / none combinators.
        let mixedGroup = SearchRuleGroup(
            match: .all,
            nodes: [
                .group(nestedEmptyAll),
                .group(
                    SearchRuleGroup(
                        match: .any,
                        nodes: [
                            .group(SearchRuleGroup(match: .all, nodes: [])),
                            .term(.ext("pdf", negated: false)),
                            .term(.ext("md", negated: false)),
                        ]
                    )
                ),
                .group(
                    SearchRuleGroup(
                        match: .none,
                        nodes: [
                            .group(SearchRuleGroup(match: .any, nodes: [])),
                            .term(.name(op: .contains, value: "draft", negated: false)),
                        ]
                    )
                ),
            ]
        )
        let mixedQuery = SearchQuery(ruleGroup: mixedGroup)

        func containsEmptyNode(_ group: SearchRuleGroup) -> Bool {
            for node in group.nodes {
                if node.isEmpty {
                    return true
                }
                if case .group(let sub) = node {
                    if sub.nodes.isEmpty || containsEmptyNode(sub) {
                        return true
                    }
                }
            }
            return false
        }

        #expect(containsEmptyNode(mixedQuery.evaluationRootGroupForTesting) == false)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let evaluator = mixedQuery.prepared(now: now)
        let testEntries: [FileEntry] = [
            sampleEntry,
            FileEntry(url: URL(fileURLWithPath: "/tmp/draft-report.pdf"), name: "draft-report.pdf", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/notes.md"), name: "notes.md", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/photo.png"), name: "photo.png", isDirectory: false),
        ]
        for entry in testEntries {
            #expect(evaluator.matches(entry) == mixedQuery.matches(entry, now: now))
        }
        #expect(evaluator.matches(testEntries[0]) == true)
        #expect(evaluator.matches(testEntries[1]) == false)
        #expect(evaluator.matches(testEntries[2]) == true)
        #expect(evaluator.matches(testEntries[3]) == false)
    }

    @Test("SearchQuery.PreparedEvaluator matches withinDays boundaries, DST transitions, and swapped between bounds")
    func preparedEvaluatorDateBoundariesAndDST() throws {
        var pacificCalendar = Calendar(identifier: .gregorian)
        pacificCalendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        // 2026-03-08 is US spring-forward DST day (23-hour day).
        // 2026-03-09 12:00 PDT minus 1 calendar day is 2026-03-08 12:00 PDT (24h earlier),
        // while 2026-03-09 00:30 PDT minus 1 calendar day is 2026-03-08 00:30 PST (23h earlier).
        let afterDST = try #require(
            pacificCalendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 30))
        )
        let exactDSTCutoff = try #require(pacificCalendar.date(byAdding: .day, value: -1, to: afterDST))
        let oneSecondBeforeCutoff = exactDSTCutoff.addingTimeInterval(-1)

        // Verify clamping: withinDays(0) and withinDays(-5) clamp to 1 day.
        let clampedQuery = SearchQuery(
            ruleGroup: SearchRuleGroup(
                match: .all,
                nodes: [
                    .term(.modifiedWithinDays(0, negated: false)),
                    .term(.createdDate(.withinDays(-5), negated: false)),
                ]
            )
        )
        let dstEvaluator = clampedQuery.prepared(now: afterDST, calendar: pacificCalendar)

        let onBoundary = FileEntry(
            url: URL(fileURLWithPath: "/tmp/on-boundary.txt"),
            name: "on-boundary.txt",
            isDirectory: false,
            modificationDate: exactDSTCutoff,
            creationDate: exactDSTCutoff
        )
        let beforeBoundary = FileEntry(
            url: URL(fileURLWithPath: "/tmp/before-boundary.txt"),
            name: "before-boundary.txt",
            isDirectory: false,
            modificationDate: oneSecondBeforeCutoff,
            creationDate: exactDSTCutoff
        )
        #expect(dstEvaluator.matches(onBoundary) == true)
        #expect(dstEvaluator.matches(beforeBoundary) == false)

        // Verify parity with default Calendar.current for standard .withinDays and swapped .between bounds.
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let earlyBound = now.addingTimeInterval(-10 * 86_400)
        let lateBound = now.addingTimeInterval(-2 * 86_400)
        let swappedBetweenQuery = SearchQuery(
            ruleGroup: SearchRuleGroup(
                match: .all,
                nodes: [
                    .term(.modifiedDate(.between(start: lateBound, end: earlyBound), negated: false)),
                    .term(.modifiedWithinDays(14, negated: false)),
                ]
            )
        )
        let swappedEvaluator = swappedBetweenQuery.prepared(now: now)

        let dates: [Date] = [
            earlyBound.addingTimeInterval(-1),
            earlyBound,
            now.addingTimeInterval(-5 * 86_400),
            lateBound,
            lateBound.addingTimeInterval(1),
        ]
        for (idx, date) in dates.enumerated() {
            let entry = FileEntry(
                url: URL(fileURLWithPath: "/tmp/date-\(idx).txt"),
                name: "date-\(idx).txt",
                isDirectory: false,
                modificationDate: date
            )
            #expect(swappedEvaluator.matches(entry) == swappedBetweenQuery.matches(entry, now: now))
        }
        let inBoundEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/in.txt"),
            name: "in.txt",
            isDirectory: false,
            modificationDate: earlyBound
        )
        let outBoundEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/out.txt"),
            name: "out.txt",
            isDirectory: false,
            modificationDate: earlyBound.addingTimeInterval(-1)
        )
        #expect(swappedEvaluator.matches(inBoundEntry) == true)
        #expect(swappedEvaluator.matches(outBoundEntry) == false)
    }

    @Test("SearchQuery.PreparedEvaluator pre-resolves Finder tag aliases, regexes, supplementaryText, and is Sendable across TaskGroup")
    func preparedEvaluatorTagAliasesRegexAndSendableConcurrency() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let redQuery = SearchQuery(rawQuery: "tag:Red -tag:Blue ext:pdf")
        let redEvaluator = redQuery.prepared(now: now)

        let zhRedEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/invoice.pdf"),
            name: "invoice.pdf",
            isDirectory: false,
            tagNames: ["红色"]
        )
        let enRedEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/receipt.pdf"),
            name: "receipt.pdf",
            isDirectory: false,
            tagNames: ["red"]
        )
        let redAndBlueEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/both.pdf"),
            name: "both.pdf",
            isDirectory: false,
            tagNames: ["红色", "蓝色"]
        )
        let customTagQuery = SearchQuery(rawQuery: "tag:Finance")
        let customTagEvaluator = customTagQuery.prepared(now: now)
        let customTagEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/q4.pdf"),
            name: "q4.pdf",
            isDirectory: false,
            tagNames: ["2026-finance-team"]
        )

        for entry in [zhRedEntry, enRedEntry, redAndBlueEntry] {
            #expect(redEvaluator.matches(entry) == redQuery.matches(entry, now: now))
        }
        #expect(redEvaluator.matches(zhRedEntry) == true)
        #expect(redEvaluator.matches(enRedEntry) == true)
        #expect(redEvaluator.matches(redAndBlueEntry) == false)
        #expect(customTagEvaluator.matches(customTagEntry) == customTagQuery.matches(customTagEntry, now: now))
        #expect(customTagEvaluator.matches(customTagEntry) == true)

        // Invalid regex must return false even when negated, matching SearchQuery.matches semantics.
        let invalidRegexNegated = SearchQuery(ruleGroup: SearchRuleGroup(match: .all, nodes: [.term(.regex("[unclosed", negated: true))]))
        let invalidRegexEvaluator = invalidRegexNegated.prepared(now: now)
        #expect(invalidRegexEvaluator.matches(zhRedEntry) == false)
        #expect(invalidRegexEvaluator.matches(zhRedEntry) == invalidRegexNegated.matches(zhRedEntry, now: now))

        // Verify supplementaryText matching and ArchiveEntry Candidate overload.
        let textQuery = SearchQuery(rawQuery: "budget ext:pdf")
        let textEvaluator = textQuery.prepared(now: now)
        #expect(textEvaluator.matches(zhRedEntry, supplementaryText: "Annual budget summary") == true)
        #expect(textEvaluator.matches(zhRedEntry, supplementaryText: "Unrelated text") == false)
        let archiveCandidate = SearchQuery.Candidate(
            archiveEntry: ArchiveEntry(
                path: "2026/budget/invoice.pdf",
                isDirectory: false,
                uncompressedSize: 1024,
                modifiedText: "2026-03-01 10:00"
            )
        )
        #expect(
            textEvaluator.matches(archiveCandidate, supplementaryText: "2026/budget/invoice.pdf")
                == textQuery.matches(archiveCandidate, supplementaryText: "2026/budget/invoice.pdf", now: now)
        )
        #expect(textEvaluator.matches(archiveCandidate, supplementaryText: "2026/budget/invoice.pdf") == true)

        // Verify Sendable sharing of PreparedEvaluator across concurrent TaskGroup workers.
        let entries = [zhRedEntry, enRedEntry, redAndBlueEntry, customTagEntry]
        let concurrentMatchCount = await withTaskGroup(of: Bool.self) { group in
            for entry in entries {
                group.addTask {
                    redEvaluator.matches(entry)
                }
            }
            var count = 0
            for await matched in group {
                if matched {
                    count += 1
                }
            }
            return count
        }
        #expect(concurrentMatchCount == 2)
    }

    @Test("Benchmark: PreparedEvaluator accelerates matching 50,000 entries with compound date and tag rules")
    func preparedEvaluatorLargeBatchBenchmark() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let startBound = now.addingTimeInterval(-30 * 86_400)
        let endBound = now.addingTimeInterval(-1 * 86_400)

        let compoundGroup = SearchRuleGroup(
            match: .all,
            nodes: [
                .group(SearchRuleGroup(match: .any, nodes: [])),
                .term(.ext("pdf", negated: false)),
                .term(.modifiedWithinDays(7, negated: false)),
                .term(.createdDate(.between(start: endBound, end: startBound), negated: false)),
                .group(
                    SearchRuleGroup(
                        match: .any,
                        nodes: [
                            .term(.tag("Red", negated: false)),
                            .term(.tag("Orange", negated: false)),
                        ]
                    )
                ),
            ]
        )
        let query = SearchQuery(ruleGroup: compoundGroup)

        let totalEntries = 50_000
        var entries: [FileEntry] = []
        entries.reserveCapacity(totalEntries)
        let recentDate = now.addingTimeInterval(-3 * 86_400)
        let oldDate = now.addingTimeInterval(-20 * 86_400)
        for index in 0..<totalEntries {
            let isPDF = index % 2 == 0
            let name = isPDF ? "doc-\(index).pdf" : "note-\(index).txt"
            let modDate = index % 4 == 0 ? recentDate : oldDate
            let tags: [String] =
                if index % 8 == 0 {
                    ["红色"]
                } else if index % 8 == 4 {
                    ["Orange"]
                } else {
                    ["Green"]
                }
            entries.append(
                FileEntry(
                    url: URL(fileURLWithPath: "/tmp/bench/\(name)"),
                    name: name,
                    isDirectory: false,
                    fileSize: 2048,
                    modificationDate: modDate,
                    creationDate: recentDate,
                    tagNames: tags
                )
            )
        }

        let clock = ContinuousClock()
        var baselineMatches = 0
        let baselineDuration = clock.measure {
            for entry in entries {
                if query.matches(entry, now: now) {
                    baselineMatches += 1
                }
            }
        }

        var preparedMatches = 0
        let preparedDuration = clock.measure {
            let evaluator = query.prepared(now: now)
            for entry in entries {
                if evaluator.matches(entry) {
                    preparedMatches += 1
                }
            }
        }

        #expect(preparedMatches == baselineMatches)
        #expect(preparedMatches == totalEntries / 4)
        #expect(preparedDuration < baselineDuration)
    }

    @Test("SearchQuery parses and evaluates * and ? wildcard globs, negated globs, and OR glob queries")
    func searchQueryWildcardGlobParsingAndEvaluation() {
        let entries: [FileEntry] = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/app.log"), name: "app.log", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/error.log"), name: "error.log", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/temp.tmp"), name: "temp.tmp", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/IMG_2026_01.jpg"), name: "IMG_2026_01.jpg", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/IMG_2026_99.jpg"), name: "IMG_2026_99.jpg", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/IMG_2026_100.jpg"), name: "IMG_2026_100.jpg", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/a*b.txt"), name: "a*b.txt", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/axb.txt"), name: "axb.txt", isDirectory: false, fileSize: 100),
            FileEntry(url: URL(fileURLWithPath: "/tmp/docs"), name: "docs", isDirectory: true, fileSize: nil),
        ]

        // 1. Star wildcard (*.log)
        let logQuery = SearchQuery(rawQuery: "*.log")
        #expect(logQuery.orGroups == [[.glob("*.log", negated: false)]])
        let logMatches = entries.filter { logQuery.matches($0) }.map(\.name)
        #expect(logMatches == ["app.log", "error.log"])

        // 2. Question-mark single-character wildcard (IMG_2026_??.jpg)
        let imgQuery = SearchQuery(rawQuery: "IMG_2026_??.jpg")
        #expect(imgQuery.orGroups == [[.glob("IMG_2026_??.jpg", negated: false)]])
        let imgMatches = entries.filter { imgQuery.matches($0) }.map(\.name)
        #expect(imgMatches == ["IMG_2026_01.jpg", "IMG_2026_99.jpg"])

        // 3. Negated glob (-*.tmp)
        let notTmpQuery = SearchQuery(rawQuery: "-*.tmp -kind:folder")
        #expect(notTmpQuery.orGroups == [[.glob("*.tmp", negated: true), .kind(.folder, negated: true)]])
        let notTmpNames = entries.filter { notTmpQuery.matches($0) }.map(\.name)
        #expect(!notTmpNames.contains("temp.tmp"))
        #expect(!notTmpNames.contains("docs"))
        #expect(notTmpNames.contains("app.log"))

        // 4. OR glob queries (*.log OR IMG_2026_??.jpg)
        let orGlobQuery = SearchQuery(rawQuery: "*.log OR IMG_2026_??.jpg")
        #expect(orGlobQuery.orGroups == [[.glob("*.log", negated: false)], [.glob("IMG_2026_??.jpg", negated: false)]])
        let orMatches = entries.filter { orGlobQuery.matches($0) }.map(\.name)
        #expect(orMatches == ["app.log", "error.log", "IMG_2026_01.jpg", "IMG_2026_99.jpg"])

        // 5. Quoted literal asterisk stays .text and does not act as a wildcard
        let quotedLiteral = SearchQuery(rawQuery: "\"a*b\"")
        #expect(quotedLiteral.orGroups == [[.text("a*b", negated: false)]])
        let quotedMatches = entries.filter { quotedLiteral.matches($0) }.map(\.name)
        #expect(quotedMatches == ["a*b.txt"])

        // 6. Negated quoted literal asterisk
        let negatedQuoted = SearchQuery(rawQuery: "-\"a*b\" *.txt")
        #expect(negatedQuoted.orGroups == [[.text("a*b", negated: true), .glob("*.txt", negated: false)]])
        let negatedQuotedMatches = entries.filter { negatedQuoted.matches($0) }.map(\.name)
        #expect(negatedQuotedMatches == ["axb.txt"])
    }

    @Test("SearchQuery compiles Spotlight LIKE[cd] predicates and round-trips serialized glob and quoted literal terms")
    func searchQueryGlobSpotlightAndSerializationRoundTrip() {
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)

        let globQuery = SearchQuery(rawQuery: "*.log -*.tmp OR IMG_??.jpg")
        let serialized = globQuery.serializedQueryString()
        #expect(serialized == "(*.log -*.tmp) OR IMG_??.jpg")
        let reparsed = SearchQuery(rawQuery: serialized)
        #expect(reparsed.orGroups == globQuery.orGroups)

        let parenFilenameQuery = SearchQuery(rawQuery: "(report(1).pdf -draft) OR \"(literal)\"")
        #expect(
            parenFilenameQuery.orGroups == [
                [.text("report(1).pdf", negated: false), .text("draft", negated: true)],
                [.text("(literal)", negated: false)],
            ]
        )
        let reparsedParenFilename = SearchQuery(rawQuery: parenFilenameQuery.serializedQueryString())
        #expect(reparsedParenFilename.orGroups == parenFilenameQuery.orGroups)

        let quotedQuery = SearchQuery(rawQuery: "\"a*b\" -\"c?d\"")
        let serializedQuoted = quotedQuery.serializedQueryString()
        #expect(serializedQuoted == "\"a*b\" -\"c?d\"")
        let reparsedQuoted = SearchQuery(rawQuery: serializedQuoted)
        #expect(reparsedQuoted.orGroups == quotedQuery.orGroups)

        let predicate = globQuery.spotlightPredicate(matchContent: false, now: fixedNow)
        #expect(predicate != nil)
        let format = predicate?.predicateFormat ?? ""
        #expect(format.contains("LIKE[cd]"))
        #expect(format.contains("*.log"))
        #expect(format.contains("NOT"))
        #expect(format.contains("*.tmp"))
        #expect(format.contains("OR"))
        #expect(format.contains("IMG_??.jpg"))

        let backslashGlob = SearchQuery(rawQuery: "foo\\*.txt")
        let backslashPred = backslashGlob.spotlightPredicate(matchContent: false, now: fixedNow)
        #expect(backslashPred != nil)
        let backslashFormat = backslashPred?.predicateFormat ?? ""
        #expect(backslashFormat.contains("LIKE[cd]"))
        #expect(backslashFormat.contains("\\\\"))
    }

    @MainActor
    @Test("Match & Select handles empty queries safely, applies Replace/Add/Deselect math, and persists recent patterns")
    func matchSelectModesEmptyQueryAndHistory() {
        let urlA = URL(fileURLWithPath: "/tmp/a.log")
        let urlB = URL(fileURLWithPath: "/tmp/b.log")
        let urlC = URL(fileURLWithPath: "/tmp/c.txt")
        let urlDir = URL(fileURLWithPath: "/tmp/logs")
        let entries: [FileEntry] = [
            FileEntry(url: urlA, name: "a.log", isDirectory: false, fileSize: 10),
            FileEntry(url: urlB, name: "b.log", isDirectory: false, fileSize: 20),
            FileEntry(url: urlC, name: "c.txt", isDirectory: false, fileSize: 30),
            FileEntry(url: urlDir, name: "logs", isDirectory: true, fileSize: nil),
        ]

        // Empty query produces zero matches in Match & Select
        let emptyQuery = SearchQuery(rawQuery: "   ")
        #expect(emptyQuery.isEmpty)
        let emptyMatched = MatchSelectWindowController.matchedURLs(for: emptyQuery, in: entries)
        #expect(emptyMatched.isEmpty)

        // Files Only (-kind:folder) excludes directories
        let filesOnlyQuery = SearchQuery(rawQuery: "-kind:folder")
        let filesOnlyMatched = MatchSelectWindowController.matchedURLs(for: filesOnlyQuery, in: entries)
        #expect(filesOnlyMatched == Set([urlA, urlB, urlC]))

        // Replace / Add / Deselect selection math
        let initialSelection: Set<URL> = [urlA, urlC]
        let logMatches = MatchSelectWindowController.matchedURLs(for: SearchQuery(rawQuery: "*.log"), in: entries)
        #expect(logMatches == Set([urlA, urlB]))

        let replaced = MatchSelectMode.applySelection(mode: .replace, currentSelection: initialSelection, matched: logMatches)
        #expect(replaced == Set([urlA, urlB]))

        let added = MatchSelectMode.applySelection(mode: .add, currentSelection: initialSelection, matched: logMatches)
        #expect(added == Set([urlA, urlB, urlC]))

        let deselected = MatchSelectMode.applySelection(mode: .deselect, currentSelection: initialSelection, matched: logMatches)
        #expect(deselected == Set([urlC]))

        // Recent pattern history persistence and deduplication
        let suiteName = "Gotoo.MatchSelectTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(MatchSelectWindowController.loadRecentPatterns(from: defaults).isEmpty)
        MatchSelectWindowController.recordRecentPattern("*.log", in: defaults)
        MatchSelectWindowController.recordRecentPattern("IMG_??.jpg", in: defaults)
        MatchSelectWindowController.recordRecentPattern("*.log", in: defaults)
        MatchSelectWindowController.recordRecentPattern("   ", in: defaults)
        #expect(MatchSelectWindowController.loadRecentPatterns(from: defaults) == ["*.log", "IMG_??.jpg"])
    }

    @Test("MatchSelectMode.evaluateSelection computes accurate Replace, Add, and Deselect selection deltas")
    func matchSelectEvaluateSelectionDeltas() {
        let log1 = URL(fileURLWithPath: "/tmp/a.log")
        let log2 = URL(fileURLWithPath: "/tmp/b.log")
        let log3 = URL(fileURLWithPath: "/tmp/c.log")
        let log4 = URL(fileURLWithPath: "/tmp/d.log")
        let log5 = URL(fileURLWithPath: "/tmp/e.log")
        let png1 = URL(fileURLWithPath: "/tmp/p1.png")
        let png2 = URL(fileURLWithPath: "/tmp/p2.png")

        // Add mode: 3 already-selected .log files + 2 unselected .log files -> 2 added, 5 selected
        let addDelta = MatchSelectMode.evaluateSelection(
            mode: .add,
            currentSelection: [log1, log2, log3],
            matched: [log1, log2, log3, log4, log5]
        )
        #expect(addDelta.addedCount == 2)
        #expect(addDelta.removedCount == 0)
        #expect(addDelta.updatedSelection == [log1, log2, log3, log4, log5])

        // Deselect mode: 2 selected .png files and 4 unselected .log matches -> 0 deselected, 2 remaining
        let disjointDeselect = MatchSelectMode.evaluateSelection(
            mode: .deselect,
            currentSelection: [png1, png2],
            matched: [log1, log2, log3, log4]
        )
        #expect(disjointDeselect.addedCount == 0)
        #expect(disjointDeselect.removedCount == 0)
        #expect(disjointDeselect.updatedSelection == [png1, png2])

        // Deselect mode with partial overlap: removes only currently selected matches
        let overlappingDeselect = MatchSelectMode.evaluateSelection(
            mode: .deselect,
            currentSelection: [log1, log2, png1, png2],
            matched: [log1, log2, log3]
        )
        #expect(overlappingDeselect.addedCount == 0)
        #expect(overlappingDeselect.removedCount == 2)
        #expect(overlappingDeselect.updatedSelection == [png1, png2])

        // Replace mode reports exact added/removed delta against current selection
        let replaceDelta = MatchSelectMode.evaluateSelection(
            mode: .replace,
            currentSelection: [log1, png1],
            matched: [log1, log2, log3]
        )
        #expect(replaceDelta.updatedSelection == [log1, log2, log3])
        #expect(replaceDelta.addedCount == 2)
        #expect(replaceDelta.removedCount == 1)
    }

    @Test("SearchQuery captures invalid regex diagnostics without altering valid regex matching")
    func searchQueryRegexCompilationDiagnostics() {
        let validEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/report_09.log"),
            name: "report_09.log",
            isDirectory: false,
            fileSize: 12
        )
        let otherEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/notes.txt"),
            name: "notes.txt",
            isDirectory: false,
            fileSize: 12
        )

        let validQuery = SearchQuery(rawQuery: "/report_[0-9]+/")
        #expect(!validQuery.hasRegexErrors)
        #expect(validQuery.regexErrors.isEmpty)
        let validEvaluator = validQuery.prepared()
        #expect(validEvaluator.matches(validEntry))
        #expect(!validEvaluator.matches(otherEntry))

        let invalidQuery = SearchQuery(rawQuery: "/report_[0-9/")
        #expect(invalidQuery.hasRegexErrors)
        #expect(invalidQuery.regexErrors.count == 1)
        #expect(invalidQuery.regexErrors[0].pattern == "report_[0-9")
        #expect(!invalidQuery.regexErrors[0].reason.isEmpty)
        #expect(!invalidQuery.prepared().matches(validEntry))

        // Duplicate invalid regexes are deduplicated while preserving declaration order
        let multiInvalid = SearchQuery(rawQuery: "/[unclosed/ OR /(bad/ OR /[unclosed/")
        #expect(multiInvalid.hasRegexErrors)
        #expect(multiInvalid.regexErrors.map(\.pattern) == ["[unclosed", "(bad"])

        // Structured SearchRuleGroup initializer also captures regex diagnostics
        let ruleGroup = SearchRuleGroup(
            match: .all,
            nodes: [.term(.regex("[unclosed", negated: false))]
        )
        let groupQuery = SearchQuery(ruleGroup: ruleGroup)
        #expect(groupQuery.hasRegexErrors)
        #expect(groupQuery.regexErrors.count == 1)
        #expect(groupQuery.regexErrors[0].pattern == "[unclosed")
    }

    @MainActor
    @Test("SmartFolderPredicateSheetController validates regex syntax inline for positive and negated rules")
    func smartFolderPredicateSheetValidatesRegexSyntaxInline() {
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Regex Audit",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        #expect(controller.saveButtonForTesting.isEnabled == true)

        let emptyRegexID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .name, textValue: "   ", nameOperator: .regex)
        )
        let badRegexID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .name, textValue: "[unclosed", nameOperator: .regex)
        )
        let badNegatedRegexID = controller.addRule(
            toGroupID: rootID,
            row: .init(attribute: .name, textValue: "(unterminated", nameOperator: .doesNotMatchRegex)
        )

        let compilation = controller.rootGroupModel.toSearchRuleGroup()
        guard case .invalid(let report) = compilation else {
            Issue.record("Expected .invalid compilation result when regex rules are empty or malformed")
            return
        }
        #expect(report.rowErrors[emptyRegexID] == .emptyRegex)
        #expect(report.rowErrors[badRegexID] == .invalidRegex)
        #expect(report.rowErrors[badNegatedRegexID] == .invalidRegex)
        #expect(report.errorCount == 3)

        let expectedInvalidMessage = SmartFolderPredicateSheetController.RuleRowValidationError.invalidRegex.localizedMessage
        let expectedEmptyMessage = SmartFolderPredicateSheetController.RuleRowValidationError.emptyRegex.localizedMessage
        #expect(controller.saveButtonForTesting.isEnabled == false)
        #expect(controller.renderedRowErrorTextForTesting(rowID: emptyRegexID) == expectedEmptyMessage)
        #expect(controller.renderedRowErrorTextForTesting(rowID: badRegexID) == expectedInvalidMessage)
        #expect(controller.renderedRowErrorTextForTesting(rowID: badNegatedRegexID) == expectedInvalidMessage)

        controller.saveAction()
        #expect(controller.decision == .cancel)

        controller.updateRuleRow(id: emptyRegexID) { $0.textValue = "^invoice_\\d+\\.pdf$" }
        controller.updateRuleRow(id: badRegexID) { $0.textValue = "report-[0-9]{4}" }
        controller.updateRuleRow(id: badNegatedRegexID) { $0.textValue = "\\.tmp$" }

        #expect(controller.saveButtonForTesting.isEnabled == true)
        #expect(controller.renderedRowErrorTextForTesting(rowID: emptyRegexID) == nil)
        #expect(controller.renderedRowErrorTextForTesting(rowID: badRegexID) == nil)
        #expect(controller.renderedRowErrorTextForTesting(rowID: badNegatedRegexID) == nil)

        controller.saveAction()
        guard case .save(let draft) = controller.decision else {
            Issue.record("Expected .save decision after fixing malformed regex rules")
            return
        }
        let savedTerms = draft.ruleGroup?.allTerms() ?? []
        #expect(savedTerms.contains(.regex("^invoice_\\d+\\.pdf$", negated: false)))
        #expect(savedTerms.contains(.regex("report-[0-9]{4}", negated: false)))
        #expect(savedTerms.contains(.regex("\\.tmp$", negated: true)))

        // Opening a legacy saved Smart Folder with a malformed regex immediately surfaces .invalidRegex and blocks Save.
        let legacyGroup = SearchRuleGroup(match: .all, nodes: [.term(.regex("[legacy-broken", negated: false))])
        let legacyController = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Legacy Broken Regex",
            query: "/[legacy-broken/",
            ruleGroup: legacyGroup,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        #expect(legacyController.saveButtonForTesting.isEnabled == false)
        if case .rule(let legacyRow) = legacyController.rootGroupModel.nodes.first {
            #expect(legacyController.renderedRowErrorTextForTesting(rowID: legacyRow.id) == expectedInvalidMessage)
        } else {
            Issue.record("Expected legacy Smart Folder to load its malformed regex row")
        }
    }

    @Test("SearchQuery records invalid regex patterns for rule groups and raw queries while failing closed")
    func searchQueryRecordsInvalidRegexPatterns() {
        #expect(SearchQuery.validateRegexPattern("^invoice_\\d+\\.pdf$") == true)
        #expect(SearchQuery.validateRegexPattern("[unclosed") == false)

        let sampleEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/invoice_2026.pdf"),
            name: "invoice_2026.pdf",
            isDirectory: false
        )

        let validQuery = SearchQuery(ruleGroup: SearchRuleGroup(match: .all, nodes: [.term(.regex("^invoice_\\d+\\.pdf$", negated: false))]))
        #expect(validQuery.invalidRegexPatterns.isEmpty)
        #expect(validQuery.matches(sampleEntry) == true)

        let invalidGroup = SearchRuleGroup(
            match: .any,
            nodes: [
                .term(.regex("[unclosed", negated: false)),
                .term(.regex("(unterminated", negated: true)),
                .term(.regex("[unclosed", negated: true)),
            ]
        )
        let invalidGroupQuery = SearchQuery(ruleGroup: invalidGroup)
        #expect(invalidGroupQuery.invalidRegexPatterns == ["[unclosed", "(unterminated"])
        #expect(invalidGroupQuery.matches(sampleEntry) == false)

        let rawInvalidQuery = SearchQuery(rawQuery: "/[unclosed/ ext:pdf")
        #expect(rawInvalidQuery.invalidRegexPatterns == ["[unclosed"])
        #expect(rawInvalidQuery.matches(sampleEntry) == false)

        let rawNegatedInvalidQuery = SearchQuery(rawQuery: "-/(unterminated/")
        #expect(rawNegatedInvalidQuery.invalidRegexPatterns == ["(unterminated"])
        #expect(rawNegatedInvalidQuery.matches(sampleEntry) == false)
    }
}
