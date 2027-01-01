import AppKit
import Foundation

/// Themed sheet editor for editing a `QuickLaunchItem`, including execution mode, refresh behavior, and hotkey recording.
@MainActor
public final class QuickLaunchEditorSheetController: GotooAccessibleWindowController, NSWindowDelegate {

    public let nameField = GotooCapsuleTextField(frame: .zero)
    public let kindSegment: GotooSegmentedPill
    public let targetField = GotooCapsuleTextField(frame: .zero)
    public let argumentsField = GotooCapsuleTextField(frame: .zero)
    public let executionModePopUp = GotooPopUpButton(frame: .zero)
    public let refreshToggle: GotooToggleSwitch
    public let shortcutButton: GotooPillButton
    public let clearShortcutButton: GotooPillButton
    public let conflictLabel: NSTextField
    public let cancelButton: GotooPillButton
    public let saveButton: GotooPillButton

    public private(set) var resultItem: QuickLaunchItem?

    private let existingItem: QuickLaunchItem
    private let allQuickLaunchItems: [QuickLaunchItem]
    private var selectedKind: QuickLaunchKind
    private var selectedExecutionMode: QuickLaunchExecutionMode
    private var refreshPanesOnExit: Bool
    private var recordedShortcut: KeyBinding?
    private var isRecordingShortcut = false
    private var shortcutMonitor: Any?
    private var didFinish = false

    private let executionModes: [QuickLaunchExecutionMode] = QuickLaunchExecutionMode.allCases

    public init(existing: QuickLaunchItem, allQuickLaunchItems: [QuickLaunchItem]) {
        self.existingItem = existing
        self.allQuickLaunchItems = allQuickLaunchItems
        self.selectedKind = existing.kind
        self.selectedExecutionMode = existing.executionMode
        self.refreshPanesOnExit = existing.refreshPanesOnExit
        self.recordedShortcut = existing.shortcut

        self.kindSegment = GotooSegmentedPill(titles: [
            QuickLaunchKind.shellCommand.localizedTitle,
            QuickLaunchKind.application.localizedTitle,
        ])
        self.refreshToggle = GotooToggleSwitch(isOn: existing.refreshPanesOnExit, onToggle: { _ in })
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

        let winTitle = GotooL10n.text("prefs.quickLaunch.editor.title", defaultValue: "Edit Quick Launch Item")
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 472),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = winTitle
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI(sheetTitle: winTitle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(sheetTitle: String) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let pad: CGFloat = 20
        let contentW = content.bounds.width - pad * 2
        var topY = content.bounds.height - 20

        let heading = NSTextField.gotooOpticallyCenteredLabel(
            sheetTitle,
            font: DesignTokens.fontTitle(14),
            textColor: theme.inkPrimary
        )
        heading.frame = NSRect(x: pad, y: topY - 22, width: contentW, height: 22)
        content.addSubview(heading)
        topY -= 34

        // Row 1: Name + Kind
        let kindW: CGFloat = 176
        let nameW = contentW - kindW - 10
        let nameLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldName", defaultValue: "Name"),
            frame: NSRect(x: pad, y: topY - 16, width: nameW, height: 16),
            theme: theme
        )
        content.addSubview(nameLbl)

        let kindLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldKind", defaultValue: "Type"),
            frame: NSRect(x: pad + nameW + 10, y: topY - 16, width: kindW, height: 16),
            theme: theme
        )
        content.addSubview(kindLbl)
        topY -= 20

        nameField.stringValue = existingItem.name
        nameField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchNamePlaceholder",
            defaultValue: "Display name, e.g. Git Status / Preview Script"
        )
        nameField.font = DesignTokens.fontBody(13)
        nameField.frame = NSRect(x: pad, y: topY - 28, width: nameW, height: 28)
        nameField.applyTheme()
        nameField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(nameLbl, with: nameField, fallbackLabel: nameLbl.stringValue)
        content.addSubview(nameField)

        kindSegment.selectedIndex = (selectedKind == .application) ? 1 : 0
        kindSegment.frame = NSRect(x: pad + nameW + 10, y: topY - 28, width: kindW, height: 28)
        kindSegment.setAccessibilityLabel(kindLbl.stringValue)
        kindSegment.onSelect = { [weak self] idx in
            guard let self else { return }
            self.selectedKind = (idx == 1) ? .application : .shellCommand
            self.updateShellControlsEnabled()
        }
        content.addSubview(kindSegment)
        topY -= 40

        // Row 2: Target
        let targetLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldTarget", defaultValue: "Command or Application Path"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(targetLbl)
        topY -= 20

        targetField.stringValue = existingItem.target
        targetField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchTargetPlaceholder",
            defaultValue: "Command or app path, e.g. open -a Fork $folder"
        )
        targetField.font = DesignTokens.fontMonoDigits(12)
        targetField.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        targetField.applyTheme()
        targetField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(targetLbl, with: targetField, fallbackLabel: targetLbl.stringValue)
        content.addSubview(targetField)
        topY -= 40

        // Row 3: Arguments
        let argsLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldArguments", defaultValue: "Arguments (Optional)"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(argsLbl)
        topY -= 20

        argumentsField.stringValue = existingItem.arguments
        argumentsField.placeholderString = GotooL10n.text(
            "prefs.quickLaunch.editor.argumentsPlaceholder",
            defaultValue: "e.g. -av --progress $files $target_folder"
        )
        argumentsField.font = DesignTokens.fontMonoDigits(12)
        argumentsField.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        argumentsField.applyTheme()
        GotooAccessibilityHelpers.associateLabel(argsLbl, with: argumentsField, fallbackLabel: argsLbl.stringValue)
        content.addSubview(argumentsField)
        topY -= 34

        let varsHint = NSTextField(
            wrappingLabelWithString: String(
                format: GotooL10n.text("prefs.quickLaunch.editor.variablesHint", defaultValue: "Macros: %@"),
                QuickLaunchService.supportedVariablesSummary
            )
        )
        varsHint.font = DesignTokens.fontSmall(10.5)
        varsHint.textColor = theme.inkTertiary
        varsHint.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        content.addSubview(varsHint)
        topY -= 36

        // Row 4: Execution Mode
        let modeLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldExecutionMode", defaultValue: "Shell Execution Mode"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(modeLbl)
        topY -= 20

        let modeTitles = executionModes.map(\.localizedTitle)
        let modeIndex = executionModes.firstIndex(of: selectedExecutionMode) ?? 0
        executionModePopUp.setItems(modeTitles, selectedIndex: modeIndex)
        executionModePopUp.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        executionModePopUp.setAccessibilityLabel(modeLbl.stringValue)
        executionModePopUp.onSelect = { [weak self] idx, _ in
            guard let self, let mode = self.executionModes[safe: idx] else { return }
            self.selectedExecutionMode = mode
        }
        content.addSubview(executionModePopUp)
        topY -= 40

        // Row 5: Refresh panes on exit toggle
        let refreshRowH: CGFloat = 26
        let refreshLbl = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("prefs.quickLaunch.editor.refreshPanesOnExit", defaultValue: "Refresh affected local panes after command exits"),
            font: DesignTokens.fontBody(12.5),
            textColor: theme.inkPrimary
        )
        refreshLbl.frame = NSRect(x: pad, y: topY - refreshRowH, width: contentW - 46, height: refreshRowH)
        content.addSubview(refreshLbl)

        refreshToggle.frame = NSRect(x: content.bounds.width - pad - 36, y: topY - refreshRowH + 3, width: 36, height: 20)
        refreshToggle.setAccessibilityLabel(refreshLbl.stringValue)
        refreshToggle.onToggle = { [weak self] on in
            self?.refreshPanesOnExit = on
        }
        content.addSubview(refreshToggle)
        topY -= 38

        // Row 6: Shortcut recorder
        let shortcutLbl = makeFieldLabel(
            GotooL10n.text("prefs.quickLaunch.editor.fieldShortcut", defaultValue: "Keyboard Shortcut"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(shortcutLbl)
        topY -= 20

        let clearW: CGFloat = 68
        let recordW = contentW - clearW - 8
        shortcutButton.frame = NSRect(x: pad, y: topY - 28, width: recordW, height: 28)
        shortcutButton.target = self
        shortcutButton.action = #selector(toggleShortcutRecording)
        shortcutButton.setAccessibilityLabel(shortcutLbl.stringValue)
        content.addSubview(shortcutButton)

        clearShortcutButton.frame = NSRect(x: pad + recordW + 8, y: topY - 28, width: clearW, height: 28)
        clearShortcutButton.target = self
        clearShortcutButton.action = #selector(clearShortcutAction)
        content.addSubview(clearShortcutButton)
        topY -= 34

        conflictLabel.font = DesignTokens.fontSmall(11)
        conflictLabel.textColor = theme.danger
        conflictLabel.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        conflictLabel.isHidden = true
        content.addSubview(conflictLabel)

        // Footer buttons
        saveButton.target = self
        saveButton.action = #selector(saveAction)
        saveButton.keyEquivalent = "\r"
        let saveW = max(84, ceil(saveButton.intrinsicContentSize.width) + 12)
        saveButton.frame = NSRect(x: content.bounds.width - pad - saveW, y: 18, width: saveW, height: 28)
        content.addSubview(saveButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        let cancelW = max(76, ceil(cancelButton.intrinsicContentSize.width) + 12)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 10 - cancelW, y: 18, width: cancelW, height: 28)
        content.addSubview(cancelButton)

        refreshShortcutButtonState()
        updateShellControlsEnabled()
        updateSaveEnabled()
        rebuildKeyViewLoop()

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            win.makeFirstResponder(self.nameField.textField)
        }
    }

    private func makeFieldLabel(_ text: String, frame: NSRect, theme: ResolvedTheme) -> NSTextField {
        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: DesignTokens.fontSmall(11.5),
            textColor: theme.inkSecondary
        )
        lbl.frame = frame
        return lbl
    }

    private func updateShellControlsEnabled() {
        let isShell = (selectedKind == .shellCommand)
        executionModePopUp.isEnabled = isShell
        executionModePopUp.alphaValue = isShell ? 1.0 : 0.45
        refreshToggle.isEnabled = isShell
        refreshToggle.alphaValue = isShell ? 1.0 : 0.45
    }

    private func refreshShortcutButtonState() {
        if isRecordingShortcut {
            shortcutButton.title = GotooL10n.text(
                "prefs.quickLaunch.editor.recordingShortcut",
                defaultValue: "Press shortcut… (Esc to cancel, Delete to clear)"
            )
            shortcutButton.style = .accent
        } else if let shortcut = recordedShortcut, !shortcut.keyEquivalent.isEmpty {
            shortcutButton.title = shortcut.displayString
            shortcutButton.style = .neutral
        } else {
            shortcutButton.title = GotooL10n.text(
                "prefs.quickLaunch.editor.recordShortcutPlaceholder",
                defaultValue: "Click to Record Shortcut…"
            )
            shortcutButton.style = .neutral
        }
        clearShortcutButton.isEnabled = recordedShortcut != nil && !isRecordingShortcut
    }

    private func stopShortcutRecording() {
        if let monitor = shortcutMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutMonitor = nil
        }
        isRecordingShortcut = false
        refreshShortcutButtonState()
    }

    @objc private func toggleShortcutRecording() {
        if isRecordingShortcut {
            stopShortcutRecording()
            return
        }
        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        isRecordingShortcut = true
        refreshShortcutButtonState()

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecordingShortcut else { return event }
            if event.keyCode == 53 {  // Esc cancels recording
                self.stopShortcutRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && flags.isEmpty {  // Bare Delete clears shortcut
                self.recordedShortcut = nil
                self.conflictLabel.stringValue = ""
                self.conflictLabel.isHidden = true
                self.stopShortcutRecording()
                return nil
            }
            guard let binding = KeyBinding.from(event: event) else {
                NSSound.beep()
                return nil
            }
            self.stopShortcutRecording()
            self.applyRecordedBinding(binding)
            return nil
        }
    }

    private func applyRecordedBinding(_ binding: KeyBinding) {
        let settings = AppState.shared.settings
        if let conflict = QuickLaunchService.findShortcutConflict(
            for: binding,
            excludingItemID: existingItem.id,
            quickLaunchItems: allQuickLaunchItems,
            preset: settings.shortcutPreset,
            customShortcuts: settings.customShortcuts
        ) {
            switch conflict {
            case .shortcutAction(let actionID):
                let conflictTitle = ShortcutRegistry.descriptor(for: actionID).title
                conflictLabel.stringValue = String(
                    format: GotooL10n.text(
                        "prefs.quickLaunch.editor.conflictBuiltin",
                        defaultValue: "%@ is already assigned to \"%@\". Choose another shortcut."
                    ),
                    binding.displayString,
                    conflictTitle
                )
                conflictLabel.isHidden = false
                NSSound.beep()
            case .quickLaunchItem(_, let otherName):
                conflictLabel.stringValue = String(
                    format: GotooL10n.text(
                        "prefs.quickLaunch.editor.conflictQuickLaunch",
                        defaultValue: "%@ is already assigned to Quick Launch item \"%@\". Choose another shortcut."
                    ),
                    binding.displayString,
                    otherName
                )
                conflictLabel.isHidden = false
                NSSound.beep()
            }
            return
        }

        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        recordedShortcut = binding
        refreshShortcutButtonState()
    }

    @objc private func clearShortcutAction() {
        stopShortcutRecording()
        recordedShortcut = nil
        conflictLabel.stringValue = ""
        conflictLabel.isHidden = true
        refreshShortcutButtonState()
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        nameField.textField
    }

    private func updateSaveEnabled() {
        let hasName = !nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTarget = !targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldEnable = hasName && hasTarget
        if saveButton.isEnabled != shouldEnable {
            saveButton.isEnabled = shouldEnable
            rebuildKeyViewLoop()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        stopShortcutRecording()
    }

    public override func cancelOperation(_ sender: Any?) {
        if isRecordingShortcut {
            stopShortcutRecording()
            return
        }
        cancelAction()
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        stopShortcutRecording()
        let trimmedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedTarget.isEmpty else { return }
        let trimmedArgs = argumentsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSymbol: String
        if existingItem.kind == selectedKind {
            resolvedSymbol = existingItem.symbolName
        } else {
            resolvedSymbol = (selectedKind == .application) ? "app.badge" : "terminal.fill"
        }

        didFinish = true
        resultItem = QuickLaunchItem(
            id: existingItem.id,
            name: trimmedName,
            kind: selectedKind,
            target: trimmedTarget,
            arguments: trimmedArgs,
            symbolName: resolvedSymbol,
            isEnabled: existingItem.isEnabled,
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
        stopShortcutRecording()
        didFinish = true
        resultItem = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
