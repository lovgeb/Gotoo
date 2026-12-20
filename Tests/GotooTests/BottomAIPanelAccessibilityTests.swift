import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("BottomAIPanelView Header Accessibility", .serialized)
@MainActor
struct BottomAIPanelAccessibilityTests {

    @Test("Pending inbox badge meets 4.5:1 contrast across all 10 built-in themes while keeping hairline border")
    func pendingBadgeContrastAcrossAllThemes() {
        _ = NSApplication.shared
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
        }

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        panel.updatePendingInboxCount(5)

        var checkedThemeCount = 0
        for preset in ThemePreset.allCases {
            for appearance in [AppearanceMode.light, AppearanceMode.dark] {
                AppState.shared.applyTheme(preset: preset, appearance: appearance)
                panel.applyTheme()

                let theme = AppState.shared.resolvedTheme
                let badgeContainer = panel.pendingBadgeContainerForTesting
                let badgeLabel = panel.pendingBadgeLabelForTesting
                let effectiveSurface = badgeContainer.backgroundColor.composited(over: theme.canvasBackground)
                let ratio = badgeLabel.textColor.wcagContrastRatio(over: effectiveSurface)

                #expect(
                    ratio >= 4.5,
                    "Expected pendingBadgeLabel contrast >= 4.5 for \(preset)/\(appearance), got \(ratio)"
                )
                #expect(badgeContainer.borderWidth == DesignTokens.strokeHairline)
                checkedThemeCount += 1
            }
        }
        #expect(checkedThemeCount == 10)
    }

    @Test("Expand toggle button synchronizes accessibilityLabel and accessibilityValue across state transitions")
    func expandToggleAccessibilityStateTransitions() {
        _ = NSApplication.shared
        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        let expandBtn = panel.expandToggleButtonForTesting

        let expandLabel = GotooL10n.text("bottomAIPanel.expandTooltip", defaultValue: "Expand bottom panel height")
        let restoreLabel = GotooL10n.text("bottomAIPanel.restoreHeightTooltip", defaultValue: "Restore default height")

        #expect(expandBtn.isToggledOn == false)
        #expect(expandBtn.toolTip == expandLabel)
        #expect(expandBtn.accessibilityLabel() == expandLabel)
        #expect((expandBtn.accessibilityValue() as? Int) == 0)

        panel.setExpandedState(true)
        #expect(expandBtn.isToggledOn == true)
        #expect(expandBtn.toolTip == restoreLabel)
        #expect(expandBtn.accessibilityLabel() == restoreLabel)
        #expect((expandBtn.accessibilityValue() as? Int) == 1)

        // Calling again with unchanged state keeps synchronized state without altering label/value
        panel.setExpandedState(true)
        #expect(expandBtn.isToggledOn == true)
        #expect(expandBtn.accessibilityLabel() == restoreLabel)
        #expect((expandBtn.accessibilityValue() as? Int) == 1)

        // Silent state sync back to collapsed still updates toggle state and label
        panel.setExpandedState(false, announce: false)
        #expect(expandBtn.isToggledOn == false)
        #expect(expandBtn.toolTip == expandLabel)
        #expect(expandBtn.accessibilityLabel() == expandLabel)
        #expect((expandBtn.accessibilityValue() as? Int) == 0)
    }

    @Test("Pending badge label exposes descriptive accessibilityLabel while keeping compact visible text")
    func pendingBadgeDescriptiveAccessibilityLabel() {
        _ = NSApplication.shared
        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        let badgeContainer = panel.pendingBadgeContainerForTesting
        let badgeLabel = panel.pendingBadgeLabelForTesting

        let pendingFormat = GotooL10n.text(
            "bottomAIPanel.pendingInboxDescription",
            defaultValue: "Smart Inbox has %d pending suggestions"
        )
        panel.updatePendingInboxCount(3)
        #expect(panel.pendingBadgeTextForTesting == "3")
        #expect(badgeContainer.toolTip == String(format: pendingFormat, 3))
        #expect(badgeLabel.accessibilityLabel() == String(format: pendingFormat, 3))
        #expect(badgeLabel.isAccessibilityElement() == true)

        panel.updatePendingInboxCount(120)
        #expect(panel.pendingBadgeTextForTesting == "99+")
        #expect(badgeContainer.toolTip == String(format: pendingFormat, 120))
        #expect(badgeLabel.accessibilityLabel() == String(format: pendingFormat, 120))

        panel.updatePendingInboxCount(0)
        #expect(panel.pendingBadgeTextForTesting == "")
        #expect(badgeContainer.toolTip == nil)
        #expect(badgeLabel.accessibilityLabel() == "")
        #expect(badgeLabel.isAccessibilityElement() == false)
    }

    @Test("BottomAIPanelView conforms to TextScaleResponsive and scales header heights without clipping at 100%, 150%, and 200%")
    func headerScalesWithoutClippingAcrossTextScales() {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        #expect(panel is any TextScaleResponsive)

        panel.setContextText("Downloads")
        panel.updatePendingInboxCount(120)
        panel.layoutSubtreeIfNeeded()

        let badgeContainer = panel.pendingBadgeContainerForTesting
        let badgeLabel = panel.pendingBadgeLabelForTesting
        let contextLabel = panel.contextLabelForTesting
        let collapseHintLabel = panel.collapseHintLabelForTesting
        let modeSeg = panel.modeSwitcherForTesting

        // Exact 100% baseline geometry
        #expect(panel.headerBarFrame.height == 34)
        #expect(modeSeg.frame.height == 24)
        #expect(badgeContainer.frame.height == 16)
        #expect(badgeContainer.cornerRadius == 8)
        #expect(contextLabel.frame.height == 22)
        #expect(collapseHintLabel.frame.height == 22)

        // 150% and 200% live text scale refresh
        for scale in [CGFloat(1.5), CGFloat(2.0)] {
            DesignTokens.configureTextScale(scale)
            DesignTokens.refreshFonts(in: panel)
            panel.layoutSubtreeIfNeeded()

            let badgeLineH = ceil(badgeLabel.font.ascender - badgeLabel.font.descender)
            let contextLineH = ceil(contextLabel.font.ascender - contextLabel.font.descender)
            let collapseFont = collapseHintLabel.font ?? DesignTokens.fontMedium(11)
            let collapseLineH = ceil(collapseFont.ascender - collapseFont.descender)

            #expect(badgeContainer.frame.height >= max(DesignTokens.scaledDimension(16), badgeLineH))
            #expect(badgeContainer.frame.width >= DesignTokens.scaledDimension(18))
            #expect(badgeContainer.cornerRadius == badgeContainer.frame.height / 2)
            #expect(contextLabel.frame.height >= max(DesignTokens.scaledDimension(22), contextLineH))
            #expect(collapseHintLabel.frame.height >= max(DesignTokens.scaledDimension(22), collapseLineH))
            #expect(modeSeg.frame.height >= max(DesignTokens.scaledDimension(24), modeSeg.intrinsicContentSize.height))
            #expect(panel.headerBarFrame.height >= max(DesignTokens.scaledDimension(34), modeSeg.frame.height + 10))

            let resizeRect = panel.resizeBarForTesting.convert(panel.resizeBarForTesting.bounds, to: panel)
            let modeSegRect = modeSeg.convert(modeSeg.bounds, to: panel)
            let badgeRect = badgeContainer.convert(badgeContainer.bounds, to: panel)
            #expect(resizeRect.intersects(modeSegRect) == false)
            #expect(resizeRect.intersects(badgeRect) == false)
        }

        // Compact width (< 640pt) at 200% scale keeps non-overlapping header layout
        panel.frame = NSRect(x: 0, y: 0, width: 480, height: BottomAIPanelView.defaultHeight)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isCompactHeaderMode == true)
        #expect(panel.headerBarFrame.height >= max(DesignTokens.scaledDimension(34), modeSeg.frame.height + 10))

        let compactResizeRect = panel.resizeBarForTesting.convert(panel.resizeBarForTesting.bounds, to: panel)
        let compactModeRect = modeSeg.convert(modeSeg.bounds, to: panel)
        let compactBadgeRect = badgeContainer.convert(badgeContainer.bounds, to: panel)
        let heightBtnRect = panel.heightMenuButtonForTesting.convert(panel.heightMenuButtonForTesting.bounds, to: panel)
        #expect(compactResizeRect.intersects(compactModeRect) == false)
        #expect(compactResizeRect.intersects(compactBadgeRect) == false)
        #expect(compactBadgeRect.intersects(heightBtnRect) == false)

        // Restoring to 100% returns exact baseline geometry
        DesignTokens.configureTextScale(1.0)
        DesignTokens.refreshFonts(in: panel)
        panel.frame = NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.headerBarFrame.height == 34)
        #expect(modeSeg.frame.height == 24)
        #expect(badgeContainer.frame.height == 16)
        #expect(badgeContainer.cornerRadius == 8)
        #expect(contextLabel.frame.height == 22)
        #expect(collapseHintLabel.frame.height == 22)
    }
}
