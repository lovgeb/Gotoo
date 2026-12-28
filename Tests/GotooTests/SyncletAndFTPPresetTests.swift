import Foundation
import Testing

@testable import GotooCore

@Suite("Synclet, FTP Preset Persistence, and In-App Scheduler", .serialized)
struct SyncletAndFTPPresetTests {

    private struct FakeRemotePermanentDeleteEndpoint: SyncEndpoint {
        let displayName: String
        let displayPath: String
        var localRootURL: URL? { nil }
        var deletionBehavior: SyncEndpointDeletionBehavior { .permanentDelete }

        func listSnapshots(
            options: FolderSyncOptions,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws -> [String: SyncFileSnapshot] {
            [:]
        }

        func readToLocalTempFile(
            relativePath: String,
            snapshot: SyncFileSnapshot?,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws -> URL {
            throw FileOpError(message: "Unused in test")
        }

        func writeFromLocalFile(
            _ localURL: URL,
            relativePath: String,
            snapshot: SyncFileSnapshot?,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws {}

        func deleteFile(
            relativePath: String,
            snapshot: SyncFileSnapshot?,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws {}
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }

        var current: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    // MARK: - 1. FTP & FTPS Endpoint Reference Round-Trip & Zero-Credential Guarantee

    @MainActor
    @Test("SyncEndpointReference round-trips FTP and FTPS endpoints without writing passwords to disk")
    func ftpAndFtpsPresetRoundTripAndNoCredentials() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let ftpServerID = UUID()
        let ftpsServerID = UUID()
        let ftpConfig = ServerConnectionConfig(
            id: ftpServerID,
            name: "Legacy FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser",
            basePath: "/pub",
            useTLS: false
        )
        let ftpsConfig = ServerConnectionConfig(
            id: ftpsServerID,
            name: "Secure FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 21,
            username: "ftpsuser",
            basePath: "/secure",
            useTLS: true
        )

        let secretFTP = "secret-ftp-pass-123"
        let secretFTPS = "secret-ftps-pass-456"
        let leftEndpoint = FTPSyncEndpoint(config: ftpConfig, basePath: "/pub/releases", password: secretFTP)
        let rightEndpoint = FTPSyncEndpoint(config: ftpsConfig, basePath: "/secure/mirror", password: secretFTPS)

        let leftRef = try #require(SyncEndpointReference.from(endpoint: leftEndpoint))
        let rightRef = try #require(SyncEndpointReference.from(endpoint: rightEndpoint))
        #expect(leftRef == .ftp(serverID: ftpServerID, basePath: "/pub/releases"))
        #expect(rightRef == .ftp(serverID: ftpsServerID, basePath: "/secure/mirror"))

        let preset = SyncPreset(
            name: "FTP Mirror",
            leftEndpoint: leftRef,
            rightEndpoint: rightRef,
            mode: .updateRight,
            showInSidebar: true,
            schedule: .interval(minutes: 30),
            allowUnattendedRemoteDelete: false
        )

        #expect(SyncPresetStore.save(preset, to: fileURL))

        let rawJSON = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!rawJSON.contains(secretFTP))
        #expect(!rawJSON.contains(secretFTPS))
        #expect(!rawJSON.lowercased().contains("password"))

        let loaded = SyncPresetStore.loadAll(from: fileURL)
        #expect(loaded.count == 1)
        #expect(loaded[0].leftEndpoint == leftRef)
        #expect(loaded[0].rightEndpoint == rightRef)
        #expect(loaded[0].schedule == .interval(minutes: 30))

        var lookedUpAccounts: [String] = []
        let resolvedLeft =
            loaded[0].leftEndpoint.resolveEndpoint(
                servers: [ftpConfig, ftpsConfig],
                cloudAccounts: [],
                cloudService: CloudDriveService(),
                tailscaleStatus: .empty,
                passwordLookup: { account in
                    lookedUpAccounts.append(account)
                    return account == ftpServerID.uuidString ? secretFTP : secretFTPS
                }
            ) as? FTPSyncEndpoint
        let resolvedRight =
            loaded[0].rightEndpoint.resolveEndpoint(
                servers: [ftpConfig, ftpsConfig],
                cloudAccounts: [],
                cloudService: CloudDriveService(),
                tailscaleStatus: .empty,
                passwordLookup: { account in
                    lookedUpAccounts.append(account)
                    return account == ftpServerID.uuidString ? secretFTP : secretFTPS
                }
            ) as? FTPSyncEndpoint

        #expect(resolvedLeft?.config.id == ftpServerID)
        #expect(resolvedLeft?.config.useTLS == false)
        #expect(resolvedLeft?.basePath == "/pub/releases")
        #expect(resolvedLeft?.password == secretFTP)

        #expect(resolvedRight?.config.id == ftpsServerID)
        #expect(resolvedRight?.config.useTLS == true)
        #expect(resolvedRight?.basePath == "/secure/mirror")
        #expect(resolvedRight?.password == secretFTPS)
        #expect(lookedUpAccounts.contains(ftpServerID.uuidString))
        #expect(lookedUpAccounts.contains(ftpsServerID.uuidString))
    }

    // MARK: - 2. Backward-Compatible Decoding of Legacy sync-presets.json

    @Test("Legacy sync-presets.json decodes cleanly with safe Synclet defaults")
    func legacyPresetDecodesWithSafeDefaults() throws {
        let legacyJSON = """
            [
              {
                "id": "11111111-1111-1111-1111-111111111111",
                "name": "Legacy Local Sync",
                "leftEndpoint": { "local": { "path": "/tmp/left" } },
                "rightEndpoint": { "local": { "path": "/tmp/right" } },
                "mode": "updateRight",
                "includeHidden": false,
                "deleteExtraneous": true,
                "compareContentByHash": false,
                "excludePatterns": [".DS_Store"],
                "createdAt": "2026-01-01T00:00:00Z"
              }
            ]
            """
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-legacy-presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let loaded = SyncPresetStore.loadAll(from: fileURL)
        #expect(loaded.count == 1)
        let preset = try #require(loaded.first)
        #expect(preset.name == "Legacy Local Sync")
        #expect(preset.schedule == .manual)
        #expect(preset.isSchedulePaused == false)
        #expect(preset.allowUnattendedRemoteDelete == false)
        #expect(preset.showInSidebar == true)
        #expect(preset.lastRunOutcome == nil)
    }

    // MARK: - 3. Single-Flight Locking

    @MainActor
    @Test("SyncletService enforces single-flight locking per preset ID and skips overlapping runs")
    func singleFlightSkipsOverlappingRuns() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-singleflight-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let preset = SyncPreset(
            name: "Single Flight Test",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("left").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("right").path)
        )
        #expect(SyncPresetStore.save(preset, to: fileURL))

        let scanCalls = AtomicCounter()
        let service = SyncletService(
            presetFileURL: fileURL,
            endpointResolver: { ref in
                if case .local(let path) = ref {
                    return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))
                }
                return nil
            },
            scanOperation: { _, _, _, _ in
                _ = scanCalls.increment()
                try await Task.sleep(for: .milliseconds(120))
                return FolderSyncPlan(items: [])
            },
            executeOperation: { _, _, _, _, _, _ in
                FolderSyncExecutionResult(succeeded: 0, failed: 0, errors: [], transactionID: nil)
            }
        )

        let firstTask = service.startRunTask(for: preset, trigger: .manual)
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.isRunning(presetID: preset.id))

        let overlapResult = await service.runSynclet(preset, trigger: .scheduledInterval)
        #expect(overlapResult.outcome.status == .skipped)

        let firstResult = await firstTask.value
        #expect(firstResult.outcome.status == .noChanges)
        #expect(scanCalls.current == 1)
        #expect(!service.isRunning(presetID: preset.id))
    }

    // MARK: - 4. Remote Permanent Deletion Blocking vs Explicit Opt-In

    @MainActor
    @Test("SyncletService blocks unattended remote permanent deletions unless explicitly opted in")
    func remotePermanentDeletionGuard() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-delete-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let serverID = UUID()
        let safePreset = SyncPreset(
            name: "Safe Remote Sync",
            leftEndpoint: .local(path: tempDir.path),
            rightEndpoint: .ftp(serverID: serverID, basePath: "/remote"),
            mode: .updateRight,
            deleteExtraneous: true,
            allowUnattendedRemoteDelete: false
        )
        #expect(SyncPresetStore.save(safePreset, to: fileURL))

        let executeCalls = AtomicCounter()
        let destructiveItem = FolderSyncItem(
            id: "stale.txt",
            relativePath: "stale.txt",
            status: .onlyRight,
            action: .trashRight,
            isIncluded: true,
            leftSize: nil,
            rightSize: 128,
            leftModified: nil,
            rightModified: Date()
        )

        let service = SyncletService(
            presetFileURL: fileURL,
            endpointResolver: { ref in
                switch ref {
                case .local(let path):
                    return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))
                case .ftp:
                    return FakeRemotePermanentDeleteEndpoint(displayName: "FTP:/remote", displayPath: "ftp://example.com/remote")
                default:
                    return nil
                }
            },
            scanOperation: { _, _, _, _ in
                FolderSyncPlan(items: [destructiveItem])
            },
            executeOperation: { _, _, _, _, _, _ in
                _ = executeCalls.increment()
                return FolderSyncExecutionResult(succeeded: 1, failed: 0, errors: [], transactionID: nil)
            }
        )

        let blockedResult = await service.runSynclet(safePreset, trigger: .scheduledInterval)
        #expect(blockedResult.outcome.status == .blockedRemoteDelete)
        #expect(blockedResult.blockedRemoteDeletePaths == ["stale.txt"])
        #expect(executeCalls.current == 0)

        var optedInPreset = safePreset
        optedInPreset.allowUnattendedRemoteDelete = true
        let allowedResult = await service.runSynclet(optedInPreset, trigger: .scheduledInterval)
        #expect(allowedResult.outcome.status == .succeeded)
        #expect(allowedResult.outcome.succeededCount == 1)
        #expect(executeCalls.current == 1)
    }

    // MARK: - 5. In-App Scheduler Triggering, Pause/Resume, and Clean Cancellation

    @MainActor
    @Test("SyncletService scheduler triggers on launch and interval, respects pause, and cancels on stop")
    func schedulerTriggeringPauseAndCancel() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-scheduler-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = t0

        let launchPreset = SyncPreset(
            name: "On Launch Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("b").path),
            schedule: .onLaunch
        )
        let intervalPreset = SyncPreset(
            name: "Every 15m Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("c").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("d").path),
            schedule: .interval(minutes: 15)
        )
        let pausedPreset = SyncPreset(
            name: "Paused Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("e").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("f").path),
            schedule: .interval(minutes: 5),
            isSchedulePaused: true
        )

        #expect(SyncPresetStore.save(launchPreset, to: fileURL))
        #expect(SyncPresetStore.save(intervalPreset, to: fileURL))
        #expect(SyncPresetStore.save(pausedPreset, to: fileURL))

        let service = SyncletService(
            presetFileURL: fileURL,
            nowProvider: { currentTime },
            endpointResolver: { ref in
                if case .local(let path) = ref {
                    return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))
                }
                return nil
            },
            scanOperation: { _, _, _, _ in
                FolderSyncPlan(items: [])
            },
            executeOperation: { _, _, _, _, _, _ in
                FolderSyncExecutionResult(succeeded: 0, failed: 0, errors: [], transactionID: nil)
            }
        )

        // Launch evaluation triggers only .onLaunch (not paused or interval)
        let launchTriggered = service.evaluateScheduledSynclets(now: t0, isLaunch: true)
        #expect(launchTriggered == [launchPreset.id])

        // 10 minutes later: 15-minute interval is not due yet
        currentTime = t0.addingTimeInterval(10 * 60)
        let earlyTick = service.evaluateScheduledSynclets(now: currentTime, isLaunch: false)
        #expect(earlyTick.isEmpty)

        // 16 minutes later: 15-minute interval is due; paused preset stays skipped
        currentTime = t0.addingTimeInterval(16 * 60)
        let dueTick = service.evaluateScheduledSynclets(now: currentTime, isLaunch: false)
        #expect(dueTick == [intervalPreset.id])

        // Resume paused preset -> becomes due on next tick
        _ = service.setSchedulePaused(false, presetID: pausedPreset.id)
        currentTime = t0.addingTimeInterval(22 * 60)
        let resumedTick = service.evaluateScheduledSynclets(now: currentTime, isLaunch: false)
        #expect(resumedTick.contains(pausedPreset.id))

        service.stopScheduler()
        #expect(!service.isSchedulerRunning)
    }

    @Test("SaveSyncPresetSheetController paired labels use OpticallyCenteredTextFieldCell matched to control row heights")
    @MainActor
    func saveSyncPresetSheetPairedLabelsOpticallyCentered() {
        let initial = FolderSyncWindowController.SaveSyncPresetConfiguration(
            name: "Nightly Sync",
            showInSidebar: true,
            schedule: .manual,
            allowUnattendedRemoteDelete: false
        )
        let sheet = SaveSyncPresetSheetController(initial: initial)
        #expect(sheet.scheduleLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.pinSidebarLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.allowRemoteDeleteLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.scheduleLabel.frame.minY == sheet.schedulePopUp.frame.minY)
        #expect(sheet.scheduleLabel.frame.height == sheet.schedulePopUp.frame.height)
        #expect(sheet.pinSidebarLabel.frame.minY == sheet.pinSidebarSwitch.frame.minY)
        #expect(sheet.pinSidebarLabel.frame.height == sheet.pinSidebarSwitch.frame.height)
        #expect(sheet.allowRemoteDeleteLabel.frame.minY == sheet.allowRemoteDeleteSwitch.frame.minY)
        #expect(sheet.allowRemoteDeleteLabel.frame.height == sheet.allowRemoteDeleteSwitch.frame.height)
    }
}
