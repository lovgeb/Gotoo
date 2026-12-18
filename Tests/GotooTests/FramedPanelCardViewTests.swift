import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("FramedPanelCardView and PanelChromeStyle")
struct FramedPanelCardViewTests {

    @MainActor
    @Test("FramedPanelCardView applies dockedHairline preset metrics in light and dark themes")
    func dockedHairlinePresetLightAndDark() {
        let card = FramedPanelCardView(frame: NSRect(x: 0, y: 0, width: 280, height: 360))
        let light = ResolvedTheme.resolve(preset: .classic, isDark: false)
        let dark = ResolvedTheme.resolve(preset: .classic, isDark: true)

        card.applyTheme(light, style: .dockedHairline, surfaceColor: light.canvasBackground)
        #expect(card.cardContainerForTesting.layer?.borderWidth == DesignTokens.strokeHairline)
        #expect(card.cardContainerForTesting.layer?.borderColor == light.hairline.cgColor)
        #expect(card.cardContainerForTesting.layer?.backgroundColor == light.canvasBackground.cgColor)
        #expect(card.cardContainerForTesting.innerRimLayer.isHidden == true)
        #expect(card.cardContainerForTesting.innerRimLayer.borderColor == light.paneInnerRim.cgColor)
        #expect(card.shadowHostForTesting.layer?.shadowRadius == 2.5)
        #expect(card.shadowHostForTesting.layer?.shadowOffset == CGSize(width: 0, height: -1))
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - 0.035) <= 0.001)

        card.applyTheme(dark, style: .dockedHairline, surfaceColor: dark.surfaceBackground)
        #expect(card.cardContainerForTesting.layer?.borderWidth == DesignTokens.strokeHairline)
        #expect(card.cardContainerForTesting.layer?.borderColor == dark.paneBorderOuter.cgColor)
        #expect(card.cardContainerForTesting.layer?.backgroundColor == dark.surfaceBackground.cgColor)
        #expect(card.cardContainerForTesting.innerRimLayer.isHidden == false)
        #expect(card.cardContainerForTesting.innerRimLayer.borderColor == dark.paneInnerRim.cgColor)
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - 0.16) <= 0.001)
    }

    @MainActor
    @Test("FramedPanelCardView applies dockedElevatedPane and borderColorOverride accurately")
    func dockedElevatedPaneAndBorderOverride() {
        let card = FramedPanelCardView(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
        let light = ResolvedTheme.resolve(preset: .classic, isDark: false)

        card.applyTheme(light, style: .dockedElevatedPane, surfaceColor: light.canvasBackground)
        #expect(card.cardContainerForTesting.layer?.borderWidth == 0.75)
        #expect(card.cardContainerForTesting.layer?.borderColor == light.paneBorderOuter.cgColor)
        #expect(card.cardContainerForTesting.innerRimLayer.isHidden == false)
        #expect(card.shadowHostForTesting.layer?.shadowRadius == 4.5)
        #expect(card.shadowHostForTesting.layer?.shadowOffset == CGSize(width: 0, height: -2))
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - light.paneShadowOpacity) <= 0.001)

        card.applyTheme(
            light,
            style: .dockedElevatedPane,
            surfaceColor: light.canvasBackground,
            borderColorOverride: light.warning
        )
        #expect(card.cardContainerForTesting.layer?.borderColor == light.warning.cgColor)
    }

    @MainActor
    @Test("FramedPanelCardView applies floatingPopup preset and toggles showsShadow")
    func floatingPopupAndShowsShadowToggle() {
        let card = FramedPanelCardView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        let dark = ResolvedTheme.resolve(preset: .classic, isDark: true)
        let light = ResolvedTheme.resolve(preset: .classic, isDark: false)

        card.applyTheme(dark, style: .floatingPopup, surfaceColor: dark.surfaceRaised)
        #expect(card.cardContainerForTesting.layer?.borderWidth == 0.75)
        #expect(card.cardContainerForTesting.layer?.borderColor == dark.paneBorderOuter.cgColor)
        #expect(card.cardContainerForTesting.layer?.backgroundColor == dark.surfaceRaised.cgColor)
        #expect(card.cardContainerForTesting.innerRimLayer.isHidden == false)
        #expect(card.shadowHostForTesting.layer?.shadowRadius == 10)
        #expect(card.shadowHostForTesting.layer?.shadowOffset == CGSize(width: 0, height: -4))
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - 0.42) <= 0.001)

        card.applyTheme(light, style: .floatingPopup, surfaceColor: light.surfaceRaised)
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - 0.20) <= 0.001)

        card.showsShadow = false
        #expect(card.shadowHostForTesting.layer?.shadowOpacity == 0)
        #expect(card.shadowHostForTesting.layer?.shadowRadius == 0)

        card.showsShadow = true
        #expect(abs((card.shadowHostForTesting.layer?.shadowOpacity ?? 0) - 0.20) <= 0.001)
        #expect(card.shadowHostForTesting.layer?.shadowRadius == 10)
    }

    @MainActor
    @Test("FramedPanelCardView keeps innerRimFrame inset by 0.75 from cardContainerBounds across resizes")
    func innerRimFrameTracksResizes() {
        let card = FramedPanelCardView(frame: NSRect(x: 0, y: 0, width: 220, height: 340))
        for size in [NSSize(width: 220, height: 340), NSSize(width: 400, height: 520), NSSize(width: 260, height: 180)] {
            card.frame = NSRect(origin: .zero, size: size)
            card.layoutSubtreeIfNeeded()
            let expectedRim = card.cardContainerBounds.insetBy(dx: 0.75, dy: 0.75)
            #expect(abs(card.innerRimFrame.minX - expectedRim.minX) <= 0.5)
            #expect(abs(card.innerRimFrame.minY - expectedRim.minY) <= 0.5)
            #expect(abs(card.innerRimFrame.width - expectedRim.width) <= 0.5)
            #expect(abs(card.innerRimFrame.height - expectedRim.height) <= 0.5)
        }
    }
}
