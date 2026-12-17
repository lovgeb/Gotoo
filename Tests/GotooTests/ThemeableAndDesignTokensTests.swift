import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("GotooThemeable & Design Tokens", .serialized)
struct ThemeableAndDesignTokensTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-theme-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func contrastRatio(_ fg: NSColor, over bg: NSColor) -> CGFloat {
        func relLuminance(_ c: NSColor) -> CGFloat {
            let srgb = c.usingColorSpace(.sRGB) ?? c
            func linear(_ v: CGFloat) -> CGFloat {
                v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(srgb.redComponent)
                + 0.7152 * linear(srgb.greenComponent)
                + 0.0722 * linear(srgb.blueComponent)
        }
        let l1 = relLuminance(fg)
        let l2 = relLuminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func colorsApproximatelyEqual(_ lhs: NSColor?, _ rhs: NSColor?, tolerance: CGFloat = 0.01) -> Bool {
        guard let lhs, let rhs else { return false }
        let a = lhs.usingColorSpace(.sRGB) ?? lhs
        let b = rhs.usingColorSpace(.sRGB) ?? rhs
        return abs(a.redComponent - b.redComponent) <= tolerance
            && abs(a.greenComponent - b.greenComponent) <= tolerance
            && abs(a.blueComponent - b.blueComponent) <= tolerance
            && abs(a.alphaComponent - b.alphaComponent) <= tolerance
    }

    // MARK: - 1. All 19 Secondary Window Controllers Conform & React to Live Theme Changes

    @MainActor
    @Test("All 19 secondary window controllers conform to GotooThemeable and update across all presets and appearances")
    func allSecondaryWindowControllersUpdateOnThemeSwitch() throws {
        _ = NSApplication.shared
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleURL = dir.appendingPathComponent("sample.txt")
        try Data("hello gotoo".utf8).write(to: sampleURL)
        let sampleEntry = FileEntry(url: sampleURL, isDirectory: false)

        let dbURL = dir.appendingPathComponent("theme-test.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let engine = AutoInboxEngine(database: db)
        let journal = TransactionJournal(database: db)
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "主题测试计划",
            summary: "测试窗口主题响应",
            operations: []
        )

        let controllers: [NSWindowController] = [
            TaskListWindowController(),
            ArchiveInspectorWindowController(archiveURL: sampleURL),
            AutoInboxRulesWindowController(engine: engine, embedded: false),
            BatchRenameWindowController(entries: [sampleEntry]),
            CloudDriveWindowController(),
            DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: false),
            FileInfoWindowController(entries: [sampleEntry]),
            ConflictResolutionWindowController(source: sampleURL, existing: sampleURL, remainingCount: 1),
            ConvertImageWindowController(entries: [sampleEntry]),
            FileHashWindowController(url: sampleURL),
            MatchSelectWindowController(),
            SyncSelectWindowController(),
            CompressOptionsWindowController(defaultName: "Archive"),
            ConnectServerWindowController(),
            SSHQuickConnectWindowController(),
            FolderSyncWindowController(leftURL: dir, rightURL: dir),
            GhostDiffWindowController(plan: plan),
            PreferencesWindowController(restoreLastCategory: false),
            TransactionTimelineWindowController(journal: journal, embedded: false),
        ]

        #expect(controllers.count == 19)
        for controller in controllers {
            #expect(controller is any GotooThemeable)
        }

        let embeddedControllers: [NSWindowController] = controllers.filter {
            $0 is AutoInboxRulesWindowController || $0 is DedupeStudioWindowController || $0 is TransactionTimelineWindowController
        }
        let windowedControllers: [NSWindowController] = controllers.filter { controller in
            !embeddedControllers.contains(where: { $0 === controller })
        }
        #expect(embeddedControllers.count == 3)
        #expect(windowedControllers.count == 16)
        for controller in embeddedControllers {
            #expect(controller.window == nil)
            #expect(GotooThemeRegistry.shared.activeTargets.contains { $0 === controller })
        }

        for preset in ThemePreset.allCases {
            for mode in [AppearanceMode.light, AppearanceMode.dark] {
                AppState.shared.applyTheme(preset: preset, appearance: mode)
                let expectedTheme = AppState.shared.resolvedTheme
                let expectedAppearanceName: NSAppearance.Name = (mode == .dark) ? .darkAqua : .aqua

                for controller in windowedControllers {
                    let win = try #require(controller.window)
                    #expect(
                        colorsApproximatelyEqual(win.backgroundColor, expectedTheme.windowBackground),
                        "Expected \(type(of: controller)) window backgroundColor to match \(preset)/\(mode)"
                    )
                    #expect(
                        win.appearance?.name == expectedAppearanceName,
                        "Expected \(type(of: controller)) window appearance to match \(preset)/\(mode)"
                    )
                }
            }
        }

        for controller in controllers {
            controller.close()
        }
    }

    // MARK: - 2. Weak-Reference Registry Behavior

    @MainActor
    @Test("GotooThemeRegistry holds targets weakly and notifies live targets on theme change")
    func themeRegistryWeakRetentionAndDispatch() {
        final class MockThemeableTarget: GotooThemeable {
            var applyCount = 0
            init() {
                registerForThemeUpdates()
            }
            func applyTheme() {
                applyCount += 1
            }
        }

        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
        }

        weak var weakTarget: MockThemeableTarget?
        do {
            let live = MockThemeableTarget()
            weakTarget = live
            #expect(GotooThemeRegistry.shared.activeTargets.contains { $0 === live })

            let targetPreset: ThemePreset = (prevPreset == .ivory) ? .nordic : .ivory
            AppState.shared.applyTheme(preset: targetPreset, appearance: .light)
            #expect(live.applyCount >= 1)
        }

        #expect(weakTarget == nil)
        #expect(!GotooThemeRegistry.shared.activeTargets.contains { $0 is MockThemeableTarget })
    }

    // MARK: - 3. Extended Semantic Tokens & Radius Consolidation

    @Test("ResolvedTheme derives tinted light-mode input surfaces for ivory and nordic and accessible dangerForeground")
    func resolvedThemeSemanticTokensAndContrast() {
        let pureWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

        let ivoryLight = ResolvedTheme.resolve(preset: .ivory, isDark: false)
        let nordicLight = ResolvedTheme.resolve(preset: .nordic, isDark: false)
        #expect(!colorsApproximatelyEqual(ivoryLight.inputBackground, pureWhite, tolerance: 0.002))
        #expect(!colorsApproximatelyEqual(nordicLight.inputBackground, pureWhite, tolerance: 0.002))
        #expect(!colorsApproximatelyEqual(ivoryLight.inputBackground, nordicLight.inputBackground, tolerance: 0.002))

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    let theme = ResolvedTheme.resolve(
                        preset: preset,
                        isDark: isDark,
                        increasedContrast: increasedContrast
                    )
                    if isDark {
                        #expect(colorsApproximatelyEqual(theme.inputBackground, theme.controlBg))
                    }
                    #expect(theme.controlBorder.alphaComponent > 0)
                    #expect(theme.controlBorderHover.alphaComponent >= theme.controlBorder.alphaComponent)
                    #expect(theme.sliderTrack.alphaComponent > 0)
                    #expect(theme.sliderTrackDisabled.alphaComponent > 0)
                    #expect(theme.sliderKnobFill.alphaComponent > 0)
                    #expect(theme.sliderKnobStroke.alphaComponent > 0)

                    let dangerRatio = contrastRatio(theme.dangerForeground, over: theme.danger)
                    #expect(
                        dangerRatio >= 4.5,
                        "Expected dangerForeground contrast >= 4.5 for \(preset) dark=\(isDark) hc=\(increasedContrast), got \(dangerRatio)"
                    )
                }
            }
        }
    }

    @Test("Default mode keeps subtle control borders and reserves strong contrast borders for Increase Contrast mode")
    func defaultModeKeepsSubtleBorders() {
        #expect(DesignTokens.strokeHairline == 0.5)
        #expect(DesignTokens.strokeHairline < DesignTokens.strokeRegular)

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: false)
                let highContrast = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: true)

                #expect(
                    theme.tabActiveBorder.alphaComponent <= 0.15,
                    "Default tabActiveBorder must stay low-alpha subtle (\(preset) dark=\(isDark)), got \(theme.tabActiveBorder.alphaComponent)"
                )
                #expect(
                    highContrast.tabActiveBorder.alphaComponent > theme.tabActiveBorder.alphaComponent,
                    "Increase Contrast tabActiveBorder must be stronger than default (\(preset) dark=\(isDark))"
                )

                for (surfaceName, surface) in [
                    ("surfaceBackground", theme.surfaceBackground),
                    ("toolbarBackground", theme.toolbarBackground),
                    ("tabBarBackground", theme.tabBarBackground),
                ] {
                    let defaultRatio = theme.controlBorder.wcagContrastRatio(over: surface)
                    let hcRatio = highContrast.controlBorder.wcagContrastRatio(over: surface)
                    #expect(
                        defaultRatio < 2.0,
                        "Default controlBorder must stay subtle (< 2.0:1, never 3:1) over \(surfaceName) (\(preset) dark=\(isDark)), got \(defaultRatio)"
                    )
                    #expect(
                        hcRatio > defaultRatio,
                        "Increase Contrast controlBorder must have stronger contrast than default over \(surfaceName) (\(preset) dark=\(isDark))"
                    )
                }
            }
        }
    }

    @MainActor
    @Test("Toolbar nav capsule, sidebar search box, and capsule search field keep subtle hairline borders when Increase Contrast is off")
    func toolbarAndSearchControlsKeepSubtleHairlineBordersInDefaultMode() {
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
        }

        AppState.shared.applyTheme(preset: .classic, appearance: .light)
        let theme = AppState.shared.resolvedTheme
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 800, height: 38))
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 380))
        sidebar.openSearchFromTriggerForTesting()
        let capsule = GotooCapsuleSearchField(frame: NSRect(x: 0, y: 0, width: 240, height: 26))

        if !theme.isIncreasedContrast {
            #expect(toolbar.navGroupBgForTesting.borderWidth == DesignTokens.strokeHairline)
            #expect(sidebar.searchContainerForTesting.borderWidth == DesignTokens.strokeHairline)
            #expect(capsule.bgView.borderWidth == DesignTokens.strokeHairline)
        } else {
            #expect(toolbar.navGroupBgForTesting.borderWidth == DesignTokens.strokeHairline)
            #expect(sidebar.searchContainerForTesting.borderWidth == DesignTokens.strokeRegular)
            #expect(capsule.bgView.borderWidth == DesignTokens.strokeRegular)
        }
    }

    @Test("DesignTokens radius scale includes radiusNone and radiusMicro in strict ordering")
    func designTokensRadiusScale() {
        #expect(DesignTokens.radiusNone == 0)
        #expect(DesignTokens.radiusMicro == 4)
        #expect(DesignTokens.radiusNone < DesignTokens.radiusMicro)
        #expect(DesignTokens.radiusMicro < DesignTokens.radiusControl)
        #expect(DesignTokens.radiusControl < DesignTokens.radiusPanel)
        #expect(DesignTokens.radiusPanel == DesignTokens.paneCornerRadius)
        #expect(DesignTokens.radiusPanel < DesignTokens.radiusCard)
        #expect(DesignTokens.radiusCard < DesignTokens.radiusLarge)
        #expect(DesignTokens.radiusLarge < DesignTokens.radiusPill)
    }

    @MainActor
    @Test("Shared controls and optically centered labels derive defaults from ResolvedTheme")
    func sharedControlsDeriveFromResolvedTheme() {
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
        }

        AppState.shared.applyTheme(preset: .ivory, appearance: .light)
        let theme = AppState.shared.resolvedTheme

        let hairline = HairlineView(frame: NSRect(x: 0, y: 0, width: 100, height: 1))
        #expect(colorsApproximatelyEqual(hairline.lineColor, theme.hairline))

        let label = NSTextField.gotooOpticallyCenteredLabel(
            "主题标签",
            font: DesignTokens.fontSmall(12),
            textColor: theme.inkPrimary,
            alignment: .center
        )
        #expect(label.cell is OpticallyCenteredTextFieldCell)
        #expect(label.maximumNumberOfLines == 1)
        #expect(colorsApproximatelyEqual(label.textColor, theme.inkPrimary))
    }
}
