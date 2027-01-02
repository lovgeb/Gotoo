import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Preview Panel Remote Download & Cache Tests", .serialized)
struct PreviewPanelRemoteDownloadTests {

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await MainActor.run(body: condition) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return await MainActor.run(body: condition)
    }

    @MainActor
    @Test("Clicking Download and Preview shows inline spinner, locks button, supports error recovery, and preserves narrow icon-only mode")
    func lazyDownloadStateMachineAndNarrowIconOnlyGuardrail() throws {
        _ = NSApplication.shared
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 280, height: 520))
        preview.disableLiveQuickLookView = true

        let sftpServer = ServerConnectionConfig(name: "Test SFTP", kind: .sftp, host: "preview.example.internal")
        let remoteURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/report.txt"))
        let remoteEntry = FileEntry(
            url: remoteURL,
            name: "report.txt",
            isDirectory: false,
            fileSize: 2048,
            isRemote: true
        )

        var dispatchCount = 0
        preview.onDownloadForPreview = { _ in
            dispatchCount += 1
        }

        preview.setEntries([remoteEntry])
        preview.layoutSubtreeIfNeeded()

        let btn = preview.downloadPreviewButtonForTesting
        let spinner = preview.lazyProgressSpinnerForTesting

        #expect(preview.isLazyPreviewVisibleForTesting == true)
        #expect(btn.isHidden == false)
        #expect(btn.isEnabled == true)
        #expect(spinner.isHidden == true)
        #expect(preview.remoteDownloadState(for: remoteEntry.id) == .idle)

        // First click enters downloading state immediately and locks button
        preview.triggerDownloadForPreviewForTesting()
        preview.layoutSubtreeIfNeeded()
        #expect(dispatchCount == 1)
        #expect(preview.remoteDownloadState(for: remoteEntry.id) == .downloading(progress: nil))
        #expect(btn.isEnabled == false)
        #expect(spinner.isHidden == false)
        #expect(!preview.lazyStatusTextForTesting.isEmpty)

        // Duplicate click while in flight is ignored
        preview.triggerDownloadForPreviewForTesting()
        #expect(dispatchCount == 1)

        // Progress updates reflect in status label
        preview.setRemoteDownloadState(.downloading(progress: 0.45), for: remoteEntry.id)
        #expect(preview.lazyStatusTextForTesting.contains("45%"))

        // Narrow width (< 246pt) switches to compact icon-only with tooltip in downloading state
        preview.frame = NSRect(x: 0, y: 0, width: 220, height: 520)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isDownloadButtonCompactIconOnlyForTesting == true)
        #expect(btn.toolTip?.isEmpty == false)

        // Failure state stops spinner, shows inline error, and re-enables button for one-click retry
        preview.setRemoteDownloadState(.failed(message: "Connection timed out"), for: remoteEntry.id)
        preview.layoutSubtreeIfNeeded()
        #expect(spinner.isHidden == true)
        #expect(btn.isEnabled == true)
        #expect(preview.lazyStatusTextForTesting == "Connection timed out")
        #expect(preview.isDownloadButtonCompactIconOnlyForTesting == true)
        #expect(btn.toolTip?.isEmpty == false)
        #expect(btn.borderWidthForTesting == DesignTokens.strokeHairline || AppState.shared.resolvedTheme.isIncreasedContrast)

        // Clicking retry re-enters downloading state and invokes handler
        preview.triggerDownloadForPreviewForTesting()
        #expect(dispatchCount == 2)
        #expect(preview.remoteDownloadState(for: remoteEntry.id) == .downloading(progress: nil))
        #expect(btn.isEnabled == false)
        #expect(spinner.isHidden == false)
    }

    @MainActor
    @Test("SFTP preview download commits to RemotePreviewCache, preserves remote metadata, and reuses cache on re-selection")
    func remoteServerPreviewUsesSharedCacheAndPreservesRemoteEntry() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.previewServerTransferOverrideForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let sftpServer = ServerConnectionConfig(name: "Cache SFTP", kind: .sftp, host: "cache.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        let remoteURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/docs/readme.txt"))
        let remoteEntry = FileEntry(
            url: remoteURL,
            name: "readme.txt",
            isDirectory: false,
            fileSize: 512,
            isRemote: true
        )
        let otherURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/docs/other.txt"))
        let otherEntry = FileEntry(
            url: otherURL,
            name: "other.txt",
            isDirectory: false,
            fileSize: 512,
            isRemote: true
        )

        let transferCount = TransferCounterProbe()
        controller.previewServerTransferOverrideForTesting = { _, _, _, destURL, onProgress, _ in
            transferCount.increment()
            onProgress(0.5, 256, 512)
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("cached sftp preview payload".utf8).write(to: destURL)
                onProgress(1.0, 512, 512)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/docs"
            pane.entries = [remoteEntry, otherEntry]
            pane.selection = [remoteURL]
            pane.resolvedSelectedEntries = [remoteEntry]
        }
        controller.previewPanel.setEntries([remoteEntry], force: true)
        #expect(controller.previewPanel.isLazyPreviewVisibleForTesting == true)

        controller.triggerDownloadForPreviewForTesting(entry: remoteEntry)
        let completed = await waitUntil {
            controller.activePreviewDownloadKeysForTesting.isEmpty
                && !controller.previewPanel.isLazyPreviewVisibleForTesting
        }
        #expect(completed == true)
        #expect(transferCount.value == 1)

        // Committed into RemotePreviewCache.shared
        let cacheKey = MainWindowController.makeRemotePreviewCacheKey(for: remoteEntry, serverID: sftpServer.id)
        let cachedURL = RemotePreviewCache.shared.cachedFileURL(key: cacheKey)
        #expect(cachedURL != nil)
        if let cachedURL {
            #expect(FileManager.default.fileExists(atPath: cachedURL.path))
        }

        // Original remote FileEntry metadata is preserved and local-only actions stay disabled
        #expect(controller.previewPanel.pathRowTextForTesting == remoteURL.absoluteString)
        #expect(controller.previewPanel.shareButtonForTesting.isEnabled == false)
        #expect(controller.previewPanel.quickActionsButtonForTesting.isEnabled == false)
        #expect(controller.previewPanel.similarButtonForTesting.isEnabled == false)

        // Switching away and re-selecting renders from cache immediately without re-downloading
        controller.previewPanel.setEntries([otherEntry], force: true)
        #expect(controller.previewPanel.isLazyPreviewVisibleForTesting == true)

        controller.previewPanel.setEntries([remoteEntry], force: true)
        #expect(controller.previewPanel.isLazyPreviewVisibleForTesting == false)
        #expect(transferCount.value == 1)
    }

    @MainActor
    @Test("Switching selection during an active remote preview download prevents stale overwrites and deduplicates concurrent triggers")
    func selectionChangeDuringDownloadPreventsStaleOverwriteAndDeduplicates() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.previewServerTransferOverrideForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let sftpServer = ServerConnectionConfig(name: "Race SFTP", kind: .sftp, host: "race.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        let firstURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/first.txt"))
        let firstEntry = FileEntry(url: firstURL, name: "first.txt", isDirectory: false, fileSize: 256, isRemote: true)
        let secondURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/second.txt"))
        let secondEntry = FileEntry(url: secondURL, name: "second.txt", isDirectory: false, fileSize: 256, isRemote: true)

        let gate = AsyncReleaseGate()
        let transferCount = TransferCounterProbe()
        controller.previewServerTransferOverrideForTesting = { _, _, _, destURL, _, _ in
            transferCount.increment()
            await gate.wait()
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("first file content".utf8).write(to: destURL)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/"
            pane.entries = [firstEntry, secondEntry]
            pane.selection = [firstURL]
            pane.resolvedSelectedEntries = [firstEntry]
        }
        controller.previewPanel.setEntries([firstEntry], force: true)

        // Trigger twice while in flight; deduplication should spawn only 1 transfer
        controller.triggerDownloadForPreviewForTesting(entry: firstEntry)
        controller.triggerDownloadForPreviewForTesting(entry: firstEntry)
        let started = await waitUntil { transferCount.value == 1 }
        #expect(started == true)
        #expect(controller.activePreviewDownloadKeysForTesting.contains(firstEntry.id))

        // Switch selection to secondEntry before download completes
        state.updatePane(id: paneID) { pane in
            pane.selection = [secondURL]
            pane.resolvedSelectedEntries = [secondEntry]
        }
        controller.previewPanel.setEntries([secondEntry], force: true)
        #expect(controller.previewPanel.pathRowTextForTesting == secondURL.absoluteString)

        // Release download and wait for completion
        gate.release()
        let finished = await waitUntil { controller.activePreviewDownloadKeysForTesting.isEmpty }
        #expect(finished == true)
        #expect(transferCount.value == 1)

        // Cache was populated silently, but previewPanel STILL shows secondEntry
        let firstKey = MainWindowController.makeRemotePreviewCacheKey(for: firstEntry, serverID: sftpServer.id)
        #expect(RemotePreviewCache.shared.cachedFileURL(key: firstKey) != nil)
        #expect(controller.previewPanel.pathRowTextForTesting == secondURL.absoluteString)
        #expect(controller.previewPanel.isLazyPreviewVisibleForTesting == true)
    }

    @MainActor
    @Test("Failed remote preview download cleans up partial file, logs status error, and displays inline retry state")
    func failedRemotePreviewDownloadCleansUpAndShowsRetryState() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.previewServerTransferOverrideForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let sftpServer = ServerConnectionConfig(name: "Fail SFTP", kind: .sftp, host: "fail.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        let remoteURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/broken.txt"))
        let remoteEntry = FileEntry(url: remoteURL, name: "broken.txt", isDirectory: false, fileSize: 1024, isRemote: true)
        let partialPathProbe = PartialURLProbe()

        controller.previewServerTransferOverrideForTesting = { _, _, _, destURL, _, _ in
            try? FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("partial".utf8).write(to: destURL)
            partialPathProbe.record(destURL)
            return .failure(FileOpError(message: "Permission denied"))
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/"
            pane.entries = [remoteEntry]
            pane.selection = [remoteURL]
            pane.resolvedSelectedEntries = [remoteEntry]
        }
        controller.previewPanel.setEntries([remoteEntry], force: true)
        controller.triggerDownloadForPreviewForTesting(entry: remoteEntry)

        let settled = await waitUntil {
            controller.activePreviewDownloadKeysForTesting.isEmpty
                && controller.previewPanel.remoteDownloadState(for: remoteEntry.id) == .failed(message: "Permission denied")
        }
        #expect(settled == true)
        #expect(controller.previewPanel.lazyStatusTextForTesting == "Permission denied")
        #expect(controller.previewPanel.downloadPreviewButtonForTesting.isEnabled == true)
        #expect(state.statusMessage.contains("Permission denied"))

        // Partial file was cleaned up and nothing was committed to cache
        if let partialURL = partialPathProbe.url {
            #expect(FileManager.default.fileExists(atPath: partialURL.path) == false)
        }
        let cacheKey = MainWindowController.makeRemotePreviewCacheKey(for: remoteEntry, serverID: sftpServer.id)
        #expect(RemotePreviewCache.shared.cachedFileURL(key: cacheKey) == nil)
    }

    @MainActor
    @Test("RemotePreviewCache async helpers execute off MainActor on BlockingIOExecutor")
    func asyncCacheHelpersExecuteOffMainActor() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("gotoo-async-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = RemotePreviewCache(rootDirectory: tempRoot, maxCacheBytes: 4096)
        let sessionID = UUID()
        let key = RemotePreviewCache.CacheKey(
            sourceID: "srv-async",
            remotePath: "/docs/sample.bin",
            modificationTimestampMs: 1000,
            fileSize: 512
        )
        let destURL = cache.allocateDestinationURL(for: key, filename: "sample.bin", sessionID: sessionID)

        // Verify prepareDestinationDirectoryAsync creates parent directory off MainActor
        #expect(await MainActor.run { Thread.isMainThread } == true)
        await cache.prepareDestinationDirectoryAsync(for: destURL)
        #expect(fm.fileExists(atPath: destURL.deletingLastPathComponent().path) == true)

        try Data(repeating: 0x55, count: 512).write(to: destURL)
        let committed = await cache.commitMaterializedFileAsync(key: key, fileURL: destURL, sessionID: sessionID)
        #expect(committed == destURL.standardizedFileURL)

        let lookedUp = await cache.cachedFileURLAsync(key: key)
        #expect(lookedUp == destURL.standardizedFileURL)

        // Verify BlockingIOExecutor marker is active for BlockingIOExecutor.run calls
        let ranOnBlockingExecutor = await BlockingIOExecutor.run {
            !Thread.isMainThread && BlockingIOExecutor.isRunningOnExecutorForTesting
        }
        #expect(ranOnBlockingExecutor == true)

        // Verify cleanupPartialFileAsync removes unpinned partial files
        let partialKey = RemotePreviewCache.CacheKey(sourceID: "srv-async", remotePath: "/docs/partial.bin")
        let partialURL = cache.allocateDestinationURL(for: partialKey, filename: "partial.bin", sessionID: sessionID)
        await cache.prepareDestinationDirectoryAsync(for: partialURL)
        try Data("partial".utf8).write(to: partialURL)
        await cache.cleanupPartialFileAsync(at: partialURL)
        #expect(fm.fileExists(atPath: partialURL.path) == false)
    }

    @Test("PreviewProgressThrottler delivers first and final 1.0 updates while coalescing bursts")
    func progressThrottlerCoalescesBurst() {
        let clockState = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let throttler = PreviewProgressThrottler(
            minInterval: .milliseconds(50),
            minDelta: 0.01,
            now: { clockState.withLock { $0 } }
        )

        // First update always emits
        #expect(throttler.shouldEmit(progress: 0.001) == true)
        // Small delta within 50ms is suppressed
        #expect(throttler.shouldEmit(progress: 0.005) == false)
        // >= 1% delta emits even within 50ms
        #expect(throttler.shouldEmit(progress: 0.012) == true)
        // Small delta after 50ms emits
        clockState.withLock { $0 = $0.advanced(by: .milliseconds(60)) }
        #expect(throttler.shouldEmit(progress: 0.013) == true)
        // Final 1.0 always emits once, duplicate 1.0 suppressed
        #expect(throttler.shouldEmit(progress: 1.0) == true)
        #expect(throttler.shouldEmit(progress: 1.0) == false)
    }

    @MainActor
    @Test("Burst of 1,000 preview progress callbacks coalesces into bounded previewPanel updates")
    func progressBurstCoalescesPreviewPanelUpdates() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.previewServerTransferOverrideForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let sftpServer = ServerConnectionConfig(name: "Burst SFTP", kind: .sftp, host: "burst.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        let remoteURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/docs/burst.bin"))
        let remoteEntry = FileEntry(
            url: remoteURL,
            name: "burst.bin",
            isDirectory: false,
            fileSize: 1000,
            isRemote: true
        )

        let executorProbe = OSAllocatedUnfairLock(initialState: false)
        controller.previewServerTransferOverrideForTesting = { _, _, _, destURL, onProgress, _ in
            // Verify destination directory was already prepared off MainActor before transfer started
            let parentExists = FileManager.default.fileExists(atPath: destURL.deletingLastPathComponent().path)
            executorProbe.withLock { $0 = parentExists && !Thread.isMainThread }
            for i in 1...1000 {
                onProgress(Double(i) / 1000.0, Int64(i), 1000)
            }
            do {
                try Data(repeating: 0x41, count: 1000).write(to: destURL)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/docs"
            pane.entries = [remoteEntry]
            pane.selection = [remoteURL]
            pane.resolvedSelectedEntries = [remoteEntry]
        }
        controller.previewPanel.setEntries([remoteEntry], force: true)
        controller.previewPanel.resetRemoteDownloadStateUpdateCountForTesting()

        controller.triggerDownloadForPreviewForTesting(entry: remoteEntry)
        let completed = await waitUntil {
            controller.activePreviewDownloadKeysForTesting.isEmpty
                && !controller.previewPanel.isLazyPreviewVisibleForTesting
        }
        // Let any already-queued MainActor progress tasks drain
        try? await Task.sleep(for: .milliseconds(30))

        #expect(completed == true)
        #expect(executorProbe.withLock { $0 } == true)
        // 1,000 callbacks with 1% delta / 50ms throttling should coalesce well below 150 UI updates
        let updateCount = controller.previewPanel.remoteDownloadStateUpdateCountForTesting
        #expect(updateCount >= 2)
        #expect(updateCount <= 150)
    }
}

private final class TransferCounterProbe: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: 0)

    var value: Int { state.withLock { $0 } }

    func increment() {
        state.withLock { $0 += 1 }
    }
}

private final class PartialURLProbe: Sendable {
    private let state = OSAllocatedUnfairLock<URL?>(initialState: nil)

    var url: URL? { state.withLock { $0 } }

    func record(_ newURL: URL) {
        state.withLock { $0 = newURL }
    }
}

private final class AsyncReleaseGate: Sendable {
    private struct GateState {
        var released: Bool = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: GateState())

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately: Bool = state.withLock { s in
                if s.released {
                    return true
                }
                s.waiters.append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    func release() {
        let waiters: [CheckedContinuation<Void, Never>] = state.withLock { s in
            s.released = true
            let pending = s.waiters
            s.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
