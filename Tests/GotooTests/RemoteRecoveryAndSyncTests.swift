import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

// MARK: - Local Test Doubles

private final class RecoveryMockTransport: CloudHTTPTransport, @unchecked Sendable {
    struct Recorded: @unchecked Sendable {
        let method: String
        let url: URL?
        let body: Data?
    }

    private let lock = NSLock()
    private var _recorded: [Recorded] = []

    var sendHandler: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))?
    var downloadHandler: (@Sendable (URLRequest, URL) async -> OpResult)?
    var uploadHandler: (@Sendable (URLRequest, Data?, URL?) async -> Result<(Data, HTTPURLResponse), FileOpError>)?

    var recorded: [Recorded] {
        lock.withLock { _recorded }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock {
            _recorded.append(Recorded(method: request.httpMethod ?? "GET", url: request.url, body: request.httpBody))
        }
        guard let handler = sendHandler else {
            throw FileOpError(message: "sendHandler not configured")
        }
        return try await handler(request)
    }

    func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        lock.withLock {
            _recorded.append(Recorded(method: request.httpMethod ?? "GET", url: request.url, body: nil))
        }
        guard let handler = downloadHandler else {
            return .failure(FileOpError(message: "downloadHandler not configured"))
        }
        let res = await handler(request, destination)
        if case .success = res {
            onProgress(1.0, 1, 1)
        }
        return res
    }

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        lock.withLock {
            _recorded.append(Recorded(method: request.httpMethod ?? "POST", url: request.url, body: bodyData))
        }
        guard let handler = uploadHandler else {
            return .failure(FileOpError(message: "uploadHandler not configured"))
        }
        return await handler(request, bodyData, fileURL)
    }

    static func jsonResponse(url: URL, statusCode: Int = 200, object: Any) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

private final class InMemorySyncEndpoint: SyncEndpoint, @unchecked Sendable {
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }

    private let lock = NSLock()
    private var files: [String: (data: Data, modified: Date)]
    var failingWritePaths: Set<String> = []

    init(name: String, path: String, initialFiles: [String: (Data, Date)] = [:]) {
        self.displayName = name
        self.displayPath = path
        self.files = initialFiles
    }

    func data(for relativePath: String) -> Data? {
        lock.withLock { files[relativePath]?.data }
    }

    func allPaths() -> Set<String> {
        lock.withLock { Set(files.keys) }
    }

    func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        if isCancelled() {
            throw FileOpError(message: "扫描已取消")
        }
        return lock.withLock {
            var out: [String: SyncFileSnapshot] = [:]
            for (path, entry) in files {
                out[path] = SyncFileSnapshot(size: Int64(entry.data.count), modified: entry.modified)
            }
            return out
        }
    }

    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        if isCancelled() {
            throw FileOpError(message: "读取已取消")
        }
        guard let data = lock.withLock({ files[relativePath]?.data }) else {
            throw FileOpError(message: "文件不存在：\(relativePath)")
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-mem-sync-\(UUID().uuidString)", isDirectory: false)
        try data.write(to: temp, options: .atomic)
        return temp
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() {
            throw FileOpError(message: "写入已取消")
        }
        if failingWritePaths.contains(relativePath) {
            throw FileOpError(message: "模拟写入失败：\(relativePath)")
        }
        let data = try Data(contentsOf: localURL)
        lock.withLock {
            files[relativePath] = (data, Date())
        }
    }

    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        if isCancelled() {
            throw FileOpError(message: "删除已取消")
        }
        _ = lock.withLock {
            files.removeValue(forKey: relativePath)
        }
    }
}

private final class WriteInspectingSyncEndpoint: SyncEndpoint, @unchecked Sendable {
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }

    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var _observedWriteURLs: [String: URL] = [:]
    private var _observedNewSyncReadTempDirs: Set<String> = []
    private let baselineSyncReadTempDirs: Set<String>
    private let failingWritePaths: Set<String>

    init(
        name: String,
        path: String,
        baselineSyncReadTempDirs: Set<String>,
        failingWritePaths: Set<String> = []
    ) {
        self.displayName = name
        self.displayPath = path
        self.baselineSyncReadTempDirs = baselineSyncReadTempDirs
        self.failingWritePaths = failingWritePaths
    }

    var observedWriteURLs: [String: URL] {
        lock.withLock { _observedWriteURLs }
    }

    var observedNewSyncReadTempDirs: Set<String> {
        lock.withLock { _observedNewSyncReadTempDirs }
    }

    func writtenData(for relativePath: String) -> Data? {
        lock.withLock { files[relativePath] }
    }

    func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        _ = options
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        return [:]
    }

    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        _ = isCancelled
        throw FileOpError(message: "未实现读取：\(relativePath)")
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let currentReadDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                .filter { $0.hasPrefix("gotoo-sync-read-") }
        )
        let newReadDirs = currentReadDirs.subtracting(baselineSyncReadTempDirs)
        lock.withLock {
            _observedWriteURLs[relativePath] = localURL.resolvingSymlinksInPath().standardizedFileURL
            _observedNewSyncReadTempDirs.formUnion(newReadDirs)
        }
        if failingWritePaths.contains(relativePath) {
            throw FileOpError(message: "模拟远端写入失败：\(relativePath)")
        }
        let data = try Data(contentsOf: localURL)
        lock.withLock {
            files[relativePath] = data
        }
    }

    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        _ = isCancelled
        _ = lock.withLock {
            files.removeValue(forKey: relativePath)
        }
    }
}

private final class MockGoogleDriveSyncStore: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [(id: String, name: String, size: Int)] = [
        (id: "orig-notes-id", name: "notes.txt", size: 5)
    ]
    private var nextID = 1

    func snapshotJSON() -> [[String: Any]] {
        lock.withLock {
            files.map { file in
                [
                    "id": file.id,
                    "name": file.name,
                    "mimeType": "text/plain",
                    "size": "\(file.size)",
                    "modifiedTime": "2020-01-01T00:00:00.000Z",
                ]
            }
        }
    }

    func applyUpload(method: String, path: String, name: String, size: Int) -> [String: Any] {
        lock.withLock {
            if method == "PATCH", let id = path.split(separator: "/").last.map(String.init),
                let idx = files.firstIndex(where: { $0.id == id })
            {
                files[idx] = (id: id, name: name, size: size)
                return ["id": id, "name": name, "mimeType": "text/plain", "size": "\(size)"]
            }
            let createdID = "created-\(nextID)"
            nextID += 1
            files.append((id: createdID, name: name, size: size))
            return ["id": createdID, "name": name, "mimeType": "text/plain", "size": "\(size)"]
        }
    }

    func allFiles() -> [(id: String, name: String, size: Int)] {
        lock.withLock { files }
    }
}

// MARK: - Test Suite

@Suite("Remote Recovery, Recursive Transfers & Remote Sync")
struct RemoteRecoveryAndSyncTests {

    // MARK: - 1 & 2. Inline Error Recovery Banner (Cloud & WebDAV/SFTP)

    @MainActor
    @Test("FileBrowserView shows inline error banner for cloud and remote errors and fires retry/reconnect callbacks")
    func inlineErrorBannerForCloudAndRemote() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        var retryCount = 0
        var reconnectCount = 0
        browser.onRetryRemoteLoad = { retryCount += 1 }
        browser.onReconnectRemote = { reconnectCount += 1 }

        // Cloud error state
        let cloudAccountID = UUID()
        var cloudPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: cloudAccountID, remoteID: "root"),
            activeCloudAccountID: cloudAccountID,
            cloudFolderID: "root",
            cloudErrorMessage: "OAuth 令牌已过期，请重新认证"
        )
        browser.update(pane: cloudPane)
        #expect(browser.isRemoteErrorBannerVisible)
        #expect(browser.displayedRemoteErrorMessage == "OAuth 令牌已过期，请重新认证")
        #expect(browser.remoteReconnectButtonTitle == GotooL10n.text("browser.remote.reauthorize", defaultValue: "Reauthorize"))

        browser.triggerRemoteErrorRetryForTesting()
        browser.triggerRemoteErrorReconnectForTesting()
        #expect(retryCount == 1)
        #expect(reconnectCount == 1)

        // Clearing cloud error hides banner
        cloudPane.cloudErrorMessage = nil
        browser.update(pane: cloudPane)
        #expect(!browser.isRemoteErrorBannerVisible)

        // WebDAV/SFTP error state
        let serverID = UUID()
        let remotePane = PaneState(
            currentURL: RemoteLocationURL.make(serverID: serverID, remotePath: "/data"),
            activeServerID: serverID,
            remotePath: "/data",
            remoteErrorMessage: "WebDAV 连接超时 (HTTP 504)"
        )
        browser.update(pane: remotePane)
        #expect(browser.isRemoteErrorBannerVisible)
        #expect(browser.displayedRemoteErrorMessage == "WebDAV 连接超时 (HTTP 504)")
        #expect(browser.remoteReconnectButtonTitle == GotooL10n.text("browser.remote.reconnect", defaultValue: "Reconnect"))
    }

    // MARK: - 3. Bundled OAuth Config Resolution & Guided Onboarding Disclosure

    @MainActor
    @Test("GoogleDriveClient resolves bundled OAuth config and CloudDriveWindowController adapts between signed and unsigned builds")
    func bundledGoogleOAuthClientIDAndDisclosure() {
        let bundled = GoogleDriveClient.BundledOAuthConfiguration(
            clientID: "registered-desktop.apps.googleusercontent.com",
            clientSecret: "desktop-secret"
        )
        let unconfigured = GoogleDriveClient.BundledOAuthConfiguration(clientID: nil, clientSecret: nil)

        #expect(bundled.isConfigured)
        #expect(!unconfigured.isConfigured)
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: nil, bundledConfig: bundled) == bundled.clientID)
        #expect(GoogleDriveClient.resolvedClientID(override: "   ", account: nil, bundledConfig: bundled) == bundled.clientID)
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: nil, bundledConfig: unconfigured) == nil)
        #expect(
            GoogleDriveClient.resolvedClientID(
                override: "custom-client.apps.googleusercontent.com",
                account: nil,
                bundledConfig: unconfigured
            ) == "custom-client.apps.googleusercontent.com"
        )

        let customAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work Drive",
            customClientID: "account-custom.apps.googleusercontent.com"
        )
        #expect(
            GoogleDriveClient.resolvedClientID(override: nil, account: customAccount, bundledConfig: bundled)
                == "account-custom.apps.googleusercontent.com"
        )

        // Signed release build with bundled OAuth credentials: collapsed custom fields, one-click sign-in enabled
        let signedCtrl = CloudDriveWindowController(bundledGoogleOAuthConfig: bundled)
        _ = signedCtrl.window
        #expect(signedCtrl.hasBundledGoogleOAuth)
        #expect(!signedCtrl.isGoogleCustomOAuthExpanded)
        #expect(!signedCtrl.isGoogleSetupGuideVisible)
        #expect(signedCtrl.isGoogleOAuthButtonEnabled)
        #expect(signedCtrl.effectiveGoogleClientID() == bundled.clientID)
        #expect(signedCtrl.isPan123SetupGuideVisible)

        // Unsigned/local build without bundled credentials: expanded custom fields, guide visible, one-click disabled
        let unsignedCtrl = CloudDriveWindowController(bundledGoogleOAuthConfig: unconfigured)
        _ = unsignedCtrl.window
        #expect(!unsignedCtrl.hasBundledGoogleOAuth)
        #expect(unsignedCtrl.isGoogleCustomOAuthExpanded)
        #expect(unsignedCtrl.isGoogleSetupGuideVisible)
        #expect(!unsignedCtrl.isGoogleOAuthButtonEnabled)
        #expect(unsignedCtrl.effectiveGoogleClientID().isEmpty)

        unsignedCtrl.loadForEditing(customAccount)
        #expect(unsignedCtrl.isGoogleCustomOAuthExpanded)
        #expect(unsignedCtrl.isGoogleOAuthButtonEnabled)
        #expect(unsignedCtrl.effectiveGoogleClientID() == "account-custom.apps.googleusercontent.com")
    }

    // MARK: - 4 & 5. Path Traversal Sanitization & Recursive Cloud Download Planner

    @Test("CloudDriveService.sanitizedRelativeURL rejects traversal segments and accepts safe nested paths")
    func sanitizedRelativeURLSecurity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sanitize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let valid = CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["docs", "2026", "report.pdf"])
        #expect(valid != nil)
        #expect(valid?.lastPathComponent == "report.pdf")

        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: []) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: [".."]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["docs", "..", "secret.txt"]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["."]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["a/b"]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["a\\b"]) == nil)
        #expect(CloudDriveService.sanitizedRelativeURL(under: root, relativeSegments: ["bad\0name"]) == nil)
    }

    @MainActor
    @Test("CloudDriveService.collectRecursiveDownloadPlan walks nested cloud folders and respects cancellation")
    func recursiveCloudDownloadPlan() async throws {
        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDrive")

        transport.sendHandler = { request in
            let url = request.url!
            let query = url.query ?? ""
            if query.contains("'folder-root'") {
                return try RecoveryMockTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            ["id": "sub-1", "name": "Nested", "mimeType": "application/vnd.google-apps.folder"],
                            ["id": "f-1", "name": "top.txt", "mimeType": "text/plain", "size": "12"],
                        ]
                    ]
                )
            }
            if query.contains("'sub-1'") {
                return try RecoveryMockTransport.jsonResponse(
                    url: url,
                    object: [
                        "files": [
                            ["id": "f-2", "name": "deep.txt", "mimeType": "text/plain", "size": "34"]
                        ]
                    ]
                )
            }
            return try RecoveryMockTransport.jsonResponse(url: url, object: ["files": []])
        }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-cache-\(UUID().uuidString)", isDirectory: true)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: cacheDir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok", refreshToken: "ref", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let destRoot = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destRoot) }

        let rootFolder = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "folder-root"),
            name: "Project",
            isDirectory: true,
            isRemote: true,
            remoteID: "folder-root"
        )

        let planRes = await service.collectRecursiveDownloadPlan(
            account: account,
            entries: [rootFolder],
            destinationRoot: destRoot
        )
        guard case .success(let plan) = planRes else {
            Issue.record("Expected recursive download plan to succeed")
            return
        }
        #expect(plan.directoriesToCreate.count == 2)
        #expect(plan.files.count == 2)
        #expect(plan.files.map { $0.entry.name }.sorted() == ["deep.txt", "top.txt"])

        // Cancellation halts scan immediately
        let cancelledRes = await service.collectRecursiveDownloadPlan(
            account: account,
            entries: [rootFolder],
            destinationRoot: destRoot,
            isCancelled: { true }
        )
        if case .success = cancelledRes {
            Issue.record("Expected cancelled scan to fail")
        }
    }

    // MARK: - 6. CloudDriveService.copy (Google Drive files.copy & 123Pan Fallback)

    @MainActor
    @Test("CloudDriveService.copy invokes Google Drive files.copy endpoint with parent and new name")
    func googleDriveCopyEndpoint() async throws {
        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDrive")

        transport.sendHandler = { request in
            let url = request.url!
            return try RecoveryMockTransport.jsonResponse(
                url: url,
                object: [
                    "id": "copied-123",
                    "name": "notes 副本.txt",
                    "mimeType": "text/plain",
                    "size": "42",
                ]
            )
        }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-copy-cache-\(UUID().uuidString)", isDirectory: true)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: cacheDir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok", refreshToken: "ref", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let res = await service.copy(
            account: account,
            fileID: "src-1",
            toParentID: "dst-folder",
            newName: "notes 副本.txt"
        )
        guard case .success(let copied) = res else {
            Issue.record("Expected Google Drive copy to succeed")
            return
        }
        #expect(copied.remoteID == "copied-123")
        #expect(copied.name == "notes 副本.txt")
        let req = transport.recorded.first
        #expect(req?.method == "POST")
        #expect(req?.url?.path.contains("/files/src-1/copy") == true)
        if let body = req?.body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            #expect((json["parents"] as? [String]) == ["dst-folder"])
            #expect((json["name"] as? String) == "notes 副本.txt")
        } else {
            Issue.record("Expected JSON body in files.copy request")
        }
    }

    // MARK: - 7. Multi-Selection Remote Context Menu & Cloud Duplicate Menu Item

    @MainActor
    @Test("FileContextMenu enables remote download/delete for multi-selection and cloud duplicate/folder download")
    func multiSelectionRemoteAndCloudContextMenu() {
        let menuBuilder = FileContextMenu()
        let srvID = UUID()
        let remoteA = FileEntry(
            url: RemoteLocationURL.make(serverID: srvID, remotePath: "/a.txt"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteB = FileEntry(
            url: RemoteLocationURL.make(serverID: srvID, remotePath: "/b.txt"),
            name: "b.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteMenu = menuBuilder.buildMenu(
            for: [remoteA, remoteB],
            directory: nil,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            isCloudDirectory: false
        )
        let remoteTitles = remoteMenu.items.map(\.title)
        #expect(
            remoteTitles.contains(String(format: GotooL10n.text("contextMenu.remoteDownloadMultiple", defaultValue: "Download %lld Items to Local…"), Int64(2)))
        )
        #expect(remoteTitles.contains(String(format: GotooL10n.text("contextMenu.remoteDeleteMultiple", defaultValue: "Delete %lld Remote Items…"), Int64(2))))

        let cloudID = UUID()
        let cloudFolder = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "fld-1"),
            name: "Docs",
            isDirectory: true,
            isRemote: true,
            remoteID: "fld-1"
        )
        let cloudMenu = menuBuilder.buildMenu(
            for: [cloudFolder],
            directory: nil,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: false,
            isCloudDirectory: true
        )
        let cloudTitles = cloudMenu.items.map(\.title)
        #expect(cloudTitles.contains(GotooL10n.text("contextMenu.cloudDownloadNow", defaultValue: "Download Now")))
        #expect(cloudTitles.contains(GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate")))
    }

    // MARK: - 8. Recursive SFTP Post-Order Directory Deletion

    @Test("NetworkService.buildSFTPPostOrderDeleteCommands deletes files/symlinks before rmdir in post-order")
    func sftpPostOrderDeleteCommands() {
        let srvID = UUID()
        let tree: [String: [FileEntry]] = [
            "/srv/root": [
                FileEntry(
                    url: RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/root/a.txt"),
                    name: "a.txt",
                    isDirectory: false,
                    isRemote: true
                ),
                FileEntry(
                    url: RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/root/sub"),
                    name: "sub",
                    isDirectory: true,
                    isRemote: true
                ),
                FileEntry(
                    url: RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/root/link"),
                    name: "link",
                    isDirectory: true,
                    isSymlink: true,
                    isRemote: true
                ),
            ],
            "/srv/root/sub": [
                FileEntry(
                    url: RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/root/sub/deep.bin"),
                    name: "deep.bin",
                    isDirectory: false,
                    isRemote: true
                )
            ],
        ]

        let res = NetworkService.buildSFTPPostOrderDeleteCommands(
            rootPath: "/srv/root",
            childrenProvider: { path in .success(tree[path] ?? []) }
        )
        guard case .success(let cmds) = res else {
            Issue.record("Expected post-order SFTP command generation to succeed")
            return
        }
        #expect(
            cmds == [
                "rm \"/srv/root/a.txt\"",
                "rm \"/srv/root/sub/deep.bin\"",
                "rmdir \"/srv/root/sub\"",
                "rm \"/srv/root/link\"",
                "rmdir \"/srv/root\"",
            ])

        let cancelled = NetworkService.buildSFTPPostOrderDeleteCommands(
            rootPath: "/srv/root",
            childrenProvider: { path in .success(tree[path] ?? []) },
            isCancelled: { true }
        )
        if case .success = cancelled {
            Issue.record("Expected cancelled SFTP delete plan to fail")
        }
    }

    // MARK: - 9. FolderSyncService SyncEndpoint Abstraction

    @Test("FolderSyncService scans and executes across generic SyncEndpoint adapters and records failedPaths")
    func folderSyncEndpointScanAndExecute() async throws {
        let now = Date()
        let left = InMemorySyncEndpoint(
            name: "LeftRemote",
            path: "webdav://left",
            initialFiles: [
                "alpha.txt": (Data("hello".utf8), now),
                "broken.txt": (Data("fail-me".utf8), now),
            ]
        )
        let right = InMemorySyncEndpoint(
            name: "RightCloud",
            path: "cloud://right",
            initialFiles: [
                "beta.txt": (Data("world".utf8), now)
            ]
        )
        right.failingWritePaths = ["broken.txt"]

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .twoWay)
        )
        #expect(items.count == 3)
        let actionsByPath = Dictionary(uniqueKeysWithValues: items.map { ($0.relativePath, $0.action) })
        #expect(actionsByPath["alpha.txt"] == .copyToRight)
        #expect(actionsByPath["broken.txt"] == .copyToRight)
        #expect(actionsByPath["beta.txt"] == .copyToLeft)

        let result = await FolderSyncService.execute(items: items, left: left, right: right)
        #expect(result.succeeded == 2)
        #expect(result.failed == 1)
        #expect(result.failedPaths == ["broken.txt"])
        #expect(result.errors.count == 1)
        #expect(right.data(for: "alpha.txt") == Data("hello".utf8))
        #expect(left.data(for: "beta.txt") == Data("world".utf8))
    }

    // MARK: - 10. FolderSyncWindowController Summary Preservation & Error Drawer

    @MainActor
    @Test("FolderSyncWindowController preserves completion summary and expands error drawer on failures")
    func folderSyncWindowSummaryAndErrorDrawer() throws {
        let leftDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sync-l-\(UUID().uuidString)", isDirectory: true)
        let rightDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sync-r-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: leftDir)
            try? FileManager.default.removeItem(at: rightDir)
        }

        let ctrl = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        _ = ctrl.window
        #expect(!ctrl.isErrorDrawerExpanded)

        let mockResult = FolderSyncExecutionResult(
            succeeded: 3,
            failed: 2,
            cancelled: false,
            errors: ["复制 a.txt 失败：权限不足", "删除 b.txt 失败：连接重置"],
            transactionID: nil,
            failedPaths: ["a.txt", "b.txt"]
        )
        ctrl.applyExecutionResultForTesting(mockResult)

        let expectedSummary = String(
            format: GotooL10n.text(
                "folderSync.status.completedWithFailuresFormat",
                defaultValue: "Sync complete: %d succeeded, %d failed"
            ),
            3,
            2
        )
        #expect(ctrl.lastExecutionSummaryText == expectedSummary)
        #expect(ctrl.lastExecutionErrors.count == 2)
        #expect(ctrl.isErrorDrawerExpanded)
    }

    // MARK: - 11. FolderSyncService Snapshot Reuse, Directory Cache & Bounded Concurrency

    @Test("FolderSyncService reuses scan snapshots during execute without rescanning endpoints")
    func folderSyncReusesScanSnapshotsWithoutRescan() async throws {
        let now = Date()
        let left = InstrumentedSyncEndpoint(
            name: "LeftRemote",
            path: "cloud://left",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "docs/a.txt": (Data("alpha".utf8), now, "id-left-a"),
                "docs/b.txt": (Data("beta".utf8), now, "id-left-b"),
            ]
        )
        let right = InstrumentedSyncEndpoint(
            name: "RightRemote",
            path: "cloud://right",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "stale/old.txt": (Data("old".utf8), now, "id-right-old")
            ]
        )

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight, deleteExtraneous: true)
        )
        #expect(items.count == 3)
        #expect(left.listSnapshotsCallCount == 1)
        #expect(right.listSnapshotsCallCount == 1)
        for item in items where item.action == .copyToRight {
            #expect(item.leftSnapshot?.remoteID != nil)
        }
        for item in items where item.action == .trashRight {
            #expect(item.rightSnapshot?.remoteID == "id-right-old")
        }

        let result = await FolderSyncService.execute(items: items, left: left, right: right)
        #expect(result.succeeded == 3)
        #expect(result.failed == 0)
        #expect(!result.cancelled)
        #expect(left.listSnapshotsCallCount == 1)
        #expect(right.listSnapshotsCallCount == 1)
        #expect(right.data(for: "docs/a.txt") == Data("alpha".utf8))
        #expect(right.data(for: "docs/b.txt") == Data("beta".utf8))
        #expect(right.data(for: "stale/old.txt") == nil)
    }

    @Test("FolderSyncService lazily falls back to listSnapshots when snapshots are missing on metadata-requiring endpoints")
    func folderSyncLazyFallbackWhenSnapshotsMissing() async throws {
        let now = Date()
        let left = InstrumentedSyncEndpoint(
            name: "LeftCloud",
            path: "cloud://left",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "notes/one.txt": (Data("one".utf8), now, "remote-1")
            ]
        )
        let right = InstrumentedSyncEndpoint(
            name: "RightCloud",
            path: "cloud://right",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "notes/obsolete.txt": (Data("obsolete".utf8), now, "remote-2")
            ]
        )

        // Construct items without carried snapshots (e.g. legacy caller or partial retry)
        let manualItems = [
            FolderSyncItem(
                id: "notes/one.txt",
                relativePath: "notes/one.txt",
                status: .onlyLeft,
                action: .copyToRight,
                isIncluded: true,
                leftSize: 3,
                rightSize: nil,
                leftModified: now,
                rightModified: nil
            ),
            FolderSyncItem(
                id: "notes/obsolete.txt",
                relativePath: "notes/obsolete.txt",
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: 8,
                leftModified: nil,
                rightModified: now
            ),
        ]

        let result = await FolderSyncService.execute(items: manualItems, left: left, right: right)
        #expect(result.succeeded == 2)
        #expect(result.failed == 0)
        #expect(left.listSnapshotsCallCount == 1)
        #expect(right.listSnapshotsCallCount == 1)
        #expect(right.data(for: "notes/one.txt") == Data("one".utf8))
        #expect(right.data(for: "notes/obsolete.txt") == nil)
    }

    @Test("SyncDirectoryCache coalesces concurrent directory creations and caches unique ancestors across nested uploads")
    func folderSyncDirectoryCacheCoalescesAncestors() async throws {
        let now = Date()
        var initialLeft: [String: (Data, Date, String?)] = [:]
        for i in 0..<12 {
            initialLeft["a/b/c/file-\(i).txt"] = (Data("payload-\(i)".utf8), now, "left-\(i)")
        }
        let left = InstrumentedSyncEndpoint(
            name: "Left",
            path: "local://left",
            maxConcurrentOperations: 6,
            initialFiles: initialLeft
        )
        let right = InstrumentedSyncEndpoint(
            name: "Right",
            path: "webdav://right",
            maxConcurrentOperations: 6,
            perRPCSleep: .milliseconds(10)
        )

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let result = await FolderSyncService.execute(items: items, left: left, right: right)

        #expect(result.succeeded == 12)
        #expect(result.failed == 0)
        let dirCounts = right.directoryCreateCounts()
        #expect(dirCounts["a"] == 1)
        #expect(dirCounts["a/b"] == 1)
        #expect(dirCounts["a/b/c"] == 1)
        #expect(dirCounts.values.reduce(0, +) == 3)
    }

    @MainActor
    @Test("CloudSyncEndpoint caches resolved folder IDs across concurrent nested uploads")
    func cloudSyncEndpointCachesFolderIDsUnderConcurrency() async throws {
        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDriveSync")
        let folderCounterLock = NSLock()
        let folderCounterBox = CounterBox()

        transport.sendHandler = { request in
            let url = request.url!
            if request.httpMethod == "POST" {
                let seq = folderCounterLock.withLock { () -> Int in
                    folderCounterBox.value += 1
                    return folderCounterBox.value
                }
                let bodyObj = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let folderName = (bodyObj?["name"] as? String) ?? "dir"
                return try RecoveryMockTransport.jsonResponse(
                    url: url,
                    object: [
                        "id": "folder-\(folderName)-\(seq)",
                        "name": folderName,
                        "mimeType": "application/vnd.google-apps.folder",
                    ]
                )
            }
            return try RecoveryMockTransport.jsonResponse(url: url, object: ["files": []])
        }
        transport.uploadHandler = { request, _, _ in
            do {
                let resp = try RecoveryMockTransport.jsonResponse(
                    url: request.url!,
                    object: [
                        "id": "uploaded-\(UUID().uuidString)",
                        "name": "file.txt",
                        "mimeType": "text/plain",
                        "size": "5",
                    ]
                )
                return .success(resp)
            } catch {
                return .failure(FileOpError.from(error))
            }
        }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-cloud-sync-cache-\(UUID().uuidString)", isDirectory: true)
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: cacheDir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        _ = service.googleClient.saveToken(
            CloudOAuthToken(accessToken: "tok", refreshToken: "ref", expiresAt: Date().addingTimeInterval(3600)),
            accountID: account.id
        )
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let now = Date()
        var sourceFiles: [String: (Data, Date, String?)] = [:]
        for i in 0..<6 {
            sourceFiles["proj/src/deep/file-\(i).txt"] = (Data("hello".utf8), now, nil)
        }
        let left = InstrumentedSyncEndpoint(name: "Source", path: "local://src", initialFiles: sourceFiles)
        let right = CloudSyncEndpoint(account: account, rootFolderID: "root", service: service)

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let listCallsAfterScan = transport.recorded.filter {
            $0.method == "GET" && $0.url?.path == "/drive/v3/files"
        }.count
        #expect(listCallsAfterScan == 1)

        let result = await FolderSyncService.execute(items: items, left: left, right: right)
        #expect(result.succeeded == 6)
        #expect(result.failed == 0)

        let createFolderCalls = transport.recorded.filter { $0.method == "POST" && $0.url?.path == "/drive/v3/files" }
        let uploadCalls = transport.recorded.filter { $0.method == "POST" && $0.url?.path == "/upload/drive/v3/files" }
        let listCallsDuringExecute =
            transport.recorded.filter {
                $0.method == "GET" && $0.url?.path == "/drive/v3/files"
            }.count - listCallsAfterScan
        #expect(createFolderCalls.count == 3)
        #expect(uploadCalls.count == 6)
        #expect(listCallsDuringExecute == 3)
    }

    @Test("FolderSyncService cancellation halts pending concurrent transfers and reports accurate succeeded counts")
    func folderSyncCancellationStopsPendingTransfers() async throws {
        let now = Date()
        var initialLeft: [String: (Data, Date, String?)] = [:]
        for i in 0..<20 {
            initialLeft["batch/item-\(String(format: "%02d", i)).txt"] = (Data("data-\(i)".utf8), now, nil)
        }
        let cancelFlag = CancelFlagBox()
        let left = InstrumentedSyncEndpoint(
            name: "Left",
            path: "webdav://left",
            maxConcurrentOperations: 2,
            initialFiles: initialLeft
        )
        let right = InstrumentedSyncEndpoint(
            name: "Right",
            path: "webdav://right",
            maxConcurrentOperations: 2,
            perRPCSleep: .milliseconds(20),
            onWriteCompleted: { completedCount in
                if completedCount >= 2 {
                    cancelFlag.cancel()
                }
            }
        )

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let result = await FolderSyncService.execute(
            items: items,
            left: left,
            right: right,
            isCancelled: { cancelFlag.isCancelled }
        )

        #expect(result.cancelled)
        #expect(result.failed == 0)
        #expect(result.succeeded >= 2)
        #expect(result.succeeded < 20)
        #expect(right.writeCallCount == result.succeeded)
    }

    @Test("FolderSyncService nested tree sync reduces total RPC count and wall-clock time compared to serial uncached baseline")
    func folderSyncNestedTreeRPCCountAndLatencyReduction() async throws {
        let now = Date()
        var initialLeft: [String: (Data, Date, String?)] = [:]
        // 30 files across depth 4 (2 branches * 2 subs * 1 leaf = 10 unique ancestor dirs)
        for i in 0..<30 {
            let branch = "b\(i % 2)"
            let sub = "s\((i / 2) % 2)"
            let path = "\(branch)/\(sub)/leaf/file-\(String(format: "%02d", i)).txt"
            initialLeft[path] = (Data("content-\(i)".utf8), now, "id-\(i)")
        }

        let rpcDelay: Duration = .milliseconds(10)

        // Optimized run: snapshot reuse + SyncDirectoryCache + concurrency 6
        let optLeft = InstrumentedSyncEndpoint(
            name: "OptLeft",
            path: "webdav://opt-left",
            maxConcurrentOperations: 6,
            perRPCSleep: rpcDelay,
            initialFiles: initialLeft
        )
        let optRight = InstrumentedSyncEndpoint(
            name: "OptRight",
            path: "webdav://opt-right",
            maxConcurrentOperations: 6,
            perRPCSleep: rpcDelay
        )

        let optStart = ContinuousClock.now
        let optItems = try await FolderSyncService.scan(
            left: optLeft,
            right: optRight,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let optResult = await FolderSyncService.execute(items: optItems, left: optLeft, right: optRight)
        let optDuration = ContinuousClock.now - optStart

        #expect(optResult.succeeded == 30)
        #expect(optResult.failed == 0)
        #expect(optLeft.listSnapshotsCallCount == 1)
        #expect(optRight.listSnapshotsCallCount == 1)
        let optDirRPCs = optRight.directoryCreateCounts().values.reduce(0, +)
        #expect(optDirRPCs == 10)
        #expect(optRight.maxObservedConcurrency > 1)
        #expect(optRight.maxObservedConcurrency <= 6)

        // Serial uncached baseline (concurrency 1, ignoring directory cache)
        let baseLeft = InstrumentedSyncEndpoint(
            name: "BaseLeft",
            path: "webdav://base-left",
            maxConcurrentOperations: 1,
            perRPCSleep: rpcDelay,
            initialFiles: initialLeft
        )
        let baseRight = InstrumentedSyncEndpoint(
            name: "BaseRight",
            path: "webdav://base-right",
            maxConcurrentOperations: 1,
            perRPCSleep: rpcDelay,
            ignoreDirectoryCache: true
        )

        let baseStart = ContinuousClock.now
        let baseItems = try await FolderSyncService.scan(
            left: baseLeft,
            right: baseRight,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let baseResult = await FolderSyncService.execute(items: baseItems, left: baseLeft, right: baseRight)
        let baseDuration = ContinuousClock.now - baseStart

        #expect(baseResult.succeeded == 30)
        let baseDirRPCs = baseRight.directoryCreateCounts().values.reduce(0, +)
        #expect(baseDirRPCs == 90)
        #expect(optDirRPCs < baseDirRPCs)
        #expect(optDuration < baseDuration)
    }
}

private final class CounterBox: @unchecked Sendable {
    var value: Int = 0
}

private final class CancelFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

private final class InstrumentedSyncEndpoint: SyncEndpoint, @unchecked Sendable {
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }
    let requiresSnapshotForReadOrDelete: Bool
    let maxConcurrentOperations: Int
    private let perRPCSleep: Duration
    private let ignoreDirectoryCache: Bool
    private let listSnapshotsError: (any Error)?
    private let onWriteCompleted: (@Sendable (Int) -> Void)?

    private let lock = NSLock()
    private var files: [String: (data: Data, modified: Date, remoteID: String?)]
    private var _listSnapshotsCallCount = 0
    private var _writeCallCount = 0
    private var _directoryCreateCounts: [String: Int] = [:]
    private var _activeWrites = 0
    private var _maxObservedConcurrency = 0

    init(
        name: String,
        path: String,
        requiresSnapshotForReadOrDelete: Bool = false,
        maxConcurrentOperations: Int = 4,
        perRPCSleep: Duration = .zero,
        ignoreDirectoryCache: Bool = false,
        listSnapshotsError: (any Error)? = nil,
        initialFiles: [String: (Data, Date, String?)] = [:],
        onWriteCompleted: (@Sendable (Int) -> Void)? = nil
    ) {
        self.displayName = name
        self.displayPath = path
        self.requiresSnapshotForReadOrDelete = requiresSnapshotForReadOrDelete
        self.maxConcurrentOperations = maxConcurrentOperations
        self.perRPCSleep = perRPCSleep
        self.ignoreDirectoryCache = ignoreDirectoryCache
        self.listSnapshotsError = listSnapshotsError
        self.files = initialFiles
        self.onWriteCompleted = onWriteCompleted
    }

    var listSnapshotsCallCount: Int { lock.withLock { _listSnapshotsCallCount } }
    var writeCallCount: Int { lock.withLock { _writeCallCount } }
    var maxObservedConcurrency: Int { lock.withLock { _maxObservedConcurrency } }

    func directoryCreateCounts() -> [String: Int] {
        lock.withLock { _directoryCreateCounts }
    }

    func data(for relativePath: String) -> Data? {
        lock.withLock { files[relativePath]?.data }
    }

    func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        _ = options
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        lock.withLock { _listSnapshotsCallCount += 1 }
        if let listSnapshotsError {
            throw listSnapshotsError
        }
        if perRPCSleep > .zero {
            try await Task.sleep(for: perRPCSleep)
        }
        return lock.withLock {
            var out: [String: SyncFileSnapshot] = [:]
            for (path, entry) in files {
                out[path] = SyncFileSnapshot(
                    size: Int64(entry.data.count),
                    modified: entry.modified,
                    remoteID: entry.remoteID
                )
            }
            return out
        }
    }

    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        if requiresSnapshotForReadOrDelete {
            guard let remoteID = snapshot?.remoteID, !remoteID.isEmpty else {
                throw FileOpError(message: "\(relativePath): 缺少远程文件 ID")
            }
        }
        guard let data = lock.withLock({ files[relativePath]?.data }) else {
            throw FileOpError(message: "文件不存在：\(relativePath)")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-inst-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFile = tempDir.appendingPathComponent((relativePath as NSString).lastPathComponent)
        try data.write(to: tempFile, options: .atomic)
        return tempFile
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        try await writeFromLocalFile(
            localURL,
            relativePath: relativePath,
            snapshot: snapshot,
            directoryCache: nil,
            isCancelled: isCancelled
        )
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        if segments.count > 1 {
            var accum = ""
            for dirSeg in segments.dropLast() {
                if isCancelled() || Task.isCancelled {
                    throw FileOpError(message: "同步已取消")
                }
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                let dirPath = accum
                let sleepDuration = perRPCSleep
                if let directoryCache, !ignoreDirectoryCache {
                    try await directoryCache.ensurePath(dirPath) {
                        if isCancelled() || Task.isCancelled {
                            throw FileOpError(message: "同步已取消")
                        }
                        self.lock.withLock {
                            self._directoryCreateCounts[dirPath, default: 0] += 1
                        }
                        if sleepDuration > .zero {
                            try await Task.sleep(for: sleepDuration)
                        }
                    }
                } else {
                    lock.withLock {
                        _directoryCreateCounts[dirPath, default: 0] += 1
                    }
                    if sleepDuration > .zero {
                        try await Task.sleep(for: sleepDuration)
                    }
                }
            }
        }
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        lock.withLock {
            _activeWrites += 1
            if _activeWrites > _maxObservedConcurrency {
                _maxObservedConcurrency = _activeWrites
            }
        }
        defer {
            lock.withLock { _activeWrites -= 1 }
        }
        if perRPCSleep > .zero {
            try await Task.sleep(for: perRPCSleep)
        }
        let data = try Data(contentsOf: localURL)
        let completed = lock.withLock { () -> Int in
            files[relativePath] = (data, Date(), "written-\(relativePath)")
            _writeCallCount += 1
            return _writeCallCount
        }
        onWriteCompleted?(completed)
    }

    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        if requiresSnapshotForReadOrDelete {
            guard let remoteID = snapshot?.remoteID, !remoteID.isEmpty else {
                throw FileOpError(message: "\(relativePath): 缺少远程文件 ID")
            }
        }
        _ = lock.withLock {
            files.removeValue(forKey: relativePath)
        }
    }
}

extension RemoteRecoveryAndSyncTests {
    // MARK: - 12. Google Drive Sync Overwrites In-Place via PATCH Without Duplicates

    @MainActor
    @Test("FolderSyncService.execute overwrites existing Google Drive files via PATCH on original remoteID with zero duplicates")
    func folderSyncGoogleDriveOverwriteUsesPatchWithoutDuplicates() async throws {
        let localDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-gdrive-sync-local-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-gdrive-sync-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cacheDir)
        }

        // Write a modified existing file and a brand-new file locally
        let notesURL = localDir.appendingPathComponent("notes.txt")
        try Data("updated-notes-content".utf8).write(to: notesURL)
        let newFileURL = localDir.appendingPathComponent("fresh.txt")
        try Data("brand-new-file".utf8).write(to: newFileURL)

        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets,
            cacheManager: CloudCacheManager(rootDirectory: cacheDir),
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "Sync Drive")
        service.googleClient.saveToken(
            CloudOAuthToken(
                accessToken: "ya29.sync-valid",
                refreshToken: nil,
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            ),
            accountID: account.id
        )

        let store = MockGoogleDriveSyncStore()
        transport.sendHandler = { request in
            let url = request.url!
            return try RecoveryMockTransport.jsonResponse(url: url, object: ["files": store.snapshotJSON()])
        }
        transport.uploadHandler = { request, bodyData, _ in
            let method = request.httpMethod ?? "POST"
            let path = request.url?.path ?? ""
            var name = "unknown"
            if let bodyData, let raw = String(data: bodyData, encoding: .utf8),
                let jsonStart = raw.range(of: "Content-Type: application/json; charset=UTF-8\r\n\r\n")?.upperBound,
                let jsonEnd = raw[jsonStart...].range(of: "\r\n--")?.lowerBound,
                let obj = try? JSONSerialization.jsonObject(with: Data(raw[jsonStart..<jsonEnd].utf8)) as? [String: Any],
                let parsedName = obj["name"] as? String
            {
                name = parsedName
            }
            let obj = store.applyUpload(method: method, path: path, name: name, size: bodyData?.count ?? 0)
            do {
                return .success(try RecoveryMockTransport.jsonResponse(url: request.url!, object: obj))
            } catch {
                return .failure(FileOpError.from(error))
            }
        }

        let left = LocalSyncEndpoint(rootURL: localDir)
        let right = CloudSyncEndpoint(account: account, rootFolderID: "root", service: service)

        let items = try await FolderSyncService.scan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let result = await FolderSyncService.execute(items: items, left: left, right: right)
        #expect(result.succeeded == 2)
        #expect(result.failed == 0)

        let uploadRequests = transport.recorded.filter { ($0.url?.path ?? "").hasPrefix("/upload/drive/v3/files") }
        #expect(uploadRequests.count == 2)
        #expect(uploadRequests.contains { $0.method == "PATCH" && $0.url?.path == "/upload/drive/v3/files/orig-notes-id" })
        #expect(uploadRequests.contains { $0.method == "POST" && $0.url?.path == "/upload/drive/v3/files" })

        let finalFiles = store.allFiles()
        #expect(finalFiles.count == 2)
        #expect(finalFiles.filter { $0.name == "notes.txt" }.map(\.id) == ["orig-notes-id"])
        #expect(finalFiles.filter { $0.name == "fresh.txt" }.count == 1)

        // Fallback when snapshot is nil: CloudSyncEndpoint resolves existing remoteID by filename in parent folder
        try await right.writeFromLocalFile(notesURL, relativePath: "notes.txt", snapshot: nil, isCancelled: { false })
        let afterFallback = store.allFiles()
        #expect(afterFallback.count == 2)
        #expect(afterFallback.filter { $0.name == "notes.txt" }.map(\.id) == ["orig-notes-id"])
    }

    // MARK: - 13. Fail-Fast Remote Sync Listing, Local Rollback & Journaling

    @Test("FolderSyncService.execute fails fast on snapshot listing errors and skips listing when no active items exist")
    func folderSyncFailsFastOnSnapshotListingErrorAndSkipsEmptyActiveItems() async throws {
        let now = Date()
        let left = InstrumentedSyncEndpoint(
            name: "LeftCloud",
            path: "cloud://left",
            requiresSnapshotForReadOrDelete: true,
            listSnapshotsError: FileOpError(message: "HTTP 503 服务不可用")
        )
        let right = InstrumentedSyncEndpoint(
            name: "WorkDrive",
            path: "cloud://right",
            requiresSnapshotForReadOrDelete: true,
            listSnapshotsError: FileOpError(message: "OAuth 令牌已过期，请重新认证")
        )

        // 1. Zero active items: skip listSnapshots on both endpoints
        let inactiveItems = [
            FolderSyncItem(
                id: "ignored.txt",
                relativePath: "ignored.txt",
                status: .onlyRight,
                action: .skip,
                isIncluded: true,
                leftSize: nil,
                rightSize: 10,
                leftModified: nil,
                rightModified: now
            ),
            FolderSyncItem(
                id: "unchecked.txt",
                relativePath: "unchecked.txt",
                status: .onlyRight,
                action: .copyToLeft,
                isIncluded: false,
                leftSize: nil,
                rightSize: 10,
                leftModified: nil,
                rightModified: now
            ),
        ]
        let emptyResult = await FolderSyncService.execute(items: inactiveItems, left: left, right: right)
        #expect(emptyResult.succeeded == 0)
        #expect(emptyResult.failed == 0)
        #expect(!emptyResult.cancelled)
        #expect(emptyResult.transactionID == nil)
        #expect(emptyResult.failedPaths.isEmpty)
        #expect(left.listSnapshotsCallCount == 0)
        #expect(right.listSnapshotsCallCount == 0)

        // 2. Right endpoint listing failure aborts before item loop with endpoint name and real error
        let rightItems = [
            FolderSyncItem(
                id: "docs/a.txt",
                relativePath: "docs/a.txt",
                status: .onlyRight,
                action: .copyToLeft,
                isIncluded: true,
                leftSize: nil,
                rightSize: 12,
                leftModified: nil,
                rightModified: now
            ),
            FolderSyncItem(
                id: "docs/b.txt",
                relativePath: "docs/b.txt",
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: 8,
                leftModified: nil,
                rightModified: now
            ),
        ]
        let rightFailResult = await FolderSyncService.execute(items: rightItems, left: left, right: right)
        #expect(rightFailResult.succeeded == 0)
        #expect(rightFailResult.failed == 2)
        #expect(!rightFailResult.cancelled)
        #expect(rightFailResult.failedPaths == ["docs/a.txt", "docs/b.txt"])
        #expect(rightFailResult.transactionID == nil)
        #expect(rightFailResult.errors.count == 1)
        #expect(rightFailResult.errors[0].contains("WorkDrive"))
        #expect(rightFailResult.errors[0].contains("OAuth 令牌已过期"))
        #expect(!rightFailResult.errors[0].contains("缺少云端文件 ID"))
        #expect(!rightFailResult.errors[0].contains("缺少远程文件 ID"))
        #expect(left.writeCallCount == 0)

        // 3. Left endpoint listing failure aborts before item loop
        let leftItems = [
            FolderSyncItem(
                id: "report.pdf",
                relativePath: "report.pdf",
                status: .onlyLeft,
                action: .copyToRight,
                isIncluded: true,
                leftSize: 64,
                rightSize: nil,
                leftModified: now,
                rightModified: nil
            )
        ]
        let leftFailResult = await FolderSyncService.execute(items: leftItems, left: left, right: right)
        #expect(leftFailResult.succeeded == 0)
        #expect(leftFailResult.failed == 1)
        #expect(!leftFailResult.cancelled)
        #expect(leftFailResult.failedPaths == ["report.pdf"])
        #expect(leftFailResult.errors.count == 1)
        #expect(leftFailResult.errors[0].contains("LeftCloud"))
        #expect(leftFailResult.errors[0].contains("HTTP 503 服务不可用"))
        #expect(right.writeCallCount == 0)

        // 4. Cancellation during listing returns cancelled: true
        let cancellingRight = InstrumentedSyncEndpoint(
            name: "CancellingCloud",
            path: "cloud://cancelling",
            requiresSnapshotForReadOrDelete: true,
            listSnapshotsError: CancellationError()
        )
        let cancelledResult = await FolderSyncService.execute(
            items: rightItems,
            left: left,
            right: cancellingRight
        )
        #expect(cancelledResult.cancelled)
        #expect(cancelledResult.succeeded == 0)
        #expect(cancelledResult.failed == 0)
        #expect(cancelledResult.errors.isEmpty)
    }

    @Test("LocalSyncEndpoint.writeFromLocalFile cleans up staging file and restores trashed target when trashItem or moveItem fails")
    func localSyncEndpointWriteRollbackOnTrashOrMoveFailure() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-local-endpoint-rb-\(UUID().uuidString)", isDirectory: true)
        let targetDir = dir.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceFile = dir.appendingPathComponent("incoming.txt")
        let targetFile = targetDir.appendingPathComponent("notes.txt")
        try Data("new-remote-content".utf8).write(to: sourceFile)
        try Data("original-local-content".utf8).write(to: targetFile)

        // 1. trashItem throws: staging file is removed and original file remains untouched
        let failingTrashEndpoint = LocalSyncEndpoint(
            rootURL: targetDir,
            fileOps: LocalFileOperations(
                trashItem: { _ in
                    throw FileOpError(message: "模拟废纸篓不可用")
                },
                moveItem: LocalFileOperations.live.moveItem
            )
        )
        var trashThrew = false
        do {
            try await failingTrashEndpoint.writeFromLocalFile(
                sourceFile,
                relativePath: "notes.txt",
                snapshot: nil,
                isCancelled: { false }
            )
        } catch {
            trashThrew = true
        }
        #expect(trashThrew)
        #expect(FileManager.default.fileExists(atPath: targetFile.path))
        #expect(try String(contentsOf: targetFile, encoding: .utf8) == "original-local-content")
        let remainingAfterTrashFailure = try FileManager.default.contentsOfDirectory(atPath: targetDir.path)
            .filter { $0.hasPrefix(".gotoo-sync-stage-") }
        #expect(remainingAfterTrashFailure.isEmpty)

        // 2. moveItem throws after real trashItem: staging file is removed and original file is restored from Trash
        let failingMoveEndpoint = LocalSyncEndpoint(
            rootURL: targetDir,
            fileOps: LocalFileOperations(
                trashItem: LocalFileOperations.live.trashItem,
                moveItem: { _, _ in
                    throw FileOpError(message: "模拟最终原子移动失败")
                }
            )
        )
        var moveThrew = false
        do {
            try await failingMoveEndpoint.writeFromLocalFile(
                sourceFile,
                relativePath: "notes.txt",
                snapshot: nil,
                isCancelled: { false }
            )
        } catch {
            moveThrew = true
        }
        #expect(moveThrew)
        #expect(FileManager.default.fileExists(atPath: targetFile.path))
        #expect(try String(contentsOf: targetFile, encoding: .utf8) == "original-local-content")
        let remainingAfterMoveFailure = try FileManager.default.contentsOfDirectory(atPath: targetDir.path)
            .filter { $0.hasPrefix(".gotoo-sync-stage-") }
        #expect(remainingAfterMoveFailure.isEmpty)
    }

    @Test("Remote sync records local overwrites and deletions in TransactionJournal and restores them on rollback")
    func remoteSyncRecordsLocalMutationsInTransactionJournalAndRollsBack() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-sync-journal-\(UUID().uuidString)", isDirectory: true)
        let localDir = dir.appendingPathComponent("Local", isDirectory: true)
        let trashDir = dir.appendingPathComponent("MockTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let overwriteURL = localDir.appendingPathComponent("overwrite.txt")
        let deleteURL = localDir.appendingPathComponent("delete-me.txt")
        let freshURL = localDir.appendingPathComponent("fresh.txt")
        try Data("local-v1".utf8).write(to: overwriteURL)
        try Data("local-extra".utf8).write(to: deleteURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: overwriteURL.path
        )

        let trashToTemp: @Sendable (URL) throws -> URL? = { url in
            let dst = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: dst)
            return dst
        }

        let now = Date()
        let local = LocalSyncEndpoint(
            rootURL: localDir,
            fileOps: LocalFileOperations(
                trashItem: trashToTemp,
                moveItem: LocalFileOperations.live.moveItem
            )
        )
        let remote = InMemorySyncEndpoint(
            name: "RemoteWebDAV",
            path: "webdav://remote",
            initialFiles: [
                "overwrite.txt": (Data("remote-v2".utf8), now),
                "fresh.txt": (Data("remote-fresh".utf8), now),
            ]
        )

        let items = try await FolderSyncService.scan(
            left: local,
            right: remote,
            options: FolderSyncOptions(mode: .updateLeft, deleteExtraneous: true)
        )
        #expect(items.count == 3)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("remote_sync_journal.sqlite"))
        let journal = TransactionJournal(
            database: db,
            trashItemHandler: { url in
                _ = try trashToTemp(url)
            }
        )
        let result = await FolderSyncService.execute(
            items: items,
            left: local,
            right: remote,
            journal: journal
        )

        #expect(result.succeeded == 3)
        #expect(result.failed == 0)
        #expect(!result.cancelled)
        let txID = try #require(result.transactionID)

        #expect(try String(contentsOf: overwriteURL, encoding: .utf8) == "remote-v2")
        #expect(try String(contentsOf: freshURL, encoding: .utf8) == "remote-fresh")
        #expect(!FileManager.default.fileExists(atPath: deleteURL.path))

        let transactions = try journal.listTransactions(limit: 10)
        let recordedTx = try #require(transactions.first { $0.id == txID })
        #expect(recordedTx.origin == "folder_sync")

        let ops = try journal.loadOperations(for: txID)
        #expect(ops.count == 2)
        #expect(ops.allSatisfy { $0.kind == .moveToTrash })
        let expectedOverwritePath = overwriteURL.resolvingSymlinksInPath().standardizedFileURL.path
        let expectedDeletePath = deleteURL.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(ops.contains { $0.srcPath == expectedOverwritePath && $0.prevMetadataJSON == "replaced_by_overwrite" })
        #expect(ops.contains { $0.srcPath == expectedDeletePath && $0.prevMetadataJSON == nil })

        switch journal.rollback(transactionID: txID) {
        case .success:
            break
        case .failure(let err):
            Issue.record("Remote sync journal rollback failed: \(err.message)")
        }

        #expect(try String(contentsOf: overwriteURL, encoding: .utf8) == "local-v1")
        #expect(try String(contentsOf: deleteURL, encoding: .utf8) == "local-extra")
    }

    @MainActor
    @Test("FolderSyncWindowController expands error drawer and populates retry items on listing failure")
    func folderSyncWindowExpandsErrorDrawerAndPopulatesRetryItemsOnListingFailure() throws {
        let leftDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-listfail-l-\(UUID().uuidString)", isDirectory: true)
        let rightDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-listfail-r-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: leftDir)
            try? FileManager.default.removeItem(at: rightDir)
        }

        let ctrl = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        _ = ctrl.window
        #expect(!ctrl.isErrorDrawerExpanded)

        let now = Date()
        let executedItems = [
            FolderSyncItem(
                id: "docs/a.txt",
                relativePath: "docs/a.txt",
                status: .onlyRight,
                action: .copyToLeft,
                isIncluded: true,
                leftSize: nil,
                rightSize: 12,
                leftModified: nil,
                rightModified: now
            ),
            FolderSyncItem(
                id: "docs/b.txt",
                relativePath: "docs/b.txt",
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: 8,
                leftModified: nil,
                rightModified: now
            ),
        ]
        let listingFailureResult = FolderSyncExecutionResult(
            succeeded: 0,
            failed: 2,
            cancelled: false,
            errors: ["WorkDrive: OAuth 令牌已过期，请重新认证"],
            transactionID: nil,
            failedPaths: ["docs/a.txt", "docs/b.txt"]
        )

        ctrl.applyExecutionResultForTesting(listingFailureResult, executedItems: executedItems)

        #expect(ctrl.isErrorDrawerExpanded)
        #expect(ctrl.lastExecutionErrors == ["WorkDrive: OAuth 令牌已过期，请重新认证"])
        #expect(ctrl.retryFailedItemPathsForTesting == ["docs/a.txt", "docs/b.txt"])
        let expectedSummary = String(
            format: GotooL10n.text(
                "folderSync.status.completedWithFailuresFormat",
                defaultValue: "Sync complete: %d succeeded, %d failed"
            ),
            0,
            2
        )
        #expect(ctrl.lastExecutionSummaryText == expectedSummary)
    }

    @Test("LocalSyncEndpoint.withReadableLocalFile exposes live source without temp directories and preserves readToLocalTempFile")
    func localSyncEndpointScopedReadUsesLiveSourceWithoutTempDirectories() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-scoped-read-\(UUID().uuidString)", isDirectory: true)
        let rootDir = dir.appendingPathComponent("Source", isDirectory: true)
        let outsideFile = dir.appendingPathComponent("outside.txt")
        let nestedDir = rootDir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceFile = nestedDir.appendingPathComponent("report.txt")
        let symlinkFile = rootDir.appendingPathComponent("escape.txt")
        try Data("live-source-payload".utf8).write(to: sourceFile)
        try Data("outside-secret".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: outsideFile)

        let baselineTempReadDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                .filter { $0.hasPrefix("gotoo-sync-read-") }
        )

        let endpoint = LocalSyncEndpoint(rootURL: rootDir)
        let expectedSourceURL = sourceFile.resolvingSymlinksInPath().standardizedFileURL

        let (observedURL, newDirsDuringRead) = try await endpoint.withReadableLocalFile(
            relativePath: "nested/report.txt",
            snapshot: nil,
            isCancelled: { false }
        ) { localURL -> (URL, Set<String>) in
            let currentTempReadDirs = Set(
                ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                    .filter { $0.hasPrefix("gotoo-sync-read-") }
            )
            return (
                localURL.resolvingSymlinksInPath().standardizedFileURL,
                currentTempReadDirs.subtracting(baselineTempReadDirs)
            )
        }
        #expect(observedURL == expectedSourceURL)
        #expect(newDirsDuringRead.isEmpty)
        #expect(FileManager.default.fileExists(atPath: sourceFile.path))
        #expect(try String(contentsOf: sourceFile, encoding: .utf8) == "live-source-payload")

        var bodyThrew = false
        do {
            let _: Void = try await endpoint.withReadableLocalFile(
                relativePath: "nested/report.txt",
                snapshot: nil,
                isCancelled: { false }
            ) { _ in
                throw FileOpError(message: "模拟读取回调失败")
            }
        } catch {
            bodyThrew = true
        }
        #expect(bodyThrew)
        #expect(FileManager.default.fileExists(atPath: sourceFile.path))
        #expect(try String(contentsOf: sourceFile, encoding: .utf8) == "live-source-payload")

        var symlinkRejected = false
        do {
            let _: Void = try await endpoint.withReadableLocalFile(
                relativePath: "escape.txt",
                snapshot: nil,
                isCancelled: { false }
            ) { _ in
                _ = Issue.record("Symlink escape should be rejected before invoking body")
            }
        } catch {
            symlinkRejected = true
        }
        #expect(symlinkRejected)

        // Direct readToLocalTempFile callers still receive a detached temporary copy.
        let detachedTempFile = try await endpoint.readToLocalTempFile(
            relativePath: "nested/report.txt",
            snapshot: nil,
            isCancelled: { false }
        )
        defer { try? FileManager.default.removeItem(at: detachedTempFile.deletingLastPathComponent()) }
        #expect(detachedTempFile.resolvingSymlinksInPath().standardizedFileURL != expectedSourceURL)
        #expect(detachedTempFile.deletingLastPathComponent().lastPathComponent.hasPrefix("gotoo-sync-read-"))
        #expect(try String(contentsOf: detachedTempFile, encoding: .utf8) == "live-source-payload")
    }

    @Test("FolderSyncService local-source sync passes live URL directly, creates zero sync-read temp dirs, and preserves source on write failure")
    func localSourceSyncPassesLiveURLAndPreservesSourceOnWriteFailure() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-local-direct-sync-\(UUID().uuidString)", isDirectory: true)
        let leftDir = dir.appendingPathComponent("Left", isDirectory: true)
        let rightDir = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let okSource = leftDir.appendingPathComponent("ok.bin")
        let failSource = leftDir.appendingPathComponent("fail.bin")
        try Data("ok-payload-12345".utf8).write(to: okSource)
        try Data("fail-payload-67890".utf8).write(to: failSource)

        let baselineTempReadDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                .filter { $0.hasPrefix("gotoo-sync-read-") }
        )

        let localSource = LocalSyncEndpoint(rootURL: leftDir)
        let remoteTarget = WriteInspectingSyncEndpoint(
            name: "InspectRemote",
            path: "remote://inspect",
            baselineSyncReadTempDirs: baselineTempReadDirs,
            failingWritePaths: ["fail.bin"]
        )

        let remoteItems = try await FolderSyncService.scan(
            left: localSource,
            right: remoteTarget,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let remoteResult = await FolderSyncService.execute(
            items: remoteItems,
            left: localSource,
            right: remoteTarget
        )

        #expect(remoteResult.succeeded == 1)
        #expect(remoteResult.failed == 1)
        #expect(remoteResult.failedPaths == ["fail.bin"])
        #expect(remoteTarget.observedNewSyncReadTempDirs.isEmpty)
        #expect(remoteTarget.observedWriteURLs["ok.bin"] == okSource.resolvingSymlinksInPath().standardizedFileURL)
        #expect(remoteTarget.observedWriteURLs["fail.bin"] == failSource.resolvingSymlinksInPath().standardizedFileURL)
        #expect(remoteTarget.writtenData(for: "ok.bin") == Data("ok-payload-12345".utf8))
        #expect(FileManager.default.fileExists(atPath: okSource.path))
        #expect(FileManager.default.fileExists(atPath: failSource.path))
        #expect(try Data(contentsOf: failSource) == Data("fail-payload-67890".utf8))

        // Local-to-local sync transfers files cleanly without creating gotoo-sync-read-* directories.
        let localTarget = LocalSyncEndpoint(rootURL: rightDir)
        let localItems = try await FolderSyncService.scan(
            left: localSource,
            right: localTarget,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let localResult = await FolderSyncService.execute(
            items: localItems,
            left: localSource,
            right: localTarget
        )
        #expect(localResult.succeeded == 2)
        #expect(localResult.failed == 0)
        #expect(try Data(contentsOf: rightDir.appendingPathComponent("ok.bin")) == Data("ok-payload-12345".utf8))
        #expect(try Data(contentsOf: rightDir.appendingPathComponent("fail.bin")) == Data("fail-payload-67890".utf8))
        let afterTempReadDirs = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                .filter { $0.hasPrefix("gotoo-sync-read-") }
        )
        #expect(afterTempReadDirs.subtracting(baselineTempReadDirs).isEmpty)
    }

    @Test("Default SyncEndpoint.withReadableLocalFile cleans up remote temp directory on both success and failure")
    func remoteEndpointScopedReadCleansUpTempDirectoryOnSuccessAndFailure() async throws {
        let now = Date()
        let remote = InstrumentedSyncEndpoint(
            name: "RemoteTemp",
            path: "remote://temp",
            requiresSnapshotForReadOrDelete: false,
            initialFiles: [
                "doc.txt": (Data("remote-payload".utf8), now, nil)
            ]
        )

        let successTempDir: URL = try await remote.withReadableLocalFile(
            relativePath: "doc.txt",
            snapshot: nil,
            isCancelled: { false }
        ) { tempFile in
            #expect(FileManager.default.fileExists(atPath: tempFile.path))
            let contents = try? String(contentsOf: tempFile, encoding: .utf8)
            #expect(contents == "remote-payload")
            return tempFile.deletingLastPathComponent()
        }
        #expect(!FileManager.default.fileExists(atPath: successTempDir.path))

        final class URLBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: URL?

            func set(_ url: URL) {
                lock.withLock { value = url }
            }

            func get() -> URL? {
                lock.withLock { value }
            }
        }
        let failureDirBox = URLBox()
        var failedAsExpected = false
        do {
            let _: Void = try await remote.withReadableLocalFile(
                relativePath: "doc.txt",
                snapshot: nil,
                isCancelled: { false }
            ) { tempFile in
                failureDirBox.set(tempFile.deletingLastPathComponent())
                #expect(FileManager.default.fileExists(atPath: tempFile.path))
                throw FileOpError(message: "模拟消费端失败")
            }
        } catch {
            failedAsExpected = true
        }
        #expect(failedAsExpected)
        let failureTempDir = try #require(failureDirBox.get())
        #expect(!FileManager.default.fileExists(atPath: failureTempDir.path))
    }

    @Test("LocalSyncEndpoint skips trashing when syncing a file onto itself or onto a hard link to the same inode")
    func localSyncEndpointSameFileAndHardLinkWriteSucceedsWithoutTrashing() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-samefile-sync-\(UUID().uuidString)", isDirectory: true)
        let leftDir = dir.appendingPathComponent("Left", isDirectory: true)
        let rightDir = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Identical file path
        let selfFile = leftDir.appendingPathComponent("self.txt")
        try Data("keep-me-intact".utf8).write(to: selfFile)
        let selfEndpoint = LocalSyncEndpoint(rootURL: leftDir)
        let selfTrashRecord = try await selfEndpoint.writeFromLocalFileReturningTrashRecord(
            selfFile,
            relativePath: "self.txt",
            snapshot: nil,
            isCancelled: { false }
        )
        #expect(selfTrashRecord == nil)
        #expect(FileManager.default.fileExists(atPath: selfFile.path))
        #expect(try String(contentsOf: selfFile, encoding: .utf8) == "keep-me-intact")

        // 2. Hard link to the same inode across two local sync roots
        let leftShared = leftDir.appendingPathComponent("shared.txt")
        let rightShared = rightDir.appendingPathComponent("shared.txt")
        try Data("hardlink-content".utf8).write(to: leftShared)
        try FileManager.default.linkItem(at: leftShared, to: rightShared)
        #expect(FileService.isSameFile(leftShared, rightShared))

        let now = Date()
        let item = FolderSyncItem(
            id: "shared.txt",
            relativePath: "shared.txt",
            status: .leftNewer,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 16,
            rightSize: 16,
            leftModified: now,
            rightModified: now
        )
        let result = await FolderSyncService.execute(
            items: [item],
            left: LocalSyncEndpoint(rootURL: leftDir),
            right: LocalSyncEndpoint(rootURL: rightDir)
        )
        #expect(result.succeeded == 1)
        #expect(result.failed == 0)
        #expect(result.transactionID == nil)
        #expect(FileManager.default.fileExists(atPath: leftShared.path))
        #expect(FileManager.default.fileExists(atPath: rightShared.path))
        #expect(FileService.isSameFile(leftShared, rightShared))
        #expect(try String(contentsOf: rightShared, encoding: .utf8) == "hardlink-content")

        let leftStaging = try FileManager.default.contentsOfDirectory(atPath: leftDir.path)
            .filter { $0.hasPrefix(".gotoo-sync-stage-") }
        let rightStaging = try FileManager.default.contentsOfDirectory(atPath: rightDir.path)
            .filter { $0.hasPrefix(".gotoo-sync-stage-") }
        #expect(leftStaging.isEmpty)
        #expect(rightStaging.isEmpty)
    }
}
