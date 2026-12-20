import AppKit
import Foundation
import Testing
@testable import GotooCore

// MARK: - Test Doubles

private final class SnapshotCountingEndpoint: SyncEndpoint, @unchecked Sendable {
    private let lock = NSLock()
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }
    let requiresSnapshotForReadOrDelete: Bool
    let maxConcurrentOperations: Int
    private var files: [String: (data: Data, modified: Date, remoteID: String?)]
    private var _listSnapshotsCalls = 0
    private var _readCalls = 0
    private var _writeCalls = 0
    private var _deleteCalls = 0

    var listSnapshotsCalls: Int { lock.withLock { _listSnapshotsCalls } }
    var readCalls: Int { lock.withLock { _readCalls } }
    var writeCalls: Int { lock.withLock { _writeCalls } }
    var deleteCalls: Int { lock.withLock { _deleteCalls } }

    init(
        name: String,
        path: String,
        requiresSnapshotForReadOrDelete: Bool = true,
        maxConcurrentOperations: Int = 2,
        initialFiles: [String: (Data, Date, String?)] = [:]
    ) {
        self.displayName = name
        self.displayPath = path
        self.requiresSnapshotForReadOrDelete = requiresSnapshotForReadOrDelete
        self.maxConcurrentOperations = maxConcurrentOperations
        self.files = initialFiles
    }

    func fileData(for relativePath: String) -> Data? {
        lock.withLock { files[relativePath]?.data }
    }

    func listSnapshots(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [String: SyncFileSnapshot] {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "Cancelled")
        }
        return lock.withLock {
            _listSnapshotsCalls += 1
            var result: [String: SyncFileSnapshot] = [:]
            for (rel, entry) in files {
                let segments = rel.split(separator: "/").map(String.init)
                if !options.includeHidden, segments.contains(where: { $0.hasPrefix(".") }) {
                    continue
                }
                let name = segments.last ?? rel
                if options.excludePatterns.contains(where: {
                    FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0)
                }) {
                    continue
                }
                result[rel] = SyncFileSnapshot(
                    size: Int64(entry.data.count),
                    modified: entry.modified,
                    remoteID: entry.remoteID
                )
            }
            return result
        }
    }

    func readToLocalTempFile(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "Cancelled")
        }
        if requiresSnapshotForReadOrDelete, snapshot?.remoteID == nil {
            throw FileOpError(message: "Missing snapshot metadata for read: \(relativePath)")
        }
        let data: Data? = lock.withLock {
            _readCalls += 1
            return files[relativePath]?.data
        }
        guard let data else {
            throw FileOpError(message: "Missing file: \(relativePath)")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-test-sync-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFile = tempDir.appendingPathComponent(URL(fileURLWithPath: relativePath).lastPathComponent)
        try data.write(to: tempFile)
        return tempFile
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "Cancelled")
        }
        let data = try Data(contentsOf: localURL)
        lock.withLock {
            _writeCalls += 1
            files[relativePath] = (data, Date(), "written-\(relativePath)")
        }
    }

    func deleteFile(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "Cancelled")
        }
        if requiresSnapshotForReadOrDelete, snapshot?.remoteID == nil {
            throw FileOpError(message: "Missing snapshot metadata for delete: \(relativePath)")
        }
        lock.withLock {
            _deleteCalls += 1
            files.removeValue(forKey: relativePath)
        }
    }
}

private final class ProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _updates: [FolderSyncProgress] = []

    var updates: [FolderSyncProgress] { lock.withLock { _updates } }

    func append(_ update: FolderSyncProgress) {
        lock.withLock {
            _updates.append(update)
        }
    }
}

// MARK: - Synced Browsing & Folder Sync Tests

@Suite("Synced Browsing and Snapshot Folder Sync")
struct SyncedBrowsingAndFolderSyncTests {

    // MARK: - 1. SyncBrowseAnchor & SyncRelativeDelta

    @Test("Relative delta maps local pane with differing root folder names across child, nested, and parent steps")
    func relativeDeltaAcrossDifferingLocalRoots() {
        let leftAnchor = SyncBrowseAnchor.local(URL(fileURLWithPath: "/tmp/project-local", isDirectory: true))
        let rightAnchor = SyncBrowseAnchor.local(URL(fileURLWithPath: "/var/backups/release-mirror", isDirectory: true))

        // Navigate into nested subfolder
        let leftNested = SyncBrowseAnchor.local(URL(fileURLWithPath: "/tmp/project-local/src/views", isDirectory: true))
        let nestedDelta = leftAnchor.relativeDelta(to: leftNested)
        #expect(nestedDelta == SyncRelativeDelta(upLevels: 0, downSegments: ["src", "views"]))
        #expect(rightAnchor.applyingLocal(nestedDelta!)?.path == "/var/backups/release-mirror/src/views")

        // Navigate back to anchor
        let backDelta = leftAnchor.relativeDelta(to: leftAnchor)
        #expect(backDelta == SyncRelativeDelta(upLevels: 0, downSegments: []))
        #expect(rightAnchor.applyingLocal(backDelta!)?.path == "/var/backups/release-mirror")

        // Navigate above anchor to sibling directory
        let leftParent = SyncBrowseAnchor.local(URL(fileURLWithPath: "/tmp", isDirectory: true))
        let parentDelta = leftAnchor.relativeDelta(to: leftParent)
        #expect(parentDelta == SyncRelativeDelta(upLevels: 1, downSegments: []))
        #expect(rightAnchor.applyingLocal(parentDelta!)?.path == "/var/backups")
    }

    @Test("Relative delta maps local navigation onto remote SFTP/WebDAV and cloud anchors")
    func relativeDeltaCrossBackendLocalToRemoteAndCloud() {
        let localAnchor = SyncBrowseAnchor.local(URL(fileURLWithPath: "/workspace/site", isDirectory: true))
        let localCurrent = SyncBrowseAnchor.local(URL(fileURLWithPath: "/workspace/site/assets/images", isDirectory: true))
        let delta = localAnchor.relativeDelta(to: localCurrent)
        #expect(delta == SyncRelativeDelta(upLevels: 0, downSegments: ["assets", "images"]))

        let serverID = UUID()
        let remoteAnchor = SyncBrowseAnchor.remote(serverID: serverID, basePath: "/var/www/html")
        let appliedRemote = remoteAnchor.applyingRemote(delta!)
        #expect(appliedRemote?.serverID == serverID)
        #expect(appliedRemote?.path == "/var/www/html/assets/images")

        let accountID = UUID()
        let cloudAnchor = SyncBrowseAnchor.cloud(
            accountID: accountID,
            rootFolderID: "folder-site",
            breadcrumbs: [
                CloudBreadcrumb(id: "root", name: "My Drive"),
                CloudBreadcrumb(id: "folder-site", name: "SiteMirror"),
            ]
        )
        let appliedCloud = cloudAnchor.applyingCloud(delta!)
        #expect(appliedCloud?.accountID == accountID)
        #expect(appliedCloud?.startFolderID == "folder-site")
        #expect(appliedCloud?.baseBreadcrumbs.count == 2)
        #expect(appliedCloud?.downSegments == ["assets", "images"])

        // Navigate up one level from cloud anchor
        let upDelta = SyncRelativeDelta(upLevels: 1, downSegments: ["other"])
        let appliedCloudUp = cloudAnchor.applyingCloud(upDelta)
        #expect(appliedCloudUp?.startFolderID == "root")
        #expect(appliedCloudUp?.baseBreadcrumbs.map(\.id) == ["root"])
        #expect(appliedCloudUp?.downSegments == ["other"])
    }

    @Test("Relative delta returns nil when backend, server, or cloud account mismatches")
    func relativeDeltaRejectsMismatchedBackends() {
        let s1 = UUID()
        let s2 = UUID()
        let a1 = UUID()
        let a2 = UUID()

        let remote1 = SyncBrowseAnchor.remote(serverID: s1, basePath: "/a")
        let remote2 = SyncBrowseAnchor.remote(serverID: s2, basePath: "/a/b")
        #expect(remote1.relativeDelta(to: remote2) == nil)

        let cloud1 = SyncBrowseAnchor.cloud(
            accountID: a1,
            rootFolderID: "root",
            breadcrumbs: [CloudBreadcrumb(id: "root", name: "Root")]
        )
        let cloud2 = SyncBrowseAnchor.cloud(
            accountID: a2,
            rootFolderID: "root",
            breadcrumbs: [CloudBreadcrumb(id: "root", name: "Root")]
        )
        #expect(cloud1.relativeDelta(to: cloud2) == nil)

        let local = SyncBrowseAnchor.local(URL(fileURLWithPath: "/tmp", isDirectory: true))
        #expect(local.relativeDelta(to: remote1) == nil)
        #expect(remote1.relativeDelta(to: cloud1) == nil)
    }

    @MainActor
    @Test("AppState.toggleSyncBrowsing records per-pane anchors when enabled and clears them when disabled")
    func appStateToggleSyncBrowsingRecordsAndClearsAnchors() {
        let tempSettings = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-anchor-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempSettings) }

        let state = AppState(settingsURL: tempSettings, initialSettings: UserSettings(), monitorVolumes: false)
        state.addTab(url: FileManager.default.homeDirectoryForCurrentUser, activate: true)
        state.setActiveTabLayout(.vertical)
        guard let tab = state.activeTab, tab.visiblePanes.count >= 2 else {
            Issue.record("Expected at least two visible panes in vertical layout")
            return
        }
        let leftPaneID = tab.visiblePanes[0].id
        let rightPaneID = tab.visiblePanes[1].id

        let leftURL = URL(fileURLWithPath: "/tmp/left-anchor", isDirectory: true)
        let rightServerID = UUID()
        state.updatePane(id: leftPaneID) { pane in
            pane.currentURL = leftURL
            pane.activeServerID = nil
            pane.activeCloudAccountID = nil
        }
        state.updatePane(id: rightPaneID) { pane in
            pane.activeServerID = rightServerID
            pane.remotePath = "/srv/www"
            pane.activeCloudAccountID = nil
        }

        state.toggleSyncBrowsing()
        #expect(state.activeTab?.syncBrowsing == true)
        #expect(state.activeTab?.syncBrowseAnchors[leftPaneID] == .local(leftURL.standardizedFileURL))
        #expect(state.activeTab?.syncBrowseAnchors[rightPaneID] == .remote(serverID: rightServerID, basePath: "/srv/www"))

        state.toggleSyncBrowsing()
        #expect(state.activeTab?.syncBrowsing == false)
        #expect(state.activeTab?.syncBrowseAnchors.isEmpty == true)
    }

    // MARK: - 2. FolderSyncService Plan, Snapshot Reuse, Progress & Conflict Semantics

    @Test("FolderSyncService.scanPlan + execute reuses cached snapshots with zero extra listSnapshots calls and emits progress")
    func folderSyncPlanReusesSnapshotsAndEmitsProgress() async throws {
        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "sftp://left",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "keep/a.txt": (Data("alpha".utf8), now, "l-a"),
                "keep/b.txt": (Data("beta-123".utf8), now, "l-b"),
                "ignored/temp.tmp": (Data("skip".utf8), now, "l-tmp"),
            ]
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "webdav://right",
            requiresSnapshotForReadOrDelete: true,
            initialFiles: [
                "stale/old.txt": (Data("old".utf8), now, "r-old")
            ]
        )

        let options = FolderSyncOptions(
            mode: .updateRight,
            includeHidden: false,
            deleteExtraneous: true,
            excludePatterns: ["*.tmp"]
        )
        let plan = try await FolderSyncService.scanPlan(left: left, right: right, options: options)

        #expect(left.listSnapshotsCalls == 1)
        #expect(right.listSnapshotsCalls == 1)
        #expect(plan.items.count == 3)
        #expect(plan.leftSnapshots["ignored/temp.tmp"] == nil)
        #expect(plan.leftSnapshots["keep/a.txt"]?.remoteID == "l-a")
        #expect(plan.rightSnapshots["stale/old.txt"]?.remoteID == "r-old")

        // Even if caller passes items without per-item snapshots, plan's cached snapshot maps must prevent any extra listSnapshots calls
        let strippedItems = plan.items.map { item in
            FolderSyncItem(
                id: item.id,
                relativePath: item.relativePath,
                status: item.status,
                action: item.action,
                isIncluded: item.isIncluded,
                leftSize: item.leftSize,
                rightSize: item.rightSize,
                leftModified: item.leftModified,
                rightModified: item.rightModified
            )
        }

        let collector = ProgressCollector()
        let result = await FolderSyncService.execute(
            items: strippedItems,
            left: left,
            right: right,
            leftSnapshots: plan.leftSnapshots,
            rightSnapshots: plan.rightSnapshots,
            onProgress: { progress in
                collector.append(progress)
            }
        )

        #expect(result.succeeded == 3)
        #expect(result.failed == 0)
        #expect(!result.cancelled)
        #expect(left.listSnapshotsCalls == 1)
        #expect(right.listSnapshotsCalls == 1)
        #expect(right.fileData(for: "keep/a.txt") == Data("alpha".utf8))
        #expect(right.fileData(for: "keep/b.txt") == Data("beta-123".utf8))
        #expect(right.fileData(for: "stale/old.txt") == nil)

        let updates = collector.updates
        #expect(!updates.isEmpty)
        let finalUpdate = updates.last
        #expect(finalUpdate?.totalCount == 3)
        #expect(finalUpdate?.completedCount == 3)
        #expect(finalUpdate?.transferredBytes == Int64("alpha".utf8.count + "beta-123".utf8.count))
    }

    @Test("Two-way sync marks sizeDiff and ambiguous timestamps as .conflict defaulting to .skip and excluded")
    func twoWaySyncMarksAmbiguousDivergencesAsConflict() async throws {
        let sameTime = Date(timeIntervalSince1970: 1_700_000_000)
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            requiresSnapshotForReadOrDelete: false,
            initialFiles: [
                "same-time-diff-size.txt": (Data("short".utf8), sameTime, nil),
                "missing-mtime.txt": (Data("left-payload".utf8), Date.distantPast, nil),
                "left-newer.txt": (Data("newer".utf8), sameTime.addingTimeInterval(60), nil),
            ]
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            requiresSnapshotForReadOrDelete: false,
            initialFiles: [
                "same-time-diff-size.txt": (Data("much-longer-content".utf8), sameTime, nil),
                "missing-mtime.txt": (Data("right-payload-different".utf8), sameTime, nil),
                "left-newer.txt": (Data("older".utf8), sameTime, nil),
            ]
        )

        let plan = try await FolderSyncService.scanPlan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .twoWay)
        )

        let byPath = Dictionary(uniqueKeysWithValues: plan.items.map { ($0.relativePath, $0) })

        let sizeConflict = byPath["same-time-diff-size.txt"]
        #expect(sizeConflict?.status == .conflict)
        #expect(sizeConflict?.action == .skip)
        #expect(sizeConflict?.isIncluded == false)

        let mtimeConflict = byPath["missing-mtime.txt"]
        #expect(mtimeConflict?.status == .conflict)
        #expect(mtimeConflict?.action == .skip)
        #expect(mtimeConflict?.isIncluded == false)

        let clearWinner = byPath["left-newer.txt"]
        #expect(clearWinner?.status == .leftNewer)
        #expect(clearWinner?.action == .copyToRight)
        #expect(clearWinner?.isIncluded == true)

        // One-way mode still resolves sizeDiff in favor of source side without marking conflict
        let oneWayPlan = try await FolderSyncService.scanPlan(
            left: left,
            right: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        let oneWayByPath = Dictionary(uniqueKeysWithValues: oneWayPlan.items.map { ($0.relativePath, $0) })
        #expect(oneWayByPath["same-time-diff-size.txt"]?.status == .sizeDiff)
        #expect(oneWayByPath["same-time-diff-size.txt"]?.action == .copyToRight)
        #expect(oneWayByPath["same-time-diff-size.txt"]?.isIncluded == true)
    }

    // MARK: - 3. SyncPresetStore Persistence & Zero-Credential Guarantee

    @Test("SyncPresetStore saves, overwrites by name, deletes, and never writes credentials to disk")
    func syncPresetStorePersistenceAndNoCredentials() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let serverID = UUID()
        let accountID = UUID()

        let sftpServer = ServerConnectionConfig(
            id: serverID,
            name: "Prod SFTP",
            kind: .sftp,
            host: "prod.example.com",
            port: 22,
            username: "deploy",
            basePath: "/var/www"
        )
        let secretPassword = "super-secret-sftp-password-999"
        let sftpEndpoint = SFTPSyncEndpoint(
            config: sftpServer,
            basePath: "/var/www/site",
            password: secretPassword
        )
        let leftRef = SyncEndpointReference.from(endpoint: sftpEndpoint)
        #expect(leftRef == .sftp(serverID: serverID, basePath: "/var/www/site"))

        let rightRef = SyncEndpointReference.cloud(
            accountID: accountID,
            rootFolderID: "folder-42",
            displayName: "Backups"
        )

        let preset = SyncPreset(
            name: "Nightly Deploy",
            leftEndpoint: leftRef!,
            rightEndpoint: rightRef,
            mode: .twoWay,
            includeHidden: true,
            deleteExtraneous: false,
            excludePatterns: [".DS_Store", "*.log"]
        )

        #expect(SyncPresetStore.save(preset, to: fileURL))
        let loaded = SyncPresetStore.loadAll(from: fileURL)
        #expect(loaded.count == 1)
        #expect(loaded[0].name == "Nightly Deploy")
        #expect(loaded[0].leftEndpoint == leftRef)
        #expect(loaded[0].rightEndpoint == rightRef)
        #expect(loaded[0].mode == .twoWay)
        #expect(loaded[0].includeHidden == true)
        #expect(loaded[0].excludePatterns == [".DS_Store", "*.log"])

        // Verify raw JSON contains no password field or plaintext secret
        let rawJSON = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!rawJSON.contains(secretPassword))
        #expect(!rawJSON.lowercased().contains("password"))

        // Overwrite by same name preserves ID and updates fields
        let updated = SyncPreset(
            name: "Nightly Deploy",
            leftEndpoint: .local(path: "/tmp/local-src"),
            rightEndpoint: rightRef,
            mode: .updateRight,
            includeHidden: false,
            deleteExtraneous: true,
            excludePatterns: ["*.tmp"]
        )
        #expect(SyncPresetStore.save(updated, to: fileURL))
        let afterUpdate = SyncPresetStore.loadAll(from: fileURL)
        #expect(afterUpdate.count == 1)
        #expect(afterUpdate[0].id == loaded[0].id)
        #expect(afterUpdate[0].mode == .updateRight)
        #expect(afterUpdate[0].deleteExtraneous == true)

        // Delete removes preset
        SyncPresetStore.delete(id: afterUpdate[0].id, from: fileURL)
        #expect(SyncPresetStore.loadAll(from: fileURL).isEmpty)
    }

    @MainActor
    @Test("SyncEndpointReference resolves saved SFTP/WebDAV servers via runtime password lookup")
    func syncEndpointReferenceResolvesViaPasswordLookup() {
        let serverID = UUID()
        let server = ServerConnectionConfig(
            id: serverID,
            name: "Staging WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "editor",
            basePath: "/dav"
        )
        let ref = SyncEndpointReference.webdav(serverID: serverID, basePath: "/dav/docs")
        var lookedUpAccount: String?
        let endpoint = ref.resolveEndpoint(
            servers: [server],
            cloudAccounts: [],
            cloudService: CloudDriveService(),
            tailscaleStatus: .empty,
            passwordLookup: { account in
                lookedUpAccount = account
                return "runtime-keychain-secret"
            }
        )
        let webdav = endpoint as? WebDAVSyncEndpoint
        #expect(webdav != nil)
        #expect(webdav?.basePath == "/dav/docs")
        #expect(webdav?.password == "runtime-keychain-secret")
        #expect(lookedUpAccount == serverID.uuidString)
    }

    // MARK: - 4. FolderSyncWindowController Endpoint Picker Menu & Preset Application

    @MainActor
    @Test("FolderSyncWindowController endpoint menu includes local folder, active panes, saved servers, and cloud accounts")
    func folderSyncWindowEndpointMenuIncludesAllSources() async {
        let tempSettings = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-menu-settings-\(UUID().uuidString).json")
        let tempPresets = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sync-menu-presets-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: tempSettings)
            try? FileManager.default.removeItem(at: tempPresets)
        }

        let sftpServer = ServerConnectionConfig(
            name: "Edge SFTP",
            kind: .sftp,
            host: "edge.example.com",
            basePath: "/srv/app"
        )
        let webdavServer = ServerConnectionConfig(
            name: "Docs WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            basePath: "/docs"
        )
        let ftpServer = ServerConnectionConfig(
            name: "Legacy FTP",
            kind: .ftp,
            host: "ftp.example.com",
            basePath: "/"
        )
        let cloudAccount = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work Drive"
        )

        var settings = UserSettings()
        settings.savedServers = [sftpServer, webdavServer, ftpServer]
        settings.cloudAccounts = [cloudAccount]

        let state = AppState(settingsURL: tempSettings, initialSettings: settings, monitorVolumes: false)
        let leftDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-left-\(UUID().uuidString)", isDirectory: true)
        let rightDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-right-\(UUID().uuidString)", isDirectory: true)
        state.addTab(url: leftDir, activate: true)

        let controller = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        controller.appState = state
        controller.presetFileURL = tempPresets

        for _ in 0..<100 where controller.isSyncOperationActive {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let menu = controller.buildEndpointMenu(forSide: true)
        let titles = menu.items.map(\.title)

        #expect(titles.contains("选择本地文件夹…"))
        #expect(titles.contains(where: { $0.contains("窗格 1：") }))
        #expect(titles.contains(where: { $0.contains("Edge SFTP") && $0.contains("SFTP") }))
        #expect(titles.contains(where: { $0.contains("Docs WebDAV") && $0.contains("WebDAV") }))
        #expect(!titles.contains(where: { $0.contains("Legacy FTP") }))
        #expect(titles.contains(where: { $0.contains("Work Drive") }))
        #expect(controller.isCancelSyncButtonHidden == true)
        #expect(controller.isProgressBarHidden == true)

        // Applying a valid local preset updates endpoints and returns true
        let preset = SyncPreset(
            name: "Local Pair",
            leftEndpoint: .local(path: leftDir.path),
            rightEndpoint: .local(path: rightDir.path),
            mode: .twoWay,
            includeHidden: true,
            deleteExtraneous: true,
            excludePatterns: ["*.bak"]
        )
        #expect(controller.applyPreset(preset) == true)
        controller.cancelActiveOperation()
    }

    // MARK: - 5. LocalSyncEndpoint Directory Pruning, Symlink Containment, Cancellation & Performance

    private final class AtomicCheckCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func incrementAndGet() -> Int {
            lock.withLock {
                count += 1
                return count
            }
        }
    }

    private final class TaskCancelTrigger: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<[String: SyncFileSnapshot], Error>?
        private var checks = 0

        func attach(_ task: Task<[String: SyncFileSnapshot], Error>) {
            lock.withLock {
                self.task = task
            }
        }

        func onCheck() -> Bool {
            let taskToCancel: Task<[String: SyncFileSnapshot], Error>? = lock.withLock {
                checks += 1
                return checks == 2 ? task : nil
            }
            taskToCancel?.cancel()
            return false
        }
    }

    @Test("LocalSyncEndpoint prunes excluded directories like node_modules and build across nested subtrees")
    func localSyncEndpointPrunesExcludedDirectories() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-local-prune-\(UUID().uuidString)", isDirectory: true)
        let leftRoot = tempRoot.appendingPathComponent("Left", isDirectory: true)
        let rightRoot = tempRoot.appendingPathComponent("Right", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let filesToCreate = [
            "src/index.swift",
            "src/app.tmp",
            "node_modules/pkg/index.js",
            "node_modules/pkg/nested/deep/util.js",
            "packages/web/build/output.js",
            "packages/web/src/main.ts",
            "docs/generated/api.html",
            "docs/readme.md",
        ]
        try fm.createDirectory(at: leftRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightRoot, withIntermediateDirectories: true)
        for rel in filesToCreate {
            let fileURL = leftRoot.appendingPathComponent(rel)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("content-\(rel)".utf8).write(to: fileURL)
        }

        let options = FolderSyncOptions(
            mode: .updateRight,
            excludePatterns: ["node_modules", "build", "docs/generated", "*.tmp"]
        )
        let expectedKeys: Set<String> = [
            "src/index.swift",
            "packages/web/src/main.ts",
            "docs/readme.md",
        ]

        let endpoint = LocalSyncEndpoint(rootURL: leftRoot)
        let asyncSnapshots = try await endpoint.listSnapshots(options: options, isCancelled: { false })
        #expect(Set(asyncSnapshots.keys) == expectedKeys)

        let syncSnapshots = FolderSyncService.collectLocalSnapshots(under: leftRoot, options: options)
        #expect(Set(syncSnapshots.keys) == expectedKeys)

        let plan = try await FolderSyncService.scanPlan(
            left: endpoint,
            right: LocalSyncEndpoint(rootURL: rightRoot),
            options: options
        )
        #expect(Set(plan.items.map(\.relativePath)) == expectedKeys)
    }

    @Test("LocalSyncEndpoint preserves containment for symlinked roots, symlinked subdirectories, and sibling prefix boundaries")
    func localSyncEndpointPreservesSymlinkAndPrefixContainment() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-local-symlink-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let projectRoot = tempRoot.appendingPathComponent("Project", isDirectory: true)
        let siblingRoot = tempRoot.appendingPathComponent("ProjectBackup", isDirectory: true)
        let outsideRoot = tempRoot.appendingPathComponent("Outside", isDirectory: true)
        let projectAlias = tempRoot.appendingPathComponent("ProjectAlias")

        try fm.createDirectory(at: projectRoot.appendingPathComponent("safe", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideRoot, withIntermediateDirectories: true)

        try Data("keep".utf8).write(to: projectRoot.appendingPathComponent("safe/keep.txt"))
        try Data("sibling".utf8).write(to: siblingRoot.appendingPathComponent("sibling.txt"))
        let outsideSecret = outsideRoot.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideSecret)

        try fm.createSymbolicLink(at: projectRoot.appendingPathComponent("linkDir"), withDestinationURL: outsideRoot)
        try fm.createSymbolicLink(at: projectRoot.appendingPathComponent("linkFile.txt"), withDestinationURL: outsideSecret)
        try fm.createSymbolicLink(at: projectAlias, withDestinationURL: projectRoot)

        let options = FolderSyncOptions(excludePatterns: [])
        let directSnapshots = try await LocalSyncEndpoint(rootURL: projectRoot).listSnapshots(options: options, isCancelled: { false })
        let aliasSnapshots = try await LocalSyncEndpoint(rootURL: projectAlias).listSnapshots(options: options, isCancelled: { false })

        #expect(Set(directSnapshots.keys) == ["safe/keep.txt"])
        #expect(Set(aliasSnapshots.keys) == ["safe/keep.txt"])
    }

    @Test("LocalSyncEndpoint stops local scans on predicate cancellation and Swift Task cancellation")
    func localSyncEndpointRespectsCancellation() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-local-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        for dirIndex in 0..<5 {
            let subDir = tempRoot.appendingPathComponent("dir-\(dirIndex)", isDirectory: true)
            try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
            for fileIndex in 0..<10 {
                try Data("data".utf8).write(to: subDir.appendingPathComponent("file-\(fileIndex).txt"))
            }
        }

        let endpoint = LocalSyncEndpoint(rootURL: tempRoot)
        let options = FolderSyncOptions(excludePatterns: [])

        // Pre-cancelled predicate
        let preCancelled = try await endpoint.listSnapshots(options: options, isCancelled: { true })
        #expect(preCancelled.isEmpty)

        // Mid-scan predicate cancellation
        let counter = AtomicCheckCounter()
        let midCancelled = try await endpoint.listSnapshots(
            options: options,
            isCancelled: {
                counter.incrementAndGet() > 3
            })
        #expect(midCancelled.isEmpty)

        // Pre-cancelled Swift Task returns empty without scanning
        let (preStream, preContinuation) = AsyncStream<Void>.makeStream()
        let preCancelTask = Task {
            for await _ in preStream { break }
            return try await endpoint.listSnapshots(options: options, isCancelled: { false })
        }
        preCancelTask.cancel()
        preContinuation.yield()
        preContinuation.finish()
        let preTaskResult = try await preCancelTask.value
        #expect(preTaskResult.isEmpty)

        // Mid-scan Swift Task cancellation propagates via withTaskCancellationHandler
        let trigger = TaskCancelTrigger()
        let (readyStream, readyContinuation) = AsyncStream<Void>.makeStream()
        let midCancelTask = Task {
            for await _ in readyStream { break }
            return try await endpoint.listSnapshots(
                options: options,
                isCancelled: {
                    trigger.onCheck()
                })
        }
        trigger.attach(midCancelTask)
        readyContinuation.yield()
        readyContinuation.finish()
        let midTaskResult = try await midCancelTask.value
        #expect(midTaskResult.isEmpty)
    }

    @Test("LocalSyncEndpoint directory pruning speeds up scans with a large excluded directory")
    func localSyncEndpointDirectoryPruningSpeedup() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-local-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        for index in 0..<10 {
            try Data("source-\(index)".utf8).write(to: srcDir.appendingPathComponent("file-\(index).swift"))
        }

        let nodeModules = tempRoot.appendingPathComponent("node_modules", isDirectory: true)
        for pkgIndex in 0..<40 {
            let pkgDir = nodeModules.appendingPathComponent("pkg-\(pkgIndex)", isDirectory: true)
            try fm.createDirectory(at: pkgDir, withIntermediateDirectories: true)
            for fileIndex in 0..<50 {
                try Data("module".utf8).write(to: pkgDir.appendingPathComponent("mod-\(fileIndex).js"))
            }
        }

        let endpoint = LocalSyncEndpoint(rootURL: tempRoot)
        let unprunedOptions = FolderSyncOptions(excludePatterns: [])
        let prunedOptions = FolderSyncOptions(excludePatterns: ["node_modules"])

        let clock = ContinuousClock()
        var unprunedDuration = Duration.zero
        var prunedDuration = Duration.zero

        for _ in 0..<3 {
            let unprunedStart = clock.now
            let unpruned = try await endpoint.listSnapshots(options: unprunedOptions, isCancelled: { false })
            unprunedDuration += clock.now - unprunedStart
            #expect(unpruned.count == 2010)

            let prunedStart = clock.now
            let pruned = try await endpoint.listSnapshots(options: prunedOptions, isCancelled: { false })
            prunedDuration += clock.now - prunedStart
            #expect(pruned.count == 10)
        }

        #expect(prunedDuration < unprunedDuration)
    }
}
