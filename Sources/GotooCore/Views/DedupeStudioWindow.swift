import AppKit
import GotooAI

@MainActor
private final class DedupeEmptyOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class DedupeAccessoryBarView: NSView {
    var onWidthChanged: ((CGFloat) -> Void)?
    private var lastWidth: CGFloat = 0

    override func layout() {
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onWidthChanged?(bounds.width)
        }
        super.layout()
    }
}

/// 双层智能去重工作室：支持字节完全一致（SHA-256）+ Apple Vision 视觉近似度聚类与推荐保留，一键送入 Ghost-Diff 安全清理。
@MainActor
public final class DedupeStudioWindowController: NSWindowController {

    public private(set) var targetDirectory: URL
    public let isEmbedded: Bool
    public let rootView = NSView(frame: .zero)
    private let accessoryBar = DedupeAccessoryBarView(frame: .zero)
    public var embeddedHeaderAccessoryView: NSView { accessoryBar }
    public var onProposePlan: ((AIActionPlan) -> Void)?
    public var onRevealURL: ((URL) -> Void)?
    public var onSwitchToActiveDirectory: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?
    private var groups: [DuplicateGroup] = []
    private var rows: [DisplayRow] = []
    private var isScanning = false
    private var hasCompletedScan = false
    private var isParamsDirty = false
    private var pendingDirectoryHint: URL?

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded && listCard.superview == nil }
    public var hasPendingDirectoryHint: Bool { pendingDirectoryHint != nil }

    private enum DisplayRow {
        case header(groupIndex: Int, DuplicateGroup)
        case item(groupIndex: Int, itemIndex: Int, DuplicateGroup.Item)
    }

    private let headerLabel = NSTextField(labelWithString: "")
    private let dirPillBtn = GotooPillButton(title: "", symbol: "folder", style: .ghost)
    private let thresholdLabel = GotooCenteredLabel(string: "")
    private let thresholdSlider = NSSlider(value: 86, minValue: 75, maxValue: 99, target: nil, action: nil)
    private let rescanBtn = GotooPillButton(title: "重新扫描", symbol: "arrow.clockwise", style: .neutral)
    private let rescanIconBtn = IconToolButton(symbol: "arrow.clockwise", tooltip: "重新扫描当前目录")
    private let recursiveSwitch = GotooToggleSwitch(isOn: false)
    private let recursiveLabel = NSTextField(labelWithString: "包含子目录")
    private let recursiveToggleBtn = GotooPillButton(
        title: "", symbol: "folder.badge.gearshape", style: .ghost, compactIconOnly: true, tooltip: "包含子目录递归扫描：已关闭")

    private let listCard = GotooCardView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let emptyStateBox = DedupeEmptyOverlayView(frame: .zero)
    private let emptyStateIcon = NSImageView()
    private let emptyStateTitle = NSTextField(labelWithString: "未发现重复文件")
    private let emptyStateSub = NSTextField(labelWithString: "可调低相似度阈值或开启「子目录」后重新扫描")
    private let footerDivider = HairlineView(frame: .zero)
    private let scanSpinner = NSProgressIndicator(frame: .zero)
    private let statusLabel = GotooCenteredLabel(string: "")
    private let statusStack = NSStackView()
    private let cancelBtn = GotooPillButton(title: "关闭", style: .neutral)
    private let sendToDiffBtn = GotooPillButton(title: "预览并移入废纸篓", symbol: "trash", style: .destructivePrimary)

    private var dirMaxWidthConstraint: NSLayoutConstraint?

    public init(directory: URL, precomputedGroups: [DuplicateGroup]? = nil, embedded: Bool = false) {
        self.targetDirectory = directory
        self.isEmbedded = embedded
        if embedded {
            super.init(window: nil)
        } else {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "视觉与字节去重工作室 — \(directory.lastPathComponent)"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 620, height: 400)
            window.contentView = rootView
            super.init(window: window)
        }
        buildUI()
        if let precomputedGroups {
            loadPrecomputedGroups(precomputedGroups)
        } else {
            runScan()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func formatThresholdTitle(_ val: Int) -> String {
        isEmbedded ? "相似度 \(val)%" : "相似度阈值：\(val)%"
    }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        if let window {
            window.appearance = theme.appearance
            window.titlebarAppearsTransparent = true
            window.backgroundColor = theme.windowBackground
        }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor

        thresholdLabel.font = DesignTokens.fontMonoDigits(isEmbedded ? 10.5 : 11.5)
        thresholdLabel.textColor = theme.inkSecondary
        thresholdLabel.stringValue = formatThresholdTitle(86)
        thresholdLabel.toolTip = "视觉相似度阈值：86%（越高越严格）"

        thresholdSlider.cell = AccentFillSliderCell()
        thresholdSlider.minValue = 75
        thresholdSlider.maxValue = 99
        thresholdSlider.doubleValue = 86
        thresholdSlider.isContinuous = true
        thresholdSlider.trackFillColor = theme.accent
        thresholdSlider.toolTip = "调整 Vision 视觉近似判定阈值（越高越严格）"
        thresholdSlider.target = self
        thresholdSlider.action = #selector(sliderChanged)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("dedupe"))
        col.width = 710
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(tableDoubleClicked)

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        if let img = NSImage(systemSymbolName: "checkmark.seal", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: isEmbedded ? 18 : 22, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            emptyStateIcon.image = styled
        }
        emptyStateIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyStateTitle.font = DesignTokens.fontMedium(isEmbedded ? 11.5 : 12)
        emptyStateTitle.alignment = .center
        emptyStateSub.font = DesignTokens.fontSmall(10.5)
        emptyStateSub.alignment = .center
        emptyStateSub.lineBreakMode = .byTruncatingTail
        emptyStateBox.isHidden = true
        emptyStateBox.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [emptyStateIcon, emptyStateTitle, emptyStateSub] {
            v.translatesAutoresizingMaskIntoConstraints = false
            emptyStateBox.addSubview(v)
        }

        let iconSz: CGFloat = isEmbedded ? 22 : 26
        NSLayoutConstraint.activate([
            emptyStateIcon.topAnchor.constraint(equalTo: emptyStateBox.topAnchor),
            emptyStateIcon.centerXAnchor.constraint(equalTo: emptyStateBox.centerXAnchor),
            emptyStateIcon.widthAnchor.constraint(equalToConstant: iconSz),
            emptyStateIcon.heightAnchor.constraint(equalToConstant: iconSz),
            emptyStateTitle.topAnchor.constraint(equalTo: emptyStateIcon.bottomAnchor, constant: 4),
            emptyStateTitle.centerXAnchor.constraint(equalTo: emptyStateBox.centerXAnchor),
            emptyStateSub.topAnchor.constraint(equalTo: emptyStateTitle.bottomAnchor, constant: 2),
            emptyStateSub.leadingAnchor.constraint(equalTo: emptyStateBox.leadingAnchor),
            emptyStateSub.trailingAnchor.constraint(equalTo: emptyStateBox.trailingAnchor),
            emptyStateSub.bottomAnchor.constraint(equalTo: emptyStateBox.bottomAnchor),
        ])

        scanSpinner.style = .spinning
        scanSpinner.controlSize = .small
        scanSpinner.isDisplayedWhenStopped = false
        scanSpinner.setContentHuggingPriority(.required, for: .horizontal)

        statusLabel.font = isEmbedded ? DesignTokens.fontMonoDigits(10.5) : DesignTokens.fontSmall(11)
        statusLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if isEmbedded {
            buildEmbeddedUI()
        } else {
            buildStandaloneUI(theme: theme)
        }
        refreshDirPillAppearance()
        applyTheme()
    }

    private func buildEmbeddedUI() {
        dirPillBtn.font = DesignTokens.fontMicro(10.5)
        dirPillBtn.cornerRadius = 5
        dirPillBtn.horizontalPadding = 6
        dirPillBtn.verticalPadding = 2
        dirPillBtn.symbolPointSize = 9.5
        dirPillBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dirPillBtn.target = self
        dirPillBtn.action = #selector(dirPillClicked)
        dirPillBtn.translatesAutoresizingMaskIntoConstraints = false

        recursiveToggleBtn.font = DesignTokens.fontMicro(10.5)
        recursiveToggleBtn.cornerRadius = 5
        recursiveToggleBtn.compactIconOnly = true
        recursiveToggleBtn.title = ""
        recursiveToggleBtn.horizontalPadding = 5
        recursiveToggleBtn.verticalPadding = 2
        recursiveToggleBtn.symbolPointSize = 10.5
        refreshRecursiveButtonTooltip()
        recursiveToggleBtn.target = self
        recursiveToggleBtn.action = #selector(recursiveBtnToggled)
        recursiveToggleBtn.translatesAutoresizingMaskIntoConstraints = false

        rescanIconBtn.symbolPointSize = 11
        rescanIconBtn.onClick = { [weak self] in
            self?.rescanClicked()
        }
        rescanIconBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rescanIconBtn.widthAnchor.constraint(equalToConstant: 22),
            rescanIconBtn.heightAnchor.constraint(equalToConstant: 22),
        ])

        sendToDiffBtn.title = "清理"
        sendToDiffBtn.font = DesignTokens.fontMicro(10.5)
        sendToDiffBtn.cornerRadius = 5
        sendToDiffBtn.horizontalPadding = 7
        sendToDiffBtn.verticalPadding = 2
        sendToDiffBtn.symbolPointSize = 9.5
        sendToDiffBtn.isHidden = true
        sendToDiffBtn.toolTip = "将已勾选项送入 Ghost-Diff 安全预览后再移入废纸篓"
        sendToDiffBtn.target = self
        sendToDiffBtn.action = #selector(sendToGhostDiff)
        sendToDiffBtn.translatesAutoresizingMaskIntoConstraints = false
        sendToDiffBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true

        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let rightStack = NSStackView(views: [scanSpinner, statusLabel, rescanIconBtn, sendToDiffBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 4
        rightStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        for v: NSView in [dirPillBtn, thresholdLabel, thresholdSlider, recursiveToggleBtn, rightStack] {
            v.translatesAutoresizingMaskIntoConstraints = false
            accessoryBar.addSubview(v)
        }

        let maxDirW = dirPillBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 118)
        dirMaxWidthConstraint = maxDirW
        let prefSliderW = thresholdSlider.widthAnchor.constraint(equalToConstant: 72)
        prefSliderW.priority = .defaultHigh

        accessoryBar.onWidthChanged = { [weak self] w in
            guard let self else { return }
            let compact = w < 390
            self.recursiveToggleBtn.compactIconOnly = true
            self.recursiveToggleBtn.horizontalPadding = 5
            self.dirMaxWidthConstraint?.constant = compact ? 84 : 118
        }

        NSLayoutConstraint.activate([
            dirPillBtn.leadingAnchor.constraint(equalTo: accessoryBar.leadingAnchor),
            dirPillBtn.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            dirPillBtn.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),
            maxDirW,

            thresholdLabel.leadingAnchor.constraint(equalTo: dirPillBtn.trailingAnchor, constant: 6),
            thresholdLabel.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            thresholdLabel.heightAnchor.constraint(equalToConstant: 22),

            thresholdSlider.leadingAnchor.constraint(equalTo: thresholdLabel.trailingAnchor, constant: 4),
            thresholdSlider.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            thresholdSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            prefSliderW,

            recursiveToggleBtn.leadingAnchor.constraint(equalTo: thresholdSlider.trailingAnchor, constant: 6),
            recursiveToggleBtn.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            recursiveToggleBtn.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),

            rightStack.trailingAnchor.constraint(equalTo: accessoryBar.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: recursiveToggleBtn.trailingAnchor, constant: 6),
        ])

        // Edge-to-edge body
        rootView.addSubview(scrollView)
        rootView.addSubview(emptyStateBox)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: rootView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            emptyStateBox.centerXAnchor.constraint(equalTo: rootView.centerXAnchor),
            emptyStateBox.centerYAnchor.constraint(equalTo: rootView.centerYAnchor),
            emptyStateBox.leadingAnchor.constraint(greaterThanOrEqualTo: rootView.leadingAnchor, constant: 16),
            emptyStateBox.trailingAnchor.constraint(lessThanOrEqualTo: rootView.trailingAnchor, constant: -16),
        ])
    }

    private func buildStandaloneUI(theme: ResolvedTheme) {
        headerLabel.font = DesignTokens.fontMedium(13)
        headerLabel.textColor = theme.inkPrimary
        headerLabel.stringValue = "扫描目录：\(targetDirectory.path)"

        recursiveSwitch.toolTip = "是否递归扫描当前目录下的子文件夹"
        recursiveSwitch.target = self
        recursiveSwitch.action = #selector(filterParamsChanged)
        recursiveLabel.font = DesignTokens.fontSmall(11.5)
        recursiveLabel.textColor = theme.inkPrimary
        rescanBtn.controlSize = .small
        rescanBtn.toolTip = "按当前阈值与范围重新计算 SHA-256 与视觉指纹"
        rescanBtn.target = self
        rescanBtn.action = #selector(rescanClicked)

        listCard.showsShadow = false
        listCard.contentContainer.addSubview(scrollView)
        listCard.contentContainer.addSubview(emptyStateBox)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: listCard.contentContainer.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: listCard.contentContainer.leadingAnchor, constant: 2),
            scrollView.trailingAnchor.constraint(equalTo: listCard.contentContainer.trailingAnchor, constant: -2),
            scrollView.bottomAnchor.constraint(equalTo: listCard.contentContainer.bottomAnchor, constant: -4),

            emptyStateBox.centerXAnchor.constraint(equalTo: listCard.contentContainer.centerXAnchor),
            emptyStateBox.centerYAnchor.constraint(equalTo: listCard.contentContainer.centerYAnchor),
            emptyStateBox.leadingAnchor.constraint(greaterThanOrEqualTo: listCard.contentContainer.leadingAnchor, constant: 16),
            emptyStateBox.trailingAnchor.constraint(lessThanOrEqualTo: listCard.contentContainer.trailingAnchor, constant: -16),
        ])

        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 6
        statusStack.addArrangedSubview(scanSpinner)
        statusStack.addArrangedSubview(statusLabel)
        statusStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelBtn.target = self
        cancelBtn.action = #selector(closeWindow)
        sendToDiffBtn.keyEquivalent = "\r"
        sendToDiffBtn.toolTip = "将已勾选项送入 Ghost-Diff 安全预览后再移入废纸篓"
        sendToDiffBtn.target = self
        sendToDiffBtn.action = #selector(sendToGhostDiff)

        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)

        for v: NSView in [
            headerLabel, thresholdLabel, thresholdSlider, recursiveSwitch, recursiveLabel, rescanBtn,
            listCard, footerDivider, statusStack, cancelBtn, sendToDiffBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(v)
        }

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            headerLabel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),

            thresholdLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 10),
            thresholdLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            thresholdSlider.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            thresholdSlider.leadingAnchor.constraint(equalTo: thresholdLabel.trailingAnchor, constant: 8),
            thresholdSlider.widthAnchor.constraint(equalToConstant: 140),

            recursiveSwitch.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            recursiveSwitch.leadingAnchor.constraint(equalTo: thresholdSlider.trailingAnchor, constant: 16),
            recursiveSwitch.widthAnchor.constraint(equalToConstant: 34),
            recursiveSwitch.heightAnchor.constraint(equalToConstant: 19),
            recursiveLabel.centerYAnchor.constraint(equalTo: recursiveSwitch.centerYAnchor),
            recursiveLabel.leadingAnchor.constraint(equalTo: recursiveSwitch.trailingAnchor, constant: 6),

            rescanBtn.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            rescanBtn.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),

            listCard.topAnchor.constraint(equalTo: thresholdLabel.bottomAnchor, constant: 10),
            listCard.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            listCard.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),
            listCard.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            footerDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: sendToDiffBtn.topAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            statusStack.centerYAnchor.constraint(equalTo: sendToDiffBtn.centerYAnchor),
            statusStack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: cancelBtn.leadingAnchor, constant: -10),

            sendToDiffBtn.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -14),
            sendToDiffBtn.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),
            cancelBtn.centerYAnchor.constraint(equalTo: sendToDiffBtn.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: sendToDiffBtn.leadingAnchor, constant: -8),
        ])
        rebuildKeyViewLoop()
    }

    public func rebuildKeyViewLoop() {
        guard !isEmbedded, let window else { return }
        GotooKeyViewLoop.rebuild(in: window, orderedRoots: [rootView])
    }

    public func setPendingDirectoryHint(_ directory: URL?) {
        if let directory, directory.standardizedFileURL.path != targetDirectory.standardizedFileURL.path {
            pendingDirectoryHint = directory
        } else {
            pendingDirectoryHint = nil
        }
        refreshDirPillAppearance()
    }

    private func refreshDirPillAppearance() {
        guard isEmbedded else { return }
        if let hint = pendingDirectoryHint {
            dirPillBtn.style = .accent
            dirPillBtn.symbolName = "arrow.triangle.2.circlepath"
            dirPillBtn.title = "切到 \(hint.lastPathComponent)"
            dirPillBtn.toolTip = "点击切换去重扫描目录到 \(hint.path)"
        } else {
            dirPillBtn.style = .ghost
            dirPillBtn.symbolName = "folder"
            dirPillBtn.title = targetDirectory.lastPathComponent
            dirPillBtn.toolTip = "当前扫描目录：\(targetDirectory.path)"
        }
    }

    public func setDirectory(_ directory: URL, precomputedGroups: [DuplicateGroup]? = nil, rescan: Bool = true) {
        let changed = targetDirectory.standardizedFileURL.path != directory.standardizedFileURL.path
        targetDirectory = directory
        pendingDirectoryHint = nil
        headerLabel.stringValue = "扫描目录：\(directory.path)"
        window?.title = "视觉与字节去重工作室 — \(directory.lastPathComponent)"
        refreshDirPillAppearance()
        if let precomputedGroups {
            loadPrecomputedGroups(precomputedGroups)
        } else if rescan || changed {
            runScan()
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        if let window {
            window.appearance = theme.appearance
            window.backgroundColor = theme.windowBackground
        }
        rootView.layer?.backgroundColor = isEmbedded ? NSColor.clear.cgColor : theme.windowBackground.cgColor
        headerLabel.textColor = theme.inkPrimary
        thresholdLabel.textColor = theme.inkSecondary
        thresholdSlider.trackFillColor = theme.accent
        thresholdSlider.needsDisplay = true
        recursiveLabel.textColor = theme.inkPrimary
        statusLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        emptyStateIcon.contentTintColor = theme.inkTertiary
        emptyStateTitle.textColor = theme.inkSecondary
        emptyStateSub.textColor = theme.inkTertiary
        if isEmbedded {
            dirPillBtn.needsDisplay = true
            recursiveToggleBtn.needsDisplay = true
            rescanIconBtn.needsDisplay = true
        } else {
            listCard.applyTheme()
            rescanBtn.needsDisplay = true
            cancelBtn.needsDisplay = true
        }
        sendToDiffBtn.needsDisplay = true
        table.reloadData()
    }

    public func loadPrecomputedGroups(_ precomputed: [DuplicateGroup]) {
        isScanning = false
        hasCompletedScan = true
        isParamsDirty = false
        scanSpinner.stopAnimation(nil)
        rescanBtn.style = .neutral
        rescanIconBtn.isToggledOn = false
        groups = precomputed
        rebuildDisplayRows()
    }

    private func markParamsDirty() {
        guard hasCompletedScan && !isScanning else { return }
        isParamsDirty = true
        rescanBtn.style = .accent
        rescanIconBtn.isToggledOn = true
        if isEmbedded {
            statusLabel.stringValue = "参数已变"
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = "筛选参数已调整，点击「重新扫描」更新结果"
        }
    }

    @objc private func dirPillClicked() {
        guard let hint = pendingDirectoryHint else { return }
        onSwitchToActiveDirectory?(hint)
    }

    private func refreshRecursiveButtonTooltip() {
        recursiveToggleBtn.toolTip =
            recursiveToggleBtn.isToggledOn
            ? "包含子目录递归扫描：已开启"
            : "包含子目录递归扫描：已关闭"
    }

    @objc private func recursiveBtnToggled() {
        recursiveToggleBtn.isToggledOn.toggle()
        refreshRecursiveButtonTooltip()
        filterParamsChanged()
    }

    @objc private func sliderChanged() {
        let val = Int(thresholdSlider.doubleValue.rounded())
        thresholdLabel.stringValue = formatThresholdTitle(val)
        thresholdLabel.toolTip = "视觉相似度阈值：\(val)%（越高越严格）"
        markParamsDirty()
    }

    @objc private func filterParamsChanged() {
        markParamsDirty()
    }

    @objc private func rescanClicked() {
        runScan()
    }

    @objc private func tableDoubleClicked() {
        let row = table.clickedRow
        guard case .item(_, _, let item)? = rows[safe: row] else { return }
        onRevealURL?(item.url)
    }

    private func runScan() {
        let dir = targetDirectory
        let recursive = isEmbedded ? recursiveToggleBtn.isToggledOn : recursiveSwitch.isOn
        let threshold = thresholdSlider.doubleValue / 100.0
        isScanning = true
        isParamsDirty = false
        emptyStateBox.isHidden = true
        rescanBtn.style = .neutral
        rescanIconBtn.isToggledOn = false
        rescanBtn.isEnabled = false
        rescanIconBtn.isEnabled = false
        sendToDiffBtn.isEnabled = false
        if isEmbedded {
            statusLabel.stringValue = "扫描中…"
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = "正在计算 SHA-256 与 Vision 视觉指纹…"
        }
        scanSpinner.startAnimation(nil)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = DedupeAnalyzer.analyze(
                directory: dir,
                recursive: recursive,
                visualSimilarityThreshold: threshold
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.isScanning = false
                self.hasCompletedScan = true
                self.scanSpinner.stopAnimation(nil)
                self.rescanBtn.isEnabled = true
                self.rescanIconBtn.isEnabled = true
                self.groups = found
                self.rebuildDisplayRows()
            }
        }
    }

    private func rebuildDisplayRows(reloadAll: Bool = true) {
        if reloadAll {
            rows.removeAll()
            for (gi, g) in groups.enumerated() {
                rows.append(.header(groupIndex: gi, g))
                for (ii, item) in g.items.enumerated() {
                    rows.append(.item(groupIndex: gi, itemIndex: ii, item))
                }
            }
            table.reloadData()
        }

        emptyStateBox.isHidden = isScanning || !groups.isEmpty
        let trashCount = groups.flatMap(\.items).filter(\.selectedForTrash).count
        let trashBytes = groups.flatMap(\.items).filter(\.selectedForTrash).reduce(0) { $0 + $1.sizeBytes }
        let sizeStr = ByteCountFormatter.string(fromByteCount: trashBytes, countStyle: .file)

        if isEmbedded {
            sendToDiffBtn.isHidden = groups.isEmpty
            sendToDiffBtn.title = trashCount > 0 ? "清理 \(trashCount)" : "清理"
            sendToDiffBtn.isEnabled = trashCount > 0
            if groups.isEmpty {
                statusLabel.stringValue = ""
                statusLabel.isHidden = true
            } else {
                statusLabel.stringValue = trashCount > 0 ? "\(groups.count) 组 · \(sizeStr)" : "\(groups.count) 组"
                statusLabel.isHidden = false
            }
        } else {
            if groups.isEmpty {
                statusLabel.stringValue = "未检测到完全重复或视觉高度相似文件"
            } else {
                statusLabel.stringValue = "共发现 \(groups.count) 组冗余 · 已选 \(trashCount) 项（释放 \(sizeStr)）"
            }
            sendToDiffBtn.isEnabled = trashCount > 0
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        if isEmbedded {
            onRequestClose?()
        } else {
            close()
        }
    }

    @objc private func toggleTrashItem(_ sender: GotooCheckBox) {
        let rIdx = sender.tag
        guard case .item(let gi, let ii, _)? = rows[safe: rIdx],
            groups.indices.contains(gi), groups[gi].items.indices.contains(ii)
        else { return }
        groups[gi].items[ii].selectedForTrash = sender.isChecked
        rows[rIdx] = .item(groupIndex: gi, itemIndex: ii, groups[gi].items[ii])
        table.reloadData(forRowIndexes: IndexSet(integer: rIdx), columnIndexes: IndexSet(integer: 0))
        rebuildDisplayRows(reloadAll: false)
    }

    @objc private func closeWindow() {
        if isEmbedded {
            onRequestClose?()
        } else {
            close()
        }
    }

    @objc private func sendToGhostDiff() {
        let plan = DedupeAnalyzer.buildTrashPlan(from: groups)
        guard !plan.operations.isEmpty else { return }
        if !isEmbedded { close() }
        onProposePlan?(plan)
    }
}

extension DedupeStudioWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[safe: row] {
        case .header: return isEmbedded ? 24 : 26
        case .item, .none: return isEmbedded ? 44 : 54
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        switch rows[safe: row] {
        case .header(_, let group):
            let cell = Reuse.cell(tableView, DedupeHeaderCell.self)
            cell.configure(group: group, theme: theme)
            return cell
        case .item(_, _, let item):
            let cell = Reuse.cell(tableView, DedupeItemCell.self)
            cell.configure(item: item, rowIndex: row, isLastRow: row == rows.count - 1, target: self, action: #selector(toggleTrashItem(_:)), theme: theme)
            return cell
        case .none:
            return nil
        }
    }
}

@MainActor
private final class DedupeHeaderCell: NSTableCellView {
    private let titleLbl = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontMedium(11.5)
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        titleLbl.frame = NSRect(x: 12, y: 3, width: max(80, bounds.width - 24), height: 17)
    }

    func configure(group: DuplicateGroup, theme: ResolvedTheme) {
        titleLbl.stringValue = "\(group.kind.rawValue) · \(group.title)"
        titleLbl.textColor = theme.inkPrimary
        needsLayout = true
    }
}

@MainActor
private final class DedupeItemCell: NSTableCellView {
    private let check = GotooCheckBox(title: "", isChecked: false)
    private let thumbView = NSImageView()
    private let nameLbl = NSTextField(labelWithString: "")
    private let metaLbl = NSTextField(labelWithString: "")
    private let badge = GotooStatusBadge(frame: .zero)
    private let divider = HairlineView(frame: .zero)
    private var currentURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 5
        thumbView.layer?.masksToBounds = true
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        nameLbl.font = DesignTokens.fontBody(12)
        nameLbl.lineBreakMode = .byTruncatingMiddle
        metaLbl.font = DesignTokens.fontSmall(10.5)
        metaLbl.lineBreakMode = .byTruncatingTail
        for v: NSView in [check, thumbView, nameLbl, metaLbl, badge, divider] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let thumbSz = max(30, min(40, h - 10))
        let checkSize = DesignTokens.minPointerTarget
        check.frame = NSRect(x: 9, y: floor((h - checkSize) / 2), width: checkSize, height: checkSize)
        thumbView.frame = NSRect(x: 38, y: floor((h - thumbSz) / 2), width: thumbSz, height: thumbSz)
        let badgeW = max(84, badge.intrinsicContentSize.width)
        badge.frame = NSRect(x: w - 12 - badgeW, y: floor((h - 18) / 2), width: badgeW, height: 18)
        let textX: CGFloat = 38 + thumbSz + 10
        let textW = max(100, badge.frame.minX - textX - 10)
        nameLbl.frame = NSRect(x: textX, y: floor(h * 0.5), width: textW, height: 16)
        metaLbl.frame = NSRect(x: textX, y: 4, width: textW, height: 14)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: 0.5)
    }

    func configure(item: DuplicateGroup.Item, rowIndex: Int, isLastRow: Bool, target: AnyObject?, action: Selector, theme: ResolvedTheme) {
        check.isChecked = item.selectedForTrash
        check.tag = rowIndex
        check.target = target
        check.action = action
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)

        let url = item.url
        currentURL = url
        let entry = FileEntry(url: url, isDirectory: false, fileSize: item.sizeBytes)
        thumbView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 40)
        ThumbnailService.shared.thumbnail(for: entry, size: 80) { [weak self] img in
            guard let self, self.currentURL == url else { return }
            self.thumbView.image = img
        }

        let name = url.lastPathComponent
        if item.selectedForTrash {
            let attr = NSAttributedString(
                string: name,
                attributes: [
                    .font: DesignTokens.fontBody(12),
                    .foregroundColor: theme.inkTertiary,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                ])
            nameLbl.attributedStringValue = attr
            nameLbl.alphaValue = 1.0
        } else {
            nameLbl.attributedStringValue = NSAttributedString(
                string: name,
                attributes: [
                    .font: DesignTokens.fontBody(12),
                    .foregroundColor: theme.inkPrimary,
                ])
            nameLbl.alphaValue = 1.0
        }

        let sizeStr =
            item.sizeBytes < 1000
            ? "\(item.sizeBytes) B"
            : ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)
        let dims = item.pixelWidth > 0 ? " · \(item.pixelWidth)×\(item.pixelHeight)" : ""
        metaLbl.stringValue = "\(sizeStr)\(dims) · \(url.deletingLastPathComponent().lastPathComponent)/"
        metaLbl.textColor = theme.inkTertiary

        if item.isRecommendedKeeper {
            badge.configure(text: "建议保留", tint: theme.success)
        } else if item.selectedForTrash {
            badge.configure(text: "移入废纸篓 · \(Int((item.similarity * 100).rounded()))%", tint: theme.danger)
        } else {
            badge.configure(text: "相似 \(Int((item.similarity * 100).rounded()))%", tint: theme.inkSecondary)
        }
        needsLayout = true
    }
}

@MainActor
private final class AccentFillSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let theme = AppState.shared.resolvedTheme
        let barH: CGFloat = 4
        let barRect = NSRect(x: rect.minX, y: floor(rect.midY - barH * 0.5), width: rect.width, height: barH)
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: 2, yRadius: 2)
        theme.controlPressed.setFill()
        trackPath.fill()

        let span = max(0.0001, maxValue - minValue)
        let ratio = CGFloat(max(0, min(1, (doubleValue - minValue) / span)))
        let fillW = barRect.width * ratio
        if fillW > 1 {
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barH)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2)
            (isEnabled ? theme.accent : theme.inkTertiary).setFill()
            fillPath.fill()
        }
    }
}
