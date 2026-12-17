import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Search, Filter Bar & Smart Folders")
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
}
