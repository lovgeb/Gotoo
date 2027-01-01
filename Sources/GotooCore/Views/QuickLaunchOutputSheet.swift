import AppKit
import Foundation

/// Dismissible sheet presenting captured stdout/stderr and exit status for a Quick Launch shell command.
@MainActor
public final class QuickLaunchOutputSheetController: GotooAccessibleWindowController {

    public let outputTextView = NSTextView(frame: .zero)
    public let copyButton: GotooPillButton
    public let closeButton: GotooPillButton

    private let itemName: String
    private let result: QuickLaunchShellResult
    private let combinedOutputText: String
    private var didFinish = false

    public init(itemName: String, result: QuickLaunchShellResult) {
        self.itemName = itemName
        self.result = result
        self.combinedOutputText = Self.formatOutput(result)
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
        buildUI()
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

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let pad: CGFloat = 20
        let contentW = content.bounds.width - pad * 2
        let topY = content.bounds.height - 20

        let statusText: String
        let statusColor: NSColor
        if result.timedOut {
            statusText = GotooL10n.text("quickLaunch.output.statusTimedOut", defaultValue: "Timed Out")
            statusColor = theme.danger
        } else if result.launchErrorMessage != nil {
            statusText = GotooL10n.text("quickLaunch.output.statusLaunchError", defaultValue: "Launch Failed")
            statusColor = theme.danger
        } else if result.exitCode == 0 {
            statusText = GotooL10n.text("quickLaunch.output.statusSuccess", defaultValue: "Exit 0")
            statusColor = theme.success
        } else {
            statusText = String(
                format: GotooL10n.text("quickLaunch.output.statusExitCode", defaultValue: "Exit %d"),
                result.exitCode
            )
            statusColor = theme.danger
        }

        let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
            statusText,
            font: DesignTokens.fontSmall(11.5),
            textColor: statusColor,
            alignment: .right
        )
        let statusW = max(72, ceil(statusLabel.intrinsicContentSize.width) + 8)
        statusLabel.frame = NSRect(x: content.bounds.width - pad - statusW, y: topY - 22, width: statusW, height: 22)
        statusLabel.autoresizingMask = [.minXMargin, .minYMargin]
        content.addSubview(statusLabel)

        let heading = NSTextField.gotooOpticallyCenteredLabel(
            itemName,
            font: DesignTokens.fontTitle(14),
            textColor: theme.inkPrimary
        )
        heading.frame = NSRect(x: pad, y: topY - 22, width: max(120, contentW - statusW - 10), height: 22)
        heading.autoresizingMask = [.width, .minYMargin]
        content.addSubview(heading)

        let commandLabel = NSTextField.gotooOpticallyCenteredLabel(
            result.command.isEmpty ? "" : "$ \(result.command)",
            font: DesignTokens.fontMonoDigits(11),
            textColor: theme.inkSecondary
        )
        commandLabel.toolTip = result.command
        commandLabel.frame = NSRect(x: pad, y: topY - 42, width: contentW, height: 18)
        commandLabel.autoresizingMask = [.width, .minYMargin]
        content.addSubview(commandLabel)

        let footerH: CGFloat = 60
        let scrollTop = topY - 52
        let scrollFrame = NSRect(x: pad, y: footerH, width: contentW, height: max(120, scrollTop - footerH))
        let scrollView = NSScrollView(frame: scrollFrame)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.surfaceRaised
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = DesignTokens.radiusControl
        scrollView.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        scrollView.layer?.borderColor = theme.hairline.cgColor

        outputTextView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        outputTextView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        outputTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        outputTextView.isVerticallyResizable = true
        outputTextView.isHorizontallyResizable = false
        outputTextView.autoresizingMask = [.width]
        outputTextView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        outputTextView.textContainer?.widthTracksTextView = true
        outputTextView.isEditable = false
        outputTextView.isSelectable = true
        outputTextView.drawsBackground = false
        outputTextView.font = DesignTokens.fontMonoDigits(11.5)
        outputTextView.textColor = theme.inkPrimary
        outputTextView.textContainerInset = NSSize(width: 10, height: 10)
        outputTextView.string = combinedOutputText
        scrollView.documentView = outputTextView
        content.addSubview(scrollView)

        closeButton.target = self
        closeButton.action = #selector(closeAction)
        closeButton.keyEquivalent = "\r"
        let closeW = max(84, ceil(closeButton.intrinsicContentSize.width) + 12)
        closeButton.frame = NSRect(x: content.bounds.width - pad - closeW, y: 18, width: closeW, height: 28)
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(closeButton)

        copyButton.target = self
        copyButton.action = #selector(copyAction)
        let copyW = max(112, ceil(copyButton.intrinsicContentSize.width) + 16)
        copyButton.frame = NSRect(x: closeButton.frame.minX - 10 - copyW, y: 18, width: copyW, height: 28)
        copyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(copyButton)

        rebuildKeyViewLoop()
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
    }

    @objc public func closeAction() {
        guard !didFinish else { return }
        didFinish = true
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }
}
