import AppKit
import Foundation

/// Slim Mac storage status row displayed directly above the bottom-left search footer in `SidebarView`.
/// Adapts between expanded mode (Mac icon + name + free space + disk fullness bar) and compact-rail mode
/// (centered Mac icon + mini capacity bar), presenting an upward summary `NSPopover` on pointer rest
/// and opening the in-window About This Mac page on click.
@MainActor
public final class SidebarMacRowView: GotooFocusableView {

    public static let expandedHeight: CGFloat = 38
    public static let compactHeight: CGFloat = 34

    public var onOpenAboutThisMac: (() -> Void)?

    public private(set) var summary: SidebarMacSummary = SystemDiagnosticsService.readSidebarSummary()
    public var isCompactMode: Bool = false {
        didSet {
            guard isCompactMode != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }
    public var isSelectedLocation: Bool = false {
        didSet {
            guard isSelectedLocation != oldValue else { return }
            needsDisplay = true
        }
    }
    public var typographyTier: TypographyTier = .standard {
        didSet {
            guard typographyTier != oldValue else { return }
            applyTheme()
            needsLayout = true
        }
    }

    private let iconView = GotooCenteredSymbolView(
        symbol: "laptopcomputer",
        pointSize: 12.5,
        weight: .medium
    )
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(11.5))
    private let freeSpaceLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5))
    private let barTrack = BackgroundView(frame: .zero)
    private let barFill = BackgroundView(frame: .zero)

    private var currentTheme: ResolvedTheme = AppState.shared.resolvedTheme
    private var isHovered = false
    private var hoverPopover: NSPopover?
    private var popoverContentController: SidebarMacSummaryPopoverViewController?
    private var hoverShowTask: Task<Void, Never>?
    private var hoverHideTask: Task<Void, Never>?

    // MARK: - Testing Accessors

    internal var barTrackForTesting: BackgroundView { barTrack }
    internal var barFillForTesting: BackgroundView { barFill }
    internal var nameLabelForTesting: NSTextField { nameLabel }
    internal var freeSpaceLabelForTesting: NSTextField { freeSpaceLabel }
    internal var iconViewForTesting: GotooCenteredSymbolView { iconView }
    internal var isPopoverShownForTesting: Bool { hoverPopover?.isShown == true }
    internal var popoverSummaryLinesForTesting: [String] {
        popoverContentController?.summaryLinesForTesting ?? []
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        freeSpaceLabel.alignment = .right
        freeSpaceLabel.lineBreakMode = .byTruncatingTail
        freeSpaceLabel.maximumNumberOfLines = 1

        barTrack.cornerRadius = 2.5
        barTrack.ignoresHitTest = true
        barFill.cornerRadius = 2.0
        barFill.ignoresHitTest = true
        barTrack.addSubview(barFill)

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(freeSpaceLabel)
        addSubview(barTrack)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)

        applySummary(summary)
        applyTheme()
    }

    public func applySummary(_ newSummary: SidebarMacSummary) {
        summary = newSummary
        iconView.symbolName = newSummary.hasBattery ? "laptopcomputer" : "desktopcomputer"
        nameLabel.stringValue = newSummary.hostName

        let freeText = ByteCountFormatter.string(fromByteCount: newSummary.disk.availableBytes, countStyle: .file)
        freeSpaceLabel.stringValue = String(
            format: GotooL10n.text("sidebar.mac.freeShort", defaultValue: "%@ free"),
            freeText
        )

        let percent = Int((newSummary.disk.usageFraction * 100).rounded())
        let a11yLabel = String(
            format: GotooL10n.text(
                "sidebar.mac.a11yLabel",
                defaultValue: "About This Mac, %@, %@ free (%d%% used)"
            ),
            newSummary.hostName,
            freeText,
            percent
        )
        setAccessibilityLabel(a11yLabel)
        toolTip = nil

        popoverContentController?.update(summary: newSummary)
        applyTheme()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme(_ theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        currentTheme = theme
        let scale = DesignTokens.typography(for: typographyTier)
        nameLabel.font = scale.listMetaFont
        freeSpaceLabel.font = DesignTokens.fontMonoDigits(max(9.5, scale.listMetaFont.pointSize - 0.5))

        let isWarning = summary.disk.isWarningThreshold
        iconView.tintColor = isWarning ? theme.warning : (isSelectedLocation ? theme.accent : theme.inkSecondary)
        nameLabel.textColor = theme.inkPrimary
        freeSpaceLabel.textColor = isWarning ? theme.warning : theme.inkSecondary

        barTrack.backgroundColor = theme.progressTrack
        barTrack.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        barTrack.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        barFill.backgroundColor = isWarning ? theme.warning : theme.accent

        popoverContentController?.applyTheme(theme)
        needsDisplay = true
    }

    public func dismissSummaryPopover() {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = nil
        if let popover = hoverPopover, popover.isShown {
            popover.close()
        }
    }

    internal func showSummaryPopoverForTesting() {
        showSummaryPopover()
    }

    private func showSummaryPopover() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 4, bounds.height > 4 else {
            return
        }
        let controller: SidebarMacSummaryPopoverViewController
        if let existing = popoverContentController {
            controller = existing
        } else {
            controller = SidebarMacSummaryPopoverViewController(summary: summary)
            popoverContentController = controller
        }
        controller.update(summary: summary)
        controller.applyTheme(currentTheme)

        let popover: NSPopover
        if let existing = hoverPopover {
            popover = existing
        } else {
            popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = controller
            hoverPopover = popover
        }
        if !popover.isShown {
            popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isHovered = false
            dismissSummaryPopover()
        }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
        dismissSummaryPopover()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        hoverHideTask?.cancel()
        hoverHideTask = nil
        hoverShowTask?.cancel()
        hoverShowTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
            } catch {
                return
            }
            guard let self, self.isHovered else { return }
            self.showSummaryPopover()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard let self, !self.isHovered else { return }
            self.dismissSummaryPopover()
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            dismissSummaryPopover()
            onOpenAboutThisMac?()
        }
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        dismissSummaryPopover()
        onOpenAboutThisMac?()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor?
        if isSelectedLocation {
            fill = currentTheme.sidebarSelected
        } else if isHovered {
            fill = currentTheme.rowHover
        } else {
            fill = nil
        }

        if let fill {
            fill.setFill()
            NSBezierPath(
                roundedRect: bounds,
                xRadius: DesignTokens.radiusControl,
                yRadius: DesignTokens.radiusControl
            ).fill()
        }

        drawKeyboardFocusRingIfNeeded()
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height

        let fraction = CGFloat(min(1.0, max(0.0, summary.disk.usageFraction)))

        if isCompactMode {
            nameLabel.isHidden = true
            freeSpaceLabel.isHidden = true

            let barH: CGFloat = 4
            let barW = max(18, min(32, w - 12))
            let barX = floor((w - barW) / 2)
            let barY: CGFloat = 4
            barTrack.frame = NSRect(x: barX, y: barY, width: barW, height: barH)
            let fillW = fraction > 0 ? max(3, floor(barW * fraction)) : 0
            barFill.frame = NSRect(x: 0, y: 0, width: fillW, height: barH)

            let iconTopY = barY + barH + 2
            let iconH = max(16, h - iconTopY - 2)
            iconView.pointSize = 13.5
            iconView.frame = NSRect(x: 0, y: iconTopY, width: w, height: iconH)
        } else {
            nameLabel.isHidden = false
            freeSpaceLabel.isHidden = false

            let padX: CGFloat = 8
            let barH: CGFloat = 5
            let barY: CGFloat = 6
            let barW = max(24, w - padX * 2)
            barTrack.frame = NSRect(x: padX, y: barY, width: barW, height: barH)
            let fillW = fraction > 0 ? max(4, floor(barW * fraction)) : 0
            barFill.frame = NSRect(x: 0, y: 0, width: fillW, height: barH)

            let rowY = barY + barH + 3
            let rowH = max(16, h - rowY - 3)
            let iconW: CGFloat = 15
            iconView.pointSize = 12
            iconView.frame = NSRect(x: padX, y: rowY, width: iconW, height: rowH)

            let freeSize = freeSpaceLabel.attributedStringValue.size()
            let freeW = min(max(44, ceil(freeSize.width) + 4), max(44, floor((w - padX * 2 - iconW - 8) * 0.48)))
            let freeX = w - padX - freeW
            freeSpaceLabel.frame = NSRect(x: freeX, y: rowY, width: freeW, height: rowH)

            let nameX = padX + iconW + 5
            let nameW = max(20, freeX - nameX - 4)
            nameLabel.frame = NSRect(x: nameX, y: rowY, width: nameW, height: rowH)
        }
    }
}

// MARK: - Hover Summary Popover

@MainActor
private final class SidebarMacSummaryPopoverViewController: NSViewController {

    private var summary: SidebarMacSummary
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    private let rootView = FlippedView(frame: NSRect(x: 0, y: 0, width: 252, height: 150))
    private let headerIcon = GotooCenteredSymbolView(symbol: "laptopcomputer", pointSize: 13, weight: .semibold)
    private let headerTitle = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(12))
    private let headerHint = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let divider = HairlineView(frame: .zero)

    private let diskRow = PopoverMetricRowView(symbol: "internaldrive")
    private let memoryRow = PopoverMetricRowView(symbol: "memorychip")
    private let batteryRow = PopoverMetricRowView(symbol: "battery.100")
    private let thermalRow = PopoverMetricRowView(symbol: "thermometer.medium")

    internal var summaryLinesForTesting: [String] {
        [
            diskRow.valueText,
            memoryRow.valueText,
            batteryRow.valueText,
            thermalRow.valueText,
        ]
    }

    init(summary: SidebarMacSummary) {
        self.summary = summary
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = rootView
        rootView.wantsLayer = true
        headerTitle.lineBreakMode = .byTruncatingTail
        headerHint.alignment = .right

        rootView.addSubview(headerIcon)
        rootView.addSubview(headerTitle)
        rootView.addSubview(headerHint)
        rootView.addSubview(divider)
        for row in [diskRow, memoryRow, batteryRow, thermalRow] {
            rootView.addSubview(row)
        }

        update(summary: summary)
        applyTheme(theme)
        layoutContent()
    }

    func update(summary newSummary: SidebarMacSummary) {
        summary = newSummary
        headerIcon.symbolName = newSummary.hasBattery ? "laptopcomputer" : "desktopcomputer"
        headerTitle.stringValue = newSummary.hostName
        headerHint.stringValue = GotooL10n.text("sidebar.mac.popover.clickHint", defaultValue: "Click for details")

        let usedStr = ByteCountFormatter.string(fromByteCount: newSummary.disk.usedBytes, countStyle: .file)
        let totalStr = ByteCountFormatter.string(fromByteCount: newSummary.disk.totalBytes, countStyle: .file)
        let pct = Int((newSummary.disk.usageFraction * 100).rounded())
        diskRow.configure(
            label: GotooL10n.text("sidebar.mac.popover.disk", defaultValue: "Startup Disk"),
            value: "\(usedStr) / \(totalStr) (\(pct)%)"
        )

        memoryRow.configure(
            label: GotooL10n.text("sidebar.mac.popover.memory", defaultValue: "Memory Pressure"),
            value: newSummary.memoryPressure.localizedTitle
        )

        let batteryValue: String
        if newSummary.battery.hasBattery {
            let pctText = newSummary.battery.chargePercent.map { "\($0)%" } ?? GotooL10n.text("aboutMac.security.unavailable", defaultValue: "Unavailable")
            let stateText: String
            if newSummary.battery.isCharging {
                stateText = GotooL10n.text("aboutMac.battery.charging", defaultValue: "Charging")
            } else if newSummary.battery.isPluggedIn {
                stateText = GotooL10n.text("aboutMac.battery.pluggedIn", defaultValue: "Plugged In")
            } else {
                stateText = GotooL10n.text("aboutMac.battery.onBattery", defaultValue: "On Battery")
            }
            batteryValue = "\(pctText) · \(stateText)"
        } else {
            batteryValue = GotooL10n.text("aboutMac.battery.acPower", defaultValue: "AC Power")
        }
        batteryRow.configure(
            label: GotooL10n.text("sidebar.mac.popover.battery", defaultValue: "Battery"),
            value: batteryValue
        )

        thermalRow.configure(
            label: GotooL10n.text("sidebar.mac.popover.thermal", defaultValue: "Thermal"),
            value: newSummary.thermalState.localizedTitle
        )

        applyTheme(theme)
    }

    func applyTheme(_ newTheme: ResolvedTheme) {
        theme = newTheme
        rootView.appearance = newTheme.appearance
        headerIcon.tintColor = summary.disk.isWarningThreshold ? newTheme.warning : newTheme.accent
        headerTitle.textColor = newTheme.inkPrimary
        headerHint.textColor = newTheme.inkTertiary

        let diskTone: NSColor = summary.disk.isWarningThreshold ? newTheme.warning : newTheme.inkPrimary
        let memTone: NSColor =
            switch summary.memoryPressure {
            case .normal: newTheme.inkPrimary
            case .warning: newTheme.warning
            case .critical: newTheme.danger
            }
        let thermalTone: NSColor =
            switch summary.thermalState {
            case .nominal: newTheme.inkPrimary
            case .fair: newTheme.inkPrimary
            case .serious: newTheme.warning
            case .critical: newTheme.danger
            }

        diskRow.applyTheme(newTheme, valueColor: diskTone)
        memoryRow.applyTheme(newTheme, valueColor: memTone)
        batteryRow.applyTheme(newTheme, valueColor: newTheme.inkPrimary)
        thermalRow.applyTheme(newTheme, valueColor: thermalTone)
    }

    private func layoutContent() {
        let w: CGFloat = 252
        let pad: CGFloat = 12
        let headerH: CGFloat = 22
        let rowH: CGFloat = 22
        let rowGap: CGFloat = 4

        headerIcon.frame = NSRect(x: pad, y: 10, width: 16, height: headerH)
        let hintW: CGFloat = 86
        headerHint.frame = NSRect(x: w - pad - hintW, y: 10, width: hintW, height: headerH)
        headerTitle.frame = NSRect(x: pad + 20, y: 10, width: w - pad * 2 - 20 - hintW - 6, height: headerH)

        divider.frame = NSRect(x: pad, y: 38, width: w - pad * 2, height: DesignTokens.strokeHairline)

        var y: CGFloat = 45
        for row in [diskRow, memoryRow, batteryRow, thermalRow] {
            row.frame = NSRect(x: pad, y: y, width: w - pad * 2, height: rowH)
            y += rowH + rowGap
        }

        let totalH = y + 8
        rootView.frame = NSRect(x: 0, y: 0, width: w, height: totalH)
        preferredContentSize = NSSize(width: w, height: totalH)
    }
}

@MainActor
private final class PopoverMetricRowView: NSView {
    private let iconView: GotooCenteredSymbolView
    private let labelField = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11))
    private let valueField = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))

    var valueText: String { valueField.stringValue }

    init(symbol: String) {
        self.iconView = GotooCenteredSymbolView(symbol: symbol, pointSize: 11, weight: .medium)
        super.init(frame: .zero)
        labelField.lineBreakMode = .byTruncatingTail
        valueField.alignment = .right
        valueField.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(labelField)
        addSubview(valueField)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(label: String, value: String) {
        labelField.stringValue = label
        valueField.stringValue = value
        needsLayout = true
    }

    func applyTheme(_ theme: ResolvedTheme, valueColor: NSColor) {
        iconView.tintColor = theme.inkSecondary
        labelField.textColor = theme.inkSecondary
        valueField.textColor = valueColor
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        iconView.frame = NSRect(x: 0, y: 0, width: 15, height: h)
        let labelW = floor(w * 0.42)
        labelField.frame = NSRect(x: 20, y: 0, width: labelW, height: h)
        let valueX = 20 + labelW + 4
        valueField.frame = NSRect(x: valueX, y: 0, width: max(20, w - valueX), height: h)
    }
}
