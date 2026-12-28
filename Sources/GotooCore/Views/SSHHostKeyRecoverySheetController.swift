import AppKit

/// User decision returned from `SSHHostKeyRecoverySheetController`.
public enum SSHHostKeyRecoveryDecision: Equatable, Sendable {
    case cancel
    case replaceKeyAndReconnect(fingerprints: [SSHHostKeyFingerprint])
    case trustUnknownKeyAndConnect(fingerprints: [SSHHostKeyFingerprint])
}

/// Typed outcome returned by `SSHHostKeyRecoveryCoordinator`.
public enum SSHHostKeyRecoveryOutcome: Sendable {
    case cancelled
    case succeeded
    case failed(FileOpError)
}

/// Shared coordinator that presents `SSHHostKeyRecoverySheetController` and applies
/// the user's verified host-key decision to `known_hosts`.
@MainActor
public enum SSHHostKeyRecoveryCoordinator {
    public static func run(
        info: SSHHostKeyMismatchInfo,
        in window: NSWindow?,
        fingerprintLoader: (@Sendable (String, Int) async -> Result<[SSHHostKeyFingerprint], FileOpError>)? = nil,
        onViewTranscript: (() -> Void)? = nil,
        controlMasterPool: SSHControlMasterPool = .shared
    ) async -> SSHHostKeyRecoveryOutcome {
        let decision = await SSHHostKeyRecoverySheetController.present(
            info: info,
            in: window,
            fingerprintLoader: fingerprintLoader,
            onViewTranscript: onViewTranscript
        )
        return await apply(
            decision: decision,
            for: info,
            controlMasterPool: controlMasterPool
        )
    }

    public static func apply(
        decision: SSHHostKeyRecoveryDecision,
        for info: SSHHostKeyMismatchInfo,
        controlMasterPool: SSHControlMasterPool = .shared
    ) async -> SSHHostKeyRecoveryOutcome {
        let targetPath = info.targetKnownHostsPath
        switch decision {
        case .cancel:
            return .cancelled
        case .replaceKeyAndReconnect(let fingerprints):
            let result = await SSHHostKeyService.replaceKnownHostKey(
                host: info.host,
                port: info.port,
                fingerprints: fingerprints,
                knownHostsPath: targetPath,
                controlMasterPool: controlMasterPool
            )
            switch result {
            case .success:
                return .succeeded
            case .failure(let error):
                return .failed(error)
            }
        case .trustUnknownKeyAndConnect(let fingerprints):
            let result = SSHHostKeyService.trustUnknownHostKey(
                host: info.host,
                port: info.port,
                fingerprints: fingerprints,
                knownHostsPath: targetPath,
                controlMasterPool: controlMasterPool
            )
            switch result {
            case .success:
                return .succeeded
            case .failure(let error):
                return .failed(error)
            }
        }
    }
}

/// Interactive confirmation sheet for changed or unknown SSH host keys.
/// Fetches the server's current SHA-256 fingerprint on demand without modifying `~/.ssh/known_hosts`
/// until the user explicitly confirms.
@MainActor
public final class SSHHostKeyRecoverySheetController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    /// Testing hook bypassing real sheet presentation when non-nil.
    public static var presentationHandlerForTesting: ((_ info: SSHHostKeyMismatchInfo) -> SSHHostKeyRecoveryDecision)?

    /// Convenience async presenter serialized through `WindowSheetCoordinator`.
    public static func present(
        info: SSHHostKeyMismatchInfo,
        in window: NSWindow?,
        fingerprintLoader: (@Sendable (String, Int) async -> Result<[SSHHostKeyFingerprint], FileOpError>)? = nil,
        onViewTranscript: (() -> Void)? = nil
    ) async -> SSHHostKeyRecoveryDecision {
        if let hook = presentationHandlerForTesting {
            return hook(info)
        }
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: fingerprintLoader,
            onViewTranscript: onViewTranscript
        )
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    public let info: SSHHostKeyMismatchInfo
    public private(set) var decision: SSHHostKeyRecoveryDecision = .cancel
    public private(set) var loadedFingerprints: [SSHHostKeyFingerprint] = []

    private let fingerprintLoader: @Sendable (String, Int) async -> Result<[SSHHostKeyFingerprint], FileOpError>
    private let onViewTranscript: (() -> Void)?
    private var fetchTask: Task<Void, Never>?
    private var fetchGeneration: UInt64 = 0
    private var didFinish = false

    private let headerIconView: GotooCenteredSymbolView
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .left)
    private let targetLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .left)
    private let warningCard = BackgroundView(frame: .zero)
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    private let offendingLabel = NSTextField(wrappingLabelWithString: "")

    private let fingerprintHeaderLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .left)
    public let retryButton: GotooPillButton
    private let fingerprintCard = BackgroundView(frame: .zero)
    private let fingerprintSpinner = NSProgressIndicator(frame: .zero)
    private let fingerprintTextView = NSTextView(frame: .zero)
    private let fingerprintScrollView = NSScrollView(frame: .zero)

    private let footerDivider = NSBox(frame: .zero)
    public let viewTranscriptButton: GotooPillButton
    public let cancelButton: GotooPillButton
    public let confirmButton: GotooPillButton

    private var hasVerifiedKeyLines: Bool {
        loadedFingerprints.contains { fp in
            let trimmed = fp.rawKeyLine.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }
    }

    public init(
        info: SSHHostKeyMismatchInfo,
        fingerprintLoader: (@Sendable (String, Int) async -> Result<[SSHHostKeyFingerprint], FileOpError>)? = nil,
        onViewTranscript: (() -> Void)? = nil
    ) {
        self.info = info
        self.fingerprintLoader =
            fingerprintLoader
            ?? { host, port in
                await SSHHostKeyService.fetchServerFingerprints(host: host, port: port)
            }
        self.onViewTranscript = onViewTranscript

        let symbolName = info.isUnknownHostKey ? "key.viewfinder" : "exclamationmark.shield.fill"
        self.headerIconView = GotooCenteredSymbolView(
            symbol: symbolName,
            pointSize: 22,
            weight: .semibold,
            accessibilityLabel: info.isUnknownHostKey
                ? GotooL10n.text("sshHostKey.sheet.unknownTitle", defaultValue: "Verify SSH Host Key")
                : GotooL10n.text("sshHostKey.sheet.changedTitle", defaultValue: "SSH Host Key Has Changed")
        )
        self.retryButton = GotooPillButton(
            title: GotooL10n.text("sshHostKey.sheet.retry", defaultValue: "Retry"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text(
                "sshHostKey.sheet.retryTooltip",
                defaultValue: "Retry fetching the server SHA-256 fingerprint"
            )
        )
        self.viewTranscriptButton = GotooPillButton(
            title: GotooL10n.text("sshHostKey.sheet.viewTranscript", defaultValue: "View Transcript"),
            symbol: "doc.text.magnifyingglass",
            style: .ghost,
            tooltip: GotooL10n.text("sshHostKey.sheet.viewTranscriptTooltip", defaultValue: "Open the live Protocol Transcript window")
        )
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("sshHostKey.sheet.cancel", defaultValue: "Cancel"),
            style: .neutral,
            tooltip: GotooL10n.text("sshHostKey.sheet.cancelTooltip", defaultValue: "Cancel without modifying known_hosts (Esc)")
        )
        self.confirmButton = GotooPillButton(
            title: info.isUnknownHostKey
                ? GotooL10n.text("sshHostKey.sheet.trustAndConnect", defaultValue: "Trust Key and Connect")
                : GotooL10n.text("sshHostKey.sheet.replaceAndReconnect", defaultValue: "Replace Key and Reconnect"),
            symbol: info.isUnknownHostKey ? "checkmark.shield" : "arrow.triangle.2.circlepath",
            style: info.isUnknownHostKey ? .accent : .destructivePrimary,
            tooltip: info.isUnknownHostKey
                ? GotooL10n.text("sshHostKey.sheet.trustTooltip", defaultValue: "Save this SHA-256 host key to ~/.ssh/known_hosts and reconnect")
                : GotooL10n.text(
                    "sshHostKey.sheet.replaceTooltip",
                    defaultValue: "Remove the old known_hosts entry, clear pooled sockets, and reconnect"
                )
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 396),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title =
            info.isUnknownHostKey
            ? GotooL10n.text("sshHostKey.sheet.unknownTitle", defaultValue: "Verify SSH Host Key")
            : GotooL10n.text("sshHostKey.sheet.changedTitle", defaultValue: "SSH Host Key Has Changed")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        buildUI()
        applyTextScale()
        applyTheme()
        registerForThemeUpdates()
        beginFingerprintFetch()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = []
        if !retryButton.isHidden {
            roots.append(retryButton)
        }
        roots.append(contentsOf: [viewTranscriptButton, cancelButton, confirmButton])
        return roots
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        cancelButton
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let width: CGFloat = 540
        let pad: CGFloat = 20

        headerIconView.frame = NSRect(x: pad, y: 332, width: 34, height: 34)
        content.addSubview(headerIconView)

        titleLabel.stringValue =
            info.isUnknownHostKey
            ? GotooL10n.text("sshHostKey.sheet.unknownTitle", defaultValue: "Verify SSH Host Key")
            : GotooL10n.text("sshHostKey.sheet.changedTitle", defaultValue: "SSH Host Key Has Changed")
        titleLabel.frame = NSRect(x: pad + 44, y: 348, width: width - pad * 2 - 44, height: 22)
        content.addSubview(titleLabel)

        targetLabel.stringValue = String(
            format: GotooL10n.text("sshHostKey.sheet.targetFormat", defaultValue: "Host: %@ (Port %lld)"),
            info.host,
            Int64(info.port)
        )
        targetLabel.frame = NSRect(x: pad + 44, y: 328, width: width - pad * 2 - 44, height: 18)
        content.addSubview(targetLabel)

        warningCard.cornerRadius = DesignTokens.radiusCard
        warningCard.borderWidth = DesignTokens.strokeRegular
        warningCard.frame = NSRect(x: pad, y: 232, width: width - pad * 2, height: 84)
        content.addSubview(warningCard)

        warningLabel.lineBreakMode = .byWordWrapping
        warningLabel.maximumNumberOfLines = 4
        warningLabel.stringValue =
            info.isUnknownHostKey
            ? GotooL10n.text(
                "sshHostKey.sheet.unknownWarning",
                defaultValue:
                    "The authenticity of this server cannot be established automatically. Confirm the SHA-256 fingerprint below with your server administrator before trusting it."
            )
            : GotooL10n.text(
                "sshHostKey.sheet.mitmWarning",
                defaultValue:
                    "Warning: This server's SSH host key differs from the key stored in ~/.ssh/known_hosts. Someone could be intercepting your connection (man-in-the-middle attack), or the server may have been rebuilt."
            )
        warningLabel.frame = NSRect(x: 12, y: 24, width: warningCard.frame.width - 24, height: 52)
        warningCard.addSubview(warningLabel)

        if let offending = info.offendingLocationDisplay {
            offendingLabel.stringValue = String(
                format: GotooL10n.text("sshHostKey.sheet.offendingLineFormat", defaultValue: "Offending known_hosts entry: %@"),
                offending
            )
        } else {
            offendingLabel.stringValue = String(
                format: GotooL10n.text("sshHostKey.sheet.knownHostsPathFormat", defaultValue: "Known hosts file: %@"),
                SSHHostKeyService.defaultKnownHostsPath
            )
        }
        offendingLabel.lineBreakMode = .byTruncatingMiddle
        offendingLabel.maximumNumberOfLines = 1
        offendingLabel.frame = NSRect(x: 12, y: 6, width: warningCard.frame.width - 24, height: 16)
        warningCard.addSubview(offendingLabel)

        fingerprintHeaderLabel.stringValue = GotooL10n.text(
            "sshHostKey.sheet.fingerprintHeader",
            defaultValue: "Current Server SHA-256 Fingerprint"
        )
        fingerprintHeaderLabel.frame = NSRect(x: pad, y: 204, width: width - pad * 2 - 96, height: 20)
        content.addSubview(fingerprintHeaderLabel)

        retryButton.target = self
        retryButton.action = #selector(retryClicked)
        retryButton.frame = NSRect(x: width - pad - 88, y: 201, width: 88, height: 24)
        retryButton.isHidden = true
        content.addSubview(retryButton)

        fingerprintCard.cornerRadius = DesignTokens.radiusControl
        fingerprintCard.borderWidth = DesignTokens.strokeHairline
        fingerprintCard.frame = NSRect(x: pad, y: 66, width: width - pad * 2, height: 132)
        content.addSubview(fingerprintCard)

        fingerprintSpinner.style = .spinning
        fingerprintSpinner.controlSize = .small
        fingerprintSpinner.isDisplayedWhenStopped = false
        fingerprintSpinner.frame = NSRect(x: 14, y: 102, width: 16, height: 16)
        fingerprintCard.addSubview(fingerprintSpinner)

        fingerprintTextView.isEditable = false
        fingerprintTextView.isSelectable = true
        fingerprintTextView.drawsBackground = false
        fingerprintTextView.textContainerInset = NSSize(width: 8, height: 8)
        fingerprintTextView.isHorizontallyResizable = false
        fingerprintTextView.isVerticallyResizable = true
        fingerprintTextView.autoresizingMask = [.width]
        fingerprintTextView.textContainer?.widthTracksTextView = true

        fingerprintScrollView.drawsBackground = false
        fingerprintScrollView.hasVerticalScroller = true
        fingerprintScrollView.autohidesScrollers = true
        fingerprintScrollView.documentView = fingerprintTextView
        fingerprintScrollView.frame = NSRect(x: 4, y: 4, width: fingerprintCard.frame.width - 8, height: fingerprintCard.frame.height - 8)
        fingerprintCard.addSubview(fingerprintScrollView)

        footerDivider.boxType = .separator
        footerDivider.frame = NSRect(x: 0, y: 52, width: width, height: 1)
        content.addSubview(footerDivider)

        viewTranscriptButton.target = self
        viewTranscriptButton.action = #selector(viewTranscriptClicked)
        viewTranscriptButton.frame = NSRect(x: pad, y: 12, width: 136, height: 28)
        content.addSubview(viewTranscriptButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: width - pad - 284, y: 12, width: 84, height: 28)
        content.addSubview(cancelButton)

        confirmButton.target = self
        confirmButton.action = #selector(confirmClicked)
        confirmButton.frame = NSRect(x: width - pad - 192, y: 12, width: 192, height: 28)
        confirmButton.isEnabled = false
        content.addSubview(confirmButton)
    }

    private func setRetryButtonHidden(_ hidden: Bool) {
        guard retryButton.isHidden != hidden else { return }
        retryButton.isHidden = hidden
        rebuildKeyViewLoop()
    }

    private func beginFingerprintFetch() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchGeneration &+= 1
        let generation = fetchGeneration

        loadedFingerprints = []
        confirmButton.isEnabled = false
        setRetryButtonHidden(true)

        fingerprintSpinner.isHidden = false
        fingerprintSpinner.startAnimation(nil)
        fingerprintTextView.string = GotooL10n.text(
            "sshHostKey.sheet.loadingFingerprint",
            defaultValue: "    Fetching current server SHA-256 fingerprint via ssh-keyscan…"
        )
        let host = info.host
        let port = info.port
        let loader = fingerprintLoader
        fetchTask = Task { @MainActor [weak self] in
            let result = await loader(host, port)
            guard let self, !Task.isCancelled, self.fetchGeneration == generation else { return }
            self.fingerprintSpinner.stopAnimation(nil)
            self.fingerprintSpinner.isHidden = true
            switch result {
            case .success(let fingerprints):
                self.loadedFingerprints = fingerprints
                if self.hasVerifiedKeyLines {
                    let lines = fingerprints.map { fp in
                        if let bits = fp.bits {
                            return "\(fp.keyType) (\(bits)-bit)\n\(fp.sha256Fingerprint)"
                        }
                        return "\(fp.keyType)\n\(fp.sha256Fingerprint)"
                    }
                    self.fingerprintTextView.string = lines.joined(separator: "\n\n")
                    self.confirmButton.isEnabled = true
                    self.setRetryButtonHidden(true)
                } else {
                    self.fingerprintTextView.string =
                        fingerprints.isEmpty
                        ? GotooL10n.text(
                            "sshHostKey.error.noKeysReturned",
                            defaultValue: "Could not retrieve the server's SSH host key fingerprint."
                        )
                        : GotooL10n.text(
                            "sshHostKey.error.noKeyLinesToTrust",
                            defaultValue: "No verified host key data is available to save."
                        )
                    self.confirmButton.isEnabled = false
                    self.setRetryButtonHidden(false)
                }
            case .failure(let err):
                self.loadedFingerprints = []
                self.fingerprintTextView.string = String(
                    format: GotooL10n.text(
                        "sshHostKey.sheet.fetchFailedFormat",
                        defaultValue: "Unable to fetch server fingerprint:\n%@"
                    ),
                    err.message
                )
                self.confirmButton.isEnabled = false
                self.setRetryButtonHidden(false)
            }
            self.applyTheme()
        }
    }

    @objc private func retryClicked() {
        beginFingerprintFetch()
    }

    @objc private func viewTranscriptClicked() {
        if let onViewTranscript {
            onViewTranscript()
        } else {
            NotificationCenter.default.post(
                name: .gotooOpenProtocolTranscript,
                object: nil,
                userInfo: [
                    "host": info.host,
                    "protocol": ProtocolTranscriptProtocol.ssh.rawValue,
                ]
            )
        }
    }

    @objc private func cancelClicked() {
        finish(with: .cancel)
    }

    @objc private func confirmClicked() {
        guard hasVerifiedKeyLines else { return }
        if info.isUnknownHostKey {
            finish(with: .trustUnknownKeyAndConnect(fingerprints: loadedFingerprints))
        } else {
            finish(with: .replaceKeyAndReconnect(fingerprints: loadedFingerprints))
        }
    }

    public func triggerRetryForTesting() {
        retryClicked()
    }

    public func triggerCancelForTesting() {
        cancelClicked()
    }

    public func triggerConfirmForTesting() {
        confirmClicked()
    }

    private func finish(with selectedDecision: SSHHostKeyRecoveryDecision) {
        guard !didFinish else { return }
        didFinish = true
        fetchTask?.cancel()
        fetchTask = nil
        decision = selectedDecision
        guard let sheetWindow = window else { return }
        if let parent = sheetWindow.sheetParent {
            parent.endSheet(sheetWindow, returnCode: selectedDecision == .cancel ? .cancel : .OK)
        } else {
            sheetWindow.close()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        fetchTask?.cancel()
        fetchTask = nil
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(14)
        targetLabel.font = DesignTokens.fontMonoDigits(11.5)
        warningLabel.font = DesignTokens.fontSmall(11.5)
        offendingLabel.font = DesignTokens.fontMonospace(10.5)
        fingerprintHeaderLabel.font = DesignTokens.fontMedium(12)
        retryButton.font = DesignTokens.fontSmall(12)
        fingerprintTextView.font = DesignTokens.fontMonospace(11.5)
        viewTranscriptButton.font = DesignTokens.fontSmall(12)
        cancelButton.font = DesignTokens.fontSmall(12)
        confirmButton.font = DesignTokens.fontMedium(12)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground

        headerIconView.tintColor = info.isUnknownHostKey ? theme.warning : theme.danger
        titleLabel.textColor = theme.inkPrimary
        targetLabel.textColor = theme.inkSecondary

        let accentTint = info.isUnknownHostKey ? theme.warning : theme.danger
        warningCard.backgroundColor = accentTint.withAlphaComponent(theme.isDark ? 0.14 : 0.08)
        warningCard.borderColor = accentTint.withAlphaComponent(theme.isIncreasedContrast ? 0.85 : 0.42)
        warningLabel.textColor = theme.inkPrimary
        offendingLabel.textColor = theme.inkSecondary

        fingerprintHeaderLabel.textColor = theme.inkSecondary
        fingerprintCard.backgroundColor = theme.inputBackground
        fingerprintCard.borderColor = theme.hairline
        fingerprintTextView.textColor = theme.inkPrimary

        retryButton.applyTheme()
        viewTranscriptButton.applyTheme()
        cancelButton.applyTheme()
        confirmButton.applyTheme()
    }
}
