import AppKit
import GotooAI

public enum StatusBarHoverTrigger: Equatable, Hashable, Sendable {
    case tasks
}

/// 底部状态栏（26pt 高，融入画布底色）：项目统计、选中大小、隐藏文件开关、任务队列状态、磁盘可用空间。
@MainActor
public final class StatusBarView: NSView {

    public static let taskHoverOpenDelay: TimeInterval = 0.18
    public static let taskMilestoneInterval: TimeInterval = 10.0

    public weak var stateOverride: AppState?
    private var windowState: AppState { stateOverride ?? AppState.activeWindowState }

    public var announcementService: AccessibilityAnnouncementService = .shared
    public let hoverCoordinator = HoverMenuCoordinator<StatusBarHoverTrigger>(preferAbove: true)

    public var hoverMenusEnabled: Bool = AppState.shared.settings.hoverBarMenusEnabled {
        didSet {
            if !hoverMenusEnabled {
                hoverCoordinator.dismiss()
            }
        }
    }

    public var onOrganizeFolder: (() -> Void)?
    public var onOpenTasks: (() -> Void)?
    public var onOpenTaskError: ((UUID) -> Void)?
    public var onOpenAIInbox: (() -> Void)?
    public var onOpenAIDedupe: (() -> Void)?
    public var onOpenAITimeline: (() -> Void)?
    public var onTasksInspected: (() -> Void)?

    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))
    private let messageIconView = NSImageView(frame: .zero)
    private let messageLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .center)
    private let messageActionButton = GotooPillButton(title: "", style: .neutral)
    private var inlineActionTitle: String?
    private var inlineActionTooltip: String?
    private var inlineActionHandler: (() -> Void)?
    private let aiBriefLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .right)
    private let aiOrganizeBtn = GotooPillButton(title: "AI 整理", symbol: "sparkles", style: .ghost, compactIconOnly: false, tooltip: "AI 整理当前目录 (⌥⌘O)")
    private let taskProgress = NSProgressIndicator(frame: .zero)
    private let taskButton = GotooPillButton(
        title: "",
        symbol: "checklist",
        style: .ghost,
        compactIconOnly: true,
        tooltip: "任务队列 (⇧⌘L)",
        isToggleable: true
    )
    private let freeSpaceLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .right)
    private let aiInboxBtn = GotooPillButton(
        title: "",
        symbol: "tray.2.fill",
        style: .ghost,
        compactIconOnly: true,
        tooltip: "AI 智能收件箱 (⌥⌘I)",
        isToggleable: true
    )
    private let aiDedupeBtn = GotooPillButton(
        title: "",
        symbol: "square.on.square.dashed",
        style: .ghost,
        compactIconOnly: true,
        tooltip: "视觉与字节去重 (⌥⌘U)",
        isToggleable: true
    )
    private let aiTimelineBtn = GotooPillButton(
        title: "",
        symbol: "clock.arrow.2.circlepath",
        style: .ghost,
        compactIconOnly: true,
        tooltip: "操作时间轴 (⌥⌘T)",
        isToggleable: true
    )
    private let aiClusterSep = HairlineView(frame: .zero)
    private var currentBrief: FolderBrief?
    private var canShowAIOrganize: Bool = false
    private var lastPendingInboxCount = 0
    private var lastUnreadAIAutoActionCount = 0
    private var lastUnreadAIInboxErrorCount = 0
    private var lastUnreadRemoteTransferCompletedCount = 0
    private var lastCapacityPath: String = ""
    private var capacityGeneration: UInt64 = 0
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    private var lastPaneSummaryText: String = ""
    private var activeAIMode: BottomAIPanelMode?
    private var lastActiveTasks = 0
    private var lastTotalTasks = 0
    private var lastFailedTasks = 0
    private var lastPausedTasks = 0
    private var lastActiveTaskTooltipSummary: String?
    private var rawStatusText: String = ""
    private var currentStatusAction: StatusAction?
    private var currentMessageSymbolName: String = ""
    private var lastTaskMilestoneAnnouncementAt: Date?
    private var lastAnnouncedTaskPercent: Int?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        refreshFontsForCurrentTier()
    }

    private func refreshFontsForCurrentTier() {
        let tier = typographyTier
        let scale = DesignTokens.typography(for: tier)
        let labelFont = DesignTokens.fontMonoDigits(tier == .standard ? 11.0 : 10.0)
        for l in [summaryLabel, messageLabel, aiBriefLabel, freeSpaceLabel] {
            l.font = labelFont
            l.needsDisplay = true
        }
        let btnFont = (tier == .standard) ? DesignTokens.fontMicro(10.5) : scale.microFont
        let taskFont = DesignTokens.fontMonoDigits(tier == .standard ? 10.5 : scale.microSize, weight: .medium)
        aiOrganizeBtn.font = btnFont
        messageActionButton.font = btnFont
        taskButton.font = taskFont
        for btn in [aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.font = btnFont
            btn.needsDisplay = true
        }
        aiOrganizeBtn.needsDisplay = true
        messageActionButton.needsDisplay = true
        taskButton.needsDisplay = true
        updateMessageAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public var visibleSummaryFrame: NSRect { .zero }
    public var visibleMessageIconFrame: NSRect { messageIconView.isHidden ? .zero : messageIconView.frame }
    public var visibleMessageFrame: NSRect { messageLabel.isHidden ? .zero : messageLabel.frame }
    public var statusActionButtonForTesting: GotooPillButton { messageActionButton }
    public var visibleMessageActionButtonFrame: NSRect { messageActionButton.isHidden ? .zero : messageActionButton.frame }
    public var visibleMessageActionTitleForTesting: String { messageActionButton.isHidden ? "" : messageActionButton.title }
    public var visibleInlineActionButtonFrame: NSRect { visibleMessageActionButtonFrame }
    public var isInlineActionButtonHiddenForTesting: Bool { messageActionButton.isHidden }
    public var inlineActionButtonTitleForTesting: String { visibleMessageActionTitleForTesting }
    public var visibleMessageIconSymbolNameForTesting: String { messageIconView.isHidden ? "" : currentMessageSymbolName }
    public var visibleMessageIconAccessibilityLabelForTesting: String? { messageIconView.accessibilityLabel() }
    public var visibleMessageTextForTesting: String { messageLabel.stringValue }
    public var visibleAIBriefLabelFrame: NSRect { aiBriefLabel.isHidden ? .zero : aiBriefLabel.frame }
    public var visibleAIOrganizeButtonFrame: NSRect { aiOrganizeBtn.isHidden ? .zero : aiOrganizeBtn.frame }
    public var visibleAIBriefTextForTesting: String { aiBriefLabel.stringValue }
    public var visibleTaskButtonFrame: NSRect { taskButton.frame }
    public var visibleFreeSpaceFrame: NSRect { freeSpaceLabel.isHidden ? .zero : freeSpaceLabel.frame }
    public var visibleAIInboxButtonFrame: NSRect { aiInboxBtn.isHidden ? .zero : aiInboxBtn.frame }
    public var visibleAIDedupeButtonFrame: NSRect { aiDedupeBtn.isHidden ? .zero : aiDedupeBtn.frame }
    public var visibleAITimelineButtonFrame: NSRect { aiTimelineBtn.isHidden ? .zero : aiTimelineBtn.frame }
    public var visibleAIClusterFrame: NSRect { aiInboxBtn.frame.union(aiDedupeBtn.frame).union(aiTimelineBtn.frame) }
    public var failedTaskCountForTesting: Int { lastFailedTasks }
    public var taskButtonStyleForTesting: GotooPillButton.Style { taskButton.style }
    public var aiInboxBadgeCountForTesting: Int { aiInboxBtn.badgeCount }
    public var aiInboxBadgeToneForTesting: GotooIndicatorTone { aiInboxBtn.badgeTone }
    public var aiTimelineBadgeCountForTesting: Int { aiTimelineBtn.badgeCount }
    public var taskBadgeCountForTesting: Int { taskButton.badgeCount }
    public var taskBadgeToneForTesting: GotooIndicatorTone { taskButton.badgeTone }
    public var taskShowsIndicatorDotForTesting: Bool { taskButton.showsIndicatorDot }

    public func setFreeSpaceTextForTesting(_ text: String) {
        freeSpaceLabel.stringValue = text
        needsLayout = true
    }

    public func setColumnSplitMetrics(_ metrics: ColumnBarSplitMetrics?) {
        guard columnSplitMetrics != metrics else { return }
        columnSplitMetrics = metrics
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        for l in [summaryLabel, messageLabel, aiBriefLabel, freeSpaceLabel] {
            l.font = DesignTokens.fontMonoDigits(11)
            l.lineBreakMode = .byTruncatingMiddle
        }
        summaryLabel.isHidden = true
        summaryLabel.setAccessibilityLabel("目录项目统计")
        messageIconView.imageScaling = .scaleProportionallyDown
        messageIconView.isHidden = true
        messageIconView.setAccessibilityElement(true)
        messageLabel.alignment = .center
        messageLabel.setAccessibilityLabel("状态消息")
        messageActionButton.font = DesignTokens.fontMicro(10.5)
        messageActionButton.style = .neutral
        messageActionButton.isToggledOn = true
        messageActionButton.cornerRadius = 10
        messageActionButton.compactIconOnly = false
        messageActionButton.horizontalPadding = 8
        messageActionButton.verticalPadding = 2
        messageActionButton.isHidden = true
        messageActionButton.target = self
        messageActionButton.action = #selector(triggerStatusAction)
        aiBriefLabel.alignment = .right
        aiBriefLabel.lineBreakMode = .byTruncatingTail
        aiBriefLabel.isHidden = true
        freeSpaceLabel.alignment = .right
        freeSpaceLabel.setAccessibilityLabel("磁盘可用空间")

        aiOrganizeBtn.font = DesignTokens.fontMicro(10.5)
        aiOrganizeBtn.cornerRadius = DesignTokens.radiusControl
        aiOrganizeBtn.compactIconOnly = false
        aiOrganizeBtn.horizontalPadding = 6
        aiOrganizeBtn.verticalPadding = 2
        aiOrganizeBtn.symbolPointSize = 10
        aiOrganizeBtn.isHidden = true
        aiOrganizeBtn.target = self
        aiOrganizeBtn.action = #selector(organizeFolder)

        taskProgress.style = .bar
        taskProgress.controlSize = .small
        taskProgress.minValue = 0
        taskProgress.maxValue = 1
        taskProgress.isHidden = true
        taskProgress.setAccessibilityLabel("后台任务进度")

        taskButton.font = DesignTokens.fontMonoDigits(10.5, weight: .medium)
        taskButton.cornerRadius = DesignTokens.radiusControl
        taskButton.compactIconOnly = true
        taskButton.horizontalPadding = 5
        taskButton.verticalPadding = 2
        taskButton.symbolPointSize = 10.5
        taskButton.target = self
        taskButton.action = #selector(openTasks)
        taskButton.tracksHoverWhenInactive = true
        taskButton.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            if hovered {
                self.onTasksInspected?()
            }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .tasks,
                anchor: self.taskButton,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.taskHoverOpenDelay
            ) { [weak self] in
                self?.makeTasksHoverMenuController()
            }
        }
        taskButton.onRightClick = { [weak self] _ in
            guard let self else { return }
            self.hoverCoordinator.presentPinned(
                self.makeTasksHoverMenuController(),
                for: .tasks,
                anchor: self.taskButton,
                alignment: .trailing
            )
        }
        hoverCoordinator.openDelay = Self.taskHoverOpenDelay
        hoverCoordinator.closeDelay = 0.22
        hoverCoordinator.registerTriggerView(taskButton)
        hoverCoordinator.onActiveTriggerChanged = { [weak self] active in
            guard let self else { return }
            self.taskButton.isToggledOn = (self.lastActiveTasks > 0) || (active == .tasks)
        }

        for (btn, sel) in [
            (aiInboxBtn, #selector(openAIInbox)),
            (aiDedupeBtn, #selector(openAIDedupe)),
            (aiTimelineBtn, #selector(openAITimeline)),
        ] {
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = DesignTokens.radiusControl
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.verticalPadding = 2
            btn.symbolPointSize = 10.5
            btn.target = self
            btn.action = sel
        }
        aiClusterSep.isHidden = true
        for v: NSView in [
            summaryLabel, messageIconView, messageLabel, messageActionButton, aiBriefLabel, aiOrganizeBtn, aiInboxBtn, aiDedupeBtn, aiTimelineBtn,
            aiClusterSep, taskProgress, taskButton, freeSpaceLabel,
        ] {
            addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        refreshFontsForCurrentTier()
        summaryLabel.textColor = theme.inkSecondary
        aiBriefLabel.textColor = theme.inkSecondary
        freeSpaceLabel.textColor = theme.inkSecondary
        aiClusterSep.lineColor = theme.hairline
        aiOrganizeBtn.needsDisplay = true
        messageActionButton.needsDisplay = true
        aiInboxBtn.needsDisplay = true
        aiDedupeBtn.needsDisplay = true
        aiTimelineBtn.needsDisplay = true
        taskButton.needsDisplay = true
        hoverCoordinator.applyTheme()
        updateMessageAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public func dismissHoverMenus() {
        hoverCoordinator.dismiss()
    }

    private func updateMessageAppearance() {
        let theme = windowState.resolvedTheme
        let severity = windowState.statusSeverity
        let category = windowState.statusCategory
        let cue = DesignTokens.statusCue(for: severity, category: category)
        let tint: NSColor
        switch severity {
        case .info:
            switch category {
            case .remoteServer, .aiAutomation, .plugin:
                tint = theme.accent
            case .general, .fileOp:
                tint = theme.inkSecondary
            }
        case .success: tint = theme.success
        case .error: tint = theme.danger
        }
        messageLabel.textColor = tint
        if rawStatusText.isEmpty {
            messageLabel.stringValue = ""
            messageLabel.toolTip = nil
            messageIconView.image = nil
            messageIconView.toolTip = nil
            messageIconView.setAccessibilityLabel(nil)
            currentMessageSymbolName = ""
            return
        }
        let displayText: String
        if theme.differentiateWithoutColor && !rawStatusText.hasPrefix(cue.textPrefix) {
            displayText = cue.textPrefix + rawStatusText
        } else {
            displayText = rawStatusText
        }
        messageLabel.stringValue = displayText
        messageLabel.toolTip = displayText
        let pointSize: CGFloat = (typographyTier == .standard) ? 11.0 : 10.0
        messageIconView.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
            cue.symbolName,
            pointSize: pointSize,
            weight: .medium,
            canvasSize: NSSize(width: 14, height: 20),
            accessibilityDescription: cue.accessibilityLabel
        )
        messageIconView.contentTintColor = tint
        messageIconView.toolTip = cue.accessibilityLabel
        messageIconView.setAccessibilityLabel(cue.accessibilityLabel)
        currentMessageSymbolName = cue.symbolName
    }

    private func applyCompactButtonAppearance() {
        for btn in [taskButton, aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.title = ""
        }
        aiInboxBtn.style = (activeAIMode != .inbox && (lastPendingInboxCount > 0 || lastUnreadAIInboxErrorCount > 0)) ? .neutral : .ghost
        aiInboxBtn.isToggledOn = (activeAIMode == .inbox)
        if lastUnreadAIInboxErrorCount > 0 {
            aiInboxBtn.badgeCount = lastUnreadAIInboxErrorCount
            aiInboxBtn.badgeTone = .danger
            aiInboxBtn.showsIndicatorDot = false
        } else if lastPendingInboxCount > 0 {
            aiInboxBtn.badgeCount = lastPendingInboxCount
            aiInboxBtn.badgeTone = .accent
            aiInboxBtn.showsIndicatorDot = false
        } else {
            aiInboxBtn.badgeCount = 0
            aiInboxBtn.showsIndicatorDot = false
        }

        aiDedupeBtn.isToggledOn = (activeAIMode == .dedupe)
        aiDedupeBtn.badgeCount = 0
        aiDedupeBtn.showsIndicatorDot = false

        aiTimelineBtn.isToggledOn = (activeAIMode == .timeline)
        aiTimelineBtn.badgeCount = lastUnreadAIAutoActionCount
        aiTimelineBtn.badgeTone = .accent
        aiTimelineBtn.showsIndicatorDot = false

        if lastFailedTasks > 0 {
            taskButton.badgeCount = lastFailedTasks
            taskButton.badgeTone = .danger
            taskButton.showsIndicatorDot = false
        } else if lastActiveTasks > 0 {
            taskButton.badgeCount = lastActiveTasks
            taskButton.badgeTone = .accent
            taskButton.showsIndicatorDot = false
        } else if lastUnreadRemoteTransferCompletedCount > 0 {
            taskButton.badgeCount = 0
            taskButton.showsIndicatorDot = true
            taskButton.indicatorDotTone = .success
        } else {
            taskButton.badgeCount = 0
            taskButton.showsIndicatorDot = false
        }
    }

    public static func compactBriefText(for brief: FolderBrief) -> String {
        if brief.visualDuplicateHintCount > 0 {
            return "\(brief.totalCount) 项 · \(brief.visualDuplicateHintCount) 组相似"
        }
        if brief.recentCount > 0 {
            return "\(brief.totalCount) 项 · 近 7 天 \(brief.recentCount) 项"
        }
        if let top = brief.topCategories.first {
            return "\(brief.totalCount) 项 · \(top.count) \(top.label)"
        }
        return "\(brief.totalCount) 项"
    }

    public func updateFolderBrief(_ brief: FolderBrief?) {
        if let brief, brief.totalCount > 0 {
            currentBrief = brief
            aiBriefLabel.stringValue = Self.compactBriefText(for: brief)
            aiBriefLabel.toolTip = brief.summaryText
        } else {
            currentBrief = nil
            aiBriefLabel.stringValue = ""
            aiBriefLabel.toolTip = nil
        }
        refreshShortcutTooltips()
        needsLayout = true
        needsDisplay = true
    }

    private func syncUnifiedActionButton() {
        if inlineActionHandler != nil, let title = inlineActionTitle, !title.isEmpty {
            messageActionButton.title = title
            messageActionButton.toolTip = inlineActionTooltip
            messageActionButton.setAccessibilityLabel(title)
            messageActionButton.isHidden = false
        } else if !rawStatusText.isEmpty, let action = currentStatusAction, !action.title.isEmpty {
            messageActionButton.title = action.title
            messageActionButton.toolTip = action.title
            messageActionButton.setAccessibilityLabel(action.title)
            messageActionButton.isHidden = false
        } else {
            messageActionButton.title = ""
            messageActionButton.toolTip = nil
            messageActionButton.isHidden = true
            messageActionButton.frame = .zero
        }
    }

    public func setInlineAction(title: String, tooltip: String? = nil, action: @escaping () -> Void) {
        inlineActionTitle = title
        inlineActionTooltip = tooltip
        inlineActionHandler = action
        syncUnifiedActionButton()
        needsLayout = true
        needsDisplay = true
    }

    public func clearInlineAction() {
        inlineActionHandler = nil
        inlineActionTitle = nil
        inlineActionTooltip = nil
        syncUnifiedActionButton()
        needsLayout = true
        needsDisplay = true
    }

    public func triggerInlineActionForTesting() {
        triggerStatusAction()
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

        let labelFont = freeSpaceLabel.font ?? DesignTokens.fontMonoDigits(11)
        let fontLineH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
        let scaledBaseH = max(20, ceil(20 * DesignTokens.activeTextScale))
        let itemH = min(max(20, h - 2), max(scaledBaseH, fontLineH + 4))
        let btnY = floor((h - itemH) / 2)
        let iconBtnW: CGFloat = max(24, ceil(24 * DesignTokens.activeTextScale))
        let aiGap: CGFloat = 4

        func layoutAIBriefCluster(minX: CGFloat, rightEdge: CGFloat, btnY: CGFloat) -> CGFloat {
            let avail = rightEdge - minX
            let shouldShowOrganize = canShowAIOrganize || currentBrief != nil
            guard shouldShowOrganize, avail >= iconBtnW else {
                aiOrganizeBtn.isHidden = true
                aiOrganizeBtn.frame = .zero
                aiBriefLabel.isHidden = true
                aiBriefLabel.frame = .zero
                return rightEdge
            }

            aiOrganizeBtn.compactIconOnly = false
            aiOrganizeBtn.horizontalPadding = 6
            aiOrganizeBtn.title = "AI 整理"
            let fullBtnW = max(62, ceil(aiOrganizeBtn.intrinsicContentSize.width))
            if avail >= fullBtnW {
                aiOrganizeBtn.isHidden = false
                aiOrganizeBtn.frame = NSRect(x: rightEdge - fullBtnW, y: btnY, width: fullBtnW, height: itemH)
            } else {
                aiOrganizeBtn.compactIconOnly = true
                aiOrganizeBtn.horizontalPadding = 5
                aiOrganizeBtn.title = ""
                aiOrganizeBtn.isHidden = false
                aiOrganizeBtn.frame = NSRect(x: rightEdge - iconBtnW, y: btnY, width: iconBtnW, height: itemH)
            }

            let maxBriefW = aiOrganizeBtn.frame.minX - 6 - minX
            if !aiBriefLabel.stringValue.isEmpty && maxBriefW >= 54 {
                let desiredBriefW = min(max(180, ceil(180 * DesignTokens.activeTextScale)), ceil(aiBriefLabel.intrinsicContentSize.width) + 2)
                let briefW = min(maxBriefW, desiredBriefW)
                aiBriefLabel.isHidden = false
                aiBriefLabel.frame = NSRect(x: aiOrganizeBtn.frame.minX - 6 - briefW, y: btnY, width: briefW, height: itemH)
                return aiBriefLabel.frame.minX
            } else {
                aiBriefLabel.isHidden = true
                aiBriefLabel.frame = .zero
                return aiOrganizeBtn.frame.minX
            }
        }

        func layoutStatusMessage(msgX: CGFloat, msgMaxW: CGFloat, btnY: CGFloat) {
            let hasInlineAction = (inlineActionHandler != nil) && !(inlineActionTitle?.isEmpty ?? true)
            let hasStatusAction = !rawStatusText.isEmpty && (currentStatusAction != nil) && !(currentStatusAction?.title.isEmpty ?? true)
            let hasAction = (hasInlineAction || hasStatusAction) && !messageActionButton.title.isEmpty
            let actionW: CGFloat = hasAction ? max(40, ceil(messageActionButton.intrinsicContentSize.width)) : 0
            let actionGap: CGFloat = hasAction ? 6 : 0

            if !messageLabel.stringValue.isEmpty && msgMaxW >= 56 {
                let iconW: CGFloat = 14
                let iconGap: CGFloat = 3
                let showAction = hasAction && (msgMaxW >= iconW + iconGap + 36 + actionGap + actionW)
                let reservedActionW: CGFloat = showAction ? (actionW + actionGap) : 0
                let maxTextW = max(0, msgMaxW - iconW - iconGap - reservedActionW)
                let desiredTextW = ceil(messageLabel.intrinsicContentSize.width) + 8
                let textW = min(maxTextW, desiredTextW)
                let groupW = iconW + iconGap + textW + reservedActionW
                let groupX = msgX + floor(max(0, (msgMaxW - groupW) / 2))
                messageIconView.isHidden = false
                messageIconView.frame = NSRect(x: groupX, y: btnY, width: iconW, height: itemH)
                messageLabel.isHidden = false
                messageLabel.frame = NSRect(x: groupX + iconW + iconGap, y: btnY, width: textW, height: itemH)
                if showAction {
                    messageActionButton.isHidden = false
                    messageActionButton.cornerRadius = floor(itemH / 2)
                    messageActionButton.frame = NSRect(
                        x: messageLabel.frame.maxX + actionGap,
                        y: btnY,
                        width: actionW,
                        height: itemH
                    )
                } else {
                    messageActionButton.isHidden = true
                    messageActionButton.frame = .zero
                }
            } else if hasInlineAction && msgMaxW >= actionW {
                messageIconView.isHidden = true
                messageIconView.frame = .zero
                messageLabel.isHidden = true
                messageLabel.frame = .zero
                messageActionButton.isHidden = false
                messageActionButton.cornerRadius = floor(itemH / 2)
                let actionX = msgX + floor(max(0, (msgMaxW - actionW) / 2))
                messageActionButton.frame = NSRect(x: actionX, y: btnY, width: actionW, height: itemH)
            } else {
                messageIconView.isHidden = true
                messageIconView.frame = .zero
                messageLabel.isHidden = true
                messageLabel.frame = .zero
                messageActionButton.isHidden = true
                messageActionButton.frame = .zero
            }
        }

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMinX = m.rightMinX, let rightMaxX = m.rightMaxX {
            let centerMinX = floor(m.centerMinX)
            let centerMaxX = floor(m.centerMaxX)
            let rMinX = floor(rightMinX)
            let rMaxX = floor(rightMaxX)
            let rightW = max(80, rMaxX - rMinX)
            let desiredSpaceW: CGFloat =
                freeSpaceLabel.stringValue.isEmpty
                ? 0
                : min(max(180, ceil(180 * DesignTokens.activeTextScale)), ceil(freeSpaceLabel.intrinsicContentSize.width) + 4)

            super.layout()

            // 中栏：AI 三纯图标按钮左顶格对齐，右侧放置简化目录简报与「AI 整理」，中间留给状态消息
            aiInboxBtn.frame = NSRect(x: centerMinX, y: btnY, width: iconBtnW, height: itemH)
            aiDedupeBtn.frame = NSRect(x: aiInboxBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: itemH)
            aiTimelineBtn.frame = NSRect(x: aiDedupeBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: itemH)

            let msgX = aiTimelineBtn.frame.maxX + 8
            let msgReserved: CGFloat = messageLabel.stringValue.isEmpty ? 0 : 72
            let clusterLeftX = layoutAIBriefCluster(minX: msgX + msgReserved, rightEdge: centerMaxX, btnY: btnY)
            let msgMaxW = clusterLeftX - 8 - msgX
            layoutStatusMessage(msgX: msgX, msgMaxW: msgMaxW, btnY: btnY)

            // 右栏：左端对齐任务队列纯图标按钮，右端对齐磁盘可用空间
            taskButton.frame = NSRect(x: rMinX, y: btnY, width: min(rightW, iconBtnW), height: itemH)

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
                freeSpaceLabel.frame = NSRect(x: rMaxX - spaceW, y: btnY, width: spaceW, height: itemH)
            } else {
                freeSpaceLabel.isHidden = true
                freeSpaceLabel.frame = .zero
            }
            return
        }

        // 双栏或独立模式：AI 三纯图标按钮依然左顶格对齐，简化 AI 简报 + 整理按钮右对齐于任务按钮左侧
        let leftEdge = floor(columnSplitMetrics?.centerMinX ?? 4)
        let rightEdge = floor(columnSplitMetrics?.centerMaxX ?? (w - DesignTokens.windowEdgeMargin))
        let compactBar = w > 0 && w < 680
        super.layout()

        aiInboxBtn.frame = NSRect(x: leftEdge, y: btnY, width: iconBtnW, height: itemH)
        aiDedupeBtn.frame = NSRect(x: aiInboxBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: itemH)
        aiTimelineBtn.frame = NSRect(x: aiDedupeBtn.frame.maxX + aiGap, y: btnY, width: iconBtnW, height: itemH)

        let showFreeSpace = w >= 420 && !freeSpaceLabel.stringValue.isEmpty
        freeSpaceLabel.isHidden = !showFreeSpace
        let maxSpaceW = compactBar ? 136 : max(220, ceil(220 * DesignTokens.activeTextScale))
        let spaceW: CGFloat =
            showFreeSpace
            ? min(maxSpaceW, max(92, ceil(freeSpaceLabel.intrinsicContentSize.width) + 6))
            : 0
        let spaceGap: CGFloat = spaceW > 0 ? 8 : 0
        freeSpaceLabel.frame = NSRect(x: rightEdge - spaceW, y: btnY, width: spaceW, height: itemH)

        let taskX = rightEdge - spaceW - spaceGap - iconBtnW
        taskButton.frame = NSRect(x: taskX, y: btnY, width: iconBtnW, height: itemH)

        let showProg = lastActiveTasks > 0 && w >= 520
        taskProgress.isHidden = !showProg
        let progW: CGFloat = showProg ? 46 : 0
        if showProg {
            taskProgress.frame = NSRect(x: taskX - 52, y: floor((h - 10) / 2), width: 46, height: 10)
        }

        let clusterRightEdge = taskX - 6 - (progW > 0 ? progW + 4 : 0)
        let msgX = aiTimelineBtn.frame.maxX + 8
        let msgReserved: CGFloat = messageLabel.stringValue.isEmpty ? 0 : 72
        let clusterLeftX = layoutAIBriefCluster(minX: msgX + msgReserved, rightEdge: clusterRightEdge, btnY: btnY)

        let msgMaxW = clusterLeftX - 8 - msgX
        layoutStatusMessage(msgX: msgX, msgMaxW: msgMaxW, btnY: btnY)
    }

    public func update(
        pane: PaneState?,
        statusText: String,
        activeTasks: Int,
        totalTasks: Int,
        showHidden: Bool = false,
        statusAction: StatusAction? = nil
    ) {
        if let pane {
            canShowAIOrganize =
                !pane.isSearching
                && pane.activeServerID == nil
                && pane.activeCloudAccountID == nil
                && pane.currentURL.isFileURL
            if let readError = pane.localLoadError {
                lastPaneSummaryText = readError.shortReason
            } else {
                lastPaneSummaryText = PaneItemCountFormatter.format(totalCount: pane.entries.count, selectedEntries: pane.selectedEntries)
            }

            if let accountID = pane.activeCloudAccountID {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                let state = AppState.shared
                let quota = state.cloudQuotas[accountID] ?? state.cloudAccount(id: accountID)?.lastQuota
                if let quota {
                    let usedStr = FileSizeFormatter.formatSystem(quota.usedBytes)
                    if let total = quota.totalBytes, total > 0 {
                        let totalStr = FileSizeFormatter.formatSystem(total)
                        freeSpaceLabel.stringValue = "云端已用 \(usedStr) / \(totalStr)"
                    } else {
                        freeSpaceLabel.stringValue = "云端已用 \(usedStr)"
                    }
                } else {
                    freeSpaceLabel.stringValue = "云端存储"
                }
            } else if pane.isBrowsingArchive {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                let totalBytes = pane.entries.reduce(Int64(0)) { $0 + max(0, $1.fileSize ?? 0) }
                if totalBytes > 0 {
                    freeSpaceLabel.stringValue = "只读归档 · \(FileSizeFormatter.formatSystem(totalBytes))"
                } else {
                    freeSpaceLabel.stringValue = "只读归档"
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
                                self.freeSpaceLabel.stringValue = "可用 \(FileSizeFormatter.formatSystem(cap.available))"
                            } else {
                                self.freeSpaceLabel.stringValue = ""
                            }
                            self.needsLayout = true
                        }
                    }
                }
            }
        } else {
            canShowAIOrganize = false
        }
        let isRedundantSummary = AccessibilityAnnouncementService.isRedundantItemCountSummary(
            statusText,
            severity: windowState.statusSeverity,
            paneSummaryText: lastPaneSummaryText
        )
        rawStatusText = isRedundantSummary ? "" : statusText
        if rawStatusText.isEmpty {
            currentStatusAction = nil
        } else if let action = statusAction, !action.title.isEmpty {
            currentStatusAction = action
        } else {
            currentStatusAction = nil
        }
        syncUnifiedActionButton()
        updateMessageAppearance()

        let previousActiveTasks = lastActiveTasks
        lastActiveTasks = activeTasks
        lastPendingInboxCount = windowState.cachedPendingInboxCount
        lastUnreadAIAutoActionCount = windowState.unreadAIAutoActionCount
        lastUnreadAIInboxErrorCount = windowState.unreadAIInboxErrorCount
        lastUnreadRemoteTransferCompletedCount = windowState.unreadRemoteTransferCompletedCount
        lastTotalTasks = totalTasks
        lastFailedTasks = TaskQueue.shared.failedCount
        lastPausedTasks = TaskQueue.shared.pausedCount

        let activeItems = TaskQueue.shared.tasks.filter { $0.state.isActive }
        let avgProg = activeItems.map(\.progress).reduce(0, +) / Double(max(1, activeItems.count))
        if activeTasks > 0 {
            taskButton.style = .neutral
            taskButton.symbolName = (lastPausedTasks == activeTasks) ? "pause.circle" : "checklist"
            taskButton.isToggledOn = true
            taskButton.alphaValue = 1.0
            taskProgress.isIndeterminate = avgProg <= 0.01 && lastPausedTasks < activeTasks
            if taskProgress.isIndeterminate {
                taskProgress.startAnimation(nil)
            } else {
                taskProgress.stopAnimation(nil)
                taskProgress.doubleValue = avgProg
            }
            taskProgress.isHidden = false
            lastActiveTaskTooltipSummary = activeItems.first?.transferSummary ?? "进行中任务 (\(activeTasks))"
        } else if lastFailedTasks > 0 {
            taskButton.style = .destructive
            taskButton.symbolName = "exclamationmark.triangle.fill"
            taskButton.isToggledOn = true
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            lastActiveTaskTooltipSummary = nil
        } else {
            taskButton.style = .ghost
            taskButton.symbolName = "checklist"
            taskButton.isToggledOn = (hoverCoordinator.activeTrigger == .tasks)
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            lastActiveTaskTooltipSummary = nil
        }
        announceTaskLifecycleTransition(
            previousActive: previousActiveTasks,
            currentActive: activeTasks,
            firstActiveTitle: activeItems.first?.title,
            averageProgress: avgProg
        )
        refreshShortcutTooltips()
        applyCompactButtonAppearance()
        if hoverCoordinator.activeTrigger == .tasks {
            hoverCoordinator.replaceActiveContent(with: makeTasksHoverMenuController(), for: .tasks)
        }
        needsLayout = true
    }

    public func refreshShortcutTooltips() {
        aiOrganizeBtn.toolTip = GotooTooltipController.tooltipText("AI 整理当前目录", action: .aiOrganize)
        if lastActiveTasks > 0 {
            let base = lastActiveTaskTooltipSummary ?? "进行中任务 (\(lastActiveTasks))"
            let text = lastFailedTasks > 0 ? "\(base) · \(lastFailedTasks) 项失败" : base
            taskButton.toolTip = GotooTooltipController.tooltipText(text, action: .showTasks)
        } else if lastFailedTasks > 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列（\(lastFailedTasks) 项失败）", action: .showTasks)
        } else if lastTotalTasks > 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列 (\(lastTotalTasks) 条记录)", action: .showTasks)
        } else {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列", action: .showTasks)
        }
        let inboxBase: String
        if lastUnreadAIInboxErrorCount > 0 {
            inboxBase = "AI 智能收件箱（\(lastUnreadAIInboxErrorCount) 项执行异常）"
        } else if lastPendingInboxCount > 0 {
            inboxBase = "AI 智能收件箱 (\(lastPendingInboxCount) 待审)"
        } else {
            inboxBase = "AI 智能收件箱"
        }
        aiInboxBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .inbox ? "\(inboxBase) · 点击收起" : inboxBase,
            action: .aiAutoInbox
        )
        aiDedupeBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .dedupe ? "视觉与字节去重 · 点击收起" : "视觉与字节去重",
            action: .aiDedupe
        )
        let timelineBase = lastUnreadAIAutoActionCount > 0 ? "操作时间轴 · AI 自动执行 \(lastUnreadAIAutoActionCount) 项" : "操作时间轴"
        aiTimelineBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .timeline ? "\(timelineBase) · 点击收起" : timelineBase,
            action: .aiTimeline
        )
    }

    @objc private func organizeFolder() { onOrganizeFolder?() }
    @objc private func openAIInbox() { onOpenAIInbox?() }
    @objc private func openAIDedupe() { onOpenAIDedupe?() }
    @objc private func openAITimeline() { onOpenAITimeline?() }
    @objc private func triggerStatusAction() {
        if let inlineHandler = inlineActionHandler {
            inlineHandler()
            return
        }
        guard let action = currentStatusAction else { return }
        currentStatusAction = nil
        syncUnifiedActionButton()
        needsLayout = true
        AppState.shared.clearStatusAction()
        action.handler()
    }
    @objc private func openTasks() {
        onTasksInspected?()
        hoverCoordinator.handleDualModePrimaryClick { [weak self] in
            self?.onOpenTasks?()
        }
    }

    // MARK: - 任务队列轻量悬停预览菜单

    private static func symbolName(for kind: TaskQueue.Kind) -> String {
        switch kind {
        case .copy: return "doc.on.doc"
        case .move: return "arrow.right.doc.on.clipboard"
        case .compress: return "archivebox"
        case .extract: return "doc.zipper"
        case .download: return "arrow.down.circle"
        case .upload: return "arrow.up.circle"
        }
    }

    private func makeTasksHoverMenuController() -> HoverActionMenuController {
        let allTasks = TaskQueue.shared.tasks
        let activeItems = allTasks.filter { $0.state.isActive }
        let finishedItems = Array(allTasks.filter { !$0.state.isActive }.suffix(4).reversed())
        let hasFinished = allTasks.contains { !$0.state.isActive }

        var sections: [HoverMenuActionSection] = []

        if !activeItems.isEmpty {
            let activeMenuItems = activeItems.map { task -> HoverMenuActionItem in
                let badge: String
                let subtitle: String
                switch task.state {
                case .waiting:
                    badge = "等待中"
                    subtitle = "\(task.stateText) · 点击取消任务"
                case .running:
                    badge = task.progress > 0.01 ? "\(Int(round(task.progress * 100)))%" : "进行中"
                    subtitle = "\(task.stateText) · 点击暂停任务"
                case .paused:
                    badge = "已暂停"
                    subtitle = "\(task.stateText) · 点击继续任务"
                default:
                    badge = task.stateText
                    subtitle = task.stateText
                }
                return HoverMenuActionItem(
                    id: "task-active-\(task.id.uuidString)",
                    title: task.title,
                    symbol: Self.symbolName(for: task.kind),
                    badgeText: badge,
                    isToggledOn: true,
                    keepsOpenOnTrigger: true,
                    subtitle: subtitle
                ) { [weak self] in
                    switch task.state {
                    case .running:
                        TaskQueue.shared.pause(task)
                    case .paused:
                        TaskQueue.shared.resume(task)
                    default:
                        TaskQueue.shared.cancel(task)
                    }
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            }
            sections.append(HoverMenuActionSection(title: "进行中任务", items: activeMenuItems))
        }

        if !finishedItems.isEmpty {
            let recentMenuItems = finishedItems.map { task -> HoverMenuActionItem in
                let badge: String
                let isFailed: Bool
                let canInteract: Bool
                let subtitle: String
                let keepsOpen: Bool
                switch task.state {
                case .finished:
                    badge = "已完成"
                    isFailed = false
                    canInteract = false
                    keepsOpen = false
                    subtitle = task.durationText == "—" ? task.stateText : "\(task.stateText) · \(task.durationText)"
                case .cancelled:
                    badge = "已取消"
                    isFailed = false
                    canInteract = task.canRetry
                    keepsOpen = task.canRetry
                    subtitle = task.canRetry ? "已取消 · 点击重试任务" : task.stateText
                case .failed:
                    badge = "失败"
                    isFailed = true
                    canInteract = true
                    keepsOpen = false
                    subtitle = "\(task.stateText) · 点击查看错误详情"
                default:
                    badge = task.stateText
                    isFailed = false
                    canInteract = false
                    keepsOpen = false
                    subtitle = task.stateText
                }
                return HoverMenuActionItem(
                    id: "task-recent-\(task.id.uuidString)",
                    title: task.title,
                    symbol: Self.symbolName(for: task.kind),
                    badgeText: badge,
                    isEnabled: canInteract,
                    isDestructive: isFailed,
                    keepsOpenOnTrigger: keepsOpen,
                    subtitle: subtitle
                ) { [weak self] in
                    switch task.state {
                    case .failed:
                        if let onOpenTaskError = self?.onOpenTaskError {
                            onOpenTaskError(task.id)
                        } else {
                            self?.onOpenTasks?()
                        }
                    case .cancelled where task.canRetry:
                        _ = TaskQueue.shared.retry(task)
                        if let self, self.hoverCoordinator.activeTrigger == .tasks {
                            self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                        }
                    default:
                        break
                    }
                }
            }
            sections.append(HoverMenuActionSection(title: "最近记录", items: recentMenuItems))
        } else if activeItems.isEmpty {
            sections.append(
                HoverMenuActionSection(
                    title: "任务状态",
                    items: [
                        HoverMenuActionItem(
                            id: "task-empty",
                            title: "当前无后台任务",
                            symbol: "checkmark.circle",
                            isEnabled: false
                        ) {}
                    ]
                )
            )
        }

        let sc = AppState.shared.binding(for: .showTasks).displayString
        let retryableFailed = allTasks.filter {
            if case .failed = $0.state, $0.canRetry { return true }
            return false
        }
        var actionItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "task-open-window",
                title: "打开任务队列窗口",
                symbol: "checklist",
                shortcut: sc.isEmpty ? nil : sc
            ) { [weak self] in
                self?.onOpenTasks?()
            }
        ]
        if !retryableFailed.isEmpty {
            actionItems.append(
                HoverMenuActionItem(
                    id: "task-retry-failed",
                    title: "重试失败任务 (\(retryableFailed.count))",
                    symbol: "arrow.clockwise",
                    keepsOpenOnTrigger: true
                ) { [weak self] in
                    for task in retryableFailed {
                        _ = TaskQueue.shared.retry(task)
                    }
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            )
        }
        if hasFinished {
            actionItems.append(
                HoverMenuActionItem(
                    id: "task-clear-finished",
                    title: "清除已完成记录",
                    symbol: "trash",
                    keepsOpenOnTrigger: true
                ) { [weak self] in
                    TaskQueue.shared.clearFinished()
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            )
        }
        sections.append(HoverMenuActionSection(items: actionItems))

        return HoverActionMenuController(
            sections: sections,
            width: 288,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func announceTaskLifecycleTransition(
        previousActive: Int,
        currentActive: Int,
        firstActiveTitle: String?,
        averageProgress: Double
    ) {
        let now = announcementService.now()

        if previousActive == 0 && currentActive > 0 {
            let message: String
            if currentActive == 1, let title = firstActiveTitle, !title.isEmpty {
                message = "后台任务已开始：\(title)"
            } else {
                message = "后台任务已开始，共 \(currentActive) 个进行中任务"
            }
            lastTaskMilestoneAnnouncementAt = now
            lastAnnouncedTaskPercent = nil
            announcementService.announce(
                message,
                priority: .medium,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
            return
        }

        if previousActive > 0 && currentActive == 0 {
            lastTaskMilestoneAnnouncementAt = nil
            lastAnnouncedTaskPercent = nil
            announcementService.announce(
                "所有后台任务已完成",
                priority: .medium,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
            return
        }

        guard previousActive > 0 && currentActive > 0 else { return }
        if let lastAt = lastTaskMilestoneAnnouncementAt,
            now.timeIntervalSince(lastAt) < Self.taskMilestoneInterval
        {
            return
        }

        if averageProgress > 0.01 {
            let percent = min(100, max(1, Int(round(averageProgress * 100))))
            if lastAnnouncedTaskPercent == percent {
                return
            }
            lastTaskMilestoneAnnouncementAt = now
            lastAnnouncedTaskPercent = percent
            announcementService.announce(
                "后台任务进度 \(percent)%，共 \(currentActive) 个进行中任务",
                priority: .low,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
        } else {
            lastTaskMilestoneAnnouncementAt = now
            announcementService.announce(
                "后台任务进行中，共 \(currentActive) 个进行中任务",
                priority: .low,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
        }
    }

    // MARK: - 悬停测试钩子

    public var accessibilityLabelsForTesting: (summary: String?, message: String?, freeSpace: String?, taskProgress: String?) {
        (
            summaryLabel.accessibilityLabel(),
            messageLabel.accessibilityLabel(),
            freeSpaceLabel.accessibilityLabel(),
            taskProgress.accessibilityLabel()
        )
    }

    internal func simulateTaskLifecycleTickForTesting(
        activeTasks: Int,
        firstActiveTitle: String? = nil,
        averageProgress: Double = 0
    ) {
        let previous = lastActiveTasks
        lastActiveTasks = activeTasks
        announceTaskLifecycleTransition(
            previousActive: previous,
            currentActive: activeTasks,
            firstActiveTitle: firstActiveTitle,
            averageProgress: averageProgress
        )
    }

    public var activeHoverTriggerForTesting: StatusBarHoverTrigger? {
        hoverCoordinator.activeTrigger
    }

    public func simulateTaskHoverForTesting(_ hovered: Bool, immediate: Bool = true) {
        guard hoverMenusEnabled || !hovered else { return }
        hoverCoordinator.handleTriggerHoverChanged(
            trigger: .tasks,
            anchor: taskButton,
            alignment: .trailing,
            isHovered: hovered,
            customOpenDelay: Self.taskHoverOpenDelay,
            immediateForTesting: immediate
        ) { [weak self] in
            self?.makeTasksHoverMenuController()
        }
    }

    public func clickTaskButtonForTesting() {
        openTasks()
    }

    public func clickStatusActionForTesting() {
        triggerStatusAction()
    }

    public func rightClickTaskButtonForTesting() {
        taskButton.onRightClick?(NSEvent())
    }

    public func hoverMenuItemsForTesting() -> [HoverMenuActionItem] {
        (hoverCoordinator.activeContentControllerForTesting as? HoverActionMenuController)?.menuItemsForTesting ?? []
    }

    public func simulateNonHoverButtonHoverForTesting(_ id: String) {
        switch id {
        case "aiOrganize": aiOrganizeBtn.onHoverChanged?(true)
        case "aiInbox": aiInboxBtn.onHoverChanged?(true)
        case "aiDedupe": aiDedupeBtn.onHoverChanged?(true)
        case "aiTimeline": aiTimelineBtn.onHoverChanged?(true)
        default: break
        }
    }
}
