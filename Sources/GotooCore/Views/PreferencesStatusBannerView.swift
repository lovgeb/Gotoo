import AppKit

/// Reusable inline status banner displayed inside `PreferencesWindowController`
/// below `headerHairline` and above `bodyScroll` / `shortcutsScroll`.
@MainActor
public final class PreferencesStatusBannerView: NSView, GotooThemeable, TextScaleResponsive {

    public var onDismiss: (() -> Void)?

    public private(set) var currentMessage: String = ""
    public private(set) var currentSeverity: StatusSeverity = .info

    public var currentBorderWidth: CGFloat { backgroundView.borderWidth }
    public var dismissButtonForTesting: GotooPillButton { dismissButton }
    public var messageLabelForTesting: NSTextField { messageLabel }

    private let backgroundView = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(
        symbol: "info.circle.fill",
        pointSize: 12,
        weight: .medium
    )
    private let messageLabel: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.font = DesignTokens.fontSmall(11.5)
        return label
    }()
    private let dismissButton: GotooPillButton = {
        let btn = GotooPillButton(
            title: "",
            symbol: "xmark",
            style: .ghost,
            compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.statusBanner.dismiss", defaultValue: "Dismiss")
        )
        btn.controlSize = .mini
        btn.identifier = NSUserInterfaceItemIdentifier("prefs.statusBanner.dismiss")
        btn.setAccessibilityLabel(
            GotooL10n.text("prefs.statusBanner.dismissA11y", defaultValue: "Dismiss status message")
        )
        return btn
    }()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        backgroundView.cornerRadius = DesignTokens.radiusControl
        backgroundView.frame = bounds
        backgroundView.autoresizingMask = [.width, .height]
        addSubview(backgroundView)

        dismissButton.target = self
        dismissButton.action = #selector(dismissClicked)

        backgroundView.addSubview(iconView)
        backgroundView.addSubview(messageLabel)
        backgroundView.addSubview(dismissButton)

        setAccessibilityRole(.group)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(message: String, severity: StatusSeverity, theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        currentMessage = message
        currentSeverity = severity
        messageLabel.stringValue = message
        applyAppearance(theme: theme)
        needsLayout = true
    }

    public func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let padX: CGFloat = 10
        let padY: CGFloat = 6
        let iconW: CGFloat = 16
        let dismissSize = max(20, DesignTokens.scaledDimension(20))
        let labelW = max(80, width - padX * 2 - iconW - 6 - 8 - dismissSize)
        let font = DesignTokens.fontSmall(11.5)
        let textHeight = measuredMessageHeight(forWidth: labelW, font: font)
        let minHeight = DesignTokens.scaledDimension(30)
        return max(minHeight, ceil(textHeight + padY * 2))
    }

    public func applyTheme() {
        applyAppearance(theme: AppState.shared.resolvedTheme)
    }

    public func applyTextScale() {
        messageLabel.font = DesignTokens.fontSmall(11.5)
        iconView.pointSize = DesignTokens.scaledDimension(12)
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        backgroundView.frame = bounds
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let padX: CGFloat = 10
        let iconW: CGFloat = 16
        let dismissSize = max(20, DesignTokens.scaledDimension(20))
        let dismissX = max(padX, w - padX - dismissSize)
        let dismissY = floor((h - dismissSize) / 2)
        dismissButton.frame = NSRect(x: dismissX, y: dismissY, width: dismissSize, height: dismissSize)

        let labelX = padX + iconW + 6
        let labelW = max(40, dismissX - 8 - labelX)
        let font = DesignTokens.fontSmall(11.5)
        messageLabel.font = font
        messageLabel.preferredMaxLayoutWidth = labelW
        let textH = min(max(14, h - 8), measuredMessageHeight(forWidth: labelW, font: font))
        let labelY = max(4, floor((h - textH) / 2))
        messageLabel.frame = NSRect(x: labelX, y: labelY, width: labelW, height: textH)

        iconView.frame = NSRect(x: padX, y: 0, width: iconW, height: h)
    }

    private func applyAppearance(theme: ResolvedTheme) {
        let tint: NSColor
        let symbol: String
        let iconA11yLabel: String
        switch currentSeverity {
        case .info:
            tint = theme.accent
            symbol = "info.circle.fill"
            iconA11yLabel = GotooL10n.text("prefs.statusBanner.icon.info", defaultValue: "Information")
            backgroundView.backgroundColor = tint.withAlphaComponent(theme.isDark ? 0.14 : 0.09)
            backgroundView.borderColor =
                theme.isIncreasedContrast
                ? tint.withAlphaComponent(0.75)
                : tint.withAlphaComponent(theme.isDark ? 0.34 : 0.24)
            backgroundView.borderWidth =
                theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        case .success:
            tint = theme.success
            symbol = "checkmark.circle.fill"
            iconA11yLabel = GotooL10n.text("prefs.statusBanner.icon.success", defaultValue: "Success")
            backgroundView.backgroundColor = tint.withAlphaComponent(theme.isDark ? 0.14 : 0.09)
            backgroundView.borderColor =
                theme.isIncreasedContrast
                ? tint.withAlphaComponent(0.75)
                : tint.withAlphaComponent(theme.isDark ? 0.34 : 0.24)
            backgroundView.borderWidth =
                theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        case .error:
            tint = theme.danger
            symbol = "exclamationmark.triangle.fill"
            iconA11yLabel = GotooL10n.text("prefs.statusBanner.icon.error", defaultValue: "Error")
            backgroundView.backgroundColor = tint.withAlphaComponent(theme.isDark ? 0.16 : 0.10)
            backgroundView.borderColor = tint.withAlphaComponent(
                theme.isIncreasedContrast ? 0.85 : (theme.isDark ? 0.50 : 0.40)
            )
            backgroundView.borderWidth = DesignTokens.strokeRegular
        }

        iconView.symbolName = symbol
        iconView.pointSize = DesignTokens.scaledDimension(12)
        iconView.tintColor = tint
        iconView.accessibilityLabel = iconA11yLabel

        messageLabel.font = DesignTokens.fontSmall(11.5)
        messageLabel.textColor = theme.inkPrimary
        dismissButton.applyTheme()
        backgroundView.needsDisplay = true
        iconView.needsDisplay = true
    }

    private func measuredMessageHeight(forWidth width: CGFloat, font: NSFont) -> CGFloat {
        let trimmed = currentMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseLineHeight = max(16, ceil(font.ascender - font.descender + font.leading + 2))
        guard !trimmed.isEmpty, width > 1 else { return baseLineHeight }
        let rect = (currentMessage as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(baseLineHeight, ceil(rect.height + 2))
    }

    @objc private func dismissClicked() {
        onDismiss?()
    }
}
