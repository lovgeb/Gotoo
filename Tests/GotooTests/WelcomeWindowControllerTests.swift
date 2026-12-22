import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Welcome Window & First-Run Onboarding Tests", .serialized)
struct WelcomeWindowControllerTests {

    private final class MockDefaultFileManagerBackend: DefaultFileManagerBackend, @unchecked Sendable {
        var globalFileViewer: String?
        var folderHandlerURL: URL?
        var gotooAppURL: URL?
        var folderHandlerError: String?

        init(
            globalFileViewer: String? = nil,
            folderHandlerURL: URL? = DefaultFileManagerService.finderAppURL,
            gotooAppURL: URL? = URL(fileURLWithPath: "/Applications/Gotoo.app"),
            folderHandlerError: String? = nil
        ) {
            self.globalFileViewer = globalFileViewer
            self.folderHandlerURL = folderHandlerURL
            self.gotooAppURL = gotooAppURL
            self.folderHandlerError = folderHandlerError
        }

        func readGlobalFileViewer() -> String? { globalFileViewer }

        func writeGlobalFileViewer(_ bundleID: String?) -> Bool {
            globalFileViewer = bundleID
            return true
        }

        func currentFolderHandlerURL() -> URL? { folderHandlerURL }

        func setFolderHandler(appURL: URL) async -> String? {
            if let folderHandlerError {
                return folderHandlerError
            }
            folderHandlerURL = appURL
            return nil
        }

        func resolveGotooAppURL() -> URL? { gotooAppURL }

        func appDisplayName(forBundleID bundleID: String) -> String? {
            if bundleID == DefaultFileManagerService.gotooBundleID { return "Gotoo" }
            if bundleID == DefaultFileManagerService.finderBundleID { return "Finder" }
            return bundleID
        }

        func appDisplayName(forAppURL url: URL) -> String? {
            url.deletingPathExtension().lastPathComponent
        }

        func appBundleIdentifier(forAppURL url: URL) -> String? {
            if url.path.contains("Gotoo.app") {
                return DefaultFileManagerService.gotooBundleID
            }
            return DefaultFileManagerService.finderBundleID
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-welcome-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Auto-presentation gating respects onboarding completion, GOTOO_SNAPSHOT, and settings recovery")
    @MainActor
    func autoPresentationGating() {
        #expect(
            AppDelegate.shouldAutoPresentWelcomeWindow(
                hasCompletedOnboarding: false,
                snapshotEnvironmentValue: nil,
                didPresentSettingsRecovery: false
            ) == true
        )
        #expect(
            AppDelegate.shouldAutoPresentWelcomeWindow(
                hasCompletedOnboarding: true,
                snapshotEnvironmentValue: nil,
                didPresentSettingsRecovery: false
            ) == false
        )
        #expect(
            AppDelegate.shouldAutoPresentWelcomeWindow(
                hasCompletedOnboarding: false,
                snapshotEnvironmentValue: "/tmp/snap",
                didPresentSettingsRecovery: false
            ) == false
        )
        #expect(
            AppDelegate.shouldAutoPresentWelcomeWindow(
                hasCompletedOnboarding: false,
                snapshotEnvironmentValue: "",
                didPresentSettingsRecovery: false
            ) == false
        )
        #expect(
            AppDelegate.shouldAutoPresentWelcomeWindow(
                hasCompletedOnboarding: false,
                snapshotEnvironmentValue: nil,
                didPresentSettingsRecovery: true
            ) == false
        )
    }

    @Test("Full Disk Access card updates live on didBecomeActiveNotification and uses plain language")
    @MainActor
    func fullDiskAccessLiveRefreshAndPlainLanguage() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        var granted = false
        var openedSettingsCount = 0

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { granted },
            openFullDiskAccessSettingsAction: {
                openedSettingsCount += 1
                return true
            },
            localRuntimeDetector: { [:] }
        )
        defer { controller.close() }

        #expect(controller.isFullDiskAccessGrantedForTesting == false)
        #expect(
            controller.fullDiskAccessBadgeTextForTesting
                == GotooL10n.text("welcome.fda.status.notGranted", defaultValue: "Not Granted")
        )

        let enCopy = GotooL10n.text("welcome.fda.description", localeIdentifier: "en")
        let zhCopy = GotooL10n.text("welcome.fda.description", localeIdentifier: "zh-Hans")
        for copy in [controller.fullDiskAccessDescriptionForTesting, enCopy, zhCopy] {
            let lower = copy.lowercased()
            #expect(!lower.contains("ad-hoc"))
            #expect(!lower.contains("signature"))
            #expect(!copy.contains("签名"))
        }

        controller.triggerOpenFullDiskAccessSettingsForTesting()
        #expect(openedSettingsCount == 1)

        granted = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(nanoseconds: 20_000_000)

        #expect(controller.isFullDiskAccessGrantedForTesting == true)
        #expect(
            controller.fullDiskAccessBadgeTextForTesting
                == GotooL10n.text("welcome.fda.status.granted", defaultValue: "Granted")
        )
    }

    @Test("Shortcut preset toggle updates AppState and menu key equivalents immediately")
    @MainActor
    func shortcutPresetToggleUpdatesStateAndMenu() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] }
        )
        defer { controller.close() }

        #expect(state.settings.shortcutPreset == .gotooDefault)

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        controller.selectShortcutPresetForTesting(.finderCompatible)
        #expect(state.settings.shortcutPreset == .finderCompatible)

        delegate.applyShortcuts(from: state.settings)

        let editTitle = GotooL10n.text("menu.edit", defaultValue: "Edit")
        let editMenu = try #require(mainMenu.items.first(where: { $0.submenu?.title == editTitle })?.submenu)
        let duplicateTitle = GotooL10n.text("menu.edit.duplicate", defaultValue: "Duplicate")
        let duplicateItem = try #require(editMenu.items.first(where: { $0.title == duplicateTitle }))
        #expect(duplicateItem.keyEquivalent == "d")
        #expect(duplicateItem.keyEquivalentModifierMask == [.command])
    }

    @Test("Default File Manager card surfaces missing /Applications error and updates inline on success")
    @MainActor
    func defaultFileManagerMissingAppAndSuccess() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)

        let missingBackend = MockDefaultFileManagerBackend(gotooAppURL: nil)
        let missingController = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: missingBackend),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] }
        )
        defer { missingController.close() }

        await missingController.triggerSetDefaultFileManagerForTesting()
        let feedback = try #require(missingController.defaultFileManagerFeedbackTextForTesting)
        #expect(feedback.contains("/Applications"))

        let okBackend = MockDefaultFileManagerBackend()
        let okController = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: okBackend),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] }
        )
        defer { okController.close() }

        await okController.triggerSetDefaultFileManagerForTesting()
        #expect(
            okController.defaultFileManagerStatusTextForTesting
                == GotooL10n.text("welcome.defaultFM.status.active", defaultValue: "Active")
        )
    }

    @Test("Local AI readiness card reflects running, installed, and notInstalled states and opens AI settings")
    @MainActor
    func localAIReadinessDetectionAndOpenPreferences() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        var openedAIPrefs = false

        let mockStatuses: [LocalModelRuntimeKind: LocalRuntimeStatus] = [
            .ollama: LocalRuntimeStatus(
                runtime: .ollama,
                installState: .running,
                endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                discoveredModels: ["qwen2.5:7b"]
            ),
            .lmStudio: LocalRuntimeStatus(
                runtime: .lmStudio,
                installState: .installedStopped,
                endpointURL: LocalModelRuntimeKind.lmStudio.defaultBaseURL
            ),
            .mlx: LocalRuntimeStatus(
                runtime: .mlx,
                installState: .notInstalled,
                endpointURL: LocalModelRuntimeKind.mlx.defaultBaseURL
            ),
        ]

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { mockStatuses },
            onOpenAIPreferences: { openedAIPrefs = true }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()

        #expect(controller.localRuntimeStatusesForTesting[.ollama]?.installState == .running)
        #expect(controller.localRuntimeStatusesForTesting[.lmStudio]?.installState == .installedStopped)
        #expect(controller.localRuntimeStatusesForTesting[.mlx]?.installState == .notInstalled)

        controller.triggerOpenAIPreferencesForTesting()
        #expect(openedAIPrefs == true)
    }

    @Test("Dismissing via Skip, Get Started, or closing persists hasCompletedPermissionOnboarding = true")
    @MainActor
    func dismissalPersistsOnboardingFlag() throws {
        for mode in ["skip", "getStarted", "close"] {
            let tempDir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let settingsURL = tempDir.appendingPathComponent("settings.json")
            let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
            #expect(state.settings.hasCompletedPermissionOnboarding == false)

            let controller = WelcomeWindowController(
                state: state,
                defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
                fullDiskAccessChecker: { true },
                openFullDiskAccessSettingsAction: { true },
                localRuntimeDetector: { [:] }
            )

            switch mode {
            case "skip":
                controller.triggerSkipForTesting()
            case "getStarted":
                controller.triggerGetStartedForTesting()
            default:
                controller.close()
            }

            #expect(state.settings.hasCompletedPermissionOnboarding == true)
            let reloaded = SettingsStore.load(from: settingsURL)
            #expect(reloaded.hasCompletedPermissionOnboarding == true)
        }
    }

    @Test("Help menu exposes Setup Guide item to reopen the Welcome window")
    @MainActor
    func helpMenuContainsSetupGuideItem() throws {
        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let helpTitle = GotooL10n.text("menu.help.title", defaultValue: "Help")
        let helpMenu = try #require(mainMenu.items.first(where: { $0.submenu?.title == helpTitle })?.submenu)
        let setupGuideTitle = GotooL10n.text("menu.help.setupGuide", defaultValue: "Setup Guide…")
        let setupGuideItem = try #require(helpMenu.items.first(where: { $0.title == setupGuideTitle }))
        #expect(setupGuideItem.action != nil)
        #expect(delegate.validateMenuItem(setupGuideItem) == true)
    }
}
