import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Offload Destructive File Actions & Volume Eject Tests", .serialized)
@MainActor
struct OffloadDestructiveFileActionsTests {

    private func makeTempDir(_ prefix: String = "gotoo-offload-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestWindowController() -> MainWindowController {
        let wc = MainWindowController()
        wc.previewPanel.disableLiveQuickLookView = true
        return wc
    }

    private func cleanupWindowController(_ wc: MainWindowController) {
        wc.terminalPanel.terminateSession()
        wc.window?.orderOut(nil)
    }

    // MARK: - 1. FileService.ejectVolume(at:)

    @Test("FileService.ejectVolume runs unmount off MainActor without blocking the main thread")
    func ejectVolumeRunsOffMainActorAndDoesNotBlock() async throws {
        let executedOnMainThread = OSAllocatedUnfairLock(initialState: true)
        let receivedURL = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let targetURL = URL(fileURLWithPath: "/Volumes/TestExternalDrive")

        let clock = ContinuousClock()
        let start = clock.now

        let ejectTask = Task { @MainActor in
            try await FileService.ejectVolume(at: targetURL) { url in
                executedOnMainThread.withLock { $0 = Thread.isMainThread }
                receivedURL.withLock { $0 = url }
                Thread.sleep(forTimeInterval: 0.18)
            }
        }

        // MainActor should stay responsive while the 180ms unmount executes on a detached background thread.
        await Task.yield()
        let mainActorElapsed = clock.now - start

        try await ejectTask.value
        let totalElapsed = clock.now - start

        #expect(executedOnMainThread.withLock { $0 } == false)
        #expect(receivedURL.withLock { $0 } == targetURL)
        #expect(mainActorElapsed < .milliseconds(100))
        #expect(totalElapsed >= .milliseconds(150))
    }

    @Test("FileService.ejectVolume propagates unmount errors from background task")
    func ejectVolumePropagatesError() async {
        struct MockUnmountError: Error, Equatable {}
        let targetURL = URL(fileURLWithPath: "/Volumes/BusyDrive")

        do {
            try await FileService.ejectVolume(at: targetURL) { _ in
                throw MockUnmountError()
            }
            Issue.record("Expected ejectVolume to throw MockUnmountError")
        } catch is MockUnmountError {
            // Expected error propagated from detached task.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - 2. MainWindowController destructive & folder actions

    @Test("duplicateSelected returns immediately on MainActor and duplicates files in background")
    func duplicateSelectedOffloadsOffMainActor() async throws {
        let dir = try makeTempDir("gotoo-dup-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("report.txt")
        try Data("hello duplicate".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let state = AppState.shared
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) { pane in
                pane.currentURL = dir
                pane.activeCloudAccountID = nil
                pane.activeServerID = nil
                pane.activeArchiveURL = nil
                pane.entries = [entry]
                pane.selection = [fileURL]
                pane.resolvedSelectedEntries = [entry]
            }
        }

        let task = try #require(wc.duplicateSelected())
        await task.value

        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(contents.count == 2)
        #expect(state.statusMessage.contains("已制作副本"))
    }

    @Test("moveToTrash returns task immediately on MainActor and trashes target in background")
    func moveToTrashOffloadsOffMainActor() async throws {
        let dir = try makeTempDir("gotoo-trash-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("obsolete.txt")
        try Data("trash me".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let state = AppState.shared
        let origConfirm = state.settings.confirmDelete
        state.updateSettings { $0.confirmDelete = false }
        defer { state.updateSettings { $0.confirmDelete = origConfirm } }

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        let task = try #require(wc.moveToTrash(entries: [entry]))
        await task.value

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(state.statusMessage.contains("已移到废纸篓"))
    }

    @Test("deleteDirectly confirms on MainActor and deletes target in background")
    func deleteDirectlyOffloadsOffMainActor() async throws {
        let dir = try makeTempDir("gotoo-delete-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("permanent.txt")
        try Data("delete me".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }

        let confirmCalledOnMainThread = OSAllocatedUnfairLock(initialState: false)
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCalledOnMainThread.withLock { $0 = Thread.isMainThread }
            return true
        }

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        let task = try #require(wc.deleteDirectly(entries: [entry]))
        await task.value

        #expect(confirmCalledOnMainThread.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(AppState.shared.statusMessage.contains("已永久删除"))
    }

    @Test("emptyTrash offloads enumeration and deletion, prevents overlap, and resets guard after cancellation")
    func emptyTrashOffloadsAndGuardsOverlap() async throws {
        let mockTrash = try makeTempDir("gotoo-empty-trash-offload")
        defer { try? FileManager.default.removeItem(at: mockTrash) }

        let item1 = mockTrash.appendingPathComponent("old1.txt")
        let item2 = mockTrash.appendingPathComponent("old2.txt")
        try Data("1".utf8).write(to: item1)
        try Data("2".utf8).write(to: item2)

        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        // 1. Overlapping call while first run is in-flight is rejected without racing.
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in false }
        let cancelledTask = try #require(wc.emptyTrash(confirm: true, in: mockTrash))
        let overlappingTask = wc.emptyTrash(confirm: true, in: mockTrash)
        #expect(overlappingTask == nil)
        await cancelledTask.value

        // Files remain because confirmation was cancelled.
        #expect(FileManager.default.fileExists(atPath: item1.path))
        #expect(FileManager.default.fileExists(atPath: item2.path))

        // 2. Guard is reset after cancellation, so a confirmed run succeeds and empties mockTrash.
        let confirmSeenOnMainThread = OSAllocatedUnfairLock(initialState: false)
        WindowSheetCoordinator.confirmHandlerForTesting = { _, message, _, _, _, isDestructive in
            confirmSeenOnMainThread.withLock { $0 = Thread.isMainThread }
            return message.contains("2 个项目") && isDestructive
        }
        let confirmedTask = try #require(wc.emptyTrash(confirm: true, in: mockTrash))
        await confirmedTask.value

        #expect(confirmSeenOnMainThread.withLock { $0 })
        #expect(FileService.trashContents(in: mockTrash).isEmpty)
        #expect(AppState.shared.statusMessage.contains("已清倒废纸篓"))
    }

    @Test("handleSidebarDrop onto trash node offloads trashing off MainActor")
    func sidebarTrashDropOffloadsOffMainActor() async throws {
        let dir = try makeTempDir("gotoo-sidebar-trash-drop")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("dropped.txt")
        try Data("drop to trash".utf8).write(to: fileURL)

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        let trashNode = SidebarNode(id: "trash", kind: .trash, title: "废纸篓")
        let task = try #require(wc.handleSidebarDrop(urls: [fileURL], node: trashNode, forceCopy: false))
        await task.value

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(AppState.shared.statusMessage.contains("已移到废纸篓"))
    }

    @Test("mergeSelectedFolders and flattenSelectedFolders offload folder operations off MainActor")
    func mergeAndFlattenFoldersOffloadOffMainActor() async throws {
        let dir = try makeTempDir("gotoo-merge-flatten-offload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderA = dir.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = dir.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folderA.appendingPathComponent("a.txt"))
        try Data("b".utf8).write(to: folderB.appendingPathComponent("b.txt"))

        let wc = makeTestWindowController()
        defer { cleanupWindowController(wc) }

        let entryA = FileService.makeEntry(for: folderA)
        let entryB = FileService.makeEntry(for: folderB)

        // 1. Merge FolderB into FolderA in background.
        let mergeTask = try #require(wc.mergeSelectedFolders([entryA, entryB]))
        await mergeTask.value

        #expect(FileManager.default.fileExists(atPath: folderA.appendingPathComponent("a.txt").path))
        #expect(FileManager.default.fileExists(atPath: folderA.appendingPathComponent("b.txt").path))
        #expect(!FileManager.default.fileExists(atPath: folderB.path))
        #expect(AppState.shared.statusMessage.contains("已合并"))

        // 2. Flatten FolderA into parent directory in background.
        let flattenTask = try #require(wc.flattenSelectedFolders([FileService.makeEntry(for: folderA)]))
        await flattenTask.value

        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.txt").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("b.txt").path))
        #expect(!FileManager.default.fileExists(atPath: folderA.path))
        #expect(AppState.shared.statusMessage.contains("已扁平化提取"))
    }
}
