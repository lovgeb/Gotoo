import AppKit

/// Transient popover displaying inline recovery options when a submitted local path does not exist:
/// names the first missing segment and its existing parent folder, optionally suggests a fuzzy sibling
/// match, and offers one-click folder creation when writable.
@MainActor
public final class PathRecoveryPopoverController: NSViewController, GotooThemeable, TextScaleResponsive {

    public let diagnosis: PathCompletionEngine.MissingSegmentDiagnosis
    public let displayPath: String
    public let homeDirectory: URL
    public var onSelectSuggestion: ((URL) -> Void)?
    public var onCreateFolder: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?
    internal var onPreferredSizeChanged: ((NSSize) -> Void)?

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
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var suggestionButtonForTesting: GotooPillButton? { suggestionButton }
    internal var createFolderButtonForTesting: GotooPillButton? { createFolderButton }
    internal var unavailableLabelForTesting: NSTextField? { unavailableLabel }

    public var preferredInitialFirstResponderView: NSView? {
        suggestionButton ?? createFolderButton
    }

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
        let root = FlippedPathRecoveryView(frame: .zero)
        root.wantsLayer = true
        self.view = root

        titleLabel.stringValue = String(
            format: GotooL10n.text(
                "pathRecovery.popover.missingSegmentFormat",
                defaultValue: "“%@” not found"
            ),
            diagnosis.missingSegment
        )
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
        subtitleLabel.toolTip = diagnosis.existingParentURL.path

        divider.wantsLayer = true

        var subviews: [NSView] = [headerIconView, titleLabel, subtitleLabel, divider]

        if let suggestionButton {
            suggestionButton.target = self
            suggestionButton.action = #selector(handleSuggestionClicked)
            subviews.append(suggestionButton)
        }

        if let createFolderButton {
            createFolderButton.target = self
            createFolderButton.action = #selector(handleCreateFolderClicked)
            subviews.append(createFolderButton)
        }

        if let unavailableLabel {
            subviews.append(unavailableLabel)
        }

        for subview in subviews {
            root.addSubview(subview)
        }

        registerForThemeUpdates()
        applyTheme()
        applyTextScale()
        rebuildKeyViewLoop(assignInitialFocus: false)
    }

    @discardableResult
    public func rebuildKeyViewLoop(assignInitialFocus: Bool = false) -> [NSView] {
        let orderedRoots: [NSView] = [suggestionButton, createFolderButton].compactMap { $0 }
        let focusable = GotooKeyViewLoop.rebuild(
            in: view.window,
            orderedRoots: orderedRoots,
            preferredInitialFirstResponder: preferredInitialFirstResponderView
        )
        if assignInitialFocus,
            let popoverWindow = view.window,
            let initial = preferredInitialFirstResponderView,
            focusable.contains(where: { $0 === initial })
        {
            _ = popoverWindow.makeFirstResponder(initial)
        }
        return focusable
    }

    public func applyTheme() {
        guard isViewLoaded else { return }
        let theme = AppState.shared.resolvedTheme
        view.appearance = theme.appearance
        view.layer?.backgroundColor = theme.surfaceRaised.cgColor
        headerIconView.tintColor = theme.warning
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary

        let dividerColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        divider.layer?.backgroundColor = dividerColor.cgColor

        suggestionButton?.applyTheme()
        createFolderButton?.applyTheme()
        unavailableLabel?.textColor = theme.inkSecondary
        layoutContent()
    }

    public func applyTextScale() {
        guard isViewLoaded else { return }
        headerIconView.pointSize = DesignTokens.scaledDimension(13)
        titleLabel.font = DesignTokens.fontTitle(12.5)
        subtitleLabel.font = DesignTokens.fontSmall(11)

        let buttonFont = DesignTokens.fontSmall(11.5)
        let buttonHPad = DesignTokens.scaledDimension(10)
        let buttonVPad = DesignTokens.scaledDimension(3)
        let buttonSymbolSize = DesignTokens.scaledDimension(11)

        if let suggestionButton {
            suggestionButton.font = buttonFont
            suggestionButton.horizontalPadding = buttonHPad
            suggestionButton.verticalPadding = buttonVPad
            suggestionButton.symbolPointSize = buttonSymbolSize
            suggestionButton.invalidateIntrinsicContentSize()
        }

        if let createFolderButton {
            createFolderButton.font = buttonFont
            createFolderButton.horizontalPadding = buttonHPad
            createFolderButton.verticalPadding = buttonVPad
            createFolderButton.symbolPointSize = buttonSymbolSize
            createFolderButton.invalidateIntrinsicContentSize()
        }

        if let unavailableLabel {
            unavailableLabel.font = DesignTokens.fontSmall(11)
        }

        layoutContent()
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

    private func layoutContent() {
        let width = max(328, ceil(DesignTokens.scaledDimension(328)))
        let pad = DesignTokens.scaledDimension(12)
        let topPad = DesignTokens.scaledDimension(10)
        let iconSize = DesignTokens.scaledDimension(16)
        let iconGap = DesignTokens.scaledDimension(4)
        let contentW = max(1, width - pad * 2)
        let titleW = max(1, contentW - iconSize - iconGap)

        let titleFit = titleLabel.sizeThatFits(NSSize(width: titleW, height: .greatestFiniteMagnitude))
        let titleH = max(DesignTokens.scaledDimension(20), ceil(titleFit.height) + 2)
        headerIconView.frame = NSRect(x: pad, y: topPad, width: iconSize, height: titleH)
        titleLabel.frame = NSRect(x: pad + iconSize + iconGap, y: topPad, width: titleW, height: titleH)

        let subtitleGap = DesignTokens.scaledDimension(1)
        let subtitleY = topPad + titleH + subtitleGap
        let subtitleFit = subtitleLabel.sizeThatFits(NSSize(width: contentW, height: .greatestFiniteMagnitude))
        let subtitleH = max(DesignTokens.scaledDimension(18), ceil(subtitleFit.height) + 2)
        subtitleLabel.frame = NSRect(x: pad, y: subtitleY, width: contentW, height: subtitleH)

        let headerBottomPad = DesignTokens.scaledDimension(5)
        let headerBottom = max(DesignTokens.scaledDimension(54), subtitleY + subtitleH + headerBottomPad)
        let dividerH: CGFloat =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline
        divider.frame = NSRect(x: 0, y: headerBottom, width: width, height: dividerH)

        let sectionPad = DesignTokens.scaledDimension(10)
        let buttonGap = DesignTokens.scaledDimension(6)
        let minButtonH = DesignTokens.scaledDimension(28)
        var y = headerBottom + dividerH + sectionPad
        var hasButtons = false

        if let suggestionButton {
            let fitH = ceil(suggestionButton.sizeThatFits(NSSize(width: contentW, height: .greatestFiniteMagnitude)).height)
            let intrinsicH = ceil(suggestionButton.intrinsicContentSize.height)
            let buttonH = max(minButtonH, max(fitH, intrinsicH))
            suggestionButton.frame = NSRect(x: pad, y: y, width: contentW, height: buttonH)
            y += buttonH
            hasButtons = true
        }

        if let createFolderButton {
            if hasButtons {
                y += buttonGap
            }
            let fitH = ceil(createFolderButton.sizeThatFits(NSSize(width: contentW, height: .greatestFiniteMagnitude)).height)
            let intrinsicH = ceil(createFolderButton.intrinsicContentSize.height)
            let buttonH = max(minButtonH, max(fitH, intrinsicH))
            createFolderButton.frame = NSRect(x: pad, y: y, width: contentW, height: buttonH)
            y += buttonH
            hasButtons = true
        }

        if let unavailableLabel {
            let unavailableTopPad = DesignTokens.scaledDimension(8)
            let unavailableY = headerBottom + dividerH + unavailableTopPad
            let fitH = ceil(unavailableLabel.sizeThatFits(NSSize(width: contentW, height: .greatestFiniteMagnitude)).height)
            let unavailableH = max(DesignTokens.scaledDimension(20), fitH + 2)
            unavailableLabel.frame = NSRect(x: pad, y: unavailableY, width: contentW, height: unavailableH)
            y = unavailableY + unavailableH + unavailableTopPad
        } else {
            y += sectionPad
        }

        let size = NSSize(width: width, height: ceil(y))
        view.frame = NSRect(origin: .zero, size: size)
        preferredContentSize = size
        onPreferredSizeChanged?(size)
    }
}

/// Manages presentation and dismissal of the inline path recovery `NSPopover`.
@MainActor
public final class PathRecoveryPopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: PathRecoveryPopoverController?
    public var animatesForTesting: Bool = true
    private var onDidClose: (() -> Void)?
    private weak var lastAnchorView: NSView?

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
        close(restoreFocus: false)
        lastAnchorView = anchorView

        let controller = PathRecoveryPopoverController(
            diagnosis: diagnosis,
            displayPath: displayPath,
            homeDirectory: homeDirectory
        )
        controller.onSelectSuggestion = onSelectSuggestion
        controller.onCreateFolder = onCreateFolder
        controller.onRequestClose = { [weak self] in
            self?.close(restoreFocus: false)
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = animatesForTesting
        popover.delegate = self
        popover.contentViewController = controller
        controller.onPreferredSizeChanged = { [weak self, weak popover] size in
            guard let self, let popover, self.activePopover === popover else { return }
            popover.contentSize = size
        }

        self.onDidClose = onDidClose
        activePopover = popover
        activeController = controller

        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
            controller.rebuildKeyViewLoop(assignInitialFocus: controller.preferredInitialFirstResponderView != nil)
        } else {
            _ = controller.view
            controller.rebuildKeyViewLoop(assignInitialFocus: false)
        }
    }

    public func close(restoreFocus: Bool = true) {
        let existing = activePopover
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        onDidClose = nil
        if !restoreFocus {
            lastAnchorView = nil
        }
        existing?.performClose(nil)
        if restoreFocus {
            restoreFocusToLastAnchorIfPossible()
        }
        closeHandler?()
    }

    public func popoverDidClose(_ notification: Notification) {
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        onDidClose = nil
        restoreFocusToLastAnchorIfPossible()
        closeHandler?()
    }

    private func restoreFocusToLastAnchorIfPossible() {
        guard let anchor = lastAnchorView else { return }
        lastAnchorView = nil
        guard let anchorWindow = anchor.window,
            !anchor.isHiddenOrHasHiddenAncestor,
            anchor.acceptsFirstResponder
        else {
            return
        }
        _ = anchorWindow.makeFirstResponder(anchor)
    }
}

@MainActor
private final class FlippedPathRecoveryView: NSView {
    override var isFlipped: Bool { true }
}
