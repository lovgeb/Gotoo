import AppKit

/// Compact clickable chip showing the first line of a local folder's note beside the path bar.
@MainActor
public final class FolderNoteChipButton: GotooFocusableView {

    public var onClick: (() -> Void)?

    public private(set) var note: FolderNote?
    public private(set) var typographyTier: TypographyTier = .standard

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    public override var isFlipped: Bool { false }
    public override var isKeyboardFocusable: Bool { !isHidden && note != nil }
    public override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    public var displayFirstLine: String {
        note?.firstLine ?? ""
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(GotooL10n.text("folderNote.chip.a11y", defaultValue: "Folder Note"))
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func configure(note: FolderNote?) {
        let resolved: FolderNote? = (note?.isEmpty == false) ? note : nil
        guard self.note != resolved else { return }
        self.note = resolved
        updateAccessibilityAndTooltip()
        needsDisplay = true
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        needsDisplay = true
    }

    public func idealWidth(maxWidth: CGFloat) -> CGFloat {
        let clampedMax = max(0, floor(maxWidth))
        guard clampedMax > 0, let note, !note.isEmpty else { return 0 }
        let font = chipFont()
        let firstLine = note.firstLine
        let measured = ceil((firstLine as NSString).size(withAttributes: [.font: font]).width)
        let leadingChrome: CGFloat = note.color != nil ? (7 + 6 + 5) : (7 + 11 + 4)
        let trailingPad: CGFloat = 8
        let desired = leadingChrome + measured + trailingPad
        let upperCap = min(clampedMax, 210)
        return min(upperCap, max(min(upperCap, 54), desired))
    }

    private func chipFont() -> NSFont {
        DesignTokens.fontSmall(typographyTier == .standard ? 11.0 : 10.0)
    }

    private func updateAccessibilityAndTooltip() {
        guard let note, !note.isEmpty else {
            toolTip = nil
            setAccessibilityLabel(GotooL10n.text("folderNote.chip.a11y", defaultValue: "Folder Note"))
            setAccessibilityHelp(nil)
            return
        }
        let firstLine = note.firstLine
        setAccessibilityLabel(
            String(
                format: GotooL10n.text("folderNote.chip.a11yWithText", defaultValue: "Folder Note: %@"),
                firstLine
            )
        )
        let hint = GotooL10n.text("folderNote.chip.tooltipHint", defaultValue: "Click to view or edit folder note")
        setAccessibilityHelp(hint)
        let preview = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        toolTip = "\(preview)\n\n\(hint)"
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        guard !isHidden, bounds.width > 4, bounds.height > 4 else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isHidden, note != nil else { return }
        onClick?()
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard !isHidden, note != nil else { return false }
        onClick?()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let note, !note.isEmpty else { return }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        if let tint = note.color {
            tint.pillFillColor(for: theme, isActive: isHovered, isHovered: isHovered).setFill()
            pill.fill()
            tint.pillBorderColor(for: theme, isActive: isHovered).setStroke()
        } else {
            (isHovered ? theme.controlHover : theme.controlBg).setFill()
            pill.fill()
            (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).setStroke()
        }
        pill.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        pill.stroke()

        let dotDiameter: CGFloat = 6
        let leadingPad: CGFloat = 7
        let trailingPad: CGFloat = 7
        let textStartX: CGFloat
        if note.color != nil {
            textStartX = leadingPad + dotDiameter + 5
        } else {
            textStartX = leadingPad + 11 + 4
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: chipFont(),
            .foregroundColor: isHovered ? theme.inkPrimary : theme.inkSecondary,
        ]
        let textRect = NSRect(
            x: textStartX,
            y: bounds.minY,
            width: max(12, bounds.width - textStartX - trailingPad),
            height: bounds.height
        )
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            note.firstLine,
            attributes: attrs,
            in: textRect,
            isFlipped: false,
            backingScale: scale
        )

        if let tint = note.color {
            let dotY = floor((textMidY - dotDiameter * 0.5) * scale) / scale
            let dotRect = NSRect(x: leadingPad, y: dotY, width: dotDiameter, height: dotDiameter)
            tint.dotColor(for: theme).setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        } else {
            let iconRect = NSRect(x: leadingPad, y: textMidY - 5.5, width: 11, height: 11)
            GotooSymbolMetrics.drawCenteredSymbol(
                "note.text",
                pointSize: 9.5,
                weight: .medium,
                tint: theme.inkTertiary,
                in: iconRect,
                accessibilityDescription: GotooL10n.text("folderNote.chip.a11y", defaultValue: "Folder Note"),
                backingScale: scale,
                isFlipped: false
            )
        }

        drawKeyboardFocusRingIfNeeded()
    }
}

/// Lightweight AppKit popover controller for viewing and editing a local folder's note and color.
@MainActor
public final class FolderNotePopoverController: NSViewController, NSTextViewDelegate {

    public var onSave: ((FolderNote?) -> Void)?
    public var onRequestClose: (() -> Void)?

    private let folderURL: URL
    private var selectedColor: TabTintColor?
    private let initialNote: FolderNote?

    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12.5))
    private let folderNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        lineBreakMode: .byTruncatingMiddle
    )
    private let colorStack = NSStackView()
    private var colorButtons: [(button: GotooHoverButton, color: TabTintColor?)] = []
    private let scrollView = NSScrollView(frame: .zero)
    private let textView = NSTextView(frame: .zero)
    private let clearButton = GotooPillButton(
        title: GotooL10n.text("folderNote.popover.remove", defaultValue: "Remove"),
        style: .neutral
    )
    private let cancelButton = GotooPillButton(
        title: GotooL10n.text("folderNote.popover.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let saveButton = GotooPillButton(
        title: GotooL10n.text("folderNote.popover.save", defaultValue: "Save"),
        style: .accent
    )

    public init(folderURL: URL, note: FolderNote?) {
        self.folderURL = folderURL
        self.initialNote = note
        self.selectedColor = note?.color
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 224))
        root.wantsLayer = true
        self.view = root

        let theme = AppState.shared.resolvedTheme

        titleLabel.stringValue = GotooL10n.text("folderNote.popover.title", defaultValue: "Folder Note")
        titleLabel.textColor = theme.inkPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)

        folderNameLabel.stringValue = folderURL.lastPathComponent
        folderNameLabel.textColor = theme.inkSecondary
        folderNameLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(folderNameLabel)

        colorStack.orientation = .horizontal
        colorStack.spacing = 4
        colorStack.alignment = .centerY
        colorStack.translatesAutoresizingMaskIntoConstraints = false

        let noneBtn = makeColorButton(color: nil, theme: theme)
        colorButtons.append((noneBtn, nil))
        colorStack.addArrangedSubview(noneBtn)

        for color in TabTintColor.allCases {
            let btn = makeColorButton(color: color, theme: theme)
            colorButtons.append((btn, color))
            colorStack.addArrangedSubview(btn)
        }
        root.addSubview(colorStack)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.inputBackground
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = DesignTokens.radiusControl
        scrollView.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        scrollView.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = DesignTokens.fontSmall(12)
        textView.textColor = theme.inkPrimary
        textView.insertionPointColor = theme.accent
        textView.backgroundColor = theme.inputBackground
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = initialNote?.text ?? ""
        textView.delegate = self
        textView.setAccessibilityLabel(GotooL10n.text("folderNote.popover.editorA11y", defaultValue: "Folder note text"))
        scrollView.documentView = textView
        root.addSubview(scrollView)

        clearButton.controlSize = .small
        clearButton.font = DesignTokens.fontSmall(11)
        clearButton.cornerRadius = 6
        clearButton.horizontalPadding = 8
        clearButton.verticalPadding = 3
        clearButton.target = self
        clearButton.action = #selector(handleRemoveClicked)
        clearButton.isHidden = initialNote == nil
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(clearButton)

        cancelButton.controlSize = .small
        cancelButton.font = DesignTokens.fontSmall(11)
        cancelButton.cornerRadius = 6
        cancelButton.horizontalPadding = 8
        cancelButton.verticalPadding = 3
        cancelButton.target = self
        cancelButton.action = #selector(handleCancelClicked)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancelButton)

        saveButton.controlSize = .small
        saveButton.font = DesignTokens.fontSmall(11)
        saveButton.cornerRadius = 6
        saveButton.horizontalPadding = 10
        saveButton.verticalPadding = 3
        saveButton.target = self
        saveButton.action = #selector(handleSaveClicked)
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.toolTip = GotooL10n.text("folderNote.popover.saveTooltip", defaultValue: "Save Folder Note (⌘↩)")
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(saveButton)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            titleLabel.heightAnchor.constraint(equalToConstant: 18),

            folderNameLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            folderNameLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            folderNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),
            folderNameLabel.heightAnchor.constraint(equalToConstant: 18),

            colorStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            colorStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            colorStack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: colorStack.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scrollView.heightAnchor.constraint(equalToConstant: 96),

            clearButton.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 10),
            clearButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            clearButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            saveButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            saveButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            cancelButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -6),
        ])

        refreshColorSelection()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
    }

    private func makeColorButton(color: TabTintColor?, theme: ResolvedTheme) -> GotooHoverButton {
        let btn = GotooHoverButton(title: "", target: self, action: #selector(handleColorClicked(_:)))
        btn.isBordered = false
        btn.imagePosition = .imageOnly
        btn.minimumTargetSize = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
        btn.identifier = NSUserInterfaceItemIdentifier(color?.rawValue ?? "none")

        if let color {
            let label = color.localizedName
            if let img = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: label) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                btn.image = configured
            }
            btn.contentTintColor = color.dotColor(for: theme)
            btn.tagRingColor = color.dotColor(for: theme)
            btn.toolTip = label
            btn.setAccessibilityLabel(label)
        } else {
            let label = GotooL10n.text("tabBar.contextMenu.tabColorNone", defaultValue: "None")
            if let img = NSImage(systemSymbolName: "circle.slash", accessibilityDescription: label) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                btn.image = configured
            }
            btn.contentTintColor = theme.inkTertiary
            btn.tagRingColor = theme.inkSecondary
            btn.toolTip = label
            btn.setAccessibilityLabel(label)
        }
        return btn
    }

    private func refreshColorSelection() {
        for item in colorButtons {
            item.button.tagSelectionState = (item.color == selectedColor) ? .on : .off
        }
    }

    @objc private func handleColorClicked(_ sender: NSButton) {
        let raw = sender.identifier?.rawValue ?? "none"
        selectedColor = raw == "none" ? nil : TabTintColor(rawValue: raw)
        refreshColorSelection()
    }

    @objc private func handleRemoveClicked() {
        onSave?(nil)
        onRequestClose?()
    }

    @objc private func handleCancelClicked() {
        onRequestClose?()
    }

    @objc private func handleSaveClicked() {
        let text = textView.string
        let note = FolderNote(text: text, color: selectedColor)
        onSave?(note.isEmpty ? nil : note)
        onRequestClose?()
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onRequestClose?()
            return true
        }
        return false
    }
}
