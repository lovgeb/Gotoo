import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Preferences Status Banner, Close Flush & Download Guard Tests", .serialized)
struct PreferencesStatusBannerAndCloseGuardTests {

    @MainActor
    private final class PullHoldController {
        var continuation: CheckedContinuation<Void, Error>?
        var didStart = false

        func finish() {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private func findButton(in view: NSView, title: String) -> GotooPillButton? {
        if let btn = view as? GotooPillButton, btn.title == title {
            return btn
        }
        for sub in view.subviews {
            if let hit = findButton(in: sub, title: title) {
                return hit
            }
        }
        return nil
    }

    @MainActor
    @Test("Strict-local invalid Ollama URL reverts field, shows persistent error banner inside Preferences, and clears when fixed")
    func strictLocalInvalidOllamaURLRevertsAndShowsPersistentErrorBanner() async throws {
        let originalSettings = AppState.shared.settings
        let originalTheme = AppState.shared.resolvedTheme
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.setResolvedThemeForTesting(originalTheme)
        }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.ollamaBaseURL = "http://127.0.0.1:11434/v1"
        }
        prefs.statusBannerAutoDismissDelayForTesting = .milliseconds(40)
        prefs.showPage(.ai)

        let urlField = try #require(prefs.ollamaURLFieldForTesting)
        urlField.stringValue = "https://remote.example.com/v1"
        urlField.onEndEditing?(urlField.stringValue)

        // Field reverts to preserved loopback URL
        #expect(urlField.stringValue == "http://127.0.0.1:11434/v1")
        #expect(AppState.shared.settings.ai.ollamaBaseURL == "http://127.0.0.1:11434/v1")

        // Persistent error banner appears inside detailContainer below headerHairline
        #expect(prefs.isStatusBannerVisibleForTesting)
        #expect(prefs.statusBannerSeverityForTesting == .error)
        #expect(!prefs.statusBannerMessageForTesting.isEmpty)
        #expect(AppState.shared.statusMessage == prefs.statusBannerMessageForTesting)

        let banner = prefs.statusBannerForTesting
        let hairline = prefs.headerHairlineForTesting
        #expect(banner.superview === prefs.detailContainerForTesting)
        #expect(banner.frame.height > 0)
        #expect(banner.frame.maxY <= hairline.frame.minY + 1.0)
        #expect(banner.currentBorderWidth == DesignTokens.strokeRegular)

        // Error banners must NOT auto-dismiss after the info/success delay
        try await Task.sleep(for: .milliseconds(100))
        #expect(prefs.isStatusBannerVisibleForTesting)

        // Fixing the input with a valid loopback URL clears the validation error banner
        urlField.stringValue = "http://localhost:11434/v1"
        urlField.onEndEditing?(urlField.stringValue)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == "http://localhost:11434/v1")
        #expect(!prefs.isStatusBannerVisibleForTesting)
    }

    @MainActor
    @Test("Hybrid non-HTTPS Ollama URL shows persistent error banner and dismiss button hides it")
    func hybridNonHTTPSWarningShowsPersistentErrorBannerAndCanBeDismissed() throws {
        let originalSettings = AppState.shared.settings
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
        }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.ollamaBaseURL = "http://127.0.0.1:11434/v1"
        }
        prefs.showPage(.ai)

        let urlField = try #require(prefs.ollamaURLFieldForTesting)
        urlField.stringValue = "http://remote.example.com/v1"
        urlField.onEndEditing?(urlField.stringValue)

        #expect(prefs.isStatusBannerVisibleForTesting)
        #expect(prefs.statusBannerSeverityForTesting == .error)
        #expect(AppState.shared.statusMessage == prefs.statusBannerMessageForTesting)

        prefs.statusBannerForTesting.dismissButtonForTesting.performClick(nil)
        #expect(!prefs.isStatusBannerVisibleForTesting)
    }

    @MainActor
    @Test("Info and success banners use hairline borders in default contrast, regular borders in Increased Contrast, and auto-dismiss")
    func infoAndSuccessBannersRespectBorderGuardrailsAndAutoDismiss() async throws {
        let originalSettings = AppState.shared.settings
        let originalTheme = AppState.shared.resolvedTheme
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.setResolvedThemeForTesting(originalTheme)
        }

        let defaultTheme = ResolvedTheme.resolve(
            preset: .classic,
            isDark: false,
            increasedContrast: false
        )
        AppState.shared.setResolvedThemeForTesting(defaultTheme)
        prefs.applyTheme()
        prefs.statusBannerAutoDismissDelayForTesting = .milliseconds(50)
        prefs.showPage(.terminal)

        let clearMemoryBtn = try #require(
            findButton(
                in: prefs.bodyDocForTesting,
                title: GotooL10n.text("prefs.terminal.clearMemoryBtn", defaultValue: "Clear Memory")
            )
        )
        clearMemoryBtn.performClick(nil)

        // Banner is visible inside Preferences and synced with AppState.shared.statusMessage
        #expect(prefs.isStatusBannerVisibleForTesting)
        #expect(prefs.statusBannerSeverityForTesting == .info)
        #expect(AppState.shared.statusMessage == prefs.statusBannerMessageForTesting)
        #expect(prefs.statusBannerForTesting.currentBorderWidth == DesignTokens.strokeHairline)

        // Increased Contrast mode upgrades border to strokeRegular (1.0pt)
        let highContrastTheme = ResolvedTheme.resolve(
            preset: .classic,
            isDark: false,
            increasedContrast: true
        )
        AppState.shared.setResolvedThemeForTesting(highContrastTheme)
        prefs.statusBannerForTesting.applyTheme()
        #expect(prefs.statusBannerForTesting.currentBorderWidth == DesignTokens.strokeRegular)

        // Auto-dismisses after the brief delay
        try await Task.sleep(for: .milliseconds(140))
        #expect(!prefs.isStatusBannerVisibleForTesting)
    }

    @MainActor
    @Test("Closing Preferences immediately after editing persists all 10 debounced text fields")
    func closingPreferencesImmediatelyFlushesAllTenDebouncedTextFields() throws {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
        }

        AppState.shared.updateSettings { s in
            s.terminalLaunchMode = .customCommand
            s.tailscaleEmbeddedEnabled = true
        }

        // 1. hiddenPatterns (.locations)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.locations)
            let field = try #require(prefs.hiddenPatternsFieldForTesting)
            field.stringValue = "*.tmp, .cache-test"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.customHiddenPatterns == ["*.tmp", ".cache-test"])
        }

        // 2. customTerminalCommand (.terminal)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.terminal)
            let field = try #require(prefs.customTerminalCommandFieldForTesting)
            field.stringValue = "open -na Ghostty --args --working-directory=$folder"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.customTerminalCommand == "open -na Ghostty --args --working-directory=$folder")
        }

        // 3. customDiffCommand (.general)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.general)
            let field = try #require(prefs.customDiffCommandFieldForTesting)
            field.stringValue = "code --diff $left $right"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.customDiffToolCommand == "code --diff $left $right")
        }

        // 4. uploadBandwidthLimit (.general)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.general)
            let field = try #require(prefs.uploadBandwidthLimitFieldForTesting)
            field.stringValue = "2048"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.uploadBandwidthLimitKBps == 2048)
        }

        // 5. downloadBandwidthLimit (.general)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.general)
            let field = try #require(prefs.downloadBandwidthLimitFieldForTesting)
            field.stringValue = "4096"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.downloadBandwidthLimitKBps == 4096)
        }

        // 6. sshDefaultUsername (.remoteHosts)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.remoteHosts)
            let field = try #require(prefs.sshDefaultUsernameFieldForTesting)
            field.stringValue = "deploy-user"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.sshDefaultUsername == "deploy-user")
        }

        // 7. aiIgnore (.ai)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.ai)
            let field = try #require(prefs.aiIgnoreFieldForTesting)
            field.stringValue = "secrets/, *.pem"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.ai.customIgnorePatterns == ["secrets/", "*.pem"])
        }

        // 8. tsControlURL (.remoteHosts)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.remoteHosts)
            let field = try #require(prefs.tsControlURLFieldForTesting)
            field.stringValue = "https://headscale.example.test"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.tailscaleEmbeddedControlURL == "https://headscale.example.test")
        }

        // 9. tsTags (.remoteHosts)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.remoteHosts)
            let field = try #require(prefs.tsTagsFieldForTesting)
            field.stringValue = "tag:workstation,tag:dev"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.tailscaleEmbeddedTags == "tag:workstation,tag:dev")
        }

        // 10. tsCustomCLI (.remoteHosts)
        do {
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            prefs.showPage(.remoteHosts)
            let field = try #require(prefs.tsCustomCLIFieldForTesting)
            field.stringValue = "/opt/homebrew/bin/tailscale"
            field.onTextChanged?(field.stringValue)
            let win = try #require(prefs.window)
            #expect(prefs.windowShouldClose(win))
            prefs.close()
            #expect(AppState.shared.settings.customTailscaleCLIPath == "/opt/homebrew/bin/tailscale")
        }
    }

    @MainActor
    @Test("Closing Preferences during an active Ollama pull prompts for confirmation and keeps download alive on cancel")
    func closingPreferencesDuringActiveOllamaPullPromptsAndRespectsUserChoice() async throws {
        let originalSettings = AppState.shared.settings
        let originalConfirmHandler = WindowSheetCoordinator.confirmHandlerForTesting
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        let hold = PullHoldController()
        defer {
            hold.finish()
            WindowSheetCoordinator.confirmHandlerForTesting = originalConfirmHandler
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
        }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.ollamaBaseURL = LocalModelRuntimeKind.ollama.defaultBaseURL
        }

        let gib: UInt64 = 1024 * 1024 * 1024
        prefs.hardwareProfileOverrideForTesting = LocalHardwareProfile(
            physicalMemoryBytes: 48 * gib,
            gpuBudgetBytes: UInt64(37.4 * Double(gib)),
            hasUnifiedMemory: true,
            gpuName: "Apple M5 Pro"
        )
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    versionString: "0.6.5",
                    discoveredModels: []
                )
            ]
        }
        prefs.ollamaPullRunnerForTesting = { _, _, _ in
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in
                    hold.didStart = true
                    hold.continuation = continuation
                }
            }
        }

        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))

        let entry = try #require(LocalModelCatalog.entries.first)
        prefs.performRecommendedModelAction(for: entry)
        try await Task.sleep(for: .milliseconds(50))

        #expect(hold.didStart)
        #expect(prefs.isOllamaPullActiveForTesting)

        let win = try #require(prefs.window)

        // 1. User cancels closing -> window stays open and download stays alive
        var confirmCalls = 0
        var sawDestructiveWarning = false
        WindowSheetCoordinator.confirmHandlerForTesting = { _, message, _, _, style, isDestructive in
            confirmCalls += 1
            sawDestructiveWarning = (style == .warning && isDestructive && message.contains(entry.displayName))
            return false
        }

        let shouldCloseOnCancel = prefs.windowShouldClose(win)
        #expect(!shouldCloseOnCancel)
        await prefs.pendingCloseConfirmationTaskForTesting?.value
        #expect(confirmCalls == 1)
        #expect(sawDestructiveWarning)
        #expect(prefs.isOllamaPullActiveForTesting)

        // 2. User confirms closing -> download is cancelled cleanly
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmCalls += 1
            return true
        }

        let shouldCloseOnConfirm = prefs.windowShouldClose(win)
        #expect(!shouldCloseOnConfirm)
        await prefs.pendingCloseConfirmationTaskForTesting?.value
        #expect(confirmCalls == 2)
        #expect(!prefs.isOllamaPullActiveForTesting)
    }
}
