import AppKit

/// Miller 分栏紧凑型目录读取错误 / 权限受限覆盖视图（供 `FileColumnsView` 子栏使用）。
@MainActor
public final class DirectoryErrorOverlayView: NSView {
    public var onOpenSystemSettings: (() -> Void)?
    public var onRetry: (() -> Void)?
    public var onRecoverSSHHostKey: ((SSHHostKeyMismatchInfo) -> Void)?
    public var onViewProtocolTranscript: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var currentError: DirectoryLoadError?
    public private(set) var recoveryErrorMessage: String?
    public let openSettingsButton: GotooPillButton
    public var openPrivacySettingsButton: GotooPillButton { openSettingsButton }
    public let recoverHostKeyButton: GotooPillButton
    public let viewTranscriptButton: GotooPillButton
    public let retryButton: GotooPillButton

    internal var displayedDetailTextForTesting: String {
        detailLabel.stringValue
    }

    private let contentStack = NSStackView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let buttonStack = NSStackView()
    private var typographyTier: TypographyTier = .standard
    private var hasConfiguredKeyViewChain = false

    public init(frame frameRect: NSRect = .zero, compact: Bool = true) {
        _ = compact
        self.openSettingsButton = GotooPillButton(
            title: GotooL10n.text("dirErrorOverlay.openSettings", defaultValue: "System Settings"),
            symbol: "gearshape.fill",
            style: .accent,
            compactIconOnly: false,
            tooltip: GotooL10n.text(
                "dirErrorOverlay.openSettingsTooltip",
                defaultValue: "Open Full Disk Access in macOS Privacy & Security"
            )
        )
        self.recoverHostKeyButton = GotooPillButton(
            title: GotooL10n.text("dirError.button.inspectHostKey", defaultValue: "Inspect Host Key…"),
            symbol: "key.horizontal.fill",
            style: .accent,
            compactIconOnly: false,
            tooltip: GotooL10n.text(
                "dirError.button.inspectHostKeyTooltip", defaultValue: "Inspect the server SHA-256 fingerprint and replace the stored host key")
        )
        self.viewTranscriptButton = GotooPillButton(
            title: GotooL10n.text("dirError.button.viewTranscript", defaultValue: "View Transcript"),
            symbol: "doc.text.magnifyingglass",
            style: .ghost,
            compactIconOnly: false,
            tooltip: GotooL10n.text("dirError.button.viewTranscriptTooltip", defaultValue: "Open the live Protocol Transcript window")
        )
        self.retryButton = GotooPillButton(
            title: GotooL10n.text("dirErrorOverlay.retry", defaultValue: "Retry"),
            symbol: "arrow.clockwise",
            style: .neutral,
            compactIconOnly: false,
            tooltip: GotooL10n.text(
                "dirErrorOverlay.retryTooltip",
                defaultValue: "Reload this folder (⌘R)"
            )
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
        openSettingsButton.horizontalPadding = 10
        openSettingsButton.verticalPadding = 4
        openSettingsButton.setAccessibilityRole(.button)
        openSettingsButton.setAccessibilityLabel(
            GotooL10n.text(
                "dirErrorOverlay.openSettingsAccessibility",
                defaultValue: "Open Privacy & Security in System Settings"
            )
        )

        recoverHostKeyButton.target = self
        recoverHostKeyButton.action = #selector(handleRecoverHostKey)
        recoverHostKeyButton.horizontalPadding = 10
        recoverHostKeyButton.verticalPadding = 4
        recoverHostKeyButton.isHidden = true
        recoverHostKeyButton.setAccessibilityRole(.button)
        recoverHostKeyButton.setAccessibilityLabel(
            GotooL10n.text("dirError.button.inspectHostKey", defaultValue: "Inspect Host Key…")
        )

        viewTranscriptButton.target = self
        viewTranscriptButton.action = #selector(handleViewTranscript)
        viewTranscriptButton.horizontalPadding = 10
        viewTranscriptButton.verticalPadding = 4
        viewTranscriptButton.isHidden = true
        viewTranscriptButton.setAccessibilityRole(.button)
        viewTranscriptButton.setAccessibilityLabel(
            GotooL10n.text("dirError.button.viewTranscript", defaultValue: "View Transcript")
        )

        retryButton.target = self
        retryButton.action = #selector(handleRetry)
        retryButton.horizontalPadding = 10
        retryButton.verticalPadding = 4
        retryButton.setAccessibilityRole(.button)
        retryButton.setAccessibilityLabel(
            GotooL10n.text(
                "dirErrorOverlay.retryAccessibility",
                defaultValue: "Retry reading this folder"
            )
        )

        buttonStack.orientation = .vertical
        buttonStack.alignment = .centerX
        buttonStack.spacing = 6
        buttonStack.detachesHiddenViews = true
        buttonStack.addArrangedSubview(openSettingsButton)
        buttonStack.addArrangedSubview(recoverHostKeyButton)
        buttonStack.addArrangedSubview(retryButton)
        buttonStack.addArrangedSubview(viewTranscriptButton)

        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(detailLabel)
        contentStack.addArrangedSubview(buttonStack)
        contentStack.setCustomSpacing(10, after: detailLabel)

        addSubview(contentStack)

        let iconSide: CGFloat = 28
        let horizontalInset: CGFloat = 14
        let maxContentWidth: CGFloat = 200

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: iconSide),
            iconView.heightAnchor.constraint(equalToConstant: iconSide),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -6),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: horizontalInset),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: maxContentWidth),
        ])

        refreshFonts()
        applyTheme()
    }

    public func configure(error: DirectoryLoadError?) {
        let wasHidden = isHidden
        let previousVisibleButtonIDs = wasHidden ? [] : visibleActionButtons.map(ObjectIdentifier.init)
        currentError = error
        recoveryErrorMessage = nil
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

        if let img = GotooSymbolMetrics.configuredImage(
            error.symbolName,
            pointSize: 24,
            weight: .medium,
            accessibilityDescription: error.title
        ) {
            img.isTemplate = true
            iconView.image = img
        }

        titleLabel.stringValue = error.title
        detailLabel.stringValue =
            error.isPermissionDenied
            ? String(
                format: GotooL10n.text(
                    "dirErrorOverlay.permissionDeniedDetail",
                    defaultValue: "No permission to read \"%@\". Grant Full Disk Access in System Settings."
                ),
                error.displayName
            )
            : error.shortReason
        openSettingsButton.isHidden = !error.showsPrivacySettingsAction
        recoverHostKeyButton.isHidden = !error.showsHostKeyRecoveryAction
        viewTranscriptButton.isHidden = !error.showsTranscriptAction
        if let hostKeyInfo = error.sshHostKeyMismatchInfo {
            recoverHostKeyButton.title =
                hostKeyInfo.isUnknownHostKey
                ? GotooL10n.text("dirError.button.verifyHostKey", defaultValue: "Verify Host Key…")
                : GotooL10n.text("dirError.button.inspectHostKey", defaultValue: "Inspect Host Key…")
        }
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

    public var visibleActionButtons: [GotooPillButton] {
        [openSettingsButton, recoverHostKeyButton, retryButton, viewTranscriptButton].filter { !$0.isHidden }
    }

    public func focusPrimaryAction() {
        guard let primary = visibleActionButtons.first else { return }
        window?.makeFirstResponder(primary)
    }

    private func updateKeyViewChain() {
        for button in [openSettingsButton, recoverHostKeyButton, retryButton, viewTranscriptButton] {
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
        titleLabel.font = DesignTokens.fontTitle(12.5)
        detailLabel.font = DesignTokens.fontSmall(11)
        openSettingsButton.font = scale.controlFont
        recoverHostKeyButton.font = scale.controlFont
        retryButton.font = scale.controlFont
        viewTranscriptButton.font = scale.controlFont
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        switch currentError {
        case .permissionDenied, .volumeUnavailable:
            iconView.contentTintColor = theme.warning
        case .sshHostKeyMismatch(_, let info):
            iconView.contentTintColor = info.isUnknownHostKey ? theme.warning : theme.danger
        case .notFound, .notADirectory, .readFailed:
            iconView.contentTintColor = theme.danger
        case .none:
            iconView.contentTintColor = theme.inkTertiary
        }
        titleLabel.textColor = theme.inkPrimary
        detailLabel.textColor = recoveryErrorMessage != nil ? theme.danger : theme.inkSecondary
        openSettingsButton.applyTheme()
        recoverHostKeyButton.applyTheme()
        retryButton.applyTheme()
        viewTranscriptButton.applyTheme()
    }

    @objc private func handleOpenSystemSettings() {
        if let handler = onOpenSystemSettings {
            handler()
        } else {
            FileService.openFullDiskAccessSettings()
        }
    }

    @objc private func handleRecoverHostKey() {
        guard let info = currentError?.sshHostKeyMismatchInfo else { return }
        if let handler = onRecoverSSHHostKey {
            handler(info)
            return
        }
        Task { @MainActor [weak self] in
            await self?.performHostKeyRecovery(info: info)
        }
    }

    internal func performHostKeyRecoveryForTesting(info: SSHHostKeyMismatchInfo) async {
        await performHostKeyRecovery(info: info)
    }

    private func performHostKeyRecovery(info: SSHHostKeyMismatchInfo) async {
        let outcome = await SSHHostKeyRecoveryCoordinator.run(info: info, in: window)
        switch outcome {
        case .cancelled:
            break
        case .succeeded:
            recoveryErrorMessage = nil
            applyTheme()
            onRetry?()
        case .failed(let err):
            guard currentError?.sshHostKeyMismatchInfo == info else { return }
            recoveryErrorMessage = err.message
            detailLabel.stringValue = err.message
            applyTheme()
            needsLayout = true
        }
    }

    @objc private func handleViewTranscript() {
        if let handler = onViewProtocolTranscript {
            handler()
        } else {
            var userInfo: [AnyHashable: Any] = [:]
            if let info = currentError?.sshHostKeyMismatchInfo {
                userInfo["host"] = info.host
                userInfo["protocol"] = ProtocolTranscriptProtocol.sftp.rawValue
            }
            NotificationCenter.default.post(name: .gotooOpenProtocolTranscript, object: nil, userInfo: userInfo)
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}
