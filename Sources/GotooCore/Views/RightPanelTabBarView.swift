import AppKit

/// 右侧栏顶部模式/插件切换标签条（28pt 高，严禁使用 `GotooSegmentedPill`）。
/// 严格采用 `GotooTextMetrics.drawOpticallyCenteredIconAndText` 绘制每个标签，确保图标与文字在 `@2x` 下光学水平居中。
@MainActor
public final class RightPanelTabBarView: NSView {

    public enum Target: Equatable, Hashable, Sendable {
        case preview
        case plugin(String)
    }

    public struct TabItem: Equatable, Sendable {
        public let target: Target
        public let title: String
        public let symbolName: String
        public let tooltip: String

        public init(target: Target, title: String, symbolName: String, tooltip: String) {
            self.target = target
            self.title = title
            self.symbolName = symbolName
            self.tooltip = tooltip
        }
    }

    public static let barHeight: CGFloat = 28

    @MainActor
    public static var scaledBarHeight: CGFloat {
        DesignTokens.scaledDimension(barHeight)
    }

    public var onSelectTarget: ((Target) -> Void)?
    public var onReloadPlugins: (() -> Void)?

    public private(set) var items: [TabItem] = []
    public private(set) var selectedTarget: Target = .preview
    public private(set) var showsReloadButton: Bool = false

    private var cachedPlugins: [LoadedPlugin] = []
    private var hoveredIndex: Int?
    private var showsKeyboardFocusRing = false
    private let reloadButton = IconToolButton(symbol: "arrow.clockwise", tooltip: "重载插件")

    internal var reloadButtonForTesting: IconToolButton { reloadButton }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        reloadButton.cornerRadius = DesignTokens.radiusControl
        reloadButton.isHidden = true
        reloadButton.setAccessibilityLabel("重载插件")
        reloadButton.onClick = { [weak self] in
            self?.onReloadPlugins?()
        }
        addSubview(reloadButton)

        configure(plugins: [], selectedTarget: .preview, developerModeEnabled: false)
        applyTheme()
    }

    public func configure(
        plugins: [LoadedPlugin],
        selectedTarget: Target,
        developerModeEnabled: Bool
    ) {
        self.cachedPlugins = plugins
        self.selectedTarget = selectedTarget
        self.showsReloadButton = developerModeEnabled
        self.reloadButton.isHidden = !developerModeEnabled
        rebuildItems()
        needsLayout = true
        needsDisplay = true
    }

    public func setSelectedTarget(_ target: Target) {
        guard selectedTarget != target else { return }
        selectedTarget = target
        needsDisplay = true
    }

    public func refreshShortcutTooltips() {
        rebuildItems()
        needsDisplay = true
    }

    private func rebuildItems() {
        var list: [TabItem] = [
            TabItem(
                target: .preview,
                title: "检查器",
                symbolName: "sidebar.right",
                tooltip: GotooTooltipController.tooltipText("检查器", action: .togglePreview)
            )
        ]
        for plugin in cachedPlugins {
            list.append(
                TabItem(
                    target: .plugin(plugin.id),
                    title: plugin.tabTitle,
                    symbolName: plugin.resolvedSymbolName,
                    tooltip: GotooTooltipController.tooltipText(plugin.manifest.name, action: .toggleRightPlugin)
                )
            )
        }
        items = list
        reloadButton.toolTip = "重载插件（开发者模式）"
    }

    public func applyTheme() {
        layer?.backgroundColor = NSColor.clear.cgColor
        reloadButton.needsDisplay = true
        needsDisplay = true
    }

    // MARK: - 布局与几何

    private var trackRect: NSRect {
        let trailingInset = DesignTokens.windowEdgeMargin
        let reloadReserve: CGFloat = showsReloadButton ? 28 : 0
        let w = max(40, bounds.width - trailingInset - reloadReserve)
        return NSRect(x: 0, y: 0, width: w, height: bounds.height)
    }

    internal func tabRectForTesting(at index: Int) -> NSRect {
        tabRect(at: index)
    }

    internal func clickTabForTesting(at index: Int) {
        guard let item = items[safe: index] else { return }
        selectedTarget = item.target
        needsDisplay = true
        onSelectTarget?(item.target)
    }

    private func tabRect(at idx: Int) -> NSRect {
        let track = trackRect
        let count = max(1, items.count)
        let innerW = max(1, track.width - 4)
        let segW = innerW / CGFloat(count)
        return NSRect(
            x: track.minX + 2 + CGFloat(idx) * segW,
            y: track.minY + 2,
            width: segW,
            height: max(12, track.height - 4)
        )
    }

    private func tabIndex(at point: NSPoint) -> Int? {
        let track = trackRect
        guard track.contains(point), !items.isEmpty else { return nil }
        let innerW = max(1, track.width - 4)
        let segW = innerW / CGFloat(items.count)
        let raw = Int(floor((point.x - track.minX - 2) / segW))
        return items.indices.contains(raw) ? raw : nil
    }

    public override func layout() {
        super.layout()
        let trailingEdge = bounds.width - DesignTokens.windowEdgeMargin
        let btnSize: CGFloat = 24
        let btnY = floor((bounds.height - btnSize) / 2)
        reloadButton.frame = NSRect(x: max(0, trailingEdge - btnSize), y: btnY, width: btnSize, height: btnSize)
    }

    // MARK: - 鼠标悬停与提示

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    public override func mouseEntered(with event: NSEvent) {
        let idx = tabIndex(at: convert(event.locationInWindow, from: nil))
        hoveredIndex = idx
        needsDisplay = true
        if let idx, let item = items[safe: idx] {
            GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: tabRect(at: idx))
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        let idx = tabIndex(at: convert(event.locationInWindow, from: nil))
        if idx != hoveredIndex {
            hoveredIndex = idx
            needsDisplay = true
            if let idx, let item = items[safe: idx] {
                GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: tabRect(at: idx))
            } else {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        GotooTooltipController.shared.hide(for: self)
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = tabIndex(at: pt), let item = items[safe: idx] {
            selectedTarget = item.target
            needsDisplay = true
            onSelectTarget?(item.target)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    // MARK: - 键盘与无障碍

    public override var acceptsFirstResponder: Bool {
        !items.isEmpty && !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override var canBecomeKeyView: Bool {
        !items.isEmpty && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        let isKeyboardFocus = !isCurrentEventMouseClick()
        showsKeyboardFocusRing = isKeyboardFocus
        needsDisplay = true
        if isKeyboardFocus, let idx = selectedIndex, let item = items[safe: idx] {
            GotooTooltipController.shared.showForFocus(text: item.tooltip, for: self, anchorRect: tabRect(at: idx))
        }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        GotooTooltipController.shared.hideForFocus(for: self)
        return super.resignFirstResponder()
    }

    private var selectedIndex: Int? {
        items.firstIndex { $0.target == selectedTarget }
    }

    public override func keyDown(with event: NSEvent) {
        guard !items.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let currentIdx = selectedIndex ?? 0
        if event.keyCode == 123 {  // Left arrow
            let next = max(0, currentIdx - 1)
            if next != currentIdx, let item = items[safe: next] {
                selectedTarget = item.target
                needsDisplay = true
                onSelectTarget?(item.target)
                GotooTooltipController.shared.showForFocus(text: item.tooltip, for: self, anchorRect: tabRect(at: next))
            }
            return
        }
        if event.keyCode == 124 {  // Right arrow
            let next = min(items.count - 1, currentIdx + 1)
            if next != currentIdx, let item = items[safe: next] {
                selectedTarget = item.target
                needsDisplay = true
                onSelectTarget?(item.target)
                GotooTooltipController.shared.showForFocus(text: item.tooltip, for: self, anchorRect: tabRect(at: next))
            }
            return
        }
        super.keyDown(with: event)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    public override func accessibilityLabel() -> String? { "右侧栏模式切换" }
    public override func accessibilityChildren() -> [Any]? {
        items.enumerated().map { idx, item in
            GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                localFrame: { [weak self] in self?.tabRect(at: idx) ?? .zero },
                label: { item.title },
                help: { item.tooltip.isEmpty ? nil : item.tooltip },
                value: { [weak self] in (self?.selectedTarget == item.target) ? 1 : 0 },
                isSelected: { [weak self] in self?.selectedTarget == item.target },
                onPress: { [weak self] in
                    guard let self, self.items.indices.contains(idx) else { return false }
                    self.selectedTarget = item.target
                    self.needsDisplay = true
                    self.onSelectTarget?(item.target)
                    return true
                }
            )
        }
    }

    // MARK: - 光学居中自绘

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let track = trackRect
        guard track.width > 4, track.height > 4 else { return }

        let trackPath = NSBezierPath(roundedRect: track, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        theme.tabTrackBackground.setFill()
        trackPath.fill()
        theme.hairline.scalingAlpha(by: theme.isDark ? 0.65 : 0.45).setStroke()
        trackPath.lineWidth = DesignTokens.strokeHairline
        trackPath.stroke()

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

        for (idx, item) in items.enumerated() {
            let rect = tabRect(at: idx)
            let isSelected = (item.target == selectedTarget)
            let isHovered = (idx == hoveredIndex)

            if isSelected {
                let pillRect = rect.insetBy(dx: 0.5, dy: 0.5)
                let pill = NSBezierPath(roundedRect: pillRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.30 : 0.10)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                (theme.isDark
                    ? (theme.surfaceRaised.blended(withFraction: 0.14, of: .white) ?? theme.surfaceRaised)
                    : theme.surfaceRaised).setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
                (theme.isDark ? theme.strokeStrong.withAlphaComponent(0.75) : theme.tabActiveBorder).setStroke()
                pill.lineWidth = DesignTokens.strokeHairline
                pill.stroke()
            } else if isHovered {
                theme.controlHover.setFill()
                NSBezierPath(
                    roundedRect: rect.insetBy(dx: 1, dy: 1),
                    xRadius: DesignTokens.radiusControl,
                    yRadius: DesignTokens.radiusControl
                ).fill()
            }

            let tint = isSelected ? theme.inkPrimary : theme.inkSecondary
            let weight: NSFont.Weight = isSelected ? .semibold : .medium
            let font = isSelected ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.5)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: tint,
            ]
            GotooTextMetrics.drawOpticallyCenteredIconAndText(
                symbolName: item.symbolName,
                symbolPointSize: 11.0,
                symbolWeight: weight,
                title: item.title,
                attributes: attrs,
                tint: tint,
                in: rect,
                horizontalInset: 6,
                spacing: 5,
                accessibilityDescription: item.title,
                isFlipped: false,
                backingScale: scale
            )
        }

        if showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(
                roundedRect: track.insetBy(dx: 1, dy: 1),
                xRadius: DesignTokens.radiusPanel,
                yRadius: DesignTokens.radiusPanel
            )
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}
