import AppKit

/// 底部暂存架（Stash Shelf）：
/// - 支持 5 秒自动隐藏倒计时（鼠标悬停暂停，任意交互取消并固定展示）；
/// - 30 分钟内内容以缩略图堆叠 +「最新文件名 等」紧凑呈现，支持整叠拖拽与展开明细；
/// - 支持「智能归类」一键分类并移动到建议路径。
@MainActor
public final class StashShelfView: NSView {

    public enum AutoHideCountdownState: Equatable, Sendable {
        case inactive
        case running(remaining: TimeInterval, total: TimeInterval)
        case paused(remaining: TimeInterval, total: TimeInterval)
    }

    public var onCopyHere: (() -> Void)?
    public var onMoveHere: (() -> Void)?
    public var onCompress: (() -> Void)?
    public var onBatchRename: (() -> Void)?
    public var onCalculateHash: (() -> Void)?
    public var onShare: ((NSView) -> Void)?
    public var onPasteClipboard: (() -> Void)?
    public var onClear: (() -> Void)?
    public var onRemoveItem: ((String) -> Void)?
    public var onDropURLs: (([URL]) -> Void)?
    public var onToggleAutoStash: ((Bool) -> Void)?
    public var onSmartClassify: ((NSView) -> Void)?
    public var onOpenStackPopover: ((NSView) -> Void)?
    public var onAutoHideTriggered: (() -> Void)?
    public var onUserInteraction: (() -> Void)?

    public private(set) var isAutoStashEnabled: Bool = false
    public private(set) var countdownState: AutoHideCountdownState = .inactive

    private let cardContainer = BackgroundView(frame: .zero)
    private let titleLabel = GotooCenteredLabel(string: "暂存架", font: DesignTokens.fontSection(11))
    private let autoStashBtn = GotooPillButton(
        title: "自动收入",
        symbol: "tray.and.arrow.down",
        style: .neutral,
        tooltip: "开启后，监控目录（默认下载）的新增文件会自动进入暂存架"
    )
    private let smartClassifyBtn = GotooPillButton(
        title: "智能归类",
        symbol: "wand.and.stars",
        style: .accent,
        tooltip: "智能分类暂存内容并移动到建议路径"
    )
    private let countdownBadge = StashCountdownBadgeView(frame: .zero)
    private let stackSummaryView = StashStackSummaryView(frame: .zero)
    private let emptyHint = GotooCenteredLabel(
        string: "拖拽文件到此处，或右键「添加到暂存架」，跨目录统一处理",
        font: DesignTokens.fontSmall(11)
    )

    private let pasteClipBtn = GotooPillButton(title: "", symbol: "doc.on.clipboard", style: .neutral, compactIconOnly: true, tooltip: "粘贴剪贴板文件或图片到暂存架")
    private let renameBtn = GotooPillButton(title: "", symbol: "textformat.abc", style: .neutral, compactIconOnly: true, tooltip: "批量重命名暂存项目")
    private let hashBtn = GotooPillButton(title: "", symbol: "number.square", style: .neutral, compactIconOnly: true, tooltip: "计算首个暂存文件哈希值")
    private let shareBtn = GotooPillButton(title: "", symbol: "square.and.arrow.up", style: .neutral, compactIconOnly: true, tooltip: "通过系统共享菜单发送暂存项目")
    private let copyHereBtn = GotooPillButton(title: "复制到此处", symbol: "doc.on.doc", style: .neutral)
    private let moveHereBtn = GotooPillButton(title: "移动到此处", symbol: "arrow.right.doc.on.clipboard", style: .neutral)
    private let compressBtn = GotooPillButton(title: "打包", symbol: "archivebox", style: .neutral)
    private let clearBtn = GotooPillButton(title: "清空", style: .ghost)

    private var items: [StashItem] = []
    private var isDropHighlighted = false
    private var isMouseInsideShelf = false
    nonisolated(unsafe) private var countdownTask: Task<Void, Never>?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        let titleFont = DesignTokens.fontSection(tier == .standard ? 11.0 : scale.sectionSize)
        titleLabel.font = titleFont
        emptyHint.font = scale.metaFont
        let btnFont = DesignTokens.fontMedium(scale.metaSize)
        for btn in [autoStashBtn, smartClassifyBtn, copyHereBtn, moveHereBtn, compressBtn, clearBtn, renameBtn, hashBtn, shareBtn, pasteClipBtn] {
            btn.font = btnFont
            btn.needsDisplay = true
        }
        titleLabel.needsDisplay = true
        emptyHint.needsDisplay = true
        needsLayout = true
    }

    public var stackSummaryTitleForTesting: String { stackSummaryView.summaryTitleForTesting }
    public var countdownBadgeViewForTesting: NSView { countdownBadge }
    public var stackSummaryViewForTesting: NSView { stackSummaryView }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        countdownTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false
        registerForDraggedTypes([.fileURL])

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.borderWidth = 0.75
        addSubview(cardContainer)

        titleLabel.font = DesignTokens.fontSection(11)
        emptyHint.font = DesignTokens.fontSmall(11)

        countdownBadge.isHidden = true
        countdownBadge.toolTip = "将鼠标停留在暂存架可暂停自动隐藏，任意操作后固定显示"

        stackSummaryView.isHidden = true
        stackSummaryView.onClick = { [weak self] anchor in
            guard let self else { return }
            self.recordUserAction()
            self.onOpenStackPopover?(anchor)
        }
        stackSummaryView.onDragStarted = { [weak self] in
            self?.recordUserAction()
        }

        for btn in [autoStashBtn, smartClassifyBtn, copyHereBtn, moveHereBtn, compressBtn, clearBtn, renameBtn, hashBtn, shareBtn, pasteClipBtn] {
            btn.font = DesignTokens.fontMedium(11)
            btn.cornerRadius = 6
            let isCompact = (btn === pasteClipBtn || btn === renameBtn || btn === hashBtn || btn === shareBtn)
            btn.horizontalPadding = isCompact ? 5 : ((btn === autoStashBtn || btn === smartClassifyBtn) ? 7 : 8)
            btn.verticalPadding = 3
            btn.symbolPointSize = isCompact ? 11 : 10.5
            btn.target = self
        }
        autoStashBtn.action = #selector(actToggleAutoStash)
        smartClassifyBtn.action = #selector(actSmartClassify)
        copyHereBtn.action = #selector(actCopyHere)
        moveHereBtn.action = #selector(actMoveHere)
        compressBtn.action = #selector(actCompress)
        clearBtn.action = #selector(actClear)
        pasteClipBtn.action = #selector(actPasteClipboard)
        renameBtn.action = #selector(actRename)
        hashBtn.action = #selector(actHash)
        shareBtn.action = #selector(actShare)

        for v: NSView in [
            titleLabel, autoStashBtn, countdownBadge, stackSummaryView, emptyHint,
            pasteClipBtn, renameBtn, hashBtn, shareBtn,
            smartClassifyBtn, copyHereBtn, moveHereBtn, compressBtn, clearBtn
        ] {
            cardContainer.addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
        setAutoStashEnabled(AppState.shared.settings.autoStashNewItems)
        setItems([])
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isMouseInsideShelf = true
        pauseCountdownIfRunning()
    }

    public override func mouseExited(with event: NSEvent) {
        isMouseInsideShelf = false
        resumeCountdownIfPaused()
    }

    // MARK: - 5 秒倒计时控制（悬停暂停 / 任意操作取消）

    public func startAutoHideCountdown(seconds: TimeInterval = 5.0) {
        countdownTask?.cancel()
        countdownTask = nil

        guard seconds > 0 else {
            countdownState = .inactive
            updateCountdownBadgePresentation()
            return
        }

        if isPointerCurrentlyInsideShelf() {
            isMouseInsideShelf = true
            countdownState = .paused(remaining: seconds, total: seconds)
            updateCountdownBadgePresentation()
        } else {
            countdownState = .running(remaining: seconds, total: seconds)
            updateCountdownBadgePresentation()
            startCountdownTicker()
        }
    }

    public func cancelAutoHideCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        guard countdownState != .inactive else { return }
        countdownState = .inactive
        updateCountdownBadgePresentation()
    }

    public func handleHoverChangedForTesting(isHovered: Bool) {
        isMouseInsideShelf = isHovered
        if isHovered {
            pauseCountdownIfRunning()
        } else {
            resumeCountdownIfPaused()
        }
    }

    public func advanceCountdownForTesting(by delta: TimeInterval) {
        guard delta > 0 else { return }
        switch countdownState {
        case .running(let remaining, let total):
            let next = remaining - delta
            if next <= 0.001 {
                triggerAutoHideTimeout()
            } else {
                countdownState = .running(remaining: next, total: total)
                updateCountdownBadgePresentation()
            }
        case .paused, .inactive:
            break
        }
    }

    public func triggerSmartClassifyForTesting() {
        actSmartClassify()
    }

    public func triggerOpenStackPopoverForTesting() {
        recordUserAction()
        onOpenStackPopover?(stackSummaryView)
    }

    private func isPointerCurrentlyInsideShelf() -> Bool {
        if isMouseInsideShelf { return true }
        guard let win = window, win.isVisible else { return false }
        let screenPoint = NSEvent.mouseLocation
        let winPoint = win.convertPoint(fromScreen: screenPoint)
        let localPoint = convert(winPoint, from: nil)
        return bounds.contains(localPoint)
    }

    private func pauseCountdownIfRunning() {
        if case .running(let remaining, let total) = countdownState {
            countdownTask?.cancel()
            countdownTask = nil
            countdownState = .paused(remaining: remaining, total: total)
            updateCountdownBadgePresentation()
        }
    }

    private func resumeCountdownIfPaused() {
        if case .paused(let remaining, let total) = countdownState {
            countdownState = .running(remaining: remaining, total: total)
            updateCountdownBadgePresentation()
            startCountdownTicker()
        }
    }

    private func startCountdownTicker() {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, let self else { break }
                guard case .running(let remaining, let total) = self.countdownState else { break }
                let next = remaining - 0.1
                if next <= 0.05 {
                    self.triggerAutoHideTimeout()
                    break
                } else {
                    self.countdownState = .running(remaining: next, total: total)
                    self.countdownBadge.update(state: self.countdownState)
                }
            }
        }
    }

    private func triggerAutoHideTimeout() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownState = .inactive
        updateCountdownBadgePresentation()
        onAutoHideTriggered?()
    }

    private func updateCountdownBadgePresentation() {
        countdownBadge.update(state: countdownState)
        let shouldShow = countdownState != .inactive
        if countdownBadge.isHidden == shouldShow {
            countdownBadge.isHidden = !shouldShow
            needsLayout = true
            if !isHidden && bounds.width > 0 {
                layout()
            }
        }
    }

    private func recordUserAction() {
        cancelAutoHideCountdown()
        onUserInteraction?()
    }

    // MARK: - 外观与状态同步

    public func setAutoStashEnabled(_ enabled: Bool) {
        isAutoStashEnabled = enabled
        autoStashBtn.isToggledOn = enabled
        autoStashBtn.toolTip = enabled
            ? "已开启自动收入：监控目录（默认下载）的新增文件会自动进入暂存架（点击关闭）"
            : "开启后，监控目录（默认下载）的新增文件会自动进入暂存架"
        autoStashBtn.needsDisplay = true
    }

    public func triggerAutoStashToggleForTesting() {
        actToggleAutoStash()
    }

    public func refreshShortcutTooltips() {
        renameBtn.toolTip = GotooTooltipController.tooltipText("批量重命名暂存项目", action: .batchRename)
        hashBtn.toolTip = GotooTooltipController.tooltipText("计算首个暂存文件哈希值", action: .calcHash)
        moveHereBtn.toolTip = GotooTooltipController.tooltipText("移动到此处", action: .moveHere)
        copyHereBtn.toolTip = "复制到此处"
        compressBtn.toolTip = "打包暂存项目"
        clearBtn.toolTip = "清空暂存架"
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        cardContainer.backgroundColor = isDropHighlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = isDropHighlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = isDropHighlighted ? 1.8 : 0.75
        titleLabel.textColor = theme.inkSecondary
        emptyHint.textColor = theme.inkTertiary
        countdownBadge.needsDisplay = true
        stackSummaryView.needsDisplay = true
        for btn in [autoStashBtn, smartClassifyBtn, copyHereBtn, moveHereBtn, compressBtn, clearBtn, pasteClipBtn, renameBtn, hashBtn, shareBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let cardFrame = NSRect(x: 8, y: 2, width: max(120, bounds.width - 8 - DesignTokens.windowEdgeMargin), height: max(36, bounds.height - 4))
        cardContainer.frame = cardFrame
        let w = cardFrame.width
        let h = cardFrame.height
        let btnY = floor((h - 24) / 2)
        titleLabel.frame = NSRect(x: 12, y: btnY, width: 42, height: 24)

        let showExpandedControls = w >= 520
        autoStashBtn.isHidden = !showExpandedControls
        smartClassifyBtn.isHidden = !showExpandedControls

        var leftCursorX: CGFloat = 58
        if showExpandedControls {
            autoStashBtn.frame = NSRect(x: leftCursorX, y: btnY, width: 74, height: 24)
            leftCursorX = autoStashBtn.frame.maxX + 6
        }

        if countdownState != .inactive && w >= 420 {
            countdownBadge.isHidden = false
            countdownBadge.frame = NSRect(x: leftCursorX, y: floor((h - 22) / 2), width: 46, height: 22)
            leftCursorX = countdownBadge.frame.maxX + 6
        } else {
            countdownBadge.isHidden = true
        }

        let secondaryButtons: [GotooPillButton] = [shareBtn, hashBtn, renameBtn, pasteClipBtn]
        let showSecondary = w >= 820
        for btn in secondaryButtons {
            btn.isHidden = !showSecondary
        }

        var rx = w - 10
        var buttons: [(GotooPillButton, CGFloat)] = []
        if showSecondary {
            buttons = [
                (clearBtn, 44),
                (shareBtn, 26),
                (hashBtn, 26),
                (renameBtn, 32),
                (compressBtn, 54),
                (moveHereBtn, 86),
                (copyHereBtn, 86),
                (smartClassifyBtn, 78),
                (pasteClipBtn, 26),
            ]
        } else if showExpandedControls {
            buttons = [
                (clearBtn, 44),
                (compressBtn, 54),
                (moveHereBtn, 86),
                (copyHereBtn, 86),
                (smartClassifyBtn, 78),
            ]
        } else {
            buttons = [
                (clearBtn, 46),
                (compressBtn, 56),
                (moveHereBtn, 90),
                (copyHereBtn, 90),
            ]
        }

        for (btn, bw) in buttons {
            rx -= bw
            btn.frame = NSRect(x: rx, y: btnY, width: bw, height: 24)
            rx -= 5
        }

        let contentX = leftCursorX + 2
        let contentW = max(72, rx - contentX - 6)
        let hasItems = !items.isEmpty
        stackSummaryView.isHidden = !hasItems
        emptyHint.isHidden = hasItems
        stackSummaryView.frame = NSRect(x: contentX, y: floor((h - 32) / 2), width: contentW, height: 32)
        emptyHint.frame = NSRect(x: contentX + 2, y: btnY, width: contentW - 4, height: 24)
    }

    public func setEntries(_ entries: [FileEntry]) {
        let now = Date()
        setItems(entries.map { StashItem(entry: $0, addedAt: now, lastInteractedAt: now, origin: .manual) })
    }

    public func setItems(_ newItems: [StashItem]) {
        items = newItems
        let hasItems = !newItems.isEmpty
        smartClassifyBtn.isEnabled = hasItems
        copyHereBtn.isEnabled = hasItems
        moveHereBtn.isEnabled = hasItems
        compressBtn.isEnabled = hasItems
        renameBtn.isEnabled = hasItems
        hashBtn.isEnabled = hasItems
        shareBtn.isEnabled = hasItems
        clearBtn.isEnabled = hasItems
        pasteClipBtn.isEnabled = true

        stackSummaryView.setItems(newItems)
        needsLayout = true
        if !isHidden && bounds.width > 0 {
            layout()
        }
    }

    // MARK: - 拖放接收

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        setDropHighlighted(false)
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setDropHighlighted(false) }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else {
            return false
        }
        recordUserAction()
        onDropURLs?(urls)
        return true
    }

    private func validateStashDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        let valid = !urls.isEmpty
        setDropHighlighted(valid)
        return valid ? .copy : []
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        let theme = AppState.shared.resolvedTheme
        cardContainer.backgroundColor = highlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = highlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = highlighted ? 1.8 : 0.75
    }

    // MARK: - 按钮动作

    @objc private func actToggleAutoStash() {
        recordUserAction()
        let next = !isAutoStashEnabled
        setAutoStashEnabled(next)
        onToggleAutoStash?(next)
    }

    @objc private func actSmartClassify() {
        recordUserAction()
        onSmartClassify?(smartClassifyBtn)
    }

    @objc private func actCopyHere() {
        recordUserAction()
        onCopyHere?()
    }

    @objc private func actMoveHere() {
        recordUserAction()
        onMoveHere?()
    }

    @objc private func actCompress() {
        recordUserAction()
        onCompress?()
    }

    @objc private func actClear() {
        recordUserAction()
        onClear?()
    }

    @objc private func actPasteClipboard() {
        recordUserAction()
        onPasteClipboard?()
    }

    @objc private func actRename() {
        recordUserAction()
        onBatchRename?()
    }

    @objc private func actHash() {
        recordUserAction()
        onCalculateHash?()
    }

    @objc private func actShare() {
        recordUserAction()
        onShare?(shareBtn)
    }
}

// MARK: - 5 秒倒计时环徽标（严格遵循光学居中）

@MainActor
private final class StashCountdownBadgeView: NSView {

    private var state: StashShelfView.AutoHideCountdownState = .inactive

    func update(state: StashShelfView.AutoHideCountdownState) {
        self.state = state
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let fraction: CGFloat
        let remainingSeconds: TimeInterval
        let isPaused: Bool

        switch state {
        case .inactive:
            return
        case .running(let remaining, let total):
            fraction = total > 0 ? CGFloat(max(0, min(1, remaining / total))) : 0
            remainingSeconds = remaining
            isPaused = false
        case .paused(let remaining, let total):
            fraction = total > 0 ? CGFloat(max(0, min(1, remaining / total))) : 0
            remainingSeconds = remaining
            isPaused = true
        }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let bgRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: bgRect, xRadius: bgRect.height / 2, yRadius: bgRect.height / 2)
        (isPaused ? theme.accentSoft : theme.controlBg).setFill()
        pill.fill()
        (isPaused ? theme.accent.withAlphaComponent(0.55) : theme.hairline).setStroke()
        pill.lineWidth = 0.6
        pill.stroke()

        let secInt = max(1, Int(ceil(remainingSeconds)))
        let text = "\(secInt)s"
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMonoDigits(10.5),
            .foregroundColor: isPaused ? theme.accent : theme.inkSecondary,
        ]
        let ringDiameter: CGFloat = 11.0
        let spacing: CGFloat = 3.5
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let textInk = GotooTextMetrics.opticalInkBounds(for: text, attributes: textAttrs)
        let textMeasuredW = textInk.width > 0
            ? textInk.width
            : ceil((text as NSString).size(withAttributes: textAttrs).width)
        let totalW = ringDiameter + spacing + textMeasuredW
        let startX = max(4, align(bounds.midX - totalW / 2.0))
        let textX = textInk.width > 0
            ? align(startX + ringDiameter + spacing - textInk.origin.x)
            : align(startX + ringDiameter + spacing)
        let textRect = NSRect(x: textX, y: 0, width: max(12, bounds.maxX - textX - 2), height: bounds.height)
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            text,
            attributes: textAttrs,
            in: textRect,
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        let ringCenter = NSPoint(x: align(startX + ringDiameter / 2.0), y: textMidY)
        let radius = (ringDiameter - 1.6) / 2.0

        let trackPath = NSBezierPath()
        trackPath.appendArc(withCenter: ringCenter, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
        trackPath.lineWidth = 1.6
        theme.hairline.scalingAlpha(by: 1.2).setStroke()
        trackPath.stroke()

        if fraction > 0.01 {
            let startAngle: CGFloat = 90
            let endAngle = 90 - 360 * fraction
            let arcPath = NSBezierPath()
            arcPath.appendArc(withCenter: ringCenter, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            arcPath.lineWidth = 1.6
            arcPath.lineCapStyle = .round
            (isPaused ? theme.inkTertiary : theme.accent).setStroke()
            arcPath.stroke()
        }
    }
}

// MARK: - 缩略图堆叠 +「最新文件名 + 等」视图

@MainActor
private final class StashStackSummaryView: NSView, NSDraggingSource {

    var onClick: ((NSView) -> Void)?
    var onDragStarted: (() -> Void)?

    private var items: [StashItem] = []
    private var thumbnailsByID: [String: NSImage] = [:]
    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    var summaryTitleForTesting: String {
        guard let latest = items.first else { return "" }
        return items.count > 1 ? "\(latest.entry.name) 等" : latest.entry.name
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setItems(_ newItems: [StashItem]) {
        items = newItems
        let visibleSlice = Array(newItems.prefix(3))
        var nextThumbs: [String: NSImage] = [:]
        for item in visibleSlice {
            nextThumbs[item.id] = thumbnailsByID[item.id]
                ?? ThumbnailService.shared.immediateIcon(for: item.entry, size: 22)
        }
        thumbnailsByID = nextThumbs

        let namesList = newItems.prefix(5).map(\.entry.name).joined(separator: "、")
        let suffix = newItems.count > 5 ? " 等 \(newItems.count) 项" : ""
        toolTip = newItems.isEmpty ? nil : "暂存架（30 分钟内有效）：\(namesList)\(suffix)\n点击查看清单，拖拽可整批移出"

        for item in visibleSlice {
            let itemID = item.id
            ThumbnailService.shared.thumbnail(for: item.entry, size: 22, scale: 2.0) { [weak self] img in
                guard let self, self.items.prefix(3).contains(where: { $0.id == itemID }) else { return }
                self.thumbnailsByID[itemID] = img
                self.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let cardRect = bounds.insetBy(dx: 0.5, dy: 2.5)
        let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: 7, yRadius: 7)
        (isHovered ? theme.controlHover : theme.surfaceRaised).setFill()
        bgPath.fill()
        theme.hairline.scalingAlpha(by: isHovered ? 1.0 : 0.75).setStroke()
        bgPath.lineWidth = 0.6
        bgPath.stroke()

        let stackSlice = Array(items.prefix(3))
        let stackCount = stackSlice.count
        let thumbSize: CGFloat = 20
        let staggerStep: CGFloat = 7
        let stackTotalW = thumbSize + CGFloat(max(0, stackCount - 1)) * staggerStep
        let stackStartX: CGFloat = 8

        let countBadgeText = items.count > 1 ? "\(items.count) 项" : nil
        let countBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMonoDigits(10.5),
            .foregroundColor: theme.inkSecondary,
        ]
        var countPillW: CGFloat = 0
        if let countBadgeText {
            let cw = ceil((countBadgeText as NSString).size(withAttributes: countBadgeAttrs).width)
            countPillW = cw + 12
        }

        let textX = stackStartX + stackTotalW + 8
        let trailingReserve: CGFloat = countPillW > 0 ? (countPillW + 14) : 10
        let textW = max(36, bounds.width - textX - trailingReserve)
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineBreakMode = .byTruncatingMiddle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMedium(11.5),
            .foregroundColor: theme.inkPrimary,
            .paragraphStyle: titlePara,
        ]

        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            summaryTitleForTesting,
            attributes: titleAttrs,
            in: NSRect(x: textX, y: 0, width: textW, height: bounds.height),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        if let countBadgeText {
            let pillRect = NSRect(
                x: bounds.width - countPillW - 8,
                y: round((textMidY - 9.0) * scale) / scale,
                width: countPillW,
                height: 18
            )
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
            theme.controlBg.setFill()
            pillPath.fill()
            _ = GotooTextMetrics.drawOpticallyCenteredText(
                countBadgeText,
                attributes: countBadgeAttrs,
                in: pillRect,
                alignment: .center,
                isFlipped: isFlipped,
                backingScale: scale
            )
        }

        // 由旧到新绘制堆叠缩略图，使最新一项（index 0）居最顶层与最前方
        let thumbY = round((textMidY - thumbSize / 2.0) * scale) / scale
        for drawOrder in (0..<stackCount).reversed() {
            let item = stackSlice[drawOrder]
            let xOffset = CGFloat(stackCount - 1 - drawOrder) * staggerStep
            let thumbRect = NSRect(x: stackStartX + xOffset, y: thumbY, width: thumbSize, height: thumbSize)

            NSGraphicsContext.saveGraphicsState()
            let clipPath = NSBezierPath(roundedRect: thumbRect, xRadius: 4.5, yRadius: 4.5)
            theme.surfaceRaised.setFill()
            clipPath.fill()
            clipPath.addClip()
            if let img = thumbnailsByID[item.id] {
                img.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: drawOrder == 0 ? 1.0 : 0.90)
            }
            NSGraphicsContext.restoreGraphicsState()

            let borderPath = NSBezierPath(roundedRect: thumbRect, xRadius: 4.5, yRadius: 4.5)
            theme.surfaceBackground.setStroke()
            borderPath.lineWidth = 1.2
            borderPath.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, !items.isEmpty else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) > 4 else { return }
        let localEntries = items.map(\.entry).filter { !$0.isRemote && $0.url.isFileURL }
        guard !localEntries.isEmpty else { return }

        didStartDrag = true
        onDragStarted?()
        let dragItems = localEntries.map { entry -> NSDraggingItem in
            let di = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
            let img = ThumbnailService.shared.immediateIcon(for: entry, size: 28)
            di.setDraggingFrame(NSRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28), contents: img)
            return di
        }
        beginDraggingSession(with: dragItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !didStartDrag, bounds.contains(pt), !items.isEmpty {
            onClick?(self)
        }
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }
}
