import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("ProgressiveDisclosureDefaultsTests")
struct ProgressiveDisclosureDefaultsTests {

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        var count: Int {
            lock.withLock { value }
        }

        func increment() {
            lock.withLock { value += 1 }
        }
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Fresh install UserSettings defaults expand all three columns and disable DevOps probes, auto-stash, and hover menus")
    func freshInstallDefaultsAndRoundTrip() throws {
        let dir = try makeTempDir("gotoo-fresh-defaults")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingSettingsURL = dir.appendingPathComponent("settings.json")
        let fresh = SettingsStore.load(from: missingSettingsURL)
        #expect(fresh.showTailscaleInSidebar == false)
        #expect(fresh.showSSHConfigHosts == false)
        #expect(fresh.showSidebar == true)
        #expect(fresh.sidebarCompactRail == false)
        #expect(fresh.showPreview == true)
        #expect(fresh.previewCompactWidth == false)
        #expect(fresh.autoStashNewItems == false)
        #expect(fresh.hoverBarMenusEnabled == false)

        // Persisting a fresh install and reloading retains all defaults
        #expect(SettingsStore.save(fresh, to: missingSettingsURL) == true)
        let reloaded = SettingsStore.load(from: missingSettingsURL)
        #expect(reloaded.showTailscaleInSidebar == false)
        #expect(reloaded.showSSHConfigHosts == false)
        #expect(reloaded.showSidebar == true)
        #expect(reloaded.sidebarCompactRail == false)
        #expect(reloaded.showPreview == true)
        #expect(reloaded.previewCompactWidth == false)
        #expect(reloaded.autoStashNewItems == false)
        #expect(reloaded.hoverBarMenusEnabled == false)
    }

    @Test("Pre-existing settings.json without new keys retains previous enabled defaults without data loss")
    func preExistingSettingsBackwardCompatibility() throws {
        let dir = try makeTempDir("gotoo-legacy-settings")
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyURL = dir.appendingPathComponent("settings.json")
        let legacyJSON = Data(#"{"themePreset":"北境蓝灰","showHiddenFiles":true}"#.utf8)
        try legacyJSON.write(to: legacyURL)

        let decoded = SettingsStore.load(from: legacyURL)
        #expect(decoded.showHiddenFiles == true)
        #expect(decoded.showTailscaleInSidebar == true)
        #expect(decoded.showSSHConfigHosts == true)
        #expect(decoded.showPreview == true)
        #expect(decoded.autoStashNewItems == true)
        #expect(decoded.hoverBarMenusEnabled == true)
    }

    @MainActor
    @Test("Fresh install AppState omits empty workspace, cloud, remote server, and Tailscale sections")
    func freshInstallHidesEmptySidebarSectionsAndTSStatus() throws {
        let dir = try makeTempDir("gotoo-fresh-sidebar")
        defer { try? FileManager.default.removeItem(at: dir) }

        var initial = UserSettings()
        initial.showCloudLocations = false
        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let sectionIDs = Set(state.sidebarNodes.map(\.id))
        #expect(sectionIDs.contains("sec-fav"))
        #expect(sectionIDs.contains("sec-vol"))
        #expect(sectionIDs.contains("sec-tag"))
        #expect(!sectionIDs.contains("sec-ws"))
        #expect(!sectionIDs.contains("sec-cloud"))
        #expect(!sectionIDs.contains("sec-srv"))
        #expect(!sectionIDs.contains("sec-tailscale"))

        let allChildIDs = state.sidebarNodes.flatMap(\.children).map(\.id)
        #expect(!allChildIDs.contains("ts-status"))
    }

    @MainActor
    @Test("Startup and refreshTailscaleAndSSHAsync skip Tailscale and SSH probes unless explicitly enabled")
    func startupSkipsRemoteProbesUntilEnabled() async throws {
        let dir = try makeTempDir("gotoo-probe-gate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let tailscaleCalls = AtomicCounter()
        let sshCalls = AtomicCounter()
        state.tailscaleStatusFetcherForTesting = {
            tailscaleCalls.increment()
            return TailscaleStatusSnapshot(
                state: .stopped,
                source: .systemCLI,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: []
            )
        }
        state.sshConfigLoaderForTesting = {
            sshCalls.increment()
            return [SSHConfigHostEntry(alias: "prod", hostName: "10.0.0.10", user: "ops", port: 22)]
        }

        state.refreshTailscaleAndSSHAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(tailscaleCalls.count == 0)
        #expect(sshCalls.count == 0)
        #expect(state.isRefreshingTailscale == false)

        // Enabling only SSH hosts runs SSH config load without Tailscale CLI probe
        state.activateSidebarIntegration(.remoteServer)
        try await Task.sleep(for: .milliseconds(120))
        #expect(sshCalls.count == 1)
        #expect(tailscaleCalls.count == 0)
        #expect(state.settings.showRemoteLocations == true)
        #expect(state.settings.showSSHConfigHosts == true)

        // Enabling Tailscale runs Tailscale fetch on demand and persists settings.json
        state.activateSidebarIntegration(.tailscale)
        try await Task.sleep(for: .milliseconds(120))
        #expect(tailscaleCalls.count == 1)
        #expect(state.settings.showTailscaleInSidebar == true)

        state.flushPendingSettingsSaveSync()
        let persisted = SettingsStore.load(from: dir.appendingPathComponent("settings.json"))
        #expect(persisted.showRemoteLocations == true)
        #expect(persisted.showSSHConfigHosts == true)
        #expect(persisted.showTailscaleInSidebar == true)
    }

    @MainActor
    @Test("SidebarView footer menu meets target size, exposes all 4 integrations, and activates on demand")
    func sidebarFooterMenuActivatesIntegrationsAndOpensSheets() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-footer-menu")
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(
            settingsURL: settingsURL,
            initialSettings: UserSettings(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )
        let tailscaleCalls = AtomicCounter()
        let sshCalls = AtomicCounter()
        state.tailscaleStatusFetcherForTesting = {
            tailscaleCalls.increment()
            return .empty
        }
        state.sshConfigLoaderForTesting = {
            sshCalls.increment()
            return []
        }

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarDefaultWidth, height: 480))
        sidebar.layoutSubtreeIfNeeded()

        let searchFrame = sidebar.searchTriggerButtonForTesting.frame
        let addFrame = sidebar.addIntegrationButtonForTesting.frame
        #expect(addFrame.width >= 24)
        #expect(addFrame.height >= 24)
        #expect(!addFrame.intersects(searchFrame))

        let menu = sidebar.buildAddIntegrationMenuForTesting()
        #expect(menu.items.count == 4)

        var workspaceOpened = 0
        var cloudOpened = 0
        var serverOpened = 0
        var tailscaleOpened = 0
        sidebar.onSaveWorkspace = { workspaceOpened += 1 }
        sidebar.onAddCloudDrive = { cloudOpened += 1 }
        sidebar.onAddServer = { serverOpened += 1 }
        sidebar.onOpenTailscaleSettings = { tailscaleOpened += 1 }

        sidebar.activateFooterIntegration(.workspace, in: state)
        sidebar.activateFooterIntegration(.cloudDrive, in: state)
        sidebar.activateFooterIntegration(.remoteServer, in: state)
        try await Task.sleep(for: .milliseconds(120))
        sidebar.activateFooterIntegration(.tailscale, in: state)
        try await Task.sleep(for: .milliseconds(120))

        #expect(workspaceOpened == 1)
        #expect(cloudOpened == 1)
        #expect(serverOpened == 1)
        #expect(tailscaleOpened == 1)
        #expect(sshCalls.count >= 1)
        #expect(tailscaleCalls.count >= 1)

        state.flushPendingSettingsSaveSync()
        let saved = SettingsStore.load(from: settingsURL)
        #expect(saved.showCloudLocations == true)
        #expect(saved.showRemoteLocations == true)
        #expect(saved.showSSHConfigHosts == true)
        #expect(saved.showTailscaleInSidebar == true)
    }

    @MainActor
    @Test("MainWindowController expands three columns while keeping hover menus click-only and auto-stash inactive on fresh launch")
    func mainWindowFreshLaunchRespectsProgressiveDefaults() {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        state.updateSettings {
            $0 = UserSettings()
        }

        let controller = MainWindowController()
        let isolatedAutoStash = AutoStashService(stabilityDelay: 0.05, maxStabilityChecks: 10, fallbackPollInterval: nil)
        controller.autoStashService = isolatedAutoStash
        controller.previewPanel.disableLiveQuickLookView = true

        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        controller.syncAutoStashService(forceStartInTests: true)
        if let win = controller.window {
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: win))
        }

        #expect(controller.sidebarView.isHidden == false)
        #expect(controller.rightPanelContainer.isHidden == false)
        #expect(controller.currentSidebarColumnState == .optimal)
        #expect(controller.currentRightPanelColumnState == .optimal)
        #expect(controller.toolbarView.hoverMenusEnabled == false)
        #expect(controller.statusBar.hoverMenusEnabled == false)
        #expect(isolatedAutoStash.isEnabled == false)
        #expect(isolatedAutoStash.watchedDirectories.isEmpty)
        #expect(isolatedAutoStash.ensureWatchersCallCountForTesting == 0)
    }
}
