import AppKit

/// 窗格顶部紧凑标签栏（26pt 高），当窗格仅有一个标签页时自动隐藏。
/// 支持在当前窗格内新建、切换、关闭和拖拽重排独立标签页。
@MainActor
public final class PaneTabStripView: NSView {

    public static let preferredHeight: CGFloat = 26

    public var onSelectPaneTab: ((UUID) -> Void)?
    public var onClosePaneTab: ((UUID) -> Void)?
    public var onCloseOtherPaneTabs: ((UUID) -> Void)?
    public var onClosePaneTabsToRight: ((UUID) -> Void)?
    public var onNewPaneTab: (() -> Void)?
    public var onDuplicatePaneTab: ((UUID) -> Void)?
    public var onTogglePinPaneTab: ((UUID) -> Void)?
    public var onToggleLockPaneTab: ((UUID) -> Void)?
    public var onDetachPaneTabToNewWindow: ((UUID) -> Void)?
    public var onMovePaneTab: ((Int, Int) -> Void)?
    public var onActivatePane: (() -> Void)?
    public var onBeginPaneTabDrag: ((UUID, Int, NSRect, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneTabDrag: ((NSPoint) -> Void)?
    public var onEndPaneTabDrag: ((NSPoint) -> Void)?
    public var canDetachSingleTab: Bool = false

    private var tabs: [PaneTabItem] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
    private var plusRect: NSRect = .zero
    private var hoverPoint: NSPoint?
    private var trackingArea: NSTrackingArea?
    private var typographyTier: TypographyTier = .standard

    private var pendingDragTabID: UUID?
    private var pendingDragIndex: Int?
    private var pendingDragDownPoint: NSPoint = .zero
    private var isDraggingTab = false
    private var isExternalDragSession = false
    private var dropInsertionIndex: Int?
    private var externalDraggedTabID: UUID?
    private var externalDropInsertionIndex: Int?

    public static func shouldShowStrip(for tabs: [PaneTabItem]) -> Bool {
        tabs.count > 1 || tabs.contains(where: \.isProtected)
    }

    public static func allowedMoveRange(forIndex index: Int, in tabs: [PaneTabItem]) -> ClosedRange<Int>? {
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

    public func setExternalDragFeedback(draggingTabID: UUID?, insertionIndex: Int?) {
        let clamped = insertionIndex.map { min(max(0, $0), tabs.count) }
        if externalDraggedTabID != draggingTabID || externalDropInsertionIndex != clamped {
            externalDraggedTabID = draggingTabID
            externalDropInsertionIndex = clamped
            needsDisplay = true
        }
    }

    public func clearExternalDragFeedback() {
        setExternalDragFeedback(draggingTabID: nil, insertionIndex: nil)
    }

    public func hitTestInsertionIndex(
        at point: NSPoint,
        movingTab: PaneTabItem,
        samePane: Bool
    ) -> Int {
        recomputeRects()
        guard !tabs.isEmpty, !tabRects.isEmpty else { return 0 }
        let pinnedCount = tabs.prefix(while: \.isPinned).count
        let minIdx: Int
        let maxIdx: Int
        if samePane, let currentIdx = tabs.firstIndex(where: { $0.id == movingTab.id }),
            let range = Self.allowedMoveRange(forIndex: currentIdx, in: tabs)
        {
            minIdx = range.lowerBound
            maxIdx = range.upperBound + 1
        } else {
            minIdx = movingTab.isPinned ? 0 : pinnedCount
            maxIdx = movingTab.isPinned ? pinnedCount : tabs.count
        }
        for k in minIdx..<maxIdx {
            if let rect = tabRects[safe: k]?.rect, point.x < rect.midX {
                return k
            }
        }
        return maxIdx
    }

    public var renderedTabIDsForTesting: [UUID] { tabs.map(\.id) }
    public var renderedActiveTabIDForTesting: UUID? { activeID }
    public var tabRectsForTesting: [(id: UUID, rect: NSRect)] {
        recomputeRects()
        return tabRects
    }
    public var plusRectForTesting: NSRect {
        recomputeRects()
        return plusRect
    }

    public override var isFlipped: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("窗格标签栏")
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func update(tabs: [PaneTabItem], activeID: UUID?) {
        self.tabs = tabs
        self.activeID = activeID
        isHidden = !Self.shouldShowStrip(for: tabs)
        recomputeRects()
        needsDisplay = true
    }

    public func applyTheme() {
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        recomputeRects()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        guard !isHidden, bounds.width > 8, bounds.height > 8 else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func recomputeRects() {
        tabRects.removeAll()
        let h = bounds.height
        guard h > 0, bounds.width > 0 else {
            plusRect = .zero
            return
        }
        let sidePad: CGFloat = 6
        let plusSize: CGFloat = 20
        let gap: CGFloat = 3
        let count = max(1, tabs.count)
        let availableW = max(24, bounds.width - sidePad * 2 - plusSize - gap)
        let rawW = (availableW - CGFloat(max(0, count - 1)) * gap) / CGFloat(count)
        let tabW = max(56, min(176, rawW))
        let pillH = max(18, h - 6)
        let pillY = floor((h - pillH) * 0.5)
        var x = sidePad
        for tab in tabs {
            let maxAllowedW = max(24, bounds.width - sidePad - plusSize - gap - x)
            let w = min(tabW, maxAllowedW)
            tabRects.append((tab.id, NSRect(x: x, y: pillY, width: w, height: pillH)))
            x += w + gap
            if x >= bounds.width - sidePad - plusSize {
                break
            }
        }
        let plusX = min(x + 1, bounds.width - sidePad - plusSize)
        plusRect = NSRect(x: max(sidePad, plusX), y: floor((h - plusSize) * 0.5), width: plusSize, height: plusSize)
    }

    private func closeHitRect(for tabRect: NSRect) -> NSRect {
        let size: CGFloat = 16
        return NSRect(
            x: tabRect.maxX - size - 3,
            y: floor(tabRect.midY - size * 0.5),
            width: size,
            height: size
        )
    }

    private func insertionIndex(forLocalPoint pt: NSPoint) -> Int {
        guard !tabRects.isEmpty else { return 0 }
        for (idx, item) in tabRects.enumerated() where pt.x < item.rect.midX {
            return idx
        }
        return tabRects.count
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        recomputeRects()
        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

        theme.tabBarBackground.withAlphaComponent(theme.isDark ? 0.52 : 0.72).setFill()
        bounds.fill()

        theme.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: DesignTokens.strokeHairline).fill()

        let typeScale = DesignTokens.typography(for: typographyTier)
        for (idx, item) in tabRects.enumerated() {
            guard let tab = tabs[safe: idx] else { continue }
            let rect = item.rect
            let isActive = tab.id == activeID
            let isHovered = hoverPoint.map { rect.contains($0) } ?? false
            let isDraggingSource =
                (isDraggingTab && pendingDragTabID == tab.id) || (externalDraggedTabID == tab.id)

            let pill = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
            if isDraggingSource {
                theme.controlHover.withAlphaComponent(0.55).setFill()
                pill.fill()
            } else if isActive {
                theme.surfaceRaised.setFill()
                pill.fill()
                theme.tabActiveBorder.setStroke()
                pill.lineWidth = DesignTokens.strokeHairline
                pill.stroke()
            } else if isHovered {
                theme.controlHover.setFill()
                pill.fill()
            }

            let showClose = (isActive || isHovered) && tabs.count > 1 && !tab.isProtected && !isDraggingSource
            let badgeStartX = rect.minX + 7
            var leadingReserve: CGFloat = 8
            if tab.isPinned { leadingReserve += 12 }
            if tab.isLocked { leadingReserve += 12 }
            if tab.isPinned && tab.isLocked { leadingReserve += 2 }
            let textStartX = rect.minX + leadingReserve
            let trailingReserve: CGFloat = showClose ? 20 : 8
            let textEndX = rect.maxX - trailingReserve
            let textColor: NSColor = isActive ? theme.inkPrimary : theme.inkSecondary
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isActive ? typeScale.chromeTabMediumFont : typeScale.chromeTabRegularFont,
                .foregroundColor: textColor,
            ]
            let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
                tab.displayTitle,
                attributes: attrs,
                in: NSRect(x: textStartX, y: rect.minY, width: max(12, textEndX - textStartX), height: rect.height),
                isFlipped: false,
                backingScale: scale
            )

            var badgeX = badgeStartX
            if tab.isPinned {
                let pinRect = NSRect(x: badgeX, y: textMidY - 5.5, width: 11, height: 11)
                GotooSymbolMetrics.drawCenteredSymbol(
                    "pin.fill",
                    pointSize: 8.0,
                    weight: .semibold,
                    tint: theme.accent,
                    in: pinRect,
                    accessibilityDescription: GotooL10n.text("paneTab.badge.pinned", defaultValue: "Pinned"),
                    backingScale: scale,
                    isFlipped: false
                )
                badgeX += 12
            }
            if tab.isLocked {
                if tab.isPinned { badgeX += 2 }
                let lockRect = NSRect(x: badgeX, y: textMidY - 5.5, width: 11, height: 11)
                GotooSymbolMetrics.drawCenteredSymbol(
                    "lock.fill",
                    pointSize: 8.0,
                    weight: .semibold,
                    tint: isActive ? theme.accent : theme.inkSecondary,
                    in: lockRect,
                    accessibilityDescription: GotooL10n.text("paneTab.badge.locked", defaultValue: "Locked"),
                    backingScale: scale,
                    isFlipped: false
                )
            }

            if showClose {
                let closeHit = closeHitRect(for: rect)
                let closeVisual = NSRect(x: closeHit.midX - 7, y: textMidY - 7, width: 14, height: 14)
                let closeHovered = hoverPoint.map { closeHit.contains($0) } ?? false
                if closeHovered {
                    theme.controlPressed.setFill()
                    NSBezierPath(roundedRect: closeVisual, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro).fill()
                }
                GotooSymbolMetrics.drawCenteredSymbol(
                    "xmark",
                    pointSize: 8.5,
                    weight: .semibold,
                    tint: theme.inkSecondary,
                    in: closeVisual,
                    accessibilityDescription: "关闭窗格标签",
                    backingScale: scale,
                    isFlipped: false
                )
            }
        }

        let plusHovered = hoverPoint.map { plusRect.contains($0) } ?? false
        if plusHovered {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: plusRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl).fill()
        }
        GotooSymbolMetrics.drawCenteredSymbol(
            "plus",
            pointSize: 10.5,
            weight: .medium,
            tint: theme.inkSecondary,
            in: plusRect,
            accessibilityDescription: "在此窗格新建标签页",
            backingScale: scale,
            isFlipped: false
        )

        let activeInsertIdx: Int? = externalDropInsertionIndex ?? (isDraggingTab ? dropInsertionIndex : nil)
        if let insertIdx = activeInsertIdx {
            let insertX: CGFloat
            if tabRects.isEmpty || insertIdx <= 0 {
                insertX = (tabRects.first?.rect.minX ?? 6) - 1.5
            } else if insertIdx >= tabRects.count {
                insertX = (tabRects.last?.rect.maxX ?? 6) + 1.5
            } else {
                insertX = 0.5 * (tabRects[insertIdx - 1].rect.maxX + tabRects[insertIdx].rect.minX)
            }
            let barRect = NSRect(x: insertX - 1.0, y: 4, width: 2.0, height: max(8, bounds.height - 8))
            theme.accent.setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 1.0, yRadius: 1.0).fill()
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        hoverPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        onActivatePane?()
        let pt = convert(event.locationInWindow, from: nil)
        if plusRect.contains(pt) {
            onNewPaneTab?()
            return
        }
        for (idx, item) in tabRects.enumerated() where item.rect.contains(pt) {
            guard let tab = tabs[safe: idx] else { return }
            if tabs.count > 1 && !tab.isProtected && closeHitRect(for: item.rect).contains(pt) {
                onClosePaneTab?(tab.id)
                return
            }
            pendingDragTabID = tab.id
            pendingDragIndex = idx
            pendingDragDownPoint = pt
            isDraggingTab = false
            isExternalDragSession = false
            dropInsertionIndex = nil
            return
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let tabID = pendingDragTabID, let fromIdx = pendingDragIndex else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !isDraggingTab {
            let dist = hypot(pt.x - pendingDragDownPoint.x, pt.y - pendingDragDownPoint.y)
            guard dist >= TabDragGeometry.dragThreshold else { return }
            isDraggingTab = true
            if let beginHandler = onBeginPaneTabDrag {
                isExternalDragSession = true
                let tabRect = tabRects.first(where: { $0.id == tabID })?.rect ?? bounds
                let tabRectInWindow = convert(tabRect, to: nil)
                let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                beginHandler(tabID, fromIdx, tabRectInWindow, event.locationInWindow, screenPt)
                return
            }
        }
        if isExternalDragSession {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            onUpdatePaneTabDrag?(screenPt)
            return
        }
        let nextInsert: Int
        if let movingTab = tabs[safe: fromIdx] {
            nextInsert = hitTestInsertionIndex(at: pt, movingTab: movingTab, samePane: true)
        } else {
            nextInsert = insertionIndex(forLocalPoint: pt)
        }
        if dropInsertionIndex != nextInsert {
            dropInsertionIndex = nextInsert
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let wasDragging = isDraggingTab
        let wasExternalDrag = isExternalDragSession
        let clickedID = pendingDragTabID
        let fromIdx = pendingDragIndex
        let insertIdx = dropInsertionIndex

        pendingDragTabID = nil
        pendingDragIndex = nil
        isDraggingTab = false
        isExternalDragSession = false
        dropInsertionIndex = nil
        needsDisplay = true

        if wasExternalDrag {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            onEndPaneTabDrag?(screenPt)
            return
        }

        if wasDragging, let fromIdx, let insertIdx {
            let targetIdx = insertIdx > fromIdx ? insertIdx - 1 : insertIdx
            let clamped = min(max(0, targetIdx), max(0, tabs.count - 1))
            if clamped != fromIdx {
                onMovePaneTab?(fromIdx, clamped)
            }
            return
        }

        if let clickedID, clickedID != activeID {
            onSelectPaneTab?(clickedID)
        }
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        onActivatePane?()
        let pt = convert(event.locationInWindow, from: nil)
        let targetTab = tabRects.first(where: { $0.rect.contains(pt) }).flatMap { item in
            tabs.first(where: { $0.id == item.id })
        }
        return buildContextMenu(for: targetTab)
    }

    public func buildContextMenu(for targetTab: PaneTabItem?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let newItem = NSMenuItem(title: "在此窗格新建标签页", action: #selector(actNewPaneTab), keyEquivalent: "")
        newItem.target = self
        menu.addItem(newItem)

        if let tab = targetTab {
            menu.addItem(.separator())

            let dupItem = makeMenuItem(
                GotooL10n.text("paneTab.menu.duplicate", defaultValue: "Duplicate Pane Tab"),
                action: #selector(actDuplicatePaneTab(_:)),
                tabID: tab.id,
                shortcut: .duplicatePaneTab
            )
            menu.addItem(dupItem)

            let pinTitle =
                tab.isPinned
                ? GotooL10n.text("paneTab.menu.unpin", defaultValue: "Unpin Pane Tab")
                : GotooL10n.text("paneTab.menu.pin", defaultValue: "Pin Pane Tab")
            let pinItem = makeMenuItem(
                pinTitle,
                action: #selector(actTogglePinPaneTab(_:)),
                tabID: tab.id,
                shortcut: .togglePinPaneTab
            )
            menu.addItem(pinItem)

            let lockTitle =
                tab.isLocked
                ? GotooL10n.text("paneTab.menu.unlock", defaultValue: "Unlock Pane Tab")
                : GotooL10n.text("paneTab.menu.lock", defaultValue: "Lock Pane Tab")
            let lockItem = makeMenuItem(
                lockTitle,
                action: #selector(actToggleLockPaneTab(_:)),
                tabID: tab.id,
                shortcut: .toggleLockPaneTab
            )
            menu.addItem(lockItem)

            let detachItem = makeMenuItem(
                GotooL10n.text("paneTab.menu.detachToNewWindow", defaultValue: "Detach to New Window"),
                action: #selector(actDetachPaneTabToNewWindow(_:)),
                tabID: tab.id
            )
            detachItem.isEnabled = tabs.count > 1 || canDetachSingleTab
            menu.addItem(detachItem)

            menu.addItem(.separator())

            let closeItem = NSMenuItem(title: "关闭此窗格标签页", action: #selector(actClosePaneTab(_:)), keyEquivalent: "")
            closeItem.target = self
            closeItem.representedObject = tab.id
            closeItem.isEnabled = tabs.count > 1 && !tab.isProtected
            menu.addItem(closeItem)

            let closeOthersItem = NSMenuItem(title: "关闭此窗格其他标签页", action: #selector(actCloseOtherPaneTabs(_:)), keyEquivalent: "")
            closeOthersItem.target = self
            closeOthersItem.representedObject = tab.id
            closeOthersItem.isEnabled = tabs.contains(where: { $0.id != tab.id && !$0.isProtected })
            menu.addItem(closeOthersItem)

            let closeRightItem = makeMenuItem(
                GotooL10n.text("paneTab.menu.closeToRight", defaultValue: "Close Tabs to Right"),
                action: #selector(actClosePaneTabsToRight(_:)),
                tabID: tab.id
            )
            if let tabIndex = tabs.firstIndex(where: { $0.id == tab.id }) {
                closeRightItem.isEnabled = tabs.dropFirst(tabIndex + 1).contains(where: { !$0.isProtected })
            } else {
                closeRightItem.isEnabled = false
            }
            menu.addItem(closeRightItem)
        }
        return menu
    }

    private func makeMenuItem(
        _ title: String,
        action: Selector,
        tabID: UUID,
        shortcut: ShortcutActionID? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = tabID
        if let shortcut {
            item.applyShortcut(shortcut)
        }
        return item
    }

    @objc private func actNewPaneTab() {
        onNewPaneTab?()
    }

    @objc private func actDuplicatePaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onDuplicatePaneTab?(id)
        }
    }

    @objc private func actTogglePinPaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onTogglePinPaneTab?(id)
        }
    }

    @objc private func actToggleLockPaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onToggleLockPaneTab?(id)
        }
    }

    @objc private func actDetachPaneTabToNewWindow(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onDetachPaneTabToNewWindow?(id)
        }
    }

    @objc private func actClosePaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onClosePaneTab?(id)
        }
    }

    @objc private func actCloseOtherPaneTabs(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onCloseOtherPaneTabs?(id)
        }
    }

    @objc private func actClosePaneTabsToRight(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onClosePaneTabsToRight?(id)
        }
    }
}
