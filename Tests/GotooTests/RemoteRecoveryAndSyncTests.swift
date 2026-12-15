import AppKit
import Foundation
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

    func listSnapshots(options: FolderSyncOptions, isCancelled: @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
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

    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @Sendable () -> Bool) async throws -> URL {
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

    func writeFromLocalFile(_ localURL: URL, relativePath: String, isCancelled: @Sendable () -> Bool) async throws {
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

    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @Sendable () -> Bool) async throws {
        if isCancelled() {
            throw FileOpError(message: "删除已取消")
        }
        lock.withLock {
            files.removeValue(forKey: relativePath)
        }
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
        browser.apply(pane: cloudPane, showHidden: false)
        #expect(browser.isRemoteErrorBannerVisible)
        #expect(browser.displayedRemoteErrorMessage == "OAuth 令牌已过期，请重新认证")
        #expect(browser.remoteReconnectButtonTitle == "重新认证")

        browser.triggerRemoteErrorRetryForTesting()
        browser.triggerRemoteErrorReconnectForTesting()
        #expect(retryCount == 1)
        #expect(reconnectCount == 1)

        // Clearing cloud error hides banner
        cloudPane.cloudErrorMessage = nil
        browser.apply(pane: cloudPane, showHidden: false)
        #expect(!browser.isRemoteErrorBannerVisible)

        // WebDAV/SFTP error state
        let serverID = UUID()
        let remotePane = PaneState(
            currentURL: RemoteLocationURL.make(serverID: serverID, remotePath: "/data"),
            activeServerID: serverID,
            remotePath: "/data",
            remoteErrorMessage: "WebDAV 连接超时 (HTTP 504)"
        )
        browser.apply(pane: remotePane, showHidden: false)
        #expect(browser.isRemoteErrorBannerVisible)
        #expect(browser.displayedRemoteErrorMessage == "WebDAV 连接超时 (HTTP 504)")
        #expect(browser.remoteReconnectButtonTitle == "重新连接")
    }

    // MARK: - 3. Bundled Public PKCE Google Client ID & Collapsible Custom OAuth Credentials

    @MainActor
    @Test("GoogleDriveClient provides a default public PKCE client ID and CloudDriveWindowController collapses custom fields by default")
    func bundledGoogleOAuthClientIDAndDisclosure() {
        #expect(!GoogleDriveClient.defaultDesktopClientID.isEmpty)
        #expect(GoogleDriveClient.defaultDesktopClientID.hasSuffix(".apps.googleusercontent.com"))
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: nil) == GoogleDriveClient.defaultDesktopClientID)
        #expect(GoogleDriveClient.resolvedClientID(override: "   ", account: nil) == GoogleDriveClient.defaultDesktopClientID)
        #expect(
            GoogleDriveClient.resolvedClientID(
                override: "custom-client.apps.googleusercontent.com",
                account: nil
            ) == "custom-client.apps.googleusercontent.com"
        )

        let customAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work Drive",
            clientID: "account-custom.apps.googleusercontent.com"
        )
        #expect(GoogleDriveClient.resolvedClientID(override: nil, account: customAccount) == "account-custom.apps.googleusercontent.com")

        let ctrl = CloudDriveWindowController()
        _ = ctrl.window
        #expect(!ctrl.isGoogleCustomOAuthExpanded)
        #expect(ctrl.effectiveGoogleClientID() == GoogleDriveClient.defaultDesktopClientID)

        ctrl.loadForEditing(customAccount)
        #expect(ctrl.isGoogleCustomOAuthExpanded)
        #expect(ctrl.effectiveGoogleClientID() == "account-custom.apps.googleusercontent.com")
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

    @Test("CloudDriveService.collectRecursiveDownloadPlan walks nested cloud folders and respects cancellation")
    func recursiveCloudDownloadPlan() async throws {
        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDrive")
        try secrets.saveTokens(
            CloudOAuthTokens(accessToken: "tok", refreshToken: "ref", expiresAt: Date().addingTimeInterval(3600)),
            forAccountID: account.id
        )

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
                            ["id": "f-2", "name": "deep.txt", "mimeType": "text/plain", "size": "34"],
                        ]
                    ]
                )
            }
            return try RecoveryMockTransport.jsonResponse(url: url, object: ["files": []])
        }

        let google = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let pan123 = Pan123Client(transport: transport, secretStore: secrets, retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0))
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-cache-\(UUID().uuidString)", isDirectory: true)
        let service = CloudDriveService(
            googleClient: google,
            pan123Client: pan123,
            cacheManager: CloudCacheManager(baseDirectory: cacheDir)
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
        #expect(plan.files.map(\.entry.name).sorted() == ["deep.txt", "top.txt"])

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

    @Test("CloudDriveService.copy invokes Google Drive files.copy endpoint with parent and new name")
    func googleDriveCopyEndpoint() async throws {
        let transport = RecoveryMockTransport()
        let secrets = InMemoryCloudSecretStore()
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "GDrive")
        try secrets.saveTokens(
            CloudOAuthTokens(accessToken: "tok", refreshToken: "ref", expiresAt: Date().addingTimeInterval(3600)),
            forAccountID: account.id
        )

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

        let google = GoogleDriveClient(
            transport: transport,
            secretStore: secrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let pan123 = Pan123Client(transport: transport, secretStore: secrets, retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0))
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-copy-cache-\(UUID().uuidString)", isDirectory: true)
        let service = CloudDriveService(
            googleClient: google,
            pan123Client: pan123,
            cacheManager: CloudCacheManager(baseDirectory: cacheDir)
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
        #expect(remoteTitles.contains("下载到本地…"))
        #expect(remoteTitles.contains("删除远程项目…"))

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
        #expect(cloudTitles.contains("立即下载到本地"))
        #expect(cloudTitles.contains("制作副本"))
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
                ),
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
        #expect(cmds == [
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
                "beta.txt": (Data("world".utf8), now),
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
        #expect(actionsByPath["alpha.txt"] == .copyLeftToRight)
        #expect(actionsByPath["broken.txt"] == .copyLeftToRight)
        #expect(actionsByPath["beta.txt"] == .copyRightToLeft)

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

        #expect(ctrl.lastExecutionSummaryText.contains("成功 3"))
        #expect(ctrl.lastExecutionSummaryText.contains("失败 2"))
        #expect(ctrl.lastExecutionErrors.count == 2)
        #expect(ctrl.isErrorDrawerExpanded)
    }
}
