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
            announcementService: harness.service
        )
        defer { controller.close() }

        // 1. Local AI detection summary posts at .low priority after 0.15s debounce
        await controller.waitForLocalRuntimeDetectionForTesting()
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
}
