import AppKit
import Testing

@testable import GotooCore

@Suite(.serialized)
struct CloudDriveAccessibilityTests {

    @MainActor
    @Test("providerSegmented exposes localized accessibilityLabel, radioGroup role, and radioButton children")
    func providerSegmentedAccessibilityContract() throws {
        _ = NSApplication.shared
        let controller = CloudDriveWindowController()
        defer { controller.close() }

        let segmented = controller.providerSegmentedForTesting
        let label = segmented.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!label.isEmpty)
        #expect(segmented.accessibilityRole() == .radioGroup)

        let children = try #require(segmented.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(children.count == CloudProviderKind.allCases.count)
        for child in children {
            #expect(child.accessibilityRole() == .radioButton)
        }
    }

    @MainActor
    @Test("All 4 disclosure buttons expose accurate expanded state and post notifications when toggled")
    func disclosureButtonsExpandedStateAndNotifications() {
        _ = NSApplication.shared
        let bundled = GoogleDriveClient.BundledOAuthConfiguration(
            clientID: "bundled-client.apps.googleusercontent.com",
            clientSecret: "bundled-secret"
        )
        let controller = CloudDriveWindowController(bundledGoogleOAuthConfig: bundled)
        defer { controller.close() }

        var posted: [(ObjectIdentifier, NSAccessibility.Notification)] = []
        controller.onDisclosureAccessibilityNotificationForTesting = { button, notification in
            posted.append((ObjectIdentifier(button), notification))
        }

        let googleCustomBtn = controller.googleCustomOAuthToggleButtonForTesting
        let googleManualBtn = controller.googleManualToggleButtonForTesting
        let panManualBtn = controller.panManualToggleButtonForTesting
        let advancedBtn = controller.advancedToggleButtonForTesting

        #expect(!googleCustomBtn.isAccessibilityExpanded())
        #expect(!googleManualBtn.isAccessibilityExpanded())
        #expect(!panManualBtn.isAccessibilityExpanded())
        #expect(!advancedBtn.isAccessibilityExpanded())

        controller.toggleGoogleCustomOAuthForTesting()
        #expect(googleCustomBtn.isAccessibilityExpanded())
        controller.toggleGoogleCustomOAuthForTesting()
        #expect(!googleCustomBtn.isAccessibilityExpanded())

        controller.toggleGoogleManualForTesting()
        #expect(googleManualBtn.isAccessibilityExpanded())

        controller.toggleAdvancedForTesting()
        #expect(advancedBtn.isAccessibilityExpanded())

        controller.selectProviderForTesting(.cloud123)
        controller.togglePanManualForTesting()
        #expect(panManualBtn.isAccessibilityExpanded())

        let googleCustomNotified = posted.contains { $0.0 == ObjectIdentifier(googleCustomBtn) && $0.1 == .valueChanged }
        let googleManualNotified = posted.contains { $0.0 == ObjectIdentifier(googleManualBtn) && $0.1 == .valueChanged }
        let panManualNotified = posted.contains { $0.0 == ObjectIdentifier(panManualBtn) && $0.1 == .valueChanged }
        let advancedNotified = posted.contains { $0.0 == ObjectIdentifier(advancedBtn) && $0.1 == .valueChanged }
        #expect(googleCustomNotified)
        #expect(googleManualNotified)
        #expect(panManualNotified)
        #expect(advancedNotified)
    }

    @MainActor
    @Test("Window clamps to 1280x800 visibleFrame at 200% text scale with scrollable form and pinned header/footer")
    func scrollableLayoutBoundedAt200PercentScale() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let unconfigured = GoogleDriveClient.BundledOAuthConfiguration(clientID: nil, clientSecret: nil)
        let controller = CloudDriveWindowController(bundledGoogleOAuthConfig: unconfigured)
        defer { controller.close() }

        let compactScreen = NSRect(x: 0, y: 0, width: 1280, height: 800)
        controller.visibleScreenFrameOverrideForTesting = compactScreen
        controller.setSectionsExpandedForTesting(googleCustomOAuth: true, googleManual: true, advanced: true)
        controller.setQuotaForTesting(
            CloudQuotaInfo(
                usedBytes: 512_000_000,
                totalBytes: 15_000_000_000,
                accountEmailOrName: "user@example.com"
            )
        )

        let win = try #require(controller.window)
        let content = try #require(win.contentView)
        #expect(win.styleMask.contains(.resizable))

        AppState.shared.applyTextScale(2.0)
        content.layoutSubtreeIfNeeded()

        #expect(win.frame.height <= compactScreen.height)
        #expect(win.frame.width <= compactScreen.width)

        let scrollView = controller.formScrollViewForTesting
        let documentView = controller.formDocumentViewForTesting
        #expect(scrollView.hasVerticalScroller)
        #expect(documentView.frame.height > scrollView.contentSize.height)

        let segmentedFrame = controller.providerSegmentedForTesting.frame
        #expect(segmentedFrame.minY >= 0)
        #expect(segmentedFrame.maxY <= content.bounds.height)

        for button in controller.footerButtonsForTesting {
            let rect = button.convert(button.bounds, to: content)
            #expect(rect.minX >= 0)
            #expect(rect.maxX <= content.bounds.width)
            #expect(rect.minY >= 0)
            #expect(rect.maxY <= content.bounds.height)
        }

        AppState.shared.applyTextScale(1.0)
        content.layoutSubtreeIfNeeded()
        #expect(content.bounds.width == 540)
    }

    @MainActor
    @Test("Status label achieves at least 4.5:1 contrast across light and dark themes for all StatusTones")
    func statusLabelContrastAcrossThemes() throws {
        _ = NSApplication.shared
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        defer {
            AppState.shared.updateSettings {
                $0.themePreset = prevPreset
                $0.appearanceMode = prevAppearance
            }
        }

        let controller = CloudDriveWindowController()
        defer { controller.close() }

        let themeCases: [(ThemePreset, AppearanceMode)] = [
            (.classic, .light),
            (.neutral, .light),
            (.classic, .dark),
            (.neutral, .dark),
        ]
        let tones: [CloudDriveWindowController.StatusTone] = [.info, .success, .warning, .error]

        for (preset, appearance) in themeCases {
            AppState.shared.updateSettings {
                $0.themePreset = preset
                $0.appearanceMode = appearance
            }
            let theme = AppState.shared.resolvedTheme
            for tone in tones {
                controller.setStatusForTesting("Status check", kind: tone)
                let labelColor = try #require(controller.statusLabelForTesting.textColor)
                let contrast = labelColor.wcagContrastRatio(over: theme.windowBackground)
                #expect(contrast >= 4.5)
            }
        }
    }

    @MainActor
    @Test("colorStack exposes consistent radioButton semantics, swatch focus rings, and preserved first responder")
    func colorStackSemanticsFocusRingsAndPreservedResponder() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        }

        let controller = CloudDriveWindowController()
        defer { controller.close() }
        let win = try #require(controller.window)

        let items = controller.colorPickerButtonsForTesting
        #expect(items.count == LocationColorPalette.options.count + 1)

        let selectedValue = GotooL10n.text("common.accessibility.selected", defaultValue: "Selected")
        let unselectedValue = GotooL10n.text("common.accessibility.unselected", defaultValue: "Not selected")

        // Default selection (nil) should mark the default button selected with consistent radioButton semantics
        for item in items {
            let expectedSelected = (item.hex == nil)
            #expect(item.button.accessibilityRole() == .radioButton)
            #expect(item.button.isAccessibilitySelected() == expectedSelected)
            #expect((item.button.accessibilityValue() as? String) == (expectedSelected ? selectedValue : unselectedValue))
        }

        // Selecting a palette swatch updates all radio buttons consistently
        let targetHex = try #require(LocationColorPalette.options.first?.hex)
        controller.selectColorForTesting(targetHex)
        for item in items {
            let expectedSelected = item.hex?.caseInsensitiveCompare(targetHex) == .orderedSame
            #expect(item.button.accessibilityRole() == .radioButton)
            #expect(item.button.isAccessibilitySelected() == expectedSelected)
            #expect((item.button.accessibilityValue() as? String) == (expectedSelected ? selectedValue : unselectedValue))
        }

        // Focusing a GotooHoverButton swatch via keyboard activates its focus ring and clears when focus leaves
        let firstSwatch = try #require(items.compactMap { $0.hex != nil ? ($0.button as? GotooHoverButton) : nil }.first)
        #expect(!controller.showsKeyboardFocusRingForTesting(for: firstSwatch))
        #expect(win.makeFirstResponder(firstSwatch))
        #expect(controller.showsKeyboardFocusRingForTesting(for: firstSwatch))

        let advancedBtn = controller.advancedToggleButtonForTesting
        #expect(win.makeFirstResponder(advancedBtn))
        #expect(!controller.showsKeyboardFocusRingForTesting(for: firstSwatch))

        // Toggling disclosure preserves first responder on the disclosure button
        controller.toggleAdvancedForTesting()
        #expect(win.firstResponder === advancedBtn)

        // Switching provider preserves first responder on providerSegmented
        let segmented = controller.providerSegmentedForTesting
        #expect(win.makeFirstResponder(segmented))
        controller.selectProviderForTesting(.cloud123)
        #expect(win.firstResponder === segmented)
    }
}
