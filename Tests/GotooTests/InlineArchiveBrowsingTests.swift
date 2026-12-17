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

    @Test("PathBarView renders archive breadcrumb segments and read-only badge")
    func pathBarArchiveBreadcrumbs() {
        let bar = PathBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 28))
        let archiveURL = URL(fileURLWithPath: "/Users/demo/Downloads/release-assets.zip")
        let virtualURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "docs")

        bar.setURL(virtualURL)
        bar.layoutSubtreeIfNeeded()

        #expect(bar.isShowingReadOnlyArchiveBadge)
        #expect(bar.visibleSegmentTitles.contains("release-assets.zip"))
        #expect(bar.visibleSegmentTitles.contains("docs"))

        bar.setURL(URL(fileURLWithPath: "/Users/demo/Downloads"))
        bar.layoutSubtreeIfNeeded()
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
}
