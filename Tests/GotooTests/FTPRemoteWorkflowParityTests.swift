import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class LockedFTPTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var _createdDirs: [String] = []
    private var _uploadedPaths: [String: Data] = [:]
    private var _deletedPaths: [String] = []
    private var _downloadedPaths: [String] = []
    private var _cancelled = false

    var createdDirs: [String] { lock.withLock { _createdDirs } }
    var uploadedPaths: [String: Data] { lock.withLock { _uploadedPaths } }
    var deletedPaths: [String] { lock.withLock { _deletedPaths } }
    var downloadedPaths: [String] { lock.withLock { _downloadedPaths } }
    var isCancelled: Bool { lock.withLock { _cancelled } }

    func recordCreatedDir(_ path: String) {
        lock.withLock { _createdDirs.append(path) }
    }

    func recordUpload(path: String, data: Data) {
        lock.withLock { _uploadedPaths[path] = data }
    }

    func recordDelete(_ path: String) {
        lock.withLock { _deletedPaths.append(path) }
    }

    func recordDownload(_ path: String) {
        lock.withLock { _downloadedPaths.append(path) }
    }

    func cancel() {
        lock.withLock { _cancelled = true }
    }
}

@Suite("FTP Remote Workflow Parity Tests", .serialized)
@MainActor
struct FTPRemoteWorkflowParityTests {

    private func makeTempDir(_ prefix: String = "gotoo-ftp-parity-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. RemoteEditTarget.ftp & RemoteEditSessionWatcher

    @Test("RemoteEditSessionWatcher registers and detects edits for RemoteEditTarget.ftp sessions")
    func remoteEditSessionWatcherSupportsFTPTarget() async throws {
        let tempDir = try makeTempDir("gotoo-ftp-edit")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("nginx.conf")
        try Data("worker_processes 1;\n".utf8).write(to: fileURL)

        let ftpConfig = ServerConnectionConfig(
            name: "Prod FTP",
            kind: .ftp,
            host: "ftp.example.internal",
            port: 21,
            username: "deploy",
            basePath: "/etc/nginx",
            useTLS: true
        )
        let paneID = UUID()
        let session = RemoteEditSession(
            paneID: paneID,
            localURL: fileURL,
            displayName: "nginx.conf",
            target: .ftp(
                config: ftpConfig,
                remotePath: "/etc/nginx/nginx.conf",
                password: "secret",
                tailscaleRoute: nil
            ),
            isCachedInRemotePreviewCache: false
        )

        let watcher = RemoteEditSessionWatcher(debounceInterval: 0.08, rearmDelay: 0.05)
        defer { watcher.stopAll() }

        var detectedSession: RemoteEditSession?
        watcher.onSaveDetected = { saved in
            detectedSession = saved
        }

        watcher.register(session: session)
        #expect(watcher.isWatching(url: fileURL) == true)
        #expect(watcher.activeSessionCount == 1)

        try await Task.sleep(for: .milliseconds(100))
        try Data("worker_processes 4;\n".utf8).write(to: fileURL)

        for _ in 0..<40 where detectedSession == nil {
            try await Task.sleep(for: .milliseconds(25))
        }

        let observed = try #require(detectedSession)
        #expect(observed.paneID == paneID)
        #expect(observed.displayName == "nginx.conf")
        if case .ftp(let cfg, let remotePath, let password, _) = observed.target {
            #expect(cfg.id == ftpConfig.id)
            #expect(remotePath == "/etc/nginx/nginx.conf")
            #expect(password == "secret")
        } else {
            Issue.record("Expected RemoteEditTarget.ftp")
        }
    }

    // MARK: - 2. DragDropHelper resolveServerConfig & pasteboardWriter for ftp / ftps

    @Test("FileDragDrop resolves saved FTP, explicit FTPS, and implicit FTPS configs and builds file promises")
    func dragDropSupportsFTPAndFTPS() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origResolver = FileDragDrop.transientServerResolver
        defer {
            FileDragDrop.transientServerResolver = origResolver
            state.updateSettings { $0 = origSettings }
        }

        let plainFTP = ServerConnectionConfig(
            name: "Plain FTP",
            kind: .ftp,
            host: "plain-ftp.example.internal",
            port: 21,
            username: "alice",
            basePath: "/pub",
            useTLS: false
        )
        let explicitFTPS = ServerConnectionConfig(
            name: "Explicit FTPS",
            kind: .ftp,
            host: "explicit-ftps.example.internal",
            port: 2121,
            username: "bob",
            basePath: "/secure",
            useTLS: true
        )
        let implicitFTPS = ServerConnectionConfig(
            name: "Implicit FTPS",
            kind: .ftp,
            host: "implicit-ftps.example.internal",
            port: 990,
            username: "carol",
            basePath: "/vault",
            useTLS: true
        )

        state.updateSettings { settings in
            settings.savedServers.append(contentsOf: [plainFTP, explicitFTPS, implicitFTPS])
        }
        FileDragDrop.transientServerResolver = nil

        // Plain FTP (ftp://host/...)
        let plainURL = try #require(NetworkService.buildFTPURL(config: plainFTP, remotePath: "/pub/readme.txt"))
        let plainEntry = FileEntry(url: plainURL, name: "readme.txt", isDirectory: false, fileSize: 128, isRemote: true)
        #expect(FileDragDrop.resolveServerConfig(for: plainEntry)?.id == plainFTP.id)
        let plainProvider = try #require(FileDragDrop.pasteboardWriter(for: plainEntry) as? NSFilePromiseProvider)
        #expect(plainProvider.delegate === RemoteFilePromiseProviderDelegate.shared)
        let plainPayload = try #require(plainProvider.userInfo as? RemotePromisePayload)
        if case .ftp(let cfg, let path, _, _) = plainPayload.source {
            #expect(cfg.id == plainFTP.id)
            #expect(path == "/pub/readme.txt")
        } else {
            Issue.record("Expected .ftp RemotePromiseSource for plain FTP")
        }

        // Explicit FTPS on custom port (ftp://host:2121/...)
        let explicitURL = try #require(NetworkService.buildFTPURL(config: explicitFTPS, remotePath: "/secure/cert.pem"))
        let explicitEntry = FileEntry(url: explicitURL, name: "cert.pem", isDirectory: false, fileSize: 256, isRemote: true)
        #expect(FileDragDrop.resolveServerConfig(for: explicitEntry)?.id == explicitFTPS.id)
        let explicitProvider = try #require(FileDragDrop.pasteboardWriter(for: explicitEntry) as? NSFilePromiseProvider)
        let explicitPayload = try #require(explicitProvider.userInfo as? RemotePromisePayload)
        if case .ftp(let cfg, let path, _, _) = explicitPayload.source {
            #expect(cfg.id == explicitFTPS.id)
            #expect(path == "/secure/cert.pem")
        } else {
            Issue.record("Expected .ftp RemotePromiseSource for explicit FTPS")
        }

        // Implicit FTPS on port 990 (ftps://host/...)
        let implicitURL = try #require(NetworkService.buildFTPURL(config: implicitFTPS, remotePath: "/vault/backup.tar"))
        #expect(implicitURL.scheme == "ftps")
        let implicitEntry = FileEntry(url: implicitURL, name: "backup.tar", isDirectory: false, fileSize: 512, isRemote: true)
        #expect(FileDragDrop.resolveServerConfig(for: implicitEntry)?.id == implicitFTPS.id)
        let implicitProvider = try #require(FileDragDrop.pasteboardWriter(for: implicitEntry) as? NSFilePromiseProvider)
        let implicitPayload = try #require(implicitProvider.userInfo as? RemotePromisePayload)
        if case .ftp(let cfg, let path, _, _) = implicitPayload.source {
            #expect(cfg.id == implicitFTPS.id)
            #expect(path == "/vault/backup.tar")
        } else {
            Issue.record("Expected .ftp RemotePromiseSource for implicit FTPS")
        }

        // Remote FTP directory returns nil for file-promise drag-out
        let dirEntry = FileEntry(url: plainURL, name: "subdir", isDirectory: true, isRemote: true)
        #expect(FileDragDrop.pasteboardWriter(for: dirEntry) == nil)
    }

    // MARK: - 3. Recursive FTP Directory Download Traversal

    @Test("FTPService.downloadFTPDirectory mirrors nested trees, skips unsafe paths, breaks cycles, and respects cancellation")
    func recursiveFTPDirectoryDownload() async throws {
        let tempRoot = try makeTempDir("gotoo-ftp-dir-dl")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = ServerConnectionConfig(
            name: "FTP Tree",
            kind: .ftp,
            host: "tree.example.internal",
            port: 21,
            username: "ftpuser",
            useTLS: false
        )

        let rootFileURL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/project/root.txt"))
        let subDirURL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/project/nested", ensureTrailingSlash: true))
        let nestedFileURL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/project/nested/deep.txt"))
        let cycleDirURL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/project", ensureTrailingSlash: true))
        let symlinkDirURL = try #require(FTPService.buildFTPURL(config: config, remotePath: "/project/linkdir", ensureTrailingSlash: true))
        let unsafeURL = try #require(URL(string: "ftp://tree.example.internal/project/escape.txt"))

        let listings: [String: [FileEntry]] = [
            "/project": [
                FileEntry(url: rootFileURL, name: "root.txt", isDirectory: false, fileSize: 5, isRemote: true),
                FileEntry(url: subDirURL, name: "nested", isDirectory: true, isRemote: true),
                FileEntry(url: symlinkDirURL, name: "linkdir", isDirectory: true, isSymlink: true, isRemote: true),
                FileEntry(url: unsafeURL, name: "../escape.txt", isDirectory: false, fileSize: 4, isRemote: true),
            ],
            "/project/nested": [
                FileEntry(url: nestedFileURL, name: "deep.txt", isDirectory: false, fileSize: 4, isRemote: true),
                // Points back to /project to verify cycle tracking prevents infinite recursion
                FileEntry(url: cycleDirURL, name: "loopback", isDirectory: true, isRemote: true),
            ],
        ]

        let destDir = tempRoot.appendingPathComponent("project", isDirectory: true)
        let downloadState = LockedFTPTestState()
        let res = await FTPService.downloadFTPDirectory(
            config: config,
            remotePath: "/project",
            to: destDir,
            listDirectory: { dir in
                .success(listings[dir] ?? [])
            },
            downloadFile: { remotePath, localURL in
                downloadState.recordDownload(remotePath)
                do {
                    try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("data:\(remotePath)".utf8).write(to: localURL)
                    return .success(())
                } catch {
                    return .failure(FileOpError(message: error.localizedDescription))
                }
            }
        )

        if case .failure(let err) = res {
            Issue.record("Expected recursive FTP download to succeed, got: \(err.message)")
        }

        let localRootFile = destDir.appendingPathComponent("root.txt")
        let localNestedFile = destDir.appendingPathComponent("nested/deep.txt")
        let escapedFile = tempRoot.appendingPathComponent("escape.txt")

        #expect(FileManager.default.fileExists(atPath: localRootFile.path))
        #expect(FileManager.default.fileExists(atPath: localNestedFile.path))
        #expect(FileQuarantine.hasQuarantineAttribute(at: localRootFile))
        #expect(FileQuarantine.hasQuarantineAttribute(at: localNestedFile))
        #expect(!FileManager.default.fileExists(atPath: escapedFile.path))
        #expect(!FileManager.default.fileExists(atPath: destDir.appendingPathComponent("linkdir").path))
        #expect(downloadState.downloadedPaths == ["/project/root.txt", "/project/nested/deep.txt"])

        // Cancellation stops before downloading files
        let cancelledDir = tempRoot.appendingPathComponent("cancelled", isDirectory: true)
        let cancelState = LockedFTPTestState()
        cancelState.cancel()
        let cancelRes = await FTPService.downloadFTPDirectory(
            config: config,
            remotePath: "/project",
            to: cancelledDir,
            isCancelled: { cancelState.isCancelled },
            listDirectory: { _ in .success(listings["/project"] ?? []) },
            downloadFile: { _, _ in .success(()) }
        )
        if case .success = cancelRes {
            Issue.record("Expected cancelled FTP directory download to fail")
        }
    }

    // MARK: - 4. FTPSyncEndpoint & FolderSyncWindow Endpoint Menu

    @Test("FTPSyncEndpoint enforces conservative concurrency, path sanitization, and full SyncEndpoint operations")
    func ftpSyncEndpointOperations() async throws {
        let tempDir = try makeTempDir("gotoo-ftp-sync-ep")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ftpsConfig = ServerConnectionConfig(
            name: "Release FTPS",
            kind: .ftp,
            host: "sync.example.internal",
            port: 990,
            username: "syncer",
            basePath: "/releases",
            useTLS: true
        )

        let tracker = LockedFTPTestState()
        let remoteFileURL = try #require(FTPService.buildFTPURL(config: ftpsConfig, remotePath: "/releases/app.zip"))
        let subDirURL = try #require(FTPService.buildFTPURL(config: ftpsConfig, remotePath: "/releases/notes", ensureTrailingSlash: true))
        let noteFileURL = try #require(FTPService.buildFTPURL(config: ftpsConfig, remotePath: "/releases/notes/v1.md"))
        let modified = Date(timeIntervalSince1970: 1_700_000_000)

        let ops = FTPSyncOperations(
            listDirectory: { _, remotePath, _, _ in
                switch remotePath {
                case "/releases":
                    return .success([
                        FileEntry(url: remoteFileURL, name: "app.zip", isDirectory: false, fileSize: 1024, modificationDate: modified, isRemote: true),
                        FileEntry(url: subDirURL, name: "notes", isDirectory: true, isRemote: true),
                    ])
                case "/releases/notes":
                    return .success([
                        FileEntry(url: noteFileURL, name: "v1.md", isDirectory: false, fileSize: 64, modificationDate: modified, isRemote: true)
                    ])
                default:
                    return .success([])
                }
            },
            downloadFile: { _, remotePath, destination, _, _, _ in
                do {
                    try Data("downloaded:\(remotePath)".utf8).write(to: destination)
                    return .success(())
                } catch {
                    return .failure(FileOpError(message: error.localizedDescription))
                }
            },
            createDirectory: { _, remotePath, _, _ in
                tracker.recordCreatedDir(remotePath)
                return .success(())
            },
            uploadFile: { localURL, _, remotePath, _, _, _ in
                do {
                    let data = try Data(contentsOf: localURL)
                    tracker.recordUpload(path: remotePath, data: data)
                    return .success(())
                } catch {
                    return .failure(FileOpError(message: error.localizedDescription))
                }
            },
            deleteFile: { _, remotePath, _, _, _ in
                tracker.recordDelete(remotePath)
                return .success(())
            }
        )

        let endpoint = FTPSyncEndpoint(
            config: ftpsConfig,
            basePath: "/releases",
            password: "pw",
            operations: ops
        )

        #expect(endpoint.maxConcurrentOperations == 2)
        #expect(endpoint.localRootURL == nil)
        #expect(endpoint.displayName == "Release FTPS:/releases")
        #expect(endpoint.displayPath == "ftps://sync.example.internal/releases")

        let snapshots = try await endpoint.listSnapshots(options: FolderSyncOptions(), isCancelled: { false })
        #expect(snapshots.keys.sorted() == ["app.zip", "notes/v1.md"])
        #expect(snapshots["app.zip"]?.size == 1024)

        let downloadedTemp = try await endpoint.readToLocalTempFile(relativePath: "notes/v1.md", snapshot: nil, isCancelled: { false })
        defer { try? FileManager.default.removeItem(at: downloadedTemp.deletingLastPathComponent()) }
        let downloadedText = try String(contentsOf: downloadedTemp, encoding: .utf8)
        #expect(downloadedText == "downloaded:/releases/notes/v1.md")

        // Write two files in the same nested directory using SyncDirectoryCache
        let uploadSource = tempDir.appendingPathComponent("payload.txt")
        try Data("hello-ftp-sync".utf8).write(to: uploadSource)
        let dirCache = SyncDirectoryCache()
        try await endpoint.writeFromLocalFile(
            uploadSource,
            relativePath: "sub/dir/a.txt",
            snapshot: nil,
            directoryCache: dirCache,
            isCancelled: { false }
        )
        try await endpoint.writeFromLocalFile(
            uploadSource,
            relativePath: "sub/dir/b.txt",
            snapshot: nil,
            directoryCache: dirCache,
            isCancelled: { false }
        )
        #expect(tracker.createdDirs == ["/releases/sub", "/releases/sub/dir"])
        #expect(tracker.uploadedPaths["/releases/sub/dir/a.txt"] == Data("hello-ftp-sync".utf8))
        #expect(tracker.uploadedPaths["/releases/sub/dir/b.txt"] == Data("hello-ftp-sync".utf8))

        // Delete file
        try await endpoint.deleteFile(relativePath: "app.zip", snapshot: nil, isCancelled: { false })
        #expect(tracker.deletedPaths == ["/releases/app.zip"])

        // Path traversal must be rejected
        var rejectedTraversal = false
        do {
            _ = try await endpoint.readToLocalTempFile(relativePath: "../etc/passwd", snapshot: nil, isCancelled: { false })
        } catch {
            rejectedTraversal = true
        }
        #expect(rejectedTraversal == true)
    }

    @Test("FolderSyncWindowController includes saved FTP/FTPS servers in endpoint menu")
    func folderSyncEndpointMenuIncludesFTPServers() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let ftpServer = ServerConnectionConfig(
            name: "Archive FTP",
            kind: .ftp,
            host: "archive-ftp.example.internal",
            port: 21,
            username: "ftp",
            basePath: "/archive",
            useTLS: false
        )
        let ftpsServer = ServerConnectionConfig(
            name: "Secure FTPS",
            kind: .ftp,
            host: "secure-ftps.example.internal",
            port: 990,
            username: "ftps",
            basePath: "/secure",
            useTLS: true
        )
        state.updateSettings { settings in
            settings.savedServers.append(contentsOf: [ftpServer, ftpsServer])
        }

        let leftRoot = FileManager.default.temporaryDirectory
        let rightRoot = FileManager.default.temporaryDirectory
        let syncWindow = FolderSyncWindowController(
            leftEndpoint: LocalSyncEndpoint(rootURL: leftRoot),
            rightEndpoint: LocalSyncEndpoint(rootURL: rightRoot)
        )
        syncWindow.appState = state

        let menu = syncWindow.buildEndpointMenu(forSide: true)
        let titles = menu.items.map(\.title)
        #expect(titles.contains("Archive FTP (FTP · /archive)"))
        #expect(titles.contains("Secure FTPS (FTPS · /secure)"))
    }

    // MARK: - 5. Expanded friendlyFTPErrorMessage Mappings

    @Test("FTPService.friendlyFTPErrorMessage translates permission, missing-path, directory-transfer, timeout, and unknown curl errors")
    func expandedFriendlyFTPErrorMessages() {
        // Existing mappings remain intact
        #expect(FTPService.friendlyFTPErrorMessage(from: "curl: (67) Access denied", fallback: "fallback") == "FTP 登录认证失败：请检查用户名或密码")
        #expect(FTPService.friendlyFTPErrorMessage(from: "curl: (6) Could not resolve host: ftp.invalid", fallback: "fallback") == "无法解析 FTP 主机地址")
        #expect(
            FTPService.friendlyFTPErrorMessage(from: "curl: (7) Failed to connect to host port 21", fallback: "fallback")
                == "无法连接到 FTP 服务器（端口未开放或服务未启动）"
        )
        #expect(
            FTPService.friendlyFTPErrorMessage(from: "curl: (60) SSL certificate problem: self signed certificate", fallback: "fallback")
                == "FTPS TLS 证书校验失败（如使用自签名证书请勾选允许不安全 TLS）"
        )

        // Expanded mappings never leak raw curl: output
        let permissionMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (9) Server denied you to change to the given directory",
            fallback: "fallback"
        )
        #expect(!permissionMsg.lowercased().contains("curl:"))
        #expect(permissionMsg != "fallback")

        let permission550Msg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (25) Failed FTP upload: 550 Permission denied",
            fallback: "fallback"
        )
        #expect(!permission550Msg.lowercased().contains("curl:"))
        #expect(permission550Msg == permissionMsg)

        let missingPathMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (78) RETR response: 550 No such file or directory",
            fallback: "fallback"
        )
        #expect(!missingPathMsg.lowercased().contains("curl:"))
        #expect(missingPathMsg != "fallback")
        #expect(missingPathMsg != permissionMsg)

        let directoryTransferMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (19) RETR response: 550 /docs: Is a directory",
            fallback: "fallback"
        )
        #expect(!directoryTransferMsg.lowercased().contains("curl:"))
        #expect(directoryTransferMsg != "fallback")
        #expect(directoryTransferMsg != missingPathMsg)

        let timeoutMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (28) Operation timed out after 30001 milliseconds",
            fallback: "fallback"
        )
        #expect(!timeoutMsg.lowercased().contains("curl:"))
        #expect(timeoutMsg != "fallback")

        let connectionLimitMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (67) 421 Too many connections (3) from this IP",
            fallback: "fallback"
        )
        #expect(!connectionLimitMsg.lowercased().contains("curl:"))
        #expect(connectionLimitMsg != "fallback")

        // Unknown raw curl error falls back cleanly instead of exposing raw curl text
        let unknownCurlMsg = FTPService.friendlyFTPErrorMessage(
            from: "curl: (56) Recv failure: Connection reset by peer",
            fallback: "FTP transfer failed"
        )
        #expect(unknownCurlMsg == "FTP transfer failed")
    }
}
