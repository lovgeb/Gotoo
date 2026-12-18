import AppKit

/// 连接云盘窗口（Google Drive 主推 + 123云盘 次选，凭据与令牌仅存 macOS Keychain）。
@MainActor
public final class CloudDriveWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onAccountSaved: ((CloudDriveAccount) -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public static let googleOAuthSetupGuideURL = URL(string: "https://console.cloud.google.com/apis/credentials")!
    public static let pan123SetupGuideURL = URL(string: "https://www.123pan.com/developer")!
    private static let displayNameFieldTitle = "显示名称"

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
    private let googleCustomOAuthToggleBtn = GotooPillButton(title: "自定义登录凭据（可选，默认使用内置配置）", symbol: "chevron.right", style: .ghost)
    private let googleOAuthGuideBox = NSView(frame: .zero)
    private let googleOAuthGuideLabel = NSTextField(
        wrappingLabelWithString: "当前构建未内置 Google 登录配置。请前往 Google Cloud Console 创建「桌面应用」凭据，并填入下方应用 ID 与密钥："
    )
    private let googleOAuthGuideBtn = GotooPillButton(title: "打开 Google Cloud Console 创建凭据 ↗", symbol: "safari", style: .ghost)
    private let googleCustomOAuthBox = NSView(frame: .zero)
    private let googleClientIDField = GotooCapsuleTextField(frame: .zero)
    private let googleClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let googleOAuthBtn = GotooPillButton(title: "使用浏览器登录并授权", symbol: "safari", style: .accent)
    private let googleManualToggleBtn = GotooPillButton(title: "手动填写访问凭证（备用）", symbol: "chevron.right", style: .ghost)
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
            hasBundledGoogleOAuth ? "请选择云盘服务并完成授权连接" : "当前构建未内置 Google 登录配置，请先填写自定义凭据",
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

    internal func setSectionsExpandedForTesting(
        googleCustomOAuth: Bool? = nil,
        googleManual: Bool? = nil,
        panManual: Bool? = nil,
        advanced: Bool? = nil
    ) {
        if let googleCustomOAuth {
            showGoogleCustomOAuthSection = googleCustomOAuth
        }
        if let googleManual {
            showGoogleManualSection = googleManual
        }
        if let panManual {
            showPanManualSection = panManual
        }
        if let advanced {
            showAdvancedSection = advanced
        }
        relayout()
    }

    internal func setQuotaForTesting(_ quota: CloudQuotaInfo) {
        updateQuotaPreview(quota)
    }

    internal var disclosureAndGuideButtonsForTesting: [NSButton] {
        let candidates: [NSButton] =
            (selectedProvider == .googleDrive)
            ? [googleCustomOAuthToggleBtn, googleOAuthGuideBtn, googleManualToggleBtn, advancedToggleBtn]
            : [panGuideBtn, panManualToggleBtn, advancedToggleBtn]
        return candidates.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    internal var colorPickerButtonsForTesting: [(hex: String?, button: NSButton)] { colorButtons }

    internal var colorPickerStackForTesting: NSStackView { colorStack }

    internal func selectColorForTesting(_ hex: String?) {
        guard
            let target = colorButtons.first(where: { item in
                if let itemHex = item.hex, let targetHex = hex {
                    return itemHex.caseInsensitiveCompare(targetHex) == .orderedSame
                }
                return item.hex == nil && hex == nil
            })
        else {
            return
        }
        pickColor(target.button)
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

    public func applyTextScale() {
        if let content = window?.contentView {
            DesignTokens.refreshFonts(in: content)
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
        applyTextScale()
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
        statusLabel.maximumNumberOfLines = 0
        statusLabel.cell?.wraps = true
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
        googleNameField.setAccessibilityLabel(Self.displayNameFieldTitle)
        if hasBundledGoogleOAuth {
            googleClientIDField.placeholderString = "可选自定义 Client ID（留空使用内置配置）"
            googleClientSecretField.placeholderString = "可选 Client Secret（存系统钥匙串）"
            googleCustomOAuthToggleBtn.title = "自定义登录凭据（可选，默认使用内置配置）"
        } else {
            googleClientIDField.placeholderString = "必填：Google 桌面应用 Client ID"
            googleClientSecretField.placeholderString = "建议填写：Google 桌面应用 Client Secret（存系统钥匙串）"
            googleCustomOAuthToggleBtn.title = "自定义 Google 登录凭据（当前构建需手动配置）"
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
        panNameField.setAccessibilityLabel(Self.displayNameFieldTitle)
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
        colorStack.spacing = DesignTokens.compactControlGap
        colorStack.alignment = .centerY
        colorStack.setAccessibilityRole(.radioGroup)
        colorStack.setAccessibilityLabel(colorLabel.stringValue)

        let defaultBtn = GotooPillButton(title: "默认", style: .neutral, isToggleable: true)
        defaultBtn.controlSize = .mini
        defaultBtn.font = DesignTokens.fontMicro(10)
        defaultBtn.horizontalPadding = 8
        defaultBtn.verticalPadding = 2
        defaultBtn.toolTip = defaultBtn.title
        defaultBtn.setAccessibilityLabel(defaultBtn.title)
        defaultBtn.target = self
        defaultBtn.action = #selector(pickColor(_:))
        defaultBtn.identifier = NSUserInterfaceItemIdentifier("")
        colorStack.addArrangedSubview(defaultBtn)
        colorButtons.append((nil, defaultBtn))

        for opt in LocationColorPalette.options {
            let swatchColor = LocationColorPalette.nsColor(fromHex: opt.hex) ?? .systemBlue
            let btn = GotooHoverButton(title: "", target: self, action: #selector(pickColor(_:)))
            btn.isBordered = false
            btn.imagePosition = .imageOnly
            btn.minimumTargetSize = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
            if let img = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: opt.name) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                btn.image = configured
            }
            btn.contentTintColor = swatchColor
            btn.toolTip = opt.name
            btn.setAccessibilityLabel(opt.name)
            btn.identifier = NSUserInterfaceItemIdentifier(opt.hex)
            colorStack.addArrangedSubview(btn)
            colorButtons.append((opt.hex, btn))
        }
    }

    private func updateColorSelectionUI(postNotification: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        for (hex, btn) in colorButtons {
            let isMatch: Bool
            if let hex {
                isMatch = selectedColorHex?.caseInsensitiveCompare(hex) == .orderedSame
                if let hoverBtn = btn as? GotooHoverButton {
                    hoverBtn.tagSelectionState = isMatch ? .on : .off
                    hoverBtn.tagRingColor = LocationColorPalette.nsColor(fromHex: hex) ?? theme.accent
                }
            } else {
                isMatch = (selectedColorHex == nil)
                if let pill = btn as? GotooPillButton {
                    pill.isToggledOn = isMatch
                    pill.applyTheme()
                } else {
                    btn.contentTintColor = isMatch ? theme.accent : theme.inkSecondary
                }
            }
            btn.state = isMatch ? .on : .off
            btn.setAccessibilitySelected(isMatch)
            btn.setAccessibilityValue(isMatch ? "已选" : "未选")
            if postNotification && isMatch {
                NSAccessibility.post(element: btn, notification: .valueChanged)
            }
        }
        if postNotification {
            NSAccessibility.post(element: colorStack, notification: .valueChanged)
        }
    }

    private func makeFormLabel(_ title: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.alignment = .right
        lbl.textColor = AppState.shared.resolvedTheme.inkSecondary
        return lbl
    }

    private func measuredWrappedHeight(for label: NSTextField, width: CGFloat, minimumHeight: CGFloat) -> CGFloat {
        let text = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, width > 1 else { return minimumHeight }
        let font = label.font ?? DesignTokens.fontSmall(11.5)
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let lineH = ceil(font.ascender - font.descender + font.leading)
        return max(minimumHeight, max(ceil(rect.height), lineH) + 4)
    }

    private func compactButtonHeight(_ button: NSButton) -> CGFloat {
        max(DesignTokens.minPointerTarget, ceil(button.intrinsicContentSize.height))
    }

    private func relayout() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.activeTextScale
        let compactGap = DesignTokens.compactControlGap
        let minTarget = DesignTokens.minPointerTarget

        let labelX: CGFloat = 32
        let labelW = DesignTokens.scaledDimension(84)
        let fieldX = labelX + labelW + 8

        let footerGap: CGFloat = 8
        let testQuotaW = max(DesignTokens.scaledDimension(170), ceil(testQuotaBtn.intrinsicContentSize.width))
        let cancelW = max(DesignTokens.scaledDimension(76), ceil(cancelBtn.intrinsicContentSize.width))
        let saveW = max(DesignTokens.scaledDimension(96), ceil(saveBtn.intrinsicContentSize.width))
        let footerRequiredW = 16 + testQuotaW + 16 + cancelW + footerGap + saveW + 16

        let defaultColorBtnSize = colorButtons.first?.button.intrinsicContentSize ?? NSSize(width: 40, height: minTarget)
        let swatchCount = CGFloat(max(0, colorButtons.count - 1))
        let colorStackMinW =
            max(minTarget, ceil(defaultColorBtnSize.width))
            + swatchCount * minTarget
            + swatchCount * compactGap
        let formRequiredW = fieldX + max(384, ceil(colorStackMinW)) + 32

        let W: CGFloat = scale <= 1.0 ? 540 : max(540, ceil(max(formRequiredW, footerRequiredW)))
        let fieldW: CGFloat = W - fieldX - 32

        let segH = max(DesignTokens.scaledDimension(28), ceil(providerSegmented.intrinsicContentSize.height))
        let fieldH: CGFloat =
            scale <= 1.0
            ? 26
            : max(DesignTokens.scaledDimension(26), ceil(googleNameField.intrinsicContentSize.height))
        let labelFont = DesignTokens.fontSmall(11.5)
        let labelLineH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
        let formLabelH = max(DesignTokens.scaledDimension(16), labelLineH + 2)
        let rowGap: CGFloat = scale <= 1.0 ? 6 : 8
        let rowStep = fieldH + rowGap
        let subRowGap: CGFloat = scale <= 1.0 ? 2 : 4
        let subRowStep = fieldH + subRowGap

        let googleOAuthBtnH = max(DesignTokens.scaledDimension(26), ceil(googleOAuthBtn.intrinsicContentSize.height))
        let panAuthBtnH = max(DesignTokens.scaledDimension(26), ceil(panAuthBtn.intrinsicContentSize.height))

        googleCustomOAuthToggleBtn.symbolName = showGoogleCustomOAuthSection ? "chevron.down" : "chevron.right"
        googleCustomOAuthToggleBtn.horizontalPadding = 4
        let gCustomToggleH = compactButtonHeight(googleCustomOAuthToggleBtn)

        googleOAuthGuideBtn.horizontalPadding = 4
        let gGuideBtnH = compactButtonHeight(googleOAuthGuideBtn)

        googleManualToggleBtn.symbolName = showGoogleManualSection ? "chevron.down" : "chevron.right"
        googleManualToggleBtn.horizontalPadding = 4
        let gManualToggleH = compactButtonHeight(googleManualToggleBtn)

        panGuideBtn.horizontalPadding = 4
        let pGuideBtnH = compactButtonHeight(panGuideBtn)

        panManualToggleBtn.symbolName = showPanManualSection ? "chevron.down" : "chevron.right"
        panManualToggleBtn.horizontalPadding = 4
        let pManualToggleH = compactButtonHeight(panManualToggleBtn)

        advancedToggleBtn.symbolName = showAdvancedSection ? "chevron.down" : "chevron.right"
        advancedToggleBtn.horizontalPadding = 4
        let advToggleH = compactButtonHeight(advancedToggleBtn)

        let showGoogleGuide = !hasBundledGoogleOAuth && showGoogleCustomOAuthSection
        let googleGuideLabelH =
            showGoogleGuide
            ? measuredWrappedHeight(for: googleOAuthGuideLabel, width: fieldW, minimumHeight: DesignTokens.scaledDimension(26))
            : 0
        let googleGuideH: CGFloat = showGoogleGuide ? (googleGuideLabelH + compactGap + gGuideBtnH) : 0
        let googleCustomOAuthH: CGFloat = showGoogleCustomOAuthSection ? (fieldH * 2 + subRowGap + 2) : 0
        let googleManualH: CGFloat = showGoogleManualSection ? (fieldH * 2 + subRowGap + 2) : 0
        let panManualH: CGFloat = showPanManualSection ? (fieldH + 12) : 0
        let advH: CGFloat = showAdvancedSection ? (fieldH + 12) : 0

        let googleFormH: CGFloat =
            fieldH
            + rowGap + googleOAuthBtnH
            + (scale <= 1.0 ? 4 : 6) + gCustomToggleH
            + (showGoogleGuide ? (compactGap + googleGuideH) : 0)
            + (showGoogleCustomOAuthSection ? (compactGap + googleCustomOAuthH) : 0)
            + compactGap + gManualToggleH
            + (showGoogleManualSection ? (compactGap + googleManualH) : 0)

        let panFormH: CGFloat =
            3 * fieldH + 2 * rowGap
            + rowGap + panAuthBtnH
            + (scale <= 1.0 ? 4 : 6) + pGuideBtnH
            + compactGap + pManualToggleH
            + (showPanManualSection ? (compactGap + panManualH) : 0)

        let formH: CGFloat = (selectedProvider == .googleDrive) ? googleFormH : panFormH

        let colorStackH = max(minTarget, ceil(defaultColorBtnSize.height))
        let colorRowH = max(colorStackH, formLabelH)

        let hasQuota = !quotaLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let textX: CGFloat = 27
        let statusTextW = max(120, (W - 32) - textX - 8)
        let statusTextH = measuredWrappedHeight(
            for: statusLabel,
            width: statusTextW,
            minimumHeight: DesignTokens.scaledDimension(22)
        )
        let quotaFont = quotaLabel.font ?? DesignTokens.fontMonoDigits(11)
        let quotaLineH = ceil(quotaFont.ascender - quotaFont.descender + quotaFont.leading)
        let quotaH = max(DesignTokens.scaledDimension(15), quotaLineH + 2)
        let statusCardH: CGFloat =
            hasQuota
            ? max(DesignTokens.scaledDimension(48), statusTextH + quotaH + 8)
            : max(DesignTokens.scaledDimension(32), statusTextH + 4)

        let footerBtnH = max(
            DesignTokens.scaledDimension(28),
            max(
                ceil(testQuotaBtn.intrinsicContentSize.height),
                max(ceil(cancelBtn.intrinsicContentSize.height), ceil(saveBtn.intrinsicContentSize.height))
            )
        )
        let footerPad: CGFloat = scale <= 1.0 ? 14 : 18
        let footerH = footerBtnH + footerPad
        let footerAreaH = footerH

        let cardPadV: CGFloat = scale <= 1.0 ? 6 : 8
        let colorGap: CGFloat = scale <= 1.0 ? 4 : 6
        let statusGap: CGFloat = scale <= 1.0 ? 4 : 6
        let topPad: CGFloat = scale <= 1.0 ? 8 : 10
        let cardContentH: CGFloat =
            cardPadV + formH
            + compactGap + advToggleH
            + (showAdvancedSection ? (compactGap + advH) : 0)
            + colorGap + colorRowH
            + cardPadV
        let topAreaH: CGFloat = topPad + segH + topPad
        let contentH: CGFloat = topAreaH + cardContentH + statusGap + statusCardH + footerAreaH
        let targetFrameSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: W, height: contentH)).size

        var frame = win.frame
        if abs(frame.size.width - targetFrameSize.width) > 0.5 || abs(frame.size.height - targetFrameSize.height) > 0.5 {
            let topY = frame.maxY
            frame.size = targetFrameSize
            frame.origin.y = topY - frame.height
            if let visible = (win.screen ?? NSScreen.main)?.visibleFrame {
                if frame.maxY > visible.maxY {
                    frame.origin.y = visible.maxY - frame.height
                }
                if frame.minY < visible.minY {
                    frame.origin.y = min(visible.minY, visible.maxY - frame.height)
                }
                if frame.maxX > visible.maxX {
                    frame.origin.x = visible.maxX - frame.width
                }
                if frame.minX < visible.minX {
                    frame.origin.x = visible.minX
                }
            }
            isProgrammaticFrameUpdate = true
            win.setFrame(frame, display: win.isVisible)
            isProgrammaticFrameUpdate = false
        }

        let ch = content.bounds.height
        var y = ch - topPad - segH

        providerSegmented.frame = NSRect(x: 16, y: y, width: W - 32, height: segH)
        y -= topPad

        let cardBottom = y - cardContentH
        formCard.frame = NSRect(x: 16, y: cardBottom, width: W - 32, height: cardContentH)
        y -= cardPadV

        // 表单区域
        googleFormBox.isHidden = (selectedProvider != .googleDrive)
        panFormBox.isHidden = (selectedProvider != .cloud123)

        if selectedProvider == .googleDrive {
            googleFormBox.frame = NSRect(x: 0, y: y - formH, width: W, height: formH)
            layoutFormRows(
                in: googleFormBox,
                rows: [
                    (Self.displayNameFieldTitle, googleNameField)
                ],
                labelX: labelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: fieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                rowStep: rowStep,
                theme: theme
            )
            var gy = formH - fieldH - rowGap - googleOAuthBtnH
            let gOAuthW = min(fieldW, max(DesignTokens.scaledDimension(226), ceil(googleOAuthBtn.intrinsicContentSize.width)))
            googleOAuthBtn.frame = NSRect(x: fieldX, y: gy, width: gOAuthW, height: googleOAuthBtnH)

            gy -= ((scale <= 1.0 ? 4 : 6) + gCustomToggleH)
            let gCustomW = min(fieldW, max(minTarget, ceil(googleCustomOAuthToggleBtn.intrinsicContentSize.width)))
            googleCustomOAuthToggleBtn.frame = NSRect(x: fieldX - 4, y: gy, width: gCustomW, height: gCustomToggleH)

            googleOAuthGuideBox.isHidden = !showGoogleGuide
            if showGoogleGuide {
                gy -= (compactGap + googleGuideH)
                googleOAuthGuideBox.frame = NSRect(x: 0, y: gy, width: W, height: googleGuideH)
                googleOAuthGuideLabel.frame = NSRect(x: fieldX, y: gGuideBtnH + compactGap, width: fieldW, height: googleGuideLabelH)
                let gGuideW = min(fieldW, max(minTarget, ceil(googleOAuthGuideBtn.intrinsicContentSize.width)))
                googleOAuthGuideBtn.frame = NSRect(x: fieldX - 4, y: 0, width: gGuideW, height: gGuideBtnH)
            }

            googleCustomOAuthBox.isHidden = !showGoogleCustomOAuthSection
            if showGoogleCustomOAuthSection {
                gy -= (compactGap + googleCustomOAuthH)
                googleCustomOAuthBox.frame = NSRect(x: 0, y: gy, width: W, height: googleCustomOAuthH)
                layoutSubBoxRows(
                    in: googleCustomOAuthBox,
                    fields: [(googleClientIDField, subRowStep), (googleClientSecretField, 0)],
                    labelX: labelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }

            gy -= (compactGap + gManualToggleH)
            let gManualW = min(fieldW, max(minTarget, ceil(googleManualToggleBtn.intrinsicContentSize.width)))
            googleManualToggleBtn.frame = NSRect(x: fieldX - 4, y: gy, width: gManualW, height: gManualToggleH)

            googleManualBox.isHidden = !showGoogleManualSection
            if showGoogleManualSection {
                gy -= (compactGap + googleManualH)
                googleManualBox.frame = NSRect(x: 0, y: gy, width: W, height: googleManualH)
                layoutSubBoxRows(
                    in: googleManualBox,
                    fields: [(googleAccessTokenField, subRowStep), (googleRefreshTokenField, 0)],
                    labelX: labelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }
        } else {
            panFormBox.frame = NSRect(x: 0, y: y - formH, width: W, height: formH)
            layoutFormRows(
                in: panFormBox,
                rows: [
                    (Self.displayNameFieldTitle, panNameField),
                    ("Client ID", panClientIDField),
                    ("Client Secret", panClientSecretField),
                ],
                labelX: labelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: fieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                rowStep: rowStep,
                theme: theme
            )
            var py = formH - 3 * fieldH - 2 * rowGap - rowGap - panAuthBtnH
            let pAuthW = min(fieldW, max(DesignTokens.scaledDimension(196), ceil(panAuthBtn.intrinsicContentSize.width)))
            panAuthBtn.frame = NSRect(x: fieldX, y: py, width: pAuthW, height: panAuthBtnH)

            py -= ((scale <= 1.0 ? 4 : 6) + pGuideBtnH)
            let pGuideW = min(fieldW, max(minTarget, ceil(panGuideBtn.intrinsicContentSize.width)))
            panGuideBtn.frame = NSRect(x: fieldX - 4, y: py, width: pGuideW, height: pGuideBtnH)

            py -= (compactGap + pManualToggleH)
            let pManualW = min(fieldW, max(minTarget, ceil(panManualToggleBtn.intrinsicContentSize.width)))
            panManualToggleBtn.frame = NSRect(x: fieldX - 4, y: py, width: pManualW, height: pManualToggleH)

            panManualBox.isHidden = !showPanManualSection
            if showPanManualSection {
                py -= (compactGap + panManualH)
                panManualBox.frame = NSRect(x: 0, y: py, width: W, height: panManualH)
                layoutSubBoxRows(
                    in: panManualBox,
                    fields: [(panAccessTokenField, 6)],
                    labelX: labelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: fieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }
        }

        y -= formH

        y -= (compactGap + advToggleH)
        let advW = min(fieldW, max(minTarget, ceil(advancedToggleBtn.intrinsicContentSize.width)))
        advancedToggleBtn.frame = NSRect(x: fieldX - 4, y: y, width: advW, height: advToggleH)

        advancedBox.isHidden = !showAdvancedSection
        if showAdvancedSection {
            y -= (compactGap + advH)
            advancedBox.frame = NSRect(x: 0, y: y, width: W, height: advH)
            layoutSubBoxRows(
                in: advancedBox,
                fields: [(customBaseURLField, 6)],
                labelX: labelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: fieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                theme: theme
            )
        }

        y -= (colorGap + colorRowH)
        colorLabel.frame = NSRect(
            x: labelX,
            y: y + floor((colorRowH - formLabelH) / 2),
            width: labelW,
            height: formLabelH
        )
        colorStack.frame = NSRect(
            x: fieldX,
            y: y + floor((colorRowH - colorStackH) / 2),
            width: fieldW,
            height: colorStackH
        )

        let statusY = cardBottom - statusGap - statusCardH
        statusCard.frame = NSRect(x: 16, y: statusY, width: W - 32, height: statusCardH)
        if hasQuota {
            quotaLabel.isHidden = false
            quotaLabel.frame = NSRect(x: textX, y: 4, width: statusTextW, height: quotaH)
            statusLabel.frame = NSRect(x: textX, y: 4 + quotaH + 2, width: statusTextW, height: statusTextH)
        } else {
            statusLabel.frame = NSRect(x: textX, y: 0, width: statusTextW, height: statusCardH)
            quotaLabel.isHidden = true
            quotaLabel.frame = .zero
        }
        let indicatorSize: CGFloat = 15
        let indicatorY =
            hasQuota
            ? floor(statusLabel.frame.midY - indicatorSize / 2)
            : floor((statusCardH - indicatorSize) / 2)
        authSpinner.frame = NSRect(x: 6, y: indicatorY, width: indicatorSize, height: indicatorSize)
        statusIcon.frame = NSRect(x: 6, y: indicatorY, width: indicatorSize, height: indicatorSize)

        footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: 0.5)
        let footerBtnY = floor((footerH - footerBtnH) / 2)
        testQuotaBtn.frame = NSRect(x: 16, y: footerBtnY, width: testQuotaW, height: footerBtnH)
        let saveX = W - 16 - saveW
        let cancelX = saveX - footerGap - cancelW
        cancelBtn.frame = NSRect(x: cancelX, y: footerBtnY, width: cancelW, height: footerBtnH)
        saveBtn.frame = NSRect(x: saveX, y: footerBtnY, width: saveW, height: footerBtnH)
        rebuildKeyViewLoop()
    }

    private func layoutFormRows(
        in container: NSView,
        rows: [(String, GotooCapsuleTextField)],
        labelX: CGFloat,
        labelW: CGFloat,
        labelH: CGFloat,
        fieldX: CGFloat,
        fieldW: CGFloat,
        fieldH: CGFloat,
        rowStep: CGFloat,
        theme: ResolvedTheme
    ) {
        container.subviews.filter { ($0 as? NSTextField)?.isEditable == false }.forEach { $0.removeFromSuperview() }
        var rowY = container.bounds.height - fieldH
        let labelOffsetY = floor((fieldH - labelH) / 2)
        for (title, field) in rows {
            let lbl = makeFormLabel(title)
            lbl.textColor = theme.inkSecondary
            lbl.frame = NSRect(x: labelX, y: rowY + labelOffsetY, width: labelW, height: labelH)
            container.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)
            field.frame = NSRect(x: fieldX, y: rowY, width: fieldW, height: fieldH)
            rowY -= rowStep
        }
    }

    private func layoutSubBoxRows(
        in container: NSView,
        fields: [(GotooCapsuleTextField, CGFloat)],
        labelX: CGFloat,
        labelW: CGFloat,
        labelH: CGFloat,
        fieldX: CGFloat,
        fieldW: CGFloat,
        fieldH: CGFloat,
        theme: ResolvedTheme
    ) {
        let labels = container.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isEditable }
        let labelOffsetY = floor((fieldH - labelH) / 2)
        for (idx, (field, y)) in fields.enumerated() {
            if let lbl = labels[safe: idx] {
                lbl.font = DesignTokens.fontSmall(11.5)
                lbl.textColor = theme.inkSecondary
                lbl.frame = NSRect(x: labelX, y: y + labelOffsetY, width: labelW, height: labelH)
                GotooAccessibilityHelpers.associateLabel(lbl, with: field)
            }
            field.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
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
        relayout()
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
        updateColorSelectionUI(postNotification: true)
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
