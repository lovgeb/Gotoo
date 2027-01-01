import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Accessory Form View Scale & Accessibility", .serialized)
struct AccessoryFormScaleAccessibilityTests {

    @MainActor
    private func assertFormGeometryAndAccessibility(
        _ form: GotooAccessoryFormView,
        scale: CGFloat,
        expectedRowCount: Int,
        context: String
    ) {
        #expect(form.rows.count == expectedRowCount, "\(context): expected \(expectedRowCount) rows, got \(form.rows.count)")
        #expect(form.frame.width > 0 && form.frame.height > 0, "\(context): form must have a non-zero initial frame")

        let expectedMinControlH: CGFloat =
            scale >= 2.0
            ? GotooScaledSheetLayout.controlHeight(26, textScale: scale)
            : DesignTokens.minPointerTargetSize

        var previousRowMinY: CGFloat?
        for (index, row) in form.rows.enumerated() {
            let label = row.label
            let control = row.control

            #expect(
                control.frame.height + 0.5 >= expectedMinControlH,
                "\(context) row \(index): control height \(control.frame.height) < expected \(expectedMinControlH) at scale \(scale)"
            )

            let labelFont = label.font ?? DesignTokens.fontSmall(form.baseFontSize)
            let expectedMinLabelH = GotooScaledSheetLayout.singleLineHeight(for: labelFont)
            #expect(
                label.frame.height + 0.5 >= expectedMinLabelH,
                "\(context) row \(index): label '\(label.stringValue)' height \(label.frame.height) < singleLineHeight \(expectedMinLabelH)"
            )

            let rowTop = max(label.frame.maxY, control.frame.maxY)
            let rowBottom = min(label.frame.minY, control.frame.minY)
            #expect(rowBottom >= -0.5, "\(context) row \(index): row bottom \(rowBottom) clipped below form bounds")
            #expect(rowTop <= form.frame.height + 0.5, "\(context) row \(index): row top \(rowTop) exceeds form height \(form.frame.height)")

            if let prevMinY = previousRowMinY {
                #expect(
                    rowTop <= prevMinY + 0.5,
                    "\(context) row \(index): row top \(rowTop) overlaps previous row bottom \(prevMinY)"
                )
            }
            previousRowMinY = rowBottom

            let titleElement = control.accessibilityTitleUIElement() as AnyObject?
            #expect(
                titleElement === label,
                "\(context) row \(index): accessibilityTitleUIElement must reference paired label '\(label.stringValue)'"
            )
            let expectedA11yLabel = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(
                control.accessibilityLabel() == expectedA11yLabel,
                "\(context) row \(index): accessibilityLabel must equal trimmed label '\(expectedA11yLabel)'"
            )
        }
    }

    @MainActor
    @Test("GotooAccessoryFormView scales across 100%, 150%, and 200%, wraps long labels, and binds accessibility labels")
    func accessoryFormViewScalingAndWrapping() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let form = GotooAccessoryFormView(baseWidth: 380, maxWidth: 480)
        let isResponsive = (form as AnyObject) is any TextScaleResponsive
        #expect(isResponsive)

        _ = form.addLabeledTextField(
            labelText: "Very Long Localized Configuration Label That Should Wrap Cleanly At 200 Percent Scale",
            value: "sample",
            placeholder: "Enter value"
        )
        _ = form.addLabeledPopUp(
            labelText: "Mode",
            titles: ["Option A", "Option B"],
            selectedIndex: 1
        )
        let gotooPop = GotooPopUpButton(frame: .zero)
        gotooPop.setItems(["First", "Second"], selectedIndex: 0)
        _ = form.addLabeledGotooPopUp(labelText: "Policy", popUp: gotooPop)

        let height100 = form.frame.height
        assertFormGeometryAndAccessibility(form, scale: 1.0, expectedRowCount: 3, context: "GotooAccessoryFormView@100%")

        AppState.shared.applyTextScale(1.5)
        form.applyTextScale()
        let height150 = form.frame.height
        #expect(height150 > height100)
        assertFormGeometryAndAccessibility(form, scale: 1.5, expectedRowCount: 3, context: "GotooAccessoryFormView@150%")

        AppState.shared.applyTextScale(2.0)
        form.applyTextScale()
        let height200 = form.frame.height
        #expect(height200 > height150)
        assertFormGeometryAndAccessibility(form, scale: 2.0, expectedRowCount: 3, context: "GotooAccessoryFormView@200%")

        let firstRow = form.rows[0]
        #expect(firstRow.label.frame.maxX <= firstRow.control.frame.minX + 0.5)
        #expect(firstRow.control.frame.width >= 80)
    }

    @MainActor
    @Test("editSkipRuleClicked accessory form scales cleanly at 100% and 200% with full VoiceOver labels")
    func skipRuleAccessoryFormScaleAndAccessibility() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let rule = TransferSkipRule(
            name: "Build Artifacts",
            target: .both,
            matchField: .name,
            matchMode: .glob,
            patterns: ["*.tmp", "node_modules"],
            minSizeBytes: 1_048_576,
            maxSizeBytes: 10_485_760
        )

        AppState.shared.applyTextScale(1.0)
        let bundle = PreferencesWindowController.makeSkipRuleAccessoryForm(for: rule)
        let height100 = bundle.form.frame.height
        assertFormGeometryAndAccessibility(bundle.form, scale: 1.0, expectedRowCount: 7, context: "editSkipRule@100%")

        AppState.shared.applyTextScale(2.0)
        bundle.form.applyTextScale()
        #expect(bundle.form.frame.height > height100)
        assertFormGeometryAndAccessibility(bundle.form, scale: 2.0, expectedRowCount: 7, context: "editSkipRule@200%")
    }

    @MainActor
    @Test("presentEditorRuleModal accessory form scales cleanly at 100% and 200% with full VoiceOver labels")
    func editorRuleAccessoryFormScaleAndAccessibility() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let existing = FileTypeEditorRule(
            extensions: ["md", "txt"],
            applicationPath: "/Applications/TextEdit.app",
            isEnabled: true
        )
        let choices: [(name: String, path: String)] = [
            (name: "TextEdit", path: "/Applications/TextEdit.app"),
            (name: "Xcode", path: "/Applications/Xcode.app"),
        ]

        AppState.shared.applyTextScale(1.0)
        let bundle = PreferencesWindowController.makeEditorRuleAccessoryForm(
            existingRule: existing,
            initialExtensions: "md, txt",
            choices: choices
        )
        let height100 = bundle.form.frame.height
        assertFormGeometryAndAccessibility(bundle.form, scale: 1.0, expectedRowCount: 2, context: "presentEditorRuleModal@100%")

        AppState.shared.applyTextScale(2.0)
        bundle.form.applyTextScale()
        #expect(bundle.form.frame.height > height100)
        assertFormGeometryAndAccessibility(bundle.form, scale: 2.0, expectedRowCount: 2, context: "presentEditorRuleModal@200%")
    }

    @MainActor
    @Test("DropletSaveAccessoryView conforms to TextScaleResponsive and scales cleanly at 100% and 200%")
    func dropletSaveAccessoryViewScaleAndAccessibility() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let accessory = DropletSaveAccessoryView(
            defaultRemotePath: "/uploads",
            defaultConflictPolicy: .overwrite
        )
        let isResponsive = (accessory as AnyObject) is any TextScaleResponsive
        #expect(isResponsive)
        #expect(accessory.selectedConflictPolicy == .overwrite)
        #expect(accessory.remotePathOverride == nil)

        let height100 = accessory.frame.height
        assertFormGeometryAndAccessibility(accessory.formView, scale: 1.0, expectedRowCount: 2, context: "DropletSaveAccessoryView@100%")

        AppState.shared.applyTextScale(2.0)
        accessory.applyTextScale()
        #expect(accessory.frame.height > height100)
        #expect(abs(accessory.frame.height - accessory.formView.frame.height) <= 0.5)
        assertFormGeometryAndAccessibility(accessory.formView, scale: 2.0, expectedRowCount: 2, context: "DropletSaveAccessoryView@200%")
    }

    @MainActor
    @Test("exportLogsClicked accessory view scales cleanly at 100% and 200% with VoiceOver label association")
    func exportLogsAccessoryViewScaleAndAccessibility() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let controller = TaskListWindowController()
        defer {
            controller.close()
            controller.window?.orderOut(nil)
        }

        let (form, popup) = controller.makeExportLogsAccessoryView()
        let height100 = form.frame.height
        #expect(popup.numberOfItems == 2)
        assertFormGeometryAndAccessibility(form, scale: 1.0, expectedRowCount: 1, context: "exportLogs@100%")

        AppState.shared.applyTextScale(2.0)
        form.applyTextScale()
        #expect(form.frame.height > height100)
        assertFormGeometryAndAccessibility(form, scale: 2.0, expectedRowCount: 1, context: "exportLogs@200%")
    }

    @MainActor
    @Test("WindowSheetCoordinator.presentConfiguredAlert updates TextScaleResponsive accessory views before presentation")
    func presentConfiguredAlertRefreshesAccessoryScaleAndLayout() async {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        let prevHook = WindowSheetCoordinator.alertHandlerForTesting
        defer {
            AppState.shared.applyTextScale(prevScale)
            WindowSheetCoordinator.alertHandlerForTesting = prevHook
        }

        AppState.shared.applyTextScale(1.0)
        let form = GotooAccessoryFormView(baseWidth: 380)
        _ = form.addLabeledTextField(labelText: "Name", value: "demo")
        let heightAt100 = form.frame.height

        let alert = NSAlert()
        alert.messageText = "Test Alert"
        alert.addButton(withTitle: "Save")
        alert.accessoryView = form

        AppState.shared.applyTextScale(2.0)
        var capturedHeightAtPresentation: CGFloat = 0
        WindowSheetCoordinator.alertHandlerForTesting = { _, _, _, _ in
            capturedHeightAtPresentation = form.frame.height
            return .alertFirstButtonReturn
        }

        let response = await WindowSheetCoordinator.presentConfiguredAlert(alert, in: nil)
        #expect(response == .alertFirstButtonReturn)
        #expect(capturedHeightAtPresentation > heightAt100)
        assertFormGeometryAndAccessibility(form, scale: 2.0, expectedRowCount: 1, context: "presentConfiguredAlert@200%")
    }

    @MainActor
    @Test("MainWindowController text-scale refresh notifies accessory views in open alert and save-panel windows")
    func refreshTextScaleNotifiesOpenAlertAndSavePanelAccessories() {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let alertForm = GotooAccessoryFormView(baseWidth: 380)
        _ = alertForm.addLabeledTextField(labelText: "Extensions", value: "md")
        let alertHeight100 = alertForm.frame.height

        let alert = NSAlert()
        alert.messageText = "Alert Host"
        alert.accessoryView = alertForm
        alert.layout()

        let savePanel = NSSavePanel()
        let dropletAccessory = DropletSaveAccessoryView(
            defaultRemotePath: "/srv",
            defaultConflictPolicy: .ask
        )
        let dropletHeight100 = dropletAccessory.frame.height
        savePanel.accessoryView = dropletAccessory

        AppState.shared.applyTextScale(2.0)
        MainWindowController.refreshTextScaleResponsiveAccessoryViews(in: [alert.window, savePanel])

        #expect(alertForm.frame.height > alertHeight100)
        #expect(dropletAccessory.frame.height > dropletHeight100)
        assertFormGeometryAndAccessibility(alertForm, scale: 2.0, expectedRowCount: 1, context: "OpenAlertRefresh@200%")
        assertFormGeometryAndAccessibility(dropletAccessory.formView, scale: 2.0, expectedRowCount: 2, context: "OpenSavePanelRefresh@200%")
    }
}
