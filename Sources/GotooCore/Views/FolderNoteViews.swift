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

    public var displayProgressText: String? {
        note?.progressBadgeText
    }

    public private(set) var lastProgressPillFrameForTesting: NSRect = .zero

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
        if resolved?.hasChecklist != true {
            lastProgressPillFrameForTesting = .zero
        }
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
        let progressReserve: CGFloat
        let trailingPad: CGFloat
        let upperCap: CGFloat
        if let progressText = note.progressBadgeText {
            let pillSize = progressPillSize(for: progressText)
            progressReserve = 5 + pillSize.width
            trailingPad = 5
            upperCap = min(clampedMax, 248)
        } else {
            progressReserve = 0
            trailingPad = 8
            upperCap = min(clampedMax, 210)
        }
        let desired = leadingChrome + measured + progressReserve + trailingPad
        let minWidth = min(upperCap, max(54, leadingChrome + progressReserve + trailingPad + (progressReserve > 0 ? 16 : 0)))
        return min(upperCap, max(minWidth, desired))
    }

    private func chipFont() -> NSFont {
        DesignTokens.fontSmall(typographyTier == .standard ? 11.0 : 10.0)
    }

    private func progressFont() -> NSFont {
        DesignTokens.fontMonoDigits(typographyTier == .standard ? 9.5 : 9.0, weight: .medium)
    }

    private func progressPillSize(for text: String) -> NSSize {
        let measured = ceil((text as NSString).size(withAttributes: [.font: progressFont()]).width)
        let height: CGFloat = typographyTier == .standard ? 14 : 13
        return NSSize(width: measured + 8, height: height)
    }

    public func progressPillFrame(in rect: NSRect) -> NSRect {
        guard let progressText = note?.progressBadgeText, rect.width > 0, rect.height > 0 else { return .zero }
        let pillSize = progressPillSize(for: progressText)
        let trailingPad: CGFloat = 5
        let leadingPad: CGFloat = 7
        let minX = (note?.color != nil ? leadingPad + 6 + 5 : leadingPad + 11 + 4) + 4
        let pillW = min(pillSize.width, max(0, rect.width - trailingPad - minX))
        guard pillW > 0 else { return .zero }
        let pillH = min(pillSize.height, max(10, rect.height - 4))
        let pillX = rect.maxX - trailingPad - pillW
        let pillY = rect.midY - pillH * 0.5
        return NSRect(x: pillX, y: pillY, width: pillW, height: pillH)
    }

    private func updateAccessibilityAndTooltip() {
        guard let note, !note.isEmpty else {
            toolTip = nil
            setAccessibilityLabel(GotooL10n.text("folderNote.chip.a11y", defaultValue: "Folder Note"))
            setAccessibilityHelp(nil)
            return
        }
        let firstLine = note.firstLine
        if note.hasChecklist {
            setAccessibilityLabel(
                String(
                    format: GotooL10n.text(
                        "folderNote.chip.a11yWithChecklist",
                        defaultValue: "Folder Note: %@ (%d of %d done)"
                    ),
                    firstLine,
                    note.completedCount,
                    note.totalCount
                )
            )
        } else {
            setAccessibilityLabel(
                String(
                    format: GotooL10n.text("folderNote.chip.a11yWithText", defaultValue: "Folder Note: %@"),
                    firstLine
                )
            )
        }
        let hint = GotooL10n.text("folderNote.chip.tooltipHint", defaultValue: "Click to view or edit folder note")
        setAccessibilityHelp(hint)
        var sections: [String] = []
        let preview = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preview.isEmpty {
            sections.append(preview)
        }
        if note.hasChecklist {
            let checklistLines = note.nonEmptyChecklist
                .prefix(5)
                .map { ($0.isDone ? "☑ " : "☐ ") + $0.trimmedText }
                .joined(separator: "\n")
            if let badge = note.progressBadgeText {
                sections.append("\(badge)\n\(checklistLines)")
            } else {
                sections.append(checklistLines)
            }
        }
        sections.append(hint)
        toolTip = sections.joined(separator: "\n\n")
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
        guard let note, !note.isEmpty else {
            lastProgressPillFrameForTesting = .zero
            return
        }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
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
        let textStartX: CGFloat
        if note.color != nil {
            textStartX = leadingPad + dotDiameter + 5
        } else {
            textStartX = leadingPad + 11 + 4
        }

        let progressText = note.progressBadgeText
        let progressSize = progressText.map { progressPillSize(for: $0) }
        let trailingPad: CGFloat = progressSize != nil ? 5 : 7
        let progressGap: CGFloat = 5

        let availableTextW: CGFloat
        if let progressSize {
            let pillX = max(textStartX + 4, bounds.width - trailingPad - progressSize.width)
            availableTextW = max(0, pillX - progressGap - textStartX)
        } else {
            availableTextW = max(12, bounds.width - textStartX - trailingPad)
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: chipFont(),
            .foregroundColor: isHovered ? theme.inkPrimary : theme.inkSecondary,
        ]
        let textMidY: CGFloat
        if availableTextW >= 12 && !note.firstLine.isEmpty {
            let textRect = NSRect(
                x: textStartX,
                y: bounds.minY,
                width: availableTextW,
                height: bounds.height
            )
            textMidY = GotooTextMetrics.drawOpticallyCenteredText(
                note.firstLine,
                attributes: attrs,
                in: textRect,
                isFlipped: false,
                backingScale: scale,
                centerByInkContent: true
            )
        } else {
            textMidY = bounds.midY
        }

        if let tint = note.color {
            let dotY = align(textMidY - dotDiameter * 0.5)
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

        if let progressText, let progressSize {
            let pillW = min(progressSize.width, max(0, bounds.width - trailingPad - textStartX - 4))
            let pillH = min(progressSize.height, max(10, bounds.height - 4))
            if pillW > 0 {
                let pillX = align(bounds.width - trailingPad - pillW)
                let pillY = align(textMidY - pillH * 0.5)
                let countRect = NSRect(x: pillX, y: pillY, width: pillW, height: pillH)
                lastProgressPillFrameForTesting = countRect

                let allDone = note.completedCount == note.totalCount && note.totalCount > 0
                let countFill: NSColor
                let countInk: NSColor
                if let tint = note.color {
                    let dot = tint.dotColor(for: theme)
                    countFill = dot.withAlphaComponent(theme.isDark ? 0.24 : 0.15)
                    countInk = dot
                } else if allDone {
                    countFill = theme.success.withAlphaComponent(theme.isDark ? 0.24 : 0.15)
                    countInk = theme.success
                } else {
                    countFill = theme.inkPrimary.withAlphaComponent(theme.isDark ? 0.12 : 0.08)
                    countInk = theme.inkSecondary
                }

                let countPath = NSBezierPath(
                    roundedRect: countRect,
                    xRadius: countRect.height * 0.5,
                    yRadius: countRect.height * 0.5
                )
                countFill.setFill()
                countPath.fill()

                let countAttrs: [NSAttributedString.Key: Any] = [
                    .font: progressFont(),
                    .foregroundColor: countInk,
                ]
                GotooTextMetrics.drawOpticallyCenteredText(
                    progressText,
                    attributes: countAttrs,
                    in: countRect,
                    alignment: .center,
                    isFlipped: false,
                    backingScale: scale,
                    centerByInkContent: true
                )
            } else {
                lastProgressPillFrameForTesting = .zero
            }
        } else {
            lastProgressPillFrameForTesting = .zero
        }

        drawKeyboardFocusRingIfNeeded()
    }
}

@MainActor
private final class FlippedChecklistDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class FolderNoteChecklistRowView: NSView, NSTextFieldDelegate {
    let itemID: UUID
    private let checkBox = GotooCheckBox(title: "", isChecked: false)
    private let textField = NSTextField(frame: .zero)
    private let removeButton = GotooHoverButton(frame: .zero)

    var onToggle: ((Bool) -> Void)?
    var onTextChange: ((String) -> Void)?
    var onRemove: (() -> Void)?
    var onSaveShortcut: (() -> Void)?
    var onCancelShortcut: (() -> Void)?

    init(item: FolderNoteChecklistItem, theme: ResolvedTheme) {
        self.itemID = item.id
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        checkBox.isChecked = item.isDone
        checkBox.setAccessibilityLabel(
            String(
                format: GotooL10n.text("folderNote.popover.itemCheckA11y", defaultValue: "Toggle checklist item %@"),
                item.trimmedText
            )
        )
        checkBox.onToggle = { [weak self] checked in
            self?.applyDoneStyle(checked, theme: AppState.shared.resolvedTheme)
            self?.onToggle?(checked)
        }
        checkBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkBox)

        let cell = VerticallyCenteredTextFieldCell(textCell: item.text)
        cell.isEditable = true
        cell.isSelectable = true
        cell.isScrollable = true
        cell.lineBreakMode = .byTruncatingTail
        textField.cell = cell
        textField.stringValue = item.text
        textField.font = DesignTokens.fontSmall(12)
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.delegate = self
        textField.setAccessibilityLabel(
            GotooL10n.text("folderNote.popover.itemTextA11y", defaultValue: "Checklist item text")
        )
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)

        let removeLabel = GotooL10n.text("folderNote.popover.removeItemA11y", defaultValue: "Remove checklist item")
        removeButton.isBordered = false
        removeButton.imagePosition = .imageOnly
        removeButton.title = ""
        removeButton.minimumTargetSize = NSSize(width: 20, height: 20)
        if let img = GotooSymbolMetrics.configuredImage("xmark", pointSize: 9.5, weight: .medium, accessibilityDescription: removeLabel) {
            img.isTemplate = true
            removeButton.image = img
        }
        removeButton.contentTintColor = theme.inkTertiary
        removeButton.toolTip = removeLabel
        removeButton.setAccessibilityLabel(removeLabel)
        removeButton.target = self
        removeButton.action = #selector(handleRemove)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(removeButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),

            checkBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            checkBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkBox.widthAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),
            checkBox.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),

            textField.leadingAnchor.constraint(equalTo: checkBox.trailingAnchor, constant: 2),
            textField.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -4),
            textField.topAnchor.constraint(equalTo: topAnchor),
            textField.bottomAnchor.constraint(equalTo: bottomAnchor),

            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 20),
            removeButton.heightAnchor.constraint(equalToConstant: 20),
        ])

        applyDoneStyle(item.isDone, theme: theme)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyDoneStyle(_ isDone: Bool, theme: ResolvedTheme) {
        textField.textColor = isDone ? theme.inkTertiary : theme.inkPrimary
    }

    @objc private func handleRemove() {
        onRemove?()
    }

    func controlTextDidChange(_ obj: Notification) {
        onTextChange?(textField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCancelShortcut?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
            NSApp.currentEvent?.modifierFlags.contains(.command) == true
        {
            onSaveShortcut?()
            return true
        }
        return false
    }
}

/// Lightweight AppKit popover controller for viewing and editing a local folder's note, checklist, and color.
@MainActor
public final class FolderNotePopoverController: NSViewController, NSTextViewDelegate, NSTextFieldDelegate {

    public var onSave: ((FolderNote?) -> Void)?
    public var onRequestClose: (() -> Void)?

    private enum Mode: Int {
        case note = 0
        case checklist = 1
    }

    private let folderURL: URL
    private var selectedColor: TabTintColor?
    private let initialNote: FolderNote?
    private var mode: Mode
    private var checklistItems: [FolderNoteChecklistItem]

    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12.5))
    private let folderNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        lineBreakMode: .byTruncatingMiddle
    )
    private let modeSwitch = GotooSegmentedPill(frame: .zero)
    private let colorStack = NSStackView()
    private var colorButtons: [(button: GotooHoverButton, color: TabTintColor?)] = []
    private let scrollView = NSScrollView(frame: .zero)
    private let textView = NSTextView(frame: .zero)
    private let checklistContainer = NSView(frame: .zero)
    private let checklistScrollView = NSScrollView(frame: .zero)
    private let checklistDocumentView = FlippedChecklistDocumentView(frame: .zero)
    private let checklistStack = NSStackView()
    private let emptyChecklistLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private let addDivider = NSView(frame: .zero)
    private let addItemField = NSTextField(frame: .zero)
    private let addItemButton = GotooHoverButton(frame: .zero)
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

    public var activeModeIndexForTesting: Int { mode.rawValue }
    public var checklistItemsForTesting: [FolderNoteChecklistItem] { checklistItems }

    public init(folderURL: URL, note: FolderNote?) {
        self.folderURL = folderURL
        self.initialNote = note
        self.selectedColor = note?.color
        let initialChecklist = note?.nonEmptyChecklist ?? []
        self.checklistItems = initialChecklist
        let hasPlainText = !(note?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        self.mode = (!hasPlainText && !initialChecklist.isEmpty) ? .checklist : .note
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 274))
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

        modeSwitch.configure(titles: [
            GotooL10n.text("folderNote.popover.modeNote", defaultValue: "Note"),
            GotooL10n.text("folderNote.popover.modeChecklist", defaultValue: "Checklist"),
        ])
        modeSwitch.selectedIndex = mode.rawValue
        modeSwitch.onSelect = { [weak self] idx in
            guard let self, let nextMode = Mode(rawValue: idx) else { return }
            self.setMode(nextMode, focusEditor: true)
        }
        modeSwitch.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(modeSwitch)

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

        checklistContainer.translatesAutoresizingMaskIntoConstraints = false
        checklistContainer.wantsLayer = true
        checklistContainer.layer?.backgroundColor = theme.inputBackground.cgColor
        checklistContainer.layer?.cornerRadius = DesignTokens.radiusControl
        checklistContainer.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        checklistContainer.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor
        root.addSubview(checklistContainer)

        checklistScrollView.translatesAutoresizingMaskIntoConstraints = false
        checklistScrollView.hasVerticalScroller = true
        checklistScrollView.hasHorizontalScroller = false
        checklistScrollView.autohidesScrollers = true
        checklistScrollView.drawsBackground = false

        checklistDocumentView.translatesAutoresizingMaskIntoConstraints = false
        checklistStack.orientation = .vertical
        checklistStack.alignment = .leading
        checklistStack.spacing = 2
        checklistStack.translatesAutoresizingMaskIntoConstraints = false
        checklistDocumentView.addSubview(checklistStack)
        checklistScrollView.documentView = checklistDocumentView
        checklistContainer.addSubview(checklistScrollView)

        emptyChecklistLabel.stringValue = GotooL10n.text(
            "folderNote.popover.emptyChecklist",
            defaultValue: "No checklist items yet"
        )
        emptyChecklistLabel.textColor = theme.inkTertiary
        emptyChecklistLabel.translatesAutoresizingMaskIntoConstraints = false
        checklistContainer.addSubview(emptyChecklistLabel)

        addDivider.wantsLayer = true
        addDivider.layer?.backgroundColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder).cgColor
        addDivider.translatesAutoresizingMaskIntoConstraints = false
        checklistContainer.addSubview(addDivider)

        let addPlaceholder = GotooL10n.text("folderNote.popover.addItemPlaceholder", defaultValue: "Add checklist item…")
        let addCell = VerticallyCenteredTextFieldCell(textCell: "")
        addCell.isEditable = true
        addCell.isSelectable = true
        addCell.isScrollable = true
        addCell.placeholderString = addPlaceholder
        addItemField.cell = addCell
        addItemField.placeholderString = addPlaceholder
        addItemField.font = DesignTokens.fontSmall(12)
        addItemField.textColor = theme.inkPrimary
        addItemField.isBordered = false
        addItemField.drawsBackground = false
        addItemField.focusRingType = .none
        addItemField.delegate = self
        addItemField.setAccessibilityLabel(
            GotooL10n.text("folderNote.popover.addItemA11y", defaultValue: "Add checklist item")
        )
        addItemField.translatesAutoresizingMaskIntoConstraints = false
        checklistContainer.addSubview(addItemField)

        let addA11y = GotooL10n.text("folderNote.popover.addItemA11y", defaultValue: "Add checklist item")
        addItemButton.isBordered = false
        addItemButton.imagePosition = .imageOnly
        addItemButton.title = ""
        addItemButton.minimumTargetSize = NSSize(width: 22, height: 22)
        if let plusImg = GotooSymbolMetrics.configuredImage("plus", pointSize: 10.5, weight: .semibold, accessibilityDescription: addA11y) {
            plusImg.isTemplate = true
            addItemButton.image = plusImg
        }
        addItemButton.contentTintColor = theme.accent
        addItemButton.toolTip = addA11y
        addItemButton.setAccessibilityLabel(addA11y)
        addItemButton.target = self
        addItemButton.action = #selector(handleAddItemClicked)
        addItemButton.translatesAutoresizingMaskIntoConstraints = false
        checklistContainer.addSubview(addItemButton)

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

        let dividerHeight = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            titleLabel.heightAnchor.constraint(equalToConstant: 18),

            folderNameLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            folderNameLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            folderNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),
            folderNameLabel.heightAnchor.constraint(equalToConstant: 18),

            modeSwitch.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            modeSwitch.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            modeSwitch.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),

            colorStack.topAnchor.constraint(equalTo: modeSwitch.bottomAnchor, constant: 8),
            colorStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            colorStack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: colorStack.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scrollView.heightAnchor.constraint(equalToConstant: 112),

            checklistContainer.topAnchor.constraint(equalTo: scrollView.topAnchor),
            checklistContainer.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            checklistContainer.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            checklistContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            checklistScrollView.topAnchor.constraint(equalTo: checklistContainer.topAnchor, constant: 2),
            checklistScrollView.leadingAnchor.constraint(equalTo: checklistContainer.leadingAnchor),
            checklistScrollView.trailingAnchor.constraint(equalTo: checklistContainer.trailingAnchor),
            checklistScrollView.bottomAnchor.constraint(equalTo: addDivider.topAnchor),

            checklistDocumentView.topAnchor.constraint(equalTo: checklistScrollView.contentView.topAnchor),
            checklistDocumentView.leadingAnchor.constraint(equalTo: checklistScrollView.contentView.leadingAnchor),
            checklistDocumentView.trailingAnchor.constraint(equalTo: checklistScrollView.contentView.trailingAnchor),

            checklistStack.topAnchor.constraint(equalTo: checklistDocumentView.topAnchor, constant: 2),
            checklistStack.leadingAnchor.constraint(equalTo: checklistDocumentView.leadingAnchor),
            checklistStack.trailingAnchor.constraint(equalTo: checklistDocumentView.trailingAnchor),
            checklistStack.bottomAnchor.constraint(equalTo: checklistDocumentView.bottomAnchor, constant: -2),

            emptyChecklistLabel.centerYAnchor.constraint(equalTo: checklistScrollView.centerYAnchor),
            emptyChecklistLabel.leadingAnchor.constraint(equalTo: checklistContainer.leadingAnchor, constant: 10),
            emptyChecklistLabel.trailingAnchor.constraint(equalTo: checklistContainer.trailingAnchor, constant: -10),
            emptyChecklistLabel.heightAnchor.constraint(equalToConstant: 18),

            addDivider.leadingAnchor.constraint(equalTo: checklistContainer.leadingAnchor),
            addDivider.trailingAnchor.constraint(equalTo: checklistContainer.trailingAnchor),
            addDivider.bottomAnchor.constraint(equalTo: checklistContainer.bottomAnchor, constant: -28),
            addDivider.heightAnchor.constraint(equalToConstant: dividerHeight),

            addItemField.topAnchor.constraint(equalTo: addDivider.bottomAnchor),
            addItemField.leadingAnchor.constraint(equalTo: checklistContainer.leadingAnchor, constant: 8),
            addItemField.trailingAnchor.constraint(equalTo: addItemButton.leadingAnchor, constant: -4),
            addItemField.bottomAnchor.constraint(equalTo: checklistContainer.bottomAnchor),

            addItemButton.trailingAnchor.constraint(equalTo: checklistContainer.trailingAnchor, constant: -4),
            addItemButton.centerYAnchor.constraint(equalTo: addItemField.centerYAnchor),
            addItemButton.widthAnchor.constraint(equalToConstant: 22),
            addItemButton.heightAnchor.constraint(equalToConstant: 22),

            clearButton.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 10),
            clearButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            clearButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            saveButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            saveButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            cancelButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -6),
        ])

        refreshColorSelection()
        rebuildChecklistRows()
        setMode(mode, focusEditor: false)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        focusActiveEditor()
    }

    public func selectModeForTesting(_ index: Int) {
        guard let nextMode = Mode(rawValue: index) else { return }
        _ = view
        modeSwitch.selectedIndex = nextMode.rawValue
        setMode(nextMode, focusEditor: false)
    }

    public func addChecklistItemForTesting(_ text: String) {
        _ = view
        addItemField.stringValue = text
        commitAddItemField()
    }

    public func toggleChecklistItemForTesting(at index: Int) {
        guard checklistItems.indices.contains(index) else { return }
        _ = view
        checklistItems[index].isDone.toggle()
        rebuildChecklistRows()
    }

    public func removeChecklistItemForTesting(at index: Int) {
        guard checklistItems.indices.contains(index) else { return }
        _ = view
        checklistItems.remove(at: index)
        rebuildChecklistRows()
    }

    public func commitSaveForTesting() {
        _ = view
        handleSaveClicked()
    }

    private func setMode(_ nextMode: Mode, focusEditor: Bool) {
        mode = nextMode
        scrollView.isHidden = (mode != .note)
        checklistContainer.isHidden = (mode != .checklist)
        if focusEditor {
            focusActiveEditor()
        }
    }

    private func focusActiveEditor() {
        switch mode {
        case .note:
            view.window?.makeFirstResponder(textView)
        case .checklist:
            view.window?.makeFirstResponder(addItemField)
        }
    }

    private func rebuildChecklistRows() {
        let theme = AppState.shared.resolvedTheme
        for subview in checklistStack.arrangedSubviews {
            checklistStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        emptyChecklistLabel.isHidden = !checklistItems.isEmpty
        for item in checklistItems {
            let row = FolderNoteChecklistRowView(item: item, theme: theme)
            let itemID = item.id
            row.onToggle = { [weak self] isDone in
                guard let self, let idx = self.checklistItems.firstIndex(where: { $0.id == itemID }) else { return }
                self.checklistItems[idx].isDone = isDone
            }
            row.onTextChange = { [weak self] updatedText in
                guard let self, let idx = self.checklistItems.firstIndex(where: { $0.id == itemID }) else { return }
                self.checklistItems[idx].text = updatedText
            }
            row.onRemove = { [weak self] in
                guard let self, let idx = self.checklistItems.firstIndex(where: { $0.id == itemID }) else { return }
                self.checklistItems.remove(at: idx)
                self.rebuildChecklistRows()
            }
            row.onSaveShortcut = { [weak self] in
                self?.handleSaveClicked()
            }
            row.onCancelShortcut = { [weak self] in
                self?.onRequestClose?()
            }
            checklistStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
        }
    }

    @objc private func handleAddItemClicked() {
        commitAddItemField()
    }

    private func commitAddItemField() {
        let trimmed = addItemField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        checklistItems.append(FolderNoteChecklistItem(text: trimmed, isDone: false))
        addItemField.stringValue = ""
        rebuildChecklistRows()
        checklistDocumentView.layoutSubtreeIfNeeded()
        if let lastRow = checklistStack.arrangedSubviews.last {
            checklistDocumentView.scrollToVisible(lastRow.frame)
        }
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
        let pendingItem = addItemField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingItem.isEmpty {
            checklistItems.append(FolderNoteChecklistItem(text: pendingItem, isDone: false))
            addItemField.stringValue = ""
        }
        let cleanedChecklist = checklistItems.filter { !$0.isEmpty }
        let note = FolderNote(text: textView.string, color: selectedColor, checklist: cleanedChecklist)
        onSave?(note.isEmpty ? nil : note)
        onRequestClose?()
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onRequestClose?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
            NSApp.currentEvent?.modifierFlags.contains(.command) == true
        {
            handleSaveClicked()
            return true
        }
        return false
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onRequestClose?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                handleSaveClicked()
            } else {
                commitAddItemField()
            }
            return true
        }
        return false
    }
}
