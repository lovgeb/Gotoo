import AppKit
import Foundation

/// Slim Mac storage status row displayed directly above the bottom-left search footer in `SidebarView`.
/// Adapts between expanded mode (Mac icon + name + free space + disk fullness bar) and compact-rail mode
/// (centered Mac icon + mini capacity bar), presenting an upward summary `NSPopover` on pointer rest
/// and opening the in-window About This Mac page on click.
@MainActor
public final class SidebarMacRowView: GotooFocusableView, NSPopoverDelegate, TextScaleResponsive {

    public static let expandedHeight: CGFloat = 38
    public static let compactHeight: CGFloat = 34

    public static func scaledExpandedHeight(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledRowHeight(expandedHeight, for: textScale)
    }

    public static func scaledCompactHeight(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledRowHeight(compactHeight, for: textScale)
    }

    public var preferredHeight: CGFloat {
        isCompactMode ? Self.scaledCompactHeight() : Self.scaledExpandedHeight()
    }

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
    private var isPointerInsidePopover = false
    private var isPopoverSuppressedByEscape = false
    private var hoverPopover: NSPopover?
    private var popoverContentController: SidebarMacSummaryPopoverViewController?
    private var hoverShowTask: Task<Void, Never>?
    private var hoverHideTask: Task<Void, Never>?

    private var hasActiveKeyboardFocus: Bool {
        showsKeyboardFocusRing && window?.firstResponder === self
    }

    // MARK: - Testing Accessors

    internal var barTrackForTesting: BackgroundView { barTrack }
    internal var barFillForTesting: BackgroundView { barFill }
    internal var nameLabelForTesting: NSTextField { nameLabel }
    internal var freeSpaceLabelForTesting: NSTextField { freeSpaceLabel }
    internal var iconViewForTesting: GotooCenteredSymbolView { iconView }
    internal var popoverAnimatesForTesting: Bool = true
    internal var isPopoverShownForTesting: Bool { hoverPopover?.isShown == true }
    internal var isPointerInsidePopoverForTesting: Bool { isPointerInsidePopover }
    internal var isPopoverSuppressedByEscapeForTesting: Bool { isPopoverSuppressedByEscape }
    internal var popoverContentSizeForTesting: NSSize? { popoverContentController?.preferredContentSize }
    internal var popoverRootViewForTesting: NSView? { popoverContentController?.view }
    internal var popoverSummaryLinesForTesting: [String] {
        popoverContentController?.summaryLinesForTesting ?? []
    }

    internal func simulatePopoverPointerPresenceForTesting(_ inside: Bool) {
        handlePopoverPointerPresenceChanged(inside)
    }

    internal func triggerPopoverCancelOperationForTesting() {
        popoverContentController?.cancelOperation(nil)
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
        if let popover = hoverPopover, let controller = popoverContentController {
            popover.contentSize = controller.preferredContentSize
        }
        needsDisplay = true
    }

    public func applyTextScale() {
        applyTheme(currentTheme)
        popoverContentController?.applyTextScale()
        if let popover = hoverPopover, let controller = popoverContentController {
            popover.contentSize = controller.preferredContentSize
        }
        needsLayout = true
        superview?.needsLayout = true
        needsDisplay = true
    }

    public func dismissSummaryPopover() {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = nil
        isPointerInsidePopover = false
        if let popover = hoverPopover, popover.isShown {
            popover.close()
        }
    }

    private func dismissSummaryPopoverByEscape() {
        isPopoverSuppressedByEscape = isHovered || isPointerInsidePopover || hasActiveKeyboardFocus
        dismissSummaryPopover()
    }

    private func schedulePopoverHideIfNeeded() {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard let self,
                !self.isHovered,
                !self.isPointerInsidePopover,
                !self.hasActiveKeyboardFocus
            else {
                return
            }
            self.dismissSummaryPopover()
        }
    }

    private func handlePopoverPointerPresenceChanged(_ inside: Bool) {
        isPointerInsidePopover = inside
        if inside {
            hoverHideTask?.cancel()
            hoverHideTask = nil
        } else {
            if !isHovered && !hasActiveKeyboardFocus {
                isPopoverSuppressedByEscape = false
            }
            schedulePopoverHideIfNeeded()
        }
    }

    private func showSummaryPopover() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 4, bounds.height > 4 else {
            return
        }
        hoverHideTask?.cancel()
        hoverHideTask = nil

        let controller: SidebarMacSummaryPopoverViewController
        if let existing = popoverContentController {
            controller = existing
        } else {
            controller = SidebarMacSummaryPopoverViewController(summary: summary)
            controller.onPointerPresenceChanged = { [weak self] inside in
                self?.handlePopoverPointerPresenceChanged(inside)
            }
            controller.onDismissByEscape = { [weak self] in
                self?.dismissSummaryPopoverByEscape()
            }
            popoverContentController = controller
        }
        controller.update(summary: summary)
        controller.applyTheme(currentTheme)
        controller.applyTextScale()

        let popover: NSPopover
        if let existing = hoverPopover {
            popover = existing
        } else {
            popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.delegate = self
            popover.contentViewController = controller
            hoverPopover = popover
        }
        popover.animates = popoverAnimatesForTesting
        popover.contentSize = controller.preferredContentSize
        if !popover.isShown {
            popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        isPointerInsidePopover = false
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isHovered = false
            isPopoverSuppressedByEscape = false
            dismissSummaryPopover()
        }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
        isPopoverSuppressedByEscape = false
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
        guard !isPopoverSuppressedByEscape else { return }
        hoverShowTask?.cancel()
        hoverShowTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
            } catch {
                return
            }
            guard let self, self.isHovered, !self.isPopoverSuppressedByEscape else { return }
            self.showSummaryPopover()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        if !isPointerInsidePopover && !hasActiveKeyboardFocus {
            isPopoverSuppressedByEscape = false
        }
        schedulePopoverHideIfNeeded()
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted && showsKeyboardFocusRing && !isPopoverSuppressedByEscape {
            showSummaryPopover()
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned && !isHovered && !isPointerInsidePopover {
            isPopoverSuppressedByEscape = false
            dismissSummaryPopover()
        }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 53 && hoverPopover?.isShown == true {
            dismissSummaryPopoverByEscape()
            return
        }
        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        if hoverPopover?.isShown == true {
            dismissSummaryPopoverByEscape()
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            isPopoverSuppressedByEscape = false
            dismissSummaryPopover()
            onOpenAboutThisMac?()
        }
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        isPopoverSuppressedByEscape = false
        dismissSummaryPopover()
        onOpenAboutThisMac?()
        return true
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        isPopoverSuppressedByEscape = false
        showSummaryPopover()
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
            let rowH = max(DesignTokens.scaledRowHeight(16), h - rowY - 3)
            let iconW = DesignTokens.scaledDimension(15)
            iconView.pointSize = DesignTokens.scaledDimension(12)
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
private final class SidebarMacSummaryPopoverRootView: NSView {
    var onPointerPresenceChanged: ((Bool) -> Void)?
    var onDismissByEscape: (() -> Void)?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerPresenceChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerPresenceChanged?(false)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 53 {
            onDismissByEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissByEscape?()
    }
}

@MainActor
private final class SidebarMacSummaryPopoverViewController: NSViewController, TextScaleResponsive {

    var onPointerPresenceChanged: ((Bool) -> Void)? {
        didSet { rootView.onPointerPresenceChanged = onPointerPresenceChanged }
    }
    var onDismissByEscape: (() -> Void)? {
        didSet { rootView.onDismissByEscape = onDismissByEscape }
    }

    private var summary: SidebarMacSummary
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    private let rootView = SidebarMacSummaryPopoverRootView(frame: NSRect(x: 0, y: 0, width: 252, height: 150))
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
        rootView.onPointerPresenceChanged = onPointerPresenceChanged
        rootView.onDismissByEscape = onDismissByEscape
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

    override func cancelOperation(_ sender: Any?) {
        onDismissByEscape?()
    }

    func applyTextScale() {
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
        headerIcon.pointSize = DesignTokens.scaledDimension(13)
        headerIcon.tintColor = summary.disk.isWarningThreshold ? newTheme.warning : newTheme.accent
        headerTitle.font = DesignTokens.fontTitle(12)
        headerTitle.textColor = newTheme.inkPrimary
        headerHint.font = DesignTokens.fontSmall(10.5)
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
        let w = DesignTokens.scaledDimension(252)
        let pad: CGFloat = 12
        let topPad: CGFloat = 10
        let headerH = max(DesignTokens.scaledRowHeight(22), ceil(headerTitle.fittingSize.height))
        let rowH = DesignTokens.scaledRowHeight(22)
        let rowGap: CGFloat = 4
        let iconW = DesignTokens.scaledDimension(16)

        headerIcon.frame = NSRect(x: pad, y: topPad, width: iconW, height: headerH)
        let baseHintW = DesignTokens.scaledDimension(86)
        let hintW = min(max(baseHintW, ceil(headerHint.fittingSize.width) + 4), max(baseHintW, floor((w - pad * 2 - iconW - 10) * 0.48)))
        headerHint.frame = NSRect(x: w - pad - hintW, y: topPad, width: hintW, height: headerH)
        headerTitle.frame = NSRect(
            x: pad + iconW + 4,
            y: topPad,
            width: max(20, w - pad * 2 - iconW - 4 - hintW - 6),
            height: headerH
        )

        let dividerY = topPad + headerH + 6
        divider.frame = NSRect(x: pad, y: dividerY, width: w - pad * 2, height: DesignTokens.strokeHairline)

        var y = dividerY + 7
        for row in [diskRow, memoryRow, batteryRow, thermalRow] {
            row.frame = NSRect(x: pad, y: y, width: w - pad * 2, height: rowH)
            row.needsLayout = true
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
        GotooAccessibilityHelpers.associateLabel(labelField, with: valueField, fallbackLabel: label)
        needsLayout = true
    }

    func applyTheme(_ theme: ResolvedTheme, valueColor: NSColor) {
        iconView.pointSize = DesignTokens.scaledDimension(11)
        iconView.tintColor = theme.inkSecondary
        labelField.font = DesignTokens.fontSmall(11)
        labelField.textColor = theme.inkSecondary
        valueField.font = DesignTokens.fontMonoDigits(11)
        valueField.textColor = valueColor
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let iconW = DesignTokens.scaledDimension(15)
        iconView.frame = NSRect(x: 0, y: 0, width: iconW, height: h)
        let labelX = iconW + 5
        let labelW = floor((w - labelX) * 0.44)
        labelField.frame = NSRect(x: labelX, y: 0, width: labelW, height: h)
        let valueX = labelX + labelW + 4
        valueField.frame = NSRect(x: valueX, y: 0, width: max(20, w - valueX), height: h)
    }
}
