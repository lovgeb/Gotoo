import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Multi-Window Remote Session Lifecycle & Callback Routing", .serialized)
@MainActor
struct MultiWindowRemoteSessionLifecycleTests {

    private func makeIsolatedState(name: String) throws -> (state: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-mw-remote-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var settings = UserSettings()
        settings.themePreset = .classic
        settings.appearanceMode = .light
        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
        return (state, dir)
    }

    private func makeController(state: AppState, folderURL: URL) -> MainWindowController {
        if state.tabs.isEmpty {
            state.addTab(url: folderURL, activate: true)
        }
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        return controller
    }

    private func closeController(_ controller: MainWindowController) {
        while let ghostWin = controller.currentGhostDiffWindow?.window {
            ghostWin.close()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        controller.window?.orderOut(nil)
    }

    private func registerCachedRemoteEditSession(
        paneID: UUID,
        server: ServerConnectionConfig,
        remotePath: String,
        filename: String,
        initialContents: String
    ) throws -> (url: URL, session: RemoteEditSession) {
        let key = RemotePreviewCache.CacheKey(
            sourceID: server.id.uuidString,
            remotePath: remotePath,
            modificationTimestampMs: 1_700_000_000_000,
            fileSize: Int64(initialContents.utf8.count)
        )
        let cachedURL = RemotePreviewCache.shared.allocateDestinationURL(
            for: key,
            filename: filename,
            sessionID: paneID
        )
        try FileManager.default.createDirectory(
            at: cachedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(initialContents.utf8).write(to: cachedURL)
        RemotePreviewCache.shared.commitMaterializedFile(key: key, fileURL: cachedURL, sessionID: paneID)

        let session = RemoteEditSession(
            paneID: paneID,
            localURL: cachedURL,
            displayName: filename,
            target: .sftp(config: server, remotePath: remotePath, password: nil, tailscaleRoute: nil),
            isCachedInRemotePreviewCache: true
        )
        RemoteEditSessionWatcher.shared.register(session: session)
        return (cachedURL, session)
    }

    @Test("Opening and closing a second window preserves Window 1 watchers, cache, and save-back routing; closing final window cleans all tracked panes")
    func multiWindowOpenCloseAndSaveBackLifecycle() async throws {
        _ = NSApplication.shared
        let manager = GotooWindowManager.shared
        let origFocusedState = AppState.focusedWindowState
        let origResolver = FileDragDrop.transientServerResolver
        let origSaveDetected = RemoteEditSessionWatcher.shared.onSaveDetected
        let origExternalPlan = SystemIntegrationService.shared.onIncomingExternalPlan
        let existingTaskIDs = Set(TaskQueue.shared.tasks.map(\.id))

        manager.resetForTesting()
        RemoteEditSessionWatcher.shared.stopAll()
        RemotePreviewCache.shared.clearAll()

        let (state1, dir1) = try makeIsolatedState(name: "win1")
        let (state2, dir2) = try makeIsolatedState(name: "win2")
        let controller1 = makeController(state: state1, folderURL: dir1)
        var controller2: MainWindowController?

        defer {
            if let c2 = controller2 {
                closeController(c2)
            }
            closeController(controller1)
            for task in TaskQueue.shared.tasks where !existingTaskIDs.contains(task.id) {
                TaskQueue.shared.cancel(task)
            }
            TaskQueue.shared.clearFinished()
            RemoteEditSessionWatcher.shared.stopAll()
            RemotePreviewCache.shared.clearAll()
            manager.resetForTesting()
            AppState.focusedWindowState = origFocusedState
            FileDragDrop.transientServerResolver = origResolver
            RemoteEditSessionWatcher.shared.onSaveDetected = origSaveDetected
            SystemIntegrationService.shared.onIncomingExternalPlan = origExternalPlan
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let pane1ID = try #require(state1.activePane?.id)
        let server1 = ServerConnectionConfig(
            name: "Win1 SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 1,
            username: "tester"
        )
        let (file1URL, _) = try registerCachedRemoteEditSession(
            paneID: pane1ID,
            server: server1,
            remotePath: "/srv/win1.txt",
            filename: "win1.txt",
            initialContents: "v1"
        )
        #expect(RemoteEditSessionWatcher.shared.isWatching(url: file1URL))
        #expect(FileManager.default.fileExists(atPath: file1URL.path))

        // 1. Opening and bootstrapping Window 2 triggers syncWorkspace() -> pruneClosedRemoteSessions()
        //    and must keep Window 1's watcher and cached file intact.
        let win2 = makeController(state: state2, folderURL: dir2)
        controller2 = win2
        win2.bootstrap()

        #expect(RemoteEditSessionWatcher.shared.isWatching(url: file1URL))
        #expect(RemotePreviewCache.shared.isPinned(fileURL: file1URL))
        #expect(FileManager.default.fileExists(atPath: file1URL.path))

        // Register a second remote edit session owned by Window 2.
        let pane2ID = try #require(state2.activePane?.id)
        let server2 = ServerConnectionConfig(
            name: "Win2 SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 1,
            username: "tester"
        )
        let (file2URL, _) = try registerCachedRemoteEditSession(
            paneID: pane2ID,
            server: server2,
            remotePath: "/srv/win2.txt",
            filename: "win2.txt",
            initialContents: "win2-v1"
        )
        #expect(RemoteEditSessionWatcher.shared.isWatching(url: file2URL))

        // 2. Closing Window 2 must clean only Window 2's pane while keeping Window 1's session intact.
        closeController(win2)
        controller2 = nil
        RemotePreviewCache.shared.waitForPendingCleanups()

        #expect(!RemoteEditSessionWatcher.shared.isWatching(url: file2URL))
        #expect(!RemoteEditSessionWatcher.shared.trackedPaneIDs.contains(pane2ID))
        #expect(!RemotePreviewCache.shared.trackedSessionIDs.contains(pane2ID))
        #expect(!FileManager.default.fileExists(atPath: file2URL.path))

        #expect(RemoteEditSessionWatcher.shared.isWatching(url: file1URL))
        #expect(RemotePreviewCache.shared.isPinned(fileURL: file1URL))
        #expect(FileManager.default.fileExists(atPath: file1URL.path))

        // 3. Saving Window 1's edited file after Window 2 closes must invoke handleRemoteEditSaved(_:)
        //    on Window 1 and enqueue an upload task.
        var savedSessionsOnWin1: [RemoteEditSession] = []
        controller1.onRemoteEditSavedObservedForTesting = { session in
            savedSessionsOnWin1.append(session)
        }

        try await Task.sleep(for: .milliseconds(60))
        try Data("v2-updated-after-win2-close".utf8).write(to: file1URL, options: [])
        for _ in 0..<40 where savedSessionsOnWin1.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(savedSessionsOnWin1.count == 1)
        #expect(savedSessionsOnWin1.first?.paneID == pane1ID)
        let enqueuedUpload = TaskQueue.shared.tasks.first {
            !existingTaskIDs.contains($0.id) && $0.kind == .upload && $0.title == "自动回传 win1.txt"
        }
        #expect(enqueuedUpload != nil)
        if let enqueuedUpload {
            TaskQueue.shared.cancel(enqueuedUpload)
            let deadline = Date().addingTimeInterval(2.0)
            while enqueuedUpload.state.isActive && Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            TaskQueue.shared.clearFinished()
        }

        // 4. Closing the final open window leaves zero tracked pane IDs in watcher and preview cache.
        closeController(controller1)
        RemotePreviewCache.shared.waitForPendingCleanups()
        #expect(RemoteEditSessionWatcher.shared.trackedPaneIDs.isEmpty)
        #expect(RemotePreviewCache.shared.trackedSessionIDs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file1URL.path))
    }

    @Test("Detaching a remote tab into a new window preserves its watcher and routes save-back to the new window")
    func detachedRemoteTabRoutesSaveBackToNewWindow() async throws {
        _ = NSApplication.shared
        let manager = GotooWindowManager.shared
        let origFocusedState = AppState.focusedWindowState
        let origResolver = FileDragDrop.transientServerResolver
        let origSaveDetected = RemoteEditSessionWatcher.shared.onSaveDetected
        let origExternalPlan = SystemIntegrationService.shared.onIncomingExternalPlan
        let existingTaskIDs = Set(TaskQueue.shared.tasks.map(\.id))

        manager.resetForTesting()
        RemoteEditSessionWatcher.shared.stopAll()
        RemotePreviewCache.shared.clearAll()

        let (state1, dir1) = try makeIsolatedState(name: "detach-src")
        state1.addTab(url: dir1, activate: true)
        let secondTab = state1.addTab(url: dir1, activate: true)
        let detachedPaneID = try #require(secondTab.activePane?.id)

        let controller1 = makeController(state: state1, folderURL: dir1)
        var detachedController: MainWindowController?

        defer {
            if let detachedController {
                closeController(detachedController)
            }
            closeController(controller1)
            for task in TaskQueue.shared.tasks where !existingTaskIDs.contains(task.id) {
                TaskQueue.shared.cancel(task)
            }
            TaskQueue.shared.clearFinished()
            RemoteEditSessionWatcher.shared.stopAll()
            RemotePreviewCache.shared.clearAll()
            manager.resetForTesting()
            AppState.focusedWindowState = origFocusedState
            FileDragDrop.transientServerResolver = origResolver
            RemoteEditSessionWatcher.shared.onSaveDetected = origSaveDetected
            SystemIntegrationService.shared.onIncomingExternalPlan = origExternalPlan
            try? FileManager.default.removeItem(at: dir1)
        }

        let server = ServerConnectionConfig(
            name: "Detach SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 1,
            username: "tester"
        )
        let (fileURL, _) = try registerCachedRemoteEditSession(
            paneID: detachedPaneID,
            server: server,
            remotePath: "/srv/detached.txt",
            filename: "detached.txt",
            initialContents: "before-detach"
        )
        #expect(RemoteEditSessionWatcher.shared.isWatching(url: fileURL))

        // Extract the remote tab from Window 1 and create a new window for it.
        let extractedTab = try #require(state1.extractTab(id: secondTab.id))
        let newWindow = manager.createWindow(withExtractedTab: extractedTab, parent: state1)
        newWindow.previewPanel.disableLiveQuickLookView = true
        detachedController = newWindow

        // Pruning after tab detach must keep the watcher and cached file alive.
        manager.pruneClosedRemoteSessions()
        #expect(RemoteEditSessionWatcher.shared.isWatching(url: fileURL))
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(manager.controller(containingPaneID: detachedPaneID) === newWindow)

        var savedOnOriginalCount = 0
        var savedOnDetached: [RemoteEditSession] = []
        controller1.onRemoteEditSavedObservedForTesting = { _ in
            savedOnOriginalCount += 1
        }
        newWindow.onRemoteEditSavedObservedForTesting = { session in
            savedOnDetached.append(session)
        }

        try await Task.sleep(for: .milliseconds(60))
        try Data("after-detach-save".utf8).write(to: fileURL, options: [])
        for _ in 0..<40 where savedOnDetached.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(savedOnOriginalCount == 0)
        #expect(savedOnDetached.count == 1)
        #expect(savedOnDetached.first?.paneID == detachedPaneID)
    }

    @Test("Transient remote drag resolution survives closing Window 2 and falls back from activeController to remaining controllers")
    func transientServerResolverAcrossWindowsAndAfterClose() throws {
        _ = NSApplication.shared
        let manager = GotooWindowManager.shared
        let origFocusedState = AppState.focusedWindowState
        let origResolver = FileDragDrop.transientServerResolver
        let origSaveDetected = RemoteEditSessionWatcher.shared.onSaveDetected
        let origExternalPlan = SystemIntegrationService.shared.onIncomingExternalPlan

        manager.resetForTesting()

        let (state1, dir1) = try makeIsolatedState(name: "drag-win1")
        let (state2, dir2) = try makeIsolatedState(name: "drag-win2")
        let controller1 = makeController(state: state1, folderURL: dir1)
        var controller2: MainWindowController? = makeController(state: state2, folderURL: dir2)

        defer {
            if let c2 = controller2 {
                closeController(c2)
            }
            closeController(controller1)
            manager.resetForTesting()
            AppState.focusedWindowState = origFocusedState
            FileDragDrop.transientServerResolver = origResolver
            RemoteEditSessionWatcher.shared.onSaveDetected = origSaveDetected
            SystemIntegrationService.shared.onIncomingExternalPlan = origExternalPlan
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let transientServer = ServerConnectionConfig(
            name: "Transient SFTP",
            kind: .sftp,
            host: "transient.example.internal",
            port: 2222,
            username: "ops"
        )
        let remoteURL = try #require(NetworkService.buildSFTPURL(config: transientServer, remotePath: "/tmp/bundle.tar.gz"))
        let remoteEntry = FileEntry(url: remoteURL, name: "bundle.tar.gz", isDirectory: false, fileSize: 1024, isRemote: true)

        controller1.registerTransientServerForTesting(transientServer)
        let pane1ID = try #require(state1.activePane?.id)
        state1.updatePane(id: pane1ID) { pane in
            pane.activeServerID = transientServer.id
            pane.entries = [remoteEntry]
        }

        // Focus Window 2 (which has no transient server): resolver checks activeController (Window 2)
        // first, then falls back to Window 1.
        AppState.focusedWindowState = state2
        let resolvedWhileWin2Active = FileDragDrop.resolveServerConfig(for: remoteEntry)
        #expect(resolvedWhileWin2Active?.id == transientServer.id)

        // Closing Window 2 must NOT nil out FileDragDrop.transientServerResolver.
        if let c2 = controller2 {
            closeController(c2)
            controller2 = nil
        }

        let resolvedAfterWin2Close = FileDragDrop.resolveServerConfig(for: remoteEntry)
        #expect(resolvedAfterWin2Close?.id == transientServer.id)
    }

    @Test("External MCP plan routes to surviving Window 1 after Window 2 closes")
    func externalMCPPlanRoutesToSurvivingWindowAfterClose() throws {
        _ = NSApplication.shared
        let manager = GotooWindowManager.shared
        let origFocusedState = AppState.focusedWindowState
        let origResolver = FileDragDrop.transientServerResolver
        let origSaveDetected = RemoteEditSessionWatcher.shared.onSaveDetected
        let origExternalPlan = SystemIntegrationService.shared.onIncomingExternalPlan

        manager.resetForTesting()

        let (state1, dir1) = try makeIsolatedState(name: "mcp-win1")
        state1.updateSettings { $0.ai.indexedRoots = [dir1.path] }
        let (state2, dir2) = try makeIsolatedState(name: "mcp-win2")
        let controller1 = makeController(state: state1, folderURL: dir1)
        var controller2: MainWindowController? = makeController(state: state2, folderURL: dir2)

        defer {
            if let c2 = controller2 {
                closeController(c2)
            }
            closeController(controller1)
            manager.resetForTesting()
            AppState.focusedWindowState = origFocusedState
            FileDragDrop.transientServerResolver = origResolver
            RemoteEditSessionWatcher.shared.onSaveDetected = origSaveDetected
            SystemIntegrationService.shared.onIncomingExternalPlan = origExternalPlan
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        // Close Window 2 (the newest window) and deliver an incoming external AI plan.
        if let c2 = controller2 {
            closeController(c2)
            controller2 = nil
        }

        let sourceFile = dir1.appendingPathComponent("note.txt")
        let destDir = dir1.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: sourceFile)

        let plan = AIActionPlan(
            origin: .mcpAgent(clientName: "TestMCP"),
            title: "Organize Note",
            summary: "Move note to Archive",
            operations: [
                AIFileOperation(
                    kind: .move,
                    sourceURL: sourceFile,
                    destinationURL: destDir.appendingPathComponent("note.txt"),
                    rationale: "Archive note"
                )
            ]
        )

        let callback = try #require(SystemIntegrationService.shared.onIncomingExternalPlan)
        callback(plan)

        let ghostWindow = try #require(controller1.currentGhostDiffWindow?.window)
        #expect(ghostWindow.title.contains(PlanOrigin.mcpAgent(clientName: "TestMCP").displayTitle))
    }
}
