import AppKit
import GotooAI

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

@MainActor
private final class DedupeTableView: GotooAccessibleTableView {
    var onReturnPressed: ((Int) -> Void)?

    override func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        guard selectedRow >= 0 else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if (event.keyCode == 36 || event.keyCode == 76) && modifiers.isEmpty, let onReturnPressed {
            onReturnPressed(selectedRow)
            return true
        }
        return false
    }
}

/// 双层智能去重工作室：支持字节完全一致（SHA-256）+ Apple Vision 视觉近似度聚类与推荐保留，一键送入 Ghost-Diff 安全清理。
@MainActor
public final class DedupeStudioWindowController: NSWindowController, GotooThemeable, TextScaleResponsive {

    public private(set) var targetDirectory: URL
    public let isEmbedded: Bool
    public let rootView = NSView(frame: .zero)
    private let accessoryBar = DedupeAccessoryBarView(frame: .zero)
    public var embeddedHeaderAccessoryView: NSView { accessoryBar }
    public var onProposePlan: ((AIActionPlan) -> Void)?
    public var onRevealURL: ((URL) -> Void)?
    public var onSwitchToActiveDirectory: ((URL) -> Void)?
    public var onRequestClose: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }
    private var groups: [DuplicateGroup] = []
    private var lastScanResult: DedupeScanResult?
    private var rows: [DisplayRow] = []
    private var isScanning = false
    private var hasCompletedScan = false
    private var pendingDirectoryHint: URL?
    private var scanTask: Task<Void, Never>?
    private var scanCancelToken: ToolOperationCancelToken?
    private var scanGeneration: UInt64 = 0

    private var announcementElement: Any { window ?? rootView.window ?? rootView }

    public var isEdgeToEdgeEmbedded: Bool { isEmbedded }
    public var hasPendingDirectoryHint: Bool { pendingDirectoryHint != nil }

    private enum DisplayRow {
        case header(groupIndex: Int, DuplicateGroup)
        case item(groupIndex: Int, itemIndex: Int, DuplicateGroup.Item)
    }

    private let dirPillBtn = GotooPillButton(title: "", symbol: "folder", style: .ghost)
    private let thresholdLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let thresholdSlider = NSSlider(value: 86, minValue: 75, maxValue: 99, target: nil, action: nil)
    private let rescanIconBtn = IconToolButton(
        symbol: "arrow.clockwise",
        tooltip: GotooL10n.text("dedupeStudio.rescan.tooltip", defaultValue: "Rescan Current Folder")
    )
    private let recursiveToggleBtn = GotooPillButton(
        title: "",
        symbol: "folder.badge.gearshape",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("dedupeStudio.recursive.tooltipOff", defaultValue: "Include subfolders: Off"),
        isToggleable: true
    )

    private lazy var scrollView = DualHostWindowChrome.makeBorderlessScrollView(documentView: table)
    private let table = DedupeTableView(frame: .zero)
    private let emptyStateBox: PanelEmptyOverlayView
    private let operationBar = ToolOperationBar(frame: .zero, compact: true)
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let sendToDiffBtn = GotooPillButton(
        title: GotooL10n.text("dedupeStudio.clean", defaultValue: "Clean"),
        symbol: "trash",
        style: .destructivePrimary
    )

    private var dirMaxWidthConstraint: NSLayoutConstraint?
    private var operationBarMinHeightConstraint: NSLayoutConstraint?

    private static let defaultEmptyTitle = GotooL10n.text("dedupeStudio.empty.title", defaultValue: "No Duplicate Files Found")
    private static let defaultEmptySubtitle = GotooL10n.text(
        "dedupeStudio.empty.subtitle",
        defaultValue: "Lower the similarity threshold or enable Subfolders and rescan"
    )

    public init(directory: URL, precomputedGroups: [DuplicateGroup]? = nil, embedded: Bool = true) {
        _ = embedded
        self.targetDirectory = directory
        self.isEmbedded = true
        self.emptyStateBox = PanelEmptyOverlayView(
            symbolName: "checkmark.seal",
            title: Self.defaultEmptyTitle,
            subtitle: Self.defaultEmptySubtitle,
            symbolPointSize: 18,
            iconBoxSize: 22,
            titleFontSize: 11.5
        )
        super.init(window: nil)
        buildUI()
        registerForThemeUpdates()
        if let precomputedGroups {
            loadPrecomputedGroups(precomputedGroups)
        } else {
            runScan()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func formatThresholdTitle(_ val: Int) -> String {
        GotooL10n.format("dedupeStudio.threshold.labelFormat", defaultValue: "Similarity %lld%%", Int64(val))
    }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.configureInitialChrome(
            window: window,
            rootView: rootView,
            isEmbedded: isEmbedded,
            theme: theme
        )

        thresholdLabel.font = DesignTokens.fontMonoDigits(10.5)
        thresholdLabel.textColor = theme.inkSecondary
        thresholdLabel.stringValue = formatThresholdTitle(86)
        thresholdLabel.toolTip = GotooL10n.format(
            "dedupeStudio.threshold.tooltipFormat",
            defaultValue: "Visual similarity threshold: %lld%% (higher is stricter)",
            Int64(86)
        )

        thresholdSlider.cell = GotooThemedSliderCell(trackStyle: .accentFill, knobStyle: .system)
        thresholdSlider.minValue = 75
        thresholdSlider.maxValue = 99
        thresholdSlider.doubleValue = 86
        thresholdSlider.isContinuous = true
        thresholdSlider.trackFillColor = theme.accent
        thresholdSlider.toolTip = GotooL10n.text(
            "dedupeStudio.threshold.sliderTooltip",
            defaultValue: "Adjust similar image matching threshold (higher is stricter)"
        )
        thresholdSlider.target = self
        thresholdSlider.action = #selector(sliderChanged)
        GotooAccessibilityHelpers.associateLabel(thresholdLabel, with: thresholdSlider)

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
        table.onReturnPressed = { [weak self] row in
            self?.revealRow(row)
        }
        table.onSpacePressed = { [weak self] row in
            self?.toggleTrashForRow(row)
        }
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text("dedupeStudio.table.a11y", defaultValue: "Duplicate files and similar images list")
        )

        emptyStateBox.isHidden = true

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .dedupeStudio
        operationBar.announcementElementProvider = { [weak self] in self?.announcementElement }
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveScan()
        }

        statusLabel.font = DesignTokens.fontMonoDigits(10.5)
        statusLabel.textColor = theme.inkTertiary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        buildEmbeddedUI()
        refreshDirPillAppearance()
        applyTheme()
    }

    private func buildEmbeddedUI() {
        dirPillBtn.font = DesignTokens.fontMicro(10.5)
        dirPillBtn.cornerRadius = DesignTokens.radiusControl
        dirPillBtn.horizontalPadding = 6
        dirPillBtn.verticalPadding = 2
        dirPillBtn.symbolPointSize = 9.5
        dirPillBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dirPillBtn.target = self
        dirPillBtn.action = #selector(dirPillClicked)
        dirPillBtn.translatesAutoresizingMaskIntoConstraints = false

        recursiveToggleBtn.font = DesignTokens.fontMicro(10.5)
        recursiveToggleBtn.cornerRadius = DesignTokens.radiusControl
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
        let prefRescanW = rescanIconBtn.widthAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget)
        prefRescanW.priority = .defaultHigh
        let prefRescanH = rescanIconBtn.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget)
        prefRescanH.priority = .defaultHigh
        NSLayoutConstraint.activate([
            rescanIconBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),
            rescanIconBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),
            prefRescanW,
            prefRescanH,
        ])

        sendToDiffBtn.title = GotooL10n.text("dedupeStudio.clean", defaultValue: "Clean")
        sendToDiffBtn.font = DesignTokens.fontMicro(10.5)
        sendToDiffBtn.cornerRadius = DesignTokens.radiusControl
        sendToDiffBtn.horizontalPadding = 7
        sendToDiffBtn.verticalPadding = 2
        sendToDiffBtn.symbolPointSize = 9.5
        sendToDiffBtn.isHidden = true
        sendToDiffBtn.toolTip = GotooL10n.text(
            "dedupeStudio.clean.tooltip",
            defaultValue: "Review checked items in Ghost Diff before moving to Trash"
        )
        sendToDiffBtn.target = self
        sendToDiffBtn.action = #selector(sendToGhostDiff)
        sendToDiffBtn.translatesAutoresizingMaskIntoConstraints = false
        sendToDiffBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget).isActive = true

        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
        operationBar.translatesAutoresizingMaskIntoConstraints = false
        let operationBarMinH = operationBar.heightAnchor.constraint(greaterThanOrEqualToConstant: operationBar.preferredHeight())
        operationBarMinHeightConstraint = operationBarMinH
        operationBarMinH.isActive = true
        let rightStack = NSStackView(views: [operationBar, statusLabel, rescanIconBtn, sendToDiffBtn])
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
            dirPillBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),
            maxDirW,

            thresholdLabel.leadingAnchor.constraint(equalTo: dirPillBtn.trailingAnchor, constant: 6),
            thresholdLabel.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            thresholdLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),

            thresholdSlider.leadingAnchor.constraint(equalTo: thresholdLabel.trailingAnchor, constant: 4),
            thresholdSlider.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            thresholdSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            prefSliderW,

            recursiveToggleBtn.leadingAnchor.constraint(equalTo: thresholdSlider.trailingAnchor, constant: 6),
            recursiveToggleBtn.centerYAnchor.constraint(equalTo: accessoryBar.centerYAnchor),
            recursiveToggleBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),
            recursiveToggleBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),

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

    public func rebuildKeyViewLoop() {
        DualHostWindowChrome.rebuildKeyViewLoop(
            window: window,
            rootView: rootView,
            isEmbedded: isEmbedded,
            onEmbeddedRebuild: onKeyViewLoopNeedsRebuild
        )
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
        if let hint = pendingDirectoryHint {
            dirPillBtn.style = .accent
            dirPillBtn.symbolName = "arrow.triangle.2.circlepath"
            dirPillBtn.title = GotooL10n.format(
                "dedupeStudio.dirPill.switchToFormat",
                defaultValue: "Switch to %@",
                hint.lastPathComponent
            )
            dirPillBtn.toolTip = GotooL10n.format(
                "dedupeStudio.dirPill.switchTooltipFormat",
                defaultValue: "Click to switch dedupe scan folder to %@",
                hint.path
            )
        } else {
            dirPillBtn.style = .ghost
            dirPillBtn.symbolName = "folder"
            dirPillBtn.title = targetDirectory.lastPathComponent
            dirPillBtn.toolTip = GotooL10n.format(
                "dedupeStudio.dirPill.currentTooltipFormat",
                defaultValue: "Current scan folder: %@",
                targetDirectory.path
            )
        }
    }

    public func setDirectory(_ directory: URL, precomputedGroups: [DuplicateGroup]? = nil, rescan: Bool = true) {
        let changed = targetDirectory.standardizedFileURL.path != directory.standardizedFileURL.path
        targetDirectory = directory
        pendingDirectoryHint = nil
        refreshDirPillAppearance()
        if let precomputedGroups {
            loadPrecomputedGroups(precomputedGroups)
        } else if rescan || changed {
            runScan()
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: rootView,
            footerDivider: nil,
            isEmbedded: isEmbedded,
            theme: theme
        )
        thresholdLabel.textColor = theme.inkSecondary
        thresholdSlider.trackFillColor = theme.accent
        thresholdSlider.needsDisplay = true
        statusLabel.textColor = theme.inkTertiary
        operationBar.applyTheme()
        emptyStateBox.applyTheme(theme)
        dirPillBtn.needsDisplay = true
        recursiveToggleBtn.needsDisplay = true
        rescanIconBtn.needsDisplay = true
        sendToDiffBtn.needsDisplay = true
        applyTextScale()
    }

    public func applyTextScale() {
        DesignTokens.refreshFonts(in: accessoryBar)
        operationBar.applyTextScale()
        operationBarMinHeightConstraint?.constant = operationBar.preferredHeight()
        emptyStateBox.applyTextScale()
        accessoryBar.needsLayout = true
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        table.reloadData()
    }

    public func loadPrecomputedGroups(_ precomputed: [DuplicateGroup]) {
        stopActiveScanTask()
        isScanning = false
        hasCompletedScan = true
        rescanIconBtn.isEnabled = true
        rescanIconBtn.isToggledOn = false
        lastScanResult = nil
        groups = precomputed
        rebuildDisplayRows()
    }

    private func markParamsDirty() {
        guard hasCompletedScan && !isScanning else { return }
        rescanIconBtn.isToggledOn = true
        statusLabel.toolTip = nil
        statusLabel.setAccessibleStatus(
            GotooL10n.text("dedupeStudio.status.paramsChanged", defaultValue: "Settings changed"),
            priority: .low,
            channel: .dedupeStudio,
            service: announcementService,
            element: announcementElement
        )
        statusLabel.isHidden = false
    }

    internal func triggerParamsDirtyForTesting() {
        markParamsDirty()
    }

    internal func applyScanResultsForTesting(_ found: [DuplicateGroup]) {
        applyScanResults(found)
    }

    internal func applyScanResultForTesting(_ result: DedupeScanResult) {
        applyScanResult(result)
    }

    internal var groupsForTesting: [DuplicateGroup] { groups }
    internal var tableViewForTesting: NSTableView { table }
    internal var emptyStateBoxForTesting: PanelEmptyOverlayView { emptyStateBox }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var thresholdLabelForTesting: NSTextField { thresholdLabel }
    internal var thresholdSliderForTesting: NSSlider { thresholdSlider }
    internal var dirPillButtonForTesting: GotooPillButton { dirPillBtn }
    internal var recursiveToggleButtonForTesting: GotooPillButton { recursiveToggleBtn }
    internal var rescanIconButtonForTesting: IconToolButton { rescanIconBtn }
    internal var sendToDiffButtonForTesting: GotooPillButton { sendToDiffBtn }

    internal func triggerToggleTrashItemForTesting(rowIndex: Int, isChecked: Bool) {
        let probe = GotooCheckBox(title: "", isChecked: isChecked)
        probe.tag = rowIndex
        toggleTrashItem(probe)
    }

    @objc private func dirPillClicked() {
        guard let hint = pendingDirectoryHint else { return }
        onSwitchToActiveDirectory?(hint)
    }

    private func refreshRecursiveButtonTooltip() {
        recursiveToggleBtn.toolTip =
            recursiveToggleBtn.isToggledOn
            ? GotooL10n.text("dedupeStudio.recursive.tooltipOn", defaultValue: "Include subfolders: On")
            : GotooL10n.text("dedupeStudio.recursive.tooltipOff", defaultValue: "Include subfolders: Off")
    }

    @objc private func recursiveBtnToggled() {
        recursiveToggleBtn.isToggledOn.toggle()
        refreshRecursiveButtonTooltip()
        filterParamsChanged()
    }

    @objc private func sliderChanged() {
        let val = Int(thresholdSlider.doubleValue.rounded())
        thresholdLabel.stringValue = formatThresholdTitle(val)
        thresholdLabel.toolTip = GotooL10n.format(
            "dedupeStudio.threshold.tooltipFormat",
            defaultValue: "Visual similarity threshold: %lld%% (higher is stricter)",
            Int64(val)
        )
        GotooAccessibilityHelpers.associateLabel(thresholdLabel, with: thresholdSlider)
        markParamsDirty()
    }

    @objc private func filterParamsChanged() {
        markParamsDirty()
    }

    @objc private func rescanClicked() {
        runScan()
    }

    private func revealRow(_ row: Int) {
        guard case .item(_, _, let item)? = rows[safe: row] else { return }
        onRevealURL?(item.url)
    }

    @objc private func tableDoubleClicked() {
        revealRow(table.clickedRow)
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var isScanningForTesting: Bool { isScanning }

    private func stopActiveScanTask() {
        scanCancelToken?.cancel()
        scanCancelToken = nil
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        operationBar.stop(hide: true)
    }

    public func cancelActiveScan() {
        let wasScanning = isScanning || scanTask != nil
        stopActiveScanTask()
        guard wasScanning else { return }
        isScanning = false
        rescanIconBtn.isEnabled = true
        rebuildDisplayRows(reloadAll: false, announce: false)
        statusLabel.toolTip = nil
        statusLabel.setAccessibleStatus(
            GotooL10n.text("dedupeStudio.status.scanCancelled", defaultValue: "Scan cancelled"),
            priority: .medium,
            channel: .dedupeStudio,
            service: announcementService,
            element: announcementElement
        )
        statusLabel.isHidden = false
    }

    private func runScan() {
        stopActiveScanTask()
        let dir = targetDirectory
        let recursive = recursiveToggleBtn.isToggledOn
        let threshold = thresholdSlider.doubleValue / 100.0
        let generation = scanGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        scanCancelToken = token

        isScanning = true
        emptyStateBox.isHidden = true
        rescanIconBtn.isToggledOn = false
        rescanIconBtn.isEnabled = false
        sendToDiffBtn.isEnabled = false
        statusLabel.toolTip = nil
        statusLabel.isHidden = true
        operationBar.startIndeterminate(status: GotooL10n.text("dedupeStudio.status.scanning", defaultValue: "Scanning…"))

        scanTask = Task { @MainActor [weak self] in
            let report = await BlockingIOExecutor.run(qos: .userInitiated) {
                DedupeAnalyzer.analyzeWithReport(
                    directory: dir,
                    recursive: recursive,
                    visualSimilarityThreshold: threshold,
                    isCancelled: token.isCancelledClosure,
                    onProgress: { progress in
                        throttler.emit(progress) { snapshot in
                            guard let self, !token.isCancelled, self.scanGeneration == generation else { return }
                            self.operationBar.update(progress: snapshot)
                        }
                    }
                )
            }
            guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
            self.scanTask = nil
            self.scanCancelToken = nil
            self.applyScanResult(report)
        }
    }

    private func applyScanResults(_ found: [DuplicateGroup]) {
        applyScanResult(DedupeScanResult(groups: found))
    }

    private func applyScanResult(_ result: DedupeScanResult) {
        isScanning = false
        hasCompletedScan = true
        operationBar.stop(hide: true)
        rescanIconBtn.isEnabled = true
        lastScanResult = result
        groups = result.groups
        rebuildDisplayRows(announce: true)
    }

    private func partialScanReasons(for result: DedupeScanResult) -> [String] {
        var parts: [String] = []
        if result.fileLimitHit {
            parts.append(
                String(
                    format: GotooL10n.text("dedupeStudio.partialScan.fileLimit", defaultValue: "Reached %d-file limit"),
                    result.maxFiles
                ))
        }
        if result.imageLimitHit {
            parts.append(
                String(
                    format: GotooL10n.text("dedupeStudio.partialScan.imageLimit", defaultValue: "Reached %d-image visual limit"),
                    result.maxImages
                ))
        }
        if result.skippedUnreadableCount > 0 {
            parts.append(
                String(
                    format: GotooL10n.text("dedupeStudio.partialScan.skippedUnreadable", defaultValue: "Skipped %d unreadable path(s)"),
                    result.skippedUnreadableCount
                ))
        }
        return parts
    }

    private func partialScanDetailSummary(for result: DedupeScanResult) -> String {
        let joined = partialScanReasons(for: result).joined(separator: " · ")
        return String(
            format: GotooL10n.text("dedupeStudio.partialScan.detailPrefix", defaultValue: "Partial scan: %@"),
            joined
        )
    }

    private func rebuildDisplayRows(reloadAll: Bool = true, announce: Bool = false) {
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
        let sizeStr = FileSizeFormatter.formatSystem(trashBytes)

        sendToDiffBtn.isHidden = groups.isEmpty
        sendToDiffBtn.title =
            trashCount > 0
            ? GotooL10n.format("dedupeStudio.cleanCountFormat", defaultValue: "Clean %lld", Int64(trashCount))
            : GotooL10n.text("dedupeStudio.clean", defaultValue: "Clean")
        sendToDiffBtn.isEnabled = trashCount > 0
        if groups.isEmpty {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            statusLabel.isHidden = true
            if let readError = lastScanResult?.rootReadError {
                let title = GotooL10n.text("dedupeStudio.empty.readError.title", defaultValue: "Unable to Scan Folder")
                let subtitle = String(
                    format: GotooL10n.text(
                        "dedupeStudio.empty.readError.subtitle",
                        defaultValue: "%@ — Check folder permissions and rescan"
                    ),
                    readError
                )
                emptyStateBox.configure(symbolName: "exclamationmark.triangle", title: title, subtitle: subtitle)
                if announce {
                    announcementService.announce(
                        title,
                        priority: .high,
                        channel: .dedupeStudio,
                        element: announcementElement
                    )
                }
            } else if let scan = lastScanResult, scan.isPartialScan {
                let title = GotooL10n.text("dedupeStudio.empty.partialScan.title", defaultValue: "No Duplicates Found in Partial Scan")
                let subtitle = partialScanDetailSummary(for: scan)
                emptyStateBox.configure(symbolName: "exclamationmark.circle", title: title, subtitle: subtitle)
                if announce {
                    announcementService.announce(
                        title,
                        priority: .medium,
                        channel: .dedupeStudio,
                        element: announcementElement
                    )
                }
            } else {
                emptyStateBox.configure(
                    symbolName: "checkmark.seal",
                    title: Self.defaultEmptyTitle,
                    subtitle: Self.defaultEmptySubtitle
                )
                if announce {
                    announcementService.announce(
                        Self.defaultEmptyTitle,
                        priority: .medium,
                        channel: .dedupeStudio,
                        element: announcementElement
                    )
                }
            }
        } else {
            let baseSummary =
                trashCount > 0
                ? GotooL10n.format(
                    "dedupeStudio.summary.groupsWithSizeFormat",
                    defaultValue: "%lld groups · %@",
                    Int64(groups.count),
                    sizeStr
                )
                : GotooL10n.format("dedupeStudio.summary.groupsFormat", defaultValue: "%lld groups", Int64(groups.count))
            let summaryText: String
            if let scan = lastScanResult, scan.isPartialScan {
                let cue = GotooL10n.text("dedupeStudio.status.partialScanCue", defaultValue: "Partial scan")
                summaryText = "\(baseSummary) · \(cue)"
                statusLabel.toolTip = partialScanDetailSummary(for: scan)
            } else {
                summaryText = baseSummary
                statusLabel.toolTip = nil
            }
            statusLabel.setAccessibleStatus(
                summaryText,
                priority: .medium,
                channel: .dedupeStudio,
                service: announcementService,
                element: announcementElement,
                announce: announce
            )
            statusLabel.isHidden = false
        }
    }

    public func windowWillClose(_ notification: Notification) {
        cancelActiveScan()
        announcementService.cancelPending(for: .dedupeStudio)
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelActiveScan()
        announcementService.cancelPending(for: .dedupeStudio)
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    private func reloadGroupRows(groupIndex: Int) {
        guard groups.indices.contains(groupIndex) else { return }
        var indexes = IndexSet()
        for idx in rows.indices {
            if case .item(let gi, let ii, _) = rows[idx], gi == groupIndex, groups[gi].items.indices.contains(ii) {
                rows[idx] = .item(groupIndex: gi, itemIndex: ii, groups[gi].items[ii])
                indexes.insert(idx)
            }
        }
        if !indexes.isEmpty {
            table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
        }
    }

    private func setTrashSelection(_ wantsTrash: Bool, forRow rowIndex: Int, checkbox: GotooCheckBox? = nil) {
        guard case .item(let gi, let ii, _)? = rows[safe: rowIndex],
            groups.indices.contains(gi), groups[gi].items.indices.contains(ii)
        else { return }
        if wantsTrash {
            let remainingKeptCount = groups[gi].items.enumerated().filter { idx, item in
                idx != ii && !item.selectedForTrash
            }.count
            if remainingKeptCount == 0 {
                checkbox?.isChecked = false
                groups[gi].items[ii].selectedForTrash = false
                let guardMessage = GotooL10n.text(
                    "dedupeStudio.guard.keepAtLeastOne",
                    defaultValue: "Each duplicate group must keep at least one copy"
                )
                statusLabel.setAccessibleStatus(
                    guardMessage,
                    priority: .medium,
                    channel: .dedupeStudio,
                    service: announcementService,
                    element: announcementElement,
                    announce: true
                )
                statusLabel.toolTip = guardMessage
                statusLabel.isHidden = false
                reloadGroupRows(groupIndex: gi)
                return
            }
        }
        groups[gi].items[ii].selectedForTrash = wantsTrash
        reloadGroupRows(groupIndex: gi)
        rebuildDisplayRows(reloadAll: false)
    }

    private func toggleTrashForRow(_ row: Int) {
        guard case .item(let gi, let ii, _)? = rows[safe: row],
            groups.indices.contains(gi), groups[gi].items.indices.contains(ii)
        else { return }
        setTrashSelection(!groups[gi].items[ii].selectedForTrash, forRow: row)
    }

    @objc private func toggleTrashItem(_ sender: GotooCheckBox) {
        setTrashSelection(sender.isChecked, forRow: sender.tag, checkbox: sender)
    }

    @objc private func closeWindow() {
        cancelActiveScan()
        announcementService.cancelPending(for: .dedupeStudio)
        DualHostWindowChrome.performClose(for: self, isEmbedded: isEmbedded, onRequestClose: onRequestClose)
    }

    @objc private func sendToGhostDiff() {
        let plan = DedupeAnalyzer.buildTrashPlan(from: groups)
        guard !plan.operations.isEmpty else { return }
        onProposePlan?(plan)
    }
}

extension DedupeStudioWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[safe: row] {
        case .header: return DesignTokens.scaledRowHeight(24)
        case .item, .none: return DesignTokens.scaledRowHeight(44)
        }
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item? = rows[safe: row] {
            return true
        }
        return false
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        switch rows[safe: row] {
        case .header(_, let group):
            let cell = Reuse.cell(tableView, DedupeHeaderCell.self)
            cell.configure(group: group, theme: theme)
            return cell
        case .item(let gi, _, let item):
            let cell = Reuse.cell(tableView, DedupeItemCell.self)
            let keptCount = groups.indices.contains(gi) ? groups[gi].items.filter { !$0.selectedForTrash }.count : 0
            let isSoleKeeper = !item.selectedForTrash && keptCount <= 1
            cell.configure(
                item: item,
                isSoleKeeper: isSoleKeeper,
                rowIndex: row,
                isLastRow: row == rows.count - 1,
                target: self,
                action: #selector(toggleTrashItem(_:)),
                theme: theme
            )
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
        let lblH = min(bounds.height, max(17, ceil(titleLbl.intrinsicContentSize.height)))
        titleLbl.frame = NSRect(x: 12, y: floor((bounds.height - lblH) / 2), width: max(80, bounds.width - 24), height: lblH)
    }

    func configure(group: DuplicateGroup, theme: ResolvedTheme) {
        titleLbl.font = DesignTokens.fontMedium(11.5)
        titleLbl.stringValue = "\(group.kind.localizedTitle) · \(group.title)"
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
        thumbView.layer?.cornerRadius = DesignTokens.radiusControl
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
        let badgeSize = badge.intrinsicContentSize
        let badgeW = max(84, badgeSize.width)
        let badgeH = badgeSize.height
        badge.frame = NSRect(x: w - 12 - badgeW, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let textX: CGFloat = 38 + thumbSz + 10
        let textW = max(100, badge.frame.minX - textX - 10)
        let nameH = max(16, ceil(nameLbl.intrinsicContentSize.height))
        let metaH = max(14, ceil(metaLbl.intrinsicContentSize.height))
        let gap: CGFloat = 2
        let totalTextH = nameH + gap + metaH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        metaLbl.frame = NSRect(x: textX, y: bottomY, width: textW, height: metaH)
        nameLbl.frame = NSRect(x: textX, y: bottomY + metaH + gap, width: textW, height: nameH)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: 0.5)
    }

    func configure(
        item: DuplicateGroup.Item,
        isSoleKeeper: Bool,
        rowIndex: Int,
        isLastRow: Bool,
        target: AnyObject?,
        action: Selector,
        theme: ResolvedTheme
    ) {
        let url = item.url
        let name = url.lastPathComponent
        check.isChecked = item.selectedForTrash
        check.isEnabled = !isSoleKeeper
        check.tag = rowIndex
        check.target = target
        check.action = action
        if isSoleKeeper {
            check.toolTip = GotooL10n.text(
                "dedupeStudio.checkbox.soleKeeperTooltip",
                defaultValue: "At least one copy must be kept in each group"
            )
            check.setAccessibilityLabel(
                String(
                    format: GotooL10n.text("dedupeStudio.checkbox.a11y.soleKeeper", defaultValue: "Keep %@ (last remaining copy)"),
                    name
                ))
        } else {
            check.toolTip =
                item.selectedForTrash
                ? GotooL10n.text("dedupeStudio.checkbox.uncheckToKeepTooltip", defaultValue: "Uncheck to keep this copy")
                : GotooL10n.text("dedupeStudio.checkbox.checkToTrashTooltip", defaultValue: "Check to move this copy to Trash")
            check.setAccessibilityLabel(
                String(
                    format: GotooL10n.text("dedupeStudio.checkbox.a11y.trash", defaultValue: "Move %@ to Trash"),
                    name
                ))
        }
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)

        currentURL = url
        let entry = FileEntry(url: url, isDirectory: false, fileSize: item.sizeBytes)
        thumbView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 40)
        ThumbnailService.shared.thumbnail(for: entry, size: 80) { [weak self] img in
            guard let self, self.currentURL == url else { return }
            self.thumbView.image = img
        }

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

        let sizeStr = FileSizeFormatter.formatCompact(item.sizeBytes)
        let dims = item.pixelWidth > 0 ? " · \(item.pixelWidth)×\(item.pixelHeight)" : ""
        metaLbl.font = DesignTokens.fontSmall(10.5)
        metaLbl.stringValue = "\(sizeStr)\(dims) · \(url.deletingLastPathComponent().lastPathComponent)/"
        metaLbl.textColor = theme.inkTertiary

        if item.selectedForTrash {
            badge.configure(
                text: GotooL10n.format(
                    "dedupeStudio.badge.moveToTrashSimilarityFormat",
                    defaultValue: "Trash · %lld%%",
                    Int64(Int((item.similarity * 100).rounded()))
                ),
                tint: theme.danger
            )
        } else if item.isRecommendedKeeper {
            badge.configure(
                text: GotooL10n.text("dedupeStudio.badge.recommendedKeep", defaultValue: "Recommended"),
                tint: theme.success
            )
        } else if isSoleKeeper {
            badge.configure(
                text: GotooL10n.text("dedupeStudio.badge.soleKeeper", defaultValue: "Kept (Last Copy)"),
                tint: theme.success
            )
        } else {
            badge.configure(
                text: GotooL10n.format(
                    "dedupeStudio.badge.similarFormat",
                    defaultValue: "Similar %lld%%",
                    Int64(Int((item.similarity * 100).rounded()))
                ),
                tint: theme.inkSecondary
            )
        }
        needsLayout = true
    }
}
