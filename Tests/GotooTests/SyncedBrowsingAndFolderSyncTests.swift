import AppKit
import Foundation
import os
import Testing
@testable import GotooCore

// MARK: - Test Doubles

private final class SnapshotCountingEndpoint: SyncEndpoint, @unchecked Sendable {
    private let lock = NSLock()
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }
    let deletionBehavior: SyncEndpointDeletionBehavior
    let requiresSnapshotForReadOrDelete: Bool
    let maxConcurrentOperations: Int
    private let listSnapshotsError: (any Error)?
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
        deletionBehavior: SyncEndpointDeletionBehavior = .permanentDelete,
        requiresSnapshotForReadOrDelete: Bool = true,
        maxConcurrentOperations: Int = 2,
        listSnapshotsError: (any Error)? = nil,
        initialFiles: [String: (Data, Date, String?)] = [:]
    ) {
        self.displayName = name
        self.displayPath = path
        self.deletionBehavior = deletionBehavior
        self.requiresSnapshotForReadOrDelete = requiresSnapshotForReadOrDelete
        self.maxConcurrentOperations = maxConcurrentOperations
        self.listSnapshotsError = listSnapshotsError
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
        if let listSnapshotsError {
            lock.withLock { _listSnapshotsCalls += 1 }
            throw listSnapshotsError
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
            try? await Task.sleep(for: .milliseconds(10))
        }

        let menu = controller.buildEndpointMenu(forSide: true)
        let titles = menu.items.map(\.title)

        #expect(
            titles.contains(
                GotooL10n.text("folderSync.endpoint.chooseLocalFolder", defaultValue: "Choose Local Folder…")
            )
        )
        let pane1Prefix = String(
            format: GotooL10n.text("folderSync.endpoint.paneItemFormat", defaultValue: "Pane %d: %@"),
            1,
            ""
        )
        #expect(titles.contains(where: { $0.contains(pane1Prefix) }))
        #expect(titles.contains(where: { $0.contains("Edge SFTP") && $0.contains("SFTP") }))
        #expect(titles.contains(where: { $0.contains("Docs WebDAV") && $0.contains("WebDAV") }))
        #expect(titles.contains(where: { $0.contains("Legacy FTP") && $0.contains("FTP") }))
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
        let unprunedOptions = FolderSyncOptions(excludePatterns: [], useGlobalSkipRules: false)
        let prunedOptions = FolderSyncOptions(excludePatterns: ["node_modules"], useGlobalSkipRules: false)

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

    // MARK: - 6. Endpoint-Aware Deletion Semantics, Confirmation Sheet, Cancellation Rescan & Error Mapping

    @MainActor
    @Test("SyncEndpoint deletionBehavior and row action dropdown labels match local, cloud, SFTP, and WebDAV semantics")
    func endpointAwareDeletionBehaviorsAndRowActionLabels() {
        let localDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-del-label-local-\(UUID().uuidString)", isDirectory: true)
        let localEndpoint = LocalSyncEndpoint(rootURL: localDir)
        let cloudAccount = CloudDriveAccount(provider: .googleDrive, displayName: "Cloud Drive")
        let cloudEndpoint = CloudSyncEndpoint(
            account: cloudAccount,
            rootFolderID: "root",
            service: CloudDriveService()
        )
        let sftpConfig = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            basePath: "/srv/site"
        )
        let sftpEndpoint = SFTPSyncEndpoint(config: sftpConfig, basePath: "/srv/site", password: nil)
        let webdavConfig = ServerConnectionConfig(
            name: "Docs WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            basePath: "/docs"
        )
        let webdavEndpoint = WebDAVSyncEndpoint(config: webdavConfig, basePath: "/docs", password: nil)

        #expect(localEndpoint.deletionBehavior == .localTrash)
        #expect(cloudEndpoint.deletionBehavior == .cloudTrash)
        #expect(sftpEndpoint.deletionBehavior == .permanentDelete)
        #expect(webdavEndpoint.deletionBehavior == .permanentDelete)

        #expect(
            FolderSyncAction.trashRight.localizedTitle(
                leftDeletionBehavior: .localTrash,
                rightDeletionBehavior: .localTrash
            ) == GotooL10n.text("enum.folderSyncAction.trashRight", defaultValue: "Move Right to Trash")
        )
        #expect(
            FolderSyncAction.trashLeft.localizedTitle(
                leftDeletionBehavior: .cloudTrash,
                rightDeletionBehavior: .localTrash
            ) == GotooL10n.text("enum.folderSyncAction.cloudTrashLeft", defaultValue: "Move Left to Cloud Trash")
        )
        #expect(
            FolderSyncAction.trashRight.localizedTitle(
                leftDeletionBehavior: .localTrash,
                rightDeletionBehavior: .cloudTrash
            ) == GotooL10n.text("enum.folderSyncAction.cloudTrashRight", defaultValue: "Move Right to Cloud Trash")
        )
        #expect(
            FolderSyncAction.trashRight.localizedTitle(
                leftDeletionBehavior: .localTrash,
                rightDeletionBehavior: .permanentDelete
            ) == GotooL10n.text("enum.folderSyncAction.permanentDeleteRight", defaultValue: "Permanently Delete Right")
        )
        #expect(
            FolderSyncAction.trashLeft.localizedTitle(
                leftDeletionBehavior: .permanentDelete,
                rightDeletionBehavior: .localTrash
            ) == GotooL10n.text("enum.folderSyncAction.permanentDeleteLeft", defaultValue: "Permanently Delete Left")
        )

        let sampleItem = FolderSyncItem(
            id: "stale.txt",
            relativePath: "stale.txt",
            status: .onlyRight,
            action: .trashRight,
            isIncluded: true,
            leftSize: nil,
            rightSize: 16,
            leftModified: nil,
            rightModified: Date()
        )

        let cloudController = FolderSyncWindowController(
            leftEndpoint: localEndpoint,
            rightEndpoint: cloudEndpoint
        )
        defer { cloudController.window?.close() }
        cloudController.cancelActiveOperation()
        cloudController.setItemsForTesting([sampleItem])
        let cloudTitles = cloudController.rowActionTitlesForTesting(at: 0)
        #expect(cloudTitles.contains(GotooL10n.text("enum.folderSyncAction.trashLeft", defaultValue: "Move Left to Trash")))
        #expect(cloudTitles.contains(GotooL10n.text("enum.folderSyncAction.cloudTrashRight", defaultValue: "Move Right to Cloud Trash")))

        let remoteController = FolderSyncWindowController(
            leftEndpoint: webdavEndpoint,
            rightEndpoint: sftpEndpoint
        )
        defer { remoteController.window?.close() }
        remoteController.cancelActiveOperation()
        remoteController.setItemsForTesting([sampleItem])
        let remoteTitles = remoteController.rowActionTitlesForTesting(at: 0)
        #expect(remoteTitles.contains(GotooL10n.text("enum.folderSyncAction.permanentDeleteLeft", defaultValue: "Permanently Delete Left")))
        #expect(remoteTitles.contains(GotooL10n.text("enum.folderSyncAction.permanentDeleteRight", defaultValue: "Permanently Delete Right")))
    }

    @MainActor
    @Test("FolderSyncWindowController confirms permanent remote deletions on Execute and Retry Failed, and skips confirmation for safe syncs")
    func folderSyncPermanentDeletionConfirmationSheet() async {
        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }

        let now = Date()
        let remotePaths = [
            "a.txt",
            "b.txt",
            "c.txt",
            "d.txt",
            "e.txt",
            "f.txt",
        ]
        var remoteFiles: [String: (Data, Date, String?)] = [:]
        for path in remotePaths {
            remoteFiles[path] = (Data("payload".utf8), now, "id-\(path)")
        }
        let left = SnapshotCountingEndpoint(
            name: "LocalSource",
            path: "local://source",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false,
            initialFiles: ["keep.txt": (Data("hello".utf8), now, nil)]
        )
        let right = SnapshotCountingEndpoint(
            name: "Prod SFTP:/srv/app",
            path: "sftp://prod.example.com/srv/app",
            deletionBehavior: .permanentDelete,
            requiresSnapshotForReadOrDelete: false,
            initialFiles: remoteFiles
        )

        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer { controller.window?.close() }
        controller.cancelActiveOperation()

        let deleteItems = remotePaths.map { path in
            FolderSyncItem(
                id: path,
                relativePath: path,
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: 7,
                leftModified: nil,
                rightModified: now
            )
        }
        controller.setItemsForTesting(deleteItems)

        final class ConfirmCallRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var _calls: [(title: String, message: String, style: NSAlert.Style, isDestructive: Bool)] = []
            var calls: [(title: String, message: String, style: NSAlert.Style, isDestructive: Bool)] {
                lock.withLock { _calls }
            }
            func record(title: String, message: String, style: NSAlert.Style, isDestructive: Bool) {
                lock.withLock {
                    _calls.append((title, message, style, isDestructive))
                }
            }
            func reset() {
                lock.withLock { _calls.removeAll() }
            }
        }

        let recorder = ConfirmCallRecorder()

        // 1. Cancel aborts permanent remote deletion
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            recorder.record(title: title, message: message, style: style, isDestructive: isDestructive)
            return false
        }
        let cancelledRun = await controller.triggerExecuteForTesting()
        #expect(!cancelledRun)
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls[0].style == .warning)
        #expect(recorder.calls[0].isDestructive)
        #expect(recorder.calls[0].message.contains("Prod SFTP:/srv/app"))
        #expect(recorder.calls[0].message.contains("6"))
        #expect(recorder.calls[0].message.contains("a.txt"))
        #expect(recorder.calls[0].message.contains("e.txt"))
        #expect(!recorder.calls[0].message.contains("f.txt"))
        #expect(right.deleteCalls == 0)

        // 2. Confirm executes permanent remote deletions
        recorder.reset()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            recorder.record(title: title, message: message, style: style, isDestructive: isDestructive)
            return true
        }
        let confirmedRun = await controller.triggerExecuteForTesting()
        #expect(confirmedRun)
        #expect(recorder.calls.count == 1)
        #expect(right.deleteCalls == 6)
        controller.cancelActiveOperation()

        // 3. Copy-only and unchecked permanent deletions skip confirmation sheet
        recorder.reset()
        let safeItems = [
            FolderSyncItem(
                id: "keep.txt",
                relativePath: "keep.txt",
                status: .onlyLeft,
                action: .copyToRight,
                isIncluded: true,
                leftSize: 5,
                rightSize: nil,
                leftModified: now,
                rightModified: nil
            ),
            FolderSyncItem(
                id: "ignored.txt",
                relativePath: "ignored.txt",
                status: .onlyRight,
                action: .trashRight,
                isIncluded: false,
                leftSize: nil,
                rightSize: 5,
                leftModified: nil,
                rightModified: now
            ),
        ]
        controller.setItemsForTesting(safeItems)
        let copyOnlyRun = await controller.triggerExecuteForTesting()
        #expect(copyOnlyRun)
        #expect(recorder.calls.isEmpty)
        #expect(right.writeCalls == 1)
        controller.cancelActiveOperation()

        // 4. Retry Failed with permanent remote deletion also presents destructive confirmation
        recorder.reset()
        let retryItem = FolderSyncItem(
            id: "retry-del.txt",
            relativePath: "retry-del.txt",
            status: .onlyRight,
            action: .trashRight,
            isIncluded: true,
            leftSize: nil,
            rightSize: 4,
            leftModified: nil,
            rightModified: now
        )
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 0,
                failed: 1,
                cancelled: false,
                errors: ["retry-del.txt: timeout"],
                transactionID: nil,
                failedPaths: ["retry-del.txt"]
            ),
            executedItems: [retryItem]
        )
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            recorder.record(title: title, message: message, style: style, isDestructive: isDestructive)
            return false
        }
        let retryCancelled = await controller.triggerRetryFailedForTesting()
        #expect(!retryCancelled)
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls[0].style == .warning)
        #expect(recorder.calls[0].isDestructive)
        #expect(recorder.calls[0].message.contains("retry-del.txt"))
        #expect(right.deleteCalls == 6)

        recorder.reset()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            recorder.record(title: title, message: message, style: style, isDestructive: isDestructive)
            return true
        }
        let retryConfirmed = await controller.triggerRetryFailedForTesting()
        #expect(retryConfirmed)
        #expect(recorder.calls.count == 1)
        #expect(right.deleteCalls == 7)
        controller.cancelActiveOperation()
    }

    @MainActor
    @Test("FolderSyncWindowController cancellation clears retry state and error drawer, preserves summary, and rescans")
    func folderSyncCancellationClearsRetryStateAndRescans() async {
        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false,
            initialFiles: ["a.txt": (Data("1".utf8), now, nil)]
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false,
            initialFiles: [:]
        )

        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer { controller.window?.close() }
        for _ in 0..<100 where controller.isSyncOperationActive {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let staleFailedItem = FolderSyncItem(
            id: "old.txt",
            relativePath: "old.txt",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 1,
            rightSize: nil,
            leftModified: now,
            rightModified: nil
        )
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 0,
                failed: 1,
                cancelled: false,
                errors: ["old.txt: previous failure"],
                transactionID: nil,
                failedPaths: ["old.txt"]
            ),
            executedItems: [staleFailedItem]
        )
        #expect(controller.isErrorDrawerExpanded)
        #expect(controller.retryFailedItemPathsForTesting == ["old.txt"])

        let leftScansBefore = left.listSnapshotsCalls
        let rightScansBefore = right.listSnapshotsCalls

        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 2,
                failed: 0,
                cancelled: true,
                errors: [],
                transactionID: nil,
                failedPaths: []
            ),
            executedItems: [staleFailedItem],
            triggerRescan: true
        )

        for _ in 0..<100 where controller.isSyncOperationActive {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(controller.retryFailedItemPathsForTesting.isEmpty)
        #expect(controller.lastExecutionErrors.isEmpty)
        #expect(!controller.isErrorDrawerExpanded)
        #expect(
            controller.lastExecutionSummaryText
                == String(
                    format: GotooL10n.text("folderSync.status.cancelledSummaryFormat", defaultValue: "Sync cancelled (%d completed)"),
                    2
                )
        )
        #expect(left.listSnapshotsCalls == leftScansBefore + 1)
        #expect(right.listSnapshotsCalls == rightScansBefore + 1)
    }

    @Test("FolderSyncService maps non-FileOpError fallback snapshot listing errors via UserFacingErrorMapper")
    func fallbackSnapshotListingErrorsUseUserFacingErrorMapper() async {
        let now = Date()
        let rawError = URLError(.timedOut)
        let expectedMapped = UserFacingErrorMapper.map(rawError).inlineSummary

        let left = SnapshotCountingEndpoint(
            name: "Local",
            path: "local://src",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false,
            initialFiles: [:]
        )
        let failingCloud = SnapshotCountingEndpoint(
            name: "WorkDrive",
            path: "cloud://work",
            deletionBehavior: .cloudTrash,
            requiresSnapshotForReadOrDelete: true,
            listSnapshotsError: rawError
        )

        let items = [
            FolderSyncItem(
                id: "report.pdf",
                relativePath: "report.pdf",
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: 42,
                leftModified: nil,
                rightModified: now
            )
        ]

        let result = await FolderSyncService.execute(
            items: items,
            left: left,
            right: failingCloud
        )

        #expect(!result.cancelled)
        #expect(result.succeeded == 0)
        #expect(result.failed == 1)
        #expect(result.failedPaths == ["report.pdf"])
        #expect(result.errors == ["WorkDrive: \(expectedMapped)"])
        #expect(result.errors.first != "WorkDrive: \(rawError.localizedDescription)")
    }

    // MARK: - 7. FolderSyncWindow Accessibility (Labels, Toggle State, 24pt Targets, Focus Order, 200% Scaling)

    @MainActor
    @Test("FolderSyncWindowController associates VoiceOver labels on header switches, row checkboxes, compare buttons, and error drawer toggle state")
    func folderSyncAccessibilityLabelsAndErrorDrawerToggleState() throws {
        _ = NSApplication.shared
        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )

        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer {
            controller.cancelActiveOperation()
            controller.window?.close()
        }
        controller.cancelActiveOperation()

        // 1. Header switches are linked to their visible labels
        #expect((controller.hiddenSwitchForTesting.accessibilityTitleUIElement() as? NSObject) === controller.hiddenLabelForTesting)
        #expect(controller.hiddenSwitchForTesting.accessibilityLabel() == controller.hiddenLabelForTesting.stringValue)
        #expect((controller.deleteSwitchForTesting.accessibilityTitleUIElement() as? NSObject) === controller.deleteLabelForTesting)
        #expect(controller.deleteSwitchForTesting.accessibilityLabel() == controller.deleteLabelForTesting.stringValue)
        #expect((controller.compareContentSwitchForTesting.accessibilityTitleUIElement() as? NSObject) === controller.compareContentLabelForTesting)
        #expect(controller.compareContentSwitchForTesting.accessibilityLabel() == controller.compareContentLabelForTesting.stringValue)

        // 2. Row checkbox links to pathLabel and compare button includes item.relativePath
        let bothSidesItem = FolderSyncItem(
            id: "docs/spec.md",
            relativePath: "docs/spec.md",
            status: .sizeDiff,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 120,
            rightSize: 96,
            leftModified: now,
            rightModified: now
        )
        let singleSideItem = FolderSyncItem(
            id: "only-left.txt",
            relativePath: "only-left.txt",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 42,
            rightSize: nil,
            leftModified: now,
            rightModified: nil
        )
        controller.setItemsForTesting([bothSidesItem, singleSideItem])

        let bothRow = try #require(controller.inspectRowForTesting(at: 0))
        #expect((bothRow.toggle.accessibilityTitleUIElement() as? NSObject) === bothRow.pathLabel)
        #expect(bothRow.toggle.accessibilityLabel() == "docs/spec.md")
        let compareLabel = bothRow.compareButton.accessibilityLabel() ?? ""
        #expect(compareLabel.contains("docs/spec.md"))
        #expect(!bothRow.compareButton.isHidden)

        let singleRow = try #require(controller.inspectRowForTesting(at: 1))
        #expect((singleRow.toggle.accessibilityTitleUIElement() as? NSObject) === singleRow.pathLabel)
        #expect(singleRow.toggle.accessibilityLabel() == "only-left.txt")
        #expect(singleRow.compareButton.isHidden)

        // 3. Error drawer toggle exposes toggle subrole and expanded state
        let drawerBtn = controller.errorDrawerToggleButtonForTesting
        #expect(drawerBtn.isToggleable)
        #expect(drawerBtn.accessibilitySubrole() == .toggle)
        #expect(drawerBtn.isToggledOn == false)
        #expect((drawerBtn.accessibilityValue() as? Int) == 0)

        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 0,
                failed: 1,
                cancelled: false,
                errors: ["docs/spec.md: permission denied"],
                transactionID: nil,
                failedPaths: ["docs/spec.md"]
            ),
            executedItems: [bothSidesItem]
        )
        #expect(controller.isErrorDrawerExpanded)
        #expect(drawerBtn.isToggledOn)
        #expect((drawerBtn.accessibilityValue() as? Int) == 1)

        controller.toggleErrorDrawerForTesting()
        #expect(!controller.isErrorDrawerExpanded)
        #expect(!drawerBtn.isToggledOn)
        #expect((drawerBtn.accessibilityValue() as? Int) == 0)

        controller.toggleErrorDrawerForTesting()
        #expect(controller.isErrorDrawerExpanded)
        #expect(drawerBtn.isToggledOn)
        #expect((drawerBtn.accessibilityValue() as? Int) == 1)
    }

    @MainActor
    @Test("FolderSyncRowCell enforces minimum 24pt pointer targets without overlapping path or metadata labels")
    func folderSyncRowCellMinimumPointerTargetsAndNoOverlap() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }
        AppState.shared.applyTextScale(1.0)

        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer {
            controller.cancelActiveOperation()
            controller.window?.close()
        }
        controller.cancelActiveOperation()

        let bothSidesItem = FolderSyncItem(
            id: "src/FolderSyncWindow.swift",
            relativePath: "src/FolderSyncWindow.swift",
            status: .contentDiff,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 2048,
            rightSize: 2048,
            leftModified: now,
            rightModified: now
        )
        let singleSideItem = FolderSyncItem(
            id: "README.md",
            relativePath: "README.md",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 512,
            rightSize: nil,
            leftModified: now,
            rightModified: nil
        )
        controller.setItemsForTesting([bothSidesItem, singleSideItem])

        let row = try #require(controller.inspectRowForTesting(at: 0, width: 820))
        #expect(row.toggle.frame.width >= DesignTokens.minPointerTarget)
        #expect(row.toggle.frame.height >= DesignTokens.minPointerTarget)
        #expect(row.toggle.frame.minX == 12)
        #expect(row.pathLabel.frame.minX >= row.toggle.frame.maxX + 8)
        #expect(row.metaLabel.frame.minX >= row.toggle.frame.maxX + 8)
        #expect(!row.toggle.frame.intersects(row.pathLabel.frame))
        #expect(!row.toggle.frame.intersects(row.metaLabel.frame))
        #expect(row.compareButton.frame.width >= DesignTokens.minPointerTarget)
        #expect(row.compareButton.frame.height >= DesignTokens.minPointerTarget)

        let singleRow = try #require(controller.inspectRowForTesting(at: 1, width: 820))
        #expect(singleRow.compareButton.isHidden)
        #expect(singleRow.compareButton.frame == .zero)
        #expect(singleRow.toggle.frame.width >= DesignTokens.minPointerTarget)
        #expect(singleRow.toggle.frame.height >= DesignTokens.minPointerTarget)
    }

    @MainActor
    @Test("FolderSyncWindowController Tab order matches visual flow in headerCard and errorDrawerCard and skips disabled or hidden controls")
    func folderSyncKeyViewLoopOrderAndDisabledHiddenFiltering() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer {
            controller.cancelActiveOperation()
            controller.window?.close()
        }
        controller.cancelActiveOperation()

        // 1. Default one-way mode with collapsed/empty error drawer
        let initialLoop = controller.rebuildKeyViewLoop()
        let deleteIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.deleteSwitchForTesting }))
        let rescanIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.rescanButtonForTesting }))
        let compareIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.compareContentSwitchForTesting }))
        let excludeIdx = try #require(initialLoop.firstIndex(where: { $0 === controller.excludeFieldForTesting.textField }))
        #expect(deleteIdx < rescanIdx)
        #expect(rescanIdx < compareIdx)
        #expect(compareIdx < excludeIdx)

        let containsDrawerToggle = initialLoop.contains(where: { $0 === controller.errorDrawerToggleButtonForTesting })
        let containsRetry = initialLoop.contains(where: { $0 === controller.retryFailedButtonForTesting })
        let containsCopy = initialLoop.contains(where: { $0 === controller.copyErrorLogButtonForTesting })
        #expect(!containsDrawerToggle)
        #expect(!containsRetry)
        #expect(!containsCopy)

        // 2. Open error drawer places retryFailedBtn before copyErrorLogBtn
        let failedItem = FolderSyncItem(
            id: "failed.txt",
            relativePath: "failed.txt",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 10,
            rightSize: nil,
            leftModified: now,
            rightModified: nil
        )
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 0,
                failed: 1,
                cancelled: false,
                errors: ["failed.txt: write error"],
                transactionID: nil,
                failedPaths: ["failed.txt"]
            ),
            executedItems: [failedItem]
        )
        let openLoop = controller.rebuildKeyViewLoop()
        let retryIdx = try #require(openLoop.firstIndex(where: { $0 === controller.retryFailedButtonForTesting }))
        let copyIdx = try #require(openLoop.firstIndex(where: { $0 === controller.copyErrorLogButtonForTesting }))
        #expect(retryIdx < copyIdx)

        // 3. Switching to .twoWay disables deleteSwitch and skips it while preserving its label
        controller.selectModeForTesting(.twoWay)
        controller.cancelActiveOperation()
        #expect(!controller.deleteSwitchForTesting.isEnabled)
        #expect(controller.deleteSwitchForTesting.accessibilityLabel() == controller.deleteLabelForTesting.stringValue)
        let twoWayLoop = controller.rebuildKeyViewLoop()
        let containsDeleteInTwoWay = twoWayLoop.contains(where: { $0 === controller.deleteSwitchForTesting })
        #expect(!containsDeleteInTwoWay)
    }

    @MainActor
    @Test("FolderSyncWindowController and FolderSyncRowCell scale fonts, buttons, operationBar, error drawer, and rows at 200% text scale")
    func folderSync200PercentTextScaling() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let now = Date()
        let left = SnapshotCountingEndpoint(
            name: "Left",
            path: "local://left",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let right = SnapshotCountingEndpoint(
            name: "Right",
            path: "local://right",
            deletionBehavior: .localTrash,
            requiresSnapshotForReadOrDelete: false
        )
        let controller = FolderSyncWindowController(leftEndpoint: left, rightEndpoint: right)
        defer {
            controller.cancelActiveOperation()
            controller.window?.close()
        }
        controller.cancelActiveOperation()

        let item = FolderSyncItem(
            id: "assets/logo.png",
            relativePath: "assets/logo.png",
            status: .sizeDiff,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 1024,
            rightSize: 512,
            leftModified: now,
            rightModified: now
        )
        controller.setItemsForTesting([item])
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(
                succeeded: 0,
                failed: 1,
                cancelled: false,
                errors: ["assets/logo.png: disk full"],
                transactionID: nil,
                failedPaths: ["assets/logo.png"]
            ),
            executedItems: [item]
        )

        let content = try #require(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()

        let row100 = try #require(controller.inspectRowForTesting(at: 0, width: 820))
        #expect(row100.conformsToTextScaleResponsive)
        let pathFont100 = try #require(row100.pathLabel.font?.pointSize)
        let metaFont100 = try #require(row100.metaLabel.font?.pointSize)
        let compareSide100 = row100.compareButton.frame.height
        let rescanH100 = controller.rescanButtonForTesting.frame.height
        let selectAllH100 = controller.selectAllButtonForTesting.frame.height
        let deselectAllH100 = controller.deselectAllButtonForTesting.frame.height
        let closeH100 = controller.closeButtonForTesting.frame.height
        let executeH100 = controller.executeButtonForTesting.frame.height
        let drawerToggleH100 = controller.errorDrawerToggleButtonForTesting.frame.height
        let retryH100 = controller.retryFailedButtonForTesting.frame.height
        let copyH100 = controller.copyErrorLogButtonForTesting.frame.height
        let opBarH100 = controller.operationBarForTesting.frame.height
        let drawerH100 = controller.errorDrawerHeightForTesting
        let rowH100 = controller.tableViewForTesting.rowHeight

        // Switch to 200% text scale
        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()
        content.layoutSubtreeIfNeeded()

        let row200 = try #require(controller.inspectRowForTesting(at: 0, width: 820))
        let pathFont200 = try #require(row200.pathLabel.font?.pointSize)
        let metaFont200 = try #require(row200.metaLabel.font?.pointSize)
        #expect(pathFont200 > pathFont100)
        #expect(metaFont200 > metaFont100)
        #expect(row200.compareButton.frame.height > compareSide100)
        #expect(row200.compareButton.frame.height >= DesignTokens.scaledDimension(26))
        #expect(controller.tableViewForTesting.rowHeight == DesignTokens.scaledRowHeight(46))
        #expect(controller.tableViewForTesting.rowHeight > rowH100)
        #expect(controller.rescanButtonForTesting.frame.height > rescanH100)
        #expect(controller.selectAllButtonForTesting.frame.height > selectAllH100)
        #expect(controller.deselectAllButtonForTesting.frame.height > deselectAllH100)
        #expect(controller.closeButtonForTesting.frame.height > closeH100)
        #expect(controller.executeButtonForTesting.frame.height > executeH100)
        #expect(controller.errorDrawerToggleButtonForTesting.frame.height > drawerToggleH100)
        #expect(controller.retryFailedButtonForTesting.frame.height > retryH100)
        #expect(controller.copyErrorLogButtonForTesting.frame.height > copyH100)
        #expect(controller.operationBarForTesting.frame.height > opBarH100)
        #expect(controller.errorDrawerHeightForTesting == DesignTokens.scaledDimension(124))
        #expect(controller.errorDrawerHeightForTesting > drawerH100)
    }

    @Test("SFTPSyncEndpoint batches candidate checksums into ceil(M / checksumBatchSize) SSH calls and falls back to readToLocalTempFile when absent")
    func sftpSyncEndpointBatchesCandidateChecksumsAndFallsBackWhenAbsent() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sftp-sync-checksum-batch-\(UUID().uuidString)", isDirectory: true)
        let localRoot = tempDir.appendingPathComponent("local", isDirectory: true)
        let remoteRoot = tempDir.appendingPathComponent("remote", isDirectory: true)
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        // Create 10 same-size, same-mtime files:
        // - 00..04 identical content
        // - 05..08 different content (resolved via batched remote SHA-256)
        // - 09 different content (mock SSH omits digest so FolderSyncService must fall back to readToLocalTempFile)
        for i in 0..<10 {
            let name = String(format: "file-%02d.txt", i)
            let localPayload = String(format: "SAME-LEN-LOCAL-%02d", i)
            let remotePayload = i < 5 ? localPayload : String(format: "SAME-LEN-REMOT-%02d", i)
            let localURL = localRoot.appendingPathComponent(name)
            let remoteURL = remoteRoot.appendingPathComponent(name)
            try Data(localPayload.utf8).write(to: localURL)
            try Data(remotePayload.utf8).write(to: remoteURL)
            try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: localURL.path)
            try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: remoteURL.path)
        }

        let sshLog = tempDir.appendingPathComponent("ssh-calls.log")
        let fakeSFTP = tempDir.appendingPathComponent("fake-sftp.sh")
        let fakeSSH = tempDir.appendingPathComponent("fake-ssh.sh")
        let fakeBinDir = tempDir.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBinDir, withIntermediateDirectories: true)

        func writeExecutable(_ content: String, at url: URL) throws {
            try content.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }

        // Mock SFTP supporting ls -la / -ls -la on remoteRoot
        let sftpScript = """
            #!/bin/sh
            REMOTE_ROOT="\(remoteRoot.path)"
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                printf 'sftp> %s\\n' "$line"
                case "$line" in
                    ls\\ -la\\ *|-ls\\ -la\\ *)
                        ls -la "$REMOTE_ROOT" | tail -n +2
                        ;;
                    bye)
                        break
                        ;;
                esac
            done
            """
        try writeExecutable(sftpScript, at: fakeSFTP)

        // Wrapper for sha256sum that suppresses digest for file-09.txt to force readToLocalTempFile fallback
        let shaWrapper = """
            #!/bin/sh
            target="$2"
            case "$target" in
                *file-09.txt)
                    exit 1
                    ;;
            esac
            if [ -x /usr/bin/shasum ]; then
                /usr/bin/shasum -a 256 -- "$target"
            else
                /usr/bin/sha256sum -- "$target"
            fi
            """
        try writeExecutable(shaWrapper, at: fakeBinDir.appendingPathComponent("sha256sum"))

        let sshScript = """
            #!/bin/sh
            echo "SSH_CALL" >> "\(sshLog.path)"
            cmd=""
            for arg in "$@"; do
                cmd="$arg"
            done
            PATH="\(fakeBinDir.path):$PATH" /bin/sh -c "$cmd"
            """
        try writeExecutable(sshScript, at: fakeSSH)

        let fallbackDownloads = OSAllocatedUnfairLock(initialState: [String]())
        let config = ServerConnectionConfig(
            name: "Sync SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: remoteRoot.path
        )
        let batchOptions = SFTPSyncBatchOptions(
            executableURL: fakeSFTP,
            sshExecutableURL: fakeSSH,
            checksumBatchSize: 4,
            singleDownloadHandler: { _, remotePath, localDest, _, _, _ in
                let name = URL(fileURLWithPath: remotePath).lastPathComponent
                fallbackDownloads.withLock { $0.append(name) }
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: remotePath))
                    try data.write(to: localDest)
                    return .success(())
                } catch {
                    return .failure(FileOpError.from(error))
                }
            }
        )

        let leftEndpoint = LocalSyncEndpoint(rootURL: localRoot)
        let rightEndpoint = SFTPSyncEndpoint(
            config: config,
            basePath: remoteRoot.path,
            password: nil,
            batchOptions: batchOptions
        )
        let options = FolderSyncOptions(
            mode: .updateRight,
            compareContentByHash: true,
            useGlobalSkipRules: false
        )

        // Align local modification dates to the exact timestamps parsed from SFTP ls -la output
        // so all 10 same-size files enter the compareContentByHash candidate list regardless of runner timezone.
        let initialRemoteSnapshots = try await rightEndpoint.listSnapshots(options: options, isCancelled: { false })
        #expect(initialRemoteSnapshots.count == 10)
        for (name, snap) in initialRemoteSnapshots {
            let localURL = localRoot.appendingPathComponent(name)
            try FileManager.default.setAttributes([.modificationDate: snap.modified], ofItemAtPath: localURL.path)
        }

        let plan = try await FolderSyncService.scanPlan(left: leftEndpoint, right: rightEndpoint, options: options)

        // 10 candidates with checksumBatchSize = 4 => ceil(10 / 4) = 3 SSH calls
        let sshCallText = try String(contentsOf: sshLog, encoding: .utf8)
        let sshCallCount = sshCallText.split(separator: "\n", omittingEmptySubsequences: true).count
        #expect(sshCallCount == 3)

        // Only file-09.txt (missing remote digest) should fall back to readToLocalTempFile
        let downloadedNames = fallbackDownloads.withLock { $0 }
        #expect(downloadedNames == ["file-09.txt"])

        // Exactly files 05..09 have differing content and should appear in the sync plan
        let diffPaths = plan.items.map(\.relativePath).sorted()
        #expect(diffPaths == ["file-05.txt", "file-06.txt", "file-07.txt", "file-08.txt", "file-09.txt"])
        #expect(plan.items.allSatisfy { $0.status == .contentDiff && $0.action == .copyToRight })
    }
}
