import AppKit

/// Load failure category for `PluginWebViewHost` so locale switches can re-render built-in copy dynamically.
public enum PluginHostLoadFailureReason: Equatable, Sendable {
    case missingEntryURL
    case schemeResourceFailure(localizedDetail: String?)
    case navigationFailed
}

/// Explicit host lifecycle state for `PluginWebViewHost`.
public enum PluginHostLoadState: Equatable, Sendable {
    case loading(isCrashRecovery: Bool)
    case ready
    case loadFailed(reason: PluginHostLoadFailureReason)
    case crashedRepeatedly
}

/// In-host loading, error, and crash recovery overlay mounted inside `PluginWebViewHost`'s card container.
/// Aligned visually with `PaneLoadStateOverlayView` while honoring narrow right-panel (< 246pt) icon-only chrome
/// and hairline/regular border contrast guardrails.
@MainActor
public final class PluginHostStateOverlayView: NSView {

    public var onReload: (() -> Void)?

    public private(set) var loadState: PluginHostLoadState = .ready
    public private(set) var isCompactNarrow: Bool = false

    private var currentTheme: ResolvedTheme
    private var currentLocale: String

    private let backdropView = BackgroundView(frame: .zero)
    private let cardView = BackgroundView(frame: .zero)
    private let spinner = NSProgressIndicator(frame: .zero)
    private let statusIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 22,
        weight: .medium,
        accessibilityLabel: ""
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .center)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let reloadButton = GotooPillButton(
        title: "",
        symbol: "arrow.clockwise",
        style: .accent,
        compactIconOnly: false,
        tooltip: nil
    )

    public var displayedTitle: String { titleLabel.stringValue }
    public var displayedMessage: String { messageLabel.isHidden ? "" : messageLabel.stringValue }
    public var isReloadButtonCompactIconOnly: Bool { reloadButton.compactIconOnly }

    internal var reloadButtonForTesting: GotooPillButton { reloadButton }
    internal var cardViewForTesting: BackgroundView { cardView }

    public override var isFlipped: Bool { true }

    public init(
        theme: ResolvedTheme = AppState.shared.resolvedTheme,
        locale: String = GotooL10n.currentLocaleIdentifier,
        frame: NSRect = .zero
    ) {
        self.currentTheme = theme
        self.currentLocale = GotooL10n.normalizeLocaleIdentifier(locale)
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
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

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isHidden = true

        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 4
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isSelectable = false
        messageLabel.isEditable = false
        messageLabel.isBezeled = false
        messageLabel.drawsBackground = false
        messageLabel.isHidden = true

        reloadButton.horizontalPadding = 12
        reloadButton.verticalPadding = 4
        reloadButton.target = self
        reloadButton.action = #selector(handleReloadClicked(_:))
        reloadButton.setAccessibilityRole(.button)
        reloadButton.isHidden = true

        for subview: NSView in [spinner, statusIcon, titleLabel, messageLabel, reloadButton] {
            cardView.addSubview(subview)
        }

        applyTypography()
        refreshLocalizedContent()
        applyTheme(currentTheme)
    }

    public func update(state: PluginHostLoadState) {
        loadState = state
        refreshLocalizedContent()
        applyTheme(currentTheme)
        needsLayout = true
    }

    public func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        backdropView.backgroundColor = theme.surfaceBackground
        cardView.backgroundColor = theme.surfaceRaised

        switch loadState {
        case .ready, .loading:
            cardView.borderColor = theme.hairline
            cardView.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            statusIcon.tintColor = theme.accent
        case .loadFailed, .crashedRepeatedly:
            let alertColor = theme.danger
            cardView.borderColor = alertColor.withAlphaComponent(theme.isIncreasedContrast ? 0.7 : 0.35)
            cardView.borderWidth = DesignTokens.strokeRegular
            statusIcon.tintColor = alertColor
        }

        titleLabel.textColor = theme.inkPrimary
        messageLabel.textColor = theme.inkSecondary
        reloadButton.applyTheme()
        needsDisplay = true
    }

    public func applyLocale(_ locale: String) {
        currentLocale = GotooL10n.normalizeLocaleIdentifier(locale)
        refreshLocalizedContent()
        needsLayout = true
    }

    @discardableResult
    public func focusPrimaryAction() -> Bool {
        guard !isHiddenOrHasHiddenAncestor, !reloadButton.isHidden, reloadButton.isEnabled else {
            return false
        }
        return window?.makeFirstResponder(reloadButton) ?? false
    }

    public func triggerReloadForTesting() {
        guard !reloadButton.isHidden, reloadButton.isEnabled else { return }
        onReload?()
    }

    @objc private func handleReloadClicked(_ sender: NSButton) {
        onReload?()
    }

    private func localized(_ key: String) -> String {
        GotooL10n.text(key, localeIdentifier: currentLocale)
    }

    private func applyTypography() {
        let scale = DesignTokens.typography(for: .compact)
        titleLabel.font = scale.panelTitleFont
        messageLabel.font = scale.bodyFont
        reloadButton.font = scale.controlMediumFont
    }

    private func refreshLocalizedContent() {
        let reloadTitle = localized("plugin.host.action.reload")
        let reloadTooltip = localized("plugin.host.action.reloadTooltip")
        reloadButton.title = reloadTitle
        reloadButton.toolTip = reloadTooltip
        reloadButton.setAccessibilityLabel(reloadTooltip)

        switch loadState {
        case .ready:
            isHidden = true
            backdropView.isHidden = true
            cardView.isHidden = true
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.isHidden = true
            titleLabel.stringValue = ""
            titleLabel.isHidden = true
            messageLabel.stringValue = ""
            messageLabel.isHidden = true
            reloadButton.isHidden = true
            setAccessibilityLabel("")

        case .loading(let isCrashRecovery):
            let loadingTitle = localized(
                isCrashRecovery ? "plugin.host.loading.recoveringTitle" : "plugin.host.loading.title"
            )
            isHidden = false
            backdropView.isHidden = false
            cardView.isHidden = false
            spinner.isHidden = false
            spinner.startAnimation(nil)
            statusIcon.isHidden = true
            titleLabel.stringValue = loadingTitle
            titleLabel.isHidden = false
            messageLabel.stringValue = ""
            messageLabel.isHidden = true
            reloadButton.isHidden = true
            setAccessibilityLabel(loadingTitle)

        case .loadFailed(let reason):
            let title = localized("plugin.host.error.title")
            let message: String
            switch reason {
            case .missingEntryURL:
                message = localized("plugin.host.error.missingEntry.message")
            case .schemeResourceFailure(let detail):
                if let detail, !detail.isEmpty {
                    message = detail
                } else {
                    message = localized("plugin.host.error.loadFailed.message")
                }
            case .navigationFailed:
                message = localized("plugin.host.error.loadFailed.message")
            }
            isHidden = false
            backdropView.isHidden = false
            cardView.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.symbolName = "exclamationmark.triangle.fill"
            statusIcon.pointSize = 22
            statusIcon.accessibilityLabel = title
            statusIcon.setAccessibilityLabel(title)
            statusIcon.isHidden = false
            titleLabel.stringValue = title
            titleLabel.isHidden = false
            messageLabel.stringValue = message
            messageLabel.isHidden = message.isEmpty
            reloadButton.isHidden = false
            setAccessibilityLabel(message.isEmpty ? title : "\(title) — \(message)")

        case .crashedRepeatedly:
            let title = localized("plugin.host.crash.title")
            let message = localized("plugin.host.crash.message")
            isHidden = false
            backdropView.isHidden = false
            cardView.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.symbolName = "exclamationmark.triangle.fill"
            statusIcon.pointSize = 22
            statusIcon.accessibilityLabel = title
            statusIcon.setAccessibilityLabel(title)
            statusIcon.isHidden = false
            titleLabel.stringValue = title
            titleLabel.isHidden = false
            messageLabel.stringValue = message
            messageLabel.isHidden = message.isEmpty
            reloadButton.isHidden = false
            setAccessibilityLabel("\(title) — \(message)")
        }
    }

    public override func layout() {
        super.layout()

        let narrow = bounds.width > 0 && bounds.width < DesignTokens.previewCompactIconOnlyThreshold
        if narrow != isCompactNarrow || reloadButton.compactIconOnly != narrow {
            isCompactNarrow = narrow
            reloadButton.compactIconOnly = narrow
            reloadButton.horizontalPadding = narrow ? 8 : 12
        }

        guard !isHidden, loadState != .ready else { return }

        backdropView.frame = bounds

        switch loadState {
        case .ready:
            break
        case .loading:
            layoutLoadingCard(isCompactNarrow: narrow)
        case .loadFailed, .crashedRepeatedly:
            layoutAlertCard(isCompactNarrow: narrow)
        }
    }

    private func layoutLoadingCard(isCompactNarrow: Bool) {
        let outerInsetX: CGFloat = isCompactNarrow ? 12 : 16
        let availableW = max(0, bounds.width - outerInsetX * 2)
        let cardW = min(300, availableW)
        let padX: CGFloat = isCompactNarrow ? 14 : 20
        let padY: CGFloat = isCompactNarrow ? 16 : 18
        let innerW = max(0, cardW - padX * 2)

        let spinnerSide: CGFloat = 18
        let titleH: CGFloat = 22
        let gap: CGFloat = 10
        let cardH = padY + spinnerSide + gap + titleH + padY

        let cardX = floor((bounds.width - cardW) / 2)
        let cardY = max(8, floor((bounds.height - cardH) / 2))
        cardView.frame = NSRect(x: max(0, cardX), y: cardY, width: cardW, height: cardH)

        spinner.frame = NSRect(
            x: floor((cardW - spinnerSide) / 2),
            y: padY,
            width: spinnerSide,
            height: spinnerSide
        )
        titleLabel.frame = NSRect(
            x: padX,
            y: padY + spinnerSide + gap,
            width: innerW,
            height: titleH
        )
    }

    private func layoutAlertCard(isCompactNarrow: Bool) {
        let outerInsetX: CGFloat = isCompactNarrow ? 12 : 16
        let availableW = max(0, bounds.width - outerInsetX * 2)
        let cardW = min(320, availableW)
        let padX: CGFloat = isCompactNarrow ? 14 : 20
        let padY: CGFloat = isCompactNarrow ? 16 : 18
        let innerW = max(0, cardW - padX * 2)

        let iconSide: CGFloat = 26
        let titleH: CGFloat = 22
        var messageH: CGFloat = 0
        if !messageLabel.isHidden, innerW > 0 {
            let measured = messageLabel.sizeThatFits(NSSize(width: innerW, height: 140))
            messageH = min(110, max(18, ceil(measured.height)))
        }

        let buttonH: CGFloat = 28
        let rawButtonW = ceil(reloadButton.intrinsicContentSize.width)
        let buttonW = min(innerW, isCompactNarrow ? max(DesignTokens.minPointerTarget, rawButtonW) : max(78, rawButtonW))

        var y = padY
        let iconY = y
        y += iconSide + 8
        let titleY = y
        y += titleH
        let messageY = y + 6
        if messageH > 0 {
            y += 6 + messageH
        }
        let buttonY = y + 14
        y += 14 + buttonH
        let cardH = y + padY

        let cardX = floor((bounds.width - cardW) / 2)
        let cardY = max(8, floor((bounds.height - cardH) / 2))
        cardView.frame = NSRect(x: max(0, cardX), y: cardY, width: cardW, height: cardH)

        statusIcon.frame = NSRect(
            x: floor((cardW - iconSide) / 2),
            y: iconY,
            width: iconSide,
            height: iconSide
        )
        titleLabel.frame = NSRect(x: padX, y: titleY, width: innerW, height: titleH)
        if messageH > 0 {
            messageLabel.frame = NSRect(x: padX, y: messageY, width: innerW, height: messageH)
        } else {
            messageLabel.frame = .zero
        }
        reloadButton.frame = NSRect(
            x: floor((cardW - buttonW) / 2),
            y: buttonY,
            width: buttonW,
            height: buttonH
        )
    }
}
