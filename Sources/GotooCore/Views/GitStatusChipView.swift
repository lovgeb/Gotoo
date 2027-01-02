import AppKit
import Foundation

/// Compact, strictly read-only trailing Git status chip rendered in `StatusBarPathView` and `PathBarView`.
@MainActor
public final class GitStatusChipButton: GotooFocusableView, TextScaleResponsive {

    public var onClick: ((GitStatusChipButton) -> Void)?
    public var onAccessibilityNotificationPostedForTesting: ((NSAccessibility.Notification) -> Void)?
    public var isPopoverExpanded: Bool = false {
        didSet {
            guard isPopoverExpanded != oldValue else { return }
            setAccessibilityExpanded(isPopoverExpanded)
            NSAccessibility.post(element: self, notification: .valueChanged)
            onAccessibilityNotificationPostedForTesting?(.valueChanged)
        }
    }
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
        setAccessibilityExpanded(false)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(with status: GitRepositoryStatus?) {
        self.status = status
        isHidden = (status == nil)
        if status == nil {
            isHovered = false
            isPressed = false
            isPopoverExpanded = false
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

    public func applyTextScale() {
        invalidateIntrinsicContentSize()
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
        let height = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        return NSSize(width: idealWidth(maxWidth: 156), height: height)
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
    public override func isAccessibilityExpanded() -> Bool { isPopoverExpanded }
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
public final class GitStatusPopoverController: NSViewController, TextScaleResponsive {

    private struct FileListSectionViews {
        let headerLabel: NSTextField
        let rows: [GitChangedFileRowView]
    }

    private struct HeaderMetrics {
        let topPad: CGFloat
        let iconSize: CGFloat
        let branchH: CGFloat
        let summaryGap: CGFloat
        let summaryH: CGFloat
        let totalHeight: CGFloat
    }

    public let status: GitRepositoryStatus
    public var onOpenInTerminal: ((URL) -> Void)?
    public var onCopyBranchName: ((String) -> Void)?
    public var onSelectFile: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?
    internal var onPreferredSizeChanged: ((NSSize) -> Void)?
    internal var screenVisibleFrameOverrideForTesting: NSRect?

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
    private var emptyLabel: NSTextField?
    private var sectionViews: [FileListSectionViews] = []
    private var truncatedNoteLabel: NSTextField?
    private var fileRowViews: [GitChangedFileRowView] = []

    public var displayedModifiedCountForTesting: Int { status.modifiedFiles.count }
    public var displayedUntrackedCountForTesting: Int { status.untrackedFiles.count }
    public var displayedDeletedCountForTesting: Int { status.deletedFiles.count }
    public var fileRowViewsForTesting: [GotooFocusableView] { fileRowViews }
    public var copyBranchButtonForTesting: GotooPillButton { copyBranchButton }
    public var openTerminalButtonForTesting: GotooPillButton { openTerminalButton }
    public var scrollViewForTesting: NSScrollView { scrollView }
    public var branchLabelForTesting: NSTextField { branchLabel }
    public var summaryLabelForTesting: NSTextField { summaryLabel }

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
        let root = FlippedGitListView(frame: .zero)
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

        copyBranchButton.target = self
        copyBranchButton.action = #selector(handleCopyBranchClicked)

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

        populateFileList()
        applyTextScale()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        let width = view.bounds.width
        let height = view.bounds.height
        guard width > 0, height > 0 else { return }
        layoutContent(width: width, height: height)
        layoutFileList(width: width)
    }

    @discardableResult
    public func rebuildKeyViewLoop(assignInitialFocus: Bool = false) -> [NSView] {
        guard isViewLoaded else { return [] }
        let preferred: NSView = fileRowViews.first ?? copyBranchButton
        let loop = GotooKeyViewLoop.rebuild(
            in: view.window,
            orderedRoots: [view],
            preferredInitialFirstResponder: preferred
        )
        if assignInitialFocus, let targetWindow = view.window {
            let focusTarget = targetWindow.initialFirstResponder ?? preferred
            targetWindow.makeFirstResponder(focusTarget)
        }
        return loop
    }

    public func applyTextScale() {
        headerIconView.pointSize = DesignTokens.scaledDimension(13)
        branchLabel.font = DesignTokens.fontMonoDigits(12.5, weight: .semibold)
        summaryLabel.font = DesignTokens.fontSmall(11)

        let buttonFont = DesignTokens.fontSmall(11)
        let buttonSymbolSize = DesignTokens.scaledDimension(11)
        let buttonPadX = DesignTokens.scaledDimension(8)
        let buttonPadY = DesignTokens.scaledDimension(3)
        for button in [copyBranchButton, openTerminalButton] {
            button.font = buttonFont
            button.symbolPointSize = buttonSymbolSize
            button.horizontalPadding = buttonPadX
            button.verticalPadding = buttonPadY
            button.invalidateIntrinsicContentSize()
        }

        emptyLabel?.font = DesignTokens.fontSmall(11.5)
        let sectionHeaderFont = DesignTokens.fontSection(10.5)
        for section in sectionViews {
            section.headerLabel.font = sectionHeaderFont
            for row in section.rows {
                row.applyTextScale()
            }
        }
        truncatedNoteLabel?.font = DesignTokens.fontMicro(10)

        let targetSize = resolvedPopoverSize()
        preferredContentSize = targetSize
        onPreferredSizeChanged?(targetSize)
        if isViewLoaded {
            view.frame.size = targetSize
            layoutContent(width: targetSize.width, height: targetSize.height)
            layoutFileList(width: targetSize.width)
            view.needsLayout = true
            view.needsDisplay = true
        }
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

    private static func fontLineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private static func resolvedRowHeight() -> CGFloat {
        let scaledMin = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        let badgeH = fontLineHeight(DesignTokens.fontMonoDigits(10, weight: .semibold))
        let pathH = fontLineHeight(DesignTokens.fontMonoDigits(11))
        return max(scaledMin, max(badgeH, pathH) + 6)
    }

    private func resolvedHeaderMetrics() -> HeaderMetrics {
        let topPad = DesignTokens.scaledDimension(10)
        let iconSize = max(16, DesignTokens.scaledDimension(16))
        let branchFont = branchLabel.font ?? DesignTokens.fontMonoDigits(12.5, weight: .semibold)
        let summaryFont = summaryLabel.font ?? DesignTokens.fontSmall(11)
        let branchH = max(DesignTokens.scaledDimension(20), Self.fontLineHeight(branchFont) + 4)
        let summaryGap = max(1, DesignTokens.scaledDimension(1))
        let summaryH = max(DesignTokens.scaledDimension(18), Self.fontLineHeight(summaryFont) + 4)
        let bottomPad = DesignTokens.scaledDimension(5)
        return HeaderMetrics(
            topPad: topPad,
            iconSize: iconSize,
            branchH: branchH,
            summaryGap: summaryGap,
            summaryH: summaryH,
            totalHeight: topPad + branchH + summaryGap + summaryH + bottomPad
        )
    }

    private func resolvedFooterMetrics() -> (buttonHeight: CGFloat, footerHeight: CGFloat) {
        let buttonFont = copyBranchButton.font ?? DesignTokens.fontSmall(11)
        let scaledMin = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(26))
        let buttonH = max(
            scaledMin,
            Self.fontLineHeight(buttonFont) + DesignTokens.scaledDimension(8),
            ceil(copyBranchButton.intrinsicContentSize.height),
            ceil(openTerminalButton.intrinsicContentSize.height)
        )
        let footerPadY = DesignTokens.scaledDimension(9)
        return (buttonH, buttonH + footerPadY * 2)
    }

    private func computeDesiredSize() -> NSSize {
        let pad = DesignTokens.scaledDimension(12)
        let btnGap = DesignTokens.scaledDimension(8)
        let copyW = ceil(copyBranchButton.intrinsicContentSize.width)
        let termW = ceil(openTerminalButton.intrinsicContentSize.width)
        let baseW = DesignTokens.scaledDimension(328)
        let desiredW = max(baseW, pad * 2 + copyW + btnGap + termW)

        let headerH = resolvedHeaderMetrics().totalHeight
        let footerH = resolvedFooterMetrics().footerHeight
        if !status.isDirty {
            let emptyH = max(DesignTokens.scaledDimension(22), Self.fontLineHeight(DesignTokens.fontSmall(11.5)) + 4)
            let bodyH = max(DesignTokens.scaledDimension(56), emptyH + DesignTokens.scaledDimension(32))
            return NSSize(width: desiredW, height: headerH + bodyH + footerH)
        }

        let sectionHeaderH = max(DesignTokens.scaledDimension(20), Self.fontLineHeight(DesignTokens.fontSection(10.5)) + 4)
        let sectionHeaderStride = sectionHeaderH + DesignTokens.scaledDimension(2)
        let rowH = Self.resolvedRowHeight()
        let sectionGap = DesignTokens.scaledDimension(4)
        let noteH = max(DesignTokens.scaledDimension(18), Self.fontLineHeight(DesignTokens.fontMicro(10)) + 4)
        let noteStride = noteH + DesignTokens.scaledDimension(4)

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

        let bodyH =
            DesignTokens.scaledDimension(8)
            + CGFloat(sections) * (sectionHeaderStride + sectionGap)
            + CGFloat(rows) * rowH
            + (status.isTruncated ? noteStride : 0)
            + DesignTokens.scaledDimension(8)
        let clampedBodyH = min(DesignTokens.scaledDimension(240), max(DesignTokens.scaledDimension(68), bodyH))
        return NSSize(width: desiredW, height: headerH + clampedBodyH + footerH)
    }

    internal func resolvedPopoverSize(for anchorView: NSView? = nil) -> NSSize {
        let desired = computeDesiredSize()
        let visibleFrame =
            screenVisibleFrameOverrideForTesting
            ?? anchorView?.window?.screen?.visibleFrame
            ?? (isViewLoaded ? view.window?.screen?.visibleFrame : nil)
            ?? NSScreen.main?.visibleFrame
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return desired
        }
        let margin: CGFloat = 24
        let maxW = max(240, floor(visibleFrame.width - margin))
        let maxH = max(200, floor(visibleFrame.height - margin))
        return NSSize(width: min(desired.width, maxW), height: min(desired.height, maxH))
    }

    private func layoutContent(width: CGFloat, height: CGFloat) {
        let pad = DesignTokens.scaledDimension(12)
        let dividerH: CGFloat = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let header = resolvedHeaderMetrics()
        let iconGap = DesignTokens.scaledDimension(4)

        headerIconView.frame = NSRect(x: pad, y: header.topPad, width: header.iconSize, height: header.branchH)
        let branchX = pad + header.iconSize + iconGap
        branchLabel.frame = NSRect(x: branchX, y: header.topPad, width: max(40, width - branchX - pad), height: header.branchH)
        summaryLabel.frame = NSRect(
            x: pad,
            y: header.topPad + header.branchH + header.summaryGap,
            width: max(40, width - pad * 2),
            height: header.summaryH
        )

        let headerBottom = header.totalHeight
        headerDivider.frame = NSRect(x: 0, y: headerBottom, width: width, height: dividerH)

        let footer = resolvedFooterMetrics()
        let footerTop = max(headerBottom + dividerH, height - footer.footerHeight)
        footerDivider.frame = NSRect(x: 0, y: footerTop, width: width, height: dividerH)

        let scrollY = headerBottom + dividerH
        let scrollH = max(44, footerTop - scrollY)
        scrollView.frame = NSRect(x: 0, y: scrollY, width: width, height: scrollH)

        let btnGap = DesignTokens.scaledDimension(8)
        let availableW = max(0, width - pad * 2 - btnGap)
        let halfW = floor(availableW / 2)
        let copyIntrinsicW = ceil(copyBranchButton.intrinsicContentSize.width)
        let termIntrinsicW = ceil(openTerminalButton.intrinsicContentSize.width)
        let copyW: CGFloat
        if copyIntrinsicW <= halfW && termIntrinsicW <= (availableW - halfW) {
            copyW = halfW
        } else if copyIntrinsicW + termIntrinsicW <= availableW {
            let extra = floor((availableW - copyIntrinsicW - termIntrinsicW) / 2)
            copyW = copyIntrinsicW + extra
        } else if copyIntrinsicW + termIntrinsicW > 0 {
            copyW = max(DesignTokens.minPointerTarget, floor(availableW * (copyIntrinsicW / (copyIntrinsicW + termIntrinsicW))))
        } else {
            copyW = halfW
        }
        let termW = max(DesignTokens.minPointerTarget, availableW - copyW)
        let btnY = footerTop + floor((footer.footerHeight - footer.buttonHeight) / 2)
        copyBranchButton.frame = NSRect(x: pad, y: btnY, width: copyW, height: footer.buttonHeight)
        openTerminalButton.frame = NSRect(x: pad + copyW + btnGap, y: btnY, width: termW, height: footer.buttonHeight)
    }

    private func populateFileList() {
        listDocumentView.subviews.forEach { $0.removeFromSuperview() }
        emptyLabel = nil
        sectionViews.removeAll()
        truncatedNoteLabel = nil
        fileRowViews.removeAll()
        let theme = AppState.shared.resolvedTheme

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
            let label = NSTextField.gotooOpticallyCenteredLabel(
                emptyText,
                font: DesignTokens.fontSmall(11.5),
                textColor: theme.inkSecondary,
                alignment: .center,
                lineBreakMode: .byTruncatingTail
            )
            listDocumentView.addSubview(label)
            emptyLabel = label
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
            listDocumentView.addSubview(header)

            var rows: [GitChangedFileRowView] = []
            for file in section.files {
                let row = GitChangedFileRowView(
                    file: file,
                    badgeTint: section.tint,
                    frame: .zero
                )
                row.onSelect = { [weak self] in
                    self?.selectFile(file)
                }
                listDocumentView.addSubview(row)
                rows.append(row)
                fileRowViews.append(row)
            }
            sectionViews.append(FileListSectionViews(headerLabel: header, rows: rows))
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
            listDocumentView.addSubview(noteLabel)
            truncatedNoteLabel = noteLabel
        }
    }

    private func layoutFileList(width: CGFloat) {
        let pad = DesignTokens.scaledDimension(12)
        if let emptyLabel {
            let emptyH = max(DesignTokens.scaledDimension(22), Self.fontLineHeight(emptyLabel.font ?? DesignTokens.fontSmall(11.5)) + 4)
            let docH = max(scrollView.bounds.height, emptyH + DesignTokens.scaledDimension(32))
            let emptyY = floor((docH - emptyH) / 2)
            emptyLabel.frame = NSRect(x: pad, y: emptyY, width: max(40, width - pad * 2), height: emptyH)
            listDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: docH)
            return
        }

        var y = DesignTokens.scaledDimension(8)
        let headerH = max(DesignTokens.scaledDimension(20), Self.fontLineHeight(DesignTokens.fontSection(10.5)) + 4)
        let headerStride = headerH + DesignTokens.scaledDimension(2)
        let rowH = Self.resolvedRowHeight()
        let rowInsetX = DesignTokens.scaledDimension(6)
        let rowW = max(60, width - rowInsetX * 2)
        let sectionGap = DesignTokens.scaledDimension(4)

        for section in sectionViews {
            section.headerLabel.frame = NSRect(x: pad, y: y, width: max(40, width - pad * 2), height: headerH)
            y += headerStride
            for row in section.rows {
                row.frame = NSRect(x: rowInsetX, y: y, width: rowW, height: rowH)
                row.layoutSubtreeIfNeeded()
                y += rowH
            }
            y += sectionGap
        }

        if let noteLabel = truncatedNoteLabel {
            let noteH = max(DesignTokens.scaledDimension(18), Self.fontLineHeight(noteLabel.font ?? DesignTokens.fontMicro(10)) + 4)
            noteLabel.frame = NSRect(x: pad, y: y, width: max(40, width - pad * 2), height: noteH)
            y += noteH + DesignTokens.scaledDimension(4)
        }

        listDocumentView.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: max(y + DesignTokens.scaledDimension(4), scrollView.bounds.height)
        )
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
    private weak var anchorView: NSView?
    private weak var previousFirstResponder: NSResponder?
    private weak var previousWindow: NSWindow?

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
        close(restoreFocus: false)
        self.anchorView = anchorView
        self.previousFirstResponder = anchorView.window?.firstResponder
        self.previousWindow = anchorView.window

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
        popover.appearance = AppState.shared.resolvedTheme.appearance
        popover.contentViewController = controller
        controller.onPreferredSizeChanged = { [weak self, weak popover] size in
            guard let self, let popover, self.activePopover === popover else { return }
            popover.contentSize = size
        }

        activePopover = popover
        activeController = controller
        (anchorView as? GitStatusChipButton)?.isPopoverExpanded = true

        controller.loadViewIfNeeded()
        let resolvedSize = controller.resolvedPopoverSize(for: anchorView)
        controller.preferredContentSize = resolvedSize
        popover.contentSize = resolvedSize
        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        }

        controller.rebuildKeyViewLoop(assignInitialFocus: true)
    }

    public func close() {
        close(restoreFocus: true)
    }

    private func close(restoreFocus: Bool) {
        let popoverToClose = activePopover
        let anchorChip = anchorView as? GitStatusChipButton
        activePopover = nil
        activeController = nil
        anchorChip?.isPopoverExpanded = false
        if let popoverToClose, popoverToClose.isShown {
            popoverToClose.performClose(nil)
        }
        if restoreFocus {
            restoreFocusAfterClose()
        } else {
            clearFocusTracking()
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closedPopover = notification.object as? NSPopover,
            let activePopover,
            closedPopover !== activePopover
        {
            return
        }
        (anchorView as? GitStatusChipButton)?.isPopoverExpanded = false
        activePopover = nil
        activeController = nil
        restoreFocusAfterClose()
    }

    private func clearFocusTracking() {
        anchorView = nil
        previousFirstResponder = nil
        previousWindow = nil
    }

    private func restoreFocusAfterClose() {
        let anchor = anchorView
        let prevResponder = previousFirstResponder
        let prevWindow = previousWindow
        clearFocusTracking()

        if let anchor, let targetWindow = anchor.window {
            if anchor.acceptsFirstResponder && targetWindow.makeFirstResponder(anchor) {
                return
            }
            if let prevView = prevResponder as? NSView, prevView.window === targetWindow {
                _ = targetWindow.makeFirstResponder(prevView)
                return
            }
            if let prevResponder, prevWindow === targetWindow {
                _ = targetWindow.makeFirstResponder(prevResponder)
                return
            }
            return
        }

        if let prevView = prevResponder as? NSView, let targetWindow = prevView.window {
            _ = targetWindow.makeFirstResponder(prevView)
        }
    }
}

@MainActor
private final class GitChangedFileRowView: GotooFocusableView, TextScaleResponsive {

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

    func applyTextScale() {
        badgeLabel.font = DesignTokens.fontMonoDigits(10, weight: .semibold)
        pathLabel.font = DesignTokens.fontMonoDigits(11)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let padX = DesignTokens.scaledDimension(6)
        let gap = DesignTokens.scaledDimension(4)
        let badgeW = max(DesignTokens.scaledDimension(22), ceil(badgeLabel.intrinsicContentSize.width) + DesignTokens.scaledDimension(6))
        badgeLabel.frame = NSRect(x: padX, y: 0, width: badgeW, height: bounds.height)
        let pathX = padX + badgeW + gap
        pathLabel.frame = NSRect(x: pathX, y: 0, width: max(40, bounds.width - pathX - padX), height: bounds.height)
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
