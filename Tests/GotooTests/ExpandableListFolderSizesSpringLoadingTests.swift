import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Expandable List, Folder Sizes & Spring-Loading Tests", .serialized)
struct ExpandableListAndSpringLoadingTests {

    private final class MockSpringDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        private let operationMask: NSDragOperation
        var location: NSPoint
        var mockHighlight: NSSpringLoadingHighlight = .none
        var resetSpringLoadingCount: Int = 0

        init(urls: [URL], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            let pb = NSPasteboard.withUniqueName()
            pb.writeObjects(urls as [NSURL])
            self.ownedPasteboard = pb
            self.operationMask = mask
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { operationMask }
        var draggingLocation: NSPoint { location }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation {
            get { .default }
            set {}
        }
        var animatesToDestination: Bool {
            get { false }
            set {}
        }
        var numberOfValidItemsForDrop: Int {
            get { 1 }
            set {}
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { mockHighlight }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {
            resetSpringLoadingCount += 1
        }
    }

    private final class ConcurrencyTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var current = 0
        private var peak = 0
        private var calls = 0

        func enter() {
            lock.lock()
            current += 1
            calls += 1
            if current > peak {
                peak = current
            }
            lock.unlock()
        }

        func exit() {
            lock.lock()
            current -= 1
            lock.unlock()
        }

        var peakConcurrency: Int {
            lock.lock()
            let value = peak
            lock.unlock()
            return value
        }

        var callCount: Int {
            lock.lock()
            let value = calls
            lock.unlock()
            return value
        }
    }

    private func makeTempDir(prefix: String = "gotoo-exp-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        characters: String = ""
    ) throws -> NSEvent {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
        return try #require(event)
    }

    // MARK: - 1. Flat Expandable List Rows

    @MainActor
    @Test("FileListView expands and collapses folder rows inline and supports arrow-key navigation")
    func fileListExpandCollapseAndArrowKeys() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-list")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        let nestedFile = folderA.appendingPathComponent("inside.txt")
        let rootFile = root.appendingPathComponent("readme.txt")
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: nestedFile)
        try Data("root".utf8).write(to: rootFile)

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        #expect(listView.displayRowCountForTesting == 2)
        let folderMeta0 = try #require(listView.displayRowMetadataForTesting(at: 0))
        #expect(folderMeta0.entry.name == "Alpha")
        #expect(folderMeta0.depth == 0)
        #expect(folderMeta0.isExpanded == false)

        // Select row 0 (Alpha) and press Right Arrow -> expands inline
        listView.selectURLs([folderA])
        let rightArrow = try makeKeyEvent(keyCode: 124)
        #expect(listView.handleKeyEventForTesting(rightArrow) == true)
        await listView.waitForPendingExpansionsForTesting()

        #expect(listView.displayRowCountForTesting == 3)
        let expandedMeta = try #require(listView.displayRowMetadataForTesting(at: 0))
        #expect(expandedMeta.isExpanded == true)
        let childMeta = try #require(listView.displayRowMetadataForTesting(at: 1))
        #expect(childMeta.entry.name == "inside.txt")
        #expect(childMeta.depth == 1)
        #expect(childMeta.parentID == expandedMeta.entry.id)

        // Press Right Arrow again on already-expanded folder -> moves selection to first child
        #expect(listView.handleKeyEventForTesting(rightArrow) == true)
        #expect(listView.selectedEntries.first?.name == "inside.txt")

        // Press Left Arrow on child row -> jumps selection back to parent folder without collapsing
        let leftArrow = try makeKeyEvent(keyCode: 123)
        #expect(listView.handleKeyEventForTesting(leftArrow) == true)
        #expect(listView.selectedEntries.first?.name == "Alpha")
        #expect(listView.displayRowCountForTesting == 3)

        // Press Left Arrow on expanded parent folder -> collapses it
        #expect(listView.handleKeyEventForTesting(leftArrow) == true)
        #expect(listView.displayRowCountForTesting == 2)
        let collapsedMeta = try #require(listView.displayRowMetadataForTesting(at: 0))
        #expect(collapsedMeta.isExpanded == false)

        // Press Left Arrow on root collapsed folder -> navigates to sidebar
        var navigatedToSidebar = false
        listView.onNavigateToSidebar = {
            navigatedToSidebar = true
            return true
        }
        #expect(listView.handleKeyEventForTesting(leftArrow) == true)
        #expect(navigatedToSidebar == true)
    }

    @MainActor
    @Test("FileListView recursive expansion caps depth at maxExpansionDepth")
    func fileListRecursiveExpansionDepthCap() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-depth")
        defer { try? FileManager.default.removeItem(at: root) }

        var current = root
        for level in 0...10 {
            current = current.appendingPathComponent("Level\(level)", isDirectory: true)
            try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        listView.toggleFolderExpansionForTesting(at: 0, recursive: true)
        await listView.waitForPendingExpansionsForTesting()

        var maxObservedDepth = 0
        for row in 0..<listView.displayRowCountForTesting {
            if let meta = listView.displayRowMetadataForTesting(at: row) {
                maxObservedDepth = max(maxObservedDepth, meta.depth)
            }
        }
        #expect(maxObservedDepth == FileListView.maxExpansionDepth)
        #expect(listView.displayRowCountForTesting == FileListView.maxExpansionDepth + 1)
    }

    @MainActor
    @Test("FileListView supports inline folder expansion in grouped mode and resets on directory change")
    func fileListGroupedExpansionAndDirectoryReset() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-grouped")
        let other = try makeTempDir(prefix: "gotoo-expand-other")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let folder = root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("doc".utf8).write(to: folder.appendingPathComponent("spec.md"))
        try Data("note".utf8).write(to: root.appendingPathComponent("note.txt"))

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        // Find the row containing Docs
        var docsRow: Int?
        for row in 0..<listView.displayRowCountForTesting {
            if listView.displayRowMetadataForTesting(at: row)?.entry.name == "Docs" {
                docsRow = row
                break
            }
        }
        let targetRow = try #require(docsRow)
        let countBefore = listView.displayRowCountForTesting

        listView.toggleFolderExpansionForTesting(at: targetRow, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        #expect(listView.displayRowCountForTesting == countBefore + 1)
        let childMeta = try #require(listView.displayRowMetadataForTesting(at: targetRow + 1))
        #expect(childMeta.entry.name == "spec.md")
        #expect(childMeta.depth == 1)

        // Switching directory resets expanded state
        listView.currentDirectory = other
        listView.setEntries([], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        #expect(listView.displayRowCountForTesting == 0)
    }

    @MainActor
    @Test("FileListView clears expansion cache on collapse and reloads fresh disk contents on re-expand")
    func fileListCollapseAndReexpandReadsFreshDiskContents() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-collapse-refresh")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        let nested = folderA.appendingPathComponent("Nested", isDirectory: true)
        let oldFile = folderA.appendingPathComponent("old.txt")
        let deepFile = nested.appendingPathComponent("deep.txt")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldFile)
        try Data("deep".utf8).write(to: deepFile)

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        // Recursively expand Alpha so both Alpha and Nested are expanded
        listView.toggleFolderExpansionForTesting(at: 0, recursive: true)
        await listView.waitForPendingExpansionsForTesting()

        let initialNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(initialNames == ["Alpha", "Nested", "deep.txt", "old.txt"])

        // Collapse Alpha non-recursively, edit disk contents in Alpha and Nested, then re-expand Alpha
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        #expect(listView.displayRowCountForTesting == 1)

        try FileManager.default.removeItem(at: oldFile)
        try Data("added".utf8).write(to: folderA.appendingPathComponent("added.txt"))
        try Data("deep2".utf8).write(to: nested.appendingPathComponent("deep2.txt"))

        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        let refreshedNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(refreshedNames == ["Alpha", "Nested", "deep.txt", "deep2.txt", "added.txt"])

        // Recursively collapse Alpha, modify Nested, and re-expand Alpha non-recursively -> Nested stays collapsed
        listView.toggleFolderExpansionForTesting(at: 0, recursive: true)
        #expect(listView.displayRowCountForTesting == 1)

        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        let afterRecursiveCollapse = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(afterRecursiveCollapse == ["Alpha", "Nested", "added.txt"])
    }

    @MainActor
    @Test("FileListView.reloadExpandedFolders refreshes external edits, prunes deleted subfolders, and prunes dropped roots")
    func fileListReloadExpandedFoldersHandlesEditsDeletionsAndRootPrune() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-reload")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        let sub = folderA.appendingPathComponent("Sub", isDirectory: true)
        let stayFile = folderA.appendingPathComponent("stay.txt")
        let folderB = root.appendingPathComponent("Beta", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("leaf".utf8).write(to: sub.appendingPathComponent("leaf.txt"))
        try Data("stay".utf8).write(to: stayFile)
        try Data("beta".utf8).write(to: folderB.appendingPathComponent("beta.txt"))

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        // Expand Alpha recursively and Beta
        listView.toggleFolderExpansionForTesting(at: 0, recursive: true)
        await listView.waitForPendingExpansionsForTesting()
        let betaRow = try #require(
            (0..<listView.displayRowCountForTesting).first { listView.displayRowMetadataForTesting(at: $0)?.entry.name == "Beta" }
        )
        listView.toggleFolderExpansionForTesting(at: betaRow, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        listView.selectURLs([stayFile])
        #expect(listView.selectedEntries.map(\.name) == ["stay.txt"])

        // Externally add a file to Alpha and delete Alpha/Sub
        try Data("new".utf8).write(to: folderA.appendingPathComponent("new.txt"))
        try FileManager.default.removeItem(at: sub)

        listView.reloadExpandedFolders()
        await listView.waitForPendingExpansionsForTesting()

        let namesAfterReload = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(namesAfterReload == ["Alpha", "new.txt", "stay.txt", "Beta", "beta.txt"])
        #expect(listView.selectedEntries.map(\.name) == ["stay.txt"])

        // Drop Beta from root entries via setEntries -> prunes Beta's expanded state and cache
        try FileManager.default.removeItem(at: folderB)
        let entriesWithoutBeta = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entriesWithoutBeta, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        let namesWithoutBeta = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(namesWithoutBeta == ["Alpha", "new.txt", "stay.txt"])

        // Recreating Beta and passing it back to setEntries should show Beta collapsed (not auto-expanded from stale state)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("recreated".utf8).write(to: folderB.appendingPathComponent("recreated.txt"))
        let entriesWithRecreatedBeta = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entriesWithRecreatedBeta, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        let namesWithRecreatedBeta = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(namesWithRecreatedBeta == ["Alpha", "new.txt", "stay.txt", "Beta"])
    }

    @MainActor
    @Test("MainWindowController.reloadAllVisiblePanes refreshes expanded List View folders when hidden-file settings change")
    func mainWindowControllerReloadAllVisiblePanesRefreshesExpandedListOnHiddenSettingsToggle() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-hidden-toggle")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try Data("visible".utf8).write(to: folderA.appendingPathComponent("visible.txt"))
        try Data("secret".utf8).write(to: folderA.appendingPathComponent(".secret"))
        try Data("temp".utf8).write(to: folderA.appendingPathComponent("ignored.tmp"))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        state.updateSettings {
            $0.showHiddenFiles = false
            $0.customHiddenPatterns = []
            $0.folderPlacement = .top
            $0.defaultSortKey = .name
            $0.defaultSortAscending = true
            $0.defaultGroupBy = .none
            $0.rememberFolderSort = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let paneID = try #require(state.activePane?.id)
        state.updatePane(id: paneID) {
            $0.viewMode = .list
            $0.sortKey = .name
            $0.sortAscending = true
            $0.groupBy = .none
        }
        controller.navigatePane(paneID, to: root)
        await controller.waitForPendingDirectoryLoads()

        let listView = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView.listView)
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        let initialNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(initialNames == ["Alpha", "ignored.tmp", "visible.txt"])

        // Toggle showHiddenFiles on -> reloadAllVisiblePanes should reveal .secret inside Alpha
        state.updateSettings { $0.showHiddenFiles = true }
        controller.reloadAllVisiblePanes()
        await controller.waitForPendingDirectoryLoads()
        await listView.waitForPendingExpansionsForTesting()

        let withHiddenNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(withHiddenNames.contains(".secret"))
        #expect(withHiddenNames.contains("ignored.tmp"))
        #expect(withHiddenNames.contains("visible.txt"))

        // Toggle showHiddenFiles off and add *.tmp custom hidden pattern -> both .secret and ignored.tmp should hide
        state.updateSettings {
            $0.showHiddenFiles = false
            $0.customHiddenPatterns = ["*.tmp"]
        }
        controller.reloadAllVisiblePanes()
        await controller.waitForPendingDirectoryLoads()
        await listView.waitForPendingExpansionsForTesting()

        let filteredNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(filteredNames == ["Alpha", "visible.txt"])
    }

    @MainActor
    @Test("MainWindowController.resyncVisibleLocalPanes reloads expanded List View folders even when root entries are unchanged")
    func mainWindowControllerResyncVisibleLocalPanesRefreshesExpandedListWhenRootUnchanged() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-expand-resync")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try Data("initial".utf8).write(to: folderA.appendingPathComponent("initial.txt"))
        try Data("root".utf8).write(to: root.appendingPathComponent("root.txt"))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        state.updateSettings {
            $0.showHiddenFiles = false
            $0.customHiddenPatterns = []
            $0.folderPlacement = .top
            $0.defaultSortKey = .name
            $0.defaultSortAscending = true
            $0.defaultGroupBy = .none
            $0.rememberFolderSort = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let paneID = try #require(state.activePane?.id)
        state.updatePane(id: paneID) {
            $0.viewMode = .list
            $0.sortKey = .name
            $0.sortAscending = true
            $0.groupBy = .none
        }
        controller.navigatePane(paneID, to: root)
        await controller.waitForPendingDirectoryLoads()

        let listView = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView.listView)
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()

        let beforeNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(beforeNames == ["Alpha", "initial.txt", "root.txt"])

        // Add a file inside expanded Alpha without modifying root entries
        try Data("external".utf8).write(to: folderA.appendingPathComponent("external.txt"))
        controller.resyncVisibleLocalPanes()
        await controller.waitForPendingDirectoryLoads()
        await listView.waitForPendingExpansionsForTesting()

        let afterNames = (0..<listView.displayRowCountForTesting).compactMap { listView.displayRowMetadataForTesting(at: $0)?.entry.name }
        #expect(afterNames == ["Alpha", "external.txt", "initial.txt", "root.txt"])
    }

    // MARK: - 2. Background Folder Sizing (DirectorySizeCache, Sorting, Settings)

    @Test("UserSettings.calculateAllFolderSizes defaults to false and round-trips through Codable")
    func userSettingsCalculateAllFolderSizesCodable() throws {
        let defaultSettings = UserSettings()
        #expect(defaultSettings.calculateAllFolderSizes == false)

        var updated = defaultSettings
        updated.calculateAllFolderSizes = true
        let encoded = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.calculateAllFolderSizes == true)

        // Legacy JSON missing the key must decode as false
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.calculateAllFolderSizes == false)
    }

    @Test("DirectorySizeCache caches results, invalidates on modification date change, and evicts LRU")
    func directorySizeCacheHitInvalidationAndLRU() async throws {
        let root = try makeTempDir(prefix: "gotoo-size-cache")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("A", isDirectory: true)
        let dirB = root.appendingPathComponent("B", isDirectory: true)
        let dirC = root.appendingPathComponent("C", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 100).write(to: dirA.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 200).write(to: dirB.appendingPathComponent("b.bin"))
        try Data(repeating: 0x43, count: 300).write(to: dirC.appendingPathComponent("c.bin"))

        let tracker = ConcurrencyTracker()
        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 2) { url, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let firstA = try #require(await cache.size(for: dirA))
        #expect(firstA.bytes == 100)
        #expect(tracker.callCount == 1)

        // Second lookup is a cache hit (no extra scan)
        let cachedA = try #require(await cache.size(for: dirA))
        #expect(cachedA.bytes == 100)
        #expect(tracker.callCount == 1)

        // Populate B and C -> A should be evicted because maxCachedEntries == 2
        _ = await cache.size(for: dirB)
        _ = await cache.size(for: dirC)
        #expect(await cache.cachedCount == 2)
        #expect(await cache.cachedSize(for: dirA) == nil)
        #expect(await cache.cachedSize(for: dirB) != nil)
        #expect(await cache.cachedSize(for: dirC) != nil)

        // Mutating dirB's modification date invalidates its cache entry
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: dirB.path
        )
        #expect(await cache.cachedSize(for: dirB) == nil)
    }

    @Test("DirectorySizeCache bounds concurrent scans to maxConcurrentScans and skips ineligible URLs")
    func directorySizeCacheConcurrencyAndEligibility() async throws {
        let root = try makeTempDir(prefix: "gotoo-size-conc")
        defer { try? FileManager.default.removeItem(at: root) }

        var dirs: [URL] = []
        for idx in 0..<6 {
            let d = root.appendingPathComponent("Dir\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            dirs.append(d)
        }

        let symlinkURL = root.appendingPathComponent("SymDir")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: dirs[0])

        let tracker = ConcurrencyTracker()
        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 32) { _, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            if !isCancelled() {
                Thread.sleep(forTimeInterval: 0.03)
            }
            return (bytes: 512, itemCount: 1)
        }

        await withTaskGroup(of: DirectorySizeResult?.self) { group in
            for dir in dirs {
                group.addTask {
                    await cache.size(for: dir)
                }
            }
            var completed = 0
            for await res in group where res != nil {
                completed += 1
            }
            #expect(completed == 6)
        }
        #expect(tracker.peakConcurrency <= 2)
        #expect(tracker.callCount == 6)

        // Symlink and non-file URL must be skipped without invoking calculator
        let callsBefore = tracker.callCount
        #expect(await cache.size(for: symlinkURL) == nil)
        let remoteURL = try #require(URL(string: "sftp://example.com/data"))
        #expect(await cache.size(for: remoteURL) == nil)
        #expect(tracker.callCount == callsBefore)
    }

    @Test("DirectorySizeCache.size executes scans off the cooperative pool without stalling concurrent tasks")
    func directorySizeCacheOffPoolExecutionAndResponsiveness() async throws {
        let root = try makeTempDir(prefix: "gotoo-size-offpool")
        defer { try? FileManager.default.removeItem(at: root) }

        let poolWidth = max(4, ProcessInfo.processInfo.activeProcessorCount)
        let saturatingCount = poolWidth * 2
        var dirs: [URL] = []
        for idx in 0..<saturatingCount {
            let dir = root.appendingPathComponent("Dir\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            dirs.append(dir)
        }

        let ranOnMainThread = OSAllocatedUnfairLock(initialState: false)
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)
        let cache = DirectorySizeCache(maxConcurrentScans: saturatingCount, maxCachedEntries: saturatingCount * 2) { _, isCancelled in
            if Thread.isMainThread {
                ranOnMainThread.withLock { $0 = true }
            }
            enteredCount.withLock { $0 += 1 }
            if !isCancelled() {
                Thread.sleep(forTimeInterval: 0.25)
            }
            return (bytes: 256, itemCount: 1)
        }

        let outcome: (completed: Int, peakMs: Double) = await withTaskGroup(of: DirectorySizeResult?.self) { group in
            for dir in dirs {
                group.addTask {
                    await cache.size(for: dir)
                }
            }

            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < saturatingCount && ContinuousClock.now - waitStart < .seconds(2) {
                try? await Task.sleep(for: .milliseconds(10))
            }

            var peakMs = 0.0
            for _ in 0..<8 {
                let probeStart = ContinuousClock.now
                await Task(priority: .userInitiated) {
                    _ = 1 + 1
                }.value
                let duration = ContinuousClock.now - probeStart
                let ms = Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
                peakMs = max(peakMs, ms)
                try? await Task.sleep(for: .milliseconds(15))
            }

            var completed = 0
            for await result in group where result != nil {
                completed += 1
            }
            return (completed, peakMs)
        }

        #expect(outcome.completed == saturatingCount)
        #expect(!ranOnMainThread.withLock { $0 })
        #expect(
            outcome.peakMs < 100.0,
            "Expected cooperative-pool scheduling latency < 100 ms while DirectorySizeCache scans block, measured \(outcome.peakMs) ms"
        )
    }

    @Test("DirectorySizeCache.size handles pre-cancelled and mid-flight cancellation without caching partial sizes")
    func directorySizeCachePreCancelledAndMidFlightCancellation() async throws {
        let root = try makeTempDir(prefix: "gotoo-size-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirPre = root.appendingPathComponent("PreCancelled", isDirectory: true)
        let dirMid = root.appendingPathComponent("MidFlight", isDirectory: true)
        try FileManager.default.createDirectory(at: dirPre, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirMid, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 64).write(to: dirPre.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 128).write(to: dirMid.appendingPathComponent("b.bin"))

        let preTracker = ConcurrencyTracker()
        let preCache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 8) { url, isCancelled in
            preTracker.enter()
            defer { preTracker.exit() }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let preCancelledTask = Task {
            await preCache.size(for: dirPre)
        }
        preCancelledTask.cancel()
        let preResult = await preCancelledTask.value
        #expect(preResult == nil)
        #expect(await preCache.cachedSize(for: dirPre) == nil)

        let enteredScan = OSAllocatedUnfairLock(initialState: false)
        let sawCancellation = OSAllocatedUnfairLock(initialState: false)
        let shouldBlock = OSAllocatedUnfairLock(initialState: true)

        let midCache = DirectorySizeCache(maxConcurrentScans: 1, maxCachedEntries: 8) { url, isCancelled in
            if shouldBlock.withLock({ $0 }) {
                enteredScan.withLock { $0 = true }
                let deadline = Date().addingTimeInterval(2.0)
                while Date() < deadline {
                    if isCancelled() {
                        sawCancellation.withLock { $0 = true }
                        return (bytes: 999, itemCount: 1)
                    }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                return (bytes: 999, itemCount: 1)
            }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let midTask = Task {
            await midCache.size(for: dirMid)
        }
        let waitStart = ContinuousClock.now
        while !enteredScan.withLock({ $0 }) && ContinuousClock.now - waitStart < .seconds(2) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(enteredScan.withLock { $0 })

        midTask.cancel()
        let midResult = await midTask.value
        #expect(midResult == nil)
        #expect(sawCancellation.withLock { $0 })
        #expect(await midCache.cachedSize(for: dirMid) == nil)

        // Slot must be released after cancellation so subsequent scans complete normally
        shouldBlock.withLock { $0 = false }
        let recovered = try #require(await midCache.size(for: dirMid))
        #expect(recovered.bytes == 128)
        #expect(recovered.itemCount == 1)
    }

    @Test("FileEntry.formattedSize and FileService.sortEntries honor cached directory sizes")
    func formattedSizeAndSortWithCachedDirectorySizes() throws {
        let root = try makeTempDir(prefix: "gotoo-size-sort")
        defer { try? FileManager.default.removeItem(at: root) }

        let smallDir = root.appendingPathComponent("Small", isDirectory: true)
        let bigDir = root.appendingPathComponent("Big", isDirectory: true)
        let uncalcDir = root.appendingPathComponent("Uncalculated", isDirectory: true)
        try FileManager.default.createDirectory(at: smallDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: uncalcDir, withIntermediateDirectories: true)

        let smallEntry = FileService.makeEntry(for: smallDir)
        let bigEntry = FileService.makeEntry(for: bigDir)
        let uncalcEntry = FileService.makeEntry(for: uncalcDir)

        #expect(smallEntry.formattedSize(cachedDirectorySize: nil) == "—")
        #expect(smallEntry.formattedSize(cachedDirectorySize: 2048) != "—")

        let cachedSizes: [String: Int64] = [
            smallEntry.id: 1024,
            bigEntry.id: 10_000,
        ]
        let asc = FileService.sortEntries(
            [bigEntry, uncalcEntry, smallEntry],
            by: .size,
            ascending: true,
            folderPlacement: .top,
            cachedDirectorySizes: cachedSizes
        )
        #expect(asc.map(\.name) == ["Small", "Big", "Uncalculated"])

        let desc = FileService.sortEntries(
            [smallEntry, uncalcEntry, bigEntry],
            by: .size,
            ascending: false,
            folderPlacement: .top,
            cachedDirectorySizes: cachedSizes
        )
        #expect(desc.map(\.name) == ["Big", "Small", "Uncalculated"])

        // Empty cachedDirectorySizes skips dictionary lookups and falls back to tie-break order
        let emptyCacheSorted = FileService.sortEntries(
            [bigEntry, smallEntry],
            by: .size,
            ascending: true,
            folderPlacement: .top,
            cachedDirectorySizes: [:]
        )
        #expect(emptyCacheSorted.map(\.name) == ["Big", "Small"])
    }

    @Test("DirectorySizeCache.cachedSizes returns valid warm hits, invalidates modified folders, and skips misses")
    func directorySizeCacheBatchLookup() async throws {
        let root = try makeTempDir(prefix: "gotoo-size-batch-cache")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("A", isDirectory: true)
        let dirB = root.appendingPathComponent("B", isDirectory: true)
        let dirC = root.appendingPathComponent("C", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 128).write(to: dirA.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 256).write(to: dirB.appendingPathComponent("b.bin"))
        try Data(repeating: 0x43, count: 512).write(to: dirC.appendingPathComponent("c.bin"))

        let tracker = ConcurrencyTracker()
        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 16) { url, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        _ = await cache.size(for: dirA)
        _ = await cache.size(for: dirB)
        #expect(tracker.callCount == 2)

        // Mutating dirB's modification date must invalidate it during batch lookup
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: dirB.path
        )

        let hits = await cache.cachedSizes(for: [dirA, dirB, dirC, dirA])
        #expect(hits.count == 1)
        #expect(hits[dirA.standardizedFileURL.path]?.bytes == 128)
        #expect(hits[dirB.standardizedFileURL.path] == nil)
        #expect(hits[dirC.standardizedFileURL.path] == nil)
        #expect(tracker.callCount == 2)
    }

    @MainActor
    @Test("FileListView prefills warm DirectorySizeCache hits in a single table update")
    func fileListWarmCacheHitsUseSingleBatchUpdate() async throws {
        _ = NSApplication.shared
        let previousSetting = AppState.shared.settings.calculateAllFolderSizes
        AppState.shared.updateSettings { $0.calculateAllFolderSizes = true }
        defer {
            AppState.shared.updateSettings { $0.calculateAllFolderSizes = previousSetting }
        }

        let root = try makeTempDir(prefix: "gotoo-warm-batch")
        let other = try makeTempDir(prefix: "gotoo-warm-other")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let folderCount = 8
        var folderURLs: [URL] = []
        for idx in 0..<folderCount {
            let folder = root.appendingPathComponent(String(format: "Folder%02d", idx), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 0x55, count: (idx + 1) * 1024).write(to: folder.appendingPathComponent("payload.bin"))
            folderURLs.append(folder)
        }

        let tracker = ConcurrencyTracker()
        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 64) { url, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }
        for url in folderURLs {
            _ = await cache.size(for: url)
        }
        #expect(tracker.callCount == folderCount)

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        listView.folderSizeCacheForTesting = cache
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .size, ascending: false, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .size, ascending: false, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        let rebuildsBeforeSizeSort = listView.rebuildDisplayRowsCountForTesting
        await listView.waitForPendingFolderSizesForTesting()
        let rebuildsForWarmSizeSort = listView.rebuildDisplayRowsCountForTesting - rebuildsBeforeSizeSort

        #expect(rebuildsForWarmSizeSort == 1)
        #expect(tracker.callCount == folderCount)
        #expect(listView.displayRowMetadataForTesting(at: 0)?.entry.name == "Folder07")
        #expect(listView.displayRowMetadataForTesting(at: folderCount - 1)?.entry.name == "Folder00")
        for row in 0..<folderCount {
            #expect(listView.formattedSizeTextForTesting(at: row) != "—")
        }

        // Revisit the same directory under .name sort -> single batched size-column reload, zero full rebuilds
        listView.currentDirectory = other
        listView.currentDirectory = root
        let nameEntries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(nameEntries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        let rebuildsBeforeNameSort = listView.rebuildDisplayRowsCountForTesting
        let reloadsBeforeNameSort = listView.sizeColumnReloadCountForTesting
        await listView.waitForPendingFolderSizesForTesting()

        #expect(listView.rebuildDisplayRowsCountForTesting == rebuildsBeforeNameSort)
        #expect(listView.sizeColumnReloadCountForTesting - reloadsBeforeNameSort == 1)
        #expect(tracker.callCount == folderCount)
        for row in 0..<folderCount {
            #expect(listView.formattedSizeTextForTesting(at: row) != "—")
        }
    }

    @MainActor
    @Test("FileListView coalesces streaming folder size updates into bounded batches with deterministic final flush")
    func fileListCoalescesStreamingFolderSizeUpdates() async throws {
        _ = NSApplication.shared
        let previousSetting = AppState.shared.settings.calculateAllFolderSizes
        AppState.shared.updateSettings { $0.calculateAllFolderSizes = true }
        defer {
            AppState.shared.updateSettings { $0.calculateAllFolderSizes = previousSetting }
        }

        let root = try makeTempDir(prefix: "gotoo-stream-batch")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderCount = 10
        for idx in 0..<folderCount {
            let folder = root.appendingPathComponent(String(format: "Dir%02d", idx), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let byteCount = (folderCount - idx) * 2048
            try Data(repeating: 0x33, count: byteCount).write(to: folder.appendingPathComponent("data.bin"))
        }

        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 64) { url, isCancelled in
            if !isCancelled() {
                Thread.sleep(forTimeInterval: 0.005)
            }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        listView.folderSizeCacheForTesting = cache
        listView.folderSizeFlushIntervalNanosecondsForTesting = 150_000_000
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .size, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .size, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        let rebuildsBeforeStreaming = listView.rebuildDisplayRowsCountForTesting
        await listView.waitForPendingFolderSizesForTesting()
        let streamingRebuilds = listView.rebuildDisplayRowsCountForTesting - rebuildsBeforeStreaming

        // Unbatched baseline would trigger 1 rebuild per folder (10); coalescing must keep this strictly lower
        #expect(streamingRebuilds >= 1)
        #expect(streamingRebuilds < folderCount)

        // Final flush must deterministically leave all rows populated and sorted ascending by size
        #expect(listView.displayRowMetadataForTesting(at: 0)?.entry.name == "Dir09")
        #expect(listView.displayRowMetadataForTesting(at: folderCount - 1)?.entry.name == "Dir00")
        for row in 0..<folderCount {
            #expect(listView.formattedSizeTextForTesting(at: row) != "—")
        }
    }

    @MainActor
    @Test("FileListView preserves selection and expanded child rows under size sort and cancels stale updates on directory switch")
    func fileListPreservesSelectionExpansionAndCancelsOnDirectorySwitch() async throws {
        _ = NSApplication.shared
        let previousSetting = AppState.shared.settings.calculateAllFolderSizes
        AppState.shared.updateSettings { $0.calculateAllFolderSizes = false }
        defer {
            AppState.shared.updateSettings { $0.calculateAllFolderSizes = previousSetting }
        }

        let root = try makeTempDir(prefix: "gotoo-size-preserve")
        let other = try makeTempDir(prefix: "gotoo-size-other")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let smallDir = root.appendingPathComponent("ASmall", isDirectory: true)
        let mediumDir = root.appendingPathComponent("BMedium", isDirectory: true)
        let largeDir = root.appendingPathComponent("CLarge", isDirectory: true)
        try FileManager.default.createDirectory(at: smallDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mediumDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: largeDir, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 512).write(to: smallDir.appendingPathComponent("s.bin"))
        let nestedFile = mediumDir.appendingPathComponent("nested.txt")
        try Data(repeating: 0x02, count: 4096).write(to: nestedFile)
        try Data(repeating: 0x03, count: 16_384).write(to: largeDir.appendingPathComponent("l.bin"))

        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 32) { url, isCancelled in
            if !isCancelled() {
                Thread.sleep(forTimeInterval: 0.01)
            }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        listView.folderSizeCacheForTesting = cache
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        // Expand BMedium (row 1) and select its nested child before enabling folder size calculations
        listView.toggleFolderExpansionForTesting(at: 1, recursive: false)
        await listView.waitForPendingExpansionsForTesting()
        listView.selectURLs([nestedFile])
        #expect(listView.selectedEntries.map(\.name) == ["nested.txt"])

        AppState.shared.updateSettings { $0.calculateAllFolderSizes = true }
        let sizeEntries = FileService.loadEntries(at: root, showHidden: false, sortKey: .size, ascending: false, folderPlacement: .top)
        listView.setEntries(sizeEntries, sortKey: .size, ascending: false, groupBy: .none, folderPlacement: .top)
        await listView.waitForPendingFolderSizesForTesting()

        // Descending size order: CLarge (0), BMedium (1, expanded), nested.txt (2, depth 1), ASmall (3)
        #expect(listView.displayRowCountForTesting == 4)
        #expect(listView.displayRowMetadataForTesting(at: 0)?.entry.name == "CLarge")
        let mediumMeta = try #require(listView.displayRowMetadataForTesting(at: 1))
        #expect(mediumMeta.entry.name == "BMedium")
        #expect(mediumMeta.isExpanded == true)
        let nestedMeta = try #require(listView.displayRowMetadataForTesting(at: 2))
        #expect(nestedMeta.entry.name == "nested.txt")
        #expect(nestedMeta.depth == 1)
        #expect(listView.displayRowMetadataForTesting(at: 3)?.entry.name == "ASmall")
        #expect(listView.selectedEntries.map(\.name) == ["nested.txt"])

        // Switching directory cancels in-flight size calculations and pending flushes
        let slowCache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 32) { url, isCancelled in
            if !isCancelled() {
                Thread.sleep(forTimeInterval: 0.1)
            }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }
        listView.folderSizeCacheForTesting = slowCache
        listView.currentDirectory = other
        listView.setEntries([], sortKey: .size, ascending: false, groupBy: .none, folderPlacement: .top)
        listView.currentDirectory = root
        listView.setEntries(sizeEntries, sortKey: .size, ascending: false, groupBy: .none, folderPlacement: .top)
        listView.currentDirectory = other
        listView.setEntries([], sortKey: .size, ascending: false, groupBy: .none, folderPlacement: .top)
        let rebuildsAfterSwitch = listView.rebuildDisplayRowsCountForTesting
        await listView.waitForPendingFolderSizesForTesting()
        #expect(listView.displayRowCountForTesting == 0)
        #expect(listView.rebuildDisplayRowsCountForTesting == rebuildsAfterSwitch)
    }

    @Test("DirectorySizeCache.isEligibleInMemory skips disk access and filters ineligible FileEntry states")
    func directorySizeCacheIsEligibleInMemorySkipsDiskAccess() throws {
        let root = try makeTempDir(prefix: "gotoo-eligible-mem")
        defer { try? FileManager.default.removeItem(at: root) }

        let realDir = root.appendingPathComponent("RealDir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let symlinkDir = root.appendingPathComponent("SymlinkDir", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

        // Non-existent local directory passes pure in-memory check (proving zero disk I/O),
        // while full isEligible(entry:) rejects it via disk resourceValues lookup.
        let nonexistentDir = root.appendingPathComponent("DoesNotExistOnDisk", isDirectory: true)
        let nonexistentEntry = FileEntry(url: nonexistentDir, isDirectory: true)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: nonexistentEntry) == true)
        #expect(DirectorySizeCache.isEligible(entry: nonexistentEntry) == false)

        // Real directory passes both in-memory and disk checks.
        let realEntry = FileEntry(url: realDir, isDirectory: true)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: realEntry) == true)
        #expect(DirectorySizeCache.isEligible(entry: realEntry) == true)

        // Symlink with stale isSymlink == false passes in-memory check but is rejected on disk by isEligible(entry:).
        let staleSymlinkEntry = FileEntry(url: symlinkDir, isDirectory: true, isSymlink: false)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: staleSymlinkEntry) == true)
        #expect(DirectorySizeCache.isEligible(entry: staleSymlinkEntry) == false)

        // In-memory rejections for non-directory, package, symlink, remote, cloud-only, and non-file URLs.
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: realDir, isDirectory: false)) == false)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: realDir, isDirectory: true, isPackage: true)) == false)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: realDir, isDirectory: true, isSymlink: true)) == false)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: realDir, isDirectory: true, isRemote: true)) == false)
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: realDir, isDirectory: true, cloudSyncState: .cloudOnly)) == false)
        let remoteURL = try #require(URL(string: "sftp://example.com/folder"))
        #expect(DirectorySizeCache.isEligibleInMemory(entry: FileEntry(url: remoteURL, isDirectory: true)) == false)
    }

    @MainActor
    @Test("FileListView.scheduleFolderSizeCalculations skips already cached folders and rejects symlinks off MainActor")
    func fileListScheduleFolderSizesSkipsCachedFoldersAndRejectsSymlinksOffMainActor() async throws {
        _ = NSApplication.shared
        let previousSetting = AppState.shared.settings.calculateAllFolderSizes
        AppState.shared.updateSettings { $0.calculateAllFolderSizes = true }
        defer {
            AppState.shared.updateSettings { $0.calculateAllFolderSizes = previousSetting }
        }

        let root = try makeTempDir(prefix: "gotoo-skip-cached-folders")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("Alpha", isDirectory: true)
        let dirB = root.appendingPathComponent("Beta", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 1024).write(to: dirA.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 2048).write(to: dirB.appendingPathComponent("b.bin"))

        let symlinkDir = root.appendingPathComponent("SymLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: dirA)

        let tracker = ConcurrencyTracker()
        let cache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 32) { url, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            return FileService.calculateDirectorySize(at: url, isCancelled: isCancelled)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        listView.folderSizeCacheForTesting = cache
        listView.currentDirectory = root

        // Pass symlink with isSymlink == false to confirm off-MainActor DirectorySizeCache.size(for:) rejects it.
        let entries = [
            FileEntry(url: dirA, isDirectory: true),
            FileEntry(url: dirB, isDirectory: true),
            FileEntry(url: symlinkDir, isDirectory: true, isSymlink: false),
        ]
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()
        await listView.waitForPendingFolderSizesForTesting()

        #expect(tracker.callCount == 2)
        #expect(listView.formattedSizeTextForTesting(at: 0) != "—")
        #expect(listView.formattedSizeTextForTesting(at: 1) != "—")
        #expect(listView.formattedSizeTextForTesting(at: 2) == "—")

        // Re-scheduling with only already-cached entries must skip all cached folders with zero new cache work or size reloads.
        let cachedOnlyEntries = [
            FileEntry(url: dirA, isDirectory: true),
            FileEntry(url: dirB, isDirectory: true),
        ]
        listView.setEntries(cachedOnlyEntries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        await listView.waitForPendingFolderSizesForTesting()

        listView.resetFolderSizeMetricsForTesting()
        let callsBeforeThemeRefresh = tracker.callCount
        listView.applyTheme()
        await listView.waitForPendingFolderSizesForTesting()

        #expect(tracker.callCount == callsBeforeThemeRefresh)
        #expect(listView.sizeColumnReloadCountForTesting == 0)
    }

    @MainActor
    @Test("FileListView loads Finder comments asynchronously off MainActor and ignores stale loads after setEntries or directory changes")
    func fileListAsyncFinderCommentsIgnoreStaleLoads() async throws {
        _ = NSApplication.shared
        let prevCols = AppState.shared.settings.visibleListColumns
        let prevAutoClose = AppState.shared.settings.autoCloseListColumns
        defer {
            AppState.shared.updateSettings { s in
                s.visibleListColumns = prevCols
                s.autoCloseListColumns = prevAutoClose
            }
        }
        AppState.shared.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date", "comments"]
            s.autoCloseListColumns = false
        }

        let dirA = try makeTempDir(prefix: "gotoo-comments-a")
        let dirB = try makeTempDir(prefix: "gotoo-comments-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let fileA = dirA.appendingPathComponent("alpha.txt")
        let fileB = dirA.appendingPathComponent("beta.txt")
        let fileC = dirB.appendingPathComponent("gamma.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("c".utf8).write(to: fileC)

        final class CommentReadGate: @unchecked Sendable {
            private let release = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var started = false
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var sawBackgroundThread = false
            private var released = false

            func beginRead() {
                let isBackground = !Thread.isMainThread
                let continuationToResume: CheckedContinuation<Void, Never>?
                lock.lock()
                started = true
                sawBackgroundThread = sawBackgroundThread || isBackground
                continuationToResume = startedContinuation
                startedContinuation = nil
                lock.unlock()
                continuationToResume?.resume()
                _ = release.wait(timeout: .now() + 2.0)
            }

            func waitUntilStarted() async {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if started {
                        lock.unlock()
                        continuation.resume()
                    } else {
                        startedContinuation = continuation
                        lock.unlock()
                    }
                }
            }

            func unblock() {
                lock.lock()
                let shouldSignal = !released
                released = true
                lock.unlock()
                if shouldSignal {
                    release.signal()
                }
            }

            var ranOffMainThread: Bool {
                lock.lock()
                let value = sawBackgroundThread
                lock.unlock()
                return value
            }
        }

        func findTableView(in root: NSView) -> NSTableView? {
            if let table = root as? NSTableView { return table }
            for sub in root.subviews {
                if let found = findTableView(in: sub) { return found }
            }
            return nil
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 1080, height: 320))
        listView.syncColumnsFromSettings()
        let table = try #require(findTableView(in: listView))
        let commentsCol = try #require(table.tableColumns.first { $0.identifier.rawValue == "comments" })
        #expect(commentsCol.isHidden == false)

        // 1. Stale load after setEntries must be ignored.
        let setEntriesGate = CommentReadGate()
        defer { setEntriesGate.unblock() }
        listView.finderCommentReaderForTesting = { _ in
            setEntriesGate.beginRead()
            return "Stale after setEntries"
        }

        listView.currentDirectory = dirA
        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)
        listView.setEntries([entryA], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()

        _ = listView.tableView(table, viewFor: commentsCol, row: 0)
        #expect(listView.cachedFinderCommentCountForTesting == 0)
        await setEntriesGate.waitUntilStarted()

        // Replace entries while background read is in-flight.
        listView.setEntries([], sortKey: .name, ascending: true)
        setEntriesGate.unblock()
        await listView.waitForPendingFinderCommentsForTesting()
        try await Task.sleep(for: .milliseconds(30))

        #expect(setEntriesGate.ranOffMainThread == true)
        #expect(listView.cachedFinderCommentCountForTesting == 0)
        #expect(listView.commentsColumnReloadCountForTesting == 0)

        // 2. Stale load after currentDirectory change must be ignored.
        let dirChangeGate = CommentReadGate()
        defer { dirChangeGate.unblock() }
        listView.finderCommentReaderForTesting = { _ in
            dirChangeGate.beginRead()
            return "Stale after directory change"
        }

        listView.setEntries([entryB], sortKey: .name, ascending: true)
        _ = listView.tableView(table, viewFor: commentsCol, row: 0)
        await dirChangeGate.waitUntilStarted()

        listView.currentDirectory = dirB
        dirChangeGate.unblock()
        await listView.waitForPendingFinderCommentsForTesting()
        try await Task.sleep(for: .milliseconds(30))

        #expect(dirChangeGate.ranOffMainThread == true)
        #expect(listView.cachedFinderCommentCountForTesting == 0)
        #expect(listView.commentsColumnReloadCountForTesting == 0)

        // 3. Empty comments populate cache without triggering redundant comments column reloads,
        // while non-empty comments trigger a targeted comments column reload.
        let entryC = FileService.makeEntry(for: fileC)
        listView.finderCommentReaderForTesting = { _ in "" }
        listView.setEntries([entryC], sortKey: .name, ascending: true)
        _ = listView.tableView(table, viewFor: commentsCol, row: 0)
        await listView.waitForPendingFinderCommentsForTesting()
        #expect(listView.cachedFinderCommentCountForTesting == 1)
        #expect(listView.commentsColumnReloadCountForTesting == 0)

        listView.finderCommentReaderForTesting = { _ in "Fresh comment" }
        listView.setEntries([entryA], sortKey: .name, ascending: true)
        _ = listView.tableView(table, viewFor: commentsCol, row: 0)
        await listView.waitForPendingFinderCommentsForTesting()
        #expect(listView.cachedFinderCommentCountForTesting == 1)
        #expect(listView.commentsColumnReloadCountForTesting == 1)
    }

    // MARK: - 3. System-Native Spring-Loading

    @Test("SpringLoadingState transitions cleanly across enter, update, highlight, activate, and exit")
    func springLoadingStateTransitions() {
        var state = SpringLoadingState<String>()
        #expect(state.enter(target: nil) == [])
        #expect(state.target == nil)

        #expect(state.enter(target: "folder-a") == [.enabled])
        #expect(state.target == "folder-a")

        let sameUpdate = state.update(target: "folder-a")
        #expect(sameUpdate.options == [.enabled])
        #expect(sameUpdate.targetChanged == false)

        #expect(state.updateHighlight(.standard) == true)
        #expect(state.updateHighlight(.standard) == false)
        #expect(state.updateHighlight(.emphasized) == true)

        let movedUpdate = state.update(target: "folder-b")
        #expect(movedUpdate.options == [.enabled])
        #expect(movedUpdate.targetChanged == true)
        #expect(state.target == "folder-b")

        #expect(state.activate(false) == nil)
        #expect(state.activate(true) == "folder-b")

        #expect(state.exit() == true)
        #expect(state.target == nil)
        #expect(state.highlight == .none)
        #expect(state.exit() == false)
    }

    @MainActor
    @Test("TabBarView spring-loading switches to hovered inactive tab and ignores active tab")
    func tabBarSpringLoadingActivation() throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-tab-spring")
        defer { try? FileManager.default.removeItem(at: root) }

        let draggedFile = root.appendingPathComponent("drag.txt")
        try Data("x".utf8).write(to: draggedFile)

        let tab1 = WindowTab(customTitle: "One", panes: [PaneState(currentURL: root)])
        let tab2 = WindowTab(customTitle: "Two", panes: [PaneState(currentURL: root)])

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 34))
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)
        tabBar.layoutSubtreeIfNeeded()

        var selectedTabID: UUID?
        tabBar.onSelectTab = { id in
            selectedTabID = id
        }

        let rects = tabBar.tabRectsForTesting
        #expect(rects.count == 2)

        // Active tab (tab1) should not spring-load
        let activeCenter = NSPoint(x: rects[0].midX, y: rects[0].midY)
        let activeInfo = MockSpringDraggingInfo(urls: [draggedFile], location: activeCenter)
        #expect(tabBar.springLoadingEntered(activeInfo) == [])

        // Inactive tab (tab2) should enable spring-loading and activate selection
        let inactiveCenter = NSPoint(x: rects[1].midX, y: rects[1].midY)
        let inactiveInfo = MockSpringDraggingInfo(urls: [draggedFile], location: inactiveCenter)
        #expect(tabBar.springLoadingEntered(inactiveInfo) == [.enabled])
        inactiveInfo.mockHighlight = .emphasized
        tabBar.springLoadingHighlightChanged(inactiveInfo)
        tabBar.springLoadingActivated(true, draggingInfo: inactiveInfo)
        #expect(selectedTabID == tab2.id)
        tabBar.springLoadingExited(inactiveInfo)
    }

    @MainActor
    @Test("PathBarView SegmentButton spring-loading navigates on ancestor segments and skips current segment")
    func pathBarSegmentButtonSpringLoading() throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-path-spring")
        defer { try? FileManager.default.removeItem(at: root) }

        let sub = root.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let file = sub.appendingPathComponent("item.txt")
        try Data("y".utf8).write(to: file)

        let ancestorButton = SegmentButton(title: "Root", url: root, isLast: false)
        var navigatedURL: URL?
        ancestorButton.onClick = { url in
            navigatedURL = url
        }

        let dragInfo = MockSpringDraggingInfo(urls: [file])
        #expect(ancestorButton.springLoadingEntered(dragInfo) == [.enabled])
        dragInfo.mockHighlight = .emphasized
        ancestorButton.springLoadingHighlightChanged(dragInfo)
        ancestorButton.springLoadingActivated(true, draggingInfo: dragInfo)
        #expect(navigatedURL == root)
        ancestorButton.springLoadingExited(dragInfo)

        let currentButton = SegmentButton(title: "Sub", url: sub, isLast: true)
        #expect(currentButton.springLoadingEntered(dragInfo) == [])
    }
}
