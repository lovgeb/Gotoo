import AppKit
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

    private final class LookupRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [(account: String, isMainThread: Bool)] = []
        private var capturedEndpoints: [any SyncEndpoint] = []

        func recordLookup(account: String, isMainThread: Bool) {
            lock.lock()
            records.append((account, isMainThread))
            lock.unlock()
        }

        func recordEndpoints(_ left: any SyncEndpoint, _ right: any SyncEndpoint) {
            lock.lock()
            capturedEndpoints.append(left)
            capturedEndpoints.append(right)
            lock.unlock()
        }

        var allRecords: [(account: String, isMainThread: Bool)] {
            lock.lock()
            defer { lock.unlock() }
            return records
        }

        var endpoints: [any SyncEndpoint] {
            lock.lock()
            defer { lock.unlock() }
            return capturedEndpoints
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

    @Test("SaveSyncPresetSheetController conforms to TextScaleResponsive and scales cleanly across 100%, 150%, and 200% with >=24pt targets")
    @MainActor
    func saveSyncPresetSheetScalesAcross100To200PercentWithoutClipping() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let initial = FolderSyncWindowController.SaveSyncPresetConfiguration(
            name: "Nightly Sync",
            showInSidebar: true,
            schedule: .interval(minutes: 15),
            allowUnattendedRemoteDelete: false
        )
        let sheet = SaveSyncPresetSheetController(initial: initial)
        defer {
            sheet.close()
            sheet.window?.orderOut(nil)
        }

        #expect((sheet as AnyObject) is any TextScaleResponsive)
        #expect((sheet as AnyObject) is any GotooThemeable)
        #expect(sheet.subtitleLabel.maximumNumberOfLines == 0)

        let content = try #require(sheet.window?.contentView)

        @MainActor
        func assertLayoutInvariants(at scale: CGFloat) {
            content.layoutSubtreeIfNeeded()
            let bounds = content.bounds

            // Preserved OpticallyCenteredTextFieldCell alignment on paired labels
            #expect(sheet.scheduleLabel.cell is OpticallyCenteredTextFieldCell)
            #expect(sheet.pinSidebarLabel.cell is OpticallyCenteredTextFieldCell)
            #expect(sheet.allowRemoteDeleteLabel.cell is OpticallyCenteredTextFieldCell)
            #expect(sheet.scheduleLabel.frame.minY == sheet.schedulePopUp.frame.minY)
            #expect(sheet.scheduleLabel.frame.height == sheet.schedulePopUp.frame.height)
            #expect(sheet.pinSidebarLabel.frame.minY == sheet.pinSidebarSwitch.frame.minY)
            #expect(sheet.pinSidebarLabel.frame.height == sheet.pinSidebarSwitch.frame.height)
            #expect(sheet.allowRemoteDeleteLabel.frame.minY == sheet.allowRemoteDeleteSwitch.frame.minY)
            #expect(sheet.allowRemoteDeleteLabel.frame.height == sheet.allowRemoteDeleteSwitch.frame.height)

            // Minimum 24pt pointer targets (WCAG 2.2 SC 2.5.8)
            #expect(sheet.pinSidebarSwitch.frame.width >= 36)
            #expect(sheet.pinSidebarSwitch.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(sheet.allowRemoteDeleteSwitch.frame.width >= 36)
            #expect(sheet.allowRemoteDeleteSwitch.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(sheet.schedulePopUp.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(sheet.nameField.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(sheet.cancelButton.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(sheet.saveButton.frame.height >= DesignTokens.minPointerTargetSize)

            // Labels do not clip vertically
            let labels: [NSTextField] = [
                sheet.titleLabel,
                sheet.subtitleLabel,
                sheet.nameLabel,
                sheet.scheduleLabel,
                sheet.pinSidebarLabel,
                sheet.allowRemoteDeleteLabel,
            ]
            for label in labels {
                if let font = label.font {
                    let minLineH = ceil(font.ascender - font.descender)
                    #expect(
                        label.frame.height + 0.5 >= minLineH,
                        "Scale \(scale): label '\(label.stringValue)' height \(label.frame.height) < line height \(minLineH)"
                    )
                }
                #expect(label.frame.minX >= 0)
                #expect(label.frame.maxX <= bounds.width + 0.5)
                #expect(label.frame.minY >= 0)
                #expect(label.frame.maxY <= bounds.height + 0.5)
            }

            if let subtitleFont = sheet.subtitleLabel.font {
                let requiredSubtitleH = GotooScaledSheetLayout.wrappingTextHeight(
                    for: sheet.subtitleLabel.stringValue,
                    font: subtitleFont,
                    width: sheet.subtitleLabel.frame.width
                )
                #expect(sheet.subtitleLabel.frame.height + 0.5 >= requiredSubtitleH)
            }

            // Buttons fit their titles without truncation and do not overlap
            #expect(sheet.saveButton.frame.width + 0.5 >= ceil(sheet.saveButton.intrinsicContentSize.width))
            #expect(sheet.cancelButton.frame.width + 0.5 >= ceil(sheet.cancelButton.intrinsicContentSize.width))
            #expect(sheet.cancelButton.frame.maxX <= sheet.saveButton.frame.minX)
            #expect(sheet.cancelButton.frame.minX >= 0)
            #expect(sheet.saveButton.frame.maxX <= bounds.width + 0.5)

            // Paired horizontal non-overlap
            #expect(sheet.scheduleLabel.frame.maxX <= sheet.schedulePopUp.frame.minX)
            #expect(sheet.pinSidebarSwitch.frame.maxX <= sheet.pinSidebarLabel.frame.minX)
            #expect(sheet.allowRemoteDeleteSwitch.frame.maxX <= sheet.allowRemoteDeleteLabel.frame.minX)

            // Vertical non-overlap from top to bottom
            #expect(sheet.titleLabel.frame.minY >= sheet.subtitleLabel.frame.maxY)
            #expect(sheet.subtitleLabel.frame.minY >= sheet.nameLabel.frame.maxY)
            #expect(sheet.nameLabel.frame.minY >= sheet.nameField.frame.maxY)
            #expect(sheet.nameField.frame.minY >= sheet.schedulePopUp.frame.maxY)
            #expect(sheet.schedulePopUp.frame.minY >= sheet.pinSidebarSwitch.frame.maxY)
            #expect(sheet.pinSidebarSwitch.frame.minY >= sheet.allowRemoteDeleteSwitch.frame.maxY)
            #expect(sheet.allowRemoteDeleteSwitch.frame.minY >= sheet.saveButton.frame.maxY)
            #expect(sheet.saveButton.frame.minY >= 0)
        }

        assertLayoutInvariants(at: 1.0)
        let height100 = content.bounds.height

        AppState.shared.applyTextScale(1.5)
        assertLayoutInvariants(at: 1.5)
        let height150 = content.bounds.height
        #expect(height150 > height100)

        AppState.shared.applyTextScale(2.0)
        assertLayoutInvariants(at: 2.0)
        let height200 = content.bounds.height
        #expect(height200 >= height150)

        // Fresh sheet initialized while already at 200% starts scaled immediately
        let freshSheet = SaveSyncPresetSheetController(initial: initial)
        defer {
            freshSheet.close()
            freshSheet.window?.orderOut(nil)
        }
        let freshContent = try #require(freshSheet.window?.contentView)
        freshContent.layoutSubtreeIfNeeded()
        #expect(freshContent.bounds.height > height100)
        #expect(freshSheet.pinSidebarSwitch.frame.height >= DesignTokens.minPointerTargetSize)
        #expect(freshSheet.allowRemoteDeleteSwitch.frame.height >= DesignTokens.minPointerTargetSize)
    }

    // MARK: - 6. Decoupled Progress Updates & Off-Main-Thread I/O Regression Tests

    @MainActor
    @Test("Active Synclet progress ticks update SidebarView in place across windows without disk reads or full sidebar reloads")
    func activeProgressTicksDecoupledFromSidebarReloadAndDiskReads() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-progress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")
        let settingsURL = tempDir.appendingPathComponent("settings.json")

        let preset = SyncPreset(
            name: "Multi-Window Progress Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("left").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("right").path),
            showInSidebar: true,
            schedule: .manual
        )
        #expect(SyncPresetStore.save(preset, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let parentState = AppState(settingsURL: settingsURL, initialSettings: UserSettings(), monitorVolumes: false)
        parentState.syncPresetFileURL = fileURL
        let childState = AppState.makeWindowScoped(parent: parentState, initialTabs: [])
        defer { childState.detachFromSharedParent() }

        let parentSidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 520))
        let childSidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 520))

        var prefsLocationsRebuildCount = 0
        let parentSidebarObserver = parentState.observe(.sidebar, fireImmediately: true) {
            parentSidebar.setNodes(parentState.sidebarNodes)
            _ = parentSidebar.preferredFullWidth()
        }
        let parentProgressObserver = parentState.observe(.syncletProgress) {
            if let update = parentState.latestSyncletProgressUpdate {
                parentSidebar.updateSyncletProgress(presetID: update.presetID, text: update.text)
            }
        }
        let childSidebarObserver = childState.observe(.sidebar, fireImmediately: true) {
            childSidebar.setNodes(childState.sidebarNodes)
            _ = childSidebar.preferredFullWidth()
        }
        let childProgressObserver = childState.observe(.syncletProgress) {
            if let update = childState.latestSyncletProgressUpdate {
                childSidebar.updateSyncletProgress(presetID: update.presetID, text: update.text)
            }
        }
        let prefsLocationsObserver = parentState.observe(.sidebar) {
            prefsLocationsRebuildCount += 1
        }
        defer {
            parentState.removeObserver(parentSidebarObserver)
            parentState.removeObserver(parentProgressObserver)
            parentState.removeObserver(prefsLocationsObserver)
            childState.removeObserver(childSidebarObserver)
            childState.removeObserver(childProgressObserver)
        }

        let mainThreadLoads = AtomicCounter()
        let mainThreadWrites = AtomicCounter()
        let backgroundWrites = AtomicCounter()
        SyncPresetStore.setLoadObserverForTesting { url, isMainThread in
            if url.standardizedFileURL == fileURL.standardizedFileURL && isMainThread {
                _ = mainThreadLoads.increment()
            }
        }
        SyncPresetStore.setWriteObserverForTesting { url, isMainThread in
            guard url.standardizedFileURL == fileURL.standardizedFileURL else { return }
            if isMainThread {
                _ = mainThreadWrites.increment()
            } else {
                _ = backgroundWrites.increment()
            }
        }
        defer {
            SyncPresetStore.setLoadObserverForTesting(nil)
            SyncPresetStore.setWriteObserverForTesting(nil)
        }

        let syncItem = FolderSyncItem(
            id: "item.bin",
            relativePath: "item.bin",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 1024,
            rightSize: nil,
            leftModified: Date(),
            rightModified: nil
        )

        let service = SyncletService(
            presetFileURL: fileURL,
            appState: parentState,
            endpointResolver: { ref in
                if case .local(let path) = ref {
                    return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))
                }
                return nil
            },
            scanOperation: { _, _, _, _ in
                FolderSyncPlan(items: [syncItem])
            },
            executeOperation: { _, _, _, _, _, onProgress in
                let total = 10
                for step in 1...total {
                    onProgress?(
                        FolderSyncProgress(
                            completedCount: step,
                            totalCount: total,
                            activePath: "file-\(step).bin",
                            transferredBytes: Int64(step * 1024),
                            totalBytes: Int64(total * 1024)
                        )
                    )
                    try? await Task.sleep(for: .milliseconds(85))
                }
                return FolderSyncExecutionResult(succeeded: total, failed: 0, errors: [], transactionID: nil)
            }
        )
        service.onStateChanged = {
            parentState.applySyncPresets(service.cachedPresetsSnapshot(), rebuildSidebar: true)
        }
        service.onProgressChanged = { presetID, text in
            parentState.updateSyncletProgress(presetID: presetID, text: text)
        }

        let baselineParentSetNodes = parentSidebar.setNodesCallCountForTesting
        let baselineChildSetNodes = childSidebar.setNodesCallCountForTesting
        let baselineParentWidthRecomputes = parentSidebar.preferredFullWidthRecomputeCountForTesting

        let runStart = ContinuousClock.now
        let result = await service.runSynclet(preset, trigger: .manual)
        await service.flushPendingWritesForTesting()
        let elapsed = ContinuousClock.now - runStart

        #expect(result.outcome.status == .succeeded)
        #expect(elapsed > .zero)
        #expect(mainThreadLoads.current == 0)
        #expect(mainThreadWrites.current == 0)
        #expect(backgroundWrites.current >= 1)

        // Full sidebar rebuilds happen only on structural transitions: run start + run completion.
        #expect(parentSidebar.setNodesCallCountForTesting - baselineParentSetNodes == 2)
        #expect(childSidebar.setNodesCallCountForTesting - baselineChildSetNodes == 2)
        #expect(parentSidebar.preferredFullWidthRecomputeCountForTesting - baselineParentWidthRecomputes == 2)
        #expect(prefsLocationsRebuildCount == 2)

        // Progress ticks propagated in place across both windows.
        #expect(parentSidebar.syncletProgressUpdateCountForTesting >= 3)
        #expect(childSidebar.syncletProgressUpdateCountForTesting >= 3)

        // Outcome was persisted asynchronously to disk.
        SyncPresetStore.setLoadObserverForTesting(nil)
        let persisted = SyncPresetStore.loadAll(from: fileURL)
        #expect(persisted.first(where: { $0.id == preset.id })?.lastRunOutcome?.status == .succeeded)
    }

    @MainActor
    @Test("Scheduler ticks read cached presets without main-thread disk I/O and trigger due presets accurately")
    func schedulerTicksReadCachedPresetsWithoutMainThreadDiskIO() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-sched-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let preset = SyncPreset(
            name: "Cached Interval Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("b").path),
            schedule: .interval(minutes: 10)
        )
        #expect(SyncPresetStore.save(preset, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let mainThreadLoads = AtomicCounter()
        SyncPresetStore.setLoadObserverForTesting { url, isMainThread in
            if url.standardizedFileURL == fileURL.standardizedFileURL && isMainThread {
                _ = mainThreadLoads.increment()
            }
        }
        defer { SyncPresetStore.setLoadObserverForTesting(nil) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = t0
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

        #expect(service.evaluateScheduledSynclets(now: t0, isLaunch: true).isEmpty)
        currentTime = t0.addingTimeInterval(5 * 60)
        #expect(service.evaluateScheduledSynclets(now: currentTime, isLaunch: false).isEmpty)
        currentTime = t0.addingTimeInterval(11 * 60)
        let triggered = service.evaluateScheduledSynclets(now: currentTime, isLaunch: false)
        #expect(triggered == [preset.id])
        #expect(mainThreadLoads.current == 0)

        service.stopScheduler()
    }

    @MainActor
    @Test("Starting remote WebDAV, SFTP, and FTP Synclets resolves Keychain passwords off MainActor")
    func remoteEndpointAndKeychainResolutionRunsOffMainThread() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-remote-resolve-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")
        let settingsURL = tempDir.appendingPathComponent("settings.json")

        let webdavID = UUID()
        let ftpID = UUID()
        let sftpID = UUID()
        let webdavServer = ServerConnectionConfig(
            id: webdavID,
            name: "DAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "davuser",
            basePath: "/dav",
            useTLS: true
        )
        let ftpServer = ServerConnectionConfig(
            id: ftpID,
            name: "FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser",
            basePath: "/pub",
            useTLS: false
        )
        let sftpServer = ServerConnectionConfig(
            id: sftpID,
            name: "SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 22,
            username: "sftpuser",
            basePath: "/srv"
        )

        var settings = UserSettings()
        settings.savedServers = [webdavServer, ftpServer, sftpServer]
        let state = AppState(settingsURL: settingsURL, initialSettings: settings, monitorVolumes: false)

        let recorder = LookupRecorder()
        let service = SyncletService(
            presetFileURL: fileURL,
            appState: state,
            endpointResolver: nil,
            passwordLookup: { account in
                recorder.recordLookup(account: account, isMainThread: Thread.isMainThread)
                switch account {
                case webdavID.uuidString:
                    return "dav-secret"
                case ftpID.uuidString:
                    return "ftp-secret"
                case sftpID.uuidString:
                    return "sftp-secret"
                default:
                    return nil
                }
            },
            scanOperation: { left, right, _, _ in
                recorder.recordEndpoints(left, right)
                return FolderSyncPlan(items: [])
            },
            executeOperation: { _, _, _, _, _, _ in
                FolderSyncExecutionResult(succeeded: 0, failed: 0, errors: [], transactionID: nil)
            }
        )

        let davToFTPPreset = SyncPreset(
            name: "DAV to FTP",
            leftEndpoint: .webdav(serverID: webdavID, basePath: "/dav/docs"),
            rightEndpoint: .ftp(serverID: ftpID, basePath: "/pub/mirror")
        )
        let sftpToLocalPreset = SyncPreset(
            name: "SFTP to Local",
            leftEndpoint: .sftp(serverID: sftpID, basePath: "/srv/data"),
            rightEndpoint: .local(path: tempDir.path)
        )
        #expect(SyncPresetStore.save(davToFTPPreset, to: fileURL))
        #expect(SyncPresetStore.save(sftpToLocalPreset, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let r1 = await service.runSynclet(davToFTPPreset, trigger: .manual)
        let r2 = await service.runSynclet(sftpToLocalPreset, trigger: .manual)
        await service.flushPendingWritesForTesting()

        #expect(r1.outcome.status == .noChanges)
        #expect(r2.outcome.status == .noChanges)

        let lookupRecords = recorder.allRecords
        #expect(lookupRecords.count == 3)
        #expect(lookupRecords.allSatisfy { !$0.isMainThread })

        let resolvedEndpoints = recorder.endpoints
        #expect(resolvedEndpoints.count == 4)
        let resolvedDAV = resolvedEndpoints[0] as? WebDAVSyncEndpoint
        let resolvedFTP = resolvedEndpoints[1] as? FTPSyncEndpoint
        let resolvedSFTP = resolvedEndpoints[2] as? SFTPSyncEndpoint
        #expect(resolvedDAV?.password == "dav-secret")
        #expect(resolvedDAV?.basePath == "/dav/docs")
        #expect(resolvedFTP?.password == "ftp-secret")
        #expect(resolvedFTP?.basePath == "/pub/mirror")
        #expect(resolvedSFTP?.password == "sftp-secret")
        #expect(resolvedSFTP?.basePath == "/srv/data")
    }

    @MainActor
    @Test("Pause, resume, cancel, and delete emit at most one state change and serialize writes off MainActor")
    func managementActionsSingleRebuildAndSerializedBackgroundWrites() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-mgmt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let presetA = SyncPreset(
            name: "Alpha Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("a2").path),
            schedule: .interval(minutes: 15)
        )
        let presetB = SyncPreset(
            name: "Beta Sync",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("b1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("b2").path),
            schedule: .interval(minutes: 30)
        )
        #expect(SyncPresetStore.save(presetA, to: fileURL))
        #expect(SyncPresetStore.save(presetB, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let mainThreadLoads = AtomicCounter()
        let mainThreadWrites = AtomicCounter()
        let backgroundWrites = AtomicCounter()
        SyncPresetStore.setLoadObserverForTesting { url, isMainThread in
            if url.standardizedFileURL == fileURL.standardizedFileURL && isMainThread {
                _ = mainThreadLoads.increment()
            }
        }
        SyncPresetStore.setWriteObserverForTesting { url, isMainThread in
            guard url.standardizedFileURL == fileURL.standardizedFileURL else { return }
            if isMainThread {
                _ = mainThreadWrites.increment()
            } else {
                _ = backgroundWrites.increment()
            }
        }
        defer {
            SyncPresetStore.setLoadObserverForTesting(nil)
            SyncPresetStore.setWriteObserverForTesting(nil)
        }

        let service = SyncletService(
            presetFileURL: fileURL,
            endpointResolver: { ref in
                if case .local(let path) = ref {
                    return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))
                }
                return nil
            },
            scanOperation: { _, _, _, _ in
                try await Task.sleep(for: .milliseconds(300))
                return FolderSyncPlan(items: [])
            },
            executeOperation: { _, _, _, _, _, _ in
                FolderSyncExecutionResult(succeeded: 0, failed: 0, errors: [], transactionID: nil)
            }
        )

        var stateChanges = 0
        service.onStateChanged = {
            stateChanges += 1
        }

        // Toggle pause -> 1 state change, 0 main-thread disk I/O
        let paused = service.toggleSchedulePaused(presetID: presetA.id)
        #expect(paused?.isSchedulePaused == true)
        #expect(stateChanges == 1)

        // Resume -> 1 state change
        stateChanges = 0
        let resumed = service.setSchedulePaused(false, presetID: presetA.id)
        #expect(resumed?.isSchedulePaused == false)
        #expect(stateChanges == 1)

        // Delete while running -> cancels silently and emits only 1 state change
        let runningTask = service.startRunTask(for: presetA, trigger: .manual)
        try await Task.sleep(for: .milliseconds(20))
        stateChanges = 0
        service.deletePreset(id: presetA.id)
        #expect(stateChanges == 1)
        _ = await runningTask.value

        // Rapid sequential mutations on presetB must serialize without lost updates
        _ = service.setSchedulePaused(true, presetID: presetB.id)
        _ = service.setSchedulePaused(false, presetID: presetB.id)
        _ = service.setSchedulePaused(true, presetID: presetB.id)

        await service.flushPendingWritesForTesting()
        #expect(mainThreadLoads.current == 0)
        #expect(mainThreadWrites.current == 0)
        #expect(backgroundWrites.current >= 1)

        SyncPresetStore.setLoadObserverForTesting(nil)
        let onDisk = SyncPresetStore.loadAll(from: fileURL)
        #expect(onDisk.count == 1)
        #expect(onDisk[0].id == presetB.id)
        #expect(onDisk[0].isSchedulePaused == true)
    }

    @MainActor
    @Test("Interleaved SyncletService writes, SyncPresetStore save/delete, and refreshPresetsFromDisk prevent lost or resurrected presets")
    func interleavedBackgroundWritesSaveDeleteAndRefreshPreserveAllUpdates() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-interleave-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let presetA = SyncPreset(
            name: "Preset A",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("a2").path),
            schedule: .interval(minutes: 15),
            isSchedulePaused: false
        )
        let presetB = SyncPreset(
            name: "Preset B",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("b1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("b2").path),
            schedule: .interval(minutes: 30),
            isSchedulePaused: false
        )
        let presetC = SyncPreset(
            name: "Preset C",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("c1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("c2").path),
            schedule: .manual,
            isSchedulePaused: false
        )

        #expect(SyncPresetStore.save(presetA, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let service = SyncletService(presetFileURL: fileURL)

        // 1. Queued SyncletService mutation on A + immediate SyncPresetStore.save(B) must not lose A's mutation or B
        let pausedA = service.toggleSchedulePaused(presetID: presetA.id)
        #expect(pausedA?.isSchedulePaused == true)
        #expect(SyncPresetStore.save(presetB, to: fileURL))
        await service.flushPendingWritesForTesting()

        let cachedAfterSave = SyncPresetStore.cachedPresets(for: fileURL) ?? []
        #expect(cachedAfterSave.count == 2)
        #expect(cachedAfterSave.first(where: { $0.id == presetA.id })?.isSchedulePaused == true)
        #expect(cachedAfterSave.contains(where: { $0.id == presetB.id }))

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let diskAfterSave = SyncPresetStore.loadAll(from: fileURL)
        #expect(diskAfterSave.count == 2)
        #expect(diskAfterSave.first(where: { $0.id == presetA.id })?.isSchedulePaused == true)
        #expect(diskAfterSave.contains(where: { $0.id == presetB.id }))

        // 2. Queued SyncletService mutation on A + immediate SyncPresetStore.delete(A) must not resurrect A
        let resumedA = service.setSchedulePaused(false, presetID: presetA.id)
        #expect(resumedA?.isSchedulePaused == false)
        SyncPresetStore.delete(id: presetA.id, from: fileURL)
        await service.flushPendingWritesForTesting()

        let cachedAfterDelete = SyncPresetStore.cachedPresets(for: fileURL) ?? []
        #expect(cachedAfterDelete.map(\.id) == [presetB.id])

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let diskAfterDelete = SyncPresetStore.loadAll(from: fileURL)
        #expect(diskAfterDelete.map(\.id) == [presetB.id])

        // 3. refreshPresetsFromDisk() must await pending writes and never overwrite cache with stale disk data
        let pausedB = service.setSchedulePaused(true, presetID: presetB.id)
        #expect(pausedB?.isSchedulePaused == true)
        let refreshed = await service.refreshPresetsFromDisk()
        #expect(refreshed.count == 1)
        #expect(refreshed[0].id == presetB.id)
        #expect(refreshed[0].isSchedulePaused == true)

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let diskAfterRefresh = SyncPresetStore.loadAll(from: fileURL)
        #expect(diskAfterRefresh.count == 1)
        #expect(diskAfterRefresh[0].id == presetB.id)
        #expect(diskAfterRefresh[0].isSchedulePaused == true)

        // 4. Interleaved SyncletService mutation + SyncPresetPersistenceActor save/delete (FolderSyncWindow path)
        _ = service.setSchedulePaused(false, presetID: presetB.id)
        let savedViaActor = await SyncPresetPersistenceActor.shared.save(presetC, to: fileURL)
        await service.flushPendingWritesForTesting()
        #expect(savedViaActor?.count == 2)
        #expect(SyncPresetStore.cachedPresets(for: fileURL)?.first(where: { $0.id == presetB.id })?.isSchedulePaused == false)
        #expect(SyncPresetStore.cachedPresets(for: fileURL)?.contains(where: { $0.id == presetC.id }) == true)

        _ = service.setSchedulePaused(true, presetID: presetC.id)
        let afterActorDelete = await SyncPresetPersistenceActor.shared.delete(id: presetC.id, from: fileURL)
        await service.flushPendingWritesForTesting()
        #expect(afterActorDelete.map(\.id) == [presetB.id])

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let finalOnDisk = SyncPresetStore.loadAll(from: fileURL)
        #expect(finalOnDisk.map(\.id) == [presetB.id])
        #expect(finalOnDisk[0].isSchedulePaused == false)
    }

    @MainActor
    @Test("Cold-cache SyncletService.deletePreset loads disk before removing and preserves other presets")
    func coldCacheDeletePresetLoadsDiskBeforeRemovingAndPreservesOtherPresets() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-cold-delete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let presetA = SyncPreset(
            name: "Preset A",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("a2").path)
        )
        let presetB = SyncPreset(
            name: "Preset B",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("b1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("b2").path)
        )

        #expect(SyncPresetStore.save(presetA, to: fileURL))
        #expect(SyncPresetStore.save(presetB, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        // Simulate cold startup cache before initial async load completes
        SyncPresetStore.clearCacheForTesting(for: fileURL)
        #expect(SyncPresetStore.cachedPresets(for: fileURL) == nil)

        var stateChanges = 0
        let service = SyncletService(presetFileURL: fileURL)
        service.onStateChanged = { stateChanges += 1 }

        service.deletePreset(id: presetA.id)
        await service.flushPendingWritesForTesting()

        #expect(stateChanges == 1)
        let cachedAfterDelete = SyncPresetStore.cachedPresets(for: fileURL) ?? []
        #expect(cachedAfterDelete.map(\.id) == [presetB.id])

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let diskAfterDelete = SyncPresetStore.loadAll(from: fileURL)
        #expect(diskAfterDelete.map(\.id) == [presetB.id])
    }

    @MainActor
    @Test("Stale disk loadAll never overwrites dirty cache mutation or cancels queued write")
    func staleDiskLoadAllDoesNotOverwriteDirtyCacheMutationOrCancelQueuedWrite() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-synclet-dirty-load-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")

        let presetA = SyncPreset(
            name: "Preset A",
            leftEndpoint: .local(path: tempDir.appendingPathComponent("a1").path),
            rightEndpoint: .local(path: tempDir.appendingPathComponent("a2").path),
            schedule: .interval(minutes: 15),
            isSchedulePaused: false
        )

        #expect(SyncPresetStore.save(presetA, to: fileURL))
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        // 1. Mutate cache in memory (marks entry dirty) before any background writeAll runs
        let mutated = SyncPresetStore.mutateCache(for: fileURL) { all -> SyncPreset? in
            guard let idx = all.firstIndex(where: { $0.id == presetA.id }) else { return nil }
            all[idx].isSchedulePaused = true
            return all[idx]
        }
        #expect(mutated != nil)

        // 2. Interleaved loadAll while disk still holds stale isSchedulePaused == false
        let loadedWhileDirty = await SyncPresetPersistenceActor.shared.loadAll(from: fileURL)
        #expect(loadedWhileDirty.count == 1)
        #expect(loadedWhileDirty[0].isSchedulePaused == true)
        #expect(SyncPresetStore.cachedPresets(for: fileURL)?.first?.isSchedulePaused == true)

        // 3. Queued writeAll with expectedRevision must still match revision and persist to disk
        if let mutated {
            let wrote = await SyncPresetPersistenceActor.shared.writeAll(
                mutated.presets,
                to: fileURL,
                expectedRevision: mutated.revision
            )
            #expect(wrote)
        }

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let persistedOnDisk = SyncPresetStore.loadAll(from: fileURL)
        #expect(persistedOnDisk.count == 1)
        #expect(persistedOnDisk[0].isSchedulePaused == true)

        // 4. Same guarantee through SyncletService mutation + immediate SyncPresetPersistenceActor.loadAll
        let service = SyncletService(presetFileURL: fileURL)
        _ = service.setSchedulePaused(false, presetID: presetA.id)
        let interleavedLoad = await SyncPresetPersistenceActor.shared.loadAll(from: fileURL)
        #expect(interleavedLoad.first?.isSchedulePaused == false)
        await service.flushPendingWritesForTesting()

        SyncPresetStore.clearCacheForTesting(for: fileURL)
        let finalOnDisk = SyncPresetStore.loadAll(from: fileURL)
        #expect(finalOnDisk.first?.isSchedulePaused == false)
    }

    @MainActor
    @Test("SidebarCellView.updateSubtitleText refreshes tooltip and accessibility value")
    func sidebarCellViewUpdateSubtitleTextRefreshesTooltipAndAccessibility() {
        let presetID = UUID()
        let node = SidebarNode(
            id: "synclet-\(presetID.uuidString)",
            kind: .synclet,
            title: "Docs Mirror",
            iconName: "arrow.triangle.2.circlepath",
            subtitle: nil,
            syncPresetID: presetID
        )
        let cell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        cell.configure(node: node, selected: false)
        #expect(cell.subtitleTextForTesting.isEmpty)
        #expect(cell.toolTip == nil)

        node.subtitle = "3/10"
        cell.updateSubtitleText("3/10")
        #expect(cell.subtitleTextForTesting == "3/10")
        #expect(cell.toolTip == nil)
        #expect((cell.accessibilityValue() as? String) == "3/10")

        node.subtitle = nil
        cell.updateSubtitleText(nil)
        #expect(cell.subtitleTextForTesting.isEmpty)
        #expect(cell.toolTip == nil)
        #expect(cell.accessibilityValue() == nil)

        let serverNode = SidebarNode(
            id: "server-\(UUID().uuidString)",
            kind: .server,
            title: "NAS",
            iconName: "externaldrive.connected.to.line.below",
            subtitle: "10.0.0.5"
        )
        let stackedCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        stackedCell.configure(node: serverNode, selected: false)
        serverNode.subtitle = "10.0.0.6"
        stackedCell.updateSubtitleText("10.0.0.6")
        #expect(stackedCell.subtitleTextForTesting == "10.0.0.6")
        #expect(stackedCell.toolTip == "NAS\n10.0.0.6")
        #expect((stackedCell.accessibilityValue() as? String) == "10.0.0.6")

        serverNode.subtitle = nil
        stackedCell.updateSubtitleText(nil)
        #expect(stackedCell.subtitleTextForTesting.isEmpty)
        #expect(stackedCell.toolTip == nil)
        #expect(stackedCell.accessibilityValue() == nil)
    }

    // MARK: - 7. Preset Confirmations, Typed Persistence Errors, and Unattended Remote Delete Warning

    @MainActor
    private final class PresetTestAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message, priority))
        }
    }

    @MainActor
    private final class PresetTestImmediateScheduler: AccessibilityAnnouncementScheduling {
        private final class NoopWork: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return NoopWork()
        }
    }

    @MainActor
    @Test("FolderSyncWindowController requires confirmation before overwriting a duplicate preset name")
    func folderSyncPresetOverwriteRequiresConfirmation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-preset-overwrite-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let leftDir = tempDir.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempDir.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let existing = SyncPreset(
            name: "Nightly Deploy",
            leftEndpoint: .local(path: leftDir.path),
            rightEndpoint: .local(path: rightDir.path),
            mode: .updateRight,
            schedule: .manual
        )
        #expect(SyncPresetStore.save(existing, to: fileURL))

        let prevPrompt = FolderSyncWindowController.savePresetPromptHandlerForTesting
        let prevConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer {
            FolderSyncWindowController.savePresetPromptHandlerForTesting = prevPrompt
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirm
        }

        let controller = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        defer {
            controller.cancelActiveOperation()
            controller.close()
        }
        controller.presetFileURL = fileURL
        var presetsChangedCount = 0
        controller.onPresetsChanged = { presetsChangedCount += 1 }

        FolderSyncWindowController.savePresetPromptHandlerForTesting = { _ in
            FolderSyncWindowController.SaveSyncPresetConfiguration(
                name: "Nightly Deploy",
                showInSidebar: true,
                schedule: .interval(minutes: 15),
                allowUnattendedRemoteDelete: false
            )
        }

        var capturedConfirm: (title: String, style: NSAlert.Style, isDestructive: Bool)?
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, style, isDestructive in
            capturedConfirm = (title, style, isDestructive)
            return false
        }

        let cancelledResult = await controller.triggerSavePresetForTesting()
        #expect(cancelledResult == false)
        #expect(capturedConfirm?.title.contains("Nightly Deploy") == true)
        #expect(capturedConfirm?.style == .warning)
        #expect(presetsChangedCount == 0)
        #expect(SyncPresetStore.loadAll(from: fileURL).first?.schedule == .manual)

        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        let confirmedResult = await controller.triggerSavePresetForTesting()
        #expect(confirmedResult == true)
        #expect(presetsChangedCount == 1)
        let saved = SyncPresetStore.loadAll(from: fileURL)
        #expect(saved.count == 1)
        #expect(saved[0].id == existing.id)
        #expect(saved[0].schedule == .interval(minutes: 15))
    }

    @MainActor
    @Test("FolderSyncWindowController requires destructive confirmation before deleting a preset")
    func folderSyncPresetDeleteRequiresDestructiveConfirmation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-preset-delete-confirm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let leftDir = tempDir.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempDir.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent("sync-presets.json")
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let existing = SyncPreset(
            name: "Staging Sync",
            leftEndpoint: .local(path: leftDir.path),
            rightEndpoint: .local(path: rightDir.path)
        )
        #expect(SyncPresetStore.save(existing, to: fileURL))

        let prevConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = prevConfirm }

        let poster = PresetTestAnnouncementPoster()
        let announcementService = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: PresetTestImmediateScheduler(),
            isLowPriorityEnabled: { true }
        )
        let controller = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        defer {
            controller.cancelActiveOperation()
            controller.close()
        }
        controller.announcementService = announcementService
        controller.presetFileURL = fileURL
        var presetsChangedCount = 0
        controller.onPresetsChanged = { presetsChangedCount += 1 }
        poster.posted.removeAll()

        var capturedConfirm: (title: String, style: NSAlert.Style, isDestructive: Bool)?
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, style, isDestructive in
            capturedConfirm = (title, style, isDestructive)
            return false
        }

        let cancelledResult = await controller.triggerDeletePresetForTesting()
        #expect(cancelledResult == false)
        #expect(capturedConfirm?.title.contains("Staging Sync") == true)
        #expect(capturedConfirm?.style == .warning)
        #expect(capturedConfirm?.isDestructive == true)
        #expect(controller.presetsForTesting.map(\.id) == [existing.id])
        #expect(presetsChangedCount == 0)
        #expect(poster.posted.isEmpty)

        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        let confirmedResult = await controller.triggerDeletePresetForTesting()
        #expect(confirmedResult == true)
        #expect(controller.presetsForTesting.isEmpty)
        #expect(SyncPresetStore.loadAll(from: fileURL).isEmpty)
        #expect(presetsChangedCount == 1)
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message.contains("Staging Sync") == true)
    }

    @MainActor
    @Test("Failed preset save rolls back cache, presents UserFacingErrorMapper alert, and announces high-priority failure")
    func folderSyncPresetSaveFailurePropagatesTypedError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-preset-save-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let leftDir = tempDir.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempDir.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)

        // Regular file blocking directory creation makes sync-presets.json deterministically unwritable
        let blockerFile = tempDir.appendingPathComponent("blocker")
        try Data("occupied".utf8).write(to: blockerFile)
        let unwritableURL = blockerFile.appendingPathComponent("sync-presets.json")
        defer { SyncPresetStore.clearCacheForTesting(for: unwritableURL) }

        // Direct actor call throws typed SyncPresetPersistenceError.writeFailed
        let probePreset = SyncPreset(
            name: "Unwritable Sync",
            leftEndpoint: .local(path: leftDir.path),
            rightEndpoint: .local(path: rightDir.path)
        )
        do {
            _ = try await SyncPresetPersistenceActor.shared.savePreset(probePreset, to: unwritableURL)
            Issue.record("Expected savePreset to throw SyncPresetPersistenceError.writeFailed")
        } catch let error as SyncPresetPersistenceError {
            if case .writeFailed = error {
                #expect(error.underlyingError != nil)
            } else {
                Issue.record("Unexpected SyncPresetPersistenceError case: \(error)")
            }
        }
        #expect(SyncPresetStore.cachedPresets(for: unwritableURL)?.isEmpty == true)

        let prevPrompt = FolderSyncWindowController.savePresetPromptHandlerForTesting
        let prevAlert = WindowSheetCoordinator.alertHandlerForTesting
        defer {
            FolderSyncWindowController.savePresetPromptHandlerForTesting = prevPrompt
            WindowSheetCoordinator.alertHandlerForTesting = prevAlert
        }

        let poster = PresetTestAnnouncementPoster()
        let announcementService = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: PresetTestImmediateScheduler(),
            isLowPriorityEnabled: { true }
        )
        let controller = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        defer {
            controller.cancelActiveOperation()
            controller.close()
        }
        controller.announcementService = announcementService
        controller.presetFileURL = unwritableURL
        var presetsChangedCount = 0
        controller.onPresetsChanged = { presetsChangedCount += 1 }
        poster.posted.removeAll()

        FolderSyncWindowController.savePresetPromptHandlerForTesting = { _ in
            FolderSyncWindowController.SaveSyncPresetConfiguration(name: "Broken Save")
        }
        var capturedAlert: (title: String, style: NSAlert.Style)?
        WindowSheetCoordinator.alertHandlerForTesting = { title, _, _, style in
            capturedAlert = (title, style)
            return .alertFirstButtonReturn
        }

        let saved = await controller.triggerSavePresetForTesting()
        for _ in 0..<20 where capturedAlert == nil {
            await Task.yield()
        }

        #expect(saved == false)
        #expect(presetsChangedCount == 0)
        #expect(controller.presetsForTesting.isEmpty)
        #expect(SyncPresetStore.cachedPresets(for: unwritableURL)?.isEmpty == true)
        #expect(capturedAlert?.style == .warning)
        #expect(capturedAlert?.title == GotooL10n.text("folderSync.preset.saveFailedTitle", defaultValue: "Could Not Save Preset"))
        #expect(poster.posted.last?.priority == .high)
        let savedSuccessText = String(
            format: GotooL10n.text("folderSync.preset.savedStatus", defaultValue: "Saved Synclet \"%@\""),
            "Broken Save"
        )
        #expect(!poster.posted.contains(where: { $0.message == savedSuccessText }))
    }

    @MainActor
    @Test("Failed preset delete rolls back cache without announcing success or calling onPresetsChanged")
    func folderSyncPresetDeleteFailureRollsBackWithoutFalseSuccess() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-preset-delete-fail-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? FileManager.default.removeItem(at: tempDir)
        }
        let leftDir = tempDir.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempDir.appendingPathComponent("right", isDirectory: true)
        let readonlyDir = tempDir.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: readonlyDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readonlyDir.path)
        }

        let fileURL = readonlyDir.appendingPathComponent("sync-presets.json")
        defer { SyncPresetStore.clearCacheForTesting(for: fileURL) }

        let existing = SyncPreset(
            name: "Protected Sync",
            leftEndpoint: .local(path: leftDir.path),
            rightEndpoint: .local(path: rightDir.path)
        )
        #expect(SyncPresetStore.save(existing, to: fileURL))

        let prevConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        let prevAlert = WindowSheetCoordinator.alertHandlerForTesting
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirm
            WindowSheetCoordinator.alertHandlerForTesting = prevAlert
        }

        let poster = PresetTestAnnouncementPoster()
        let announcementService = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: PresetTestImmediateScheduler(),
            isLowPriorityEnabled: { true }
        )
        let controller = FolderSyncWindowController(leftURL: leftDir, rightURL: rightDir)
        defer {
            controller.cancelActiveOperation()
            controller.close()
        }
        controller.announcementService = announcementService
        controller.presetFileURL = fileURL
        var presetsChangedCount = 0
        controller.onPresetsChanged = { presetsChangedCount += 1 }
        poster.posted.removeAll()

        // Make parent directory read-only so atomic write to sync-presets.json fails
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readonlyDir.path)

        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        var capturedAlert: (title: String, style: NSAlert.Style)?
        WindowSheetCoordinator.alertHandlerForTesting = { title, _, _, style in
            capturedAlert = (title, style)
            return .alertFirstButtonReturn
        }

        let deleted = await controller.triggerDeletePresetForTesting()
        for _ in 0..<20 where capturedAlert == nil {
            await Task.yield()
        }

        #expect(deleted == false)
        #expect(presetsChangedCount == 0)
        #expect(controller.presetsForTesting.map(\.id) == [existing.id])
        #expect(SyncPresetStore.cachedPresets(for: fileURL)?.map(\.id) == [existing.id])
        #expect(capturedAlert?.style == .warning)
        #expect(capturedAlert?.title == GotooL10n.text("folderSync.preset.deleteFailedTitle", defaultValue: "Could Not Delete Preset"))
        #expect(poster.posted.last?.priority == .high)
        let deletedSuccessText = String(
            format: GotooL10n.text("folderSync.preset.deleted", defaultValue: "Deleted sync preset \"%@\""),
            existing.name
        )
        #expect(!poster.posted.contains(where: { $0.message == deletedSuccessText }))
    }

    @MainActor
    @Test("SaveSyncPresetSheetController displays inline remote-delete warning while preserving OpticallyCenteredTextFieldCell invariants")
    func saveSyncPresetSheetDisplaysRemoteDeleteInlineWarning() throws {
        let initial = FolderSyncWindowController.SaveSyncPresetConfiguration(
            name: "Scheduled Deploy",
            showInSidebar: true,
            schedule: .interval(minutes: 15),
            allowUnattendedRemoteDelete: false
        )
        let sheet = SaveSyncPresetSheetController(initial: initial)
        defer {
            sheet.close()
            sheet.window?.orderOut(nil)
        }
        let content = try #require(sheet.window?.contentView)
        content.layoutSubtreeIfNeeded()

        #expect(!sheet.allowRemoteDeleteWarningLabel.isHidden)
        #expect(!sheet.allowRemoteDeleteWarningLabel.stringValue.isEmpty)
        #expect(sheet.allowRemoteDeleteWarningLabel.maximumNumberOfLines == 0)
        #expect(sheet.allowRemoteDeleteSwitch.accessibilityHelp() == sheet.allowRemoteDeleteWarningLabel.stringValue)

        // Positioned cleanly between allowRemoteDeleteSwitch and footer buttons without clipping
        #expect(sheet.allowRemoteDeleteSwitch.frame.minY >= sheet.allowRemoteDeleteWarningLabel.frame.maxY)
        #expect(sheet.allowRemoteDeleteWarningLabel.frame.minY >= sheet.saveButton.frame.maxY)
        #expect(sheet.allowRemoteDeleteWarningLabel.frame.maxX <= content.bounds.width + 0.5)

        // Preserves OpticallyCenteredTextFieldCell row alignment
        #expect(sheet.scheduleLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.pinSidebarLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.allowRemoteDeleteLabel.cell is OpticallyCenteredTextFieldCell)
        #expect(sheet.allowRemoteDeleteLabel.frame.minY == sheet.allowRemoteDeleteSwitch.frame.minY)
        #expect(sheet.allowRemoteDeleteLabel.frame.height == sheet.allowRemoteDeleteSwitch.frame.height)

        // Toggling switch on emphasizes the warning in theme.warning
        sheet.allowRemoteDeleteSwitch.isOn = true
        sheet.allowRemoteDeleteSwitch.onToggle?(true)
        #expect(sheet.allowRemoteDeleteWarningLabel.textColor == AppState.shared.resolvedTheme.warning)
    }
}
