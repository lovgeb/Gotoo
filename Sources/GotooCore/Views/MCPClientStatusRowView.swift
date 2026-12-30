import AppKit
import Foundation

/// Shared accessible row component for displaying an MCP client's connection status
/// and action controls across `WelcomeWindowController` (compact onboarding mode)
/// and `PreferencesWindowController` (detailed Settings mode).
///
/// Accessibility & layout guarantees:
/// - WCAG 2.2 SC 2.4.3 (Focus Order): Action buttons are inserted into `subviews`
///   in visual left-to-right order while single-line frames are computed right-to-left.
/// - WCAG 2.2 SC 1.4.4 (Resize Text): Dynamically measures `preferredHeight(forWidth:)`
///   and reflows into a multi-line layout when single-line controls would crowd or
///   overlap text at 200% text scale.
/// - WCAG 2.2 SC 1.3.1 & 4.1.2: Status badges and action buttons expose client-scoped
///   `accessibilityLabel` values combining client display name and status/action text.
@MainActor
public final class MCPClientStatusRowView: NSView, TextScaleResponsive {

    public enum Mode: Sendable, Equatable {
        case compactOnboarding
        case detailedSettings
    }

    private struct ActionSpec: Equatable {
        let action: SystemIntegrationService.MCPConfigMutationAction
        let title: String
        let symbol: String
        let style: GotooPillButton.Style
    }

    private struct RowLayout {
        let totalHeight: CGFloat
        let titleFrame: NSRect
        let subtitleFrame: NSRect?
        let badgeFrame: NSRect
        let buttonFrames: [NSRect]
    }

    public let client: SystemIntegrationService.MCPClientKind
    public let mode: Mode
    public var onAction: ((SystemIntegrationService.MCPClientKind, SystemIntegrationService.MCPConfigMutationAction) -> Void)?

    public let titleLabel: NSTextField
    public let subtitleLabel: NSTextField?
    public let statusBadge: GotooStatusBadge
    public private(set) var actionButtons: [GotooPillButton] = []

    private var currentActions: [SystemIntegrationService.MCPConfigMutationAction] = []
    private var currentStatus: SystemIntegrationService.MCPClientStatus?

    public var primaryActionButton: GotooPillButton? {
        actionButtons.first
    }

    public var focusableActionButtons: [GotooPillButton] {
        actionButtons.filter { !$0.isHidden && $0.isEnabled }
    }

    public init(client: SystemIntegrationService.MCPClientKind, mode: Mode) {
        self.client = client
        self.mode = mode
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(client.displayName)
        self.subtitleLabel = mode == .detailedSettings ? NSTextField.gotooOpticallyCenteredLabel("") : nil
        self.statusBadge = GotooStatusBadge(frame: .zero)
        super.init(frame: .zero)
        wantsLayer = true

        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        if let subtitleLabel {
            subtitleLabel.lineBreakMode = .byTruncatingMiddle
            addSubview(subtitleLabel)
        }

        addSubview(statusBadge)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isFlipped: Bool { true }

    // MARK: - Shared Specs & Identifiers

    public static func badgeSpec(
        for state: SystemIntegrationService.MCPClientConnectionState
    ) -> (text: String, tone: SemanticChipTone) {
        switch state {
        case .connected:
            return (
                GotooL10n.text("prefs.ai.mcp.status.connected", defaultValue: "Connected"),
                .success
            )
        case .pathOutdated:
            return (
                GotooL10n.text("prefs.ai.mcp.status.pathOutdated", defaultValue: "Path Outdated"),
                .warning
            )
        case .installed:
            return (
                GotooL10n.text("prefs.ai.mcp.status.installed", defaultValue: "Installed"),
                .accent
            )
        case .notInstalled:
            return (
                GotooL10n.text("prefs.ai.mcp.status.notInstalled", defaultValue: "Not Installed"),
                .neutralSecondary
            )
        }
    }

    public static func onboardingActionIdentifier(
        for client: SystemIntegrationService.MCPClientKind
    ) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("welcome.mcp.action.\(client.rawValue)")
    }

    public static func settingsActionIdentifier(
        action: SystemIntegrationService.MCPConfigMutationAction,
        client: SystemIntegrationService.MCPClientKind
    ) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("mcp-action:\(action.rawValue):\(client.rawValue)")
    }

    public static func settingsClientKind(
        fromActionIdentifier identifier: NSUserInterfaceItemIdentifier?
    ) -> SystemIntegrationService.MCPClientKind? {
        guard let rawValue = identifier?.rawValue else { return nil }
        let parts = rawValue.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[0] == "mcp-action" else { return nil }
        return SystemIntegrationService.MCPClientKind(rawValue: parts[2])
    }

    // MARK: - Configuration

    public func update(status: SystemIntegrationService.MCPClientStatus, isBusy: Bool) {
        currentStatus = status
        titleLabel.stringValue = status.client.displayName

        if let subtitleLabel {
            let pathDisplay = (status.configURL.path as NSString).abbreviatingWithTildeInPath
            let formatLabel = status.client.configFormat == .toml ? "TOML" : "JSON"
            subtitleLabel.stringValue = "\(pathDisplay) · \(formatLabel)"
        }

        let badgeSpec = Self.badgeSpec(for: status.state)
        statusBadge.configure(
            text: badgeSpec.text,
            tone: badgeSpec.tone,
            surface: .surfaceRaised,
            style: .compact,
            showsDefaultHairline: false,
            cornerRadius: 5,
            accessibilityLabel: "\(status.client.displayName) — \(badgeSpec.text)"
        )

        let specs = actionSpecs(for: status.state)
        syncActionButtons(specs: specs, client: status.client, isBusy: isBusy)
        layoutSubtree()
    }

    public func applyTheme(_ theme: ResolvedTheme) {
        titleLabel.font = DesignTokens.fontMedium(mode == .detailedSettings ? 12.5 : 12)
        titleLabel.textColor = theme.inkPrimary
        if let subtitleLabel {
            subtitleLabel.font = DesignTokens.fontSmall(11)
            subtitleLabel.textColor = theme.inkSecondary
        }
        statusBadge.applyTheme()
        for button in actionButtons {
            button.applyTheme()
        }
        layoutSubtree()
    }

    public func applyTextScale() {
        applyTheme(AppState.shared.resolvedTheme)
    }

    // MARK: - Layout

    public func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        computeLayout(forWidth: width, containerHeight: nil).totalHeight
    }

    public func layoutSubtree() {
        guard bounds.width > 0 else { return }
        let containerH: CGFloat? = bounds.height > 0 ? bounds.height : nil
        let layout = computeLayout(forWidth: bounds.width, containerHeight: containerH)
        titleLabel.frame = layout.titleFrame
        if let subtitleLabel, let subtitleFrame = layout.subtitleFrame {
            subtitleLabel.frame = subtitleFrame
        }
        statusBadge.frame = layout.badgeFrame
        for (index, button) in actionButtons.enumerated() where index < layout.buttonFrames.count {
            button.frame = layout.buttonFrames[index]
        }
    }

    public override func layout() {
        super.layout()
        layoutSubtree()
    }

    // MARK: - Actions

    @objc private func actionButtonClicked(_ sender: GotooPillButton) {
        guard let index = actionButtons.firstIndex(where: { $0 === sender }),
            index < currentActions.count
        else {
            return
        }
        onAction?(client, currentActions[index])
    }

    // MARK: - Private Helpers

    private func actionSpecs(for state: SystemIntegrationService.MCPClientConnectionState) -> [ActionSpec] {
        switch mode {
        case .compactOnboarding:
            switch state {
            case .connected, .notInstalled:
                return []
            case .pathOutdated:
                return [
                    ActionSpec(
                        action: .updatePath,
                        title: GotooL10n.text("prefs.ai.mcp.btn.updatePath", defaultValue: "Update Path"),
                        symbol: "arrow.triangle.2.circlepath",
                        style: .accent
                    )
                ]
            case .installed:
                return [
                    ActionSpec(
                        action: .install,
                        title: GotooL10n.text("welcome.mcp.connectButton", defaultValue: "Connect"),
                        symbol: "link.badge.plus",
                        style: .accent
                    )
                ]
            }

        case .detailedSettings:
            switch state {
            case .notInstalled, .installed:
                return [
                    ActionSpec(
                        action: .install,
                        title: GotooL10n.text("prefs.ai.mcp.btn.install", defaultValue: "Install"),
                        symbol: "plus.circle",
                        style: state == .installed ? .accent : .neutral
                    )
                ]
            case .pathOutdated:
                return [
                    ActionSpec(
                        action: .updatePath,
                        title: GotooL10n.text("prefs.ai.mcp.btn.updatePath", defaultValue: "Update Path"),
                        symbol: "arrow.triangle.2.circlepath",
                        style: .accent
                    ),
                    ActionSpec(
                        action: .uninstall,
                        title: GotooL10n.text("prefs.ai.mcp.btn.uninstall", defaultValue: "Uninstall"),
                        symbol: "minus.circle",
                        style: .neutral
                    ),
                ]
            case .connected:
                return [
                    ActionSpec(
                        action: .uninstall,
                        title: GotooL10n.text("prefs.ai.mcp.btn.uninstall", defaultValue: "Uninstall"),
                        symbol: "minus.circle",
                        style: .neutral
                    )
                ]
            }
        }
    }

    private func buttonIdentifier(
        for action: SystemIntegrationService.MCPConfigMutationAction,
        client: SystemIntegrationService.MCPClientKind
    ) -> NSUserInterfaceItemIdentifier {
        switch mode {
        case .compactOnboarding:
            return Self.onboardingActionIdentifier(for: client)
        case .detailedSettings:
            return Self.settingsActionIdentifier(action: action, client: client)
        }
    }

    private func syncActionButtons(
        specs: [ActionSpec],
        client: SystemIntegrationService.MCPClientKind,
        isBusy: Bool
    ) {
        let nextActions = specs.map(\.action)
        if nextActions == currentActions && actionButtons.count == specs.count {
            for (index, spec) in specs.enumerated() {
                let btn = actionButtons[index]
                btn.title = spec.title
                btn.symbolName = spec.symbol
                btn.style = spec.style
                btn.isEnabled = !isBusy
                btn.isHidden = false
                btn.identifier = buttonIdentifier(for: spec.action, client: client)
                btn.setAccessibilityLabel("\(client.displayName) — \(spec.title)")
            }
            return
        }

        for existing in actionButtons {
            existing.removeFromSuperview()
        }
        actionButtons.removeAll()
        currentActions = nextActions

        // Insert action buttons in visual left-to-right order so GotooKeyViewLoop
        // traverses multi-button rows (e.g. Update Path -> Uninstall) left-to-right.
        for spec in specs {
            let btn = GotooPillButton(
                title: spec.title,
                symbol: spec.symbol,
                style: spec.style
            )
            btn.controlSize = .small
            btn.isEnabled = !isBusy
            btn.identifier = buttonIdentifier(for: spec.action, client: client)
            btn.setAccessibilityLabel("\(client.displayName) — \(spec.title)")
            btn.target = self
            btn.action = #selector(actionButtonClicked(_:))
            addSubview(btn)
            actionButtons.append(btn)
        }
    }

    private func computeLayout(forWidth width: CGFloat, containerHeight: CGFloat?) -> RowLayout {
        let padX: CGFloat = mode == .detailedSettings ? 14 : 0
        let padY: CGFloat = mode == .detailedSettings ? 6 : 2
        let innerW = max(0, width - padX * 2)

        let titleFont = titleLabel.font ?? DesignTokens.fontMedium(mode == .detailedSettings ? 12.5 : 12)
        let titleH = max(DesignTokens.scaledDimension(18), ceil(titleFont.ascender - titleFont.descender) + 4)

        let subH: CGFloat
        let titleSubGap: CGFloat
        if let subtitleLabel {
            let subFont = subtitleLabel.font ?? DesignTokens.fontSmall(11)
            subH = max(DesignTokens.scaledDimension(15), ceil(subFont.ascender - subFont.descender) + 4)
            titleSubGap = 2
        } else {
            subH = 0
            titleSubGap = 0
        }
        let textBlockH = titleH + titleSubGap + subH

        let badgeSize = statusBadge.intrinsicContentSize
        let naturalBadgeW = max(DesignTokens.scaledDimension(78), ceil(badgeSize.width))
        let badgeW = innerW > 0 ? min(naturalBadgeW, innerW) : naturalBadgeW
        let badgeH = max(DesignTokens.scaledDimension(20), ceil(badgeSize.height))

        let buttonGap: CGFloat = mode == .detailedSettings ? 6 : 8
        let badgeToButtonGap: CGFloat = 8
        let textToBadgeGap: CGFloat = mode == .detailedSettings ? 10 : 8
        let minButtonW: CGFloat = mode == .detailedSettings ? 72 : 76

        let buttonSizes: [NSSize] = actionButtons.map { button in
            let intrinsic = button.intrinsicContentSize
            let naturalW = max(minButtonW, ceil(intrinsic.width) + 14)
            let clampedW = innerW > 0 ? min(naturalW, innerW) : naturalW
            let h = max(24, DesignTokens.scaledDimension(24), ceil(intrinsic.height))
            return NSSize(width: clampedW, height: h)
        }

        var trailingControlsW = badgeW
        if !buttonSizes.isEmpty {
            trailingControlsW += badgeToButtonGap
            for (index, size) in buttonSizes.enumerated() {
                trailingControlsW += size.width
                if index + 1 < buttonSizes.count {
                    trailingControlsW += buttonGap
                }
            }
        }

        let titleMeasuredW = ceil((titleLabel.stringValue as NSString).size(withAttributes: [.font: titleFont]).width) + 4
        let minSingleLineTextW = min(max(DesignTokens.scaledDimension(120), titleMeasuredW), innerW * 0.55)
        let availableSingleLineTextW = innerW - trailingControlsW - textToBadgeGap
        let fitsSingleLine = innerW > 0 && availableSingleLineTextW >= minSingleLineTextW

        let minRowH: CGFloat =
            mode == .detailedSettings
            ? max(52, DesignTokens.scaledDimension(52))
            : max(28, DesignTokens.scaledDimension(28))

        if fitsSingleLine {
            let maxControlH = max(badgeH, buttonSizes.map(\.height).max() ?? 0)
            let singleLineH = max(minRowH, max(textBlockH, maxControlH) + padY * 2)
            let effectiveH = containerHeight ?? singleLineH

            var buttonFrames = Array(repeating: NSRect.zero, count: actionButtons.count)
            var rightCursor = width - padX
            // Compute single-line button frames right-to-left while preserving L-to-R subview order.
            for index in stride(from: actionButtons.count - 1, through: 0, by: -1) {
                let size = buttonSizes[index]
                rightCursor -= size.width
                let btnY = max(0, floor((effectiveH - size.height) / 2))
                buttonFrames[index] = NSRect(x: rightCursor, y: btnY, width: size.width, height: size.height)
                rightCursor -= (index > 0 ? buttonGap : badgeToButtonGap)
            }

            rightCursor -= badgeW
            let badgeY = max(0, floor((effectiveH - badgeH) / 2))
            let badgeFrame = NSRect(x: rightCursor, y: badgeY, width: badgeW, height: badgeH)

            let textW = max(0, rightCursor - textToBadgeGap - padX)
            let titleFrame: NSRect
            let subtitleFrame: NSRect?
            if subtitleLabel != nil {
                let topY = max(padY, floor((effectiveH - textBlockH) / 2))
                titleFrame = NSRect(x: padX, y: topY, width: textW, height: titleH)
                subtitleFrame = NSRect(x: padX, y: topY + titleH + titleSubGap, width: textW, height: subH)
            } else {
                titleFrame = NSRect(x: padX, y: 0, width: textW, height: effectiveH)
                subtitleFrame = nil
            }

            return RowLayout(
                totalHeight: singleLineH,
                titleFrame: titleFrame,
                subtitleFrame: subtitleFrame,
                badgeFrame: badgeFrame,
                buttonFrames: buttonFrames
            )
        }

        // Multi-line reflow: full-width text block above flowing badge + action buttons.
        let textTopY = padY
        let titleFrame = NSRect(x: padX, y: textTopY, width: innerW, height: titleH)
        let subtitleFrame: NSRect?
        let controlsStartY: CGFloat
        if subtitleLabel != nil {
            subtitleFrame = NSRect(x: padX, y: textTopY + titleH + titleSubGap, width: innerW, height: subH)
            controlsStartY = textTopY + textBlockH + 8
        } else {
            subtitleFrame = nil
            controlsStartY = textTopY + titleH + 6
        }

        struct FlowItem {
            let isBadge: Bool
            let buttonIndex: Int?
            let size: NSSize
            let trailingGap: CGFloat
        }

        var items: [FlowItem] = [
            FlowItem(
                isBadge: true,
                buttonIndex: nil,
                size: NSSize(width: badgeW, height: badgeH),
                trailingGap: actionButtons.isEmpty ? 0 : badgeToButtonGap
            )
        ]
        for (index, size) in buttonSizes.enumerated() {
            items.append(
                FlowItem(
                    isBadge: false,
                    buttonIndex: index,
                    size: size,
                    trailingGap: index + 1 < buttonSizes.count ? buttonGap : 0
                )
            )
        }

        var lines: [[FlowItem]] = []
        var currentLine: [FlowItem] = []
        var currentLineW: CGFloat = 0
        for item in items {
            let precedingGap = currentLine.last?.trailingGap ?? 0
            if !currentLine.isEmpty && innerW > 0 && currentLineW + precedingGap + item.size.width > innerW {
                lines.append(currentLine)
                currentLine = [item]
                currentLineW = item.size.width
            } else {
                currentLineW += precedingGap + item.size.width
                currentLine.append(item)
            }
        }
        if !currentLine.isEmpty {
            lines.append(currentLine)
        }

        var badgeFrame = NSRect.zero
        var buttonFrames = Array(repeating: NSRect.zero, count: actionButtons.count)
        let controlRowGap: CGFloat = 6
        var cursorY = controlsStartY

        for (lineIndex, line) in lines.enumerated() {
            let lineH = line.map(\.size.height).max() ?? 0
            var cursorX = padX
            for (itemIndex, item) in line.enumerated() {
                let itemY = cursorY + floor((lineH - item.size.height) / 2)
                let frame = NSRect(x: cursorX, y: itemY, width: item.size.width, height: item.size.height)
                if item.isBadge {
                    badgeFrame = frame
                } else if let buttonIndex = item.buttonIndex {
                    buttonFrames[buttonIndex] = frame
                }
                cursorX += item.size.width
                if itemIndex + 1 < line.count {
                    cursorX += item.trailingGap
                }
            }
            cursorY += lineH
            if lineIndex + 1 < lines.count {
                cursorY += controlRowGap
            }
        }

        let totalHeight = max(minRowH, ceil(cursorY + padY))
        return RowLayout(
            totalHeight: totalHeight,
            titleFrame: titleFrame,
            subtitleFrame: subtitleFrame,
            badgeFrame: badgeFrame,
            buttonFrames: buttonFrames
        )
    }
}
