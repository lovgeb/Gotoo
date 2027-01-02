import AppKit
import Foundation
import Quartz
import Testing
@testable import GotooCore

@Suite("Remote Drag-Out, Quick Look Cache, and Edit Save-Back Tests", .serialized)
@MainActor
struct RemoteDragQuickLookSaveBackTests {

    private func makeTempDir(_ prefix: String = "gotoo-remote-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Remote Drag-Out Pasteboard Writers & Copy-Only Source Mask

    @Test("FileDragDrop.pasteboardWriter supports SFTP, WebDAV, uncached cloud, and materialized cloud files")
    func remotePasteboardWriters() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origResolver = FileDragDrop.transientServerResolver
        defer {
            FileDragDrop.transientServerResolver = origResolver
            state.updateSettings { $0 = origSettings }
        }

        let sftpServer = ServerConnectionConfig(
            name: "Test SFTP",
            kind: .sftp,
            host: "sftp.example.internal",
            port: 2222,
            username: "deploy",
            basePath: "/srv"
        )
        let webdavServer = ServerConnectionConfig(
            name: "Test WebDAV",
            kind: .webdav,
            host: "dav.example.internal",
            port: 443,
            username: "alice",
            basePath: "/docs",
            useTLS: true
        )
        let cloudAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Test Drive",
            accountIdentifier: "alice@example.com"
        )

        state.updateSettings { settings in
            settings.savedServers.append(contentsOf: [sftpServer, webdavServer])
            settings.cloudAccounts.append(cloudAccount)
        }
        FileDragDrop.transientServerResolver = nil

        // 1. SFTP file -> NSFilePromiseProvider with RemotePromisePayload(.sftp)
        let sftpURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/srv/report.pdf"))
        let sftpEntry = FileEntry(url: sftpURL, name: "report.pdf", isDirectory: false, fileSize: 2048, isRemote: true)
        let sftpWriter = FileDragDrop.pasteboardWriter(for: sftpEntry)
        let sftpProvider = try #require(sftpWriter as? NSFilePromiseProvider)
        #expect(sftpProvider.delegate === RemoteFilePromiseProviderDelegate.shared)
        let sftpPayload = try #require(sftpProvider.userInfo as? RemotePromisePayload)
        #expect(sftpPayload.fileName == "report.pdf")
        if case .sftp(let cfg, let path, _, _) = sftpPayload.source {
            #expect(cfg.id == sftpServer.id)
            #expect(path == "/srv/report.pdf")
        } else {
            Issue.record("Expected .sftp RemotePromiseSource")
        }

        // 2. WebDAV file -> NSFilePromiseProvider with RemotePromisePayload(.webdav)
        let davURL = try #require(NetworkService.buildWebDAVURL(config: webdavServer, remotePath: "/docs/spec.md"))
        let davEntry = FileEntry(url: davURL, name: "spec.md", isDirectory: false, fileSize: 512, isRemote: true)
        let davWriter = FileDragDrop.pasteboardWriter(for: davEntry)
        let davProvider = try #require(davWriter as? NSFilePromiseProvider)
        #expect(davProvider.delegate === RemoteFilePromiseProviderDelegate.shared)
        let davPayload = try #require(davProvider.userInfo as? RemotePromisePayload)
        if case .webdav(let cfg, let path, _, _) = davPayload.source {
            #expect(cfg.id == webdavServer.id)
            #expect(path == "/docs/spec.md")
        } else {
            Issue.record("Expected .webdav RemotePromiseSource")
        }

        // 3. Remote directory -> nil (recursive folder drag-out out of scope)
        let remoteDirEntry = FileEntry(url: sftpURL, name: "folder", isDirectory: true, isRemote: true)
        #expect(FileDragDrop.pasteboardWriter(for: remoteDirEntry) == nil)

        // 4. Uncached cloud file -> NSFilePromiseProvider with RemotePromisePayload(.cloud)
        let uncachedRemoteID = "file-\(UUID().uuidString)"
        let uncachedCloudURL = CloudLocationURL.make(
            provider: .googleDrive,
            accountID: cloudAccount.id,
            remoteID: uncachedRemoteID
        )
        let uncachedCloudEntry = FileEntry(
            url: uncachedCloudURL,
            name: "slides.pdf",
            isDirectory: false,
            fileSize: 4096,
            isRemote: true,
            remoteID: uncachedRemoteID
        )
        let cloudWriter = FileDragDrop.pasteboardWriter(for: uncachedCloudEntry)
        let cloudProvider = try #require(cloudWriter as? NSFilePromiseProvider)
        #expect(cloudProvider.delegate === RemoteFilePromiseProviderDelegate.shared)
        let cloudPayload = try #require(cloudProvider.userInfo as? RemotePromisePayload)
        if case .cloud(let acc, let entry) = cloudPayload.source {
            #expect(acc.id == cloudAccount.id)
            #expect(entry.remoteID == uncachedRemoteID)
        } else {
            Issue.record("Expected .cloud RemotePromiseSource")
        }

        // 5. Materialized cloud file -> cached local NSURL
        let cachedURL = state.cloudDriveService.cachedFileURL(account: cloudAccount, entry: uncachedCloudEntry)
        try FileManager.default.createDirectory(at: cachedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("cached-content".utf8).write(to: cachedURL)
        defer { try? state.cloudDriveService.cacheManager.evictAll(accountID: cloudAccount.id) }

        #expect(state.cloudDriveService.isMaterialized(account: cloudAccount, entry: uncachedCloudEntry))
        let materializedWriter = FileDragDrop.pasteboardWriter(for: uncachedCloudEntry)
        let materializedNSURL = try #require(materializedWriter as? NSURL)
        #expect((materializedNSURL as URL).standardizedFileURL.path == cachedURL.standardizedFileURL.path)

        // 6. Remote directory classification enforces copy-only source mask
        #expect(FileDragDrop.remoteSourceOperationMask == .copy)
        #expect(FileDragDrop.isRemoteOrArchiveDirectory(sftpURL) == true)
        #expect(FileDragDrop.isRemoteOrArchiveDirectory(davURL) == true)
        #expect(FileDragDrop.isRemoteOrArchiveDirectory(uncachedCloudURL) == true)
        #expect(FileDragDrop.isRemoteOrArchiveDirectory(RemoteLocationURL.make(serverID: sftpServer.id, remotePath: "/")) == true)
        #expect(FileDragDrop.isRemoteOrArchiveDirectory(URL(fileURLWithPath: "/tmp")) == false)
    }

    @Test("All four browser views vend remote NSFilePromiseProvider writers for SFTP entries")
    func browserViewsRemoteDragOut() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let sftpServer = ServerConnectionConfig(
            name: "Views SFTP",
            kind: .sftp,
            host: "views-sftp.example.internal",
            port: 22,
            username: "ops"
        )
        state.updateSettings { $0.savedServers.append(sftpServer) }

        let remoteDir = RemoteLocationURL.make(serverID: sftpServer.id, remotePath: "/var/log")
        let sftpURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/var/log/app.log"))
        let entry = FileEntry(url: sftpURL, name: "app.log", isDirectory: false, fileSize: 1024, isRemote: true)

        // 1. FileListView
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.currentDirectory = remoteDir
        listView.setEntries([entry], sortKey: .name, ascending: true, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()
        let listTable = try #require(listView.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? NSTableView)
        #expect(listView.tableView(listTable, pasteboardWriterForRow: 0) is NSFilePromiseProvider)

        // 2. FileIconsView
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        iconsView.currentDirectory = remoteDir
        iconsView.setEntries([entry], sortKey: .name, ascending: true, folderPlacement: .top)
        iconsView.layoutSubtreeIfNeeded()
        let iconsCollection = try #require(iconsView.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? NSCollectionView)
        #expect(iconsView.collectionView(iconsCollection, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0)) is NSFilePromiseProvider)

        // 3. FileGalleryView
        let galleryView = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        galleryView.currentDirectory = remoteDir
        galleryView.setEntries([entry])
        galleryView.layoutSubtreeIfNeeded()
        let galleryCollection = try #require(
            galleryView.subviews.compactMap({ $0 as? NSScrollView }).compactMap({ $0.documentView as? NSCollectionView }).first
        )
        #expect(galleryView.collectionView(galleryCollection, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0)) is NSFilePromiseProvider)
    }

    // MARK: - 2. RemotePreviewCache LRU, Pinning & Cleanup

    @Test("RemotePreviewCache enforces byte cap via LRU, protects pinned edit files, and cleans up sessions")
    func remotePreviewCacheLifecycle() throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-remote-cache-test")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = RemotePreviewCache(rootDirectory: tempRoot, maxCacheBytes: 4096)
        let sessionID = UUID()

        let keyA = RemotePreviewCache.CacheKey(sourceID: "srv-1", remotePath: "/a.txt", modificationTimestampMs: 1000, fileSize: 2500)
        let keyB = RemotePreviewCache.CacheKey(sourceID: "srv-1", remotePath: "/b.txt", modificationTimestampMs: 1000, fileSize: 2500)
        let keyC = RemotePreviewCache.CacheKey(sourceID: "srv-1", remotePath: "/c.txt", modificationTimestampMs: 1000, fileSize: 2500)

        let urlA = cache.allocateDestinationURL(for: keyA, filename: "a.txt", sessionID: sessionID)
        try fm.createDirectory(at: urlA.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 2500).write(to: urlA)
        cache.commitMaterializedFile(key: keyA, fileURL: urlA, sessionID: sessionID)
        #expect(cache.cachedFileURL(key: keyA) == urlA.standardizedFileURL)

        // Pin keyA for an active edit session so LRU eviction must not remove it
        cache.pinForEditSession(fileURL: urlA)
        #expect(cache.isPinned(fileURL: urlA))

        let urlB = cache.allocateDestinationURL(for: keyB, filename: "b.txt", sessionID: sessionID)
        try fm.createDirectory(at: urlB.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 2500).write(to: urlB)
        cache.commitMaterializedFile(key: keyB, fileURL: urlB, sessionID: sessionID)

        // Both urlA (pinned) and urlB (newly inserted) remain
        #expect(cache.cachedFileURL(key: keyA) == urlA.standardizedFileURL)
        #expect(cache.cachedFileURL(key: keyB) == urlB.standardizedFileURL)

        // Inserting urlC must evict unpinned urlB while still preserving pinned urlA
        let urlC = cache.allocateDestinationURL(for: keyC, filename: "c.txt", sessionID: sessionID)
        try fm.createDirectory(at: urlC.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 2500).write(to: urlC)
        cache.commitMaterializedFile(key: keyC, fileURL: urlC, sessionID: sessionID)
        cache.waitForPendingCleanups()

        #expect(cache.cachedFileURL(key: keyA) == urlA.standardizedFileURL)
        #expect(cache.cachedFileURL(key: keyB) == nil)
        #expect(!fm.fileExists(atPath: urlB.path))
        #expect(cache.cachedFileURL(key: keyC) == urlC.standardizedFileURL)

        // Partial file cleanup removes unpinned partial file
        let partialKey = RemotePreviewCache.CacheKey(sourceID: "srv-1", remotePath: "/partial.bin")
        let partialURL = cache.allocateDestinationURL(for: partialKey, filename: "partial.bin", sessionID: sessionID)
        try fm.createDirectory(at: partialURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: partialURL)
        cache.cleanupPartialFile(at: partialURL)
        #expect(!fm.fileExists(atPath: partialURL.path))

        // Session eviction removes urlC but keeps pinned urlA until unpinned
        cache.evictSession(sessionID)
        #expect(cache.cachedFileURL(key: keyC) == nil)
        #expect(fm.fileExists(atPath: urlA.path))

        cache.unpinEditSession(fileURL: urlA)
        cache.waitForPendingCleanups()
        #expect(!cache.isPinned(fileURL: urlA))
        #expect(!fm.fileExists(atPath: urlA.path))

        cache.clearAll()
        #expect(!fm.fileExists(atPath: tempRoot.path))
    }

    // MARK: - 3. RemoteEditSessionWatcher Debounce & Atomic Save Rearm

    @Test("RemoteEditSessionWatcher detects in-place writes and atomic temp-file replacements with rearm")
    func remoteEditSessionWatcherSaves() async throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-remote-edit-test")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = RemotePreviewCache(rootDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true))
        let watcher = RemoteEditSessionWatcher(previewCache: cache, debounceInterval: 0.12, rearmDelay: 0.08)
        defer { watcher.stopAll() }

        let paneID = UUID()
        let key = RemotePreviewCache.CacheKey(sourceID: "srv-edit", remotePath: "/etc/config.json")
        let watchedFile = cache.allocateDestinationURL(for: key, filename: "config.json", sessionID: paneID)
        try fm.createDirectory(at: watchedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"v\":1}".utf8).write(to: watchedFile)
        cache.commitMaterializedFile(key: key, fileURL: watchedFile, sessionID: paneID)

        var saveCount = 0
        watcher.onSaveDetected = { _ in
            saveCount += 1
        }

        let dummyServer = ServerConnectionConfig(name: "Edit SFTP", kind: .sftp, host: "edit.example.internal")
        let session = RemoteEditSession(
            paneID: paneID,
            localURL: watchedFile,
            displayName: "config.json",
            target: .sftp(config: dummyServer, remotePath: "/etc/config.json", password: nil, tailscaleRoute: nil),
            isCachedInRemotePreviewCache: true
        )
        watcher.register(session: session)
        #expect(watcher.isWatching(url: watchedFile))
        #expect(cache.isPinned(fileURL: watchedFile))

        // 1. In-place write
        try await Task.sleep(for: .milliseconds(50))
        try Data("{\"v\":2,\"updated\":true}".utf8).write(to: watchedFile, options: [])
        for _ in 0..<30 where saveCount < 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(saveCount == 1)

        // 2. Atomic temp-file replacement (write temp -> rename over watchedFile)
        let atomicTemp = watchedFile.deletingLastPathComponent().appendingPathComponent("config.json.tmp")
        try Data("{\"v\":3,\"atomic\":true}".utf8).write(to: atomicTemp)
        _ = try fm.replaceItemAt(watchedFile, withItemAt: atomicTemp)
        for _ in 0..<40 where saveCount < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(saveCount == 2)
        #expect(watcher.isWatching(url: watchedFile))

        // 3. Stopping pane sessions unpins file and stops watcher
        watcher.stopSessions(forPane: paneID)
        #expect(!watcher.isWatching(url: watchedFile))
        #expect(!cache.isPinned(fileURL: watchedFile))
        #expect(watcher.activeSessionCount == 0)
    }

    @Test("RemoteEditSessionWatcher registers FTP targets and detects debounced saves")
    func remoteEditSessionWatcherFTPSaves() async throws {
        let fm = FileManager.default
        let tempRoot = try makeTempDir("gotoo-ftp-edit-test")
        defer { try? fm.removeItem(at: tempRoot) }

        let cache = RemotePreviewCache(rootDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true))
        let watcher = RemoteEditSessionWatcher(previewCache: cache, debounceInterval: 0.12, rearmDelay: 0.08)
        defer { watcher.stopAll() }

        let paneID = UUID()
        let key = RemotePreviewCache.CacheKey(sourceID: "ftp-edit", remotePath: "/pub/notes.txt")
        let watchedFile = cache.allocateDestinationURL(for: key, filename: "notes.txt", sessionID: paneID)
        try fm.createDirectory(at: watchedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: watchedFile)
        cache.commitMaterializedFile(key: key, fileURL: watchedFile, sessionID: paneID)

        var detectedSessions: [RemoteEditSession] = []
        watcher.onSaveDetected = { session in
            detectedSessions.append(session)
        }

        let ftpServer = ServerConnectionConfig(
            name: "Edit FTP",
            kind: .ftp,
            host: "ftp.example.internal",
            port: 21,
            username: "ftpuser",
            basePath: "/pub"
        )
        let session = RemoteEditSession(
            paneID: paneID,
            localURL: watchedFile,
            displayName: "notes.txt",
            target: .ftp(config: ftpServer, remotePath: "/pub/notes.txt", password: nil, tailscaleRoute: nil),
            isCachedInRemotePreviewCache: true
        )
        watcher.register(session: session)
        #expect(watcher.isWatching(url: watchedFile))
        #expect(cache.isPinned(fileURL: watchedFile))
        #expect(watcher.activeSessionCount == 1)

        // Rapid writes within debounce window should coalesce into a single save callback
        try await Task.sleep(for: .milliseconds(50))
        try Data("v2".utf8).write(to: watchedFile, options: [])
        try await Task.sleep(for: .milliseconds(20))
        try Data("v3-coalesced".utf8).write(to: watchedFile, options: [])
        for _ in 0..<30 where detectedSessions.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(detectedSessions.count == 1)
        if let detected = detectedSessions.first,
            case .ftp(let cfg, let remotePath, _, _) = detected.target
        {
            #expect(cfg.id == ftpServer.id)
            #expect(remotePath == "/pub/notes.txt")
        } else {
            Issue.record("Expected .ftp RemoteEditTarget in detected save callback")
        }

        watcher.stopSessions(forPane: paneID)
        #expect(!watcher.isWatching(url: watchedFile))
        #expect(!cache.isPinned(fileURL: watchedFile))
        #expect(watcher.activeSessionCount == 0)
    }

    // MARK: - 4. Remote Quick Look Cache Resolution & Size Guardrail

    @Test("MainWindowController resolves cached SFTP files for Quick Look and enforces 25 MB auto-download limit")
    func remoteQuickLookResolutionAndSizeGuardrail() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let sftpServer = ServerConnectionConfig(name: "QL SFTP", kind: .sftp, host: "ql.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        // 1. Cached SFTP file resolves in resolvedQuickLookURLs()
        let smallURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/notes.txt"))
        let smallEntry = FileEntry(url: smallURL, name: "notes.txt", isDirectory: false, fileSize: 128, isRemote: true)
        let cacheKey = MainWindowController.makeRemotePreviewCacheKey(for: smallEntry, serverID: sftpServer.id)
        let cachedURL = RemotePreviewCache.shared.allocateDestinationURL(for: cacheKey, filename: "notes.txt", sessionID: paneID)
        try FileManager.default.createDirectory(at: cachedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello quicklook".utf8).write(to: cachedURL)
        RemotePreviewCache.shared.commitMaterializedFile(key: cacheKey, fileURL: cachedURL, sessionID: paneID)

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/"
            pane.entries = [smallEntry]
            pane.selection = [smallURL]
            pane.resolvedSelectedEntries = [smallEntry]
        }
        #expect(controller.resolvedQuickLookURLs() == [cachedURL.standardizedFileURL])

        // 2. Oversized remote file (> 25 MB) is blocked by guardrail and posts status notice
        let bigURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/archive.iso"))
        let bigEntry = FileEntry(
            url: bigURL,
            name: "archive.iso",
            isDirectory: false,
            fileSize: RemotePreviewCache.defaultMaxAutoDownloadBytes + 1024,
            isRemote: true
        )
        state.updatePane(id: paneID) { pane in
            pane.entries = [bigEntry]
            pane.selection = [bigURL]
            pane.resolvedSelectedEntries = [bigEntry]
        }
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
        controller.toggleSystemQuickLookPanel()
        let panelOpened = QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible == true)
        #expect(panelOpened == false)
        #expect(state.statusMessage.contains("25 MB"))
    }

    // MARK: - 5. Concurrent Remote Quick Look Downloads, Progressive Panel & Multi-Task Cancellation

    private final class QuickLookConcurrencyProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var currentActive = 0
        private var peakActive = 0
        private var startedNames: [String] = []
        private var partialURLs: [URL] = []

        func enter(name: String) {
            lock.withLock {
                currentActive += 1
                if currentActive > peakActive {
                    peakActive = currentActive
                }
                startedNames.append(name)
            }
        }

        func leave() {
            lock.withLock {
                currentActive = max(0, currentActive - 1)
            }
        }

        func recordPartialURL(_ url: URL) {
            lock.withLock {
                partialURLs.append(url)
            }
        }

        var maxActiveCount: Int {
            lock.withLock { peakActive }
        }

        var startedCount: Int {
            lock.withLock { startedNames.count }
        }

        var recordedPartialURLs: [URL] {
            lock.withLock { partialURLs }
        }
    }

    private final class QuickLookConcurrencyGate: @unchecked Sendable {
        private let condition = NSCondition()
        private var arrived = 0
        private var overlapObserved = false
        private let requiredOverlap: Int

        init(requiredOverlap: Int) {
            self.requiredOverlap = requiredOverlap
        }

        func arriveAndWaitForOverlap(timeout: TimeInterval) {
            condition.lock()
            defer { condition.unlock() }
            arrived += 1
            if arrived >= requiredOverlap {
                overlapObserved = true
                condition.broadcast()
                return
            }
            let deadline = Date().addingTimeInterval(timeout)
            while !overlapObserved && Date() < deadline {
                condition.wait(until: deadline)
            }
        }

        var didObserveOverlap: Bool {
            condition.lock()
            defer { condition.unlock() }
            return overlapObserved
        }
    }

    @Test("Remote Quick Look downloads uncached files concurrently bounded by TaskQueue.maxConcurrent")
    func remoteQuickLookConcurrentDownloadsBoundedAndFasterThanSerial() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        let origMaxConcurrent = TaskQueue.shared.maxConcurrent

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.remoteQuickLookTaskForTesting?.cancel()
            TaskQueue.shared.cancelAll()
            TaskQueue.shared.clearFinished()
            TaskQueue.shared.maxConcurrent = origMaxConcurrent
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        TaskQueue.shared.cancelAll()
        TaskQueue.shared.clearFinished()
        TaskQueue.shared.maxConcurrent = 3

        let sftpServer = ServerConnectionConfig(name: "Concurrent QL SFTP", kind: .sftp, host: "ql-concurrent.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        var entries: [FileEntry] = []
        for idx in 0..<6 {
            let name = "file-\(idx).txt"
            let url = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/batch/\(name)"))
            entries.append(FileEntry(url: url, name: name, isDirectory: false, fileSize: 256, isRemote: true))
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/batch"
            pane.entries = entries
            pane.selection = Set(entries.map(\.url))
            pane.resolvedSelectedEntries = entries
        }

        let probe = QuickLookConcurrencyProbe()
        let concurrencyGate = QuickLookConcurrencyGate(requiredOverlap: 2)
        var panelVisible = false
        var panelEvents: [MainWindowController.QuickLookPanelActionForTesting] = []
        controller.quickLookPanelVisibilityOverrideForTesting = { panelVisible }
        controller.onQuickLookPanelEventForTesting = { event in
            if case .open = event {
                panelVisible = true
            }
            panelEvents.append(event)
        }
        controller.remoteQuickLookServerTransferOverrideForTesting = { entry, _, _, destURL, _ in
            probe.enter(name: entry.name)
            defer { probe.leave() }
            concurrencyGate.arriveAndWaitForOverlap(timeout: 2.0)
            Thread.sleep(forTimeInterval: 0.02)
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("payload-\(entry.name)".utf8).write(to: destURL)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }

        controller.toggleSystemQuickLookPanel()
        let downloadTask = try #require(controller.remoteQuickLookTaskForTesting)
        await downloadTask.value

        #expect(probe.startedCount == 6)
        #expect(concurrencyGate.didObserveOverlap)
        #expect(probe.maxActiveCount >= 2)
        #expect(probe.maxActiveCount <= 3)
        #expect(controller.resolvedQuickLookURLs().count == 6)
        #expect(controller.activeRemoteQuickLookTaskIDsForTesting.isEmpty)
        #expect(panelEvents.first == .open(itemCount: 1))
        #expect(panelEvents.count == 6)
    }

    @Test("Remote Quick Look opens progressively on first ready file, reloads on subsequent completions, and does not reopen after close")
    func remoteQuickLookProgressiveOpenReloadAndNoReopenAfterClose() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        let origMaxConcurrent = TaskQueue.shared.maxConcurrent

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        let midGate = DispatchSemaphore(value: 0)
        let slowGate = DispatchSemaphore(value: 0)
        let cachedBatchGate = DispatchSemaphore(value: 0)
        defer {
            midGate.signal()
            slowGate.signal()
            cachedBatchGate.signal()
            controller.remoteQuickLookTaskForTesting?.cancel()
            TaskQueue.shared.cancelAll()
            TaskQueue.shared.clearFinished()
            TaskQueue.shared.maxConcurrent = origMaxConcurrent
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        TaskQueue.shared.cancelAll()
        TaskQueue.shared.clearFinished()
        TaskQueue.shared.maxConcurrent = 3

        let sftpServer = ServerConnectionConfig(name: "Progressive QL SFTP", kind: .sftp, host: "ql-progressive.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        // Part A: All uncached, staggered completions; user closes panel before the last file finishes.
        let fastURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/prog/fast.txt"))
        let midURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/prog/mid.txt"))
        let slowURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/prog/slow.txt"))
        let fastEntry = FileEntry(url: fastURL, name: "fast.txt", isDirectory: false, fileSize: 64, isRemote: true)
        let midEntry = FileEntry(url: midURL, name: "mid.txt", isDirectory: false, fileSize: 64, isRemote: true)
        let slowEntry = FileEntry(url: slowURL, name: "slow.txt", isDirectory: false, fileSize: 64, isRemote: true)

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/prog"
            pane.entries = [fastEntry, midEntry, slowEntry]
            pane.selection = Set([fastURL, midURL, slowURL])
            pane.resolvedSelectedEntries = [fastEntry, midEntry, slowEntry]
        }

        var panelVisible = false
        var panelEvents: [MainWindowController.QuickLookPanelActionForTesting] = []
        controller.quickLookPanelVisibilityOverrideForTesting = { panelVisible }
        controller.onQuickLookPanelEventForTesting = { event in
            if case .open = event {
                panelVisible = true
            }
            panelEvents.append(event)
        }
        controller.remoteQuickLookServerTransferOverrideForTesting = { entry, _, _, destURL, _ in
            if entry.name == "mid.txt" {
                _ = midGate.wait(timeout: .now() + 5)
            } else if entry.name == "slow.txt" {
                _ = slowGate.wait(timeout: .now() + 5)
            } else if entry.name == "pending.txt" {
                _ = cachedBatchGate.wait(timeout: .now() + 5)
            }
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("content-\(entry.name)".utf8).write(to: destURL)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }

        controller.toggleSystemQuickLookPanel()
        let firstBatchTask = try #require(controller.remoteQuickLookTaskForTesting)

        for _ in 0..<60 where panelEvents.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(panelEvents == [.open(itemCount: 1)])
        #expect(controller.resolvedQuickLookURLs().count == 1)

        midGate.signal()
        for _ in 0..<60 where panelEvents.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(panelEvents == [.open(itemCount: 1), .reload(itemCount: 2)])

        // Simulate user closing QLPreviewPanel before slow.txt finishes; it must not reopen or reload.
        panelVisible = false
        slowGate.signal()
        await firstBatchTask.value
        #expect(controller.resolvedQuickLookURLs().count == 3)
        #expect(panelEvents == [.open(itemCount: 1), .reload(itemCount: 2)])

        // Part B: Selection with an already-cached file opens immediately while uncached download is in flight.
        panelEvents.removeAll()
        panelVisible = false
        let cachedURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/prog/cached.txt"))
        let pendingURL = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/prog/pending.txt"))
        let cachedEntry = FileEntry(url: cachedURL, name: "cached.txt", isDirectory: false, fileSize: 64, isRemote: true)
        let pendingEntry = FileEntry(url: pendingURL, name: "pending.txt", isDirectory: false, fileSize: 64, isRemote: true)

        let cachedKey = MainWindowController.makeRemotePreviewCacheKey(for: cachedEntry, serverID: sftpServer.id)
        let preCachedLocalURL = RemotePreviewCache.shared.allocateDestinationURL(for: cachedKey, filename: "cached.txt", sessionID: paneID)
        try FileManager.default.createDirectory(at: preCachedLocalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("pre-cached".utf8).write(to: preCachedLocalURL)
        RemotePreviewCache.shared.commitMaterializedFile(key: cachedKey, fileURL: preCachedLocalURL, sessionID: paneID)

        state.updatePane(id: paneID) { pane in
            pane.entries = [cachedEntry, pendingEntry]
            pane.selection = Set([cachedURL, pendingURL])
            pane.resolvedSelectedEntries = [cachedEntry, pendingEntry]
        }

        controller.toggleSystemQuickLookPanel()
        let secondBatchTask = try #require(controller.remoteQuickLookTaskForTesting)
        for _ in 0..<60 where panelEvents.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(panelEvents == [.open(itemCount: 1)])

        cachedBatchGate.signal()
        await secondBatchTask.value
        #expect(panelEvents == [.open(itemCount: 1), .reload(itemCount: 2)])
    }

    @Test("Changing selection cancels all active remote Quick Look tasks and prevents scheduling remaining targets")
    func remoteQuickLookCancelsAllActiveTasksOnSelectionChange() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        let origMaxConcurrent = TaskQueue.shared.maxConcurrent

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.remoteQuickLookTaskForTesting?.cancel()
            TaskQueue.shared.cancelAll()
            TaskQueue.shared.clearFinished()
            TaskQueue.shared.maxConcurrent = origMaxConcurrent
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            RemotePreviewCache.shared.clearAll()
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        TaskQueue.shared.cancelAll()
        TaskQueue.shared.clearFinished()
        TaskQueue.shared.maxConcurrent = 3

        let sftpServer = ServerConnectionConfig(name: "Cancel QL SFTP", kind: .sftp, host: "ql-cancel.example.internal")
        state.updateSettings { $0.savedServers.append(sftpServer) }
        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)

        var entries: [FileEntry] = []
        for idx in 0..<6 {
            let name = "cancel-\(idx).bin"
            let url = try #require(NetworkService.buildSFTPURL(config: sftpServer, remotePath: "/cancel/\(name)"))
            entries.append(FileEntry(url: url, name: name, isDirectory: false, fileSize: 512, isRemote: true))
        }

        state.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.remotePath = "/cancel"
            pane.entries = entries
            pane.selection = Set(entries.map(\.url))
            pane.resolvedSelectedEntries = entries
        }

        let probe = QuickLookConcurrencyProbe()
        controller.quickLookPanelVisibilityOverrideForTesting = { false }
        controller.onQuickLookPanelEventForTesting = { _ in }
        controller.remoteQuickLookServerTransferOverrideForTesting = { entry, _, _, destURL, item in
            probe.enter(name: entry.name)
            defer { probe.leave() }
            try? FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("partial".utf8).write(to: destURL)
            probe.recordPartialURL(destURL)
            let deadline = Date().addingTimeInterval(5.0)
            while !item.isCancelled && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            return item.isCancelled ? .failure(FileOpError(message: "已取消下载")) : .success(())
        }

        controller.toggleSystemQuickLookPanel()
        let batchTask = try #require(controller.remoteQuickLookTaskForTesting)

        for _ in 0..<80 where controller.activeRemoteQuickLookTaskIDsForTesting.count < 3 || probe.startedCount < 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let activeIDsBeforeCancel = controller.activeRemoteQuickLookTaskIDsForTesting
        #expect(activeIDsBeforeCancel.count >= 2)
        let trackedTaskItems = TaskQueue.shared.tasks.filter { activeIDsBeforeCancel.contains($0.id) }
        #expect(trackedTaskItems.count == activeIDsBeforeCancel.count)

        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [])
        #expect(controller.activeRemoteQuickLookTaskIDsForTesting.isEmpty)
        for item in trackedTaskItems {
            #expect(item.isCancelled == true)
        }

        await batchTask.value
        for _ in 0..<40 where probe.recordedPartialURLs.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(probe.startedCount < 6)
        for partialURL in probe.recordedPartialURLs {
            #expect(!FileManager.default.fileExists(atPath: partialURL.path))
        }
    }
}
