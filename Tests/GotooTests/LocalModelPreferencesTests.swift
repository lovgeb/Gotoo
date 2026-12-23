import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("LocalModelPreferencesTests", .serialized)
struct LocalModelPreferencesTests {

    @MainActor
    private func findButton(in view: NSView, identifier: String) -> GotooPillButton? {
        if let btn = view as? GotooPillButton, btn.identifier?.rawValue == identifier {
            return btn
        }
        for sub in view.subviews {
            if let hit = findButton(in: sub, identifier: identifier) {
                return hit
            }
        }
        return nil
    }

    @MainActor
    private func findInfoChips(in view: NSView) -> [BackgroundView] {
        var result: [BackgroundView] = []
        if let bg = view as? BackgroundView, bg.identifier?.rawValue == "prefs.ai.infochip" {
            result.append(bg)
        }
        for sub in view.subviews {
            result.append(contentsOf: findInfoChips(in: sub))
        }
        return result
    }

    @MainActor
    private func assertChipsDoNotTruncateAndStaySubtle(_ chips: [BackgroundView], context: String) {
        for chip in chips {
            let labels = chip.subviews.compactMap { $0 as? NSTextField }
            #expect(!labels.isEmpty, "Expected label inside info chip (\(context))")
            for label in labels {
                let cellW = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width ?? 0
                #expect(
                    label.frame.width >= ceil(cellW),
                    "Chip label '\(label.stringValue)' truncated (\(context)): width=\(label.frame.width) < cellW=\(ceil(cellW))"
                )
            }
            if let bgColor = chip.backgroundColor.usingColorSpace(.sRGB) {
                #expect(
                    bgColor.alphaComponent <= 0.30,
                    "Chip background alpha too opaque (\(context)): alpha=\(bgColor.alphaComponent)"
                )
            }
        }
    }

    @Test("Compact info chips never truncate English or Chinese labels and keep subtle soft tint alpha")
    @MainActor
    func compactInfoChipsFitChineseAndEnglishLabelsWithoutTruncation() {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }
        AppState.shared.updateSettings {
            $0.themePreset = .classic
            $0.appearanceMode = .light
        }
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        let theme = AppState.shared.resolvedTheme
        let cases: [(String, String?, NSColor, NSColor)] = [
            ("完全在 GPU 上运行", "cpu", theme.success.withAlphaComponent(0.11), theme.success),
            ("完整 128K 上下文", nil, theme.controlBg, theme.inkSecondary),
            ("推荐", nil, theme.accentSoft, theme.accent),
            ("识图", nil, theme.accentSoft, theme.accent),
            ("37.4 GB 显存", "cpu", theme.controlBg, theme.inkPrimary),
            ("48.0 GB 内存", "memorychip", theme.controlBg, theme.inkPrimary),
            ("统一内存", nil, theme.accentSoft, theme.accent),
        ]
        let built = cases.map { text, symbol, bg, fg in
            prefs.makeCompactInfoChip(text: text, symbol: symbol, backgroundColor: bg, foregroundColor: fg).view
        }
        assertChipsDoNotTruncateAndStaySubtle(built, context: "zh-Hans direct")
    }

    @Test("LocalRuntimeActionService rejects unsafe model args and binds MLX server strictly to loopback")
    @MainActor
    func safeMLXArguments() {
        #expect(LocalRuntimeActionService.validateSafeModelArgument("mlx-community/Qwen3-8B-4bit"))
        #expect(!LocalRuntimeActionService.validateSafeModelArgument(""))
        #expect(!LocalRuntimeActionService.validateSafeModelArgument("--host"))
        #expect(!LocalRuntimeActionService.validateSafeModelArgument("bad model"))
        #expect(!LocalRuntimeActionService.validateSafeModelArgument("bad\nmodel"))

        let args = LocalRuntimeActionService.buildMLXServerArguments(model: "mlx-community/Qwen3-8B-4bit", port: 8080)
        #expect(args == ["--model", "mlx-community/Qwen3-8B-4bit", "--host", "127.0.0.1", "--port", "8080"])
        #expect(LocalRuntimeActionService.buildMLXServerArguments(model: "--evil", port: 8080) == nil)
        #expect(LocalRuntimeActionService.buildMLXServerArguments(model: "mlx-community/Qwen3-8B-4bit", port: 80) == nil)
    }

    @Test("PreferencesWindowController renders runtime card states, hardware chips, and triggers download/start/pull/select actions")
    @MainActor
    func preferencesLocalRuntimeAndModelCatalogFlows() async throws {
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        defer {
            AppState.shared.replaceSettings(originalSettings)
            DesignTokens.configureTextScale(prevScale)
        }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = LocalModelRuntimeKind.ollama.defaultBaseURL
            s.ai.ollamaModel = "qwen2.5:7b"
        }

        let gib: UInt64 = 1_073_741_824
        let hardware = LocalHardwareProfile(
            physicalMemoryBytes: 48 * gib,
            gpuBudgetBytes: UInt64(37.4 * Double(gib)),
            hasUnifiedMemory: true,
            gpuName: "Apple M5 Pro"
        )

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.hardwareProfileOverrideForTesting = hardware

        var openedURLs: [URL] = []
        prefs.openURLHandlerForTesting = { openedURLs.append($0) }

        var launchedCalls: [(LocalModelRuntimeKind, String?)] = []
        prefs.localRuntimeLauncherForTesting = { status, model in
            launchedCalls.append((status.runtime, model))
            return .success("Launched \(status.runtime.displayName)")
        }

        var pulledTags: [String] = []
        prefs.ollamaPullRunnerForTesting = { tag, _, onProgress in
            pulledTags.append(tag)
            onProgress(OllamaPullProgress(status: "pulling", completedBytes: 50, totalBytes: 100))
            onProgress(OllamaPullProgress(status: "success", completedBytes: 100, totalBytes: 100, isComplete: true))
        }

        // 1. Not installed state -> renders hardware chips + Download opens official URL
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .notInstalled,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    homebrewPath: "/opt/homebrew/bin/brew"
                ),
                .lmStudio: LocalRuntimeStatus(
                    runtime: .lmStudio,
                    installState: .installedStopped,
                    endpointURL: LocalModelRuntimeKind.lmStudio.defaultBaseURL,
                    appBundlePath: "/Applications/LM Studio.app",
                    homebrewPath: "/opt/homebrew/bin/brew"
                ),
                .mlx: LocalRuntimeStatus(
                    runtime: .mlx,
                    installState: .notInstalled,
                    endpointURL: LocalModelRuntimeKind.mlx.defaultBaseURL
                ),
            ]
        }

        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))

        let textsNotInstalled = prefs.renderedTextsInBodyForTesting
        #expect(textsNotInstalled.contains { $0.contains("48.0 GB") })
        #expect(textsNotInstalled.contains { $0.contains("37.4 GB") })
        #expect(textsNotInstalled.contains { $0.contains("Apple M5 Pro") })
        #expect(textsNotInstalled.contains { $0.contains("brew install --cask ollama") })
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.ai.discoverModelsBtn", defaultValue: "Discover Models")) == true)
        let renderedChips = findInfoChips(in: prefs.bodyDocForTesting)
        #expect(!renderedChips.isEmpty)
        assertChipsDoNotTruncateAndStaySubtle(renderedChips, context: "ai page 1.0x")

        let dlBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.download"))
        dlBtn.performClick(nil)
        #expect(openedURLs == [LocalModelRuntimeKind.ollama.officialDownloadURL])

        // 2. Installed stopped state -> clicking Start invokes launcher
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .installedStopped,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    appBundlePath: "/Applications/Ollama.app",
                    versionString: "0.6.5"
                )
            ]
        }
        prefs.detectLocalRuntimesAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))

        let startBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.start"))
        startBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(launchedCalls.count == 1)
        #expect(launchedCalls.first?.0 == .ollama)

        // 3. Running state -> pulling a catalog model invokes pull runner & activates it; Use Model switches to discovered model
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    versionString: "0.6.5",
                    discoveredModels: ["qwen3:8b"]
                )
            ]
        }
        prefs.detectLocalRuntimesAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))

        let useBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-8b"))
        useBtn.performClick(nil)
        #expect(AppState.shared.settings.ai.ollamaModel == "qwen3:8b")

        let pullBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        pullBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(pulledTags == ["qwen3:30b-a3b"])
        #expect(AppState.shared.settings.ai.ollamaModel == "qwen3:30b-a3b")

        // 4. 200% text scale renders without clipping controls outside bodyDoc width
        DesignTokens.configureTextScale(2.0)
        prefs.showPage(.ai)
        prefs.bodyDocForTesting.layoutSubtreeIfNeeded()
        let docWidth = prefs.bodyDocForTesting.bounds.width
        let recheck200 = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.recheck"))
        let recheckFrame = recheck200.convert(recheck200.bounds, to: prefs.bodyDocForTesting)
        #expect(recheckFrame.maxX <= docWidth)
    }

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
    private final class NoOpScheduler: AccessibilityAnnouncementScheduling {
        private final class Token: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            Token()
        }
    }

    @MainActor
    private final class PullTestController {
        var onProgress: (@Sendable (OllamaPullProgress) -> Void)?
        var finishContinuation: CheckedContinuation<Void, Error>?

        func resume() {
            finishContinuation?.resume()
            finishContinuation = nil
        }
    }

    @MainActor
    private func findView(in view: NSView, identifier: String) -> NSView? {
        if view.identifier?.rawValue == identifier {
            return view
        }
        for sub in view.subviews {
            if let hit = findView(in: sub, identifier: identifier) {
                return hit
            }
        }
        return nil
    }

    @Test("ResolvedTheme.progressTrack meets WCAG 3:1 non-text contrast over surfaceRaised across all 10 themes")
    @MainActor
    func progressTrackMeets3To1ContrastAcrossAllThemes() {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let defaultTheme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: false)
                let defaultRatio = defaultTheme.progressTrack.wcagContrastRatio(over: defaultTheme.surfaceRaised)
                #expect(
                    defaultRatio >= 3.0,
                    "Expected progressTrack >= 3.0:1 over surfaceRaised for \(preset) (isDark=\(isDark)), got \(defaultRatio)"
                )

                let highContrastTheme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: true)
                let highContrastRatio = highContrastTheme.progressTrack.wcagContrastRatio(over: highContrastTheme.surfaceRaised)
                #expect(
                    highContrastRatio >= 3.0,
                    "Expected increased-contrast progressTrack >= 3.0:1 for \(preset) (isDark=\(isDark)), got \(highContrastRatio)"
                )
            }
        }
    }

    @Test("Streaming model downloads update progress in place, preserve subviews and first responder, expose progressbar semantics, and announce milestones")
    @MainActor
    func inPlaceProgressUpdatesPreserveSubviewsFirstResponderAndAccessibility() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        AppState.shared.updateSettings { s in
            s.themePreset = .classic
            s.appearanceMode = .light
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = LocalModelRuntimeKind.ollama.defaultBaseURL
            s.ai.ollamaModel = "qwen3:8b"
        }

        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: NoOpScheduler(),
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )

        let gib: UInt64 = 1_073_741_824
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.announcementService = service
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
                    discoveredModels: ["qwen3:8b"]
                )
            ]
        }

        let pullController = PullTestController()
        defer { pullController.resume() }
        prefs.ollamaPullRunnerForTesting = { _, _, onProgress in
            await MainActor.run {
                pullController.onProgress = onProgress
            }
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in
                    pullController.finishContinuation = continuation
                }
            }
        }

        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))
        // Silent initial background detection must not announce
        #expect(poster.posted.isEmpty)

        let entry = try #require(LocalModelCatalog.entries.first { $0.id == "qwen3-30b-a3b" })
        let pullBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        pullBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(50))

        let onProgress = try #require(pullController.onProgress)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.first?.message.contains(entry.displayName) == true)

        let initialSubviews = prefs.bodyDocForTesting.subviews
        let track = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localmodel.progress:qwen3-30b-a3b") as? BackgroundView)
        let fill = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localmodel.progressFill:qwen3-30b-a3b") as? BackgroundView)
        let label = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localmodel.progressLabel:qwen3-30b-a3b") as? NSTextField)

        #expect(track.isAccessibilityElement())
        #expect(track.accessibilityRole() == .progressIndicator)
        #expect(track.accessibilityLabel()?.contains(entry.displayName) == true)
        #expect((track.accessibilityMinValue() as? Int) == 0)
        #expect((track.accessibilityMaxValue() as? Int) == 100)
        #expect(track.accessibilityValue() == nil)
        #expect(!fill.isAccessibilityElement())
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(track.borderWidth == 0)
        }

        let cancelBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        prefs.window?.makeFirstResponder(cancelBtn)
        #expect(prefs.window?.firstResponder === cancelBtn)

        // Determinate progress ticks update in place without rebuilding bodyDoc or dropping first responder
        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "pulling", completedBytes: 25, totalBytes: 100))
        try await Task.sleep(for: .milliseconds(30))

        #expect(prefs.bodyDocForTesting.subviews.count == initialSubviews.count)
        for (lhs, rhs) in zip(prefs.bodyDocForTesting.subviews, initialSubviews) {
            #expect(lhs === rhs)
        }
        #expect(prefs.window?.firstResponder === cancelBtn)
        #expect((track.accessibilityValue() as? Int) == 25)
        #expect(track.accessibilityValueDescription() == "pulling · 25%")
        #expect(label.stringValue == "pulling · 25%")
        let widthAt25 = fill.frame.width
        let announcementsAt25 = poster.posted.count
        #expect(poster.posted.last?.message.contains("25%") == true)

        // Intermediate ticks within the same 25% bucket must not flood announcements
        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "pulling", completedBytes: 35, totalBytes: 100))
        try await Task.sleep(for: .milliseconds(30))
        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "pulling", completedBytes: 45, totalBytes: 100))
        try await Task.sleep(for: .milliseconds(30))

        #expect((track.accessibilityValue() as? Int) == 45)
        #expect(fill.frame.width > widthAt25)
        #expect(poster.posted.count == announcementsAt25)

        // Crossing the 50% milestone announces once
        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "pulling", completedBytes: 50, totalBytes: 100))
        try await Task.sleep(for: .milliseconds(30))
        #expect(poster.posted.count == announcementsAt25 + 1)
        #expect(poster.posted.last?.message.contains("50%") == true)

        // Indeterminate phase clears numeric accessibilityValue and exposes status description
        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "verifying sha256 digest"))
        try await Task.sleep(for: .milliseconds(30))

        #expect(track.accessibilityValue() == nil)
        #expect(track.accessibilityValueDescription() == "verifying sha256 digest")
        #expect(label.stringValue == "verifying sha256 digest")
        #expect(poster.posted.last?.message.contains("verifying sha256 digest") == true)
        #expect(prefs.window?.firstResponder === cancelBtn)

        // Switching away and returning to .ai mid-download rebinds progress refs cleanly
        prefs.showPage(.general)
        prefs.showPage(.ai)
        let reboundTrack = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localmodel.progress:qwen3-30b-a3b") as? BackgroundView)
        let reboundLabel = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localmodel.progressLabel:qwen3-30b-a3b") as? NSTextField)
        #expect(reboundTrack !== track)

        clock.advance(by: 0.2)
        onProgress(OllamaPullProgress(status: "pulling", completedBytes: 75, totalBytes: 100))
        try await Task.sleep(for: .milliseconds(30))

        #expect((reboundTrack.accessibilityValue() as? Int) == 75)
        #expect(reboundLabel.stringValue == "pulling · 75%")

        pullController.resume()
        try await Task.sleep(for: .milliseconds(80))
    }

    @Test("Local runtime and model transitions announce appropriately and display non-color error cues")
    @MainActor
    func localRuntimeAnnouncementsAndNonColorErrorCues() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = LocalModelRuntimeKind.ollama.defaultBaseURL
            s.ai.ollamaModel = "qwen2.5:7b"
        }

        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: NoOpScheduler(),
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.announcementService = service
        prefs.openURLHandlerForTesting = { _ in }
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .notInstalled,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL
                )
            ]
        }

        // Silent initial background detection does not announce
        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))
        #expect(poster.posted.isEmpty)

        // Unchanged non-forced detection stays silent
        prefs.detectLocalRuntimesAsync(force: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(poster.posted.isEmpty)

        // User-triggered forced detection announces runtime state
        prefs.detectLocalRuntimesAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.message.contains("Ollama") == true)

        // Clicking Download announces opened download page
        let dlBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.download"))
        dlBtn.performClick(nil)
        #expect(poster.posted.count == 2)

        // Failed runtime start displays non-color error cue prefix and icon
        enum TestLaunchError: LocalizedError {
            case failed
            var errorDescription: String? { "Could not start Ollama" }
        }
        prefs.localRuntimeLauncherForTesting = { _, _ in .failure(TestLaunchError.failed) }
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .installedStopped,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    appBundlePath: "/Applications/Ollama.app"
                )
            ]
        }
        prefs.detectLocalRuntimesAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))

        let startBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.start"))
        startBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(100))

        let errorCue = DesignTokens.statusCue(for: .error)
        let actionMsgLabel = try #require(findView(in: prefs.bodyDocForTesting, identifier: "localruntime.actionMessage") as? NSTextField)
        let actionErrorIcon = findView(in: prefs.bodyDocForTesting, identifier: "localruntime.actionErrorIcon")
        #expect(actionMsgLabel.stringValue.hasPrefix(errorCue.textPrefix))
        #expect(actionMsgLabel.stringValue.contains("Could not start Ollama"))
        #expect(actionErrorIcon != nil)

        // Running runtime -> model activation and pull cancellation both announce
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    discoveredModels: ["qwen3:8b"]
                )
            ]
        }
        prefs.detectLocalRuntimesAsync(force: true)
        try await Task.sleep(for: .milliseconds(80))

        let countBeforeSelect = poster.posted.count
        let useBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-8b"))
        useBtn.performClick(nil)
        #expect(poster.posted.count == countBeforeSelect + 1)
        #expect(poster.posted.last?.message.contains("qwen3:8b") == true)

        prefs.ollamaPullRunnerForTesting = { _, _, _ in
            try await Task.sleep(for: .seconds(5))
        }
        let pullBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        pullBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(40))
        let countBeforeCancel = poster.posted.count
        let cancelBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        cancelBtn.performClick(nil)
        #expect(poster.posted.count == countBeforeCancel + 1)
    }
}
