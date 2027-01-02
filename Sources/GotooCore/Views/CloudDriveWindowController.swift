import AppKit

/// 连接云盘窗口（Google Drive 主推 + 123云盘 次选，凭据与令牌仅存 macOS Keychain）。
@MainActor
public final class CloudDriveWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onAccountSaved: ((CloudDriveAccount) -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public static let googleOAuthSetupGuideURL = URL(string: "https://console.cloud.google.com/apis/credentials")!
    public static let pan123SetupGuideURL = URL(string: "https://www.123pan.com/developer")!
    public static let dropboxSetupGuideURL = URL(string: "https://www.dropbox.com/developers/apps")!
    public static let oneDriveSetupGuideURL = URL(
        string: "https://portal.azure.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade"
    )!
    private struct ProviderDraft: Equatable {
        var displayName: String = ""
        var clientID: String = ""
        var clientSecret: String = ""
        var accessToken: String = ""
        var refreshToken: String = ""
    }

    private static var displayNameFieldTitle: String {
        GotooL10n.text("cloud.field.displayName", defaultValue: "Display Name")
    }
    private static var selectedAccessibilityValue: String {
        GotooL10n.text("cloud.accessibility.selected", defaultValue: "Selected")
    }
    private static var unselectedAccessibilityValue: String {
        GotooL10n.text("cloud.accessibility.unselected", defaultValue: "Not Selected")
    }
    private static let swatchFocusRingLayerName = "cloudDriveSwatchFocusRing"

    private let bundledGoogleOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration
    private var isProgrammaticFrameUpdate = false
    private var currentStatusKind: StatusTone = .info
    private var firstResponderObservation: NSKeyValueObservation?
    private weak var focusedColorSwatchButton: GotooHoverButton?

    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var onDisclosureAccessibilityNotificationForTesting: ((NSButton, NSAccessibility.Notification) -> Void)?
    internal var providerOAuthHandlerForTesting:
        (@MainActor (CloudProviderKind, CloudDriveAccount, String, String?) async -> Result<CloudOAuthToken, FileOpError>)?

    private var selectedProvider: CloudProviderKind = .googleDrive
    private var isEditingExistingAccount = false
    private var editingAccountID: UUID?
    private var editingCreatedAt: Date?
    private var editingRootFolderID: String?
    private var lastQuota: CloudQuotaInfo?
    private var resolvedIdentifier: String = ""
    private var selectedColorHex: String?
    private var authTask: Task<Void, Never>?
    private var activeAuthToken: UUID?
    private var isOAuthInProgress = false
    private var providerDrafts: [CloudProviderKind: ProviderDraft] = [:]

    private var showGoogleCustomOAuthSection = false
    private var showGoogleManualSection = false
    private var showPanManualSection = false
    private var showOAuthManualSection = false
    private var showAdvancedSection = false

    private let providerSegmented = GotooSegmentedPill(
        titles: CloudProviderKind.allCases.map(\.localizedTitle)
    )
    private let formCard = GotooCardView(frame: .zero)
    private let formScrollView = GotooScrollView(frame: .zero)
    private let formDocumentView = FlippedView(frame: .zero)

    // Google Drive 表单控件
    private let googleFormBox = NSView(frame: .zero)
    private let googleNameField = GotooCapsuleTextField(frame: .zero)
    private let googleCustomOAuthToggleBtn = GotooPillButton(
        title: GotooL10n.text(
            "cloud.google.customOAuthToggle",
            defaultValue: "Custom OAuth Credentials (Optional, Uses Bundled Default)"
        ),
        symbol: "chevron.right",
        style: .ghost
    )
    private let googleOAuthGuideBox = NSView(frame: .zero)
    private let googleOAuthGuideLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "cloud.google.guideMessage",
            defaultValue:
                "This build does not include bundled Google sign-in credentials. Create a Desktop App credential in Google Cloud Console and enter the Client ID and Client Secret below:"
        )
    )
    private let googleOAuthGuideBtn = GotooPillButton(
        title: GotooL10n.text("cloud.google.setupGuideBtn", defaultValue: "Open Google Cloud Console ↗"),
        symbol: "safari",
        style: .ghost
    )
    private let googleCustomOAuthBox = NSView(frame: .zero)
    private let googleClientIDField = GotooCapsuleTextField(frame: .zero)
    private let googleClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let googleOAuthBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.signInBrowser", defaultValue: "Sign In with Browser"),
        symbol: "safari",
        style: .accent
    )
    private let googleManualToggleBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.manualTokenToggle", defaultValue: "Enter Access Token Manually (Fallback)"),
        symbol: "chevron.right",
        style: .ghost
    )
    private let googleManualBox = NSView(frame: .zero)
    private let googleAccessTokenField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let googleRefreshTokenField = GotooCapsuleTextField(secure: true, frame: .zero)

    // 123云盘 表单控件
    private let panFormBox = NSView(frame: .zero)
    private let panNameField = GotooCapsuleTextField(frame: .zero)
    private let panClientIDField = GotooCapsuleTextField(frame: .zero)
    private let panClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let panAuthBtn = GotooPillButton(
        title: GotooL10n.text("cloud.pan123.signInAndTestBtn", defaultValue: "Sign In & Test Connection"),
        symbol: "checkmark.shield",
        style: .neutral
    )
    private let panGuideBtn = GotooPillButton(
        title: GotooL10n.text("cloud.pan123.setupGuideBtn", defaultValue: "How to Get 123Pan Open Platform Credentials ↗"),
        symbol: "safari",
        style: .ghost
    )
    private let panManualToggleBtn = GotooPillButton(
        title: GotooL10n.text("cloud.pan123.manualTokenToggle", defaultValue: "Enter Access Token Manually (Advanced)"),
        symbol: "chevron.right",
        style: .ghost
    )
    private let panManualBox = NSView(frame: .zero)
    private let panAccessTokenField = GotooCapsuleTextField(secure: true, frame: .zero)

    // Dropbox / OneDrive OAuth2 表单控件
    private let oauthFormBox = NSView(frame: .zero)
    private let oauthNameField = GotooCapsuleTextField(frame: .zero)
    private let oauthClientIDField = GotooCapsuleTextField(frame: .zero)
    private let oauthClientSecretField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let oauthSignInBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.signInBrowser", defaultValue: "Sign In with Browser"),
        symbol: "safari",
        style: .accent
    )
    private let oauthCancelBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.cancelAuthorization", defaultValue: "Cancel Authorization"),
        symbol: "xmark",
        style: .neutral
    )
    private let oauthSetupGuideBox = BackgroundView(frame: .zero)
    private let oauthSetupHintLabel = NSTextField(wrappingLabelWithString: "")
    private let oauthRedirectURILabel = NSTextField(labelWithString: LoopbackOAuthListener.defaultFixedRedirectURI)
    private let oauthCopyRedirectURIBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.copyRedirectURI", defaultValue: "Copy"),
        symbol: "doc.on.doc",
        style: .neutral
    )
    private let oauthScopesLabel = NSTextField(wrappingLabelWithString: "")
    private let oauthGuideBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.openDeveloperPortal", defaultValue: "Open Developer Console ↗"),
        symbol: "safari",
        style: .ghost
    )
    private let oauthManualToggleBtn = GotooPillButton(
        title: GotooL10n.text("cloud.oauth.manualTokenToggle", defaultValue: "Enter Access Token Manually (Fallback)"),
        symbol: "chevron.right",
        style: .ghost
    )
    private let oauthManualBox = NSView(frame: .zero)
    private let oauthAccessTokenField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let oauthRefreshTokenField = GotooCapsuleTextField(secure: true, frame: .zero)

    // 高级自定义端点
    private let advancedToggleBtn = GotooPillButton(
        title: GotooL10n.text("cloud.advanced.toggle", defaultValue: "Advanced Options (Custom Server URL)"),
        symbol: "chevron.right",
        style: .ghost
    )
    private let advancedBox = NSView(frame: .zero)
    private let customBaseURLField = GotooCapsuleTextField(frame: .zero)

    // 位置颜色选择
    private let colorLabel = NSTextField(
        labelWithString: GotooL10n.text("cloud.color.label", defaultValue: "Location Color")
    )
    private let colorStack = NSStackView()
    private var colorButtons: [(hex: String?, button: NSButton)] = []

    // 状态与配额预览
    private let statusCard = BackgroundView(frame: .zero)
    private let statusIcon = NSImageView(frame: .zero)
    private let authSpinner = NSProgressIndicator(frame: .zero)
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("cloud.status.selectProviderPrompt", defaultValue: "Select a cloud drive provider and complete authorization"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let quotaLabel = NSTextField(labelWithString: "")
    private let footerDivider = HairlineView(frame: .zero)

    // 底部操作按钮
    private let testQuotaBtn = GotooPillButton(
        title: GotooL10n.text("cloud.footer.testQuotaBtn", defaultValue: "Test Connection & Quota"),
        symbol: "bolt.horizontal",
        style: .neutral
    )
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("cloud.footer.cancelBtn", defaultValue: "Cancel"),
        style: .neutral
    )
    private let saveBtn = GotooPillButton(
        title: GotooL10n.text("cloud.footer.saveBtn", defaultValue: "Save & Connect"),
        style: .accent
    )

    public init(bundledGoogleOAuthConfig: GoogleDriveClient.BundledOAuthConfiguration = .fromBundle()) {
        self.bundledGoogleOAuthConfig = bundledGoogleOAuthConfig
        self.showGoogleCustomOAuthSection = !bundledGoogleOAuthConfig.isConfigured
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("cloud.window.title", defaultValue: "Connect Cloud Drive")
        win.titlebarAppearsTransparent = true
        win.backgroundColor = AppState.shared.resolvedTheme.windowBackground
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        installFirstResponderObservation()
        buildUI()
        updateGoogleOAuthButtonState()
        registerForThemeUpdates()
        applyTheme()
        relayout()
        setStatus(
            hasBundledGoogleOAuth
                ? GotooL10n.text(
                    "cloud.status.selectProviderPrompt",
                    defaultValue: "Select a cloud drive provider and complete authorization"
                )
                : GotooL10n.text(
                    "cloud.status.googleUnconfiguredWarning",
                    defaultValue: "This build has no bundled Google OAuth config. Enter custom credentials first."
                ),
            kind: hasBundledGoogleOAuth ? .info : .warning,
            announce: false
        )
        focusPrimaryCredentialField()
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        switch selectedProvider {
        case .googleDrive:
            return (!hasBundledGoogleOAuth && showGoogleCustomOAuthSection)
                ? googleClientIDField.textField
                : googleNameField.textField
        case .cloud123:
            return panClientIDField.textField
        case .dropbox, .oneDrive:
            return oauthClientIDField.textField
        }
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        focusPrimaryCredentialField()
    }

    private func focusPrimaryCredentialField() {
        let target: NSTextField
        switch selectedProvider {
        case .googleDrive:
            target = hasBundledGoogleOAuth ? googleNameField.textField : googleClientIDField.textField
        case .cloud123:
            target = panClientIDField.textField
        case .dropbox, .oneDrive:
            target = oauthClientIDField.textField
        }
        window?.makeFirstResponder(target)
    }

    public var hasBundledGoogleOAuth: Bool { bundledGoogleOAuthConfig.isConfigured }
    public var isGoogleCustomOAuthExpanded: Bool { showGoogleCustomOAuthSection }
    public var isGoogleOAuthButtonEnabled: Bool { googleOAuthBtn.isEnabled }
    public var isGoogleSetupGuideVisible: Bool { !googleOAuthGuideBox.isHidden }
    public var isPan123SetupGuideVisible: Bool { !panGuideBtn.isHidden }

    internal func selectProviderForTesting(_ provider: CloudProviderKind) {
        switchProvider(to: provider)
    }

    internal var selectedProviderForTesting: CloudProviderKind { selectedProvider }
    internal var editingAccountIDForTesting: UUID? { editingAccountID }
    internal var oauthNameFieldForTesting: GotooCapsuleTextField { oauthNameField }
    internal var oauthClientIDFieldForTesting: GotooCapsuleTextField { oauthClientIDField }
    internal var oauthClientSecretFieldForTesting: GotooCapsuleTextField { oauthClientSecretField }
    internal var oauthAccessTokenFieldForTesting: GotooCapsuleTextField { oauthAccessTokenField }
    internal var oauthRefreshTokenFieldForTesting: GotooCapsuleTextField { oauthRefreshTokenField }
    internal var oauthSignInButtonForTesting: GotooPillButton { oauthSignInBtn }
    internal var oauthCancelButtonForTesting: GotooPillButton { oauthCancelBtn }
    internal var oauthCopyRedirectURIButtonForTesting: GotooPillButton { oauthCopyRedirectURIBtn }
    internal var oauthSetupGuideBoxForTesting: BackgroundView { oauthSetupGuideBox }
    internal var oauthSetupHintLabelForTesting: NSTextField { oauthSetupHintLabel }
    internal var oauthRedirectURILabelForTesting: NSTextField { oauthRedirectURILabel }
    internal var oauthScopesLabelForTesting: NSTextField { oauthScopesLabel }
    internal var isOAuthInProgressForTesting: Bool { isOAuthInProgress }

    internal func setOAuthClientIDForTesting(_ value: String) {
        oauthClientIDField.stringValue = value
        updateOAuthSignInButtonState()
        relayout()
    }

    internal func startProviderOAuthForTesting() {
        startProviderOAuthClicked()
    }

    internal func cancelProviderOAuthForTesting() {
        cancelProviderOAuthClicked()
    }

    internal func copyRedirectURIForTesting() {
        copyOAuthRedirectURIClicked()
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
        let candidates: [NSButton]
        switch selectedProvider {
        case .googleDrive:
            candidates = [googleCustomOAuthToggleBtn, googleOAuthGuideBtn, googleManualToggleBtn, advancedToggleBtn]
        case .cloud123:
            candidates = [panGuideBtn, panManualToggleBtn, advancedToggleBtn]
        case .dropbox, .oneDrive:
            candidates = [oauthGuideBtn, oauthManualToggleBtn, advancedToggleBtn]
        }
        return candidates.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    internal var colorPickerButtonsForTesting: [(hex: String?, button: NSButton)] { colorButtons }

    internal var colorPickerStackForTesting: NSStackView { colorStack }

    internal var providerSegmentedForTesting: GotooSegmentedPill { providerSegmented }

    internal var googleCustomOAuthToggleButtonForTesting: GotooPillButton { googleCustomOAuthToggleBtn }

    internal var googleManualToggleButtonForTesting: GotooPillButton { googleManualToggleBtn }

    internal var panManualToggleButtonForTesting: GotooPillButton { panManualToggleBtn }

    internal var advancedToggleButtonForTesting: GotooPillButton { advancedToggleBtn }

    internal var formScrollViewForTesting: NSScrollView { formScrollView }

    internal var formDocumentViewForTesting: NSView { formDocumentView }

    internal var statusLabelForTesting: NSTextField { statusLabel }

    internal var statusIconForTesting: NSImageView { statusIcon }

    internal var footerButtonsForTesting: [NSButton] { [testQuotaBtn, cancelBtn, saveBtn] }

    internal func toggleGoogleCustomOAuthForTesting() {
        toggleGoogleCustomOAuthSection()
    }

    internal func toggleGoogleManualForTesting() {
        toggleGoogleManualSection()
    }

    internal func togglePanManualForTesting() {
        togglePanManualSection()
    }

    internal func toggleAdvancedForTesting() {
        toggleAdvancedSection()
    }

    internal func showsKeyboardFocusRingForTesting(for button: NSButton) -> Bool {
        if let radio = button as? CloudDriveColorRadioButton {
            return radio.showsKeyboardFocusRing
        }
        if let hover = button as? GotooHoverButton {
            guard focusedColorSwatchButton === hover,
                let ringLayer = swatchFocusRingLayer(on: hover)
            else {
                return false
            }
            return !ringLayer.isHidden && ringLayer.borderWidth > 0 && ringLayer.borderColor != nil
        }
        if let pill = button as? GotooPillButton {
            return pill.showsKeyboardFocusRing
        }
        return false
    }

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
        cancelActiveAuthTask(updateStatus: false)
        isEditingExistingAccount = true
        providerSegmented.isEnabled = false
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
            } else {
                googleAccessTokenField.stringValue = ""
                googleRefreshTokenField.stringValue = ""
            }
            updateGoogleOAuthButtonState()
        case .cloud123:
            selectedProvider = .cloud123
            providerSegmented.selectedIndex = CloudProviderKind.allCases.firstIndex(of: .cloud123) ?? 1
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
            } else {
                panAccessTokenField.stringValue = ""
            }
        case .dropbox:
            selectedProvider = .dropbox
            providerSegmented.selectedIndex = CloudProviderKind.allCases.firstIndex(of: .dropbox) ?? 2
            oauthNameField.stringValue = account.displayName
            oauthClientIDField.stringValue = account.customClientID ?? ""
            oauthClientSecretField.stringValue = service.dropboxClient.loadClientSecret(accountID: account.id) ?? ""
            if let token = service.dropboxClient.loadToken(accountID: account.id) {
                oauthAccessTokenField.stringValue = token.accessToken
                oauthRefreshTokenField.stringValue = token.refreshToken ?? ""
            } else {
                oauthAccessTokenField.stringValue = ""
                oauthRefreshTokenField.stringValue = ""
            }
            refreshOAuthProviderFormMetadata(preserveDisplayName: true)
            updateOAuthSignInButtonState()
        case .oneDrive:
            selectedProvider = .oneDrive
            providerSegmented.selectedIndex = CloudProviderKind.allCases.firstIndex(of: .oneDrive) ?? 3
            oauthNameField.stringValue = account.displayName
            oauthClientIDField.stringValue = account.customClientID ?? ""
            oauthClientSecretField.stringValue = service.oneDriveClient.loadClientSecret(accountID: account.id) ?? ""
            if let token = service.oneDriveClient.loadToken(accountID: account.id) {
                oauthAccessTokenField.stringValue = token.accessToken
                oauthRefreshTokenField.stringValue = token.refreshToken ?? ""
            } else {
                oauthAccessTokenField.stringValue = ""
                oauthRefreshTokenField.stringValue = ""
            }
            refreshOAuthProviderFormMetadata(preserveDisplayName: true)
            updateOAuthSignInButtonState()
        }
        saveCurrentProviderDraft(for: account.provider)

        updateColorSelectionUI()
        if let quota = account.lastQuota {
            setStatus(
                String(
                    format: GotooL10n.text("cloud.status.loadedAccountFormat", defaultValue: "Loaded account \"%@\""),
                    account.displayName
                ),
                kind: .info
            )
            updateQuotaPreview(quota)
        } else if service.hasCredentialsOrToken(for: account) {
            setStatus(
                GotooL10n.text(
                    "cloud.status.loadedCredentialsPrompt",
                    defaultValue: "Account credentials loaded. You can test the connection or re-authorize."
                ),
                kind: .info
            )
            quotaLabel.stringValue = ""
        } else {
            setStatus(
                GotooL10n.text(
                    "cloud.status.missingCredentialsWarning",
                    defaultValue: "Account credentials are missing. Please re-authorize."
                ),
                kind: .warning
            )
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
        oauthSignInBtn.applyTheme()
        oauthCancelBtn.applyTheme()
        oauthCopyRedirectURIBtn.applyTheme()
        oauthSetupGuideBox.backgroundColor = theme.controlBg.withAlphaComponent(theme.isDark ? 0.45 : 0.6)
        oauthSetupGuideBox.borderColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        oauthSetupGuideBox.borderWidth =
            theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        oauthSetupHintLabel.textColor = theme.inkSecondary
        oauthRedirectURILabel.textColor = theme.inkPrimary
        oauthScopesLabel.textColor = theme.inkTertiary
        oauthGuideBtn.applyTheme()
        oauthManualToggleBtn.applyTheme()
        googleManualToggleBtn.applyTheme()
        panManualToggleBtn.applyTheme()
        advancedToggleBtn.applyTheme()
        statusCard.backgroundColor = .clear
        statusCard.borderColor = .clear
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        colorLabel.textColor = theme.inkSecondary
        quotaLabel.textColor = theme.inkTertiary
        applyStatusColors(for: currentStatusKind, theme: theme)
        testQuotaBtn.applyTheme()
        cancelBtn.applyTheme()
        saveBtn.applyTheme()
        updateColorSelectionUI()
        updateColorSwatchFocusRings()
        applyTextScale()
    }

    public func applyDockedFrame(_ frame: NSRect) {
        guard let win = window else { return }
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

    public func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        relayout(resizeWindow: false)
    }

    public func windowWillClose(_ notification: Notification) {
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        announcementService.cancelPending(for: .cloudDrive)
        cancelActiveAuthTask(updateStatus: false)
        providerDrafts.removeAll()
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .cloudDrive)
        window?.close()
    }

    // MARK: - 界面搭建

    private func buildUI() {
        guard let content = window?.contentView else { return }

        providerSegmented.selectedIndex = 0
        providerSegmented.setAccessibilityLabel(
            GotooL10n.text("hub.item.source.cloud", defaultValue: "Cloud Drive")
        )
        providerSegmented.onSelect = { [weak self] idx in
            guard let self else { return }
            let providers = CloudProviderKind.allCases
            let target = providers.indices.contains(idx) ? providers[idx] : .googleDrive
            self.switchProvider(to: target)
        }
        content.addSubview(providerSegmented)
        formCard.showsShadow = false
        content.addSubview(formCard)

        formScrollView.drawsBackground = false
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.borderType = .noBorder
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

        buildGoogleForm()
        buildPanForm()
        buildOAuthProviderForm()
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
            googleFormBox, panFormBox, oauthFormBox,
            advancedToggleBtn, advancedBox,
            colorLabel, colorStack,
        ] {
            formDocumentView.addSubview(v)
        }

        for v: NSView in [
            statusCard, footerDivider,
            testQuotaBtn, cancelBtn, saveBtn,
        ] {
            content.addSubview(v)
        }
    }

    private func buildGoogleForm() {
        googleNameField.stringValue = GotooL10n.text("cloud.google.defaultName", defaultValue: "My Google Drive")
        googleNameField.placeholderString = GotooL10n.text(
            "cloud.google.namePlaceholder",
            defaultValue: "e.g. My Google Drive"
        )
        googleNameField.setAccessibilityLabel(Self.displayNameFieldTitle)
        if hasBundledGoogleOAuth {
            googleClientIDField.placeholderString = GotooL10n.text(
                "cloud.google.clientIDPlaceholderOptional",
                defaultValue: "Optional custom Client ID (leave blank for bundled default)"
            )
            googleClientSecretField.placeholderString = GotooL10n.text(
                "cloud.google.clientSecretPlaceholderOptional",
                defaultValue: "Optional Client Secret (stored in Keychain)"
            )
            googleCustomOAuthToggleBtn.title = GotooL10n.text(
                "cloud.google.customOAuthToggle",
                defaultValue: "Custom OAuth Credentials (Optional, Uses Bundled Default)"
            )
        } else {
            googleClientIDField.placeholderString = GotooL10n.text(
                "cloud.google.clientIDPlaceholderRequired",
                defaultValue: "Required: Google Desktop App Client ID"
            )
            googleClientSecretField.placeholderString = GotooL10n.text(
                "cloud.google.clientSecretPlaceholderRecommended",
                defaultValue: "Recommended: Google Desktop App Client Secret (stored in Keychain)"
            )
            googleCustomOAuthToggleBtn.title = GotooL10n.text(
                "cloud.google.customOAuthToggleRequired",
                defaultValue: "Custom Google OAuth Credentials (Manual Setup Required)"
            )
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

        googleAccessTokenField.placeholderString = GotooL10n.text(
            "cloud.oauth.accessTokenPlaceholder",
            defaultValue: "Paste access token directly"
        )
        googleRefreshTokenField.placeholderString = GotooL10n.text(
            "cloud.oauth.refreshTokenPlaceholder",
            defaultValue: "Optional: refresh token"
        )

        let googleAccessTokenLabel = makeFormLabel(
            GotooL10n.text("cloud.oauth.accessTokenLabel", defaultValue: "Access Token")
        )
        let googleRefreshTokenLabel = makeFormLabel(
            GotooL10n.text("cloud.oauth.refreshTokenLabel", defaultValue: "Refresh Token")
        )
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
        panNameField.stringValue = GotooL10n.text("cloud.pan123.defaultName", defaultValue: "My 123Pan")
        panNameField.placeholderString = GotooL10n.text(
            "cloud.pan123.namePlaceholder",
            defaultValue: "e.g. My 123Pan"
        )
        panNameField.setAccessibilityLabel(Self.displayNameFieldTitle)
        panClientIDField.placeholderString = GotooL10n.text(
            "cloud.pan123.clientIDPlaceholder",
            defaultValue: "123Pan Open Platform App ID"
        )
        panClientIDField.setAccessibilityLabel("Client ID")
        panClientSecretField.placeholderString = GotooL10n.text(
            "cloud.pan123.clientSecretPlaceholder",
            defaultValue: "123Pan Open Platform App Secret (stored in Keychain)"
        )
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

        panAccessTokenField.placeholderString = GotooL10n.text(
            "cloud.pan123.accessTokenPlaceholder",
            defaultValue: "Optional: paste access token directly"
        )
        let panAccessTokenLabel = makeFormLabel(
            GotooL10n.text("cloud.oauth.accessTokenLabel", defaultValue: "Access Token")
        )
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

    private func buildOAuthProviderForm() {
        oauthNameField.setAccessibilityLabel(Self.displayNameFieldTitle)
        oauthClientIDField.setAccessibilityLabel("Client ID")
        oauthClientSecretField.setAccessibilityLabel("Client Secret")
        oauthClientIDField.onTextChanged = { [weak self] _ in
            guard let self else { return }
            let wasEmpty = !self.oauthSignInBtn.isEnabled && !self.isOAuthInProgress
            self.updateOAuthSignInButtonState()
            let isNowEmpty = self.oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if wasEmpty != isNowEmpty {
                self.relayout()
            }
        }

        oauthSignInBtn.target = self
        oauthSignInBtn.action = #selector(startProviderOAuthClicked)

        oauthCancelBtn.target = self
        oauthCancelBtn.action = #selector(cancelProviderOAuthClicked)
        oauthCancelBtn.isHidden = true
        oauthCancelBtn.isEnabled = false

        oauthSetupGuideBox.cornerRadius = DesignTokens.radiusControl
        oauthSetupHintLabel.font = DesignTokens.fontSmall(11)
        oauthSetupHintLabel.lineBreakMode = .byWordWrapping
        oauthSetupHintLabel.maximumNumberOfLines = 0
        oauthSetupHintLabel.cell?.wraps = true

        oauthRedirectURILabel.font = DesignTokens.fontMonospace(10.5)
        oauthRedirectURILabel.lineBreakMode = .byTruncatingMiddle
        oauthRedirectURILabel.isSelectable = true
        oauthRedirectURILabel.stringValue = LoopbackOAuthListener.defaultFixedRedirectURI
        oauthRedirectURILabel.setAccessibilityLabel(
            GotooL10n.text("cloud.oauth.redirectURILabel", defaultValue: "Redirect URI:")
        )

        oauthCopyRedirectURIBtn.controlSize = .small
        oauthCopyRedirectURIBtn.font = DesignTokens.fontSmall(11)
        oauthCopyRedirectURIBtn.horizontalPadding = 8
        oauthCopyRedirectURIBtn.verticalPadding = 3
        oauthCopyRedirectURIBtn.toolTip = GotooL10n.text(
            "cloud.oauth.copyRedirectURIA11y",
            defaultValue: "Copy Redirect URI"
        )
        oauthCopyRedirectURIBtn.setAccessibilityLabel(
            GotooL10n.text("cloud.oauth.copyRedirectURIA11y", defaultValue: "Copy Redirect URI")
        )
        oauthCopyRedirectURIBtn.target = self
        oauthCopyRedirectURIBtn.action = #selector(copyOAuthRedirectURIClicked)

        oauthScopesLabel.font = DesignTokens.fontMicro(10.5)
        oauthScopesLabel.lineBreakMode = .byWordWrapping
        oauthScopesLabel.maximumNumberOfLines = 0
        oauthScopesLabel.cell?.wraps = true

        for v: NSView in [
            oauthSetupHintLabel, oauthRedirectURILabel, oauthCopyRedirectURIBtn, oauthScopesLabel,
        ] {
            oauthSetupGuideBox.addSubview(v)
        }

        oauthGuideBtn.symbolPosition = .leading
        oauthGuideBtn.controlSize = .small
        oauthGuideBtn.font = DesignTokens.fontSmall(11.5)
        oauthGuideBtn.horizontalPadding = 8
        oauthGuideBtn.verticalPadding = 3
        oauthGuideBtn.target = self
        oauthGuideBtn.action = #selector(openOAuthProviderSetupGuideClicked)

        oauthManualToggleBtn.symbolPosition = .leading
        oauthManualToggleBtn.controlSize = .small
        oauthManualToggleBtn.font = DesignTokens.fontSmall(11.5)
        oauthManualToggleBtn.horizontalPadding = 8
        oauthManualToggleBtn.verticalPadding = 3
        oauthManualToggleBtn.target = self
        oauthManualToggleBtn.action = #selector(toggleOAuthManualSection)

        oauthAccessTokenField.placeholderString = GotooL10n.text(
            "cloud.oauth.accessTokenPlaceholder",
            defaultValue: "Paste access token directly"
        )
        oauthRefreshTokenField.placeholderString = GotooL10n.text(
            "cloud.oauth.refreshTokenPlaceholder",
            defaultValue: "Optional: refresh token"
        )
        let accessLabel = makeFormLabel(
            GotooL10n.text("cloud.oauth.accessTokenLabel", defaultValue: "Access Token")
        )
        let refreshLabel = makeFormLabel(
            GotooL10n.text("cloud.oauth.refreshTokenLabel", defaultValue: "Refresh Token")
        )
        GotooAccessibilityHelpers.associateLabel(accessLabel, with: oauthAccessTokenField)
        GotooAccessibilityHelpers.associateLabel(refreshLabel, with: oauthRefreshTokenField)
        oauthManualBox.addSubview(accessLabel)
        oauthManualBox.addSubview(oauthAccessTokenField)
        oauthManualBox.addSubview(refreshLabel)
        oauthManualBox.addSubview(oauthRefreshTokenField)

        for v: NSView in [
            oauthNameField, oauthClientIDField, oauthClientSecretField,
            oauthSignInBtn, oauthCancelBtn, oauthSetupGuideBox,
            oauthGuideBtn, oauthManualToggleBtn, oauthManualBox,
        ] {
            oauthFormBox.addSubview(v)
        }
        refreshOAuthProviderFormMetadata()
        updateOAuthSignInButtonState()
    }

    private func refreshOAuthProviderFormMetadata(preserveDisplayName: Bool = false) {
        let currentName = oauthNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultDropboxName = GotooL10n.text("cloud.dropbox.defaultName", defaultValue: "My Dropbox")
        let defaultOneDriveName = GotooL10n.text("cloud.onedrive.defaultName", defaultValue: "My OneDrive")
        switch selectedProvider {
        case .dropbox:
            if !preserveDisplayName && (currentName.isEmpty || currentName == defaultOneDriveName) {
                oauthNameField.stringValue = defaultDropboxName
            }
            oauthNameField.placeholderString = defaultDropboxName
            oauthClientIDField.placeholderString = GotooL10n.text(
                "cloud.dropbox.appKeyPlaceholder",
                defaultValue: "Dropbox App Key (OAuth2 PKCE)"
            )
            oauthClientSecretField.placeholderString = GotooL10n.text(
                "cloud.dropbox.appSecretPlaceholder",
                defaultValue: "Optional: App Secret (stored in Keychain)"
            )
            oauthGuideBtn.title = GotooL10n.text(
                "cloud.dropbox.setupGuideBtn",
                defaultValue: "Open Dropbox App Console ↗"
            )
        case .oneDrive:
            if !preserveDisplayName && (currentName.isEmpty || currentName == defaultDropboxName) {
                oauthNameField.stringValue = defaultOneDriveName
            }
            oauthNameField.placeholderString = defaultOneDriveName
            oauthClientIDField.placeholderString = GotooL10n.text(
                "cloud.onedrive.clientIDPlaceholder",
                defaultValue: "Microsoft Entra Application (Client) ID"
            )
            oauthClientSecretField.placeholderString = GotooL10n.text(
                "cloud.onedrive.clientSecretPlaceholder",
                defaultValue: "Optional: Client Secret (stored in Keychain)"
            )
            oauthGuideBtn.title = GotooL10n.text(
                "cloud.onedrive.setupGuideBtn",
                defaultValue: "Open Microsoft Entra App Registrations ↗"
            )
        case .googleDrive, .cloud123:
            break
        }
        refreshOAuthSetupGuideText()
    }

    private func refreshOAuthSetupGuideText() {
        let clientIDEmpty = oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        oauthRedirectURILabel.stringValue = LoopbackOAuthListener.defaultFixedRedirectURI
        switch selectedProvider {
        case .dropbox:
            oauthSetupHintLabel.stringValue =
                clientIDEmpty
                ? GotooL10n.text(
                    "cloud.dropbox.setupHintEmpty",
                    defaultValue:
                        "Enter your Dropbox App Key above to enable Sign In with Browser. Register this exact Redirect URI in the Dropbox App Console:"
                )
                : GotooL10n.text(
                    "cloud.dropbox.setupHintReady",
                    defaultValue: "Make sure this exact Redirect URI is registered in your Dropbox App Console before signing in:"
                )
            oauthScopesLabel.stringValue = String(
                format: GotooL10n.text("cloud.oauth.requiredScopesFormat", defaultValue: "Required permissions: %@"),
                DropboxClient.recommendedScopes
            )
        case .oneDrive:
            oauthSetupHintLabel.stringValue =
                clientIDEmpty
                ? GotooL10n.text(
                    "cloud.onedrive.setupHintEmpty",
                    defaultValue:
                        "Enter your Application (Client) ID above to enable Sign In with Browser. Register this exact Redirect URI in Microsoft Entra:"
                )
                : GotooL10n.text(
                    "cloud.onedrive.setupHintReady",
                    defaultValue: "Make sure this exact Redirect URI is registered in Microsoft Entra before signing in:"
                )
            oauthScopesLabel.stringValue = String(
                format: GotooL10n.text("cloud.oauth.requiredScopesFormat", defaultValue: "Required permissions: %@"),
                OneDriveClient.defaultScope
            )
        case .googleDrive, .cloud123:
            break
        }
    }

    private func updateOAuthSignInButtonState() {
        let clientID = oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        oauthSignInBtn.isEnabled = !isOAuthInProgress && !clientID.isEmpty
        oauthCancelBtn.isHidden = !isOAuthInProgress
        oauthCancelBtn.isEnabled = isOAuthInProgress
        refreshOAuthSetupGuideText()
    }

    private func saveCurrentProviderDraft(for provider: CloudProviderKind) {
        switch provider {
        case .googleDrive:
            providerDrafts[provider] = ProviderDraft(
                displayName: googleNameField.stringValue,
                clientID: googleClientIDField.stringValue,
                clientSecret: googleClientSecretField.stringValue,
                accessToken: googleAccessTokenField.stringValue,
                refreshToken: googleRefreshTokenField.stringValue
            )
        case .cloud123:
            providerDrafts[provider] = ProviderDraft(
                displayName: panNameField.stringValue,
                clientID: panClientIDField.stringValue,
                clientSecret: panClientSecretField.stringValue,
                accessToken: panAccessTokenField.stringValue,
                refreshToken: ""
            )
        case .dropbox, .oneDrive:
            providerDrafts[provider] = ProviderDraft(
                displayName: oauthNameField.stringValue,
                clientID: oauthClientIDField.stringValue,
                clientSecret: oauthClientSecretField.stringValue,
                accessToken: oauthAccessTokenField.stringValue,
                refreshToken: oauthRefreshTokenField.stringValue
            )
        }
    }

    private func restoreProviderDraft(for provider: CloudProviderKind) {
        let draft = providerDrafts[provider] ?? ProviderDraft()
        switch provider {
        case .googleDrive:
            if providerDrafts[provider] != nil {
                googleNameField.stringValue = draft.displayName
                googleClientIDField.stringValue = draft.clientID
                googleClientSecretField.stringValue = draft.clientSecret
                googleAccessTokenField.stringValue = draft.accessToken
                googleRefreshTokenField.stringValue = draft.refreshToken
            }
            updateGoogleOAuthButtonState()
        case .cloud123:
            if providerDrafts[provider] != nil {
                panNameField.stringValue = draft.displayName
                panClientIDField.stringValue = draft.clientID
                panClientSecretField.stringValue = draft.clientSecret
                panAccessTokenField.stringValue = draft.accessToken
            }
        case .dropbox, .oneDrive:
            oauthNameField.stringValue = draft.displayName
            oauthClientIDField.stringValue = draft.clientID
            oauthClientSecretField.stringValue = draft.clientSecret
            oauthAccessTokenField.stringValue = draft.accessToken
            oauthRefreshTokenField.stringValue = draft.refreshToken
        }
    }

    private func cancelActiveAuthTask(updateStatus: Bool) {
        activeAuthToken = nil
        authTask?.cancel()
        authTask = nil
        isOAuthInProgress = false
        authSpinner.stopAnimation(nil)
        authSpinner.isHidden = true
        updateOAuthSignInButtonState()
        if updateStatus {
            setStatus(
                GotooL10n.text("cloud.oauth.status.cancelled", defaultValue: "Authorization cancelled"),
                kind: .info,
                spinning: false
            )
        }
    }

    private func switchProvider(to targetProvider: CloudProviderKind) {
        if isEditingExistingAccount && targetProvider != selectedProvider {
            providerSegmented.selectedIndex = CloudProviderKind.allCases.firstIndex(of: selectedProvider) ?? 0
            return
        }
        guard targetProvider != selectedProvider else {
            refreshOAuthProviderFormMetadata()
            updateOAuthSignInButtonState()
            relayout()
            return
        }

        saveCurrentProviderDraft(for: selectedProvider)
        cancelActiveAuthTask(updateStatus: false)
        lastQuota = nil
        resolvedIdentifier = ""
        quotaLabel.stringValue = ""
        if !isEditingExistingAccount {
            editingAccountID = nil
            editingCreatedAt = nil
            editingRootFolderID = nil
        }

        selectedProvider = targetProvider
        providerSegmented.selectedIndex = CloudProviderKind.allCases.firstIndex(of: targetProvider) ?? 0
        restoreProviderDraft(for: targetProvider)
        let hasSavedDisplayName =
            !(providerDrafts[targetProvider]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        refreshOAuthProviderFormMetadata(preserveDisplayName: hasSavedDisplayName)
        updateOAuthSignInButtonState()
        if selectedProvider == .googleDrive && !hasBundledGoogleOAuth {
            setStatus(
                GotooL10n.text(
                    "cloud.status.googleUnconfiguredWarning",
                    defaultValue: "This build has no bundled Google OAuth config. Enter custom credentials first."
                ),
                kind: .warning,
                spinning: false,
                announce: false
            )
        } else {
            setStatus(
                GotooL10n.text(
                    "cloud.status.selectProviderPrompt",
                    defaultValue: "Select a cloud drive provider and complete authorization"
                ),
                kind: .info,
                spinning: false,
                announce: false
            )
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

        customBaseURLField.placeholderString = GotooL10n.text(
            "cloud.advanced.baseURLPlaceholder",
            defaultValue: "Optional custom server URL (leave blank for official default)"
        )
        let customBaseURLLabel = makeFormLabel(
            GotooL10n.text("cloud.advanced.baseURLLabel", defaultValue: "Server URL")
        )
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

        let defaultBtn = CloudDriveColorRadioButton(
            title: GotooL10n.text("cloud.color.defaultOption", defaultValue: "Default"),
            target: self,
            action: #selector(pickColor(_:))
        )
        defaultBtn.controlSize = .mini
        defaultBtn.font = DesignTokens.fontMicro(10)
        defaultBtn.toolTip = defaultBtn.title
        defaultBtn.setAccessibilityLabel(defaultBtn.title)
        defaultBtn.identifier = NSUserInterfaceItemIdentifier("")
        colorStack.addArrangedSubview(defaultBtn)
        colorButtons.append((nil, defaultBtn))

        for opt in LocationColorPalette.options {
            let swatchColor = LocationColorPalette.nsColor(fromHex: opt.hex) ?? .systemBlue
            let btn = GotooHoverButton(title: "", target: self, action: #selector(pickColor(_:)))
            btn.isBordered = false
            btn.focusRingType = .none
            btn.wantsLayer = true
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
            btn.setAccessibilityRole(.radioButton)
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
                if let radioBtn = btn as? CloudDriveColorRadioButton {
                    radioBtn.isSelectedOption = isMatch
                    radioBtn.needsDisplay = true
                } else {
                    btn.contentTintColor = isMatch ? theme.accent : theme.inkSecondary
                }
            }
            btn.state = isMatch ? .on : .off
            btn.setAccessibilityRole(.radioButton)
            btn.setAccessibilitySelected(isMatch)
            btn.setAccessibilityValue(isMatch ? Self.selectedAccessibilityValue : Self.unselectedAccessibilityValue)
            if postNotification && isMatch {
                NSAccessibility.post(element: btn, notification: .valueChanged)
            }
        }
        if postNotification {
            NSAccessibility.post(element: colorStack, notification: .valueChanged)
        }
    }

    private func installFirstResponderObservation() {
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        guard let win = window else { return }
        firstResponderObservation = win.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleWindowFirstResponderChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleWindowFirstResponderChanged()
                }
            }
        }
    }

    private func handleWindowFirstResponderChanged() {
        guard let win = window else { return }
        let responder = win.firstResponder
        let isKeyboardFocus = !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
        if let hoverBtn = responder as? GotooHoverButton,
            colorButtons.contains(where: { $0.button === hoverBtn }),
            hoverBtn.isEnabled,
            isKeyboardFocus
        {
            focusedColorSwatchButton = hoverBtn
        } else {
            focusedColorSwatchButton = nil
        }
        updateColorSwatchFocusRings()

        let targetView: NSView?
        if let editor = responder as? NSTextView, let delegateView = editor.delegate as? NSView {
            targetView = delegateView
        } else {
            targetView = responder as? NSView
        }
        if let targetView, targetView.isDescendant(of: formDocumentView) {
            let rectInDoc = targetView.convert(targetView.bounds, to: formDocumentView).insetBy(dx: 0, dy: -8)
            formDocumentView.scrollToVisible(rectInDoc)
        }
    }

    private func swatchFocusRingLayer(on button: GotooHoverButton) -> CALayer? {
        button.layer?.sublayers?.first(where: { $0.name == Self.swatchFocusRingLayerName })
    }

    private func updateColorSwatchFocusRings() {
        let theme = AppState.shared.resolvedTheme
        for (_, btn) in colorButtons {
            guard let hoverBtn = btn as? GotooHoverButton else { continue }
            let isFocused = (focusedColorSwatchButton === hoverBtn) && hoverBtn.isEnabled
            if isFocused {
                hoverBtn.wantsLayer = true
                guard let hostLayer = hoverBtn.layer else { continue }
                let ringLayer: CALayer
                if let existing = swatchFocusRingLayer(on: hoverBtn) {
                    ringLayer = existing
                } else {
                    let created = CALayer()
                    created.name = Self.swatchFocusRingLayerName
                    created.backgroundColor = nil
                    created.zPosition = 100
                    hostLayer.addSublayer(created)
                    ringLayer = created
                }
                let ringFrame = hoverBtn.bounds.insetBy(dx: 0.75, dy: 0.75)
                ringLayer.frame = ringFrame
                ringLayer.cornerRadius = max(1, min(ringFrame.width, ringFrame.height) / 2)
                ringLayer.borderWidth = 1.75
                ringLayer.borderColor = theme.accent.cgColor
                ringLayer.isHidden = false
            } else if let existing = swatchFocusRingLayer(on: hoverBtn) {
                existing.isHidden = true
            }
        }
    }

    private func updateDisclosureButton(
        _ button: GotooPillButton,
        expanded: Bool,
        postNotification: Bool = false
    ) {
        let previous = button.isAccessibilityExpanded()
        button.symbolName = expanded ? "chevron.down" : "chevron.right"
        button.setAccessibilityExpanded(expanded)
        if postNotification && previous != expanded {
            NSAccessibility.post(element: button, notification: .valueChanged)
            button.onAccessibilityNotificationPostedForTesting?(.valueChanged)
            onDisclosureAccessibilityNotificationForTesting?(button, .valueChanged)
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

    private func relayout(resizeWindow: Bool = true) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.activeTextScale
        let compactGap = DesignTokens.compactControlGap
        let minTarget = DesignTokens.minPointerTarget

        let docPadH: CGFloat = 15
        let labelW = DesignTokens.scaledDimension(84)
        let docLabelX: CGFloat = docPadH
        let docFieldX = docLabelX + labelW + 8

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
        let formRequiredW = 34 + docFieldX + max(384, ceil(colorStackMinW)) + docPadH

        let desiredW: CGFloat = scale <= 1.0 ? 540 : max(540, ceil(max(formRequiredW, footerRequiredW)))
        let visibleFrame = visibleScreenFrameOverrideForTesting ?? (win.screen ?? NSScreen.main)?.visibleFrame
        let minContentW: CGFloat = 540
        let minContentH: CGFloat = 360

        let previewW: CGFloat
        if resizeWindow {
            previewW =
                GotooScaledSheetLayout.boundedSheetSize(
                    desired: NSSize(width: desiredW, height: minContentH),
                    minSize: NSSize(width: minContentW, height: minContentH),
                    screenVisibleFrame: visibleFrame
                ).width
        } else {
            previewW = max(minContentW, content.bounds.width)
        }
        let previewDocW = max(240, previewW - 34)
        let previewFieldW = max(160, previewDocW - docFieldX - docPadH)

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
        let oauthSignInBtnH = max(DesignTokens.scaledDimension(26), ceil(oauthSignInBtn.intrinsicContentSize.height))
        let oauthCancelBtnH = max(DesignTokens.scaledDimension(26), ceil(oauthCancelBtn.intrinsicContentSize.height))
        let oauthCopyBtnH = compactButtonHeight(oauthCopyRedirectURIBtn)
        let oauthGuidePadH: CGFloat = 10
        let oauthGuidePadV: CGFloat = 8
        let oauthGuideInnerGap: CGFloat = 5

        updateDisclosureButton(googleCustomOAuthToggleBtn, expanded: showGoogleCustomOAuthSection)
        googleCustomOAuthToggleBtn.horizontalPadding = 4
        let gCustomToggleH = compactButtonHeight(googleCustomOAuthToggleBtn)

        googleOAuthGuideBtn.horizontalPadding = 4
        let gGuideBtnH = compactButtonHeight(googleOAuthGuideBtn)

        updateDisclosureButton(googleManualToggleBtn, expanded: showGoogleManualSection)
        googleManualToggleBtn.horizontalPadding = 4
        let gManualToggleH = compactButtonHeight(googleManualToggleBtn)

        panGuideBtn.horizontalPadding = 4
        let pGuideBtnH = compactButtonHeight(panGuideBtn)

        updateDisclosureButton(panManualToggleBtn, expanded: showPanManualSection)
        panManualToggleBtn.horizontalPadding = 4
        let pManualToggleH = compactButtonHeight(panManualToggleBtn)

        oauthGuideBtn.horizontalPadding = 4
        let oGuideBtnH = compactButtonHeight(oauthGuideBtn)

        updateDisclosureButton(oauthManualToggleBtn, expanded: showOAuthManualSection)
        oauthManualToggleBtn.horizontalPadding = 4
        let oManualToggleH = compactButtonHeight(oauthManualToggleBtn)

        updateDisclosureButton(advancedToggleBtn, expanded: showAdvancedSection)
        advancedToggleBtn.horizontalPadding = 4
        let advToggleH = compactButtonHeight(advancedToggleBtn)

        let showGoogleGuide = !hasBundledGoogleOAuth && showGoogleCustomOAuthSection
        let googleCustomOAuthH: CGFloat = showGoogleCustomOAuthSection ? (fieldH * 2 + subRowGap + 2) : 0
        let googleManualH: CGFloat = showGoogleManualSection ? (fieldH * 2 + subRowGap + 2) : 0
        let panManualH: CGFloat = showPanManualSection ? (fieldH + 12) : 0
        let oauthManualH: CGFloat = showOAuthManualSection ? (fieldH * 2 + subRowGap + 2) : 0
        let advH: CGFloat = showAdvancedSection ? (fieldH + 12) : 0

        let colorStackH = max(minTarget, ceil(defaultColorBtnSize.height))
        let colorRowH = max(colorStackH, formLabelH)

        let cardPadV: CGFloat = scale <= 1.0 ? 6 : 8
        let colorGap: CGFloat = scale <= 1.0 ? 4 : 6
        let statusGap: CGFloat = scale <= 1.0 ? 4 : 6
        let topPad: CGFloat = scale <= 1.0 ? 8 : 10
        let topAreaH: CGFloat = topPad + segH + topPad

        func computeFormMetrics(forFieldWidth targetFieldW: CGFloat) -> (
            googleGuideLabelH: CGFloat,
            googleGuideH: CGFloat,
            oauthActionStacked: Bool,
            oauthGuideHintH: CGFloat,
            oauthGuideURIRowH: CGFloat,
            oauthGuideScopesH: CGFloat,
            oauthGuideBoxH: CGFloat,
            formH: CGFloat,
            cardContentH: CGFloat
        ) {
            let guideLabelH =
                showGoogleGuide
                ? measuredWrappedHeight(for: googleOAuthGuideLabel, width: targetFieldW, minimumHeight: DesignTokens.scaledDimension(26))
                : 0
            let guideH: CGFloat = showGoogleGuide ? (guideLabelH + compactGap + gGuideBtnH) : 0
            let googleFormH: CGFloat =
                fieldH
                + rowGap + googleOAuthBtnH
                + (scale <= 1.0 ? 4 : 6) + gCustomToggleH
                + (showGoogleGuide ? (compactGap + guideH) : 0)
                + (showGoogleCustomOAuthSection ? (compactGap + googleCustomOAuthH) : 0)
                + compactGap + gManualToggleH
                + (showGoogleManualSection ? (compactGap + googleManualH) : 0)
            let panFormH: CGFloat =
                3 * fieldH + 2 * rowGap
                + rowGap + panAuthBtnH
                + (scale <= 1.0 ? 4 : 6) + pGuideBtnH
                + compactGap + pManualToggleH
                + (showPanManualSection ? (compactGap + panManualH) : 0)

            let oAuthW = min(targetFieldW, max(DesignTokens.scaledDimension(216), ceil(oauthSignInBtn.intrinsicContentSize.width)))
            let oCancelW = min(targetFieldW, max(minTarget, ceil(oauthCancelBtn.intrinsicContentSize.width)))
            let oauthActionStacked = isOAuthInProgress && (oAuthW + compactGap + oCancelW > targetFieldW)
            let oauthActionH: CGFloat =
                oauthActionStacked
                ? (oauthSignInBtnH + compactGap + oauthCancelBtnH)
                : max(oauthSignInBtnH, isOAuthInProgress ? oauthCancelBtnH : 0)

            let oauthGuideInnerW = max(120, targetFieldW - oauthGuidePadH * 2)
            let oauthGuideHintH = measuredWrappedHeight(
                for: oauthSetupHintLabel,
                width: oauthGuideInnerW,
                minimumHeight: DesignTokens.scaledDimension(18)
            )
            let oauthGuideURIRowH = max(oauthCopyBtnH, DesignTokens.scaledDimension(18))
            let oauthGuideScopesH = measuredWrappedHeight(
                for: oauthScopesLabel,
                width: oauthGuideInnerW,
                minimumHeight: DesignTokens.scaledDimension(16)
            )
            let oauthGuideBoxH: CGFloat =
                oauthGuidePadV + oauthGuideHintH
                + oauthGuideInnerGap + oauthGuideURIRowH
                + oauthGuideInnerGap + oauthGuideScopesH
                + oauthGuidePadV

            let oauthFormH: CGFloat =
                3 * fieldH + 2 * rowGap
                + rowGap + oauthActionH
                + compactGap + oauthGuideBoxH
                + (scale <= 1.0 ? 4 : 6) + oGuideBtnH
                + compactGap + oManualToggleH
                + (showOAuthManualSection ? (compactGap + oauthManualH) : 0)
            let formH: CGFloat
            switch selectedProvider {
            case .googleDrive:
                formH = googleFormH
            case .cloud123:
                formH = panFormH
            case .dropbox, .oneDrive:
                formH = oauthFormH
            }
            let cardContentH: CGFloat =
                cardPadV + formH
                + compactGap + advToggleH
                + (showAdvancedSection ? (compactGap + advH) : 0)
                + colorGap + colorRowH
                + cardPadV
            return (
                guideLabelH,
                guideH,
                oauthActionStacked,
                oauthGuideHintH,
                oauthGuideURIRowH,
                oauthGuideScopesH,
                oauthGuideBoxH,
                formH,
                cardContentH
            )
        }

        let hasQuota = !quotaLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let textX: CGFloat = 27
        let quotaFont = quotaLabel.font ?? DesignTokens.fontMonoDigits(11)
        let quotaLineH = ceil(quotaFont.ascender - quotaFont.descender + quotaFont.leading)
        let quotaH = max(DesignTokens.scaledDimension(15), quotaLineH + 2)

        func computeStatusMetrics(forWindowWidth targetW: CGFloat) -> (statusTextW: CGFloat, statusTextH: CGFloat, statusCardH: CGFloat) {
            let statusTextW = max(120, (targetW - 32) - textX - 8)
            let statusTextH = measuredWrappedHeight(
                for: statusLabel,
                width: statusTextW,
                minimumHeight: DesignTokens.scaledDimension(22)
            )
            let statusCardH: CGFloat =
                hasQuota
                ? max(DesignTokens.scaledDimension(48), statusTextH + quotaH + 8)
                : max(DesignTokens.scaledDimension(32), statusTextH + 4)
            return (statusTextW, statusTextH, statusCardH)
        }

        let footerBtnH = max(
            DesignTokens.scaledDimension(28),
            max(
                ceil(testQuotaBtn.intrinsicContentSize.height),
                max(ceil(cancelBtn.intrinsicContentSize.height), ceil(saveBtn.intrinsicContentSize.height))
            )
        )
        let footerPad: CGFloat = scale <= 1.0 ? 14 : 18
        let footerH = footerBtnH + footerPad

        if resizeWindow {
            let previewMetrics = computeFormMetrics(forFieldWidth: previewFieldW)
            let previewStatus = computeStatusMetrics(forWindowWidth: previewW)
            let desiredContentH: CGFloat = topAreaH + previewMetrics.cardContentH + statusGap + previewStatus.statusCardH + footerH
            let boundedContentSize = GotooScaledSheetLayout.boundedSheetSize(
                desired: NSSize(width: desiredW, height: desiredContentH),
                minSize: NSSize(width: minContentW, height: minContentH),
                screenVisibleFrame: visibleFrame
            )
            win.minSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: minContentW, height: minContentH)).size
            let targetFrameSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: boundedContentSize)).size

            var frame = win.frame
            if abs(frame.size.width - targetFrameSize.width) > 0.5 || abs(frame.size.height - targetFrameSize.height) > 0.5 {
                let topY = frame.maxY
                frame.size = targetFrameSize
                frame.origin.y = topY - frame.height
                if let visible = visibleFrame {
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
        }

        let W = max(minContentW, content.bounds.width)
        let ch = max(minContentH, content.bounds.height)
        let statusMetrics = computeStatusMetrics(forWindowWidth: W)
        let statusTextW = statusMetrics.statusTextW
        let statusTextH = statusMetrics.statusTextH
        let statusCardH = statusMetrics.statusCardH

        providerSegmented.frame = NSRect(x: 16, y: ch - topPad - segH, width: W - 32, height: segH)

        let statusY = footerH
        let cardBottom = statusY + statusCardH + statusGap
        let cardTop = ch - topAreaH
        let cardH = max(80, cardTop - cardBottom)
        formCard.frame = NSRect(x: 16, y: cardBottom, width: W - 32, height: cardH)
        formScrollView.frame = formCard.frame.insetBy(dx: 1, dy: 1)

        let docW = max(240, formScrollView.contentSize.width)
        let fieldW = max(160, docW - docFieldX - docPadH)
        let formMetrics = computeFormMetrics(forFieldWidth: fieldW)
        let googleGuideLabelH = formMetrics.googleGuideLabelH
        let googleGuideH = formMetrics.googleGuideH
        let formH = formMetrics.formH
        let cardContentH = formMetrics.cardContentH
        let finalDocH = max(cardContentH, formScrollView.contentSize.height)
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: finalDocH)

        var dy: CGFloat = cardPadV

        // 表单区域
        googleFormBox.isHidden = (selectedProvider != .googleDrive)
        panFormBox.isHidden = (selectedProvider != .cloud123)
        oauthFormBox.isHidden = !(selectedProvider == .dropbox || selectedProvider == .oneDrive)

        if selectedProvider == .googleDrive {
            googleFormBox.frame = NSRect(x: 0, y: dy, width: docW, height: formH)
            layoutFormRows(
                in: googleFormBox,
                rows: [
                    (Self.displayNameFieldTitle, googleNameField)
                ],
                labelX: docLabelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: docFieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                rowStep: rowStep,
                theme: theme
            )
            var gy = formH - fieldH - rowGap - googleOAuthBtnH
            let gOAuthW = min(fieldW, max(DesignTokens.scaledDimension(226), ceil(googleOAuthBtn.intrinsicContentSize.width)))
            googleOAuthBtn.frame = NSRect(x: docFieldX, y: gy, width: gOAuthW, height: googleOAuthBtnH)

            gy -= ((scale <= 1.0 ? 4 : 6) + gCustomToggleH)
            let gCustomW = min(fieldW, max(minTarget, ceil(googleCustomOAuthToggleBtn.intrinsicContentSize.width)))
            googleCustomOAuthToggleBtn.frame = NSRect(x: docFieldX - 4, y: gy, width: gCustomW, height: gCustomToggleH)

            googleOAuthGuideBox.isHidden = !showGoogleGuide
            if showGoogleGuide {
                gy -= (compactGap + googleGuideH)
                googleOAuthGuideBox.frame = NSRect(x: 0, y: gy, width: docW, height: googleGuideH)
                googleOAuthGuideLabel.frame = NSRect(x: docFieldX, y: gGuideBtnH + compactGap, width: fieldW, height: googleGuideLabelH)
                let gGuideW = min(fieldW, max(minTarget, ceil(googleOAuthGuideBtn.intrinsicContentSize.width)))
                googleOAuthGuideBtn.frame = NSRect(x: docFieldX - 4, y: 0, width: gGuideW, height: gGuideBtnH)
            }

            googleCustomOAuthBox.isHidden = !showGoogleCustomOAuthSection
            if showGoogleCustomOAuthSection {
                gy -= (compactGap + googleCustomOAuthH)
                googleCustomOAuthBox.frame = NSRect(x: 0, y: gy, width: docW, height: googleCustomOAuthH)
                layoutSubBoxRows(
                    in: googleCustomOAuthBox,
                    fields: [(googleClientIDField, subRowStep), (googleClientSecretField, 0)],
                    labelX: docLabelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: docFieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }

            gy -= (compactGap + gManualToggleH)
            let gManualW = min(fieldW, max(minTarget, ceil(googleManualToggleBtn.intrinsicContentSize.width)))
            googleManualToggleBtn.frame = NSRect(x: docFieldX - 4, y: gy, width: gManualW, height: gManualToggleH)

            googleManualBox.isHidden = !showGoogleManualSection
            if showGoogleManualSection {
                gy -= (compactGap + googleManualH)
                googleManualBox.frame = NSRect(x: 0, y: gy, width: docW, height: googleManualH)
                layoutSubBoxRows(
                    in: googleManualBox,
                    fields: [(googleAccessTokenField, subRowStep), (googleRefreshTokenField, 0)],
                    labelX: docLabelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: docFieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }
        } else if selectedProvider == .cloud123 {
            panFormBox.frame = NSRect(x: 0, y: dy, width: docW, height: formH)
            layoutFormRows(
                in: panFormBox,
                rows: [
                    (Self.displayNameFieldTitle, panNameField),
                    ("Client ID", panClientIDField),
                    ("Client Secret", panClientSecretField),
                ],
                labelX: docLabelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: docFieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                rowStep: rowStep,
                theme: theme
            )
            var py = formH - 3 * fieldH - 2 * rowGap - rowGap - panAuthBtnH
            let pAuthW = min(fieldW, max(DesignTokens.scaledDimension(196), ceil(panAuthBtn.intrinsicContentSize.width)))
            panAuthBtn.frame = NSRect(x: docFieldX, y: py, width: pAuthW, height: panAuthBtnH)

            py -= ((scale <= 1.0 ? 4 : 6) + pGuideBtnH)
            let pGuideW = min(fieldW, max(minTarget, ceil(panGuideBtn.intrinsicContentSize.width)))
            panGuideBtn.frame = NSRect(x: docFieldX - 4, y: py, width: pGuideW, height: pGuideBtnH)

            py -= (compactGap + pManualToggleH)
            let pManualW = min(fieldW, max(minTarget, ceil(panManualToggleBtn.intrinsicContentSize.width)))
            panManualToggleBtn.frame = NSRect(x: docFieldX - 4, y: py, width: pManualW, height: pManualToggleH)

            panManualBox.isHidden = !showPanManualSection
            if showPanManualSection {
                py -= (compactGap + panManualH)
                panManualBox.frame = NSRect(x: 0, y: py, width: docW, height: panManualH)
                layoutSubBoxRows(
                    in: panManualBox,
                    fields: [(panAccessTokenField, 6)],
                    labelX: docLabelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: docFieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }
        } else {
            oauthFormBox.frame = NSRect(x: 0, y: dy, width: docW, height: formH)
            let idLabel = (selectedProvider == .dropbox) ? "App Key" : "Client ID"
            let secretLabel = (selectedProvider == .dropbox) ? "App Secret" : "Client Secret"
            layoutFormRows(
                in: oauthFormBox,
                rows: [
                    (Self.displayNameFieldTitle, oauthNameField),
                    (idLabel, oauthClientIDField),
                    (secretLabel, oauthClientSecretField),
                ],
                labelX: docLabelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: docFieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                rowStep: rowStep,
                theme: theme
            )
            var oy = formH - 3 * fieldH - 2 * rowGap - rowGap - oauthSignInBtnH
            let oAuthW = min(fieldW, max(DesignTokens.scaledDimension(216), ceil(oauthSignInBtn.intrinsicContentSize.width)))
            oauthSignInBtn.frame = NSRect(x: docFieldX, y: oy, width: oAuthW, height: oauthSignInBtnH)

            oauthCancelBtn.isHidden = !isOAuthInProgress
            if isOAuthInProgress {
                let oCancelW = min(fieldW, max(minTarget, ceil(oauthCancelBtn.intrinsicContentSize.width)))
                if formMetrics.oauthActionStacked {
                    oy -= (compactGap + oauthCancelBtnH)
                    oauthCancelBtn.frame = NSRect(x: docFieldX, y: oy, width: oCancelW, height: oauthCancelBtnH)
                } else {
                    oauthCancelBtn.frame = NSRect(
                        x: docFieldX + oAuthW + compactGap,
                        y: oy,
                        width: oCancelW,
                        height: oauthCancelBtnH
                    )
                }
            } else {
                oauthCancelBtn.frame = .zero
            }

            let guideBoxH = formMetrics.oauthGuideBoxH
            oy -= (compactGap + guideBoxH)
            oauthSetupGuideBox.frame = NSRect(x: docFieldX, y: oy, width: fieldW, height: guideBoxH)
            let guideInnerW = max(120, fieldW - oauthGuidePadH * 2)
            var guideY = guideBoxH - oauthGuidePadV - formMetrics.oauthGuideHintH
            oauthSetupHintLabel.frame = NSRect(
                x: oauthGuidePadH,
                y: guideY,
                width: guideInnerW,
                height: formMetrics.oauthGuideHintH
            )

            guideY -= (oauthGuideInnerGap + formMetrics.oauthGuideURIRowH)
            let copyBtnW = min(guideInnerW, max(minTarget, ceil(oauthCopyRedirectURIBtn.intrinsicContentSize.width)))
            let uriLabelW = max(80, guideInnerW - copyBtnW - compactGap)
            let uriFont = oauthRedirectURILabel.font ?? DesignTokens.fontMonospace(10.5)
            let uriLineH = min(formMetrics.oauthGuideURIRowH, ceil(uriFont.ascender - uriFont.descender + uriFont.leading) + 2)
            oauthRedirectURILabel.frame = NSRect(
                x: oauthGuidePadH,
                y: guideY + floor((formMetrics.oauthGuideURIRowH - uriLineH) / 2),
                width: uriLabelW,
                height: uriLineH
            )
            oauthCopyRedirectURIBtn.frame = NSRect(
                x: oauthGuidePadH + uriLabelW + compactGap,
                y: guideY + floor((formMetrics.oauthGuideURIRowH - oauthCopyBtnH) / 2),
                width: copyBtnW,
                height: oauthCopyBtnH
            )

            guideY -= (oauthGuideInnerGap + formMetrics.oauthGuideScopesH)
            oauthScopesLabel.frame = NSRect(
                x: oauthGuidePadH,
                y: guideY,
                width: guideInnerW,
                height: formMetrics.oauthGuideScopesH
            )

            oy -= ((scale <= 1.0 ? 4 : 6) + oGuideBtnH)
            let oGuideW = min(fieldW, max(minTarget, ceil(oauthGuideBtn.intrinsicContentSize.width)))
            oauthGuideBtn.frame = NSRect(x: docFieldX - 4, y: oy, width: oGuideW, height: oGuideBtnH)

            oy -= (compactGap + oManualToggleH)
            let oManualW = min(fieldW, max(minTarget, ceil(oauthManualToggleBtn.intrinsicContentSize.width)))
            oauthManualToggleBtn.frame = NSRect(x: docFieldX - 4, y: oy, width: oManualW, height: oManualToggleH)

            oauthManualBox.isHidden = !showOAuthManualSection
            if showOAuthManualSection {
                oy -= (compactGap + oauthManualH)
                oauthManualBox.frame = NSRect(x: 0, y: oy, width: docW, height: oauthManualH)
                layoutSubBoxRows(
                    in: oauthManualBox,
                    fields: [(oauthAccessTokenField, subRowStep), (oauthRefreshTokenField, 0)],
                    labelX: docLabelX,
                    labelW: labelW,
                    labelH: formLabelH,
                    fieldX: docFieldX,
                    fieldW: fieldW,
                    fieldH: fieldH,
                    theme: theme
                )
            }
        }

        dy += formH + compactGap
        let advW = min(fieldW, max(minTarget, ceil(advancedToggleBtn.intrinsicContentSize.width)))
        advancedToggleBtn.frame = NSRect(x: docFieldX - 4, y: dy, width: advW, height: advToggleH)
        dy += advToggleH

        advancedBox.isHidden = !showAdvancedSection
        if showAdvancedSection {
            dy += compactGap
            advancedBox.frame = NSRect(x: 0, y: dy, width: docW, height: advH)
            layoutSubBoxRows(
                in: advancedBox,
                fields: [(customBaseURLField, 6)],
                labelX: docLabelX,
                labelW: labelW,
                labelH: formLabelH,
                fieldX: docFieldX,
                fieldW: fieldW,
                fieldH: fieldH,
                theme: theme
            )
            dy += advH
        }

        dy += colorGap
        colorLabel.frame = NSRect(
            x: docLabelX,
            y: dy + floor((colorRowH - formLabelH) / 2),
            width: labelW,
            height: formLabelH
        )
        colorStack.frame = NSRect(
            x: docFieldX,
            y: dy + floor((colorRowH - colorStackH) / 2),
            width: fieldW,
            height: colorStackH
        )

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
        updateColorSwatchFocusRings()
        rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponder: preferredInitialFirstResponder())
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

    internal static func contrastSafeStatusColor(
        for kind: StatusTone,
        theme: ResolvedTheme
    ) -> NSColor {
        let baseColor: NSColor
        switch kind {
        case .info:
            baseColor = theme.inkSecondary
        case .success:
            baseColor = theme.success
        case .warning:
            baseColor = theme.warning
        case .error:
            baseColor = theme.danger
        }
        return baseColor.blendedToEnsureContrast(
            over: theme.windowBackground,
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
    }

    private func applyStatusColors(for kind: StatusTone, theme: ResolvedTheme) {
        let resolvedColor = Self.contrastSafeStatusColor(for: kind, theme: theme)
        statusLabel.textColor = resolvedColor
        statusIcon.contentTintColor = resolvedColor
    }

    internal func setStatusForTesting(_ text: String, kind: StatusTone, spinning: Bool = false) {
        setStatus(text, kind: kind, spinning: spinning, announce: true)
    }

    private func setStatus(_ text: String, kind: StatusTone, spinning: Bool = false, announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        currentStatusKind = kind
        let symbolName: String
        let priority: NSAccessibilityPriorityLevel
        switch kind {
        case .info:
            symbolName = "checkmark.icloud"
            priority = .low
        case .success:
            symbolName = "checkmark.circle.fill"
            priority = .medium
        case .warning:
            symbolName = "exclamationmark.triangle.fill"
            priority = .high
        case .error:
            symbolName = "xmark.circle.fill"
            priority = .high
        }
        applyStatusColors(for: kind, theme: theme)
        statusLabel.setAccessibleStatus(
            text,
            priority: priority,
            channel: .cloudDrive,
            service: announcementService,
            element: window,
            announce: announce
        )
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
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
        let totalStr =
            quota.totalBytes.map { FileSizeFormatter.formatSystem($0) }
            ?? GotooL10n.text("cloud.quota.unlimited", defaultValue: "Unlimited")
        let who = (quota.accountEmailOrName?.isEmpty == false) ? "\(quota.accountEmailOrName!) · " : ""
        quotaLabel.stringValue = String(
            format: GotooL10n.text("cloud.quota.summaryFormat", defaultValue: "%@Used %@ / Total %@"),
            who,
            usedStr,
            totalStr
        )
        relayout()
    }

    private func validateCustomBaseURLIfPresent() -> Bool {
        let raw = customBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return true }
        do {
            _ = try CloudURLValidator.validateBaseURL(
                raw,
                purpose: GotooL10n.text("cloud.advanced.baseURLPurpose", defaultValue: "Custom server URL")
            )
            return true
        } catch let err as FileOpError {
            setStatus(
                String(
                    format: GotooL10n.text("cloud.advanced.invalidBaseURLFormat", defaultValue: "Invalid custom server URL: %@"),
                    err.message
                ),
                kind: .error
            )
            return false
        } catch {
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("cloud.advanced.validateBaseURLAction", defaultValue: "Validate custom server URL")
            )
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
            let fallbackName = GotooL10n.text("cloud.google.defaultName", defaultValue: "My Google Drive")
            return CloudDriveAccount(
                id: id,
                provider: .googleDrive,
                displayName: name.isEmpty ? fallbackName : name,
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
            let fallbackName = GotooL10n.text("cloud.pan123.defaultName", defaultValue: "My 123Pan")
            return CloudDriveAccount(
                id: id,
                provider: .cloud123,
                displayName: name.isEmpty ? fallbackName : name,
                accountIdentifier: resolvedIdentifier,
                customClientID: clientID.isEmpty ? nil : clientID,
                customBaseURL: customBase.isEmpty ? nil : customBase,
                rootFolderID: editingRootFolderID ?? CloudProviderKind.cloud123.rootFolderID,
                isEnabled: true,
                lastQuota: lastQuota,
                createdAt: editingCreatedAt ?? Date()
            )
        case .dropbox:
            let name = oauthNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = GotooL10n.text("cloud.dropbox.defaultName", defaultValue: "My Dropbox")
            return CloudDriveAccount(
                id: id,
                provider: .dropbox,
                displayName: name.isEmpty ? fallbackName : name,
                accountIdentifier: resolvedIdentifier,
                customClientID: clientID.isEmpty ? nil : clientID,
                customBaseURL: customBase.isEmpty ? nil : customBase,
                rootFolderID: editingRootFolderID ?? CloudProviderKind.dropbox.rootFolderID,
                isEnabled: true,
                lastQuota: lastQuota,
                createdAt: editingCreatedAt ?? Date()
            )
        case .oneDrive:
            let name = oauthNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let clientID = oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = GotooL10n.text("cloud.onedrive.defaultName", defaultValue: "My OneDrive")
            return CloudDriveAccount(
                id: id,
                provider: .oneDrive,
                displayName: name.isEmpty ? fallbackName : name,
                accountIdentifier: resolvedIdentifier,
                customClientID: clientID.isEmpty ? nil : clientID,
                customBaseURL: customBase.isEmpty ? nil : customBase,
                rootFolderID: editingRootFolderID ?? CloudProviderKind.oneDrive.rootFolderID,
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

    @objc private func copyOAuthRedirectURIClicked() {
        let uri = LoopbackOAuthListener.defaultFixedRedirectURI
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uri, forType: .string)
        setStatus(
            String(
                format: GotooL10n.text("cloud.oauth.copiedRedirectURIFormat", defaultValue: "Copied Redirect URI: %@"),
                uri
            ),
            kind: .info,
            spinning: isOAuthInProgress
        )
    }

    @objc private func cancelProviderOAuthClicked() {
        cancelActiveAuthTask(updateStatus: true)
    }

    @objc private func openOAuthProviderSetupGuideClicked() {
        let targetURL = (selectedProvider == .dropbox) ? Self.dropboxSetupGuideURL : Self.oneDriveSetupGuideURL
        NSWorkspace.shared.open(targetURL)
    }

    @objc private func toggleOAuthManualSection() {
        showOAuthManualSection.toggle()
        updateDisclosureButton(oauthManualToggleBtn, expanded: showOAuthManualSection, postNotification: true)
        relayout()
    }

    @objc private func toggleGoogleCustomOAuthSection() {
        showGoogleCustomOAuthSection.toggle()
        updateDisclosureButton(googleCustomOAuthToggleBtn, expanded: showGoogleCustomOAuthSection, postNotification: true)
        relayout()
    }

    @objc private func toggleGoogleManualSection() {
        showGoogleManualSection.toggle()
        updateDisclosureButton(googleManualToggleBtn, expanded: showGoogleManualSection, postNotification: true)
        relayout()
    }

    @objc private func togglePanManualSection() {
        showPanManualSection.toggle()
        updateDisclosureButton(panManualToggleBtn, expanded: showPanManualSection, postNotification: true)
        relayout()
    }

    @objc private func toggleAdvancedSection() {
        showAdvancedSection.toggle()
        updateDisclosureButton(advancedToggleBtn, expanded: showAdvancedSection, postNotification: true)
        relayout()
    }

    @objc private func pickColor(_ sender: NSButton) {
        let raw = sender.identifier?.rawValue ?? ""
        selectedColorHex = raw.isEmpty ? nil : raw
        updateColorSelectionUI(postNotification: true)
    }

    @objc private func cancelClicked() {
        announcementService.cancelPending(for: .cloudDrive)
        cancelActiveAuthTask(updateStatus: false)
        window?.close()
    }

    @objc private func startGoogleOAuthClicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let clientID = effectiveGoogleClientID()
        guard !clientID.isEmpty else {
            showGoogleCustomOAuthSection = true
            updateGoogleOAuthButtonState()
            relayout()
            setStatus(
                GotooL10n.text(
                    "cloud.google.status.missingClientID",
                    defaultValue: "Please enter a custom Google OAuth Client ID (Desktop App credential) first"
                ),
                kind: .error
            )
            return
        }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let secret = googleClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = currentAccountDraft(id: accountID)
        let service = AppState.shared.cloudDriveService
        service.googleClient.saveClientSecret(secret.isEmpty ? nil : secret, accountID: accountID)

        authTask?.cancel()
        setStatus(
            GotooL10n.text("cloud.google.status.openingBrowser", defaultValue: "Opening browser to sign in to Google…"),
            kind: .info,
            spinning: true
        )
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
                self.setStatus(
                    String(
                        format: GotooL10n.text("cloud.google.status.authFailedFormat", defaultValue: "Google authorization failed: %@"),
                        err.message
                    ),
                    kind: .error
                )
            case .success:
                self.setStatus(
                    GotooL10n.text(
                        "cloud.google.status.fetchingQuota",
                        defaultValue: "Authorized. Fetching Google Drive storage quota…"
                    ),
                    kind: .info,
                    spinning: true
                )
                let quotaRes = await service.fetchQuota(account: draft)
                if Task.isCancelled { return }
                switch quotaRes {
                case .success(let quota):
                    self.lastQuota = quota
                    if let email = quota.accountEmailOrName, !email.isEmpty {
                        self.resolvedIdentifier = email
                    }
                    self.updateQuotaPreview(quota)
                    self.setStatus(
                        GotooL10n.text("cloud.google.status.verifiedSuccess", defaultValue: "✓ Google Drive authorized and verified"),
                        kind: .success
                    )
                case .failure(let err):
                    self.setStatus(
                        String(
                            format: GotooL10n.text(
                                "cloud.google.status.quotaWarningFormat",
                                defaultValue: "✓ Authorization token received, but quota check failed: %@"
                            ),
                            err.message
                        ),
                        kind: .warning
                    )
                }
            }
        }
    }

    @objc private func authenticatePan123Clicked() {
        guard validateCustomBaseURLIfPresent() else { return }
        let clientID = panClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = panClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            setStatus(
                GotooL10n.text(
                    "cloud.pan123.status.missingCredentials",
                    defaultValue: "Please enter 123Pan Client ID and Client Secret first (see guide above)"
                ),
                kind: .error
            )
            return
        }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let draft = currentAccountDraft(id: accountID)
        let service = AppState.shared.cloudDriveService

        authTask?.cancel()
        setStatus(
            GotooL10n.text("cloud.pan123.status.verifying", defaultValue: "Verifying 123Pan account credentials…"),
            kind: .info,
            spinning: true
        )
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
                self.setStatus(
                    String(
                        format: GotooL10n.text("cloud.pan123.status.authFailedFormat", defaultValue: "123Pan authentication failed: %@"),
                        err.message
                    ),
                    kind: .error
                )
            case .success:
                self.setStatus(
                    GotooL10n.text("cloud.pan123.status.fetchingQuota", defaultValue: "Signed in. Fetching storage quota…"),
                    kind: .info,
                    spinning: true
                )
                let quotaRes = await service.fetchQuota(account: draft)
                if Task.isCancelled { return }
                switch quotaRes {
                case .success(let quota):
                    self.lastQuota = quota
                    if let name = quota.accountEmailOrName, !name.isEmpty {
                        self.resolvedIdentifier = name
                    }
                    self.updateQuotaPreview(quota)
                    self.setStatus(
                        GotooL10n.text("cloud.pan123.status.verifiedSuccess", defaultValue: "✓ 123Pan connected and verified"),
                        kind: .success
                    )
                case .failure(let err):
                    self.setStatus(
                        String(
                            format: GotooL10n.text(
                                "cloud.pan123.status.quotaWarningFormat",
                                defaultValue: "✓ Credentials valid, but quota check failed: %@"
                            ),
                            err.message
                        ),
                        kind: .warning
                    )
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
                setStatus(
                    GotooL10n.text(
                        "cloud.google.status.signInOrTokenRequired",
                        defaultValue: "Please sign in with Google in your browser or enter an access token first"
                    ),
                    kind: .error
                )
                return
            }
            runQuotaCheck(for: draft)
        } else if selectedProvider == .cloud123 {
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
                setStatus(
                    GotooL10n.text(
                        "cloud.pan123.status.credentialsOrTokenRequired",
                        defaultValue: "Please enter 123Pan App ID and Secret, or provide an access token"
                    ),
                    kind: .error
                )
            }
        } else {
            let manualAccess = oauthAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let manualRefresh = oauthRefreshTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = oauthClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = currentAccountDraft(id: accountID)
            if !manualAccess.isEmpty {
                _ = service.saveDirectAccessToken(
                    account: draft,
                    accessToken: manualAccess,
                    refreshToken: manualRefresh.isEmpty ? nil : manualRefresh,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            } else if !secret.isEmpty {
                if selectedProvider == .dropbox {
                    _ = service.dropboxClient.saveClientSecret(secret, accountID: accountID)
                } else {
                    _ = service.oneDriveClient.saveClientSecret(secret, accountID: accountID)
                }
            }
            guard service.hasCredentialsOrToken(for: draft) else {
                setStatus(
                    GotooL10n.text(
                        "cloud.oauth.signInOrEnterTokenPrompt",
                        defaultValue: "Please sign in with browser or enter an access token first"
                    ),
                    kind: .error
                )
                return
            }
            runQuotaCheck(for: draft)
        }
    }

    @objc private func startProviderOAuthClicked() {
        guard !isOAuthInProgress else { return }
        guard validateCustomBaseURLIfPresent() else { return }
        guard selectedProvider == .dropbox || selectedProvider == .oneDrive else { return }
        let clientID = oauthClientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            setStatus(
                GotooL10n.text("cloud.oauth.missingClientID", defaultValue: "Please enter a Client ID / App Key first"),
                kind: .error
            )
            return
        }
        let accountID = editingAccountID ?? UUID()
        editingAccountID = accountID
        let secret = oauthClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = currentAccountDraft(id: accountID)
        let service = AppState.shared.cloudDriveService
        let providerTitle = selectedProvider.localizedTitle

        authTask?.cancel()
        let authToken = UUID()
        activeAuthToken = authToken
        isOAuthInProgress = true
        updateOAuthSignInButtonState()
        setStatus(
            String(
                format: GotooL10n.text("cloud.oauth.openingBrowserFormat", defaultValue: "Opening browser to sign in to %@…"),
                providerTitle
            ),
            kind: .info,
            spinning: true
        )
        quotaLabel.stringValue = ""

        let provider = selectedProvider
        let customHandler = providerOAuthHandlerForTesting
        authTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let authRes: Result<CloudOAuthToken, FileOpError>
            if let customHandler {
                authRes = await customHandler(provider, draft, clientID, secret.isEmpty ? nil : secret)
            } else if provider == .dropbox {
                authRes = await service.authenticateDropboxWithOAuth(
                    account: draft,
                    clientID: clientID,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            } else {
                authRes = await service.authenticateOneDriveWithOAuth(
                    account: draft,
                    clientID: clientID,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            }
            guard !Task.isCancelled, self.activeAuthToken == authToken else { return }
            switch authRes {
            case .failure(let err):
                self.isOAuthInProgress = false
                self.activeAuthToken = nil
                self.updateOAuthSignInButtonState()
                self.setStatus(
                    String(
                        format: GotooL10n.text("cloud.oauth.authFailedFormat", defaultValue: "%@ authorization failed: %@"),
                        providerTitle,
                        err.message
                    ),
                    kind: .error
                )
            case .success:
                self.setStatus(
                    String(
                        format: GotooL10n.text("cloud.oauth.fetchingQuotaFormat", defaultValue: "Authorized. Fetching %@ storage quota…"),
                        providerTitle
                    ),
                    kind: .info,
                    spinning: true
                )
                let quotaRes = await service.fetchQuota(account: draft)
                guard !Task.isCancelled, self.activeAuthToken == authToken else { return }
                self.isOAuthInProgress = false
                self.activeAuthToken = nil
                self.updateOAuthSignInButtonState()
                switch quotaRes {
                case .success(let quota):
                    self.lastQuota = quota
                    if let email = quota.accountEmailOrName, !email.isEmpty {
                        self.resolvedIdentifier = email
                    }
                    self.updateQuotaPreview(quota)
                    self.setStatus(
                        String(
                            format: GotooL10n.text("cloud.oauth.verifiedSuccessFormat", defaultValue: "✓ %@ authorized and verified"),
                            providerTitle
                        ),
                        kind: .success
                    )
                case .failure(let err):
                    self.setStatus(
                        String(
                            format: GotooL10n.text("cloud.oauth.quotaWarningFormat", defaultValue: "✓ Token saved, but quota check failed: %@"),
                            err.message
                        ),
                        kind: .warning
                    )
                }
            }
        }
    }

    private func runQuotaCheck(for draft: CloudDriveAccount) {
        let service = AppState.shared.cloudDriveService
        authTask?.cancel()
        setStatus(
            GotooL10n.text("cloud.status.testingQuota", defaultValue: "Testing connection and fetching quota…"),
            kind: .info,
            spinning: true
        )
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
                self.setStatus(
                    GotooL10n.text("cloud.status.quotaSuccess", defaultValue: "✓ Connection verified and quota loaded"),
                    kind: .success
                )
            case .failure(let err):
                self.setStatus(
                    String(
                        format: GotooL10n.text("cloud.status.quotaFailedFormat", defaultValue: "Connection test failed: %@"),
                        err.message
                    ),
                    kind: .error
                )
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
                setStatus(
                    GotooL10n.text(
                        "cloud.google.status.signInOrTokenRequired",
                        defaultValue: "Please sign in with Google in your browser or enter an access token first"
                    ),
                    kind: .error
                )
                return
            }
            finalizeSave(account: draft)
        } else if selectedProvider == .cloud123 {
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
                setStatus(
                    GotooL10n.text(
                        "cloud.pan123.status.credentialsOrTokenRequired",
                        defaultValue: "Please enter 123Pan App ID and Secret, or provide an access token"
                    ),
                    kind: .error
                )
                return
            }

            authTask?.cancel()
            setStatus(
                GotooL10n.text("cloud.pan123.status.verifyingBeforeSave", defaultValue: "Verifying 123Pan credentials and saving…"),
                kind: .info,
                spinning: true
            )
            authTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let authRes = await service.authenticatePan123(account: draft, clientID: clientID, clientSecret: clientSecret)
                if Task.isCancelled { return }
                switch authRes {
                case .failure(let err):
                    self.setStatus(
                        String(
                            format: GotooL10n.text(
                                "cloud.pan123.status.authBeforeSaveFailedFormat",
                                defaultValue: "Authentication before saving failed: %@"
                            ),
                            err.message
                        ),
                        kind: .error
                    )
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
        } else {
            let manualAccess = oauthAccessTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let manualRefresh = oauthRefreshTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = oauthClientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = currentAccountDraft(id: accountID)

            if !manualAccess.isEmpty {
                _ = service.saveDirectAccessToken(
                    account: draft,
                    accessToken: manualAccess,
                    refreshToken: manualRefresh.isEmpty ? nil : manualRefresh,
                    clientSecret: secret.isEmpty ? nil : secret
                )
            } else if selectedProvider == .dropbox {
                _ = service.dropboxClient.saveClientSecret(secret.isEmpty ? nil : secret, accountID: accountID)
            } else {
                _ = service.oneDriveClient.saveClientSecret(secret.isEmpty ? nil : secret, accountID: accountID)
            }

            guard service.hasCredentialsOrToken(for: draft) else {
                setStatus(
                    GotooL10n.text(
                        "cloud.oauth.signInOrEnterTokenPrompt",
                        defaultValue: "Please sign in with browser or enter an access token first"
                    ),
                    kind: .error
                )
                return
            }
            finalizeSave(account: draft)
        }
    }

    private func finalizeSave(account: CloudDriveAccount) {
        AppState.shared.saveCloudAccount(account)
        AppState.shared.setLocationColor(selectedColorHex, forLocationKey: "cloud:\(account.id.uuidString)")
        AppState.shared.setStatus(
            String(
                format: GotooL10n.text("cloud.status.connectedAccountFormat", defaultValue: "Connected cloud drive: %@"),
                account.displayName
            ),
            severity: .success
        )
        onAccountSaved?(account)
        window?.close()
    }
}

@MainActor
private final class CloudDriveColorRadioButton: NSButton {

    var isSelectedOption: Bool = false {
        didSet {
            if isSelectedOption != oldValue {
                needsDisplay = true
            }
        }
    }

    private(set) var showsKeyboardFocusRing: Bool = false
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    private let horizontalPadding: CGFloat = 8
    private let verticalPadding: CGFloat = 2

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.focusRingType = .none
        self.bezelStyle = .flexiblePush
        self.font = DesignTokens.fontMicro(10)
    }

    override var isFlipped: Bool { true }

    override var font: NSFont? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        let activeFont = font ?? DesignTokens.fontMicro(10)
        let titleSize = (title as NSString).size(withAttributes: [.font: activeFont])
        let width = max(DesignTokens.minPointerTarget, ceil(titleSize.width) + horizontalPadding * 2)
        let height = max(DesignTokens.minPointerTarget, ceil(titleSize.height) + verticalPadding * 2 + 4)
        return NSSize(width: width, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        needsDisplay = true
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if isEnabled && mods.isEmpty && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        showsKeyboardFocusRing = !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .radioButton
    }

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        nil
    }

    override func isAccessibilitySelected() -> Bool {
        isSelectedOption
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let cornerRadius = DesignTokens.radiusControl
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let bg: NSColor
        let border: NSColor?
        let fg: NSColor
        if isSelectedOption {
            bg = theme.accentSoft
            border = theme.accent.withAlphaComponent(theme.isIncreasedContrast ? 0.85 : 0.45)
            fg = theme.accent.blendedToEnsureContrast(
                over: bg.composited(over: theme.windowBackground),
                minimumRatio: 4.5,
                target: theme.inkPrimary
            )
        } else {
            bg = isHovered ? theme.controlHover : theme.controlBg
            border = isHovered ? theme.controlBorderHover : theme.controlBorder
            fg = theme.inkPrimary
        }

        bg.setFill()
        path.fill()
        if let border {
            border.setStroke()
            path.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            path.stroke()
        }

        let activeFont = font ?? DesignTokens.fontMicro(10)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: activeFont,
            .foregroundColor: fg,
        ]
        _ = GotooTextMetrics.drawOpticallyCenteredText(
            title,
            attributes: attrs,
            in: bounds,
            alignment: .center,
            isFlipped: true,
            backingScale: window?.backingScaleFactor ?? 2.0
        )

        if showsKeyboardFocusRing && isEnabled && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 1),
                xRadius: max(1, cornerRadius - 1),
                yRadius: max(1, cornerRadius - 1)
            )
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}
