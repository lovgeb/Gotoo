import AppKit

/// 首次启动完全磁盘访问权限引导 Sheet（非阻塞，可一键跳过）。
@MainActor
public final class PermissionOnboardingSheetController: GotooAccessibleWindowController {
    public var onOpenSystemSettings: (() -> Void)?
    public var onDismiss: (() -> Void)?

    public let openSettingsButton: GotooPillButton
    public let skipButton: GotooPillButton

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "onboarding.fullDiskAccess.title",
            defaultValue: "Enable Full Disk Access"
        )
    )
    private let bodyLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "onboarding.fullDiskAccess.body",
            defaultValue: """
                macOS privacy protection prevents unauthorized file managers from reading protected folders such as Desktop, Documents, Downloads, and ~/Library/Mail, so their contents cannot be displayed.

                Click the button below to open "System Settings → Privacy & Security → Full Disk Access", enable Gotoo, and return to the app to refresh automatically.

                Tip: After rebuilding the app with a local or ad-hoc signature, macOS may reset the authorization state and require enabling it again.
                """
        )
    )
    private let cardView = BackgroundView(frame: .zero)
    private var didComplete = false

    public init(
        onOpenSystemSettings: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.onOpenSystemSettings = onOpenSystemSettings
        self.onDismiss = onDismiss
        self.openSettingsButton = GotooPillButton(
            title: GotooL10n.text("onboarding.fullDiskAccess.button.openSettings", defaultValue: "Open System Settings"),
            symbol: "gearshape.fill",
            style: .accent,
            compactIconOnly: false,
            tooltip: GotooL10n.text(
                "onboarding.fullDiskAccess.tooltip.openSettings",
                defaultValue: "Open macOS Full Disk Access settings"
            )
        )
        self.skipButton = GotooPillButton(
            title: GotooL10n.text("onboarding.fullDiskAccess.button.later", defaultValue: "Set Up Later"),
            symbol: nil,
            style: .neutral,
            compactIconOnly: false,
            tooltip: GotooL10n.text(
                "onboarding.fullDiskAccess.tooltip.later",
                defaultValue: "Skip onboarding and continue using Gotoo (Esc)"
            )
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 348),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = GotooL10n.text("onboarding.fullDiskAccess.windowTitle", defaultValue: "Permission Setup")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        setupUI()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        cardView.cornerRadius = 0
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        if let img = NSImage(
            systemSymbolName: "lock.shield.fill",
            accessibilityDescription: GotooL10n.text(
                "onboarding.fullDiskAccess.accessibility.icon",
                defaultValue: "Full Disk Access"
            )
        ) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 34, weight: .medium)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = DesignTokens.fontTitle(16)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0

        bodyLabel.font = DesignTokens.fontSmall(12)
        bodyLabel.alignment = .left
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.maximumNumberOfLines = 0

        openSettingsButton.target = self
        openSettingsButton.action = #selector(handleOpenSettings)
        openSettingsButton.font = DesignTokens.fontMedium(12.5)
        openSettingsButton.horizontalPadding = 16
        openSettingsButton.verticalPadding = 6
        openSettingsButton.setAccessibilityLabel(
            GotooL10n.text("onboarding.fullDiskAccess.button.openSettings", defaultValue: "Open System Settings")
        )

        skipButton.target = self
        skipButton.action = #selector(handleDismiss)
        skipButton.font = DesignTokens.fontMedium(12.5)
        skipButton.horizontalPadding = 16
        skipButton.verticalPadding = 6
        skipButton.keyEquivalent = "\u{1b}"
        skipButton.setAccessibilityLabel(
            GotooL10n.text("onboarding.fullDiskAccess.button.later", defaultValue: "Set Up Later")
        )

        let buttonStack = NSStackView(views: [skipButton, openSettingsButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 10

        let mainStack = NSStackView(views: [iconView, titleLabel, bodyLabel, buttonStack])
        mainStack.orientation = .vertical
        mainStack.alignment = .centerX
        mainStack.spacing = 12
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        mainStack.setCustomSpacing(18, after: bodyLabel)

        cardView.addSubview(mainStack)

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 42),
            iconView.heightAnchor.constraint(equalToConstant: 42),
            bodyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 424),
            mainStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 28),
            mainStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -28),
            mainStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 24),
            mainStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -22),
        ])
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        cardView.backgroundColor = theme.windowBackground
        iconView.contentTintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        bodyLabel.textColor = theme.inkSecondary
        openSettingsButton.applyTheme()
        skipButton.applyTheme()
    }

    public func present(asSheetOn parentWindow: NSWindow) {
        guard let sheetWindow = window else { return }
        applyTheme()
        rebuildKeyViewLoop()
        parentWindow.beginSheet(sheetWindow) { [weak self] _ in
            Task { @MainActor in
                self?.finishIfNeeded()
            }
        }
    }

    @objc private func handleOpenSettings() {
        if let handler = onOpenSystemSettings {
            handler()
        } else {
            FileService.openFullDiskAccessSettings()
        }
    }

    @objc public func handleDismiss() {
        guard let sheetWindow = window else {
            finishIfNeeded()
            return
        }
        if let parent = sheetWindow.sheetParent {
            parent.endSheet(sheetWindow)
        } else {
            sheetWindow.close()
            finishIfNeeded()
        }
    }

    private func finishIfNeeded() {
        guard !didComplete else { return }
        didComplete = true
        onDismiss?()
    }
}
