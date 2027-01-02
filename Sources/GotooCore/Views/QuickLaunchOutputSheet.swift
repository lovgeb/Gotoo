import AppKit
import Foundation

/// Dismissible sheet presenting captured stdout/stderr and exit status for a Quick Launch shell command.
@MainActor
public final class QuickLaunchOutputSheetController: GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive
{

    public let outputTextView = NSTextView(frame: .zero)
    public let statusLabel: NSTextField
    public let copyButton: GotooPillButton
    public let closeButton: GotooPillButton
    public var announcementService: AccessibilityAnnouncementService = .shared

    internal var visibleScreenFrameOverrideForTesting: NSRect?

    private let itemName: String
    private let result: QuickLaunchShellResult
    private let combinedOutputText: String
    private let headingLabel: NSTextField
    private let commandLabel: NSTextField
    private let scrollView = NSScrollView(frame: .zero)
    private var didFinish = false

    public init(itemName: String, result: QuickLaunchShellResult) {
        self.itemName = itemName
        self.result = result
        self.combinedOutputText = Self.formatOutput(result)

        let statusText: String
        let statusAccessibleText: String
        if result.cancelled {
            statusText = GotooL10n.text("quickLaunch.output.statusCancelled", defaultValue: "Cancelled")
            statusAccessibleText = GotooL10n.text(
                "quickLaunch.output.a11y.statusCancelled",
                defaultValue: "Command status: Cancelled"
            )
        } else if result.timedOut {
            statusText = GotooL10n.text("quickLaunch.output.statusTimedOut", defaultValue: "Timed Out")
            statusAccessibleText = GotooL10n.text(
                "quickLaunch.output.a11y.statusTimedOut",
                defaultValue: "Command status: Timed Out"
            )
        } else if result.launchErrorMessage != nil {
            statusText = GotooL10n.text("quickLaunch.output.statusLaunchError", defaultValue: "Launch Failed")
            statusAccessibleText = GotooL10n.text(
                "quickLaunch.output.a11y.statusLaunchError",
                defaultValue: "Command status: Launch Failed"
            )
        } else if result.exitCode == 0 {
            statusText = GotooL10n.text("quickLaunch.output.statusSuccess", defaultValue: "Exit 0")
            statusAccessibleText = GotooL10n.text(
                "quickLaunch.output.a11y.statusSuccess",
                defaultValue: "Command exited successfully, code 0"
            )
        } else {
            statusText = String(
                format: GotooL10n.text("quickLaunch.output.statusExitCode", defaultValue: "Exit %d"),
                result.exitCode
            )
            statusAccessibleText = String(
                format: GotooL10n.text(
                    "quickLaunch.output.a11y.statusExitCode",
                    defaultValue: "Command failed with exit code %d"
                ),
                result.exitCode
            )
        }

        self.statusLabel = NSTextField.gotooOpticallyCenteredLabel(
            statusText,
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        self.statusLabel.setAccessibilityLabel(statusAccessibleText)

        self.headingLabel = NSTextField.gotooOpticallyCenteredLabel(
            itemName,
            font: DesignTokens.fontTitle(14)
        )
        self.commandLabel = NSTextField.gotooOpticallyCenteredLabel(
            result.command.isEmpty ? "" : "$ \(result.command)",
            font: DesignTokens.fontMonoDigits(11)
        )
        self.commandLabel.toolTip = result.command

        self.copyButton = GotooPillButton(
            title: GotooL10n.text("quickLaunch.output.copyButton", defaultValue: "Copy Output"),
            symbol: "doc.on.doc",
            style: .neutral
        )
        self.closeButton = GotooPillButton(
            title: GotooL10n.text("common.close", defaultValue: "Close"),
            style: .accent
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 460, height: 300)
        win.title = itemName
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public static func formatOutput(_ result: QuickLaunchShellResult) -> String {
        var sections: [String] = []
        if let err = result.launchErrorMessage, !err.isEmpty {
            sections.append(err)
        }
        let stdoutTrimmed = result.stdout.trimmingCharacters(in: .newlines)
        let stderrTrimmed = result.stderr.trimmingCharacters(in: .newlines)
        if !stdoutTrimmed.isEmpty {
            sections.append(stdoutTrimmed)
        }
        if !stderrTrimmed.isEmpty {
            if !stdoutTrimmed.isEmpty {
                let stderrHeader = GotooL10n.text("quickLaunch.output.stderrSectionHeader", defaultValue: "--- stderr ---")
                sections.append("\(stderrHeader)\n\(stderrTrimmed)")
            } else {
                sections.append(stderrTrimmed)
            }
        }
        if result.truncated {
            sections.append(
                GotooL10n.text("quickLaunch.output.truncatedNotice", defaultValue: "[Output truncated to buffer limit]")
            )
        }
        if sections.isEmpty {
            return GotooL10n.text("quickLaunch.output.emptyPlaceholder", defaultValue: "(No output)")
        }
        return sections.joined(separator: "\n\n")
    }

    private func resolvedStatusColor(for theme: ResolvedTheme) -> NSColor {
        if result.cancelled {
            return theme.inkSecondary
        }
        if result.timedOut || result.launchErrorMessage != nil || result.exitCode != 0 {
            return theme.danger
        }
        return theme.success
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        content.addSubview(headingLabel)
        content.addSubview(statusLabel)
        content.addSubview(commandLabel)

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = DesignTokens.radiusControl

        outputTextView.isVerticallyResizable = true
        outputTextView.isHorizontallyResizable = false
        outputTextView.autoresizingMask = [.width]
        outputTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        outputTextView.textContainer?.widthTracksTextView = true
        outputTextView.isEditable = false
        outputTextView.isSelectable = true
        outputTextView.drawsBackground = false
        outputTextView.font = DesignTokens.fontMonoDigits(11.5)
        outputTextView.textContainerInset = NSSize(width: 10, height: 10)
        outputTextView.setAccessibilityLabel(
            GotooL10n.text("quickLaunch.output.a11y.outputLabel", defaultValue: "Command Output")
        )
        outputTextView.string = combinedOutputText
        scrollView.documentView = outputTextView
        content.addSubview(scrollView)

        copyButton.target = self
        copyButton.action = #selector(copyAction)
        content.addSubview(copyButton)

        closeButton.target = self
        closeButton.action = #selector(closeAction)
        closeButton.keyEquivalent = "\r"
        content.addSubview(closeButton)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        headingLabel.textColor = theme.inkPrimary
        statusLabel.textColor = resolvedStatusColor(for: theme)
        commandLabel.textColor = theme.inkSecondary

        scrollView.backgroundColor = theme.surfaceRaised
        scrollView.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        scrollView.layer?.borderColor = theme.hairline.cgColor

        outputTextView.textColor = theme.inkPrimary
        if let storage = outputTextView.textStorage, storage.length > 0 {
            storage.addAttribute(
                .foregroundColor,
                value: theme.inkPrimary,
                range: NSRange(location: 0, length: storage.length)
            )
        }

        copyButton.applyTheme()
        closeButton.applyTheme()

        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        headingLabel.font = DesignTokens.fontTitle(14)
        statusLabel.font = DesignTokens.fontSmall(11.5)
        commandLabel.font = DesignTokens.fontMonoDigits(11)

        let monoFont = DesignTokens.fontMonoDigits(11.5)
        outputTextView.font = monoFont
        if let storage = outputTextView.textStorage, storage.length > 0 {
            storage.addAttribute(
                .font,
                value: monoFont,
                range: NSRange(location: 0, length: storage.length)
            )
        }

        let buttonFont = DesignTokens.fontBody(12.5)
        copyButton.font = buttonFont
        closeButton.font = buttonFont

        layoutControls(resizeWindow: true)
        rebuildKeyViewLoopPreservingFirstResponder()
    }

    public func windowDidResize(_ notification: Notification) {
        layoutControls(resizeWindow: false)
    }

    private func layoutControls(resizeWindow: Bool) {
        guard let win = window, let content = win.contentView else { return }

        let pad: CGFloat = 20
        let colGap = GotooScaledSheetLayout.rowSpacing(10)
        let smallGap = GotooScaledSheetLayout.rowSpacing(6)

        let titleFont = headingLabel.font ?? DesignTokens.fontTitle(14)
        let statusFont = statusLabel.font ?? DesignTokens.fontSmall(11.5)
        let commandFont = commandLabel.font ?? DesignTokens.fontMonoDigits(11)

        let headingH = GotooScaledSheetLayout.singleLineHeight(
            for: titleFont,
            minimum: GotooScaledSheetLayout.textHeight(22)
        )
        let statusH = GotooScaledSheetLayout.singleLineHeight(
            for: statusFont,
            minimum: GotooScaledSheetLayout.textHeight(22)
        )
        let headerRowH = max(headingH, statusH)
        let commandH = GotooScaledSheetLayout.singleLineHeight(
            for: commandFont,
            minimum: GotooScaledSheetLayout.textHeight(18)
        )
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let footerPadV: CGFloat = 14
        let footerH = footerPadV + btnH + footerPadV

        let statusW = max(
            GotooScaledSheetLayout.textHeight(72),
            ceil(statusLabel.intrinsicContentSize.width) + 8
        )
        let closeW = GotooScaledSheetLayout.buttonWidth(for: closeButton, minimum: 84, extraPadding: 12)
        let copyW = GotooScaledSheetLayout.buttonWidth(for: copyButton, minimum: 112, extraPadding: 16)

        if resizeWindow {
            let minFooterW = pad * 2 + copyW + colGap + closeW
            let desiredW = max(GotooScaledSheetLayout.textHeight(620), minFooterW)
            let desiredH = max(
                GotooScaledSheetLayout.textHeight(420),
                pad + headerRowH + smallGap + commandH + colGap + 140 + footerH
            )
            let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
            let bounded = GotooScaledSheetLayout.boundedSheetSize(
                desired: NSSize(width: desiredW, height: desiredH),
                minSize: NSSize(width: 460, height: 300),
                screenVisibleFrame: visibleFrame
            )
            GotooScaledSheetLayout.applyContentSize(bounded, to: win)
        }

        let width = content.bounds.width
        let height = content.bounds.height
        let contentW = max(200, width - pad * 2)
        let topY = height - pad

        let fittedStatusW = min(statusW, max(72, contentW - 120 - colGap))
        let headingW = max(120, contentW - fittedStatusW - colGap)

        statusLabel.frame = NSRect(
            x: width - pad - fittedStatusW,
            y: topY - headerRowH + floor((headerRowH - statusH) / 2),
            width: fittedStatusW,
            height: statusH
        )
        headingLabel.frame = NSRect(
            x: pad,
            y: topY - headerRowH + floor((headerRowH - headingH) / 2),
            width: headingW,
            height: headingH
        )

        let commandY = topY - headerRowH - smallGap - commandH
        commandLabel.frame = NSRect(x: pad, y: commandY, width: contentW, height: commandH)

        let scrollTop = commandY - colGap
        let scrollH = max(100, scrollTop - footerH)
        scrollView.frame = NSRect(x: pad, y: footerH, width: contentW, height: scrollH)

        let contentSize = scrollView.contentSize
        outputTextView.minSize = NSSize(width: 0, height: contentSize.height)
        outputTextView.textContainer?.containerSize = NSSize(
            width: max(1, contentSize.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        if abs(outputTextView.frame.width - contentSize.width) > 0.5 || outputTextView.frame.height < contentSize.height {
            outputTextView.frame = NSRect(
                origin: .zero,
                size: NSSize(width: contentSize.width, height: max(outputTextView.frame.height, contentSize.height))
            )
        }

        closeButton.frame = NSRect(
            x: width - pad - closeW,
            y: footerPadV,
            width: closeW,
            height: btnH
        )
        copyButton.frame = NSRect(
            x: closeButton.frame.minX - colGap - copyW,
            y: footerPadV,
            width: copyW,
            height: btnH
        )
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        closeButton
    }

    public override func cancelOperation(_ sender: Any?) {
        closeAction()
    }

    @objc public func copyAction() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(combinedOutputText, forType: .string)
        copyButton.title = GotooL10n.text("quickLaunch.output.copiedButton", defaultValue: "Copied")
        layoutControls(resizeWindow: false)
        announcementService.announce(
            GotooL10n.text(
                "quickLaunch.output.a11y.copiedAnnouncement",
                defaultValue: "Command output copied to clipboard."
            ),
            priority: .medium,
            channel: .quickLaunch,
            element: window
        )
    }

    @objc public func closeAction() {
        guard !didFinish else { return }
        didFinish = true
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }
}
