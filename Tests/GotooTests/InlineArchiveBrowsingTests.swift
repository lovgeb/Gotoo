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
        #expect(cache.cachedFileURL(entryPath: "docs/alpha.txt", in: zipURL) == nil)
        #expect(!fm.fileExists(atPath: alphaCached.path))

        cache.evictSession(sessionID)
        #expect(cache.cachedFileURL(entryPath: "docs/beta.txt", in: zipURL) == nil)
        #expect(!fm.fileExists(atPath: betaCached.path))
    }

    @Test("PathBarView hides read-only badge for writable ZIP and shows it for read-only archive formats")
    func pathBarArchiveBreadcrumbs() {
        let bar = PathBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        let zipArchiveURL = URL(fileURLWithPath: "/Users/demo/Downloads/release-assets.zip")
        let zipVirtualURL = ArchiveLocationURL.make(archiveURL: zipArchiveURL, internalPath: "docs")

        bar.setURL(zipVirtualURL)
        bar.layoutSubtreeIfNeeded()

        #expect(!bar.isShowingReadOnlyArchiveBadge)
        #expect(bar.isShowingWritableArchiveBadge)
        #expect(bar.visibleSegmentTitles.contains("release-assets.zip"))
        #expect(bar.visibleSegmentTitles.contains("docs"))

        for readOnlyName in ["release-assets.tar.gz", "release-assets.7z", "release-assets.rar"] {
            let roArchiveURL = URL(fileURLWithPath: "/Users/demo/Downloads/\(readOnlyName)")
            let roVirtualURL = ArchiveLocationURL.make(archiveURL: roArchiveURL, internalPath: "docs")
            bar.setURL(roVirtualURL)
            bar.layoutSubtreeIfNeeded()
            #expect(bar.isShowingReadOnlyArchiveBadge)
            #expect(!bar.isShowingWritableArchiveBadge)
        }

        bar.setURL(URL(fileURLWithPath: "/Users/demo/Downloads"))
        bar.layoutSubtreeIfNeeded()
        #expect(!bar.isShowingReadOnlyArchiveBadge)
        #expect(!bar.isShowingWritableArchiveBadge)
    }

    @Test("PanePathDisplayInfo and PaneHeaderBar reflect archive writability across ZIP and read-only formats")
    func panePathDisplayInfoAndHeaderArchiveWritability() {
        let zipURL = URL(fileURLWithPath: "/tmp/writable.zip")
        let zipPane = PaneState(
            currentURL: ArchiveLocationURL.make(archiveURL: zipURL, internalPath: "docs"),
            activeArchiveURL: zipURL,
            archiveInternalPath: "docs"
        )
        let zipInfo = PanePathDisplayInfo.resolve(for: zipPane)
        #expect(!zipInfo.isReadOnlyArchive)
        #expect(zipInfo.isWritableArchive)

        let header = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        header.configure(
            url: zipInfo.url,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true,
            displayPath: zipInfo.displayPath,
            editablePath: zipInfo.editablePath,
            locationSymbol: zipInfo.locationSymbol,
            activeServerID: zipInfo.activeServerID,
            isReadOnlyArchive: zipInfo.isReadOnlyArchive,
            isWritableArchive: zipInfo.isWritableArchive
        )
        header.layoutSubtreeIfNeeded()
        #expect(!header.isShowingReadOnlyArchiveBadge)
        #expect(header.isShowingWritableArchiveBadge)

        for readOnlyName in ["bundle.tar.gz", "bundle.7z", "bundle.rar"] {
            let roURL = URL(fileURLWithPath: "/tmp/\(readOnlyName)")
            let roPane = PaneState(
                currentURL: ArchiveLocationURL.make(archiveURL: roURL, internalPath: ""),
                activeArchiveURL: roURL,
                archiveInternalPath: ""
            )
            let roInfo = PanePathDisplayInfo.resolve(for: roPane)
            #expect(roInfo.isReadOnlyArchive)
            #expect(!roInfo.isWritableArchive)

            header.configure(
                url: roInfo.url,
                canBack: false,
                canForward: false,
                isActive: true,
                isMultiPane: true,
                isMaximized: false,
                syncOn: false,
                hasSelection: true,
                displayPath: roInfo.displayPath,
                editablePath: roInfo.editablePath,
                locationSymbol: roInfo.locationSymbol,
                activeServerID: roInfo.activeServerID,
                isReadOnlyArchive: roInfo.isReadOnlyArchive,
                isWritableArchive: roInfo.isWritableArchive
            )
            header.layoutSubtreeIfNeeded()
            #expect(header.isShowingReadOnlyArchiveBadge)
            #expect(!header.isShowingWritableArchiveBadge)
        }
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
        #expect(selMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.rename", defaultValue: "Rename") })?.isEnabled == false)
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
        #expect(bgMenu.items.first(where: { $0.title == GotooL10n.text("contextMenu.newFolder", defaultValue: "New Folder") })?.isEnabled == false)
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

        for readOnlyName in ["release-assets.tar.gz", "release-assets.7z", "release-assets.rar"] {
            let roURL = URL(fileURLWithPath: "/tmp/\(readOnlyName)")
            let roDir = ArchiveLocationURL.make(archiveURL: roURL, internalPath: "docs")
            let roOp = FileDragDrop.resolveDropOperation(urls: [localFile], destination: roDir, forceCopy: true)
            #expect(roOp.isEmpty)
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
        if case .success(let entriesAfterCancel) = ArchiveBrowseService.listEntries(in: zipURL) {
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
        let cancelOutcome = await FileDragDrop.addStagedFileToArchive(
            promisedFile,
            toZipArchive: zipURL,
            inInternalDirectory: "",
            cachedPassword: cancelResolution.cachedPassword,
            promptTask: cancelResolution.promptTask
        )
        #expect(cancelOutcome == .cancelled)

        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in secretPassword }
        let promptResolution = FileDragDrop.makeArchiveWritePasswordTaskIfNeeded(
            for: zipURL,
            sessionID: promiseSessionID,
            parentWindow: win,
            passwordStore: isolatedStore
        )
        let addedOutcome = await FileDragDrop.addStagedFileToArchive(
            promisedFile,
            toZipArchive: zipURL,
            inInternalDirectory: "",
            cachedPassword: promptResolution.cachedPassword,
            promptTask: promptResolution.promptTask
        )
        #expect(addedOutcome == .added)
        #expect(isolatedStore.password(for: zipURL, sessionID: promiseSessionID) == secretPassword)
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
}
