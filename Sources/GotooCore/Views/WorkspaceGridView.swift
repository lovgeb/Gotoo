import AppKit
import GotooAI
import QuartzCore

/// 单个窗格顶部居中拖拽把手（鼠标移至分栏窗格顶部浮现短横条，悬停横条加宽并切换抓手光标，拖动可调整分栏/拆分/新窗口）。
@MainActor
public final class PaneTopDragHandleView: NSView {
    public static let compactPillSize = NSSize(width: 28, height: 4)
    public static let expandedPillSize = NSSize(width: 52, height: 4.5)
    public static let draggingPillSize = NSSize(width: 56, height: 5)
    private static let hiddenPillSize = NSSize(width: 22, height: 3.5)
    private static let pillCenterYOffsetFromTop: CGFloat = 6.5

    public var onActivatePane: (() -> Void)?
    public var onBeginDrag: ((NSPoint, NSPoint) -> Void)?
    public var onUpdateDrag: ((NSPoint) -> Void)?
    public var onEndDrag: ((NSPoint) -> Void)?

    public private(set) var isEnabled: Bool = false
    public private(set) var isPaneTopHovered: Bool = false
    public private(set) var isHandleHovered: Bool = false
    public private(set) var isDragging: Bool = false
    private var isPressed: Bool = false
    private var mouseDownWindowPoint: NSPoint?
    private var didBeginDrag: Bool = false
    private let pillLayer = CALayer()
    private var handleTrackingArea: NSTrackingArea?
    private var currentPillRect: NSRect = .zero

    internal var isPillVisibleForTesting: Bool {
        isEnabled && !isHidden && pillLayer.opacity > 0.01
    }

    internal var isPillExpandedForTesting: Bool {
        isEnabled && (isHandleHovered || isDragging)
    }

    internal var pillRectForTesting: NSRect {
        currentPillRect
    }

    public override var isFlipped: Bool { false }

    public var handleHitRect: NSRect {
        let w = min(68, bounds.width)
        let h = min(16, bounds.height)
        return NSRect(
            x: floor((bounds.width - w) * 0.5),
            y: max(0, bounds.height - h),
            width: w,
            height: h
        )
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        isHidden = true
        layer?.masksToBounds = false

        pillLayer.opacity = 0
        pillLayer.cornerRadius = Self.compactPillSize.height * 0.5
        layer?.addSublayer(pillLayer)

        toolTip = "拖动调整窗格位置"
        setAccessibilityElement(true)
        setAccessibilityRole(.handle)
        setAccessibilityLabel("拖动调整窗格位置")
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled, !isHidden, bounds.width > 8, bounds.height > 8 else { return nil }
        let local = superview != nil ? convert(point, from: superview) : point
        return handleHitRect.contains(local) ? self : nil
    }

    public override func layout() {
        super.layout()
        updateTrackingAreas()
        updatePillAppearance(animated: false)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = handleTrackingArea {
            removeTrackingArea(existing)
            handleTrackingArea = nil
        }
        guard isEnabled, !isHidden, handleHitRect.width > 4, handleHitRect.height > 4 else { return }
        let area = NSTrackingArea(
            rect: handleHitRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        handleTrackingArea = area
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled, !isHidden, handleHitRect.width > 4, handleHitRect.height > 4 else { return }
        let cursor: NSCursor = (isDragging || isPressed) ? .closedHand : .openHand
        addCursorRect(handleHitRect, cursor: cursor)
    }

    public override func cursorUpdate(with event: NSEvent) {
        if isEnabled, !isHidden {
            let local = convert(event.locationInWindow, from: nil)
            if handleHitRect.contains(local) || isDragging || isPressed {
                ((isDragging || isPressed) ? NSCursor.closedHand : NSCursor.openHand).set()
                return
            }
        }
        super.cursorUpdate(with: event)
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        isHandleHovered = true
        updatePillAppearance(animated: true)
        (isDragging || isPressed ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        let inside = handleHitRect.contains(local)
        if inside != isHandleHovered {
            isHandleHovered = inside
            updatePillAppearance(animated: true)
        }
        if inside {
            (isDragging || isPressed ? NSCursor.closedHand : NSCursor.openHand).set()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard !isPressed && !isDragging else { return }
        if isHandleHovered {
            isHandleHovered = false
            updatePillAppearance(animated: true)
        }
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        onActivatePane?()
        isPressed = true
        didBeginDrag = false
        mouseDownWindowPoint = event.locationInWindow
        NSCursor.closedHand.set()
        window?.invalidateCursorRects(for: self)
        updatePillAppearance(animated: true)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isPressed, let startWinPt = mouseDownWindowPoint else {
            super.mouseDragged(with: event)
            return
        }
        NSCursor.closedHand.set()
        let curWinPt = event.locationInWindow
        let screenPt = window?.convertPoint(toScreen: curWinPt) ?? NSEvent.mouseLocation

        if !didBeginDrag {
            let dx = curWinPt.x - startWinPt.x
            let dy = curWinPt.y - startWinPt.y
            if hypot(dx, dy) >= TabDragGeometry.dragThreshold {
                didBeginDrag = true
                isDragging = true
                updatePillAppearance(animated: true)
                onBeginDrag?(curWinPt, screenPt)
            }
        } else {
            onUpdateDrag?(screenPt)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard isPressed || isDragging else {
            super.mouseUp(with: event)
            return
        }
        let wasDragging = didBeginDrag
        let curWinPt = event.locationInWindow
        let screenPt = window?.convertPoint(toScreen: curWinPt) ?? NSEvent.mouseLocation

        isPressed = false
        didBeginDrag = false
        isDragging = false
        mouseDownWindowPoint = nil

        if wasDragging {
            onEndDrag?(screenPt)
        }

        syncHoverFromWindowPointer()
        window?.invalidateCursorRects(for: self)
        if isHandleHovered && isEnabled {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        updatePillAppearance(animated: true)
    }

    public func setEnabled(_ enabled: Bool) {
        let changed = (isEnabled != enabled)
        isEnabled = enabled
        isHidden = !enabled
        if !enabled {
            isPaneTopHovered = false
            isHandleHovered = false
            isPressed = false
            isDragging = false
            didBeginDrag = false
            mouseDownWindowPoint = nil
        }
        if changed {
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
        }
        updatePillAppearance(animated: false)
    }

    public func setPaneTopHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        guard isPaneTopHovered != effective else { return }
        isPaneTopHovered = effective
        if !effective && !isPressed && !isDragging {
            isHandleHovered = false
        }
        updatePillAppearance(animated: true)
    }

    public func applyTheme() {
        updatePillAppearance(animated: false)
    }

    public func resetDragState() {
        isPressed = false
        didBeginDrag = false
        isDragging = false
        mouseDownWindowPoint = nil
        syncHoverFromWindowPointer()
        window?.invalidateCursorRects(for: self)
        if isHandleHovered && isEnabled {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        updatePillAppearance(animated: true)
    }

    internal func setPaneTopHoveredForTesting(_ hovered: Bool) {
        setPaneTopHovered(hovered)
    }

    internal func setHandleHoveredForTesting(_ hovered: Bool) {
        let effective = hovered && isEnabled
        isHandleHovered = effective
        if effective {
            isPaneTopHovered = true
        }
        updatePillAppearance(animated: false)
    }

    private func syncHoverFromWindowPointer() {
        guard isEnabled, let window else {
            isHandleHovered = false
            return
        }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        isHandleHovered = handleHitRect.contains(local)
    }

    private func updatePillAppearance(animated: Bool) {
        let visible = isEnabled && !isHidden && (isPaneTopHovered || isHandleHovered || isDragging)
        let targetSize: NSSize
        let theme = AppState.shared.resolvedTheme
        let targetColor: NSColor
        if !visible {
            targetSize = Self.hiddenPillSize
            targetColor = theme.isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.20)
        } else if isDragging {
            targetSize = Self.draggingPillSize
            targetColor = theme.accent.withAlphaComponent(0.88)
        } else if isHandleHovered {
            targetSize = Self.expandedPillSize
            targetColor = theme.isDark ? NSColor.white.withAlphaComponent(0.56) : NSColor.black.withAlphaComponent(0.44)
        } else {
            targetSize = Self.compactPillSize
            targetColor = theme.isDark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.22)
        }

        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let x = align(bounds.midX - targetSize.width * 0.5)
        let centerY = bounds.height - Self.pillCenterYOffsetFromTop
        let y = align(centerY - targetSize.height * 0.5)
        let targetFrame = NSRect(x: x, y: y, width: targetSize.width, height: targetSize.height)
        currentPillRect = targetFrame

        let duration: CFTimeInterval
        if !animated || AppState.isRunningUnitTests || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            duration = 0
        } else {
            duration = 0.15
        }

        CATransaction.begin()
        CATransaction.setDisableActions(duration <= 0)
        CATransaction.setAnimationDuration(duration)
        pillLayer.frame = targetFrame
        pillLayer.cornerRadius = targetSize.height * 0.5
        pillLayer.backgroundColor = targetColor.cgColor
        pillLayer.opacity = visible ? 1 : 0
        CATransaction.commit()
    }
}

/// 单个分栏窗格右上角轻量悬停操作组（最大化/还原 + 关闭当前窗格）。
@MainActor
public final class PaneTopQuickActionsView: NSView {
    public enum HoveredButton: Equatable {
        case none
        case maximize
        case close
    }

    public var onToggleMaximize: (() -> Void)?
    public var onClosePane: (() -> Void)?

    public private(set) var isEnabled: Bool = false
    public private(set) var isMaximized: Bool = false
    public private(set) var isPaneTopHovered: Bool = false
    public private(set) var isSuppressedForDrag: Bool = false
    public private(set) var hoveredButton: HoveredButton = .none
    private var pressedButton: HoveredButton = .none
    private var trackingAreaRef: NSTrackingArea?

    public let maximizeHitRect = NSRect(x: 0, y: 0, width: 24, height: 24)
    public let closeHitRect = NSRect(x: 26, y: 0, width: 24, height: 24)

    public override var isFlipped: Bool { false }

    public var isVisibleForTesting: Bool {
        isEnabled && !isHidden && alphaValue > 0.01
    }

    private var shouldBeVisible: Bool {
        isEnabled && !isSuppressedForDrag && (isPaneTopHovered || hoveredButton != .none)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            hoveredButton = .none
            pressedButton = .none
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard shouldBeVisible, !isHidden, alphaValue > 0.01 else { return nil }
        let local = superview != nil ? convert(point, from: superview) : point
        return (maximizeHitRect.contains(local) || closeHitRect.contains(local)) ? self : nil
    }

    public override func layout() {
        super.layout()
        updateTrackingAreas()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        guard isEnabled, !isHidden, bounds.width > 4, bounds.height > 4 else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard shouldBeVisible else { return }
        addCursorRect(bounds, cursor: .arrow)
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        updateHoveredButton(at: local)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        updateHoveredButton(at: local)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if hoveredButton != .none {
            hoveredButton = .none
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
        updateVisibility(animated: true)
    }

    public override func mouseDown(with event: NSEvent) {
        guard shouldBeVisible else {
            super.mouseDown(with: event)
            return
        }
        GotooTooltipController.shared.hide(for: self)
        let local = convert(event.locationInWindow, from: nil)
        let hit = button(at: local)
        guard hit != .none else { return }
        pressedButton = hit
        hoveredButton = hit
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        guard pressedButton != .none else {
            super.mouseDragged(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let currentHit = button(at: local)
        let nextHover: HoveredButton = (currentHit == pressedButton) ? pressedButton : .none
        if hoveredButton != nextHover {
            hoveredButton = nextHover
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard pressedButton != .none else {
            super.mouseUp(with: event)
            return
        }
        let activePressed = pressedButton
        pressedButton = .none
        let local = convert(event.locationInWindow, from: nil)
        let releaseHit = button(at: local)
        updateHoveredButton(at: local)
        needsDisplay = true

        guard releaseHit == activePressed else { return }
        switch activePressed {
        case .maximize:
            onToggleMaximize?()
        case .close:
            onClosePane?()
        case .none:
            break
        }
    }

    public func configure(isEnabled: Bool, isMaximized: Bool) {
        let enabledChanged = (self.isEnabled != isEnabled)
        self.isEnabled = isEnabled
        self.isMaximized = isMaximized
        self.isHidden = !isEnabled
        if !isEnabled {
            isPaneTopHovered = false
            hoveredButton = .none
            pressedButton = .none
            GotooTooltipController.shared.hide(for: self)
        }
        if enabledChanged {
            updateTrackingAreas()
        }
        updateVisibility(animated: false)
        needsDisplay = true
    }

    public func setPaneTopHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        guard isPaneTopHovered != effective else { return }
        isPaneTopHovered = effective
        if !effective && hoveredButton == .none {
            GotooTooltipController.shared.scheduleHoverHide(for: self)
        }
        updateVisibility(animated: true)
    }

    public func setSuppressedForDrag(_ suppressed: Bool) {
        guard isSuppressedForDrag != suppressed else { return }
        isSuppressedForDrag = suppressed
        if suppressed {
            hoveredButton = .none
            pressedButton = .none
            GotooTooltipController.shared.hide(for: self)
        }
        updateVisibility(animated: false)
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public func refreshShortcutTooltips() {
        guard hoveredButton != .none else { return }
        scheduleTooltip(for: hoveredButton)
    }

    internal func setPaneTopHoveredForTesting(_ hovered: Bool) {
        setPaneTopHovered(hovered)
    }

    private func button(at point: NSPoint) -> HoveredButton {
        if closeHitRect.contains(point) { return .close }
        if maximizeHitRect.contains(point) { return .maximize }
        return .none
    }

    private func updateHoveredButton(at local: NSPoint) {
        let next = button(at: local)
        if next != hoveredButton {
            hoveredButton = next
            needsDisplay = true
            if next == .none {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            } else {
                scheduleTooltip(for: next)
            }
        }
        updateVisibility(animated: true)
    }

    private func scheduleTooltip(for button: HoveredButton) {
        switch button {
        case .maximize:
            GotooTooltipController.shared.schedule(
                text: GotooTooltipController.tooltipText(isMaximized ? "还原窗格" : "最大化窗格", action: .maximizePane),
                for: self,
                anchorRect: maximizeHitRect
            )
        case .close:
            GotooTooltipController.shared.schedule(
                text: GotooTooltipController.tooltipText("关闭当前窗格", action: .closeTab),
                for: self,
                anchorRect: closeHitRect
            )
        case .none:
            break
        }
    }

    private func updateVisibility(animated: Bool) {
        let visible = shouldBeVisible
        let targetAlpha: CGFloat = visible ? 1 : 0
        if !animated || AppState.isRunningUnitTests || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = targetAlpha
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                animator().alphaValue = targetAlpha
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isEnabled else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)

        let maxSymbol = isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        drawCircleButton(
            in: maximizeHitRect,
            symbol: maxSymbol,
            pointSize: 8.5,
            isHovered: hoveredButton == .maximize,
            isPressed: pressedButton == .maximize,
            isClose: false,
            accessibilityLabel: isMaximized ? "还原窗格" : "最大化窗格",
            theme: theme,
            scale: scale
        )
        drawCircleButton(
            in: closeHitRect,
            symbol: "xmark",
            pointSize: 8.5,
            isHovered: hoveredButton == .close,
            isPressed: pressedButton == .close,
            isClose: true,
            accessibilityLabel: "关闭当前窗格",
            theme: theme,
            scale: scale
        )
    }

    private func drawCircleButton(
        in hitRect: NSRect,
        symbol: String,
        pointSize: CGFloat,
        isHovered: Bool,
        isPressed: Bool,
        isClose: Bool,
        accessibilityLabel: String,
        theme: ResolvedTheme,
        scale: CGFloat
    ) {
        let visual = hitRect.insetBy(dx: 3, dy: 3)
        let circlePath = NSBezierPath(ovalIn: visual)
        let fillColor: NSColor
        let iconTint: NSColor
        let strokeColor: NSColor
        if isClose && (isHovered || isPressed) {
            fillColor = NSColor.systemRed.withAlphaComponent(isPressed ? 0.96 : 0.85)
            iconTint = .white
            strokeColor = NSColor.systemRed.withAlphaComponent(0.95)
        } else if isPressed {
            fillColor = theme.isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.18)
            iconTint = theme.inkPrimary
            strokeColor = theme.strokeStrong
        } else if isHovered {
            fillColor = theme.isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.13)
            iconTint = theme.inkPrimary
            strokeColor = theme.strokeStrong
        } else {
            fillColor = theme.isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)
            iconTint = theme.inkSecondary
            strokeColor = theme.hairline
        }
        fillColor.setFill()
        circlePath.fill()
        strokeColor.setStroke()
        circlePath.lineWidth = 0.75
        circlePath.stroke()

        GotooSymbolMetrics.drawCenteredSymbol(
            symbol,
            pointSize: pointSize,
            weight: .semibold,
            tint: iconTint,
            in: visual,
            accessibilityDescription: accessibilityLabel,
            backingScale: scale,
            isFlipped: isFlipped
        )
    }

    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityChildren() -> [Any]? {
        guard isEnabled, !isHidden else { return [] }
        return [
            GotooAccessibilityProxyElement(
                hostView: self,
                role: .button,
                localFrame: { [weak self] in self?.maximizeHitRect ?? .zero },
                label: { [weak self] in (self?.isMaximized == true) ? "还原窗格" : "最大化窗格" },
                help: { [weak self] in
                    GotooTooltipController.tooltipText((self?.isMaximized == true) ? "还原窗格" : "最大化窗格", action: .maximizePane)
                },
                isEnabled: { [weak self] in self?.isEnabled == true },
                onPress: { [weak self] in
                    guard let self, self.isEnabled else { return false }
                    self.onToggleMaximize?()
                    return true
                }
            ),
            GotooAccessibilityProxyElement(
                hostView: self,
                role: .button,
                localFrame: { [weak self] in self?.closeHitRect ?? .zero },
                label: { "关闭当前窗格" },
                help: { GotooTooltipController.tooltipText("关闭当前窗格", action: .closeTab) },
                isEnabled: { [weak self] in self?.isEnabled == true },
                onPress: { [weak self] in
                    guard let self, self.isEnabled else { return false }
                    self.onClosePane?()
                    return true
                }
            ),
        ]
    }
}

/// 单个文件浏览窗格：激活指示条 + 窗格微顶栏 + 全视图 FileBrowserView + 目录监听。
@MainActor
public final class PaneView: GotooFocusableView {

    public let paneID: UUID

    public var onActivated: ((UUID) -> Void)?
    public var onNavigate: ((UUID, URL) -> Void)?
    public var onBack: ((UUID) -> Void)?
    public var onForward: ((UUID) -> Void)?
    public var onUp: ((UUID) -> Void)?
    public var onViewModeChanged: ((UUID, ViewMode) -> Void)?
    public var onOpenEntry: ((UUID, FileEntry) -> Void)?
    public var onOpenSelectedEntries: ((UUID, [FileEntry]) -> Void)?
    public var onSelectionChanged: ((UUID, [FileEntry]) -> Void)?
    public var onSortChanged: ((UUID, SortKey) -> Void)?
    public var onInlineRename: ((UUID, FileEntry, String) -> Void)?
    public var onInlineRenameInColumn: ((UUID, FileEntry, String, Int) -> Void)?
    public var onRenameRequested: ((UUID) -> Void)?
    public var onRequestBatchRename: ((UUID) -> Void)?
    public var onCancelOrClearSelection: ((UUID) -> Void)?
    public var onQuickLook: ((UUID) -> Void)?
    public var onDeleteRequested: ((UUID) -> Void)?
    public var onDropURLs: ((UUID, [URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: ((UUID, [FileEntry]) -> NSMenu)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onClosePane: ((UUID) -> Void)?
    public var onRequestSplitLayoutMenu: ((UUID) -> NSMenu?)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?
    public var onRetryLoad: ((UUID) -> Void)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onSearchFilterQueryChanged: ((UUID, String) -> Void)?
    public var onSearchFilterScopeChanged: ((UUID, SearchScope) -> Void)?
    public var onSearchFilterMatchContentChanged: ((UUID, Bool) -> Void)?
    public var onSaveSmartFolderRequested: ((UUID) -> Void)?
    public var onRetryRemoteLoad: ((UUID) -> Void)?
    public var onReconnectRemote: ((UUID) -> Void)?
    public var onLoadStateAction: ((UUID, PaneLoadAction) -> Void)?
    public var onBeginPaneDrag: ((UUID, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneDrag: ((NSPoint) -> Void)?
    public var onEndPaneDrag: ((NSPoint) -> Void)?
    public var onCancelPaneDrag: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public let header = PaneHeaderBar(frame: .zero)
    public let browserView = FileBrowserView(frame: .zero)
    public let topDragHandle = PaneTopDragHandleView(frame: .zero)
    public let topQuickActions = PaneTopQuickActionsView(frame: .zero)
    private let shadowHost = NSView(frame: .zero)
    private let cardContainer = NSView(frame: .zero)
    private let inactiveOverlay = BackgroundView(frame: .zero)
    private let innerRimLayer = CALayer()
    private let glowBorderLayer = CALayer()
    private let watcher = DirectoryWatcher()

    private var headerVisible = false
    private var isActivePane = true
    private var isMaximizedPane = false
    private var isDragSourceDimmed = false
    private var topHoverTrackingArea: NSTrackingArea?
    private var firstResponderObservation: NSKeyValueObservation?
    public private(set) var locationColorHex: String?
    public private(set) var locationIndicationMode: LocationIndicationMode = .outline
    public private(set) var isExternalOrRemoteLocation: Bool = false

    internal var isDragSourceDimmedForTesting: Bool { isDragSourceDimmed }

    public init(paneID: UUID) {
        self.paneID = paneID
        super.init(frame: .zero)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var focusRingCornerRadius: CGFloat { DesignTokens.paneCornerRadius }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            firstResponderObservation?.invalidate()
            firstResponderObservation = nil
            topDragHandle.setPaneTopHovered(false)
            topDragHandle.resetDragState()
            topQuickActions.setPaneTopHovered(false)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        guard let window else { return }
        firstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleWindowFirstResponderChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleWindowFirstResponderChanged()
                }
            }
        }
    }

    private func handleWindowFirstResponderChanged() {
        guard let responder = window?.firstResponder as? NSView else { return }
        if responder === self || responder.isDescendant(of: self) {
            if !isActivePane {
                onActivated?(paneID)
            }
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onActivated?(paneID)
        }
        return accepted
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        onActivated?(paneID)
        browserView.focusContentView()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerRadius = DesignTokens.paneCornerRadius

        shadowHost.wantsLayer = true
        shadowHost.layer?.masksToBounds = false
        shadowHost.layer?.cornerRadius = DesignTokens.paneCornerRadius

        cardContainer.wantsLayer = true
        cardContainer.layer?.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.layer?.masksToBounds = true

        inactiveOverlay.isHidden = true
        inactiveOverlay.ignoresHitTest = true
        inactiveOverlay.setAccessibilityElement(false)

        header.onBack = { [weak self] in
            guard let self else { return }; self.onBack?(self.paneID)
        }
        header.onForward = { [weak self] in
            guard let self else { return }; self.onForward?(self.paneID)
        }
        header.onUp = { [weak self] in
            guard let self else { return }; self.onUp?(self.paneID)
        }
        header.onCopyOther = { [weak self] in
            guard let self else { return }; self.onCopyToOtherPane?(self.paneID)
        }
        header.onMoveOther = { [weak self] in
            guard let self else { return }; self.onMoveToOtherPane?(self.paneID)
        }
        header.onToggleMaximize = { [weak self] in
            guard let self else { return }; self.onToggleMaximize?(self.paneID)
        }
        header.onClosePane = { [weak self] in
            guard let self else { return }; self.onClosePane?(self.paneID)
        }
        header.onRequestSplitLayoutMenu = { [weak self] in
            guard let self else { return nil }; return self.onRequestSplitLayoutMenu?(self.paneID)
        }
        header.onNavigate = { [weak self] url in
            guard let self else { return }; self.onNavigate?(self.paneID, url)
        }
        header.onActivatePane = { [weak self] in
            guard let self else { return }; self.onActivated?(self.paneID)
        }
        header.onPathEditingEnded = { [weak self] in self?.browserView.focusContentView() }

        browserView.onOpen = { [weak self] e in
            guard let self else { return }; self.onOpenEntry?(self.paneID, e)
        }
        browserView.onOpenSelectedEntries = { [weak self] ents in
            guard let self else { return }; self.onOpenSelectedEntries?(self.paneID, ents)
        }
        browserView.onSelectionChanged = { [weak self] sel in
            guard let self else { return }; self.onSelectionChanged?(self.paneID, sel)
        }
        browserView.onSortChanged = { [weak self] k in
            guard let self else { return }; self.onSortChanged?(self.paneID, k)
        }
        browserView.onInlineRename = { [weak self] e, n in
            guard let self else { return }; self.onInlineRename?(self.paneID, e, n)
        }
        browserView.onInlineRenameInColumn = { [weak self] e, n, depth in
            guard let self else { return }; self.onInlineRenameInColumn?(self.paneID, e, n, depth)
        }
        browserView.onRenameRequested = { [weak self] in
            guard let self else { return }; self.onRenameRequested?(self.paneID)
        }
        browserView.onRequestBatchRename = { [weak self] in
            guard let self else { return }; self.onRequestBatchRename?(self.paneID)
        }
        browserView.onCancelOrClearSelection = { [weak self] in
            guard let self else { return }; self.onCancelOrClearSelection?(self.paneID)
        }
        browserView.onQuickLook = { [weak self] in
            guard let self else { return }; self.onQuickLook?(self.paneID)
        }
        browserView.onGoUp = { [weak self] in
            guard let self else { return }; self.onUp?(self.paneID)
        }
        browserView.onDeleteRequested = { [weak self] in
            guard let self else { return }; self.onDeleteRequested?(self.paneID)
        }
        browserView.onDropURLs = { [weak self] u, d, c in
            guard let self else { return }; self.onDropURLs?(self.paneID, u, d, c)
        }
        browserView.onContextMenuRequested = { [weak self] t in
            guard let self else { return NSMenu() }; return self.onContextMenuRequested?(self.paneID, t) ?? NSMenu()
        }
        browserView.onFocused = { [weak self] in
            guard let self else { return }; self.onActivated?(self.paneID)
        }
        browserView.onOrganizeFolder = { [weak self] in
            guard let self else { return }; self.onOrganizeFolder?(self.paneID)
        }
        browserView.onDedupeFolder = { [weak self] in
            guard let self else { return }; self.onDedupeFolder?(self.paneID)
        }
        browserView.onStashEntries = { [weak self] ents in self?.onStashEntries?(ents) }
        browserView.onMaterializeCluster = { [weak self] cl, dir in
            guard let self else { return }
            self.onMaterializeCluster?(self.paneID, cl, dir)
        }
        browserView.onRequestSpatialRelations = { [weak self] entry, dir in
            guard let self else { return }
            self.onRequestSpatialRelations?(self.paneID, entry, dir)
        }
        browserView.onNavigateToSidebar = { [weak self] in
            guard let self else { return false }
            return self.onNavigateToSidebar?(self.paneID) ?? false
        }
        browserView.onRetryLoad = { [weak self] in
            guard let self else { return }
            self.onRetryLoad?(self.paneID)
        }
        browserView.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        browserView.onSearchFilterQueryChanged = { [weak self] q in
            guard let self else { return }
            self.onSearchFilterQueryChanged?(self.paneID, q)
        }
        browserView.onSearchFilterScopeChanged = { [weak self] scope in
            guard let self else { return }
            self.onSearchFilterScopeChanged?(self.paneID, scope)
        }
        browserView.onSearchFilterMatchContentChanged = { [weak self] matchContent in
            guard let self else { return }
            self.onSearchFilterMatchContentChanged?(self.paneID, matchContent)
        }
        browserView.onSaveSmartFolderRequested = { [weak self] in
            guard let self else { return }
            self.onSaveSmartFolderRequested?(self.paneID)
        }
        browserView.onRetryRemoteLoad = { [weak self] in
            guard let self else { return }
            self.onRetryRemoteLoad?(self.paneID)
        }
        browserView.onReconnectRemote = { [weak self] in
            guard let self else { return }
            self.onReconnectRemote?(self.paneID)
        }
        browserView.onLoadStateAction = { [weak self] action in
            guard let self else { return }
            self.onLoadStateAction?(self.paneID, action)
        }
        browserView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.onKeyViewLoopNeedsRebuild?()
        }

        watcher.onChange = { [weak self] in
            guard let self else { return }
            self.onDirectoryChangedExternally?(self.paneID)
        }

        topDragHandle.onActivatePane = { [weak self] in
            guard let self else { return }
            self.onActivated?(self.paneID)
        }
        topDragHandle.onBeginDrag = { [weak self] winPt, screenPt in
            guard let self else { return }
            self.onBeginPaneDrag?(self.paneID, winPt, screenPt)
        }
        topDragHandle.onUpdateDrag = { [weak self] screenPt in
            self?.onUpdatePaneDrag?(screenPt)
        }
        topDragHandle.onEndDrag = { [weak self] screenPt in
            self?.onEndPaneDrag?(screenPt)
        }

        topQuickActions.onToggleMaximize = { [weak self] in
            guard let self else { return }
            self.onActivated?(self.paneID)
            self.onToggleMaximize?(self.paneID)
        }
        topQuickActions.onClosePane = { [weak self] in
            guard let self else { return }
            self.onClosePane?(self.paneID)
        }

        addSubview(shadowHost)
        shadowHost.addSubview(cardContainer)
        cardContainer.addSubview(header)
        cardContainer.addSubview(browserView)
        cardContainer.addSubview(inactiveOverlay)
        cardContainer.addSubview(topDragHandle)
        cardContainer.addSubview(topQuickActions)

        innerRimLayer.cornerRadius = max(0, DesignTokens.paneCornerRadius - 0.75)
        innerRimLayer.borderWidth = 0.75
        cardContainer.layer?.addSublayer(innerRimLayer)

        glowBorderLayer.isHidden = true
        glowBorderLayer.borderWidth = 0
        glowBorderLayer.cornerRadius = max(0, DesignTokens.paneCornerRadius - 1)
        cardContainer.layer?.addSublayer(glowBorderLayer)
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowHost.frame = bounds
        cardContainer.frame = shadowHost.bounds
        let hh: CGFloat = headerVisible ? DesignTokens.scaledPaneHeaderHeight : 0
        header.isHidden = !headerVisible
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: hh)
        browserView.frame = NSRect(x: 0, y: hh, width: bounds.width, height: max(0, bounds.height - hh))
        inactiveOverlay.frame = bounds
        let handleW = min(88, max(48, cardContainer.bounds.width - 120))
        let handleH: CGFloat = 18
        topDragHandle.frame = NSRect(
            x: floor((cardContainer.bounds.width - handleW) * 0.5),
            y: max(0, cardContainer.bounds.height - handleH),
            width: handleW,
            height: handleH
        )
        topQuickActions.frame = NSRect(
            x: max(0, cardContainer.bounds.width - 56),
            y: max(0, cardContainer.bounds.height - 25),
            width: 50,
            height: 24
        )
        innerRimLayer.frame = cardContainer.bounds.insetBy(dx: 0.75, dy: 0.75)
        glowBorderLayer.frame = cardContainer.bounds.insetBy(dx: 1, dy: 1)
        let r = DesignTokens.paneCornerRadius
        let roundedPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        shadowHost.layer?.shadowPath = roundedPath
        layer?.shadowPath = roundedPath
        if !glowBorderLayer.isHidden {
            glowBorderLayer.shadowPath = CGPath(roundedRect: glowBorderLayer.bounds, cornerWidth: max(0, r - 1), cornerHeight: max(0, r - 1), transform: nil)
        }
        CATransaction.commit()
    }

    public func beginPathEditing() {
        headerVisible = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        header.beginPathEditing()
    }

    public func refreshShortcutTooltips() {
        header.refreshShortcutTooltips()
        topQuickActions.refreshShortcutTooltips()
    }

    public func configure(
        pane: PaneState,
        isActive: Bool,
        showHeader: Bool,
        isMultiPane: Bool,
        isMaximized: Bool,
        syncOn: Bool
    ) {
        self.isActivePane = isActive
        self.headerVisible = true

        let state = AppState.shared
        let cloudProvider = pane.activeCloudAccountID.flatMap { state.cloudAccount(id: $0)?.provider }
        let locationSymbol: String
        let displayPath: String?
        let editablePath: String
        if pane.activeCloudAccountID != nil {
            locationSymbol = cloudProvider?.symbolName ?? "icloud.fill"
            let crumbs = pane.cloudBreadcrumbs.map(\.name)
            displayPath = crumbs.isEmpty ? pane.currentURL.absoluteString : crumbs.joined(separator: " / ")
            editablePath = pane.currentURL.absoluteString
        } else if let sid = pane.activeServerID {
            locationSymbol = "server.rack"
            let server = state.settings.savedServers.first(where: { $0.id == sid })
            let serverTitle = (server?.name.isEmpty == false ? server!.name : nil)
            let remotePath = pane.remotePath ?? "/"
            displayPath = serverTitle.map { "\($0):\(remotePath)" } ?? remotePath
            editablePath = remotePath
        } else if let archiveURL = pane.activeArchiveURL {
            locationSymbol = "doc.zipper"
            let archiveName = archiveURL.lastPathComponent
            displayPath = pane.archiveInternalPath.isEmpty ? archiveName : "\(archiveName) / \(pane.archiveInternalPath)"
            editablePath = pane.currentURL.absoluteString
        } else {
            locationSymbol = "folder"
            displayPath = nil
            editablePath =
                pane.currentURL.isFileURL
                ? pane.currentURL.standardizedFileURL.path
                : pane.currentURL.absoluteString
        }

        let canUp: Bool
        if pane.activeCloudAccountID != nil {
            canUp = pane.cloudBreadcrumbs.count > 1
        } else if pane.activeServerID != nil {
            canUp = (pane.remotePath ?? "/") != "/"
        } else if pane.isBrowsingArchive {
            canUp = true
        } else {
            canUp = pane.currentURL.path != "/"
        }

        header.configure(
            url: pane.currentURL,
            canBack: pane.canGoBack,
            canForward: pane.canGoForward,
            isActive: isActive,
            isMultiPane: isMultiPane,
            isMaximized: isMaximized,
            syncOn: syncOn,
            hasSelection: !pane.selectedEntries.isEmpty,
            displayPath: displayPath,
            canUp: canUp,
            editablePath: editablePath,
            locationSymbol: locationSymbol,
            activeServerID: pane.activeServerID,
            isReadOnlyArchive: pane.isBrowsingArchive
        )
        isMultiPaneLayout = isMultiPane
        isMaximizedPane = isMaximized
        topDragHandle.setEnabled(isMultiPane && !isMaximized)
        topQuickActions.configure(isEnabled: isMultiPane, isMaximized: isMaximized)
        updateTrackingAreas()
        browserView.setActivePane(isActive)
        browserView.setMultiPane(isMultiPane)
        browserView.update(pane: pane)

        if !pane.isSearching && !pane.isBrowsingArchive && pane.currentURL.isFileURL && !pane.currentURL.path.isEmpty && pane.activeServerID == nil
            && pane.activeCloudAccountID == nil
        {
            watcher.watch(url: pane.currentURL)
        } else {
            watcher.stop()
        }

        let locKey = state.locationKey(forPane: pane)
        let colorHex = locKey.flatMap { state.locationColorHex(forLocationKey: $0) }
        updateLocationAppearance(
            colorHex: colorHex,
            mode: state.settings.locationIndicationMode,
            isExternalOrRemote: locKey != nil
        )

        applyActiveAppearance(isMultiPane: isMultiPane)
        needsLayout = true
    }

    public func updateLocationAppearance(
        colorHex: String?,
        mode: LocationIndicationMode,
        isExternalOrRemote: Bool
    ) {
        self.locationColorHex = colorHex
        self.locationIndicationMode = mode
        self.isExternalOrRemoteLocation = isExternalOrRemote

        header.updateLocationAppearance(colorHex: colorHex, isExternalOrRemote: isExternalOrRemote)
        applyLocationRingAppearance()
    }

    private func applyLocationRingAppearance() {
        let theme = AppState.shared.resolvedTheme
        let r = DesignTokens.paneCornerRadius
        let roundedPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        cardContainer.layer?.backgroundColor = theme.canvasBackground.cgColor
        innerRimLayer.borderColor = theme.paneInnerRim.cgColor
        shadowHost.layer?.shadowColor = theme.shadowColor.cgColor
        shadowHost.layer?.shadowOpacity = theme.paneShadowOpacity
        shadowHost.layer?.shadowRadius = 4.5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)
        shadowHost.layer?.shadowPath = roundedPath

        guard isExternalOrRemoteLocation, locationIndicationMode != .off else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0

            cardContainer.layer?.borderWidth = DesignTokens.strokeHairline
            cardContainer.layer?.borderColor = (theme.isDark ? theme.hairline.scalingAlpha(by: 0.75) : theme.hairline).cgColor
            glowBorderLayer.isHidden = true
            glowBorderLayer.borderWidth = 0
            glowBorderLayer.shadowOpacity = 0
            return
        }

        let baseColor = locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) } ?? theme.accent
        let borderAlpha: CGFloat = isActivePane ? 0.85 : 0.45

        switch locationIndicationMode {
        case .off:
            break
        case .outline:
            cardContainer.layer?.borderWidth = 0
            layer?.borderWidth = 1.5
            layer?.borderColor = baseColor.withAlphaComponent(borderAlpha).cgColor
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
            glowBorderLayer.isHidden = true
            glowBorderLayer.borderWidth = 0
            glowBorderLayer.shadowOpacity = 0
        case .softGlow:
            cardContainer.layer?.borderWidth = 0
            layer?.borderWidth = 1.5
            layer?.borderColor = baseColor.withAlphaComponent(isActivePane ? 0.92 : 0.50).cgColor
            layer?.shadowColor = baseColor.cgColor
            layer?.shadowOpacity = isActivePane ? 0.35 : 0.16
            layer?.shadowRadius = isActivePane ? 7.0 : 4.0
            layer?.shadowOffset = .zero
            layer?.shadowPath = roundedPath

            glowBorderLayer.isHidden = false
            glowBorderLayer.frame = cardContainer.bounds.insetBy(dx: 1, dy: 1)
            glowBorderLayer.borderWidth = 1.5
            glowBorderLayer.borderColor = baseColor.withAlphaComponent(isActivePane ? 0.30 : 0.14).cgColor
            glowBorderLayer.shadowColor = baseColor.cgColor
            glowBorderLayer.shadowOpacity = isActivePane ? 0.40 : 0.18
            glowBorderLayer.shadowRadius = isActivePane ? 7.0 : 3.5
            glowBorderLayer.shadowOffset = .zero
            glowBorderLayer.shadowPath = CGPath(roundedRect: glowBorderLayer.bounds, cornerWidth: max(0, r - 1), cornerHeight: max(0, r - 1), transform: nil)
        }
    }

    public func applyTheme(isMultiPane: Bool) {
        browserView.applyTheme()
        header.applyTheme()
        topDragHandle.applyTheme()
        topQuickActions.applyTheme()
        applyActiveAppearance(isMultiPane: isMultiPane)
        self.locationIndicationMode = AppState.shared.settings.locationIndicationMode
        applyLocationRingAppearance()
        needsLayout = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        header.setTypographyTier(tier)
        browserView.setTypographyTier(tier)
    }

    public func refreshWindowFocusState() {
        browserView.refreshWindowFocusState()
    }

    private var isMultiPaneLayout = false

    private func applyActiveAppearance(isMultiPane: Bool) {
        isMultiPaneLayout = isMultiPane
        applyLocationRingAppearance()
        let theme = AppState.shared.resolvedTheme
        if isMultiPane && !isActivePane {
            inactiveOverlay.isHidden = false
            inactiveOverlay.backgroundColor = theme.paneInactiveDim
        } else {
            inactiveOverlay.isHidden = true
        }
    }

    public func setDragSourceDimmed(_ dimmed: Bool) {
        isDragSourceDimmed = dimmed
        cardContainer.alphaValue = dimmed ? 0.55 : 1.0
        topQuickActions.setSuppressedForDrag(dimmed)
    }

    public func resetTopDragHandleAfterDrag() {
        topDragHandle.resetDragState()
        guard let window, isMultiPaneLayout else {
            topDragHandle.setPaneTopHovered(false)
            topQuickActions.setPaneTopHovered(false)
            return
        }
        let localPt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inTop = topHoverZoneRect.contains(localPt)
        topDragHandle.setPaneTopHovered(!isMaximizedPane && inTop)
        topQuickActions.setPaneTopHovered(inTop)
    }

    private var topHoverZoneRect: NSRect {
        let zoneH = min(56, bounds.height)
        return NSRect(x: 0, y: max(0, bounds.height - zoneH), width: bounds.width, height: zoneH)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = topHoverTrackingArea {
            removeTrackingArea(existing)
            topHoverTrackingArea = nil
        }
        guard isMultiPaneLayout, bounds.width > 40, bounds.height > 44 else {
            return
        }
        let area = NSTrackingArea(
            rect: topHoverZoneRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        topHoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === topHoverTrackingArea, isMultiPaneLayout {
            topDragHandle.setPaneTopHovered(!isMaximizedPane)
            topQuickActions.setPaneTopHovered(true)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isMultiPaneLayout else { return }
        let localPt = convert(event.locationInWindow, from: nil)
        let inside = topHoverZoneRect.contains(localPt)
        if inside || !topDragHandle.isDragging {
            topDragHandle.setPaneTopHovered(!isMaximizedPane && inside)
            topQuickActions.setPaneTopHovered(inside)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === topHoverTrackingArea, !topDragHandle.isDragging {
            topDragHandle.setPaneTopHovered(false)
            topQuickActions.setPaneTopHovered(false)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onActivated?(paneID)
        super.mouseDown(with: event)
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? {
        let statePrefix = isActivePane ? "当前活动窗格" : "非活动窗格"
        let displayPath = header.currentDisplayPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return displayPath.isEmpty ? statePrefix : "\(statePrefix)：\(displayPath)"
    }
    public override func accessibilityPerformPress() -> Bool {
        onActivated?(paneID)
        return true
    }
}

/// 中栏底部实时路径状态栏与多窗格控制条（支持点击或 ⌘L 原地编辑路径、Tab 补全、拖拽目录直达）。
@MainActor
public final class PaneHeaderBar: GotooFocusableView, NSTextFieldDelegate {

    public var onBack: (() -> Void)?
    public var onForward: (() -> Void)?
    public var onUp: (() -> Void)?
    public var onCopyOther: (() -> Void)?
    public var onMoveOther: (() -> Void)?
    public var onToggleMaximize: (() -> Void)?
    public var onClosePane: (() -> Void)?
    public var onRequestSplitLayoutMenu: (() -> NSMenu?)?
    public var onNavigate: ((URL) -> Void)?
    public var onActivatePane: (() -> Void)?
    public var onPathEditingEnded: (() -> Void)?

    private let backBtn = IconToolButton(symbol: "chevron.left", tooltip: "窗格后退 (⌘[)")
    private let fwdBtn = IconToolButton(symbol: "chevron.right", tooltip: "窗格前进 (⌘])")
    private let upBtn = IconToolButton(symbol: "arrow.up", tooltip: "上一级 (⌘↑)")
    private let locationIconView = GotooCenteredSymbolView(symbol: "folder", pointSize: 11.5, weight: .medium, accessibilityLabel: "当前路径")
    private let pathLabel = NSTextField.gotooOpticallyCenteredLabel(
        "", font: DesignTokens.typography(for: .standard).controlFont, lineBreakMode: .byTruncatingMiddle)
    private let pathEditor = NSTextField(frame: .zero)
    private let shortcutHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.typography(for: .standard).microFont, alignment: .right)
    private let readOnlyArchiveBadge = NSTextField.gotooOpticallyCenteredLabel("只读归档", font: DesignTokens.fontMicro(10), alignment: .center)
    private let syncBadge = NSTextField.gotooOpticallyCenteredLabel("同步", alignment: .center)
    private let copyOtherBtn = IconToolButton(symbol: "doc.on.doc", tooltip: "复制到另一窗格")
    private let moveOtherBtn = IconToolButton(symbol: "arrow.right.doc.on.clipboard", tooltip: "移动到另一窗格")
    private let splitLayoutBtn = IconToolButton(symbol: "rectangle.split.2x1", tooltip: "调整分栏比例")
    private let maxBtn = IconToolButton(symbol: "arrow.up.left.and.arrow.down.right", tooltip: "最大化/还原窗格 (⇧⌘M)")
    private let closeBtn = IconToolButton(symbol: "xmark", tooltip: "关闭当前窗格 (⌘W)")

    private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private var editablePathString: String = FileManager.default.homeDirectoryForCurrentUser.path
    private var activeServerID: UUID?
    private var typographyTier: TypographyTier = .standard
    private var pathTooltipText: String = GotooTooltipController.tooltipText("点击编辑路径", action: .focusPath)
    private var pathInteractiveRect: NSRect = .zero
    private var isPathHovered = false
    private var isDropHighlighted = false
    private var isActive = true
    private var isMultiPane = false
    private var syncOn = false
    private var isReadOnlyArchive = false
    private var isStartingPathEdit = false
    public private(set) var isEditingPath = false
    public var isShowingReadOnlyArchiveBadge: Bool { !readOnlyArchiveBadge.isHidden }
    public var locationColorHex: String?
    public var isExternalOrRemoteLocation: Bool = false

    public var currentDisplayPath: String { pathLabel.stringValue }
    public var pathEditorText: String { pathEditor.stringValue }
    public var shortcutHintText: String { shortcutHintLabel.stringValue }
    public var pathTextFieldForTesting: NSTextField { pathEditor }
    public var splitLayoutButtonForTesting: IconToolButton { splitLayoutBtn }
    public var closeButtonForTesting: IconToolButton { closeBtn }
    internal var copyOtherButtonFrameForTesting: NSRect { copyOtherBtn.frame }
    internal var moveOtherButtonFrameForTesting: NSRect { moveOtherBtn.frame }
    internal var maxButtonFrameForTesting: NSRect { maxBtn.frame }
    internal var closeButtonFrameForTesting: NSRect { closeBtn.frame }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])

        backBtn.onClick = { [weak self] in self?.onBack?() }
        fwdBtn.onClick = { [weak self] in self?.onForward?() }
        upBtn.onClick = { [weak self] in self?.onUp?() }
        copyOtherBtn.onClick = { [weak self] in self?.onCopyOther?() }
        moveOtherBtn.onClick = { [weak self] in self?.onMoveOther?() }
        splitLayoutBtn.acceptsKeyboardFocus = true
        splitLayoutBtn.symbolPointSize = 11.5
        splitLayoutBtn.setAccessibilityLabel("调整分栏比例")
        splitLayoutBtn.onClick = { [weak self] in
            guard let self, let menu = self.onRequestSplitLayoutMenu?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.splitLayoutBtn.bounds.height + 2), in: self.splitLayoutBtn)
        }
        maxBtn.onClick = { [weak self] in self?.onToggleMaximize?() }
        closeBtn.acceptsKeyboardFocus = true
        closeBtn.symbolPointSize = 10.5
        closeBtn.setAccessibilityLabel("关闭当前窗格")
        closeBtn.onClick = { [weak self] in self?.onClosePane?() }

        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setAccessibilityLabel("当前工作路径")

        pathEditor.cell = VerticallyCenteredTextFieldCell(textCell: "")
        pathEditor.isEditable = true
        pathEditor.isSelectable = true
        pathEditor.isBordered = false
        pathEditor.drawsBackground = false
        pathEditor.focusRingType = .none
        pathEditor.cell?.lineBreakMode = .byTruncatingHead
        pathEditor.font = DesignTokens.typography(for: .standard).controlFont
        pathEditor.isHidden = true
        pathEditor.delegate = self
        pathEditor.setAccessibilityLabel("工作路径输入框")

        shortcutHintLabel.font = DesignTokens.typography(for: .standard).microFont
        readOnlyArchiveBadge.wantsLayer = true
        readOnlyArchiveBadge.layer?.cornerRadius = 5
        readOnlyArchiveBadge.layer?.borderWidth = DesignTokens.strokeHairline
        readOnlyArchiveBadge.isHidden = true
        readOnlyArchiveBadge.setAccessibilityLabel("只读归档")
        readOnlyArchiveBadge.toolTip = "当前正在只读浏览压缩包内容"
        syncBadge.font = DesignTokens.fontMicro(10)
        syncBadge.isHidden = true

        for v: NSView in [
            backBtn, fwdBtn, upBtn, locationIconView, pathLabel, pathEditor, shortcutHintLabel, readOnlyArchiveBadge, syncBadge, copyOtherBtn, moveOtherBtn,
            splitLayoutBtn, maxBtn, closeBtn,
        ] {
            addSubview(v)
        }
        refreshShortcutTooltips()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var isKeyboardFocusable: Bool { !isEditingPath }
    public override var focusRingCornerRadius: CGFloat { 6 }
    public override var focusRingRect: NSRect {
        if pathInteractiveRect.width > 2 && pathInteractiveRect.height > 2 {
            return pathInteractiveRect.insetBy(dx: 0.5, dy: 0.5)
        }
        return bounds.insetBy(dx: 1, dy: 1)
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onActivatePane?()
        }
        return accepted
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard !isEditingPath else { return false }
        onActivatePane?()
        beginPathEditing()
        return true
    }

    public func refreshShortcutTooltips() {
        backBtn.toolTip = GotooTooltipController.tooltipText("窗格后退", action: .goBack)
        fwdBtn.toolTip = GotooTooltipController.tooltipText("窗格前进", action: .goForward)
        upBtn.toolTip = GotooTooltipController.tooltipText("上一级", action: .goUp)
        closeBtn.toolTip = GotooTooltipController.tooltipText("关闭当前窗格", action: .closeTab)
        pathTooltipText = GotooTooltipController.tooltipText("点击编辑路径", action: .focusPath)
        shortcutHintLabel.stringValue = AppState.shared.binding(for: .focusPath).displayString
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let scale = DesignTokens.typography(for: typographyTier)
        pathLabel.font = scale.controlFont
        pathEditor.font = scale.controlFont
        shortcutHintLabel.font = scale.microFont
        readOnlyArchiveBadge.font = scale.microFont
        syncBadge.font = scale.microFont
        for btn in [backBtn, fwdBtn, upBtn, copyOtherBtn, moveOtherBtn, splitLayoutBtn, maxBtn, closeBtn] {
            btn.needsDisplay = true
        }
        let theme = AppState.shared.resolvedTheme
        if isEditingPath {
            pathEditor.textColor = theme.inkPrimary
        }
        locationIconView.needsDisplay = true
        needsLayout = true
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        pathLabel.font = scale.controlFont
        pathEditor.font = scale.controlFont
        shortcutHintLabel.font = scale.microFont
        readOnlyArchiveBadge.font = scale.microFont
        syncBadge.font = scale.microFont
        needsLayout = true
    }

    public func updateLocationAppearance(colorHex: String?, isExternalOrRemote: Bool) {
        self.locationColorHex = colorHex
        self.isExternalOrRemoteLocation = isExternalOrRemote
        needsDisplay = true
    }

    public func configure(
        url: URL,
        canBack: Bool,
        canForward: Bool,
        isActive: Bool,
        isMultiPane: Bool,
        isMaximized: Bool,
        syncOn: Bool,
        hasSelection: Bool = true,
        displayPath: String? = nil,
        canUp: Bool = true,
        editablePath: String? = nil,
        locationSymbol: String = "folder",
        activeServerID: UUID? = nil,
        isReadOnlyArchive: Bool = false
    ) {
        self.currentURL = url
        self.activeServerID = activeServerID
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.syncOn = syncOn
        self.isReadOnlyArchive = isReadOnlyArchive

        let resolvedDisplay: String
        if let displayPath, !displayPath.isEmpty {
            resolvedDisplay = displayPath
        } else if !url.isFileURL {
            resolvedDisplay = url.absoluteString
        } else {
            resolvedDisplay = url.standardizedFileURL.path
        }

        if let editablePath, !editablePath.isEmpty {
            self.editablePathString = editablePath
        } else if !url.isFileURL {
            self.editablePathString = url.absoluteString
        } else {
            self.editablePathString = url.standardizedFileURL.path
        }

        pathLabel.stringValue = resolvedDisplay
        locationIconView.symbolName = locationSymbol

        backBtn.isEnabled = canBack
        fwdBtn.isEnabled = canForward
        upBtn.isEnabled = canUp
        backBtn.toolTip = GotooTooltipController.tooltipText("窗格后退", action: .goBack)
        fwdBtn.toolTip = GotooTooltipController.tooltipText("窗格前进", action: .goForward)
        upBtn.toolTip = GotooTooltipController.tooltipText("上一级", action: .goUp)
        maxBtn.toolTip = GotooTooltipController.tooltipText(isMaximized ? "还原窗格" : "最大化窗格", action: .maximizePane)
        closeBtn.toolTip = GotooTooltipController.tooltipText("关闭当前窗格", action: .closeTab)
        pathTooltipText = GotooTooltipController.tooltipText("点击编辑路径", action: .focusPath)
        shortcutHintLabel.stringValue = AppState.shared.binding(for: .focusPath).displayString

        let showTransferBtns = isMultiPane && isActive
        copyOtherBtn.isHidden = !showTransferBtns
        moveOtherBtn.isHidden = !showTransferBtns
        copyOtherBtn.isEnabled = hasSelection
        copyOtherBtn.toolTip = isReadOnlyArchive ? "解压到另一窗格" : "复制到另一窗格"
        moveOtherBtn.isEnabled = hasSelection && !isReadOnlyArchive
        moveOtherBtn.toolTip = isReadOnlyArchive ? "压缩包只读，无法移动" : "移动到另一窗格"
        readOnlyArchiveBadge.isHidden = !isReadOnlyArchive || isEditingPath
        splitLayoutBtn.isHidden = !isMultiPane || isMaximized
        maxBtn.isHidden = !isMultiPane
        closeBtn.isHidden = !isMultiPane
        syncBadge.isHidden = !(isMultiPane && syncOn)
        for b in [backBtn, fwdBtn, upBtn] {
            b.isHidden = true
        }
        maxBtn.symbolName = isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let ctrlAlpha: CGFloat = isActive ? 1.0 : 0.55
        for b in [backBtn, fwdBtn, upBtn, splitLayoutBtn, maxBtn, closeBtn] {
            b.alphaValue = ctrlAlpha
        }
        needsLayout = true
        needsDisplay = true
    }

    public func beginPathEditing() {
        isStartingPathEdit = true
        defer { isStartingPathEdit = false }
        GotooTooltipController.shared.hide(for: self)
        isEditingPath = true
        isPathHovered = false
        pathLabel.isHidden = true
        shortcutHintLabel.isHidden = true
        pathEditor.isHidden = false
        pathEditor.stringValue = editablePathString
        pathEditor.font = DesignTokens.typography(for: typographyTier).controlFont
        pathEditor.textColor = AppState.shared.resolvedTheme.inkPrimary
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if let window {
            window.makeFirstResponder(pathEditor)
            if let editor = pathEditor.currentEditor() {
                editor.selectAll(nil)
            } else {
                pathEditor.selectText(nil)
            }
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func endPathEditing(restoreBrowserFocus: Bool = false) {
        isEditingPath = false
        pathEditor.isHidden = true
        pathLabel.isHidden = false
        needsLayout = true
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if restoreBrowserFocus {
            onPathEditingEnded?()
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? { "窗格路径栏" }

    public override func accessibilityPerformPress() -> Bool {
        guard !isEditingPath else { return false }
        onActivatePane?()
        beginPathEditing()
        return true
    }

    public override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        if !isEditingPath {
            let editTrigger = GotooAccessibilityProxyElement(
                hostView: self,
                role: .button,
                localFrame: { [weak self] in
                    guard let self else { return .zero }
                    return self.pathInteractiveRect.isEmpty ? self.bounds : self.pathInteractiveRect
                },
                label: { [weak self] in
                    guard let self else { return "编辑路径" }
                    let path = self.currentDisplayPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    return path.isEmpty ? "编辑路径" : "编辑路径：\(path)"
                },
                help: { [weak self] in self?.pathTooltipText },
                onPress: { [weak self] in
                    guard let self, !self.isEditingPath else { return false }
                    self.onActivatePane?()
                    self.beginPathEditing()
                    return true
                }
            )
            children.append(editTrigger)
        }
        return children
    }

    public func submitEditedPath(_ rawInput: String) {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        endPathEditing(restoreBrowserFocus: true)
        guard !raw.isEmpty else { return }

        if raw.hasPrefix("\(CloudLocationURL.scheme)://"), let cloudURL = URL(string: raw) {
            onNavigate?(cloudURL)
        } else if raw.hasPrefix("\(RemoteLocationURL.scheme)://"), let remoteURL = URL(string: raw) {
            onNavigate?(remoteURL)
        } else if raw.hasPrefix("\(ArchiveLocationURL.scheme)://"), let archiveURL = URL(string: raw) {
            onNavigate?(archiveURL)
        } else if let serverID = activeServerID, raw.hasPrefix("/") {
            onNavigate?(RemoteLocationURL.make(serverID: serverID, remotePath: raw))
        } else {
            let expanded = (raw as NSString).expandingTildeInPath
            guard !expanded.isEmpty else { return }
            let targetURL: URL
            if expanded.hasPrefix("/") {
                targetURL = URL(fileURLWithPath: expanded).standardizedFileURL
            } else if currentURL.isFileURL {
                targetURL = currentURL.appendingPathComponent(expanded).standardizedFileURL
            } else {
                targetURL = URL(fileURLWithPath: expanded).standardizedFileURL
            }
            onNavigate?(targetURL)
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === pathEditor else { return false }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if let completed = PathBarView.completePathPrefix(pathEditor.stringValue) {
                pathEditor.stringValue = completed
                if let editor = window?.fieldEditor(false, for: pathEditor) {
                    editor.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
                }
            }
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitEditedPath(pathEditor.stringValue)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endPathEditing(restoreBrowserFocus: true)
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === pathEditor, isEditingPath, !isStartingPathEdit {
            endPathEditing(restoreBrowserFocus: false)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if isEditingPath {
            return super.hitTest(point)
        }
        for btn in [copyOtherBtn, moveOtherBtn, splitLayoutBtn, maxBtn, closeBtn] where !btn.isHidden && btn.frame.contains(local) {
            return super.hitTest(point)
        }
        return self
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        onActivatePane?()
        if !isEditingPath {
            beginPathEditing()
        } else {
            super.mouseDown(with: event)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if !isEditingPath && pathInteractiveRect.width > 0 && pathInteractiveRect.height > 0 {
            addCursorRect(pathInteractiveRect, cursor: .iBeam)
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        updateHoverState(for: convert(event.locationInWindow, from: nil))
    }

    public override func mouseMoved(with event: NSEvent) {
        updateHoverState(for: convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        if isPathHovered {
            isPathHovered = false
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    private func updateHoverState(for point: NSPoint) {
        let nextHover = !isEditingPath && pathInteractiveRect.contains(point)
        if isPathHovered != nextHover {
            isPathHovered = nextHover
            needsDisplay = true
            if nextHover {
                GotooTooltipController.shared.schedule(text: pathTooltipText, for: self, anchorRect: pathInteractiveRect)
            } else {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            }
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isPathHovered = false
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateFolderDrop(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateFolderDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        needsDisplay = true
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            urls.count == 1,
            let dir = urls.first
        else {
            return false
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        onNavigate?(dir)
        return true
    }

    private func validateFolderDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            urls.count == 1,
            let first = urls.first
        else {
            isDropHighlighted = false
            needsDisplay = true
            return []
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue else {
            isDropHighlighted = false
            needsDisplay = true
            return []
        }
        if !isDropHighlighted {
            isDropHighlighted = true
            needsDisplay = true
        }
        return .link
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let btnSize = min(
            max(DesignTokens.minPointerTarget, ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale)),
            max(DesignTokens.minPointerTarget, h - 4)
        )
        let btnGap: CGFloat = 2
        let btnY = round(((h - btnSize) / 2) * 2) / 2
        for b in [backBtn, fwdBtn, upBtn] {
            b.frame = .zero
        }

        var rx = bounds.width - 10
        if isMultiPane {
            rx -= btnSize
            closeBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            rx -= (btnGap + btnSize)
            maxBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            if !splitLayoutBtn.isHidden {
                rx -= (btnGap + btnSize)
                splitLayoutBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            } else {
                splitLayoutBtn.frame = .zero
            }
            if isActive {
                rx -= (btnGap + btnSize)
                moveOtherBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
                rx -= (btnGap + btnSize)
                copyOtherBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            }
            if syncOn {
                let badgeW = max(26, ceil(26 * DesignTokens.activeTextScale))
                rx -= (badgeW + 4)
                syncBadge.frame = NSRect(x: rx, y: 0, width: badgeW, height: h)
            }
        } else {
            closeBtn.frame = .zero
            splitLayoutBtn.frame = .zero
        }

        if isReadOnlyArchive && !isEditingPath {
            let badgeFont = readOnlyArchiveBadge.font ?? DesignTokens.typography(for: typographyTier).microFont
            let textW = ceil((readOnlyArchiveBadge.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width)
            let badgeW = max(52, textW + 14)
            let badgeH = min(20, max(16, h - 8))
            rx -= (badgeW + 4)
            readOnlyArchiveBadge.isHidden = false
            readOnlyArchiveBadge.frame = NSRect(x: rx, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        } else {
            readOnlyArchiveBadge.isHidden = true
            readOnlyArchiveBadge.frame = .zero
        }

        let leftPad = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        let pillX = max(6, leftPad - 6)
        let rightBoundary = max(pillX + 40, rx - (isMultiPane ? 6 : 0))
        pathInteractiveRect = NSRect(x: pillX, y: 3, width: max(40, rightBoundary - pillX), height: max(18, h - 6))

        locationIconView.frame = NSRect(x: leftPad, y: 0, width: 14, height: h)
        let textX = leftPad + 14 + 6

        if isEditingPath {
            pathLabel.isHidden = true
            shortcutHintLabel.isHidden = true
            pathEditor.isHidden = false
            pathEditor.frame = NSRect(x: textX, y: 0, width: max(40, rightBoundary - textX - 6), height: h)
        } else {
            pathEditor.isHidden = true
            pathLabel.isHidden = false

            let hint = shortcutHintLabel.stringValue
            let showHint = isActive && !hint.isEmpty && (rightBoundary - textX) >= 180
            shortcutHintLabel.isHidden = !showHint
            if showHint {
                let hintFont = shortcutHintLabel.font ?? DesignTokens.typography(for: typographyTier).microFont
                let hintW = ceil((hint as NSString).size(withAttributes: [.font: hintFont]).width) + 4
                let hintX = rightBoundary - 6 - hintW
                shortcutHintLabel.frame = NSRect(x: hintX, y: 0, width: hintW, height: h)
                pathLabel.frame = NSRect(x: textX, y: 0, width: max(40, hintX - textX - 8), height: h)
            } else {
                shortcutHintLabel.frame = .zero
                pathLabel.frame = NSRect(x: textX, y: 0, width: max(40, rightBoundary - textX - 6), height: h)
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        (isActive ? theme.surfaceBackground : theme.surfaceBackground.withAlphaComponent(0.65)).setFill()
        bounds.fill()

        if pathInteractiveRect.width > 0 && pathInteractiveRect.height > 0 {
            let capsule = NSBezierPath(
                roundedRect: pathInteractiveRect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: DesignTokens.radiusControl,
                yRadius: DesignTokens.radiusControl
            )
            if isEditingPath {
                theme.surfaceRaised.setFill()
                capsule.fill()
                theme.accent.setStroke()
                capsule.lineWidth = 1.2
                capsule.stroke()
            } else if isDropHighlighted {
                theme.accent.withAlphaComponent(0.16).setFill()
                capsule.fill()
                theme.accent.setStroke()
                capsule.lineWidth = 1.2
                capsule.stroke()
            } else if isPathHovered {
                theme.controlHover.setFill()
                capsule.fill()
            }
        }

        pathLabel.textColor = isActive ? theme.inkPrimary : theme.inkSecondary
        shortcutHintLabel.textColor = theme.inkTertiary
        syncBadge.textColor = theme.accent
        if !readOnlyArchiveBadge.isHidden {
            readOnlyArchiveBadge.textColor = theme.inkSecondary
            readOnlyArchiveBadge.layer?.backgroundColor = theme.warning.withAlphaComponent(theme.isDark ? 0.18 : 0.12).cgColor
            readOnlyArchiveBadge.layer?.borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.38 : 0.28).cgColor
        }

        let baseAccent =
            locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            ?? theme.accent.withAlphaComponent(isActive ? 0.85 : 0.45)

        if isReadOnlyArchive {
            locationIconView.tintColor = theme.warning.withAlphaComponent(isActive ? 0.95 : 0.65)
            if isMultiPane && isActive {
                theme.accent.withAlphaComponent(theme.isDark ? 0.65 : 0.68).setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 2.0).fill()
            }
        } else if isExternalOrRemoteLocation {
            locationIconView.tintColor = baseAccent.withAlphaComponent(isActive ? 0.95 : 0.55)
            baseAccent.withAlphaComponent(isActive ? 0.60 : 0.25).setFill()
            let accentH: CGFloat = (isMultiPane && isActive) ? 2.0 : 1.5
            NSRect(x: 0, y: 0, width: bounds.width, height: accentH).fill()
        } else {
            locationIconView.tintColor = isEditingPath ? theme.accent : (isActive ? theme.inkSecondary : theme.inkTertiary)
            if isMultiPane && isActive {
                theme.accent.withAlphaComponent(theme.isDark ? 0.65 : 0.68).setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 2.0).fill()
            }
        }

        theme.hairline.setFill()
        NSRect(x: 0, y: max(0, bounds.height - 0.5), width: bounds.width, height: 0.5).fill()

        if !isEditingPath {
            drawKeyboardFocusRingIfNeeded()
        }
    }
}

/// 统一工作区多窗格容器（使用 GotooCanvasSplitView 实现 1 / 垂直2 / 水平2 / 三分屏（左一右二 / 左二右一 / 上一下二 / 上二下一） / 四分屏 可拖拽圆角卡片布局 + 最大化）。
@MainActor
public final class WorkspaceGridView: NSView, NSSplitViewDelegate {

    public var paneActionProxy: PaneViewActionProxy?
    public var onLayoutTreeDidRebuild: (() -> Void)?
    public private(set) var paneViews: [UUID: PaneView] = [:]
    public private(set) var maximizedPaneID: UUID?

    private enum GridSplitMenuAction {
        case step(paneID: UUID, vertical: Bool, delta: CGFloat)
        case ratio(paneID: UUID, vertical: Bool, ratio: CGFloat)
        case balanceAll
        case detachToTab(paneID: UUID)
        case detachToNewWindow(paneID: UUID)
        case closePane(paneID: UUID)
    }

    private let dockOverlayView = WorkspaceDockOverlayView(frame: .zero)
    private var rootSplit: GotooCanvasSplitView?
    private var secondarySplits: [GotooCanvasSplitView] = []
    private var pendingCustomTreeForLayout: PaneSplitNode?
    internal var rootSplitForTesting: GotooCanvasSplitView? { rootSplit }
    internal var dockOverlayViewForTesting: WorkspaceDockOverlayView { dockOverlayView }
    private var layoutSignature: String = ""
    private var needsInitialDividerBalance = false
    private var hasSidebar = true
    private var hasPreview = true
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        for pv in paneViews.values {
            pv.setTypographyTier(tier)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        dockOverlayView.frame = bounds
        dockOverlayView.autoresizingMask = [.width, .height]
        addSubview(dockOverlayView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var contentInsetFrame: NSRect {
        let leftPad: CGFloat = hasSidebar ? 4 : DesignTokens.windowEdgeMargin
        let rightPad: CGFloat = hasPreview ? 0 : DesignTokens.windowEdgeMargin
        let topPad: CGFloat = 2
        let bottomPad: CGFloat = 2
        return NSRect(
            x: leftPad,
            y: bottomPad,
            width: max(120, bounds.width - leftPad - rightPad),
            height: max(80, bounds.height - topPad - bottomPad)
        )
    }

    public override func layout() {
        super.layout()
        let gridFrame = contentInsetFrame
        for sub in subviews {
            if sub === dockOverlayView {
                sub.frame = bounds
            } else {
                sub.frame = gridFrame
            }
        }
        if gridFrame.width > 120 && gridFrame.height > 120 {
            if needsInitialDividerBalance {
                needsInitialDividerBalance = false
                balanceSplitDividers()
            } else if let pendingTree = pendingCustomTreeForLayout, let rootSplit {
                pendingCustomTreeForLayout = nil
                applyCustomSplitDividerPositions(node: pendingTree, view: rootSplit)
            }
        }
    }

    public func contentDropBounds() -> NSRect {
        contentInsetFrame
    }

    public func visiblePaneRectsInGrid() -> [(paneID: UUID, rect: NSRect)] {
        paneViews.compactMap { id, view in
            guard view.superview != nil, !view.isHidden, view.frame.width > 0, view.frame.height > 0 else {
                return nil
            }
            return (paneID: id, rect: view.convert(view.bounds, to: self))
        }
        .sorted { lhs, rhs in
            if abs(lhs.rect.minX - rhs.rect.minX) > 4 {
                return lhs.rect.minX < rhs.rect.minX
            }
            return lhs.rect.maxY > rhs.rect.maxY
        }
    }

    public func updateDockPreview(
        rect: NSRect?,
        edge: PaneDropEdge?,
        isOuterWrap: Bool,
        theme: ResolvedTheme
    ) {
        ensureDockOverlayTopmost()
        dockOverlayView.frame = bounds
        dockOverlayView.setPreview(rect: rect, edge: edge, isOuterWrap: isOuterWrap, theme: theme)
    }

    public func clearDockPreview() {
        dockOverlayView.clearPreview()
    }

    private func ensureDockOverlayTopmost() {
        if dockOverlayView.superview !== self {
            dockOverlayView.frame = bounds
            dockOverlayView.autoresizingMask = [.width, .height]
            addSubview(dockOverlayView)
        } else if subviews.last !== dockOverlayView {
            addSubview(dockOverlayView, positioned: .above, relativeTo: nil)
        }
    }

    public func balanceSplitDividers() {
        if let rootSplit {
            rootSplit.adjustSubviews()
            rootSplit.equalizeDividers()
        }
        for subSplit in secondarySplits {
            subSplit.adjustSubviews()
            subSplit.equalizeDividers()
        }
    }

    private func ancestorSplit(for paneID: UUID, vertical: Bool) -> (split: GotooCanvasSplitView, isLeading: Bool)? {
        guard let paneView = paneViews[paneID] else { return nil }
        var current: NSView? = paneView
        while let view = current, view !== self {
            if let split = view.superview as? GotooCanvasSplitView, split.isVertical == vertical {
                if let idx = split.arrangedSubviews.firstIndex(where: { $0 === view }) {
                    return (split, idx == 0)
                }
            }
            current = view.superview
        }
        return nil
    }

    @discardableResult
    public func stepSplit(for paneID: UUID, vertical: Bool, delta: CGFloat) -> CGFloat? {
        guard let target = ancestorSplit(for: paneID, vertical: vertical) else { return nil }
        let signedDelta = target.isLeading ? delta : -delta
        return target.split.stepDivider(at: 0, delta: signedDelta)
    }

    @discardableResult
    public func setSplitRatio(for paneID: UUID, vertical: Bool, ratio: CGFloat) -> CGFloat? {
        guard let target = ancestorSplit(for: paneID, vertical: vertical) else { return nil }
        let targetRatio = target.isLeading ? ratio : (1.0 - ratio)
        return target.split.setDividerRatio(targetRatio, at: 0)
    }

    public func splitLayoutMenu(for paneID: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let step: CGFloat = 40
        let hasHorizontalSplit = ancestorSplit(for: paneID, vertical: true) != nil
        let hasVerticalSplit = ancestorSplit(for: paneID, vertical: false) != nil

        if hasHorizontalSplit {
            let widen = NSMenuItem(title: "加宽当前窗格 (40pt)", action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
            widen.target = self
            widen.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: true, delta: step)
            widen.toolTip = "将当前窗格加宽 40pt"
            menu.addItem(widen)

            let narrow = NSMenuItem(title: "收窄当前窗格 (40pt)", action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
            narrow.target = self
            narrow.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: true, delta: -step)
            narrow.toolTip = "将当前窗格收窄 40pt"
            menu.addItem(narrow)

            let ratioItems: [(String, CGFloat)] = [
                ("宽度设为 33%", 1.0 / 3.0),
                ("宽度设为 50%", 0.5),
                ("宽度设为 67%", 2.0 / 3.0),
            ]
            for (title, ratio) in ratioItems {
                let item = NSMenuItem(title: title, action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = GridSplitMenuAction.ratio(paneID: paneID, vertical: true, ratio: ratio)
                item.toolTip = title
                menu.addItem(item)
            }
        }

        if hasHorizontalSplit && hasVerticalSplit {
            menu.addItem(.separator())
        }

        if hasVerticalSplit {
            let taller = NSMenuItem(title: "增高当前窗格 (40pt)", action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
            taller.target = self
            taller.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: false, delta: step)
            taller.toolTip = "将当前窗格增高 40pt"
            menu.addItem(taller)

            let shorter = NSMenuItem(title: "减低当前窗格 (40pt)", action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
            shorter.target = self
            shorter.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: false, delta: -step)
            shorter.toolTip = "将当前窗格减低 40pt"
            menu.addItem(shorter)

            let ratioItems: [(String, CGFloat)] = [
                ("高度设为 33%", 1.0 / 3.0),
                ("高度设为 50%", 0.5),
                ("高度设为 67%", 2.0 / 3.0),
            ]
            for (title, ratio) in ratioItems {
                let item = NSMenuItem(title: title, action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = GridSplitMenuAction.ratio(paneID: paneID, vertical: false, ratio: ratio)
                item.toolTip = title
                menu.addItem(item)
            }
        }

        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let balance = NSMenuItem(title: "均分所有窗格", action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
        balance.target = self
        balance.representedObject = GridSplitMenuAction.balanceAll
        balance.toolTip = "将当前多窗格布局恢复为均分比例"
        menu.addItem(balance)

        if paneViews.count > 1 {
            menu.addItem(.separator())

            let detachToTab = NSMenuItem(
                title: "拆分为独立标签页",
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            detachToTab.target = self
            detachToTab.representedObject = GridSplitMenuAction.detachToTab(paneID: paneID)
            detachToTab.toolTip = "将此窗格拆分为当前窗口的新标签页"
            menu.addItem(detachToTab)

            let detachToWindow = NSMenuItem(
                title: "移至新窗口",
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            detachToWindow.target = self
            detachToWindow.representedObject = GridSplitMenuAction.detachToNewWindow(paneID: paneID)
            detachToWindow.toolTip = "将此窗格拆出到独立窗口"
            menu.addItem(detachToWindow)

            let closeItem = NSMenuItem(
                title: "关闭此窗格",
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            closeItem.target = self
            closeItem.representedObject = GridSplitMenuAction.closePane(paneID: paneID)
            closeItem.applyShortcut(.closeTab)
            closeItem.toolTip = "关闭当前分栏窗格"
            menu.addItem(closeItem)
        }

        return menu
    }

    @objc private func handleGridSplitMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? GridSplitMenuAction else { return }
        switch action {
        case .step(let paneID, let vertical, let delta):
            stepSplit(for: paneID, vertical: vertical, delta: delta)
        case .ratio(let paneID, let vertical, let ratio):
            setSplitRatio(for: paneID, vertical: vertical, ratio: ratio)
        case .balanceAll:
            balanceSplitDividers()
        case .detachToTab(let paneID):
            paneActionProxy?.onDetachPaneToTab?(paneID)
        case .detachToNewWindow(let paneID):
            paneActionProxy?.onDetachPaneToNewWindow?(paneID)
        case .closePane(let paneID):
            paneActionProxy?.onClosePane?(paneID)
        }
    }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total >= 320 else { return proposedMinimumPosition }
        return min(proposedMinimumPosition + 160, max(proposedMinimumPosition, total - 160))
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total >= 320 else { return proposedMaximumPosition }
        return max(min(proposedMaximumPosition, 160), proposedMaximumPosition - 160)
    }

    public func toggleMaximize(paneID: UUID) {
        maximizedPaneID = (maximizedPaneID == paneID) ? nil : paneID
    }

    public func sync(
        tab: WindowTab,
        alwaysShowHeaders: Bool,
        hasSidebar: Bool = true,
        hasPreview: Bool = true
    ) {
        let paddingChanged = (self.hasSidebar != hasSidebar) || (self.hasPreview != hasPreview)
        self.hasSidebar = hasSidebar
        self.hasPreview = hasPreview
        if paddingChanged {
            needsLayout = true
        }

        let activePanes = tab.visiblePanes
        let isMulti = tab.isMultiPane

        // 创建或复用 PaneView
        let activeIDs = Set(activePanes.map(\.id))
        for (id, view) in paneViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            paneViews[id] = nil
        }

        var orderedViews: [PaneView] = []
        for pane in activePanes {
            let pv: PaneView
            if let existing = paneViews[pane.id] {
                pv = existing
            } else {
                pv = makePaneView(for: pane.id)
                paneViews[pane.id] = pv
            }
            orderedViews.append(pv)
        }

        if let maxID = maximizedPaneID, !activeIDs.contains(maxID) {
            maximizedPaneID = nil
        }

        let splitTree = tab.effectiveSplitTree
        let sig = "\(splitTree.signature)|\(maximizedPaneID?.uuidString ?? "")"
        if sig != layoutSignature {
            layoutSignature = sig
            rebuildLayoutTree(tab: tab, orderedViews: orderedViews)
            onLayoutTreeDidRebuild?()
        }

        for (pv, pane) in zip(orderedViews, activePanes) {
            pv.configure(
                pane: pane,
                isActive: pane.id == tab.activePaneID,
                showHeader: true,
                isMultiPane: isMulti,
                isMaximized: maximizedPaneID == pane.id,
                syncOn: tab.syncBrowsing
            )
        }
    }

    public func refreshShortcutTooltips() {
        for pv in paneViews.values {
            pv.refreshShortcutTooltips()
        }
    }

    public func applyTheme(isMultiPane: Bool) {
        for pv in paneViews.values {
            pv.applyTheme(isMultiPane: isMultiPane)
        }
    }

    public func refreshWindowFocusState() {
        for pv in paneViews.values {
            pv.refreshWindowFocusState()
        }
    }

    public func activePaneView(for tab: WindowTab?) -> PaneView? {
        guard let id = tab?.activePaneID else { return paneViews.values.first }
        return paneViews[id]
    }

    public func paneView(for id: UUID) -> PaneView? {
        paneViews[id]
    }

    private func rebuildLayoutTree(tab: WindowTab, orderedViews: [PaneView]) {
        for pv in paneViews.values {
            pv.removeFromSuperview()
            pv.translatesAutoresizingMaskIntoConstraints = true
        }
        subviews.filter { $0 !== dockOverlayView }.forEach { $0.removeFromSuperview() }
        rootSplit = nil
        secondarySplits.removeAll()
        pendingCustomTreeForLayout = nil

        let gridFrame = contentInsetFrame
        if let maxID = maximizedPaneID, let maxView = paneViews[maxID] {
            maxView.frame = gridFrame
            maxView.autoresizingMask = [.width, .height]
            addSubview(maxView)
            ensureDockOverlayTopmost()
            return
        }

        if let customTree = tab.customSplitTree {
            defer { ensureDockOverlayTopmost() }
            rebuildCustomSplitTree(node: customTree, gridFrame: gridFrame)
            return
        }

        defer { ensureDockOverlayTopmost() }
        let layout = tab.layout

        switch layout {
        case .single:
            needsInitialDividerBalance = false
            if let first = orderedViews.first {
                first.frame = gridFrame
                first.autoresizingMask = [.width, .height]
                addSubview(first)
            }

        case .vertical:
            guard orderedViews.count >= 2 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: floor(w / 2), height: h)
            orderedViews[1].frame = NSRect(x: floor(w / 2) + 1, y: 0, width: ceil(w / 2), height: h)
            let split = makeSplitView(vertical: true)
            split.addArrangedSubview(orderedViews[0])
            split.addArrangedSubview(orderedViews[1])
            split.frame = gridFrame
            split.autoresizingMask = [.width, .height]
            addSubview(split)
            rootSplit = split
            needsInitialDividerBalance = true
            split.adjustSubviews()
            split.setPosition(floor((w - split.dividerThickness) / 2), ofDividerAt: 0)

        case .horizontal:
            guard orderedViews.count >= 2 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: w, height: floor(h / 2))
            orderedViews[1].frame = NSRect(x: 0, y: floor(h / 2) + 1, width: w, height: ceil(h / 2))
            let split = makeSplitView(vertical: false)
            split.addArrangedSubview(orderedViews[0])
            split.addArrangedSubview(orderedViews[1])
            split.frame = gridFrame
            split.autoresizingMask = [.width, .height]
            addSubview(split)
            rootSplit = split
            needsInitialDividerBalance = true
            split.adjustSubviews()
            split.setPosition(floor((h - split.dividerThickness) / 2), ofDividerAt: 0)

        case .leftOneRightTwo:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: h)
            orderedViews[1].frame = NSRect(x: 0, y: 0, width: ceil(w / 2), height: halfH)
            orderedViews[2].frame = NSRect(x: 0, y: halfH + 1, width: ceil(w / 2), height: ceil(h / 2))

            let right = makeSplitView(vertical: false)
            right.frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: h)
            right.addArrangedSubview(orderedViews[1])
            right.addArrangedSubview(orderedViews[2])

            let outer = makeSplitView(vertical: true)
            outer.addArrangedSubview(orderedViews[0])
            outer.addArrangedSubview(right)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [right]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((w - outer.dividerThickness) / 2), ofDividerAt: 0)
            right.adjustSubviews()
            right.setPosition(floor((h - right.dividerThickness) / 2), ofDividerAt: 0)

        case .leftTwoRightOne:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[1].frame = NSRect(x: 0, y: halfH + 1, width: halfW, height: ceil(h / 2))
            orderedViews[2].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: h)

            let left = makeSplitView(vertical: false)
            left.frame = NSRect(x: 0, y: 0, width: halfW, height: h)
            left.addArrangedSubview(orderedViews[0])
            left.addArrangedSubview(orderedViews[1])

            let outer = makeSplitView(vertical: true)
            outer.addArrangedSubview(left)
            outer.addArrangedSubview(orderedViews[2])
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [left]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((w - outer.dividerThickness) / 2), ofDividerAt: 0)
            left.adjustSubviews()
            left.setPosition(floor((h - left.dividerThickness) / 2), ofDividerAt: 0)

        case .topOneBottomTwo:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            orderedViews[1].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[2].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: halfH)

            let bottom = makeSplitView(vertical: true)
            bottom.frame = NSRect(x: 0, y: halfH + 1, width: w, height: ceil(h / 2))
            bottom.addArrangedSubview(orderedViews[1])
            bottom.addArrangedSubview(orderedViews[2])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(orderedViews[0])
            outer.addArrangedSubview(bottom)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [bottom]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            bottom.adjustSubviews()
            bottom.setPosition(floor((w - bottom.dividerThickness) / 2), ofDividerAt: 0)

        case .topTwoBottomOne:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[1].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: halfH)
            orderedViews[2].frame = NSRect(x: 0, y: halfH + 1, width: w, height: ceil(h / 2))

            let top = makeSplitView(vertical: true)
            top.frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            top.addArrangedSubview(orderedViews[0])
            top.addArrangedSubview(orderedViews[1])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(top)
            outer.addArrangedSubview(orderedViews[2])
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [top]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            top.adjustSubviews()
            top.setPosition(floor((w - top.dividerThickness) / 2), ofDividerAt: 0)

        case .quartered:
            guard orderedViews.count >= 4 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            for v in orderedViews {
                v.frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            }
            let top = makeSplitView(vertical: true)
            top.frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            top.addArrangedSubview(orderedViews[0])
            top.addArrangedSubview(orderedViews[1])

            let bottom = makeSplitView(vertical: true)
            bottom.frame = NSRect(x: 0, y: halfH + 1, width: w, height: halfH)
            bottom.addArrangedSubview(orderedViews[2])
            bottom.addArrangedSubview(orderedViews[3])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(top)
            outer.addArrangedSubview(bottom)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [top, bottom]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            top.adjustSubviews()
            top.setPosition(floor((w - top.dividerThickness) / 2), ofDividerAt: 0)
            bottom.adjustSubviews()
            bottom.setPosition(floor((w - bottom.dividerThickness) / 2), ofDividerAt: 0)
        }
    }

    private func rebuildCustomSplitTree(node: PaneSplitNode, gridFrame: NSRect) {
        let targetFrame = NSRect(
            x: gridFrame.minX,
            y: gridFrame.minY,
            width: max(320, gridFrame.width),
            height: max(200, gridFrame.height)
        )
        guard let rootView = buildCustomSplitView(node: node, inSize: targetFrame.size) else {
            return
        }
        rootView.frame = gridFrame
        rootView.autoresizingMask = [.width, .height]
        addSubview(rootView)

        if let split = rootView as? GotooCanvasSplitView {
            rootSplit = split
            secondarySplits.removeAll { $0 === split }
            needsInitialDividerBalance = false
            pendingCustomTreeForLayout = node
            applyCustomSplitDividerPositions(node: node, view: split)
        } else {
            rootSplit = nil
            needsInitialDividerBalance = false
        }
    }

    private func buildCustomSplitView(node: PaneSplitNode, inSize size: NSSize) -> NSView? {
        switch node {
        case .leaf(let paneID):
            guard let pv = paneViews[paneID] else { return nil }
            pv.frame = NSRect(origin: .zero, size: size)
            return pv

        case .split(let axis, let ratio, let first, let second):
            let isVerticalDivider = (axis == .horizontal)
            let split = makeSplitView(vertical: isVerticalDivider)
            split.frame = NSRect(origin: .zero, size: size)
            let clamped = CGFloat(PaneSplitNode.clampedRatio(ratio))

            let firstSize: NSSize
            let secondSize: NSSize
            let dividerPos: CGFloat
            if isVerticalDivider {
                let usableW = max(160, size.width - split.dividerThickness)
                let w1 = floor(usableW * clamped)
                let w2 = max(80, usableW - w1)
                firstSize = NSSize(width: w1, height: size.height)
                secondSize = NSSize(width: w2, height: size.height)
                dividerPos = w1
            } else {
                let usableH = max(120, size.height - split.dividerThickness)
                let h1 = floor(usableH * clamped)
                let h2 = max(60, usableH - h1)
                firstSize = NSSize(width: size.width, height: h1)
                secondSize = NSSize(width: size.width, height: h2)
                dividerPos = h1
            }

            let firstView = buildCustomSplitView(node: first, inSize: firstSize)
            let secondView = buildCustomSplitView(node: second, inSize: secondSize)
            if let firstView, let secondView {
                split.addArrangedSubview(firstView)
                split.addArrangedSubview(secondView)
                secondarySplits.append(split)
                split.adjustSubviews()
                split.setPosition(dividerPos, ofDividerAt: 0)
                return split
            }
            return firstView ?? secondView
        }
    }

    private func applyCustomSplitDividerPositions(node: PaneSplitNode, view: NSView) {
        guard case .split(let axis, let ratio, let first, let second) = node,
            let split = view as? GotooCanvasSplitView,
            split.arrangedSubviews.count >= 2
        else {
            return
        }
        split.adjustSubviews()
        let isVerticalDivider = (axis == .horizontal)
        let span = isVerticalDivider ? split.bounds.width : split.bounds.height
        let usable = max(1, span - split.dividerThickness)
        let pos = floor(usable * CGFloat(PaneSplitNode.clampedRatio(ratio)))
        split.setPosition(pos, ofDividerAt: 0)

        applyCustomSplitDividerPositions(node: first, view: split.arrangedSubviews[0])
        applyCustomSplitDividerPositions(node: second, view: split.arrangedSubviews[1])
    }

    private func makeSplitView(vertical: Bool) -> GotooCanvasSplitView {
        let s = GotooCanvasSplitView(frame: contentInsetFrame, dividerThickness: DesignTokens.paneGutter)
        s.isVertical = vertical
        s.dividerStyle = .thin
        s.delegate = self
        return s
    }

    private func makePaneView(for id: UUID) -> PaneView {
        let pv = PaneView(paneID: id)
        pv.onActivated = { [weak self] pid in self?.paneActionProxy?.onActivated?(pid) }
        pv.onNavigate = { [weak self] pid, url in self?.paneActionProxy?.onNavigate?(pid, url) }
        pv.onBack = { [weak self] pid in self?.paneActionProxy?.onBack?(pid) }
        pv.onForward = { [weak self] pid in self?.paneActionProxy?.onForward?(pid) }
        pv.onUp = { [weak self] pid in self?.paneActionProxy?.onUp?(pid) }
        pv.onViewModeChanged = { [weak self] pid, m in self?.paneActionProxy?.onViewModeChanged?(pid, m) }
        pv.onOpenEntry = { [weak self] pid, e in self?.paneActionProxy?.onOpenEntry?(pid, e) }
        pv.onOpenSelectedEntries = { [weak self] pid, ents in self?.paneActionProxy?.onOpenSelectedEntries?(pid, ents) }
        pv.onSelectionChanged = { [weak self] pid, s in self?.paneActionProxy?.onSelectionChanged?(pid, s) }
        pv.onSortChanged = { [weak self] pid, k in self?.paneActionProxy?.onSortChanged?(pid, k) }
        pv.onInlineRename = { [weak self] pid, e, n in self?.paneActionProxy?.onInlineRename?(pid, e, n) }
        pv.onInlineRenameInColumn = { [weak self] pid, e, n, depth in self?.paneActionProxy?.onInlineRenameInColumn?(pid, e, n, depth) }
        pv.onRenameRequested = { [weak self] pid in self?.paneActionProxy?.onRenameRequested?(pid) }
        pv.onRequestBatchRename = { [weak self] pid in self?.paneActionProxy?.onRequestBatchRename?(pid) }
        pv.onCancelOrClearSelection = { [weak self] pid in self?.paneActionProxy?.onCancelOrClearSelection?(pid) }
        pv.onQuickLook = { [weak self] pid in self?.paneActionProxy?.onQuickLook?(pid) }
        pv.onDeleteRequested = { [weak self] pid in self?.paneActionProxy?.onDeleteRequested?(pid) }
        pv.onDropURLs = { [weak self] pid, u, d, c in self?.paneActionProxy?.onDropURLs?(pid, u, d, c) }
        pv.onContextMenuRequested = { [weak self] pid, t in self?.paneActionProxy?.onContextMenuRequested?(pid, t) ?? NSMenu() }
        pv.onCopyToOtherPane = { [weak self] pid in self?.paneActionProxy?.onCopyToOtherPane?(pid) }
        pv.onMoveToOtherPane = { [weak self] pid in self?.paneActionProxy?.onMoveToOtherPane?(pid) }
        pv.onToggleMaximize = { [weak self] pid in self?.paneActionProxy?.onToggleMaximize?(pid) }
        pv.onClosePane = { [weak self] pid in self?.paneActionProxy?.onClosePane?(pid) }
        pv.onRequestSplitLayoutMenu = { [weak self] pid in self?.splitLayoutMenu(for: pid) }
        pv.onDirectoryChangedExternally = { [weak self] pid in self?.paneActionProxy?.onDirectoryChangedExternally?(pid) }
        pv.onOrganizeFolder = { [weak self] pid in self?.paneActionProxy?.onOrganizeFolder?(pid) }
        pv.onDedupeFolder = { [weak self] pid in self?.paneActionProxy?.onDedupeFolder?(pid) }
        pv.onStashEntries = { [weak self] ents in self?.paneActionProxy?.onStashEntries?(ents) }
        pv.onMaterializeCluster = { [weak self] pid, cl, dir in self?.paneActionProxy?.onMaterializeCluster?(pid, cl, dir) }
        pv.onRequestSpatialRelations = { [weak self] pid, entry, dir in self?.paneActionProxy?.onRequestSpatialRelations?(pid, entry, dir) }
        pv.onNavigateToSidebar = { [weak self] pid in self?.paneActionProxy?.onNavigateToSidebar?(pid) ?? false }
        pv.onRetryLoad = { [weak self] pid in self?.paneActionProxy?.onRetryLoad?(pid) }
        pv.onOpenSystemSettings = { [weak self] in
            if let handler = self?.paneActionProxy?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        pv.onSearchFilterQueryChanged = { [weak self] pid, q in self?.paneActionProxy?.onSearchFilterQueryChanged?(pid, q) }
        pv.onSearchFilterScopeChanged = { [weak self] pid, scope in self?.paneActionProxy?.onSearchFilterScopeChanged?(pid, scope) }
        pv.onSearchFilterMatchContentChanged = { [weak self] pid, matchContent in
            self?.paneActionProxy?.onSearchFilterMatchContentChanged?(pid, matchContent)
        }
        pv.onSaveSmartFolderRequested = { [weak self] pid in self?.paneActionProxy?.onSaveSmartFolderRequested?(pid) }
        pv.onRetryRemoteLoad = { [weak self] pid in self?.paneActionProxy?.onRetryRemoteLoad?(pid) }
        pv.onReconnectRemote = { [weak self] pid in self?.paneActionProxy?.onReconnectRemote?(pid) }
        pv.onLoadStateAction = { [weak self] pid, action in self?.paneActionProxy?.onLoadStateAction?(pid, action) }
        pv.onBeginPaneDrag = { [weak self] pid, winPt, screenPt in
            self?.paneActionProxy?.onBeginPaneDrag?(pid, winPt, screenPt)
        }
        pv.onUpdatePaneDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onUpdatePaneDrag?(screenPt)
        }
        pv.onEndPaneDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onEndPaneDrag?(screenPt)
        }
        pv.onCancelPaneDrag = { [weak self] in
            self?.paneActionProxy?.onCancelPaneDrag?()
        }
        pv.onKeyViewLoopNeedsRebuild = { [weak self] in
            if let handler = self?.paneActionProxy?.onKeyViewLoopNeedsRebuild {
                handler()
            } else {
                self?.onLayoutTreeDidRebuild?()
            }
        }
        pv.setTypographyTier(typographyTier)
        return pv
    }
}

@MainActor
public final class PaneViewActionProxy {
    public var onActivated: ((UUID) -> Void)?
    public var onNavigate: ((UUID, URL) -> Void)?
    public var onBack: ((UUID) -> Void)?
    public var onForward: ((UUID) -> Void)?
    public var onUp: ((UUID) -> Void)?
    public var onViewModeChanged: ((UUID, ViewMode) -> Void)?
    public var onOpenEntry: ((UUID, FileEntry) -> Void)?
    public var onOpenSelectedEntries: ((UUID, [FileEntry]) -> Void)?
    public var onSelectionChanged: ((UUID, [FileEntry]) -> Void)?
    public var onSortChanged: ((UUID, SortKey) -> Void)?
    public var onInlineRename: ((UUID, FileEntry, String) -> Void)?
    public var onInlineRenameInColumn: ((UUID, FileEntry, String, Int) -> Void)?
    public var onRenameRequested: ((UUID) -> Void)?
    public var onRequestBatchRename: ((UUID) -> Void)?
    public var onCancelOrClearSelection: ((UUID) -> Void)?
    public var onQuickLook: ((UUID) -> Void)?
    public var onDeleteRequested: ((UUID) -> Void)?
    public var onDropURLs: ((UUID, [URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: ((UUID, [FileEntry]) -> NSMenu)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onDetachPaneToTab: ((UUID) -> Void)?
    public var onDetachPaneToNewWindow: ((UUID) -> Void)?
    public var onClosePane: ((UUID) -> Void)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?
    public var onRetryLoad: ((UUID) -> Void)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onSearchFilterQueryChanged: ((UUID, String) -> Void)?
    public var onSearchFilterScopeChanged: ((UUID, SearchScope) -> Void)?
    public var onSearchFilterMatchContentChanged: ((UUID, Bool) -> Void)?
    public var onSaveSmartFolderRequested: ((UUID) -> Void)?
    public var onRetryRemoteLoad: ((UUID) -> Void)?
    public var onReconnectRemote: ((UUID) -> Void)?
    public var onLoadStateAction: ((UUID, PaneLoadAction) -> Void)?
    public var onBeginPaneDrag: ((UUID, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneDrag: ((NSPoint) -> Void)?
    public var onEndPaneDrag: ((NSPoint) -> Void)?
    public var onCancelPaneDrag: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public init() {}
}
