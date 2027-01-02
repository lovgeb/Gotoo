import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Inline Archive Browsing Tests")
@MainActor
struct InlineArchiveBrowsingTests {

    @Test("ArchiveLocationURL round-trips archive path, internal path, and parentURL")
    func archiveLocationURLRoundTrip() {
        let archiveFile = URL(fileURLWithPath: "/Users/demo/Downloads/release assets 2026.zip")

        let rootURL = ArchiveLocationURL.make(archiveURL: archiveFile, internalPath: "")
        #expect(ArchiveLocationURL.isArchiveURL(rootURL))
        let parsedRoot = ArchiveLocationURL.parse(rootURL)
        #expect(parsedRoot?.archiveURL.standardizedFileURL.path == archiveFile.standardizedFileURL.path)
        #expect(parsedRoot?.internalPath == "")
        #expect(ArchiveLocationURL.parentURL(for: rootURL)?.standardizedFileURL.path == "/Users/demo/Downloads")

        let nestedURL = ArchiveLocationURL.make(archiveURL: archiveFile, internalPath: "/docs/中文目录/notes/")
        let parsedNested = ArchiveLocationURL.parse(nestedURL)
        #expect(parsedNested?.archiveURL.standardizedFileURL.path == archiveFile.standardizedFileURL.path)
        #expect(parsedNested?.internalPath == "docs/中文目录/notes")

        let parentOfNotes = ArchiveLocationURL.parentURL(for: nestedURL)
        #expect(parentOfNotes != nil)
        #expect(ArchiveLocationURL.parse(parentOfNotes!)?.internalPath == "docs/中文目录")

        let singleLevel = ArchiveLocationURL.make(archiveURL: archiveFile, internalPath: "docs")
        let parentOfDocs = ArchiveLocationURL.parentURL(for: singleLevel)
        #expect(parentOfDocs != nil)
        #expect(ArchiveLocationURL.parse(parentOfDocs!)?.internalPath == "")
    }

    @Test("FileEntry.fromArchiveEntry produces unique virtual IDs and read-only availability")
    func fileEntryFromArchiveEntry() {
        let archiveURL = URL(fileURLWithPath: "/tmp/release-assets.zip")
        let pdfEntry = ArchiveEntry(
            path: "docs/release-notes.pdf",
            isDirectory: false,
            uncompressedSize: 14_336,
            modifiedText: "2026-10-12 09:30"
        )
        let dirEntry = ArchiveEntry(
            path: "docs",
            isDirectory: true,
            uncompressedSize: 0,
            modifiedText: ""
        )

        let mappedPDF = FileEntry.fromArchiveEntry(pdfEntry, in: archiveURL)
        let mappedDir = FileEntry.fromArchiveEntry(dirEntry, in: archiveURL)

        #expect(mappedPDF.isArchiveMember)
        #expect(mappedDir.isArchiveMember)
        #expect(mappedPDF.id != mappedDir.id)
        #expect(mappedPDF.fileExtension == "pdf")
        #expect(mappedPDF.fileSize == 14_336)
        #expect(mappedPDF.availabilityText == "只读归档")
        #expect(mappedDir.isDirectory)
        #expect(!mappedPDF.isDirectory)
    }

    @Test("ArchiveBrowseService supports zip, tar variants, 7z, and rar")
    func supportedArchiveFormats() {
        let supported = [
            "a.zip", "a.tar", "a.tar.gz", "a.tgz", "a.tar.bz2", "a.tbz2", "a.tar.xz", "a.txz", "a.7z", "a.rar", "A.ZIP", "B.7Z", "C.RAR",
        ]
        for name in supported {
            #expect(ArchiveBrowseService.isSupportedArchive(URL(fileURLWithPath: "/tmp/\(name)")))
        }
        let unsupported = ["readme.txt", "installer.dmg", "photo.png", "plain"]
        for name in unsupported {
            #expect(!ArchiveBrowseService.isSupportedArchive(URL(fileURLWithPath: "/tmp/\(name)")))
        }
        #expect(ArchiveBrowseService.is7zArchive(URL(fileURLWithPath: "/tmp/test.7z")))
        #expect(ArchiveBrowseService.isRarArchive(URL(fileURLWithPath: "/tmp/test.rar")))
    }

    @Test("Missing RAR tool returns nil and clear guidance message")
    func missingRarToolGuidance() {
        let tool = ArchiveBrowseService.availableRarTool(searchPaths: [])
        #expect(tool == nil)
        #expect(ArchiveBrowseService.missingRarToolMessage.contains("unar"))
        #expect(ArchiveBrowseService.missingRarToolMessage.contains("7zz"))
    }

    @Test("ArchiveBrowseService rejects Zip-Slip traversal paths")
    func zipSlipSanitization() {
        #expect(ArchiveBrowseService.sanitizeRelativePath("../escape.txt") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("/etc/passwd") == "etc/passwd")
        #expect(ArchiveBrowseService.sanitizeRelativePath("~/secret") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("a\\b") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("bad\0name") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("docs/../../escape.txt") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("docs/release-notes.pdf") == "docs/release-notes.pdf")
    }

    @Test("ArchivePreviewCache materializes member, caches it, enforces LRU cap, and evicts on session exit")
    func archivePreviewCacheLifecycle() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-archive-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let docsDir = srcDir.appendingPathComponent("docs", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let fileA = docsDir.appendingPathComponent("alpha.txt")
        let fileB = docsDir.appendingPathComponent("beta.txt")
        try Data(repeating: 0x41, count: 600 * 1024).write(to: fileA)
        try Data(repeating: 0x42, count: 600 * 1024).write(to: fileB)

        let zipURL = tempRoot.appendingPathComponent("sample.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "docs"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let cache = ArchivePreviewCache(rootDirectory: cacheDir, maxCacheBytes: 1024 * 1024)
        let sessionID = UUID()

        let firstResult = await cache.materializeAsync(entryPath: "docs/alpha.txt", in: zipURL, sessionID: sessionID)
        guard case .success(let alphaCached) = firstResult else {
            Issue.record("Expected alpha.txt materialization to succeed")
            return
        }
        #expect(fm.fileExists(atPath: alphaCached.path))
        #expect(cache.cachedFileURL(entryPath: "docs/alpha.txt", in: zipURL) == alphaCached)

        // Materializing beta.txt (600 KiB + 600 KiB > 1 MiB cap) must evict alpha.txt via LRU.
        let secondResult = await cache.materializeAsync(entryPath: "docs/beta.txt", in: zipURL, sessionID: sessionID)
        guard case .success(let betaCached) = secondResult else {
            Issue.record("Expected beta.txt materialization to succeed")
            return
        }
        #expect(fm.fileExists(atPath: betaCached.path))
        cache.waitForPendingCleanups()
        #expect(cache.cachedFileURL(entryPath: "docs/alpha.txt", in: zipURL) == nil)
        #expect(!fm.fileExists(atPath: alphaCached.path))

        cache.evictSession(sessionID)
        cache.waitForPendingCleanups()
        #expect(cache.cachedFileURL(entryPath: "docs/beta.txt", in: zipURL) == nil)
        #expect(!fm.fileExists(atPath: betaCached.path))
    }

    @Test("PathBarView renders archive breadcrumb segments and read-only badge")
    func pathBarArchiveBreadcrumbs() {
        let bar = PathBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        let archiveURL = URL(fileURLWithPath: "/Users/demo/Downloads/release-assets.zip")
        let virtualURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "docs")

        bar.setURL(virtualURL)
        bar.layoutSubtreeIfNeeded()

        #expect(bar.isShowingWritableArchiveBadge)
        #expect(!bar.isShowingReadOnlyArchiveBadge)
        #expect(bar.visibleSegmentTitles.contains("release-assets.zip"))
        #expect(bar.visibleSegmentTitles.contains("docs"))

        bar.setURL(URL(fileURLWithPath: "/Users/demo/Downloads"))
        bar.layoutSubtreeIfNeeded()
        #expect(!bar.isShowingWritableArchiveBadge)
        #expect(!bar.isShowingReadOnlyArchiveBadge)
    }

    @Test("FileContextMenu enables Delete Immediately for writable ZIP and disables mutations for read-only archives")
    func archiveContextMenuSafety() {
        let helper = FileContextMenu()
        let archiveURL = URL(fileURLWithPath: "/tmp/release-assets.zip")
        let member = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "docs/release-notes.pdf", isDirectory: false, uncompressedSize: 1024, modifiedText: ""),
            in: archiveURL
        )
        let dirURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "docs")

        let selMenu = helper.buildMenu(
            for: [member],
            directory: dirURL,
            hasClipboard: true,
            hasOtherPane: true,
            isArchiveDirectory: true
        )
        let titles = selMenu.items.map { $0.title }
        #expect(titles.contains(GotooL10n.text("contextMenu.open", defaultValue: "Open")))
        #expect(titles.contains(GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look")))
        #expect(titles.contains(GotooL10n.text("contextMenu.archiveExtractSelectedHere", defaultValue: "Extract Selected Here")))
        #expect(titles.contains(GotooL10n.text("contextMenu.archiveExtractToOtherPane", defaultValue: "Extract to Other Pane")))
        #expect(titles.contains(GotooL10n.text("contextMenu.archiveExtractToFolder", defaultValue: "Extract to Folder…")))
        #expect(selMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.rename", defaultValue: "Rename") })?.isEnabled == true)
        #expect(selMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash") })?.isEnabled == false)
        #expect(
            selMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…") })?.isEnabled == true
        )

        let tarArchiveURL = URL(fileURLWithPath: "/tmp/release-assets.tar.gz")
        let tarMember = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "docs/release-notes.pdf", isDirectory: false, uncompressedSize: 1024, modifiedText: ""),
            in: tarArchiveURL
        )
        let tarDirURL = ArchiveLocationURL.make(archiveURL: tarArchiveURL, internalPath: "docs")
        let tarSelMenu = helper.buildMenu(
            for: [tarMember],
            directory: tarDirURL,
            hasClipboard: true,
            hasOtherPane: true,
            isArchiveDirectory: true
        )
        #expect(tarSelMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.rename", defaultValue: "Rename") })?.isEnabled == false)
        #expect(
            tarSelMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…") })?.isEnabled
                == false
        )

        let bgMenu = helper.buildMenu(
            for: [],
            directory: dirURL,
            hasClipboard: true,
            hasOtherPane: true,
            isArchiveDirectory: true
        )
        #expect(bgMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.newFolder", defaultValue: "New Folder") })?.isEnabled == true)
        let tarBgMenu = helper.buildMenu(
            for: [],
            directory: tarDirURL,
            hasClipboard: true,
            hasOtherPane: true,
            isArchiveDirectory: true
        )
        #expect(tarBgMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.newFolder", defaultValue: "New Folder") })?.isEnabled == false)
        #expect(bgMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.paste", defaultValue: "Paste") })?.isEnabled == false)
        #expect(
            bgMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.archiveExtractAllHere", defaultValue: "Extract All Here") })?.isEnabled == true)

        let localArchive = FileEntry(url: archiveURL, name: "release-assets.zip", isDirectory: false, fileSize: 4096)
        let localMenu = helper.buildMenu(
            for: [localArchive],
            directory: archiveURL.deletingLastPathComponent(),
            hasClipboard: false,
            hasOtherPane: false
        )
        let archiveSub = localMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.archive", defaultValue: "Archive & Compress") })?.submenu
        #expect(
            archiveSub?.items.contains(where: {
                $0.title == GotooL10n.text("contextMenu.openArchiveWithSystem", defaultValue: "Open with System Archive Utility") && $0.isEnabled
            }) == true)
    }

    @Test("FileDragDrop accepts drops into writable ZIP, rejects read-only archives, and vends NSFilePromiseProvider")
    func archiveDragAndDropContracts() {
        let zipArchiveURL = URL(fileURLWithPath: "/tmp/release-assets.zip")
        let zipArchiveDir = ArchiveLocationURL.make(archiveURL: zipArchiveURL, internalPath: "docs")
        let localFile = URL(fileURLWithPath: "/tmp/other.txt")

        let zipOp = FileDragDrop.resolveDropOperation(urls: [localFile], destination: zipArchiveDir, forceCopy: false)
        #expect(zipOp == .copy)

        let selfDropOp = FileDragDrop.resolveDropOperation(urls: [zipArchiveURL], destination: zipArchiveDir, forceCopy: true)
        #expect(selfDropOp.isEmpty)

        for readOnlyName in ["release-assets.tar.gz", "release-assets.rar"] {
            let roURL = URL(fileURLWithPath: "/tmp/\(readOnlyName)")
            let roDir = ArchiveLocationURL.make(archiveURL: roURL, internalPath: "docs")
            let roOp = FileDragDrop.resolveDropOperation(urls: [localFile], destination: roDir, forceCopy: true)
            #expect(roOp.isEmpty)
        }

        let sevenZURL = URL(fileURLWithPath: "/tmp/release-assets.7z")
        let sevenZDir = ArchiveLocationURL.make(archiveURL: sevenZURL, internalPath: "docs")
        let sevenZOp = FileDragDrop.resolveDropOperation(urls: [localFile], destination: sevenZDir, forceCopy: true)
        if ArchiveBrowseService.availableSevenZZTool() != nil {
            #expect(sevenZOp == .copy)
        } else {
            #expect(sevenZOp.isEmpty)
        }

        let member = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "docs/release-notes.pdf", isDirectory: false, uncompressedSize: 2048, modifiedText: ""),
            in: zipArchiveURL
        )
        let writer = FileDragDrop.pasteboardWriter(for: member)
        #expect(writer is NSFilePromiseProvider)
    }

    @Test("UserSettings.openArchivesInline defaults to true and decodes missing key as true")
    func userSettingsOpenArchivesInlineDefault() throws {
        let defaultSettings = UserSettings()
        #expect(defaultSettings.openArchivesInline == true)

        let minimalJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: minimalJSON)
        #expect(decoded.openArchivesInline == true)
    }

    @Test("SearchService.searchArchiveEntries supports structured queries, path matching, subtree scoping, and hidden-file filtering")
    func searchArchiveEntriesStructuredSubtreeAndHiddenFiles() {
        let archiveURL = URL(fileURLWithPath: "/tmp/release-bundle.zip")
        let entries: [ArchiveEntry] = [
            ArchiveEntry(path: "docs", isDirectory: true, uncompressedSize: 0, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "docs/release-notes.pdf", isDirectory: false, uncompressedSize: 24_576, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "docs/guide/setup.md", isDirectory: false, uncompressedSize: 2_048, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "docs/.secret.pdf", isDirectory: false, uncompressedSize: 32_768, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "archive/old-notes.pdf", isDirectory: false, uncompressedSize: 40_960, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: ".hidden/nested.pdf", isDirectory: false, uncompressedSize: 16_384, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: ".DS_Store", isDirectory: false, uncompressedSize: 4_096, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "assets/logo.png", isDirectory: false, uncompressedSize: 8_192, modifiedText: "2026-10-12 09:30"),
        ]

        let structuredHits = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            query: SearchQuery(rawQuery: "ext:pdf size:>20KB -archive"),
            showHidden: false
        )
        #expect(structuredHits.map(\.name) == ["release-notes.pdf"])

        let pathHits = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            query: SearchQuery(rawQuery: "docs/guide"),
            showHidden: false
        )
        #expect(pathHits.map(\.name) == ["setup.md"])

        let scopedVisible = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            internalPath: "docs",
            query: SearchQuery(rawQuery: "ext:pdf"),
            showHidden: false
        )
        #expect(scopedVisible.map(\.name) == ["release-notes.pdf"])

        let scopedWithHidden = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            internalPath: "docs",
            query: SearchQuery(rawQuery: "ext:pdf"),
            showHidden: true
        )
        #expect(Set(scopedWithHidden.map(\.name)) == Set(["release-notes.pdf", ".secret.pdf"]))

        let rootWithHidden = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            query: SearchQuery(rawQuery: "ext:pdf"),
            showHidden: true
        )
        #expect(Set(rootWithHidden.map(\.name)) == Set(["release-notes.pdf", ".secret.pdf", "old-notes.pdf", "nested.pdf"]))

        let cancelledHits = SearchService.searchArchiveEntries(
            entries,
            in: archiveURL,
            query: SearchQuery(rawQuery: "ext:pdf"),
            showHidden: true,
            isCancelled: { true }
        )
        #expect(cancelledHits.isEmpty)
    }

    @Test("Command Palette browseArchive routes inline when openArchivesInline is enabled and falls back to inspector when disabled")
    func commandPaletteBrowseArchiveRouting() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-palette-archive-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: srcDir.appendingPathComponent("readme.txt"))

        let zipURL = tempRoot.appendingPathComponent("palette-sample.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "readme.txt"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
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
            controller.currentArchiveInspectorWindow?.close()
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        let zipEntry = FileEntry(url: zipURL, name: zipURL.lastPathComponent, isDirectory: false, fileSize: 512)
        isolatedState.updatePane(id: paneID) { p in
            p.currentURL = tempRoot
            p.entries = [zipEntry]
            p.selection = [zipURL]
            p.resolvedSelectedEntries = [zipEntry]
        }

        let browseCmd = CommandPaletteView.Command(
            title: "浏览选中压缩包内容…",
            subtitle: "在当前窗格内联只读浏览归档目录",
            icon: "archivebox",
            shortcut: "",
            payload: .action("browseArchive")
        )
        controller.executePaletteCommand(browseCmd)

        #expect(isolatedState.activePane?.activeArchiveURL?.standardizedFileURL.path == zipURL.standardizedFileURL.path)
        #expect(ArchiveLocationURL.isArchiveURL(isolatedState.activePane?.currentURL ?? tempRoot))
        #expect(controller.currentArchiveInspectorWindow == nil)

        isolatedState.updateSettings { $0.openArchivesInline = false }
        isolatedState.updatePane(id: paneID) { p in
            p.currentURL = tempRoot
            p.activeArchiveURL = nil
            p.archiveInternalPath = ""
            p.archiveAllEntries = []
            p.entries = [zipEntry]
            p.selection = [zipURL]
            p.resolvedSelectedEntries = [zipEntry]
        }

        controller.executePaletteCommand(browseCmd)

        #expect(controller.currentArchiveInspectorWindow != nil)
        #expect(isolatedState.activePane?.activeArchiveURL == nil)
    }

    @Test("Inline archive toolbar search supports structured queries, fallback status notices, async loading, and cached search-clear restoration")
    func inlineArchiveSearchAndCachedClear() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-archive-search-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let docsDir = srcDir.appendingPathComponent("docs", isDirectory: true)
        let assetsDir = srcDir.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4_096).write(to: docsDir.appendingPathComponent("release-notes.pdf"))
        try Data("hello".utf8).write(to: docsDir.appendingPathComponent("readme.txt"))
        try Data(repeating: 0x42, count: 4_096).write(to: docsDir.appendingPathComponent(".secret.pdf"))
        try Data(repeating: 0x43, count: 2_048).write(to: assetsDir.appendingPathComponent("logo.png"))

        let zipURL = tempRoot.appendingPathComponent("search-sample.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "docs", "assets"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
        initialSettings.showHiddenFiles = false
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

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        controller.navigatePane(paneID, to: ArchiveLocationURL.make(archiveURL: zipURL, internalPath: ""), recordHistory: false)
        for _ in 0..<150 {
            if !(isolatedState.activePane?.archiveAllEntries.isEmpty ?? true) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!(isolatedState.activePane?.archiveAllEntries.isEmpty ?? true))
        let reloadCountAfterInitialLoad = controller.archiveListReloadCountForTesting

        // Navigate into nested "docs" folder from cache without spawning another reload.
        controller.navigatePane(paneID, to: ArchiveLocationURL.make(archiveURL: zipURL, internalPath: "docs"), recordHistory: true)
        #expect(isolatedState.activePane?.archiveInternalPath == "docs")
        #expect(controller.archiveListReloadCountForTesting == reloadCountAfterInitialLoad)

        // Structured search scoped to "docs" with showHiddenFiles == false excludes ".secret.pdf" and "assets/logo.png".
        let expectedPdfStatus = String(
            format: GotooL10n.text("archive.search.status.resultsFormat", defaultValue: "Archive search \"%@\" matched %lld items"),
            "ext:pdf",
            Int64(1)
        )
        controller.performSearch(query: "ext:pdf", scope: .currentFolder, paneID: paneID)
        for _ in 0..<150 {
            if isolatedState.statusMessage == expectedPdfStatus {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(isolatedState.activePane?.entries.map(\.name) == ["release-notes.pdf"])
        #expect(isolatedState.statusMessage == expectedPdfStatus)

        // Semantic + content search falls back to metadata/path search with an informative status notice.
        let expectedFallbackNotice = GotooL10n.text(
            "archive.search.fallback.semanticAndContent",
            defaultValue: "Semantic and full-text content search are not supported inside archives yet; matched by path and metadata"
        )
        let expectedReleaseStatus = String(
            format: GotooL10n.text(
                "archive.search.status.resultsWithNoticeFormat",
                defaultValue: "Archive search \"%@\" matched %lld items (%@)"
            ),
            "release",
            Int64(1),
            expectedFallbackNotice
        )
        controller.performSearch(query: "release", scope: .semantic, matchContent: true, paneID: paneID)
        for _ in 0..<150 {
            if isolatedState.statusMessage == expectedReleaseStatus {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(isolatedState.activePane?.entries.map(\.name) == ["release-notes.pdf"])
        #expect(isolatedState.statusMessage.contains(expectedFallbackNotice))

        // Clearing search restores the cached "docs" directory without spawning a redundant archive reload.
        controller.exitSearch(paneID: paneID)
        #expect(isolatedState.activePane?.isSearching == false)
        #expect(isolatedState.activePane?.archiveInternalPath == "docs")
        let restoredNames = Set(isolatedState.activePane?.entries.map(\.name) ?? [])
        #expect(restoredNames.contains("readme.txt"))
        #expect(controller.archiveListReloadCountForTesting == reloadCountAfterInitialLoad)

        // Searching when archiveAllEntries is empty asynchronously loads entries before filtering.
        isolatedState.updatePane(id: paneID) { p in
            p.archiveInternalPath = ""
            p.currentURL = ArchiveLocationURL.make(archiveURL: zipURL, internalPath: "")
            p.archiveAllEntries = []
            p.entries = []
        }
        let expectedLogoStatus = String(
            format: GotooL10n.text("archive.search.status.resultsFormat", defaultValue: "Archive search \"%@\" matched %lld items"),
            "logo",
            Int64(1)
        )
        controller.performSearch(query: "logo", scope: .currentFolder, paneID: paneID)
        for _ in 0..<150 {
            if isolatedState.statusMessage == expectedLogoStatus {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(isolatedState.activePane?.entries.map(\.name) == ["logo.png"])
        #expect(!(isolatedState.activePane?.archiveAllEntries.isEmpty ?? true))
    }

    @Test("ArchiveBrowseService rejects leading-dash 7z member paths across extraction and preview")
    func rejectsLeadingDashSevenZMemberPaths() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-7z-dash-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sevenZURL = tempRoot.appendingPathComponent("untrusted.7z")
        let upperSevenZURL = tempRoot.appendingPathComponent("UNTRUSTED.7Z")
        let expectedMessage = "不支持以 '-' 开头的 7Z 条目路径"

        let extractCases: [(URL, [String], String?)] = [
            (sevenZURL, ["-o/tmp/pwn"], "secret"),
            (sevenZURL, ["./-o/tmp/pwn"], "secret"),
            (upperSevenZURL, ["docs/readme.txt", "-f"], "secret"),
            (sevenZURL, ["-flag.txt"], nil),
        ]

        for (index, testCase) in extractCases.enumerated() {
            let (archiveURL, paths, password) = testCase
            let syncDest = tempRoot.appendingPathComponent("sync-\(index)", isDirectory: true)
            switch ArchiveBrowseService.extractSelected(paths, from: archiveURL, to: syncDest, password: password) {
            case .success:
                Issue.record("Expected extractSelected to reject leading '-' 7z paths: \(paths)")
            case .failure(let error):
                #expect(error.message == expectedMessage)
            }
            #expect(!fm.fileExists(atPath: syncDest.path))

            let asyncDest = tempRoot.appendingPathComponent("async-\(index)", isDirectory: true)
            switch await ArchiveBrowseService.extractSelectedAsync(paths, from: archiveURL, to: asyncDest, password: password) {
            case .success:
                Issue.record("Expected extractSelectedAsync to reject leading '-' 7z paths: \(paths)")
            case .failure(let error):
                #expect(error.message == expectedMessage)
            }
            #expect(!fm.fileExists(atPath: asyncDest.path))
        }

        let singlePathCases: [(URL, String, String?)] = [
            (sevenZURL, "-o/tmp/pwn", "secret"),
            (sevenZURL, "./-o/tmp/pwn", "secret"),
            (upperSevenZURL, "-f", "secret"),
            (sevenZURL, "-flag.txt", nil),
        ]

        for (index, testCase) in singlePathCases.enumerated() {
            let (archiveURL, path, password) = testCase
            let exactDest = tempRoot.appendingPathComponent("member-\(index)/output.txt")
            switch ArchiveBrowseService.extractMember(path, from: archiveURL, toExactURL: exactDest, password: password) {
            case .success:
                Issue.record("Expected extractMember to reject leading '-' 7z path: \(path)")
            case .failure(let error):
                #expect(error.message == expectedMessage)
            }
            #expect(!fm.fileExists(atPath: exactDest.path))

            switch ArchiveBrowseService.previewDataResult(for: path, in: archiveURL, password: password) {
            case .success:
                Issue.record("Expected previewDataResult to reject leading '-' 7z path: \(path)")
            case .failure(let error):
                #expect(error.message == expectedMessage)
            }

            switch await ArchiveBrowseService.previewDataResultAsync(for: path, in: archiveURL, password: password) {
            case .success:
                Issue.record("Expected previewDataResultAsync to reject leading '-' 7z path: \(path)")
            case .failure(let error):
                #expect(error.message == expectedMessage)
            }
        }
    }

    @Test("ArchiveBrowseService extracts and previews normal 7z paths including nested leading-dash filenames")
    func normalSevenZPathsExtractAndPreviewCleanly() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-7z-normal-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let docsDir = srcDir.appendingPathComponent("docs", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try Data("hello-7z".utf8).write(to: docsDir.appendingPathComponent("readme.txt"))
        try Data("nested-dash-ok".utf8).write(to: docsDir.appendingPathComponent("-note.txt"))

        let sevenZURL = tempRoot.appendingPathComponent("sample.7z")
        let tarProc = Process()
        tarProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tarProc.currentDirectoryURL = srcDir
        tarProc.arguments = ["--format", "7zip", "-cf", sevenZURL.path, "docs"]
        try tarProc.run()
        tarProc.waitUntilExit()
        #expect(tarProc.terminationStatus == 0)

        let syncPreview = try ArchiveBrowseService.previewDataResult(for: "docs/readme.txt", in: sevenZURL).get()
        #expect(syncPreview == Data("hello-7z".utf8))

        let asyncPreview = try await ArchiveBrowseService.previewDataResultAsync(for: "docs/-note.txt", in: sevenZURL).get()
        #expect(asyncPreview == Data("nested-dash-ok".utf8))

        let syncDest = tempRoot.appendingPathComponent("extract-sync", isDirectory: true)
        let syncCount = try ArchiveBrowseService.extractSelected(["docs/readme.txt"], from: sevenZURL, to: syncDest).get()
        #expect(syncCount == 1)
        #expect(try String(contentsOf: syncDest.appendingPathComponent("docs/readme.txt"), encoding: .utf8) == "hello-7z")

        let asyncDest = tempRoot.appendingPathComponent("extract-async", isDirectory: true)
        let asyncCount = try await ArchiveBrowseService.extractSelectedAsync(["docs/-note.txt"], from: sevenZURL, to: asyncDest).get()
        #expect(asyncCount == 1)
        #expect(try String(contentsOf: asyncDest.appendingPathComponent("docs/-note.txt"), encoding: .utf8) == "nested-dash-ok")

        let exactDest = tempRoot.appendingPathComponent("member-exact/readme.txt")
        let extractedURL = try ArchiveBrowseService.extractMember("docs/readme.txt", from: sevenZURL, toExactURL: exactDest).get()
        #expect(extractedURL == exactDest)
        #expect(try String(contentsOf: exactDest, encoding: .utf8) == "hello-7z")
    }

    @Test("SearchService.searchArchiveEntriesInternal matches full-hydration baseline across all SearchQuery terms and hydrates only matches")
    func searchArchiveEntriesPreFilteringEquivalenceAndDiagnostics() throws {
        let archiveURL = URL(fileURLWithPath: "/tmp/equivalence-bundle.zip")
        let stdArchive = archiveURL.standardizedFileURL
        let now = try #require(ArchiveBrowseService.parseModifiedDate("2026-10-12 12:00:00"))

        let entries: [ArchiveEntry] = [
            ArchiveEntry(path: "docs", isDirectory: true, uncompressedSize: 0, modifiedText: "2026-10-12 09:30:00"),
            ArchiveEntry(path: "docs/release-notes.pdf", isDirectory: false, uncompressedSize: 24_576, modifiedText: "2026-10-12 09:30:15"),
            ArchiveEntry(path: "docs/guide/setup.md", isDirectory: false, uncompressedSize: 2_048, modifiedText: "2025-01-15 08:00"),
            ArchiveEntry(path: "docs/.secret.pdf", isDirectory: false, uncompressedSize: 32_768, modifiedText: "2026-10-12 09:30"),
            ArchiveEntry(path: "src/AppCore.swift", isDirectory: false, uncompressedSize: 12_000, modifiedText: "2026-10-11 18:45"),
            ArchiveEntry(path: "assets/photo_01.png", isDirectory: false, uncompressedSize: 2_097_152, modifiedText: "Oct 10 2026"),
            ArchiveEntry(path: "media/demo.mp4", isDirectory: false, uncompressedSize: 5_242_880, modifiedText: "2024-05-01 12:00"),
            ArchiveEntry(path: "media/theme.mp3", isDirectory: false, uncompressedSize: 1_048_576, modifiedText: "2026-10-08 10:00"),
            ArchiveEntry(path: "dist/bundle.tar.gz", isDirectory: false, uncompressedSize: 512_000, modifiedText: "2025-06-01 00:00"),
            ArchiveEntry(
                path: "links/latest",
                isDirectory: false,
                uncompressedSize: 24,
                modifiedText: "2026-10-12 09:30",
                linkKind: .symlink,
                linkTarget: "../docs/release-notes.pdf"
            ),
            ArchiveEntry(path: "LICENSE", isDirectory: false, uncompressedSize: 1_024, modifiedText: "—"),
            ArchiveEntry(path: ".hidden/nested.pdf", isDirectory: false, uncompressedSize: 16_384, modifiedText: "2026-10-12 09:30"),
        ]

        func referenceFullHydrationArchiveSearch(
            internalPath: String = "",
            query: SearchQuery,
            showHidden: Bool,
            limit: Int = 400
        ) -> [FileEntry] {
            let subdirPrefix = internalPath.isEmpty ? "" : "\(internalPath)/"
            var out: [FileEntry] = []
            for entry in entries {
                guard !entry.path.isEmpty else { continue }
                let relativePath: String
                if subdirPrefix.isEmpty {
                    relativePath = entry.path
                } else {
                    guard entry.path.hasPrefix(subdirPrefix) else { continue }
                    relativePath = String(entry.path.dropFirst(subdirPrefix.count))
                    guard !relativePath.isEmpty else { continue }
                }
                if !showHidden, relativePath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                    continue
                }
                let hydrated = FileEntry.fromArchiveEntry(entry, in: stdArchive)
                if query.matches(hydrated, supplementaryText: entry.path, now: now) {
                    out.append(hydrated)
                    if out.count >= limit { break }
                }
            }
            return out
        }

        let queries = [
            "ext:pdf",
            "-ext:pdf",
            "kind:folder",
            "kind:image",
            "kind:video",
            "kind:audio",
            "kind:document",
            "kind:code",
            "kind:archive",
            "-kind:folder",
            "size:>1MB",
            "size:<100B",
            "-size:>1MB",
            "modified:today",
            "modified:7d",
            "-modified:7d",
            "tag:工作",
            "-tag:工作",
            "/photo_\\d+/",
            "-/photo_\\d+/",
            "docs/guide",
            "替身",
            "文件夹",
            "归档文稿",
            "PDF 文件",
            "ext:pdf size:>20KB -secret",
            "ext:swift OR kind:image",
            "",
        ]

        for internalPath in ["", "docs"] {
            for showHidden in [false, true] {
                for raw in queries {
                    let query = SearchQuery(rawQuery: raw)
                    let baseline = referenceFullHydrationArchiveSearch(
                        internalPath: internalPath,
                        query: query,
                        showHidden: showHidden
                    )
                    let optimized = SearchService.searchArchiveEntriesInternal(
                        entries,
                        in: archiveURL,
                        internalPath: internalPath,
                        query: query,
                        showHidden: showHidden,
                        now: now
                    )
                    #expect(optimized.entries == baseline)
                    #expect(optimized.diagnostics.hydratedEntryCount == optimized.entries.count)
                    #expect(optimized.diagnostics.visitedItemCount >= optimized.diagnostics.hydratedEntryCount)
                }
            }
        }

        // Verify specific localizedKind symlink hit and limit cap.
        let symlinkSearch = SearchService.searchArchiveEntriesInternal(
            entries,
            in: archiveURL,
            query: SearchQuery(rawQuery: "替身"),
            showHidden: false,
            now: now
        )
        #expect(symlinkSearch.entries.map(\.name) == ["latest"])
        #expect(symlinkSearch.diagnostics.hydratedEntryCount == 1)

        let limitQuery = SearchQuery(rawQuery: "-kind:folder")
        let limitedBaseline = referenceFullHydrationArchiveSearch(query: limitQuery, showHidden: false, limit: 2)
        let limitedOptimized = SearchService.searchArchiveEntriesInternal(
            entries,
            in: archiveURL,
            query: limitQuery,
            showHidden: false,
            limit: 2,
            now: now
        )
        #expect(limitedOptimized.entries == limitedBaseline)
        #expect(limitedOptimized.entries.count == 2)
        #expect(limitedOptimized.diagnostics.hydratedEntryCount == 2)
    }

    @Test("ArchiveBrowseService.parseModifiedDate parses all four formats, handles year rollover, and rejects invalid inputs")
    func parseModifiedDateFormatsAndRollover() throws {
        func freshDate(_ raw: String, format: String) throws -> Date {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            df.dateFormat = format
            return try #require(df.date(from: raw))
        }

        let withSeconds = "2026-10-12 09:30:45"
        let withMinutes = "2026-10-12 09:30"
        let monthDayYear = "Oct 12 2026"

        #expect(ArchiveBrowseService.parseModifiedDate(withSeconds) == (try freshDate(withSeconds, format: "yyyy-MM-dd HH:mm:ss")))
        #expect(ArchiveBrowseService.parseModifiedDate("  \(withSeconds)\n") == (try freshDate(withSeconds, format: "yyyy-MM-dd HH:mm:ss")))
        #expect(ArchiveBrowseService.parseModifiedDate(withMinutes) == (try freshDate(withMinutes, format: "yyyy-MM-dd HH:mm")))
        #expect(ArchiveBrowseService.parseModifiedDate(monthDayYear) == (try freshDate(monthDayYear, format: "MMM d yyyy")))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current

        let octNow = try freshDate("2026-10-12 12:00:00", format: "yyyy-MM-dd HH:mm:ss")
        let sameYear = try #require(ArchiveBrowseService.parseModifiedDate("Oct 10 14:25", now: octNow))
        let sameYearComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: sameYear)
        #expect(sameYearComps.year == 2026)
        #expect(sameYearComps.month == 10)
        #expect(sameYearComps.day == 10)
        #expect(sameYearComps.hour == 14)
        #expect(sameYearComps.minute == 25)

        let janNow = try freshDate("2026-01-15 12:00:00", format: "yyyy-MM-dd HH:mm:ss")
        let rolledBack = try #require(ArchiveBrowseService.parseModifiedDate("Dec 25 08:15", now: janNow))
        let rolledBackComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: rolledBack)
        #expect(rolledBackComps.year == 2025)
        #expect(rolledBackComps.month == 12)
        #expect(rolledBackComps.day == 25)
        #expect(rolledBackComps.hour == 8)
        #expect(rolledBackComps.minute == 15)

        let nearFuture = try #require(ArchiveBrowseService.parseModifiedDate("Feb 1 08:15", now: janNow))
        let nearFutureComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: nearFuture)
        #expect(nearFutureComps.year == 2026)
        #expect(nearFutureComps.month == 2)
        #expect(nearFutureComps.day == 1)

        #expect(ArchiveBrowseService.parseModifiedDate("") == nil)
        #expect(ArchiveBrowseService.parseModifiedDate("   \t\n ") == nil)
        #expect(ArchiveBrowseService.parseModifiedDate("—") == nil)
        #expect(ArchiveBrowseService.parseModifiedDate("not-a-date") == nil)
    }

    @Test("ArchiveBrowseService.parseModifiedDate is thread-safe under concurrent calls")
    nonisolated func parseModifiedDateConcurrentSafety() async throws {
        func freshDate(_ raw: String, format: String) throws -> Date {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            df.dateFormat = format
            return try #require(df.date(from: raw))
        }

        let secStr = "2026-10-12 09:30:45"
        let minStr = "2026-10-12 09:30"
        let mdyStr = "Oct 12 2026"
        let mdtStr = "Oct 10 14:25"
        let fixedNow = try freshDate("2026-10-12 12:00:00", format: "yyyy-MM-dd HH:mm:ss")

        let expectedSec = try freshDate(secStr, format: "yyyy-MM-dd HH:mm:ss")
        let expectedMin = try freshDate(minStr, format: "yyyy-MM-dd HH:mm")
        let expectedMdy = try freshDate(mdyStr, format: "MMM d yyyy")
        let expectedMdt = try #require(ArchiveBrowseService.parseModifiedDate(mdtStr, now: fixedNow))

        let allMatched = await withTaskGroup(of: Bool.self) { group in
            for taskIdx in 0..<32 {
                group.addTask {
                    for step in 0..<25 {
                        switch (taskIdx + step) % 5 {
                        case 0:
                            if ArchiveBrowseService.parseModifiedDate(secStr) != expectedSec { return false }
                        case 1:
                            if ArchiveBrowseService.parseModifiedDate(minStr) != expectedMin { return false }
                        case 2:
                            if ArchiveBrowseService.parseModifiedDate(mdyStr) != expectedMdy { return false }
                        case 3:
                            if ArchiveBrowseService.parseModifiedDate(mdtStr, now: fixedNow) != expectedMdt { return false }
                        default:
                            if ArchiveBrowseService.parseModifiedDate("invalid") != nil { return false }
                        }
                    }
                    return true
                }
            }
            var result = true
            for await ok in group {
                result = result && ok
            }
            return result
        }
        #expect(allMatched)

        DispatchQueue.concurrentPerform(iterations: 64) { index in
            switch index % 4 {
            case 0:
                #expect(ArchiveBrowseService.parseModifiedDate(secStr) == expectedSec)
            case 1:
                #expect(ArchiveBrowseService.parseModifiedDate(minStr) == expectedMin)
            case 2:
                #expect(ArchiveBrowseService.parseModifiedDate(mdyStr) == expectedMdy)
            default:
                #expect(ArchiveBrowseService.parseModifiedDate(mdtStr, now: fixedNow) == expectedMdt)
            }
        }
    }

    @Test("SearchService.searchArchiveEntriesInternal benchmark on 10,000-entry archive hydrates only matching entries")
    func searchArchiveEntriesBenchmark10000Entries() throws {
        let archiveURL = URL(fileURLWithPath: "/tmp/benchmark-10k.zip")
        let stdArchive = archiveURL.standardizedFileURL
        let now = try #require(ArchiveBrowseService.parseModifiedDate("2026-10-12 12:00:00"))

        var entries: [ArchiveEntry] = []
        entries.reserveCapacity(10_000)
        var targetCount = 0
        for i in 0..<10_000 {
            if i.isMultiple(of: 500) {
                entries.append(
                    ArchiveEntry(
                        path: "src/module_\(i % 20)/target_match_\(targetCount).swift",
                        isDirectory: false,
                        uncompressedSize: 32_768,
                        modifiedText: "2026-10-12 09:30:00"
                    )
                )
                targetCount += 1
            } else {
                entries.append(
                    ArchiveEntry(
                        path: "assets/bucket_\(i % 100)/noise_\(i).dat",
                        isDirectory: false,
                        uncompressedSize: 128,
                        modifiedText: "Oct 12 2024"
                    )
                )
            }
        }

        #expect(entries.count == 10_000)
        #expect(targetCount == 20)

        func fullHydrationBaseline(query: SearchQuery) -> [FileEntry] {
            var out: [FileEntry] = []
            for entry in entries {
                let hydrated = FileEntry.fromArchiveEntry(entry, in: stdArchive)
                if query.matches(hydrated, supplementaryText: entry.path, now: now) {
                    out.append(hydrated)
                }
            }
            return out
        }

        for raw in ["ext:swift", "size:>10KB", "target_match", "modified:7d"] {
            let query = SearchQuery(rawQuery: raw)

            let t0 = CFAbsoluteTimeGetCurrent()
            let baseline = fullHydrationBaseline(query: query)
            let baselineElapsed = CFAbsoluteTimeGetCurrent() - t0

            let t1 = CFAbsoluteTimeGetCurrent()
            let optimized = SearchService.searchArchiveEntriesInternal(
                entries,
                in: archiveURL,
                query: query,
                showHidden: false,
                now: now
            )
            let optimizedElapsed = CFAbsoluteTimeGetCurrent() - t1

            #expect(optimized.entries == baseline)
            #expect(optimized.entries.count == 20)
            #expect(optimized.diagnostics.visitedItemCount == 10_000)
            #expect(optimized.diagnostics.hydratedEntryCount == 20)
            #expect(baselineElapsed >= 0 && optimizedElapsed >= 0)
        }
    }

    @Test("Failed archive loads and archive search populate PaneLoadState with recovery actions")
    func failedArchiveLoadAndSearchPopulatePaneLoadState() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-archive-load-state-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let corruptZip = tempRoot.appendingPathComponent("corrupt.zip")
        try Data("not-a-valid-zip-payload".utf8).write(to: corruptZip)
        let missingZip = tempRoot.appendingPathComponent("missing.zip")

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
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

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        // 1. Corrupt archive open populates .failed with .archiveDirectory, .retry, and .goUp.
        controller.navigatePane(paneID, to: ArchiveLocationURL.make(archiveURL: corruptZip, internalPath: ""), recordHistory: true)
        for _ in 0..<150 {
            if isolatedState.activePane?.loadState.isFailed == true {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .failed(let source, _, let message, let actions) = isolatedState.activePane?.loadState else {
            Issue.record("Expected corrupt archive load to set PaneLoadState.failed")
            return
        }
        if case .archiveDirectory(let failedArchiveURL, _) = source {
            #expect(failedArchiveURL.standardizedFileURL.path == corruptZip.standardizedFileURL.path)
        } else {
            Issue.record("Expected .archiveDirectory load source on corrupt archive failure")
        }
        #expect(!message.isEmpty)
        #expect(actions.contains(.retry))
        #expect(actions.contains(.goUp))

        // 2. Failing archive search populates .failed with .archiveSearch, .retry, and .clearSearch.
        controller.performSearch(query: "readme", scope: .currentFolder, paneID: paneID)
        for _ in 0..<150 {
            if case .failed(let searchSource, _, _, _) = isolatedState.activePane?.loadState,
                case .archiveSearch = searchSource
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .failed(let searchSource, _, _, let searchActions) = isolatedState.activePane?.loadState else {
            Issue.record("Expected archive search failure to set PaneLoadState.failed")
            return
        }
        if case .archiveSearch(let searchArchiveURL, _, let query) = searchSource {
            #expect(searchArchiveURL.standardizedFileURL.path == corruptZip.standardizedFileURL.path)
            #expect(query == "readme")
        } else {
            Issue.record("Expected .archiveSearch load source on failed archive search")
        }
        #expect(searchActions == [.retry, .clearSearch])

        // 3. Go Up recovers back to the parent local directory.
        controller.handlePaneLoadAction(.goUp, inPane: paneID)
        #expect(isolatedState.activePane?.activeArchiveURL == nil)
        #expect(isolatedState.activePane?.currentURL.standardizedFileURL.path == tempRoot.standardizedFileURL.path)

        // 4. Missing archive populates .failed with .retry and .goUp immediately.
        controller.navigatePane(paneID, to: ArchiveLocationURL.make(archiveURL: missingZip, internalPath: ""), recordHistory: true)
        guard case .failed(let missingSource, _, _, let missingActions) = isolatedState.activePane?.loadState else {
            Issue.record("Expected missing archive open to set PaneLoadState.failed")
            return
        }
        if case .archiveDirectory(let failedArchiveURL, _) = missingSource {
            #expect(failedArchiveURL.standardizedFileURL.path == missingZip.standardizedFileURL.path)
        } else {
            Issue.record("Expected .archiveDirectory load source for missing archive")
        }
        #expect(missingActions.contains(.retry))
        #expect(missingActions.contains(.goUp))
    }

    @Test("moveToTrash routes writable ZIP to direct delete confirmation and blocks read-only archives")
    func moveToTrashRoutesWritableZipAndBlocksReadOnly() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-archive-trash-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: srcDir.appendingPathComponent("keep.txt"))
        try Data("delete-me".utf8).write(to: srcDir.appendingPathComponent("drop.txt"))

        let zipURL = tempRoot.appendingPathComponent("writable.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "keep.txt", "drop.txt"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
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
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        // 1. Read-only archive member is rejected with read-only status.
        let tarURL = tempRoot.appendingPathComponent("readonly.tar.gz")
        let tarMember = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "drop.txt", isDirectory: false, uncompressedSize: 9, modifiedText: ""),
            in: tarURL
        )
        isolatedState.updatePane(id: paneID) { p in
            p.currentURL = ArchiveLocationURL.make(archiveURL: tarURL, internalPath: "")
            p.activeArchiveURL = tarURL
            p.archiveInternalPath = ""
            p.entries = [tarMember]
            p.selection = [tarMember.url]
            p.resolvedSelectedEntries = [tarMember]
        }
        let roTask = controller.moveToTrash()
        #expect(roTask == nil)
        #expect(
            isolatedState.statusMessage
                == GotooL10n.text(
                    "archive.delete.status.readOnly",
                    defaultValue: "This archive format is read-only and entries cannot be deleted"
                )
        )

        // 2. Writable ZIP member routes to direct deletion confirmation and deletes when confirmed.
        let zipMember = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "drop.txt", isDirectory: false, uncompressedSize: 9, modifiedText: ""),
            in: zipURL
        )
        isolatedState.updatePane(id: paneID) { p in
            p.currentURL = ArchiveLocationURL.make(archiveURL: zipURL, internalPath: "")
            p.activeArchiveURL = zipURL
            p.archiveInternalPath = ""
            p.entries = [zipMember]
            p.selection = [zipMember.url]
            p.resolvedSelectedEntries = [zipMember]
        }
        var confirmPromptShown = false
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, isDestructive in
            confirmPromptShown = title.contains("writable.zip") && isDestructive
            return true
        }
        let zipTask = controller.moveToTrash()
        #expect(zipTask != nil)
        await zipTask?.value
        #expect(confirmPromptShown)

        let remaining = ArchiveBrowseService.listEntries(in: zipURL)
        if case .success(let entries) = remaining {
            let names = Set(entries.map(\.path))
            #expect(names.contains("keep.txt"))
            #expect(!names.contains("drop.txt"))
        } else {
            Issue.record("Expected listEntries to succeed after deleting from writable ZIP")
        }
    }

    @Test("Dropping local or promised files into encrypted ZIP forwards session password, prompts when locked, and aborts on cancel")
    func encryptedZipDragDropPasswordForwardingAndPrompting() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-encrypted-drop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let initialFile = srcDir.appendingPathComponent("initial.txt")
        try "initial-secret".write(to: initialFile, atomically: true, encoding: .utf8)

        let zipURL = tempRoot.appendingPathComponent("vault.zip")
        let secretPassword = "vault-session-password"
        let createRes = FileService.compress(
            [FileEntry(url: initialFile, name: "initial.txt", isDirectory: false, fileSize: 14)],
            to: zipURL,
            format: .zip,
            password: secretPassword
        )
        guard case .success = createRes else {
            Issue.record("Failed to create encrypted ZIP: \(createRes)")
            return
        }

        let droppedCachedFile = tempRoot.appendingPathComponent("from-cached.txt")
        try "cached-payload".write(to: droppedCachedFile, atomically: true, encoding: .utf8)
        let droppedCancelledFile = tempRoot.appendingPathComponent("should-not-exist.txt")
        try "cancelled-payload".write(to: droppedCancelledFile, atomically: true, encoding: .utf8)
        let droppedPromptedFile = tempRoot.appendingPathComponent("from-prompt.txt")
        try "prompted-payload".write(to: droppedPromptedFile, atomically: true, encoding: .utf8)
        let promisedFile = tempRoot.appendingPathComponent("from-promise.txt")
        try "promised-payload".write(to: promisedFile, atomically: true, encoding: .utf8)

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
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
        let tab = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        defer {
            ArchivePasswordPromptSheetController.testPasswordProvider = nil
            ArchiveSessionPasswordStore.shared.clearSession(paneID)
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        // 1. Unlocked encrypted ZIP (cached session password) encrypts dropped local files without prompting.
        var promptCalls = 0
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCalls += 1
            return nil
        }
        ArchiveSessionPasswordStore.shared.setPassword(secretPassword, for: zipURL, sessionID: paneID)
        await controller.addLocalFilesToArchive([droppedCachedFile], archiveURL: zipURL, internalDirectory: "", paneID: paneID).value
        #expect(promptCalls == 0)

        let cachedPreviewNoPwd = ArchiveBrowseService.previewDataResult(for: "from-cached.txt", in: zipURL, password: nil)
        guard case .failure(let cachedNoPwdErr) = cachedPreviewNoPwd else {
            Issue.record("Expected from-cached.txt to be encrypted and reject nil password")
            return
        }
        #expect(cachedNoPwdErr.isArchivePasswordRequired)
        let cachedPreviewWithPwd = ArchiveBrowseService.previewDataResult(for: "from-cached.txt", in: zipURL, password: secretPassword)
        if case .success(let bytes) = cachedPreviewWithPwd {
            #expect(String(data: bytes, encoding: .utf8) == "cached-payload")
        } else {
            Issue.record("Expected from-cached.txt to decrypt with session password")
        }

        // 2. Locked encrypted ZIP (no cached password) prompts and leaves archive unchanged on cancel.
        ArchiveSessionPasswordStore.shared.clearSession(paneID)
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCalls += 1
            return nil
        }
        await controller.addLocalFilesToArchive([droppedCancelledFile], archiveURL: zipURL, internalDirectory: "", paneID: paneID).value
        #expect(promptCalls == 1)
        if case .success(let entriesAfterCancel) = ArchiveBrowseService.listEntries(in: zipURL, password: secretPassword) {
            #expect(!entriesAfterCancel.contains(where: { $0.path == "should-not-exist.txt" }))
        } else {
            Issue.record("Expected listEntries to succeed after cancelled add")
        }

        // 3. Locked encrypted ZIP prompts, caches entered password, and encrypts added file.
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCalls += 1
            return secretPassword
        }
        await controller.addLocalFilesToArchive([droppedPromptedFile], archiveURL: zipURL, internalDirectory: "", paneID: paneID).value
        #expect(promptCalls == 2)
        #expect(ArchiveSessionPasswordStore.shared.password(for: zipURL, sessionID: paneID) == secretPassword)
        let promptedPreviewWithPwd = ArchiveBrowseService.previewDataResult(for: "from-prompt.txt", in: zipURL, password: secretPassword)
        if case .success(let bytes) = promptedPreviewWithPwd {
            #expect(String(data: bytes, encoding: .utf8) == "prompted-payload")
        } else {
            Issue.record("Expected from-prompt.txt to decrypt with prompted password")
        }

        // 4. Promised-file drop helper reuses cached password, prompts when locked, and cancels safely.
        let isolatedStore = ArchiveSessionPasswordStore()
        let promiseSessionID = UUID()
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in nil }
        let cancelResolution = FileDragDrop.makeArchiveWritePasswordTaskIfNeeded(
            for: zipURL,
            sessionID: promiseSessionID,
            parentWindow: win,
            passwordStore: isolatedStore
        )
        #expect(cancelResolution.cachedPassword == nil)
        let cancelPromptTask = try #require(cancelResolution.promptTask)
        let cancelOutcome = await FileDragDrop.addStagedFileToArchive(
            promisedFile,
            toZipArchive: zipURL,
            inInternalDirectory: "",
            cachedPassword: cancelResolution.cachedPassword,
            promptTask: cancelPromptTask
        )
        let cancelValue = await cancelPromptTask.value
        #expect(cancelValue == .cancelled)
        #expect(cancelOutcome == .cancelled)

        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in secretPassword }
        let promptResolution = FileDragDrop.makeArchiveWritePasswordTaskIfNeeded(
            for: zipURL,
            sessionID: promiseSessionID,
            parentWindow: win,
            passwordStore: isolatedStore
        )
        #expect(promptResolution.cachedPassword == nil)
        let promptTask = try #require(promptResolution.promptTask)
        let addedOutcome = await FileDragDrop.addStagedFileToArchive(
            promisedFile,
            toZipArchive: zipURL,
            inInternalDirectory: "",
            cachedPassword: promptResolution.cachedPassword,
            promptTask: promptTask
        )
        let promptValue = await promptTask.value
        #expect(promptValue == .password(secretPassword))
        #expect(addedOutcome == .added)
        #expect(isolatedStore.password(for: zipURL, sessionID: promiseSessionID) == secretPassword)

        let cachedResolution = FileDragDrop.makeArchiveWritePasswordTaskIfNeeded(
            for: zipURL,
            sessionID: promiseSessionID,
            parentWindow: win,
            passwordStore: isolatedStore
        )
        #expect(cachedResolution.cachedPassword == secretPassword)
        #expect(cachedResolution.promptTask == nil)

        let promisedPreviewNoPwd = ArchiveBrowseService.previewDataResult(for: "from-promise.txt", in: zipURL, password: nil)
        guard case .failure(let promisedNoPwdErr) = promisedPreviewNoPwd else {
            Issue.record("Expected from-promise.txt to be encrypted and reject nil password")
            return
        }
        #expect(promisedNoPwdErr.isArchivePasswordRequired)
        let promisedPreviewWithPwd = ArchiveBrowseService.previewDataResult(for: "from-promise.txt", in: zipURL, password: secretPassword)
        if case .success(let bytes) = promisedPreviewWithPwd {
            #expect(String(data: bytes, encoding: .utf8) == "promised-payload")
        } else {
            Issue.record("Expected from-promise.txt to decrypt with session password")
        }
    }

    @Test("Unencrypted ZIP promised-file drop resolves .notNeeded without prompting and writes cleanly")
    func unencryptedZipPromisedDropResolvesNotNeeded() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-unencrypted-drop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let seedFile = tempRoot.appendingPathComponent("seed.txt")
        try "seed-content".write(to: seedFile, atomically: true, encoding: .utf8)
        let zipURL = tempRoot.appendingPathComponent("plain.zip")
        guard case .success = FileService.compress([FileService.makeEntry(for: seedFile)], to: zipURL, format: .zip) else {
            Issue.record("Expected plain ZIP fixture creation to succeed")
            return
        }

        let stagedFile = tempRoot.appendingPathComponent("dropped-plain.txt")
        try "plain-payload".write(to: stagedFile, atomically: true, encoding: .utf8)

        var promptCalls = 0
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCalls += 1
            return "unexpected"
        }
        defer { ArchivePasswordPromptSheetController.testPasswordProvider = nil }

        let isolatedStore = ArchiveSessionPasswordStore()
        let sessionID = UUID()
        let resolution = FileDragDrop.makeArchiveWritePasswordTaskIfNeeded(
            for: zipURL,
            sessionID: sessionID,
            parentWindow: nil,
            passwordStore: isolatedStore
        )
        #expect(resolution.cachedPassword == nil)
        let promptTask = try #require(resolution.promptTask)
        let outcome = await FileDragDrop.addStagedFileToArchive(
            stagedFile,
            toZipArchive: zipURL,
            inInternalDirectory: "",
            cachedPassword: resolution.cachedPassword,
            promptTask: promptTask
        )
        let promptValue = await promptTask.value
        #expect(promptValue == .notNeeded)
        #expect(promptCalls == 0)
        #expect(outcome == .added)

        let preview = ArchiveBrowseService.previewDataResult(for: "dropped-plain.txt", in: zipURL, password: nil)
        if case .success(let bytes) = preview {
            #expect(String(data: bytes, encoding: .utf8) == "plain-payload")
        } else {
            Issue.record("Expected dropped-plain.txt to be readable without password")
        }
    }

    @Test("availableRarTool caches default PATH lookups within TTL and bypasses cache on custom searchPaths")
    func rarToolProbeCacheReuseAndCustomSearchPathsBypass() throws {
        ArchiveBrowseService.resetRarToolCacheForTesting()
        defer { ArchiveBrowseService.resetRarToolCacheForTesting() }

        let fakeBin = "/tmp/gotoo-fake-rar-bin"
        let fakeSevenZZ = "\(fakeBin)/7zz"
        var probeCount = 0
        let probe: (String) -> Bool = { path in
            probeCount += 1
            return path == fakeSevenZZ
        }

        // 1. First default lookup misses cache and probes.
        let first = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: fakeBin,
            now: 100.0,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(first == .sevenZZ(path: fakeSevenZZ))
        let probesAfterFirst = probeCount
        #expect(probesAfterFirst > 0)

        // 2. Repeated lookup with same PATH within TTL hits cache without additional probes.
        let second = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: fakeBin,
            now: 102.0,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(second == .sevenZZ(path: fakeSevenZZ))
        #expect(probeCount == probesAfterFirst)

        // 3. Different PATH invalidates cache and caches nil result as well.
        let emptyPathResult = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: "/tmp/gotoo-empty-bin",
            now: 102.5,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(emptyPathResult == nil)
        let probesAfterEmptyPath = probeCount
        #expect(probesAfterEmptyPath > probesAfterFirst)

        let cachedNilResult = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: "/tmp/gotoo-empty-bin",
            now: 104.0,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(cachedNilResult == nil)
        #expect(probeCount == probesAfterEmptyPath)

        // 4. Expired TTL triggers a fresh probe.
        let expiredResult = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: "/tmp/gotoo-empty-bin",
            now: 110.0,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(expiredResult == nil)
        #expect(probeCount > probesAfterEmptyPath)

        // 5. Custom searchPaths bypasses the default cache and does not overwrite it.
        let fm = FileManager.default
        let tempBinDir = fm.temporaryDirectory.appendingPathComponent("gotoo-custom-rar-bin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempBinDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempBinDir) }
        let customToolURL = tempBinDir.appendingPathComponent("7zz")
        try "#!/bin/sh\nexit 0\n".write(to: customToolURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customToolURL.path)

        let customTool = ArchiveBrowseService.availableRarTool(searchPaths: [tempBinDir.path])
        #expect(customTool == .sevenZZ(path: customToolURL.path))

        let probesBeforeRecheck = probeCount
        let stillCachedNil = ArchiveBrowseService.resolveAvailableRarTool(
            pathEnvironment: "/tmp/gotoo-empty-bin",
            now: 111.0,
            ttl: 5.0,
            isExecutable: probe
        )
        #expect(stillCachedNil == nil)
        #expect(probeCount == probesBeforeRecheck)
    }

    @Test("Large central directory ZIP listing and MainActor extraction do not block MainActor")
    func largeCentralDirectoryZipNonBlockingListingAndExtraction() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-large-cd-zip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            TaskQueue.shared.cancelAll()
            TaskQueue.shared.clearFinished()
            try? fm.removeItem(at: tempRoot)
        }

        let largeZipURL = tempRoot.appendingPathComponent("large-cd.zip")
        try writeLargeCentralDirectoryZip(to: largeZipURL, entryCount: 1_500, commentPaddingLength: 1_024, encrypted: false)
        let extractDest = tempRoot.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: extractDest, withIntermediateDirectories: true)

        // 1. Async listing offloads ZIP header/encryption scan and lists entries cleanly.
        let listResult = await ArchiveBrowseService.listEntriesAsync(in: largeZipURL)
        guard case .success(let entries) = listResult else {
            Issue.record("Expected listEntriesAsync to succeed on large central directory ZIP")
            return
        }
        #expect(entries.count == 1_500)
        #expect(entries.contains(where: { $0.path == "entry-0.txt" }))
        #expect(entries.contains(where: { $0.path == "entry-1499.txt" }))

        // 2. MainWindowController.enqueueArchiveExtraction returns immediately on @MainActor with an async task.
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
        _ = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        defer {
            ArchivePasswordPromptSheetController.testPasswordProvider = nil
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        var promptCalls = 0
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCalls += 1
            return nil
        }

        let archiveEntry = FileService.makeEntry(for: largeZipURL)
        let enqueueTask = controller.enqueueArchiveExtraction(archiveEntry, to: extractDest)
        #expect(enqueueTask != nil)
        await enqueueTask?.value
        #expect(promptCalls == 0)
        #expect(isolatedState.statusMessage.contains(extractDest.lastPathComponent))

        // 3. ArchiveInspectorWindowController.extractAllHere offloads ZIP scan and completes cleanly.
        let inspectorStore = ArchiveSessionPasswordStore()
        let inspector = ArchiveInspectorWindowController(archiveURL: largeZipURL, passwordStore: inspectorStore)
        defer { inspector.close() }
        await inspector.waitForLoadForTesting()
        var extractedMessage: String?
        inspector.onExtracted = { msg in
            extractedMessage = msg
        }
        inspector.extractAllHereForTesting()
        await inspector.waitForExtractAllForTesting()
        #expect(promptCalls == 0)
        #expect(extractedMessage != nil)
        #expect(inspector.statsTextForTesting == extractedMessage)
    }

    private func writeLargeCentralDirectoryZip(
        to url: URL,
        entryCount: Int,
        commentPaddingLength: Int,
        encrypted: Bool
    ) throws {
        var localData = Data()
        var centralDir = Data()
        let flags: UInt16 = encrypted ? 0x0001 : 0x0000
        let commentBytes = Data(repeating: 0x41, count: commentPaddingLength)

        func appendUInt16LE(_ value: UInt16, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        func appendUInt32LE(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        for idx in 0..<entryCount {
            let nameData = Data("entry-\(idx).txt".utf8)
            let localOffset = UInt32(localData.count)

            appendUInt32LE(0x0403_4b50, to: &localData)
            appendUInt16LE(20, to: &localData)
            appendUInt16LE(flags, to: &localData)
            appendUInt16LE(0, to: &localData)
            appendUInt16LE(0, to: &localData)
            appendUInt16LE(0, to: &localData)
            appendUInt32LE(0, to: &localData)
            appendUInt32LE(0, to: &localData)
            appendUInt32LE(0, to: &localData)
            appendUInt16LE(UInt16(nameData.count), to: &localData)
            appendUInt16LE(0, to: &localData)
            localData.append(nameData)

            appendUInt32LE(0x0201_4b50, to: &centralDir)
            appendUInt16LE(20, to: &centralDir)
            appendUInt16LE(20, to: &centralDir)
            appendUInt16LE(flags, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(0, to: &centralDir)
            appendUInt32LE(0, to: &centralDir)
            appendUInt32LE(0, to: &centralDir)
            appendUInt16LE(UInt16(nameData.count), to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(UInt16(commentBytes.count), to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(0, to: &centralDir)
            appendUInt32LE(localOffset, to: &centralDir)
            centralDir.append(nameData)
            centralDir.append(commentBytes)
        }

        let cdOffset = UInt32(localData.count)
        let cdSize = UInt32(centralDir.count)
        var eocd = Data()
        appendUInt32LE(0x0605_4b50, to: &eocd)
        appendUInt16LE(0, to: &eocd)
        appendUInt16LE(0, to: &eocd)
        appendUInt16LE(UInt16(entryCount), to: &eocd)
        appendUInt16LE(UInt16(entryCount), to: &eocd)
        appendUInt32LE(cdSize, to: &eocd)
        appendUInt32LE(cdOffset, to: &eocd)
        appendUInt16LE(0, to: &eocd)

        var archive = Data()
        archive.reserveCapacity(localData.count + centralDir.count + eocd.count)
        archive.append(localData)
        archive.append(centralDir)
        archive.append(eocd)
        try archive.write(to: url, options: .atomic)
    }
}
