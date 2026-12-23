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
}
