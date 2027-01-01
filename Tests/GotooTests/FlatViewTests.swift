import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Per-Pane Flat View Mode Tests", .serialized)
struct FlatViewTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-flat-view-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Recursive Enumeration, Hidden Filtering & Relative Location

    @Test("FileService.loadFlatEntriesWithMetadataResult enumerates nested files and respects hidden/custom patterns")
    func recursiveEnumerationAndHiddenFiltering() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let subA = root.appendingPathComponent("Alpha", isDirectory: true)
        let subNested = subA.appendingPathComponent("Deep", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".secretDir", isDirectory: true)
        let ignoredDir = root.appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: subNested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ignoredDir, withIntermediateDirectories: true)

        try Data("root".utf8).write(to: root.appendingPathComponent("top.txt"))
        try Data("a".utf8).write(to: subA.appendingPathComponent("alpha.md"))
        try Data("deep".utf8).write(to: subNested.appendingPathComponent("leaf.swift"))
        try Data("tmp".utf8).write(to: subA.appendingPathComponent("scratch.tmp"))
        try Data("dot".utf8).write(to: subA.appendingPathComponent(".env"))
        try Data("hidden".utf8).write(to: hiddenDir.appendingPathComponent("insideHidden.txt"))
        try Data("ignored".utf8).write(to: ignoredDir.appendingPathComponent("artifact.o"))

        let defaultPayload = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: false,
            sortKey: .name,
            ascending: true,
            customHiddenPatterns: ["*.tmp", "build"]
        ).get()

        let defaultNames = Set(defaultPayload.entries.map(\.name))
        #expect(defaultNames == ["top.txt", "alpha.md", "leaf.swift"])
        #expect(defaultPayload.entries.allSatisfy { !$0.isDirectory })
        #expect(defaultPayload.hiddenItemCount > 0)
        #expect(defaultPayload.truncationReason == nil)

        let withHiddenPayload = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: true,
            sortKey: .name,
            ascending: true,
            customHiddenPatterns: ["*.tmp", "build"]
        ).get()

        let allNames = Set(withHiddenPayload.entries.map(\.name))
        #expect(allNames.contains(".env"))
        #expect(allNames.contains("insideHidden.txt"))
        #expect(allNames.contains("scratch.tmp"))
        #expect(allNames.contains("artifact.o"))
        #expect(withHiddenPayload.hiddenItemCount == 0)
    }

    @Test("FileService.loadFlatEntriesWithMetadataResult supports selected-folder scoping and deduplicates nested roots")
    func selectedFoldersScope() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("A", isDirectory: true)
        let dirASub = dirA.appendingPathComponent("Sub", isDirectory: true)
        let dirB = root.appendingPathComponent("B", isDirectory: true)
        let dirC = root.appendingPathComponent("C", isDirectory: true)
        try FileManager.default.createDirectory(at: dirASub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)

        let rootFile = root.appendingPathComponent("root.txt")
        try Data("r".utf8).write(to: rootFile)
        try Data("a".utf8).write(to: dirA.appendingPathComponent("a.txt"))
        try Data("asub".utf8).write(to: dirASub.appendingPathComponent("asub.txt"))
        try Data("b".utf8).write(to: dirB.appendingPathComponent("b.txt"))
        try Data("c".utf8).write(to: dirC.appendingPathComponent("c.txt"))

        let payload = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .selectedFolders([dirA, dirASub, dirB, rootFile]),
            showHidden: false,
            sortKey: .name,
            ascending: true
        ).get()

        let names = payload.entries.map(\.name)
        #expect(Set(names) == ["a.txt", "asub.txt", "b.txt"])
        #expect(names.count == 3)
    }

    @Test("FileService.loadFlatEntriesWithMetadataResult prevents symlink directory cycles")
    func symlinkCycleGuard() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("DirA", isDirectory: true)
        let dirB = root.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        try Data("a".utf8).write(to: dirA.appendingPathComponent("one.txt"))
        try Data("b".utf8).write(to: dirB.appendingPathComponent("two.txt"))

        // Parent loop, self loop, and mutual loop
        try FileManager.default.createSymbolicLink(at: dirA.appendingPathComponent("loopToRoot"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: dirA.appendingPathComponent("loopToSelf"), withDestinationURL: dirA)
        try FileManager.default.createSymbolicLink(at: dirA.appendingPathComponent("toB"), withDestinationURL: dirB)
        try FileManager.default.createSymbolicLink(at: dirB.appendingPathComponent("toA"), withDestinationURL: dirA)

        let payload = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: false,
            options: FlatViewOptions(maxDepth: 16, maxItemCount: 500)
        ).get()

        let names = Set(payload.entries.map(\.name))
        #expect(names.contains("one.txt"))
        #expect(names.contains("two.txt"))
        #expect(payload.truncationReason == nil)
    }

    @Test("FileService.loadFlatEntriesWithMetadataResult enforces maxDepth and maxItemCount truncation")
    func truncationLimits() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let level1 = root.appendingPathComponent("L1", isDirectory: true)
        let level2 = level1.appendingPathComponent("L2", isDirectory: true)
        let level3 = level2.appendingPathComponent("L3", isDirectory: true)
        try FileManager.default.createDirectory(at: level3, withIntermediateDirectories: true)

        try Data("0".utf8).write(to: root.appendingPathComponent("f0.txt"))
        try Data("1".utf8).write(to: level1.appendingPathComponent("f1.txt"))
        try Data("2".utf8).write(to: level2.appendingPathComponent("f2.txt"))
        try Data("3".utf8).write(to: level3.appendingPathComponent("f3.txt"))

        let depthLimited = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: false,
            options: FlatViewOptions(maxDepth: 1, maxItemCount: 100)
        ).get()
        #expect(depthLimited.truncationReason == .maxDepth(limit: 1))
        #expect(Set(depthLimited.entries.map(\.name)) == ["f0.txt", "f1.txt"])

        let itemLimited = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: false,
            options: FlatViewOptions(maxDepth: 10, maxItemCount: 2)
        ).get()
        #expect(itemLimited.truncationReason == .maxItems(limit: 2))
        #expect(itemLimited.entries.count == 2)

        let bothLimited = try FileService.loadFlatEntriesWithMetadataResult(
            rootURL: root,
            scope: .currentFolder,
            showHidden: false,
            options: FlatViewOptions(maxDepth: 1, maxItemCount: 1)
        ).get()
        #expect(
            bothLimited.truncationReason == .both(maxItems: 1, maxDepth: 1)
                || bothLimited.truncationReason == .maxItems(limit: 1)
        )
        #expect(bothLimited.entries.count == 1)
    }

    @Test("FileService.loadFlatEntriesWithMetadataResultAsync cooperates with Task cancellation")
    func asyncFlatLoadCancellation() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 0..<40 {
            try Data("item-\(i)".utf8).write(to: root.appendingPathComponent("file_\(i).txt"))
        }

        let task = Task {
            await FileService.loadFlatEntriesWithMetadataResultAsync(
                rootURL: root,
                scope: .currentFolder,
                showHidden: false
            )
        }
        task.cancel()
        let payload = try await task.value.get()
        #expect(payload.entries.isEmpty)
    }

    @Test("FileService.relativeLocationString formats root and nested relative paths cleanly")
    func relativeLocationFormatting() {
        let root = URL(fileURLWithPath: "/tmp/Workspace", isDirectory: true)
        let directFile = root.appendingPathComponent("README.md")
        let nestedFile = root.appendingPathComponent("src/ui/FlatView.swift")
        let outsideFile = URL(fileURLWithPath: "/var/log/system.log")

        #expect(FileService.relativeLocationString(for: directFile, relativeTo: root) == ".")
        #expect(FileService.relativeLocationString(for: nestedFile, relativeTo: root) == "src/ui")
        #expect(FileService.relativeLocationString(for: outsideFile, relativeTo: root) == nil)
    }

    // MARK: - 2. State Isolation & Settings Persistence

    @Test("PaneState and PaneTabItem isolate flatViewState per pane and per tab")
    func paneAndTabStateIsolation() {
        let dirA = URL(fileURLWithPath: "/tmp/A", isDirectory: true)
        let dirB = URL(fileURLWithPath: "/tmp/B", isDirectory: true)

        var pane1 = PaneState(currentURL: dirA)
        let pane2 = PaneState(currentURL: dirB)

        #expect(pane1.isLocalDirectoryPane)
        #expect(!pane1.isFlatViewActive)
        #expect(!pane2.isFlatViewActive)

        pane1.flatViewState = FlatViewState(scope: .currentFolder, maxDepth: 12, maxItemCount: 5_000)
        #expect(pane1.isFlatViewActive)
        #expect(!pane2.isFlatViewActive)

        // Switching to a second tab inside pane1 isolates flat view to the first tab
        let firstTabID = pane1.activePaneTabID
        let tab2 = PaneTabItem(currentURL: dirB)
        pane1.paneTabs.append(tab2)
        pane1.activePaneTabID = tab2.id
        #expect(!pane1.isFlatViewActive)

        pane1.activePaneTabID = firstTabID
        #expect(pane1.isFlatViewActive)
        #expect(pane1.viewMode == .list)
        #expect(!pane1.isSearching)

        // Resetting flat view clears flatViewState without changing viewMode
        pane1.viewMode = .icons
        pane1.resetFlatViewState()
        #expect(!pane1.isFlatViewActive)
        #expect(pane1.viewMode == .icons)

        // Non-local backends report isLocalDirectoryPane == false
        pane1.activeServerID = UUID()
        #expect(!pane1.isLocalDirectoryPane)
        pane1.activeServerID = nil
        pane1.activeCloudAccountID = UUID()
        #expect(!pane1.isLocalDirectoryPane)
        pane1.activeCloudAccountID = nil
        pane1.activeArchiveURL = URL(fileURLWithPath: "/tmp/archive.zip")
        #expect(!pane1.isLocalDirectoryPane)
    }

    @Test("UserSettings decodes, clamps, and round-trips flat view limits")
    func userSettingsFlatViewLimits() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let defaults = try decoder.decode(UserSettings.self, from: Data("{}".utf8))
        #expect(defaults.flatViewMaxDepth == FlatViewOptions.defaultMaxDepth)
        #expect(defaults.flatViewMaxItemCount == FlatViewOptions.defaultMaxItemCount)

        let outOfBoundsJSON = #"{"flatViewMaxDepth": 0, "flatViewMaxItemCount": 9999999}"#
        let clamped = try decoder.decode(UserSettings.self, from: Data(outOfBoundsJSON.utf8))
        #expect(clamped.flatViewMaxDepth == FlatViewOptions.minMaxDepth)
        #expect(clamped.flatViewMaxItemCount == FlatViewOptions.maxAllowedItemCount)

        var custom = UserSettings()
        custom.flatViewMaxDepth = 8
        custom.flatViewMaxItemCount = 12_500
        let roundTripped = try decoder.decode(UserSettings.self, from: encoder.encode(custom))
        #expect(roundTripped.flatViewMaxDepth == 8)
        #expect(roundTripped.flatViewMaxItemCount == 12_500)
    }

    // MARK: - 3. Shortcuts, Toolbar Catalog & UI Components

    @Test("ShortcutRegistry registers Ctrl+B and Ctrl+Shift+B without conflicts")
    func shortcutRegistryFlatViewBindings() {
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)

        let flatDesc = ShortcutRegistry.descriptor(for: .toggleFlatView)
        #expect(flatDesc.defaultBinding == KeyBinding(key: "b", modifiers: [.control]))

        let selectedDesc = ShortcutRegistry.descriptor(for: .toggleFlatViewSelected)
        #expect(selectedDesc.defaultBinding == KeyBinding(key: "b", modifiers: [.control, .shift]))

        // Ensure no other default descriptor uses Ctrl+B or Ctrl+Shift+B
        let ctrlBMatches = ShortcutRegistry.allDescriptors.filter {
            $0.defaultBinding == KeyBinding(key: "b", modifiers: [.control])
        }
        let ctrlShiftBMatches = ShortcutRegistry.allDescriptors.filter {
            $0.defaultBinding == KeyBinding(key: "b", modifiers: [.control, .shift])
        }
        #expect(ctrlBMatches.map(\.action) == [.toggleFlatView])
        #expect(ctrlShiftBMatches.map(\.action) == [.toggleFlatViewSelected])
    }

    @Test("ToolbarActionID.flatView is optional (excluded from defaultOrder) and not a workspace tool")
    func toolbarActionCatalogFlatView() {
        #expect(ToolbarActionID.allCases.contains(.flatView))
        #expect(!ToolbarActionID.defaultOrder.contains(.flatView))
        #expect(!ToolbarActionID.flatView.isWorkspaceTool)
        #expect(!ToolbarActionID.flatView.localizedTitle.isEmpty)
        #expect(!ToolbarActionID.flatView.symbolName.isEmpty)
    }

    @Test("PaneLoadStateOverlayView displays localFlatView truncation as a non-blocking top banner")
    @MainActor
    func overlayDisplaysFlatViewTruncationAsTopBanner() {
        let overlay = PaneLoadStateOverlayView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let state = PaneLoadState.failed(
            source: .localFlatView,
            title: "Flat View Truncated",
            message: "Showing the first 500 items.",
            actions: []
        )

        overlay.update(state: state, hasEntries: false)
        #expect(overlay.presentationStyle == .topErrorBanner)
        #expect(!overlay.isHidden)
    }

    @Test("FileListView auto-exposes location column in flat view without toggling search mode")
    @MainActor
    func fileListViewLocationColumnAutoExposure() {
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let locationColumn = listView.tableViewForTesting.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("location"))
        #expect(locationColumn != nil)
        #expect(locationColumn?.isHidden == true)
        #expect(!listView.isSearchResultsMode)
        #expect(!listView.isFlatViewMode)

        listView.setFlatViewMode(true)
        #expect(listView.isFlatViewMode)
        #expect(!listView.isSearchResultsMode)
        #expect(locationColumn?.isHidden == false)

        listView.setFlatViewMode(false)
        #expect(!listView.isFlatViewMode)
        #expect(locationColumn?.isHidden == true)
    }

    @Test("FlatViewBarView renders scope/count and invokes exit callback")
    @MainActor
    func flatViewBarRenderingAndExitCallback() {
        let bar = FlatViewBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 32))
        var exitCalled = false
        bar.onExitRequested = { exitCalled = true }

        let state = FlatViewState(
            scope: .currentFolder,
            maxDepth: 16,
            maxItemCount: 1_000,
            truncationReason: .maxItems(limit: 1_000)
        )
        bar.update(
            scope: state.scope,
            rootFolderName: URL(fileURLWithPath: "/tmp/Projects", isDirectory: true).lastPathComponent,
            itemCount: 42,
            isTruncated: state.truncationReason != nil
        )
        bar.layoutSubtreeIfNeeded()

        #expect(bar.currentScope == .currentFolder)
        #expect(bar.rootFolderName == "Projects")
        #expect(bar.itemCount == 42)
        #expect(bar.isTruncated)
        #expect(bar.summaryLabelForTesting.stringValue.contains("Projects"))
        #expect(bar.accessibilityChildren() != nil)
        bar.exitButtonForTesting.performClick(nil)
        #expect(exitCalled)
    }
}
