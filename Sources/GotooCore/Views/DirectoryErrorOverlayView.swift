import AppKit

/// 可交互目录读取错误 / 权限受限覆盖视图（位于五种文件浏览视图上方，亦支持 Miller 分栏紧凑模式）。
@MainActor
public final class DirectoryErrorOverlayView: NSView {
    public var onOpenSystemSettings: (() -> Void)?
    public var onRetry: (() -> Void)?
    public var onGoUp: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var currentError: DirectoryLoadError?
    public let openSettingsButton: GotooPillButton
    public var openPrivacySettingsButton: GotooPillButton { openSettingsButton }
    public let retryButton: GotooPillButton
    public let goUpButton: GotooPillButton

    private let isCompact: Bool
    private let contentStack = NSStackView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let buttonStack = NSStackView()
    private var typographyTier: TypographyTier = .standard
    private var hasConfiguredKeyViewChain = false

    public init(frame frameRect: NSRect = .zero, compact: Bool = false) {
        self.isCompact = compact
        self.openSettingsButton = GotooPillButton(
            title: compact ? "系统设置" : "打开系统设置",
            symbol: "gearshape.fill",
            style: .accent,
            compactIconOnly: false,
            tooltip: "打开 macOS 隐私与安全性中的完全磁盘访问权限"
        )
        self.retryButton = GotooPillButton(
            title: "重试",
            symbol: "arrow.clockwise",
            style: .neutral,
            compactIconOnly: false,
            tooltip: "重新读取此文件夹 (⌘R)"
        )
        self.goUpButton = GotooPillButton(
            title: "返回上一级",
            symbol: "arrow.up",
            style: .neutral,
            compactIconOnly: false,
            tooltip: "返回上一级文件夹 (⌘↑)"
        )
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        openSettingsButton.target = self
        openSettingsButton.action = #selector(handleOpenSystemSettings)
        openSettingsButton.horizontalPadding = isCompact ? 10 : 14
        openSettingsButton.verticalPadding = isCompact ? 4 : 6
        openSettingsButton.setAccessibilityRole(.button)
        openSettingsButton.setAccessibilityLabel("打开系统设置中的隐私与安全性")

        retryButton.target = self
        retryButton.action = #selector(handleRetry)
        retryButton.horizontalPadding = isCompact ? 10 : 14
        retryButton.verticalPadding = isCompact ? 4 : 6
        retryButton.setAccessibilityRole(.button)
        retryButton.setAccessibilityLabel("重试读取此文件夹")

        goUpButton.target = self
        goUpButton.action = #selector(handleGoUp)
        goUpButton.horizontalPadding = isCompact ? 10 : 14
        goUpButton.verticalPadding = isCompact ? 4 : 6
        goUpButton.setAccessibilityRole(.button)
        goUpButton.setAccessibilityLabel("返回上一级文件夹")
        goUpButton.isHidden = true

        buttonStack.orientation = isCompact ? .vertical : .horizontal
        buttonStack.alignment = .centerX
        buttonStack.spacing = isCompact ? 6 : 8
        buttonStack.detachesHiddenViews = true
        buttonStack.addArrangedSubview(openSettingsButton)
        buttonStack.addArrangedSubview(retryButton)
        buttonStack.addArrangedSubview(goUpButton)

        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = isCompact ? 8 : 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(detailLabel)
        contentStack.addArrangedSubview(buttonStack)
        contentStack.setCustomSpacing(isCompact ? 10 : 14, after: detailLabel)

        addSubview(contentStack)

        let iconSide: CGFloat = isCompact ? 28 : 40
        let horizontalInset: CGFloat = isCompact ? 14 : 28
        let maxContentWidth: CGFloat = isCompact ? 200 : 380

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: iconSide),
            iconView.heightAnchor.constraint(equalToConstant: iconSide),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: isCompact ? -6 : -10),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: horizontalInset),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: maxContentWidth),
        ])

        refreshFonts()
        applyTheme()
    }

    public func configure(error: DirectoryLoadError?, canGoUp: Bool = false) {
        let wasHidden = isHidden
        let previousVisibleButtonIDs = wasHidden ? [] : visibleActionButtons.map(ObjectIdentifier.init)
        currentError = error
        guard let error else {
            isHidden = true
            if !wasHidden || !hasConfiguredKeyViewChain {
                hasConfiguredKeyViewChain = true
                updateKeyViewChain()
            }
            if !wasHidden {
                onKeyViewLoopNeedsRebuild?()
            }
            return
        }
        isHidden = false

        let pointSize: CGFloat = isCompact ? 24 : 34
        if let img = GotooSymbolMetrics.configuredImage(
            error.symbolName,
            pointSize: pointSize,
            weight: .medium,
            accessibilityDescription: error.title
        ) {
            img.isTemplate = true
            iconView.image = img
        }

        titleLabel.stringValue = error.title
        detailLabel.stringValue =
            isCompact && error.isPermissionDenied
            ? "无权读取「\(error.displayName)」，请在系统设置中授予完全磁盘访问权限。"
            : (isCompact ? error.shortReason : error.detailMessage)
        openSettingsButton.isHidden = !error.showsPrivacySettingsAction
        goUpButton.isHidden = !(canGoUp && !isCompact)
        applyTheme()
        needsLayout = true

        let currentVisibleButtonIDs = visibleActionButtons.map(ObjectIdentifier.init)
        let compositionChanged = wasHidden || previousVisibleButtonIDs != currentVisibleButtonIDs
        if compositionChanged || !hasConfiguredKeyViewChain {
            hasConfiguredKeyViewChain = true
            updateKeyViewChain()
        }
        if compositionChanged {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    public func focusPrimaryAction() {
        window?.makeFirstResponder(retryButton)
    }

    public var visibleActionButtons: [GotooPillButton] {
        [openSettingsButton, retryButton, goUpButton].filter { !$0.isHidden }
    }

    private func updateKeyViewChain() {
        for button in [openSettingsButton, retryButton, goUpButton] {
            button.nextKeyView = nil
        }
        guard !isHidden else { return }
        GotooKeyViewLoop.chain(visibleActionButtons, closeLoop: false)
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        refreshFonts()
    }

    private func refreshFonts() {
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = isCompact ? DesignTokens.fontTitle(12.5) : DesignTokens.fontTitle(14.5)
        detailLabel.font = isCompact ? DesignTokens.fontSmall(11) : DesignTokens.fontSmall(12)
        openSettingsButton.font = scale.controlFont
        retryButton.font = scale.controlFont
        goUpButton.font = scale.controlFont
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        switch currentError {
        case .permissionDenied, .volumeUnavailable:
            iconView.contentTintColor = theme.warning
        case .notFound, .notADirectory, .readFailed:
            iconView.contentTintColor = theme.danger
        case .none:
            iconView.contentTintColor = theme.inkTertiary
        }
        titleLabel.textColor = theme.inkPrimary
        detailLabel.textColor = theme.inkSecondary
        openSettingsButton.applyTheme()
        retryButton.applyTheme()
        goUpButton.applyTheme()
    }

    @objc private func handleOpenSystemSettings() {
        if let handler = onOpenSystemSettings {
            handler()
        } else {
            FileService.openFullDiskAccessSettings()
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }

    @objc private func handleGoUp() {
        onGoUp?()
    }
}
