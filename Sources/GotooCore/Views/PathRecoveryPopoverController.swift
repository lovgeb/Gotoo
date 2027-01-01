import AppKit

/// Transient popover displaying inline recovery options when a submitted local path does not exist:
/// names the first missing segment and its existing parent folder, optionally suggests a fuzzy sibling
/// match, and offers one-click folder creation when writable.
@MainActor
public final class PathRecoveryPopoverController: NSViewController {

    public let diagnosis: PathCompletionEngine.MissingSegmentDiagnosis
    public let displayPath: String
    public let homeDirectory: URL
    public var onSelectSuggestion: ((URL) -> Void)?
    public var onCreateFolder: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?

    private let headerIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 13,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text(
            "pathRecovery.popover.iconA11y",
            defaultValue: "Missing folder"
        )
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(12.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        lineBreakMode: .byTruncatingMiddle
    )
    private let divider = NSView(frame: .zero)
    private let suggestionButton: GotooPillButton?
    private let createFolderButton: GotooPillButton?
    private let unavailableLabel: NSTextField?

    public var titleTextForTesting: String { titleLabel.stringValue }
    public var subtitleTextForTesting: String { subtitleLabel.stringValue }
    public var hasSuggestionButtonForTesting: Bool { suggestionButton != nil }
    public var hasCreateFolderButtonForTesting: Bool { createFolderButton != nil }
    public var suggestionButtonTitleForTesting: String? { suggestionButton?.title }

    public static func suggestedDisplayLabel(for diagnosis: PathCompletionEngine.MissingSegmentDiagnosis) -> String? {
        guard let suggestedURL = diagnosis.suggestedMatchURL else { return nil }
        let parentPath = diagnosis.existingParentURL.standardizedFileURL.path
        let suggestedPath = suggestedURL.standardizedFileURL.path
        if parentPath == "/", suggestedPath.hasPrefix("/") {
            let trimmed = String(suggestedPath.dropFirst())
            return trimmed.isEmpty ? suggestedURL.lastPathComponent : trimmed
        }
        let prefix = parentPath + "/"
        if suggestedPath.hasPrefix(prefix) {
            let relative = String(suggestedPath.dropFirst(prefix.count))
            return relative.isEmpty ? suggestedURL.lastPathComponent : relative
        }
        return suggestedURL.lastPathComponent
    }

    public init(
        diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        displayPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.diagnosis = diagnosis
        self.displayPath = displayPath
        self.homeDirectory = homeDirectory

        if let suggestedURL = diagnosis.suggestedMatchURL,
            let suggestedName = Self.suggestedDisplayLabel(for: diagnosis)
        {
            let formattedSuggested = PathCompletionEngine.formatPath(
                suggestedURL,
                homeDirectory: homeDirectory,
                preferTilde: true,
                appendTrailingSlash: false
            )
            let button = GotooPillButton(
                title: String(
                    format: GotooL10n.text(
                        "pathRecovery.action.didYouMeanFormat",
                        defaultValue: "Did you mean %@?"
                    ),
                    suggestedName
                ),
                symbol: "arrow.turn.down.right",
                style: .accent,
                tooltip: String(
                    format: GotooL10n.text(
                        "pathRecovery.action.didYouMean.tooltip",
                        defaultValue: "Jump to %@"
                    ),
                    formattedSuggested
                )
            )
            self.suggestionButton = button
        } else {
            self.suggestionButton = nil
        }

        if diagnosis.canCreateFolder {
            let formattedTarget = PathCompletionEngine.formatPath(
                diagnosis.requestedURL,
                homeDirectory: homeDirectory,
                preferTilde: true,
                appendTrailingSlash: false
            )
            let button = GotooPillButton(
                title: GotooL10n.text(
                    "pathRecovery.action.createFolder",
                    defaultValue: "Create This Folder"
                ),
                symbol: "folder.badge.plus",
                style: .neutral,
                tooltip: String(
                    format: GotooL10n.text(
                        "pathRecovery.action.createFolder.tooltip",
                        defaultValue: "Create and open %@"
                    ),
                    formattedTarget
                )
            )
            self.createFolderButton = button
        } else {
            self.createFolderButton = nil
        }

        if self.suggestionButton == nil && self.createFolderButton == nil {
            self.unavailableLabel = NSTextField.gotooOpticallyCenteredLabel(
                GotooL10n.text(
                    "pathRecovery.popover.cannotCreate",
                    defaultValue: "Cannot create folder in this location"
                ),
                font: DesignTokens.fontSmall(11),
                lineBreakMode: .byTruncatingTail
            )
        } else {
            self.unavailableLabel = nil
        }

        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let popoverWidth: CGFloat = 328
        let popoverHeight = computePreferredHeight()
        let root = FlippedPathRecoveryView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: popoverHeight))
        root.wantsLayer = true
        self.view = root

        let theme = AppState.shared.resolvedTheme
        root.layer?.backgroundColor = theme.surfaceRaised.cgColor

        headerIconView.tintColor = theme.warning

        titleLabel.stringValue = String(
            format: GotooL10n.text(
                "pathRecovery.popover.missingSegmentFormat",
                defaultValue: "“%@” not found"
            ),
            diagnosis.missingSegment
        )
        titleLabel.textColor = theme.inkPrimary
        titleLabel.toolTip = displayPath

        let formattedParent = PathCompletionEngine.formatPath(
            diagnosis.existingParentURL,
            homeDirectory: homeDirectory,
            preferTilde: true,
            appendTrailingSlash: false
        )
        subtitleLabel.stringValue = String(
            format: GotooL10n.text(
                "pathRecovery.popover.inParentFormat",
                defaultValue: "in %@"
            ),
            formattedParent
        )
        subtitleLabel.textColor = theme.inkSecondary
        subtitleLabel.toolTip = diagnosis.existingParentURL.path

        let dividerColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        divider.wantsLayer = true
        divider.layer?.backgroundColor = dividerColor.cgColor

        var subviews: [NSView] = [headerIconView, titleLabel, subtitleLabel, divider]

        if let suggestionButton {
            suggestionButton.font = DesignTokens.fontSmall(11.5)
            suggestionButton.horizontalPadding = 10
            suggestionButton.verticalPadding = 3
            suggestionButton.symbolPointSize = 11
            suggestionButton.target = self
            suggestionButton.action = #selector(handleSuggestionClicked)
            subviews.append(suggestionButton)
        }

        if let createFolderButton {
            createFolderButton.font = DesignTokens.fontSmall(11.5)
            createFolderButton.horizontalPadding = 10
            createFolderButton.verticalPadding = 3
            createFolderButton.symbolPointSize = 11
            createFolderButton.target = self
            createFolderButton.action = #selector(handleCreateFolderClicked)
            subviews.append(createFolderButton)
        }

        if let unavailableLabel {
            unavailableLabel.textColor = theme.inkSecondary
            subviews.append(unavailableLabel)
        }

        for subview in subviews {
            root.addSubview(subview)
        }

        layoutContent(width: popoverWidth)
        preferredContentSize = NSSize(width: popoverWidth, height: popoverHeight)
    }

    @objc private func handleSuggestionClicked() {
        triggerSuggestion()
    }

    @objc private func handleCreateFolderClicked() {
        triggerCreateFolder()
    }

    public func triggerSuggestion() {
        guard let suggestedURL = diagnosis.suggestedMatchURL else { return }
        let handler = onSelectSuggestion
        onRequestClose?()
        handler?(suggestedURL)
    }

    public func triggerCreateFolder() {
        guard diagnosis.canCreateFolder else { return }
        let targetURL = diagnosis.requestedURL
        let handler = onCreateFolder
        onRequestClose?()
        handler?(targetURL)
    }

    public func triggerSuggestionForTesting() {
        triggerSuggestion()
    }

    public func triggerCreateFolderForTesting() {
        triggerCreateFolder()
    }

    private func computePreferredHeight() -> CGFloat {
        let headerH: CGFloat = 54
        let actionCount = (suggestionButton != nil ? 1 : 0) + (createFolderButton != nil ? 1 : 0)
        if actionCount == 0 {
            return headerH + 36
        }
        let buttonsH = CGFloat(actionCount) * 28 + CGFloat(max(0, actionCount - 1)) * 6 + 20
        return headerH + buttonsH
    }

    private func layoutContent(width: CGFloat) {
        let pad: CGFloat = 12
        let dividerH: CGFloat =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline

        headerIconView.frame = NSRect(x: pad, y: 10, width: 16, height: 20)
        titleLabel.frame = NSRect(x: pad + 20, y: 10, width: width - pad * 2 - 20, height: 20)
        subtitleLabel.frame = NSRect(x: pad, y: 31, width: width - pad * 2, height: 18)

        let headerBottom: CGFloat = 54
        divider.frame = NSRect(x: 0, y: headerBottom, width: width, height: dividerH)

        var y = headerBottom + dividerH + 10
        let contentW = width - pad * 2

        if let suggestionButton {
            suggestionButton.frame = NSRect(x: pad, y: y, width: contentW, height: 28)
            y += 34
        }

        if let createFolderButton {
            createFolderButton.frame = NSRect(x: pad, y: y, width: contentW, height: 28)
            y += 34
        }

        if let unavailableLabel {
            unavailableLabel.frame = NSRect(x: pad, y: headerBottom + dividerH + 8, width: contentW, height: 20)
        }
    }
}

/// Manages presentation and dismissal of the inline path recovery `NSPopover`.
@MainActor
public final class PathRecoveryPopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: PathRecoveryPopoverController?
    private var onDidClose: (() -> Void)?

    public var isShown: Bool {
        activePopover?.isShown == true || activeController != nil
    }

    public func present(
        diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        displayPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge,
        onSelectSuggestion: @escaping (URL) -> Void,
        onCreateFolder: @escaping (URL) -> Void,
        onDidClose: (() -> Void)? = nil
    ) {
        close()
        let controller = PathRecoveryPopoverController(
            diagnosis: diagnosis,
            displayPath: displayPath,
            homeDirectory: homeDirectory
        )
        controller.onSelectSuggestion = onSelectSuggestion
        controller.onCreateFolder = onCreateFolder
        controller.onRequestClose = { [weak self] in
            self?.close()
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = controller

        self.onDidClose = onDidClose
        activePopover = popover
        activeController = controller

        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        } else {
            _ = controller.view
        }
    }

    public func close() {
        let existing = activePopover
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        onDidClose = nil
        existing?.performClose(nil)
        closeHandler?()
    }

    public func popoverDidClose(_ notification: Notification) {
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        onDidClose = nil
        closeHandler?()
    }
}

@MainActor
private final class FlippedPathRecoveryView: NSView {
    override var isFlipped: Bool { true }
}
