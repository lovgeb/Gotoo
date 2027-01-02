import AppKit

/// 统一窗格加载与错误恢复浮层：
/// - 当目录为空（或切换新目录）时以全窗格态覆盖底层 5 种视图模式，避免回退显示“此文件夹为空/空目录”。
/// - 当已有已加载条目且刷新/重试失败（或正在刷新）时，以非破坏性顶部横幅展示状态并保留下方内容可交互。
@MainActor
public final class PaneLoadStateOverlayView: NSView, TextScaleResponsive {

    public enum PresentationStyle: Equatable, Sendable {
        case hidden
        case fullPaneLoading
        case topLoadingBanner
        case fullPaneError
        case topErrorBanner
    }

    public var onAction: ((PaneLoadAction) -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    private static let topBannerInsetX: CGFloat = 10
    private static let topBannerInsetY: CGFloat = 8
    private static let minTopLoadingBannerCardHeight: CGFloat = 34

    private struct TopErrorBannerLayoutMetrics {
        let insetX: CGFloat
        let insetY: CGFloat
        let bannerW: CGFloat
        let bannerH: CGFloat
        let buttonH: CGFloat
        let buttonGapX: CGFloat
        let buttonGapY: CGFloat
        let topRowH: CGFloat
        let textH: CGFloat
        let fitsSingleLine: Bool
        let buttonSizes: [(button: GotooPillButton, width: CGFloat)]
        let buttonRows: [[(button: GotooPillButton, width: CGFloat)]]
    }

    public private(set) var loadState: PaneLoadState = .idle
    public private(set) var hasEntries: Bool = false
    public private(set) var presentationStyle: PresentationStyle = .hidden
    public private(set) var typographyTier: TypographyTier = .standard
    public private(set) var showsKeyboardFocusRing: Bool = false

    public var isFullPaneOverlay: Bool {
        presentationStyle == .fullPaneLoading || presentationStyle == .fullPaneError
    }

    public var isKeyboardFocused: Bool {
        showsKeyboardFocusRing
            && acceptsFirstResponder
            && window?.isKeyWindow == true
            && window?.firstResponder === self
    }

    private var hasFocusableActionButton: Bool {
        actionButtons.contains(where: { !$0.isHidden && $0.isEnabled })
    }

    private let backdropView = BackgroundView(frame: .zero)
    private let cardView = BackgroundView(frame: .zero)
    private let spinner = NSProgressIndicator(frame: .zero)
    private let statusIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 22,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("paneLoadOverlay.failedA11y", defaultValue: "Load Failed")
    )
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let bannerMessageLabel = NSTextField(wrappingLabelWithString: "")

    private var actionItems: [PaneLoadAction] = []
    private var actionButtons: [GotooPillButton] = []

    public var displayedTitle: String {
        switch loadState {
        case .idle:
            return ""
        case .loading(_, let message):
            return message
        case .failed(_, let title, _, _):
            return title
        }
    }

    public var displayedMessage: String {
        switch loadState {
        case .idle:
            return ""
        case .loading(_, let message):
            return message
        case .failed(_, _, let message, _):
            return message
        }
    }

    public var displayedActions: [PaneLoadAction] {
        actionItems
    }

    public var visibleActionButtons: [GotooPillButton] {
        actionButtons.filter { !$0.isHidden }
    }

    public func actionButton(for action: PaneLoadAction) -> GotooPillButton? {
        guard let idx = actionItems.firstIndex(of: action), actionButtons.indices.contains(idx) else {
            return nil
        }
        return actionButtons[idx]
    }

    public override var isFlipped: Bool { true }

    public override var acceptsFirstResponder: Bool {
        isFullPaneOverlay && !isHiddenOrHasHiddenAncestor && !hasFocusableActionButton
    }

    public override var canBecomeKeyView: Bool {
        isFullPaneOverlay && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && !hasFocusableActionButton
    }

    public override var focusRingMaskBounds: NSRect {
        guard isKeyboardFocused, !cardView.isHidden, cardView.frame.width > 0, cardView.frame.height > 0 else {
            return .zero
        }
        return cardView.frame
    }

    public override func drawFocusRingMask() {
        let maskRect = focusRingMaskBounds
        guard !maskRect.isEmpty else { return }
        let radius = max(0, cardView.cornerRadius)
        if radius > 0 {
            NSBezierPath(roundedRect: maskRect, xRadius: radius, yRadius: radius).fill()
        } else {
            maskRect.fill()
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocused?()
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            applyTheme(assumeFirstResponder: true)
            noteFocusRingMaskChanged()
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            applyTheme()
            noteFocusRingMaskChanged()
        }
        return resigned
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        clipsToBounds = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        backdropView.cornerRadius = 0
        backdropView.isHidden = true
        addSubview(backdropView)

        cardView.cornerRadius = DesignTokens.radiusCard
        cardView.isHidden = true
        addSubview(cardView)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true

        statusIcon.isHidden = true

        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.isSelectable = false
        titleLabel.isEditable = false
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.isHidden = true

        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 0
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isSelectable = false
        messageLabel.isEditable = false
        messageLabel.isBezeled = false
        messageLabel.drawsBackground = false
        messageLabel.isHidden = true

        bannerMessageLabel.alignment = .left
        bannerMessageLabel.maximumNumberOfLines = 0
        bannerMessageLabel.lineBreakMode = .byWordWrapping
        bannerMessageLabel.isSelectable = false
        bannerMessageLabel.isEditable = false
        bannerMessageLabel.isBezeled = false
        bannerMessageLabel.drawsBackground = false
        bannerMessageLabel.isHidden = true

        for v: NSView in [spinner, statusIcon, titleLabel, messageLabel, bannerMessageLabel] {
            cardView.addSubview(v)
        }

        applyTypography()
        applyTheme()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, presentationStyle != .hidden else { return nil }
        let local = convert(point, from: superview)
        switch presentationStyle {
        case .hidden:
            return nil
        case .topLoadingBanner, .topErrorBanner:
            guard cardView.frame.contains(local) else { return nil }
            return super.hitTest(point)
        case .fullPaneLoading, .fullPaneError:
            guard bounds.contains(local) else { return nil }
            return super.hitTest(point)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            applyTheme()
            noteFocusRingMaskChanged()
        }
        onFocused?()
        super.mouseDown(with: event)
    }

    public func update(state: PaneLoadState, hasEntries: Bool) {
        let previousState = loadState
        let previousStyle = presentationStyle
        let wasFullPaneOverlay = isFullPaneOverlay
        let nextStyle = Self.resolvePresentationStyle(state: state, hasEntries: hasEntries)
        let stateOrStyleChanged = (previousState != state || previousStyle != nextStyle)
        let actionsChanged: Bool
        let nextActions: [PaneLoadAction]
        if case .failed(_, _, _, let actions) = state {
            nextActions = actions
            actionsChanged = (actions != actionItems)
        } else {
            nextActions = []
            actionsChanged = !actionItems.isEmpty
        }

        loadState = state
        self.hasEntries = hasEntries
        presentationStyle = nextStyle

        if actionsChanged {
            rebuildActionButtons(nextActions)
        }

        switch nextStyle {
        case .hidden:
            isHidden = true
            backdropView.isHidden = true
            cardView.isHidden = true
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.isHidden = true
            titleLabel.isHidden = true
            messageLabel.isHidden = true
            bannerMessageLabel.isHidden = true
            setAccessibilityLabel("")

        case .fullPaneLoading:
            isHidden = false
            backdropView.isHidden = false
            cardView.isHidden = false
            spinner.isHidden = false
            spinner.startAnimation(nil)
            statusIcon.isHidden = true
            titleLabel.stringValue = displayedMessage
            titleLabel.isHidden = false
            messageLabel.isHidden = true
            bannerMessageLabel.isHidden = true
            setAccessibilityLabel(displayedMessage)

        case .topLoadingBanner:
            isHidden = false
            backdropView.isHidden = true
            cardView.isHidden = false
            spinner.isHidden = false
            spinner.startAnimation(nil)
            statusIcon.isHidden = true
            titleLabel.isHidden = true
            messageLabel.isHidden = true
            bannerMessageLabel.stringValue = displayedMessage
            bannerMessageLabel.isHidden = false
            setAccessibilityLabel(displayedMessage)

        case .fullPaneError:
            isHidden = false
            backdropView.isHidden = false
            cardView.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.symbolName = symbolName(for: state)
            statusIcon.pointSize = 22
            statusIcon.isHidden = false
            titleLabel.stringValue = displayedTitle
            titleLabel.isHidden = false
            messageLabel.stringValue = displayedMessage
            messageLabel.isHidden = displayedMessage.isEmpty
            bannerMessageLabel.isHidden = true
            setAccessibilityLabel("\(displayedTitle)：\(displayedMessage)")

        case .topErrorBanner:
            isHidden = false
            backdropView.isHidden = true
            cardView.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.symbolName = symbolName(for: state)
            statusIcon.pointSize = 14
            statusIcon.isHidden = false
            titleLabel.isHidden = true
            messageLabel.isHidden = true
            let summary = displayedMessage.isEmpty ? displayedTitle : "\(displayedTitle)：\(displayedMessage)"
            bannerMessageLabel.stringValue = summary
            bannerMessageLabel.isHidden = false
            setAccessibilityLabel(summary)
        }

        if !acceptsFirstResponder {
            showsKeyboardFocusRing = false
        }

        updateKeyViewChain()
        applyTheme()
        noteFocusRingMaskChanged()
        needsLayout = true

        if stateOrStyleChanged {
            announceTransition(from: previousStyle, to: nextStyle)
        }

        if wasFullPaneOverlay != isFullPaneOverlay || actionsChanged {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    private func announceTransition(from previousStyle: PresentationStyle, to nextStyle: PresentationStyle) {
        switch nextStyle {
        case .fullPaneError, .topErrorBanner:
            let summary = displayedMessage.isEmpty ? displayedTitle : "\(displayedTitle)：\(displayedMessage)"
            announcementService.announce(
                summary,
                priority: .high,
                channel: .paneLoadState,
                element: self
            )
        case .fullPaneLoading, .topLoadingBanner:
            announcementService.announce(
                displayedMessage,
                priority: .low,
                channel: .paneLoadState,
                element: self
            )
        case .hidden:
            announcementService.cancelPending(for: .paneLoadState)
            if previousStyle != .hidden {
                let recovered = GotooL10n.text("paneLoadState.announce.recovered", defaultValue: "Content loaded")
                announcementService.announce(
                    recovered,
                    priority: .medium,
                    channel: .paneLoadState,
                    element: self
                )
            }
        }
    }

    public static func resolvePresentationStyle(state: PaneLoadState, hasEntries: Bool) -> PresentationStyle {
        switch state {
        case .idle:
            return .hidden
        case .loading:
            return hasEntries ? .topLoadingBanner : .fullPaneLoading
        case .failed(let source, _, _, _):
            if case .localFlatView = source {
                return .topErrorBanner
            }
            return hasEntries ? .topErrorBanner : .fullPaneError
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTypography()
        needsLayout = true
        superview?.needsLayout = true
    }

    public func applyTextScale() {
        applyTypography()
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    public func preferredTopBannerHeight(forWidth width: CGFloat) -> CGFloat {
        switch presentationStyle {
        case .hidden, .fullPaneLoading, .fullPaneError:
            return 0
        case .topLoadingBanner:
            return topLoadingBannerCardHeight(forWidth: width) + Self.topBannerInsetY * 2
        case .topErrorBanner:
            let metrics = topErrorBannerMetrics(forWidth: width)
            return metrics.bannerH + metrics.insetY * 2
        }
    }

    public func refreshWindowFocusState() {
        applyTheme()
        noteFocusRingMaskChanged()
    }

    public func applyTheme() {
        applyTheme(assumeFirstResponder: false)
    }

    private func applyTheme(assumeFirstResponder: Bool) {
        let theme = AppState.shared.resolvedTheme
        let focused =
            showsKeyboardFocusRing
            && acceptsFirstResponder
            && window?.isKeyWindow == true
            && (assumeFirstResponder || window?.firstResponder === self)
        backdropView.backgroundColor = theme.canvasBackground
        cardView.backgroundColor = theme.surfaceRaised
        switch presentationStyle {
        case .fullPaneError, .topErrorBanner:
            let accentColor = errorTintColor(for: loadState, theme: theme)
            cardView.borderColor = focused ? theme.accent : accentColor.withAlphaComponent(0.35)
            cardView.borderWidth = focused ? 1.5 : DesignTokens.strokeRegular
            statusIcon.tintColor = accentColor
        default:
            cardView.borderColor = focused ? theme.accent : theme.hairline
            cardView.borderWidth = focused ? 1.5 : DesignTokens.strokeHairline
            statusIcon.tintColor = theme.accent
        }
        titleLabel.textColor = theme.inkPrimary
        messageLabel.textColor = theme.inkSecondary
        bannerMessageLabel.textColor = theme.inkPrimary
        for btn in actionButtons {
            btn.applyTheme()
        }
        needsDisplay = true
    }

    internal var cardViewForTesting: BackgroundView { cardView }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var messageLabelForTesting: NSTextField { messageLabel }
    internal var bannerMessageLabelForTesting: NSTextField { bannerMessageLabel }

    public func triggerActionForTesting(_ action: PaneLoadAction) {
        guard actionItems.contains(action) else { return }
        onFocused?()
        onAction?(action)
    }

    private func symbolName(for state: PaneLoadState) -> String {
        guard case .failed(let source, _, _, _) = state else {
            return "exclamationmark.triangle.fill"
        }
        switch source {
        case .localDirectory(let error):
            return error.symbolName
        case .localFlatView:
            return "exclamationmark.triangle.fill"
        case .cloudDirectory, .cloudSearch:
            return "icloud.slash"
        case .webdav, .sftp, .ftp, .s3, .remoteSearch:
            return "externaldrive.badge.exclamationmark"
        case .archiveDirectory, .archiveSearch:
            return "doc.zipper"
        }
    }

    private func errorTintColor(for state: PaneLoadState, theme: ResolvedTheme) -> NSColor {
        guard case .failed(let source, _, _, _) = state else {
            return theme.danger
        }
        switch source {
        case .localDirectory(let error):
            switch error {
            case .permissionDenied, .volumeUnavailable:
                return theme.warning
            case .sshHostKeyMismatch(_, let info):
                return info.isUnknownHostKey ? theme.warning : theme.danger
            case .notFound, .notADirectory, .readFailed:
                return theme.danger
            }
        case .localFlatView:
            return theme.warning
        case .cloudDirectory, .cloudSearch, .webdav, .sftp, .ftp, .s3, .remoteSearch, .archiveDirectory, .archiveSearch:
            return theme.danger
        }
    }

    private func applyTypography() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.panelTitleFont
        messageLabel.font = scale.bodyFont
        bannerMessageLabel.font = scale.controlFont
        for btn in actionButtons {
            btn.font = scale.controlMediumFont
            btn.invalidateIntrinsicContentSize()
        }
    }

    private func measuredTextHeight(for label: NSTextField, width: CGFloat) -> CGFloat {
        let safeWidth = max(40, width)
        let font = label.font ?? DesignTokens.typography(for: typographyTier).bodyFont
        let singleLineH = ceil(font.ascender - font.descender + font.leading)
        guard !label.stringValue.isEmpty else {
            return max(18, singleLineH)
        }
        let measured = label.sizeThatFits(NSSize(width: safeWidth, height: .greatestFiniteMagnitude))
        return max(singleLineH, ceil(measured.height))
    }

    private func topLoadingBannerCardHeight(forWidth width: CGFloat) -> CGFloat {
        let insetX = Self.topBannerInsetX
        let bannerW = max(120, width - insetX * 2)
        let textW = max(40, bannerW - 46)
        let textH = measuredTextHeight(for: bannerMessageLabel, width: textW)
        return max(Self.minTopLoadingBannerCardHeight, ceil(textH + 12))
    }

    @discardableResult
    public func focusPrimaryAction() -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        if let primaryButton = actionButtons.first(where: { !$0.isHidden && $0.isEnabled }) {
            return window?.makeFirstResponder(primaryButton) ?? false
        }
        if isFullPaneOverlay {
            return window?.makeFirstResponder(self) ?? false
        }
        return false
    }

    private func rebuildActionButtons(_ actions: [PaneLoadAction]) {
        for btn in actionButtons {
            btn.nextKeyView = nil
            btn.removeFromSuperview()
        }
        actionButtons.removeAll()
        actionItems = actions

        let scale = DesignTokens.typography(for: typographyTier)
        for (idx, action) in actions.enumerated() {
            let btn = GotooPillButton(
                title: action.defaultTitle,
                symbol: action.symbolName,
                style: idx == 0 ? .accent : .neutral,
                tooltip: action.defaultTooltip
            )
            btn.font = scale.controlMediumFont
            btn.horizontalPadding = 10
            btn.verticalPadding = 4
            btn.tag = idx
            btn.target = self
            btn.action = #selector(handleActionButtonClicked(_:))
            btn.setAccessibilityRole(.button)
            btn.setAccessibilityLabel(action.accessibilityLabel)
            cardView.addSubview(btn)
            actionButtons.append(btn)
        }
        updateKeyViewChain()
    }

    private func updateKeyViewChain() {
        for btn in actionButtons {
            btn.nextKeyView = nil
        }
        guard !isHidden, presentationStyle == .fullPaneError || presentationStyle == .topErrorBanner else {
            return
        }
        let buttons = visibleActionButtons
        for idx in buttons.indices {
            let next = idx + 1 < buttons.count ? buttons[idx + 1] : buttons.first
            buttons[idx].nextKeyView = next
        }
    }

    @objc private func handleActionButtonClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard actionItems.indices.contains(idx) else { return }
        onFocused?()
        onAction?(actionItems[idx])
    }

    public override func layout() {
        super.layout()
        guard !isHidden, presentationStyle != .hidden else {
            noteFocusRingMaskChanged()
            return
        }

        backdropView.frame = bounds

        switch presentationStyle {
        case .hidden:
            break
        case .fullPaneLoading:
            layoutFullPaneLoading()
        case .topLoadingBanner:
            layoutTopLoadingBanner()
        case .fullPaneError:
            layoutFullPaneError()
        case .topErrorBanner:
            layoutTopErrorBanner()
        }
        noteFocusRingMaskChanged()
    }

    private func layoutFullPaneLoading() {
        cardView.cornerRadius = DesignTokens.radiusCard
        let maxCardW = max(340, ceil(340 * DesignTokens.activeTextScale * 0.75))
        let cardW = min(maxCardW, max(180, bounds.width - 32))
        let padX: CGFloat = 20
        let padY: CGFloat = 18
        let spinnerSide: CGFloat = 18
        let titleW = max(40, cardW - padX * 2)
        let titleH = max(22, measuredTextHeight(for: titleLabel, width: titleW))
        let gap: CGFloat = 10
        let cardH = padY + spinnerSide + gap + titleH + padY

        let cardX = floor((bounds.width - cardW) / 2)
        let cardY = floor((bounds.height - cardH) / 2)
        cardView.frame = NSRect(x: cardX, y: max(8, cardY), width: cardW, height: cardH)

        spinner.frame = NSRect(
            x: floor((cardW - spinnerSide) / 2),
            y: padY,
            width: spinnerSide,
            height: spinnerSide
        )
        titleLabel.frame = NSRect(
            x: padX,
            y: padY + spinnerSide + gap,
            width: titleW,
            height: titleH
        )
    }

    private func layoutTopLoadingBanner() {
        cardView.cornerRadius = DesignTokens.radiusPanel
        let insetX = Self.topBannerInsetX
        let insetY = Self.topBannerInsetY
        let bannerW = max(120, bounds.width - insetX * 2)
        let textW = max(40, bannerW - 46)
        let textH = measuredTextHeight(for: bannerMessageLabel, width: textW)
        let bannerH = max(Self.minTopLoadingBannerCardHeight, ceil(textH + 12))
        cardView.frame = NSRect(x: insetX, y: insetY, width: bannerW, height: bannerH)

        let spinnerSide: CGFloat = 14
        spinner.frame = NSRect(
            x: 12,
            y: floor((bannerH - spinnerSide) / 2),
            width: spinnerSide,
            height: spinnerSide
        )
        let labelY = max(4, floor((bannerH - textH) / 2))
        bannerMessageLabel.frame = NSRect(
            x: 34,
            y: labelY,
            width: textW,
            height: textH
        )
    }

    private func layoutFullPaneError() {
        cardView.cornerRadius = DesignTokens.radiusCard
        let maxCardW = max(420, ceil(420 * DesignTokens.activeTextScale * 0.7))
        let cardW = min(maxCardW, max(220, bounds.width - 32))
        let padX: CGFloat = 22
        let padY: CGFloat = 20
        let innerW = max(120, cardW - padX * 2)

        let iconSide: CGFloat = 28
        let titleH = max(22, measuredTextHeight(for: titleLabel, width: innerW))
        var messageH: CGFloat = 0
        if !messageLabel.isHidden {
            messageH = max(18, measuredTextHeight(for: messageLabel, width: innerW))
        }

        let buttonH = max(28, actionButtons.map { ceil($0.intrinsicContentSize.height) }.max() ?? 28)
        let buttonGapX: CGFloat = 8
        let buttonGapY: CGFloat = 8
        let buttonRows = computeButtonRows(maxWidth: innerW, gapX: buttonGapX)
        let buttonsBlockH: CGFloat =
            buttonRows.isEmpty
            ? 0
            : CGFloat(buttonRows.count) * buttonH + CGFloat(max(0, buttonRows.count - 1)) * buttonGapY

        var y = padY
        let iconY = y
        y += iconSide + 10
        let titleY = y
        y += titleH
        let messageY = y + 6
        if messageH > 0 {
            y += 6 + messageH
        }
        let buttonsY = y + 14
        if buttonsBlockH > 0 {
            y += 14 + buttonsBlockH
        }
        let cardH = y + padY

        let cardX = floor((bounds.width - cardW) / 2)
        let cardY = floor((bounds.height - cardH) / 2)
        cardView.frame = NSRect(x: cardX, y: max(8, cardY), width: cardW, height: cardH)

        statusIcon.frame = NSRect(x: floor((cardW - iconSide) / 2), y: iconY, width: iconSide, height: iconSide)
        titleLabel.frame = NSRect(x: padX, y: titleY, width: innerW, height: titleH)
        if messageH > 0 {
            messageLabel.frame = NSRect(x: padX, y: messageY, width: innerW, height: messageH)
        } else {
            messageLabel.frame = .zero
        }

        var rowY = buttonsY
        for row in buttonRows {
            let rowWidth = row.reduce(CGFloat(0)) { $0 + $1.width } + CGFloat(max(0, row.count - 1)) * buttonGapX
            var x = floor((cardW - rowWidth) / 2)
            for item in row {
                item.button.frame = NSRect(x: x, y: rowY, width: item.width, height: buttonH)
                x += item.width + buttonGapX
            }
            rowY += buttonH + buttonGapY
        }
    }

    private func topErrorBannerMetrics(forWidth width: CGFloat) -> TopErrorBannerLayoutMetrics {
        let insetX = Self.topBannerInsetX
        let insetY = Self.topBannerInsetY
        let bannerW = max(160, width - insetX * 2)
        let buttonH = max(
            DesignTokens.minPointerTarget,
            actionButtons.map { ceil($0.intrinsicContentSize.height) }.max() ?? DesignTokens.minPointerTarget
        )
        let buttonGapX: CGFloat = 6
        let buttonGapY: CGFloat = 6
        let maxButtonW = max(150, bannerW - 44)
        let buttonSizes: [(button: GotooPillButton, width: CGFloat)] = actionButtons.map { btn in
            let w = min(maxButtonW, max(64, ceil(btn.intrinsicContentSize.width)))
            return (btn, w)
        }
        let totalButtonsW =
            buttonSizes.reduce(CGFloat(0)) { $0 + $1.width }
            + CGFloat(max(0, buttonSizes.count - 1)) * buttonGapX

        let font = bannerMessageLabel.font ?? DesignTokens.typography(for: typographyTier).controlFont
        let oneLineH = ceil(font.ascender - font.descender + font.leading)
        let singleLineMinTextW = max(120, ceil(font.pointSize * 10))
        let availableSingleLineTextW = bannerW - 44 - totalButtonsW - 12
        let singleLineTextH = measuredTextHeight(for: bannerMessageLabel, width: max(40, availableSingleLineTextW))
        let fitsSingleLine = availableSingleLineTextW >= singleLineMinTextW && singleLineTextH <= oneLineH * 1.4

        let topRowH: CGFloat
        let textH: CGFloat
        let bannerH: CGFloat
        let buttonRows: [[(button: GotooPillButton, width: CGFloat)]]
        if fitsSingleLine {
            textH = singleLineTextH
            bannerH = max(38, max(ceil(singleLineTextH + 12), buttonH + 14))
            topRowH = bannerH
            buttonRows = buttonSizes.isEmpty ? [] : [buttonSizes]
        } else {
            let multiLineTextW = max(40, bannerW - 44)
            textH = measuredTextHeight(for: bannerMessageLabel, width: multiLineTextW)
            topRowH = max(28, ceil(textH + 8))
            buttonRows = computeBannerButtonRows(buttonSizes: buttonSizes, maxWidth: max(64, bannerW - 44), gapX: buttonGapX)
            let buttonsBlockH: CGFloat =
                buttonRows.isEmpty
                ? 0
                : CGFloat(buttonRows.count) * buttonH + CGFloat(max(0, buttonRows.count - 1)) * buttonGapY
            let bottomRowH: CGFloat = buttonRows.isEmpty ? 0 : (buttonsBlockH + 10)
            bannerH = topRowH + bottomRowH + 4
        }

        return TopErrorBannerLayoutMetrics(
            insetX: insetX,
            insetY: insetY,
            bannerW: bannerW,
            bannerH: bannerH,
            buttonH: buttonH,
            buttonGapX: buttonGapX,
            buttonGapY: buttonGapY,
            topRowH: topRowH,
            textH: textH,
            fitsSingleLine: fitsSingleLine,
            buttonSizes: buttonSizes,
            buttonRows: buttonRows
        )
    }

    private func computeBannerButtonRows(
        buttonSizes: [(button: GotooPillButton, width: CGFloat)],
        maxWidth: CGFloat,
        gapX: CGFloat
    ) -> [[(button: GotooPillButton, width: CGFloat)]] {
        var rows: [[(button: GotooPillButton, width: CGFloat)]] = []
        var currentRow: [(button: GotooPillButton, width: CGFloat)] = []
        var currentWidth: CGFloat = 0

        for item in buttonSizes {
            let clampedW = min(maxWidth, item.width)
            let nextWidth = currentRow.isEmpty ? clampedW : (currentWidth + gapX + clampedW)
            if !currentRow.isEmpty && nextWidth > maxWidth {
                rows.append(currentRow)
                currentRow = [(item.button, clampedW)]
                currentWidth = clampedW
            } else {
                currentRow.append((item.button, clampedW))
                currentWidth = nextWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    private func layoutTopErrorBanner() {
        cardView.cornerRadius = DesignTokens.radiusPanel
        let metrics = topErrorBannerMetrics(forWidth: bounds.width)
        let bannerW = metrics.bannerW
        let bannerH = metrics.bannerH
        let buttonH = metrics.buttonH
        let buttonGapX = metrics.buttonGapX
        let buttonGapY = metrics.buttonGapY
        let buttonSizes = metrics.buttonSizes

        cardView.frame = NSRect(x: metrics.insetX, y: metrics.insetY, width: bannerW, height: bannerH)

        if metrics.fitsSingleLine {
            statusIcon.frame = NSRect(x: 10, y: 0, width: 18, height: bannerH)
            var rightX = bannerW - 10
            for item in buttonSizes.reversed() {
                rightX -= item.width
                item.button.frame = NSRect(
                    x: rightX,
                    y: floor((bannerH - buttonH) / 2),
                    width: item.width,
                    height: buttonH
                )
                rightX -= buttonGapX
            }
            let textW = max(40, rightX - 34)
            let labelY = max(4, floor((bannerH - metrics.textH) / 2))
            bannerMessageLabel.frame = NSRect(x: 34, y: labelY, width: textW, height: metrics.textH)
        } else {
            let topRowH = metrics.topRowH
            statusIcon.frame = NSRect(x: 10, y: 4, width: 18, height: topRowH)
            let labelY = max(4, 4 + floor((topRowH - metrics.textH) / 2))
            bannerMessageLabel.frame = NSRect(x: 34, y: labelY, width: max(40, bannerW - 44), height: metrics.textH)
            var rowY = topRowH + 6
            for row in metrics.buttonRows {
                var x: CGFloat = 34
                for item in row {
                    item.button.frame = NSRect(x: x, y: rowY, width: item.width, height: buttonH)
                    x += item.width + buttonGapX
                }
                rowY += buttonH + buttonGapY
            }
        }
    }

    private func computeButtonRows(
        maxWidth: CGFloat,
        gapX: CGFloat
    ) -> [[(button: GotooPillButton, width: CGFloat)]] {
        var rows: [[(button: GotooPillButton, width: CGFloat)]] = []
        var currentRow: [(button: GotooPillButton, width: CGFloat)] = []
        var currentWidth: CGFloat = 0

        for btn in actionButtons {
            let w = min(maxWidth, max(78, ceil(btn.intrinsicContentSize.width)))
            let nextWidth = currentRow.isEmpty ? w : (currentWidth + gapX + w)
            if !currentRow.isEmpty && nextWidth > maxWidth {
                rows.append(currentRow)
                currentRow = [(btn, w)]
                currentWidth = w
            } else {
                currentRow.append((btn, w))
                currentWidth = nextWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }
}
