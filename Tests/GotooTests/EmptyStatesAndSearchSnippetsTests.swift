import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import GotooCore

@Suite("Typed Empty States & Inline Search Snippets")
struct EmptyStatesAndSearchSnippetsTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-empty-snippet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makePDFData(pages: [String]) -> Data? {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            return nil
        }

        for pageText in pages {
            context.beginPDFPage(nil)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.black,
            ]
            (pageText as NSString).draw(at: NSPoint(x: 24, y: 120), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    @Test("PaneEmptyState.resolve classifies all six empty states with expected actions and precedence")
    func paneEmptyStateClassification() {
        let filterState = PaneEmptyState.resolve(
            quickFilterQuery: "invoice",
            isSearching: true,
            searchQuery: "other",
            isTrashDirectory: true,
            hiddenItemCount: 5,
            isReadOnly: true,
            canPaste: true
        )
        #expect(filterState == .quickFilterNoMatch(query: "invoice"))
        #expect(filterState.actions == [.clearFilter])

        let searchLocalState = PaneEmptyState.resolve(
            isSearching: true,
            searchQuery: "roadmap",
            searchScope: .currentFolder,
            searchMatchContent: false,
            allowsMatchContent: true,
            allowsSpotlightScope: true
        )
        #expect(
            searchLocalState
                == .searchNoMatch(query: "roadmap", canSearchThisMac: true, canEnableContentSearch: true)
        )
        #expect(searchLocalState.actions == [.searchThisMac, .enableContentSearch])

        let searchSpotlightContentState = PaneEmptyState.resolve(
            isSearching: true,
            searchQuery: "roadmap",
            searchScope: .spotlight,
            searchMatchContent: true,
            allowsMatchContent: true,
            allowsSpotlightScope: true
        )
        #expect(searchSpotlightContentState.actions.isEmpty)

        let trashState = PaneEmptyState.resolve(isTrashDirectory: true, hiddenItemCount: 2, canPaste: true)
        #expect(trashState == .emptyTrash)
        #expect(trashState.actions.isEmpty)

        let hiddenOnlyState = PaneEmptyState.resolve(hiddenItemCount: 3, showHiddenFiles: false, canPaste: true)
        #expect(hiddenOnlyState == .hiddenOnly(hiddenCount: 3))
        #expect(hiddenOnlyState.actions == [.showHiddenFiles])
        #expect(hiddenOnlyState.title.contains("3"))

        let readOnlyState = PaneEmptyState.resolve(isReadOnly: true, canPaste: true)
        #expect(readOnlyState == .readOnlyEmpty)
        #expect(readOnlyState.actions.isEmpty)

        let emptyWithoutPaste = PaneEmptyState.resolve(canPaste: false)
        #expect(emptyWithoutPaste == .emptyFolder(canPaste: false))
        #expect(emptyWithoutPaste.actions == [.newFolder, .newFile])

        let emptyWithPaste = PaneEmptyState.resolve(canPaste: true)
        #expect(emptyWithPaste == .emptyFolder(canPaste: true))
        #expect(emptyWithPaste.actions == [.newFolder, .newFile, .paste])
    }

    @Test("FileService.loadEntriesWithMetadataResult counts hidden dotfiles and custom patterns accurately")
    func fileServiceHiddenItemCount() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("a".utf8).write(to: dir.appendingPathComponent(".env"))
        try Data("b".utf8).write(to: dir.appendingPathComponent(".gitignore"))
        try Data("c".utf8).write(to: dir.appendingPathComponent("temp.bak"))

        let syncDefault = FileService.loadEntriesWithMetadataResult(at: dir, showHidden: false)
        switch syncDefault {
        case .success(let payload):
            #expect(payload.entries.count == 1)
            #expect(payload.hiddenItemCount == 2)
        case .failure(let error):
            Issue.record("Unexpected load error: \(error)")
        }

        let syncWithPattern = FileService.loadEntriesWithMetadataResult(
            at: dir,
            showHidden: false,
            customHiddenPatterns: ["*.bak"]
        )
        switch syncWithPattern {
        case .success(let payload):
            #expect(payload.entries.isEmpty)
            #expect(payload.hiddenItemCount == 3)
        case .failure(let error):
            Issue.record("Unexpected load error: \(error)")
        }

        let asyncShowHidden = await FileService.loadEntriesWithMetadataResultAsync(
            at: dir,
            showHidden: true,
            customHiddenPatterns: ["*.bak"]
        )
        switch asyncShowHidden {
        case .success(let payload):
            #expect(payload.entries.count == 3)
            #expect(payload.hiddenItemCount == 0)
        case .failure(let error):
            Issue.record("Unexpected async load error: \(error)")
        }
    }

    @Test("EmptyFolderView hits action buttons while passing clicks outside the button cluster through")
    @MainActor
    func emptyFolderViewSelectiveHitTesting() throws {
        let view = EmptyFolderView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        view.layoutSubtreeIfNeeded()
        #expect(view.hitTest(NSPoint(x: 240, y: 160)) == nil)

        var triggered: [PaneEmptyAction] = []
        view.onAction = { triggered.append($0) }
        view.configure(state: .emptyFolder(canPaste: true))
        view.layoutSubtreeIfNeeded()

        let newFolderBtn = try #require(view.actionButton(for: .newFolder))
        let newFileBtn = try #require(view.actionButton(for: .newFile))
        let pasteBtn = try #require(view.actionButton(for: .paste))

        let btnCenterInView = view.convert(
            NSPoint(x: newFolderBtn.bounds.midX, y: newFolderBtn.bounds.midY),
            from: newFolderBtn
        )
        let hitView = view.hitTest(btnCenterInView)
        #expect(hitView === newFolderBtn)

        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)

        newFolderBtn.performClick(nil)
        newFileBtn.performClick(nil)
        pasteBtn.performClick(nil)
        #expect(triggered == [.newFolder, .newFile, .paste])

        view.configure(state: .emptyTrash)
        view.layoutSubtreeIfNeeded()
        #expect(view.displayedActions.isEmpty)
        #expect(view.hitTest(btnCenterInView) == nil)
    }

    @Test("FileBrowserView propagates typed empty states across all five view modes")
    @MainActor
    func fileBrowserPropagatesEmptyStatesAcrossAllModes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        let modes: [ViewMode] = [.list, .icons, .gallery, .columns, .spatial]

        for mode in modes {
            var pane = PaneState(currentURL: dir, viewMode: mode)
            pane.entries = []
            pane.hiddenItemCount = 4
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()

            let emptyView: EmptyFolderView
            switch mode {
            case .list:
                emptyView = browser.listView.emptyStateViewForTesting
            case .icons:
                emptyView = browser.iconsView.emptyStateViewForTesting
            case .gallery:
                emptyView = browser.galleryView.emptyStateViewForTesting
            case .columns:
                emptyView = browser.columnsView.emptyStateViewForTesting
            case .spatial:
                emptyView = browser.spatialView.emptyStateViewForTesting
            }
            #expect(!emptyView.isHidden)
            #expect(emptyView.currentState == .hiddenOnly(hiddenCount: 4))
            #expect(emptyView.displayedActions == [.showHiddenFiles])
        }

        var searchPane = PaneState(currentURL: dir, viewMode: .list)
        searchPane.isSearching = true
        searchPane.searchQuery = "missing-token"
        searchPane.searchScope = .currentFolder
        searchPane.searchMatchContent = false
        searchPane.entries = []
        browser.update(pane: searchPane)
        browser.layoutSubtreeIfNeeded()

        #expect(
            browser.listView.emptyStateViewForTesting.currentState
                == .searchNoMatch(query: "missing-token", canSearchThisMac: true, canEnableContentSearch: true)
        )

        var filterPane = PaneState(currentURL: dir, viewMode: .list)
        let entryURL = dir.appendingPathComponent("alpha.txt")
        try Data("alpha".utf8).write(to: entryURL)
        filterPane.entries = [FileService.makeEntry(for: entryURL)]
        browser.update(pane: filterPane)
        browser.setQuickFilterQueryForTesting("zzz")
        browser.layoutSubtreeIfNeeded()

        #expect(browser.listView.emptyStateViewForTesting.currentState == .quickFilterNoMatch(query: "zzz"))
        let clearBtn = try #require(browser.listView.emptyStateViewForTesting.actionButton(for: .clearFilter))
        clearBtn.performClick(nil)
        #expect(browser.listView.emptyStateViewForTesting.isHidden)
    }

    @Test("SearchContentSnippetExtractor extracts text, code, and PDF snippets with bounds and cancellation")
    @MainActor
    func snippetExtractorTextCodePDFAndCaps() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let codeURL = dir.appendingPathComponent("Router.swift")
        let codeContent = """
            import Foundation

            func handleSearchRequest(query: String) {
                let normalized = query.trimmingCharacters(in: .whitespaces)
                print("Dispatching Spotlight query: \\(normalized)")
            }
            """
        try Data(codeContent.utf8).write(to: codeURL)

        let codeSnippet = try #require(
            SearchContentSnippetExtractor.extractSnippet(from: codeURL, terms: ["Spotlight"])
        )
        #expect(!codeSnippet.text.contains("\n"))
        let nsText = codeSnippet.text as NSString
        #expect(codeSnippet.matchRange.location + codeSnippet.matchRange.length <= nsText.length)
        #expect(nsText.substring(with: codeSnippet.matchRange).lowercased() == "spotlight")

        let cancelledSnippet = SearchContentSnippetExtractor.extractSnippet(
            from: codeURL,
            terms: ["Spotlight"],
            isCancelled: { true }
        )
        #expect(cancelledSnippet == nil)

        let binaryURL = dir.appendingPathComponent("blob.txt")
        var binaryBytes = Data("Spotlight".utf8)
        binaryBytes.append(0)
        binaryBytes.append(contentsOf: [1, 2, 3])
        try binaryBytes.write(to: binaryURL)
        #expect(SearchContentSnippetExtractor.extractSnippet(from: binaryURL, terms: ["Spotlight"]) == nil)

        let largeURL = dir.appendingPathComponent("large.txt")
        let padding = String(repeating: "a", count: SearchContentSnippetExtractor.maxTextBytes + 1024)
        try Data((padding + "needleBeyondCap").utf8).write(to: largeURL)
        #expect(SearchContentSnippetExtractor.extractSnippet(from: largeURL, terms: ["needleBeyondCap"]) == nil)

        let pdfURL = dir.appendingPathComponent("spec.pdf")
        let pdfData = try #require(
            makePDFData(pages: [
                "First page overview text.",
                "Second page mentions QuarterlyBudget milestone clearly.",
            ])
        )
        try pdfData.write(to: pdfURL)
        let pdfSnippet = try #require(
            SearchContentSnippetExtractor.extractSnippet(from: pdfURL, terms: ["QuarterlyBudget"])
        )
        let pdfNS = pdfSnippet.text as NSString
        #expect(pdfNS.substring(with: pdfSnippet.matchRange).lowercased() == "quarterlybudget")

        let longPDFURL = dir.appendingPathComponent("long.pdf")
        var longPages = Array(repeating: "Filler page content.", count: SearchContentSnippetExtractor.maxPDFPages)
        longPages.append("Page21SecretToken")
        let longPDFData = try #require(makePDFData(pages: longPages))
        try longPDFData.write(to: longPDFURL)
        #expect(SearchContentSnippetExtractor.extractSnippet(from: longPDFURL, terms: ["Page21SecretToken"]) == nil)

        let query = SearchQuery(rawQuery: "roadmap ext:md -draft \"quarterly budget\"")
        let positiveTerms = SearchContentSnippetExtractor.positiveTextTerms(from: query)
        #expect(positiveTerms == ["roadmap", "quarterly budget"])
    }

    @Test("FileListView increases row height only for rows with search content snippets")
    @MainActor
    func fileListViewSnippetRowHeightAndCellRendering() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let matchedURL = dir.appendingPathComponent("a_matched.txt")
        let plainURL = dir.appendingPathComponent("b_plain.txt")
        try Data("Contains alphaKeyword in body".utf8).write(to: matchedURL)
        try Data("Nothing special here".utf8).write(to: plainURL)

        let entries = [
            FileService.makeEntry(for: matchedURL),
            FileService.makeEntry(for: plainURL),
        ]
        let snippet = try #require(
            SearchContentSnippetExtractor.extractSnippet(from: matchedURL, terms: ["alphaKeyword"])
        )

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.setEntries(
            entries,
            sortKey: .name,
            ascending: true,
            contentSnippets: [matchedURL: snippet]
        )
        listView.layoutSubtreeIfNeeded()

        let matchedHeight = listView.rowHeightForTesting(at: 0)
        let plainHeight = listView.rowHeightForTesting(at: 1)
        #expect(matchedHeight > plainHeight)

        let matchedCell = try #require(listView.nameCellViewForTesting(at: 0))
        let plainCell = try #require(listView.nameCellViewForTesting(at: 1))
        #expect(matchedCell.isSnippetVisibleForTesting)
        #expect(matchedCell.snippetTextForTesting.contains("alphaKeyword"))
        #expect(!plainCell.isSnippetVisibleForTesting)

        listView.setEntries(entries, sortKey: .name, ascending: true, contentSnippets: [:])
        #expect(listView.rowHeightForTesting(at: 0) == plainHeight)
    }

    @Test("FileListView preserves row selection during progressive snippet updates")
    @MainActor
    func fileListViewPreservesSelectionDuringProgressiveSnippetUpdates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstURL = dir.appendingPathComponent("a_first.txt")
        let secondURL = dir.appendingPathComponent("b_second.txt")
        try Data("Contains alphaKeyword in first file".utf8).write(to: firstURL)
        try Data("Contains alphaKeyword in second file".utf8).write(to: secondURL)

        let entries = [
            FileService.makeEntry(for: firstURL),
            FileService.makeEntry(for: secondURL),
        ]
        let firstSnippet = try #require(
            SearchContentSnippetExtractor.extractSnippet(from: firstURL, terms: ["alphaKeyword"])
        )
        let secondSnippet = try #require(
            SearchContentSnippetExtractor.extractSnippet(from: secondURL, terms: ["alphaKeyword"])
        )

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.setEntries(entries, sortKey: .name, ascending: true, contentSnippets: [:])
        listView.layoutSubtreeIfNeeded()
        listView.selectURLs([secondURL])
        #expect(listView.selectedEntries.map(\.url) == [secondURL])

        let baseHeight = listView.rowHeightForTesting(at: 0)
        listView.setEntries(entries, sortKey: .name, ascending: true, contentSnippets: [firstURL: firstSnippet])
        #expect(listView.rowHeightForTesting(at: 0) > baseHeight)
        #expect(listView.rowHeightForTesting(at: 1) == baseHeight)
        #expect(listView.selectedEntries.map(\.url) == [secondURL])

        listView.setEntries(
            entries,
            sortKey: .name,
            ascending: true,
            contentSnippets: [firstURL: firstSnippet, secondURL: secondSnippet]
        )
        #expect(listView.rowHeightForTesting(at: 1) > baseHeight)
        #expect(listView.selectedEntries.map(\.url) == [secondURL])
    }

    @Test("SearchContentSnippetExtractor filters hydrated FileEntry metadata and emits progressive batches")
    @MainActor
    func snippetExtractorHydratedMetadataAndProgressiveBatches() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var entries: [FileEntry] = []
        for idx in 0..<25 {
            let fileURL = dir.appendingPathComponent(String(format: "doc_%02d.txt", idx))
            try Data("Document \(idx) includes launchMilestone details.".utf8).write(to: fileURL)
            entries.append(FileService.makeEntry(for: fileURL))
        }

        let dirEntry = FileEntry(url: dir, isDirectory: true)
        let packageEntry = FileEntry(url: dir.appendingPathComponent("Bundle.app"), isDirectory: false, isPackage: true)
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/report.txt")!, isDirectory: false, isRemote: true)
        let cloudOnlyURL = dir.appendingPathComponent("doc_00.txt")
        let cloudOnlyEntry = FileEntry(url: cloudOnlyURL, isDirectory: false, cloudSyncState: .cloudOnly)

        #expect(!SearchContentSnippetExtractor.isEligibleEntry(dirEntry))
        #expect(!SearchContentSnippetExtractor.isEligibleEntry(packageEntry))
        #expect(!SearchContentSnippetExtractor.isEligibleEntry(remoteEntry))
        #expect(!SearchContentSnippetExtractor.isEligibleEntry(cloudOnlyEntry))

        let mixedEntries = [dirEntry, packageEntry, remoteEntry, cloudOnlyEntry] + entries
        var batchSizes: [Int] = []
        var collected: [URL: SearchContentSnippet] = [:]

        await SearchContentSnippetExtractor.extractSnippetsProgressively(
            for: mixedEntries,
            terms: ["launchMilestone"],
            maxEntries: SearchContentSnippetExtractor.defaultBatchLimit,
            initialBatchSize: 10,
            batchSize: 10,
            maxConcurrency: 4
        ) { batch in
            batchSizes.append(batch.count)
            for (url, snippet) in batch {
                collected[url] = snippet
            }
        }

        #expect(batchSizes == [10, 10, 5])
        #expect(collected.count == 25)
    }

    @Test("SpotlightSearchSession delivers hydrated entries before opening files for snippet extraction")
    @MainActor
    func spotlightSessionDeliversEntriesBeforeSnippetExtraction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var paths: [String] = []
        for idx in 0..<12 {
            let fileURL = dir.appendingPathComponent(String(format: "note_%02d.txt", idx))
            try Data("Note \(idx) mentions immediateDelivery token.".utf8).write(to: fileURL)
            paths.append(fileURL.path)
        }

        let session = SpotlightSearchSession()
        let extractedCount = SnippetTestBox(0)
        session.snippetExtractorForTesting = { entry, terms, cancelCheck in
            extractedCount.withValue { $0 += 1 }
            return SearchContentSnippetExtractor.extractSnippet(for: entry, terms: terms, isCancelled: cancelCheck)
        }

        var deliveredPage: SearchResultPage?
        var extractedBeforeDelivery = -1
        session.deliverHydratedPaths(paths, totalCount: paths.count, reachedLimit: false) { page in
            extractedBeforeDelivery = extractedCount.value
            deliveredPage = page
        }

        for _ in 0..<100 where deliveredPage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let page = try #require(deliveredPage)
        #expect(page.entries.count == 12)
        #expect(page.contentSnippets.isEmpty)
        #expect(extractedBeforeDelivery == 0)

        var backgroundSnippets: [URL: SearchContentSnippet] = [:]
        var finished = false
        session.extractSnippetsInBackground(
            for: page.entries,
            terms: ["immediateDelivery"],
            onBatch: { batch in
                for (url, snippet) in batch {
                    backgroundSnippets[url] = snippet
                }
            },
            onComplete: {
                finished = true
            }
        )

        for _ in 0..<100 where !finished {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(finished)
        #expect(backgroundSnippets.count == 12)
        #expect(extractedCount.value == 12)
    }

    @Test("MainWindowController gates snippet extraction by ViewMode and starts on switch to List view")
    @MainActor
    func mainWindowControllerViewModeGatingAndListSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var entries: [FileEntry] = []
        for idx in 0..<6 {
            let fileURL = dir.appendingPathComponent(String(format: "item_%02d.txt", idx))
            try Data("Item \(idx) contains quarterlyReview details.".utf8).write(to: fileURL)
            entries.append(FileService.makeEntry(for: fileURL))
        }

        let nonListModes: [ViewMode] = [.icons, .gallery, .columns, .spatial]
        for mode in nonListModes {
            let settingsURL = dir.appendingPathComponent("settings-\(mode.rawValue).json")
            let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
            let controller = MainWindowController(state: state)
            let paneID = try #require(state.activePane?.id)
            controller.setViewMode(mode, paneID: paneID)

            let extractedURLs = SnippetTestBox<[URL]>([])
            controller.spotlightSessionForTesting.snippetExtractorForTesting = { entry, terms, cancelCheck in
                extractedURLs.withValue { $0.append(entry.url) }
                return SearchContentSnippetExtractor.extractSnippet(for: entry, terms: terms, isCancelled: cancelCheck)
            }
            controller.spotlightSearchPageHandlerForTesting = { _, onComplete in
                onComplete(SearchResultPage(entries: entries, contentSnippets: [:]))
            }

            controller.performSearch(
                query: "quarterlyReview",
                scope: .spotlight,
                matchContent: true,
                paneID: paneID
            )

            try await Task.sleep(for: .milliseconds(60))
            #expect(extractedURLs.value.isEmpty)
            let paneBeforeSwitch = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }))
            #expect(paneBeforeSwitch.entries.count == 6)
            #expect(paneBeforeSwitch.searchSnippets.isEmpty)

            controller.setViewMode(.list, paneID: paneID)
            for _ in 0..<100 {
                let count = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets.count ?? 0
                if count == 6 { break }
                try await Task.sleep(for: .milliseconds(10))
            }

            let paneAfterSwitch = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }))
            #expect(paneAfterSwitch.searchSnippets.count == 6)
            #expect(extractedURLs.value.count == 6)
        }
    }

    @Test("MainWindowController load-more pagination preserves cached snippets and avoids re-reading")
    @MainActor
    func mainWindowControllerPaginationPreservesAndReusesSnippets() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var page1Entries: [FileEntry] = []
        for idx in 0..<5 {
            let fileURL = dir.appendingPathComponent(String(format: "p1_%02d.txt", idx))
            try Data("Page 1 entry \(idx) has paginationToken here.".utf8).write(to: fileURL)
            page1Entries.append(FileService.makeEntry(for: fileURL))
        }
        var page2ExtraEntries: [FileEntry] = []
        for idx in 5..<9 {
            let fileURL = dir.appendingPathComponent(String(format: "p2_%02d.txt", idx))
            try Data("Page 2 entry \(idx) has paginationToken here.".utf8).write(to: fileURL)
            page2ExtraEntries.append(FileService.makeEntry(for: fileURL))
        }

        let settingsURL = dir.appendingPathComponent("settings-pagination.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        let paneID = try #require(state.activePane?.id)
        controller.setViewMode(.list, paneID: paneID)

        let readCountsByPath = SnippetTestBox<[String: Int]>([:])
        controller.spotlightSessionForTesting.snippetExtractorForTesting = { entry, terms, cancelCheck in
            let path = entry.url.standardizedFileURL.path
            readCountsByPath.withValue { $0[path, default: 0] += 1 }
            return SearchContentSnippetExtractor.extractSnippet(for: entry, terms: terms, isCancelled: cancelCheck)
        }
        controller.spotlightSearchPageHandlerForTesting = { request, onComplete in
            let all = request.limit > 300 ? (page1Entries + page2ExtraEntries) : page1Entries
            onComplete(SearchResultPage(entries: all, contentSnippets: [:]))
        }

        controller.performSearch(query: "paginationToken", scope: .spotlight, matchContent: true, paneID: paneID)
        for _ in 0..<100 {
            let count = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets.count ?? 0
            if count == 5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let snippetsAfterPage1 = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets)
        #expect(snippetsAfterPage1.count == 5)

        controller.performSearch(
            query: "paginationToken",
            scope: .spotlight,
            matchContent: true,
            paneID: paneID,
            limitOverride: 600
        )

        let immediateSnippets = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets)
        #expect(immediateSnippets.count == 5)

        for _ in 0..<100 {
            let count = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets.count ?? 0
            if count == 9 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let snippetsAfterPage2 = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets)
        #expect(snippetsAfterPage2.count == 9)

        let finalCounts = readCountsByPath.value
        for entry in page1Entries {
            let count = finalCounts[entry.url.standardizedFileURL.path] ?? 0
            #expect(count == 1)
        }
        for entry in page2ExtraEntries {
            let count = finalCounts[entry.url.standardizedFileURL.path] ?? 0
            #expect(count == 1)
        }
    }

    @Test("Cancelling or replacing a search stops remaining snippet reads and discards late callbacks")
    @MainActor
    func cancellingOrReplacingSearchStopsExtractionAndDiscardsLateCallbacks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var oldEntries: [FileEntry] = []
        for idx in 0..<25 {
            let fileURL = dir.appendingPathComponent(String(format: "old_%02d.txt", idx))
            try Data("Old file \(idx) has oldKeyword value.".utf8).write(to: fileURL)
            oldEntries.append(FileService.makeEntry(for: fileURL))
        }
        let newURL = dir.appendingPathComponent("new_00.txt")
        try Data("New file contains freshKeyword value.".utf8).write(to: newURL)
        let newEntries = [FileService.makeEntry(for: newURL)]

        let settingsURL = dir.appendingPathComponent("settings-cancel.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        let paneID = try #require(state.activePane?.id)
        controller.setViewMode(.list, paneID: paneID)

        let oldReadCount = SnippetTestBox(0)
        controller.spotlightSessionForTesting.snippetExtractorForTesting = { entry, terms, cancelCheck in
            if entry.name.hasPrefix("old_") {
                oldReadCount.withValue { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.03)
                if cancelCheck?() == true { return nil }
            }
            return SearchContentSnippetExtractor.extractSnippet(for: entry, terms: terms, isCancelled: cancelCheck)
        }
        controller.spotlightSearchPageHandlerForTesting = { request, onComplete in
            let entries = request.queryText == "oldKeyword" ? oldEntries : newEntries
            onComplete(SearchResultPage(entries: entries, contentSnippets: [:]))
        }

        controller.performSearch(query: "oldKeyword", scope: .spotlight, matchContent: true, paneID: paneID)
        try await Task.sleep(for: .milliseconds(25))

        controller.performSearch(query: "freshKeyword", scope: .spotlight, matchContent: true, paneID: paneID)
        for _ in 0..<100 {
            let snippets = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets ?? [:]
            if snippets[newURL] != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(80))

        let finalSnippets = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets)
        #expect(finalSnippets.count == 1)
        #expect(finalSnippets[newURL] != nil)
        let stoppedEarly = oldReadCount.value < oldEntries.count
        #expect(stoppedEarly)

        controller.exitSearch(paneID: paneID)
        let clearedSnippets = try #require(state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.searchSnippets)
        #expect(clearedSnippets.isEmpty)
    }
}

private final class SnippetTestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    var value: Value {
        lock.withLock { storage }
    }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&storage) }
    }
}
