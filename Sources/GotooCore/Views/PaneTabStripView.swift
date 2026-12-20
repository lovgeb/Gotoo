import AppKit

/// 窗格顶部紧凑标签栏（28pt 基准高，随字号缩放），当窗格仅有一个标签页时自动隐藏。
/// 支持在当前窗格内新建、切换、关闭、键盘导航与重排独立标签页。
@MainActor
public final class PaneTabStripView: GotooFocusableView, NSTextFieldDelegate {

    public static let preferredHeight: CGFloat = 28
    public static var scaledPreferredHeight: CGFloat { DesignTokens.scaledDimension(preferredHeight) }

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
    public var onRenamePaneTab: ((UUID, String?) -> Void)?
    public var onRequestRenamePaneTab: ((UUID) -> Void)?
    public var onSetPaneTabTint: ((UUID, TabTintColor?) -> Void)?
    public var onActivatePane: (() -> Void)?
    public var onBeginPaneTabDrag: ((UUID, Int, NSRect, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneTabDrag: ((NSPoint) -> Void)?
    public var onEndPaneTabDrag: ((NSPoint) -> Void)?
    public var canDetachSingleTab: Bool = false

    private enum PaneTabReorderAction {
        case move(from: Int, to: Int)
    }

    private struct PaneTabTintMenuPayload {
        let tabID: UUID
        let tintColor: TabTintColor?
    }

    private var tabs: [PaneTabItem] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
    private var visibleWindowStart: Int = 0
    private var overflowRect: NSRect = .zero
    private var hiddenTabCount: Int = 0
    private var plusRect: NSRect = .zero
    private var hoverPoint: NSPoint?
    private var trackingArea: NSTrackingArea?
    private var typographyTier: TypographyTier = .standard
    private var inlineRenameField: NSTextField?
    private var inlineRenameTabID: UUID?
    private var isEndingInlineRename = false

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

    public private(set) var focusedSlotIndex: Int?
    internal var onMenuPopUpForTesting: ((NSMenu, NSRect) -> Void)?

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
    internal func closeHitRectForTesting(at index: Int) -> NSRect? {
        recomputeRects()
        guard let item = tabRects[safe: index] else { return nil }
        return closeHitRect(for: item.rect)
    }
    public var overflowRectForTesting: NSRect {
        recomputeRects()
        return overflowRect
    }
    public var hiddenTabCountForTesting: Int {
        recomputeRects()
        return hiddenTabCount
    }
    public func overflowMenuForTesting() -> NSMenu {
        buildOverflowMenu()
    }

    public override var isFlipped: Bool { false }
    public override var isKeyboardFocusable: Bool { !isHidden && tabs.count > 1 }
    public override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(GotooL10n.text("paneTab.strip.accessibility", defaultValue: "Pane Tab Bar"))
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            recomputeRects()
            if let activeID, let idx = tabs.firstIndex(where: { $0.id == activeID }) {
                focusedSlotIndex = idx
            } else {
                focusedSlotIndex = tabs.isEmpty ? nil : 0
            }
            needsDisplay = true
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusedSlotIndex = nil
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
            needsDisplay = true
            return
        }
        if mods.isEmpty && event.keyCode == 124 {  // Right arrow
            let current = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            focusedSlotIndex = (current + 1) % totalSlots
            needsDisplay = true
            return
        }
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {  // Delete / Forward Delete
            let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            if let tab = tabs[safe: idx], tabs.count > 1 {
                onActivatePane?()
                onClosePaneTab?(tab.id)
                return
            }
        }
        super.keyDown(with: event)
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
        if let tab = tabs[safe: idx] {
            onActivatePane?()
            onSelectPaneTab?(tab.id)
            return true
        }
        if idx == tabs.count {
            onActivatePane?()
            onNewPaneTab?()
            return true
        }
        return false
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        onActivatePane?()
        recomputeRects()
        let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
        let targetTab = tabs[safe: idx]
        let menu = buildContextMenu(for: targetTab)
        let anchorRect = tabRects[safe: idx]?.rect ?? plusRect
        if let onMenuPopUpForTesting {
            onMenuPopUpForTesting(menu, anchorRect)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: anchorRect.minX, y: anchorRect.minY), in: self)
        }
        return true
    }

    public func update(tabs: [PaneTabItem], activeID: UUID?) {
        let tabsChanged = self.tabs.map(\.id) != tabs.map(\.id)
        let activeChanged = self.activeID != activeID
        if let editingID = inlineRenameTabID, !tabs.contains(where: { $0.id == editingID }) {
            endInlineRename(commit: false)
        }
        self.tabs = tabs
        self.activeID = activeID
        isHidden = !Self.shouldShowStrip(for: tabs)
        if isHidden || tabs.isEmpty {
            focusedSlotIndex = nil
        } else if let current = focusedSlotIndex {
            focusedSlotIndex = min(current, tabs.count)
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

    public func applyTheme() {
        recomputeRects()
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        recomputeRects()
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
        overflowRect = .zero
        hiddenTabCount = 0
        let h = bounds.height
        guard h > 0, bounds.width > 0 else {
            plusRect = .zero
            visibleWindowStart = 0
            return
        }
        let target = max(
            DesignTokens.minPointerTarget,
            min(max(DesignTokens.minPointerTarget, h - 4), ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale))
        )
        let sidePad: CGFloat = 6
        let plusSize: CGFloat = target
        let gap: CGFloat = 3
        let minTabW: CGFloat = max(DesignTokens.minPointerTarget, 56)
        let maxTabW: CGFloat = DesignTokens.scaledDimension(176)
        let pillH = max(target, h - 4)
        let pillY = floor((h - pillH) * 0.5)

        guard !tabs.isEmpty else {
            visibleWindowStart = 0
            plusRect = NSRect(x: sidePad, y: floor((h - plusSize) * 0.5), width: plusSize, height: plusSize)
            return
        }

        let availableWithoutOverflow = max(24, bounds.width - sidePad * 2 - plusSize - gap)
        let minTotalWithoutOverflow = CGFloat(tabs.count) * minTabW + CGFloat(max(0, tabs.count - 1)) * gap

        if availableWithoutOverflow >= minTotalWithoutOverflow {
            visibleWindowStart = 0
            let rawW = (availableWithoutOverflow - CGFloat(max(0, tabs.count - 1)) * gap) / CGFloat(tabs.count)
            let tabW = max(minTabW, min(maxTabW, rawW))
            var x = sidePad
            for tab in tabs {
                let maxAllowedW = max(24, bounds.width - sidePad - plusSize - gap - x)
                let w = min(tabW, maxAllowedW)
                tabRects.append((tab.id, NSRect(x: x, y: pillY, width: w, height: pillH)))
                x += w + gap
            }
            let plusX = min(x + 1, bounds.width - sidePad - plusSize)
            plusRect = NSRect(x: max(sidePad, plusX), y: floor((h - plusSize) * 0.5), width: plusSize, height: plusSize)
            return
        }

        let overflowW: CGFloat = tabs.count > 10 ? 38 : 34
        let availableWithOverflow = max(24, bounds.width - sidePad * 2 - plusSize - gap - overflowW - gap)
        let maxVisibleSlots = max(1, Int(floor((availableWithOverflow + gap) / (minTabW + gap))))
        let visibleCount = min(tabs.count, maxVisibleSlots)
        hiddenTabCount = max(0, tabs.count - visibleCount)

        let activeIdx = tabs.firstIndex(where: { $0.id == activeID }) ?? 0
        var start = min(max(0, visibleWindowStart), max(0, tabs.count - visibleCount))
        if activeIdx < start {
            start = activeIdx
        } else if activeIdx >= start + visibleCount {
            start = activeIdx - visibleCount + 1
        }
        visibleWindowStart = min(max(0, start), max(0, tabs.count - visibleCount))

        let visibleSlice = tabs[visibleWindowStart..<(visibleWindowStart + visibleCount)]
        let rawW = (availableWithOverflow - CGFloat(max(0, visibleCount - 1)) * gap) / CGFloat(visibleCount)
        let tabW = max(min(minTabW, availableWithOverflow), min(maxTabW, rawW))

        let plusX = max(sidePad, bounds.width - sidePad - plusSize)
        let overflowX = max(sidePad, plusX - gap - overflowW)
        var x = sidePad
        for tab in visibleSlice {
            let remaining = max(DesignTokens.minPointerTarget, overflowX - gap - x)
            let w = min(tabW, remaining)
            tabRects.append((tab.id, NSRect(x: x, y: pillY, width: w, height: pillH)))
            x += w + gap
        }
        overflowRect = NSRect(x: overflowX, y: pillY, width: overflowW, height: pillH)
        plusRect = NSRect(x: plusX, y: floor((h - plusSize) * 0.5), width: plusSize, height: plusSize)
    }

    private func closeHitRect(for tabRect: NSRect) -> NSRect {
        let side = max(
            DesignTokens.minPointerTarget,
            min(max(DesignTokens.minPointerTarget, tabRect.height), ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale))
        )
        let w = min(tabRect.width, side)
        let h = min(tabRect.height, side)
        return NSRect(
            x: max(tabRect.minX, tabRect.maxX - w),
            y: floor(tabRect.midY - h * 0.5),
            width: w,
            height: h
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
        for item in tabRects {
            guard let tab = tabs.first(where: { $0.id == item.id }) else { continue }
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

            let showClose = (isActive || isHovered) && tabs.count > 1 && !tab.isProtected && !isDraggingSource
            let closeHit = closeHitRect(for: rect)
            let badgeStartX = rect.minX + 7
            var leadingReserve: CGFloat = 8
            if tab.isPinned { leadingReserve += 12 }
            if tab.isLocked { leadingReserve += 12 }
            if tab.isPinned && tab.isLocked { leadingReserve += 2 }
            let dotDiameter: CGFloat = 6
            let dotGap: CGFloat = 5
            let dotX: CGFloat? = tab.tintColor != nil ? rect.minX + leadingReserve : nil
            if dotX != nil {
                leadingReserve += dotDiameter + dotGap
            }
            let textStartX = rect.minX + leadingReserve
            let trailingReserve: CGFloat = showClose ? min(max(0, rect.width - 12), max(20, closeHit.width)) : 8
            let textEndX = rect.maxX - trailingReserve
            let textColor: NSColor = isActive ? theme.inkPrimary : theme.inkSecondary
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
                    in: NSRect(x: textStartX, y: rect.minY, width: max(0, textEndX - textStartX), height: rect.height),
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
                    accessibilityDescription: GotooL10n.text("paneTab.close.accessibility", defaultValue: "Close Pane Tab"),
                    backingScale: scale,
                    isFlipped: false
                )
            }
        }

        if !overflowRect.isEmpty && hiddenTabCount > 0 {
            let overflowHovered = hoverPoint.map { overflowRect.contains($0) } ?? false
            let overflowPill = NSBezierPath(roundedRect: overflowRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
            (overflowHovered ? theme.controlHover : theme.controlBg).setFill()
            overflowPill.fill()
            theme.hairline.setStroke()
            overflowPill.lineWidth = DesignTokens.strokeHairline
            overflowPill.stroke()

            let overflowAttrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMonoDigits(10.0),
                .foregroundColor: theme.inkSecondary,
            ]
            GotooTextMetrics.drawOpticallyCenteredIconAndText(
                symbolName: "chevron.down",
                symbolPointSize: 8.0,
                symbolWeight: .semibold,
                title: "+\(hiddenTabCount)",
                attributes: overflowAttrs,
                tint: theme.inkSecondary,
                in: overflowRect,
                horizontalInset: 3,
                spacing: 2,
                symbolTrailing: true,
                accessibilityDescription: GotooL10n.text("paneTab.overflow.accessibility", defaultValue: "Show All Pane Tabs"),
                isFlipped: false,
                backingScale: scale
            )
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
            accessibilityDescription: GotooL10n.text("paneTab.new.accessibility", defaultValue: "New Tab in This Pane"),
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

        if isKeyboardFocused {
            let idx = focusedSlotIndex ?? (activeID.flatMap { id in tabs.firstIndex(where: { $0.id == id }) } ?? 0)
            if let item = tabRects[safe: idx] {
                Self.drawFocusRing(in: item.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: DesignTokens.radiusControl)
            } else if idx == tabs.count {
                Self.drawFocusRing(in: plusRect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: DesignTokens.radiusControl)
            } else {
                drawKeyboardFocusRingIfNeeded()
            }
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
        focusedSlotIndex = nil
        clearKeyboardFocusRing()
        onActivatePane?()
        let pt = convert(event.locationInWindow, from: nil)
        if !overflowRect.isEmpty && overflowRect.contains(pt) {
            let menu = buildOverflowMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: overflowRect.minX, y: overflowRect.minY), in: self)
            return
        }
        if plusRect.contains(pt) {
            onNewPaneTab?()
            return
        }
        for item in tabRects where item.rect.contains(pt) {
            guard let modelIdx = tabs.firstIndex(where: { $0.id == item.id }) else { return }
            let tab = tabs[modelIdx]
            if tabs.count > 1 && !tab.isProtected && closeHitRect(for: item.rect).contains(pt) {
                onClosePaneTab?(tab.id)
                return
            }
            if event.clickCount == 2 {
                pendingDragTabID = nil
                pendingDragIndex = nil
                isDraggingTab = false
                dropInsertionIndex = nil
                beginInlineRename(for: tab.id)
                return
            }
            pendingDragTabID = tab.id
            pendingDragIndex = modelIdx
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
            let modelInsertIdx = visibleWindowStart + insertIdx
            let targetIdx = modelInsertIdx > fromIdx ? modelInsertIdx - 1 : modelInsertIdx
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

    public func beginInlineRename(for tabID: UUID) {
        endInlineRename(commit: false)
        recomputeRects()
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard let tabRect = tabRects.first(where: { $0.id == tabID })?.rect, window != nil else {
            onRequestRenamePaneTab?(tabID)
            return
        }
        let field = NSTextField(frame: tabRect.insetBy(dx: 6, dy: 1))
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
            onRenamePaneTab?(tabID, submittedText)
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

    public func buildContextMenu(for targetTab: PaneTabItem?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let newItem = NSMenuItem(
            title: GotooL10n.text("paneTab.menu.new", defaultValue: "New Tab in This Pane"),
            action: #selector(actNewPaneTab),
            keyEquivalent: ""
        )
        newItem.target = self
        newItem.applyShortcut(.newPaneTab)
        menu.addItem(newItem)

        if let tab = targetTab {
            if let tabIndex = tabs.firstIndex(where: { $0.id == tab.id }) {
                menu.addItem(.separator())
                addReorderMenuItems(to: menu, forTabAt: tabIndex)
            }
            menu.addItem(.separator())
            let renameItem = NSMenuItem(
                title: GotooL10n.text("tabBar.contextMenu.renameTab", defaultValue: "Rename Tab…"),
                action: #selector(actRenamePaneTab(_:)),
                keyEquivalent: ""
            )
            renameItem.target = self
            renameItem.representedObject = tab.id
            renameItem.toolTip = GotooL10n.text("tabBar.contextMenu.renameTabTooltip", defaultValue: "Set a custom label for this tab")
            menu.addItem(renameItem)

            if let customTitle = tab.customTitle, !customTitle.isEmpty {
                let resetItem = NSMenuItem(
                    title: GotooL10n.text("tabBar.contextMenu.resetTabName", defaultValue: "Reset Tab Name"),
                    action: #selector(actResetPaneTabName(_:)),
                    keyEquivalent: ""
                )
                resetItem.target = self
                resetItem.representedObject = tab.id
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
                action: #selector(actSetPaneTabTint(_:)),
                keyEquivalent: ""
            )
            noneItem.target = self
            noneItem.representedObject = PaneTabTintMenuPayload(tabID: tab.id, tintColor: nil)
            noneItem.state = tab.tintColor == nil ? .on : .off
            colorSubmenu.addItem(noneItem)
            colorSubmenu.addItem(.separator())
            for color in TabTintColor.allCases {
                let item = NSMenuItem(title: color.localizedName, action: #selector(actSetPaneTabTint(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = PaneTabTintMenuPayload(tabID: tab.id, tintColor: color)
                item.image = color.menuSwatchImage()
                item.state = tab.tintColor == color ? .on : .off
                colorSubmenu.addItem(item)
            }
            colorMenuItem.submenu = colorSubmenu
            menu.addItem(colorMenuItem)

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
            let closeItem = NSMenuItem(
                title: GotooL10n.text("paneTab.menu.close", defaultValue: "Close This Pane Tab"),
                action: #selector(actClosePaneTab(_:)),
                keyEquivalent: ""
            )
            closeItem.target = self
            closeItem.representedObject = tab.id
            closeItem.isEnabled = tabs.count > 1 && !tab.isProtected
            menu.addItem(closeItem)

            let closeOthersItem = NSMenuItem(
                title: GotooL10n.text("paneTab.menu.closeOthers", defaultValue: "Close Other Pane Tabs"),
                action: #selector(actCloseOtherPaneTabs(_:)),
                keyEquivalent: ""
            )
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

    public func reorderMenu(forTabAt index: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addReorderMenuItems(to: menu, forTabAt: index)
        return menu
    }

    private func addReorderMenuItems(to menu: NSMenu, forTabAt index: Int) {
        let lastIndex = max(0, tabs.count - 1)
        let canMoveLeft = tabs.indices.contains(index) && index > 0
        let canMoveRight = tabs.indices.contains(index) && index < lastIndex

        menu.addItem(
            makeReorderItem(
                GotooL10n.text("paneTabStrip.moveLeft", defaultValue: "Move Tab Left"),
                from: index,
                to: max(0, index - 1),
                enabled: canMoveLeft
            ))
        menu.addItem(
            makeReorderItem(
                GotooL10n.text("paneTabStrip.moveRight", defaultValue: "Move Tab Right"),
                from: index,
                to: min(lastIndex, index + 1),
                enabled: canMoveRight
            ))
        menu.addItem(
            makeReorderItem(
                GotooL10n.text("paneTabStrip.moveToFirst", defaultValue: "Move to First"),
                from: index,
                to: 0,
                enabled: canMoveLeft
            ))
        menu.addItem(
            makeReorderItem(
                GotooL10n.text("paneTabStrip.moveToLast", defaultValue: "Move to Last"),
                from: index,
                to: lastIndex,
                enabled: canMoveRight
            ))
    }

    private func makeReorderItem(_ title: String, from: Int, to: Int, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(actMovePaneTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = PaneTabReorderAction.move(from: from, to: to)
        item.isEnabled = enabled
        item.toolTip = title
        return item
    }

    @objc private func actMovePaneTab(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? PaneTabReorderAction else { return }
        switch action {
        case .move(let from, let to):
            onMovePaneTab?(from, to)
        }
    }

    private func buildOverflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for tab in tabs {
            let item = NSMenuItem(
                title: tab.displayTitle,
                action: #selector(actSelectOverflowPaneTab(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = tab.id
            item.state = tab.id == activeID ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func actSelectOverflowPaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onActivatePane?()
            if id != activeID {
                onSelectPaneTab?(id)
            }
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

    @objc private func actRenamePaneTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            beginInlineRename(for: id)
        }
    }

    @objc private func actResetPaneTabName(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            onRenamePaneTab?(id, nil)
        }
    }

    @objc private func actSetPaneTabTint(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? PaneTabTintMenuPayload else { return }
        onSetPaneTabTint?(payload.tabID, payload.tintColor)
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

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    public override func accessibilityLabel() -> String? {
        GotooL10n.text("paneTabStrip.a11y.barLabel", defaultValue: "Pane Tab Bar")
    }

    private func makeTabProxyElements() -> [GotooAccessibilityProxyElement] {
        recomputeRects()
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
                    self?.onActivatePane?()
                    self?.onSelectPaneTab?(tabID)
                    return true
                }
            )
        }
    }

    public override func accessibilityTabs() -> [Any]? {
        makeTabProxyElements()
    }

    public override func accessibilityChildren() -> [Any]? {
        recomputeRects()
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
                    self?.onActivatePane?()
                    self?.onSelectPaneTab?(tabID)
                    return true
                }
            )
            children.append(tabProxy)

            if canCloseAny && !tab.isProtected {
                let closeRect = closeHitRect(for: tabRect)
                let closeProxy = GotooAccessibilityProxyElement(
                    hostView: self,
                    role: .button,
                    localFrame: { [weak self] in
                        guard let self else { return closeRect }
                        if let currentRect = self.tabRects.first(where: { $0.id == tabID })?.rect {
                            return self.closeHitRect(for: currentRect)
                        }
                        return closeRect
                    },
                    label: {
                        String(
                            format: GotooL10n.text("paneTabStrip.a11y.closeTabFormat", defaultValue: "Close Pane Tab: %@"),
                            title
                        )
                    },
                    onPress: { [weak self] in
                        self?.onActivatePane?()
                        self?.onClosePaneTab?(tabID)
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
            label: { GotooL10n.text("paneTabStrip.a11y.newTab", defaultValue: "New Tab in This Pane") },
            onPress: { [weak self] in
                self?.onActivatePane?()
                self?.onNewPaneTab?()
                return true
            }
        )
        children.append(plusProxy)
        return children
    }
}
