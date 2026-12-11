import AppKit

/// 底部状态栏（26pt 高，融入画布底色）：项目统计、选中大小、隐藏文件开关、任务队列状态、磁盘可用空间。
@MainActor
public final class StatusBarView: NSView {

    public var onToggleHidden: (() -> Void)?
    public var onOpenTasks: (() -> Void)?
    public var onOpenAIInbox: (() -> Void)?
    public var onOpenAIDedupe: (() -> Void)?
    public var onOpenAITimeline: (() -> Void)?

    private let summaryLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontMonoDigits(11))
    private let messageLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontMonoDigits(11), alignment: .center)
    private let hiddenButton = GotooPillButton(title: "", symbol: "eye.slash", style: .ghost, compactIconOnly: true, tooltip: "隐藏文件：已隐藏 (⇧⌘.)")
    private let taskProgress = NSProgressIndicator(frame: .zero)
    private let taskButton = GotooPillButton(title: "", symbol: "checklist", style: .ghost, compactIconOnly: true, tooltip: "任务队列 (⇧⌘L)")
    private let freeSpaceLabel = GotooCenteredLabel(string: "", font: DesignTokens.fontMonoDigits(11), alignment: .right)
    private let aiInboxBtn = GotooPillButton(title: "", symbol: "tray.2.fill", style: .ghost, compactIconOnly: true, tooltip: "AI 智能收件箱 (⌥⌘I)")
    private let aiDedupeBtn = GotooPillButton(title: "", symbol: "square.on.square.dashed", style: .ghost, compactIconOnly: true, tooltip: "视觉与字节去重 (⌥⌘U)")
    private let aiTimelineBtn = GotooPillButton(title: "", symbol: "clock.arrow.2.circlepath", style: .ghost, compactIconOnly: true, tooltip: "操作时间轴 (⌥⌘T)")
    private let aiClusterSep = HairlineView(frame: .zero)
    private var lastPendingInboxCount = 0
    private var lastCapacityPath: String = ""
    private var capacityGeneration: UInt64 = 0
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    private var lastPaneSummaryText: String = ""
    private var activeAIMode: BottomAIPanelMode?
    private var lastActiveTasks = 0
    private var lastTotalTasks = 0
    private var lastShowHidden = false
    private var lastActiveTaskTooltipSummary: String?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        let labelFont = DesignTokens.fontMonoDigits(tier == .standard ? 11.0 : 10.0)
        for l in [summaryLabel, messageLabel, freeSpaceLabel] {
            l.font = labelFont
            l.needsDisplay = true
        }
        let btnFont = (tier == .standard) ? DesignTokens.fontMicro(10.5) : scale.microFont
        let taskFont = DesignTokens.fontMonoDigits(tier == .standard ? 10.5 : scale.microSize, weight: .medium)
        hiddenButton.font = btnFont
        taskButton.font = taskFont
        for btn in [aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.font = btnFont
            btn.needsDisplay = true
        }
        hiddenButton.needsDisplay = true
        taskButton.needsDisplay = true
        needsLayout = true
        needsDisplay = true
    }

    public var visibleSummaryFrame: NSRect { .zero }
    public var visibleMessageFrame: NSRect { messageLabel.isHidden ? .zero : messageLabel.frame }
    public var visibleHiddenButtonFrame: NSRect { hiddenButton.frame }
    public var visibleTaskButtonFrame: NSRect { taskButton.frame }
    public var visibleFreeSpaceFrame: NSRect { freeSpaceLabel.isHidden ? .zero : freeSpaceLabel.frame }
    public var visibleAIInboxButtonFrame: NSRect { aiInboxBtn.isHidden ? .zero : aiInboxBtn.frame }
    public var visibleAIDedupeButtonFrame: NSRect { aiDedupeBtn.isHidden ? .zero : aiDedupeBtn.frame }
    public var visibleAITimelineButtonFrame: NSRect { aiTimelineBtn.isHidden ? .zero : aiTimelineBtn.frame }
    public var visibleAIClusterFrame: NSRect { aiInboxBtn.frame.union(aiDedupeBtn.frame).union(aiTimelineBtn.frame) }

    public func setFreeSpaceTextForTesting(_ text: String) {
        freeSpaceLabel.stringValue = text
        needsLayout = true
    }

    public func setColumnSplitMetrics(_ metrics: ColumnBarSplitMetrics?) {
        guard columnSplitMetrics != metrics else { return }
        columnSplitMetrics = metrics
        needsLayout = true
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        for l in [summaryLabel, messageLabel, freeSpaceLabel] {
            l.font = DesignTokens.fontMonoDigits(11)
            l.lineBreakMode = .byTruncatingMiddle
        }
        summaryLabel.isHidden = true
        messageLabel.alignment = .center
        freeSpaceLabel.alignment = .right

        hiddenButton.font = DesignTokens.fontMicro(10.5)
        hiddenButton.cornerRadius = 5
        hiddenButton.compactIconOnly = true
        hiddenButton.horizontalPadding = 5
        hiddenButton.verticalPadding = 2
        hiddenButton.symbolPointSize = 10.5
        hiddenButton.target = self
        hiddenButton.action = #selector(toggleHidden)

        taskProgress.style = .bar
        taskProgress.controlSize = .small
        taskProgress.minValue = 0
        taskProgress.maxValue = 1
        taskProgress.isHidden = true

        taskButton.font = DesignTokens.fontMonoDigits(10.5, weight: .medium)
        taskButton.cornerRadius = 5
        taskButton.compactIconOnly = true
        taskButton.horizontalPadding = 5
        taskButton.verticalPadding = 2
        taskButton.symbolPointSize = 10.5
        taskButton.target = self
        taskButton.action = #selector(openTasks)

        for (btn, sel) in [
            (aiInboxBtn, #selector(openAIInbox)),
            (aiDedupeBtn, #selector(openAIDedupe)),
            (aiTimelineBtn, #selector(openAITimeline)),
        ] {
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = 5
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.verticalPadding = 2
            btn.symbolPointSize = 10.5
            btn.target = self
            btn.action = sel
        }
        aiClusterSep.isHidden = true
        for v: NSView in [summaryLabel, messageLabel, aiInboxBtn, aiDedupeBtn, aiTimelineBtn, aiClusterSep, hiddenButton, taskProgress, taskButton, freeSpaceLabel] {
            addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        summaryLabel.textColor = theme.inkSecondary
        freeSpaceLabel.textColor = theme.inkSecondary
        aiClusterSep.lineColor = theme.hairline
        hiddenButton.needsDisplay = true
        aiInboxBtn.needsDisplay = true
        aiDedupeBtn.needsDisplay = true
        aiTimelineBtn.needsDisplay = true
        taskButton.needsDisplay = true
        updateMessageColor()
        needsDisplay = true
    }

    private func updateMessageColor() {
        let theme = AppState.shared.resolvedTheme
        switch AppState.shared.statusSeverity {
        case .info: messageLabel.textColor = theme.inkSecondary
        case .success: messageLabel.textColor = theme.success
        case .error: messageLabel.textColor = theme.danger
        }
    }

    private func applyCompactButtonAppearance() {
        for btn in [hiddenButton, taskButton, aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.title = ""
        }
        aiInboxBtn.style = (activeAIMode != .inbox && lastPendingInboxCount > 0) ? .neutral : .ghost
        aiInboxBtn.isToggledOn = (activeAIMode == .inbox)
        aiDedupeBtn.isToggledOn = (activeAIMode == .dedupe)
        aiTimelineBtn.isToggledOn = (activeAIMode == .timeline)
    }

    public func setActiveAIMode(_ mode: BottomAIPanelMode?) {
        guard activeAIMode != mode else { return }
        activeAIMode = mode
        applyCompactButtonAppearance()
        refreshShortcutTooltips()
    }

    public override func layout() {
        let w = bounds.width
        let h = bounds.height

        summaryLabel.isHidden = true
        summaryLabel.frame = .zero
        aiClusterSep.isHidden = true
        aiClusterSep.frame = .zero

        let btnY = floor((h - 20) / 2)
        let iconBtnW: CGFloat = 24
        let aiGap: CGFloat = 4

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMinX = m.rightMinX, let rightMaxX = m.rightMaxX {
            let centerMinX = floor(m.centerMinX)
            let centerMaxX = floor(m.centerMaxX)
            let rMinX = floor(rightMinX)
            let rMaxX = floor(rightMaxX)
            let rightW = max(80, rMaxX - rMinX)
            let desiredSpaceW: CGFloat = freeSpaceLabel.stringValue.isEmpty
                ? 0
                : min(180, ceil(freeSpaceLabel.intrinsicContentSize.width) + 4)

            super.layout()

            // 中栏：AI 三纯图标按钮左顶格对齐，右侧放置隐藏文件纯图标开关，中间留给状态消息
            aiInboxBtn.frame = NSRect(x: centerMinX, y: btnY, width: iconBtnW, height: 20)
            aiDedupeBtn.frame = NSRect(x: aiInboxBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: 20)
            aiTimelineBtn.frame = NSRect(x: aiDedupeBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: 20)

            let hidX = max(aiTimelineBtn.frame.maxX + 6, centerMaxX - iconBtnW)
            hiddenButton.frame = NSRect(x: hidX, y: btnY, width: min(iconBtnW, max(iconBtnW, centerMaxX - hidX)), height: 20)

            let msgX = aiTimelineBtn.frame.maxX + 8
            let msgMaxW = hiddenButton.frame.minX - 8 - msgX
            if !messageLabel.stringValue.isEmpty && msgMaxW >= 56 {
                messageLabel.isHidden = false
                messageLabel.frame = NSRect(x: msgX, y: btnY, width: msgMaxW, height: 20)
            } else {
                messageLabel.isHidden = true
                messageLabel.frame = .zero
            }

            // 右栏：左端对齐任务队列纯图标按钮，右端对齐磁盘可用空间
            taskButton.frame = NSRect(x: rMinX, y: btnY, width: min(rightW, iconBtnW), height: 20)

            let showProg = lastActiveTasks > 0 && (rightW - iconBtnW - min(desiredSpaceW, 110) - 16 >= 42)
            taskProgress.isHidden = !showProg
            if showProg {
                taskProgress.frame = NSRect(x: taskButton.frame.maxX + 5, y: floor((h - 10) / 2), width: 44, height: 10)
            }

            let spaceMinX = (showProg ? taskProgress.frame.maxX : taskButton.frame.maxX) + 6
            let availSpaceW = rMaxX - spaceMinX
            if !freeSpaceLabel.stringValue.isEmpty && availSpaceW >= 54 {
                freeSpaceLabel.isHidden = false
                let spaceW = min(availSpaceW, max(54, desiredSpaceW))
                freeSpaceLabel.frame = NSRect(x: rMaxX - spaceW, y: btnY, width: spaceW, height: 20)
            } else {
                freeSpaceLabel.isHidden = true
                freeSpaceLabel.frame = .zero
            }
            return
        }

        // 双栏或独立模式：AI 三纯图标按钮依然左顶格对齐，其余纯图标控件依次靠右
        let leftEdge = floor(columnSplitMetrics?.centerMinX ?? 4)
        let rightEdge = floor(columnSplitMetrics?.centerMaxX ?? (w - DesignTokens.windowEdgeMargin))
        let compactBar = w > 0 && w < 680
        super.layout()

        aiInboxBtn.frame = NSRect(x: leftEdge, y: btnY, width: iconBtnW, height: 20)
        aiDedupeBtn.frame = NSRect(x: aiInboxBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: 20)
        aiTimelineBtn.frame = NSRect(x: aiDedupeBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: 20)

        let showFreeSpace = w >= 420 && !freeSpaceLabel.stringValue.isEmpty
        freeSpaceLabel.isHidden = !showFreeSpace
        let spaceW: CGFloat = showFreeSpace
            ? min(compactBar ? 136 : 220, max(92, ceil(freeSpaceLabel.intrinsicContentSize.width) + 6))
            : 0
        let spaceGap: CGFloat = spaceW > 0 ? 8 : 0
        freeSpaceLabel.frame = NSRect(x: rightEdge - spaceW, y: btnY, width: spaceW, height: 20)

        let taskX = rightEdge - spaceW - spaceGap - iconBtnW
        taskButton.frame = NSRect(x: taskX, y: btnY, width: iconBtnW, height: 20)

        let showProg = lastActiveTasks > 0 && w >= 520
        taskProgress.isHidden = !showProg
        let progW: CGFloat = showProg ? 46 : 0
        if showProg {
            taskProgress.frame = NSRect(x: taskX - 52, y: floor((h - 10) / 2), width: 46, height: 10)
        }

        let hidX = taskX - iconBtnW - 6 - (progW > 0 ? progW + 4 : 0)
        hiddenButton.frame = NSRect(x: hidX, y: btnY, width: iconBtnW, height: 20)

        let msgX = aiTimelineBtn.frame.maxX + 8
        let msgMaxW = hiddenButton.frame.minX - 8 - msgX
        if !messageLabel.stringValue.isEmpty && msgMaxW >= 56 {
            messageLabel.isHidden = false
            messageLabel.frame = NSRect(x: msgX, y: btnY, width: msgMaxW, height: 20)
        } else {
            messageLabel.isHidden = true
            messageLabel.frame = .zero
        }
    }

    public func update(pane: PaneState?, statusText: String, activeTasks: Int, totalTasks: Int, showHidden: Bool) {
        if let pane {
            lastPaneSummaryText = PaneItemCountFormatter.format(totalCount: pane.entries.count, selectedEntries: pane.selectedEntries)

            if let accountID = pane.activeCloudAccountID {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                let state = AppState.shared
                let quota = state.cloudQuotas[accountID] ?? state.cloudAccount(id: accountID)?.lastQuota
                if let quota {
                    let usedStr = Self.sizeFormatter.string(fromByteCount: quota.usedBytes)
                    if let total = quota.totalBytes, total > 0 {
                        let totalStr = Self.sizeFormatter.string(fromByteCount: total)
                        freeSpaceLabel.stringValue = "云端已用 \(usedStr) / \(totalStr)"
                    } else {
                        freeSpaceLabel.stringValue = "云端已用 \(usedStr)"
                    }
                } else {
                    freeSpaceLabel.stringValue = "云端存储"
                }
            } else if pane.activeServerID != nil || !pane.currentURL.isFileURL {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                freeSpaceLabel.stringValue = ""
            } else {
                let targetURL = pane.currentURL
                let path = targetURL.path
                if path != lastCapacityPath || freeSpaceLabel.stringValue.isEmpty {
                    lastCapacityPath = path
                    capacityGeneration &+= 1
                    let gen = capacityGeneration
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        let cap = FileService.volumeCapacityInfo(for: targetURL)
                        DispatchQueue.main.async {
                            guard let self, self.capacityGeneration == gen else { return }
                            if let cap {
                                self.freeSpaceLabel.stringValue = "可用 \(Self.sizeFormatter.string(fromByteCount: cap.available))"
                            } else {
                                self.freeSpaceLabel.stringValue = ""
                            }
                            self.needsLayout = true
                        }
                    }
                }
            }
        }
        let isRedundantSummary = AppState.shared.statusSeverity == .info && (
            statusText == lastPaneSummaryText
            || statusText.contains("个项目 ·")
            || statusText.contains("项 ·")
            || statusText == "1 个项目"
            || statusText.hasSuffix(" 个项目")
            || statusText.hasSuffix(" 项")
        )
        messageLabel.stringValue = isRedundantSummary ? "" : statusText
        updateMessageColor()

        lastShowHidden = showHidden
        lastActiveTasks = activeTasks
        lastPendingInboxCount = AppState.shared.cachedPendingInboxCount
        lastTotalTasks = totalTasks

        hiddenButton.isToggledOn = showHidden
        hiddenButton.symbolName = showHidden ? "eye" : "eye.slash"

        let activeItems = TaskQueue.shared.tasks.filter { $0.state.isActive }
        if activeTasks > 0 {
            taskButton.style = .neutral
            taskButton.isToggledOn = true
            taskButton.alphaValue = 1.0
            let avgProg = activeItems.map(\.progress).reduce(0, +) / Double(max(1, activeItems.count))
            taskProgress.isIndeterminate = avgProg <= 0.01
            if taskProgress.isIndeterminate {
                taskProgress.startAnimation(nil)
            } else {
                taskProgress.stopAnimation(nil)
                taskProgress.doubleValue = avgProg
            }
            taskProgress.isHidden = false
            lastActiveTaskTooltipSummary = activeItems.first?.transferSummary ?? "进行中任务 (\(activeTasks))"
        } else {
            taskButton.style = .ghost
            taskButton.isToggledOn = false
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            lastActiveTaskTooltipSummary = nil
        }
        refreshShortcutTooltips()
        applyCompactButtonAppearance()
        needsLayout = true
    }

    public func refreshShortcutTooltips() {
        hiddenButton.toolTip = GotooTooltipController.tooltipText(
            lastShowHidden ? "隐藏文件：已显示" : "隐藏文件：已隐藏",
            action: .toggleHidden
        )
        if lastActiveTasks > 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText(
                lastActiveTaskTooltipSummary ?? "进行中任务 (\(lastActiveTasks))",
                action: .showTasks
            )
        } else if lastTotalTasks > 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列 (\(lastTotalTasks) 条记录)", action: .showTasks)
        } else {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列", action: .showTasks)
        }
        let inboxBase = lastPendingInboxCount > 0 ? "AI 智能收件箱 (\(lastPendingInboxCount) 待审)" : "AI 智能收件箱"
        aiInboxBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .inbox ? "\(inboxBase) · 点击收起" : inboxBase,
            action: .aiAutoInbox
        )
        aiDedupeBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .dedupe ? "视觉与字节去重 · 点击收起" : "视觉与字节去重",
            action: .aiDedupe
        )
        aiTimelineBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .timeline ? "操作时间轴 · 点击收起" : "操作时间轴",
            action: .aiTimeline
        )
    }

    @objc private func toggleHidden() { onToggleHidden?() }
    @objc private func openAIInbox() { onOpenAIInbox?() }
    @objc private func openAIDedupe() { onOpenAIDedupe?() }
    @objc private func openAITimeline() { onOpenAITimeline?() }
    @objc private func openTasks() { onOpenTasks?() }
}
