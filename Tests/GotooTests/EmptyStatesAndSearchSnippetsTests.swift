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
}
