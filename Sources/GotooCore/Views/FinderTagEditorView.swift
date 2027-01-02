import AppKit
import Foundation

/// 支持自动补全与去重的原生 Finder 标签 `NSTokenField`。
@MainActor
public final class FinderTagTokenField: NSTokenField, NSTokenFieldDelegate {
    public var onCommitTags: (([String]) -> Void)?
    public var suggestionsProvider: (() -> [String])?

    private var lastCommittedTags: [String] = []
    private var isUpdatingProgrammatically = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        delegate = self
        tokenStyle = .rounded
        tokenizingCharacterSet = CharacterSet(charactersIn: ",，\n")
        font = DesignTokens.fontSmall(11.5)
        placeholderString = GotooL10n.text("tagEditor.tokenField.placeholder", defaultValue: "Type or pick a tag, press Return to add…")
        isBezeled = true
        bezelStyle = .roundedBezel
        focusRingType = .default
        target = self
        action = #selector(handleActionCommit)
        setAccessibilityLabel(GotooL10n.text("tagEditor.tokenField.a11y", defaultValue: "Custom Tag Input"))
        applyTheme()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        textColor = theme.inkPrimary
        backgroundColor = theme.surfaceBackground
    }

    public func setTags(_ tags: [String]) {
        isUpdatingProgrammatically = true
        defer { isUpdatingProgrammatically = false }
        let normalized = Self.deduplicatedTags(tags)
        lastCommittedTags = normalized
        objectValue = normalized
    }

    public var currentTags: [String] {
        let rawTokens: [String]
        if let list = objectValue as? [String] {
            rawTokens = list
        } else if let str = objectValue as? String {
            rawTokens = str.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
        } else {
            rawTokens = stringValue.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
        }
        return Self.deduplicatedTags(rawTokens)
    }

    public func commitPendingTagsIfChanged() {
        guard !isUpdatingProgrammatically else { return }
        let next = currentTags
        guard next != lastCommittedTags else { return }
        lastCommittedTags = next
        objectValue = next
        onCommitTags?(next)
    }

    @objc private func handleActionCommit() {
        commitPendingTagsIfChanged()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        commitPendingTagsIfChanged()
    }

    public func tokenField(
        _ tokenField: NSTokenField,
        completionsForSubstring substring: String,
        indexOfToken tokenIndex: Int,
        indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?
    ) -> [Any]? {
        let needle = substring.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let candidates = suggestionsProvider?() ?? AppState.shared.tagCatalog.map(\.name)
        let existing = Set(currentTags.map { $0.lowercased() })
        var prefixMatches: [String] = []
        var containsMatches: [String] = []
        for candidate in candidates {
            let lower = candidate.lowercased()
            guard !existing.contains(lower) else { continue }
            if lower.hasPrefix(needle.lowercased()) {
                prefixMatches.append(candidate)
            } else if candidate.localizedCaseInsensitiveContains(needle) {
                containsMatches.append(candidate)
            }
        }
        let combined = prefixMatches + containsMatches
        selectedIndex?.pointee = combined.isEmpty ? -1 : 0
        return combined
    }

    public func tokenField(_ tokenField: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
        let existing = currentTags
        var accepted: [String] = []
        for raw in tokens {
            guard let text = raw as? String, let normalized = FileService.normalizedTagName(text) else { continue }
            let alreadyInExisting = existing.contains { FileService.tagsMatch($0, normalized) }
            let alreadyInAccepted = accepted.contains { FileService.tagsMatch($0, normalized) }
            if !alreadyInExisting && !alreadyInAccepted {
                accepted.append(normalized)
            }
        }
        return accepted
    }

    public func tokenField(_ tokenField: NSTokenField, hasMenuForRepresentedObject representedObject: Any) -> Bool {
        false
    }

    public static func deduplicatedTags(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        for raw in rawTags {
            guard let normalized = FileService.normalizedTagName(raw) else { continue }
            if !result.contains(where: { FileService.tagsMatch($0, normalized) }) {
                result.append(normalized)
            }
        }
        return result
    }
}

/// 右键菜单「标签…」弹出的紧凑标签编辑器 Popover 控制器。
@MainActor
public final class FinderTagPopoverController: NSViewController {
    private var entries: [FileEntry]
    private var previousCommonTags: [String] = []
    private let titleLabel = NSTextField(
        labelWithString: GotooL10n.text("finderTag.popover.title", defaultValue: "Edit Tags")
    )
    private let dotStack = NSStackView()
    private var dotButtons: [(button: GotooHoverButton, name: String, color: NSColor)] = []
    private let tokenField = FinderTagTokenField(frame: .zero)
    private let clearButton = GotooPillButton(
        title: GotooL10n.text("finderTag.popover.clear", defaultValue: "Clear Tags"),
        style: .neutral
    )
    private let doneButton = GotooPillButton(
        title: GotooL10n.text("common.done", defaultValue: "Done"),
        style: .accent
    )

    public var onToggleTag: ((String) -> [FileEntry])?
    public var onCommitTags: (([String], [String]) -> [FileEntry])?
    public var onClearTags: (() -> [FileEntry])?
    public var onRequestClose: (() -> Void)?

    public init(entries: [FileEntry]) {
        self.entries = entries
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 296, height: 138))
        root.wantsLayer = true
        self.view = root

        let theme = AppState.shared.resolvedTheme
        let localCount = FileService.localFileURLs(from: entries).count
        titleLabel.stringValue =
            localCount > 1
            ? String(
                format: GotooL10n.text("tagEditor.titleCountFormat", defaultValue: "Edit Tags (%lld items)"),
                Int64(localCount)
            )
            : GotooL10n.text("tagEditor.title", defaultValue: "Edit Tags")
        titleLabel.font = DesignTokens.fontMedium(12.5)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)

        dotStack.orientation = .horizontal
        dotStack.spacing = 4
        dotStack.alignment = .centerY
        dotStack.translatesAutoresizingMaskIntoConstraints = false
        for pair in FileService.standardTagPalette {
            let dot = GotooHoverButton(title: "", target: self, action: #selector(handleDotClicked(_:)))
            dot.isBordered = false
            dot.imagePosition = .imageOnly
            dot.minimumTargetSize = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
            dot.identifier = NSUserInterfaceItemIdentifier(pair.name)
            let symbolName = FileService.finderTagSymbolName(for: pair.name)
            let a11yLabel = FileService.finderTagAccessibilityLabel(for: pair.name)
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: a11yLabel) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                dot.image = configured
            }
            dot.contentTintColor = pair.color
            dot.tagRingColor = pair.color
            dot.toolTip = pair.name
            dot.setAccessibilityLabel(a11yLabel)
            dotButtons.append((dot, pair.name, pair.color))
            dotStack.addArrangedSubview(dot)
        }
        root.addSubview(dotStack)

        tokenField.translatesAutoresizingMaskIntoConstraints = false
        tokenField.onCommitTags = { [weak self] newTags in
            guard let self else { return }
            let previous = self.previousCommonTags
            if let updated = self.onCommitTags?(previous, newTags) {
                self.updateEntries(updated)
            }
        }
        root.addSubview(tokenField)

        clearButton.controlSize = .small
        clearButton.font = DesignTokens.fontSmall(11)
        clearButton.cornerRadius = 6
        clearButton.horizontalPadding = 8
        clearButton.verticalPadding = 3
        clearButton.target = self
        clearButton.action = #selector(handleClearClicked)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(clearButton)

        doneButton.controlSize = .small
        doneButton.font = DesignTokens.fontSmall(11)
        doneButton.cornerRadius = 6
        doneButton.horizontalPadding = 10
        doneButton.verticalPadding = 3
        doneButton.target = self
        doneButton.action = #selector(handleDoneClicked)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(doneButton)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),

            dotStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            dotStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            dotStack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),

            tokenField.topAnchor.constraint(equalTo: dotStack.bottomAnchor, constant: 8),
            tokenField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            tokenField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            tokenField.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),

            clearButton.topAnchor.constraint(equalTo: tokenField.bottomAnchor, constant: 10),
            clearButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            clearButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            doneButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
        ])

        refreshUI()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(tokenField)
    }

    public func updateEntries(_ updated: [FileEntry]) {
        self.entries = updated
        refreshUI()
    }

    private func refreshUI() {
        let localEntries = entries.filter { !$0.isRemote && $0.url.isFileURL }
        let hasLocal = !localEntries.isEmpty
        for pair in dotButtons {
            let state = FileService.tagState(for: pair.name, in: localEntries)
            pair.button.isEnabled = hasLocal
            pair.button.tagSelectionState = state
            pair.button.tagRingColor = pair.color
            pair.button.setAccessibilityValue(accessibilityStateText(for: state))
        }
        let common = FileService.commonTagNames(in: localEntries)
        previousCommonTags = common
        tokenField.isEnabled = hasLocal
        tokenField.setTags(common)
        clearButton.isEnabled = hasLocal && localEntries.contains { !$0.tagNames.isEmpty }
    }

    private func accessibilityStateText(for state: FileService.FinderTagSelectionState) -> String {
        switch state {
        case .on: return GotooL10n.text("tag.state.selected", defaultValue: "Selected")
        case .mixed: return GotooL10n.text("tag.state.mixed", defaultValue: "Partially selected")
        case .off: return GotooL10n.text("tag.state.unselected", defaultValue: "Not selected")
        }
    }

    @objc private func handleDotClicked(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        if let updated = onToggleTag?(name) {
            updateEntries(updated)
        }
    }

    @objc private func handleClearClicked() {
        if let updated = onClearTags?() {
            updateEntries(updated)
        }
    }

    @objc private func handleDoneClicked() {
        tokenField.commitPendingTagsIfChanged()
        onRequestClose?()
    }
}
