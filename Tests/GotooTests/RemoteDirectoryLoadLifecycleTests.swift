import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Remote Directory Load Lifecycle", .serialized)
@MainActor
struct RemoteDirectoryLoadLifecycleTests {

    private func makeIsolatedState(name: String) throws -> (state: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-load-\(name)-\(UUID().uuidString)", isDirectory: true)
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
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        controller.window?.orderOut(nil)
    }

    @Test("RemoteDirectoryLoadDescriptor preserves per-protocol labels, flags, and sync timing")
    func descriptorParityAcrossProtocols() throws {
        let ftpConfig = ServerConnectionConfig(name: "NAS FTP", kind: .ftp, host: "ftp.example.com")
        let webdavConfig = ServerConnectionConfig(name: "Nextcloud", kind: .webdav, host: "dav.example.com")
        let sftpConfig = ServerConnectionConfig(name: "Prod Box", kind: .sftp, host: "sftp.example.com")
        let sshConfig = ServerConnectionConfig(name: "Shell", kind: .ssh, host: "ssh.example.com")
        let smbConfig = ServerConnectionConfig(name: "Share", kind: .smb, host: "smb.example.com")

        let ftp = try #require(RemoteDirectoryLoadDescriptor.make(for: ftpConfig, requestedPath: "/pub"))
        #expect(ftp.source == .ftp(serverID: ftpConfig.id, path: "/pub"))
        #expect(ftp.protocolDisplayName == "FTP")
        #expect(ftp.loadingOverlayMessage == "正在读取 FTP 目录：NAS FTP…")
        #expect(ftp.loadingStatusMessage == "正在读取 FTP 目录…")
        #expect(ftp.failureOverlayTitle == "FTP 读取失败")
        #expect(ftp.failureNotificationTitle == "FTP 连接失败")
        #expect(!ftp.setsRemoteSearchScope)
        #expect(ftp.checksCurrentURLForFolderChange)
        #expect(ftp.propagatesSyncBeforeFetch)

        let webdav = try #require(RemoteDirectoryLoadDescriptor.make(for: webdavConfig, requestedPath: "/docs"))
        #expect(webdav.source == .webdav(serverID: webdavConfig.id, path: "/docs"))
        #expect(webdav.protocolDisplayName == "WebDAV")
        #expect(webdav.loadingOverlayMessage == "正在连接 WebDAV：Nextcloud…")
        #expect(webdav.loadingStatusMessage == "正在连接 WebDAV：Nextcloud…")
        #expect(webdav.failureOverlayTitle == "WebDAV 连接失败")
        #expect(webdav.failureNotificationTitle == "WebDAV 连接失败")
        #expect(webdav.setsRemoteSearchScope)
        #expect(webdav.checksCurrentURLForFolderChange)
        #expect(webdav.propagatesSyncBeforeFetch)

        let sftp = try #require(RemoteDirectoryLoadDescriptor.make(for: sftpConfig, requestedPath: "/srv"))
        #expect(sftp.source == .sftp(serverID: sftpConfig.id, path: "/srv"))
        #expect(sftp.protocolDisplayName == "SFTP")
        #expect(sftp.loadingOverlayMessage == "正在读取 SFTP 目录：Prod Box…")
        #expect(sftp.loadingStatusMessage == "正在读取 SFTP 目录…")
        #expect(sftp.failureOverlayTitle == "SFTP 读取失败")
        #expect(sftp.failureNotificationTitle == "SFTP 连接失败")
        #expect(sftp.setsRemoteSearchScope)
        #expect(!sftp.checksCurrentURLForFolderChange)
        #expect(!sftp.propagatesSyncBeforeFetch)

        #expect(RemoteDirectoryLoadDescriptor.make(for: sshConfig, requestedPath: "/") == nil)
        #expect(RemoteDirectoryLoadDescriptor.make(for: smbConfig, requestedPath: "/") == nil)
    }

    @Test("Pre-load helper resets search and cloud state, updates history, clears entries on folder change, and preserves FTP searchScope")
    func prepareRemoteDirectoryLoadResetsPaneState() throws {
        _ = NSApplication.shared
        let (state, dir) = try makeIsolatedState(name: "prepare")
        let controller = makeController(state: state, folderURL: dir)
        defer {
            closeController(controller)
            try? FileManager.default.removeItem(at: dir)
        }

        let paneID = try #require(state.activePane?.id)
        let originalURL = dir
        let existingEntry = FileEntry(url: dir.appendingPathComponent("old.txt"), isDirectory: false)
        let cloudID = UUID()

        state.updatePane(id: paneID) { p in
            p.currentURL = originalURL
            p.forwardStack = [dir.appendingPathComponent("forward")]
            p.isSearching = true
            p.searchQuery = "invoice"
            p.searchScope = .currentFolder
            p.selection = [existingEntry.url]
            p.resolvedSelectedEntries = [existingEntry]
            p.entries = [existingEntry]
            p.activeCloudAccountID = cloudID
            p.cloudFolderID = "folder-1"
            p.cloudBreadcrumbs = [CloudBreadcrumb(id: "folder-1", name: "Drive")]
        }

        // 1. FTP pre-load preserves existing searchScope (.currentFolder) while clearing search/cloud/entries
        let ftpConfig = ServerConnectionConfig(name: "FTP Server", kind: .ftp, host: "ftp.example.com")
        let ftpURL = RemoteLocationURL.make(serverID: ftpConfig.id, remotePath: "/pub")
        let ftpDescriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: ftpConfig, requestedPath: "/pub"))
        controller.prepareRemoteDirectoryLoadForTesting(
            descriptor: ftpDescriptor,
            config: ftpConfig,
            requestedPath: "/pub",
            targetURL: ftpURL,
            into: paneID,
            recordHistory: true
        )

        let paneAfterFTP = try #require(state.activePane)
        #expect(paneAfterFTP.currentURL == ftpURL)
        #expect(paneAfterFTP.backStack == [originalURL])
        #expect(paneAfterFTP.forwardStack.isEmpty)
        #expect(!paneAfterFTP.isSearching)
        #expect(paneAfterFTP.searchQuery.isEmpty)
        #expect(paneAfterFTP.searchScope == .currentFolder)
        #expect(paneAfterFTP.selection.isEmpty)
        #expect(paneAfterFTP.resolvedSelectedEntries.isEmpty)
        #expect(paneAfterFTP.activeServerID == ftpConfig.id)
        #expect(paneAfterFTP.remotePath == "/pub")
        #expect(paneAfterFTP.activeCloudAccountID == nil)
        #expect(paneAfterFTP.cloudFolderID == nil)
        #expect(paneAfterFTP.cloudBreadcrumbs.isEmpty)
        #expect(paneAfterFTP.entries.isEmpty)
        #expect(paneAfterFTP.loadState == .loading(source: ftpDescriptor.source, message: "正在读取 FTP 目录：FTP Server…"))
        #expect(state.statusMessage == "正在读取 FTP 目录…")

        // 2. WebDAV pre-load sets searchScope = .remote; reloading same folder keeps existing entries
        let davConfig = ServerConnectionConfig(name: "DAV Server", kind: .webdav, host: "dav.example.com")
        let davURL = RemoteLocationURL.make(serverID: davConfig.id, remotePath: "/docs")
        let davDescriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: davConfig, requestedPath: "/docs"))
        let davEntry = FileEntry(url: RemoteLocationURL.make(serverID: davConfig.id, remotePath: "/docs/a.txt"), isDirectory: false, isRemote: true)
        state.updatePane(id: paneID) { p in
            p.currentURL = davURL
            p.activeServerID = davConfig.id
            p.remotePath = "/docs"
            p.entries = [davEntry]
        }

        controller.prepareRemoteDirectoryLoadForTesting(
            descriptor: davDescriptor,
            config: davConfig,
            requestedPath: "/docs",
            targetURL: davURL,
            into: paneID,
            recordHistory: true
        )

        let paneAfterDAV = try #require(state.activePane)
        #expect(paneAfterDAV.searchScope == .remote)
        #expect(paneAfterDAV.entries == [davEntry])
        #expect(paneAfterDAV.loadState == .loading(source: davDescriptor.source, message: "正在连接 WebDAV：DAV Server…"))
        #expect(state.statusMessage == "正在连接 WebDAV：DAV Server…")
    }

    @Test("Stale remote load token rejects both success and failure completions")
    func staleTokenRejectsSuccessAndFailure() throws {
        _ = NSApplication.shared
        let (state, dir) = try makeIsolatedState(name: "stale-token")
        let controller = makeController(state: state, folderURL: dir)
        defer {
            closeController(controller)
            try? FileManager.default.removeItem(at: dir)
        }

        let paneID = try #require(state.activePane?.id)
        let config = ServerConnectionConfig(name: "SFTP Box", kind: .sftp, host: "sftp.example.com")
        let targetURL = RemoteLocationURL.make(serverID: config.id, remotePath: "/data")
        let descriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: config, requestedPath: "/data"))

        let staleToken = controller.beginPaneLoadForTesting(for: paneID)
        _ = controller.beginPaneLoadForTesting(for: paneID)  // supersedes staleToken

        let baselineURL = try #require(state.activePane?.currentURL)
        let baselineStatus = state.statusMessage

        let remoteItem = FileEntry(
            url: RemoteLocationURL.make(serverID: config.id, remotePath: "/data/report.pdf"),
            isDirectory: false,
            isRemote: true
        )
        controller.completeRemoteDirectoryLoadSuccessForTesting(
            descriptor: descriptor,
            config: config,
            paneID: paneID,
            reqToken: staleToken,
            resolvedPath: "/data",
            resolvedURL: targetURL,
            items: [remoteItem]
        )

        let paneAfterStaleSuccess = try #require(state.activePane)
        #expect(paneAfterStaleSuccess.currentURL == baselineURL)
        #expect(paneAfterStaleSuccess.entries.isEmpty)
        #expect(state.remoteServerHealth[config.id] == nil)
        #expect(state.statusMessage == baselineStatus)

        controller.completeRemoteDirectoryLoadFailureForTesting(
            descriptor: descriptor,
            config: config,
            paneID: paneID,
            reqToken: staleToken,
            error: FileOpError(message: "Connection refused")
        )

        let paneAfterStaleFailure = try #require(state.activePane)
        #expect(paneAfterStaleFailure.loadState == .idle)
        #expect(state.remoteServerHealth[config.id] == nil)
        #expect(state.statusMessage == baselineStatus)
    }

    @Test("Success helper evicts archive cache, clears localLoadError via idle state, restores folder sort preferences, and sorts entries")
    func successEvictsArchiveCacheAndRestoresSortPreference() throws {
        _ = NSApplication.shared
        let (state, dir) = try makeIsolatedState(name: "success")
        let controller = makeController(state: state, folderURL: dir)
        let paneID = try #require(state.activePane?.id)
        let archiveURL = dir.appendingPathComponent("bundle.zip")
        let sessionCacheDir = ArchivePreviewCache.shared.rootDirectory.appendingPathComponent(paneID.uuidString, isDirectory: true)
        defer {
            ArchivePreviewCache.shared.evictSession(paneID)
            ArchiveSessionPasswordStore.shared.clearSession(paneID)
            closeController(controller)
            try? FileManager.default.removeItem(at: dir)
        }

        // Seed archive session cache, password store, and localLoadError on the pane
        try FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: sessionCacheDir.appendingPathComponent("member.txt"))
        ArchiveSessionPasswordStore.shared.setPassword("secret-pass", for: archiveURL, sessionID: paneID)

        state.updatePane(id: paneID) { p in
            p.activeArchiveURL = archiveURL
            p.archiveInternalPath = "nested/"
            p.loadState = .failed(
                source: .archiveDirectory(archiveURL: archiveURL, internalPath: "nested/"),
                title: "Archive failed",
                message: "archive error",
                actions: [.retry]
            )
            p.localLoadError = .notFound(path: "/nonexistent")
        }
        #expect(state.activePane?.localLoadError != nil)
        #expect(FileManager.default.fileExists(atPath: sessionCacheDir.path))
        #expect(ArchiveSessionPasswordStore.shared.password(for: archiveURL, sessionID: paneID) == "secret-pass")

        // Configure remembered folder sort preference for the target remote URL
        let ftpConfig = ServerConnectionConfig(name: "Archive FTP", kind: .ftp, host: "ftp.example.com")
        let resolvedURL = RemoteLocationURL.make(serverID: ftpConfig.id, remotePath: "/releases")
        let ftpDescriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: ftpConfig, requestedPath: "/releases"))
        state.updateSettings { s in
            s.rememberFolderSort = true
            s.setFolderSortPreference(
                FolderSortPreference(sortKey: .name, sortAscending: false, groupBy: .kind),
                for: resolvedURL
            )
        }

        let token = controller.beginPaneLoadForTesting(for: paneID)
        let alpha = FileEntry(
            url: RemoteLocationURL.make(serverID: ftpConfig.id, remotePath: "/releases/alpha.txt"),
            name: "alpha.txt",
            isDirectory: false,
            isRemote: true
        )
        let zulu = FileEntry(
            url: RemoteLocationURL.make(serverID: ftpConfig.id, remotePath: "/releases/zulu.txt"),
            name: "zulu.txt",
            isDirectory: false,
            isRemote: true
        )

        controller.completeRemoteDirectoryLoadSuccessForTesting(
            descriptor: ftpDescriptor,
            config: ftpConfig,
            paneID: paneID,
            reqToken: token,
            resolvedPath: "/releases",
            resolvedURL: resolvedURL,
            items: [alpha, zulu]
        )

        let pane = try #require(state.activePane)
        #expect(pane.currentURL == resolvedURL)
        #expect(pane.remotePath == "/releases")
        #expect(pane.activeServerID == ftpConfig.id)
        #expect(pane.activeArchiveURL == nil)
        #expect(pane.archiveInternalPath.isEmpty)
        #expect(pane.archiveAllEntries.isEmpty)
        #expect(pane.loadState == .idle)
        ArchivePreviewCache.shared.waitForPendingCleanups()
        #expect(pane.localLoadError == nil)
        #expect(!FileManager.default.fileExists(atPath: sessionCacheDir.path))
        #expect(ArchiveSessionPasswordStore.shared.password(for: archiveURL, sessionID: paneID) == nil)
        #expect(pane.sortKey == .name)
        #expect(!pane.sortAscending)
        #expect(pane.groupBy == .kind)
        #expect(pane.entries.map(\.name) == ["zulu.txt", "alpha.txt"])
        #expect(state.remoteServerHealth[ftpConfig.id] == .connected)
        #expect(state.statusMessage == "FTP 已连接 · 2 项")
    }

    @Test("Failure helper sets health, status, and overlay actions with optional goBack")
    func failureSetsOverlayActionsAndHealth() throws {
        _ = NSApplication.shared
        let (state, dir) = try makeIsolatedState(name: "failure")
        let controller = makeController(state: state, folderURL: dir)
        defer {
            closeController(controller)
            try? FileManager.default.removeItem(at: dir)
        }

        let paneID = try #require(state.activePane?.id)
        let webdavConfig = ServerConnectionConfig(name: "Cloud DAV", kind: .webdav, host: "dav.example.com")
        let descriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: webdavConfig, requestedPath: "/team"))

        // 1. Without back history: actions are [.retry, .editServer]
        state.updatePane(id: paneID) { p in
            p.backStack = []
        }
        let token1 = controller.beginPaneLoadForTesting(for: paneID)
        controller.completeRemoteDirectoryLoadFailureForTesting(
            descriptor: descriptor,
            config: webdavConfig,
            paneID: paneID,
            reqToken: token1,
            error: FileOpError(message: "503 Service Unavailable")
        )

        let paneWithoutBack = try #require(state.activePane)
        #expect(state.remoteServerHealth[webdavConfig.id] == .failed("503 Service Unavailable"))
        #expect(state.statusMessage == "503 Service Unavailable")
        #expect(state.statusSeverity == .error)
        #expect(
            paneWithoutBack.loadState
                == .failed(
                    source: descriptor.source,
                    title: "WebDAV 连接失败",
                    message: "503 Service Unavailable",
                    actions: [.retry, .viewProtocolTranscript, .editServer(serverID: webdavConfig.id)]
                )
        )

        // 2. With back history: actions include .goBack
        let sftpConfig = ServerConnectionConfig(name: "Prod SFTP", kind: .sftp, host: "sftp.example.com")
        let sftpDescriptor = try #require(RemoteDirectoryLoadDescriptor.make(for: sftpConfig, requestedPath: "/var/log"))
        state.updatePane(id: paneID) { p in
            p.backStack = [dir]
        }
        let token2 = controller.beginPaneLoadForTesting(for: paneID)
        controller.completeRemoteDirectoryLoadFailureForTesting(
            descriptor: sftpDescriptor,
            config: sftpConfig,
            paneID: paneID,
            reqToken: token2,
            error: FileOpError(message: "Authentication failed")
        )

        let paneWithBack = try #require(state.activePane)
        #expect(state.remoteServerHealth[sftpConfig.id] == .failed("Authentication failed"))
        #expect(
            paneWithBack.loadState
                == .failed(
                    source: sftpDescriptor.source,
                    title: "SFTP 读取失败",
                    message: "Authentication failed",
                    actions: [.retry, .viewProtocolTranscript, .editServer(serverID: sftpConfig.id), .goBack]
                )
        )
    }
}
