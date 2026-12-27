import AppKit
import GotooAI

/// Themed sheet editor for creating or editing a `CustomAICommand`.
@MainActor
public final class CustomAICommandEditorSheetController: GotooAccessibleWindowController {

    public let titleField = GotooCapsuleTextField(frame: .zero)
    public let iconField = GotooCapsuleTextField(frame: .zero)
    public let promptField = GotooCapsuleTextField(frame: .zero)
    public let providerPopUp = GotooPopUpButton(frame: .zero)
    public let modelField = GotooCapsuleTextField(frame: .zero)
    public let cancelButton: GotooPillButton
    public let saveButton: GotooPillButton

    public private(set) var resultCommand: CustomAICommand?

    private let existingCommand: CustomAICommand?
    private let providerOptions: [AIProviderPreference?] = [nil] + AIProviderPreference.allCases
    private var selectedProviderIndex: Int = 0
    private var didFinish = false

    public init(existing: CustomAICommand? = nil) {
        self.existingCommand = existing
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        self.saveButton = GotooPillButton(
            title: GotooL10n.text("common.save", defaultValue: "Save"),
            style: .accent
        )

        let winTitle =
            existing == nil
            ? GotooL10n.text("prefs.ai.customCommands.editorNewTitle", defaultValue: "New Custom AI Command")
            : GotooL10n.text("prefs.ai.customCommands.editorEditTitle", defaultValue: "Edit Custom AI Command")
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 376),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = winTitle
        win.isReleasedWhenClosed = false
        super.init(window: win)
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

        let heading = NSTextField(labelWithString: sheetTitle)
        heading.font = DesignTokens.fontTitle(14)
        heading.textColor = theme.inkPrimary
        heading.frame = NSRect(x: pad, y: topY - 22, width: contentW, height: 22)
        content.addSubview(heading)
        topY -= 32

        // Row 1: Title + Icon
        let iconW: CGFloat = 152
        let titleW = contentW - iconW - 10

        let titleLbl = makeFieldLabel(
            GotooL10n.text("prefs.ai.customCommands.fieldTitle", defaultValue: "Title"),
            frame: NSRect(x: pad, y: topY - 16, width: titleW, height: 16),
            theme: theme
        )
        content.addSubview(titleLbl)

        let iconLbl = makeFieldLabel(
            GotooL10n.text("prefs.ai.customCommands.fieldIcon", defaultValue: "SF Symbol Icon"),
            frame: NSRect(x: pad + titleW + 10, y: topY - 16, width: iconW, height: 16),
            theme: theme
        )
        content.addSubview(iconLbl)
        topY -= 20

        titleField.stringValue = existingCommand?.title ?? ""
        titleField.placeholderString = GotooL10n.text(
            "prefs.ai.customCommands.titlePlaceholder",
            defaultValue: "e.g. Group Invoices by Vendor"
        )
        titleField.font = DesignTokens.fontBody(13)
        titleField.frame = NSRect(x: pad, y: topY - 28, width: titleW, height: 28)
        titleField.applyTheme()
        titleField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(titleLbl, with: titleField, fallbackLabel: titleLbl.stringValue)
        content.addSubview(titleField)

        iconField.stringValue = existingCommand?.iconName ?? CustomAICommand.defaultIconName
        iconField.placeholderString = CustomAICommand.defaultIconName
        iconField.font = DesignTokens.fontMonoDigits(11.5)
        iconField.frame = NSRect(x: pad + titleW + 10, y: topY - 28, width: iconW, height: 28)
        iconField.applyTheme()
        GotooAccessibilityHelpers.associateLabel(iconLbl, with: iconField, fallbackLabel: iconLbl.stringValue)
        content.addSubview(iconField)
        topY -= 40

        // Row 2: Prompt Template
        let promptLbl = makeFieldLabel(
            GotooL10n.text("prefs.ai.customCommands.fieldPrompt", defaultValue: "Prompt Template"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(promptLbl)
        topY -= 20

        promptField.stringValue = existingCommand?.promptTemplate ?? ""
        promptField.placeholderString = GotooL10n.text(
            "prefs.ai.customCommands.promptPlaceholder",
            defaultValue: "e.g. Group invoices in $folder by vendor for {date}"
        )
        promptField.font = DesignTokens.fontBody(12.5)
        promptField.frame = NSRect(x: pad, y: topY - 30, width: contentW, height: 30)
        promptField.applyTheme()
        promptField.onTextChanged = { [weak self] _ in self?.updateSaveEnabled() }
        GotooAccessibilityHelpers.associateLabel(promptLbl, with: promptField, fallbackLabel: promptLbl.stringValue)
        content.addSubview(promptField)
        topY -= 34

        let varsHint = NSTextField(
            wrappingLabelWithString: String(
                format: GotooL10n.text("prefs.ai.customCommands.variablesHint", defaultValue: "Variables: %@"),
                AIPromptTemplateExpander.supportedVariablesSummary
            )
        )
        varsHint.font = DesignTokens.fontSmall(10.5)
        varsHint.textColor = theme.inkTertiary
        varsHint.frame = NSRect(x: pad, y: topY - 18, width: contentW, height: 18)
        content.addSubview(varsHint)
        topY -= 28

        // Row 3: Optional Provider Override
        let providerLbl = makeFieldLabel(
            GotooL10n.text("prefs.ai.customCommands.fieldProvider", defaultValue: "Provider Override (Optional)"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(providerLbl)
        topY -= 20

        let providerTitles =
            [
                GotooL10n.text("prefs.ai.customCommands.providerInherit", defaultValue: "Inherit Global Routing")
            ] + AIProviderPreference.allCases.map(\.localizedTitle)
        if let existingPref = existingCommand?.preferredProvider,
            let idx = AIProviderPreference.allCases.firstIndex(of: existingPref)
        {
            selectedProviderIndex = idx + 1
        } else {
            selectedProviderIndex = 0
        }
        providerPopUp.setItems(providerTitles, selectedIndex: selectedProviderIndex)
        providerPopUp.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        providerPopUp.setAccessibilityLabel(providerLbl.stringValue)
        providerPopUp.onSelect = { [weak self] idx, _ in
            self?.selectedProviderIndex = idx
        }
        content.addSubview(providerPopUp)
        topY -= 40

        // Row 4: Optional Model Override
        let modelLbl = makeFieldLabel(
            GotooL10n.text("prefs.ai.customCommands.fieldModel", defaultValue: "Model Override (Optional)"),
            frame: NSRect(x: pad, y: topY - 16, width: contentW, height: 16),
            theme: theme
        )
        content.addSubview(modelLbl)
        topY -= 20

        modelField.stringValue = existingCommand?.preferredModel ?? ""
        modelField.placeholderString = GotooL10n.text(
            "prefs.ai.customCommands.modelPlaceholder",
            defaultValue: "Leave blank to use default local or cloud model (e.g. qwen2.5:14b / gpt-4o-mini)"
        )
        modelField.font = DesignTokens.fontMonoDigits(11.5)
        modelField.frame = NSRect(x: pad, y: topY - 28, width: contentW, height: 28)
        modelField.applyTheme()
        GotooAccessibilityHelpers.associateLabel(modelLbl, with: modelField, fallbackLabel: modelLbl.stringValue)
        content.addSubview(modelField)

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

        updateSaveEnabled()
        rebuildKeyViewLoop()

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            win.makeFirstResponder(self.titleField.textField)
        }
    }

    private func makeFieldLabel(_ text: String, frame: NSRect, theme: ResolvedTheme) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.textColor = theme.inkSecondary
        lbl.frame = frame
        return lbl
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        titleField.textField
    }

    private func updateSaveEnabled() {
        let hasTitle = !titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPrompt = !promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldEnable = hasTitle && hasPrompt
        if saveButton.isEnabled != shouldEnable {
            saveButton.isEnabled = shouldEnable
            rebuildKeyViewLoop()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !prompt.isEmpty else { return }
        let icon = iconField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider: AIProviderPreference? = providerOptions[safe: selectedProviderIndex] ?? nil
        let now = Date()

        didFinish = true
        resultCommand = CustomAICommand(
            id: existingCommand?.id ?? UUID(),
            title: title,
            promptTemplate: prompt,
            iconName: icon.isEmpty ? CustomAICommand.defaultIconName : icon,
            isEnabled: existingCommand?.isEnabled ?? true,
            preferredProvider: provider,
            preferredModel: model.isEmpty ? nil : model,
            createdAt: existingCommand?.createdAt ?? now,
            updatedAt: now
        )
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        resultCommand = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
