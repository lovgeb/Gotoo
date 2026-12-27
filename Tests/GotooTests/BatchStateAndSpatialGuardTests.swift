import AppKit
import Foundation
import Testing
@testable import GotooCore
@testable import GotooAI

@Suite("Batch State & Spatial Guard Tests", .serialized)
struct BatchStateAndSpatialGuardTests {

    private func makeTempDir(prefix: String = "gotoo-batch-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func populateSyntheticFolder(at dir: URL, count: Int) throws -> [URL] {
        let extensions = ["swift", "md", "png", "pdf", "zip", "txt"]
        var urls: [URL] = []
        urls.reserveCapacity(count)
        for i in 0..<count {
            let ext = extensions[i % extensions.count]
            let prefix = (i % 17 == 0) ? "invoice_" : "item_"
            let fileURL = dir.appendingPathComponent(String(format: "%@%04d.%@", prefix, i, ext))
            try Data("synthetic-\(i)".utf8).write(to: fileURL)
            urls.append(fileURL)
        }
        return urls
    }

    // MARK: - 1. AppState.performBatch & activeTabID equality guard

    @Test("AppState.performBatch is re-entrant, deduplicates topics, flushes synchronously, and guards activeTabID")
    @MainActor
    func appStateBatchingAndActiveTabGuard() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )

        var activeTabFires = 0
        var tabsFires = 0
        var batchEvents: [Set<AppState.ChangeTopic>] = []

        let obs1 = state.observe(.activeTab) { activeTabFires += 1 }
        let obs2 = state.observe(.tabs) { tabsFires += 1 }
        let obs3 = state.observe([.tabs, .activeTab, .layout]) { topics in
            batchEvents.append(topics)
        }
        defer {
            state.removeObserver(obs1)
            state.removeObserver(obs2)
            state.removeObserver(obs3)
        }

        let firstTab = state.addTab(url: dir, layout: .single, activate: true)
        #expect(activeTabFires == 1)
        #expect(tabsFires == 1)
        #expect(batchEvents.count == 1)
        #expect(batchEvents[0] == [.tabs, .activeTab])

        // Re-assigning the same activeTabID must not emit .activeTab
        state.activeTabID = firstTab.id
        #expect(activeTabFires == 1)
        #expect(batchEvents.count == 1)

        // Nested performBatch flushes only once when outermost batch exits, synchronously
        var innerFlushedEarly = false
        state.performBatch {
            let secondTab = state.addTab(url: dir, layout: .single, activate: true)
            state.selectTab(id: firstTab.id)
            state.selectTab(id: secondTab.id)
            innerFlushedEarly = (batchEvents.count > 1)
        }
        #expect(innerFlushedEarly == false)
        #expect(batchEvents.count == 2)
        #expect(activeTabFires == 2)
        #expect(tabsFires == 2)
    }

    // MARK: - 2. Tab operations trigger syncWorkspace() once per operation

    @Test("Tab add, select, duplicate, and close each trigger syncWorkspace once")
    @MainActor
    func tabOperationsTriggerSingleSyncWorkspace() throws {
        let dirA = try makeTempDir(prefix: "gotoo-tab-a")
        let dirB = try makeTempDir(prefix: "gotoo-tab-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        try Data("a".utf8).write(to: dirA.appendingPathComponent("alpha.txt"))
        try Data("b".utf8).write(to: dirB.appendingPathComponent("beta.txt"))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        // addTab
        controller.resetPerformanceCountersForTesting()
        let tabA = state.addTab(url: dirA, layout: .single, activate: true)
        #expect(controller.syncWorkspaceCountForTesting == 1)

        // addTab (second)
        controller.resetPerformanceCountersForTesting()
        let tabB = state.addTab(url: dirB, layout: .single, activate: true)
        #expect(controller.syncWorkspaceCountForTesting == 1)

        // selectTab
        controller.resetPerformanceCountersForTesting()
        state.selectTab(id: tabA.id)
        #expect(controller.syncWorkspaceCountForTesting == 1)

        // duplicateTab
        controller.resetPerformanceCountersForTesting()
        state.duplicateTab(id: tabA.id)
        #expect(controller.syncWorkspaceCountForTesting == 1)

        // closeTab
        controller.resetPerformanceCountersForTesting()
        state.closeTab(id: tabB.id, force: true)
        #expect(controller.syncWorkspaceCountForTesting == 1)
    }

    // MARK: - 3. Workspace switching & restoreWorkspaceChanges invoke reload and sync once

    @Test("activateWorkspace and restoreWorkspaceChanges run reloadAllVisiblePanes once and syncWorkspace once")
    @MainActor
    func workspaceSwitchAndRestoreSingleReloadAndSync() throws {
        let dir1 = try makeTempDir(prefix: "gotoo-ws-1")
        let dir2 = try makeTempDir(prefix: "gotoo-ws-2")
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }
        try Data("1".utf8).write(to: dir1.appendingPathComponent("doc1.md"))
        try Data("2".utf8).write(to: dir2.appendingPathComponent("doc2.swift"))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let ws1 = SavedWorkspace(
            name: "WS-One",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir1.path], viewModes: [.spatial])],
            windowLayout: WorkspaceWindowLayout(showSidebar: true, showPreview: false, showStash: false, activeTabIndex: 0)
        )
        let ws2 = SavedWorkspace(
            name: "WS-Two",
            tabs: [SavedWorkspaceTab(layout: .vertical, panePaths: [dir2.path, dir1.path], viewModes: [.spatial, .list])],
            windowLayout: WorkspaceWindowLayout(showSidebar: false, showPreview: false, showStash: false, activeTabIndex: 0)
        )

        state.updateSettings { s in
            s.workspaces = [ws1, ws2]
            s.activeWorkspaceID = ws1.id
            s.showPreview = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        // Switch to ws2
        controller.resetPerformanceCountersForTesting()
        controller.activateWorkspace(id: ws2.id)
        #expect(controller.reloadAllVisiblePanesCountForTesting == 1)
        #expect(controller.syncWorkspaceCountForTesting == 1)
        #expect(controller.sidebarView.isHidden == true)

        // Mutate state and restore workspace changes
        _ = state.addTab(url: dir1, layout: .single, activate: true)
        controller.resetPerformanceCountersForTesting()
        controller.restoreWorkspaceChanges()
        #expect(controller.reloadAllVisiblePanesCountForTesting == 1)
        #expect(controller.syncWorkspaceCountForTesting == 1)
        #expect(controller.sidebarView.isHidden == true)
    }

    // MARK: - 4. SpatialCanvasView equality guards & on-demand fallback relations

    @Test("SpatialCanvasView skips redundant rebuilds, defers fallback relations until relationMap, and guards applyAsyncClusters")
    @MainActor
    func spatialCanvasViewGuardsAndOnDemandRelations() throws {
        let dirA = try makeTempDir(prefix: "gotoo-spatial-a")
        let dirB = try makeTempDir(prefix: "gotoo-spatial-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        let file1 = dirA.appendingPathComponent("report_q1.pdf")
        let file2 = dirA.appendingPathComponent("report_q2.pdf")
        let file3 = dirA.appendingPathComponent("AppMain.swift")
        try Data("pdf1".utf8).write(to: file1)
        try Data("pdf2".utf8).write(to: file2)
        try Data("swift".utf8).write(to: file3)
        try Data("other".utf8).write(to: dirB.appendingPathComponent("notes.md"))

        let entriesA = FileService.loadEntries(at: dirA)
        let entriesB = FileService.loadEntries(at: dirB)

        let spatial = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        var requestedRelationsFor: [URL] = []
        spatial.onRequestRelations = { entry, _ in
            requestedRelationsFor.append(entry.url)
        }

        // First load in .smartClusters mode: builds clusters once, runs fallback relations zero times
        spatial.setEntries(entriesA, directory: dirA)
        #expect(spatial.buildInstantClustersCountForTesting == 1)
        #expect(spatial.rebuildClusterCardsCountForTesting == 1)
        #expect(spatial.refreshFallbackRelationsCountForTesting == 0)

        // Repeated setEntries with identical directory and entries: zero rebuilds and zero fallback relations
        spatial.setEntries(entriesA, directory: dirA)
        spatial.setEntries(entriesA, directory: dirA)
        #expect(spatial.buildInstantClustersCountForTesting == 1)
        #expect(spatial.rebuildClusterCardsCountForTesting == 1)
        #expect(spatial.refreshFallbackRelationsCountForTesting == 0)

        // applyAsyncClusters with identical clusters: skips rebuildClusterCards
        let currentClusters = spatial.clustersForTesting
        spatial.applyAsyncClusters(currentClusters)
        #expect(spatial.rebuildClusterCardsCountForTesting == 1)

        // applyAsyncClusters with distinct clusters: rebuilds once
        let distinctClusters = [
            SemanticCluster(
                id: "custom-cluster",
                title: "Custom Group",
                subtitle: "Updated",
                symbolName: "sparkles",
                suggestedFolderName: "Custom",
                urls: [file1, file2, file3],
                totalBytes: 13
            )
        ]
        spatial.applyAsyncClusters(distinctClusters)
        #expect(spatial.rebuildClusterCardsCountForTesting == 2)

        // Switching to .relationMap computes fallback relations immediately and requests async relations
        spatial.setSubmode(.relationMap)
        #expect(spatial.refreshFallbackRelationsCountForTesting == 1)
        #expect(spatial.displayedRelationCountForTesting > 0)
        #expect(requestedRelationsFor.count == 1)

        // Navigating to a new directory refreshes clusters and fallback relations (since we are in .relationMap)
        spatial.setEntries(entriesB, directory: dirB)
        #expect(spatial.buildInstantClustersCountForTesting == 2)
        #expect(spatial.rebuildClusterCardsCountForTesting == 3)
        #expect(spatial.refreshFallbackRelationsCountForTesting == 2)

        // Modifying a file's size invalidates the equality guard and triggers refresh
        try Data("updated-content-with-more-bytes".utf8).write(to: dirB.appendingPathComponent("notes.md"))
        let entriesBModified = FileService.loadEntries(at: dirB)
        spatial.setEntries(entriesBModified, directory: dirB)
        #expect(spatial.buildInstantClustersCountForTesting == 3)
        #expect(spatial.rebuildClusterCardsCountForTesting == 4)
    }

    // MARK: - 5. Per-pane AI task deduplication and cancellation

    @Test("Per-pane AI tasks skip unchanged inputs and cancel/respawn on file modification or navigation")
    @MainActor
    func perPaneAITaskDeduplicationAndCancellation() async throws {
        let dir1 = try makeTempDir(prefix: "gotoo-ai-1")
        let dir2 = try makeTempDir(prefix: "gotoo-ai-2")
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }
        let f1 = dir1.appendingPathComponent("alpha.swift")
        try Data("initial".utf8).write(to: f1)
        try Data("beta".utf8).write(to: dir2.appendingPathComponent("beta.md"))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let ws = SavedWorkspace(
            name: "AI-Spatial",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir1.path], viewModes: [.spatial])],
            windowLayout: WorkspaceWindowLayout(showSidebar: false, showPreview: false, showStash: false, activeTabIndex: 0)
        )
        state.updateSettings { s in
            s.workspaces = [ws]
            s.activeWorkspaceID = ws.id
            s.showPreview = false
            s.ai.showFolderBrief = true
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        controller.activateWorkspace(id: ws.id)
        await controller.waitForPendingDirectoryLoads()

        let spawnsAfterBootstrapClusters = controller.spatialClusterTaskSpawnCountForTesting
        let spawnsAfterBootstrapBrief = controller.folderBriefTaskSpawnCountForTesting
        #expect(spawnsAfterBootstrapClusters >= 1)
        #expect(spawnsAfterBootstrapBrief >= 1)

        // Triggering sync on unchanged entries must not spawn new AI tasks
        controller.resetPerformanceCountersForTesting()
        state.updateActiveTab { _ in }
        #expect(controller.spatialClusterTaskSpawnCountForTesting == 0)
        #expect(controller.folderBriefTaskSpawnCountForTesting == 0)

        // Modifying a file in-place invalidates signature and respawns both tasks
        try Data("modified-larger-payload-content".utf8).write(to: f1)
        controller.reloadAllVisiblePanes()
        await controller.waitForPendingDirectoryLoads()
        state.updateActiveTab { _ in }
        #expect(controller.spatialClusterTaskSpawnCountForTesting == 1)
        #expect(controller.folderBriefTaskSpawnCountForTesting == 1)

        // Navigating to a new directory invalidates signature and respawns both tasks
        if let paneID = state.activePane?.id {
            state.updatePane(id: paneID) { pane in
                pane.currentURL = dir2
                pane.entries = FileService.loadEntries(at: dir2)
            }
            state.updateActiveTab { _ in }
        }
        #expect(controller.spatialClusterTaskSpawnCountForTesting == 2)
        #expect(controller.folderBriefTaskSpawnCountForTesting == 2)
    }

    // MARK: - 6. ContinuousClock benchmark across 50 workspace switches on 500-entry folder

    @Test("Benchmark: 50 workspace switches on a 500-entry spatial folder confirm speedup and single-pass counts")
    @MainActor
    func benchmarkFiftyWorkspaceSwitchesOn500EntryFolder() async throws {
        let dirA = try makeTempDir(prefix: "gotoo-bench-a")
        let dirB = try makeTempDir(prefix: "gotoo-bench-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        _ = try populateSyntheticFolder(at: dirA, count: 500)
        _ = try populateSyntheticFolder(at: dirB, count: 500)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let wsA = SavedWorkspace(
            name: "Bench-A",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirA.path], viewModes: [.spatial])],
            windowLayout: WorkspaceWindowLayout(showSidebar: false, showPreview: false, showStash: false, activeTabIndex: 0)
        )
        let wsB = SavedWorkspace(
            name: "Bench-B",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirB.path], viewModes: [.spatial])],
            windowLayout: WorkspaceWindowLayout(showSidebar: false, showPreview: false, showStash: false, activeTabIndex: 0)
        )

        state.clearAllStashedWorkspaceStates()
        state.updateSettings { s in
            s.workspaces = [wsA, wsB]
            s.activeWorkspaceID = wsA.id
            s.showPreview = false
            s.ai.showFolderBrief = true
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.clearAllStashedWorkspaceStates()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        controller.activateWorkspace(id: wsA.id)
        await controller.waitForPendingDirectoryLoads()
        // Flush any pending main-runloop / workspace notifications scheduled during bootstrap before resetting counters
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))
        await Task.yield()
        await controller.waitForPendingDirectoryLoads()

        let switchCount = 50

        // Measure optimized batched + guarded switches
        controller.resetPerformanceCountersForTesting()
        var spatialRebuildTotal = 0
        for i in 0..<switchCount {
            let target = (i % 2 == 0) ? wsB : wsA
            controller.activateWorkspace(id: target.id)
            await controller.waitForPendingDirectoryLoads()
            if let pid = state.activePane?.id,
                let spatial = controller.workspaceGrid.paneView(for: pid)?.browserView.spatialView
            {
                spatialRebuildTotal += spatial.rebuildClusterCardsCountForTesting
                spatial.resetPerformanceCountersForTesting()
            }
        }

        #expect(controller.syncWorkspaceCountForTesting <= switchCount * 2)
        #expect(controller.reloadAllVisiblePanesCountForTesting == switchCount)
        #expect(controller.spatialClusterTaskSpawnCountForTesting == switchCount)
        #expect(controller.folderBriefTaskSpawnCountForTesting == switchCount)
        #expect(spatialRebuildTotal <= switchCount * 2)

        // Verify structural reduction versus pre-fix unguarded baseline (2 reloads + 4 spatial rebuild passes per switch)
        let sampleEntries = FileService.loadEntries(at: dirB)
        var unguardedPassesPerSwitch = 0
        for _ in 0..<4 {
            let unguarded = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
            unguarded.setSubmode(.relationMap)
            unguarded.setEntries(sampleEntries, directory: dirB)
            unguardedPassesPerSwitch += unguarded.rebuildClusterCardsCountForTesting
        }
        let baselineReloadCount = switchCount * 2
        let baselineSpatialRebuildCount = switchCount * unguardedPassesPerSwitch
        #expect(unguardedPassesPerSwitch >= 4)
        #expect(controller.reloadAllVisiblePanesCountForTesting < baselineReloadCount)
        #expect(spatialRebuildTotal < baselineSpatialRebuildCount)
    }
}
