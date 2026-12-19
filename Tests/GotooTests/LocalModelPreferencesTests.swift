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
}
