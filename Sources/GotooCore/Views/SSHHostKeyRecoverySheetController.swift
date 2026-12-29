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
        await apply(
            decision: decision,
            for: info,
            controlMasterPool: controlMasterPool,
            allowedBaseDirectory: nil
        )
    }

    internal static func apply(
        decision: SSHHostKeyRecoveryDecision,
        for info: SSHHostKeyMismatchInfo,
        controlMasterPool: SSHControlMasterPool = .shared,
        allowedBaseDirectory: URL?
    ) async -> SSHHostKeyRecoveryOutcome {
        let targetPath = info.targetKnownHostsPath(allowedBaseDirectory: allowedBaseDirectory)
        switch decision {
        case .cancel:
            return .cancelled
        case .replaceKeyAndReconnect(let fingerprints):
            let result = await SSHHostKeyService.replaceKnownHostKey(
                host: info.host,
                port: info.port,
                fingerprints: fingerprints,
                knownHostsPath: targetPath,
                controlMasterPool: controlMasterPool,
                allowedBaseDirectory: allowedBaseDirectory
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
                controlMasterPool: controlMasterPool,
                allowedBaseDirectory: allowedBaseDirectory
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

@MainActor
private final class FingerprintKeyViewTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocusChange?(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusChange?(false)
        }
        return resigned
    }

    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(self)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(self)
    }

    override func keyDown(with event: NSEvent) {
        let disallowedModifiers = event.modifierFlags.intersection([.control, .option, .command])
        if disallowedModifiers.isEmpty {
            let isBacktab = event.charactersIgnoringModifiers == "\u{19}"
            let isTabKey = event.keyCode == 48 || event.charactersIgnoringModifiers == "\t"
            if isBacktab || (isTabKey && event.modifierFlags.contains(.shift)) {
                window?.selectPreviousKeyView(self)
                return
            }
            if isTabKey {
                window?.selectNextKeyView(self)
                return
            }
        }
        super.keyDown(with: event)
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
    private let announcementService: AccessibilityAnnouncementService
    private var fetchTask: Task<Void, Never>?
    private var fetchGeneration: UInt64 = 0
    private var didFinish = false
    private var isFingerprintFocused = false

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
    private let fingerprintTextView = FingerprintKeyViewTextView(frame: .zero)
    private let fingerprintScrollView = NSScrollView(frame: .zero)

    private let footerDivider = NSBox(frame: .zero)
    public let viewTranscriptButton: GotooPillButton
    public let cancelButton: GotooPillButton
    public let confirmButton: GotooPillButton

    internal var fingerprintTextViewForTesting: NSTextView { fingerprintTextView }
    internal var fingerprintHeaderLabelForTesting: NSTextField { fingerprintHeaderLabel }
    internal var fingerprintSpinnerForTesting: NSProgressIndicator { fingerprintSpinner }
    internal var fingerprintCardForTesting: BackgroundView { fingerprintCard }
    internal var fingerprintScrollViewForTesting: NSScrollView { fingerprintScrollView }
    internal var warningCardForTesting: BackgroundView { warningCard }
    internal var warningLabelForTesting: NSTextField { warningLabel }
    internal var offendingLabelForTesting: NSTextField { offendingLabel }

    private var hasVerifiedKeyLines: Bool {
        loadedFingerprints.contains { fp in
            let trimmed = fp.rawKeyLine.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }
    }

    public init(
        info: SSHHostKeyMismatchInfo,
        fingerprintLoader: (@Sendable (String, Int) async -> Result<[SSHHostKeyFingerprint], FileOpError>)? = nil,
        onViewTranscript: (() -> Void)? = nil,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.info = info
        self.fingerprintLoader =
            fingerprintLoader
            ?? { host, port in
                await SSHHostKeyService.fetchServerFingerprints(host: host, port: port)
            }
        self.onViewTranscript = onViewTranscript
        self.announcementService = announcementService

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
        roots.append(contentsOf: [fingerprintTextView, viewTranscriptButton, cancelButton, confirmButton])
        return roots
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        cancelButton
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        content.addSubview(headerIconView)

        titleLabel.stringValue =
            info.isUnknownHostKey
            ? GotooL10n.text("sshHostKey.sheet.unknownTitle", defaultValue: "Verify SSH Host Key")
            : GotooL10n.text("sshHostKey.sheet.changedTitle", defaultValue: "SSH Host Key Has Changed")
        content.addSubview(titleLabel)

        targetLabel.stringValue = String(
            format: GotooL10n.text("sshHostKey.sheet.targetFormat", defaultValue: "Host: %@ (Port %lld)"),
            info.host,
            Int64(info.port)
        )
        content.addSubview(targetLabel)

        warningCard.cornerRadius = DesignTokens.radiusCard
        warningCard.borderWidth = DesignTokens.strokeRegular
        content.addSubview(warningCard)

        warningLabel.lineBreakMode = .byWordWrapping
        warningLabel.maximumNumberOfLines = 0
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
        offendingLabel.lineBreakMode = .byCharWrapping
        offendingLabel.maximumNumberOfLines = 0
        warningCard.addSubview(offendingLabel)

        fingerprintHeaderLabel.stringValue = GotooL10n.text(
            "sshHostKey.sheet.fingerprintHeader",
            defaultValue: "Current Server SHA-256 Fingerprint"
        )
        content.addSubview(fingerprintHeaderLabel)

        retryButton.target = self
        retryButton.action = #selector(retryClicked)
        retryButton.isHidden = true
        content.addSubview(retryButton)

        fingerprintCard.cornerRadius = DesignTokens.radiusControl
        fingerprintCard.borderWidth = DesignTokens.strokeHairline
        content.addSubview(fingerprintCard)

        fingerprintSpinner.style = .spinning
        fingerprintSpinner.controlSize = .small
        fingerprintSpinner.isDisplayedWhenStopped = false
        fingerprintSpinner.setAccessibilityLabel(
            GotooL10n.text(
                "sshHostKey.sheet.loadingFingerprintAccessibilityLabel",
                defaultValue: "Fetching server SSH host key fingerprint"
            )
        )
        fingerprintCard.addSubview(fingerprintSpinner)

        fingerprintTextView.isEditable = false
        fingerprintTextView.isSelectable = true
        fingerprintTextView.drawsBackground = false
        fingerprintTextView.textContainerInset = NSSize(width: 8, height: 8)
        fingerprintTextView.isHorizontallyResizable = false
        fingerprintTextView.isVerticallyResizable = true
        fingerprintTextView.autoresizingMask = [.width]
        fingerprintTextView.textContainer?.widthTracksTextView = true
        fingerprintTextView.onFocusChange = { [weak self] focused in
            self?.isFingerprintFocused = focused
            self?.applyTheme()
        }
        GotooAccessibilityHelpers.associateLabel(fingerprintHeaderLabel, with: fingerprintTextView)

        fingerprintScrollView.drawsBackground = false
        fingerprintScrollView.hasVerticalScroller = true
        fingerprintScrollView.autohidesScrollers = true
        fingerprintScrollView.documentView = fingerprintTextView
        fingerprintCard.addSubview(fingerprintScrollView)

        footerDivider.boxType = .separator
        content.addSubview(footerDivider)

        viewTranscriptButton.target = self
        viewTranscriptButton.action = #selector(viewTranscriptClicked)
        content.addSubview(viewTranscriptButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"
        content.addSubview(cancelButton)

        confirmButton.target = self
        confirmButton.action = #selector(confirmClicked)
        confirmButton.isEnabled = false
        content.addSubview(confirmButton)

        layoutSheet(resizeWindow: true)
    }

    private func fontLineHeight(_ font: NSFont?) -> CGFloat {
        let resolved = font ?? DesignTokens.fontSmall(12)
        return ceil(resolved.ascender - resolved.descender + resolved.leading)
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
        let lineH = fontLineHeight(font)
        return max(minimumHeight, max(ceil(rect.height), lineH) + 4)
    }

    private func layoutSheet(resizeWindow: Bool = true) {
        guard let win = window, let content = win.contentView else { return }
        let scale = DesignTokens.activeTextScale
        let pad: CGFloat = 20
        let footerY: CGFloat = 12
        let footerGap: CGFloat = 8
        let footerMinSpacing: CGFloat = 12

        // Measure footer buttons
        let btnHeight = max(
            DesignTokens.scaledDimension(28),
            max(
                ceil(viewTranscriptButton.intrinsicContentSize.height),
                max(
                    ceil(cancelButton.intrinsicContentSize.height),
                    ceil(confirmButton.intrinsicContentSize.height)
                )
            )
        )
        let transcriptW = max(DesignTokens.scaledDimension(136), ceil(viewTranscriptButton.intrinsicContentSize.width) + 16)
        let cancelW = max(DesignTokens.scaledDimension(84), ceil(cancelButton.intrinsicContentSize.width) + 16)
        let confirmW = max(DesignTokens.scaledDimension(192), ceil(confirmButton.intrinsicContentSize.width) + 18)
        let footerRequiredWidth = transcriptW + footerMinSpacing + cancelW + footerGap + confirmW

        let baseWidth: CGFloat = scale <= 1.0 ? 540 : max(540, DesignTokens.scaledDimension(540))
        var targetWidth = max(baseWidth, footerRequiredWidth + pad * 2)
        let visibleFrame = (win.screen ?? NSScreen.main)?.visibleFrame
        if let visibleFrame {
            let maxAllowedWidth = max(540, visibleFrame.width - 40)
            targetWidth = min(targetWidth, maxAllowedWidth)
        }
        let width: CGFloat = resizeWindow ? targetWidth : max(content.bounds.width, 400)
        let contentWidth = max(320, width - pad * 2)

        // Header geometry
        let iconSize = min(56, DesignTokens.scaledDimension(34))
        let headerIconGap: CGFloat = 10
        let titleH = max(DesignTokens.scaledDimension(22), fontLineHeight(titleLabel.font) + 4)
        let targetH = max(DesignTokens.scaledDimension(18), fontLineHeight(targetLabel.font) + 4)
        let headerTextGap: CGFloat = 2
        let headerHeight = max(iconSize, titleH + headerTextGap + targetH)

        // Warning card geometry
        let warningPadX: CGFloat = 12
        let warningPadTop: CGFloat = 10
        let warningPadBottom: CGFloat = 8
        let warningInnerGap: CGFloat = 6
        let warningInnerW = max(120, contentWidth - warningPadX * 2)
        let warningLabelH = measuredWrappedHeight(
            for: warningLabel,
            width: warningInnerW,
            minimumHeight: DesignTokens.scaledDimension(36)
        )
        let offendingMinH = max(DesignTokens.scaledDimension(16), fontLineHeight(offendingLabel.font) + 4)
        let offendingLabelH = measuredWrappedHeight(
            for: offendingLabel,
            width: warningInnerW,
            minimumHeight: offendingMinH
        )
        let warningCardHeight = max(
            DesignTokens.scaledDimension(84),
            warningPadTop + warningLabelH + warningInnerGap + offendingLabelH + warningPadBottom
        )

        // Fingerprint header row geometry
        let retryW = max(DesignTokens.scaledDimension(88), ceil(retryButton.intrinsicContentSize.width) + 16)
        let retryH = max(DesignTokens.scaledDimension(24), ceil(retryButton.intrinsicContentSize.height))
        let fpHeaderH = max(DesignTokens.scaledDimension(20), fontLineHeight(fingerprintHeaderLabel.font) + 4)
        let fpHeaderRowH = max(fpHeaderH, retryH)

        // Vertical spacing & total height
        let topPad: CGFloat = 20
        let headerBottomGap: CGFloat = 12
        let warningBottomGap: CGFloat = 10
        let fpHeaderBottomGap: CGFloat = 6
        let fpCardBottomGap: CGFloat = 13
        let footerTopGap: CGFloat = 12
        let dividerH: CGFloat = 1

        let fixedChromeHeight =
            topPad + headerHeight + headerBottomGap
            + warningCardHeight + warningBottomGap
            + fpHeaderRowH + fpHeaderBottomGap
            + fpCardBottomGap + dividerH + footerTopGap + btnHeight + footerY

        let desiredFingerprintCardH = DesignTokens.scaledDimension(132)
        let baseMinHeight: CGFloat = scale <= 1.0 ? 396 : DesignTokens.scaledDimension(396)
        var targetHeight = max(baseMinHeight, fixedChromeHeight + desiredFingerprintCardH)

        if let visibleFrame {
            let maxFrameHeight = max(280, visibleFrame.height - 40)
            let maxContentHeight = win.contentRect(forFrameRect: NSRect(x: 0, y: 0, width: width, height: maxFrameHeight)).height
            targetHeight = min(targetHeight, maxContentHeight)
        }

        if resizeWindow {
            let currentSize = content.bounds.size
            if abs(currentSize.width - width) > 0.5 || abs(currentSize.height - targetHeight) > 0.5 {
                win.setContentSize(NSSize(width: width, height: targetHeight))
            }
        }

        let finalWidth = content.bounds.width
        let finalHeight = content.bounds.height
        let finalContentWidth = max(320, finalWidth - pad * 2)

        // Position Header (top-down in AppKit coordinates)
        var cursorY = finalHeight - topPad
        let headerBottomY = cursorY - headerHeight
        headerIconView.frame = NSRect(
            x: pad,
            y: headerBottomY + floor((headerHeight - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )
        let headerTextX = pad + iconSize + headerIconGap
        let headerTextW = max(120, finalContentWidth - iconSize - headerIconGap)
        let titleY = cursorY - titleH
        titleLabel.frame = NSRect(x: headerTextX, y: titleY, width: headerTextW, height: titleH)
        targetLabel.frame = NSRect(
            x: headerTextX,
            y: max(headerBottomY, titleY - headerTextGap - targetH),
            width: headerTextW,
            height: targetH
        )
        cursorY = headerBottomY - headerBottomGap

        // Position Warning Card
        let warningCardY = cursorY - warningCardHeight
        warningCard.frame = NSRect(x: pad, y: warningCardY, width: finalContentWidth, height: warningCardHeight)
        let finalWarningInnerW = max(120, finalContentWidth - warningPadX * 2)
        warningLabel.frame = NSRect(
            x: warningPadX,
            y: warningCardHeight - warningPadTop - warningLabelH,
            width: finalWarningInnerW,
            height: warningLabelH
        )
        offendingLabel.frame = NSRect(
            x: warningPadX,
            y: warningPadBottom,
            width: finalWarningInnerW,
            height: offendingLabelH
        )
        cursorY = warningCardY - warningBottomGap

        // Position Fingerprint Header & Retry Button
        let fpHeaderRowBottomY = cursorY - fpHeaderRowH
        let fpHeaderW = max(120, finalContentWidth - retryW - 8)
        fingerprintHeaderLabel.frame = NSRect(
            x: pad,
            y: fpHeaderRowBottomY + floor((fpHeaderRowH - fpHeaderH) / 2),
            width: fpHeaderW,
            height: fpHeaderH
        )
        retryButton.frame = NSRect(
            x: finalWidth - pad - retryW,
            y: fpHeaderRowBottomY + floor((fpHeaderRowH - retryH) / 2),
            width: retryW,
            height: retryH
        )
        cursorY = fpHeaderRowBottomY - fpHeaderBottomGap

        // Position Footer & Divider
        let dividerY = footerY + btnHeight + footerTopGap
        footerDivider.frame = NSRect(x: 0, y: dividerY, width: finalWidth, height: dividerH)

        let confirmX = finalWidth - pad - confirmW
        let cancelX = confirmX - footerGap - cancelW
        let maxTranscriptW = max(80, cancelX - footerMinSpacing - pad)
        let resolvedTranscriptW = min(transcriptW, maxTranscriptW)
        viewTranscriptButton.frame = NSRect(x: pad, y: footerY, width: resolvedTranscriptW, height: btnHeight)
        cancelButton.frame = NSRect(x: cancelX, y: footerY, width: cancelW, height: btnHeight)
        confirmButton.frame = NSRect(x: confirmX, y: footerY, width: confirmW, height: btnHeight)

        // Position Fingerprint Card in remaining vertical space (scrollable on small screens, never overlapping header)
        let fpCardY = dividerY + dividerH + fpCardBottomGap
        let availableFingerprintCardH = max(0, cursorY - fpCardY)
        fingerprintCard.frame = NSRect(
            x: pad,
            y: fpCardY,
            width: finalContentWidth,
            height: availableFingerprintCardH
        )
        let spinnerSize: CGFloat = 16
        fingerprintSpinner.frame = NSRect(
            x: 14,
            y: max(0, availableFingerprintCardH - 14 - spinnerSize),
            width: spinnerSize,
            height: spinnerSize
        )
        fingerprintScrollView.frame = NSRect(
            x: 4,
            y: 4,
            width: max(40, finalContentWidth - 8),
            height: max(0, availableFingerprintCardH - 8)
        )
        let scrollContentWidth = max(40, fingerprintScrollView.contentSize.width)
        fingerprintTextView.frame.size.width = scrollContentWidth
        fingerprintTextView.textContainer?.containerSize = NSSize(
            width: scrollContentWidth,
            height: .greatestFiniteMagnitude
        )
    }

    private func setConfirmButtonEnabled(_ enabled: Bool) {
        confirmButton.isEnabled = enabled
        if !enabled, window?.firstResponder === confirmButton {
            window?.makeFirstResponder(cancelButton)
        }
        rebuildKeyViewLoop()
    }

    private func setRetryButtonHidden(_ hidden: Bool) {
        if hidden, window?.firstResponder === retryButton {
            window?.makeFirstResponder(cancelButton)
        }
        guard retryButton.isHidden != hidden else { return }
        retryButton.isHidden = hidden
        rebuildKeyViewLoop()
    }

    private func beginFingerprintFetch() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchGeneration &+= 1
        let generation = fetchGeneration
        announcementService.cancelPending(for: .sshHostKey)

        loadedFingerprints = []
        setConfirmButtonEnabled(false)
        setRetryButtonHidden(true)

        fingerprintSpinner.isHidden = false
        fingerprintSpinner.startAnimation(nil)
        fingerprintTextView.string = GotooL10n.text(
            "sshHostKey.sheet.loadingFingerprint",
            defaultValue: "    Fetching current server SHA-256 fingerprint via ssh-keyscan…"
        )
        announcementService.announce(
            GotooL10n.text(
                "sshHostKey.sheet.announceLoading",
                defaultValue: "Fetching current server SHA-256 fingerprint."
            ),
            priority: .low,
            channel: .sshHostKey,
            element: window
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
                    self.setConfirmButtonEnabled(true)
                    self.setRetryButtonHidden(true)
                    let firstVerified = fingerprints.first { fp in
                        let trimmed = fp.rawKeyLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        return !trimmed.isEmpty && !trimmed.hasPrefix("#")
                    }
                    let summary: String
                    if let first = firstVerified {
                        summary = String(
                            format: GotooL10n.text(
                                "sshHostKey.sheet.announceLoadedFormat",
                                defaultValue: "Server fingerprint loaded: %@ %@."
                            ),
                            first.keyType,
                            first.sha256Fingerprint
                        )
                    } else {
                        summary = GotooL10n.text(
                            "sshHostKey.sheet.announceLoadedGeneric",
                            defaultValue: "Server fingerprint loaded."
                        )
                    }
                    self.announcementService.announce(
                        summary,
                        priority: .medium,
                        channel: .sshHostKey,
                        element: self.window
                    )
                } else {
                    let errorMessage =
                        fingerprints.isEmpty
                        ? GotooL10n.text(
                            "sshHostKey.error.noKeysReturned",
                            defaultValue: "Could not retrieve the server's SSH host key fingerprint."
                        )
                        : GotooL10n.text(
                            "sshHostKey.error.noKeyLinesToTrust",
                            defaultValue: "No verified host key data is available to save."
                        )
                    self.fingerprintTextView.string = errorMessage
                    self.setConfirmButtonEnabled(false)
                    self.setRetryButtonHidden(false)
                    self.announcementService.announce(
                        errorMessage,
                        priority: .high,
                        channel: .sshHostKey,
                        element: self.window
                    )
                }
            case .failure(let err):
                self.loadedFingerprints = []
                let failureMessage = String(
                    format: GotooL10n.text(
                        "sshHostKey.sheet.fetchFailedFormat",
                        defaultValue: "Unable to fetch server fingerprint:\n%@"
                    ),
                    err.message
                )
                self.fingerprintTextView.string = failureMessage
                self.setConfirmButtonEnabled(false)
                self.setRetryButtonHidden(false)
                self.announcementService.announce(
                    failureMessage,
                    priority: .high,
                    channel: .sshHostKey,
                    element: self.window
                )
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
        announcementService.cancelPending(for: .sshHostKey)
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
        announcementService.cancelPending(for: .sshHostKey)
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
        layoutSheet(resizeWindow: true)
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

        let fingerprintFocused = isFingerprintFocused || window?.firstResponder === fingerprintTextView
        fingerprintHeaderLabel.textColor = theme.inkSecondary
        fingerprintCard.backgroundColor = theme.inputBackground
        if fingerprintFocused {
            fingerprintCard.borderWidth = 1.5
            fingerprintCard.borderColor = theme.accent
        } else {
            fingerprintCard.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            fingerprintCard.borderColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        }
        fingerprintTextView.textColor = theme.inkPrimary

        retryButton.applyTheme()
        viewTranscriptButton.applyTheme()
        cancelButton.applyTheme()
        confirmButton.applyTheme()
    }
}
