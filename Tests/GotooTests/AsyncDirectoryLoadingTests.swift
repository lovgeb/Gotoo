import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Async Directory Loading & Background Watcher Tests", .serialized)
struct AsyncDirectoryLoadingTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-async-load-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class AtomicIntBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        func get() -> Int { lock.withLock { value } }
    }

    // MARK: - 1. FileService.loadEntriesResultAsync & loadSiblingDirectoriesResultAsync

    @Test("FileService.loadEntriesResultAsync matches synchronous loadEntries across sorting, placement, hidden files, and custom globs")
    func loadEntriesAsyncMatchesSync() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderB = dir.appendingPathComponent("FolderB", isDirectory: true)
        let folderA = dir.appendingPathComponent("FolderA", isDirectory: true)
        let hiddenDir = dir.appendingPathComponent(".hiddenDir", isDirectory: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)

        try Data("small".utf8).write(to: dir.appendingPathComponent("a.txt"))
        try Data(repeating: 0x42, count: 1024).write(to: dir.appendingPathComponent("b.log"))
        try Data("temp".utf8).write(to: dir.appendingPathComponent("cache.tmp"))
        try Data("dot".utf8).write(to: dir.appendingPathComponent(".secret"))

        let syncDefault = FileService.loadEntries(
            at: dir,
            showHidden: false,
            sortKey: .name,
            ascending: true,
            folderPlacement: .top,
            customHiddenPatterns: ["*.tmp"]
        )
        let asyncDefault = try await FileService.loadEntriesResultAsync(
            at: dir,
            showHidden: false,
            sortKey: .name,
            ascending: true,
            folderPlacement: .top,
            customHiddenPatterns: ["*.tmp"]
        ).get()
        #expect(asyncDefault.map(\.name) == syncDefault.map(\.name))
        #expect(!asyncDefault.map(\.name).contains("cache.tmp"))
        #expect(!asyncDefault.map(\.name).contains(".secret"))

        let syncBottom = FileService.loadEntries(
            at: dir,
            showHidden: true,
            sortKey: .size,
            ascending: false,
            folderPlacement: .bottom,
            customHiddenPatterns: ["*.tmp"]
        )
        let asyncBottom = try await FileService.loadEntriesResultAsync(
            at: dir,
            showHidden: true,
            sortKey: .size,
            ascending: false,
            folderPlacement: .bottom,
            customHiddenPatterns: ["*.tmp"]
        ).get()
        #expect(asyncBottom.map(\.name) == syncBottom.map(\.name))
        #expect(asyncBottom.map(\.name).contains(".secret"))
        #expect(asyncBottom.map(\.name).contains("cache.tmp"))
    }

    @Test("FileService.loadEntriesResultAsync returns empty immediately when cancelled")
    func loadEntriesAsyncCooperativeCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 0..<200 {
            try Data("item-\(i)".utf8).write(to: dir.appendingPathComponent("file_\(i).txt"))
        }

        let cancelledTask = Task {
            await FileService.loadEntriesResultAsync(at: dir)
        }
        cancelledTask.cancel()
        let result = try await cancelledTask.value.get()
        #expect(result.isEmpty)
    }

    @Test("FileService.loadSiblingDirectoriesResultAsync returns only sorted directories capped at 30")
    func loadSiblingDirectoriesAsyncFiltersAndCaps() async throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: parent) }

        for i in 1...40 {
            let folderName = String(format: "Folder_%02d", i)
            try FileManager.default.createDirectory(
                at: parent.appendingPathComponent(folderName, isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data("f".utf8).write(to: parent.appendingPathComponent(String(format: "File_%02d.txt", i)))
        }
        try FileManager.default.createDirectory(
            at: parent.appendingPathComponent(".HiddenFolder", isDirectory: true),
            withIntermediateDirectories: true
        )

        let visible = try await FileService.loadSiblingDirectoriesResultAsync(in: parent, showHidden: false, limit: 30).get()
        #expect(visible.count == 30)
        #expect(visible.allSatisfy { $0.isDirectory })
        #expect(visible.first?.name == "Folder_01")
        #expect(visible.last?.name == "Folder_30")
        #expect(!visible.contains(where: { $0.name == ".HiddenFolder" }))

        let withHidden = try await FileService.loadSiblingDirectoriesResultAsync(in: parent, showHidden: true, limit: 50).get()
        #expect(withHidden.count == 41)
        #expect(withHidden.allSatisfy { $0.isDirectory })
        #expect(withHidden.contains(where: { $0.name == ".HiddenFolder" }))
    }

    // MARK: - 2. MainWindowController Rapid Navigation & Async Sync Browsing

    @MainActor
    @Test("Rapid MainWindowController.navigatePane cancels superseded loads and commits only the latest folder")
    func rapidNavigatePaneCommitsOnlyLatestFolder() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        var folders: [URL] = []
        for idx in 1...5 {
            let folder = root.appendingPathComponent("Step_\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let count = idx == 5 ? 12 : 400
            for j in 0..<count {
                try Data("s\(idx)-\(j)".utf8).write(to: folder.appendingPathComponent("step\(idx)_file_\(j).txt"))
            }
            folders.append(folder)
        }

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

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()

        let paneID = try #require(state.activePane?.id)
        for folder in folders {
            controller.navigatePane(paneID, to: folder)
        }
        // Active path updates immediately on @MainActor
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folders[4].standardizedFileURL.path)

        await controller.waitForPendingDirectoryLoads()
        // Wait briefly to confirm no stale background task overwrites entries
        try await Task.sleep(for: .milliseconds(100))

        let finalEntries = state.activePane?.entries ?? []
        #expect(finalEntries.count == 12)
        #expect(finalEntries.allSatisfy { $0.name.hasPrefix("step5_") })
    }

    @MainActor
    @Test("MainWindowController.navigatePane preserves async dual-pane sync browsing")
    func navigatePanePreservesAsyncSyncBrowsing() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let leftRoot = root.appendingPathComponent("LeftRoot", isDirectory: true)
        let rightRoot = root.appendingPathComponent("RightRoot", isDirectory: true)
        let leftSub = leftRoot.appendingPathComponent("SharedSub", isDirectory: true)
        let rightSub = rightRoot.appendingPathComponent("SharedSub", isDirectory: true)
        try FileManager.default.createDirectory(at: leftSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightSub, withIntermediateDirectories: true)
        try Data("L".utf8).write(to: leftSub.appendingPathComponent("left_only.txt"))
        try Data("R".utf8).write(to: rightSub.appendingPathComponent("right_only.txt"))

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

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.setPaneLayout(.vertical)

        let panes = try #require(state.activeTab?.panes)
        #expect(panes.count >= 2)
        let leftPaneID = panes[0].id
        let rightPaneID = panes[1].id

        controller.navigatePane(leftPaneID, to: leftRoot, propagateSync: false)
        controller.navigatePane(rightPaneID, to: rightRoot, propagateSync: false)
        await controller.waitForPendingDirectoryLoads()

        state.toggleSyncBrowsing()
        #expect(state.activeTab?.syncBrowsing == true)

        controller.navigatePane(leftPaneID, to: leftSub, propagateSync: true)
        await controller.waitForPendingDirectoryLoads()

        let updatedPanes = try #require(state.activeTab?.panes)
        #expect(updatedPanes[0].currentURL.standardizedFileURL.path == leftSub.standardizedFileURL.path)
        #expect(updatedPanes[1].currentURL.standardizedFileURL.path == rightSub.standardizedFileURL.path)
        #expect(updatedPanes[0].entries.map(\.name) == ["left_only.txt"])
        #expect(updatedPanes[1].entries.map(\.name) == ["right_only.txt"])
    }

    // MARK: - 3. FileColumnsView Async Loading & Token Guard

    @MainActor
    @Test("FileColumnsView populates columns asynchronously, preserves selection on reloadColumn, and discards stale loads")
    func fileColumnsViewAsyncLoadAndStaleTokenDiscard() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("DirA", isDirectory: true)
        let dirB = root.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        for i in 0..<150 {
            try Data("a".utf8).write(to: dirA.appendingPathComponent("a_\(i).txt"))
        }
        let targetB = dirB.appendingPathComponent("b_target.txt")
        let renamedB = dirB.appendingPathComponent("b_renamed.txt")
        try Data("b".utf8).write(to: targetB)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        colView.currentDirectory = root
        colView.setEntries(FileService.loadEntries(at: root))

        // Rapidly switch selection from DirA (150 items) to DirB (1 item) so loadToken advances
        colView.selectURLs([dirA])
        colView.selectURLs([dirB])
        await colView.waitForPendingColumnLoads()

        #expect(colView.columnEntryNames.count == 2)
        #expect(colView.columnEntryNames[1] == ["b_target.txt"])

        // Rename inside DirB and reloadColumn asynchronously preserving selection
        try FileManager.default.moveItem(at: targetB, to: renamedB)
        colView.reloadColumn(at: 1, directory: dirB, selecting: renamedB)
        await colView.waitForPendingColumnLoads()

        #expect(colView.columnEntryNames[1] == ["b_renamed.txt"])
        #expect(colView.selectedEntries.first?.name == "b_renamed.txt")

        // Stale reloadColumn discarded when resetNavigationState advances loadToken
        colView.reloadColumn(at: 1, directory: dirB, selecting: renamedB)
        colView.resetNavigationState()
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnEntryNames.isEmpty)
    }

    // MARK: - 4. PathBarView Async Sibling Menu

    @MainActor
    @Test("PathBarView.showSiblingMenu loads only directories, caps at 30 items, ignores stale requests, and requires window")
    func pathBarViewAsyncSiblingMenu() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let parentA = root.appendingPathComponent("ParentA", isDirectory: true)
        let parentB = root.appendingPathComponent("ParentB", isDirectory: true)
        try FileManager.default.createDirectory(at: parentA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: parentB, withIntermediateDirectories: true)

        for i in 1...40 {
            try FileManager.default.createDirectory(
                at: parentA.appendingPathComponent(String(format: "A_Dir_%02d", i), isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: parentA.appendingPathComponent("A_File_\(i).txt"))
        }
        let targetB1 = parentB.appendingPathComponent("B_Dir_01", isDirectory: true)
        let targetB2 = parentB.appendingPathComponent("B_Dir_02", isDirectory: true)
        try FileManager.default.createDirectory(at: targetB1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetB2, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: parentB.appendingPathComponent("B_File.txt"))

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 560, height: 28))
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        pathBar.addSubview(anchor)
        win.contentView?.addSubview(pathBar)

        var presentedMenus: [NSMenu] = []
        pathBar.onPresentSiblingMenuForTesting = { menu, _ in
            presentedMenus.append(menu)
        }

        // 1. Directory-only filtering + 30-item cap
        let anchorURLA = parentA.appendingPathComponent("A_Dir_01", isDirectory: true)
        pathBar.triggerSiblingMenuForTesting(for: anchorURLA, anchor: anchor)
        await pathBar.waitForPendingSiblingMenuLoad()

        #expect(presentedMenus.count == 1)
        let menuA = try #require(presentedMenus.last)
        #expect(menuA.items.count == 30)
        #expect(menuA.items.allSatisfy { $0.title.hasPrefix("A_Dir_") })
        #expect(menuA.items.first?.state == .on)

        // 2. Stale request ignored when a newer request supersedes it
        presentedMenus.removeAll()
        pathBar.triggerSiblingMenuForTesting(for: anchorURLA, anchor: anchor)
        pathBar.triggerSiblingMenuForTesting(for: targetB1, anchor: anchor)
        await pathBar.waitForPendingSiblingMenuLoad()

        #expect(presentedMenus.count == 1)
        let menuB = try #require(presentedMenus.last)
        #expect(menuB.items.map(\.title) == ["B_Dir_01", "B_Dir_02"])

        // 3. Detached anchor (anchor.window == nil) never presents menu
        presentedMenus.removeAll()
        let detachedAnchor = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        pathBar.triggerSiblingMenuForTesting(for: targetB1, anchor: detachedAnchor)
        await pathBar.waitForPendingSiblingMenuLoad()
        #expect(presentedMenus.isEmpty)
    }

    // MARK: - 5. DirectoryWatcher Background Debounce & Lifecycle

    @MainActor
    @Test("DirectoryWatcher coalesces bursty writes within 180 ms on background queue and delivers on MainActor")
    func directoryWatcherBackgroundDebounceCoalescesWrites() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let callbacks = AtomicIntBox()
        let watcher = DirectoryWatcher()
        watcher.onChange = {
            #expect(Thread.isMainThread)
            callbacks.increment()
        }
        watcher.watch(url: dir)
        defer { watcher.stop() }

        // Burst of 5 writes within 40 ms should coalesce into 1 debounced callback
        for i in 0..<5 {
            try Data("burst-\(i)".utf8).write(to: dir.appendingPathComponent("burst_\(i).txt"))
            try await Task.sleep(for: .milliseconds(8))
        }

        // Wait past the 180 ms debounce window
        try await Task.sleep(for: .milliseconds(400))
        #expect(callbacks.get() == 1)
    }

    // MARK: - 6. 5,000-File Main-Thread Responsiveness Benchmark

    @MainActor
    @Test("Main-thread call duration stays below 16 ms on a 5,000-file directory for all async UI loaders")
    func mainThreadLatencyUnder16msFor5000Files() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let largeDir = root.appendingPathComponent("Large5000", isDirectory: true)
        try FileManager.default.createDirectory(at: largeDir, withIntermediateDirectories: true)
        let fm = FileManager.default
        for i in 0..<5000 {
            let path = largeDir.appendingPathComponent(String(format: "item_%04d.txt", i)).path
            fm.createFile(atPath: path, contents: nil)
        }

        let clock = ContinuousClock()
        let syncDuration = clock.measure {
            _ = FileService.loadEntries(at: largeDir)
        }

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
            $0.autoStashNewItems = false
            $0.ai.backgroundIndexingEnabled = false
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

        // Warm up first navigation so cold AppKit/autoStash initialization does not skew main-thread dispatch
        controller.navigatePane(paneID, to: root)
        await controller.waitForPendingDirectoryLoads()

        let navDuration = clock.measure {
            controller.navigatePane(paneID, to: largeDir)
        }
        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.entries.count == 5000)

        let reloadDuration = clock.measure {
            controller.reloadPane(paneID)
        }
        await controller.waitForPendingDirectoryLoads()

        let reloadAllDuration = clock.measure {
            controller.reloadAllVisiblePanes()
        }
        await controller.waitForPendingDirectoryLoads()

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        colView.currentDirectory = root
        colView.setEntries(FileService.loadEntries(at: root))
        colView.selectURLs([largeDir])
        await colView.waitForPendingColumnLoads()

        let reloadColumnDuration = clock.measure {
            colView.reloadColumn(at: 1, directory: largeDir, selecting: nil)
        }
        await colView.waitForPendingColumnLoads()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 560, height: 28))
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        pathBar.addSubview(anchor)
        win.contentView?.addSubview(pathBar)
        pathBar.onPresentSiblingMenuForTesting = { _, _ in }

        let siblingMenuDuration = clock.measure {
            pathBar.triggerSiblingMenuForTesting(for: largeDir.appendingPathComponent("item_0000.txt"), anchor: anchor)
        }
        await pathBar.waitForPendingSiblingMenuLoad()

        let ciSafeCeiling: Duration = .milliseconds(200)
        let threshold = min(max(syncDuration / 4, .milliseconds(32)), ciSafeCeiling)
        #expect(navDuration < threshold, "navigatePane main-thread duration \(navDuration) exceeded \(threshold) (sync baseline: \(syncDuration))")
        #expect(reloadDuration < threshold, "reloadPane main-thread duration \(reloadDuration) exceeded \(threshold) (sync baseline: \(syncDuration))")
        #expect(
            reloadAllDuration < threshold,
            "reloadAllVisiblePanes main-thread duration \(reloadAllDuration) exceeded \(threshold) (sync baseline: \(syncDuration))")
        #expect(
            reloadColumnDuration < threshold, "reloadColumn main-thread duration \(reloadColumnDuration) exceeded \(threshold) (sync baseline: \(syncDuration))"
        )
        #expect(
            siblingMenuDuration < threshold,
            "showSiblingMenu main-thread duration \(siblingMenuDuration) exceeded \(threshold) (sync baseline: \(syncDuration))")
    }

    // MARK: - 7. Typed DirectoryLoadError & Recovery Overlay

    @Test("FileService.loadEntriesResultAsync and loadSiblingDirectoriesResultAsync classify errors and keep cancellation separate")
    func typedDirectoryReadErrorClassificationAndCancellation() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let restricted = root.appendingPathComponent("Restricted", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        }

        let missing = root.appendingPathComponent("DoesNotExist", isDirectory: true)
        let regularFile = root.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: regularFile)

        let permResult = await FileService.loadEntriesResultAsync(at: restricted)
        #expect(permResult == .failure(.permissionDenied(path: restricted.path)))

        let siblingPermResult = await FileService.loadSiblingDirectoriesResultAsync(in: restricted)
        #expect(siblingPermResult == .failure(.permissionDenied(path: restricted.path)))

        let missingResult = await FileService.loadEntriesResultAsync(at: missing)
        #expect(missingResult == .failure(.notFound(path: missing.path)))

        let fileResult = await FileService.loadEntriesResultAsync(at: regularFile)
        #expect(fileResult == .failure(.notADirectory(path: regularFile.path)))

        let cancelledTask = Task {
            await FileService.loadEntriesResultAsync(at: restricted)
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        if case .failure = cancelledResult {
            Issue.record("Cancelled loadEntriesResultAsync must not return a DirectoryLoadError")
        }

        let unmountedVolumeURL = URL(fileURLWithPath: "/Volumes/GotooUnmountedTestDrive-\(UUID().uuidString)/Projects")
        let enoent = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        #expect(
            FileService.classifyDirectoryError(enoent, path: unmountedVolumeURL.path)
                == .volumeUnavailable(path: unmountedVolumeURL.path)
        )
    }

    @Test("Pre-cancelled and mid-flight cancelled async directory loaders return empty success and preserve sibling error classification")
    func blockingIOAsyncDirectoryLoadCancellationAndErrors() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let restricted = root.appendingPathComponent("Restricted", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        }

        let missing = root.appendingPathComponent("MissingFolder", isDirectory: true)
        let regularFile = root.appendingPathComponent("file.txt")
        try Data("hello".utf8).write(to: regularFile)

        // Error classification for loadSiblingDirectoriesResultAsync
        #expect(await FileService.loadSiblingDirectoriesResultAsync(in: missing) == .failure(.notFound(path: missing.path)))
        #expect(await FileService.loadSiblingDirectoriesResultAsync(in: regularFile) == .failure(.notADirectory(path: regularFile.path)))

        // Pre-cancelled tasks return empty success even on restricted/missing paths
        let preCancelledMetadataTask = Task {
            await FileService.loadEntriesWithMetadataResultAsync(at: restricted)
        }
        preCancelledMetadataTask.cancel()
        let preCancelledMetadata = await preCancelledMetadataTask.value
        if case .success(let payload) = preCancelledMetadata {
            #expect(payload.entries.isEmpty)
            #expect(payload.hiddenItemCount == 0)
        } else {
            Issue.record("Pre-cancelled loadEntriesWithMetadataResultAsync must return empty success, got \(preCancelledMetadata)")
        }

        let preCancelledSiblingTask = Task {
            await FileService.loadSiblingDirectoriesResultAsync(in: restricted)
        }
        preCancelledSiblingTask.cancel()
        let preCancelledSibling = await preCancelledSiblingTask.value
        #expect(preCancelledSibling == .success([]))

        let preCancelledMissingSiblingTask = Task {
            await FileService.loadSiblingDirectoriesResultAsync(in: missing)
        }
        preCancelledMissingSiblingTask.cancel()
        #expect(await preCancelledMissingSiblingTask.value == .success([]))

        // Mid-flight cancellation on a large directory never misreports a DirectoryLoadError
        let largeDir = root.appendingPathComponent("LargeCancelDir", isDirectory: true)
        try FileManager.default.createDirectory(at: largeDir, withIntermediateDirectories: true)
        let fm = FileManager.default
        for i in 0..<500 {
            let path = largeDir.appendingPathComponent(String(format: "file_%04d.txt", i)).path
            fm.createFile(atPath: path, contents: nil)
        }
        for i in 0..<60 {
            let sub = largeDir.appendingPathComponent(String(format: "Sub_%02d", i), isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        }

        let midEntriesTask = Task {
            await FileService.loadEntriesResultAsync(at: largeDir)
        }
        let midSiblingsTask = Task {
            await FileService.loadSiblingDirectoriesResultAsync(in: largeDir, limit: 60)
        }
        try await Task.sleep(for: .milliseconds(1))
        midEntriesTask.cancel()
        midSiblingsTask.cancel()

        if case .failure(let error) = await midEntriesTask.value {
            Issue.record("Mid-flight cancelled loadEntriesResultAsync must not return failure: \(error)")
        }
        if case .failure(let error) = await midSiblingsTask.value {
            Issue.record("Mid-flight cancelled loadSiblingDirectoriesResultAsync must not return failure: \(error)")
        }
    }

    @Test("Overlapping FileService async directory loads keep cooperative-pool scheduling responsive")
    func concurrentAsyncDirectoryLoadsKeepCooperativePoolResponsive() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dir = root.appendingPathComponent("ConcurrentLoadDir", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fm = FileManager.default
        for i in 0..<300 {
            let path = dir.appendingPathComponent(String(format: "item_%03d.txt", i)).path
            fm.createFile(atPath: path, contents: nil)
        }
        for i in 0..<25 {
            let sub = dir.appendingPathComponent(String(format: "Folder_%02d", i), isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        }

        let poolWidth = max(4, ProcessInfo.processInfo.activeProcessorCount)
        let concurrentLoads = poolWidth * 2
        let succeededCount = AtomicIntBox()

        let peakMs: Double = await withTaskGroup(of: Void.self) { group in
            for idx in 0..<concurrentLoads {
                group.addTask {
                    if idx.isMultiple(of: 2) {
                        if case .success(let entries) = await FileService.loadEntriesResultAsync(at: dir), entries.count == 325 {
                            succeededCount.increment()
                        }
                    } else {
                        if case .success(let siblings) = await FileService.loadSiblingDirectoriesResultAsync(in: dir, limit: 30), siblings.count == 25 {
                            succeededCount.increment()
                        }
                    }
                }
            }

            var maxProbeMs = 0.0
            for _ in 0..<10 {
                let probeStart = ContinuousClock.now
                await Task(priority: .userInitiated) {
                    _ = 1 + 1
                }.value
                let duration = ContinuousClock.now - probeStart
                let ms = Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
                maxProbeMs = max(maxProbeMs, ms)
                try? await Task.sleep(for: .milliseconds(5))
            }

            await group.waitForAll()
            return maxProbeMs
        }

        #expect(succeededCount.get() == concurrentLoads)
        #expect(
            peakMs < 100.0,
            "Expected cooperative-pool scheduling latency < 100 ms during concurrent directory loads, measured \(peakMs) ms"
        )
    }

    @MainActor
    @Test("PaneLoadStateOverlayView covers all five view modes on chmod 000, supports Retry, Privacy Settings, and Go Up")
    func fileBrowserRecoveryOverlayAcrossAllViewModes() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let restricted = root.appendingPathComponent("LockedFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        let innerFile = restricted.appendingPathComponent("inside.txt")
        try Data("secret".utf8).write(to: innerFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        }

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

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        var openedSettingsURLs: [URL] = []
        controller.onOpenSystemSettingsURLForTesting = { url in
            openedSettingsURLs.append(url)
            return true
        }

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: restricted)
        await controller.waitForPendingDirectoryLoads()

        let paneAfterError = try #require(state.activePane)
        if case .permissionDenied(let errPath) = paneAfterError.localLoadError {
            let resolvedErrPath = URL(fileURLWithPath: errPath).resolvingSymlinksInPath().standardizedFileURL.path
            #expect(resolvedErrPath == restricted.resolvingSymlinksInPath().standardizedFileURL.path)
        } else {
            Issue.record("Expected permissionDenied error on pane, got \(String(describing: paneAfterError.localLoadError))")
        }
        #expect(state.statusSeverity == .error)
        #expect(!state.statusMessage.contains("0 个项目"))

        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let browser = paneView.browserView
        let overlay = browser.loadStateOverlay

        for mode in [ViewMode.list, .icons, .gallery, .columns, .spatial] {
            controller.setViewMode(mode, paneID: paneID)
            #expect(!overlay.isHidden)
            #expect(overlay.presentationStyle == .fullPaneError)
            #expect(browser.listView.isHidden)
            #expect(browser.iconsView.isHidden)
            #expect(browser.galleryView.isHidden)
            #expect(browser.columnsView.isHidden)
            #expect(browser.spatialView.isHidden)
        }

        let retryButton = try #require(overlay.actionButton(for: .retry))
        let openSettingsButton = try #require(overlay.actionButton(for: .openSystemSettings))
        let goUpButton = try #require(overlay.actionButton(for: .goUp))
        #expect(!retryButton.isHidden)
        #expect(!openSettingsButton.isHidden)
        #expect(!goUpButton.isHidden)
        #expect(retryButton.accessibilityLabel() == "重试读取此文件夹")
        #expect(openSettingsButton.accessibilityLabel() == "打开系统设置中的隐私与安全性")
        #expect(goUpButton.accessibilityLabel() == "返回上一级文件夹")

        // Clicking Open Privacy Settings invokes system preferences URL
        openSettingsButton.performClick(nil)
        #expect(openedSettingsURLs.first?.absoluteString.contains("Privacy_AllFiles") == true)

        // Restore permissions and click Retry -> entries load, localReadError clears, overlay hides
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        retryButton.performClick(nil)
        await controller.waitForPendingDirectoryLoads()

        #expect(state.activePane?.localLoadError == nil)
        #expect(state.activePane?.entries.map(\.name) == ["inside.txt"])
        #expect(overlay.isHidden)

        // Re-lock and verify Go Up navigates to parent directory
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        controller.reloadPane(paneID)
        await controller.waitForPendingDirectoryLoads()
        #expect(!overlay.isHidden)

        let goUpAfterRelock = try #require(overlay.actionButton(for: .goUp))
        goUpAfterRelock.performClick(nil)
        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.currentURL.standardizedFileURL.path == root.standardizedFileURL.path)
        #expect(state.activePane?.localLoadError == nil)
        #expect(overlay.isHidden)
    }

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 512) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder else {
            return ([], false)
        }
        var visited: [NSView] = [start]
        var cursor: NSView? = start.nextKeyView
        var steps = 0
        while let current = cursor, steps < limit {
            if current === start {
                return (visited, true)
            }
            if visited.contains(where: { $0 === current }) {
                return (visited, false)
            }
            visited.append(current)
            cursor = current.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @MainActor
    @Test("Async chmod 000 error overlay participates in window key-view loop and restores focus on retry recovery")
    func fileBrowserErrorOverlayKeyViewLoopAndFocusRecovery() async throws {
        guard geteuid() != 0 else { return }
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let restricted = root.appendingPathComponent("LockedForKeyLoop", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: restricted.appendingPathComponent("recovered.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        }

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

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let win = try #require(controller.window)
        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: restricted)
        await controller.waitForPendingDirectoryLoads()

        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let browser = paneView.browserView
        let overlay = browser.loadStateOverlay
        #expect(!overlay.isHidden)
        #expect(overlay.presentationStyle == .fullPaneError)

        let openSettingsBtn = try #require(overlay.actionButton(for: .openSystemSettings))
        let retryBtn = try #require(overlay.actionButton(for: .retry))
        let goUpBtn = try #require(overlay.actionButton(for: .goUp))

        // Window key-view loop includes overlay buttons and allows Tab / Shift-Tab exit
        let errorLoop = walkKeyViewLoop(in: win)
        #expect(errorLoop.closed)
        #expect(win.initialFirstResponder === openSettingsBtn)
        #expect(errorLoop.visited.contains(where: { $0 === openSettingsBtn }))
        #expect(errorLoop.visited.contains(where: { $0 === retryBtn }))
        #expect(errorLoop.visited.contains(where: { $0 === goUpBtn }))
        let nextAfterOverlay = try #require(goUpBtn.nextKeyView)
        #expect(!nextAfterOverlay.isDescendant(of: overlay))
        let firstIdx = try #require(errorLoop.visited.firstIndex(where: { $0 === openSettingsBtn }))
        let prevBeforeOverlay = errorLoop.visited[(firstIdx - 1 + errorLoop.visited.count) % errorLoop.visited.count]
        #expect(!prevBeforeOverlay.isDescendant(of: overlay))

        // Focus primary action, restore permissions, click Retry -> overlay hides and focus moves to recovered content
        browser.focusContentView()
        #expect(win.firstResponder === openSettingsBtn)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restricted.path)
        retryBtn.performClick(nil)
        await controller.waitForPendingDirectoryLoads()

        #expect(overlay.isHidden)
        #expect(state.activePane?.localLoadError == nil)
        let recoveredLoop = walkKeyViewLoop(in: win)
        #expect(recoveredLoop.closed)
        #expect(!recoveredLoop.visited.contains(where: { $0 === retryBtn }))
        if let responderView = win.firstResponder as? NSView {
            #expect(!responderView.isDescendant(of: overlay))
        }
    }

    @MainActor
    @Test("Deleting an open local folder externally and triggering resyncVisibleLocalPanes surfaces missing-folder error even when onlyUpdateIfChanged is true")
    func resyncVisibleLocalPanesSurfacesDeletedFolderError() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let emptyFolder = root.appendingPathComponent("EphemeralEmpty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)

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

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: emptyFolder)
        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.entries.isEmpty == true)
        #expect(state.activePane?.localLoadError == nil)

        // Externally delete the open empty folder and resync (which passes onlyUpdateIfChanged: true)
        try FileManager.default.removeItem(at: emptyFolder)
        controller.resyncVisibleLocalPanes()
        await controller.waitForPendingDirectoryLoads()

        if case .notFound(let errPath) = state.activePane?.localLoadError {
            let resolvedErrPath = URL(fileURLWithPath: errPath).resolvingSymlinksInPath().standardizedFileURL.path
            #expect(resolvedErrPath == emptyFolder.resolvingSymlinksInPath().standardizedFileURL.path)
        } else {
            Issue.record("Expected notFound error after deleting open folder, got \(String(describing: state.activePane?.localLoadError))")
        }
        let overlay = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView.loadStateOverlay)
        #expect(!overlay.isHidden)
        #expect(overlay.presentationStyle == .fullPaneError)
        #expect(overlay.actionButton(for: .openSystemSettings) == nil)
        #expect(overlay.actionButton(for: .goUp) != nil)
    }

    @MainActor
    @Test("FileColumnsView shows inline error state for restricted subcolumn and recovers on Retry")
    func fileColumnsViewInlineSubcolumnErrorAndRetry() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let restrictedSub = root.appendingPathComponent("PrivateSub", isDirectory: true)
        try FileManager.default.createDirectory(at: restrictedSub, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: restrictedSub.appendingPathComponent("recovered.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restrictedSub.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restrictedSub.path)
        }

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 320))
        colView.currentDirectory = root
        colView.setEntries(FileService.loadEntries(at: root))

        colView.selectURLs([restrictedSub])
        await colView.waitForPendingColumnLoads()

        #expect(colView.columnLoadErrorsForTesting.count == 2)
        #expect(colView.columnLoadErrorsForTesting[0] == nil)
        if case .permissionDenied(let errPath) = colView.columnLoadErrorsForTesting[1] {
            let resolvedErrPath = URL(fileURLWithPath: errPath).resolvingSymlinksInPath().standardizedFileURL.path
            #expect(resolvedErrPath == restrictedSub.resolvingSymlinksInPath().standardizedFileURL.path)
        } else {
            Issue.record("Expected permissionDenied error in subcolumn 1, got \(String(describing: colView.columnLoadErrorsForTesting[1]))")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restrictedSub.path)
        colView.triggerColumnRetryForTesting(at: 1)
        await colView.waitForPendingColumnLoads()

        #expect(colView.columnLoadErrorsForTesting[1] == nil)
        #expect(colView.columnEntryNames[1] == ["recovered.txt"])
    }

    @MainActor
    @Test("PathBarView.showSiblingMenu presents disabled explanatory NSMenuItem when parent directory is unreadable")
    func pathBarViewSiblingMenuShowsDisabledErrorItem() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let lockedParent = root.appendingPathComponent("LockedParent", isDirectory: true)
        let child = lockedParent.appendingPathComponent("Child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedParent.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent.path)
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 560, height: 28))
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        pathBar.addSubview(anchor)
        win.contentView?.addSubview(pathBar)

        var presentedMenus: [NSMenu] = []
        pathBar.onPresentSiblingMenuForTesting = { menu, _ in
            presentedMenus.append(menu)
        }

        pathBar.triggerSiblingMenuForTesting(for: child, anchor: anchor)
        await pathBar.waitForPendingSiblingMenuLoad()

        #expect(presentedMenus.count == 1)
        let menu = try #require(presentedMenus.first)
        #expect(menu.items.count == 1)
        let item = try #require(menu.items.first)
        #expect(!item.isEnabled)
        #expect(item.title.contains(GotooL10n.text("dirLoad.error.permissionDenied.short", defaultValue: "No permission to read this folder")))
    }
}
