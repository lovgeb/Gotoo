import AppKit

/// 顶部标签栏（30pt 高）。
/// 顶部标签栏（32pt 高），包含胶囊标签轨道与标签页组上下文菜单。
@MainActor
public final class TabBarView: NSView {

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

    private var tabs: [WindowTab] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
    private var plusRect: NSRect = .zero
    private var hoverPoint: NSPoint?
    private var hoveredKey: String = ""
    private var dragStartIndex: Int?
    private var dropTargetTabID: UUID?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        needsDisplay = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func setTabs(_ newTabs: [WindowTab], activeID newActiveID: UUID?) {
        tabs = newTabs
        activeID = newActiveID
        recomputeRects()
        needsDisplay = true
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
        let target = DesignTokens.minPointerTarget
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
                GotooTooltipController.shared.hide(for: self)
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        if !hoveredKey.isEmpty {
            hoveredKey = ""
            needsDisplay = true
        }
        GotooTooltipController.shared.hide(for: self)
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
            let textEndX = showClose ? (rect.maxX - DesignTokens.minPointerTarget) : (rect.maxX - 8)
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
    }

    public override func mouseDown(with event: NSEvent) {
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

        let menu = NSMenu()
        menu.addItem(makeItem("新建标签页", #selector(actNewTab), targetID: nil, actionID: .newTab))
        if let tab = targetTab {
            menu.addItem(.separator())
            menu.addItem(makeItem("复制标签页", #selector(actDuplicate(_:)), targetID: tab.id))
            menu.addItem(makeItem(tab.isPinned ? "取消固定标签页" : "固定标签页", #selector(actPin(_:)), targetID: tab.id))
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

    @objc private func actNewTab() { onNewTab?() }
    @objc private func actDuplicate(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDuplicateTab?(id) } }
    @objc private func actPin(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onPinTab?(id) } }
    @objc private func actClose(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseTab?(id) } }
    @objc private func actCloseOthers(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseOtherTabs?(id) } }
    @objc private func actCloseRight(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onCloseTabsToRight?(id) } }
    @objc private func actSaveGroup() { onSaveTabGroup?() }
    @objc private func actRestoreGroup(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRestoreTabGroup?(id) } }
}
