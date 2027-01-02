import AppKit

/// 内置终端多会话标签栏项元数据。
public struct TerminalSessionTabItem: Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let symbolName: String
    public let isRunning: Bool
    public let isRemote: Bool
    public let tooltipDetail: String?

    public init(
        id: UUID,
        title: String,
        symbolName: String,
        isRunning: Bool,
        isRemote: Bool,
        tooltipDetail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.isRunning = isRunning
        self.isRemote = isRemote
        self.tooltipDetail = tooltipDetail
    }
}

/// 终端顶部多会话标签条（单会话自动折叠，>= 2 会话展示 26pt 横向标签条）。
@MainActor
public final class TerminalSessionTabBarView: NSView {

    public var onSelectSession: ((UUID) -> Void)?
    public var onCloseSession: ((UUID) -> Void)?
    public var onCloseOtherSessions: ((UUID) -> Void)?
    public var onNewLocalSession: (() -> Void)?
    public var onRequestSessionMenu: ((NSView) -> Void)?

    public private(set) var items: [TerminalSessionTabItem] = []
    public private(set) var activeSessionID: UUID?

    private let bottomHairline = HairlineView(frame: .zero)
    private let addButton = IconToolButton(
        symbol: "plus",
        tooltip: GotooL10n.text("terminal.tabBar.newTab", defaultValue: "New Terminal Tab")
    )
    private var tabButtons: [TerminalTabChipView] = []
    public private(set) var typographyTier: TypographyTier = .standard

    internal var tabChipsForTesting: [TerminalTabChipView] { tabButtons }
    internal var addButtonForTesting: IconToolButton { addButton }

    public override var isFlipped: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        addButton.symbolPointSize = 11
        addButton.onClick = { [weak self] in self?.onNewLocalSession?() }
        addButton.onRightClick = { [weak self] _ in
            guard let self else { return }
            self.onRequestSessionMenu?(self.addButton)
        }
        addSubview(addButton)
        addSubview(bottomHairline)
        refreshShortcutTooltips()
        applyTheme()
    }

    public func refreshShortcutTooltips() {
        addButton.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("terminal.tabBar.newTab", defaultValue: "New Terminal Tab"),
            action: .newTerminalSession
        )
        for chip in tabButtons {
            chip.refreshTooltip()
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        for chip in tabButtons {
            chip.typographyTier = tier
            chip.needsDisplay = true
        }
        needsLayout = true
    }

    public func updateSessions(_ newItems: [TerminalSessionTabItem], activeID: UUID?) {
        let itemsChanged = items != newItems
        let activeChanged = activeSessionID != activeID
        items = newItems
        activeSessionID = activeID
        rebuildTabChips()
        needsLayout = true
        if itemsChanged {
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        if activeChanged {
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.surfaceBackground.cgColor
        bottomHairline.lineColor = theme.hairline
        addButton.needsDisplay = true
        for chip in tabButtons {
            chip.needsDisplay = true
        }
    }

    private func rebuildTabChips() {
        for view in tabButtons {
            view.removeFromSuperview()
        }
        tabButtons.removeAll()

        let canClose = items.count > 1
        for (idx, item) in items.enumerated() {
            let chip = TerminalTabChipView(
                item: item,
                isActive: item.id == activeSessionID,
                canClose: canClose,
                typographyTier: typographyTier
            )
            chip.onSelect = { [weak self] id in self?.onSelectSession?(id) }
            chip.onClose = { [weak self] id in self?.onCloseSession?(id) }
            chip.onCloseOthers = { [weak self] id in self?.onCloseOtherSessions?(id) }
            chip.onNewLocal = { [weak self] in self?.onNewLocalSession?() }
            chip.onMoveFocus = { [weak self] delta in
                self?.moveChipFocus(from: idx, delta: delta)
            }
            addSubview(chip)
            tabButtons.append(chip)
        }
        GotooKeyViewLoop.chain(tabButtons + [addButton])
    }

    private func moveChipFocus(from index: Int, delta: Int) {
        let targets: [NSView] = tabButtons + [addButton]
        guard !targets.isEmpty else { return }
        let nextIndex = (index + delta + targets.count) % targets.count
        window?.makeFirstResponder(targets[nextIndex])
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        bottomHairline.frame = NSRect(x: 0, y: h - DesignTokens.strokeHairline, width: w, height: DesignTokens.strokeHairline)

        let btnSize = DesignTokens.minPointerTarget
        let rightPad: CGFloat = 6
        addButton.frame = NSRect(x: max(rightPad, w - rightPad - btnSize), y: floor((h - btnSize) / 2), width: btnSize, height: btnSize)

        let count = tabButtons.count
        guard count > 0 else { return }
        let leftPad: CGFloat = 6
        let gap: CGFloat = 4
        let totalChipsArea = max(24, addButton.frame.minX - leftPad - 4)
        let rawChipW = floor((totalChipsArea - gap * CGFloat(max(0, count - 1))) / CGFloat(count))
        let chipW = min(150, max(16, rawChipW))
        let chipH: CGFloat = max(DesignTokens.minPointerTarget, h - 2)
        let chipY: CGFloat = floor((h - chipH) / 2)

        var x = leftPad
        for chip in tabButtons {
            let maxAllowedW = max(0, (addButton.frame.minX - 4) - x)
            let wForChip = min(chipW, maxAllowedW)
            chip.frame = NSRect(x: x, y: chipY, width: wForChip, height: chipH)
            x += wForChip + gap
        }
    }

    internal var addButtonFrameForTesting: NSRect { addButton.frame }
    internal var chipFramesForTesting: [NSRect] { tabButtons.map(\.frame) }
    internal var chipCloseHitRectsForTesting: [NSRect] { tabButtons.map(\.closeHitRect) }
}

@MainActor
internal final class TerminalTabChipView: GotooFocusableView {

    let item: TerminalSessionTabItem
    let isActive: Bool
    let canClose: Bool
    var typographyTier: TypographyTier
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onCloseOthers: ((UUID) -> Void)?
    var onNewLocal: (() -> Void)?
    var onMoveFocus: ((Int) -> Void)?

    private var isHovered = false
    private var isCloseHovered = false

    override var isFlipped: Bool { true }

    init(item: TerminalSessionTabItem, isActive: Bool, canClose: Bool, typographyTier: TypographyTier) {
        self.item = item
        self.isActive = isActive
        self.canClose = canClose
        self.typographyTier = typographyTier
        super.init(frame: .zero)
        wantsLayer = true
        refreshTooltip()
    }

    func refreshTooltip() {
        let base = (item.tooltipDetail?.isEmpty == false) ? item.tooltipDetail! : item.title
        let closeSC = AppState.shared.binding(for: .closeTerminalSession).displayString
        let switchHint = GotooL10n.text("terminal.tabBar.tooltip.switch", defaultValue: "Switch ⌃⇥")
        let closeHint =
            closeSC.isEmpty
            ? GotooL10n.text("terminal.tabBar.tooltip.close", defaultValue: "Close")
            : GotooL10n.format("terminal.tabBar.tooltip.closeWithShortcut", defaultValue: "Close %@", closeSC)
        if isActive {
            toolTip = canClose ? "\(base) · \(switchHint) · \(closeHint)" : "\(base) · \(closeHint)"
        } else if canClose {
            toolTip = closeSC.isEmpty ? "\(base) · \(switchHint)" : "\(base) · \(switchHint) · \(closeHint)"
        } else {
            toolTip = base
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        buildContextMenu()
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let newItem = NSMenuItem(
            title: GotooL10n.text("terminal.tabBar.newTab", defaultValue: "New Terminal Tab"),
            action: #selector(menuNewTab),
            keyEquivalent: ""
        )
        newItem.target = self
        newItem.applyShortcut(.newTerminalSession)
        menu.addItem(newItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: GotooL10n.text("terminal.tabBar.closeTab", defaultValue: "Close Tab"),
            action: #selector(menuCloseThisTab),
            keyEquivalent: ""
        )
        closeItem.target = self
        closeItem.applyShortcut(.closeTerminalSession)
        closeItem.isEnabled = canClose
        menu.addItem(closeItem)

        let closeOthersItem = NSMenuItem(
            title: GotooL10n.text("terminal.tabBar.closeOtherTabs", defaultValue: "Close Other Tabs"),
            action: #selector(menuCloseOtherTabs),
            keyEquivalent: ""
        )
        closeOthersItem.target = self
        closeOthersItem.isEnabled = canClose
        menu.addItem(closeOthersItem)

        return menu
    }

    @objc private func menuNewTab() {
        onNewLocal?()
    }

    @objc private func menuCloseThisTab() {
        onClose?(item.id)
    }

    @objc private func menuCloseOtherTabs() {
        onCloseOthers?(item.id)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var closeHitRect: NSRect {
        let side = DesignTokens.minPointerTarget
        return NSRect(
            x: max(0, bounds.width - side),
            y: floor((bounds.height - side) / 2),
            width: min(side, bounds.width),
            height: min(side, bounds.height)
        )
    }

    override var focusRingCornerRadius: CGFloat { 6 }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 123 {  // Left arrow
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 124 {  // Right arrow
            onMoveFocus?(1)
            return
        }
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {  // Delete / Forward Delete
            if canClose {
                onClose?(item.id)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(item.id)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        let menu = buildContextMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        return true
    }

    private var closeRect: NSRect {
        let side: CGFloat = 14
        let hit = closeHitRect
        return NSRect(x: floor(hit.midX - side / 2), y: floor((bounds.height - side) / 2), width: side, height: side)
    }

    override func updateTrackingAreas() {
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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateCloseHover(with: event)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateCloseHover(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isCloseHovered = false
        needsDisplay = true
    }

    private func updateCloseHover(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = canClose && closeHitRect.contains(pt)
        if next != isCloseHovered {
            isCloseHovered = next
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        if canClose && closeHitRect.contains(pt) {
            onClose?(item.id)
        } else {
            onSelect?(item.id)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        if isActive {
            theme.surfaceRaised.setFill()
            path.fill()
            theme.hairline.setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        } else if isHovered {
            theme.controlHover.setFill()
            path.fill()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let showClose = canClose && (isActive || isHovered)
        let contentRight = showClose ? (closeRect.minX - 2) : (bounds.width - 5)

        let dotColor: NSColor
        if !item.isRunning {
            dotColor = theme.inkTertiary
        } else if item.isRemote {
            dotColor = theme.accent
        } else {
            dotColor = theme.success
        }

        let font =
            (typographyTier == .standard)
            ? DesignTokens.fontSmall(11)
            : DesignTokens.typography(for: typographyTier).chromeTabRegularFont
        let textColor = isActive ? theme.inkPrimary : theme.inkSecondary
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: p,
        ]

        let iconTextRect = NSRect(x: 6, y: 0, width: max(20, contentRight - 6), height: bounds.height)
        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: item.symbolName,
            symbolPointSize: 10,
            symbolWeight: .medium,
            title: item.title,
            attributes: attrs,
            tint: dotColor,
            in: iconTextRect,
            horizontalInset: 0,
            spacing: 4,
            accessibilityDescription: item.title,
            isFlipped: true,
            backingScale: scale
        )

        if showClose {
            let cRect = closeRect
            if isCloseHovered {
                theme.controlHover.setFill()
                NSBezierPath(ovalIn: cRect).fill()
            }
            GotooSymbolMetrics.drawCenteredSymbol(
                "xmark",
                pointSize: 8.5,
                weight: .semibold,
                tint: isCloseHovered ? theme.inkPrimary : theme.inkTertiary,
                in: NSRect(x: cRect.minX, y: 0, width: cRect.width, height: bounds.height),
                accessibilityDescription: GotooL10n.text("terminal.tabBar.closeSession", defaultValue: "Close Session"),
                backingScale: scale,
                isFlipped: true
            )
        }

        drawKeyboardFocusRingIfNeeded()
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { item.title }
    override func accessibilityValue() -> Any? { isActive ? 1 : 0 }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        let tabProxy = GotooAccessibilityProxyElement(
            hostView: self,
            role: .radioButton,
            localFrame: { [weak self] in
                guard let self else { return .zero }
                if self.canClose {
                    return NSRect(x: 0, y: 0, width: max(1, self.closeRect.minX - 2), height: self.bounds.height)
                }
                return self.bounds
            },
            label: { [weak self] in self?.item.title },
            help: { [weak self] in self?.toolTip },
            value: { [weak self] in (self?.isActive == true) ? 1 : 0 },
            isSelected: { [weak self] in self?.isActive == true },
            onPress: { [weak self] in
                guard let self else { return false }
                self.onSelect?(self.item.id)
                return true
            }
        )
        children.append(tabProxy)

        if canClose {
            let closeProxy = GotooAccessibilityProxyElement(
                hostView: self,
                role: .button,
                localFrame: { [weak self] in self?.closeRect ?? .zero },
                label: { [weak self] in
                    guard let title = self?.item.title else {
                        return GotooL10n.text("terminal.tabBar.closeSession", defaultValue: "Close Session")
                    }
                    return GotooL10n.format("terminal.tabBar.closeSessionFormat", defaultValue: "Close Session: %@", title)
                },
                onPress: { [weak self] in
                    guard let self else { return false }
                    self.onClose?(self.item.id)
                    return true
                }
            )
            children.append(closeProxy)
        }

        return children
    }
}
