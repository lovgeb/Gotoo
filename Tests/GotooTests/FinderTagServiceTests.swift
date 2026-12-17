import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Unified Finder Tag Service, Custom Input, and Sidebar Discovery", .serialized)
struct FinderTagServiceTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-tag-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTempFile(in dir: URL, name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("sample".utf8).write(to: url)
        return url
    }

    @Test("Toggle Finder tag appends non-destructively and removes only target tag")
    func nonDestructiveToggleSingleFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeTempFile(in: dir, name: "invoice.txt")

        try (file as NSURL).setResourceValue(["Red", "Work"], forKey: .tagNamesKey)

        let addBlue = FileService.toggleFinderTag("Blue", for: [file])
        #expect(addBlue.isSuccess)
        #expect(addBlue.action == .added("Blue"))
        #expect(FileService.readFinderTags(for: file) == ["Red", "Work", "Blue"])

        let removeRed = FileService.toggleFinderTag("Red", for: [file])
        #expect(removeRed.isSuccess)
        #expect(removeRed.action == .removed("Red"))
        #expect(FileService.readFinderTags(for: file) == ["Work", "Blue"])

        let clearReport = FileService.clearFinderTags(for: [file])
        #expect(clearReport.isSuccess)
        #expect(clearReport.action == .cleared)
        #expect(FileService.readFinderTags(for: file).isEmpty)
    }

    @Test("Multi-file mixed tag state appends to missing files without erasing existing tags")
    func multiFileMixedStateToggle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = try makeTempFile(in: dir, name: "a.txt")
        let f2 = try makeTempFile(in: dir, name: "b.txt")

        try (f1 as NSURL).setResourceValue(["Red", "Work"], forKey: .tagNamesKey)
        try (f2 as NSURL).setResourceValue(["Finance"], forKey: .tagNamesKey)

        #expect(FileService.tagState(for: "Red", across: [f1, f2]) == .mixed)
        #expect(FileService.tagState(for: "Blue", across: [f1, f2]) == .off)

        // Clicking mixed "Red" appends to f2 without touching f1's tags or removing "Finance"
        let addReport = FileService.toggleFinderTag("Red", for: [f1, f2])
        #expect(addReport.isSuccess)
        #expect(addReport.action == .added("Red"))
        #expect(FileService.readFinderTags(for: f1) == ["Red", "Work"])
        #expect(FileService.readFinderTags(for: f2) == ["Finance", "Red"])
        #expect(FileService.tagState(for: "Red", across: [f1, f2]) == .on)

        // Clicking active "Red" removes only "Red" from both files
        let removeReport = FileService.toggleFinderTag("Red", for: [f1, f2])
        #expect(removeReport.isSuccess)
        #expect(removeReport.action == .removed("Red"))
        #expect(FileService.readFinderTags(for: f1) == ["Work"])
        #expect(FileService.readFinderTags(for: f2) == ["Finance"])
        #expect(FileService.tagState(for: "Red", across: [f1, f2]) == .off)
    }

    @Test("Token field commit preserves per-file unique tags in multi-selection")
    func tokenFieldMultiSelectionDiff() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = try makeTempFile(in: dir, name: "doc1.txt")
        let f2 = try makeTempFile(in: dir, name: "doc2.txt")

        try (f1 as NSURL).setResourceValue(["Shared", "Alpha"], forKey: .tagNamesKey)
        try (f2 as NSURL).setResourceValue(["Shared", "Beta"], forKey: .tagNamesKey)

        let report = FileService.applyTokenFieldChanges(
            previousCommonTags: ["Shared"],
            newTags: ["Shared", "Q4-Invoice"],
            to: [f1, f2]
        )
        #expect(report.isSuccess)
        #expect(FileService.readFinderTags(for: f1) == ["Shared", "Alpha", "Q4-Invoice"])
        #expect(FileService.readFinderTags(for: f2) == ["Shared", "Beta", "Q4-Invoice"])
    }

    @Test("Non-file and remote URLs are skipped safely while local URLs succeed")
    func skipsRemoteURLsSafely() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let localFile = try makeTempFile(in: dir, name: "local.txt")
        let remoteURL = URL(string: "sftp://example.com/home/remote.txt")!

        let report = FileService.appendFinderTag("Q4-Invoice", to: [localFile, remoteURL])
        #expect(report.isSuccess)
        #expect(report.affectedCount == 1)
        #expect(report.skippedCount == 1)
        #expect(FileService.readFinderTags(for: localFile) == ["Q4-Invoice"])
    }

    @Test("Locale-aware standard 7-color palette and merged tag catalog")
    func localeAwarePaletteAndCatalogMerge() {
        let enPalette = FileService.standardTagPalette(for: Locale(identifier: "en_US"))
        #expect(enPalette.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])

        let zhPalette = FileService.standardTagPalette(for: Locale(identifier: "zh_Hans_CN"))
        #expect(zhPalette.map(\.name) == ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "灰色"])

        let catalog = FileService.mergedTagCatalog(
            standardPalette: enPalette,
            discoveredTags: ["Red", "红色", "Q4-Invoice", "Archive"],
            recentTags: ["q4-invoice", "Design"]
        )
        #expect(catalog.count == 10)
        let allStandard = catalog.prefix(7).allSatisfy(\.isStandardColor)
        #expect(allStandard)
        let customNames = catalog.dropFirst(7).map(\.name)
        #expect(customNames == ["Archive", "Design", "q4-invoice"])
    }

    @MainActor
    @Test("SpotlightSearchSession tagSearchPredicate matches aliases for standard colors and exact custom names")
    func spotlightTagPredicateMatchesAliasesAndCustomTags() {
        let redPredicate = SpotlightSearchSession.tagSearchPredicate(for: "Red")
        let redFormat = redPredicate.predicateFormat
        #expect(redFormat.contains("\"Red\""))
        #expect(redFormat.contains("\"红色\""))
        #expect(redFormat.contains("OR"))

        let grayPredicate = SpotlightSearchSession.tagSearchPredicate(for: "灰色")
        let grayFormat = grayPredicate.predicateFormat
        #expect(grayFormat.contains("\"Gray\""))
        #expect(grayFormat.contains("\"Grey\""))
        #expect(grayFormat.contains("\"灰色\""))

        let customPredicate = SpotlightSearchSession.tagSearchPredicate(for: "Q4-Invoice")
        #expect(customPredicate.predicateFormat == "kMDItemUserTags ==[cd] \"Q4-Invoice\"")
    }

    @MainActor
    @Test("AppState renders dynamic custom tags alongside standard colors in sidebar")
    func appStateDynamicSidebarTags() {
        let state = AppState.shared
        let prevDiscovered = state.discoveredCustomTags
        let prevRecent = state.recentCustomTags
        defer { state.setDiscoveredCustomTagsForTesting(prevDiscovered, recent: prevRecent) }

        state.setDiscoveredCustomTagsForTesting(["Q4-Invoice"], recent: ["Client-A"])
        let tagSection = state.sidebarNodes.first { $0.id == "sec-tag" }
        let titles = tagSection?.children.map(\.title) ?? []
        #expect(titles.contains("Q4-Invoice"))
        #expect(titles.contains("Client-A"))
        #expect(titles.count == FileService.standardTagPalette.count + 2)
    }

    @MainActor
    @Test("FileContextMenu displays .on, .mixed, .off states and Tags... item")
    func fileContextMenuTriStateAndEditItem() {
        let palette = FileService.standardTagPalette
        let redName = palette[0].name
        let blueName = palette[4].name

        let e1 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/file1.txt"),
            name: "file1.txt",
            isDirectory: false,
            fileSize: 10,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档",
            tagNames: [redName, "Work"]
        )
        let e2 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/file2.txt"),
            name: "file2.txt",
            isDirectory: false,
            fileSize: 10,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档",
            tagNames: ["Work"]
        )

        let helper = FileContextMenu()
        let menu = helper.buildMenu(
            for: [e1, e2],
            directory: URL(fileURLWithPath: "/tmp"),
            hasClipboard: false,
            hasOtherPane: false
        )
        let moreSub = menu.items.first { $0.title == GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions") }?.submenu
        let tagSub = moreSub?.items.first { $0.title == GotooL10n.text("contextMenu.tags", defaultValue: "Tags") }?.submenu
        #expect(tagSub != nil)

        let redItem = tagSub?.items.first { $0.title == redName }
        let blueItem = tagSub?.items.first { $0.title == blueName }
        let workItem = tagSub?.items.first { $0.title == "Work" }
        let editItem = tagSub?.items.first { $0.title == GotooL10n.text("contextMenu.tagsEllipsis", defaultValue: "Tags…") }

        #expect(redItem?.state == .mixed)
        #expect(blueItem?.state == .off)
        #expect(workItem?.state == .on)
        #expect(editItem != nil)
        #expect(editItem?.isEnabled == true)
    }

    @MainActor
    @Test("PreviewPanelView shows tri-state rings and collapses custom tag field in compact mode")
    func previewPanelTriStateAndCompactCollapse() {
        _ = NSApplication.shared
        let palette = FileService.standardTagPalette
        let redName = palette[0].name
        let blueName = palette[4].name

        let e1 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/p1.txt"),
            name: "p1.txt",
            isDirectory: false,
            fileSize: 10,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档",
            tagNames: [redName]
        )
        let e2 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/p2.txt"),
            name: "p2.txt",
            isDirectory: false,
            fileSize: 10,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档",
            tagNames: []
        )

        let widePreview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 520))
        widePreview.disableLiveQuickLookView = true
        widePreview.setEntries([e1, e2])
        widePreview.layoutSubtreeIfNeeded()

        #expect(widePreview.tagSelectionStatesForTesting[redName] == .mixed)
        #expect(widePreview.tagSelectionStatesForTesting[blueName] == .off)
        #expect(widePreview.isCustomTagFieldVisibleForTesting == true)

        widePreview.setEntries([e1])
        widePreview.layoutSubtreeIfNeeded()
        #expect(widePreview.tagSelectionStatesForTesting[redName] == .on)

        let compactPreview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewMinWidth, height: 520))
        compactPreview.disableLiveQuickLookView = true
        compactPreview.setEntries([e1])
        compactPreview.layoutSubtreeIfNeeded()
        #expect(compactPreview.isCompactInspectorMode == true)
        #expect(compactPreview.isCustomTagFieldVisibleForTesting == false)
    }
}
