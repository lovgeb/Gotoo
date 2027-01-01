import AppKit
import Foundation

/// Compact, strictly read-only trailing Git status chip rendered in `StatusBarPathView` and `PathBarView`.
@MainActor
public final class GitStatusChipButton: GotooFocusableView {

    public var onClick: ((GitStatusChipButton) -> Void)?
    public var typographyTier: TypographyTier = .standard {
        didSet {
            guard oldValue != typographyTier else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public private(set) var status: GitRepositoryStatus?
    private var isHovered = false
    private var isPressed = false

    public override var isFlipped: Bool { true }
    public override var isKeyboardFocusable: Bool { !isHidden && status != nil }
    public override var focusRingCornerRadius: CGFloat { 5 }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(with status: GitRepositoryStatus?) {
        self.status = status
        isHidden = (status == nil)
        if status == nil {
            isHovered = false
            isPressed = false
            GotooTooltipController.shared.hide(for: self)
        }
        let a11y = accessibilitySummary(for: status)
        setAccessibilityLabel(a11y)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public func idealWidth(maxWidth: CGFloat) -> CGFloat {
        guard let status, maxWidth > 0 else { return 0 }
        let font = chipFont()
        let titleW = ceil((status.chipTitle as NSString).size(withAttributes: [.font: font]).width)
        let iconW: CGFloat = 12
        let spacing: CGFloat = 4
        let horizontalPadding: CGFloat = 14
        let desired = iconW + spacing + titleW + horizontalPadding
        return min(maxWidth, min(156, max(48, desired)))
    }

    public override var intrinsicContentSize: NSSize {
        guard status != nil else { return .zero }
        return NSSize(width: idealWidth(maxWidth: 156), height: 20)
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard !isHidden, status != nil else { return false }
        onClick?(self)
        return true
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { !isHidden && status != nil }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityLabel() -> String? { accessibilitySummary(for: status) }
    public override func accessibilityPerformPress() -> Bool {
        handleKeyboardPrimaryAction()
    }

    // MARK: - Pointer & Hover

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if !isHidden && status != nil && bounds.width > 0 && bounds.height > 0 {
            addCursorRect(bounds, cursor: .arrow)
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        guard !isHidden, let status else { return }
        isHovered = true
        needsDisplay = true
        GotooTooltipController.shared.schedule(
            text: tooltipText(for: status),
            for: self,
            anchorRect: bounds
        )
    }

    public override func mouseExited(with event: NSEvent) {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isHidden, status != nil else { return }
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        guard wasPressed, !isHidden, status != nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onClick?(self)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isHovered = false
            isPressed = false
            GotooTooltipController.shared.hide(for: self)
        }
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let status, bounds.width > 4, bounds.height > 4 else { return }
        let theme = AppState.shared.resolvedTheme
        let strokeWidth: CGFloat = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let inset = strokeWidth / 2.0
        let pillRect = bounds.insetBy(dx: inset, dy: inset)
        let cornerRadius = min(5.5, floor(pillRect.height / 2.0))
        let path = NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius)

        let fillColor: NSColor
        if isPressed {
            fillColor = theme.controlPressed
        } else if isHovered {
            fillColor = theme.controlHover
        } else if status.isDirty {
            fillColor = theme.warning.withAlphaComponent(theme.isDark ? 0.14 : 0.09)
        } else {
            fillColor = theme.controlBg
        }
        fillColor.setFill()
        path.fill()

        let borderColor: NSColor
        if theme.isIncreasedContrast {
            borderColor = theme.controlBorder
        } else if status.isDirty {
            borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.34 : 0.24)
        } else {
            borderColor = theme.hairline.scalingAlpha(by: 0.55)
        }
        borderColor.setStroke()
        path.lineWidth = strokeWidth
        path.stroke()

        let font = chipFont()
        let textColor = status.isDirty ? theme.inkPrimary : theme.inkSecondary
        let iconTint = status.isDirty ? theme.warning : theme.inkSecondary
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
        ]
        let symbolPointSize: CGFloat = (typographyTier == .standard) ? 10.0 : 9.0
        let scale = window?.backingScaleFactor ?? 2.0

        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: "arrow.triangle.branch",
            symbolPointSize: symbolPointSize,
            symbolWeight: .medium,
            title: status.chipTitle,
            attributes: attrs,
            tint: iconTint,
            in: bounds,
            horizontalInset: 6,
            spacing: 4,
            symbolTrailing: false,
            accessibilityDescription: accessibilitySummary(for: status),
            isFlipped: true,
            backingScale: scale
        )

        drawKeyboardFocusRingIfNeeded()
    }

    private func chipFont() -> NSFont {
        DesignTokens.fontMonoDigits(typographyTier == .standard ? 10.5 : 9.5, weight: .medium)
    }

    private func tooltipText(for status: GitRepositoryStatus) -> String {
        if status.isDirty {
            return String(
                format: GotooL10n.text(
                    "git.chip.tooltip.dirty",
                    defaultValue: "Git branch %@ · %d uncommitted changes · Click to inspect"
                ),
                status.branchName,
                status.uncommittedCount
            )
        }
        return String(
            format: GotooL10n.text(
                "git.chip.tooltip.clean",
                defaultValue: "Git branch %@ · Clean working tree · Click to inspect"
            ),
            status.branchName
        )
    }

    private func accessibilitySummary(for status: GitRepositoryStatus?) -> String {
        guard let status else {
            return GotooL10n.text("git.chip.a11y.empty", defaultValue: "Git status")
        }
        if status.isDirty {
            return String(
                format: GotooL10n.text(
                    "git.chip.a11y.dirty",
                    defaultValue: "Git branch %@, %d uncommitted changes"
                ),
                status.branchName,
                status.uncommittedCount
            )
        }
        return String(
            format: GotooL10n.text(
                "git.chip.a11y.clean",
                defaultValue: "Git branch %@, clean working tree"
            ),
            status.branchName
        )
    }
}

/// Strictly read-only popover displaying categorized Git changes plus Copy Branch Name and Open in Terminal actions.
@MainActor
public final class GitStatusPopoverController: NSViewController {

    public let status: GitRepositoryStatus
    public var onOpenInTerminal: ((URL) -> Void)?
    public var onCopyBranchName: ((String) -> Void)?
    public var onSelectFile: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?

    private let headerIconView = GotooCenteredSymbolView(
        symbol: "arrow.triangle.branch",
        pointSize: 13,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text("git.popover.branchIconA11y", defaultValue: "Git branch")
    )
    private let branchLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMonoDigits(12.5, weight: .semibold),
        lineBreakMode: .byTruncatingMiddle
    )
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        lineBreakMode: .byTruncatingTail
    )
    private let headerDivider = NSView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let listDocumentView = FlippedGitListView(frame: .zero)
    private let footerDivider = NSView(frame: .zero)
    private let copyBranchButton: GotooPillButton
    private let openTerminalButton: GotooPillButton
    private var fileRowViews: [GitChangedFileRowView] = []

    public var displayedModifiedCountForTesting: Int { status.modifiedFiles.count }
    public var displayedUntrackedCountForTesting: Int { status.untrackedFiles.count }
    public var displayedDeletedCountForTesting: Int { status.deletedFiles.count }
    public var fileRowViewsForTesting: [GotooFocusableView] { fileRowViews }

    public init(status: GitRepositoryStatus) {
        self.status = status
        self.copyBranchButton = GotooPillButton(
            title: GotooL10n.text("git.popover.copyBranch", defaultValue: "Copy Branch Name"),
            symbol: "doc.on.doc",
            style: .neutral,
            tooltip: GotooL10n.text("git.popover.copyBranch.tooltip", defaultValue: "Copy current Git branch name")
        )
        self.openTerminalButton = GotooPillButton(
            title: GotooL10n.text("git.popover.openTerminal", defaultValue: "Open in Terminal"),
            symbol: "terminal",
            style: .neutral,
            tooltip: GotooL10n.text("git.popover.openTerminal.tooltip", defaultValue: "Open repository in terminal")
        )
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let popoverWidth: CGFloat = 328
        let popoverHeight = computePreferredHeight()
        let root = FlippedGitListView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: popoverHeight))
        root.wantsLayer = true
        self.view = root

        let theme = AppState.shared.resolvedTheme
        root.layer?.backgroundColor = theme.surfaceRaised.cgColor

        headerIconView.tintColor = status.isDirty ? theme.warning : theme.accent
        branchLabel.stringValue = status.branchName
        branchLabel.textColor = theme.inkPrimary
        summaryLabel.stringValue = buildSummaryText()
        summaryLabel.textColor = theme.inkSecondary

        let dividerColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        headerDivider.wantsLayer = true
        headerDivider.layer?.backgroundColor = dividerColor.cgColor
        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor = dividerColor.cgColor

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = listDocumentView

        copyBranchButton.font = DesignTokens.fontSmall(11)
        copyBranchButton.horizontalPadding = 8
        copyBranchButton.verticalPadding = 3
        copyBranchButton.symbolPointSize = 11
        copyBranchButton.target = self
        copyBranchButton.action = #selector(handleCopyBranchClicked)

        openTerminalButton.font = DesignTokens.fontSmall(11)
        openTerminalButton.horizontalPadding = 8
        openTerminalButton.verticalPadding = 3
        openTerminalButton.symbolPointSize = 11
        openTerminalButton.target = self
        openTerminalButton.action = #selector(handleOpenTerminalClicked)

        for subview: NSView in [
            headerIconView,
            branchLabel,
            summaryLabel,
            headerDivider,
            scrollView,
            footerDivider,
            copyBranchButton,
            openTerminalButton,
        ] {
            root.addSubview(subview)
        }

        layoutContent(width: popoverWidth, height: popoverHeight)
        populateFileList(width: popoverWidth)
        preferredContentSize = NSSize(width: popoverWidth, height: popoverHeight)
    }

    @objc private func handleCopyBranchClicked() {
        copyBranchName()
    }

    @objc private func handleOpenTerminalClicked() {
        openInTerminal()
    }

    public func copyBranchName() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(status.branchName, forType: .string)
        onCopyBranchName?(status.branchName)
        onRequestClose?()
    }

    public func openInTerminal() {
        onOpenInTerminal?(status.repositoryRoot)
        onRequestClose?()
    }

    public static func resolvedFileURL(for file: GitChangedFile, in repositoryRoot: URL) -> URL? {
        let rawPath = file.path
        guard !rawPath.isEmpty, !rawPath.hasPrefix("/") else { return nil }
        let standardizedRoot = repositoryRoot.standardizedFileURL
        let rootPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"
        let candidate = URL(fileURLWithPath: rawPath, relativeTo: standardizedRoot).standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    public func selectFile(_ file: GitChangedFile) {
        guard let targetURL = Self.resolvedFileURL(for: file, in: status.repositoryRoot) else { return }
        onSelectFile?(targetURL)
        onRequestClose?()
    }

    private func computePreferredHeight() -> CGFloat {
        let headerH: CGFloat = 54
        let footerH: CGFloat = 44
        if !status.isDirty {
            return headerH + 56 + footerH
        }
        var rows = 0
        var sections = 0
        if !status.modifiedFiles.isEmpty {
            sections += 1
            rows += status.modifiedFiles.count
        }
        if !status.untrackedFiles.isEmpty {
            sections += 1
            rows += status.untrackedFiles.count
        }
        if !status.deletedFiles.isEmpty {
            sections += 1
            rows += status.deletedFiles.count
        }
        let bodyH = CGFloat(sections) * 24 + CGFloat(rows) * 22 + (status.isTruncated ? 24 : 0) + 16
        return headerH + min(240, max(68, bodyH)) + footerH
    }

    private func layoutContent(width: CGFloat, height: CGFloat) {
        let pad: CGFloat = 12
        let dividerH: CGFloat = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        headerIconView.frame = NSRect(x: pad, y: 10, width: 16, height: 20)
        branchLabel.frame = NSRect(x: pad + 20, y: 10, width: width - pad * 2 - 20, height: 20)
        summaryLabel.frame = NSRect(x: pad, y: 31, width: width - pad * 2, height: 18)

        let headerBottom: CGFloat = 54
        headerDivider.frame = NSRect(x: 0, y: headerBottom, width: width, height: dividerH)

        let footerHeight: CGFloat = 44
        let footerTop = height - footerHeight
        footerDivider.frame = NSRect(x: 0, y: footerTop, width: width, height: dividerH)

        let scrollY = headerBottom + dividerH
        let scrollH = max(44, footerTop - scrollY)
        scrollView.frame = NSRect(x: 0, y: scrollY, width: width, height: scrollH)

        let btnH: CGFloat = 26
        let btnY = footerTop + floor((footerHeight - btnH) / 2)
        let halfW = floor((width - pad * 2 - 8) / 2)
        copyBranchButton.frame = NSRect(x: pad, y: btnY, width: halfW, height: btnH)
        openTerminalButton.frame = NSRect(x: pad + halfW + 8, y: btnY, width: width - pad * 2 - halfW - 8, height: btnH)
    }

    private func populateFileList(width: CGFloat) {
        listDocumentView.subviews.forEach { $0.removeFromSuperview() }
        fileRowViews.removeAll()
        let theme = AppState.shared.resolvedTheme
        let pad: CGFloat = 12
        var y: CGFloat = 8

        if !status.isDirty {
            let emptyText: String
            if status.isFallbackHeadOnly {
                emptyText = GotooL10n.text(
                    "git.popover.headOnlyFallback",
                    defaultValue: "Showing branch from .git/HEAD (detailed status unavailable)"
                )
            } else {
                emptyText = GotooL10n.text(
                    "git.popover.cleanTree",
                    defaultValue: "Working tree is clean"
                )
            }
            let emptyLabel = NSTextField.gotooOpticallyCenteredLabel(
                emptyText,
                font: DesignTokens.fontSmall(11.5),
                textColor: theme.inkSecondary,
                alignment: .center,
                lineBreakMode: .byTruncatingTail
            )
            emptyLabel.frame = NSRect(x: pad, y: 16, width: width - pad * 2, height: 22)
            listDocumentView.addSubview(emptyLabel)
            listDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: 54)
            return
        }

        let sections: [(title: String, totalCount: Int, files: [GitChangedFile], tint: NSColor)] = [
            (
                GotooL10n.text("git.popover.section.modified", defaultValue: "Changed"),
                status.totalModifiedCount,
                status.modifiedFiles,
                theme.warning
            ),
            (
                GotooL10n.text("git.popover.section.untracked", defaultValue: "Untracked"),
                status.totalUntrackedCount,
                status.untrackedFiles,
                theme.accent
            ),
            (
                GotooL10n.text("git.popover.section.deleted", defaultValue: "Deleted"),
                status.totalDeletedCount,
                status.deletedFiles,
                theme.danger
            ),
        ]

        for section in sections where !section.files.isEmpty {
            let header = NSTextField.gotooOpticallyCenteredLabel(
                "\(section.title) (\(section.totalCount))",
                font: DesignTokens.fontSection(10.5),
                textColor: theme.inkSecondary
            )
            header.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: 20)
            listDocumentView.addSubview(header)
            y += 22

            for file in section.files {
                let row = GitChangedFileRowView(
                    file: file,
                    badgeTint: section.tint,
                    frame: NSRect(x: 6, y: y, width: max(60, width - 12), height: 22)
                )
                row.onSelect = { [weak self] in
                    self?.selectFile(file)
                }
                listDocumentView.addSubview(row)
                fileRowViews.append(row)
                y += 22
            }
            y += 4
        }

        if status.isTruncated {
            let displayed = status.modifiedFiles.count + status.untrackedFiles.count + status.deletedFiles.count
            let remaining = max(0, status.uncommittedCount - displayed)
            let noteText: String
            if remaining > 0 {
                noteText = String(
                    format: GotooL10n.text(
                        "git.popover.truncatedRemaining",
                        defaultValue: "Showing first %d files (%d more omitted)"
                    ),
                    displayed,
                    remaining
                )
            } else {
                noteText = GotooL10n.text(
                    "git.popover.truncatedGeneric",
                    defaultValue: "Output capped for large repository performance"
                )
            }
            let noteLabel = NSTextField.gotooOpticallyCenteredLabel(
                noteText,
                font: DesignTokens.fontMicro(10),
                textColor: theme.inkTertiary
            )
            noteLabel.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: 18)
            listDocumentView.addSubview(noteLabel)
            y += 22
        }

        listDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 4, scrollView.bounds.height))
    }

    private func buildSummaryText() -> String {
        var parts: [String] = []
        if status.isDetachedHead {
            parts.append(GotooL10n.text("git.popover.detachedHead", defaultValue: "Detached HEAD"))
        }
        if status.isDirty {
            parts.append(
                String(
                    format: GotooL10n.text(
                        "git.popover.uncommittedCount",
                        defaultValue: "%d uncommitted changes"
                    ),
                    status.uncommittedCount
                )
            )
        } else {
            parts.append(GotooL10n.text("git.popover.cleanSummary", defaultValue: "Clean"))
        }
        if status.aheadCount > 0 {
            parts.append("↑\(status.aheadCount)")
        }
        if status.behindCount > 0 {
            parts.append("↓\(status.behindCount)")
        }
        return parts.joined(separator: " · ")
    }
}

/// Manages presentation and dismissal of the read-only Git status `NSPopover`.
@MainActor
public final class GitStatusPopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: GitStatusPopoverController?

    public func toggle(
        status: GitRepositoryStatus,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge,
        onOpenInTerminal: @escaping (URL) -> Void,
        onCopyBranchName: @escaping (String) -> Void,
        onSelectFile: ((URL) -> Void)? = nil
    ) {
        if let existing = activePopover, existing.isShown {
            close()
            return
        }
        present(
            status: status,
            relativeTo: anchorView,
            preferredEdge: preferredEdge,
            onOpenInTerminal: onOpenInTerminal,
            onCopyBranchName: onCopyBranchName,
            onSelectFile: onSelectFile
        )
    }

    public func present(
        status: GitRepositoryStatus,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge,
        onOpenInTerminal: @escaping (URL) -> Void,
        onCopyBranchName: @escaping (String) -> Void,
        onSelectFile: ((URL) -> Void)? = nil
    ) {
        close()
        let controller = GitStatusPopoverController(status: status)
        controller.onOpenInTerminal = onOpenInTerminal
        controller.onCopyBranchName = onCopyBranchName
        controller.onSelectFile = onSelectFile
        controller.onRequestClose = { [weak self] in
            self?.close()
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = controller
        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        } else {
            _ = controller.view
        }

        activePopover = popover
        activeController = controller
    }

    public func close() {
        activePopover?.performClose(nil)
        activePopover = nil
        activeController = nil
    }

    public func popoverDidClose(_ notification: Notification) {
        activePopover = nil
        activeController = nil
    }
}

@MainActor
private final class GitChangedFileRowView: GotooFocusableView {

    var onSelect: (() -> Void)?

    private let displayName: String
    private let statusCode: String
    private let badgeLabel: NSTextField
    private let pathLabel: NSTextField
    private let accessibilityText: String
    private var isHovered = false
    private var isPressed = false

    override var isFlipped: Bool { true }
    override var isKeyboardFocusable: Bool { !isHidden }
    override var focusRingCornerRadius: CGFloat { 5 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 0.5, dy: 0.5) }

    init(file: GitChangedFile, badgeTint: NSColor, frame: NSRect) {
        let resolvedDisplayName = file.originalPath.map { "\($0) -> \(file.path)" } ?? file.path
        self.displayName = resolvedDisplayName
        self.statusCode = file.statusCode
        self.accessibilityText = String(
            format: GotooL10n.text(
                "git.popover.fileRow.a11y",
                defaultValue: "Reveal %@ (%@)"
            ),
            resolvedDisplayName,
            file.statusCode
        )

        let theme = AppState.shared.resolvedTheme
        self.badgeLabel = NSTextField.gotooOpticallyCenteredLabel(
            file.statusCode,
            font: DesignTokens.fontMonoDigits(10, weight: .semibold),
            textColor: badgeTint,
            alignment: .center
        )
        self.pathLabel = NSTextField.gotooOpticallyCenteredLabel(
            resolvedDisplayName,
            font: DesignTokens.fontMonoDigits(11),
            textColor: theme.inkPrimary,
            lineBreakMode: .byTruncatingMiddle
        )
        super.init(frame: frame)
        wantsLayer = true

        badgeLabel.setAccessibilityElement(false)
        pathLabel.setAccessibilityElement(false)
        badgeLabel.frame = NSRect(x: 6, y: 0, width: 22, height: frame.height)
        pathLabel.frame = NSRect(x: 32, y: 0, width: max(40, frame.width - 38), height: frame.height)
        addSubview(badgeLabel)
        addSubview(pathLabel)

        toolTip = String(
            format: GotooL10n.text(
                "git.popover.fileRow.tooltip",
                defaultValue: "%@ · Click to reveal in folder"
            ),
            resolvedDisplayName
        )
        setAccessibilityLabel(accessibilityText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01, super.hitTest(point) != nil else { return nil }
        return self
    }

    override func layout() {
        super.layout()
        badgeLabel.frame = NSRect(x: 6, y: 0, width: 22, height: bounds.height)
        pathLabel.frame = NSRect(x: 32, y: 0, width: max(40, bounds.width - 38), height: bounds.height)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard !isHidden else { return false }
        onSelect?()
        return true
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { accessibilityText }
    override func accessibilityPerformPress() -> Bool {
        handleKeyboardPrimaryAction()
    }

    // MARK: - Pointer & Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHidden else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isHidden else { return }
        clearKeyboardFocusRing()
        isPressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        guard wasPressed, !isHidden else { return }
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onSelect?()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isHovered = false
            isPressed = false
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isPressed || isHovered {
            let fillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: fillRect, xRadius: 5, yRadius: 5)
            (isPressed ? theme.controlPressed : theme.controlHover).setFill()
            path.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}

@MainActor
private final class FlippedGitListView: NSView {
    override var isFlipped: Bool { true }
}
