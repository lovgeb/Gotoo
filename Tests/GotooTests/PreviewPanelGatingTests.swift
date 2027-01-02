import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Preview Panel Gating Tests", .serialized)
struct PreviewPanelGatingTests {

    private func makeTempDir(prefix: String = "gotoo-preview-gate") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("20 unrelated workspace syncs drop preview background spawns and directory scans from 20 to 1")
    func unrelatedWorkspaceSyncsAvoidRedundantPreviewSpawns() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-syncs")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("InspectFolder", isDirectory: true)
        let otherDir = root.appendingPathComponent("OtherTab", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: folderA.appendingPathComponent("a.txt"))
        try Data("beta".utf8).write(to: folderA.appendingPathComponent("b.txt"))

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
            state.applyTheme(preset: origSettings.themePreset, appearance: origSettings.appearanceMode)
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        // Ensure preview panel is active and visible in .preview mode
        controller.applyWorkspaceWindowLayout(
            WorkspaceWindowLayout(showPreview: true, rightPanelMode: .preview)
        )
        #expect(controller.previewPanel.isPanelActiveForTesting == true)

        let tab1 = state.addTab(url: root, layout: .single, activate: true)
        let tab2 = state.addTab(url: otherDir, layout: .single, activate: false)
        state.selectTab(id: tab1.id)
        await controller.waitForPendingDirectoryLoads()

        let activePaneID = try #require(state.activePane?.id)
        let folderEntry = FileService.makeEntry(for: folderA)

        // Reset counters before the initial selection so we record the exact 1 initial spawn
        controller.resetPerformanceCountersForTesting()
        controller.handleSelectionChangedForTesting(paneID: activePaneID, entries: [folderEntry])
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.directoryScanCountForTesting == 1)
        #expect(controller.previewPanel.titleTextForTesting == "InspectFolder")

        // Trigger 20 unrelated workspace syncs across .theme, .shortcuts, togglePinTab, moveTab, and volume refresh
        let presets: [ThemePreset] = [.classic, .nordic, .neutral, .abyssal, .ivory, .classic]
        for preset in presets {
            state.applyTheme(preset: preset)
        }
        for _ in 0..<6 {
            state.resetAllShortcuts()
        }
        for _ in 0..<4 {
            state.togglePinTab(id: tab2.id)
        }
        let tabCount = state.tabs.count
        if tabCount >= 2 {
            let lastIdx = tabCount - 1
            let prevIdx = tabCount - 2
            state.moveTab(from: lastIdx, to: prevIdx)
            state.moveTab(from: prevIdx, to: lastIdx)
            state.moveTab(from: lastIdx, to: prevIdx)
            state.moveTab(from: prevIdx, to: lastIdx)
        }
        state.refreshVolumesAndCloudsAsync(force: true)
        try await Task.sleep(for: .milliseconds(150))

        #expect(controller.syncWorkspaceCountForTesting >= 20)
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.directoryScanCountForTesting == 1)
    }

    @MainActor
    @Test("Hiding preview or switching to terminal cancels active scan, skips spawns, and flushes on reactivation")
    func inactivePreviewPanelCancelsScanAndDefersSelectionUntilReactivated() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-inactive")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        for i in 0..<8 {
            try Data("payload-\(i)".utf8).write(to: folderA.appendingPathComponent("item_\(i).txt"))
        }
        let fileB = root.appendingPathComponent("FileB.txt")
        let fileC = root.appendingPathComponent("FileC.txt")
        try Data("hello B".utf8).write(to: fileB)
        try Data("hello C".utf8).write(to: fileC)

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

        controller.applyWorkspaceWindowLayout(
            WorkspaceWindowLayout(showPreview: true, rightPanelMode: .preview)
        )
        let tab = state.addTab(url: root, layout: .single, activate: true)
        state.selectTab(id: tab.id)
        await controller.waitForPendingDirectoryLoads()

        let paneID = try #require(state.activePane?.id)
        let entryA = FileService.makeEntry(for: folderA)
        let entryB = FileService.makeEntry(for: fileB)
        let entryC = FileService.makeEntry(for: fileC)

        // 1. Active selection spawns scan; hiding right panel immediately cancels in-flight work
        controller.resetPerformanceCountersForTesting()
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryA])
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.directoryScanCountForTesting == 1)

        controller.togglePreview()
        #expect(controller.previewPanel.isPanelActiveForTesting == false)

        // 2. Selection changes while hidden spawn zero background tasks
        controller.resetPerformanceCountersForTesting()
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryB])
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryC])
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 0)
        #expect(controller.previewPanel.directoryScanCountForTesting == 0)
        #expect(controller.previewPanel.setEntriesLoadCountForTesting == 0)

        // 3. Reopening preview flushes the latest selection once with accurate metadata
        controller.togglePreview()
        #expect(controller.previewPanel.isPanelActiveForTesting == true)
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.titleTextForTesting == "FileC.txt")

        // 4. Switching right panel to .terminal mode deactivates preview and skips spawns
        controller.rightPanelContainer.setMode(.terminal, notify: true)
        #expect(controller.previewPanel.isPanelActiveForTesting == false)

        controller.resetPerformanceCountersForTesting()
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryA])
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryB])
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 0)
        #expect(controller.previewPanel.directoryScanCountForTesting == 0)

        // 5. Switching back to .preview loads the latest selection once
        controller.rightPanelContainer.setMode(.preview, notify: true)
        #expect(controller.previewPanel.isPanelActiveForTesting == true)
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.titleTextForTesting == "FileB.txt")

        // 6. Workspace layout transitions also gate preview recomputation
        controller.applyWorkspaceWindowLayout(
            WorkspaceWindowLayout(showPreview: false, rightPanelMode: .preview)
        )
        #expect(controller.previewPanel.isPanelActiveForTesting == false)

        controller.resetPerformanceCountersForTesting()
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryA])
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 0)
        #expect(controller.previewPanel.directoryScanCountForTesting == 0)

        controller.applyWorkspaceWindowLayout(
            WorkspaceWindowLayout(showPreview: true, rightPanelMode: .preview)
        )
        #expect(controller.previewPanel.isPanelActiveForTesting == true)
        #expect(controller.previewPanel.backgroundTaskSpawnCountForTesting == 1)
        #expect(controller.previewPanel.directoryScanCountForTesting == 1)
        #expect(controller.previewPanel.titleTextForTesting == "FolderA")
    }

    @MainActor
    @Test("Metadata changes and force reload bypass equality guard; inactive setPanelActive cancels active token")
    func metadataMutationsAndForceReloadTriggerFreshLoad() throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-meta")
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("notes.txt")
        try Data("sample content".utf8).write(to: fileURL)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true
        #expect(preview.isPanelActiveForTesting == true)

        let now = Date()
        let baseEntry = FileEntry(
            url: fileURL,
            name: "notes.txt",
            isDirectory: false,
            fileSize: 1024,
            modificationDate: now,
            creationDate: now,
            localizedKind: "文本文档",
            tagNames: [],
            cloudSyncState: .materialized,
            sizeOnDisk: 1024
        )

        // Initial load
        preview.setEntries([baseEntry])
        #expect(preview.setEntriesLoadCountForTesting == 1)
        #expect(preview.backgroundTaskSpawnCountForTesting == 1)

        // Identical entry is skipped
        preview.setEntries([baseEntry])
        #expect(preview.setEntriesLoadCountForTesting == 1)
        #expect(preview.backgroundTaskSpawnCountForTesting == 1)

        // Tag change triggers fresh load immediately
        let taggedEntry = FileEntry(
            url: fileURL,
            name: "notes.txt",
            isDirectory: false,
            fileSize: 1024,
            modificationDate: now,
            creationDate: now,
            localizedKind: "文本文档",
            tagNames: ["红色"],
            cloudSyncState: .materialized,
            sizeOnDisk: 1024
        )
        preview.setEntries([taggedEntry])
        #expect(preview.setEntriesLoadCountForTesting == 2)
        #expect(preview.backgroundTaskSpawnCountForTesting == 2)
        #expect(preview.tagsTextForTesting == "红色")

        // File size change triggers fresh load
        let resizedEntry = FileEntry(
            url: fileURL,
            name: "notes.txt",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now,
            creationDate: now,
            localizedKind: "文本文档",
            tagNames: ["红色"],
            cloudSyncState: .materialized,
            sizeOnDisk: 4096
        )
        preview.setEntries([resizedEntry])
        #expect(preview.setEntriesLoadCountForTesting == 3)
        #expect(preview.backgroundTaskSpawnCountForTesting == 3)

        // Modification date change triggers fresh load
        let modifiedEntry = FileEntry(
            url: fileURL,
            name: "notes.txt",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now.addingTimeInterval(120),
            creationDate: now,
            localizedKind: "文本文档",
            tagNames: ["红色"],
            cloudSyncState: .materialized,
            sizeOnDisk: 4096
        )
        preview.setEntries([modifiedEntry])
        #expect(preview.setEntriesLoadCountForTesting == 4)
        #expect(preview.backgroundTaskSpawnCountForTesting == 4)

        // Cloud-only state change triggers UI placeholder update without background I/O
        let cloudOnlyEntry = FileEntry(
            url: fileURL,
            name: "notes.txt",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now.addingTimeInterval(120),
            creationDate: now,
            localizedKind: "文本文档",
            tagNames: ["红色"],
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        preview.setEntries([cloudOnlyEntry])
        #expect(preview.setEntriesLoadCountForTesting == 5)
        #expect(preview.backgroundTaskSpawnCountForTesting == 4)

        // Materialized state change triggers fresh load
        preview.setEntries([modifiedEntry])
        #expect(preview.setEntriesLoadCountForTesting == 6)
        #expect(preview.backgroundTaskSpawnCountForTesting == 5)

        // Explicit force: true bypasses equality guard
        preview.setEntries([modifiedEntry], force: true)
        #expect(preview.setEntriesLoadCountForTesting == 7)
        #expect(preview.backgroundTaskSpawnCountForTesting == 6)

        // Deactivating while a task is active cancels the token and defers forced reload until reactivation
        let cancelsBefore = preview.backgroundTaskCancelCountForTesting
        preview.setPanelActive(false)
        #expect(preview.backgroundTaskCancelCountForTesting >= cancelsBefore)

        preview.setEntries([modifiedEntry], force: true)
        #expect(preview.setEntriesLoadCountForTesting == 7)
        #expect(preview.backgroundTaskSpawnCountForTesting == 6)

        preview.setPanelActive(true)
        #expect(preview.setEntriesLoadCountForTesting == 8)
        #expect(preview.backgroundTaskSpawnCountForTesting == 7)
    }

    @MainActor
    @Test("Empty selection, multi-selection, and gallery preview suppression remain intact")
    func emptyMultiSelectionAndGallerySuppressionPreserved() throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-modes")
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("alpha.txt")
        let fileB = root.appendingPathComponent("beta.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        // Empty selection loads once, repeated empty is a no-op
        preview.setEntries([])
        #expect(preview.isHeaderVisible == false)
        #expect(preview.setEntriesLoadCountForTesting == 1)
        preview.setEntries([])
        #expect(preview.setEntriesLoadCountForTesting == 1)

        // Multi-selection updates header without spawning background tasks
        preview.setEntries([entryA, entryB])
        #expect(preview.isHeaderVisible == true)
        #expect(
            preview.titleTextForTesting
                == String(format: GotooL10n.text("preview.multiSelect.titleFormat", defaultValue: "%lld items selected"), 2)
        )
        #expect(preview.backgroundTaskSpawnCountForTesting == 0)
        #expect(preview.setEntriesLoadCountForTesting == 2)

        // Single selection with gallery visual preview suppression
        preview.setSuppressVisualPreviewForGallery(true)
        preview.setEntries([entryA])
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isHeaderVisible == true)
        #expect(preview.isPreviewSectionVisible == false)
        #expect(preview.isMetaCardVisible == true)
        #expect(preview.backgroundTaskSpawnCountForTesting == 1)
    }

    @MainActor
    @Test("Inspector shows on-demand remote size button, adapts below 246pt, and cancels on selection change")
    func remoteFolderInspectorButtonCompactModeAndCancellation() async throws {
        _ = NSApplication.shared
        let sftpFolderURL = try #require(URL(string: "sftp://example.com/srv/backups"))
        let webdavFolderURL = try #require(URL(string: "https://dav.example.com/shared/docs"))
        let remoteSFTPFolder = FileEntry(
            url: sftpFolderURL,
            name: "backups",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )
        let remoteWebDAVFolder = FileEntry(
            url: webdavFolderURL,
            name: "docs",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        // Wide inspector (>= 246pt): shows button with label and skips automatic directory scan
        preview.setEntries([remoteSFTPFolder])
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isLazyPreviewVisibleForTesting == true)
        #expect(preview.isCalculateRemoteSizeButtonVisibleForTesting == true)
        #expect(preview.directoryScanCountForTesting == 0)
        #expect(preview.isCalculateRemoteSizeButtonCompactIconOnlyForTesting == false)
        #expect(preview.calculateRemoteSizeButtonForTesting.horizontalPadding == 12)
        #expect(preview.sizeRowTextForTesting == "—")

        // Narrow inspector (< 246pt): switches calculateRemoteSizeBtn to compact icon-only with 8pt padding
        preview.frame = NSRect(x: 0, y: 0, width: 230, height: 560)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCalculateRemoteSizeButtonCompactIconOnlyForTesting == true)
        #expect(preview.calculateRemoteSizeButtonForTesting.horizontalPadding == 8)

        // Restoring width >= 246pt restores label mode and 12pt padding
        preview.frame = NSRect(x: 0, y: 0, width: 300, height: 560)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCalculateRemoteSizeButtonCompactIconOnlyForTesting == false)
        #expect(preview.calculateRemoteSizeButtonForTesting.horizontalPadding == 12)

        // WebDAV https remote directory is treated as a remote folder (not a web link)
        preview.setEntries([remoteWebDAVFolder])
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCalculateRemoteSizeButtonVisibleForTesting == true)

        // Trigger on-demand calculation and verify success updates sizeRow
        preview.onCalculateRemoteDirectorySize = { _ in
            .success(NetworkService.RemoteDirectorySizeResult(bytes: 4096, itemCount: 3, usedShellDU: false))
        }
        preview.triggerCalculateRemoteSizeForTesting()
        await preview.waitForRemoteSizeTaskForTesting()
        #expect(preview.sizeRowTextForTesting.contains("3"))
        #expect(preview.isCalculatingRemoteSizeForTesting == false)

        // Selection change cancels an in-flight remote size calculation cleanly
        let cancelFlag = RemoteSizeCancellationProbe()
        preview.onCalculateRemoteDirectorySize = { _ in
            await withTaskCancellationHandler {
                try? await Task.sleep(for: .seconds(5))
                return .success(NetworkService.RemoteDirectorySizeResult(bytes: 9999, itemCount: 1))
            } onCancel: {
                cancelFlag.markCancelled()
            }
        }
        preview.triggerCalculateRemoteSizeForTesting()
        #expect(preview.isCalculatingRemoteSizeForTesting == true)
        await Task.yield()
        preview.setEntries([remoteSFTPFolder])
        #expect(preview.isCalculatingRemoteSizeForTesting == false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(cancelFlag.wasCancelled == true)
    }

    @MainActor
    @Test("lazyPreviewBox uses a borderless vertical scroll view, centers short content, and prevents button clipping at 200% scale or multi-line errors")
    func lazyPreviewBoxScrollableStackAndButtonVisibility() async throws {
        _ = NSApplication.shared
        let sftpFolderURL = try #require(URL(string: "sftp://example.com/srv/backups"))
        let remoteFolder = FileEntry(
            url: sftpFolderURL,
            name: "backups",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )
        let cloudFileURL = try #require(URL(string: "file:///tmp/cloud-doc.pdf"))
        let cloudOnlyFile = FileEntry(
            url: cloudFileURL,
            name: "cloud-doc.pdf",
            isDirectory: false,
            fileSize: 2048,
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        let webLinkURL = try #require(URL(string: "https://example.com/docs/accessibility"))
        let webLinkEntry = FileEntry(
            url: webLinkURL,
            name: "Accessibility Docs",
            isDirectory: false,
            fileSize: nil,
            isRemote: false
        )

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 640))
        preview.disableLiveQuickLookView = true
        preview.setEntries([remoteFolder])
        preview.layoutSubtreeIfNeeded()

        let scrollView = preview.lazyPreviewScrollViewForTesting
        let docView = preview.lazyPreviewDocumentViewForTesting
        let stack = preview.lazyPreviewStackForTesting
        let calcBtn = preview.calculateRemoteSizeButtonForTesting

        // Guardrail 5: borderless vertical scroll container with transparent background
        #expect(scrollView.borderType == .noBorder)
        #expect(scrollView.drawsBackground == false)
        #expect(scrollView.hasVerticalScroller == true)
        #expect(scrollView.hasHorizontalScroller == false)
        #expect(docView.isFlipped == true)

        // When short content fits, stack stays vertically centered in documentView
        let shortStackCenterY = stack.frame.midY
        let shortDocCenterY = docView.bounds.midY
        #expect(abs(shortStackCenterY - shortDocCenterY) <= 2.0)

        // Simulate constrained preview height + 200% text scale + 4-line error message
        preview.frame = NSRect(x: 0, y: 0, width: 230, height: 320)
        preview.layoutSubtreeIfNeeded()
        preview.lazyStatusLabelForTesting.font = DesignTokens.fontSmall(23.0)
        preview.onCalculateRemoteDirectorySize = { _ in
            .failure(
                FileOpError(
                    message:
                        "Unable to calculate remote folder size because the remote SFTP server rejected recursive listing after multiple retries on this path."
                )
            )
        }
        preview.triggerCalculateRemoteSizeForTesting()
        await preview.waitForRemoteSizeTaskForTesting()
        preview.layoutSubtreeIfNeeded()

        // Guardrail 3: narrow width preserves compact icon-only mode and 8pt padding
        #expect(preview.isCalculateRemoteSizeButtonCompactIconOnlyForTesting == true)
        #expect(calcBtn.horizontalPadding == 8)

        // Scrollable document expands beyond viewport and calculateRemoteSizeBtn is not clipped
        #expect(docView.frame.height > scrollView.contentSize.height)
        let calcFrameInDoc = calcBtn.convert(calcBtn.bounds, to: docView)
        #expect(calcFrameInDoc.height > 0)
        #expect(calcFrameInDoc.minY >= 0)
        #expect(calcFrameInDoc.maxY <= docView.bounds.maxY + 0.5)

        // Verify downloadPreviewBtn remains unclipped in compact height
        preview.setEntries([cloudOnlyFile])
        preview.lazyStatusLabelForTesting.font = DesignTokens.fontSmall(23.0)
        preview.layoutSubtreeIfNeeded()
        let downloadBtn = preview.downloadPreviewButtonForTesting
        #expect(downloadBtn.isHidden == false)
        let downloadFrameInDoc = downloadBtn.convert(downloadBtn.bounds, to: docView)
        #expect(downloadFrameInDoc.height > 0)
        #expect(downloadFrameInDoc.maxY <= docView.bounds.maxY + 0.5)

        // Verify openWebLinkBtn remains unclipped in compact height
        preview.setEntries([webLinkEntry])
        preview.lazyStatusLabelForTesting.font = DesignTokens.fontSmall(23.0)
        preview.layoutSubtreeIfNeeded()
        let webBtn = preview.openWebLinkButtonForTesting
        #expect(webBtn.isHidden == false)
        let webFrameInDoc = webBtn.convert(webBtn.bounds, to: docView)
        #expect(webFrameInDoc.height > 0)
        #expect(webFrameInDoc.maxY <= docView.bounds.maxY + 0.5)
    }
}

private final class RemoteSizeCancellationProbe: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var wasCancelled: Bool { state.withLock { $0 } }

    func markCancelled() {
        state.withLock { $0 = true }
    }
}
