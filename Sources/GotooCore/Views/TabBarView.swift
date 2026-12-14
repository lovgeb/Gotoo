import AppKit

/// 顶部标签栏（30pt 高）。
/// 顶部标签栏（32pt 高），包含胶囊标签轨道与标签页组上下文菜单。
@MainActor
public final class TabBarView: GotooFocusableView {

    public var onSelectTab: ((UUID) -> Void)?
    public var onCloseTab: ((UUID) -> Void)?
    public var onDuplicateTab: ((UUID) -> Void)?
    public var onPinTab: ((UUID) -> Void)?
    public var onCloseOtherTabs: ((UUID) -> Void)?
    public var onCloseTabsToRight: ((UUID) -> Void)?
    public var onSaveTabGroup: (() -> Void)?
    public var onRestoreTabGroup: ((UUID) -> Void)?
    public var onNewTab: (() -> Void)?
    public var onMoveTab: ((Int, Int) -> Void)?
    public var onDropURLsToTab: ((UUID, [URL], Bool) -> Void)?

    public enum KeyboardFocusTarget: Equatable, Sendable {
        case closeTab(Int)
        case newTab
    }

    private enum TabReorderAction {
        case move(from: Int, to: Int)
    }

    private var tabs: [WindowTab] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
    private var plusRect: NSRect = .zero
    private var hoverPoint: NSPoint?
    private var hoveredKey: String = ""
    private var dragStartIndex: Int?
    private var dropTargetTabID: UUID?
    public private(set) var focusedActionTarget: KeyboardFocusTarget?
    private let activeTabReorderBtn = IconToolButton(symbol: "ellipsis", tooltip: "调整当前标签页顺序")
    public private(set) var focusedSlotIndex: Int?
    public private(set) var typographyTier: TypographyTier = .standard

    public var activeTabReorderButtonForTesting: IconToolButton { activeTabReorderBtn }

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

        activeTabReorderBtn.symbolPointSize = 10
        activeTabReorderBtn.cornerRadius = 4
        activeTabReorderBtn.acceptsKeyboardFocus = true
        activeTabReorderBtn.setAccessibilityLabel("调整当前标签页顺序")
        activeTabReorderBtn.isHidden = true
        activeTabReorderBtn.onClick = { [weak self] in
            self?.presentActiveTabReorderMenu()
        }
        addSubview(activeTabReorderBtn)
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
            syncFocusedActionTargetFromSlot(showTooltip: !isCurrentEventMouseClick())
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

        if mods.isEmpty && event.keyCode == 123 { // Left arrow
            let current = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            focusedSlotIndex = (current - 1 + totalSlots) % totalSlots
            syncFocusedActionTargetFromSlot(showTooltip: true)
            needsDisplay = true
            return
        }
        if mods.isEmpty && event.keyCode == 124 { // Right arrow
            let current = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            focusedSlotIndex = (current + 1) % totalSlots
            syncFocusedActionTargetFromSlot(showTooltip: true)
            needsDisplay = true
            return
        }
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) { // Delete / Forward Delete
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

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    public override func accessibilityLabel() -> String? { "标签栏" }

    public func setTabs(_ newTabs: [WindowTab], activeID newActiveID: UUID?) {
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
        layoutActiveTabReorderButton()
    }

    private func layoutActiveTabReorderButton() {
        guard tabs.count > 1,
              let activeID,
              let activeIndex = tabs.firstIndex(where: { $0.id == activeID }),
              let item = tabRects[safe: activeIndex],
              let tab = tabs[safe: activeIndex],
              item.rect.width >= 68 else {
            if !activeTabReorderBtn.isHidden {
                activeTabReorderBtn.isHidden = true
            }
            if activeTabReorderBtn.frame != .zero {
                activeTabReorderBtn.frame = .zero
            }
            return
        }
        let showClose = !tab.isPinned && tabs.count > 1
        let btnSize: CGFloat = 16
        let closeReserve: CGFloat = showClose ? DesignTokens.minPointerTarget : 4
        let btnX = item.rect.maxX - closeReserve - btnSize - 2
        let btnY = round(item.rect.midY - btnSize / 2)
        let targetFrame = NSRect(x: btnX, y: btnY, width: btnSize, height: btnSize)
        if activeTabReorderBtn.frame != targetFrame {
            activeTabReorderBtn.frame = targetFrame
        }
        if activeTabReorderBtn.isHidden {
            activeTabReorderBtn.isHidden = false
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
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
                      !tab.isPinned && tabs.count > 1 {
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

    private var keyboardFocusTargets: [KeyboardFocusTarget] {
        var targets: [KeyboardFocusTarget] = []
        for (idx, tab) in tabs.enumerated() where !tab.isPinned && tabs.count > 1 {
            targets.append(.closeTab(idx))
        }
        targets.append(.newTab)
        return targets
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
               !tab.isPinned && tabs.count > 1 {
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
        let theme = AppState.shared.resolvedTheme
        theme.tabBarBackground.setFill()
        bounds.fill()

        recomputeRects()

        // tabContainer 胶囊轨道
        let trackRect = NSRect(x: 8, y: 3, width: max(40, bounds.width - 8 - DesignTokens.windowEdgeMargin), height: max(20, bounds.height - 6))
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 9, yRadius: 9)
        theme.tabTrackBackground.setFill()
        trackPath.fill()

        for (index, item) in tabRects.enumerated() {
            guard let tab = tabs[safe: index] else { continue }
            let rect = item.rect
            let isActive = (tab.id == activeID)
            let isHovered = hoverPoint.map { rect.contains($0) } ?? false
            let isDropTarget = (tab.id == dropTargetTabID)

            let pill = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            if isDropTarget {
                theme.accent.withAlphaComponent(0.18).setFill()
                pill.fill()
                theme.accent.setStroke()
                pill.lineWidth = 1.5
                pill.stroke()
            } else if isActive {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(theme.isDark ? 0.30 : 0.11)
                shadow.shadowBlurRadius = 3
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                theme.surfaceRaised.setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
                theme.tabActiveBorder.setStroke()
                pill.lineWidth = DesignTokens.strokeHairline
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
            if tab.isPinned {
                textStartX += 13
            } else if tab.layout != .single,
                      let styled = GotooSymbolMetrics.configuredImage(tab.layout.symbol, pointSize: 10, weight: .medium) {
                layoutIconW = max(10, GotooSymbolMetrics.inkBounds(for: tab.layout.symbol, pointSize: 10, weight: .medium, image: styled).width)
                textStartX += layoutIconW + 5
            }

            let showClose = (isActive || isHovered) && !tab.isPinned && tabs.count > 1
            let showInlineReorder = isActive && !activeTabReorderBtn.isHidden
            let trailingReserve: CGFloat = showClose
                ? (showInlineReorder ? DesignTokens.minPointerTarget + 20 : DesignTokens.minPointerTarget)
                : (showInlineReorder ? 22 : 8)
            let textEndX = rect.maxX - trailingReserve
            let typeScale = DesignTokens.typography(for: typographyTier)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isActive ? typeScale.chromeTabMediumFont : typeScale.chromeTabRegularFont,
                .foregroundColor: isActive ? theme.inkPrimary : theme.inkSecondary,
            ]
            let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
                tab.displayTitle,
                attributes: attrs,
                in: NSRect(x: textStartX, y: rect.minY, width: max(16, textEndX - textStartX), height: rect.height),
                isFlipped: false,
                backingScale: scale
            )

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
            } else if tab.layout != .single, layoutIconW > 0 {
                let layoutRect = NSRect(x: iconLeadingX, y: textMidY - rect.height / 2, width: layoutIconW, height: rect.height)
                GotooSymbolMetrics.drawCenteredSymbol(
                    tab.layout.symbol,
                    pointSize: 10,
                    weight: .medium,
                    tint: isActive ? theme.accent : theme.inkTertiary,
                    in: layoutRect,
                    accessibilityDescription: tab.layout.rawValue,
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
                    NSBezierPath(roundedRect: closeVisualRect, xRadius: 4, yRadius: 4).fill()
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
            NSBezierPath(roundedRect: plusRect, xRadius: 5, yRadius: 5).fill()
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
            dragStartIndex = index
            onSelectTab?(tab.id)
            return
        }
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateTabDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateTabDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setDropTargetTabID(nil)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        setDropTargetTabID(nil)
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        setDropTargetTabID(nil)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { setDropTargetTabID(nil) }
        let pt = convert(sender.draggingLocation, from: nil)
        guard let item = tabRects.first(where: { $0.rect.contains(pt) }),
              let tab = tabs.first(where: { $0.id == item.id }),
              let dest = tab.activePane?.currentURL else {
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

    private func validateTabDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pt = convert(sender.draggingLocation, from: nil)
        guard let item = tabRects.first(where: { $0.rect.contains(pt) }),
              let tab = tabs.first(where: { $0.id == item.id }),
              let dest = tab.activePane?.currentURL else {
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
        defer { dragStartIndex = nil }
        guard let fromIdx = dragStartIndex else { return }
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

    private func buildContextMenu(for targetTab: WindowTab?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(makeItem("新建标签页", #selector(actNewTab), targetID: nil, actionID: .newTab))
        if let tab = targetTab {
            menu.addItem(.separator())
            menu.addItem(makeItem("复制标签页", #selector(actDuplicate(_:)), targetID: tab.id))
            menu.addItem(makeItem(tab.isPinned ? "取消固定标签页" : "固定标签页", #selector(actPin(_:)), targetID: tab.id))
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
        let groups = AppState.shared.settings.tabGroups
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

        menu.addItem(makeReorderItem(
            "向左移动标签页",
            from: index,
            to: max(range.lowerBound, index - 1),
            enabled: canMoveLeft
        ))
        menu.addItem(makeReorderItem(
            "向右移动标签页",
            from: index,
            to: min(range.upperBound, index + 1),
            enabled: canMoveRight
        ))
        menu.addItem(makeReorderItem(
            "移至最前",
            from: index,
            to: range.lowerBound,
            enabled: canMoveLeft
        ))
        menu.addItem(makeReorderItem(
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

    private func presentActiveTabReorderMenu() {
        guard let activeID,
              let index = tabs.firstIndex(where: { $0.id == activeID }) else { return }
        let menu = reorderMenu(forTabAt: index)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: activeTabReorderBtn.bounds.height + 2), in: activeTabReorderBtn)
    }

    @objc private func actMoveTab(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? TabReorderAction else { return }
        switch action {
        case .move(let from, let to):
            onMoveTab?(from, to)
        }
    }

    @objc private func actNewTab() { onNewTab?() }
    @objc private func actDuplicate(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDuplicateTab?(id) } }
    @objc private func actPin(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onPinTab?(id) } }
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
        return tabRects.enumerated().compactMap { index, item in
            guard let tab = tabs[safe: index] else { return nil }
            let tabID = tab.id
            let title = tab.displayTitle
            let tabRect = item.rect
            return GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                subrole: .tabButton,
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
                subrole: .tabButton,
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
