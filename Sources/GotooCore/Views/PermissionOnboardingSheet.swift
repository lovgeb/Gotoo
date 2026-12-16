import AppKit

/// 首次启动完全磁盘访问权限引导 Sheet（非阻塞，可一键跳过）。
@MainActor
public final class PermissionOnboardingSheetController: GotooAccessibleWindowController {
    public var onOpenSystemSettings: (() -> Void)?
    public var onDismiss: (() -> Void)?

    public let openSettingsButton: GotooPillButton
    public let skipButton: GotooPillButton

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "开启完全磁盘访问权限")
    private let bodyLabel = NSTextField(
        wrappingLabelWithString: """
            macOS 隐私保护会阻止未授权的文件管理器读取桌面、文稿、下载以及 ~/Library/Mail 等受保护目录，导致这些目录无法正常显示内容。

            点击下方按钮前往“系统设置 → 隐私与安全性 → 完全磁盘访问权限”，勾选 Gotoo 后返回应用即可自动刷新。

            提示：本地或 ad-hoc 签名重新构建应用后，macOS 可能会重置授权状态，届时需重新开启一次。
            """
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
            title: "打开系统设置",
            symbol: "gearshape.fill",
            style: .accent,
            compactIconOnly: false,
            tooltip: "前往 macOS 完全磁盘访问权限设置"
        )
        self.skipButton = GotooPillButton(
            title: "稍后设置",
            symbol: nil,
            style: .neutral,
            compactIconOnly: false,
            tooltip: "跳过引导并继续使用 Gotoo (Esc)"
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 312),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "权限引导"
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

        if let img = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: "完全磁盘访问权限") {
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
        openSettingsButton.setAccessibilityLabel("打开系统设置")

        skipButton.target = self
        skipButton.action = #selector(handleDismiss)
        skipButton.font = DesignTokens.fontMedium(12.5)
        skipButton.horizontalPadding = 16
        skipButton.verticalPadding = 6
        skipButton.keyEquivalent = "\u{1b}"
        skipButton.setAccessibilityLabel("稍后设置")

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
            bodyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 400),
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
