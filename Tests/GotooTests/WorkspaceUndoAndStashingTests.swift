import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Workspace Undo and Automatic Tab Stashing Tests", .serialized)
@MainActor
struct WorkspaceUndoAndStashingTests {

    private func makeIsolatedState(name: String) -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var settings = UserSettings()
        settings.themePreset = .classic
        settings.appearanceMode = .light
        settings.showSidebar = true
        settings.showPreview = true
        return AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeController(state: AppState) -> MainWindowController {
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        controller.bootstrap()
        return controller
    }

    @Test("Deleting an active workspace via MainWindowController posts Undo status and restores at original index")
    func deleteActiveWorkspaceUndoRestoresIndexAndSelection() throws {
        let dirA = try makeTempDir(prefix: "ws-del-a")
        let dirB = try makeTempDir(prefix: "ws-del-b")
        let dirC = try makeTempDir(prefix: "ws-del-c")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: dirC)
        }

        let state = makeIsolatedState(name: "ws-delete-active-undo")
        let wsA = SavedWorkspace(name: "Alpha", tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirA.path])])
        let wsB = SavedWorkspace(name: "Beta", tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirB.path])])
        let wsC = SavedWorkspace(name: "Gamma", tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirC.path])])
        state.updateSettings { s in
            s.workspaces = [wsA, wsB, wsC]
            s.activeWorkspaceID = wsB.id
        }

        let controller = makeController(state: state)
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        #expect(controller.deleteWorkspace(id: wsB.id) == true)
        #expect(state.settings.workspaces.map(\.id) == [wsA.id, wsC.id])
        #expect(state.settings.activeWorkspaceID == nil)
        #expect(state.lastDeletedWorkspaceUndo?.workspace.id == wsB.id)
        #expect(state.lastDeletedWorkspaceUndo?.originalIndex == 1)
        #expect(state.lastDeletedWorkspaceUndo?.wasActive == true)
        #expect(state.statusAction != nil)

        let undoAction = try #require(state.statusAction)
        undoAction.handler()

        #expect(state.settings.workspaces.map(\.id) == [wsA.id, wsB.id, wsC.id])
        #expect(state.settings.activeWorkspaceID == wsB.id)
        #expect(state.lastDeletedWorkspaceUndo == nil)
        #expect(state.sidebarNodes.flatMap(\.children).contains(where: { $0.workspaceID == wsB.id }))
    }

    @Test("Sidebar and workspace popover delete callbacks route through MainWindowController undo flow")
    func sidebarAndPopoverDeleteCallbacksSupportUndo() throws {
        let dirA = try makeTempDir(prefix: "ws-cb-a")
        let dirB = try makeTempDir(prefix: "ws-cb-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let state = makeIsolatedState(name: "ws-delete-callbacks")
        let wsA = SavedWorkspace(name: "ActiveWS", tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirA.path])])
        let wsB = SavedWorkspace(name: "InactiveWS", tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirB.path])])
        state.updateSettings { s in
            s.workspaces = [wsA, wsB]
            s.activeWorkspaceID = wsA.id
        }

        let controller = makeController(state: state)
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        // Sidebar context menu callback deletes inactive workspace without clearing activeWorkspaceID
        controller.sidebarView.onDeleteWorkspace?(wsB.id)
        #expect(state.settings.workspaces.map(\.id) == [wsA.id])
        #expect(state.settings.activeWorkspaceID == wsA.id)
        let sidebarUndo = try #require(state.statusAction)
        sidebarUndo.handler()
        #expect(state.settings.workspaces.map(\.id) == [wsA.id, wsB.id])
        #expect(state.settings.activeWorkspaceID == wsA.id)

        // Popover callback also routes through MainWindowController.deleteWorkspace(id:)
        let popover = controller.ensureWorkspacePopoverForTesting()
        popover.onDeleteWorkspace?(wsA.id)
        #expect(state.settings.workspaces.map(\.id) == [wsB.id])
        #expect(state.settings.activeWorkspaceID == nil)
        let popoverUndo = try #require(state.statusAction)
        popoverUndo.handler()
        #expect(state.settings.workspaces.map(\.id) == [wsA.id, wsB.id])
        #expect(state.settings.activeWorkspaceID == wsA.id)
    }

    @Test("Switching workspaces stashes unsaved tabs, records closedTabHistory, and supports one-click Undo")
    func switchWorkspaceStashesTabsRecordsClosedHistoryAndSupportsUndo() throws {
        let dirA1 = try makeTempDir(prefix: "ws-sw-a1")
        let dirA2 = try makeTempDir(prefix: "ws-sw-a2")
        let dirExtra = try makeTempDir(prefix: "ws-sw-extra")
        let dirB1 = try makeTempDir(prefix: "ws-sw-b1")
        defer {
            try? FileManager.default.removeItem(at: dirA1)
            try? FileManager.default.removeItem(at: dirA2)
            try? FileManager.default.removeItem(at: dirExtra)
            try? FileManager.default.removeItem(at: dirB1)
        }

        let state = makeIsolatedState(name: "ws-switch-stash-undo")
        let wsA = SavedWorkspace(
            name: "Design",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirA1.path])],
            windowLayout: WorkspaceWindowLayout(showSidebar: true, showPreview: false, showStash: false, activeTabIndex: 0)
        )
        let wsB = SavedWorkspace(
            name: "Engineering",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirB1.path])],
            windowLayout: WorkspaceWindowLayout(showSidebar: false, showPreview: false, showStash: false, activeTabIndex: 0)
        )
        state.updateSettings { s in
            s.workspaces = [wsA, wsB]
            s.activeWorkspaceID = wsA.id
        }

        let controller = makeController(state: state)
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        // Mutate workspace A with split panes and an extra unsaved tab
        controller.setPaneLayout(.vertical)
        if let panes = state.activeTab?.visiblePanes, panes.count >= 2 {
            state.updatePane(id: panes[0].id) { $0.currentURL = dirA1 }
            state.updatePane(id: panes[1].id) { $0.currentURL = dirA2 }
        }
        _ = state.addTab(url: dirExtra, layout: .single, activate: true)
        #expect(state.tabs.count == 2)
        #expect(state.activeTabIndex == 1)

        // Switch to workspace B
        controller.activateWorkspace(id: wsB.id)
        #expect(state.settings.activeWorkspaceID == wsB.id)
        #expect(state.tabs.count == 1)
        #expect(state.activeTab?.visiblePanes.first?.currentURL.standardizedFileURL == dirB1.standardizedFileURL)
        #expect(state.stashedWorkspaceState(for: wsA.id)?.tabs.count == 2)
        #expect(state.stashedWorkspaceState(for: wsA.id)?.activeTabIndex == 1)
        // Outgoing tabs are preserved in the workspace stash instead of flooding closedTabHistory
        #expect(state.closedTabs.isEmpty)

        // Click Undo from status bar -> restores workspace A with split panes and active tab index 1
        let undoAction = try #require(state.statusAction)
        undoAction.handler()
        #expect(state.settings.activeWorkspaceID == wsA.id)
        #expect(state.tabs.count == 2)
        #expect(state.activeTabIndex == 1)
        #expect(state.tabs[0].layout == .vertical)
        #expect(state.tabs[0].visiblePanes[0].currentURL.standardizedFileURL == dirA1.standardizedFileURL)
        #expect(state.tabs[0].visiblePanes[1].currentURL.standardizedFileURL == dirA2.standardizedFileURL)
        #expect(state.tabs[1].visiblePanes[0].currentURL.standardizedFileURL == dirExtra.standardizedFileURL)

        // Switch A -> B -> A: switching back automatically restores A's stashed live tabs
        controller.activateWorkspace(id: wsB.id)
        #expect(state.settings.activeWorkspaceID == wsB.id)
        controller.activateWorkspace(id: wsA.id)
        #expect(state.settings.activeWorkspaceID == wsA.id)
        #expect(state.tabs.count == 2)
        #expect(state.activeTabIndex == 1)
        #expect(state.tabs[0].layout == .vertical)
        #expect(state.tabs[1].visiblePanes[0].currentURL.standardizedFileURL == dirExtra.standardizedFileURL)
    }

    @Test("Restoring workspace changes clears stale stash, records closedTabHistory, and supports Undo")
    func restoreWorkspaceChangesClearsStashAndSupportsUndo() throws {
        let dirSaved = try makeTempDir(prefix: "ws-res-saved")
        let dirUnsaved = try makeTempDir(prefix: "ws-res-unsaved")
        defer {
            try? FileManager.default.removeItem(at: dirSaved)
            try? FileManager.default.removeItem(at: dirUnsaved)
        }

        let state = makeIsolatedState(name: "ws-restore-undo")
        let ws = SavedWorkspace(
            name: "Docs",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dirSaved.path])],
            windowLayout: WorkspaceWindowLayout(showSidebar: true, showPreview: true, showStash: false, activeTabIndex: 0)
        )
        state.updateSettings { s in
            s.workspaces = [ws]
            s.activeWorkspaceID = ws.id
        }

        let controller = makeController(state: state)
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        // Seed a stale stash for ws and add an unsaved tab + toggle sidebar off
        state.stashCurrentWorkspaceState(for: ws.id, windowLayout: controller.captureCurrentWindowLayout())
        #expect(state.stashedWorkspaceState(for: ws.id) != nil)

        _ = state.addTab(url: dirUnsaved, layout: .single, activate: true)
        controller.toggleSidebar()
        #expect(state.tabs.count == 2)
        #expect(state.activeTabIndex == 1)
        #expect(controller.sidebarView.isHidden == true)

        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == 1)
        #expect(state.activeTab?.visiblePanes.first?.currentURL.standardizedFileURL == dirSaved.standardizedFileURL)
        #expect(state.stashedWorkspaceState(for: ws.id) == nil)
        #expect(
            state.closedTabs.contains(where: {
                $0.visiblePanes.first?.currentURL.standardizedFileURL == dirUnsaved.standardizedFileURL
            })
        )
        #expect(controller.sidebarView.isHidden == false)

        // Click Undo -> brings back unsaved tab, active tab index, and hidden sidebar layout
        let undoAction = try #require(state.statusAction)
        undoAction.handler()
        #expect(state.tabs.count == 2)
        #expect(state.activeTabIndex == 1)
        #expect(state.tabs[1].visiblePanes.first?.currentURL.standardizedFileURL == dirUnsaved.standardizedFileURL)
        #expect(controller.sidebarView.isHidden == true)
    }

    @Test("closedTabHistory and per-workspace stash remain bounded in memory")
    func closedTabHistoryAndWorkspaceStashAreBounded() throws {
        let root = try makeTempDir(prefix: "ws-bounds")
        defer { try? FileManager.default.removeItem(at: root) }

        let state = makeIsolatedState(name: "ws-bounds-check")
        var workspaces: [SavedWorkspace] = []
        for idx in 0..<(AppState.maxStashedWorkspacesCount + 5) {
            let dir = root.appendingPathComponent("dir-\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            workspaces.append(
                SavedWorkspace(
                    name: "WS-\(idx)",
                    tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir.path])]
                )
            )
        }
        state.updateSettings { s in
            s.workspaces = workspaces
            s.activeWorkspaceID = workspaces[0].id
        }
        state.addTab(url: root, layout: .single, activate: true)

        // Close a real tab first; repeated workspace switches must neither flood closedTabHistory nor evict it
        let realClosedDir = root.appendingPathComponent("real-closed", isDirectory: true)
        try FileManager.default.createDirectory(at: realClosedDir, withIntermediateDirectories: true)
        let realClosedTab = state.addTab(url: realClosedDir, layout: .single, activate: true)
        state.closeTab(id: realClosedTab.id)
        #expect(state.closedTabHistory.count == 1)

        for idx in 1..<workspaces.count {
            let extraA = root.appendingPathComponent("extra-a-\(idx)", isDirectory: true)
            let extraB = root.appendingPathComponent("extra-b-\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: extraA, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: extraB, withIntermediateDirectories: true)
            _ = state.addTab(url: extraA, layout: .single, activate: false)
            _ = state.addTab(url: extraB, layout: .single, activate: true)
            _ = state.activateWorkspace(id: workspaces[idx].id)
        }

        #expect(state.stashedWorkspaceStates.count <= AppState.maxStashedWorkspacesCount)
        #expect(state.closedTabHistory.count <= 20)
        #expect(
            state.closedTabs.contains(where: {
                $0.visiblePanes.first?.currentURL.standardizedFileURL == realClosedDir.standardizedFileURL
            })
        )

        // Switching back and forth repeatedly between two workspaces does not duplicate entries in closedTabHistory
        _ = state.activateWorkspace(id: workspaces[0].id)
        _ = state.activateWorkspace(id: workspaces[1].id)
        _ = state.activateWorkspace(id: workspaces[0].id)
        #expect(state.closedTabHistory.count == 1)
    }

    @Test("Restoring stashed or undone WorkspaceWindowLayout preserves persisted desktop column preferences")
    func restoringUndoneLayoutPreservesDesktopColumnPreferences() throws {
        let dirA = try makeTempDir(prefix: "ws-layout-a")
        let dirB = try makeTempDir(prefix: "ws-layout-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let state = makeIsolatedState(name: "ws-layout-preserve")
        state.updateSettings { s in
            s.showSidebar = true
            s.sidebarWidth = 236
            s.sidebarCompactRail = false
            s.showPreview = true
            s.previewWidth = 312
            s.previewCompactWidth = false
        }

        let controller = makeController(state: state)
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let otherLayout = WorkspaceWindowLayout(
            showSidebar: true,
            sidebarWidth: 184,
            sidebarCompactRail: true,
            showPreview: true,
            previewWidth: 260,
            previewCompactWidth: true,
            rightPanelMode: .preview,
            showStash: false,
            activeTabIndex: 0
        )

        controller.applyWorkspaceWindowLayout(otherLayout, preserveDesktopColumnPreferences: true)
        #expect(state.settings.sidebarWidth == 236)
        #expect(state.settings.sidebarCompactRail == false)
        #expect(state.settings.previewWidth == 312)
        #expect(state.settings.previewCompactWidth == false)
        _ = dirA
        _ = dirB
    }
}
