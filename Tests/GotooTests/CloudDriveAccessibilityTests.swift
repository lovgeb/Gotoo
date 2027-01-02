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

        let selectedValue = GotooL10n.text("cloud.accessibility.selected", defaultValue: "Selected")
        let unselectedValue = GotooL10n.text("cloud.accessibility.unselected", defaultValue: "Not Selected")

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

    @MainActor
    @Test("Switching between Dropbox and OneDrive isolates drafts and loadForEditing locks provider switching")
    func providerDraftIsolationAndEditModeLock() {
        _ = NSApplication.shared
        let controller = CloudDriveWindowController()
        defer { controller.close() }

        controller.selectProviderForTesting(.dropbox)
        controller.oauthNameFieldForTesting.stringValue = "Work Dropbox"
        controller.setOAuthClientIDForTesting("dbx-app-key-001")
        controller.oauthClientSecretFieldForTesting.stringValue = "dbx-secret-001"
        controller.oauthAccessTokenFieldForTesting.stringValue = "dbx-access-001"
        controller.oauthRefreshTokenFieldForTesting.stringValue = "dbx-refresh-001"

        // Switching to OneDrive shows clean empty credential fields and clears editingAccountID
        controller.selectProviderForTesting(.oneDrive)
        #expect(controller.selectedProviderForTesting == .oneDrive)
        #expect(controller.editingAccountIDForTesting == nil)
        #expect(controller.oauthClientIDFieldForTesting.stringValue.isEmpty)
        #expect(controller.oauthClientSecretFieldForTesting.stringValue.isEmpty)
        #expect(controller.oauthAccessTokenFieldForTesting.stringValue.isEmpty)
        #expect(controller.oauthRefreshTokenFieldForTesting.stringValue.isEmpty)
        #expect(
            controller.oauthNameFieldForTesting.stringValue
                == GotooL10n.text("cloud.onedrive.defaultName", defaultValue: "My OneDrive")
        )

        controller.oauthNameFieldForTesting.stringValue = "Personal OneDrive"
        controller.setOAuthClientIDForTesting("od-client-002")
        controller.oauthClientSecretFieldForTesting.stringValue = "od-secret-002"

        // Switching back to Dropbox restores the Dropbox draft without OneDrive bleed
        controller.selectProviderForTesting(.dropbox)
        #expect(controller.oauthNameFieldForTesting.stringValue == "Work Dropbox")
        #expect(controller.oauthClientIDFieldForTesting.stringValue == "dbx-app-key-001")
        #expect(controller.oauthClientSecretFieldForTesting.stringValue == "dbx-secret-001")
        #expect(controller.oauthAccessTokenFieldForTesting.stringValue == "dbx-access-001")
        #expect(controller.oauthRefreshTokenFieldForTesting.stringValue == "dbx-refresh-001")

        // Editing an existing saved account locks providerSegmented to the account's original provider
        let savedDropbox = CloudDriveAccount(
            provider: .dropbox,
            displayName: "Saved Dropbox",
            customClientID: "saved-dbx-key"
        )
        controller.loadForEditing(savedDropbox)
        #expect(controller.selectedProviderForTesting == .dropbox)
        #expect(controller.editingAccountIDForTesting == savedDropbox.id)
        #expect(!controller.providerSegmentedForTesting.isEnabled)

        controller.selectProviderForTesting(.oneDrive)
        #expect(controller.selectedProviderForTesting == .dropbox)
        #expect(controller.editingAccountIDForTesting == savedDropbox.id)
        #expect(controller.oauthClientIDFieldForTesting.stringValue == "saved-dbx-key")
    }

    @MainActor
    @Test("OAuth setup guidance shows fixed Redirect URI, scopes, and inline Cancel Authorization during wait")
    func oauthSetupGuidanceAndCancelAuthorization() async throws {
        _ = NSApplication.shared
        let controller = CloudDriveWindowController()
        defer { controller.close() }

        controller.selectProviderForTesting(.dropbox)
        #expect(!controller.oauthSignInButtonForTesting.isEnabled)
        #expect(controller.oauthCancelButtonForTesting.isHidden)
        #expect(controller.oauthRedirectURILabelForTesting.stringValue == LoopbackOAuthListener.defaultFixedRedirectURI)
        #expect(controller.oauthRedirectURILabelForTesting.stringValue == "http://127.0.0.1:53682/oauth2callback")
        #expect(controller.oauthScopesLabelForTesting.stringValue.contains(DropboxClient.recommendedScopes))
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(controller.oauthSetupGuideBoxForTesting.borderWidth == DesignTokens.strokeHairline)
        }

        controller.selectProviderForTesting(.oneDrive)
        #expect(!controller.oauthSignInButtonForTesting.isEnabled)
        #expect(controller.oauthRedirectURILabelForTesting.stringValue == "http://127.0.0.1:53682/oauth2callback")
        #expect(controller.oauthScopesLabelForTesting.stringValue.contains(OneDriveClient.defaultScope))

        controller.copyRedirectURIForTesting()
        #expect(NSPasteboard.general.string(forType: .string) == "http://127.0.0.1:53682/oauth2callback")

        controller.setOAuthClientIDForTesting("onedrive-client-id-123")
        #expect(controller.oauthSignInButtonForTesting.isEnabled)

        var launchCount = 0
        controller.providerOAuthHandlerForTesting = { _, _, _, _ in
            launchCount += 1
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return .failure(FileOpError(message: "cancelled"))
            }
            return .failure(FileOpError(message: "timeout"))
        }

        controller.startProviderOAuthForTesting()
        #expect(controller.isOAuthInProgressForTesting)
        #expect(!controller.oauthSignInButtonForTesting.isEnabled)
        #expect(!controller.oauthCancelButtonForTesting.isHidden)
        #expect(controller.oauthCancelButtonForTesting.isEnabled)

        // Duplicate clicks while in-progress are ignored
        controller.startProviderOAuthForTesting()
        await Task.yield()
        #expect(launchCount == 1)

        // Cancelling stops the wait immediately and restores idle state
        controller.cancelProviderOAuthForTesting()
        #expect(!controller.isOAuthInProgressForTesting)
        #expect(controller.oauthSignInButtonForTesting.isEnabled)
        #expect(controller.oauthCancelButtonForTesting.isHidden)
        #expect(
            controller.statusLabelForTesting.stringValue
                == GotooL10n.text("cloud.oauth.status.cancelled", defaultValue: "Authorization cancelled")
        )
    }

    @MainActor
    @Test("CloudDriveWindowController renders localized English chrome with no mixed CJK text under default locale")
    func englishLocaleConsistency() {
        _ = NSApplication.shared
        let controller = CloudDriveWindowController()
        defer { controller.close() }

        func containsCJK(_ text: String) -> Bool {
            text.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }

        #expect(!containsCJK(controller.statusLabelForTesting.stringValue))
        #expect(!containsCJK(controller.advancedToggleButtonForTesting.title))
        #expect(!containsCJK(controller.colorPickerStackForTesting.accessibilityLabel() ?? ""))
        for button in controller.footerButtonsForTesting {
            #expect(!containsCJK(button.title))
        }

        controller.selectProviderForTesting(.dropbox)
        #expect(!containsCJK(controller.oauthSignInButtonForTesting.title))
        #expect(!containsCJK(controller.oauthCancelButtonForTesting.title))
        #expect(!containsCJK(controller.oauthCopyRedirectURIButtonForTesting.title))
        #expect(!containsCJK(controller.oauthSetupHintLabelForTesting.stringValue))
        #expect(!containsCJK(controller.oauthScopesLabelForTesting.stringValue))
    }
}
