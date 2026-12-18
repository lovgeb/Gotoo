import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Preferences Scaled Rows & Focus Restoration Tests", .serialized)
struct PreferencesScaledRowsAndFocusTests {

    @MainActor
    private func collectSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: collectSubviews(in: sub))
        }
        return result
    }

    @MainActor
    private func findView(in root: NSView, identifier rawValue: String) -> NSView? {
        if root.identifier?.rawValue == rawValue {
            return root
        }
        for sub in root.subviews {
            if let found = findView(in: sub, identifier: rawValue) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func activeControlView(in window: NSWindow) -> NSView? {
        guard let responder = window.firstResponder else { return nil }
        if let textView = responder as? NSTextView, let ownerField = textView.delegate as? NSTextField {
            return ownerField
        }
        return responder as? NSView
    }

    @MainActor
    @Test("Preferences header and setting rows scale dynamically at 1.0x, 1.5x, and 2.0x without label clipping")
    func scaledHeaderAndRowsGrowWithoutClippingAt100_150_200() throws {
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
        }

        let pagesToCheck: [PreferencesPageID] = [
            .general,
            .interface,
            .themes,
            .terminal,
            .ai,
            .locations,
            .remoteHosts,
            .developer,
        ]

        for page in pagesToCheck {
            var docHeights: [CGFloat] = []
            for scale in [1.0, 1.5, 2.0] {
                AppState.shared.applyTextScale(scale)
                prefs.applyTheme()
                prefs.showPage(page)

                let detail = prefs.detailContainerForTesting
                let titleLabel = prefs.headerTitleLabelForTesting
                let subtitleLabel = prefs.headerSubtitleLabelForTesting
                let hairline = prefs.headerHairlineForTesting

                #expect(titleLabel.frame.height > 0)
                #expect(subtitleLabel.frame.height > 0)
                #expect(titleLabel.frame.maxY <= detail.bounds.height + 1.0)
                #expect(titleLabel.frame.minY >= subtitleLabel.frame.maxY - 1.0)
                #expect(subtitleLabel.frame.minY >= hairline.frame.maxY - 1.0)
                #expect(hairline.frame.height == DesignTokens.strokeHairline)

                let doc = prefs.bodyDocForTesting
                docHeights.append(doc.frame.height)

                for groupBox in doc.subviews {
                    for row in groupBox.subviews where row.isFlipped && !row.isHidden {
                        for sub in row.subviews {
                            guard let label = sub as? NSTextField,
                                !label.isHidden,
                                !label.isEditable,
                                !label.stringValue.isEmpty
                            else { continue }
                            #expect(
                                label.frame.minY >= -1.0 && label.frame.maxY <= row.bounds.height + 1.0,
                                "Label '\(label.stringValue)' clipped in page \(page) at \(scale)x: frame=\(label.frame) rowH=\(row.bounds.height)"
                            )
                        }
                    }
                }
            }

            #expect(docHeights.count == 3)
            #expect(docHeights[1] > docHeights[0], "Page \(page) did not grow from 1.0x (\(docHeights[0])) to 1.5x (\(docHeights[1]))")
            #expect(docHeights[2] > docHeights[1], "Page \(page) did not grow from 1.5x (\(docHeights[1])) to 2.0x (\(docHeights[2]))")
        }
    }

    @MainActor
    @Test("Per-Path AI Permissions rows scale dynamically and expose folder-specific delete button accessibilityLabel")
    func perPathAIPermissionRowsScaleAndExposeFolderSpecificRemoveAccessibilityLabel() throws {
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
        }

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooClientDocs", permission: .allowCloud)
        let rule2 = AIPathPermissionRule(path: "/tmp/GotooPrivateVault", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.pathPermissionRules = [rule1, rule2]
        }

        var rule1RowHeights: [CGFloat] = []
        for scale in [1.0, 1.5, 2.0] {
            AppState.shared.applyTextScale(scale)
            prefs.applyTheme()
            prefs.showPage(.ai)

            let detail = prefs.detailContainerForTesting
            let delBtn1 = try #require(findView(in: detail, identifier: "aipathrule:\(rule1.id.uuidString)") as? NSButton)
            let delBtn2 = try #require(findView(in: detail, identifier: "aipathrule:\(rule2.id.uuidString)") as? NSButton)
            let permPill1 = try #require(findView(in: detail, identifier: "aipathrule.perm:\(rule1.id.uuidString)"))

            let delA11y1 = try #require(delBtn1.accessibilityLabel())
            let delA11y2 = try #require(delBtn2.accessibilityLabel())
            let permA11y1 = try #require(permPill1.accessibilityLabel())
            #expect(delA11y1.contains("GotooClientDocs"))
            #expect(delA11y2.contains("GotooPrivateVault"))
            #expect(permA11y1.contains("GotooClientDocs"))

            let row = try #require(delBtn1.superview)
            rule1RowHeights.append(row.bounds.height)

            for sub in row.subviews {
                guard let label = sub as? NSTextField, !label.isHidden, !label.stringValue.isEmpty else { continue }
                #expect(label.frame.minY >= -1.0 && label.frame.maxY <= row.bounds.height + 1.0)
                #expect(!label.frame.intersects(permPill1.frame))
                #expect(!label.frame.intersects(delBtn1.frame))
            }
        }

        #expect(rule1RowHeights.count == 3)
        #expect(rule1RowHeights[1] > rule1RowHeights[0])
        #expect(rule1RowHeights[2] > rule1RowHeights[1])
    }

    @MainActor
    @Test("In-place showPage rebuilds retain focus across privacyMode, permPill, textScale, font reset, and text fields")
    func inPlaceShowPageRetainsFocusAcrossRebuilds() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooFocusRule", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = [rule1]
            s.terminalFontFamily = "Menlo"
        }

        // 1. privacyMode segmented pill on .ai
        prefs.showPage(.ai)
        let privacySeg = try #require(
            collectSubviews(in: detail).compactMap { $0 as? GotooSegmentedPill }.first { view in
                view.identifier?.rawValue.hasPrefix("aipathrule.perm:") == false
            }
        )
        let privacyID = try #require(privacySeg.identifier)
        #expect(win.makeFirstResponder(privacySeg))
        privacySeg.onSelect?(1)

        let restoredPrivacy = try #require(activeControlView(in: win))
        #expect(restoredPrivacy.isDescendant(of: detail))
        #expect(restoredPrivacy.identifier == privacyID)
        #expect(restoredPrivacy !== privacySeg)

        // 2. Per-Path AI permission pill on .ai
        let permID = "aipathrule.perm:\(rule1.id.uuidString)"
        let permPill = try #require(findView(in: detail, identifier: permID) as? GotooSegmentedPill)
        #expect(win.makeFirstResponder(permPill))
        permPill.onSelect?(1)

        let restoredPerm = try #require(activeControlView(in: win))
        #expect(restoredPerm.isDescendant(of: detail))
        #expect(restoredPerm.identifier?.rawValue == permID)
        #expect(restoredPerm !== permPill)

        // 3. Text field with active NSTextView field editor on .ai
        let capsuleField = try #require(collectSubviews(in: detail).compactMap { $0 as? GotooCapsuleTextField }.first)
        let textFieldID = try #require(capsuleField.textField.identifier)
        #expect(win.makeFirstResponder(capsuleField.textField))
        prefs.showPage(.ai, preserveScroll: true)

        let restoredField = try #require(activeControlView(in: win))
        #expect(restoredField.isDescendant(of: detail))
        #expect(restoredField.identifier == textFieldID)

        // 4. Text scale change via applyTextScale + applyTheme on .interface
        prefs.showPage(.interface)
        let textScaleSeg = try #require(findView(in: detail, identifier: "prefs.interface.textScale.seg") as? GotooSegmentedPill)
        #expect(win.makeFirstResponder(textScaleSeg))
        AppState.shared.applyTextScale(1.5)
        prefs.applyTheme()

        let restoredScaleSeg = try #require(activeControlView(in: win))
        #expect(restoredScaleSeg.isDescendant(of: detail))
        #expect(restoredScaleSeg.identifier?.rawValue == "prefs.interface.textScale.seg")
        #expect(restoredScaleSeg !== textScaleSeg)

        // 5. Terminal font reset on .terminal: focused picker stays focused; focused disabled reset falls back in detail
        prefs.showPage(.terminal)
        let picker = try #require(findView(in: detail, identifier: "fontpicker.terminal"))
        let resetBtn = try #require(findView(in: detail, identifier: "fontpicker.terminal.reset") as? NSButton)
        #expect(resetBtn.isEnabled)
        #expect(win.makeFirstResponder(picker))
        resetBtn.performClick(nil)

        let restoredPicker = try #require(activeControlView(in: win))
        #expect(restoredPicker.isDescendant(of: detail))
        #expect(restoredPicker.identifier?.rawValue == "fontpicker.terminal")

        AppState.shared.updateSettings { $0.terminalFontFamily = "Menlo" }
        prefs.showPage(.terminal, preserveScroll: true)
        let resetBtn2 = try #require(findView(in: detail, identifier: "fontpicker.terminal.reset") as? NSButton)
        #expect(resetBtn2.isEnabled)
        #expect(win.makeFirstResponder(resetBtn2))
        resetBtn2.performClick(nil)

        let fallbackAfterReset = try #require(activeControlView(in: win))
        #expect(fallbackAfterReset.isDescendant(of: detail))
        #expect(fallbackAfterReset !== prefs.sidebarTableForTesting)
    }

    @MainActor
    @Test("Deleting a focused Per-Path AI permission rule moves focus to an eligible neighbor inside detailContainer")
    func deletingFocusedPerPathRuleFallsBackToNeighborInDetailContainer() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let originalSettings = AppState.shared.settings
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooDeleteFirst", permission: .allowCloud)
        let rule2 = AIPathPermissionRule(path: "/tmp/GotooDeleteSecond", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.pathPermissionRules = [rule1, rule2]
        }

        prefs.showPage(.ai)
        let delBtn1 = try #require(findView(in: detail, identifier: "aipathrule:\(rule1.id.uuidString)") as? NSButton)
        #expect(win.makeFirstResponder(delBtn1))
        delBtn1.performClick(nil)

        #expect(AppState.shared.settings.ai.pathPermissionRules.count == 1)
        #expect(AppState.shared.settings.ai.pathPermissionRules.first?.id == rule2.id)

        let fallback = try #require(activeControlView(in: win))
        #expect(fallback.isDescendant(of: detail))
        #expect(fallback !== prefs.sidebarTableForTesting)
    }

    @MainActor
    @Test("Switching pages, typing in settings search, or jumping to a search hit does not steal focus into detailContainer")
    func pageSwitchAndSettingsSearchDoNotStealFocusIntoDetailContainer() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting
        let sidebar = prefs.sidebarTableForTesting

        prefs.showPage(.general)
        #expect(win.makeFirstResponder(sidebar))

        prefs.showPage(.themes)
        let afterSwitch = activeControlView(in: win)
        #expect(afterSwitch == nil || !afterSwitch!.isDescendant(of: detail))

        let searchTextField = prefs.settingsSearchFieldForTesting.textField
        #expect(win.makeFirstResponder(searchTextField))
        prefs.applySettingsSearchForTesting("AI")
        let afterSearch = activeControlView(in: win)
        #expect(afterSearch == nil || !afterSearch!.isDescendant(of: detail))

        if !prefs.searchResultPageIDsForTesting.isEmpty {
            prefs.selectSearchHitForTesting(at: 0)
            let afterJump = activeControlView(in: win)
            #expect(afterJump == nil || !afterJump!.isDescendant(of: detail))
        }
    }
}
