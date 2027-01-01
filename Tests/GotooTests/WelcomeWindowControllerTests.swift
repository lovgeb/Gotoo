import AppKit
import Foundation
import Testing
import os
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
        try await Task.sleep(for: .milliseconds(20))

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
            state.flushPendingSettingsSaveSync()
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

    // MARK: - Accessibility Regression Tests

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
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
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    @MainActor
    private final class ManualAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    private func makeAnnouncementHarness(
        lowPriorityEnabled: Bool = true
    ) -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
        scheduler: ManualAnnouncementScheduler
    ) {
        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let scheduler = ManualAnnouncementScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { lowPriorityEnabled }
        )
        return (service, poster, scheduler)
    }

    @Test("Welcome badges use GotooStatusBadge and meet WCAG 4.5:1 (default) and 7.0:1 (Increased Contrast) in Classic Light and Dark")
    @MainActor
    func statusBadgesMeetWCAGContrastAndGuardrail5() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        var granted = false
        let partialBackend = MockDefaultFileManagerBackend(
            globalFileViewer: DefaultFileManagerService.gotooBundleID,
            folderHandlerURL: DefaultFileManagerService.finderAppURL
        )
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
            defaultFileManagerService: DefaultFileManagerService(backend: partialBackend),
            fullDiskAccessChecker: { granted },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { mockStatuses }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()

        func verifyBadges(_ badges: [GotooStatusBadge], context: String) {
            for isDark in [false, true] {
                let defaultTheme = ResolvedTheme.resolve(preset: .classic, isDark: isDark, increasedContrast: false)
                let hcTheme = ResolvedTheme.resolve(preset: .classic, isDark: isDark, increasedContrast: true)
                let modeLabel = "\(context) classic-\(isDark ? "dark" : "light")"

                for badge in badges {
                    #expect(badge.badgeStyle == .compact)
                    #expect(badge.hostSurface == .surfaceRaised)
                    #expect(badge.showsDefaultHairline == false)
                    #expect(badge.cornerRadiusOverride == 5)

                    let defColors = badge.resolvedColors(for: defaultTheme)
                    let defBg = defColors.background.composited(over: defaultTheme.surfaceRaised)
                    #expect(
                        defColors.foreground.wcagContrastRatio(over: defBg) >= 4.5,
                        "Default contrast < 4.5 (\(modeLabel), \(badge.text))"
                    )
                    #expect(defColors.border == nil && defColors.borderWidth == 0)

                    let hcColors = badge.resolvedColors(for: hcTheme)
                    let hcBg = hcColors.background.composited(over: hcTheme.surfaceRaised)
                    #expect(
                        hcColors.foreground.wcagContrastRatio(over: hcBg) >= 7.0,
                        "Increased contrast < 7.0 (\(modeLabel), \(badge.text))"
                    )
                    #expect(hcColors.borderWidth == DesignTokens.strokeRegular)
                }
            }
        }

        // Initial states: FDA notGranted (.warning), FM partial (.warning), AI running/installed/notInstalled
        let initialBadges =
            [controller.fdaBadgeForTesting, controller.defaultFMBadgeForTesting]
            + Array(controller.localRuntimeBadgesForTesting.values)
        #expect(controller.fdaBadgeForTesting.semanticTone == .warning)
        #expect(controller.defaultFMBadgeForTesting.semanticTone == .warning)
        #expect(controller.localRuntimeBadgesForTesting[.ollama]?.semanticTone == .success)
        #expect(controller.localRuntimeBadgesForTesting[.lmStudio]?.semanticTone == .accent)
        #expect(controller.localRuntimeBadgesForTesting[.mlx]?.semanticTone == .neutralSecondary)
        verifyBadges(initialBadges, context: "initial")

        // Transition FDA -> granted (.success) and FM -> active (.success)
        granted = true
        controller.refreshLiveStatus()
        await controller.triggerSetDefaultFileManagerForTesting()
        #expect(controller.fdaBadgeForTesting.semanticTone == .success)
        #expect(controller.defaultFMBadgeForTesting.semanticTone == .success)
        verifyBadges([controller.fdaBadgeForTesting, controller.defaultFMBadgeForTesting], context: "granted-active")
    }

    @Test("Welcome live status changes post WCAG 4.1.3 announcements with appropriate priorities and suppression")
    @MainActor
    func liveStatusUpdatesPostAccessibilityAnnouncements() async throws {
        #expect(AccessibilityAnnouncementChannel.welcome.defaultDebounceInterval == 0.15)

        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let harness = makeAnnouncementHarness(lowPriorityEnabled: true)
        var granted = false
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
        ]

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { granted },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { mockStatuses },
            announcementService: harness.service,
            mcpClientDetector: { [] }
        )
        defer { controller.close() }

        // 1. Local AI and MCP detection summaries coalesce at .low priority after 0.15s debounce
        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        #expect(harness.poster.posted.isEmpty)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.priority == .low)

        // 2. didBecomeActiveNotification with unchanged FDA suppresses chatter
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)

        // 3. didBecomeActiveNotification with FDA transition posts .medium announcement
        granted = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 2)
        #expect(harness.poster.posted.last?.priority == .medium)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("welcome.a11y.fdaGranted", defaultValue: "Full Disk Access granted.")
        )

        // 4. Default File Manager success posts .medium announcement
        await controller.triggerSetDefaultFileManagerForTesting()
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 3)
        #expect(harness.poster.posted.last?.priority == .medium)

        // 5. Default File Manager error posts .high immediately (bypasses debounce)
        let errorHarness = makeAnnouncementHarness(lowPriorityEnabled: false)
        let missingController = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(
                backend: MockDefaultFileManagerBackend(gotooAppURL: nil)
            ),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            announcementService: errorHarness.service
        )
        defer { missingController.close() }

        await missingController.waitForLocalRuntimeDetectionForTesting()
        errorHarness.scheduler.advance(by: 0.20)
        #expect(errorHarness.poster.posted.isEmpty)

        await missingController.triggerSetDefaultFileManagerForTesting()
        #expect(errorHarness.poster.posted.count == 1)
        #expect(errorHarness.poster.posted.last?.priority == .high)
    }

    @Test("Welcome window starts focus on fdaOpenSettingsButton and rebuilds key view loop when setDefaultFMButton disables")
    @MainActor
    func initialFocusAndDynamicKeyViewLoopOrder() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { false },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] }
        )
        defer { controller.close() }

        let window = try #require(controller.window)
        let fdaButton = controller.fdaOpenSettingsButtonForTesting
        let setDefaultButton = controller.setDefaultFMButtonForTesting
        let openAIButton = controller.openAIPrefsButtonForTesting

        #expect(controller.preferredInitialFirstResponder() === fdaButton)
        #expect(window.initialFirstResponder === fdaButton)

        let initialLoop = controller.rebuildKeyViewLoop()
        let initialContainsSetDefault = initialLoop.contains(where: { $0 === setDefaultButton })
        #expect(initialContainsSetDefault == true)
        #expect(initialLoop.first === fdaButton)

        // Focus setDefaultFMButton, then complete registration so it disables
        _ = window.makeFirstResponder(setDefaultButton)
        await controller.triggerSetDefaultFileManagerForTesting()

        #expect(setDefaultButton.isEnabled == false)
        #expect(window.firstResponder !== setDefaultButton)

        // Verify nextKeyView chain was automatically rebuilt and skips the disabled button
        var visited: [NSView] = []
        var cursor: NSView? = fdaButton
        while let current = cursor, !visited.contains(where: { $0 === current }) {
            visited.append(current)
            cursor = current.nextKeyView
        }
        let chainContainsSetDefault = visited.contains(where: { $0 === setDefaultButton })
        let chainContainsOpenAI = visited.contains(where: { $0 === openAIButton })
        #expect(chainContainsSetDefault == false)
        #expect(chainContainsOpenAI == true)
    }

    @Test("Welcome MCP rows announce detection and mutations, restore focus deterministically, expose badge labels, and reflow at 200% scale")
    @MainActor
    func mcpRowsFocusAnnouncementsLabelsAnd200PercentScaleLayout() async throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let prevScale = DesignTokens.activeTextScale
        let tempDir = try makeTempDir()
        defer {
            AppState.shared.applyTextScale(prevScale)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            try? FileManager.default.removeItem(at: tempDir)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let staleBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let cursorStatus = SystemIntegrationService.MCPClientStatus(
            client: .cursor,
            state: .pathOutdated,
            configURL: SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: tempDir),
            configFileExists: true,
            configuredCommand: staleBinary,
            configuredArgs: ["--mcp-stdio"],
            expectedCommand: appBinary
        )
        let codexStatus = SystemIntegrationService.MCPClientStatus(
            client: .codex,
            state: .installed,
            configURL: SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: tempDir),
            configFileExists: false,
            configuredCommand: nil,
            configuredArgs: [],
            expectedCommand: appBinary
        )

        let shouldFailMutation = OSAllocatedUnfairLock(initialState: false)
        let harness = makeAnnouncementHarness(lowPriorityEnabled: true)
        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            announcementService: harness.service,
            mcpClientDetector: { [cursorStatus, codexStatus] },
            mcpClientInstaller: { client, action in
                if shouldFailMutation.withLock({ $0 }) {
                    throw NSError(
                        domain: "MCPTestError",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Disk full"]
                    )
                }
                let updated = SystemIntegrationService.MCPClientStatus(
                    client: client,
                    state: .connected,
                    configURL: SystemIntegrationService.mcpConfigFileURL(for: client, homeDirectory: tempDir),
                    configFileExists: true,
                    configuredCommand: appBinary,
                    configuredArgs: ["--mcp-stdio"],
                    expectedCommand: appBinary
                )
                return SystemIntegrationService.MCPConfigMutationResult(
                    client: client,
                    action: action,
                    configURL: updated.configURL,
                    backupURL: nil,
                    updatedStatus: updated
                )
            }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        harness.scheduler.advance(by: 0.20)

        let detectedAnnouncementPosted = harness.poster.posted.contains(where: { $0.priority == .low && $0.message.contains("2") })
        #expect(detectedAnnouncementPosted)

        // Verify client-scoped badge accessibilityLabel values
        for row in controller.mcpClientRowsForTesting {
            let badgeLabel = try #require(row.statusBadge.accessibilityLabel())
            #expect(badgeLabel.contains(row.client.displayName))
            #expect(badgeLabel.contains(row.statusBadge.text))
        }

        // Verify non-overlapping, non-clipping frames at 100% and 200% text scale
        let cardPad: CGFloat = 14
        for scale in [1.0, 2.0] {
            AppState.shared.applyTextScale(scale)
            controller.applyTextScale()
            let innerW = controller.mcpCardForTesting.bounds.width - cardPad * 2
            #expect(controller.openMCPPrefsButtonForTesting.frame.width <= innerW + 0.5)

            for row in controller.mcpClientRowsForTesting {
                var rects: [NSRect] = [row.titleLabel.frame, row.statusBadge.frame]
                for btn in row.actionButtons where !btn.isHidden {
                    rects.append(btn.frame)
                }
                for rect in rects {
                    #expect(rect.minX >= -0.5)
                    #expect(rect.maxX <= row.bounds.width + 0.5)
                    #expect(rect.minY >= -1.0)
                    #expect(rect.maxY <= row.bounds.height + 1.0)
                }
                for i in 0..<rects.count {
                    for j in (i + 1)..<rects.count {
                        #expect(!rects[i].intersects(rects[j]), "Overlap at \(scale)x in Welcome row \(row.client): \(rects[i]) vs \(rects[j])")
                    }
                }
            }
        }
        AppState.shared.applyTextScale(1.0)
        controller.applyTextScale()

        // Verify focus restoration + VoiceOver announcements on mutation success & failure
        let win = try #require(controller.window)
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        // 1. Mutation failure keeps focus on same client action button and announces .high immediately
        shouldFailMutation.withLock { $0 = true }
        let cursorBtn = try #require(controller.mcpClientActionButtonsForTesting[.cursor])
        _ = win.makeFirstResponder(cursorBtn)
        await controller.triggerConnectMCPClientForTesting(.cursor, action: .updatePath)
        #expect(win.firstResponder === controller.mcpClientActionButtonsForTesting[.cursor])
        #expect(harness.poster.posted.last?.priority == .high)
        #expect(harness.poster.posted.last?.message.contains("Cursor") == true)

        // 2. Mutation success on first client (.cursor) moves focus to next client (.codex) and announces .medium
        shouldFailMutation.withLock { $0 = false }
        let postedBeforeCursorSuccess = harness.poster.posted.count
        await controller.triggerConnectMCPClientForTesting(.cursor, action: .updatePath)
        #expect(win.firstResponder === controller.mcpClientActionButtonsForTesting[.codex])
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == postedBeforeCursorSuccess + 1)
        #expect(harness.poster.posted.last?.priority == .medium)
        #expect(harness.poster.posted.last?.message.contains("Cursor") == true)

        // 3. Mutation success on last client (.codex) moves focus to openMCPPrefsButton
        await controller.triggerConnectMCPClientForTesting(.codex, action: .install)
        #expect(win.firstResponder === controller.openMCPPrefsButtonForTesting)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.last?.priority == .medium)
        #expect(harness.poster.posted.last?.message.contains("Codex") == true)
    }

    @Test("Remote Servers card detects bookmark stores asynchronously, preloads detected URL, and refreshes saved count badge on import")
    @MainActor
    func remoteServersCardDetectsSourcesPreloadsImportAndRefreshesBadge() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let fzURL = tempDir.appendingPathComponent("sitemanager.xml")
        let duckURL = tempDir.appendingPathComponent("Bookmarks", isDirectory: true)
        let sshURL = tempDir.appendingPathComponent("config")

        let mockSources: [DetectedBookmarkSource] = [
            DetectedBookmarkSource(format: .fileZilla, url: fzURL, displayPath: "~/.config/filezilla/sitemanager.xml"),
            DetectedBookmarkSource(
                format: .cyberduck,
                url: duckURL,
                displayPath: "~/Library/Application Support/Cyberduck/Bookmarks",
                estimatedItemCount: 3
            ),
            DetectedBookmarkSource(format: .sshConfig, url: sshURL, displayPath: "~/.ssh/config"),
        ]

        var openedURLs: [URL?] = []
        var capturedCompletion: (@MainActor (BookmarkImportPlanResult) -> Void)?

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { mockSources },
            onOpenBookmarkImport: { url, onCompleted in
                openedURLs.append(url)
                capturedCompletion = onCompleted
            }
        )
        defer { controller.close() }

        await controller.waitForBookmarkSourceDetectionForTesting()

        #expect(controller.detectedBookmarkSourcesForTesting.count == 3)
        #expect(controller.bookmarkSourceButtonsForTesting[.fileZilla] != nil)
        #expect(controller.bookmarkSourceButtonsForTesting[.cyberduck] != nil)
        #expect(controller.bookmarkSourceButtonsForTesting[.sshConfig] != nil)
        #expect(controller.importBookmarksButtonForTesting.isEnabled == true)
        #expect(
            controller.bookmarkCountBadgeForTesting.text
                == GotooL10n.text("welcome.bookmarks.noneSavedBadge", defaultValue: "0 Saved")
        )

        // Clicking Import on a detected row passes its URL to the opener
        controller.triggerImportDetectedSourceForTesting(.fileZilla)
        #expect(openedURLs.count == 1)
        #expect(openedURLs[0] == fzURL.standardizedFileURL)

        // Clicking manual Import Bookmarks passes nil
        controller.triggerManualBookmarkImportForTesting()
        #expect(openedURLs.count == 2)
        #expect(openedURLs[1] == nil)

        // Completing import updates savedServers and refreshes the saved-server count badge
        let importedCandidate = ImportedServerCandidate(
            config: ServerConnectionConfig(name: "Migrated SFTP", kind: .sftp, host: "migrated.example.com"),
            sourceFormat: .fileZilla
        )
        let plan = state.importServers([importedCandidate], duplicatePolicy: .skip, savePasswords: false)
        capturedCompletion?(plan)

        let expectedBadge = String(
            format: GotooL10n.text("welcome.bookmarks.savedCountBadge", defaultValue: "%lld Saved"),
            Int64(1)
        )
        #expect(controller.bookmarkCountBadgeForTesting.text == expectedBadge)
    }

    @Test("App reactivation refreshes all three async cards when visible and suppresses duplicate low-priority announcements")
    @MainActor
    func reactivationRefreshesAsyncCardsAndSuppressesUnchangedChatter() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let harness = makeAnnouncementHarness(lowPriorityEnabled: true)

        let aiStatusesLock = OSAllocatedUnfairLock<[LocalModelRuntimeKind: LocalRuntimeStatus]>(initialState: [:])
        let mcpStatusesLock = OSAllocatedUnfairLock<[SystemIntegrationService.MCPClientStatus]>(initialState: [])
        let bookmarkSourcesLock = OSAllocatedUnfairLock<[DetectedBookmarkSource]>(initialState: [])
        let countsLock = OSAllocatedUnfairLock<(ai: Int, mcp: Int, bookmarks: Int)>(initialState: (0, 0, 0))

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: {
                countsLock.withLock { $0.ai += 1 }
                return aiStatusesLock.withLock { $0 }
            },
            announcementService: harness.service,
            mcpClientDetector: {
                countsLock.withLock { $0.mcp += 1 }
                return mcpStatusesLock.withLock { $0 }
            },
            bookmarkSourceDetector: {
                countsLock.withLock { $0.bookmarks += 1 }
                return bookmarkSourcesLock.withLock { $0 }
            }
        )
        defer { controller.close() }

        controller.showWindow(nil)
        #expect(controller.window?.isVisible == true)

        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        await controller.waitForBookmarkSourceDetectionForTesting()
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.priority == .low)

        // Reactivation with unchanged results re-runs all three detectors without duplicate announcements
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        await controller.waitForBookmarkSourceDetectionForTesting()
        harness.scheduler.advance(by: 0.20)

        let afterUnchangedCounts = countsLock.withLock { $0 }
        #expect(afterUnchangedCounts.ai == 2)
        #expect(afterUnchangedCounts.mcp == 2)
        #expect(afterUnchangedCounts.bookmarks == 2)
        #expect(harness.poster.posted.count == 1)

        // Reactivation with changed results updates UI and posts a new low-priority announcement
        let sshURL = tempDir.appendingPathComponent("config")
        aiStatusesLock.withLock {
            $0 = [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    discoveredModels: ["qwen2.5:7b"]
                )
            ]
        }
        mcpStatusesLock.withLock {
            $0 = [
                SystemIntegrationService.MCPClientStatus(
                    client: .cursor,
                    state: .installed,
                    configURL: SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: tempDir),
                    configFileExists: false,
                    configuredCommand: nil,
                    configuredArgs: [],
                    expectedCommand: "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
                )
            ]
        }
        bookmarkSourcesLock.withLock {
            $0 = [
                DetectedBookmarkSource(format: .sshConfig, url: sshURL, displayPath: "~/.ssh/config")
            ]
        }

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        await controller.waitForBookmarkSourceDetectionForTesting()
        harness.scheduler.advance(by: 0.20)

        #expect(controller.localRuntimeStatusesForTesting[.ollama]?.installState == .running)
        #expect(controller.mcpClientRowsForTesting.map(\.client) == [.cursor])
        #expect(controller.detectedBookmarkSourcesForTesting.map(\.format) == [.sshConfig])
        #expect(harness.poster.posted.count == 2)
        #expect(harness.poster.posted.last?.priority == .low)
    }

    @Test("Updating ollamaBaseURL emits .aiSettings and re-runs local runtime detection with the live endpoint")
    @MainActor
    func liveOllamaBaseURLChangeTriggersLocalRuntimeDetection() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        var aiSettingsTopicCount = 0
        let topicObserverID = state.observe(.aiSettings) {
            aiSettingsTopicCount += 1
        }
        defer { state.removeObserver(topicObserverID) }

        let probedEndpointsLock = OSAllocatedUnfairLock<[String]>(initialState: [])
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: {
                let endpoint = await MainActor.run { state.settings.ai.ollamaBaseURL }
                probedEndpointsLock.withLock { $0.append(endpoint) }
                return [
                    .ollama: LocalRuntimeStatus(
                        runtime: .ollama,
                        installState: .running,
                        endpointURL: endpoint
                    )
                ]
            },
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()
        #expect(probedEndpointsLock.withLock { $0 } == [AISettings.defaultOllamaBaseURL])

        // Unrelated AI setting change emits .aiSettings without re-probing local runtimes
        state.updateSettings { settings in
            settings.ai.ollamaModel = "llama3.2:3b"
        }
        #expect(aiSettingsTopicCount == 1)
        await controller.waitForLocalRuntimeDetectionForTesting()
        #expect(probedEndpointsLock.withLock { $0 }.count == 1)

        // Updating ollamaBaseURL emits .aiSettings and re-runs local runtime detection with the new URL
        let updatedEndpoint = "http://127.0.0.1:11435/v1"
        state.updateSettings { settings in
            settings.ai.ollamaBaseURL = updatedEndpoint
        }
        #expect(aiSettingsTopicCount == 2)
        await controller.waitForLocalRuntimeDetectionForTesting()
        #expect(probedEndpointsLock.withLock { $0 } == [AISettings.defaultOllamaBaseURL, updatedEndpoint])
        #expect(controller.localRuntimeStatusesForTesting[.ollama]?.endpointURL == updatedEndpoint)
    }

    @Test("Cards 4, 5, and 6 expose manual Refresh buttons in keyViewLoopRoots with hairline default borders")
    @MainActor
    func manualRefreshButtonsTriggerDetectorsAndFollowGuardrail5AndKeyViewOrder() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let countsLock = OSAllocatedUnfairLock<(ai: Int, mcp: Int, bookmarks: Int)>(initialState: (0, 0, 0))

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: {
                countsLock.withLock { $0.ai += 1 }
                return [:]
            },
            mcpClientDetector: {
                countsLock.withLock { $0.mcp += 1 }
                return []
            },
            bookmarkSourceDetector: {
                countsLock.withLock { $0.bookmarks += 1 }
                return []
            }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        await controller.waitForBookmarkSourceDetectionForTesting()

        let refreshButtons = [
            controller.refreshLocalAIButtonForTesting,
            controller.refreshMCPButtonForTesting,
            controller.refreshBookmarksButtonForTesting,
        ]
        let defaultTheme = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false)
        for button in refreshButtons {
            button.applyTheme(defaultTheme)
            #expect(button.borderWidthForTesting == DesignTokens.strokeHairline)
        }

        let roots = controller.keyViewLoopRoots()
        let aiOpenIdx = try #require(roots.firstIndex(where: { $0 === controller.openAIPrefsButtonForTesting }))
        let aiRefreshIdx = try #require(roots.firstIndex(where: { $0 === controller.refreshLocalAIButtonForTesting }))
        let mcpOpenIdx = try #require(roots.firstIndex(where: { $0 === controller.openMCPPrefsButtonForTesting }))
        let mcpRefreshIdx = try #require(roots.firstIndex(where: { $0 === controller.refreshMCPButtonForTesting }))
        let bmImportIdx = try #require(roots.firstIndex(where: { $0 === controller.importBookmarksButtonForTesting }))
        let bmRefreshIdx = try #require(roots.firstIndex(where: { $0 === controller.refreshBookmarksButtonForTesting }))
        #expect(aiRefreshIdx == aiOpenIdx + 1)
        #expect(mcpRefreshIdx == mcpOpenIdx + 1)
        #expect(bmRefreshIdx == bmImportIdx + 1)

        controller.refreshLocalAIButtonForTesting.performClick(nil)
        await controller.waitForLocalRuntimeDetectionForTesting()
        controller.refreshMCPButtonForTesting.performClick(nil)
        await controller.waitForMCPClientDetectionForTesting()
        controller.refreshBookmarksButtonForTesting.performClick(nil)
        await controller.waitForBookmarkSourceDetectionForTesting()

        let counts = countsLock.withLock { $0 }
        #expect(counts.ai == 2)
        #expect(counts.mcp == 2)
        #expect(counts.bookmarks == 2)
    }

    @Test("Full Disk Access launch failure surfaces inline fallback feedback and .high announcement, then clears on recovery")
    @MainActor
    func fullDiskAccessLaunchFailureFeedbackAndRecovery() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let harness = makeAnnouncementHarness(lowPriorityEnabled: false)
        var granted = false
        var settingsOpenSucceeds = false

        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { granted },
            openFullDiskAccessSettingsAction: { settingsOpenSucceeds },
            localRuntimeDetector: { [:] },
            announcementService: harness.service,
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        #expect(controller.fullDiskAccessFeedbackTextForTesting == nil)
        #expect(controller.fdaFeedbackLabelForTesting.isHidden == true)

        // Failed launch displays inline fallback instructions and posts .high announcement immediately
        controller.triggerOpenFullDiskAccessSettingsForTesting()
        let feedback = try #require(controller.fullDiskAccessFeedbackTextForTesting)
        let expectedFeedback = GotooL10n.text(
            "welcome.fda.openSettingsFailed",
            defaultValue:
                "Could not open System Settings automatically. Open System Settings > Privacy & Security > Full Disk Access and enable Gotoo."
        )
        #expect(feedback == expectedFeedback)
        #expect(controller.fdaFeedbackLabelForTesting.isHidden == false)
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.priority == .high)
        #expect(harness.poster.posted.last?.message == feedback)

        // Succeeding on retry clears the inline error feedback
        settingsOpenSucceeds = true
        controller.triggerOpenFullDiskAccessSettingsForTesting()
        #expect(controller.fullDiskAccessFeedbackTextForTesting == nil)
        #expect(controller.fdaFeedbackLabelForTesting.isHidden == true)

        // Becoming granted also clears any prior launch error feedback
        settingsOpenSucceeds = false
        controller.triggerOpenFullDiskAccessSettingsForTesting()
        #expect(controller.fullDiskAccessFeedbackTextForTesting != nil)

        granted = true
        controller.refreshLiveStatus()
        #expect(controller.isFullDiskAccessGrantedForTesting == true)
        #expect(controller.fullDiskAccessFeedbackTextForTesting == nil)
        #expect(controller.fdaFeedbackLabelForTesting.isHidden == true)
    }

    @Test("MCP connect guards concurrent clicks during confirmation, restores state on cancel, and runs installer off @MainActor")
    @MainActor
    func mcpConnectEarlyGuardCancelCleanupAndOffMainActorInstall() async throws {
        let tempDir = try makeTempDir()
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            try? FileManager.default.removeItem(at: tempDir)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let cursorStatus = SystemIntegrationService.MCPClientStatus(
            client: .cursor,
            state: .installed,
            configURL: SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: tempDir),
            configFileExists: false,
            configuredCommand: nil,
            configuredArgs: [],
            expectedCommand: appBinary
        )
        let detectCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)
        let installCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)
        let installerRanOnMainThreadLock = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let installerStartedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
        let allowInstallerFinish = DispatchSemaphore(value: 0)
        defer { allowInstallerFinish.signal() }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: {
                detectCountLock.withLock { $0 += 1 }
                return [cursorStatus]
            },
            mcpClientInstaller: { client, action in
                installCountLock.withLock { $0 += 1 }
                installerRanOnMainThreadLock.withLock { $0 = Thread.isMainThread }
                installerStartedLock.withLock { $0 = true }
                _ = allowInstallerFinish.wait(timeout: .now() + 2.0)
                let updated = SystemIntegrationService.MCPClientStatus(
                    client: client,
                    state: .connected,
                    configURL: SystemIntegrationService.mcpConfigFileURL(for: client, homeDirectory: tempDir),
                    configFileExists: true,
                    configuredCommand: appBinary,
                    configuredArgs: ["--mcp-stdio"],
                    expectedCommand: appBinary
                )
                return SystemIntegrationService.MCPConfigMutationResult(
                    client: client,
                    action: action,
                    configURL: updated.configURL,
                    backupURL: nil,
                    updatedStatus: updated
                )
            },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        controller.showWindow(nil)
        await controller.waitForMCPClientDetectionForTesting()
        #expect(detectCountLock.withLock { $0 } == 1)

        // 1. Concurrent click during confirmation is ignored and cancellation restores clean state without error
        var confirmCallCount = 0
        var wasMutatingDuringConfirm = false
        var refreshEnabledDuringConfirm = true
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCallCount += 1
            wasMutatingDuringConfirm = controller.isMutatingMCPClientForTesting
            refreshEnabledDuringConfirm = controller.refreshMCPButtonForTesting.isEnabled
            controller.triggerConnectMCPClientClickForTesting(.cursor, action: .install)
            return false
        }

        controller.triggerConnectMCPClientClickForTesting(.cursor, action: .install)
        await controller.waitForMCPMutationForTesting()

        #expect(confirmCallCount == 1)
        #expect(wasMutatingDuringConfirm == true)
        #expect(refreshEnabledDuringConfirm == false)
        #expect(controller.isMutatingMCPClientForTesting == false)
        #expect(controller.refreshMCPButtonForTesting.isEnabled == true)
        #expect(controller.mcpFeedbackTextForTesting == nil)
        #expect(installCountLock.withLock { $0 } == 0)

        // 2. Confirmed mutation executes mcpClientInstaller off @MainActor, skips reactivation MCP refresh while active, and clears busy state via defer
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        controller.triggerConnectMCPClientClickForTesting(.cursor, action: .install)

        for _ in 0..<100 where !installerStartedLock.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(installerStartedLock.withLock { $0 } == true)
        #expect(controller.isMutatingMCPClientForTesting == true)
        #expect(controller.refreshMCPButtonForTesting.isEnabled == false)

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        #expect(detectCountLock.withLock { $0 } == 1)

        allowInstallerFinish.signal()
        await controller.waitForMCPMutationForTesting()

        #expect(installCountLock.withLock { $0 } == 1)
        #expect(installerRanOnMainThreadLock.withLock { $0 } == false)
        #expect(controller.isMutatingMCPClientForTesting == false)
        #expect(controller.refreshMCPButtonForTesting.isEnabled == true)
    }

    @Test("Cards 4 and 5 use matching Open AI Settings button labels in English and Simplified Chinese")
    @MainActor
    func aiAndMCPCardsUseMatchingOpenAISettingsLabels() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        #expect(controller.openAIPrefsButtonForTesting.title == controller.openMCPPrefsButtonForTesting.title)
        #expect(
            GotooL10n.text("welcome.ai.openPrefsButton", localeIdentifier: "en")
                == GotooL10n.text("welcome.mcp.openPrefsButton", localeIdentifier: "en")
        )
        #expect(
            GotooL10n.text("welcome.ai.openPrefsButton", localeIdentifier: "zh-Hans")
                == GotooL10n.text("welcome.mcp.openPrefsButton", localeIdentifier: "zh-Hans")
        )
    }

    @Test("Keyboard focus auto-scrolls Welcome controls into visible scrollView rect above footer without scrolling on mouse clicks")
    @MainActor
    func keyboardFocusAutoScrollsControlsIntoViewAboveFooter() async throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        let tempDir = try makeTempDir()
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            GotooKeyboardNavigation.currentEventOverrideForTesting = nil
            try? FileManager.default.removeItem(at: tempDir)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let cursorStatus = SystemIntegrationService.MCPClientStatus(
            client: .cursor,
            state: .installed,
            configURL: SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: tempDir),
            configFileExists: false,
            configuredCommand: nil,
            configuredArgs: [],
            expectedCommand: appBinary
        )

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { false },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: { [cursorStatus] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()
        await controller.waitForMCPClientDetectionForTesting()
        await controller.waitForBookmarkSourceDetectionForTesting()

        let win = try #require(controller.window)
        let scrollView = controller.scrollViewForTesting
        let docView = try #require(scrollView.documentView)
        #expect(docView.frame.height > scrollView.bounds.height)
        #expect(scrollView.frame.maxY <= controller.footerDividerForTesting.frame.minY + 0.5)

        let scrollableRoots = controller.keyViewLoopRoots().filter { $0.isDescendant(of: docView) }
        #expect(scrollableRoots.contains(where: { $0 === controller.fdaOpenSettingsButtonForTesting }))
        #expect(scrollableRoots.contains(where: { $0 === controller.shortcutPresetSegForTesting }))
        #expect(scrollableRoots.contains(where: { $0 === controller.setDefaultFMButtonForTesting }))
        #expect(scrollableRoots.contains(where: { $0 === controller.openAIPrefsButtonForTesting }))
        #expect(scrollableRoots.contains(where: { $0 === controller.openMCPPrefsButtonForTesting }))

        for control in scrollableRoots {
            _ = win.makeFirstResponder(control)
            #expect(win.firstResponder === control)

            let rectInDoc = control.convert(control.bounds, to: docView)
            let visibleRect = scrollView.documentVisibleRect
            #expect(
                rectInDoc.minY >= visibleRect.minY - 0.5 && rectInDoc.maxY <= visibleRect.maxY + 0.5,
                "Control \(control.identifier?.rawValue ?? "\(type(of: control))") not visible: rect=\(rectInDoc), visible=\(visibleRect)"
            )
        }

        // Pointer click focus must not cause scroll jumps
        docView.scroll(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let originBeforeClick = scrollView.documentVisibleRect.origin

        let mouseEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: win.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        _ = win.makeFirstResponder(controller.openMCPPrefsButtonForTesting)
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        #expect(scrollView.documentVisibleRect.origin == originBeforeClick)
    }

    @Test("Welcome window is resizable and preserves footer margin, wrapped shortcut preset, and clamped card buttons at 200% scale")
    @MainActor
    func adaptiveLayoutAndResizingAt100And200PercentScale() throws {
        let prevScale = DesignTokens.activeTextScale
        let tempDir = try makeTempDir()
        defer {
            AppState.shared.applyTextScale(prevScale)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(backend: MockDefaultFileManagerBackend()),
            fullDiskAccessChecker: { false },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        let win = try #require(controller.window)
        #expect(win.styleMask.contains(.resizable))
        #expect(win.minSize == NSSize(width: 520, height: 520))

        let cardPad: CGFloat = 14
        for scale in [1.0, 2.0] {
            AppState.shared.applyTextScale(scale)
            controller.applyTextScale()

            let contentView = try #require(win.contentView)
            let footerH = contentView.bounds.height - controller.footerDividerForTesting.frame.minY
            let buttonH = controller.getStartedButtonForTesting.frame.height
            #expect(footerH > buttonH)
            #expect(footerH >= buttonH + 24 - 0.5)
            #expect(controller.skipButtonForTesting.frame.minY >= controller.footerDividerForTesting.frame.maxY - 0.5)
            #expect(controller.getStartedButtonForTesting.frame.minY >= controller.footerDividerForTesting.frame.maxY - 0.5)
            #expect(!controller.skipButtonForTesting.frame.intersects(controller.getStartedButtonForTesting.frame))

            let shortcutCard = controller.shortcutCardForTesting
            let titleFrame = controller.shortcutTitleLabelForTesting.frame
            let segFrame = controller.shortcutPresetSegForTesting.frame
            #expect(!titleFrame.intersects(segFrame))
            #expect(segFrame.minX >= 0 && segFrame.maxX <= shortcutCard.bounds.width + 0.5)
            #expect(segFrame.maxY <= shortcutCard.bounds.height + 0.5)
            if scale >= 2.0 {
                #expect(segFrame.minY >= titleFrame.maxY - 0.5)
            }

            let cardButtonPairs: [(NSView, GotooPillButton)] = [
                (controller.fdaCardForTesting, controller.fdaOpenSettingsButtonForTesting),
                (controller.defaultFMCardForTesting, controller.setDefaultFMButtonForTesting),
                (controller.aiCardForTesting, controller.openAIPrefsButtonForTesting),
                (controller.aiCardForTesting, controller.refreshLocalAIButtonForTesting),
                (controller.mcpCardForTesting, controller.openMCPPrefsButtonForTesting),
                (controller.mcpCardForTesting, controller.refreshMCPButtonForTesting),
                (controller.bookmarkCardForTesting, controller.importBookmarksButtonForTesting),
                (controller.bookmarkCardForTesting, controller.refreshBookmarksButtonForTesting),
            ]
            for (card, button) in cardButtonPairs {
                let innerW = card.bounds.width - cardPad * 2
                #expect(button.frame.width <= innerW + 0.5)
                #expect(button.frame.maxX <= card.bounds.width - cardPad + 0.5)
                #expect(button.frame.maxY <= card.bounds.height + 0.5)
            }
        }

        // Resizing the window updates layout via windowDidResize(_:)
        let initialCardWidth = controller.fdaCardForTesting.frame.width
        win.setContentSize(NSSize(width: 680, height: 700))
        #expect(controller.scrollViewForTesting.frame.width == 680)
        #expect(controller.fdaCardForTesting.frame.width > initialCardWidth)
    }

    @Test("Welcome status badges expose scoped accessibilityLabel strings combining item title and state")
    @MainActor
    func statusBadgesExposeScopedAccessibilityLabels() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        var granted = false
        let partialBackend = MockDefaultFileManagerBackend(
            globalFileViewer: DefaultFileManagerService.gotooBundleID,
            folderHandlerURL: DefaultFileManagerService.finderAppURL
        )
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
            defaultFileManagerService: DefaultFileManagerService(backend: partialBackend),
            fullDiskAccessChecker: { granted },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { mockStatuses },
            mcpClientDetector: { [] },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        await controller.waitForLocalRuntimeDetectionForTesting()

        let fdaTitle = GotooL10n.text("welcome.fda.title", defaultValue: "Full Disk Access")
        let defaultFMTitle = GotooL10n.text("welcome.defaultFM.title", defaultValue: "Default File Manager")
        let bookmarkTitle = GotooL10n.text("welcome.bookmarks.title", defaultValue: "Remote Servers & Bookmarks")

        let fdaInitialLabel = try #require(controller.fdaBadgeForTesting.accessibilityLabel())
        #expect(fdaInitialLabel.contains(fdaTitle))
        #expect(fdaInitialLabel.contains(controller.fdaBadgeForTesting.text))

        let fmInitialLabel = try #require(controller.defaultFMBadgeForTesting.accessibilityLabel())
        #expect(fmInitialLabel.contains(defaultFMTitle))
        #expect(fmInitialLabel.contains(controller.defaultFMBadgeForTesting.text))

        for (runtime, badge) in controller.localRuntimeBadgesForTesting {
            let label = try #require(badge.accessibilityLabel())
            #expect(label.contains(runtime.displayName))
            #expect(label.contains(badge.text))
        }

        let bookmarkLabel = try #require(controller.bookmarkCountBadgeForTesting.accessibilityLabel())
        #expect(bookmarkLabel.contains(bookmarkTitle))
        #expect(bookmarkLabel.contains(controller.bookmarkCountBadgeForTesting.text))

        granted = true
        controller.refreshLiveStatus()
        await controller.triggerSetDefaultFileManagerForTesting()

        let fdaGrantedLabel = try #require(controller.fdaBadgeForTesting.accessibilityLabel())
        #expect(fdaGrantedLabel.contains(fdaTitle))
        #expect(fdaGrantedLabel.contains(controller.fdaBadgeForTesting.text))

        let fmActiveLabel = try #require(controller.defaultFMBadgeForTesting.accessibilityLabel())
        #expect(fmActiveLabel.contains(defaultFMTitle))
        #expect(fmActiveLabel.contains(controller.defaultFMBadgeForTesting.text))
    }

    @Test("Welcome error feedback labels meet WCAG 4.5:1 standard and 7.0:1 increased contrast across all five themes")
    @MainActor
    func errorFeedbackLabelsMeetWCAGContrastAcrossAllThemes() async throws {
        let tempDir = try makeTempDir()
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            try? FileManager.default.removeItem(at: tempDir)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let cursorStatus = SystemIntegrationService.MCPClientStatus(
            client: .cursor,
            state: .installed,
            configURL: SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: tempDir),
            configFileExists: false,
            configuredCommand: nil,
            configuredArgs: [],
            expectedCommand: appBinary
        )

        let state = AppState(settingsURL: tempDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let controller = WelcomeWindowController(
            state: state,
            defaultFileManagerService: DefaultFileManagerService(
                backend: MockDefaultFileManagerBackend(gotooAppURL: nil)
            ),
            fullDiskAccessChecker: { false },
            openFullDiskAccessSettingsAction: { false },
            localRuntimeDetector: { [:] },
            mcpClientDetector: { [cursorStatus] },
            mcpClientInstaller: { _, _ in
                throw NSError(
                    domain: "WelcomeContrastTest",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Write failed"]
                )
            },
            bookmarkSourceDetector: { [] }
        )
        defer { controller.close() }

        await controller.waitForMCPClientDetectionForTesting()
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        controller.triggerOpenFullDiskAccessSettingsForTesting()
        await controller.triggerSetDefaultFileManagerForTesting()
        await controller.triggerConnectMCPClientForTesting(.cursor, action: .install)

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    let theme = ResolvedTheme.resolve(
                        preset: preset,
                        isDark: isDark,
                        increasedContrast: increasedContrast
                    )
                    state.setResolvedThemeForTesting(theme)
                    controller.applyTheme()

                    let minRatio: Double = increasedContrast ? 7.0 : 4.5
                    let modeDesc = "\(preset)-\(isDark ? "dark" : "light")-\(increasedContrast ? "hc" : "std")"

                    let helperDanger = theme.accessibleTextColor(theme.danger, over: theme.surfaceRaised)
                    #expect(
                        helperDanger.wcagContrastRatio(over: theme.surfaceRaised) >= minRatio,
                        "accessibleTextColor(danger) < \(minRatio) in \(modeDesc)"
                    )

                    let defaultFMColor = try #require(controller.defaultFMFeedbackLabelForTesting.textColor)
                    #expect(
                        defaultFMColor.wcagContrastRatio(over: theme.surfaceRaised) >= minRatio,
                        "defaultFMFeedbackLabel contrast < \(minRatio) in \(modeDesc)"
                    )

                    let mcpColor = try #require(controller.mcpFeedbackLabelForTesting.textColor)
                    #expect(
                        mcpColor.wcagContrastRatio(over: theme.surfaceRaised) >= minRatio,
                        "mcpFeedbackLabel contrast < \(minRatio) in \(modeDesc)"
                    )

                    let fdaColor = try #require(controller.fdaFeedbackLabelForTesting.textColor)
                    #expect(
                        fdaColor.wcagContrastRatio(over: theme.surfaceRaised) >= minRatio,
                        "fdaFeedbackLabel contrast < \(minRatio) in \(modeDesc)"
                    )
                }
            }
        }
    }
}
