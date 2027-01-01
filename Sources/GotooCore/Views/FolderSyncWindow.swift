import AppKit
import GotooAI

/// 文件夹同步工作室窗口（单向镜像更新 / 双向合并同步，预览差异并支持逐行勾选与操作覆写）。
@MainActor
public final class FolderSyncWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    @MainActor
    private final class EndpointPickBox: NSObject {
        let apply: @MainActor () -> Void
        init(_ apply: @escaping @MainActor () -> Void) {
            self.apply = apply
        }
    }

    private var activeScanToken: ToolOperationCancelToken?
    private var activeExecuteToken: ToolOperationCancelToken?
    private var activeDiffToken: ToolOperationCancelToken?
    private var activeScanTask: Task<Void, Never>?
    private var activeExecuteTask: Task<Void, Never>?
    private var activeDiffTask: Task<Void, Never>?
    private var diffStagingDirectory: URL?
    private var activeDiffWindows: [FileDiffWindowController] = []
    public var currentFileDiffWindowForTesting: FileDiffWindowController? { activeDiffWindows.last }
    private var scanGeneration: UInt64 = 0
    private var executeGeneration: UInt64 = 0

    public struct SaveSyncPresetConfiguration: Sendable, Equatable {
        public var name: String
        public var showInSidebar: Bool
        public var schedule: SyncletSchedule
        public var allowUnattendedRemoteDelete: Bool

        public init(
            name: String,
            showInSidebar: Bool = true,
            schedule: SyncletSchedule = .manual,
            allowUnattendedRemoteDelete: Bool = false
        ) {
            self.name = name
            self.showInSidebar = showInSidebar
            self.schedule = schedule
            self.allowUnattendedRemoteDelete = allowUnattendedRemoteDelete
        }
    }

    public static var savePresetPromptHandlerForTesting: ((SaveSyncPresetConfiguration) -> SaveSyncPresetConfiguration?)?

    public var onSyncCompleted: ((FolderSyncExecutionResult) -> Void)?
    public var onPresetsChanged: (() -> Void)?
    public var onOpenDiffToolSettings: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }
    public var appState: AppState = .shared
    public var transientServerResolver: ((UUID) -> ServerConnectionConfig?)?
    public var presetFileURL: URL = SyncPresetStore.defaultFileURL {
        didSet {
            reloadPresets()
        }
    }

    private var leftEndpoint: any SyncEndpoint
    private var rightEndpoint: any SyncEndpoint
    private var lastPlan: FolderSyncPlan?
    private var items: [FolderSyncItem] = []
    private var presets: [SyncPreset] = []
    private var lastErrors: [String] = []
    private var failedItemsForRetry: [FolderSyncItem] = []
    private var isErrorDrawerOpen = false
    private var isBusy = false
    private var mode: FolderSyncMode = .updateRight
    private var includeHidden = false
    private var deleteExtraneous = false
    private var compareContentByHash = false
    private var useGlobalSkipRules = true
    private var excludePatterns: [String] = [".DS_Store", "*.tmp"]

    public var lastExecutionSummaryText: String { summaryLabel.stringValue }
    public var lastExecutionErrors: [String] { lastErrors }
    public var isErrorDrawerExpanded: Bool { isErrorDrawerOpen }
    public var isCancelSyncButtonHidden: Bool { operationBar.isHidden || operationBar.cancelButton.isHidden }
    public var isProgressBarHidden: Bool { operationBar.isHidden || operationBar.progressIndicator.isHidden }
    public var isSyncOperationActive: Bool { isBusy }
    var retryFailedItemPathsForTesting: [String] { failedItemsForRetry.map(\.relativePath) }

    private let headerCard = GotooCardView(frame: .zero)
    private let listCard = GotooCardView(frame: .zero)

    private let presetLabel = NSTextField(labelWithString: GotooL10n.text("folderSync.preset.label", defaultValue: "Preset:"))
    private let presetPopUp = GotooPopUpButton(frame: .zero)
    private let savePresetBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.preset.save", defaultValue: "Save Preset"),
        symbol: "square.and.arrow.down",
        style: .neutral
    )
    private let deletePresetBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.preset.delete", defaultValue: "Delete Preset"),
        symbol: "trash",
        style: .neutral
    )

    private let leftPathLabel = NSTextField(labelWithString: "")
    private let chooseLeftBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.endpoint.chooseLeft", defaultValue: "Choose Left ▾"),
        symbol: "folder",
        style: .neutral
    )
    private let swapBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.endpoint.swap", defaultValue: "⇄ Swap"),
        style: .neutral
    )
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let chooseRightBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.endpoint.chooseRight", defaultValue: "Choose Right ▾"),
        symbol: "folder",
        style: .neutral
    )

    private let modeSeg = GotooSegmentedPill(titles: FolderSyncMode.allCases.map(\.localizedTitle))
    private let hiddenSwitch = GotooToggleSwitch(isOn: false)
    private let hiddenLabel = NSTextField(
        labelWithString: GotooL10n.text("folderSync.option.includeHidden", defaultValue: "Include Hidden Files")
    )
    private let deleteSwitch = GotooToggleSwitch(isOn: false)
    private let deleteLabel = NSTextField(
        labelWithString: GotooL10n.text("folderSync.option.deleteExtraneous", defaultValue: "Delete Extraneous")
    )
    private let compareContentSwitch = GotooToggleSwitch(isOn: false)
    private let compareContentLabel = NSTextField(
        labelWithString: GotooL10n.text("folderSync.option.compareContent", defaultValue: "Compare Content (SHA-256)")
    )
    private let globalSkipSwitch = GotooToggleSwitch(isOn: true)
    private let globalSkipLabel = NSTextField(
        labelWithString: GotooL10n.text("folderSync.option.useGlobalSkipRules", defaultValue: "Global Skip Rules")
    )
    private let excludeLabel = NSTextField(labelWithString: GotooL10n.text("folderSync.option.exclude", defaultValue: "Ignore:"))
    private let excludeField = GotooCapsuleTextField(frame: .zero)
    private let rescanBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.action.rescan", defaultValue: "Rescan"),
        symbol: "arrow.clockwise",
        style: .neutral
    )

    private let tableView = GotooAccessibleTableView(frame: .zero)
    private let errorDrawerToggleBtn = GotooPillButton(
        title: String(format: GotooL10n.text("folderSync.errors.toggleTitleFormat", defaultValue: "Error Details (%d)"), 0),
        symbol: "exclamationmark.triangle.fill",
        style: .ghost,
        isToggleable: true
    )
    private let errorDrawerCard = GotooCardView(frame: .zero)
    private let errorTextView = NSTextView(frame: .zero)
    private let copyErrorLogBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.errors.copyLog", defaultValue: "Copy Log"),
        symbol: "doc.on.doc",
        style: .neutral
    )
    private let retryFailedBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.errors.retryFailed", defaultValue: "Retry Failed"),
        symbol: "arrow.clockwise",
        style: .accent
    )
    private var errorDrawerHeightConstraint: NSLayoutConstraint?
    private let footerDivider = HairlineView(frame: .zero)
    private let operationBar = ToolOperationBar(frame: .zero)
    private let summaryLabel = NSTextField(
        labelWithString: GotooL10n.text("folderSync.status.initial", defaultValue: "Select left and right folders to scan differences")
    )
    private let selectAllBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.action.selectAll", defaultValue: "Select All"),
        style: .neutral
    )
    private let deselectAllBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.action.deselectAll", defaultValue: "Deselect All"),
        style: .neutral
    )
    private let closeBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.action.close", defaultValue: "Close"),
        style: .neutral
    )
    private let executeBtn = GotooPillButton(
        title: GotooL10n.text("folderSync.action.execute", defaultValue: "Sync Now"),
        symbol: "arrow.triangle.2.circlepath",
        style: .accent
    )

    public convenience init(leftURL: URL, rightURL: URL) {
        self.init(
            leftEndpoint: LocalSyncEndpoint(rootURL: leftURL.standardizedFileURL),
            rightEndpoint: LocalSyncEndpoint(rootURL: rightURL.standardizedFileURL)
        )
    }

    public init(leftEndpoint: any SyncEndpoint, rightEndpoint: any SyncEndpoint) {
        self.leftEndpoint = leftEndpoint
        self.rightEndpoint = rightEndpoint
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = GotooL10n.text("folderSync.windowTitle", defaultValue: "Folder Sync Studio")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        super.init(window: window)
        window.delegate = self
        buildUI()
        reloadPresets()
        registerForThemeUpdates()
        applyTheme()
        rescan()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func rescan(preservingSummary: String? = nil) {
        activeScanToken?.cancel()
        activeScanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        let token = ToolOperationCancelToken()
        activeScanToken = token

        updatePathLabels()
        let rawPatterns = excludeField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        excludePatterns = rawPatterns
        let options = FolderSyncOptions(
            mode: mode,
            includeHidden: includeHidden,
            deleteExtraneous: (mode == .twoWay) ? false : deleteExtraneous,
            excludePatterns: excludePatterns,
            compareContentByHash: compareContentByHash,
            useGlobalSkipRules: useGlobalSkipRules
        )
        let left = leftEndpoint
        let right = rightEndpoint
        let scanningText = GotooL10n.text("folderSync.status.scanning", defaultValue: "Scanning folder differences…")
        if let preservingSummary {
            summaryLabel.stringValue = preservingSummary
        } else {
            summaryLabel.setAccessibleStatus(
                scanningText,
                priority: .low,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
        }
        setProgressUI(active: true, lockEndpoints: false)
        executeBtn.isEnabled = false
        operationBar.startIndeterminate(status: scanningText, announce: preservingSummary == nil)

        activeScanTask = Task { @MainActor [weak self] in
            do {
                let plan = try await FolderSyncService.scanPlan(
                    left: left,
                    right: right,
                    options: options,
                    isCancelled: token.isCancelledClosure
                )
                guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
                self.activeScanTask = nil
                self.activeScanToken = nil
                self.lastPlan = plan
                self.items = plan.items
                self.setProgressUI(active: false)
                self.tableView.reloadData()
                self.updateSummary(preservingSummary: preservingSummary, announce: preservingSummary == nil)
            } catch {
                guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
                self.activeScanTask = nil
                self.activeScanToken = nil
                self.lastPlan = nil
                self.setProgressUI(active: false)
                let msg = UserFacingErrorMapper.map(
                    error,
                    action: GotooL10n.text("folderSync.error.scanAction", defaultValue: "Scan folders")
                ).inlineSummary
                self.items = []
                self.tableView.reloadData()
                self.summaryLabel.setAccessibleStatus(
                    preservingSummary ?? msg,
                    priority: .high,
                    channel: .folderSync,
                    service: self.announcementService,
                    element: self.window,
                    announcementMessage: msg
                )
                self.applyErrorDrawer(errors: [msg], failedItems: [], autoExpand: true)
            }
        }
    }

    public func cancelActiveOperation() {
        if activeExecuteTask != nil || activeExecuteToken != nil {
            activeExecuteToken?.cancel()
            activeExecuteTask?.cancel()
            summaryLabel.setAccessibleStatus(
                GotooL10n.text("folderSync.status.cancelling", defaultValue: "Cancelling sync…"),
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return
        }
        if activeScanTask != nil || activeScanToken != nil {
            activeScanToken?.cancel()
            activeScanToken = nil
            activeScanTask?.cancel()
            activeScanTask = nil
            scanGeneration &+= 1
            setProgressUI(active: false)
            let activeCount = items.filter { $0.isIncluded && $0.action != .skip }.count
            executeBtn.isEnabled = activeCount > 0
            summaryLabel.setAccessibleStatus(
                GotooL10n.text("folderSync.status.scanCancelled", defaultValue: "Scan cancelled"),
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
        }
    }

    internal struct FolderSyncRowInspectionForTesting {
        let cell: NSView
        let conformsToTextScaleResponsive: Bool
        let toggle: GotooCheckBox
        let pathLabel: NSTextField
        let metaLabel: NSTextField
        let compareButton: GotooPillButton
        let actionPopUp: GotooPopUpButton
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var hasActiveScanForTesting: Bool { activeScanTask != nil }
    internal var hiddenSwitchForTesting: GotooToggleSwitch { hiddenSwitch }
    internal var hiddenLabelForTesting: NSTextField { hiddenLabel }
    internal var deleteSwitchForTesting: GotooToggleSwitch { deleteSwitch }
    internal var deleteLabelForTesting: NSTextField { deleteLabel }
    internal var compareContentSwitchForTesting: GotooToggleSwitch { compareContentSwitch }
    internal var compareContentLabelForTesting: NSTextField { compareContentLabel }
    internal var excludeFieldForTesting: GotooCapsuleTextField { excludeField }
    internal var rescanButtonForTesting: GotooPillButton { rescanBtn }
    internal var errorDrawerToggleButtonForTesting: GotooPillButton { errorDrawerToggleBtn }
    internal var retryFailedButtonForTesting: GotooPillButton { retryFailedBtn }
    internal var copyErrorLogButtonForTesting: GotooPillButton { copyErrorLogBtn }
    internal var selectAllButtonForTesting: GotooPillButton { selectAllBtn }
    internal var deselectAllButtonForTesting: GotooPillButton { deselectAllBtn }
    internal var closeButtonForTesting: GotooPillButton { closeBtn }
    internal var executeButtonForTesting: GotooPillButton { executeBtn }
    internal var tableViewForTesting: NSTableView { tableView }
    internal var errorDrawerHeightForTesting: CGFloat { errorDrawerHeightConstraint?.constant ?? 0 }

    internal func toggleErrorDrawerForTesting() {
        toggleErrorDrawer()
    }

    internal func selectModeForTesting(_ newMode: FolderSyncMode) {
        if let idx = FolderSyncMode.allCases.firstIndex(of: newMode) {
            modeSeg.selectedIndex = idx
            modeSeg.onSelect?(idx)
        }
    }

    internal func inspectRowForTesting(
        at row: Int,
        width: CGFloat = 800,
        height: CGFloat? = nil
    ) -> FolderSyncRowInspectionForTesting? {
        guard let cell = tableView(tableView, viewFor: nil, row: row) as? FolderSyncRowCell else {
            return nil
        }
        cell.frame = NSRect(x: 0, y: 0, width: width, height: height ?? tableView.rowHeight)
        cell.layoutSubtreeIfNeeded()
        return FolderSyncRowInspectionForTesting(
            cell: cell,
            conformsToTextScaleResponsive: (cell as NSView) is any TextScaleResponsive,
            toggle: cell.toggleForTesting,
            pathLabel: cell.pathLabelForTesting,
            metaLabel: cell.metaLabelForTesting,
            compareButton: cell.compareButtonForTesting,
            actionPopUp: cell.actionPopUpForTesting
        )
    }

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = [headerCard]
        if !errorDrawerToggleBtn.isHidden, errorDrawerToggleBtn.superview != nil {
            roots.append(errorDrawerToggleBtn)
        }
        roots.append(contentsOf: [selectAllBtn, deselectAllBtn, listCard])
        if !errorDrawerCard.isHidden, errorDrawerCard.superview != nil {
            roots.append(errorDrawerCard)
        }
        if !operationBar.isHidden, operationBar.superview != nil {
            roots.append(operationBar)
        }
        roots.append(contentsOf: [closeBtn, executeBtn])
        return roots.filter { !$0.isHidden && $0.superview != nil }
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .folderSync)
        activeScanToken?.cancel()
        activeScanToken = nil
        activeExecuteToken?.cancel()
        activeExecuteToken = nil
        activeScanTask?.cancel()
        activeScanTask = nil
        activeExecuteTask?.cancel()
        activeExecuteTask = nil
        activeDiffToken?.cancel()
        activeDiffToken = nil
        activeDiffTask?.cancel()
        activeDiffTask = nil
        cleanupDiffStagingDirectory()
        scanGeneration &+= 1
        executeGeneration &+= 1
        operationBar.stop(hide: true)
    }

    private func cleanupDiffStagingDirectory() {
        guard let dir = diffStagingDirectory else { return }
        diffStagingDirectory = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private var presetPopHeightConstraint: NSLayoutConstraint?
    private var savePresetHeightConstraint: NSLayoutConstraint?
    private var deletePresetHeightConstraint: NSLayoutConstraint?
    private var chooseLeftHeightConstraint: NSLayoutConstraint?
    private var swapHeightConstraint: NSLayoutConstraint?
    private var chooseRightHeightConstraint: NSLayoutConstraint?
    private var excludeFieldHeightConstraint: NSLayoutConstraint?
    private var rescanHeightConstraint: NSLayoutConstraint?
    private var errorDrawerToggleHeightConstraint: NSLayoutConstraint?
    private var selectAllHeightConstraint: NSLayoutConstraint?
    private var deselectAllHeightConstraint: NSLayoutConstraint?
    private var retryFailedHeightConstraint: NSLayoutConstraint?
    private var copyErrorLogHeightConstraint: NSLayoutConstraint?
    private var closeHeightConstraint: NSLayoutConstraint?
    private var executeHeightConstraint: NSLayoutConstraint?
    private var operationBarHeightConstraint: NSLayoutConstraint?

    public func applyTextScale() {
        let controlH = DesignTokens.scaledDimension(26)
        let footerControlH = DesignTokens.scaledDimension(28)
        presetPopHeightConstraint?.constant = controlH
        savePresetHeightConstraint?.constant = controlH
        deletePresetHeightConstraint?.constant = controlH
        chooseLeftHeightConstraint?.constant = controlH
        swapHeightConstraint?.constant = controlH
        chooseRightHeightConstraint?.constant = controlH
        excludeFieldHeightConstraint?.constant = controlH
        rescanHeightConstraint?.constant = controlH
        errorDrawerToggleHeightConstraint?.constant = controlH
        selectAllHeightConstraint?.constant = controlH
        deselectAllHeightConstraint?.constant = controlH
        retryFailedHeightConstraint?.constant = controlH
        copyErrorLogHeightConstraint?.constant = controlH
        closeHeightConstraint?.constant = footerControlH
        executeHeightConstraint?.constant = footerControlH
        operationBar.applyTextScale()
        operationBarHeightConstraint?.constant = operationBar.preferredHeight()
        if isErrorDrawerOpen {
            errorDrawerHeightConstraint?.constant = DesignTokens.scaledDimension(124)
        }
        if let contentView = window?.contentView {
            DesignTokens.refreshFonts(in: contentView)
        }
        tableView.rowHeight = DesignTokens.scaledRowHeight(46)
        if tableView.numberOfRows > 0 {
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
        window?.contentView?.needsLayout = true
        tableView.reloadData()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        presetLabel.textColor = theme.inkSecondary
        leftPathLabel.textColor = theme.inkPrimary
        rightPathLabel.textColor = theme.inkPrimary
        hiddenLabel.textColor = theme.inkSecondary
        deleteLabel.textColor = (mode == .twoWay) ? theme.inkTertiary : theme.inkSecondary
        compareContentLabel.textColor = theme.inkSecondary
        globalSkipLabel.textColor = theme.inkSecondary
        excludeLabel.textColor = theme.inkSecondary
        summaryLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        excludeField.applyTheme()
        operationBar.applyTheme()
        headerCard.needsDisplay = true
        listCard.needsDisplay = true
        for view: NSView in [
            presetPopUp, savePresetBtn, deletePresetBtn,
            chooseLeftBtn, swapBtn, chooseRightBtn, modeSeg, hiddenSwitch, deleteSwitch, compareContentSwitch, globalSkipSwitch,
            rescanBtn, selectAllBtn, deselectAllBtn, closeBtn, executeBtn,
        ] {
            view.needsDisplay = true
        }
        modeSeg.applyTheme()
        applyTextScale()
    }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.windowBackground.cgColor

        presetLabel.font = DesignTokens.fontSmall(11.5)
        presetLabel.textColor = theme.inkSecondary
        presetLabel.setContentHuggingPriority(.required, for: .horizontal)

        presetPopUp.setAccessibilityLabel(GotooL10n.text("folderSync.preset.a11y", defaultValue: "Sync Presets"))
        presetPopUp.onSelect = { [weak self] idx, _ in
            guard let self, let preset = self.presets[safe: idx] else { return }
            _ = self.applyPreset(preset)
        }
        GotooAccessibilityHelpers.associateLabel(presetLabel, with: presetPopUp)

        savePresetBtn.controlSize = .small
        savePresetBtn.setContentHuggingPriority(.required, for: .horizontal)
        savePresetBtn.setAccessibilityLabel(GotooL10n.text("folderSync.preset.saveA11y", defaultValue: "Save current sync preset"))
        savePresetBtn.target = self
        savePresetBtn.action = #selector(savePresetClicked)

        deletePresetBtn.controlSize = .small
        deletePresetBtn.setContentHuggingPriority(.required, for: .horizontal)
        deletePresetBtn.setAccessibilityLabel(GotooL10n.text("folderSync.preset.deleteA11y", defaultValue: "Delete selected sync preset"))
        deletePresetBtn.target = self
        deletePresetBtn.action = #selector(deletePresetClicked)

        leftPathLabel.font = DesignTokens.fontMonoDigits(11.5)
        leftPathLabel.textColor = theme.inkPrimary
        leftPathLabel.lineBreakMode = .byTruncatingMiddle
        leftPathLabel.usesSingleLineMode = true
        leftPathLabel.cell?.truncatesLastVisibleLine = true
        leftPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        leftPathLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        rightPathLabel.font = DesignTokens.fontMonoDigits(11.5)
        rightPathLabel.textColor = theme.inkPrimary
        rightPathLabel.lineBreakMode = .byTruncatingMiddle
        rightPathLabel.usesSingleLineMode = true
        rightPathLabel.cell?.truncatesLastVisibleLine = true
        rightPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightPathLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        chooseLeftBtn.controlSize = .small
        chooseLeftBtn.setContentHuggingPriority(.required, for: .horizontal)
        chooseLeftBtn.target = self
        chooseLeftBtn.action = #selector(pickLeftFolder)

        swapBtn.controlSize = .small
        swapBtn.setContentHuggingPriority(.required, for: .horizontal)
        swapBtn.target = self
        swapBtn.action = #selector(swapFolders)

        chooseRightBtn.controlSize = .small
        chooseRightBtn.setContentHuggingPriority(.required, for: .horizontal)
        chooseRightBtn.target = self
        chooseRightBtn.action = #selector(pickRightFolder)

        modeSeg.selectedIndex = 0
        modeSeg.setContentHuggingPriority(.required, for: .horizontal)
        modeSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        modeSeg.onSelect = { [weak self] idx in
            guard let self, let picked = FolderSyncMode.allCases[safe: idx] else { return }
            self.mode = picked
            self.deleteSwitch.isEnabled = (picked != .twoWay)
            self.deleteLabel.textColor = (picked == .twoWay) ? AppState.shared.resolvedTheme.inkTertiary : AppState.shared.resolvedTheme.inkSecondary
            self.rebuildKeyViewLoop()
            self.rescan()
        }

        hiddenLabel.font = DesignTokens.fontSmall(11.5)
        hiddenLabel.textColor = theme.inkSecondary
        hiddenLabel.setContentHuggingPriority(.required, for: .horizontal)
        hiddenSwitch.onToggle = { [weak self] on in
            self?.includeHidden = on
            self?.rescan()
        }
        GotooAccessibilityHelpers.associateLabel(hiddenLabel, with: hiddenSwitch)

        deleteLabel.font = DesignTokens.fontSmall(11.5)
        deleteLabel.textColor = theme.inkSecondary
        deleteLabel.setContentHuggingPriority(.required, for: .horizontal)
        deleteSwitch.onToggle = { [weak self] on in
            self?.deleteExtraneous = on
            self?.rescan()
        }
        GotooAccessibilityHelpers.associateLabel(deleteLabel, with: deleteSwitch)

        compareContentLabel.font = DesignTokens.fontSmall(11.5)
        compareContentLabel.textColor = theme.inkSecondary
        compareContentLabel.setContentHuggingPriority(.required, for: .horizontal)
        compareContentSwitch.toolTip = GotooL10n.text(
            "folderSync.option.compareContentTooltip",
            defaultValue: "Compare equal-size files by SHA-256 digest to detect same-size edits"
        )
        compareContentSwitch.onToggle = { [weak self] on in
            self?.compareContentByHash = on
            self?.rescan()
        }
        GotooAccessibilityHelpers.associateLabel(compareContentLabel, with: compareContentSwitch)

        globalSkipLabel.font = DesignTokens.fontSmall(11.5)
        globalSkipLabel.textColor = theme.inkSecondary
        globalSkipLabel.setContentHuggingPriority(.required, for: .horizontal)
        globalSkipSwitch.toolTip = GotooL10n.text(
            "folderSync.option.useGlobalSkipRulesTooltip",
            defaultValue: "Apply global transfer skip rules and per-server overrides in addition to preset exclusions"
        )
        globalSkipSwitch.onToggle = { [weak self] on in
            self?.useGlobalSkipRules = on
            self?.rescan()
        }
        GotooAccessibilityHelpers.associateLabel(globalSkipLabel, with: globalSkipSwitch)

        excludeLabel.font = DesignTokens.fontSmall(11.5)
        excludeLabel.textColor = theme.inkSecondary
        excludeLabel.setContentHuggingPriority(.required, for: .horizontal)

        excludeField.font = DesignTokens.fontMonoDigits(11)
        excludeField.stringValue = excludePatterns.joined(separator: ", ")
        excludeField.placeholderString = ".DS_Store, *.tmp"
        excludeField.onEndEditing = { [weak self] _ in
            self?.rescan()
        }
        GotooAccessibilityHelpers.associateLabel(excludeLabel, with: excludeField)

        rescanBtn.controlSize = .small
        rescanBtn.setContentHuggingPriority(.required, for: .horizontal)
        rescanBtn.target = self
        rescanBtn.action = #selector(rescanClicked)

        headerCard.showsShadow = false
        listCard.showsShadow = false
        let hc = headerCard.contentContainer
        for v: NSView in [
            presetLabel, presetPopUp, savePresetBtn, deletePresetBtn,
            chooseLeftBtn, leftPathLabel, swapBtn, chooseRightBtn, rightPathLabel,
            modeSeg, hiddenSwitch, hiddenLabel, deleteSwitch, deleteLabel, rescanBtn,
            compareContentSwitch, compareContentLabel, globalSkipSwitch, globalSkipLabel, excludeLabel, excludeField,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            hc.addSubview(v)
        }

        let controlH = DesignTokens.scaledDimension(26)
        let footerControlH = DesignTokens.scaledDimension(28)
        let presetPopH = presetPopUp.heightAnchor.constraint(equalToConstant: controlH)
        let savePresetH = savePresetBtn.heightAnchor.constraint(equalToConstant: controlH)
        let deletePresetH = deletePresetBtn.heightAnchor.constraint(equalToConstant: controlH)
        let leftH = chooseLeftBtn.heightAnchor.constraint(equalToConstant: controlH)
        let swapH = swapBtn.heightAnchor.constraint(equalToConstant: controlH)
        let rightH = chooseRightBtn.heightAnchor.constraint(equalToConstant: controlH)
        let exclH = excludeField.heightAnchor.constraint(equalToConstant: controlH)
        let rescanH = rescanBtn.heightAnchor.constraint(equalToConstant: controlH)
        presetPopHeightConstraint = presetPopH
        savePresetHeightConstraint = savePresetH
        deletePresetHeightConstraint = deletePresetH
        chooseLeftHeightConstraint = leftH
        swapHeightConstraint = swapH
        chooseRightHeightConstraint = rightH
        excludeFieldHeightConstraint = exclH
        rescanHeightConstraint = rescanH

        NSLayoutConstraint.activate([
            presetLabel.topAnchor.constraint(equalTo: hc.topAnchor, constant: 12),
            presetLabel.leadingAnchor.constraint(equalTo: hc.leadingAnchor, constant: 14),

            presetPopUp.centerYAnchor.constraint(equalTo: presetLabel.centerYAnchor),
            presetPopUp.leadingAnchor.constraint(equalTo: presetLabel.trailingAnchor, constant: 8),
            presetPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            presetPopUp.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            presetPopH,

            savePresetBtn.centerYAnchor.constraint(equalTo: presetLabel.centerYAnchor),
            savePresetBtn.leadingAnchor.constraint(equalTo: presetPopUp.trailingAnchor, constant: 8),
            savePresetH,

            deletePresetBtn.centerYAnchor.constraint(equalTo: presetLabel.centerYAnchor),
            deletePresetBtn.leadingAnchor.constraint(equalTo: savePresetBtn.trailingAnchor, constant: 8),
            deletePresetH,

            chooseLeftBtn.topAnchor.constraint(equalTo: presetPopUp.bottomAnchor, constant: 10),
            chooseLeftBtn.leadingAnchor.constraint(equalTo: hc.leadingAnchor, constant: 14),
            leftH,

            leftPathLabel.centerYAnchor.constraint(equalTo: chooseLeftBtn.centerYAnchor),
            leftPathLabel.leadingAnchor.constraint(equalTo: chooseLeftBtn.trailingAnchor, constant: 8),
            leftPathLabel.trailingAnchor.constraint(equalTo: swapBtn.leadingAnchor, constant: -10),

            swapBtn.centerYAnchor.constraint(equalTo: chooseLeftBtn.centerYAnchor),
            swapBtn.centerXAnchor.constraint(equalTo: hc.centerXAnchor),
            swapH,

            chooseRightBtn.centerYAnchor.constraint(equalTo: chooseLeftBtn.centerYAnchor),
            chooseRightBtn.leadingAnchor.constraint(equalTo: swapBtn.trailingAnchor, constant: 10),
            rightH,

            rightPathLabel.centerYAnchor.constraint(equalTo: chooseLeftBtn.centerYAnchor),
            rightPathLabel.leadingAnchor.constraint(equalTo: chooseRightBtn.trailingAnchor, constant: 8),
            rightPathLabel.trailingAnchor.constraint(equalTo: hc.trailingAnchor, constant: -14),

            modeSeg.topAnchor.constraint(equalTo: chooseLeftBtn.bottomAnchor, constant: 10),
            modeSeg.leadingAnchor.constraint(equalTo: hc.leadingAnchor, constant: 14),

            hiddenSwitch.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            hiddenSwitch.leadingAnchor.constraint(equalTo: modeSeg.trailingAnchor, constant: 12),
            hiddenLabel.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            hiddenLabel.leadingAnchor.constraint(equalTo: hiddenSwitch.trailingAnchor, constant: 5),

            deleteSwitch.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            deleteSwitch.leadingAnchor.constraint(equalTo: hiddenLabel.trailingAnchor, constant: 12),
            deleteLabel.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            deleteLabel.leadingAnchor.constraint(equalTo: deleteSwitch.trailingAnchor, constant: 5),

            rescanBtn.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            rescanBtn.trailingAnchor.constraint(equalTo: hc.trailingAnchor, constant: -14),
            rescanH,

            compareContentSwitch.topAnchor.constraint(equalTo: modeSeg.bottomAnchor, constant: 8),
            compareContentSwitch.leadingAnchor.constraint(equalTo: hc.leadingAnchor, constant: 14),
            compareContentSwitch.bottomAnchor.constraint(equalTo: hc.bottomAnchor, constant: -12),
            compareContentLabel.centerYAnchor.constraint(equalTo: compareContentSwitch.centerYAnchor),
            compareContentLabel.leadingAnchor.constraint(equalTo: compareContentSwitch.trailingAnchor, constant: 5),

            globalSkipSwitch.centerYAnchor.constraint(equalTo: compareContentSwitch.centerYAnchor),
            globalSkipSwitch.leadingAnchor.constraint(equalTo: compareContentLabel.trailingAnchor, constant: 12),
            globalSkipLabel.centerYAnchor.constraint(equalTo: compareContentSwitch.centerYAnchor),
            globalSkipLabel.leadingAnchor.constraint(equalTo: globalSkipSwitch.trailingAnchor, constant: 5),

            excludeLabel.centerYAnchor.constraint(equalTo: compareContentSwitch.centerYAnchor),
            excludeLabel.leadingAnchor.constraint(equalTo: globalSkipLabel.trailingAnchor, constant: 12),

            excludeField.centerYAnchor.constraint(equalTo: compareContentSwitch.centerYAnchor),
            excludeField.leadingAnchor.constraint(equalTo: excludeLabel.trailingAnchor, constant: 5),
            excludeField.trailingAnchor.constraint(equalTo: hc.trailingAnchor, constant: -14),
            excludeField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            exclH,
        ])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sync"))
        col.width = 800
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(46, for: tableView)
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("folderSync.table.a11y", defaultValue: "Folder Sync Plan List")
        )

        let scroll = GotooScrollView(frame: .zero)
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listCard.contentContainer.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: listCard.contentContainer.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: listCard.contentContainer.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: listCard.contentContainer.trailingAnchor, constant: -2),
            scroll.bottomAnchor.constraint(equalTo: listCard.contentContainer.bottomAnchor, constant: -4),
        ])

        summaryLabel.font = DesignTokens.fontSmall(11.5)
        summaryLabel.textColor = theme.inkTertiary

        errorDrawerToggleBtn.controlSize = .small
        errorDrawerToggleBtn.isHidden = true
        errorDrawerToggleBtn.target = self
        errorDrawerToggleBtn.action = #selector(toggleErrorDrawer)
        errorDrawerToggleBtn.setAccessibilityLabel(
            GotooL10n.text("folderSync.errors.toggleA11y", defaultValue: "Expand or collapse sync error details")
        )

        errorDrawerCard.showsShadow = false
        errorDrawerCard.isHidden = true
        errorTextView.isEditable = false
        errorTextView.isSelectable = true
        errorTextView.drawsBackground = false
        errorTextView.font = DesignTokens.fontMonoDigits(11)
        errorTextView.textColor = theme.danger
        errorTextView.textContainerInset = NSSize(width: 6, height: 6)

        let errScroll = GotooScrollView(frame: .zero)
        errScroll.documentView = errorTextView
        errScroll.hasVerticalScroller = true
        errScroll.drawsBackground = false
        errScroll.borderType = .noBorder
        errScroll.translatesAutoresizingMaskIntoConstraints = false

        copyErrorLogBtn.controlSize = .small
        copyErrorLogBtn.target = self
        copyErrorLogBtn.action = #selector(copyErrorLogClicked)
        copyErrorLogBtn.setAccessibilityLabel(GotooL10n.text("folderSync.errors.copyLogA11y", defaultValue: "Copy error log"))

        retryFailedBtn.controlSize = .small
        retryFailedBtn.target = self
        retryFailedBtn.action = #selector(retryFailedClicked)
        retryFailedBtn.setAccessibilityLabel(GotooL10n.text("folderSync.errors.retryFailed", defaultValue: "Retry Failed"))

        let ec = errorDrawerCard.contentContainer
        for v: NSView in [errScroll, retryFailedBtn, copyErrorLogBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            ec.addSubview(v)
        }
        let retryFailedH = retryFailedBtn.heightAnchor.constraint(equalToConstant: controlH)
        let copyErrorLogH = copyErrorLogBtn.heightAnchor.constraint(equalToConstant: controlH)
        retryFailedHeightConstraint = retryFailedH
        copyErrorLogHeightConstraint = copyErrorLogH
        NSLayoutConstraint.activate([
            errScroll.topAnchor.constraint(equalTo: ec.topAnchor, constant: 6),
            errScroll.leadingAnchor.constraint(equalTo: ec.leadingAnchor, constant: 8),
            errScroll.trailingAnchor.constraint(equalTo: copyErrorLogBtn.leadingAnchor, constant: -10),
            errScroll.bottomAnchor.constraint(equalTo: ec.bottomAnchor, constant: -6),

            retryFailedBtn.topAnchor.constraint(equalTo: ec.topAnchor, constant: 10),
            retryFailedBtn.trailingAnchor.constraint(equalTo: ec.trailingAnchor, constant: -10),
            retryFailedH,

            copyErrorLogBtn.topAnchor.constraint(equalTo: retryFailedBtn.bottomAnchor, constant: 6),
            copyErrorLogBtn.trailingAnchor.constraint(equalTo: ec.trailingAnchor, constant: -10),
            copyErrorLogH,
        ])

        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)

        selectAllBtn.controlSize = .small
        selectAllBtn.target = self
        selectAllBtn.action = #selector(selectAllClicked)

        deselectAllBtn.controlSize = .small
        deselectAllBtn.target = self
        deselectAllBtn.action = #selector(deselectAllClicked)

        closeBtn.keyEquivalent = "\u{1B}"
        closeBtn.target = self
        closeBtn.action = #selector(closeWin)

        executeBtn.target = self
        executeBtn.action = #selector(executeClicked)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .folderSync
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveOperation()
        }

        for v: NSView in [
            headerCard, summaryLabel, errorDrawerToggleBtn, selectAllBtn, deselectAllBtn,
            listCard, errorDrawerCard, footerDivider, operationBar, closeBtn, executeBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        let drawerHeight = errorDrawerCard.heightAnchor.constraint(equalToConstant: 0)
        errorDrawerHeightConstraint = drawerHeight
        let errorDrawerToggleH = errorDrawerToggleBtn.heightAnchor.constraint(equalToConstant: controlH)
        let selectAllH = selectAllBtn.heightAnchor.constraint(equalToConstant: controlH)
        let deselectAllH = deselectAllBtn.heightAnchor.constraint(equalToConstant: controlH)
        let operationBarH = operationBar.heightAnchor.constraint(greaterThanOrEqualToConstant: operationBar.preferredHeight())
        let closeH = closeBtn.heightAnchor.constraint(equalToConstant: footerControlH)
        let executeH = executeBtn.heightAnchor.constraint(equalToConstant: footerControlH)
        errorDrawerToggleHeightConstraint = errorDrawerToggleH
        selectAllHeightConstraint = selectAllH
        deselectAllHeightConstraint = deselectAllH
        operationBarHeightConstraint = operationBarH
        closeHeightConstraint = closeH
        executeHeightConstraint = executeH

        NSLayoutConstraint.activate([
            headerCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            headerCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            headerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            summaryLabel.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 10),
            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: errorDrawerToggleBtn.leadingAnchor, constant: -8),

            deselectAllBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            deselectAllBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            deselectAllH,

            selectAllBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            selectAllBtn.trailingAnchor.constraint(equalTo: deselectAllBtn.leadingAnchor, constant: -8),
            selectAllH,

            errorDrawerToggleBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            errorDrawerToggleBtn.trailingAnchor.constraint(equalTo: selectAllBtn.leadingAnchor, constant: -8),
            errorDrawerToggleH,

            listCard.topAnchor.constraint(equalTo: deselectAllBtn.bottomAnchor, constant: 8),
            listCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            listCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            listCard.bottomAnchor.constraint(equalTo: errorDrawerCard.topAnchor, constant: -8),

            errorDrawerCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            errorDrawerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            errorDrawerCard.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -10),
            drawerHeight,

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: executeBtn.topAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            operationBar.centerYAnchor.constraint(equalTo: executeBtn.centerYAnchor),
            operationBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            operationBar.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -12),
            operationBarH,

            executeBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            executeBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            executeH,
            closeBtn.centerYAnchor.constraint(equalTo: executeBtn.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: executeBtn.leadingAnchor, constant: -8),
            closeH,
        ])
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .folderSync)
        window?.close()
    }

    @objc private func closeWin() {
        announcementService.cancelPending(for: .folderSync)
        window?.close()
    }

    private func updatePathLabels() {
        leftPathLabel.stringValue = leftEndpoint.displayName
        leftPathLabel.toolTip = leftEndpoint.displayPath
        rightPathLabel.stringValue = rightEndpoint.displayName
        rightPathLabel.toolTip = rightEndpoint.displayPath
    }

    private func updateSummary(preservingSummary: String? = nil, announce: Bool = true) {
        let activeCount = items.filter { $0.isIncluded && $0.action != .skip }.count
        let skipCount = items.count - activeCount
        let filteredSkippedCount = lastPlan?.skippedCount ?? 0
        if let preservingSummary {
            summaryLabel.stringValue = preservingSummary
        } else {
            let skippedSuffix =
                filteredSkippedCount > 0
                ? " · \(String(format: GotooL10n.text("folderSync.summary.ruleSkippedFormat", defaultValue: "Skipped by rules: %lld"), Int64(filteredSkippedCount)))"
                : ""
            let summaryText =
                items.isEmpty
                ? "\(GotooL10n.text("folderSync.status.inSync", defaultValue: "Both folders are identical; no sync needed"))\(skippedSuffix)"
                : "\(String(format: GotooL10n.text("folderSync.status.diffSummaryFormat", defaultValue: "Found %d differences · %d to sync · %d skipped"), items.count, activeCount, skipCount))\(skippedSuffix)"
            summaryLabel.setAccessibleStatus(
                summaryText,
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window,
                announce: announce
            )
        }
        executeBtn.isEnabled = activeCount > 0
    }

    private func applyErrorDrawer(errors: [String], failedItems: [FolderSyncItem], autoExpand: Bool) {
        lastErrors = errors
        failedItemsForRetry = failedItems
        let hasErrors = !errors.isEmpty
        errorDrawerToggleBtn.isHidden = !hasErrors
        errorDrawerToggleBtn.title = String(
            format: GotooL10n.text("folderSync.errors.toggleTitleFormat", defaultValue: "Error Details (%d)"),
            errors.count
        )
        errorTextView.string = errors.joined(separator: "\n")
        retryFailedBtn.isEnabled = !failedItems.isEmpty
        if !hasErrors {
            isErrorDrawerOpen = false
        } else if autoExpand {
            isErrorDrawerOpen = true
        }
        errorDrawerToggleBtn.isToggledOn = isErrorDrawerOpen
        errorDrawerCard.isHidden = !isErrorDrawerOpen
        errorDrawerHeightConstraint?.constant = isErrorDrawerOpen ? DesignTokens.scaledDimension(124) : 0
        rebuildKeyViewLoop()
    }

    @objc private func toggleErrorDrawer() {
        guard !lastErrors.isEmpty else { return }
        isErrorDrawerOpen.toggle()
        errorDrawerToggleBtn.isToggledOn = isErrorDrawerOpen
        errorDrawerCard.isHidden = !isErrorDrawerOpen
        errorDrawerHeightConstraint?.constant = isErrorDrawerOpen ? DesignTokens.scaledDimension(124) : 0
        rebuildKeyViewLoop()
    }

    @objc private func copyErrorLogClicked() {
        guard !lastErrors.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lastErrors.joined(separator: "\n"), forType: .string)
        summaryLabel.setAccessibleStatus(
            String(
                format: GotooL10n.text(
                    "folderSync.errors.copiedFormat",
                    defaultValue: "Copied %d error log entries to clipboard"
                ),
                lastErrors.count
            ),
            priority: .medium,
            channel: .folderSync,
            service: announcementService,
            element: window
        )
    }

    @objc private func retryFailedClicked() {
        guard !failedItemsForRetry.isEmpty else { return }
        confirmAndExecuteSync(items: failedItemsForRetry)
    }

    public func applyExecutionResultForTesting(
        _ result: FolderSyncExecutionResult,
        executedItems: [FolderSyncItem] = [],
        triggerRescan: Bool = false
    ) {
        handleExecutionResult(result, executedItems: executedItems, triggerRescan: triggerRescan)
    }

    func setItemsForTesting(_ newItems: [FolderSyncItem]) {
        items = newItems
        tableView.reloadData()
        updateSummary(announce: false)
    }

    func rowActionTitlesForTesting(at row: Int) -> [String] {
        guard let cell = tableView(tableView, viewFor: nil, row: row) as? FolderSyncRowCell else {
            return []
        }
        return cell.actionTitlesForTesting
    }

    @discardableResult
    func triggerExecuteForTesting() async -> Bool {
        await confirmAndExecuteSyncAndWaitForTesting(items: items)
    }

    @discardableResult
    func triggerRetryFailedForTesting() async -> Bool {
        guard !failedItemsForRetry.isEmpty else { return false }
        return await confirmAndExecuteSyncAndWaitForTesting(items: failedItemsForRetry)
    }

    internal var presetsForTesting: [SyncPreset] { presets }
    internal var selectedPresetIndexForTesting: Int { presetPopUp.indexOfSelectedItem }

    internal func selectPresetForTesting(at index: Int) {
        presetPopUp.selectItem(at: index)
    }

    @discardableResult
    internal func triggerSavePresetForTesting() async -> Bool {
        await performSavePreset()
    }

    @discardableResult
    internal func triggerDeletePresetForTesting() async -> Bool {
        await performDeletePreset()
    }

    public func reloadPresets() {
        let loaded = SyncPresetStore.cachedPresets(for: presetFileURL) ?? SyncPresetStore.loadAll(from: presetFileURL)
        applyLoadedPresets(loaded)
    }

    private func applyLoadedPresets(_ loaded: [SyncPreset]) {
        presets = loaded
        if presets.isEmpty {
            presetPopUp.setItems(
                [GotooL10n.text("folderSync.preset.empty", defaultValue: "No saved presets")],
                selectedIndex: 0
            )
            deletePresetBtn.isEnabled = false
        } else {
            presetPopUp.setItems(presets.map(\.name), selectedIndex: 0)
            deletePresetBtn.isEnabled = true
        }
    }

    @discardableResult
    public func applyPreset(id: UUID) -> Bool {
        reloadPresets()
        guard let idx = presets.firstIndex(where: { $0.id == id }) else {
            return false
        }
        presetPopUp.selectItem(at: idx)
        return applyPreset(presets[idx])
    }

    @discardableResult
    public func applyPreset(_ preset: SyncPreset) -> Bool {
        guard let resolvedLeft = preset.leftEndpoint.resolveEndpoint(using: appState, transientServerResolver: transientServerResolver),
            let resolvedRight = preset.rightEndpoint.resolveEndpoint(using: appState, transientServerResolver: transientServerResolver)
        else {
            summaryLabel.setAccessibleStatus(
                String(
                    format: GotooL10n.text(
                        "folderSync.preset.loadFailed",
                        defaultValue: "Unable to load preset \"%@\": linked server or cloud account is unavailable"
                    ),
                    preset.name
                ),
                priority: .high,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return false
        }
        leftEndpoint = resolvedLeft
        rightEndpoint = resolvedRight
        mode = preset.mode
        if let idx = FolderSyncMode.allCases.firstIndex(of: preset.mode) {
            modeSeg.selectedIndex = idx
        }
        includeHidden = preset.includeHidden
        hiddenSwitch.isOn = preset.includeHidden
        deleteExtraneous = (preset.mode == .twoWay) ? false : preset.deleteExtraneous
        deleteSwitch.isOn = deleteExtraneous
        deleteSwitch.isEnabled = (preset.mode != .twoWay)
        deleteLabel.textColor = (preset.mode == .twoWay) ? AppState.shared.resolvedTheme.inkTertiary : AppState.shared.resolvedTheme.inkSecondary
        compareContentByHash = preset.compareContentByHash
        compareContentSwitch.isOn = preset.compareContentByHash
        useGlobalSkipRules = preset.useGlobalSkipRules
        globalSkipSwitch.isOn = preset.useGlobalSkipRules
        excludePatterns = preset.excludePatterns
        excludeField.stringValue = preset.excludePatterns.joined(separator: ", ")
        rebuildKeyViewLoop()
        rescan()
        return true
    }

    @objc private func savePresetClicked() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performSavePreset()
        }
    }

    private func performSavePreset() async -> Bool {
        guard let leftRef = SyncEndpointReference.from(endpoint: leftEndpoint),
            let rightRef = SyncEndpointReference.from(endpoint: rightEndpoint)
        else {
            summaryLabel.setAccessibleStatus(
                GotooL10n.text("folderSync.preset.unsupportedEndpoint", defaultValue: "Current endpoints cannot be saved as a preset"),
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return false
        }
        let selectedIdx = presetPopUp.indexOfSelectedItem
        let existingPreset = (!presets.isEmpty && selectedIdx >= 0) ? presets[safe: selectedIdx] : nil
        let initialConfig = SaveSyncPresetConfiguration(
            name: existingPreset?.name ?? "",
            showInSidebar: existingPreset?.showInSidebar ?? true,
            schedule: existingPreset?.schedule ?? .manual,
            allowUnattendedRemoteDelete: existingPreset?.allowUnattendedRemoteDelete ?? false
        )
        let config: SaveSyncPresetConfiguration?
        if let hook = Self.savePresetPromptHandlerForTesting {
            config = hook(initialConfig)
        } else {
            config = await presentSavePresetSheet(initial: initialConfig)
        }
        guard let config else { return false }
        let trimmedName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        let patterns = excludeField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let targetURL = presetFileURL
        let latestPresets = SyncPresetStore.cachedPresets(for: targetURL) ?? presets
        let matchingExisting = latestPresets.first(where: { $0.name == trimmedName })
        if let matchingExisting {
            let confirmed = await WindowSheetCoordinator.confirm(
                in: window,
                title: String(
                    format: GotooL10n.text(
                        "folderSync.preset.confirmOverwrite.title",
                        defaultValue: "Replace Synclet \"%@\"?"
                    ),
                    matchingExisting.name
                ),
                message: GotooL10n.text(
                    "folderSync.preset.confirmOverwrite.message",
                    defaultValue: "A Synclet preset with this name already exists. Replacing it will overwrite its saved folders, sync options, and schedule."
                ),
                confirmTitle: GotooL10n.text(
                    "folderSync.preset.confirmOverwrite.confirmButton",
                    defaultValue: "Replace Preset"
                ),
                cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                style: .warning,
                isDestructive: false
            )
            guard confirmed else { return false }
        }
        let preset = SyncPreset(
            id: matchingExisting?.id ?? UUID(),
            name: trimmedName,
            leftEndpoint: leftRef,
            rightEndpoint: rightRef,
            mode: mode,
            includeHidden: includeHidden,
            deleteExtraneous: (mode == .twoWay) ? false : deleteExtraneous,
            compareContentByHash: compareContentByHash,
            excludePatterns: patterns,
            useGlobalSkipRules: useGlobalSkipRules,
            createdAt: matchingExisting?.createdAt ?? Date(),
            showInSidebar: config.showInSidebar,
            schedule: config.schedule,
            isSchedulePaused: matchingExisting?.isSchedulePaused ?? false,
            allowUnattendedRemoteDelete: config.allowUnattendedRemoteDelete,
            lastRunOutcome: matchingExisting?.lastRunOutcome
        )
        do {
            let updatedPresets = try await SyncPresetPersistenceActor.shared.savePreset(preset, to: targetURL)
            applyLoadedPresets(updatedPresets)
            presetPopUp.selectItem(withTitle: trimmedName)
            onPresetsChanged?()
            if targetURL.standardizedFileURL == SyncPresetStore.defaultFileURL.standardizedFileURL {
                ProfileSyncCoordinator.shared.clearSyncPresetTombstone(id: preset.id)
                ProfileSyncCoordinator.shared.scheduleSyncIfEnabled()
            }
            summaryLabel.setAccessibleStatus(
                String(
                    format: GotooL10n.text("folderSync.preset.savedStatus", defaultValue: "Saved Synclet \"%@\""),
                    trimmedName
                ),
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return true
        } catch {
            let action = String(
                format: GotooL10n.text("folderSync.preset.saveFailedAction", defaultValue: "Save Synclet \"%@\""),
                trimmedName
            )
            let title = GotooL10n.text("folderSync.preset.saveFailedTitle", defaultValue: "Could Not Save Preset")
            let mapped = UserFacingErrorMapper.map(error, action: action)
            UserFacingErrorMapper.presentAlert(
                title: title,
                error: error,
                action: action,
                style: .warning,
                for: window
            )
            summaryLabel.setAccessibleStatus(
                mapped.inlineSummary,
                priority: .high,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return false
        }
    }

    private func presentSavePresetSheet(initial: SaveSyncPresetConfiguration) async -> SaveSyncPresetConfiguration? {
        let controller = SaveSyncPresetSheetController(initial: initial)
        guard let sheetWindow = controller.window else { return nil }
        let response = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        guard response == .OK else { return nil }
        return controller.submittedConfiguration
    }

    @objc private func deletePresetClicked() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performDeletePreset()
        }
    }

    private func performDeletePreset() async -> Bool {
        guard !presets.isEmpty else { return false }
        let idx = presetPopUp.indexOfSelectedItem
        guard idx >= 0, let preset = presets[safe: idx] else { return false }
        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: String(
                format: GotooL10n.text(
                    "folderSync.preset.confirmDelete.title",
                    defaultValue: "Delete Synclet \"%@\"?"
                ),
                preset.name
            ),
            message: GotooL10n.text(
                "folderSync.preset.confirmDelete.message",
                defaultValue: "This will remove the saved Synclet preset and its schedule. Your local and remote files will not be affected."
            ),
            confirmTitle: GotooL10n.text(
                "folderSync.preset.confirmDelete.confirmButton",
                defaultValue: "Delete Preset"
            ),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        guard confirmed else { return false }
        let targetURL = presetFileURL
        do {
            let updatedPresets = try await SyncPresetPersistenceActor.shared.deletePreset(id: preset.id, from: targetURL)
            applyLoadedPresets(updatedPresets)
            onPresetsChanged?()
            if targetURL.standardizedFileURL == SyncPresetStore.defaultFileURL.standardizedFileURL {
                ProfileSyncCoordinator.shared.recordSyncPresetDeletion(id: preset.id)
                ProfileSyncCoordinator.shared.scheduleSyncIfEnabled()
            }
            summaryLabel.setAccessibleStatus(
                String(
                    format: GotooL10n.text("folderSync.preset.deleted", defaultValue: "Deleted sync preset \"%@\""),
                    preset.name
                ),
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return true
        } catch {
            let action = String(
                format: GotooL10n.text("folderSync.preset.deleteFailedAction", defaultValue: "Delete Synclet \"%@\""),
                preset.name
            )
            let title = GotooL10n.text("folderSync.preset.deleteFailedTitle", defaultValue: "Could Not Delete Preset")
            let mapped = UserFacingErrorMapper.map(error, action: action)
            UserFacingErrorMapper.presentAlert(
                title: title,
                error: error,
                action: action,
                style: .warning,
                for: window
            )
            summaryLabel.setAccessibleStatus(
                mapped.inlineSummary,
                priority: .high,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return false
        }
    }

    private func makeSyncEndpoint(for pane: PaneState) -> (any SyncEndpoint)? {
        if let cloudID = pane.activeCloudAccountID,
            let account = appState.cloudAccount(id: cloudID)
        {
            let folderID = pane.cloudFolderID ?? account.rootFolderID
            let name = pane.cloudBreadcrumbs.last?.name ?? account.displayName
            return CloudSyncEndpoint(
                account: account,
                rootFolderID: folderID,
                displayName: name,
                service: appState.cloudDriveService
            )
        }
        if let srvID = pane.activeServerID,
            let cfg = appState.settings.savedServers.first(where: { $0.id == srvID }) ?? transientServerResolver?(srvID)
        {
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: appState.tailscaleStatus)
            let remotePath = pane.remotePath ?? cfg.basePath
            switch cfg.kind {
            case .webdav:
                return WebDAVSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            case .sftp:
                return SFTPSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            case .ftp:
                return FTPSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            case .s3:
                return S3SyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            default:
                break
            }
        }
        if pane.currentURL.isFileURL {
            return LocalSyncEndpoint(rootURL: pane.currentURL)
        }
        return nil
    }

    public func buildEndpointMenu(forSide isLeft: Bool) -> NSMenu {
        let menuTitle =
            isLeft
            ? GotooL10n.text("folderSync.endpoint.menuTitleLeft", defaultValue: "Choose Left Endpoint")
            : GotooL10n.text("folderSync.endpoint.menuTitleRight", defaultValue: "Choose Right Endpoint")
        let menu = NSMenu(title: menuTitle)
        menu.autoenablesItems = false

        let localItem = NSMenuItem(
            title: GotooL10n.text("folderSync.endpoint.chooseLocalFolder", defaultValue: "Choose Local Folder…"),
            action: #selector(handleEndpointMenuPick(_:)),
            keyEquivalent: ""
        )
        localItem.target = self
        localItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        localItem.representedObject = EndpointPickBox { [weak self] in
            guard let self else { return }
            let initial = (isLeft ? self.leftEndpoint.localRootURL : self.rightEndpoint.localRootURL) ?? FileManager.default.homeDirectoryForCurrentUser
            Task { @MainActor [weak self] in
                guard let self else { return }
                let pickTitle =
                    isLeft
                    ? GotooL10n.text("folderSync.endpoint.pickLeftDirectory", defaultValue: "Choose Left Sync Folder")
                    : GotooL10n.text("folderSync.endpoint.pickRightDirectory", defaultValue: "Choose Right Sync Folder")
                if let picked = await self.pickDirectory(title: pickTitle, initial: initial) {
                    self.setEndpoint(LocalSyncEndpoint(rootURL: picked), isLeft: isLeft)
                }
            }
        }
        menu.addItem(localItem)

        let paneEndpoints: [(Int, any SyncEndpoint)] = (appState.activeTab?.visiblePanes ?? []).enumerated().compactMap { idx, pane in
            guard let ep = makeSyncEndpoint(for: pane) else { return nil }
            return (idx, ep)
        }
        if !paneEndpoints.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(
                title: GotooL10n.text("folderSync.endpoint.currentWindowPanes", defaultValue: "Current Window Panes"),
                action: nil,
                keyEquivalent: ""
            )
            header.isEnabled = false
            menu.addItem(header)
            let paneItemFmt = GotooL10n.text("folderSync.endpoint.paneItemFormat", defaultValue: "Pane %d: %@")
            for (idx, endpoint) in paneEndpoints {
                let item = NSMenuItem(
                    title: String(format: paneItemFmt, idx + 1, endpoint.displayName),
                    action: #selector(handleEndpointMenuPick(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.toolTip = endpoint.displayPath
                item.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
                item.representedObject = EndpointPickBox { [weak self] in
                    self?.setEndpoint(endpoint, isLeft: isLeft)
                }
                menu.addItem(item)
            }
        }

        let remoteServers = appState.settings.savedServers.filter { $0.kind == .sftp || $0.kind == .webdav || $0.kind == .ftp || $0.kind == .s3 }
        if !remoteServers.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(
                title: GotooL10n.text(
                    "folderSync.endpoint.remoteServersHeader",
                    defaultValue: "Remote Servers (SFTP / WebDAV / FTP)"
                ),
                action: nil,
                keyEquivalent: ""
            )
            header.isEnabled = false
            menu.addItem(header)
            for cfg in remoteServers {
                let proto: String
                switch cfg.kind {
                case .sftp:
                    proto = "SFTP"
                case .webdav:
                    proto = "WebDAV"
                case .ftp:
                    proto = cfg.useTLS ? "FTPS" : "FTP"
                case .s3:
                    proto = "S3"
                default:
                    proto = cfg.kind.rawValue.uppercased()
                }
                let item = NSMenuItem(title: "\(cfg.name) (\(proto) · \(cfg.basePath))", action: #selector(handleEndpointMenuPick(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
                item.representedObject = EndpointPickBox { [weak self] in
                    guard let self else { return }
                    let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
                    let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: self.appState.tailscaleStatus)
                    let endpoint: any SyncEndpoint
                    switch cfg.kind {
                    case .sftp:
                        endpoint = SFTPSyncEndpoint(config: cfg, basePath: cfg.basePath, password: pwd, tailscaleRoute: route)
                    case .ftp:
                        endpoint = FTPSyncEndpoint(config: cfg, basePath: cfg.basePath, password: pwd, tailscaleRoute: route)
                    case .s3:
                        endpoint = S3SyncEndpoint(config: cfg, basePath: cfg.basePath, password: pwd, tailscaleRoute: route)
                    default:
                        endpoint = WebDAVSyncEndpoint(config: cfg, basePath: cfg.basePath, password: pwd, tailscaleRoute: route)
                    }
                    self.setEndpoint(endpoint, isLeft: isLeft)
                }
                menu.addItem(item)
            }
        }

        let cloudAccounts = appState.settings.cloudAccounts.filter(\.isEnabled)
        if !cloudAccounts.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(
                title: GotooL10n.text("folderSync.endpoint.cloudDrivesHeader", defaultValue: "Cloud Drives"),
                action: nil,
                keyEquivalent: ""
            )
            header.isEnabled = false
            menu.addItem(header)
            for account in cloudAccounts {
                let item = NSMenuItem(
                    title: "\(account.displayName) (\(account.provider.displayName))",
                    action: #selector(handleEndpointMenuPick(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.image = NSImage(systemSymbolName: "icloud", accessibilityDescription: nil)
                item.representedObject = EndpointPickBox { [weak self] in
                    guard let self else { return }
                    let endpoint = CloudSyncEndpoint(
                        account: account,
                        rootFolderID: account.rootFolderID,
                        displayName: account.displayName,
                        service: self.appState.cloudDriveService
                    )
                    self.setEndpoint(endpoint, isLeft: isLeft)
                }
                menu.addItem(item)
            }
        }

        return menu
    }

    private func setEndpoint(_ endpoint: any SyncEndpoint, isLeft: Bool) {
        if isLeft {
            leftEndpoint = endpoint
        } else {
            rightEndpoint = endpoint
        }
        rescan()
    }

    @objc private func handleEndpointMenuPick(_ sender: NSMenuItem) {
        if let box = sender.representedObject as? EndpointPickBox {
            box.apply()
        }
    }

    @objc private func pickLeftFolder() {
        let menu = buildEndpointMenu(forSide: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: chooseLeftBtn.bounds.height + 4), in: chooseLeftBtn)
    }

    @objc private func pickRightFolder() {
        let menu = buildEndpointMenu(forSide: false)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: chooseRightBtn.bounds.height + 4), in: chooseRightBtn)
    }

    private func pickDirectory(title: String, initial: URL) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = initial
        panel.prompt = GotooL10n.text("folderSync.endpoint.choosePrompt", defaultValue: "Choose")
        panel.message = title
        guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: window) else { return nil }
        return url.standardizedFileURL
    }

    @objc private func swapFolders() {
        swap(&leftEndpoint, &rightEndpoint)
        rescan()
    }

    @objc private func rescanClicked() {
        rescan()
    }

    @objc private func selectAllClicked() {
        for idx in items.indices where items[idx].action != .skip {
            items[idx].isIncluded = true
        }
        tableView.reloadData()
        updateSummary()
    }

    @objc private func deselectAllClicked() {
        for idx in items.indices {
            items[idx].isIncluded = false
        }
        tableView.reloadData()
        updateSummary()
    }

    private struct PermanentDeletionSummary {
        let endpointNames: [String]
        let relativePaths: [String]
    }

    private func permanentDeletionSummary(for candidateItems: [FolderSyncItem]) -> PermanentDeletionSummary? {
        var paths: [String] = []
        var includesLeft = false
        var includesRight = false
        for item in candidateItems where item.isIncluded {
            switch item.action {
            case .trashLeft where leftEndpoint.deletionBehavior == .permanentDelete:
                includesLeft = true
                paths.append(item.relativePath)
            case .trashRight where rightEndpoint.deletionBehavior == .permanentDelete:
                includesRight = true
                paths.append(item.relativePath)
            default:
                break
            }
        }
        guard !paths.isEmpty else { return nil }
        var endpointNames: [String] = []
        if includesLeft {
            endpointNames.append(leftEndpoint.displayName)
        }
        if includesRight {
            endpointNames.append(rightEndpoint.displayName)
        }
        return PermanentDeletionSummary(endpointNames: endpointNames, relativePaths: paths)
    }

    private func confirmPermanentDeletions(_ summary: PermanentDeletionSummary) async -> Bool {
        let totalCount = summary.relativePaths.count
        let endpointText = summary.endpointNames.joined(separator: ", ")
        let samplePaths = summary.relativePaths.prefix(5).joined(separator: "\n")
        let title: String
        if totalCount == 1 {
            title = GotooL10n.text(
                "folderSync.confirmPermanentDelete.title.single",
                defaultValue: "Permanently delete 1 remote file?"
            )
        } else {
            title = String(
                format: GotooL10n.text(
                    "folderSync.confirmPermanentDelete.title.multiple",
                    defaultValue: "Permanently delete %d remote files?"
                ),
                totalCount
            )
        }
        let message: String
        if totalCount <= 5 {
            message = String(
                format: GotooL10n.text(
                    "folderSync.confirmPermanentDelete.message",
                    defaultValue: "This will permanently delete %1$d file(s) from %2$@ without moving them to Trash:\n\n%3$@"
                ),
                totalCount,
                endpointText,
                samplePaths
            )
        } else {
            message = String(
                format: GotooL10n.text(
                    "folderSync.confirmPermanentDelete.message.truncated",
                    defaultValue: "This will permanently delete %1$d file(s) from %2$@ without moving them to Trash:\n\n%3$@\n… and %4$d more"
                ),
                totalCount,
                endpointText,
                samplePaths,
                totalCount - 5
            )
        }
        return await WindowSheetCoordinator.confirm(
            in: window,
            title: title,
            message: message,
            confirmTitle: GotooL10n.text(
                "folderSync.confirmPermanentDelete.confirmButton",
                defaultValue: "Permanently Delete"
            ),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
    }

    private func confirmAndExecuteSync(items candidateItems: [FolderSyncItem]) {
        guard let summary = permanentDeletionSummary(for: candidateItems) else {
            executeSync(items: candidateItems)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await self.confirmPermanentDeletions(summary)
            guard confirmed else { return }
            self.executeSync(items: candidateItems)
        }
    }

    private func confirmAndExecuteSyncAndWaitForTesting(items candidateItems: [FolderSyncItem]) async -> Bool {
        if let summary = permanentDeletionSummary(for: candidateItems) {
            let confirmed = await confirmPermanentDeletions(summary)
            guard confirmed else { return false }
        }
        executeSync(items: candidateItems)
        await activeExecuteTask?.value
        return true
    }

    @objc private func executeClicked() {
        confirmAndExecuteSync(items: items)
    }

    private func setProgressUI(active: Bool, lockEndpoints: Bool = false) {
        let prevHidden = operationBar.isHidden
        isBusy = active
        if !active {
            operationBar.stop(hide: true)
        }
        let shouldLock = active && lockEndpoints
        chooseLeftBtn.isEnabled = !shouldLock
        chooseRightBtn.isEnabled = !shouldLock
        swapBtn.isEnabled = !shouldLock
        rescanBtn.isEnabled = !shouldLock
        if prevHidden != operationBar.isHidden {
            rebuildKeyViewLoop()
        }
    }

    private func executeSync(items snapshotItems: [FolderSyncItem]) {
        activeExecuteToken?.cancel()
        activeExecuteTask?.cancel()
        executeGeneration &+= 1
        let generation = executeGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        activeExecuteToken = token

        let left = leftEndpoint
        let right = rightEndpoint
        let leftSnaps = lastPlan?.leftSnapshots ?? [:]
        let rightSnaps = lastPlan?.rightSnapshots ?? [:]
        let journal = AppState.shared.aiCoordinator.journal
        let totalActive = snapshotItems.filter { $0.isIncluded && $0.action != .skip }.count
        executeBtn.isEnabled = false
        retryFailedBtn.isEnabled = false
        setProgressUI(active: true, lockEndpoints: true)
        let syncingText = GotooL10n.text("folderSync.status.syncing", defaultValue: "Syncing files…")
        operationBar.startDeterminate(
            status: totalActive > 0 ? "0 / \(totalActive)" : syncingText,
            fraction: 0.0
        )
        summaryLabel.setAccessibleStatus(
            syncingText,
            priority: .low,
            channel: .folderSync,
            service: announcementService,
            element: window
        )

        activeExecuteTask = Task { @MainActor [weak self] in
            let result = await FolderSyncService.execute(
                items: snapshotItems,
                left: left,
                right: right,
                leftSnapshots: leftSnaps,
                rightSnapshots: rightSnaps,
                journal: journal,
                isCancelled: token.isCancelledClosure,
                onProgress: { (progress: FolderSyncProgress) in
                    let bytesText = FileSizeFormatter.formatCompact(progress.transferredBytes)
                    let detail =
                        progress.activePath.isEmpty
                        ? "\(progress.completedCount) / \(progress.totalCount) · \(bytesText)"
                        : "\(progress.completedCount) / \(progress.totalCount) · \(bytesText) · \(progress.activePath)"
                    let snapshot = ToolOperationProgress.determinate(
                        completed: Int64(progress.completedCount),
                        total: Int64(progress.totalCount),
                        message: detail
                    )
                    throttler.emit(snapshot) { opProgress in
                        guard let self, !token.isCancelled, self.executeGeneration == generation else { return }
                        self.operationBar.update(progress: opProgress)
                        self.summaryLabel.stringValue = String(
                            format: GotooL10n.text(
                                "folderSync.status.progressFormat",
                                defaultValue: "Syncing: %d/%d items (%@ transferred)"
                            ),
                            progress.completedCount,
                            progress.totalCount,
                            bytesText
                        )
                    }
                }
            )
            guard let self, self.executeGeneration == generation else { return }
            self.activeExecuteTask = nil
            self.activeExecuteToken = nil
            self.setProgressUI(active: false)
            self.handleExecutionResult(result, executedItems: snapshotItems, triggerRescan: true)
        }
    }

    private func handleExecutionResult(
        _ result: FolderSyncExecutionResult,
        executedItems: [FolderSyncItem],
        triggerRescan: Bool
    ) {
        operationBar.stop(hide: true)
        if result.cancelled {
            let cancelSummary = String(
                format: GotooL10n.text("folderSync.status.cancelledSummaryFormat", defaultValue: "Sync cancelled (%d completed)"),
                result.succeeded
            )
            applyErrorDrawer(errors: [], failedItems: [], autoExpand: false)
            summaryLabel.setAccessibleStatus(
                cancelSummary,
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            if triggerRescan {
                rescan(preservingSummary: cancelSummary)
            } else {
                let activeCount = items.filter { $0.isIncluded && $0.action != .skip }.count
                executeBtn.isEnabled = activeCount > 0
            }
            return
        }
        let summaryText: String
        if result.failed == 0 {
            summaryText = String(
                format: GotooL10n.text("folderSync.status.completedSuccessFormat", defaultValue: "Sync complete: %d succeeded"),
                result.succeeded
            )
        } else {
            summaryText = String(
                format: GotooL10n.text(
                    "folderSync.status.completedWithFailuresFormat",
                    defaultValue: "Sync complete: %d succeeded, %d failed"
                ),
                result.succeeded,
                result.failed
            )
        }
        let failedSet = Set(result.failedPaths)
        let retryItems = executedItems.filter { item in
            if !failedSet.isEmpty {
                return failedSet.contains(item.relativePath)
            }
            return result.errors.contains { $0.hasPrefix(item.relativePath) }
        }
        applyErrorDrawer(errors: result.errors, failedItems: retryItems, autoExpand: !result.errors.isEmpty)
        let completionPriority: NSAccessibilityPriorityLevel = result.failed > 0 ? .high : .medium
        summaryLabel.setAccessibleStatus(
            summaryText,
            priority: completionPriority,
            channel: .folderSync,
            service: announcementService,
            element: window
        )
        onSyncCompleted?(result)
        if triggerRescan {
            rescan(preservingSummary: summaryText)
        }
    }

    private func ensureDiffStagingDirectory() throws -> URL {
        if let existing = diffStagingDirectory, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-folder-sync-diff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        diffStagingDirectory = dir
        return dir
    }

    private nonisolated static func stageFileForComparison(
        endpoint: any SyncEndpoint,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        sideFolderName: String,
        stagingRoot: URL,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        if let localRoot = endpoint.localRootURL {
            let resolvedRoot = localRoot.resolvingSymlinksInPath().standardizedFileURL
            return try FolderSyncService.validateContainedPath(
                segments: segments,
                under: resolvedRoot,
                relativePath: relativePath
            ).get()
        }
        let tempSource = try await endpoint.readToLocalTempFile(
            relativePath: relativePath,
            snapshot: snapshot,
            isCancelled: isCancelled
        )
        let sideDir = stagingRoot.appendingPathComponent(sideFolderName, isDirectory: true)
        let destURL = segments.reduce(sideDir) { partial, seg in
            partial.appendingPathComponent(seg)
        }
        try FileManager.default.createDirectory(
            at: destURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempSource, to: destURL)
        let tempParent = tempSource.deletingLastPathComponent()
        if tempParent.lastPathComponent.hasPrefix("gotoo-") {
            try? FileManager.default.removeItem(at: tempParent)
        }
        return destURL
    }

    private func compareItemInDiffTool(_ item: FolderSyncItem) {
        guard item.leftSize != nil, item.rightSize != nil else { return }
        let settings = appState.settings
        let probeLeft = URL(fileURLWithPath: "/tmp/left")
        let probeRight = URL(fileURLWithPath: "/tmp/right")
        let probeResolution: DiffToolResolution
        switch DiffToolService.resolveComparison(
            left: probeLeft,
            right: probeRight,
            configuredTool: settings.diffToolPreset,
            customCommand: settings.customDiffToolCommand
        ) {
        case .success(let resolved):
            probeResolution = resolved
        case .failure(let error):
            if case .notConfiguredOrInstalled = error {
                DiffToolService.presentMissingToolAlert(window: window) { [weak self] in
                    self?.onOpenDiffToolSettings?()
                }
            } else {
                summaryLabel.setAccessibleStatus(
                    error.localizedDescription,
                    priority: .high,
                    channel: .folderSync,
                    service: announcementService,
                    element: window
                )
            }
            return
        }

        let isBuiltInMode: Bool
        if case .builtIn = probeResolution {
            isBuiltInMode = true
        } else {
            isBuiltInMode = false
        }

        let leftEP = leftEndpoint
        let rightEP = rightEndpoint
        let needsRemoteStaging = (leftEP.localRootURL == nil || rightEP.localRootURL == nil)

        let stagingRoot: URL
        let ownedBuiltInStagingDir: URL?
        do {
            if isBuiltInMode && needsRemoteStaging {
                let perItemDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("gotoo-folder-sync-builtin-diff-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: perItemDir, withIntermediateDirectories: true)
                stagingRoot = perItemDir
                ownedBuiltInStagingDir = perItemDir
            } else {
                stagingRoot = try ensureDiffStagingDirectory()
                ownedBuiltInStagingDir = nil
            }
        } catch {
            summaryLabel.setAccessibleStatus(
                error.localizedDescription,
                priority: .high,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            return
        }

        activeDiffToken?.cancel()
        activeDiffTask?.cancel()
        let token = ToolOperationCancelToken()
        activeDiffToken = token

        let leftSnap = item.leftSnapshot ?? lastPlan?.leftSnapshots[item.relativePath]
        let rightSnap = item.rightSnapshot ?? lastPlan?.rightSnapshots[item.relativePath]
        let configuredTool = settings.diffToolPreset
        let customCommand = settings.customDiffToolCommand
        let relPath = item.relativePath

        if needsRemoteStaging {
            summaryLabel.setAccessibleStatus(
                String(
                    format: GotooL10n.text(
                        "folderSync.compare.staging",
                        defaultValue: "Preparing files to compare \"%@\"…"
                    ),
                    relPath
                ),
                priority: .low,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
        }

        activeDiffTask = Task { @MainActor [weak self] in
            do {
                async let leftURLTask = Self.stageFileForComparison(
                    endpoint: leftEP,
                    relativePath: relPath,
                    snapshot: leftSnap,
                    sideFolderName: "left",
                    stagingRoot: stagingRoot,
                    isCancelled: token.isCancelledClosure
                )
                async let rightURLTask = Self.stageFileForComparison(
                    endpoint: rightEP,
                    relativePath: relPath,
                    snapshot: rightSnap,
                    sideFolderName: "right",
                    stagingRoot: stagingRoot,
                    isCancelled: token.isCancelledClosure
                )
                let (leftURL, rightURL) = try await (leftURLTask, rightURLTask)
                guard let self, !token.isCancelled, !Task.isCancelled else {
                    if let ownedBuiltInStagingDir {
                        try? FileManager.default.removeItem(at: ownedBuiltInStagingDir)
                    }
                    return
                }
                self.activeDiffTask = nil
                self.activeDiffToken = nil

                switch DiffToolService.resolveComparison(
                    left: leftURL,
                    right: rightURL,
                    configuredTool: configuredTool,
                    customCommand: customCommand
                ) {
                case .success(.external(let invocation)):
                    switch DiffToolService.launchExternal(invocation) {
                    case .success(let toolName):
                        self.summaryLabel.setAccessibleStatus(
                            String(
                                format: GotooL10n.text(
                                    "folderSync.compare.launched",
                                    defaultValue: "Opened \"%@\" in %@"
                                ),
                                relPath,
                                toolName
                            ),
                            priority: .low,
                            channel: .folderSync,
                            service: self.announcementService,
                            element: self.window
                        )
                    case .failure(let error):
                        self.summaryLabel.setAccessibleStatus(
                            error.localizedDescription,
                            priority: .high,
                            channel: .folderSync,
                            service: self.announcementService,
                            element: self.window
                        )
                    }
                case .success(.builtIn(let resolvedLeft, let resolvedRight)):
                    let externalInvocation = DiffToolService.firstAvailableExternalInvocation(
                        left: resolvedLeft,
                        right: resolvedRight,
                        customCommand: customCommand
                    )
                    let diffWindow = FileDiffWindowController(
                        leftURL: resolvedLeft,
                        rightURL: resolvedRight,
                        leftDisplayName: "\(leftEP.displayName): \(relPath)",
                        rightDisplayName: "\(rightEP.displayName): \(relPath)",
                        externalInvocation: externalInvocation
                    )
                    diffWindow.onWindowWillClose = { [weak self, weak diffWindow] in
                        if let ownedBuiltInStagingDir {
                            try? FileManager.default.removeItem(at: ownedBuiltInStagingDir)
                        }
                        if let self, let diffWindow {
                            self.activeDiffWindows.removeAll { $0 === diffWindow }
                        }
                    }
                    self.activeDiffWindows.append(diffWindow)
                    diffWindow.showWindow(nil)
                    diffWindow.window?.makeKeyAndOrderFront(nil)
                    self.summaryLabel.setAccessibleStatus(
                        String(
                            format: GotooL10n.text(
                                "folderSync.compare.launched",
                                defaultValue: "Opened \"%@\" in %@"
                            ),
                            relPath,
                            DiffToolPreset.builtIn.localizedTitle
                        ),
                        priority: .low,
                        channel: .folderSync,
                        service: self.announcementService,
                        element: self.window
                    )
                case .failure(.notConfiguredOrInstalled):
                    if let ownedBuiltInStagingDir {
                        try? FileManager.default.removeItem(at: ownedBuiltInStagingDir)
                    }
                    DiffToolService.presentMissingToolAlert(window: self.window) { [weak self] in
                        self?.onOpenDiffToolSettings?()
                    }
                case .failure(let error):
                    if let ownedBuiltInStagingDir {
                        try? FileManager.default.removeItem(at: ownedBuiltInStagingDir)
                    }
                    self.summaryLabel.setAccessibleStatus(
                        error.localizedDescription,
                        priority: .high,
                        channel: .folderSync,
                        service: self.announcementService,
                        element: self.window
                    )
                }
            } catch {
                if let ownedBuiltInStagingDir {
                    try? FileManager.default.removeItem(at: ownedBuiltInStagingDir)
                }
                guard let self, !token.isCancelled, !Task.isCancelled else { return }
                self.activeDiffTask = nil
                self.activeDiffToken = nil
                self.summaryLabel.setAccessibleStatus(
                    error.localizedDescription,
                    priority: .high,
                    channel: .folderSync,
                    service: self.announcementService,
                    element: self.window
                )
            }
        }
    }
}

extension FolderSyncWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = items[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, FolderSyncRowCell.self)
        let theme = AppState.shared.resolvedTheme
        cell.configure(
            item: item,
            theme: theme,
            leftDeletionBehavior: leftEndpoint.deletionBehavior,
            rightDeletionBehavior: rightEndpoint.deletionBehavior,
            isLastRow: row == items.count - 1,
            onToggle: { [weak self] on in
                guard let self, self.items.indices.contains(row) else { return }
                self.items[row].isIncluded = on
                self.updateSummary()
            },
            onSelectAction: { [weak self] action in
                guard let self, self.items.indices.contains(row) else { return }
                self.items[row].action = action
                self.items[row].isIncluded = (action != .skip)
                self.tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                self.updateSummary()
            },
            onCompare: { [weak self] in
                guard let self, let target = self.items[safe: row] else { return }
                self.compareItemInDiffTool(target)
            }
        )
        return cell
    }
}

@MainActor
private final class FolderSyncRowCell: NSTableCellView, TextScaleResponsive {
    private let toggle = GotooCheckBox(title: "", isChecked: true)
    private let pathLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let statusBadge = GotooStatusBadge(frame: .zero)
    private let compareBtn = GotooPillButton(title: "", symbol: "square.split.2x1", style: .ghost)
    private let actionPop = GotooPopUpButton(frame: .zero)
    private let divider = HairlineView(frame: .zero)

    private var onToggleChanged: ((Bool) -> Void)?
    private var onActionChanged: ((FolderSyncAction) -> Void)?
    private var onCompareClicked: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pathLabel.font = DesignTokens.fontBody(12.5)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        metaLabel.font = DesignTokens.fontSmall(10.5)
        metaLabel.lineBreakMode = .byTruncatingTail
        compareBtn.compactIconOnly = true
        compareBtn.horizontalPadding = 6
        compareBtn.verticalPadding = 3
        compareBtn.symbolPointSize = 12
        compareBtn.toolTip = GotooL10n.text(
            "folderSync.row.compareTooltip",
            defaultValue: "Compare Left and Right Files in External Diff Tool"
        )
        compareBtn.setAccessibilityLabel(
            GotooL10n.text("folderSync.row.compareAccessibility", defaultValue: "Compare files in external diff tool")
        )
        compareBtn.target = self
        compareBtn.action = #selector(compareClicked)
        for v: NSView in [toggle, pathLabel, metaLabel, statusBadge, compareBtn, actionPop, divider] {
            addSubview(v)
        }
        toggle.onToggle = { [weak self] on in self?.onToggleChanged?(on) }
        actionPop.setAccessibilityLabel(GotooL10n.text("folderSync.row.actionA11y", defaultValue: "Sync Action"))
        actionPop.onSelect = { [weak self] idx, _ in
            if let act = FolderSyncAction.allCases[safe: idx] {
                self?.onActionChanged?(act)
            }
        }
    }

    @objc private func compareClicked() {
        onCompareClicked?()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let toggleSize = DesignTokens.minPointerTarget
        toggle.frame = NSRect(x: 12, y: floor((h - toggleSize) / 2), width: toggleSize, height: toggleSize)
        let popSize = actionPop.intrinsicContentSize
        let popW = max(142, ceil(popSize.width))
        let popH = min(h - 4, max(26, ceil(popSize.height)))
        actionPop.frame = NSRect(x: w - 12 - popW, y: floor((h - popH) / 2), width: popW, height: popH)
        let compareSide = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(26))
        let badgeRightEdge: CGFloat
        if !compareBtn.isHidden {
            compareBtn.frame = NSRect(
                x: actionPop.frame.minX - 6 - compareSide,
                y: floor((h - compareSide) / 2),
                width: compareSide,
                height: compareSide
            )
            badgeRightEdge = compareBtn.frame.minX - 6
        } else {
            compareBtn.frame = .zero
            badgeRightEdge = actionPop.frame.minX - 8
        }
        let badgeSize = statusBadge.intrinsicContentSize
        let badgeW = max(60, ceil(badgeSize.width))
        let badgeH = max(18, ceil(badgeSize.height))
        statusBadge.frame = NSRect(x: badgeRightEdge - badgeW, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let textX = toggle.frame.maxX + 8
        let textW = max(80, statusBadge.frame.minX - textX - 10)
        let pathH = max(16, ceil(pathLabel.intrinsicContentSize.height))
        let metaH = max(14, ceil(metaLabel.intrinsicContentSize.height))
        let gap: CGFloat = 3
        let totalTextH = pathH + gap + metaH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        metaLabel.frame = NSRect(x: textX, y: bottomY, width: textW, height: metaH)
        pathLabel.frame = NSRect(x: textX, y: bottomY + metaH + gap, width: textW, height: pathH)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: 0.5)
    }

    var actionTitlesForTesting: [String] { actionPop.items }
    var toggleForTesting: GotooCheckBox { toggle }
    var pathLabelForTesting: NSTextField { pathLabel }
    var metaLabelForTesting: NSTextField { metaLabel }
    var compareButtonForTesting: GotooPillButton { compareBtn }
    var actionPopUpForTesting: GotooPopUpButton { actionPop }

    func applyTextScale() {
        pathLabel.font = DesignTokens.fontBody(12.5)
        metaLabel.font = DesignTokens.fontSmall(10.5)
        toggle.applyTextScale()
        statusBadge.applyTextScale()
        actionPop.applyTextScale()
        compareBtn.invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    func configure(
        item: FolderSyncItem,
        theme: ResolvedTheme,
        leftDeletionBehavior: SyncEndpointDeletionBehavior,
        rightDeletionBehavior: SyncEndpointDeletionBehavior,
        isLastRow: Bool,
        onToggle: @escaping (Bool) -> Void,
        onSelectAction: @escaping (FolderSyncAction) -> Void,
        onCompare: @escaping () -> Void
    ) {
        self.onToggleChanged = onToggle
        self.onActionChanged = onSelectAction
        self.onCompareClicked = onCompare
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        toggle.isChecked = item.isIncluded
        pathLabel.stringValue = item.relativePath
        pathLabel.textColor = item.isIncluded ? theme.inkPrimary : theme.inkTertiary
        GotooAccessibilityHelpers.associateLabel(pathLabel, with: toggle)

        let lTxt = FileSizeFormatter.formatCompact(item.leftSize)
        let rTxt = FileSizeFormatter.formatCompact(item.rightSize)
        metaLabel.stringValue = String(
            format: GotooL10n.text("folderSync.row.sizeMetaFormat", defaultValue: "Left: %@  ·  Right: %@"),
            lTxt,
            rTxt
        )
        metaLabel.textColor = theme.inkTertiary

        let hasBothSides = item.leftSize != nil && item.rightSize != nil
        compareBtn.isHidden = !hasBothSides
        let compareBaseLabel = GotooL10n.text(
            "folderSync.row.compareAccessibility",
            defaultValue: "Compare files in external diff tool"
        )
        compareBtn.setAccessibilityLabel("\(compareBaseLabel): \(item.relativePath)")
        compareBtn.needsDisplay = true

        let badgeColor: NSColor
        switch item.status {
        case .onlyLeft: badgeColor = theme.accent
        case .onlyRight: badgeColor = .systemTeal
        case .leftNewer, .rightNewer: badgeColor = theme.success
        case .sizeDiff, .contentDiff: badgeColor = theme.warning
        case .conflict: badgeColor = theme.danger
        }
        statusBadge.configure(text: item.status.localizedTitle, tint: badgeColor)

        actionPop.setCases(FolderSyncAction.allCases, selected: item.action) { action in
            action.localizedTitle(
                leftDeletionBehavior: leftDeletionBehavior,
                rightDeletionBehavior: rightDeletionBehavior
            )
        }
        GotooAccessibilityHelpers.associateLabel(
            pathLabel,
            with: actionPop,
            fallbackLabel: String(
                format: GotooL10n.text("folderSync.row.actionFallbackA11yFormat", defaultValue: "%@ sync action"),
                item.relativePath
            )
        )
        applyTextScale()
    }
}

/// Modal sheet for saving or updating a Folder Sync preset / Synclet configuration.
@MainActor
public final class SaveSyncPresetSheetController: GotooAccessibleWindowController, GotooThemeable, TextScaleResponsive {
    private static let schedulePresets: [SyncletSchedule] = [
        .manual,
        .onLaunch,
        .interval(minutes: 5),
        .interval(minutes: 15),
        .interval(minutes: 30),
        .interval(minutes: 60),
        .interval(minutes: 120),
    ]

    public let titleLabel = NSTextField(labelWithString: "")
    public let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    public let nameLabel = NSTextField(labelWithString: "")
    public let nameField = GotooCapsuleTextField(frame: .zero)
    public let scheduleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12))
    public let schedulePopUp = GotooPopUpButton(frame: .zero)
    public let pinSidebarSwitch = GotooToggleSwitch(isOn: true)
    public let pinSidebarLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12))
    public let allowRemoteDeleteSwitch = GotooToggleSwitch(isOn: false)
    public let allowRemoteDeleteLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(12))
    public let allowRemoteDeleteWarningLabel = NSTextField(wrappingLabelWithString: "")
    public let cancelButton: GotooPillButton
    public let saveButton: GotooPillButton

    public private(set) var submittedConfiguration: FolderSyncWindowController.SaveSyncPresetConfiguration?
    private var scheduleOptions: [SyncletSchedule]
    private var didFinish = false

    public init(initial: FolderSyncWindowController.SaveSyncPresetConfiguration) {
        var options = Self.schedulePresets
        if !options.contains(initial.schedule) {
            options.append(initial.schedule)
        }
        self.scheduleOptions = options
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        self.saveButton = GotooPillButton(
            title: GotooL10n.text("common.save", defaultValue: "Save"),
            style: .accent
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 452, height: 292),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("folderSync.saveSheet.title", defaultValue: "Save Synclet Preset")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI(initial: initial)
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(initial: FolderSyncWindowController.SaveSyncPresetConfiguration) {
        guard let win = window, let content = win.contentView else { return }
        win.titlebarAppearsTransparent = true
        content.wantsLayer = true

        titleLabel.stringValue = GotooL10n.text("folderSync.saveSheet.title", defaultValue: "Save Synclet Preset")
        content.addSubview(titleLabel)

        subtitleLabel.stringValue = GotooL10n.text(
            "folderSync.saveSheet.subtitle",
            defaultValue: "Only endpoint references are stored on disk; passwords are always resolved from Keychain."
        )
        content.addSubview(subtitleLabel)

        nameLabel.stringValue = GotooL10n.text("folderSync.saveSheet.nameLabel", defaultValue: "Name")
        content.addSubview(nameLabel)

        nameField.stringValue = initial.name
        nameField.placeholderString = GotooL10n.text(
            "folderSync.saveSheet.namePlaceholder",
            defaultValue: "e.g. Deploy Site to Production"
        )
        nameField.onTextChanged = { [weak self] _ in
            self?.updateSaveEnabled()
        }
        nameField.onSubmit = { [weak self] _ in
            self?.saveAction()
        }
        GotooAccessibilityHelpers.associateLabel(nameLabel, with: nameField)
        content.addSubview(nameField)

        scheduleLabel.stringValue = GotooL10n.text("folderSync.saveSheet.scheduleLabel", defaultValue: "Schedule")
        content.addSubview(scheduleLabel)

        let selectedScheduleIdx = scheduleOptions.firstIndex(of: initial.schedule) ?? 0
        schedulePopUp.setItems(scheduleOptions.map(\.localizedTitle), selectedIndex: selectedScheduleIdx)
        GotooAccessibilityHelpers.associateLabel(scheduleLabel, with: schedulePopUp)
        content.addSubview(schedulePopUp)

        pinSidebarSwitch.isOn = initial.showInSidebar
        content.addSubview(pinSidebarSwitch)

        pinSidebarLabel.stringValue = GotooL10n.text(
            "folderSync.saveSheet.pinSidebar",
            defaultValue: "Pin Synclet to Sidebar for one-click runs"
        )
        GotooAccessibilityHelpers.associateLabel(pinSidebarLabel, with: pinSidebarSwitch)
        content.addSubview(pinSidebarLabel)

        allowRemoteDeleteSwitch.isOn = initial.allowUnattendedRemoteDelete
        allowRemoteDeleteSwitch.onToggle = { [weak self] _ in
            self?.updateRemoteDeleteWarningAppearance()
        }
        content.addSubview(allowRemoteDeleteSwitch)

        allowRemoteDeleteLabel.stringValue = GotooL10n.text(
            "folderSync.saveSheet.allowUnattendedRemoteDelete",
            defaultValue: "Allow unattended permanent remote deletions"
        )
        GotooAccessibilityHelpers.associateLabel(allowRemoteDeleteLabel, with: allowRemoteDeleteSwitch)
        content.addSubview(allowRemoteDeleteLabel)

        allowRemoteDeleteWarningLabel.stringValue = GotooL10n.text(
            "folderSync.saveSheet.allowUnattendedRemoteDeleteWarning",
            defaultValue: "Warning: Scheduled runs will permanently delete remote files without confirmation or Trash recovery."
        )
        allowRemoteDeleteSwitch.setAccessibilityHelp(allowRemoteDeleteWarningLabel.stringValue)
        content.addSubview(allowRemoteDeleteWarningLabel)

        saveButton.target = self
        saveButton.action = #selector(saveAction)
        saveButton.keyEquivalent = "\r"
        content.addSubview(saveButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        content.addSubview(cancelButton)

        updateSaveEnabled()
        applyTextScale()

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            win.makeFirstResponder(self.nameField.textField)
            self.nameField.textField.currentEditor()?.selectAll(nil)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        nameLabel.textColor = theme.inkSecondary
        nameField.applyTheme()
        scheduleLabel.textColor = theme.inkSecondary
        schedulePopUp.applyTheme()
        pinSidebarSwitch.applyTheme()
        pinSidebarLabel.textColor = theme.inkPrimary
        allowRemoteDeleteSwitch.applyTheme()
        updateRemoteDeleteWarningAppearance()
        cancelButton.needsDisplay = true
        saveButton.needsDisplay = true
        applyTextScale()
    }

    private func updateRemoteDeleteWarningAppearance() {
        let theme = AppState.shared.resolvedTheme
        if allowRemoteDeleteSwitch.isOn {
            allowRemoteDeleteLabel.textColor = theme.inkPrimary
            allowRemoteDeleteWarningLabel.textColor = theme.warning
        } else {
            allowRemoteDeleteLabel.textColor = theme.inkSecondary
            allowRemoteDeleteWarningLabel.textColor = theme.inkSecondary
        }
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let titleFont = DesignTokens.fontTitle(14)
        let subtitleFont = DesignTokens.fontSmall(11.5)
        let labelFont = DesignTokens.fontSmall(12)
        let fieldFont = DesignTokens.fontBody(13)
        let buttonFont = DesignTokens.fontMedium(12)

        titleLabel.font = titleFont
        subtitleLabel.font = subtitleFont
        nameLabel.font = labelFont
        nameField.font = fieldFont
        nameField.applyTextScale()
        scheduleLabel.font = labelFont
        schedulePopUp.applyTextScale()
        pinSidebarLabel.font = labelFont
        allowRemoteDeleteLabel.font = labelFont
        allowRemoteDeleteWarningLabel.font = subtitleFont
        cancelButton.font = buttonFont
        saveButton.font = buttonFont

        let pad: CGFloat = 20
        let topMargin = GotooScaledSheetLayout.rowSpacing(18)
        let titleSubtitleGap = GotooScaledSheetLayout.rowSpacing(4)
        let subtitleNameGap = GotooScaledSheetLayout.rowSpacing(10)
        let nameFieldGap = GotooScaledSheetLayout.rowSpacing(4)
        let fieldScheduleGap = GotooScaledSheetLayout.rowSpacing(14)
        let schedulePinGap = GotooScaledSheetLayout.rowSpacing(12)
        let toggleGap = GotooScaledSheetLayout.rowSpacing(8)
        let warningGap = GotooScaledSheetLayout.rowSpacing(4)
        let toggleFooterGap = GotooScaledSheetLayout.rowSpacing(14)
        let footerBottom = GotooScaledSheetLayout.rowSpacing(16)
        let scheduleGap = GotooScaledSheetLayout.rowSpacing(6)
        let switchGap = GotooScaledSheetLayout.rowSpacing(8)
        let buttonGap = GotooScaledSheetLayout.rowSpacing(10)

        let titleH = GotooScaledSheetLayout.singleLineHeight(
            for: titleFont,
            minimum: GotooScaledSheetLayout.textHeight(22)
        )
        let nameLabelH = GotooScaledSheetLayout.singleLineHeight(
            for: labelFont,
            minimum: GotooScaledSheetLayout.textHeight(18)
        )
        let nameFieldH = max(
            GotooScaledSheetLayout.controlHeight(30),
            GotooScaledSheetLayout.singleLineHeight(for: fieldFont, extraPadding: 8)
        )
        let scheduleRowH = max(
            GotooScaledSheetLayout.controlHeight(28),
            GotooScaledSheetLayout.singleLineHeight(for: labelFont, minimum: DesignTokens.minPointerTargetSize)
        )
        let toggleRowH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            GotooScaledSheetLayout.singleLineHeight(for: labelFont, minimum: DesignTokens.minPointerTargetSize)
        )
        let btnH = max(
            GotooScaledSheetLayout.controlHeight(28),
            GotooScaledSheetLayout.singleLineHeight(for: buttonFont, minimum: DesignTokens.minPointerTargetSize)
        )

        let switchW = max(CGFloat(36), ceil(pinSidebarSwitch.intrinsicContentSize.width))
        let scheduleLabelW = GotooScaledSheetLayout.labelWidth(for: [scheduleLabel], minimum: 88, padding: 6)
        let schedulePopUpMinW = max(
            GotooScaledSheetLayout.textHeight(220),
            ceil(schedulePopUp.intrinsicContentSize.width) + 12
        )
        let maxToggleLabelW = max(
            ceil(pinSidebarLabel.intrinsicContentSize.width),
            ceil(allowRemoteDeleteLabel.intrinsicContentSize.width)
        )
        let saveW = GotooScaledSheetLayout.buttonWidth(for: saveButton, minimum: 84, extraPadding: 12)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelButton, minimum: 76, extraPadding: 12)

        let scheduleRequiredW = pad * 2 + scheduleLabelW + scheduleGap + schedulePopUpMinW
        let toggleRequiredW = pad * 2 + switchW + switchGap + maxToggleLabelW + 4
        let footerRequiredW = pad * 2 + saveW + cancelW + buttonGap
        let headerRequiredW =
            pad * 2
            + max(
                ceil(titleLabel.intrinsicContentSize.width),
                ceil(nameLabel.intrinsicContentSize.width)
            )
            + 4

        let desiredW = max(
            GotooScaledSheetLayout.textHeight(452),
            max(max(scheduleRequiredW, toggleRequiredW), max(footerRequiredW, headerRequiredW))
        )
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 292),
            minSize: NSSize(width: 452, height: 292),
            for: win
        )
        let previewContentW = max(180, widthBounded.width - pad * 2)
        let previewWarningW = max(120, widthBounded.width - pad - (pad + switchW + switchGap))
        let subtitleH = GotooScaledSheetLayout.wrappingTextHeight(
            for: subtitleLabel.stringValue,
            font: subtitleFont,
            width: previewContentW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: subtitleFont)
        )
        let warningH = GotooScaledSheetLayout.wrappingTextHeight(
            for: allowRemoteDeleteWarningLabel.stringValue,
            font: subtitleFont,
            width: previewWarningW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: subtitleFont)
        )

        let desiredH = max(
            CGFloat(292),
            topMargin
                + titleH
                + titleSubtitleGap
                + subtitleH
                + subtitleNameGap
                + nameLabelH
                + nameFieldGap
                + nameFieldH
                + fieldScheduleGap
                + scheduleRowH
                + schedulePinGap
                + toggleRowH
                + toggleGap
                + toggleRowH
                + warningGap
                + warningH
                + toggleFooterGap
                + btnH
                + footerBottom
        )
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 452, height: 292),
            for: win
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height
        let contentW = max(180, width - pad * 2)

        let titleY = height - topMargin - titleH
        titleLabel.frame = NSRect(x: pad, y: titleY, width: contentW, height: titleH)

        let subtitleY = titleY - titleSubtitleGap - subtitleH
        subtitleLabel.frame = NSRect(x: pad, y: subtitleY, width: contentW, height: subtitleH)

        let nameLabelY = subtitleY - subtitleNameGap - nameLabelH
        nameLabel.frame = NSRect(x: pad, y: nameLabelY, width: contentW, height: nameLabelH)

        let nameFieldY = nameLabelY - nameFieldGap - nameFieldH
        nameField.frame = NSRect(x: pad, y: nameFieldY, width: contentW, height: nameFieldH)

        let scheduleY = nameFieldY - fieldScheduleGap - scheduleRowH
        let schedulePopUpX = pad + scheduleLabelW + scheduleGap
        let schedulePopUpW = max(120, width - pad - schedulePopUpX)
        scheduleLabel.frame = NSRect(x: pad, y: scheduleY, width: scheduleLabelW, height: scheduleRowH)
        schedulePopUp.frame = NSRect(x: schedulePopUpX, y: scheduleY, width: schedulePopUpW, height: scheduleRowH)

        let toggleLabelX = pad + switchW + switchGap
        let toggleLabelW = max(120, width - pad - toggleLabelX)

        let pinY = scheduleY - schedulePinGap - toggleRowH
        pinSidebarSwitch.frame = NSRect(x: pad, y: pinY, width: switchW, height: toggleRowH)
        pinSidebarLabel.frame = NSRect(x: toggleLabelX, y: pinY, width: toggleLabelW, height: toggleRowH)

        let allowDeleteY = pinY - toggleGap - toggleRowH
        allowRemoteDeleteSwitch.frame = NSRect(x: pad, y: allowDeleteY, width: switchW, height: toggleRowH)
        allowRemoteDeleteLabel.frame = NSRect(x: toggleLabelX, y: allowDeleteY, width: toggleLabelW, height: toggleRowH)

        let warningY = allowDeleteY - warningGap - warningH
        allowRemoteDeleteWarningLabel.frame = NSRect(x: toggleLabelX, y: warningY, width: toggleLabelW, height: warningH)

        saveButton.frame = NSRect(x: width - pad - saveW, y: footerBottom, width: saveW, height: btnH)
        cancelButton.frame = NSRect(
            x: saveButton.frame.minX - buttonGap - cancelW,
            y: footerBottom,
            width: cancelW,
            height: btnH
        )

        content.needsLayout = true
        content.needsDisplay = true
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        nameField.textField
    }

    private func updateSaveEnabled() {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldEnable = !trimmed.isEmpty
        if saveButton.isEnabled != shouldEnable {
            saveButton.isEnabled = shouldEnable
            rebuildKeyViewLoop()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let idx = schedulePopUp.indexOfSelectedItem
        let selectedSchedule = scheduleOptions[safe: idx] ?? .manual
        didFinish = true
        submittedConfiguration = FolderSyncWindowController.SaveSyncPresetConfiguration(
            name: trimmed,
            showInSidebar: pinSidebarSwitch.isOn,
            schedule: selectedSchedule,
            allowUnattendedRemoteDelete: allowRemoteDeleteSwitch.isOn
        )
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        submittedConfiguration = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
