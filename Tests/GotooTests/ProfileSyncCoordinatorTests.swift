import Foundation
import Testing

@testable import GotooCore

@Suite("Cross-Mac Profile Sync Coordinator", .serialized)
struct ProfileSyncCoordinatorTests {

    private final class MockMacStore: @unchecked Sendable {
        var snapshot: ProfileSyncSnapshot
        var enabled: Bool
        var folderPath: String

        init(snapshot: ProfileSyncSnapshot = ProfileSyncSnapshot(), enabled: Bool = true, folderPath: String = "") {
            self.snapshot = snapshot
            self.enabled = enabled
            self.folderPath = folderPath
        }
    }

    // MARK: - 1. Deterministic Merge of Concurrent Edits

    @Test("Concurrent edits to different items on two Macs merge cleanly without dropping either change")
    func concurrentEditsMergeWithoutDataLoss() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(60)
        let t2 = t0.addingTimeInterval(120)

        let sharedWorkspaceID = UUID()
        let collectionID = UUID()
        let bookmarkID = UUID()
        let serverID = UUID()
        let presetID = UUID()

        let baseWorkspace = SavedWorkspace(
            id: sharedWorkspaceID,
            name: "Work",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: ["/tmp/work"])],
            updatedAt: t0
        )

        // Mac A adds a server, bookmark, and sync preset while keeping the original workspace
        let macASnapshot = ProfileSyncSnapshot(
            bookmarks: [
                SavedBookmark(
                    id: bookmarkID,
                    title: "Docs",
                    path: "/tmp/docs",
                    updatedAt: t1
                )
            ],
            bookmarkCollections: [],
            workspaces: [baseWorkspace],
            savedServers: [
                ServerConnectionConfig(
                    id: serverID,
                    name: "Build Box",
                    kind: .sftp,
                    host: "build.example.com",
                    username: "dev",
                    updatedAt: t1
                )
            ],
            syncPresets: [
                SyncPreset(
                    id: presetID,
                    name: "Deploy Assets",
                    leftEndpoint: .local(path: "/tmp/assets"),
                    rightEndpoint: .sftp(serverID: serverID, basePath: "/srv/assets"),
                    updatedAt: t1
                )
            ]
        )

        // Mac B renames the workspace and adds a bookmark collection while offline
        var renamedWorkspace = baseWorkspace
        renamedWorkspace.name = "Studio Work"
        renamedWorkspace.updatedAt = t2
        let macBCollection = BookmarkCollection(
            id: collectionID,
            name: "Projects",
            createdAt: t1,
            updatedAt: t2
        )
        let macBSnapshot = ProfileSyncSnapshot(
            bookmarks: [],
            bookmarkCollections: [macBCollection],
            workspaces: [renamedWorkspace],
            savedServers: [],
            syncPresets: []
        )

        let macAState = ProfileSyncLocalState(deviceID: "mac-a")
        let macBState = ProfileSyncLocalState(deviceID: "mac-b")

        let macAPush = ProfileSyncMergeEngine.merge(
            local: macASnapshot,
            localState: macAState,
            remote: nil,
            now: t2
        )
        let macBMerge = ProfileSyncMergeEngine.merge(
            local: macBSnapshot,
            localState: macBState,
            remote: macAPush.mergedBundle,
            now: t2
        )

        #expect(!macBMerge.hadUnresolvedConflict)
        #expect(macBMerge.mergedSnapshot.bookmarks.map(\.id) == [bookmarkID])
        #expect(macBMerge.mergedSnapshot.bookmarkCollections.map(\.id) == [collectionID])
        #expect(macBMerge.mergedSnapshot.workspaces.count == 1)
        #expect(macBMerge.mergedSnapshot.workspaces.first?.name == "Studio Work")
        #expect(macBMerge.mergedSnapshot.savedServers.map(\.id) == [serverID])
        #expect(macBMerge.mergedSnapshot.syncPresets.map(\.id) == [presetID])

        // Mac A pulling Mac B's merged bundle converges to the exact same state
        let macAPull = ProfileSyncMergeEngine.merge(
            local: macASnapshot,
            localState: macAPush.updatedLocalState,
            remote: macBMerge.mergedBundle,
            now: t2
        )
        #expect(macAPull.mergedSnapshot.workspaces.first?.name == "Studio Work")
        #expect(macAPull.mergedSnapshot.bookmarkCollections.map(\.id) == [collectionID])
        #expect(macAPull.mergedSnapshot.bookmarks.map(\.id) == [bookmarkID])
        #expect(macAPull.mergedSnapshot.savedServers.map(\.id) == [serverID])
        #expect(macAPull.mergedSnapshot.syncPresets.map(\.id) == [presetID])
    }

    // MARK: - 2. Deletion Tombstones

    @Test("Deletion tombstone removes item on peer Mac and newer re-creation supersedes older tombstone")
    func tombstonePropagationAndRecreation() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let tDelete = t0.addingTimeInterval(60)
        let tRecreate = t0.addingTimeInterval(180)

        let bookmarkID = UUID()
        let bookmark = SavedBookmark(id: bookmarkID, title: "Temp", path: "/tmp/temp", updatedAt: t0)

        // Mac A deleted the bookmark at tDelete
        let macAState = ProfileSyncLocalState(
            deviceID: "mac-a",
            bookmarkTombstones: [bookmarkID: tDelete]
        )
        let macABundle = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(),
            localState: macAState,
            remote: nil,
            now: tDelete
        ).mergedBundle

        // Mac B still has the bookmark from t0 -> tombstone from tDelete removes it
        let macBMerge = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(bookmarks: [bookmark]),
            localState: ProfileSyncLocalState(deviceID: "mac-b"),
            remote: macABundle,
            now: tDelete
        )
        #expect(macBMerge.mergedSnapshot.bookmarks.isEmpty)
        #expect(macBMerge.updatedLocalState.bookmarkTombstones[bookmarkID] == tDelete)

        // If Mac B re-creates the item at tRecreate > tDelete, live item wins
        let recreated = SavedBookmark(id: bookmarkID, title: "Restored", path: "/tmp/temp", updatedAt: tRecreate)
        let recreatedMerge = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(bookmarks: [recreated]),
            localState: ProfileSyncLocalState(deviceID: "mac-b"),
            remote: macABundle,
            now: tRecreate
        )
        #expect(recreatedMerge.mergedSnapshot.bookmarks.count == 1)
        #expect(recreatedMerge.mergedSnapshot.bookmarks.first?.title == "Restored")
        #expect(recreatedMerge.updatedLocalState.bookmarkTombstones[bookmarkID] == nil)
    }

    // MARK: - 3. Sanitization & Secret Isolation

    @Test("Export and import strip SSH identity paths, reset allowInsecureTLS, strip run outcomes, and sanitize unsafe bookmark URLs")
    func sanitizationStripsSecretsAndUnsafeFields() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let serverID = UUID()
        let presetID = UUID()

        let unsafeServer = ServerConnectionConfig(
            id: serverID,
            name: "Prod SFTP",
            kind: .sftp,
            host: "prod.example.com",
            username: "deploy",
            useTLS: true,
            allowInsecureTLS: true,
            sshIdentityFile: "/Users/example/.ssh/id_ed25519",
            updatedAt: now
        )
        let unsafeWebBookmark = SavedBookmark(
            title: "Bad Link",
            path: "javascript:alert(1)",
            kind: .webLink,
            webURL: "javascript:alert(1)",
            updatedAt: now
        )
        let presetWithOutcome = SyncPreset(
            id: presetID,
            name: "Nightly",
            leftEndpoint: .local(path: "/tmp/src"),
            rightEndpoint: .sftp(serverID: serverID, basePath: "/remote"),
            lastRunOutcome: SyncletRunOutcome(status: .succeeded, timestamp: now, succeededCount: 3, failedCount: 0, summary: "OK"),
            updatedAt: now
        )

        let exportOutput = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(
                bookmarks: [unsafeWebBookmark],
                savedServers: [unsafeServer],
                syncPresets: [presetWithOutcome]
            ),
            localState: ProfileSyncLocalState(deviceID: "mac-a"),
            remote: nil,
            now: now
        )

        // Exported bundle JSON must never contain SSH key paths, allowInsecureTLS=true, or run outcomes
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(exportOutput.mergedBundle)
        let jsonText = try #require(String(data: jsonData, encoding: .utf8))
        #expect(!jsonText.contains("id_ed25519"))
        #expect(!jsonText.contains("javascript:alert"))
        #expect(exportOutput.mergedBundle.savedServers.first?.item?.allowInsecureTLS == false)
        #expect(exportOutput.mergedBundle.savedServers.first?.item?.sshIdentityFile == nil)
        #expect(exportOutput.mergedBundle.syncPresets.first?.item?.lastRunOutcome == nil)

        // Local application preserves existing local sshIdentityFile and lastRunOutcome while keeping allowInsecureTLS = false
        #expect(exportOutput.mergedSnapshot.savedServers.first?.allowInsecureTLS == false)
        #expect(exportOutput.mergedSnapshot.savedServers.first?.sshIdentityFile == "/Users/example/.ssh/id_ed25519")
        #expect(exportOutput.mergedSnapshot.syncPresets.first?.lastRunOutcome?.status == .succeeded)

        // Importing onto a fresh Mac B leaves sshIdentityFile nil and allowInsecureTLS false
        let macBImport = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(),
            localState: ProfileSyncLocalState(deviceID: "mac-b"),
            remote: exportOutput.mergedBundle,
            now: now
        )
        #expect(macBImport.mergedSnapshot.savedServers.first?.allowInsecureTLS == false)
        #expect(macBImport.mergedSnapshot.savedServers.first?.sshIdentityFile == nil)
        #expect(macBImport.mergedSnapshot.syncPresets.first?.lastRunOutcome == nil)
        #expect(macBImport.mergedSnapshot.bookmarks.first?.webURL == nil)

        // SettingsStore.sanitizeImportedSettings also clears profileSyncEnabled and profileSyncFolderPath
        var importedSettings = UserSettings()
        importedSettings.profileSyncEnabled = true
        importedSettings.profileSyncFolderPath = "/tmp/untrusted-sync"
        let sanitizedSettings = SettingsStore.sanitizeImportedSettings(importedSettings)
        #expect(sanitizedSettings.profileSyncEnabled == false)
        #expect(sanitizedSettings.profileSyncFolderPath.isEmpty)
    }

    // MARK: - 4. Equal-Timestamp Conflict Backup & Corrupted Bundle Recovery

    @MainActor
    @Test("Corrupted sync bundle creates timestamped backup and recovers cleanly with local data")
    func corruptedBundleRecoveryCreatesBackup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let syncFolder = tempDir.appendingPathComponent("SyncFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        let bundleURL = ProfileSyncCoordinator.bundleURL(in: syncFolder)
        try Data("{ invalid json !!!".utf8).write(to: bundleURL, options: .atomic)

        let localBookmark = SavedBookmark(title: "Important", path: "/tmp/important", updatedAt: Date())
        let store = MockMacStore(
            snapshot: ProfileSyncSnapshot(bookmarks: [localBookmark]),
            enabled: true,
            folderPath: syncFolder.path
        )
        let coordinator = ProfileSyncCoordinator(
            stateFileURL: tempDir.appendingPathComponent("state.json"),
            debounceDuration: .milliseconds(20),
            syncEnabledProvider: { store.enabled },
            configuredFolderPathProvider: { store.folderPath },
            snapshotProvider: { store.snapshot },
            applyMergedHandler: { store.snapshot = $0 }
        )

        let result = await coordinator.syncNow(now: Date(timeIntervalSince1970: 1_700_000_500))
        #expect(result.succeeded)
        #expect(result.didRecoverFromCorruption)
        let backupURL = try #require(result.corruptionBackupURL)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(backupURL.lastPathComponent.hasSuffix(".bak"))

        // Rewritten bundle is now valid JSON containing the local bookmark
        let rewrittenData = try Data(contentsOf: bundleURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ProfileSyncBundle.self, from: rewrittenData)
        #expect(decoded.schemaVersion == ProfileSyncBundle.currentSchemaVersion)
        #expect(decoded.bookmarks.compactMap(\.item).map(\.id) == [localBookmark.id])
    }

    @MainActor
    @Test("Equal-timestamp live conflict resolves deterministically and writes timestamped conflict backup")
    func equalTimestampConflictCreatesConflictBackup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-conflict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let syncFolder = tempDir.appendingPathComponent("SyncFolder", isDirectory: true)
        let sameTimestamp = Date(timeIntervalSince1970: 1_700_001_000)
        let sharedID = UUID()

        let remoteBundle = ProfileSyncBundle(
            schemaVersion: ProfileSyncBundle.currentSchemaVersion,
            updatedAt: sameTimestamp,
            deviceID: "mac-remote",
            bookmarks: [
                .live(
                    SavedBookmark(id: sharedID, title: "Alpha Remote", path: "/tmp/alpha", updatedAt: sameTimestamp),
                    updatedAt: sameTimestamp,
                    deviceID: "mac-remote"
                )
            ]
        )
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(remoteBundle).write(to: ProfileSyncCoordinator.bundleURL(in: syncFolder), options: .atomic)

        let localBookmark = SavedBookmark(id: sharedID, title: "Beta Local", path: "/tmp/beta", updatedAt: sameTimestamp)
        let store = MockMacStore(
            snapshot: ProfileSyncSnapshot(bookmarks: [localBookmark]),
            enabled: true,
            folderPath: syncFolder.path
        )
        let coordinator = ProfileSyncCoordinator(
            stateFileURL: tempDir.appendingPathComponent("state.json"),
            debounceDuration: .milliseconds(20),
            syncEnabledProvider: { store.enabled },
            configuredFolderPathProvider: { store.folderPath },
            snapshotProvider: { store.snapshot },
            applyMergedHandler: { store.snapshot = $0 }
        )

        let result = await coordinator.syncNow(now: sameTimestamp)
        #expect(result.succeeded)
        #expect(result.hadConflictBackup)
        let conflictURL = try #require(result.conflictBackupURL)
        #expect(FileManager.default.fileExists(atPath: conflictURL.path))
        #expect(conflictURL.lastPathComponent.hasSuffix(".conflict.bak"))
    }

    // MARK: - 5. End-to-End Two-Mac Coordinated Folder Sync

    @MainActor
    @Test("Two ProfileSyncCoordinator instances sync bookmarks, workspaces, servers, and presets through a shared local folder")
    func twoMacCoordinatedFolderRoundTrip() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sharedFolder = tempDir.appendingPathComponent("Gotoo Sync", isDirectory: true)
        let t1 = Date(timeIntervalSince1970: 1_700_002_000)
        let t2 = t1.addingTimeInterval(30)

        let bookmarkID = UUID()
        let workspaceID = UUID()
        let serverID = UUID()
        let presetID = UUID()

        let macAStore = MockMacStore(
            snapshot: ProfileSyncSnapshot(
                bookmarks: [SavedBookmark(id: bookmarkID, title: "Code", path: "/tmp/code", updatedAt: t1)],
                workspaces: [SavedWorkspace(id: workspaceID, name: "Dev", tabs: [SavedWorkspaceTab(layout: .single, panePaths: ["/tmp/code"])], updatedAt: t1)],
                savedServers: [ServerConnectionConfig(id: serverID, name: "NAS", kind: .webdav, host: "nas.local", updatedAt: t1)],
                syncPresets: [
                    SyncPreset(
                        id: presetID,
                        name: "Backup",
                        leftEndpoint: .local(path: "/tmp/code"),
                        rightEndpoint: .webdav(serverID: serverID, basePath: "/backup"),
                        updatedAt: t1
                    )
                ]
            ),
            enabled: true,
            folderPath: sharedFolder.path
        )
        let macBStore = MockMacStore(snapshot: ProfileSyncSnapshot(), enabled: true, folderPath: sharedFolder.path)

        let macACoordinator = ProfileSyncCoordinator(
            stateFileURL: tempDir.appendingPathComponent("mac-a-state.json"),
            debounceDuration: .milliseconds(20),
            syncEnabledProvider: { macAStore.enabled },
            configuredFolderPathProvider: { macAStore.folderPath },
            snapshotProvider: { macAStore.snapshot },
            applyMergedHandler: { macAStore.snapshot = $0 }
        )
        let macBCoordinator = ProfileSyncCoordinator(
            stateFileURL: tempDir.appendingPathComponent("mac-b-state.json"),
            debounceDuration: .milliseconds(20),
            syncEnabledProvider: { macBStore.enabled },
            configuredFolderPathProvider: { macBStore.folderPath },
            snapshotProvider: { macBStore.snapshot },
            applyMergedHandler: { macBStore.snapshot = $0 }
        )

        let pushResult = await macACoordinator.syncNow(now: t1)
        #expect(pushResult.succeeded)
        #expect(pushResult.didWriteBundle)

        let pullResult = await macBCoordinator.syncNow(now: t1)
        #expect(pullResult.succeeded)
        #expect(pullResult.didUpdateLocal)
        #expect(macBStore.snapshot.bookmarks.map(\.id) == [bookmarkID])
        #expect(macBStore.snapshot.workspaces.map(\.id) == [workspaceID])
        #expect(macBStore.snapshot.savedServers.map(\.id) == [serverID])
        #expect(macBStore.snapshot.syncPresets.map(\.id) == [presetID])

        // Mac B deletes the bookmark and syncs -> Mac A receives the deletion
        macBStore.snapshot.bookmarks.removeAll { $0.id == bookmarkID }
        macBCoordinator.recordBookmarkDeletion(id: bookmarkID, at: t2)
        let deletePush = await macBCoordinator.syncNow(now: t2)
        #expect(deletePush.succeeded)

        let deletePull = await macACoordinator.syncNow(now: t2)
        #expect(deletePull.succeeded)
        #expect(deletePull.didUpdateLocal)
        #expect(macAStore.snapshot.bookmarks.isEmpty)
    }

    // MARK: - 6. Preferences Catalog Indexing

    @Test("PreferenceSearchIndex indexes Cross-Mac Folder Sync under Locations")
    func preferencesCatalogIndexesProfileSync() {
        let icloudMatches = PreferenceSearchIndex.search("iCloud")
        #expect(icloudMatches.contains(where: { $0.pageID == .locations && $0.keywords.contains("icloud") }))

        let syncthingMatches = PreferenceSearchIndex.search("syncthing")
        #expect(syncthingMatches.contains(where: { $0.pageID == .locations }))
    }
}
