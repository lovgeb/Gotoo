import AppKit

/// 顶部标签栏（30pt 高）。
/// 顶部标签栏（32pt 高），包含胶囊标签轨道与标签页组上下文菜单。
@MainActor
public final class TabBarView: GotooFocusableView, NSSpringLoadingDestination, NSTextFieldDelegate {

    public weak var stateOverride: AppState?
    public var onSelectTab: ((UUID) -> Void)?
    public var onCloseTab: ((UUID) -> Void)?
    public var onDuplicateTab: ((UUID) -> Void)?
    public var onPinTab: ((UUID) -> Void)?
    public var onRenameTab: ((UUID, String?) -> Void)?
    public var onRequestRenameTab: ((UUID) -> Void)?
    public var onSetTabTint: ((UUID, TabTintColor?) -> Void)?
    public var onCloseOtherTabs: ((UUID) -> Void)?
    public var onCloseTabsToRight: ((UUID) -> Void)?
    public var onSaveTabGroup: (() -> Void)?
    public var onRestoreTabGroup: ((UUID) -> Void)?
    public var onNewTab: (() -> Void)?
    public var onMoveTab: ((Int, Int) -> Void)?
    public var onDetachTabToNewWindow: ((UUID) -> Void)?
    public var onCombineTabIntoActivePane: ((UUID, PaneDropEdge) -> Void)?
    public var onBeginTabDrag: ((WindowTab, Int, String, String, NSRect, NSPoint, NSPoint) -> Void)?
    public var onUpdateTabDrag: ((NSPoint) -> Void)?
    public var onEndTabDrag: ((NSPoint) -> Void)?
    public var onDropURLsToTab: ((UUID, [URL], Bool) -> Void)?

    public enum KeyboardFocusTarget: Equatable, Sendable {
        case closeTab(Int)
        case newTab
    }

    private enum TabReorderAction {
        case move(from: Int, to: Int)
    }

    private struct TabCombineMenuPayload {
        let tabID: UUID
        let edge: PaneDropEdge
    }

    private struct TabTintMenuPayload {
        let tabID: UUID
        let tintColor: TabTintColor?
    }

    private var inlineRenameField: NSTextField?
    private var inlineRenameTabID: UUID?
    private var isEndingInlineRename = false

    private var tabs: [WindowTab] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
    private var plusRect: NSRect = .zero
    private var hoverPoint: NSPoint?
    private var hoveredKey: String = ""
    private var dragStartIndex: Int?
    private var pendingDragTabID: UUID?
    private var pendingDragTabIndex: Int?
    private var pendingDragDownPoint: NSPoint = .zero
    private var isInteractiveTabDragging = false
    private var draggedTabID: UUID?
    private var dropInsertionIndex: Int?
    private var dropTargetTabID: UUID?
    private var springLoadingState = SpringLoadingState<UUID>()
    public private(set) var focusedActionTarget: KeyboardFocusTarget?
    public private(set) var focusedSlotIndex: Int?
    public private(set) var typographyTier: TypographyTier = .standard
    public var renderedTabIDsForTesting: [UUID] { tabs.map(\.id) }
    public var renderedActiveTabIDForTesting: UUID? { activeID }

    public static func allowedMoveRange(forIndex index: Int, in tabs: [WindowTab]) -> ClosedRange<Int>? {
        guard tabs.indices.contains(index) else { return nil }
        let pinned = tabs[index].isPinned
        var lower = index
        while lower > 0 && tabs[lower - 1].isPinned == pinned {
            lower -= 1
        }
        var upper = index
        while upper + 1 < tabs.count && tabs[upper + 1].isPinned == pinned {
            upper += 1
        }
        return lower...upper
    }

    public func setTabDragFeedback(draggingTabID: UUID?, insertionIndex: Int?) {
        let clampedInsertion: Int? = insertionIndex.map { min(max(0, $0), tabs.count) }
        if draggedTabID != draggingTabID || dropInsertionIndex != clampedInsertion {
            draggedTabID = draggingTabID
            dropInsertionIndex = clampedInsertion
            needsDisplay = true
        }
    }

    public func clearTabDragFeedback() {
        setTabDragFeedback(draggingTabID: nil, insertionIndex: nil)
    }

    public func hitTestInsertionIndex(
        at point: NSPoint,
        movingTab: WindowTab,
        sameWindow: Bool
    ) -> Int {
        recomputeRects()
        guard !tabs.isEmpty, !tabRects.isEmpty else { return 0 }

        if sameWindow {
            let currentIdx = tabs.firstIndex(where: { $0.id == movingTab.id }) ?? 0
            let range = Self.allowedMoveRange(forIndex: currentIdx, in: tabs) ?? currentIdx...currentIdx
            for k in range where k < currentIdx {
                if let rect = tabRects[safe: k]?.rect, point.x < rect.midX {
                    return k
                }
            }
            for k in range.reversed() where k > currentIdx {
                if let rect = tabRects[safe: k]?.rect, point.x > rect.midX {
                    return k
                }
            }
            return currentIdx
        }

        let pinnedCount = tabs.prefix(while: \.isPinned).count
        let minIdx = movingTab.isPinned ? 0 : pinnedCount
        let maxIdx = movingTab.isPinned ? pinnedCount : tabs.count
        for k in minIdx..<maxIdx {
            if let rect = tabRects[safe: k]?.rect, point.x < rect.midX {
                return k
            }
        }
        return maxIdx
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        recomputeRects()
        needsDisplay = true
    }

    public func applyTheme() {
        recomputeRects()
        needsLayout = true
        needsDisplay = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var isKeyboardFocusable: Bool { !tabs.isEmpty }
    public override var focusRingCornerRadius: CGFloat { 7 }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            recomputeRects()
            if let activeID, let idx = tabs.firstIndex(where: { $0.id == activeID }) {
                focusedSlotIndex = idx
            } else {
                focusedSlotIndex = tabs.isEmpty ? nil : 0
            }
            syncFocusedActionTargetFromSlot(showTooltip: showsKeyboardFocusRing)
            needsDisplay = true
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusedSlotIndex = nil
            focusedActionTarget = nil
            GotooTooltipController.shared.hideForFocus(for: self)
            needsDisplay = true
        }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let totalSlots = tabs.count + 1
        guard totalSlots >= 1 else {
            super.keyDown(with: event)
            return
        }

        if mods.isEmpty && event.keyCode == 123 {  // Left arrow
            let current = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            focusedSlotIndex = (current - 1 + totalSlots) % totalSlots
            syncFocusedActionTargetFromSlot(showTooltip: true)
            needsDisplay = true
            return
        }
        if mods.isEmpty && event.keyCode == 124 {  // Right arrow
            let current = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            focusedSlotIndex = (current + 1) % totalSlots
            syncFocusedActionTargetFromSlot(showTooltip: true)
            needsDisplay = true
            return
        }
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {  // Delete / Forward Delete
            let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            if let tab = tabs[safe: idx], !tab.isPinned && tabs.count > 1 {
                GotooTooltipController.shared.hide(for: self)
                onCloseTab?(tab.id)
                return
            }
        }
        if mods.isEmpty && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            GotooTooltipController.shared.hide(for: self)
        }
        super.keyDown(with: event)
    }

    private func syncFocusedActionTargetFromSlot(showTooltip: Bool) {
        guard let idx = focusedSlotIndex else {
            focusedActionTarget = nil
            if showTooltip { GotooTooltipController.shared.hideForFocus(for: self) }
            return
        }
        if idx == tabs.count {
            focusedActionTarget = .newTab
        } else if let tab = tabs[safe: idx], !tab.isPinned && tabs.count > 1 {
            focusedActionTarget = .closeTab(idx)
        } else {
            focusedActionTarget = nil
        }
        if showTooltip {
            showTooltipForFocusedAction()
        }
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
        if let tab = tabs[safe: idx] {
            onSelectTab?(tab.id)
            return true
        }
        if idx == tabs.count {
            onNewTab?()
            return true
        }
        return false
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
        let targetTab = tabs[safe: idx]
        let menu = buildContextMenu(for: targetTab)
        let anchorRect: NSRect
        if let item = tabRects[safe: idx] {
            anchorRect = item.rect
        } else {
            anchorRect = plusRect
        }
        menu.popUp(positioning: nil, at: NSPoint(x: anchorRect.minX, y: anchorRect.minY), in: self)
        return true
    }

    public func setTabs(_ newTabs: [WindowTab], activeID newActiveID: UUID?) {
        if let editingID = inlineRenameTabID, !newTabs.contains(where: { $0.id == editingID }) {
            endInlineRename(commit: false)
        }
        let tabsChanged = tabs.map(\.id) != newTabs.map(\.id)
        let activeChanged = activeID != newActiveID
        tabs = newTabs
        activeID = newActiveID
        if let current = focusedSlotIndex {
            let maxSlot = tabs.count
            focusedSlotIndex = tabs.isEmpty ? nil : min(current, maxSlot)
        }
        recomputeRects()
        needsDisplay = true
        if tabsChanged {
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        if activeChanged {
            NSAccessibility.post(element: self, notification: .valueChanged)
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
    }

    public override func layout() {
        super.layout()
        recomputeRects()
    }

    internal var tabRectsForTesting: [NSRect] { tabRects.map(\.rect) }
    internal var plusRectForTesting: NSRect { plusRect }
    internal func closeHitRectForTesting(at index: Int) -> NSRect? {
        guard let item = tabRects[safe: index] else { return nil }
        return closeHitRect(for: item.rect)
    }

    private func closeHitRect(for tabRect: NSRect) -> NSRect {
        let side = DesignTokens.minPointerTarget
        return NSRect(
            x: tabRect.maxX - side,
            y: floor(tabRect.midY - side / 2),
            width: side,
            height: side
        )
    }

    private func recomputeRects() {
        tabRects.removeAll()
        let target = max(
            DesignTokens.minPointerTarget,
            min(max(DesignTokens.minPointerTarget, bounds.height - 6), ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale))
        )
        let plusWidth: CGFloat = target + 2
        let trackLeft: CGFloat = 8
        let trackRight: CGFloat = max(trackLeft + 80, bounds.width - DesignTokens.windowEdgeMargin)
        let available = max(60, trackRight - trackLeft - plusWidth - 8)
        let count = max(1, tabs.count)
        let rawPerTab = floor((available - CGFloat(count - 1) * 4) / CGFloat(count))
        let perTab = min(196, max(54, rawPerTab))

        var x = trackLeft + 3
        let y: CGFloat = 4
        let h: CGFloat = max(target, bounds.height - 8)
        for tab in tabs {
            let idealW = tab.isPinned ? min(perTab, 120) : perTab
            let remaining = (trackRight - plusWidth - 4) - x
            let w = max(48, min(idealW, remaining))
            tabRects.append((tab.id, NSRect(x: x, y: y, width: w, height: h)))
            x += w + 4
        }
        plusRect = NSRect(
            x: min(trackRight - target - 1, x + 2),
            y: floor((bounds.height - target) / 2),
            width: target,
            height: target
        )
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        let nextKey = hoverStateKey(at: pt)
        if nextKey != hoveredKey {
            hoveredKey = nextKey
            needsDisplay = true
            if nextKey == "plus" {
                GotooTooltipController.shared.schedule(
                    text: GotooTooltipController.tooltipText("新建标签页", action: .newTab),
                    for: self,
                    anchorRect: plusRect
                )
            } else if nextKey.hasPrefix("close-"),
                let idx = Int(nextKey.dropFirst("close-".count)),
                let item = tabRects[safe: idx],
                let tab = tabs[safe: idx],
                !tab.isPinned && tabs.count > 1
            {
                let closeRect = closeHitRect(for: item.rect)
                GotooTooltipController.shared.schedule(
                    text: GotooTooltipController.tooltipText("关闭标签页", action: .closeTab),
                    for: self,
                    anchorRect: closeRect
                )
            } else {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        if !hoveredKey.isEmpty {
            hoveredKey = ""
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    private func showTooltipForFocusedAction() {
        recomputeRects()
        guard let target = focusedActionTarget else {
            GotooTooltipController.shared.hideForFocus(for: self)
            return
        }
        switch target {
        case .newTab:
            GotooTooltipController.shared.showForFocus(
                text: GotooTooltipController.tooltipText("新建标签页", action: .newTab),
                for: self,
                anchorRect: plusRect
            )
        case .closeTab(let idx):
            if let item = tabRects[safe: idx],
                let tab = tabs[safe: idx],
                !tab.isPinned && tabs.count > 1
            {
                let closeRect = closeHitRect(for: item.rect)
                GotooTooltipController.shared.showForFocus(
                    text: GotooTooltipController.tooltipText("关闭标签页", action: .closeTab),
                    for: self,
                    anchorRect: closeRect
                )
            } else {
                GotooTooltipController.shared.hideForFocus(for: self)
            }
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    private func hoverStateKey(at pt: NSPoint) -> String {
        if plusRect.contains(pt) { return "plus" }
        for (idx, item) in tabRects.enumerated() where item.rect.contains(pt) {
            return closeHitRect(for: item.rect).contains(pt) ? "close-\(idx)" : "tab-\(idx)"
        }
        return ""
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = (stateOverride ?? AppState.activeWindowState).resolvedTheme
        theme.tabBarBackground.setFill()
        bounds.fill()

        recomputeRects()

        // tabContainer 胶囊轨道
        let trackRect = NSRect(x: 8, y: 3, width: max(40, bounds.width - 8 - DesignTokens.windowEdgeMargin), height: max(20, bounds.height - 6))
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        theme.tabTrackBackground.setFill()
        trackPath.fill()

        for (index, item) in tabRects.enumerated() {
            guard let tab = tabs[safe: index] else { continue }
            let rect = item.rect
            let isActive = (tab.id == activeID)
            let isHovered = hoverPoint.map { rect.contains($0) } ?? false
            let isDropTarget = (tab.id == dropTargetTabID)
            let springHighlight: NSSpringLoadingHighlight =
                (tab.id == springLoadingState.target) ? springLoadingState.highlight : .none
            let isDraggingSource = (tab.id == draggedTabID)

            let pill = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
            if isDraggingSource {
                theme.accent.withAlphaComponent(theme.isDark ? 0.16 : 0.08).setFill()
                pill.fill()
                let dashed = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
                let pattern: [CGFloat] = [3, 3]
                dashed.setLineDash(pattern, count: 2, phase: 0)
                dashed.lineWidth = 1.0
                theme.accent.withAlphaComponent(0.6).setStroke()
                dashed.stroke()
            } else if springHighlight == .emphasized {
                theme.accent.withAlphaComponent(0.28).setFill()
                pill.fill()
                theme.accent.setStroke()
                pill.lineWidth = 2.0
                pill.stroke()
            } else if isDropTarget || springHighlight != .none {
                theme.accent.withAlphaComponent(0.18).setFill()
                pill.fill()
                theme.accent.setStroke()
                pill.lineWidth = 1.5
                pill.stroke()
            } else if isActive {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.30 : 0.11)
                shadow.shadowBlurRadius = 3
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                theme.surfaceRaised.setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
                if let tint = tab.tintColor {
                    tint.pillFillColor(for: theme, isActive: true, isHovered: isHovered).setFill()
                    pill.fill()
                    tint.pillBorderColor(for: theme, isActive: true).setStroke()
                } else {
                    theme.tabActiveBorder.setStroke()
                }
                pill.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
                pill.stroke()
            } else if let tint = tab.tintColor {
                tint.pillFillColor(for: theme, isActive: false, isHovered: isHovered).setFill()
                pill.fill()
                tint.pillBorderColor(for: theme, isActive: false).setStroke()
                pill.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
                pill.stroke()
            } else if isHovered {
                theme.controlHover.setFill()
                pill.fill()
            }

            let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

            // 预留多窗格小指示器或固定图钉宽度，先绘制标题以取得光学中线后再统一对齐图标
            let iconLeadingX = rect.minX + 10
            var textStartX = iconLeadingX
            var layoutIconW: CGFloat = 0
            let isMultiPaneTab = tab.isMultiPane
            let multiLayoutSymbol =
                tab.customSplitTree != nil
                ? (tab.effectiveSplitTree.matchingPresetLayout()?.symbol ?? "rectangle.split.3x1")
                : tab.layout.symbol
            let multiLayoutDesc = tab.customSplitTree != nil ? "自由组合布局" : tab.layout.localizedTitle
            if tab.isPinned {
                textStartX += 13
            } else if isMultiPaneTab,
                let styled = GotooSymbolMetrics.configuredImage(multiLayoutSymbol, pointSize: 10, weight: .medium)
            {
                layoutIconW = max(10, GotooSymbolMetrics.inkBounds(for: multiLayoutSymbol, pointSize: 10, weight: .medium, image: styled).width)
                textStartX += layoutIconW + 5
            }

            let dotDiameter: CGFloat = 6
            let dotGap: CGFloat = 5
            let dotX: CGFloat? = tab.tintColor != nil ? textStartX : nil
            if dotX != nil {
                textStartX += dotDiameter + dotGap
            }

            let showClose = (isActive || isHovered) && !tab.isPinned && tabs.count > 1 && !isDraggingSource
            let trailingReserve: CGFloat = showClose ? DesignTokens.minPointerTarget : 8
            let textEndX = rect.maxX - trailingReserve
            let typeScale = DesignTokens.typography(for: typographyTier)
            let textColor: NSColor
            if isDraggingSource {
                textColor = theme.inkSecondary
            } else if isActive {
                textColor = theme.inkPrimary
            } else {
                textColor = theme.inkSecondary
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isActive ? typeScale.chromeTabMediumFont : typeScale.chromeTabRegularFont,
                .foregroundColor: textColor,
            ]
            let isEditingThisTab = inlineRenameTabID == tab.id
            let textMidY: CGFloat
            if isEditingThisTab {
                textMidY = rect.midY
            } else {
                textMidY = GotooTextMetrics.drawOpticallyCenteredText(
                    tab.displayTitle,
                    attributes: attrs,
                    in: NSRect(x: textStartX, y: rect.minY, width: max(16, textEndX - textStartX), height: rect.height),
                    isFlipped: false,
                    backingScale: scale
                )
            }

            if let tint = tab.tintColor, let dotX {
                let dotY = floor((textMidY - dotDiameter * 0.5) * scale) / scale
                let dotRect = NSRect(x: dotX, y: dotY, width: dotDiameter, height: dotDiameter)
                tint.dotColor(for: theme).setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            if tab.isPinned {
                let pinRect = NSRect(x: iconLeadingX - 1, y: textMidY - 6, width: 11, height: 12)
                GotooSymbolMetrics.drawCenteredSymbol(
                    "pin.fill",
                    pointSize: 8.5,
                    weight: .semibold,
                    tint: theme.accent,
                    in: pinRect,
                    accessibilityDescription: "已固定",
                    backingScale: scale,
                    isFlipped: false
                )
            } else if isMultiPaneTab, layoutIconW > 0 {
                let layoutRect = NSRect(x: iconLeadingX, y: textMidY - rect.height / 2, width: layoutIconW, height: rect.height)
                GotooSymbolMetrics.drawCenteredSymbol(
                    multiLayoutSymbol,
                    pointSize: 10,
                    weight: .medium,
                    tint: isActive ? theme.accent : theme.inkTertiary,
                    in: layoutRect,
                    accessibilityDescription: multiLayoutDesc,
                    backingScale: scale,
                    isFlipped: false
                )
            }

            if showClose {
                let closeHit = closeHitRect(for: rect)
                let closeVisualRect = NSRect(x: closeHit.midX - 8, y: textMidY - 8, width: 16, height: 16)
                let closeHover = hoverPoint.map { closeHit.contains($0) } ?? false
                if closeHover {
                    theme.controlPressed.setFill()
                    NSBezierPath(roundedRect: closeVisualRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro).fill()
                }
                GotooSymbolMetrics.drawCenteredSymbol(
                    "xmark",
                    pointSize: 9,
                    weight: .semibold,
                    tint: theme.inkSecondary,
                    in: closeVisualRect,
                    accessibilityDescription: "关闭标签",
                    backingScale: scale,
                    isFlipped: false
                )
            }
        }

        // 末尾 + 新建标签页按钮
        let plusHovered = hoverPoint.map { plusRect.contains($0) } ?? false
        if plusHovered {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: plusRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl).fill()
        }
        GotooSymbolMetrics.drawCenteredSymbol(
            "plus",
            pointSize: 12,
            weight: .medium,
            tint: theme.inkSecondary,
            in: plusRect,
            accessibilityDescription: "新建标签",
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )

        if let insertionIndex = dropInsertionIndex {
            let insertX: CGFloat
            if tabRects.isEmpty || insertionIndex <= 0 {
                insertX = (tabRects.first?.rect.minX ?? (trackRect.minX + 6)) - 2
            } else if insertionIndex >= tabRects.count {
                insertX = (tabRects.last?.rect.maxX ?? (trackRect.minX + 6)) + 2
            } else {
                insertX = 0.5 * (tabRects[insertionIndex - 1].rect.maxX + tabRects[insertionIndex].rect.minX)
            }
            let barRect = NSRect(x: insertX - 1.25, y: trackRect.minY + 4, width: 2.5, height: max(10, trackRect.height - 8))
            theme.accent.setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 1.25, yRadius: 1.25).fill()
            let topCap = NSRect(x: insertX - 2.5, y: barRect.maxY - 2, width: 5, height: 5)
            let bottomCap = NSRect(x: insertX - 2.5, y: barRect.minY - 3, width: 5, height: 5)
            NSBezierPath(ovalIn: topCap).fill()
            NSBezierPath(ovalIn: bottomCap).fill()
        }

        if isKeyboardFocused {
            let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            if let item = tabRects[safe: idx] {
                Self.drawFocusRing(in: item.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 7)
            } else if idx == tabs.count {
                Self.drawFocusRing(in: plusRect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 5)
            } else {
                drawKeyboardFocusRingIfNeeded()
            }
        }
    }

    public override func mouseDown(with event: NSEvent) {
        focusedActionTarget = nil
        focusedSlotIndex = nil
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        let pt = convert(event.locationInWindow, from: nil)
        if plusRect.contains(pt) {
            onNewTab?()
            return
        }
        for (index, item) in tabRects.enumerated() where item.rect.contains(pt) {
            guard let tab = tabs[safe: index] else { return }
            let closeRect = closeHitRect(for: item.rect)
            if closeRect.contains(pt) && !tab.isPinned && tabs.count > 1 {
                onCloseTab?(tab.id)
                return
            }
            if event.clickCount == 2 {
                dragStartIndex = nil
                pendingDragTabID = nil
                pendingDragTabIndex = nil
                isInteractiveTabDragging = false
                beginInlineRename(for: tab.id)
                return
            }
            dragStartIndex = index
            pendingDragTabID = tab.id
            pendingDragTabIndex = index
            pendingDragDownPoint = pt
            isInteractiveTabDragging = false
            return
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let tabID = pendingDragTabID else { return }
        let pt = convert(event.locationInWindow, from: nil)

        if !isInteractiveTabDragging {
            let distance = hypot(pt.x - pendingDragDownPoint.x, pt.y - pendingDragDownPoint.y)
            guard distance >= TabDragGeometry.dragThreshold else { return }
            guard let tabIdx = tabs.firstIndex(where: { $0.id == tabID }),
                let tab = tabs[safe: tabIdx]
            else {
                pendingDragTabID = nil
                pendingDragTabIndex = nil
                return
            }
            recomputeRects()
            guard let item = tabRects[safe: tabIdx] else { return }
            isInteractiveTabDragging = true
            let tabRectInWindow = convert(item.rect, to: nil)
            let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            let symbol =
                tab.isMultiPane
                ? (tab.customSplitTree != nil
                    ? (tab.effectiveSplitTree.matchingPresetLayout()?.symbol ?? "rectangle.split.3x1")
                    : tab.layout.symbol)
                : "folder.fill"
            onBeginTabDrag?(
                tab,
                tabIdx,
                tab.displayTitle,
                symbol,
                tabRectInWindow,
                event.locationInWindow,
                screenPoint
            )
            return
        }

        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        onUpdateTabDrag?(screenPoint)
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateTabDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateTabDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        setDropTargetTabID(nil)
        needsDisplay = true
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        springLoadingState.exit()
        setDropTargetTabID(nil)
        needsDisplay = true
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        setDropTargetTabID(nil)
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            springLoadingState.exit()
            setDropTargetTabID(nil)
            needsDisplay = true
        }
        let pt = convert(sender.draggingLocation, from: nil)
        guard let item = tabRects.first(where: { $0.rect.contains(pt) }),
            let tab = tabs.first(where: { $0.id == item.id }),
            let dest = tab.activePane?.currentURL
        else {
            return false
        }
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        guard !FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy).isEmpty else {
            return false
        }
        onDropURLsToTab?(tab.id, urls, isCopy)
        return true
    }

    private func springLoadingTargetTabID(for draggingInfo: NSDraggingInfo) -> UUID? {
        let urls = FileDragDrop.fileURLs(from: draggingInfo)
        let promises = urls.isEmpty ? FileDragDrop.filePromiseReceivers(from: draggingInfo) : []
        guard !urls.isEmpty || !promises.isEmpty else { return nil }
        let pt = convert(draggingInfo.draggingLocation, from: nil)
        guard let item = tabRects.first(where: { $0.rect.contains(pt) }),
            item.id != activeID
        else {
            return nil
        }
        return item.id
    }

    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetTabID(for: draggingInfo)
        let options = springLoadingState.enter(target: target)
        needsDisplay = true
        return options
    }

    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetTabID(for: draggingInfo)
        let (options, targetChanged) = springLoadingState.update(target: target)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            needsDisplay = true
        }
        return options
    }

    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if springLoadingState.updateHighlight(draggingInfo.springLoadingHighlight) {
            needsDisplay = true
        }
    }

    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let target = springLoadingState.activate(activated)
        needsDisplay = true
        if let tabID = target, tabID != activeID {
            onSelectTab?(tabID)
        }
    }

    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingState.exit()
        needsDisplay = true
    }

    private func validateTabDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pt = convert(sender.draggingLocation, from: nil)
        guard let item = tabRects.first(where: { $0.rect.contains(pt) }),
            let tab = tabs.first(where: { $0.id == item.id }),
            let dest = tab.activePane?.currentURL
        else {
            setDropTargetTabID(nil)
            return []
        }
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
        setDropTargetTabID(op.isEmpty ? nil : tab.id)
        return op
    }

    private func setDropTargetTabID(_ id: UUID?) {
        if dropTargetTabID != id {
            dropTargetTabID = id
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        defer {
            dragStartIndex = nil
            pendingDragTabID = nil
            pendingDragTabIndex = nil
            isInteractiveTabDragging = false
        }
        let wasDragging = isInteractiveTabDragging
        let clickedID = pendingDragTabID
        let fromIdx = dragStartIndex ?? pendingDragTabIndex
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation

        if wasDragging {
            if let onEndTabDrag {
                onEndTabDrag(screenPoint)
                return
            }
            if let fromIdx {
                let pt = convert(event.locationInWindow, from: nil)
                for (idx, item) in tabRects.enumerated() where item.rect.contains(pt) && idx != fromIdx {
                    onMoveTab?(fromIdx, idx)
                    return
                }
            }
            return
        }

        if let clickedID {
            if clickedID != activeID {
                onSelectTab?(clickedID)
            }
            return
        }

        guard let fromIdx else { return }
        let pt = convert(event.locationInWindow, from: nil)
        for (idx, item) in tabRects.enumerated() where item.rect.contains(pt) && idx != fromIdx {
            onMoveTab?(fromIdx, idx)
            return
        }
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let targetTab = tabRects.first(where: { $0.rect.contains(pt) }).flatMap { item in
            tabs.first(where: { $0.id == item.id })
        }
        return buildContextMenu(for: targetTab)
    }

    public func contextMenuForTesting(for targetTab: WindowTab?) -> NSMenu {
        buildContextMenu(for: targetTab)
    }

    public func beginInlineRename(for tabID: UUID) {
        endInlineRename(commit: false)
        recomputeRects()
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard let tabRect = tabRects.first(where: { $0.id == tabID })?.rect, window != nil else {
            onRequestRenameTab?(tabID)
            return
        }
        let field = NSTextField(frame: tabRect.insetBy(dx: 8, dy: 1))
        field.cell = VerticallyCenteredTextFieldCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = DesignTokens.typography(for: typographyTier).chromeTabMediumFont
        field.textColor = AppState.shared.resolvedTheme.inkPrimary
        field.stringValue = tab.customTitle ?? tab.displayTitle
        field.delegate = self
        field.setAccessibilityLabel(GotooL10n.text("tabBar.inlineRename.a11y", defaultValue: "Rename Tab"))
        addSubview(field)
        inlineRenameField = field
        inlineRenameTabID = tabID
        needsDisplay = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    public func endInlineRename(commit: Bool) {
        guard !isEndingInlineRename else { return }
        guard let field = inlineRenameField, let tabID = inlineRenameTabID else { return }
        isEndingInlineRename = true
        defer { isEndingInlineRename = false }

        let submittedText = field.stringValue
        inlineRenameField = nil
        inlineRenameTabID = nil
        field.delegate = nil
        field.removeFromSuperview()
        needsDisplay = true

        if commit {
            onRenameTab?(tabID, submittedText)
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endInlineRename(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endInlineRename(commit: false)
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard inlineRenameField != nil else { return }
        endInlineRename(commit: true)
    }

    private func buildContextMenu(for targetTab: WindowTab?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(makeItem("新建标签页", #selector(actNewTab), targetID: nil, actionID: .newTab))
        if let tab = targetTab {
            menu.addItem(.separator())
            let renameItem = makeItem(
                GotooL10n.text("tabBar.contextMenu.renameTab", defaultValue: "Rename Tab…"),
                #selector(actRenameTab(_:)),
                targetID: tab.id
            )
            renameItem.toolTip = GotooL10n.text("tabBar.contextMenu.renameTabTooltip", defaultValue: "Set a custom label for this tab")
            menu.addItem(renameItem)
            if let customTitle = tab.customTitle, !customTitle.isEmpty {
                let resetItem = makeItem(
                    GotooL10n.text("tabBar.contextMenu.resetTabName", defaultValue: "Reset Tab Name"),
                    #selector(actResetTabName(_:)),
                    targetID: tab.id
                )
                resetItem.toolTip = GotooL10n.text("tabBar.contextMenu.resetTabNameTooltip", defaultValue: "Restore the folder name for this tab")
                menu.addItem(resetItem)
            }
            let colorMenuItem = NSMenuItem(
                title: GotooL10n.text("tabBar.contextMenu.tabColor", defaultValue: "Tab Color"),
                action: nil,
                keyEquivalent: ""
            )
            let colorSubmenu = NSMenu()
            colorSubmenu.autoenablesItems = false
            let noneItem = NSMenuItem(
                title: GotooL10n.text("tabBar.contextMenu.tabColorNone", defaultValue: "None"),
                action: #selector(actSetTabTint(_:)),
                keyEquivalent: ""
            )
            noneItem.target = self
            noneItem.representedObject = TabTintMenuPayload(tabID: tab.id, tintColor: nil)
            noneItem.state = tab.tintColor == nil ? .on : .off
            colorSubmenu.addItem(noneItem)
            colorSubmenu.addItem(.separator())
            for color in TabTintColor.allCases {
                let item = NSMenuItem(title: color.localizedName, action: #selector(actSetTabTint(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = TabTintMenuPayload(tabID: tab.id, tintColor: color)
                item.image = color.menuSwatchImage()
                item.state = tab.tintColor == color ? .on : .off
                colorSubmenu.addItem(item)
            }
            colorMenuItem.submenu = colorSubmenu
            menu.addItem(colorMenuItem)
            menu.addItem(.separator())
            menu.addItem(makeItem("复制标签页", #selector(actDuplicate(_:)), targetID: tab.id))
            menu.addItem(makeItem(tab.isPinned ? "取消固定标签页" : "固定标签页", #selector(actPin(_:)), targetID: tab.id))
            let detachItem = makeItem("移至新窗口", #selector(actDetachToNewWindow(_:)), targetID: tab.id)
            detachItem.isEnabled = tabs.count > 1
            detachItem.toolTip = tabs.count > 1 ? "将此标签页拆出为独立窗口" : "当前窗口仅有一个标签页"
            menu.addItem(detachItem)

            let activeTab = activeID.flatMap { aid in tabs.first(where: { $0.id == aid }) }
            let canCombineWithActive =
                tab.id != activeID
                && ((activeTab?.visiblePaneCount ?? 0) + tab.visiblePaneCount <= WindowTab.maxFreeLayoutPaneCount)
            if canCombineWithActive {
                let combineItem = NSMenuItem(title: "与当前窗格分屏组合", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                for edge in [PaneDropEdge.left, .right, .top, .bottom] {
                    let edgeItem = NSMenuItem(
                        title: edge.displayName,
                        action: #selector(actCombineWithActivePane(_:)),
                        keyEquivalent: ""
                    )
                    edgeItem.target = self
                    edgeItem.representedObject = TabCombineMenuPayload(tabID: tab.id, edge: edge)
                    edgeItem.toolTip = "将「\(tab.displayTitle)」合并到当前活动标签页的\(edge.displayName)"
                    sub.addItem(edgeItem)
                }
                combineItem.submenu = sub
                menu.addItem(combineItem)
            }
            if let tabIndex = tabs.firstIndex(where: { $0.id == tab.id }) {
                menu.addItem(.separator())
                addReorderMenuItems(to: menu, forTabAt: tabIndex)
            }
            menu.addItem(.separator())
            menu.addItem(makeItem("关闭标签页", #selector(actClose(_:)), targetID: tab.id, actionID: .closeTab))
            menu.addItem(makeItem("关闭其他标签页", #selector(actCloseOthers(_:)), targetID: tab.id))
            menu.addItem(makeItem("关闭右侧标签页", #selector(actCloseRight(_:)), targetID: tab.id))
        }
        menu.addItem(.separator())
        menu.addItem(makeItem("保存当前为标签页组…", #selector(actSaveGroup), targetID: nil))
        let groups = (stateOverride ?? AppState.activeWindowState).settings.tabGroups
        if !groups.isEmpty {
            let restoreItem = NSMenuItem(title: "恢复标签页组", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for g in groups {
                let gi = NSMenuItem(title: "\(g.name) (\(g.tabs.count))", action: #selector(actRestoreGroup(_:)), keyEquivalent: "")
                gi.target = self
                gi.representedObject = g.id
                sub.addItem(gi)
            }
            restoreItem.submenu = sub
            menu.addItem(restoreItem)
        }
        return menu
    }

    private func makeItem(_ title: String, _ sel: Selector, targetID: UUID?, actionID: ShortcutActionID? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        item.representedObject = targetID
        if let actionID {
            item.applyShortcut(actionID)
        }
        return item
    }

    public func reorderMenu(forTabAt index: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addReorderMenuItems(to: menu, forTabAt: index)
        return menu
    }

    private func addReorderMenuItems(to menu: NSMenu, forTabAt index: Int) {
        let range = Self.allowedMoveRange(forIndex: index, in: tabs) ?? index...index
        let canMoveLeft = index > range.lowerBound
        let canMoveRight = index < range.upperBound

        menu.addItem(
            makeReorderItem(
                "向左移动标签页",
                from: index,
                to: max(range.lowerBound, index - 1),
                enabled: canMoveLeft
            ))
        menu.addItem(
            makeReorderItem(
                "向右移动标签页",
                from: index,
                to: min(range.upperBound, index + 1),
                enabled: canMoveRight
            ))
        menu.addItem(
            makeReorderItem(
                "移至最前",
                from: index,
                to: range.lowerBound,
                enabled: canMoveLeft
            ))
        menu.addItem(
            makeReorderItem(
                "移至最后",
                from: index,
                to: range.upperBound,
                enabled: canMoveRight
            ))
    }

    private func makeReorderItem(_ title: String, from: Int, to: Int, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(actMoveTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = TabReorderAction.move(from: from, to: to)
        item.isEnabled = enabled
        item.toolTip = title
        return item
    }

    @objc private func actMoveTab(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? TabReorderAction else { return }
        switch action {
        case .move(let from, let to):
            onMoveTab?(from, to)
        }
    }

    @objc private func actNewTab() { onNewTab?() }
    @objc private func actRenameTab(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID {
            beginInlineRename(for: id)
        }
    }
    @objc private func actResetTabName(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID {
            onRenameTab?(id, nil)
        }
    }
    @objc private func actSetTabTint(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? TabTintMenuPayload else { return }
        onSetTabTint?(payload.tabID, payload.tintColor)
    }
    @objc private func actDuplicate(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDuplicateTab?(id) } }
    @objc private func actPin(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onPinTab?(id) } }
    @objc private func actDetachToNewWindow(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDetachTabToNewWindow?(id) } }
    @objc private func actCombineWithActivePane(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? TabCombineMenuPayload else { return }
        onCombineTabIntoActivePane?(payload.tabID, payload.edge)
    }
    @objc private func actClose(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseTab?(id) } }
    @objc private func actCloseOthers(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseOtherTabs?(id) } }
    @objc private func actCloseRight(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseTabsToRight?(id) } }
    @objc private func actSaveGroup() { onSaveTabGroup?() }
    @objc private func actRestoreGroup(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRestoreTabGroup?(id) } }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    public override func accessibilityLabel() -> String? { "标签栏" }

    private func closeButtonRect(for tabRect: NSRect) -> NSRect {
        NSRect(x: tabRect.maxX - 20, y: tabRect.midY - 8, width: 16, height: 16)
    }

    private func makeTabProxyElements() -> [GotooAccessibilityProxyElement] {
        if tabRects.count != tabs.count {
            recomputeRects()
        }
        return tabRects.enumerated().compactMap { index, item -> GotooAccessibilityProxyElement? in
            guard let tab = tabs[safe: index] else { return nil }
            let tabID = tab.id
            let title = tab.displayTitle
            let tabRect = item.rect
            return GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                subrole: NSAccessibility.Subrole(rawValue: "AXTabButton"),
                localFrame: { [weak self] in
                    self?.tabRects.first(where: { $0.id == tabID })?.rect ?? tabRect
                },
                label: { title },
                value: { [weak self] in (self?.activeID == tabID) ? 1 : 0 },
                isSelected: { [weak self] in self?.activeID == tabID },
                onPress: { [weak self] in
                    self?.onSelectTab?(tabID)
                    return true
                }
            )
        }
    }

    public override func accessibilityTabs() -> [Any]? {
        makeTabProxyElements()
    }

    public override func accessibilityChildren() -> [Any]? {
        if tabRects.count != tabs.count {
            recomputeRects()
        }
        var children: [Any] = []
        let canCloseAny = tabs.count > 1
        for (index, item) in tabRects.enumerated() {
            guard let tab = tabs[safe: index] else { continue }
            let tabID = tab.id
            let title = tab.displayTitle
            let tabRect = item.rect
            let tabProxy = GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                subrole: NSAccessibility.Subrole(rawValue: "AXTabButton"),
                localFrame: { [weak self] in
                    self?.tabRects.first(where: { $0.id == tabID })?.rect ?? tabRect
                },
                label: { title },
                value: { [weak self] in (self?.activeID == tabID) ? 1 : 0 },
                isSelected: { [weak self] in self?.activeID == tabID },
                onPress: { [weak self] in
                    self?.onSelectTab?(tabID)
                    return true
                }
            )
            children.append(tabProxy)

            if !tab.isPinned && canCloseAny {
                let closeRect = closeButtonRect(for: tabRect)
                let closeProxy = GotooAccessibilityProxyElement(
                    hostView: self,
                    role: .button,
                    localFrame: { [weak self] in
                        guard let self else { return closeRect }
                        if let currentRect = self.tabRects.first(where: { $0.id == tabID })?.rect {
                            return self.closeButtonRect(for: currentRect)
                        }
                        return closeRect
                    },
                    label: { "关闭标签页：\(title)" },
                    help: { GotooTooltipController.tooltipText("关闭标签页", action: .closeTab) },
                    onPress: { [weak self] in
                        self?.onCloseTab?(tabID)
                        return true
                    }
                )
                children.append(closeProxy)
            }
        }

        let plusProxy = GotooAccessibilityProxyElement(
            hostView: self,
            role: .button,
            localFrame: { [weak self] in self?.plusRect ?? .zero },
            label: { "新建标签页" },
            help: { GotooTooltipController.tooltipText("新建标签页", action: .newTab) },
            onPress: { [weak self] in
                self?.onNewTab?()
                return true
            }
        )
        children.append(plusProxy)
        return children
    }
}
