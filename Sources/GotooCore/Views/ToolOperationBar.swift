import AppKit
import GotooAI

/// Reusable inline progress and Cancel bar shared by long-running tool windows.
@MainActor
public final class ToolOperationBar: NSView, GotooThemeable, TextScaleResponsive {

    public static let determinateAnnouncementPercentStep: Int = 25
    public static let determinateAnnouncementMinInterval: TimeInterval = 2.0

    public var onCancel: (() -> Void)?
    public private(set) var isRunning: Bool = false
    public var cancelShortcutLabel: String? {
        didSet { refreshCancelTooltip() }
    }

    public var announcementService: AccessibilityAnnouncementService
    public var announcementChannel: AccessibilityAnnouncementChannel
    public var announcementElementProvider: (() -> Any?)?

    public let progressIndicator: NSProgressIndicator
    public let statusLabel: NSTextField
    public let cancelButton: GotooPillButton

    internal private(set) var valueChangedNotificationCountForTesting: Int = 0
    internal var onProgressValueChangedForTesting: ((String?) -> Void)?

    private let compact: Bool
    private var statusLeadingConstraint: NSLayoutConstraint?
    private var statusTrailingConstraint: NSLayoutConstraint?
    private var statusLabelHeightConstraint: NSLayoutConstraint?
    private var cancelButtonHeightConstraint: NSLayoutConstraint?

    private var lastAnnouncedStatus: String?
    private var lastAnnouncedPercentBucket: Int?
    private var lastAnnouncedPercent: Int?
    private var lastAnnouncementTime: Date?
    private var lastAccessibilityPercent: Int?
    private var lastAccessibilityValueDescription: String?

    public init(
        frame frameRect: NSRect = .zero,
        compact: Bool = false,
        announcementService: AccessibilityAnnouncementService = .shared,
        announcementChannel: AccessibilityAnnouncementChannel = .fileTools,
        announcementElementProvider: (() -> Any?)? = nil,
        cancelShortcutLabel: String? = nil
    ) {
        self.compact = compact
        self.cancelShortcutLabel = cancelShortcutLabel
        self.announcementService = announcementService
        self.announcementChannel = announcementChannel
        self.announcementElementProvider = announcementElementProvider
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
        applyTextScale()
        applyTheme()
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public static func preferredHeight(
        compact: Bool,
        for textScale: CGFloat = DesignTokens.activeTextScale
    ) -> CGFloat {
        let base: CGFloat = compact ? DesignTokens.minPointerTarget : max(DesignTokens.minPointerTarget, 28)
        return max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(base, for: textScale))
    }

    public func preferredHeight(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        Self.preferredHeight(compact: compact, for: textScale)
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight())
    }

    private var announcementTargetElement: Any {
        announcementElementProvider?() ?? window ?? self
    }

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
        refreshCancelTooltip()
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        for subview: NSView in [progressIndicator, statusLabel, cancelButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }

        let barWidth: CGFloat = compact ? 64 : 96
        let spacing: CGFloat = DesignTokens.scaledDimension(compact ? 6 : 8)
        let controlBase: CGFloat = compact ? DesignTokens.minPointerTarget : max(DesignTokens.minPointerTarget, 26)
        let buttonHeight: CGFloat = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(controlBase))

        let statusLeading = statusLabel.leadingAnchor.constraint(equalTo: progressIndicator.trailingAnchor, constant: spacing)
        let statusTrailing = statusLabel.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -spacing)
        let statusHeight = statusLabel.heightAnchor.constraint(equalToConstant: buttonHeight)
        let cancelHeight = cancelButton.heightAnchor.constraint(equalToConstant: buttonHeight)

        statusLeadingConstraint = statusLeading
        statusTrailingConstraint = statusTrailing
        statusLabelHeightConstraint = statusHeight
        cancelButtonHeightConstraint = cancelHeight

        NSLayoutConstraint.activate([
            progressIndicator.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: barWidth),

            statusLeading,
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusHeight,
            statusTrailing,

            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            cancelHeight,
        ])
    }

    public func startIndeterminate(status: String, announce: Bool = true) {
        isRunning = true
        isHidden = false
        progressIndicator.isIndeterminate = true
        progressIndicator.doubleValue = 0.0
        progressIndicator.startAnimation(nil)
        statusLabel.stringValue = status
        cancelButton.isEnabled = true

        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        updateProgressAccessibility(valueDescription: trimmed, percent: nil, forcePost: true)

        lastAnnouncedPercentBucket = nil
        lastAnnouncedPercent = nil
        lastAnnouncedStatus = trimmed.isEmpty ? nil : trimmed
        lastAnnouncementTime = announcementService.now()

        if announce, !trimmed.isEmpty {
            announcementService.announce(
                trimmed,
                priority: .low,
                channel: announcementChannel,
                element: announcementTargetElement
            )
        }
    }

    public func startDeterminate(status: String, fraction: Double = 0.0, announce: Bool = true) {
        let clamped = min(1.0, max(0.0, fraction))
        let percent = Int((clamped * 100.0).rounded())
        let bucket = percent / Self.determinateAnnouncementPercentStep

        isRunning = true
        isHidden = false
        progressIndicator.stopAnimation(nil)
        progressIndicator.isIndeterminate = false
        progressIndicator.doubleValue = clamped
        statusLabel.stringValue = status
        cancelButton.isEnabled = true

        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        let valueDescription = formattedDeterminateValueDescription(message: trimmed, percent: percent)
        updateProgressAccessibility(valueDescription: valueDescription, percent: percent, forcePost: true)

        lastAnnouncedPercentBucket = bucket
        lastAnnouncedPercent = percent
        lastAnnouncedStatus = trimmed.isEmpty ? nil : trimmed
        lastAnnouncementTime = announcementService.now()

        if announce {
            let spoken = formattedDeterminateAnnouncement(message: trimmed, percent: percent, includeZeroPercent: false)
            if !spoken.isEmpty {
                announcementService.announce(
                    spoken,
                    priority: .low,
                    channel: announcementChannel,
                    element: announcementTargetElement
                )
            }
        }
    }

    public func update(progress: ToolOperationProgress) {
        guard isRunning else { return }
        let trimmed = progress.message.trimmingCharacters(in: .whitespacesAndNewlines)

        if let fraction = progress.fraction {
            let clamped = min(1.0, max(0.0, fraction))
            let wasIndeterminate = progressIndicator.isIndeterminate
            if wasIndeterminate {
                progressIndicator.stopAnimation(nil)
                progressIndicator.isIndeterminate = false
            }
            progressIndicator.doubleValue = clamped
            statusLabel.stringValue = progress.message

            let percent = Int((clamped * 100.0).rounded())
            let valueDescription = formattedDeterminateValueDescription(message: trimmed, percent: percent)
            updateProgressAccessibility(valueDescription: valueDescription, percent: percent, forcePost: wasIndeterminate)

            let bucket = percent / Self.determinateAnnouncementPercentStep
            let now = announcementService.now()
            let changed = (percent != lastAnnouncedPercent) || (trimmed != (lastAnnouncedStatus ?? ""))
            let crossedMilestone = (bucket != lastAnnouncedPercentBucket) && (bucket > 0)
            let elapsedEnough =
                lastAnnouncementTime.map {
                    now.timeIntervalSince($0) >= Self.determinateAnnouncementMinInterval
                } ?? true

            if changed && (crossedMilestone || elapsedEnough) {
                let spoken = formattedDeterminateAnnouncement(message: trimmed, percent: percent)
                announcementService.announce(
                    spoken,
                    priority: .low,
                    channel: announcementChannel,
                    element: announcementTargetElement
                )
                lastAnnouncedPercentBucket = bucket
                lastAnnouncedPercent = percent
                lastAnnouncedStatus = trimmed.isEmpty ? nil : trimmed
                lastAnnouncementTime = now
            }
        } else {
            let wasDeterminate = !progressIndicator.isIndeterminate
            if wasDeterminate {
                progressIndicator.isIndeterminate = true
                progressIndicator.startAnimation(nil)
            }
            statusLabel.stringValue = progress.message
            updateProgressAccessibility(valueDescription: trimmed, percent: nil, forcePost: wasDeterminate)

            if !trimmed.isEmpty, trimmed != lastAnnouncedStatus {
                announcementService.announce(
                    trimmed,
                    priority: .low,
                    channel: announcementChannel,
                    element: announcementTargetElement
                )
                lastAnnouncedStatus = trimmed
                lastAnnouncedPercentBucket = nil
                lastAnnouncedPercent = nil
                lastAnnouncementTime = announcementService.now()
            }
        }
    }

    public func updateDeterminate(fraction: Double, status: String) {
        update(progress: ToolOperationProgress(fraction: fraction, message: status))
    }

    public func updateIndeterminate(status: String) {
        update(progress: .indeterminate(status))
    }

    public func stop(
        hide: Bool = true,
        finalStatus: String? = nil,
        priority: NSAccessibilityPriorityLevel = .medium
    ) {
        isRunning = false
        progressIndicator.stopAnimation(nil)
        progressIndicator.doubleValue = 0.0
        progressIndicator.setAccessibilityValueDescription(nil)
        cancelButton.isEnabled = false

        lastAnnouncedStatus = nil
        lastAnnouncedPercentBucket = nil
        lastAnnouncedPercent = nil
        lastAnnouncementTime = nil
        lastAccessibilityPercent = nil
        lastAccessibilityValueDescription = nil

        announcementService.cancelPending(for: announcementChannel)
        if let finalStatus {
            let trimmed = finalStatus.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                statusLabel.stringValue = trimmed
                announcementService.announce(
                    trimmed,
                    priority: priority,
                    channel: announcementChannel,
                    element: announcementTargetElement
                )
            }
        }

        if hide {
            isHidden = true
        }
    }

    public func applyTextScale() {
        let controlBase: CGFloat = compact ? DesignTokens.minPointerTarget : max(DesignTokens.minPointerTarget, 26)
        let controlHeight = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(controlBase))
        let spacing = DesignTokens.scaledDimension(compact ? 6 : 8)

        statusLabel.font = DesignTokens.fontMonoDigits(compact ? 10.5 : 11.0)
        cancelButton.font = compact ? DesignTokens.fontMicro(10.5) : DesignTokens.fontSmall(11.5)
        cancelButton.horizontalPadding = DesignTokens.scaledDimension(compact ? 7 : 10)
        cancelButton.verticalPadding = DesignTokens.scaledDimension(compact ? 2 : 3)

        statusLeadingConstraint?.constant = spacing
        statusTrailingConstraint?.constant = -spacing
        statusLabelHeightConstraint?.constant = controlHeight
        cancelButtonHeightConstraint?.constant = controlHeight

        statusLabel.invalidateIntrinsicContentSize()
        cancelButton.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        appearance = theme.appearance
        progressIndicator.appearance = theme.appearance
        statusLabel.textColor = theme.inkSecondary
        cancelButton.needsDisplay = true
        needsDisplay = true
    }

    private func formattedDeterminateValueDescription(message: String, percent: Int) -> String {
        if message.isEmpty {
            return "\(percent)%"
        }
        if message.contains("%") {
            return message
        }
        return "\(percent)% · \(message)"
    }

    private func formattedDeterminateAnnouncement(
        message: String,
        percent: Int,
        includeZeroPercent: Bool = true
    ) -> String {
        if message.isEmpty {
            return "\(percent)%"
        }
        if message.contains("%") || (!includeZeroPercent && percent == 0) {
            return message
        }
        return "\(message) (\(percent)%)"
    }

    private func updateProgressAccessibility(
        valueDescription: String?,
        percent: Int?,
        forcePost: Bool = false
    ) {
        let normalized = valueDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveDescription = (normalized?.isEmpty == false) ? normalized : nil
        let changed =
            forcePost
            || effectiveDescription != lastAccessibilityValueDescription
            || percent != lastAccessibilityPercent
        progressIndicator.setAccessibilityValueDescription(effectiveDescription)
        guard changed else { return }
        lastAccessibilityValueDescription = effectiveDescription
        lastAccessibilityPercent = percent
        NSAccessibility.post(element: progressIndicator, notification: .valueChanged)
        valueChangedNotificationCountForTesting += 1
        onProgressValueChangedForTesting?(effectiveDescription)
    }

    public func refreshCancelTooltip() {
        let base = GotooL10n.text("toolOperation.cancel.accessibilityLabel", defaultValue: "Cancel operation")
        let explicit = cancelShortcutLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortcut: String?
        if let explicit, !explicit.isEmpty {
            shortcut = explicit
        } else if cancelButton.keyEquivalent == "\u{1b}" {
            shortcut = "Esc"
        } else {
            shortcut = nil
        }
        cancelButton.toolTip = shortcut.map { "\(base) \($0)" } ?? base
    }

    @objc private func cancelClicked() {
        onCancel?()
    }
}
