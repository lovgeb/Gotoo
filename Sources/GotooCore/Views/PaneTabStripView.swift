import AppKit

/// 窗格顶部紧凑标签栏（26pt 高），当窗格仅有一个标签页时自动隐藏。
/// 支持在当前窗格内新建、切换、关闭和拖拽重排独立标签页。
@MainActor
public final class PaneTabStripView: NSView, NSTextFieldDelegate {

    public static let preferredHeight: CGFloat = 26

    public var onSelectPaneTab: ((UUID) -> Void)?
    public var onClosePaneTab: ((UUID) -> Void)?
    public var onCloseOtherPaneTabs: ((UUID) -> Void)?
    public var onNewPaneTab: (() -> Void)?
    public var onMovePaneTab: ((Int, Int) -> Void)?
    public var onRenamePaneTab: ((UUID, String?) -> Void)?
    public var onRequestRenamePaneTab: ((UUID) -> Void)?
    public var onSetPaneTabTint: ((UUID, TabTintColor?) -> Void)?
    public var onActivatePane: (() -> Void)?

    private struct PaneTabTintMenuPayload {
        let tabID: UUID
        let tintColor: TabTintColor?
    }

    private var tabs: [PaneTabItem] = []
    private var activeID: UUID?
    private var tabRects: [(id: UUID, rect: NSRect)] = []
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
    private var dropInsertionIndex: Int?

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
        if let editingID = inlineRenameTabID, !tabs.contains(where: { $0.id == editingID }) {
            endInlineRename(commit: false)
        }
        self.tabs = tabs
        self.activeID = activeID
        isHidden = tabs.count <= 1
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
            let isDraggingSource = isDraggingTab && pendingDragTabID == tab.id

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

            let showClose = (isActive || isHovered) && tabs.count > 1 && !isDraggingSource
            let dotDiameter: CGFloat = 6
            let dotGap: CGFloat = 5
            var textStartX = rect.minX + 8
            let dotX: CGFloat? = tab.tintColor != nil ? textStartX : nil
            if dotX != nil {
                textStartX += dotDiameter + dotGap
            }
            let trailingReserve: CGFloat = showClose ? 20 : 8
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
                    in: NSRect(x: textStartX, y: rect.minY, width: max(12, textEndX - textStartX), height: rect.height),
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

        if isDraggingTab, let insertIdx = dropInsertionIndex {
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
            if tabs.count > 1 && closeHitRect(for: item.rect).contains(pt) {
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
            pendingDragIndex = idx
            pendingDragDownPoint = pt
            isDraggingTab = false
            dropInsertionIndex = nil
            return
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard pendingDragTabID != nil, pendingDragIndex != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !isDraggingTab {
            let dist = hypot(pt.x - pendingDragDownPoint.x, pt.y - pendingDragDownPoint.y)
            guard dist >= TabDragGeometry.dragThreshold else { return }
            isDraggingTab = true
        }
        let nextInsert = insertionIndex(forLocalPoint: pt)
        if dropInsertionIndex != nextInsert {
            dropInsertionIndex = nextInsert
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let wasDragging = isDraggingTab
        let clickedID = pendingDragTabID
        let fromIdx = pendingDragIndex
        let insertIdx = dropInsertionIndex

        pendingDragTabID = nil
        pendingDragIndex = nil
        isDraggingTab = false
        dropInsertionIndex = nil
        needsDisplay = true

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

        let newItem = NSMenuItem(title: "在此窗格新建标签页", action: #selector(actNewPaneTab), keyEquivalent: "")
        newItem.target = self
        menu.addItem(newItem)

        if let tab = targetTab {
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
            let closeItem = NSMenuItem(title: "关闭此窗格标签页", action: #selector(actClosePaneTab(_:)), keyEquivalent: "")
            closeItem.target = self
            closeItem.representedObject = tab.id
            closeItem.isEnabled = tabs.count > 1
            menu.addItem(closeItem)

            let closeOthersItem = NSMenuItem(title: "关闭此窗格其他标签页", action: #selector(actCloseOtherPaneTabs(_:)), keyEquivalent: "")
            closeOthersItem.target = self
            closeOthersItem.representedObject = tab.id
            closeOthersItem.isEnabled = tabs.count > 1
            menu.addItem(closeOthersItem)
        }
        return menu
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        onActivatePane?()
        let pt = convert(event.locationInWindow, from: nil)
        let targetTab = tabRects.first(where: { $0.rect.contains(pt) }).flatMap { item in
            tabs.first(where: { $0.id == item.id })
        }
        return buildContextMenu(for: targetTab)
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
}
