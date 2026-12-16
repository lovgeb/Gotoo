import AppKit

/// 连接云盘窗口（Google Drive 主推 + 123云盘 次选，凭据与令牌仅存 macOS Keychain）。
@MainActor
public final class CloudDriveWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable {

    public var onAccountSaved: ((CloudDriveAccount) -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public static let googleOAuthSetupGuideURL = URL(string: "https://console.cloud.google.com/apis/credentials")!
    public static let pan123SetupGuideURL = URL(string: "https://www.123pan.com/developer")!

    private let bundledGoogleOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration
    private var dockedMinHeight: CGFloat?
    private var isProgrammaticFrameUpdate = false

    private var selectedProvider: CloudProviderKind = .googleDrive
    private var editingAccountID: UUID?
    private var editingCreatedAt: Date?
    private var editingRootFolderID: String?
    private var lastQuota: CloudQuotaInfo?
    private var resolvedIdentifier: String = ""
    private var selectedColorHex: String?
    private var authTask: Task<Void, Never>?

    private var showGoogleCustomOAuthSection = false
    private var showGoogleManualSection = false
    private var showPanManualSection = false
    private var showAdvancedSection = false

    private let providerSegmented = GotooSegmentedPill(titles: ["Google Drive", "123云盘"])
    private let formCard = GotooCardView(frame: .zero)

    // Google Drive 表单控件
    private let googleFormBox = NSView(frame: .zero)
    private let googleNameField = GotooCapsuleTextField(frame: .zero)
    private let googleCustomOAuthToggleBtn = GotooPillButton(title: "自定义 OAuth 凭据（可选，默认使用内置桌面 OAuth）", symbol: "chevron.right", style: .ghost)
    private let googleOAuthGuideBox = NSView(frame: .zero)
    private let googleOAuthGuideLabel = NSTextField(
        wrappingLabelWithString: "当前构建未内置 Google OAuth 凭据。请前往 Google Cloud Console 创建「桌面应用」OAuth 凭据，并填入下方 Client ID 与 Client Secret："
    )
    private let googleOAuthGuideBtn = GotooPillButton(title: "打开 Google Cloud Console 创建凭据 ↗", symbol: "safari", style: .ghost)
    private let googleCustomOAuthBox = NSView(frame: .zero)
    private let googleClientIDField = GotooCapsuleTextField(frame: .zero)
    private let googleClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let googleOAuthBtn = GotooPillButton(title: "使用浏览器授权 (OAuth PKCE)", symbol: "safari", style: .accent)
    private let googleManualToggleBtn = GotooPillButton(title: "手动授权码 / Bearer Token（备用）", symbol: "chevron.right", style: .ghost)
    private let googleManualBox = NSView(frame: .zero)
    private let googleAccessTokenField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let googleRefreshTokenField = GotooCapsuleTextField(secure: true, frame: .zero)

    // 123云盘 表单控件
    private let panFormBox = NSView(frame: .zero)
    private let panNameField = GotooCapsuleTextField(frame: .zero)
    private let panClientIDField = GotooCapsuleTextField(frame: .zero)
    private let panClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let panAuthBtn = GotooPillButton(title: "登录并测试连接", symbol: "checkmark.shield", style: .neutral)
    private let panGuideBtn = GotooPillButton(title: "如何获取 123云盘开放平台凭据 ↗", symbol: "safari", style: .ghost)
    private let panManualToggleBtn = GotooPillButton(title: "手动填写访问凭证（高级）", symbol: "chevron.right", style: .ghost)
    private let panManualBox = NSView(frame: .zero)
    private let panAccessTokenField = GotooCapsuleTextField(secure: true, frame: .zero)

    // 高级自定义端点
    private let advancedToggleBtn = GotooPillButton(title: "高级选项（自定义服务器地址）", symbol: "chevron.right", style: .ghost)
    private let advancedBox = NSView(frame: .zero)
    private let customBaseURLField = GotooCapsuleTextField(frame: .zero)

    // 位置颜色选择
    private let colorLabel = NSTextField(labelWithString: "位置颜色")
    private let colorStack = NSStackView()
    private var colorButtons: [(hex: String?, button: NSButton)] = []

    // 状态与配额预览
    private let statusCard = BackgroundView(frame: .zero)
    private let statusIcon = NSImageView(frame: .zero)
    private let authSpinner = NSProgressIndicator(frame: .zero)
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("请选择云盘服务并完成授权连接", font: DesignTokens.fontSmall(11.5), alignment: .left)
    private let quotaLabel = NSTextField(labelWithString: "")
    private let footerDivider = HairlineView(frame: .zero)

    // 底部操作按钮
    private let testQuotaBtn = GotooPillButton(title: "测试连接并读取配额", symbol: "bolt.horizontal", style: .neutral)
    private let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private let saveBtn = GotooPillButton(title: "保存并连接", style: .accent)

    public init(bundledGoogleOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration = .fromBundle()) {
        self.bundledGoogleOAuthConfig = bundledGoogleOAuthConfig
        self.showGoogleCustomOAuthSection = !bundledGoogleOAuthConfig.isConfigured
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "连接云盘 (Google Drive / 123云盘)"
        win.titlebarAppearsTransparent = true
        win.backgroundColor = AppState.shared.resolvedTheme.windowBackground
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        updateGoogleOAuthButtonState()
        registerForThemeUpdates()
        applyTheme()
        relayout()
        setStatus(
            hasBundledGoogleOAuth ? "请选择云盘服务并完成授权连接" : "当前构建未内置 Google OAuth 凭据，请先填写自定义 Client ID",
            kind: hasBundledGoogleOAuth ? .info : .warning,
            announce: false
        )
        focusPrimaryCredentialField()
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        (selectedProvider == .googleDrive) ? googleNameField.textField : panClientIDField.textField
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        focusPrimaryCredentialField()
    }

    private func focusPrimaryCredentialField() {
        let target: NSTextField
        if selectedProvider == .googleDrive {
            target = hasBundledGoogleOAuth ? googleNameField.textField : googleClientIDField.textField
        } else {
            target = panClientIDField.textField
        }
        window?.makeFirstResponder(target)
    }

    public var hasBundledGoogleOAuth: Bool { bundledGoogleOAuthConfig.isConfigured }
    public var isGoogleCustomOAuthExpanded: Bool { showGoogleCustomOAuthSection }
    public var isGoogleOAuthButtonEnabled: Bool { googleOAuthBtn.isEnabled }
    public var isGoogleSetupGuideVisible: Bool { !googleOAuthGuideBox.isHidden }
    public var isPan123SetupGuideVisible: Bool { !panGuideBtn.isHidden }

    internal func selectProviderForTesting(_ provider: CloudProviderKind) {
        selectedProvider = provider
        providerSegmented.selectedIndex = (provider == .googleDrive) ? 0 : 1
        relayout()
    }

    public func effectiveGoogleClientID() -> String {
        GoogleDriveClient.resolvedClientID(
            override: googleClientIDField.stringValue,
            bundledConfig: bundledGoogleOAuthConfig
        ) ?? ""
    }

    private func updateGoogleOAuthButtonState() {
        googleOAuthBtn.isEnabled = !effectiveGoogleClientID().isEmpty
    }

    public func startGoogleOAuthIfReady() {
        guard selectedProvider == .googleDrive else { return }
        startGoogleOAuthClicked()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func loadForEditing(_ account: CloudDriveAccount) {
        authTask?.cancel()
        editingAccountID = account.id
        editingCreatedAt = account.createdAt
        editingRootFolderID = account.rootFolderID
        lastQuota = account.lastQuota
        resolvedIdentifier = account.accountIdentifier
        selectedColorHex = AppState.shared.locationColorHex(forLocationKey: "cloud:\(account.id.uuidString)")
        customBaseURLField.stringValue = account.customBaseURL ?? ""
        if let customBase = account.customBaseURL, !customBase.isEmpty {
            showAdvancedSection = true
        }

        let service = AppState.shared.cloudDriveService
        switch account.provider {
        case .googleDrive:
            selectedProvider = .googleDrive
            providerSegmented.selectedIndex = 0
            googleNameField.stringValue = account.displayName
            googleClientIDField.stringValue = account.customClientID ?? ""
            let storedSecret = service.googleClient.loadClientSecret(accountID: account.id) ?? ""
            googleClientSecretField.stringValue = storedSecret
            if !hasBundledGoogleOAuth
                || !(account.customClientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !storedSecret.isEmpty
            {
                showGoogleCustomOAuthSection = true
            }
            if let token = service.googleClient.loadToken(accountID: account.id) {
                googleAccessTokenField.stringValue = token.accessToken
                googleRefreshTokenField.stringValue = token.refreshToken ?? ""
            }
            updateGoogleOAuthButtonState()
        case .cloud123:
            selectedProvider = .cloud123
            providerSegmented.selectedIndex = 1
            panNameField.stringValue = account.displayName
            if let creds = service.pan123Client.loadCredentials(accountID: account.id) {
                panClientIDField.stringValue = creds.clientID
                panClientSecretField.stringValue = creds.clientSecret
            } else {
                panClientIDField.stringValue = account.customClientID ?? ""
                panClientSecretField.stringValue = ""
            }
            if let token = service.pan123Client.loadToken(accountID: account.id) {
                panAccessTokenField.stringValue = token.accessToken
            }
        }

        updateColorSelectionUI()
        if let quota = account.lastQuota {
            setStatus("已加载账号「\(account.displayName)」", kind: .info)
            updateQuotaPreview(quota)
        } else if service.hasCredentialsOrToken(for: account) {
            setStatus("已加载账号凭据，可测试连接或重新授权", kind: .info)
            quotaLabel.stringValue = ""
        } else {
            setStatus("账号凭据缺失，请重新授权", kind: .warning)
            quotaLabel.stringValue = ""
        }
        relayout()
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        providerSegmented.applyTheme()
        formCard.applyTheme()
        googleOAuthBtn.applyTheme()
        googleCustomOAuthToggleBtn.applyTheme()
        googleOAuthGuideLabel.textColor = theme.inkSecondary
        googleOAuthGuideBtn.applyTheme()
        panAuthBtn.applyTheme()
        panGuideBtn.applyTheme()
        googleManualToggleBtn.applyTheme()
        panManualToggleBtn.applyTheme()
        advancedToggleBtn.applyTheme()
        statusCard.backgroundColor = .clear
        statusCard.borderColor = .clear
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        colorLabel.textColor = theme.inkSecondary
        quotaLabel.textColor = theme.inkTertiary
        testQuotaBtn.applyTheme()
        cancelBtn.applyTheme()
        saveBtn.applyTheme()
        updateColorSelectionUI()
    }

    public func applyDockedFrame(_ frame: NSRect) {
        guard let win = window else { return }
        dockedMinHeight = nil
        relayout()
        var target = win.frame
        target.origin.x = frame.origin.x
        target.origin.y = frame.maxY - target.height
        isProgrammaticFrameUpdate = true
        win.setFrame(target, display: win.isVisible)
        isProgrammaticFrameUpdate = false
    }

    public func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        onUserDidMove?()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .cloudDrive)
        authTask?.cancel()
        authTask = nil
        authSpinner.stopAnimation(nil)
        authSpinner.isHidden = true
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .cloudDrive)
        window?.close()
    }

    // MARK: - 界面搭建

    private func buildUI() {
        guard let content = window?.contentView else { return }

        providerSegmented.selectedIndex = 0
        providerSegmented.onSelect = { [weak self] idx in
            guard let self else { return }
            self.selectedProvider = (idx == 0) ? .googleDrive : .cloud123
            self.relayout()
        }
        content.addSubview(providerSegmented)
        formCard.showsShadow = false
        content.addSubview(formCard)

        buildGoogleForm()
        buildPanForm()
        buildAdvancedSection()
        buildColorPicker()

        statusCard.cornerRadius = DesignTokens.radiusNone
        statusCard.borderWidth = 0
        statusIcon.imageScaling = .scaleProportionallyUpOrDown
        authSpinner.style = .spinning
        authSpinner.controlSize = .small
        authSpinner.isDisplayedWhenStopped = false
        authSpinner.isHidden = true

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.lineBreakMode = .byWordWrapping
        quotaLabel.font = DesignTokens.fontMonoDigits(11)
        quotaLabel.lineBreakMode = .byTruncatingMiddle

        statusCard.addSubview(statusIcon)
        statusCard.addSubview(authSpinner)
        statusCard.addSubview(statusLabel)
        statusCard.addSubview(quotaLabel)

        testQuotaBtn.target = self
        testQuotaBtn.action = #selector(testQuotaClicked)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancelClicked)

        saveBtn.keyEquivalent = "\r"
        saveBtn.target = self
        saveBtn.action = #selector(saveClicked)

        for v: NSView in [
            googleFormBox, panFormBox,
            advancedToggleBtn, advancedBox,
            colorLabel, colorStack,
            statusCard, footerDivider,
            testQuotaBtn, cancelBtn, saveBtn,
        ] {
            content.addSubview(v)
        }
    }

    private func buildGoogleForm() {
        googleNameField.stringValue = "我的 Google Drive"
        googleNameField.placeholderString = "例如：我的 Google Drive"
        googleNameField.setAccessibilityLabel("显示名称")
        if hasBundledGoogleOAuth {
            googleClientIDField.placeholderString = "可选自定义 Client ID（留空使用内置桌面 OAuth）"
            googleClientSecretField.placeholderString = "可选 OAuth Client Secret（存系统钥匙串）"
            googleCustomOAuthToggleBtn.title = "自定义 OAuth 凭据（可选，默认使用内置桌面 OAuth）"
        } else {
            googleClientIDField.placeholderString = "必填：Google OAuth 桌面应用 Client ID"
            googleClientSecretField.placeholderString = "建议填写：Google OAuth Client Secret（存系统钥匙串）"
            googleCustomOAuthToggleBtn.title = "自定义 Google OAuth 凭据（当前构建需手动配置）"
        }
        googleClientIDField.onTextChanged = { [weak self] _ in
            self?.updateGoogleOAuthButtonState()
        }

        googleOAuthBtn.target = self
        googleOAuthBtn.action = #selector(startGoogleOAuthClicked)

        googleCustomOAuthToggleBtn.symbolPosition = .leading
        googleCustomOAuthToggleBtn.controlSize = .small
        googleCustomOAuthToggleBtn.font = DesignTokens.fontSmall(11.5)
        googleCustomOAuthToggleBtn.horizontalPadding = 8
        googleCustomOAuthToggleBtn.verticalPadding = 3
        googleCustomOAuthToggleBtn.target = self
        googleCustomOAuthToggleBtn.action = #selector(toggleGoogleCustomOAuthSection)

        googleOAuthGuideLabel.font = DesignTokens.fontSmall(11)
        googleOAuthGuideLabel.lineBreakMode = .byWordWrapping
        googleOAuthGuideLabel.maximumNumberOfLines = 0
        googleOAuthGuideBtn.symbolPosition = .leading
        googleOAuthGuideBtn.controlSize = .small
        googleOAuthGuideBtn.font = DesignTokens.fontSmall(11.5)
        googleOAuthGuideBtn.horizontalPadding = 8
        googleOAuthGuideBtn.verticalPadding = 3
        googleOAuthGuideBtn.target = self
        googleOAuthGuideBtn.action = #selector(openGoogleOAuthSetupGuideClicked)
        googleOAuthGuideBox.addSubview(googleOAuthGuideLabel)
        googleOAuthGuideBox.addSubview(googleOAuthGuideBtn)

        let googleClientIDLabel = makeFormLabel("Client ID")
        let googleClientSecretLabel = makeFormLabel("Client Secret")
        GotooAccessibilityHelpers.associateLabel(googleClientIDLabel, with: googleClientIDField)
        GotooAccessibilityHelpers.associateLabel(googleClientSecretLabel, with: googleClientSecretField)
        googleCustomOAuthBox.addSubview(googleClientIDLabel)
        googleCustomOAuthBox.addSubview(googleClientIDField)
        googleCustomOAuthBox.addSubview(googleClientSecretLabel)
        googleCustomOAuthBox.addSubview(googleClientSecretField)

        googleManualToggleBtn.symbolPosition = .leading
        googleManualToggleBtn.controlSize = .small
        googleManualToggleBtn.font = DesignTokens.fontSmall(11.5)
        googleManualToggleBtn.horizontalPadding = 8
        googleManualToggleBtn.verticalPadding = 3
        googleManualToggleBtn.target = self
        googleManualToggleBtn.action = #selector(toggleGoogleManualSection)

        googleAccessTokenField.placeholderString = "直接粘贴访问凭证"
        googleRefreshTokenField.placeholderString = "可选：长期刷新凭证"

        let googleAccessTokenLabel = makeFormLabel("访问凭证")
        let googleRefreshTokenLabel = makeFormLabel("刷新凭证")
        GotooAccessibilityHelpers.associateLabel(googleAccessTokenLabel, with: googleAccessTokenField)
        GotooAccessibilityHelpers.associateLabel(googleRefreshTokenLabel, with: googleRefreshTokenField)
        googleManualBox.addSubview(googleAccessTokenLabel)
        googleManualBox.addSubview(googleAccessTokenField)
        googleManualBox.addSubview(googleRefreshTokenLabel)
        googleManualBox.addSubview(googleRefreshTokenField)

        for v: NSView in [
            googleNameField, googleOAuthBtn,
            googleCustomOAuthToggleBtn, googleOAuthGuideBox, googleCustomOAuthBox,
            googleManualToggleBtn, googleManualBox,
        ] {
            googleFormBox.addSubview(v)
        }
    }

    private func buildPanForm() {
        panNameField.stringValue = "我的 123云盘"
        panNameField.placeholderString = "例如：我的 123云盘"
        panNameField.setAccessibilityLabel("显示名称")
        panClientIDField.placeholderString = "123云盘开放平台应用 ID"
        panClientIDField.setAccessibilityLabel("Client ID")
        panClientSecretField.placeholderString = "123云盘开放平台应用密钥（安全保存在系统钥匙串）"
        panClientSecretField.setAccessibilityLabel("Client Secret")

        panAuthBtn.target = self
        panAuthBtn.action = #selector(authenticatePan123Clicked)

        panGuideBtn.symbolPosition = .leading
        panGuideBtn.controlSize = .small
        panGuideBtn.font = DesignTokens.fontSmall(11.5)
        panGuideBtn.horizontalPadding = 8
        panGuideBtn.verticalPadding = 3
        panGuideBtn.target = self
        panGuideBtn.action = #selector(openPan123SetupGuideClicked)

        panManualToggleBtn.symbolPosition = .leading
        panManualToggleBtn.controlSize = .small
        panManualToggleBtn.font = DesignTokens.fontSmall(11.5)
        panManualToggleBtn.horizontalPadding = 8
        panManualToggleBtn.verticalPadding = 3
        panManualToggleBtn.target = self
        panManualToggleBtn.action = #selector(togglePanManualSection)

        panAccessTokenField.placeholderString = "可选：直接粘贴访问凭证"
        let panAccessTokenLabel = makeFormLabel("访问凭证")
        GotooAccessibilityHelpers.associateLabel(panAccessTokenLabel, with: panAccessTokenField)
        panManualBox.addSubview(panAccessTokenLabel)
        panManualBox.addSubview(panAccessTokenField)

        for v: NSView in [
            panNameField, panClientIDField, panClientSecretField,
            panAuthBtn, panGuideBtn, panManualToggleBtn, panManualBox,
        ] {
            panFormBox.addSubview(v)
        }
    }

    private func buildAdvancedSection() {
        advancedToggleBtn.symbolPosition = .leading
        advancedToggleBtn.controlSize = .small
        advancedToggleBtn.font = DesignTokens.fontSmall(11.5)
        advancedToggleBtn.horizontalPadding = 8
        advancedToggleBtn.verticalPadding = 3
        advancedToggleBtn.target = self
        advancedToggleBtn.action = #selector(toggleAdvancedSection)

        customBaseURLField.placeholderString = "可选自定义服务器地址（留空使用官方默认地址）"
        let customBaseURLLabel = makeFormLabel("服务器地址")
        GotooAccessibilityHelpers.associateLabel(customBaseURLLabel, with: customBaseURLField)
        advancedBox.addSubview(customBaseURLLabel)
        advancedBox.addSubview(customBaseURLField)
    }

    private func buildColorPicker() {
        colorLabel.font = DesignTokens.fontSmall(11.5)
        colorLabel.alignment = .right
        colorStack.orientation = .horizontal
        colorStack.spacing = 6
        colorStack.alignment = .centerY

        let defaultBtn = GotooPillButton(title: "默认", style: .neutral, isToggleable: true)
        defaultBtn.controlSize = .mini
        defaultBtn.font = DesignTokens.fontMicro(10)
        defaultBtn.horizontalPadding = 8
        defaultBtn.verticalPadding = 2
        defaultBtn.target = self
        defaultBtn.action = #selector(pickColor(_:))
        defaultBtn.identifier = NSUserInterfaceItemIdentifier("")
        colorStack.addArrangedSubview(defaultBtn)
        colorButtons.append((nil, defaultBtn))

        for opt in LocationColorPalette.options {
            let btn = NSButton(title: "", target: self, action: #selector(pickColor(_:)))
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = DesignTokens.radiusPanel
            btn.layer?.backgroundColor = (LocationColorPalette.nsColor(fromHex: opt.hex) ?? .systemBlue).cgColor
            btn.toolTip = opt.name
            btn.identifier = NSUserInterfaceItemIdentifier(opt.hex)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 18),
                btn.heightAnchor.constraint(equalToConstant: 18),
            ])
            colorStack.addArrangedSubview(btn)
            colorButtons.append((opt.hex, btn))
        }
    }

    private func updateColorSelectionUI() {
        let theme = AppState.shared.resolvedTheme
        for (hex, btn) in colorButtons {
            let isMatch: Bool
            if let hex {
                isMatch = selectedColorHex?.caseInsensitiveCompare(hex) == .orderedSame
                btn.layer?.borderWidth = isMatch ? 2.0 : 0.75
                btn.layer?.borderColor = isMatch ? theme.inkPrimary.cgColor : theme.hairline.cgColor
            } else {
                isMatch = (selectedColorHex == nil)
                if let pill = btn as? GotooPillButton {
                    pill.isToggledOn = isMatch
                    pill.applyTheme()
                } else {
                    btn.contentTintColor = isMatch ? theme.accent : theme.inkSecondary
                }
            }
        }
    }

    private func makeFormLabel(_ title: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.alignment = .right
        lbl.textColor = AppState.shared.resolvedTheme.inkSecondary
        return lbl
    }

    private func relayout() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        let W: CGFloat = 540
        let labelX: CGFloat = 32
        let labelW: CGFloat = 84
        let fieldX: CGFloat = 124
        let fieldW: CGFloat = W - fieldX - 32

        let showGoogleGuide = !hasBundledGoogleOAuth && showGoogleCustomOAuthSection
        let googleGuideH: CGFloat = showGoogleGuide ? 62 : 0
        let googleCustomOAuthH: CGFloat = showGoogleCustomOAuthSection ? 72 : 0
        let googleManualH: CGFloat = showGoogleManualSection ? 72 : 0
        let panManualH: CGFloat = showPanManualSection ? 38 : 0
        let advH: CGFloat = showAdvancedSection ? 40 : 0
        let hasQuota = !quotaLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let statusCardH: CGFloat = hasQuota ? 52 : 36

        let formH: CGFloat =
            (selectedProvider == .googleDrive)
            ? (122 + googleGuideH + googleCustomOAuthH + googleManualH)
            : (190 + panManualH)
        let cardContentH: CGFloat = 12 + formH + 26 + advH + 30 + 12
        let contentH: CGFloat = 52 + (statusCardH + 8) + cardContentH + 54
        let targetFrameSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: W, height: contentH)).size

        var frame = win.frame
        if abs(frame.size.width - targetFrameSize.width) > 0.5 || abs(frame.size.height - targetFrameSize.height) > 0.5 {
            let topY = frame.maxY
            frame.size = targetFrameSize
            frame.origin.y = topY - frame.height
            isProgrammaticFrameUpdate = true
            win.setFrame(frame, display: win.isVisible)
            isProgrammaticFrameUpdate = false
        }

        let ch = content.bounds.height
        var y = ch - 40

        providerSegmented.frame = NSRect(x: 16, y: y, width: W - 32, height: 28)
        y -= 10

        let cardBottom = y - cardContentH
        formCard.frame = NSRect(x: 16, y: cardBottom, width: W - 32, height: cardContentH)
        y -= 12

        // 表单区域
        googleFormBox.isHidden = (selectedProvider != .googleDrive)
        panFormBox.isHidden = (selectedProvider != .cloud123)

        if selectedProvider == .googleDrive {
            googleFormBox.frame = NSRect(x: 0, y: y - formH, width: W, height: formH)
            layoutFormRows(
                in: googleFormBox,
                rows: [
                    ("显示名称", googleNameField)
                ],
                labelX: labelX,
                labelW: labelW,
                fieldX: fieldX,
                fieldW: fieldW,
                theme: theme
            )
            var gy = formH - 60
            googleOAuthBtn.frame = NSRect(x: fieldX, y: gy, width: 226, height: 26)
            gy -= 30

            googleCustomOAuthToggleBtn.symbolName = showGoogleCustomOAuthSection ? "chevron.down" : "chevron.right"
            googleCustomOAuthToggleBtn.horizontalPadding = 4
            let gCustomW = min(fieldW, ceil(googleCustomOAuthToggleBtn.intrinsicContentSize.width))
            googleCustomOAuthToggleBtn.frame = NSRect(x: fieldX - 4, y: gy, width: gCustomW, height: 22)

            googleOAuthGuideBox.isHidden = !showGoogleGuide
            if showGoogleGuide {
                gy -= googleGuideH
                googleOAuthGuideBox.frame = NSRect(x: 0, y: gy, width: W, height: googleGuideH)
                googleOAuthGuideLabel.frame = NSRect(x: fieldX, y: 26, width: fieldW, height: 32)
                googleOAuthGuideBtn.horizontalPadding = 4
                let gGuideW = min(fieldW, ceil(googleOAuthGuideBtn.intrinsicContentSize.width))
                googleOAuthGuideBtn.frame = NSRect(x: fieldX - 4, y: 2, width: gGuideW, height: 22)
            }

            googleCustomOAuthBox.isHidden = !showGoogleCustomOAuthSection
            if showGoogleCustomOAuthSection {
                gy -= googleCustomOAuthH
                googleCustomOAuthBox.frame = NSRect(x: 0, y: gy, width: W, height: googleCustomOAuthH)
                layoutSubBoxRows(
                    in: googleCustomOAuthBox,
                    fields: [(googleClientIDField, 38), (googleClientSecretField, 4)],
                    labelX: labelX,
                    labelW: labelW,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    theme: theme
                )
            }
            gy -= 26

            googleManualToggleBtn.symbolName = showGoogleManualSection ? "chevron.down" : "chevron.right"
            googleManualToggleBtn.horizontalPadding = 4
            let gManualW = ceil(googleManualToggleBtn.intrinsicContentSize.width)
            googleManualToggleBtn.frame = NSRect(x: fieldX - 4, y: gy, width: gManualW, height: 22)

            googleManualBox.isHidden = !showGoogleManualSection
            if showGoogleManualSection {
                googleManualBox.frame = NSRect(x: 0, y: 0, width: W, height: googleManualH)
                layoutSubBoxRows(
                    in: googleManualBox,
                    fields: [(googleAccessTokenField, 38), (googleRefreshTokenField, 4)],
                    labelX: labelX,
                    labelW: labelW,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    theme: theme
                )
            }
        } else {
            panFormBox.frame = NSRect(x: 0, y: y - formH, width: W, height: formH)
            layoutFormRows(
                in: panFormBox,
                rows: [
                    ("显示名称", panNameField),
                    ("Client ID", panClientIDField),
                    ("Client Secret", panClientSecretField),
                ],
                labelX: labelX,
                labelW: labelW,
                fieldX: fieldX,
                fieldW: fieldW,
                theme: theme
            )
            let btnY = formH - 128
            panAuthBtn.frame = NSRect(x: fieldX, y: btnY, width: 196, height: 26)
            panGuideBtn.horizontalPadding = 4
            let pGuideW = min(fieldW, ceil(panGuideBtn.intrinsicContentSize.width))
            panGuideBtn.frame = NSRect(x: fieldX - 4, y: btnY - 28, width: pGuideW, height: 22)
            panManualToggleBtn.symbolName = showPanManualSection ? "chevron.down" : "chevron.right"
            panManualToggleBtn.horizontalPadding = 4
            let pManualW = ceil(panManualToggleBtn.intrinsicContentSize.width)
            panManualToggleBtn.frame = NSRect(x: fieldX - 4, y: btnY - 54, width: pManualW, height: 22)

            panManualBox.isHidden = !showPanManualSection
            if showPanManualSection {
                panManualBox.frame = NSRect(x: 0, y: 0, width: W, height: panManualH)
                layoutSubBoxRows(
                    in: panManualBox,
                    fields: [(panAccessTokenField, 6)],
                    labelX: labelX,
                    labelW: labelW,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    theme: theme
                )
            }
        }

        y -= (formH - 2)

        advancedToggleBtn.symbolName = showAdvancedSection ? "chevron.down" : "chevron.right"
        advancedToggleBtn.horizontalPadding = 4
        let advW = ceil(advancedToggleBtn.intrinsicContentSize.width)
        advancedToggleBtn.frame = NSRect(x: fieldX - 4, y: y - 22, width: advW, height: 22)
        y -= 26

        advancedBox.isHidden = !showAdvancedSection
        if showAdvancedSection {
            advancedBox.frame = NSRect(x: 0, y: y - advH, width: W, height: advH)
            layoutSubBoxRows(
                in: advancedBox,
                fields: [(customBaseURLField, 6)],
                labelX: labelX,
                labelW: labelW,
                fieldX: fieldX,
                fieldW: fieldW,
                theme: theme
            )
            y -= advH
        }

        y -= 8
        colorLabel.frame = NSRect(x: labelX, y: y - 18, width: labelW, height: 16)
        colorStack.frame = NSRect(x: fieldX, y: y - 19, width: fieldW, height: 18)

        let statusY = cardBottom - 6 - statusCardH
        statusCard.frame = NSRect(x: 16, y: statusY, width: W - 32, height: statusCardH)
        let indicatorY = hasQuota ? (statusCardH - 22) : floor((statusCardH - 15) / 2)
        authSpinner.frame = NSRect(x: 6, y: indicatorY, width: 15, height: 15)
        statusIcon.frame = NSRect(x: 6, y: indicatorY, width: 15, height: 15)
        let textX: CGFloat = 27
        if hasQuota {
            statusLabel.frame = NSRect(x: textX, y: 22, width: statusCard.bounds.width - textX - 8, height: 22)
            quotaLabel.isHidden = false
            quotaLabel.frame = NSRect(x: textX, y: 6, width: statusCard.bounds.width - textX - 8, height: 15)
        } else {
            statusLabel.frame = NSRect(x: textX, y: 0, width: statusCard.bounds.width - textX - 8, height: statusCardH)
            quotaLabel.isHidden = true
            quotaLabel.frame = .zero
        }

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        testQuotaBtn.frame = NSRect(x: 16, y: 11, width: 170, height: 28)
        cancelBtn.frame = NSRect(x: W - 196, y: 11, width: 76, height: 28)
        saveBtn.frame = NSRect(x: W - 112, y: 11, width: 96, height: 28)
        rebuildKeyViewLoop()
    }

    private func layoutFormRows(
        in container: NSView,
        rows: [(String, GotooCapsuleTextField)],
        labelX: CGFloat,
        labelW: CGFloat,
        fieldX: CGFloat,
        fieldW: CGFloat,
        theme: ResolvedTheme
    ) {
        container.subviews.filter { ($0 as? NSTextField)?.isEditable == false }.forEach { $0.removeFromSuperview() }
        var rowY = container.bounds.height - 28
        for (title, field) in rows {
            let lbl = makeFormLabel(title)
            lbl.textColor = theme.inkSecondary
            lbl.frame = NSRect(x: labelX, y: rowY + 4, width: labelW, height: 16)
            container.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)
            field.frame = NSRect(x: fieldX, y: rowY, width: fieldW, height: 26)
            rowY -= 34
        }
    }

    private func layoutSubBoxRows(
        in container: NSView,
        fields: [(GotooCapsuleTextField, CGFloat)],
        labelX: CGFloat,
        labelW: CGFloat,
        fieldX: CGFloat,
        fieldW: CGFloat,
        theme: ResolvedTheme
    ) {
        let labels = container.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isEditable }
        for (idx, (field, y)) in fields.enumerated() {
            if let lbl = labels[safe: idx] {
                lbl.textColor = theme.inkSecondary
                lbl.frame = NSRect(x: labelX, y: y + 4, width: labelW, height: 16)
                GotooAccessibilityHelpers.associateLabel(lbl, with: field)
            }
            field.frame = NSRect(x: fieldX, y: y, width: fieldW, height: 26)
        }
    }

    // MARK: - 事件与状态

    internal enum StatusTone {
        case info
        case success
        case warning
        case error
    }

    internal func setStatusForTesting(_ text: String, kind: StatusTone, spinning: Bool = false) {
        setStatus(text, kind: kind, spinning: spinning, announce: true)
    }

    private func setStatus(_ text: String, kind: StatusTone, spinning: Bool = false, announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        let symbolName: String
        let iconTint: NSColor
        let priority: NSAccessibilityPriorityLevel
        switch kind {
        case .info:
            statusLabel.textColor = theme.inkSecondary
            symbolName = "checkmark.icloud"
            iconTint = theme.inkTertiary
            priority = .low
        case .success:
            statusLabel.textColor = theme.success
            symbolName = "checkmark.circle.fill"
            iconTint = theme.success
            priority = .medium
        case .warning:
            statusLabel.textColor = theme.warning
            symbolName = "exclamationmark.triangle.fill"
            iconTint = theme.warning
            priority = .high
        case .error:
            statusLabel.textColor = theme.danger
            symbolName = "xmark.circle.fill"
            iconTint = theme.danger
            priority = .high
        }
        statusLabel.setAccessibleStatus(
            text,
            priority: priority,
            channel: .cloudDrive,
            service: announcementService,
            element: window,
            announce: announce
        )
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        statusIcon.contentTintColor = iconTint
        statusIcon.isHidden = spinning
        if spinning {
            authSpinner.isHidden = false
            authSpinner.startAnimation(nil)
        } else {
            authSpinner.stopAnimation(nil)
            authSpinner.isHidden = true
        }
        let hasQuota = !quotaLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuota == quotaLabel.isHidden {
            relayout()
        }
    }

    private func updateQuotaPreview(_ quota: CloudQuotaInfo) {
        let usedStr = FileSizeFormatter.formatSystem(quota.usedBytes)
        let totalStr = quota.totalBytes.map { FileSizeFormatter.formatSystem($0) } ?? "未限制"
        let who = (quota.accountEmailOrName?.isEmpty == false) ? "\(quota.accountEmailOrName!) · " : ""
        quotaLabel.stringValue = "\(who)已用 \(usedStr) / 总计 \(totalStr)"
        relayout()
    }

    private func validateCustomBaseURLIfPresent() -> Bool {
        let raw = customBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return true }
        do {
            _ = try CloudURLValidator.validateBaseURL(raw, purpose: "自定义服务器地址")
            return true
        } catch let err as FileOpError {
            setStatus("自定义服务器地址无效：\(err.message)", kind: .error)
            return false
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "校验自定义服务器地址")
            setStatus(mapped.inlineSummary, kind: .error)
            return false
        }
    }

    private func currentAccountDraft(id: UUID) -> CloudDriveAccount {
        let customBase = customBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch selectedProvider {
        case .googleDrive:
            let name = googleNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = googleClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return CloudDriveAccount(
                id: id,
                provider: .googleDrive,
                displayName: name.isEmpty ? "我的 Google Drive" : name,
                accountIdentifier: resolvedIdentifier,
                customClientID: clientID.isEmpty ? nil : clientID,
                customBaseURL: customBase.isEmpty ? nil : customBase,
                rootFolderID: editingRootFolderID ?? CloudProviderKind.googleDrive.rootFolderID,
                isEnabled: true,
                lastQuota: lastQuota,
                createdAt: editingCreatedAt ?? Date()
            )
        case .cloud123:
            let name = panNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = panClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return CloudDriveAccount(
                id: id,
                provider: .cloud123,
                displayName: name.isEmpty ? "我的 123云盘" : name,
                accountIdentifier: resolvedIdentifier,
                customClientID: clientID.isEmpty ? nil : clientID,
                customBaseURL: customBase.isEmpty ? nil : customBase,
                rootFolderID: editingRootFolderID ?? CloudProviderKind.cloud123.rootFolderID,
                isEnabled: true,
                lastQuota: lastQuota,
                createdAt: editingCreatedAt ?? Date()
            )
        }
    }

    @objc private func openGoogleOAuthSetupGuideClicked() {
        NSWorkspace.shared.open(Self.googleOAuthSetupGuideURL)
    }

    @objc private func openPan123SetupGuideClicked() {
        NSWorkspace.shared.open(Self.pan123SetupGuideURL)
    }

    @objc private func toggleGoogleCustomOAuthSection() {
        showGoogleCustomOAuthSection.toggle()
        relayout()
    }

    @objc private func toggleGoogleManualSection() {
        showGoogleManualSection.toggle()
        relayout()
    }

    @objc private func togglePanManualSection() {
        showPanManualSection.toggle()
        relayout()
    }

    @objc private func toggleAdvancedSection() {
        showAdvancedSection.toggle()
        relayout()
    }

    @objc private func pickColor(_ sender: NSButton) {
        let raw = sender.identifier?.rawValue ?? ""
        selectedColorHex = raw.isEmpty ? nil : raw
        updateColorSelectionUI()
    }

    @objc private func cancelClicked() {
        announcementService.cancelPending(for: .cloudDrive)
        authTask?.cancel()
        window?.close()
    }

    @objc private func startGoogleOAuthClicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let clientID = effectiveGoogleClientID()
        guard !clientID.isEmpty else {
            showGoogleCustomOAuthSection = true
            updateGoogleOAuthButtonState()
            relayout()
            setStatus("请先填写自定义 Google OAuth Client ID（桌面应用凭据）", kind: .error)
            return
        }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let secret = googleClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = currentAccountDraft(id: accountID)
        let service = AppState.shared.cloudDriveService
        service.googleClient.saveClientSecret(secret.isEmpty ? nil : secret, accountID: accountID)

        authTask?.cancel()
        setStatus("正在打开浏览器登录 Google 账号…", kind: .info, spinning: true)
        quotaLabel.stringValue = ""

        authTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let authRes = await service.authenticateGoogleDrive(
                account: draft,
                clientID: clientID,
                clientSecret: secret.isEmpty ? nil : secret
            )
            if Task.isCancelled { return }
            switch authRes {
            case .failure(let err):
                self.setStatus("Google 授权失败：\(err.message)", kind: .error)
            case .success:
                self.setStatus("授权成功，正在读取 Google Drive 配额…", kind: .info, spinning: true)
                let quotaRes = await service.fetchQuota(account: draft)
                if Task.isCancelled { return }
                switch quotaRes {
                case .success(let quota):
                    self.lastQuota = quota
                    if let email = quota.accountEmailOrName, !email.isEmpty {
                        self.resolvedIdentifier = email
                    }
                    self.updateQuotaPreview(quota)
                    self.setStatus("✓ Google Drive 授权并验证成功", kind: .success)
                case .failure(let err):
                    self.setStatus("✓ 已获取授权令牌，但读取配额失败：\(err.message)", kind: .warning)
                }
            }
        }
    }

    @objc private func authenticatePan123Clicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let clientID = panClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = panClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            setStatus("请先填写 123云盘 Client ID 与 Client Secret（可点击上方指南前往 123云盘开放平台申请）", kind: .error)
            return
        }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let draft = currentAccountDraft(id: accountID)
        let service = AppState.shared.cloudDriveService

        authTask?.cancel()
        setStatus("正在验证 123云盘账号信息…", kind: .info, spinning: true)
        quotaLabel.stringValue = ""

        authTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let authRes = await service.authenticatePan123(
                account: draft,
                clientID: clientID,
                clientSecret: clientSecret
            )
            if Task.isCancelled { return }
            switch authRes {
            case .failure(let err):
                self.setStatus("123云盘认证失败：\(err.message)", kind: .error)
            case .success:
                self.setStatus("登录成功，正在读取云盘空间配额…", kind: .info, spinning: true)
                let quotaRes = await service.fetchQuota(account: draft)
                if Task.isCancelled { return }
                switch quotaRes {
                case .success(let quota):
                    self.lastQuota = quota
                    if let name = quota.accountEmailOrName, !name.isEmpty {
                        self.resolvedIdentifier = name
                    }
                    self.updateQuotaPreview(quota)
                    self.setStatus("✓ 123云盘连接并验证成功", kind: .success)
                case .failure(let err):
                    self.setStatus("✓ 登录凭证有效，但读取空间配额失败：\(err.message)", kind: .warning)
                }
            }
        }
    }

    @objc private func testQuotaClicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let service = AppState.shared.cloudDriveService

        if selectedProvider == .googleDrive {
            let manualAccess = googleAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let manualRefresh = googleRefreshTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = googleClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = currentAccountDraft(id: accountID)
            if !manualAccess.isEmpty {
                service.saveGoogleDirectToken(
                    account: draft,
                    accessToken: manualAccess,
                    refreshToken: manualRefresh.isEmpty ? nil : manualRefresh,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            } else if !secret.isEmpty {
                service.googleClient.saveClientSecret(secret, accountID: accountID)
            }
            guard service.hasCredentialsOrToken(for: draft) else {
                setStatus("请先在浏览器中完成登录，或在高级选项中填写访问凭证", kind: .error)
                return
            }
            runQuotaCheck(for: draft)
        } else {
            let directToken = panAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = panClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientSecret = panClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = currentAccountDraft(id: accountID)

            if !directToken.isEmpty {
                service.savePan123DirectToken(account: draft, accessToken: directToken)
                runQuotaCheck(for: draft)
            } else if !clientID.isEmpty && !clientSecret.isEmpty {
                authenticatePan123Clicked()
            } else if service.hasCredentialsOrToken(for: draft) {
                runQuotaCheck(for: draft)
            } else {
                setStatus("请先填写 123云盘应用 ID 与密钥，或填写访问凭证", kind: .error)
            }
        }
    }

    private func runQuotaCheck(for draft: CloudDriveAccount) {
        let service = AppState.shared.cloudDriveService
        authTask?.cancel()
        setStatus("正在测试连接并读取配额…", kind: .info, spinning: true)
        authTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let res = await service.fetchQuota(account: draft)
            if Task.isCancelled { return }
            switch res {
            case .success(let quota):
                self.lastQuota = quota
                if let who = quota.accountEmailOrName, !who.isEmpty {
                    self.resolvedIdentifier = who
                }
                self.updateQuotaPreview(quota)
                self.setStatus("✓ 连接正常，配额读取成功", kind: .success)
            case .failure(let err):
                self.setStatus("连接测试失败：\(err.message)", kind: .error)
            }
        }
    }

    @objc private func saveClicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let service = AppState.shared.cloudDriveService

        if selectedProvider == .googleDrive {
            let manualAccess = googleAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let manualRefresh = googleRefreshTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = googleClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = currentAccountDraft(id: accountID)

            if !manualAccess.isEmpty {
                service.saveGoogleDirectToken(
                    account: draft,
                    accessToken: manualAccess,
                    refreshToken: manualRefresh.isEmpty ? nil : manualRefresh,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            } else {
                service.googleClient.saveClientSecret(secret.isEmpty ? nil : secret, accountID: accountID)
            }

            guard service.hasCredentialsOrToken(for: draft) else {
                setStatus("请先点击「在浏览器中登录 Google」，或在高级选项中填写访问凭证", kind: .error)
                return
            }
            finalizeSave(account: draft)
        } else {
            let directToken = panAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = panClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientSecret = panClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            var draft = currentAccountDraft(id: accountID)

            if !directToken.isEmpty {
                service.savePan123DirectToken(account: draft, accessToken: directToken)
            }
            if !clientID.isEmpty && !clientSecret.isEmpty {
                service.pan123Client.saveCredentials(clientID: clientID, clientSecret: clientSecret, accountID: accountID)
            }

            if service.pan123Client.loadToken(accountID: accountID) != nil {
                finalizeSave(account: draft)
                return
            }

            guard !clientID.isEmpty && !clientSecret.isEmpty else {
                setStatus("请填写 123云盘应用 ID 与密钥，或填写访问凭证", kind: .error)
                return
            }

            authTask?.cancel()
            setStatus("正在验证 123云盘凭据并保存…", kind: .info, spinning: true)
            authTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let authRes = await service.authenticatePan123(account: draft, clientID: clientID, clientSecret: clientSecret)
                if Task.isCancelled { return }
                switch authRes {
                case .failure(let err):
                    self.setStatus("保存前认证失败：\(err.message)", kind: .error)
                case .success:
                    if case .success(let quota) = await service.fetchQuota(account: draft) {
                        draft.lastQuota = quota
                        if let who = quota.accountEmailOrName, !who.isEmpty {
                            draft.accountIdentifier = who
                        }
                    }
                    self.finalizeSave(account: draft)
                }
            }
        }
    }

    private func finalizeSave(account: CloudDriveAccount) {
        AppState.shared.saveCloudAccount(account)
        AppState.shared.setLocationColor(selectedColorHex, forLocationKey: "cloud:\(account.id.uuidString)")
        AppState.shared.setStatus("已连接云盘：\(account.displayName)", severity: .success)
        onAccountSaved?(account)
        window?.close()
    }
}
