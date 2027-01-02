import Foundation
import os
import Testing

@testable import GotooCore

private final class ProfileSyncTestGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }

    @discardableResult
    func wait(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !isOpen {
            if !condition.wait(until: deadline) {
                return isOpen
            }
        }
        return true
    }

    func waitAsync(timeout: TimeInterval = 3.0) async -> Bool {
        await BlockingIOExecutor.run(qos: .userInitiated) {
            self.wait(timeout: timeout)
        }
    }
}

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

    // MARK: - 7. Async Hydration, BlockingIOExecutor Offload & Serialized Persistence

    @MainActor
    @Test("Init returns without MainActor disk read and merges early tombstone edits with persisted state")
    func earlyTombstoneEditsMergeWithPersistedStateAndRefreshStatus() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-hydrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let syncFolder = tempDir.appendingPathComponent("SyncFolder", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("profile-sync-state.json")

        let persistedLastSynced = Date(timeIntervalSince1970: 1_700_003_000)
        let tOld = Date(timeIntervalSince1970: 1_700_002_500)
        let tNew = Date(timeIntervalSince1970: 1_700_003_500)
        let persistedKeptID = UUID()
        let persistedClearedID = UUID()
        let newBookmarkID = UUID()
        let newPresetID = UUID()

        let persistedState = ProfileSyncLocalState(
            deviceID: "persisted-mac-device",
            lastSyncedAt: persistedLastSynced,
            bookmarkTombstones: [
                persistedKeptID: tOld,
                persistedClearedID: tOld,
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(persistedState).write(to: stateURL, options: .atomic)

        let loaderEntered = ProfileSyncTestGate()
        let allowHydration = ProfileSyncTestGate()
        let loaderRanOnMainThread = OSAllocatedUnfairLock(initialState: true)

        let store = MockMacStore(snapshot: ProfileSyncSnapshot(), enabled: true, folderPath: syncFolder.path)
        let coordinator = ProfileSyncCoordinator.makeForTesting(
            stateFileURL: stateURL,
            debounceDuration: .seconds(30),
            syncEnabledProvider: { store.enabled },
            configuredFolderPathProvider: { store.folderPath },
            snapshotProvider: { store.snapshot },
            applyMergedHandler: { store.snapshot = $0 },
            localStateLoader: { url in
                loaderRanOnMainThread.withLock { $0 = Thread.isMainThread }
                loaderEntered.open()
                _ = allowHydration.wait(timeout: 5.0)
                guard let data = try? Data(contentsOf: url) else { return nil }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return try? decoder.decode(ProfileSyncLocalState.self, from: data)
            }
        )

        // Init returned immediately on MainActor while hydration is still blocked on BlockingIOExecutor.
        #expect(coordinator.deviceID != "persisted-mac-device")
        #expect(coordinator.lastSyncedAt == nil)

        // Start observing without running sync yet, then apply early tombstone mutations before hydration finishes.
        coordinator.start(folderURL: syncFolder)
        coordinator.scheduleSync(debounced: true)
        #expect(coordinator.status == .idle)

        coordinator.recordBookmarkDeletion(id: newBookmarkID, at: tNew)
        coordinator.clearBookmarkTombstone(id: persistedClearedID)
        coordinator.recordSyncPresetDeletion(id: newPresetID, at: tNew)

        #expect(await loaderEntered.waitAsync(timeout: 3.0))
        allowHydration.open()
        await coordinator.waitForPendingStateWork()

        #expect(loaderRanOnMainThread.withLock { $0 } == false)
        #expect(coordinator.deviceID == "persisted-mac-device")
        #expect(coordinator.lastSyncedAt == persistedLastSynced)
        #expect(coordinator.status == .synced(persistedLastSynced))

        let mergedState = coordinator.localStateForTesting
        #expect(mergedState.bookmarkTombstones[persistedKeptID] == tOld)
        #expect(mergedState.bookmarkTombstones[persistedClearedID] == nil)
        #expect(mergedState.bookmarkTombstones[newBookmarkID] == tNew)
        #expect(mergedState.syncPresetTombstones[newPresetID] == tNew)

        coordinator.stop()

        let diskData = try Data(contentsOf: stateURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persistedOnDisk = try decoder.decode(ProfileSyncLocalState.self, from: diskData)
        #expect(persistedOnDisk == mergedState)
    }

    @Test("Slow coordinated sync I/O on BlockingIOExecutor does not starve Swift cooperative tasks")
    func slowSyncIODoesNotStarveCooperativePool() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-pool-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let workerCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)
        let ranOnMainThread = OSAllocatedUnfairLock(initialState: false)
        let timedOutWaiters = OSAllocatedUnfairLock(initialState: 0)
        let releaseGate = ProfileSyncTestGate()
        let syncTime = Date(timeIntervalSince1970: 1_700_004_000)

        let coordinators: [ProfileSyncCoordinator] = await MainActor.run {
            (0..<workerCount).map { idx in
                let folder = tempDir.appendingPathComponent("sync-\(idx)", isDirectory: true)
                let stateURL = tempDir.appendingPathComponent("state-\(idx).json")
                let store = MockMacStore(snapshot: ProfileSyncSnapshot(), enabled: true, folderPath: folder.path)
                return ProfileSyncCoordinator.makeForTesting(
                    stateFileURL: stateURL,
                    debounceDuration: .milliseconds(20),
                    syncEnabledProvider: { store.enabled },
                    configuredFolderPathProvider: { store.folderPath },
                    snapshotProvider: { store.snapshot },
                    applyMergedHandler: { store.snapshot = $0 },
                    onBeforeCoordinatedSyncIO: { _ in
                        if Thread.isMainThread {
                            ranOnMainThread.withLock { $0 = true }
                        }
                        enteredCount.withLock { $0 += 1 }
                        if !releaseGate.wait(timeout: 5.0) {
                            timedOutWaiters.withLock { $0 += 1 }
                        }
                    }
                )
            }
        }

        let results = await withTaskGroup(of: ProfileSyncResult.self, returning: [ProfileSyncResult].self) { group in
            for coordinator in coordinators {
                group.addTask {
                    await coordinator.syncNow(now: syncTime)
                }
            }

            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < workerCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(enteredCount.withLock { $0 } == workerCount)

            // Independent cooperative tasks must complete promptly while all sync I/O workers are blocked.
            let probeStart = ContinuousClock.now
            let probeSum = await withTaskGroup(of: Int.self, returning: Int.self) { probeGroup in
                for value in 1...16 {
                    probeGroup.addTask { value }
                }
                var sum = 0
                for await value in probeGroup {
                    sum += value
                }
                return sum
            }
            let probeElapsed = ContinuousClock.now - probeStart

            releaseGate.open()

            var collected: [ProfileSyncResult] = []
            for await result in group {
                collected.append(result)
            }

            #expect(probeSum == 136)
            #expect(probeElapsed < .seconds(1))
            return collected
        }

        #expect(results.count == workerCount)
        #expect(results.allSatisfy { $0.succeeded })
        #expect(ranOnMainThread.withLock { $0 } == false)
        #expect(timedOutWaiters.withLock { $0 } == 0)
    }

    @MainActor
    @Test("Rapid tombstone mutations and concurrent sync serialize state writes and preserve final state on disk")
    func rapidTombstoneUpdatesAndConcurrentSyncPreserveFinalState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-profile-sync-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let syncFolder = tempDir.appendingPathComponent("SyncFolder", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("profile-sync-state.json")
        let store = MockMacStore(snapshot: ProfileSyncSnapshot(), enabled: true, folderPath: syncFolder.path)

        let firstSaveEntered = ProfileSyncTestGate()
        let allowFirstSave = ProfileSyncTestGate()
        let syncIOEntered = ProfileSyncTestGate()
        let allowSyncIO = ProfileSyncTestGate()

        struct SaveMetrics: Sendable {
            var active = 0
            var maxConcurrent = 0
            var totalSaves = 0
            var gatedFirstSave = false
            var ranOnMainThread = false
        }
        let metrics = OSAllocatedUnfairLock(initialState: SaveMetrics())

        let coordinator = ProfileSyncCoordinator.makeForTesting(
            stateFileURL: stateURL,
            debounceDuration: .milliseconds(20),
            syncEnabledProvider: { store.enabled },
            configuredFolderPathProvider: { store.folderPath },
            snapshotProvider: { store.snapshot },
            applyMergedHandler: { store.snapshot = $0 },
            localStateSaver: { state, url in
                let shouldGate = metrics.withLock { m -> Bool in
                    if Thread.isMainThread {
                        m.ranOnMainThread = true
                    }
                    m.active += 1
                    m.maxConcurrent = max(m.maxConcurrent, m.active)
                    m.totalSaves += 1
                    if !m.gatedFirstSave {
                        m.gatedFirstSave = true
                        return true
                    }
                    return false
                }
                defer {
                    metrics.withLock { $0.active -= 1 }
                }
                if shouldGate {
                    firstSaveEntered.open()
                    _ = allowFirstSave.wait(timeout: 5.0)
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                if let data = try? encoder.encode(state) {
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: url, options: .atomic)
                }
            },
            onBeforeCoordinatedSyncIO: { _ in
                syncIOEntered.open()
                _ = allowSyncIO.wait(timeout: 5.0)
            }
        )

        await coordinator.waitForPendingStateWork()

        let baseTime = Date(timeIntervalSince1970: 1_700_005_000)
        var bookmarkIDs: [UUID] = []
        for idx in 0..<25 {
            let id = UUID()
            bookmarkIDs.append(id)
            coordinator.recordBookmarkDeletion(id: id, at: baseTime.addingTimeInterval(TimeInterval(idx)))
        }

        // Wait until the first save is active, then fire more rapid mutations that must coalesce.
        #expect(await firstSaveEntered.waitAsync(timeout: 3.0))
        for idx in 0..<10 {
            coordinator.clearBookmarkTombstone(id: bookmarkIDs[idx])
        }
        let workspaceID = UUID()
        let serverID = UUID()
        coordinator.recordWorkspaceDeletion(id: workspaceID, at: baseTime.addingTimeInterval(40))
        coordinator.recordServerDeletion(id: serverID, at: baseTime.addingTimeInterval(41))

        allowFirstSave.open()
        await coordinator.waitForPendingStateWork()

        let afterBurstMetrics = metrics.withLock { $0 }
        #expect(afterBurstMetrics.maxConcurrent == 1)
        #expect(afterBurstMetrics.ranOnMainThread == false)
        #expect(afterBurstMetrics.totalSaves < 37)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let burstDiskState = try decoder.decode(ProfileSyncLocalState.self, from: Data(contentsOf: stateURL))
        #expect(burstDiskState == coordinator.localStateForTesting)
        #expect(burstDiskState.bookmarkTombstones.count == 15)
        #expect(burstDiskState.workspaceTombstones[workspaceID] == baseTime.addingTimeInterval(40))
        #expect(burstDiskState.serverTombstones[serverID] == baseTime.addingTimeInterval(41))

        // Record a tombstone while performSync is actively executing on BlockingIOExecutor.
        let syncTime = baseTime.addingTimeInterval(100)
        let duringSyncID = UUID()
        let duringSyncTime = baseTime.addingTimeInterval(101)
        let syncTask = Task { @MainActor in
            await coordinator.syncNow(now: syncTime)
        }

        #expect(await syncIOEntered.waitAsync(timeout: 3.0))
        coordinator.recordBookmarkDeletion(id: duringSyncID, at: duringSyncTime)
        allowSyncIO.open()

        let syncResult = await syncTask.value
        await coordinator.waitForPendingStateWork()

        #expect(syncResult.succeeded)
        #expect(metrics.withLock { $0.maxConcurrent } == 1)
        #expect(coordinator.localStateForTesting.bookmarkTombstones[duringSyncID] == duringSyncTime)

        let finalDiskState = try decoder.decode(ProfileSyncLocalState.self, from: Data(contentsOf: stateURL))
        #expect(finalDiskState == coordinator.localStateForTesting)
        #expect(finalDiskState.bookmarkTombstones[duringSyncID] == duringSyncTime)
    }

    @Test("ProfileSyncMergeEngine round-trips multi-collection bookmarks and custom titles without data loss")
    func multiCollectionBookmarkAndCustomTitleSyncRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let colA = BookmarkCollection(id: UUID(), name: "Design", createdAt: t0, updatedAt: t0)
        let colB = BookmarkCollection(id: UUID(), name: "Engineering", createdAt: t0, updatedAt: t0)
        let bookmarkID = UUID()
        let bookmark = SavedBookmark(
            id: bookmarkID,
            title: "My Curated Title",
            path: "https://swift.org/documentation/",
            iconName: "globe",
            kind: .webLink,
            webURL: "https://swift.org/documentation/",
            collectionIDs: [colA.id, colB.id, colA.id],
            hasCustomTitle: true,
            updatedAt: t0
        )

        let macASnapshot = ProfileSyncSnapshot(
            bookmarks: [bookmark],
            bookmarkCollections: [colA, colB],
            workspaces: [],
            savedServers: [],
            syncPresets: []
        )
        let macAPush = ProfileSyncMergeEngine.merge(
            local: macASnapshot,
            localState: ProfileSyncLocalState(deviceID: "mac-a"),
            remote: nil,
            now: t0
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bundleData = try encoder.encode(macAPush.mergedBundle)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedBundle = try decoder.decode(ProfileSyncBundle.self, from: bundleData)

        let macBPull = ProfileSyncMergeEngine.merge(
            local: ProfileSyncSnapshot(bookmarks: [], bookmarkCollections: [], workspaces: [], savedServers: [], syncPresets: []),
            localState: ProfileSyncLocalState(deviceID: "mac-b"),
            remote: decodedBundle,
            now: t0.addingTimeInterval(30)
        )

        let syncedBookmark = macBPull.mergedSnapshot.bookmarks.first(where: { $0.id == bookmarkID })
        #expect(syncedBookmark?.collectionIDs == [colA.id, colB.id])
        #expect(syncedBookmark?.collectionID == colA.id)
        #expect(syncedBookmark?.hasCustomTitle == true)
        #expect(syncedBookmark?.displayTitle == "My Curated Title")
    }
}
