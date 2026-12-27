import AppKit
import Foundation

/// Optically centered icon button used in both `QuickActionsBarPanel` and the
/// top Quick Actions strip inside `FileContextMenu`.
@MainActor
public final class QuickActionIconButton: NSControl {

    public let actionModel: ResolvedPinnedQuickAction
    public let slotIndex: Int
    public var onActivate: ((ResolvedPinnedQuickAction) -> Void)?

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public static let defaultSize = NSSize(width: 30, height: 30)
    public static let defaultSymbolPointSize: CGFloat = 13.5

    public init(action: ResolvedPinnedQuickAction, slotIndex: Int, showNumberHintInTooltip: Bool = false) {
        self.actionModel = action
        self.slotIndex = slotIndex
        super.init(frame: NSRect(origin: .zero, size: Self.defaultSize))
        wantsLayer = true
        isEnabled = action.isEnabled
        setAccessibilityRole(.button)
        setAccessibilityLabel(action.title)
        updateTooltip(showNumberHint: showNumberHintInTooltip)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        Self.defaultSize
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

    public override func performClick(_ sender: Any?) {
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
        } else if isHovered {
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

        // Guardrail: 0.5pt hairline border in default contrast mode; 1.0pt only in increased contrast.
        let borderWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        let borderColor: NSColor
        if isHovered || isPressed {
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
        } else if actionModel.isDestructive && (isHovered || isPressed) {
            iconTint = theme.danger
        } else if isHovered || isPressed {
            iconTint = theme.inkPrimary
        } else {
            iconTint = theme.inkSecondary
        }

        GotooSymbolMetrics.drawCenteredSymbol(
            actionModel.symbolName,
            pointSize: Self.defaultSymbolPointSize,
            weight: .medium,
            tint: iconTint,
            in: bounds,
            accessibilityDescription: actionModel.title,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: isFlipped
        )
    }
}

/// Reusable horizontal strip of up to 6 pinned Quick Action icon buttons.
/// Shared between `QuickActionsBarPanel` and the top custom `NSMenuItem` of `FileContextMenu`.
@MainActor
public final class QuickActionsStripView: NSView {

    public private(set) var buttons: [QuickActionIconButton] = []
    public var onSelectAction: ((ResolvedPinnedQuickAction) -> Void)?

    public static let buttonSize = QuickActionIconButton.defaultSize
    public static let buttonSpacing: CGFloat = 6
    public static let horizontalPadding: CGFloat = 10
    public static let verticalPadding: CGFloat = 6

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
        configure(actions: actions)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func configure(actions: [ResolvedPinnedQuickAction]) {
        for btn in buttons {
            btn.removeFromSuperview()
        }
        buttons.removeAll()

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
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    public override var intrinsicContentSize: NSSize {
        let count = CGFloat(buttons.count)
        guard count > 0 else { return .zero }
        let width =
            Self.horizontalPadding * 2
            + count * Self.buttonSize.width
            + max(0, count - 1) * Self.buttonSpacing
        let height = Self.verticalPadding * 2 + Self.buttonSize.height
        return NSSize(width: width, height: height)
    }

    public override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let totalButtonsW =
            CGFloat(buttons.count) * Self.buttonSize.width
            + CGFloat(max(0, buttons.count - 1)) * Self.buttonSpacing
        var x = floor((bounds.width - totalButtonsW) * 0.5)
        let y = floor((bounds.height - Self.buttonSize.height) * 0.5)
        for button in buttons {
            button.frame = NSRect(x: x, y: y, width: Self.buttonSize.width, height: Self.buttonSize.height)
            x += Self.buttonSize.width + Self.buttonSpacing
        }
    }
}

/// Lightweight borderless floating `NSPanel` displaying up to six pinned Quick Actions
/// anchored directly above or below the active file selection.
@MainActor
public final class QuickActionsBarPanel: NSPanel {

    public static let anchorGap: CGFloat = 6
    public static let screenMargin: CGFloat = 8

    public private(set) var stripView: QuickActionsStripView
    private let surfaceView = NSVisualEffectView(frame: .zero)
    private let borderLayer = CALayer()

    private var onSelectAction: ((ResolvedPinnedQuickAction) -> Void)?
    private var onDismiss: (() -> Void)?
    private weak var hostWindow: NSWindow?
    nonisolated(unsafe) private var localEventMonitor: Any?
    nonisolated(unsafe) private var globalEventMonitor: Any?
    nonisolated(unsafe) private var windowObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appObserver: NSObjectProtocol?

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

        surfaceView.material = .popover
        surfaceView.blendingMode = .behindWindow
        surfaceView.state = .active
        surfaceView.wantsLayer = true
        surfaceView.layer?.cornerRadius = DesignTokens.radiusCard
        surfaceView.layer?.masksToBounds = true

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

    public func present(
        actions: [ResolvedPinnedQuickAction],
        anchorRect: NSRect,
        relativeTo hostWindow: NSWindow?,
        onSelect: @escaping (ResolvedPinnedQuickAction) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        let capped = Array(actions.prefix(UserSettings.maxPinnedQuickActions))
        guard !capped.isEmpty else {
            dismiss()
            return
        }

        removeMonitorsAndObservers()
        self.hostWindow = hostWindow
        self.onSelectAction = onSelect
        self.onDismiss = onDismiss

        stripView.onSelectAction = { [weak self] selected in
            guard let self else { return }
            let handler = self.onSelectAction
            self.dismiss()
            handler?(selected)
        }
        stripView.configure(actions: capped)
        applyTheme()

        let panelSize = stripView.intrinsicContentSize
        let screenFrame =
            hostWindow?.screen?.visibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let targetFrame = Self.computePanelFrame(
            panelSize: panelSize,
            anchorRect: anchorRect,
            visibleFrame: screenFrame
        )

        setFrame(targetFrame, display: false)
        surfaceView.frame = NSRect(origin: .zero, size: targetFrame.size)
        stripView.frame = surfaceView.bounds
        borderLayer.frame = surfaceView.bounds

        installMonitorsAndObservers(for: hostWindow)
        makeKeyAndOrderFront(nil)
    }

    public func dismiss() {
        let wasVisible = isVisible
        removeMonitorsAndObservers()
        if wasVisible {
            orderOut(nil)
        }
        let dismissCallback = onDismiss
        onSelectAction = nil
        onDismiss = nil
        hostWindow = nil
        if wasVisible {
            dismissCallback?()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            dismiss()
            return
        }
        if let chars = event.charactersIgnoringModifiers, chars.count == 1, let digit = Int(chars), digit >= 1, digit <= stripView.buttons.count {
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
        dismiss()
    }

    private func installMonitorsAndObservers(for hostWindow: NSWindow?) {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.type == .scrollWheel {
                self.dismiss()
                return event
            }
            if event.window !== self {
                self.dismiss()
            }
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }

        if let hostWindow {
            windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignMainNotification,
                object: hostWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismiss()
                }
            }
        }

        appObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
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
