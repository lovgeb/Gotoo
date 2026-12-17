import AppKit
import GotooAI

/// Reusable inline progress and Cancel bar shared by long-running tool windows.
@MainActor
public final class ToolOperationBar: NSView, GotooThemeable {

    public var onCancel: (() -> Void)?
    public private(set) var isRunning: Bool = false

    public let progressIndicator: NSProgressIndicator
    public let statusLabel: NSTextField
    public let cancelButton: GotooPillButton

    private let compact: Bool

    public init(frame frameRect: NSRect = .zero, compact: Bool = false) {
        self.compact = compact
        self.progressIndicator = NSProgressIndicator(frame: .zero)
        self.statusLabel = NSTextField.gotooOpticallyCenteredLabel(
            "",
            font: DesignTokens.fontMonoDigits(compact ? 10.5 : 11.0),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        let cancelTitle = GotooL10n.text("toolOperation.cancel", defaultValue: "Cancel")
        self.cancelButton = GotooPillButton(title: cancelTitle, style: .neutral)
        super.init(frame: frameRect)
        buildUI()
        applyTheme()
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        progressIndicator.style = .bar
        progressIndicator.controlSize = .small
        progressIndicator.minValue = 0.0
        progressIndicator.maxValue = 1.0
        progressIndicator.doubleValue = 0.0
        progressIndicator.isIndeterminate = true
        progressIndicator.isDisplayedWhenStopped = true
        progressIndicator.setAccessibilityLabel(
            GotooL10n.text("toolOperation.progress.accessibilityLabel", defaultValue: "Operation progress")
        )

        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        cancelButton.controlSize = .small
        cancelButton.font = compact ? DesignTokens.fontMicro(10.5) : DesignTokens.fontSmall(11.5)
        cancelButton.cornerRadius = DesignTokens.radiusControl
        cancelButton.horizontalPadding = compact ? 7 : 10
        cancelButton.verticalPadding = compact ? 2 : 3
        cancelButton.setAccessibilityLabel(
            GotooL10n.text("toolOperation.cancel.accessibilityLabel", defaultValue: "Cancel operation")
        )
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        for subview: NSView in [progressIndicator, statusLabel, cancelButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }

        let barWidth: CGFloat = compact ? 64 : 96
        let spacing: CGFloat = compact ? 6 : 8
        let buttonHeight: CGFloat = compact ? DesignTokens.minPointerTarget : max(DesignTokens.minPointerTarget, 26)

        NSLayoutConstraint.activate([
            progressIndicator.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: barWidth),

            statusLabel.leadingAnchor.constraint(equalTo: progressIndicator.trailingAnchor, constant: spacing),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.heightAnchor.constraint(equalToConstant: buttonHeight),
            statusLabel.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -spacing),

            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            cancelButton.heightAnchor.constraint(equalToConstant: buttonHeight),
        ])
    }

    public func startIndeterminate(status: String) {
        isRunning = true
        isHidden = false
        progressIndicator.isIndeterminate = true
        progressIndicator.doubleValue = 0.0
        progressIndicator.startAnimation(nil)
        statusLabel.stringValue = status
        cancelButton.isEnabled = true
    }

    public func startDeterminate(status: String, fraction: Double = 0.0) {
        isRunning = true
        isHidden = false
        progressIndicator.stopAnimation(nil)
        progressIndicator.isIndeterminate = false
        progressIndicator.doubleValue = min(1.0, max(0.0, fraction))
        statusLabel.stringValue = status
        cancelButton.isEnabled = true
    }

    public func update(progress: ToolOperationProgress) {
        guard isRunning else { return }
        if let fraction = progress.fraction {
            if progressIndicator.isIndeterminate {
                progressIndicator.stopAnimation(nil)
                progressIndicator.isIndeterminate = false
            }
            progressIndicator.doubleValue = min(1.0, max(0.0, fraction))
        } else if !progressIndicator.isIndeterminate {
            progressIndicator.isIndeterminate = true
            progressIndicator.startAnimation(nil)
        }
        statusLabel.stringValue = progress.message
    }

    public func updateDeterminate(fraction: Double, status: String) {
        update(progress: ToolOperationProgress(fraction: fraction, message: status))
    }

    public func updateIndeterminate(status: String) {
        update(progress: .indeterminate(status))
    }

    public func stop(hide: Bool = true) {
        isRunning = false
        progressIndicator.stopAnimation(nil)
        progressIndicator.doubleValue = 0.0
        cancelButton.isEnabled = false
        if hide {
            isHidden = true
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        appearance = theme.appearance
        progressIndicator.appearance = theme.appearance
        statusLabel.textColor = theme.inkSecondary
        cancelButton.needsDisplay = true
        needsDisplay = true
    }

    @objc private func cancelClicked() {
        onCancel?()
    }
}
