import AppKit

/// 底部状态栏（26pt 高，融入画布底色）：项目统计、选中大小、隐藏文件开关、任务队列状态、磁盘可用空间。
@MainActor
public final class StatusBarView: NSView {

    public var onToggleHidden: (() -> Void)?
    public var onOpenTasks: (() -> Void)?

    private let summaryLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let hiddenButton = GotooPillButton(title: "隐藏: 关", symbol: "eye.slash", style: .ghost, tooltip: "隐藏文件 (⇧⌘.)")
    private let taskProgress = NSProgressIndicator(frame: .zero)
    private let taskButton = GotooPillButton(title: "任务: 0", symbol: "checklist", style: .ghost, tooltip: "任务队列 (⇧⌘L)")
    private let freeSpaceLabel = NSTextField(labelWithString: "")
    private var lastCapacityPath: String = ""
    private var capacityGeneration: UInt64 = 0
    private var isCompactBar = false
    private var lastActiveTasks = 0
    private var lastTotalTasks = 0
    private var lastShowHidden = false

    public var visibleSummaryFrame: NSRect { summaryLabel.frame }
    public var visibleMessageFrame: NSRect { messageLabel.isHidden ? .zero : messageLabel.frame }
    public var visibleHiddenButtonFrame: NSRect { hiddenButton.frame }
    public var visibleTaskButtonFrame: NSRect { taskButton.frame }
    public var visibleFreeSpaceFrame: NSRect { freeSpaceLabel.isHidden ? .zero : freeSpaceLabel.frame }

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
        messageLabel.alignment = .center
        freeSpaceLabel.alignment = .right

        hiddenButton.font = DesignTokens.fontMicro(10.5)
        hiddenButton.cornerRadius = 5
        hiddenButton.horizontalPadding = 7
        hiddenButton.verticalPadding = 2
        hiddenButton.symbolPointSize = 10
        hiddenButton.target = self
        hiddenButton.action = #selector(toggleHidden)

        taskProgress.style = .bar
        taskProgress.controlSize = .small
        taskProgress.minValue = 0
        taskProgress.maxValue = 1
        taskProgress.isHidden = true

        taskButton.font = DesignTokens.fontMonoDigits(10.5, weight: .medium)
        taskButton.cornerRadius = 5
        taskButton.horizontalPadding = 7
        taskButton.verticalPadding = 2
        taskButton.symbolPointSize = 10
        taskButton.target = self
        taskButton.action = #selector(openTasks)

        for v: NSView in [summaryLabel, messageLabel, hiddenButton, taskProgress, taskButton, freeSpaceLabel] {
            addSubview(v)
        }
        applyTheme()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        summaryLabel.textColor = theme.inkSecondary
        freeSpaceLabel.textColor = theme.inkSecondary
        hiddenButton.needsDisplay = true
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
        if isCompactBar {
            hiddenButton.compactIconOnly = true
            hiddenButton.horizontalPadding = 5
            if lastActiveTasks > 0 {
                taskButton.compactIconOnly = false
                taskButton.horizontalPadding = 5
                taskButton.title = "\(lastActiveTasks)"
            } else if lastTotalTasks > 0 {
                taskButton.compactIconOnly = false
                taskButton.horizontalPadding = 5
                taskButton.title = "\(lastTotalTasks)"
            } else {
                taskButton.compactIconOnly = true
                taskButton.horizontalPadding = 5
                taskButton.title = ""
            }
        } else {
            hiddenButton.compactIconOnly = false
            hiddenButton.horizontalPadding = 7
            hiddenButton.title = lastShowHidden ? "隐藏: 开" : "隐藏: 关"
            taskButton.compactIconOnly = false
            taskButton.horizontalPadding = 7
            taskButton.title = lastActiveTasks > 0 ? "进行中: \(lastActiveTasks)" : "任务: \(lastTotalTasks)"
        }
    }

    public override func layout() {
        let w = bounds.width
        let h = bounds.height
        let compact = w > 0 && w < 680
        if compact != isCompactBar {
            isCompactBar = compact
            applyCompactButtonAppearance()
        }
        super.layout()

        let labelY = (h - 15) / 2
        let showFreeSpace = w >= 460 && !freeSpaceLabel.stringValue.isEmpty
        freeSpaceLabel.isHidden = !showFreeSpace
        let spaceW: CGFloat = showFreeSpace
            ? min(compact ? 136 : 220, max(92, ceil(freeSpaceLabel.intrinsicContentSize.width) + 6))
            : 0
        let spaceGap: CGFloat = spaceW > 0 ? 8 : 0
        freeSpaceLabel.frame = NSRect(x: w - 10 - spaceW, y: labelY, width: spaceW, height: 15)

        let taskW = max(taskButton.compactIconOnly ? 24 : (compact ? 42 : 78), ceil(taskButton.intrinsicContentSize.width))
        let taskX = w - 10 - spaceW - spaceGap - taskW
        taskButton.frame = NSRect(x: taskX, y: (h - 20) / 2, width: taskW, height: 20)
        let progW: CGFloat = (!compact && !taskProgress.isHidden) ? 46 : 0
        if !taskProgress.isHidden {
            taskProgress.isHidden = compact
            if progW > 0 {
                taskProgress.frame = NSRect(x: taskX - 52, y: (h - 10) / 2, width: 46, height: 10)
            }
        }
        let hidW = max(hiddenButton.compactIconOnly ? 24 : 76, ceil(hiddenButton.intrinsicContentSize.width))
        let hidX = taskX - hidW - 6 - (progW > 0 ? progW + 4 : 0)
        hiddenButton.frame = NSRect(x: hidX, y: (h - 20) / 2, width: hidW, height: 20)

        let rightClusterMinX = progW > 0 ? min(hidX, taskProgress.frame.minX) : hidX
        let summaryAvailW = max(56, min(floor(w * 0.42), rightClusterMinX - 18))
        let summaryDesiredW = ceil(summaryLabel.intrinsicContentSize.width) + 4
        let summaryW = min(summaryAvailW, summaryDesiredW)
        summaryLabel.frame = NSRect(x: 10, y: labelY, width: summaryW, height: 15)

        let msgX = summaryLabel.frame.maxX + 8
        let msgMaxW = rightClusterMinX - 8 - msgX
        if !messageLabel.stringValue.isEmpty && msgMaxW >= 56 {
            messageLabel.isHidden = false
            messageLabel.frame = NSRect(x: msgX, y: labelY, width: msgMaxW, height: 15)
        } else {
            messageLabel.isHidden = true
            messageLabel.frame = .zero
        }
    }

    public func update(pane: PaneState?, statusText: String, activeTasks: Int, totalTasks: Int, showHidden: Bool) {
        if let pane {
            let totalCount = pane.entries.count
            let sel = pane.selectedEntries
            if sel.isEmpty {
                summaryLabel.stringValue = "\(totalCount) 项"
            } else {
                let bytes = sel.compactMap(\.fileSize).reduce(0, +)
                let sizeStr = bytes < 1000 ? "\(bytes) B" : Self.sizeFormatter.string(fromByteCount: bytes)
                let sizeTxt = bytes > 0 ? " · \(sizeStr)" : ""
                summaryLabel.stringValue = "\(totalCount) 项 · 已选 \(sel.count) 项\(sizeTxt)"
            }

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
            statusText == summaryLabel.stringValue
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
            taskProgress.isHidden = isCompactBar
            taskButton.toolTip = GotooTooltipController.tooltipText(activeItems.first?.transferSummary ?? "进行中任务", action: .showTasks)
        } else {
            taskButton.style = .ghost
            taskButton.isToggledOn = false
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列", action: .showTasks)
        }
        hiddenButton.toolTip = GotooTooltipController.tooltipText("隐藏文件", action: .toggleHidden)
        applyCompactButtonAppearance()
        needsLayout = true
    }

    public func refreshShortcutTooltips() {
        hiddenButton.toolTip = GotooTooltipController.tooltipText("隐藏文件", action: .toggleHidden)
        if lastActiveTasks <= 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText("任务队列", action: .showTasks)
        }
    }

    @objc private func toggleHidden() { onToggleHidden?() }
    @objc private func openTasks() { onOpenTasks?() }
}
