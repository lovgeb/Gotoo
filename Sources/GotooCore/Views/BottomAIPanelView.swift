import AppKit
import GotooAI

/// 底部嵌入式 AI 工作台面板模式（工作原理与左右边栏一致，在主窗口内展开/切换/拖拽高度/收起，不弹出独立悬浮窗口）。
public enum BottomAIPanelMode: Int, CaseIterable, Codable, Sendable {
    case inbox = 0
    case dedupe = 1
    case timeline = 2

    public var title: String {
        switch self {
        case .inbox:
            return GotooL10n.text("bottomAIPanel.mode.inbox", defaultValue: "Smart Inbox")
        case .dedupe:
            return GotooL10n.text("bottomAIPanel.mode.dedupe", defaultValue: "Visual & Byte Dedupe")
        case .timeline:
            return GotooL10n.text("bottomAIPanel.mode.timeline", defaultValue: "Activity Timeline")
        }
    }

    public var shortTitle: String {
        switch self {
        case .inbox:
            return GotooL10n.text("bottomAIPanel.mode.inboxShort", defaultValue: "Inbox")
        case .dedupe:
            return GotooL10n.text("bottomAIPanel.mode.dedupeShort", defaultValue: "Dedupe")
        case .timeline:
            return GotooL10n.text("bottomAIPanel.mode.timelineShort", defaultValue: "Timeline")
        }
    }

    public var symbolName: String {
        switch self {
        case .inbox: return "tray.2.fill"
        case .dedupe: return "square.on.square.dashed"
        case .timeline: return "clock.arrow.2.circlepath"
        }
    }

    public var shortcutAction: ShortcutActionID {
        switch self {
        case .inbox: return .aiAutoInbox
        case .dedupe: return .aiDedupe
        case .timeline: return .aiTimeline
        }
    }
}

/// 顶部无痕拖拽调整高度热区（遵循 macOS 原生风格，不显示视觉横线，支持边缘上下拖拽改高度、下拉过阈值预览收起、双击恢复默认高度，以及键盘上下箭头调高与回车/空格重置）。
@MainActor
internal final class BottomPanelResizeBar: GotooFocusableView {
    var onDragBegan: (() -> Void)?
    var onDragDeltaY: ((CGFloat) -> Void)?
    var onDragEnded: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var currentHeightProvider: (() -> CGFloat)?
    var onAccessibilityStepHeight: ((CGFloat) -> Void)?
    var onKeyboardResizeDelta: ((CGFloat) -> Void)?

    private var dragStartScreenY: CGFloat = 0
    private var lastDeltaY: CGFloat = 0
    private var isDragging = false

    override var focusRingCornerRadius: CGFloat { 2 }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? {
        GotooL10n.text("bottomAIPanel.resizeBar.accessibilityLabel", defaultValue: "Resize bottom panel height")
    }
    override func accessibilityHelp() -> String? {
        GotooL10n.text(
            "bottomAIPanel.resizeBar.accessibilityHelp",
            defaultValue: "Resize the bottom AI panel height, or press to reset to default height"
        )
    }
    override func accessibilityValue() -> Any? {
        let height = currentHeightProvider?() ?? superview?.bounds.height ?? BottomAIPanelView.defaultHeight
        return Int(height.rounded())
    }

    override func accessibilityPerformIncrement() -> Bool {
        if let onAccessibilityStepHeight {
            onAccessibilityStepHeight(24)
        } else {
            onDragBegan?()
            onDragDeltaY?(24)
            onDragEnded?(24)
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        if let onAccessibilityStepHeight {
            onAccessibilityStepHeight(-24)
        } else {
            onDragBegan?()
            onDragDeltaY?(-24)
            onDragEnded?(-24)
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        onDoubleClick?()
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty && (event.keyCode == 126 || event.keyCode == 125) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 48 : 16
            let delta: CGFloat = (event.keyCode == 126) ? step : -step
            onKeyboardResizeDelta?(delta)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onDoubleClick?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        if event.clickCount >= 2 {
            onDoubleClick?()
            return
        }
        isDragging = true
        lastDeltaY = 0
        dragStartScreenY = NSEvent.mouseLocation.y
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let currentY = NSEvent.mouseLocation.y
        let delta = currentY - dragStartScreenY
        lastDeltaY = delta
        onDragDeltaY?(delta)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        let finalDelta = lastDeltaY
        lastDeltaY = 0
        onDragEnded?(finalDelta)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isKeyboardFocused {
            let rect = bounds.insetBy(dx: 1, dy: 0.5)
            guard rect.width > 2, rect.height > 1 else { return }
            let theme = AppState.shared.resolvedTheme
            let path = NSBezierPath(roundedRect: rect, xRadius: max(1, rect.height / 2), yRadius: max(1, rect.height / 2))
            theme.accent.setFill()
            path.fill()
        }
    }
}

/// 主窗口底部一体化集约型 AI 抽屉容器：顶栏提供模式切换器、待审徽章、目录上下文、当前模式工具条与展开/收起按钮，并与底部状态栏保持同步。
@MainActor
public final class BottomAIPanelView: NSView, TextScaleResponsive {

    private enum HeightMenuAction {
        case step(CGFloat)
        case preset(CGFloat)
        case resetDefault
    }

    public static let defaultHeight: CGFloat = 236
    public static let minHeight: CGFloat = 172
    public static let collapseThresholdHeight: CGFloat = 116

    public var onModeSelected: ((BottomAIPanelMode) -> Void)?
    public var onCollapseRequested: (() -> Void)?
    public var onToggleExpandRequested: (() -> Void)?
    public var onHeightChanged: ((CGFloat, Bool) -> Void)?
    public var onResetHeightRequested: (() -> Void)?

    public private(set) var mode: BottomAIPanelMode = .inbox
    public var currentMode: BottomAIPanelMode { mode }
    public var hasSidebar: Bool = true {
        didSet {
            if hasSidebar != oldValue {
                leadingConstraint?.constant = hasSidebar ? 4 : DesignTokens.windowEdgeMargin
                needsLayout = true
            }
        }
    }

    public var resizeBarFrame: NSRect { resizeBar.frame }
    public var announcementService: AccessibilityAnnouncementService = .shared
    public var headerBarFrame: NSRect { headerBar.frame }
    public var bodyContainerFrame: NSRect { bodyContainer.frame }
    public var cardContainerFrameInPanel: NSRect { panelCard.frame }
    public var isCompactHeaderMode: Bool { isCompactHeader }
    public var isCollapsePreviewVisible: Bool { isCollapsePreview }
    public var hasVisibleResizeGrabber: Bool { !resizeBar.subviews.isEmpty }
    public var hasModeSwitcherInHeader: Bool { true }
    public var headerBarViewForTesting: NSView { headerBar }
    public var modeSwitcherForTesting: GotooSegmentedPill { modeSeg }
    public var contextTextForTesting: String { contextLabel.stringValue }
    public var isContextTextVisibleForTesting: Bool { !contextLabel.isHidden && !contextLabel.stringValue.isEmpty }
    public var pendingInboxCountForTesting: Int { pendingInboxCount }
    public var pendingBadgeTextForTesting: String { pendingBadgeLabel.stringValue }
    public var isPendingBadgeVisibleForTesting: Bool { !pendingBadgeContainer.isHidden }
    internal var resizeBarForTesting: BottomPanelResizeBar { resizeBar }
    internal var heightMenuButtonForTesting: IconToolButton { heightMenuBtn }
    internal var expandToggleButtonForTesting: IconToolButton { expandToggleBtn }
    internal var collapseButtonForTesting: IconToolButton { collapseBtn }
    internal var pendingBadgeContainerForTesting: BackgroundView { pendingBadgeContainer }
    internal var pendingBadgeLabelForTesting: GotooCenteredLabel { pendingBadgeLabel }
    internal var contextLabelForTesting: GotooCenteredLabel { contextLabel }
    internal var collapseHintLabelForTesting: NSTextField { collapseHintLabel }

    private let panelCard = FramedPanelCardView(frame: .zero)
    private var cardContainer: NSView { panelCard.contentContainer }
    private let resizeBar = BottomPanelResizeBar(frame: .zero)
    private let headerBar = NSView(frame: .zero)
    private let modeSeg = GotooSegmentedPill(frame: .zero)
    private let pendingBadgeContainer = BackgroundView(frame: .zero)
    private let pendingBadgeLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontMonoDigits(10, weight: .semibold), alignment: .center)
    private let contextLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontSmall(11), alignment: .left)
    private let leftMetaStack = NSStackView(frame: .zero)
    private let accessoryContainer = NSView(frame: .zero)
    private let collapseHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("bottomAIPanel.collapseHint", defaultValue: "Release to collapse panel"),
        font: DesignTokens.fontMedium(11),
        alignment: .right,
        centerByInkContent: true
    )
    private let heightMenuBtn = IconToolButton(
        symbol: "arrow.up.and.down",
        tooltip: GotooL10n.text("bottomAIPanel.heightMenuTooltip", defaultValue: "Adjust bottom panel height")
    )
    private let expandToggleBtn = IconToolButton(
        symbol: "arrow.up.left.and.arrow.down.right",
        tooltip: GotooL10n.text("bottomAIPanel.expandTooltip", defaultValue: "Expand bottom panel height")
    )
    private let collapseBtn = IconToolButton(
        symbol: "chevron.down",
        tooltip: GotooL10n.text("bottomAIPanel.collapseTooltip", defaultValue: "Collapse bottom panel (Esc)")
    )
    private let headerHairline = HairlineView(frame: .zero)
    private let bodyContainer = NSView(frame: .zero)

    private var leadingConstraint: NSLayoutConstraint?
    private var headerBarHeightConstraint: NSLayoutConstraint?
    private var modeSegHeightConstraint: NSLayoutConstraint?
    private var pendingBadgeHeightConstraint: NSLayoutConstraint?
    private var pendingBadgeMinWidthConstraint: NSLayoutConstraint?
    private var contextLabelHeightConstraint: NSLayoutConstraint?
    private var collapseHintHeightConstraint: NSLayoutConstraint?
    private var accessoryContainerHeightConstraint: NSLayoutConstraint?
    private var mountedViews: [BottomAIPanelMode: NSView] = [:]
    private var mountedAccessories: [BottomAIPanelMode: NSView] = [:]
    private var dragInitialHeight: CGFloat = BottomAIPanelView.defaultHeight
    private var isCompactHeader: Bool = false
    private var isCollapsePreview: Bool = false
    private var isExpanded: Bool = false
    private var contextTextValue: String = ""
    private var pendingInboxCount: Int = 0
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTypographyFonts()
        updateScaledHeaderMetrics()
        needsLayout = true
    }

    public func applyTextScale() {
        applyTypographyFonts()
        modeSeg.applyTextScale()
        updateScaledHeaderMetrics()
        needsLayout = true
        needsDisplay = true
    }

    private func applyTypographyFonts() {
        let scale = DesignTokens.typography(for: typographyTier)
        collapseHintLabel.font = DesignTokens.fontMedium(scale.metaSize)
        collapseHintLabel.needsDisplay = true
        contextLabel.font = DesignTokens.fontSmall(scale.metaSize)
        contextLabel.needsDisplay = true
        pendingBadgeLabel.font = DesignTokens.fontMonoDigits(max(9.5, scale.microSize), weight: .semibold)
        pendingBadgeLabel.needsDisplay = true
    }

    private func updateScaledHeaderMetrics() {
        let isScaled = DesignTokens.activeTextScale > 1.0

        let badgeLineH = ceil(pendingBadgeLabel.font.ascender - pendingBadgeLabel.font.descender)
        let badgeHeight: CGFloat =
            isScaled
            ? max(DesignTokens.scaledDimension(16), badgeLineH + 4)
            : 16
        let badgeMinWidth: CGFloat = isScaled ? DesignTokens.scaledDimension(18) : 18

        let contextLineH = ceil(contextLabel.font.ascender - contextLabel.font.descender)
        let contextHeight: CGFloat =
            isScaled
            ? max(DesignTokens.scaledDimension(22), contextLineH + 6)
            : 22

        let collapseFont =
            collapseHintLabel.font
            ?? DesignTokens.fontMedium(DesignTokens.typography(for: typographyTier).metaSize)
        let collapseLineH = ceil(collapseFont.ascender - collapseFont.descender)
        let collapseHeight: CGFloat =
            isScaled
            ? max(DesignTokens.scaledDimension(22), collapseLineH + 6)
            : 22

        let modeSegHeight: CGFloat =
            isScaled
            ? max(DesignTokens.scaledDimension(24), modeSeg.intrinsicContentSize.height)
            : 24

        let maxContentHeight = max(
            DesignTokens.minPointerTargetSize,
            max(modeSegHeight, max(badgeHeight, max(contextHeight, collapseHeight)))
        )
        let headerHeight: CGFloat =
            isScaled
            ? max(DesignTokens.scaledDimension(34), maxContentHeight + 10)
            : 34

        pendingBadgeHeightConstraint?.constant = badgeHeight
        pendingBadgeMinWidthConstraint?.constant = badgeMinWidth
        pendingBadgeContainer.cornerRadius = badgeHeight / 2
        contextLabelHeightConstraint?.constant = contextHeight
        collapseHintHeightConstraint?.constant = collapseHeight
        modeSegHeightConstraint?.constant = modeSegHeight
        accessoryContainerHeightConstraint?.constant = modeSegHeight
        headerBarHeightConstraint?.constant = headerHeight
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        panelCard.cornerRadius = DesignTokens.paneCornerRadius
        panelCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelCard)

        resizeBar.translatesAutoresizingMaskIntoConstraints = false
        resizeBar.onDragBegan = { [weak self] in
            guard let self else { return }
            self.dragInitialHeight = max(Self.minHeight, self.bounds.height)
        }
        resizeBar.onDragDeltaY = { [weak self] deltaY in
            guard let self else { return }
            let proposed = self.dragInitialHeight + deltaY
            self.onHeightChanged?(proposed, false)
        }
        resizeBar.onDragEnded = { [weak self] deltaY in
            guard let self else { return }
            let proposed = self.dragInitialHeight + deltaY
            self.onHeightChanged?(proposed, true)
        }
        resizeBar.onDoubleClick = { [weak self] in
            self?.onResetHeightRequested?()
        }
        resizeBar.currentHeightProvider = { [weak self] in
            self?.bounds.height ?? Self.defaultHeight
        }
        resizeBar.onAccessibilityStepHeight = { [weak self] delta in
            guard let self else { return }
            let next = max(Self.minHeight, self.bounds.height + delta)
            self.onHeightChanged?(next, true)
        }
        resizeBar.onKeyboardResizeDelta = { [weak self] delta in
            guard let self else { return }
            let base = max(Self.minHeight, self.bounds.height)
            self.onHeightChanged?(base + delta, true)
        }

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        accessoryContainer.translatesAutoresizingMaskIntoConstraints = false

        modeSeg.iconItemWidth = 24
        modeSeg.setContentHuggingPriority(.required, for: .horizontal)
        modeSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        modeSeg.translatesAutoresizingMaskIntoConstraints = false
        modeSeg.onSelect = { [weak self] idx in
            guard let self, let nextMode = BottomAIPanelMode(rawValue: idx) else { return }
            self.setMode(nextMode, notify: true)
        }
        rebuildModeSwitcherItems()

        pendingBadgeContainer.cornerRadius = 8
        pendingBadgeContainer.isHidden = true
        pendingBadgeContainer.translatesAutoresizingMaskIntoConstraints = false
        pendingBadgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        pendingBadgeContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
        pendingBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        pendingBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        pendingBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        pendingBadgeContainer.addSubview(pendingBadgeLabel)
        let badgeH = pendingBadgeContainer.heightAnchor.constraint(equalToConstant: 16)
        let badgeMinW = pendingBadgeContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 18)
        pendingBadgeHeightConstraint = badgeH
        pendingBadgeMinWidthConstraint = badgeMinW
        NSLayoutConstraint.activate([
            badgeH,
            badgeMinW,
            pendingBadgeLabel.leadingAnchor.constraint(equalTo: pendingBadgeContainer.leadingAnchor, constant: 5),
            pendingBadgeLabel.trailingAnchor.constraint(equalTo: pendingBadgeContainer.trailingAnchor, constant: -5),
            pendingBadgeLabel.topAnchor.constraint(equalTo: pendingBadgeContainer.topAnchor),
            pendingBadgeLabel.bottomAnchor.constraint(equalTo: pendingBadgeContainer.bottomAnchor),
        ])

        contextLabel.lineBreakMode = .byTruncatingMiddle
        contextLabel.isHidden = true
        contextLabel.translatesAutoresizingMaskIntoConstraints = false
        contextLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        contextLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let contextH = contextLabel.heightAnchor.constraint(equalToConstant: 22)
        contextLabelHeightConstraint = contextH
        let contextMaxW = contextLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 140)
        contextMaxW.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contextH,
            contextMaxW,
        ])

        leftMetaStack.orientation = .horizontal
        leftMetaStack.alignment = .centerY
        leftMetaStack.spacing = 6
        leftMetaStack.detachesHiddenViews = true
        leftMetaStack.translatesAutoresizingMaskIntoConstraints = false
        leftMetaStack.addArrangedSubview(pendingBadgeContainer)
        leftMetaStack.addArrangedSubview(contextLabel)

        collapseHintLabel.font = DesignTokens.fontMedium(11)
        collapseHintLabel.alignment = .right
        collapseHintLabel.isHidden = true
        collapseHintLabel.translatesAutoresizingMaskIntoConstraints = false

        heightMenuBtn.acceptsKeyboardFocus = true
        heightMenuBtn.symbolPointSize = 11
        heightMenuBtn.setAccessibilityLabel(
            GotooL10n.text("bottomAIPanel.heightMenuTooltip", defaultValue: "Adjust bottom panel height")
        )
        heightMenuBtn.translatesAutoresizingMaskIntoConstraints = false
        heightMenuBtn.onClick = { [weak self] in
            self?.presentHeightActionMenu()
        }
        heightMenuBtn.onKeyboardOpenMenu = { [weak self] in
            self?.presentHeightActionMenu()
        }

        expandToggleBtn.acceptsKeyboardFocus = true
        expandToggleBtn.symbolPointSize = 10.5
        expandToggleBtn.setAccessibilityLabel(
            GotooL10n.text("bottomAIPanel.expandTooltip", defaultValue: "Expand bottom panel height")
        )
        expandToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        expandToggleBtn.onClick = { [weak self] in
            self?.onToggleExpandRequested?()
        }

        collapseBtn.acceptsKeyboardFocus = true
        collapseBtn.symbolPointSize = 11
        collapseBtn.setAccessibilityLabel(
            GotooL10n.text("bottomAIPanel.collapseAccessibilityLabel", defaultValue: "Collapse bottom panel")
        )
        collapseBtn.translatesAutoresizingMaskIntoConstraints = false
        collapseBtn.onClick = { [weak self] in
            self?.onCollapseRequested?()
        }

        headerHairline.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [modeSeg, leftMetaStack, accessoryContainer, collapseHintLabel, heightMenuBtn, expandToggleBtn, collapseBtn, headerHairline] {
            headerBar.addSubview(v)
        }
        for v: NSView in [headerBar, bodyContainer, resizeBar] {
            cardContainer.addSubview(v)
        }

        let lead = panelCard.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        leadingConstraint = lead
        let headerH = headerBar.heightAnchor.constraint(equalToConstant: 34)
        headerBarHeightConstraint = headerH
        let modeSegH = modeSeg.heightAnchor.constraint(equalToConstant: 24)
        modeSegHeightConstraint = modeSegH
        let collapseHintH = collapseHintLabel.heightAnchor.constraint(equalToConstant: 22)
        collapseHintHeightConstraint = collapseHintH
        let btnSize = DesignTokens.minPointerTargetSize
        let accessoryH = accessoryContainer.heightAnchor.constraint(equalToConstant: btnSize)
        accessoryContainerHeightConstraint = accessoryH
        let btnGap = DesignTokens.compactControlGap

        NSLayoutConstraint.activate([
            panelCard.topAnchor.constraint(equalTo: topAnchor),
            lead,
            panelCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            panelCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            headerBar.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            headerH,

            resizeBar.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            resizeBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 8),
            resizeBar.trailingAnchor.constraint(equalTo: heightMenuBtn.leadingAnchor, constant: -btnGap),
            resizeBar.heightAnchor.constraint(equalToConstant: 4),

            modeSeg.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 8),
            modeSeg.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            modeSegH,

            leftMetaStack.leadingAnchor.constraint(equalTo: modeSeg.trailingAnchor, constant: 6),
            leftMetaStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            collapseBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            collapseBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            collapseBtn.widthAnchor.constraint(equalToConstant: btnSize),
            collapseBtn.heightAnchor.constraint(equalToConstant: btnSize),

            expandToggleBtn.trailingAnchor.constraint(equalTo: collapseBtn.leadingAnchor, constant: -btnGap),
            expandToggleBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandToggleBtn.widthAnchor.constraint(equalToConstant: btnSize),
            expandToggleBtn.heightAnchor.constraint(equalToConstant: btnSize),

            heightMenuBtn.trailingAnchor.constraint(equalTo: expandToggleBtn.leadingAnchor, constant: -btnGap),
            heightMenuBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            heightMenuBtn.widthAnchor.constraint(equalToConstant: btnSize),
            heightMenuBtn.heightAnchor.constraint(equalToConstant: btnSize),

            accessoryContainer.leadingAnchor.constraint(equalTo: leftMetaStack.trailingAnchor, constant: 8),
            accessoryContainer.trailingAnchor.constraint(equalTo: heightMenuBtn.leadingAnchor, constant: -6),
            accessoryContainer.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            accessoryH,

            collapseHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerBar.leadingAnchor, constant: 10),
            collapseHintLabel.trailingAnchor.constraint(equalTo: heightMenuBtn.leadingAnchor, constant: -8),
            collapseHintLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            collapseHintH,

            headerHairline.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            headerHairline.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            headerHairline.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            bodyContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            bodyContainer.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            bodyContainer.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
        ])

        applyTypographyFonts()
        updateScaledHeaderMetrics()
        refreshCollapseTooltip()
        applyTheme()
    }

    public override func layout() {
        let w = bounds.width
        if w > 0 {
            let compact = w < 640
            if compact != isCompactHeader {
                isCompactHeader = compact
                rebuildModeSwitcherItems()
                syncHeaderVisibility()
                updateScaledHeaderMetrics()
            }
        }
        super.layout()
    }

    public func mountContentView(_ contentView: NSView, for panelMode: BottomAIPanelMode) {
        if let existing = mountedViews[panelMode] {
            if existing === contentView {
                syncMountedVisibility()
                return
            }
            existing.removeFromSuperview()
        }
        contentView.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
        ])
        mountedViews[panelMode] = contentView
        syncMountedVisibility()
    }

    public func mountHeaderAccessory(_ accessoryView: NSView, for panelMode: BottomAIPanelMode) {
        if let existing = mountedAccessories[panelMode] {
            if existing === accessoryView {
                syncMountedVisibility()
                return
            }
            existing.removeFromSuperview()
        }
        accessoryView.translatesAutoresizingMaskIntoConstraints = false
        accessoryContainer.addSubview(accessoryView)
        NSLayoutConstraint.activate([
            accessoryView.topAnchor.constraint(equalTo: accessoryContainer.topAnchor),
            accessoryView.leadingAnchor.constraint(equalTo: accessoryContainer.leadingAnchor),
            accessoryView.trailingAnchor.constraint(equalTo: accessoryContainer.trailingAnchor),
            accessoryView.bottomAnchor.constraint(equalTo: accessoryContainer.bottomAnchor),
        ])
        mountedAccessories[panelMode] = accessoryView
        syncMountedVisibility()
    }

    public func setMode(_ newMode: BottomAIPanelMode, notify: Bool = false) {
        let changed = (mode != newMode)
        mode = newMode
        modeSeg.selectedIndex = newMode.rawValue
        syncMountedVisibility()
        refreshCollapseTooltip()
        if changed {
            announcementService.announce(
                String(
                    format: GotooL10n.text(
                        "bottomAIPanel.announcedModeSwitched",
                        defaultValue: "Switched to %@"
                    ),
                    newMode.title
                ),
                priority: .medium,
                channel: .bottomAIPanel,
                element: window ?? self
            )
        }
        if notify {
            onModeSelected?(newMode)
        }
    }

    public func setContextText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        contextTextValue = trimmed
        contextLabel.stringValue = trimmed
        contextLabel.toolTip = trimmed.isEmpty ? nil : trimmed
        syncHeaderVisibility()
        needsLayout = true
    }

    public func setExpandedState(_ expanded: Bool, announce: Bool = true) {
        let changed = (isExpanded != expanded)
        isExpanded = expanded
        let tooltip =
            expanded
            ? GotooL10n.text("bottomAIPanel.restoreHeightTooltip", defaultValue: "Restore default height")
            : GotooL10n.text("bottomAIPanel.expandTooltip", defaultValue: "Expand bottom panel height")
        expandToggleBtn.isToggledOn = expanded
        expandToggleBtn.symbolName =
            expanded
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right"
        expandToggleBtn.toolTip = tooltip
        expandToggleBtn.setAccessibilityLabel(tooltip)
        if changed {
            NSAccessibility.post(element: expandToggleBtn, notification: .valueChanged)
        }
        if announce && changed {
            announcementService.announce(
                expanded
                    ? GotooL10n.text("bottomAIPanel.announcedExpanded", defaultValue: "Bottom panel expanded")
                    : GotooL10n.text("bottomAIPanel.announcedRestored", defaultValue: "Bottom panel height restored"),
                priority: .medium,
                channel: .bottomAIPanel,
                element: window ?? self
            )
        }
    }

    public func setCollapsePreviewActive(_ active: Bool) {
        guard isCollapsePreview != active else { return }
        isCollapsePreview = active
        cardContainer.alphaValue = active ? 0.76 : 1.0
        syncHeaderVisibility()
        collapseHintLabel.isHidden = !active
        let theme = AppState.shared.resolvedTheme
        panelCard.applyTheme(
            theme,
            style: .dockedElevatedPane,
            surfaceColor: theme.canvasBackground,
            borderColorOverride: active ? theme.warning : nil
        )
        if active {
            announcementService.announce(
                collapseHintLabel.stringValue,
                priority: .low,
                channel: .bottomAIPanel,
                element: window ?? self
            )
        }
    }

    public func updatePendingInboxCount(_ count: Int) {
        let clamped = max(0, count)
        pendingInboxCount = clamped
        pendingBadgeLabel.stringValue = clamped > 99 ? "99+" : (clamped > 0 ? "\(clamped)" : "")
        let description =
            clamped > 0
            ? String(
                format: GotooL10n.text(
                    "bottomAIPanel.pendingInboxDescription",
                    defaultValue: "Smart Inbox has %d pending suggestions"
                ),
                clamped
            )
            : nil
        pendingBadgeContainer.toolTip = description
        pendingBadgeLabel.setAccessibilityLabel(description)
        rebuildModeSwitcherItems()
        syncHeaderVisibility()
        needsLayout = true
    }

    public func refreshShortcutTooltips() {
        refreshCollapseTooltip()
        rebuildModeSwitcherItems()
    }

    private func rebuildModeSwitcherItems() {
        let items: [GotooSegmentedPill.Item] = BottomAIPanelMode.allCases.map { itemMode in
            let tipBase: String
            if itemMode == .inbox && pendingInboxCount > 0 {
                tipBase = String(
                    format: GotooL10n.text(
                        "bottomAIPanel.inboxModePendingTooltip",
                        defaultValue: "%@ (%d pending)"
                    ),
                    itemMode.title,
                    pendingInboxCount
                )
            } else {
                tipBase = itemMode.title
            }
            let tip = GotooTooltipController.tooltipText(tipBase, action: itemMode.shortcutAction)
            if isCompactHeader {
                return GotooSegmentedPill.Item(symbol: itemMode.symbolName, tooltip: tip)
            }
            return GotooSegmentedPill.Item(title: itemMode.shortTitle, symbol: itemMode.symbolName, tooltip: tip)
        }
        modeSeg.configure(items: items)
        modeSeg.selectedIndex = mode.rawValue
    }

    private func syncHeaderVisibility() {
        modeSeg.isHidden = isCollapsePreview
        accessoryContainer.isHidden = isCollapsePreview
        pendingBadgeContainer.isHidden = isCollapsePreview || pendingInboxCount <= 0
        contextLabel.isHidden = isCollapsePreview || isCompactHeader || contextTextValue.isEmpty
        leftMetaStack.isHidden = isCollapsePreview || (pendingBadgeContainer.isHidden && contextLabel.isHidden)
    }

    private func refreshCollapseTooltip() {
        collapseBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("bottomAIPanel.collapseTooltip", defaultValue: "Collapse bottom panel (Esc)"),
            action: mode.shortcutAction
        )
    }

    private func syncMountedVisibility() {
        for (itemMode, view) in mountedViews {
            view.isHidden = (itemMode != mode)
        }
        for (itemMode, acc) in mountedAccessories {
            acc.isHidden = (itemMode != mode)
        }
    }

    public func heightActionMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let growItem = NSMenuItem(
            title: GotooL10n.text("bottomAIPanel.heightMenu.grow", defaultValue: "Increase Height (+24pt)"),
            action: #selector(handleHeightMenuAction(_:)),
            keyEquivalent: ""
        )
        growItem.target = self
        growItem.representedObject = HeightMenuAction.step(24)
        growItem.toolTip = GotooL10n.text(
            "bottomAIPanel.heightMenu.growTooltip",
            defaultValue: "Increase bottom panel height by 24pt"
        )
        menu.addItem(growItem)

        let shrinkItem = NSMenuItem(
            title: GotooL10n.text("bottomAIPanel.heightMenu.shrink", defaultValue: "Decrease Height (-24pt)"),
            action: #selector(handleHeightMenuAction(_:)),
            keyEquivalent: ""
        )
        shrinkItem.target = self
        shrinkItem.representedObject = HeightMenuAction.step(-24)
        shrinkItem.toolTip = GotooL10n.text(
            "bottomAIPanel.heightMenu.shrinkTooltip",
            defaultValue: "Decrease bottom panel height by 24pt"
        )
        menu.addItem(shrinkItem)

        menu.addItem(.separator())

        let compactItem = NSMenuItem(
            title: GotooL10n.text("bottomAIPanel.heightMenu.compact", defaultValue: "Compact Height (172pt)"),
            action: #selector(handleHeightMenuAction(_:)),
            keyEquivalent: ""
        )
        compactItem.target = self
        compactItem.representedObject = HeightMenuAction.preset(Self.minHeight)
        compactItem.toolTip = GotooL10n.text(
            "bottomAIPanel.heightMenu.compactTooltip",
            defaultValue: "Set bottom panel height to 172pt"
        )
        menu.addItem(compactItem)

        let defaultItem = NSMenuItem(
            title: GotooL10n.text("bottomAIPanel.heightMenu.default", defaultValue: "Default Height (236pt)"),
            action: #selector(handleHeightMenuAction(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = self
        defaultItem.representedObject = HeightMenuAction.resetDefault
        defaultItem.toolTip = GotooL10n.text(
            "bottomAIPanel.heightMenu.defaultTooltip",
            defaultValue: "Restore bottom panel default height (236pt)"
        )
        menu.addItem(defaultItem)

        let tallItem = NSMenuItem(
            title: GotooL10n.text("bottomAIPanel.heightMenu.tall", defaultValue: "Expanded Height (360pt)"),
            action: #selector(handleHeightMenuAction(_:)),
            keyEquivalent: ""
        )
        tallItem.target = self
        tallItem.representedObject = HeightMenuAction.preset(360)
        tallItem.toolTip = GotooL10n.text(
            "bottomAIPanel.heightMenu.tallTooltip",
            defaultValue: "Set bottom panel height to 360pt"
        )
        menu.addItem(tallItem)

        return menu
    }

    private func presentHeightActionMenu() {
        let menu = heightActionMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: heightMenuBtn.bounds.height + 2), in: heightMenuBtn)
    }

    @objc private func handleHeightMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? HeightMenuAction else { return }
        switch action {
        case .step(let delta):
            let base = max(Self.minHeight, bounds.height)
            onHeightChanged?(max(Self.minHeight, base + delta), true)
        case .preset(let height):
            onHeightChanged?(height, true)
        case .resetDefault:
            onResetHeightRequested?()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .bottomAIPanel)
        onCollapseRequested?()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        panelCard.applyTheme(
            theme,
            style: .dockedElevatedPane,
            surfaceColor: theme.canvasBackground,
            borderColorOverride: isCollapsePreview ? theme.warning : nil
        )

        modeSeg.applyTheme()
        let badgeBg = theme.accent.withAlphaComponent(theme.isDark ? 0.28 : 0.16)
        let effectiveBadgeSurface = badgeBg.composited(over: theme.canvasBackground)
        pendingBadgeContainer.backgroundColor = badgeBg
        pendingBadgeContainer.borderColor = theme.accent.withAlphaComponent(theme.isDark ? 0.45 : 0.30)
        pendingBadgeContainer.borderWidth = DesignTokens.strokeHairline
        pendingBadgeLabel.textColor = theme.accent.blendedToEnsureContrast(
            over: effectiveBadgeSurface,
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        contextLabel.textColor = theme.inkTertiary

        collapseHintLabel.textColor = theme.warning
        headerHairline.lineColor = theme.hairline
        heightMenuBtn.needsDisplay = true
        expandToggleBtn.needsDisplay = true
        collapseBtn.needsDisplay = true
        needsDisplay = true
    }
}
