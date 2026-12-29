import AppKit
import Foundation

/// Optically centered icon button used in both `QuickActionsBarPanel` and the
/// top Quick Actions strip inside `FileContextMenu`.
@MainActor
public final class QuickActionIconButton: GotooFocusableView {

    public let actionModel: ResolvedPinnedQuickAction
    public let slotIndex: Int
    public var onActivate: ((ResolvedPinnedQuickAction) -> Void)?

    public var isEnabled: Bool = true {
        didSet {
            setAccessibilityEnabled(isEnabled)
            if !isEnabled {
                isHovered = false
                isPressed = false
                isMenuKeyboardSelected = false
                clearKeyboardFocusRing()
            }
            needsDisplay = true
        }
    }

    /// Highlight state driven by `FileContextMenu` keyboard traversal during modal `NSMenu` tracking.
    public var isMenuKeyboardSelected: Bool = false {
        didSet {
            if oldValue != isMenuKeyboardSelected {
                needsDisplay = true
            }
        }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public static let defaultSize = NSSize(width: 30, height: 30)
    public static let defaultSymbolPointSize: CGFloat = 13.5

    public static func scaledSize(for textScale: CGFloat = DesignTokens.activeTextScale) -> NSSize {
        let side = DesignTokens.scaledDimension(defaultSize.width, for: textScale)
        return NSSize(width: side, height: side)
    }

    public static func scaledSymbolPointSize(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledDimension(defaultSymbolPointSize, for: textScale)
    }

    public init(action: ResolvedPinnedQuickAction, slotIndex: Int, showNumberHintInTooltip: Bool = false) {
        self.actionModel = action
        self.slotIndex = slotIndex
        super.init(frame: NSRect(origin: .zero, size: Self.scaledSize()))
        wantsLayer = true
        isEnabled = action.isEnabled
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(action.title)
        setAccessibilityEnabled(action.isEnabled)
        updateTooltip(showNumberHint: showNumberHintInTooltip)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isKeyboardFocusable: Bool {
        isEnabled
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard isEnabled else { return false }
        performClick(nil)
        return true
    }

    public func updateTooltip(showNumberHint: Bool) {
        var parts: [String] = [actionModel.title]
        if let shortcutID = actionModel.shortcutActionID {
            let shortcut = AppState.shared.binding(for: shortcutID).displayString
            if !shortcut.isEmpty {
                parts.append(shortcut)
            }
        }
        if showNumberHint && slotIndex >= 0 && slotIndex < UserSettings.maxPinnedQuickActions {
            parts.append("[\(slotIndex + 1)]")
        }
        let combined = parts.joined(separator: "  ")
        toolTip = combined
        setAccessibilityHelp(combined)
    }

    public override var intrinsicContentSize: NSSize {
        Self.scaledSize()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        guard isEnabled, wasPressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onActivate?(actionModel)
        }
    }

    public func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        onActivate?(actionModel)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusControl
        let inset: CGFloat = 0.5
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

        if isPressed {
            if actionModel.isDestructive {
                theme.danger.withAlphaComponent(0.20).setFill()
            } else {
                theme.controlPressed.setFill()
            }
            path.fill()
        } else if isHovered || isMenuKeyboardSelected {
            if actionModel.isDestructive {
                theme.danger.withAlphaComponent(0.12).setFill()
            } else {
                theme.controlHover.setFill()
            }
            path.fill()
        } else {
            theme.controlBg.withAlphaComponent(0.75).setFill()
            path.fill()
        }

        // Guardrail 5: 0.5pt hairline border in default contrast mode; 1.0pt only in increased contrast.
        let borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        let borderColor: NSColor
        if isHovered || isPressed || isMenuKeyboardSelected {
            borderColor = actionModel.isDestructive ? theme.danger.withAlphaComponent(0.45) : theme.controlBorderHover
        } else {
            borderColor = theme.controlBorder
        }
        borderColor.setStroke()
        path.lineWidth = borderWidth
        path.stroke()

        let iconTint: NSColor
        if !isEnabled {
            iconTint = theme.inkTertiary
        } else if actionModel.isDestructive && (isHovered || isPressed || isMenuKeyboardSelected) {
            iconTint = theme.danger
        } else if isHovered || isPressed || isMenuKeyboardSelected {
            iconTint = theme.inkPrimary
        } else {
            iconTint = theme.inkSecondary
        }

        GotooSymbolMetrics.drawCenteredSymbol(
            actionModel.symbolName,
            pointSize: Self.scaledSymbolPointSize(),
            weight: .medium,
            tint: iconTint,
            in: bounds,
            accessibilityDescription: actionModel.title,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: isFlipped
        )

        drawKeyboardFocusRingIfNeeded()
        if !isKeyboardFocused && isMenuKeyboardSelected && isEnabled {
            let targetRect = focusRingRect
            if targetRect.width > 1, targetRect.height > 1 {
                GotooFocusableView.drawFocusRing(in: targetRect, cornerRadius: max(1, focusRingCornerRadius))
            }
        }
    }
}

/// Reusable horizontal strip of up to 6 pinned Quick Action icon buttons.
/// Shared between `QuickActionsBarPanel` and the top custom `NSMenuItem` of `FileContextMenu`.
@MainActor
public final class QuickActionsStripView: NSView, TextScaleResponsive {

    public private(set) var buttons: [QuickActionIconButton] = []
    public var onSelectAction: ((ResolvedPinnedQuickAction) -> Void)?

    public static let buttonSize = QuickActionIconButton.defaultSize
    public static let buttonSpacing: CGFloat = 6
    public static let horizontalPadding: CGFloat = 10
    public static let verticalPadding: CGFloat = 6

    public static func scaledButtonSize(for textScale: CGFloat = DesignTokens.activeTextScale) -> NSSize {
        QuickActionIconButton.scaledSize(for: textScale)
    }

    public static func scaledButtonSpacing(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledDimension(buttonSpacing, for: textScale)
    }

    public static func scaledHorizontalPadding(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledDimension(horizontalPadding, for: textScale)
    }

    public static func scaledVerticalPadding(for textScale: CGFloat = DesignTokens.activeTextScale) -> CGFloat {
        DesignTokens.scaledDimension(verticalPadding, for: textScale)
    }

    public var enabledButtons: [QuickActionIconButton] {
        buttons.filter(\.isEnabled)
    }

    public private(set) var isMenuHighlighted: Bool = false
    public private(set) var highlightedButtonIndex: Int?
    nonisolated(unsafe) private var menuKeyMonitor: Any?

    public var isMenuKeyMonitorActiveForTesting: Bool {
        menuKeyMonitor != nil
    }

    private let showNumberHintInTooltip: Bool

    public init(
        actions: [ResolvedPinnedQuickAction],
        showNumberHintInTooltip: Bool = false,
        onSelectAction: ((ResolvedPinnedQuickAction) -> Void)? = nil
    ) {
        self.showNumberHintInTooltip = showNumberHintInTooltip
        self.onSelectAction = onSelectAction
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(
            GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions")
        )
        configure(actions: actions)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let menuKeyMonitor {
            NSEvent.removeMonitor(menuKeyMonitor)
        }
    }

    public func configure(actions: [ResolvedPinnedQuickAction]) {
        for btn in buttons {
            btn.removeFromSuperview()
        }
        buttons.removeAll()
        highlightedButtonIndex = nil

        let capped = Array(actions.prefix(UserSettings.maxPinnedQuickActions))
        for (index, action) in capped.enumerated() {
            let button = QuickActionIconButton(
                action: action,
                slotIndex: index,
                showNumberHintInTooltip: showNumberHintInTooltip
            )
            button.onActivate = { [weak self] selected in
                self?.onSelectAction?(selected)
            }
            addSubview(button)
            buttons.append(button)
        }

        frame.size = intrinsicContentSize
        invalidateIntrinsicContentSize()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    public func applyTextScale() {
        frame.size = intrinsicContentSize
        invalidateIntrinsicContentSize()
        needsLayout = true
        layoutSubtreeIfNeeded()
        for button in buttons {
            button.invalidateIntrinsicContentSize()
            button.needsDisplay = true
        }
    }

    public override var intrinsicContentSize: NSSize {
        let count = CGFloat(buttons.count)
        guard count > 0 else { return .zero }
        let scaledBtn = Self.scaledButtonSize()
        let scaledGap = Self.scaledButtonSpacing()
        let scaledPadX = Self.scaledHorizontalPadding()
        let scaledPadY = Self.scaledVerticalPadding()
        let width =
            scaledPadX * 2
            + count * scaledBtn.width
            + max(0, count - 1) * scaledGap
        let height = scaledPadY * 2 + scaledBtn.height
        return NSSize(width: width, height: height)
    }

    public override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let scaledBtn = Self.scaledButtonSize()
        let scaledGap = Self.scaledButtonSpacing()
        let totalButtonsW =
            CGFloat(buttons.count) * scaledBtn.width
            + CGFloat(max(0, buttons.count - 1)) * scaledGap
        var x = floor((bounds.width - totalButtonsW) * 0.5)
        let y = floor((bounds.height - scaledBtn.height) * 0.5)
        for button in buttons {
            button.frame = NSRect(x: x, y: y, width: scaledBtn.width, height: scaledBtn.height)
            x += scaledBtn.width + scaledGap
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard enclosingMenuItem != nil else { return }
        if window != nil {
            beginMenuKeyboardTracking()
        } else {
            endMenuKeyboardTracking()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let menuItem = enclosingMenuItem, menuItem.isHighlighted != isMenuHighlighted {
            setMenuHighlighted(menuItem.isHighlighted)
        }
    }

    public func beginMenuKeyboardTracking() {
        guard menuKeyMonitor == nil else { return }
        menuKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleMenuKeyDown(event) ? nil : event
        }
    }

    public func endMenuKeyboardTracking() {
        if let menuKeyMonitor {
            NSEvent.removeMonitor(menuKeyMonitor)
            self.menuKeyMonitor = nil
        }
        setMenuHighlighted(false)
    }

    public func setMenuHighlighted(_ highlighted: Bool) {
        isMenuHighlighted = highlighted
        if highlighted {
            if let current = highlightedButtonIndex,
                buttons.indices.contains(current),
                buttons[current].isEnabled
            {
                syncMenuSelectionRings()
            } else {
                highlightedButtonIndex = buttons.firstIndex(where: \.isEnabled)
                syncMenuSelectionRings()
            }
        } else {
            highlightedButtonIndex = nil
            syncMenuSelectionRings()
        }
    }

    @discardableResult
    public func moveMenuHighlight(delta: Int) -> QuickActionIconButton? {
        let enabledIndices = buttons.indices.filter { buttons[$0].isEnabled }
        guard !enabledIndices.isEmpty else {
            highlightedButtonIndex = nil
            syncMenuSelectionRings()
            return nil
        }
        isMenuHighlighted = true
        if let current = highlightedButtonIndex, let pos = enabledIndices.firstIndex(of: current) {
            let nextPos = (pos + delta % enabledIndices.count + enabledIndices.count) % enabledIndices.count
            highlightedButtonIndex = enabledIndices[nextPos]
        } else {
            highlightedButtonIndex = delta >= 0 ? enabledIndices.first : enabledIndices.last
        }
        syncMenuSelectionRings()
        return highlightedButtonIndex.map { buttons[$0] }
    }

    @discardableResult
    public func highlightFirstEnabledButton() -> QuickActionIconButton? {
        guard let firstIdx = buttons.firstIndex(where: \.isEnabled) else {
            highlightedButtonIndex = nil
            syncMenuSelectionRings()
            return nil
        }
        isMenuHighlighted = true
        highlightedButtonIndex = firstIdx
        syncMenuSelectionRings()
        return buttons[firstIdx]
    }

    @discardableResult
    public func highlightLastEnabledButton() -> QuickActionIconButton? {
        guard let lastIdx = buttons.lastIndex(where: \.isEnabled) else {
            highlightedButtonIndex = nil
            syncMenuSelectionRings()
            return nil
        }
        isMenuHighlighted = true
        highlightedButtonIndex = lastIdx
        syncMenuSelectionRings()
        return buttons[lastIdx]
    }

    @discardableResult
    public func activateMenuHighlightedButton() -> Bool {
        guard let idx = highlightedButtonIndex,
            buttons.indices.contains(idx),
            buttons[idx].isEnabled
        else {
            return false
        }
        let button = buttons[idx]
        endMenuKeyboardTracking()
        button.performClick(nil)
        return true
    }

    @discardableResult
    public func handleMenuKeyDown(_ event: NSEvent) -> Bool {
        let activeHighlight = isMenuHighlighted || (enclosingMenuItem?.isHighlighted == true)
        guard activeHighlight else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods.isEmpty else { return false }

        switch event.keyCode {
        case 123:
            _ = moveMenuHighlight(delta: -1)
            return true
        case 124:
            _ = moveMenuHighlight(delta: 1)
            return true
        case 115:
            _ = highlightFirstEnabledButton()
            return true
        case 119:
            _ = highlightLastEnabledButton()
            return true
        case 49, 36, 76:
            if highlightedButtonIndex == nil {
                setMenuHighlighted(true)
            }
            return activateMenuHighlightedButton()
        default:
            return false
        }
    }

    private func syncMenuSelectionRings() {
        for (idx, button) in buttons.enumerated() {
            button.isMenuKeyboardSelected = isMenuHighlighted && highlightedButtonIndex == idx && button.isEnabled
        }
    }
}

/// Lightweight borderless floating `NSPanel` displaying up to six pinned Quick Actions
/// anchored directly above or below the active file selection.
@MainActor
public final class QuickActionsBarPanel: NSPanel, TextScaleResponsive {

    public static let anchorGap: CGFloat = 6
    public static let screenMargin: CGFloat = 8

    public private(set) var stripView: QuickActionsStripView
    private let surfaceView = NSVisualEffectView(frame: .zero)
    private let borderLayer = CALayer()

    private var onSelectAction: ((ResolvedPinnedQuickAction) -> Void)?
    private var onDismiss: (() -> Void)?
    private weak var hostWindow: NSWindow?
    private weak var previousFirstResponder: NSResponder?
    private var lastAnchorRect: NSRect?
    nonisolated(unsafe) private var localEventMonitor: Any?
    nonisolated(unsafe) private var globalEventMonitor: Any?
    nonisolated(unsafe) private var windowObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appObserver: NSObjectProtocol?

    public var savedPreviousFirstResponderForTesting: NSResponder? {
        previousFirstResponder
    }

    public init() {
        self.stripView = QuickActionsStripView(actions: [], showNumberHintInTooltip: true)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]

        let panelLabel = GotooL10n.text("menu.file.showQuickActionsBar", defaultValue: "Quick Actions Bar")
        setAccessibilityLabel(panelLabel)

        surfaceView.material = .popover
        surfaceView.blendingMode = .behindWindow
        surfaceView.state = .active
        surfaceView.wantsLayer = true
        surfaceView.layer?.cornerRadius = DesignTokens.radiusCard
        surfaceView.layer?.masksToBounds = true
        surfaceView.setAccessibilityElement(false)
        surfaceView.setAccessibilityRole(.group)
        surfaceView.setAccessibilityLabel(panelLabel)

        borderLayer.cornerRadius = DesignTokens.radiusCard
        borderLayer.backgroundColor = NSColor.clear.cgColor
        surfaceView.layer?.addSublayer(borderLayer)

        surfaceView.addSubview(stripView)
        contentView = surfaceView
        applyTheme()
    }

    deinit {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
        }
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
        if let appObserver {
            NotificationCenter.default.removeObserver(appObserver)
        }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    /// Computes a clamped screen frame anchored directly above `anchorRect` (or below if clipped at top).
    public static func computePanelFrame(
        panelSize: NSSize,
        anchorRect: NSRect,
        visibleFrame: NSRect,
        gap: CGFloat = QuickActionsBarPanel.anchorGap
    ) -> NSRect {
        let insetFrame = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let idealX = round(anchorRect.midX - panelSize.width * 0.5)
        let clampedX = max(insetFrame.minX, min(insetFrame.maxX - panelSize.width, idealX))

        let aboveY = round(anchorRect.maxY + gap)
        let belowY = round(anchorRect.minY - gap - panelSize.height)

        let chosenY: CGFloat
        if aboveY + panelSize.height <= insetFrame.maxY {
            chosenY = aboveY
        } else if belowY >= insetFrame.minY {
            chosenY = belowY
        } else {
            chosenY = max(insetFrame.minY, min(insetFrame.maxY - panelSize.height, aboveY))
        }

        return NSRect(origin: NSPoint(x: clampedX, y: chosenY), size: panelSize)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        appearance = theme.appearance
        surfaceView.appearance = theme.appearance
        borderLayer.borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        borderLayer.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
        stripView.buttons.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        stripView.applyTextScale()
        let panelSize = stripView.intrinsicContentSize
        guard panelSize.width > 0, panelSize.height > 0 else { return }

        if let anchorRect = lastAnchorRect {
            let screenFrame = resolvedScreenFrame(for: anchorRect, hostWindow: hostWindow)
            let targetFrame = Self.computePanelFrame(
                panelSize: panelSize,
                anchorRect: anchorRect,
                visibleFrame: screenFrame
            )
            setFrame(targetFrame, display: isVisible)
        } else {
            setContentSize(panelSize)
        }
        surfaceView.frame = NSRect(origin: .zero, size: frame.size)
        stripView.frame = surfaceView.bounds
        borderLayer.frame = surfaceView.bounds
        stripView.layoutSubtreeIfNeeded()
    }

    public func present(
        actions: [ResolvedPinnedQuickAction],
        anchorRect: NSRect,
        relativeTo hostWindow: NSWindow?,
        onSelect: @escaping (ResolvedPinnedQuickAction) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        let capped = Array(actions.prefix(UserSettings.maxPinnedQuickActions))
        guard !capped.isEmpty else {
            dismiss(restoreHostFocus: false)
            return
        }

        removeMonitorsAndObservers()
        let resolvedHost = (hostWindow !== self) ? hostWindow : nil
        self.hostWindow = resolvedHost
        self.previousFirstResponder = Self.normalizedResponder(resolvedHost?.firstResponder, in: resolvedHost)
        self.lastAnchorRect = anchorRect
        self.onSelectAction = onSelect
        self.onDismiss = onDismiss

        stripView.onSelectAction = { [weak self] selected in
            guard let self else { return }
            let handler = self.onSelectAction
            self.dismiss(restoreHostFocus: true)
            handler?(selected)
        }
        stripView.configure(actions: capped)
        applyTheme()
        applyTextScale()

        let enabledButtons = stripView.enabledButtons
        GotooKeyViewLoop.rebuild(
            in: self,
            orderedRoots: [stripView],
            preferredInitialFirstResponder: enabledButtons.first
        )

        installMonitorsAndObservers(for: resolvedHost)
        makeKeyAndOrderFront(nil)
        if let firstButton = enabledButtons.first {
            _ = makeFirstResponder(firstButton)
        }
    }

    public func dismiss(restoreHostFocus: Bool = false) {
        let wasVisible = isVisible
        let targetWindow = restoreHostFocus ? hostWindow : nil
        let targetResponder = restoreHostFocus ? previousFirstResponder : nil

        removeMonitorsAndObservers()
        let dismissCallback = onDismiss
        onSelectAction = nil
        onDismiss = nil
        hostWindow = nil
        previousFirstResponder = nil
        lastAnchorRect = nil

        if wasVisible {
            orderOut(nil)
        }

        if let targetWindow, targetWindow !== self {
            if targetWindow.isVisible, NSApp?.isActive == true, !targetWindow.isKeyWindow {
                targetWindow.makeKey()
            }
            if let targetResponder, Self.canRestoreFocus(to: targetResponder, in: targetWindow) {
                _ = targetWindow.makeFirstResponder(targetResponder)
            }
        }

        if wasVisible {
            dismissCallback?()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        dismiss(restoreHostFocus: true)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53 && mods.isEmpty {
            dismiss(restoreHostFocus: true)
            return
        }
        if mods.isEmpty {
            switch event.keyCode {
            case 123:
                moveFocus(delta: -1)
                return
            case 124:
                moveFocus(delta: 1)
                return
            case 115:
                focusFirstEnabledButton()
                return
            case 119:
                focusLastEnabledButton()
                return
            case 48:
                moveFocus(delta: 1)
                return
            default:
                break
            }
        } else if mods == [.shift], event.keyCode == 48 {
            moveFocus(delta: -1)
            return
        }
        if mods.intersection([.command, .control, .option]).isEmpty,
            let chars = event.charactersIgnoringModifiers,
            chars.count == 1,
            let digit = Int(chars),
            digit >= 1,
            digit <= stripView.buttons.count
        {
            let button = stripView.buttons[digit - 1]
            if button.isEnabled {
                button.performClick(nil)
            }
            return
        }
        super.keyDown(with: event)
    }

    public override func resignKey() {
        super.resignKey()
        dismiss(restoreHostFocus: false)
    }

    private func moveFocus(delta: Int) {
        let enabled = stripView.enabledButtons
        guard !enabled.isEmpty else { return }
        if let current = firstResponder as? QuickActionIconButton,
            let idx = enabled.firstIndex(where: { $0 === current })
        {
            let nextIdx = (idx + delta % enabled.count + enabled.count) % enabled.count
            _ = makeFirstResponder(enabled[nextIdx])
        } else if let fallback = delta >= 0 ? enabled.first : enabled.last {
            _ = makeFirstResponder(fallback)
        }
    }

    private func focusFirstEnabledButton() {
        if let first = stripView.enabledButtons.first {
            _ = makeFirstResponder(first)
        }
    }

    private func focusLastEnabledButton() {
        if let last = stripView.enabledButtons.last {
            _ = makeFirstResponder(last)
        }
    }

    private func resolvedScreenFrame(for anchorRect: NSRect, hostWindow: NSWindow?) -> NSRect {
        hostWindow?.screen?.visibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private static func normalizedResponder(_ responder: NSResponder?, in window: NSWindow?) -> NSResponder? {
        guard let responder else { return nil }
        if let textView = responder as? NSTextView,
            textView.isFieldEditor,
            let delegate = textView.delegate as? NSResponder
        {
            return delegate
        }
        if let view = responder as? NSView, view.window !== window {
            return nil
        }
        return responder
    }

    private static func canRestoreFocus(to responder: NSResponder, in hostWindow: NSWindow) -> Bool {
        if responder === hostWindow {
            return true
        }
        if let view = responder as? NSView {
            return view.window === hostWindow && !view.isHiddenOrHasHiddenAncestor
        }
        return true
    }

    private func installMonitorsAndObservers(for hostWindow: NSWindow?) {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.type == .scrollWheel {
                self.dismiss(restoreHostFocus: false)
                return event
            }
            if event.window !== self {
                self.dismiss(restoreHostFocus: false)
            }
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss(restoreHostFocus: false)
            }
        }

        if let hostWindow {
            windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignMainNotification,
                object: hostWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismiss(restoreHostFocus: false)
                }
            }
        }

        appObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss(restoreHostFocus: false)
            }
        }
    }

    private func removeMonitorsAndObservers() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        if let appObserver {
            NotificationCenter.default.removeObserver(appObserver)
            self.appObserver = nil
        }
    }
}
