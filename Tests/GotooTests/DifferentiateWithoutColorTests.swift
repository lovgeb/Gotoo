import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Differentiate Without Color & Non-Color Cues", .serialized)
struct DifferentiateWithoutColorTests {

    @Test("ResolvedTheme preserves differentiateWithoutColor and isIncreasedContrast across all presets")
    func resolvedThemeAccessibilityFlagCombinations() {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    for differentiateWithoutColor in [false, true] {
                        let theme = ResolvedTheme.resolve(
                            preset: preset,
                            isDark: isDark,
                            increasedContrast: increasedContrast,
                            differentiateWithoutColor: differentiateWithoutColor
                        )
                        #expect(theme.preset == preset)
                        #expect(theme.isDark == isDark)
                        #expect(theme.isIncreasedContrast == increasedContrast)
                        #expect(theme.differentiateWithoutColor == differentiateWithoutColor)
                    }
                }
            }
        }
    }

    @Test("All 7 standard Finder tags map to distinct geometric SF Symbols and accessibility labels")
    func standardFinderTagCuesAreDistinct() {
        let palette = FileService.standardTagPalette
        #expect(palette.count == 7)

        let symbols = palette.map { FileService.finderTagSymbolName(for: $0.name) }
        #expect(Set(symbols).count == 7)
        for symbol in symbols {
            #expect(!symbol.isEmpty)
        }

        let shortLabels = palette.map { FileService.finderTagShortLabel(for: $0.name) }
        #expect(Set(shortLabels).count == 7)

        for pair in palette {
            let label = FileService.finderTagAccessibilityLabel(for: pair.name)
            #expect(label.contains(pair.name))
        }

        // English tag aliases map to the same shapes as Chinese standard tags
        #expect(FileService.finderTagSymbolName(for: "Red") == FileService.finderTagSymbolName(for: "红色"))
        #expect(FileService.finderTagSymbolName(for: "Orange") == FileService.finderTagSymbolName(for: "橙色"))
        #expect(FileService.finderTagSymbolName(for: "Yellow") == FileService.finderTagSymbolName(for: "黄色"))
        #expect(FileService.finderTagSymbolName(for: "Green") == FileService.finderTagSymbolName(for: "绿色"))
        #expect(FileService.finderTagSymbolName(for: "Blue") == FileService.finderTagSymbolName(for: "蓝色"))
        #expect(FileService.finderTagSymbolName(for: "Purple") == FileService.finderTagSymbolName(for: "紫色"))
        #expect(FileService.finderTagSymbolName(for: "Gray") == FileService.finderTagSymbolName(for: "灰色"))
        #expect(FileService.finderTagSymbolName(for: "Grey") == FileService.finderTagSymbolName(for: "灰色"))
        #expect(FileService.finderTagSymbolName(for: "自定义项目") == "tag.fill")
    }

    @Test("Status severity and terminal state cues provide distinct symbols and text labels")
    func statusAndTerminalCuesAreDistinct() {
        let infoCue = DesignTokens.statusCue(for: .info)
        let successCue = DesignTokens.statusCue(for: .success)
        let errorCue = DesignTokens.statusCue(for: .error)

        #expect(infoCue.symbolName == "info.circle")
        #expect(successCue.symbolName == "checkmark.circle.fill")
        #expect(errorCue.symbolName == "xmark.circle.fill")
        #expect(Set([infoCue.symbolName, successCue.symbolName, errorCue.symbolName]).count == 3)
        #expect(Set([infoCue.textPrefix, successCue.textPrefix, errorCue.textPrefix]).count == 3)
        #expect(Set([infoCue.accessibilityLabel, successCue.accessibilityLabel, errorCue.accessibilityLabel]).count == 3)

        let localRunningCue = DesignTokens.terminalStateCue(isRunning: true, isRemote: false)
        let remoteRunningCue = DesignTokens.terminalStateCue(isRunning: true, isRemote: true)
        let exitedCue = DesignTokens.terminalStateCue(isRunning: false, isRemote: false)
        #expect(localRunningCue.symbolName == "play.circle.fill")
        #expect(remoteRunningCue.symbolName == "network")
        #expect(exitedCue.symbolName == "stop.circle.fill")
        #expect(localRunningCue.shortLabel == "运行中")
        #expect(remoteRunningCue.shortLabel == "远程运行中")
        #expect(exitedCue.shortLabel == "已结束")
        #expect(Set([localRunningCue.symbolName, remoteRunningCue.symbolName, exitedCue.symbolName]).count == 3)
        #expect(Set([localRunningCue.shortLabel, remoteRunningCue.shortLabel, exitedCue.shortLabel]).count == 3)
        #expect(Set([localRunningCue.accessibilityLabel, remoteRunningCue.accessibilityLabel, exitedCue.accessibilityLabel]).count == 3)
    }

    @MainActor
    @Test("Sidebar tag nodes use distinct SF Symbols instead of uniform circle.fill")
    func sidebarTagNodesUseDistinctSymbols() {
        let state = AppState.shared
        state.rebuildSidebarNodes()
        let tagSection = state.sidebarNodes.first { $0.id == "sec-tag" }
        let tagNodes = tagSection?.children ?? []
        #expect(tagNodes.count == FileService.standardTagPalette.count)

        let iconNames = tagNodes.map(\.iconName)
        #expect(Set(iconNames).count == FileService.standardTagPalette.count)
        for node in tagNodes {
            #expect(node.iconName == FileService.finderTagSymbolName(for: node.title))
        }
    }

    @MainActor
    @Test("StatusBarView, EmbeddedTerminalView, and PreviewPanelView update live on differentiateWithoutColor toggle")
    func viewsRespondToDifferentiateWithoutColorToggle() {
        let state = AppState.shared
        let originalTheme = state.resolvedTheme
        defer { state.setResolvedThemeForTesting(originalTheme) }

        let baseTheme = ResolvedTheme.resolve(
            preset: originalTheme.preset,
            isDark: originalTheme.isDark,
            increasedContrast: false,
            differentiateWithoutColor: false
        )
        let a11yTheme = ResolvedTheme.resolve(
            preset: originalTheme.preset,
            isDark: originalTheme.isDark,
            increasedContrast: false,
            differentiateWithoutColor: true
        )

        // 1. StatusBarView
        state.setResolvedThemeForTesting(baseTheme)
        state.setStatus("已复制文件", severity: .success)
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 900, height: DesignTokens.statusBarHeight))
        statusBar.update(pane: nil, statusText: "已复制文件", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.visibleMessageIconSymbolNameForTesting == "checkmark.circle.fill")
        #expect(statusBar.visibleMessageIconAccessibilityLabelForTesting == "成功")
        #expect(statusBar.visibleMessageTextForTesting == "已复制文件")

        state.setResolvedThemeForTesting(a11yTheme)
        statusBar.applyTheme()
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.visibleMessageTextForTesting == "成功：已复制文件")
        #expect(statusBar.visibleMessageIconFrame.width > 0)

        // 2. EmbeddedTerminalPanelView
        state.setResolvedThemeForTesting(baseTheme)
        let terminal = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        terminal.applyTheme()
        #expect(terminal.statusSymbolNameForTesting == "stop.circle.fill")
        #expect(terminal.statusIndicatorAccessibilityLabelForTesting == "终端会话已结束")
        #expect(terminal.isStatusStateLabelVisibleForTesting == false)
        #expect(terminal.isStatusStateLabelAccessibilityElementForTesting == false)

        state.setResolvedThemeForTesting(a11yTheme)
        terminal.applyTheme()
        #expect(terminal.statusSymbolNameForTesting == "stop.circle.fill")
        #expect(terminal.isStatusStateLabelVisibleForTesting == true)
        #expect(terminal.statusStateLabelTextForTesting == "已结束")
        #expect(terminal.statusIndicatorAccessibilityLabelForTesting == "终端会话已结束")
        #expect(terminal.isStatusStateLabelAccessibilityElementForTesting == false)

        state.setResolvedThemeForTesting(baseTheme)
        terminal.applyTheme()
        #expect(terminal.isStatusStateLabelVisibleForTesting == false)

        // 3. PreviewPanelView
        state.setResolvedThemeForTesting(baseTheme)
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 280, height: 500))
        preview.applyTheme()
        let defaultButtons = preview.tagButtonStatesForTesting
        #expect(defaultButtons.count == 7)
        #expect(Set(defaultButtons.map(\.symbolName)).count == 7)
        #expect(defaultButtons.allSatisfy { $0.title.isEmpty })
        #expect(defaultButtons.allSatisfy { ($0.accessibilityLabel ?? "").contains($0.name) })

        state.setResolvedThemeForTesting(a11yTheme)
        preview.applyTheme()
        let a11yButtons = preview.tagButtonStatesForTesting
        #expect(a11yButtons.count == 7)
        #expect(a11yButtons.allSatisfy { !$0.title.isEmpty })
        #expect(Set(a11yButtons.map(\.title)).count == 7)
    }
}
