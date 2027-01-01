import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Smart Folder Accessibility & Reflow", .serialized)
struct SmartFolderAccessibilityTests {

    @MainActor
    @Test("Danger error ink achieves WCAG 4.5:1 standard and 7.0:1 increased contrast across all themes and nested card surfaces")
    func smartFolderDangerInkMeetsContrastAcrossAllThemes() throws {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    let theme = ResolvedTheme.resolve(
                        preset: preset,
                        isDark: isDark,
                        increasedContrast: increasedContrast
                    )
                    let minRatio = increasedContrast ? 7.0 : 4.5
                    for surface in [theme.surfaceBackground, theme.surfaceRaised, theme.windowBackground] {
                        let blended = SmartFolderPredicateSheetController.contrastAdjustedDangerColor(
                            in: theme,
                            over: surface
                        )
                        let ratio = blended.wcagContrastRatio(over: surface)
                        #expect(
                            ratio >= minRatio,
                            "Expected danger ink ratio >= \(minRatio) for \(preset.rawValue) dark=\(isDark) ic=\(increasedContrast), got \(ratio)"
                        )
                    }
                }
            }
        }

        var darkSettings = originalSettings
        darkSettings.themePreset = .ivory
        darkSettings.appearanceMode = .dark
        AppState.shared.replaceSettings(darkSettings)

        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Contrast Audit",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let oddGroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))
        let invalidRowID = controller.addRule(toGroupID: oddGroupID, row: .init(attribute: .ext, textValue: ""))
        controller.applyTheme()

        let oddCard = try #require(controller.renderedGroupCardForTesting(groupID: oddGroupID))
        let rowErrorLabel = try #require(controller.renderedRowErrorLabelForTesting(rowID: invalidRowID))
        let rowErrorIcon = try #require(controller.renderedRowErrorIconForTesting(rowID: invalidRowID))
        let theme = AppState.shared.resolvedTheme
        let expectedMinRatio = theme.isIncreasedContrast ? 7.0 : 4.5
        let labelColor = try #require(rowErrorLabel.textColor)
        #expect(labelColor.wcagContrastRatio(over: oddCard.backgroundColor) >= expectedMinRatio)
        #expect(rowErrorIcon.tintColor.wcagContrastRatio(over: oddCard.backgroundColor) >= expectedMinRatio)
    }

    @MainActor
    @Test("Confirming raw Spotlight predicate replacement moves keyboard focus into the rebuilt rule tree")
    func smartFolderReplaceRawSpotlightPredicateRestoresFocus() async throws {
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }

        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Imported Spotlight",
            query: "",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: "kMDItemContentTypeTree == 'com.adobe.pdf'",
            rawSpotlightScopes: ["kMDQueryScopeHome"],
            isRemoteBackend: false
        )
        let win = try #require(controller.window)
        #expect(win.makeFirstResponder(controller.replaceRawPredicateButtonForTesting) == true)

        let confirmed = await controller.requestReplaceRawSpotlightPredicate()
        #expect(confirmed == true)
        #expect(controller.isPreservingRawSpotlightPredicate == false)

        let firstResponder = try #require(win.firstResponder as? NSView)
        #expect(firstResponder !== win.contentView)
        #expect(firstResponder.isDescendant(of: controller.rulesDocumentViewForTesting) == true)

        let firstRowID = try #require(controller.rootGroupModel.nodes.first?.id)
        let firstAttrPopUp = try #require(controller.renderedRowAttrPopUpForTesting(rowID: firstRowID))
        let rootOpPopUp = try #require(controller.renderedGroupOpPopUpForTesting(groupID: controller.rootGroupModel.id))
        #expect(firstResponder === firstAttrPopUp || firstResponder === rootOpPopUp)
    }

    @MainActor
    @Test("Nested rule groups expose .group role with children and repeated row controls expose distinct contextual labels")
    func smartFolderGroupRolesAndRowContextAccessibilityLabels() throws {
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "VoiceOver Structure",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let row1ID = try #require(controller.rootGroupModel.nodes.first?.id)
        let row2ID = controller.addRule(toGroupID: rootID, row: .init(attribute: .name, textValue: "report"))
        let subGroupID = try #require(controller.addSubgroup(toGroupID: rootID, match: .none))

        for groupID in [rootID, subGroupID] {
            let card = try #require(controller.renderedGroupCardForTesting(groupID: groupID))
            #expect(card.isAccessibilityElement() == true)
            #expect(card.accessibilityRole() == .group)
            let groupLabel = try #require(card.accessibilityLabel())
            #expect(!groupLabel.isEmpty)

            let children = card.accessibilityChildren() ?? []
            #expect(!children.isEmpty)
            let opPopUp = try #require(controller.renderedGroupOpPopUpForTesting(groupID: groupID))
            #expect(children.contains(where: { ($0 as AnyObject) === opPopUp }))
        }

        let rootCard = try #require(controller.renderedGroupCardForTesting(groupID: rootID))
        let subCard = try #require(controller.renderedGroupCardForTesting(groupID: subGroupID))
        #expect(rootCard.accessibilityLabel() != subCard.accessibilityLabel())

        let row1Buttons = try #require(controller.renderedRowMoveButtonsForTesting(rowID: row1ID))
        let row2Buttons = try #require(controller.renderedRowMoveButtonsForTesting(rowID: row2ID))
        #expect(row1Buttons.up.accessibilityLabel() != row2Buttons.up.accessibilityLabel())
        #expect(row1Buttons.down.accessibilityLabel() != row2Buttons.down.accessibilityLabel())
        #expect(row1Buttons.remove.accessibilityLabel() != row2Buttons.remove.accessibilityLabel())

        let row1Attr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: row1ID))
        let row2Attr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: row2ID))
        #expect(row1Attr.accessibilityLabel() != row2Attr.accessibilityLabel())
    }

    @MainActor
    @Test("200% text scale wraps guidance and checkbox text, stacks .between date rows without horizontal overflow, and enforces 24pt targets with 4pt gaps")
    func smartFolderTextScaleReflowAndTargetSizes() throws {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        AppState.shared.applyTextScale(2.0)

        let rawController = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Raw Guidance Scale",
            query: "",
            ruleGroup: nil,
            scope: .spotlight,
            scopePath: nil,
            matchContent: false,
            rawSpotlightPredicate: "kMDItemContentTypeTree == 'public.image'",
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        rawController.applyTextScale()

        let detailLabel = rawController.rawPredicateDetailLabelForTesting
        #expect(detailLabel.usesSingleLineMode == false)
        #expect(detailLabel.maximumNumberOfLines == 0)
        #expect(detailLabel.lineBreakMode == .byWordWrapping)
        #expect(detailLabel.frame.height > DesignTokens.scaledDimension(20))

        let matchLabel = rawController.matchContentLabelForTesting
        #expect(matchLabel.usesSingleLineMode == false)
        #expect(matchLabel.maximumNumberOfLines == 0)
        #expect(matchLabel.lineBreakMode == .byWordWrapping)
        #expect(matchLabel.frame.height >= DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
        #expect(rawController.matchContentCheckBoxForTesting.frame.width >= DesignTokens.minPointerTarget)
        #expect(rawController.matchContentCheckBoxForTesting.frame.height >= DesignTokens.minPointerTarget)

        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: "Reflow Audit",
            query: "ext:pdf",
            ruleGroup: nil,
            scope: .currentFolder,
            scopePath: "/tmp",
            matchContent: false,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: false
        )
        let rootID = controller.rootGroupModel.id
        let sub1ID = try #require(controller.addSubgroup(toGroupID: rootID, match: .any))
        let betweenRowID = controller.addRule(
            toGroupID: sub1ID,
            row: .init(
                attribute: .modifiedDate,
                dateOperator: .between,
                dateStartText: "2026-01-01",
                dateEndText: "2026-12-31"
            )
        )
        controller.applyTextScale()

        #expect(controller.rulesScrollViewForTesting.hasHorizontalScroller == false)
        #expect(controller.rulesDocumentViewForTesting.frame.width <= controller.rulesScrollViewForTesting.bounds.width + 0.5)
        #expect(controller.renderedRowIsTwoLineForTesting(rowID: betweenRowID) == true)

        let betweenContainer = try #require(controller.renderedRowContainerForTesting(rowID: betweenRowID))
        let betweenAttr = try #require(controller.renderedRowAttrPopUpForTesting(rowID: betweenRowID))
        let betweenFields = controller.renderedRowTextFieldsForTesting(rowID: betweenRowID)
        #expect(betweenFields.count == 2)
        #expect(betweenFields[0].frame.minY > betweenAttr.frame.maxY)
        #expect(betweenFields[1].frame.maxX <= betweenContainer.bounds.width + 0.5)

        let rowButtons = try #require(controller.renderedRowMoveButtonsForTesting(rowID: betweenRowID))
        for btn in [rowButtons.up, rowButtons.down, rowButtons.remove] {
            #expect(btn.frame.width >= DesignTokens.minPointerTarget)
            #expect(btn.frame.height >= DesignTokens.minPointerTarget)
        }
        #expect(rowButtons.down.frame.minX - rowButtons.up.frame.maxX >= DesignTokens.compactControlGap - 0.5)
        #expect(rowButtons.remove.frame.minX - rowButtons.down.frame.maxX >= DesignTokens.compactControlGap - 0.5)

        let groupButtons = try #require(controller.renderedGroupMoveButtonsForTesting(groupID: sub1ID))
        for btn in [groupButtons.up, groupButtons.down, groupButtons.remove] {
            #expect(btn.frame.width >= DesignTokens.minPointerTarget)
            #expect(btn.frame.height >= DesignTokens.minPointerTarget)
        }
        #expect(groupButtons.down.frame.minX - groupButtons.up.frame.maxX >= DesignTokens.compactControlGap - 0.5)
        #expect(groupButtons.remove.frame.minX - groupButtons.down.frame.maxX >= DesignTokens.compactControlGap - 0.5)
    }
}
