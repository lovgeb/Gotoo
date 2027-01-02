import AppKit
import Foundation
import UniformTypeIdentifiers

/// Flipped container view used as the document view inside `QuickLaunchEditorSheetController`'s form scroll view.
@MainActor
private final class QuickLaunchFlippedFormView: NSView {
    override var isFlipped: Bool { true }
}

/// Themed sheet editor for editing a `QuickLaunchItem`, including execution mode, refresh behavior, and hotkey recording.
@MainActor
public final class QuickLaunchEditorSheetController: GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive
{

    public let nameField = GotooCapsuleTextField(frame: .zero)
    public let kindSegment: GotooSegmentedPill
    public let targetField = GotooCapsuleTextField(frame: .zero)
    public let chooseAppButton: GotooPillButton
    public let argumentsField = GotooCapsuleTextField(frame: .zero)
    public let executionModePopUp = GotooPopUpButton(frame: .zero)
    public let refreshToggle: GotooToggleSwitch
    public let shortcutButton: GotooPillButton
    public let clearShortcutButton: GotooPillButton
    public let conflictLabel: NSTextField
    public let cancelButton: GotooPillButton
    public let saveButton: GotooPillButton

    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var resultItem: QuickLaunchItem?

    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var formScrollViewForTesting: NSScrollView { formScrollView }
    internal var shortcutLabelForTesting: NSTextField { shortcutLabel }
    internal var refreshLabelForTesting: NSTextField { refreshLabel }
    internal var targetLabelForTesting: NSTextField { targetLabel }

    private let existingItem: QuickLaunchItem?
    private let allQuickLaunchItems: [QuickLaunchItem]
    private var selectedKind: QuickLaunchKind
    private var selectedExecutionMode: QuickLaunchExecutionMode
    private var refreshPanesOnExit: Bool
    private var recordedShortcut: KeyBinding?
    private var isRecordingShortcut = false
    private var shortcutMonitor: Any?
    private var didFinish = false

    private let executionModes: [QuickLaunchExecutionMode] = QuickLaunchExecutionMode.allCases

    private let headingLabel: NSTextField
    private let nameLabel: NSTextField
    private let kindLabel: NSTextField
    private let targetLabel: NSTextField
    private let argsLabel: NSTextField
    private let varsHintLabel: NSTextField
    private let modeLabel: NSTextField
    private let refreshLabel: NSTextField
    private let shortcutLabel: NSTextField
    private let formScrollView = NSScrollView(frame: .zero)
    private let formDocumentView = QuickLaunchFlippedFormView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)

    public init(existing: QuickLaunchItem?, allQuickLaunchItems: [QuickLaunchItem]) {
        self.existingItem = existing
        self.allQuickLaunchItems = allQuickLaunchItems
        self.selectedKind = existing?.kind ?? .shellCommand
        self.selectedExecutionMode = existing?.executionMode ?? .background
        self.refreshPanesOnExit = existing?.refreshPanesOnExit ?? true
        self.recordedShortcut = existing?.shortcut

        let winTitle =
            existing != nil
            ? GotooL10n.text("prefs.quickLaunch.editor.title", defaultValue: "Edit Quick Launch Item")
            : GotooL10n.text("prefs.quickLaunch.editor.addTitle", defaultValue: "Add Quick Launch Item")
        self.headingLabel = NSTextField.gotooOpticallyCenteredLabel(
            winTitle,
            font: DesignTokens.fontTitle(14)
        )
        self.nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldName", defaultValue: "Name"),
            font: DesignTokens.fontSmall(11.5)
        )
        self.kindLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldKind", defaultValue: "Type"),
            font: DesignTokens.fontSmall(11.5)
        )
        self.targetLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldTarget", defaultValue: "Command or Application Path"),
            font: DesignTokens.fontSmall(11.5)
        )
        self.chooseAppButton = GotooPillButton(
            title: GotooL10n.text("prefs.quickLaunch.editor.chooseApp", defaultValue: "Choose App…"),
            style: .neutral
        )
        self.argsLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldArguments", defaultValue: "Arguments (Optional)"),
            font: DesignTokens.fontSmall(11.5)
        )
        self.varsHintLabel = NSTextField(
            wrappingLabelWithString: String(
                format: GotooL10n.text("prefs.quickLaunch.editor.variablesHint", defaultValue: "Macros: %@"),
                QuickLaunchService.supportedVariablesSummary
            )
        )
        self.modeLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldExecutionMode", defaultValue: "Shell Execution Mode"),
            font: DesignTokens.fontSmall(11.5)
        )
        self.refreshLabel = NSTextField(
            wrappingLabelWithString: GotooL10n.text(
                "prefs.quickLaunch.editor.refreshPanesOnExit",
                defaultValue: "Refresh affected local panes after command exits"
            )
        )
        self.shortcutLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldShortcut", defaultValue: "Keyboard Shortcut"),
            font: DesignTokens.fontSmall(11.5)
        )

        self.kindSegment = GotooSegmentedPill(titles: [
            QuickLaunchKind.shellCommand.localizedTitle,
            QuickLaunchKind.application.localizedTitle,
        ])
        self.refreshToggle = GotooToggleSwitch(isOn: existing?.refreshPanesOnExit ?? true)
        self.shortcutButton = GotooPillButton(title: "", style: .neutral)
        self.clearShortcutButton = GotooPillButton(
            title: GotooL10n.text("prefs.quickLaunch.editor.clearShortcut", defaultValue: "Clear"),
            style: .ghost
        )
        self.conflictLabel = NSTextField(wrappingLabelWithString: "")
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        self.saveButton = GotooPillButton(
            title: GotooL10n.text("common.save", defaultValue: "Save"),
            style: .accent
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 472),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 440, height: 340)
        win.title = winTitle
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        content.addSubview(headingLabel)

        formScrollView.drawsBackground = false
        formScrollView.borderType = .noBorder
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

        // Row 1: Name + Kind
        formDocumentView.addSubview(nameLabel)
        formDocumentView.addSubview(kindLabel)

        nameField.stringValue = existingItem?.name ?? ""
        nameField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchNamePlaceholder",
            defaultValue: "Display name, e.g. Git Status / Preview Script"
        )
        nameField.font = DesignTokens.fontBody(13)
        nameField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(nameLabel, with: nameField, fallbackLabel: nameLabel.stringValue)
        formDocumentView.addSubview(nameField)

        kindSegment.selectedIndex = (selectedKind == .application) ? 1 : 0
        GotooAccessibilityHelpers.associateLabel(kindLabel, with: kindSegment, fallbackLabel: kindLabel.stringValue)
        kindSegment.onSelect = { [weak self] idx in
            guard let self else { return }
            self.selectedKind = (idx == 1) ? .application : .shellCommand
            self.updateShellControlsEnabled()
        }
        formDocumentView.addSubview(kindSegment)

        // Row 2: Target + Choose App (Application mode)
        formDocumentView.addSubview(targetLabel)

        targetField.stringValue = existingItem?.target ?? ""
        targetField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchTargetPlaceholder",
            defaultValue: "Command or app path, e.g. open -a Fork $folder"
        )
        targetField.font = DesignTokens.fontMonoDigits(12)
        targetField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(targetLabel, with: targetField, fallbackLabel: targetLabel.stringValue)
        formDocumentView.addSubview(targetField)

        chooseAppButton.target = self
        chooseAppButton.action = #selector(chooseAppAction)
        formDocumentView.addSubview(chooseAppButton)

        // Row 3: Arguments + Macros Hint
        formDocumentView.addSubview(argsLabel)

        argumentsField.stringValue = existingItem?.arguments ?? ""
        argumentsField.placeholderString = GotooL10n.text(
            "prefs.quickLaunch.editor.argumentsPlaceholder",
            defaultValue: "e.g. -av --progress $files $target_folder"
        )
        argumentsField.font = DesignTokens.fontMonoDigits(12)
        GotooAccessibilityHelpers.associateLabel(argsLabel, with: argumentsField, fallbackLabel: argsLabel.stringValue)
        formDocumentView.addSubview(argumentsField)

        varsHintLabel.font = DesignTokens.fontSmall(10.5)
        varsHintLabel.maximumNumberOfLines = 0
        formDocumentView.addSubview(varsHintLabel)

        // Row 4: Execution Mode
        formDocumentView.addSubview(modeLabel)

        let modeTitles = executionModes.map(\.localizedTitle)
        let modeIndex = executionModes.firstIndex(of: selectedExecutionMode) ?? 0
        executionModePopUp.setItems(modeTitles, selectedIndex: modeIndex)
        GotooAccessibilityHelpers.associateLabel(modeLabel, with: executionModePopUp, fallbackLabel: modeLabel.stringValue)
        executionModePopUp.onSelect = { [weak self] idx, _ in
            guard let self, let mode = self.executionModes[safe: idx] else { return }
            self.selectedExecutionMode = mode
        }
        formDocumentView.addSubview(executionModePopUp)

        // Row 5: Refresh panes on exit toggle
        refreshLabel.font = DesignTokens.fontBody(12.5)
        refreshLabel.maximumNumberOfLines = 0
        formDocumentView.addSubview(refreshLabel)

        GotooAccessibilityHelpers.associateLabel(refreshLabel, with: refreshToggle, fallbackLabel: refreshLabel.stringValue)
        refreshToggle.onToggle = { [weak self] on in
            self?.refreshPanesOnExit = on
        }
        formDocumentView.addSubview(refreshToggle)

        // Row 6: Shortcut recorder
        formDocumentView.addSubview(shortcutLabel)

        shortcutButton.target = self
        shortcutButton.action = #selector(toggleShortcutRecording)
        shortcutButton.setAccessibilityTitleUIElement(shortcutLabel)
        formDocumentView.addSubview(shortcutButton)

        clearShortcutButton.target = self
        clearShortcutButton.action = #selector(clearShortcutAction)
        formDocumentView.addSubview(clearShortcutButton)

        conflictLabel.font = DesignTokens.fontSmall(11)
        conflictLabel.maximumNumberOfLines = 0
        conflictLabel.isHidden = true
        formDocumentView.addSubview(conflictLabel)

        // Footer divider & buttons (left-to-right visual focus order: Cancel -> Save)
        content.addSubview(footerDivider)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        content.addSubview(cancelButton)

        saveButton.target = self
        saveButton.action = #selector(saveAction)
        saveButton.keyEquivalent = "\r"
        content.addSubview(saveButton)

        refreshShortcutButtonState(rebuildLoop: false)
        updateShellControlsEnabled(rebuildLoop: false)
        updateSaveEnabled(rebuildLoop: false)

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            if win.firstResponder == nil || win.firstResponder === win || win.firstResponder === win.contentView {
                win.makeFirstResponder(self.nameField.textField)
            }
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        headingLabel.textColor = theme.inkPrimary
        nameLabel.textColor = theme.inkSecondary
        kindLabel.textColor = theme.inkSecondary
        targetLabel.textColor = theme.inkSecondary
        argsLabel.textColor = theme.inkSecondary
        varsHintLabel.textColor = theme.inkTertiary
        modeLabel.textColor = theme.inkSecondary
        refreshLabel.textColor = theme.inkPrimary
        shortcutLabel.textColor = theme.inkSecondary
        conflictLabel.textColor = theme.danger
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)

        nameField.applyTheme()
        targetField.applyTheme()
        chooseAppButton.applyTheme()
        argumentsField.applyTheme()
        kindSegment.applyTheme()
        executionModePopUp.applyTheme()
        refreshToggle.applyTheme()
        shortcutButton.applyTheme()
        clearShortcutButton.applyTheme()
        cancelButton.applyTheme()
        saveButton.applyTheme()

        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        headingLabel.font = DesignTokens.fontTitle(14)
        let fieldLabelFont = DesignTokens.fontSmall(11.5)
        nameLabel.font = fieldLabelFont
        kindLabel.font = fieldLabelFont
        targetLabel.font = fieldLabelFont
        argsLabel.font = fieldLabelFont
        modeLabel.font = fieldLabelFont
        shortcutLabel.font = fieldLabelFont
        varsHintLabel.font = DesignTokens.fontSmall(10.5)
        refreshLabel.font = DesignTokens.fontBody(12.5)
        conflictLabel.font = DesignTokens.fontSmall(11)

        nameField.font = DesignTokens.fontBody(13)
        nameField.applyTextScale()
        targetField.font = DesignTokens.fontMonoDigits(12)
        targetField.applyTextScale()
        argumentsField.font = DesignTokens.fontMonoDigits(12)
        argumentsField.applyTextScale()
        kindSegment.applyTextScale()
        executionModePopUp.applyTextScale()

        let buttonFont = DesignTokens.fontBody(12.5)
        chooseAppButton.font = buttonFont
        shortcutButton.font = buttonFont
        clearShortcutButton.font = buttonFont
        cancelButton.font = buttonFont
        saveButton.font = buttonFont

        layoutControls(resizeWindow: true)
        rebuildKeyViewLoopPreservingFirstResponder()
    }

    public func windowDidResize(_ notification: Notification) {
        layoutControls(resizeWindow: false)
    }

    private func layoutControls(resizeWindow: Bool) {
        guard let win = window, let content = win.contentView else { return }

        let pad: CGFloat = 20
        let colGap = GotooScaledSheetLayout.rowSpacing(10)
        let labelGap = GotooScaledSheetLayout.rowSpacing(4)
        let rowGap = GotooScaledSheetLayout.rowSpacing(12)
        let smallGap = GotooScaledSheetLayout.rowSpacing(6)

        let titleFont = headingLabel.font ?? DesignTokens.fontTitle(14)
        let fieldLabelFont = nameLabel.font ?? DesignTokens.fontSmall(11.5)
        let hintFont = varsHintLabel.font ?? DesignTokens.fontSmall(10.5)
        let refreshFont = refreshLabel.font ?? DesignTokens.fontBody(12.5)
        let conflictFont = conflictLabel.font ?? DesignTokens.fontSmall(11)

        let headingH = GotooScaledSheetLayout.singleLineHeight(
            for: titleFont,
            minimum: GotooScaledSheetLayout.textHeight(22)
        )
        let fieldLblH = GotooScaledSheetLayout.singleLineHeight(
            for: fieldLabelFont,
            minimum: GotooScaledSheetLayout.textHeight(16)
        )
        let fieldH = max(GotooScaledSheetLayout.controlHeight(28), ceil(nameField.intrinsicContentSize.height))
        let monoFieldH = max(fieldH, ceil(targetField.intrinsicContentSize.height))
        let segH = max(fieldH, ceil(kindSegment.intrinsicContentSize.height))
        let popH = max(fieldH, ceil(executionModePopUp.intrinsicContentSize.height))
        let btnH = GotooScaledSheetLayout.controlHeight(28)

        let toggleIntrinsic = refreshToggle.intrinsicContentSize
        let toggleW = max(36, ceil(toggleIntrinsic.width))
        let toggleH = max(DesignTokens.minPointerTarget, ceil(toggleIntrinsic.height))

        let rawKindW = max(GotooScaledSheetLayout.textHeight(176), ceil(kindSegment.intrinsicContentSize.width))
        let chooseAppW = GotooScaledSheetLayout.buttonWidth(for: chooseAppButton, minimum: 100, extraPadding: 12)
        let clearW = GotooScaledSheetLayout.buttonWidth(for: clearShortcutButton, minimum: 68, extraPadding: 12)
        let saveW = GotooScaledSheetLayout.buttonWidth(for: saveButton, minimum: 84, extraPadding: 12)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelButton, minimum: 76, extraPadding: 12)
        let row2ControlH = max(monoFieldH, btnH)

        let headerTopPad: CGFloat = 16
        let headerBottomPad = GotooScaledSheetLayout.rowSpacing(10)
        let headerH = headerTopPad + headingH + headerBottomPad
        let footerPadV: CGFloat = 14
        let footerH = footerPadV + btnH + footerPadV

        func computeDocHeight(for contentW: CGFloat) -> CGFloat {
            let safeW = max(200, contentW)
            var y: CGFloat = 4
            // Row 1: Name + Kind
            y += fieldLblH + labelGap + max(fieldH, segH) + rowGap
            // Row 2: Target (+ Choose App in Application mode)
            y += fieldLblH + labelGap + row2ControlH + rowGap
            // Row 3: Arguments + varsHint
            y += fieldLblH + labelGap + monoFieldH + smallGap
            let varsHintH = GotooScaledSheetLayout.wrappingTextHeight(
                for: varsHintLabel.stringValue,
                font: hintFont,
                width: safeW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)
            )
            y += varsHintH + rowGap
            // Row 4: Execution Mode
            y += fieldLblH + labelGap + popH + rowGap
            // Row 5: Refresh toggle
            let refreshLblW = max(100, safeW - toggleW - colGap)
            let refreshLblH = GotooScaledSheetLayout.wrappingTextHeight(
                for: refreshLabel.stringValue,
                font: refreshFont,
                width: refreshLblW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: refreshFont, minimum: 18)
            )
            y += max(toggleH, refreshLblH) + rowGap
            // Row 6: Shortcut recorder
            y += fieldLblH + labelGap + btnH + smallGap
            // Conflict label
            if !conflictLabel.isHidden {
                let conflictH = GotooScaledSheetLayout.wrappingTextHeight(
                    for: conflictLabel.stringValue,
                    font: conflictFont,
                    width: safeW,
                    minimum: GotooScaledSheetLayout.singleLineHeight(for: conflictFont, minimum: 16)
                )
                y += conflictH + smallGap
            }
            y += 8
            return y
        }

        if resizeWindow {
            let minNameW = GotooScaledSheetLayout.textHeight(200)
            let minTargetW = GotooScaledSheetLayout.textHeight(200)
            let minRecordW = GotooScaledSheetLayout.textHeight(220)
            let desiredContentW = max(
                GotooScaledSheetLayout.textHeight(520) - pad * 2,
                max(
                    max(minNameW + colGap + rawKindW, minTargetW + smallGap + chooseAppW),
                    max(minRecordW + smallGap + clearW, cancelW + colGap + saveW)
                )
            )
            let desiredW = desiredContentW + pad * 2
            let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
            let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
                desired: NSSize(width: desiredW, height: 472),
                minSize: NSSize(width: 440, height: 340),
                screenVisibleFrame: visibleFrame
            )
            let estimatedDocH = computeDocHeight(for: widthBounded.width - pad * 2)
            let desiredH = max(472, headerH + estimatedDocH + footerH)
            let bounded = GotooScaledSheetLayout.boundedSheetSize(
                desired: NSSize(width: desiredW, height: desiredH),
                minSize: NSSize(width: 440, height: 340),
                screenVisibleFrame: visibleFrame
            )
            GotooScaledSheetLayout.applyContentSize(bounded, to: win)
        }

        let width = content.bounds.width
        let height = content.bounds.height

        // Pinned header
        headingLabel.frame = NSRect(
            x: pad,
            y: height - headerTopPad - headingH,
            width: max(120, width - pad * 2),
            height: headingH
        )

        // Pinned footer
        footerDivider.frame = NSRect(x: 0, y: footerH, width: width, height: DesignTokens.strokeHairline)
        saveButton.frame = NSRect(
            x: width - pad - saveW,
            y: footerPadV,
            width: saveW,
            height: btnH
        )
        cancelButton.frame = NSRect(
            x: saveButton.frame.minX - colGap - cancelW,
            y: footerPadV,
            width: cancelW,
            height: btnH
        )

        // Scrollable form body
        let scrollH = max(100, height - headerH - footerH)
        formScrollView.frame = NSRect(x: 0, y: footerH, width: width, height: scrollH)

        let docW = max(240, formScrollView.contentSize.width)
        let contentW = max(200, docW - pad * 2)
        let kindW = min(rawKindW, max(120, contentW - 120 - colGap))
        let nameW = max(120, contentW - kindW - colGap)

        var y: CGFloat = 4

        // Row 1: Name + Kind
        nameLabel.frame = NSRect(x: pad, y: y, width: nameW, height: fieldLblH)
        kindLabel.frame = NSRect(x: pad + nameW + colGap, y: y, width: kindW, height: fieldLblH)
        y += fieldLblH + labelGap

        let row1ControlH = max(fieldH, segH)
        nameField.frame = NSRect(x: pad, y: y + floor((row1ControlH - fieldH) / 2), width: nameW, height: fieldH)
        kindSegment.frame = NSRect(
            x: pad + nameW + colGap,
            y: y + floor((row1ControlH - segH) / 2),
            width: kindW,
            height: segH
        )
        y += row1ControlH + rowGap

        // Row 2: Target (+ Choose App in Application mode)
        targetLabel.frame = NSRect(x: pad, y: y, width: contentW, height: fieldLblH)
        y += fieldLblH + labelGap
        if chooseAppButton.isHidden {
            targetField.frame = NSRect(x: pad, y: y + floor((row2ControlH - monoFieldH) / 2), width: contentW, height: monoFieldH)
            chooseAppButton.frame = .zero
        } else {
            let fittedChooseW = min(chooseAppW, max(DesignTokens.minPointerTarget, contentW - 140 - smallGap))
            let targetW = max(140, contentW - fittedChooseW - smallGap)
            targetField.frame = NSRect(x: pad, y: y + floor((row2ControlH - monoFieldH) / 2), width: targetW, height: monoFieldH)
            chooseAppButton.frame = NSRect(
                x: pad + targetW + smallGap,
                y: y + floor((row2ControlH - btnH) / 2),
                width: fittedChooseW,
                height: btnH
            )
        }
        y += row2ControlH + rowGap

        // Row 3: Arguments + Macros Hint
        argsLabel.frame = NSRect(x: pad, y: y, width: contentW, height: fieldLblH)
        y += fieldLblH + labelGap
        argumentsField.frame = NSRect(x: pad, y: y, width: contentW, height: monoFieldH)
        y += monoFieldH + smallGap

        let varsHintH = GotooScaledSheetLayout.wrappingTextHeight(
            for: varsHintLabel.stringValue,
            font: hintFont,
            width: contentW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)
        )
        varsHintLabel.frame = NSRect(x: pad, y: y, width: contentW, height: varsHintH)
        y += varsHintH + rowGap

        // Row 4: Execution Mode
        modeLabel.frame = NSRect(x: pad, y: y, width: contentW, height: fieldLblH)
        y += fieldLblH + labelGap
        executionModePopUp.frame = NSRect(x: pad, y: y, width: contentW, height: popH)
        y += popH + rowGap

        // Row 5: Refresh panes on exit toggle
        let refreshLblW = max(100, contentW - toggleW - colGap)
        let refreshLblH = GotooScaledSheetLayout.wrappingTextHeight(
            for: refreshLabel.stringValue,
            font: refreshFont,
            width: refreshLblW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: refreshFont, minimum: 18)
        )
        let refreshRowH = max(toggleH, refreshLblH)
        refreshLabel.frame = NSRect(
            x: pad,
            y: y + floor((refreshRowH - refreshLblH) / 2),
            width: refreshLblW,
            height: refreshLblH
        )
        refreshToggle.frame = NSRect(
            x: pad + contentW - toggleW,
            y: y + floor((refreshRowH - toggleH) / 2),
            width: toggleW,
            height: toggleH
        )
        y += refreshRowH + rowGap

        // Row 6: Shortcut recorder
        shortcutLabel.frame = NSRect(x: pad, y: y, width: contentW, height: fieldLblH)
        y += fieldLblH + labelGap

        let fittedClearW = min(clearW, max(DesignTokens.minPointerTarget, contentW - 120 - smallGap))
        let recordW = max(120, contentW - fittedClearW - smallGap)
        shortcutButton.frame = NSRect(x: pad, y: y, width: recordW, height: btnH)
        clearShortcutButton.frame = NSRect(x: pad + recordW + smallGap, y: y, width: fittedClearW, height: btnH)
        y += btnH + smallGap

        if !conflictLabel.isHidden {
            let conflictH = GotooScaledSheetLayout.wrappingTextHeight(
                for: conflictLabel.stringValue,
                font: conflictFont,
                width: contentW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: conflictFont, minimum: 16)
            )
            conflictLabel.frame = NSRect(x: pad, y: y, width: contentW, height: conflictH)
            y += conflictH + smallGap
        } else {
            conflictLabel.frame = NSRect(x: pad, y: y, width: contentW, height: 0)
        }

        let finalDocH = max(y + 8, formScrollView.contentSize.height)
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: finalDocH)
    }

    private func updateShellControlsEnabled(rebuildLoop: Bool = true) {
        let isShell = (selectedKind == .shellCommand)
        let isApp = !isShell
        let changed =
            (executionModePopUp.isEnabled != isShell)
            || (refreshToggle.isEnabled != isShell)
            || (chooseAppButton.isHidden != isShell)

        targetLabel.stringValue =
            isShell
            ? GotooL10n.text("prefs.quickLaunch.editor.fieldTargetShell", defaultValue: "Shell Command")
            : GotooL10n.text("prefs.quickLaunch.editor.fieldTargetApplication", defaultValue: "Application Path")
        targetField.placeholderString =
            isShell
            ? GotooL10n.text(
                "prefs.locations.quickLaunchTargetPlaceholder",
                defaultValue: "Command or app path, e.g. open -a Fork $folder"
            )
            : GotooL10n.text(
                "prefs.quickLaunch.editor.appTargetPlaceholder",
                defaultValue: "e.g. /Applications/Fork.app"
            )
        GotooAccessibilityHelpers.associateLabel(targetLabel, with: targetField, fallbackLabel: targetLabel.stringValue)

        let previousResponder = window?.firstResponder
        chooseAppButton.isHidden = isShell
        chooseAppButton.isEnabled = isApp
        executionModePopUp.isEnabled = isShell
        executionModePopUp.alphaValue = isShell ? 1.0 : 0.45
        refreshToggle.isEnabled = isShell
        refreshToggle.alphaValue = isShell ? 1.0 : 0.45

        if rebuildLoop && changed {
            layoutControls(resizeWindow: false)
            rebuildKeyViewLoopPreservingFirstResponder(
                fallbackFirstResponder: kindSegment,
                previousFirstResponder: previousResponder
            )
        }
    }

    @objc private func chooseAppAction() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.quickLaunch.editor.chooseAppTitle", defaultValue: "Choose Application")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let appURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.targetField.stringValue = appURL.path
            if self.nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.nameField.stringValue = QuickLaunchService.displayNameForApp(at: appURL.path)
            }
            self.updateSaveEnabled()
        }
    }

    private func refreshShortcutButtonState(rebuildLoop: Bool = true) {
        let stateSuffix: String
        if isRecordingShortcut {
            let prompt = GotooL10n.text(
                "prefs.quickLaunch.editor.recordingShortcut",
                defaultValue: "Press shortcut… (Esc to cancel, Delete to clear)"
            )
            shortcutButton.title = prompt
            shortcutButton.style = .accent
            stateSuffix = prompt
        } else if let shortcut = recordedShortcut, !shortcut.keyEquivalent.isEmpty {
            shortcutButton.title = shortcut.displayString
            shortcutButton.style = .neutral
            stateSuffix = shortcut.displayString
        } else {
            shortcutButton.title = GotooL10n.text(
                "prefs.quickLaunch.editor.recordShortcutPlaceholder",
                defaultValue: "Click to Record Shortcut…"
            )
            shortcutButton.style = .neutral
            stateSuffix = GotooL10n.text(
                "prefs.quickLaunch.editor.a11y.shortcutNotAssigned",
                defaultValue: "Not assigned"
            )
        }

        shortcutButton.setAccessibilityTitleUIElement(shortcutLabel)
        shortcutButton.setAccessibilityLabel(
            GotooAccessibilityHelpers.stateAwareLabel(
                baseLabel: shortcutLabel.stringValue,
                stateSuffix: stateSuffix
            )
        )

        let previousResponder = window?.firstResponder
        let shouldEnableClear = recordedShortcut != nil && !isRecordingShortcut
        let clearChanged = (clearShortcutButton.isEnabled != shouldEnableClear)
        clearShortcutButton.isEnabled = shouldEnableClear
        if rebuildLoop && clearChanged {
            rebuildKeyViewLoopPreservingFirstResponder(
                fallbackFirstResponder: shortcutButton,
                previousFirstResponder: previousResponder
            )
        }
    }

    private func stopShortcutRecording(announceCancel: Bool = false) {
        let wasRecording = isRecordingShortcut
        if let monitor = shortcutMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutMonitor = nil
        }
        isRecordingShortcut = false
        refreshShortcutButtonState()
        if announceCancel && wasRecording {
            announcementService.announce(
                GotooL10n.text(
                    "prefs.quickLaunch.editor.a11y.recordingCancelled",
                    defaultValue: "Shortcut recording cancelled."
                ),
                priority: .low,
                channel: .quickLaunch,
                element: window
            )
        }
    }

    @objc private func toggleShortcutRecording() {
        if isRecordingShortcut {
            stopShortcutRecording(announceCancel: true)
            return
        }
        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        layoutControls(resizeWindow: false)
        isRecordingShortcut = true
        refreshShortcutButtonState()

        announcementService.announce(
            GotooL10n.text(
                "prefs.quickLaunch.editor.a11y.recordingStarted",
                defaultValue: "Recording keyboard shortcut. Press a key combination, Escape to cancel, or Delete to clear."
            ),
            priority: .medium,
            channel: .quickLaunch,
            element: window
        )

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecordingShortcut else { return event }
            if event.keyCode == 53 {  // Esc cancels recording
                self.stopShortcutRecording(announceCancel: true)
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && flags.isEmpty {  // Bare Delete clears shortcut
                self.recordedShortcut = nil
                self.conflictLabel.stringValue = ""
                self.conflictLabel.isHidden = true
                self.layoutControls(resizeWindow: false)
                self.stopShortcutRecording(announceCancel: false)
                self.announceShortcutCleared()
                return nil
            }
            guard let binding = KeyBinding.from(event: event) else {
                self.handleInvalidShortcutAttempt()
                return nil
            }
            self.stopShortcutRecording(announceCancel: false)
            self.applyRecordedBinding(binding)
            return nil
        }
    }

    private func handleInvalidShortcutAttempt() {
        NSSound.beep()
        announcementService.announce(
            GotooL10n.text(
                "prefs.quickLaunch.editor.a11y.invalidShortcut",
                defaultValue: "Invalid keyboard shortcut. Include a modifier key such as Command, Option, or Control."
            ),
            priority: .high,
            channel: .quickLaunch,
            element: window
        )
    }

    private func announceShortcutCleared() {
        announcementService.announce(
            GotooL10n.text(
                "prefs.quickLaunch.editor.a11y.shortcutCleared",
                defaultValue: "Keyboard shortcut cleared."
            ),
            priority: .medium,
            channel: .quickLaunch,
            element: window
        )
    }

    private func applyRecordedBinding(_ binding: KeyBinding) {
        let settings = AppState.shared.settings
        if let conflict = QuickLaunchService.findShortcutConflict(
            for: binding,
            excludingItemID: existingItem?.id,
            quickLaunchItems: allQuickLaunchItems,
            preset: settings.shortcutPreset,
            customShortcuts: settings.customShortcuts
        ) {
            let message: String
            switch conflict {
            case .shortcutAction(let actionID):
                let conflictTitle = ShortcutRegistry.descriptor(for: actionID).title
                message = String(
                    format: GotooL10n.text(
                        "prefs.quickLaunch.editor.conflictBuiltin",
                        defaultValue: "%@ is already assigned to \"%@\". Choose another shortcut."
                    ),
                    binding.displayString,
                    conflictTitle
                )
            case .quickLaunchItem(_, let otherName):
                message = String(
                    format: GotooL10n.text(
                        "prefs.quickLaunch.editor.conflictQuickLaunch",
                        defaultValue: "%@ is already assigned to Quick Launch item \"%@\". Choose another shortcut."
                    ),
                    binding.displayString,
                    otherName
                )
            }
            conflictLabel.stringValue = message
            conflictLabel.isHidden = false
            layoutControls(resizeWindow: false)
            NSSound.beep()
            announcementService.announce(
                message,
                priority: .high,
                channel: .quickLaunch,
                element: window
            )
            return
        }

        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        recordedShortcut = binding
        refreshShortcutButtonState()
        layoutControls(resizeWindow: false)
        announcementService.announce(
            String(
                format: GotooL10n.text(
                    "prefs.quickLaunch.editor.a11y.shortcutAssigned",
                    defaultValue: "Keyboard shortcut set to %@."
                ),
                binding.displayString
            ),
            priority: .medium,
            channel: .quickLaunch,
            element: window
        )
    }

    @objc private func clearShortcutAction() {
        stopShortcutRecording(announceCancel: false)
        recordedShortcut = nil
        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        refreshShortcutButtonState()
        layoutControls(resizeWindow: false)
        announceShortcutCleared()
    }

    internal func selectKindForTesting(_ kind: QuickLaunchKind) {
        kindSegment.selectedIndex = (kind == .application) ? 1 : 0
        selectedKind = kind
        updateShellControlsEnabled()
    }

    internal func applyRecordedBindingForTesting(_ binding: KeyBinding) {
        applyRecordedBinding(binding)
    }

    internal func handleInvalidShortcutForTesting() {
        handleInvalidShortcutAttempt()
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        nameField.textField
    }

    private func updateSaveEnabled(rebuildLoop: Bool = true) {
        let hasName = !nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTarget = !targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldEnable = hasName && hasTarget
        if saveButton.isEnabled != shouldEnable {
            let previousResponder = window?.firstResponder
            saveButton.isEnabled = shouldEnable
            if rebuildLoop {
                rebuildKeyViewLoopPreservingFirstResponder(
                    fallbackFirstResponder: cancelButton,
                    previousFirstResponder: previousResponder
                )
            }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        stopShortcutRecording(announceCancel: false)
    }

    public override func cancelOperation(_ sender: Any?) {
        if isRecordingShortcut {
            stopShortcutRecording(announceCancel: true)
            return
        }
        cancelAction()
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        stopShortcutRecording(announceCancel: false)
        let trimmedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedTarget.isEmpty else { return }
        let trimmedArgs = argumentsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSymbol: String
        if let existing = existingItem, existing.kind == selectedKind {
            resolvedSymbol = existing.symbolName
        } else {
            resolvedSymbol = (selectedKind == .application) ? "app.badge" : "terminal.fill"
        }

        didFinish = true
        resultItem = QuickLaunchItem(
            id: existingItem?.id ?? UUID(),
            name: trimmedName,
            kind: selectedKind,
            target: trimmedTarget,
            arguments: trimmedArgs,
            symbolName: resolvedSymbol,
            isEnabled: existingItem?.isEnabled ?? true,
            executionMode: selectedExecutionMode,
            shortcut: recordedShortcut,
            refreshPanesOnExit: refreshPanesOnExit
        )
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        stopShortcutRecording(announceCancel: false)
        didFinish = true
        resultItem = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
