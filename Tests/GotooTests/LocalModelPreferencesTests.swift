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
    private func findInfoChips(in view: NSView) -> [GotooStatusBadge] {
        var result: [GotooStatusBadge] = []
        if let badge = view as? GotooStatusBadge, badge.identifier?.rawValue == "prefs.ai.infochip" {
            result.append(badge)
        }
        for sub in view.subviews {
            result.append(contentsOf: findInfoChips(in: sub))
        }
        return result
    }

    @MainActor
    private func assertChipsDoNotTruncateAndStaySubtle(
        _ chips: [GotooStatusBadge],
        context: String,
        theme: ResolvedTheme = AppState.shared.resolvedTheme
    ) {
        let minRatio: Double = theme.isIncreasedContrast ? 7.0 : 4.5
        for chip in chips {
            #expect(!chip.text.isEmpty, "Expected non-empty text inside info chip (\(context))")
            let intrinsic = chip.intrinsicContentSize
            #expect(
                chip.frame.width >= intrinsic.width,
                "Chip '\(chip.text)' truncated (\(context)): width=\(chip.frame.width) < intrinsic=\(intrinsic.width)"
            )
            #expect(chip.isAccessibilityElement(), "Info chip should be an accessibility element (\(context))")
            #expect(chip.accessibilityRole() == .staticText, "Info chip should expose staticText role (\(context))")
            let accessibleText = chip.accessibilityValue() as? String
            #expect(accessibleText == chip.text, "Info chip accessibilityValue mismatch (\(context))")
            #expect(chip.subviews.isEmpty, "Info chip should not expose duplicate child icon accessibility elements (\(context))")

            let colors = chip.resolvedColors(for: theme)
            if let bgColor = colors.background.usingColorSpace(.sRGB) {
                #expect(
                    bgColor.alphaComponent <= 0.30,
                    "Chip background alpha too opaque (\(context)): alpha=\(bgColor.alphaComponent)"
                )
            }
            if !theme.isIncreasedContrast {
                #expect(
                    colors.borderWidth <= DesignTokens.strokeHairline,
                    "Default mode chip border exceeds hairline (\(context)): width=\(colors.borderWidth)"
                )
            } else {
                #expect(colors.border != nil, "Increased Contrast chip should have a visible border (\(context))")
                #expect(
                    colors.borderWidth == DesignTokens.strokeRegular,
                    "Increased Contrast chip should use strokeRegular (\(context))"
                )
            }
            let effectiveBg = colors.background.composited(over: theme.surfaceColor(for: chip.hostSurface))
            let ratio = colors.foreground.wcagContrastRatio(over: effectiveBg)
            #expect(
                ratio >= minRatio,
                "Chip '\(chip.text)' contrast too low (\(context)): \(ratio) < \(minRatio)"
            )
        }
    }

    @Test("Compact info chips never truncate English or Chinese labels, expose VoiceOver text, and keep subtle soft tint alpha")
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
        let cases: [(String, String?, SemanticChipTone)] = [
            ("完全在 GPU 上运行", "cpu", .success),
            ("完整 128K 上下文", nil, .neutralSecondary),
            ("推荐", nil, .accent),
            ("识图", nil, .accent),
            ("37.4 GB 显存", "cpu", .neutral),
            ("48.0 GB 内存", "memorychip", .neutral),
            ("统一内存", nil, .accent),
            ("Runs Fully on GPU", "cpu", .success),
            ("Tight Memory", "exclamationmark.triangle", .warning),
            ("Exceeds GPU Memory", "xmark.circle", .danger),
        ]
        let built = cases.map { text, symbol, tone in
            prefs.makeCompactInfoChip(text: text, symbol: symbol, tone: tone).view
        }
        assertChipsDoNotTruncateAndStaySubtle(built, context: "zh-Hans and en direct")
    }

    @Test("Semantic chip tokens and status badges satisfy WCAG 2.2 contrast across all 10 built-in themes in default and Increased Contrast modes")
    @MainActor
    func semanticChipTokensAndStatusBadgesMeetWCAGAcrossAllThemes() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }

        let localAIChipCases: [(String, String?, SemanticChipTone)] = [
            ("Ready · Ollama", nil, .success),
            ("Installed · Stopped", nil, .warning),
            ("Not Installed", nil, .neutralSecondary),
            ("37.4 GB GPU Memory", "cpu", .neutral),
            ("Unified Memory", nil, .accent),
            ("Runs Fully on GPU", "cpu", .success),
            ("Exceeds GPU Memory", "xmark.circle", .danger),
        ]
        let localAIChips = localAIChipCases.map { text, symbol, tone in
            prefs.makeCompactInfoChip(text: text, symbol: symbol, tone: tone).view
        }

        let fontMonoBadge = GotooStatusBadge(frame: .zero)
        fontMonoBadge.configure(
            text: "等宽",
            tone: .accent,
            surface: .surfaceRaised,
            style: .mini,
            showsDefaultHairline: true,
            cornerRadius: DesignTokens.radiusMicro
        )
        fontMonoBadge.frame = NSRect(origin: .zero, size: fontMonoBadge.intrinsicContentSize)

        let workspaceChangedBadge = GotooStatusBadge(frame: .zero)
        workspaceChangedBadge.configure(
            text: "2 项变动",
            tone: .accent,
            surface: .surfaceBackground,
            style: .micro,
            showsDefaultHairline: false,
            cornerRadius: DesignTokens.radiusPanel
        )
        workspaceChangedBadge.frame = NSRect(origin: .zero, size: workspaceChangedBadge.intrinsicContentSize)

        let workspaceCleanBadge = GotooStatusBadge(frame: .zero)
        workspaceCleanBadge.configure(
            text: "未保存",
            tone: .neutralSecondary,
            surface: .surfaceBackground,
            style: .micro,
            showsDefaultHairline: false,
            cornerRadius: DesignTokens.radiusPanel
        )
        workspaceCleanBadge.frame = NSRect(origin: .zero, size: workspaceCleanBadge.intrinsicContentSize)

        let allBadges = localAIChips + [fontMonoBadge, workspaceChangedBadge, workspaceCleanBadge]
        let surfaces: [SemanticChipSurface] = [.surfaceRaised, .canvasBackground, .surfaceBackground]

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let defaultTheme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: false)
                let hcTheme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: true)
                let label = "\(preset.rawValue)-\(isDark ? "dark" : "light")"

                // Increased Contrast sharpens semantic foregrounds to >= 7.0:1 on canvasBackground
                #expect(hcTheme.accent.wcagContrastRatio(over: hcTheme.canvasBackground) >= 7.0, "HC accent < 7.0 (\(label))")
                #expect(hcTheme.success.wcagContrastRatio(over: hcTheme.canvasBackground) >= 7.0, "HC success < 7.0 (\(label))")
                #expect(hcTheme.warning.wcagContrastRatio(over: hcTheme.canvasBackground) >= 7.0, "HC warning < 7.0 (\(label))")
                #expect(hcTheme.danger.wcagContrastRatio(over: hcTheme.canvasBackground) >= 7.0, "HC danger < 7.0 (\(label))")

                for surface in surfaces {
                    for tone in SemanticChipTone.allCases {
                        let defColors = defaultTheme.chipColors(for: tone, on: surface, showsDefaultHairline: false)
                        let defBg = defColors.background.composited(over: defaultTheme.surfaceColor(for: surface))
                        #expect(
                            defColors.foreground.wcagContrastRatio(over: defBg) >= 4.5,
                            "Default chip contrast < 4.5 (\(label), \(tone), \(surface))"
                        )
                        if let bgSRGB = defColors.background.usingColorSpace(.sRGB) {
                            #expect(bgSRGB.alphaComponent <= 0.30, "Default chip alpha > 0.30 (\(label), \(tone))")
                        }
                        #expect(defColors.border == nil && defColors.borderWidth == 0, "Default borderless chip must not draw stroke (\(label))")

                        let defHairlineColors = defaultTheme.chipColors(for: tone, on: surface, showsDefaultHairline: true)
                        #expect(
                            defHairlineColors.borderWidth == DesignTokens.strokeHairline,
                            "Default hairline chip must use strokeHairline (\(label))"
                        )

                        let hcColors = hcTheme.chipColors(for: tone, on: surface, showsDefaultHairline: false)
                        let hcBg = hcColors.background.composited(over: hcTheme.surfaceColor(for: surface))
                        #expect(
                            hcColors.foreground.wcagContrastRatio(over: hcBg) >= 7.0,
                            "HC chip contrast < 7.0 (\(label), \(tone), \(surface))"
                        )
                        #expect(hcColors.borderWidth == DesignTokens.strokeRegular, "HC chip must use strokeRegular (\(label))")
                        if let hcBorder = hcColors.border {
                            #expect(
                                hcBorder.wcagContrastRatio(over: hcTheme.surfaceColor(for: surface)) >= 3.0,
                                "HC chip border contrast < 3.0 (\(label), \(tone))"
                            )
                        } else {
                            Issue.record("Expected non-nil border in Increased Contrast mode (\(label), \(tone))")
                        }
                    }
                }

                assertChipsDoNotTruncateAndStaySubtle(allBadges, context: "\(label) default", theme: defaultTheme)
                assertChipsDoNotTruncateAndStaySubtle(allBadges, context: "\(label) increasedContrast", theme: hcTheme)
            }
        }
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
        var pulledBaseURLs: [String] = []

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

    @MainActor
    private func findSegmented(in view: NSView, identifier: String) -> GotooSegmentedPill? {
        if let seg = view as? GotooSegmentedPill, seg.identifier?.rawValue == identifier {
            return seg
        }
        for sub in view.subviews {
            if let hit = findSegmented(in: sub, identifier: identifier) {
                return hit
            }
        }
        return nil
    }

    @MainActor
    private func findTextField(in view: NSView, placeholder: String) -> GotooCapsuleTextField? {
        if let field = view as? GotooCapsuleTextField, field.placeholderString == placeholder {
            return field
        }
        for sub in view.subviews {
            if let hit = findTextField(in: sub, placeholder: placeholder) {
                return hit
            }
        }
        return nil
    }

    @Test("Switching runtime tabs preserves custom ollamaBaseURL until Use Default Endpoint is explicitly clicked")
    @MainActor
    func switchingRuntimeTabsPreservesCustomEndpointUntilExplicitlyApplied() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        let customOllamaURL = "http://127.0.0.1:11435/v1"
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = customOllamaURL
            s.ai.ollamaModel = "qwen3:8b"
        }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: customOllamaURL,
                    discoveredModels: ["qwen3:8b"]
                ),
                .lmStudio: LocalRuntimeStatus(
                    runtime: .lmStudio,
                    installState: .installedStopped,
                    endpointURL: LocalModelRuntimeKind.lmStudio.defaultBaseURL,
                    appBundlePath: "/Applications/LM Studio.app"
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

        // On Ollama tab with custom port -> Use Default Endpoint button is shown, saved URL is preserved
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        #expect(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.useDefaultEndpoint") != nil)

        // Switch to LM Studio tab -> saved URL must remain unchanged
        let seg1 = try #require(findSegmented(in: prefs.bodyDocForTesting, identifier: "prefs.ai.localRuntime.seg"))
        seg1.onSelect?(1)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        let urlFieldAfterLMStudio = try #require(findTextField(in: prefs.bodyDocForTesting, placeholder: "http://127.0.0.1:11434/v1"))
        #expect(urlFieldAfterLMStudio.stringValue == customOllamaURL)

        // Switch to MLX tab -> saved URL still unchanged
        let seg2 = try #require(findSegmented(in: prefs.bodyDocForTesting, identifier: "prefs.ai.localRuntime.seg"))
        seg2.onSelect?(2)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)

        // Explicitly clicking Use Default Endpoint applies MLX's default URL and hides the button
        let useDefaultBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.useDefaultEndpoint"))
        useDefaultBtn.performClick(nil)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == LocalModelRuntimeKind.mlx.defaultBaseURL)
        #expect(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.useDefaultEndpoint") == nil)
    }

    @Test("Recommended model actions preserve custom loopback endpoint on active runtime and confirm before replacing mismatched custom endpoint")
    @MainActor
    func recommendedModelActionsPreserveCustomLoopbackAndConfirmMismatchedCustomEndpoint() async throws {
        let originalSettings = AppState.shared.settings
        let prevConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer {
            AppState.shared.replaceSettings(originalSettings)
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirmHook
        }

        let customOllamaURL = "http://127.0.0.1:11435/v1"
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = customOllamaURL
            s.ai.ollamaModel = "qwen2.5:7b"
        }

        var confirmCalls: [(title: String, message: String)] = []
        var shouldConfirm = false
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, _, _ in
            confirmCalls.append((title, message))
            return shouldConfirm
        }

        var launchedCalls: [(LocalModelRuntimeKind, String?)] = []
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.localRuntimeLauncherForTesting = { status, model in
            launchedCalls.append((status.runtime, model))
            return .success("Launched \(status.runtime.displayName)")
        }
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    discoveredModels: ["qwen3:8b"]
                ),
                .lmStudio: LocalRuntimeStatus(
                    runtime: .lmStudio,
                    installState: .running,
                    endpointURL: LocalModelRuntimeKind.lmStudio.defaultBaseURL,
                    discoveredModels: ["qwen3-8b"]
                ),
                .mlx: LocalRuntimeStatus(
                    runtime: .mlx,
                    installState: .installedStopped,
                    endpointURL: LocalModelRuntimeKind.mlx.defaultBaseURL,
                    cliExecutablePath: "/opt/homebrew/bin/mlx_lm.server"
                ),
            ]
        }

        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))

        // 1. Active runtime (.ollama) with custom loopback port -> activates model without overwriting custom URL or prompting
        let useOllamaBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-8b"))
        useOllamaBtn.performClick(nil)
        #expect(confirmCalls.isEmpty)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        #expect(AppState.shared.settings.ai.ollamaModel == "qwen3:8b")

        // 2. Switch to MLX tab and trigger Start Model -> prompts confirmation; cancelling keeps custom URL and model
        let segMLX = try #require(findSegmented(in: prefs.bodyDocForTesting, identifier: "prefs.ai.localRuntime.seg"))
        segMLX.onSelect?(2)
        shouldConfirm = false
        let startMLXBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-8b"))
        startMLXBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(confirmCalls.count == 1)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        #expect(AppState.shared.settings.ai.ollamaModel == "qwen3:8b")
        #expect(launchedCalls.isEmpty)

        // 3. Confirming MLX endpoint replacement updates ollamaBaseURL, ollamaModel, and launches MLX
        shouldConfirm = true
        let startMLXBtn2 = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-8b"))
        startMLXBtn2.performClick(nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(confirmCalls.count == 2)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == LocalModelRuntimeKind.mlx.defaultBaseURL)
        #expect(AppState.shared.settings.ai.ollamaModel == "mlx-community/Qwen3-8B-4bit")
        #expect(launchedCalls.count == 1)
        #expect(launchedCalls.first?.0 == .mlx)
    }

    @Test("Ollama pull completion preserves custom loopback endpoint and keeps a newer active model with inline activation")
    @MainActor
    func ollamaPullCompletionPreservesCustomEndpointAndNewerActiveModel() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        let customOllamaURL = "http://127.0.0.1:11435/v1"
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = customOllamaURL
            s.ai.ollamaModel = "qwen3:8b"
        }

        let pullController = PullTestController()
        defer { pullController.resume() }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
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
        prefs.ollamaPullRunnerForTesting = { _, baseURL, onProgress in
            await MainActor.run {
                pullController.pulledBaseURLs.append(baseURL)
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

        let pullBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        pullBtn.performClick(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(pullController.pulledBaseURLs == [customOllamaURL])

        // User changes active model while download is still running
        AppState.shared.updateSettings { $0.ai.ollamaModel = "llama3.2:3b" }

        // Complete the download -> newer model and custom loopback endpoint must be kept
        pullController.resume()
        try await Task.sleep(for: .milliseconds(100))

        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        #expect(AppState.shared.settings.ai.ollamaModel == "llama3.2:3b")

        // Inline activation button is offered and activates the downloaded model while preserving custom URL
        let activateBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.activatePulledModel"))
        activateBtn.performClick(nil)
        #expect(AppState.shared.settings.ai.ollamaBaseURL == customOllamaURL)
        #expect(AppState.shared.settings.ai.ollamaModel == "qwen3:30b-a3b")
        #expect(findButton(in: prefs.bodyDocForTesting, identifier: "localruntime.activatePulledModel") == nil)
    }

    @Test("Pending aiIgnoreDebounce edits flush before showPage tears down bodyDoc")
    @MainActor
    func pendingAIIgnoreDebounceFlushesBeforePageSwitchOrRefresh() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.customIgnorePatterns = []
        }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.localRuntimeDetectorForTesting = { [:] }
        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(60))

        let ignorePlaceholder = GotooL10n.text("prefs.ai.ignorePlaceholder", defaultValue: "e.g. *.secret, private/, secrets.json")
        let ignoreField = try #require(findTextField(in: prefs.bodyDocForTesting, placeholder: ignorePlaceholder))
        ignoreField.stringValue = "*.secret, private/"
        ignoreField.onTextChanged?(ignoreField.stringValue)

        // Immediately switch away before the 0.30s debounce fires -> patterns must be committed
        prefs.showPage(.general)
        #expect(AppState.shared.settings.ai.customIgnorePatterns == ["*.secret", "private/"])
    }

    @Test("Background runtime detection, runtime launch, and model discovery defer AI page rebuilds during active editing and flush on end editing")
    @MainActor
    func backgroundRefreshesDeferDuringActiveTextEditingAndFlushOnEndEditing() async throws {
        let originalSettings = AppState.shared.settings
        defer { AppState.shared.replaceSettings(originalSettings) }

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.ollamaBaseURL = LocalModelRuntimeKind.ollama.defaultBaseURL
            s.ai.ollamaModel = "qwen3:8b"
        }

        var detectedState: LocalRuntimeInstallState = .installedStopped
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.localRuntimeDetectorForTesting = {
            [
                .ollama: LocalRuntimeStatus(
                    runtime: .ollama,
                    installState: detectedState,
                    endpointURL: LocalModelRuntimeKind.ollama.defaultBaseURL,
                    appBundlePath: "/Applications/Ollama.app",
                    discoveredModels: detectedState == .running ? ["qwen3:8b", "qwen3:30b-a3b"] : []
                )
            ]
        }
        prefs.modelDiscoveryRunnerForTesting = { _, _, _ in
            OpenAICompatibleProvider.ModelDiscoveryResult(models: ["qwen3:8b", "qwen3:30b-a3b"])
        }

        prefs.showPage(.ai)
        try await Task.sleep(for: .milliseconds(80))

        let urlField = try #require(findTextField(in: prefs.bodyDocForTesting, placeholder: "http://127.0.0.1:11434/v1"))
        let modelField = try #require(findTextField(in: prefs.bodyDocForTesting, placeholder: "qwen2.5:7b"))
        let ignorePlaceholder = GotooL10n.text("prefs.ai.ignorePlaceholder", defaultValue: "e.g. *.secret, private/, secrets.json")
        let ignoreField = try #require(findTextField(in: prefs.bodyDocForTesting, placeholder: ignorePlaceholder))

        // Focus ollamaURLField so an active field editor exists inside bodyDoc
        prefs.window?.makeFirstResponder(urlField.textField)
        urlField.stringValue = "http://127.0.0.1:11435/v1"
        ignoreField.stringValue = "*.draft"
        ignoreField.onTextChanged?(ignoreField.stringValue)

        let subviewsBeforeBackground = prefs.bodyDocForTesting.subviews

        // Trigger background runtime detection + model discovery while editing
        detectedState = .running
        prefs.detectLocalRuntimesAsync(force: true)
        prefs.discoverModels(isCloud: false)
        try await Task.sleep(for: .milliseconds(100))

        // bodyDoc must NOT have been rebuilt and uncommitted text must stay intact
        #expect(prefs.bodyDocForTesting.subviews.count == subviewsBeforeBackground.count)
        for (lhs, rhs) in zip(prefs.bodyDocForTesting.subviews, subviewsBeforeBackground) {
            #expect(lhs === rhs)
        }
        #expect(urlField.stringValue == "http://127.0.0.1:11435/v1")
        #expect(modelField.superview != nil)
        #expect(ignoreField.stringValue == "*.draft")

        // Ending editing flushes the queued refresh and commits pending ignore patterns
        prefs.window?.makeFirstResponder(nil)
        urlField.onEndEditing?(urlField.stringValue)
        try await Task.sleep(for: .milliseconds(40))

        #expect(AppState.shared.settings.ai.ollamaBaseURL == "http://127.0.0.1:11435/v1")
        #expect(AppState.shared.settings.ai.customIgnorePatterns == ["*.draft"])
        #expect(prefs.bodyDocForTesting.subviews.first !== subviewsBeforeBackground.first)
        let use30BBtn = try #require(findButton(in: prefs.bodyDocForTesting, identifier: "localmodel.action:qwen3-30b-a3b"))
        #expect(use30BBtn.title == GotooL10n.text("prefs.ai.models.useBtn", defaultValue: "Use Model"))
    }
}
